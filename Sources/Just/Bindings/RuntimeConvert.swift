// Bindings/RuntimeConvert.swift — DOM-14: ES -> IDL conversions of primitive and string types (WebIDL §3.2).
// Results: Swift scalars (nil = exception pending) or owned JustValues (.exception = exception pending).
// Fast paths are inline (an int / a string argument is one compare); the spec algorithm is out of line.

import Foundation

/// [EnforceRange] / [Clamp] / plain modulo for the integer types (WebIDL ConvertToInt).
nonisolated enum JustIDLIntMode: UInt8 { case wrap = 0, clamp, enforce }

/// ConvertToInt(V, bitLength, signedness) with the [EnforceRange]/[Clamp] variants. Returns the result's low `bits`
/// bits as a two's-complement pattern (callers truncate), nil with an exception pending.
@inline(never) nonisolated func justIDLConvertInt(_ h: JustHeapPtr, _ v: JustValue, bits: Int, signed: Bool,
                                                  _ mode: JustIDLIntMode) -> UInt64? {
    guard let n = justToNumber(h, v) else { return nil }
    var x = n
    let lo: Double, hi: Double
    if bits == 64 {
        lo = signed ? -9007199254740991 : 0; hi = 9007199254740991
    } else if signed {
        lo = -Double(sign: .plus, exponent: bits - 1, significand: 1); hi = Double(sign: .plus, exponent: bits - 1, significand: 1) - 1
    } else {
        lo = 0; hi = Double(sign: .plus, exponent: bits, significand: 1) - 1
    }
    if x == 0 { x = 0 }                                   // -0 -> +0
    switch mode {
    case .enforce:
        if !x.isFinite { _ = justIDLThrowRange(h, x, lo, hi); return nil }
        x = x.rounded(.towardZero)
        if x == 0 { x = 0 }
        if x < lo || x > hi { _ = justIDLThrowRange(h, x, lo, hi); return nil }
        return justIDLIntBits(x)
    case .clamp:
        if x.isNaN { return 0 }
        x = min(max(x, lo), hi).rounded(.toNearestOrEven)
        if x == 0 { x = 0 }
        return justIDLIntBits(x)
    case .wrap:
        if !x.isFinite { return 0 }
        x = x.rounded(.towardZero)
        if bits == 64 {
            let r = fmod(x, 18446744073709551616.0)       // exact; |r| < 2^64
            if r >= 0 { return r < 9223372036854775808.0 ? UInt64(Int64(r)) : UInt64(r) }
            if r > -9223372036854775808.0 { return UInt64(bitPattern: Int64(r)) }
            return 0 &- UInt64(-r)
        }
        let r = fmod(x, Double(sign: .plus, exponent: bits, significand: 1))
        return UInt64(bitPattern: Int64(r))                // low `bits` bits are the modulo, sign handled by truncation
    }
}
@inline(__always) nonisolated private func justIDLIntBits(_ x: Double) -> UInt64 {
    x < 0 ? UInt64(bitPattern: Int64(x)) : UInt64(x)
}

// Typed wrappers: one compare on the int fast path (wrap mode keeps the int's low bits).
@inline(__always) nonisolated func justIDLToByte(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> Int8? {
    if v.isInt && (m == .wrap || (v.int32 >= -128 && v.int32 <= 127)) { return Int8(truncatingIfNeeded: v.int32) }
    return justIDLConvertInt(h, v, bits: 8, signed: true, m).map { Int8(truncatingIfNeeded: $0) }
}
@inline(__always) nonisolated func justIDLToOctet(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> UInt8? {
    if v.isInt && (m == .wrap || (v.int32 >= 0 && v.int32 <= 255)) { return UInt8(truncatingIfNeeded: v.int32) }
    return justIDLConvertInt(h, v, bits: 8, signed: false, m).map { UInt8(truncatingIfNeeded: $0) }
}
@inline(__always) nonisolated func justIDLToShort(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> Int16? {
    if v.isInt && (m == .wrap || (v.int32 >= -32768 && v.int32 <= 32767)) { return Int16(truncatingIfNeeded: v.int32) }
    return justIDLConvertInt(h, v, bits: 16, signed: true, m).map { Int16(truncatingIfNeeded: $0) }
}
@inline(__always) nonisolated func justIDLToUnsignedShort(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> UInt16? {
    if v.isInt && (m == .wrap || (v.int32 >= 0 && v.int32 <= 65535)) { return UInt16(truncatingIfNeeded: v.int32) }
    return justIDLConvertInt(h, v, bits: 16, signed: false, m).map { UInt16(truncatingIfNeeded: $0) }
}
@inline(__always) nonisolated func justIDLToLong(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> Int32? {
    if v.isInt { return v.int32 }
    return justIDLConvertInt(h, v, bits: 32, signed: true, m).map { Int32(truncatingIfNeeded: $0) }
}
@inline(__always) nonisolated func justIDLToUnsignedLong(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> UInt32? {
    if v.isInt && (m == .wrap || v.int32 >= 0) { return UInt32(bitPattern: v.int32) }
    return justIDLConvertInt(h, v, bits: 32, signed: false, m).map { UInt32(truncatingIfNeeded: $0) }
}
@inline(__always) nonisolated func justIDLToLongLong(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> Int64? {
    if v.isInt { return Int64(v.int32) }
    return justIDLConvertInt(h, v, bits: 64, signed: true, m).map { Int64(bitPattern: $0) }
}
@inline(__always) nonisolated func justIDLToUnsignedLongLong(_ h: JustHeapPtr, _ v: JustValue, _ m: JustIDLIntMode = .wrap) -> UInt64? {
    if v.isInt && (m == .wrap || v.int32 >= 0) { return UInt64(bitPattern: Int64(v.int32)) }
    return justIDLConvertInt(h, v, bits: 64, signed: false, m)
}

/// `double` (restricted: non-finite throws) / `unrestricted double`.
@inline(__always) nonisolated func justIDLToDouble(_ h: JustHeapPtr, _ v: JustValue, restricted: Bool) -> Double? {
    if v.isInt { return Double(v.int32) }
    if v.isDouble { let d = v.number; if !restricted || d.isFinite { return d } }
    return justIDLToDoubleSlow(h, v, restricted: restricted)
}
@inline(never) nonisolated private func justIDLToDoubleSlow(_ h: JustHeapPtr, _ v: JustValue, restricted: Bool) -> Double? {
    guard let x = justToNumber(h, v) else { return nil }
    if restricted && !x.isFinite { _ = justIDLThrowNonFinite(h); return nil }
    return x
}
/// `float` / `unrestricted float`: rounded to binary32; a restricted float that rounds to infinity throws.
@inline(never) nonisolated func justIDLToFloat(_ h: JustHeapPtr, _ v: JustValue, restricted: Bool) -> Float? {
    guard let x = justToNumber(h, v) else { return nil }
    if restricted && !x.isFinite { _ = justIDLThrowNonFinite(h); return nil }
    let f = Float(x)
    if restricted && !f.isFinite { _ = justIDLThrowNonFinite(h); return nil }
    return f
}

/// `boolean`
@inline(__always) nonisolated func justIDLToBoolean(_ v: JustValue) -> Bool {
    if v.isBool { return v.boolValue }
    if v.isObj { return !justIsHTMLDDA(v.objPtr) }
    return justToBoolean(v)
}

// MARK: - Strings (owned results)

/// `DOMString` (ToString; symbols throw JSC's "Cannot convert a symbol to a string").
@inline(__always) nonisolated func justIDLToDOMString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isString { justDup(v); return v }
    return justToString(h, v)
}
/// `[LegacyNullToEmptyString] DOMString`
@inline(__always) nonisolated func justIDLToDOMStringNullEmpty(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isNull { return justNewStringASCII(h, "") }
    return justIDLToDOMString(h, v)
}

/// `USVString`: ToString, then each lone surrogate becomes U+FFFD.
nonisolated func justIDLToUSVString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let s = justIDLToDOMString(h, v)
    if s.isException { return s }
    return justIDLWellFormed(h, s)
}
/// Consumes `s` (a string); returns it, or a fresh copy with lone surrogates replaced.
nonisolated func justIDLWellFormed(_ h: JustHeapPtr, _ s: JustValue) -> JustValue {
    let u = justStringUnits(h, s)
    guard let p = u.utf16 else { return s }               // Latin-1: no surrogates
    let n = u.count
    var i = 0, bad = false
    while i < n {
        let c = p[i]
        if c & 0xF800 == 0xD800 {
            if c <= 0xDBFF && i + 1 < n && p[i + 1] & 0xFC00 == 0xDC00 { i += 2; continue }
            bad = true; break
        }
        i += 1
    }
    if !bad { return s }
    let buf = UnsafeMutablePointer<UInt16>.allocate(capacity: n)
    defer { buf.deallocate() }
    i = 0
    while i < n {
        let c = p[i]
        if c & 0xF800 == 0xD800 {
            if c <= 0xDBFF && i + 1 < n && p[i + 1] & 0xFC00 == 0xDC00 { buf[i] = c; buf[i + 1] = p[i + 1]; i += 2; continue }
            buf[i] = 0xFFFD
        } else { buf[i] = c }
        i += 1
    }
    let r = justNewStringUTF16(h, buf, n)
    justFree(h, s)
    return r
}

/// `ByteString`: ToString; a code unit above 0xFF is a TypeError ("Type error", WebKit).
nonisolated func justIDLToByteString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let s = justIDLToDOMString(h, v)
    if s.isException { return s }
    let u = justStringUnits(h, s)
    if let p = u.utf16 {
        for i in 0..<u.count where p[i] > 0xFF { justFree(h, s); return JustValue(bits: justIDLThrowTypeError(h)) }
    }
    return s
}

// MARK: - Results (IDL -> ES)

@inline(__always) nonisolated func justIDLFromBool(_ b: Bool) -> UInt64 { JustValue.bool(b).bits }
@inline(__always) nonisolated func justIDLFromInt(_ i: Int32) -> UInt64 { JustValue.int(i).bits }
@inline(__always) nonisolated func justIDLFromUInt(_ u: UInt32) -> UInt64 { justNumberFromUInt32(u).bits }
@inline(__always) nonisolated func justIDLFromInt64(_ x: Int64) -> UInt64 { justNumberFromInt64(x).bits }
@inline(__always) nonisolated func justIDLFromUInt64(_ x: UInt64) -> UInt64 {
    x <= UInt64(Int64.max) ? justNumberFromInt64(Int64(x)).bits : justNumber(Double(x)).bits
}
@inline(__always) nonisolated func justIDLFromDouble(_ d: Double) -> UInt64 { justNumber(d).bits }
/// A typed result: exception pending → .exception, else `bits`.
@inline(__always) nonisolated func justIDLChecked(_ h: JustHeapPtr, _ bits: UInt64) -> UInt64 {
    justHasException(h) ? JustValue.exception.bits : bits
}
