// Net/SocketHosts.swift — BRG-14: the public host protocols behind WebSocket and EventSource, and the thread-safe link
// from a host connection back to the engine.
//
// The engine never opens a socket itself. `new WebSocket(..)` asks the realm's `JustWebSocketHost` (else
// `JustNetworkHosts.webSocket`) to connect; `new EventSource(..)` asks `JustEventSourceHost` (else
// `JustNetworkHosts.eventSource`) to open a streaming GET. The host reports back through the client object it was
// handed (`JustWebSocketClient` / `JustEventSourceClient`), from ANY thread: every report becomes one host task on the
// heap's queue (kind `justSocketTaskKind`), run by the event loop on the runtime thread, so the order of reports is the
// order of tasks. Hosts: Net/URLSessionSockets.swift (URLSessionWebSocketTask / URLSessionDataTask, just-cli's
// defaults); tests use fake hosts.
//
// Lifetime: each connection attempt has one `JustSocketLink` (client -> engine). A link is dropped by the engine when
// the object closes or reconnects (the task handler ignores reports of a link that is not the object's current one),
// and invalidated at heap teardown (`justSocketsTeardown`, from justLoopStateDestroy): a report after that is dropped
// without touching the heap. The per-heap registry (`JustLoopState.sockets`) lists the live links and counts the
// objects that can still fire events ("activity"): just-cli's loop (`justLoopRunUntilIdle`) keeps waiting for a host
// post while that count is > 0.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Host task kind of WebSocket / EventSource reports (BRG-14).
nonisolated let justSocketTaskKind: UInt16 = 0x1401

// MARK: - Public protocols

/// What `new WebSocket(url, protocols)` asks the host to open (HTML "establish a WebSocket connection").
nonisolated public struct JustWebSocketRequest {
    /// The parsed, serialized ws: / wss: URL.
    public var url: String
    /// The requested subprotocols (`Sec-WebSocket-Protocol`), validated tokens, no duplicates.
    public var protocols: [String]
    /// The document's origin (`Origin` header) when the realm has an http(s) base URL; nil otherwise.
    public var origin: String?
}

/// One open (or opening) WebSocket connection on the host side. Called on the runtime thread.
nonisolated public protocol JustWebSocketConnection: AnyObject {
    /// Sends a text frame.
    func send(text: String)
    /// Sends a binary frame.
    func send(data: Data)
    /// Starts the closing handshake (`code` nil = a close frame without a status code). The host reports `didClose`.
    func close(code: Int?, reason: String)
    /// Abandons the connection: the engine has already reported its end to script; later reports are ignored.
    func cancel()
}

/// Opens WebSocket connections for a realm (`JustContext.webSocketHost`) or every realm (`JustNetworkHosts.webSocket`).
nonisolated public protocol JustWebSocketHost: AnyObject {
    func connect(_ request: JustWebSocketRequest, client: JustWebSocketClient) -> JustWebSocketConnection
}

/// What an EventSource asks the host to fetch (HTML §9.2.2 step 10 + "reestablish the connection").
nonisolated public struct JustEventSourceRequest {
    public var url: String
    public var withCredentials: Bool
    /// `Last-Event-ID` (nil on the first connection or when the last event ID string is empty).
    public var lastEventId: String?
    /// The document's origin when the realm has an http(s) base URL.
    public var origin: String?
    /// The request headers the spec sets: `Accept: text/event-stream`, plus `Last-Event-ID` when present.
    public var headers: [(String, String)] {
        var h = [("Accept", "text/event-stream")]
        if let id = lastEventId { h.append(("Last-Event-ID", id)) }
        return h
    }
}

/// One EventSource fetch on the host side. Called on the runtime thread.
nonisolated public protocol JustEventSourceConnection: AnyObject {
    /// Aborts the fetch (EventSource.close(), a failed response, teardown). Later reports are ignored.
    func cancel()
}

/// Opens EventSource streams for a realm (`JustContext.eventSourceHost`) or every realm (`JustNetworkHosts.eventSource`).
nonisolated public protocol JustEventSourceHost: AnyObject {
    func open(_ request: JustEventSourceRequest, client: JustEventSourceClient) -> JustEventSourceConnection
}

/// Process-wide default hosts, used by a realm that has none of its own (just-cli installs the URLSession ones).
nonisolated public enum JustNetworkHosts {
    nonisolated(unsafe) public static var webSocket: JustWebSocketHost?
    nonisolated(unsafe) public static var eventSource: JustEventSourceHost?
}

nonisolated extension JustContext {
    /// BRG-14: this realm's WebSocket host (nil = `JustNetworkHosts.webSocket`; neither = every connection fails).
    public var webSocketHost: JustWebSocketHost? {
        get { justHostStateIfAny(realm)?.sockets?.webSocketHost }
        set { live(); justSocketRealm(realm).webSocketHost = newValue }
    }
    /// BRG-14: this realm's EventSource host (nil = `JustNetworkHosts.eventSource`; neither = every stream fails).
    public var eventSourceHost: JustEventSourceHost? {
        get { justHostStateIfAny(realm)?.sockets?.eventSourceHost }
        set { live(); justSocketRealm(realm).eventSourceHost = newValue }
    }
}

/// Per-realm hosts (JustHostState.sockets).
nonisolated final class JustSocketRealmState {
    var webSocketHost: JustWebSocketHost?
    var eventSourceHost: JustEventSourceHost?
}

nonisolated func justSocketRealm(_ r: JustRealmPtr) -> JustSocketRealmState {
    let s = justHostState(r)
    if let x = s.sockets { return x }
    let x = JustSocketRealmState()
    s.sockets = x
    return x
}
nonisolated func justWebSocketHostFor(_ h: JustHeapPtr) -> JustWebSocketHost? {
    justHostStateIfAny(h.pointee.realm)?.sockets?.webSocketHost ?? JustNetworkHosts.webSocket
}
nonisolated func justEventSourceHostFor(_ h: JustHeapPtr) -> JustEventSourceHost? {
    justHostStateIfAny(h.pointee.realm)?.sockets?.eventSourceHost ?? JustNetworkHosts.eventSource
}

// MARK: - Reports

/// One host report (or an engine-made one, e.g. the failure of a close() while connecting).
nonisolated enum JustSocketReport {
    case wsOpen(protocol: String, extensions: String)
    case wsText(String)
    case wsBinary(Data)
    case wsSent(Int)
    /// The connection closed; `failed` = "fail the WebSocket connection" (an `error` event precedes `close`).
    case wsClosed(code: Int, reason: String, wasClean: Bool, failed: Bool)
    case esResponse(status: Int, contentType: String?, url: String?)
    case esData(Data)
    /// End of the stream: `aborted` = fail the connection (no reconnection); else reestablish it.
    case esEnd(aborted: Bool)
}

/// The engine side of a report: a WebSocket or EventSource impl (runtime thread only).
nonisolated protocol JustSocketTarget: AnyObject {
    func handle(_ h: JustHeapPtr, _ link: JustSocketLink, _ report: JustSocketReport)
}

/// Client -> engine link of one connection attempt. `post` is thread-safe.
nonisolated final class JustSocketLink: @unchecked Sendable {
    private let lock = NSLock()
    private var heap: JustHeapPtr?
    /// Runtime thread only.
    weak var target: JustSocketTarget?
    /// The host connection (runtime thread only); cancelled at teardown.
    var cancel: (() -> Void)?

    init(_ h: JustHeapPtr, _ target: JustSocketTarget) {
        self.heap = h
        self.target = target
        justSetTaskHandler(h, kind: justSocketTaskKind, justSocketTaskHandler)
        justSocketRegistry(h).links[ObjectIdentifier(self)] = self
    }

    func post(_ r: JustSocketReport) {
        lock.lock(); defer { lock.unlock() }
        guard let h = heap else { return }
        justPostTask(h, kind: justSocketTaskKind, payload: Unmanaged.passRetained(JustSocketTask(self, r)).toOpaque())
    }
    /// Runtime thread: the engine no longer listens to this link (reports already queued are dropped by the handler).
    /// A dropped link never posts again (a host report after the object closed, or after its wrapper was finalized
    /// during teardown, must not reach the heap).
    func drop(_ h: JustHeapPtr) {
        invalidate()
        target = nil
        cancel = nil
        justSocketRegistryIfAny(h)?.links[ObjectIdentifier(self)] = nil
    }
    /// Teardown: no post touches the heap from now on.
    func invalidate() {
        lock.lock(); heap = nil; lock.unlock()
    }
}

nonisolated final class JustSocketTask {
    let link: JustSocketLink
    let report: JustSocketReport
    init(_ link: JustSocketLink, _ report: JustSocketReport) { self.link = link; self.report = report }
}

nonisolated let justSocketTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let task = Unmanaged<JustSocketTask>.fromOpaque(payload).takeRetainedValue()
    guard run, let t = task.link.target else { return }
    t.handle(justHeap(hp), task.link, task.report)
}

/// Per-heap registry (JustLoopState.sockets): live links + the number of objects that can still fire events.
nonisolated final class JustSocketRegistry {
    var links: [ObjectIdentifier: JustSocketLink] = [:]
    var activity = 0
}
nonisolated func justSocketRegistry(_ h: JustHeapPtr) -> JustSocketRegistry {
    let s = justLoopState(h)
    if let r = s.pointee.sockets as? JustSocketRegistry { return r }
    let r = JustSocketRegistry()
    s.pointee.sockets = r
    return r
}
nonisolated func justSocketRegistryIfAny(_ h: JustHeapPtr) -> JustSocketRegistry? {
    justLoopStateIfAny(h)?.pointee.sockets as? JustSocketRegistry
}
/// Objects (WebSocket / EventSource) that can still fire events: just-cli's loop waits for a host post while > 0.
nonisolated func justSocketActivity(_ h: JustHeapPtr) -> Int { justSocketRegistryIfAny(h)?.activity ?? 0 }

/// Heap teardown (justLoopStateDestroy): invalidate every link and cancel its connection. No JS runs.
nonisolated func justSocketsTeardown(_ s: UnsafeMutablePointer<JustLoopState>) {
    guard let r = s.pointee.sockets as? JustSocketRegistry else { return }
    s.pointee.sockets = nil
    let links = Array(r.links.values)
    r.links = [:]
    for l in links {
        l.invalidate()
        let c = l.cancel
        l.cancel = nil
        l.target = nil
        c?()
    }
}

// MARK: - Public clients (handed to the host; thread-safe)

/// The host's handle to report a WebSocket connection's progress. Every method may be called from any thread.
nonisolated public final class JustWebSocketClient: @unchecked Sendable {
    let link: JustSocketLink
    init(_ link: JustSocketLink) { self.link = link }
    /// The opening handshake succeeded (`protocol` = the server's chosen subprotocol, or "").
    public func didOpen(protocol: String = "", extensions: String = "") {
        link.post(.wsOpen(protocol: `protocol`, extensions: extensions))
    }
    /// A text frame arrived.
    public func didReceive(text: String) { link.post(.wsText(text)) }
    /// A binary frame arrived.
    public func didReceive(data: Data) { link.post(.wsBinary(data)) }
    /// `byteCount` bytes handed to `send` went out (bufferedAmount decreases).
    public func didSend(byteCount: Int) { link.post(.wsSent(byteCount)) }
    /// The connection closed (closing handshake done, or the TCP connection went away when `wasClean` is false).
    public func didClose(code: Int, reason: String, wasClean: Bool) {
        link.post(.wsClosed(code: code, reason: reason, wasClean: wasClean, failed: false))
    }
    /// "Fail the WebSocket connection": an `error` event, then `close` with code 1006.
    public func didFail(_ message: String = "") {
        link.post(.wsClosed(code: 1006, reason: "", wasClean: false, failed: true))
    }
}

/// The host's handle to report an EventSource fetch. Every method may be called from any thread.
nonisolated public final class JustEventSourceClient: @unchecked Sendable {
    let link: JustSocketLink
    init(_ link: JustSocketLink) { self.link = link }
    /// The response head: status, `Content-Type` header value, and the final (redirected) URL.
    public func didReceiveResponse(status: Int, contentType: String?, url: String? = nil) {
        link.post(.esResponse(status: status, contentType: contentType, url: url))
    }
    /// Body bytes (any chunking; UTF-8 sequences and line breaks may span chunks).
    public func didReceive(data: Data) { link.post(.esData(data)) }
    /// The body ended normally: the engine reconnects after the reconnection time.
    public func didFinish() { link.post(.esEnd(aborted: false)) }
    /// A network error. `aborted` (or a failure the host knows is permanent) fails the connection for good; otherwise
    /// the engine reconnects.
    public func didFail(aborted: Bool = false) { link.post(.esEnd(aborted: aborted)) }
}

// MARK: - Helpers shared by WebSocket.swift / EventSource.swift

/// The origin (serialized) of the realm's base URL when it is http(s): the `Origin` of a handshake / request.
nonisolated func justSocketDocumentOrigin(_ h: JustHeapPtr) -> String? {
    guard let b = justFetchBaseURL(h), let u = WHATWGURL.parse(b, base: nil as String?),
          u.scheme == "http" || u.scheme == "https" else { return nil }
    return u.origin
}

/// Runs `body` in the realm of wrapper `o` (task steps run in the object's relevant realm).
nonisolated func justSocketInRealm(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ body: () -> Void) {
    guard let realm = h.pointee.realms[Int(o.pointee.realm)] else { return }
    let saved = h.pointee.realm, savedIndex = saved.pointee.index
    if realm != saved { justEnterRealm(h, realm) }
    body()
    if h.pointee.realm != saved, h.pointee.realms[Int(savedIndex)] == saved { justEnterRealm(h, saved) }
}
