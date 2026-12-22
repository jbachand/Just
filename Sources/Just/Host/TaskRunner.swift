// TaskRunner.swift — BRG-02 (WD-06): the host task runner and the event-loop driver (HTML 8.1.7.3 processing model).
//
// One event loop per heap (= per JS thread). Its task sources are
//   * host tasks: CORE-24's MPSC queue (`justPostTask` from any thread, Runtime/Host.swift), run one at a time;
//   * timers: Host/Timers.swift (setTimeout / setInterval, one store for every realm of the heap).
// `justLoopTick` = one turn: pick ONE runnable task (when both sources have one they alternate, so neither starves the
// other), run it, then perform a microtask checkpoint (`justRunJobs`: BLT-28's ring, then BLT-09's checkpoint end =
// ClearKeptObjects + FinalizationRegistry cleanup jobs). A timer task performs the checkpoint itself right after its
// callback (HTML "clean up after running script", still inside the task, so a microtask that clears an interval
// prevents its re-arm and a timer set from a microtask inherits the task's nesting level); the loop's own checkpoint
// after the task is then empty.
//
// Time: `JustLoopState.now` (milliseconds, monotonic). Default = mach_continuous_time (keeps counting while the
// machine sleeps, as HTML's monotonic clock should); an embedder may install another clock (JustRuntime.clock: a fake
// clock for tests). Waiting for the next deadline or a post: `justLoopWait` (the task queue's condition variable,
// signalled by `justPostTask`).
//
// Errors: an exception a task leaves goes to `h.errorHook` (HTML "report an exception") and the loop goes on; an
// uncatchable termination (CORE-11 interrupt, OOM) stays pending and stops the loop.

import Foundation

/// Per-heap loop state, hung off the task queue (`JustTaskQueue.loop`), made on first use: a heap that never uses
/// timers or the loop pays nothing (no field on JustHeap, nothing at realm creation).
nonisolated struct JustLoopState {
    // ---- timers (Host/Timers.swift) ----
    var timers: [JustTimer] = []                   // slots; a free slot has flags == 0
    var freeSlots: [Int32] = []
    var queue: [Int32] = []                        // binary min-heap of slot indices by (deadline, seq)
    var active: [UInt64: Int32] = [:]              // the map of active timers of every global: realm << 32 | id -> slot
    var nextID = [Int32](repeating: 1, count: 256) // per global (realm index)
    var seq: UInt64 = 0
    /// The running timer task's nesting level (HTML "timer nesting level"); -1 when no timer task is running.
    var runningNesting: Int32 = -1
    // ---- loop ----
    var clockNow: (@convention(c) (UnsafeMutableRawPointer?) -> Double)? = nil   // nil: mach_continuous_time
    var clockOpaque: UnsafeMutableRawPointer? = nil
    var preferHost = false                         // alternation when a host task and a timer are both runnable
    var owner: UnsafeMutableRawPointer? = nil      // JustRuntime (unretained), for the facade's error hook
    // ---- BRG-07 ----
    var broadcast: AnyObject? = nil                // BroadcastChannel registry (DOM/Messaging.swift), made on first use
    var idb: JustIDBHeapState? = nil
    // ---- BRG-14 ----
    var sockets: AnyObject? = nil                  // WebSocket / EventSource links + activity (Net/SocketHosts.swift)
    // ---- BLT-15 ----
    var atomicsCannotBlock = false                 // the agent's [[CanBlock]] is false (a window): Atomics.wait throws
    // ---- BRG-10b ----
    var external = 0                               // in-flight fetches that will post an answer: idle loops wait for them
}

nonisolated func justLoopState(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustLoopState> {
    let q = justTaskQ(h)
    if let s = q.pointee.loop { return s }
    let s = UnsafeMutablePointer<JustLoopState>.allocate(capacity: 1)
    s.initialize(to: JustLoopState())
    q.pointee.loop = s
    return s
}
/// The loop state when one was made (nil: no timer was ever set).
@inline(__always) nonisolated func justLoopStateIfAny(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustLoopState>? {
    guard h.pointee.tasks != nil else { return nil }
    return justTaskQ(h).pointee.loop
}
/// Heap destroy (from justTaskQueueDestroy): the tables only; JS values were released by `justTimersTeardown`.
nonisolated func justLoopStateDestroy(_ h: JustHeapPtr) {
    let q = justTaskQ(h)
    guard let s = q.pointee.loop else { return }
    if let idb = s.pointee.idb { justIDBDestroy(h, idb) }
    justSocketsTeardown(s)      // BRG-14: no host connection posts to this heap any more
    q.pointee.loop = nil
    for t in s.pointee.timers where t.flags != 0 { t.args?.deallocate() }   // values already gone with the heap
    s.deinitialize(count: 1)
    s.deallocate()
}

// MARK: - Clock

nonisolated(unsafe) private var justTimebase: mach_timebase_info_data_t = {
    var t = mach_timebase_info_data_t()
    mach_timebase_info(&t)
    return t
}()
/// Milliseconds of mach_continuous_time (monotonic, counts during sleep).
nonisolated func justMonotonicMs() -> Double {
    let t = mach_continuous_time()
    return Double(t) * Double(justTimebase.numer) / Double(justTimebase.denom) / 1_000_000
}
/// The loop's current time in milliseconds.
nonisolated func justLoopNow(_ h: JustHeapPtr) -> Double {
    let s = justLoopState(h)
    if let f = s.pointee.clockNow { return f(s.pointee.clockOpaque) }
    return justMonotonicMs()
}

// MARK: - Host tasks, one at a time

/// Runs the oldest posted host task (FIFO). False when none is queued. An exception the handler leaves is reported.
nonisolated func justRunOneHostTask(_ h: JustHeapPtr) -> Bool {
    let q = justTaskQ(h)
    pthread_mutex_lock(&q.pointee.lock)
    guard let node = q.pointee.head else { pthread_mutex_unlock(&q.pointee.lock); return false }
    q.pointee.head = node.pointee.next
    if q.pointee.head == nil { q.pointee.tail = nil }
    q.pointee.pending -= 1
    pthread_mutex_unlock(&q.pointee.lock)
    let kind = node.pointee.kind, payload = node.pointee.payload
    node.deallocate()
    if Int(kind) < q.pointee.handlerCap, let fn = q.pointee.handlers.unsafelyUnwrapped[Int(kind)] {
        let saved = justLoopState(h).pointee.runningNesting
        justLoopState(h).pointee.runningNesting = -1          // not a timer task: nesting level 0 for timers it sets
        fn(UnsafeMutableRawPointer(h), kind, payload, true)
        justLoopState(h).pointee.runningNesting = saved
        justLoopReport(h)
    }
    return true
}

/// The pending exception, if catchable, goes to the error hook (HTML "report an exception"); a termination stays.
nonisolated func justLoopReport(_ h: JustHeapPtr) {
    guard justHasException(h), let e = justTakeCatchableException(h) else { return }
    if let hook = h.pointee.errorHook { hook(UnsafeMutableRawPointer(h), e.bits, nil) }
    justFree(h, e)
}

/// A termination (interrupt / OOM / engine abort) is pending: the loop must stop.
@inline(__always) nonisolated func justLoopTerminated(_ h: JustHeapPtr) -> Bool {
    h.pointee.exceptionUncatchable
}

// MARK: - One turn

/// HTML event loop, one iteration: run one runnable task (host task or due timer), then a microtask checkpoint.
/// Returns true when a task or a microtask ran. Never waits. Call with no script running.
@discardableResult
nonisolated func justLoopTick(_ h: JustHeapPtr) -> Bool {
    if justLoopTerminated(h) { return false }
    let s = justLoopState(h)
    let hostReady = justPendingTaskCount(h) > 0
    let timerReady = justTimerDue(h)
    var ran = false
    if hostReady && (!timerReady || s.pointee.preferHost) {
        ran = justRunOneHostTask(h)
        s.pointee.preferHost = false
    } else if timerReady {
        ran = justTimerRunNext(h)
        s.pointee.preferHost = true
    }
    if justLoopTerminated(h) { return ran }
    if justRunJobs(h) > 0 { ran = true }
    return ran
}

/// Blocks the runtime thread until a host task is posted or `seconds` pass (nil: no limit). Returns at once when a
/// task is already queued.
nonisolated func justLoopWait(_ h: JustHeapPtr, _ seconds: Double?) {
    let q = justTaskQ(h)
    pthread_mutex_lock(&q.pointee.lock)
    if q.pointee.pending == 0 {
        if let sec = seconds {
            if sec > 0 {
                let whole = min(sec.rounded(.down), Double(Int32.max))
                var ts = timespec(tv_sec: Int(whole), tv_nsec: Int((sec - whole) * 1_000_000_000))
                _ = pthread_cond_timedwait_relative_np(&q.pointee.cond, &q.pointee.lock, &ts)
            }
        } else {
            _ = pthread_cond_wait(&q.pointee.cond, &q.pointee.lock)
        }
    }
    pthread_mutex_unlock(&q.pointee.lock)
}

/// just-cli's loop: turns until nothing is queued and no timer is pending (the system clock; waits sleep).
/// Stops early on a termination. Returns the number of turns that ran something.
@discardableResult
nonisolated func justLoopRunUntilIdle(_ h: JustHeapPtr) -> Int {
    var n = 0
    while !justLoopTerminated(h) {
        if justLoopTick(h) { n += 1; continue }
        if justPendingTaskCount(h) > 0 { continue }
        guard let next = justTimersNextDeadline(h) else {
            // BRG-14: a live WebSocket / EventSource, or BRG-10b: a fetch answer that is due, keeps the shell waiting for its host.
            if justSocketActivity(h) > 0 || justLoopState(h).pointee.external > 0 { justLoopWait(h, nil); continue }
            break
        }
        let wait = next - justLoopNow(h)
        if wait > 0 { justLoopWait(h, wait / 1000) }
    }
    return n
}
