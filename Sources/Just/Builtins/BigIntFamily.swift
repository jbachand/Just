// BigIntFamily.swift — BLT-21: the BigInt family (ES 21.2) over CORE-13's cells. Logic ported from
// JeffJSBuiltinNumber.swift 949–1055 (thisBigIntValue, toString, valueOf, asIntN/asUintN) and the constructor.
// Own keys (jsc golden): statics `asUintN asIntN length name prototype`; prototype
// `toString toLocaleString valueOf constructor @@toStringTag`. toLocaleString is in NumberLocale.swift.
// `new BigInt()` throws (BigInt is a constructor for IsConstructor, jsc "function is not a constructor").
// Texts: rt.bigintThis, rt.toBigIntType, rt.bigintParse, rt.bigintNotInteger, rt.bigintBitsNeg/Huge, rt.toStringRadix.

import Foundation

nonisolated let justBigIntFamily = JustFamily(
    protoSlot: .bigintProto, ctorSlot: .bigintCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .bigint,
    ctor: (name: "BigInt", len: 1, fn: justBigIntCtor, flags: [.ctorOrFunc]),
    globalName: .name("BigInt"),
    statics: [
        .method(.name("asUintN"), len: 2, justBigIntAsN, magic: 0),
        .method(.name("asIntN"), len: 2, justBigIntAsN, magic: 1),
        .constant(.atom(JA.length), .int(1), attrs: [.c]),
        .constant(.atom(JA.name), .string("BigInt"), attrs: [.c]),
        .link(.atom(JA.prototype), .bigintProto, attrs: []),
    ],
    protoMembers: [
        .method(.name("toString"), len: 0, justBigIntToStringFn),
        .method(.atom(JA.toLocaleString), len: 0, justBigIntToLocaleString),
        .method(.atom(JA.valueOf), len: 0, justBigIntValueOf),
        .link(.atom(JA.constructor), .bigintCtor, attrs: [.w, .c]),
        .tag("BigInt"),
    ],
    species: false)

// MARK: - Conversions

/// thisBigIntValue (ES 21.2.3.4.1): a bigint primitive or the [[BigIntData]] of a BigInt wrapper (borrowed).
@inline(__always) nonisolated func justThisBigInt(_ this: UInt64) -> JustValue? {
    let v = JustValue(bits: this)
    if v.isBigInt { return v }
    if v.isObj, v.objPtr.pointee.classID == JustClass.bigint.rawValue {
        let b = justBoxedValue(v.objPtr)
        if b.isBigInt { return b }
    }
    return nil
}

/// ToBigInt of a primitive (ES 7.1.13 after ToPrimitive): owned BigInt or .exception.
nonisolated func justPrimitiveToBigInt(_ h: JustHeapPtr, _ p: JustValue) -> JustValue {
    if p.isBigInt { return justDupped(p) }
    if p.isBool { return justNewBigInt(h, p.bits == JustValue.trueValue.bits ? 1 : 0) }
    if p.isString {
        let r = justStringToBigInt(h, p)
        if r.isUndefined { return justThrow(h, .syntaxError, .bigintParseFailed) }
        return r                                       // BigInt, or .exception (too big)
    }
    return justThrow(h, .typeError, .toBigIntInvalidType)   // undefined, null, number, symbol
}

/// ToBigInt (ES 7.1.13): owned BigInt or .exception.
nonisolated func justToBigInt(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isBigInt { return justDupped(v) }
    if !v.isObj { return justPrimitiveToBigInt(h, v) }
    let p = justToPrimitive(h, v, .number)
    if p.isException { return p }
    defer { justFree(h, p) }
    return justPrimitiveToBigInt(h, p)
}

/// NumberToBigInt (ES 21.2.1.1.1): RangeError "Not an integer" for NaN, infinities and fractions.
nonisolated func justNumberToBigInt(_ h: JustHeapPtr, _ n: JustValue) -> JustValue {
    if n.isInt { return justNewBigInt(h, Int64(n.int32)) }
    guard let b = justBigIntFromDouble(h, n.dbl) else { return justThrow(h, .rangeError, .bigintNotInteger) }
    return b
}

// MARK: - Constructor and statics

/// BigInt(value) (ES 21.2.1.1): ToPrimitive(number), a Number goes through NumberToBigInt, else ToBigInt.
nonisolated let justBigIntCtor: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    if justIsConstruct(argc) { return justThrowAppended(h, .typeError, "function is not a constructor", JustAppender.evaluating).bits }   // PARSE-24: "(evaluating 'new X()')"
    let v = justArg(argv, argc, 0)
    if v.isNumber { return justNumberToBigInt(h, v).bits }
    if v.isBigInt { justDup(v); return v.bits }
    if !v.isObj { return justPrimitiveToBigInt(h, v).bits }
    let p = justToPrimitive(h, v, .number)
    if p.isException { return p.bits }
    defer { justFree(h, p) }
    return (p.isNumber ? justNumberToBigInt(h, p) : justPrimitiveToBigInt(h, p)).bits
}

/// BigInt.asUintN (magic 0) / asIntN (magic 1): bits = ToIndex(bits) with JSC's texts, then ToBigInt(bigint).
nonisolated let justBigIntAsN: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let bv = justArg(argv, argc, 0)
    let bits: UInt64
    if bv.isInt, bv.int32 >= 0 { bits = UInt64(bv.int32) }
    else {
        guard let d = justNumArgInteger(h, bv) else { return JustValue.exception.bits }
        if d < 0 { return justThrow(h, .rangeError, .bigintBitsNegative).bits }
        if d > 9007199254740991 { return justThrow(h, .rangeError, .bigintBitsTooLarge).bits }
        bits = UInt64(d)
    }
    let x = justToBigInt(h, justArg(argv, argc, 1))
    if x.isException { return x.bits }
    defer { justFree(h, x) }
    return (justMagic(callee) == 0 ? justBigIntAsUintN(h, bits, x) : justBigIntAsIntN(h, bits, x)).bits
}

// MARK: - Prototype

/// BigInt.prototype.valueOf.
nonisolated let justBigIntValueOf: JustNativeFn = { hp, this, _, _, _ in
    guard let x = justThisBigInt(this) else { return justThrow(justHeap(hp), .typeError, .bigintThisValue).bits }
    justDup(x)
    return x.bits
}

/// BigInt.prototype.toString(radix) (ES 21.2.3.3).
nonisolated let justBigIntToStringFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let x = justThisBigInt(this) else { return justThrow(h, .typeError, .bigintThisValue).bits }
    let r = justArg(argv, argc, 0)
    var radix = 10
    if !r.isUndefined {
        guard let d = justNumArgInteger(h, r) else { return JustValue.exception.bits }
        if !(d >= 2 && d <= 36) { return justThrow(h, .rangeError, .toStringRadixRange).bits }
        radix = Int(d)
    }
    return justBigIntToString(h, x, radix: radix).bits
}
