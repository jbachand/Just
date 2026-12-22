// FixFusedPrimTests.swift — FIX-FUSEDPRIM: the fused field ops (arithLF2L `d = a op o.f`, arithFF `a.f op b.g`)
// with a primitive base read the property through GetV (receiver = the primitive) on the slow path, as the unfused
// getLocField does; null / undefined throw the unfused text, quoting the second read for arithFF's second base
// (JustAppender.evaluatingAlt). Each shape x string / number / boolean / symbol / BigInt / null / undefined / object
// base, fused and with JUST_FUSE=0; expected = the system jsc's output. JUST_POISON=1 runs on a poisoning heap.

import XCTest
import Foundation
@testable import Just

final class FixFusedPrimTests: XCTestCase {

    static let table = #"""
Number.prototype.pz = 7; Boolean.prototype.pz = 8; String.prototype.pz = 9; Symbol.prototype.pz = 10; BigInt.prototype.pz = 11;
Object.defineProperty(Number.prototype, 'rs', { get: function () { 'use strict'; return typeof this === 'number' ? 1 : 100 } });
Object.defineProperty(String.prototype, 'rl', { get: function () { return typeof this === 'object' ? 2 : 200 } });
var B = ["ab", 5, true, Symbol(), 10n, null, undefined, {pz: 3, length: 4, rs: 5, rl: 6}];
var N = ["str", "num", "bool", "sym", "big", "null", "undef", "obj"];
function lf_len(o) { var s = 0; for (var k = 0; k < 2; k++) { var p = B[o]; s += p.length } return s }
function lf_pz(o) { var s = 0; for (var k = 0; k < 2; k++) { var p = B[o]; s += p.pz } return s }
function lf_sub(o) { var s = 100; for (var k = 0; k < 2; k++) { var p = B[o]; s = s - p.pz } return s }
function lf_or(o) { var s = 1; for (var k = 0; k < 2; k++) { var p = B[o]; s = (s * p.pz) | 0 } return s }
function lf_rs(o) { var s = 0; for (var k = 0; k < 2; k++) { var p = B[o]; s += p.rs } return s }
function lf_rl(o) { var s = 0; for (var k = 0; k < 2; k++) { var p = B[o]; s += p.rl } return s }
function lf_str(o) { var s = ""; for (var k = 0; k < 2; k++) { var p = B[o]; s += p.length } return s }
function ff_a(o) { var r; for (var k = 0; k < 2; k++) { var a = B[o], b = B[7]; r = a.pz + b.pz } return r }
function ff_b(o) { var r; for (var k = 0; k < 2; k++) { var a = B[7], b = B[o]; r = a.pz * b.pz } return r }
function ff_ab(o) { var r; for (var k = 0; k < 2; k++) { var a = B[o], b = B[o]; r = a.length - b.pz } return r }
function ff_rs(o) { var r; for (var k = 0; k < 2; k++) { var a = B[o], b = B[1]; r = a.rs + b.rs } return r }
var fs = [lf_len, lf_pz, lf_sub, lf_or, lf_rs, lf_rl, lf_str, ff_a, ff_b, ff_ab, ff_rs];
var out = [];
for (var i = 0; i < fs.length; i++) for (var j = 0; j < B.length; j++) {
  var r; try { r = String(fs[i](j)) } catch (e) { r = e.constructor.name + ": " + e.message }
  out.push(fs[i].name + "/" + N[j] + " = " + r);
}
function orig(){ var s=0; for (var k=0;k<1;k++){ var o="ab"; s += o.length;} return s }
out.push("orig = " + orig()); out.join("\n")
"""#

    /// The system jsc's output for `table` (one line per shape / base).
    static let expected = #"""
lf_len/str = 4
lf_len/num = NaN
lf_len/bool = NaN
lf_len/sym = NaN
lf_len/big = NaN
lf_len/null = TypeError: null is not an object (evaluating 'p.length')
lf_len/undef = TypeError: undefined is not an object (evaluating 'p.length')
lf_len/obj = 8
lf_pz/str = 18
lf_pz/num = 14
lf_pz/bool = 16
lf_pz/sym = 20
lf_pz/big = 22
lf_pz/null = TypeError: null is not an object (evaluating 'p.pz')
lf_pz/undef = TypeError: undefined is not an object (evaluating 'p.pz')
lf_pz/obj = 6
lf_sub/str = 82
lf_sub/num = 86
lf_sub/bool = 84
lf_sub/sym = 80
lf_sub/big = 78
lf_sub/null = TypeError: null is not an object (evaluating 'p.pz')
lf_sub/undef = TypeError: undefined is not an object (evaluating 'p.pz')
lf_sub/obj = 94
lf_or/str = 81
lf_or/num = 49
lf_or/bool = 64
lf_or/sym = 100
lf_or/big = 121
lf_or/null = TypeError: null is not an object (evaluating 'p.pz')
lf_or/undef = TypeError: undefined is not an object (evaluating 'p.pz')
lf_or/obj = 9
lf_rs/str = NaN
lf_rs/num = 2
lf_rs/bool = NaN
lf_rs/sym = NaN
lf_rs/big = NaN
lf_rs/null = TypeError: null is not an object (evaluating 'p.rs')
lf_rs/undef = TypeError: undefined is not an object (evaluating 'p.rs')
lf_rs/obj = 10
lf_rl/str = 4
lf_rl/num = NaN
lf_rl/bool = NaN
lf_rl/sym = NaN
lf_rl/big = NaN
lf_rl/null = TypeError: null is not an object (evaluating 'p.rl')
lf_rl/undef = TypeError: undefined is not an object (evaluating 'p.rl')
lf_rl/obj = 12
lf_str/str = 22
lf_str/num = undefinedundefined
lf_str/bool = undefinedundefined
lf_str/sym = undefinedundefined
lf_str/big = undefinedundefined
lf_str/null = TypeError: null is not an object (evaluating 'p.length')
lf_str/undef = TypeError: undefined is not an object (evaluating 'p.length')
lf_str/obj = 44
ff_a/str = 12
ff_a/num = 10
ff_a/bool = 11
ff_a/sym = 13
ff_a/big = 14
ff_a/null = TypeError: null is not an object (evaluating 'a.pz')
ff_a/undef = TypeError: undefined is not an object (evaluating 'a.pz')
ff_a/obj = 6
ff_b/str = 27
ff_b/num = 21
ff_b/bool = 24
ff_b/sym = 30
ff_b/big = 33
ff_b/null = TypeError: null is not an object (evaluating 'b.pz')
ff_b/undef = TypeError: undefined is not an object (evaluating 'b.pz')
ff_b/obj = 9
ff_ab/str = -7
ff_ab/num = NaN
ff_ab/bool = NaN
ff_ab/sym = NaN
ff_ab/big = NaN
ff_ab/null = TypeError: null is not an object (evaluating 'a.length')
ff_ab/undef = TypeError: undefined is not an object (evaluating 'a.length')
ff_ab/obj = 1
ff_rs/str = NaN
ff_rs/num = 2
ff_rs/bool = NaN
ff_rs/sym = NaN
ff_rs/big = NaN
ff_rs/null = TypeError: null is not an object (evaluating 'a.rs')
ff_rs/undef = TypeError: undefined is not an object (evaluating 'a.rs')
ff_rs/obj = 6
orig = 2
"""#

    private func run(_ src: String, _ passes: JustPassSwitches) -> String {
        var o = JustPassesOff.options(passes); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        guard let entry = try? JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code else { return "compile" }
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return "throws " + justExceptionText(h) }
        let t = justDisplay(v); justFree(h, v); return t
    }

    func testTableMatchesJscFusedAndUnfused() {
        var off = JustPassSwitches(); off.fuse = false
        for (name, p) in [("fused", JustPassSwitches()), ("JUST_FUSE=0", off)] {
            let got = run(Self.table, p).split(separator: "\n", omittingEmptySubsequences: false)
            let want = Self.expected.split(separator: "\n", omittingEmptySubsequences: false)
            XCTAssertEqual(got.count, want.count, name)
            for (g, w) in zip(got, want) where g != w { XCTFail("\(name): \(g)  !=  jsc \(w)") }
        }
    }

    /// The reported repro, and the fused op really is on the path (the probe compiles with fusion on).
    func testReportedRepro() {
        let src = "function f(){ var s=0; for (var k=0;k<1;k++){ var o=\"ab\"; s += o.length;} return s } f()"
        XCTAssertEqual(run(src, JustPassSwitches()), "2")
        var off = JustPassSwitches(); off.fuse = false
        XCTAssertEqual(run(src, off), "2")
    }
}
