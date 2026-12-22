// LexerTrivia.swift — PARSE-01: whitespace, line terminators, comments, Annex B HTML-like comments, hashbang,
// UTF-8 decoding and the "Invalid character" errors (JeffJSTokenizer.skipWhitespaceAndComments / skipLineComment /
// skipBlockComment, JSC texts).

nonisolated extension JustLexer {

    /// One trivia item at `p` (VT FF CR, a comment, `<!--`, `-->`, `#!`, non-ASCII space): returns the offset after it, or `p` when `p` starts a
    /// token. Sets `JTF.newlineBefore` in `nl` for a line terminator (also inside a block comment).
    func skipTrivia(_ p: Int, _ nl: inout UInt16) throws(JustParseError) -> Int {
        let s = src, n = count
        let c = s[p]
        switch c {
        case 0x0B, 0x0C:
            return p + 1
        case 0x0D:
            nl = JTF.newlineBefore
            return p + 1 < n && s[p + 1] == 0x0A ? p + 2 : p + 1
        case 0x2F:                                              // // or /*
            guard p + 1 < n else { return p }
            let c1 = s[p + 1]
            if c1 == 0x2F { return lineCommentEnd(p + 2) }
            if c1 == 0x2A { return try blockCommentEnd(p, &nl) }
            return p
        case 0x3C:                                              // <!--
            if htmlComments && p + 3 < n && s[p + 1] == 0x21 && s[p + 2] == 0x2D && s[p + 3] == 0x2D {
                return lineCommentEnd(p + 4)
            }
            return p
        case 0x2D:                                              // --> at the start of a line (or of the input)
            if htmlComments && (nl != 0 || !started) && p + 2 < n && s[p + 1] == 0x2D && s[p + 2] == 0x3E {
                return lineCommentEnd(p + 3)
            }
            return p
        case 0x23:                                              // #! at offset 0 only
            if p == 0 && n > 1 && s[1] == 0x21 { return lineCommentEnd(2) }
            return p
        default:
            if c < 0x80 { return p }
            // Non-ASCII: NBSP, ZWNBSP, Zs, LS, PS.
            if c == 0xC2 && p + 1 < n && s[p + 1] == 0xA0 { return p + 2 }
            if c == 0xE2 && p + 2 < n && s[p + 1] == 0x80 && (s[p + 2] == 0xA8 || s[p + 2] == 0xA9) {
                nl = JTF.newlineBefore
                return p + 3
            }
            if c == 0xEF && p + 2 < n && s[p + 1] == 0xBB && s[p + 2] == 0xBF { return p + 3 }
            let (cp, len) = decode(p)
            if cp > 0x7F && cp != 0xFEFF && cp != 0xA0 && JustUnicode.isWhiteSpace(cp) { return p + len }
            return p
        }
    }

    /// The offset of the line terminator ending a single-line comment whose text starts at `p` (or EOF).
    func lineCommentEnd(_ p: Int) -> Int {
        let s = src, n = count
        var q = p
        var nonASCII = false
        while true {
            q = runEnd(q, 0x0A, 0x0D, 0xE2, 0xE2, &nonASCII)
            if q >= n || s[q] != 0xE2 { return q }
            if q + 2 < n && s[q + 1] == 0x80 && (s[q + 2] == 0xA8 || s[q + 2] == 0xA9) { return q }
            q += 1
        }
    }

    /// The offset after the `*/` of the block comment starting at `p`.
    func blockCommentEnd(_ p: Int, _ nl: inout UInt16) throws(JustParseError) -> Int {
        let s = src, n = count
        var q = p + 2
        var nonASCII = false
        while true {
            q = runEnd(q, 0x2A, 0x0A, 0x0D, 0xE2, &nonASCII)
            if q >= n { break }
            let c = s[q]
            if c == 0x2A {
                if q + 1 < n && s[q + 1] == 0x2F { return q + 2 }
            } else if c == 0x0A || c == 0x0D {
                nl = JTF.newlineBefore
            } else if c == 0xE2 && q + 2 < n && s[q + 1] == 0x80 && (s[q + 2] == 0xA8 || s[q + 2] == 0xA9) {
                nl = JTF.newlineBefore
            }
            q += 1
        }
        throw error("Multiline comment was not closed properly", at: p)
    }

    // MARK: UTF-8

    /// The code point at `p` (a non-ASCII lead byte) and its byte length. Malformed input decodes as U+FFFD, 1 byte.
    @inline(__always)
    func decode(_ p: Int) -> (UInt32, Int) {
        let s = src, n = count
        let c = UInt32(s[p])
        if c < 0x80 { return (c, 1) }
        if c >= 0xC2 && c < 0xE0 && p + 1 < n {
            let c1 = UInt32(s[p + 1])
            if c1 & 0xC0 == 0x80 { return ((c & 0x1F) << 6 | (c1 & 0x3F), 2) }
        } else if c >= 0xE0 && c < 0xF0 && p + 2 < n {
            let c1 = UInt32(s[p + 1]), c2 = UInt32(s[p + 2])
            if c1 & 0xC0 == 0x80 && c2 & 0xC0 == 0x80 {
                let v = (c & 0x0F) << 12 | (c1 & 0x3F) << 6 | (c2 & 0x3F)
                if v >= 0x800 { return (v, 3) }     // WTF-8 surrogates (ED A0..BF) decode as themselves
            }
        } else if c >= 0xF0 && c < 0xF5 && p + 3 < n {
            let c1 = UInt32(s[p + 1]), c2 = UInt32(s[p + 2]), c3 = UInt32(s[p + 3])
            if c1 & 0xC0 == 0x80 && c2 & 0xC0 == 0x80 && c3 & 0xC0 == 0x80 {
                let v = (c & 0x07) << 18 | (c1 & 0x3F) << 12 | (c2 & 0x3F) << 6 | (c3 & 0x3F)
                if v >= 0x10000 && v <= 0x10FFFF { return (v, 4) }
            }
        }
        return (0xFFFD, 1)
    }

    // MARK: Invalid characters (JSC texts)

    /// The error for a character that starts no token: `Invalid character: '@'` for printable ASCII and NUL,
    /// `Invalid character '\u2190'` (first UTF-16 unit, 4 lowercase hex digits) for controls, DEL and non-ASCII.
    @inline(never)
    func invalidCharacter(_ p: Int) -> JustParseError {
        let c = src[p]
        if c == 0 { return error("Invalid character: '\\0'", at: p) }
        if c > 0x20 && c < 0x7F {
            return error("Invalid character: '\(String(UnicodeScalar(c)))'", at: p)
        }
        var cp = c < 0x80 ? UInt32(c) : decode(p).0
        if cp > 0xFFFF { cp = 0xD800 + ((cp - 0x10000) >> 10) }
        var hex = String(cp, radix: 16)
        while hex.count < 4 { hex = "0" + hex }
        return error("Invalid character '\\u\(hex)'", at: p)
    }
}
