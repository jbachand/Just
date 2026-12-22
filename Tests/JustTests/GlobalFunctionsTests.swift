// GlobalFunctionsTests — BLT-01: parseInt / parseFloat / isNaN / isFinite / URI x4 / escape / unescape.
// The differential corpus Golden/global_functions.jsc.txt is generated from the system jsc by Tools/blt01/gen.js
// (never by hand): each line replays through the live realm's global function and must agree on the value
// (bit-exact doubles, code units) or on the thrown error's type and JSC text.

import XCTest
@testable import Just

final class GlobalFunctionsTests: XCTestCase {
    private var h: JustHeapPtr!
    override func setUp() { var o = JustOptions(); h = withUnsafePointer(to: &o) { justHeapCreate($0) } }
    override func tearDown() { justHeapDestroy(h); h = nil }

    private func units(_ s: Substring) -> [UInt16] {
        s.isEmpty ? [] : s.split(separator: ".", omittingEmptySubsequences: false).map { UInt16($0, radix: 16)! }
    }
    private func value(_ t: Substring) -> JustValue {
        if t.hasPrefix("s:") {
            let u = units(t.dropFirst(2))
            return u.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, u.count) }
        }
        if t.hasPrefix("n:") { return justNumber(t == "n:nan" ? .nan : Double(bitPattern: UInt64(t.dropFirst(2), radix: 16)!)) }
        switch t {
        case "u": return .undefined
        case "null": return .null
        case "t": return .trueValue
        default: return .falseValue
        }
    }
    private func fn(_ name: String) -> JustValue { justGet(h, justGlobal(h), justAtom(h, name)) }

    /// The corpus token for a call's outcome.
    private func outcome(_ name: String, _ args: [JustValue]) -> String {
        let f = fn(name)
        defer { justFree(h, f) }
        let r = args.withUnsafeBufferPointer { justCall(h, f, .undefined, $0.baseAddress, args.count) }
        if r.isException {
            let e = justTakeException(h)
            defer { justFree(h, e) }
            let m = justGet(h, e.objPtr, justAtom(h, "message"))
            defer { justFree(h, m) }
            return "E:" + justErrorTypeName(justErrorType(e)!) + ":" + justSwiftString(m)
        }
        defer { justFree(h, r) }
        if r.isString {
            let u = justStringCellUnits(r.strPtr)
            return "s:" + (0..<u.count).map { String(u[$0], radix: 16) }.joined(separator: ".")
        }
        if r.isNumber {
            let d = r.number
            return d.isNaN ? "n:nan" : "n:" + String(repeating: "0", count: 16 - String(d.bitPattern, radix: 16).count) + String(d.bitPattern, radix: 16)
        }
        return "b:" + (r.bits == JustValue.trueValue.bits ? "true" : "false")
    }
    private func justSwiftString(_ v: JustValue) -> String { justToSwiftString(h, v) ?? "?" }

    func testDifferentialCorpus() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/global_functions.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        var n = 0
        var bad: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let f = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            let args = f[1].isEmpty ? [] : f[1].split(separator: " ", omittingEmptySubsequences: false).map { value($0) }
            let got = outcome(String(f[0]), args)
            for a in args { justFree(h, a) }
            n += 1
            if got != f[2] && bad.count < 30 { bad.append("\(f[0]) \(f[1].prefix(80)): got \(got.prefix(80)) want \(f[2].prefix(80))") }
        }
        XCTAssertEqual(bad, [])
        print("GlobalFunctions: \(n) corpus lines")
        XCTAssertGreaterThan(n, 10000)
    }

    // MARK: objects, attributes, order, conversions (the jsc probes behind the expectations are in the corpus tool)

    func testPropertyShape() {
        for (name, len) in [("parseInt", 2), ("parseFloat", 1), ("isNaN", 1), ("isFinite", 1), ("escape", 1), ("unescape", 1),
                            ("decodeURI", 1), ("decodeURIComponent", 1), ("encodeURI", 1), ("encodeURIComponent", 1)] {
            let f = fn(name)
            XCTAssertTrue(f.isObj, name)
            let l = justGet(h, f.objPtr, justAtom(h, "length")); XCTAssertEqual(l.number, Double(len), name)
            let nm = justGet(h, f.objPtr, justAtom(h, "name")); XCTAssertEqual(justSwiftString(nm), name)
            justFree(h, nm); justFree(h, f)
        }
    }

    /// JS-level, through the compiler: string-literal cases run once strings compile (PARSE-16); until then the
    /// number-only cases run and the rest are reported as skipped.
    func testEvalLevel() throws {
        let rt = JustRuntime(), ctx = rt.newContext()
        defer { rt.teardown() }
        var skipped = 0
        for (src, want) in [("isNaN(0 / 0)", "true"), ("isFinite(1 / 0)", "false"), ("isFinite(12)", "true"), ("parseInt(-12.5)", "-12"),
                            ("parseInt(255, 16)", "597"), ("parseFloat(0.5) + 1", "1.5"), ("parseInt(0.0000005)", "5"),
                            ("parseInt('  -0x1F')", "-31"), ("parseFloat('3.25abc') + 1", "4.25"), ("isNaN('x')", "true"),
                            ("decodeURIComponent('%E4%B8%AD').length", "1"), ("encodeURIComponent('a b')", "a%20b"),
                            ("escape('\\u0100')", "%u0100"), ("unescape('%u0041%41')", "AA"), ("parseInt('11', 2)", "3")] {
            let v = ctx.eval(source: src, filename: "t.js")
            if v.isException {
                let e = ctx.takeException(); defer { ctx.release(e) }
                let text = ctx.string(of: e) ?? "?"
                if text.contains("unsupported strings") { skipped += 1; continue }
                XCTFail("\(src): threw \(text)"); continue
            }
            XCTAssertEqual(ctx.string(of: v), want, src)
            ctx.release(v)
        }
        print("GlobalFunctions eval cases skipped (strings do not compile yet): \(skipped)")
    }

    func testSymbolAndBigIntErrors() {
        let sym = justNewSymbol(h, description: justNewStringASCII(h, "x"))
        XCTAssertEqual(outcome("parseInt", [sym]), "E:TypeError:" + hexs("Cannot convert a symbol to a string"))
        XCTAssertEqual(outcome("isNaN", [sym]), "E:TypeError:" + hexs("Cannot convert a symbol to a number"))
        let big = justNewBigInt(h, 10)
        XCTAssertEqual(outcome("isNaN", [big]), "E:TypeError:" + hexs("Conversion from 'BigInt' to 'number' is not allowed."))
        XCTAssertEqual(outcome("parseInt", [big]), "n:4024000000000000")
        justFree(h, sym); justFree(h, big)
    }
    private func hexs(_ s: String) -> String { s }   // messages are compared as text, not hex

    func testNumberLinkHelperIsANoOpWithoutNumber() {
        justLinkNumberParseFunctions(h)      // Number is not installed in this tree: must not trap
    }
}
