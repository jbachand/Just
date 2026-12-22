// ArrayIterateSearch.swift — BLT-11: Array.prototype.indexOf / lastIndexOf / includes, slice, concat, flat, flatMap
// (ES 23.1.3). indexOf/lastIndexOf skip holes (HasProperty) and compare with IsStrictlyEqual; includes reads every
// index (Get) with SameValueZero. A zero length answers before fromIndex is converted (captured). flat/flatMap run
// FlattenIntoArray on an explicit stack (no Swift recursion per nesting level).

import Foundation

// MARK: - indexOf / lastIndexOf / includes (magic 0 / 1 / 2)

/// A packed integer Array contains an own int32 data property at every index. Test the
/// representation after converting fromIndex: user code can change the Array or its length.
/// Once guarded, no operation in the scan calls JS or invalidates the element storage.
private nonisolated func justSearchPackedInts(_ array: JustValue, _ target: JustValue, _ length: Int64,
                                              from start: Int64, method: Int16) -> JustValue? {
    guard justElemKind(array.objPtr) == JustElemKind.ints,
          let count = justPackedArrayCount(array), Int64(count) == length else { return nil }
    let absent = method == 2 ? JustValue.falseValue : .int(-1)
    let needle: UInt64
    if target.isInt {
        needle = target.bits
    } else {
        // IsStrictlyEqual and SameValueZero agree for integer elements, including double -0.
        guard target.isNumber, let int = Int32(exactly: target.number) else { return absent }
        needle = JustValue.int(int).bits
    }
    let elements = justElemPtr(array.objPtr).unsafelyUnwrapped  // length was nonzero, and count covers it
    let step = method == 1 ? -1 : 1
    var i = Int(start)
    while UInt(bitPattern: i) < UInt(count) {
        if elements[i].bits == needle { return method == 2 ? .trueValue : justNumberFromInt64(Int64(i)) }
        i += step
    }
    return absent
}

nonisolated let justArraySearch: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    let ov = justArrThis(h, this, m == 2 ? .arrayIncludesNullish : nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    let notFound = m == 2 ? JustValue.falseValue : JustValue.int(-1)
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    if len == 0 { return notFound.bits }
    let target = justArg(argv, argc, 0)
    var k: Int64
    if m == 1 {
        if justArgc(argc) > 1 {
            guard let n = justToIntegerOrInfinity(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
            if n == -.infinity { return notFound.bits }
            k = n >= 0 ? Int64(min(n, Double(len - 1))) : len + Int64(max(n, -Double(len) - 1))
        } else { k = len - 1 }
        if let result = justSearchPackedInts(ov, target, len, from: k, method: m) { return result.bits }
        while k >= 0 {
            var v = JustValue.undefined
            let has = justArrFetch(h, o, k, &v)
            if has < 0 { return JustValue.exception.bits }
            if has == 1 {
                let eq = justStrictEquals(v, target)
                justFree(h, v)
                if eq { return justNumberFromInt64(k).bits }
            }
            k -= 1
        }
        return notFound.bits
    }
    guard let n = justToIntegerOrInfinity(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    if n == .infinity { return notFound.bits }
    k = n >= 0 ? Int64(min(n, Double(len))) : max(len + Int64(max(n, -Double(len) - 1)), 0)
    if let result = justSearchPackedInts(ov, target, len, from: k, method: m) { return result.bits }
    while k < len {
        if m == 2 {
            let v = justArrGetFast(h, o, k)
            if v.isException { return v.bits }
            let eq = justSameValueZero(v, target)
            justFree(h, v)
            if eq { return JustValue.trueValue.bits }
        } else {
            var v = JustValue.undefined
            let has = justArrFetch(h, o, k, &v)
            if has < 0 { return JustValue.exception.bits }
            if has == 1 {
                let eq = justStrictEquals(v, target)
                justFree(h, v)
                if eq { return justNumberFromInt64(k).bits }
            }
        }
        k += 1
    }
    return notFound.bits
}

// MARK: - slice

nonisolated let justArraySlice: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o),
          let start = justArrRelIndex(h, justArg(argv, argc, 0), len, 0),
          let end = justArrRelIndex(h, justArg(argv, argc, 1), len, len) else { return JustValue.exception.bits }
    let count = max(end - start, 0)
    let av = justArrSpeciesCreateOrDefault(h, o, count)
    if av.isException { return av.bits }
    if av.isUninitialized && justArrDenseFast(o) && end <= Int64(justElemCount(o)) {
        if count == 0 { return JustValue.obj(justNewArrayObject(h, capacity: 0)).bits }
        return justNewArrayFrom(h, justElemPtr(o).unsafelyUnwrapped + Int(start), Int(count), consume: false).bits
    }
    let plain = av.isUninitialized
    let a = plain ? justNewArrayObject(h, capacity: Int(min(count, 1 << 16))) : av.objPtr
    @inline(__always) func fail() -> UInt64 { justFree(h, .obj(a)); return JustValue.exception.bits }
    var k = start, n: Int64 = 0
    while k < end {
        var v = JustValue.undefined
        let has = justArrFetch(h, o, k, &v)
        if has < 0 { return fail() }
        if has == 1 && !justArrPut(h, a, n, v, plain) { return fail() }
        k += 1; n += 1
    }
    if !justArrSetLength(h, a, n) { return fail() }
    return JustValue.obj(a).bits
}

// MARK: - concat

/// IsConcatSpreadable(v): 1 / 0 / -1.
nonisolated func justArrIsConcatSpreadable(_ h: JustHeapPtr, _ v: JustValue) -> Int32 {
    guard v.isObj else { return 0 }
    let s = justGet(h, v.objPtr, JA.symIsConcatSpreadable)
    if s.isException { return -1 }
    if !s.isUndefined { let t = justToBoolean(s); justFree(h, s); return t ? 1 : 0 }
    return justIsArray(h, v)
}

/// For a sparse, oversized spread, skip holes only when HasProperty has no observable hooks.
/// A getter can change its prototype or add later indices, so each jump uses the current chain.
private nonisolated func justConcatNextIndex(_ h: JustHeapPtr, _ source: UnsafeMutablePointer<JustObject>,
                                            from start: Int64, until end: Int64) -> Int64? {
    var next = end
    var current: UnsafeMutablePointer<JustObject>? = source
    while let object = current {
        let cls = object.pointee.classID
        if cls != JustClass.array.rawValue && justClassIsExotic(h, cls) { return start }
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        defer { justListFree(h, &keys) }
        guard justOrdinaryOwnKeys(h, object, [.strings], &keys) else { return nil }
        for i in 0..<keys.count {
            let key = justStringCellToSwift(keys.ptr![i].strPtr)
            if let index = Int64(key), index >= start, index < next, String(index) == key {
                next = index
                if next == start { return next }
            }
        }
        current = object.pointee.shape.pointee.proto
    }
    return next
}

/// A fresh default Array cannot hold the final length. Its intermediate writes are private,
/// but all source lookups and thrown errors are still observable before the final length check.
private nonisolated func justConcatReadOversizedSpread(_ h: JustHeapPtr, _ source: UnsafeMutablePointer<JustObject>,
                                                      length: Int64) -> Bool {
    var index: Int64 = 0
    while index < length {
        if index & 1023 == 0 && h.pointee.interrupt != 0 && justPollInterrupt(h) { return false }
        var value = JustValue.undefined
        let present = justArrFetch(h, source, index, &value)
        if present < 0 { return false }
        index += 1
        if present == 1 {
            justFree(h, value)
        } else if length - index > 64 {
            guard let next = justConcatNextIndex(h, source, from: index, until: length) else { return false }
            index = next
        }
    }
    return true
}

nonisolated let justArrayConcat: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayConcatNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let (a, plain) = justArrResult(h, o, 0) else { return JustValue.exception.bits }
    @inline(__always) func fail() -> UInt64 { justFree(h, .obj(a)); return JustValue.exception.bits }
    let count = justArgc(argc)
    var n: Int64 = 0
    var i = -1
    while i < count {
        let e = i < 0 ? ov : justArg(argv, argc, i)
        i += 1
        let sp = justArrIsConcatSpreadable(h, e)
        if sp < 0 { return fail() }
        if sp == 0 {
            if n >= justArrMaxSafe { _ = justThrow(h, .typeError, .arrayLengthExceeded); return fail() }
            if !plain || n < Int64(UInt32.max) {
                justDup(e)
                if !justArrPut(h, a, n, e, plain) { return fail() }
            }
            n += 1
            continue
        }
        let eo = e.objPtr
        guard let len = justArrLength(h, eo) else { return fail() }
        if n + len > justArrMaxSafe { _ = justThrow(h, .typeError, .arrayLengthExceeded); return fail() }
        if plain && n + len > Int64(UInt32.max) {
            guard justConcatReadOversizedSpread(h, eo, length: len) else { return fail() }
            n += len
            continue
        }
        if plain && Int64(a.pointee.u32) == n && justArrDenseFast(eo) && len == Int64(justElemCount(eo)) {
            let p = justElemPtr(eo)
            var k = 0
            while k < Int(len) {
                let v = p.unsafelyUnwrapped[k]; justDup(v)
                if justArrayPush(h, a, v) < 0 { return fail() }
                k &+= 1
            }
            n += len
            continue
        }
        var k: Int64 = 0
        var tailChecked = false
        while k < len {
            if !tailChecked && k >= Int64(justElemCount(eo)) && len - k > 64 {
                tailChecked = true
                if justArrTailIsEmpty(h, eo) { n += len - k; break }
            }
            var v = JustValue.undefined
            let has = justArrFetch(h, eo, k, &v)
            if has < 0 { return fail() }
            if has == 1 && !justArrPut(h, a, n, v, plain) { return fail() }
            k += 1; n += 1
        }
    }
    // Preserve the host's error for a plain Array past 2^32-1 once all operands have been read.
    if plain && n > Int64(UInt32.max) { _ = justThrow(h, .rangeError, .outOfMemory); return fail() }
    if !justArrSetLength(h, a, n) { return fail() }
    return JustValue.obj(a).bits
}

// MARK: - flat / flatMap

/// One level of FlattenIntoArray on the explicit stack: the source (owned), its length, the next index, the depth
/// left (Int.max = Infinity).
nonisolated struct JustFlatFrame { var src: JustValue; var len: Int64; var k: Int64; var depth: Int }

/// FlattenIntoArray(target, source, sourceLen, 0, depth [, mapper, thisArg]). `src` borrowed. false = exception.
nonisolated func justArrFlatten(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<JustObject>, _ plain: Bool, _ src: JustValue,
                                _ len: Int64, _ depth: Int, mapper: JustValue?, thisArg: JustValue) -> Bool {
    justDup(src)
    var stack: [JustFlatFrame] = [JustFlatFrame(src: src, len: len, k: 0, depth: depth)]
    defer { for f in stack { justFree(h, f.src) } }
    var t: Int64 = 0
    while let top = stack.last {
        if top.k >= top.len { justFree(h, top.src); stack.removeLast(); continue }
        let k = top.k
        stack[stack.count - 1].k = k + 1
        let so = top.src.objPtr
        var el = JustValue.undefined
        let has = justArrFetch(h, so, k, &el)
        if has < 0 { return false }
        if has == 0 { continue }
        if let f = mapper, stack.count == 1 {
            let r = justCall3(h, f, thisArg, el, justNumberFromInt64(k), top.src)
            justFree(h, el)
            if r.isException { return false }
            el = r
        }
        if top.depth > 0 {
            let isArr = justIsArray(h, el)
            if isArr < 0 { justFree(h, el); return false }
            if isArr == 1 {
                guard let el2 = justArrLength(h, el.objPtr) else { justFree(h, el); return false }
                stack.append(JustFlatFrame(src: el, len: el2, k: 0, depth: top.depth == Int.max ? Int.max : top.depth - 1))
                continue
            }
        }
        // 2^53-1 target elements: unreachable in practice; same text as concat's overflow.
        if t >= justArrMaxSafe { justFree(h, el); _ = justThrow(h, .typeError, .arrayLengthExceeded); return false }
        if !justArrPut(h, a, t, el, plain) { return false }
        t += 1
    }
    return true            // the target never has holes: its length already is t (spec sets no length here)
}

nonisolated let justArrayFlat: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayFlatNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    var depth = 1
    let d = justArg(argv, argc, 0)
    if !d.isUndefined {
        guard let n = justToIntegerOrInfinity(h, d) else { return JustValue.exception.bits }
        depth = n <= 0 ? 0 : (n >= 1e9 ? Int.max : Int(n))   // 1e9: fits a 32-bit Int (arm64_32), unbounded in practice
    }
    guard let (a, plain) = justArrResult(h, o, 0) else { return JustValue.exception.bits }
    if !justArrFlatten(h, a, plain, ov, len, depth, mapper: nil, thisArg: .undefined) {
        justFree(h, .obj(a)); return JustValue.exception.bits
    }
    return JustValue.obj(a).bits
}

nonisolated let justArrayFlatMap: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, .arrayFlatMapNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    guard let f = justArrCallback(h, argv, argc, .arrayFlatMapCallback) else { return JustValue.exception.bits }
    guard let (a, plain) = justArrResult(h, o, 0) else { return JustValue.exception.bits }
    if !justArrFlatten(h, a, plain, ov, len, 1, mapper: f, thisArg: justArg(argv, argc, 1)) {
        justFree(h, .obj(a)); return JustValue.exception.bits
    }
    return JustValue.obj(a).bits
}
