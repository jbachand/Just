// NumberProto.swift — BLT-21: Number.prototype natives (valueOf, toString(radix), toFixed, toExponential,
// toPrecision). Logic ported from JeffJSBuiltinNumber.swift 500–625; the digit work is JustDtoa's (MISC-06).
// toLocaleString is in NumberLocale.swift. Order of observable steps is the spec's: thisNumberValue, then
// ToIntegerOrInfinity of the argument, then (toExponential/toPrecision) the non-finite shortcut, then the range check.

import Foundation

/// Number.prototype.valueOf.
nonisolated let justNumberValueOf: JustNativeFn = { hp, this, _, _, _ in
    guard let x = justThisNumber(this) else { return justThrowThisNotNumber(justHeap(hp), this) }
    return x.bits
}

/// ToIntegerOrInfinity of an argument with the int fast path; nil = exception pending.
@inline(__always) nonisolated func justNumArgInteger(_ h: JustHeapPtr, _ v: JustValue) -> Double? {
    if v.isInt { return Double(v.int32) }
    if v.isUndefined { return 0 }
    return justToIntegerOrInfinity(h, v)
}

/// A JustDtoa result (ASCII) as an owned string.
@inline(__always) nonisolated func justAsciiResult(_ h: JustHeapPtr, _ s: String) -> JustValue {
    var s = s
    return s.withUTF8 { justNewStringLatin1(h, $0.baseAddress!, $0.count) }
}

/// Number.prototype.toString(radix) (ES 21.1.3.6). Radix 10 = Number::toString; integers in other radixes are
/// written straight into a stack buffer (no allocation but the result).
nonisolated let justNumberToStringFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let x = justThisNumber(this) else { return justThrowThisNotNumber(h, this) }
    let r = justArg(argv, argc, 0)
    var radix = 10
    if !r.isUndefined {
        guard let d = justNumArgInteger(h, r) else { return JustValue.exception.bits }
        if !(d >= 2 && d <= 36) { return justThrow(h, .rangeError, .toStringRadixRange).bits }
        radix = Int(d)
    }
    if radix == 10 { return justNumberString(h, x).bits }
    if x.isInt { return justIntRadixString(h, x.int32, radix).bits }
    return justAsciiResult(h, JustDtoa.toRadixString(x.dbl, radix)).bits
}

/// An Int32 in `radix` (2...36), lowercase digits.
nonisolated func justIntRadixString(_ h: JustHeapPtr, _ i: Int32, _ radix: Int) -> JustValue {
    var tmp: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)       // 40 bytes >= 32 digits + sign
    return withUnsafeMutableBytes(of: &tmp) { raw in
        let b = raw.bindMemory(to: UInt8.self).baseAddress!
        var pos = 40
        var m = i.magnitude
        let r = UInt32(radix)
        repeat {
            let d = UInt8(truncatingIfNeeded: m % r)
            pos -= 1; b[pos] = d < 10 ? 0x30 &+ d : 0x57 &+ d
            m /= r
        } while m != 0
        if i < 0 { pos -= 1; b[pos] = 0x2D }
        return justNewStringLatin1(h, b + pos, 40 - pos)
    }
}

/// Number.prototype.toFixed(fractionDigits) (ES 21.1.3.3).
nonisolated let justNumberToFixed: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let x = justThisNumber(this) else { return justThrowThisNotNumber(h, this) }
    guard let f = justNumArgInteger(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    if !(f >= 0 && f <= 100) { return justThrow(h, .rangeError, .toFixedRange).bits }
    if x.isInt && f == 0 { return justNumberString(h, x).bits }
    var buf: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0, 0)
    let fast = withUnsafeMutableBytes(of: &buf) { raw -> JustValue? in
        let p = raw.bindMemory(to: UInt8.self).baseAddress!
        guard let n = JustDtoa.toFixedFast(x.number, Int(f), into: p) else { return nil }
        return justNewStringLatin1(h, p, n)
    }
    if let r = fast { return r.bits }
    guard let s = JustDtoa.toFixed(x.number, f) else { return justThrow(h, .rangeError, .toFixedRange).bits }
    return justAsciiResult(h, s).bits
}

/// Number.prototype.toExponential(fractionDigits) (ES 21.1.3.2).
nonisolated let justNumberToExponential: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let x = justThisNumber(this) else { return justThrowThisNotNumber(h, this) }
    let a = justArg(argv, argc, 0)
    guard let f = justNumArgInteger(h, a) else { return JustValue.exception.bits }
    let d = x.number
    if !d.isFinite { return justNumberString(h, x).bits }
    guard let s = JustDtoa.toExponential(d, a.isUndefined ? nil : f) else {
        return justThrow(h, .rangeError, .toExponentialRange).bits
    }
    return justAsciiResult(h, s).bits
}

/// Number.prototype.toPrecision(precision) (ES 21.1.3.5).
nonisolated let justNumberToPrecision: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let x = justThisNumber(this) else { return justThrowThisNotNumber(h, this) }
    let a = justArg(argv, argc, 0)
    if a.isUndefined { return justNumberString(h, x).bits }
    guard let p = justNumArgInteger(h, a) else { return JustValue.exception.bits }
    let d = x.number
    if !d.isFinite { return justNumberString(h, x).bits }
    guard let s = JustDtoa.toPrecision(d, p) else { return justThrow(h, .rangeError, .toPrecisionRange).bits }
    return justAsciiResult(h, s).bits
}
