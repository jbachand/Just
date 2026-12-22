// ObjectOps.swift — JUST_PORT.md §2.12 (Core v2 contract; owner after CORE-00: CORE-07).
// Descriptors, ValidateAndApplyPropertyDescriptor (ordinary objects, Array `length`, redefinition between data and
// accessor kinds), [[OwnPropertyKeys]] order, integrity levels (preventExtensions / seal / freeze / test), and
// [[SetPrototypeOf]] with the cycle check.
//
// Ownership: descriptor values passed to justDefine are borrowed (dupped when stored); justToPropDesc produces owned
// values (justFreePropDesc releases them). Exotic classes (D18): a non-nil op in the class's JustExoticOps REPLACES
// that internal method; the ordinary algorithms are exported (justOrdinaryDefine, justOrdinaryOwnKeys,
// justOrdinaryPreventExtensions ...) for exotic ops that defer for the keys they do not own. See docs/JUST_PORT.md
// §2.4 "Exotic-op conventions" for the return and ownership rules of each op.

import Foundation

// MARK: - Errors

/// A refused define: 0, or TypeError (JSC text of `m`) and -1 under throwFlag.
@inline(never) nonisolated private func justRefuse(_ h: JustHeapPtr, _ flags: UInt32, _ m: JustMsg) -> Int32 {
    if flags & JP.throwFlag != 0 { _ = justThrow(h, justMsgType(m), m); return -1 }
    return 0
}

// MARK: - ToPropertyDescriptor / FromPropertyDescriptor

/// ToPropertyDescriptor (ES 6.2.6.5). `out` gets owned values; false = exception (nothing to free).
nonisolated func justToPropDesc(_ h: JustHeapPtr, _ v: JustValue, _ out: UnsafeMutablePointer<JustPropDesc>) -> Bool {
    out.pointee = JustPropDesc()
    guard v.isObj else { _ = justThrow(h, .typeError, .descriptorNotObject); return false }
    let o = v.objPtr
    var d = JustPropDesc()
    @inline(__always) func fail() -> Bool { justFreePropDesc(h, &d); return false }
    func field(_ a: JustAtom) -> JustValue? {            // nil: absent; .exception: thrown
        let r = justHas(h, o, a)
        if r < 0 { return .exception }
        if r == 0 { return nil }
        return justGet(h, o, a)
    }
    if let e = field(JA.enumerable) {
        if e.isException { return fail() }
        d.flags |= JP.hasEnumerable | (justToBoolean(e) ? JP.enumerable : 0); justFree(h, e)
    }
    if let c = field(JA.configurable) {
        if c.isException { return fail() }
        d.flags |= JP.hasConfigurable | (justToBoolean(c) ? JP.configurable : 0); justFree(h, c)
    }
    if let x = field(JA.value) {
        if x.isException { return fail() }
        d.flags |= JP.hasValue; d.value = x
    }
    if let w = field(JA.writable) {
        if w.isException { return fail() }
        d.flags |= JP.hasWritable | (justToBoolean(w) ? JP.writable : 0); justFree(h, w)
    }
    if let g = field(JA.get) {
        if g.isException { return fail() }
        if !g.isUndefined && !justIsCallable(h, g) { justFree(h, g); _ = justThrow(h, .typeError, .getterNotFunction); return fail() }
        d.flags |= JP.hasGet; d.getter = g
    }
    if let st = field(JA.set) {
        if st.isException { return fail() }
        if !st.isUndefined && !justIsCallable(h, st) { justFree(h, st); _ = justThrow(h, .typeError, .setterNotFunction); return fail() }
        d.flags |= JP.hasSet; d.setter = st
    }
    if d.flags & (JP.hasGet | JP.hasSet) != 0 && d.flags & (JP.hasValue | JP.hasWritable) != 0 {
        _ = justThrow(h, .typeError, .descriptorMixed); return fail()
    }
    out.pointee = d
    return true
}

/// FromPropertyDescriptor (ES 6.2.6.4): a fresh ordinary object (owned) with the fields `d` has, in the order
/// value, writable, get, set, enumerable, configurable (a getOwn result gives JSC's order). Values dupped.
nonisolated func justFromPropDesc(_ h: JustHeapPtr, _ d: UnsafePointer<JustPropDesc>) -> JustValue {
    let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    let f = d.pointee.flags
    func put(_ a: JustAtom, _ v: JustValue) { _ = justDefineValue(h, o, a, v, flags: JP.cwe) }
    if f & JP.hasValue != 0 { put(JA.value, justDupped(d.pointee.value)) }
    if f & JP.hasWritable != 0 { put(JA.writable, .bool(f & JP.writable != 0)) }
    if f & JP.hasGet != 0 { put(JA.get, justDupped(d.pointee.getter)) }
    if f & JP.hasSet != 0 { put(JA.set, justDupped(d.pointee.setter)) }
    if f & JP.hasEnumerable != 0 { put(JA.enumerable, .bool(f & JP.enumerable != 0)) }
    if f & JP.hasConfigurable != 0 { put(JA.configurable, .bool(f & JP.configurable != 0)) }
    return .obj(o)
}
nonisolated func justFreePropDesc(_ h: JustHeapPtr, _ d: UnsafeMutablePointer<JustPropDesc>) {
    justFree(h, d.pointee.value); justFree(h, d.pointee.getter); justFree(h, d.pointee.setter)
    d.pointee = JustPropDesc()
}

// MARK: - [[DefineOwnProperty]]

/// ValidateAndApplyPropertyDescriptor (ES 10.1.6.3) behind [[DefineOwnProperty]]. Descriptor values borrowed.
/// 1 ok, 0 refused, -1 exception; with JP.throwFlag a refusal throws the JSC text and returns -1. An exotic class's
/// `defineOwnProperty` op replaces this unless JP.noExotic (the op calling back for keys it does not own).
nonisolated func justDefine(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ d: UnsafePointer<JustPropDesc>, flags: UInt32) -> Int32 {
    if flags & JP.noExotic == 0, let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let def = ex.pointee.defineOwnProperty {
        let r = def(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), a, UnsafeRawPointer(d), flags)
        return justExoticResult(h, r, flags, .notExtensible)
    }
    return justOrdinaryDefine(h, o, a, d, flags: flags)
}

/// OrdinaryDefineOwnProperty plus the element and Array `length` own keys.
nonisolated func justOrdinaryDefine(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                    _ d: UnsafePointer<JustPropDesc>, flags: UInt32) -> Int32 {
    let df = d.pointee.flags
    let isAcc = df & (JP.hasGet | JP.hasSet) != 0
    let isData = df & (JP.hasValue | JP.hasWritable) != 0
    if isAcc && isData { return justRefuse(h, flags, .descriptorMixed) }
    // Function metadata precedes user properties even when the user has not read it yet.
    justMaterializeAllLazy(h, o)
    justPrepareOwn(h, o, a)
    justGuardCheck(h, o, a)
    let cid = o.pointee.classID
    if justHasElements(cid), let i = justElemIndexOf(h, a) { return justElemDefine(h, o, i, d, flags: flags) }
    if cid == JustClass.array.rawValue && a == JA.length { return justDefineArrayLength(h, o, d, flags: flags) }
    let s = o.pointee.shape
    let idx = justShapeFind(s, a)
    @inline(__always) func attr(_ has: UInt32, _ bit: UInt32, _ base: UInt32) -> UInt32 { df & has != 0 ? (df & bit) : base }
    if idx < 0 {
        if s.pointee.flags & JustShapeFlags.nonExtensible != 0 { return justRefuse(h, flags, .notExtensible) }
        let c = attr(JP.hasConfigurable, JP.configurable, 0), e = attr(JP.hasEnumerable, JP.enumerable, 0)
        if isAcc {
            let g = df & JP.hasGet != 0 ? justDupped(d.pointee.getter) : .undefined
            let st = df & JP.hasSet != 0 ? justDupped(d.pointee.setter) : .undefined
            justShapeAddOwn(h, o, a, UInt8(JP.kindAccessor | c | e), justNewAccessorCell(h, getter: g, setter: st))
        } else {
            let w = attr(JP.hasWritable, JP.writable, 0)
            justShapeAddOwn(h, o, a, UInt8(c | e | w), df & JP.hasValue != 0 ? justDupped(d.pointee.value) : .undefined)
        }
        return 1
    }
    // Existing property.
    let cur = UInt32(justShapePropFlags(s, idx))
    let kind = cur & JP.kindMask
    if kind == JP.kindLazy { justUnimplemented("DOM-15", "redefinition of a lazy (kind 2) property") }
    let curAcc = kind == JP.kindAccessor
    let slot = justSlot(o, Int(idx))
    let cell: UnsafeMutablePointer<JustAccessor>? = curAcc ? justAccessorCell(slot.pointee) : nil
    let curVal = curAcc ? JustValue.undefined : slot.pointee
    let curG = cell?.pointee.getter ?? .undefined, curS = cell?.pointee.setter ?? .undefined
    if cur & JP.configurable == 0 {
        if df & JP.hasConfigurable != 0 && df & JP.configurable != 0 { return justRefuse(h, flags, .nonConfigurable) }
        if df & JP.hasEnumerable != 0 && (df & JP.enumerable) != (cur & JP.enumerable) { return justRefuse(h, flags, .nonConfigurableEnumerable) }
        if (isAcc && !curAcc) || (isData && curAcc) { return justRefuse(h, flags, .nonConfigurableAccessor) }
        if curAcc {
            if df & JP.hasGet != 0 && !justSameValue(d.pointee.getter, curG) { return justRefuse(h, flags, .nonConfigurableGetter) }
            if df & JP.hasSet != 0 && !justSameValue(d.pointee.setter, curS) { return justRefuse(h, flags, .nonConfigurableSetter) }
        } else if cur & JP.writable == 0 {
            if df & JP.hasWritable != 0 && df & JP.writable != 0 { return justRefuse(h, flags, .nonConfigurableWritable) }
            if df & JP.hasValue != 0 && !justSameValue(d.pointee.value, curVal) { return justRefuse(h, flags, .readonlyValue) }
        }
    }
    let nc = attr(JP.hasConfigurable, JP.configurable, cur & JP.configurable)
    let ne = attr(JP.hasEnumerable, JP.enumerable, cur & JP.enumerable)
    var nflags: UInt32
    if isAcc {
        // accessor (stays or becomes): absent get/set keep the current ones (undefined when it was data).
        nflags = JP.kindAccessor | nc | ne
        let ng = df & JP.hasGet != 0 ? d.pointee.getter : curG
        let ns = df & JP.hasSet != 0 ? d.pointee.setter : curS
        if !(curAcc && justSameValue(ng, curG) && justSameValue(ns, curS)) {
            let g = justDupped(ng), st = justDupped(ns)            // dup before the old cell goes (they may alias)
            let old = slot.pointee
            slot.pointee = justNewAccessorCell(h, getter: g, setter: st)
            if curAcc { justReleaseAccessorCell(h, old) } else { justFree(h, old) }
        }
    } else if isData || !curAcc {
        // data (stays or becomes); a generic descriptor over a data property keeps it data.
        let w = df & JP.hasWritable != 0 ? (df & JP.writable) : (curAcc ? 0 : cur & JP.writable)
        nflags = nc | ne | w
        if curAcc || df & JP.hasValue != 0 {
            let nv = df & JP.hasValue != 0 ? justDupped(d.pointee.value) : .undefined
            let old = slot.pointee
            slot.pointee = nv
            if curAcc { justReleaseAccessorCell(h, old) } else { justFree(h, old) }
        }
    } else {
        nflags = JP.kindAccessor | nc | ne                           // generic descriptor over an accessor
    }
    if nflags != cur { justObjectReconfigure(h, o, index: idx, UInt8(nflags)) }
    return 1
}

/// [[DefineOwnProperty]] of an Array's `length` (ArraySetLength, ES 10.4.2.4).
nonisolated private func justDefineArrayLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                               _ d: UnsafePointer<JustPropDesc>, flags: UInt32) -> Int32 {
    let df = d.pointee.flags
    var newLen: UInt32 = 0
    if df & JP.hasValue != 0 {
        guard let u = justToUint32(h, d.pointee.value), let n = justToNumber(h, d.pointee.value) else { return -1 }
        if Double(u) != n { _ = justThrow(h, .rangeError, .invalidArrayLength); return -1 }
        newLen = u
    }
    if df & (JP.hasGet | JP.hasSet) != 0 { return justRefuse(h, flags, .nonConfigurableAccessor) }
    if df & JP.hasConfigurable != 0 && df & JP.configurable != 0 { return justRefuse(h, flags, .nonConfigurable) }
    if df & JP.hasEnumerable != 0 && df & JP.enumerable != 0 { return justRefuse(h, flags, .nonConfigurableEnumerable) }
    let ro = justElemLengthReadOnly(o)
    if ro {
        if df & JP.hasWritable != 0 && df & JP.writable != 0 { return justRefuse(h, flags, .nonConfigurableWritable) }
        if df & JP.hasValue != 0 && newLen != o.pointee.u32 { return justRefuse(h, flags, .readonlyValue) }
        return 1
    }
    let makeRO = df & JP.hasWritable != 0 && df & JP.writable == 0
    if df & JP.hasValue == 0 {
        if makeRO { o.pointee.b |= justElemLenROBit }
        return 1
    }
    return justArraySetLength(h, o, newLen, makeReadOnly: makeRO, flags: flags)
}

// MARK: - [[OwnPropertyKeys]]

/// [[OwnPropertyKeys]] order: integer keys ascending, strings in insertion order, symbols in insertion order
/// (`includePrivate`: private names last). Array `length` follows the indices. Appends owned key values (strings,
/// symbols). An exotic `ownKeys` op supplies the complete ordered list; the filter is applied here. false = exception.
nonisolated func justOwnKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ filter: JustKeyFilter, _ out: inout JustValueList) -> Bool {
    if let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let op = ex.pointee.ownKeys {
        return justFilteredExoticKeys(h, o, op, filter, &out)
    }
    return justOrdinaryOwnKeys(h, o, filter, &out)
}

nonisolated private func justFilteredExoticKeys(
    _ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
    _ op: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32,
    _ filter: JustKeyFilter, _ out: inout JustValueList) -> Bool {
    var tmp = JustValueList(ptr: nil, count: 0, cap: 0)
    let r = withUnsafeMutablePointer(to: &tmp) { op(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), UnsafeMutableRawPointer($0)) }
    if r < 0 { justListFree(h, &tmp); return false }
    let wantS = filter.contains(.strings), wantY = filter.contains(.symbols)
    var ok = true
    for k in 0..<tmp.count {
        let v = tmp.ptr.unsafelyUnwrapped[k]
        tmp.ptr.unsafelyUnwrapped[k] = .undefined
        if !ok || (v.isSymbol ? !wantY : !wantS) { justFree(h, v); continue }
        if filter.contains(.enumerableOnly) {
            var d = JustPropDesc()
            let g = justGetOwn(h, o, justToPropertyKey(h, v), &d)
            if g < 0 { justFree(h, v); ok = false; continue }
            let en = g > 0 && d.flags & JP.enumerable != 0
            justFreePropDesc(h, &d)
            if !en { justFree(h, v); continue }
        }
        justListAppend(h, &out, v)
    }
    justListFree(h, &tmp)
    return ok
}

/// The ordinary own keys: lazy members materialised, element indices (CORE-16), index atoms of the shape ascending,
/// Array `length`, string keys, symbol keys, private names.
nonisolated func justOrdinaryOwnKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ filter: JustKeyFilter, _ out: inout JustValueList) -> Bool {
    justMaterializeOwn(h, o)
    let wantS = filter.contains(.strings), wantY = filter.contains(.symbols), wantP = filter.contains(.includePrivate)
    let enumOnly = filter.contains(.enumerableOnly)
    let cid = o.pointee.classID
    let indexStart = out.count
    if wantS && justHasElements(cid) { _ = justElemOwnKeys(h, o, filter, &out) }
    let elementEnd = out.count
    let s = o.pointee.shape
    let n = Int(s.pointee.count)
    if n > 0, let atoms = s.pointee.atoms, let pf = s.pointee.propFlags {
        let table = justAtomTable(h)
        @inline(__always) func skip(_ k: Int) -> Bool {
            atoms[k] == 0 || (enumOnly && UInt32(pf[k]) & JP.enumerable == 0)    // 0: dictionary hole
        }
        if wantS {
            var indices: [UInt32] = []
            for k in 0..<n where !skip(k) {
                if let index = justElemIndexOf(h, atoms[k]) { indices.append(index) }
            }
            indices.sort()
            for index in indices { justListAppend(h, &out, justAtomToValue(h, justIndexAtom(h, index))) }
            if !indices.isEmpty && elementEnd > indexStart {
                // A shape can also contain index keys on an element-backed object.
                var keys = UnsafeMutableBufferPointer(start: out.ptr! + indexStart, count: out.count - indexStart)
                keys.sort { justStringArrayIndex($0)! < justStringArrayIndex($1)! }
            }
            if cid == JustClass.array.rawValue && !enumOnly { justListAppend(h, &out, justAtomToValue(h, JA.length)) }
            for k in 0..<n where !skip(k) && justElemIndexOf(h, atoms[k]) == nil && table.entry(atoms[k])?.pointee.kind == 0 {
                justListAppend(h, &out, justAtomToValue(h, atoms[k]))
            }
        }
        if wantY || wantP {
            for pass in 1...2 where (pass == 1 ? wantY : wantP) {
                let want: UInt8 = pass == 1 ? 1 : 2                    // atom entry kind: 1 symbol, 2 private name
                for k in 0..<n where !skip(k) && !justAtomIsIndex(atoms[k]) && table.entry(atoms[k])?.pointee.kind == want {
                    justListAppend(h, &out, justAtomToValue(h, atoms[k]))
                }
            }
        }
    } else if wantS && cid == JustClass.array.rawValue && !enumOnly {
        justListAppend(h, &out, justAtomToValue(h, JA.length))
    }
    return true
}

/// Lazy own properties (`prototype`, `name`/`length`, IDL members) made real: before any own-key observation.
@inline(__always) nonisolated private func justMaterializeOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let f = o.pointee.flags
    if f & (JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending) == 0 { return }
    if f & JustObjFlags.membersPending != 0 { justLazyMaterializeAll(h, o) }   // DOM-15: lazy entries + IDL reify
    justMaterializeAllLazy(h, o)
}

// MARK: - [[GetPrototypeOf]] / [[SetPrototypeOf]]

/// owned (an exotic `getPrototypeOf` op, a Proxy trap, replaces the ordinary read)
nonisolated func justGetPrototypeOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    if let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let op = ex.pointee.getPrototypeOf {
        return JustValue(bits: op(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o)))
    }
    guard let p = o.pointee.shape.pointee.proto else { return .null }
    return justDupped(.obj(p))
}

/// [[SetPrototypeOf]] (ES 10.1.2): `proto` (borrowed) must be an object or null (else TypeError). 1 ok, 0 refused
/// (non-extensible object, immutable prototype, cycle), -1 exception; with `throwOnFail` a refusal throws the JSC text
/// and returns -1. The cycle walk stops at an object whose [[GetPrototypeOf]] is exotic (Proxy).
nonisolated func justSetPrototypeOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ proto: JustValue, throwOnFail: Bool) -> Int32 {
    guard proto.isObj || proto.isNull else {
        _ = justThrow(h, .typeError, .protoValueNotObjectOrNull); return -1
    }
    if let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let op = ex.pointee.setPrototypeOf {
        let r = op(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), proto.bits)
        if r == 0 && throwOnFail && !justHasException(h) {
            // BLT-08: a proxy's trap answered false (JSC text); other exotic classes keep the generic one
            let isProxy = o.pointee.classID == JustClass.proxy.rawValue
            _ = justThrow(h, .typeError, isProxy ? justProxySetProtoFalseText : "Cannot set prototype of this object"); return -1
        }
        return r
    }
    return justOrdinarySetPrototypeOf(h, o, proto, throwOnFail: throwOnFail)
}

nonisolated func justOrdinarySetPrototypeOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ proto: JustValue, throwOnFail: Bool) -> Int32 {
    let np: UnsafeMutablePointer<JustObject>? = proto.isObj ? proto.objPtr : nil
    func refuse(_ text: String?, _ m: JustMsg) -> Int32 {
        if !throwOnFail { return 0 }
        if let text { _ = justThrow(h, .typeError, text) } else { _ = justThrow(h, .typeError, m) }
        return -1
    }
    if o.pointee.shape.pointee.proto == np { return 1 }
    if o.pointee.flags & JustObjFlags.immutableProto != 0 { return refuse(nil, .protoCycle) }          // "Cannot set prototype of immutable prototype object"
    if o.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible != 0 { return refuse(nil, .readOnlyProperty) }
    var p = np
    while let c = p {
        if c == o { return refuse(nil, .protoCyclic) }
        if let ex = h.pointee.classes[Int(c.pointee.classID)].exotic, ex.pointee.getPrototypeOf != nil { break }
        p = c.pointee.shape.pointee.proto
    }
    justObjectSetProto(h, o, np)
    return 1
}

// MARK: - Extensibility and integrity

nonisolated func justIsExtensible(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    if let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let op = ex.pointee.isExtensible {
        return op(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o))
    }
    return o.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible == 0 ? 1 : 0
}
/// [[PreventExtensions]]: 1 (an exotic op may answer 0 or -1).
nonisolated func justPreventExtensions(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    if let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let op = ex.pointee.preventExtensions {
        return op(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o))
    }
    return justOrdinaryPreventExtensions(h, o)
}
nonisolated func justOrdinaryPreventExtensions(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justMaterializeOwn(h, o)                  // lazy members become real before the shape is frozen to its key set
    justObjectIntegrity(h, o, .preventExtensions)
    return 1
}

nonisolated enum JustIntegrity: UInt8 { case sealed, frozen }

/// Objects whose own properties are not (only) the shape and elements: SetIntegrityLevel / TestIntegrityLevel run the
/// generic key-by-key algorithm.
@inline(__always) nonisolated private func justHasSpecialOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    guard let ex = h.pointee.classes[Int(o.pointee.classID)].exotic else { return false }
    return ex.pointee.ownKeys != nil || ex.pointee.getOwnProperty != nil || ex.pointee.defineOwnProperty != nil
}

/// SetIntegrityLevel (ES 7.3.15) for Object.seal / Object.freeze. 1 done, 0 [[PreventExtensions]] answered false,
/// -1 exception (a refused define throws). Ordinary objects: one cached shape transition (justObjectIntegrity) plus
/// the element store (justElemSetIntegrity).
nonisolated func justSetIntegrity(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ level: JustIntegrity) -> Int32 {
    if justHasSpecialOwn(h, o) {
        let r = justPreventExtensions(h, o)
        if r <= 0 { return r }
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        guard justOwnKeys(h, o, [.strings, .symbols], &keys) else { return -1 }
        defer { justListFree(h, &keys) }
        for i in 0..<keys.count {
            let k = justToPropertyKey(h, keys.ptr.unsafelyUnwrapped[i])
            var d = JustPropDesc(value: .undefined, getter: .undefined, setter: .undefined, flags: JP.hasConfigurable)
            if level == .frozen {
                var cur = JustPropDesc()
                let g = justGetOwn(h, o, k, &cur)
                if g < 0 { return -1 }
                if g == 0 { continue }
                if cur.flags & (JP.hasGet | JP.hasSet) == 0 { d.flags |= JP.hasWritable }
                justFreePropDesc(h, &cur)
            }
            if justDefine(h, o, k, &d, flags: JP.throwFlag) < 0 { return -1 }
        }
        return 1
    }
    justMaterializeOwn(h, o)
    justObjectIntegrity(h, o, level == .frozen ? .freeze : .seal)
    if justHasElements(o.pointee.classID) { justElemSetIntegrity(h, o, frozen: level == .frozen) }
    return 1
}

/// TestIntegrityLevel (ES 7.3.16) for Object.isSealed / Object.isFrozen: 1 yes, 0 no, -1 exception.
nonisolated func justTestIntegrity(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ level: JustIntegrity) -> Int32 {
    let ext = justIsExtensible(h, o)
    if ext != 0 { return ext < 0 ? -1 : 0 }
    if justHasSpecialOwn(h, o) {
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        guard justOwnKeys(h, o, [.strings, .symbols], &keys) else { return -1 }
        defer { justListFree(h, &keys) }
        for i in 0..<keys.count {
            var cur = JustPropDesc()
            let g = justGetOwn(h, o, justToPropertyKey(h, keys.ptr.unsafelyUnwrapped[i]), &cur)
            if g < 0 { return -1 }
            if g == 0 { continue }
            let bad = cur.flags & JP.configurable != 0 ||
                (level == .frozen && cur.flags & (JP.hasGet | JP.hasSet) == 0 && cur.flags & JP.writable != 0)
            justFreePropDesc(h, &cur)
            if bad { return 0 }
        }
        return 1
    }
    justMaterializeOwn(h, o)
    if o.pointee.shape.pointee.flags & JustShapeFlags.needsIntegrityCheck != 0 {
        justShapeRefreshSummary(o.pointee.shape)
    }
    let bit = level == .frozen ? JustShapeFlags.frozen : JustShapeFlags.sealed
    if o.pointee.shape.pointee.flags & bit == 0 { return 0 }
    if justHasElements(o.pointee.classID) && !justElemTestIntegrity(o, frozen: level == .frozen) { return 0 }
    return 1
}

