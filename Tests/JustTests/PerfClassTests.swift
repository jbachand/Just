// PerfClassTests — PERF-INSTANCEOF / PERF-CLASS: the class-hierarchy fast paths must answer exactly what the generic
// algorithms do. `instanceof` answered from the site's two caches (a function target whose @@hasInstance is still
// Function.prototype's and whose `prototype` is a data property; every other target, a proxy on the value's chain,
// and each of those changing after the site is warm, go to the full operator). Methods two or more prototypes up
// (the deep read in the frameless miss entry), `super.name` reads through the site cache, `this` and the return
// rule of derived constructors, a write site shared by several receiver shapes (the polymorphic own-slot store
// ahead of the miss), and getters / setters inherited through one to three prototypes (here as
// behaviour checks; PERF-ACCESSOR caches the getters, see PerfAccessorTests): each with its guards failing after warm-up (redefinition, shadowing,
// re-parenting, proxies, dictionary prototypes, read-only / frozen / accessor receivers, values to release).
// Expected values are JavaScriptCore's (system jsc, captured 2026-12-21).

import XCTest
@testable import Just

final class PerfClassTests: XCTestCase {
    private func check(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        let got = (result ?? "").components(separatedBy: "~~")
        let want = expected.components(separatedBy: "~~")
        XCTAssertEqual(got.count, want.count, file: file, line: line)
        for (i, (g, w)) in zip(got, want).enumerated() where g != w { XCTFail("case \(i): got \(g), want \(w)", file: file, line: line) }
    }

    func testInstanceofMatchesJsc() { check(Self.instanceofSource, Self.instanceofExpected) }
    func testClassPathsMatchJsc() { check(Self.classSource, Self.classExpected) }

    func testPassesOff() {
        for (source, expected) in [(Self.instanceofSource, Self.instanceofExpected), (Self.classSource, Self.classExpected)] {
            for (name, passes) in JustPassesOff.configs {
                let rt = JustRuntime(options: JustPassesOff.options(passes))
                JustPassesOff.assertTookEffect(rt.heap, passes, name)
                let ctx = rt.newContext()
                let v = ctx.eval(source: source, filename: "t.js")
                XCTAssertFalse(v.isException, name)
                XCTAssertEqual(ctx.string(of: v), expected, name)
                ctx.release(v)
                rt.teardown()
            }
        }
    }

    /// The fast paths leave nothing behind: same live-object count after a second run.
    func testNoLeak() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let body = """
        (function () {
          class S { constructor(x) { this.x = x; this.o = {}; } get g() { return this.x; } m() { return 1; } bump() { this.x += 1; this.o = { n: this.x }; return this; } }
          class R extends S { constructor(x) { super(x); this.w = 1; } m() { return super.m() + 1; } }
          class Q extends R { constructor(x) { super(x); } m() { return super.m() + 1; } }
          var t = 0, xs = [];
          for (var i = 0; i < 30; i++) xs.push(i % 3 == 0 ? new S(i) : i % 3 == 1 ? new R(i) : new Q(i));
          for (var n = 0; n < 20; n++) for (var i = 0; i < xs.length; i++) { var s = xs[i]; t += s.g + s.m() + s.bump().x; if (s instanceof Q) t++; if (s instanceof R) t++; if (1 instanceof S) t--; }
          return t;
        })()
        """
        let v0 = ctx.eval(source: body, filename: "w.js"); let first = ctx.string(of: v0); ctx.release(v0)
        XCTAssertEqual(first, "31200")
        _ = rt.collectGarbage()
        let live = rt.stats.liveObjects
        let v1 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v1), first); ctx.release(v1)
        _ = rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live)
        rt.teardown()
    }

    static let instanceofSource = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
function io(v, T) { return v instanceof T; }                       // one shared site: goes megamorphic
function tri(v, T) { try { return v instanceof T; } catch (e) { return e.constructor.name + ":" + e.message; } }
// plain hierarchy, depth 1..3, warm and repeated
class A { } class B extends A { } class C extends B { }
function site1(v) { return [v instanceof A, v instanceof B, v instanceof C]; }
var xs = [new A, new B, new C, {}, Object.create(null), 1, "s", null, undefined, Symbol.iterator, function () { }, []];
for (var n = 0; n < 3; n++) { var r = []; for (var i = 0; i < xs.length; i++) r.push(site1(xs[i]).map(Number).join("")); p(r); }
// functions, natives, arrows, bound functions, callable proxies, non-callables
function F() { } var f = new F;
function s2(v, T) { return tri(v, T); }
p([s2(f, F), s2(f, Object), s2([], Array), s2([], Object), s2(new Error("x"), Error), s2(new TypeError("x"), Error), s2(F, Function), s2(1, Number), s2(new Number(1), Number)]);
var BF = F.bind(null); p([s2(f, BF), s2({}, BF), s2(1, BF)]);
var arrow = () => 1; p([s2(f, arrow), s2(1, arrow)]);
p([s2(f, {}), s2(f, null), s2(f, 1), s2(f, undefined), s2(1, {})]);
var log = [];
var PF = new Proxy(F, { get: function (t, k, r) { log.push(typeof k === "symbol" ? k.description : k); return Reflect.get(t, k, r); } });
p([s2(f, PF), s2(1, PF)]); p(log);
// a proxy on the value's chain: getPrototypeOf traps run, in order
log = [];
var px = new Proxy(f, { getPrototypeOf: function (t) { log.push("gpo"); return Object.getPrototypeOf(t); } });
var below = Object.create(px);
function s3(v) { return v instanceof F; }
p([s3(f), s3(px), s3(below), s3(f)]); p(log);
// the prototype property replaced, made an accessor, made a non-object, after the site is warm
function G() { } var g = new G;
function s4(v) { return tri(v, G); }
p([s4(g), s4(g)]);
var oldProto = G.prototype; G.prototype = { marker: 1 };
p([s4(g), s4(new G), s4(Object.create(oldProto))]);
G.prototype = 5; p([s4(g), s4(1)]);
G.prototype = oldProto; p([s4(g)]);
log = [];
function H() { } var hh = new H; function s5(v) { return tri(v, H); }
p([s5(hh), s5(hh)]);
var hp = H.prototype; Object.defineProperty(H, "prototype", { value: hp, writable: false });
p([s5(hh)]);
class K { } var kk = new K; function s6(v) { return tri(v, K); }
p([s6(kk), s6(kk)]);
// Symbol.hasInstance: own static, inherited static, on Function.prototype's chain, getter, null, non-callable
class S1 { static [Symbol.hasInstance](v) { log.push("S1"); return v === 7; } }
class S2 extends S1 { }
function s7(v, T) { return tri(v, T); }
p([s7(7, S1), s7(new S1, S1), s7(7, S2), s7(new S2, S2)]); p(log); log = [];
p([s6(kk)]);
Object.defineProperty(K, Symbol.hasInstance, { value: function (v) { log.push("K"); return "yes"; }, configurable: true });
p([s6(kk), s6(1)]); p(log); log = [];
Object.defineProperty(K, Symbol.hasInstance, { get: function () { log.push("get"); return undefined; }, configurable: true });
p([s6(kk), s6(1)]); p(log); log = [];
Object.defineProperty(K, Symbol.hasInstance, { value: null, configurable: true }); p([s6(kk), s6(1)]);
Object.defineProperty(K, Symbol.hasInstance, { value: 3, configurable: true }); p([s6(kk)]);
delete K[Symbol.hasInstance]; p([s6(kk), s6({})]);
// a class in the middle gains a static @@hasInstance after the site cached the deep lookup
class M1 { } class M2 extends M1 { } class M3 extends M2 { } var m3 = new M3;
function s8(v) { return tri(v, M3); }
p([s8(m3), s8(m3), s8({})]);
Object.defineProperty(M2, Symbol.hasInstance, { value: function (v) { log.push("M2"); return false; }, configurable: true });
p([s8(m3), s8({})]); p(log); log = [];
delete M2[Symbol.hasInstance]; p([s8(m3)]);
// the constructor's own [[Prototype]] changed (Object.setPrototypeOf) to something with / without @@hasInstance
Object.setPrototypeOf(M3, { [Symbol.hasInstance]: function (v) { log.push("obj"); return 1; } });
p([s8(m3), s8(0)]); p(log); log = [];
Object.setPrototypeOf(M3, null); p([s8(m3), s8(0)]);
Object.setPrototypeOf(M3, M2); p([s8(m3), s8(0)]);
// the instance's prototype changed
function N() { } var nn = new N; function s9(v) { return v instanceof N; }
p([s9(nn), s9(nn)]); Object.setPrototypeOf(nn, null); p([s9(nn)]); Object.setPrototypeOf(nn, N.prototype); p([s9(nn)]);
Object.setPrototypeOf(nn, Object.create(Object.create(N.prototype))); p([s9(nn)]);
// Function.prototype[@@hasInstance] itself: direct calls, a deleted / replaced one is impossible (non-configurable, non-writable)
var d = Object.getOwnPropertyDescriptor(Function.prototype, Symbol.hasInstance);
p([d.writable, d.enumerable, d.configurable, Function.prototype[Symbol.hasInstance].call(N, nn), Function.prototype[Symbol.hasInstance].call({}, nn)]);
// megamorphic shared site: more than five constructors
var Cs = []; for (var i = 0; i < 9; i++) Cs.push(new Function("return function C" + i + "() {}")());
var r = []; for (var n = 0; n < 2; n++) for (var i = 0; i < 9; i++) r.push(+io(new Cs[i], Cs[i]) + "" + +io(new Cs[(i + 1) % 9], Cs[i]) + +io({}, Cs[i]));
p(r);
// dictionary-shaped constructor (many statics), deleted statics
function D() { } for (var i = 0; i < 300; i++) D["k" + i] = i; var dd = new D;
function s10(v) { return v instanceof D; }
p([s10(dd), s10(dd), s10({})]); for (var i = 0; i < 300; i += 2) delete D["k" + i]; p([s10(dd), s10({})]);
// generators / async functions / methods as targets
function* gen() { } var gi = gen(); async function af() { } var meth = { m() { } }.m;
p([tri(gi, gen), tri({}, gen), tri({}, af), tri({}, meth), tri(1, af)]);
// the `prototype` getter of a target is observable once per evaluation
var PT = function () { }; var count = 0; var realP = PT.prototype;
var bound = PT.bind(null);
var cls = class { static get [Symbol.hasInstance]() { count++; return undefined; } };
p([tri(new PT, PT), tri({}, cls), count]);
out.join("~~")
"""#
    static let instanceofExpected = #"""
["100","110","111","000","000","000","000","000","000","000","000","000"]~~["100","110","111","000","000","000","000","000","000","000","000","000"]~~["100","110","111","000","000","000","000","000","000","000","000","000"]~~[true,true,true,true,true,true,true,false,true]~~[true,false,false]~~["TypeError:instanceof called on an object with an invalid prototype property.",false]~~["TypeError:T is not a function. (evaluating 'v instanceof T')","TypeError:Right hand side of instanceof is not an object","TypeError:Right hand side of instanceof is not an object","TypeError:Right hand side of instanceof is not an object","TypeError:T is not a function. (evaluating 'v instanceof T')"]~~[true,false]~~["Symbol.hasInstance","prototype","Symbol.hasInstance"]~~[true,true,true,true]~~["gpo","gpo"]~~[true,true]~~[false,true,false]~~["TypeError:instanceof called on an object with an invalid prototype property.",false]~~[true]~~[true,true]~~[true]~~[true,true]~~[true,false,true,false]~~["S1","S1","S1","S1"]~~[true]~~[true,true]~~["K","K"]~~[true,false]~~["get","get"]~~[true,false]~~["TypeError:T[Symbol.hasInstance] is not a function, undefined, or null. (evaluating 'v instanceof T')"]~~[true,false]~~[true,true,false]~~[false,false]~~["M2","M2"]~~[true]~~[true,true]~~["obj","obj"]~~[true,false]~~[true,false]~~[true,true]~~[false]~~[true]~~[true]~~[false,false,false,true,false]~~["100","100","100","100","100","100","100","100","100","100","100","100","100","100","100","100","100","100"]~~[true,true,false]~~[true,false]~~[true,false,"TypeError:instanceof called on an object with an invalid prototype property.","TypeError:instanceof called on an object with an invalid prototype property.",false]~~[true,false,1]
"""#
    static let classSource = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
function tri(f) { try { return f(); } catch (e) { return e.constructor.name + ":" + e.message; } }
var log = [];
// ---- a getter inherited through 1, 2, 3 prototypes, one shared read site
class A { constructor(x) { this.x = x; } get g() { return this.x * 2; } m() { return "A.m" + this.x; } }
class B extends A { constructor(x) { super(x); this.y = 1; } }
class C extends B { constructor(x) { super(x); this.z = 2; } }
class D extends C { }
function rg(o) { return o.g; }
function rm(o) { return o.m(); }
var os = [new A(1), new B(2), new C(3), new D(4)];
function all(f) { var r = []; for (var n = 0; n < 2; n++) for (var i = 0; i < os.length; i++) r.push(tri(function () { return f(os[i]); })); return r; }
p(all(rg)); p(all(rm));
// the getter redefined on the holder (same shape: value kept in the cell), then as a data property, then deleted
Object.defineProperty(A.prototype, "g", { get: function () { return "g2:" + this.x; }, configurable: true }); p(all(rg));
Object.defineProperty(A.prototype, "g", { value: "data", configurable: true }); p(all(rg));
delete A.prototype.g; p(all(rg));
Object.defineProperty(A.prototype, "g", { get: function () { return "g3:" + this.x; }, configurable: true }); p(all(rg));
// a prototype in between shadows it (data, then getter), then stops
B.prototype.g = "B.g"; p(all(rg));
delete B.prototype.g; p(all(rg));
Object.defineProperty(C.prototype, "g", { get: function () { return "C.g:" + this.x; }, configurable: true }); p(all(rg));
delete C.prototype.g; p(all(rg));
// an instance shadows it
os[2].g = "own"; p(all(rg)); delete os[2].g; p(all(rg));
// the chain is cut / re-linked
Object.setPrototypeOf(C.prototype, A.prototype); p(all(rg)); p(all(rm));
Object.setPrototypeOf(C.prototype, null); p(all(rg)); p(all(rm));
Object.setPrototypeOf(C.prototype, B.prototype); p(all(rg)); p(all(rm));
// a proxy in the chain observes every lookup
var seen = [];
var mid = new Proxy(B.prototype, { get: function (t, k, r) { seen.push(String(k)); return Reflect.get(t, k, r); } });
Object.setPrototypeOf(C.prototype, mid); p(all(rg)); p(seen.length); seen = [];
Object.setPrototypeOf(C.prototype, B.prototype); p(all(rg)); p(seen.length);
// a getter that throws, and one that changes the chain while running
Object.defineProperty(A.prototype, "g", { get: function () { throw new RangeError("boom" + this.x); }, configurable: true }); p(all(rg));
Object.defineProperty(A.prototype, "g", { get: function () { B.prototype.g = "late"; return "first"; }, configurable: true });
p([rg(os[3]), rg(os[3]), rg(os[0])]); delete B.prototype.g;
Object.defineProperty(A.prototype, "g", { get: function () { return this.x; }, set: function (v) { log.push("set" + v); }, configurable: true });
// setters through the chain (strict and sloppy), getter-only
function ws(o, v) { o.g = v; return o.x; }
function wss(o, v) { "use strict"; o.g = v; return o.x; }
p([ws(os[0], 1), ws(os[1], 2), ws(os[2], 3), ws(os[3], 4), wss(os[3], 5), wss(os[2], 6)]); p(log); log = [];
Object.defineProperty(A.prototype, "g", { get: function () { return 9; }, configurable: true });
p([tri(function () { return ws(os[3], 1); }), tri(function () { return wss(os[3], 1); }), tri(function () { return wss(os[0], 1); })]);
// a dictionary-shaped prototype in the middle
class E1 { get q() { return "q" + this.k; } } class E2 extends E1 { } class E3 extends E2 { constructor() { super(); this.k = 7; } }
for (var i = 0; i < 300; i++) E2.prototype["p" + i] = i;
var e3 = new E3; function rq(o) { return o.q; } p([rq(e3), rq(e3)]); E2.prototype.q = "dict"; p([rq(e3)]); delete E2.prototype.q; p([rq(e3)]);
// ---- methods two or more prototypes up: replaced, shadowed
A.prototype.m = function () { return "A.m2"; }; p(all(rm));
C.prototype.m = function () { return "C.m"; }; p(all(rm)); delete C.prototype.m; p(all(rm));
// ---- super: data method, getter, changed after warm, home object re-parented, object literals, statics
class P { m() { return "P.m"; } get v() { return "P.v:" + this.id; } static s() { return "P.s"; } }
class Q extends P { constructor(id) { super(); this.id = id; } m() { return "Q>" + super.m(); } get v() { return "Q>" + super.v; } static s() { return "Q>" + super.s(); } n() { return super.nope; } k(key) { return super[key](); } }
class R extends Q { m() { return "R>" + super.m(); } }
var q = new Q(1), r = new R(2);
function sm(o) { return o.m() + "|" + o.v + "|" + o.n() + "|" + o.k("m"); }
p([sm(q), sm(r), sm(q), Q.s(), Q.s()]);
P.prototype.m = function () { return "P.m2"; }; p([sm(q), sm(r)]);
Object.defineProperty(P.prototype, "m", { get: function () { log.push("getm"); return function () { return "P.m3:" + this.id; }; }, configurable: true });
p([sm(q), sm(r)]); p(log); log = [];
Object.defineProperty(P.prototype, "m", { value: function () { return "P.m4"; }, configurable: true, writable: true });
var Other = { m: function () { return "Other.m:" + this.id; }, v: "Other.v" };
Object.setPrototypeOf(Q.prototype, Other); p([sm(q), sm(r)]);
Object.setPrototypeOf(Q.prototype, null); p([tri(function () { return q.m(); }).slice(0, 30), tri(function () { return q.n(); }).slice(0, 30)]);
var sp = [];
Object.setPrototypeOf(Q.prototype, new Proxy(P.prototype, { get: function (t, k, rc) { sp.push(String(k) + (rc === q)); return Reflect.get(t, k, rc); } }));
p([q.m(), q.v, q.m()]); p(sp);
Object.setPrototypeOf(Q.prototype, P.prototype); p([sm(q), sm(r)]);
P.prototype.nope = 5; p([q.n(), r.n()]); delete P.prototype.nope; p([q.n()]);
var base = { hi: function () { return "base.hi"; }, w: 1 };
var lit = { __proto__: base, hi() { return "lit>" + super.hi() + super.w; } };
p([lit.hi(), lit.hi()]); base.hi = function () { return "base.hi2"; }; base.w = 2; p([lit.hi()]);
Object.setPrototypeOf(lit, { hi: function () { return "new.hi"; }, w: 3 }); p([lit.hi()]);
var borrowed = lit.hi; p([borrowed.call({ any: 1 })]);
// ---- this in derived constructors, the return rule
class T0 { constructor() { this.a = 1; } }
class T1 extends T0 { constructor(mode) { if (mode == 1) { this.b = 1; } super(); this.b = 2; if (mode == 2) return { alt: 1 }; if (mode == 3) return 5; if (mode == 4) return undefined; if (mode == 5) super(); } }
class T2 extends T0 { constructor(mode) { if (mode == 1) return; if (mode == 2) return { o: 1 }; if (mode == 3) return 1; super(); var f = () => this.a; this.viaArrow = f(); } }
p([0, 1, 2, 3, 4, 5].map(function (m) { return tri(function () { return JSON.stringify(new T1(m)); }); }));
p([0, 1, 2, 3].map(function (m) { return tri(function () { return JSON.stringify(new T2(m)); }); }));
p([0, 2, 4].map(function (m) { return tri(function () { return JSON.stringify(new T1(m)); }); }));
// ---- one write site, several receiver shapes
class W0 { constructor(v) { this.v = v; } bump(d) { this.v += d; return this; } put(x) { this.v = x; return this; } }
class W1 extends W0 { constructor(v) { super(v); this.e = 1; } }
class W2 extends W1 { constructor(v) { super(v); this.f = 2; } }
class W3 extends W0 { }
var ws0 = [new W0(1), new W1(2), new W2(3), new W3(4), new W0(1.5)];
function bumpAll() { var r = []; for (var n = 0; n < 2; n++) for (var i = 0; i < ws0.length; i++) r.push(tri(function () { return ws0[i].bump(1).v; })); return r; }
function putAll(x) { var r = []; for (var i = 0; i < ws0.length; i++) r.push(tri(function () { return ws0[i].put(x).v; })); return r; }
p(bumpAll()); p(putAll("s")); p(putAll({ k: 1 })); p(putAll(3)); p(bumpAll());
Object.defineProperty(ws0[1], "v", { writable: false }); p(bumpAll()); p(putAll(0));
Object.freeze(ws0[2]); p(bumpAll());
Object.defineProperty(ws0[3], "v", { get: function () { return 100; }, set: function (x) { log.push("w3=" + x); }, configurable: true }); p(bumpAll()); p(log); log = [];
var held = { tag: "held" }; ws0[0].put(held); ws0[4].put(held); ws0[0].put(1); p([held.tag, ws0[4].v === held]); ws0[4].put(2); p(bumpAll());
function sloppyPut(o, x) { o.v = x; return o.v; } p([sloppyPut(ws0[1], 9), sloppyPut(ws0[2], 9), sloppyPut(ws0[0], 9), sloppyPut(ws0[4], 9)]);
out.join("~~")
"""#
    static let classExpected = #"""
[2,4,6,8,2,4,6,8]~~["A.m1","A.m2","A.m3","A.m4","A.m1","A.m2","A.m3","A.m4"]~~["g2:1","g2:2","g2:3","g2:4","g2:1","g2:2","g2:3","g2:4"]~~["data","data","data","data","data","data","data","data"]~~[null,null,null,null,null,null,null,null]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["g3:1","g3:2","C.g:3","C.g:4","g3:1","g3:2","C.g:3","C.g:4"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["A.m1","A.m2","A.m3","A.m4","A.m1","A.m2","A.m3","A.m4"]~~["g3:1","g3:2",null,null,"g3:1","g3:2",null,null]~~["A.m1","A.m2","TypeError:o.m is not a function. (In 'o.m()', 'o.m' is undefined)","TypeError:o.m is not a function. (In 'o.m()', 'o.m' is undefined)","A.m1","A.m2","TypeError:o.m is not a function. (In 'o.m()', 'o.m' is undefined)","TypeError:o.m is not a function. (In 'o.m()', 'o.m' is undefined)"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~["A.m1","A.m2","A.m3","A.m4","A.m1","A.m2","A.m3","A.m4"]~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~4~~["g3:1","g3:2","g3:3","g3:4","g3:1","g3:2","g3:3","g3:4"]~~0~~["RangeError:boom1","RangeError:boom2","RangeError:boom3","RangeError:boom4","RangeError:boom1","RangeError:boom2","RangeError:boom3","RangeError:boom4"]~~["first","first","first"]~~[1,2,3,4,4,3]~~["set1","set2","set3","set4","set5","set6"]~~[4,4,1]~~["q7","q7"]~~["q7"]~~["q7"]~~["A.m2","A.m2","A.m2","A.m2","A.m2","A.m2","A.m2","A.m2"]~~["A.m2","A.m2","C.m","C.m","A.m2","A.m2","C.m","C.m"]~~["A.m2","A.m2","A.m2","A.m2","A.m2","A.m2","A.m2","A.m2"]~~["Q>P.m|Q>P.v:1|undefined|P.m","R>Q>P.m|Q>P.v:2|undefined|P.m","Q>P.m|Q>P.v:1|undefined|P.m","Q>P.s","Q>P.s"]~~["Q>P.m2|Q>P.v:1|undefined|P.m2","R>Q>P.m2|Q>P.v:2|undefined|P.m2"]~~["Q>P.m3:1|Q>P.v:1|undefined|P.m3:1","R>Q>P.m3:2|Q>P.v:2|undefined|P.m3:2"]~~["set1","set1","set1","getm","getm","getm","getm"]~~["Q>Other.m:1|Q>Other.v|undefined|Other.m:1","R>Q>Other.m:2|Q>Other.v|undefined|Other.m:2"]~~["TypeError:null is not an objec","TypeError:null is not an objec"]~~["Q>P.m4","Q>P.v:1","Q>P.m4"]~~["mtrue","vtrue","mtrue"]~~["Q>P.m4|Q>P.v:1|undefined|P.m4","R>Q>P.m4|Q>P.v:2|undefined|P.m4"]~~[5,5]~~[null]~~["lit>base.hi1","lit>base.hi1"]~~["lit>base.hi22"]~~["lit>new.hi3"]~~["lit>new.hi3"]~~["{\"a\":1,\"b\":2}","ReferenceError:'super()' must be called in derived constructor before accessing |this| or returning non-object.","{\"alt\":1}","TypeError:Cannot return a non-object type in the constructor of a derived class T1.","{\"a\":1,\"b\":2}","ReferenceError:'super()' can't be called more than once in a constructor."]~~["{\"a\":1,\"viaArrow\":1}","ReferenceError:'super()' must be called in derived constructor before accessing |this| or returning non-object.","{\"o\":1}","TypeError:Cannot return a non-object type in the constructor of a derived class T2."]~~["{\"a\":1,\"b\":2}","{\"alt\":1}","{\"a\":1,\"b\":2}"]~~[2,3,4,5,2.5,3,4,5,6,3.5]~~["s","s","s","s","s"]~~[{"k":1},{"k":1},{"k":1},{"k":1},{"k":1}]~~[3,3,3,3,3]~~[4,4,4,4,4,5,5,5,5,5]~~[6,"TypeError:Attempted to assign to readonly property.",6,6,6,7,"TypeError:Attempted to assign to readonly property.",7,7,7]~~[0,"TypeError:Attempted to assign to readonly property.",0,0,0]~~[1,"TypeError:Attempted to assign to readonly property.","TypeError:Attempted to assign to readonly property.",1,1,2,"TypeError:Attempted to assign to readonly property.","TypeError:Attempted to assign to readonly property.",2,2]~~[3,"TypeError:Attempted to assign to readonly property.","TypeError:Attempted to assign to readonly property.",100,3,4,"TypeError:Attempted to assign to readonly property.","TypeError:Attempted to assign to readonly property.",100,4]~~["w3=101","w3=101"]~~["held",true]~~[2,"TypeError:Attempted to assign to readonly property.","TypeError:Attempted to assign to readonly property.",100,3,3,"TypeError:Attempted to assign to readonly property.","TypeError:Attempted to assign to readonly property.",100,4]~~[5,0,9,9]
"""#
}
