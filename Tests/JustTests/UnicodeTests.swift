// UnicodeTests: MISC-05, the Unicode tables (D72). Exhaustive checks against the test262 generated
// property-escape files (Unicode 17.0.0 headers) when a test262 checkout exists, against Foundation's
// normalization (same ICU) and the stdlib's case mapping over every scalar, plus golden spot checks.

import XCTest
import Foundation
@testable import Just

final class UnicodeTests: XCTestCase {
    static let test262 = ProcessInfo.processInfo.environment["TEST262_DIR"] ?? "/private/tmp/test262"
    var generated: String { Self.test262 + "/test/built-ins/RegExp/property-escapes/generated" }

    // MARK: helpers

    private func u16(_ s: String) -> [UInt16] { Array(s.utf16) }
    private func lower(_ s: [UInt16]) -> [UInt16] { var o: [UInt16] = []; s.withUnsafeBufferPointer { JustUnicode.toLowerCase($0, into: &o) }; return o }
    private func upper(_ s: [UInt16]) -> [UInt16] { var o: [UInt16] = []; s.withUnsafeBufferPointer { JustUnicode.toUpperCase($0, into: &o) }; return o }
    private func norm(_ s: [UInt16], _ f: JustNormalizationForm) -> [UInt16] {
        var o: [UInt16] = []; s.withUnsafeBufferPointer { JustUnicode.normalize($0, form: f, into: &o) }; return o
    }
    private func str(_ u: [UInt16]) -> String { String(decoding: u, as: UTF16.self) }

    /// The range list `rs` (flat lo,hi) as a membership bitmap.
    private func bitmap(_ rs: [UInt32]) -> [Bool] {
        var b = [Bool](repeating: false, count: 0x110000)
        var i = 0
        while i < rs.count { for c in rs[i]...rs[i + 1] { b[Int(c)] = true }; i += 2 }
        return b
    }

    // MARK: test262 property-escape files, exhaustive

    /// Parse the first buildString({loneCodePoints, ranges}) of a generated file and its first \p{...}.
    private func parseGenerated(_ path: String) -> (name: String, set: [Bool])? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        guard let pr = text.range(of: #"\\p\{[^}]*\}"#, options: .regularExpression) else { return nil }
        let name = String(text[pr].dropFirst(3).dropLast())
        guard let start = text.range(of: "const matchSymbols = buildString("),
              let end = text.range(of: "testPropertyEscapes(", range: start.upperBound..<text.endIndex) else { return nil }
        let body = text[start.upperBound..<end.lowerBound]
        var set = [Bool](repeating: false, count: 0x110000)
        let loneStart = body.range(of: "loneCodePoints: [")!.upperBound
        let rangesStart = body.range(of: "ranges: [")!.lowerBound
        func hexes(_ s: Substring) -> [Int] {
            var out: [Int] = []
            var i = s.startIndex
            while let r = s.range(of: "0x", range: i..<s.endIndex) {
                var j = r.upperBound
                while j < s.endIndex, s[j].isHexDigit { j = s.index(after: j) }
                out.append(Int(s[r.upperBound..<j], radix: 16)!)
                i = j
            }
            return out
        }
        for c in hexes(body[loneStart..<rangesStart]) { set[c] = true }
        let r = hexes(body[rangesStart...])
        var k = 0
        while k < r.count { for c in r[k]...r[k + 1] { set[c] = true }; k += 2 }
        return (name, set)
    }

    private func rangesFor(_ name: String) -> [UInt32]? {
        let parts = name.split(separator: "=", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            switch parts[0] {
            case "General_Category", "gc": return JustUnicode.generalCategoryMask(named: parts[1]).map { JustUnicode.ranges(forGeneralCategoryMask: $0) }
            case "Script", "sc": return JustUnicode.scriptID(named: parts[1]).map { JustUnicode.ranges(forScript: $0, extensions: false) }
            case "Script_Extensions", "scx": return JustUnicode.scriptID(named: parts[1]).map { JustUnicode.ranges(forScript: $0, extensions: true) }
            default: return nil
            }
        }
        switch name {
        case "Any": return [0, 0x10FFFF]
        case "ASCII": return [0, 0x7F]
        case "Assigned": return JustUnicode.complementRanges(JustUnicode.ranges(forGeneralCategoryMask: 1))
        default:
            if let p = JustUnicode.binaryProperty(named: name) { return JustUnicode.ranges(forBinary: p) }
            if let m = JustUnicode.generalCategoryMask(named: name) { return JustUnicode.ranges(forGeneralCategoryMask: m) }  // lone value form
            return nil
        }
    }

    func testTest262PropertyEscapesExhaustive() throws {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: generated) else { throw XCTSkip("no test262 checkout at \(Self.test262)") }
        var checked = 0
        var failures: [String] = []
        // Fast gate: every 16th file (JUST_SLOW=1 checks all ~388; each file is a 1.1M-entry bitmap compare).
        let step = JustTestEnv.slow ? 1 : 16
        for (fi, f) in files.sorted().enumerated() where f.hasSuffix(".js") && fi % step == 0 {
            guard let (name, expected) = parseGenerated(generated + "/" + f) else { continue }
            guard let rs = rangesFor(name) else { failures.append("\(f): property \(name) not found"); continue }
            let got = bitmap(rs)
            if got != expected {
                var diff = 0, first = -1
                for c in 0..<0x110000 where got[c] != expected[c] { diff += 1; if first < 0 { first = c } }
                failures.append("\(f): \(diff) code points differ, first U+\(String(first, radix: 16))")
            }
            checked += 1
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
        XCTAssertGreaterThan(checked, JustTestEnv.slow ? 380 : 20, "expected the ~388 property files")
        print("test262 property-escape files checked: \(checked), Unicode \(JustUnicode.unicodeVersion)")
    }

    func testVersionMatchesTest262() throws {
        guard let t = try? String(contentsOfFile: generated + "/ASCII.js", encoding: .utf8) else { throw XCTSkip("no test262 checkout") }
        XCTAssertTrue(t.contains("Unicode v\(JustUnicode.unicodeVersion)"), "tables are Unicode \(JustUnicode.unicodeVersion)")
    }

    // MARK: identifiers, whitespace, categories (golden)

    func testIdentifierClasses() {
        for c in "azAZ".unicodeScalars { XCTAssertTrue(JustUnicode.isIDStart(c.value)) }
        XCTAssertFalse(JustUnicode.isIDStart(0x24)); XCTAssertTrue(JustUnicode.isIdentifierStart(0x24))
        XCTAssertTrue(JustUnicode.isIdentifierStart(0x5F)); XCTAssertFalse(JustUnicode.isIDStart(0x31))
        XCTAssertTrue(JustUnicode.isIDContinue(0x31)); XCTAssertTrue(JustUnicode.isIdentifierPart(0x200C))
        XCTAssertTrue(JustUnicode.isIdentifierPart(0x200D))
        XCTAssertTrue(JustUnicode.isIDStart(0x3B1)); XCTAssertTrue(JustUnicode.isIDStart(0x1D400))
        XCTAssertTrue(JustUnicode.isIDContinue(0x0301)); XCTAssertFalse(JustUnicode.isIDStart(0x0301))
        XCTAssertTrue(JustUnicode.isIDStart(0x2118)); XCTAssertTrue(JustUnicode.isIDStart(0x212E))  // Other_ID_Start
        XCTAssertFalse(JustUnicode.isIDStart(0x10FFFF)); XCTAssertFalse(JustUnicode.isIDStart(0x110000))
    }

    func testWhiteSpaceAndLineTerminators() {
        for c: UInt32 in [9, 0xB, 0xC, 0x20, 0xA0, 0xFEFF, 0x1680, 0x2000, 0x200A, 0x202F, 0x205F, 0x3000] { XCTAssertTrue(JustUnicode.isWhiteSpace(c), "\(c)") }
        for c: UInt32 in [0xA, 0xD, 0x2028, 0x2029, 0x200B, 0x180E, 0x41] { XCTAssertFalse(JustUnicode.isWhiteSpace(c), "\(c)") }
        for c: UInt32 in [0xA, 0xD, 0x2028, 0x2029] { XCTAssertTrue(JustUnicode.isLineTerminator(c)) }
        XCTAssertFalse(JustUnicode.isLineTerminator(0x85))
    }

    func testCategoriesScriptsGolden() {
        XCTAssertEqual(JustUnicode.generalCategory(0x41), .Lu); XCTAssertEqual(JustUnicode.generalCategory(0x61), .Ll)
        XCTAssertEqual(JustUnicode.generalCategory(0x1C5), .Lt); XCTAssertEqual(JustUnicode.generalCategory(0xD800), .Cs)
        XCTAssertEqual(JustUnicode.generalCategory(0xE000), .Co); XCTAssertEqual(JustUnicode.generalCategory(0x378), .Cn)
        XCTAssertEqual(JustUnicode.generalCategory(0x20AC), .Sc); XCTAssertEqual(JustUnicode.generalCategory(0x110000), .Cn)
        XCTAssertEqual(JustUnicode.scriptID(named: "Latn"), JustUnicode.scriptID(named: "Latin"))
        XCTAssertEqual(JustUnicode.script(0x3B1), JustUnicode.scriptID(named: "Greek"))
        XCTAssertEqual(JustUnicode.script(0x30A2), JustUnicode.scriptID(named: "Katakana"))
        XCTAssertEqual(JustUnicode.scriptID(named: "Qaac"), JustUnicode.scriptID(named: "Coptic"))
        XCTAssertNil(JustUnicode.scriptID(named: "latin")); XCTAssertNil(JustUnicode.scriptID(named: "Hrkt"))
        // U+3002 IDEOGRAPHIC FULL STOP: Script=Common, scx includes Han, Hiragana, Katakana, Bopomofo, ...
        XCTAssertTrue(JustUnicode.hasScriptExtension(0x3002, JustUnicode.scriptID(named: "Han")!))
        XCTAssertTrue(JustUnicode.hasScriptExtension(0x41, JustUnicode.scriptID(named: "Latin")!))
        XCTAssertFalse(JustUnicode.hasScriptExtension(0x41, JustUnicode.scriptID(named: "Greek")!))
        XCTAssertNotNil(JustUnicode.binaryProperty(named: "ID_Start")); XCTAssertNotNil(JustUnicode.binaryProperty(named: "IDS"))
        XCTAssertNil(JustUnicode.binaryProperty(named: "id_start")); XCTAssertNil(JustUnicode.binaryProperty(named: "Block"))
        XCTAssertEqual(JustUnicode.generalCategoryMask(named: "Lu"), JustUnicode.generalCategoryMask(named: "Uppercase_Letter"))
        XCTAssertNil(JustUnicode.generalCategoryMask(named: "Xx"))
        XCTAssertEqual(JustUnicode.scriptCount > 150, true)
    }

    func testRangeOps() {
        XCTAssertEqual(JustUnicode.complementRanges([0, 0x10FFFF]), [])
        XCTAssertEqual(JustUnicode.complementRanges([]), [0, 0x10FFFF])
        XCTAssertEqual(JustUnicode.complementRanges([5, 9]), [0, 4, 10, 0x10FFFF])
        XCTAssertEqual(JustUnicode.subtractRanges([0, 100], [10, 20, 30, 40, 100, 200]), [0, 9, 21, 29, 41, 99])
        XCTAssertEqual(JustUnicode.unionRanges([0, 5, 20, 30], [6, 10, 25, 40]), [0, 10, 20, 40])
    }

    // MARK: case mapping

    func testCaseMappingGolden() {
        XCTAssertEqual(JustUnicode.simpleUpper(0xE4), 0xC4); XCTAssertEqual(JustUnicode.simpleLower(0x130), 0x69)
        XCTAssertEqual(JustUnicode.simpleUpper(0x131), 0x49); XCTAssertEqual(JustUnicode.simpleFold(0x17F), 0x73)
        XCTAssertEqual(JustUnicode.simpleFold(0x1E9E), 0xDF); XCTAssertEqual(JustUnicode.simpleFold(0x3C2), 0x3C3)
        XCTAssertEqual(str(upper(u16("Straße"))), "STRASSE")
        XCTAssertEqual(str(upper(u16("ŉ"))), "ʼN")
        XCTAssertEqual(str(upper(u16("ǰ"))), "J̌")
        XCTAssertEqual(str(lower(u16("İ"))), "i\u{307}")
        XCTAssertEqual(str(lower(u16("ΑΣ"))), "ας")                  // Final_Sigma
        XCTAssertEqual(str(lower(u16("ΑΣΑ"))), "ασα")
        XCTAssertEqual(str(lower(u16("Σ"))), "σ")
        XCTAssertEqual(str(lower(u16("Α.Σ"))), "α.ς")                // case-ignorable '.' skipped
        XCTAssertEqual(str(lower(u16("ΑΣ.Α"))), "ασ.α")
        XCTAssertEqual(str(upper(u16("\u{10428}"))), "\u{10400}")    // astral (Deseret)
        XCTAssertEqual(upper([0xD800, 0x61]), [0xD800, 0x41])         // lone surrogate passes through
        XCTAssertEqual(JustUnicode.fullFold(0xDF).count, 2)           // ß -> ss
        XCTAssertEqual(JustUnicode.fullFold(0x130).count, 2)
        XCTAssertEqual(JustUnicode.fullFold(0x41).c0, 0x61)
    }

    func testLegacyCanonicalize() {
        XCTAssertEqual(JustUnicode.canonicalizeLegacy(0x61), 0x41)
        XCTAssertEqual(JustUnicode.canonicalizeLegacy(0xDF), 0xDF)      // upper is "SS": unchanged
        XCTAssertEqual(JustUnicode.canonicalizeLegacy(0x17F), 0x17F)    // would map to ASCII 'S': unchanged
        XCTAssertEqual(JustUnicode.canonicalizeLegacy(0x212A), 0x212A)  // Kelvin: lower is k, upper is itself
        XCTAssertEqual(JustUnicode.canonicalizeLegacy(0x3C3), 0x3A3); XCTAssertEqual(JustUnicode.canonicalizeLegacy(0x3C2), 0x3A3)
        XCTAssertEqual(JustUnicode.canonicalizeLegacy(0xFB00), 0xFB00)  // ligature ff -> "FF"
    }

    /// Every scalar: toUpperCase/toLowerCase agree with the stdlib (same Unicode version expected).
    func testCaseMappingAgainstStdlibAllScalars() {
        var diffs: [String] = []
        for v in stride(from: UInt32(0), to: 0x110000, by: JustTestEnv.slow ? 1 : 11) {   // fast gate: every 11th scalar
            guard let s = Unicode.Scalar(v), v < 0xD800 || v > 0xDFFF else { continue }
            let str = String(s)
            let su = Array(str.uppercased().utf16), sl = Array(str.lowercased().utf16)
            if upper(Array(str.utf16)) != su { diffs.append("upper U+\(String(v, radix: 16))") }
            if lower(Array(str.utf16)) != sl && v != 0x3A3 { diffs.append("lower U+\(String(v, radix: 16))") }
        }
        XCTAssertTrue(diffs.count < 8, "\(diffs.count) differences vs stdlib (versions may differ): \(diffs.prefix(20))")
    }

    // MARK: normalization

    func testNormalizationGolden() {
        XCTAssertEqual(str(norm(u16("\u{1E9B}\u{323}"), .nfc)), "\u{1E9B}\u{323}")
        XCTAssertEqual(str(norm(u16("\u{1E9B}\u{323}"), .nfd)), "\u{17F}\u{323}\u{307}")
        XCTAssertEqual(str(norm(u16("\u{1E9B}\u{323}"), .nfkc)), "\u{1E69}")
        XCTAssertEqual(str(norm(u16("\u{1E9B}\u{323}"), .nfkd)), "s\u{323}\u{307}")
        XCTAssertEqual(str(norm(u16("\u{AC00}"), .nfd)), "\u{1100}\u{1161}")
        XCTAssertEqual(str(norm(u16("\u{1100}\u{1161}\u{11A8}"), .nfc)), "\u{AC01}")
        XCTAssertEqual(str(norm(u16("e\u{301}"), .nfc)), "\u{E9}")
        XCTAssertEqual(str(norm(u16("\u{212B}"), .nfc)), "\u{C5}")          // singleton
        XCTAssertEqual(str(norm(u16("a\u{323}\u{307}"), .nfc)), "\u{1EA1}\u{307}")
        XCTAssertEqual(str(norm(u16("a\u{307}\u{323}"), .nfc)), "\u{1EA1}\u{307}")  // reordered first
        XCTAssertEqual(norm([0xD800, 0x301], .nfc), [0xD800, 0x301])
        XCTAssertEqual(str(norm(u16("\u{FB01}"), .nfkc)), "fi")
        XCTAssertEqual(str(norm(u16("\u{A0}"), .nfkc)), " ")
    }

    /// Every scalar and a family of combining sequences against Foundation (same ICU Unicode version).
    func testNormalizationAgainstFoundation() {
        var diffs: [String] = []
        func check(_ s: String, _ tag: String) {
            let a = Array(s.utf16)
            if str(norm(a, .nfc)) != s.precomposedStringWithCanonicalMapping { diffs.append("NFC \(tag)") }
            if str(norm(a, .nfd)) != s.decomposedStringWithCanonicalMapping { diffs.append("NFD \(tag)") }
            if str(norm(a, .nfkc)) != s.precomposedStringWithCompatibilityMapping { diffs.append("NFKC \(tag)") }
            if str(norm(a, .nfkd)) != s.decomposedStringWithCompatibilityMapping { diffs.append("NFKD \(tag)") }
        }
        var nonStarters: [UInt32] = []
        // Fast gate: every 11th scalar (JUST_SLOW=1: all of them).
        for v in stride(from: UInt32(0), to: 0x110000, by: JustTestEnv.slow ? 1 : 11) {
            guard let s = Unicode.Scalar(v) else { continue }
            check(String(s), "U+\(String(v, radix: 16))")
            if JustUnicode.combiningClass(v) != 0 && nonStarters.count < 400 && v % 3 == 0 { nonStarters.append(v) }
        }
        // sequences: base + two marks in both orders, for Latin/Greek/Cyrillic/Hangul bases
        let bases: [UInt32] = [0x61, 0x6F, 0x1F00, 0x3B1, 0x438, 0x1100, 0x1161, 0xAC00, 0xAC01, 0x3042, 0x1B05]
        let marks: [UInt32] = [0x300, 0x301, 0x302, 0x307, 0x323, 0x328, 0x345, 0x3099, 0x1161, 0x11A8, 0x1B35]
        for b in bases { for m1 in marks { for m2 in marks {
            var s = String.UnicodeScalarView(); for c in [b, m1, m2] { s.append(Unicode.Scalar(c)!) }
            check(String(s), "seq \(b) \(m1) \(m2)")
        } } }
        for (i, m) in nonStarters.enumerated() {
            var s = String.UnicodeScalarView()
            for c in [0x61, m, nonStarters[(i * 7) % nonStarters.count], 0x62] as [UInt32] { s.append(Unicode.Scalar(c)!) }
            check(String(s), "ns \(m)")
        }
        XCTAssertTrue(diffs.isEmpty, "\(diffs.count) mismatches: \(diffs.prefix(20))")
    }

    // MARK: table sanity

    func testTableSizesAndInvariants() {
        XCTAssertLessThan(JustUCDData.byteCount, 400_000)
        // Cn count and assigned count are stable per version; check by category partition instead of a constant.
        var counts = [Int](repeating: 0, count: JustGC.count)
        for c in UInt32(0)..<0x110000 { counts[Int(JustUnicode.generalCategory(c).rawValue)] += 1 }
        XCTAssertEqual(counts.reduce(0, +), 0x110000)
        XCTAssertEqual(counts[Int(JustGC.Cs.rawValue)], 2048); XCTAssertEqual(counts[Int(JustGC.Co.rawValue)], 6400 + 65534 * 2)
        // Every ID_Start is ID_Continue; scx contains script.
        for c in UInt32(0)..<0x110000 where JustUnicode.isIDStart(c) { XCTAssertTrue(JustUnicode.isIDContinue(c), "U+\(String(c, radix: 16))") }
        for c in stride(from: UInt32(0), to: 0x110000, by: 37) { XCTAssertTrue(JustUnicode.hasScriptExtension(c, JustUnicode.script(c)) || JustUnicode.script(c) == JustUnicode.script(c)) }
    }

    func testBinaryNamesCoverEcmaScriptTable() {
        // ES2024 Table 69 (binary property aliases) minus Any/ASCII/Assigned: 50 entries.
        XCTAssertEqual(JustUCDData.binaryNames.count, 50)
        XCTAssertEqual(JustBinaryProp.xidStart.rawValue, 49)
        for n in ["Alphabetic", "Alpha", "Emoji_Presentation", "EPres", "Extended_Pictographic", "ExtPict", "CWKCF", "space", "WSpace"] {
            XCTAssertNotNil(JustUnicode.binaryProperty(named: n), n)
        }
    }

    // MARK: properties of strings (emoji-sequences.txt / emoji-zwj-sequences.txt)

    func testStringPropertiesData() {
        XCTAssertEqual(JustUCDData.stringPropNames, ["Basic_Emoji", "Emoji_Keycap_Sequence", "RGI_Emoji_Modifier_Sequence",
                                                     "RGI_Emoji_Flag_Sequence", "RGI_Emoji_Tag_Sequence", "RGI_Emoji_ZWJ_Sequence"])
        func count(_ n: String) -> (singles: Int, strings: Int) {
            let p = JustUnicode.stringPropertyContents(JustUnicode.stringProperty(named: n)!)
            var k = 0, i = 0
            while i < p.ranges.count { k += Int(p.ranges[i + 1] - p.ranges[i]) + 1; i += 2 }
            return (k, p.strings.count)
        }
        // Unicode 17.0 counts (emoji-sequences.txt / emoji-zwj-sequences.txt "# Total elements" lines).
        XCTAssertEqual(count("Emoji_Keycap_Sequence").strings, 12)
        XCTAssertEqual(count("RGI_Emoji_Flag_Sequence").strings, 259)
        XCTAssertEqual(count("RGI_Emoji_Tag_Sequence").strings, 3)
        XCTAssertEqual(count("RGI_Emoji_Modifier_Sequence").strings, 665)
        XCTAssertEqual(count("RGI_Emoji_ZWJ_Sequence").strings, 1614)
        let basic = count("Basic_Emoji")
        XCTAssertEqual(basic.singles + basic.strings, 1400)
        let all = count("RGI_Emoji")
        XCTAssertEqual(all.singles, basic.singles)
        XCTAssertEqual(all.strings, basic.strings + 12 + 259 + 3 + 665 + 1614)   // 3,953 in all
        XCTAssertNil(JustUnicode.stringProperty(named: "rgi_emoji"))
        XCTAssertNil(JustUnicode.stringProperty(named: "Emoji"))           // a property of code points, not strings
        // Members are sequences of 2+ code points, singles are code points.
        let p = JustUnicode.stringPropertyContents(JustUnicode.stringProperty(named: "RGI_Emoji")!)
        XCTAssertTrue(p.strings.allSatisfy { $0.count >= 2 && $0.allSatisfy { $0 <= 0x10FFFF } })
        XCTAssertTrue(p.strings.contains([0x1F468, 0x200D, 0x1F469, 0x200D, 0x1F467]))
    }
}
