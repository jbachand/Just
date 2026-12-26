// Props.swift — JUST_PORT.md §2.12 (Core v2 contract; owner after CORE-00: CORE-06).
// Property algorithms (ES 10.1.5–10.1.10, 7.3.2–7.3.4): [[Get]] / [[Set]] / [[HasProperty]] / [[Delete]] /
// [[GetOwnProperty]] with a receiver, exotic dispatch through the class table, OrdinarySet (inherited setters and
// non-writable inherited properties refuse or redirect the write), element routing to CORE-16's justElem* API,
// Array `length` (ArraySetLength), primitive bases (GetV / PutValue), and the VM's inline-cache slow paths.
//
// Ownership: results owned, arguments borrowed, `v` of every set/define consumed (D52). Holder objects found on a
// prototype chain are borrowed from the chain; nothing touches them after a call into JS (getter, setter, exotic op).
//
// Exotic classes (D18): a non-nil op in the class's JustExoticOps REPLACES that internal method. `get` / `set` /
// `has` / `delete` / `getOwnProperty` / `defineOwnProperty` are complete methods (an exotic op that wants the
// ordinary behaviour for keys it does not own calls justOrdinaryGetOwn / Get / Set / Has / Delete). A class with
// only `getOwnProperty` gets [[Get]] / [[Set]] / [[HasProperty]] derived from it (OrdinaryGet / OrdinarySet /
// OrdinaryHasProperty call O.[[GetOwnProperty]]). The chain walk reads `shape.proto`: a class whose
// [[GetPrototypeOf]] is exotic (Proxy) must provide get/set/has itself.
//
// Accessor properties in shapes: kind = accessor, the slot holds a JustAccessor cell's pointer bits (Cell.swift).
// Lazy (kind 2) shape entries (DOM-15, D89) are made real by justPrepareOwn/justPrepareAt (LazyGlobal.swift) before
// any lookup of their key: the kind-2 traps below are unreachable unless that invariant breaks.

import Foundation

/// Descriptor exchanged with define/getOwn. Values owned when produced by justGetOwn, borrowed when passed to justDefine.
nonisolated struct JustPropDesc {
    var value: JustValue = .undefined
    var getter: JustValue = .undefined
    var setter: JustValue = .undefined
    var flags: UInt32 = 0 /* JP.* incl. has* bits */
}
nonisolated struct JustKeyFilter: OptionSet {
    let rawValue: UInt8
    static let strings = JustKeyFilter(rawValue: 1 << 0)
    static let symbols = JustKeyFilter(rawValue: 1 << 1)
    static let enumerableOnly = JustKeyFilter(rawValue: 1 << 2)
    static let includePrivate = JustKeyFilter(rawValue: 1 << 3)
}

// MARK: - Helpers

/// Object flags that defer own keys (materialised before any own-key observation): lazy `prototype`,
/// lazy `name`/`length` (D29), lazy IDL members (D89, the class's `reify`).
nonisolated private let justLazyOwnMask: UInt8 = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending

/// Materialise whatever lazy own property key `a` of `o` would observe. One flag-byte test when nothing is lazy.
@inline(__always) nonisolated func justPrepareOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) {
    if o.pointee.flags & justLazyOwnMask != 0 { justPrepareOwnSlow(h, o, a, walk: false) }
}
/// The same for level `cur` of a chain walk that started at `origin`: a prototype passed through reifies only for
/// one of its own members (§9c rule 2, LazyGlobal.swift). Same single flag test on the fast path.
@inline(__always) nonisolated func justPrepareAt(_ h: JustHeapPtr, _ cur: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                                 _ origin: UnsafeMutablePointer<JustObject>) {
    if cur.pointee.flags & justLazyOwnMask != 0 { justPrepareOwnSlow(h, cur, a, walk: cur != origin) }
}
@inline(never) nonisolated private func justPrepareOwnSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, walk: Bool) {
    if o.pointee.flags & JustObjFlags.membersPending != 0 { justLazyPrepareSlow(h, o, a, walk: walk) }   // DOM-15
    justMaterializeLazyKey(h, o, a)
}

/// Classes whose index keys live in CORE-16 elements (array = 1, arguments = 2, mappedArguments = 3).
@inline(__always) nonisolated func justHasElements(_ cid: UInt16) -> Bool { cid &- 1 < 3 }

/// The array index of key `a` for an elements object: a tagged index atom, or (cold) the string atom of an index in
/// [2^31 - 1, 2^32 - 2], which is a string atom (justIndexAtom) but an element of an Array.
@inline(__always) nonisolated func justElemIndexOf(_ h: JustHeapPtr, _ a: JustAtom) -> UInt32? {
    if justAtomIsIndex(a) { return justAtomIndex(a) }
    return justBigIndexAtom(h, a)
}
@inline(never) nonisolated private func justBigIndexAtom(_ h: JustHeapPtr, _ a: JustAtom) -> UInt32? {
    Unmanaged<JustAtomTable>.fromOpaque(h.pointee.atoms)._withUnsafeGuaranteedRef { t -> UInt32? in
        guard let e = t.entry(a), e.pointee.kind == 0, e.pointee.len == 10,
              e.pointee.flags & JustAtomFlags.wide == 0, let c = e.pointee.chars else { return nil }
        let p = c.assumingMemoryBound(to: UInt8.self)
        guard p[0] >= 0x31 && p[0] <= 0x39 else { return nil }      // canonical: no leading zero
        var x: UInt64 = 0
        for k in 0..<10 { let d = p[k]; guard d >= 0x30 && d <= 0x39 else { return nil }; x = x * 10 + UInt64(d - 0x30) }
        return x >= 0x7FFF_FFFF && x <= 0xFFFF_FFFE ? UInt32(x) : nil
    }
}

/// The accessor cell an accessor-kind slot holds.
@inline(__always) nonisolated func justAccessorCell(_ slot: JustValue) -> UnsafeMutablePointer<JustAccessor> {
    UnsafeMutablePointer<JustAccessor>(bitPattern: UInt(slot.bits)).unsafelyUnwrapped
}
/// A new accessor cell (rc 1) owning `getter` and `setter` (consumed); its bits go in an accessor-kind slot.
nonisolated func justNewAccessorCell(_ h: JustHeapPtr, getter: JustValue, setter: JustValue) -> JustValue {
    let c = justAlloc(h, bytes: MemoryLayout<JustAccessor>.stride).bindMemory(to: JustAccessor.self, capacity: 1)
    c.initialize(to: JustAccessor(rc: 1, pad: 0, getter: getter, setter: setter))
    return JustValue(bits: UInt64(UInt(bitPattern: c)))
}
/// Drops one reference to an accessor cell (the slot or entry that held it is going away).
nonisolated func justReleaseAccessorCell(_ h: JustHeapPtr, _ slot: JustValue) {
    let c = justAccessorCell(slot)
    c.pointee.rc &-= 1
    if c.pointee.rc == 0 {
        let g = c.pointee.getter, s = c.pointee.setter
        justDealloc(h, UnsafeMutableRawPointer(c), bytes: MemoryLayout<JustAccessor>.stride)
        justFree(h, g); justFree(h, s)
    }
}

/// Call getter `g` (borrowed; undefined → undefined) with this = `receiver`. Held across the call: the getter may
/// redefine the property that owns it.
nonisolated private func justCallGetter(_ h: JustHeapPtr, _ g: JustValue, _ receiver: JustValue) -> JustValue {
    if g.isUndefined { return .undefined }
    justDup(g)
    let r = justCall(h, g, receiver, nil, 0)
    justFree(h, g)
    return r
}
/// Call setter `s` (borrowed, not undefined) with this = `receiver` and the argument `v` (consumed). 1 / -1.
nonisolated private func justCallSetter(_ h: JustHeapPtr, _ s: JustValue, _ receiver: JustValue, _ v: JustValue) -> Int32 {
    justDup(s)
    var arg = v
    let r = withUnsafePointer(to: &arg) { justCall(h, s, receiver, $0, 1) }
    justFree(h, s); justFree(h, v)
    if r.isException { return -1 }
    justFree(h, r)
    return 1
}

/// A refused write: frees `v`; TypeError (JSC "Attempted to assign to readonly property.") under throwFlag.
@inline(never) nonisolated private func justSetFail(_ h: JustHeapPtr, _ v: JustValue, _ flags: UInt32, _ m: JustMsg = .readOnlyProperty) -> Int32 {
    justFree(h, v)
    if flags & JP.throwFlag != 0 { _ = justThrow(h, justMsgType(m), m); return -1 }
    return 0
}
/// The result of an exotic op that refuses (0) under throwFlag without throwing itself.
@inline(__always) nonisolated func justExoticResult(_ h: JustHeapPtr, _ r: Int32, _ flags: UInt32, _ m: JustMsg) -> Int32 {
    if r == 0 && flags & JP.throwFlag != 0 {
        if !justHasException(h) { _ = justThrow(h, justMsgType(m), m) }
        return -1
    }
    return r
}
@inline(__always) nonisolated func justIsAccessorDesc(_ d: UnsafePointer<JustPropDesc>) -> Bool {
    d.pointee.flags & (JP.hasGet | JP.hasSet) != 0
}
/// [[Get]]'s answer from an own descriptor (consumed): the value, or the getter called with `receiver`.
nonisolated private func justValueFromDesc(_ h: JustHeapPtr, _ d: UnsafeMutablePointer<JustPropDesc>, _ receiver: JustValue) -> JustValue {
    if justIsAccessorDesc(d) {
        let r = justCallGetter(h, d.pointee.getter, receiver)
        justFreePropDesc(h, d)
        return r
    }
    let v = d.pointee.value
    d.pointee.value = .undefined
    justFreePropDesc(h, d)
    return v
}
@inline(__always) nonisolated private func justExoticGetOwn(
    _ op: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom, UnsafeMutableRawPointer?) -> Int32,
    _ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ out: UnsafeMutablePointer<JustPropDesc>?) -> Int32 {
    op(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), a, out.map { UnsafeMutableRawPointer($0) })
}

// MARK: - [[GetOwnProperty]]

/// OrdinaryGetOwnProperty (ES 10.1.5.1) plus the element / Array `length` own keys. `out` (optional) gets an owned
/// descriptor. 1 found, 0 absent. For exotic ops that answer their special keys and defer the rest.
nonisolated func justOrdinaryGetOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                    _ out: UnsafeMutablePointer<JustPropDesc>?) -> Int32 {
    justPrepareOwn(h, o, a)
    let cid = o.pointee.classID
    if justHasElements(cid), let i = justElemIndexOf(h, a) { return justElemGetOwn(h, o, i, out) }
    if cid == JustClass.array.rawValue && a == JA.length {
        if let out {
            let w: UInt32 = justElemLengthReadOnly(o) ? 0 : JP.writable
            out.pointee = JustPropDesc(value: justNumberFromUInt32(o.pointee.u32), getter: .undefined, setter: .undefined,
                                       flags: w | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
        }
        return 1
    }
    let s = o.pointee.shape
    let i = justShapeFind(s, a)
    if i < 0 { return 0 }
    guard let out else { return 1 }
    let f = UInt32(justShapePropFlags(s, i))
    let slot = justSlot(o, Int(i)).pointee
    switch f & JP.kindMask {
    case JP.kindData:
        out.pointee = JustPropDesc(value: justDupped(slot), getter: .undefined, setter: .undefined,
                                   flags: (f & JP.cwe) | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
    case JP.kindAccessor:
        let c = justAccessorCell(slot)
        out.pointee = JustPropDesc(value: .undefined, getter: justDupped(c.pointee.getter), setter: justDupped(c.pointee.setter),
                                   flags: (f & (JP.configurable | JP.enumerable)) | JP.hasConfigurable | JP.hasEnumerable | JP.hasGet | JP.hasSet)
    default:
        justUnimplemented("DOM-15", "lazy (kind 2) property descriptor")
    }
    return 1
}

nonisolated func justGetOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ out: UnsafeMutablePointer<JustPropDesc>?) -> Int32 {
    if let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let go = ex.pointee.getOwnProperty {
        return justExoticGetOwn(go, h, o, a, out)
    }
    return justOrdinaryGetOwn(h, o, a, out)
}
nonisolated func justHasOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int32 {
    justGetOwn(h, o, a, nil)
}

// MARK: - [[Get]]

/// OrdinaryGet (ES 10.1.8.1) walking from `o`; `skipFirst` = do not dispatch `o`'s own exotic ops (justOrdinaryGet).
nonisolated private func justGetFrom(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                     _ receiver: JustValue, skipFirst: Bool) -> JustValue {
    var cur = o
    var skip = skipFirst
    while true {
        let cid = cur.pointee.classID
        if !skip, let ex = h.pointee.classes[Int(cid)].exotic {
            if let g = ex.pointee.get { return JustValue(bits: g(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(cur), a, receiver.bits)) }
            if let go = ex.pointee.getOwnProperty {
                var d = JustPropDesc()
                let r = justExoticGetOwn(go, h, cur, a, &d)
                if r < 0 { return .exception }
                if r > 0 { return justValueFromDesc(h, &d, receiver) }
                guard let p = cur.pointee.shape.pointee.proto else {
                    if justPropertyMissTrace, receiver.isObj { justDebugPropertyMiss(h, receiver.objPtr, a) }
                    return .undefined
                }
                cur = p
                continue
            }
        }
        skip = false
        justPrepareAt(h, cur, a, o)
        if justHasElements(cid), let i = justElemIndexOf(h, a) {
            if receiver.bits == JustValue.obj(cur).bits {
                let v = justElemGetOwnValue(h, cur, i)          // data, mapped variable, or the getter's result
                if !v.isUninitialized { return v }
            } else {
                var d = JustPropDesc()
                if justElemGetOwn(h, cur, i, &d) == 1 { return justValueFromDesc(h, &d, receiver) }
            }
        } else if cid == JustClass.array.rawValue && a == JA.length {
            return justNumberFromUInt32(cur.pointee.u32)
        } else {
            let s = cur.pointee.shape
            let i = justShapeFind(s, a)
            if i >= 0 {
                let slot = justSlot(cur, Int(i)).pointee
                let k = UInt32(justShapePropFlags(s, i)) & JP.kindMask
                if k == JP.kindData { return justDupped(slot) }
                if k == JP.kindAccessor { return justCallGetter(h, justAccessorCell(slot).pointee.getter, receiver) }
                justUnimplemented("DOM-15", "lazy (kind 2) property read")
            }
        }
        guard let p = cur.pointee.shape.pointee.proto else {
            if justPropertyMissTrace, receiver.isObj { justDebugPropertyMiss(h, receiver.objPtr, a) }
            return .undefined
        }
        cur = p
    }
}

// Returns: JustValue owned (or .exception). Int32: 1 true/ok, 0 false (sloppy failure), -1 exception.
nonisolated func justGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue {
    justGetFrom(h, o, a, .obj(o), skipFirst: false)
}
nonisolated func justGetWithReceiver(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, receiver: JustValue) -> JustValue {
    justGetFrom(h, o, a, receiver, skipFirst: false)
}
/// OrdinaryGet on `o` itself (its own exotic ops not consulted; prototypes are). For exotic ops.
nonisolated func justOrdinaryGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, receiver: JustValue) -> JustValue {
    justGetFrom(h, o, a, receiver, skipFirst: true)
}

/// The prototype that answers property reads on primitive `v` (borrowed), nil when its family is not installed.
@inline(__always) nonisolated private func justPrimitiveProto(_ h: JustHeapPtr, _ v: JustValue) -> UnsafeMutablePointer<JustObject>? {
    let slot: JustIntrinsic
    if v.isString { slot = .stringProto }
    else if v.isNumber { slot = .numberProto }
    else if v.isBool { slot = .booleanProto }
    else if v.isSymbol { slot = .symbolProto }
    else if v.isBigInt { slot = .bigintProto }
    else { return nil }
    return justIntrinsicObject(h, slot)
}

/// primitive receivers via their prototype
nonisolated func justGetV(_ h: JustHeapPtr, _ v: JustValue, _ a: JustAtom) -> JustValue {
    if v.isObj { return justGetFrom(h, v.objPtr, a, v, skipFirst: false) }
    if v.isUndefinedOrNull { return justThrowNotAnObject(h, v) }
    if v.isString {
        // The String exotic own keys of the wrapper ToObject would make (ES 10.4.3.5): `length` and the indices.
        if a == JA.length { return .int(Int32(justStringLength(v))) }
        if justAtomIsIndex(a) {
            let i = Int(justAtomIndex(a))
            if i < justStringLength(v) { return justCharString(h, justStringUnits(h, v)[i]) }
        } else if let sp = justIntrinsicObject(h, .stringProto), sp.pointee.flags & justLazyOwnMask == 0 {
            // PERF-STRING-METHODS: a named key (`s.charCodeAt`, `s.trim`) that is an own data property of
            // %String.prototype% is read straight off its shape. The String exotic hooks of the prototype only
            // answer `length` and index keys (both handled above), so this is what the generic walk returns;
            // accessors, absent keys (Object.prototype, getters) and a lazy prototype take that walk.
            let s = sp.pointee.shape
            let i = justShapeFind(s, a)
            if i >= 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData {
                return justDupped(justSlot(sp, Int(i)).pointee)
            }
        }
    }
    guard let p = justPrimitiveProto(h, v) else { return .undefined }
    return justGetFrom(h, p, a, v, skipFirst: false)
}
nonisolated func justGetIndex(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let c = o.pointee.classID
    if c == JustClass.array.rawValue || c == JustClass.arguments.rawValue {
        let f = justElemFastGet(o, i)
        if !f.isUninitialized { return justDupped(f) }
    }
    return justGetFrom(h, o, justIndexAtom(h, i), .obj(o), skipFirst: false)
}
/// undefined/null → undefined; non-callable → TypeError
nonisolated func justGetMethod(_ h: JustHeapPtr, _ v: JustValue, _ a: JustAtom) -> JustValue {
    let f = justGetV(h, v, a)
    if f.isException || f.isUndefinedOrNull { return f.isException ? f : .undefined }
    if !justIsCallable(h, f) { justFree(h, f); return justThrow(h, .typeError, .notAFunction) }
    return f
}

// MARK: - [[Set]]

/// ArraySetLength's conversions (ES 10.4.2.4 steps 3–5: ToUint32 and ToNumber of the value, RangeError when they
/// disagree), then the length change on `o`. `v` consumed. The RangeError is thrown whatever `flags` say.
nonisolated private func justArraySetLengthValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue,
                                                 _ flags: UInt32) -> Int32 {
    var newLen: UInt32
    if v.isInt {
        guard v.int32 >= 0 else { _ = justThrow(h, .rangeError, .invalidArrayLength); return -1 }
        newLen = UInt32(v.int32)
    } else if v.isDouble {
        let d = v.dbl
        guard d >= 0, d <= 4294967295, d == d.rounded(.towardZero) else { _ = justThrow(h, .rangeError, .invalidArrayLength); return -1 }
        newLen = UInt32(d)
    } else {
        guard let u = justToUint32(h, v) else { justFree(h, v); return -1 }
        guard let n = justToNumber(h, v) else { justFree(h, v); return -1 }
        justFree(h, v)
        guard Double(u) == n else { _ = justThrow(h, .rangeError, .invalidArrayLength); return -1 }
        newLen = u
    }
    return justArraySetLength(h, o, newLen, flags: flags)
}

/// OrdinarySetWithOwnDescriptor from a descriptor (consumed) found on the chain (exotic getOwnProperty or an element
/// seen through a foreign receiver).
nonisolated func justSetWithDesc(_ h: JustHeapPtr, _ d: UnsafeMutablePointer<JustPropDesc>, _ a: JustAtom, _ v: JustValue,
                                         _ receiver: JustValue, _ flags: UInt32) -> Int32 {
    if justIsAccessorDesc(d) {
        let s = d.pointee.setter
        if s.isUndefined { justFreePropDesc(h, d); return justSetFail(h, v, flags) }
        let r = justCallSetter(h, s, receiver, v)          // holds its own count on s
        justFreePropDesc(h, d)
        return r
    }
    let w = d.pointee.flags & JP.writable != 0
    justFreePropDesc(h, d)
    if !w { return justSetFail(h, v, flags) }
    return justSetOnReceiver(h, a, v, receiver, flags, knownAbsent: false)
}

/// OrdinarySetWithOwnDescriptor steps 2.b–2.e: the chain answered "writable data" (or nothing). Writes `v`
/// (consumed) as an own data property of `receiver`. `knownAbsent`: the walk started at the receiver and it has no
/// own `a`.
@inline(never) nonisolated private func justSetOnReceiver(_ h: JustHeapPtr, _ a: JustAtom, _ v: JustValue, _ receiver: JustValue,
                                                          _ flags: UInt32, knownAbsent: Bool) -> Int32 {
    guard receiver.isObj else { return justSetFail(h, v, flags) }
    let r = receiver.objPtr
    if !knownAbsent {
        var d = JustPropDesc()
        let e = justGetOwn(h, r, a, &d)
        if e < 0 { justFree(h, v); return -1 }
        if e > 0 {
            let refuse = justIsAccessorDesc(&d) || d.flags & JP.writable == 0
            justFreePropDesc(h, &d)
            if refuse { return justSetFail(h, v, flags) }
            return justReplaceOwnValue(h, r, a, v, flags)
        }
    }
    return justCreateDataProperty(h, r, a, v, flags)
}

/// Receiver.[[DefineOwnProperty]](a, { [[Value]]: v }) over an existing writable data property. `v` consumed.
nonisolated private func justReplaceOwnValue(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                             _ v: JustValue, _ flags: UInt32) -> Int32 {
    let cid = r.pointee.classID
    if let ex = h.pointee.classes[Int(cid)].exotic, let def = ex.pointee.defineOwnProperty {
        var d = JustPropDesc(value: v, getter: .undefined, setter: .undefined, flags: JP.hasValue)
        let res = withUnsafePointer(to: &d) { def(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(r), a, UnsafeRawPointer($0), flags) }
        justFree(h, v)
        return justExoticResult(h, res, flags, .readOnlyProperty)
    }
    if justHasElements(cid), let i = justElemIndexOf(h, a) { return justElemSetOwn(h, r, i, v, flags: flags) }
    if cid == JustClass.array.rawValue && a == JA.length { return justArraySetLengthValue(h, r, v, flags) }
    let i = justShapeFind(r.pointee.shape, a)
    if i < 0 { return justCreateDataProperty(h, r, a, v, flags) }     // an exotic getOwn on the way removed it
    let p = justSlot(r, Int(i))
    let old = p.pointee; p.pointee = v; justFree(h, old)
    return 1
}

/// CreateDataProperty(r, a, v) for an absent key (OrdinarySet step 2.e). `v` consumed. Refusals: an element add
/// says "Attempted to assign to readonly property." (JSC), a non-extensible ordinary object "Attempting to define
/// property on object that is not extensible."
nonisolated private func justCreateDataProperty(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                                _ v: JustValue, _ flags: UInt32) -> Int32 {
    let cid = r.pointee.classID
    if let ex = h.pointee.classes[Int(cid)].exotic, let def = ex.pointee.defineOwnProperty {
        var d = JustPropDesc(value: v, getter: .undefined, setter: .undefined,
                             flags: JP.cwe | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
        let res = withUnsafePointer(to: &d) { def(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(r), a, UnsafeRawPointer($0), flags) }
        justFree(h, v)
        return justExoticResult(h, res, flags, .readOnlyProperty)
    }
    if justHasElements(cid), let i = justElemIndexOf(h, a) { return justElemSetOwn(h, r, i, v, flags: flags) }
    justMaterializeAllLazy(h, r)
    if r.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible != 0 { return justSetFail(h, v, flags, .notExtensible) }
    justShapeAddOwn(h, r, a, UInt8(JP.cwe), v)
    return 1
}

/// [[Set]] (OrdinarySet, ES 10.1.9) walking from `o`. `skipFirst` = do not dispatch `o`'s own exotic ops.
nonisolated private func justSetFrom(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ v: JustValue,
                                     _ receiver: JustValue, _ flags: UInt32, skipFirst: Bool) -> Int32 {
    var cur = o
    var skip = skipFirst
    let rb = receiver.bits
    if receiver.isObj { justGuardCheck(h, receiver.objPtr, a) }
    while true {
        let cid = cur.pointee.classID
        if !skip, let ex = h.pointee.classes[Int(cid)].exotic {
            if let st = ex.pointee.set {
                let r = st(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(cur), a, v.bits, rb, flags)
                return justExoticResult(h, r, flags, .readOnlyProperty)
            }
            if let go = ex.pointee.getOwnProperty {
                var d = JustPropDesc()
                let r = justExoticGetOwn(go, h, cur, a, &d)
                if r < 0 { justFree(h, v); return -1 }
                if r > 0 { return justSetWithDesc(h, &d, a, v, receiver, flags) }
                guard let p = cur.pointee.shape.pointee.proto else { break }
                cur = p
                continue
            }
        }
        skip = false
        justPrepareAt(h, cur, a, o)
        let isRecv = rb == JustValue.obj(cur).bits
        if justHasElements(cid), let i = justElemIndexOf(h, a) {
            if isRecv {
                if cid != JustClass.mappedArguments.rawValue && justElemFastSet(h, cur, i, v) { return 1 }
                if justElemHasOwn(cur, i) { return justElemSetOwn(h, cur, i, v, flags: flags) }   // writable / setter / read-only
            } else {
                var d = JustPropDesc()
                if justElemGetOwn(h, cur, i, &d) == 1 { return justSetWithDesc(h, &d, a, v, receiver, flags) }
            }
        } else if cid == JustClass.array.rawValue && a == JA.length {
            if justElemLengthReadOnly(cur) { return justSetFail(h, v, flags, .arrayLengthNotWritable) }   // JSC text
            if isRecv { return justArraySetLengthValue(h, cur, v, flags) }
            return justSetOnReceiver(h, a, v, receiver, flags, knownAbsent: false)
        } else {
            let s = cur.pointee.shape
            let i = justShapeFind(s, a)
            if i >= 0 {
                let f = UInt32(justShapePropFlags(s, i))
                let k = f & JP.kindMask
                if k == JP.kindData {
                    if f & JP.writable == 0 { return justSetFail(h, v, flags) }
                    if isRecv {
                        let p = justSlot(cur, Int(i))
                        let old = p.pointee; p.pointee = v; justFree(h, old)
                        return 1
                    }
                    return justSetOnReceiver(h, a, v, receiver, flags, knownAbsent: false)
                }
                if k == JP.kindAccessor {
                    let st = justAccessorCell(justSlot(cur, Int(i)).pointee).pointee.setter
                    if st.isUndefined { return justSetFail(h, v, flags) }
                    return justCallSetter(h, st, receiver, v)
                }
                justUnimplemented("DOM-15", "lazy (kind 2) property write")
            }
        }
        guard let p = cur.pointee.shape.pointee.proto else { break }
        cur = p
    }
    // Nothing on the chain: a new own data property of the receiver.
    return justSetOnReceiver(h, a, v, receiver, flags, knownAbsent: rb == JustValue.obj(o).bits && !skipFirst)
}

nonisolated func justSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ v: JustValue /*consumed*/,
                         flags: UInt32 = JP.throwFlag) -> Int32 {
    justSetFrom(h, o, a, v, .obj(o), flags, skipFirst: false)
}
nonisolated func justSetWithReceiver(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ v: JustValue,
                                     receiver: JustValue, flags: UInt32) -> Int32 {
    justSetFrom(h, o, a, v, receiver, flags, skipFirst: false)
}
/// OrdinarySet on `o` itself (its own exotic ops not consulted; prototypes' are). `v` consumed. For exotic ops.
nonisolated func justOrdinarySet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ v: JustValue,
                                 receiver: JustValue, flags: UInt32) -> Int32 {
    justSetFrom(h, o, a, v, receiver, flags, skipFirst: true)
}
/// PutValue on any base (ES 6.2.5.6): an object's [[Set]]; a primitive's prototype chain with the primitive as the
/// receiver (an inherited setter runs; anything else is a refusal); null/undefined throw "… is not an object"
/// whatever `flags` say. `v` consumed.
nonisolated func justSetV(_ h: JustHeapPtr, _ base: JustValue, _ a: JustAtom, _ v: JustValue, flags: UInt32 = JP.throwFlag) -> Int32 {
    if base.isObj { return justSetFrom(h, base.objPtr, a, v, base, flags, skipFirst: false) }
    if base.isUndefinedOrNull { justFree(h, v); _ = justThrowNotAnObject(h, base); return -1 }
    if base.isString && (a == JA.length || (justAtomIsIndex(a) && Int(justAtomIndex(a)) < justStringLength(base))) {
        return justSetFail(h, v, flags)                    // the String wrapper's read-only own keys
    }
    guard let p = justPrimitiveProto(h, base) else { return justSetFail(h, v, flags) }
    return justSetFrom(h, p, a, v, base, flags, skipFirst: false)
}
nonisolated func justSetIndex(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32, _ v: JustValue /*consumed*/,
                              flags: UInt32 = JP.throwFlag) -> Int32 {
    let c = o.pointee.classID
    if c == JustClass.array.rawValue || c == JustClass.arguments.rawValue {
        if justElemFastSet(h, o, i, v) { return 1 }        // an existing own dense element: writable data by construction
    }
    return justSetFrom(h, o, justIndexAtom(h, i), v, .obj(o), flags, skipFirst: false)
}

// MARK: - Guarded holders (MISC-02)

/// A write, define or delete of `a` on `o` is about to happen: when `o`'s shape is `guarded` (a protector holder,
/// `justObjectGuard`) the protectors that depend on it are told. One load + test; the work is out of line.
@inline(__always) nonisolated func justGuardCheck(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) {
    if o.pointee.shape.pointee.flags & JustShapeFlags.guarded != 0 { justGuardedWrite(h, o, a) }
}

// MARK: - [[HasProperty]]

nonisolated private func justHasFrom(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, skipFirst: Bool) -> Int32 {
    var cur = o
    var skip = skipFirst
    while true {
        let cid = cur.pointee.classID
        if !skip, let ex = h.pointee.classes[Int(cid)].exotic {
            if let hs = ex.pointee.has { return hs(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(cur), a) }
            if let go = ex.pointee.getOwnProperty {
                let r = justExoticGetOwn(go, h, cur, a, nil)
                if r != 0 { return r }
                guard let p = cur.pointee.shape.pointee.proto else { return 0 }
                cur = p
                continue
            }
        }
        skip = false
        justPrepareAt(h, cur, a, o)
        if justHasElements(cid), let i = justElemIndexOf(h, a) {
            if justElemHasOwn(cur, i) { return 1 }
        } else if cid == JustClass.array.rawValue && a == JA.length {
            return 1
        } else if justShapeFind(cur.pointee.shape, a) >= 0 {
            return 1
        }
        guard let p = cur.pointee.shape.pointee.proto else { return 0 }
        cur = p
    }
}
nonisolated func justHas(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int32 {
    justHasFrom(h, o, a, skipFirst: false)
}
/// OrdinaryHasProperty on `o` itself (its own exotic ops not consulted). For exotic ops.
nonisolated func justOrdinaryHas(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int32 {
    justHasFrom(h, o, a, skipFirst: true)
}

// MARK: - [[Delete]]

/// OrdinaryDelete (ES 10.1.10.1) plus elements and Array `length`. 1 deleted or absent, 0 non-configurable
/// (TypeError "Unable to delete property." with throwFlag, then -1).
nonisolated func justOrdinaryDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, flags: UInt32 = 0) -> Int32 {
    justPrepareOwn(h, o, a)
    justGuardCheck(h, o, a)
    let cid = o.pointee.classID
    if justHasElements(cid), let i = justElemIndexOf(h, a) { return justElemDelete(h, o, i, flags: flags) }
    func refuse() -> Int32 {
        if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .deleteFailed); return -1 }
        return 0
    }
    if cid == JustClass.array.rawValue && a == JA.length { return refuse() }
    let s = o.pointee.shape
    let i = justShapeFind(s, a)
    if i < 0 { return 1 }
    let f = UInt32(justShapePropFlags(s, i))
    if f & JP.configurable == 0 { return refuse() }
    if f & JP.kindMask == JP.kindAccessor {
        let p = justSlot(o, Int(i))
        let cell = p.pointee
        p.pointee = .undefined                                // justShapeDelete frees the slot as a value
        justReleaseAccessorCell(h, cell)
    }
    justShapeDelete(h, o, index: i)
    return 1
}
nonisolated func justDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, flags: UInt32 = 0) -> Int32 {
    if let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let del = ex.pointee.delete {
        return justExoticResult(h, del(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), a), flags, .deleteFailed)
    }
    return justOrdinaryDelete(h, o, a, flags: flags)
}

// MARK: - Define (the CORE-06 parts; ValidateAndApplyPropertyDescriptor is CORE-07's)

// justDefine (ValidateAndApplyPropertyDescriptor) is in ObjectOps.swift (CORE-07).
/// Data property, value consumed. Builtins/compiler fast path: on a fresh key of an ordinary extensible object it is an add-transition.
nonisolated func justDefineValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ v: JustValue, flags: UInt32) -> Int32 {
    let cid = o.pointee.classID
    let dflags = (flags & JP.cwe) | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue
    if let ex = h.pointee.classes[Int(cid)].exotic, let def = ex.pointee.defineOwnProperty {
        var d = JustPropDesc(value: v, getter: .undefined, setter: .undefined, flags: dflags)
        let r = withUnsafePointer(to: &d) { def(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), a, UnsafeRawPointer($0), flags) }
        justFree(h, v)
        return justExoticResult(h, r, flags, .notExtensible)
    }
    justPrepareOwn(h, o, a)
    justGuardCheck(h, o, a)
    if justHasElements(cid), let i = justElemIndexOf(h, a) {
        var d = JustPropDesc(value: v, getter: .undefined, setter: .undefined, flags: dflags)
        let r = withUnsafePointer(to: &d) { justElemDefine(h, o, i, $0, flags: flags) }
        justFree(h, v)
        return r
    }
    let s = o.pointee.shape
    let i = justShapeFind(s, a)
    let isLength = cid == JustClass.array.rawValue && a == JA.length          // virtual: never a shape entry
    if i < 0 && !isLength && s.pointee.flags & JustShapeFlags.nonExtensible == 0 {
        justShapeAddOwn(h, o, a, UInt8(truncatingIfNeeded: flags & 0x3F), v)
        return 1
    }
    if i >= 0 && UInt32(justShapePropFlags(s, i)) == flags & 0x3F && !isLength && flags & JP.wc != 0 {   // frozen-like (neither): SameValue check below
        let p = justSlot(o, Int(i)); let old = p.pointee; p.pointee = v; justFree(h, old)
        return 1
    }
    // Redefinition, Array `length`, non-extensible: the full algorithm (descriptor values borrowed).
    var d = JustPropDesc(value: v, getter: .undefined, setter: .undefined, flags: dflags)
    let r = withUnsafePointer(to: &d) { justOrdinaryDefine(h, o, a, $0, flags: flags) }
    justFree(h, v)
    return r
}
/// Accessor property; getter/setter consumed (undefined = absent). CORE-06 covers a fresh key (shape add of an
/// accessor cell, or an element via justElemDefine) and exotic defineOwnProperty; redefinition is CORE-07's.
nonisolated func justDefineAccessor(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                    getter: JustValue /*consumed*/, setter: JustValue /*consumed*/, flags: UInt32) -> Int32 {
    let cid = o.pointee.classID
    let dflags = (flags & (JP.configurable | JP.enumerable)) | JP.hasConfigurable | JP.hasEnumerable | JP.hasGet | JP.hasSet
    if let ex = h.pointee.classes[Int(cid)].exotic, let def = ex.pointee.defineOwnProperty {
        var d = JustPropDesc(value: .undefined, getter: getter, setter: setter, flags: dflags)
        let r = withUnsafePointer(to: &d) { def(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), a, UnsafeRawPointer($0), flags) }
        justFree(h, getter); justFree(h, setter)
        return justExoticResult(h, r, flags, .notExtensible)
    }
    justPrepareOwn(h, o, a)
    justGuardCheck(h, o, a)
    if justHasElements(cid), let i = justElemIndexOf(h, a) {
        var d = JustPropDesc(value: .undefined, getter: getter, setter: setter, flags: dflags)
        let r = withUnsafePointer(to: &d) { justElemDefine(h, o, i, $0, flags: flags) }
        justFree(h, getter); justFree(h, setter)
        return r
    }
    let s = o.pointee.shape
    if !(cid == JustClass.array.rawValue && a == JA.length) && justShapeFind(s, a) < 0
        && s.pointee.flags & JustShapeFlags.nonExtensible == 0 {
        let cell = justNewAccessorCell(h, getter: getter, setter: setter)
        justShapeAddOwn(h, o, a, UInt8(JP.kindAccessor | (flags & (JP.configurable | JP.enumerable))), cell)
        return 1
    }
    var d = JustPropDesc(value: .undefined, getter: getter, setter: setter, flags: dflags)
    let r = withUnsafePointer(to: &d) { justOrdinaryDefine(h, o, a, $0, flags: flags) }
    justFree(h, getter); justFree(h, setter)
    return r
}

// MARK: The VM's inline-cache slow paths
//
// The VM reaches these through VM/Accessors.swift (CORE-17), which publishes h.vmSP / h.vmFP first, so getters,
// setters and exotic ops run JS here: an accessor hit goes to justVMGetterHit / justVMSetterHit (accessor IC fill +
// call), an exotic object on the way to the full [[Get]] / [[Set]] from that object with the original receiver.
// Elements and Array `length`, lazy own keys at every level, inherited read-only data and non-extensible receivers
// are the full algorithm; `flags` carries JP.throwFlag in strict code (refusals throw the JSC texts).

/// [[Get]] for the VM: own, then the prototype chain. Fills `ic` for an own data hit or a data hit one prototype up
/// (never for accessors, elements, Array length, dictionary shapes or exotic receivers). Returns an owned value.
@inline(never) nonisolated func justGetFieldSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                 _ ic: UnsafeMutablePointer<JustIC>) -> JustValue {
    var cur = o
    var depth = 0
    while true {
        let cid = cur.pointee.classID
        if let ex = h.pointee.classes[Int(cid)].exotic, ex.pointee.get != nil || ex.pointee.getOwnProperty != nil {
            return justGetWithReceiver(h, cur, atom, receiver: .obj(o))
        }
        justPrepareAt(h, cur, atom, o)
        if justHasElements(cid), let i = justElemIndexOf(h, atom) {
            var d = JustPropDesc()
            if justElemGetOwn(h, cur, i, &d) == 1 { return justValueFromDesc(h, &d, .obj(o)) }   // data, or the getter's result
        } else if cid == JustClass.array.rawValue && atom == JA.length {
            return justNumberFromUInt32(cur.pointee.u32)
        } else {
            let i = justShapeFind(cur.pointee.shape, atom)
            if i >= 0 {
                let k = UInt32(justShapePropFlags(cur.pointee.shape, i)) & JP.kindMask
                if k == JP.kindAccessor { return justVMGetterHit(h, o, cur, i, depth, ic) }
                if k != JP.kindData { justUnimplemented("DOM-15", "VM read of a lazy (kind 2) property") }
                // Dictionary shapes are mutated in place: never cached (D24). Exotic receivers never (D18).
                if justShapeIsDict(o.pointee.shape) || justShapeIsDict(cur.pointee.shape)
                    || h.pointee.classes[Int(o.pointee.classID)].exotic != nil {
                } else if depth == 0 {
                    justICFill(ic, JustIC(shape: o.pointee.shape, holderShape: nil, holder: nil, newShape: nil, slot: i))
                } else if depth == 1 {
                    justICFill(ic, JustIC(shape: o.pointee.shape, holderShape: cur.pointee.shape, holder: cur, newShape: nil, slot: i))
                }
                return justDupped(justSlot(cur, Int(i)).pointee)
            }
        }
        guard let p = cur.pointee.shape.pointee.proto else {
            if justPropertyMissTrace { justDebugPropertyMiss(h, o, atom) }
            return .undefined
        }
        cur = p
        depth &+= 1
    }
}

/// [[Set]] for the VM: `v` is moved in. Own writable data → write (IC filled); own accessor → the setter (accessor IC
/// filled); otherwise the chain is checked first (OrdinarySet): an inherited non-writable data property or getter-only
/// accessor refuses, an inherited setter runs with `o` as this (accessor IC filled one level up), an exotic prototype
/// takes over with `o` as the receiver, an inherited writable one or nothing adds an own property (add-transition IC
/// filled, never for a non-extensible or dictionary shape). 1 done, 0 refused (sloppy), -1 exception.
@discardableResult @inline(never) nonisolated func justPutFieldSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom, _ v: JustValue,
                                                 _ ic: UnsafeMutablePointer<JustIC>, flags: UInt32 = 0) -> Int32 {
    let cid = o.pointee.classID
    justGuardCheck(h, o, atom)
    if let ex = h.pointee.classes[Int(cid)].exotic, ex.pointee.set != nil || ex.pointee.getOwnProperty != nil {
        return justSetFrom(h, o, atom, v, .obj(o), flags, skipFirst: false)
    }
    justMaterializeAllLazy(h, o)
    justPrepareOwn(h, o, atom)
    if justHasElements(cid), let i = justElemIndexOf(h, atom) {
        if cid != JustClass.mappedArguments.rawValue && justElemFastSet(h, o, i, v) { return 1 }
        return justPutElemSlow(h, o, i, atom, v, flags)
    }
    if cid == JustClass.array.rawValue && atom == JA.length {
        return justSetFrom(h, o, atom, v, .obj(o), flags, skipFirst: false)   // ArraySetLength (ToNumber may run JS)
    }
    let s0 = o.pointee.shape
    let i = justShapeFind(s0, atom)
    if i >= 0 {
        let f = UInt32(justShapePropFlags(s0, i))
        let k = f & JP.kindMask
        if k == JP.kindAccessor { return justVMSetterHit(h, o, o, i, 0, v, ic, flags) }
        if k != JP.kindData { justFree(h, v); justUnimplemented("DOM-15", "VM write to a lazy (kind 2) property") }
        if f & JP.writable == 0 { return justSetFail(h, v, flags) }    // read-only: no IC fill
        if !justShapeIsDict(s0) { ic.pointee = JustIC(shape: s0, holderShape: nil, holder: nil, newShape: nil, slot: i) }
        let p = justSlot(o, Int(i))
        let old = p.pointee
        p.pointee = v
        justFree(h, old)
        return 1
    }
    // OrdinarySet: an inherited setter or non-writable data property decides before the add.
    var hold: UnsafeMutablePointer<JustObject>? = nil
    var hi: Int32 = 0
    var depth = 0
    switch justChainForAdd(h, o, atom, &hold, &hi, &depth) {
    case 0: return justSetFail(h, v, flags)
    case 2: return justVMSetterHit(h, o, hold.unsafelyUnwrapped, hi, depth, v, ic, flags)
    case 3: return justSetFrom(h, hold.unsafelyUnwrapped, atom, v, .obj(o), flags, skipFirst: false)
    default: break
    }
    if s0.pointee.flags & JustShapeFlags.nonExtensible != 0 { return justSetFail(h, v, flags, .notExtensible) }
    if justShapeIsDict(s0) || s0.pointee.count >= justShapeDictCount {
        justShapeAddOwn(h, o, atom, UInt8(JP.cwe), v)      // dictionary (or about to be): no add cache
        return 1
    }
    let ns = justShapeChild(h, s0, atom)
    ic.pointee = JustIC(shape: s0, holderShape: nil, holder: nil, newShape: ns, slot: s0.pointee.count)
    justAppendSlot(h, o, ns, v)
    return 1
}

/// The prototype chain of `o` (not `o`) for an add of `atom` in the VM: 1 when nothing or a writable data property is
/// met first; 0 for a non-writable data property or a getter-only accessor; 2 for a setter (`holder`, slot `index`,
/// `depth` levels above `o`); 3 for an object whose [[Set]] must decide (`holder`: an exotic object, or an accessor
/// element), called with `o` as the receiver.
@inline(__always) nonisolated private func justChainForAdd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                           _ holder: inout UnsafeMutablePointer<JustObject>?, _ index: inout Int32,
                                                           _ depth: inout Int) -> Int32 {
    var q = o.pointee.shape.pointee.proto
    var dp = 1
    while let p = q {
        let cid = p.pointee.classID
        if let ex = h.pointee.classes[Int(cid)].exotic, ex.pointee.set != nil || ex.pointee.getOwnProperty != nil {
            holder = p; return 3
        }
        justPrepareAt(h, p, atom, o)
        if justHasElements(cid), let i = justElemIndexOf(h, atom) {
            var d = JustPropDesc()
            if justElemGetOwn(h, p, i, &d) == 1 {
                let acc = justIsAccessorDesc(&d), w = d.flags & JP.writable != 0
                justFreePropDesc(h, &d)
                if acc { holder = p; return 3 }
                return w ? 1 : 0
            }
        } else if cid == JustClass.array.rawValue && atom == JA.length {
            return justElemLengthReadOnly(p) ? 0 : 1
        } else {
            let i = justShapeFind(p.pointee.shape, atom)
            if i >= 0 {
                let f = UInt32(justShapePropFlags(p.pointee.shape, i))
                let k = f & JP.kindMask
                if k == JP.kindAccessor { holder = p; index = i; depth = dp; return 2 }
                if k != JP.kindData { justUnimplemented("DOM-15", "VM write through a lazy (kind 2) property") }
                return f & JP.writable != 0 ? 1 : 0
            }
        }
        q = p.pointee.shape.pointee.proto
        dp &+= 1
    }
    return 1
}

/// The VM's element write on an elements object (index key via putField): own → justElemSetOwn (a setter runs, a
/// read-only element refuses); absent → the chain check, then the add.
@inline(never) nonisolated private func justPutElemSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                                        _ atom: JustAtom, _ v: JustValue, _ flags: UInt32) -> Int32 {
    if justElemHasOwn(o, i) { return justElemSetOwn(h, o, i, v, flags: flags) }
    var hold: UnsafeMutablePointer<JustObject>? = nil
    var hi: Int32 = 0
    var depth = 0
    switch justChainForAdd(h, o, atom, &hold, &hi, &depth) {
    case 0: return justSetFail(h, v, flags)
    case 2: return justSetFrom(h, hold.unsafelyUnwrapped, atom, v, .obj(o), flags, skipFirst: false)
    case 3: return justSetFrom(h, hold.unsafelyUnwrapped, atom, v, .obj(o), flags, skipFirst: false)
    default: return justElemSetOwn(h, o, i, v, flags: flags)
    }
}
