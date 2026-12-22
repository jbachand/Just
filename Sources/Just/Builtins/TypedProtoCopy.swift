// TypedProtoCopy.swift — BLT-13: %TypedArray%.prototype.copyWithin / set / slice / subarray / sort / toSorted
// (ES 23.2.3.6, .26, .27, .29, .31, .35), written from the spec with jsc's texts and check order.
//
// sort with a comparator reuses BLT-10's JustArrSorter (jsc's comparator call sequence is the same for typed arrays
// as for Arrays: binary insertion below 8, powersort runs above; a boolean result means `!b`, as Array's); the
// default order is numeric (-0 before +0, NaN last, BigInt by value) on the raw elements, no JS.

import Foundation

// MARK: - copyWithin (23.2.3.6)

nonisolated let justTACopyWithin: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let L = Int64(len)
    guard let to = justRelativeIndex(h, justArg(argv, argc, 0), length: L, default: 0),
          let from = justRelativeIndex(h, justArg(argv, argc, 1), length: L, default: 0),
          let end = justRelativeIndex(h, justArg(argv, argc, 2), length: L, default: L) else { return JustValue.exception.bits }
    let count = min(end - from, L - to)
    if count > 0 {
        let cur = justTALen(o)
        if cur < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
        let sh = JustTAKind.shift(justTAKind(o))
        let limit = cur << sh
        let fromB = Int(from) << sh, toB = Int(to) << sh, bytes = Int(count) << sh
        let p = justTAData(o)
        // count clamped to what is still in bounds after the conversions (jsc; ES2025 23.2.3.6 step 17)
        let n = min(bytes, limit - fromB, limit - toB)
        if n > 0 { memmove(p + toB, p + fromB, n) }
    }
    justDup(JustValue(bits: this))
    return this
}

// MARK: - set (23.2.3.26)

nonisolated let justTASetMethod: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let t = justTAThis(h, this) else { return JustValue.exception.bits }
    if justArgc(argc) == 0 { return justTAThrow(h, .typeError, JustTAText.setNoArgument) }
    guard let off = justToIntegerOrInfinity(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    if off < 0 { return justTAThrow(h, .rangeError, JustTAText.setOffsetNegative) }
    let source = justArg(argv, argc, 0)
    if justIsTypedArray(source) {
        // SetTypedArrayFromTypedArray
        let tl = justTALen(t)
        if tl < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
        let s = source.objPtr
        let sl = justTALen(s)
        if sl < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
        if JustTAKind.isBigInt(justTAKind(t)) != JustTAKind.isBigInt(justTAKind(s)) {
            return justTAThrow(h, .typeError, JustTAText.setContent)
        }
        if off == .infinity || Double(sl) + off > Double(tl) { return justTAThrow(h, .rangeError, JustTAText.setRange) }
        justTACopyElements(s, 0, t, Int(off), sl, sequential: false)
        return JustValue.undefined.bits
    }
    // SetTypedArrayFromArrayLike
    let tl = justTALen(t)
    if tl < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    if source.isUndefinedOrNull { return justThrowNotAnObject(h, source).bits }      // jsc: "null is not an object"
    let sv = justToObject(h, source)
    if sv.isException { return sv.bits }
    defer { justFree(h, sv) }
    guard let sl = justTALengthOfArrayLike(h, sv.objPtr) else { return JustValue.exception.bits }
    if off == .infinity || Double(sl) + off > Double(tl) { return justTAThrow(h, .rangeError, JustTAText.setRange) }
    let base = Int(off)
    for k in 0..<sl {
        let v = justTAGetIndexed(h, sv.objPtr, k)
        if v.isException { return v.bits }
        let ok = justTASet(h, t, base + k, v)
        justFree(h, v)
        if !ok { return JustValue.exception.bits }
    }
    return JustValue.undefined.bits
}

// MARK: - slice (23.2.3.27)

nonisolated let justTASlice: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let L = Int64(len)
    guard let start = justRelativeIndex(h, justArg(argv, argc, 0), length: L, default: 0),
          var end = justRelativeIndex(h, justArg(argv, argc, 1), length: L, default: L) else { return JustValue.exception.bits }
    var count = Int(max(end - start, 0))
    let a = justTASpeciesCreate(h, o, length: count)
    if a.isException { return a.bits }
    if count > 0 {
        let cur = justTALen(o)
        if cur < 0 { justFree(h, a); return justTAThrow(h, .typeError, JustTAText.detached) }
        end = min(end, Int64(cur))
        count = Int(max(end - start, 0))
        let al = justTALen(a.objPtr)
        justTACopyElements(o, Int(start), a.objPtr, 0, min(count, max(al, 0)), sequential: true)
    }
    return a.bits
}

// MARK: - subarray (23.2.3.29)

nonisolated let justTASubarray: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justTAThis(h, this) else { return JustValue.exception.bits }
    let srcLen = Int64(max(justTALen(o), 0))
    guard let start = justRelativeIndex(h, justArg(argv, argc, 0), length: srcLen, default: 0) else { return JustValue.exception.bits }
    let ev = justArg(argv, argc, 1)
    var newLength: Int? = nil
    if !(justTAIsLengthTracking(o) && ev.isUndefined) {
        guard let end = justRelativeIndex(h, ev, length: srcLen, default: srcLen) else { return JustValue.exception.bits }
        newLength = Int(max(end - start, 0))
    }
    if justTALen(o) < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }      // jsc: after the conversions
    let sh = JustTAKind.shift(justTAKind(o))
    let begin = justViewRecord(o).pointee.byteOffset + (Int(start) << sh)
    return justTASpeciesCreate(h, o, length: 0, view: (justTABuffer(o), begin, newLength)).bits
}

// MARK: - sort / toSorted (23.2.3.29, .35)

/// Numeric order with -0 < +0 and NaN last.
@inline(__always) nonisolated private func justTALess(_ a: Double, _ b: Double) -> Bool {
    if a.isNaN { return false }
    if b.isNaN { return true }
    if a < b { return true }
    if a > b { return false }
    return a == 0 && a.sign == .minus && b.sign == .plus
}

/// Sorts `n` raw elements of kind `k` at `p` in place (no JS).
nonisolated func justTASortRaw(_ k: Int, _ p: UnsafeMutableRawPointer, _ n: Int) {
    if n < 2 { return }
    let sh = JustTAKind.shift(k)
    switch k {
    case JustTAKind.bigInt64:
        var v = (0..<n).map { Int64(bitPattern: justTALoadRaw(k, p + ($0 << sh))) }
        v.sort()
        for i in 0..<n { justTAStoreRaw(k, p + (i << sh), UInt64(bitPattern: v[i])) }
    case JustTAKind.bigUint64:
        var v = (0..<n).map { justTALoadRaw(k, p + ($0 << sh)) }
        v.sort()
        for i in 0..<n { justTAStoreRaw(k, p + (i << sh), v[i]) }
    default:
        var v = (0..<n).map { justTALoadDouble(k, p + ($0 << sh)) }
        v.sort(by: justTALess)
        for i in 0..<n { justTAStoreRaw(k, p + (i << sh), justTAEncodeNumber(k, v[i])) }
    }
}

/// magic 0 sort (in place), 1 toSorted.
nonisolated let justTASort: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let copy = justMagic(callee) == 1
    let fn = justArg(argv, argc, 0)
    if !fn.isUndefined && !justIsCallable(h, fn) {
        return justTAThrowMethod(h, copy ? "toSorted" : "sort", JustTAText.comparatorSuffix)
    }
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let kind = justTAKind(o)
    var target = o
    var result = JustValue(bits: this)
    if copy {
        result = justNewTypedArray(h, kind: kind, length: len)
        if result.isException { return result.bits }
        target = result.objPtr
        justTACopyElements(o, 0, target, 0, len, sequential: false)
    } else {
        justDup(result)
    }
    if fn.isUndefined {
        if len > 1 { justTASortRaw(kind, justTAData(target), len) }
        return result.bits
    }
    // SortIndexedProperties with the comparator: read every value, sort a permutation, write back with [[Set]].
    let vals = UnsafeMutablePointer<JustValue>.allocate(capacity: max(len, 1))
    for k in 0..<len { vals[k] = justTAGet(h, target, k) }
    defer {
        for k in 0..<len { justFree(h, vals[k]) }
        vals.deallocate()
    }
    let perm = UnsafeMutablePointer<Int>.allocate(capacity: max(len, 1))
    defer { perm.deallocate() }
    for k in 0..<len { perm[k] = k }
    var sorter = JustArrSorter(h: h, vals: vals, keys: nil, fn: fn)
    defer { sorter.dispose() }
    if !sorter.sort(perm, len) { justFree(h, result); return JustValue.exception.bits }
    for k in 0..<len where !justTASet(h, target, k, vals[perm[k]]) { justFree(h, result); return JustValue.exception.bits }
    return result.bits
}
