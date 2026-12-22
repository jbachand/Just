// JSONStringifyTests — BLT-24. Expected values are captured from the system jsc (the probe scripts are the JS in the
// comments). Values are built through the runtime API (the front end cannot compile strings/arrays yet); the table at
// the end runs real JS when the construct compiles (counted, never failing on `unsupported`).

import XCTest
@testable import Just

final class JSONStringifyTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var fn: JustValue = .undefined
    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        let json = ctx.get(ctx.global, "JSON")
        fn = ctx.get(json, "stringify"); ctx.release(json)
    }
    override func tearDown() { ctx.release(fn); ctx = nil; rt.teardown(); rt = nil }

    // MARK: helpers
    func str(_ s: String) -> JustValue { ctx.string(s) }
    func obj(_ kv: [(String, JustValue)]) -> JustValue {
        let o = ctx.makeObject()
        for (k, v) in kv { ctx.set(o, k, v) }
        return o
    }
    func arr(_ vs: [JustValue]) -> JustValue { ctx.makeArray(vs) }
    /// Result string, "undefined" for undefined, "!Name: message" for a throw. Arguments consumed.
    func S(_ v: JustValue, _ replacer: JustValue = .undefined, _ space: JustValue = .undefined) -> String {
        let r = ctx.call(fn, this: .undefined, args: [v, replacer, space])
        defer { ctx.release(r); ctx.release(v); ctx.release(replacer); ctx.release(space) }
        if r.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "!" + (ctx.string(of: e) ?? "?")
        }
        if r.isUndefined { return "undefined" }
        return ctx.string(of: r) ?? "?"
    }
    func native(_ name: String, _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue) -> JustValue {
        ctx.makeFunction(name: name, length: 2, body)
    }
    func utf16(_ u: [UInt16]) -> JustValue { u.withUnsafeBufferPointer { justNewStringUTF16(ctx.h, $0.baseAddress!, $0.count) } }

    // MARK: scalars
    func testScalars() {
        XCTAssertEqual(S(.int(1)), "1")
        XCTAssertEqual(S(ctx.number(1.5)), "1.5")
        XCTAssertEqual(S(.double(-0.0)), "0")
        XCTAssertEqual(S(.double(.nan)), "null")
        XCTAssertEqual(S(.double(.infinity)), "null")
        XCTAssertEqual(S(ctx.number(1e21)), "1e+21")
        XCTAssertEqual(S(ctx.number(1.2345678901234568e20)), "123456789012345680000")
        XCTAssertEqual(S(.trueValue), "true")
        XCTAssertEqual(S(.null), "null")
        XCTAssertEqual(S(.undefined), "undefined")
        XCTAssertEqual(S(str("a\"b")), "\"a\\\"b\"")
    }
    func testEscapes() {
        // JSON.stringify("\u0000\u0001\b\t\n\u000b\f\r\u001f")
        XCTAssertEqual(S(str("\u{0}\u{1}\u{8}\t\n\u{b}\u{c}\r\u{1f}")), "\"\\u0000\\u0001\\b\\t\\n\\u000b\\f\\r\\u001f\"")
        // JSON.stringify("\\/\x7f\u2028") : only controls, quote, backslash escape
        XCTAssertEqual(S(str("\\/\u{7f}\u{2028}")), "\"\\\\/\u{7f}\u{2028}\"")
        // lone surrogates escape lowercase; pairs stay
        XCTAssertEqual(S(utf16([0xD834, 0xDD1E, 0xD834, 0x20, 0xDD1E])), "\"\u{1D11E}\\ud834 \\udd1e\"")
        XCTAssertEqual(S(utf16([0xDFFF, 0x22, 0x1F])), "\"\\udfff\\\"\\u001f\"")
        // long Latin-1 run with an escape in each SWAR word position
        for p in 0..<20 {
            var s = String(repeating: "x", count: 20); s.insert("\"", at: s.index(s.startIndex, offsetBy: p))
            XCTAssertEqual(S(str(s)), "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"")
        }
        XCTAssertEqual(S(obj([("a\"b", .int(1))])), "{\"a\\\"b\":1}")
    }
    func testBigIntThrows() {
        let b = ctx.eval(source: "1n", filename: "t.js")
        if b.isBigInt {
            XCTAssertEqual(S(b), "!TypeError: JSON.stringify cannot serialize BigInt.")
            let b2 = ctx.eval(source: "1n", filename: "t.js")
            XCTAssertEqual(S(obj([("a", b2)])), "!TypeError: JSON.stringify cannot serialize BigInt.")
        } else { ctx.release(b); if ctx.hasException { ctx.release(ctx.takeException()) } }
    }

    // MARK: objects and arrays
    func testObjectsArrays() {
        // JSON.stringify({a:undefined,b:()=>1,d:NaN,e:-0,f:Infinity})  -> {"d":null,"e":0,"f":null}
        XCTAssertEqual(S(obj([("a", .undefined), ("d", .double(.nan)), ("e", .double(-0.0)), ("f", .double(.infinity))])),
                       "{\"d\":null,\"e\":0,\"f\":null}")
        let f = native("f") { _, _, _ in .int(1) }
        XCTAssertEqual(S(obj([("b", f)])), "{}")
        XCTAssertEqual(S(arr([.undefined, native("g") { _, _, _ in .int(1) }, .int(3)])), "[null,null,3]")
        // key order: indices ascending, then insertion order
        XCTAssertEqual(S(obj([("b", .int(1)), ("2", .int(2)), ("a", .int(3)), ("1", .int(4))])), "{\"1\":4,\"2\":2,\"b\":1,\"a\":3}")
        XCTAssertEqual(S(obj([])), "{}"); XCTAssertEqual(S(arr([])), "[]")
        XCTAssertEqual(S(arr([arr([]), obj([])]), .undefined, .int(2)), "[\n  [],\n  {}\n]")
        // holes
        let a = ctx.makeArray(); ctx.set(a, index: 2, .int(7))
        XCTAssertEqual(S(a), "[null,null,7]")
        // non-enumerable and accessor properties
        let o = ctx.makeObject()
        _ = ctx.define(o, "hidden", .int(1), attributes: [])
        ctx.set(o, "shown", .int(2))
        let getter = native("get") { _, _, _ in .int(42) }
        _ = ctx.defineAccessor(o, "acc", getter: getter, setter: .undefined, attributes: .all)
        XCTAssertEqual(S(o), "{\"shown\":2,\"acc\":42}")
    }
    func testGap() {
        let mk = { self.obj([("a", self.arr([.int(1), self.obj([("b", .int(2))])])), ("c", self.obj([]))]) }
        XCTAssertEqual(S(mk(), .undefined, .int(2)), "{\n  \"a\": [\n    1,\n    {\n      \"b\": 2\n    }\n  ],\n  \"c\": {}\n}")
        XCTAssertEqual(S(mk(), .undefined, str("abcdefghijklmnop")).prefix(14), "{\nabcdefghij\"a")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, .int(20)), "{\n          \"a\": 1\n}")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, ctx.number(0.9)), "{\"a\":1}")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, .int(-5)), "{\"a\":1}")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, .double(.infinity)), "{\n          \"a\": 1\n}")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, .trueValue), "{\"a\":1}")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, str("\t")), "{\n\t\"a\": 1\n}")
        // Number/String wrapper objects as space
        let n = justToObject(ctx.h, .int(3)), w = justToObject(ctx.h, str("xy"))
        ctx.set(n, "valueOf", native("v") { _, _, _ in .int(3) })      // Number.prototype is BLT-14's: own methods
        ctx.set(w, "toString", native("t") { c, _, _ in c.string("xy") })
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, n), "{\n   \"a\": 1\n}")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, w), "{\nxy\"a\": 1\n}")
    }

    // MARK: toJSON, replacers, wrappers
    func testToJSON() {
        // {toJSON(k){return "k="+k}}  -> "k=" ; nested -> {"x":"k=x"} ; in array -> ["k=string0"]
        let mk: () -> JustValue = { self.obj([("toJSON", self.native("toJSON") { c, _, a in c.string("k=" + (c.string(of: a[0]) ?? "")) })]) }
        XCTAssertEqual(S(mk()), "\"k=\"")
        XCTAssertEqual(S(obj([("x", mk())])), "{\"x\":\"k=x\"}")
        XCTAssertEqual(S(arr([mk(), mk()])), "[\"k=0\",\"k=1\"]")
        XCTAssertEqual(S(obj([("a", .int(1)), ("toJSON", .int(1))])), "{\"a\":1,\"toJSON\":1}")
        let thrower = obj([("toJSON", native("t") { c, _, _ in c.throwError("boom") })])
        XCTAssertEqual(S(thrower), "!Error: boom")
    }
    func testReplacerFunction() {
        // replacer doubles numbers: {"a":2,"b":4}
        let dbl = native("r") { c, _, a in a[1].isNumber ? c.number(a[1].number * 2) : c.retain(a[1]) }
        XCTAssertEqual(S(obj([("a", .int(1)), ("b", .int(2))]), dbl), "{\"a\":2,\"b\":4}")
        // root call: key "", this = wrapper {"": value}
        let root = native("r") { c, this, a in
            if (c.string(of: a[0]) ?? "x").isEmpty {
                let inner = c.get(this, "")
                let same = justSameValue(inner, a[1]); c.release(inner)
                let o = c.makeObject(); c.set(o, "z", .bool(same)); return o
            }
            return c.retain(a[1])
        }
        XCTAssertEqual(S(obj([("a", .int(1))]), root), "{\"z\":true}")
        // replacer returning undefined drops, in arrays gives null
        let drop = { self.native("r") { c, _, a in (c.string(of: a[0]) == "b" || c.string(of: a[0]) == "1") ? .undefined : c.retain(a[1]) } }
        XCTAssertEqual(S(obj([("a", .int(1)), ("b", .int(2))]), drop()), "{\"a\":1}")
        XCTAssertEqual(S(arr([.int(1), .int(2), .int(3)]), drop()), "[1,null,3]")
        // replacer exception
        XCTAssertEqual(S(obj([("a", .int(1))]), native("r") { c, _, _ in c.throwError("rr") }), "!Error: rr")
    }
    func testReplacerArray() {
        // {a:1,b:2,c:3} with ["c","a","c",1,new String("b")]  -> {"c":3,"a":1,"b":2}
        let wb = justToObject(ctx.h, str("b"))
        ctx.set(wb, "toString", native("t") { c, _, _ in c.string("b") })     // String.prototype is BLT-18's
        let list = arr([str("c"), str("a"), str("c"), .int(1), wb])
        XCTAssertEqual(S(obj([("a", .int(1)), ("b", .int(2)), ("c", .int(3))]), list), "{\"c\":3,\"a\":1,\"b\":2}")
        XCTAssertEqual(S(obj([("1", .int(1)), ("a", .int(2))]), arr([.int(1)])), "{\"1\":1}")
        // applies to nested objects and arrays of objects; {a:{a:1,b:2},b:2},["a"] -> {"a":{"a":1}}
        XCTAssertEqual(S(obj([("a", obj([("a", .int(1)), ("b", .int(2))])), ("b", .int(2))]), arr([str("a")])), "{\"a\":{\"a\":1}}")
        XCTAssertEqual(S(arr([obj([("a", .int(1)), ("b", .int(2))])]), arr([str("b")])), "[{\"b\":2}]")
        XCTAssertEqual(S(obj([("a", .int(1))]), arr([])), "{}")
        // non-array, non-function replacer is ignored
        XCTAssertEqual(S(obj([("a", .int(1))]), obj([])), "{\"a\":1}")
    }
    func testWrappers() {
        XCTAssertEqual(S(justToObject(ctx.h, .falseValue)), "false")
        // (Number.prototype / String.prototype methods are BLT-14 / BLT-18: wrappers carry their own valueOf / toString)
        func num(_ i: Int32) -> JustValue { let w = justToObject(ctx.h, .int(i)); ctx.set(w, "valueOf", native("v") { _, _, _ in .int(i) }); return w }
        let sw = justToObject(ctx.h, str("s")); ctx.set(sw, "toString", native("t") { c, _, _ in c.string("s") })
        XCTAssertEqual(S(num(3)), "3")
        XCTAssertEqual(S(sw), "\"s\"")
        XCTAssertEqual(S(obj([("n", num(3))])), "{\"n\":3}")
        // new Number(2) with valueOf -> 7 : ToNumber(value) is observed
        let n = justToObject(ctx.h, .int(2))
        ctx.set(n, "valueOf", native("v") { _, _, _ in .int(7) })
        XCTAssertEqual(S(n), "7")
        let n2 = justToObject(ctx.h, .int(2))
        ctx.set(n2, "valueOf", native("v") { c, _, _ in c.throwError("vo") })
        XCTAssertEqual(S(n2), "!Error: vo")
    }

    // MARK: cycles, mutation, generic paths
    func testCycles() {
        let a = ctx.makeObject(); ctx.set(a, "a", ctx.retain(a))
        XCTAssertEqual(S(a), "!TypeError: JSON.stringify cannot serialize cyclic structures.")
        let r = ctx.makeArray(); ctx.set(r, index: 0, ctx.retain(r))
        XCTAssertEqual(S(r), "!TypeError: JSON.stringify cannot serialize cyclic structures.")
        let p = ctx.makeObject(), q = ctx.makeObject(), z = ctx.makeObject()
        ctx.set(p, "b", ctx.retain(q)); ctx.set(q, "c", ctx.retain(z)); ctx.set(z, "d", ctx.retain(p))
        XCTAssertEqual(S(p), "!TypeError: JSON.stringify cannot serialize cyclic structures.")
        // shared, not cyclic
        let shared = obj([("x", .int(1))])
        XCTAssertEqual(S(obj([("a", ctx.retain(shared)), ("b", ctx.retain(shared))])), "{\"a\":{\"x\":1},\"b\":{\"x\":1}}")
        ctx.release(shared)
    }
    func testDeepNesting() {
        var v = ctx.makeArray()
        for _ in 0..<100_000 { v = arr([v]) }
        let s = S(v)
        XCTAssertEqual(s.count, 200_002)
    }
    func testMutationDuringSerialization() {
        // {a:1,b:2,c:3} with a replacer that deletes this.b at "a" -> {"a":1,"c":3}
        let del = native("r") { c, this, a in
            if c.string(of: a[0]) == "a" { _ = c.delete(this, "b") }
            return c.retain(a[1])
        }
        XCTAssertEqual(S(obj([("a", .int(1)), ("b", .int(2)), ("c", .int(3))]), del), "{\"a\":1,\"c\":3}")
        // adding a key does not add it (snapshot)
        let add = native("r") { c, this, a in
            if c.string(of: a[0]) == "a" { c.set(this, "d", .int(4)) }
            return c.retain(a[1])
        }
        XCTAssertEqual(S(obj([("a", .int(1)), ("b", .int(2)), ("c", .int(3))]), add), "{\"a\":1,\"b\":2,\"c\":3}")
        // array shrinking during the walk: length fixed at start -> [1,null,null]
        let a = arr([.int(1), .int(2), .int(3)])
        let shrink = native("r") { c, this, a2 in
            if c.string(of: a2[0]) == "0" { _ = justArraySetLength(c.h, this.objPtr, 1) }
            return c.retain(a2[1])
        }
        XCTAssertEqual(S(a, shrink), "[1,null,null]")
    }
    func testDictionaryAndWideKeys() {
        let o = ctx.makeObject()
        for i in 0..<40 { ctx.set(o, "k\(i)", .int(Int32(i))) }
        for i in 0..<40 where i % 3 != 0 { _ = ctx.delete(o, "k\(i)") }
        var want = "{"; var first = true
        for i in 0..<40 where i % 3 == 0 { want += (first ? "" : ",") + "\"k\(i)\":\(i)"; first = false }
        XCTAssertEqual(S(o), want + "}")
        // keys and values outside Latin-1
        XCTAssertEqual(S(obj([("\u{4e2d}", str("\u{e9}\u{4e2d}"))])), "{\"\u{4e2d}\":\"\u{e9}\u{4e2d}\"}")
        XCTAssertEqual(S(obj([("a", .int(1))]), .undefined, str("\u{e9}\u{4e2d}")), "{\n\u{e9}\u{4e2d}\"a\": 1\n}")
    }
    func testRawJSON() {
        let raw = justJSONNewRaw(ctx.h, str("12345678901234567890"))
        XCTAssertEqual(justJSONIsRawJSONCall(raw), true)  // borrowed
        XCTAssertEqual(S(raw), "12345678901234567890")
        XCTAssertEqual(S(arr([justJSONNewRaw(ctx.h, str("null")), justJSONNewRaw(ctx.h, str("\"s\""))])), "[null,\"s\"]")
        XCTAssertEqual(S(obj([("a", justJSONNewRaw(ctx.h, str("1")))]), .undefined, .int(1)), "{\n \"a\": 1\n}")
        let plain = ctx.makeObject(); XCTAssertEqual(justJSONIsRawJSONCall(plain), false); ctx.release(plain)
    }
    func justJSONIsRawJSONCall(_ v: JustValue) -> Bool {
        var a = [v.bits]
        let r = a.withUnsafeMutableBytes { justJSONIsRawJSON(UnsafeMutableRawPointer(rt.heap), JustValue.undefined.bits, $0.baseAddress!, 1, UnsafeMutableRawPointer(rt.heap)) }
        return r == JustValue.trueValue.bits
    }

    // MARK: shape
    func testNameLength() {
        let json = ctx.get(ctx.global, "JSON")
        let f = ctx.get(json, "stringify")
        XCTAssertEqual(ctx.string(of: ctx.get(f, "name")), "stringify")
        XCTAssertEqual(ctx.get(f, "length").int32, 3)
        ctx.release(f); ctx.release(json)
    }

    // MARK: JS-level table (runs where the front end compiles it; expected from jsc)
    func testJSTable() {
        let cases: [(String, String)] = [
            ("JSON.stringify({a:1,b:{c:2}})", "{\"a\":1,\"b\":{\"c\":2}}"),
            ("JSON.stringify({a:1},null,2)", "{\n  \"a\": 1\n}"),
            ("JSON.stringify({a:undefined,d:NaN})", "{\"d\":null}"),
            ("JSON.stringify([1,2,3])", "[1,2,3]"),
            ("JSON.stringify('x\\n')", "\"x\\n\""),
            ("JSON.stringify({a:1,b:2},function(k,v){return typeof v==='number'?v*2:v})", "{\"a\":2,\"b\":4}"),
            ("JSON.stringify({toJSON:function(k){return 'k='+k}})", "\"k=\""),
        ]
        var ran = 0
        for (src, want) in cases {
            let v = ctx.eval(source: src, filename: "t.js")
            defer { ctx.release(v) }
            if v.isException { ctx.release(ctx.takeException()); continue }
            ran += 1
            XCTAssertEqual(ctx.string(of: v), want, src)
        }
        print("JSONStringify JS table: ran \(ran)/\(cases.count)")
    }
}
