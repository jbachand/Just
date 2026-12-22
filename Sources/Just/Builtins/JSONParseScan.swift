// JSONParseScan.swift — BLT-23: the JSON.parse token scanner, one generic body specialized for Latin-1 (UInt8) and
// UTF-16 (UInt16) text. Token boundaries and every error text follow JavaScriptCore's LiteralParser (strict JSON):
//   * whitespace is exactly TAB LF CR SPACE; `true`/`false`/`null` match by prefix (so `truex` is `true` + `x`);
//     other identifiers are [A-Za-z_$][A-Za-z0-9_$]* (only reported, never accepted);
//   * strings: a raw run is scanned 8 bytes at a time on Latin-1 (the stringify SWAR test) and handed out as a slice
//     of the text; escapes copy into a UTF-16 scratch buffer;
//   * numbers: JSON grammar, ints of <= 9 characters exactly, everything else through JustDtoa.decimalToDouble.
// Errors are recorded as (kind, offset) and only turned into text when the parse fails (JSONParse.swift); a lexer
// error wins over a parser error, as in JSC's getErrorMessage.

import Foundation

/// Token kinds.
nonisolated enum JJT {
    static let end: UInt8 = 0, error: UInt8 = 1, lbrace: UInt8 = 2, rbrace: UInt8 = 3, lbracket: UInt8 = 4
    static let rbracket: UInt8 = 5, comma: UInt8 = 6, colon: UInt8 = 7, string: UInt8 = 8, number: UInt8 = 9
    static let true_: UInt8 = 10, false_: UInt8 = 11, null_: UInt8 = 12, ident: UInt8 = 13
    static let punct: UInt8 = 14              // ( ) . ; =  — only ever "Unexpected token '<c>'"
}

/// Lexer error kinds (offset = the unit the text quotes).
nonisolated enum JJLexErr {
    static let none: UInt8 = 0, singleQuote: UInt8 = 1, unterminated: UInt8 = 2, badEscape: UInt8 = 3
    static let badUnicode: UInt8 = 4, shortUnicode: UInt8 = 5, unrecognized: UInt8 = 6, badNumber: UInt8 = 7
    static let badFraction: UInt8 = 8, badExponent: UInt8 = 9
}

/// Does any byte of `w` need attention inside a string: < 0x20, '"' or '\'? (same test as stringify's quote scan)
@inline(__always) nonisolated func justJSONParseWordStops(_ w: UInt64) -> Bool { justJSONWordNeedsEscape(w) }

/// Token-start class per ASCII unit: a punctuation token's own kind (JJT 2...7, 14), or a JJC code; 0 = unrecognized.
nonisolated enum JJC {
    static let string: UInt8 = 20, number: UInt8 = 21, t: UInt8 = 22, f: UInt8 = 23, n: UInt8 = 24, ident: UInt8 = 25
    static let quote: UInt8 = 26, space: UInt8 = 27
}
nonisolated enum JJCTable {
    static let table: UnsafeMutablePointer<UInt8> = {
    let t = UnsafeMutablePointer<UInt8>.allocate(capacity: 128)
    t.initialize(repeating: 0, count: 128)
    for c in [0x20, 0x09, 0x0A, 0x0D] { t[c] = JJC.space }
    t[0x22] = JJC.string
    t[0x2D] = JJC.number
    for c in 0x30...0x39 { t[c] = JJC.number }
    t[0x7B] = JJT.lbrace; t[0x7D] = JJT.rbrace; t[0x5B] = JJT.lbracket; t[0x5D] = JJT.rbracket
    t[0x2C] = JJT.comma; t[0x3A] = JJT.colon
    for c in [0x28, 0x29, 0x2E, 0x3B, 0x3D] { t[c] = JJT.punct }
    for c in [0x24, 0x5F] { t[c] = JJC.ident }
    for c in 0x41...0x5A { t[c] = JJC.ident }
    for c in 0x61...0x7A { t[c] = JJC.ident }
    t[0x74] = JJC.t; t[0x66] = JJC.f; t[0x6E] = JJC.n
    t[0x27] = JJC.quote
    return t
    }()
}

nonisolated struct JustJSONScan<C: FixedWidthInteger & UnsignedInteger> {
    let cls: UnsafePointer<UInt8>
    let p: UnsafePointer<C>
    let n: Int
    var pos = 0
    var tok: UInt8 = JJT.end
    var tokStart = 0
    var num: JustValue = .undefined        // JJT.number
    var strStart = 0, strEnd = 0           // JJT.string without escapes: text[strStart..<strEnd]
    var esc = false                        // JJT.string with escapes: scratch[0..<slen]
    var scratch: UnsafeMutablePointer<UInt16>
    var scratchCap = 64
    var slen = 0
    var lexErr: UInt8 = JJLexErr.none
    var lexErrPos = 0

    init(_ p: UnsafePointer<C>, _ n: Int) {
        self.p = p; self.n = n
        cls = UnsafePointer(JJCTable.table)
        scratch = UnsafeMutablePointer<UInt16>.allocate(capacity: 64)
    }
    func destroy() { scratch.deallocate() }

    @inline(__always) func unit(_ i: Int) -> UInt32 { UInt32(truncatingIfNeeded: p[i]) }

    @inline(__always) mutating func fail(_ k: UInt8, _ at: Int) -> UInt8 {
        lexErr = k; lexErrPos = at; tok = JJT.error
        return JJT.error
    }

    /// Advances to the next token; returns its kind (also in `tok`).
    @discardableResult
    mutating func next() -> UInt8 {
        var i = pos
        var k: UInt8 = 0
        while i < n {
            let c = unit(i)
            k = c < 128 ? cls[Int(c)] : 0
            if k != JJC.space { break }
            i &+= 1
        }
        tokStart = i
        if i >= n { pos = i; tok = JJT.end; return JJT.end }
        if k < JJC.string && k != 0 { pos = i &+ 1; tok = k; return k }      // punctuation
        switch k {
        case JJC.string: return lexString(i)
        case JJC.number: return lexNumber(i)
        case JJC.t:                                                    // true
            if n &- i >= 4 && unit(i &+ 1) == 0x72 && unit(i &+ 2) == 0x75 && unit(i &+ 3) == 0x65 {
                pos = i &+ 4; tok = JJT.true_; return JJT.true_
            }
            return lexIdent(i)
        case JJC.f:                                                    // false
            if n &- i >= 5 && unit(i &+ 1) == 0x61 && unit(i &+ 2) == 0x6C && unit(i &+ 3) == 0x73 && unit(i &+ 4) == 0x65 {
                pos = i &+ 5; tok = JJT.false_; return JJT.false_
            }
            return lexIdent(i)
        case JJC.n:                                                    // null
            if n &- i >= 4 && unit(i &+ 1) == 0x75 && unit(i &+ 2) == 0x6C && unit(i &+ 3) == 0x6C {
                pos = i &+ 4; tok = JJT.null_; return JJT.null_
            }
            return lexIdent(i)
        case JJC.ident: return lexIdent(i)
        case JJC.quote: pos = i; return fail(JJLexErr.singleQuote, i)
        default: pos = i; return fail(JJLexErr.unrecognized, i)
        }
    }

    @inline(__always) static func identPart(_ c: UInt32) -> Bool {
        (c &- 0x30 < 10) || ((c | 0x20) &- 0x61 < 26) || c == 0x5F || c == 0x24
    }
    mutating func lexIdent(_ i: Int) -> UInt8 {
        var j = i &+ 1
        while j < n && Self.identPart(unit(j)) { j &+= 1 }
        pos = j; tok = JJT.ident
        return JJT.ident
    }

    // MARK: strings

    @inline(__always) mutating func lexString(_ q: Int) -> UInt8 {
        var j = q &+ 1
        if C.self == UInt8.self {
            let b = UnsafeRawPointer(p)
            while j &+ 8 <= n && !justJSONParseWordStops(b.loadUnaligned(fromByteOffset: j, as: UInt64.self)) { j &+= 8 }
        }
        while j < n {
            let c = unit(j)
            if c < 0x20 || c == 0x22 || c == 0x5C { break }
            j &+= 1
        }
        if j < n && unit(j) == 0x22 {
            strStart = q &+ 1; strEnd = j; esc = false
            pos = j &+ 1; tok = JJT.string
            return JJT.string
        }
        return lexStringSlow(q &+ 1, j)
    }

    mutating func reserve(_ extra: Int) {
        if slen &+ extra <= scratchCap { return }
        var c = scratchCap &* 2
        while c < slen &+ extra { c &*= 2 }
        let ns = UnsafeMutablePointer<UInt16>.allocate(capacity: c)
        ns.update(from: scratch, count: slen)
        scratch.deallocate()
        scratch = ns; scratchCap = c
    }
    @inline(__always) mutating func copyRun(_ a: Int, _ b: Int) {
        let m = b &- a
        if m <= 0 { return }
        reserve(m)
        var k = 0
        while k < m { scratch[slen &+ k] = UInt16(truncatingIfNeeded: p[a &+ k]); k &+= 1 }
        slen &+= m
    }
    @inline(__always) mutating func push(_ u: UInt16) { reserve(1); scratch[slen] = u; slen &+= 1 }

    @inline(__always) static func hex(_ c: UInt32) -> UInt32? {
        if c &- 0x30 < 10 { return c &- 0x30 }
        let l = c | 0x20
        if l &- 0x61 < 6 { return l &- 0x61 &+ 10 }
        return nil
    }

    /// `runStart` = first content unit, `j` = where the raw scan stopped (escape, control, end).
    mutating func lexStringSlow(_ runStart: Int, _ j0: Int) -> UInt8 {
        slen = 0
        copyRun(runStart, j0)
        var j = j0
        while true {
            if j >= n { pos = j; return fail(JJLexErr.unterminated, j) }
            let c = unit(j)
            if c == 0x22 { break }
            if c == 0x5C {
                j &+= 1
                if j >= n { pos = j; return fail(JJLexErr.unterminated, j) }
                switch unit(j) {
                case 0x22: push(0x22)
                case 0x2F: push(0x2F)
                case 0x5C: push(0x5C)
                case 0x62: push(0x08)
                case 0x66: push(0x0C)
                case 0x6E: push(0x0A)
                case 0x72: push(0x0D)
                case 0x74: push(0x09)
                case 0x75:
                    if n &- j < 5 { pos = j; return fail(JJLexErr.shortUnicode, j) }
                    guard let a = Self.hex(unit(j &+ 1)), let b = Self.hex(unit(j &+ 2)),
                          let d = Self.hex(unit(j &+ 3)), let e = Self.hex(unit(j &+ 4)) else {
                        pos = j; return fail(JJLexErr.badUnicode, j)
                    }
                    push(UInt16(truncatingIfNeeded: (a << 12) | (b << 8) | (d << 4) | e))
                    j &+= 4
                default: pos = j; return fail(JJLexErr.badEscape, j)
                }
                j &+= 1
            } else if c < 0x20 {
                pos = j; return fail(JJLexErr.unterminated, j)
            }
            let rs = j
            while j < n {
                let u = unit(j)
                if u < 0x20 || u == 0x22 || u == 0x5C { break }
                j &+= 1
            }
            copyRun(rs, j)
        }
        esc = true
        pos = j &+ 1; tok = JJT.string
        return JJT.string
    }

    // MARK: numbers

    @inline(__always) func digit(_ i: Int) -> Bool { i < n && unit(i) &- 0x30 < 10 }

    mutating func lexNumber(_ s: Int) -> UInt8 {
        var i = s
        let neg = unit(i) == 0x2D
        if neg { i &+= 1 }
        let intStart = i
        if i < n && unit(i) == 0x30 { i &+= 1 }
        else if i < n && unit(i) &- 0x31 < 9 {
            i &+= 1
            while digit(i) { i &+= 1 }
        } else { pos = i; return fail(JJLexErr.badNumber, i) }
        let intEnd = i
        var fracStart = i, fracEnd = i
        if i < n && unit(i) == 0x2E {
            i &+= 1
            if !digit(i) { pos = i; return fail(JJLexErr.badFraction, i) }
            fracStart = i
            while digit(i) { i &+= 1 }
            fracEnd = i
        } else if i &- s <= 9 && !(i < n && unit(i) | 0x20 == 0x65) {
            // int fast path (JSC: up to 9 characters including the sign are always an Int32)
            var v: Int32 = 0
            var k = intStart
            while k < intEnd { v = v &* 10 &+ Int32(truncatingIfNeeded: unit(k) &- 0x30); k &+= 1 }
            num = neg ? (v == 0 ? .double(-0.0) : .int(-v)) : .int(v)
            pos = i; tok = JJT.number
            return JJT.number
        }
        var exp = 0
        if i < n && unit(i) | 0x20 == 0x65 {
            i &+= 1
            var eneg = false
            if i < n && (unit(i) == 0x2D || unit(i) == 0x2B) { eneg = unit(i) == 0x2D; i &+= 1 }
            if !digit(i) { pos = i; return fail(JJLexErr.badExponent, i) }
            while digit(i) { exp = min(exp &* 10 &+ Int(unit(i) &- 0x30), 1_000_000); i &+= 1 }
            if eneg { exp = -exp }
        }
        let d = JustDtoa.decimalToDouble(p, intStart, intEnd, fracStart, fracEnd, exp)
        num = justNumber(neg ? -d : d)
        pos = i; tok = JJT.number
        return JJT.number
    }

    // MARK: error text pieces

    /// The unit at `i` as a one-character Swift string (a lone surrogate becomes U+FFFD: Swift strings cannot hold it).
    func char(_ i: Int) -> String {
        guard i < n else { return "" }
        return String(Character(Unicode.Scalar(unit(i)) ?? "\u{FFFD}"))
    }
    func slice(_ a: Int, _ b: Int) -> String {
        var s = ""
        var i = a
        while i < min(b, n) { s += char(i); i &+= 1 }
        return s
    }

    /// The lexer's detail text (JSC LiteralParser::Lexer messages; probes tmpl.jsonP.*).
    func lexDetail() -> String {
        switch lexErr {
        case JJLexErr.singleQuote: return "Single quotes (') are not allowed in JSON"                  // tmpl.jsonP.single
        case JJLexErr.unterminated: return "Unterminated string"                                        // tmpl.jsonP.unterm
        case JJLexErr.badEscape: return "Invalid escape character " + char(lexErrPos)                   // tmpl.jsonP.badEscape
        case JJLexErr.badUnicode: return "\"\\" + slice(lexErrPos, lexErrPos &+ 5) + "\" is not a valid unicode escape" // tmpl.jsonP.badUnicode
        case JJLexErr.shortUnicode: return "\\u must be followed by 4 hex digits"                      // tmpl.jsonP.shortUnicode
        case JJLexErr.unrecognized: return "Unrecognized token '" + char(lexErrPos) + "'"               // tmpl.jsonP.unrecog
        case JJLexErr.badNumber: return "Invalid number"                                                // tmpl.jsonP.badNumber
        case JJLexErr.badFraction: return "Invalid digits after decimal point"                          // tmpl.jsonP.badFrac
        default: return "Exponent symbols should be followed by an optional '+' or '-' and then by at least one number" // tmpl.jsonP.badExp
        }
    }
}
