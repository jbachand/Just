// PerfFieldQuickTests — PERF-FIELD-QUICK: the quickened reads, the push site and the plain call must answer exactly
// what the generic ops do. `getArgField` at a monomorphic own in-object slot (getArgFieldIn), an Array's `length`
// through getField / getFieldB / getLocField / getArgField (the ALen ops), a one-argument `a.push(v)` appended in
// the loop (callMethodPush, set by Array.prototype.push itself), a plain call to a JS function of this realm (callJ,
// as callMethodJ), string literals pushed from the atom's cached cell and array literals built without justOp16.
// Each guard failing (another shape, a primitive, undefined, a getter, a prototype property, a non-Array receiver,
// a length past Int32.max, a frozen / sparse / dictionary / length-read-only array, another `push`, a Proxy, an
// array-like, a native / bound / class / non-callable callee) must fall back to the generic op with the same result
// and error text. Expected values are JavaScriptCore's (system jsc, captured 2026-12-21).

import XCTest
@testable import Just

final class PerfFieldQuickTests: XCTestCase {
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
        try XCTSkipIf(justFieldQuickOff, "JUST_FIELD_QUICK_OFF is set")
        let rt = JustRuntime()
        let ctx = rt.newContext()
        func run(_ src: String) -> [JOp] {
            let v = ctx.eval(source: src, filename: "q.js")
            XCTAssertFalse(v.isException, src)
            let r = ops(v); ctx.release(v); return r
        }
        var o = run("function ax(a) { return a.x } var o = { x: 1, y: 2 }; ax(o); ax(o); ax")
        XCTAssertTrue(o.contains(.getArgFieldIn), "\(o)")
        o = run("ax({ y: 1, x: 2 }); ax(o); ax")
        XCTAssertTrue(o.contains(.getArgField) && !o.contains(.getArgFieldIn), "\(o)")
        o = run("function la(a) { return a.length } la([1]); la([1, 2]); la")
        XCTAssertTrue(o.contains(.getArgFieldALen), "\(o)")
        o = run("la('str'); la([1]); la")
        XCTAssertTrue(o.contains(.getArgField) && !o.contains(.getArgFieldALen), "\(o)")
        o = run("function ll(n) { var a = [n, n]; var c = 0; for (var i = 0; i < a.length; i++) c += a[i]; return c } ll(1); ll(2); ll")
        XCTAssertTrue(o.contains(.getLocFieldALen), "\(o)")
        o = run("function lo(o) { return o.kids.length } var n = { kids: [1, 2] }; lo(n); lo(n); lo")
        XCTAssertTrue(o.contains(.getFieldALen), "\(o)")
        o = run("lo({ kids: 'abc' }); lo(n); lo")
        XCTAssertTrue(o.contains(.getField) && !o.contains(.getFieldALen), "\(o)")
        o = run("function lb(z, a) { return a.length } lb(0, [1]); lb(0, [2]); lb")
        XCTAssertTrue(o.contains(.getFieldBALen) || o.contains(.getFieldALen), "\(o)")
        o = run("function pu(a, v) { return a.push(v) } var arr = []; pu(arr, 1); pu(arr, 2); pu")
        XCTAssertTrue(o.contains(.callMethodPush), "\(o)")
        o = run("pu({ push: function () { return 0 } }, 1); pu(arr, 3); pu")
        XCTAssertTrue(o.contains(.callMethod) && !o.contains(.callMethodPush), "\(o)")
        o = run("function add2(x, y) { return x + y } function callIt(f, a, b) { return f(a, b) } callIt(add2, 1, 2); callIt(add2, 1, 2); callIt")
        XCTAssertTrue(o.contains(.callJ), "\(o)")
        o = run("callIt(Math.max, 1, 2); callIt(add2, 1, 2); callIt")
        XCTAssertTrue(o.contains(.call) && !o.contains(.callJ), "\(o)")
        // push reached through call / apply / bind / a callback leaves the calling site alone
        o = run("function viaCall(a, v) { return Array.prototype.push.call(a, v) } viaCall(arr, 1); viaCall(arr, 1); viaCall")
        XCTAssertFalse(o.contains(.callMethodPush), "\(o)")
        o = run("var h = { b: arr.push.bind(arr) }; function viaBound(h, v) { return h.b(v) } viaBound(h, 1); viaBound(h, 1); viaBound")
        XCTAssertFalse(o.contains(.callMethodPush), "\(o)")
        o = run("function viaEach(a, b) { return b.forEach(a.push, a) } viaEach(arr, [1]); viaEach(arr, [1]); viaEach")
        XCTAssertFalse(o.contains(.callMethodPush), "\(o)")
        rt.teardown()
    }

    /// Pushed values, literals and quickened reads leave nothing behind: same live-object count after a second run.
    func testNoLeak() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let body = "(function () { function h(t, p, c) { return { tag: t, props: p, children: c || [] } } function b(d, s) { if (d == 0) return h('span', { text: 't' + s }, []); var k = []; for (var i = 0; i < 3; i++) k.push(b(d - 1, s * 3 + i)); return h('div', { id: s }, k) } function w(n) { var s = n.children.length; for (var i = 0; i < n.children.length; i++) s += w(n.children[i]); return s } var t = 0; for (var r = 0; r < 4; r++) { var tr = b(4, 1); t += w(tr); var q = []; q.push(tr); q.push(q.length); [tr].push('x') } return t })()"
        let v0 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v0), "480"); ctx.release(v0)
        _ = rt.collectGarbage()
        let live = rt.stats.liveObjects
        let v1 = ctx.eval(source: body, filename: "w.js"); XCTAssertEqual(ctx.string(of: v1), "480"); ctx.release(v1)
        _ = rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live)
        rt.teardown()
    }

    static let source = #"""
var out = [];
function p(x) { out.push(typeof x === "string" ? x : JSON.stringify(x)); }
function t(f) { try { return f(); } catch (e) { return e.constructor.name + ": " + e.message; } }
// --- argument 0's field: one shape, then other shapes, primitives, getters, prototypes, deep slots
function ax(a) { return a.x; }
var o1 = { x: 1, y: 2 }; var s = 0; for (var i = 0; i < 6; i++) s += ax(o1); p(s);
p(ax({ x: 7, y: 2 })); p(ax({ y: 2, x: 8 })); p(String(ax({ y: 1 }))); p(ax(o1));
p(String(ax("str"))); p(String(ax(5))); p(String(ax(true))); p(t(function () { return ax(undefined); })); p(t(function () { return ax(null); })); p(t(function () { return ax(); }));
function ag(a) { return a.g; }
var og = { get g() { return this.n * 2; }, n: 21 }; p([ag(og), ag(og), ag(og)]);
function ap(a) { return a.inh; }
var pr = { inh: "p" }; var ch = Object.create(pr); ch.own = 1; p([ap(ch), ap(ch), ap(ch)]); pr.inh = "q"; p(ap(ch)); ch.inh = "own"; p(ap(ch)); delete ch.inh; p(ap(ch));
function a6(a) { return a.f; }
var big = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7 }; p([a6(big), a6(big), a6(big)]);
// the quickened site sees the value change, the property deleted, the object frozen, the shape change under it
function ay(a) { return a.y; }
var m = { x: 1, y: 2 }; p([ay(m), ay(m)]); m.y = "two"; p(ay(m)); delete m.y; p(String(ay(m))); m.y = 3; p(ay(m)); Object.freeze(m); p(ay(m));
Object.defineProperty(o1, "y", { get: function () { return "getter"; } }); p(ay(o1)); p(ay({ x: 0, y: "plain" }));
// the argument reassigned inside the function, and `arguments` aliasing
function ar(a) { var r = a.x; a = { x: "second" }; return r + "/" + a.x; }
p([ar({ x: "first" }), ar({ x: "first" }), ar({ x: "first" })]);
function aa(a) { arguments[0] = { x: "via-arguments" }; return a.x; }
p([aa({ x: 1 }), aa({ x: 1 })]);
// a Proxy, a function, an array as argument 0 at a quickened site
function an(a) { return a.name; }
function named() {} var on = { name: "n1", k: 1 }; p([an(on), an(on), an(named), an(new Proxy({ name: "px" }, {})), an(on)]);
// --- Array length: owned receiver, local, argument 0, another argument; then other receivers at the same site
function lenOwned(o) { return o.children.length; }
var node = { children: [1, 2, 3] }; p([lenOwned(node), lenOwned(node), lenOwned(node)]); node.children.push(4); p(lenOwned(node));
p(lenOwned({ children: "four" })); p(lenOwned({ children: { length: "obj" } })); p(String(lenOwned({ children: 5 }))); p(lenOwned(node));
p(t(function () { return lenOwned({}); })); p(lenOwned({ children: function (a, b) {} })); p(lenOwned({ children: new Uint8Array(9) }));
function lenLoc(n) { var a = []; for (var i = 0; i < n; i++) a.push(i); var c = 0; for (var j = 0; j < a.length; j++) c += a[j]; return c + ":" + a.length; }
p([lenLoc(0), lenLoc(1), lenLoc(5), lenLoc(40)]);
function lenLoc2(v) { var a = v; var r = a.length; return r; }
p([lenLoc2([1]), lenLoc2([1, 2]), lenLoc2("abc"), lenLoc2([]), String(lenLoc2({})), lenLoc2({ length: -1 })]);
function lenArg(a) { return a.length; }
p([lenArg([]), lenArg([1, 2]), lenArg([, , ,]), lenArg("xy"), lenArg([9]), String(lenArg(7)), lenArg(lenArg)]);
p(t(function () { return lenArg(null); })); p(t(function () { return lenArg(); }));
function lenArg1(z, a) { return a.length; }
p([lenArg1(0, [1, 2, 3]), lenArg1(0, [1]), lenArg1(0, "s"), lenArg1(0, [1, 2])]);
function lenArgs() { return (function (a) { return a.length; })(arguments); }
p([lenArg(new Array(7)), lenArgs(1, 2, 3)]);
// lengths past Int32.max, length written, array subclass, sparse / dictionary arrays, frozen
var hugeA = []; hugeA.length = 4294967295; p([lenArg(hugeA), lenLoc2(hugeA), lenOwned({ children: hugeA })]);
hugeA.length = 2147483648; p(lenArg(hugeA)); hugeA.length = 2147483647; p(lenArg(hugeA)); hugeA.length = 2; p(lenArg(hugeA));
class Sub extends Array { get len2() { return this.length * 2; } }
var sb = new Sub(); sb.push(1, 2, 3); p([lenArg(sb), sb.len2, lenLoc2(sb)]);
var sp = []; sp[1000000] = 1; p([lenArg(sp), lenLoc2(sp)]); sp.length = 3; p(lenArg(sp));
var fz = Object.freeze([1, 2]); p([lenArg(fz), lenLoc2(fz)]);
var la = [1, 2, 3]; Object.defineProperty(la, "length", { writable: false }); p([lenArg(la), t(function () { "use strict"; la.push(1); })]);
p([lenArg(new Proxy([1, 2, 3, 4], {})), lenArg(new Proxy([], { get: function (t, k) { return k === "length" ? "trap" : t[k]; } }))]);
var protoArr = Object.create([1, 2, 3]); p([lenArg(protoArr), lenLoc2(protoArr)]);
// `length` shadowed on a non-array at a site quickened for arrays, and a method call on the length
function lenStr(a) { return a.length.toString(); }
p([lenStr([1, 2]), lenStr([1]), lenStr("abc"), lenStr({ length: 12 })]);
// --- string literals: plain, empty, index-like, wide, first use inside a loop
function lits() { return ["span", "", "0", "42", "007", "4294967295", "-1", "é", "\u4e2d\u6587", "a\0b"].map(function (x) { return x.length + ":" + x; }).join(","); }
p([lits(), lits()]);
function litLoop(n) { var r = ""; for (var i = 0; i < n; i++) { var q = "lit" + "eral"; r += q.charAt(i % 7) + "neverSeenBefore_" .length; } return r; }
p([litLoop(3), litLoop(9)]);
p([typeof "x", "12" === String(12), "12" + 1, "5" * "4", ({ "12": "idx" })["12"], "length" in []]);
// --- array literals: empty, values, holes, nested, spread
function arrs(k) { var e = []; var a = [k, k + 1, "s", null, undefined, { k: k }]; var h = [1, , 3, , ,]; var n = [[], [k], [[k]]]; var sx = [0, ...a, 9]; e.push(k);
  return [e.length, a.length, h.length, 1 in h, 3 in h, n[2][0][0], sx.length, JSON.stringify(a), JSON.stringify(h), e]; }
p(arrs(1)); p(arrs(2));
// --- push sites: appended in the loop after the first call; every other receiver / callee at the same site
function pu(a, v) { return a.push(v); }
var pa = []; p([pu(pa, 1), pu(pa, 2.5), pu(pa, "s"), pu(pa, null), pu(pa, undefined), pu(pa, { k: 1 }), pu(pa, pa.length), JSON.stringify(pa)]);
function fill(n) { var a = []; for (var i = 0; i < n; i++) a.push(i * 2); var r = 0; for (var j = 0; j < a.length; j++) r += a[j]; return a.length + ":" + r; }
p([fill(0), fill(1), fill(2), fill(3), fill(5), fill(9), fill(17), fill(100), fill(1000)]);
function pd(a, v) { a.push(v); a.push(v, v); a.push(); var n = a.push(v); n = a.push(n); return n; }
p([pd([], 1), pd([1, 2], "x"), pd(new Array(3), 0)]);
var holes = new Array(3); p([pu(holes, 7), holes.length, 0 in holes, JSON.stringify(holes)]);
var tail = [1, 2]; tail.length = 5; p([pu(tail, 8), JSON.stringify(tail)]);
var dictA = []; dictA[5000000] = 1; p([pu(dictA, 9), dictA.length, dictA[5000001]]);
var frozen = Object.freeze([1]); p(t(function () { return pu(frozen, 2); })); p(frozen.length);
var sealed = Object.seal([1]); p(t(function () { return pu(sealed, 2); })); p(sealed.length);
var noext = Object.preventExtensions([1]); p(t(function () { return pu(noext, 2); })); p(noext.length);
var ro = [1, 2]; Object.defineProperty(ro, "length", { writable: false }); p(t(function () { return pu(ro, 3); })); p(JSON.stringify(ro));
var like = { length: 2, push: Array.prototype.push }; p([pu(like, "z"), like.length, like[2]]);
var mine = { n: 0, push: function (v) { this.n += v; return "mine" + this.n; } }; p([pu(mine, 4), pu(mine, 5)]);
p(pu(pa, "again"));
function argsPush() { return pu(arguments, 3); } p(t(function () { return argsPush(1, 2); }));
var prox = new Proxy([], { set: function (tg, k, v) { out.push("set:" + String(k)); tg[k] = v; return true; } }); p([pu(prox, 1), prox.length]);
class Stack extends Array { push(v) { return "sub" + super.push(v, v); } } var st = new Stack(); p([pu(st, 1), st.length]);
class Plain extends Array {} var pl = new Plain(); p([pu(pl, 1), pu(pl, 2), pl.length, pl instanceof Plain]);
var own = [1]; own.push = function (v) { return "own" + v; }; p([pu(own, 9), own.length]);
p(t(function () { return pu(null, 1); })); p(t(function () { return pu({}, 1); })); p(t(function () { return pu("str", 1); })); p(pu(pa, "after-errors"));
function pu2(a, v) { return a.push(v); }
var q1 = []; p([pu2(q1, 1), pu2(q1, 2)]);
var savedPush = Array.prototype.push; Array.prototype.push = function (v) { return "patched:" + savedPush.call(this, v, v); }; p([pu2(q1, 3), q1.length]);
Array.prototype.push = savedPush; p([pu2(q1, 4), q1.length]);
// push reached without a direct method call: call / apply / bind / Reflect.apply / as a callback / as a setter
var r1 = []; p([Array.prototype.push.call(r1, 1), Array.prototype.push.apply(r1, [2]), Reflect.apply(Array.prototype.push, r1, [3]), r1.push.bind(r1)(4), r1.length]);
var r2 = []; [7, 8].forEach(r2.push, r2); p(JSON.stringify(r2));
var r3 = []; var holder = { b: r3.push.bind(r3) }; function viaBound(h, v) { return h.b(v); } p([viaBound(holder, 1), viaBound(holder, 2), r3.length]);
var r4 = [1]; Object.defineProperty(r4, "app", { set: Array.prototype.push }); function setIt(a, v) { a.app = v; return a.length; } p([setIt(r4, 5), setIt(r4, 6), JSON.stringify(r4)]);
// the pushed value stays alive / is released with the array; the array pushed onto itself; the receiver dropped
function keep() { var a = []; for (var i = 0; i < 20; i++) a.push({ i: i, s: "v" + i }); var b = a.slice(5, 7); a = null; return JSON.stringify(b); } p(keep());
function selfPush() { var a = [1]; a.push(a); return a.length + ":" + (a[1] === a); } p([selfPush(), selfPush()]);
function tempPush(v) { return [v].push(v) + [].push(v); } p([tempPush({}), tempPush("s")]);
function kinds() { var a = [1, 2]; a.push(1.5); var b = [1.5]; b.push("s"); var c = [1]; c.push(c[0] + 1); return [a, b, c, a.indexOf(1.5), b.includes("s"), c.reduce(function (x, y) { return x + y; })]; } p(kinds());
// --- plain call sites: a JS function first, then every other kind of callee at the same site
function callIt(f, a, b) { return f(a, b); }
function add2(x, y) { return x + y; } function one(x) { return "one:" + x + ":" + arguments.length; } function many(a, b, c, d) { return [a, b, c, d].join("/"); }
p([callIt(add2, 1, 2), callIt(add2, 3, 4), callIt(one, 5, 6), callIt(many, 7, 8)]);
function sloppyThis() { return this === globalThis; } function strictThis() { "use strict"; return this === undefined; }
p([callIt(sloppyThis), callIt(strictThis), callIt(function () { return typeof this; }), callIt(() => typeof this)]);
p([callIt(Math.max, 3, 9), callIt(add2.bind(null, 10), 1, 2), callIt(String, 12), callIt(add2, "a", "b")]);
class K { constructor() { this.k = 1; } }
p(t(function () { return callIt(K); })); p(t(function () { return callIt(undefined); })); p(t(function () { return callIt(5); })); p(t(function () { return callIt({}); }));
p([callIt(function* (a) { yield a; }, 4).next().value, typeof callIt(async function () {}).then, callIt(new Proxy(add2, {}), 2, 3), callIt(add2, 20, 22)]);
function fibr(n) { return n < 2 ? n : fibr(n - 1) + fibr(n - 2); } p([fibr(15), fibr(16)]);
function depth(n) { return n == 0 ? 0 : 1 + depth(n - 1); } p([depth(500), t(function () { return (function inf() { return inf() + 1; })(); })]);
function thrower(x) { if (x > 1) throw new RangeError("boom" + x); return x; } function callT(x) { try { return thrower(x); } catch (e) { return e.message; } } p([callT(0), callT(1), callT(2), callT(1), callT(3)]);
var fnA = function (x) { return "A" + x; }, fnB = function (x) { return "B" + x; }; function pick(i, x) { var f = i ? fnA : fnB; return f(x); } p([pick(1, 1), pick(0, 2), pick(1, 3), pick(0, 4)]);
function retObj(k) { return { k: k }; } function useRet(k) { var o = retObj(k); retObj(k + 1); return o.k + retObj(k + 2).k; } p([useRet(1), useRet(10)]);
function st1() { "use strict"; return st2(1); } function st2(x) { return new Error("e").stack.split("\n").length > 0 ? x : 0; } p([st1(), st1()]);
// --- the workloads' own shapes
function h(tag, props, children) { return { tag: tag, props: props, children: children || [] }; }
function buildTree(depth, breadth, seed) { if (depth == 0) return h("span", { text: "t" + seed }, []); var kids = [];
  for (var i = 0; i < breadth; i++) kids.push(buildTree(depth - 1, breadth, seed * breadth + i)); return h("div", { cls: "c" + (seed % 7), id: seed }, kids); }
function walkAll(root) { var s = 0; function walk(n, depth) { s += depth + n.children.length; for (var i = 0; i < n.children.length; i++) walk(n.children[i], depth + 1); } walk(root, 0); walk(root, 0); return s; }
var tree = buildTree(4, 3, 1); p(walkAll(tree)); tree.children[1].children.length = 1; tree.children[2].children = { length: 0 }; tree.children[0].children[0].children = ""; p(walkAll(tree));
// --- a comparator run by hand first (its reads quickened), then given to sort
function cmp(a, b) { return a.v - b.v; }
var rows = []; for (var i = 0; i < 40; i++) rows.push({ v: (i * 37) % 41, i: i });
var c0 = 0; for (var i = 1; i < rows.length; i++) c0 += cmp(rows[i - 1], rows[i]) < 0 ? 1 : 0; p(c0);
p(rows.slice().sort(cmp).map(function (r) { return r.v; }).join(","));
p([{ v: 3 }, { w: 1, v: 1 }, { v: 2 }].sort(cmp).map(function (r) { return r.v; }).join(","));
out.join("|");
"""#

    static let expected = #"""
6|7|8|undefined|1|undefined|undefined|undefined|TypeError: undefined is not an object (evaluating 'a.x')|TypeError: null is not an object (evaluating 'a.x')|TypeError: undefined is not an object (evaluating 'a.x')|[42,42,42]|["p","p","p"]|q|own|q|[6,6,6]|[2,2]|two|undefined|3|3|getter|plain|["first/second","first/second","first/second"]|["via-arguments","via-arguments"]|["n1","n1","named","px","n1"]|[3,3,3]|4|4|obj|undefined|4|TypeError: undefined is not an object (evaluating 'o.children.length')|2|9|["0:0","0:1","10:5","780:40"]|[1,2,3,0,"undefined",-1]|[0,2,3,2,1,"undefined",1]|TypeError: null is not an object (evaluating 'a.length')|TypeError: undefined is not an object (evaluating 'a.length')|[3,1,1,2]|[7,3]|[4294967295,4294967295,4294967295]|2147483648|2147483647|2|[3,6,3]|[1000001,1000001]|3|[2,2]|[3,"TypeError: Attempted to assign to readonly property."]|[4,"trap"]|[3,3]|["2","1","3","12"]|["4:span,0:,1:0,2:42,3:007,10:4294967295,2:-1,1:é,2:中文,3:a\u0000b","4:span,0:,1:0,2:42,3:007,10:4294967295,2:-1,1:é,2:中文,3:a\u0000b"]|["l16i16t16","l16i16t16e16r16a16l16l16i16"]|["string",true,"121",20,"idx",true]|[1,6,5,false,false,1,8,"[1,2,\"s\",null,null,{\"k\":1}]","[1,null,3,null,null]",[1]]|[1,6,5,false,false,2,8,"[2,3,\"s\",null,null,{\"k\":2}]","[1,null,3,null,null]",[2]]|[1,2,3,4,5,6,7,"[1,2.5,\"s\",null,null,{\"k\":1},6]"]|["0:0","1:0","2:2","3:6","5:20","9:72","17:272","100:9900","1000:999000"]|[5,7,8]|[4,4,false,"[null,null,null,7]"]|[6,"[1,2,null,null,null,8]"]|[5000002,5000002,9]|TypeError: Attempted to assign to readonly property.|1|TypeError: Attempted to assign to readonly property.|1|TypeError: Attempted to assign to readonly property.|1|TypeError: Attempted to assign to readonly property.|[1,2]|[3,3,"z"]|["mine4","mine9"]|8|TypeError: a.push is not a function. (In 'a.push(v)', 'a.push' is undefined)|set:0|set:length|[1,1]|["sub2",2]|[1,2,2,true]|["own9",1]|TypeError: null is not an object (evaluating 'a.push')|TypeError: a.push is not a function. (In 'a.push(v)', 'a.push' is undefined)|TypeError: a.push is not a function. (In 'a.push(v)', 'a.push' is undefined)|9|[1,2]|["patched:4",4]|["patched:4",4]|[5,5]|[1,2,3,4,4]|[7,0,[7,8],8,1,[7,8]]|[1,2,2]|[2,3,"[1,5,6]"]|[{"i":5,"s":"v5"},{"i":6,"s":"v6"}]|["2:true","2:true"]|[3,3]|[[1,2,1.5],[1.5,"s"],[1,2],2,true,3]|[3,7,"one:5:2","7/8//"]|[true,true,"object","object"]|[9,11,"12","ab"]|TypeError: Cannot call a class constructor K without |new||TypeError: f is not a function. (In 'f(a, b)', 'f' is undefined)|TypeError: f is not a function. (In 'f(a, b)', 'f' is 5)|TypeError: f is not a function. (In 'f(a, b)', 'f' is an instance of Object)|[4,"function",5,42]|[610,987]|[500,"RangeError: Maximum call stack size exceeded."]|[0,1,"boom2",1,"boom3"]|["A1","B2","A3","B4"]|[4,22]|[1,1]|1092|378|4|0,1,2,3,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40|1,2,3
"""#
}
