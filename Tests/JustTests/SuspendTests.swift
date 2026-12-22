// SuspendTests.swift — CORE-20: generators and async functions on frame park / resume (VM/Suspend.swift).
//
// Generator next / return / throw (finally run on return() and throw()), yield* delegation, async/await job
// ordering, and leak checks. The compiled subset has no strings: logs are numbers (`log = log * 10 + k`).
// Every expected value was captured from JavaScriptCore
// (/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc, `print(String((0,eval)(case)))`,
// with `drainMicrotasks()` between the script and the read-back for the async cases).

import Foundation
import XCTest
@testable import Just

final class SuspendTests: XCTestCase {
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

    /// Runs `src`, drains the microtask queue, then evaluates `read`.
    private func runAsync(_ src: String, read: String = "log") -> String {
        let r = run(src)
        if r.hasPrefix("THROW") { return r }
        _ = ctx.drainMicrotasks()
        return run(read)
    }

    /// Captured from jsc: `print(String((0,eval)(case)))`.
    static let genTable: [(String, String)] = [
        ("function* g(){ var x = yield 1; var y = yield x + 1; return x * 10 + y } var it = g(); var a = it.next(5).value; var b = it.next(2).value; var c = it.next(3); a*1000 + b*100 + c.value + (c.done ? 0.5 : 0)", "1323.5"),
        ("function* g(){ yield 1 } var it = g(); it.next(); it.next(); var r = it.next(); (r.done ? 1 : 0) * 10 + (r.value === undefined ? 1 : 0)", "11"),
        ("var log = 0; function* g(){ try { yield 1; yield 2 } finally { log = log*10+7 } } var it = g(); it.next(); var r = it.return(9); log*100 + r.value + (r.done ? 0.5 : 0)", "709.5"),
        ("var log = 0; function* g(){ var a = {}; try { return 1 + (yield 2) } finally { log = 3 } } var it = g(); var r0 = it.next(); var r = it.return(6); log*100 + r.value*10 + r0.value + (r.done ? 0.5 : 0)", "362.5"),
        ("var log = 0; function* g(){ var a = {}; try { return 1 + (yield 2) } finally { log = 3 } } var it = g(); it.next(); var r = it.next(4); log*100 + r.value + (r.done ? 0.5 : 0)", "305.5"),
        ("var log = 0; function* g(){ try { yield 1 } finally { yield 2; log = 5 } } var it = g(); it.next(); var r1 = it.return(8); var r2 = it.next(); r1.value*100 + (r1.done ? 10 : 0) + r2.value + (r2.done ? 0.5 : 0) + log*1000", "5208.5"),
        ("function* g(){ try { yield 1 } catch (e) { yield e + 1 } } var it = g(); it.next(); it.throw(4).value", "5"),
        ("function* g(){ yield 1 } var it = g(); it.next(); var z; try { it.throw(3) } catch (e) { z = e*10 + (it.next().done ? 1 : 0) } z", "31"),
        ("var log = 0; function* g(){ log = 1; yield 1 } var it = g(); var z; try { it.throw(6) } catch (e) { z = e + log*10 + (it.next().done ? 100 : 0) } z", "106"),
        ("function* g(){ yield 1 } var it = g(); var r = it.return(4); r.value + (r.done ? 10 : 0) + (it.next().done ? 100 : 0)", "114"),
        ("var it; function* h(){ it.next() } it = h(); it.next()", "THROW TypeError: Generator is executing"),
        ("function* inner(){ var x = yield 1; yield x * 2; return 7 } function* outer(){ var r = yield* inner(); yield r } var it = outer(); var a = it.next().value; var b = it.next(3).value; var c = it.next().value; var d = it.next(); a*1000 + b*100 + c*10 + (d.done ? 1 : 0)", "1671"),
        ("var log = 0; function* inner(){ try { yield 1; yield 2 } finally { log = 4 } } function* outer(){ try { yield* inner() } finally { log = log*10+5 } } var it = outer(); it.next(); var r = it.return(9); r.value*100 + (r.done ? 10 : 0) + log", "955"),
        ("function* inner(){ try { yield 1 } catch (e) { yield e*2 } } function* outer(){ yield* inner() } var it = outer(); it.next(); it.throw(5).value", "10"),
        ("function* inner(){ yield 1; return 5 } function* outer(){ var o = {k: 2}; var r = o.k * 100 + (yield* inner()); yield 0; return r } var it = outer(); it.next(); it.next(); it.next().value", "205"),
        ("function* range(n){ for (var i = 0; i < n; i++) yield i } var s = 0; var it = range(100); var r = it.next(); while (!r.done) { s += r.value; r = it.next() } s", "4950"),
        ("function* g(){ var k = 1; var f = function(){ return k }; yield 0; k = 5; yield f() } var it = g(); it.next(); it.next().value", "5"),
        ("function* g(){ var k = 1; var f = function(){ return k }; yield f; k = 2; yield 0 } var it = g(); var f = it.next().value; it.next(); var a = f(); it.next(); a * 10 + f()", "22"),
        ("var o = {v: 4, g: function*(){ yield this.v }}; o.g().next().value", "4"),
        ("function* g(){} var it = g(); it.next === g.prototype.next ? 1 : 0", "1"),
        ("function* g(){} var z = 0; try { new g() } catch (e) { z = 1 } z", "1"),
        ("function* g(a, b){ yield a; yield b; yield a + b } var it = g(2, 3); it.next().value * 100 + it.next().value * 10 + it.next().value", "235"),
        ("function* g(){ for (let i = 0; i < 3; i++) { yield function(){ return i } } } var it = g(); var f0 = it.next().value; var f1 = it.next().value; f0() * 10 + f1()", "1"),
        ("function* g(){ var x = yield; return x } var it = g(); var r = it.next(); (r.value === undefined ? 1 : 0) + it.next(7).value * 10", "71"),
        ("function* g(){ yield 1; yield 2 } var it = g(); var s = 0; s += it.next().value; var r = it.return(5); s += r.value; r = it.next(); s * 10 + (r.done ? 1 : 0)", "61"),
        ("function* g(){ try { yield 1 } finally { return 3 } } var it = g(); it.next(); var r = it.return(9); r.value + (r.done ? 10 : 0)", "13"),
        ("function* g(){ while (true) { try { yield 1 } catch (e) { continue } } } var it = g(); it.next(); it.throw(1); it.throw(2).value", "1"),
        ("function* g(){} var o = {n: g.prototype.next}; o.n()", "THROW TypeError: |this| should be a generator"),
        ("function add(a, b){ return a + b } function* g(){ yield add(1, yield 2) } var it = g(); it.next().value * 10 + it.next(5).value", "26"),
    ]

    static let asyncTable: [(String, String)] = [
        ("var log = 0; async function a(){ log = log*10+1; await 0; log = log*10+3; await 0; log = log*10+5 } async function b(){ log = log*10+2; await 0; log = log*10+4 } a(); b(); log = log*10+9;", "129345"),
        ("var log = 0; async function f(){ var x = await 5; log = x + 1 } f();", "6"),
        ("var log = 0; async function f(){ return 3 } async function g(){ var v = await f(); log = v } g();", "3"),
        ("var log = 0; async function f(){ throw 7 } async function g(){ try { await f() } catch (e) { log = e } } g();", "7"),
        ("var log = 0; async function f(){ await 0; throw 8 } async function g(){ try { await f() } catch (e) { log = e*10 } } g();", "80"),
        ("var log = 0; async function f(){ return 1 } async function g(){ await f(); log = log*10+1 } async function h(){ await 0; log = log*10+2; await 0; log = log*10+3; await 0; log = log*10+4 } g(); h();", "1234"),
        ("var log = 0; async function f(){ var v = await {then: function(r){ r(5) }}; log = log*10+v } async function h(){ await 0; log = log*10+2; await 0; log = log*10+3; await 0; log = log*10+4 } f(); h();", "2534"),
        ("var log = 0; var f = async (x) => { await 0; log = x }; f(3);", "3"),
        ("var log = 0; async function f(){ try { await 0; log = 1 } finally { log = log*10+2 } } f();", "12"),
        ("var log = 0; async function f(){ var o = {a: 2}; log = o.a + (await 3) * 10 } f();", "32"),
        ("var log = 0; async function f(){ try { await {then: function(r, j){ j(4) }} } catch (e) { log = e } } f();", "4"),
        ("var log = 0; var o = {v: 6, m: async function(){ await 0; log = (() => this.v)() }}; o.m();", "6"),
        ("var log = 0; async function f(n){ var s = 0; for (var i = 0; i < n; i++) { s += await i } log = s } f(10);", "45"),
        ("var log = 0; async function f(){ log = log*10+1; await null; log = log*10+2 } f(); log = log*10+3;", "132"),
        ("var log = 0; async function inner(){ await 0; log = log*10+1; return 5 } async function outer(){ var v = await inner(); log = log*10+v } async function h(){ await 0; log = log*10+2; await 0; log = log*10+3; await 0; log = log*10+4; await 0; log = log*10+6 } outer(); h();", "125346"),
    ]

    func testGeneratorsMatchJSC() {
        for (src, want) in SuspendTests.genTable { XCTAssertEqual(run(src), want, src) }
    }

    /// Captured from jsc: `(0,eval)(case); drainMicrotasks(); print(String(log))` — the microtask order of
    /// await resumptions (one job per await of a native promise, three for a thenable) is in the log's digits.
    func testAsyncOrderMatchesJSC() {
        for (src, want) in SuspendTests.asyncTable { XCTAssertEqual(runAsync(src), want, src) }
    }

    /// The same tables with each lowering pass switched off (borrow marks, fusion and the register form must
    /// agree with the parked operand layout).
    func testTablesWithPassesOff() {
        for (v, passes) in JustPassesOff.configs {
            ctx = nil; rt.teardown(); rt = JustRuntime(options: JustPassesOff.options(passes)); ctx = rt.newContext()
            JustPassesOff.assertTookEffect(rt.heap, passes, v)
            for (src, want) in SuspendTests.genTable { XCTAssertEqual(run(src), want, "\(v): \(src)") }
            for (src, want) in SuspendTests.asyncTable { XCTAssertEqual(runAsync(src), want, "\(v): \(src)") }
        }
    }

    func testAsyncFunctionReturnsPromiseInPlace() {
        // The first run is in place: the caller gets the promise whether or not the body awaited.
        XCTAssertEqual(run("async function f(){ return 1 } var p = f(); p === f() ? 0 : 1"), "1")
        XCTAssertEqual(run("async function f(){ await 0 } var a = f(); var b = f(); a === b ? 0 : 1"), "1")
        XCTAssertEqual(run("async function f(){} var z = 0; try { new f() } catch (e) { z = 1 } z"), "1")
    }

    func testRefusals() {
        // PARSE-20 compiles async generators (EmitSuspendTests); `await` outside an async function stays a SyntaxError.
        XCTAssertEqual(run("async function* g(){} var z = g(); 1"), "1")
        XCTAssertTrue(run("function f(){ await 1 }").hasPrefix("THROW"))
    }

    // MARK: Leaks

    private func assertNoLeak(_ setup: String, _ body: String, drain: Bool = false, file: StaticString = #file, line: UInt = #line) {
        XCTAssertEqual(run(setup), "undefined", file: file, line: line)
        _ = run(body)                                    // warm: lazy prototypes, ICs, intrinsics made on first use
        if drain { _ = ctx.drainMicrotasks() }
        let live = rt.stats.liveObjects
        for _ in 0..<30 { _ = run(body); if drain { _ = ctx.drainMicrotasks() } }
        XCTAssertEqual(rt.stats.liveObjects, live, body, file: file, line: line)
    }

    func testNoLeaks() {
        // Completed, abandoned at the start, abandoned mid-way (objects in parked args, locals and operands),
        // closed by return() through a finally, and a captured variable whose cell lives in the parked buffer.
        assertNoLeak("function* g(a){ var b = {x: {}}; var c = {} + (yield a); yield b; return {} } var u = 0;",
                     "function t(){ var it = g({}); it.next(); it.next(1); it.next(); it.next() } t()")
        assertNoLeak("function* g(a){ var b = {}; yield a } var u = 0;", "function t(){ var it = g({}) } t()")
        assertNoLeak("function* g(a){ var b = {}; var o = {p: {}}; var s = o.p + (yield a) } var u = 0;",
                     "function t(){ var it = g({}); it.next() } t()")
        assertNoLeak("function* g(){ var b = {}; try { yield {} } finally { b = {} } } var u = 0;",
                     "function t(){ var it = g(); it.next(); it.return({}) } t()")
        assertNoLeak("function* g(){ var k = {}; var f = function(){ return k }; yield f; yield 0 } var u = 0;",
                     "function t(){ var it = g(); var f = it.next().value; f() } t()")
        assertNoLeak("function* inner(){ yield {}; yield {} } function* outer(){ var o = {}; yield* inner() } var u = 0;",
                     "function t(){ var it = outer(); it.next(); it.next() } t()")
        assertNoLeak("function* g(){ yield {} } var u = 0;",
                     "function t(){ var it = g(); it.next(); try { it.throw({}) } catch (e) {} } t()")
        // Async: completed, rejected, and pending forever (a thenable that never settles: the parked frame goes
        // with the promise that held its continuation).
        assertNoLeak("async function f(a){ var b = {}; var c = await a; return {} } var u = 0;",
                     "f({}); f(1)", drain: true)
        assertNoLeak("async function f(){ var b = {}; await 0; throw {} } async function g(){ try { await f() } catch (e) {} } var u = 0;",
                     "g()", drain: true)
        assertNoLeak("async function f(){ var b = {}; await {then: function(){}} } var u = 0;", "f()", drain: true)
    }
}
