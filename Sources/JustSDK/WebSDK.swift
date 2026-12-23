// WebSDK.swift — one headless page: a web SDK (or any script) running in the app.
//
// The page owns a JS thread with a Just runtime on it. Its global is a Window with a document (HeadlessDOM.swift),
// timers, fetch / XMLHttpRequest / sendBeacon / WebSocket / EventSource, localStorage, cookies, and the event loop a
// browser tab has. Nothing is drawn. What the script does comes out as `WebSDKEvent`s; what the app wants from the
// script goes in with `call`, `evaluate`, `dispatchEvent` and exposed native functions.
//
// Threading: every engine object is touched on the page's JS thread only. Public methods may be called from any
// thread: they post to the JS thread. `onEvent`, listeners and message handlers run on the host's callback queue;
// `requestHandler` and exposed functions are called synchronously (the script is waiting for the answer) on a
// thread of the package's choosing, so they must be thread-safe and quick.

import Foundation
import Just

/// A subscription made with `WebSDK.addEventListener`; `cancel()` removes it.
nonisolated public final class WebSDKListener: @unchecked Sendable {
    let token: String
    weak var sdk: WebSDK?
    init(token: String, sdk: WebSDK) { self.token = token; self.sdk = sdk }
    public func cancel() { sdk?.removeListener(token) }
}

nonisolated public final class WebSDK: @unchecked Sendable {

    public let name: String
    /// The URL the scripts believe they run on.
    public let pageURL: String
    /// `navigator.userAgent` and the `User-Agent` request header.
    public let userAgent: String

    private weak var host: WebSDKHost?
    private let configuration: WebSDKHost.Configuration
    private let localStore: JustWebStorageStore
    private let title: String?
    private let queue: DispatchQueue

    // MARK: State shared between threads (under `lock`)

    private let lock = NSLock()
    private var eventHandler: (@Sendable (WebSDKEvent) -> Void)?
    private var decisionHandler: (@Sendable (WebSDKRequest) -> WebSDKRequestDecision)?
    private var streams: [Int: AsyncStream<WebSDKEvent>.Continuation] = [:]
    private var nextStream = 0
    private var messageHandlers: [String: @Sendable (WebSDKValue) -> Void] = [:]
    private var closed = false
    private var tokens = 0
    private var startupErrors: [WebSDKScriptError] = []
    private var loading = true

    // MARK: JS-thread state

    private var thread: Thread!
    private let ready = DispatchSemaphore(value: 0)
    private var runtime: JustRuntime!
    private var port: JustTaskPort!
    private var ctx: JustContext!
    private var document: HeadlessNode!
    private var glue: JustValue?
    private var network: PageNetwork!
    private var cookieJar: JustMemoryCookieJar!
    private var webSockets: PageWebSocketHost!
    private var eventSources: PageEventSourceHost!
    private var storageHost: JustWebStorageHost!
    private var windowHost: PageWindowHost!
    private var frames: PageFrameScheduler!
    private var modules: PageModuleHost!
    private let timing = PageTiming()
    private var stopping = false
    private var reporting = false
    private var insertingOwnScript = false
    private var pendingScripts: [String: (Bool) -> Void] = [:]
    private var pendingCalls: [String: (Result<WebSDKValue, Error>) -> Void] = [:]
    private var listeners: [String: (target: String, type: String, handler: @Sendable (WebSDKValue) -> Void)] = [:]

    init(host: WebSDKHost, name: String, pageURL: String, title: String?) {
        self.host = host
        self.name = name
        self.pageURL = pageURL
        self.title = title
        configuration = host.configuration
        userAgent = host.userAgent
        localStore = host.localStore
        queue = host.configuration.callbackQueue
        let t = Thread { [self] in threadMain() }
        t.name = "JustSDK \(name)"
        t.stackSize = 8 << 20
        thread = t
        t.start()
        ready.wait()
    }

    // MARK: - Events out

    /// Called on the host's callback queue for everything the page does. Set it in `load(…, prepare:)` to see the
    /// events of the scripts' first run.
    public var onEvent: (@Sendable (WebSDKEvent) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return eventHandler }
        set { lock.lock(); eventHandler = newValue; lock.unlock() }
    }

    /// Decides what happens to each request before it is sent: let it through, rewrite it, block it, or answer it
    /// in the app (the request then never leaves the device). Called synchronously, on any thread.
    public var requestHandler: (@Sendable (WebSDKRequest) -> WebSDKRequestDecision)? {
        get { lock.lock(); defer { lock.unlock() }; return decisionHandler }
        set { lock.lock(); decisionHandler = newValue; lock.unlock() }
    }

    /// The same events as `onEvent`, as an async sequence (each call makes an independent stream).
    public func events() -> AsyncStream<WebSDKEvent> {
        AsyncStream { continuation in
            lock.lock()
            if closed { lock.unlock(); continuation.finish(); return }
            nextStream += 1
            let id = nextStream
            streams[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock(); self.streams[id] = nil; self.lock.unlock()
            }
        }
    }

    /// Errors scripts threw while `load` was running them (also delivered as `.error` events).
    public var loadErrors: [WebSDKScriptError] {
        lock.lock(); defer { lock.unlock() }
        return startupErrors
    }

    private func emit(_ event: WebSDKEvent) {
        lock.lock()
        let handler = eventHandler
        let continuations = Array(streams.values)
        if case .error(let e) = event, loading, startupErrors.count < 100 { startupErrors.append(e) }
        lock.unlock()
        for c in continuations { c.yield(event) }
        if let handler { queue.async { handler(event) } }
    }

    private func newToken() -> String {
        lock.lock(); defer { lock.unlock() }
        tokens += 1
        return String(tokens)
    }

    // MARK: - The JS thread

    private func threadMain() {
        var options = JustOptions()
        options.globalScope = .window
        options.memoryLimit = configuration.memoryLimit
        options.userAgent = userAgent
        options.locale = configuration.languages.first
        let rt = JustRuntime(options: options)
        runtime = rt
        port = rt.taskPort
        setUpPage()
        ready.signal()
        rt.runLoop(until: .condition { [unowned self] in self.stopping })
        tearDownPage()
    }

    private func setUpPage() {
        let rt = runtime!
        let c = rt.newContext()
        ctx = c
        let page = URL(string: pageURL)!

        // Window: where the page is, who it says it is.
        let window = c.window
        window.url = pageURL
        var navigator = JustNavigatorProfile()
        navigator.userAgent = userAgent
        navigator.platform = WebSDKHost.platformName
        navigator.vendor = ""
        navigator.languages = configuration.languages
        navigator.maxTouchPoints = 0
        window.navigator = navigator
        windowHost = PageWindowHost { [unowned self] event in self.emit(event) }
        window.navigation = windowHost
        window.dialogs = windowHost
        frames = PageFrameScheduler { [unowned self] in self.scheduleFrame() }
        window.frameScheduler = frames
        c.baseURL = pageURL
        c.installTimers()

        // Navigation timing: there was no network navigation, so the page "arrived" when it was created; the load
        // milestones are the real times the lifecycle events below fire.
        let timing = self.timing
        timing.name = pageURL
        c.configureNavigationTiming(start: timing.start) { timing.snapshot() }

        // Cookies: one jar per page, persistent cookies on disk when the host has a directory.
        let cookieFile = configuration.storageDirectory?
            .appendingPathComponent(WebSDKFileStorage.fileName(JustWebStorageOrigin.key(for: page), "cookies"))
        let saved = cookieFile.flatMap { try? Data(contentsOf: $0) }
        let changed = CookieChange()
        let jar = JustMemoryCookieJar(site: JustCookieParsing.site(of: page), persistentData: saved,
                                      onChange: { persistent in changed.handler?(persistent) })
        cookieJar = jar
        changed.handler = { [weak self, weak jar] persistent in
            guard let self, let jar else { return }
            self.emit(.cookies(jar.documentCookie(for: page)))
            if persistent, let cookieFile, let data = jar.persistentData() { try? data.write(to: cookieFile, options: .atomic) }
        }

        // Network.
        let net = PageNetwork(userAgent: userAgent, cookieJar: jar, pageURL: pageURL)
        net.emit = { [weak self] event in self?.emit(event) }
        net.decide = { [weak self] request in self?.requestHandler?(request) ?? .proceed }
        network = net
        let fetch = c.fetchSettings
        fetch.host = net
        fetch.cookieJar = jar
        fetch.documentURL = pageURL
        fetch.userAgent = userAgent
        fetch.enforceCORS = configuration.enforcesCORS
        webSockets = PageWebSocketHost(network: net)
        eventSources = PageEventSourceHost(network: net)
        c.webSocketHost = webSockets
        c.eventSourceHost = eventSources

        // Storage.
        let storage = JustWebStorageHost(store: localStore)
        storage.onChange = { [weak self] change in
            self?.emit(.storage(WebSDKStorageChange(area: change.kind == .local ? .local : .session, key: change.key,
                                                    oldValue: change.oldValue, newValue: change.newValue)))
        }
        storageHost = storage
        c.configureWebStorage(url: page, host: storage)

        // Document.
        let d = HeadlessNode.makeDocument(url: pageURL, title: title)
        document = d
        c.attachDocument(d, readyState: .loading, visibility: .visible)
        c.scriptingEnabled = true
        c.scriptLoader = { [net] request, completion in
            net.loadSubresource(request.url, kind: .script, accept: "*/*") { result in
                if case .success(let r) = result, (200..<300).contains(r.status),
                   PageNetwork.integrityMatches(request.integrity, body: r.body) {
                    // The app chose this script: its errors are reported in full, not as "Script error."
                    completion(.success(source: PageNetwork.scriptText(r), mutedErrors: false))
                } else {
                    completion(.failure)
                }
            }
        }
        modules = PageModuleHost(network: net)
        c.installModuleLoader(host: modules, onWarning: { [weak self] text in
            self?.emit(.console(WebSDKConsoleMessage(level: .warning, text: text, url: "", line: 0, column: 0)))
        })
        c.imageHost = JustImageHost(
            info: { node in
                guard let n = node as? HeadlessNode else {
                    return JustImageInfo(currentSrc: "", naturalWidth: 0, naturalHeight: 0, complete: true)
                }
                let empty = (n.attribute("src") ?? "").isEmpty
                return JustImageInfo(currentSrc: n.imageComplete ? (n.imageSource ?? "") : "", naturalWidth: n.imageWidth,
                                     naturalHeight: n.imageHeight, complete: empty || n.imageComplete)
            },
            decode: { node, done in
                let n = node as? HeadlessNode
                done(n?.imageComplete == true && (n?.imageWidth ?? 0) > 0)
            },
            updateDetachedSource: { [unowned self] node in
                if let n = node as? HeadlessNode { self.loadImage(n, force: true) }
            })
        c.domMutationHook = { [unowned self] mutation in self.domChanged(mutation) }

        // Console, errors.
        c.consoleSink = { [weak self] m in
            let level = WebSDKConsoleMessage.Level(rawValue: m.level.rawValue) ?? .log
            self?.emit(.console(WebSDKConsoleMessage(level: level, text: m.text, url: m.url, line: m.line, column: m.column)))
        }
        rt.onError = { [unowned self] value in self.reportUncaught(value) }
        rt.installPromiseRejectionEvents(report: { _, _ in })

        // The bridge.
        let emitFunction = c.makeFunction(name: "emit", length: 3) { [unowned self] c, _, args in
            let kind = args.count > 0 ? (c.string(of: args[0]) ?? "") : ""
            let token = args.count > 1 ? (c.string(of: args[1]) ?? "") : ""
            let payload = args.count > 2 ? (c.string(of: args[2]) ?? "null") : "null"
            self.glueEvent(kind: kind, token: token, payload: payload)
            return c.undefined
        }
        let factory = c.eval(source: webSDKGlueSource, filename: "just-sdk-bridge.js")
        precondition(!factory.isException, "JustSDK: the bridge script failed to compile: \(takeErrorText())")
        let made = c.call(factory, this: c.undefined, args: [emitFunction])
        glue = made
        precondition(!made.isException, "JustSDK: the bridge script failed to start: \(takeErrorText())")
        c.release(factory)
        c.release(emitFunction)
        rt.drainMicrotasks()
    }

    private func tearDownPage() {
        lock.lock()
        closed = true
        let continuations = Array(streams.values)
        streams.removeAll()
        lock.unlock()
        let calls = pendingCalls
        pendingCalls.removeAll()
        for (_, done) in calls { done(.failure(WebSDKError.closed)) }
        let scripts = pendingScripts
        pendingScripts.removeAll()
        for (_, done) in scripts { done(false) }
        listeners.removeAll()
        network.invalidate()
        webSockets.inner.invalidate()
        if let glue { ctx.release(glue) }
        glue = nil
        ctx = nil
        runtime.teardown()
        runtime = nil
        document = nil
        (localStore as? WebSDKFileStorage)?.flush()
        for c in continuations { c.finish() }
    }

    /// Runs `body` on the JS thread; false when the page is closed.
    @discardableResult
    private func post(_ body: @escaping () -> Void) -> Bool {
        lock.lock()
        let isClosed = closed
        lock.unlock()
        if isClosed { return false }
        return port.post { _ in body() }
    }

    /// Runs `body` on the JS thread and waits for the result it hands to its completion.
    private func perform<T: Sendable>(_ body: @escaping (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let posted = post { [self] in
                guard ctx != nil, !stopping else { continuation.resume(throwing: WebSDKError.closed); return }
                body { continuation.resume(with: $0) }
            }
            if !posted { continuation.resume(throwing: WebSDKError.closed) }
        }
    }

    // MARK: - Bridge plumbing (JS thread)

    private func takeErrorText() -> String {
        let e = ctx.takeException()
        defer { ctx.release(e) }
        return ctx.errorText(e) ?? "unknown error"
    }

    /// The pending exception as a script error.
    private func takeScriptError() -> WebSDKScriptError {
        let e = ctx.takeException()
        defer { ctx.release(e) }
        if let json = glueJSON(e), let v = WebSDKValue(json: json), v["name"] != nil {
            return WebSDK.scriptError(v)
        }
        let text = ctx.errorText(e) ?? "unknown error"
        if let colon = text.range(of: ": ") {
            return WebSDKScriptError(name: String(text[..<colon.lowerBound]), message: String(text[colon.upperBound...]))
        }
        return WebSDKScriptError(message: text)
    }

    private static func scriptError(_ v: WebSDKValue, rejection: Bool = false) -> WebSDKScriptError {
        WebSDKScriptError(name: v["name"]?.stringValue ?? "Error", message: v["message"]?.stringValue ?? "",
                          stack: v["stack"]?.stringValue ?? "", url: v["url"]?.stringValue ?? "",
                          line: v["line"]?.intValue ?? 0, column: v["column"]?.intValue ?? 0,
                          isUnhandledRejection: rejection)
    }

    private enum GlueArgument {
        case string(String), bool(Bool), null
        /// borrowed
        case value(JustValue)
    }

    /// Calls a bridge helper. The result is owned; `.exception` leaves the exception pending.
    private func callGlue(_ method: String, _ arguments: [GlueArgument]) -> JustValue {
        let c = ctx!
        guard let glue else { return c.undefined }
        let f = c.get(glue, method)
        defer { c.release(f) }
        var owned: [JustValue] = []
        defer { for v in owned { c.release(v) } }
        let args: [JustValue] = arguments.map {
            switch $0 {
            case .string(let s): let v = c.string(s); owned.append(v); return v
            case .bool(let b): return c.bool(b)
            case .null: return c.null
            case .value(let v): return v
            }
        }
        return c.call(f, this: glue, args: args)
    }

    /// JSON text of a JS value (nil when it could not be serialized).
    private func glueJSON(_ value: JustValue) -> String? {
        let r = callGlue("toJSON", [.value(value)])
        defer { ctx.release(r) }
        if r.isException { ctx.release(ctx.takeException()); return nil }
        return ctx.string(of: r)
    }

    private func glueEvent(kind: String, token: String, payload: String) {
        switch kind {
        case "script":
            pendingScripts.removeValue(forKey: token)?(payload == "true")
        case "resolve":
            pendingCalls.removeValue(forKey: token)?(.success(WebSDKValue(json: payload) ?? .null))
        case "reject":
            let error = WebSDK.scriptError(WebSDKValue(json: payload) ?? .null)
            pendingCalls.removeValue(forKey: token)?(.failure(WebSDKError.script(error)))
        case "event":
            guard let l = listeners[token] else { return }
            let detail = WebSDKValue(json: payload) ?? .null
            emit(.domEvent(target: l.target, type: l.type, detail: detail))
            let handler = l.handler
            queue.async { handler(detail) }
        case "error":
            emit(.error(WebSDK.scriptError(WebSDKValue(json: payload) ?? .null)))
        case "rejection":
            emit(.error(WebSDK.scriptError(WebSDKValue(json: payload) ?? .null, rejection: true)))
        case "message":
            let body = WebSDKValue(json: payload) ?? .null
            emit(.message(name: token, body: body))
            lock.lock()
            let handler = messageHandlers[token]
            lock.unlock()
            if let handler { queue.async { handler(body) } }
        default:
            break
        }
    }

    /// HTML "report an exception": the page's own `error` listeners (an SDK's crash reporter) see it first, then
    /// the app does, through the bridge's listener.
    private func reportUncaught(_ value: JustValue) {
        guard let c = ctx else { return }
        if reporting || glue == nil {
            let text = c.errorText(value) ?? "unknown error"
            emit(.error(WebSDKScriptError(message: text)))
            return
        }
        reporting = true
        defer { reporting = false }
        let r = callGlue("reportError", [.value(value)])
        if r.isException {
            c.release(c.takeException())
            emit(.error(WebSDKScriptError(message: c.errorText(value) ?? "unknown error")))
        }
        c.release(r)
    }

    // MARK: - Page behaviour (JS thread)

    private func scheduleFrame() {
        // No display: frames tick at 60 Hz while the page is visible and something asked for one.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
            guard let self else { return }
            self.post {
                guard let c = self.ctx, c.documentVisibility == .visible else { return }
                c.runAnimationFrame(timestamp: c.owner.clock.now)
            }
        }
    }

    private func describe(_ n: HeadlessNode) -> WebSDKElement {
        var attributes: [String: String] = [:]
        for a in n.attributes { attributes[a.name] = a.value }
        return WebSDKElement(tagName: n.localName, attributes: attributes, outerHTML: n.justOuterHTML() ?? "")
    }

    private func domChanged(_ mutation: JustDOMMutation) {
        switch mutation.kind {
        case .childList:
            for added in mutation.addedNodes {
                guard let n = added as? HeadlessNode, n.justKind == .element, n.isConnected else { continue }
                if !(insertingOwnScript && n.localName == "script") { emit(.elementInserted(describe(n))) }
                // Images in the inserted subtree start loading, as they do when a page puts them in its document.
                var stack: [HeadlessNode] = [n]
                while let e = stack.popLast() {
                    if e.justKind == .element, e.localName == "img" { loadImage(e, force: false) }
                    var child = e.first
                    while let k = child { stack.append(k); child = k.next }
                }
            }
        case .attributes:
            if let n = mutation.target as? HeadlessNode, n.localName == "img", mutation.attributeName == "src", n.isConnected {
                loadImage(n, force: true)
            }
        default:
            break
        }
    }

    private func loadImage(_ node: HeadlessNode, force: Bool) {
        guard let src = node.attribute("src"), !src.isEmpty,
              let url = URL(string: src, relativeTo: URL(string: document.justBaseURL))?.absoluteString else { return }
        if !force && node.imageSource == url { return }
        node.imageSource = url
        node.imageComplete = false
        node.imageWidth = 0; node.imageHeight = 0
        guard url.hasPrefix("http://") || url.hasPrefix("https://") else { return }
        network.loadSubresource(url, kind: .image, accept: "image/*,*/*;q=0.8") { [weak self, weak node] result in
            guard let self else { return }
            self.post {
                guard let node, node.imageSource == url, let c = self.ctx else { return }
                node.imageComplete = true
                var ok = false
                if case .success(let r) = result, (200..<300).contains(r.status), !r.body.isEmpty {
                    let size = PageNetwork.imageSize(r.body)
                    let type = r.headers.first { $0.name.lowercased() == "content-type" }?.value.lowercased() ?? ""
                    ok = size.width > 0 || type.hasPrefix("image/")
                    node.imageWidth = size.width; node.imageHeight = size.height
                }
                c.dispatchHostEvent(JustHostEvent(.event, ok ? "load" : "error"), target: node)
            }
        }
    }

    // MARK: - Loading scripts

    func start(_ scripts: [WebSDKScript]) async throws {
        for script in scripts { try await run(script) }
        let _: Bool = try await perform { [self] done in
            // The end of a page load, in the order a browser fires it.
            let c = ctx!
            timing.mark(.domInteractive)
            c.setDocumentReadyState(.interactive)
            timing.mark(.domContentLoadedEventStart)
            c.dispatchHostEvent(JustHostEvent(.event, "DOMContentLoaded", bubbles: true), target: document)
            timing.mark(.domContentLoadedEventEnd)
            timing.mark(.domComplete)
            c.setDocumentReadyState(.complete)
            timing.mark(.loadEventStart)
            c.dispatchHostEvent(JustHostEvent(.event, "load"), target: nil, legacyTargetOverride: true)
            timing.mark(.loadEventEnd)
            c.navigationTimingDidFinish()
            var pageshow = JustHostEvent(.pageTransition, "pageshow")
            pageshow.persisted = false
            c.dispatchHostEvent(pageshow, target: nil)
            done(.success(true))
        }
        finishedLoading()
    }

    private func finishedLoading() { lock.lock(); loading = false; lock.unlock() }

    /// Runs one more script in this page, after the ones already loaded (an SDK's plugin, the app's own glue).
    public func load(_ script: WebSDKScript) async throws {
        try await run(script)
    }

    private func run(_ script: WebSDKScript) async throws {
        var url: String? = nil
        var text = ""
        switch script.source {
        case .url(let u):
            guard let resolved = URL(string: u, relativeTo: URL(string: pageURL))?.absoluteString else {
                throw WebSDKError.scriptLoadFailed(u)
            }
            url = resolved
        case .file(let file):
            guard let contents = try? String(contentsOf: file, encoding: .utf8) else {
                throw WebSDKError.scriptLoadFailed(file.path)
            }
            text = contents
        case .text(let source):
            text = source
        case .bytecode(let file, let source):
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
                if let source { return try await run(WebSDKScript(.file(source), attributes: script.attributes)) }
                throw WebSDKError.scriptLoadFailed(file.path)
            }
            let loaded: Bool = try await perform { [self] done in
                let c = ctx!
                do {
                    // A file of another instruction set runs the source stored in it; a stripped one is refused
                    // before anything runs (then: `source`).
                    let value = try c.eval(bytecode: data, filename: file.lastPathComponent)
                    if value.isException { emit(.error(takeScriptError())) } else { c.release(value) }
                    done(.success(true))
                } catch {
                    done(.success(false))
                }
            }
            if loaded { return }
            guard let source else { throw WebSDKError.scriptLoadFailed("\(file.path) (bytecode not runnable by this build and no source)") }
            return try await run(WebSDKScript(.file(source), attributes: script.attributes))
        }
        let attributes = WebSDKValue.object(script.attributes.mapValues { .string($0) }).json
        let ok: Bool = try await perform { [self] done in
            let token = newToken()
            pendingScripts[token] = { done(.success($0)) }
            insertingOwnScript = true
            let r = callGlue("loadScript", [.string(token), url.map { .string($0) } ?? .null, .string(text),
                                            .string(attributes), .bool(script.isModule)])
            insertingOwnScript = false
            if r.isException {
                pendingScripts[token] = nil
                done(.failure(WebSDKError.script(takeScriptError())))
            }
            ctx.release(r)
        }
        if !ok { throw WebSDKError.scriptLoadFailed(url ?? "inline script") }
    }

    // MARK: - Calling into the script

    /// Evaluates `source` in the page and returns its completion value. A promise is awaited.
    @discardableResult
    public func evaluate(_ source: String) async throws -> WebSDKValue {
        try await perform { [self] done in
            let c = ctx!
            let value = c.eval(source: source, filename: "evaluate.js")
            if value.isException { done(.failure(WebSDKError.script(takeScriptError()))); return }
            defer { c.release(value) }
            finish(token: newToken(), callGlue: { token in self.callGlue("settle", [.string(token), .value(value)]) }, done)
        }
    }

    /// Calls a function of the page by its path from the global object (`"analytics.track"`, `"sdk.client.send"`),
    /// with `this` set to the object it is a member of. A returned promise is awaited.
    @discardableResult
    public func call(_ function: String, _ arguments: [WebSDKValue] = []) async throws -> WebSDKValue {
        let json = WebSDKValue.array(arguments).json
        return try await perform { [self] done in
            finish(token: newToken(), callGlue: { token in
                self.callGlue("call", [.string(token), .string(function), .string(json)])
            }, done)
        }
    }

    /// A bridge helper answers with JSON text (done) or undefined (a promise is pending under `token`).
    private func finish(token: String, callGlue: (String) -> JustValue, _ done: @escaping (Result<WebSDKValue, Error>) -> Void) {
        pendingCalls[token] = done
        let r = callGlue(token)
        defer { ctx.release(r) }
        if r.isException {
            pendingCalls[token] = nil
            done(.failure(WebSDKError.script(takeScriptError())))
        } else if !r.isUndefinedValue {
            pendingCalls[token] = nil
            done(.success(ctx.string(of: r).flatMap { WebSDKValue(json: $0) } ?? .null))
        }
    }

    // MARK: - Events in, listeners, native functions

    /// Subscribes to a DOM event of the page. `target` is `"window"`, `"document"`, `"body"` or a CSS selector.
    /// The handler receives the event's data fields (`detail` of a CustomEvent, `data` of a message…).
    @discardableResult
    public func addEventListener(_ type: String, on target: String = "window",
                                 handler: @escaping @Sendable (WebSDKValue) -> Void) -> WebSDKListener {
        let token = newToken()
        post { [self] in
            listeners[token] = (target, type, handler)
            let r = callGlue("listen", [.string(token), .string(target), .string(type)])
            if r.isException {
                listeners[token] = nil
                emit(.error(takeScriptError()))
            }
            ctx.release(r)
        }
        return WebSDKListener(token: token, sdk: self)
    }

    func removeListener(_ token: String) {
        post { [self] in
            listeners[token] = nil
            let r = callGlue("unlisten", [.string(token)])
            if r.isException { ctx.release(ctx.takeException()) }
            ctx.release(r)
        }
    }

    /// Dispatches a CustomEvent at `target` (`"window"`, `"document"`, `"body"` or a CSS selector).
    public func dispatchEvent(_ type: String, on target: String = "window", detail: WebSDKValue = .null) {
        post { [self] in
            let r = callGlue("dispatch", [.string(target), .string(type), .string(detail.json)])
            if r.isException { emit(.error(takeScriptError())) }
            ctx.release(r)
        }
    }

    /// Receives `JustBridge.postMessage(name, body)` and makes `webkit.messageHandlers.<name>.postMessage(body)`
    /// exist in the page, for scripts written to talk to an iOS host. Messages are also `.message` events.
    public func addMessageHandler(_ name: String, handler: @escaping @Sendable (WebSDKValue) -> Void) {
        lock.lock(); messageHandlers[name] = handler; lock.unlock()
        post { [self] in
            let r = callGlue("installHandler", [.string(name)])
            if r.isException { emit(.error(takeScriptError())) }
            ctx.release(r)
        }
    }

    /// Makes a native function callable from the page at `path` (`"getDeviceToken"`, `"app.config.get"`): the script
    /// calls it like any function and gets the returned value. `function` runs on the page's JS thread while the
    /// script waits: keep it quick and thread-safe.
    public func expose(_ path: String, function: @escaping @Sendable ([WebSDKValue]) -> WebSDKValue) {
        post { [self] in
            let c = ctx!
            let native = c.makeFunction(name: path, length: 1) { c, _, args in
                let json = args.count > 0 ? (c.string(of: args[0]) ?? "[]") : "[]"
                let result = function(WebSDKValue(json: json)?.arrayValue ?? [])
                return c.string(result.json)
            }
            let r = callGlue("expose", [.string(path), .value(native)])
            c.release(native)
            if r.isException { emit(.error(takeScriptError())) }
            c.release(r)
        }
    }

    // MARK: - App state

    /// `document.visibilityState` (and the `visibilitychange` event when it changes). Going hidden is the moment
    /// analytics SDKs flush their queues.
    public func setVisible(_ visible: Bool) {
        post { [self] in ctx.setDocumentVisibility(visible ? .visible : .hidden) }
    }

    /// `navigator.onLine` and the `online` / `offline` events.
    public func setOnline(_ online: Bool) {
        post { [self] in
            let window = ctx.window
            guard window.navigator.onLine != online else { return }
            window.navigator.onLine = online
            let r = callGlue("setOnline", [.bool(online)])
            if r.isException { ctx.release(ctx.takeException()) }
            ctx.release(r)
        }
    }

    /// The page's cookies as `document.cookie` shows them.
    public func cookies() async throws -> String {
        try await perform { [self] done in
            done(.success(cookieJar.documentCookie(for: URL(string: pageURL)!)))
        }
    }

    /// Fires `pagehide` (what a tab does when it goes away), lets the script's last requests start, then stops the
    /// page's thread and frees its heap. Events stop; pending `call` / `evaluate` throw `WebSDKError.closed`.
    public func close() {
        lock.lock()
        let already = closed
        lock.unlock()
        if already { return }
        let posted = port.post { [self] _ in
            guard !stopping, let c = ctx else { return }
            c.setDocumentVisibility(.hidden)
            var pagehide = JustHostEvent(.pageTransition, "pagehide")
            pagehide.persisted = false
            c.dispatchHostEvent(pagehide, target: nil)
            stopWhenQuiet(deadline: Date().addingTimeInterval(3))
        }
        if posted { host?.forget(self) }
        lock.lock(); closed = true; lock.unlock()
    }
}

nonisolated extension WebSDK {
    /// After `pagehide`: the script's last beacons get up to the deadline to be answered, then the thread stops.
    fileprivate func stopWhenQuiet(deadline: Date) {
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(30)) { [self] in
            _ = port.post { [self] _ in
                if network.inFlight == 0 || Date() >= deadline { stopping = true } else { stopWhenQuiet(deadline: deadline) }
            }
        }
    }
}

// MARK: - Small hosts

/// `JustMemoryCookieJar` wants its change callback at init, before the page that listens exists.
nonisolated private final class CookieChange: @unchecked Sendable {
    var handler: ((Bool) -> Void)?
}

/// Navigation and dialogs of a page nobody sees: reported, never performed.
nonisolated final class PageWindowHost: JustNavigationHost, JustDialogHost {
    let emit: (WebSDKEvent) -> Void
    init(emit: @escaping (WebSDKEvent) -> Void) { self.emit = emit }

    func navigate(to url: String, kind: JustNavigationKind) { emit(.navigation(kind: .navigate, url: url)) }
    func sessionHistoryChanged(url: String, kind: JustNavigationKind) { emit(.navigation(kind: .history, url: url)) }
    func traverseHistory(by delta: Int) {}
    func openWindow(url: String, target: String, features: String) { emit(.navigation(kind: .open, url: url)) }

    func alert(_ message: String) { emit(.dialog(kind: .alert, message: message)) }
    func confirm(_ message: String) -> Bool { emit(.dialog(kind: .confirm, message: message)); return false }
    func prompt(_ message: String, defaultValue: String) -> String? { emit(.dialog(kind: .prompt, message: message)); return nil }
    func print() { emit(.dialog(kind: .print, message: "")) }
}

nonisolated final class PageFrameScheduler: JustFrameScheduler {
    let schedule: () -> Void
    init(schedule: @escaping () -> Void) { self.schedule = schedule }
    func scheduleAnimationFrame() { schedule() }
}

/// ES modules (`<script type="module">`, `import()`) fetch through the page's network like any other script.
nonisolated final class PageModuleHost: JustModuleFetchHost {
    let network: PageNetwork
    init(network: PageNetwork) { self.network = network }

    func fetchModule(_ request: JustModuleFetchRequest, completion: @escaping (JustModuleFetchResult) -> Void) {
        let done = UncheckedSendableBox(completion)
        network.loadSubresource(request.url, kind: .script, accept: "*/*") { result in
            switch result {
            case .success(let r) where (200..<300).contains(r.status):
                let type = r.headers.first { $0.name.lowercased() == "content-type" }?.value
                done.value(.success(source: PageNetwork.scriptText(r), url: r.url, mimeType: type))
            case .success(let r):
                done.value(.failure(message: "HTTP \(r.status)"))
            case .failure(let f):
                done.value(.failure(message: f.message))
            }
        }
    }
}

nonisolated final class UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

nonisolated extension JustValue {
    var isException: Bool { kind == .exception }
    var isUndefinedValue: Bool { kind == .undefined }
}


/// The page's navigation timing. Only the page thread touches it.
private final class PageTiming: @unchecked Sendable {
    let start = (Date().timeIntervalSince1970 * 1000).rounded(.down)
    var name = ""
    private var milestones: [JustNavigationTimingPhase: Double] = [
        .fetchStart: 0, .domainLookupStart: 0, .domainLookupEnd: 0, .connectStart: 0, .connectEnd: 0,
        .requestStart: 0, .responseStart: 0, .responseEnd: 0, .domLoading: 0,
    ]

    func mark(_ phase: JustNavigationTimingPhase) {
        milestones[phase] = max(0, Date().timeIntervalSince1970 * 1000 - start)
    }

    func snapshot() -> JustNavigationTimingSnapshot {
        JustNavigationTimingSnapshot(name: name, milestones: milestones)
    }
}
