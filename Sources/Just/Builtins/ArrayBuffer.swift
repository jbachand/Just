// ArrayBuffer.swift — BLT-12: ArrayBuffer / SharedArrayBuffer families (D50 table rows), constructors, getters,
// ArrayBuffer.isView. Methods (slice/resize/grow/transfer) are in ArrayBufferOps.swift; the byte store is
// Runtime/Buffer.swift. Behaviour and texts follow JSC (Scripts/just_jsc_probes.js `rt.ab.*`), including its
// constructor order: ToIntegerOrInfinity(length) -> options.maxByteLength (ToIndex, its own texts) ->
// length > maxByteLength -> new.target.prototype -> length range checks -> allocate (> 2^32 = "Out of memory").

import Foundation

/// JSC's texts (each captured by a `rt.ab.*` probe; `ArrayBufferTests.testTextsMatchJsc` diffs them).
nonisolated enum JustABText {
    static let receiverAB: StaticString = "Receiver must be ArrayBuffer"                        // rt.ab.receiver
    static let receiverSAB: StaticString = "Receiver must be SharedArrayBuffer"                 // rt.ab.receiverShared
    static let detached: StaticString = "Receiver is detached"                                  // rt.ab.detached
    static let lengthNegative: StaticString = "length cannot be negative"                       // rt.arrayBufferNeg
    static let lengthTooLarge: StaticString = "length larger than (2 ** 53) - 1"                // rt.ab.lengthLarge
    static let maxNegative: StaticString = "maxByteLength cannot be negative"                   // rt.ab.maxNeg
    static let maxTooLarge: StaticString = "maxByteLength larger than (2 ** 53) - 1"            // rt.ab.maxLarge
    static let exceedsMax: StaticString = "ArrayBuffer length exceeds maxByteLength option"     // rt.ab.exceedsMax
    static let notResizable: StaticString = "ArrayBuffer is not resizable"                      // rt.ab.notResizable
    static let notGrowable: StaticString = "SharedArrayBuffer is not growable"                  // rt.ab.notGrowable
    static let newLengthRange: StaticString = "new length is out of range"                      // rt.ab.resizeNeg
    static let resizeFailed: StaticString = "ArrayBuffer resize failed with new byte length "   // rt.ab.resizeOver (+ N)
    static let growFailed: StaticString = "grow failed with new byte length "                   // rt.ab.growOver (+ N)
    static let transferFailed: StaticString = "ArrayBuffer transfer failed with new byte length " // rt.ab.transferOver (+ N)
    static let newLengthNegative: StaticString = "newLength cannot be negative"                 // rt.ab.transferNeg
    static let newLengthTooLarge: StaticString = "newLength larger than (2 ** 53) - 1"          // rt.ab.transferLarge
    static let notDetachable: StaticString = "Receiver cannot be detached because it is WebAssembly.Memory" // rt.ab.wasmTransfer
    static let ctorNotObject: StaticString = "constructor property should not be null"          // rt.ab.ctorNotObject
    static let speciesNotCtor: StaticString = "Species construction did not get a valid constructor" // rt.ab.speciesNotCtor
    static let speciesNotAB: StaticString = "Species construction does not create ArrayBuffer"  // rt.ab.speciesNotAB
    static let speciesShared: StaticString = "ArrayBuffer.prototype.slice creates SharedArrayBuffer" // rt.ab.speciesShared
    static let speciesNotShared: StaticString = "SharedArrayBuffer.prototype.slice creates non-shared ArrayBuffer" // rt.ab.speciesNotShared
    static let speciesDetached: StaticString = "Created ArrayBuffer is detached"                // rt.ab.speciesDetached
    static let speciesSame: StaticString = "Species construction returns same ArrayBuffer to a receiver" // rt.ab.speciesSame
    static let speciesShort: StaticString = "Species construction returns ArrayBuffer which byteLength is less than requested" // rt.ab.speciesShort
}

/// 2^53 - 1 (ToIndex's bound). arm64_32 (32-bit Int): Int.max, so every value under it converts with Int(_:);
/// a larger byte count could not be allocated there anyway (same RangeError).
#if _pointerBitWidth(_64)
nonisolated let justABMaxIndex: Double = 9007199254740991
#else
nonisolated let justABMaxIndex: Double = 2147483647
#endif

@inline(never) nonisolated func justABThrow(_ h: JustHeapPtr, _ t: JustErrorType, _ s: StaticString, _ n: UInt64? = nil) -> UInt64 {
    justThrow(h, t, n.map { s.description + String($0) } ?? s.description).bits
}

/// `this` as an ArrayBuffer (or SharedArrayBuffer when `shared`), borrowed; nil with JSC's TypeError set.
@inline(__always) nonisolated func justABThis(_ h: JustHeapPtr, _ this: UInt64, shared: Bool) -> UnsafeMutablePointer<JustObject>? {
    if let o = justThisOfClass(this, shared ? .sharedArrayBuffer : .arrayBuffer) { return o }
    _ = justABThrow(h, .typeError, shared ? JustABText.receiverSAB : JustABText.receiverAB)
    return nil
}

/// Number value of a byte count.
@inline(__always) nonisolated func justABNumber(_ n: Int) -> JustValue { n <= Int(Int32.max) ? .int(Int32(n)) : justNumber(Double(n)) }

// MARK: - Constructors (ES 25.1.4.1, 25.2.3.1)

nonisolated func justABConstruct(_ hp: UnsafeMutableRawPointer, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                 _ argc: Int32, _ callee: UnsafeMutableRawPointer, shared: Bool) -> UInt64 {
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "ArrayBuffer").bits }   // jsc: same text for SharedArrayBuffer
    guard let len = justToIntegerOrInfinity(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    var maxLen: Double? = nil
    let opts = justArg(argv, argc, 1)
    if opts.isObj {
        let m = justGet(h, opts.objPtr, JA.maxByteLength)
        if m.isException { return m.bits }
        if !m.isUndefined {
            let d = justToIntegerOrInfinity(h, m)
            justFree(h, m)
            guard let d = d else { return JustValue.exception.bits }
            if d < 0 { return justABThrow(h, .rangeError, JustABText.maxNegative) }
            if d > justABMaxIndex { return justABThrow(h, .rangeError, JustABText.maxTooLarge) }
            if len > d { return justABThrow(h, .rangeError, JustABText.exceedsMax) }
            maxLen = d
        }
    }
    // OrdinaryCreateFromConstructor: `prototype` of new.target (unobservable when new.target is the callee).
    let nt = JustValue(bits: this)
    var pv = JustValue.undefined
    if nt.isObj && nt.objPtr != justCallee(callee) {
        pv = justGet(h, nt.objPtr, JA.prototype)
        if pv.isException { return pv.bits }
    }
    defer { justFree(h, pv) }
    if len < 0 { return justABThrow(h, .rangeError, JustABText.lengthNegative) }
    if len > justABMaxIndex { return justABThrow(h, .rangeError, JustABText.lengthTooLarge) }
    return justNewArrayBuffer(h, byteLength: Int(len), maxByteLength: maxLen.map { Int($0) }, shared: shared,
                              proto: pv.isObj ? pv.objPtr : nil).bits
}
nonisolated let justArrayBufferConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    justABConstruct(hp, this, argv, argc, callee, shared: false)
}
nonisolated let justSharedArrayBufferConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    justABConstruct(hp, this, argv, argc, callee, shared: true)
}

/// ArrayBuffer.isView(arg): a typed array or DataView (by class: BLT-13/14 make those objects).
nonisolated let justArrayBufferIsView: JustNativeFn = { _, _, argv, argc, _ in
    JustValue.bool(justIsBufferView(justArg(argv, argc, 0))).bits
}

// MARK: - Getters

/// magic: low bits 0 byteLength, 1 maxByteLength, 2 resizable/growable, 3 detached; bit 4 = SharedArrayBuffer.
nonisolated let justABGetter: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    guard let o = justABThis(h, this, shared: m & 16 != 0) else { return JustValue.exception.bits }
    let r = justBufferRecord(o)
    let f = r.pointee.flags
    switch m & 15 {
    case 0: return justABNumber(r.pointee.byteLength).bits
    case 1:
        if f & JustBufferFlag.detached != 0 { return JustValue.int(0).bits }
        return justABNumber(f & JustBufferFlag.resizable != 0 ? r.pointee.maxByteLength : r.pointee.byteLength).bits
    case 2: return JustValue.bool(f & JustBufferFlag.resizable != 0).bits
    default: return JustValue.bool(f & JustBufferFlag.detached != 0).bits
    }
}

// MARK: - Families (JSC key order: Tests/JustTests/Golden/intrinsics.jsc.txt)

nonisolated let justArrayBufferFamily = JustFamily(
    protoSlot: .arrayBufferProto, ctorSlot: .arrayBufferCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .arrayBuffer,
    ctor: (name: "ArrayBuffer", len: 1, fn: justArrayBufferConstruct, flags: [.constructor]), globalName: .name("ArrayBuffer"),
    statics: [.method(.name("isView"), len: 1, justArrayBufferIsView),
              .getter(.atom(JA.symSpecies), justSpeciesGetter)],
    protoMembers: [
        .method(.name("slice"), len: 2, justABSlice, magic: 0),
        .getter(.name("byteLength"), justABGetter, magic: 0),
        .method(.name("resize"), len: 1, justABResize),
        .method(.name("transfer"), len: 0, justABTransfer, magic: 0),
        .method(.name("transferToFixedLength"), len: 0, justABTransfer, magic: 1),
        .getter(.name("resizable"), justABGetter, magic: 2),
        .getter(.name("maxByteLength"), justABGetter, magic: 1),
        .getter(.name("detached"), justABGetter, magic: 3),
        .link(.name("constructor"), .arrayBufferCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("ArrayBuffer"), attrs: [.c]),
    ], species: false)

nonisolated let justSharedArrayBufferFamily = JustFamily(
    protoSlot: .sharedArrayBufferProto, ctorSlot: .sharedArrayBufferCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .sharedArrayBuffer,
    ctor: (name: "SharedArrayBuffer", len: 1, fn: justSharedArrayBufferConstruct, flags: [.constructor]),
    globalName: .name("SharedArrayBuffer"),
    statics: [.getter(.atom(JA.symSpecies), justSpeciesGetter)],
    protoMembers: [
        .method(.name("slice"), len: 2, justABSlice, magic: 1),
        .getter(.name("byteLength"), justABGetter, magic: 16),
        .method(.name("grow"), len: 1, justSABGrow),
        .getter(.name("growable"), justABGetter, magic: 18),
        .getter(.name("maxByteLength"), justABGetter, magic: 17),
        .link(.name("constructor"), .sharedArrayBufferCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("SharedArrayBuffer"), attrs: [.c]),
    ], species: false)
