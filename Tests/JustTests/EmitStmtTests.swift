// EmitStmtTests.swift — PARSE-17 (Compiler/EmitStmt.swift, EmitControl.swift, EmitStmtCore.swift): statements and
// control flow through the new front end (`JustNewFront`): completion values (ES UpdateEmpty), the
// finally × break / continue / return matrix, IteratorClose on every exit path, Annex B function declarations
// (blocks, `if`, labels, switch), the Annex B for-in initializer, and the `with` refusal.
//
// Every expected value was captured from the system jsc: `String((0, eval)(src))`, or "THROW <Error name>".
// The spec tests cover cases where JSC differs on loop completion and labelled function declarations.

import XCTest
@testable import Just

final class EmitStmtTests: XCTestCase {

    func runNew(_ src: String) -> (String?, String?) {
        var o = JustOptions(); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        let entry: UnsafeMutablePointer<JustCode>
        do { entry = try JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code }
        catch let e as JustCompileError {
            switch e { case .unsupported(let w): return (nil, "unsupported \(w)"); case .syntax: return (nil, "SyntaxError") }
        }
        catch { return (nil, "compile") }
        justInstallMath(h)
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return (nil, justExceptionText(h)) }
        let t = justDisplay(v); justFree(h, v); return (t, nil)
    }

    static let jscCases: [(String, String)] = [
        ("1; if (true) {}", "undefined"),
        ("1; if (false) 2;", "undefined"),
        ("1; if (true) 2; else 3;", "2"),
        ("1; if (false) 2; else ;", "undefined"),
        ("1; {}", "1"),
        ("1; var x = 2;", "1"),
        ("1; function f(){}", "1"),
        ("1; ;", "1"),
        ("1; while (false) ;", "undefined"),
        ("1; do ; while (false)", "undefined"),
        ("1; do { 2; } while (false)", "2"),
        ("1; for (;false;) ;", "undefined"),
        ("1; for (var i = 0; i < 3; i++) i;", "2"),
        ("1; for (var i = 0; i < 3; i++) { if (i == 1) continue; i; }", "2"),
        ("1; for (var i = 0; i < 3; i++) { i; if (i == 1) break; }", "undefined"),
        ("1; while (true) { break; }", "undefined"),
        ("1; while (true) { 2; break; }", "2"),
        ("1; L: { 2; break L; }", "2"),
        ("1; L: { break L; }", "1"),
        ("1; L: { 2; if (true) break L; }", "undefined"),
        ("1; L: if (true) { 2; break L; }", "2"),
        ("1; outer: while (true) { 2; while (true) { break outer; } }", "undefined"),
        ("1; outer: while (true) { 2; while (true) { 3; break outer; } }", "3"),
        ("1; switch (1) {}", "undefined"),
        ("1; switch (1) { case 1: }", "undefined"),
        ("1; switch (1) { case 1: 2; }", "2"),
        ("1; switch (1) { case 1: 2; case 3: 4; }", "4"),
        ("1; switch (1) { case 1: 2; break; case 3: 4; }", "2"),
        ("1; switch (5) { case 1: 2; default: 7; }", "7"),
        ("1; switch (5) { case 1: 2; default: }", "undefined"),
        ("1; switch (1) { case 1: break; }", "undefined"),
        ("1; switch (1) { case 1: 2; case 2: break; }", "2"),
        ("1; try { 2 } catch (e) { 3 }", "2"),
        ("1; try { throw 2 } catch (e) { 3 }", "3"),
        ("1; try { throw 2 } catch (e) { }", "undefined"),
        ("1; try { } catch (e) { 3 }", "undefined"),
        ("1; try { 2 } finally { 3 }", "2"),
        ("1; try { } finally { 3 }", "undefined"),
        ("1; try { throw 2 } catch (e) { 4 } finally { 3 }", "4"),
        ("1; L: try { 2; break L; } finally { 3 }", "2"),
        ("1; L: try { 2 } finally { 3; break L; }", "3"),
        ("1; L: try { 2 } finally { break L; }", "undefined"),
        ("1; do { try { 2; continue; } finally { 3 } } while (false)", "2"),
        ("1; do { try { 2; break; } finally { 3 } } while (false)", "2"),
        ("1; var c = 0; do { c++; try { 2; continue; } finally { 3 } } while (c < 2)", "2"),
        ("1; do { 4; try { break; } finally { } } while (false)", "undefined"),
        ("1; do { 4; try { break; } finally { 5 } } while (false)", "undefined"),
        ("1; L: { 4; try { break L; } finally { 5; } }", "undefined"),
        ("1; L: { try { 4; } finally { 5; break L; } }", "5"),
        ("1; for (var k in {a:1}) ;", "undefined"),
        ("1; for (var k in {a:1}) 2;", "2"),
        ("1; x: 2;", "2"),
        ("1; x: y: 2;", "2"),
        ("1; x: while (true) { 3; break x; }", "3"),
        ("1; x: { }", "1"),
        ("1; L: { 3; { 4; break L; } }", "4"),
        ("1; do { 2; if (true) continue; } while (false)", "undefined"),
        ("1; while (true) { if (true) { break; } }", "undefined"),
        ("1; var a = 0; while (a < 2) { a++; if (a == 2) ; else 7; }", "undefined"),
        ("1; if (true) { 2; } else {}", "2"),
        ("1; try { 2; } finally { }", "2"),
        ("1; try { throw 1 } catch (e) { } finally { 3 }", "undefined"),
        ("1; do { 2; if (true) { 3; break; } 4; } while (false)", "3"),
        ("5; do { 6; if (true) { break; } 7; } while (false)", "undefined"),
        ("8; do { 9; if (true) { 10; continue; } 11; } while (false)", "10"),
        ("12; do { 13; if (true) { continue; } 14; } while (false)", "undefined"),
        ("1; a: { 2; b: { 3; break a; } 4; }", "3"),
        ("1; 2; 3;", "3"),
        ("1; var q = 0; while (q < 3) { q++; } ", "2"),
        ("1; var q = 0; while (q < 3) { q++; } 9;", "9"),
        ("1; L: { 2; { 3; } break L; 4; }", "3"),
        ("1; L: { 2; if (false) break L; 4; }", "4"),
        ("1; switch (1) { case 1: 2; case 2: { break; } }", "2"),
        ("1; L: { 3; try { 4; break L; } catch (e) {} }", "4"),
        ("1; L: { 3; try { break L; } catch (e) {} }", "undefined"),
        ("if (true) function f(){ return 3 } f()", "3"),
        ("if (false) ; else function f(){ return 4 } f()", "4"),
        ("L: function g(){ return 5 } g()", "5"),
        ("L: M: function g(){ return 6 } g()", "6"),
        ("for (var x = 1 in {}) ; x", "1"),
        ("var o = {}; for (o.p in {a:1}) ; o.p === undefined ? 0 : 1", "1"),
        ("var o = {a:{}}; for (o.a.b in {q:1}) ; 1", "1"),
        ("var r = 0; for (var k in {a:1, b:2}) r++; r", "2"),
        ("var r = 0; L: for (var k in {a:1, b:2}) { r++; break L; } r", "1"),
        ("var i = 0; while (true) { i++; if (i > 3) break; } i", "4"),
        ("var i = 0; do { i++; continue; } while (i < 5); i", "5"),
        ("var r = 0; switch (2) { case 1: r = 1; case 2: r += 2; case 3: r += 3; break; default: r = 9 } r", "5"),
        ("var r = 0; switch (7) { case 1: r = 1; default: r = 9; case 3: r += 3; } r", "12"),
        ("var r = 0; switch (3) { case 1: r = 1; default: r = 9; case 3: r += 3; } r", "3"),
        ("var r = 0; L: switch (1) { case 1: for (;;) { break L; } r = 5; } r", "0"),
        ("function f() { try { return 1 } finally { return 2 } } f()", "2"),
        ("function f() { try { throw 1 } finally { return 2 } } f()", "2"),
        ("function f() { var r = 0; for (var i = 0; i < 3; i++) { try { if (i == 1) continue; r += 10; } finally { r += 1; } } return r } f()", "23"),
        ("function f() { var r = 0; for (var i = 0; i < 3; i++) { try { if (i == 1) break; r += 10; } finally { r += 1; } } return r } f()", "12"),
        ("function f() { var r = 0; L: for (var i = 0; i < 3; i++) { for (var j = 0; j < 3; j++) { try { if (j == 1) continue L; r += 10; } finally { r += 1; } } } return r } f()", "36"),
        ("function f() { var r = 0; try { try { return 1 } finally { r = 5 } } finally { r += 1 } } f()", "1"),
        ("var r = 0; function f() { try { try { return 1 } finally { r = 5 } } finally { r += 1 } } f() + r", "7"),
        ("function f() { var r = 0; L: try { try { break L; } finally { r += 1 } } finally { r += 10 } return r } f()", "11"),
        ("function f() { var r = 0; try { r = 1; throw 2 } catch (e) { r += e } finally { r += 10 } return r } f()", "13"),
        ("function f() { try { throw 1 } catch (e) { return e } finally { } } f()", "1"),
        ("function f() { try { throw 1 } catch (e) { throw 2 } finally { return 3 } } f()", "3"),
        ("function f() { for (var i = 0; i < 3; i++) { try { return i } finally { if (i == 0) continue; } } return 9 } f()", "1"),
        ("function f() { for (var i = 0; i < 3; i++) { try { return i } finally { if (i < 2) continue; } } return 9 } f()", "2"),
        ("function f() { var i = 0; while (true) { try { i++; if (i < 3) continue; break; } finally { i += 10 } } return i } f()", "22"),
        ("function f() { var r = 0; do { try { r++ } finally { break } } while (true); return r } f()", "1"),
        ("var log = 0; function f() { try { try { throw 1 } finally { log += 1 } } catch (e) { return log + e } } f()", "2"),
        ("try { throw 1 } catch { 2 }", "2"),
        ("L: { try { throw 1 } catch (e) { break L; } }", "undefined"),
        ("{ function f(){ return 1 } } f()", "1"),
        ("function g() { { function f(){ return 2 } } return f() } g()", "2"),
        ("function g() { if (true) { function f(){ return 3 } } return f() } g()", "3"),
        ("{ L: function f(){ return 7 } } f()", "7"),
        ("L: function f(){ return 8 } f()", "8"),
        ("switch (1) { case 1: function f(){ return 9 } } f()", "9"),
        ("function g() { let f = 1; { function f(){ return 2 } } return f } g()", "1"),
        ("{ function a(){ return 1 } function a(){ return 2 } } a()", "2"),
        ("{ l: function a(){} let a; }", "undefined"),
        ("l: function a(){ return 3 } var a; a()", "3"),
        ("{ l: function a(){ return 1 } l2: function a(){ return 2 } } a()", "2"),
        ("{ function a(){ return 1 } } { function a(){ return 2 } } a()", "2"),
        ("function f(){ var r = g(); { function g(){ return 5 } r = r + g(); } return r } function g() { return 1 } f()", "THROW TypeError"),
        ("function f(){ try { g(); } catch (e) { return 7 } { function g(){} } } f()", "7"),
        ("function f(x){ switch (x) { case 1: function q(){ return 4 } } return q; } f(1)() + (f(2) === undefined ? 10 : 0)", "14"),
        ("{ function hz(){ return 1; } } 0;", "0"),
        ("function f(){ { function h(){ return 1; } return h(); } } f();", "1"),
        ("function f(){ { function h(){ return 1; } } return h(); } f();", "1"),
        ("if (1) function k(){ return 6 } k()", "6"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } for (var v of g()) { break } c", "1"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } for (var v of g()) { } c", "1"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } L: for (var v of g()) { for (var w of g()) { break L } } c", "2"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } L: for (var v of g()) { for (var w of g()) { continue L } } c", "3"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } function f() { for (var v of g()) { for (var w of g()) { return c } } } f() + c * 10", "20"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } try { for (var v of g()) { throw 5 } } catch (e) { } c", "1"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } for (var v of g()) { try { break } finally { c += 10 } } c", "11"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } function f() { for (var v of g()) { try { return 3 } finally { c += 10 } } } f() + c * 100", "1103"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } L: { for (var v of g()) { break L } } c", "1"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } for (var v of g()) { L: { break L } } c", "1"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } for (var v of g()) { switch (v) { case 1: break } } c", "1"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } var r = 0; for (var v of g()) { try { continue } finally { r++ } } c * 10 + r", "12"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } function f() { L: for (var v of g()) { try { for (var w of g()) { try { break L } finally { c += 100 } } } finally { c += 10 } } return c } f()", "112"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } var r = 0; for (let v of g()) { r += v; } r * 10 + c", "31"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } function* h() { for (var v of g()) { yield v } } var it = h(); it.next(); it.return(5); c", "1"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } 1; for (var v of g()) v;", "2"),
        ("var c = 0; function* g(){ try { yield 1; yield 2 } finally { c++ } } var o = {}; for (o.p of g()) ; o.p", "2"),
    ]

    func testJscCases() {
        var bad: [String] = []
        for (src, want) in EmitStmtTests.jscCases {
            let (r, e) = runNew(src)
            if want.hasPrefix("THROW ") {
                let name = String(want.dropFirst(6))
                if r != nil || !(e ?? "").hasPrefix(name) { bad.append("\(src)\n  want \(want) got \(r ?? "err:\(e ?? "")")") }
            } else if r != want {
                bad.append("\(src)\n  want \(want) got \(r ?? "err:\(e ?? "")")")
            }
        }
        for b in bad.prefix(30) { print(b) }
        XCTAssertEqual(bad.count, 0)
    }

    /// Spec (and test262 / QuickJS) where JSC deviates: `if (c) break;` without braces is UpdateEmpty(break, undefined).
    func testSpecOverJSC() {
        XCTAssertEqual(runNew("function* g(){ yield 1; yield 2 } 1; for (var v of g()) { if (v == 2) break; v; }").0, "undefined")
        XCTAssertEqual(runNew("1; do { 2; if (true) break; 3; } while (false)").0, "undefined")
        XCTAssertEqual(runNew("1; var i = 0; while (true) { i++; if (i == 2) break; i; }").0, "undefined")
    }

    func testCheckedLexicalWritesEvaluateRHSBeforeCheckingBinding() {
        XCTAssertEqual(runNew("""
            (function(){
                const result = [];
                const record = (fn) => { try { result.push(fn()); } catch(e) { result.push(e.name); } };
                let count = 0;
                { record(() => before = ++count); const before = 0; record(() => before = ++count); }
                { try { local = ++count; } catch(e) { result.push(e.name); } let local; result.push(local = 7); }
                function byCase(n){ switch(n){case 0: let x = 2; case 1: return x = ++count;} }
                record(() => byCase(0)); record(() => byCase(1));
                record(() => (function(a=(b=++count), b){})());
                return result.join(',') + ':' + count;
            })()
            """).0, "ReferenceError,TypeError,ReferenceError,7,4,ReferenceError,ReferenceError:6")
    }

    func testLabelledGlobalFunctionCannotRedeclareLexical() {
        // ECMA-262 8.2.12 and 16.1.1 put a top-level labelled function name in VarDeclaredNames
        // and reject its collision with a lexical declaration. JSC accepts both declaration orders.
        let rt = JustRuntime()
        defer { rt.teardown() }
        let ctx = rt.newContext()
        for declaration in ["label: function a(){} let a;", "let a; l: function a(){}"] {
            let source = "globalThis.ranBeforeCollision = true; " + declaration
            let result = ctx.eval(source: source, filename: "labelled-function-redeclaration.js")
            defer { ctx.release(result) }
            guard result.isException else {
                XCTFail("Expected SyntaxError for \(declaration)")
                continue
            }
            let error = ctx.takeException()
            let name = ctx.get(error, "name")
            let marker = ctx.get(ctx.global, "ranBeforeCollision")
            defer { ctx.release(marker); ctx.release(name); ctx.release(error) }
            XCTAssertEqual(ctx.string(of: name), "SyntaxError", declaration)
            XCTAssertTrue(marker.isUndefined, "Script ran before rejecting \(declaration)")
        }
    }

    /// Completion stores are elided when a later statement always overwrites them (and none may break out between).
    func testCompletionElision() {
        func stores(_ src: String) -> Int {
            var o = JustOptions()
            let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
            defer { justHeapDestroy(h) }
            var dump = ""
            _ = try? JustNewFront.compileScript(src, heap: h, dump: true, dumpOut: &dump)
            return dump.components(separatedBy: "\n").filter { $0.contains("putLoc 0") || $0.contains("setLoc 0") }.count
        }
        let src = "var a = 0; a = 1; a = 2; a = 3; a"
        XCTAssertEqual(stores(src), 1)
        JustEmitter.prototypeCompletion = true
        XCTAssertEqual(stores(src), 4)
        JustEmitter.prototypeCompletion = false
        XCTAssertEqual(stores("var a = 0; L: { a = 1; a = 2; a = 3; break L; }"), 1)   // the store before the break stays
        XCTAssertEqual(runNew("var a = 0; a = 1; a = 2; a = 3;").0, "3")
        XCTAssertEqual(runNew("var s = 0; for (var i = 0; i < 4; i++) { if (i & 1) s += i; } s").0, "4")
    }

    /// CORE-21 compiles `with` (EvalWithTests has the jsc table); the completion value is UpdateEmpty(body, undefined).
    func testWithCompiled() {
        XCTAssertEqual(runNew("with ({}) 1").0, "1")
        XCTAssertEqual(runNew("var o = { a: 2 }; with (o) a").0, "2")
        XCTAssertEqual(runNew("1; with ({}) {}").0, "undefined")
    }
}
