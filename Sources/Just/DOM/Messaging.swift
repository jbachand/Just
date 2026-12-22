// DOM/Messaging.swift — BRG-07: MessageChannel / MessagePort / MessageEvent (HTML §9.4-9.5 "Channel messaging") and
// BroadcastChannel (HTML §9.6, same runtime = same heap), the impl side of brg07.idl.
//
// Behaviour (HTML spec; error texts from JeffJS's sources where it has them, else the BRG-01 DOMException default):
//   * a port's message queue starts disabled; `start()` or setting `onmessage` enables it (addEventListener does not);
//   * each message is ONE task in BRG-02's host task queue (kind `justMessagingTaskKind`), so the loop alternates it
//     with due timers and runs a microtask checkpoint after it (`p,t,m1,m2` / `t0,m1,p1,m2,p2` orders);
//   * postMessage serializes first (DataCloneError, BRG-01's default text, even when the port is closed or
//     the peer is gone); a port in its own transfer list: DataCloneError; close() disentangles both ports; messages
//     already queued at the receiver survive the SENDER's close but not the receiver's;
//   * MessageEvent from a port: origin "", lastEventId "", source null, ports = the transferred ports (frozen array);
//     not cancelable, not bubbling, trusted;
//   * BroadcastChannel: every other open channel of the same name in this runtime gets the message, in creation
//     order, one task each; closed: InvalidStateError; origin = "null" (Just has no
//     document origin yet).
// Lifetime: an entangled, open port with `message` listeners is rooted while its peer is alive or messages are
// queued for it; an open BroadcastChannel with `message` / `messageerror` listeners is rooted (HTML GC rules).

import Foundation

/// Host task kind of message delivery (CORE-24 MPSC queue; kind 0 is the facade's closure tasks).
nonisolated let justMessagingTaskKind: UInt16 = 7

// MARK: - MessagePort

nonisolated final class JustMessagePortImpl: JustEventTargetImpl {
    weak var peer: JustMessagePortImpl?
    var queue: [JustSerialized] = []
    var enabled = false
    var closed = false
    var detached = false                              // shipped through a transfer list
    var scheduled = 0                                 // delivery tasks posted and not yet run

    var peerAlive: Bool { peer.map { $0.obj != nil && !$0.detached } ?? false }

    override func listenersChanged(_ h: JustHeapPtr) { updateRoot(h) }
    override func release(_ h: JustHeapPtr) { super.release(h); queue = [] }
    override func finalized(_ h: JustHeapPtr) {
        if let p = peer, p.obj != nil, !justCycleDying(p.obj!) { p.peer = nil; p.updateRoot(h) }
        peer = nil
    }

    func updateRoot(_ h: JustHeapPtr) {
        guard obj != nil else { return }
        let listening = hasListeners("message") || hasListeners("messageerror")
        if !closed && !detached && listening && (peerAlive || (enabled && !queue.isEmpty) || scheduled > 0) { root(h) } else { unroot(h) }
    }

    func schedule(_ h: JustHeapPtr) {
        guard enabled, !closed, !detached else { return }
        while scheduled < queue.count {
            scheduled += 1
            justMessagingEnsureHandler(h)
            justPostTask(h, kind: justMessagingTaskKind, payload: Unmanaged.passRetained(JustMessageTask.port(self)).toOpaque())
        }
    }
}

/// What a delivery task carries (retained Swift object; no JS values).
nonisolated final class JustMessageTask {
    let port: JustMessagePortImpl?
    let channel: JustBroadcastChannelImpl?
    let message: JustSerialized?
    private init(port: JustMessagePortImpl?, channel: JustBroadcastChannelImpl?, message: JustSerialized?) {
        self.port = port; self.channel = channel; self.message = message
    }
    static func port(_ p: JustMessagePortImpl) -> JustMessageTask { JustMessageTask(port: p, channel: nil, message: nil) }
    static func broadcast(_ c: JustBroadcastChannelImpl, _ m: JustSerialized) -> JustMessageTask { JustMessageTask(port: nil, channel: c, message: m) }
}

nonisolated private let justMessagingTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let task = Unmanaged<JustMessageTask>.fromOpaque(payload).takeRetainedValue()
    guard run else { return }
    let h = justHeap(hp)
    if let p = task.port {
        p.scheduled -= 1
        guard let o = p.obj, p.enabled, !p.closed, !p.detached, !p.queue.isEmpty else { p.updateRoot(h); return }
        let m = p.queue.removeFirst()
        let keep = p.value()
        justDeliverMessage(h, p, o, m, origin: "")
        p.updateRoot(h)
        justFree(h, keep)
    } else if let c = task.channel, let m = task.message {
        guard let o = c.obj, !c.closed else { return }
        let keep = c.value()
        justDeliverMessage(h, c, o, m, origin: "null")
        justFree(h, keep)
    }
}

nonisolated func justMessagingEnsureHandler(_ h: JustHeapPtr) {
    let q = justTaskQ(h)
    if Int(justMessagingTaskKind) < q.pointee.handlerCap, q.pointee.handlers.unsafelyUnwrapped[Int(justMessagingTaskKind)] != nil { return }
    justSetTaskHandler(h, kind: justMessagingTaskKind, justMessagingTaskHandler)
}

/// The message task steps: in the target's realm, deserialize (transferred ports become new ports there) and fire
/// `message` (or `messageerror` when deserialization fails).
nonisolated private func justDeliverMessage(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ o: UnsafeMutablePointer<JustObject>,
                                            _ m: JustSerialized, origin: String) {
    guard let realm = h.pointee.realms[Int(o.pointee.realm)] else { return }
    let saved = h.pointee.realm, savedIndex = saved.pointee.index
    if realm != saved { justEnterRealm(h, realm) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(savedIndex)] == saved { justEnterRealm(h, saved) } }
    guard let (ev, e) = justMakeDeliveredMessageEvent(h, m, origin: origin) else { return }
    _ = justDispatchEvent(h, t, ev, e)
    justFree(h, ev)
}

/// Deserializes in the receiving realm, then returns an owned trusted event and its payload.
nonisolated func justMakeDeliveredMessageEvent(_ h: JustHeapPtr, _ m: JustSerialized, origin: String,
                                               source: JustValue = .null) -> (JustValue, JustMessageEventImpl)? {
    var newPorts: [JustValue] = []
    defer { for p in newPorts { justFree(h, p) } }
    var failed = false
    for old in m.ports {
        let (v, _) = justShipPort(h, old)
        if v.isException { failed = true; break }
        newPorts.append(v)
    }
    let data = failed ? .exception : justDeserializeMessage(h, m, ports: newPorts)
    failed = data.isException
    if failed {
        guard let x = justTakeCatchableException(h) else { return nil }
        justFree(h, x)
    }
    let e = JustMessageEventImpl()
    let type = justNewString(h, failed ? "messageerror" : "message")
    justEventInit(h, e, type: type, bubbles: false, cancelable: false, trusted: true)
    justFree(h, type)
    e.data = failed ? .null : data
    e.origin = justNewString(h, origin)
    e.lastEventId = justNewString(h, "")
    e.source = justDupped(source)
    e.portList = failed ? [] : newPorts.map { justDupped($0) }
    let ev = justImplNewWrapper(h, "MessageEvent", e)
    if ev.isException { justLoopReport(h); return nil }
    return (ev, e)
}

/// Ships a transferred port into the current realm: a new MessagePort takes over the old one's entanglement and
/// queue; the old one is detached. Owned wrapper + impl.
nonisolated func justShipPort(_ h: JustHeapPtr, _ old: JustMessagePortImpl) -> (JustValue, JustMessagePortImpl) {
    let n = JustMessagePortImpl()
    n.queue = old.queue
    old.queue = []
    if let p = old.peer { n.peer = p; p.peer = n }
    old.peer = nil
    let v = justImplNewWrapper(h, "MessagePort", n)
    if old.obj != nil { old.updateRoot(h) }
    if let p = n.peer { p.updateRoot(h) }
    return (v, n)
}

// MARK: - Generated impl contract: MessageChannel

nonisolated final class JustMessageChannelImpl: JustWrapperImpl {
    var port1: JustValue = .undefined, port2: JustValue = .undefined     // owned
    override func release(_ h: JustHeapPtr) {
        let a = port1, b = port2
        port1 = .undefined; port2 = .undefined
        justFree(h, a); justFree(h, b)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, port1); justVisitValue(visit, ctx, port2)
    }
}

nonisolated func justImpl_MessageChannel_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    let a = JustMessagePortImpl(), b = JustMessagePortImpl()
    a.peer = b; b.peer = a
    let av = justImplNewWrapper(h, "MessagePort", a)
    if av.isException { return av }
    let bv = justImplNewWrapper(h, "MessagePort", b)
    if bv.isException { justFree(h, av); return bv }
    let c = JustMessageChannelImpl()
    c.port1 = av; c.port2 = bv
    return justImplNewWrapper(h, "MessageChannel", c, newTarget: newTarget)
}
nonisolated func justImpl_MessageChannel_get_port1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustMessageChannelImpl.self).port1)
}
nonisolated func justImpl_MessageChannel_get_port2(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustMessageChannelImpl.self).port2)
}

// MARK: - Generated impl contract: MessagePort

@inline(__always) nonisolated private func port(_ o: UnsafeMutablePointer<JustObject>) -> JustMessagePortImpl {
    justImplOf(o, JustMessagePortImpl.self)
}

/// HTML "message port post message steps".
nonisolated private func justPortPost(_ h: JustHeapPtr, _ p: JustMessagePortImpl, _ message: JustValue, _ transfer: JustValueList) {
    let list = UnsafeBufferPointer(start: transfer.ptr, count: Int(transfer.count))
    if let me = p.obj, list.contains(where: { $0.isObj && $0.objPtr == me }) {
        justThrowDataClone(h)
        return
    }
    // Shipped ports leave this side inside the transfer steps (their wrappers become inert).
    guard let s = justSerializeForMessage(h, message, transfer: list) else { return }
    guard !p.detached, let target = p.peer, target.obj != nil || target.scheduled > 0 else { return }
    target.queue.append(s)
    target.schedule(h)
    target.updateRoot(h)
}

nonisolated func justImpl_MessagePort_postMessage_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue,
                                                    _ transfer: JustValueList) {
    justPortPost(h, port(o), message, transfer)
}
nonisolated func justImpl_MessagePort_postMessage_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue,
                                                    _ options: JustIDLDict_StructuredSerializeOptions) {
    justPortPost(h, port(o), message, options.transfer)
}
nonisolated func justImpl_MessagePort_start(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let p = port(o)
    if p.enabled || p.detached { return }
    p.enabled = true
    p.schedule(h)
    p.updateRoot(h)
}
nonisolated func justImpl_MessagePort_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let p = port(o)
    p.closed = true
    p.queue = []
    let other = p.peer
    p.peer = nil
    if let q = other { q.peer = nil; q.updateRoot(h) }
    p.updateRoot(h)
}
nonisolated func justImpl_MessagePort_get_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, port(o), "message")
}
nonisolated func justImpl_MessagePort_set_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, port(o), "message", v)
    // HTML: setting onmessage enables the port message queue (as if start() were called).
    if !v.isUndefinedOrNull { justImpl_MessagePort_start(h, o) }
}
nonisolated func justImpl_MessagePort_get_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, port(o), "messageerror")
}
nonisolated func justImpl_MessagePort_set_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, port(o), "messageerror", v)
}

// MARK: - Generated impl contract: MessageEvent

nonisolated final class JustMessageEventImpl: JustEventImpl {
    var data: JustValue = .null                       // owned
    var origin: JustValue = .undefined                // owned string
    var lastEventId: JustValue = .undefined           // owned string
    var source: JustValue = .null                     // owned (Window, MessagePort, or null)
    var portList: [JustValue] = []                    // owned
    var portsArray: JustValue = .undefined            // owned frozen array, made on first read

    override func release(_ h: JustHeapPtr) {
        super.release(h)
        let vals = [data, origin, lastEventId, source, portsArray] + portList
        data = .null; origin = .undefined; lastEventId = .undefined; source = .null; portsArray = .undefined; portList = []
        for v in vals { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        for v in [data, origin, lastEventId, source, portsArray] { justVisitValue(visit, ctx, v) }
        for v in portList { justVisitValue(visit, ctx, v) }
    }
    func setPorts(_ h: JustHeapPtr, _ l: JustValueList) {
        let old = portList + [portsArray]
        portsArray = .undefined
        portList = (0..<Int(l.count)).map { justDupped(l.ptr.unsafelyUnwrapped[$0]) }
        for v in old { justFree(h, v) }
    }
}

@inline(__always) nonisolated private func mev(_ o: UnsafeMutablePointer<JustObject>) -> JustMessageEventImpl {
    justImplOf(o, JustMessageEventImpl.self)
}
@inline(__always) nonisolated private func justReplace(_ h: JustHeapPtr, _ slot: inout JustValue, _ v: JustValue /*borrowed*/) {
    let o = slot; slot = justDupped(v); justFree(h, o)
}
nonisolated private func justStringOr(_ h: JustHeapPtr, _ v: JustValue, _ d: String) -> JustValue {
    v.isString ? v : justNewString(h, d)
}

nonisolated func justImpl_MessageEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                   _ d: JustIDLDict_MessageEventInit) -> JustValue {
    let e = JustMessageEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.data = justDupped(d.data)
    e.origin = d.origin.isString ? justDupped(d.origin) : justNewString(h, "")
    e.lastEventId = d.lastEventId.isString ? justDupped(d.lastEventId) : justNewString(h, "")
    if let s = d.source { e.source = justDupped(.obj(s)) }
    e.setPorts(h, d.ports)
    return justImplNewWrapper(h, "MessageEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_MessageEvent_initMessageEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                       _ bubbles: Bool, _ cancelable: Bool, _ data: JustValue, _ origin: JustValue,
                                                       _ lastEventId: JustValue, _ source: UnsafeMutablePointer<JustObject>?,
                                                       _ ports: JustValueList) {
    let e = mev(o)
    if e.dispatching { return }
    justImpl_Event_initEvent(h, o, type, bubbles, cancelable)
    justReplace(h, &e.data, data)
    let ov = justStringOr(h, origin, ""); justReplace(h, &e.origin, ov); if ov.bits != origin.bits { justFree(h, ov) }
    let lv = justStringOr(h, lastEventId, ""); justReplace(h, &e.lastEventId, lv); if lv.bits != lastEventId.bits { justFree(h, lv) }
    justReplace(h, &e.source, source.map { .obj($0) } ?? .null)
    e.setPorts(h, ports)
}
nonisolated func justImpl_MessageEvent_get_origin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(mev(o).origin) }
nonisolated func justImpl_MessageEvent_get_lastEventId(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(mev(o).lastEventId) }
nonisolated func justImpl_MessageEvent_get_source(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(mev(o).source) }
nonisolated func justImpl_MessageEvent_get_data(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(mev(o).data) }
/// FrozenArray<MessagePort>: one frozen Array per event (the same object on every read).
nonisolated func justImpl_MessageEvent_get_ports(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let e = mev(o)
    if e.portsArray.isObj { return justDupped(e.portsArray) }
    let a = e.portList.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress ?? UnsafePointer(bitPattern: 8)!, $0.count, consume: false) }
    if a.isException { return a }
    _ = justSetIntegrity(h, a.objPtr, .frozen)
    e.portsArray = justDupped(a)
    return a
}

// MARK: - BroadcastChannel

nonisolated final class JustWeakChannel { weak var c: JustBroadcastChannelImpl?; init(_ c: JustBroadcastChannelImpl) { self.c = c } }
/// Per-heap registry (on BRG-02's JustLoopState): name -> channels in creation order.
nonisolated final class JustBroadcastRegistry { var channels: [String: [JustWeakChannel]] = [:] }

nonisolated private func justBroadcastRegistry(_ h: JustHeapPtr) -> JustBroadcastRegistry {
    let s = justLoopState(h)
    if let r = s.pointee.broadcast as? JustBroadcastRegistry { return r }
    let r = JustBroadcastRegistry()
    s.pointee.broadcast = r
    return r
}

nonisolated final class JustBroadcastChannelImpl: JustEventTargetImpl {
    var name: JustValue = .undefined                  // owned string
    var key = ""
    var closed = false
    override func release(_ h: JustHeapPtr) { super.release(h); let n = name; name = .undefined; justFree(h, n) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { super.trace(visit, ctx); justVisitValue(visit, ctx, name) }
    override func listenersChanged(_ h: JustHeapPtr) { updateRoot(h) }
    func updateRoot(_ h: JustHeapPtr) {
        if !closed && (hasListeners("message") || hasListeners("messageerror")) { root(h) } else { unroot(h) }
    }
}

@inline(__always) nonisolated private func bc(_ o: UnsafeMutablePointer<JustObject>) -> JustBroadcastChannelImpl {
    justImplOf(o, JustBroadcastChannelImpl.self)
}

nonisolated func justImpl_BroadcastChannel_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ name: JustValue) -> JustValue {
    let c = JustBroadcastChannelImpl()
    c.name = justDupped(name)
    c.key = String(decoding: justUnitsOf(h, name), as: UTF16.self)
    let v = justImplNewWrapper(h, "BroadcastChannel", c, newTarget: newTarget)
    if v.isException { return v }
    let r = justBroadcastRegistry(h)
    var list = r.channels[c.key, default: []]
    list.removeAll { $0.c?.obj == nil }
    list.append(JustWeakChannel(c))
    r.channels[c.key] = list
    return v
}
nonisolated private func justUnitsOf(_ h: JustHeapPtr, _ s: JustValue) -> [UInt16] {
    let u = justStringUnits(h, s)
    return (0..<u.count).map { u[$0] }
}
nonisolated func justImpl_BroadcastChannel_postMessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue) {
    let c = bc(o)
    // Closed: InvalidStateError with the default text (JeffJS has none; its polyfill returns silently).
    if c.closed { justThrowDOMException(h, "InvalidStateError"); return }
    guard let s = justSerializeForMessage(h, message, transfer: UnsafeBufferPointer(start: nil, count: 0)) else { return }
    let r = justBroadcastRegistry(h)
    for w in r.channels[c.key] ?? [] {
        guard let d = w.c, d !== c, d.obj != nil, !d.closed else { continue }
        justMessagingEnsureHandler(h)
        justPostTask(h, kind: justMessagingTaskKind, payload: Unmanaged.passRetained(JustMessageTask.broadcast(d, s)).toOpaque())
    }
}
nonisolated func justImpl_BroadcastChannel_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let c = bc(o)
    c.closed = true
    let r = justBroadcastRegistry(h)
    r.channels[c.key]?.removeAll { $0.c === c || $0.c?.obj == nil }
    c.updateRoot(h)
}
nonisolated func justImpl_BroadcastChannel_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(bc(o).name) }
nonisolated func justImpl_BroadcastChannel_get_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, bc(o), "message")
}
nonisolated func justImpl_BroadcastChannel_set_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, bc(o), "message", v)
}
nonisolated func justImpl_BroadcastChannel_get_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, bc(o), "messageerror")
}
nonisolated func justImpl_BroadcastChannel_set_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, bc(o), "messageerror", v)
}
