// ObjectStaticsIter.swift — BLT-02: the Object statics that walk keys or iterables: values / entries, assign,
// fromEntries, groupBy. Iteration uses CORE-19's two-slot records (VM/Iteration.swift): justForOfStart/Step for the
// stepping (array / string fast paths included), justIteratorCloseOnThrow when the body throws.

import Foundation

/// Object.values (magic 0) / Object.entries (magic 1): EnumerableOwnProperties (ES 7.3.23).
nonisolated let justObjectValuesEntries: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let entries = justMagic(callee) != 0
    let v = justArg(argv, argc, 0)
    if v.isUndefinedOrNull {
        return justThrow(h, .typeError, entries ? JustMsg.objectEntriesNullish : .objectValuesNullish).bits
    }
    let ov = justObjToObject(h, v)
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    // PERF-OBJ: a plain object whose own properties are all cwe data: the enum cache lists the keys in
    // [[OwnPropertyKeys]] order and each value is its slot (no getter can run, nothing can change in between).
    if o.pointee.classID == JustClass.object.rawValue, let c = justEnumCache(h, o),
       justEnumCacheOwn(c) & JustEnumOwn.plainData != 0 {
        let l = justEnumCacheKeys(c)
        let n = Int(l.pointee.count)
        let lk = justKeyListKeys(l)
        let s = o.pointee.shape
        let out = justNewArrayObject(h, capacity: 0)
        if n == 0 { return JustValue.obj(out).bits }
        // With only named enumerable string properties, the cached key order is slot order.
        // Symbols and numeric keys still need the cached key-to-slot lookup.
        let inSlotOrder = justEnumCacheOwn(c) == JustEnumOwn.plainData
        justFillDenseElements(h, out, n) { dest in
            var kind: UInt64 = 0
            for k in 0..<n {
                let key = lk[k]
                let slot = inSlotOrder ? k : Int(justShapeFind(s, justToPropertyKey(h, key)))
                let value = justDupped(justSlot(o, slot).pointee)
                if entries {
                    var pair = (justDupped(key), value)
                    dest[k] = withUnsafePointer(to: &pair) {
                        $0.withMemoryRebound(to: JustValue.self, capacity: 2) { justNewArrayFrom(h, $0, 2, consume: true) }
                    }
                } else {
                    dest[k] = value
                    kind = max(kind, justElemKindFor(value))
                }
            }
            return entries ? 2 : kind
        }
        return JustValue.obj(out).bits
    }
    var keys = JustValueList(ptr: nil, count: 0, cap: 0)
    guard justOwnKeys(h, o, [.strings], &keys) else { return justExc }
    defer { justListFree(h, &keys) }
    // An object without exotic ops: an own data descriptor's value IS [[Get]]'s answer (no second lookup).
    let ordinary = h.pointee.classes[Int(o.pointee.classID)].exotic == nil
    var out = JustValueList(ptr: nil, count: 0, cap: 0)
    for i in 0..<keys.count {
        let kv = keys.ptr.unsafelyUnwrapped[i]
        let a = justToPropertyKey(h, kv)
        var d = JustPropDesc()
        let r = justGetOwn(h, o, a, &d)
        if r < 0 { justListFree(h, &out); return justExc }
        if r == 0 { continue }
        if d.flags & JP.enumerable == 0 { justFreePropDesc(h, &d); continue }
        var val: JustValue
        if ordinary && d.flags & JP.hasValue != 0 {
            val = d.value; d.value = .undefined
            justFreePropDesc(h, &d)
        } else {
            justFreePropDesc(h, &d)
            val = justGet(h, o, a)
            if val.isException { justListFree(h, &out); return justExc }
        }
        if entries {
            var pair = (justDupped(kv), val)
            val = withUnsafePointer(to: &pair) { $0.withMemoryRebound(to: JustValue.self, capacity: 2) { justNewArrayFrom(h, $0, 2, consume: true) } }
        }
        justListAppend(h, &out, val)
    }
    return justObjListToArray(h, &out).bits
}

/// Object.assign (ES 20.1.2.1).
nonisolated let justObjectAssign: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let t = justArg(argv, argc, 0)
    if t.isUndefinedOrNull { return justThrow(h, .typeError, .objectAssignNullish).bits }
    let tv = justObjToObject(h, t)
    if tv.isException { return justExc }
    let to = tv.objPtr
    let n = justArgc(argc)
    var i = 1
    while i < n {
        let s = justArg(argv, argc, i)
        i += 1
        if s.isUndefinedOrNull { continue }
        let fv = justObjToObject(h, s)
        if fv.isException { justFree(h, tv); return justExc }
        let from = fv.objPtr
        if justAssignAdoptFast(h, to, from) { justFree(h, fv); continue }   // PERF-OBJ
        let ordinary = h.pointee.classes[Int(from.pointee.classID)].exotic == nil
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        var ok: Bool
        if let (done, l) = justAssignFromPlainFast(h, to, from) {
            if done == Int(l.pointee.count) { justFree(h, fv); continue }   // PERF-OBJCREATE: every key was a plain write
            // PERF-SPREAD: the source's own keys are its cached cwe-data strings; the first `done` were plain slot
            // writes / adds. The rest (if any) go through the generic steps below, from a copy of the key list.
            let lk = justKeyListKeys(l)
            for j in done..<Int(l.pointee.count) { justDup(lk[j]); justListAppend(h, &keys, lk[j]) }
            ok = true
        } else {
            ok = justOwnKeys(h, from, [.strings, .symbols], &keys)
        }
        var k = 0
        while ok && k < keys.count {
            let a = justToPropertyKey(h, keys.ptr.unsafelyUnwrapped[k])
            k += 1
            var d = JustPropDesc()
            let r = justGetOwn(h, from, a, &d)
            if r < 0 { ok = false; break }
            if r == 0 { continue }
            if d.flags & JP.enumerable == 0 { justFreePropDesc(h, &d); continue }
            let val: JustValue
            if ordinary && d.flags & JP.hasValue != 0 {
                val = d.value; d.value = .undefined
                justFreePropDesc(h, &d)
            } else {
                justFreePropDesc(h, &d)
                val = justGet(h, from, a)
                if val.isException { ok = false; break }
            }
            if justSet(h, to, a, val, flags: JP.throwFlag) < 0 { ok = false }
        }
        justListFree(h, &keys)
        justFree(h, fv)
        if !ok { justFree(h, tv); return justExc }
    }
    return tv.bits
}

/// Frees an iterator record's two slots.
@inline(__always) nonisolated private func justObjRecordFree(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>) {
    let a = p.pointee, b = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    justFree(h, a); justFree(h, b)
}

/// Object.fromEntries (ES 20.1.2.7) via AddEntriesFromIterable.
nonisolated let justObjectFromEntries: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let it = justArg(argv, argc, 0)
    if it.isUndefinedOrNull { return justThrowNotAnObject(h, it).bits }
    let res = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    var rec: (JustValue, JustValue) = (.undefined, .undefined)
    let ok = withUnsafeMutableBytes(of: &rec) { raw -> Bool in
        let p = raw.baseAddress!.assumingMemoryBound(to: JustValue.self)
        guard justForOfStart(h, p, justDupped(it)) else { justObjRecordFree(h, p); return false }
        var e = JustValue.undefined
        while true {
            let r = justForOfStep(h, p, &e)
            if r < 0 { justObjRecordFree(h, p); return false }     // the iterator itself threw: no close
            if r == 0 { return true }
            guard e.isObj else {
                justFree(h, e)
                _ = justThrow(h, .typeError, .fromEntriesNotObject)
                justIteratorCloseOnThrow(h, p); return false
            }
            let k = justGetIndex(h, e.objPtr, 0)
            if k.isException { justFree(h, e); justIteratorCloseOnThrow(h, p); return false }
            let v = justGetIndex(h, e.objPtr, 1)
            justFree(h, e)
            if v.isException { justFree(h, k); justIteratorCloseOnThrow(h, p); return false }
            let a = justObjKey(h, k)
            justFree(h, k)
            guard let a else { justFree(h, v); justIteratorCloseOnThrow(h, p); return false }
            _ = justDefineValue(h, res, a, v, flags: JP.cwe)        // CreateDataPropertyOrThrow: cannot fail here
        }
    }
    if !ok { justFree(h, .obj(res)); return justExc }
    return JustValue.obj(res).bits
}

/// Object.groupBy (ES 20.1.2.12, GroupBy with property keys). The groups are kept directly as the result's own
/// properties (a fresh null-prototype ordinary object): [[OwnPropertyKeys]] then gives the spec's final order.
nonisolated let justObjectGroupBy: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let items = justArg(argv, argc, 0), cb = justArg(argv, argc, 1)
    if items.isUndefinedOrNull { return justThrow(h, .typeError, .groupByNullish).bits }
    guard justIsCallable(h, cb) else { return justThrow(h, .typeError, .groupByNotFunction).bits }
    let res = justNewObject(h, proto: nil)
    var rec: (JustValue, JustValue) = (.undefined, .undefined)
    let ok = withUnsafeMutableBytes(of: &rec) { raw -> Bool in
        let p = raw.baseAddress!.assumingMemoryBound(to: JustValue.self)
        if (items.isObj && justArrayIterFast(h, items.objPtr)) || (items.isString && justStringIterFast(h)) {
            _ = justForOfStart(h, p, justDupped(items))
        } else {
            // GetIterator with JSC's own text for a missing @@iterator.
            let m = justGetV(h, items, JA.symIterator)
            if m.isException { return false }
            guard justIsCallable(h, m) else { justFree(h, m); _ = justThrow(h, .typeError, .groupByNotIterable); return false }
            let itv = justCall(h, m, items, nil, 0)
            justFree(h, m)
            if itv.isException { return false }
            guard itv.isObj else { justFree(h, itv); _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
            let next = justGet(h, itv.objPtr, JA.next)
            if next.isException { justFree(h, itv); return false }
            p.pointee = itv; (p + 1).pointee = next
        }
        var v = JustValue.undefined
        var k: Int32 = 0
        while true {
            let r = justForOfStep(h, p, &v)
            if r < 0 { justObjRecordFree(h, p); return false }
            if r == 0 { return true }
            let kv = justCall2(h, cb, .undefined, v, justNumber(Double(k)))
            k &+= 1
            if kv.isException { justFree(h, v); justIteratorCloseOnThrow(h, p); return false }
            let a = justObjKey(h, kv)
            justFree(h, kv)
            guard let a else { justFree(h, v); justIteratorCloseOnThrow(h, p); return false }
            let i = justShapeFind(res.pointee.shape, a)
            if i >= 0 {
                if justArrayPush(h, justSlot(res, Int(i)).pointee.objPtr, v) < 0 { justIteratorCloseOnThrow(h, p); return false }
            } else {
                var one = v
                let arr = justNewArrayFrom(h, &one, 1, consume: true)
                _ = justDefineValue(h, res, a, arr, flags: JP.cwe)
            }
        }
    }
    if !ok { justFree(h, .obj(res)); return justExc }
    return JustValue.obj(res).bits
}
