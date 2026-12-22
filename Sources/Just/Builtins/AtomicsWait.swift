// AtomicsWait.swift — BLT-15: Atomics.wait / waitAsync / notify (ES 25.4.3.14, 25.4.3.15, 25.4.3.17 / DoWait) over
// ONE per-process waiter list keyed by the element's address (data pointer + byte index), so agents on different
// threads whose heaps view the same SharedArrayBuffer bytes (external shared buffers over one block) wait and
// notify each other. Texts / order: Atomics.swift's header; [[CanBlock]] text from `jsc --can-block-is-false`.
//
// The list is the spec's WaiterList critical section: the value comparison, the append and every removal happen
// under `justAtomicsWaiters.lock`, so a notify between the comparison and the sleep cannot be lost.
//   * wait (sync): [[CanBlock]] false (a window agent: `justAtomicsSetCanBlock`, set by `justInstallWebSurface` for
//     `.window`; `JustRuntime.agentCanBlock`) = TypeError after the conversions; otherwise the thread sleeps on its
//     own condition variable (relative timed wait on the monotonic clock) until notified or timed out. Nothing on
//     the heap runs meanwhile (no interrupt reaches a sleeping wait: a terminate request waits for the timeout).
//   * waitAsync: a waiter owned by the waiting heap (its promise +1). A finite timeout arms an internal timer
//     (`justTimerInitInternal`, handler = a native bound to the promise); a notify (any thread) removes the waiter and
//     posts a host task (kind `justAtomicsTaskKind`) to the waiter's heap, which cancels the timer and resolves "ok";
//     the timer firing first removes the waiter and resolves "timed-out". Posting happens under the list lock, and
//     a heap's teardown (`justAtomicsTeardown`, first in JustRuntime.teardown / justHeapDestroy) drops its waiters
//     under the same lock, so no post reaches a dead heap. The loop does not stay alive for a waiter without a
//     timeout (runLoop(.idle) returns; a later notify still posts the task).
//   * notify: up to count waiters at the address, FIFO across sync and async; 0 for a non-shared buffer.
// Known gap: a growable SharedArrayBuffer is grown with realloc (BLT-12), so its address can move; waiters keyed by
// the old address are not found by a notify after a grow that moved it.

import Foundation

/// One waiter. Sync waiters live on the waiting thread's stack frame (cond allocated per wait); async ones carry
/// the heap and the promise. Every field except `notified` and list membership is touched only by the waiting heap's
/// thread.
nonisolated final class JustAtomicsWaiter {
    let address: UInt
    let heap: JustHeapPtr?                         // async: the waiting agent
    var promise: JustValue = .undefined            // async: owned; freed (and reset) on the heap's thread only
    var buffer: JustValue = .undefined             // async: the SharedArrayBuffer, owned while waiting: its block (and
                                                   // so the address key) cannot be freed and reused under the waiter
    var notified = false                           // under the lock
    var cond: UnsafeMutablePointer<pthread_cond_t>? = nil   // sync
    var timerSlot: Int32 = -1                      // async: the pending timeout timer, -1 = none / fired
    var timerHandler: UInt64 = 0
    init(address: UInt, heap: JustHeapPtr?) { self.address = address; self.heap = heap }
}

/// The process-wide WaiterList table.
nonisolated final class JustAtomicsWaiterTable: @unchecked Sendable {
    let lock: UnsafeMutablePointer<pthread_mutex_t>
    var byAddress: [UInt: [JustAtomicsWaiter]] = [:]
    /// Async waiters by promise address until their heap resolves or drops them (the timer finds its waiter here).
    var async: [UInt: JustAtomicsWaiter] = [:]
    init() {
        lock = .allocate(capacity: 1)
        pthread_mutex_init(lock, nil)
    }
    @inline(__always) func remove(_ w: JustAtomicsWaiter) {
        guard var l = byAddress[w.address], let i = l.firstIndex(where: { $0 === w }) else { return }
        l.remove(at: i)
        byAddress[w.address] = l.isEmpty ? nil : l
    }
    /// Waiters at `address` (all of them for testing).
    func count(_ address: UInt? = nil) -> Int {
        pthread_mutex_lock(lock); defer { pthread_mutex_unlock(lock) }
        if let a = address { return byAddress[a]?.count ?? 0 }
        return byAddress.values.reduce(0) { $0 + $1.count }
    }
}
nonisolated let justAtomicsWaiters = JustAtomicsWaiterTable()

/// Host task kind resolving a notified async waiter (payload = the waiter, retained).
nonisolated let justAtomicsTaskKind: UInt16 = 0x150

// MARK: - [[CanBlock]]

nonisolated func justAtomicsSetCanBlock(_ h: JustHeapPtr, _ canBlock: Bool) {
    justLoopState(h).pointee.atomicsCannotBlock = !canBlock
}
nonisolated func justAtomicsCanBlock(_ h: JustHeapPtr) -> Bool {
    !(justLoopStateIfAny(h)?.pointee.atomicsCannotBlock ?? false)
}

nonisolated extension JustRuntime {
    /// The agent's [[CanBlock]]: whether `Atomics.wait` may suspend this runtime's thread. Default true (jsc's shell
    /// and worker agents); a runtime whose realms are windows (`JustOptions.globalScope == .window`) gets false.
    /// Runtime thread only.
    public var agentCanBlock: Bool {
        get { justAtomicsCanBlock(heap) }
        set { justAtomicsSetCanBlock(heap, newValue) }
    }
}

// MARK: - Results

@inline(__always) nonisolated func justAtomicsResultString(_ h: JustHeapPtr, _ s: StaticString) -> JustValue {
    justNewStringASCII(h, s)
}

/// { async, value } (ordinary object, CreateDataProperty order). `value` consumed.
nonisolated func justAtomicsWaitAsyncResult(_ h: JustHeapPtr, async: Bool, _ value: JustValue) -> JustValue {
    let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    _ = justDefineValue(h, o, justAtom(h, "async"), .bool(async), flags: 7)
    _ = justDefineValue(h, o, JA.value, value, flags: 7)
    return .obj(o)
}

@inline(__always) nonisolated func justAtomicsReleaseBuffer(_ h: JustHeapPtr, _ w: JustAtomicsWaiter) {
    let b = w.buffer
    w.buffer = .undefined
    justFree(h, b)
}

/// Resolves an async waiter's promise with `text` in the promise's realm and releases it. Heap thread.
nonisolated func justAtomicsSettle(_ h: JustHeapPtr, _ w: JustAtomicsWaiter, _ text: StaticString) {
    let p = w.promise
    w.promise = .undefined
    justAtomicsReleaseBuffer(h, w)
    guard p.isObj else { return }
    defer { justFree(h, p) }
    guard let r = h.pointee.realms[Int(p.objPtr.pointee.realm)] else { return }
    let saved = h.pointee.realm
    if r != saved { justEnterRealm(h, r) }
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: justAtomicsResultString(h, text))
    if h.pointee.realm != saved, h.pointee.realms[Int(saved.pointee.index)] == saved { justEnterRealm(h, saved) }
}

// MARK: - wait (magic 0) / waitAsync (magic 1)

nonisolated let justAtomicsWait: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let isAsync = justMagic(callee) == 1
    guard let o = justAtomicsValidate(h, justArg(argv, argc, 0), waitable: true) else { return JustValue.exception.bits }
    if !justBufferIsShared(justTABuffer(o)) { return justTAThrow(h, .typeError, JustAtomicsText.notShared) }
    guard let i = justAtomicsIndex(h, o, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    let k = justTAKind(o)
    guard let v = justTAToRaw(h, k, justArg(argv, argc, 2)) else { return JustValue.exception.bits }
    let tv = justArg(argv, argc, 3)
    var t = Double.infinity
    if !tv.isUndefined {
        guard let q = justToNumber(h, tv) else { return JustValue.exception.bits }
        t = q.isNaN ? .infinity : max(q, 0)
    }
    if !isAsync && !justAtomicsCanBlock(h) { return justTAThrow(h, .typeError, JustAtomicsText.cannotWait) }
    // A SharedArrayBuffer never detaches or shrinks: the index is still valid. Read the address after the
    // conversions (a growable buffer may have been reallocated by them).
    let p = justTAData(o) + (i << JustTAKind.shift(k))
    let address = UInt(bitPattern: p)
    let width: UInt64 = k == JustTAKind.int32 ? 0xFFFF_FFFF : ~0
    let L = justAtomicsWaiters
    pthread_mutex_lock(L.lock)
    if justAtomicRMW(k, p, JustAtomicsOp.load, 0, 0) & width != v & width {
        pthread_mutex_unlock(L.lock)
        let s = justAtomicsResultString(h, "not-equal")
        return isAsync ? justAtomicsWaitAsyncResult(h, async: false, s).bits : s.bits
    }
    if t == 0 {
        pthread_mutex_unlock(L.lock)
        let s = justAtomicsResultString(h, "timed-out")
        return isAsync ? justAtomicsWaitAsyncResult(h, async: false, s).bits : s.bits
    }
    if isAsync {
        let w = JustAtomicsWaiter(address: address, heap: h)
        let promise = justNewPromiseValue(h)
        w.promise = justDupped(promise)
        w.buffer = justDupped(.obj(justTABuffer(o)))
        L.byAddress[address, default: []].append(w)
        L.async[UInt(bitPattern: promise.objPtr)] = w
        pthread_mutex_unlock(L.lock)
        justSetTaskHandler(h, kind: justAtomicsTaskKind, justAtomicsTask)
        if t.isFinite {
            let fn = justNewBuiltinFunction(h, justAtomicsTimeoutFire, name: justStaticAtom(h, ""), length: 0)
            let bound = justNewBoundFunction(h, target: fn, boundThis: justDupped(promise), boundArgs: nil, 0)
            w.timerHandler = bound.bits
            w.timerSlot = justTimerInitInternal(h, realm: h.pointee.realm.pointee.index, handler: bound, timeout: t)
        }
        return justAtomicsWaitAsyncResult(h, async: true, promise).bits
    }
    // Sync: sleep on our own condition variable inside the critical section.
    let w = JustAtomicsWaiter(address: address, heap: nil)
    let cond = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
    pthread_cond_init(cond, nil)
    w.cond = cond
    L.byAddress[address, default: []].append(w)
    let deadline = justMonotonicMs() + t
    while !w.notified {
        if t.isInfinite {
            pthread_cond_wait(cond, L.lock)
        } else {
            let left = deadline - justMonotonicMs()
            if left <= 0 { break }
            var ts = timespec(tv_sec: Int(left / 1000), tv_nsec: Int((left.truncatingRemainder(dividingBy: 1000)) * 1_000_000))
            _ = pthread_cond_timedwait_relative_np(cond, L.lock, &ts)
        }
    }
    let ok = w.notified
    if !ok { L.remove(w) }
    pthread_mutex_unlock(L.lock)
    pthread_cond_destroy(cond)
    cond.deallocate()
    return justAtomicsResultString(h, ok ? "ok" : "timed-out").bits
}

/// The timeout timer of an async waiter (`this` = its promise). Heap thread.
nonisolated let justAtomicsTimeoutFire: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let pv = JustValue(bits: this)
    guard pv.isObj else { return JustValue.undefined.bits }
    let L = justAtomicsWaiters
    pthread_mutex_lock(L.lock)
    guard let w = L.async[UInt(bitPattern: pv.objPtr)], w.heap == h else {
        pthread_mutex_unlock(L.lock); return JustValue.undefined.bits
    }
    w.timerSlot = -1                               // fired: nothing to cancel
    let timedOut = !w.notified
    if timedOut {
        L.remove(w)
        L.async[UInt(bitPattern: pv.objPtr)] = nil
    }
    pthread_mutex_unlock(L.lock)
    if timedOut { justAtomicsSettle(h, w, "timed-out") }   // else the notify's task resolves "ok"
    return JustValue.undefined.bits
}

/// A notified async waiter, on its heap's thread (or dropped at teardown: run == false).
nonisolated let justAtomicsTask: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let h = justHeap(hp)
    let w = Unmanaged<JustAtomicsWaiter>.fromOpaque(payload).takeRetainedValue()
    let L = justAtomicsWaiters
    pthread_mutex_lock(L.lock)
    if w.promise.isObj, L.async[UInt(bitPattern: w.promise.objPtr)] === w { L.async[UInt(bitPattern: w.promise.objPtr)] = nil }
    pthread_mutex_unlock(L.lock)
    if !run { if w.promise.isObj { justFree(h, w.promise); w.promise = .undefined }; justAtomicsReleaseBuffer(h, w); return }
    if w.timerSlot >= 0 { justTimerCancelInternal(h, slot: w.timerSlot, handler: w.timerHandler); w.timerSlot = -1 }
    justAtomicsSettle(h, w, "ok")
}

// MARK: - notify

nonisolated let justAtomicsNotify: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justAtomicsValidate(h, justArg(argv, argc, 0), waitable: true),
          let i = justAtomicsIndex(h, o, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    let cv = justArg(argv, argc, 2)
    var c = Double.infinity
    if !cv.isUndefined {
        guard let d = justToIntegerOrInfinity(h, cv) else { return JustValue.exception.bits }
        c = max(d, 0)
    }
    let b = justTABuffer(o)
    if !justBufferIsShared(b) { return JustValue.int(0).bits }
    let address = UInt(bitPattern: justTAData(o) + (i << JustTAKind.shift(justTAKind(o))))
    return JustValue.int(Int32(clamping: justAtomicsNotifyAddress(address, count: c))).bits
}

/// Wakes up to `count` waiters at `address` (FIFO); returns how many. Any thread.
nonisolated func justAtomicsNotifyAddress(_ address: UInt, count: Double) -> Int {
    let L = justAtomicsWaiters
    pthread_mutex_lock(L.lock)
    defer { pthread_mutex_unlock(L.lock) }
    guard var list = L.byAddress[address] else { return 0 }
    var n = 0
    while Double(n) < count, !list.isEmpty {
        let w = list.removeFirst()
        w.notified = true
        n += 1
        if let cond = w.cond {
            pthread_cond_signal(cond)
        } else if let wh = w.heap {
            // Under the lock: the waiter's heap cannot finish its teardown before the post lands.
            justPostTask(wh, kind: justAtomicsTaskKind, payload: Unmanaged.passRetained(w).toOpaque())
        }
    }
    L.byAddress[address] = list.isEmpty ? nil : list
    return n
}

// MARK: - Teardown

/// The heap is going away (its thread, before the task queue and timers): its async waiters leave the list and
/// release their promises. Tasks already posted for notified waiters are dropped by the queue (run == false).
nonisolated func justAtomicsTeardown(_ h: JustHeapPtr) {
    let L = justAtomicsWaiters
    var mine: [JustAtomicsWaiter] = []
    pthread_mutex_lock(L.lock)
    if !L.async.isEmpty {
        for (key, w) in L.async where w.heap == h {
            mine.append(w)
            L.async[key] = nil
            if !w.notified { L.remove(w) }
        }
    }
    pthread_mutex_unlock(L.lock)
    for w in mine {
        if w.promise.isObj { justFree(h, w.promise); w.promise = .undefined }
        justAtomicsReleaseBuffer(h, w)
        w.timerSlot = -1                           // the timer store releases its own handler
    }
}
