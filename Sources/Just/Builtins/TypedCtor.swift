// TypedCtor.swift — BLT-13: %TypedArray% and the 12 typed-array constructors (ES 23.2.1–23.2.7), from / of,
// TypedArraySpeciesCreate / TypedArrayCreateFromConstructor, and the BLT-00 families.
//
// Constructor order is the spec's, which iOS 27 JSC follows (macOS 26 jsc, the Golden/typedarray.* capture, read the
// prototype first for a primitive length and after ToIndex(byteOffset) for a buffer; TypedArrayTests.specOverJsc):
//   * a primitive length: ToIndex(length), then GetPrototypeFromConstructor;
//   * a typed array / iterable / array-like / ArrayBuffer: GetPrototypeFromConstructor first, then for a buffer
//     InitializeTypedArrayFromArrayBuffer (justTABufferRange).

import Foundation

// MARK: - Shared conversions

/// ToIndex with jsc's per-argument texts. nil = exception.
nonisolated func justTAToIndex(_ h: JustHeapPtr, _ v: JustValue, negative: StaticString, tooLarge: StaticString) -> Int? {
    if v.isUndefined { return 0 }
    if v.isInt && v.int32 >= 0 { return Int(v.int32) }
    guard let d = justToIntegerOrInfinity(h, v) else { return nil }
    if d < 0 { _ = justTAThrow(h, .rangeError, negative); return nil }
    if d > justABMaxIndex { _ = justTAThrow(h, .rangeError, tooLarge); return nil }
    return Int(d)
}

/// The prototype for a new instance of kind `k` (GetPrototypeFromConstructor). Owned, or `.exception`.
@inline(__always) nonisolated func justTAProtoFrom(_ h: JustHeapPtr, _ nt: JustValue, _ callee: UnsafeMutableRawPointer, _ k: Int) -> JustValue {
    if nt.isObj && nt.objPtr == justCallee(callee) { return justDupped(justIntrinsic(h, JustTAKind.protos[k])) }
    return justProtoFromConstructor(h, nt, JustTAKind.protos[k])
}

/// Copies `n` elements from typed array `src` (kind sk, from element `si`) into `dst` (kind dk, from element `di`).
/// The caller checked bounds and content types. Same element type: bytes. BigInt <-> BigInt reinterprets the 64 bits;
/// Number kinds convert through Double. Two views of one buffer:
///   * `sequential` (slice, 23.2.3.27): the spec's forward byte loop for one type, element by element otherwise;
///   * else (set / construct, SetTypedArrayFromTypedArray clones an overlapping source): memmove for one type,
///     every source element read before the first write otherwise.
nonisolated func justTACopyElements(_ src: UnsafeMutablePointer<JustObject>, _ si: Int, _ dst: UnsafeMutablePointer<JustObject>,
                                    _ di: Int, _ n: Int, sequential: Bool) {
    if n <= 0 { return }
    let sk = justTAKind(src), dk = justTAKind(dst)
    let ss = JustTAKind.shift(sk), ds = JustTAKind.shift(dk)
    let sp = justTAData(src) + (si << ss), dp = justTAData(dst) + (di << ds)
    let shared = justTABuffer(src) == justTABuffer(dst)
    if sk == dk || (JustTAKind.isBigInt(sk) && JustTAKind.isBigInt(dk)) {
        let bytes = n << ss
        if sequential && shared && dp > sp && dp < sp + bytes {
            let s8 = sp.assumingMemoryBound(to: UInt8.self), d8 = dp.assumingMemoryBound(to: UInt8.self)
            var i = 0
            while i < bytes { d8[i] = s8[i]; i &+= 1 }
        } else {
            memmove(dp, sp, bytes)
        }
        return
    }
    if shared && !sequential {
        let tmp = UnsafeMutablePointer<UInt64>.allocate(capacity: n)
        defer { tmp.deallocate() }
        for i in 0..<n { tmp[i] = justTALoadRaw(sk, sp + (i << ss)) }
        for i in 0..<n { justTAStoreRaw(dk, dp + (i << ds), justTAConvertRaw(sk, dk, tmp[i])) }
        return
    }
    for i in 0..<n { justTAStoreRaw(dk, dp + (i << ds), justTAConvertRaw(sk, dk, justTALoadRaw(sk, sp + (i << ss)))) }
}
/// Raw element of kind `sk` as raw element of kind `dk` (same content type).
@inline(__always) nonisolated func justTAConvertRaw(_ sk: Int, _ dk: Int, _ raw: UInt64) -> UInt64 {
    if JustTAKind.isBigInt(sk) { return raw }
    var b = raw
    let d = withUnsafeBytes(of: &b) { justTALoadDouble(sk, $0.baseAddress!) }
    return justTAEncodeNumber(dk, d)
}

// MARK: - Iteration helper (IteratorToList(GetIteratorFromMethod(obj, method)))

nonisolated func justTAIteratorToList(_ h: JustHeapPtr, _ obj: JustValue, _ method: JustValue, _ out: inout JustValueList) -> Bool {
    let it = justCall(h, method, obj, nil, 0)
    if it.isException { return false }
    guard it.isObj else { justFree(h, it); _ = justTAThrow(h, .typeError, JustTAText.iteratorNotObject); return false }
    defer { justFree(h, it) }
    let next = justGet(h, it.objPtr, JA.next)
    if next.isException { return false }
    defer { justFree(h, next) }
    while true {
        let r = justCall(h, next, it, nil, 0)
        if r.isException { return false }
        guard r.isObj else { justFree(h, r); _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
        let done = justGet(h, r.objPtr, JA.done)
        if done.isException { justFree(h, r); return false }
        let isDone = justToBoolean(done)
        justFree(h, done)
        if isDone { justFree(h, r); return true }
        let v = justGet(h, r.objPtr, JA.value)
        justFree(h, r)
        if v.isException { return false }
        justListAppend(h, &out, v)
    }
}

/// The values of an iterable `obj` whose @@iterator is `method` (owned, not undefined): engine iteration for an Array
/// under the array-iterator protector, else the protocol. false = exception (list freed by the caller).
nonisolated func justTACollect(_ h: JustHeapPtr, _ obj: JustValue, _ method: JustValue, _ out: inout JustValueList) -> Bool {
    justTAIteratorToList(h, obj, method, &out)
}

/// LengthOfArrayLike. nil = exception.
nonisolated func justTALengthOfArrayLike(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int? {
    let l = justGet(h, o, JA.length)
    if l.isException { return nil }
    defer { justFree(h, l) }
    guard let n = justToLength(h, l) else { return nil }
    // arm64_32 (32-bit Int): a length past Int.max cannot be allocated (64-bit: always fits).
    guard let r = Int(exactly: n) else { _ = justThrow(h, .rangeError, .outOfMemory); return nil }
    return r
}
/// Get(o, ToString(i)).
@inline(__always) nonisolated func justTAGetIndexed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int) -> JustValue {
    if Int64(i) < 0xFFFF_FFFF { return justGetIndex(h, o, UInt32(i)) }
    return justGet(h, o, justAtom(h, String(i)))
}

/// Fills a fresh typed array from owned values (consumed). false = exception (remaining values freed).
nonisolated func justTAFillFromList(_ h: JustHeapPtr, _ ta: UnsafeMutablePointer<JustObject>, _ list: inout JustValueList) -> Bool {
    var ok = true
    for i in 0..<list.count {
        let v = list.ptr.unsafelyUnwrapped[i]
        list.ptr.unsafelyUnwrapped[i] = .undefined
        if ok && !justTASet(h, ta, i, v) { ok = false }
        justFree(h, v)
    }
    return ok
}

// MARK: - Buffer argument (InitializeTypedArrayFromArrayBuffer, 23.2.5.1.3)

/// The view's (byteOffset, length, lengthTracking) over `buf`, or nil with JSC's error set. `newLength` nil = absent.
/// Steps 6-9: `off` is already ToIndex'd and aligned.
nonisolated func justTABufferRange(_ h: JustHeapPtr, _ k: Int, _ buf: UnsafeMutablePointer<JustObject>, _ off: Int,
                                   _ newLength: Int?) -> (Int, Int, Bool)? {
    if justBufferIsDetached(buf) { _ = justTAThrow(h, .typeError, JustTAText.bufferDetached); return nil }
    let size = 1 << JustTAKind.shift(k)
    let bl = justBufferByteLength(buf)
    if let n = newLength {
        if off + n * size > bl { _ = justTAThrow(h, .rangeError, JustTAText.lengthOutOfRange); return nil }
        return (off, n, false)
    }
    if justBufferIsResizable(buf) {                       // a growable SharedArrayBuffer tracks too
        if off > bl { _ = justTAThrow(h, .rangeError, JustTAText.offsetExceeds); return nil }
        return (off, 0, true)
    }
    if bl % size != 0 { _ = justTAThrow(h, .rangeError, JustTAText.notMultiple); return nil }
    if off > bl { _ = justTAThrow(h, .rangeError, JustTAText.lengthOutOfRange); return nil }
    return (off, (bl - off) / size, false)
}

nonisolated func justTAFromBuffer(_ h: JustHeapPtr, _ k: Int, _ buf: UnsafeMutablePointer<JustObject>,
                                  _ argv: UnsafeMutableRawPointer, _ argc: Int32, _ nt: JustValue,
                                  _ callee: UnsafeMutableRawPointer) -> JustValue {
    let pv = justTAProtoFrom(h, nt, callee, k)
    if pv.isException { return pv }
    defer { justFree(h, pv) }
    guard let off = justTAToIndex(h, justArg(argv, argc, 1), negative: JustTAText.offsetNegative,
                                  tooLarge: JustTAText.offsetTooLarge) else { return .exception }
    if off % (1 << JustTAKind.shift(k)) != 0 { return JustValue(bits: justTAThrow(h, .rangeError, JustTAText.offsetModulo)) }
    let lv = justArg(argv, argc, 2)
    var newLength: Int? = nil
    if !lv.isUndefined {
        guard let n = justTAToIndex(h, lv, negative: JustTAText.lengthNegative, tooLarge: JustTAText.lengthTooLarge) else { return .exception }
        newLength = n
    }
    guard let (o, n, tracking) = justTABufferRange(h, k, buf, off, newLength) else { return .exception }
    return justNewTypedArrayView(h, kind: k, buffer: buf, byteOffset: o, length: n, lengthTracking: tracking,
                                 proto: pv.isObj ? pv.objPtr : nil)
}

// MARK: - The constructors (ES 23.2.5.1)

nonisolated func justTAConstruct(_ hp: UnsafeMutableRawPointer, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                 _ argc: Int32, _ callee: UnsafeMutableRawPointer, _ k: Int) -> UInt64 {
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, JustTAKind.names[k]).bits }
    let nt = JustValue(bits: this)
    let first = justArg(argv, argc, 0)
    if first.isObj, justIsAnyArrayBuffer(first) { return justTAFromBuffer(h, k, first.objPtr, argv, argc, nt, callee).bits }
    if !first.isObj {
        // Primitive (or absent): ToIndex(length) before GetPrototypeFromConstructor (23.2.5.1 step 6).
        guard let n = justTAToIndex(h, first, negative: JustTAText.lengthNegative, tooLarge: JustTAText.lengthTooLarge) else {
            return JustValue.exception.bits
        }
        let pv = justTAProtoFrom(h, nt, callee, k)
        if pv.isException { return pv.bits }
        defer { justFree(h, pv) }
        return justNewTypedArray(h, kind: k, length: n, proto: pv.isObj ? pv.objPtr : nil).bits
    }
    let pv = justTAProtoFrom(h, nt, callee, k)
    if pv.isException { return pv.bits }
    defer { justFree(h, pv) }
    let proto: UnsafeMutablePointer<JustObject>? = pv.isObj ? pv.objPtr : nil
    let src = first.objPtr
    if justIsTypedArrayClass(src.pointee.classID) {
        // InitializeTypedArrayFromTypedArray
        let n = justTALen(src)
        if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
        if JustTAKind.isBigInt(justTAKind(src)) != JustTAKind.isBigInt(k) { return justTAThrow(h, .typeError, JustTAText.contentNew) }
        let v = justNewTypedArray(h, kind: k, length: n, proto: proto)
        if v.isException { return v.bits }
        justTACopyElements(src, 0, v.objPtr, 0, n, sequential: false)
        return v.bits
    }
    // An iterable (GetMethod(@@iterator); jsc's "is not iterable" when it is not callable) or an array-like.
    let m = justGetV(h, first, JA.symIterator)
    if m.isException { return m.bits }
    if !m.isUndefinedOrNull {
        defer { justFree(h, m) }
        guard justIsCallable(h, m) else { return justThrow(h, .typeError, justJscNotIterableText(first)).bits }
        var list = JustValueList(ptr: nil, count: 0, cap: 0)
        defer { justListFree(h, &list) }
        if !justTACollect(h, first, m, &list) { return JustValue.exception.bits }
        let v = justNewTypedArray(h, kind: k, length: list.count, proto: proto)
        if v.isException { return v.bits }
        if !justTAFillFromList(h, v.objPtr, &list) { justFree(h, v); return JustValue.exception.bits }
        return v.bits
    }
    guard let n = justTALengthOfArrayLike(h, src) else { return JustValue.exception.bits }
    let v = justNewTypedArray(h, kind: k, length: n, proto: proto)
    if v.isException { return v.bits }
    for i in 0..<n {
        let e = justTAGetIndexed(h, src, i)
        if e.isException { justFree(h, v); return e.bits }
        let ok = justTASet(h, v.objPtr, i, e)
        justFree(h, e)
        if !ok { justFree(h, v); return JustValue.exception.bits }
    }
    return v.bits
}

nonisolated let justUint8ClampedArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 0) }
nonisolated let justInt8ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 1) }
nonisolated let justUint8ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 2) }
nonisolated let justInt16ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 3) }
nonisolated let justUint16ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 4) }
nonisolated let justInt32ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 5) }
nonisolated let justUint32ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 6) }
nonisolated let justFloat16ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 7) }
nonisolated let justFloat32ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 8) }
nonisolated let justFloat64ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 9) }
nonisolated let justBigInt64ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 10) }
nonisolated let justBigUint64ArrayCtor: JustNativeFn = { justTAConstruct($0, $1, $2, $3, $4, 11) }

/// %TypedArray% (23.2.1.1): always throws.
nonisolated let justTypedArrayAbstractCtor: JustNativeFn = { hp, _, _, _, _ in
    justTAThrow(justHeap(hp), .typeError, JustTAText.abstractCtor)
}

// MARK: - TypedArrayCreateFromConstructor / TypedArraySpeciesCreate

/// The kind whose intrinsic constructor `c` is, or nil.
@inline(__always) nonisolated func justTAIntrinsicKind(_ h: JustHeapPtr, _ c: JustValue) -> Int? {
    guard c.isObj else { return nil }
    for k in 0..<JustTAKind.count where justIntrinsicObject(h, JustTAKind.ctors[k]) == c.objPtr { return k }
    return nil
}

/// Construct(c, «buffer, byteOffset, length?») (values borrowed).
nonisolated func justTAConstructView(_ h: JustHeapPtr, _ c: JustValue, _ buf: UnsafeMutablePointer<JustObject>, _ off: Int, _ len: Int?) -> JustValue {
    var args = (JustValue.obj(buf), justTAIndexValue(off), len.map { justTAIndexValue($0) } ?? JustValue.undefined)
    let n = len == nil ? 2 : 3
    return withUnsafePointer(to: &args) { $0.withMemoryRebound(to: JustValue.self, capacity: 3) { justConstruct(h, c, newTarget: c, $0, n) } }
}

/// TypedArrayCreateFromConstructor: Construct(c, «n») (or «buffer, byteOffset, length?» when `view` is given), then
/// ValidateTypedArray with the caller's texts (`notTA` nil = the receiver texts) and, for a length argument, the
/// minimum length. Owned typed array or `.exception`.
nonisolated func justTACreateFromCtor(_ h: JustHeapPtr, _ c: JustValue, length n: Int,
                                      view: (UnsafeMutablePointer<JustObject>, Int, Int?)? = nil,
                                      notTA: StaticString?, short: StaticString) -> JustValue {
    let r: JustValue
    if let (buf, off, len) = view {
        r = justTAConstructView(h, c, buf, off, len)
    } else if let k = justTAIntrinsicKind(h, c) {
        // The realm's own constructor: Construct would only read its non-writable, non-configurable `prototype`.
        r = justNewTypedArray(h, kind: k, length: n)
    } else {
        var a = justTAIndexValue(n)
        r = withUnsafePointer(to: &a) { justConstruct(h, c, newTarget: c, $0, 1) }
    }
    if r.isException { return r }
    if !justIsTypedArray(r) {
        let wasObj = r.isObj
        justFree(h, r)
        return JustValue(bits: justTAThrow(h, .typeError, notTA ?? (wasObj ? JustTAText.receiver : JustTAText.receiverNotObject)))
    }
    let len = justTALen(r.objPtr)
    if len < 0 { justFree(h, r); return JustValue(bits: justTAThrow(h, .typeError, JustTAText.detached)) }
    if view == nil && len < n { justFree(h, r); return JustValue(bits: justTAThrow(h, .typeError, short)) }
    return r
}

/// TypedArraySpeciesCreate(exemplar, «n») / «buffer, offset, length?» with jsc's texts. Owned or `.exception`.
nonisolated func justTASpeciesCreate(_ h: JustHeapPtr, _ ex: UnsafeMutablePointer<JustObject>, length n: Int,
                                     view: (UnsafeMutablePointer<JustObject>, Int, Int?)? = nil) -> JustValue {
    let k = justTAKind(ex)
    let c = justGet(h, ex, JA.constructor)
    if c.isException { return c }
    var ctor: JustValue = .undefined
    if !c.isUndefined {
        guard c.isObj else { justFree(h, c); return JustValue(bits: justTAThrow(h, .typeError, JustTAText.ctorNotObject)) }
        let s = justGet(h, c.objPtr, JA.symSpecies)
        justFree(h, c)
        if s.isException { return s }
        if !s.isUndefinedOrNull {
            if !justIsConstructor(h, s) { justFree(h, s); return JustValue(bits: justTAThrow(h, .typeError, JustTAText.speciesNotCtor)) }
            ctor = s
        }
    }
    if ctor.isUndefined { ctor = justDupped(justIntrinsic(h, JustTAKind.ctors[k])) }
    defer { justFree(h, ctor) }
    let r: JustValue
    if view == nil, let kk = justTAIntrinsicKind(h, ctor), kk == k {
        r = justNewTypedArray(h, kind: k, length: n)            // unobservable Construct of the default
    } else {
        r = justTACreateFromCtor(h, ctor, length: n, view: view, notTA: JustTAText.speciesNotTA, short: JustTAText.speciesShort)
    }
    if r.isException { return r }
    if JustTAKind.isBigInt(justTAKind(r.objPtr)) != JustTAKind.isBigInt(k) {
        justFree(h, r)
        return JustValue(bits: justTAThrow(h, .typeError, JustTAText.speciesContent))
    }
    return r
}

// MARK: - %TypedArray%.from / .of (23.2.2.1, 23.2.2.2)

nonisolated let justTAFrom: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    if !justIsConstructor(h, c) { return justTAThrow(h, .typeError, JustTAText.fromThis) }
    let source = justArg(argv, argc, 0), mapfn = justArg(argv, argc, 1), thisArg = justArg(argv, argc, 2)
    let mapping = !mapfn.isUndefined
    if mapping && !justIsCallable(h, mapfn) { return justTAThrow(h, .typeError, JustTAText.fromMap) }
    let m = justGetV(h, source, JA.symIterator)
    if m.isException { return m.bits }
    func store(_ t: JustValue, _ i: Int, _ kv: JustValue) -> Bool {
        var v = kv
        if mapping {
            let mv = justCall2(h, mapfn, thisArg, kv, justTAIndexValue(i))
            if mv.isException { return false }
            v = mv
        } else { justDup(v) }
        return justSetIndexed(h, t.objPtr, i, v)
    }
    if !m.isUndefinedOrNull {
        defer { justFree(h, m) }
        guard justIsCallable(h, m) else { return justTAThrow(h, .typeError, JustTAText.fromIterator) }
        var list = JustValueList(ptr: nil, count: 0, cap: 0)
        defer { justListFree(h, &list) }
        if !justTACollect(h, source, m, &list) { return JustValue.exception.bits }
        let t = justTACreateFromCtor(h, c, length: list.count, notTA: nil, short: JustTAText.fromShort)
        if t.isException { return t.bits }
        for i in 0..<list.count where !store(t, i, list.ptr.unsafelyUnwrapped[i]) { justFree(h, t); return JustValue.exception.bits }
        return t.bits
    }
    let ov = justToObject(h, source)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    guard let n = justTALengthOfArrayLike(h, ov.objPtr) else { return JustValue.exception.bits }
    let t = justTACreateFromCtor(h, c, length: n, notTA: nil, short: JustTAText.fromShort)
    if t.isException { return t.bits }
    for i in 0..<n {
        let kv = justTAGetIndexed(h, ov.objPtr, i)
        if kv.isException { justFree(h, t); return kv.bits }
        let ok = store(t, i, kv)
        justFree(h, kv)
        if !ok { justFree(h, t); return JustValue.exception.bits }
    }
    return t.bits
}

nonisolated let justTAOf: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    if !justIsConstructor(h, c) { return justTAThrow(h, .typeError, JustTAText.ofThis) }
    let n = justArgc(argc)
    let t = justTACreateFromCtor(h, c, length: n, notTA: nil, short: JustTAText.ofShort)
    if t.isException { return t.bits }
    for i in 0..<n {
        let v = justArg(argv, argc, i)
        justDup(v)
        if !justSetIndexed(h, t.objPtr, i, v) { justFree(h, t); return JustValue.exception.bits }
    }
    return t.bits
}

/// Set(O, ToString(i), v, true) (`v` consumed). false = exception.
@inline(__always) nonisolated func justSetIndexed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int, _ v: JustValue) -> Bool {
    if Int64(i) < 0xFFFF_FFFF { return justSetIndex(h, o, UInt32(i), v, flags: JP.throwFlag) >= 0 }
    return justSet(h, o, justAtom(h, String(i)), v, flags: JP.throwFlag) >= 0
}

// MARK: - Families (JSC key order: Tests/JustTests/Golden/intrinsics.jsc.txt)

nonisolated let justTypedArrayFamily = JustFamily(
    protoSlot: .typedArrayProto, ctorSlot: .typedArrayCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "TypedArray", len: 0, fn: justTypedArrayAbstractCtor, flags: [.constructor]), globalName: nil,
    statics: [.method(.atom(JA.of), len: 0, justTAOf),
              .method(.atom(JA.from), len: 1, justTAFrom)],
    protoMembers: [
        .method(.name("toString"), len: 0, justTAToString),          // BLT-11: Array.prototype.toString is this function
        .getter(.atom(JA.buffer), justTAGetter, magic: 0),
        .getter(.atom(JA.byteLength), justTAGetter, magic: 1),
        .getter(.atom(JA.byteOffset), justTAGetter, magic: 2),
        .method(.atom(JA.copyWithin), len: 2, justTACopyWithin),
        .method(.atom(JA.sort), len: 1, justTASort, magic: 0),
        .method(.atom(JA.every), len: 1, justTAIterate, magic: JustTAIter.every),
        .method(.atom(JA.filter), len: 1, justTAFilter),
        .method(.atom(JA.entries), len: 0, justTAIteratorMethod, magic: 2),
        .method(.atom(JA.includes), len: 1, justTASearch, magic: 0),
        .method(.atom(JA.fill), len: 1, justTAFill),
        .method(.atom(JA.find), len: 1, justTAIterate, magic: JustTAIter.find),
        .method(.atom(JA.findLast), len: 1, justTAIterate, magic: JustTAIter.findLast),
        .method(.atom(JA.findIndex), len: 1, justTAIterate, magic: JustTAIter.findIndex),
        .method(.atom(JA.findLastIndex), len: 1, justTAIterate, magic: JustTAIter.findLastIndex),
        .method(.atom(JA.forEach), len: 1, justTAIterate, magic: JustTAIter.forEach),
        .method(.atom(JA.indexOf), len: 1, justTASearch, magic: 1),
        .method(.atom(JA.join), len: 1, justTAJoin),
        .method(.atom(JA.keys), len: 0, justTAIteratorMethod, magic: 0),
        .method(.atom(JA.lastIndexOf), len: 1, justTASearch, magic: 2),
        .getter(.atom(JA.length), justTAGetter, magic: 3),
        .method(.atom(JA.map), len: 1, justTAMap),
        .method(.atom(JA.reduce), len: 1, justTAReduce, magic: 0),
        .method(.atom(JA.reduceRight), len: 1, justTAReduce, magic: 1),
        .method(.atom(JA.reverse), len: 0, justTAReverse, magic: 0),
        .method(.atom(JA.set), len: 1, justTASetMethod),
        .method(.atom(JA.slice), len: 2, justTASlice),
        .method(.atom(JA.some), len: 1, justTAIterate, magic: JustTAIter.some),
        .method(.atom(JA.subarray), len: 2, justTASubarray),
        .method(.atom(JA.toLocaleString), len: 0, justTAToLocaleString),
        .method(.atom(JA.toReversed), len: 0, justTAReverse, magic: 1),
        .method(.atom(JA.toSorted), len: 1, justTASort, magic: 1),
        .method(.atom(JA.with), len: 2, justTAWith),
        .method(.atom(JA.at), len: 1, justTAAt),
        .method(.atom(JA.values), len: 0, justTAIteratorMethod, magic: 1),
        .link(.atom(JA.constructor), .typedArrayCtor, attrs: [.w, .c]),
        .getter(.atom(JA.symToStringTag), justTAToStringTag),
        .alias(.atom(JA.symIterator), of: .atom(JA.values)),
    ], species: true)

nonisolated private func justTAConcreteFamily(_ k: Int, _ fn: JustNativeFn) -> JustFamily {
    let size = JustConst.int(Int32(1 << JustTAKind.shift(k)))
    return JustFamily(
        protoSlot: JustTAKind.protos[k], ctorSlot: JustTAKind.ctors[k], protoProto: .typedArrayProto, ctorProto: .typedArrayCtor,
        instanceClass: JustClass(rawValue: JustTAKind.classID(k)),
        ctor: (name: JustTAKind.names[k], len: 3, fn: fn, flags: [.constructor]), globalName: .name(JustTAKind.names[k]),
        statics: [.constant(.atom(JA.BYTES_PER_ELEMENT), size, attrs: [])] + (k == JustTAKind.uint8 ? [
            .method(.name("fromBase64"), len: 1, justU8FromBase64),      // MISC-02 (TypedBase64.swift)
            .method(.name("fromHex"), len: 1, justU8FromHex),
        ] : []),
        protoMembers: [.constant(.atom(JA.BYTES_PER_ELEMENT), size, attrs: [])] + (k == JustTAKind.uint8 ? [
            .method(.name("setFromBase64"), len: 1, justU8SetFromBase64),
            .method(.name("setFromHex"), len: 1, justU8SetFromHex),
            .method(.name("toBase64"), len: 0, justU8ToBase64),
            .method(.name("toHex"), len: 0, justU8ToHex),
        ] : []) + [.link(.atom(JA.constructor), JustTAKind.ctors[k], attrs: [.w, .c])],
        species: false)
}

/// %TypedArray% first, then the constructors (dependency order; global key order comes from justGlobalOrderNames).
nonisolated let justTypedArrayFamilies: [JustFamily] = [
    justTypedArrayFamily,
    justTAConcreteFamily(JustTAKind.int8, justInt8ArrayCtor),
    justTAConcreteFamily(JustTAKind.uint8, justUint8ArrayCtor),
    justTAConcreteFamily(JustTAKind.uint8C, justUint8ClampedArrayCtor),
    justTAConcreteFamily(JustTAKind.int16, justInt16ArrayCtor),
    justTAConcreteFamily(JustTAKind.uint16, justUint16ArrayCtor),
    justTAConcreteFamily(JustTAKind.int32, justInt32ArrayCtor),
    justTAConcreteFamily(JustTAKind.uint32, justUint32ArrayCtor),
    justTAConcreteFamily(JustTAKind.float16, justFloat16ArrayCtor),
    justTAConcreteFamily(JustTAKind.float32, justFloat32ArrayCtor),
    justTAConcreteFamily(JustTAKind.float64, justFloat64ArrayCtor),
    justTAConcreteFamily(JustTAKind.bigInt64, justBigInt64ArrayCtor),
    justTAConcreteFamily(JustTAKind.bigUint64, justBigUint64ArrayCtor),
    justArrayIteratorFamily,
]
