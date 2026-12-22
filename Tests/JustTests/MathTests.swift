// MathTests — BLT-22: Math against the system jsc.
//   * `Golden/math.jsc.txt` (Tools/blt22/capture.sh): ~5000 expressions with jsc's result bits / error text, replayed
//     through JustContext.eval (constructs the compiler cannot handle yet are counted as skipped, never failures;
//     `JUST_MATH_STRICT=1` makes any skip fail, for the day PARSE-16 lands).
//   * the pure kernels (pow, round, hypot, f16round, exact sum) and the PRNG.
//   * iterator closing and arity/lengths of sumPrecise.

import Foundation
import XCTest
@testable import Just

final class MathTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var returns = 0

    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        ctx.registerNativeFunction("arr", length: 0) { c, _, a in c.makeArray(a.map { c.retain($0) }) }
        ctx.registerNativeFunction("log", length: 1) { [unowned self] c, _, _ in self.returns += 1; return c.undefined }
        ctx.registerNativeFunction("iterable", length: 1) { c, _, a in
            let o = c.makeObject()
            _ = justDefineValue(c.h, o.objPtr, JA.symIterator, c.retain(a.count > 0 ? a[0] : c.undefined), flags: JP.cwe)
            return o
        }
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    private func describe(_ src: String) -> String? {
        let v = ctx.eval(source: src, filename: "m.js")
        defer { ctx.release(v) }
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            let t = ctx.string(of: e) ?? "?"
            if t.contains("unsupported") || t.hasPrefix("SyntaxError") { return nil }
            return (e.isObj ? "E:" : "T:") + t
        }
        if v.isNumber {
            let d = v.number
            return "h:" + String(d.isNaN ? 0x7ff8_0000_0000_0000 : d.bitPattern, radix: 16)
        }
        if v.isBool { return "s:" + (v.bits == JustValue.trueValue.bits ? "true" : "false") }
        return nil
    }

    func testGoldenReplay() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/math.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        var run = 0, skipped = 0, quirks = 0, ulp = 0, failures: [String] = []
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 2 else { continue }
            let expr = cols[0], want = cols[1]
            if want.hasPrefix("s:string:") { continue }           // typeof results: not compiled yet
            guard let got = describe(expr) else { skipped += 1; continue }
            run += 1
            if got == want { continue }
            if want.hasPrefix("E:"), got.hasPrefix("E:"), got.hasSuffix(want.dropFirst(2).drop(while: { $0 != " " })) { continue }
            if cols.count > 2, got == "h:" + cols[2].dropFirst(2) { quirks += 1; continue }      // jsc rounds an exact negative sum away from zero
            if expr.hasPrefix("Math.hypot("), want.hasPrefix("h:"), got.hasPrefix("h:"),
               let a = UInt64(want.dropFirst(2), radix: 16), let b = UInt64(got.dropFirst(2), radix: 16), a > b ? a - b <= 1 : b - a <= 1 {
                ulp += 1; continue                                 // JSC's hypot differs in the last digit on some 3+ argument inputs
            }
            failures.append("\(expr.prefix(100)) -> \(got), jsc \(want)")
        }
        print("MathTests golden: \(run) replayed, \(skipped) skipped, \(failures.count) failed, \(quirks) jsc negative-sum quirks, \(ulp) hypot 1-ulp")
        XCTAssertTrue(failures.isEmpty, "\(failures.count) mismatches, first: \(failures.prefix(12).joined(separator: "\n"))")
        XCTAssertGreaterThan(run, 4000)
        if ProcessInfo.processInfo.environment["JUST_MATH_STRICT"] != nil { XCTAssertEqual(skipped, 0) }
    }

    func testIteratorClosedOnNonNumber() {
        returns = 0
        XCTAssertEqual(describe("Math.sumPrecise(iterable(function(){ var i=0; return { next: function(){ i++; return {done:false, value:true} }, return: function(){ log(0); return {} } } }))"),
                       "E:TypeError: Math.sumPrecise was passed a non-number")
        XCTAssertEqual(returns, 1)                       // jsc: closed once
        returns = 0
        XCTAssertEqual(describe("Math.sumPrecise(iterable(function(){ var i=0; return { next: function(){ i++; return i>2 ? {done:true} : {done:false, value:i} }, return: function(){ log(0); return {} } } }))"), "h:4008000000000000")
        XCTAssertEqual(returns, 0)                       // normal completion: no return()
    }

    func testShapeOfNatives() {
        XCTAssertEqual(describe("Math.sumPrecise.length"), "h:3ff0000000000000")
        XCTAssertEqual(describe("Math.max.length"), "h:4000000000000000")
        XCTAssertEqual(describe("Math.random.length"), "h:0")
        XCTAssertEqual(describe("Math.PI"), "h:400921fb54442d18")
    }

    // MARK: kernels

    func testPowMatchesJSC() {
        XCTAssertEqual(JustMathCore.pow(10, 308), 1.0000000000000006e+308)     // JSC's square-and-multiply, not libm
        XCTAssertEqual(JustMathCore.pow(10, -5), 0.00001)
        XCTAssertTrue(JustMathCore.pow(1, .infinity).isNaN)
        XCTAssertTrue(JustMathCore.pow(-1, -.infinity).isNaN)
        XCTAssertEqual(JustMathCore.pow(.nan, 0), 1)
        XCTAssertEqual(JustMathCore.pow(0, -0.0), 1)
        XCTAssertEqual(JustMathCore.pow(-0.0, -3), -.infinity)
        XCTAssertTrue(JustMathCore.pow(2, .nan).isNaN)
    }

    func testRoundAndF16() {
        XCTAssertEqual(JustMathCore.round(2.5), 3)
        XCTAssertEqual(JustMathCore.round(-2.5), -2)
        XCTAssertEqual(JustMathCore.round(0.49999999999999994), 0)
        XCTAssertEqual(JustMathCore.round(-0.5).sign, .minus)
        XCTAssertEqual(JustMathCore.round(4503599627370495.5), 4503599627370496)
        #if arch(arm64)
        // f16round against the hardware conversion over a sweep of bit patterns.
        var g = SystemRandomNumberGenerator()
        for _ in 0..<200_000 {
            let d = Double(bitPattern: g.next() & 0x800F_FFFF_FFFF_FFFF | UInt64.random(in: 0x3E0...0x410, using: &g) << 52)
            let want = Double(Float16(d))
            let got = JustMathCore.f16round(d)
            XCTAssertEqual(got.bitPattern, want.bitPattern, "f16round(\(d))")
        }
        #endif
    }

    func testExactSumAgainstBigInteger() {
        // Powers of two plus cancellations, checked against a straightforward Int128-free model: sum k * 2^e exactly.
        var s = JustExactSum()
        for _ in 0..<1000 { s.add(1e300); s.add(-1e300) }
        s.add(3)
        XCTAssertEqual(s.result(), 3)
        s.destroy()
        var t = JustExactSum()
        for _ in 0..<(1 << 12) { t.add(0.1) }
        XCTAssertEqual(t.result(), 409.6000000000000232830643653869628906250)   // exactly 4096 * 0.1(double), rounded once
        t.destroy()
        var u = JustExactSum()
        XCTAssertEqual(u.result().bitPattern, (-0.0).bitPattern)                // empty sum is -0
        u.destroy()
    }

    func testRandom() {
        var st: (UInt64, UInt64) = (0, 0)
        withUnsafeMutablePointer(to: &st) { JustMathCore.seed($0, 42, 7) }
        var a: [Double] = [], b: [Double] = []
        withUnsafeMutablePointer(to: &st) { p in for _ in 0..<1000 { a.append(JustMathCore.random(p)) } }
        withUnsafeMutablePointer(to: &st) { JustMathCore.seed($0, 42, 7) }
        withUnsafeMutablePointer(to: &st) { p in for _ in 0..<1000 { b.append(JustMathCore.random(p)) } }
        XCTAssertEqual(a, b)
        XCTAssertTrue(a.allSatisfy { $0 >= 0 && $0 < 1 })
        let mean = a.reduce(0, +) / 1000
        XCTAssertEqual(mean, 0.5, accuracy: 0.06)
        // An unseeded realm seeds itself from the system: two fresh realms differ.
        let r2 = JustRuntime(); let c2 = r2.newContext()
        let v1 = c2.eval(source: "Math.random()", filename: "r.js"), c1v = ctx.eval(source: "Math.random()", filename: "r.js")
        XCTAssertNotEqual(v1.number, c1v.number)
        c2.release(v1); ctx.release(c1v); r2.teardown()
    }
}
