// ArrayIterate.swift — BLT-11: the Array.prototype rows BLT-10 left as placeholders (iteration, search, non-mutating
// copies, string conversion) and %ArrayIteratorPrototype%. This file: the shared element read, the join recursion
// checker, toString / join / toLocaleString, keys / values / entries + %ArrayIteratorPrototype%.next, and the realm
// link step (%Array.prototype.values% and @@unscopables). ArrayIterateCallback.swift: forEach / map / filter / some /
// every / find* / reduce*. ArrayIterateSearch.swift: indexOf / lastIndexOf / includes / slice / concat / flat / flatMap.
// Texts are JSC's (Scripts/just_jsc_probes.js `rt.arr.*`); behaviours were captured from the system jsc
// (Tools/blt11/capture.sh -> Tests/JustTests/Golden/arrayiterate.{cases,jsc}.txt).
//
// Fast paths: an element read goes straight to the dense block when the receiver is a class-array object without
// dictionary elements and the slot is not a hole (then HasProperty + Get is that own data value); anything else takes
// the generic [[HasProperty]] / [[Get]]. Callbacks run between reads, so every read re-checks (no cached pointer).

import Foundation

// MARK: - Element read

/// HasProperty(O, k) followed by Get(O, k): 1 = present (`v` owned), 0 = absent, -1 = exception.
@inline(__always) nonisolated func justArrFetch(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ k: Int64,
                                               _ v: inout JustValue) -> Int32 {
    if justArrIsArrayClass(o) && !justElemIsDict(o) && k < Int64(justElemCount(o)) {
        let x = justElemPtr(o).unsafelyUnwrapped[Int(k)]
        if !x.isUninitialized { justDup(x); v = x; return 1 }
    }
    let has = justArrHas(h, o, k)
    if has != 1 { return has }
    v = justArrGet(h, o, k)
    return v.isException ? -1 : 1
}

/// Get(O, k) with the dense read first (holes read through the prototype chain). Owned or .exception.
@inline(__always) nonisolated func justArrGetFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ k: Int64) -> JustValue {
    if justArrIsArrayClass(o) && !justElemIsDict(o) && k < Int64(justElemCount(o)) {
        let x = justElemPtr(o).unsafelyUnwrapped[Int(k)]
        if !x.isUninitialized { justDup(x); return x }
    }
    return justArrGet(h, o, k)
}

/// Every index >= justElemCount(o) of the class-array `o` (dense elements) is absent through the whole chain: each
/// prototype is an ordinary object or an Array without elements, nothing lazy, and no own key looks like an index.
/// Lets a scan jump over a long hole tail (jsc does: `a.length = 2**32-1; a.concat(1)` answers at once). One walk of
/// the chain's keys (a few dozen), called once per tail.
nonisolated func justArrTailIsEmpty(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    guard justArrIsArrayClass(o) && !justElemIsDict(o) else { return false }
    var p = o.pointee.shape.pointee.proto
    while let q = p {
        let cid = q.pointee.classID
        if cid == JustClass.array.rawValue {
            if justElemIsDict(q) || justElemCount(q) != 0 { return false }
        } else if justClassIsExotic(h, cid) { return false }
        let sh = q.pointee.shape
        if sh.pointee.flags & JustShapeFlags.hasLazy != 0 || q.pointee.flags & JustObjFlags.membersPending != 0 { return false }
        var i = 0
        while i < Int(sh.pointee.count) {
            let a = sh.pointee.atoms![i]
            if a != 0 {
                if justAtomIsIndex(a) { return false }
                if justAtomKind(h, a) != .symbol, let c = justAtomToSwiftString(h, a).utf8.first, c >= 0x30 && c <= 0x39 { return false }
            }
            i &+= 1
        }
        p = sh.pointee.proto
    }
    return true
}

/// Appends `v` (consumed) at index n of the result A: a push while a plain fresh Array is gap-free at n, else
/// CreateDataPropertyOrThrow. false = exception.
@inline(__always) nonisolated func justArrPut(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<JustObject>, _ n: Int64, _ v: JustValue,
                                             _ plain: Bool) -> Bool {
    if plain && Int64(a.pointee.u32) == n && n < Int64(UInt32.max) { return justArrayPush(h, a, v) >= 0 }
    return justArrDefine(h, a, n, v)
}

/// The result of ArraySpeciesCreate(O, len) as (object, plain): `plain` = a fresh Array of this realm built here
/// (length 0, the caller sets the final length). nil = exception.
nonisolated func justArrResult(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ len: Int64)
    -> (UnsafeMutablePointer<JustObject>, Bool)? {
    let r = justArrSpeciesCreateOrDefault(h, o, len)
    if r.isException { return nil }
    if r.isUninitialized { return (justNewArrayObject(h, capacity: Int(min(len, 1 << 16))), true) }
    if !r.isObj { justFree(h, r); _ = justThrow(h, .typeError, .notAnObject); return nil }
    return (r.objPtr, false)
}

/// The callback argument of the iteration methods: callable, or TypeError `msg`. nil = exception.
@inline(__always) nonisolated func justArrCallback(_ h: JustHeapPtr, _ argv: UnsafeMutableRawPointer, _ argc: Int32, _ msg: JustMsg) -> JustValue? {
    let f = justArg(argv, argc, 0)
    if justIsCallable(h, f) { return f }
    _ = justThrow(h, .typeError, msg)
    return nil
}

// MARK: - Native stack guard + the join recursion checker

/// JSC's per-thread stack budget (Options::maxPerThreadStackUsage, 5 MB): a thread with a larger stack (the app's
/// 512 MB Lab / page threads) still stops where JSC does, instead of recursing for seconds (join's in-progress scan
/// is linear in the depth) and being terminated.
nonisolated let justNativeStackBudget: UInt = 5 << 20

/// The native stack is nearly exhausted (128 KiB left of min(thread stack, justNativeStackBudget)): recursion that
/// passes through user code without VM frames (join -> toString -> join ...) stops with JSC's RangeError instead of
/// overflowing.
nonisolated func justNativeStackLow() -> Bool {
    #if canImport(Darwin) || os(Android)
    let t = pthread_self()
    let top = UInt(bitPattern: pthread_get_stackaddr_np(t)), size = min(UInt(pthread_get_stacksize_np(t)), justNativeStackBudget)
    var x: UInt8 = 0
    let sp = withUnsafeMutablePointer(to: &x) { UInt(bitPattern: $0) }
    return sp < top &- size &+ 128 * 1024
    #else
    return false
    #endif
}

/// The objects whose join / toLocaleString is in progress on this thread (JSC's StringRecursionChecker): a nested
/// join of one of them yields "". Thread-local: a heap runs on one thread at a time and an object belongs to one heap.
nonisolated struct JustJoinStack { var buf: UnsafeMutablePointer<UInt64>?; var count: Int; var cap: Int }

#if canImport(Darwin) || os(Android)
nonisolated let justJoinKey: pthread_key_t = {
    var k = pthread_key_t()
    pthread_key_create(&k) { p in
        #if os(Android)
        guard let p else { return }
        #endif
        let s = p.assumingMemoryBound(to: JustJoinStack.self)
        s.pointee.buf?.deallocate()
        s.deallocate()
    }
    return k
}()
@inline(__always) nonisolated func justJoinStack() -> UnsafeMutablePointer<JustJoinStack> {
    if let p = pthread_getspecific(justJoinKey) { return p.assumingMemoryBound(to: JustJoinStack.self) }
    let s = UnsafeMutablePointer<JustJoinStack>.allocate(capacity: 1)
    s.initialize(to: JustJoinStack(buf: nil, count: 0, cap: 0))
    pthread_setspecific(justJoinKey, s)
    return s
}
#else
nonisolated(unsafe) var justJoinStackGlobal = JustJoinStack(buf: nil, count: 0, cap: 0)
@inline(__always) nonisolated func justJoinStack() -> UnsafeMutablePointer<JustJoinStack> {
    withUnsafeMutablePointer(to: &justJoinStackGlobal) { $0 }
}
#endif

/// 1 = entered (call justJoinLeave), 0 = `o` is already being joined (the result is ""), -1 = RangeError thrown.
nonisolated func justJoinEnter(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    let s = justJoinStack()
    let key = UInt64(UInt(bitPattern: o))
    var i = s.pointee.count
    while i > 0 { i &-= 1; if s.pointee.buf.unsafelyUnwrapped[i] == key { return 0 } }
    if justNativeStackLow() { _ = justThrow(h, .rangeError, .stackOverflow); return -1 }
    if s.pointee.count == s.pointee.cap {
        let ncap = max(16, s.pointee.cap * 2)
        let nb = UnsafeMutablePointer<UInt64>.allocate(capacity: ncap)
        if let old = s.pointee.buf { nb.update(from: old, count: s.pointee.count); old.deallocate() }
        s.pointee.buf = nb; s.pointee.cap = ncap
    }
    s.pointee.buf.unsafelyUnwrapped[s.pointee.count] = key
    s.pointee.count &+= 1
    return 1
}
@inline(__always) nonisolated func justJoinLeave() { justJoinStack().pointee.count &-= 1 }

// MARK: - join / toString / toLocaleString

/// Appends ToString(v) (v borrowed; undefined/null append nothing). false = exception.
@inline(__always) nonisolated func justJoinAppend(_ h: JustHeapPtr, _ b: inout JustStringBuilder, _ v: JustValue) -> Bool {
    if v.isString { b.append(string: v); return true }
    if v.isInt { b.append(int: v.int32); return true }
    if v.isNumber { b.append(number: v.number); return true }
    if v.isUndefinedOrNull { return true }
    let s = justToString(h, v)
    if s.isException { return false }
    b.append(string: s)
    justFree(h, s)
    return true
}

/// PERF-JOIN-FLAT: `join` of an Array whose first `len` elements are all present own values that are Latin-1
/// strings, undefined or null, with a Latin-1 (or default) separator: nothing in the loop can run script, so the
/// lengths are summed first and every piece is copied once into a cell of the exact size. nil = not that case (a
/// hole, a number, an object, a UTF-16 piece, a one-unit or over-long result, a memory limit): the caller's
/// element-by-element loop answers, with the same result.
nonisolated func justJoinFlatStrings(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ len: Int64,
                                     _ sep: JustValue) -> JustValue? {
    guard justArrIsArrayClass(o), !justElemIsDict(o), len > 0, len <= Int64(justElemCount(o)),
          h.pointee.memoryLimit == 0, let p = justElemPtr(o) else { return nil }
    @inline(__always) func narrow(_ c: JustStrPtr) -> Bool {
        c.pointee.kind == JustStringKind.latin1 || (c.pointee.kind == JustStringKind.rope && c.pointee.flags & JustStringFlag.wide == 0)
    }
    let n = Int(len)
    var sepCell: JustStrPtr? = nil
    var sepLen = 1
    if !sep.isUndefined {
        guard narrow(sep.strPtr) else { return nil }
        sepCell = sep.strPtr; sepLen = Int(sep.strPtr.pointee.length)
    }
    var total = sepLen * (n - 1)
    var i = 0
    while i < n {
        let x = p[i]
        if x.isString {
            guard narrow(x.strPtr) else { return nil }
            total += Int(x.strPtr.pointee.length)
        } else if !x.isUndefinedOrNull { return nil }
        i += 1
    }
    guard total >= 2, total <= justStringMaxLength else { return nil }
    let c = justAllocString(h, kind: JustStringKind.latin1, total)
    let d = justStringData(c).assumingMemoryBound(to: UInt8.self)
    let sepData = sepCell.map { UnsafeRawPointer(justStringData(justStringFlatCell($0))) }
    var at = 0
    i = 0
    while i < n {
        if i > 0 {
            if let sd = sepData { if sepLen == 1 { d[at] = sd.load(as: UInt8.self) } else if sepLen > 0 { memcpy(d + at, sd, sepLen) } }
            else { d[at] = 0x2C }
            at += sepLen
        }
        let x = p[i]
        if x.isString {
            let f = justStringFlatCell(x.strPtr)
            let m = Int(f.pointee.length)
            let src = UnsafeRawPointer(justStringData(f))
            if m > 16 { memcpy(d + at, src, m) }
            else if m >= 8 {                                       // short pieces: two overlapping word moves
                let lo = src.loadUnaligned(as: UInt64.self), hi = src.loadUnaligned(fromByteOffset: m - 8, as: UInt64.self)
                UnsafeMutableRawPointer(d + at).storeBytes(of: lo, as: UInt64.self)
                UnsafeMutableRawPointer(d + at + m - 8).storeBytes(of: hi, as: UInt64.self)
            } else { var j = 0; while j < m { d[at + j] = src.load(fromByteOffset: j, as: UInt8.self); j += 1 } }
            at += m
        }
        i += 1
    }
    return .string(c)
}

nonisolated let justArrayJoin: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    let e = justJoinEnter(h, o)
    if e < 0 { return JustValue.exception.bits }
    if e == 0 { return justEmptyString(h).bits }
    defer { justJoinLeave() }
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    let sepArg = justArg(argv, argc, 0)
    var sep = JustValue.undefined
    if !sepArg.isUndefined {
        sep = justToString(h, sepArg)
        if sep.isException { return sep.bits }
    }
    defer { justFree(h, sep) }
    if let r = justJoinFlatStrings(h, o, len, sep) { return r.bits }
    var b = JustStringBuilder(h, capacity: Int(min(len, 1 << 12)) &* 2 &+ 1)
    var k: Int64 = 0
    while k < len {
        if k > 0 { if sep.isUndefined { b.append(unit: 0x2C) } else { b.append(string: sep) } }
        let v = justArrGetFast(h, o, k)
        if v.isException { b.discard(); return v.bits }
        let ok = justJoinAppend(h, &b, v)
        justFree(h, v)
        if !ok { b.discard(); return JustValue.exception.bits }
        if b.overflow { break }
        k += 1
    }
    return b.finish().bits
}

nonisolated let justArrayToString: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let f = justGet(h, ov.objPtr, JA.join)
    if f.isException { return f.bits }
    defer { justFree(h, f) }
    if justIsCallable(h, f) { return justCall(h, f, ov, nil, 0).bits }
    // %Object.prototype.toString% (the intrinsic, not whatever Object.prototype.toString is now).
    return justObjectProtoToString(hp, ov.bits, UnsafeMutableRawPointer(bitPattern: 8)!, 0, callee)
}

nonisolated let justArrayToLocaleString: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    let e = justJoinEnter(h, o)
    if e < 0 { return JustValue.exception.bits }
    if e == 0 { return justEmptyString(h).bits }
    defer { justJoinLeave() }
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    // JSC passes (locales, options) to every element's toLocaleString, whatever the call's own argument count.
    let locales = justArg(argv, argc, 0), options = justArg(argv, argc, 1)
    var b = JustStringBuilder(h, capacity: 16)
    var k: Int64 = 0
    while k < len {
        if k > 0 { b.append(unit: 0x2C) }
        let v = justArrGetFast(h, o, k)
        if v.isException { b.discard(); return v.bits }
        if !v.isUndefinedOrNull {
            let f = justGetV(h, v, JA.toLocaleString)
            if f.isException { justFree(h, v); b.discard(); return f.bits }
            if !justIsCallable(h, f) {
                justFree(h, f); justFree(h, v); b.discard()
                return justThrow(h, .typeError, .toLocaleStringNotCallable).bits
            }
            let r = justCall2(h, f, v, locales, options)
            justFree(h, f); justFree(h, v)
            if r.isException { b.discard(); return r.bits }
            let ok = justJoinAppend(h, &b, r)
            justFree(h, r)
            if !ok { b.discard(); return JustValue.exception.bits }
        }
        if b.overflow { break }
        k += 1
    }
    return b.finish().bits
}

// MARK: - keys / values / entries

/// CreateArrayIterator(ToObject(this), kind = magic: JustIterKind). %ArrayIteratorPrototype% and its `next` are
/// BLT-13's (Builtins/TypedProto.swift: `justNewArrayIterator`, `justArrayIteratorNext`, one for arrays and typed arrays).
nonisolated let justArrayIterate: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let ov = justArrThis(h, this, nil)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    return justNewArrayIterator(h, ov, kind: Int(justMagic(callee))).bits
}

// MARK: - Realm link step (after every family is installed)

/// The keys of Array.prototype[@@unscopables] in JSC order (golden snapshot).
nonisolated let justArrayUnscopableNames: [StaticString] = [
    "at", "copyWithin", "entries", "fill", "find", "findIndex", "findLast", "findLastIndex", "flat", "flatMap",
    "includes", "keys", "toReversed", "toSorted", "toSpliced", "values"]

/// %Array.prototype.values% into its intrinsic slot (for-of fast-path identity, arguments @@iterator), and
/// Array.prototype[@@unscopables] (a null-prototype object, the last own key of Array.prototype, {C}).
nonisolated func justLinkArrayIterate(_ h: JustHeapPtr) {
    guard let ap = justIntrinsicObject(h, .arrayProto) else { return }
    let intr = h.pointee.realm.pointee.intrinsics
    let i = justShapeFind(ap.pointee.shape, JA.values)
    if i >= 0 {
        let v = justSlot(ap, Int(i)).pointee
        if v.isObj && intr[Int(JustIntrinsic.arrayProtoValues.rawValue)].isUndefined {
            justDup(v); intr[Int(JustIntrinsic.arrayProtoValues.rawValue)] = v
        }
    }
    // %TypedArray%.prototype.toString IS Array.prototype.toString (jsc, spec 23.2.3.32): BLT-13 installs its own
    // row; replace that slot's value with Array.prototype's function object.
    if let tp = justIntrinsicObject(h, .typedArrayProto) {
        let ai = justShapeFind(ap.pointee.shape, JA.toStringAtom), ti = justShapeFind(tp.pointee.shape, JA.toStringAtom)
        if ai >= 0 && ti >= 0 {
            let f = justSlot(ap, Int(ai)).pointee, slot = justSlot(tp, Int(ti))
            if f.isObj && slot.pointee.bits != f.bits { justDup(f); justFree(h, slot.pointee); slot.pointee = f }
        }
    }
    if intr[Int(JustIntrinsic.arrayProtoUnscopables.rawValue)].isObj { return }
    let u = justNewObject(h, proto: nil)
    for n in justArrayUnscopableNames {
        _ = justDefineValue(h, u, n.withUTF8Buffer { justAtomFromUTF8(h, $0) }, .bool(true), flags: JP.cwe)
    }
    intr[Int(JustIntrinsic.arrayProtoUnscopables.rawValue)] = .obj(u)          // owned by the realm
    justDup(.obj(u))
    _ = justDefineValue(h, ap, JA.symUnscopables, .obj(u), flags: JP.configurable)
}
