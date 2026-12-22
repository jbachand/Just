// LexerIdent.swift — PARSE-01: identifiers, keywords, private names, `\u` escapes in names
// (JeffJSTokenizer.lexIdentifier / parseIdent / keywordToken, JSC error texts).
//
// Fast path: an ASCII run, then (names up to 8 bytes) one probe of the lexer's front cache, which remembers the
// token type (keyword or ident) and atom per name; a miss runs the keyword switch (length + bytes, words starting
// with a-z) or one probe of the per-compile identifier cache with the name's FNV-1a hash. Non-ASCII parts stay on the source-keyed path;
// an escape switches to decoding into `scratch` and interning the decoded name (uncached, rare).
// An escaped word is never a keyword token: it is `JT.ident` + `JTF.escaped` with `aux` = the keyword it spells.
// Private names (`#x`, `#\u{6F}`, `#℘`) intern with their '#'.

nonisolated extension JustLexer {

    /// A name starting with an ASCII IdentifierStart: keyword or identifier. Names of up to 8 bytes hit the
    /// lexer's front cache (`nameCache`, keyed by the masked 8-byte word: name bytes are never 0, so the word is
    /// the name); a miss classifies the name (keyword switch, else `JustParserAtoms.atom` with its FNV-1a hash).
    @inline(__always)
    func scanASCIIName(_ p: Int) throws(JustParseError) {
        let s = src, n = count
        let q = identRunEnd(p &+ 1)
        if q < n && (s[q] >= 0x80 || s[q] == 0x5C) {
            try identTail(atomStart: p, from: q, hash: JustLexer.fnv(s, p, q), isPrivate: false)
            return
        }
        let len = q &- p
        token.end = UInt32(truncatingIfNeeded: q)
        pos = q
        if len <= 8 && p &+ 8 <= n {
            let w = UnsafeRawPointer(s + p).loadUnaligned(as: UInt64.self) & (~UInt64(0) >> UInt64((8 &- len) &* 8))
            let e = nameCache + Int(truncatingIfNeeded: (w &* 0x9E37_79B9_7F4A_7C15) >> UInt64(64 - JustLexer.nameCacheBits)) &* 2
            if e[0] == w {
                let v = e[1]
                token.type = Int(truncatingIfNeeded: v >> 32)
                token.atom = JustAtom(truncatingIfNeeded: v)
                return
            }
            let (t, a) = classifyName(p, len)
            e[0] = w
            e[1] = UInt64(t) << 32 | UInt64(a)
            token.type = t; token.atom = a
            return
        }
        let (t, a) = classifyName(p, len)
        token.type = t; token.atom = a
    }

    /// Keyword token + atom, or `JT.ident` + the interned atom, of the ASCII name `src[p ..< p+len]`.
    @inline(never)
    func classifyName(_ p: Int, _ len: Int) -> (Int, JustAtom) {
        let s = src
        let c0 = s[p]
        if c0 >= 0x61 && c0 <= 0x7A && len >= 2 && len <= 10 && kwMask[Int(c0 - 0x61)] & (1 << UInt16(len)) != 0 {
            let k = JustLexer.keyword(s + p, len)
            if k != 0 { return (k, atoms.keyword(k)) }
        }
        return (JT.ident, atoms.atom(s, p, len, hash: JustLexer.fnv(s, p, p + len)))
    }

    /// FNV-1a of `s[a ..< b]` (`JustParserAtoms.hashSeed` / `hashStep`).
    @inline(__always) static func fnv(_ s: UnsafePointer<UInt8>, _ a: Int, _ b: Int) -> UInt32 {
        var h = JustParserAtoms.hashSeed
        var k = a
        while k < b { h = JustParserAtoms.hashStep(h, s[k]); k &+= 1 }
        return h
    }

    /// A non-ASCII byte that is not whitespace: an identifier start or an invalid character.
    func scanUnicodeName(_ p: Int) throws(JustParseError) {
        let (cp, _) = decode(p)
        guard JustUnicode.isIdentifierStart(cp) else { throw invalidCharacter(p) }
        try identTail(atomStart: p, from: p, hash: JustParserAtoms.hashSeed, isPrivate: false)
    }

    /// A `\` starting a name.
    func scanEscapedName(_ p: Int) throws(JustParseError) {
        try identTail(atomStart: p, from: p, hash: JustParserAtoms.hashSeed, isPrivate: false)
    }

    /// `#name`: a private name (the atom includes the '#').
    func scanPrivateName(_ p: Int) throws(JustParseError) {
        let s = src, n = count, cls = self.cls
        guard p + 1 < n else { throw invalidCharacter(p) }
        let c1 = s[p + 1]
        let h0 = JustParserAtoms.hashStep(JustParserAtoms.hashSeed, 0x23)
        if cls[Int(c1)] & JLC.idStart != 0 {
            var q = p + 1
            var h = h0
            while q < n {
                let c = s[q]
                if cls[Int(c)] & JLC.idPart == 0 { break }
                h = JustParserAtoms.hashStep(h, c)
                q &+= 1
            }
            if q < n && (s[q] >= 0x80 || s[q] == 0x5C) {
                try identTail(atomStart: p, from: q, hash: h, isPrivate: true)
                return
            }
            token.type = JT.privateName
            token.atom = atoms.atom(s, p, q - p, hash: h)
            token.end = UInt32(q)
            pos = q
            return
        }
        if c1 == 0x5C || (c1 >= 0x80 && JustUnicode.isIdentifierStart(decode(p + 1).0)) {
            try identTail(atomStart: p, from: p + 1, hash: h0, isPrivate: true)
            return
        }
        throw invalidCharacter(p)
    }

    /// The rest of a name from `q` (non-ASCII or `\` at `q`, or any IdentifierPart). The name's text starts at
    /// `atomStart` (the '#' of a private name); `h` is the hash of `src[atomStart ..< q]`.
    func identTail(atomStart: Int, from q0: Int, hash h0: UInt32, isPrivate: Bool) throws(JustParseError) {
        let s = src, n = count, cls = self.cls
        var q = q0
        var h = h0
        // Source-keyed part: ASCII and non-ASCII identifier characters, no escapes.
        while q < n {
            let c = s[q]
            if c < 0x80 {
                if cls[Int(c)] & JLC.idPart == 0 { break }
                h = JustParserAtoms.hashStep(h, c); q += 1
                continue
            }
            let (cp, len) = decode(q)
            if !JustUnicode.isIdentifierPart(cp) {
                if cp > 0xFFFF { throw error("Invalid unicode code point in identifier: '\(slice(atomStart, q))'", at: atomStart) }
                break
            }
            for k in 0..<len { h = JustParserAtoms.hashStep(h, s[q + k]) }
            q += len
        }
        if q >= n || s[q] != 0x5C {
            if !isPrivate && q == q0 {
                // An ASCII name ended by a non-ASCII non-IdentifierPart (NBSP, LS, PS, ...): may be a keyword.
                (token.type, token.atom) = classifyName(atomStart, q - atomStart)
                token.end = UInt32(q)
                pos = q
                return
            }
            token.type = isPrivate ? JT.privateName : JT.ident
            token.atom = atoms.atom(s, atomStart, q - atomStart, hash: h)
            token.end = UInt32(q)
            pos = q
            return
        }
        // Escaped: decode the whole name into scratch.
        var len = q - atomStart
        reserveScratch(len + 16)
        scratch.update(from: s + atomStart, count: len)
        let nameStart = isPrivate ? 1 : 0
        while q < n {
            let c = s[q]
            if c < 0x80 && c != 0x5C {
                if cls[Int(c)] & JLC.idPart == 0 { break }
                reserveScratch(len + 1)
                scratch[len] = c; len += 1; q += 1
                continue
            }
            var cp: UInt32
            var adv: Int
            if c == 0x5C {
                (cp, adv) = try identEscape(q, isStart: len == nameStart, textStart: atomStart)
            } else {
                (cp, adv) = decode(q)
                if !JustUnicode.isIdentifierPart(cp) {
                    if cp > 0xFFFF { throw error("Invalid unicode code point in identifier: '\(slice(atomStart, q))'", at: atomStart) }
                    break
                }
                adv = q + adv
            }
            reserveScratch(len + 4)
            len += JustLexer.putUTF8(cp, scratch + len)
            q = adv
        }
        token.type = isPrivate ? JT.privateName : JT.ident
        token.flags |= JTF.escaped
        token.atom = atoms.intern(bytes: UnsafeBufferPointer(start: scratch, count: len))
        if !isPrivate && len >= 2 && len <= 10 {
            token.aux = UInt32(JustLexer.keyword(UnsafePointer(scratch), len))
        }
        token.end = UInt32(q)
        pos = q
    }

    /// The `\u` escape at `q` in a name: (code point, offset after it). JSC's texts quote the name so far.
    func identEscape(_ q: Int, isStart: Bool, textStart: Int) throws(JustParseError) -> (UInt32, Int) {
        let s = src, n = count, cls = self.cls
        if q + 1 >= n { throw error("Incomplete unicode escape in identifier: '\(slice(textStart, q + 1))'", at: textStart) }
        if s[q + 1] != 0x75 { throw error("Invalid escape in identifier: '\(slice(textStart, q + 1))'", at: textStart) }
        var r = q + 2
        var v: UInt32 = 0
        if r < n && s[r] == 0x7B {
            r += 1
            var digits = 0
            var over = false
            while r < n && cls[Int(s[r])] & JLC.hex != 0 {
                v = v &* 16 &+ JustLexer.hexValue(s[r])
                if v > 0x10FFFF { over = true; v = 0x110000 }
                digits += 1; r += 1
            }
            if r >= n { throw error("Incomplete unicode escape in identifier: '\(slice(textStart, r))'", at: textStart) }
            if digits == 0 || over || s[r] != 0x7D {
                throw error("Invalid unicode escape in identifier: '\(slice(textStart, r))'", at: textStart)
            }
            r += 1
        } else {
            for _ in 0..<4 {
                if r >= n || cls[Int(s[r])] & JLC.hex == 0 {
                    throw error("Incomplete unicode escape in identifier: '\(slice(textStart, r))'", at: textStart)
                }
                v = v << 4 | JustLexer.hexValue(s[r]); r += 1
            }
        }
        let ok = isStart ? JustUnicode.isIdentifierStart(v) : JustUnicode.isIdentifierPart(v)
        if !ok { throw error("Invalid unicode escape in identifier: '\(slice(textStart, r))'", at: textStart) }
        return (v, r)
    }

    @inline(__always) static func hexValue(_ c: UInt8) -> UInt32 {
        c <= 0x39 ? UInt32(c &- 0x30) : UInt32((c | 0x20) &- 0x61 &+ 10)
    }

    /// UTF-8 of `cp` (surrogates as WTF-8) at `out`; returns the byte count.
    @inline(__always) static func putUTF8(_ cp: UInt32, _ out: UnsafeMutablePointer<UInt8>) -> Int {
        if cp < 0x80 { out[0] = UInt8(cp); return 1 }
        if cp < 0x800 { out[0] = UInt8(0xC0 | cp >> 6); out[1] = UInt8(0x80 | cp & 0x3F); return 2 }
        if cp < 0x10000 {
            out[0] = UInt8(0xE0 | cp >> 12); out[1] = UInt8(0x80 | (cp >> 6) & 0x3F); out[2] = UInt8(0x80 | cp & 0x3F)
            return 3
        }
        out[0] = UInt8(0xF0 | cp >> 18); out[1] = UInt8(0x80 | (cp >> 12) & 0x3F)
        out[2] = UInt8(0x80 | (cp >> 6) & 0x3F); out[3] = UInt8(0x80 | cp & 0x3F)
        return 4
    }

    /// The keyword token spelled by the `len` (2...10) ASCII bytes at `b`, or 0 (JeffJSTokenizer.keywordToken).
    /// `of` and `accessor` are identifiers; `let static yield await implements interface package private
    /// protected public` are keyword tokens (the parser accepts them as names where sloppy code allows).
    static func keyword(_ b: UnsafePointer<UInt8>, _ len: Int) -> Int {
        @inline(__always) func eq(_ w: StaticString) -> Bool {
            let p = w.utf8Start
            var k = 1
            while k < len { if b[k] != p[k] { return false }; k += 1 }
            return true
        }
        let c0 = b[0]
        switch len {
        case 2:
            let c1 = b[1]
            if c0 == 0x64 { return c1 == 0x6F ? JT.kDo : 0 }
            if c0 == 0x69 { return c1 == 0x66 ? JT.kIf : (c1 == 0x6E ? JT.kIn : 0) }
            return 0
        case 3:
            switch c0 {
            case 0x66: return eq("for") ? JT.kFor : 0
            case 0x6C: return eq("let") ? JT.kLet : 0
            case 0x6E: return eq("new") ? JT.kNew : 0
            case 0x74: return eq("try") ? JT.kTry : 0
            case 0x76: return eq("var") ? JT.kVar : 0
            default: return 0
            }
        case 4:
            switch c0 {
            case 0x63: return eq("case") ? JT.kCase : 0
            case 0x65: return eq("else") ? JT.kElse : (eq("enum") ? JT.kEnum : 0)
            case 0x6E: return eq("null") ? JT.kNull : 0
            case 0x74: return eq("true") ? JT.kTrue : (eq("this") ? JT.kThis : 0)
            case 0x76: return eq("void") ? JT.kVoid : 0
            case 0x77: return eq("with") ? JT.kWith : 0
            default: return 0
            }
        case 5:
            switch c0 {
            case 0x61: return eq("await") ? JT.kAwait : 0
            case 0x62: return eq("break") ? JT.kBreak : 0
            case 0x63: return eq("catch") ? JT.kCatch : (eq("class") ? JT.kClass : (eq("const") ? JT.kConst : 0))
            case 0x66: return eq("false") ? JT.kFalse : 0
            case 0x73: return eq("super") ? JT.kSuper : 0
            case 0x74: return eq("throw") ? JT.kThrow : 0
            case 0x77: return eq("while") ? JT.kWhile : 0
            case 0x79: return eq("yield") ? JT.kYield : 0
            default: return 0
            }
        case 6:
            switch c0 {
            case 0x64: return eq("delete") ? JT.kDelete : 0
            case 0x65: return eq("export") ? JT.kExport : 0
            case 0x69: return eq("import") ? JT.kImport : 0
            case 0x70: return eq("public") ? JT.kPublic : 0
            case 0x72: return eq("return") ? JT.kReturn : 0
            case 0x73: return eq("switch") ? JT.kSwitch : (eq("static") ? JT.kStatic : 0)
            case 0x74: return eq("typeof") ? JT.kTypeof : 0
            default: return 0
            }
        case 7:
            switch c0 {
            case 0x64: return eq("default") ? JT.kDefault : 0
            case 0x65: return eq("extends") ? JT.kExtends : 0
            case 0x66: return eq("finally") ? JT.kFinally : 0
            case 0x70: return eq("package") ? JT.kPackage : (eq("private") ? JT.kPrivate : 0)
            default: return 0
            }
        case 8:
            switch c0 {
            case 0x63: return eq("continue") ? JT.kContinue : 0
            case 0x64: return eq("debugger") ? JT.kDebugger : 0
            case 0x66: return eq("function") ? JT.kFunction : 0
            default: return 0
            }
        case 9:
            switch c0 {
            case 0x69: return eq("interface") ? JT.kInterface : 0
            case 0x70: return eq("protected") ? JT.kProtected : 0
            default: return 0
            }
        case 10:
            switch c0 {
            case 0x69: return eq("instanceof") ? JT.kInstanceof : (eq("implements") ? JT.kImplements : 0)
            default: return 0
            }
        default:
            return 0
        }
    }
}
