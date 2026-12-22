// ArrayMutateSort.swift — BLT-10: Array.prototype.sort / toSorted (D58: an explicit stable merge sort on a malloc'd
// buffer with an error flag, never Swift `sort` with a JS comparator).
//
// The comparator call sequence is JSC's (observable through a logging comparator), reproduced from its StableSort:
//   * n < 8: binary insertion sort (probe = cmp(new, existing), equal goes right);
//   * else powersort: a run = the longest prefix with !cmp(a[i+1], a[i]); a run of < 9 elements is padded to
//     min(64, rest) by binary insertion that keeps the run as its sorted header, then extended again; run merge
//     order by the powersort power (128-bit midpoint quotient, leading zeros); merges are plain linear merges
//     (cmp(right, left) true takes right), out of place into a work buffer and copied back.
// Verified against the system jsc on 1024 inputs (sizes 0..5000, numeric / boolean / modular / constant
// comparators): identical call sequences and results (Tests/JustTests/ArrayMutateTests.swift replays a table).
// Comparator results: int32 < 0; a boolean b means !b (JSC's compatibility rule: `false` = less); anything else
// ToNumber(r) < 0 (may throw). Default order: ToString of every value once, in index order, then code-unit order.
// undefined values are never compared; they go after the sorted values, holes after them (sort deletes them).
//
// PERF-SORT-PLAN: a comparator whose whole bytecode is `P - Q [|| P - Q]... ; return` with P, Q = a parameter or one
// field of a parameter is read once into a JustSortPlan. A comparison whose operands are all numbers, every field
// read through the comparator's own inline-cache entry (the same test the VM's getField arms make), is answered
// without entering the VM: nothing a script can observe runs on that path. Any other comparison (cache miss,
// getter, non-number, primitive receiver, pending interrupt) calls the comparator as before, which also fills the
// caches. The comparison sequence is unchanged. `JUST_SORT_PLAN_OFF` (environment) turns the plan off.

import Foundation

nonisolated let justSortPlanOff = getenv("JUST_SORT_PLAN_OFF") != nil

/// One `P - Q` of a planned comparator: P / Q = argument `arg` (0 or 1), or its field through the read site `ic`.
nonisolated struct JustSortOperand {
    var arg: Int32
    var ic: UnsafeMutablePointer<JustIC>?
}
nonisolated struct JustSortTerm {
    var lhs: JustSortOperand
    var rhs: JustSortOperand
}

/// The terms of a comparator of the form `P - Q || P - Q || ...` (see the file header). Up to 4 terms, in a
/// malloc'd list the owner frees with `dispose()`.
nonisolated struct JustSortPlan {
    let terms: UnsafeMutablePointer<JustSortTerm>
    var count = 0

    func dispose() { terms.deallocate() }

    /// nil = the comparator is not of the planned form.
    init?(_ h: JustHeapPtr, _ fn: JustValue) {
        let none = JustSortTerm(lhs: JustSortOperand(arg: 0, ic: nil), rhs: JustSortOperand(arg: 0, ic: nil))
        terms = UnsafeMutablePointer<JustSortTerm>.allocate(capacity: 4)
        var planned = false
        defer { if !planned { terms.deallocate() } }
        guard !justSortPlanOff, fn.isObj, fn.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue else { return nil }
        let code = justFnCode(fn.objPtr)
        let kind = code.pointee.info.kind
        guard kind == JustFnKind.normal || kind == JustFnKind.arrow || kind == JustFnKind.method else { return nil }
        let ops = code.pointee.ops, n = Int(code.pointee.opCount), icCount = code.pointee.icCount
        @inline(__always) func op(_ i: Int) -> JOp? { i < n ? JOp(rawValue: UInt8(truncatingIfNeeded: ops[i])) : nil }
        /// A parameter, or a parameter's field: (operand, words read).
        func operand(_ i: Int) -> (JustSortOperand, Int)? {
            var arg: Int32 = 0
            var at = i
            switch op(i) {
            case .getArgField?, .getArgFieldIn?:                  // atom ic, receiver = argument 0 (In: quickened by a real call)
                guard i + 3 <= n, ops[i + 2] >= 0, ops[i + 2] < icCount else { return nil }
                return (JustSortOperand(arg: 0, ic: code.pointee.ics + Int(ops[i + 2])), 3)
            case .getArg?, .getArgB?:
                guard i + 2 <= n, ops[i + 1] == 0 || ops[i + 1] == 1 else { return nil }
                arg = ops[i + 1]; at = i + 2
            default: return nil
            }
            switch op(at) {
            case .getField?, .getFieldB?, .getFieldIn?, .getFieldBIn?:
                guard at + 3 <= n, ops[at + 2] >= 0, ops[at + 2] < icCount else { return nil }
                return (JustSortOperand(arg: arg, ic: code.pointee.ics + Int(ops[at + 2])), at + 3 - i)
            default: return (JustSortOperand(arg: arg, ic: nil), at - i)
            }
        }
        // Where each term ends (the word after its `sub`) and where each `||` jumps when its left side is truthy:
        // to a later term's end, from where the truthy value reaches the `ret` through the remaining `||`s.
        var ends = (0, 0, 0, 0), jumps = (0, 0, 0, 0)
        var i = 0
        while true {
            guard count < 4 else { return nil }
            var term = none
            switch op(i) {
            case .rbin?, .rbini?:                                 // ar dst a b t: push a - b, both arguments
                guard i + 6 <= n, ops[i + 1] == 1, ops[i + 2] == -1, ops[i + 5] == 0 else { return nil }
                let a = ops[i + 3], b = ops[i + 4]
                guard a >> 28 == 1, b >> 28 == 1, a & 0x0FFF_FFFF < 2, b & 0x0FFF_FFFF < 2 else { return nil }
                term = JustSortTerm(lhs: JustSortOperand(arg: a & 1, ic: nil), rhs: JustSortOperand(arg: b & 1, ic: nil))
                i += 6
            default:
                guard let (l, ln) = operand(i), let (r, rn) = operand(i + ln), op(i + ln + rn) == .sub else { return nil }
                term = JustSortTerm(lhs: l, rhs: r)
                i += ln + rn + 1
            }
            terms[count] = term
            withUnsafeMutableBytes(of: &ends) { $0.storeBytes(of: i, toByteOffset: count * MemoryLayout<Int>.stride, as: Int.self) }
            count += 1
            if op(i) == .ret { guard i + 1 == n else { return nil }; break }
            // `||`: dup, ifTrue target, drop
            guard op(i) == .dup, op(i + 1) == .ifTrue, i + 3 < n, op(i + 3) == .drop else { return nil }
            withUnsafeMutableBytes(of: &jumps) { $0.storeBytes(of: i + 1 + Int(ops[i + 2]), toByteOffset: (count - 1) * MemoryLayout<Int>.stride, as: Int.self) }
            i += 4
        }
        let e = [ends.0, ends.1, ends.2, ends.3], j = [jumps.0, jumps.1, jumps.2, jumps.3]
        for k in 0..<(count - 1) where !e[(k + 1)..<count].contains(j[k]) { return nil }
        planned = true
    }

    /// x sorts before y (1), does not (0), or this comparison needs the real call (-1). Reads only.
    @inline(__always) static func less(_ terms: UnsafeMutablePointer<JustSortTerm>, _ count: Int, _ x: JustValue, _ y: JustValue) -> Int {
        @inline(__always) func read(_ o: JustSortOperand) -> JustValue? {
            let v = o.arg == 0 ? x : y
            guard let ic = o.ic else { return v }
            guard v.isObj else { return nil }
            return justICRead(v.objPtr, ic)
        }
        var t = terms
        let end = terms + count
        while true {
            guard let a = read(t.pointee.lhs), let b = read(t.pointee.rhs) else { return -1 }
            t += 1
            if a.isInt && b.isInt {
                let d = Int64(a.int32) - Int64(b.int32)
                if d != 0 || t == end { return d < 0 ? 1 : 0 }
            } else if a.isNumber && b.isNumber {
                let d = a.number - b.number
                if t == end || (d != 0 && !d.isNaN) { return d < 0 ? 1 : 0 }   // 0, -0 and NaN are falsy: the next term
            } else { return -1 }
        }
    }
}

/// The sort state: values (owned by the caller), optional string keys, the comparator, the error flag.
nonisolated struct JustArrSorter {
    let h: JustHeapPtr
    let vals: UnsafeMutablePointer<JustValue>
    let keys: UnsafeMutablePointer<JustValue>?
    let callback: JustArrayCallback
    let plan: JustSortPlan?
    let planTerms: UnsafeMutablePointer<JustSortTerm>?
    let planCount: Int
    var failed = false

    init(h: JustHeapPtr, vals: UnsafeMutablePointer<JustValue>, keys: UnsafeMutablePointer<JustValue>?, fn: JustValue) {
        self.h = h
        self.vals = vals
        self.keys = keys
        callback = JustArrayCallback(h, fn, this: .undefined, count: 2)
        plan = keys == nil ? JustSortPlan(h, fn) : nil
        planTerms = plan?.terms
        planCount = plan?.count ?? 0
    }

    /// Frees the plan. Once, after the last comparison.
    func dispose() { plan?.dispose() }

    /// cmp(x, y): value x sorts strictly before value y. Sets `failed` on an exception (and then returns false).
    @inline(__always) mutating func less(_ x: Int, _ y: Int) -> Bool {
        if failed { return false }
        if let k = keys { return justStringCompare(h, k[x], k[y]) < 0 }
        if let planTerms, h.pointee.interrupt == 0 {
            let p = JustSortPlan.less(planTerms, planCount, vals[x], vals[y])
            if p >= 0 { return p != 0 }
        }
        let r = callback.compare(h, vals[x], vals[y])
        if r.isException { failed = true; return false }
        if r.isInt { return r.int32 < 0 }
        if r.isBool { return !r.boolValue }
        let d = justToNumber(h, r)
        justFree(h, r)
        guard let d else { failed = true; return false }
        return d < 0
    }

    /// Binary insertion sort of a[b..<e]; a[b ... b+hdr] is already sorted.
    mutating func insertion(_ a: UnsafeMutablePointer<Int>, _ b: Int, _ e: Int, _ hdr: Int) {
        var i = b + hdr + 1
        while i < e {
            let x = a[i]
            var lo = b, hi = i
            while lo < hi {
                let mid = lo + (hi - lo) >> 1
                if less(x, a[mid]) { hi = mid } else { lo = mid + 1 }
                if failed { return }
            }
            var j = i
            while j > lo { a[j] = a[j - 1]; j -= 1 }
            a[lo] = x
            i += 1
        }
    }

    /// The run starting at b (inclusive end), padded and extended as JSC does.
    mutating func run(_ a: UnsafeMutablePointer<Int>, _ b: Int, _ n: Int) -> Int {
        var e = b
        while e + 1 < n && !less(a[e + 1], a[e]) { e += 1 }
        if failed { return e }
        if e - b < 8 {
            let size = min(64, n - b)
            insertion(a, b, b + size, e - b)
            e = b + size - 1
        }
        while !failed && e + 1 < n && !less(a[e + 1], a[e]) { e += 1 }
        return e
    }

    /// Merges a[l..<m] and a[m...e] through w.
    mutating func merge(_ a: UnsafeMutablePointer<Int>, _ w: UnsafeMutablePointer<Int>, _ l: Int, _ m: Int, _ e: Int) {
        var i = l, j = m, k = l
        while k <= e {
            if j <= e && (i >= m || less(a[j], a[i])) { w[k] = a[j]; j += 1 } else { w[k] = a[i]; i += 1 }
            if failed { return }
            k += 1
        }
        (a + l).update(from: w + l, count: e - l + 1)
    }

    /// Sorts the index permutation a[0..<n]. false = exception.
    mutating func sort(_ a: UnsafeMutablePointer<Int>, _ n: Int) -> Bool {
        if n < 2 { return true }
        if n < 8 { insertion(a, 0, n, 0); return !failed }
        let w = UnsafeMutablePointer<Int>.allocate(capacity: n)
        defer { w.deallocate() }
        // Run stack: (begin, power); a run's end is the next run's begin - 1.
        let stack = UnsafeMutablePointer<(Int, Int)>.allocate(capacity: 66)
        defer { stack.deallocate() }
        var sp = 0
        var b1 = 0
        var e1 = run(a, 0, n)
        while !failed && e1 + 1 < n {
            let b2 = e1 + 1
            let e2 = run(a, b2, n)
            if failed { break }
            let p = justArrSortPower(b1, b2, e2, n)
            while sp > 0 && stack[sp - 1].1 > p {
                sp -= 1
                let rb = stack[sp].0
                merge(a, w, rb, b1, e1)
                if failed { return false }
                b1 = rb
            }
            stack[sp] = (b1, p); sp += 1
            b1 = b2; e1 = e2
        }
        while !failed && sp > 0 {
            sp -= 1
            let rb = stack[sp].0
            merge(a, w, rb, b1, e1)
            b1 = rb
        }
        return !failed
    }
}

/// Powersort node power of the runs [l, m) and [m, r] in an array of n: clz((2l+n1)/2n XOR (2m+n2)/2n) in 62-bit fixed point.
@inline(__always) nonisolated func justArrSortPower(_ l: Int, _ m: Int, _ r: Int, _ n: Int) -> Int {
    @inline(__always) func q(_ x: Int) -> UInt64 {
        let ux = UInt64(x)
        return UInt64(n).dividingFullWidth((high: ux >> 2, low: ux << 62)).quotient
    }
    return (q(l + m) ^ q(m + r + 1)).leadingZeroBitCount
}

/// Sorts `n` owned values in place (permutes `vals`). `fn` undefined = default string order. false = exception
/// (values still owned by the caller, order unspecified).
nonisolated func justArrSortValues(_ h: JustHeapPtr, _ vals: UnsafeMutablePointer<JustValue>, _ n: Int, _ fn: JustValue) -> Bool {
    if n < 2 { return true }
    var keys: UnsafeMutablePointer<JustValue>? = nil
    if fn.isUndefined {
        let k = UnsafeMutablePointer<JustValue>.allocate(capacity: n)
        var i = 0
        var ok = true
        while i < n {
            let s = justToString(h, vals[i])
            if s.isException { ok = false; break }
            k[i] = s; i += 1
        }
        if !ok { for j in 0..<i { justFree(h, k[j]) }; k.deallocate(); return false }
        keys = k
    }
    defer { if let k = keys { for j in 0..<n { justFree(h, k[j]) }; k.deallocate() } }
    let perm = UnsafeMutablePointer<Int>.allocate(capacity: n)
    defer { perm.deallocate() }
    for i in 0..<n { perm[i] = i }
    var s = JustArrSorter(h: h, vals: vals, keys: keys, fn: fn)
    defer { s.dispose() }
    if !s.sort(perm, n) { return false }
    let tmp = UnsafeMutablePointer<JustValue>.allocate(capacity: n)
    defer { tmp.deallocate() }
    for i in 0..<n { tmp[i] = vals[perm[i]] }
    vals.update(from: tmp, count: n)
    return true
}

/// The values of O[0..<len] minus undefined (counted) into a malloc'd list. `skipHoles`: sort's HasProperty test
/// (holes are not collected); otherwise toSorted's plain Get (holes read as undefined). nil = exception.
nonisolated func justArrCollect(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ len: Int64, skipHoles: Bool,
                                _ undefCount: inout Int64) -> JustValueList? {
    var l = JustValueList(ptr: nil, count: 0, cap: 0)
    if justArrDenseFast(o) {
        let n = Int(justElemCount(o))
        let p = justElemPtr(o)
        for i in 0..<n {
            let v = p.unsafelyUnwrapped[i]
            if v.isUndefined { undefCount += 1 } else { justDup(v); justListAppend(h, &l, v) }
        }
        return l
    }
    var k: Int64 = 0
    while k < len {
        if skipHoles {
            let has = justArrHas(h, o, k)
            if has < 0 { justListFree(h, &l); return nil }
            if has == 0 { k += 1; continue }
        }
        let v = justArrGet(h, o, k)
        if v.isException { justListFree(h, &l); return nil }
        if v.isUndefined { undefCount += 1 } else { justListAppend(h, &l, v) }
        k += 1
    }
    return l
}

/// jsc's default sort stringifies every non-undefined value once a sort of length >= 2 runs, even when only one is
/// left to order (`[o, undefined].sort()` calls o.toString; `[Symbol(), undefined].sort()` throws). The spec compares
/// nothing there; Just follows jsc (TEST-14 fuzz). `v` borrowed. false = exception.
nonisolated func justArrSortLoneKey(_ h: JustHeapPtr, _ v: JustValue, _ fn: JustValue) -> Bool {
    if !fn.isUndefined || v.isString { return true }
    let s = justToString(h, v)
    if s.isException { return false }
    justFree(h, s); return true
}

nonisolated let justArraySort: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let fn = justArg(argv, argc, 0)
    if !fn.isUndefined && !justIsCallable(h, fn) { return justThrow(h, .typeError, .arraySortComparator).bits }
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { justFree(h, ov); return JustValue.exception.bits }
    if len < 2 { return ov.bits }                          // JSC: nothing observable for 0 or 1 element
    var undef: Int64 = 0
    guard var l = justArrCollect(h, o, len, skipHoles: true, &undef) else { justFree(h, ov); return JustValue.exception.bits }
    let n = l.count
    if n == 1 && !justArrSortLoneKey(h, l.ptr![0], fn) { justListFree(h, &l); justFree(h, ov); return JustValue.exception.bits }
    if n > 0 && !justArrSortValues(h, l.ptr!, n, fn) { justListFree(h, &l); justFree(h, ov); return JustValue.exception.bits }
    // Commit: sorted values, then the undefineds, then delete up to len.
    var j = 0
    while j < n {
        let v = l.ptr![j]
        l.ptr![j] = .undefined
        if !justArrSet(h, o, Int64(j), v) { justListFree(h, &l); justFree(h, ov); return JustValue.exception.bits }
        j += 1
    }
    justListFree(h, &l)
    var k = Int64(n)
    while k < Int64(n) + undef {
        if !justArrSet(h, o, k, .undefined) { justFree(h, ov); return JustValue.exception.bits }
        k += 1
    }
    while k < len {
        if !justArrDelete(h, o, k) { justFree(h, ov); return JustValue.exception.bits }
        k += 1
    }
    return ov.bits
}

nonisolated let justArrayToSorted: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let fn = justArg(argv, argc, 0)
    if !fn.isUndefined && !justIsCallable(h, fn) { return justThrow(h, .typeError, .arrayToSortedComparator).bits }
    let ov = justArrThis(h, this, .arrayToSortedNullish)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    if len > Int64(UInt32.max) { return justThrow(h, .rangeError, .arrayLengthRange).bits }
    var undef: Int64 = 0
    guard var l = justArrCollect(h, o, len, skipHoles: false, &undef) else { return JustValue.exception.bits }
    let n = l.count
    if n == 1 && len >= 2 && !justArrSortLoneKey(h, l.ptr![0], fn) { justListFree(h, &l); return JustValue.exception.bits }
    if n > 0 && !justArrSortValues(h, l.ptr!, n, fn) { justListFree(h, &l); return JustValue.exception.bits }
    let a = justNewArrayObject(h, capacity: Int(clamping: len))
    for j in 0..<n { _ = justArrayPush(h, a, l.ptr![j]); l.ptr![j] = .undefined }
    justListFree(h, &l)
    var k: Int64 = 0
    while k < undef { _ = justArrayPush(h, a, .undefined); k += 1 }
    return JustValue.obj(a).bits
}
