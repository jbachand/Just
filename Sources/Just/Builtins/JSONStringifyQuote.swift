// JSONStringifyQuote.swift — BLT-24: QuoteJSONString (ES §25.5.2.3) over raw code-unit pointers.
// Latin-1 input is scanned eight bytes at a time (one SWAR test for "< 0x20, '\"' or '\\'"); UTF-16 input per unit with
// surrogate pairing. Safe runs are appended in bulk, escapes one by one. Output goes straight into a JustStringBuilder.
// Escapes follow the spec and jsc: \b \t \n \f \r \" \\, other controls and lone surrogates as lowercase \uXXXX.

import Foundation

nonisolated private let justJSONHex: StaticString = "0123456789abcdef"

/// `\uXXXX` for `u`.
@inline(never) nonisolated private func justJSONAppendU(_ out: inout JustStringBuilder, _ u: UInt16) {
    var b: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0x5C, 0x75, 0, 0, 0, 0)
    justJSONHex.withUTF8Buffer { hex in
        b.2 = hex[Int(u >> 12) & 15]; b.3 = hex[Int(u >> 8) & 15]; b.4 = hex[Int(u >> 4) & 15]; b.5 = hex[Int(u) & 15]
    }
    withUnsafeBytes(of: &b) { out.append(latin1: $0.bindMemory(to: UInt8.self).baseAddress!, 6) }
}

/// The escape of one unit that is not safe (control, quote, backslash, lone surrogate).
@inline(never) nonisolated private func justJSONEscape(_ out: inout JustStringBuilder, _ u: UInt16) {
    var two: (UInt8, UInt8) = (0x5C, 0)
    switch u {
    case 0x08: two.1 = 0x62
    case 0x09: two.1 = 0x74
    case 0x0A: two.1 = 0x6E
    case 0x0C: two.1 = 0x66
    case 0x0D: two.1 = 0x72
    case 0x22: two.1 = 0x22
    case 0x5C: two.1 = 0x5C
    default: justJSONAppendU(&out, u); return
    }
    withUnsafeBytes(of: &two) { out.append(latin1: $0.bindMemory(to: UInt8.self).baseAddress!, 2) }
}

/// Does any byte of `w` need an escape: < 0x20, 0x22 or 0x5C? (exact "has zero byte" / "has less" bit tricks)
@inline(__always) nonisolated func justJSONWordNeedsEscape(_ w: UInt64) -> Bool {
    let lo: UInt64 = 0x0101_0101_0101_0101, hi: UInt64 = 0x8080_8080_8080_8080
    let lt = (w &- lo &* 0x20) & ~w & hi                    // a byte < 0x20
    let q = w ^ (lo &* 0x22), bs = w ^ (lo &* 0x5C)
    let eq = ((q &- lo) & ~q & hi) | ((bs &- lo) & ~bs & hi)
    return (lt | eq) != 0
}

/// Appends `"` + the escaped units + `"`.
nonisolated func justJSONQuote(_ out: inout JustStringBuilder, _ u: JustCodeUnits) {
    if let p = u.latin1, out.appendJSONQuotedLatin1(p, u.count) { return }
    out.append(unit: 0x22)
    let n = u.count
    if let p = u.latin1 {
        var i = 0, run = 0
        while i < n {
            if i &+ 8 <= n {
                let w = UnsafeRawPointer(p + i).loadUnaligned(as: UInt64.self)
                if !justJSONWordNeedsEscape(w) { i &+= 8; continue }
            }
            let c = p[i]
            if c >= 0x20 && c != 0x22 && c != 0x5C { i &+= 1; continue }
            if i > run { out.append(latin1: p + run, i - run) }
            justJSONEscape(&out, UInt16(c))
            i &+= 1; run = i
        }
        if n > run { out.append(latin1: p + run, n - run) }
    } else if let p = u.utf16 {
        var i = 0, run = 0
        while i < n {
            let c = p[i]
            if c >= 0x20 && c != 0x22 && c != 0x5C && (c < 0xD800 || c > 0xDFFF) { i &+= 1; continue }
            if c >= 0xD800 && c <= 0xDBFF && i &+ 1 < n && p[i &+ 1] >= 0xDC00 && p[i &+ 1] <= 0xDFFF { i &+= 2; continue }
            if i > run { out.append(utf16: p + run, i - run) }
            justJSONEscape(&out, c)
            i &+= 1; run = i
        }
        if n > run { out.append(utf16: p + run, n - run) }
    }
    out.append(unit: 0x22)
}
