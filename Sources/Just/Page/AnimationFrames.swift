// Page/AnimationFrames.swift — BRG-19: requestAnimationFrame / cancelAnimationFrame (+ the webkit-prefixed names),
// requestIdleCallback / cancelIdleCallback / IdleDeadline, and the window's posted tasks (history traversal,
// hashchange, idle periods).
//
// Frames: the host drives them. The first queued callback asks `JustFrameScheduler.scheduleAnimationFrame()`; the host
// then calls `JustContext.runAnimationFrame(timestamp:)`, which runs the callbacks queued before the frame (HTML "run
// the animation frame callbacks": a callback cancelled during the frame does not run, one requested during it waits
// for the next frame), a microtask checkpoint after each, exceptions to `h.errorHook`.
// Idle callbacks: off by default (Safari has none; `JustContext.enableIdleCallbacks()`); each idle period is a host
// task (BRG-02 loop) with a 50 ms deadline.
// Callbacks are owned by the JustHostWindow (untraced roots while pending, like BRG-02's timers).

import Foundation

// MARK: - Animation frames

nonisolated func justWindowRequestFrame(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ cb: JustValue) -> Int32 {
    let w = justHostWindowOf(h, p0)
    w.nextFrameID = w.nextFrameID == Int32.max ? 1 : w.nextFrameID + 1
    w.frames.append((id: w.nextFrameID, callback: justDupped(cb).bits))
    if !w.frameRequested {
        w.frameRequested = true
        w.frameScheduler?.scheduleAnimationFrame()
    }
    return w.nextFrameID
}
nonisolated func justWindowCancelFrame(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ id: Int32) {
    let w = justHostWindowOf(h, p0)
    guard let i = w.frames.firstIndex(where: { $0.id == id }) else { return }
    let cb = w.frames.remove(at: i).callback
    justFree(h, JustValue(bits: cb))
}

nonisolated func justImpl_Window_requestAnimationFrame(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> Int32 {
    justWindowRequestFrame(h, p0, p1)
}
nonisolated func justImpl_Window_webkitRequestAnimationFrame(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> Int32 {
    justWindowRequestFrame(h, p0, p1)
}
nonisolated func justImpl_Window_cancelAnimationFrame(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32) {
    justWindowCancelFrame(h, p0, p1)
}
nonisolated func justImpl_Window_webkitCancelAnimationFrame(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32) {
    justWindowCancelFrame(h, p0, p1)
}
nonisolated func justImpl_Window_webkitCancelRequestAnimationFrame(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32) {
    justWindowCancelFrame(h, p0, p1)
}

/// Calls `cb(arg)` with `this` undefined, then a microtask checkpoint. false = a termination is pending: stop.
nonisolated func justWindowRunCallback(_ h: JustHeapPtr, _ cb: JustValue, _ arg: JustValue) -> Bool {
    var a = arg
    let r = justCall(h, cb, .undefined, &a, 1)
    if !r.isException { justFree(h, r) }
    if !justWindowReportException(h) { return false }
    _ = justRunJobs(h)
    return !justHasException(h) || justWindowReportException(h)
}

// MARK: - Idle callbacks

nonisolated func justImpl_Window_requestIdleCallback(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue,
                                                     _ p2: JustIDLDict_IdleRequestOptions) -> UInt32 {
    let w = justHostWindowOf(h, p0)
    w.nextIdleID = w.nextIdleID == UInt32.max ? 1 : w.nextIdleID + 1
    w.idle.append((id: w.nextIdleID, callback: justDupped(p1).bits))
    if !w.idlePosted { w.idlePosted = true; justWindowPostTask(h, w, .idle) }
    return w.nextIdleID
}
nonisolated func justImpl_Window_cancelIdleCallback(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) {
    let w = justHostWindowOf(h, p0)
    guard let i = w.idle.firstIndex(where: { $0.id == p1 }) else { return }
    let cb = w.idle.remove(at: i).callback
    justFree(h, JustValue(bits: cb))
}

/// IdleDeadline payload: [deadline ms (justLoopNow clock), didTimeout 0/1].
nonisolated let justIdleDeadlineFinalize: JustFinalizeFn = { _, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    p.assumingMemoryBound(to: Double.self).deallocate()
    o.pointee.a = 0
}
nonisolated func justImpl_IdleDeadline_timeRemaining(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double {
    guard let p = justIDLPayload(p0) else { return 0 }
    return max(0, p.assumingMemoryBound(to: Double.self)[0] - justLoopNow(h))
}
nonisolated func justImpl_IdleDeadline_get_didTimeout(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    guard let p = justIDLPayload(p0) else { return false }
    return p.assumingMemoryBound(to: Double.self)[1] != 0
}
nonisolated func justNewIdleDeadline(_ h: JustHeapPtr, deadline: Double) -> JustValue {
    guard let id = justIDLInterfaceId(h, "IdleDeadline") else { return .undefined }
    let cls = justIDLWrapperClass(h, id, finalize: justIdleDeadlineFinalize)
    let p = UnsafeMutablePointer<Double>.allocate(capacity: 2)
    p[0] = deadline; p[1] = 0
    return justIDLNewWrapper(h, id, payload: UnsafeMutableRawPointer(p), cls: cls)
}

/// One idle period: the callbacks queued before it, each with a deadline 50 ms from the period's start.
nonisolated func justWindowRunIdle(_ h: JustHeapPtr, _ w: JustHostWindow) {
    w.idlePosted = false
    let ids = w.idle.map { $0.id }
    let deadline = justLoopNow(h) + 50
    for id in ids {
        guard let i = w.idle.firstIndex(where: { $0.id == id }) else { continue }
        let cb = JustValue(bits: w.idle.remove(at: i).callback)
        let d = justNewIdleDeadline(h, deadline: deadline)
        let go = justWindowRunCallback(h, cb, d)
        justFree(h, d); justFree(h, cb)
        if !go { return }
    }
}

// MARK: - Posted window tasks

nonisolated let justWindowTaskKind: UInt16 = 0x1902

nonisolated enum JustWindowTaskOp {
    case traverse(Int)
    case hashchange(oldURL: String, newURL: String)
    case idle
}
nonisolated final class JustWindowTask {
    let realm: UInt8
    let op: JustWindowTaskOp
    init(realm: UInt8, op: JustWindowTaskOp) { self.realm = realm; self.op = op }
}

nonisolated func justWindowPostTask(_ h: JustHeapPtr, _ w: JustHostWindow, _ op: JustWindowTaskOp) {
    justSetTaskHandler(h, kind: justWindowTaskKind, justWindowTaskHandler)
    let t = JustWindowTask(realm: w.realmIndex, op: op)
    justPostTask(h, kind: justWindowTaskKind, payload: Unmanaged.passRetained(t).toOpaque())
}

nonisolated let justWindowTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let t = Unmanaged<JustWindowTask>.fromOpaque(payload).takeRetainedValue()
    guard run else { return }
    let h = justHeap(hp)
    guard let r = h.pointee.realms[Int(t.realm)], let w = justHostStateIfAny(r)?.window else { return }
    let saved = h.pointee.realm
    if saved != r { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved { justEnterRealm(h, saved) } }
    switch t.op {
    case .idle:
        justWindowRunIdle(h, w)
    case .hashchange(let o, let n):
        w.onPageEvent?(.hashchange(oldURL: o, newURL: n))
    case .traverse(let delta):
        let target = w.index + delta
        guard target >= 0 && target < w.entries.count else { w.navigation?.traverseHistory(by: delta); return }
        let old = w.current
        w.index = target
        if let u = WHATWGURL.parse(w.entries[target].url, base: nil as WHATWGURL?) { w.current = u }
        w.navigation?.sessionHistoryChanged(url: w.current.href, kind: .traverse)
        w.onPageEvent?(.popstate)
        if old.fragment != w.current.fragment && old.serialize(excludeFragment: true) == w.current.serialize(excludeFragment: true) {
            w.onPageEvent?(.hashchange(oldURL: old.href, newURL: w.current.href))
        }
    }
}

// MARK: - Public API

nonisolated public extension JustContext {
    /// Runs this realm's animation frame callbacks (the host's frame tick). Returns how many ran.
    @discardableResult
    func runAnimationFrame(timestamp: Double) -> Int {
        live()
        let w = justHostWindow(realm)
        w.frameRequested = false
        let ids = w.frames.map { $0.id }
        if ids.isEmpty && w.animations.active.isEmpty { return 0 }
        let saved = h.pointee.realm
        if saved != realm { justEnterRealm(h, realm) }
        defer { if h.pointee.realm != saved { justEnterRealm(h, saved) } }
        let players = w.animations.active
        for animation in players where animation.obj != nil { animation.tick(h) }
        if w.animations.active.contains(where: { $0.state == "running" && $0.rate != 0 }) {
            w.frameScheduler?.scheduleAnimationFrame()
        }
        var n = 0
        for id in ids {
            guard let i = w.frames.firstIndex(where: { $0.id == id }) else { continue }
            let cb = JustValue(bits: w.frames.remove(at: i).callback)
            let go = justWindowRunCallback(h, cb, justNumber(timestamp))
            justFree(h, cb)
            n += 1
            if !go { break }
        }
        return n
    }

    /// Whether animation frame callbacks are waiting for `runAnimationFrame`.
    var hasPendingAnimationFrame: Bool { justHostStateIfAny(realm)?.window.map { !$0.frames.isEmpty || $0.animations.active.contains(where: { $0.state == "running" && $0.rate != 0 }) } ?? false }

    /// Adds `requestIdleCallback` / `cancelIdleCallback` to this realm's Window (off by default: Safari has none).
    func enableIdleCallbacks() {
        live()
        let w = justHostWindow(realm)
        guard !w.idleEnabled else { return }
        w.idleEnabled = true
        let saved = h.pointee.realm
        if saved != realm { justEnterRealm(h, realm) }
        defer { if h.pointee.realm != saved { justEnterRealm(h, saved) } }
        guard let c = justIDLCache(h), c.pointee.globalID >= 0 else { return }
        let gid = c.pointee.globalID
        let rows = justIDLInterfaceRow(c, gid).pointee.unforgeable
        for k in rows.indices where justIDLGlobalRowDeferred(h, rows[k]) {
            justIDLReserveInstanceRow(h, realm.pointee.global, gid, k, eager: false)
        }
    }
}
