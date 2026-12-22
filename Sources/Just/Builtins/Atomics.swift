// Atomics.swift — BLT-15: the Atomics namespace (ES 25.4), written from the spec with JSC's texts and check order
// (captured in Golden/atomics.* by Tools/blt15/capture.sh; JeffJSBuiltinAtomics.swift = reference for the op set).
// Memory operations are real atomics (Swift Synchronization's `Atomic<UIntN>` over the element's address,
// sequentially consistent), so two heaps on two threads viewing one SharedArrayBuffer block (external shared bytes)
// see each other's read-modify-writes. wait / waitAsync / notify: Builtins/AtomicsWait.swift.
//
// Order (jsc's, measured):
//   typed array ("Argument needs to be a typed array.") -> detached / out of bounds (TypeError) -> element kind
//   (integer kinds; wait / waitAsync / notify: Int32 / BigInt64) -> [wait, waitAsync: SharedArrayBuffer] ->
//   length read -> ToIndex(index) ("accessIndex ..." RangeErrors) -> index >= that length (RangeError "Access index
//   out of bounds for atomic access.") -> value conversions (ToIntegerOrInfinity / ToBigInt, left to right) ->
//   revalidate: detached, out of bounds, or the index past the CURRENT length = TypeError (jsc's; the spec's
//   RevalidateAtomicAccess says RangeError for the last) -> the operation. Extra arguments are never converted.

import Foundation
import Synchronization

/// JSC's texts (each a `rt.atomics.*` probe in Scripts/just_jsc_probes.js; AtomicsTests diffs them).
nonisolated enum JustAtomicsText {
    static let notTypedArray: StaticString = "Argument needs to be a typed array."                     // rt.atomics.notTA
    static let integerKind: StaticString = "Typed array argument must be an Int8Array, Int16Array, Int32Array, Uint8Array, Uint16Array, Uint32Array, BigInt64Array, or BigUint64Array."  // rt.atomics.kind
    static let waitableKind: StaticString = "Typed array argument must be an Int32Array or BigInt64Array."   // rt.atomics.waitKind
    static let notShared: StaticString = "Typed array for wait/waitAsync/notify must wrap a SharedArrayBuffer."  // rt.atomicsNotShared
    static let bounds: StaticString = "Access index out of bounds for atomic access."                  // rt.atomics.bounds
    static let indexNegative: StaticString = "accessIndex cannot be negative"                           // rt.atomics.indexNeg
    static let indexTooLarge: StaticString = "accessIndex larger than (2 ** 53) - 1"                    // rt.atomics.indexLarge
    static let pause: StaticString = "Atomics.pause argument needs to be either undefined or integer number"  // rt.atomics.pause
    /// [[CanBlock]] false (a window agent). Not a probe row: the probe script's jsc can block; captured by
    /// `jsc --can-block-is-false` in Golden/atomics.noblock.jsc.txt.
    static let cannotWait: StaticString = "Atomics.wait cannot be called from the current thread."
}

/// Read-modify-write selectors (the natives' magic).
nonisolated enum JustAtomicsOp {
    static let add = 0, and = 1, exchange = 2, or = 3, sub = 4, xor = 5, compareExchange = 6, load = 7, store = 8
}

// MARK: - Real atomic memory operations (sequentially consistent)

// One function per width: Synchronization's integer operations are concrete per type. `v` = the operand (expected
// value for compareExchange), `r` = the replacement. Returns the element's previous value (store: `v`).

@inline(__always) nonisolated func justAtomicRMW8(_ p: UnsafeMutableRawPointer, _ op: Int, _ v: UInt8, _ r: UInt8) -> UInt8 {
    let a = p.assumingMemoryBound(to: Atomic<UInt8>.self)
    switch op {
    case JustAtomicsOp.add: return a.pointee.wrappingAdd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.and: return a.pointee.bitwiseAnd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.exchange: return a.pointee.exchange(v, ordering: .sequentiallyConsistent)
    case JustAtomicsOp.or: return a.pointee.bitwiseOr(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.sub: return a.pointee.wrappingSubtract(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.xor: return a.pointee.bitwiseXor(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.compareExchange:
        return a.pointee.compareExchange(expected: v, desired: r, ordering: .sequentiallyConsistent).original
    case JustAtomicsOp.load: return a.pointee.load(ordering: .sequentiallyConsistent)
    default: a.pointee.store(v, ordering: .sequentiallyConsistent); return v
    }
}
@inline(__always) nonisolated func justAtomicRMW16(_ p: UnsafeMutableRawPointer, _ op: Int, _ v: UInt16, _ r: UInt16) -> UInt16 {
    let a = p.assumingMemoryBound(to: Atomic<UInt16>.self)
    switch op {
    case JustAtomicsOp.add: return a.pointee.wrappingAdd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.and: return a.pointee.bitwiseAnd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.exchange: return a.pointee.exchange(v, ordering: .sequentiallyConsistent)
    case JustAtomicsOp.or: return a.pointee.bitwiseOr(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.sub: return a.pointee.wrappingSubtract(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.xor: return a.pointee.bitwiseXor(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.compareExchange:
        return a.pointee.compareExchange(expected: v, desired: r, ordering: .sequentiallyConsistent).original
    case JustAtomicsOp.load: return a.pointee.load(ordering: .sequentiallyConsistent)
    default: a.pointee.store(v, ordering: .sequentiallyConsistent); return v
    }
}
@inline(__always) nonisolated func justAtomicRMW32(_ p: UnsafeMutableRawPointer, _ op: Int, _ v: UInt32, _ r: UInt32) -> UInt32 {
    let a = p.assumingMemoryBound(to: Atomic<UInt32>.self)
    switch op {
    case JustAtomicsOp.add: return a.pointee.wrappingAdd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.and: return a.pointee.bitwiseAnd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.exchange: return a.pointee.exchange(v, ordering: .sequentiallyConsistent)
    case JustAtomicsOp.or: return a.pointee.bitwiseOr(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.sub: return a.pointee.wrappingSubtract(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.xor: return a.pointee.bitwiseXor(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.compareExchange:
        return a.pointee.compareExchange(expected: v, desired: r, ordering: .sequentiallyConsistent).original
    case JustAtomicsOp.load: return a.pointee.load(ordering: .sequentiallyConsistent)
    default: a.pointee.store(v, ordering: .sequentiallyConsistent); return v
    }
}
@inline(__always) nonisolated func justAtomicRMW64(_ p: UnsafeMutableRawPointer, _ op: Int, _ v: UInt64, _ r: UInt64) -> UInt64 {
    let a = p.assumingMemoryBound(to: Atomic<UInt64>.self)
    switch op {
    case JustAtomicsOp.add: return a.pointee.wrappingAdd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.and: return a.pointee.bitwiseAnd(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.exchange: return a.pointee.exchange(v, ordering: .sequentiallyConsistent)
    case JustAtomicsOp.or: return a.pointee.bitwiseOr(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.sub: return a.pointee.wrappingSubtract(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.xor: return a.pointee.bitwiseXor(v, ordering: .sequentiallyConsistent).oldValue
    case JustAtomicsOp.compareExchange:
        return a.pointee.compareExchange(expected: v, desired: r, ordering: .sequentiallyConsistent).original
    case JustAtomicsOp.load: return a.pointee.load(ordering: .sequentiallyConsistent)
    default: a.pointee.store(v, ordering: .sequentiallyConsistent); return v
    }
}

/// The non-atomic twin for a misaligned element (host-owned external bytes only: engine buffers are malloc-aligned
/// and typed array offsets are multiples of the element size). Same result convention.
nonisolated func justAtomicRMWPlain(_ k: Int, _ p: UnsafeMutableRawPointer, _ op: Int, _ v: UInt64, _ r: UInt64) -> UInt64 {
    let old = justTALoadRaw(k, p)
    let mask: UInt64 = JustTAKind.shift(k) == 3 ? ~0 : (1 << (8 << JustTAKind.shift(k))) &- 1
    var new = old
    switch op {
    case JustAtomicsOp.add: new = old &+ v
    case JustAtomicsOp.and: new = old & v
    case JustAtomicsOp.exchange, JustAtomicsOp.store: new = v
    case JustAtomicsOp.or: new = old | v
    case JustAtomicsOp.sub: new = old &- v
    case JustAtomicsOp.xor: new = old ^ v
    case JustAtomicsOp.compareExchange: if old == v & mask { new = r }
    default: return old
    }
    justTAStoreRaw(k, p, new)
    return op == JustAtomicsOp.store ? v : old
}

/// One atomic operation on the element of kind `k` at `p`; raw bits in (truncated to the width) and out.
@inline(__always) nonisolated func justAtomicRMW(_ k: Int, _ p: UnsafeMutableRawPointer, _ op: Int, _ v: UInt64, _ r: UInt64) -> UInt64 {
    let sh = JustTAKind.shift(k)
    if UInt(bitPattern: p) & ((1 << sh) &- 1) != 0 { return justAtomicRMWPlain(k, p, op, v, r) }
    switch sh {
    case 0: return UInt64(justAtomicRMW8(p, op, UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: r)))
    case 1: return UInt64(justAtomicRMW16(p, op, UInt16(truncatingIfNeeded: v), UInt16(truncatingIfNeeded: r)))
    case 2: return UInt64(justAtomicRMW32(p, op, UInt32(truncatingIfNeeded: v), UInt32(truncatingIfNeeded: r)))
    default: return justAtomicRMW64(p, op, v, r)
    }
}

// MARK: - Validation (ValidateIntegerTypedArray / ValidateAtomicAccess with jsc's order and texts)

@inline(__always) nonisolated func justAtomicsIsIntegerKind(_ k: Int) -> Bool {
    (k >= JustTAKind.int8 && k <= JustTAKind.uint32) || k >= JustTAKind.bigInt64
}

/// ValidateIntegerTypedArray: the typed array, or nil with jsc's TypeError set. `waitable` = Int32 / BigInt64 only.
nonisolated func justAtomicsValidate(_ h: JustHeapPtr, _ v: JustValue, waitable: Bool) -> UnsafeMutablePointer<JustObject>? {
    guard justIsTypedArray(v) else { _ = justTAThrow(h, .typeError, JustAtomicsText.notTypedArray); return nil }
    let o = v.objPtr
    if justTALen(o) < 0 { _ = justTAThrow(h, .typeError, JustTAText.detached); return nil }
    let k = justTAKind(o)
    if waitable {
        if k != JustTAKind.int32 && k != JustTAKind.bigInt64 {
            _ = justTAThrow(h, .typeError, JustAtomicsText.waitableKind); return nil
        }
    } else if !justAtomicsIsIntegerKind(k) {
        _ = justTAThrow(h, .typeError, JustAtomicsText.integerKind); return nil
    }
    return o
}

/// ValidateAtomicAccess: ToIndex(index) against the length read before the conversion. nil = exception.
nonisolated func justAtomicsIndex(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) -> Int? {
    let len = justTALen(o)
    guard let i = justTAToIndex(h, v, negative: JustAtomicsText.indexNegative, tooLarge: JustAtomicsText.indexTooLarge)
    else { return nil }
    if i >= len { _ = justTAThrow(h, .rangeError, JustAtomicsText.bounds); return nil }
    return i
}

/// After the conversions (which may run JS): the element's address, or nil with jsc's TypeError (detached, out of
/// bounds, or `i` no longer below the current length).
@inline(__always) nonisolated func justAtomicsRevalidate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int) -> UnsafeMutableRawPointer? {
    let n = justTALen(o)
    if n < 0 || i >= n { _ = justTAThrow(h, .typeError, JustTAText.detached); return nil }
    return justTAData(o) + (i << JustTAKind.shift(justTAKind(o)))
}

// MARK: - add / and / compareExchange / exchange / load / or / store / sub / xor (magic = JustAtomicsOp)

nonisolated let justAtomicsOpFn: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let op = Int(justMagic(callee))
    guard let o = justAtomicsValidate(h, justArg(argv, argc, 0), waitable: false),
          let i = justAtomicsIndex(h, o, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    let k = justTAKind(o)
    if op == JustAtomicsOp.load {
        guard let p = justAtomicsRevalidate(h, o, i) else { return JustValue.exception.bits }
        return justTADecode(h, k, justAtomicRMW(k, p, op, 0, 0)).bits
    }
    if op == JustAtomicsOp.store {
        // The result is the converted value itself: ToIntegerOrInfinity(v) (+0 for -0), or the BigInt unwrapped.
        let vv = justArg(argv, argc, 2)
        var raw: UInt64, result: JustValue
        if JustTAKind.isBigInt(k) {
            result = justToBigInt(h, vv)
            if result.isException { return result.bits }
            raw = justBigIntToUInt64(result)
        } else {
            guard let d = justToIntegerOrInfinity(h, vv) else { return JustValue.exception.bits }
            raw = justTAEncodeNumber(k, d)
            result = justNumber(d + 0)
        }
        guard let p = justAtomicsRevalidate(h, o, i) else { justFree(h, result); return JustValue.exception.bits }
        _ = justAtomicRMW(k, p, op, raw, 0)
        return result.bits
    }
    guard let v = justTAToRaw(h, k, justArg(argv, argc, 2)) else { return JustValue.exception.bits }
    var r: UInt64 = 0
    if op == JustAtomicsOp.compareExchange {
        guard let x = justTAToRaw(h, k, justArg(argv, argc, 3)) else { return JustValue.exception.bits }
        r = x
    }
    guard let p = justAtomicsRevalidate(h, o, i) else { return JustValue.exception.bits }
    return justTADecode(h, k, justAtomicRMW(k, p, op, v, r)).bits
}

// MARK: - isLockFree / pause

nonisolated let justAtomicsIsLockFree: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let n = justToIntegerOrInfinity(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    // Every width the typed arrays have is lock-free on arm64 / x86_64 (jsc: 1, 2, 4, 8).
    return JustValue.bool(n == 1 || n == 2 || n == 4 || n == 8).bits
}

nonisolated let justAtomicsPause: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let v = justArg(argv, argc, 0)
    if v.isUndefined || v.isInt { return JustValue.undefined.bits }
    // Only a Number that is an integral value (no conversion: a string or an object is refused).
    guard v.isNumber, case let d = v.number, d.isFinite, d == d.rounded(.towardZero) else {
        return justTAThrow(h, .typeError, JustAtomicsText.pause)
    }
    return JustValue.undefined.bits
}

// MARK: - Family (JSC key order: Tests/JustTests/Golden/intrinsics.jsc.txt)

nonisolated let justAtomicsFamily = JustFamily(
    protoSlot: nil, ctorSlot: .atomicsObject, protoProto: nil, ctorProto: .objectProto, instanceClass: nil,
    ctor: nil, globalName: .name("Atomics"),
    statics: [
        .method(.name("add"), len: 3, justAtomicsOpFn, magic: Int16(JustAtomicsOp.add)),
        .method(.name("and"), len: 3, justAtomicsOpFn, magic: Int16(JustAtomicsOp.and)),
        .method(.name("compareExchange"), len: 4, justAtomicsOpFn, magic: Int16(JustAtomicsOp.compareExchange)),
        .method(.name("exchange"), len: 3, justAtomicsOpFn, magic: Int16(JustAtomicsOp.exchange)),
        .method(.name("isLockFree"), len: 1, justAtomicsIsLockFree),
        .method(.name("load"), len: 2, justAtomicsOpFn, magic: Int16(JustAtomicsOp.load)),
        .method(.name("notify"), len: 3, justAtomicsNotify),
        .method(.name("or"), len: 3, justAtomicsOpFn, magic: Int16(JustAtomicsOp.or)),
        .method(.name("store"), len: 3, justAtomicsOpFn, magic: Int16(JustAtomicsOp.store)),
        .method(.name("sub"), len: 3, justAtomicsOpFn, magic: Int16(JustAtomicsOp.sub)),
        .method(.name("wait"), len: 4, justAtomicsWait, magic: 0),
        .method(.name("xor"), len: 3, justAtomicsOpFn, magic: Int16(JustAtomicsOp.xor)),
        .method(.name("pause"), len: 0, justAtomicsPause),
        .method(.name("waitAsync"), len: 4, justAtomicsWait, magic: 1),
        .tag("Atomics"),
    ],
    protoMembers: [], species: false)
