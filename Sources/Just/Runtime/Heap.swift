// Heap.swift — JUST_PORT.md §2.9 (Core v2 contract; owner after CORE-00: CORE-11).
// One heap per runtime (= per JS thread): the prototype's free lists, live list, value stack and
// frames, plus the v2 fields (pending exception, realms, class table, hooks, limits).

import Foundation
#if canImport(Android)
import Android
#endif

typealias JustHeapPtr = UnsafeMutablePointer<JustHeap>

/// One heap per runtime (= per JS thread). Plain struct.
nonisolated struct JustHeap {
    // ---- prototype fields (kept) ----
    var freeObjects: UnsafeMutablePointer<JustObject>? = nil
    var freeVarRefs: UnsafeMutablePointer<JustVarRef>? = nil
    /// Free slot blocks by size class (4, 8, 16, 32, 64 values), linked through their first word.
    var freeSlots: UnsafeMutablePointer<UnsafeMutableRawPointer?>
    /// Free var-ref arrays of 4 entries, linked through their first word.
    var freeRefArrays: UnsafeMutableRawPointer? = nil
    var gcHead: UnsafeMutablePointer<JustObject>? = nil
    var liveObjects: Int = 0
    var useMalloc: Bool = false
    var stack: UnsafeMutablePointer<JustValue>
    var stackCap: Int
    var frames: UnsafeMutablePointer<JustFrame>
    var frameCap: Int
    var interrupt: Int = 0
    var allShapes: [UnsafeMutablePointer<JustShape>] = []
    var allCodes: [UnsafeMutablePointer<JustCode>] = []
    var rootShapes: [UInt64: UnsafeMutablePointer<JustShape>] = [:]   // proto | classKey << 48 (UInt64: arm64_32)
    /// PERF-OBJCREATE: the root shape justRootShape answered last and its key (nil: none). Cleared when that
    /// shape is retired (Cycles.swift), the only removal from `rootShapes`.
    var rootShapeLastKey: UInt64 = 0
    var rootShapeLast: UnsafeMutablePointer<JustShape>? = nil

    // ---- v2 fields ----
    var exception: JustValue = .undefined             // pending exception (owned); .undefined when none
    var exceptionUncatchable: Bool = false            // interrupt / OOM termination: catch and finally do not run
    var realm: JustRealmPtr                           // current realm; switched by the call path
    var realms: UnsafeMutablePointer<JustRealmPtr?>   // [256]
    var atoms: UnsafeMutableRawPointer                // JustAtomTable (CORE-02)
    var classes: UnsafeMutablePointer<JustClassInfo>; var classCount: Int32; var classCap: Int32
    var jobs = JustJobRing(buf: nil, head: 0, tail: 0, cap: 0, drainDepth: 0)   // BLT-28
    var weak: UnsafeMutableRawPointer? = nil          // JustWeakTable (CORE-12)
    var symbolRegistry: UnsafeMutableRawPointer? = nil  // Symbol.for
    var bytes: Int = 0; var memoryLimit: Int = 0; var bytesSinceCycle: Int = 0; var cycleThreshold: Int = 4 << 20
    var interruptHook: (@convention(c) (UnsafeMutableRawPointer?) -> Bool)? = nil; var interruptOpaque: UnsafeMutableRawPointer? = nil
    var rejectionHook: (@convention(c) (UnsafeMutableRawPointer /*heap*/, UInt64 /*promise*/, UInt64 /*reason*/, Bool /*handled*/, UnsafeMutableRawPointer?) -> Void)? = nil
    var rejectionOpaque: UnsafeMutableRawPointer? = nil
    var errorHook: (@convention(c) (UnsafeMutableRawPointer, UInt64 /*exception*/, UnsafeMutableRawPointer?) -> Void)? = nil   // job/task failures
    var maxCallDepth: Int32 = 100_000
    var strings: UnsafeMutableRawPointer              // typeof/small-int/empty/shared tables (CORE-03)
    var tasks: UnsafeMutableRawPointer? = nil         // MPSC host task queue (BRG-02), the only thread-safe field
    var ownerThread: UInt64 = 0                       // debug owner check
    /// The call path's frame-depth limit (normally frames + frameCap). The interrupt watch lowers it to `frames` so the
    /// existing depth check fails and its cold path services the interrupt (V8's stack guard): no per-call poll.
    var frameLimit: UnsafeMutablePointer<JustFrame>? = nil
    /// Back-edge interrupt service: the stub code (one `pollInterrupt` op) the loop jumps to and where it resumes.
    var pollStub: UnsafePointer<Int32>? = nil
    var pollResume: UnsafePointer<Int32>? = nil
    var watch: UnsafeMutableRawPointer? = nil         // JustInterruptWatch (CORE-11): the poll-request timer, nil when off

    // ---- CORE-00 additions (not in JUST_PORT.md §2.9; see docs/JUST_PORT.md deviations) ----
    /// Mirror of realm.pointee.index for the allocation path (one load instead of two per object).
    var realmIndex: UInt8 = 0
    /// FIX-REALMCALL: an object's header word at offset 4 with the flags byte masked (classID | realm << 24) for a
    /// bytecode / native function of the current realm (`justClassRealmWord`): the VM's call guards test class + realm
    /// in one compare. Kept by justSetRealmIndex.
    var realmKeyBC: UInt32 = UInt32(JustClass.bytecodeFunction.rawValue)
    var realmKeyNative: UInt32 = UInt32(JustClass.nativeFunction.rawValue)
    /// Engine abort (a construct outside the compiled subset at run time): the Just op, -1 none.
    /// Set together with exceptionUncatchable; not a JS exception (try/catch must not see it).
    var unsupportedOp: Int32 = -1

    // ---- CORE-01 additions (iterative free, D7) ----
    /// Dead objects waiting to be freed, linked through their `gcNext` (already out of the live list).
    var freeWork: UnsafeMutablePointer<JustObject>? = nil
    /// An outermost justFreeObject is draining `freeWork`: nested frees park instead of recursing.
    var freeDraining: Bool = false

    // ---- CORE-14 additions (VM re-entry) ----
    var vmRedirect: Bool = false    // a same-realm forwarded call prepared the next frame
    /// The running VM's operand top and first free frame, published by the loop before every native call
    /// (nil = no VM running: the stack base / frame 0). justCall / justRun from a native start their activation
    /// group there; justExecute restores both when the group returns.
    var vmSP: UnsafeMutablePointer<JustValue>? = nil
    var vmFP: UnsafeMutablePointer<JustFrame>? = nil

    // ---- CORE-12 additions (cycle collector, Cycles.swift) ----
    /// Allocation growth passed `cycleThreshold`: the next interrupt poll runs the collector.
    var cycleRequested: Bool = false
    var cycleRunning: Bool = false
    var cycleRuns: Int = 0
    var cycleFreed: Int = 0
    /// Garbage records still referenced after their collection (a trace bug): kept, never reused. Tests assert 0.
    var cycleZombies: Int = 0
    var cycleShapesRetired: Int = 0
    var cycleLastNanos: Int = 0
    /// PERF-PROMISE: `justMemoryUsed` when boot ended and at the end of the last collection, and the slack: half the
    /// live growth past boot. A collection is requested once `cycleThreshold` bytes were allocated AND either the
    /// heap grew (net, `justMemoryUsed`, so free-list reuse counts) by `cycleThreshold + cycleSlack` or the allocation
    /// count alone passed it. A growing live set (a long promise chain, a big data load) is then traversed at
    /// geometric intervals, not every 4 MB (quadratic); cyclic garbage stays under ~1.5x the live set.
    var cycleBootLive: Int = 0
    var cycleLastUsed: Int = 0
    var cycleSlack: Int = 0
    /// FIX-COLLECTORTRIG: `bytesSinceCycle` when the pending request was (last) made; it is made again a threshold later.
    var cycleRequestedAt: Int = 0

    // ---- CORE-18 additions (IC completion) ----
    /// JustICState (VM/IC.swift): the megamorphic stub cache and the proto-chain records of IC entries; nil until used.
    var icState: UnsafeMutableRawPointer? = nil

    // ---- CORE-25 additions (Diagnostics.swift) ----
    /// Created with `JustOptions.poisonFreed` (debug builds): the heap's frees are poisoned and quarantined.
    var poison: Bool = false
    // ---- CORE-24 additions (host records, Host.swift) ----
    /// JustHostState: the host exotic tables and the teardown latch; nil until a host exotic is made.
    var hostState: UnsafeMutableRawPointer? = nil
    // ---- PERF-1 additions (back-edge poll by bytecode patching, VM/Poll.swift) ----
    /// JustBackEdgeTable: every code's backward-branch op words, rewritten to `pollBackEdge` on an interrupt request.
    var backEdges: UnsafeMutableRawPointer? = nil
    /// Mirror of realm.pointee.global (justEnterRealm keeps it): the VM loop's global reads are one load from `h`,
    /// so the loop does not hold the global in a register for its whole run.
    var realmGlobal: UnsafeMutablePointer<JustObject>? = nil
    // ---- PARSE-24 additions (JSC source appender, VM/SourceAppender.swift) ----
    /// The pending exception's source appender (JSC ErrorInstance::m_sourceAppender): a JustAppender kind, 0 = none.
    /// Set only on a throw path, read only by justUnwind (cold): the first frame with an expression span completes
    /// the error's message.
    var appendKind: UInt8 = 0
    /// The thrown value's type for the notAFunction text: 0 other, 1 object, 2 symbol.
    var appendType: UInt8 = 0
    /// Bits of the error object the appender belongs to (a different pending exception drops it).
    var appendError: UInt64 = 0
    // ---- FIX-03 additions ----
    /// The lowering pass switches every compile on this heap uses (`JustOptions.passes`).
    var lowerFlags = JustLowerFlags()
    // ---- FIX-DEEPNEST additions ----
    /// The thread `nativeStackFloor` was computed for (pthread_t bits, 0 = none) and the floor itself: the lowest
    /// native stack address a native -> JS re-entry may start at (`justNativeStackExhausted`).
    var nativeStackThread: UInt = 0
    var nativeStackFloor: UInt = 0

    // Bytecode and its ICs live with this heap. Only warmed object-global sites are indexed.
    var globalBindingCaches: [JustAtom: [UnsafeMutablePointer<JustIC>]] = [:]
    var shadowableGlobals: Set<JustAtom> = []
    /// Bounded cache of deep shape transitions (Shape.swift); allocated on the first deep hit.
    var shapeEdgeCache: UnsafeMutablePointer<UnsafeMutablePointer<JustShape>?>? = nil
    /// Raw memory and table backing stores across this runtime’s realms.
    var wasmStorageBytes = 0
    /// Browser promise rejection notifications, set only by the embedding runtime.
    var rejectionCheckpoint: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Void)? = nil
    /// At most 4 KiB of reusable short flat string storage per heap.
    var shortStrings = JustShortStringCache()
    /// At most 512 KiB of reusable 48- and 64-byte flat string blocks per heap (PERF-STRING-METHODS, PERF-SHORT-STRING-POOL).
    var midStrings = JustMidStringCache()
    var typedLength = JustTypedLengthCache()
}

/// The heap most recently created on this thread (one runtime per JS thread, D1). Only code that has no heap
/// handle and must return counted bytes (a rope flattening and dropping its children) reads it; a thread that runs
/// two heaps interleaved loses accounting accuracy there, never memory safety.
nonisolated(unsafe) private let justAccountingKey: pthread_key_t = {
    var k = pthread_key_t()
    pthread_key_create(&k, nil)
    return k
}()
@inline(__always) nonisolated func justAccountingHeap() -> JustHeapPtr? {
    pthread_getspecific(justAccountingKey).map { $0.assumingMemoryBound(to: JustHeap.self) }
}

nonisolated func justHeapCreate(_ options: UnsafePointer<JustOptions>) -> JustHeapPtr {
    justPreparePlatformHeap()
    let h = JustHeapPtr.allocate(capacity: 1)
    let fs = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 8)
    fs.initialize(repeating: nil, count: 8)
    let stackCap = 1 << 22
    let frameCap = max(Int(options.pointee.maxCallDepth), 16)
    let st = UnsafeMutablePointer<JustValue>.allocate(capacity: stackCap)
    let fr = UnsafeMutablePointer<JustFrame>.allocate(capacity: frameCap)
    let realms = UnsafeMutablePointer<JustRealmPtr?>.allocate(capacity: 256)
    realms.initialize(repeating: nil, count: 256)
    let classCap = Int(JustClass.firstHost) + 32
    let classes = UnsafeMutablePointer<JustClassInfo>.allocate(capacity: classCap)
    classes.initialize(repeating: JustClassInfo(), count: classCap)
    justInitBuiltinClasses(classes)
    let strings = UnsafeMutableRawPointer(calloc(1, 64)!)
    let atoms = Unmanaged.passRetained(JustAtomTable()).toOpaque()
    let realm = JustRealmPtr.allocate(capacity: 1)      // initialised by justRealmInit below
    h.initialize(to: JustHeap(freeSlots: fs, stack: st, stackCap: stackCap, frames: fr, frameCap: frameCap,
                              realm: realm, realms: realms, atoms: atoms,
                              classes: classes, classCount: Int32(JustClass.firstHost), classCap: Int32(classCap),
                              strings: strings))
    h.pointee.frameLimit = fr + frameCap
    h.pointee.tasks = justTaskQueueCreate()      // CORE-24: posted from any thread, so it exists before the first post
    let stub = UnsafeMutablePointer<Int32>.allocate(capacity: 4)
    stub.initialize(repeating: 0, count: 4)
    stub[0] = Int32(JOp.pollInterrupt.rawValue)
    h.pointee.pollStub = UnsafePointer(stub)
    h.pointee.backEdges = justBackEdgeTableCreate()
    h.pointee.useMalloc = ProcessInfo.processInfo.environment["JUST_MALLOC"] == "1"   // the prototype's A/B switch
    h.pointee.memoryLimit = options.pointee.memoryLimit
    h.pointee.lowerFlags = JustLowerFlags(options.pointee.passes)
    #if DEBUG
    if options.pointee.poisonFreed { h.pointee.poison = true; justPoisonHeapCreated() }     // CORE-25
    #endif
    h.pointee.cycleThreshold = options.pointee.cycleThreshold
    h.pointee.maxCallDepth = Int32(clamping: options.pointee.maxCallDepth)
    var tid: UInt64 = 0
    pthread_threadid_np(nil, &tid)
    h.pointee.ownerThread = tid
    if h.pointee.memoryLimit != 0 { justInterruptWatchStart(h) }
    pthread_setspecific(justAccountingKey, UnsafeMutableRawPointer(h))
    justRealmInit(h, realm, index: 0)
    h.pointee.realmGlobal = realm.pointee.global
    justCycleMarkBoot(h)                   // the boot graph is not garbage (CORE-12)
    return h
}

/// Release the remaining object graph as one group. Keep the records addressable until
/// every class has released its side storage and visited its outgoing references.
nonisolated func justHeapDestroy(_ h: JustHeapPtr) {
    justAtomicsTeardown(h)      // BLT-15: this heap's async waiters leave the process-wide list (before its task queue goes)
    justTimersTeardown(h)       // BRG-02: pending timers release their handlers / arguments while the heap is whole
    justWindowTeardown(h)       // BRG-19: window callbacks / history states (idempotent)
    justFetchTeardown(h)        // BRG-10b: in-flight fetches release their promises (idempotent)
    justWorkersTeardown(h)      // DOM-23: workers terminated, worker global listeners released (idempotent)
    justDOMPagesReleaseAll(h)   // DOM-19: node wrappers held by the page maps (before the IDL caches)
    justIDLDetachAll(h)         // DOM-15: IDL caches release their values while the heap is whole (idempotent)
    justHostTeardown(h)         // CORE-24: finalize live host records while the heap is whole (idempotent)
    for i in 0..<256 {
        if let realm = h.pointee.realms[i] {
            justHostStateDestroy(realm)
            justRegExpRealmFree(h, realm)
            justTemplateRealmFree(h, realm)
        }
    }
    justJobsDiscard(h)
    justTaskQueueDestroy(h)     // CORE-24: unrun tasks are discarded (their handler frees the payload)
    justHostExoticsDestroy(h)   // CORE-24: host exotic tables
    justInterruptWatchStop(h)
    #if DEBUG
    let poisoned = h.pointee.poison
    #endif
    if let be = h.pointee.backEdges { justBackEdgeTableDestroy(be); h.pointee.backEdges = nil }
    if let st = h.pointee.pollStub { UnsafeMutablePointer(mutating: st).deallocate() }
    // Host payloads were finalized above; their ordinary slots are still owned.
    for id in Int(JustClass.firstHost)..<Int(h.pointee.classCount) { h.pointee.classes[id].finalize = nil }
    var remaining = h.pointee.gcHead
    while let object = remaining {
        object.pointee.flags |= JustObjFlags.gcBuffered
        object.pointee.rc &+= 0x2000_0000
        remaining = object.pointee.gcNext
    }
    remaining = h.pointee.gcHead
    while let object = remaining {
        _ = justFreeObjectBody(h, object)
        remaining = object.pointee.gcNext
    }
    remaining = h.pointee.gcHead
    h.pointee.gcHead = nil
    if pthread_getspecific(justAccountingKey) == UnsafeMutableRawPointer(h) { pthread_setspecific(justAccountingKey, nil) }
    justWeakTableDestroy(h)     // CORE-12: table memory only
    justICStateDestroy(h)       // CORE-18: stub cache + IC chain records (raw shape pointers only)
    justJobsDestroy(h)          // CORE-20: the job ring block
    justShapesDestroy(h)        // CORE-04: dictionary shapes of live objects, tree shapes, key buffers, enum caches
    var o = remaining
    while let p = o { o = p.pointee.gcNext; free(p) }
    o = h.pointee.freeObjects
    while let p = o { o = p.pointee.gcNext; free(p) }
    for k in 0..<justSizeClassCount {
        var b = h.pointee.freeSlots[k]
        while let p = b { b = p.load(as: UnsafeMutableRawPointer?.self); free(p) }
    }
    var r = h.pointee.freeVarRefs
    while let p = r { r = p.pointee.nextOpen; free(p) }
    var ra = h.pointee.freeRefArrays
    while let p = ra { ra = p.load(as: UnsafeMutableRawPointer?.self); free(p) }
    h.pointee.stack.deallocate()
    h.pointee.frames.deallocate()
    h.pointee.freeSlots.deallocate()
    for c in h.pointee.allCodes {
        for k in 0..<Int(c.pointee.icCount) { c.pointee.ics[k].poly?.deallocate() }
        c.pointee.ops.deallocate(); c.pointee.ics.deallocate()
        c.pointee.children.deallocate(); c.pointee.closureVars.deallocate()
        if let eh = c.pointee.eh { free(eh) }       // CORE-15: one malloc block
        justCodeFreeCold(c)                         // PARSE-21: position table, shared source
        c.deallocate()
    }
    for i in 0..<256 { if let rr = h.pointee.realms[i] { rr.pointee.intrinsics.deallocate(); rr.deallocate() } }
    h.pointee.realms.deallocate()
    h.pointee.classes.deallocate()
    // The atom table first: its teardown still reads symbol descriptions, which may be shared string-table cells.
    Unmanaged<JustAtomTable>.fromOpaque(h.pointee.atoms).release()
    justStringTablesDestroy(h)
    free(h.pointee.strings)
    h.pointee.shortStrings.drain()
    h.pointee.midStrings.drain()
    h.deinitialize(count: 1)
    h.deallocate()
    #if DEBUG
    if poisoned { justPoisonHeapDestroyed() }     // CORE-25: the last poisoning heap frees the quarantine
    #endif
}

// MARK: Limits and the interrupt poll

/// Bytes the memory limit is checked against: counted allocations (strings, payload records, big blocks) plus
/// the object records (counted by population, not per allocation: no cost on the object allocation path).
@inline(__always) nonisolated func justMemoryUsed(_ h: JustHeapPtr) -> Int {
    h.pointee.bytes &+ h.pointee.liveObjects &* justRecordBytes
}

/// Terminate the running script: RangeError "Out of memory", uncatchable (D82). Returns .exception.
@inline(never) nonisolated func justThrowOutOfMemory(_ h: JustHeapPtr) -> JustValue {
    let r = justThrow(h, .rangeError, "Out of memory")
    h.pointee.exceptionUncatchable = true
    return r
}

/// For allocators of big blocks (typed arrays, wasm memory, huge strings): true when `extra` more bytes still fit
/// under `memoryLimit` (always true with no limit). On false the caller returns `justThrowOutOfMemory(h)`.
@inline(__always) nonisolated func justMemoryFits(_ h: JustHeapPtr, _ extra: Int) -> Bool {
    let lim = h.pointee.memoryLimit
    return lim == 0 || justMemoryUsed(h) &+ extra <= lim
}

/// How the VM notices an interrupt request. Calls: the depth check compares against `h.frameLimit`; a request lowers
/// it to `frames`, so the check fails and its cold path (`justStackGuard`) restores the limit and polls. Zero cost
/// per call. Loop back-edges cost nothing either (PERF-1, VM/Poll.swift): the request rewrites every registered
/// backward-branch op word to `pollBackEdge`, whose arm restores it and polls.
/// A request comes from `justRequestInterrupt` (any thread) or the watch timer below, which asks every few
/// milliseconds while an interrupt hook or a memory limit is installed.
@inline(__always) nonisolated func justRequestInterrupt(_ h: JustHeapPtr) {
    let raw = UnsafeMutableRawPointer(h)
    raw.storeBytes(of: 1, toByteOffset: MemoryLayout<JustHeap>.offset(of: \.interrupt)!, as: Int.self)
    raw.storeBytes(of: h.pointee.frames, toByteOffset: MemoryLayout<JustHeap>.offset(of: \.frameLimit)!, as: UnsafeMutablePointer<JustFrame>?.self)
    justPatchBackEdges(h)
}

/// Back-edge slow path: clears the request and restores the call limit, then polls. true = terminate.
@inline(never) nonisolated func justPollInterrupt(_ h: JustHeapPtr) -> Bool {
    h.pointee.interrupt = 0
    h.pointee.frameLimit = h.pointee.frames + h.pointee.frameCap
    return justCheckInterrupt(h)
}

/// Call slow path (the depth check failed): restores the limit, services a pending request, then decides whether
/// the depth is really exceeded. 0 = go on with the call, 1 = stack overflow, 2 = terminate (exception set).
@inline(never) nonisolated func justStackGuard(_ h: JustHeapPtr, _ newFP: UnsafeMutablePointer<JustFrame>,
                                               _ framesEnd: UnsafeMutablePointer<JustFrame>) -> Int {
    h.pointee.frameLimit = framesEnd
    if h.pointee.interrupt != 0 {
        h.pointee.interrupt = 0
        if justCheckInterrupt(h) { return 2 }
    }
    return newFP < framesEnd ? 0 : 1
}

/// FIX-DEEPNEST: the native stack floor of the current thread (`justNativeStackLow`'s: 128 KiB above
/// min(thread stack, justNativeStackBudget)), cached on the heap for that thread.
@inline(never) nonisolated func justNativeStackFloorRefresh(_ h: JustHeapPtr) -> UInt {
    #if canImport(Darwin) || os(Android)
    let t = pthread_self()
    let top = UInt(bitPattern: pthread_get_stackaddr_np(t)), size = min(UInt(pthread_get_stacksize_np(t)), justNativeStackBudget)
    let f = top &- size &+ 128 * 1024
    h.pointee.nativeStackThread = UInt(bitPattern: t); h.pointee.nativeStackFloor = f
    return f
    #else
    return 0
    #endif
}

/// FIX-DEEPNEST: the lowest address the compiler's recursion (parser, emitter) may reach on the current thread:
/// `margin` above the bottom of the thread's whole stack (cold: read once per parse / compile). 0 = unknown.
nonisolated func justThreadStackFloor(margin: UInt) -> UInt {
    #if canImport(Darwin) || os(Android)
    let t = pthread_self()
    let top = UInt(bitPattern: pthread_get_stackaddr_np(t)), size = UInt(pthread_get_stacksize_np(t))
    return size > margin ? top &- size &+ margin : 0
    #else
    return 0
    #endif
}

/// FIX-DEEPNEST: a native -> JS re-entry (justCallBytecode, justRun, a generator resume) would start below the
/// native stack floor. VM->VM calls use no native stack (the frame array's depth check covers them); recursion that
/// passes through natives (`f.call`, `map` callbacks, getters, Reflect.apply ...) nests one Swift activation group per
/// level and stops here with JSC's RangeError instead of overflowing the thread's stack.
@inline(__always) nonisolated func justNativeStackExhausted(_ h: JustHeapPtr) -> Bool {
    #if canImport(Darwin) || os(Android)
    var x: UInt8 = 0
    let sp = withUnsafeMutablePointer(to: &x) { UInt(bitPattern: $0) }
    let floor = UInt(bitPattern: pthread_self()) == h.pointee.nativeStackThread ? h.pointee.nativeStackFloor
                                                                                : justNativeStackFloorRefresh(h)
    return sp < floor
    #else
    return false
    #endif
}

/// The polls themselves: the memory limit, then the host's interruptHook.
/// true = terminate: the exception is set and uncatchable.
@inline(never) nonisolated func justCheckInterrupt(_ h: JustHeapPtr) -> Bool {
    if h.pointee.cycleRequested { _ = justCollectCycles(h) }     // CORE-12: growth-triggered collection, a VM safe point
    let lim = h.pointee.memoryLimit
    if lim != 0 && justMemoryUsed(h) > lim {
        _ = justThrowOutOfMemory(h)
        return true
    }
    guard let hook = h.pointee.interruptHook, hook(h.pointee.interruptOpaque) else { return false }
    _ = justThrow(h, .error, "JavaScript execution terminated.")
    h.pointee.exceptionUncatchable = true
    return true
}

nonisolated struct JustInterruptWatch { var heap: JustHeapPtr; var stop: Int32; var intervalMicros: UInt32; var thread: pthread_t? }

/// Start the poll-request timer for `h` (idempotent). Needed for the hook and the memory limit to be seen by a
/// running script; `justHeapCreate` starts it when a memory limit is set, `JustRuntime.interruptHook` when a hook is.
nonisolated func justInterruptWatchStart(_ h: JustHeapPtr, intervalMillis: Int = 5) {
    if h.pointee.watch != nil { return }
    let w = UnsafeMutablePointer<JustInterruptWatch>.allocate(capacity: 1)
    w.initialize(to: JustInterruptWatch(heap: h, stop: 0, intervalMicros: UInt32(max(intervalMillis, 1) * 1000), thread: nil))
    h.pointee.watch = UnsafeMutableRawPointer(w)
    #if os(Android)
    var t: pthread_t = 0
    #else
    var t: pthread_t? = nil
    #endif
    pthread_create(&t, nil, { arg in
        #if os(Android)
        guard let arg else { return nil }
        #endif
        let w = arg.assumingMemoryBound(to: JustInterruptWatch.self)
        while true {
            usleep(w.pointee.intervalMicros)
            if w.pointee.stop != 0 { break }
            justRequestInterrupt(w.pointee.heap)
        }
        return nil
    }, UnsafeMutableRawPointer(w))
    w.pointee.thread = t
}

/// Stop and join the timer (the heap must not be freed while it runs).
nonisolated func justInterruptWatchStop(_ h: JustHeapPtr) {
    guard let raw = h.pointee.watch else { return }
    let w = raw.assumingMemoryBound(to: JustInterruptWatch.self)
    w.pointee.stop = 1
    if let t = w.pointee.thread { pthread_join(t, nil) }
    w.deallocate()
    h.pointee.watch = nil
}

/// Debug owner check (JeffJSThreadCheck): the heap may only be used on the thread that created it.
@inline(__always) nonisolated func justAssertOwner(_ h: JustHeapPtr) {
    #if DEBUG
    var tid: UInt64 = 0
    pthread_threadid_np(nil, &tid)
    precondition(tid == h.pointee.ownerThread, "Just: heap used on a thread other than its owner")
    #endif
}

/// DOM-16: the heap moves to the calling thread (a runtime built ahead of time on another thread, `JustRuntimePool`):
/// owner check and the thread's accounting heap follow it. Nothing may be inside the heap on the old thread.
nonisolated func justHeapAdoptCurrentThread(_ h: JustHeapPtr) {
    var tid: UInt64 = 0
    pthread_threadid_np(nil, &tid)
    h.pointee.ownerThread = tid
    pthread_setspecific(justAccountingKey, UnsafeMutableRawPointer(h))
}

/// DOM-16: the calling thread lets go of `h` (it no longer names `h` as its accounting heap).
nonisolated func justHeapReleaseCurrentThread(_ h: JustHeapPtr) {
    if pthread_getspecific(justAccountingKey) == UnsafeMutableRawPointer(h) { pthread_setspecific(justAccountingKey, nil) }
}
