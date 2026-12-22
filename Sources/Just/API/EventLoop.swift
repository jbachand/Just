// EventLoop.swift — BRG-02: the embedder's event-loop driver (HTML 8.1.7.3 processing model) over Host/TaskRunner.swift
// and Host/Timers.swift: clocks, `tick` / `runLoop` / `nextTimerDeadline`, the error hook ("report an exception"),
// the cross-thread task port, and `JustContext.installTimers` (WindowOrWorkerGlobalScope's timer members +
// queueMicrotask on a global).

import Foundation

/// The loop's monotonic clock, in milliseconds from any origin. `JustSystemClock` (mach_continuous_time) is the
/// default; tests install a `JustManualClock`.
nonisolated public protocol JustClock: AnyObject {
    /// Monotonic milliseconds.
    var now: Double { get }
    /// The loop has nothing runnable before `deadline` (nil: no timer pending, only a host post can make work). Let
    /// time pass: a real clock calls `wait(seconds)` (blocks until a host task is posted or the time is up; nil = no
    /// limit); a fake clock may jump to `deadline` instead.
    func idle(until deadline: Double?, wait: (_ seconds: Double?) -> Void)
}

/// mach_continuous_time in milliseconds (keeps counting while the machine sleeps).
nonisolated public final class JustSystemClock: JustClock, @unchecked Sendable {
    public static let shared = JustSystemClock()
    public init() {}
    public var now: Double { justMonotonicMs() }
    public func idle(until deadline: Double?, wait: (Double?) -> Void) {
        guard let d = deadline else { wait(nil); return }
        let ms = d - now
        if ms > 0 { wait(ms / 1000) }
    }
}

/// A clock that moves only when told to (`advance`) or when the loop idles toward a timer deadline.
nonisolated public final class JustManualClock: JustClock {
    public var now: Double
    public init(now: Double = 0) { self.now = now }
    public func advance(by ms: Double) { now += ms }
    public func idle(until deadline: Double?, wait: (Double?) -> Void) {
        if let d = deadline { if d > now { now = d } } else { wait(nil) }
    }
}

/// When `JustRuntime.runLoop` returns.
nonisolated public enum JustLoopStop {
    /// No host task queued and no timer pending (timers still pending are waited for).
    case idle
    /// The clock reached this time (milliseconds, the clock's own scale).
    case deadline(Double)
    /// The condition holds (checked before every turn; with nothing to run the loop waits for a host post).
    case condition(() -> Bool)
}

/// Posts work to a runtime's thread from any thread. Posting after the runtime's teardown is refused (`false`).
nonisolated public final class JustTaskPort: @unchecked Sendable {
    private let lock = NSLock()
    private var heap: JustHeapPtr?
    init(heap: JustHeapPtr) { self.heap = heap }
    /// Queues `body` as a host task; it runs on the runtime thread in a later `tick` / `runLoop` (FIFO per thread).
    @discardableResult
    public func post(_ body: @escaping (JustRuntime) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let h = heap else { return false }
        justPostTask(h, kind: justClosureTaskKind, payload: Unmanaged.passRetained(JustTaskBox(body)).toOpaque())
        return true
    }
    func close() { lock.lock(); heap = nil; lock.unlock() }
}
nonisolated final class JustTaskBox { let body: (JustRuntime) -> Void; init(_ b: @escaping (JustRuntime) -> Void) { body = b } }
/// The host task kind `JustTaskPort` posts (kind 0 is reserved for it).
nonisolated let justClosureTaskKind: UInt16 = 0

nonisolated private func justLoopOwner(_ hp: UnsafeMutableRawPointer) -> JustRuntime? {
    let h = hp.assumingMemoryBound(to: JustHeap.self)
    guard let o = justLoopStateIfAny(h)?.pointee.owner else { return nil }
    return Unmanaged<JustRuntime>.fromOpaque(o).takeUnretainedValue()
}

nonisolated extension JustRuntime {
    /// Binds the loop state to this runtime (owner pointer for the C hooks).
    func attachLoop() { justLoopState(heap).pointee.owner = Unmanaged.passUnretained(self).toOpaque() }

    /// The loop's clock (default `JustSystemClock.shared`). Set it before scheduling timers: deadlines already
    /// computed keep the old clock's scale.
    public var clock: JustClock {
        get { clockStorage }
        set {
            precondition(!isTornDown, "JustRuntime.clock after teardown")
            clockStorage = newValue
            attachLoop()
            let s = justLoopState(heap)
            if newValue === JustSystemClock.shared {
                s.pointee.clockNow = nil; s.pointee.clockOpaque = nil
            } else {
                s.pointee.clockOpaque = Unmanaged.passUnretained(self).toOpaque()
                s.pointee.clockNow = { op in Unmanaged<JustRuntime>.fromOpaque(op!).takeUnretainedValue().clockStorage.now }
            }
        }
    }

    /// HTML "report an exception": an exception a timer callback, host task or microtask did not catch (the loop
    /// goes on). The value is borrowed for the call.
    public var onError: ((JustValue) -> Void)? {
        get { errorHookStorage }
        set {
            precondition(!isTornDown, "JustRuntime.onError after teardown")
            errorHookStorage = newValue
            refreshErrorHook()
        }
    }

    /// Installs the heap's error hook while `onError` or `onUncaughtError` (API/Embedding.swift) is set.
    func refreshErrorHook() {
        attachLoop()
        guard errorHookStorage != nil || errorContextHookStorage != nil else { heap.pointee.errorHook = nil; return }
        heap.pointee.errorHook = { hp, e, _ in
            guard let rt = justLoopOwner(hp) else { return }
            let value = JustValue(bits: e)
            rt.errorHookStorage?(value)
            if let hook = rt.errorContextHookStorage {
                let realm = value.isObj ? justRealmOfObject(rt.heap, value.objPtr) : rt.heap.pointee.realm
                hook(rt.context(forRealm: realm), value)
            }
        }
    }

    /// A handle other threads use to post work to this runtime (made on first use).
    public var taskPort: JustTaskPort {
        if let p = taskPortStorage { return p }
        precondition(!isTornDown, "JustRuntime.taskPort after teardown")
        attachLoop()
        let p = JustTaskPort(heap: heap)
        taskPortStorage = p
        justSetTaskHandler(heap, kind: justClosureTaskKind, { hp, _, payload, run in
            guard let payload else { return }
            let box = Unmanaged<JustTaskBox>.fromOpaque(payload).takeRetainedValue()
            if run, let rt = justLoopOwner(hp) { box.body(rt) }
        })
        return p
    }
    func taskPortClose() { taskPortStorage?.close() }

    /// The earliest pending timer's deadline on `clock`'s scale; nil when no timer is pending.
    public var nextTimerDeadline: Double? { isTornDown ? nil : justTimersNextDeadline(heap) }
    /// Timers pending on every global of this runtime.
    public var pendingTimerCount: Int { isTornDown ? 0 : justTimersPending(heap) }
    /// Host tasks queued (posted and not yet run).
    public var pendingTaskCount: Int { isTornDown ? 0 : justPendingTaskCount(heap) }

    /// One event-loop turn: runs ONE runnable task (a posted host task or a due timer; when both are ready they
    /// alternate), then a microtask checkpoint (FinalizationRegistry cleanup included). Never waits. Returns true
    /// when anything ran. Call with no script running.
    @discardableResult
    public func tick() -> Bool {
        guard !isTornDown else { return false }
        precondition(depth == 0, "JustRuntime.tick while a script is running")
        attachLoop()
        depth += 1; defer { depth -= 1 }
        return justLoopTick(heap)
    }

    /// Runs turns until `stop`, waiting on the clock for the next timer or a host post when nothing is runnable.
    /// Returns early (with the exception pending) when a termination (interrupt / memory limit) stops a task.
    /// Returns the number of turns that ran something.
    @discardableResult
    public func runLoop(until stop: JustLoopStop = .idle) -> Int {
        guard !isTornDown else { return 0 }
        precondition(depth == 0, "JustRuntime.runLoop while a script is running")
        attachLoop()
        var n = 0
        let h = heap
        while !isTornDown && !justLoopTerminated(h) {
            switch stop {
            case .deadline(let d) where clockStorage.now >= d: return n
            case .condition(let c) where c(): return n
            default: break
            }
            if tick() { n += 1; continue }
            if justPendingTaskCount(h) > 0 { continue }
            let next = justTimersNextDeadline(h)
            var target: Double?
            switch stop {
            case .idle:
                if next == nil && justLoopState(h).pointee.external == 0 { return n }   // BRG-10b: wait for fetch answers
                target = next
            case .deadline(let d): target = min(next ?? d, d)
            case .condition: target = next
            }
            clockStorage.idle(until: target) { secs in justLoopWait(h, secs) }
        }
        return n
    }
}

nonisolated extension JustContext {
    /// Puts the WindowOrWorkerGlobalScope event-loop members on this context's global, in WebKit's window order:
    /// setTimeout, clearTimeout, setInterval, clearInterval, queueMicrotask ({W, E, C}). `lazy` (default): DOM-15
    /// kind-lazy entries, nothing made until touched. A realm's global has none of them by default (jsc's has none).
    public func installTimers(lazy: Bool = true) {
        live()
        let saved = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, saved) }
        justTimersInstall(h, realm.pointee.global, lazy: lazy)
    }
}
