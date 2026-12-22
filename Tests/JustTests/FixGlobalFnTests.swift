// FixGlobalFnTests.swift — FIX-GLOBALFN: a sloppy (indirect) eval's function declaration over an existing
// CONFIGURABLE global property (read-only data or accessor) is CreateGlobalFunctionBinding(D = true): the property
// becomes {fn, W, E, C}. justEvalDeclare left such a property as it was and relied on the eval code's putVar store,
// which a read-only / getter-only property silently refused (`__emA()` -> "__emA is not a function ... is 1").
// The cases warm the global-var ICs (getVar / putVar / call sites) on the old property first. Expected = the system
// jsc's output. JUST_POISON=1 runs on a poisoning heap.

import XCTest
import Foundation
@testable import Just

final class FixGlobalFnTests: XCTestCase {

    static let table = #"""
var out = [];
function desc(n) { var d = Object.getOwnPropertyDescriptor(globalThis, n); return [typeof d.value, d.writable, d.enumerable, d.configurable, "get" in d].join(); }
// cold
Object.defineProperty(globalThis, "__gA", { value: 1, writable: false, enumerable: false, configurable: true });
(0, eval)("function __gA() { return 7; }");
out.push("cold " + __gA() + " " + desc("__gA"));
// getVar IC warm on the read-only slot
Object.defineProperty(globalThis, "__gB", { value: 1, writable: false, enumerable: false, configurable: true });
function rdB() { return __gB; }
var s = 0; for (var i = 0; i < 1000; i++) s += rdB();
(0, eval)("function __gB() { return 9; }");
out.push("warmRead " + s + " " + rdB()() + " " + desc("__gB"));
// putVar IC warm (writable first), then read-only, then the eval
var __gC = 0;
function wrC(v) { __gC = v; }
for (var i = 0; i < 1000; i++) wrC(i);
Object.defineProperty(globalThis, "__gD", { value: 1, writable: false, enumerable: false, configurable: true });
function wrD(v) { __gD = v; }
for (var i = 0; i < 1000; i++) wrD(i);
(0, eval)("function __gD() { return 11; }");
out.push("warmWrite " + __gD() + " " + desc("__gD"));
wrD(5); out.push("afterWrite " + __gD);
// call site warm on a configurable function-valued read-only property
Object.defineProperty(globalThis, "__gE", { value: function () { return 1; }, writable: false, enumerable: false, configurable: true });
function callE() { return __gE(); }
var t = 0; for (var i = 0; i < 1000; i++) t += callE();
(0, eval)("function __gE() { return 2; }");
out.push("warmCall " + t + " " + callE() + " " + desc("__gE"));
// configurable accessor (getter only), read in a loop first
Object.defineProperty(globalThis, "__gF", { get: function () { return 1; }, configurable: true });
for (var i = 0; i < 100; i++) __gF;
(0, eval)("function __gF() { return 3; }");
out.push("accessor " + __gF() + " " + desc("__gF"));
// non-configurable writable enumerable: value only, attributes kept
Object.defineProperty(globalThis, "__gG", { value: 1, writable: true, enumerable: true, configurable: false });
function rdG() { return __gG; }
for (var i = 0; i < 1000; i++) rdG();
(0, eval)("function __gG() { return 4; }");
out.push("nonConfigurable " + rdG()() + " " + desc("__gG"));
// absent
(0, eval)("function __gH() { return 5; }");
out.push("absent " + __gH() + " " + desc("__gH"));
out.join("\n")
"""#

    /// The system jsc's output for `table`.
    static let expected = #"""
cold 7 function,true,true,true,false
warmRead 1000 9 function,true,true,true,false
warmWrite 11 function,true,true,true,false
afterWrite 5
warmCall 1000 2 function,true,true,true,false
accessor 3 function,true,true,true,false
nonConfigurable 4 function,true,true,false,false
absent 5 function,true,true,true,false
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

    func testTableMatchesJsc() {
        var off = JustPassSwitches(); off.fuse = false
        for (name, p) in [("default", JustPassSwitches()), ("JUST_FUSE=0", off)] {
            let got = run(Self.table, p).split(separator: "\n", omittingEmptySubsequences: false)
            let want = Self.expected.split(separator: "\n", omittingEmptySubsequences: false)
            XCTAssertEqual(got.count, want.count, "\(name): \(got)")
            for (g, w) in zip(got, want) where g != w { XCTFail("\(name): \(g)  !=  jsc \(w)") }
        }
    }
}
