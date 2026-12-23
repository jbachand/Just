// ISA coverage corpus: one classic script that reaches as many Just ops and sub-ops as it can, with a deterministic
// transcript. Frozen .justbc copies of it (Tests/Fixtures/justbc/<version>/) must keep giving the same transcript.
"use strict";
var out = [];
function log() { const line = Array.prototype.map.call(arguments, String).join(" "); out.push(line); print(line); }

// numbers, locals, loops, compares, switch
function arith(n) {
    let s = 0, d = 0.5, x = n | 0;
    for (let i = 0; i < n; i++) { s += i * 3 - (i >> 1) + (i & 7) ^ (i | 2); d = d * 1.5 + i / 4 - i % 3; }
    x = (x << 3) >>> 1; x = -x; x = +x; x++; x--; ++x; --x;
    let k = 7; k += 2; k -= 1; k *= 3; k /= 2; k %= 5; k **= 2; k <<= 1; k >>= 1; k >>>= 0; k &= 255; k |= 1; k ^= 2;
    log("arith", s, d.toFixed(3), x, k, 2 ** 10, 7 % -3, -7 / 2, ~5, !0, !!"a");
    log("cmp", 1 < 2, 2 <= 2, 3 > 4, 4 >= 4, 1 == "1", 1 != 2, 1 === 1, 1 !== "1", null == undefined);
    switch (n % 4) { case 0: log("sw0"); break; case 1: log("sw1"); break; case 2: log("sw2"); break; default: log("swd"); }
    switch ("b") { case "a": log("a"); case "b": log("b"); case "c": log("c"); break; }
    let w = 0; while (w < 3) w++; do { w--; } while (w > 1);
    outer: for (let i = 0; i < 3; i++) { for (let j = 0; j < 3; j++) { if (j == 1) continue outer; if (i == 2) break outer; } }
    return s;
}
arith(20); arith(21);
for (var i = 0; i < 3; i++) arith(i * 5 + 2);

// strings and templates
function strings(name) {
    let s = "";
    for (let i = 0; i < 5; i++) s += i + ",";
    const t = `hi ${name}, ${1 + 2} ${{ toString() { return "obj"; } }}`;
    function tag(strs, ...vals) { return strs.raw.join("|") + vals.join("/"); }
    log("str", s, t, tag`a${1}b${2}c\n`, "abc".length, "x".concat("y"), typeof s, `${s.length}` + "!");
    let acc = ""; for (const ch of "hey") acc = acc + ch.toUpperCase();
    log("acc", acc, String(12.5), "5" * "2", "5" + 2, [1, 2] + "");
}
strings("you"); strings("me");

// objects, properties, getters, delete, in, computed keys, spread
function objects() {
    const k = "dyn";
    const o = { a: 1, b: { c: 2 }, [k]: 3, get g() { return this.a + 10; }, set g(v) { this.a = v; }, m() { return this.a; }, __proto__: { inh: 9 } };
    o.g = 5; o.b.c += 1; o["x" + 1] = 7; delete o.dyn;
    const { a, b: { c }, ...rest } = o;
    const copy = { ...o, extra: true };
    log("obj", a, c, Object.keys(rest).join(), "a" in o, "dyn" in o, o.inh, o.m(), o.g, copy.extra, JSON.stringify(o));
    const arr = [1, , 3, ...[4, 5]];
    const [p, , q = 9, ...more] = arr;
    log("arr", arr.length, p, q, more.join(), arr.map((x) => x * 2).filter(Boolean).reduce((s, x) => s + x, 0));
    let total = 0; for (const key in o) total += key.length; for (const v of [1, 2, 3]) total += v;
    const m = new Map([[1, "a"], ["k", "b"]]); const st = new Set([1, 2, 2]);
    for (const [mk, mv] of m) total += String(mk).length + mv.length;
    log("iter", total, st.size, m.get("k"), Array.from(st).join());
    const pt = { x: 1, y: 2, vx: 0.5 }; for (let i = 0; i < 4; i++) { pt.x += pt.vx * 2; pt.y = pt.y * 2; }
    log("pt", pt.x, pt.y, pt.length === undefined, [1, 2, 3].length, Math.abs(-3), Math.max(1, 9), Object.keys(pt).length);
    const big = 12345678901234567890n; log("bigint", big * 2n, typeof big);
    log("re", /a(b+)c/i.exec("xABBBc")[1], "a-b-c".replace(/-/g, "+"));
    log("typeof", typeof undefinedVar, typeof null, typeof {}, typeof function () {}, typeof Symbol());
}
objects(); objects();

// functions, closures, arguments, default and rest params, this, call/apply/bind, new.target
function closures() {
    function counter() { let n = 0; return { inc: () => ++n, get: function () { return n; } }; }
    const c = counter(); c.inc(); c.inc();
    function args() { return arguments.length + ":" + Array.prototype.join.call(arguments, ","); }
    function defs(a, b = a + 1, ...r) { return a + b + r.length; }
    function Ctor(v) { if (!new.target) return new Ctor(v); this.v = v; }
    Ctor.prototype.get = function () { return this.v; };
    const bound = function (x) { return this.base + x; }.bind({ base: 100 });
    log("fn", c.get(), args(1, 2, 3), defs(1), defs(1, 2, 3, 4), Ctor(4).get(), new Ctor(5) instanceof Ctor,
        bound(1), Math.max.apply(null, [3, 8, 1]), Math.min.call(null, 4, 2), (function () { return this; }).call(7));
    const fns = []; for (let i = 0; i < 3; i++) fns.push(() => i); log("loopcap", fns.map((f) => f()).join());
    function fact(n) { return n <= 1 ? 1 : n * fact(n - 1); } log("rec", fact(10));
    let lazy = 0; const once = (() => { lazy++; return lazy; })(); log("iife", once);
    log("opt", null ?? "d", undefined?.x, ({ a: { b: 1 } })?.a?.b, 0 || "or", 1 && "and");
    let la = null; la ??= 4; let lo = 0; lo ||= 6; let ln = 1; ln &&= 8; log("logical", la, lo, ln);
}
closures(); closures();

// classes: fields, private names, static, accessors, super, inheritance
class Base {
    #secret = 1; static count = 0; field = "f";
    static { Base.count = 10; }
    constructor(n) { this.n = n; Base.count++; }
    get double() { return this.n * 2; }
    #hidden() { return this.#secret + this.n; }
    reveal() { return this.#hidden(); }
    static make(n) { return new this(n); }
    has(o) { return #secret in o; }
    toString() { return "Base(" + this.n + ")"; }
}
class Derived extends Base {
    extra = this.n + 1;
    constructor(n) { super(n * 2); }
    get double() { return super.double + 1; }
    reveal() { return "d" + super.reveal(); }
}
function classes() {
    const b = Base.make(3), d = new Derived(4);
    log("class", b.double, b.reveal(), d.double, d.reveal(), d.extra, d.field, Base.count > 10, b.has(d), String(d),
        d instanceof Base, Object.getPrototypeOf(Derived) === Base);
    try { class Bad extends Base { constructor() { this.x = 1; } } new Bad(); } catch (e) { log("derived-this", e.constructor.name); }
}
classes(); classes();

// exceptions, finally, throw values
function errors() {
    let trail = "";
    try { try { throw new TypeError("t"); } finally { trail += "f1"; } } catch (e) { trail += e.name; }
    try { null.x; } catch (e) { trail += "|" + (e instanceof TypeError); }
    try { undefinedFn(); } catch ({ name }) { trail += "|" + name; }
    const r = (() => { try { return "try"; } finally { trail += "|fin"; } })();
    try { throw 42; } catch (v) { trail += "|" + v; }
    for (const x of [1, 2, 3]) { try { if (x == 2) break; } finally { trail += "|" + x; } }
    log("err", trail, r);
}
errors(); errors();

// generators, iterators, async, await, for-await, async generators
function* gen(n) { for (let i = 0; i < n; i++) { const got = yield i; if (got) n++; } return "done"; }
function* deleg() { yield* gen(2); yield* [7, 8]; }
function generators() {
    const g = gen(3); const seq = [g.next().value, g.next(true).value, g.next().value, g.next().value, g.next().value];
    log("gen", seq.join(), [...deleg()].join(), Array.from(gen(4)).length);
    const it = { from: 1, to: 3, [Symbol.iterator]() { let c = this.from, t = this.to; return { next: () => (c <= t ? { value: c++, done: false } : { value: undefined, done: true }), return() { log("ret-called"); return { done: true }; } }; } };
    for (const v of it) { if (v == 2) break; }
}
generators(); generators();

async function asyncs() {
    const v = await Promise.resolve(5);
    const w = await 6;
    async function* ag() { yield 1; yield await Promise.resolve(2); yield* [3]; }
    let s = 0; for await (const x of ag()) s += x;
    for await (const y of [Promise.resolve(10), 20]) s += y;
    try { await Promise.reject(new Error("no")); } catch (e) { s += e.message.length; }
    log("async", v + w, s);
    return s;
}
asyncs().then((s) => log("async-done", s));

// sloppy-mode constructs live in a Function body: with, eval, arguments aliasing, delete of a var
const sloppy = Function(`
    var r = [];
    var obj = { a: 1, b: 2 };
    with (obj) { r.push(a + b); b = 5; }
    r.push(obj.b);
    var x = 10; eval("var y = x + 1; x = 20;"); r.push(x, y);
    var ind = eval; r.push(ind("typeof x"));
    function al(a) { arguments[0] = 9; return a; } r.push(al(1));
    g1 = 3; r.push(delete g1, typeof g1);
    return r.join();
`);
log("sloppy", sloppy());

// typed arrays, json, dates (fixed time), switch on dense ints
function misc() {
    const ta = new Float64Array(4); for (let i = 0; i < 4; i++) ta[i] = i * 1.5;
    const u = new Uint8Array([1, 2, 300]);
    let sum = 0; for (let i = 0; i < ta.length; i++) sum += ta[i];
    function dense(v) { switch (v) { case 0: return "z"; case 1: return "o"; case 2: return "t"; case 3: return "th"; case 4: return "f"; default: return "?"; } }
    log("misc", sum, u[2], JSON.parse('{"a":[1,{"b":2}]}').a[1].b, new Date(0).toISOString(), [0, 1, 2, 3, 4, 9].map(dense).join(""));
    const frozen = Object.freeze({ k: 1 }); log("frozen", Object.isFrozen(frozen), Object.entries({ p: 1, q: 2 }).flat().join());
    const sym = Symbol("s"); const so = { [sym]: 1 }; log("sym", so[sym], sym.description);
    const arr = []; for (let i = 0; i < 5; i++) arr.push(i * i); arr.sort((a, b) => b - a); log("sort", arr.join(), arr.indexOf(4), arr.includes(16));
}
misc(); misc();

Promise.resolve().then(() => log("micro"));
out.join("\n");
