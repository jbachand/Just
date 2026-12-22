// ArrayMutateCopy.swift — BLT-10: Array.prototype.reverse / fill / copyWithin / toReversed / with / at (ES 23.1.3).
// Generic over array-likes; reverse swaps in the element block when the Array is dense and hole-free.

import Foundation

nonisolated let justArrayReverse: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    let o = ov.objPtr
    if justArrDenseFast(o) {
        let n = Int(justElemCount(o))
        if let p = justElemPtr(o) {
            var i = 0, j = n - 1
            while i < j { let t = p[i]; p[i] = p[j]; p[j] = t; i += 1; j -= 1 }
        }
        return ov.bits
    }
    @inline(__always) func fail() -> UInt64 { justFree(h, ov); return JustValue.exception.bits }
    guard let len = justArrLength(h, o) else { return fail() }
    let middle = len / 2
    var lower: Int64 = 0
    while lower != middle {
        let upper = len - lower - 1
        let lowerExists = justArrHas(h, o, lower)
        if lowerExists < 0 { return fail() }
        var lv = JustValue.undefined, uv = JustValue.undefined
        if lowerExists == 1 { lv = justArrGet(h, o, lower); if lv.isException { return fail() } }
        let upperExists = justArrHas(h, o, upper)
        if upperExists < 0 { justFree(h, lv); return fail() }
        if upperExists == 1 { uv = justArrGet(h, o, upper); if uv.isException { justFree(h, lv); return fail() } }
        if lowerExists == 1 && upperExists == 1 {
            if !justArrSet(h, o, lower, uv) { justFree(h, lv); return fail() }
            if !justArrSet(h, o, upper, lv) { return fail() }
        } else if upperExists == 1 {
            if !justArrSet(h, o, lower, uv) || !justArrDelete(h, o, upper) { return fail() }
        } else if lowerExists == 1 {
            if !justArrDelete(h, o, lower) { justFree(h, lv); return fail() }
            if !justArrSet(h, o, upper, lv) { return fail() }
        }
        lower += 1
    }
    return ov.bits
}

nonisolated let justArrayFill: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayFillNullish)
    if ov.isException { return ov.bits }
    let o = ov.objPtr
    @inline(__always) func fail() -> UInt64 { justFree(h, ov); return JustValue.exception.bits }
    let value = justArg(argv, argc, 0)
    guard let len = justArrLength(h, o),
          let k0 = justArrRelIndex(h, justArg(argv, argc, 1), len, 0),
          let final = justArrRelIndex(h, justArg(argv, argc, 2), len, len) else { return fail() }
    // PERF-FILL: a dense Array whose range needs no prototype lookup is filled in its element block.
    if justArrIsArrayClass(o), justArrayFillDense(h, o, Int(k0), Int(final), value) { return ov.bits }
    var k = k0
    while k < final {
        justDup(value)
        if !justArrSet(h, o, k, value) { return fail() }
        k += 1
    }
    return ov.bits
}

nonisolated let justArrayCopyWithin: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayCopyWithinNullish)
    if ov.isException { return ov.bits }
    let o = ov.objPtr
    @inline(__always) func fail() -> UInt64 { justFree(h, ov); return JustValue.exception.bits }
    guard let len = justArrLength(h, o),
          var to = justArrRelIndex(h, justArg(argv, argc, 0), len, 0),
          var from = justArrRelIndex(h, justArg(argv, argc, 1), len, 0),
          let final = justArrRelIndex(h, justArg(argv, argc, 2), len, len) else { return fail() }
    var count = min(final - from, len - to)
    var dir: Int64 = 1
    if from < to && to < from + count { dir = -1; from += count - 1; to += count - 1 }
    while count > 0 {
        if !justArrMove(h, o, from, to) { return fail() }
        from += dir; to += dir; count -= 1
    }
    return ov.bits
}

nonisolated let justArrayToReversed: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayToReversedNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    if len > Int64(UInt32.max) { return justThrow(h, .rangeError, .arrayLengthRange).bits }
    let a = justNewArrayObject(h, capacity: Int(clamping: len))
    var k: Int64 = 0
    while k < len {
        let v = justArrGet(h, o, len - k - 1)
        if v.isException { justFree(h, .obj(a)); return v.bits }
        _ = justArrayPush(h, a, v)
        k += 1
    }
    return JustValue.obj(a).bits
}

/// ToIntegerOrInfinity(index), negative counted from len. nil = exception.
@inline(__always) nonisolated func justArrActualIndex(_ h: JustHeapPtr, _ v: JustValue, _ len: Int64) -> Double? {
    let rel: Double
    if v.isInt { rel = Double(v.int32) } else { guard let r = justToIntegerOrInfinity(h, v) else { return nil }; rel = r }
    return rel >= 0 ? rel : Double(len) + rel
}

nonisolated let justArrayWith: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayWithNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o), let actual = justArrActualIndex(h, justArg(argv, argc, 0), len) else {
        return JustValue.exception.bits
    }
    if actual >= Double(len) || actual < 0 { return justThrow(h, .rangeError, .arrayIndexOutOfRange).bits }
    if len > Int64(UInt32.max) { return justThrow(h, .rangeError, .arrayLengthRange).bits }
    let at = Int64(actual)
    let value = justArg(argv, argc, 1)
    let a = justNewArrayObject(h, capacity: Int(clamping: len))
    var k: Int64 = 0
    while k < len {
        var v: JustValue
        if k == at { v = value; justDup(v) } else {
            v = justArrGet(h, o, k)
            if v.isException { justFree(h, .obj(a)); return v.bits }
        }
        _ = justArrayPush(h, a, v)
        k += 1
    }
    return JustValue.obj(a).bits
}

nonisolated let justArrayAt: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayAtNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o), let k = justArrActualIndex(h, justArg(argv, argc, 0), len) else {
        return JustValue.exception.bits
    }
    if k < 0 || k >= Double(len) { return JustValue.undefined.bits }
    return justArrGet(h, o, Int64(k)).bits
}
