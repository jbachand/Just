// ModuleLoader.swift — BRG-17: the HTML host module loader over CORE-22's module records (Runtime/Module*.swift).
//
//   ctx.installModuleLoader(host: myFetcher)                          // import() and <script type=module> fetch
//   ctx.registerImportMap(text, baseURL: documentURL)                 // <script type=importmap>
//   justRunModuleScript(ctx, url: "https://x/app.mjs") { ran in ... } // DOM-09: true = `load`, false = `error`
//
// HTML 8.1.4 / 8.1.5 / 8.1.6 as a host of ECMA-262's module records:
//  - resolution: "resolve a module specifier" against the referring script's base URL (the module's response URL,
//    the document's base URL for classic scripts / inline module scripts) through the realm's import map
//    (Host/ImportMap.swift: parse / merge / resolved module set / integrity);
//  - the module map, per realm, keyed by (request URL, module type): fetching / fetched / failed; each URL is
//    fetched once, every waiter is told;
//  - fetching goes through the PUBLIC async `JustModuleFetchHost`: it is called on the runtime thread, may answer on
//    any thread at any time; the answer is posted back as a host task (JustRuntime.taskPort), so module code only
//    runs inside the event loop;
//  - MIME checks: a JavaScript module needs a JavaScript MIME type essence, a JSON module (`with {type: "json"}`) a
//    JSON MIME type; a mismatch is a fetch failure (null module script). A host that answers with no MIME type is
//    trusted (file: / app bundles);
//  - "fetch the descendants": a fetched JS module is compiled at once (CORE-22 registers it under its response URL)
//    to read its requests; each is resolved and fetched in parallel. Parse errors and resolution failures are NOT
//    held as JS values: the synchronous CORE-22 loader (`JustModuleRegistry.loader`, served from the module map)
//    meets them again at LoadRequestedModules and throws the same error then, so the import / script reports it;
//  - import() is routed here (`JustModuleRegistry.asyncImport`): resolve, fetch the graph, then CORE-22's
//    ContinueDynamicImport (load / link / evaluate one job later) settles the promise;
//  - import.meta = { url, resolve } (HTML HostGetImportMetaProperties);
//  - <script type=module>: `justFetchModuleScript` (external or inline) then `justRunModuleScript`, or the
//    one-call `justRunModuleScript(ctx, url:/source:, ...)`; errors to rethrow / evaluation rejections are reported
//    (JustRuntime.onError, HTML "report an exception"); a fetch failure returns false so DOM-09 fires `error`.
//
// Ported from JeffJS JeffJSDynamicImportBridge.swift (specifier rules, texts) and the app's module bundler
// (JSScriptEngine.swift buildModuleUnitsOffMain, ModuleImportMap.swift, WebWorkersGlue "Importing a module script
// failed."): the bundling / `__nativeModules` / `window.__dynamicImport` path is gone (D105): one module system.
// Texts: "Importing a module script failed." (TypeError, a failed fetch, app), "Module name, 'x' does not resolve to
// a valid URL." (TypeError, JeffJS), import map texts (app). Not done: modulepreload, worker module scripts' fetch
// options, CSS / Wasm module types, `import source` / `import defer`.

import Foundation

// MARK: - Public host API

/// One module fetch the host performs (HTML "fetch a single module script").
nonisolated public struct JustModuleFetchRequest {
    /// The URL to fetch (absolute, serialized).
    public let url: String
    /// "script" (JavaScript module) or "json" (JSON module): the request destination.
    public let destination: String
    /// "javascript" or "json".
    public let moduleType: String
    /// The referring module's URL, or the document's base URL (nil when none).
    public let referrer: String?
    /// Integrity metadata from the import map ("" = none).
    public let integrity: String
    /// "omit", "same-origin" (module script default) or "include".
    public let credentials: String
    /// True for a module script's own URL or an import() target; false for a static import.
    public let isTopLevel: Bool
}

/// The host's answer.
nonisolated public enum JustModuleFetchResult {
    /// The body as text. `url` = the response URL after redirects (nil: the request URL); `mimeType` = the
    /// Content-Type (nil: not known, accepted as the requested type).
    case success(source: String, url: String?, mimeType: String?)
    /// A network error / non-ok status / blocked request (the module script is null). `message` is for diagnostics.
    case failure(message: String)
}

/// The embedder's module fetcher. `fetchModule` is called on the runtime thread; `completion` may be called on any
/// thread, once, at any time (also before `fetchModule` returns). The result is processed in a later host task.
nonisolated public protocol JustModuleFetchHost: AnyObject {
    func fetchModule(_ request: JustModuleFetchRequest, completion: @escaping (JustModuleFetchResult) -> Void)
}

/// Fetch options of a <script type=module> (from its attributes).
nonisolated public struct JustModuleScriptOptions {
    /// "omit", "same-origin" or "include" (`crossorigin`: absent/anonymous = same-origin, use-credentials = include).
    public var credentials: String
    /// The script's `integrity` attribute ("" = none; the import map's entry is used for imports).
    public var integrity: String
    public init(credentials: String = "same-origin", integrity: String = "") {
        self.credentials = credentials; self.integrity = integrity
    }
}

/// A fetched module script (HTML "module script"): null when its graph failed to fetch.
nonisolated public final class JustModuleScript {
    /// The script's base URL (its response URL, or the document base URL for an inline script).
    public let baseURL: String
    /// The fetch failed somewhere in the graph: run it = fire `error` (HTML: the script's result is null).
    public internal(set) var isNull: Bool = false
    /// Why the fetch failed (diagnostics).
    public internal(set) var failureReason: String?
    /// External: the map key (request URL); inline: the source text.
    let requestURL: String?
    let inlineSource: String?
    /// The inline script's record (not in the module map), nil after a parse error.
    var inlineRecord: JustModuleRecord?
    weak var context: JustContext?

    init(baseURL: String, requestURL: String?, inlineSource: String?, context: JustContext) {
        self.baseURL = baseURL; self.requestURL = requestURL; self.inlineSource = inlineSource; self.context = context
    }
}

/// Text of the TypeError an import() of a failed fetch rejects with (the app's WebWorkersGlue text).
nonisolated let justModuleFetchFailedText = "Importing a module script failed."

// MARK: - Per-realm loader state

/// One realm's HTML module loader (`JustHostState.moduleLoader`).
nonisolated final class JustModuleLoaderState {
    enum Entry {
        case fetching([() -> Void])
        /// `url` = response URL (the record's URL), `json` = a JSON module.
        case fetched(url: String, text: String)
        case failed(String)
    }

    weak var ctx: JustContext?
    var host: JustModuleFetchHost?
    var importMap = JustImportMap()
    var resolvedSet: [JustImportMap.Resolved] = []
    var map: [String: Entry] = [:]
    /// import() promises waiting for their graph (owned).
    var pending: [Int: JustValue] = [:]
    var nextPending = 0
    var onWarning: ((String) -> Void)?
    var released = false

    init(ctx: JustContext, host: JustModuleFetchHost) { self.ctx = ctx; self.host = host }

    static func key(_ url: String, json: Bool) -> String { json ? url + "\u{0}json" : url }

    func release(_ h: JustHeapPtr) {
        released = true
        for (_, p) in pending { justFree(h, p) }
        pending = [:]
        map = [:]
        host = nil
    }

    func warn(_ s: String) { onWarning?(s) }

    /// The document base URL (`JustContext.baseURL`), else about:blank.
    var documentBase: WHATWGURL {
        if let c = ctx, let b = justHostStateIfAny(c.realm)?.fetchBaseURL, let u = WHATWGURL.parse(b, base: nil as WHATWGURL?) { return u }
        return WHATWGURL.parse("about:blank", base: nil as WHATWGURL?)!
    }

    func resolve(_ specifier: String, base: WHATWGURL) -> Result<WHATWGURL, JustImportMap.Failure> {
        importMap.resolve(specifier, baseURL: base, resolved: &resolvedSet)
    }

    // MARK: fetch a single module script

    func fetchSingle(_ url: WHATWGURL, json: Bool, referrer: String?, topLevel: Bool, credentials: String,
                     integrity: String?, _ done: @escaping () -> Void) {
        let href = url.href
        let k = Self.key(href, json: json)
        switch map[k] {
        case .fetched?, .failed?: done(); return
        case .fetching(let w)?: map[k] = .fetching(w + [done]); return
        case nil: break
        }
        guard let host, let ctx else { map[k] = .failed("no module fetch host"); done(); return }
        map[k] = .fetching([done])
        let req = JustModuleFetchRequest(url: href, destination: json ? "json" : "script", moduleType: json ? "json" : "javascript",
                                         referrer: referrer, integrity: integrity ?? importMap.integrity(for: url),
                                         credentials: credentials, isTopLevel: topLevel)
        let port = ctx.owner.taskPort
        host.fetchModule(req) { [weak self] result in
            port.post { _ in self?.finish(k, href: href, json: json, result) }
        }
    }

    /// The host answered (runtime thread, in a host task).
    func finish(_ k: String, href: String, json: Bool, _ result: JustModuleFetchResult) {
        guard !released, let ctx, case .fetching(let waiters)? = map[k] else { return }
        switch result {
        case .failure(let m):
            map[k] = .failed(m)
        case .success(let text, let rurl, let mime):
            let final = rurl.flatMap { WHATWGURL.parse($0, base: nil as WHATWGURL?)?.href } ?? href
            if let mime, !(json ? justIsJSONMIMEType(mime) : justIsJavaScriptMIMEType(mime)) {
                let m = "'\(justMIMEEssence(mime))' is not a valid \(json ? "JSON" : "JavaScript") MIME type."
                warn(m)
                map[k] = .failed(m)
            } else {
                map[k] = .fetched(url: final, text: text)
                if !json { ctx.moduleLoaderCompileForGraph(url: final, text: text) }
            }
        }
        for w in waiters { w() }
    }

    // MARK: fetch the descendants

    /// Fetches the graph rooted at `url` (each module once); `done(failure)` when every module is in, nil = ok.
    func fetchGraph(_ url: WHATWGURL, json: Bool, referrer: String?, credentials: String, integrity: String?,
                    inline: JustModuleRecord? = nil, _ done: @escaping (String?) -> Void) {
        var visited = Set<String>()
        var outstanding = 0
        var failure: String?
        var finished = false
        func settle() {
            outstanding -= 1
            if outstanding == 0 && !finished { finished = true; done(failure) }
        }
        func descend(_ m: JustModuleRecord) {
            guard let ctx else { return }
            let base = WHATWGURL.parse(m.url, base: nil as WHATWGURL?) ?? documentBase
            for i in m.code.requests.indices {
                guard let cjson = ctx.moduleLoaderRequestType(m, i) else { continue }   // an attribute error: at link
                guard case .success(let u) = resolve(m.specifier(ctx.h, i), base: base) else { continue }
                visit(u, cjson, referrer: m.url, top: false)
            }
        }
        func visit(_ u: WHATWGURL, _ j: Bool, referrer: String?, top: Bool) {
            let k = Self.key(u.href, json: j)
            guard visited.insert(k).inserted else { return }
            outstanding += 1
            fetchSingle(u, json: j, referrer: referrer, topLevel: top, credentials: credentials,
                        integrity: top ? integrity : nil) { [weak self] in
                guard let self else { return }
                switch self.map[k] {
                case .failed(let m)?: if failure == nil { failure = m }
                case .fetched(let furl, _)? where !j:
                    if let c = self.ctx, let rec = c.moduleLoaderRegistry.byURL[furl] { descend(rec) }
                default: break
                }
                settle()
            }
        }
        outstanding += 1
        if let inline { descend(inline) } else { visit(url, json, referrer: referrer, top: true) }
        settle()
    }

    // MARK: import()

    func dynamicImport(_ specifier: String, referrer: String?, type: String?, promise p: JustValue) {
        guard let ctx else { return }
        let h = ctx.h
        let base = referrer.flatMap { WHATWGURL.parse($0, base: nil as WHATWGURL?) } ?? documentBase
        let json = type == "json"
        let url: WHATWGURL
        switch resolve(specifier, base: base) {
        case .failure(let f):
            let e = justModuleError(h, .typeError, f.message)
            justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e.value)
            return
        case .success(let u): url = u
        }
        let id = nextPending; nextPending += 1
        pending[id] = justDupped(p)
        fetchGraph(url, json: json, referrer: referrer ?? base.href, credentials: "same-origin", integrity: nil) { [weak self] failure in
            guard let self, let ctx = self.ctx, let p = self.pending.removeValue(forKey: id) else { return }
            let h = ctx.h
            defer { justFree(h, p) }
            ctx.moduleLoaderInRealm {
                if failure != nil {
                    let e = justModuleError(h, .typeError, justModuleFetchFailedText)
                    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e.value)
                    return
                }
                do {
                    let m = try ctx.moduleLoaderRecord(self, url.href, json: json)
                    justContinueDynamicImport(h, p, m)
                } catch let e as JustModuleThrow {
                    if !e.value.isException { justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e.value) }
                } catch {}
            }
        }
    }
}

// MARK: - MIME types

/// MIME Sniffing "essence" (type/subtype, lowercased, parameters dropped).
nonisolated func justMIMEEssence(_ mime: String) -> String {
    let base = mime.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    return base.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r")).lowercased()
}

/// MIME Sniffing "JavaScript MIME type essence match" (JeffJS JeffJSDOMBridge+Scripts.swift's list).
nonisolated let justJavaScriptMIMETypes: Set<String> = [
    "application/ecmascript", "application/javascript", "application/x-ecmascript",
    "application/x-javascript", "text/ecmascript", "text/javascript", "text/javascript1.0",
    "text/javascript1.1", "text/javascript1.2", "text/javascript1.3", "text/javascript1.4",
    "text/javascript1.5", "text/jscript", "text/livescript", "text/x-ecmascript",
    "text/x-javascript",
]

nonisolated func justIsJavaScriptMIMEType(_ mime: String) -> Bool { justJavaScriptMIMETypes.contains(justMIMEEssence(mime)) }

/// MIME Sniffing "JSON MIME type": application/json, text/json, or a subtype ending in "+json".
nonisolated func justIsJSONMIMEType(_ mime: String) -> Bool {
    let e = justMIMEEssence(mime)
    if e == "application/json" || e == "text/json" { return true }
    guard let slash = e.firstIndex(of: "/") else { return false }
    return e[e.index(after: slash)...].hasSuffix("+json")
}

// MARK: - Reporting

/// Rejection of a module script's evaluation promise: report the exception (HTML "run a module script").
nonisolated let justModuleScriptReportCont: JustReactionFn = { hp, value, rejected, _ in
    guard rejected else { return }
    let h = justHeapOf(hp)
    if let hook = h.pointee.errorHook { hook(UnsafeMutableRawPointer(h), value, nil) }
}

/// A thrown completion reported and freed (a termination is left pending).
nonisolated func justModuleReport(_ h: JustHeapPtr, _ e: JustModuleThrow) {
    if e.value.isException { return }
    if let hook = h.pointee.errorHook { hook(UnsafeMutableRawPointer(h), e.value.bits, nil) }
    justFree(h, e.value)
}

// MARK: - JustContext API

nonisolated extension JustContext {

    /// Installs the HTML module loader on this realm: import() and module scripts fetch through `host`; import.meta
    /// gets `url` and `resolve`. Replaces CORE-22's synchronous `setModuleLoader` / `setImportMetaHook` for this
    /// realm. `onWarning` receives import map / MIME diagnostics (console warnings in a browser).
    public func installModuleLoader(host: JustModuleFetchHost, onWarning: ((String) -> Void)? = nil) {
        live()
        let s = justHostState(realm)
        if let old = s.moduleLoader { old.release(h) }
        let st = JustModuleLoaderState(ctx: self, host: host)
        st.onWarning = onWarning
        s.moduleLoader = st
        let reg = moduleLoaderRegistry
        reg.loader = { [weak st] spec, ref, type in
            guard let st else { return .failure(type: .typeError, message: justModuleFetchFailedText) }
            let base = ref.flatMap { WHATWGURL.parse($0, base: nil as WHATWGURL?) } ?? st.documentBase
            let url: WHATWGURL
            switch st.resolve(spec, base: base) {
            case .failure(let f): return .failure(type: .typeError, message: f.message)
            case .success(let u): url = u
            }
            switch st.map[JustModuleLoaderState.key(url.href, json: type == "json")] {
            case .fetched(let furl, let text)?: return .source(url: furl, text: text)
            default: return .failure(type: .typeError, message: justModuleFetchFailedText)
            }
        }
        reg.asyncImport = { [weak st] spec, ref, type, p in
            st?.dynamicImport(spec, referrer: ref, type: type, promise: p)
        }
        reg.metaHook = { [weak st, weak self] url, meta in
            guard let self else { return }
            _ = self.define(meta, "url", self.string(url))
            let f = self.makeFunction(name: "resolve", length: 1) { [weak st] c, _, args in
                guard let st else { return c.throwTypeError(justModuleFetchFailedText) }
                let sv = args.count > 0 ? args[0] : .undefined
                let str = justToString(c.h, sv)
                if str.isException { return .exception }
                let spec = justToSwiftString(c.h, str) ?? ""
                justFree(c.h, str)
                let base = WHATWGURL.parse(url, base: nil as WHATWGURL?) ?? st.documentBase
                switch st.resolve(spec, base: base) {
                case .failure(let f): return c.throwTypeError(f.message)
                case .success(let u): return c.string(u.href)
                }
            }
            _ = self.define(meta, "resolve", f)
        }
    }

    /// HTML "register an import map" (a `<script type=importmap>`'s text, parsed against `baseURL`, default
    /// `JustContext.baseURL`): merged into the realm's import map. A parse failure is reported as an exception
    /// (JustRuntime.onError) and returned as "SyntaxError: ..." / "TypeError: ..."; nil = registered.
    @discardableResult
    public func registerImportMap(_ text: String, baseURL: String? = nil) -> String? {
        live()
        guard let st = justHostStateIfAny(realm)?.moduleLoader else { return "TypeError: no module loader is installed" }
        let base = baseURL.flatMap { WHATWGURL.parse($0, base: nil as WHATWGURL?) } ?? st.documentBase
        switch JustImportMap.parse(text, baseURL: base, warn: st.warn) {
        case .failure(let f):
            let e = justModuleError(h, f.kind == .syntaxError ? .syntaxError : .typeError, f.message)
            justModuleReport(h, e)
            return (f.kind == .syntaxError ? "SyntaxError: " : "TypeError: ") + f.message
        case .success(let m):
            st.importMap.merge(m, resolved: st.resolvedSet, warn: st.warn)
            return nil
        }
    }

    /// HTML "resolve a module specifier" against `referrer` (a module URL; nil = the document base URL) with this
    /// realm's import map: the URL, or nil + `error` = the TypeError text.
    public func resolveModuleSpecifier(_ specifier: String, referrer: String? = nil) -> (url: String?, error: String?) {
        live()
        guard let st = justHostStateIfAny(realm)?.moduleLoader else { return (nil, "no module loader is installed") }
        let base = referrer.flatMap { WHATWGURL.parse($0, base: nil as WHATWGURL?) } ?? st.documentBase
        switch st.resolve(specifier, base: base) {
        case .failure(let f): return (nil, f.message)
        case .success(let u): return (u.href, nil)
        }
    }

    // MARK: internals

    var moduleLoaderRegistry: JustModuleRegistry {
        let r = justModuleRegistry(realm)
        if r.codeCache == nil {   // modules run from the runtime's code cache (API/ScriptCodeCache.swift)
            r.codeCache = { [weak rt = owner] in
                guard let rt, let c = rt.scriptCodeCache else { return nil }
                return (c, rt.options.passes)
            }
        }
        return r
    }

    func moduleLoaderInRealm(_ body: () -> Void) {
        let saved = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, saved) }
        body()
    }

    /// A fetched JS module is compiled now (registered under `url`) so its requests can be fetched; a parse error
    /// is dropped here and thrown again when the graph is loaded.
    func moduleLoaderCompileForGraph(url: String, text: String) {
        let reg = moduleLoaderRegistry
        if reg.byURL[url] != nil { return }
        moduleLoaderInRealm {
            do { _ = try reg.compile(h, url: url, source: text) }
            catch let e as JustModuleThrow { if !e.value.isException { justFree(h, e.value) } }
            catch {}
        }
    }

    /// Request `i`'s module type: false = JavaScript, true = JSON, nil = unsupported attributes (fails at load).
    func moduleLoaderRequestType(_ m: JustModuleRecord, _ i: Int) -> Bool? {
        guard i < m.code.requestAttributes.count else { return false }
        var json = false
        for (k, v) in m.code.requestAttributes[i] {
            guard justAtomToSwiftString(h, k) == "type", justAtomToSwiftString(h, v) == "json" else { return nil }
            json = true
        }
        return json
    }

    /// The record of the fetched module at request URL `href` (compiled again to throw its parse error).
    func moduleLoaderRecord(_ st: JustModuleLoaderState, _ href: String, json: Bool) throws -> JustModuleRecord {
        guard case .fetched(let url, let text)? = st.map[JustModuleLoaderState.key(href, json: json)] else {
            throw justModuleError(h, .typeError, justModuleFetchFailedText)
        }
        return try moduleLoaderRegistry.record(h, url: url, text: text, json: json)
    }
}

// MARK: - <script type=module> (DOM-09's entry points)

/// HTML "fetch an external module script graph": `url` is resolved against `baseURL` (default the document base
/// URL). `completion` runs on the runtime thread (in a host task, or at once when the graph is already in the
/// module map) with the module script; `isNull` = fire `error` at the element.
nonisolated public func justFetchModuleScript(_ ctx: JustContext, url: String, baseURL: String? = nil,
                                  options: JustModuleScriptOptions = .init(),
                                  completion: @escaping (JustModuleScript) -> Void) {
    ctx.live()
    guard let st = justHostStateIfAny(ctx.realm)?.moduleLoader else {
        let s = JustModuleScript(baseURL: url, requestURL: url, inlineSource: nil, context: ctx)
        s.isNull = true; s.failureReason = "no module loader is installed"
        completion(s); return
    }
    let base = baseURL.flatMap { WHATWGURL.parse($0, base: nil as WHATWGURL?) } ?? st.documentBase
    guard let u = WHATWGURL.parse(url, base: base) else {
        let s = JustModuleScript(baseURL: url, requestURL: url, inlineSource: nil, context: ctx)
        s.isNull = true; s.failureReason = "invalid URL"
        completion(s); return
    }
    let integrity = options.integrity.isEmpty ? nil : options.integrity
    st.fetchGraph(u, json: false, referrer: base.href, credentials: options.credentials, integrity: integrity) { [weak st] failure in
        var final = u.href
        if case .fetched(let f, _)? = st?.map[JustModuleLoaderState.key(u.href, json: false)] { final = f }
        let s = JustModuleScript(baseURL: final, requestURL: u.href, inlineSource: nil, context: ctx)
        if let failure { s.isNull = true; s.failureReason = failure }
        completion(s)
    }
}

/// HTML "fetch an inline module script graph": `source` with base URL `baseURL` (default the document base URL;
/// also its import.meta.url). The inline script is not put in the module map.
nonisolated public func justFetchModuleScript(_ ctx: JustContext, source: String, baseURL: String? = nil,
                                  options: JustModuleScriptOptions = .init(),
                                  completion: @escaping (JustModuleScript) -> Void) {
    ctx.live()
    guard let st = justHostStateIfAny(ctx.realm)?.moduleLoader else {
        let s = JustModuleScript(baseURL: baseURL ?? "about:blank", requestURL: nil, inlineSource: source, context: ctx)
        s.isNull = true; s.failureReason = "no module loader is installed"
        completion(s); return
    }
    let base = baseURL.flatMap { WHATWGURL.parse($0, base: nil as WHATWGURL?) } ?? st.documentBase
    let s = JustModuleScript(baseURL: base.href, requestURL: nil, inlineSource: source, context: ctx)
    ctx.moduleLoaderInRealm {
        do { s.inlineRecord = try ctx.moduleLoaderRegistry.compile(ctx.h, url: base.href, source: source, register: false) }
        catch let e as JustModuleThrow { if !e.value.isException { justFree(ctx.h, e.value) } }
        catch {}
    }
    guard let rec = s.inlineRecord else { completion(s); return }        // parse error: reported when run
    st.fetchGraph(base, json: false, referrer: base.href, credentials: options.credentials, integrity: nil, inline: rec) { failure in
        if let failure { s.isNull = true; s.failureReason = failure }
        completion(s)
    }
}

/// HTML "run a module script": false = the script is null (the caller fires `error`); true = it ran (the caller
/// fires `load` for an external script). A parse / resolution / link error or an evaluation rejection is
/// reported (JustRuntime.onError); top-level await is not waited for. A microtask checkpoint follows when no
/// script is running.
@discardableResult
nonisolated public func justRunModuleScript(_ ctx: JustContext, _ script: JustModuleScript) -> Bool {
    ctx.live()
    if script.isNull { return false }
    let h = ctx.h
    let rt = ctx.owner
    rt.depth += 1
    ctx.moduleLoaderInRealm {
        let reg = ctx.moduleLoaderRegistry
        do {
            let m: JustModuleRecord
            if let src = script.inlineSource {
                if let r = script.inlineRecord, reg.records.contains(where: { $0 === r }) { m = r }
                else { m = try reg.compile(h, url: script.baseURL, source: src, register: false); script.inlineRecord = m }
            } else {
                guard let st = justHostStateIfAny(ctx.realm)?.moduleLoader, let k = script.requestURL else {
                    throw justModuleError(h, .typeError, justModuleFetchFailedText)
                }
                m = try ctx.moduleLoaderRecord(st, k, json: false)
            }
            try reg.loadRequested(h, m)
            try reg.link(h, m)
            let p = reg.evaluate(h, m)
            if p.isException { return }
            justPerformPromiseThen(h, p.objPtr, .undefined, .undefined, result: .undefined, cont: justModuleScriptReportCont)
        } catch let e as JustModuleThrow {
            justModuleReport(h, e)
        } catch {}
    }
    rt.depth -= 1
    if rt.depth == 0 { _ = rt.drainMicrotasks() }
    return true
}

/// Fetch + run an external module script in one call (`completion(true)` = ran / `load`, false = `error`).
nonisolated public func justRunModuleScript(_ ctx: JustContext, url: String, baseURL: String? = nil,
                                options: JustModuleScriptOptions = .init(), completion: ((Bool) -> Void)? = nil) {
    justFetchModuleScript(ctx, url: url, baseURL: baseURL, options: options) { s in
        let ran = justRunModuleScript(ctx, s)
        completion?(ran)
    }
}

/// Fetch + run an inline module script in one call.
nonisolated public func justRunModuleScript(_ ctx: JustContext, source: String, baseURL: String? = nil,
                                options: JustModuleScriptOptions = .init(), completion: ((Bool) -> Void)? = nil) {
    justFetchModuleScript(ctx, source: source, baseURL: baseURL, options: options) { s in
        let ran = justRunModuleScript(ctx, s)
        completion?(ran)
    }
}
