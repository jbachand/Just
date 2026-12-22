// Timers.swift — BRG-02 (WD-06): setTimeout / setInterval / clearTimeout / clearInterval (HTML 8.6 "Timers"), the
// timer store and the WindowOrWorkerGlobalScope exposure (with BLT-28's queueMicrotask).
//
// HTML timer initialization steps, as implemented (`justTimerInit`):
//   * the global = `this` when it is a realm's global object, the function's realm global for undefined / null,
//     otherwise TypeError "Can only call Window.<op> on instances of Window" (WebKit's binding text);
//   * argument conversion order (WebKit): handler (callable, else ToString: a string compiled as a classic script in
//     the global's realm WHEN THE TIMER FIRES; its SyntaxError is reported then), timeout (`long` = ToInt32, so
//     2^31 -> negative -> 0 and 2^32 + 1 -> 1), the extra arguments (kept +1);
//   * id: per global, starting at 1, shared by setTimeout and setInterval (clearTimeout clears an interval);
//   * nesting level: the running timer task's level (0 outside a timer task); timeout < 0 -> 0; level > 5 and
//     timeout < 4 -> 4; the task's level = level + 1;
//   * order: the deadline heap is keyed (deadline, sequence), which is "run steps after a timeout"'s ordering
//     requirement (an earlier call with a timeout not longer than a later one's completes first).
// The task (`justTimerRunNext`): enter the global's realm, call the handler with `this` = the global and the extra
// arguments (or run the string as a script), report an exception (errorHook) and go on, perform the microtask
// checkpoint, then: cleared meanwhile -> release; repeating -> re-run the initialization steps with the same id
// (new nesting level, new deadline from now); else remove from the map and release.
//
// Retention (D96, CallbackRetentionConformance): each pending timer owns its handler and arguments (+1, untraced:
// a pending timer is a root of everything it holds, as in HTML while its global is alive). A clear releases them at
// once, except for the timer that is running: its values stay until its callback has returned (the call borrows
// them). Firing a one-shot timer, `justTimersReleaseRealm` (realm destroy) and `justTimersTeardown`
// (JustRuntime.teardown / heap destroy) release the rest.

import Foundation

nonisolated struct JustTimer {
    var handler: JustValue = .undefined                  // owned: a callable, or a string
    var args: UnsafeMutablePointer<JustValue>? = nil     // owned extra arguments
    var deadline: Double = 0
    var seq: UInt64 = 0
    var argc: Int32 = 0
    var id: Int32 = 0
    var timeout: Int32 = 0                               // as given (after ToInt32); re-arm clamps it again
    var pos: Int32 = -1                                  // index in the deadline heap; -1 = not queued
    var nesting: Int32 = 0                               // the task's timer nesting level
    var realm: UInt8 = 0
    var flags: UInt8 = 0                                 // JustTimerFlag
}
nonisolated enum JustTimerFlag {
    static let inUse: UInt8 = 1, repeating: UInt8 = 2, running: UInt8 = 4, cleared: UInt8 = 8
    /// BRG-07: an engine-internal timer (`justTimerInitInternal`): no id, not in the global's map.
    static let `internal`: UInt8 = 16
}

@inline(__always) nonisolated private func justTimerKey(_ realm: UInt8, _ id: Int32) -> UInt64 {
    UInt64(realm) << 32 | UInt64(UInt32(bitPattern: id))
}

// MARK: - Deadline heap (binary min-heap of slot indices by (deadline, seq))

@inline(__always) nonisolated private func justTimerBefore(_ s: UnsafeMutablePointer<JustLoopState>, _ a: Int32, _ b: Int32) -> Bool {
    let ta = s.pointee.timers[Int(a)], tb = s.pointee.timers[Int(b)]
    return ta.deadline < tb.deadline || (ta.deadline == tb.deadline && ta.seq < tb.seq)
}
nonisolated private func justTimerHeapSet(_ s: UnsafeMutablePointer<JustLoopState>, _ i: Int, _ slot: Int32) {
    s.pointee.queue[i] = slot
    s.pointee.timers[Int(slot)].pos = Int32(i)
}
nonisolated private func justTimerSiftUp(_ s: UnsafeMutablePointer<JustLoopState>, _ start: Int) {
    var i = start
    let slot = s.pointee.queue[i]
    while i > 0 {
        let p = (i - 1) >> 1
        if !justTimerBefore(s, slot, s.pointee.queue[p]) { break }
        justTimerHeapSet(s, i, s.pointee.queue[p])
        i = p
    }
    justTimerHeapSet(s, i, slot)
}
nonisolated private func justTimerSiftDown(_ s: UnsafeMutablePointer<JustLoopState>, _ start: Int) {
    var i = start
    let n = s.pointee.queue.count
    let slot = s.pointee.queue[i]
    while true {
        var c = 2 * i + 1
        if c >= n { break }
        if c + 1 < n && justTimerBefore(s, s.pointee.queue[c + 1], s.pointee.queue[c]) { c += 1 }
        if !justTimerBefore(s, s.pointee.queue[c], slot) { break }
        justTimerHeapSet(s, i, s.pointee.queue[c])
        i = c
    }
    justTimerHeapSet(s, i, slot)
}
nonisolated private func justTimerHeapPush(_ s: UnsafeMutablePointer<JustLoopState>, _ slot: Int32) {
    s.pointee.queue.append(slot)
    justTimerSiftUp(s, s.pointee.queue.count - 1)
}
/// Removes the queued slot at heap index `i`.
nonisolated private func justTimerHeapRemove(_ s: UnsafeMutablePointer<JustLoopState>, _ i: Int) {
    let removed = s.pointee.queue[i]
    let last = s.pointee.queue.removeLast()
    s.pointee.timers[Int(removed)].pos = -1
    if i < s.pointee.queue.count {
        justTimerHeapSet(s, i, last)
        justTimerSiftDown(s, i)
        justTimerSiftUp(s, Int(s.pointee.timers[Int(last)].pos))
    }
}

// MARK: - Store

/// Releases the slot's values and frees it (the slot must not be queued).
nonisolated private func justTimerRelease(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustLoopState>, _ slot: Int32) {
    let t = s.pointee.timers[Int(slot)]
    s.pointee.timers[Int(slot)] = JustTimer()
    s.pointee.freeSlots.append(slot)
    justFree(h, t.handler)
    if let a = t.args {
        for i in 0..<Int(t.argc) { justFree(h, a[i]) }
        a.deallocate()
    }
}

/// (Re-)queues `slot` per the initialization steps' clamping, from `level` (the nesting level the steps see).
nonisolated private func justTimerArm(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustLoopState>, _ slot: Int32, level: Int32) {
    var timeout = max(s.pointee.timers[Int(slot)].timeout, 0)
    if level > 5 && timeout < 4 { timeout = 4 }
    let now = justLoopNow(h)
    s.pointee.seq &+= 1
    s.pointee.timers[Int(slot)].nesting = level < Int32.max ? level + 1 : level
    s.pointee.timers[Int(slot)].deadline = now + Double(timeout)
    s.pointee.timers[Int(slot)].seq = s.pointee.seq
    justTimerHeapPush(s, slot)
}

/// The timer initialization steps for a new timer. `handler` and `args` are consumed. Returns the id.
nonisolated func justTimerInit(_ h: JustHeapPtr, realm: UInt8, handler: JustValue, timeout: Int32,
                               args: UnsafeMutablePointer<JustValue>?, argc: Int, repeating: Bool) -> Int32 {
    let s = justLoopState(h)
    // An id unique in this global's map of active timers (wraps after 2^31 - 1, skipping live ids).
    var id = s.pointee.nextID[Int(realm)]
    while s.pointee.active[justTimerKey(realm, id)] != nil { id = id == Int32.max ? 1 : id + 1 }
    s.pointee.nextID[Int(realm)] = id == Int32.max ? 1 : id + 1
    let slot: Int32
    if let f = s.pointee.freeSlots.popLast() { slot = f } else {
        slot = Int32(s.pointee.timers.count)
        s.pointee.timers.append(JustTimer())
    }
    s.pointee.timers[Int(slot)] = JustTimer(handler: handler, args: args, deadline: 0, seq: 0, argc: Int32(argc), id: id,
                                            timeout: timeout, pos: -1, nesting: 0, realm: realm,
                                            flags: JustTimerFlag.inUse | (repeating ? JustTimerFlag.repeating : 0))
    s.pointee.active[justTimerKey(realm, id)] = slot
    justTimerArm(h, s, slot, level: max(s.pointee.runningNesting, 0))
    return id
}

/// BRG-07: an engine-internal one-shot timer (AbortSignal.timeout's "run steps after a timeout"): same deadline heap
/// and task (callback with `this` = the global, then the microtask checkpoint), but no id: setTimeout's ids are not
/// consumed and clearTimeout cannot reach it. Nesting level 0 (no clamping). `handler` (a callable) is consumed; it is
/// released when the timer fires, at realm destroy (`justTimersReleaseRealm`) or at teardown. `timeout` in ms,
/// clamped to [0, Int32.max] (about 24.8 days; WebKit's timers clamp the same way).
/// Returns the slot (BLT-15's `justTimerCancelInternal`).
@discardableResult
nonisolated func justTimerInitInternal(_ h: JustHeapPtr, realm: UInt8, handler: JustValue, timeout: Double) -> Int32 {
    let s = justLoopState(h)
    let slot: Int32
    if let f = s.pointee.freeSlots.popLast() { slot = f } else {
        slot = Int32(s.pointee.timers.count)
        s.pointee.timers.append(JustTimer())
    }
    let t = Int32(max(0, min(timeout, Double(Int32.max))))
    s.pointee.timers[Int(slot)] = JustTimer(handler: handler, args: nil, deadline: 0, seq: 0, argc: 0, id: 0,
                                            timeout: t, pos: -1, nesting: 0, realm: realm,
                                            flags: JustTimerFlag.inUse | JustTimerFlag.internal)
    justTimerArm(h, s, slot, level: 0)
    return slot
}

/// BLT-15: cancels a pending internal timer (Atomics.waitAsync's timeout after a notify) and releases its handler.
/// The caller knows the timer has not fired (it tracks that itself); `handler` = the bits it was made with, checked
/// as a guard. No-op for a running or released slot.
nonisolated func justTimerCancelInternal(_ h: JustHeapPtr, slot: Int32, handler: UInt64) {
    guard slot >= 0, let s = justLoopStateIfAny(h), Int(slot) < s.pointee.timers.count else { return }
    let t = s.pointee.timers[Int(slot)]
    guard t.flags & JustTimerFlag.internal != 0, t.flags & JustTimerFlag.running == 0, t.handler.bits == handler else { return }
    if t.pos >= 0 { justTimerHeapRemove(s, Int(t.pos)) }
    justTimerRelease(h, s, slot)
}

/// clearTimeout / clearInterval: removes `id` from the global's map; releases the timer unless it is running.
nonisolated func justTimerClear(_ h: JustHeapPtr, realm: UInt8, id: Int32) {
    guard let s = justLoopStateIfAny(h), let slot = s.pointee.active.removeValue(forKey: justTimerKey(realm, id)) else { return }
    let t = s.pointee.timers[Int(slot)]
    if t.flags & JustTimerFlag.running != 0 { s.pointee.timers[Int(slot)].flags |= JustTimerFlag.cleared; return }
    if t.pos >= 0 { justTimerHeapRemove(s, Int(t.pos)) }
    justTimerRelease(h, s, slot)
}

/// The earliest pending deadline (loop clock milliseconds), nil when no timer is pending.
nonisolated func justTimersNextDeadline(_ h: JustHeapPtr) -> Double? {
    guard let s = justLoopStateIfAny(h), let first = s.pointee.queue.first else { return nil }
    return s.pointee.timers[Int(first)].deadline
}
/// Pending timers (every global).
nonisolated func justTimersPending(_ h: JustHeapPtr) -> Int { justLoopStateIfAny(h)?.pointee.queue.count ?? 0 }
@inline(__always) nonisolated func justTimerDue(_ h: JustHeapPtr) -> Bool {
    guard let d = justTimersNextDeadline(h) else { return false }
    return d <= justLoopNow(h)
}

/// Runs the earliest timer when it is due (one task, its microtask checkpoint included). False when none is due.
nonisolated func justTimerRunNext(_ h: JustHeapPtr) -> Bool {
    guard justTimerDue(h) else { return false }
    let s = justLoopState(h)
    let slot = s.pointee.queue[0]
    justTimerHeapRemove(s, 0)
    s.pointee.timers[Int(slot)].flags |= JustTimerFlag.running
    let t = s.pointee.timers[Int(slot)]            // values stay owned by the slot while it runs (a clear defers)
    let savedNesting = s.pointee.runningNesting
    s.pointee.runningNesting = t.nesting
    if let realm = h.pointee.realms[Int(t.realm)] {
        let saved = h.pointee.realm, savedIndex = saved.pointee.index
        if realm != saved { justEnterRealm(h, realm) }
        let global = JustValue.obj(realm.pointee.global)
        if t.handler.isString {
            justTimerRunScript(h, t.handler)
        } else {
            let r = justCall(h, t.handler, global, t.args.map { UnsafePointer($0) }, Int(t.argc))
            if !r.isException { justFree(h, r) }
        }
        justLoopReport(h)
        // HTML "clean up after running script": the checkpoint belongs to the task (nesting level still set).
        if !justLoopTerminated(h) { _ = justRunJobs(h) }
        if h.pointee.realm != saved, h.pointee.realms[Int(savedIndex)] == saved { justEnterRealm(h, saved) }
    }
    s.pointee.runningNesting = savedNesting
    // The slot index is stable (slots are never moved); its record may have changed (cleared, realm destroyed).
    var cur = s.pointee.timers[Int(slot)]
    cur.flags &= ~JustTimerFlag.running
    s.pointee.timers[Int(slot)].flags = cur.flags
    if cur.flags & JustTimerFlag.cleared != 0 {
        justTimerRelease(h, s, slot)
    } else if cur.flags & JustTimerFlag.repeating != 0 {
        justTimerArm(h, s, slot, level: cur.nesting)
    } else {
        if cur.flags & JustTimerFlag.internal == 0 { s.pointee.active[justTimerKey(cur.realm, cur.id)] = nil }
        justTimerRelease(h, s, slot)
    }
    return true
}

/// A string handler: compiled as a classic script in `realm` (sloppy, global scope) and run. A compile error is
/// left pending (reported by the caller).
nonisolated private func justTimerRunScript(_ h: JustHeapPtr, _ text: JustValue) {
    let source = justStringCellToSwift(text.strPtr)
    let out: JustDriver.Output
    do {
        out = try JustDriver.compile(source, heap: h, options: JustDriverOptions(goal: .script, filename: ""))
    } catch let e as JustDriverError {
        _ = justThrow(h, e.errorType, e.message)
        return
    } catch {
        _ = justThrow(h, .syntaxError, "\(error)")
        return
    }
    let v = justRun(h, out.code)
    if !v.isException { justFree(h, v) }
}

/// Realm destroy: every timer of the realm's global released (a running one when its callback returns).
nonisolated func justTimersReleaseRealm(_ h: JustHeapPtr, _ realm: UInt8) {
    guard let s = justLoopStateIfAny(h) else { return }
    for (k, slot) in s.pointee.active where UInt8(truncatingIfNeeded: k >> 32) == realm {
        s.pointee.active[k] = nil
        let t = s.pointee.timers[Int(slot)]
        if t.flags & JustTimerFlag.running != 0 { s.pointee.timers[Int(slot)].flags |= JustTimerFlag.cleared; continue }
        if t.pos >= 0 { justTimerHeapRemove(s, Int(t.pos)) }
        justTimerRelease(h, s, slot)
    }
    // BRG-07: internal timers of the realm (not in the map).
    for i in 0..<s.pointee.timers.count {
        let t = s.pointee.timers[i]
        guard t.flags & JustTimerFlag.internal != 0, t.realm == realm else { continue }
        if t.flags & JustTimerFlag.running != 0 { s.pointee.timers[i].flags |= JustTimerFlag.cleared; continue }
        if t.pos >= 0 { justTimerHeapRemove(s, Int(t.pos)) }
        justTimerRelease(h, s, Int32(i))
    }
    s.pointee.nextID[Int(realm)] = 1
}

/// Teardown (no script running): every pending timer released while the heap is whole. Idempotent.
nonisolated func justTimersTeardown(_ h: JustHeapPtr) {
    guard let s = justLoopStateIfAny(h) else { return }
    s.pointee.active.removeAll()
    s.pointee.queue.removeAll()
    for i in 0..<s.pointee.timers.count where s.pointee.timers[i].flags != 0 {
        s.pointee.timers[i].pos = -1
        justTimerRelease(h, s, Int32(i))
    }
}

// MARK: - Natives (WebKit binding texts: Tests/JustTests/Golden/timers.webkit.txt)

/// The realm index of the WindowOrWorkerGlobalScope `this` stands for, nil when the brand check fails.
@inline(__always) nonisolated private func justTimerGlobalRealm(_ h: JustHeapPtr, _ this: UInt64, _ callee: UnsafeMutableRawPointer) -> UInt8? {
    let v = JustValue(bits: this)
    if v.isUndefinedOrNull { return justCallee(callee).pointee.realm }
    if v.isObj, let r = h.pointee.realms[Int(v.objPtr.pointee.realm)], r.pointee.global == v.objPtr { return r.pointee.index }
    return nil
}

/// setTimeout (magic 0) / setInterval (magic 1): (handler, timeout = 0, ...arguments) -> id.
nonisolated let justSetTimerFn: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let repeating = justMagic(callee) == 1
    guard let realm = justTimerGlobalRealm(h, this, callee) else {
        return repeating ? justIDLThrowThis(h, "Window", "setInterval") : justIDLThrowThis(h, "Window", "setTimeout")
    }
    let n = justArgc(argc)
    if n < 1 { return justIDLThrowNotEnoughArgs(h) }
    if let owner = h.pointee.realms[Int(realm)], justHostStateIfAny(owner)?.window?.retiredFrameDocument == true {
        return JustValue.int(0).bits
    }
    let a0 = justArg(argv, argc, 0)
    let handler: JustValue
    if justIsCallable(h, a0) {
        handler = justDupped(a0)
    } else {
        let s = justToString(h, a0)
        if s.isException { return JustValue.exception.bits }
        handler = s
    }
    var timeout: Int32 = 0
    if n >= 2 {
        guard let t = justToInt32(h, justArg(argv, argc, 1)) else { justFree(h, handler); return JustValue.exception.bits }
        timeout = t
    }
    var args: UnsafeMutablePointer<JustValue>? = nil
    if n > 2 {
        let p = UnsafeMutablePointer<JustValue>.allocate(capacity: n - 2)
        for i in 2..<n { (p + (i - 2)).initialize(to: justDupped(justArg(argv, argc, i))) }
        args = p
    }
    let id = justTimerInit(h, realm: realm, handler: handler, timeout: timeout, args: args, argc: max(n - 2, 0), repeating: repeating)
    return JustValue.int(id).bits
}

/// clearTimeout (magic 0) / clearInterval (magic 1): (id = 0).
nonisolated let justClearTimerFn: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let realm = justTimerGlobalRealm(h, this, callee) else {
        return justMagic(callee) == 1 ? justIDLThrowThis(h, "Window", "clearInterval") : justIDLThrowThis(h, "Window", "clearTimeout")
    }
    var id: Int32 = 0
    if justArgc(argc) >= 1 {
        guard let v = justToInt32(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
        id = v
    }
    if id > 0 { justTimerClear(h, realm: realm, id: id) }
    return JustValue.undefined.bits
}

// MARK: - Exposure (WindowOrWorkerGlobalScope members, WebKit window order)

/// The event-loop members of a window / worker global, in WebKit's window key order (WKWebView probe:
/// `..., atob, btoa, setTimeout, clearTimeout, setInterval, clearInterval, queueMicrotask, createImageBitmap, ...`).
/// Operations on a [Global] interface: own {W, E, C} data properties of the global.
nonisolated let justTimerOps: [(name: String, length: Int, fn: JustNativeFn, magic: Int16)] = [
    ("setTimeout", 1, justSetTimerFn, 0),
    ("clearTimeout", 0, justClearTimerFn, 0),
    ("setInterval", 1, justSetTimerFn, 1),
    ("clearInterval", 0, justClearTimerFn, 1),
    ("queueMicrotask", 1, justQueueMicrotaskFn, 0),
]

/// The function a lazy host-op global entry stands for (owned), made in the current realm.
nonisolated func justTimerOpValue(_ h: JustHeapPtr, _ index: Int) -> JustValue {
    guard index < justTimerOps.count else { return .undefined }
    let op = justTimerOps[index]
    return justNewBuiltinFunction(h, op.fn, name: justAtom(h, op.name), length: op.length, magic: op.magic)
}

/// Puts setTimeout, clearTimeout, setInterval, clearInterval, queueMicrotask on the current realm's global `g`.
/// `lazy`: DOM-15 kind-lazy entries (nothing is made until touched; enumeration materialises them in order);
/// otherwise plain properties now. An existing key is redefined in place.
nonisolated func justTimersInstall(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, lazy: Bool) {
    for i in 0..<justTimerOps.count {
        let a = justAtom(h, justTimerOps[i].name)
        if lazy {
            justLazyGlobalReserve(h, g, a, UInt32(i) | JustIDLLazyWhat.hostOp << 16, flags: JP.cwe)
        } else {
            _ = justDefineValue(h, g, a, justTimerOpValue(h, i), flags: JP.cwe)
        }
    }
}
