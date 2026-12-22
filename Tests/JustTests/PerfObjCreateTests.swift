// PerfObjCreateTests — PERF-OBJCREATE: the object-assign-create fast paths must answer exactly what the generic
// algorithms do. Object.assign: a plain source read in shape order, keys the target has stored in place, keys it
// lacks added without a prototype walk while the remembered "no key of this shape is on the prototype" answer holds
// (a setter / read-only property / shadowed key that appears on Object.prototype or on an Object.create prototype
// later, two-level and Array prototypes, own accessors, read-only / sealed / frozen / non-extensible targets,
// getter and Proxy sources and targets, `__proto__` as an own key, index and symbol keys all take the generic
// steps, in the same observable order). Object.create: the root shape answered last (alternating prototypes, null,
// a prototype freed by the collector whose record is reused). Property sites that meet new shapes on every call
// (a prototype made per call): entries of dead shapes are reused, live ones kept, accessor entries untouched.
// Expected values are JavaScriptCore's (system jsc, captured 2026-12-21).

import XCTest
@testable import Just

final class PerfObjCreateTests: XCTestCase {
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

    /// The root shape remembered by justRootShape is dropped when the collector retires it: a new prototype that
    /// reuses the dead prototype's record must get its own root (its objects see ITS properties).
    func testRootShapeAfterCollection() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        ctx.registerNativeFunction("gc", length: 0) { c, _, _ in c.runtime.collectGarbage(); return .undefined }
        let v = ctx.eval(source: """
            var bad = [];
            for (var i = 0; i < 40; i++) {
              (function () {
                var n = Object.create(null); if (Object.getPrototypeOf(n) !== null || ("tag" in n)) bad.push("n" + i);
                var p = { tag: i }; var o = Object.create(p); var o2 = Object.create(p);     // the root asked for last
                if (o.tag !== i || o2.tag !== i) bad.push(i);
              })();
              gc();
              // several new prototypes: one of them takes the record the collector just freed
              (function () { var keep = []; for (var j = 0; j < 12; j++) { var q = { other: i }; var r = Object.create(q); keep.push(q, r); if (r.other !== i || ("tag" in r) || Object.getPrototypeOf(r) !== q) bad.push("q" + i + "." + j); } })();
              if (i % 3 == 0) gc();
            }
            bad.join(",")
            """, filename: "gc.js")
        XCTAssertFalse(v.isException)
        XCTAssertEqual(ctx.string(of: v), "")
        ctx.release(v)
        rt.teardown()
    }

    /// The workload's loop leaves nothing behind once the per-call prototypes are collected, however many calls
    /// (and so however many reused cache entries) there were.
    func testNoLeak() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let def = "function w() { var s = 0; var defaults = { a: 1, b: 2, c: 3, d: 4 }; var proto = { greet: function () { return this.a + this.b; } }; for (var i = 0; i < 20; i++) { var cfg = Object.assign({}, defaults, { b: i, e: 5 }); var o = Object.create(proto); o.a = i; o.b = 1; s += cfg.b + cfg.e + o.greet() + Object.keys(cfg).length; } return s; }"
        let d = ctx.eval(source: def, filename: "d.js"); XCTAssertFalse(d.isException); ctx.release(d)
        let body = "(function () { var t = 0; for (var n = 0; n < 12; n++) t += w(); return t; })()"
        let v0 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v0), "7200"); ctx.release(v0)
        _ = rt.collectGarbage()
        let live = rt.stats.liveObjects
        for _ in 0..<3 { let v1 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v1), "7200"); ctx.release(v1) }
        _ = rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live)
        rt.teardown()
    }

    static let source = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
function own(o) { return Reflect.ownKeys(o).map(function (k) { return String(k) + "=" + String(o[k]); }).join(","); }
function tryIt(f) { try { return f(); } catch (e) { return e.constructor.name + ": " + e.message; } }
// Object.assign: adopt, overwrite and add, repeated (the chain answer is remembered per source shape)
var defaults = { a: 1, b: 2, c: 3, d: 4 };
for (var i = 0; i < 3; i++) { var cfg = Object.assign({}, defaults, { b: i, e: 5 }); p(own(cfg)); }
p(own(Object.assign({ z: 0 }, defaults, { b: 9, e: 5, f: 6 })));
p(own(Object.assign({ e: 0, b: 0 }, { b: 9, e: 5, f: 6 })));
p(own(defaults));
// index, symbol, non-enumerable and inherited keys of the source
var sy = Symbol("s");
p(own(Object.assign({ q: 1 }, { b: 1, 2: "x", 1: "y", a: 2 })));
var ss = { b: 1 }; ss[sy] = 7; p(own(Object.assign({ q: 1 }, ss)));
var ne = { a: 1 }; Object.defineProperty(ne, "h", { value: 2, enumerable: false }); ne.z = 3; p(own(Object.assign({ q: 1 }, ne)));
var inh = Object.create({ up: 1 }); inh.x = 2; p(own(Object.assign({ q: 1 }, inh)));
p(own(Object.assign({ q: 1 }, "ab", null, undefined, 5, true)));
var self = { a: 1, b: 2 }; p(Object.assign(self, self) === self); p(own(self));
// a setter / read-only property that appears on Object.prototype after the fast path ran
var log = [];
Object.defineProperty(Object.prototype, "c", { set: function (v) { log.push("set c " + v); }, get: function () { return "G"; }, configurable: true });
p(own(Object.assign({}, defaults))); p(own(Object.assign({ z: 1 }, defaults))); p(log); log = [];
delete Object.prototype.c;
p(own(Object.assign({}, defaults))); p(own(Object.assign({ z: 1 }, defaults)));
Object.defineProperty(Object.prototype, "c", { value: 1, writable: false, configurable: true });
var t1 = {}; p(tryIt(function () { return own(Object.assign(t1, defaults)); })); p(own(t1));
var t2 = { z: 1 }; p(tryIt(function () { return own(Object.assign(t2, defaults)); })); p(own(t2));
delete Object.prototype.c;
p(own(Object.assign({}, defaults)));
// the same on a prototype made for Object.create
var P = { m: 1 };
function mk() { var s = Object.create(P); s.x = 1; s.y = 2; return s; }
p(own(Object.assign(Object.create(P), mk()))); p(own(Object.assign(Object.create(P), mk())));
var tp = Object.create(P); tp.k = 0; p(own(Object.assign(tp, mk())));
Object.defineProperty(P, "y", { set: function (v) { log.push("P.y " + v); }, configurable: true });
p(own(Object.assign(Object.create(P), mk2()))); function mk2() { var s = Object.create(P); s.x = 1; Object.defineProperty(s, "y", { value: 2, writable: true, enumerable: true, configurable: true }); return s; }
tp = Object.create(P); tp.k = 0; p(own(Object.assign(tp, mk2()))); p(log); log = [];
delete P.y; p(own(Object.assign(Object.create(P), mk2())));
P.x = "shadowed"; p(own(Object.assign(Object.create(P), mk2()))); tp = Object.create(P); tp.k = 0; p(own(Object.assign(tp, mk2())));
// two-level chains, array and typed prototypes
var P2 = Object.create({ deep: 1 }); function mk3() { var s = Object.create(P2); s.x = 1; s.deep2 = 2; return s; }
p(own(Object.assign(Object.create(P2), mk3()))); var t3 = Object.create(P2); t3.w = 1; p(own(Object.assign(t3, mk3())));
Object.defineProperty(Object.getPrototypeOf(P2), "deep2", { set: function (v) { log.push("deep2 " + v); }, configurable: true });
p(own(Object.assign(Object.create(P2), mk3s()))); function mk3s() { var s = Object.create(P2); s.x = 1; Object.defineProperty(s, "deep2", { value: 2, writable: true, enumerable: true, configurable: true }); return s; }
t3 = Object.create(P2); t3.w = 1; p(own(Object.assign(t3, mk3s()))); p(log); log = [];
var AP = [1, 2]; var sa = Object.create(AP); sa.length = 7; sa.x = 1; var ta = Object.create(AP); ta.w = 1; p(own(Object.assign(ta, sa))); p(AP.length);
// own accessors, read-only, sealed, frozen and non-extensible targets
var ts = { get a() { return "ga"; }, set a(v) { log.push("own a " + v); }, b: 0 }; p(own(Object.assign(ts, defaults))); p(log); log = [];
var tg = { get b() { return "gb"; } }; p(tryIt(function () { return own(Object.assign(tg, defaults)); })); p(own(tg));
var tr = { a: 0 }; Object.defineProperty(tr, "b", { value: "ro", writable: false, enumerable: true, configurable: true }); p(tryIt(function () { return own(Object.assign(tr, defaults)); })); p(own(tr));
var tn = Object.preventExtensions({ a: 0, b: 0 }); p(tryIt(function () { return own(Object.assign(tn, defaults)); })); p(own(tn));
var tsl = Object.seal({ a: 0, b: 0, c: 0, d: 0 }); p(tryIt(function () { return own(Object.assign(tsl, defaults)); })); p(tryIt(function () { return own(Object.assign(tsl, { e: 1 })); }));
var tf = Object.freeze({ a: 0 }); p(tryIt(function () { return own(Object.assign(tf, defaults)); })); p(own(tf));
// sources with getters and proxies: order of the observable steps
var gs = { get a() { log.push("get a"); return 1; }, b: 2, get c() { log.push("get c"); return 3; } }; p(own(Object.assign({ c: 0 }, gs))); p(log); log = [];
var px = new Proxy({ a: 1, b: 2 }, { ownKeys: function (t) { log.push("ownKeys"); return Reflect.ownKeys(t); }, getOwnPropertyDescriptor: function (t, k) { log.push("gopd " + String(k)); return Reflect.getOwnPropertyDescriptor(t, k); }, get: function (t, k) { log.push("get " + String(k)); return t[k]; } });
p(own(Object.assign({ b: 0 }, px))); p(log); log = [];
var pt = new Proxy({}, { set: function (t, k, v, r) { log.push("set " + String(k) + " " + v); t[k] = v; return true; }, defineProperty: function (t, k, d) { log.push("define " + String(k)); return Reflect.defineProperty(t, k, d); } });
Object.assign(pt, defaults, { b: 9 }); p(log); log = [];
var mut = { get a() { delete mut.b; mut.z = 9; return 1; }, b: 2, c: 3 }; p(own(Object.assign({}, mut)));
// __proto__ as an own data key, function and array targets, dictionary and large targets
var jp = JSON.parse('{"a":1,"__proto__":{"viaProto":1},"b":2}'); var tj = Object.assign({}, jp); p(own(tj)); p(tj.viaProto); p(Object.keys(jp));
var tj2 = Object.assign({ z: 1 }, jp); p(own(tj2)); p(tj2.viaProto);
p(tryIt(function () { return own(Object.assign(function () {}, { name: "n" })); }));
p(own(Object.assign([1, 2, 3], { 0: "a", length: 2 })));
var dict = { a: 1, b: 2, c: 3 }; delete dict.a; p(own(Object.assign(dict, defaults, { e: 5 })));
var big = {}; for (var i = 0; i < 12; i++) big["k" + i] = i; p(own(Object.assign(big, { k3: "x", k11: "y", n: 1 }))); p(own(Object.assign({ k5: 0 }, big)));
p(tryIt(function () { return Object.assign(null, {}); })); p(tryIt(function () { return Object.assign(undefined); })); p(typeof Object.assign(1, { a: 1 }));
// Object.create: the root shape answered last, alternating prototypes, null, descriptors, errors
var A = { n: "A" }, B = { n: "B" }; var cs = [];
for (var i = 0; i < 6; i++) { var oc = Object.create(i % 2 ? A : B); oc.i = i; cs.push(oc.n + oc.i + (Object.getPrototypeOf(oc) === (i % 2 ? A : B))); } p(cs);
var on = Object.create(null); on.x = 1; p(Object.getPrototypeOf(on) === null); p(own(on)); p(Object.getPrototypeOf(Object.create(A)) === A); p(Object.getPrototypeOf({}) === Object.prototype);
p(own(Object.create(A, { v: { value: 1, enumerable: true }, w: { get: function () { return 2; }, enumerable: true } })));
p(tryIt(function () { return Object.create(1); })); p(tryIt(function () { return Object.create(); })); p(tryIt(function () { return Object.create({}, null); }));
p(Object.getPrototypeOf(Object.create(Array.prototype)) === Array.prototype); p(Array.isArray(Object.create(Array.prototype)));
// property sites that see a new prototype (new shapes) on every call: the sites keep answering correctly while
// entries for dead shapes are reused; a setter / read-only / shadowing change on a live prototype takes effect
function work(n, hook) { var s = 0; var proto = { greet: function () { return this.a + this.b; }, k: 1 }; if (hook) hook(proto);
  for (var i = 0; i < n; i++) { var o = Object.create(proto); o.a = i; o.b = 1; s += o.greet() + o.k; } return s; }
var ws = []; for (var r = 0; r < 12; r++) ws.push(work(5)); p(ws);
p(work(5, function (pr) { Object.defineProperty(pr, "a", { set: function (v) { log.push("pa " + v); }, get: function () { return 100; }, configurable: true }); })); p(log); log = [];
p(tryIt(function () { return work(5, function (pr) { Object.defineProperty(pr, "b", { value: 7, writable: false }); }); }));
p(tryIt(function () { "use strict"; var pr = Object.freeze({ b: 7 }); var o = Object.create(pr); o.a = 1; o.b = 2; return o.b; }));
p(work(5, function (pr) { pr.greet = function () { return 1000; }; })); p(work(5));
function work2(n, mid) { var s = []; var proto = { v: 1 }; for (var i = 0; i < n; i++) { var o = Object.create(proto); o.a = i; if (i == mid) { Object.defineProperty(proto, "b", { set: function (x) { log.push("pb " + x); }, configurable: true }); proto.v = 2; } o.b = i; s.push(Object.keys(o).join("") + o.v); } return s; }
for (var r = 0; r < 8; r++) work2(3, -1); p(work2(4, 1)); p(log); log = [];
// more live shapes than a site has entries, in a cycle (transient and kept objects), with accessors mixed in
function rd(o) { return o.x; } function wr(o, v) { o.y = v; return o.y; }
function shape(i) { var o = {}; for (var k = 0; k < i % 7; k++) o["p" + k] = k; if (i % 7 == 3) Object.defineProperty(o, "x", { get: function () { return "gx" + i; }, configurable: true, enumerable: true }); else o.x = "x" + i; return o; }
var rs = []; for (var i = 0; i < 30; i++) rs.push(rd(shape(i)) + wr(shape(i), i)); p(rs);
var kept = []; for (var i = 0; i < 14; i++) kept.push(shape(i)); var ks = []; for (var n = 0; n < 3; n++) for (var i = 0; i < 14; i++) ks.push(rd(kept[i]) + wr(kept[i], n)); p(ks);
function wy(o) { o.y = 1; return Object.keys(o).length; } var wl = []; for (var n = 0; n < 40; n++) { var w = {}; for (var k = 0; k < n % 9; k++) w["q" + k] = k; wl.push(wy(w)); } p(wl);
// Object.keys / spread of the assigned objects
p(Object.keys(Object.assign({}, defaults, { b: 1, e: 5 }))); p(own({ ...defaults, b: 7, e: 5 })); p(Object.entries(Object.assign({}, defaults)));
out.join("|");
"""#

    static let expected = #"""
a=1,b=0,c=3,d=4,e=5|a=1,b=1,c=3,d=4,e=5|a=1,b=2,c=3,d=4,e=5|z=0,a=1,b=9,c=3,d=4,e=5,f=6|e=5,b=9,f=6|a=1,b=2,c=3,d=4|1=y,2=x,q=1,b=1,a=2|q=1,b=1,Symbol(s)=7|q=1,a=1,z=3|q=1,x=2|0=a,1=b,q=1|true|a=1,b=2|a=1,b=2,d=4|z=1,a=1,b=2,d=4|["set c 3","set c 3"]|a=1,b=2,c=3,d=4|z=1,a=1,b=2,c=3,d=4|TypeError: Attempted to assign to readonly property.|a=1,b=2|TypeError: Attempted to assign to readonly property.|z=1,a=1,b=2|a=1,b=2,c=3,d=4|x=1,y=2|x=1,y=2|k=0,x=1,y=2|x=1|k=0,x=1|["P.y 2","P.y 2"]|x=1,y=2|x=1,y=2|k=0,x=1,y=2|x=1,deep2=2|w=1,x=1,deep2=2|x=1|w=1,x=1|["deep2 2","deep2 2"]|w=1,length=7,x=1|2|a=ga,b=2,c=3,d=4|["own a 1"]|TypeError: Attempted to assign to readonly property.|b=gb,a=1|TypeError: Attempted to assign to readonly property.|a=1,b=ro|TypeError: Attempting to define property on object that is not extensible.|a=1,b=2|a=1,b=2,c=3,d=4|TypeError: Attempting to define property on object that is not extensible.|TypeError: Attempted to assign to readonly property.|a=0|c=3,a=1,b=2|["get a","get c"]|b=2,a=1|["ownKeys","gopd a","get a","gopd b","get b"]|["set a 1","set b 2","set c 3","set d 4","set b 9"]|a=1,c=3|a=1,b=2|1|["a","__proto__","b"]|z=1,a=1,b=2|1|TypeError: Attempted to assign to readonly property.|0=a,1=2,length=2|b=2,c=3,a=1,d=4,e=5|k0=0,k1=1,k2=2,k3=x,k4=4,k5=5,k6=6,k7=7,k8=8,k9=9,k10=10,k11=y,n=1|k5=5,k0=0,k1=1,k2=2,k3=x,k4=4,k6=6,k7=7,k8=8,k9=9,k10=10,k11=y,n=1|TypeError: Object.assign requires that input parameter not be null or undefined|TypeError: Object.assign requires that input parameter not be null or undefined|object|["B0true","A1true","B2true","A3true","B4true","A5true"]|true|x=1|true|true|v=1,w=2|TypeError: Object prototype may only be an Object or null.|TypeError: Object prototype may only be an Object or null.|TypeError: null is not an object (evaluating 'Object.create({}, null)')|true|false|[20,20,20,20,20,20,20,20,20,20,20,20]|510|["pa 0","pa 1","pa 2","pa 3","pa 4"]|50|TypeError: Attempted to assign to readonly property.|5005|20|["ab1","a2","a2","a2"]|["pb 1","pb 2","pb 3"]|["x00","x11","x22","gx33","x44","x55","x66","x77","x88","x99","gx1010","x1111","x1212","x1313","x1414","x1515","x1616","gx1717","x1818","x1919","x2020","x2121","x2222","x2323","gx2424","x2525","x2626","x2727","x2828","x2929"]|["x00","x10","x20","gx30","x40","x50","x60","x70","x80","x90","gx100","x110","x120","x130","x01","x11","x21","gx31","x41","x51","x61","x71","x81","x91","gx101","x111","x121","x131","x02","x12","x22","gx32","x42","x52","x62","x72","x82","x92","gx102","x112","x122","x132"]|[1,2,3,4,5,6,7,8,9,1,2,3,4,5,6,7,8,9,1,2,3,4,5,6,7,8,9,1,2,3,4,5,6,7,8,9,1,2,3,4]|["a","b","c","d","e"]|a=1,b=7,c=3,d=4,e=5|[["a",1],["b",2],["c",3],["d",4]]
"""#
}
