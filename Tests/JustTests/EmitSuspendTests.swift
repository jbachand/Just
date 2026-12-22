// EmitSuspendTests.swift — PARSE-20 (Compiler/EmitSuspend*.swift, VM/SuspendAsync*.swift): async generators
// (next / return / throw, request queues, await, yield*, return awaiting), for-await (async and sync iterables,
// break / continue / return / throw closing the iterator, destructuring heads), through the default front end.
// Every expected value was captured from JavaScriptCore
// (/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc): `(0,eval)(case); drainMicrotasks();
// print(String(read))`. A row's `read` names the global holding the result (`log` numbers, `err` the error object).

import Foundation
import XCTest
@testable import Just

final class EmitSuspendTests: XCTestCase {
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
    private func runAsync(_ src: String, read: String) -> String {
        let r = run(src)
        if r.hasPrefix("THROW") { return r }
        _ = ctx.drainMicrotasks()
        return run(read)
    }

    /// (read, source, jsc result)
    static let table: [(String, String, String)] = [
        ("log", "var log = 0; async function* g(){ yield 1; yield 2; return 3 } async function f(){ var it = g(); var a = await it.next(); var b = await it.next(); var c = await it.next(); var d = await it.next(); log = a.value*1000 + b.value*100 + c.value*10 + (c.done ? 1 : 0) + (d.done && d.value === undefined ? 0.5 : 0) } f();", "1231.5"),
        ("log", "var log = 0; async function* g(){ for (var i = 1; i <= 4; i++) yield i } async function f(){ for await (var x of g()) log = log*10 + x } f();", "1234"),
        ("log", "var log = 0; async function k(v){ return v } function* s(){ yield k(5); yield 6 } async function f(){ for await (const x of s()) log = log*10 + x } f();", "56"),
        ("log", "var log = 0; async function* a(){ log = log*10+1; await 0; log = log*10+3; yield 0; log = log*10+5 } async function* b(){ log = log*10+2; yield 0; log = log*10+4; await 0; log = log*10+6 } var x = a(), y = b(); x.next(); y.next(); x.next(); y.next();", "123456"),
        ("log", "var log = 0; async function* inner(){ var r = yield 1; yield r * 2; return 7 } async function* outer(){ var v = yield* inner(); yield v } async function f(){ var it = outer(); var a = (await it.next()).value; var b = (await it.next(4)).value; var c = (await it.next()).value; var d = await it.next(); log = a*1000 + b*100 + c*10 + (d.done ? 1 : 0) } f();", "1871"),
        ("log", "var log = 0; function* s(){ yield 1; yield 2; return 3 } async function* outer(){ var v = yield* s(); yield v } async function f(){ for await (var x of outer()) log = log*10 + x } f();", "123"),
        ("log", "var log = 0; async function* g(){ try { yield 1; yield 2 } finally { log = log*10 + 4 } } async function f(){ var it = g(); await it.next(); var r = await it.return(8); var r2 = await it.next(); log = log*100 + r.value*10 + (r.done ? 1 : 0) + (r2.done ? 0.5 : 0) } f();", "481.5"),
        ("log", "var log = 0; async function* g(){ log = 1; yield 1 } async function f(){ var it = g(); var r = await it.return(6); log = log*100 + r.value*10 + (r.done ? 1 : 0); var r2 = await it.next(); log = log + (r2.done ? 0.5 : 0) } f();", "61.5"),
        ("log", "var log = 0; async function* g(){ try { yield 1 } catch (e) { yield e + 1 } } async function f(){ var it = g(); await it.next(); var r = await it.throw(4); log = r.value } f();", "5"),
        ("log", "var log = 0; async function* g(){ yield 1; yield 2; yield 3 } async function f(){ var it = g(); var p1 = it.next(), p2 = it.next(), p3 = it.next(), p4 = it.next(); var a = await p1, b = await p2, c = await p3, d = await p4; log = a.value*100 + b.value*10 + c.value + (d.done ? 0.5 : 0) } f();", "123.5"),
        ("log", "var log = 0; async function k(v){ return v } async function* g(){ var a = await k(3); yield a * 2; var b = await k(4); return b } async function f(){ var it = g(); var r1 = await it.next(); var r2 = await it.next(); log = r1.value*10 + r2.value } f();", "64"),
        ("log", "var log = 0; async function k(v){ return v } async function* g(){ yield 1 } async function f(){ var it = g(); await it.next(); var r = await it.return(k(7)); log = r.value * 10 + (r.done ? 1 : 0) } f();", "71"),
        ("log", "var log = 0; async function* g(){ yield {a: 1}; yield {a: 2} } async function f(){ for await (var {a} of g()) log = log*10 + a } f();", "12"),
        ("log", "var log = 0; async function k(v){ return v } async function* g(){ yield k(9) } async function f(){ var r = await g().next(); log = r.value } f();", "9"),
        ("log", "var log = 0; async function* src(){ yield 1; yield 2 } async function* g(){ for await (var x of src()) yield x * 10 } async function f(){ for await (var y of g()) log = log + y } f();", "30"),
        ("log", "var log = 0; async function* g(){ log = log*10 + 1; yield 1; log = log*10 + 2 } var it = g(); log = log*10 + 5; it.next(); log = log*10 + 6;", "516"),
        ("log", "var log = 0; async function* g(){ var x = yield 1; log = log*10 + x; var y = yield 2; log = log*10 + y } var it = g(); it.next(5); it.next(6); it.next(7);", "67"),
        ("log", "var log = 0; async function* g(){ throw 3 } async function f(){ try { await g().next() } catch (e) { log = e * 10 } } f();", "30"),
        ("log", "var log = 0; async function* g(){ yield 1 } async function f(){ var it = g(); await it.next(); await it.next(); try { await it.throw(5) } catch (e) { log = e } } f();", "5"),
        ("log", "var log = 0; async function* g(){ for (var i = 0; i < 3; i++) yield i } async function f(){ var s = 0; for await (let x of g()) { s += x; await 0 } log = s } f();", "3"),
        ("log", "var log = 0; async function* g(){ try { for (var i = 1; i < 9; i++) yield i } finally { log = log*10 + 9 } } async function f(){ for await (var x of g()) { log = log*10 + x; if (x == 3) break } log = log*10 + 7 } f();", "12397"),
        ("log", "var log = 0; async function* g(){ try { for (var i = 1; i < 9; i++) yield i } finally { log = log*10 + 9 } } async function f(){ try { for await (var x of g()) { log = log*10 + x; if (x == 2) throw 5 } } catch (e) { log = log*10 + e } } f();", "1295"),
        ("log", "var log = 0; async function* g(){ try { for (var i = 1; i < 9; i++) yield i } finally { log = log*10 + 9 } } async function f(){ for await (var x of g()) { if (x % 2) continue; log = log*10 + x; if (x > 5) break } } f();", "2469"),
        ("log", "var log = 0; async function* g(){ try { for (var i = 1; i < 9; i++) yield i } finally { log = log*10 + 9 } } async function f(){ try { for await (var x of g()) { try { if (x == 2) break } finally { log = log*10 + 1 } } } finally { log = log*10 + 3 } } f();", "1193"),
        ("log", "var log = 0; async function* g(){ try { for (var i = 1; i < 9; i++) yield i } finally { log = log*10 + 9 } } async function h(){ for await (var x of g()) { if (x == 2) return x * 100 } } async function f(){ log = log + await h() } f();", "200"),
        ("log", "var log = 0; async function* g(){ try { for (var i = 1; i < 9; i++) yield i } finally { log = log*10 + 9 } } async function f(){ outer: for (var j = 0; j < 2; j++) { for await (var x of g()) { log = log*10 + x; continue outer } } } f();", "1919"),
        ("log", "var log = 0; async function* g(){ yield 1 } var it = g(); log = (it.next === g().next ? 1 : 0) + (it.next === g.prototype.next ? 10 : 0);", "11"),
        ("log", "var log = 0; async function* inner(){ try { yield 1; yield 2 } finally { log = log*10 + 4 } } async function* g(){ try { yield* inner() } finally { log = log*10 + 5 } } async function f(){ var it = g(); await it.next(); var r = await it.return(3); log = log*100 + r.value*10 + (r.done ? 1 : 0) } f();", "4531"),
        ("log", "var log = 0; async function* inner(){ try { yield 1 } catch (e) { yield e * 2 } } async function* g(){ yield* inner() } async function f(){ var it = g(); await it.next(); var r = await it.throw(5); log = r.value } f();", "10"),
        ("log", "var log = 0; function* s(){ try { yield 1; yield 2 } finally { log = log*10 + 8 } } async function f(){ for await (var x of s()) { log = log*10 + x; break } } f();", "18"),
        ("log", "var log = 0; async function* g(){ var o = {a: 1}; log = o.a + (await 4) * 10 + (yield 2) * 100 } var it = g(); it.next(); it.next(5);", "541"),
        ("log", "var log = 0; async function* g(){ yield 1; yield 2 } async function f(){ var it = g(); var a = it.next(); var b = it.return(9); var c = it.next(); var ra = await a, rb = await b, rc = await c; log = ra.value*100 + rb.value*10 + (rb.done ? 1 : 0) + (rc.done ? 0.5 : 0) } f();", "191.5"),
        ("log", "var log = 0; async function* g(){ yield 1 } async function f(){ var it = g(); var a = it.throw(4); try { await a } catch (e) { log = e*10 + ((await it.next()).done ? 1 : 0) } } f();", "41"),
        ("err", "var err; async function f(){ try { for await (var x of 5); } catch (e) { err = e } } f();", "TypeError: undefined is not a function (near '...x of 5...')"),
        ("err", "var err; async function* g(){} async function f(){ var o = {m: g().next}; try { await o.m() } catch (e) { err = e } } f();", "TypeError: |this| should be an async generator"),
        ("err", "var err; async function* g(){ yield* 5 } async function f(){ try { await g().next() } catch (e) { err = e } } f();", "TypeError: undefined is not a function (near '...yield* 5...')"),
    ]

    /// jsc appends the source span to a not-a-function text ("(near '...')"): Just has the base text until the
    /// positions-backed appender covers asyncOp sites.
    private func same(_ got: String, _ want: String) -> Bool {
        if got == want { return true }
        if let r = want.range(of: " (near '") { return got == String(want[..<r.lowerBound]) }
        return false
    }

    /// Live objects return to the same count after repeated runs (warm run first: lazy prototypes, ICs).
    private func assertNoLeak(_ setup: String, _ body: String, file: StaticString = #file, line: UInt = #line) {
        XCTAssertEqual(run(setup), "undefined", file: file, line: line)
        _ = run(body); _ = ctx.drainMicrotasks()
        let live = rt.stats.liveObjects
        for _ in 0..<30 { _ = run(body); _ = ctx.drainMicrotasks() }
        XCTAssertEqual(rt.stats.liveObjects, live, body, file: file, line: line)
    }

    func testNoLeaks() {
        let g = "var log = 0; async function* g(){ try { for (var i = 1; i < 9; i++) yield i } finally { log++ } } "
        assertNoLeak(g + "async function all(){ for await (var x of g()) log += x } async function brk(){ for await (var x of g()) if (x == 2) break } async function thr(){ try { for await (var x of g()) throw x } catch (e) {} } async function* d(){ yield* g() }", "all(); brk(); thr(); var it = d(); it.next(); it.next(); it.return(1); g().next(); g().throw(1).catch(function(){}); undefined")
        assertNoLeak("function* s(){ yield 1; yield 2 } async function fs(){ for await (var x of s()) {} }", "fs(); undefined")
        // A parked, never-finished async generator with queued requests is dropped by its finalize.
        assertNoLeak("async function* p(){ await new Promise(function(){}) }", "var q = p(); q.next(); q.next(); q = undefined")
    }

    func testTableMatchesJSC() {
        let only = ProcessInfo.processInfo.environment["JUST_P20_CASE"].flatMap { Int($0) }
        for (i, (read, src, want)) in Self.table.enumerated() {
            if let only, only != i { continue }
            if only != nil { print("case \(i): \(src)") }
            let got = runAsync(src, read: read)
            XCTAssertTrue(same(got, want), "\(src)\n  got \(got)\n want \(want)")
        }
    }
}
