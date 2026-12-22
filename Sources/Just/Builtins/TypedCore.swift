// TypedCore.swift — BLT-13: the integer-indexed element layer under %TypedArray% (a spec rewrite of ES 10.4.5 /
// 23.2, logic informed by JeffJSBuiltinTypedArray.swift 15–320, 635–1100). Element kinds, the raw element codec
// (Float16 by hand: Swift's Float16 is unavailable on x86_64 macOS), the view queries (IsTypedArrayOutOfBounds +
// TypedArrayLength in one read), ValidateTypedArray with JSC's texts, TypedArrayGetElement / TypedArraySetElement,
// and AllocateTypedArray. Builds on CORE-05's `JustViewRecord` (buffer, byteOffset, length, flags bit 0 =
// length-tracking) and BLT-12's Runtime/Buffer.swift.
//
// Rule: never hold a data pointer across anything that can run JS (a resizable buffer reallocs on resize, a detach
// frees): every access re-reads `justTALen` / `justTAData`.
// NaN: stores write the canonical NaN of the element type (jsc: Float16 0x7E00, Float32 0x7FC00000, Float64
// 0x7FF8...); loads turn any NaN payload into the engine's canonical NaN (`JustValue.double`), so payload bits never
// reach a value.

import Foundation

// MARK: - Texts (JSC; every one captured by a `rt.ta.*` probe in Scripts/just_jsc_probes.js, TypedArrayTests checks)

nonisolated enum JustTAText {
    static let abstractCtor: StaticString = "%TypedArray% should not be called directly"                       // rt.ta.abstract
    static let lengthNegative: StaticString = "length cannot be negative"                                       // rt.ta.lengthNeg
    static let lengthTooLarge: StaticString = "length larger than (2 ** 53) - 1"                                // rt.ta.lengthLarge
    static let offsetNegative: StaticString = "byteOffset cannot be negative"                                   // rt.ta.offsetNeg
    static let offsetTooLarge: StaticString = "byteOffset larger than (2 ** 53) - 1"                            // rt.ta.offsetLarge
    static let notAligned: StaticString = "Byte offset is not aligned"                                          // rt.ta.notAligned
    /// iOS 27 JSC (spec order; macOS 26 jsc says notAligned / notMultiple). Captured in the iOS 27.1 simulator.
    static let offsetModulo: StaticString = "byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0"
    static let notMultiple: StaticString = "ArrayBuffer length minus the byteOffset is not a multiple of the element size" // rt.ta.notMultiple
    static let lengthOutOfRange: StaticString = "Length out of range of buffer"                                 // rt.ta.lengthRange
    static let offsetExceeds: StaticString = "byteOffset exceeds source ArrayBuffer byteLength"                 // rt.ta.offsetExceeds
    static let bufferDetached: StaticString = "Buffer is already detached"                                      // rt.ta.bufferDetached
    static let contentNew: StaticString = "Content types of source and new typed array are different"          // rt.ta.contentNew
    static let receiver: StaticString = "Receiver should be a typed array view"                                 // rt.ta.receiver
    static let receiverNotObject: StaticString = "Receiver should be a typed array view but was not an object"  // rt.ta.receiverPrim
    static let detached: StaticString = "Underlying ArrayBuffer has been detached from the view or out-of-bounds" // rt.ta.detached
    static let indexRange: StaticString = "index is out of range"                                               // rt.ta.withRange
    static let setOffsetNegative: StaticString = "Offset should not be negative"                                // rt.ta.setOffsetNeg
    static let setRange: StaticString = "Range consisting of offset and length are out of bounds"              // rt.ta.setRange
    static let setContent: StaticString = "Content types of source and destination typed arrays are different" // rt.ta.setContent
    static let setNoArgument: StaticString = "Expected at least one argument"                                   // rt.ta.setNoArg
    static let fromThis: StaticString = "TypedArray.from requires |this| to be a constructor"                  // rt.ta.fromThis
    static let fromMap: StaticString = "TypedArray.from requires that the second argument, when provided, be a function" // rt.ta.fromMap
    static let fromIterator: StaticString = "TypedArray.from requires that the property of the first argument, items[Symbol.iterator], when exists, be a function" // rt.ta.fromIter
    static let fromShort: StaticString = "TypedArray.from constructed typed array of insufficient length"      // rt.ta.fromShort
    static let ofThis: StaticString = "TypedArray.of requires |this| to be a constructor"                      // rt.ta.ofThis
    static let ofShort: StaticString = "TypedArray.of constructed typed array of insufficient length"          // rt.ta.ofShort
    static let speciesNotTA: StaticString = "species constructor did not return a TypedArray View"             // rt.ta.speciesNotTA
    static let speciesShort: StaticString = "TypedArray.prototype.slice constructed typed array of insufficient length" // rt.ta.speciesShort (jsc: also map/filter)
    static let speciesContent: StaticString = "Content types of source and created typed arrays are different" // rt.ta.speciesContent
    static let speciesNotCtor: StaticString = "species is not a constructor"                                   // rt.ta.speciesNotCtor
    static let ctorNotObject: StaticString = "constructor Property should not be null"                         // rt.ta.ctorNotObject
    static let iteratorNotObject: StaticString = "Type error"                                                   // rt.ta.iterNotObject
    static let arrayIteratorThis: StaticString = "%ArrayIteratorPrototype%.next requires that |this| be an Array Iterator instance" // rt.ta.iterNextThis
    static let storeCanonical: StaticString = "Attempting to store canonical numeric string property on a typed array" // rt.ta.defCanonical
    // Templates (tmpl.ta.*): "TypedArray.prototype.<m> callback must be a function", "... of empty array with no initial
    // value", "... requires the comparator argument to be a function or undefined",
    // "Attempting to store <what> property on a typed array at index: <i>".
    static let methodPrefix: StaticString = "TypedArray.prototype."
    static let callbackSuffix: StaticString = " callback must be a function"                                   // rt.ta.callback
    static let reduceEmptySuffix: StaticString = " of empty array with no initial value"                       // rt.ta.reduceEmpty
    static let comparatorSuffix: StaticString = " requires the comparator argument to be a function or undefined" // rt.ta.sortComparator
    static let storePrefix: StaticString = "Attempting to store "                                               // rt.ta.defNonConfig ...
    static let storeSuffix: StaticString = " property on a typed array at index: "
}

@inline(never) nonisolated func justTAThrow(_ h: JustHeapPtr, _ t: JustErrorType, _ s: StaticString) -> UInt64 {
    justThrow(h, t, s.description).bits
}
/// "TypedArray.prototype.<name><suffix>" (TypeError).
@inline(never) nonisolated func justTAThrowMethod(_ h: JustHeapPtr, _ name: StaticString, _ suffix: StaticString) -> UInt64 {
    justThrow(h, .typeError, JustTAText.methodPrefix.description + name.description + suffix.description).bits
}

// MARK: - Element kinds (JustClass order: uint8Clamped, int8, uint8, int16, uint16, int32, uint32, float16, float32,
// float64, bigInt64, bigUint64)

nonisolated enum JustTAKind {
    static let uint8C = 0, int8 = 1, uint8 = 2, int16 = 3, uint16 = 4, int32 = 5, uint32 = 6,
               float16 = 7, float32 = 8, float64 = 9, bigInt64 = 10, bigUint64 = 11
    static let count = 12
    /// log2 of the element size.
    @inline(__always) static func shift(_ k: Int) -> Int {
        // 0,0,0,1,1,2,2,1,2,3,3,3 packed two bits each
        (0b11_11_11_10_01_10_10_01_01_00_00_00 >> (k &* 2)) & 3
    }
    @inline(__always) static func isBigInt(_ k: Int) -> Bool { k >= bigInt64 }
    static let names: [StaticString] = ["Uint8ClampedArray", "Int8Array", "Uint8Array", "Int16Array", "Uint16Array",
                                        "Int32Array", "Uint32Array", "Float16Array", "Float32Array", "Float64Array",
                                        "BigInt64Array", "BigUint64Array"]
    static let protos: [JustIntrinsic] = [.uint8ClampedArrayProto, .int8ArrayProto, .uint8ArrayProto, .int16ArrayProto,
                                          .uint16ArrayProto, .int32ArrayProto, .uint32ArrayProto, .float16ArrayProto,
                                          .float32ArrayProto, .float64ArrayProto, .bigInt64ArrayProto, .bigUint64ArrayProto]
    static let ctors: [JustIntrinsic] = [.uint8ClampedArrayCtor, .int8ArrayCtor, .uint8ArrayCtor, .int16ArrayCtor,
                                         .uint16ArrayCtor, .int32ArrayCtor, .uint32ArrayCtor, .float16ArrayCtor,
                                         .float32ArrayCtor, .float64ArrayCtor, .bigInt64ArrayCtor, .bigUint64ArrayCtor]
    @inline(__always) static func classID(_ k: Int) -> UInt16 { JustClass.uint8ClampedArray.rawValue &+ UInt16(k) }
}

/// `cid` is one of the 12 typed-array classes.
@inline(__always) nonisolated func justIsTypedArrayClass(_ cid: UInt16) -> Bool {
    cid &- JustClass.uint8ClampedArray.rawValue < 12
}
@inline(__always) nonisolated func justIsTypedArray(_ v: JustValue) -> Bool {
    v.isObj && justIsTypedArrayClass(v.objPtr.pointee.classID)
}
@inline(__always) nonisolated func justTAKind(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    Int(o.pointee.classID &- JustClass.uint8ClampedArray.rawValue)
}

// MARK: - View queries

/// TypedArrayLength of a typed array, or -1 when IsTypedArrayOutOfBounds (detached included). One read of the
/// record and its buffer; never cache across JS.
@inline(__always) nonisolated func justTALen(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    let r = justViewRecord(o)
    let b = justBufferRecord(r.pointee.buffer)
    if b.pointee.flags & JustBufferFlag.detached != 0 { return -1 }
    let bl = b.pointee.byteLength, off = r.pointee.byteOffset
    let sh = JustTAKind.shift(justTAKind(o))
    if r.pointee.flags & 1 != 0 { return off > bl ? -1 : (bl &- off) >> sh }
    let n = r.pointee.length
    return off &+ (n << sh) > bl ? -1 : n
}
/// The first element's address (valid only while `justTALen(o) > 0`, until anything can run JS).
@inline(__always) nonisolated func justTAData(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutableRawPointer {
    let r = justViewRecord(o)
    return justBufferRecord(r.pointee.buffer).pointee.data.unsafelyUnwrapped + r.pointee.byteOffset
}
@inline(__always) nonisolated func justTAIsLengthTracking(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justViewRecord(o).pointee.flags & 1 != 0
}
@inline(__always) nonisolated func justTABuffer(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustObject> {
    justViewRecord(o).pointee.buffer
}

/// ValidateTypedArray(O, seq-cst): the typed array and its length, nil with JSC's TypeError set.
@inline(__always) nonisolated func justTAValidate(_ h: JustHeapPtr, _ this: UInt64) -> (UnsafeMutablePointer<JustObject>, Int)? {
    let v = JustValue(bits: this)
    if v.isObj && justIsTypedArrayClass(v.objPtr.pointee.classID) {
        let n = justTALen(v.objPtr)
        if n >= 0 { return (v.objPtr, n) }
        _ = justTAThrow(h, .typeError, JustTAText.detached)
        return nil
    }
    _ = justTAThrow(h, .typeError, v.isObj ? JustTAText.receiver : JustTAText.receiverNotObject)
    return nil
}
/// The receiver brand check alone (getters): nil with the receiver TypeError set.
@inline(__always) nonisolated func justTAThis(_ h: JustHeapPtr, _ this: UInt64) -> UnsafeMutablePointer<JustObject>? {
    let v = JustValue(bits: this)
    if v.isObj && justIsTypedArrayClass(v.objPtr.pointee.classID) { return v.objPtr }
    _ = justTAThrow(h, .typeError, v.isObj ? JustTAText.receiver : JustTAText.receiverNotObject)
    return nil
}

// MARK: - Element codec (raw = the element's bits, zero-extended to 64)

/// binary16 bits -> Double (exact).
@inline(__always) nonisolated func justHalfToDouble(_ x: UInt16) -> Double {
    let s: Double = x & 0x8000 != 0 ? -1 : 1
    let e = Int((x >> 10) & 0x1F), m = Double(x & 0x3FF)
    if e == 0 { return s * m * 0x1p-24 }
    if e == 31 { return m == 0 ? s * .infinity : .nan }
    return s * (1 + m / 1024) * Double(sign: .plus, exponent: e - 15, significand: 1)
}
/// Double -> binary16 bits, roundTiesToEven in one step (no double rounding through Float), NaN = 0x7E00.
@inline(__always) nonisolated func justDoubleToHalf(_ d: Double) -> UInt16 {
    if d.isNaN { return 0x7E00 }
    let sign: UInt16 = d.sign == .minus ? 0x8000 : 0
    let a = d.magnitude
    if a.isInfinite { return sign | 0x7C00 }
    if a < 0x1p-14 {                                   // subnormal (and the carry into the smallest normal)
        return sign | UInt16((a * 0x1p24).rounded(.toNearestOrEven))
    }
    var e = Int(a.exponent)
    var q = (a * Double(sign: .plus, exponent: 10 - e, significand: 1)).rounded(.toNearestOrEven)   // in [1024, 2048]
    if q == 2048 { e += 1; q = 1024 }
    if e > 15 { return sign | 0x7C00 }
    return sign | UInt16(e + 15) << 10 | (UInt16(q) - 1024)
}

/// Number -> raw element bits (the spec's NumericToRawBytes for every non-BigInt kind).
@inline(__always) nonisolated func justTAEncodeNumber(_ k: Int, _ d: Double) -> UInt64 {
    switch k {
    case JustTAKind.float64: return d.isNaN ? 0x7FF8_0000_0000_0000 : d.bitPattern
    case JustTAKind.float32: return d.isNaN ? 0x7FC0_0000 : UInt64(Float(d).bitPattern)
    case JustTAKind.float16: return UInt64(justDoubleToHalf(d))
    case JustTAKind.uint8C:
        if !(d > 0) { return 0 }                       // NaN, -0, negatives
        if d >= 255 { return 255 }
        return UInt64(d.rounded(.toNearestOrEven))
    default:
        let i = d.isFinite && d.magnitude < 2147483648 ? Int32(d) : justDoubleToInt32(d)
        return UInt64(UInt32(bitPattern: i))         // the store truncates to the element width
    }
}
/// Raw bits -> value (owned: BigInt kinds allocate).
@inline(__always) nonisolated func justTADecode(_ h: JustHeapPtr, _ k: Int, _ raw: UInt64) -> JustValue {
    switch k {
    case JustTAKind.uint8C, JustTAKind.uint8, JustTAKind.uint16: return .int(Int32(truncatingIfNeeded: raw))
    case JustTAKind.int8: return .int(Int32(Int8(truncatingIfNeeded: raw)))
    case JustTAKind.int16: return .int(Int32(Int16(truncatingIfNeeded: raw)))
    case JustTAKind.int32: return .int(Int32(truncatingIfNeeded: raw))
    case JustTAKind.uint32: return justNumberFromUInt32(UInt32(truncatingIfNeeded: raw))
    case JustTAKind.float16: return justNumber(justHalfToDouble(UInt16(truncatingIfNeeded: raw)))
    case JustTAKind.float32: return justNumber(Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw))))
    case JustTAKind.float64: return justNumber(Double(bitPattern: raw))
    case JustTAKind.bigInt64: return justNewBigInt(h, Int64(bitPattern: raw))
    default: return justNewBigIntU64(h, raw)
    }
}
/// The element at `p` as a Double (non-BigInt kinds; sort / search without boxing).
@inline(__always) nonisolated func justTALoadDouble(_ k: Int, _ p: UnsafeRawPointer) -> Double {
    switch k {
    case JustTAKind.uint8C, JustTAKind.uint8: return Double(p.load(as: UInt8.self))
    case JustTAKind.int8: return Double(p.load(as: Int8.self))
    case JustTAKind.int16: return Double(p.loadUnaligned(as: Int16.self))
    case JustTAKind.uint16: return Double(p.loadUnaligned(as: UInt16.self))
    case JustTAKind.int32: return Double(p.loadUnaligned(as: Int32.self))
    case JustTAKind.uint32: return Double(p.loadUnaligned(as: UInt32.self))
    case JustTAKind.float16: return justHalfToDouble(p.loadUnaligned(as: UInt16.self))
    case JustTAKind.float32: return Double(p.loadUnaligned(as: Float.self))
    default: return p.loadUnaligned(as: Double.self)
    }
}
@inline(__always) nonisolated func justTALoadRaw(_ k: Int, _ p: UnsafeRawPointer) -> UInt64 {
    switch JustTAKind.shift(k) {
    case 0: return UInt64(p.load(as: UInt8.self))
    case 1: return UInt64(p.loadUnaligned(as: UInt16.self))
    case 2: return UInt64(p.loadUnaligned(as: UInt32.self))
    default: return p.loadUnaligned(as: UInt64.self)
    }
}
@inline(__always) nonisolated func justTAStoreRaw(_ k: Int, _ p: UnsafeMutableRawPointer, _ raw: UInt64) {
    switch JustTAKind.shift(k) {
    case 0: p.storeBytes(of: UInt8(truncatingIfNeeded: raw), as: UInt8.self)
    case 1: p.storeBytes(of: UInt16(truncatingIfNeeded: raw), as: UInt16.self)
    case 2: p.storeBytes(of: UInt32(truncatingIfNeeded: raw), as: UInt32.self)
    default: p.storeBytes(of: raw, as: UInt64.self)
    }
}

/// ToNumber / ToBigInt of `v` (by the kind's content type) to raw bits. nil = exception (may run JS).
@inline(__always) nonisolated func justTAToRaw(_ h: JustHeapPtr, _ k: Int, _ v: JustValue) -> UInt64? {
    if JustTAKind.isBigInt(k) {
        let b = justToBigInt(h, v)
        if b.isException { return nil }
        let u = justBigIntToUInt64(b)
        justFree(h, b)
        return u
    }
    if v.isInt { return justTAEncodeNumber(k, Double(v.int32)) }
    guard let d = justToNumber(h, v) else { return nil }
    return justTAEncodeNumber(k, d)
}

// MARK: - Element access (TypedArrayGetElement / TypedArraySetElement)

/// Element `i` (owned), undefined when `i` is not a valid integer index now.
@inline(__always) nonisolated func justTAGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int) -> JustValue {
    guard i >= 0 && i < justTALen(o) else { return .undefined }
    let k = justTAKind(o)
    if k <= JustTAKind.uint8 {
        let raw = justTAData(o).load(fromByteOffset: i, as: UInt8.self)
        return .int(k == JustTAKind.int8 ? Int32(Int8(bitPattern: raw)) : Int32(raw))
    }
    return justTADecode(h, k, justTALoadRaw(k, justTAData(o) + (i << JustTAKind.shift(k))))
}
/// Stores raw bits at `i` when it is still a valid integer index (no-op otherwise).
@inline(__always) nonisolated func justTAPutRaw(_ o: UnsafeMutablePointer<JustObject>, _ i: Int, _ raw: UInt64) {
    guard i >= 0 && i < justTALen(o) else { return }
    let k = justTAKind(o)
    justTAStoreRaw(k, justTAData(o) + (i << JustTAKind.shift(k)), raw)
}
/// TypedArraySetElement(O, i, v): convert (may run JS), then store if `i` is (still) valid. false = exception.
@inline(__always) nonisolated func justTASet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int, _ v: JustValue) -> Bool {
    guard let raw = justTAToRaw(h, justTAKind(o), v) else { return false }
    justTAPutRaw(o, i, raw)
    return true
}

// MARK: - The VM's quick element store (PERF-TYPED-LOOP; the element ops on locals have their own copy in justEvalOp)

/// `ta[key] = v` for the stack `putByVal` (justOp16's leaf entry): true = stored. Only a valid integer index now, with an int32 `v` into an
/// integer kind (Uint8Clamped clamps, the others keep the low bits) or any Number into Float32 / Float64 (canonical
/// NaN, as justTAEncodeNumber). Nothing here runs JS. false = nothing done: the caller takes the generic path.
@inline(__always) nonisolated func justTAQuickPut(_ o: UnsafeMutablePointer<JustObject>, _ key: Int32, _ v: JustValue) -> Bool {
    let i = Int(key)
    guard i >= 0 && i < justTALen(o) else { return false }
    let p = justTAData(o)
    let k = justTAKind(o)
    if v.isInt {
        let x = v.int32
        switch k {
        case JustTAKind.uint8C: p.storeBytes(of: UInt8(clamping: x), toByteOffset: i, as: UInt8.self)
        case JustTAKind.int8, JustTAKind.uint8: p.storeBytes(of: UInt8(truncatingIfNeeded: x), toByteOffset: i, as: UInt8.self)
        case JustTAKind.int16, JustTAKind.uint16: p.storeBytes(of: UInt16(truncatingIfNeeded: x), toByteOffset: i << 1, as: UInt16.self)
        case JustTAKind.int32, JustTAKind.uint32: p.storeBytes(of: x, toByteOffset: i << 2, as: Int32.self)
        case JustTAKind.float32: p.storeBytes(of: Float(x), toByteOffset: i << 2, as: Float.self)
        case JustTAKind.float64: p.storeBytes(of: Double(x), toByteOffset: i << 3, as: Double.self)
        default: return false
        }
        return true
    }
    guard v.isNumber else { return false }
    let d = v.number
    switch k {
    case JustTAKind.float32: p.storeBytes(of: d.isNaN ? 0x7FC0_0000 : Float(d).bitPattern, toByteOffset: i << 2, as: UInt32.self)
    case JustTAKind.float64: p.storeBytes(of: d.isNaN ? 0x7FF8_0000_0000_0000 : d.bitPattern, toByteOffset: i << 3, as: UInt64.self)
    default: return false
    }
    return true
}

// MARK: - Allocation

/// AllocateTypedArray with a fresh zeroed buffer of `length` elements. `proto` nil = the realm's %<Kind>.prototype%.
/// Owned typed array, or `.exception` (RangeError "Out of memory" above 2^32 bytes, uncatchable OOM past memoryLimit).
nonisolated func justNewTypedArray(_ h: JustHeapPtr, kind k: Int, length: Int,
                                   proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
    // Int64: on arm64_32 `1 << 40` and the byte count overflow a 32-bit Int (same code as Int on 64-bit).
    let bytes = Int64(length) > (1 << 40) ? Int64.max : Int64(length) << JustTAKind.shift(k)
    let buf = justNewArrayBuffer(h, byteLength: bytes > Int64(justBufferMaxBytes) ? justBufferMaxBytes + 1 : Int(bytes))
    if buf.isException { return buf }
    let p = proto ?? justIntrinsicObject(h, JustTAKind.protos[k])
    let v = justNewViewObject(h, proto: p, class: JustTAKind.classID(k), buffer: buf.objPtr, byteOffset: 0,
                              length: length, lengthTracking: false)
    justFree(h, buf)
    return v
}

/// A typed array view over `buffer` (borrowed). The caller validated offset/length against the buffer.
nonisolated func justNewTypedArrayView(_ h: JustHeapPtr, kind k: Int, buffer: UnsafeMutablePointer<JustObject>,
                                       byteOffset: Int, length: Int, lengthTracking: Bool,
                                       proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
    let p = proto ?? justIntrinsicObject(h, JustTAKind.protos[k])
    return justNewViewObject(h, proto: p, class: JustTAKind.classID(k), buffer: buffer, byteOffset: byteOffset,
                             length: lengthTracking ? 0 : length, lengthTracking: lengthTracking)
}

// MARK: - Small helpers shared by the method files

/// Index value (int when it fits).
@inline(__always) nonisolated func justTAIndexValue(_ i: Int) -> JustValue { justNumberFromInt64(Int64(i)) }

/// Call `f` with three arguments (borrowed).
@inline(__always) nonisolated func justTACall3(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue,
                                               _ a: JustValue, _ b: JustValue, _ c: JustValue) -> JustValue {
    var args = (a, b, c)
    return withUnsafePointer(to: &args) { $0.withMemoryRebound(to: JustValue.self, capacity: 3) { justCall(h, f, this, $0, 3) } }
}
/// Call `f` with four arguments (borrowed).
@inline(__always) nonisolated func justTACall4(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue,
                                               _ a: JustValue, _ b: JustValue, _ c: JustValue, _ d: JustValue) -> JustValue {
    var args = (a, b, c, d)
    return withUnsafePointer(to: &args) { $0.withMemoryRebound(to: JustValue.self, capacity: 4) { justCall(h, f, this, $0, 4) } }
}
