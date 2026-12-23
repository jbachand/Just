// JustRuntime.swift — JUST_PORT.md §2.15 (Core v2 contract; owner after CORE-00: HOST-01).
// The embedding facade: host-side handles (Swift classes are allowed here, §14). One runtime per
// thread; call only on that thread (the one that created it).

import Foundation

/// Heap counters for diagnostics and idle-time collection (G6).
nonisolated public struct JustRuntimeStats: Sendable, Equatable {
    /// Live JS objects on the heap.
    public var liveObjects: Int
    /// Bytes allocated for JS cells (the figure `memoryLimit` is checked against).
    public var bytes: Int
    /// Bytes allocated since the last cycle-collector run.
    public var bytesSinceCollection: Int
    /// Cycle-collector runs requested through this facade.
    public var collections: Int
}

nonisolated public final class JustRuntime {
    let heap: JustHeapPtr
    public private(set) var options: JustOptions
    private var contextCount: UInt32 = 0
    private var tornDown = false
    private var collections = 0
    private var contexts: [UInt32: Unmanaged<JustContext>] = [:]    // unretained; JustContext.deinit removes itself
    private var entered: [JustRuntime?] = []
    /// JS entries on this runtime's thread (eval, call, construct, drain): 0 = no script on the stack.
    var depth = 0

    public init(options: JustOptions = .init()) {
        self.options = options
        var o = options
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
        justInstallMath(heap)            // BLT-00: justRealmInit installs every family instead
        justInstallWebSurface(heap, scope: options.globalScope, sink: nil, features: options.effectiveWebFeatures)   // BRG-01/03 (lazy; nothing for .none)
        justPrewarm(heap, options.prewarm)                                   // DOM-16 (empty list: nothing)
        justCycleMarkBoot(heap)          // FIX-COLLECTORTRIG: the installs above are boot, not growth (Cycles.swift)
    }

    /// DOM-16 (Runtime/Snapshot+IDL.swift): pre-warmed realms and user-global baselines.
    let startup = JustStartupState()

    /// BRG-03: where console messages of every realm go (each realm's `JustContext.consoleSink` overrides it; nil =
    /// dropped). Setting it updates every live realm and the realms made later. Runtime thread only.
    public var consoleSink: JustConsoleSink? {
        didSet {
            for i in 0..<256 { if let r = heap.pointee.realms[i] { justSetConsoleSink(r, consoleSink) } }
        }
    }

    /// Classic `<script>` elements and ES modules ask it for a bytecode file before compiling (API/ScriptCodeCache.swift).
    /// nil (default): everything compiles from source. Runtime thread only.
    public var scriptCodeCache: JustScriptCodeCache?

    /// How many `eval(bytecode:)` calls ran the source stored in the file because this build could not run the file
    /// itself (another instruction set, a recalled compiler), and why the last one could not. A host that sees these
    /// should recompile its files with this build.
    public internal(set) var bytecodeSourceFallbacks = 0
    public internal(set) var lastBytecodeFallback: JustBytecodeError? = nil

    // BRG-02 (API/EventLoop.swift): the loop's clock, error hook and cross-thread task port.
    var clockStorage: JustClock = JustSystemClock.shared
    var errorHookStorage: ((JustValue) -> Void)? = nil
    // API/Embedding.swift: the hooks that also receive a context (`onUncaughtError`, `onUnhandledRejection`).
    var errorContextHookStorage: ((JustContext, JustValue) -> Void)? = nil
    var rejectionContextHookStorage: ((JustContext, JustValue, JustValue, Bool) -> Void)? = nil
    var taskPortStorage: JustTaskPort? = nil

    deinit { teardown() }

    // MARK: Contexts

    /// A new context on the runtime's primary realm. Use `JustContext.newRealm()` for a fresh global.
    public func newContext() -> JustContext {
        makeContext(realm: heap.pointee.realm)
    }

    func makeContext(realm: JustRealmPtr) -> JustContext {
        precondition(!tornDown, "JustRuntime: newContext after teardown")
        contextCount += 1
        let c = JustContext(runtime: self, id: contextCount, realm: realm)
        contexts[c.id] = Unmanaged.passUnretained(c)
        return c
    }

    /// The live context with `id`, or nil once it is gone. This is how host code that must not retain a
    /// context (callbacks captured by the page) finds it again: never keep a Swift `weak` to one (D108).
    public func context(for id: UInt32) -> JustContext? {
        contexts[id]?.takeUnretainedValue()
    }

    func forget(_ id: UInt32) { contexts[id] = nil }

    /// A context for `realm`: a live one when the host still holds one (lowest id), else a fresh handle.
    /// For the hooks that hand a context to the host (API/Embedding.swift).
    func context(forRealm realm: JustRealmPtr) -> JustContext {
        var best: JustContext?
        for (_, u) in contexts {
            let c = u.takeUnretainedValue()
            if c.realm == realm, best == nil || c.id < best!.id { best = c }
        }
        return best ?? makeContext(realm: realm)
    }

    // MARK: Current runtime (G6: the thread-local "current runtime" for host callbacks)

    private static let threadKey = "JustRuntime.current"
    /// The runtime this thread has `enter()`ed, if any.
    public static var current: JustRuntime? {
        (Thread.current.threadDictionary[threadKey] as? Unowned)?.runtime
    }
    private final class Unowned { unowned(unsafe) let runtime: JustRuntime; init(_ r: JustRuntime) { runtime = r } }
    /// Make this the thread's current runtime. Nests; pair with `leave()`.
    public func enter() {
        entered.append(JustRuntime.current)
        Thread.current.threadDictionary[JustRuntime.threadKey] = Unowned(self)
    }
    public func leave() {
        precondition(!entered.isEmpty, "JustRuntime.leave without enter")
        if let prev = entered.removeLast() {
            Thread.current.threadDictionary[JustRuntime.threadKey] = Unowned(prev)
        } else {
            Thread.current.threadDictionary.removeObject(forKey: JustRuntime.threadKey)
        }
    }
    public func withEntered<T>(_ body: () throws -> T) rethrows -> T {
        enter(); defer { leave() }
        return try body()
    }

    // MARK: Hooks

    /// Called on the runtime thread at interrupt checks; true terminates the running script
    /// ("JavaScript execution terminated.", uncatchable). Settable at any time, from the runtime thread.
    public var interruptHook: (() -> Bool)? {
        didSet {
            if interruptHook == nil {
                heap.pointee.interruptHook = nil; heap.pointee.interruptOpaque = nil
            } else {
                justInterruptWatchStart(heap)
                heap.pointee.interruptOpaque = Unmanaged.passUnretained(self).toOpaque()
                heap.pointee.interruptHook = { opaque in
                    guard let opaque else { return false }
                    return Unmanaged<JustRuntime>.fromOpaque(opaque).takeUnretainedValue().interruptHook?() ?? false
                }
            }
        }
    }

    /// Promise rejection tracking (D46): `handled == false` when a promise is rejected with no handler,
    /// `true` when a handler is attached later (the DOM turns these into `unhandledrejection` /
    /// `rejectionhandled`). Both values are borrowed for the duration of the call; retain to keep them.
    public var onPromiseRejection: ((_ promise: JustValue, _ reason: JustValue, _ handled: Bool) -> Void)? {
        didSet { refreshPromiseRejectionHook() }
    }

    var browserRejectionReport: ((String, JustPromiseRejectionDiagnostic) -> Void)?
    var browserRejectionRealmSerial: UInt32 = 0
    var browserRejections: [UInt32: [JustValue]] = [:]

    func refreshPromiseRejectionHook() {
        precondition(!tornDown, "JustRuntime.onPromiseRejection after teardown")
        guard onPromiseRejection != nil || browserRejectionReport != nil || rejectionContextHookStorage != nil else {
            heap.pointee.rejectionHook = nil
            heap.pointee.rejectionOpaque = nil
            return
        }
        heap.pointee.rejectionOpaque = Unmanaged.passUnretained(self).toOpaque()
        heap.pointee.rejectionHook = { _, promise, reason, handled, opaque in
            guard let opaque else { return }
            let rt = Unmanaged<JustRuntime>.fromOpaque(opaque).takeUnretainedValue()
            let value = JustValue(bits: promise)
            rt.trackBrowserPromiseRejection(value, handled: handled)
            rt.onPromiseRejection?(value, JustValue(bits: reason), handled)
            if let hook = rt.rejectionContextHookStorage, value.isObj {
                hook(rt.context(forRealm: justRealmOfObject(rt.heap, value.objPtr)), value, JustValue(bits: reason), handled)
            }
        }
    }

    // MARK: Collection and diagnostics

    /// Runs the cycle collector now; returns the number of objects it freed.
    @discardableResult
    public func collectGarbage() -> Int {
        guard !tornDown else { return 0 }
        collections += 1
        return justRunCycleCollector(heap)
    }
    public func runCycleCollector() { _ = collectGarbage() }

    /// For an idle moment (no script running): collects only when enough has been allocated since the
    /// last run to make it worth the pause (a quarter of the cycle threshold).
    @discardableResult
    public func idleTick() -> Bool {
        guard !tornDown, depth == 0, heap.pointee.bytesSinceCycle >= options.cycleThreshold / 4 else { return false }
        collectGarbage()
        return true
    }

    public var stats: JustRuntimeStats {
        JustRuntimeStats(liveObjects: heap.pointee.liveObjects, bytes: heap.pointee.bytes,
                         bytesSinceCollection: heap.pointee.bytesSinceCycle, collections: collections)
    }

    /// No script on this runtime's stack: the moment for host glue that must not re-enter JS.
    public var isIdle: Bool { depth == 0 }
    /// Current nesting of host -> JS entries (0 = idle).
    public var callDepth: Int { depth }
    /// Microtasks are queued.
    public var hasPendingJobs: Bool { justHasPendingJobs(heap) }

    /// Microtask checkpoint across every realm; returns the number of jobs run.
    @discardableResult
    public func drainMicrotasks() -> Int {
        guard !tornDown else { return 0 }
        depth += 1; defer { depth -= 1 }
        return justRunJobs(heap)
    }

    /// Runs the host tasks posted with justPostTask (BRG-02 owns the queue).
    public func drainTasks() {
        guard !tornDown else { return }
        depth += 1; defer { depth -= 1 }
        _ = justDrainTasks(heap, max: options.maxJobsPerDrain)
    }

    // MARK: Teardown

    public var isTornDown: Bool { tornDown }

    /// Frees the heap. Contexts become inert (their calls trap with a clear message instead of touching
    /// freed memory); host-function tables are dropped first so no Swift closure outlives the heap.
    /// Safe to call twice; call on the runtime thread with no script running.
    public func teardown() {
        guard !tornDown else { return }
        precondition(depth == 0, "JustRuntime.teardown while a script is running")
        tornDown = true
        startup.realmPool.removeAll()   // DOM-16: pooled realms are the heap's realms; freed with it below
        discardPromiseRejectionNotifications()
        taskPortClose()             // BRG-02: posts from other threads are refused from now on
        justAtomicsTeardown(heap)   // BLT-15: async waiters leave the process-wide list
        justTimersTeardown(heap)    // BRG-02: pending timers release what they hold (may free host wrappers)
        justWindowTeardown(heap)    // BRG-19: window callbacks / history states
        justFetchTeardown(heap)     // BRG-10b: in-flight fetches (promises dropped, posts refused)
        justWorkersTeardown(heap)   // DOM-23: terminate workers, drop the worker global's listeners
        justDOMPagesReleaseAll(heap) // DOM-19: node wrapper maps (before the IDL caches)
        justIDLDetachAll(heap)      // DOM-15: before host finalizers (the caches hold interface objects / prototypes)
        justHostTeardown(heap)      // CORE-24: host finalizers run before the realms' host tables go
        for i in 0..<256 { if let r = heap.pointee.realms[i] { justHostStateDestroy(r) } }
        for (_, c) in contexts { c.takeUnretainedValue().invalidate() }
        contexts.removeAll()
        heap.pointee.interruptHook = nil; heap.pointee.rejectionHook = nil; heap.pointee.errorHook = nil
        errorHookStorage = nil
        errorContextHookStorage = nil; rejectionContextHookStorage = nil
        justHeapDestroy(heap)
    }
}
