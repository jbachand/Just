// UnicodeCase.swift
// Just: case mapping and case folding over the generated tables (D72, MISC-05).
//   - simple mappings (UnicodeData) and simple case folding (CaseFolding C+S) for RegExp /iu
//   - full unconditional mappings (SpecialCasing) and full folding (F)
//   - String.prototype.toLowerCase / toUpperCase over UTF-16 with Final_Sigma
//   - the legacy (non-unicode) /i Canonicalize of ES §22.2.2.7.3
// Language-sensitive mappings (tr, az, lt) are the Intl host's job (D61); only the root locale lives here.

/// A full case mapping: one to three code points.
nonisolated struct JustCaseMapping {
    var c0: UInt32
    var c1: UInt32 = 0
    var c2: UInt32 = 0
    var count: Int = 1
}

nonisolated extension JustUnicode {
    @inline(__always) static func simpleLower(_ c: UInt32) -> UInt32 {
        if c < 128 { return c &- 65 < 26 ? c | 0x20 : c }
        return justApplyRuns(justUCD.lowerRuns, justUCD.lowerCount, c)
    }

    @inline(__always) static func simpleUpper(_ c: UInt32) -> UInt32 {
        if c < 128 { return c &- 97 < 26 ? c & ~0x20 : c }
        return justApplyRuns(justUCD.upperRuns, justUCD.upperCount, c)
    }

    /// Simple case folding (scf): what RegExp `/iu` and `/iv` Canonicalize use.
    @inline(__always) static func simpleFold(_ c: UInt32) -> UInt32 {
        if c < 128 { return c &- 65 < 26 ? c | 0x20 : c }
        return justApplyRuns(justUCD.foldRuns, justUCD.foldCount, c)
    }

    private static func mapping(_ idx: UnsafePointer<UInt32>, _ n: Int, _ pool: UnsafePointer<UInt32>, _ c: UInt32,
                                simple: UInt32) -> JustCaseMapping {
        if let (off, len) = justFindMulti(idx, n, c) {
            return JustCaseMapping(c0: pool[off], c1: len > 1 ? pool[off + 1] : 0, c2: len > 2 ? pool[off + 2] : 0, count: len)
        }
        return JustCaseMapping(c0: simple)
    }

    static func fullLower(_ c: UInt32) -> JustCaseMapping {
        let t = justUCD
        return mapping(t.fullLowerIdx, t.fullLowerCount, t.fullLowerPool, c, simple: simpleLower(c))
    }

    static func fullUpper(_ c: UInt32) -> JustCaseMapping {
        let t = justUCD
        return mapping(t.fullUpperIdx, t.fullUpperCount, t.fullUpperPool, c, simple: simpleUpper(c))
    }

    static func fullFold(_ c: UInt32) -> JustCaseMapping {
        let t = justUCD
        return mapping(t.fullFoldIdx, t.fullFoldCount, t.fullFoldPool, c, simple: simpleFold(c))
    }

    /// RegExp Canonicalize(ch) without the `u`/`v` flags (ES §22.2.2.7.3): toUppercase, kept only when it is a
    /// single code unit and does not map non-ASCII to ASCII.
    @inline(__always) static func canonicalizeLegacy(_ ch: UInt16) -> UInt16 {
        let c = UInt32(ch)
        if c < 128 { return c &- 97 < 26 ? ch & ~0x20 : ch }
        if c >= 0xD800 && c < 0xE000 { return ch }
        let m = fullUpper(c)
        if m.count != 1 || m.c0 > 0xFFFF { return ch }
        if m.c0 < 128 { return ch }
        return UInt16(m.c0)
    }

    /// RegExp Canonicalize(ch) with `u`/`v` and `i`: simple case folding.
    @inline(__always) static func canonicalizeUnicode(_ c: UInt32) -> UInt32 { simpleFold(c) }

    // MARK: Final_Sigma (Unicode §3.13 Table 3-17)

    /// Case_Ignorable code points skipped while looking for the Cased letter around a sigma.
    @inline(__always) private static func isCased(_ c: UInt32) -> Bool { hasProperty(c, .cased) }
    @inline(__always) private static func isCaseIgnorable(_ c: UInt32) -> Bool { hasProperty(c, .caseIgnorable) }

    /// At `src[i]` (a U+03A3): preceded by a cased letter (skipping case-ignorables) and not followed by one.
    private static func isFinalSigma(_ src: UnsafeBufferPointer<UInt16>, _ i: Int, _ next: Int) -> Bool {
        var j = i
        var sawCased = false
        while j > 0 {
            var c = UInt32(src[j - 1]); var w = 1
            if c >= 0xDC00 && c < 0xE000 && j >= 2 && src[j - 2] >= 0xD800 && src[j - 2] < 0xDC00 {
                c = 0x10000 + ((UInt32(src[j - 2]) - 0xD800) << 10) + (c - 0xDC00); w = 2
            }
            if isCaseIgnorable(c) { j -= w; continue }
            sawCased = isCased(c)
            break
        }
        if !sawCased { return false }
        var k = next
        while k < src.count {
            var c = UInt32(src[k]); var w = 1
            if c >= 0xD800 && c < 0xDC00 && k + 1 < src.count && src[k + 1] >= 0xDC00 && src[k + 1] < 0xE000 {
                c = 0x10000 + ((c - 0xD800) << 10) + (UInt32(src[k + 1]) - 0xDC00); w = 2
            }
            if isCaseIgnorable(c) { k += w; continue }
            return !isCased(c)
        }
        return true
    }

    @inline(__always) static func appendCP(_ c: UInt32, _ out: inout [UInt16]) {
        if c < 0x10000 { out.append(UInt16(truncatingIfNeeded: c)) }
        else {
            let v = c - 0x10000
            out.append(UInt16(truncatingIfNeeded: 0xD800 + (v >> 10))); out.append(UInt16(truncatingIfNeeded: 0xDC00 + (v & 0x3FF)))
        }
    }

    /// String.prototype.toLowerCase over UTF-16 (full mapping, Final_Sigma). Lone surrogates pass through.
    static func toLowerCase(_ src: UnsafeBufferPointer<UInt16>, into out: inout [UInt16]) {
        out.reserveCapacity(out.count + src.count)
        var i = 0
        while i < src.count {
            var c = UInt32(src[i]); var w = 1
            if c < 128 { out.append(c &- 65 < 26 ? UInt16(c | 0x20) : UInt16(c)); i += 1; continue }
            if c >= 0xD800 && c < 0xDC00 && i + 1 < src.count && src[i + 1] >= 0xDC00 && src[i + 1] < 0xE000 {
                c = 0x10000 + ((c - 0xD800) << 10) + (UInt32(src[i + 1]) - 0xDC00); w = 2
            }
            if c == 0x3A3 {
                appendCP(isFinalSigma(src, i, i + w) ? 0x3C2 : 0x3C3, &out)
            } else {
                let m = fullLower(c)
                appendCP(m.c0, &out)
                if m.count > 1 { appendCP(m.c1, &out) }
                if m.count > 2 { appendCP(m.c2, &out) }
            }
            i += w
        }
    }

    /// String.prototype.toUpperCase over UTF-16 (full mapping). Lone surrogates pass through.
    static func toUpperCase(_ src: UnsafeBufferPointer<UInt16>, into out: inout [UInt16]) {
        out.reserveCapacity(out.count + src.count)
        var i = 0
        while i < src.count {
            var c = UInt32(src[i]); var w = 1
            if c < 128 { out.append(c &- 97 < 26 ? UInt16(c & ~0x20) : UInt16(c)); i += 1; continue }
            if c >= 0xD800 && c < 0xDC00 && i + 1 < src.count && src[i + 1] >= 0xDC00 && src[i + 1] < 0xE000 {
                c = 0x10000 + ((c - 0xD800) << 10) + (UInt32(src[i + 1]) - 0xDC00); w = 2
            }
            let m = fullUpper(c)
            appendCP(m.c0, &out)
            if m.count > 1 { appendCP(m.c1, &out) }
            if m.count > 2 { appendCP(m.c2, &out) }
            i += w
        }
    }
}
