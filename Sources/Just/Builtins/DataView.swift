// DataView.swift — BLT-14: DataView (ES 25.3), written from the spec with JSC's texts and check order (captured in
// Golden/dataview.* by Tools/blt14/capture.sh; logic informed by JeffJSBuiltinTypedArray.swift 1100–1420).
// Builds on CORE-05's `JustViewRecord` (length = bytes; flags bit 0 = length-tracking), BLT-12's buffer API and
// BLT-13's element codec (`justTAToRaw` / `justTADecode`: Float16 by hand, canonical NaN on store).
//
// Constructor order (the spec's; iOS 27 JSC's — macOS 26 jsc read the prototype earlier, see DataViewTests.iosOverJsc):
//   new.target -> argc == 0 -> not an ArrayBuffer -> ToIndex(byteOffset) -> detached -> byteOffset > byteLength ->
//   [ToIndex(byteLength) -> byteOffset + byteLength > byteLength] -> GetPrototypeFromConstructor -> detached ->
//   byteOffset > current byteLength -> byteOffset + byteLength > current byteLength.
// get/set: brand -> ToIndex(index) -> [set: ToNumber/ToBigInt(value)] -> ToBoolean(littleEndian) -> IsViewOutOfBounds
// (TypeError) -> index + size > view byte length (RangeError) -> access. The data pointer is read only after the
// conversions (a resizable buffer reallocs, a detach frees).

import Foundation

/// JSC's texts (each a `rt.dv.*` probe in Scripts/just_jsc_probes.js; DataViewTests diffs them). The shared ones
/// are JustTAText's (offsetNegative, offsetTooLarge, offsetExceeds, lengthOutOfRange, bufferDetached, detached).
nonisolated enum JustDVText {
    static let noArguments: StaticString = "DataView constructor requires at least one argument."   // rt.dv.noArgs
    static let notBuffer: StaticString = "Expected ArrayBuffer for the first argument."            // rt.dv.notBuffer
    static let lengthNegative: StaticString = "byteLength cannot be negative"                       // rt.dv.lengthNeg
    static let lengthTooLarge: StaticString = "byteLength larger than (2 ** 53) - 1"                // rt.dv.lengthLarge
    static let receiver: StaticString = "Receiver of DataView method must be a DataView"           // rt.dv.receiver
    static let bounds: StaticString = "Out of bounds access"                                        // rt.dv.bounds
    // "DataView.prototype.<getter> expects |this| to be a DataView object" (rt.dv.getter*)
    static let getterPrefix: StaticString = "DataView.prototype."
    static let getterSuffix: StaticString = " expects |this| to be a DataView object"
    static let getterNames: [StaticString] = ["buffer", "byteLength", "byteOffset"]
}

/// The view's byte length now (GetViewByteLength), or -1 when IsViewOutOfBounds (detached included).
@inline(__always) nonisolated func justDVLen(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    let r = justViewRecord(o)
    let b = justBufferRecord(r.pointee.buffer)
    if b.pointee.flags & JustBufferFlag.detached != 0 { return -1 }
    let bl = b.pointee.byteLength, off = r.pointee.byteOffset
    if off > bl { return -1 }
    if r.pointee.flags & 1 != 0 { return bl &- off }
    let n = r.pointee.length
    return off &+ n > bl ? -1 : n
}

@inline(__always) nonisolated func justIsDataView(_ this: UInt64) -> UnsafeMutablePointer<JustObject>? {
    justThisOfClass(this, .dataView)
}

// MARK: - Constructor (ES 25.3.2.1, the spec's order = iOS 27 JSC's)

nonisolated let justDataViewConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "DataView").bits }
    if justArgc(argc) == 0 { return justTAThrow(h, .typeError, JustDVText.noArguments) }
    let bv = justArg(argv, argc, 0)
    guard bv.isObj && (bv.objPtr.pointee.classID == JustClass.arrayBuffer.rawValue
                       || bv.objPtr.pointee.classID == JustClass.sharedArrayBuffer.rawValue) else {
        return justTAThrow(h, .typeError, JustDVText.notBuffer)
    }
    let b = bv.objPtr
    guard let off = justTAToIndex(h, justArg(argv, argc, 1), negative: JustTAText.offsetNegative,
                                  tooLarge: JustTAText.offsetTooLarge) else { return JustValue.exception.bits }
    if justBufferIsDetached(b) { return justTAThrow(h, .typeError, JustTAText.bufferDetached) }
    let bl0 = justBufferByteLength(b)                   // step 5: ToIndex(byteLength) below may detach or resize
    if off > bl0 { return justTAThrow(h, .rangeError, JustTAText.offsetExceeds) }
    let lv = justArg(argv, argc, 2)
    var viewLen: Int? = nil
    if !lv.isUndefined {
        guard let n = justTAToIndex(h, lv, negative: JustDVText.lengthNegative, tooLarge: JustDVText.lengthTooLarge)
        else { return JustValue.exception.bits }
        if off + n > bl0 { return justTAThrow(h, .rangeError, JustTAText.lengthOutOfRange) }
        viewLen = n
    }
    let nt = JustValue(bits: this)
    let pv = nt.isObj && nt.objPtr == justCallee(callee) ? justDupped(justIntrinsic(h, .dataViewProto))
                                                         : justProtoFromConstructor(h, nt, .dataViewProto)
    if pv.isException { return pv.bits }
    defer { justFree(h, pv) }
    // GetPrototypeFromConstructor can run user code: check the buffer again.
    if justBufferIsDetached(b) { return justTAThrow(h, .typeError, JustTAText.bufferDetached) }
    let bl = justBufferByteLength(b)
    if off > bl { return justTAThrow(h, .rangeError, JustTAText.offsetExceeds) }
    var tracking = false
    if let n = viewLen {
        if off + n > bl { return justTAThrow(h, .rangeError, JustTAText.lengthOutOfRange) }
    } else {
        tracking = justBufferIsResizable(b)             // a growable SharedArrayBuffer tracks too
        viewLen = bl - off
    }
    return justNewViewObject(h, proto: pv.isObj ? pv.objPtr : nil, class: JustClass.dataView.rawValue, buffer: b,
                             byteOffset: off, length: tracking ? 0 : viewLen!, lengthTracking: tracking).bits
}

// MARK: - Getters (magic 0 buffer, 1 byteLength, 2 byteOffset)

nonisolated let justDVGetter: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let m = Int(justMagic(callee))
    guard let o = justIsDataView(this) else {
        return justThrow(h, .typeError, JustDVText.getterPrefix.description + JustDVText.getterNames[m].description
                         + JustDVText.getterSuffix.description).bits
    }
    let r = justViewRecord(o)
    if m == 0 { return justDupped(.obj(r.pointee.buffer)).bits }
    let n = justDVLen(o)
    if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    return justABNumber(m == 1 ? n : r.pointee.byteOffset).bits
}

// MARK: - get<Type> / set<Type> (GetViewValue / SetViewValue). magic = JustTAKind, + 16 for set.

@inline(__always) nonisolated func justDVSwap(_ raw: UInt64, _ shift: Int) -> UInt64 {
    switch shift {
    case 0: return raw
    case 1: return UInt64(UInt16(truncatingIfNeeded: raw).byteSwapped)
    case 2: return UInt64(UInt32(truncatingIfNeeded: raw).byteSwapped)
    default: return raw.byteSwapped
    }
}

nonisolated let justDVAccess: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let m = Int(justMagic(callee))
    let k = m & 15, isSet = m & 16 != 0
    guard let o = justIsDataView(this) else { return justTAThrow(h, .typeError, JustDVText.receiver) }
    guard let idx = justTAToIndex(h, justArg(argv, argc, 0), negative: JustTAText.offsetNegative,
                                  tooLarge: JustTAText.offsetTooLarge) else { return JustValue.exception.bits }
    var raw: UInt64 = 0
    if isSet {
        guard let r = justTAToRaw(h, k, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
        raw = r
    }
    let little = justToBoolean(justArg(argv, argc, isSet ? 2 : 1))
    let shift = JustTAKind.shift(k)
    let n = justDVLen(o)                                // re-read after every conversion above
    if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    if idx > n - (1 << shift) { return justTAThrow(h, .rangeError, JustDVText.bounds) }
    let r = justViewRecord(o)
    let p = justBufferRecord(r.pointee.buffer).pointee.data.unsafelyUnwrapped + r.pointee.byteOffset + idx
    let swap = little != (UInt16(1).littleEndian == 1)  // host order vs requested order
    if isSet {
        justTAStoreRaw(k, p, swap ? justDVSwap(raw, shift) : raw)
        return JustValue.undefined.bits
    }
    let v = justTALoadRaw(k, p)
    return justTADecode(h, k, swap ? justDVSwap(v, shift) : v).bits
}

// MARK: - Family (JSC key order: Tests/JustTests/Golden/intrinsics.jsc.txt)

nonisolated let justDataViewFamily = JustFamily(
    protoSlot: .dataViewProto, ctorSlot: .dataViewCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .dataView,
    ctor: (name: "DataView", len: 1, fn: justDataViewConstruct, flags: [.constructor]), globalName: .name("DataView"),
    statics: [.constant(.atom(JA.BYTES_PER_ELEMENT), .int(1), attrs: [])],
    protoMembers: [
        .method(.name("getInt8"), len: 1, justDVAccess, magic: Int16(JustTAKind.int8)),
        .method(.name("getUint8"), len: 1, justDVAccess, magic: Int16(JustTAKind.uint8)),
        .method(.name("getInt16"), len: 1, justDVAccess, magic: Int16(JustTAKind.int16)),
        .method(.name("getUint16"), len: 1, justDVAccess, magic: Int16(JustTAKind.uint16)),
        .method(.name("getInt32"), len: 1, justDVAccess, magic: Int16(JustTAKind.int32)),
        .method(.name("getUint32"), len: 1, justDVAccess, magic: Int16(JustTAKind.uint32)),
        .method(.name("getFloat16"), len: 1, justDVAccess, magic: Int16(JustTAKind.float16)),
        .method(.name("getFloat32"), len: 1, justDVAccess, magic: Int16(JustTAKind.float32)),
        .method(.name("getFloat64"), len: 1, justDVAccess, magic: Int16(JustTAKind.float64)),
        .method(.name("getBigInt64"), len: 1, justDVAccess, magic: Int16(JustTAKind.bigInt64)),
        .method(.name("getBigUint64"), len: 1, justDVAccess, magic: Int16(JustTAKind.bigUint64)),
        .method(.name("setInt8"), len: 2, justDVAccess, magic: Int16(JustTAKind.int8 | 16)),
        .method(.name("setUint8"), len: 2, justDVAccess, magic: Int16(JustTAKind.uint8 | 16)),
        .method(.name("setInt16"), len: 2, justDVAccess, magic: Int16(JustTAKind.int16 | 16)),
        .method(.name("setUint16"), len: 2, justDVAccess, magic: Int16(JustTAKind.uint16 | 16)),
        .method(.name("setInt32"), len: 2, justDVAccess, magic: Int16(JustTAKind.int32 | 16)),
        .method(.name("setUint32"), len: 2, justDVAccess, magic: Int16(JustTAKind.uint32 | 16)),
        .method(.name("setFloat16"), len: 2, justDVAccess, magic: Int16(JustTAKind.float16 | 16)),
        .method(.name("setFloat32"), len: 2, justDVAccess, magic: Int16(JustTAKind.float32 | 16)),
        .method(.name("setFloat64"), len: 2, justDVAccess, magic: Int16(JustTAKind.float64 | 16)),
        .method(.name("setBigInt64"), len: 2, justDVAccess, magic: Int16(JustTAKind.bigInt64 | 16)),
        .method(.name("setBigUint64"), len: 2, justDVAccess, magic: Int16(JustTAKind.bigUint64 | 16)),
        .getter(.atom(JA.buffer), justDVGetter, magic: 0),
        .getter(.atom(JA.byteOffset), justDVGetter, magic: 2),
        .getter(.atom(JA.byteLength), justDVGetter, magic: 1),
        .link(.atom(JA.constructor), .dataViewCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("DataView"), attrs: [.c]),
    ],
    species: false)
