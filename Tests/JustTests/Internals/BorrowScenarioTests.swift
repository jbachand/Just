// BorrowScenarioTests.swift — TEST-10: scenarios aimed at Just's borrow pass (docs/JUST.md "Borrow checker"): a value
// pushed from a local, an argument or `this` without a dup, when the pass proves the slot still owns it until its
// consumer (a property read's receiver, a call's callee or `this`, arithmetic, drop) runs. Each case tries to break
// that proof — the slot written between the push and the consumer (directly, through mapped `arguments`, direct eval,
// `with`, a closure, a getter, a generator suspended or closed in between, an exception unwinding the operand stack)
// — while the slot holds the ONLY reference. A wrong borrow frees the value under its consumer: a wrong result here,
// and a crash under JUST_POISON=1 (the gate runs the suite both ways). The intent of JeffJS's ManualMemoryCallPath /
// FunctionRecordHandle tests (callee and receiver kept alive across the call); the JS-level ParameterOwnership /
// CallbackRetention groups are ported as conformance groups (TEST-07 / TEST-09) and are not repeated here.

import XCTest
@testable import Just

final class BorrowScenarioTests: JustInternalsCase {

    /// The receiver / callee slot is written while the call's arguments are evaluated.
    func testSlotWrittenBetweenPushAndConsumer() {
        expectTrue([
            ("receiver local reassigned in the argument list", """
                (function () { var s = 0; for (var i = 0; i < 2000; i++) {
                    var o = { m: function (x) { return this.v + x }, v: 2 }; s += o.m((o = null, 1)) } return s === 6000 })()
                """),
            ("callee local reassigned in the argument list", """
                (function () { var s = 0; for (var i = 0; i < 2000; i++) {
                    var f = function (x) { return x + 1 }; s += f((f = 7, 1)) } return s === 4000 })()
                """),
            ("receiver parameter reassigned in the argument list", """
                (function () { function g(o) { return o.m((o = { m: null }, 3)) } var s = 0;
                    for (var i = 0; i < 2000; i++) s += g({ m: function (x) { return x * 2 } }); return s === 12000 })()
                """),
            ("property read receiver reassigned in a computed key", """
                (function () { var s = 0; for (var i = 0; i < 2000; i++) { var o = { k: 5 }; s += o[(o = null, 'k')] } return s === 10000 })()
                """),
            ("arithmetic operand reassigned by the other operand", """
                (function () { var s = ''; for (var i = 0; i < 500; i++) { var a = 'p' + i; s = a + (a = null, 'q') } return s === 'p499q' })()
                """),
            ("compound member assignment whose RHS drops the receiver", """
                (function () { var o, s = 0; for (var i = 0; i < 2000; i++) { o = { n: 1 }; var keep = o; o.n += (o = null, 2); s += keep.n } return s === 6000 })()
                """),
        ])
    }

    /// Writes the pass cannot see in the bytecode of the slot's own function.
    func testHiddenWrites() {
        expectTrue([
            ("mapped arguments write the receiver parameter", """
                (function () { function g(o) { return o.m((arguments[0] = null, 4)) } var s = 0;
                    for (var i = 0; i < 2000; i++) s += g({ m: function (x) { return x + 1 } }); return s === 10000 })()
                """),
            ("mapped arguments write the callee parameter", """
                (function () { function g(f) { return f((arguments[0] = 0, 4)) } var s = 0;
                    for (var i = 0; i < 2000; i++) s += g(function (x) { return x * 3 }); return s === 24000 })()
                """),
            ("direct eval writes the receiver", """
                (function () { var s = 0; for (var i = 0; i < 300; i++) {
                    var o = { m: function (x) { return x + 2 } }; s += o.m(eval('o = null; 1')) } return s === 900 })()
                """),
            ("with-scope write of the receiver", """
                (function () { var env = {}; var s = 0; for (var i = 0; i < 500; i++) {
                    var o = { m: function () { return 7 } }; with (env) { s += o.m((o = null, 0)) } } return s === 3500 })()
                """),
            ("closure writes the captured receiver while the arguments run", """
                (function () { var s = 0; for (var i = 0; i < 2000; i++) {
                    var o = { m: function (x) { return x + this.v }, v: 1 }; var kill = function () { o = null; return 2 };
                    s += o.m(kill()) } return s === 6000 })()
                """),
            ("getter on the argument path drops the receiver's last holder", """
                (function () { var box = { o: null }; var src = { get a() { box.o = null; return 5 } }; var s = 0;
                    for (var i = 0; i < 2000; i++) { box.o = { m: function (x) { return x } }; s += box.o.m(src.a) } return s === 10000 })()
                """),
            ("callee drops the only other reference to `this` and reassigns its caller's variable", """
                (function () { var o; function m() { o = null; var junk = []; for (var k = 0; k < 20; k++) junk.push({ k: k }); return this.v }
                    var s = 0; for (var i = 0; i < 2000; i++) { o = { v: 3, m: m }; s += o.m() } return s === 6000 })()
                """),
            ("method deletes itself from its receiver during the call", """
                (function () { var s = 0; for (var i = 0; i < 2000; i++) {
                    var o = { v: 2 }; o.m = function () { delete o.m; o = null; return this.v }; s += o.m() } return s === 4000 })()
                """),
        ])
    }

    /// Suspension and unwinding with borrowed operands on the stack.
    func testSuspensionAndUnwinding() {
        expectTrue([
            ("generator suspended mid-call, then closed", """
                (function () { var n = 0; function* g() { var o = { m: function (x) { return x } }; n += o.m(yield 1) }
                    for (var i = 0; i < 1000; i++) { var it = g(); it.next(); it.return(0) }
                    for (var i = 0; i < 1000; i++) { var it = g(); it.next(); it.next(2) } return n === 2000 })()
                """),
            ("generator suspended mid-call, then thrown into", """
                (function () { var n = 0; function* g() { var o = { m: function (x) { return x } }; try { n += o.m(yield 1) } catch (e) { n += e } }
                    for (var i = 0; i < 1000; i++) { var it = g(); it.next(); it.throw(3) } return n === 3000 })()
                """),
            ("await between the receiver push and the call", """
                (function () { var n = 0; async function f() { var o = { m: function (x) { return x } }; n += o.m(await 2) }
                    for (var i = 0; i < 500; i++) f(); globalThis.__borrowAwait = function () { return n === 2 }; return true })()
                """),
            ("await result (settled)", "__borrowAwait()"),
            ("exception thrown while the receiver and callee are on the stack", """
                (function () { function boom() { throw { v: 1 } } var s = 0; for (var i = 0; i < 2000; i++) {
                    var o = { m: function () { return 0 } }; try { o.m(1, boom()) } catch (e) { s += e.v } } return s === 2000 })()
                """),
            ("exception through finally with borrowed operands", """
                (function () { function boom() { throw 1 } var s = 0; for (var i = 0; i < 1000; i++) {
                    var o = { m: function () { return 0 }, v: 1 }; try { try { s += o.v + o.m(boom()) } finally { s += o.v } } catch (e) { s++ } } return s === 2000 })()
                """),
            ("break / continue / return out of a for-of while the iterator is borrowed", """
                (function () { var s = 0; for (var i = 0; i < 500; i++) { var a = [{ v: 1 }, { v: 2 }, { v: 3 }];
                    for (var x of a) { a = null; if (x.v == 2) break; s += x.v }
                    var b = [1, 2]; for (var y of b) { b = null; continue } s += (function () { var c = [{ v: 4 }]; for (var z of c) { c = null; return z.v } })() }
                    return s === 2500 })()
                """),
        ])
    }

    /// Borrowed `this` in constructors, accessors and natives that call back into JS.
    func testThisAndNativeCallbacks() {
        expectTrue([
            ("forEach callback drops the array being iterated", """
                (function () { var s = 0; for (var i = 0; i < 500; i++) { var a = [{ v: 1 }, { v: 2 }];
                    a.forEach(function (x, k, arr) { a = null; s += x.v + arr.length }) } return s === 500 * 7 })()
                """),
            ("sort comparator drops the array", """
                (function () { var ok = true; for (var i = 0; i < 300; i++) { var a = [3, 1, 2];
                    var r = a.sort(function (x, y) { a = null; return x - y }); ok = ok && r.join() === '1,2,3' } return ok })()
                """),
            ("replace callback drops the regexp and the string", """
                (function () { var ok = true; for (var i = 0; i < 300; i++) { var re = /b/g, s = 'abcb' + i;
                    var r = s.replace(re, function (m) { re = null; s = null; return m.toUpperCase() }); ok = ok && r === 'aBcB' + i } return ok })()
                """),
            ("constructor drops the only reference to its new.target", """
                (function () { var s = 0; for (var i = 0; i < 1000; i++) { var C = function () { C = null; this.v = 2 };
                    C.prototype.w = 1; var o = new C(); s += o.v + o.w } return s === 3000 })()
                """),
            ("getter drops its holder", """
                (function () { var s = 0; for (var i = 0; i < 1000; i++) { var o = { get g() { o = null; return this.v }, v: 4 }; s += o.g } return s === 4000 })()
                """),
            ("Map.forEach callback deletes and re-adds entries", """
                (function () { var s = 0; for (var i = 0; i < 300; i++) { var m = new Map([[1, { v: 1 }], [2, { v: 2 }]]);
                    m.forEach(function (v, k, mm) { mm.delete(k); if (k < 4) mm.set(k + 2, { v: k + 2 }); m = null; s += v.v }) } return s === 300 * 15 })()
                """),
        ])
    }

    /// The same scenarios with the borrow pass off must agree (FIX-03 switches): only the dup / free pairs differ.
    func testScenariosAgreeWithPassesOff() {
        var o = JustOptions(); o.passes.borrow = false
        let off = JustRuntime(options: o); defer { off.teardown() }
        let c = off.newContext()
        let src = """
            (function () { var s = 0; for (var i = 0; i < 1000; i++) {
                var o = { m: function (x) { return this.v + x }, v: 2 }; s += o.m((o = null, 1));
                var f = function (x) { return x + 1 }; s += f((f = 7, 1)) } return s })()
            """
        XCTAssertEqual(run(src, c), run(src))
    }
}
