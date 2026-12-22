// ArrayIterateCallback.swift — BLT-11: Array.prototype.forEach / map / filter / some / every / find / findIndex /
// findLast / findLastIndex (one native, magic = JustArrCb) and reduce / reduceRight (ES 23.1.3).
// JSC order (captured): ToObject(this) ("requires that |this| not be null or undefined"), LengthOfArrayLike, then the
// callback check ("<method> callback must be a function"), then ArraySpeciesCreate (map: len, filter: 0).

import Foundation

nonisolated enum JustArrCb {
    static let forEach: Int16 = 0, map: Int16 = 1, filter: Int16 = 2, some: Int16 = 3, every: Int16 = 4
    static let find: Int16 = 5, findIndex: Int16 = 6, findLast: Int16 = 7, findLastIndex: Int16 = 8
}

/// (|this| nullish text, callback text) per JustArrCb magic.
nonisolated let justArrCbMsgs: [(JustMsg, JustMsg)] = [
    (.arrayForEachNullish, .arrayForEachCallback), (.arrayMapNullish, .arrayMapCallback),
    (.arrayFilterNullish, .arrayFilterCallback), (.arraySomeNullish, .arraySomeCallback),
    (.arrayEveryNullish, .arrayEveryCallback), (.arrayFindNullish, .arrayFindCallback),
    (.arrayFindIndexNullish, .arrayFindIndexCallback), (.arrayFindLastNullish, .arrayFindLastCallback),
    (.arrayFindLastIndexNullish, .arrayFindLastIndexCallback)]

/// ToBoolean of a callback result (consumed).
@inline(__always) nonisolated func justArrTruthy(_ h: JustHeapPtr, _ r: JustValue) -> Bool {
    if r.bits == JustValue.trueValue.bits { return true }
    if r.bits == JustValue.falseValue.bits { return false }
    let t = justToBoolean(r)
    justFree(h, r)
    return t
}

/// One running forEach / map / filter / some / every / find* call. The native owns it. When the callback is a
/// bytecode function over a dense Array, `JustArrayCallbackEntry.iterate` runs successive callbacks from one tight
/// loop (PERF-ARRAY-INPLACE), so `index` and `element` can run ahead of the method's own loop.
nonisolated struct JustArrayIteration {
    static let pending: Int32 = 0    // the value the callback returned is for `element` at `index`
    static let finished: Int32 = 1   // `outcome` is the method's result
    static let failed: Int32 = 2     // an exception is pending
    static let resume: Int32 = 3     // results up to `index - step` are applied: fetch `index` the ordinary way

    let object: UnsafeMutablePointer<JustObject>
    let length: Int64
    let method: Int16
    let step: Int64
    var index: Int64
    /// The element whose callback is running (owned).
    var element = JustValue.undefined
    /// map / filter: the result array, whether it is a fresh Array of this realm, and filter's next index.
    var result: UnsafeMutablePointer<JustObject>? = nil
    var plain = false
    var to: Int64 = 0
    var outcome = JustValue.undefined
    var state: Int32 = JustArrayIteration.pending

    @inline(__always) var inRange: Bool { step < 0 ? index >= 0 : index < length }
}

/// Applies the callback's result `r` (consumed) for `element` (consumed) at `index`.
/// 0 = go on, 1 = finished (`outcome` set), -1 = exception.
@inline(__always) nonisolated func justArrIterationApply(_ h: JustHeapPtr, _ it: UnsafeMutablePointer<JustArrayIteration>,
                                                         _ r: JustValue) -> Int32 {
    let v = it.pointee.element
    switch it.pointee.method {
    case JustArrCb.forEach:
        justFree(h, r); justFree(h, v)
    case JustArrCb.map:
        justFree(h, v)
        if !justArrPut(h, it.pointee.result.unsafelyUnwrapped, it.pointee.index, r, it.pointee.plain) { return -1 }
    case JustArrCb.filter:
        if justArrTruthy(h, r) {
            if !justArrPut(h, it.pointee.result.unsafelyUnwrapped, it.pointee.to, v, it.pointee.plain) { return -1 }
            it.pointee.to += 1
        } else { justFree(h, v) }
    case JustArrCb.some:
        justFree(h, v)
        if justArrTruthy(h, r) { it.pointee.outcome = .trueValue; return 1 }
    case JustArrCb.every:
        justFree(h, v)
        if !justArrTruthy(h, r) { it.pointee.outcome = .falseValue; return 1 }
    default:   // find / findIndex / findLast / findLastIndex
        if justArrTruthy(h, r) {
            if it.pointee.method == JustArrCb.findIndex || it.pointee.method == JustArrCb.findLastIndex {
                justFree(h, v)
                it.pointee.outcome = justNumberFromInt64(it.pointee.index)
            } else { it.pointee.outcome = v }
            return 1
        }
        justFree(h, v)
    }
    return 0
}

nonisolated let justArrayCallbackMethod: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    let (nullMsg, cbMsg) = justArrCbMsgs[Int(m)]
    let ov = justArrThis(h, this, nullMsg)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    guard let cb = justArrCallback(h, argv, argc, cbMsg) else { return JustValue.exception.bits }
    let thisArg = justArg(argv, argc, 1)
    let callback = JustArrayCallback(h, cb, this: thisArg, count: 3)

    // find / findIndex / findLast / findLastIndex: every index, holes read as Get (no HasProperty).
    // forEach / map / filter / some / every: present indices only.
    let finds = m >= JustArrCb.find
    let last = m == JustArrCb.findLast || m == JustArrCb.findLastIndex
    var it = JustArrayIteration(object: o, length: len, method: m, step: last ? -1 : 1, index: last ? len - 1 : 0)
    if m == JustArrCb.map || m == JustArrCb.filter {
        guard let (r, p) = justArrResult(h, o, m == JustArrCb.map ? len : 0) else { return JustValue.exception.bits }
        it.result = r; it.plain = p
    }
    // Callbacks may run back to back only when applying a result cannot run JS: a species result can (define traps).
    let inPlace = justArrIsArrayClass(o) && (it.result == nil || it.plain)
    @inline(__always) func fail() -> UInt64 { if let r = it.result { justFree(h, .obj(r)) }; return JustValue.exception.bits }
    while it.inRange {
        if finds {
            it.element = justArrGetFast(h, o, it.index)
            if it.element.isException { return fail() }
        } else {
            let has = justArrFetch(h, o, it.index, &it.element)
            if has < 0 { return fail() }
            if has == 0 { it.index += 1; continue }
        }
        let r: JustValue
        if inPlace, let ran = withUnsafeMutablePointer(to: &it, { callback.iterate(h, $0) }) {
            r = ran
        } else {
            r = callback.visit(h, thisArg, it.element, justNumberFromInt64(it.index), ov)
        }
        if r.isException { justFree(h, it.element); return fail() }
        let state = it.state
        if state != JustArrayIteration.pending {
            it.state = JustArrayIteration.pending
            if state == JustArrayIteration.finished { return it.outcome.bits }
            if state == JustArrayIteration.failed { return fail() }
            continue   // resume: `index` is the next one to fetch
        }
        let applied = withUnsafeMutablePointer(to: &it) { justArrIterationApply(h, $0, r) }
        if applied > 0 { return it.outcome.bits }
        if applied < 0 { return fail() }
        it.index += it.step
    }
    switch m {
    case JustArrCb.map:
        // A plain result was built by push up to the first hole: give it its full length.
        if it.plain && !justArrSetLength(h, it.result.unsafelyUnwrapped, len) { return fail() }
        return JustValue.obj(it.result.unsafelyUnwrapped).bits
    case JustArrCb.filter:
        return JustValue.obj(it.result.unsafelyUnwrapped).bits
    case JustArrCb.some: return JustValue.falseValue.bits
    case JustArrCb.every: return JustValue.trueValue.bits
    case JustArrCb.forEach: return JustValue.undefined.bits
    default: return m == JustArrCb.find || m == JustArrCb.findLast ? JustValue.undefined.bits : JustValue.int(-1).bits
    }
}

/// reduce (magic 0) / reduceRight (magic 1).
nonisolated let justArrayReduce: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let right = justMagic(callee) != 0
    let ov = justArrThis(h, this, right ? .arrayReduceRightNullish : .arrayReduceNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    guard let cb = justArrCallback(h, argv, argc, right ? .arrayReduceRightCallback : .arrayReduceCallback) else {
        return JustValue.exception.bits
    }
    let empty: JustMsg = right ? .reduceRightEmpty : .reduceEmpty
    let hasInit = justArgc(argc) >= 2
    if len == 0 && !hasInit { return justThrow(h, .typeError, empty).bits }
    var k: Int64 = right ? len - 1 : 0
    let step: Int64 = right ? -1 : 1
    @inline(__always) func inRange(_ k: Int64) -> Bool { right ? k >= 0 : k < len }
    var acc = JustValue.undefined
    if hasInit {
        acc = justArg(argv, argc, 1); justDup(acc)
    } else {
        var found = false
        while !found && inRange(k) {
            let has = justArrFetch(h, o, k, &acc)
            if has < 0 { return JustValue.exception.bits }
            found = has == 1
            k += step
        }
        if !found { return justThrow(h, .typeError, empty).bits }
    }
    let callback = JustArrayCallback(h, cb, this: .undefined, count: 4)
    while inRange(k) {
        var v = JustValue.undefined
        let has = justArrFetch(h, o, k, &v)
        if has < 0 { justFree(h, acc); return JustValue.exception.bits }
        if has == 1 {
            let r = callback.reduce(h, acc, v, justNumberFromInt64(k), ov)
            if r.isException { return r.bits }
            acc = r
        }
        k += step
    }
    return acc.bits
}
