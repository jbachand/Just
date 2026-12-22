// PerfTypedLoopTests — PERF-TYPED-LOOP: typed array element reads / writes and `length` in loops must answer
// exactly what the generic algorithms do. Covered: the element ops on locals (evalOp subs `elGet`, `elPut`, `elPutS`:
// justEvalOp's leaf entry) and each of their guards failing (out of range, negative, fractional and string keys,
// detached and resized buffers, Uint32 / Float16 / BigInt kinds, values that are not Numbers, receivers that are
// arrays with holes, dense Array overwrites (last reference, kind changes, sealed / read-only / accessor elements), plain objects, strings, proxies, null / undefined, frozen arrays in strict code, a local whose
// old value dies at the store), the stack `putByVal`, assignment chains (`a[i] = b[j] = v`: store order, one
// conversion per typed store, the kept value, captured locals changed by a conversion), try / catch and generators
// around them, and the cached `length` read (own `length`, swapped prototypes, a replaced and restored
// %TypedArray%.prototype getter, subclasses, detached and length-tracking views). Expected values are
// JavaScriptCore's (system jsc, captured 2026-12-21).

import XCTest
@testable import Just

final class PerfTypedLoopTests: XCTestCase {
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

    /// The element pass emits the fused ops (evalOp subs 12 elGet, 13 elPut, 14 elPutS) for local operands, and
    /// keeps the stack form where it must.
    func testElementOpsAreEmitted() {
        let d = JustEngine.dump(source: "function f(a, n) { var b = a, s = 0, i = 0, j = 1, k = 2, y = 3; for (; i < n; i++) { var r = b[i]; s += b[j] * 2; b[i] = b[j] = b[k] = y; b[i] = r; } return s; }")
        for sub in [JustEvalSub.elGet, JustEvalSub.elPut, JustEvalSub.elPutS] { XCTAssertTrue(d.contains("  evalOp \(sub) "), "sub \(sub) missing:\n\(d)") }
        XCTAssertFalse(d.contains("getByVal"), d)
        XCTAssertFalse(d.contains("putByVal"), d)
        // A captured receiver or key keeps the outer stores of a chain on the stack (an inner store may run JS).
        let c = JustEngine.dump(source: "function g() { var b = [0, 0], i = 0, j = 1, y = 3; b[i] = b[j] = y; return function () { return b[i]; }; }")
        XCTAssertTrue(c.contains("  evalOp \(JustEvalSub.elPut) "), c)
        XCTAssertFalse(c.contains("  evalOp \(JustEvalSub.elPutS) "), c)
        XCTAssertTrue(c.contains("  putByVal "), c)
        // Arguments and expressions are not locals: the stack ops stay.
        let e = JustEngine.dump(source: "function h(a, i) { a[i] = a[i + 1]; return a[i]; }")
        XCTAssertFalse(e.contains("  evalOp \(JustEvalSub.elGet) "), e)
        // With fusion off nothing is rewritten.
        var off = JustPassSwitches(); off.fuse = false
        let rt = JustRuntime(options: JustPassesOff.options(off))
        let ctx = rt.newContext()
        let v = ctx.eval(source: "(function () { var u = new Uint8Array(3), i = 1, y = 7; u[i] = y; var r = u[i]; return r; })()", filename: "t.js")
        XCTAssertEqual(ctx.string(of: v), "7"); ctx.release(v)
        rt.teardown()
    }

    /// Reads into a local that held the last reference, and stores, leave nothing behind.
    func testNoLeak() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let body = "(function () { var t = 0; var objs = []; for (var i = 0; i < 20; i++) objs.push({ v: i }); var u = new Uint8ClampedArray(20), f = new Float64Array(20); for (var n = 0; n < 5; n++) { for (var i = 0; i < objs.length; i++) { var o = { tmp: 1 }; o = objs[i]; var j = 19 - i; u[i] = u[j] = o.v * 20; f[i] = u[i] / 3; var e = f[i]; t += e + u[j]; var w = [i]; w = w[0]; t += w; var fresh = { v: o.v + 1 }; objs[i] = fresh; objs[j] = objs[i] = o; var pair = [fresh, o], z = 0; pair[z] = o; pair[z] = { v: 3 }; } } return Math.round(t); })()"
        let v0 = ctx.eval(source: body, filename: "w.js"); let want = ctx.string(of: v0); ctx.release(v0)
        XCTAssertEqual(want, "12950")
        _ = rt.collectGarbage()
        let live = rt.stats.liveObjects
        let v1 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v1), want); ctx.release(v1)
        _ = rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live)
        rt.teardown()
    }

    static let source = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
function show(v) { return typeof v === "bigint" ? v + "n" : (Object.is(v, -0) ? "-0" : String(v)); }
var kinds = [Uint8ClampedArray, Int8Array, Uint8Array, Int16Array, Uint16Array, Int32Array, Uint32Array, Float32Array, Float64Array];
var vals = [0, 1, -1, 127, 128, 255, 256, 300, -300, 65535, 65536, 2147483647, -2147483648, 1.5, 2.5, -0.5, 0.1, 4294967295, 4294967296.5, 1e40, -1e40, NaN, Infinity, -Infinity, -0];
// get / put in a loop for every number kind (int and double values, in range and wrapped)
function fill(C) { var a = new C(vals.length); for (var i = 0; i < a.length; i++) a[i] = vals[i]; var r = []; for (var i = 0; i < a.length; i++) r.push(show(a[i])); return r.join(","); }
for (var k = 0; k < kinds.length; k++) p(kinds[k].name + ":" + fill(kinds[k]));
// the value of an assignment expression is the right-hand side, not the stored element
function chain(C) { var a = new C(4); var x = (a[0] = a[1] = a[2] = 300.75); var y = (a[3] = -7); return [x, y, a[0], a[1], a[2], a[3]].map(show).join(","); }
for (var k = 0; k < kinds.length; k++) p(chain(kinds[k]));
// out of range, negative, fractional, -0, string and numeric-string keys
function edges(C) { var a = new C(3); a[0] = 7; a[1] = 8; a[2] = 9; var r = []; var keys = [-1, 3, 4, 1.5, -0, "1", "01", "-0", 2147483647, -2147483648, 1e10, "x"];
  for (var i = 0; i < keys.length; i++) { r.push(show(a[keys[i]])); a[keys[i]] = 5; } r.push(Object.keys(a).join("/")); r.push(show(a.x)); r.push(show(a["01"])); return r.join(","); }
p(edges(Uint8Array)); p(edges(Float64Array)); p(edges(Uint8ClampedArray));
// inherited index keys never show through; a prototype setter is never called
Int8Array.prototype[5] = "proto"; Object.defineProperty(Object.prototype, 7, { get: function () { return "objproto"; }, set: function (v) { out.push("SETTER"); }, configurable: true });
(function () { var a = new Int8Array(2); a[5] = 1; a[7] = 1; p([show(a[5]), show(a[7]), show(a[1])]); })();
delete Int8Array.prototype[5]; delete Object.prototype[7];
// values that are not numbers: ToNumber runs (valueOf order, throws), BigInt into number kinds, numbers into BigInt kinds
(function () { var a = new Uint8ClampedArray(4); var log = [];
  a[0] = "200"; a[1] = { valueOf: function () { log.push("vo"); return 999; } }; a[2] = true; a[3] = undefined;
  try { a[0] = 1n; } catch (e) { log.push(e.constructor.name); } try { a[0] = Symbol(); } catch (e) { log.push(e.constructor.name); }
  a[9] = { valueOf: function () { log.push("oob-vo"); return 1; } };
  p([a[0], a[1], a[2], a[3], log]); })();
(function () { var b = new BigInt64Array(3); var u = new BigUint64Array(2); var log = [];
  b[0] = 5n; b[1] = -1n; u[0] = -1n; try { b[2] = 1; } catch (e) { log.push(e.constructor.name); } try { u[1] = 1.5; } catch (e) { log.push(e.constructor.name); }
  for (var i = 0; i < 3; i++) log.push(show(b[i])); log.push(show(u[0]), show(u[1]), show(b[3]), show(u[-1])); p(log); })();
// Float16 (generic path) and Uint32 above int32
(function () { var r = []; if (typeof Float16Array === "function") { var h = new Float16Array(3); h[0] = 1.1; h[1] = 65520; h[2] = NaN; r.push(show(h[0]), show(h[1]), show(h[2])); }
  var u = new Uint32Array(2); u[0] = -1; u[1] = 2147483648; r.push(show(u[0]), show(u[1])); p(r); })();
// NaN payloads read back canonical; float rounding
(function () { var f = new Float32Array(2), d = new Float64Array(1); var bits = new Uint32Array(f.buffer); bits[0] = 0x7fc12345; bits[1] = 0xffc00001;
  var r = [show(f[0]), show(f[1])]; f[0] = 0 / 0; r.push(bits[0].toString(16)); d[0] = NaN; r.push(new Uint32Array(d.buffer)[1].toString(16));
  f[1] = 16777217; r.push(show(f[1])); f[1] = 3.4028235677973366e38; r.push(show(f[1])); f[1] = 1e-46; r.push(show(f[1])); f[1] = -1e-46; r.push(show(f[1])); p(r); })();
// views with an offset, and two views over one buffer
(function () { var buf = new ArrayBuffer(16); var a = new Uint8Array(buf, 4, 4), w = new Uint16Array(buf, 2, 3), all = new Uint8Array(buf);
  for (var i = 0; i < 8; i++) a[i] = 10 + i; w[0] = 0x0102; w[5] = 9; var r = []; for (var i = 0; i < all.length; i++) r.push(all[i]); r.push(a[3], a[4], w[1], w[3], a.length, w.length); p(r); })();
// resizable buffers: length-tracking and fixed views after shrink / grow
(function () { var r = []; try { var rb = new ArrayBuffer(8, { maxByteLength: 16 }); var t = new Uint8Array(rb), fx = new Uint8Array(rb, 4, 4), t16 = new Uint16Array(rb, 2);
  for (var i = 0; i < t.length; i++) t[i] = i + 1; r.push(t.length, fx.length, t16.length, fx[3], t16[2]);
  rb.resize(6); r.push(t.length, fx.length, t16.length, show(fx[0]), show(t[7]), show(t16[2]), show(t16[1])); fx[0] = 9; t[7] = 9; t16[1] = 0x0b0a; r.push(t[5], show(t[6]));
  rb.resize(12); r.push(t.length, fx.length, t16.length, fx[0], t[7], t16[4]); for (var i = 0; i < t.length; i++) t[i] = t[i] + 1; r.push(t[11], fx[3]);
  rb.resize(1); r.push(t.length, t16.length, show(t16[0]), show(t[0]), show(t[1])); t16[0] = 5; r.push(show(t[0]));
  } catch (e) { r.push("ERR " + e); } p(r); })();
// detached buffers
(function () { var r = []; try { var a = new Float64Array(4); a[1] = 2.5; var len0 = a.length; a.buffer.transfer(); r.push(len0, a.length, show(a[1])); a[1] = 3; r.push(show(a[1]));
  var s = 0; for (var i = 0; i < a.length; i++) s++; r.push(s);
  var c = new Uint8Array(4); var n = 0; for (var i = 0; i < c.length; i++) { c[i] = i + 1; n += c[i] === undefined ? 100 : c[i]; if (i == 1) c.buffer.transfer(); } r.push(n, c.length);
  var d = new Uint8Array(2); d[0] = { valueOf: function () { d.buffer.transfer(); return 7; } }; r.push(show(d[0]), d.length);
  } catch (e) { r.push("ERR " + e); } p(r); })();
// length: own property, instance prototype swapped, kind prototype override, %TypedArray%.prototype getter replaced and restored, subclass
(function () { var r = []; function len(a) { var n = 0; for (var i = 0; i < a.length; i++) n++; return n + ":" + a.length; }
  var a = new Uint8Array(5); r.push(len(a));
  var own = new Uint8Array(5); Object.defineProperty(own, "length", { value: 2, configurable: true }); r.push(len(own), len(a)); delete own.length; r.push(len(own));
  var sw = new Uint8Array(5); Object.setPrototypeOf(sw, { length: 3 }); r.push(len(sw)); Object.setPrototypeOf(sw, Uint8Array.prototype); r.push(len(sw)); Object.setPrototypeOf(sw, Int16Array.prototype); r.push(len(sw));
  Object.setPrototypeOf(sw, null); r.push(String(sw.length));
  Object.defineProperty(Uint8Array.prototype, "length", { get: function () { return 1; }, configurable: true }); r.push(len(a), len(new Uint8Array(9)), len(new Int8Array(4))); delete Uint8Array.prototype.length; r.push(len(a));
  var TA = Object.getPrototypeOf(Uint8Array.prototype); var d = Object.getOwnPropertyDescriptor(TA, "length"); var calls = 0;
  Object.defineProperty(TA, "length", { get: function () { calls++; return 2; }, configurable: true }); r.push(len(a), len(new Float32Array(7)), calls);
  Object.defineProperty(TA, "length", { get: Object.getOwnPropertyDescriptor(TA, "byteLength").get, configurable: true }); r.push(len(new Uint16Array(3)));
  Object.defineProperty(TA, "length", d); r.push(len(a), len(new Float32Array(7)), len(new Uint16Array(3)));
  class Sub extends Uint8Array { get length() { return 4; } } r.push(len(new Sub(10))); class Sub2 extends Float64Array {} var s2 = new Sub2(6); r.push(len(s2)); s2[5] = 1.25; r.push(s2[5]);
  var px = new Proxy(new Uint8Array(3), {}); try { r.push(px.length); } catch (e) { r.push(e.constructor.name); }
  r.push(len(new Uint8Array(0)), len(new Uint8Array(new ArrayBuffer(8), 8)));
  p(r); })();
// the image and sum workloads in small
(function () { var img = new Uint8ClampedArray(64); for (var i = 0; i < img.length; i++) img[i] = i * 9 - 40; var s = 0;
  for (var i = 0; i < img.length; i += 4) { var r = img[i], g = img[i + 1], b = img[i + 2]; var y = (r * 77 + g * 151 + b * 28) >> 8; img[i] = img[i + 1] = img[i + 2] = y; s += y; }
  var f = new Float32Array(100); for (var i = 0; i < f.length; i++) f[i] = Math.sin(i * 0.1); var acc = 0; for (var i = 0; i < f.length; i++) acc += f[i] * f[i];
  var d = new Float64Array(10); for (var i = 0; i < 10; i++) d[i] = i / 3; var t = 0; for (var i = 0; i < 12; i++) t += d[i] === undefined ? 1000 : d[i];
  p([s, acc, t, Array.prototype.join.call(img.subarray(0, 12))]); })();
// the receiver and key expressions are evaluated once, in order; a non-object base
(function () { var log = []; var a = new Int16Array(2); function o() { log.push("o"); return a; } function k() { log.push("k"); return 1; } function v() { log.push("v"); return 70000; }
  o()[k()] = v(); log.push(o()[k()]); try { null[0] = 1; } catch (e) { log.push(e.constructor.name); } try { log.push(undefined[0]); } catch (e) { log.push(e.constructor.name); }
  log.push(show((5)[0]), show("ab"[1])); p(log); })();
// ---- element access whose operands are all locals (the fused ops) and their fallbacks
function msg(f) { try { return String(f()); } catch (e) { return e.constructor.name + ": " + e.message; } }
(function () { var r = [];
  var arr = [1, , 3, "s", { q: 1 }], i = 0, j = 1, k = 9, x;
  x = arr[i]; r.push(show(x)); x = arr[j]; r.push(show(x)); x = arr[k]; r.push(show(x)); Array.prototype[1] = "hole-proto"; x = arr[j]; r.push(show(x)); delete Array.prototype[1];
  var key = "length"; x = arr[key]; r.push(x); key = "3"; x = arr[key]; r.push(x); key = 2.0; x = arr[key]; r.push(x); key = -1; x = arr[key]; r.push(show(x)); key = 1.5; x = arr[key]; r.push(show(x));
  var sym = Symbol.iterator; x = arr[sym]; r.push(typeof x); var o = { a: 1, get g() { return "getter"; } }; key = "a"; x = o[key]; r.push(x); key = "g"; x = o[key]; r.push(x); key = "zz"; x = o[key]; r.push(show(x));
  var str = "héllo"; i = 1; x = str[i]; r.push(x); var num = 5; x = num[i]; r.push(show(x));
  var self = [[7]]; i = 0; self = self[i]; self = self[i]; r.push(self);
  var und, nul = null; r.push(msg(function () { var q = und, w = 0; return q[w]; }), msg(function () { var q = nul, w = "k"; var z = q[w]; return z; }));
  r.push(msg(function () { var q = und, w = 0, v = 1; q[w] = v; }), msg(function () { var q = nul, w = 0, v = 1, p = [0]; p[w] = q[w] = v; }));
  var ko = { toString: function () { r.push("key-toString"); return "a"; } }; x = o[ko]; r.push(x);
  r.push(msg(function () { var q = und, w = { toString: function () { r.push("NOT-CALLED"); return "a"; } }; return q[w]; }));
  r.push(msg(function () { var q = {}, w = { toString: function () { throw new RangeError("key boom"); } }, v = 1; q[w] = v; }));
  p(r); })();
(function () { var r = [];
  // stores: arrays (in range, append, hole, far), objects, string keys, setters, frozen (sloppy and strict), proxies
  var arr = [1, 2, 3], i = 1, v = "v", o = {}, key = "name";
  arr[i] = v; i = 3; arr[i] = v; i = 6; arr[i] = v; r.push(arr.length, JSON.stringify(arr)); o[key] = v; key = 4; o[key] = v; r.push(JSON.stringify(o));
  var so = { set s(x) { r.push("set:" + x); } }; key = "s"; so[key] = v;
  var fr = Object.freeze([1, 2]); i = 0; fr[i] = v; r.push(fr[0]); r.push(msg(function () { "use strict"; var a = fr, q = 0, w = 5; a[q] = w; }));
  r.push(msg(function () { "use strict"; var a = fr, q = 0, w = 5, b = [0]; b[q] = a[q] = w; }));
  var log = []; var px = new Proxy([0, 0], { get: function (t, k2) { log.push("get " + String(k2)); return t[k2]; }, set: function (t, k2, val) { log.push("set " + String(k2) + "=" + val); t[k2] = val; return true; } });
  i = 1; var two = 2; px[i] = two; var got = px[i]; r.push(got, log.join(";"));
  var s2 = "abc"; i = 0; s2[i] = v; r.push(s2); var n2 = 5; n2[i] = v; r.push(n2);
  p(r); })();
(function () { var r = [];
  // chains: every store happens, right to left, the value converted once per typed store; kept value is the right side
  var a = new Uint8ClampedArray(4), b = new Float32Array(4), c = new Int8Array(4), plain = [0, 0, 0, 0], i = 0, j = 1, k = 2, y = 300.5, x;
  a[i] = a[j] = a[k] = y; r.push(Array.prototype.join.call(a)); x = (b[i] = c[j] = a[k] = plain[i] = y); r.push(x, b[0], c[1], a[2], plain[0]);
  var n = 0; var vo = { valueOf: function () { n++; return 7 + n; } }; a[i] = b[j] = c[k] = vo; r.push(n, a[0], b[1], c[2]);
  var boom = 0; var vb = { valueOf: function () { if (++boom == 2) throw new Error("second"); return 1; } };
  try { a[i] = c[j] = b[k] = vb; } catch (e) { r.push(e.message, a[0], c[1], b[2]); }
  i = 9; a[i] = a[j] = a[k] = 11; r.push(Array.prototype.join.call(a)); i = 0; var big = 5n; try { a[i] = c[j] = plain[k] = big; } catch (e) { r.push(e.constructor.name, String(plain[2]), c[1], a[0]); }
  // captured locals changed by the inner store's conversion
  var ca = new Uint8Array(2), cb = new Uint8Array(2), ci = 0; var cv = { valueOf: function () { ca = cb; ci = 1; return 9; } }; var cz = [0];
  ca[ci] = cz[ci] = cv; r.push(Array.prototype.join.call(ca), Array.prototype.join.call(cb), JSON.stringify(cz)); (function () { return ca + ci; })();
  // statement value dropped / kept inside expressions and calls
  function id(q) { return q; } r.push(id(a[i] = c[j] = 77), a[0], c[1]); var t = [a[i], c[j], (a[k] = 5), a[k]]; r.push(t.join("/"));
  p(r); })();
(function () { var r = [];
  // try / catch / finally around the element ops, with values on the stack
  var a = new Float64Array(3), i = 0, u, w = 2.5;
  try { a[i] = w; var g = u[i]; r.push("no"); } catch (e) { r.push(e.constructor.name, a[0]); } finally { i = 1; a[i] = w; }
  function f(x, y) { return x + ":" + y; }
  try { r.push(f(a[i], u[i])); } catch (e) { r.push("c2 " + e.message); }
  try { r.push(f("k", a[i] = u[i] = w)); } catch (e) { r.push("c3 " + e.message, a[1]); }
  var acc = 0; for (var q = 0; q < 5; q++) { try { acc += a[q] === undefined ? 100 : a[q]; if (q == 3) u[q] = a[q]; } catch (e) { acc += 1000; } } r.push(acc);
  var gen = (function* () { var ga = new Int16Array(3), gi = 0; while (gi < 3) { ga[gi] = yield ga[gi]; gi++; } return Array.prototype.join.call(ga); })();
  r.push(gen.next().value, gen.next(5).value, gen.next(6).value, gen.next(70000).value);
  p(r); })();
(function () { var r = []; var a = [1, 2, 3], b = [0, 0, 0], i = 0, j = 1, o1 = { n: 1 }, x;
  // dense Array overwrites on locals: last reference, shared, self, kind changes, the kept value, holes and appends
  a[i] = o1; a[i] = { n: 2 }; a[i] = a[i]; r.push(JSON.stringify(a));
  a[j] = 1.5; a[j] = "s"; x = (a[i] = b[j] = o1); r.push(x === o1, a[0] === b[1], JSON.stringify(b));
  var d = [1, 2, 3]; d[i] = 2.5; d[j] = -0; r.push(Object.is(d[1], -0), d.join()); d[j] = undefined; d[i] = null; r.push(JSON.stringify(d));
  var h = [1, , 3]; j = 1; h[j] = 5; var e = []; i = 0; e[i] = 1; i = 5; e[i] = 2; r.push(JSON.stringify(h), e.length);
  var objs = []; for (var q = 0; q < 4; q++) objs.push({ q: q }); for (var q = 0; q < 4; q++) { var t = objs[q]; objs[q] = { q: t.q * 2 }; } r.push(JSON.stringify(objs));
  var s2 = [[1], [2]]; i = 0; j = 1; s2[i] = s2[j] = s2[i]; r.push(JSON.stringify(s2), s2[0] === s2[1]);
  var args = (function () { var g = arguments, z = 0, w = 9; g[z] = w; var y = g[z]; return y + ":" + arguments.length; })(1, 2); r.push(args);
  var sealed = Object.seal([1, 2]); i = 0; var nv = 7; sealed[i] = nv; i = 2; sealed[i] = nv; r.push(JSON.stringify(sealed));
  var ro = [1, 2]; Object.defineProperty(ro, 0, { writable: false }); i = 0; ro[i] = nv; i = 1; ro[i] = nv; r.push(JSON.stringify(ro));
  var acc = [1, 2]; Object.defineProperty(acc, 1, { get: function () { return "G"; }, set: function (v) { r.push("S" + v); } }); i = 1; acc[i] = nv; var gv = acc[i]; r.push(gv);
  p(r); })();
out.join("|");
"""#

    static let expected = #"""
Uint8ClampedArray:0,1,0,127,128,255,255,255,0,255,255,255,0,2,2,0,0,255,255,255,0,0,255,0,0|Int8Array:0,1,-1,127,-128,-1,0,44,-44,-1,0,-1,0,1,2,0,0,-1,0,0,0,0,0,0,0|Uint8Array:0,1,255,127,128,255,0,44,212,255,0,255,0,1,2,0,0,255,0,0,0,0,0,0,0|Int16Array:0,1,-1,127,128,255,256,300,-300,-1,0,-1,0,1,2,0,0,-1,0,0,0,0,0,0,0|Uint16Array:0,1,65535,127,128,255,256,300,65236,65535,0,65535,0,1,2,0,0,65535,0,0,0,0,0,0,0|Int32Array:0,1,-1,127,128,255,256,300,-300,65535,65536,2147483647,-2147483648,1,2,0,0,-1,0,0,0,0,0,0,0|Uint32Array:0,1,4294967295,127,128,255,256,300,4294966996,65535,65536,2147483647,2147483648,1,2,0,0,4294967295,0,0,0,0,0,0,0|Float32Array:0,1,-1,127,128,255,256,300,-300,65535,65536,2147483648,-2147483648,1.5,2.5,-0.5,0.10000000149011612,4294967296,4294967296,Infinity,-Infinity,NaN,Infinity,-Infinity,-0|Float64Array:0,1,-1,127,128,255,256,300,-300,65535,65536,2147483647,-2147483648,1.5,2.5,-0.5,0.1,4294967295,4294967296.5,1e+40,-1e+40,NaN,Infinity,-Infinity,-0|300.75,-7,255,255,255,0|300.75,-7,44,44,44,-7|300.75,-7,44,44,44,249|300.75,-7,300,300,300,-7|300.75,-7,300,300,300,65529|300.75,-7,300,300,300,-7|300.75,-7,300,300,300,4294967289|300.75,-7,300.75,300.75,300.75,-7|300.75,-7,300.75,300.75,300.75,-7|undefined,undefined,undefined,undefined,7,8,undefined,undefined,undefined,undefined,undefined,undefined,0/1/2/01/x,5,5|undefined,undefined,undefined,undefined,7,8,undefined,undefined,undefined,undefined,undefined,undefined,0/1/2/01/x,5,5|undefined,undefined,undefined,undefined,7,8,undefined,undefined,undefined,undefined,undefined,undefined,0/1/2/01/x,5,5|["undefined","undefined","0"]|[200,255,1,0,["vo","TypeError","TypeError","oob-vo"]]|["TypeError","TypeError","5n","-1n","0n","18446744073709551615n","0n","undefined","undefined"]|["1.099609375","Infinity","NaN","4294967295","2147483648"]|["NaN","NaN","7fc00000","7ff80000","16777216","Infinity","0","-0"]|[0,0,2,1,10,11,12,13,0,0,0,0,0,0,0,0,13,null,2826,null,4,3]|[8,4,3,8,2055,6,0,2,"undefined","undefined","undefined","1541",11,"undefined",12,4,5,10,0,0,1,1,1,0,"undefined","2","undefined","2"]|[4,0,"undefined","undefined",0,3,0,"undefined",0]|["5:5","2:2","5:5","5:5","3:3","5:5","5:5","undefined","1:1","1:1","4:4","5:5","2:2","2:2",8,"6:6","5:5","7:7","3:3","4:4","6:6",1.25,"TypeError","0:0","0:0"]|[2815,47.57727043910658,2015,"0,0,0,0,4,4,4,23,39,39,39,59"]|["o","k","v","o","k",4464,"TypeError","TypeError","undefined","b"]|["1","undefined","undefined","hole-proto",5,"s",3,"undefined","undefined","function",1,"getter","undefined","é","undefined",7,"TypeError: undefined is not an object (evaluating 'q[w]')","TypeError: null is not an object (evaluating 'q[w]')","TypeError: undefined is not an object (evaluating 'q[w] = v')","TypeError: null is not an object (evaluating 'q[w] = v')","key-toString",1,"TypeError: undefined is not an object (evaluating 'q[w]')","RangeError: key boom"]|[7,"[1,\"v\",3,\"v\",null,null,\"v\"]","{\"4\":\"v\",\"name\":\"v\"}","set:v",1,"TypeError: Attempted to assign to readonly property.","TypeError: Attempted to assign to readonly property.",2,"set 1=2;get 1","abc",5]|["255,255,255,0",300.5,300.5,44,255,300.5,3,10,9,8,"second",10,44,1,"10,11,11,0","TypeError","5",44,10,"0,0","0,0","[{}]",77,77,77,"77/77/5/5"]|["TypeError",2.5,"c2 undefined is not an object (evaluating 'u[i]')","c3 undefined is not an object (evaluating 'u[i] = w')",2.5,1205,0,0,0,"5,6,4464"]|["[{\"n\":2},2,3]",true,true,"[0,{\"n\":1},0]",true,"2.5,0,3","[null,null,3]","[1,5,3]",6,"[{\"q\":0},{\"q\":2},{\"q\":4},{\"q\":6}]","[[1],[1]]",true,"9:2","[7,2]","[1,7]","S7","G"]
"""#
}
