// CollectionsGroup.swift — BLT-16: Map.groupBy (ES2024 GroupBy, key coercion "zero") and Map.prototype.getOrInsert /
// getOrInsertComputed (upsert). Texts are JSC's.

import Foundation

nonisolated let justMapGroupBy: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let items = justArg(argv, argc, 0), cb = justArg(argv, argc, 1)
    if items.isUndefinedOrNull {
        return justThrow(h, .typeError, "Map.groupBy requires that the first argument not be null or undefined").bits
    }
    guard justIsCallable(h, cb) else {
        return justThrow(h, .typeError, "Map.groupBy requires that the second argument must be a function").bits
    }
    let result = justNewMapObject(h, proto: justIntrinsicObject(h, .mapProto), class: .map)
    let t = justMapTable(result.objPtr)
    let ok = justColWithRecord(h) { p -> Bool in
        guard justColGetIterator(h, items, p, text: "Map.groupBy requires that the property of the first argument, items[Symbol.iterator] be a function") else { return false }
        var v = JustValue.undefined
        var k: Double = 0
        while true {
            let r = justForOfStep(h, p, &v)
            if r < 0 { justColDropRecord(h, p); return false }
            if r == 0 { return true }
            let key = justCall2(h, cb, .undefined, v, justNumber(k))
            if key.isException { justFree(h, v); justIteratorCloseOnThrow(h, p); return false }
            k += 1
            let i = justMapFind(h, t, key)
            if i >= 0 {
                justFree(h, key)
                _ = justArrayPush(h, t.pointee.entries.unsafelyUnwrapped[Int(i)].value.objPtr, v)
            } else {
                let arr = justNewArray(h, capacity: 4)
                _ = justArrayPush(h, arr.objPtr, v)
                justMapSet(h, t, key: key, value: arr)
            }
        }
    }
    if !ok { justFree(h, result); return JustValue.exception.bits }
    return result.bits
}

nonisolated let justMapGetOrInsert: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .map) else { return JustValue.exception.bits }
    let t = justMapTable(o)
    let key = justArg(argv, argc, 0)
    let i = justMapFind(h, t, key)
    if i >= 0 { let v = t.pointee.entries.unsafelyUnwrapped[Int(i)].value; justDup(v); return v.bits }
    let v = justArg(argv, argc, 1)
    justDup(key); justDup(v); justDup(v)
    justMapSet(h, t, key: key, value: v)
    return v.bits
}

nonisolated let justMapGetOrInsertComputed: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .map) else { return JustValue.exception.bits }
    let cb = justArg(argv, argc, 1)
    guard justIsCallable(h, cb) else {
        return justThrow(h, .typeError, "Map.prototype.getOrInsertComputed requires the callback argument to be callable.").bits
    }
    let t = justMapTable(o)
    var key = justArg(argv, argc, 0)
    let i = justMapFind(h, t, key)
    if i >= 0 { let v = t.pointee.entries.unsafelyUnwrapped[Int(i)].value; justDup(v); return v.bits }
    if key.isDouble && key.dbl == 0 { key = .int(0) }                    // CanonicalizeKeyedCollectionKey
    let v = justCall1(h, cb, .undefined, key)
    if v.isException { return v.bits }
    justDup(key); justDup(v)                                              // the callback may have added the key: set replaces
    justMapSet(h, t, key: key, value: v)
    return v.bits
}
