// StringRegexSubst.swift — BLT-20 (shared with BLT-31): GetSubstitution (ES 22.1.3.19.1, the ES2023 template walk)
// and AdvanceStringIndex (ES 22.2.7.3). Logic ported from JeffJSBuiltinString.swift 483–585; the template is read
// in place from the string cell and the result goes straight into the caller's JustStringBuilder (no [UInt16]).
//
// Callers describe the match without allocating: the matched units are a slice of some cell (the subject itself on
// the built-in exec paths), captures are appended by a closure, named captures resolved by another (nil closure =
// namedCaptures undefined, so "$<" stays literal).
//   "$$" -> "$"   "$&" -> matched   "$`" -> str[0, position)   "$'" -> str[min(position + matchLength, len), len)
//   "$n" / "$nn" (1 <= n <= m; a two-digit index above m falls back to one digit; "$0" / "$00" stay literal)
//   "$<name>" -> ToString(Get(namedCaptures, name)) ("" when undefined); "$<" without ">" stays literal.

import Foundation

/// AdvanceStringIndex(S, index, unicode): index + 2 over a surrogate pair when `unicode`, else index + 1.
@inline(__always) nonisolated func justAdvanceStringIndex(_ u: JustCodeUnits, _ index: Int64, unicode: Bool) -> Int64 {
    if !unicode || index + 1 >= Int64(u.count) { return index + 1 }
    let i = Int(index)
    if u[i] & 0xFC00 == 0xD800 && u[i + 1] & 0xFC00 == 0xDC00 { return index + 2 }
    return index + 1
}

/// Appends units [start, end) of `u` to `b`.
@inline(__always) nonisolated func justAppendUnits(_ b: inout JustStringBuilder, _ u: JustCodeUnits, _ start: Int, _ end: Int) {
    if end <= start { return }
    if let l = u.latin1 { b.append(latin1: l + start, end - start) } else { b.append(utf16: u.utf16.unsafelyUnwrapped + start, end - start) }
}

/// The template has no "$": GetSubstitution is the template itself.
@inline(__always) nonisolated func justTemplateIsPlain(_ t: JustCodeUnits) -> Bool {
    if let l = t.latin1 { return memchr(l, 0x24, t.count) == nil }
    let w = t.utf16.unsafelyUnwrapped
    for i in 0..<t.count where w[i] == 0x24 { return false }
    return true
}

/// GetSubstitution(matched, str, position, captures, namedCaptures, template) appended to `b`.
///   matched      units [mStart, mStart + mLen) of `mu`
///   str          the subject's units; `position` already clamped to [0, len(str)]
///   m            number of captures; `capture(n, &b)` appends capture n (1...m, "" when undefined)
///   named        nil = namedCaptures undefined; else appends ToString(Get(namedCaptures, name)) for the name units
///                [s, e) of the template and returns false on an exception
/// false = exception (pending; `b` left for the caller to discard).
nonisolated func justGetSubstitution(_ b: inout JustStringBuilder, template t: JustCodeUnits,
                                     matched mu: JustCodeUnits, _ mStart: Int, _ mLen: Int,
                                     str: JustCodeUnits, position: Int, m: Int,
                                     capture: (Int, inout JustStringBuilder) -> Void,
                                     named: ((Int, Int, inout JustStringBuilder) -> Bool)?) -> Bool {
    let n = t.count
    var i = 0
    var lit = 0                                   // start of the pending literal run
    while i < n {
        if t[i] != 0x24 || i + 1 >= n { i += 1; continue }
        let c = t[i + 1]
        var consumed = 0                         // template units the reference takes (0 = not a reference)
        switch c {
        case 0x24:                               // $$
            justAppendUnits(&b, t, lit, i + 1); consumed = 2; lit = i + 2; i += 2; continue
        case 0x26:                               // $&
            justAppendUnits(&b, t, lit, i); justAppendUnits(&b, mu, mStart, mStart + mLen); consumed = 2
        case 0x60:                               // $`
            justAppendUnits(&b, t, lit, i); justAppendUnits(&b, str, 0, position); consumed = 2
        case 0x27:                               // $'
            justAppendUnits(&b, t, lit, i)
            let tail = min(position + mLen, str.count)
            justAppendUnits(&b, str, tail, str.count); consumed = 2
        case 0x30...0x39:
            var digits = 1
            var index = Int(c - 0x30)
            if i + 2 < n, t[i + 2] >= 0x30, t[i + 2] <= 0x39 {
                let two = index * 10 + Int(t[i + 2] - 0x30)
                if two <= m { digits = 2; index = two }
            }
            if index >= 1 && index <= m {
                justAppendUnits(&b, t, lit, i)
                capture(index, &b)
                consumed = 1 + digits
            }                                    // else a literal reference: its units are copied as they stand
        case 0x3C:                               // $<
            guard let named else { break }
            var gt = i + 2
            while gt < n && t[gt] != 0x3E { gt += 1 }
            if gt >= n { break }
            justAppendUnits(&b, t, lit, i)
            if !named(i + 2, gt, &b) { return false }
            consumed = gt + 1 - i
        default: break
        }
        if consumed == 0 { i += 1; continue }
        i += consumed
        lit = i
    }
    justAppendUnits(&b, t, lit, n)
    return true
}
