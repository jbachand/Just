// RefcountLeakTests.swift — TEST-10: the intent of JeffJS's RefcountLeakTests + ObjectSizeRefLeakTests on Just.
// Each case is a construct run thousands of times; after a collection the heap (objects, payload records, counted
// bytes) is back where it was within a constant. A reference that is taken and never given back shows as a slope.
// Shapes already covered elsewhere (CycleCollectorTests, FunctionTests.testParameterStoreNoLeak, CollectionsTests,
// PromiseTests, WeakRefTests) are not repeated.

import XCTest
@testable import Just

final class RefcountLeakTests: JustInternalsCase {

    func testObjectLiteralMembers() {
        assertFlat("nested literals, arrays, closures, strings", setup: """
            function step(i) {
                var o = { a: i, b: 'x' + i, c: [i, { d: i }], e: function () { return i }, f: { g: { h: [] } } };
                return o.c[1].d + o.e() + o.b.length
            }
            """)
    }

    func testRedefiningAPropertyReleasesTheOldValue() {
        assertFlat("assign / defineProperty over a live key", setup: """
            var holder = { v: null, w: null };
            function step(i) {
                holder.v = { i: i, s: 'v' + i };
                Object.defineProperty(holder, 'w', { value: [i], writable: true, configurable: true, enumerable: true });
                holder['k' + (i % 4)] = { i: i };
                return holder.v.i
            }
            """)
    }

    func testArrayPushPopDoesNotRetainTheArray() {
        assertFlat("push / pop / splice / shift", setup: """
            function step(i) {
                var a = []; for (var k = 0; k < 8; k++) a.push({ k: k });
                a.pop(); a.shift(); a.splice(1, 2, { r: 1 }); a.unshift('s' + i);
                a.length = 2;
                return a.length
            }
            """)
    }

    func testBranchConditionsDoNotRetainTheirOperand() {
        assertFlat("if / && / || / ?: / while on objects", setup: """
            function step(i) {
                var o = { n: i }, p = null, s = 0;
                if (o) s++; if (!p) s++; if ({}) s++;
                s += (o && o.n) ? 1 : 0; s += (p || o).n > -1 ? 1 : 0;
                s += o ?? 1 ? 1 : 0;
                var k = 0; while ({ k: k } && k < 3) k++;
                return s + k
            }
            """)
    }

    func testCommonRenderShapes() {
        assertFlat("map / filter / join / spread / template / JSON", setup: """
            var items = []; for (var j = 0; j < 20; j++) items.push({ id: j, name: 'item' + j, tags: ['a', 'b'] });
            function step(i) {
                var html = items.filter(function (x) { return x.id % 2 }).map(function (x) {
                    return `<li id="${x.id}">${x.name} ${x.tags.join(',')}</li>`
                }).join('');
                var copy = { ...items[i % 20], extra: [...items[0].tags] };
                var back = JSON.parse(JSON.stringify(copy));
                return html.length + back.id
            }
            """, byteSlack: 8192)
    }

    /// A shape owns one counted reference to its prototype; Object.create / setPrototypeOf must not give the
    /// prototype a per-object count that is never returned (JeffJS: `p` ended a run with refcount 100 001).
    func testPrototypesAreOwnedByTheirShape() {
        assertFlat("Object.create / setPrototypeOf / class instances", setup: """
            var P = { m: function () { return 1 } };
            class K { constructor(i) { this.i = i } get g() { return this.i } }
            function step(i) {
                var a = Object.create(P), b = {}; Object.setPrototypeOf(b, P);
                var c = new K(i);
                return a.m() + b.m() + c.g
            }
            """)
        // The headline case stated directly: a prototype many objects were created from dies with them.
        let before = census()
        XCTAssertEqual(run("""
            (function () {
                var p = { tag: 1 }, keep = [];
                for (var i = 0; i < 20000; i++) keep.push(Object.create(p));
                var wr = new WeakRef(p); p = null; keep = null; globalThis.__wr = wr; return 'ok'
            })()
            """), "ok")
        _ = census()
        XCTAssertEqual(run("__wr.deref() === undefined"), "true", "the prototype outlived its instances")
        XCTAssertEqual(run("delete globalThis.__wr"), "true")
        let after = census()
        XCTAssertLessThanOrEqual(after.live - before.live, 4, "\(before) -> \(after)")
    }

    /// A loop that makes a fresh prototype (a fresh class / constructor) per iteration must not park one shape tree
    /// per prototype for ever.
    func testFreshPrototypeLoops() {
        assertFlat("fresh constructor per iteration", setup: """
            function step(i) {
                function C(v) { this.v = v } C.prototype.get = function () { return this.v };
                class D extends C { constructor() { super(i); this.w = 1 } }
                var d = new D(); return d.get() + d.w + new C(1).v
            }
            """)
    }

    func testBoundFunctionsReleaseTheirTarget() {
        assertFlat("bind chains", setup: """
            function step(i) {
                var o = { v: i }, f = function (a, b) { return this.v + a + b };
                var g = f.bind(o, 1).bind(null, 2);
                return g()
            }
            """)
    }

    func testClosureVariableStoresReleaseTheOldValue() {
        assertFlat("captured var / let stores, counters", setup: """
            function make() {
                var cur = null; let n = 0;
                return { set: function (v) { cur = { v: v }; n++ }, get: function () { return cur.v + n } }
            }
            var keep = make();
            function step(i) {
                keep.set(i); keep.set('s' + i);
                var m = make(); m.set([i]); return m.get()
            }
            """)
    }

    func testCapturedFramesReleaseTheirSlots() {
        assertFlat("closures over loop bindings", setup: """
            function step(i) {
                var fs = [];
                for (let k = 0; k < 4; k++) { let big = { k: k, arr: [k, k] }; fs.push(function () { return big.k }) }
                var s = 0; for (var f of fs) s += f(); return s
            }
            """)
    }

    func testFindLastAndCallbackSites() {
        assertFlat("findLast / reduce / sort / forEach callbacks", setup: """
            var arr = []; for (var j = 0; j < 16; j++) arr.push({ v: j });
            function step(i) {
                var a = arr.findLast(function (x) { return x.v === -1 });
                var b = arr.findLastIndex(function (x) { return x.v === 3 });
                var r = arr.reduce(function (acc, x) { return acc + x.v }, 0);
                var s = arr.slice().sort(function (x, y) { return y.v - x.v })[0].v;
                arr.forEach(function (x) { x.t = { i: i } });
                return (a === undefined) + b + r + s
            }
            """)
    }

    func testCollectionsChurn() {
        assertFlat("Map / Set churn keeps no records", setup: """
            var m = new Map(), s = new Set();
            function step(i) {
                var k = { i: i };
                m.set(k, [i]); s.add(k); m.set('s' + i, k);
                if (m.size > 32) { m.clear(); s.clear() }
                var t = new Map([[1, {}], [2, {}]]); t.delete(1);
                return t.size
            }
            """)
    }

    func testWeakCollectionsDoNotOwnTheirKeys() {
        // The backing hash tables retain capacity for one batch of outstanding keys until we collect.
        // Compare equally sized batches and check the lifetime of a key that its value refers back to.
        assertFlat("WeakMap / WeakSet keys die", setup: """
            var wm = new WeakMap(), ws = new WeakSet(), sample;
            function step(i) {
                var k = { i: i };
                wm.set(k, { back: k }); ws.add(k);
                if (i === 0) sample = new WeakRef(k);
                return wm.has(k) && ws.has(k)
            }
            """, warmup: 4000)
        XCTAssertEqual(run("sample.deref() === undefined"), "true")
    }

    func testExceptionsAndErrors() {
        assertFlat("throw / catch / finally, Error with cause and a read stack", setup: """
            function thrower(i) { throw new TypeError('t' + i, { cause: { i: i } }) }
            function step(i) {
                var n = 0;
                try { thrower(i) } catch (e) { n += e.stack.length > 0 ? 1 : 0; n += e.cause.i === i ? 1 : 0 } finally { n++ }
                try { null.x } catch (e) { n += e instanceof TypeError ? 1 : 0 }
                try { throw { plain: [i] } } catch ({ plain }) { n += plain.length }
                try { new AggregateError([new Error('a')], 'm') } catch (e) {}
                return n
            }
            """)
    }

    func testGeneratorsAsyncAndIterators() {
        assertFlat("generators run to the end / closed early, async functions, iterators", setup: """
            function* gen(n) { try { for (var k = 0; k < n; k++) yield { k: k } } finally { } }
            async function af(x) { var v = await x; return { v: v } }
            function step(i) {
                var s = 0; for (var o of gen(4)) s += o.k;
                for (var o of gen(10)) { if (o.k == 2) break }
                var g = gen(3); g.next(); g.return(1);
                af(i).then(function (r) { s += r.v });
                var [a, b, ...rest] = [1, 2, 3, 4];
                var it = [1, 2, 3][Symbol.iterator](); it.next();
                return s + a + b + rest.length
            }
            """)
    }

    func testBuiltinsDoNotLeak() {
        assertFlat("builtins sweep", setup: """
            function step(i) {
                var s = 'abc' + i, n = 0;
                n += s.split('').length + s.replace(/b/g, 'x').length + s.toUpperCase().length + s.padStart(8).length;
                n += /(\\d+)/.exec(s) ? 1 : 0; n += [...s.matchAll(/./g)].length; n += s.replaceAll('a', 'z').length;
                n += Object.keys({ a: 1, b: 2 }).length + Object.entries({ c: 3 }).length;
                n += Object.getOwnPropertyDescriptor({ d: 4 }, 'd').value + (Object.hasOwn({ e: 1 }, 'e') ? 1 : 0);
                n += Reflect.ownKeys([1]).length + Reflect.get({ f: 1 }, 'f');
                n += new Proxy({ g: 1 }, { get: function (t, k) { return t[k] } }).g;
                n += Symbol('d' + i).description.length + (Symbol.iterator in []) ? 1 : 0;
                n += new Number(i).valueOf() + new String('q').length + (new Boolean(true).valueOf() ? 1 : 0);
                n += new Uint8Array([1, 2, 3]).map(function (x) { return x * 2 })[2];
                n += new Date(i * 1000).getTime() > -1 ? 1 : 0;
                n += JSON.stringify({ a: [i, { b: 'c' }] }).length + JSON.parse('{"x":[1,2,{"y":3}]}').x.length;
                n += String(Object.prototype.toString.call([])).length;
                n += Array.from({ length: 3 }, function (_, k) { return k }).length;
                n += [3, 1, 2].toSorted().at(-1) + structuredCloneLike({ a: [1] }).a.length;
                return n
            }
            function structuredCloneLike(o) { return JSON.parse(JSON.stringify(o)) }
            """, byteSlack: 8192)
    }

    /// A value produced by ToString of an object is owned by its one holder (JeffJS left one count per conversion):
    /// counted bytes come back after the holders die.
    func testConversionResultsAreNotOverRetained() {
        assertFlat("ToString / ToPrimitive results", setup: """
            var o = { toString: function () { return 'obj-' + this.n }, n: 1 };
            // Bounded calculated names exercise ToPropertyKey without growing the shape cache.
            var key = { toString: function () { return 'key-' + (o.n % 16) } };
            var v = { valueOf: function () { return 41 } };
            function step(i) {
                o.n = i;
                var a = String(o), b = '' + o, c = `${o}`, d = [o, o].join('|'), e = v + 1;
                var f = { [key]: 1 };
                return a.length + b.length + c.length + d.length + e + Object.keys(f)[0].length
            }
            """)
    }

    func testAccessorsAndPrivateFields() {
        assertFlat("getters / setters / class private fields and statics", setup: """
            class A {
                #x; static count = 0;
                constructor(v) { this.#x = { v: v }; A.count++ }
                get x() { return this.#x.v } set x(v) { this.#x = { v: v } }
                #m() { return this.#x }
                m() { return this.#m().v }
            }
            function step(i) {
                var a = new A(i); a.x = 'n' + i;
                var o = { get g() { return [i] }, set s(v) { this._s = { v } } }; o.s = i;
                return a.m().length + o.g.length + o._s.v.v
            }
            """)
    }

    func testArgumentsSpreadAndRest() {
        assertFlat("arguments object, spread calls, rest params, default params", setup: """
            function sum() { var s = 0; for (var k = 0; k < arguments.length; k++) s += arguments[k].v; return s }
            function rest(a, ...r) { return a.v + r.length }
            function dflt(a = { v: 1 }, b = [a]) { return a.v + b.length }
            function step(i) {
                var xs = [{ v: 1 }, { v: 2 }, { v: i }];
                return sum(...xs) + rest(...xs) + dflt() + dflt({ v: 2 }) + Math.max(...[1, 2, 3])
            }
            """)
    }
}
