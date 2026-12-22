// PerfForInTests — PERF-FORIN: the for-in-entries fast paths must answer exactly what the generic algorithms do:
// for-in over a shape's cached key list (iterator built on the null root directly), the VM's `o[key]` with a string
// key answered by justGetByValOp without justOp16 (own / inherited data properties; accessors, index and big-index
// strings, lazy members, primitives, proxies and throwing bases fall back to the generic [[Get]]), an Array's
// `length` answered by the frameless justGetFieldMiss entry (lengths past Int32.max, other receivers and other
// names go on to the slow half). Also the jsc rule the checked for-in step follows: a key listed at the start is
// visited only while it is still present AND enumerable. Expected values are JavaScriptCore's (system jsc,
// captured 2026-12-21).

import XCTest
@testable import Just

final class PerfForInTests: XCTestCase {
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

    /// The for-in iterator and the keyed reads leave nothing behind: same live-object count after a second run.
    func testNoLeak() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let body = "(function () { var t = 0; var o = { a: 1, b: 2, c: 3 }; for (var n = 0; n < 50; n++) { for (var k in o) t += o[k]; for (var k in o) { if (k == 'b') break; } var e = Object.entries(o); for (var j = 0; j < e.length; j++) t += e[j][1]; } return t; })()"
        let v0 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v0), "600"); ctx.release(v0)
        _ = rt.collectGarbage()
        let live = rt.stats.liveObjects
        let v1 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v1), "600"); ctx.release(v1)
        _ = rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live)
        rt.teardown()
    }

    static let source = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
function keysOf(o) { var r = []; for (var k in o) r.push(k); return r; }
function sumIn(o) { var r = []; for (var k in o) r.push(k + "=" + o[k]); return r; }
// for-in over cached shapes: order, repeat runs, values read by o[k]
var a = { b: 1, a: 2, 2: "x", 0: "y", c: 3 }; p(sumIn(a)); p(sumIn(a));
var objs = []; for (var i = 0; i < 4; i++) objs.push({ a: i, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10 });
var t = 0; for (var n = 0; n < 3; n++) for (var i = 0; i < objs.length; i++) { var o = objs[i]; for (var key in o) t += o[key]; } p(t);
// properties added / deleted / re-added / reconfigured during the loop
var d = { a: 1, b: 2, c: 3 }; var s = []; for (var k in d) { s.push(k); d["n" + k] = 1; } p(s); p(keysOf(d));
d = { a: 1, b: 2, c: 3, d: 4 }; s = []; for (var k in d) { s.push(k); delete d.c; } p(s);
d = { a: 1, b: 2, c: 3, d: 4 }; s = []; for (var k in d) { s.push(k); if (k == "a") { delete d.c; d.c = 9; } } p(s);
d = { a: 1, b: 2, c: 3 }; s = []; for (var k in d) { s.push(k); Object.defineProperty(d, "c", { enumerable: false }); } p(s);
d = { a: 1, b: 2, c: 3 }; s = []; for (var k in d) { s.push(k + d[k]); d.b = "w"; } p(s);
d = { a: 1, b: 2 }; s = []; for (var k in d) { s.push(k); for (var k2 in d) s.push("i" + k2); } p(s);
d = { a: 1, b: 2, c: 3 }; s = []; for (var k in d) { s.push(k); if (k == "b") break; } p(s);
// prototype chains: inherited enumerable keys, shadowing, a key gained by the prototype later, null prototype
var pr = Object.create({ inh: 1, sh: 2 }); pr.own = 3; Object.defineProperty(pr, "sh", { value: 0, enumerable: false }); p(sumIn(pr));
var base = {}; var der = Object.create(base); der.x = 1; der.y = 2; p(keysOf(der)); base.late = 5; p(sumIn(der)); delete base.late; p(keysOf(der));
Object.prototype.zz = 7; p(sumIn({ q: 1 })); delete Object.prototype.zz; p(sumIn({ q: 1 }));
var np = Object.create(null); np.k = 1; np.l = 2; p(sumIn(np));
function C() { this.m = 1; this.n = 2; } C.prototype.pm = function () {}; p(keysOf(new C()));
class K { constructor() { this.u = 1; } meth() {} } p(sumIn(new K()));
// other receivers
p(keysOf([5, 6, 7])); p(keysOf("ab")); p(keysOf(null)); p(keysOf(undefined)); p(keysOf(7)); p(keysOf(function f() {}));
var ar = [1, 2]; ar.extra = 3; p(sumIn(ar));
var px = new Proxy({ a: 1, b: 2 }, {}); p(sumIn(px));
var sy = { a: 1 }; sy[Symbol("q")] = 5; sy.b = 2; p(sumIn(sy));
var gt = { a: 1, get b() { return "g" + this.a; }, c: 3 }; p(sumIn(gt));
var big = {}; for (var i = 0; i < 40; i++) big["k" + i] = i; var bt = 0; for (var k in big) bt += big[k]; p(bt); delete big.k3; p(keysOf(big).length);
// o[key]: string keys on own / inherited / missing / accessor / index / length / big index / lazy members
var g2 = { own: 1, get acc() { return "A"; } }; var ch = Object.create(g2); ch.mine = 2;
var ks = ["own", "acc", "mine", "nope", "toString", "0", "length", "4294967294", "4294967295", "-0", "1.5"]; s = [];
for (var i = 0; i < ks.length; i++) { var v = ch[ks[i]]; s.push(typeof v == "function" ? "fn" : String(v)); } p(s);
var arr = [10, 20, 30]; arr.foo = "bar"; s = []; for (var i = 0; i < ks.length; i++) { var v = arr[ks[i]]; s.push(typeof v == "function" ? "fn" : String(v)); } s.push(arr["foo"], arr["1"]); p(s);
function fn(x, y) {} s = []; var fk = ["name", "length", "prototype", "call"]; for (var i = 0; i < fk.length; i++) s.push(typeof fn[fk[i]]); p(s);
var str = "hey"; s = []; var sk = ["length", "0", "5", "charAt"]; for (var i = 0; i < sk.length; i++) s.push(typeof str[sk[i]] + ":" + (typeof str[sk[i]] == "function" ? "" : str[sk[i]])); p(s);
var ta = new Uint8Array([1, 2, 3]); s = []; var tk = [0, 2, 3, -1, "1", "length", 1.5]; for (var i = 0; i < tk.length; i++) s.push(String(ta[tk[i]])); p(s);
var sym = Symbol("s"); var so = { [sym]: "sv", n: 1 }; var kk = [sym, "n", { toString() { return "n"; } }, 1.0, null, undefined, true];
s = []; for (var i = 0; i < kk.length; i++) s.push(String(so[kk[i]])); p(s);
try { null["x"]; } catch (e) { p(e.constructor.name + ": " + e.message); }
try { var und; var kx = "x"; und[kx]; } catch (e) { p(e.constructor.name + ": " + e.message); }
try { var und2; und2[{ toString() { p("never"); return "x"; } }]; } catch (e) { p(e.constructor.name); }
var pp = new Proxy({ a: 1 }, { get(t, k) { return "px:" + String(k); } }); var pk = "a"; p(pp[pk]);
var thr = { get boom() { throw new RangeError("rb"); } }; var bk = "boom"; try { thr[bk]; } catch (e) { p(e.constructor.name + ": " + e.message); }
var tmp; var tk2 = "v"; p(({ v: [1, 2] })[tk2]); p((function () { return { v: "last" }; })()[tk2]);
// Array length reads (counted loops): empty, grown, shrunk, past Int32.max, own extra props, subclass, arguments, typed
var L = []; s = [L.length]; L.push(1, 2, 3); s.push(L.length); L.pop(); s.push(L.length); L.length = 0; s.push(L.length); p(s);
var H = []; H.length = 2147483647; s = [H.length]; H.length = 2147483648; s.push(H.length); H.length = 4294967295; s.push(H.length, typeof H.length); p(s);
var c = 0; var W = [1, 2, 3, 4]; for (var i = 0; i < W.length; i++) { c += W[i]; if (i == 1) W.push(5); } p(c);
c = 0; W = [1, 2, 3, 4, 5, 6]; for (var i = 0; i < W.length; i++) { c += W[i]; W.length = 4; } p(c);
class MA extends Array {} var ma = new MA(); ma.push(1, 2); p(ma.length);
function al() { return arguments.length; } p(al(1, 2, 3));
function mix(x) { return x.length; } s = []; var mx = [[1, 2], "abc", { length: "L" }, new Uint8Array(5), function (a, b) {}, [], { }]; for (var i = 0; i < mx.length; i++) s.push(String(mix(mx[i]))); p(s);
var fz = Object.freeze([1, 2, 3]); p(fz.length); var lo = { length: 3 }; var c2 = 0; for (var i = 0; i < lo.length; i++) c2++; p(c2);
// a listed key is visited only while it is still there AND enumerable (jsc hasEnumerableProperty)
d = { a: 1, b: 2, c: 3 }; s = []; for (var k in d) { s.push(k); Object.defineProperty(d, "c", { enumerable: false }); } p(s);
pr = { c: 9 }; d = Object.create(pr); d.a = 1; d.b = 2; d.c = 3; s = []; for (var k in d) { s.push(k); delete d.c; } p(s);
pr = {}; Object.defineProperty(pr, "c", { value: 9, enumerable: false, configurable: true }); d = Object.create(pr); d.a = 1; d.b = 2; d.c = 3; s = []; for (var k in d) { s.push(k); delete d.c; } p(s);
pr = { x: 1, y: 2 }; d = Object.create(pr); d.a = 1; s = []; for (var k in d) { s.push(k); Object.defineProperty(pr, "y", { enumerable: false }); } p(s);
pr = { x: 1, y: 2 }; d = Object.create(pr); d.a = 1; s = []; for (var k in d) { s.push(k); delete pr.y; } p(s);
pr = { x: 1, y: 2 }; d = Object.create(pr); d.a = 1; s = []; for (var k in d) { s.push(k); Object.defineProperty(d, "y", { value: 1, enumerable: false, configurable: true }); } p(s);
d = [1, 2, 3, 4]; s = []; for (var k in d) { s.push(k); d.length = 2; } p(s);
d = [1, 2, 3, 4]; s = []; for (var k in d) { s.push(k); delete d[2]; } p(s);
d = { a: 1, b: 2, c: 3 }; s = []; for (var k in d) { s.push(k); Object.defineProperty(d, "c", { get() { return 1; }, enumerable: true }); } p(s);
d = { a: 1, b: 2 }; Object.defineProperty(d, "h", { value: 1, enumerable: false, configurable: true }); s = []; for (var k in d) { s.push(k); Object.defineProperty(d, "h", { enumerable: true }); } p(s);
d = new String("ab"); d.x = 1; s = []; for (var k in d) { s.push(k); Object.defineProperty(d, "x", { enumerable: false }); } p(s);
pr = { x: 1, y: 2 }; d = Object.create(pr); d.a = 1; s = []; for (var k in d) { s.push(k); Object.setPrototypeOf(d, { x: 5 }); } p(s);
d = { a: 1, b: 2, c: 3 }; s = []; for (var k in d) { s.push(k); Object.freeze(d); } p(s);
d = {}; for (var i = 0; i < 30; i++) d["k" + i] = i; delete d.k5; s = []; for (var k in d) { s.push(k); Object.defineProperty(d, "k9", { enumerable: false }); delete d.k7; } p(s);
out.join("|");
"""#

    static let expected = #"""
["0=y","2=x","b=1","a=2","c=3"]|["0=y","2=x","b=1","a=2","c=3"]|666|["a","b","c"]|["a","b","c","na","nb","nc"]|["a","b","d"]|["a","b","c","d"]|["a","b"]|["a1","bw","c3"]|["a","ia","ib","b","ia","ib"]|["a","b"]|["own=3","inh=1"]|["x","y"]|["x=1","y=2","late=5"]|["x","y"]|["q=1","zz=7"]|["q=1"]|["k=1","l=2"]|["m","n","pm"]|["u=1"]|["0","1","2"]|["0","1"]|[]|[]|[]|[]|["0=1","1=2","extra=3"]|["a=1","b=2"]|["a=1","b=2"]|["a=1","b=g1","c=3"]|780|39|["1","A","2","undefined","fn","undefined","undefined","undefined","undefined","undefined","undefined"]|["undefined","undefined","undefined","undefined","fn","10","3","undefined","undefined","undefined","undefined","bar",20]|["string","number","object","function"]|["number:3","string:h","undefined:undefined","function:"]|["1","3","undefined","undefined","2","3","undefined"]|["sv","1","1","undefined","undefined","undefined","undefined"]|TypeError: null is not an object (evaluating 'null["x"]')|TypeError: undefined is not an object (evaluating 'und[kx]')|TypeError|px:a|RangeError: rb|[1,2]|last|[0,3,2,0]|[2147483647,2147483648,4294967295,"number"]|15|10|2|3|["2","3","L","5","2","0","undefined"]|3|3|["a","b"]|["a","b","c"]|["a","b"]|["a","x"]|["a","x"]|["a","x"]|["0","1"]|["0","1","3"]|["a","b","c"]|["a","b"]|["0","1"]|["a","x"]|["a","b","c"]|["k0","k1","k2","k3","k4","k6","k8","k10","k11","k12","k13","k14","k15","k16","k17","k18","k19","k20","k21","k22","k23","k24","k25","k26","k27","k28","k29"]
"""#
}
