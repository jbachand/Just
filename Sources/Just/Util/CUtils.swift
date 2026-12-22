// CUtils.swift — pure C-utils helpers for Just (MISC-07). Raw pointers, no allocation, no ARC.
// Logic from JeffJS Utils/JeffJSCUtils.swift (QuickJS cutils.c). Not ported (Swift stdlib covers them):
// DynBuf, safeAdd/Mul/Sub (addingReportingOverflow), bswap (byteSwapped), clz/ctz (leadingZeroBitCount),
// rqsort (typed comparators live with Array), LEB128 (Just bytecode is register-form), pstrcmp/pstrdup.

/// Sentinel returned by the decoders for malformed input.
nonisolated let justReplacementChar: UInt32 = 0xFFFD

// MARK: - Surrogates

@inline(__always) nonisolated func justIsHiSurrogate(_ c: UInt32) -> Bool { c &- 0xD800 < 0x400 }
@inline(__always) nonisolated func justIsLoSurrogate(_ c: UInt32) -> Bool { c &- 0xDC00 < 0x400 }
@inline(__always) nonisolated func justIsSurrogate(_ c: UInt32) -> Bool { c &- 0xD800 < 0x800 }
@inline(__always) nonisolated func justFromSurrogates(hi: UInt32, lo: UInt32) -> UInt32 {
    ((hi &- 0xD800) << 10) &+ (lo &- 0xDC00) &+ 0x10000
}

// MARK: - UTF-8

/// Decode one code point at `p` (p < end). Returns (cp, bytes consumed >= 1).
/// Malformed input (bad lead/continuation, truncated, overlong, surrogate, > U+10FFFF) yields (U+FFFD, 1),
/// the "maximal subpart" simplification the prototype used; the caller always advances.
@inline(__always)
nonisolated func justUTF8Decode(_ p: UnsafePointer<UInt8>, _ end: UnsafePointer<UInt8>) -> (cp: UInt32, len: Int) {
    let b0 = UInt32(p.pointee)
    if b0 < 0x80 { return (b0, 1) }
    let avail = end - p
    if b0 & 0xE0 == 0xC0 {
        guard avail >= 2 else { return (justReplacementChar, 1) }
        let b1 = UInt32(p[1])
        guard b1 & 0xC0 == 0x80 else { return (justReplacementChar, 1) }
        let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
        return cp < 0x80 ? (justReplacementChar, 1) : (cp, 2)
    }
    if b0 & 0xF0 == 0xE0 {
        guard avail >= 3 else { return (justReplacementChar, 1) }
        let b1 = UInt32(p[1]), b2 = UInt32(p[2])
        guard b1 & 0xC0 == 0x80, b2 & 0xC0 == 0x80 else { return (justReplacementChar, 1) }
        let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
        return (cp < 0x800 || justIsSurrogate(cp)) ? (justReplacementChar, 1) : (cp, 3)
    }
    if b0 & 0xF8 == 0xF0 {
        guard avail >= 4 else { return (justReplacementChar, 1) }
        let b1 = UInt32(p[1]), b2 = UInt32(p[2]), b3 = UInt32(p[3])
        guard b1 & 0xC0 == 0x80, b2 & 0xC0 == 0x80, b3 & 0xC0 == 0x80 else { return (justReplacementChar, 1) }
        let cp = ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F)
        return (cp < 0x10000 || cp > 0x10FFFF) ? (justReplacementChar, 1) : (cp, 4)
    }
    return (justReplacementChar, 1)
}

/// Bytes needed to encode `cp` as UTF-8 (invalid values encode as U+FFFD: 3).
@inline(__always)
nonisolated func justUTF8Length(_ cp: UInt32) -> Int {
    cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : cp <= 0x10FFFF ? 4 : 3
}

/// Encode `cp` at `out` (needs up to 4 bytes). Lone surrogates are encoded as-is (WTF-8 style, as QuickJS does);
/// values above U+10FFFF become U+FFFD. Returns bytes written.
@inline(__always)
nonisolated func justUTF8Encode(_ cp: UInt32, _ out: UnsafeMutablePointer<UInt8>) -> Int {
    if cp < 0x80 { out[0] = UInt8(truncatingIfNeeded: cp); return 1 }
    if cp < 0x800 {
        out[0] = UInt8(truncatingIfNeeded: 0xC0 | (cp >> 6)); out[1] = UInt8(truncatingIfNeeded: 0x80 | (cp & 0x3F)); return 2
    }
    if cp < 0x10000 {
        out[0] = UInt8(truncatingIfNeeded: 0xE0 | (cp >> 12))
        out[1] = UInt8(truncatingIfNeeded: 0x80 | ((cp >> 6) & 0x3F))
        out[2] = UInt8(truncatingIfNeeded: 0x80 | (cp & 0x3F)); return 3
    }
    if cp <= 0x10FFFF {
        out[0] = UInt8(truncatingIfNeeded: 0xF0 | (cp >> 18))
        out[1] = UInt8(truncatingIfNeeded: 0x80 | ((cp >> 12) & 0x3F))
        out[2] = UInt8(truncatingIfNeeded: 0x80 | ((cp >> 6) & 0x3F))
        out[3] = UInt8(truncatingIfNeeded: 0x80 | (cp & 0x3F)); return 4
    }
    return justUTF8Encode(justReplacementChar, out)
}

// MARK: - UTF-16

/// Decode one code point at `p` (p < end). A valid surrogate pair yields the supplementary cp (len 2);
/// a lone surrogate is returned as itself (len 1), as JS strings require.
@inline(__always)
nonisolated func justUTF16Decode(_ p: UnsafePointer<UInt16>, _ end: UnsafePointer<UInt16>) -> (cp: UInt32, len: Int) {
    let c = UInt32(p.pointee)
    if justIsHiSurrogate(c), p + 1 < end {
        let d = UInt32(p[1])
        if justIsLoSurrogate(d) { return (justFromSurrogates(hi: c, lo: d), 2) }
    }
    return (c, 1)
}

/// Encode `cp` as 1 or 2 UTF-16 units at `out`. cp > U+10FFFF becomes U+FFFD. Returns units written.
@inline(__always)
nonisolated func justUTF16Encode(_ cp: UInt32, _ out: UnsafeMutablePointer<UInt16>) -> Int {
    if cp < 0x10000 { out[0] = UInt16(truncatingIfNeeded: cp); return 1 }
    if cp > 0x10FFFF { out[0] = 0xFFFD; return 1 }
    let v = cp - 0x10000
    out[0] = UInt16(truncatingIfNeeded: 0xD800 + (v >> 10))
    out[1] = UInt16(truncatingIfNeeded: 0xDC00 + (v & 0x3FF))
    return 2
}

/// UTF-8 byte length of a UTF-16 buffer (lone surrogates count 3, matching justUTF8Encode).
nonisolated func justUTF8Length(ofUTF16 p: UnsafePointer<UInt16>, count: Int) -> Int {
    let end = p + count
    var q = p, n = 0
    while q < end {
        let (cp, l) = justUTF16Decode(q, end)
        n &+= justUTF8Length(cp); q += l
    }
    return n
}

/// Transcode UTF-16 to UTF-8 into `out` (capacity >= justUTF8Length(ofUTF16:)). Returns bytes written.
nonisolated func justUTF16ToUTF8(_ p: UnsafePointer<UInt16>, count: Int, _ out: UnsafeMutablePointer<UInt8>) -> Int {
    let end = p + count
    var q = p, o = out
    while q < end {
        let (cp, l) = justUTF16Decode(q, end)
        o += justUTF8Encode(cp, o); q += l
    }
    return o - out
}

/// UTF-16 unit count for a UTF-8 buffer (malformed bytes count as one U+FFFD each).
nonisolated func justUTF16Length(ofUTF8 p: UnsafePointer<UInt8>, count: Int) -> Int {
    let end = p + count
    var q = p, n = 0
    while q < end {
        let (cp, l) = justUTF8Decode(q, end)
        n &+= cp >= 0x10000 ? 2 : 1; q += l
    }
    return n
}

/// Transcode UTF-8 to UTF-16 into `out` (capacity >= justUTF16Length(ofUTF8:)). Returns units written.
nonisolated func justUTF8ToUTF16(_ p: UnsafePointer<UInt8>, count: Int, _ out: UnsafeMutablePointer<UInt16>) -> Int {
    let end = p + count
    var q = p, o = out
    while q < end {
        let (cp, l) = justUTF8Decode(q, end)
        o += justUTF16Encode(cp, o); q += l
    }
    return o - out
}

// MARK: - ASCII / hex

@inline(__always) nonisolated func justFromHex(_ c: UInt8) -> Int {
    if c &- 0x30 < 10 { return Int(c &- 0x30) }
    let l = c | 0x20
    if l &- 0x61 < 6 { return Int(l &- 0x61) + 10 }
    return -1
}
@inline(__always) nonisolated func justIsDigit(_ c: UInt8) -> Bool { c &- 0x30 < 10 }
@inline(__always) nonisolated func justIsXDigit(_ c: UInt8) -> Bool { justFromHex(c) >= 0 }
@inline(__always) nonisolated func justIsAlpha(_ c: UInt8) -> Bool { (c | 0x20) &- 0x61 < 26 }
@inline(__always) nonisolated func justIsAlnum(_ c: UInt8) -> Bool { justIsAlpha(c) || justIsDigit(c) }
@inline(__always) nonisolated func justASCIIUpper(_ c: UInt8) -> UInt8 { c &- 0x61 < 26 ? c &- 32 : c }
@inline(__always) nonisolated func justASCIILower(_ c: UInt8) -> UInt8 { c &- 0x41 < 26 ? c &+ 32 : c }

// MARK: - Integer to ASCII

/// Largest buffer any justU64toa / justI64toa call needs (radix 2: 64 digits + sign).
nonisolated let justIntToASCIIMax = 65

/// Write `v` in `radix` (2...36, else treated as 10) into `out` (>= justIntToASCIIMax bytes). Returns length.
nonisolated func justU64toa(_ v: UInt64, radix: Int = 10, _ out: UnsafeMutablePointer<UInt8>) -> Int {
    let r = UInt64(radix >= 2 && radix <= 36 ? radix : 10)
    if v < r { out[0] = justDigit(Int(v)); return 1 }
    var tmp: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0, 0, 0)
    return withUnsafeMutableBytes(of: &tmp) { raw in
        let t = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
        var i = 0, n = v
        while n != 0 { t[i] = justDigit(Int(n % r)); n /= r; i += 1 }
        var j = 0
        while i > 0 { i -= 1; out[j] = t[i]; j += 1 }
        return j
    }
}

nonisolated func justI64toa(_ v: Int64, radix: Int = 10, _ out: UnsafeMutablePointer<UInt8>) -> Int {
    if v >= 0 { return justU64toa(UInt64(v), radix: radix, out) }
    out[0] = 0x2D
    return 1 + justU64toa(v.magnitude, radix: radix, out + 1)
}

@inline(__always) nonisolated private func justDigit(_ d: Int) -> UInt8 { UInt8(truncatingIfNeeded: d < 10 ? 0x30 + d : 0x57 + d) }

// MARK: - Integer scanning

/// Scan an unsigned integer in `radix` (2...36) from [p, end). Stops at the first non-digit.
/// Returns (value, digits consumed, overflowed). On overflow the value is saturated to UInt64.max and scanning
/// still consumes all digits.
nonisolated func justScanUInt(_ p: UnsafePointer<UInt8>, _ end: UnsafePointer<UInt8>, radix: Int = 10)
    -> (value: UInt64, count: Int, overflow: Bool) {
    let r = UInt64(radix)
    var q = p, v: UInt64 = 0, ovf = false
    while q < end {
        let d = justFromAlnum(q.pointee)
        if d < 0 || d >= radix { break }
        if !ovf {
            let (m, o1) = v.multipliedReportingOverflow(by: r)
            let (a, o2) = m.addingReportingOverflow(UInt64(d))
            if o1 || o2 { ovf = true; v = UInt64.max } else { v = a }
        }
        q += 1
    }
    return (v, q - p, ovf)
}

@inline(__always) nonisolated private func justFromAlnum(_ c: UInt8) -> Int {
    if c &- 0x30 < 10 { return Int(c &- 0x30) }
    let l = c | 0x20
    return l &- 0x61 < 26 ? Int(l &- 0x61) + 10 : -1
}

// MARK: - Little-endian unaligned access

@inline(__always) nonisolated func justGetLE16(_ p: UnsafeRawPointer) -> UInt16 { UInt16(littleEndian: p.loadUnaligned(as: UInt16.self)) }
@inline(__always) nonisolated func justGetLE32(_ p: UnsafeRawPointer) -> UInt32 { UInt32(littleEndian: p.loadUnaligned(as: UInt32.self)) }
@inline(__always) nonisolated func justGetLE64(_ p: UnsafeRawPointer) -> UInt64 { UInt64(littleEndian: p.loadUnaligned(as: UInt64.self)) }
@inline(__always) nonisolated func justPutLE16(_ p: UnsafeMutableRawPointer, _ v: UInt16) { p.storeBytes(of: v.littleEndian, as: UInt16.self) }
@inline(__always) nonisolated func justPutLE32(_ p: UnsafeMutableRawPointer, _ v: UInt32) { p.storeBytes(of: v.littleEndian, as: UInt32.self) }
@inline(__always) nonisolated func justPutLE64(_ p: UnsafeMutableRawPointer, _ v: UInt64) { p.storeBytes(of: v.littleEndian, as: UInt64.self) }
