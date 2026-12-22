// LexerErrorTextTests.swift — PARSE-01/02: every lexer error text and every "Unexpected <token>" description,
// as JavaScriptCore words them (the lexer side of JeffJS SyntaxErrorTextConformance). Each expected text was
// captured from /System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc; when that binary
// exists the test re-runs jsc on the whole table and fails on any drift.

import XCTest
@testable import Just

final class LexerErrorTextTests: XCTestCase {
    static let jsc = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"

    /// (source, strict, the lexer's error text). Strict sources run in jsc behind "'use strict'; ".
    static let lexCases: [(String, Bool, String)] = [
        ("@", false, "Invalid character: '@'"),
        ("#", false, "Invalid character: '#'"),
        ("a #", false, "Invalid character: '#'"),
        ("# x", false, "Invalid character: '#'"),
        ("#1", false, "Invalid character: '#'"),
        ("#😀", false, "Invalid character: '#'"),
        (" #!x", false, "Invalid character: '#'"),
        ("\n#!x", false, "Invalid character: '#'"),
        ("\0", false, "Invalid character: '\\0'"),
        ("\u{2190}", false, "Invalid character '\\u2190'"),
        ("x\u{2190}y", false, "Invalid character '\\u2190'"),
        ("\u{01}", false, "Invalid character '\\u0001'"),
        ("\u{7F}", false, "Invalid character '\\u007f'"),
        ("a\u{180E}b", false, "Invalid character '\\u180e'"),
        ("a\u{85}b", false, "Invalid character '\\u0085'"),
        ("😀", false, "Invalid character '\\ud83d'"),
        ("x😀", false, "Invalid unicode code point in identifier: 'x'"),
        ("x😀y", false, "Invalid unicode code point in identifier: 'x'"),
        ("a\\", false, "Incomplete unicode escape in identifier: 'a\\'"),
        ("a\\u12", false, "Incomplete unicode escape in identifier: 'a\\u12'"),
        ("\\u12z", false, "Incomplete unicode escape in identifier: '\\u12'"),
        ("\\u", false, "Incomplete unicode escape in identifier: '\\u'"),
        ("\\ua", false, "Incomplete unicode escape in identifier: '\\ua'"),
        ("ab\\u00 ", false, "Incomplete unicode escape in identifier: 'ab\\u00'"),
        ("a\\u0061\\u", false, "Incomplete unicode escape in identifier: 'a\\u0061\\u'"),
        ("\\u{61", false, "Incomplete unicode escape in identifier: '\\u{61'"),
        ("\\u{", false, "Incomplete unicode escape in identifier: '\\u{'"),
        ("\\x", false, "Invalid escape in identifier: '\\'"),
        ("a\\x", false, "Invalid escape in identifier: 'a\\'"),
        ("a\\u{110000}", false, "Invalid unicode escape in identifier: 'a\\u{110000'"),
        ("x\\u{FFFFFFFFFF}", false, "Invalid unicode escape in identifier: 'x\\u{FFFFFFFFFF'"),
        ("a\\u0020", false, "Invalid unicode escape in identifier: 'a\\u0020'"),
        ("\\u0030", false, "Invalid unicode escape in identifier: '\\u0030'"),
        ("\\u{}", false, "Invalid unicode escape in identifier: '\\u{'"),
        ("x\\u{zz}", false, "Invalid unicode escape in identifier: 'x\\u{'"),
        ("\\u{61z", false, "Invalid unicode escape in identifier: '\\u{61'"),
        ("\\u{61}\\u{zz}", false, "Invalid unicode escape in identifier: '\\u{61}\\u{'"),
        ("x\\u{1F600}", false, "Invalid unicode escape in identifier: 'x\\u{1F600}'"),
        ("x\\uD83D\\uDE00", false, "Invalid unicode escape in identifier: 'x\\uD83D'"),
        ("#\\u0030", false, "Invalid unicode escape in identifier: '#\\u0030'"),
        ("/* x", false, "Multiline comment was not closed properly"),
        ("'abc", false, "Unexpected EOF"),
        ("'\n'", false, "Unexpected EOF"),
        ("\"a\\", false, "Unterminated string constant"),
        ("'\\", false, "Unterminated string constant"),
        ("`abc", false, "Unexpected EOF"),
        ("`${`", false, "Unexpected EOF"),
        ("`${1`", false, "Unexpected EOF"),
        ("`$", false, "Unexpected EOF"),
        ("`\\", false, "Unterminated string constant"),
        ("/abc", false, "Unterminated regular expression literal '/abc'"),
        ("x = /a\n/", false, "Unterminated regular expression literal '/a'"),
        ("/a\\", false, "Unterminated regular expression literal '/a\\'"),
        ("a /=/", false, "Unterminated regular expression literal '/'"),
        ("1a", false, "No identifiers allowed directly after numeric literal"),
        ("1.a", false, "No identifiers allowed directly after numeric literal"),
        ("5.toString()", false, "No identifiers allowed directly after numeric literal"),
        ("3in[]", false, "No identifiers allowed directly after numeric literal"),
        ("1__0", false, "No identifiers allowed directly after numeric literal"),
        ("1_", false, "No identifiers allowed directly after numeric literal"),
        ("1._5", false, "No identifiers allowed directly after numeric literal"),
        ("1_.5", false, "No identifiers allowed directly after numeric literal"),
        ("1_e1", false, "No identifiers allowed directly after numeric literal"),
        ("1._", false, "No identifiers allowed directly after numeric literal"),
        ("00_1", false, "No identifiers allowed directly after numeric literal"),
        ("01_", false, "No identifiers allowed directly after numeric literal"),
        ("08_1", false, "No identifiers allowed directly after numeric literal"),
        ("08n", false, "No identifiers allowed directly after numeric literal"),
        ("07n", false, "No identifiers allowed directly after numeric literal"),
        ("00n", false, "No identifiers allowed directly after numeric literal"),
        ("07e1", false, "No identifiers allowed directly after numeric literal"),
        ("1.5n", false, "No identifiers allowed directly after numeric literal"),
        ("1e3n", false, "No identifiers allowed directly after numeric literal"),
        ("1nn", false, "No identifiers allowed directly after numeric literal"),
        ("1n_", false, "No identifiers allowed directly after numeric literal"),
        ("1_n", false, "No identifiers allowed directly after numeric literal"),
        ("1é", false, "No identifiers allowed directly after numeric literal"),
        ("1𐀀", false, "No identifiers allowed directly after numeric literal"),
        ("0x", false, "No hexadecimal digits after '0x'"),
        ("0x\n", false, "No hexadecimal digits after '0x'"),
        ("0xg", false, "No hexadecimal digits after '0x'"),
        ("0x_1", false, "No hexadecimal digits after '0x'"),
        ("0xn", false, "No hexadecimal digits after '0x'"),
        ("0b", false, "No binary digits after '0b'"),
        ("0b2", false, "No binary digits after '0b'"),
        ("0b_1", false, "No binary digits after '0b'"),
        ("0o", false, "No octal digits after '0o'"),
        ("0o8", false, "No octal digits after '0o'"),
        ("0x1g", false, "No space between hexadecimal literal and identifier"),
        ("0xF__F", false, "No space between hexadecimal literal and identifier"),
        ("0x1_", false, "No space between hexadecimal literal and identifier"),
        ("0x1_n", false, "No space between hexadecimal literal and identifier"),
        ("0b1z", false, "No space between binary literal and identifier"),
        ("0b1__0", false, "No space between binary literal and identifier"),
        ("0b1_", false, "No space between binary literal and identifier"),
        ("0b1é", false, "No space between binary literal and identifier"),
        ("0o1z", false, "No space between octal literal and identifier"),
        ("1e", false, "Non-number found after exponent indicator"),
        ("1e+", false, "Non-number found after exponent indicator"),
        ("5e-", false, "Non-number found after exponent indicator"),
        (".5e", false, "Non-number found after exponent indicator"),
        ("0.e", false, "Non-number found after exponent indicator"),
        ("1e_1", false, "Non-number found after exponent indicator"),
        ("1e+_1", false, "Non-number found after exponent indicator"),
        ("1e1_", false, "Non-number found after exponent indicator"),
        ("1e1__0", false, "Non-number found after exponent indicator"),
        ("1.5_", false, "Non-number found after decimal point"),
        ("0_1", false, "Numeric literals may not begin with 0_"),
        ("0_", false, "Numeric literals may not begin with 0_"),
        ("0_0", false, "Numeric literals may not begin with 0_"),
        ("017", true, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("08", true, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("00", true, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("09.5", true, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("'\\01'", true, "The only valid numeric escape in strict mode is '\\0'"),
        ("'\\00'", true, "The only valid numeric escape in strict mode is '\\0'"),
        ("'\\08'", true, "The only valid numeric escape in strict mode is '\\0'"),
        ("'\\8'", true, "The only valid numeric escape in strict mode is '\\0'"),
        ("'\\9'", true, "The only valid numeric escape in strict mode is '\\0'"),
        ("'\\x1'", false, "\\x can only be followed by a hex character sequence"),
        ("'\\x4g'", false, "\\x can only be followed by a hex character sequence"),
        ("'\\x", false, "\\x can only be followed by a hex character sequence"),
        ("'\\x'", false, "\\x can only be followed by a hex character sequence"),
        ("'\\u12'", false, "\\u can only be followed by a Unicode character sequence"),
        ("'\\u12", false, "\\u can only be followed by a Unicode character sequence"),
        ("'\\u{110000}'", false, "\\u can only be followed by a Unicode character sequence"),
        ("'\\u{FFFFFFFFFF}'", false, "\\u can only be followed by a Unicode character sequence"),
        ("'\\u{}'", false, "\\u can only be followed by a Unicode character sequence"),
        ("'\\u{'", false, "\\u can only be followed by a Unicode character sequence"),
        ("'\\u{1", false, "\\u can only be followed by a Unicode character sequence"),
        ("'\\u{zz}'", false, "\\u can only be followed by a Unicode character sequence"),
        ("\"\\u", false, "\\u can only be followed by a Unicode character sequence"),
    ]

    /// Sources the lexer accepts (jsc may still fail them later, in the parser or at run time).
    static let lexOK: [String] = [
        "5..x", "0..x", "1.", "1.e1", "0.0000001", "0n", "10n.x", "0x10n", "0b1n", "0o1n", "1_0n", "1_000_000",
        "0x1_F", "0b1_0", "0o1_7", "0.1_1", "1e1_1", ".5_1", "09.5", "08.5e1", "08e1", "0777", "0888", "'\\8'",
        "'\\08'", "'\\c'", "'abc\\\n def'", "'\\\r\n'", "'a\u{2028}b'", "'\\u{0000000000000061}'", "`a\nb`", "`\\0`",
        "f`\\01`", "f`\\u{`", "-->x", "<!--x\n1", "/*\n*/-->x", "#!x\n1", "\u{FEFF}x", "1\u{A0}", "/[/]/",
        "\\u{0000000000000000000061}", "a\\u0062", "\\u0041\\u0030", "class A{#\\u{6F}; m(){return this.#o}}",
        "class A{#℘; }", "x\u{10000}", "x = {a:1} /2",
    ]

    /// Sources "a X": the text of `unexpected(X)` (strict sources run behind "'use strict'; ").
    static let unexpectedCases: [(String, Bool, String)] = [
        ("a true", false, "Unexpected keyword 'true'"),
        ("a null", false, "Unexpected keyword 'null'"),
        ("a this", false, "Unexpected keyword 'this'"),
        ("a function", false, "Unexpected keyword 'function'"),
        ("a let", false, "Unexpected keyword 'let'"),
        ("a let", true, "Unexpected keyword 'let'"),
        ("a yield", false, "Unexpected keyword 'yield'"),
        ("a static", false, "Unexpected identifier 'static'"),
        ("a static", true, "Unexpected use of reserved word 'static' in strict mode"),
        ("a implements", false, "Unexpected identifier 'implements'"),
        ("a implements", true, "Unexpected use of reserved word 'implements' in strict mode"),
        ("a package", false, "Unexpected identifier 'package'"),
        ("a await", false, "Unexpected identifier 'await'"),
        ("a enum", false, "Unexpected use of reserved word 'enum'"),
        ("a of", false, "Unexpected identifier 'of'"),
        ("a async", false, "Unexpected identifier 'async'"),
        ("a b", false, "Unexpected identifier 'b'"),
        ("a 1.5e3", false, "Unexpected number '1.5e3'"),
        ("a 1_000", false, "Unexpected number '1_000'"),
        ("a .5", false, "Unexpected number '.5'"),
        ("a 0b11", false, "Unexpected number '0b11'"),
        ("a 017", false, "Unexpected number '017'"),
        ("a 1E3", false, "Unexpected number '1E3'"),
        ("a 10n", false, "Unexpected token '10n'"),
        ("a 0x10n", false, "Unexpected token '0x10n'"),
        ("a 'abc'", false, "Unexpected string literal 'abc'"),
        ("a \"abc\"", false, "Unexpected string literal \"abc\""),
        ("a 'a\\nb'", false, "Unexpected string literal 'a\\nb'"),
        ("a \"\\u00e9\"", false, "Unexpected string literal \"\\u00e9\""),
        ("a 'é'", false, "Unexpected string literal 'é'"),
        ("a '\\''", false, "Unexpected string literal '\\''"),
        ("a ...b", false, "Unexpected token '...'"),
        ("a !", false, "Unexpected token '!'"),
        ("a \\u0061", false, "Unexpected identifier '\\u0061'"),
        ("a b\\u0061", false, "Unexpected identifier 'b\\u0061'"),
        ("a \\u006ff", false, "Unexpected identifier '\\u006ff'"),
        ("a st\\u0061tic", false, "Unexpected identifier 'st\\u0061tic'"),
        ("a st\\u0061tic", true, "Unexpected escaped characters in keyword token: 'st\\u0061tic'"),
        ("a \\u0069f", false, "Unexpected escaped characters in keyword token: '\\u0069f'"),
        ("a \\u006cet", false, "Unexpected escaped characters in keyword token: '\\u006cet'"),
        ("a \\u0061wait", false, "Unexpected escaped characters in keyword token: '\\u0061wait'"),
        ("a \\u0079ield", false, "Unexpected escaped characters in keyword token: '\\u0079ield'"),
        ("a \\u0065num", false, "Unexpected escaped characters in keyword token: '\\u0065num'"),
        ("a n\\u0075ll", false, "Unexpected escaped characters in keyword token: 'n\\u0075ll'"),
        ("1 2", false, "Unexpected number '2'"),
        ("1n2", false, "Unexpected number '2'"),
        ("0b12", false, "Unexpected number '2'"),
        ("0o79", false, "Unexpected number '9'"),
        ("0x1.5", false, "Unexpected number '.5'"),
        ("0.5.5", false, "Unexpected number '.5'"),
        ("07.5", false, "Unexpected number '.5'"),
        ("1\\u0061", false, "Unexpected identifier '\\u0061'"),
        ("/a/\\u0067", false, "Unexpected identifier '\\u0067'"),
    ]

    var heap: JustHeapPtr!
    var atoms: JustParserAtoms!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
        atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
    }
    override func tearDown() { atoms = nil; justHeapDestroy(heap) }

    func lexMessage(_ src: String, strict: Bool) -> String? {
        LexerTests.lex(src, atoms: atoms, strict: strict).error?.message
    }

    /// "Unexpected …" for the second token.
    func unexpectedMessage(_ src: String, strict: Bool) -> String? {
        var msg: String?
        let r = LexerTests.lex(src, atoms: atoms, strict: strict) { lx throws(JustParseError) in
            var toks: [JustToken] = []
            while true {
                try lx.next()
                if lx.token.type == JT.eof { break }
                toks.append(lx.token)
            }
            if toks.count >= 2 { msg = lx.unexpected(toks[1]).message }
        }
        return r.error.map { "lexer error: \($0.message)" } ?? msg
    }

    func testLexerErrorTexts() {
        for (src, strict, want) in Self.lexCases {
            XCTAssertEqual(lexMessage(src, strict: strict), want, "source \(src.debugDescription)")
        }
        for src in Self.lexOK { XCTAssertNil(lexMessage(src, strict: false), "source \(src.debugDescription)") }
    }

    func testUnexpectedTokenTexts() {
        for (src, strict, want) in Self.unexpectedCases {
            XCTAssertEqual(unexpectedMessage(src, strict: strict), want, "source \(src.debugDescription)")
        }
        XCTAssertEqual(lexerDescribe("}"), "token '}'")
        XCTAssertEqual(lexerDescribe("`t`"), "template string")
        XCTAssertEqual(lexerDescribe(""), "end of script")
        XCTAssertEqual(lexerDescribe("#x"), "private name #x")
    }

    func lexerDescribe(_ src: String) -> String {
        var d = ""
        _ = LexerTests.lex(src, atoms: atoms) { lx throws(JustParseError) in try lx.next(); d = lx.describe(lx.token) }
        return d
    }

    /// The whole table against the real JavaScriptCore.
    func testTextsMatchSystemJSC() throws {
        guard FileManager.default.isExecutableFile(atPath: Self.jsc) else { throw XCTSkip("no system jsc") }
        var all: [(String, Bool, String)] = Self.lexCases + Self.unexpectedCases
        all += Self.lexOK.map { ($0, false, "") }
        var js = "function se(src){ try { (0,eval)(src); return 'no error'; } catch(e) { return e instanceof SyntaxError ? e.message : 'no error'; } }\n"
        js += "var cases = [\n"
        for (src, strict, _) in all {
            let s = (strict ? "'use strict'; " : "") + src
            let units = s.utf16.map { String(format: "\\u%04x", $0) }.joined()
            js += "\"\(units)\",\n"
        }
        js += "];\nfor (var c of cases) print(JSON.stringify(se(c)));\n"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lexer-jsc-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cases.js")
        try js.write(to: file, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: Self.jsc); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let lines = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, all.count)
        for (i, (src, _, want)) in all.enumerated() where i < lines.count {
            let got = (try? JSONDecoder().decode(String.self, from: Data(lines[i].utf8))) ?? lines[i]
            XCTAssertEqual(got, want.isEmpty ? "no error" : want, "jsc on \(src.debugDescription)")
        }
    }
}
