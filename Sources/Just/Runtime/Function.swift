// Function.swift — owner after CORE-00: CORE-14. Bytecode function records and closure var refs
// (the prototype's, on the JustObject v2 words: a = code, b = var-ref array, u32 = name atom).

import Foundation

/// Closure variable cell (quickjs JSVarRef): open while its frame runs
/// (`pvalue` points into the frame's slot), detached afterwards.
nonisolated struct JustVarRef {
    var rc: Int32
    var detached: Bool
    var slot: Int32
    var pvalue: UnsafeMutablePointer<JustValue>
    var value: JustValue
    var nextOpen: UnsafeMutablePointer<JustVarRef>?
}

/// A bytecode function's code (word a).
@inline(__always) nonisolated func justFnCode(_ f: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustCode> {
    UnsafeMutablePointer<JustCode>(bitPattern: UInt(f.pointee.a)).unsafelyUnwrapped
}
/// A bytecode function's var-ref array (word b; count = code.closureVarCount).
@inline(__always) nonisolated func justFnVarRefs(_ f: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>> {
    UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>>(bitPattern: UInt(f.pointee.b)).unsafelyUnwrapped
}

@inline(__always) nonisolated func justNewVarRef(_ h: JustHeapPtr, _ slot: Int32,
                                                 _ pvalue: UnsafeMutablePointer<JustValue>) -> UnsafeMutablePointer<JustVarRef> {
    let r: UnsafeMutablePointer<JustVarRef>
    if let f = h.pointee.freeVarRefs, !h.pointee.useMalloc {
        h.pointee.freeVarRefs = f.pointee.nextOpen
        r = f
    } else {
        r = UnsafeMutableRawPointer(malloc(MemoryLayout<JustVarRef>.stride)!).bindMemory(to: JustVarRef.self, capacity: 1)
    }
    r.initialize(to: JustVarRef(rc: 1, detached: false, slot: slot, pvalue: pvalue, value: .undefined, nextOpen: nil))
    return r
}

@inline(__always) nonisolated func justReleaseVarRef(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustVarRef>) {
    r.pointee.rc &-= 1
    if r.pointee.rc == 0 {
        // An open ref is always also held by its frame's list (rc >= 1 there).
        if r.pointee.detached { justFree(h, r.pointee.value) }
        if justPoisonSized(UnsafeMutableRawPointer(r), bytes: MemoryLayout<JustVarRef>.stride) {} else if h.pointee.useMalloc { free(r) } else {
            r.pointee.nextOpen = h.pointee.freeVarRefs
            h.pointee.freeVarRefs = r
        }
    }
}

nonisolated func justAllocRefArray(_ h: JustHeapPtr, _ n: Int) -> UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>> {
    if n <= 4, !h.pointee.useMalloc, let b = h.pointee.freeRefArrays {
        h.pointee.freeRefArrays = b.load(as: UnsafeMutableRawPointer?.self)
        return b.bindMemory(to: UnsafeMutablePointer<JustVarRef>.self, capacity: 4)
    }
    return UnsafeMutableRawPointer(malloc(max(n, 4) * 8)!).bindMemory(to: UnsafeMutablePointer<JustVarRef>.self, capacity: max(n, 4))
}

@inline(__always) nonisolated func justReleaseRefArray(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>>, _ n: Int) {
    if justPoisonSized(UnsafeMutableRawPointer(a), bytes: max(n, 4) * 8) { return }     // CORE-25 (debug only)
    if n <= 4, !h.pointee.useMalloc {
        let raw = UnsafeMutableRawPointer(a)
        raw.storeBytes(of: h.pointee.freeRefArrays, as: UnsafeMutableRawPointer?.self)
        h.pointee.freeRefArrays = raw
    } else {
        free(a)
    }
}

/// A function's `prototype` (ES OrdinaryCreateFromConstructor's source), created on first read
/// (JustObjFlags.lazyPrototype: set at closure creation, cleared here; a constant at creation keeps the
/// closure path free of a JustCode load — functions without one, e.g. arrows, just clear it).
nonisolated func justMaterializePrototype(_ h: JustHeapPtr, _ fn: UnsafeMutablePointer<JustObject>) {
    guard fn.pointee.flags & JustObjFlags.lazyPrototype != 0 else { return }
    // The lazily allocated prototype belongs to the function's realm, including when
    // another window is the first to inspect the function.
    let savedRealm = h.pointee.realm
    if fn.pointee.realm != h.pointee.realmIndex, let owner = h.pointee.realms[Int(fn.pointee.realm)] {
        justEnterRealm(h, owner)
    }
    defer { if h.pointee.realm != savedRealm { justEnterRealm(h, savedRealm) } }
    justMaterializeNameLength(h, fn)                       // jsc's own-key order: length, name, prototype
    fn.pointee.flags &= ~JustObjFlags.lazyPrototype
    if justSuspendMaterializePrototype(h, fn) { return }   // CORE-20: generator functions (VM/Suspend.swift; hasPrototype off)
    guard justFnCode(fn).pointee.hasPrototype else { return }
    let proto = justNewObjectOnShape(h, h.pointee.realm.pointee.objectRoot, classID: JustClass.object.rawValue)
    fn.pointee.rc &+= 1
    justSetOwn(h, proto, JA.constructor, .obj(fn), flags: UInt8(JP.wc))   // fn <-> proto cycle, as in every engine
    justSetOwn(h, fn, JA.prototype, .obj(proto), flags: UInt8(JP.writable))
}

// MARK: Native name / length (CORE-14, HOST-01 follow-up: native functions own their `name`/`length`)

/// A native function made from a builtin table row (or `justNewNative`) has `JustObjFlags.lazyNameLength`:
/// no `name`/`length` property slots until first observed (D29). This materialises both, in JSC order
/// (`length` then `name`), as own non-writable, non-enumerable, configurable data properties, and clears
/// the flag. `length` = meta.length; `name` = the atom in `u32` (""/"[desc]" handled by the installer).
nonisolated func justMaterializeNameLength(_ h: JustHeapPtr, _ fn: UnsafeMutablePointer<JustObject>) {
    guard fn.pointee.flags & JustObjFlags.lazyNameLength != 0 else { return }
    fn.pointee.flags &= ~JustObjFlags.lazyNameLength
    if fn.pointee.classID == JustClass.bytecodeFunction.rawValue {
        // length = the expected-argument count; name = SetFunctionName's override (u32: class methods, accessors),
        // else the code's own or inferred name ("" when anonymous)
        let info = justFnCode(fn).pointee.info
        let nm = fn.pointee.u32 != 0 ? fn.pointee.u32 : info.nameAtom
        justSetOwn(h, fn, JA.length, .int(Int32(info.length)), flags: UInt8(JP.configurable))
        justSetOwn(h, fn, JA.name, nm == JA.null ? justNewStringASCII(h, "") : justAtomToValue(h, nm), flags: UInt8(JP.configurable))
        return
    }
    guard fn.pointee.classID == JustClass.nativeFunction.rawValue else { return }   // only native meta carries name/length
    let meta = justNativeMetaOf(fn)
    justSetOwn(h, fn, JA.length, .int(Int32(meta.length)), flags: UInt8(JP.configurable))
    justSetOwn(h, fn, JA.name, justAtomToValue(h, fn.pointee.u32), flags: UInt8(JP.configurable))
}

// MARK: Bound functions (ES 10.4.1)

/// A bound function's payload (word `a`): the target, the bound `this`, and the bound argument prefix.
/// All owned (+1); the class `finalize` releases them, `trace` visits them. `boundArgs` is a malloc'd run
/// of `boundCount` values right after the header (one allocation).
nonisolated struct JustBoundRecord {
    var target: JustValue
    var boundThis: JustValue
    var boundCount: Int32
    var pad: Int32
    // boundCount JustValue slots follow inline.
}
@inline(__always) nonisolated func justBoundArgs(_ r: UnsafeMutablePointer<JustBoundRecord>) -> UnsafeMutablePointer<JustValue> {
    (UnsafeMutableRawPointer(r) + MemoryLayout<JustBoundRecord>.stride).assumingMemoryBound(to: JustValue.self)
}

/// A new bound function object (ES BoundFunctionCreate), owned. `target` must be callable. `boundThis` and the
/// `n` `boundArgs` are consumed into the record. `name`/`length` are materialised lazily (BLT-03 supplies the
/// JSC-shaped "bound " name and the clamped length); the record carries no slots until then.
nonisolated func justNewBoundFunction(_ h: JustHeapPtr, target: JustValue /*consumed*/, boundThis: JustValue /*consumed*/,
                                      boundArgs: UnsafePointer<JustValue>?, _ n: Int) -> JustValue {
    let rec = justPayloadNew(h, JustBoundRecord.self, extraBytes: n * MemoryLayout<JustValue>.stride)
    rec.pointee.target = target
    rec.pointee.boundThis = boundThis
    rec.pointee.boundCount = Int32(n)
    let args = justBoundArgs(rec)
    for i in 0..<n { (args + i).initialize(to: boundArgs.unsafelyUnwrapped[i]) }
    let proto = justIntrinsicObject(h, .functionProto)
    let o = justNewObject(h, proto: proto, class: .boundFunction)
    o.pointee.a = UInt64(UInt(bitPattern: rec))
    // name/length for a bound function (JSC "bound X", clamped length) are installed by BLT-03, not lazily
    // from native meta: a bound function's `b` word is not a JustNativeMeta.
    return .obj(o)
}

@inline(__always) nonisolated func justBoundRecordOf(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustBoundRecord> {
    UnsafeMutablePointer<JustBoundRecord>(bitPattern: UInt(o.pointee.a)).unsafelyUnwrapped
}

/// Builds the full argument run (bound prefix + supplied args) and forwards to justCall / justConstruct.
/// Shared by the bound [[Call]] and [[Construct]] trampolines (ES 10.4.1.1 / 10.4.1.2).
@inline(never) nonisolated private func justBoundForward(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                         _ thisOrNewTarget: JustValue, _ argv: UnsafeMutableRawPointer,
                                                         _ argc: Int32, construct: Bool) -> UInt64 {
    let rec = justBoundRecordOf(o)
    let bn = Int(rec.pointee.boundCount)
    let extra = justArgc(argc)
    let total = bn + extra
    let buf = total == 0 ? nil : UnsafeMutablePointer<JustValue>.allocate(capacity: total)
    let ba = justBoundArgs(rec)
    for i in 0..<bn { buf.unsafelyUnwrapped[i] = ba[i] }               // borrowed: still owned by the record
    for i in 0..<extra { buf.unsafelyUnwrapped[bn + i] = justArg(argv, argc, i) }
    defer { buf?.deallocate() }
    let target = rec.pointee.target
    if construct {
        // ES 10.4.1.2: if new.target is the bound function itself, substitute the target.
        let nt = (thisOrNewTarget.isObj && thisOrNewTarget.objPtr == o) ? target : thisOrNewTarget
        return justConstruct(h, target, newTarget: nt, buf, total).bits
    }
    return justCall(h, target, rec.pointee.boundThis, buf, total).bits
}

nonisolated let justBoundCall: JustNativeFn = { hp, this, argv, argc, callee in
    justBoundForward(justHeap(hp), justCallee(callee), JustValue(bits: this), argv, argc, construct: justIsConstruct(argc))
}

nonisolated let justFinalizeBound: JustFinalizeFn = { hp, op in
    let h = hp.assumingMemoryBound(to: JustHeap.self)
    let o = op.assumingMemoryBound(to: JustObject.self)
    let rec = justBoundRecordOf(o)
    justFree(h, rec.pointee.target)
    justFree(h, rec.pointee.boundThis)
    let n = Int(rec.pointee.boundCount)
    let args = justBoundArgs(rec)
    for i in 0..<n { justFree(h, args[i]) }
    justPayloadDelete(h, rec, extraBytes: n * MemoryLayout<JustValue>.stride)
}
nonisolated let justTraceBound: JustTraceFn = { hp, op, visit, ctx in
    let o = op.assumingMemoryBound(to: JustObject.self)
    let rec = justBoundRecordOf(o)
    justVisitValue(visit, ctx, rec.pointee.target)
    justVisitValue(visit, ctx, rec.pointee.boundThis)
    let n = Int(rec.pointee.boundCount)
    let args = justBoundArgs(rec)
    for i in 0..<n { justVisitValue(visit, ctx, args[i]) }
}

/// Target of a bound function (borrowed), for BLT-03 and the inspection API.
@inline(__always) nonisolated func justBoundTarget(_ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justBoundRecordOf(o).pointee.target
}

// MARK: Lazy own-key materialisation (property paths call this before observing own keys)

/// Materialise any lazy own property of `o` that key `a` would observe: a bytecode function's `prototype`,
/// or a native/bound function's `name`/`length` (D29). Cheap guard: the two lazy flag bits.
@inline(__always) nonisolated func justMaterializeLazyKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) {
    let fl = o.pointee.flags
    if fl & JustObjFlags.lazyPrototype != 0, a == JA.prototype { justMaterializePrototype(h, o) }
    else if fl & JustObjFlags.lazyNameLength != 0, a == JA.name || a == JA.length { justMaterializeNameLength(h, o) }
}

/// Materialise all lazy own properties of `o` (before an own-key enumeration): `prototype` and `name`/`length`.
@inline(__always) nonisolated func justMaterializeAllLazy(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    if o.pointee.flags & JustObjFlags.lazyNameLength != 0 { justMaterializeNameLength(h, o) }
    if o.pointee.flags & JustObjFlags.lazyPrototype != 0 { justMaterializePrototype(h, o) }
}
