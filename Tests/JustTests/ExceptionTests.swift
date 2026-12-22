// ExceptionTests.swift — CORE-15: throw, try/catch/finally, unwinding (owned slots released, borrowed ones not),
// nested native→JS boundaries, the uncatchable abort, zero-cost try (no op at a region's entry or exit).
//
// Ports the intent of test262 language/statements/{try,throw} for the compiled subset (numbers, objects,
// functions; no strings yet). Every expected completion value was captured from JavaScriptCore
// (`jsc` running `(0,eval)(case)`), including finally overriding return/break and UpdateEmpty completions.

import Foundation
import XCTest
@testable import Just

final class ExceptionTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }

    /// Captured from jsc: `print(String((0,eval)(case)))`.
    static let jscTable: [(String, String)] = [
        ("try { 1 } finally { 2 }", "1"),
        ("try { 1 } catch (e) { 2 }", "1"),
        ("try { throw 0 } catch (e) { 3 }", "3"),
        ("try { throw 0 } catch (e) { }", "undefined"),
        ("4; try { } catch (e) { }", "undefined"),
        ("4; try { } finally { }", "undefined"),
        ("4; try { 5 } finally { }", "5"),
        ("4; try { throw 1 } catch (e) { }", "undefined"),
        ("4; try { throw 1 } catch (e) { 6 } finally { 7 }", "6"),
        ("l: try { 1 } finally { 2; break l; }", "2"),
        ("l: try { 1 } finally { break l; }", "undefined"),
        ("4; l: try { 1 } finally { break l; }", "undefined"),
        ("l: try { 1; break l; } finally { 2 }", "1"),
        ("l: try { 1; break l; } finally { }", "1"),
        ("do { try { 1; continue; } finally { 2 } } while (0)", "1"),
        ("do { 8; try { continue; } finally { 2 } } while (0)", "undefined"),
        ("do { try { 1; break; } finally { 2; } } while (0)", "1"),
        ("var i = 0; while (i < 2) { try { i++; 5; continue } finally { 6 } }", "5"),
        ("try { 1 } catch (e) { } finally { }", "1"),
        ("try { throw 1 } catch (e) { e }", "1"),
        ("try { throw 1 } catch (e) { e } finally { 9 }", "1"),
        ("var x = 0; try { x = 1 } finally { x = 2 }", "1"),
        ("9; try { 1; throw 2 } catch (e) { }", "undefined"),
        ("9; l: { 1; try { 2; break l } finally {} }", "2"),
        ("l: { 1; try { break l } finally {} }", "undefined"),
        ("9; l: { try { break l } finally { 3 } }", "undefined"),
        ("9; do { try { break } finally { 3 } } while(0)", "undefined"),
        ("9; do { 1; try { break } finally { 3 } } while(0)", "undefined"),
        ("9; do { 1; try { 2; break } finally { 3 } } while(0)", "2"),
        ("function f(){ try { return 1 } finally { return 2 } } f()", "2"),
        ("function f(){ try { throw 1 } finally { return 2 } } f()", "2"),
        ("function f(){ var x=1; try { return x } finally { x = 2 } } f()", "1"),
        ("function g(){ throw 5 } function f(){ try { return g() } catch(e) { return e+1 } } f()", "6"),
        ("var o = {a:1}; try { o.b.c } catch (e) { 4 }", "4"),
        ("try { undefinedVar } catch (e) { 9 }", "9"),
        ("function f(){ l: try { return 1 } finally { break l } return 3 } f()", "3"),
        ("var s=0; for (var i=0;i<5;i++){ try { if (i==2) continue; if (i==4) break; s = s*10+i } finally { s = s*10+9 } } s", "9199399"),
        ("var s=0; function f(){ try { try { return 1 } finally { s = s*10+1 } } finally { s = s*10+2 } } f() * 100 + s", "112"),
        ("var s=0; function f(){ try { try { throw 1 } finally { s = s*10+1 } } catch(e) { s = s*10+e+4 } finally { s = s*10+2 } return s } f()", "152"),
        ("var s=0; o: for (var i=0;i<3;i++) { for (var j=0;j<3;j++) { try { try { if (j==1) continue o; if (i==2) break o; s=s*10+j } finally { s=s*10+7 } } finally { s=s*10+8 } } } s", "78780787878"),
        ("function f(n){ if (n==0) throw 42; return f(n-1)+1 } try { f(50) } catch(e) { e }", "42"),
        ("function f(){ try { throw {v: 3} } catch (e) { return e.v } } f()", "3"),
        ("var c = 0; function mk(){ var fs = {}; for (var i=0;i<3;i++) { try { let k = i; fs.g = function(){ return k }; if (i==1) throw 0 } catch (e) { } } return fs.g() } mk()", "2"),
        ("function f(){ var r = 0; for (let i=0;i<3;i++) { try { if (i == 1) throw i; r += i } catch (e) { r += 10 } } return r } f()", "12"),
        ("function f(){ try { return 5 } finally { } } f()", "5"),
        ("function f(){ try { } finally { return 6 } } f()", "6"),
        ("function f(x){ try { x.y } catch (e) { return 1 } return 0 } f(null) + f({})", "1"),
        ("function K(){ this.a = 1; throw 2 } try { new K() } catch (e) { e }", "2"),
        ("function f(){ try { throw 1 } catch (e) { try { throw e + 1 } catch (e2) { return e * 10 + e2 } } } f()", "12"),
        ("function f(){ try { throw 1 } catch (e) { throw e + 1 } } try { f() } catch (e) { e }", "2"),
        ("function f(){ try { throw 1 } finally { } } try { f() } catch (e) { e + 1 }", "2"),
        ("var t = 0; try { try { throw 1 } finally { t = 5 } } catch (e) { t + e }", "6"),
        ("function f(a) { var o = {v: a}; try { return o.v.w.x } catch (e) { return o.v } } f(3)", "3"),
        ("function g(){ throw 1 } function f(o){ return o.x + g() } try { f({x:1}) } catch(e) { e }", "1"),
        ("function g(){ throw 1 } function f(o){ var t = o; return t.m(g()) } try { f({m: function(){return 1}}) } catch(e) { e + 1 }", "2"),
        ("var z = 0; for (var i = 0; i < 1000; i++) { try { throw i } catch (e) { z += e } } z", "499500"),
        ("switch (1) { case 1: try { 3; break } finally { 4 } }", "3"),
        ("function f(){ switch (1) { case 1: try { return 3 } finally { } } } f()", "3"),
        ("while (true) { try { break } finally { 7 } }", "undefined"),
        ("try { try { throw 1 } catch (e) { throw 2 } } catch (e) { e }", "2"),
        ("try { try { throw 1 } finally { throw 2 } } catch (e) { e }", "2"),
        ("function f() { try { return 1 } finally { try { throw 2 } catch (e) {} } } f()", "1"),
    ]

    func testCompletionAndControlFlowMatchJSC() {
        for (src, want) in ExceptionTests.jscTable {
            XCTAssertEqual(run(src), want, src)
        }
    }

    /// The same table with each lowering pass switched off: the handler table and the borrow marks must agree with
    /// whatever the passes produced.
    func testTableWithPassesOff() {
        for (v, passes) in JustPassesOff.configs {
            ctx = nil; rt.teardown(); rt = JustRuntime(options: JustPassesOff.options(passes)); ctx = rt.newContext()
            JustPassesOff.assertTookEffect(rt.heap, passes, v)
            for (src, want) in ExceptionTests.jscTable { XCTAssertEqual(run(src), want, "\(v): \(src)") }
        }
    }

    func testUncaughtThrowReachesHost() {
        XCTAssertEqual(run("throw 3"), "THROW 3")
        XCTAssertEqual(run("function f(){ throw 4 } f()"), "THROW 4")
        XCTAssertEqual(run("try { throw 1 } finally { }"), "THROW 1")
        XCTAssertEqual(run("try { throw 1 } catch (e) { throw e + 1 }"), "THROW 2")
        // The heap is usable afterwards (stack and frames were unwound).
        XCTAssertEqual(run("function f(n){ return n < 2 ? n : f(n-1) + f(n-2) } f(15)"), "610")
    }

    func testRuntimeErrorsAreCatchable() {
        XCTAssertEqual(run("try { null.x } catch (e) { 1 }"), "1")
        XCTAssertEqual(run("try { nope } catch (e) { 2 }"), "2")
        XCTAssertEqual(run("try { (void 0)() } catch (e) { 3 }"), "3")
        XCTAssertEqual(run("try { let a = b; let b = 1 } catch (e) { 4 }"), "4")
        XCTAssertEqual(run("function f(){ f() } try { f() } catch (e) { 5 }"), "5")   // RangeError: stack
        XCTAssertEqual(run("var k = (x) => x; try { new k() } catch (e) { 6 }"), "6")
    }

    // MARK: Unwinding releases owned slots and only those

    private func assertNoLeak(_ setup: String, _ body: String, file: StaticString = #file, line: UInt = #line) {
        XCTAssertEqual(run(setup), "undefined", file: file, line: line)
        _ = run(body)                                    // warm: lazy prototypes, ICs
        let live = rt.stats.liveObjects
        for _ in 0..<50 { _ = run(body) }
        XCTAssertEqual(rt.stats.liveObjects, live, body, file: file, line: line)
    }

    func testUnwindReleasesOwnedOperands() {
        // A throw while owned temporaries (call results, literals) and borrowed values (callee, receivers,
        // binop operands) are on the stack, in the throwing frame and in every frame it leaves.
        assertNoLeak("function g(){ throw {} } function h(){} var u = 0;",
                     "function f(){ var a = {}, b = {}; return h(a, {}, b, g()) } try { f() } catch (e) { 0 }")
        assertNoLeak("function g(){ throw {} } var u = 0;",
                     "function f(o){ var t = {m: function(){}}; return t.m({}, g(), {}) } try { f({}) } catch (e) { 0 }")
        assertNoLeak("var u = 0;", "function f(){ var a = {}; return a.x.y } for (var i = 0; i < 3; i++) { try { f() } catch (e) {} }")
        assertNoLeak("var u = 0;", "function f(){ var a = {}; a.p = {}; a.q = a.p.r.s } try { f() } catch (e) {}")
        assertNoLeak("function K(){ this.a = {}; null.x }", "try { new K() } catch (e) {}")
        assertNoLeak("var u = 0;", "function f(){ var a = {}; try { var b = {}; throw {} } finally { var c = {} } } try { f() } catch (e) {}")
        assertNoLeak("function g(){ throw {} } var u = 0;", "function f(o){ return o.x + g() } try { f({x: {}}) } catch (e) {}")
        assertNoLeak("var u = 0;", "function f(){ var o = {v: {}}; try { return o.v.w.x } catch (e) { return o.v } } f()")
        assertNoLeak("var u = 0;", "function f(){ try { return {} } finally { var t = {} } } f()")
        assertNoLeak("var u = 0;", "function f(){ for (let i = 0; i < 3; i++) { try { let k = {}; var g = function(){ return k }; throw {} } catch (e) {} } } f()")
    }

    /// Values the borrow pass pushed without a dup (an argument as receiver/callee, a local as callee or binop
    /// operand, a putField receiver) are on the stack when the throw happens: the unwinder must leave them alone.
    func testBorrowedOperandsSurviveUnwind() {
        XCTAssertEqual(run("""
            function g(){ throw 1 }
            function f1(o){ return o.m(g()) }
            function f2(o){ var fn = o.m; var z = 0; return fn(1, g()) }
            function f3(o){ o.x = g() }
            function f5(o){ var t = o.p; var z = 0; return t + g() }
            var k = { m: function(){ return 0 }, p: {} };
            """), "undefined")
        let k = ctx.get(ctx.global, "k"); defer { ctx.release(k) }
        let m = ctx.get(k, "m"); defer { ctx.release(m) }
        let p = ctx.get(k, "p"); defer { ctx.release(p) }
        let rk = k.objPtr.pointee.rc, rm = m.objPtr.pointee.rc, rp = p.objPtr.pointee.rc
        let live = rt.stats.liveObjects
        for f in ["f1", "f2", "f3", "f5"] {
            XCTAssertEqual(run("var c = 0; for (var i = 0; i < 20; i++) { try { \(f)(k) } catch (e) { c += e } } c"), "20", f)
            XCTAssertEqual(k.objPtr.pointee.rc, rk, f)
            XCTAssertEqual(m.objPtr.pointee.rc, rm, f)
            XCTAssertEqual(p.objPtr.pointee.rc, rp, f)
        }
        XCTAssertEqual(rt.stats.liveObjects, live)
    }

    func testCatchParameterAndCapturedBindings() {
        // A closure over the catch parameter; a let in the try block re-entered after a throw gets a fresh cell.
        XCTAssertEqual(run("function f(){ var g; try { throw 7 } catch (e) { g = function(){ return e } } return g() } f()"), "7")
        XCTAssertEqual(run("""
            function f(){ var gs = {}; for (var i = 0; i < 3; i++) { try { let k = i; if (i == 0) gs.a = function(){ return k };
            if (i == 1) { gs.b = function(){ return k }; throw 0 } } catch (e) {} } return gs.a() * 10 + gs.b() } f()
            """), "1")
    }

    // MARK: Native → JS boundaries (CORE-14's justExecute groups)

    private func installNatives() {
        ctx.registerNativeFunction("thrower", length: 1) { c, _, a in c.throw(c.retain(a.count > 0 ? a[0] : c.undefined)) }
        ctx.registerNativeFunction("apply1", length: 2) { c, _, a in c.call(a[0], this: c.undefined, args: [a[1]]) }
        ctx.registerNativeFunction("guard", length: 1) { c, _, a in
            let r = c.call(a[0], this: c.undefined, args: [])
            if !r.isException { return r }
            guard let e = c.takeCatchableException() else { return r }   // a termination keeps unwinding
            defer { c.release(e) }
            return c.number(Int((e.isInt ? e.int32 : 0) + 100))
        }
        // The engine's uncatchable abort (what a construct outside the compiled subset raises at run time).
        ctx.registerNativeFunction("engineAbort", length: 0) { c, _, _ in justAbortUnsupported(c.h, op: 0) }
    }

    func testNativeThrowCaughtInJS() {
        installNatives()
        XCTAssertEqual(run("try { thrower(7) } catch (e) { e }"), "7")
        XCTAssertEqual(run("function f(){ try { return thrower(8) } finally { } } try { f() } catch (e) { e + 1 }"), "9")
        XCTAssertEqual(run("var o = {}; try { thrower(o) } catch (e) { e === o ? 1 : 0 }"), "1")
    }

    func testJSThrowThroughNativeCaughtOutside() {
        installNatives()
        XCTAssertEqual(run("var s = 0; try { apply1(function(x){ try { throw x } finally { s = 5 } }, 3) } catch (e) { s * 10 + e }"), "53")
        // JS -> native -> JS -> native -> JS throw, caught at the outermost JS frame.
        XCTAssertEqual(run("""
            function inner(n){ if (n == 0) throw 9; return apply1(inner, n - 1) }
            function outer(){ try { return apply1(inner, 4) } catch (e) { return e + 1 } } outer()
            """), "10")
        // Each boundary restored the VM state: a deep JS loop through the native still runs.
        XCTAssertEqual(run("function inc(n){ return n + 1 } var s = 0; for (var i = 0; i < 1000; i++) s = apply1(inc, s); s"), "1000")
        assertNoLeak("var u = 0;", "function t(x){ var a = {}; throw {} } try { apply1(t, {}) } catch (e) {}")
    }

    func testNativeTakesException() {
        installNatives()
        XCTAssertEqual(run("guard(function(){ throw 1 })"), "101")
        XCTAssertEqual(run("guard(function(){ var o = {}; return o.a.b })"), "100")
        XCTAssertEqual(run("guard(function(){ return 4 })"), "4")
        XCTAssertEqual(run("try { guard(function(){ throw 1 }) } catch (e) { -1 }"), "101")
    }

    // MARK: Uncatchable abort: neither catch nor finally runs

    func testUncatchableAbortSkipsHandlers() {
        installNatives()
        // The engine abort (`justAbortUnsupported`, raised by a native here). No operator raises it any more: PARSE-16
        // gave the generic arith arms a ToPrimitive slow path and FIX-01 the fused ones (`o++` on an object is NaN).
        let abort = "engineAbort()"
        XCTAssertEqual(run("var g = 0;"), "undefined")
        XCTAssertTrue(run("try { \(abort) } catch (e) { g = 1 } finally { g = 2 }").hasPrefix("THROW"))
        XCTAssertEqual(run("g"), "0")
        XCTAssertTrue(run("function f(){ try { return \(abort) } finally { g = 3 } } try { f() } catch (e) { g = 4 }").hasPrefix("THROW"))
        XCTAssertEqual(run("g"), "0")
        // Through a native boundary too.
        XCTAssertTrue(run("try { apply1(function(){ return \(abort) }, 0) } catch (e) { g = 5 } finally { g = 6 }").hasPrefix("THROW"))
        XCTAssertEqual(run("g"), "0")
        XCTAssertEqual(run("try { throw 1 } catch (e) { g = 7 } g"), "7")   // and catchable throws still work after
    }

    /// CORE-11 interrupt termination (back-edge poll and the call guard) is uncatchable: catch and finally are skipped,
    /// in the terminated frame and in every frame it unwinds, and a catching native does not swallow it.
    func testInterruptTerminationSkipsCatchAndFinally() {
        installNatives()
        XCTAssertEqual(run("var g = 0;"), "undefined")
        var polls = 0
        rt.interruptHook = { polls += 1; return polls >= 3 }
        var r = run("try { while (true) { } } catch (e) { g = 1 } finally { g = 2 }")
        XCTAssertTrue(r.contains("terminated"), r)
        rt.interruptHook = nil
        XCTAssertEqual(run("g"), "0")
        // Through function frames (each with its own finally) and the call guard (no loop in the recursion).
        polls = 0
        rt.interruptHook = { polls += 1; return polls >= 2 }
        r = run("""
            function fib(n){ try { return n < 2 ? n : fib(n - 1) + fib(n - 2) } finally { g = g + 1 } }
            function h(){ try { return fib(60) } catch (e) { g = -1 } finally { g = -2 } }
            try { h() } catch (e) { g = -3 }
            """)
        XCTAssertTrue(r.contains("terminated"), r)
        rt.interruptHook = nil
        XCTAssertTrue(Int(run("g"))! >= 0, "no catch or finally ran after the termination")
        // A catching native lets the termination through.
        XCTAssertEqual(run("g = 0;"), "0")
        polls = 0
        rt.interruptHook = { polls += 1; return polls >= 3 }
        r = run("try { guard(function(){ while (true) {} }) } finally { g = 9 }")
        XCTAssertTrue(r.contains("terminated"), r)
        rt.interruptHook = nil
        XCTAssertEqual(run("g"), "0")
        XCTAssertEqual(run("try { throw 1 } catch (e) { e + 1 }"), "2")      // catchable throws still work
        XCTAssertEqual(rt.heap.pointee.exceptionUncatchable, false)
    }

    // MARK: Zero-cost try

    func testNoOpAtRegionEntryOrExit() {
        let d = JustEngine.dump(source: "function f(x){ try { x = x + 1 } catch (e) { x = 0 } return x } f(1)")
        XCTAssertFalse(d.contains("tryBegin"), d)
        XCTAssertFalse(d.contains("tryEnd"), d)
        XCTAssertTrue(d.contains("throw_") == false, d)
        let d2 = JustEngine.dump(source: "function f(){ throw 1 }")
        XCTAssertTrue(d2.contains("throw_"), d2)
    }

    func testHandlerTableLookup() {
        let eh = justMakeEH([JustHandler(start: 4, end: 10, target: 20, depth: 0), JustHandler(start: 0, end: 30, target: 40, depth: 1)],
                            [JustBorrowMark(word: 2, mask: 1), JustBorrowMark(word: 6, mask: 3), JustBorrowMark(word: 9, mask: 4)])!
        defer { free(eh) }
        XCTAssertEqual(justFindHandler(eh, 5)?.target, 20)       // innermost first
        XCTAssertEqual(justFindHandler(eh, 10)?.target, 40)      // end is exclusive
        XCTAssertNil(justFindHandler(eh, 30))
        XCTAssertEqual(justBorrowMask(eh, 6), 3)
        XCTAssertEqual(justBorrowMask(eh, 9), 4)
        XCTAssertEqual(justBorrowMask(eh, 7), 0)
        XCTAssertNil(justMakeEH([], []))
    }
}
