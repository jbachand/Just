// LexLiterals.swift — PARSE-02: numeric literals (JeffJSTokenizer.parseNumber and its radix / legacy / separator
// cases, JSC texts). Values come from `JustDtoa` (correctly rounded decimal and power-of-two radix conversion).
// Strings, templates and regular expressions: LexStrings.swift.
//
// `_` is a separator only between two digits of the same run. Where JSC ends the literal instead (`1_`, `1._5`,
// `08_1`) the following `_` is an IdentifierStart and the literal reports "No identifiers allowed directly after
// numeric literal"; in a fraction or exponent JSC reports the run itself (`1.5_`, `1e1_`).

nonisolated extension JustLexer {

    /// A numeric literal starting at `p` (a digit, or `.` followed by a digit).
    func scanNumber(_ p: Int) throws(JustParseError) {
        let s = src, n = count, cls = self.cls
        token.type = JT.number
        if s[p] == 0x30 && p + 1 < n {
            let c1 = s[p + 1]
            switch c1 | 0x20 {
            case 0x78: try scanRadix(p, 16); return
            case 0x6F: try scanRadix(p, 8); return
            case 0x62: try scanRadix(p, 2); return
            default: break
            }
            if c1 == 0x5F { throw error("Numeric literals may not begin with 0_", at: p) }
            if cls[Int(c1)] & JLC.digit != 0 { try scanLegacy(p); return }
        }
        var q = p
        var sep = false
        while q < n {
            let c = s[q]
            if cls[Int(c)] & JLC.digit != 0 { q &+= 1; continue }
            if c == 0x5F && q > p && q + 1 < n && cls[Int(s[q + 1])] & JLC.digit != 0 { sep = true; q += 1; continue }
            break
        }
        // Fast path: a short decimal integer.
        if q - p <= 15 && !sep && (q >= n || (s[q] != 0x2E && s[q] | 0x20 != 0x65 && s[q] != 0x6E && cls[Int(s[q])] & JLC.idStart == 0 && s[q] < 0x80)) {
            var v: UInt64 = 0
            var k = p
            while k < q { v = v &* 10 &+ UInt64(s[k] &- 0x30); k += 1 }
            token.num = Double(v)
            token.flags |= v <= 0x7FFF_FFFF ? JTF.decimalInteger | JTF.int32 : JTF.decimalInteger
            token.end = UInt32(q); pos = q
            return
        }
        try finishDecimal(p, intEnd: q, sep: sep, allowBigInt: true)
    }

    /// Fraction, exponent, BigInt suffix, the identifier check and the value of a decimal literal whose integer
    /// digits are `[p, intEnd)` (may be empty for `.5`).
    func finishDecimal(_ p: Int, intEnd: Int, sep sep0: Bool, allowBigInt: Bool) throws(JustParseError) {
        let s = src, n = count, cls = self.cls
        var q = intEnd
        var sep = sep0
        var isInt = true
        var fracStart = q, fracEnd = q
        if q < n && s[q] == 0x2E {
            isInt = false
            q += 1
            fracStart = q
            while q < n {
                let c = s[q]
                if cls[Int(c)] & JLC.digit != 0 { q += 1; continue }
                if c == 0x5F && q > fracStart {
                    if q + 1 < n && cls[Int(s[q + 1])] & JLC.digit != 0 { sep = true; q += 1; continue }
                    throw error("Non-number found after decimal point", at: p)
                }
                break
            }
            fracEnd = q
        }
        var exp = 0
        if q < n && s[q] | 0x20 == 0x65 {
            isInt = false
            q += 1
            var neg = false
            if q < n && (s[q] == 0x2B || s[q] == 0x2D) { neg = s[q] == 0x2D; q += 1 }
            if q >= n || cls[Int(s[q])] & JLC.digit == 0 {
                throw error("Non-number found after exponent indicator", at: p)
            }
            while q < n {
                let c = s[q]
                if cls[Int(c)] & JLC.digit != 0 { exp = min(exp * 10 + Int(c - 0x30), 1_000_000); q += 1; continue }
                if c == 0x5F {
                    if q + 1 < n && cls[Int(s[q + 1])] & JLC.digit != 0 { q += 1; continue }
                    throw error("Non-number found after exponent indicator", at: p)
                }
                break
            }
            if neg { exp = -exp }
        }
        if isInt && allowBigInt && q < n && s[q] == 0x6E {
            q += 1
            try checkAfterNumber(q, radix: 10)
            token.flags |= JTF.bigint
            token.end = UInt32(q); pos = q
            return
        }
        try checkAfterNumber(q, radix: 10)
        let v: Double
        if !sep {
            v = JustDtoa.decimalToDouble(s, p, intEnd, fracStart, fracEnd, exp)
        } else {
            reserveScratch(q - p)
            var m = 0
            for k in p..<intEnd where s[k] != 0x5F { scratch[m] = s[k]; m += 1 }
            let ni = m
            for k in fracStart..<fracEnd where s[k] != 0x5F { scratch[m] = s[k]; m += 1 }
            v = JustDtoa.decimalToDouble(UnsafePointer(scratch), 0, ni, ni, m, exp)
        }
        token.num = v
        if isInt { token.flags |= JTF.decimalInteger }
        if v <= 2147483647 && v == v.rounded(.towardZero) { token.flags |= JTF.int32 }
        token.end = UInt32(q); pos = q
    }

    /// `0` followed by a digit: legacy octal (`017`) or a leading-zero decimal (`08`, `09.5`).
    func scanLegacy(_ p: Int) throws(JustParseError) {
        let s = src, n = count, cls = self.cls
        if strict { throw error("Decimal integer literals with a leading zero are forbidden in strict mode", at: p) }
        token.flags |= JTF.legacyOctal
        var q = p + 1
        var octal = true
        while q < n && cls[Int(s[q])] & JLC.digit != 0 { if s[q] >= 0x38 { octal = false }; q += 1 }
        if !octal { try finishDecimal(p, intEnd: q, sep: false, allowBigInt: false); return }
        try checkAfterNumber(q, radix: 10)
        let v = JustDtoa.parseRadixDigits(s + p + 1, q - p - 1, 8)?.value ?? 0
        token.num = v
        if v <= 2147483647 { token.flags |= JTF.int32 }
        token.end = UInt32(q); pos = q
    }

    /// `0x…`, `0o…`, `0b…` (any case), optional BigInt `n`.
    func scanRadix(_ p: Int, _ radix: Int) throws(JustParseError) {
        let s = src, n = count, cls = self.cls
        @inline(__always) func isDigit(_ c: UInt8) -> Bool {
            radix == 16 ? cls[Int(c)] & JLC.hex != 0 : (c >= 0x30 && c < 0x30 + UInt8(radix))
        }
        let ds = p + 2
        var q = ds
        var sep = false
        while q < n {
            let c = s[q]
            if isDigit(c) { q += 1; continue }
            if c == 0x5F && q > ds && q + 1 < n && isDigit(s[q + 1]) { sep = true; q += 1; continue }
            break
        }
        if q == ds {
            let m = radix == 16 ? "No hexadecimal digits after '0x'" : radix == 8 ? "No octal digits after '0o'"
                : "No binary digits after '0b'"
            throw error(m, at: p)
        }
        let de = q
        if q < n && s[q] == 0x6E {
            q += 1
            token.flags |= JTF.bigint
        }
        try checkAfterNumber(q, radix: radix)
        if !token.has(JTF.bigint) {
            let v: Double
            if !sep {
                v = JustDtoa.parseRadixDigits(s + ds, de - ds, radix)?.value ?? 0
            } else {
                reserveScratch(de - ds)
                var m = 0
                for k in ds..<de where s[k] != 0x5F { scratch[m] = s[k]; m += 1 }
                v = JustDtoa.parseRadixDigits(UnsafePointer(scratch), m, radix)?.value ?? 0
            }
            token.num = v
            if v <= 2147483647 { token.flags |= JTF.int32 }
        }
        token.end = UInt32(q); pos = q
    }

    /// A numeric literal must not be followed directly by an IdentifierStart (a `\` or a digit start the next
    /// token instead: `1a` → "Unexpected identifier", `1n2` → "Unexpected number '2'").
    @inline(__always)
    func checkAfterNumber(_ q: Int, radix: Int) throws(JustParseError) {
        guard q < count else { return }
        let c = src[q]
        let bad = c < 0x80 ? cls[Int(c)] & JLC.idStart != 0 : JustUnicode.isIdentifierStart(decode(q).0)
        if !bad { return }
        let m: String
        switch radix {
        case 16: m = "No space between hexadecimal literal and identifier"
        case 8: m = "No space between octal literal and identifier"
        case 2: m = "No space between binary literal and identifier"
        default: m = "No identifiers allowed directly after numeric literal"
        }
        throw error(m, at: Int(token.start))
    }
}
