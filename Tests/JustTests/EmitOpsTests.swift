// EmitOpsTests.swift — PARSE-16 (Compiler/EmitOps*.swift, EmitLiterals.swift + VM/Ops16.swift): string / template /
// tagged-template / RegExp / BigInt literals, array literals, element access, optional chains, `** in instanceof
// typeof delete`, logical assignment, computed / `**=` assignment targets, object-literal keys and `__proto__`,
// `new.target`. Each case compiles + runs through the new front end (`JustNewFront`) and asserts the result text, the
// way EmitTests does. Only Math is installed on the heap, so the cases avoid builtins (Array, Object, RegExp.prototype).
//
// Values are checked against the system jsc out of band (same snippets); where a value cannot surface without a
// builtin (a BigInt's display, a RegExp's source), the case asserts a `typeof` / template-interpolated view instead.

import XCTest
import Foundation
@testable import Just

final class EmitOpsTests: XCTestCase {

    func runNew(_ src: String) -> (String?, String?) {
        var o = JustOptions(); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        let entry: UnsafeMutablePointer<JustCode>
        do { entry = try JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code }
        catch let e as JustCompileError { if case .unsupported = e { return (nil, "unsupported") }; return (nil, "compile") }
        catch { return (nil, "compile") }
        justInstallMath(h)
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return (nil, justExceptionText(h)) }
        let t = justDisplay(v); justFree(h, v); return (t, nil)
    }

    func check(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (r, e) = runNew(src)
        XCTAssertEqual(r, expected, "\(src) -> err \(e ?? "")", file: file, line: line)
    }
    func checkErr(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (_, e) = runNew(src)
        XCTAssertEqual(e, expected, "\(src)", file: file, line: line)
    }

    // MARK: Strings and templates

    func testStrings() {
        check("'ab' + 'c'", "abc")
        check("\"x\" + 1 + true", "x1true")
        check("'a' < 'b'", "true")
        check("'ab' === 'a' + 'b'", "true")
        check("'ab' == 'a' + 'b'", "true")
        check("'z' !== 'a'", "true")
    }
    func testTemplates() {
        check("let x = 5; `v=${x + 1}!`", "v=6!")
        check("`${1}${2}${3}`", "123")
        check("`plain`", "plain")
        check("let a = 'A', b = 'B'; `${a}-${b}`", "A-B")
    }
    func testTaggedTemplates() {
        check("function t(s){ return s[0] + '|' + s.length; } t`ab`", "ab|1")
        check("function t(s, x){ return s[0] + x + s[1]; } let y = 5; t`a${y}b`", "a5b")
        check("function t(s){ return s.raw[0]; } t`a\\nb`", "a\\nb")   // raw keeps the escape
    }

    // MARK: typeof / delete

    func testTypeof() {
        check("typeof undeclaredGlobalXYZ", "undefined")
        check("typeof 'hi'", "string")
        check("typeof 1", "number")
        check("typeof true", "boolean")
        check("typeof 1n", "bigint")
        check("typeof undefined", "undefined")
        check("typeof (function(){})", "function")
        check("typeof /x/", "object")
        check("let s = 'x'; typeof s", "string")
    }
    func testDelete() {
        check("let o = { a: 1 }; delete o.a; typeof o.a", "undefined")
        check("let o = { a: 1 }; delete o.a", "true")
        check("let o = {}; let k = 'x'; o[k] = 1; delete o[k]; typeof o.x", "undefined")
        check("delete undeclaredZZZ", "true")
        check("let a = [1, 2]; delete a[0]; typeof a[0]", "undefined")
    }

    // MARK: in / instanceof / **

    func testInInstanceofPow() {
        check("let o = { a: 1 }; 'a' in o", "true")
        check("let o = { a: 1 }; 'b' in o", "false")
        check("function C(){} (new C()) instanceof C", "true")
        check("function C(){} function D(){} (new C()) instanceof D", "false")
        check("2 ** 10", "1024")
        check("2 ** 3 ** 2", "512")                                  // right-associative
        check("let b = 3; b **= 4; b", "81")
    }

    // MARK: Arrays and element access

    func testArrays() {
        check("let a = [1, 2, 3]; a[1] + a[2]", "5")
        check("[10, 20, 30].length", "3")
        check("let a = [1, , 3]; a.length", "3")                     // elision hole keeps the slot
        check("let a = [1, , 3]; typeof a[1]", "undefined")
        check("let a = []; a[0] = 7; a[0]", "7")
        check("let a = [5]; a[0] += 10; a[0]", "15")
        check("let a = [5]; a[0]++; a[0]", "6")
        check("let a = [1]; let r = a[0]++; r", "1")                  // postfix result
        check("let a = []; let k = 2; a[k] ??= 9; a[2]", "9")
    }

    // MARK: Logical assignment

    func testLogicalAssign() {
        check("let a = 0; a ||= 5; a", "5")
        check("let a = 1; a ||= 5; a", "1")
        check("let a = 2; a &&= 5; a", "5")
        check("let a = 0; a &&= 5; a", "0")
        check("let a; a ??= 7; a", "7")
        check("let a = 1; a ??= 7; a", "1")
        check("let o = {}; o.x ??= 9; o.x", "9")
        check("let o = { x: 3 }; o.x ??= 9; o.x", "3")
        check("let o = {}; let k = 'z'; o[k] ??= 4; o.z", "4")
        check("let o = { x: 0 }; o.x ||= 2; o.x", "2")
    }

    // MARK: Object-literal keys and __proto__

    func testObjectKeys() {
        check("let o = { 'a b': 1 }; o['a b']", "1")
        check("let o = { 3: 7 }; o[3]", "7")
        check("let o = { ['x' + 'y']: 9 }; o.xy", "9")
        check("let o = { a: 1, 'b': 2, 3: 3 }; o.a + o.b + o[3]", "6")
        check("let o = { __proto__: null, a: 1 }; typeof o.toString", "undefined")   // null proto: no inherited toString
        check("let p = { greet: 1 }; let o = { __proto__: p }; o.greet", "1")
    }

    // MARK: Optional chains

    func testOptionalChains() {
        check("let o = { a: { b: 3 } }; o?.a?.b", "3")
        check("let o = { a: null }; typeof o?.a?.b", "undefined")
        check("let o = null; typeof o?.a?.b", "undefined")
        check("let o = { a: [10, 20] }; o?.a?.[1]", "20")
        check("let o = { f: function(){ return 42; } }; o?.f()", "42")
        check("let o = null; typeof o?.f()", "undefined")
        check("let o = { g: function(){ return 7; } }; let k = 'g'; o?.[k]()", "7")
    }

    // MARK: new.target

    func testNewTarget() {
        check("var r; function f(){ r = (new.target === f); } new f(); r", "true")
        check("var r; function f(){ r = (new.target === undefined); } f(); r", "true")
        check("var r; function f(){ r = (() => new.target === f)(); } new f(); r", "true")
    }

    // MARK: BigInt (value viewed via typeof / template, since justDisplay renders a BigInt as `?`)

    func testBigInt() {
        check("`${10n + 5n}`", "15")
        check("`${10n * 20n}`", "200")
        check("`${2n ** 8n}`", "256")
        check("1n === 1n", "true")
        check("2n > 1n", "true")
        check("`${-5n}`", "-5")
        check("`${0xffn}`", "255")
    }

    // MARK: Errors (jsc's full text, PARSE-24 source appender; `in` uses the capital-O "Object" form).

    func testErrors() {
        checkErr("'a' in 5", "TypeError: 5 is not an Object. (evaluating ''a' in 5')")
    }
}
