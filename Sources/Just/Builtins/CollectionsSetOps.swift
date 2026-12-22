// CollectionsSetOps.swift — BLT-16: Set.prototype.union / intersection / difference / symmetricDifference /
// isSubsetOf / isSupersetOf / isDisjointFrom (ES2025 24.2.4, GetSetRecord + GetIteratorFromMethod).
// Fast paths are guarded by identity: `other.has` is the built-in Map/Set `has` (a direct table probe) and the
// `keys()` iterator is a native Set iterator whose `next` is the built-in (a direct table walk). Every user-visible
// Get/Call of the spec still happens, in order.

import Foundation

nonisolated struct JustSetRec {
    var obj: JustValue          // borrowed
    var size: Double
    var has: JustValue          // owned
    var keys: JustValue         // owned
    var hasFast: Bool
}

nonisolated private let justSetOpNames: [StaticString] =
    ["union", "intersection", "difference", "symmetricDifference", "isSubsetOf", "isSupersetOf", "isDisjointFrom"]

/// GetSetRecord(obj). nil = exception.
nonisolated func justSetRecord(_ h: JustHeapPtr, _ other: JustValue, op: Int) -> JustSetRec? {
    guard other.isObj else {
        _ = justThrow(h, .typeError, "Set operation expects first argument to be an object"); return nil
    }
    let raw = justGet(h, other.objPtr, JA.size)
    if raw.isException { return nil }
    let n = justToNumber(h, raw)
    justFree(h, raw)
    guard let num = n else { return nil }
    if num.isNaN { _ = justThrow(h, .typeError, "Set operation expects first argument to have non-NaN 'size' property"); return nil }
    let size = num.rounded(.towardZero)
    if size < 0 { _ = justThrow(h, .rangeError, "Set operation expects first argument to have non-negative 'size' property"); return nil }
    let name = justSetOpNames[op].description
    let has = justGet(h, other.objPtr, JA.has)
    if has.isException { return nil }
    guard justIsCallable(h, has) else {
        justFree(h, has); _ = justThrow(h, .typeError, "Set.prototype.\(name) expects other.has to be callable"); return nil
    }
    let keys = justGet(h, other.objPtr, JA.keys)
    if keys.isException { justFree(h, has); return nil }
    guard justIsCallable(h, keys) else {
        justFree(h, has); justFree(h, keys); _ = justThrow(h, .typeError, "Set.prototype.\(name) expects other.keys to be callable"); return nil
    }
    let oc = other.objPtr.pointee.classID
    let fast = (oc == JustClass.set.rawValue && justIsNativeFn(has, justSetHasFn)) || (oc == JustClass.map.rawValue && justIsNativeFn(has, justMapHasFn))
    return JustSetRec(obj: other, size: size, has: has, keys: keys, hasFast: fast)
}

/// ToBoolean(Call(rec.has, rec.obj, v)); `v` borrowed. 1 / 0 / -1 exception.
@inline(__always) nonisolated func justSetRecHas(_ h: JustHeapPtr, _ rec: JustSetRec, _ v: JustValue) -> Int32 {
    if rec.hasFast { return justMapFind(h, justMapTable(rec.obj.objPtr), v) >= 0 ? 1 : 0 }
    let r = justCall1(h, rec.has, rec.obj, v)
    if r.isException { return -1 }
    let b = justToBoolean(r)
    justFree(h, r)
    return b ? 1 : 0
}

/// GetIteratorFromMethod(rec.obj, rec.keys) into the record slots; `fast` = a native Set iterator with the built-in
/// `next` (walked directly). false = exception.
nonisolated func justSetRecKeys(_ h: JustHeapPtr, _ rec: JustSetRec, _ p: UnsafeMutablePointer<JustValue>, fast: inout Bool) -> Bool {
    let it = justCall(h, rec.keys, rec.obj, nil, 0)
    if it.isException { return false }
    guard it.isObj else { justFree(h, it); _ = justColThrowGeneric(h); return false }
    let next = justGet(h, it.objPtr, JA.next)
    if next.isException { justFree(h, it); return false }
    guard justIsCallable(h, next) else { justFree(h, it); justFree(h, next); _ = justColThrowGeneric(h); return false }
    fast = it.objPtr.pointee.classID == JustClass.setIterator.rawValue && justIsNativeFn(next, justColIterNext)
        && justNativeMetaOf(next.objPtr).magic == 1 && justMapIterKind(it.objPtr) != JustIterKind.entries
    p.pointee = it; (p + 1).pointee = next
    return true
}

/// IteratorStepValue on the keys record. 1 = `v` (owned), 0 = done (record released), -1 = exception (record released).
@inline(__always) nonisolated func justSetRecStep(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, fast: Bool, _ v: inout JustValue) -> Int32 {
    if fast {
        guard let e = justMapIteratorNext(h, p.pointee.objPtr) else { justColDropRecord(h, p); return 0 }
        v = e.pointee.key; justDup(v)
        return 1
    }
    let r = justForOfStep(h, p, &v)
    if r < 0 { justColDropRecord(h, p) }
    return r
}

nonisolated private func justSetNew(_ h: JustHeapPtr) -> JustValue { justNewMapObject(h, proto: justIntrinsicObject(h, .setProto), class: .set) }

nonisolated private func justSetCopy(_ h: JustHeapPtr, _ src: UnsafeMutablePointer<JustMapTable>) -> JustValue {
    let r = justSetNew(h)
    let t = justMapTable(r.objPtr)
    var idx: Int32 = 0
    while let e = justMapNext(src, &idx) { let k = e.pointee.key; justDup(k); justMapSet(h, t, key: k, value: .undefined) }
    return r
}

/// Walks `o`'s table live (the table is pinned: user `has` code may mutate it) calling `visit(key)` with an owned dup
/// until it returns non-zero. Returns that value (-1 = exception).
nonisolated private func justSetEachOwn(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, _ rec: JustSetRec,
                                        _ result: UnsafeMutablePointer<JustMapTable>?, _ mode: Int) -> Int32 {
    // mode 0: intersection (add if has), 1: difference (delete if has), 2: isSubsetOf (false if !has), 3: isDisjointFrom (false if has)
    t.pointee.iterating &+= 1
    defer { t.pointee.iterating &-= 1 }
    var idx: Int32 = 0
    while let e = justMapNext(t, &idx) {
        let k = e.pointee.key
        justDup(k)
        let r = justSetRecHas(h, rec, k)
        if r < 0 { justFree(h, k); return -1 }
        switch mode {
        case 0:
            if r == 1, let res = result, justMapFind(h, res, k) < 0 { justMapSet(h, res, key: k, value: .undefined) } else { justFree(h, k) }
        case 1:
            if r == 1, let res = result { _ = justMapDelete(h, res, k) }
            justFree(h, k)
        case 2:
            justFree(h, k)
            if r == 0 { return 2 }
        default:
            justFree(h, k)
            if r == 1 { return 2 }
        }
    }
    return 0
}

nonisolated let justSetOp: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let op = Int(justMagic(callee))
    guard let o = justColThis(h, this, .set) else { return JustValue.exception.bits }
    guard let rec = justSetRecord(h, justArg(argv, argc, 0), op: op) else { return JustValue.exception.bits }
    defer { justFree(h, rec.has); justFree(h, rec.keys) }
    let t = justMapTable(o)
    let thisSize = Double(t.pointee.live)
    @inline(__always) func fail() -> UInt64 { JustValue.exception.bits }
    switch op {
    case 4, 6:                                                    // isSubsetOf, isDisjointFrom
        if op == 4 {
            if thisSize > rec.size { return JustValue.falseValue.bits }
        } else if thisSize > rec.size { return justSetKeysScan(h, t, rec, stopWhenIn: true) }
        let r = justSetEachOwn(h, t, rec, nil, op == 4 ? 2 : 3)
        return r < 0 ? fail() : JustValue.bool(r == 0).bits
    case 5:                                                       // isSupersetOf
        if thisSize < rec.size { return JustValue.falseValue.bits }
        return justSetKeysScan(h, t, rec, stopWhenIn: false)
    default:
        break
    }
    let result = op == 1 ? justSetNew(h) : justSetCopy(h, t)          // intersection starts empty, the rest from `this`
    let rt = justMapTable(result.objPtr)
    if op == 1 || op == 2 {
        // intersection / difference: iterate `this` when it is not larger than `other`, else other's keys
        if thisSize <= rec.size {
            if justSetEachOwn(h, t, rec, rt, op == 1 ? 0 : 1) < 0 { justFree(h, result); return fail() }
            return result.bits
        }
    }
    var fast = false
    let ok = justColWithRecord(h) { p -> Bool in
        guard justSetRecKeys(h, rec, p, fast: &fast) else { return false }
        var v = JustValue.undefined
        while true {
            let r = justSetRecStep(h, p, fast: fast, &v)
            if r < 0 { return false }
            if r == 0 { return true }
            switch op {
            case 0:                                               // union
                justMapSet(h, rt, key: v, value: .undefined)
            case 1:                                               // intersection
                if justMapFind(h, t, v) >= 0, justMapFind(h, rt, v) < 0 { justMapSet(h, rt, key: v, value: .undefined) } else { justFree(h, v) }
            case 2:                                               // difference
                _ = justMapDelete(h, rt, v); justFree(h, v)
            default:                                              // symmetricDifference
                let inResult = justMapFind(h, rt, v) >= 0
                if justMapFind(h, t, v) >= 0 {
                    if inResult { _ = justMapDelete(h, rt, v) }
                    justFree(h, v)
                } else if !inResult { justMapSet(h, rt, key: v, value: .undefined) } else { justFree(h, v) }
            }
        }
    }
    if !ok { justFree(h, result); return fail() }
    return result.bits
}

/// isSupersetOf (`stopWhenIn` false: false as soon as a key of `other` is missing from `this`) and the larger-`this`
/// branch of isDisjointFrom (`stopWhenIn` true: false as soon as a key of `other` is in `this`). IteratorClose on exit.
nonisolated private func justSetKeysScan(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustMapTable>, _ rec: JustSetRec, stopWhenIn: Bool) -> UInt64 {
    var fast = false
    return justColWithRecord(h) { p -> UInt64 in
        guard justSetRecKeys(h, rec, p, fast: &fast) else { return JustValue.exception.bits }
        var v = JustValue.undefined
        while true {
            let r = justSetRecStep(h, p, fast: fast, &v)
            if r < 0 { return JustValue.exception.bits }
            if r == 0 { return JustValue.trueValue.bits }
            let present = justMapFind(h, t, v) >= 0
            justFree(h, v)
            if present == stopWhenIn {
                return justForOfClose(h, p) ? JustValue.falseValue.bits : JustValue.exception.bits
            }
        }
    }
}
