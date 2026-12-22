// LexStrings.swift — PARSE-02: string literals, template parts and regular-expression literals
// (JeffJSTokenizer.parseString / parseTemplatePart / parseRegexp, JSC texts).
//
// A literal without escapes is its own source span (`.sourceASCII` / `.sourceUTF8`, no copy). Otherwise the cooked
// value is UTF-16 code units appended to `arena.units` (`.units16`); lone surrogates from `\uD800` stay single
// units (D33). Template parts with an invalid escape get `lit = .none`, `JTF.invalidEscape` and `aux` = the
// escape's offset: the parser reports `templateEscapeError` for an untagged template, a tagged one gets undefined.
// The regular expression body is only delimited here; the pattern is validated by the RegExp compiler.

nonisolated extension JustLexer {

    // MARK: Strings

    /// A string literal whose opening quote is at `p`.
    func scanString(_ p: Int, quote: UInt8) throws(JustParseError) {
        let s = src, n = count
        token.type = JT.string
        var nonASCII = false
        var q = runEnd(p + 1, quote, 0x5C, 0x0A, 0x0D, &nonASCII)
        if q < n && s[q] == quote {
            token.lit = JustLit(start: UInt32(p + 1), count: UInt32(q - p - 1), kind: nonASCII ? .sourceUTF8 : .sourceASCII)
            token.end = UInt32(q + 1); pos = q + 1
            return
        }
        if q >= n || s[q] != 0x5C { throw error("Unexpected EOF", at: p) }
        let base = arena.units.count
        appendSource(p + 1, q)
        while true {
            if q >= n { throw error("Unexpected EOF", at: p) }
            let c = s[q]
            if c == quote { q += 1; break }
            if c == 0x0A || c == 0x0D { throw error("Unexpected EOF", at: p) }
            if c == 0x5C {
                q = try escape(q, template: false).next
            } else if c < 0x80 {
                arena.units.append(UInt16(c)); q += 1
            } else {
                let (cp, len) = decode(q)
                appendCodePoint(cp); q += len
            }
        }
        token.flags |= JTF.hasEscape
        token.lit = JustLit(start: UInt32(base), count: UInt32(arena.units.count - base), kind: .units16)
        token.end = UInt32(q); pos = q
    }

    /// The escape sequence whose `\` is at `q`: appends its cooked units; returns the offset after it and false
    /// for an escape a template cannot cook (strings throw instead). JSC texts.
    func escape(_ q: Int, template: Bool) throws(JustParseError) -> (next: Int, ok: Bool) {
        let s = src, n = count, cls = self.cls
        if q + 1 >= n { throw error("Unterminated string constant", at: Int(token.start)) }
        let e = s[q + 1]
        var r = q + 2
        switch e {
        case 0x6E: arena.units.append(0x0A)
        case 0x74: arena.units.append(0x09)
        case 0x72: arena.units.append(0x0D)
        case 0x62: arena.units.append(0x08)
        case 0x66: arena.units.append(0x0C)
        case 0x76: arena.units.append(0x0B)
        case 0x30...0x39:
            if e == 0x30 && !(r < n && cls[Int(s[r])] & JLC.digit != 0) { arena.units.append(0); break }
            if template { return (r, false) }
            if strict { throw error("The only valid numeric escape in strict mode is '\\0'", at: q) }
            token.flags |= JTF.legacyOctal
            if e >= 0x38 { arena.units.append(UInt16(e)); break }
            var v = UInt16(e - 0x30)
            if r < n && s[r] >= 0x30 && s[r] <= 0x37 {
                v = v * 8 + UInt16(s[r] - 0x30); r += 1
                if e <= 0x33 && r < n && s[r] >= 0x30 && s[r] <= 0x37 { v = v * 8 + UInt16(s[r] - 0x30); r += 1 }
            }
            arena.units.append(v)
        case 0x78:
            if r + 1 < n && cls[Int(s[r])] & JLC.hex != 0 && cls[Int(s[r + 1])] & JLC.hex != 0 {
                arena.units.append(UInt16(JustLexer.hexValue(s[r]) << 4 | JustLexer.hexValue(s[r + 1])))
                r += 2
            } else {
                if template { return (r, false) }
                throw error("\\x can only be followed by a hex character sequence", at: q)
            }
        case 0x75:
            var v: UInt32 = 0
            var ok = true
            if r < n && s[r] == 0x7B {
                r += 1
                var digits = 0
                while r < n && cls[Int(s[r])] & JLC.hex != 0 {
                    v = v &* 16 &+ JustLexer.hexValue(s[r])
                    if v > 0x10FFFF { v = 0x110000 }
                    digits += 1; r += 1
                }
                if digits == 0 || v > 0x10FFFF || r >= n || s[r] != 0x7D { ok = false } else { r += 1 }
            } else {
                for _ in 0..<4 {
                    if r >= n || cls[Int(s[r])] & JLC.hex == 0 { ok = false; break }
                    v = v << 4 | JustLexer.hexValue(s[r]); r += 1
                }
            }
            if !ok {
                if template { return (r, false) }
                throw error("\\u can only be followed by a Unicode character sequence", at: q)
            }
            appendCodePoint(v)
        case 0x0A:
            break                                                   // line continuation
        case 0x0D:
            if r < n && s[r] == 0x0A { r += 1 }
        default:
            if e < 0x80 { arena.units.append(UInt16(e)); break }
            let (cp, len) = decode(q + 1)
            r = q + 1 + len
            if cp != 0x2028 && cp != 0x2029 { appendCodePoint(cp) }  // LS / PS: line continuation
        }
        return (r, true)
    }

    /// Source bytes `[a, b)` (UTF-8) appended to the arena as UTF-16 units.
    func appendSource(_ a: Int, _ b: Int) {
        let s = src
        var k = a
        while k < b {
            let c = s[k]
            if c < 0x80 { arena.units.append(UInt16(c)); k += 1; continue }
            let (cp, len) = decode(k)
            appendCodePoint(cp); k += len
        }
    }

    /// One code point as UTF-16 (a surrogate code point is one unit).
    @inline(__always) func appendCodePoint(_ cp: UInt32) {
        if cp < 0x10000 { arena.units.append(UInt16(cp)); return }
        let v = cp - 0x10000
        arena.units.append(UInt16(0xD800 + (v >> 10)))
        arena.units.append(UInt16(0xDC00 + (v & 0x3FF)))
    }

    // MARK: Templates

    /// A template part starting at `p` (after the backtick or the `}`); `token.start` is the delimiter.
    func scanTemplate(_ p: Int) throws(JustParseError) {
        let s = src, n = count
        token.type = JT.template
        var q = p
        var nonASCII = false
        while true {
            q = runEnd(q, 0x60, 0x5C, 0x0D, 0x24, &nonASCII)
            if q < n && s[q] == 0x24 && !(q + 1 < n && s[q + 1] == 0x7B) { q += 1; continue }   // a lone `$`
            break
        }
        if q >= n { throw error("Unexpected EOF", at: Int(token.start)) }
        if s[q] == 0x60 || s[q] == 0x24 {
            token.lit = JustLit(start: UInt32(p), count: UInt32(q - p), kind: nonASCII ? .sourceUTF8 : .sourceASCII)
            finishTemplate(q)
            return
        }
        let base = arena.units.count
        appendSource(p, q)
        var invalidAt = -1
        while true {
            if q >= n { throw error("Unexpected EOF", at: Int(token.start)) }
            let c = s[q]
            if c == 0x60 || (c == 0x24 && q + 1 < n && s[q + 1] == 0x7B) { break }
            if c == 0x5C {
                let (r, ok) = try escape(q, template: true)
                if !ok && invalidAt < 0 { invalidAt = q }
                q = r
            } else if c == 0x0D {
                arena.units.append(0x0A)
                q += 1
                if q < n && s[q] == 0x0A { q += 1 }
            } else if c < 0x80 {
                arena.units.append(UInt16(c)); q += 1
            } else {
                let (cp, len) = decode(q)
                appendCodePoint(cp); q += len
            }
        }
        token.flags |= JTF.hasEscape
        if invalidAt >= 0 {
            arena.units.truncate(to: base)
            token.lit = .none
            token.flags |= JTF.invalidEscape
            token.aux = UInt32(invalidAt)
        } else {
            token.lit = JustLit(start: UInt32(base), count: UInt32(arena.units.count - base), kind: .units16)
        }
        finishTemplate(q)
    }

    /// `q` is the closing backtick or the `$` of `${`.
    @inline(__always) func finishTemplate(_ q: Int) {
        if src[q] == 0x60 {
            token.flags |= JTF.templateTail
            token.end = UInt32(q + 1); pos = q + 1
        } else {
            token.end = UInt32(q + 2); pos = q + 2
        }
    }

    // MARK: Regular expressions

    /// A RegularExpressionLiteral whose `/` is at `p`: body `[p+1, aux)`, flags `[aux+1, end)`.
    func scanRegExp(_ p: Int) throws(JustParseError) {
        let s = src, n = count, cls = self.cls
        token.type = JT.regexp
        token.start = UInt32(p)
        var q = p + 1
        var inClass = false
        while true {
            if q >= n { throw unterminatedRegExp(p, q) }
            let c = s[q]
            if c == 0x0A || c == 0x0D { throw unterminatedRegExp(p, q) }
            if c >= 0x80 {
                let (cp, len) = decode(q)
                if cp == 0x2028 || cp == 0x2029 { throw unterminatedRegExp(p, q) }
                q += len
                continue
            }
            if c == 0x5C {
                q += 1
                if q >= n { throw unterminatedRegExp(p, q) }
                let c2 = s[q]
                if c2 == 0x0A || c2 == 0x0D { throw unterminatedRegExp(p, q) }
                if c2 < 0x80 { q += 1; continue }
                let (cp, len) = decode(q)
                if cp == 0x2028 || cp == 0x2029 { throw unterminatedRegExp(p, q) }
                q += len
                continue
            }
            if c == 0x2F && !inClass { break }
            if c == 0x5B { inClass = true } else if c == 0x5D { inClass = false }
            q += 1
        }
        token.aux = UInt32(q)
        q += 1
        while q < n {
            let c = s[q]
            if c < 0x80 {
                if cls[Int(c)] & JLC.idPart == 0 { break }
                q += 1
                continue
            }
            let (cp, len) = decode(q)
            if !JustUnicode.isIdentifierPart(cp) { break }
            q += len
        }
        token.end = UInt32(q); pos = q
    }

    @inline(never)
    func unterminatedRegExp(_ p: Int, _ q: Int) -> JustParseError {
        error("Unterminated regular expression literal '\(slice(p, q))'", at: p)
    }
}
