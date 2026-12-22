// ObjectBuiltinTests.swift — BLT-02 (Builtins/ObjectFamily.swift, ObjectStatics.swift, ObjectStaticsIter.swift).
// Two layers, every expected value captured from the system jsc (`String((0, eval)(src))`, error `message`s):
//   * jsCases: JS through JustContext.eval (the prototype compiler: no strings/arrays/element access yet, so the
//     cases use numbers and object literals; a case the compiler refuses is counted as skipped, not failed);
//   * the natives through the runtime API (string keys, error texts, iteration, accessors).

import XCTest
@testable import Just

final class ObjectBuiltinTests: XCTestCase {

    static let jsCases: [(String, String)] = [
        ("Object.keys({a:1,b:2,c:3}).length", "3"),
        ("Object.values({a:1,b:2}).length", "2"),
        ("Object.entries({a:1,b:2,c:3}).length", "3"),
        ("Object.getOwnPropertyNames({a:1,b:2}).length", "2"),
        ("Object.getOwnPropertySymbols({a:1}).length", "0"),
        ("Object.getPrototypeOf(Object.create(null)) === null", "true"),
        ("var p={x:1}; var o=Object.create(p); o.x", "1"),
        ("var p={x:1}; var o=Object.create(p); p.isPrototypeOf(o)", "true"),
        ("var p={x:1}; var o=Object.create(p); o.isPrototypeOf(p)", "false"),
        ("Object.isFrozen(Object.freeze({a:1}))", "true"),
        ("Object.isSealed(Object.seal({a:1}))", "true"),
        ("Object.isFrozen(Object.seal({a:1}))", "false"),
        ("Object.isFrozen({})", "false"),
        ("var o={a:1,b:2}; Object.preventExtensions(o); delete o.a; Object.isSealed(o)", "false"),
        ("var s=Symbol(); var o={[s]:1}; Object.preventExtensions(o); delete o[s]; Object.isFrozen(o)", "true"),
        ("var o={get x(){}, y:1}; Object.defineProperty(o,'x',{configurable:false}); Object.preventExtensions(o); delete o.y; Object.isFrozen(o)", "true"),
        ("var o={y:1, x:2}; Object.defineProperty(o,'x',{configurable:false}); Object.preventExtensions(o); delete o.y; Object.isSealed(o) && !Object.isFrozen(o)", "true"),
        ("var o=[1]; o.x=2; Object.preventExtensions(o); delete o.x; !Object.isSealed(o) && !Object.isFrozen(o)", "true"),
        ("Object.isExtensible(Object.preventExtensions({}))", "false"),
        ("Object.isExtensible({})", "true"),
        ("Object.isFrozen(1)", "true"),
        ("Object.isExtensible(1)", "false"),
        ("Object.is(0, -0)", "false"),
        ("Object.is(NaN, NaN)", "true"),
        ("Object.is(1, 1)", "true"),
        ("Object.assign({a:1},{b:2},{c:3}).c", "3"),
        ("Object.assign({a:1},null,undefined,{a:4}).a", "4"),
        ("var o={}; o.__proto__ === Object.prototype", "true"),
        ("var o={}; var p={y:3}; o.__proto__ = p; o.y", "3"),
        ("var o={}; o.__proto__ = 5; Object.getPrototypeOf(o) === Object.prototype", "true"),
        ("Object.prototype.__proto__ === null", "true"),
        ("var a={}; var b=Object.create(a); var r=0; try { Object.setPrototypeOf(a,b) } catch(e) { r=1 } r", "1"),
        ("var r=0; try { Object.setPrototypeOf(Object.prototype, {}) } catch(e) { r=1 } r", "1"),
        ("var r=0; try { Object.defineProperty(1, 1, {}) } catch(e) { r=1 } r", "1"),
        ("var o=Object.defineProperty({}, 1, {value: 7}); Object.getOwnPropertyDescriptor(o, 1).value", "7"),
        ("var o=Object.defineProperty({}, 1, {value: 7}); Object.getOwnPropertyDescriptor(o, 1).writable", "false"),
        ("var o=Object.defineProperty({}, 1, {value: 7}); Object.keys(o).length", "0"),
        ("var o=Object.defineProperties({}, {a:{value:1, enumerable:true}, b:{value:2}}); Object.keys(o).length + Object.getOwnPropertyNames(o).length", "3"),
        ("var o=Object.create({}, {a:{value:9, enumerable:true}}); o.a", "9"),
        ("Object.getOwnPropertyDescriptor({}, 1) === undefined", "true"),
        ("Object.getOwnPropertyDescriptors({a:1,b:2}).b.value", "2"),
        ("Object.fromEntries(Object.entries({a:1,b:2})).b", "2"),
        ("Object.hasOwn({a:1}, 1)", "false"),
        ("var o=Object(); Object.getPrototypeOf(o) === Object.prototype", "true"),
        ("var o={}; Object(o) === o", "true"),
        ("var o={}; new Object(o) === o", "true"),
        ("Object.length", "1"),
        ("Object.prototype.constructor === Object", "true"),
        ("Object.getPrototypeOf(Object) === Object.getPrototypeOf(function(){})", "true"),
        ("var o={get x(){ return 4 }}; Object.values(o).length", "1"),
        ("var n=0; var o={get a(){ n++; return 1 }}; Object.assign({}, o); n", "1"),
        ("var s=Object.seal({a:1}); s.a=5; s.a", "5"),
        ("var f=Object.freeze({a:1}); f.a=5; f.a", "1"),
        ("Object.freeze(5)", "5"),
        ("Object.preventExtensions(6)", "6"),
        ("var o={a:1}; Object.setPrototypeOf(o, null); Object.getPrototypeOf(o) === null", "true"),
        ("Object.setPrototypeOf(3, null)", "3"),
        ("var r=0; try { Object.create(1) } catch(e) { r=1 } r", "1"),
        ("var r=0; try { Object.values(null) } catch(e) { r=1 } r", "1"),
        ("var r=0; try { Object.keys(undefined) } catch(e) { r=1 } r", "1"),
        ("Object.prototype.isPrototypeOf(Object.create(null))", "false"),
        ("var o={}; o.valueOf() === o", "true"),
        ("({}).propertyIsEnumerable(1)", "false"),
    ]

    func testJSCases() {
        let rt = JustRuntime(), cx = rt.newContext()
        var ran = 0, skipped: [String] = []
        for (src, want) in Self.jsCases {
            let v = cx.eval(source: src, filename: "case.js")
            if v.isException {
                let e = cx.takeException()
                let m = cx.get(e, "message"); let text = cx.string(of: m) ?? "?"
                cx.release(m); cx.release(e)
                if text.hasPrefix("Just: unsupported") { skipped.append(src); continue }
                XCTFail("\(src): threw \(text)"); continue
            }
            XCTAssertEqual(justDisplay(v), want, src)
            cx.release(v); ran += 1
        }
        print("ObjectBuiltinTests: \(ran) JS cases ran, \(skipped.count) skipped (compiler): \(skipped)")
        XCTAssertGreaterThan(ran, 40)
    }

    // MARK: runtime-API layer

    var rt: JustRuntime!
    var cx: JustContext!
    override func setUp() { rt = JustRuntime(); cx = rt.newContext() }
    override func tearDown() { cx = nil; rt = nil }

    var objectCtor: JustValue { cx.get(cx.global, "Object") }
    func fn(_ name: String) -> JustValue { let o = objectCtor; defer { cx.release(o) }; return cx.get(o, name) }
    func protoFn(_ name: String) -> JustValue {
        let o = objectCtor; let p = cx.get(o, "prototype"); defer { cx.release(o); cx.release(p) }
        if name == "__proto__" { return p }
        return cx.get(p, name)
    }
    func call(_ name: String, _ args: [JustValue], this: JustValue = .undefined) -> JustValue {
        let f = fn(name); defer { cx.release(f) }
        return cx.call(f, this: this, args: args)
    }
    func callProto(_ name: String, this: JustValue, _ args: [JustValue]) -> JustValue {
        let f = protoFn(name); defer { cx.release(f) }
        return cx.call(f, this: this, args: args)
    }
    /// The pending exception's "Name: message".
    func thrown(_ v: JustValue, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard v.isException else { XCTFail("did not throw: \(justDisplay(v))", file: file, line: line); cx.release(v); return "" }
        let e = cx.takeException()
        let m = cx.get(e, "message")       // `name` is Error.prototype's (BLT-04): the class type is read instead
        defer { cx.release(m); cx.release(e) }
        return (justErrorType(e).map(justErrorTypeName) ?? "?") + ": " + (cx.string(of: m) ?? "?")
    }
    func s(_ x: String) -> JustValue { cx.string(x) }
    func obj(_ props: [(String, JustValue)]) -> JustValue {
        let o = cx.makeObject()
        for (k, v) in props { cx.set(o, k, v) }
        return o
    }
    func strings(_ arr: JustValue) -> [String] {
        let n = cx.arrayLength(arr) ?? -1
        var out: [String] = []
        for i in 0..<max(n, 0) { let e = cx.get(arr, index: UInt32(i)); out.append(cx.string(of: e) ?? justDisplay(e)); cx.release(e) }
        return out
    }

    func testErrorTextsMatchJSC() {
        // texts captured from jsc (Scripts/just_jsc_probes.js rt.* BLT-02 rows and the probe script of this package)
        XCTAssertEqual(thrown(call("values", [.null])), "TypeError: Object.values requires that input parameter not be null or undefined")
        XCTAssertEqual(thrown(call("entries", [.undefined])), "TypeError: Object.entries requires that input parameter not be null or undefined")
        XCTAssertEqual(thrown(call("assign", [.null])), "TypeError: Object.assign requires that input parameter not be null or undefined")
        XCTAssertEqual(thrown(call("setPrototypeOf", [.undefined, cx.makeObject()])), "TypeError: Cannot set prototype of undefined or null")
        XCTAssertEqual(thrown(call("setPrototypeOf", [cx.makeObject(), .int(1)])), "TypeError: Prototype value can only be an object or null")
        XCTAssertEqual(thrown(call("create", [.int(1)])), "TypeError: Object prototype may only be an Object or null.")
        XCTAssertEqual(thrown(call("create", [])), "TypeError: Object prototype may only be an Object or null.")
        XCTAssertEqual(thrown(call("defineProperty", [.int(1), s("a"), cx.makeObject()])), "TypeError: Properties can only be defined on Objects.")
        XCTAssertEqual(thrown(call("defineProperty", [cx.makeObject(), s("a"), .int(1)])), "TypeError: Property description must be an object.")
        XCTAssertEqual(thrown(call("keys", [.null])), "TypeError: null is not an object")
        XCTAssertEqual(thrown(call("getOwnPropertyDescriptor", [.undefined, s("a")])), "TypeError: undefined is not an object")
        XCTAssertEqual(thrown(call("fromEntries", [])), "TypeError: undefined is not an object")
        XCTAssertEqual(thrown(call("fromEntries", [.int(1)])), "TypeError: number is not iterable")
        XCTAssertEqual(thrown(call("fromEntries", [cx.makeObject()])), "TypeError: {} is not iterable")
        XCTAssertEqual(thrown(call("fromEntries", [cx.makeArray([.int(1)])])), "TypeError: Object.fromEntries requires the first iterable parameter yields objects")
        XCTAssertEqual(thrown(call("groupBy", [])), "TypeError: Object.groupBy requires that the first argument not be null or undefined")
        XCTAssertEqual(thrown(call("groupBy", [cx.makeArray(), .int(1)])), "TypeError: Object.groupBy requires that the second argument must be a function")
        let id = fn("getPrototypeOf")
        XCTAssertEqual(thrown(call("groupBy", [.int(1), id])), "TypeError: Object.groupBy requires that the property of the first argument, items[Symbol.iterator] be a function")
        cx.release(id)
        let gpo = fn("getPrototypeOf")
        XCTAssertEqual(thrown(callProto("__defineGetter__", this: cx.makeObject(), [s("a"), .int(1)])), "TypeError: invalid getter usage")
        XCTAssertEqual(thrown(callProto("__defineSetter__", this: cx.makeObject(), [s("a"), .int(1)])), "TypeError: invalid setter usage")
        XCTAssertEqual(thrown(callProto("__defineGetter__", this: .null, [s("a"), gpo])), "TypeError: null is not an object")
        cx.release(gpo)
        let frozen = call("freeze", [cx.makeObject()])
        let g2 = fn("keys")
        XCTAssertEqual(thrown(callProto("__defineGetter__", this: frozen, [s("a"), g2])), "TypeError: Attempting to define property on object that is not extensible.")
        cx.release(g2); cx.release(frozen)
        // __proto__ accessor
        let p = protoFn("__proto__"); let o = objectCtor
        let gopd = cx.get(o, "getOwnPropertyDescriptor")
        let d = cx.call(gopd, this: o, args: [p, s("__proto__")])
        let setter = cx.get(d, "set"), getter = cx.get(d, "get")
        XCTAssertEqual(thrown(cx.call(setter, this: .null, args: [cx.makeObject()])), "TypeError: Object.prototype.__proto__ called on null or undefined")
        XCTAssertEqual(thrown(cx.call(getter, this: .undefined, args: [])), "TypeError: undefined is not an object")
        let a = cx.makeObject(), b = cx.makeObject(proto: a)
        XCTAssertEqual(thrown(cx.call(setter, this: a, args: [b])), "TypeError: cyclic __proto__ value")
        XCTAssertEqual(thrown(cx.call(setter, this: p, args: [cx.makeObject()])), "TypeError: Cannot set prototype of immutable prototype object")
        let ne = call("preventExtensions", [cx.makeObject()])
        XCTAssertEqual(thrown(cx.call(setter, this: ne, args: [cx.makeObject()])), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justDisplay(cx.call(setter, this: .int(1), args: [cx.makeObject()])), "undefined")
        for v in [p, o, gopd, d, setter, getter, a, b, ne] { cx.release(v) }
    }

    func testToString() {
        func ts(_ v: JustValue) -> String { let r = callProto("toString", this: v, []); defer { cx.release(r) }; return cx.string(of: r) ?? "?" }
        XCTAssertEqual(ts(.undefined), "[object Undefined]")
        XCTAssertEqual(ts(.null), "[object Null]")
        XCTAssertEqual(ts(cx.makeObject()), "[object Object]")
        XCTAssertEqual(ts(cx.makeArray()), "[object Array]")
        let f = fn("keys"); XCTAssertEqual(ts(f), "[object Function]"); cx.release(f)
        // toLocaleString calls toString; {toString: 1} -> "Type error"
        let r = callProto("toLocaleString", this: cx.makeObject(), [])
        XCTAssertEqual(cx.string(of: r), "[object Object]"); cx.release(r)
        XCTAssertEqual(thrown(callProto("toLocaleString", this: obj([("toString", .int(1))]), [])), "TypeError: Type error")
    }

    func testEntriesAndValuesAcrossInlineAndExternalSlots() {
        let (result, error, _) = JustEngine.run(source: """
            const nested = {n: 7}, symbol = Symbol('own');
            const o = {z: 9, d: 4, a: 1, c: 'C', b: false, last: nested};
            const values = Object.values(o), entries = Object.entries(o);
            o.last = null;
            o[symbol] = 3;
            o[2] = 5;
            [values.slice(0,5).join(','), values[5] === nested, entries[5][1] === nested,
             entries.map(x => x[0]).join(','), Object.entries(o).map(x=>x[0]).join(',')].join('|')
            """, filename: "entries.js")
        XCTAssertNil(error)
        XCTAssertEqual(result, "9,4,1,C,false|true|true|z,d,a,c,b,last|2,z,d,a,c,b,last")
    }

    func testKeysValuesEntriesOrderAndValues() {
        let o = obj([("b", .int(1)), ("a", .int(2)), ("2", .int(3)), ("1", .int(4))])
        let k = call("keys", [o])
        XCTAssertEqual(strings(k), ["1", "2", "b", "a"])          // jsc: Object.keys({b:1,a:2,2:3,1:4}) = 1,2,b,a
        let v = call("values", [o])
        XCTAssertEqual(strings(v), ["4", "3", "1", "2"])
        let e = call("entries", [o])
        XCTAssertEqual(cx.arrayLength(e), 4)
        let e0 = cx.get(e, index: 0)
        XCTAssertEqual(strings(e0), ["1", "4"])
        let names = call("getOwnPropertyNames", [cx.makeArray([.int(5)])])
        XCTAssertEqual(strings(names), ["0", "length"])
        for x in [o, k, v, e, e0, names] { cx.release(x) }
    }

    func testDefineGetterLookupGetterAndDescriptor() {
        let o = cx.makeObject(), g = fn("keys")
        let r = callProto("__defineGetter__", this: o, [s("x"), g])
        XCTAssertEqual(justDisplay(r), "undefined")
        let d = call("getOwnPropertyDescriptor", [o, s("x")])
        let ks = call("keys", [d])
        XCTAssertEqual(strings(ks), ["get", "set", "enumerable", "configurable"])
        let lg = callProto("__lookupGetter__", this: o, [s("x")])
        XCTAssertTrue(lg.isObj && lg.objPtr == g.objPtr)
        let child = cx.makeObject(proto: o)
        let lg2 = callProto("__lookupGetter__", this: child, [s("x")])
        XCTAssertTrue(lg2.isObj && lg2.objPtr == g.objPtr)
        XCTAssertEqual(justDisplay(callProto("__lookupSetter__", this: child, [s("x")])), "undefined")
        XCTAssertEqual(justDisplay(callProto("__lookupGetter__", this: .int(1), [s("x")])), "undefined")
        XCTAssertEqual(justDisplay(callProto("hasOwnProperty", this: o, [s("x")])), "true")
        XCTAssertEqual(justDisplay(callProto("hasOwnProperty", this: child, [s("x")])), "false")
        XCTAssertEqual(justDisplay(callProto("propertyIsEnumerable", this: o, [s("x")])), "true")
        let ds = call("getOwnPropertyDescriptors", [o])
        let dx = cx.get(ds, "x"); let en = cx.get(dx, "enumerable")
        XCTAssertEqual(justDisplay(en), "true")
        for x in [o, g, r, d, ks, lg, child, lg2, ds, dx] { cx.release(x) }
    }

    func testFromEntriesAndGroupBy() {
        let pair1 = cx.makeArray([s("a"), .int(1)]), pair2 = cx.makeArray([s("b"), .int(2)])
        let fe = call("fromEntries", [cx.makeArray([pair1, pair2])])
        XCTAssertEqual(strings(call("keys", [fe])), ["a", "b"])
        let b = cx.get(fe, "b"); XCTAssertEqual(justDisplay(b), "2")
        // groupBy with a native callback: Object.keys as the key function maps each item to an array, whose
        // ToPropertyKey is its join (no Array.prototype yet) — use getPrototypeOf instead: every plain object -> Object.prototype
        // as the key ("[object Object]").
        let items = cx.makeArray([cx.makeObject(), cx.makeObject(), cx.makeObject()])
        let cb = fn("getPrototypeOf")
        let g = call("groupBy", [items, cb])
        let gp = call("getPrototypeOf", [g]); XCTAssertTrue(gp.isNull)
        let gk = call("keys", [g]); XCTAssertEqual(strings(gk), ["[object Object]"])
        let grp = cx.get(g, "[object Object]"); XCTAssertEqual(cx.arrayLength(grp), 3)
        for x in [pair1, pair2, fe, b, items, cb, g, gk, grp] { cx.release(x) }
    }

    func testAssignSetsThroughSetters() {
        let target = cx.makeObject(), src = obj([("a", .int(1)), ("b", .int(2))])
        let r = call("assign", [target, src, .null, src])
        XCTAssertTrue(r.isObj && r.objPtr == target.objPtr)
        XCTAssertEqual(strings(call("values", [target])), ["1", "2"])
        let boxed = call("assign", [.int(7)])                         // ToObject(7): a Number wrapper
        XCTAssertEqual(boxed.objPtr.pointee.classID, JustClass.number.rawValue)
        for x in [target, src, r, boxed] { cx.release(x) }
    }

    func testNoLeaks() {
        let before = rt.stats.liveObjects
        for _ in 0..<3 {
            let o = obj([("a", .int(1)), ("b", .int(2))])
            for n in ["keys", "values", "entries", "getOwnPropertyNames", "getOwnPropertyDescriptors"] { cx.release(call(n, [o])) }
            let t = cx.makeObject()
            cx.release(call("assign", [t, o])); cx.release(t)
            let src = cx.makeArray([cx.makeArray([s("k"), .int(1)])])
            cx.release(call("fromEntries", [src]))
            let cb = fn("getPrototypeOf")
            cx.release(call("groupBy", [src, cb])); cx.release(cb); cx.release(src)
            _ = call("values", [.null]); cx.release(cx.takeException())
            cx.release(o)
        }
        XCTAssertEqual(rt.stats.liveObjects, before)
    }
}
