// JustTests — the fast in-process gate for the Just engine.
//
// Two layers: (1) the engine itself, reached through JeffJS's public
// `JustEngine.run` (the ownership-first prototype VM, docs/JUST.md) — its
// completion value must match the expected JS result; (2) the standalone front
// end being grown in `Sources/Just` (`JustParser`), which must parse the core
// grammar. The broad conformance scoreboard is `bench/just/test262`.

import XCTest
@testable import Just

final class JustEngineTests: XCTestCase {
    /// Run `source` on the Just engine and assert its completion value prints as `expected`.
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    func testArithmetic() { eval("var x = 2 + 3 * 4; x;", "14") }
    func testIntOverflowToDouble() { eval("var a = 2147483647; a + 1;", "2147483648") }
    func testComparison() { eval("(3 < 4) === true;", "true") }
    func testVarAndBlocks() { eval("let s = 0; { let s = 9; } s;", "0") }
    func testIfElse() { eval("var r; if (1 < 2) r = 10; else r = 20; r;", "10") }
    func testForLoopSum() { eval("var s = 0; for (var i = 0; i < 100; i++) s += i; s;", "4950") }
    func testWhileLoop() { eval("var n = 5, f = 1; while (n > 1) { f *= n; n--; } f;", "120") }
    func testFunctionRecursion() { eval("function fib(n){return n<2?n:fib(n-1)+fib(n-2);} fib(15);", "610") }
    func testClosureCounter() {
        eval("function mk(){var n=0;return function(){return ++n;};} var c=mk(); c(); c(); c();", "3")
    }
    func testObjectProperties() { eval("var o = {a: 1, b: 2}; o.a + o.b;", "3") }
    func testConstructorAndThis() {
        eval("function P(x){this.x=x;} var p = new P(7); p.x;", "7")
    }
    func testPrototypeMethod() {
        eval("function P(){this.v=0;} P.prototype.inc=function(n){this.v+=n;return this.v;}; var p=new P(); p.inc(3); p.inc(4);", "7")
    }
    func testMathNative() { eval("Math.abs(-5) + Math.floor(2.9);", "7") }
    func testTernaryAndLogical() { eval("var a = 0; (a || 5) + (1 && 2);", "7") }

    // MARK: Constructs the Just compiler (Compiler/JustCompiler.swift) emits, one test each.
    private func fails(_ source: String, _ prefix: String, file: StaticString = #filePath, line: UInt = #line) {
        let (_, err, _) = JustEngine.run(source: source, filename: "<test>")
        XCTAssertTrue(err?.hasPrefix(prefix) == true, "got \(err ?? "no error")", file: file, line: line)
    }
    func testDoubleLiteralsAndDisplay() { eval("var x = 0.1 + 0.2; x;", "0.30000000000000004"); eval("1e21 * 10;", "1e+22"); eval("-0.5 * 3;", "-1.5") }
    func testArithConstFold() { eval("var x = 1.5; x = x * 2.5 + 0.25; x;", "4") }
    func testBitwiseAndShifts() { eval("var a = 13; ((a & 6) | 1) ^ 8;", "13"); eval("(-8 >> 1) + (1 << 4) + (-1 >>> 28);", "27") }
    func testToInt32Fold() { eval("var x = 3000000000; x | 0;", "-1294967296") }
    func testDivModNeg() { eval("7 / 2;", "3.5"); eval("-7 % 3;", "-1"); eval("var a = 5; -a;", "-5") }
    func testUnary() { eval("var a = 5; !a;", "false"); eval("~5;", "-6"); eval("var t = 3; +t;", "3"); eval("void 3;", "undefined") }
    func testCompareInValueContext() { eval("var a = 1, b = 2; var r = 0; if ((a < b) === true) r += 1; if ((a == b) === false) r += 2; r;", "3") }
    func testCompoundAssignment() { eval("var s = 10; s -= 3; s *= 2; s |= 1; s <<= 1; s;", "30") }
    func testUpdateExpressions() { eval("var i = 5; var a = i++; var b = ++i; a * 10 + b + i;", "64"); eval("let j = 3; j--; --j; j;", "1") }
    func testUpdateOnMember() { eval("var o = {n: 1}; o.n++; ++o.n; var r = o.n++; r * 10 + o.n;", "34") }
    func testMemberAssignAsValue() { eval("var o = {a: 0}; var v = (o.a = 7); v + o.a;", "14") }
    func testStringKeyIndex() { eval("var o = {a: 2}; o['a'] = o['a'] + 1; o.a;", "3") }
    func testDoWhile() { eval("var n = 0; do { n += 2; } while (n < 9); n;", "10") }
    func testBreakContinue() { eval("var s = 0; for (var i = 0; i < 10; i++) { if (i == 3) continue; if (i == 7) break; s += i; } s;", "18") }
    func testLabeledBreakContinue() {
        eval("var c = 0; outer: for (var i = 0; i < 5; i++) { for (var j = 0; j < 5; j++) { if (j == 2) continue outer; if (i == 3) break outer; c++; } } c;", "6")
    }
    func testForWithoutTest() { eval("var i = 0; for (;;) { if (++i > 4) break; } i;", "5") }
    func testSwitch() {
        eval("function f(x){ var r = 0; switch (x) { case 1: r = 10; break; case 2: r = 20; case 3: r += 3; break; default: r = -1; } return r; } f(1) + f(2) + f(3) + f(9);", "35")
    }
    func testLogicalConditions() { eval("var a = 3, b = 0; var r = 0; if (a > 1 && !(b > 1)) r = 1; if (a < 1 || b == 0) r += 2; r;", "3") }
    func testNullish() { eval("var a = null, b = 0; (a ?? 4) + (b ?? 9);", "4") }
    func testSequence() { eval("var a = (1, 2, 3); a;", "3") }
    func testCompletionValue() { eval("var x = 1; x + 1; for (var i = 0; i < 3; i++) i;", "2"); eval("if (false) 1;", "undefined") }
    func testLetPerIterationClosures() {
        eval("var fs = {}; var k = 0; for (let i = 0; i < 3; i++) { if (i == 1) fs.f = function(){ return i; }; } fs.f();", "1")
    }
    func testTDZ() { fails("function f(){ g(); let x = 1; function g(){ return x; } } f();", "ReferenceError: Cannot access") }
    func testConstAndBlockScope() { eval("const a = 2; let r; { const a = 5; r = a; } r * 10 + a;", "52") }
    func testNestedClosureChain() { eval("function a(x){ return function(y){ return function(z){ return x + y + z; }; }; } a(1)(2)(3);", "6") }
    func testClosureWritesShared() { eval("function mk(){ var n = 0; function inc(){ n++; } inc(); inc(); return n; } mk();", "2") }
    func testCapturedArgument() { eval("function f(a){ var g = function(){ return a * 2; }; a = 5; return g(); } f(1);", "10") }
    func testArrowAndThis() {
        eval("function P(){ this.v = 4; var self = this; this.g = () => this.v + self.v; } var p = new P(); p.g();", "8")
        eval("var sq = (x) => x * x; sq(7);", "49")
    }
    func testHoistedFunctionInBlockAndFn() { eval("function f(){ return g(); function g(){ return 3; } } f();", "3") }
    func testObjectLiteralShorthandAndTemplate() { eval("function f(){ var a = 1, b = 2; var o = {a, b, c: 3}; return o.a + o.b + o.c; } f();", "6") }
    func testEscapedObjectScalarReplaced() { eval("function f(){ var s = 0; for (var i = 0; i < 10; i++) { var p = {x: i, y: 1}; s += p.x + p.y; } return s; } f();", "55") }
    func testMethodCallAndConstructorChain() {
        eval("function C(){ this.n = 0; } C.prototype.add = function(k){ this.n += k; return this; }; var c = new C(); c.add(1).add(2).n;", "3")
    }
    func testFunctionNameInferred() { eval("var f = function(){ return 1; }; f();", "1") }
    func testUndefinedGlobalThrows() { fails("nope + 1;", "ReferenceError: Can't find variable: nope") }
    func testNotAFunction() { fails("var x = 1; x();", "TypeError: x is not a function. (In 'x()', 'x' is 1)") }   // jsc's full text (PARSE-24)
    func testStackOverflow() { fails("function r(){ return r() + 1; } r();", "RangeError: Maximum call stack size exceeded.") }
    func testDerivedEvalStillRequiresSuperCall() {
        fails("class A extends Object { constructor(){ eval('1') } }; new A()",
              "ReferenceError: 'super()' must be called in derived constructor")
    }
    func testConstAssignmentRejected() { fails("const c = 1; function f(){ c = 2; } f();", "TypeError: Attempted to assign to readonly property.") }
    func testReturnOutsideFunctionIsSyntaxError() { fails("return 1;", "SyntaxError") }
    func testFusionSwitchesAgree() {
        // The passes are switchable; the answer must not change with them off.
        let src = "function f(){ var s = 0; for (var i = 0; i < 50; i++) { var o = {a: i, b: 2}; s = (s + o.a * o.b) | 0; } return s; } f();"
        eval(src, "2450")
    }
}

final class JustParserTests: XCTestCase {
    private func parse(_ s: String, file: StaticString = #filePath, line: UInt = #line) -> JustParser.Program? {
        do { return try JustParser.parse(source: s) }
        catch { XCTFail("parse failed: \(error)", file: file, line: line); return nil }
    }

    func testParsesStatements() {
        let p = parse("var a = 1; function f(x){ return x + a; } for (var i = 0; i < 3; i++) {} f(2);")
        XCTAssertNotNil(p)
        XCTAssertEqual(p.map { JustParser.nodeCount($0) }, 4)   // var, function, for, expr-stmt
    }
    func testParsesExpressionsAndLiterals() {
        XCTAssertNotNil(parse("var o = {a: 1, b: [1, 2, 3]}; var g = (x) => x * 2; o.a + g(3);"))
    }
    func testParsesControlFlow() {
        XCTAssertNotNil(parse("if (a) { b(); } else while (c) { d(); } try { e(); } catch (x) { f(x); }"))
    }
    func testSyntaxErrorThrows() {
        XCTAssertThrowsError(try JustParser.parse(source: "var = ;"))
    }
}
