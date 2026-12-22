// TypedExotic.swift — BLT-13: the TypedArray (integer-indexed) exotic object, ES 10.4.5, written from the spec.
// Keys that are canonical numeric strings (CanonicalNumericIndexString: index atoms, "-0", "1.5", "Infinity",
// "NaN", ...) never reach the ordinary property store: valid integer indices are the elements, anything else
// numeric is absent (reads undefined, writes ignored, defines refused). Every other key is ordinary.
// Registered on the 12 typed-array classes by `justInitTypedArrayClasses` (called from justInitPayloadClasses).
//
// Spec over jsc (TypedArrayTests.specOverJsc lists them): a write through a receiver that is not the typed array
// (`Object.create(ta)[0] = v`, Reflect.set with a foreign receiver) follows ES 10.4.5.5 — OrdinarySet for a valid
// index (the receiver gets the property), nothing for an invalid one; jsc ignores the first and defines the second.
// A [[DefineOwnProperty]] whose value conversion detaches the buffer returns true (TypedArraySetElement ignores the
// store); jsc throws.

import Foundation

// MARK: - CanonicalNumericIndexString

/// The numeric value of `a` when it is a canonical numeric string key, nil for ordinary keys (symbols included).
/// Index atoms answer without a table read.
@inline(__always) nonisolated func justTANumericKey(_ h: JustHeapPtr, _ a: JustAtom) -> Double? {
    if justAtomIsIndex(a) { return Double(justAtomIndex(a)) }
    return justTANumericKeySlow(h, a)
}
@inline(never) nonisolated func justTANumericKeySlow(_ h: JustHeapPtr, _ a: JustAtom) -> Double? {
    let s: String? = Unmanaged<JustAtomTable>.fromOpaque(h.pointee.atoms)._withUnsafeGuaranteedRef { t -> String? in
        guard let e = t.entry(a), e.pointee.kind == 0, e.pointee.len > 0,
              e.pointee.flags & JustAtomFlags.wide == 0, let c = e.pointee.chars else { return nil }
        let p = c.assumingMemoryBound(to: UInt8.self)
        let f = p[0]
        // Number::toString's first character: a digit, '-', 'I'(nfinity) or 'N'(aN).
        guard (f >= 0x30 && f <= 0x39) || f == 0x2D || f == 0x49 || f == 0x4E else { return nil }
        return String(decoding: UnsafeBufferPointer(start: p, count: Int(e.pointee.len)), as: UTF8.self)
    }
    guard let s else { return nil }
    if s == "-0" { return -0.0 }
    let n = JustDtoa.stringToNumber(s)
    return justNumberToString(n) == s ? n : nil
}

/// IsValidIntegerIndex(O, n) as an element index, nil when not valid (out of bounds, detached, -0, fraction).
@inline(__always) nonisolated func justTAValidIndex(_ o: UnsafeMutablePointer<JustObject>, _ n: Double) -> Int? {
    guard n >= 0, n == n.rounded(.towardZero), !(n == 0 && n.sign == .minus) else { return nil }
    let len = justTALen(o)
    return n < Double(len) ? Int(n) : nil
}

// MARK: - The internal methods

@inline(__always) nonisolated private func justTAObj(_ op: UnsafeMutableRawPointer) -> UnsafeMutablePointer<JustObject> {
    op.assumingMemoryBound(to: JustObject.self)
}

private nonisolated let justTAElementFlags: UInt32 =
    JP.cwe | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue

/// The refusal of a numeric-key define: false, or (throwFlag) JSC's text and -1.
@inline(never) nonisolated private func justTADefineRefuse(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                           _ n: Double, _ what: StaticString?, _ flags: UInt32) -> Int32 {
    if flags & JP.throwFlag == 0 { return 0 }
    // jsc: an array index (integral, 0 ... 2^32 - 2, not -0) names the index; any other numeric key is "canonical".
    if !(n >= 0 && n <= 4294967294 && n == n.rounded(.towardZero)) || (n == 0 && n.sign == .minus) {
        _ = justTAThrow(h, .typeError, JustTAText.storeCanonical)
    } else if justTALen(o) < 0 {
        _ = justTAThrow(h, .typeError, JustTAText.detached)
    } else {
        _ = justThrow(h, .typeError, JustTAText.storePrefix.description + (what?.description ?? "out-of-bounds")
                      + JustTAText.storeSuffix.description + String(Int64(n)))
    }
    return -1
}

nonisolated(unsafe) let justTypedArrayExoticOps: UnsafePointer<JustExoticOps> = {
    let p = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1)
    p.initialize(to: JustExoticOps(
        // [[GetOwnProperty]] (10.4.5.1)
        getOwnProperty: { hp, op, a, outp in
            let h = justHeap(hp)
            let o = justTAObj(op)
            guard let n = justTANumericKey(h, a) else {
                return justOrdinaryGetOwn(h, o, a, outp?.assumingMemoryBound(to: JustPropDesc.self))
            }
            guard let i = justTAValidIndex(o, n) else { return 0 }
            if let out = outp?.assumingMemoryBound(to: JustPropDesc.self) {
                out.pointee = JustPropDesc(value: justTAGet(h, o, i), getter: .undefined, setter: .undefined, flags: justTAElementFlags)
            }
            return 1
        },
        // [[DefineOwnProperty]] (10.4.5.3); JSC's refusal order: bounds, accessor, configurable, enumerable, writable.
        defineOwnProperty: { hp, op, a, dp, flags in
            let h = justHeap(hp)
            let o = justTAObj(op)
            let d = dp.assumingMemoryBound(to: JustPropDesc.self)
            guard let n = justTANumericKey(h, a) else { return justOrdinaryDefine(h, o, a, d, flags: flags) }
            guard let i = justTAValidIndex(o, n) else { return justTADefineRefuse(h, o, n, nil, flags) }
            let f = d.pointee.flags
            if f & (JP.hasGet | JP.hasSet) != 0 { return justTADefineRefuse(h, o, n, "accessor", flags) }
            if f & JP.hasConfigurable != 0 && f & JP.configurable == 0 { return justTADefineRefuse(h, o, n, "non-configurable", flags) }
            if f & JP.hasEnumerable != 0 && f & JP.enumerable == 0 { return justTADefineRefuse(h, o, n, "non-enumerable", flags) }
            if f & JP.hasWritable != 0 && f & JP.writable == 0 { return justTADefineRefuse(h, o, n, "non-writable", flags) }
            if f & JP.hasValue != 0 && !justTASet(h, o, i, d.pointee.value) { return -1 }
            return 1
        },
        // [[HasProperty]] (10.4.5.2)
        has: { hp, op, a in
            let h = justHeap(hp)
            let o = justTAObj(op)
            guard let n = justTANumericKey(h, a) else { return justOrdinaryHas(h, o, a) }
            return justTAValidIndex(o, n) != nil ? 1 : 0
        },
        // [[Get]] (10.4.5.4)
        get: { hp, op, a, receiver in
            let h = justHeap(hp)
            let o = justTAObj(op)
            guard let n = justTANumericKey(h, a) else { return justOrdinaryGet(h, o, a, receiver: JustValue(bits: receiver)).bits }
            guard let i = justTAValidIndex(o, n) else { return JustValue.undefined.bits }
            return justTAGet(h, o, i).bits
        },
        // [[Set]] (10.4.5.5). `v` consumed.
        set: { hp, op, a, vb, receiver, flags in
            let h = justHeap(hp)
            let o = justTAObj(op)
            let v = JustValue(bits: vb)
            guard let n = justTANumericKey(h, a) else {
                return justOrdinarySet(h, o, a, v, receiver: JustValue(bits: receiver), flags: flags)
            }
            if receiver == JustValue.obj(o).bits {
                // TypedArraySetElement: convert first (may run JS), then store if the index is valid now.
                guard let raw = justTAToRaw(h, justTAKind(o), v) else { justFree(h, v); return -1 }
                justFree(h, v)
                if let i = justTAValidIndex(o, n) { justTAPutRaw(o, i, raw) }
                return 1
            }
            guard let i = justTAValidIndex(o, n) else { justFree(h, v); return 1 }
            // OrdinarySet(O, P, V, Receiver) with O's own writable data element as the descriptor.
            var d = JustPropDesc(value: justTAGet(h, o, i), getter: .undefined, setter: .undefined, flags: justTAElementFlags)
            return justSetWithDesc(h, &d, a, v, JustValue(bits: receiver), flags)
        },
        // [[Delete]] (10.4.5.6)
        delete: { hp, op, a in
            let h = justHeap(hp)
            let o = justTAObj(op)
            guard let n = justTANumericKey(h, a) else { return justOrdinaryDelete(h, o, a, flags: 0) }
            return justTAValidIndex(o, n) == nil ? 1 : 0
        },
        // [[OwnPropertyKeys]] (10.4.5.7): the indices (none when out of bounds), then the ordinary keys.
        ownKeys: { hp, op, lp in
            let h = justHeap(hp)
            let o = justTAObj(op)
            let list = lp.assumingMemoryBound(to: JustValueList.self)
            let n = justTALen(o)
            var i = 0
            while i < n {
                justListAppend(h, &list.pointee, i < Int(Int32.max) ? justIntString(h, Int32(i)) : justNewString(h, String(i)))
                i &+= 1
            }
            return justOrdinaryOwnKeys(h, o, [.strings, .symbols], &list.pointee) ? 1 : -1
        },
        // [[PreventExtensions]] (10.4.5.8, ES2024): refused unless IsTypedArrayFixedLength.
        preventExtensions: { hp, op in
            let h = justHeap(hp)
            let o = justTAObj(op)
            let b = justTABuffer(o)
            if justTAIsLengthTracking(o) || (justBufferIsResizable(b) && !justBufferIsShared(b)) { return 0 }
            return justOrdinaryPreventExtensions(h, o)
        }))
    return UnsafePointer(p)
}()

/// Class-table hook: the 12 typed-array classes are integer-indexed exotic objects (called from justInitPayloadClasses).
nonisolated func justInitTypedArrayClasses(_ t: UnsafeMutablePointer<JustClassInfo>) {
    for k in 0..<JustTAKind.count {
        let p = t + Int(JustTAKind.classID(k))
        p.pointee.exotic = justTypedArrayExoticOps
        p.pointee.flags.insert(.exotic)
        p.pointee.protoSlot = JustTAKind.protos[k].rawValue
    }
}
