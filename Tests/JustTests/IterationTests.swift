// IterationTests.swift — CORE-19: for-in (enum cache + generic chain walk), for-of (iterator protocol, fast arrays
// and strings, IteratorClose on break / return / throw / outer continue), justIterableToList.
//
// The table was captured from JavaScriptCore (`jsc`, JSC_useJIT=false) running each case through `(0,eval)` with the
// same helpers defined in JS (Scripts-free: the capture harness is described in the CORE-19 report). Each row is
// "<log>|<completion>" or "<log>|THROW <error>", compared exactly (PARSE-24: JSC's source-appender tails included).

import Foundation
import XCTest
@testable import Just

final class IterationTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var logged: [String] = []

    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        installHelpers()
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    static let helpersJS = """
        function mk(n){ return iterable(function(){ var i = 0; return { next: function(){ i++; return i > n ? {done: true} : {done: false, value: i} }, return: function(){ log(-1); return {} } } }) }
        function mkr(n, k){ return iterable(function(){ var i = 0; var it = { next: function(){ i++; return i > n ? {done: true} : {done: false, value: i} } };
          if (k == 1) it.return = function(){ log(-1); throw 8 }; if (k == 2) it.return = function(){ log(-1); return 1 }; if (k == 3) it.return = 5; if (k == 4) it.return = null; return it }) }
        function mkn(n){ return iterable(function(){ var i = 0; return { next: function(){ i++; if (i == n) throw 9; return {done: false, value: i} }, return: function(){ log(-1); return {} } } }) }
        """

    private func installHelpers() {
        ctx.registerNativeFunction("log", length: 1) { [unowned self] c, _, a in
            self.logged.append(c.string(of: a.count > 0 ? a[0] : c.undefined) ?? "?"); return c.undefined
        }
        ctx.registerNativeFunction("arr", length: 0) { c, _, a in c.makeArray(a.map { c.retain($0) }) }
        ctx.registerNativeFunction("iterable", length: 1) { c, _, a in
            let o = c.makeObject()
            _ = justDefineValue(c.h, o.objPtr, JA.symIterator, c.retain(a.count > 0 ? a[0] : c.undefined), flags: JP.cwe)
            return o
        }
        ctx.registerNativeFunction("delB", length: 1) { c, _, a in _ = c.delete(a[0], "b"); return c.undefined }
        ctx.registerNativeFunction("push", length: 2) { c, _, a in _ = justArrayPush(c.h, a[0].objPtr, c.retain(a[1])); return c.undefined }
        ctx.registerNativeFunction("str", length: 0) { c, _, _ in c.string("a\u{1F600}b") }
        XCTAssertEqual(run(IterationTests.helpersJS), "|undefined")
    }

    private func run(_ src: String) -> String {
        logged = []
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        let tail: String
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; tail = "THROW " + (ctx.string(of: e) ?? "?") }
        else { tail = ctx.string(of: v) ?? "?" }
        return logged.joined(separator: ",") + "|" + tail
    }

    static let jscTable: [(String, String)] = [
        ("var o = {b:1, a:2}; for (var k in o) log(k)", "b,a|undefined"),
        ("for (var k in arr(5,6)) log(k)", "0,1|undefined"),
        ("var a = arr(5,6); a.q = 1; for (var k in a) log(k)", "0,1,q|undefined"),
        ("function P(){ this.a = 1 } P.prototype.x = 1; var o = new P(); o.b = 2; for (var k in o) log(k)", "a,b,x|undefined"),
        ("function P(){ } P.prototype.x = 1; var o = new P(); o.x = 2; for (var k in o) log(k)", "x|undefined"),
        ("var o = {a:1, b:2, c:3}; for (var k in o) { log(k); delB(o) }", "a,c|undefined"),
        ("var o = {a:1, b:2}; for (var k in o) { log(k); o.c = 1 }", "a,b|1"),
        ("var o = {a:1, b:2, c:3}; delB(o); for (var k in o) log(k)", "a,c|undefined"),
        ("for (var k in null) log(1); 7", "|7"),
        ("for (var k in undefined) log(1); 7", "|7"),
        ("for (var k in 5) log(k); 8", "|8"),
        ("for (var k in str()) log(k)", "0,1,2,3|undefined"),
        ("var n = 0; for (var k in {a:1, b:2, c:3}) { n++; if (n == 2) break } n", "|2"),
        ("var n = 0; for (var k in {a:1, b:2, c:3}) { if (n++ == 0) continue; log(k) } n", "b,c|3"),
        ("var g = {}; var i = 0; for (let k in {a:1, b:2}) { if (i++ == 0) g.f = function(){ return k } } log(g.f())", "a|undefined"),
        ("for (var k in {a:1}) k", "|a"),
        ("5; for (var k in {}) {}", "|undefined"),
        ("var n = 0; for (var k in {a:1, b:2}) for (var j in {c:1, d:2}) n++; n", "|4"),
        ("var s = 0; for (var x of arr(1,2,3)) s = s * 10 + x; s", "|123"),
        ("var s = 0; for (let x of arr(1,2,3)) s = s * 10 + x; s", "|123"),
        ("for (const x of arr(4,5)) log(x)", "4,5|undefined"),
        ("var g = {}; for (let x of arr(1,2,3)) { if (x == 2) g.f = function(){ return x } } g.f()", "|2"),
        ("var o = {}; for (o.p of arr(1,2)) {} o.p", "|2"),
        ("var a = arr(1,2); var n = 0; for (var x of a) { n++; if (n < 4) push(a, n * 10) } log(n); a.length", "5|5"),
        ("for (var x of arr(1,2)) x", "|2"),
        ("5; for (var x of arr()) {}", "|undefined"),
        ("for (var c of str()) log(c)", "a,😀,b|undefined"),
        ("var s = 0; for (var x of mk(3)) s += x; s", "|6"),
        ("for (var x of mk(3)) { log(x); if (x == 2) break }", "1,2,-1|undefined"),
        ("function f(){ for (var x of mk(3)) { if (x == 2) return x * 10 } } f()", "-1|20"),
        ("try { for (var x of mk(3)) { throw 7 } } catch (e) { log(e) }", "-1,7|undefined"),
        ("for (var x of mk(3)) { if (x == 1) continue; log(x) }", "2,3|undefined"),
        ("o: for (var x of mk(2)) { for (var y of mk(2)) { break o } }", "-1,-1|undefined"),
        ("o: for (var x of mk(2)) { for (var y of mk(2)) { log(x * 10 + y); continue o } }", "11,-1,21,-1|undefined"),
        ("for (var x of mk(3)) { try { break } finally { log(9) } }", "9,-1|undefined"),
        ("l: try { for (var x of mk(3)) { break l } } finally { log(9) }", "-1,9|undefined"),
        ("function f(){ try { for (var x of mk(3)) { return 5 } } finally { log(9) } } f()", "-1,9|5"),
        ("function f(){ for (var x of mk(2)) { for (var y of mk(2)) { return 6 } } } f()", "-1,-1|6"),
        ("function g(){ throw 3 } try { for (var x of mk(2)) g() } catch (e) { log(e) }", "-1,3|undefined"),
        ("try { for (var x of mk(2)) { for (var y of mk(2)) { throw 4 } } } catch (e) { log(e) }", "-1,-1,4|undefined"),
        ("try { for (var x of mk(2)) { try { throw 1 } catch (e) { log(e) } } } catch (e) { log(e) }", "1,1|undefined"),
        ("try { for (var x of mkr(2, 1)) break } catch (e) { log(e) }", "-1,8|undefined"),
        ("try { for (var x of mkr(2, 1)) throw 2 } catch (e) { log(e) }", "-1,2|undefined"),
        ("try { for (var x of mkr(2, 2)) break } catch (e) { log(e) }", "-1,TypeError: Iterator result interface is not an object.|undefined"),
        ("for (var x of mkr(2, 2)) throw 2", "-1|THROW 2"),
        ("for (var x of mkr(2, 3)) break", "|THROW TypeError: x of mkr is not a function. (In 'x of mkr(2, 3)', 'x of mkr' is 5)"),
        ("for (var x of mkr(2, 4)) break", "|undefined"),
        ("try { for (var x of mkr(2, 3)) break } catch (e) { log(e) }", "TypeError: x of mkr is not a function. (In 'x of mkr(2, 3)', 'x of mkr' is 5)|undefined"),
        ("for (var x of mkr(2, 3)) throw 5", "|THROW 5"),
        ("for (var x of mkn(3)) log(x)", "1,2|THROW 9"),
        ("try { for (var x of mkn(3)) log(x) } catch (e) { log(e) }", "1,2,9|undefined"),
        ("for (var x of {}) {}", "|THROW TypeError: {} is not iterable"),
        ("for (var x of 5) {}", "|THROW TypeError: number is not iterable"),
        ("for (var x of true) {}", "|THROW TypeError: true is not iterable"),
        ("var u; for (var x of u) {}", "|THROW TypeError: undefined is not an object (evaluating 'u')"),
        ("for (var x of iterable(function(){ return 1 })) {}", "|THROW TypeError: Iterator result interface is not an object."),
        ("for (var x of iterable(function(){ return {next: 1} })) {}", "|THROW TypeError: x of iterable is not a function. (In 'x of iterable(function(){ return {next: 1} })', 'x of iterable' is 1)"),
        ("for (var x of iterable(function(){ return {next: function(){ return 1 }} })) {}", "|THROW TypeError: Iterator result interface is not an object."),
        ("for (var x of iterable(5)) {}", "|THROW TypeError: {} is not iterable"),
        ("var n = 0; for (var x of iterable(function(){ return {next: function(){ n++; return {done: n > 2, value: n} }} })) log(x); n", "1,2|3"),
        ("function f(){ var s = 0; for (var x of arr(1,2,3)) { for (var y of arr(10,20)) s += x * y } return s } f()", "|180"),
        ("var c = 0; function f(){ for (let x of mk(3)) { try { if (x == 2) return x } finally { c++ } } } f() * 10 + c", "-1|22"),
    ]

    func testTableMatchesJSC() {
        for (src, want) in IterationTests.jscTable { XCTAssertEqual(run(src), want, src) }
    }

    func testTableWithPassesOff() {
        for (v, passes) in JustPassesOff.configs {
            ctx = nil; rt.teardown(); rt = JustRuntime(options: JustPassesOff.options(passes)); ctx = rt.newContext()
            installHelpers()
            JustPassesOff.assertTookEffect(rt.heap, passes, v)
            for (src, want) in IterationTests.jscTable { XCTAssertEqual(run(src), want, "\(v): \(src)") }
        }
    }

    func testTDZInTheHead() {
        XCTAssertTrue(run("for (let x of x) {}").hasPrefix("|THROW ReferenceError: "))
        XCTAssertTrue(run("for (let k in k) {}").hasPrefix("|THROW ReferenceError: "))
        // A closure made in the head sees the TDZ binding, not an iteration's.
        XCTAssertTrue(run("var g; for (let x of (g = function(){ return x }, arr(1))) {} g()").hasPrefix("|THROW ReferenceError: "))
    }

    // MARK: No leaks, no per-iteration allocation

    private func assertNoLeak(_ body: String, file: StaticString = #file, line: UInt = #line) {
        _ = run(body)
        let live = rt.stats.liveObjects
        for _ in 0..<30 { _ = run(body) }
        XCTAssertEqual(rt.stats.liveObjects, live, body, file: file, line: line)
    }

    func testNoLeaks() {
        assertNoLeak("var s = 0; for (var x of arr({}, {}, 3)) s++; s")
        assertNoLeak("for (var x of arr({}, {})) break")
        assertNoLeak("try { for (var x of arr({}, {})) throw {} } catch (e) {}")
        assertNoLeak("for (var x of mk(3)) break")
        assertNoLeak("try { for (var x of mk(3)) throw {} } catch (e) {}")
        assertNoLeak("try { for (var x of mkr(2, 1)) break } catch (e) {}")
        assertNoLeak("try { for (var x of mkr(2, 2)) throw {} } catch (e) {}")
        assertNoLeak("function f(){ for (var x of mk(3)) { var o = {}; return o } } f()")
        assertNoLeak("try { for (var x of mkn(2)) {} } catch (e) {}")
        assertNoLeak("try { for (var x of {}) {} } catch (e) {}")
        assertNoLeak("var n = 0; for (var k in {a: {}, b: {}}) n++")
        assertNoLeak("var o = {a: 1, b: 2, c: 3}; delB(o); for (var k in o) {}")
        assertNoLeak("var o = {a: 1, b: 2}; for (var k in o) break")
        assertNoLeak("var o = {a: 1}; try { for (var k in o) throw {} } catch (e) {}")
        assertNoLeak("for (var c of str()) {}")
    }

    /// A for-of over a fast array and a for-in over a cached shape allocate nothing per iteration (one for-in key
    /// iterator per loop, none for the array).
    func testNoPerIterationAllocation() {
        XCTAssertEqual(run("var big = arr(); for (var i = 0; i < 1000; i++) push(big, i); var p = {a: 1, b: 2, c: 3, d: 4}; 0"), "|0")
        func allocs(_ src: String) -> Int {
            _ = run(src)                                   // warm (ICs, shapes, enum cache)
            let b0 = rt.stats.liveObjects
            var peak = 0
            ctx.registerNativeFunction("probe", length: 0) { [unowned self] c, _, _ in peak = max(peak, self.rt.stats.liveObjects - b0); return c.undefined }
            _ = run(src)
            return peak
        }
        let base = allocs("var s = 0; for (var i = 0; i < 1000; i++) { s += i; probe() } s")
        XCTAssertLessThanOrEqual(allocs("var s = 0; for (var x of big) { s += x; probe() } s"), base)
        XCTAssertLessThanOrEqual(allocs("for (var j = 0; j < 100; j++) for (var k in p) probe()"), base + 1)
    }

    // MARK: The array-iterator protector gates the fast path

    func testArrayFastPathNeedsTheProtector() {
        XCTAssertEqual(run("var s = 0; for (var x of arr(1, 2)) s += x; s"), "|3")
        justProtectorInvalidate(ctx.h, JustProtector.arrayIterator)
        // The generic path: Array.prototype[@@iterator] (BLT-11) and %ArrayIteratorPrototype%.next.
        XCTAssertEqual(run("var s = 0; for (var x of arr(1, 2)) s += x; s"), "|3")
    }

    func testOwnIteratorOnAnArrayIsCalled() {
        XCTAssertEqual(run("""
            var a = arr(1, 2, 3); var it = iterable(function(){ return { next: function(){ return {done: true} } } });
            0
            """), "|0")
        let a = ctx.get(ctx.global, "a"); defer { ctx.release(a) }
        let it = ctx.get(ctx.global, "it"); defer { ctx.release(it) }
        let f = justGet(ctx.h, it.objPtr, JA.symIterator)
        _ = justDefineValue(ctx.h, a.objPtr, JA.symIterator, f, flags: JP.cwe)
        XCTAssertEqual(run("var n = 0; for (var x of a) n++; n"), "|0")
    }

    func testIteratorReturnIsLookedUpAtCloseTime() {
        // `return` added while the loop runs is still found by the close.
        XCTAssertEqual(run("""
            var it = { next: function(){ return {done: false, value: 1} } };
            for (var x of iterable(function(){ return it })) { it.return = function(){ log(5); return {} }; break } 7
            """), "5|7")
    }

    // MARK: justIterableToList

    func testIterableToList() {
        let h = ctx.h
        func list(_ v: JustValue) -> [String]? {
            var out = JustValueList(ptr: nil, count: 0, cap: 0)
            defer { justListFree(h, &out) }
            guard justIterableToList(h, v, &out) else { return nil }
            return (0..<out.count).map { ctx.string(of: out.ptr![$0]) ?? "?" }
        }
        XCTAssertEqual(run("var a = arr(1, 2, 3); var g = mk(2); var bad = mkn(2); 0"), "|0")
        for (name, want) in [("a", ["1", "2", "3"]), ("g", ["1", "2"])] {
            let v = ctx.get(ctx.global, name); defer { ctx.release(v) }
            XCTAssertEqual(list(v), want, name)
        }
        let s = ctx.string("x\u{1F600}"); defer { ctx.release(s) }
        XCTAssertEqual(list(s), ["x", "\u{1F600}"])
        let bad = ctx.get(ctx.global, "bad"); defer { ctx.release(bad) }
        XCTAssertNil(list(bad))
        let e = ctx.takeException(); ctx.release(e)
        XCTAssertNil(list(.int(5)))
        let e2 = ctx.takeException(); defer { ctx.release(e2) }
        XCTAssertEqual(ctx.string(of: e2), "TypeError: number is not iterable")
        // On failure the caller's list is left as it was.
        var out = JustValueList(ptr: nil, count: 0, cap: 0)
        justListAppend(h, &out, .int(7))
        XCTAssertFalse(justIterableToList(h, bad, &out))
        XCTAssertEqual(out.count, 1)
        justListFree(h, &out)
        ctx.release(ctx.takeException())
    }

    // MARK: Native boundaries and terminations

    func testUncaughtThrowFromBodyClosesAndReachesHost() {
        XCTAssertEqual(run("for (var x of mk(3)) throw 4"), "-1|THROW 4")
        XCTAssertEqual(run("function f(){ for (var x of mk(3)) throw 4 } f()"), "-1|THROW 4")
        XCTAssertEqual(run("var s = 0; for (var x of mk(4)) s += x; s"), "|10")   // the heap is usable afterwards
    }

    func testNestedFunctionsInBodyAndReturnMethod() {
        XCTAssertEqual(run("""
            function inner(){ var s = 0; for (var y of mk(2)) s += y; return s }
            var t = 0; for (var x of mk(3)) { t += inner(); if (x == 2) break } t
            """), "-1|6")
    }
}
