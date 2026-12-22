// PerfNativeCallTests — PERF-NATIVE-CALL: a native method call's quickened ops must answer exactly what the generic
// ones do. `getField2Out`: the method read at a monomorphic own slot past the four in-object ones (`Math.abs`,
// `Array.isArray`, `JSON.parse`); `getField2Str`: a method of a string primitive that is an own data slot of
// %String.prototype% (`s.charCodeAt`); `callMethodN`: a method call whose callee was a native function of this realm.
// Each guard failing (the builtin replaced by a JS / bound / Proxy / class / non-callable value, shadowed by a
// getter, deleted and restored, the namespace or the global replaced, a property added under the site, another
// receiver shape, a prototype method, a primitive, a Proxy, null / undefined, String.prototype patched with strict
// and sloppy functions, a getter, a deleted method found on Object.prototype, natives and JS functions in turn at
// one call site) must fall back with the same result and error text. Also: `this` for natives at plain and method
// calls, results dropped / stored / folded through `| 0` (and a throwing conversion), exceptions thrown by natives
// and through callbacks, call / apply forwarding and push sites reached through the quickened call, natives that
// re-enter the VM, Error.stack function names. Expected values are JavaScriptCore's (system jsc, captured 2026-12-21).

import XCTest
@testable import Just

final class PerfNativeCallTests: XCTestCase {
    func testFastPathsMatchJsc() {
        let (result, err, _) = JustEngine.run(source: Self.source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)"); return }
        let got = (result ?? "").split(separator: "|", omittingEmptySubsequences: false)
        let want = Self.expected.split(separator: "|", omittingEmptySubsequences: false)
        XCTAssertEqual(got.count, want.count)
        for (i, (g, w)) in zip(got, want).enumerated() where g != w { XCTFail("case \(i): got \(g), want \(w)") }
    }

    func testPassesOffAndPoison() {
        for (name, passes) in JustPassesOff.configs {
            let rt = JustRuntime(options: JustPassesOff.options(passes))
            JustPassesOff.assertTookEffect(rt.heap, passes, name)
            let ctx = rt.newContext()
            let v = ctx.eval(source: Self.source, filename: "t.js")
            XCTAssertFalse(v.isException, name)
            XCTAssertEqual(ctx.string(of: v), Self.expected, name)
            ctx.release(v)
            rt.teardown()
        }
    }

    /// The ops of a function value's code (the no-specialize bit dropped).
    private func ops(_ v: JustValue) -> [JOp] {
        guard v.isObj, v.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue else { return [] }
        let c = justFnCode(v.objPtr)
        var r: [JOp] = []
        var w = 0
        while w < Int(c.pointee.opCount) {
            let op = JOp(rawValue: UInt8(truncatingIfNeeded: c.pointee.ops[w]))!
            r.append(op); w += 1 + justOperandCount(op)
        }
        return r
    }

    /// The sites are really rewritten (the fast paths ran), and a failed guard puts the generic op back for good.
    func testSitesQuickenAndDespecialize() throws {
        try XCTSkipIf(justNativeQuickOff, "JUST_NATIVE_QUICK_OFF is set")
        let rt = JustRuntime()
        let ctx = rt.newContext()
        func run(_ src: String) -> [JOp] {
            let v = ctx.eval(source: src, filename: "q.js")
            XCTAssertFalse(v.isException, src)
            let r = ops(v); ctx.release(v); return r
        }
        // an own slot past the in-object four: quickened; the value replaced under it: still quickened
        var o = run("function ma(x) { return Math.abs(x) } ma(-1); ma(-2); ma")
        XCTAssertTrue(o.contains(.getField2Out) && !o.contains(.getField2), "\(o)")
        o = run("var sv = Math.abs; Math.abs = function (x) { return 7 }; var r7 = ma(-1); Math.abs = sv; if (r7 !== 7 || ma(-3) !== 3) throw new Error('bad'); ma")
        XCTAssertTrue(o.contains(.getField2Out), "\(o)")
        // the namespace's shape changes (a property added): the generic op again, for good
        o = run("Math.extraProp = 1; if (ma(-4) !== 4) throw new Error('bad'); delete Math.extraProp; ma(-5); ma")
        XCTAssertTrue(o.contains(.getField2) && !o.contains(.getField2Out), "\(o)")
        // an in-object slot keeps its own op; a prototype method keeps getField2Proto
        o = run("function m1(q) { return q.f(1) } var small = { f: function (x) { return x } }; m1(small); m1(small); m1")
        XCTAssertTrue(o.contains(.getField2In) && !o.contains(.getField2Out), "\(o)")
        o = run("function m2(q) { return q.f(1) } var big = { a: 1, b: 2, c: 3, d: 4, e: 5, f: function (x) { return x } }; m2(big); m2(big); m2")
        XCTAssertTrue(o.contains(.getField2Out), "\(o)")
        o = run("m2(small); m2(big); m2")
        XCTAssertTrue(o.contains(.getField2) && !o.contains(.getField2Out), "\(o)")
        o = run("function m3(q) { return q.f(1) } m3(big); m3(big); m3")
        XCTAssertTrue(o.contains(.getField2Out), "\(o)")
        o = run("String.prototype.f = function (x) { return x }; m3('prim'); delete String.prototype.f; m3(big); m3")
        XCTAssertTrue(o.contains(.getField2) && !o.contains(.getField2Out), "\(o)")
        // a string primitive's method: quickened; the method replaced: still quickened (the slot is read again)
        o = run("function cc(s) { return s.charCodeAt(0) } cc('a'); cc('b'); cc")
        XCTAssertTrue(o.contains(.getField2Str) && !o.contains(.getField2), "\(o)")
        o = run("var sc = String.prototype.charCodeAt; String.prototype.charCodeAt = function () { return 'p' }; var rp = cc('a'); String.prototype.charCodeAt = sc; if (rp !== 'p' || cc('a') !== 97) throw new Error('bad'); cc")
        XCTAssertTrue(o.contains(.getField2Str), "\(o)")
        // another kind of receiver, or String.prototype's shape changing: the generic op again
        o = run("if (cc(new String('z')) !== 122) throw new Error('bad'); cc('a'); cc")
        XCTAssertTrue(o.contains(.getField2) && !o.contains(.getField2Str), "\(o)")
        o = run("function c2(s) { return s.charCodeAt(0) } c2('a'); c2('b'); String.prototype.zz = 1; if (c2('c') !== 99) throw new Error('bad'); delete String.prototype.zz; c2('d'); c2")
        XCTAssertTrue(o.contains(.getField2) && !o.contains(.getField2Str), "\(o)")
        // `length`, an inherited method and a number receiver never take the string form
        o = run("function c3(s) { return s.length.toString() + s.hasOwnProperty('x') } c3('a'); c3('b'); c3")
        XCTAssertFalse(o.contains(.getField2Str), "\(o)")
        o = run("function c4(n) { return n.toFixed(1) } c4(1); c4(2); c4")
        XCTAssertFalse(o.contains(.getField2Str) || o.contains(.getField2Out), "\(o)")
        // the call: a native method quickens the site; a JS function there moves it to the JS form, a native after
        // that to the generic op for good
        o = run("function nm(q, x) { return q.m(x) } var hn = { m: Math.abs }, hj = { m: function (x) { return -x } }; nm(hn, -1); nm(hn, -2); nm")
        XCTAssertTrue(o.contains(.callMethodN) && !o.contains(.callMethod), "\(o)")
        o = run("if (nm(hj, 3) !== -3) throw new Error('bad'); nm(hj, 4); nm")
        XCTAssertTrue(o.contains(.callMethodJ) && !o.contains(.callMethodN), "\(o)")
        o = run("if (nm(hn, -5) !== 5) throw new Error('bad'); nm(hj, 1); nm(hn, -1); nm")
        XCTAssertTrue(o.contains(.callMethod) && !o.contains(.callMethodN) && !o.contains(.callMethodJ), "\(o)")
        // a bound function / a non-callable at a native site: generic for good
        o = run("function nb(q, x) { return q.m(x) } nb(hn, -1); nb(hn, -1); if (nb({ m: Math.abs.bind(null) }, -6) !== 6) throw new Error('bad'); nb(hn, -1); nb")
        XCTAssertTrue(o.contains(.callMethod) && !o.contains(.callMethodN), "\(o)")
        o = run("function nc(q, x) { return q.m(x) } nc(hn, -1); nc(hn, -1); try { nc({ m: 5 }, 1); throw new Error('no throw') } catch (e) { if (!(e instanceof TypeError)) throw e } nc(hn, -1); nc")
        XCTAssertTrue(o.contains(.callMethod) && !o.contains(.callMethodN), "\(o)")
        // the site keeps its form when the native throws
        o = run("function nt(s, n) { try { return s.repeat(n) } catch (e) { return e.name } } nt('a', 1); nt('a', -1); nt('a', 2); nt")
        XCTAssertTrue(o.contains(.callMethodN), "\(o)")
        // push still takes its own form through the quickened call, call / apply still forward
        o = run("function np(a, v) { return a.push(v) } var arr = []; np(arr, 1); np(arr, 2); np")
        XCTAssertTrue(o.contains(.callMethodPush) && !o.contains(.callMethodN), "\(o)")
        o = run("function np2(a, v) { return a.push(v, v) } np2(arr, 1); np2(arr, 2); np2")
        XCTAssertTrue(o.contains(.callMethodN), "\(o)")
        o = run("function jf(x) { return x + 1 } function vc(f, x) { return f.call(null, x) } vc(jf, 1); vc(jf, 2); vc")
        XCTAssertTrue(o.contains(.forwardCallMethod) && !o.contains(.callMethodN), "\(o)")
        o = run("function va(f, x) { return f.apply(null, [x]) } va(jf, 1); va(jf, 2); va")
        XCTAssertTrue(o.contains(.forwardApplyMethod) && !o.contains(.callMethodN), "\(o)")
        o = run("function vn(x) { return Math.max.call(null, x, 1) } vn(1); vn(2); vn")
        XCTAssertTrue(o.contains(.callMethodN), "\(o)")
        // a plain call and a construct of a native keep the generic ops
        o = run("function pc(f, x) { return f(x) } pc(Math.abs, -1); pc(Math.abs, -2); function pn() { return new Map().size } pn(); pn(); [pc, pn][0]")
        XCTAssertTrue(o.contains(.call) && !o.contains(.callMethodN), "\(o)")
        rt.teardown()
    }

    /// Method reads and native calls with temporaries leave nothing behind: same live-object count after a second run.
    func testNoLeak() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let body = "(function () { var t = 0; for (var i = 0; i < 40; i++) { var s = 'k' + i; t += s.charCodeAt(1) + s.concat('!', s).length + Object.keys({ a: i, b: s }).length + Math.max(i, [i].indexOf(i)) + JSON.stringify({ s: s }).length + ({ a: 1, b: 2, c: 3, d: 4, e: 5, f: function (x) { return x.length } }).f([s, s]); try { null.x } catch (e) { t += String(e.message).length } try { s.repeat(-1) } catch (e) { t += 1 } var o = Object(s) | 0; t += o } return t })()"
        let v0 = ctx.eval(source: body, filename: "w.js"); let first = ctx.string(of: v0); ctx.release(v0)
        _ = rt.collectGarbage()
        let live = rt.stats.liveObjects
        let v1 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v1), first); ctx.release(v1)
        _ = rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live)
        rt.teardown()
    }

    static let source = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
function t(f) { try { return f(); } catch (e) { return e.constructor.name + ": " + e.message; } }
// --- a namespace method (own slot past the in-object four) called in a loop: read and call both quickened
function ma(x) { return Math.abs(x); }
function mm(x, y) { return Math.max(x, y) + Math.min(x, y) + Math.floor(x / 3) + Math.sqrt(y); }
var s = 0; for (var i = 0; i < 8; i++) s += ma(i - 4) + mm(i, 16); p(s);
p([ma(-2.5), ma("-7"), ma(null), String(ma(undefined)), String(ma()), ma({ valueOf: function () { return -3; } }), ma(-0) === 0, 1 / ma(-0)]);
p([t(function () { return ma(Symbol()); }), t(function () { return ma(1n); }), t(function () { return ma({ valueOf: function () { throw new RangeError("vo"); } }); }), ma(-9)]);
// the builtin replaced, shadowed by a getter, deleted, restored
var savedAbs = Math.abs;
Math.abs = function (x) { return "patched:" + x; }; p([ma(-1), ma(-2)]);
Math.abs = savedAbs; p(ma(-3));
Object.defineProperty(Math, "abs", { get: function () { return function (x) { return "getter:" + x; }; }, configurable: true }); p([ma(-4), ma(-5)]);
delete Math.abs; p(t(function () { return ma(-6); }));
Math.abs = savedAbs; p([ma(-7), ma(-8)]);
Math.abs = 5; p(t(function () { return ma(1); })); Math.abs = undefined; p(t(function () { return ma(1); })); Math.abs = savedAbs.bind(null); p(ma(-10));
Math.abs = new Proxy(savedAbs, {}); p(ma(-11)); Math.abs = class A { }; p(t(function () { return ma(1); })); Math.abs = savedAbs; p(ma(-12));
// the global itself replaced
var savedMath = Math; Math = { abs: function (x) { return "other:" + x; } }; p([ma(-1), ma(-2)]); Math = savedMath; p(ma(-13));
Math = undefined; p(t(function () { return ma(1); })); Math = null; p(t(function () { return ma(1); })); Math = savedMath; p(ma(-14));
// a property added to / removed from the namespace under the quickened read
Math.extra1 = 1; p(ma(-15)); delete Math.extra1; p(ma(-16)); Object.freeze; p(mm(9, 4));
// --- one method site, many receivers: own slot past four, in-object, prototype, primitive, proxy, null
function cm(o, a) { return o.f(a); }
var big = { a: 1, b: 2, c: 3, d: 4, e: 5, f: function (x) { return "big" + x + this.a; } };
p([cm(big, 1), cm(big, 2), cm(big, 3)]);
var big2 = { a: 9, b: 2, c: 3, d: 4, e: 5, f: Math.abs }; p([cm(big2, -1), cm(big2, -2)]);
p([cm({ f: function (x) { return "small" + x; } }, 1), cm(Object.create(big), 4), cm(big, 5)]);
Number.prototype.f = function (x) { "use strict"; return typeof this + x; }; String.prototype.f = function (x) { return typeof this + x; };
p([cm(5, 1), cm("s", 2), cm(new Proxy(big, {}), 6), cm(big, 7)]);
p([t(function () { return cm(null, 1); }), t(function () { return cm(undefined, 1); }), t(function () { return cm({}, 1); }), t(function () { return cm({ f: 3 }, 1); })]);
delete Number.prototype.f; delete String.prototype.f;
function cm2(o, a) { return o.f(a); }
p([cm2(big2, -1), cm2(big2, -2), cm2(big2, -3)]); big2.f = function (x) { return "now-js" + x; }; p([cm2(big2, 1), cm2(big2, 2)]); big2.f = Math.abs; p(cm2(big2, -4));
big2.g = 1; p(cm2(big2, -5)); delete big2.f; p(t(function () { return cm2(big2, 1); })); big2.f = Math.floor; p(cm2(big2, 2.5));
// --- string methods: the method read on a primitive, the call
function cc(s, i) { return s.charCodeAt(i); }
var str = "Hello, wörld \u4e2d"; var a = []; for (var i = 0; i < str.length + 2; i++) a.push(cc(str, i)); p(a);
p([cc("x", 0), cc("", 0), cc("ab", 1.9), cc("ab", "1"), cc("ab", -1), cc("ab")]);
function up(s) { return s.toUpperCase() + s.slice(1, 3) + s.indexOf("l") + s.trim().length + s.concat("!", s); }
p([up("hello"), up(" lol "), up(""), up("\u00e9l")]);
p([cc(new String("obj"), 1), cc({ charCodeAt: function (i) { return "mine" + i; } }, 2), cc("back", 0)]);
p([t(function () { return cc(null, 0); }), t(function () { return cc(undefined, 0); }), t(function () { return cc(5, 0); }), t(function () { return cc(true, 0); }), cc("again", 1)]);
function cc2(s, i) { return s.charCodeAt(i); }
p([cc2("abc", 0), cc2("abc", 1), cc2("abc", 2)]);
var savedCC = String.prototype.charCodeAt;
String.prototype.charCodeAt = function (i) { "use strict"; return typeof this + ":" + i; }; p([cc2("abc", 0), cc2("abc", 1)]);
String.prototype.charCodeAt = function (i) { return typeof this + ":" + i; }; p(cc2("abc", 2));
String.prototype.charCodeAt = savedCC; p(cc2("abc", 0));
String.prototype.newMethod = function () { return 1; }; p(cc2("abc", 1)); delete String.prototype.newMethod; p(cc2("abc", 2));
Object.defineProperty(String.prototype, "charCodeAt", { get: function () { "use strict"; var self = this; return function (i) { return "g:" + typeof self + i; }; }, configurable: true }); p([cc2("abc", 0), cc2("abc", 1)]);
delete String.prototype.charCodeAt; p(t(function () { return cc2("abc", 0); }));
Object.prototype.charCodeAt = function (i) { return "objproto" + i; }; p([cc2("abc", 0), cc2("abc", 1)]); delete Object.prototype.charCodeAt;
String.prototype.charCodeAt = savedCC; p([cc2("abc", 0), cc2("abc", 1)]);
function inh(s) { return s.hasOwnProperty("length") + "/" + s.toString() + "/" + s.valueOf() + "/" + s.constructor.name; }
p([inh("abc"), inh("d"), inh("")]);
function ln(s) { return s.length.toString() + s.at(-1); } p([ln("abc"), ln("de"), ln([1, 2, "x"])]);
function sym(s) { var r = ""; for (var ch of s) r = ch + r; return r + s[Symbol.iterator]().next().value; } p([sym("abc"), sym("de")]);
// --- a native held in a variable: plain call sites
function ci(f, x, y) { return f(x, y); }
p([ci(Math.max, 1, 2), ci(Math.max, 3, 2), ci(Math.pow, 2, 10), ci(String, 12), ci(parseInt, "ff", 16), ci(isNaN, "x")]);
p([ci(function (x, y) { return "js" + x + y; }, 1, 2), ci(Math.max, 5, 6), ci(Math.max.bind(null, 100), 1, 2), ci(new Proxy(Math.min, {}), 4, 3)]);
p([t(function () { return ci(undefined, 1); }), t(function () { return ci({}, 1); }), t(function () { return ci(class Q { }, 1); }), t(function () { return ci(Symbol, 1).toString(); }), t(function () { return ci(Promise, 1); }), t(function () { return ci(Map); })]);
function loc() { var abs = Math.abs, fl = Math.floor, r = 0; for (var i = 0; i < 20; i++) r += abs(i - 10) + fl(i / 7); return r; } p([loc(), loc()]);
// `this` is undefined at a plain call of a native
var ots = Object.prototype.toString, hop = Object.prototype.hasOwnProperty, vo = Object.prototype.valueOf, tsn = Number.prototype.toString;
function noThis(f, x) { return f(x); }
p([noThis(ots), noThis(ots), t(function () { return noThis(hop, "x"); }), t(function () { return noThis(vo); }), t(function () { return noThis(tsn); }), t(function () { return noThis([].push, 1); }), noThis(ots)]);
// `this` as a method receiver: primitives stay primitives for natives
function ts(v) { return v.toString(); }
p([ts(5), ts(5.5), ts(true), ts("s"), ts([1, 2]), ts({}), ts(function () { }).length > 0, ts(Symbol("q")), ts(10n)]);
function tsr(v, r) { return v.toString(r); } p([tsr(255, 16), tsr(255, 2), t(function () { return tsr(255, 99); }), tsr(255, 36), t(function () { return tsr(null, 2); })]);
// --- one call site, natives and JS functions in turn
function alt(o, x) { return o.m(x); }
var hn = { m: Math.abs }, hj = { m: function (x) { return "j" + x; } }, hb = { m: Math.abs.bind(null) };
p([alt(hn, -1), alt(hn, -2), alt(hj, 3), alt(hn, -4), alt(hj, 5), alt(hb, -6), alt(hn, -7)]);
function alt2(o, x) { return o.m(x); }
p([alt2(hj, 1), alt2(hj, 2), alt2(hn, -3), alt2(hj, 4), alt2(hn, -5)]);
// --- results: dropped, to a local, folded `| 0`, a non-number through `| 0`, a throwing conversion
function dests(x) { Math.abs(x); var a = Math.abs(x); var b = Math.floor(x * 1.5) | 0; var c = Math.pow(2, 40) | 0; var d = "12".trim() | 0; var e = Object(x) | 0; var f = String(x).charCodeAt(0) | 0; return [a, b, c, d, e, f]; }
p([dests(-3), dests(7), dests(2.5)]);
function dthrow(o) { var r = Object(o) | 0; return r; }
p([dthrow(3), dthrow({ valueOf: function () { return 41.9; } }), t(function () { return dthrow({ valueOf: function () { throw new EvalError("conv"); } }); }), t(function () { return dthrow(Symbol()); }), dthrow("8")]);
// --- exceptions from natives at quickened sites, caught in the loop
function jp(s) { try { return JSON.parse(s).k; } catch (e) { return e.name; } }
p([jp('{"k":1}'), jp("{"), jp('{"k":2}'), jp(""), jp('{"k":3}')]);
function nf(n) { try { return n.toFixed(200); } catch (e) { return e.constructor.name + ":" + e.message; } } p([nf(1), nf(2)]);
function rep(s, n) { try { return s.repeat(n); } catch (e) { return e.message; } } p([rep("a", 2), rep("a", -1), rep("ab", 3), rep("a", Infinity)]);
// --- natives that call back into JS, nested, and throwing through
function each(a, f) { var r = []; a.forEach(function (x) { r.push(f(x)); }); return r; }
p([each([1, 2, 3], Math.sqrt), each([4], function (x) { return each([x, x], Math.abs); })]);
function rec(n) { return n == 0 ? 0 : [n].map(function (x) { return rec(x - 1) + 1; })[0]; } p([rec(1), rec(30), rec(5)]);
function thr(a) { try { return a.map(function (x) { if (x > 1) throw new RangeError("cb" + x); return x; }); } catch (e) { return e.message; } } p([thr([0, 1]), thr([1, 2]), thr([1]), thr([3])]);
function srt(a) { return a.sort(function (x, y) { return Math.abs(x) - Math.abs(y); }).join(); } p([srt([3, -1, 2, -5, 0]), srt([-2, 1])]);
function rpl(s) { return s.replace(/[a-c]/g, function (m) { return m.toUpperCase().charCodeAt(0); }); } p([rpl("abcd"), rpl("xaz")]);
// --- Function.prototype.call / apply / bind at sites the native call quickened first
function viaCall(f, o, x) { return f.call(o, x); } function viaApply(f, o, xs) { return f.apply(o, xs); }
function who(x) { return (this && this.n) + ":" + x; }
p([viaCall(who, { n: 1 }, 2), viaCall(who, { n: 3 }, 4), viaCall(Math.max, null, 5), viaCall(who, { n: 6 }, 7), viaApply(who, { n: 1 }, [2]), viaApply(who, { n: 3 }, [4]), viaApply(Math.max, null, [1, 9]), viaApply(who, { n: 5 }, [6])]);
function mc(x, y) { return Math.max.call(null, x, y) + Math.min.apply(null, [x, y]); } p([mc(1, 2), mc(3, 4), mc(5, 6)]);
// --- push: one value appended in the loop, other counts through the native
function pu(a, v) { a.push(v); a.push(v, v); a.push(); return a.push(v); } p([pu([], 1), pu([1], 2), pu([], 3)]);
function fill(n) { var a = []; for (var i = 0; i < n; i++) a.push(i); return a.length + ":" + a.indexOf(n - 1) + ":" + a.lastIndexOf(0) + ":" + a.includes(n) + ":" + a.join("").length; } p([fill(0), fill(3), fill(30)]);
// --- statics on constructors, JSON, Object, Array, Number, Reflect
function stat(o) { return [Array.isArray(o), Object.keys(o).length, JSON.stringify(o), Number.isInteger(o.length), Reflect.has(o, "length"), Object.getPrototypeOf(o) === Array.prototype, Array.from(o).length, Array.of(o).length, String.fromCharCode(65 + (o.length | 0))]; }
p([stat([1, 2]), stat({ a: 1 }), stat([]), stat("xy".split(""))]);
var isArr = Array.isArray; Array.isArray = function () { return "patched"; }; p(stat([1])[0]); Array.isArray = isArr; p(stat([1])[0]);
// --- Map / Set / Date / RegExp / typed array methods (prototype natives, receivers of other classes at the same site)
function gs(m, k) { return m.get(k); }
var mp = new Map([[1, "one"], ["k", "kv"]]), wm = new WeakMap(), key = {}; wm.set(key, "weak");
p([gs(mp, 1), gs(mp, "k"), String(gs(mp, 2)), gs(wm, key), gs({ get: function (k) { return "plain" + k; } }, 3), gs(mp, 1), t(function () { return gs(new Set(), 1); }), t(function () { return Map.prototype.get.call({}, 1); })]);
function has(s, v) { return s.has(v); } var st = new Set([1, "a"]); p([has(st, 1), has(st, 2), has(mp, "k"), has(st, "a")]);
function rx(r, s) { return r.test(s) + ":" + r.exec(s)[0].length; } p([rx(/a+/, "caat"), rx(/a+/, "a"), rx(/./, "zz")]);
function ta(a) { return a.subarray(1).length + a.indexOf(2) + a.fill(3)[0]; } p([ta(new Uint8Array([1, 2, 3])), ta(new Float64Array([2, 2]))]);
// --- natives inside generators and async functions, constructors untouched
function* gen(n) { for (var i = 0; i < n; i++) yield Math.abs(i - 2) + "x".charCodeAt(0); } p(Array.from(gen(5)));
function mk(n) { var m = new Map(); for (var i = 0; i < n; i++) m.set(i, new Date(i).getTime() + new Number(i).valueOf()); return m.size + ":" + m.get(n - 1); } p([mk(1), mk(4)]);
// --- stacks: a native in the middle, an error born in a callback under a quickened site, an error thrown by a native
function names(e) { return String(e.stack).split("\n").map(function (l) { return l.split("@")[0]; }).join(">"); }
function deep(k) { return [k].map(function inner(x) { return new Error("s" + x); })[0]; }
function outer(k) { return names(deep(k)); }
p([outer(1), outer(2), outer(3)]);
function badParse(k) { try { JSON.parse("{" + k); } catch (e) { return names(e); } } p([badParse(1), badParse(2), badParse(3)]);
function nullCall(k) { try { return k.toFixed(-1); } catch (e) { return names(e); } } p([nullCall(1), nullCall(2), nullCall(3)]);
function plainCallStack(k) { var f = [].reduce; try { return f(k); } catch (e) { return names(e); } } p([plainCallStack(1), plainCallStack(2), plainCallStack(3)]);
function strictTail(k) { "use strict"; return Math.abs(k); } function useTail(k) { return strictTail(k) + [k].map(function cb(x) { "use strict"; return names(new Error("t")); })[0]; } p([useTail(-1), useTail(-2), useTail(-3)]);
function strStack(s) { return s.replace("a", function r() { return names(new Error("r")); }); } p([strStack("a"), strStack("ba"), strStack("a")]);
out.join("|");
"""#

    static let expected = #"""
211|[2.5,7,0,"NaN","NaN",3,true,null]|["TypeError: Cannot convert a symbol to a number","TypeError: Conversion from 'BigInt' to 'number' is not allowed.","RangeError: vo",9]|["patched:-1","patched:-2"]|3|["getter:-4","getter:-5"]|TypeError: Math.abs is not a function. (In 'Math.abs(x)', 'Math.abs' is undefined)|[7,8]|TypeError: Math.abs is not a function. (In 'Math.abs(x)', 'Math.abs' is 5)|TypeError: Math.abs is not a function. (In 'Math.abs(x)', 'Math.abs' is undefined)|10|11|TypeError: Cannot call a class constructor A without |new||12|["other:-1","other:-2"]|13|TypeError: undefined is not an object (evaluating 'Math.abs')|TypeError: null is not an object (evaluating 'Math.abs')|14|15|16|18|["big11","big21","big31"]|[1,2]|["small1","big41","big51"]|["number1","object2","big61","big71"]|["TypeError: null is not an object (evaluating 'o.f')","TypeError: undefined is not an object (evaluating 'o.f')","TypeError: o.f is not a function. (In 'o.f(a)', 'o.f' is undefined)","TypeError: o.f is not a function. (In 'o.f(a)', 'o.f' is 3)"]|[1,2,3]|["now-js1","now-js2"]|4|5|TypeError: o.f is not a function. (In 'o.f(a)', 'o.f' is undefined)|2|[72,101,108,108,111,44,32,119,246,114,108,100,32,20013,null,null]|[120,null,98,98,null,97]|["HELLOel25hello!hello"," LOL lo13 lol ! lol ","-10!","ÉLl12él!él"]|[98,"mine2",98]|["TypeError: null is not an object (evaluating 's.charCodeAt')","TypeError: undefined is not an object (evaluating 's.charCodeAt')","TypeError: s.charCodeAt is not a function. (In 's.charCodeAt(i)', 's.charCodeAt' is undefined)","TypeError: s.charCodeAt is not a function. (In 's.charCodeAt(i)', 's.charCodeAt' is undefined)",103]|[97,98,99]|["string:0","string:1"]|object:2|97|98|99|["g:string0","g:string1"]|TypeError: s.charCodeAt is not a function. (In 's.charCodeAt(i)', 's.charCodeAt' is undefined)|["objproto0","objproto1"]|[97,98]|["true/abc/abc/String","true/d/d/String","true///String"]|["3c","2e","3x"]|["cbaa","edd"]|[2,3,1024,"12",255,true]|["js12",6,100,3]|["TypeError: f is not a function. (In 'f(x, y)', 'f' is undefined)","TypeError: f is not a function. (In 'f(x, y)', 'f' is an instance of Object)","TypeError: Cannot call a class constructor Q without |new|","Symbol(1)","TypeError: Cannot call a constructor Promise without |new|","TypeError: calling Map constructor without new is invalid"]|[119,119]|["[object Undefined]","[object Undefined]","TypeError: undefined is not an object (evaluating 'f(x)')","TypeError: undefined is not an object (evaluating 'f(x)')","TypeError: thisNumberValue called on incompatible undefined","TypeError: undefined is not an object (evaluating 'f(x)')","[object Undefined]"]|["5","5.5","true","s","1,2","[object Object]",true,"Symbol(q)","10"]|["ff","11111111","RangeError: toString() radix argument must be between 2 and 36","73","TypeError: null is not an object (evaluating 'v.toString')"]|[1,2,"j3",4,"j5",6,7]|["j1","j2",3,"j4",5]|[[3,-5,0,12,-3,45],[7,10,0,12,7,55],[2.5,3,0,12,2,50]]|[3,41,"EvalError: conv","TypeError: Cannot convert a symbol to a number",8]|[1,"SyntaxError",2,"SyntaxError",3]|["RangeError:toFixed() argument must be between 0 and 100","RangeError:toFixed() argument must be between 0 and 100"]|["aa","String.prototype.repeat argument must be greater than or equal to 0 and not be Infinity","ababab","String.prototype.repeat argument must be greater than or equal to 0 and not be Infinity"]|[[1,1.4142135623730951,1.7320508075688772],[[4,4]]]|[1,30,5]|[[0,1],"cb2",[1],"cb3"]|["0,-1,2,3,-5","1,-2"]|["656667d","x65z"]|["1:2","3:4",5,"6:7","1:2","3:4",9,"5:6"]|[3,7,11]|[4,5,4]|["0:-1:-1:false:0","3:2:0:false:3","30:29:0:false:50"]|[[true,2,"[1,2]",true,true,true,2,1,"C"],[false,1,"{\"a\":1}",false,false,false,0,1,"A"],[true,0,"[]",true,true,true,0,1,"A"],[true,2,"[\"x\",\"y\"]",true,true,true,2,1,"C"]]|patched|true|["one","kv","undefined","weak","plain3","one","TypeError: m.get is not a function. (In 'm.get(k)', 'm.get' is undefined)","TypeError: Map operation called on non-Map object"]|[true,false,true,true]|["true:2","true:1","true:1"]|[6,4]|[122,121,120,121,122]|["1:0","4:6"]|["inner>map>deep>outer>global code","inner>map>deep>outer>global code","inner>map>deep>outer>global code"]|["parse>badParse>global code","parse>badParse>global code","parse>badParse>global code"]|["toFixed>nullCall>global code","toFixed>nullCall>global code","toFixed>nullCall>global code"]|["reduce>plainCallStack>global code","reduce>plainCallStack>global code","reduce>plainCallStack>global code"]|["1cb>map>useTail>global code","2cb>map>useTail>global code","3cb>map>useTail>global code"]|["r>replace>strStack>global code","br>replace>strStack>global code","r>replace>strStack>global code"]
"""#
}
