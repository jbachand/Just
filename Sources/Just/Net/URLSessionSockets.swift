// Net/URLSessionSockets.swift — BRG-14: default network hosts over URLSession (just-cli installs them as
// `JustNetworkHosts.webSocket` / `.eventSource`; an app may use them or its own).
//
// `JustURLSessionWebSocketHost` ports JeffJS's DOM/JeffJSWebSocketBridge.swift (URLSessionWebSocketTask): `open` from
// the delegate's didOpenWithProtocol (then the receive loop), text / binary frames, `didSend` after each send's
// completion (bufferedAmount), 64 MB maximum message size, `Origin` + `Sec-WebSocket-Protocol` headers; close =
// cancel(with: code, reason) and the close is reported from the delegate's didCloseWith / the task's completion
// (close code read off the task, else the code the page asked for, else 1006 failure), or after 3 s if neither
// arrives. `JustURLSessionEventSourceHost` streams a data task (URLSessionDataDelegate) into the client.
// Every callback runs on the session's serial delegate queue; the clients are thread-safe (they post host tasks).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - WebSocket

nonisolated public final class JustURLSessionWebSocketHost: NSObject, JustWebSocketHost, URLSessionWebSocketDelegate, @unchecked Sendable {
    public static let maximumMessageSize = 64 << 20
    /// User-Agent header of the handshake (nil = URLSession's default).
    public var userAgent: String?
    private let lock = NSLock()
    private let cookieJar: (any JustCookieJar)?
    private let pagePolicy: Bool
    private let wake: (@Sendable () -> Void)?
    private var connections: [Int: JustURLSessionWebSocketConnection] = [:]   // task identifier -> connection
    private var session: URLSession?
    private var invalidated = false

    public override init() {
        cookieJar = nil
        pagePolicy = false
        wake = nil
        super.init()
    }

    /// A page-owned transport. The embedder must invalidate it on page teardown.
    public init(pageCookieJar: (any JustCookieJar)?, userAgent: String?, wake: @escaping @Sendable () -> Void) {
        self.cookieJar = pageCookieJar
        self.userAgent = userAgent
        self.pagePolicy = true
        self.wake = wake
        super.init()
    }

    /// Creates the session once under the lock, only when a page opens a socket.
    private func makeSession() -> URLSession {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        let configuration = pagePolicy ? URLSessionConfiguration.ephemeral : URLSessionConfiguration.default
        if pagePolicy {
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.httpCookieAcceptPolicy = .never
            configuration.urlCache = nil
        }
        return URLSession(configuration: configuration, delegate: JustURLSessionWebSocketDelegate(host: self), delegateQueue: q)
    }

    public func connect(_ request: JustWebSocketRequest, client: JustWebSocketClient) -> JustWebSocketConnection {
        guard let url = URL(string: request.url) else {
            return failed(client, "invalid URL")
        }
        var r = URLRequest(url: url)
        if let ua = userAgent { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
        if !request.protocols.isEmpty { r.setValue(request.protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol") }
        if pagePolicy {
            guard let target = Self.httpCookieURL(url), url.user == nil, url.password == nil,
                  let normalized = JustNetURL(target.absoluteString) else { return failed(client, "invalid WebSocket endpoint") }
            let initiator = request.origin.flatMap { JustNetURL($0) }
            if initiator?.scheme == "https" && !JustRequestHeaders.isPotentiallyTrustworthy(normalized) {
                return failed(client, "insecure WebSocket endpoint")
            }
            r.setValue(request.origin ?? "null", forHTTPHeaderField: "Origin")
            r.httpShouldHandleCookies = false
            r.cachePolicy = .reloadIgnoringLocalCacheData
            let sameSite = initiator.map { JustRequestHeaders.sameSite($0, normalized) } ?? false
            if let cookies = cookieJar?.cookieHeader(for: target, sameSite: sameSite) {
                r.setValue(cookies, forHTTPHeaderField: "Cookie")
            }
        } else if let o = request.origin {
            r.setValue(o, forHTTPHeaderField: "Origin")
        }

        lock.lock()
        guard !invalidated else { lock.unlock(); return failed(client, "WebSocket transport closed") }
        let session = self.session ?? makeSession()
        self.session = session
        let task = session.webSocketTask(with: r)
        task.maximumMessageSize = Self.maximumMessageSize
        let c = JustURLSessionWebSocketConnection(task: task, client: client, host: self)
        connections[task.taskIdentifier] = c
        lock.unlock()
        task.resume()
        return c
    }

    private static func httpCookieURL(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.scheme?.lowercased() {
        case "ws": parts.scheme = "http"
        case "wss": parts.scheme = "https"
        default: return nil
        }
        return parts.url
    }

    private func failed(_ client: JustWebSocketClient, _ message: String) -> JustWebSocketConnection {
        client.didFail(message)
        requestWake()
        return JustURLSessionWebSocketConnection(task: nil, client: client, host: self)
    }

    /// Cancels the page's live connections and releases the session/delegate retention cycle.
    public func invalidate() {
        lock.lock()
        invalidated = true
        let session = self.session
        self.session = nil
        let connections = Array(self.connections.values)
        self.connections.removeAll()
        lock.unlock()
        for connection in connections { connection.cancel() }
        session?.invalidateAndCancel()
    }

    fileprivate func requestWake() { wake?() }

    fileprivate func storeCookies(_ task: URLSessionWebSocketTask) {
        guard let jar = cookieJar, let response = task.response as? HTTPURLResponse,
              let original = task.originalRequest?.url, let url = Self.httpCookieURL(original) else { return }
        jar.store(response: response, for: url)
    }

    fileprivate func connection(_ t: URLSessionTask) -> JustURLSessionWebSocketConnection? {
        lock.lock(); defer { lock.unlock() }
        return connections[t.taskIdentifier]
    }
    fileprivate func forget(_ t: URLSessionTask) {
        lock.lock(); connections[t.taskIdentifier] = nil; lock.unlock()
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        connection(webSocketTask)?.didOpen(`protocol` ?? "")
    }
    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        connection(webSocketTask)?.finish(code: closeCode.rawValue, reason: reasonText(reason), clean: true, failed: false)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        connection(task)?.didComplete()
    }

    fileprivate var allowsRedirects: Bool { !pagePolicy }

    deinit { invalidate() }
}

/// URLSession owns its delegate. A weak hop keeps the transport independent of CFNetwork's queues.
private nonisolated final class JustURLSessionWebSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    weak var host: JustURLSessionWebSocketHost?
    init(host: JustURLSessionWebSocketHost) { self.host = host }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        host?.urlSession(session, webSocketTask: webSocketTask, didOpenWithProtocol: `protocol`)
    }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        host?.urlSession(session, webSocketTask: webSocketTask, didCloseWith: closeCode, reason: reason)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        host?.urlSession(session, task: task, didCompleteWithError: error)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(host?.allowsRedirects == true ? request : nil)
    }
}

nonisolated private func reasonText(_ d: Data?) -> String { d.flatMap { String(data: $0, encoding: .utf8) } ?? "" }

nonisolated final class JustURLSessionWebSocketConnection: JustWebSocketConnection, @unchecked Sendable {
    private let lock = NSLock()
    private let task: URLSessionWebSocketTask?
    private let client: JustWebSocketClient
    private weak var host: JustURLSessionWebSocketHost?
    private var opened = false, finished = false, cancelled = false
    private var requested: (code: Int, reason: String)?

    init(task: URLSessionWebSocketTask?, client: JustWebSocketClient, host: JustURLSessionWebSocketHost) {
        self.task = task; self.client = client; self.host = host
    }

    func didOpen(_ proto: String) {
        lock.lock()
        if opened || finished || cancelled { lock.unlock(); return }
        opened = true
        lock.unlock()
        if let task { host?.storeCookies(task) }
        client.didOpen(protocol: proto)
        host?.requestWake()
        receive()
    }

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let m):
                switch m {
                case .string(let s): self.client.didReceive(text: s)
                case .data(let d): self.client.didReceive(data: d)
                @unknown default: break
                }
                self.host?.requestWake()
                self.receive()
            case .failure:
                self.didComplete()
            }
        }
    }

    func didComplete() {
        guard let task else { return }
        lock.lock(); let req = requested; lock.unlock()
        if task.closeCode != .invalid {
            finish(code: task.closeCode.rawValue, reason: reasonText(task.closeReason), clean: true, failed: false)
        } else if let r = req {
            finish(code: r.code, reason: r.reason, clean: true, failed: false)
        } else {
            finish(code: 1006, reason: "", clean: false, failed: true)
        }
    }

    func finish(code: Int, reason: String, clean: Bool, failed: Bool) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let silent = cancelled
        lock.unlock()
        if let t = task { host?.forget(t) }
        if silent { return }
        if failed { client.didFail() } else { client.didClose(code: code, reason: reason, wasClean: clean) }
        host?.requestWake()
    }

    func send(text: String) { send(.string(text), count: text.utf8.count) }
    func send(data: Data) { send(.data(data), count: data.count) }
    private func send(_ m: URLSessionWebSocketTask.Message, count: Int) {
        task?.send(m) { [weak self] error in
            guard let self else { return }
            if error != nil { self.finish(code: 1006, reason: "", clean: false, failed: true) }
            else {
                self.client.didSend(byteCount: count)
                self.host?.requestWake()
            }
        }
    }

    func close(code: Int?, reason: String) {
        lock.lock()
        if requested != nil || finished || cancelled { lock.unlock(); return }
        requested = (code ?? 1005, reason)
        lock.unlock()
        let cc = code.flatMap { URLSessionWebSocketTask.CloseCode(rawValue: $0) } ?? .normalClosure
        task?.cancel(with: cc, reason: reason.isEmpty ? nil : Data(reason.utf8))
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in self?.didComplete() }
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        task?.cancel(with: .goingAway, reason: nil)
        if let t = task { host?.forget(t) }
    }
}

// MARK: - EventSource

nonisolated public final class JustURLSessionEventSourceHost: NSObject, JustEventSourceHost, URLSessionDataDelegate, @unchecked Sendable {
    public var userAgent: String?
    private let lock = NSLock()
    private var clients: [Int: JustEventSourceClient] = [:]
    private lazy var session: URLSession = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 24 * 3600          // a stream may stay quiet for long
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg, delegate: self, delegateQueue: q)
    }()

    public override init() { super.init() }

    public func open(_ request: JustEventSourceRequest, client: JustEventSourceClient) -> JustEventSourceConnection {
        guard let url = URL(string: request.url) else {
            client.didFail(aborted: true)
            return JustURLSessionEventSourceConnection(task: nil, host: self)
        }
        var r = URLRequest(url: url)
        for (k, v) in request.headers { r.setValue(v, forHTTPHeaderField: k) }
        if let ua = userAgent { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
        if let o = request.origin { r.setValue(o, forHTTPHeaderField: "Origin") }
        r.httpShouldHandleCookies = true
        let task = session.dataTask(with: r)
        lock.lock(); clients[task.taskIdentifier] = client; lock.unlock()
        task.resume()
        return JustURLSessionEventSourceConnection(task: task, host: self)
    }

    fileprivate func client(_ t: URLSessionTask, remove: Bool = false) -> JustEventSourceClient? {
        lock.lock(); defer { lock.unlock() }
        return remove ? clients.removeValue(forKey: t.taskIdentifier) : clients[t.taskIdentifier]
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        client(dataTask)?.didReceiveResponse(status: http?.statusCode ?? 0,
                                             contentType: http?.value(forHTTPHeaderField: "Content-Type"),
                                             url: response.url?.absoluteString)
        completionHandler(.allow)
    }
    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        client(dataTask)?.didReceive(data: data)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let c = client(task, remove: true) else { return }
        if let e = error as? URLError, e.code == .cancelled { return }
        if error == nil { c.didFinish() } else { c.didFail(aborted: false) }
    }
}

nonisolated final class JustURLSessionEventSourceConnection: JustEventSourceConnection {
    private let task: URLSessionDataTask?
    private weak var host: JustURLSessionEventSourceHost?
    init(task: URLSessionDataTask?, host: JustURLSessionEventSourceHost) { self.task = task; self.host = host }
    func cancel() {
        guard let task else { return }
        _ = host?.client(task, remove: true)
        task.cancel()
    }
}
