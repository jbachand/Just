// StringExotic.swift — BLT-18: the String exotic object (ES 10.4.3), ported as logic from JeffJSBuiltinString.swift
// 1962–1990 (stringGetOwnProperty / stringOwnPropertyKeys).
//
// A String wrapper (class .string, the primitive in word `a`) owns its index properties 0..<len exotically: they are
// never shape entries ({value: unit, W: false, E: true, C: false}). `length` is an ORDINARY own property per
// StringCreate; wrappers made by ToObject (Convert.swift, frozen) do not define it, so until a wrapper's shape gains
// one it is answered here as if it were first in creation order, and the first define of any non-index key
// materialises it (so the order stays: indices, other integer keys, `length`, the other keys, symbols).
// Every other key is the ordinary algorithm.

import Foundation

/// The wrapped string (borrowed), nil while a constructor has not stored it yet.
@inline(__always) nonisolated func justStringWrapperValue(_ o: UnsafeMutablePointer<JustObject>) -> JustValue? {
    let v = justBoxedValue(o)
    return v.isString ? v : nil
}

@inline(__always) nonisolated private func justStrWrapLen(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    guard let v = justStringWrapperValue(o) else { return 0 }
    return justStringLength(v)
}

/// The index `a` names when it is one of the wrapper's own exotic keys.
@inline(__always) nonisolated private func justStrWrapIndex(_ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int? {
    guard justAtomIsIndex(a) else { return nil }
    let i = Int(justAtomIndex(a))
    return i < justStrWrapLen(o) ? i : nil
}

@inline(__always) nonisolated private func justStrWrapHasLength(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justShapeFind(o.pointee.shape, JA.length) >= 0
}

private nonisolated let justStrImmutableFlags: UInt32 = JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue

/// Defines the ordinary `length` own property if the shape lacks it.
nonisolated private func justStrWrapMaterializeLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    if justStrWrapHasLength(o) { return }
    justShapeAddOwn(h, o, JA.length, 0, .int(Int32(justStrWrapLen(o))))
}

/// IsCompatiblePropertyDescriptor against a non-configurable, non-writable data property holding `cur`.
nonisolated private func justStrCompatibleImmutable(_ d: UnsafePointer<JustPropDesc>, _ cur: JustValue, enumerable: Bool) -> Bool {
    let f = d.pointee.flags
    if f & JP.hasConfigurable != 0 && f & JP.configurable != 0 { return false }
    if f & JP.hasEnumerable != 0 && (f & JP.enumerable != 0) != enumerable { return false }
    if f & (JP.hasGet | JP.hasSet) != 0 { return false }
    if f & JP.hasWritable != 0 && f & JP.writable != 0 { return false }
    if f & JP.hasValue != 0 && !justSameValue(d.pointee.value, cur) {
        // strings compare by contents (SameValue on two string cells)
        if !(d.pointee.value.isString && cur.isString && justStringEqualsCells(d.pointee.value.strPtr, cur.strPtr)) { return false }
    }
    return true
}

nonisolated(unsafe) let justStringExoticOps: UnsafePointer<JustExoticOps> = {
    let p = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1)
    p.initialize(to: JustExoticOps(
        getOwnProperty: { hp, op, a, outp in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            if let i = justStrWrapIndex(o, a) {
                if let out = outp?.assumingMemoryBound(to: JustPropDesc.self) {
                    let u = justStringCellUnits(justStringWrapperValue(o)!.strPtr)[i]
                    out.pointee = JustPropDesc(value: justCharString(h, u), getter: .undefined, setter: .undefined,
                                               flags: JP.enumerable | justStrImmutableFlags)
                }
                return 1
            }
            if a == JA.length && !justStrWrapHasLength(o) {
                if let out = outp?.assumingMemoryBound(to: JustPropDesc.self) {
                    out.pointee = JustPropDesc(value: .int(Int32(justStrWrapLen(o))), getter: .undefined, setter: .undefined,
                                               flags: justStrImmutableFlags)
                }
                return 1
            }
            return justOrdinaryGetOwn(h, o, a, outp?.assumingMemoryBound(to: JustPropDesc.self))
        },
        defineOwnProperty: { hp, op, a, dp, flags in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            let d = dp.assumingMemoryBound(to: JustPropDesc.self)
            if let i = justStrWrapIndex(o, a) {
                let u = justStringCellUnits(justStringWrapperValue(o)!.strPtr)[i]
                let cur = justCharString(h, u)
                defer { justFree(h, cur) }
                return justStrCompatibleImmutable(d, cur, enumerable: true) ? 1 : 0
            }
            justStrWrapMaterializeLength(h, o)
            return justOrdinaryDefine(h, o, a, d, flags: flags)
        },
        delete: { hp, op, a in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            if justStrWrapIndex(o, a) != nil { return 0 }
            if a == JA.length && !justStrWrapHasLength(o) { return 0 }
            return justOrdinaryDelete(h, o, a, flags: 0)
        },
        ownKeys: { hp, op, lp in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            let list = lp.assumingMemoryBound(to: JustValueList.self)
            let n = justStrWrapLen(o)
            var i = 0
            while i < n { justListAppend(h, &list.pointee, justIntString(h, Int32(i))); i &+= 1 }
            var rest = JustValueList(ptr: nil, count: 0, cap: 0)
            if !justOrdinaryOwnKeys(h, o, [.strings, .symbols], &rest) { justListFree(h, &rest); return -1 }
            var needLength = !justStrWrapHasLength(o)
            for k in 0..<rest.count {
                let v = rest.ptr.unsafelyUnwrapped[k]
                rest.ptr.unsafelyUnwrapped[k] = .undefined
                if needLength && (v.isSymbol || !justAtomIsIndex(justToPropertyKey(h, v))) {
                    justListAppend(h, &list.pointee, justNewStringASCII(h, "length")); needLength = false
                }
                justListAppend(h, &list.pointee, v)
            }
            if needLength { justListAppend(h, &list.pointee, justNewStringASCII(h, "length")) }
            justListFree(h, &rest)
            return 1
        }))
    return UnsafePointer(p)
}()

/// Class-table hook: makes `.string` the String exotic class (called from justInitPayloadClasses).
nonisolated func justInitStringClass(_ t: UnsafeMutablePointer<JustClassInfo>) {
    let p = t + Int(JustClass.string.rawValue)
    p.pointee.exotic = justStringExoticOps
    p.pointee.flags.insert(.exotic)
}
