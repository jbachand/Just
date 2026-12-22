// LexerTests.swift — PARSE-01/02: JustLexer token tests (ports of the lexing side of JeffJS OfIdentifierConformance,
// LoneSurrogateConformance, TaggedTemplateNestingConformance) + the harness shared with LexerErrorTextTests.

import XCTest
@testable import Just

/// Lexes a whole source. Standalone mode (regex heuristic + template tracking) unless told otherwise.
struct LexRun {
    var tokens: [JustToken] = []
    var error: JustParseError?
    var units: [UInt16] = []        // arena snapshot
    var bytes: [UInt8] = []
    var atomNames: [JustAtom: String] = [:]

    func text(_ t: JustToken) -> String { String(decoding: bytes[Int(t.start)..<Int(t.end)], as: UTF8.self) }
    func lit(_ t: JustToken) -> [UInt16]? {
        let l = t.lit
        switch l.kind {
        case .none: return nil
        case .units16: return Array(units[Int(l.start)..<Int(l.start + l.count)])
        default: return Array(String(decoding: bytes[Int(l.start)..<Int(l.start + l.count)], as: UTF8.self).utf16)
        }
    }
    func litString(_ t: JustToken) -> String? { lit(t).map { String(decoding: $0, as: UTF16.self) } }
    var types: [Int] { tokens.map(\.type) }
}

final class LexerTests: XCTestCase {
    var heap: JustHeapPtr!
    var atoms: JustParserAtoms!

    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
        atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
    }
    override func tearDown() { atoms = nil; justHeapDestroy(heap) }

    static func lex(_ src: String, atoms: JustParserAtoms, standalone: Bool = true, strict: Bool = false,
                    module: Bool = false, body: ((JustLexer) throws(JustParseError) -> Void)? = nil) -> LexRun {
        var r = LexRun()
        r.bytes = Array(src.utf8)
        let arena = JustLitArena()
        var opts = JustCompileOptions()
        opts.strict = strict
        if module { opts.kind = .module }
        r.bytes.withUnsafeBufferPointer { b in
            let lx = JustLexer(source: b, atoms: atoms, arena: arena, options: opts)
            lx.standalone = standalone
            do throws(JustParseError) {
                if let body { try body(lx) } else {
                    while true {
                        try lx.next()
                        if lx.token.type == JT.eof { break }
                        r.tokens.append(lx.token)
                    }
                }
            } catch { r.error = error }
        }
        r.units = Array(UnsafeBufferPointer(start: arena.units.base, count: arena.units.count))
        return r
    }
    func lex(_ src: String, standalone: Bool = true, strict: Bool = false, module: Bool = false) -> LexRun {
        LexerTests.lex(src, atoms: atoms, standalone: standalone, strict: strict, module: module)
    }
    func atom(_ s: String) -> JustAtom { justAtom(heap, s) }

    // MARK: Tokens

    func testPunctuatorsLongestMatch() {
        let src = "( ) [ ] { } ; , : ~ ? ?. ?? ??= = == === => ! != !== < <= << <<= > >= >> >>= >>> >>>= + ++ += - -- -= * *= ** **= % %= ^ ^= & && &= &&= | || |= ||= . ... / /="
        let r = lex(src, standalone: false)
        XCTAssertNil(r.error)
        XCTAssertEqual(r.tokens.map { JT.spelling($0.type) }, src.split(separator: " ").map(String.init))
        XCTAssertEqual(lex("a?.5:1").types, [JT.ident, JT.question, JT.number, JT.colon, JT.number])
        XCTAssertEqual(lex("x-->y").types, [JT.ident, JT.dec, JT.gt, JT.ident])
    }

    func testKeywordsAndContextualWords() {
        let kws = (JT.kNull...JT.kAwait).map { JT.spelling($0) }
        let r = lex(kws.joined(separator: " "))
        XCTAssertNil(r.error)
        XCTAssertEqual(r.types, Array(JT.kNull...JT.kAwait))
        for t in r.tokens { XCTAssertEqual(t.atom, atom(JT.spelling(t.type))) }
        // OfIdentifier: `of`, `accessor`, `async`, `get`, `set`, `from`, `as`, `target`, `meta` are identifiers.
        let ctx = lex("of accessor async get set from as target meta constructor iff lets")
        XCTAssertEqual(ctx.types, Array(repeating: JT.ident, count: 12))
        XCTAssertEqual(ctx.tokens[0].atom, atoms.of)
        XCTAssertEqual(ctx.tokens[2].atom, atoms.async_)
        // const {string: of} = l; for (let of of [5]) …
        let p = lex("const{array:G0t,string:of}=l; for (let of of [5]) r.push(of)")
        XCTAssertNil(p.error)
        XCTAssertEqual(p.tokens.filter { $0.type == JT.ident && $0.atom == atoms.of }.count, 4)
        XCTAssertEqual(p.tokens.filter { $0.type == JT.kLet }.count, 1)
    }

    func testIdentifiersAtomsAndEscapes() {
        let r = lex("foo bar foo $_x é𐀀 \\u0061b a\\u{62} \\u0069f #o #\\u{6F} #℘ x\u{200C}y")
        XCTAssertNil(r.error)
        XCTAssertEqual(r.tokens[0].atom, r.tokens[2].atom)
        XCTAssertEqual(r.tokens[0].atom, atom("foo"))
        XCTAssertEqual(r.tokens[4].atom, atom("é𐀀"))
        XCTAssertEqual(r.tokens[5].atom, atom("ab"))
        XCTAssertTrue(r.tokens[5].escaped && r.tokens[5].aux == 0)
        XCTAssertEqual(r.tokens[6].atom, atom("ab"))
        XCTAssertEqual(r.tokens[7].type, JT.ident)                  // escaped `if` is never a keyword token
        XCTAssertEqual(Int(r.tokens[7].aux), JT.kIf)
        XCTAssertEqual(r.tokens[7].atom, atom("if"))
        XCTAssertEqual(r.tokens[8].type, JT.privateName)
        XCTAssertEqual(r.tokens[8].atom, atom("#o"))
        XCTAssertEqual(r.tokens[9].atom, atom("#o"))                 // not the JeffJS `#\u{6F}` bug
        XCTAssertTrue(r.tokens[9].escaped)
        XCTAssertEqual(r.tokens[10].atom, atom("#℘"))
        XCTAssertEqual(r.tokens[11].atom, atom("x\u{200C}y"))
        XCTAssertEqual(r.text(r.tokens[5]), "\\u0061b")
    }

    func testNumbers() {
        func num(_ s: String, strict: Bool = false) -> (Double, UInt16)? {
            let r = lex(s, strict: strict)
            guard r.error == nil, r.tokens.count == 1, r.tokens[0].type == JT.number else { return nil }
            return (r.tokens[0].num, r.tokens[0].flags)
        }
        let cases: [(String, Double)] = [
            ("0", 0), ("7", 7), ("1_000_000", 1e6), ("0.5", 0.5), (".5", 0.5), ("1.", 1), ("1.e1", 10), ("1e3", 1000),
            ("1E-3", 0.001), ("5e+5", 5e5), ("0x10", 16), ("0XfF", 255), ("0o17", 15), ("0B101", 5), ("0x1_F", 31),
            ("017", 15), ("0777", 511), ("08", 8), ("09.5", 9.5), ("08.5e1", 85), ("0.1_1", 0.11), ("1e1_1", 1e11),
            ("9007199254740993", 9007199254740992), ("123456789012345678901234567890", 1.2345678901234568e29),
            ("0xFFFFFFFFFFFFFFFFF", 295147905179352825856), ("1e400", .infinity), ("2.2250738585072014e-308", 2.2250738585072014e-308),
            ("4294967295", 4294967295), ("0.1", 0.1), ("1_0.2_5e1_0", 10.25e10),
        ]
        for (s, v) in cases { XCTAssertEqual(num(s)?.0, v, s) }
        XCTAssertEqual(num("42")!.1 & (JTF.decimalInteger | JTF.int32), JTF.decimalInteger | JTF.int32)
        XCTAssertEqual(num("2147483648")!.1 & JTF.int32, 0)
        XCTAssertEqual(num("1.5")!.1 & (JTF.decimalInteger | JTF.int32), 0)
        XCTAssertEqual(num("017")!.1 & JTF.legacyOctal, JTF.legacyOctal)
        XCTAssertEqual(num("08")!.1 & JTF.legacyOctal, JTF.legacyOctal)
        for b in ["10n", "0n", "0x1fn", "1_0n", "0b1n"] { XCTAssertEqual(num(b)!.1 & JTF.bigint, JTF.bigint, b) }
        XCTAssertEqual(lex("5..x").types, [JT.number, JT.dot, JT.ident])
        XCTAssertEqual(lex("0x1.5").types, [JT.number, JT.number])
        XCTAssertEqual(lex("1n2").types, [JT.number, JT.number])
        XCTAssertEqual(lex("1\\u0061").types, [JT.number, JT.ident])
        XCTAssertEqual(lex("07.5").types, [JT.number, JT.number])
    }

    /// MISC-02: numeric literals round-trip. Random doubles (all bit patterns, plus powers of two and their
    /// neighbours, where the rounding boundary is asymmetric) printed by `JustDtoa.numberToString` (the shortest
    /// string) and as 17 significant digits, plus random digit strings; each lexed as one literal must equal
    /// Foundation's correctly rounded `Double(String)` bit for bit.
    func testNumberLiteralRoundTripFuzz() {
        func lexNum(_ s: String) -> Double? {
            let r = lex(s)
            guard r.error == nil, r.tokens.count == 1, r.tokens[0].type == JT.number else { return nil }
            return r.tokens[0].num
        }
        func check(_ s: String, _ line: UInt = #line) {
            guard let want = Double(s) else { return }
            guard let got = lexNum(s) else { XCTFail("\(s): not one number token", line: line); return }
            XCTAssertEqual(got.bitPattern, want.bitPattern, "\(s): lexed \(got), want \(want)", line: line)
        }
        var rng = SystemRandomNumberGenerator()
        let seed = UInt64.random(in: 0...UInt64.max, using: &rng)
        var state = seed
        func next() -> UInt64 {                                     // splitmix64 (reproducible from the seed)
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        defer { buf.deallocate() }
        func shortest(_ d: Double) -> String {
            let n = JustDtoa.numberToString(d, into: buf)
            return String(decoding: UnsafeBufferPointer(start: buf, count: n), as: UTF8.self)
        }
        check("2.9802322387695314e-8")                              // the report: 2^-25 + a rounding nudge
        XCTAssertEqual(lexNum("2.9802322387695314e-8"), 0x1p-25)
        let n = JustTestEnv.scale(full: 400_000, fast: 20_000)
        var failures = 0
        for i in 0..<n where failures < 20 {
            let before = testRun?.failureCount ?? 0
            var d: Double
            switch i % 3 {
            case 0: d = Double(bitPattern: next() & 0x7FFF_FFFF_FFFF_FFFF)
            case 1:
                let e = Int(next() % 2098) - 1074
                d = Double(sign: .plus, exponent: e, significand: 1)
                switch next() % 3 { case 0: d = d.nextDown; case 1: d = d.nextUp; default: break }
            default:
                d = Double(bitPattern: next() & 0x7FFF_FFFF_FFFF_FFFF)
            }
            if !d.isFinite || d == 0 { continue }
            let s = shortest(d)
            check(s)
            XCTAssertEqual(lexNum(s)?.bitPattern, d.bitPattern, "shortest \(s) of \(d) (seed \(seed))")
            check(String(format: "%.17g", d))
            if i % 3 == 2 {
                // random digits with a random exponent (often between two doubles, sometimes exactly halfway-ish)
                let nd = Int(next() % 30) + 1
                var digits = ""
                for _ in 0..<nd { digits.append(Character(UnicodeScalar(UInt8(48 + next() % 10)))) }
                digits = String(digits.drop(while: { $0 == "0" }))
                if digits.isEmpty { digits = "1" }
                let cut = Int(next() % UInt64(digits.count + 1))
                let ip = String(digits.prefix(cut)), fp = String(digits.dropFirst(cut))
                let lit = (ip.isEmpty ? "0" : ip) + "." + (fp.isEmpty ? "0" : fp) + "e" + String(Int(next() % 680) - 350)
                check(lit)
            }
            if (testRun?.failureCount ?? 0) > before { failures += 1 }
        }
    }

    func testStringsAndLoneSurrogates() {
        let r = lex(#"'abc' "é€" "a\ud800b" 'x\u{DC00}' "\ude00\ud83d" "\u{1F600}" "a\x41\n\t\0" 'l\"# + "\n" + #"x' "\101\08" '\8'"#)
        XCTAssertNil(r.error)
        let t = r.tokens
        XCTAssertEqual(t[0].lit.kind, .sourceASCII)
        XCTAssertEqual(t[1].lit.kind, .sourceUTF8)
        XCTAssertEqual(r.lit(t[1]), [0xE9, 0x20AC])
        XCTAssertEqual(r.lit(t[2]), [0x61, 0xD800, 0x62])          // LoneSurrogate: one code unit, kept
        XCTAssertEqual(r.lit(t[3]), [0x78, 0xDC00])
        XCTAssertEqual(r.lit(t[4]), [0xDE00, 0xD83D])
        XCTAssertEqual(r.lit(t[5]), [0xD83D, 0xDE00])
        XCTAssertEqual(r.litString(t[6]), "aA\n\t\0")
        XCTAssertEqual(r.litString(t[7]), "lx")                      // line continuation
        XCTAssertEqual(r.lit(t[8]), [0x41, 0, 0x38])                 // \101 \0 8
        XCTAssertTrue(t[8].has(JTF.legacyOctal) && t[9].has(JTF.legacyOctal))
        XCTAssertFalse(t[6].has(JTF.legacyOctal))
        XCTAssertTrue(t[2].has(JTF.hasEscape) && !t[0].has(JTF.hasEscape))
        XCTAssertEqual(r.litString(t[9]), "8")
        XCTAssertEqual(lex("'a\u{2028}b'").litString(lex("'a\u{2028}b'").tokens[0]), "a\u{2028}b")
    }

    func testTemplatesStandaloneNesting() {
        // TaggedTemplateNesting: `${f`x${1}y`}` and h`a${h`b${h`c${1}`}`}d`.
        let r = lex("`<${f`x${1}y`}>` h`a${h`b${h`c${1}`}`}d` `${ {a: f`k`}.a }`")
        XCTAssertNil(r.error)
        let tmpl = r.tokens.filter { $0.type == JT.template }.map { r.litString($0) ?? "?" }
        XCTAssertEqual(tmpl, ["<", "x", "y", ">", "a", "b", "c", "", "", "d", "", "k", ""])
        XCTAssertEqual(r.tokens.filter { $0.has(JTF.templateContinuation) }.count, 6)
        let tails = r.tokens.filter { $0.type == JT.template && $0.has(JTF.templateTail) }.count
        XCTAssertEqual(tails, 7)
    }

    func testTemplateCookedRawAndInvalidEscapes() {
        let r = lex("`a\\ud800b` `x\r\ny` t`\\u{` t`\\01${1}\\xg` `\\0`")
        XCTAssertNil(r.error)
        let t = r.tokens.filter { $0.type == JT.template }
        XCTAssertEqual(r.lit(t[0]), [0x61, 0xD800, 0x62])
        XCTAssertEqual(r.litString(t[1]), "x\ny")                      // CR LF cooks to LF
        XCTAssertTrue(t[1].has(JTF.hasEscape))
        XCTAssertTrue(t[2].has(JTF.invalidEscape) && t[2].lit.kind == .none)
        XCTAssertEqual(Int(t[2].aux), 20)                           // offset of the bad escape
        XCTAssertTrue(t[3].has(JTF.invalidEscape) && t[4].has(JTF.invalidEscape) && t[4].has(JTF.templateTail))
        XCTAssertEqual(r.litString(t[5]), "\0")
        // raw = the span between the delimiters
        XCTAssertEqual(String(decoding: r.bytes[Int(t[0].start) + 1..<Int(t[0].end) - 1], as: UTF8.self), "a\\ud800b")
    }

    func testParserDrivenRescans() {
        // `/` is division until the parser asks; `}` is a brace until the parser asks.
        let r = LexerTests.lex("x = /a[/]b\\//gi; `p${q}r`", atoms: atoms, standalone: false) { lx throws(JustParseError) in
            try lx.next(); try lx.next(); try lx.next()
            XCTAssertEqual(lx.token.type, JT.slash)
            try lx.rescanAsRegExp()
            XCTAssertEqual(lx.token.type, JT.regexp)
            XCTAssertEqual(lx.text(lx.token), "/a[/]b\\//gi")
            XCTAssertEqual(lx.slice(Int(lx.token.start) + 1, Int(lx.token.aux)), "a[/]b\\/")
            XCTAssertEqual(lx.slice(Int(lx.token.aux) + 1, Int(lx.token.end)), "gi")
            try lx.next(); try lx.next()
            XCTAssertEqual(lx.token.type, JT.template)
            XCTAssertFalse(lx.token.has(JTF.templateTail))
            try lx.next(); try lx.next()
            XCTAssertEqual(lx.token.type, JT.rbrace)
            try lx.rescanTemplateContinuation()
            XCTAssertTrue(lx.token.has(JTF.templateTail) && lx.token.has(JTF.templateContinuation))
            XCTAssertEqual(lx.text(lx.token), "}r`")
            try lx.next()
            XCTAssertEqual(lx.token.type, JT.eof)
        }
        XCTAssertNil(r.error)
        XCTAssertEqual(lex("a /=/ b", standalone: false).types, [JT.ident, JT.divAssign, JT.slash, JT.ident])
    }

    func testStandaloneRegexHeuristic() {
        XCTAssertEqual(lex("a / b / c").types, [JT.ident, JT.slash, JT.ident, JT.slash, JT.ident])
        XCTAssertEqual(lex("x = /re/g.test(y)").types[2], JT.regexp)
        XCTAssertEqual(lex("return /x/").types, [JT.kReturn, JT.regexp])
        XCTAssertEqual(lex("(1) / 2").types[3], JT.slash)
        XCTAssertEqual(lex("`${/x/}`").types[1], JT.regexp)
        XCTAssertTrue(JustLexer.regexAllowed(after: JT.lparen) && !JustLexer.regexAllowed(after: JT.kThis))
    }

    func testNewlinesCommentsHashbangHTML() {
        func nl(_ s: String, module: Bool = false) -> [Bool] { lex(s, module: module).tokens.map(\.newlineBefore) }
        XCTAssertEqual(nl("a\nb\rc\r\nd\u{2028}e\u{2029}f g"), [false, true, true, true, true, true, false])
        XCTAssertEqual(nl("a /* x */ b /*\n*/ c // q\n d"), [false, false, true, true])
        XCTAssertEqual(lex("#!/usr/bin/env node\nx").types, [JT.ident])
        XCTAssertNotNil(lex(" #!x").error)
        XCTAssertEqual(lex("x <!-- y\nz").types, [JT.ident, JT.ident])
        XCTAssertEqual(lex("-->x\ny").types, [JT.ident])
        XCTAssertEqual(lex("/**/ --> x\ny").types, [JT.ident])
        XCTAssertEqual(lex("x/*\n*/-->y").types, [JT.ident])
        XCTAssertEqual(lex("x -->y").types, [JT.ident, JT.dec, JT.gt, JT.ident])
        XCTAssertEqual(lex("x <!-- y", module: true).types, [JT.ident, JT.lt, JT.bang, JT.dec, JT.ident])
        // Whitespace: TAB VT FF SP NBSP ZWNBSP + Zs; not U+180E / U+0085.
        XCTAssertEqual(lex("a\t\u{0B}\u{0C} \u{A0}\u{FEFF}\u{3000}\u{2009}b").types, [JT.ident, JT.ident])
        XCTAssertNotNil(lex("a\u{180E}b").error)
        XCTAssertNotNil(lex("a\u{85}b").error)
    }

    func testSaveRestorePeekAndSpans() {
        let r = LexerTests.lex("a 'x\\n' b", atoms: atoms, standalone: false) { lx throws(JustParseError) in
            try lx.next()
            let s = lx.save()
            let n1 = lx.arena.units.count
            try lx.next()
            XCTAssertEqual(lx.token.type, JT.string)
            XCTAssertGreaterThan(lx.arena.units.count, n1)
            lx.restore(s)
            XCTAssertEqual(lx.arena.units.count, n1)
            XCTAssertEqual(lx.token.type, JT.ident)
            XCTAssertEqual(try lx.peek().type, JT.string)
            XCTAssertEqual(lx.token.type, JT.ident)
            try lx.next(); try lx.next()
            XCTAssertEqual(lx.text(lx.token), "b")
            XCTAssertEqual(lx.prevEnd, 7)
            XCTAssertEqual(lx.token.start, 8)
        }
        XCTAssertNil(r.error)
        // Error positions: 1-based line / UTF-16 column of the offending token.
        let e = lex("var x;\n  a @").error
        XCTAssertEqual(e?.line, 2)
        XCTAssertEqual(e?.column, 5)
    }

    func testStrictLexerErrors() {
        // describe is checked against jsc in LexerErrorTextTests; here: the strict lexer errors.
        XCTAssertEqual(lex("017", strict: true).error?.message, "Decimal integer literals with a leading zero are forbidden in strict mode")
        XCTAssertEqual(lex("'\\01'", strict: true).error?.message, "The only valid numeric escape in strict mode is '\\0'")
        XCTAssertNil(lex("'\\0' 0 0.5 0e1 '\\0a'", strict: true).error)
    }

    /// The 8-byte scans (LexerScan.swift) against a byte-at-a-time oracle: names, strings, templates, comments of
    /// every length 0...20 at every distance from the end of input, with a stop byte or non-ASCII in each slot.
    func testWordScansAgreeWithBytes() {
        let alphabet = Array("aZ_$9")
        for len in 1...20 {
            for pad in 0...9 {
                let name = String((0..<len).map { alphabet[($0 * 7 + len) % alphabet.count] }).replacingOccurrences(of: "9", with: len == 1 ? "x" : "9")
                let fixed = name.first!.isNumber ? "x" + name.dropFirst() : name
                let src = "(" + fixed + ")" + String(repeating: " ", count: pad)
                let r = lex(src)
                XCTAssertEqual(r.types, [JT.lparen, JT.ident, JT.rparen], src)
                if r.tokens.count == 3 { XCTAssertEqual(r.tokens[1].atom, atom(fixed), src) }
                let body = String(repeating: "q", count: len)
                for (k, ins) in ["", "é", "\\n"].enumerated() {
                    let str = "'" + body + ins + "'" + String(repeating: ";", count: pad)
                    let rs = lex(str)
                    XCTAssertNil(rs.error, str)
                    XCTAssertEqual(rs.litString(rs.tokens[0]), body + (k == 0 ? "" : k == 1 ? "é" : "\\n").replacingOccurrences(of: "\\n", with: "\n"), str)
                    XCTAssertEqual(rs.tokens[0].lit.kind, k == 0 ? .sourceASCII : k == 1 ? .sourceUTF8 : .units16, str)
                    let tp = "`" + body + "$" + ins + "${1}" + body + "`" + String(repeating: " ", count: pad)
                    let rt = lex(tp)
                    XCTAssertNil(rt.error, tp)
                    XCTAssertEqual(rt.tokens.filter { $0.type == JT.template }.count, 2, tp)
                    XCTAssertEqual(rt.litString(rt.tokens[0])?.count, len + 1 + (k == 0 ? 0 : 1), tp)
                }
                let cm = "a/*" + body + "\n" + body + "*/b//" + body + "\nc" + String(repeating: " ", count: pad)
                XCTAssertEqual(lex(cm.replacingOccurrences(of: "\\n", with: "\n")).tokens.map(\.newlineBefore), [false, true, true], cm)
            }
        }
        // A non-ASCII byte right after the terminator does not make an ASCII string UTF-8.
        let r = lex("'abc'\u{E9}")
        XCTAssertEqual(r.tokens.first?.lit.kind, .sourceASCII)
    }

    /// Throughput (PARSE-01 speed gate): `JUST_LEX_BENCH=file1:file2 [JUST_LEX_REPS=5]`, release build. Standalone
    /// mode (regex heuristic + template tracking), as the JeffJS tokenizer runs without its parser.
    func testLexerThroughput() throws {
        guard let list = ProcessInfo.processInfo.environment["JUST_LEX_BENCH"] else { throw XCTSkip("JUST_LEX_BENCH not set") }
        let reps = Int(ProcessInfo.processInfo.environment["JUST_LEX_REPS"] ?? "5") ?? 5
        for path in list.split(separator: ":").map(String.init) {
            let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
            var best = Double.infinity, tokens = 0
            var err: String?
            for _ in 0..<reps {
                let arena = JustLitArena()
                var n = 0
                let t0 = DispatchTime.now().uptimeNanoseconds
                bytes.withUnsafeBufferPointer { b in
                    let lx = JustLexer(source: b, atoms: atoms, arena: arena, options: JustCompileOptions())
                    lx.standalone = true
                    do throws(JustParseError) {
                        while true { try lx.next(); if lx.token.type == JT.eof { break }; n += 1 }
                    } catch { err = "\(error.message) at \(error.offset)" }
                }
                best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9)
                tokens = n
            }
            let name = (path as NSString).lastPathComponent
            print(String(format: "just   %@ bytes=%d tokens=%d%@ best=%.2fms  %.1f Mtok/s  %.1f MB/s", name, bytes.count, tokens,
                         err.map { " (ERROR \($0))" } ?? "", best * 1e3, Double(tokens) / best / 1e6, Double(bytes.count) / 1e6 / best))
        }
    }
}
