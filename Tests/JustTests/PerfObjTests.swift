// PerfObjTests — PERF-OBJ: object / iteration fast paths must answer exactly what the generic algorithms do:
// Object.values / entries off the enum cache, for-of over generators resumed without the {value, done} object and
// iterator results read off their slots, typed array element get / set and `length` without the accessor call,
// Proxy [[Get]] / [[Set]] invariant checks skipped only for configurable or absent target properties,
// Object.assign shape adoption onto a fresh target, Number fast paths of the fused ops' generic exit. Expected
// values are JavaScriptCore's (system jsc, captured 2026-12-14).

import XCTest
@testable import Just

final class PerfObjTests: XCTestCase {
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

    static let source = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
// Object.values / entries: plain, index keys, getters, getter deleting a later key, non-enumerable, symbols, proto keys
p(Object.values({ b: 1, a: 2, 2: "x", 0: "y" })); p(Object.entries({ b: 1, a: 2, 2: "x", 0: "y" }));
var g = { a: 1, get b() { delete this.c; return 2; }, c: 3, d: 4 }; p(Object.values(g)); p(Object.entries(g));
var ne = { a: 1 }; Object.defineProperty(ne, "h", { value: 9, enumerable: false }); ne.z = 3; p(Object.values(ne));
var sy = { a: 1 }; sy[Symbol("q")] = 5; sy.b = 2; p(Object.values(sy)); p(Object.entries(sy));
var pr = Object.create({ inh: 1 }); pr.own = 2; p(Object.values(pr));
var ro = Object.freeze({ x: 1, y: 2 }); p(Object.entries(ro));
p(Object.values({})); p(Object.entries(Object.create(null)));
var dd = { a: 1, b: 2, c: 3 }; delete dd.b; p(Object.values(dd));
p(Object.values("ab")); p(Object.entries([7, 8])); p(Object.values(function f() {}));
var cl = new (class { constructor() { this.m = 1; this.n = 2; } })(); p(Object.entries(cl));
// for-of over generators: return value, throw, yield*, raw yields, reentrancy, patched next, other realm-free cases
function* g1() { yield 1; yield 2; return 3; } var s = []; for (const x of g1()) s.push(x); p(s);
function* g2() { yield* [4, 5]; yield* g1(); } s = []; for (const x of g2()) s.push(x); p(s);
function* g3() { try { yield 1; yield 2; } finally { s.push("fin"); } } s = []; for (const x of g3()) { s.push(x); break; } p(s);
function* g4() { yield 1; throw new Error("boom"); } s = []; try { for (const x of g4()) s.push(x); } catch (e) { s.push(e.message); } p(s);
var it5 = g1(); it5.next(); s = []; for (const x of it5) s.push(x); p(s);
var it6 = g1(); it6.next = function () { return { value: "patched", done: s.length > 1 }; }; s = []; for (const x of it6) s.push(x); p(s);
function* g7() { var r = yield 1; s.push(String(r)); } s = []; for (const x of g7()) s.push(x); p(s);
function* g8() { yield* { [Symbol.iterator]() { var i = 0; return { next() { return i < 2 ? { value: "r" + i++, done: false } : { value: "end", done: true }; } }; } }; } s = []; for (const x of g8()) s.push(x); p(s);
var gp = Object.getPrototypeOf(g1()); var saved = Object.getPrototypeOf(gp).next;
s = []; var gen9 = (function* () { yield 1; yield 2; })(); var self = gen9;
function* g10() { yield 1; for (const y of self) s.push(y); } try { self = g10(); for (const x of self) s.push(x); } catch (e) { s.push(e.constructor.name + ":" + e.message); } p(s);
p([...g1()]); p(Array.from(g2()));
s = []; var it11 = { [Symbol.iterator]() { var i = 0; return { next() { return i < 3 ? { value: i++, done: false } : { done: true, value: 9 }; } }; } }; for (const x of it11) s.push(x); p(s);
s = []; var it12 = { [Symbol.iterator]() { var i = 0; return { next() { i++; return Object.create({ value: "proto" + i, done: i > 2 }); } }; } }; for (const x of it12) s.push(x); p(s);
s = []; var it13 = { [Symbol.iterator]() { var i = 0; return { next() { i++; return { get value() { return "get" + i; }, get done() { return i > 2; } }; } }; } }; for (const x of it13) s.push(x); p(s);
// typed arrays: get/set, out of range, negative, float, clamped, bigint, length (own/shadowed/proto changed), detached
var u = new Uint8ClampedArray(4); u[0] = 300; u[1] = -5; u[2] = 1.5; u[3] = 2.5; u[4] = 7; u[-1] = 3; p([u[0], u[1], u[2], u[3], u[4], u[-1], u.length]);
var i8 = new Int8Array(2); i8[0] = 200; i8[1] = -129; p([i8[0], i8[1]]);
var f32 = new Float32Array(2); f32[0] = 0.1; f32[1] = NaN; p([f32[0], String(f32[1])]);
var u32 = new Uint32Array(1); u32[0] = -1; p(u32[0]);
var b64 = new BigInt64Array(1); try { b64[0] = 1; } catch (e) { p(e.constructor.name); } b64[0] = 5n; p(String(b64[0]));
var u16 = new Uint16Array(3); u16[1] = "7"; u16[2] = { valueOf() { return 9; } }; p([u16[1], u16[2], u16.length]);
var sh = new Int32Array(5); Object.defineProperty(sh, "length", { value: 42 }); p(sh.length);
var ta2 = new Uint8Array(3); var lp = Object.getPrototypeOf(Uint8Array.prototype);
var desc = Object.getOwnPropertyDescriptor(lp, "length"); Object.defineProperty(lp, "length", { get() { return "patched"; }, configurable: true });
p(ta2.length); Object.defineProperty(lp, "length", desc); p(ta2.length);
Object.defineProperty(Uint8Array.prototype, "length", { value: "mid", configurable: true }); p(ta2.length); delete Uint8Array.prototype.length; p(ta2.length);
var ab = new ArrayBuffer(8); var v8 = new Uint8Array(ab); v8[1] = 4; p([v8.length, v8[1]]);
if (typeof ab.transfer === "function") { ab.transfer(); p([v8.length, v8[1]]); v8[1] = 3; p(v8[1]); }
var tsub = new Uint8Array(new ArrayBuffer(8), 2, 3); tsub[0] = 1; p([tsub.length, tsub[0], tsub[3]]);
var setP = Object.create(new Uint8Array(2)); setP[0] = 5; p([setP[0], Object.getPrototypeOf(setP)[0]]);
var acc = 0; var big = new Float64Array(10); for (var i = 0; i < big.length; i++) big[i] = i * 0.5; for (var i = 0; i < big.length; i++) acc += big[i]; p(acc);
// proxies: invariant checks still thrown for non-configurable targets
var t1 = {}; Object.defineProperty(t1, "fixed", { value: 1, writable: false, configurable: false });
var px = new Proxy(t1, { get() { return 2; }, set() { return true; } });
try { px.fixed; p("no"); } catch (e) { p(e.constructor.name); }
try { "use strict"; px.fixed = 5; p("set ok " + t1.fixed); } catch (e) { p(e.constructor.name); }
(function () { "use strict"; try { px.fixed = 5; p("set ok"); } catch (e) { p(e.constructor.name); } })();
var t2 = { a: 1 }; var px2 = new Proxy(t2, { get(t, k) { return k === "a" ? t[k] * 10 : t[k]; }, set(t, k, v) { t[k] = v + 1; return true; } });
px2.a = 4; px2.b = 7; p([px2.a, px2.b, t2.a, t2.b]);
var t3 = [1, 2]; var px3 = new Proxy(t3, { get(t, k) { return t[k]; } }); p([px3[0], px3.length]);
var t4 = {}; var px4 = new Proxy(t4, { get(t, k) { Object.defineProperty(t, "late", { value: 1, configurable: false }); return 9; } });
try { px4.late; p("late ok"); } catch (e) { p(e.constructor.name); }
// Object.assign: fresh targets, setters / read-only on the chain, index keys, symbols, same object
p(Object.assign({}, { b: 1, a: 2, 1: "i", 0: "j" })); p(Object.keys(Object.assign({}, { b: 1, a: 2, 1: "i", 0: "j" })));
var hits = []; Object.defineProperty(Object.prototype, "zz", { set(v) { hits.push(v); }, configurable: true });
var r1 = Object.assign({}, { zz: 1, q: 2 }); p([hits, r1.hasOwnProperty("zz"), r1.q]); delete Object.prototype.zz;
Object.defineProperty(Object.prototype, "ro", { value: 0, writable: false, configurable: true });
try { Object.assign({}, { ro: 1 }); p("no throw"); } catch (e) { p(e.constructor.name); } delete Object.prototype.ro;
var r2 = Object.assign({}, JSON.parse('{"__proto__": {"x": 1}, "y": 2}')); p([Object.keys(r2), r2.x, Object.getPrototypeOf(r2) === Object.prototype]);
var src3 = { a: 1 }; var r3 = Object.assign(src3, src3); p(r3 === src3 && Object.keys(r3).join());
var r4 = Object.assign({}, { a: 1 }, { b: 2, a: 3 }); p(r4); r4.c = 4; p(Object.keys(r4));
var r5 = Object.assign(Object.create(null), { a: 1 }); p(Object.keys(r5));
var r6 = Object.assign(Object.preventExtensions({}), {}); p(Object.isExtensible(r6));
try { Object.assign(Object.preventExtensions({}), { a: 1 }); p("no"); } catch (e) { p(e.constructor.name); }
var d7 = { a: 1, b: 2 }; var r7 = Object.assign({}, d7); r7.a = 9; p([d7.a, r7.a, r7.b]);
// fused arithmetic through slow reads
var arr = [1, 2, 3]; var tot = 0; for (var i = 0; i < 5; i++) { tot += arr.length; tot = tot * arr.length; tot ^= arr.length; } p(tot);
var big2 = 2147483647; var lst = [1]; var x2 = big2; x2 += lst.length; p(x2); var y2 = 0.5; y2 -= lst.length; p(y2); p((lst.length * 1e300) * 1e10);
var oo = { get n() { return 3; } }; var z2 = 1; z2 += oo.n; p(z2);
out.join("|")
"""#

    static let expected = #"""
["y","x",1,2]|[["0","y"],["2","x"],["b",1],["a",2]]|[1,2,4]|[["a",1],["b",2],["d",4]]|[1,3]|[1,2]|[["a",1],["b",2]]|[2]|[["x",1],["y",2]]|[]|[]|[1,3]|["a","b"]|[["0",7],["1",8]]|[]|[["m",1],["n",2]]|[1,2]|[4,5,1,2]|[1,"fin"]|[1,"boom"]|[2]|["patched","patched"]|[1,"undefined"]|["r0","r1"]|[1,"TypeError:Generator is executing"]|[1,2]|[4,5,1,2]|[0,1,2]|["proto1","proto2"]|["get1","get2"]|[255,0,2,2,null,null,4]|[-56,127]|[0.10000000149011612,"NaN"]|4294967295|TypeError|5|[7,9,3]|42|patched|3|mid|3|[8,4]|[0,null]||[3,1,null]|[5,0]|22.5|TypeError|TypeError|TypeError|[50,8,5,8]|[1,2]|TypeError|{"0":"j","1":"i","b":1,"a":2}|["0","1","b","a"]|[[1],false,2]|TypeError|[["y"],1,false]|a|{"a":3,"b":2}|["a","b","c"]|["a"]|false|TypeError|[1,9,2]|1090|2147483648|-0.5|null|4
"""#
}
