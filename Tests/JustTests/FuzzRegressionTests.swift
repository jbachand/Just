// FuzzRegressionTests.swift — TEST-14: engine bugs found by the differential fuzzer (Tools/fuzz/, Just vs the
// system jsc), one case per fix. Every expected value was captured from the system jsc:
// `String((0, eval)(src))`. The reproducers the fuzzer stored are in Tools/fuzz/repro/ (`fuzz.py --check`).

import XCTest
@testable import Just

final class FuzzRegressionTests: XCTestCase {

    private func check(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: src, filename: "<fuzz>")
        if let err { XCTFail("unexpected error: \(err) in \(src)", file: file, line: line); return }
        XCTAssertEqual(result, expected, src, file: file, line: line)
    }

    /// A template literal whose value is discarded (statement, comma operand, `void`) still ToStrings each
    /// substitution: toString runs, a Symbol / a null-prototype object throws.
    func testDiscardedTemplateConvertsSubstitutions() {
        check("var n = 0; var o = { toString() { n++; return \"x\"; } }; (`${o}`, 0); `${o}`; void `a${o}b${o}`; n", "4")
        check("try { (`${Symbol()}`, 0); \"no throw\" } catch (e) { e.constructor.name + \": \" + e.message }",
              "TypeError: Cannot convert a symbol to a string")
        check("try { `${Object.create(null)}`; \"no throw\" } catch (e) { e.constructor.name + \": \" + e.message }",
              "TypeError: No default value")
    }

    /// `**` / `**=` use JSC's pow (Number::exponentiate): a NaN exponent, or |base| = 1 with an infinite exponent,
    /// is NaN (libm says 1).
    func testExponentiationOperatorEdgeCases() {
        check("[1 ** NaN, (-1) ** Infinity, 1 ** -Infinity, true ** [1, 2], 2 ** 10, 10 ** 308 === Math.pow(10, 308), "
              + "2 ** -0.5, (-8) ** (1/3)].join()", "NaN,NaN,NaN,NaN,1024,true,0.7071067811865475,NaN")
        check("var x = 1, y = NaN; x **= y; x", "NaN")
    }

    /// jsc names `>>` "signed right shift operation" in the BigInt mix text.
    func testBigIntMixSignedRightShiftText() {
        check("try { 5n >> 1 } catch (e) { e.message }", "Invalid mix of BigInt and other type in signed right shift operation.")
        check("try { let a = 1, b = 2n; a >> b } catch (e) { e.message }",
              "Invalid mix of BigInt and other type in signed right shift operation.")
    }

    /// Two-argument Math.hypot is libm's hypot in jsc (bit for bit).
    func testHypotTwoArguments() {
        check("[Math.hypot(1000, 42), Math.hypot(12, 12), Math.hypot(387420489, 9), Math.hypot(-0, -0), "
              + "Math.hypot(NaN, Infinity), Math.hypot(3, 4)].join()",
              "1000.8816113806868,16.97056274847714,387420489.0000001,0,Infinity,5")
    }

    /// `true ? a : b` as a non-first operand, followed by a nested try: the never-taken else label had no depth,
    /// so the emitter's depth went to 0 and the next tryBegin carried a negative depth (a trap at compile time).
    func testConstantConditionalBeforeTry() {
        check("function g(a, b) { return b; } var r = 0; try { r = g(1, true ? 2 : 3); try { r += g(1, false ? 20 : 30); } "
              + "catch {} } catch (e) { r = -1; } r", "32")
        check("var r = 0; try { r = [1, true ? 2 : 3].length; try { r += 10; } catch {} } catch (e) { r = -1; } r", "12")
        check("var r; try { r = (1)(true ? 2 : 3); } catch (e) { try { r = e.constructor.name; } catch {} } r", "TypeError")
    }

    /// A RegExp literal has its own `lastIndex` = 0 {W, not E, not C} like a constructed one.
    func testRegExpLiteralLastIndex() {
        check("const r = /(0)|b/u; [r.lastIndex, JSON.stringify(r), JSON.stringify(Object.getOwnPropertyDescriptor(r, 'lastIndex'))].join(' ')",
              "0 {} {\"value\":0,\"writable\":true,\"enumerable\":false,\"configurable\":false}")
        check("function f() { const r = /x/g; r.exec('axbx'); return [r.lastIndex, /y/.lastIndex].join(); } f()", "2,0")
    }

    /// jsc's default sort of length >= 2 stringifies a lone non-undefined value too (observable toString, a Symbol
    /// throws); a one-element array stays untouched.
    func testSortStringifiesLoneValue() {
        check("var n = 0; var o = { toString() { n++; return 'o'; } }; [o].sort(); [o, undefined].sort(); [o, ,].sort(); "
              + "[o].toSorted(); [o, undefined].toSorted(); [undefined, o].sort((a, b) => 0); [o, o].sort(); n", "5")
        check("try { [Symbol(), undefined].sort(); 'no throw' } catch (e) { e.constructor.name + ': ' + e.message }",
              "TypeError: Cannot convert a symbol to a string")
    }
}
