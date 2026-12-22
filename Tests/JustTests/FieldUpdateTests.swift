// FieldUpdateTests.swift — PERF-FIELD-UPD: the field update prefix (an `evalOp` with a JustFieldUpd sub word) in front of `L.f ar= x` (L a local; x a constant, a
// local / argument / int, `M.g`, `M.g ar2 K` or `M.g ar2 r`: JustFieldUpd). Each row runs its statements several
// times (the first run fills the caches, the later ones take the prefix's number path) and then, or instead, a case
// the prefix must leave to the statement's own instructions: int overflow, -0, strings, BigInt, valueOf order,
// accessors, a read on the prototype, an add transition, many shapes, an out-of-line slot, frozen objects, null /
// undefined / primitive bases (of L and of M), a proxy, a getter on the right that changes L.f or L's shape, a
// base reassigned by its own right-hand side, a throw in the middle, a jump into the middle. Rows whose statements
// get no prefix (an argument or `this` base, a call on the right) pin the neighbouring shapes.
// Expected = the system jsc's output for the same file. Run with every pass on, and with JUST_FUSE=0 (no prefix),
// JUST_BORROW=0 and all passes off. JUST_POISON=1 runs on a poisoning heap.

import XCTest
import Foundation
@testable import Just

final class FieldUpdateTests: XCTestCase {

    static let table = #"""
var out = [];
function row(name, f) { var r; try { r = String(f()) } catch (e) { r = e.constructor.name + ": " + e.message } out.push(name + " = " + r) }
var log = [];
function mk(n) { var a = []; for (var i = 0; i < n; i++) a.push({ x: i, y: i * 0.5, vx: 1, vy: -1 }); return a }
row("physics", function () { var s = 0, ps = mk(50); for (var k = 0; k < 40; k++) for (var i = 0; i < ps.length; i++) { var p = ps[i]; p.vy += 0.1; p.x += p.vx * 0.016; p.y += p.vy * 0.016; if (p.y > 10) { p.y = 10; p.vy = -p.vy * 0.9 } s += Math.sqrt(p.x * p.x + p.y * p.y) } return s });
row("ops", function () { var p = { a: 7, b: 2.5, c: 12, d: 9, e: 3, f: 10 }, q = 3; for (var i = 0; i < 5; i++) { p.a += q; p.b -= q; p.c *= q; p.d &= 13; p.e |= q + 4; p.f ^= q; p.a -= 0.25; p.b *= 1.5; p.c += 2 } return [p.a, p.b, p.c, p.d, p.e, p.f].join() });
row("overflow", function () { var p = { n: 2147483640, m: -2147483640, k: 65536 }; for (var i = 0; i < 12; i++) { p.n += 1; p.m -= 1; p.k *= 4 } return [p.n, p.m, p.k].join() });
row("negzero", function () { var p = { z: 0, w: 0 }, m = -1; for (var i = 0; i < 3; i++) { p.z *= m; p.w *= -1 } return [1 / p.z, 1 / p.w].join() });
row("strings", function () { var p = { s: "a", t: 1 }, u = "x"; for (var i = 0; i < 4; i++) { p.s += u; p.t += u; p.s += 1 } return p.s + "|" + p.t });
row("undefined", function () { var p = { a: 1 }; for (var i = 0; i < 3; i++) { p.nope += 1; p.a += undefined } return p.nope + "|" + p.a });
row("bigint", function () { var p = { b: 10n }, o = 5n; for (var i = 0; i < 3; i++) { p.b += o; p.b *= o } return p.b });
row("bigint mix", function () { var p = { b: 10n }, o = 1; for (var i = 0; i < 3; i++) p.b += o; return p.b });
row("valueOf order", function () { log = []; var p = { v: { valueOf: function () { log.push("L"); return 2 } } }, r = { valueOf: function () { log.push("R"); return 5 } }; var keep = p.v; for (var i = 0; i < 3; i++) { p.v = keep; p.v += r } return p.v + "|" + log.join("") });
row("accessor", function () { log = []; var st = 1; var p = { get x() { log.push("g"); return st }, set x(v) { log.push("s" + v); st = v } }, q = 2; for (var i = 0; i < 3; i++) { p.x += q; p.x *= 1.5 } return st + "|" + log.join(",") });
row("getter only", function () { var p = { get x() { return 4 } }, q = 2; for (var i = 0; i < 3; i++) p.x += q; return p.x });
row("getter only strict", function () { "use strict"; var p = { get x() { return 4 } }, q = 2; for (var i = 0; i < 3; i++) p.x += q; return p.x });
row("rhs changes field", function () { var p = { x: 1, get g() { this.x = 100; return 5 } }; for (var i = 0; i < 3; i++) p.x += p.g; return p.x });
row("rhs changes shape", function () { var r = []; for (var i = 0; i < 4; i++) { var p = { x: 1, y: 2 }; Object.defineProperty(p, "g", { get: function () { delete this.x; return 5 }, configurable: true }); p.x += p.g; r.push(p.x, Object.keys(p).join("")) } return r.join() });
row("proto read own write", function () { var proto = { x: 10 }, r = 0; for (var i = 0; i < 4; i++) { var p = Object.create(proto); p.x += i; p.x += 0.5; r += p.x } return r + "|" + proto.x });
row("delete then add", function () { var p = { x: 1, y: 2 }, r = []; for (var i = 0; i < 4; i++) { delete p.x; p.x += 1; r.push(p.x); p.x = i; p.x += 1; r.push(p.x) } return r.join() });
row("poly shapes", function () { var a = [{ x: 1 }, { y: 0, x: 2 }, { z: 0, y: 0, x: 3 }, { x: 4, q: 1 }, { w: 1, x: 5.5 }, { v: 1, u: 2, x: 6 }, { t: 1, x: 7 }], s = 0; for (var k = 0; k < 6; k++) for (var i = 0; i < a.length; i++) { var p = a[i]; p.x += k; p.x *= 1.25; s += p.x } return s });
row("out of line slot", function () { var p = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10 }, q = 2; for (var k = 0; k < 4; k++) { p.j += q; p.i *= 0.5; p.a += p.j } return [p.a, p.i, p.j].join() });
row("frozen", function () { var p = Object.freeze({ x: 1 }), q = 2; for (var i = 0; i < 3; i++) { p.x += q; p.x *= 2.5 } return p.x });
row("frozen strict", function () { "use strict"; var p = Object.freeze({ x: 1 }), q = 2; for (var i = 0; i < 3; i++) p.x += q; return p.x });
row("frozen strict const", function () { "use strict"; var p = Object.freeze({ x: 1 }); for (var i = 0; i < 3; i++) p.x *= 2.5; return p.x });
row("freeze midway", function () { var p = { x: 1 }, q = 2; for (var i = 0; i < 6; i++) { if (i == 3) Object.freeze(p); p.x += q; p.x += 0.5 } return p.x });
row("null base", function () { var p = null, q = 1; p.x += q; return 1 });
row("undefined base", function () { var p, q = 1; for (var i = 0; i < 2; i++) p.x *= 2.5; return 1 });
row("null base plain", function () { var p = null, a = 1, b = 2; p.x = a + b; return 1 });
row("number base", function () { var p = 5, q = 1; for (var i = 0; i < 3; i++) { p.x += q; p.x *= 2.5 } return p + "|" + p.x });
row("number base strict", function () { "use strict"; var p = 5, q = 1; for (var i = 0; i < 3; i++) p.x += q; return p });
row("string base", function () { var p = "abc", q = 1; for (var i = 0; i < 3; i++) p.length += q; return p.length });
row("string base strict", function () { "use strict"; var p = "abc", q = 1; p.length += q; return p.length });
row("primitive setter", function () { log = []; Object.defineProperty(Number.prototype, "acc", { get: function () { return 3 }, set: function (v) { log.push(typeof this + v) }, configurable: true }); var p = 5, q = 2; for (var i = 0; i < 2; i++) p.acc += q; delete Number.prototype.acc; return log.join() });
row("proxy", function () { log = []; var t = { x: 1 }; var p = new Proxy(t, { get: function (o, k) { log.push("get " + String(k)); return o[k] }, set: function (o, k, v) { log.push("set " + String(k) + "=" + v); o[k] = v; return true } }), q = 2; for (var i = 0; i < 2; i++) { p.x += q; p.x *= 1.5 } return t.x + "|" + log.join(",") });
row("base reassigned in rhs", function () { var a = { x: 1 }, b = { x: 100 }, p = a; for (var i = 0; i < 3; i++) { p = a; p.x += (p = b, 5) } return a.x + "|" + b.x });
row("base reassigned by closure", function () { var a = { x: 1 }, b = { x: 100 }, p = a; function sw() { p = b; return 5 } for (var i = 0; i < 3; i++) { p = a; p.x += sw() } return a.x + "|" + b.x });
row("base dropped in rhs", function () { var r = 0; for (var i = 0; i < 4; i++) { var p = { x: i }, keep = null; p.x += (keep = p, p = null, 2.5); r += keep.x } return r });
row("temporary base", function () { var r = 0, a = 2, b = 3; function t() { return { x: 1.5 } } for (var i = 0; i < 4; i++) { t().x += a; t().x = a * b; r += (t().x *= 2.5) } return r });
row("old value freed", function () { var p = { x: null }, a = 2, b = 3, r = []; for (var i = 0; i < 4; i++) { p.x = { big: [1, 2, 3] }; p.x = a + b; r.push(p.x); p.x = "str" + i; p.x = a * 2.5; r.push(p.x); p.x = [i]; p.x += a; r.push(p.x) } return r.join() });
row("plain store", function () { var p = { x: 0, y: 0, z: 0 }, a = 3, b = 4.5, o = { k: 2 }; for (var i = 0; i < 4; i++) { p.x = a + b; p.y = p.x * o.k; p.z = a - 0.5; p.x = p.z ^ a } return [p.x, p.y, p.z].join() });
row("plain store strings", function () { var p = { x: 0 }, a = "a", b = 4.5; for (var i = 0; i < 4; i++) { p.x = a + b; p.x = p.x + i } return p.x });
row("conditional rhs", function () { var p = { x: 0, y: 1 }, r = 0; for (var i = 0; i < 8; i++) { p.x += i & 1 ? 1.5 : 2; p.y = r + (i & 2 ? 1 : p.x); r += p.y } return [p.x, p.y, r].join() });
row("branch into statement", function () { var p = { x: 0 }, q = 1; for (var i = 0; i < 8; i++) { if (i & 1) q = 2.5; else q = 1; p.x += q; if (i & 2) continue; p.x *= 2 } return p.x });
row("rhs throws", function () { var p = { x: 1 }, n = 0, bad = { get g() { throw new RangeError("boom" + n) } }, a = 2; for (var i = 0; i < 6; i++) { try { p.x += i & 1 ? bad.g : a; p.x = a + (i & 2 ? bad.g : 1) } catch (e) { n++ } } return p.x + "|" + n });
row("setter throws", function () { var n = 0, p = { get x() { return 1 }, set x(v) { throw new RangeError("set" + v) } }, q = 2, m = ""; for (var i = 0; i < 3; i++) { try { p.x += q } catch (e) { n++; m = e.message } try { p.x *= 2.5 } catch (e) { n++; m += e.message } } return n + m });
row("captured local", function () { var p = { x: 1 }, q = 2; function peek() { return p.x } for (var i = 0; i < 4; i++) { p.x += q; p.x *= 1.5 } return peek() });
row("let and const", function () { const ps = mk(6); let s = 0; for (let k = 0; k < 5; k++) for (const p of ps) { p.vy += 0.1; p.y += p.vy * 0.5; s += p.y } return s });
row("argument base", function () { function step(p, dt) { p.x += p.vx * dt; p.y += dt; p.vx *= 0.5; return p.x } var p = { x: 0, y: 0, vx: 8 }, r = 0; for (var i = 0; i < 5; i++) r += step(p, 0.25); return r + "|" + p.y });
row("this base", function () { function P() { this.x = 1; this.v = 2 } P.prototype.step = function (dt) { this.x += this.v * dt; this.v *= 0.5; this.x -= 0.125; return this.x }; var p = new P(), r = 0; for (var i = 0; i < 5; i++) r += p.step(0.5); return r });
row("nested base", function () { var o = { p: { x: 1 } }, q = 2; for (var i = 0; i < 4; i++) { o.p.x += q; o.p.x *= 1.5 } return o.p.x });
row("value of statement", function () { var p = { x: 1 }, q = 2, r = 0; for (var i = 0; i < 4; i++) { r += (p.x += q); r += (p.x *= 0.5) } return r });
row("array length", function () { var a = [1, 2, 3], q = 2; for (var i = 0; i < 3; i++) a.length += q; return a.length });
row("typed length", function () { var a = new Uint8Array(4), q = 2; for (var i = 0; i < 3; i++) a.length += q; return a.length });
row("function base", function () { function f() {} var q = 2; f.n = 1; for (var i = 0; i < 3; i++) { f.n += q; f.n *= 1.5 } return f.n });
row("global base", function () { globalThis.gg = { x: 1 }; var q = 2; for (var i = 0; i < 3; i++) { gg.x += q; gg.x *= 1.5 } var r = gg.x; delete globalThis.gg; return r });
row("nan and infinity", function () { var p = { a: Infinity, b: 0 / 0, c: 1e308 }, q = 1e308; for (var i = 0; i < 3; i++) { p.a -= q; p.b += q; p.c += q; p.c *= 10 } return [p.a, p.b, p.c].join() });
row("symbol operand", function () { var p = { x: 1 }, q = Symbol("s"); p.x += q; return p.x });
row("kinds", function () { var P = { n: 1, d: 0.5 }, q = { m: 3, e: 1.25 }, a = 2, b = 0.75; function g(d) { var p = P; p.n += d; p.d -= d; return p.n } for (var i = 0; i < 6; i++) { var p = P; p.n += 1; p.n += a; p.n -= q.m; p.n += q.m * 3; p.n += q.m * a; p.d += q.e * 2.5; p.d += q.e * b; p.d *= b; p.d -= 0.125; p.n += q.e; p.d += q.m; g(i); g(0.5) } return P.n + "|" + P.d });
row("kinds overflow", function () { var p = { n: 2147483000, m: 1 }, q = { m: 2147483647, k: 65536 }, a = 65536, r = []; for (var i = 0; i < 4; i++) { p.n += q.m; r.push(p.n); p.m += q.k * a; r.push(p.m); p.m += q.m * 2; r.push(p.m); p.n -= 2147483647; p.n += 2147483647; r.push(p.n) } return r.join() });
row("kinds negzero", function () { var p = { z: 0, y: 0 }, q = { m: -1, o: 0 }, a = -1, r = []; for (var i = 0; i < 3; i++) { p.z *= q.m; r.push(1 / p.z); p.y += q.o * a; r.push(1 / p.y); p.y = 0; p.z = 0 } return r.join() });
row("kinds bit ops", function () { var p = { x: 0x7f0f, y: 1.9 }, q = { m: 0x3c3c, e: 2.75 }, a = 5, r = []; for (var i = 0; i < 3; i++) { p.x &= q.m; p.x |= q.m * 2; p.x ^= a; p.y |= q.e; p.y ^= q.e * 3.5; p.x &= 0xfff0 | i; r.push(p.x, p.y) } return r.join() });
row("big constants", function () { var p = { x: 1, y: 2, z: 3 }; for (var i = 0; i < 3; i++) { p.x += 4294967296; p.y *= 1e10; p.z -= 2147483648.5 } return [p.x, p.y, p.z].join() });
row("field rhs string", function () { var p = { x: 1 }, q = { m: "s" }, a = 2; for (var i = 0; i < 3; i++) { p.x += q.m; p.x += q.m * a; q.m = i } return p.x });
row("field rhs null", function () { var p = { x: 1 }, q = { m: 1 }, n = 0; for (var i = 0; i < 4; i++) { if (i == 2) q = null; p.x += q.m; n++ } return n });
row("field rhs undefined const", function () { var p = { x: 1 }, q; p.x += q.m * 2.5; return 1 });
row("field rhs primitive", function () { Number.prototype.pm = 4; var p = { x: 1 }, q = 7, a = 2; for (var i = 0; i < 3; i++) { p.x += q.pm; p.x += q.pm * a; p.x += q.pm * 0.5 } delete Number.prototype.pm; return p.x });
row("field rhs getter", function () { log = []; var p = { x: 1 }, q = { get m() { log.push("m" + p.x); p.x = 50; return 2 } }, a = 3; for (var i = 0; i < 3; i++) { p.x += q.m; p.x += q.m * a; p.x += q.m * 1.5 } return p.x + "|" + log.join() });
row("field rhs getter reshapes", function () { var r = []; for (var i = 0; i < 4; i++) { var p = { x: 1, y: 2 }, q = {}; Object.defineProperty(q, "m", { get: function () { delete p.x; p.z = 1; return 5 } }); p.x += q.m * 2.5; r.push(p.x, Object.keys(p).join("")) } return r.join() });
row("field rhs proto", function () { var proto = { m: 4 }, q = Object.create(proto), p = { x: 1 }, a = 2; for (var i = 0; i < 4; i++) { p.x += q.m; p.x += q.m * a; if (i == 1) q.m = 10; if (i == 2) proto.m = 100 } return p.x });
row("same object", function () { var p = { x: 1.5, v: 2 }; for (var i = 0; i < 5; i++) { p.x += p.x * 2; p.x += p.v; p.v += p.v * 0.5; p.x -= p.x } return p.x + "|" + p.v });
row("ref not a number", function () { var p = { x: 1 }, a = "s", b = { valueOf: function () { return 4 } }, c; for (var i = 0; i < 3; i++) { p.x += a; p.x += b; a = i; p.x += c; c = 1 } return p.x });
row("ref argument", function () { function g(p0, d, e) { var p = p0; p.x += d; p.x += p.v * e; p.x += e * d; return p.x } var o = { x: 1, v: 3 }, r = []; r.push(g(o, 1, 2), g(o, 0.5, 0.25), g(o, "s", 2), g(o, 1), g(o, 1, 2)); return r.join() });
row("accessor base kinds", function () { log = []; var st = 1; var p = { get x() { log.push("g"); return st }, set x(v) { log.push("s" + v); st = v } }, q = { m: 2 }, a = 3; for (var i = 0; i < 2; i++) { p.x += 1; p.x += a; p.x += q.m; p.x += q.m * a; p.x += q.m * 0.5 } return st + "|" + log.join("") });
row("proto read kinds", function () { var proto = { x: 10 }, q = { m: 2 }, a = 3, r = 0; for (var i = 0; i < 4; i++) { var p = Object.create(proto); p.x += q.m * a; p.x += q.m; p.x += a; p.x += 1; r += p.x } return r + "|" + proto.x });
row("frozen kinds strict", function () { "use strict"; var p = Object.freeze({ x: 1 }), q = { m: 2 }, n = 0; for (var i = 0; i < 4; i++) { try { p.x += q.m * 2.5 } catch (e) { n++ } try { p.x += q.m } catch (e) { n++ } } return n + "|" + p.x });
row("null base kinds", function () { var p = { x: 1 }, q = { m: 2 }, a = 3, n = 0, m = ""; for (var i = 0; i < 4; i++) { if (i == 3) p = null; try { p.x += q.m * a; n++; p.x += q.m * 0.5; n++; p.x += a; n++ } catch (e) { m = e.message } } return n + m });
row("string field", function () { var p = { x: "a" }, q = { m: 2 }, a = 3; for (var i = 0; i < 3; i++) { p.x += q.m * a; p.x += q.m; p.x += a; p.x += 1; p.x += 0.5 } return p.x });
row("poly kinds", function () { var a = [{ x: 1, v: 1 }, { v: 2, x: 2 }, { z: 0, x: 3, v: 3 }, { x: 4, q: 1, v: 0.5 }, { w: 1, v: 1.5, x: 5.5 }, { v: 1, u: 2, x: 6 }], s = 0, dt = 0.5; for (var k = 0; k < 6; k++) for (var i = 0; i < a.length; i++) { var p = a[i]; p.x += p.v * dt; p.x += p.v * 0.25; p.v += 0.125; p.x -= p.v; s += p.x } return s });
out.join("\n")
"""#

    /// The system jsc's output for `table` (one line per row).
    static let expected = #"""
physics = 52358.60036737275
ops = 20.75,-40.359375,3158,9,7,9
overflow = 2147483652,-2147483652,1099511627776
negzero = -Infinity,-Infinity
strings = ax1x1x1x1|1xxxx
undefined = NaN|NaN
bigint = 2025
bigint mix = TypeError: Invalid mix of BigInt and other type in addition.
valueOf order = 7|LRLRLR
accessor = 17.625|g,s3,g,s4.5,g,s6.5,g,s9.75,g,s11.75,g,s17.625
getter only = 4
getter only strict = TypeError: Attempted to assign to readonly property.
rhs changes field = 16
rhs changes shape = 6,yx,6,yx,6,yx,6,yx
proto read own write = 48|10
delete then add = NaN,1,NaN,2,NaN,3,NaN,4
poly shapes = 796.3824462890625
out of line slot = 61,0.5625,18
frozen = 1
frozen strict = TypeError: Attempted to assign to readonly property.
frozen strict const = TypeError: Attempted to assign to readonly property.
freeze midway = 8.5
null base = TypeError: null is not an object (evaluating 'p.x')
undefined base = TypeError: undefined is not an object (evaluating 'p.x')
null base plain = TypeError: null is not an object (evaluating 'p.x = a + b')
number base = 5|undefined
number base strict = TypeError: Attempted to assign to readonly property.
string base = 3
string base strict = TypeError: Attempted to assign to readonly property.
primitive setter = object5,object5
proxy = 9.75|get x,set x=3,get x,set x=4.5,get x,set x=6.5,get x,set x=9.75
base reassigned in rhs = 16|100
base reassigned by closure = 16|100
base dropped in rhs = 16
temporary base = 15
old value freed = 5,5,02,5,5,12,5,5,22,5,5,32
plain store = 1,15,2.5
plain store strings = a4.53
conditional rhs = 14,323,645
branch into statement = 62.5
rhs throws = 3|4
setter throws = 6set3set2.5
captured local = 29.4375
let and const = 2.9999999999999973
argument base = 16.125|1.25
this base = 11.1875
nested base = 29.4375
value of statement = 21.1875
array length = 9
typed length = 4
function base = 17.625
global base = 17.625
nan and infinity = Infinity,NaN,Infinity
symbol operand = TypeError: Cannot convert a symbol to a number
kinds = 116.5|7.0689239501953125
kinds overflow = 4294966647,4294967297,8589934591,4294966647,6442450294,12884901887,17179869181,6442450294,8589933941,21474836477,25769803771,8589933941,10737417588,30064771067,34359738361,10737417588
kinds negzero = -Infinity,Infinity,-Infinity,Infinity,-Infinity,Infinity
kinds bit ops = 31856,10,31857,3,31856,10
big constants = 12884901889,2e+30,-6442450942.5
field rhs string = 1sNaN0012
field rhs null = TypeError: null is not an object (evaluating 'q.m')
field rhs undefined const = TypeError: undefined is not an object (evaluating 'q.m')
field rhs primitive = 43
field rhs getter = 34|m1,m3,m9,m12,m14,m20,m23,m25,m31
field rhs getter reshapes = 13.5,yzx,13.5,yzx,13.5,yzx,13.5,yzx
field rhs proto = 85
same object = 0|15.1875
ref not a number = 1s4undefined041141
ref argument = 10,11.375,11.375s6NaN,11.375s6NaN1NaNNaN,11.375s6NaN1NaNNaN162
accessor base kinds = 27|gs2gs5gs7gs13gs14gs15gs18gs20gs26gs27
proto read kinds = 88|10
frozen kinds strict = 8|1
null base kinds = 9null is not an object (evaluating 'p.x')
string field = a62310.562310.562310.5
poly kinds = 59.4375
"""#

    private func run(_ src: String, _ passes: JustPassSwitches) -> String {
        var o = JustPassesOff.options(passes); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        guard let entry = try? JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code else { return "compile" }
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return "throws " + justExceptionText(h) }
        let t = justDisplay(v); justFree(h, v); return t
    }

    private func dump(_ src: String, _ passes: JustPassSwitches) -> String {
        var o = JustPassesOff.options(passes)
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var out = ""
        _ = try? JustNewFront.compileScript(src, heap: h, dump: true, dumpOut: &out)
        return out
    }

    func testTableMatchesJscWithAndWithoutThePrefix() {
        var off = JustPassSwitches(); off.fuse = false
        var noBorrow = JustPassSwitches(); noBorrow.borrow = false
        for (name, p) in [("fused", JustPassSwitches()), ("JUST_FUSE=0", off), ("JUST_BORROW=0", noBorrow), ("all off", JustPassSwitches.none)] {
            let got = run(Self.table, p).split(separator: "\n", omittingEmptySubsequences: false)
            let want = Self.expected.split(separator: "\n", omittingEmptySubsequences: false)
            XCTAssertEqual(got.count, want.count, name)
            for (g, w) in zip(got, want) where g != w { XCTFail("\(name): \(g)  !=  jsc \(w)") }
        }
    }

    /// The prefix is in the compiled code for each of the five forms (otherwise the table would not reach its
    /// arm), directly in front of the statement it stands for, and absent with fusion off or for other shapes.
    func testPrefixIsEmittedForTheFiveForms() {
        let forms = ["q.x += 2.5", "q.x -= a", "q.x *= b", "q.x += 7", "q.x += r.y", "q.x += r.y * 0.5", "q.x += r.y * a", "q.x ^= r.y + 3"]
        let src = "function f(p, r0, a) { var q = p, r = r0, b = a; " + forms.joined(separator: "; ") + "; q.x /= a; q.x += f(); q.x += r.y / a; p.x += a; return q }"
        let lines = dump(src, JustPassSwitches()).split(separator: "\n").map { $0.split(separator: " ").dropFirst().map(String.init) }
        let hits = lines.indices.filter { lines[$0].first == "evalOp" && (Int32(lines[$0][1]) ?? 0) < 0 }
        XCTAssertEqual(hits.count, forms.count, "\(lines)")
        let K = JustFieldUpd.self
        let want: [(Int32, [String])] = [
            (K.constant, ["getLoc", "dup", "getField", "arithConst", "putField"]),
            (K.ref | 1 << K.arShift | 1 << K.refShift, ["getLoc", "dup", "getField", "getArgB", "sub", "putField"]),
            (K.ref | 2 << K.arShift, ["getLoc", "dup", "getField", "getLocB", "mul", "putField"]),
            (K.ref | 2 << K.refShift, ["getLoc", "dup", "getField", "pushInt", "add", "putField"]),
            (K.field, ["getLoc", "dup", "getField", "getLocField", "add", "putField"]),
            (K.fieldConst | 2 << K.ar2Shift, ["getLoc", "dup", "getField", "getLocField", "arithConst", "add", "putField"]),
            (K.fieldRef | 2 << K.ar2Shift | 1 << K.refShift, ["getLoc", "dup", "getField", "getLocField", "getArgB", "mul", "add", "putField"]),
            (K.fieldRef | 5 << K.arShift | 2 << K.refShift, ["getLoc", "dup", "getField", "getLocField", "pushInt", "add", "bxor", "putField"]),
        ]
        let words = ["getLoc": 2, "getLocB": 2, "getArgB": 2, "pushInt": 2, "dup": 1, "getField": 3, "putField": 3, "getLocField": 4, "arithConst": 4,
                     "add": 1, "sub": 1, "mul": 1, "bxor": 1]
        for (h, w) in zip(hits, want) {
            XCTAssertEqual(lines[h][1], String(K.flag | w.0), "\(w.1)")
            XCTAssertEqual(Int(lines[h][2]), 3 + w.1.reduce(0) { $0 + words[$1]! }, "\(w.1)")   // putField's cache word, counted from the prefix
            XCTAssertEqual(lines[(h + 1)...].prefix(w.1.count).map { $0[0] }, w.1)
        }
        var off = JustPassSwitches(); off.fuse = false
        XCTAssertFalse(dump(src, off).contains("evalOp"))
    }

    /// A handler's unwind with a prefix in the code: the statement's ops keep their borrow marks behind the prefix
    /// (a borrowed operand under a throwing `add` is not freed by the unwinder), and the prefix never throws.
    func testThrowBehindThePrefixKeepsBorrowedOperands() {
        let src = """
        function f(p0, a, bad) { var p = p0, n = 0; for (var i = 0; i < 40; i++) { var b = i & 1 ? bad : 1, c = i & 2 ? bad : a; try { p.x += b; p.x += p.k * c; p.y += c } catch (e) { n++ } } return n + "|" + a.tag + "|" + p.x + "|" + p.y }
        var bad = { valueOf: function () { throw new RangeError("v") } };
        var a = { tag: "kept", valueOf: function () { return 2 } };
        f({ x: 0, y: 0, k: 1 }, a, bad)
        """
        var off = JustPassSwitches(); off.fuse = false
        XCTAssertEqual(run(src, JustPassSwitches()), "30|kept|40|20")
        XCTAssertEqual(run(src, off), "30|kept|40|20")
    }

    /// One site, several receiver shapes: the store goes through the write cache's polymorphic entries (the same
    /// own-slot store as putField's miss), and a string field, a frozen object and an accessor take the ordinary
    /// ops. Expected text is jsc's.
    func testSeveralShapesAtOneSite() {
        let src = """
        function upd(p, d) { p.x += d; p.y += p.x * 0.5; p.n += 1; }
        var a = { x: 1, y: 2, n: 0 }, b = { y: 2, x: 1, n: 0 }, c = { n: 0, q: 7, x: 1.5, y: 2 }, s = { x: "s", y: 1, n: 0 };
        var fz = Object.freeze({ x: 1, y: 2, n: 0 });
        var acc = { n: 0, y: 0, get x() { return 3; }, set x(v) { this.n += v; } };
        for (var i = 0; i < 50; i++) { upd(a, 1); upd(b, 2); upd(c, 0.25); upd(s, i); upd(fz, 1); upd(acc, 1); }
        [a.x, a.y, a.n, b.x, b.y, b.n, c.x, c.y, c.n, s.x.length, s.y, s.n, fz.x, fz.y, fz.n, acc.x, acc.y, acc.n].join("|")
        """
        let want = "51|664.5|50|101|1302|50|14|198.875|50|91|NaN|50|1|2|0|3|75|250"
        var off = JustPassSwitches(); off.fuse = false
        XCTAssertEqual(run(src, JustPassSwitches()), want)
        XCTAssertEqual(run(src, off), want)
    }
}
