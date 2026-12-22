// EmitObjectLitTests.swift — PARSE-23 (Compiler/EmitObjectLit.swift): object-literal methods, getters / setters
// (computed, numeric, string, BigInt and symbol keys), generator / async / async-generator methods, object spread
// (CopyDataProperties), `super` in object methods (and arrows inside them), `__proto__` interplay, method names /
// lengths / `prototype` / toString (PARSE-21 source text), NamedEvaluation by computed keys; plus the remaining
// refusals PARSE-23 closed: logical / `**=` assignment, destructuring and for-in/of targets on `super.x` / `o.#x` /
// `o[k]`, optional chains through `super` / private names / computed callees / spread arguments, `delete a?.b`,
// tagged templates on `super.f` / `o.#f` / `o[k]`. Every expected value was produced by the system jsc
// (/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc) on the same source, run as an
// indirect eval of the case (error texts: jsc's message before its " (evaluating ...)" suffix).
// JUST_POISON=1 runs every case on a poisoning heap (debug builds).

import XCTest
@testable import Just

final class EmitObjectLitTests: XCTestCase {

    /// Compile + run `src` with the new front end on a fresh heap (JustOptions from the environment: JUST_POISON).
    private func run(_ src: String) -> (String?, String?) {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        let entry: UnsafeMutablePointer<JustCode>
        do { entry = try JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code }
        catch let e as JustCompileError { if case .unsupported(let w) = e { return (nil, "unsupported \(w)") }; return (nil, "compile") }
        catch { return (nil, "compile") }
        justInstallMath(h)
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return (nil, justExceptionText(h)) }
        let t = justDisplay(v); justFree(h, v); return (t, nil)
    }

    /// (source, jsc result)
    static let cases: [(String, String)] = [
        ("var o = { m(){ return 1 }, get g(){ return 2 } }; o.m() + o.g", "3"),
        ("var o = { a: 1, m(){}, get g(){ return 0 }, set s(v){}, b: 2 }; Object.keys(o).join()", "a,m,g,s,b"),
        ("var o = { a: 1, m(){}, get g(){ return 0 }, set s(v){}, b: 2 }; Object.getOwnPropertyNames(o).join()", "a,m,g,s,b"),
        ("var d = Object.getOwnPropertyDescriptor({ m(){} }, \"m\"); [d.writable, d.enumerable, d.configurable, typeof d.value].join()", "true,true,true,function"),
        ("var d = Object.getOwnPropertyDescriptor({ get x(){ return 1 } }, \"x\"); [typeof d.get, typeof d.set, d.enumerable, d.configurable].join()", "function,undefined,true,true"),
        ("var d = Object.getOwnPropertyDescriptor({ set x(v){} }, \"x\"); [typeof d.get, typeof d.set, d.enumerable, d.configurable].join()", "undefined,function,true,true"),
        ("var d = Object.getOwnPropertyDescriptor({ get x(){ return 1 }, set x(v){} }, \"x\"); [typeof d.get, typeof d.set, d.get.name, d.set.name].join()", "function,function,get x,set x"),
        ("var d = Object.getOwnPropertyDescriptor({ get x(){ return 1 }, x: 5 }, \"x\"); [d.value, typeof d.get, d.writable].join()", "5,undefined,true"),
        ("var d = Object.getOwnPropertyDescriptor({ x: 5, get x(){ return 1 } }, \"x\"); [d.value, typeof d.get, typeof d.set].join()", ",function,undefined"),
        ("var d = Object.getOwnPropertyDescriptor({ get x(){ return 1 }, x: 5, set x(v){} }, \"x\"); [d.value, typeof d.get, typeof d.set].join()", ",undefined,function"),
        ("var o = { m(){ return 1 }, m(){ return 2 } }; o.m()", "2"),
        ("var o = { a: 1, b: 2, a: 3 }; Object.keys(o).join() + o.a", "a,b3"),
        ("var o = { a: 1, m(){}, a: 2 }; Object.keys(o).join()", "a,m"),
        ("var o = { m(){} }; o.m.name", "m"),
        ("var o = { get x(){} }; Object.getOwnPropertyDescriptor(o, \"x\").get.name", "get x"),
        ("var o = { set x(v){} }; Object.getOwnPropertyDescriptor(o, \"x\").set.name", "set x"),
        ("var s = Symbol(\"desc\"); var o = { [s](){} }; o[s].name", "[desc]"),
        ("var s = Symbol(); var o = { [s](){} }; o[s].name", ""),
        ("var s = Symbol(\"d\"); var o = { get [s](){ return 1 } }; Object.getOwnPropertyDescriptor(o, s).get.name", "get [d]"),
        ("var o = { [Symbol.iterator](){} }; o[Symbol.iterator].name", "[Symbol.iterator]"),
        ("var o = { 1(){}, 2.5(){}, 0x10(){}, \"s t\"(){} }; [o[1].name, o[2.5].name, o[16].name, o[\"s t\"].name].join()", "1,2.5,16,s t"),
        ("var o = { get 1(){ return 7 } }; o[1] + Object.getOwnPropertyDescriptor(o, \"1\").get.name", "7get 1"),
        ("var o = { 1n(){} }; o[1].name", "1"),
        ("var o = { 1n: 5 }; Object.keys(o).join() + o[1]", "15"),
        ("var k = \"dyn\"; var o = { [k + 1](){} }; o.dyn1.name", "dyn1"),
        ("var k = \"z\"; var o = { get [k](){ return 3 }, set [k](v){ this.w = v } }; o.z = 4; o.z + o.w", "7"),
        ("var o = { *g(){ yield 1; yield 2 } }; var it = o.g(); it.next().value + it.next().value", "3"),
        ("var o = { async a(){ return 1 } }; o.a() instanceof Promise", "true"),
        ("var o = { async *ag(){ yield 1 } }; typeof o.ag().next", "function"),
        ("var o = { *g(){} }; [o.g.name, o.g.hasOwnProperty(\"prototype\"), Object.getPrototypeOf(o.g.prototype) === Object.getPrototypeOf(function*(){}).prototype].join()", "g,true,true"),
        ("var o = { async *ag(){} }; [o.ag.name, o.ag.hasOwnProperty(\"prototype\")].join()", "ag,true"),
        ("var o = { async a(){} }; [o.a.name, o.a.hasOwnProperty(\"prototype\")].join()", "a,false"),
        ("var o = { m(){} }; [o.m.hasOwnProperty(\"prototype\"), typeof o.m.prototype].join()", "false,undefined"),
        ("var o = { get x(){ return 1 } }; Object.getOwnPropertyDescriptor(o, \"x\").get.hasOwnProperty(\"prototype\")", "false"),
        ("var o = { m(){} }; try { new o.m(); \"no\" } catch (e) { e instanceof TypeError }", "true"),
        ("var o = { *g(){} }; try { new o.g(); \"no\" } catch (e) { e instanceof TypeError }", "true"),
        ("var o = { async a(){} }; try { new o.a(); \"no\" } catch (e) { e instanceof TypeError }", "true"),
        ("var o = { m(a, b){} , get x(){}, set y(v){} }; [o.m.length, Object.getOwnPropertyDescriptor(o,\"x\").get.length, Object.getOwnPropertyDescriptor(o,\"y\").set.length].join()", "2,0,1"),
        ("var o = { m(a, b = 1, c){} }; o.m.length", "1"),
        ("var o = { m(){ return 1 } }; o.m.toString()", "m(){ return 1 }"),
        ("var o = { get x(){ return 1 } }; Object.getOwnPropertyDescriptor(o, \"x\").get.toString()", "get x(){ return 1 }"),
        ("var o = { set x(v){ } }; Object.getOwnPropertyDescriptor(o, \"x\").set.toString()", "set x(v){ }"),
        ("var o = { *g(){ } }; o.g.toString()", "*g(){ }"),
        ("var o = { async  a ( ) { } }; o.a.toString()", "async  a ( ) { }"),
        ("var o = { async *ag(){} }; o.ag.toString()", "async *ag(){}"),
        ("var o = { [\"c\" + \"k\"](){ } }; o.ck.toString()", "[\"c\" + \"k\"](){ }"),
        ("var o = { get [1+1](){ return 0 } }; Object.getOwnPropertyDescriptor(o, 2).get.toString()", "get [1+1](){ return 0 }"),
        ("var p = { x: 5 }; var o = { __proto__: p, m(){ return super.x } }; o.m()", "5"),
        ("var p = { x: 5 }; var o = { m(){ return super.x } }; Object.setPrototypeOf(o, p); o.m()", "5"),
        ("var p = { f(){ return this.v } }; var o = { __proto__: p, v: 9, m(){ return super.f() } }; o.m()", "9"),
        ("var p = { x: 1 }; var o = { __proto__: p, m(){ var k = \"x\"; return super[k] } }; o.m()", "1"),
        ("var p = { x: 1 }; var o = { __proto__: p, m(){ return () => super.x } }; o.m()()", "1"),
        ("var p = { x: 1 }; var o = { __proto__: p, m(){ return () => () => super.x + 1 } }; o.m()()()", "2"),
        ("var p = { get g(){ return this.t } }; var o = { __proto__: p, t: 4, get h(){ return super.g * 2 } }; o.h", "8"),
        ("var p = {}; var o = { __proto__: p, m(){ super.y = 3; return [this.y, p.y].join() } }; o.m()", "3,"),
        ("var p = { n: 2 }; var o = { __proto__: p, m(){ super.n += 5; return [this.n, p.n].join() } }; o.m()", "7,2"),
        ("var p = { n: 2 }; var o = { __proto__: p, m(){ super.n++; return this.n } }; o.m()", "3"),
        ("var p = { set s(v){ this.w = v * 2 } }; var o = { __proto__: p, set s(v){ super.s = v + 1 } }; o.s = 1; o.w", "4"),
        ("var o = { m(){ return super.hasOwnProperty === Object.prototype.hasOwnProperty } }; o.m()", "true"),
        ("var p = { x: \"p\" }; var o = { __proto__: p, m(){ return super.x } }; var q = { m: o.m }; q.m()", "p"),
        ("var p = { who(){ return this.n } }; var o = { __proto__: p, n: 1, m(){ return super.who() } }; var q = { n: 2, m: o.m }; q.m()", "2"),
        ("var p = { *g(){ yield 1 } }; var o = { __proto__: p, *g(){ yield* super.g(); yield 2 } }; [...o.g()].join()", "1,2"),
        ("var r = []; for (var i = 0; i < 3; i++) { var p = { v: i }; r.push({ __proto__: p, m(){ return super.v } }) } r.map(o => o.m()).join()", "0,1,2"),
        ("var o = { m(){ return { n(){ return super.x } } } }; var inner = o.m(); Object.setPrototypeOf(inner, { x: 8 }); inner.n()", "8"),
        ("var o = { ...{ a: 1, b: 2 } }; JSON.stringify(o)", "{\"a\":1,\"b\":2}"),
        ("var o = { ...null, ...undefined, ...1, ...true }; Object.keys(o).length", "0"),
        ("var o = { ...\"ab\" }; JSON.stringify(o)", "{\"0\":\"a\",\"1\":\"b\"}"),
        ("var o = { ...[3, 4] }; JSON.stringify(o)", "{\"0\":3,\"1\":4}"),
        ("var o = { a: 0, ...{ a: 1 }, b: 2 }; JSON.stringify(o)", "{\"a\":1,\"b\":2}"),
        ("var o = { ...{ a: 1 }, a: 9 }; JSON.stringify(o)", "{\"a\":9}"),
        ("var s = Symbol(\"s\"); var src = { [s]: 1, a: 2 }; var o = { ...src }; o[s] + o.a", "3"),
        ("var src = Object.create({ inh: 1 }); src.own = 2; var o = { ...src }; Object.keys(o).join()", "own"),
        ("var src = {}; Object.defineProperty(src, \"h\", { value: 1, enumerable: false }); src.v = 2; var o = { ...src }; Object.keys(o).join()", "v"),
        ("var log = []; var src = { get a(){ log.push(\"a\"); return 1 }, get b(){ log.push(\"b\"); return 2 } }; var o = { ...src }; log.join() + JSON.stringify(o)", "a,b{\"a\":1,\"b\":2}"),
        ("var src = { get a(){ return 1 } }; var o = { ...src }; var d = Object.getOwnPropertyDescriptor(o, \"a\"); [d.value, d.writable, d.enumerable, d.configurable].join()", "1,true,true,true"),
        ("var src = { 2: \"b\", 1: \"a\", z: 1, y: 2 }; Object.keys({ ...src }).join()", "1,2,z,y"),
        ("var log = []; var p = new Proxy({ a: 1, b: 2 }, { ownKeys(t){ log.push(\"keys\"); return Reflect.ownKeys(t) }, getOwnPropertyDescriptor(t, k){ log.push(\"gopd \" + k); return Reflect.getOwnPropertyDescriptor(t, k) }, get(t, k){ log.push(\"get \" + String(k)); return t[k] } }); var o = { ...p }; log.join(\"|\")", "keys|gopd a|get a|gopd b|get b"),
        ("var o = { set a(v){ throw 1 }, ...{ a: 5 } }; o.a", "5"),
        ("var o = { ...{ __proto__: null, x: 1 } }; Object.getPrototypeOf(o) === Object.prototype", "true"),
        ("var o = { ...{ [\"__proto__\"]: 7 } }; [Object.getPrototypeOf(o) === Object.prototype, Object.keys(o).join()].join()", "true,__proto__"),
        ("var p = { z: 1 }; var o = { __proto__: p }; Object.getPrototypeOf(o) === p", "true"),
        ("var p = { z: 1 }; var o = { \"__proto__\": p }; Object.getPrototypeOf(o) === p", "true"),
        ("var __proto__ = 5; var o = { __proto__ }; [Object.getPrototypeOf(o) === Object.prototype, o.__proto__ === 5 || Object.keys(o).join()].join()", "true,true"),
        ("var o = { [\"__proto__\"]: 5 }; [Object.getPrototypeOf(o) === Object.prototype, Object.keys(o).join()].join()", "true,__proto__"),
        ("var o = { __proto__(){ return 3 } }; [Object.getPrototypeOf(o) === Object.prototype, o.__proto__(), Object.keys(o).join()].join()", "true,3,__proto__"),
        ("var o = { get __proto__(){ return 4 } }; [Object.getPrototypeOf(o) === Object.prototype, o.__proto__].join()", "true,4"),
        ("var o = { a: function(){}, b: () => {}, c: class {}, [ \"d\" ]: function(){} }; [o.a.name, o.b.name, o.c.name, o.d.name].join()", "a,b,c,d"),
        ("var s = Symbol(\"sy\"); var o = { [s]: function(){} }; o[s].name", "[sy]"),
        ("var o = { 1n: function(){} }; o[1].name", "1"),
        ("var n = 0; var o = { [n++]: n++, [n++](){ return n }, get [n++](){ return 0 } }; Object.keys(o).join() + \":\" + n", "0,2,3:4"),
        ("var log = []; var k = { toString(){ log.push(\"ts\"); return \"kk\" } }; var o = { [k](){ } }; log.join() + o.kk.name", "tskk"),
        ("var x = 1; var o = { x, m(){ return this.x } }; o.m()", "1"),
        ("var o = { m(){ return typeof this } }; var f = o.m; f()", "object"),
        ("var o = { m(){ \"use strict\"; return this } }; var f = o.m; f() === undefined", "true"),
        ("var o = { m(){ return arguments.length } }; o.m(1, 2, 3)", "3"),
        ("var o = { m(...a){ return a.length } }; o.m(1, 2)", "2"),
        ("var o = { m({ a }, [b]){ return a + b } }; o.m({ a: 1 }, [2])", "3"),
        ("var o = { get x(){ return this._x }, set x(v){ this._x = v * 10 } }; o.x = 2; o.x", "20"),
        ("var c = 0; var o = { get x(){ return ++c } }; o.x; o.x; c", "2"),
        ("var o = { async m(){ return super.toString === Object.prototype.toString } }; var r; o.m().then(v => r = v); 1", "1"),
        ("var o = { a: 1, get b(){ return this.a + 1 } }; JSON.stringify(o)", "{\"a\":1,\"b\":2}"),
        ("var o = { m(){}, get g(){ return 1 } }; Object.entries(o).map(e => e[0] + \"=\" + typeof e[1]).join()", "m=function,g=number"),
        ("var o = { m(){} }; Object.getPrototypeOf(o.m) === Function.prototype", "true"),
        ("var o = { *g(){} }; Object.getPrototypeOf(o.g) === Object.getPrototypeOf(function*(){})", "true"),
        ("var o = { async a(){} }; Object.getPrototypeOf(o.a) === Object.getPrototypeOf(async function(){})", "true"),
        ("var o = { m(){} }; String(Object.getOwnPropertyNames(o.m))", "length,name"),
        ("var o = { get x(){} }; String(Object.getOwnPropertyNames(Object.getOwnPropertyDescriptor(o, \"x\").get))", "length,name"),
        ("var o = { *g(){} }; String(Object.getOwnPropertyNames(o.g))", "length,name,prototype"),
        ("var o = { m(){ return () => this } }; o.m()() === o", "true"),
        ("var f = function(){ return { m(){ return super.k } } }; var a = f(), b = f(); Object.setPrototypeOf(a, { k: 1 }); Object.setPrototypeOf(b, { k: 2 }); a.m() + b.m()", "3"),
        ("class A { m(){ return { n(){ return super.q } } } }; var i = new A().m(); Object.setPrototypeOf(i, { q: 6 }); i.n()", "6"),
        ("var o = { m(){ return class extends Object { k(){ return 1 } } } }; new (o.m())().k()", "1"),
        ("class A { #x; m(){ this.#x ||= 3; return this.#x } }; new A().m()", "3"),
        ("class A { #x = 2; m(){ this.#x **= 3; return this.#x } }; new A().m()", "8"),
        ("var p = { x: 2 }; var o = { __proto__: p, m(){ super.x **= 2; return [this.x, p.x].join() } }; o.m()", "4,2"),
        ("var p = { x: 0 }; var o = { __proto__: p, m(){ var r = (super.x ||= 4); return [r, this.x, p.x].join() } }; o.m()", "4,4,0"),
        ("var p = { x: 7 }; var o = { __proto__: p, m(){ var r = (super.x ||= 4); return [r, this.hasOwnProperty(\"x\")].join() } }; o.m()", "7,false"),
        ("var p = { x: null }; var o = { __proto__: p, m(){ var r = (super.x ??= 2); return [r, this.x].join() } }; o.m()", "2,2"),
        ("class A { #x = 0; m(){ return [this.#x &&= 5, this.#x ??= 6, this.#x].join() } }; new A().m()", "0,0,0"),
        ("var p = { x: 0 }; var o = { __proto__: p, m(){ [super.x] = [7]; return [this.x, p.x].join() } }; o.m()", "7,0"),
        ("var p = { x: 0 }; var o = { __proto__: p, m(){ ({ a: super.x } = { a: 8 }); return this.x } }; o.m()", "8"),
        ("var p = {}; var o = { __proto__: p, m(){ var k = \"z\"; [super[k], ...super.r] = [1, 2, 3]; return this.z + \"|\" + this.r } }; o.m()", "1|2,3"),
        ("class A { #x; m(){ [this.#x] = [9]; return this.#x } }; new A().m()", "9"),
        ("class A { #x; m(){ ({ q: this.#x = 4 } = {}); return this.#x } }; new A().m()", "4"),
        ("var a = []; for (a[0] of [5]); a[0]", "5"),
        ("var o = {}; var k = \"q\"; for (o[k] in { z: 1 }); o.q", "z"),
        ("class A { #x; m(){ for (this.#x of [6]); return this.#x } }; new A().m()", "6"),
        ("var p = {}; var o = { __proto__: p, m(){ for (super.x of [6, 7]); return [this.x, p.x].join() } }; o.m()", "7,"),
        ("var p = {}; var o = { __proto__: p, m(){ for ([super.x] of [[6]]); return this.x } }; o.m()", "6"),
        ("var o = {}; [1, o.m?.(), 2].join()", "1,,2"),
        ("var o = {}; var r = []; for (var i = 0; i < 3; i++) r.push(o.m?.()); r.length", "3"),
        ("var o = { m(){ return this } }; var k = \"m\"; [o[k]?.() === o, o?.[k]() === o].join()", "true,true"),
        ("var o = { m(a){ return a } }; o.m?.(...[4])", "4"),
        ("var f = (a, b) => a + b; f?.(...[1, 2])", "3"),
        ("class A { #m(){ return 1 } n(){ return this.#m?.() } }; new A().n()", "1"),
        ("class A { #x = 1; static g(o){ return o?.#x } }; [A.g(null), A.g(new A())].join()", ",1"),
        ("class A { #m(){ return this } static g(o){ return o?.#m() === o } }; A.g(new A())", "true"),
        ("var p = { x: { y: 3 } }; var o = { __proto__: p, m(){ return super.x?.y } }; o.m()", "3"),
        ("var p = { f(){ return this } }; var o = { __proto__: p, m(){ return [super.f?.() === this, super.g?.()].join() } }; o.m()", "true,"),
        ("var o = { a: { b: 1 } }; [delete o?.a.b, JSON.stringify(o), delete o.z?.q, delete null?.x].join()", "true,{\"a\":{}},true,true"),
        ("var k = \"b\"; var o = { a: { b: 1 } }; [delete o.a?.[k], JSON.stringify(o)].join()", "true,{\"a\":{}}"),
        ("class A { #f(s){ return this } t(){ return this.#f`x` === this } }; new A().t()", "true"),
        ("var o = { f(){ return this } }; var k = \"f\"; o[k]`x` === o", "true"),
        ("class A { o = { __proto__: { x: 3 }, m(){ return super.x } } }; new A().o.m()", "3"),
        ("var o = { __proto__: { x: 4 }, m(a = super.x){ return a } }; o.m()", "4"),
        ("var o = { __proto__: { x: 5 }, *g(){ yield 1; yield super.x } }; var it = o.g(); it.next(); it.next().value", "5"),
        ("function* g(){ var o = { [yield 1](){ return 2 }, __proto__: { q: 1 }, n(){ return super.q } }; return o } var it = g(); it.next(); var o = it.next(\"k\").value; o.k() + o.n()", "3"),
        ("var o = { __proto__: { x: 8 }, m(){ return [2].map(() => super.x).join() } }; o.m()", "8"),
        ("var o = { m(){ return super.x }, __proto__: { x: 9 } }; o.m()", "9"),
        ("var o = { get a(){ throw new RangeError(\"g\") } }; try { ({ ...o }); \"no\" } catch (e) { e.name + \":\" + e.message }", "RangeError:g"),
        ("var o = { async: 1, get: 2, set: 3, static: 4 }; o.async + o.get + o.set + o.static", "10"),
        ("var o = { async(){ return 1 }, get(){ return 2 }, set(){ return 3 } }; o.async() + o.get() + o.set()", "6"),
        ("var o = { \"a-b\": 1, 0.5: 2, [`t${1}`]: 3 }; Object.keys(o).join()", "a-b,0.5,t1"),
        ("var o = { m(){} }; o.m.call(null); typeof o.m.bind(1)", "function"),
        ("var o = { get x(){ return 1 } }; var d = Object.getOwnPropertyDescriptor(o, \"x\"); typeof d.get.call", "function"),
        ("var o = { [Symbol.toPrimitive](){ return 42 } }; o + 1", "43"),
    ]

    /// (source, jsc error text before the " (evaluating ...)" suffix)
    static let errors: [(String, String)] = [
        ("var o = { __proto__: null, m(){ return super.x } }; o.m()", "TypeError: null is not an object"),
    ]

    func testResultsMatchJSC() {
        for (src, want) in Self.cases {
            let (r, e) = run(src)
            XCTAssertEqual(r, want, "\(src) -> \(e ?? "")")
        }
    }

    func testErrorTextsMatchJSC() {
        for (src, want) in Self.errors {
            let (r, e) = run(src)
            XCTAssertNil(r, src)
            XCTAssertEqual(e, want, src)
        }
    }

    /// Spec over jsc: a tagged template whose tag is a super property calls it with `this` (EvaluateCall with the
    /// reference's GetThisValue, ES 13.3.11); jsc 2026 calls it with `this` undefined (sloppy: the global object).
    func testSuperTaggedTemplateThisSpecOverJsc() {
        let src = "var p = { f(s){ return this } }; var o = { __proto__: p, t(){ return super.f`x` === this } }; o.t()"
        XCTAssertEqual(run(src).0, "true")
    }

    /// A literal without a method that uses `super` gets no home-object local and no closeLoc (same code as before).
    func testNoHomeLocalWithoutSuper() {
        var o = JustOptions(); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var plain = "", withSuper = ""
        _ = try? JustNewFront.compileScript("var o = { a: 1, m(){ return 1 } }", heap: h, dump: true, dumpOut: &plain)
        _ = try? JustNewFront.compileScript("var o = { a: 1, m(){ return super.a } }", heap: h, dump: true, dumpOut: &withSuper)
        XCTAssertFalse(plain.contains("closeLoc"), plain)
        XCTAssertTrue(withSuper.contains("closeLoc"), withSuper)
    }

    /// No leaks: a third run on the same heap leaves no more live objects than the first two.
    /// (The `Symbol.toPrimitive` cases used to corrupt the heap: FIX-01, the slow arms publish vmSP / vmFP.)
    func testNoLeaks() {
        for (src, _) in Self.cases + Self.errors {
            var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment); o.maxCallDepth = 1 << 16
            let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
            defer { justHeapDestroy(h) }
            var dump = ""
            guard let entry = try? JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code else {
                XCTFail("compile: \(src)"); continue
            }
            justInstallMath(h)
            func run() -> Int {
                let v = justRun(h, entry)
                if v.bits != JustValue.exception.bits { justFree(h, v) } else { justFree(h, justTakeException(h)) }
                _ = justRunJobs(h)                                  // async cases: settle their promises
                _ = justCollectCycles(h)
                return h.pointee.liveObjects
            }
            let first = run(), second = run(), third = run()
            XCTAssertLessThanOrEqual(third, max(first, second), src)
        }
    }
}
