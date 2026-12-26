// RegExpTests — regex opcodes/flags (MISC-01), compiler (MISC-02) and VM (MISC-04) as unit tests over
// `regExpCompile` / `regExpExec`. Cases come from the JeffJS conformance groups (RegExpPropertyEscape, the
// RegExp parts of EngineMisc / LoneSurrogate / IndexArgument) and from the test262 RegExp directories
// (named-groups, lookBehind, match-indices, dotall, quantifier*, S15.10.*).

import XCTest
@testable import Just

final class RegExpTests: XCTestCase {
    typealias Caps = [String?]

    /// Compile `pattern`; returns nil + the error text on a syntax error.
    private func compile(_ pattern: String, _ flags: String) -> (code: [UInt8], err: String?) {
        guard let f = lreParseFlags(flags) else { return ([], "bad flags") }
        let r = lreCompile(pattern: pattern, flags: f)
        return (r.bytecode, r.error)
    }

    /// Exec at `start`; returns capture strings (nil for non-participating) or nil for no match.
    /// When the input fits Latin-1 the match is run over both widths and the results must agree.
    @discardableResult
    private func exec(_ pattern: String, _ flags: String, _ input: String, start: Int = 0,
                      file: StaticString = #filePath, line: UInt = #line) -> (caps: Caps, idx: Int)? {
        let (code, err) = compile(pattern, flags)
        if let err { XCTFail("compile \(pattern) /\(flags): \(err)", file: file, line: line); return nil }
        let u16 = Array(input.utf16)
        let r16 = run(code, u16: u16, start: start)
        if u16.allSatisfy({ $0 < 256 }) {
            let r8 = run(code, l1: u16.map { UInt8($0) }, start: start)
            XCTAssertEqual(r8?.0, r16?.0, "Latin-1 vs UTF-16 differ for /\(pattern)/\(flags) on \(input.debugDescription)", file: file, line: line)
        }
        return r16
    }

    private func run(_ code: [UInt8], u16: [UInt16], start: Int) -> (Caps, Int)? {
        var scratch = RegExpScratch()
        defer { scratch.free() }
        return code.withUnsafeBufferPointer { cb in
            let n = regExpCaptureCount(cb)
            let caps = UnsafeMutablePointer<Int32>.allocate(capacity: n * 2)
            defer { caps.deallocate() }
            let st = u16.withUnsafeBufferPointer {
                regExpExec(code: cb, input: UnsafeRawPointer($0.baseAddress ?? UnsafePointer(bitPattern: 2)!), isLatin1: false,
                           length: u16.count, start: start, scratch: &scratch, captures: caps)
            }
            return Self.collect(st, caps, n) { Array(u16[$0 ..< $1]) }.map { ($0, Int(caps[0])) }
        }
    }

    private func run(_ code: [UInt8], l1: [UInt8], start: Int) -> (Caps, Int)? {
        var scratch = RegExpScratch()
        defer { scratch.free() }
        return code.withUnsafeBufferPointer { cb in
            let n = regExpCaptureCount(cb)
            let caps = UnsafeMutablePointer<Int32>.allocate(capacity: n * 2)
            defer { caps.deallocate() }
            let st = l1.withUnsafeBufferPointer {
                regExpExec(code: cb, input: UnsafeRawPointer($0.baseAddress ?? UnsafePointer(bitPattern: 2)!), isLatin1: true,
                           length: l1.count, start: start, scratch: &scratch, captures: caps)
            }
            return Self.collect(st, caps, n) { l1[$0 ..< $1].map { UInt16($0) } }.map { ($0, Int(caps[0])) }
        }
    }

    private static func collect(_ st: RegExpExecStatus, _ caps: UnsafeMutablePointer<Int32>, _ n: Int,
                                _ slice: (Int, Int) -> [UInt16]) -> Caps? {
        guard st == .match else { return nil }
        var out = Caps()
        for i in 0 ..< n {
            let s = Int(caps[i * 2]), e = Int(caps[i * 2 + 1])
            out.append(s >= 0 && e >= 0 ? String(decoding: slice(s, e), as: UTF16.self) : nil)
        }
        return out
    }

    private func m(_ p: String, _ f: String, _ s: String, file: StaticString = #filePath, line: UInt = #line) -> Caps? {
        exec(p, f, s, file: file, line: line)?.caps
    }

    private func assertMatch(_ p: String, _ f: String, _ s: String, _ expected: Caps,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(m(p, f, s, file: file, line: line), expected, "/\(p)/\(f) on \(s.debugDescription)", file: file, line: line)
    }

    private func assertNoMatch(_ p: String, _ f: String, _ s: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(m(p, f, s, file: file, line: line), "/\(p)/\(f) must not match \(s.debugDescription)", file: file, line: line)
    }

    private func assertSyntaxError(_ p: String, _ f: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let (_, err) = compile(p, f)
        XCTAssertNotNil(err, "/\(p)/\(f) must be a SyntaxError", file: file, line: line)
    }

    private func all(_ p: String, _ f: String, _ s: String) -> [String] {
        let (code, err) = compile(p, f)
        XCTAssertNil(err)
        var scratch = RegExpScratch()
        defer { scratch.free() }
        let u = Array(s.utf16)
        var out = [Int32]()
        code.withUnsafeBufferPointer { cb in
            u.withUnsafeBufferPointer {
                _ = regExpExecAll(code: cb, input: UnsafeRawPointer($0.baseAddress ?? UnsafePointer(bitPattern: 2)!),
                                  isLatin1: false, length: u.count, scratch: &scratch, out: &out)
            }
        }
        var r = [String]()
        var i = 0
        while i < out.count { r.append("\(out[i]):" + String(decoding: u[Int(out[i]) ..< Int(out[i + 1])], as: UTF16.self)); i += 2 }
        return r
    }

    // MARK: MISC-01 opcodes, flags, header

    func testOpcodeSizesAndNames() {
        XCTAssertEqual(lreOpcodeSize(.char_), 3)
        XCTAssertEqual(lreOpcodeSize(.simpleGreedyQuant), 17)
        XCTAssertEqual(lreOpcodeName(.splitNextFirst), "split_next_first")
        XCTAssertEqual(RegExpOpcode.simpleGreedyQuant.rawValue, 28)
        XCTAssertEqual(RegExpOpcode.match.rawValue, 10)
    }

    func testParseFlags() {
        XCTAssertEqual(lreParseFlags("")?.rawValue, 0)
        XCTAssertEqual(lreParseFlags("gimsuyd")?.rawValue, 0x7F)
        XCTAssertEqual(lreParseFlags("v")?.rawValue, 1 << 7)
        XCTAssertNil(lreParseFlags("gg"))
        XCTAssertNil(lreParseFlags("x"))
        XCTAssertNil(lreParseFlags("uv"))
        XCTAssertTrue(lreParseFlags("v")!.isUnicode)
    }

    func testHeaderReaders() {
        let (code, err) = compile("(a)(?<n>b)", "gi")
        XCTAssertNil(err)
        XCTAssertEqual(lreGetCaptureCount(code), 3)
        XCTAssertTrue(lreGetFlags(code).contains(.global))
        XCTAssertTrue(lreGetFlags(code).contains(.ignoreCase))
        XCTAssertTrue(lreGetFlags(code).contains(.named))
        XCTAssertEqual(lreGetGroupNames(code), [nil, nil, "n"])
        XCTAssertEqual(code.count > regExpHeaderSize, true)
        XCTAssertTrue(lreDisassemble(code).contains("Captures: 3"))
    }

    func testNonAsciiGroupNameRoundTrip() {
        let (code, err) = compile("(?<é中>a)", "")
        XCTAssertNil(err)
        XCTAssertEqual(lreGetGroupNames(code), [nil, "é中"])
    }

    func testCharRangeOps() {
        let a = [CharRange(0, 10), CharRange(20, 30)]
        let b = [CharRange(5, 25)]
        XCTAssertEqual(crUnion(a, b), [CharRange(0, 30)])
        XCTAssertEqual(crIntersection(a, b), [CharRange(5, 10), CharRange(20, 25)])
        XCTAssertEqual(crSubtraction(a, b), [CharRange(0, 4), CharRange(26, 30)])
        XCTAssertEqual(crComplement([CharRange(0, 0x10FFFF)]), [])
        XCTAssertEqual(crComplement([]), [CharRange(0, 0x10FFFF)])
        XCTAssertTrue(crContains(a, 15) == false && crContains(a, 20))
    }

    // MARK: basics

    func testLiteralsAndAlternation() {
        assertMatch("abc", "", "xxabcxx", ["abc"])
        assertMatch("a|ab", "", "abc", ["a"])
        assertMatch("(a|ab)(c|bcd)(d*)", "", "abcd", ["abcd", "a", "bcd", ""])
        assertNoMatch("abc", "", "abd")
        XCTAssertEqual(exec("b", "", "abc")?.idx, 1)
        assertMatch("", "", "x", [""])
    }

    func testClassesAndEscapes() {
        assertMatch("\\d+", "", "ab123c", ["123"])
        assertMatch("[a-c]+", "", "xxabcabcz", ["abcabc"])
        assertMatch("[^a-c]+", "", "abxyzc", ["xyz"])
        assertMatch("\\w+\\s\\S+", "", "hi there!", ["hi there!"])
        assertMatch("[\\d-x]", "", "-", ["-"])
        assertMatch("\\x41\\u0042\\cJ", "", "AB\n", ["AB\n"])
        assertMatch("[\\b]", "", "\u{8}", ["\u{8}"])
        assertMatch("\\0", "", "\u{0}", ["\u{0}"])
        assertMatch("a.c", "", "a\nc a-c", ["a-c"])
    }

    func testDotAll() {
        assertMatch("a.c", "s", "a\nc", ["a\nc"])
        assertMatch("a.c", "s", "a\u{2028}c", ["a\u{2028}c"])
        assertNoMatch("a.c", "", "a\u{2029}c")
        assertMatch("^.$", "su", "\u{1F600}", ["\u{1F600}"])
    }

    func testAnchorsAndBoundaries() {
        assertMatch("^b", "m", "a\nb", ["b"])
        assertNoMatch("^b", "", "a\nb")
        assertMatch("a$", "m", "a\nb", ["a"])
        assertMatch("\\bfoo\\b", "", "a foo b", ["foo"])
        assertNoMatch("\\bfoo\\b", "", "afoob")
        assertMatch("\\Boo", "", "foo", ["oo"])
    }

    func testQuantifiers() {
        assertMatch("a{2,3}", "", "aaaa", ["aaa"])
        assertMatch("a{2,3}?", "", "aaaa", ["aa"])
        assertMatch("a{2}", "", "aaaa", ["aa"])
        assertMatch("a{2,}", "", "aaaa", ["aaaa"])
        assertMatch("a*?b", "", "aaab", ["aaab"])
        assertMatch("a+?", "", "aaa", ["a"])
        assertMatch("x{,3}", "", "x{,3}", ["x{,3}"])           // Annex B literal brace
        assertMatch("a.*b", "", "aXXb", ["aXXb"])               // greedy give-back
        assertMatch("a[^b]*c", "", "axxcxxc", ["axxcxxc"])
        assertMatch("(a*)*", "", "b", ["", nil])                 // S15.10.2.5 empty-loop check
        assertMatch("(z)((a+)?(b+)?(c))*", "", "zaacbbbcac", ["zaacbbbcac", "z", "ac", "a", nil, "c"])
        assertMatch("(a*)b\\1+", "", "baaaac", ["b", ""])
        assertSyntaxError("a**")
        assertSyntaxError("a{2,1}")
        assertSyntaxError("*a")
    }

    func testCapturesResetEachIteration() {
        assertMatch("(?:(a)|(b))+", "", "ab", ["ab", nil, "b"])
        assertMatch("(?:(a)|b)*", "", "ab", ["ab", nil])
    }

    func testBackReferences() {
        assertMatch("(a)\\1", "", "aa", ["aa", "a"])
        assertMatch("\\1(a)", "", "a", ["a", "a"])
        assertMatch("(a)|\\1b", "", "b", ["b", nil])
        assertMatch("(?<x>a)\\k<x>", "", "aa", ["aa", "a"])
        assertMatch("(\\w)\\1", "i", "xX", ["xX", "x"])
        assertMatch("\\k<a>", "", "k<a>", ["k<a>"])             // Annex B without named groups
    }

    func testNamedGroups() {
        assertMatch("(?<year>\\d{4})-(?<month>\\d{2})", "", "on 2024-05-06", ["2024-05", "2024", "05"])
        XCTAssertEqual(lreGetGroupNames(compile("(?<year>\\d{4})-(?<month>\\d{2})", "").code), [nil, "year", "month"])
        assertSyntaxError("(?<a>.)(?<a>.)")
        assertSyntaxError("(?<a>.)\\k<b>")
        assertSyntaxError("(?<a")
        assertSyntaxError("(?<1a>.)")
        assertMatch("(?<$>a)(?<_>b)", "", "ab", ["ab", "a", "b"])
        assertMatch("(?<\\u{61}b>x)", "", "x", ["x", "x"])
        XCTAssertEqual(lreGetGroupNames(compile("(?<\\u{61}b>x)\\k<ab>", "").code), [nil, "ab"])
        assertMatch("(?<\\u0061b>x)\\k<ab>", "", "xx", ["xx", "x"])
        assertSyntaxError("(?<a-b>x)")
    }

    // MARK: lookaround

    func testLookahead() {
        assertMatch("a(?=b)", "", "ab", ["a"])
        assertNoMatch("a(?=b)", "", "ac")
        assertMatch("a(?!b)", "", "ac", ["a"])
        assertNoMatch("a(?!b)", "", "ab")
        assertMatch("(?=(a+))a*b\\1", "", "baaabac", ["aba", "a"])
        assertMatch("(?!(a))\\1b", "", "b", ["b", nil])
        assertMatch("(?=(a))", "", "a", ["", "a"])
        assertMatch("(.*?)a(?!(a+)b\\2c)\\2(.*)", "", "baaabaac", ["baaabaac", "ba", nil, "abaac"])
    }

    func testLookbehind() {
        assertMatch("(?<=a)b", "", "ab", ["b"])
        assertNoMatch("(?<=a)b", "", "cb")
        assertMatch("(?<!a)b", "", "cb", ["b"])
        assertNoMatch("(?<!a)b", "", "ab")
        assertMatch("(?<=\\$)\\d+(\\.\\d*)?", "", "cost $10.50", ["10.50", ".50"])
        assertMatch("(?<=(\\d+)(\\d+))$", "", "1053", ["", "1", "053"])      // backward capture order
        assertMatch("(?<=\\1(a))b", "", "aab", ["b", "a"])
        assertMatch("(?<=([abc])+)d", "", "abcd", ["d", "a"])
        assertMatch("(?<!abc)\\w\\w\\w", "", "abcdef", ["abc"])
        assertMatch("(?<=^abc)def", "", "abcdef", ["def"])
        assertMatch("(?<=a|bc)d", "", "bcd", ["d"])
        assertMatch("(?<a>.)(?<=\\k<a>)", "", "xyz", ["x", "x"].map { $0 } )
    }

    // MARK: case-insensitive

    func testIgnoreCase() {
        assertMatch("abc", "i", "xABCx", ["ABC"])
        assertMatch("[a-z]+", "i", "HeLLo", ["HeLLo"])
        assertMatch("[^a]", "i", "Ab", ["b"])               // canonicalise, then negate
        assertNoMatch("[^a]", "i", "A")
        assertNoMatch("\\u017F", "i", "s")                  // legacy: long s does not fold to s
        assertMatch("\\u017F", "iu", "s", ["s"])
        assertMatch("\\u212A", "iu", "k", ["k"])
        assertMatch("\\w", "iu", "\u{17F}", ["\u{17F}"])
        assertNoMatch("\\w", "i", "\u{17F}")
        assertMatch("\\u{10400}", "iu", "\u{10428}", ["\u{10428}"])    // Deseret
        assertMatch("ǆ", "i", "ǅ", ["ǅ"])
    }

    // MARK: unicode mode, surrogates

    func testUnicodeMode() {
        assertMatch("^.$", "u", "\u{1F600}", ["\u{1F600}"])
        assertNoMatch("^.$", "", "\u{1F600}")
        assertMatch("^[^x]$", "u", "\u{1F600}", ["\u{1F600}"])
        assertMatch("\\u{1F600}", "u", "a\u{1F600}", ["\u{1F600}"])
        assertMatch("\\ud83d\\ude00", "u", "\u{1F600}", ["\u{1F600}"])
        assertMatch("[\\u{1F600}-\\u{1F64F}]", "u", "\u{1F610}", ["\u{1F610}"])
        XCTAssertNotNil(m("\\ud83d", "", "\u{1F600}"))                 // lone lead matches a unit without u
        assertNoMatch("\\ud83d", "u", "\u{1F600}")                     // but not half a pair with u
        assertSyntaxError("\\u{110000}", "u")
        assertSyntaxError("\\-", "u")
        assertSyntaxError("{", "u")
    }

    func testControlEscapesInOrdinaryAndUnicodePatterns() {
        for flags in ["u", "v"] {
            for pattern in [#"\c0"#, #"[\c0]"#, #"\c_"#, #"[\c!]"#, #"\c"#] {
                assertSyntaxError(pattern, flags)
            }
            assertMatch(#"\cA"#, flags, "\u{01}", ["\u{01}"])
        }
        assertMatch(#"\c0"#, "", #"\c0"#, [#"\c0"#])
        assertMatch(#"\c+"#, "", #"\ccc"#, [#"\ccc"#])
        assertMatch(#"[\c0]"#, "", "\u{10}", ["\u{10}"])
        assertMatch(#"[\c_]"#, "", "\u{1F}", ["\u{1F}"])
        assertMatch(#"[\c!]"#, "", "!", ["!"])
        assertMatch(#"[\c]"#, "", #"\"#, [#"\"#])
    }

    func testLoneSurrogateLiteral() {
        // JeffJS LoneSurrogateConformance: /\ud800/.test("\ud800")
        let (code, err) = compile("\\ud800", "")
        XCTAssertNil(err)
        let input: [UInt16] = [0xD800]
        XCTAssertNotNil(run(code, u16: input, start: 0))
        // A raw lone surrogate in the pattern source (units, not a Swift String).
        let units: [UInt16] = [0xD800]
        let r = units.withUnsafeBufferPointer { regExpCompile(units16: $0, flags: RegExpFlags()) }
        XCTAssertNil(r.error)
        XCTAssertNotNil(run(r.bytecode, u16: input, start: 0))
        let ru = units.withUnsafeBufferPointer { regExpCompile(units16: $0, flags: .unicode) }
        XCTAssertNil(ru.error)
        XCTAssertNotNil(run(ru.bytecode, u16: input, start: 0))
        XCTAssertNil(run(ru.bytecode, u16: [0xD83D, 0xDE00], start: 0))
    }

    func testScanDoesNotSplitPairsUnderU() {
        // /\udf06/u does not match inside the pair U+1D306.
        assertNoMatch("\\udf06", "u", "\u{1D306}")
        // empty-pattern global matches advance by code point under u.
        XCTAssertEqual(all("", "gu", "a\u{1F600}"), ["0:", "1:", "3:"])
        XCTAssertEqual(all("", "g", "a\u{1F600}"), ["0:", "1:", "2:", "3:"])
    }

    func testLatin1AndUTF16Agree() {
        for (p, f, s) in [("(\\w+)@(\\w+)\\.com", "", "mail bob@example.com now"), ("é+", "i", "ÉéÉ"),
                          ("[à-ÿ]+", "", "xyzàéÿ!"), ("caf(é)", "", "un café noir")] {
            XCTAssertNotNil(exec(p, f, s), "\(p)")
        }
    }

    // MARK: sticky / start offsets / global

    func testStartOffsetAndSticky() {
        XCTAssertEqual(exec("a", "", "aXa", start: 1)?.idx, 2)
        XCTAssertNil(exec("a", "y", "aXa", start: 1))
        XCTAssertEqual(exec("a", "y", "aXa", start: 2)?.idx, 2)
        XCTAssertNil(exec("a", "", "a", start: 2))
        XCTAssertNotNil(exec("", "", "ab", start: 2))
        XCTAssertEqual(exec("^a", "", "ba", start: 1)?.idx ?? -1, -1)   // ^ is not satisfied at offset 1
    }

    func testGlobalAll() {
        XCTAssertEqual(all("\\d+", "g", "a1b22c333"), ["1:1", "3:22", "6:333"])
        XCTAssertEqual(all("a*", "g", "baac"), ["0:", "1:aa", "3:", "4:"])      // EngineMisc: empty matches
        XCTAssertEqual(all("a", "gy", "aab"), ["0:a", "1:a"])
        XCTAssertEqual(all("q", "g", "abc"), [])
        XCTAssertEqual(all("[a-c]", "g", "xaybzc"), ["1:a", "3:b", "5:c"])      // prefilter: range
    }

    func testPrefilterFirstOps() {
        assertMatch("needle", "", String(repeating: "hay", count: 100) + "needle", ["needle"])
        assertMatch("\u{1F600}x", "u", String(repeating: "\u{1F601}", count: 5) + "\u{1F600}x", ["\u{1F600}x"])
        assertMatch("(\\d)", "", "abc7", ["7", "7"])
        assertNoMatch("\u{1F600}", "u", "abc")
        assertNoMatch("\u{1F600}", "u", String(repeating: "a", count: 10))
    }

    func testLargeNormalizedClassMembership() {
        func scalar(_ n: Int) -> String { String(UnicodeScalar(n)!) }
        for base in [0x100, 0x10000] {
            let ranges = (0..<35).reversed().map { i in
                scalar(base + i * 8) + "-" + scalar(base + i * 8 + 2)
            }.joined()
            for i in [0, 1, 17, 33, 34] {
                for offset in [0, 1, 2] {
                    let member = scalar(base + i * 8 + offset)
                    assertMatch("^[" + ranges + "]+$", "u", member + member, [member + member])
                    assertNoMatch("^[^" + ranges + "]$", "u", member)
                }
                let gap = scalar(base + i * 8 + 3)
                assertNoMatch("^[" + ranges + "]$", "u", gap)
                assertMatch("^[^" + ranges + "]$", "u", gap, [gap])
            }
            let middle = scalar(base + 17 * 8)
            assertMatch("[" + ranges + "]", "u", "xx" + scalar(base - 1) + middle, [middle])
            assertMatch("^[k" + ranges + "]$", "iu", "K", ["K"])
            assertNoMatch("^[^k" + ranges + "]$", "iu", "K")
        }
    }

    func testTerminalGreedyAtomsAndFailingSuffixes() {
        assertMatch("a+b|[0-9]+|c+", "", "x234", ["234"])
        assertMatch("a*b|a+c|q+", "", "aaac", ["aaac"])
        assertMatch("(a+)(?=b)b+|c", "", "aabbb", ["aabbb", "aa"])
        assertMatch("(?=(a+))a+|b+", "", "aaa", ["aaa", "aaa"])
        assertMatch("a+ab|c+|d+", "", "aaab", ["aaab"])
        assertMatch("a+ac|c+|d+", "", "aaabcc", ["cc"])
        assertMatch("a*|b+c", "", "cc", [""])
        assertMatch("[😀]+|x", "u", "🙂😀😀", ["😀😀"])
    }

    func testQuantifiedPrefixCanYieldToNextAtom() {
        assertMatch(#"\s*,\s*"#, "", "abcd, x", [", "])
        assertMatch(#"\s*,\s*"#, "", "ab\u{2003}, x", ["\u{2003}, "])
        assertMatch("a*b*c", "", "xxc", ["c"])
        assertMatch("a*b*c", "", "xxabbc", ["abbc"])
        assertMatch("[é]*[Ā]*ñ", "", "xxxĀñ", ["Āñ"])
        assertMatch("[😀]*z", "u", "🙂😀z", ["😀z"])
        assertMatch("a*😀", "u", "🙂😀", ["😀"])
        assertMatch("a*|q", "", "qq", [""])
        assertMatch("a*$", "", "xx", [""])
        assertMatch("a*(?=b)", "", "xxb", [""])
        assertMatch("a*b", "i", "xAAB", ["AAB"])
        assertNoMatch("a*b", "y", "xab")
    }

    // MARK: syntax errors

    func testSyntaxErrors() {
        for p in ["(", ")", "[a", "\\", "(?", "(?<=a", "[b-a]", "[z-a]", "(?<n>a)(?<n>b)"] {
            assertSyntaxError(p, "")
        }
        assertSyntaxError("(?<=a)*", "u")
        assertSyntaxError("(?=a)*", "u")
        assertSyntaxError("\\1", "u")
        assertSyntaxError("[\\d-a]", "u")
        assertSyntaxError("\\p{NotAProperty}", "u")
        assertMatch("(?=a)*a", "", "a", ["a"])                  // Annex B quantifiable lookahead
        assertMatch("\\1(a)", "", "a", ["a", "a"])
        assertMatch("\\8", "", "8", ["8"])                      // Annex B identity escape
    }

    // MARK: limits (D76)

    func testStepLimitIsAnErrorNotNoMatch() {
        let (code, err) = compile("(a*)*b", "")
        XCTAssertNil(err)
        let input = Array(String(repeating: "a", count: 40).utf16)
        var scratch = RegExpScratch()
        scratch.stepLimit = 100_000
        defer { scratch.free() }
        var caps = [Int32](repeating: 0, count: 4)
        let st = code.withUnsafeBufferPointer { cb in
            input.withUnsafeBufferPointer {
                regExpExec(code: cb, input: UnsafeRawPointer($0.baseAddress!), isLatin1: false, length: input.count,
                           start: 0, scratch: &scratch, captures: &caps)
            }
        }
        XCTAssertEqual(st, .error)
    }

    func testScratchReuseAndInUseFlag() {
        let (code, _) = compile("(\\d+)-(\\d+)", "")
        var scratch = RegExpScratch()
        defer { scratch.free() }
        var caps = [Int32](repeating: 0, count: 6)
        for s in ["1-2", "10-20", "x 5-6"] {
            let u = Array(s.utf16)
            let st = code.withUnsafeBufferPointer { cb in
                u.withUnsafeBufferPointer {
                    regExpExec(code: cb, input: UnsafeRawPointer($0.baseAddress!), isLatin1: false, length: u.count,
                               start: 0, scratch: &scratch, captures: &caps)
                }
            }
            XCTAssertEqual(st, .match)
            XCTAssertFalse(scratch.inUse)
        }
    }

    func testDeepBacktrackStackGrows() {
        let n = 20_000
        assertMatch("(?:a|b)*c", "", String(repeating: "ab", count: n) + "c", [String(repeating: "ab", count: n) + "c"])
    }

    // MARK: property escapes (JeffJS RegExpPropertyEscape group; backed by the hooks)

    func testPropertyEscapesViaHook() {
        assertMatch("^\\p{Alpha}+$", "u", "aé中", ["aé中"])
        assertNoMatch("\\p{Alpha}", "u", "1")
        assertMatch("\\p{Lu}", "u", "aB", ["B"])
        assertNoMatch("\\p{Lu}", "u", "Ⓐ")
        assertMatch("\\p{gc=Lu}", "u", "A", ["A"])
        assertMatch("\\P{L}", "u", "a1", ["1"])
        assertMatch("[\\p{Alpha}\\p{N}_]", "u", "--x9", ["x"])
        assertMatch("\\p{Script=Greek}", "u", "aα", ["α"])
        assertSyntaxError("\\p{NotAProperty}", "u")
        assertMatch("\\p{L}", "u", "\u{10400}", ["\u{10400}"])
    }

    func testHookIsReplaceable() {
        let saved = regExpUnicodeHooks
        defer { regExpUnicodeHooks = saved }
        regExpUnicodeHooks.propertyRanges = { name, negate in
            name == "Probe" ? (negate ? crComplement([CharRange(0x41, 0x41)]) : [CharRange(0x41, 0x41)]) : nil
        }
        assertMatch("\\p{Probe}", "u", "xA", ["A"])
        assertMatch("\\P{Probe}", "u", "Ax", ["x"])
    }

    /// Patterns past 64 KB of bytecode compile and match (JavaScriptCore accepts a 2,500-alternative keyword
    /// table and a 70,000-character literal); the header carries a 32-bit body length.
    func testLargePatternsCompile() {
        let words = (0 ..< 2500).map { "w\($0)x" }
        let alt = words.joined(separator: "|")
        let (code, err) = compile(alt, "")
        XCTAssertNil(err)
        XCTAssertGreaterThan(regExpBytecodeLength(code), 0xFFFF)
        XCTAssertEqual(exec(alt, "", "zz w2499x")?.caps, ["w2499x"])
        XCTAssertEqual(exec(alt, "", "zz w1234x yy")?.idx, 3)
        XCTAssertNil(exec(alt, "", "w2500y"))
        let named = "(?<k>" + alt + ")"
        XCTAssertEqual(exec(named, "i", "W17X")?.caps, ["W17X", "W17X"])
        let long = String(repeating: "ab", count: 35_000)
        XCTAssertNil(compile(long, "").err)
        XCTAssertNotNil(exec(long, "", "x" + long))
    }
}
