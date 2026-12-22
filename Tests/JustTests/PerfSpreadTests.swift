// PerfSpreadTests — PERF-SPREAD (docs/JUST.md 3k, the native-twins gate): the generic fast paths for keyed access
// (`o[k]`, `k in o`, `o[k] = v`), Object.keys / getOwnPropertySymbols off the enum cache, CopyDataProperties
// (`{...o}`, object rest) and Object.assign from cwe-data sources, ArraySpeciesCreate's default answer, arguments
// objects, atom string equality and Object.prototype.toString must answer exactly what the generic algorithms do:
// numeric key order, symbols, getters (and a getter deleting a later key), non-enumerable and read-only properties,
// prototypes, null-prototype sources, proxies, frozen targets, inherited setters / read-only properties, big-index
// keys, primitive receivers. Expected values are JavaScriptCore's (system jsc, captured 2026-12-10).

import XCTest
@testable import Just

final class PerfSpreadTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    func testFastPathsMatchJsc() {
        eval(Self.source, Self.expected)
    }

    func testSpeciesAndToString() {
        eval("""
        var a = [1, 2, 3]; var r = [];
        r.push(a.map(x => x * 2).join());
        class MyA extends Array {} var m = MyA.from([1, 2]).map(x => x); r.push(m instanceof MyA);
        var b = [1]; b.constructor = function () { return { length: 0 }; }; b.constructor[Symbol.species] = undefined;
        r.push(Array.isArray(b.filter(x => x)));
        var c = [1]; c.constructor = { [Symbol.species]: function (n) { this.len = n; } }; r.push(JSON.stringify(c.map(x => x)));
        var saved = Object.getOwnPropertyDescriptor(Array, Symbol.species);
        Object.defineProperty(Array, Symbol.species, { get() { r.push("species"); return undefined; }, configurable: true });
        [1].concat([2]); Object.defineProperty(Array, Symbol.species, saved);
        r.push(Object.prototype.toString.call([]), Object.prototype.toString.call({}), Object.prototype.toString.call(null),
               Object.prototype.toString.call(function () {}), Object.prototype.toString.call({ [Symbol.toStringTag]: "T" }),
               ({}).toString() === "[object Object]", typeof {} === "object", typeof "" === "string");
        (function () { r.push(Object.prototype.toString.call(arguments), arguments.length, typeof arguments[Symbol.iterator], arguments.callee === undefined); })(1, 2);
        (function () { "use strict"; try { arguments.callee; } catch (e) { r.push(e instanceof TypeError); } r.push(Object.keys(arguments).join()); })(7, 8);
        (function (x) { arguments[0] = 5; r.push(x); x = 6; r.push(arguments[0]); r.push(Object.getOwnPropertyNames(arguments).join()); })(1);
        r.join("|")
        """, "2,4,6|true|true|{\"0\":1,\"len\":1}|species|[object Array]|[object Object]|[object Null]|[object Function]|[object T]|true|true|true|[object Arguments]|2|function|false|true|0,1|5|6|0,length,callee")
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
var sym = Symbol("s");
// spread: numeric order, symbols, getters, non-enumerable, proto
var o = { b: 1, 2: "two", a: 2, 1: "one" }; o[sym] = 3;
var r = { ...o }; p(Object.keys(r)); p(r[sym]); p(Object.getOwnPropertySymbols(r).length);
var g = { get x() { log.push("x"); delete this.y; return 1; }, y: 2, z: 3 }; var log = [];
var r2 = { ...g }; p(r2); p(log); p(Object.getOwnPropertyDescriptor(r2, "x"));
var ne = Object.defineProperty({ a: 1 }, "h", { value: 9, enumerable: false }); p({ ...ne });
var ro = Object.defineProperty({ a: 1 }, "w", { value: 9, enumerable: true, writable: false }); var rr = { ...ro };
p(Object.getOwnPropertyDescriptor(rr, "w"));
var pr = { q: 1 }; pr.__proto__ = { inh: 1 }; p({ ...pr });
var nul = Object.create(null); nul.k = 1; var rn = { ...nul }; p(Object.getPrototypeOf(rn) === Object.prototype); p(rn);
var t2 = { a: 0, ...o, c: 5 }; p(Object.keys(t2));
var { b, ...rest } = o; p(rest); p(Object.keys(rest));
var px = new Proxy({ m: 1, n: 2 }, { ownKeys(t) { log.push("ownKeys"); return Reflect.ownKeys(t); } }); p({ ...px }); p(log);
var fz = Object.freeze({ f: 1 }); var rf = { ...fz }; rf.f = 2; p(rf.f); p(Object.isFrozen(rf));
var big = {}; for (var i = 0; i < 20; i++) big["k" + i] = i; var rb = { ...big }; rb.k21 = 1; p(Object.keys(rb).length); p(rb.k19);
var withJunk = { "__proto__x": 1 }; p({ ...withJunk });
var jp = JSON.parse('{"__proto__": 5, "a": 1}'); var sp = { ...jp }; p(Object.keys(sp)); p(Object.getPrototypeOf(sp) === Object.prototype);
// assign
var ta = Object.assign({}, jp); p(Object.keys(ta)); p(Object.getPrototypeOf(ta) === Object.prototype);
var setLog = []; var tgt = { set s(v) { setLog.push(v); } }; Object.assign(tgt, { s: 7, u: 1 }); p(setLog); p(Object.keys(tgt));
var ro2 = Object.freeze({ z: 1 }); try { Object.assign(ro2, { z: 2 }); p("no"); } catch (e) { p(e.constructor.name); }
var inhRO = Object.create(Object.defineProperty({}, "k", { value: 1, writable: false })); try { Object.assign(inhRO, { k: 2 }); p("no"); } catch (e) { p(e.constructor.name); }
p(Object.assign({}, o, { 3: "three" })); p(Object.assign({}, o)[sym]);
p(Object.keys(Object.assign([1, 2], { a: 1 })));
var victim = { a: 1, b: 2 }; var t3 = { set a(v) { delete victim.b; } }; Object.assign(t3, victim); p(Object.keys(t3));
// keys / in / get / put
p(Object.keys(o)); p(Object.keys([5, 6])); p(Object.keys("ab")); p(Object.keys(function () {})); p(Object.keys(ne));
var arr = [1, , 3]; p(1 in arr); p(0 in arr); p("length" in arr); p("push" in arr); p(arr["length"]); p(arr["1"]);
Array.prototype[1] = "proto1"; p(arr[1]); delete Array.prototype[1];
var gk = { get v() { return "got"; } }; var kv = "v"; p(gk[kv]); var kx = "toString"; p(typeof gk[kx]); p("v" in gk); p("nope" in gk);
var obj = {}; var kk = "dyn"; obj[kk] = 1; obj[kk] = 2; p(obj); p(Object.keys(obj));
var arr2 = []; arr2["4294967294"] = 1; arr2["2147483648"] = 2; p(arr2.length); p(arr2["2147483648"]);
var protoSet = []; var Pp = { set w(v) { protoSet.push(v); } }; var ch = Object.create(Pp); var kw = "w"; ch[kw] = 9; p(protoSet); p(Object.keys(ch));
var ne2 = Object.preventExtensions({}); "use strict"; ne2[kw] = 1; p(Object.keys(ne2));
(function () { "use strict"; var f = Object.freeze({ a: 1 }); var ka = "a"; try { f[ka] = 2; p("no"); } catch (e) { p(e.constructor.name); } })();
var str = "abc"; p(str["length"]); p(str[1]); p(sym in { [sym]: 1 });
var fa = [1, 2, 3]; fa[1] = 9; p(fa); var args = (function () { arguments[0] = 7; return arguments[0]; })(1); p(args);
p(Object.entries(o)); p(Object.values(o));
var proxyGet = new Proxy({}, { get(t, k) { return "P" + String(k); } }); var pk = "zz"; p(proxyGet[pk]);
var child = Object.create({ inh: 5 }); var ki = "inh"; p(child[ki]); p(ki in child);
out.join("|")
"""#

    static let expected = #"""
["1","2","b","a"]|3|1|{"x":1,"z":3}|["x"]|{"value":1,"writable":true,"enumerable":true,"configurable":true}|{"a":1}|{"value":9,"writable":true,"enumerable":true,"configurable":true}|{"q":1}|true|{"k":1}|["1","2","a","b","c"]|{"1":"one","2":"two","a":2}|["1","2","a"]|{"m":1,"n":2}|["x","ownKeys"]|2|false|21|19|{"__proto__x":1}|["__proto__","a"]|true|["a"]|true|[7]|["s","u"]|TypeError|TypeError|{"1":"one","2":"two","3":"three","b":1,"a":2}|3|["0","1","a"]|["a"]|["1","2","b","a"]|["0","1"]|["0","1"]|[]|["a"]|false|true|true|true|3||proto1|got|function|true|false|{"dyn":2}|["dyn"]|4294967295|2|[9]|[]|[]|TypeError|3|b|true|[1,9,3]|7|[["1","one"],["2","two"],["b",1],["a",2]]|["one","two",1,2]|Pzz|5|true
"""#
}
