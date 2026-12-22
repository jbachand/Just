// TypedProto.swift — BLT-13: %TypedArray%.prototype getters and the read / callback / search / string methods
// (ES 23.2.3), plus %ArrayIteratorPrototype% (23.1.5) for keys / values / entries. Copying methods (copyWithin, set,
// slice, subarray, sort, toSorted) are in TypedProtoCopy.swift.
//
// Every method that calls back into JS (a callback, ToNumber/ToString/ToIntegerOrInfinity of an argument) re-reads
// the length and data pointer afterwards; a detached or shrunk view reads undefined for the missing elements
// (TypedArrayGetElement), exactly as the spec's Get(O, Pk) does.

import Foundation

// MARK: - Getters (23.2.3.2 buffer, .3 byteLength, .4 byteOffset, .21 length, .38 @@toStringTag)

/// magic: 0 buffer, 1 byteLength, 2 byteOffset, 3 length.
nonisolated let justTAGetter: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let o = justTAThis(h, this) else { return JustValue.exception.bits }
    let m = justMagic(callee)
    if m == 0 { return justDupped(.obj(justTABuffer(o))).bits }
    let n = justTALen(o)
    if n < 0 { return JustValue.int(0).bits }
    switch m {
    case 1: return justABNumber(n << JustTAKind.shift(justTAKind(o))).bits
    case 2: return justABNumber(justViewRecord(o).pointee.byteOffset).bits
    default: return justABNumber(n).bits
    }
}

/// An immutable shape identifies its property layout and prototype. Re-read the live getter slot
/// on a hit because an accessor can be replaced while keeping the same layout.
nonisolated struct JustTypedLengthCache {
    var receiver: UnsafeMutablePointer<JustShape>?
    var prototype: UnsafeMutablePointer<JustShape>?
    var holder: UnsafeMutablePointer<JustShape>?
    var slot = 0
    /// The address of the original `length` getter's native function (justTAGetter), 0 until the first fill.
    var fn: UInt64 = 0
}

/// PERF-TYPED-LOOP: justTALengthFast's cache-hit half without a call (justGetFieldMiss's leaf entry): the three
/// shapes are the cached ones and the holder's slot still holds the original getter (its native function and
/// magic are re-read on every use: an accessor can be redefined without a shape change). nil = justTALengthFast.
@inline(__always) nonisolated func justTALengthCached(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue? {
    let lazy = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending
    let s0 = o.pointee.shape
    guard s0 == h.pointee.typedLength.receiver, o.pointee.flags & lazy == 0,
          let p1 = s0.pointee.proto, p1.pointee.flags & lazy == 0 else { return nil }
    let s1 = p1.pointee.shape
    guard s1 == h.pointee.typedLength.prototype, let p2 = s1.pointee.proto, p2.pointee.flags & lazy == 0,
          p2.pointee.shape == h.pointee.typedLength.holder else { return nil }
    let getter = justAccessorCell(justSlot(p2, h.pointee.typedLength.slot).pointee).pointee.getter
    guard getter.isObj, getter.objPtr.pointee.classID == JustClass.nativeFunction.rawValue,
          getter.objPtr.pointee.a == h.pointee.typedLength.fn, justNativeMetaOf(getter.objPtr).magic == 3 else { return nil }
    let n = justTALen(o)
    if n < 0 { return .int(0) }
    return n <= Int(Int32.max) ? .int(Int32(truncatingIfNeeded: n)) : nil
}

/// PERF-OBJ: `ta.length` when the answer is certainly %TypedArray%.prototype's original `length` getter: no own
/// `length`, the [[Prototype]] (%<Kind>.prototype%) has none either, and ITS prototype holds the original accessor.
/// The getter runs no JS, so answering without the call is not observable. nil = ask the generic path.
nonisolated func justTALengthFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue? {
    let lazy = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending
    let s0 = o.pointee.shape
    guard o.pointee.flags & lazy == 0, let p1 = s0.pointee.proto, p1.pointee.flags & lazy == 0 else { return nil }
    let s1 = p1.pointee.shape
    guard let p2 = s1.pointee.proto, p2.pointee.flags & lazy == 0 else { return nil }
    let s2 = p2.pointee.shape
    let cached = h.pointee.typedLength
    let slot: Int
    if cached.receiver == s0 && cached.prototype == s1 && cached.holder == s2 {
        slot = cached.slot
    } else {
        guard h.pointee.classes[Int(p1.pointee.classID)].exotic == nil,
              h.pointee.classes[Int(p2.pointee.classID)].exotic == nil,
              justShapeFind(s0, JA.length) < 0, justShapeFind(s1, JA.length) < 0 else { return nil }
        let i = justShapeFind(s2, JA.length)
        guard i >= 0, UInt32(justShapePropFlags(s2, i)) & JP.kindMask == JP.kindAccessor else { return nil }
        slot = Int(i)
        if !justShapeIsDict(s0) && !justShapeIsDict(s1) && !justShapeIsDict(s2) {
            h.pointee.typedLength = JustTypedLengthCache(receiver: s0, prototype: s1, holder: s2, slot: slot,
                fn: UInt64(UInt(bitPattern: unsafeBitCast(justTAGetter, to: UnsafeRawPointer.self))))
        }
    }
    let getter = justAccessorCell(justSlot(p2, slot).pointee).pointee.getter
    guard justIsNativeFn(getter, justTAGetter), justNativeMetaOf(getter.objPtr).magic == 3 else { return nil }
    let n = justTALen(o)
    return n < 0 ? .int(0) : justABNumber(n)
}

nonisolated let justTAToStringTag: JustNativeFn = { hp, this, _, _, _ in
    let v = JustValue(bits: this)
    guard justIsTypedArray(v) else { return JustValue.undefined.bits }
    return justNewStringASCII(justHeap(hp), JustTAKind.names[justTAKind(v.objPtr)]).bits
}

// MARK: - Callback methods (every, some, forEach, find, findIndex, findLast, findLastIndex)

nonisolated enum JustTAIter {
    static let every: Int16 = 0, some: Int16 = 1, forEach: Int16 = 2, find: Int16 = 3, findIndex: Int16 = 4,
               findLast: Int16 = 5, findLastIndex: Int16 = 6
    static let names: [StaticString] = ["every", "some", "forEach", "find", "findIndex", "findLast", "findLastIndex"]
}

nonisolated let justTAIterate: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let fn = justArg(argv, argc, 0), thisArg = justArg(argv, argc, 1)
    guard justIsCallable(h, fn) else { return justTAThrowMethod(h, JustTAIter.names[Int(m)], JustTAText.callbackSuffix) }
    let ov = JustValue.obj(o)
    let backward = m == JustTAIter.findLast || m == JustTAIter.findLastIndex
    var i = 0
    while i < len {
        let k = backward ? len - 1 - i : i
        let kv = justTAGet(h, o, k)
        let r = justTACall3(h, fn, thisArg, kv, justTAIndexValue(k), ov)
        if r.isException { justFree(h, kv); return r.bits }
        let t = justToBoolean(r)
        justFree(h, r)
        switch m {
        case JustTAIter.every: if !t { justFree(h, kv); return JustValue.falseValue.bits }
        case JustTAIter.some: if t { justFree(h, kv); return JustValue.trueValue.bits }
        case JustTAIter.find, JustTAIter.findLast: if t { return kv.bits }
        case JustTAIter.findIndex, JustTAIter.findLastIndex: if t { justFree(h, kv); return justTAIndexValue(k).bits }
        default: break
        }
        justFree(h, kv)
        i += 1
    }
    switch m {
    case JustTAIter.every: return JustValue.trueValue.bits
    case JustTAIter.some: return JustValue.falseValue.bits
    case JustTAIter.findIndex, JustTAIter.findLastIndex: return JustValue.int(-1).bits
    default: return JustValue.undefined.bits
    }
}

/// map (23.2.3.22)
nonisolated let justTAMap: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let fn = justArg(argv, argc, 0), thisArg = justArg(argv, argc, 1)
    guard justIsCallable(h, fn) else { return justTAThrowMethod(h, "map", JustTAText.callbackSuffix) }
    let a = justTASpeciesCreate(h, o, length: len)
    if a.isException { return a.bits }
    for k in 0..<len {
        let kv = justTAGet(h, o, k)
        let r = justTACall3(h, fn, thisArg, kv, justTAIndexValue(k), .obj(o))
        justFree(h, kv)
        if r.isException { justFree(h, a); return r.bits }
        let ok = justTASet(h, a.objPtr, k, r)
        justFree(h, r)
        if !ok { justFree(h, a); return JustValue.exception.bits }
    }
    return a.bits
}

/// filter (23.2.3.10)
nonisolated let justTAFilter: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let fn = justArg(argv, argc, 0), thisArg = justArg(argv, argc, 1)
    guard justIsCallable(h, fn) else { return justTAThrowMethod(h, "filter", JustTAText.callbackSuffix) }
    var kept = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &kept) }
    for k in 0..<len {
        let kv = justTAGet(h, o, k)
        let r = justTACall3(h, fn, thisArg, kv, justTAIndexValue(k), .obj(o))
        if r.isException { justFree(h, kv); return r.bits }
        if justToBoolean(r) { justListAppend(h, &kept, kv) } else { justFree(h, kv) }
        justFree(h, r)
    }
    let a = justTASpeciesCreate(h, o, length: kept.count)
    if a.isException { return a.bits }
    for n in 0..<kept.count where !justTASet(h, a.objPtr, n, kept.ptr.unsafelyUnwrapped[n]) {
        justFree(h, a); return JustValue.exception.bits
    }
    return a.bits
}

/// reduce / reduceRight (23.2.3.23-24). magic 1 = right.
nonisolated let justTAReduce: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let right = justMagic(callee) == 1
    let name: StaticString = right ? "reduceRight" : "reduce"
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let fn = justArg(argv, argc, 0)
    guard justIsCallable(h, fn) else { return justTAThrowMethod(h, name, JustTAText.callbackSuffix) }
    var i = 0
    var acc: JustValue
    if justArgc(argc) >= 2 {
        acc = justDupped(justArg(argv, argc, 1))
    } else {
        if len == 0 { return justTAThrowMethod(h, name, JustTAText.reduceEmptySuffix) }
        acc = justTAGet(h, o, right ? len - 1 : 0)
        i = 1
    }
    while i < len {
        let k = right ? len - 1 - i : i
        let kv = justTAGet(h, o, k)
        let r = justTACall4(h, fn, .undefined, acc, kv, justTAIndexValue(k), .obj(o))
        justFree(h, kv); justFree(h, acc)
        if r.isException { return r.bits }
        acc = r
        i += 1
    }
    return acc.bits
}

// MARK: - Search (includes 23.2.3.16, indexOf 23.2.3.17, lastIndexOf 23.2.3.20)

/// The raw bits a BigInt `v` has as an element of BigInt kind `k`, nil when it is out of the kind's range.
nonisolated func justTABigIntRaw(_ k: Int, _ v: JustValue) -> UInt64? {
    let (neg, p, n) = jbOf(v)
    if n > 2 { return nil }
    var mag: UInt64 = n > 0 ? UInt64(p[0]) : 0
    if n > 1 { mag |= UInt64(p[1]) << 32 }
    if k == JustTAKind.bigUint64 { return neg && mag != 0 ? nil : mag }
    if neg { return mag > 1 << 63 ? nil : 0 &- mag }
    return mag >= 1 << 63 ? nil : mag
}

/// magic 0 includes, 1 indexOf, 2 lastIndexOf.
nonisolated let justTASearch: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let notFound: JustValue = m == 0 ? .falseValue : .int(-1)
    if len == 0 { return notFound.bits }
    let target = justArg(argv, argc, 0)
    var from = 0, to = len, step = 1                     // k runs from, from+step, ... while != to
    if m == 2 {
        var n = Double(len - 1)
        if justArgc(argc) > 1 {
            guard let d = justToIntegerOrInfinity(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
            n = d
        }
        if n == -.infinity { return notFound.bits }
        let k = n >= 0 ? min(n, Double(len - 1)) : Double(len) + n
        if k < 0 { return notFound.bits }
        from = Int(k); to = -1; step = -1
    } else {
        guard let n = justToIntegerOrInfinity(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
        if n == .infinity { return notFound.bits }
        let k = n >= 0 ? n : max(Double(len) + n, 0)
        if k >= Double(len) { return notFound.bits }
        from = Int(k)
    }
    // No JS runs from here on: the elements that still exist are [0, cur).
    let cur = max(justTALen(o), 0)
    let kind = justTAKind(o)
    let found: (Int) -> JustValue = { k in m == 0 ? .trueValue : justTAIndexValue(k) }
    var k = from
    if JustTAKind.isBigInt(kind) {
        if target.isBigInt, let raw = justTABigIntRaw(kind, target) {
            while k != to {
                if k < cur && justTALoadRaw(kind, justTAData(o) + (k << 3)) == raw { return found(k).bits }
                k += step
            }
        }
    } else if target.isNumber {
        let d = target.number
        let sh = JustTAKind.shift(kind)
        if d.isNaN {
            if m == 0 && kind >= JustTAKind.float16 {
                while k != to {
                    if k < cur && justTALoadDouble(kind, justTAData(o) + (k << sh)).isNaN { return found(k).bits }
                    k += step
                }
            }
        } else {
            while k != to {
                if k < cur && justTALoadDouble(kind, justTAData(o) + (k << sh)) == d { return found(k).bits }
                k += step
            }
        }
    }
    // includes: an element that no longer exists reads undefined (no HasProperty test).
    if m == 0 && target.isUndefined && max(from, cur) < len { return JustValue.trueValue.bits }
    return notFound.bits
}

// MARK: - join / toString / toLocaleString (23.2.3.18, Array.prototype.toString 23.1.3.36, 23.2.3.32)

nonisolated let justTAJoin: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let sv = justArg(argv, argc, 0)
    let sep: JustValue = sv.isUndefined ? justNewStringASCII(h, ",") : justToString(h, sv)
    if sep.isException { return sep.bits }
    defer { justFree(h, sep) }
    let cur = max(justTALen(o), 0)                       // ToString(separator) may have detached or resized
    let kind = justTAKind(o)
    var b = JustStringBuilder(h, capacity: len * 2)
    for k in 0..<len {
        if k > 0 { b.append(string: sep) }
        if k >= cur { continue }
        let p = justTAData(o) + (k << JustTAKind.shift(kind))
        if JustTAKind.isBigInt(kind) {
            let v = justTADecode(h, kind, justTALoadRaw(kind, p))
            let s = justBigIntToString(h, v, radix: 10)
            justFree(h, v)
            if s.isException { b.discard(); return s.bits }
            b.append(string: s)
            justFree(h, s)
        } else {
            b.append(number: justTALoadDouble(kind, p))
        }
    }
    return b.finish().bits
}

/// %TypedArray%.prototype.toString = Array.prototype.toString (generic): Invoke join, else Object.prototype.toString.
nonisolated let justTAToString: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let ov = justToObject(h, JustValue(bits: this))
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let f = justGet(h, ov.objPtr, JA.join)
    if f.isException { return f.bits }
    defer { justFree(h, f) }
    if justIsCallable(h, f) { return justCall(h, f, ov, nil, 0).bits }
    return justObjectProtoToString(hp, ov.bits, argv, 0, callee)
}

nonisolated let justTAToLocaleString: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    var r = justEmptyString(h)
    for k in 0..<len {
        if k > 0 { r = justConcat(h, r, justNewStringASCII(h, ",")); if r.isException { return r.bits } }
        let e = justTAGet(h, o, k)
        if e.isUndefinedOrNull { continue }
        let f = justGetV(h, e, JA.toLocaleString)
        if f.isException { justFree(h, e); justFree(h, r); return f.bits }
        guard justIsCallable(h, f) else {
            justFree(h, f); justFree(h, e); justFree(h, r)
            return justThrow(h, .typeError, justJscNotAFunctionBase(h, f)).bits
        }
        let s = justCall(h, f, e, nil, 0)
        justFree(h, f); justFree(h, e)
        if s.isException { justFree(h, r); return s.bits }
        let ss = justToString(h, s)
        justFree(h, s)
        if ss.isException { justFree(h, r); return ss.bits }
        r = justConcat(h, r, ss)
        if r.isException { return r.bits }
    }
    return r.bits
}

// MARK: - at / with / fill / reverse / toReversed

nonisolated let justTAAt: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    guard let rel = justToIntegerOrInfinity(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    let k = rel >= 0 ? rel : Double(len) + rel
    if k < 0 || k >= Double(len) { return JustValue.undefined.bits }
    return justTAGet(h, o, Int(k)).bits
}

nonisolated let justTAWith: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    guard let rel = justToIntegerOrInfinity(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    let actual = rel >= 0 ? rel : Double(len) + rel
    let kind = justTAKind(o)
    guard let raw = justTAToRaw(h, kind, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    guard let ai = justTAValidIndex(o, actual) else { return justTAThrow(h, .rangeError, JustTAText.indexRange) }
    let a = justNewTypedArray(h, kind: kind, length: len)
    if a.isException { return a.bits }
    let cur = justTALen(o)
    let n = min(len, max(cur, 0))
    justTACopyElements(o, 0, a.objPtr, 0, n, sequential: false)
    var k = n
    while k < len {                                      // elements gone since the call began read undefined
        if !justTASet(h, a.objPtr, k, .undefined) { justFree(h, a); return JustValue.exception.bits }
        k += 1
    }
    justTAPutRaw(a.objPtr, ai, raw)
    return a.bits
}

nonisolated let justTAFill: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let kind = justTAKind(o)
    guard let raw = justTAToRaw(h, kind, justArg(argv, argc, 0)),
          let s = justRelativeIndex(h, justArg(argv, argc, 1), length: Int64(len), default: 0),
          let e = justRelativeIndex(h, justArg(argv, argc, 2), length: Int64(len), default: Int64(len)) else {
        return JustValue.exception.bits
    }
    let cur = justTALen(o)
    if cur < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    let end = min(Int(e), cur)
    var k = Int(s)
    if k < end {
        let sh = JustTAKind.shift(kind)
        let p = justTAData(o)
        if sh == 0 { memset(p + k, Int32(truncatingIfNeeded: raw), end - k) }
        else { while k < end { justTAStoreRaw(kind, p + (k << sh), raw); k += 1 } }
    }
    justDup(JustValue(bits: this))
    return this
}

/// magic 0 reverse (in place), 1 toReversed.
nonisolated let justTAReverse: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let (o, len) = justTAValidate(h, this) else { return JustValue.exception.bits }
    let kind = justTAKind(o), sh = JustTAKind.shift(kind)
    if justMagic(callee) == 1 {
        let a = justNewTypedArray(h, kind: kind, length: len)
        if a.isException { return a.bits }
        let src = justTAData(o), dst = len > 0 ? justTAData(a.objPtr) : src
        for k in 0..<len { justTAStoreRaw(kind, dst + (k << sh), justTALoadRaw(kind, src + ((len - 1 - k) << sh))) }
        return a.bits
    }
    if len > 1 {
        let p = justTAData(o)
        var lo = 0, hi = len - 1
        while lo < hi {
            let a = justTALoadRaw(kind, p + (lo << sh)), b = justTALoadRaw(kind, p + (hi << sh))
            justTAStoreRaw(kind, p + (lo << sh), b); justTAStoreRaw(kind, p + (hi << sh), a)
            lo += 1; hi -= 1
        }
    }
    justDup(JustValue(bits: this))
    return this
}

// MARK: - keys / values / entries and %ArrayIteratorPrototype%

/// Array iterator object: class .arrayIterator, `a` = the iterated object (owned; undefined once exhausted),
/// `b` = kind << 56 | next index (kind 0 keys, 1 values, 2 entries).
nonisolated func justNewArrayIterator(_ h: JustHeapPtr, _ obj: JustValue, kind: Int) -> JustValue {
    let proto = justIntrinsicObject(h, .arrayIteratorProto) ?? justArrayIteratorProtoObject(h)
    justDup(obj)
    return justNewWithPayload(h, proto: proto, class: JustClass.arrayIterator.rawValue, a: obj.bits, b: UInt64(kind) << 56)
}

/// %ArrayIteratorPrototype% (installed by justTypedArrayFamilies; a pristine realm gets it on first use).
nonisolated func justArrayIteratorProtoObject(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
    if let p = justIntrinsicObject(h, .arrayIteratorProto) { return p }
    justInstallFamily(h, justArrayIteratorFamily, defs: nil)
    return justIntrinsicObject(h, .arrayIteratorProto)!
}

/// magic 0 keys, 1 values, 2 entries.
nonisolated let justTAIteratorMethod: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let (o, _) = justTAValidate(h, this) else { return JustValue.exception.bits }
    return justNewArrayIterator(h, .obj(o), kind: Int(justMagic(callee))).bits
}

/// %ArrayIteratorPrototype%.next (23.1.5.2.1, the CreateArrayIterator closure as a state machine).
nonisolated let justArrayIteratorNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let it = justThisOfClass(this, .arrayIterator) else { return justTAThrow(h, .typeError, JustTAText.arrayIteratorThis) }
    let a = JustValue(bits: it.pointee.a)
    if a.isUndefined { return justIterResult(h, .undefined, done: true).bits }
    let kind = Int(it.pointee.b >> 56)
    let idx = Int(it.pointee.b & 0x00FF_FFFF_FFFF_FFFF)
    let len: Int
    if justIsTypedArray(a) {
        let n = justTALen(a.objPtr)
        if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
        len = n
    } else {
        guard let n = justTALengthOfArrayLike(h, a.objPtr) else { return JustValue.exception.bits }
        len = n
    }
    if idx >= len {
        it.pointee.a = JustValue.undefined.bits
        justFree(h, a)
        return justIterResult(h, .undefined, done: true).bits
    }
    it.pointee.b = UInt64(kind) << 56 | UInt64(idx + 1)
    if kind == 0 { return justIterResult(h, justTAIndexValue(idx), done: false).bits }
    let v = justIsTypedArray(a) ? justTAGet(h, a.objPtr, idx) : justTAGetIndexed(h, a.objPtr, idx)
    if v.isException { return v.bits }
    if kind == 1 { return justIterResult(h, v, done: false).bits }
    var pair = (justTAIndexValue(idx), v)
    let arr = withUnsafePointer(to: &pair) { $0.withMemoryRebound(to: JustValue.self, capacity: 2) { justNewArrayFrom(h, $0, 2, consume: true) } }
    return justIterResult(h, arr, done: false).bits
}

nonisolated let justArrayIteratorFamily = JustFamily(
    protoSlot: .arrayIteratorProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto, instanceClass: .arrayIterator,
    ctor: nil, globalName: nil, statics: [],
    protoMembers: [.method(.atom(JA.next), len: 0, justArrayIteratorNext),
                   .constant(.atom(JA.symToStringTag), .string("Array Iterator"), attrs: [.c])], species: false)
