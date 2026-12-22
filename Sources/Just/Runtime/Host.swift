// Host.swift — JUST_PORT.md §2.14 (Core v2 contract; owner after CORE-00: CORE-24).
// Host records (payload + finalize + trace), retained values, named/indexed hooks, IsHTMLDDA, the task post,
// and the wrapper identity slot (the engine half of the DOM wrapper lifetime, D84).
//
// A host class is registered with `justRegisterHostClass` (finalize frees the a/b payload, trace visits the values the
// record OWNS: a trace that visits a borrowed value frees live data, a missing visit only leaks). A finalize that
// touches ANOTHER record checks `justCycleDying` first. Live host records are finalized at runtime teardown
// (`justHostTeardown`), every one of them marked dying first, so no finalize may rely on a peer's payload then.

import Foundation

// MARK: - Retained values

/// A JS value owned by a host record (+1). The record's class `trace` must visit it and `finalize` must release it.
nonisolated struct JustRetained {
    var bits: UInt64
    static func retain(_ v: JustValue) -> JustRetained { justDup(v); return JustRetained(bits: v.bits) }
    mutating func release(_ h: JustHeapPtr) { justFree(h, JustValue(bits: bits)); bits = JustValue.undefined.bits }
    var value: JustValue { JustValue(bits: bits) }
    /// For the owning record's class `trace`.
    func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, JustValue(bits: bits)) }
}

// MARK: - Host objects

/// `u32` of a host object is reserved by the engine: this value marks an IsHTMLDDA instance.
nonisolated let justHostDDAMark: UInt32 = 0x4444_4441

nonisolated func justNewHostObject(_ h: JustHeapPtr, class cls: UInt16, proto: UnsafeMutablePointer<JustObject>?,
                                   payload: UnsafeMutableRawPointer?, word: UInt64) -> JustValue {
    precondition(cls >= JustClass.firstHost && Int32(cls) < h.pointee.classCount, "justNewHostObject: unregistered host class")
    let v = justNewWithPayload(h, proto: proto, class: cls, a: UInt64(UInt(bitPattern: payload)), b: word)
    let row = h.pointee.classes[Int(cls)]
    if row.flags.contains(.isHTMLDDA) || (row.exotic.map { justHostExotic(h, $0)?.pointee.hooks.flags ?? 0 } ?? 0) & JustHostHookFlags.isHTMLDDA != 0 {
        v.objPtr.pointee.u32 = justHostDDAMark
    }
    return v
}
@inline(__always) nonisolated func justHostPayload(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutableRawPointer? {
    UnsafeMutableRawPointer(bitPattern: UInt(o.pointee.a))
}

// MARK: - IsHTMLDDA

/// Marks one host object IsHTMLDDA (`document.all`): typeof "undefined", ToBoolean false, `== null` / `== undefined` true.
nonisolated func justMarkHTMLDDA(_ o: UnsafeMutablePointer<JustObject>) {
    precondition(o.pointee.classID >= JustClass.firstHost, "justMarkHTMLDDA: host objects only")
    o.pointee.u32 = justHostDDAMark
}
@inline(__always) nonisolated func justIsHTMLDDA(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.classID >= JustClass.firstHost && o.pointee.u32 == justHostDDAMark
}

// MARK: - Property hooks

nonisolated enum JustHostHookFlags {
    static let legacyUnenumerableNamed: UInt8 = 1 << 0
    static let legacyOverrideBuiltIns: UInt8 = 1 << 1
    static let isHTMLDDA: UInt8 = 1 << 2
    /// BRG-12b: WebKit's named [[Set]] (JSC `put`): OrdinarySet over the chain, so an inherited setter runs and an
    /// inherited read-only / getter-only property refuses; only the receiver-side define reaches the named setter (via
    /// [[DefineOwnProperty]]). WebIDL's [[Set]] calls the named setter first. (JSC put; StorageTests).
    static let webkitNamedSet: UInt8 = 1 << 3
}

/// Named/indexed property hooks for generated bindings (D88). Installed as the class's JustExoticOps.
/// Values passed TO a hook (set) are borrowed (dup to keep); values RETURNED (get) are owned.
/// Returns: gets: bits, `.uninitialized` = absent, `.exception` = threw; sets/deletes: 1 ok, 0 refused, -1 threw.
/// A getter's presence is what makes the object "support" indexed / named properties.
nonisolated struct JustHostPropertyHooks {
    var indexedGet: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, UInt32) -> UInt64)? = nil
    var indexedSet: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, UInt32, UInt64) -> Int32)? = nil
    var indexedLength: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/) -> UInt32)? = nil
    var namedGet: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom) -> UInt64)? = nil
    var namedSet: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom, UInt64) -> Int32)? = nil
    var namedDelete: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom) -> Int32)? = nil
    /// Appends the supported property names (owned string values) to the JustValueList.
    var namedKeys: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, UnsafeMutableRawPointer /*JustValueList*/) -> Int32)? = nil
    var flags: UInt8 = 0   // JustHostHookFlags
}

/// What `class.exotic` points at for a host class: the ops first (so the pointer IS a `UnsafePointer<JustExoticOps>`).
nonisolated struct JustHostExotic {
    var ops: JustExoticOps
    var hooks: JustHostPropertyHooks
}

final nonisolated class JustHostRecState {
    var exotics: [UnsafeMutablePointer<JustHostExotic>] = []
    var tornDown = false
}
@inline(__always) nonisolated private func justHostStateOf(_ h: JustHeapPtr, create: Bool) -> JustHostRecState? {
    if let p = h.pointee.hostState { return Unmanaged<JustHostRecState>.fromOpaque(p).takeUnretainedValue() }
    guard create else { return nil }
    let s = JustHostRecState()
    h.pointee.hostState = Unmanaged.passRetained(s).toOpaque()
    return s
}
nonisolated func justHostExoticsDestroy(_ h: JustHeapPtr) {
    guard let p = h.pointee.hostState else { return }
    let s = Unmanaged<JustHostRecState>.fromOpaque(p).takeRetainedValue()
    for e in s.exotics { e.deinitialize(count: 1); e.deallocate() }
    h.pointee.hostState = nil
}
/// The host exotic table behind a class's `exotic` pointer, nil when the pointer is not one of ours.
nonisolated func justHostExotic(_ h: JustHeapPtr, _ ex: UnsafePointer<JustExoticOps>) -> UnsafeMutablePointer<JustHostExotic>? {
    guard let s = justHostStateOf(h, create: false) else { return nil }
    let raw = UnsafeRawPointer(ex)
    for e in s.exotics where UnsafeRawPointer(e) == raw { return e }
    return nil
}
@inline(__always) nonisolated private func justHooks(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustHostPropertyHooks {
    let ex = h.pointee.classes[Int(o.pointee.classID)].exotic.unsafelyUnwrapped
    return UnsafeRawPointer(ex).assumingMemoryBound(to: JustHostExotic.self).pointee.hooks
}

/// Builds the class's JustExoticOps from the hooks (WebIDL legacy platform object [[GetOwnProperty]], [[DefineOwnProperty]],
/// [[Set]], [[Delete]], [[OwnPropertyKeys]]; [[Get]] / [[HasProperty]] derive from [[GetOwnProperty]]). Put the result in
/// `JustClassInfo.exotic` before `justRegisterHostClass`. Owned by the heap (freed at teardown).
nonisolated func justMakeHostExotic(_ h: JustHeapPtr, _ hooks: JustHostPropertyHooks) -> UnsafePointer<JustExoticOps> {
    var ops = JustExoticOps()
    ops.getOwnProperty = justHostGetOwnOp
    ops.defineOwnProperty = justHostDefineOp
    ops.set = justHostSetOp
    ops.delete = justHostDeleteOp
    ops.ownKeys = justHostOwnKeysOp
    let p = UnsafeMutablePointer<JustHostExotic>.allocate(capacity: 1)
    p.initialize(to: JustHostExotic(ops: ops, hooks: hooks))
    justHostStateOf(h, create: true).unsafelyUnwrapped.exotics.append(p)
    return UnsafePointer(UnsafeRawPointer(p).assumingMemoryBound(to: JustExoticOps.self))
}

/// Property key classes for the hooks.
nonisolated private func justIsStringKey(_ h: JustHeapPtr, _ a: JustAtom) -> Bool {
    justAtomIsIndex(a) || justAtomKind(h, a) == .string
}
@inline(__always) nonisolated private func justHookIndex(_ h: JustHeapPtr, _ hk: JustHostPropertyHooks, _ a: JustAtom) -> UInt32? {
    guard hk.indexedGet != nil else { return nil }
    return justElemIndexOf(h, a)
}

/// The named property visibility algorithm (WebIDL 3.9.?): the value of supported name `a` (owned) when it is not
/// shadowed by an own property, or (without [LegacyOverrideBuiltIns]) by anything on the prototype chain.
/// 1 visible (`out` set), 0 not, -1 exception.
nonisolated private func justNamedVisible(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ hk: JustHostPropertyHooks,
                                          _ a: JustAtom, _ out: inout JustValue) -> Int32 {
    guard let ng = hk.namedGet, justIsStringKey(h, a) else { return 0 }
    let bits = ng(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), a)
    let v = JustValue(bits: bits)
    if v.isException { return -1 }
    if v.isUninitialized { return 0 }
    var d = JustPropDesc()
    let own = justOrdinaryGetOwn(h, o, a, &d)
    let dropVisible: Bool
    if own != 0 {
        // A non-configurable own property (LegacyUnforgeable) always wins; any own property wins without override.
        dropVisible = hk.flags & JustHostHookFlags.legacyOverrideBuiltIns == 0 || d.flags & JP.configurable == 0
        justFreePropDesc(h, &d)
    } else if hk.flags & JustHostHookFlags.legacyOverrideBuiltIns == 0, let p = o.pointee.shape.pointee.proto {
        let r = justHas(h, p, a)
        if r < 0 { justFree(h, v); return -1 }
        dropVisible = r > 0
    } else { dropVisible = false }
    if dropVisible { justFree(h, v); return 0 }
    out = v
    return 1
}

nonisolated private func justHostGetOwnImpl(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                            _ out: UnsafeMutablePointer<JustPropDesc>?, ignoreNamed: Bool) -> Int32 {
    let hk = justHooks(h, o)
    if let i = justHookIndex(h, hk, a) {
        let v = JustValue(bits: hk.indexedGet.unsafelyUnwrapped(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), i))
        if v.isException { return -1 }
        if !v.isUninitialized {
            if let out {
                out.pointee = JustPropDesc(value: v, getter: .undefined, setter: .undefined,
                    flags: (hk.indexedSet != nil ? JP.writable : 0) | JP.enumerable | JP.configurable
                        | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
            } else { justFree(h, v) }
            return 1
        }
    }
    if !ignoreNamed && hk.namedGet != nil {
        var v = JustValue.undefined
        let r = justNamedVisible(h, o, hk, a, &v)
        if r < 0 { return -1 }
        if r > 0 {
            if let out {
                out.pointee = JustPropDesc(value: v, getter: .undefined, setter: .undefined,
                    flags: (hk.namedSet != nil ? JP.writable : 0)
                        | (hk.flags & JustHostHookFlags.legacyUnenumerableNamed == 0 ? JP.enumerable : 0) | JP.configurable
                        | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
            } else { justFree(h, v) }
            return 1
        }
    }
    return justOrdinaryGetOwn(h, o, a, out)
}

nonisolated private let justHostGetOwnOp: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom, UnsafeMutableRawPointer?) -> Int32 = { hp, op, a, out in
    justHostGetOwnImpl(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), a,
                       out?.assumingMemoryBound(to: JustPropDesc.self), ignoreNamed: false)
}

nonisolated private let justHostDefineOp: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom, UnsafeRawPointer, UInt32) -> Int32 = { hp, op, a, dp, flags in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    let d = dp.assumingMemoryBound(to: JustPropDesc.self)
    let hk = justHooks(h, o)
    let isData = d.pointee.flags & (JP.hasValue | JP.hasWritable) != 0
    if let i = justHookIndex(h, hk, a) {
        guard let st = hk.indexedSet, isData else { return 0 }
        return st(hp, op, i, d.pointee.value.bits)
    }
    if hk.namedGet != nil, justIsStringKey(h, a) {
        // "creating" = not a supported name; the own-property gate is the visibility algorithm without the chain walk.
        let supported = hk.namedGet.unsafelyUnwrapped(hp, op, a)
        let sv = JustValue(bits: supported)
        if sv.isException { return -1 }
        let creating = sv.isUninitialized
        justFree(h, sv)
        var own = JustPropDesc()
        let hasOwn = justOrdinaryGetOwn(h, o, a, &own)
        let ownBlocks = hasOwn != 0 && (hk.flags & JustHostHookFlags.legacyOverrideBuiltIns == 0 || own.flags & JP.configurable == 0)
        if hasOwn != 0 { justFreePropDesc(h, &own) }
        if !ownBlocks {
            if !creating && hk.namedSet == nil { return 0 }
            if let st = hk.namedSet {
                guard isData else { return 0 }
                return st(hp, op, a, d.pointee.value.bits)
            }
        }
    }
    return justOrdinaryDefine(h, o, a, d, flags: flags)
}

nonisolated private let justHostSetOp: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom, UInt64, UInt64, UInt32) -> Int32 = { hp, op, a, vb, rb, flags in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    let v = JustValue(bits: vb), receiver = JustValue(bits: rb)
    let hk = justHooks(h, o)
    if rb == JustValue.obj(o).bits {
        if let st = hk.indexedSet, let i = justElemIndexOf(h, a), hk.indexedGet != nil {
            let r = st(hp, op, i, vb); justFree(h, v); return r
        }
        if let st = hk.namedSet, hk.flags & JustHostHookFlags.webkitNamedSet == 0, justIsStringKey(h, a) {
            let r = st(hp, op, a, vb); justFree(h, v); return r
        }
    }
    var d = JustPropDesc()
    let r = justHostGetOwnImpl(h, o, a, &d, ignoreNamed: true)
    if r < 0 { justFree(h, v); return -1 }
    if r > 0 { return justSetWithDesc(h, &d, a, v, receiver, flags) }
    return justOrdinarySet(h, o, a, v, receiver: receiver, flags: flags)
}

nonisolated private let justHostDeleteOp: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom) -> Int32 = { hp, op, a in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    let hk = justHooks(h, o)
    if let i = justHookIndex(h, hk, a) {
        let v = JustValue(bits: hk.indexedGet.unsafelyUnwrapped(hp, op, i))
        if v.isException { return -1 }
        if v.isUninitialized { return 1 }
        justFree(h, v)
        return 0
    }
    if hk.namedGet != nil {
        var v = JustValue.undefined
        let r = justNamedVisible(h, o, hk, a, &v)
        if r < 0 { return -1 }
        if r > 0 {
            justFree(h, v)
            guard let del = hk.namedDelete else { return 0 }
            return del(hp, op, a)
        }
    }
    return justOrdinaryDelete(h, o, a, flags: 0)
}

nonisolated private let justHostOwnKeysOp: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32 = { hp, op, lp in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    let out = lp.assumingMemoryBound(to: JustValueList.self)
    let hk = justHooks(h, o)
    if hk.indexedGet != nil, let len = hk.indexedLength {
        let n = len(hp, op)
        var i: UInt32 = 0
        while i < n { justListAppend(h, &out.pointee, justAtomToValue(h, justIndexAtom(h, i))); i &+= 1 }
    }
    var listed: [JustAtom] = []                      // visible names already appended (own keys must not repeat them)
    if let nk = hk.namedKeys {
        var names = JustValueList(ptr: nil, count: 0, cap: 0)
        let r = withUnsafeMutablePointer(to: &names) { nk(hp, op, UnsafeMutableRawPointer($0)) }
        if r < 0 { justListFree(h, &names); return -1 }
        var failed = false
        for k in 0..<names.count {
            let nv = names.ptr.unsafelyUnwrapped[k]
            names.ptr.unsafelyUnwrapped[k] = .undefined
            if failed { justFree(h, nv); continue }
            let a = justToPropertyKey(h, nv)
            var vis = JustValue.undefined
            let vr = justNamedVisible(h, o, hk, a, &vis)
            if vr < 0 { failed = true; justFree(h, nv); continue }
            if vr > 0 { justFree(h, vis); listed.append(a); justListAppend(h, &out.pointee, nv) } else { justFree(h, nv) }
        }
        justListFree(h, &names)
        if failed { return -1 }
    }
    if listed.isEmpty { return justOrdinaryOwnKeys(h, o, [.strings, .symbols], &out.pointee) ? 0 : -1 }
    var rest = JustValueList(ptr: nil, count: 0, cap: 0)
    guard justOrdinaryOwnKeys(h, o, [.strings, .symbols], &rest) else { justListFree(h, &rest); return -1 }
    for k in 0..<rest.count {
        let v = rest.ptr.unsafelyUnwrapped[k]
        rest.ptr.unsafelyUnwrapped[k] = .undefined
        if !v.isSymbol, listed.contains(justToPropertyKey(h, v)) { justFree(h, v) } else { justListAppend(h, &out.pointee, v) }
    }
    justListFree(h, &rest)
    return 0
}

// MARK: - Teardown

/// Finalizes every live host record (class id >= firstHost with a finalize), once. Every record is marked dying
/// (`justCycleDying` is true) and pinned first, so a finalize that releases a value cannot free a sibling mid-walk and
/// one that touches a peer's payload skips it. Payload words are zeroed afterwards; the records themselves go with
/// the heap. Idempotent.
nonisolated func justHostTeardown(_ h: JustHeapPtr) {
    let st = justHostStateOf(h, create: true).unsafelyUnwrapped
    if st.tornDown { return }
    st.tornDown = true
    var recs: [UnsafeMutablePointer<JustObject>] = []
    var o = h.pointee.gcHead
    while let p = o {
        o = p.pointee.gcNext
        if p.pointee.classID >= JustClass.firstHost, h.pointee.classes[Int(p.pointee.classID)].finalize != nil { recs.append(p) }
    }
    for p in recs { p.pointee.rc &+= 0x1000_0000; p.pointee.flags |= JustObjFlags.gcBuffered }
    for p in recs {
        h.pointee.classes[Int(p.pointee.classID)].finalize.unsafelyUnwrapped(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(p))
        p.pointee.a = 0; p.pointee.b = 0
    }
}

// MARK: - Wrapper identity slot (D84)

/// The node side of a node <-> wrapper pair: one stable-address word (it lives in the host's node record).
/// Weak: `bits` is the wrapper's bits, not counted, zeroed by the engine when the wrapper dies (a stateless wrapper
/// dies and is recreated unobservably). Strong (`promote`): the slot owns +1 (the wrapper has JS-visible state:
/// expandos, listeners, observers, handed-out views). The host calls `clear` when the node dies.
nonisolated struct JustWrapperSlot { var bits: UInt64 = 0; var strong: Bool = false }

/// The wrapper (owned), or undefined when it has died / was never made.
nonisolated func justWrapperGet(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustWrapperSlot>) -> JustValue {
    s.pointee.bits == 0 ? .undefined : justDupped(JustValue(bits: s.pointee.bits))
}
/// First wrapper of a node (slot empty): weak.
nonisolated func justWrapperSet(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustWrapperSlot>, _ wrapper: JustValue) {
    precondition(s.pointee.bits == 0 && wrapper.isObj, "justWrapperSet: slot must be empty, wrapper an object")
    s.pointee.bits = wrapper.bits; s.pointee.strong = false
    justWeakAddValue(h, target: wrapper, holder: UnsafeMutableRawPointer(s), kind: .wrapperBackPointer)
}
nonisolated func justWrapperPromote(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustWrapperSlot>) {
    guard s.pointee.bits != 0, !s.pointee.strong else { return }
    let w = JustValue(bits: s.pointee.bits)
    justWeakRemoveValue(h, target: w, holder: UnsafeMutableRawPointer(s))
    justDup(w)
    s.pointee.strong = true
}
/// Back to weak; the wrapper may die right here (the slot is then zeroed).
nonisolated func justWrapperDemote(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustWrapperSlot>) {
    guard s.pointee.bits != 0, s.pointee.strong else { return }
    let w = JustValue(bits: s.pointee.bits)
    s.pointee.strong = false
    justWeakAddValue(h, target: w, holder: UnsafeMutableRawPointer(s), kind: .wrapperBackPointer)
    justFree(h, w)
}
nonisolated func justWrapperClear(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustWrapperSlot>) {
    guard s.pointee.bits != 0 else { return }
    let w = JustValue(bits: s.pointee.bits)
    s.pointee.bits = 0
    if s.pointee.strong { s.pointee.strong = false; justFree(h, w) }
    else { justWeakRemoveValue(h, target: w, holder: UnsafeMutableRawPointer(s)) }
}

// MARK: - Task post (MPSC)

/// `run` true: execute the task on the runtime thread. `run` false: the runtime is going away; free the payload only.
typealias JustTaskHandler = @convention(c) (UnsafeMutableRawPointer /*heap*/, UInt16 /*kind*/, UnsafeMutableRawPointer? /*payload*/, Bool /*run*/) -> Void

nonisolated struct JustTaskNode { var next: UnsafeMutablePointer<JustTaskNode>?; var kind: UInt16; var payload: UnsafeMutableRawPointer? }
nonisolated struct JustTaskQueue {
    var lock = pthread_mutex_t()
    var head: UnsafeMutablePointer<JustTaskNode>? = nil
    var tail: UnsafeMutablePointer<JustTaskNode>? = nil
    var pending: Int = 0
    var wake: (@convention(c) (UnsafeMutableRawPointer?) -> Void)? = nil
    var wakeOpaque: UnsafeMutableRawPointer? = nil
    var handlers: UnsafeMutablePointer<JustTaskHandler?>? = nil      // runtime thread only
    var handlerCap: Int = 0
    var cond = pthread_cond_t()                                       // BRG-02: signalled by every post (justLoopWait)
    var loop: UnsafeMutablePointer<JustLoopState>? = nil              // BRG-02: timers + event-loop state, made on first use
}
nonisolated func justTaskQueueCreate() -> UnsafeMutableRawPointer {
    let q = UnsafeMutablePointer<JustTaskQueue>.allocate(capacity: 1)
    q.initialize(to: JustTaskQueue())
    pthread_mutex_init(&q.pointee.lock, nil)
    pthread_cond_init(&q.pointee.cond, nil)
    return UnsafeMutableRawPointer(q)
}
@inline(__always) nonisolated func justTaskQ(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustTaskQueue> {
    h.pointee.tasks.unsafelyUnwrapped.assumingMemoryBound(to: JustTaskQueue.self)
}

/// Thread-safe: post host work from any thread; runs on the runtime thread when the embedder pumps (`drainTasks`).
/// The handler for `kind` (justSetTaskHandler) receives `payload`. FIFO per posting thread. Never touches the heap
/// but the queue; the heap must outlive every posting thread.
nonisolated func justPostTask(_ h: JustHeapPtr, kind: UInt16, payload: UnsafeMutableRawPointer?) {
    let q = justTaskQ(h)
    let n = UnsafeMutablePointer<JustTaskNode>.allocate(capacity: 1)
    n.initialize(to: JustTaskNode(next: nil, kind: kind, payload: payload))
    pthread_mutex_lock(&q.pointee.lock)
    if let t = q.pointee.tail { t.pointee.next = n } else { q.pointee.head = n }
    q.pointee.tail = n
    q.pointee.pending += 1
    let wake = q.pointee.wake, op = q.pointee.wakeOpaque
    pthread_cond_signal(&q.pointee.cond)          // BRG-02: a loop blocked in justLoopWait
    pthread_mutex_unlock(&q.pointee.lock)
    wake?(op)
}
/// Runtime thread: the handler for tasks of `kind`.
nonisolated func justSetTaskHandler(_ h: JustHeapPtr, kind: UInt16, _ fn: JustTaskHandler?) {
    let q = justTaskQ(h)
    if Int(kind) >= q.pointee.handlerCap {
        let ncap = max(Int(kind) + 1, max(8, q.pointee.handlerCap * 2))
        let n = UnsafeMutablePointer<JustTaskHandler?>.allocate(capacity: ncap)
        n.initialize(repeating: nil, count: ncap)
        if let o = q.pointee.handlers { n.update(from: o, count: q.pointee.handlerCap); o.deallocate() }
        q.pointee.handlers = n; q.pointee.handlerCap = ncap
    }
    q.pointee.handlers.unsafelyUnwrapped[Int(kind)] = fn
}
/// Called (from the posting thread, outside the lock) after every post: the embedder's "pump me" signal.
nonisolated func justSetTaskWake(_ h: JustHeapPtr, _ fn: (@convention(c) (UnsafeMutableRawPointer?) -> Void)?, opaque: UnsafeMutableRawPointer?) {
    let q = justTaskQ(h)
    pthread_mutex_lock(&q.pointee.lock)
    q.pointee.wake = fn; q.pointee.wakeOpaque = opaque
    pthread_mutex_unlock(&q.pointee.lock)
}
nonisolated func justPendingTaskCount(_ h: JustHeapPtr) -> Int {
    let q = justTaskQ(h)
    pthread_mutex_lock(&q.pointee.lock); defer { pthread_mutex_unlock(&q.pointee.lock) }
    return q.pointee.pending
}
/// Runtime thread: runs up to `max` queued tasks in post order; tasks posted meanwhile wait for the next drain (a
/// handler that reposts itself cannot starve the thread). An exception a handler leaves goes to `errorHook` like a
/// job's. A kind with no handler is dropped. Returns the number run.
@discardableResult
nonisolated func justDrainTasks(_ h: JustHeapPtr, max: Int = Int.max) -> Int {
    let q = justTaskQ(h)
    pthread_mutex_lock(&q.pointee.lock)
    var list = q.pointee.head
    q.pointee.head = nil; q.pointee.tail = nil
    pthread_mutex_unlock(&q.pointee.lock)
    var n = 0
    while let node = list {
        if n >= max {
            // Put the unrun rest back in front of anything posted since.
            var last = node
            while let nx = last.pointee.next { last = nx }
            pthread_mutex_lock(&q.pointee.lock)
            last.pointee.next = q.pointee.head
            q.pointee.head = node
            if q.pointee.tail == nil { q.pointee.tail = last }
            pthread_mutex_unlock(&q.pointee.lock)
            break
        }
        list = node.pointee.next
        let kind = node.pointee.kind, payload = node.pointee.payload
        node.deallocate()
        pthread_mutex_lock(&q.pointee.lock); q.pointee.pending -= 1; pthread_mutex_unlock(&q.pointee.lock)
        if Int(kind) < q.pointee.handlerCap, let fn = q.pointee.handlers.unsafelyUnwrapped[Int(kind)] {
            fn(UnsafeMutableRawPointer(h), kind, payload, true)
            n += 1
            if justHasException(h) {
                guard let e = justTakeCatchableException(h) else {
                    // Termination stays pending; the rest of the batch is discarded like a teardown.
                    while let r = list { list = r.pointee.next; justDiscardTask(h, q, r) }
                    break
                }
                if let hook = h.pointee.errorHook { hook(UnsafeMutableRawPointer(h), e.bits, nil) }
                justFree(h, e)
            }
        }
    }
    return n
}
nonisolated func justDiscardTask(_ h: JustHeapPtr, _ q: UnsafeMutablePointer<JustTaskQueue>, _ node: UnsafeMutablePointer<JustTaskNode>) {
    let kind = node.pointee.kind, payload = node.pointee.payload
    node.deallocate()
    pthread_mutex_lock(&q.pointee.lock); q.pointee.pending -= 1; pthread_mutex_unlock(&q.pointee.lock)
    if Int(kind) < q.pointee.handlerCap, let fn = q.pointee.handlers.unsafelyUnwrapped[Int(kind)] {
        fn(UnsafeMutableRawPointer(h), kind, payload, false)
    }
}
/// Teardown: unrun tasks are discarded through their handlers (run = false), then the queue is freed.
nonisolated func justTaskQueueDestroy(_ h: JustHeapPtr) {
    guard h.pointee.tasks != nil else { return }
    let q = justTaskQ(h)
    var list = q.pointee.head
    q.pointee.head = nil; q.pointee.tail = nil
    while let node = list { list = node.pointee.next; justDiscardTask(h, q, node) }
    q.pointee.handlers?.deallocate()
    justLoopStateDestroy(h)     // BRG-02: timers were released by justTimersTeardown; this frees the tables
    pthread_cond_destroy(&q.pointee.cond)
    pthread_mutex_destroy(&q.pointee.lock)
    q.deinitialize(count: 1); q.deallocate()
    h.pointee.tasks = nil
}
