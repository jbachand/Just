// DOM/WebSocket.swift — BRG-14: WebSocket + CloseEvent (HTML §9.3), the impl side of brg14.idl. Network through the
// public `JustWebSocketHost` (Net/SocketHosts.swift; URLSession default in Net/URLSessionSockets.swift).
//
// Logic ported from the app's WebSocket polyfill (JSScriptEngine.swift "WebSocket (FUNCTIONAL ...)") and JeffJS's
// DOM/JeffJSWebSocketBridge.swift, checked against HTML §9.3:
//   * constructor: URL parsed against the realm's base URL (`JustContext.baseURL`), http -> ws, https -> wss, any other
//     scheme / a fragment / an invalid or duplicate subprotocol token -> SyntaxError; the host is asked to connect at
//     once (no host anywhere = the connection fails: error + close 1006 as a task);
//   * `open` after the handshake (readyState OPEN, protocol / extensions from the host);
//   * messages: text -> string, binary -> Blob or ArrayBuffer per binaryType; MessageEvent origin = the URL's origin;
//     delivered while OPEN or CLOSING (JeffJS: "a message that arrives after close() was called is still delivered");
//   * send: CONNECTING -> InvalidStateError; bufferedAmount grows by the UTF-8 / byte length of every send (also after
//     close(), which only grows it); the host's `didSend` lowers it; a Blob is sent from its bytes at once (Just's Blob
//     is synchronous, so order is kept without the polyfill's promise queue);
//   * close(code, reason): code other than 1000 / 3000-4999 -> InvalidAccessError, reason over 123 UTF-8 bytes ->
//     SyntaxError; CLOSING / CLOSED -> nothing; CONNECTING -> fail the connection (error + close 1006, wasClean false);
//     OPEN -> the host's closing handshake;
//   * the close task: readyState CLOSED, `error` first when the connection failed, then CloseEvent (once).
//     bufferedAmount is not reset (spec; the polyfill zeroed it).
// Texts (owner rule: JeffJS / app polyfill): SyntaxError "The string did not match the expected pattern.",
// InvalidStateError "The object is in an invalid state.", InvalidAccessError "The object does not support the operation
// or argument." (the polyfill passed "Name: text" as the message, which shows the name twice; the text part is used).
// Lifetime (HTML §9.3.6): rooted while CONNECTING with open/message/error/close listeners, OPEN with message/error/close
// listeners or bufferedAmount > 0, CLOSING with error/close listeners. A collected socket that is still open gets the
// closing handshake without a status code.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated let justWSSyntaxText = "The string did not match the expected pattern."
nonisolated let justWSInvalidStateText = "The object is in an invalid state."
nonisolated let justWSInvalidAccessText = "The object does not support the operation or argument."

// MARK: - WebSocket

nonisolated final class JustWebSocketImpl: JustEventTargetImpl, JustSocketTarget {
    var url: JustValue = .undefined                   // owned string (serialized URL)
    var origin = ""
    var readyState: UInt16 = 0
    var buffered: UInt64 = 0
    var proto = "", ext = ""
    var binaryArrayBuffer = false
    var conn: JustWebSocketConnection?
    var link: JustSocketLink?
    var closeFired = false
    var counted = false                               // counted in the registry's activity

    override func listenersChanged(_ h: JustHeapPtr) { updateRoot(h) }
    override func release(_ h: JustHeapPtr) { super.release(h); let u = url; url = .undefined; justFree(h, u) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { super.trace(visit, ctx); justVisitValue(visit, ctx, url) }
    override func finalized(_ h: JustHeapPtr) {
        // Collected while open: start the closing handshake without a status code (HTML §9.3.6).
        if readyState != 3, let c = conn {
            if readyState == 1 { c.close(code: nil, reason: "") } else { c.cancel() }
        }
        conn = nil
        link?.drop(h); link = nil
        setCounted(h, false)
    }

    func setCounted(_ h: JustHeapPtr, _ on: Bool) {
        if on == counted { return }
        counted = on
        if on { justSocketRegistry(h).activity += 1 } else if let r = justSocketRegistryIfAny(h) { r.activity -= 1 }
    }

    func updateRoot(_ h: JustHeapPtr) {
        guard obj != nil else { return }
        func l(_ t: String) -> Bool { hasListeners(t) }
        let keep: Bool
        switch readyState {
        case 0: keep = l("open") || l("message") || l("error") || l("close")
        case 1: keep = l("message") || l("error") || l("close") || buffered > 0
        case 2: keep = l("error") || l("close")
        default: keep = false
        }
        setCounted(h, keep)
        if keep { root(h) } else { unroot(h) }        // last: may free the wrapper
    }

    /// Replaces the current link with a fresh one that only the engine posts to (the host's link is dropped).
    func engineLink(_ h: JustHeapPtr) -> JustSocketLink {
        link?.drop(h)
        let l = JustSocketLink(h, self)
        link = l
        return l
    }

    func handle(_ h: JustHeapPtr, _ link: JustSocketLink, _ r: JustSocketReport) {
        guard link === self.link, let o = obj else { return }
        let keep = value()
        defer { justFree(h, keep) }
        justSocketInRealm(h, o) {
            switch r {
            case .wsOpen(let p, let e):
                guard readyState == 0 else { return }
                readyState = 1; proto = p; ext = e
                justFireSimpleEvent(h, self, "open")
                updateRoot(h)
            case .wsText(let s):
                guard readyState == 1 || readyState == 2 else { return }
                fireMessage(h, justNewString(h, s))
            case .wsBinary(let d):
                guard readyState == 1 || readyState == 2 else { return }
                let bytes = [UInt8](d)
                let v = binaryArrayBuffer ? justFetchNewArrayBuffer(h, bytes) : justNewBlobValue(h, JustBlobData(bytes: bytes, type: ""))
                if v.isException { justLoopReport(h); return }
                fireMessage(h, v)
            case .wsSent(let n):
                buffered = n >= 0 && UInt64(n) < buffered ? buffered - UInt64(n) : 0
                updateRoot(h)
            case .wsClosed(let code, let reason, let clean, let failed):
                guard !closeFired else { return }
                closeFired = true
                readyState = 3
                conn = nil
                self.link?.drop(h); self.link = nil
                if failed { justFireSimpleEvent(h, self, "error") }
                fireClose(h, code: code, reason: reason, wasClean: clean)
                updateRoot(h)
            default: break
            }
        }
    }

    /// `data` is consumed.
    func fireMessage(_ h: JustHeapPtr, _ data: JustValue) {
        let e = JustMessageEventImpl()
        let type = justNewString(h, "message")
        justEventInit(h, e, type: type, bubbles: false, cancelable: false, trusted: true)
        justFree(h, type)
        e.data = data
        e.origin = justNewString(h, origin)
        e.lastEventId = justNewString(h, "")
        let ev = justImplNewWrapper(h, "MessageEvent", e)
        if ev.isException { justLoopReport(h); return }
        _ = justDispatchEvent(h, self, ev, e)
        justFree(h, ev)
    }

    func fireClose(_ h: JustHeapPtr, code: Int, reason: String, wasClean: Bool) {
        let e = JustCloseEventImpl()
        let type = justNewString(h, "close")
        justEventInit(h, e, type: type, bubbles: false, cancelable: false, trusted: true)
        justFree(h, type)
        e.code = UInt16(clamping: code)
        e.wasClean = wasClean
        e.reason = justNewString(h, reason)
        let ev = justImplNewWrapper(h, "CloseEvent", e)
        if ev.isException { justLoopReport(h); return }
        _ = justDispatchEvent(h, self, ev, e)
        justFree(h, ev)
    }
}

@inline(__always) nonisolated private func ws(_ o: UnsafeMutablePointer<JustObject>) -> JustWebSocketImpl {
    justImplOf(o, JustWebSocketImpl.self)
}

nonisolated private func justWSString(_ h: JustHeapPtr, _ v: JustValue) -> String { justToSwiftString(h, v) ?? "" }

private nonisolated func justWebSocketClientOrigin(_ h: JustHeapPtr) -> String? {
    let fetch = justHostStateIfAny(h.pointee.realm)?.fetch?.settings
    let documentURL = fetch?.origin ?? fetch?.documentURL ?? justDOMCurrentDocument(h)?.justURL
    guard let documentURL else { return justSocketDocumentOrigin(h) }
    guard let url = WHATWGURL.parse(documentURL, base: nil as String?), url.scheme == "http" || url.scheme == "https" else {
        return nil
    }
    return url.origin
}

/// Retiring a frame leaves its JavaScript wrappers alive, but ends their open WebSockets.
nonisolated func justWebSocketsReleaseRealm(_ h: JustHeapPtr, _ realm: UInt8) {
    guard let registry = justSocketRegistryIfAny(h) else { return }
    for link in Array(registry.links.values) {
        guard let socket = link.target as? JustWebSocketImpl, socket.obj?.pointee.realm == realm else { continue }
        let value = socket.value()
        socket.conn?.cancel()
        socket.conn = nil
        socket.link = nil
        socket.readyState = 3
        socket.closeFired = true
        link.drop(h)
        socket.updateRoot(h)
        justFree(h, value)
    }
}

/// HTML "new WebSocket(url, protocols)".
nonisolated func justImpl_WebSocket_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ url: JustValue,
                                                _ protocols: JustIDLUnion) -> JustValue {
    guard var u = justFetchParseURL(h, justWSString(h, url)) else {
        return justThrowDOMException(h, "SyntaxError", justWSSyntaxText)
    }
    if u.scheme == "http" { u.setProtocol("ws") } else if u.scheme == "https" { u.setProtocol("wss") }
    guard u.scheme == "ws" || u.scheme == "wss", u.fragment == nil else {
        return justThrowDOMException(h, "SyntaxError", justWSSyntaxText)
    }
    var list: [String] = []
    switch protocols.tag {
    case 0: list = [justWSString(h, protocols.value)]
    case 1: list = (0..<Int(protocols.list.count)).map { justWSString(h, protocols.list.ptr.unsafelyUnwrapped[$0]) }
    default: break
    }
    var seen = Set<String>()
    for p in list {
        let b = Array(p.utf8)
        guard p.unicodeScalars.allSatisfy({ $0.isASCII }), justFetchIsToken(b), seen.insert(p).inserted else {
            return justThrowDOMException(h, "SyntaxError", justWSSyntaxText)
        }
    }
    let s = JustWebSocketImpl()
    let href = u.serialize(excludeFragment: false)
    s.url = justNewString(h, href)
    s.origin = u.origin
    let v = justImplNewWrapper(h, "WebSocket", s, newTarget: newTarget)
    if v.isException { return v }
    let link = JustSocketLink(h, s)
    s.link = link
    if justHostStateIfAny(h.pointee.realm)?.window?.retiredFrameDocument != true, let host = justWebSocketHostFor(h) {
        let c = host.connect(JustWebSocketRequest(url: href, protocols: list, origin: justWebSocketClientOrigin(h)),
                             client: JustWebSocketClient(link))
        s.conn = c
        link.cancel = { [weak c] in c?.cancel() }
    } else {
        link.post(.wsClosed(code: 1006, reason: "", wasClean: false, failed: true))
    }
    return v
}

nonisolated func justImpl_WebSocket_get_url(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(ws(o).url) }
nonisolated func justImpl_WebSocket_get_readyState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 { ws(o).readyState }
nonisolated func justImpl_WebSocket_get_bufferedAmount(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 { ws(o).buffered }
nonisolated func justImpl_WebSocket_get_extensions(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, ws(o).ext) }
nonisolated func justImpl_WebSocket_get_protocol(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, ws(o).proto) }
nonisolated func justImpl_WebSocket_get_binaryType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, ws(o).binaryArrayBuffer ? "arraybuffer" : "blob")
}
nonisolated func justImpl_WebSocket_set_binaryType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Int) {
    ws(o).binaryArrayBuffer = v == 1
}

nonisolated func justImpl_WebSocket_send(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ data: JustIDLUnion) {
    let s = ws(o)
    if s.readyState == 0 { justThrowDOMException(h, "InvalidStateError", justWSInvalidStateText); return }
    var text: String? = nil
    var bytes: [UInt8] = []
    switch data.tag {
    case 0: if let b = justIDLBufferBytes(data.value) { bytes = [UInt8](b) }
    case 1: bytes = justBlobDataIfBlob(h, data.value)?.bytes ?? []
    default: text = justWSString(h, data.value)
    }
    let count = text.map { $0.utf8.count } ?? bytes.count
    s.buffered += UInt64(count)
    if s.readyState == 1, let c = s.conn {
        if let t = text { c.send(text: t) } else { c.send(data: Data(bytes)) }
        s.updateRoot(h)
    }
}

nonisolated func justImpl_WebSocket_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ code: UInt16?, _ reason: JustValue) {
    let s = ws(o)
    if let c = code, c != 1000 && !(3000...4999).contains(c) {
        justThrowDOMException(h, "InvalidAccessError", justWSInvalidAccessText); return
    }
    let r = reason.isString ? justWSString(h, reason) : ""
    if r.utf8.count > 123 { justThrowDOMException(h, "SyntaxError", justWSSyntaxText); return }
    switch s.readyState {
    case 0:
        // Not yet established: fail the WebSocket connection; readyState CLOSING until the close task.
        s.readyState = 2
        let c = s.conn
        s.conn = nil
        c?.cancel()
        s.engineLink(h).post(.wsClosed(code: 1006, reason: "", wasClean: false, failed: true))
        s.updateRoot(h)
    case 1:
        s.readyState = 2
        s.conn?.close(code: code.map(Int.init), reason: r)
        s.updateRoot(h)
    default: return
    }
}

nonisolated func justImpl_WebSocket_get_onopen(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, ws(o), "open") }
nonisolated func justImpl_WebSocket_set_onopen(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, ws(o), "open", v) }
nonisolated func justImpl_WebSocket_get_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, ws(o), "error") }
nonisolated func justImpl_WebSocket_set_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, ws(o), "error", v) }
nonisolated func justImpl_WebSocket_get_onclose(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, ws(o), "close") }
nonisolated func justImpl_WebSocket_set_onclose(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, ws(o), "close", v) }
nonisolated func justImpl_WebSocket_get_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, ws(o), "message") }
nonisolated func justImpl_WebSocket_set_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, ws(o), "message", v) }

// MARK: - CloseEvent

nonisolated final class JustCloseEventImpl: JustEventImpl {
    var wasClean = false
    var code: UInt16 = 0
    var reason: JustValue = .undefined                // owned string
    override func release(_ h: JustHeapPtr) { super.release(h); let r = reason; reason = .undefined; justFree(h, r) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { super.trace(visit, ctx); justVisitValue(visit, ctx, reason) }
}

@inline(__always) nonisolated private func cev(_ o: UnsafeMutablePointer<JustObject>) -> JustCloseEventImpl {
    justImplOf(o, JustCloseEventImpl.self)
}

nonisolated func justImpl_CloseEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                 _ d: JustIDLDict_CloseEventInit) -> JustValue {
    let e = JustCloseEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.wasClean = d.wasClean
    e.code = d.code
    e.reason = d.reason.isString ? justDupped(d.reason) : justNewString(h, "")
    return justImplNewWrapper(h, "CloseEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_CloseEvent_get_wasClean(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { cev(o).wasClean }
nonisolated func justImpl_CloseEvent_get_code(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 { cev(o).code }
nonisolated func justImpl_CloseEvent_get_reason(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(cev(o).reason) }
