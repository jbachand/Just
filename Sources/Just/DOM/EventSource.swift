// DOM/EventSource.swift — BRG-14: EventSource (HTML §9.2 "Server-sent events"), the impl side of brg14.idl. The fetch is
// the public `JustEventSourceHost`'s (Net/SocketHosts.swift; URLSession default in Net/URLSessionSockets.swift); the
// stream is interpreted by `JustEventStreamParser` (Net/EventStreamParser.swift).
//
// JeffJS / the app had only a stub (error + CLOSED on the next tick), so this follows the spec:
//   * constructor: URL parsed against the realm's base URL, failure -> SyntaxError (the WebSocket text, JeffJS's
//     wording for "did not match"); readyState CONNECTING; the host is asked at once (no host = fail: CLOSED + error);
//   * response: status 200 and MIME essence text/event-stream -> "announce the connection" (OPEN + `open`); anything
//     else -> "fail the connection" (CLOSED + `error`, fetch cancelled);
//   * body bytes -> parser; each event dispatched as a MessageEvent (type = the event type, origin = the final URL's
//     origin, lastEventId) while readyState is not CLOSED;
//   * end of body / network error -> "reestablish the connection": CONNECTING + `error`, then after the reconnection
//     time (default 3000 ms like WebKit, a `retry` field overrides) a new fetch with `Last-Event-ID`, if still
//     CONNECTING; an aborted fetch (`didFail(aborted: true)`) fails the connection instead;
//   * close(): CLOSED, fetch cancelled, a pending reconnection does nothing.
// The reconnection wait is BRG-02's internal timer (bound native, `this` = the EventSource, so the wait keeps it alive).
// Lifetime: rooted while not CLOSED with any event listener (custom event types count, as in WebKit's pending activity).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// WebKit's default reconnection delay (ms).
nonisolated let justEventSourceDefaultRetry = 3000

nonisolated final class JustEventSourceImpl: JustEventTargetImpl, JustSocketTarget {
    var url: JustValue = .undefined                   // owned string
    var href = ""
    var withCredentials = false
    var readyState: UInt16 = 0
    var parser = JustEventStreamParser()
    var origin = ""
    var conn: JustEventSourceConnection?
    var link: JustSocketLink?
    var reconnectPending = false
    var counted = false

    override func listenersChanged(_ h: JustHeapPtr) { updateRoot(h) }
    override func release(_ h: JustHeapPtr) { super.release(h); let u = url; url = .undefined; justFree(h, u) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { super.trace(visit, ctx); justVisitValue(visit, ctx, url) }
    override func finalized(_ h: JustHeapPtr) {
        conn?.cancel(); conn = nil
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
        let keep = readyState != 2 && listeners.contains { !$0.removed }
        setCounted(h, keep)
        if keep { root(h) } else { unroot(h) }
    }

    /// Starts a fetch (first connection or a reconnection).
    func connect(_ h: JustHeapPtr) {
        link?.drop(h)
        let l = JustSocketLink(h, self)
        link = l
        parser.beginStream()
        if let host = justEventSourceHostFor(h) {
            let req = JustEventSourceRequest(url: href, withCredentials: withCredentials,
                                             lastEventId: parser.lastEventId.isEmpty ? nil : parser.lastEventId,
                                             origin: justSocketDocumentOrigin(h))
            let c = host.open(req, client: JustEventSourceClient(l))
            conn = c
            l.cancel = { [weak c] in c?.cancel() }
        } else {
            l.post(.esEnd(aborted: true))
        }
    }

    func stop(_ h: JustHeapPtr) {
        let c = conn
        conn = nil
        link?.drop(h); link = nil
        c?.cancel()
    }

    func handle(_ h: JustHeapPtr, _ link: JustSocketLink, _ r: JustSocketReport) {
        guard link === self.link, let o = obj, readyState != 2 else { return }
        let keep = value()
        defer { justFree(h, keep) }
        justSocketInRealm(h, o) {
            switch r {
            case .esResponse(let status, let ct, let final):
                guard readyState == 0 else { return }
                if status == 200 && justMIMEEssence(ct) == "text/event-stream" {
                    readyState = 1
                    let base = final ?? href
                    origin = WHATWGURL.parse(base, base: nil as String?)?.origin ?? ""
                    justFireSimpleEvent(h, self, "open")
                } else {
                    failConnection(h)
                }
            case .esData(let d):
                guard readyState == 1 else { return }
                let events = parser.feed(d)
                for ev in events {
                    if readyState == 2 { break }
                    fireMessage(h, ev)
                }
            case .esEnd(let aborted):
                if aborted { failConnection(h) } else { reestablish(h) }
            default: break
            }
        }
    }

    func failConnection(_ h: JustHeapPtr) {
        stop(h)
        readyState = 2
        justFireSimpleEvent(h, self, "error")
        updateRoot(h)
    }

    func reestablish(_ h: JustHeapPtr) {
        stop(h)
        readyState = 0
        justFireSimpleEvent(h, self, "error")
        guard readyState == 0, let o = obj else { updateRoot(h); return }
        reconnectPending = true
        let fn = justNewBuiltinFunction(h, justEventSourceReconnectFire, name: justStaticAtom(h, ""), length: 0)
        let bound = justNewBoundFunction(h, target: fn, boundThis: justDupped(.obj(o)), boundArgs: nil, 0)
        justTimerInitInternal(h, realm: o.pointee.realm, handler: bound,
                              timeout: Double(parser.reconnectionTime ?? justEventSourceDefaultRetry))
        updateRoot(h)
    }

    func fireMessage(_ h: JustHeapPtr, _ ev: JustEventStreamParser.Event) {
        let e = JustMessageEventImpl()
        let type = justNewString(h, ev.type)
        justEventInit(h, e, type: type, bubbles: false, cancelable: false, trusted: true)
        justFree(h, type)
        e.data = justNewString(h, ev.data)
        e.origin = justNewString(h, origin)
        e.lastEventId = justNewString(h, ev.lastEventId)
        let v = justImplNewWrapper(h, "MessageEvent", e)
        if v.isException { justLoopReport(h); return }
        _ = justDispatchEvent(h, self, v, e)
        justFree(h, v)
    }
}

/// The reconnection timer: a bound native whose `this` is the EventSource.
nonisolated let justEventSourceReconnectFire: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let v = JustValue(bits: this)
    guard let s = justImplIfIs(h, v, "EventSource", JustEventSourceImpl.self), s.reconnectPending else { return JustValue.undefined.bits }
    s.reconnectPending = false
    if s.readyState == 0 { s.connect(h) }
    return JustValue.undefined.bits
}

@inline(__always) nonisolated private func es(_ o: UnsafeMutablePointer<JustObject>) -> JustEventSourceImpl {
    justImplOf(o, JustEventSourceImpl.self)
}

nonisolated func justImpl_EventSource_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ url: JustValue,
                                                  _ d: JustIDLDict_EventSourceInit) -> JustValue {
    guard let u = justFetchParseURL(h, justToSwiftString(h, url) ?? "") else {
        return justThrowDOMException(h, "SyntaxError", justWSSyntaxText)
    }
    let s = JustEventSourceImpl()
    s.href = u.serialize(excludeFragment: false)
    s.url = justNewString(h, s.href)
    s.withCredentials = d.withCredentials
    let v = justImplNewWrapper(h, "EventSource", s, newTarget: newTarget)
    if v.isException { return v }
    s.connect(h)
    return v
}
nonisolated func justImpl_EventSource_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let s = es(o)
    s.readyState = 2
    s.reconnectPending = false
    s.stop(h)
    s.updateRoot(h)
}
nonisolated func justImpl_EventSource_get_url(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(es(o).url) }
nonisolated func justImpl_EventSource_get_withCredentials(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { es(o).withCredentials }
nonisolated func justImpl_EventSource_get_readyState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 { es(o).readyState }
nonisolated func justImpl_EventSource_get_onopen(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, es(o), "open") }
nonisolated func justImpl_EventSource_set_onopen(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, es(o), "open", v) }
nonisolated func justImpl_EventSource_get_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, es(o), "message") }
nonisolated func justImpl_EventSource_set_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, es(o), "message", v) }
nonisolated func justImpl_EventSource_get_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, es(o), "error") }
nonisolated func justImpl_EventSource_set_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, es(o), "error", v) }
