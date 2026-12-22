// ArrayMutateStack.swift — BLT-10: Array.prototype.push / pop / shift / unshift / splice / toSpliced (ES 23.1.3).
// Generic algorithms over array-likes (indices up to 2^53-1) with a dense fast path for Arrays that are
// `justArrayIsFast` and hole-free in the touched range (then every spec step is an own data-property access, so the
// result is identical). Error order and texts follow jsc (frozen arrays: the first failing Set/Delete names the error).

import Foundation

// MARK: - Fast-path guards

/// No holes among the first `count` elements (kinds ints/numbers promise it; values scans).
@inline(__always) nonisolated func justArrNoHoles(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    if justElemKind(o) != JustElemKind.values { return true }
    let n = Int(justElemCount(o))
    guard let p = justElemPtr(o) else { return true }
    var i = 0
    while i < n { if p[i].isUninitialized { return false }; i &+= 1 }
    return true
}
/// The receiver is a fast, hole-free Array.
@inline(__always) nonisolated func justArrDenseFast(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justArrayIsFast(o) && justArrNoHoles(o)
}

/// Set(O, j, items[j]) for the borrowed argument list (dup'd), at index `at + j`.
@inline(__always) nonisolated func justArrSetArgs(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ at: Int64,
                                                  _ argv: UnsafeMutableRawPointer, _ argc: Int32, from: Int, count: Int) -> Bool {
    var j = 0
    while j < count {
        let v = justArg(argv, argc, from + j); justDup(v)
        if !justArrSet(h, o, at + Int64(j), v) { return false }
        j &+= 1
    }
    return true
}

/// Moves element `from` to `to` (HasProperty ? Set(Get) : DeletePropertyOrThrow). false = exception.
@inline(__always) nonisolated func justArrMove(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ from: Int64, _ to: Int64) -> Bool {
    let has = justArrHas(h, o, from)
    if has < 0 { return false }
    if has == 1 {
        let v = justArrGet(h, o, from)
        if v.isException { return false }
        return justArrSet(h, o, to, v)
    }
    return justArrDelete(h, o, to)
}

// MARK: - push / pop

nonisolated let justArrayPushFn: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    let n = justArgc(argc)
    if justArrIsArrayClass(o) && n > 0 {
        var r: Int64 = 0
        var i = 0
        while i < n {
            let v = justArg(argv, argc, i); justDup(v)
            r = justArrayPush(h, o, v)
            if r < 0 { return JustValue.exception.bits }
            i &+= 1
        }
        if n == 1 { justQuickenPushSite(h, callee) }            // PERF-FIELD-QUICK: this site appends in the loop next time
        return justNumberFromInt64(r).bits
    }
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    if len + Int64(n) > justArrMaxSafe { return justThrow(h, .typeError, .arrayPushTooLong).bits }
    if !justArrSetArgs(h, o, len, argv, argc, from: 0, count: n) { return JustValue.exception.bits }
    if !justArrSetLength(h, o, len + Int64(n)) { return JustValue.exception.bits }
    return justNumberFromInt64(len + Int64(n)).bits
}

nonisolated let justArrayPop: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    if justArrayIsFast(o) {
        let n = Int(justElemCount(o))
        if n > 0 && !justElemPtr(o).unsafelyUnwrapped[n - 1].isUninitialized { return justArrayPopFast(h, o).bits }
    }
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    if len == 0 { return justArrSetLength(h, o, 0) ? JustValue.undefined.bits : JustValue.exception.bits }
    let v = justArrGet(h, o, len - 1)
    if v.isException { return v.bits }
    if !justArrDelete(h, o, len - 1) || !justArrSetLength(h, o, len - 1) { justFree(h, v); return JustValue.exception.bits }
    return v.bits
}

// MARK: - shift / unshift

nonisolated let justArrayShift: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    if justElemCount(o) > 0 && justArrDenseFast(o) {
        var v = JustValue.undefined
        if justArrayReplaceRangeFast(h, o, start: 0, delCount: 1, removed: &v, ins: nil, insCount: 0) { return v.bits }
    }
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    if len == 0 { return justArrSetLength(h, o, 0) ? JustValue.undefined.bits : JustValue.exception.bits }
    let first = justArrGet(h, o, 0)
    if first.isException { return first.bits }
    var k: Int64 = 1
    while k < len {
        if !justArrMove(h, o, k, k - 1) { justFree(h, first); return JustValue.exception.bits }
        k += 1
    }
    if !justArrDelete(h, o, len - 1) || !justArrSetLength(h, o, len - 1) { justFree(h, first); return JustValue.exception.bits }
    return first.bits
}

nonisolated let justArrayUnshift: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    let n = justArgc(argc)
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    if n > 0 {
        if len + Int64(n) > justArrMaxSafe { return justThrow(h, .typeError, .arrayUnshiftTooLong).bits }
        if justArrDenseFast(o) && len + Int64(n) <= Int64(UInt32.max) {
            let ins = argv.assumingMemoryBound(to: JustValue.self)
            var j = 0
            while j < n { justDup(ins[j]); j &+= 1 }
            if justArrayReplaceRangeFast(h, o, start: 0, delCount: 0, removed: nil, ins: ins, insCount: n) {
                return justNumberFromInt64(len + Int64(n)).bits
            }
            j = 0
            while j < n { justFree(h, ins[j]); j &+= 1 }
        }
        var k = len
        while k > 0 {
            if !justArrMove(h, o, k - 1, k + Int64(n) - 1) { return JustValue.exception.bits }
            k -= 1
        }
        if !justArrSetArgs(h, o, 0, argv, argc, from: 0, count: n) { return JustValue.exception.bits }
    }
    if !justArrSetLength(h, o, len + Int64(n)) { return JustValue.exception.bits }
    return justNumberFromInt64(len + Int64(n)).bits
}

// MARK: - splice / toSpliced

/// (actualStart, deleteOrSkipCount) of splice / toSpliced. nil = exception.
@inline(__always) nonisolated func justArrSpliceRange(_ h: JustHeapPtr, _ argv: UnsafeMutableRawPointer, _ argc: Int32,
                                                      _ len: Int64) -> (Int64, Int64)? {
    let n = justArgc(argc)
    guard let start = justArrRelIndex(h, justArg(argv, argc, 0), len, 0) else { return nil }
    if n == 0 { return (start, 0) }
    if n == 1 { return (start, len - start) }
    guard let dc = justToIntegerOrInfinity(h, justArg(argv, argc, 1)) else { return nil }
    return (start, Int64(min(max(dc, 0), Double(len - start))))
}

nonisolated let justArraySplice: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o), let (start, dc) = justArrSpliceRange(h, argv, argc, len) else { return JustValue.exception.bits }
    let itemCount = max(justArgc(argc) - 2, 0)
    if len + Int64(itemCount) - dc > justArrMaxSafe { return justThrow(h, .typeError, .arraySpliceTooLong).bits }
    let av = justArrSpeciesCreateOrDefault(h, o, dc)
    if av.isException { return av.bits }
    // Fast: default species result, dense hole-free receiver; the removed values move straight into the result.
    if av.isUninitialized && justArrDenseFast(o) {
        let buf = UnsafeMutablePointer<JustValue>.allocate(capacity: max(Int(dc), 1))
        defer { buf.deallocate() }
        let ins = (argv + 16).assumingMemoryBound(to: JustValue.self)
        var j = 0
        while j < itemCount { justDup(ins[j]); j &+= 1 }
        if justArrayReplaceRangeFast(h, o, start: Int(start), delCount: Int(dc), removed: buf, ins: ins, insCount: itemCount) {
            return justNewArrayFrom(h, buf, Int(dc), consume: true).bits
        }
        j = 0
        while j < itemCount { justFree(h, ins[j]); j &+= 1 }
    }
    var a: JustValue = av
    if av.isUninitialized {
        guard let p = justArrCreate(h, dc) else { return JustValue.exception.bits }
        a = .obj(p)
    }
    @inline(__always) func fail() -> UInt64 { justFree(h, a); return JustValue.exception.bits }
    let ap = a.objPtr
    var k: Int64 = 0
    while k < dc {
        let has = justArrHas(h, o, start + k)
        if has < 0 { return fail() }
        if has == 1 {
            let v = justArrGet(h, o, start + k)
            if v.isException || !justArrDefine(h, ap, k, v) { return fail() }
        }
        k += 1
    }
    if !justArrSetLength(h, ap, dc) { return fail() }
    let ic = Int64(itemCount)
    if ic < dc {
        k = start
        while k < len - dc { if !justArrMove(h, o, k + dc, k + ic) { return fail() }; k += 1 }
        k = len
        while k > len - dc + ic { if !justArrDelete(h, o, k - 1) { return fail() }; k -= 1 }
    } else if ic > dc {
        k = len - dc
        while k > start { if !justArrMove(h, o, k + dc - 1, k + ic - 1) { return fail() }; k -= 1 }
    }
    if !justArrSetArgs(h, o, start, argv, argc, from: 2, count: itemCount) { return fail() }
    if !justArrSetLength(h, o, len - dc + ic) { return fail() }
    return a.bits
}

nonisolated let justArrayToSpliced: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayToSplicedNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o), let (start, skip) = justArrSpliceRange(h, argv, argc, len) else { return JustValue.exception.bits }
    let ic = Int64(max(justArgc(argc) - 2, 0))
    let newLen = len + ic - skip
    if newLen > justArrMaxSafe { return justThrow(h, .typeError, .arrayLengthExceeds53).bits }
    if newLen > Int64(UInt32.max) { return justThrow(h, .rangeError, .arrayLengthRange).bits }
    let a = justNewArrayObject(h, capacity: Int(clamping: newLen))
    @inline(__always) func fail() -> UInt64 { justFree(h, .obj(a)); return JustValue.exception.bits }
    var i: Int64 = 0
    while i < start {
        let v = justArrGet(h, o, i)
        if v.isException { return fail() }
        _ = justArrayPush(h, a, v); i += 1
    }
    var j = 0
    while j < Int(ic) { let v = justArg(argv, argc, 2 + j); justDup(v); _ = justArrayPush(h, a, v); j &+= 1 }
    var r = start + skip
    while r < len {
        let v = justArrGet(h, o, r)
        if v.isException { return fail() }
        _ = justArrayPush(h, a, v); r += 1
    }
    return JustValue.obj(a).bits
}
