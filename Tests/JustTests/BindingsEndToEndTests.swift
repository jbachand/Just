// BindingsEndToEndTests — DOM-14: generated thunk -> host record -> impl -> result, through the binding runtime
// (Sources/Just/Bindings) and the runtime API (the new-AST compiler is still landing, so no script). The bindings are
// Generated/BindingsTest.generated.swift (from Tools/just-idl/Emitter/Tests/bindingstest.idl, `regen.sh`), the impls
// BindingsTestImpl.swift. Error texts are WebKit's (WKWebView probe, Tests/JustTests/Golden/bindings.webkit.txt).

import XCTest
@testable import Just

final class BindingsEndToEndTests: XCTestCase {
    private var rt: JustRuntime!
    private var h: JustHeapPtr { rt.heap }
    private var global: UnsafeMutablePointer<JustObject> { h.pointee.realm.pointee.global }

    override func setUp() {
        rt = JustRuntime()
        btFinalized = 0; btSubMade = 0; btCount = 0; btLastConfig = ""; btEachSeen = []
        justIDLAttach(h, justIDLTable_BindingsTest)
        btRegisterClasses(h)
        for id in 0..<justIDLTable_BindingsTest.interfaces.count { justIDLDefineGlobal(h, id) }
    }
    override func tearDown() {
        justIDLDetach(h, h.pointee.realm)
        rt.teardown(); rt = nil
    }

    // MARK: helpers

    private func a(_ s: String) -> JustAtom { justAtom(h, s) }
    private func str(_ s: String) -> JustValue { justNewString(h, s) }
    private func g(_ name: String) -> JustValue { justGet(h, global, a(name)) }
    private func get(_ o: JustValue, _ k: String) -> JustValue { justGet(h, o.objPtr, a(k)) }
    /// The result as text: numbers, strings, booleans, null/undefined, objects as [object], "!message" on a throw.
    private func show(_ v: JustValue) -> String {
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            guard e.isObj else { return "!" + (justToSwiftString(h, e) ?? "?") }
            let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
            return "!" + (justToSwiftString(h, m) ?? "?")
        }
        if v.isUndefined { return "undefined" }
        if v.isNull { return "null" }
        if v.isBool { return v.boolValue ? "true" : "false" }
        if v.isObj { return "[object]" }
        return justToSwiftString(h, v) ?? "?"
    }
    private func construct(_ ctor: String, _ args: [JustValue]) -> JustValue {
        let c = g(ctor); defer { justFree(h, c) }
        defer { for x in args { justFree(h, x) } }
        return args.withUnsafeBufferPointer { justConstruct(h, c, newTarget: c, $0.baseAddress, args.count) }
    }
    private func call(_ o: JustValue, _ m: String, _ args: [JustValue] = [], this: JustValue? = nil) -> JustValue {
        let f = get(o, m); defer { justFree(h, f) }
        defer { for x in args { justFree(h, x) } }
        return args.withUnsafeBufferPointer { justCall(h, f, this ?? o, $0.baseAddress, args.count) }
    }
    private func set(_ o: JustValue, _ k: String, _ v: JustValue) -> Int32 {
        justSet(h, o.objPtr, a(k), v, flags: JP.throwFlag)
    }
    private func widget(_ name: String = "w") -> JustValue { construct("Widget", [str(name)]) }
    private func keys(_ o: JustValue) -> String {
        var l = JustValueList(ptr: nil, count: 0, cap: 0)
        _ = justOwnKeys(h, o.objPtr, [.strings], &l)
        let r = (0..<l.count).map { justToSwiftString(h, l.ptr![$0]) ?? "?" }.joined(separator: ",")
        justListFree(h, &l)
        return r
    }

    // MARK: thunk -> host record -> impl

    func testConstructCallAndAttributes() {
        let w = widget("alpha")
        XCTAssertTrue(w.isObj)
        XCTAssertEqual(show(get(w, "name")), "alpha")
        XCTAssertEqual(show(get(w, "size")), "3")                          // optional long size = 3
        XCTAssertEqual(set(w, "size", .int(9)), 1)
        XCTAssertEqual(show(get(w, "size")), "9")
        XCTAssertEqual(show(call(w, "resize", [.int(4), .int(5)])), "undefined")
        XCTAssertEqual(show(get(w, "size")), "9")
        XCTAssertEqual(show(call(w, "toString")), "Widget(alpha)")
        XCTAssertEqual(show(get(w, "kind")), "widget")                     // inherited Thing attribute
        XCTAssertEqual(show(call(w, "poke")), "undefined")
        XCTAssertEqual(btRec(w.objPtr, BTWidget.self).pokes, 1)
        justFree(h, w)
        XCTAssertEqual(btFinalized, 1)
    }

    func testBrandChecksAndWebKitTexts() {
        let w = widget(); defer { justFree(h, w) }
        let plain = JustValue.obj(justNewObject(h, proto: justIntrinsicObject(h, .objectProto))); defer { justFree(h, plain) }
        XCTAssertEqual(show(call(w, "resize", [.int(1)], this: plain)), "!Can only call Widget.resize on instances of Widget")
        XCTAssertEqual(show(call(w, "poke", [], this: plain)), "!Can only call Thing.poke on instances of Thing")
        let proto = justDupped(.obj(justIDLPrototype(h, 1))); defer { justFree(h, proto) }
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, proto.objPtr, a("size"), &d), 1)
        XCTAssertEqual(show(justCall(h, d.getter, plain, nil, 0)), "!The Widget.size getter can only be used on instances of Widget")
        var one = JustValue.int(1)
        XCTAssertEqual(show(justCall(h, d.setter, plain, &one, 1)), "!The Widget.size setter can only be used on instances of Widget")
        justFreePropDesc(h, &d)
        XCTAssertEqual(show(call(w, "resize")), "!Not enough arguments")
        let ctor = g("Widget"); defer { justFree(h, ctor) }
        XCTAssertEqual(show(justCall(h, ctor, .undefined, nil, 0)), "!Constructor requires 'new' operator")
        XCTAssertEqual(show(construct("Thing", [])), "!Illegal constructor")
        XCTAssertEqual(show(call(w, "pick", [.int(1), .bool(true)])),
                       "!Argument 1 ('g') to Widget.pick must be an instance of Gadget")
        XCTAssertEqual(show(call(w, "describe", [str("medium")])),
                       "!Argument 1 ('m') to Widget.describe must be one of: \"fast\", \"slow\", \"2d\"")
        XCTAssertEqual(show(call(w, "each", [.int(1)])), "!Argument 1 ('cb') to Widget.each must be a function")
        XCTAssertEqual(show(call(w, "join", [.int(1)])), "!Value is not a sequence")
        XCTAssertEqual(show(call(w, "resize", [justNumber(.nan)])), "!Value NaN is outside the range [-2147483648, 2147483647]")
        XCTAssertEqual(show(call(w, "configure", [.int(1)])), "!Type error")
        XCTAssertEqual(set(w, "ratio", justNumber(.infinity)), -1)
        XCTAssertEqual(show(.exception), "!The provided value is non-finite")
    }

    func testConversionsThroughThunks() {
        let w = widget(); defer { justFree(h, w) }
        XCTAssertEqual(set(w, "level", .int(300)), 1)                       // [Clamp] octet
        XCTAssertEqual(show(get(w, "level")), "255")
        XCTAssertEqual(set(w, "level", justNumber(2.5)), 1)                 // round half to even
        XCTAssertEqual(show(get(w, "level")), "2")
        XCTAssertEqual(set(w, "size", justNumber(4294967297)), 1)          // long wraps
        XCTAssertEqual(show(get(w, "size")), "1")
        XCTAssertEqual(set(w, "mode", str("slow")), 1)
        XCTAssertEqual(show(get(w, "mode")), "slow")
        XCTAssertEqual(set(w, "mode", str("bogus")), 1)                     // invalid enum on a setter: ignored
        XCTAssertEqual(show(get(w, "mode")), "slow")
        XCTAssertEqual(show(call(w, "describe", [str("2d")])), "mode:2d")
        XCTAssertEqual(show(call(w, "sum", [.int(1), .int(2), justNumber(3.9)])), "6")    // variadic long
        XCTAssertEqual(show(call(w, "sum")), "0")
        let lone = justNewStringUTF16(h, [UInt16(0x61), 0xD800, 0x62], 3)
        XCTAssertEqual(show(call(w, "usv", [lone])), "a\u{FFFD}b")
        XCTAssertEqual(show(call(w, "big", [justNumber(-1)])), "0")        // 2^64-1 wraps, +1 = 0
        XCTAssertEqual(show(call(w, "join", [btIterable(h, justNewArrayFrom(h, [str("x"), .int(2)], 2, consume: true))])), "x,2")
        XCTAssertEqual(show(call(w, "join", [btIterable(h, justNewArrayFrom(h, [str("x"), str("y")], 2, consume: true)), str("-")])), "x-y")
    }

    func testOverloadsUnionsDictionariesCallbacks() {
        let w = widget(); defer { justFree(h, w) }
        let gd = get(w, "fwd"); defer { justFree(h, gd) }
        XCTAssertEqual(show(call(w, "pick", [.int(5)])), "long:5")
        XCTAssertEqual(show(call(w, "pick", [str("s")])), "string:s")
        XCTAssertEqual(show(call(w, "pick", [.bool(true)])), "string:true")
        XCTAssertEqual(show(call(w, "pick", [justDupped(gd)])), "gadget:fwd0:false")
        XCTAssertEqual(show(call(w, "which", [.int(3)])), "0:3")
        XCTAssertEqual(show(call(w, "which", [str("q")])), "1:q")
        XCTAssertEqual(show(call(w, "which", [justDupped(gd)])), "2:fwd0")
        XCTAssertEqual(show(call(w, "configure")), "!Member WidgetInit.on is required and must be an instance of boolean")
        let ini = JustValue.obj(justNewObject(h, proto: justIntrinsicObject(h, .objectProto)))
        _ = justSet(h, ini.objPtr, a("on"), .bool(true), flags: 0)
        _ = justSet(h, ini.objPtr, a("nums"), btIterable(h, justNewArrayFrom(h, [.int(1), justNumber(2.7)], 2, consume: true)), flags: 0)
        _ = justSet(h, ini.objPtr, a("mode"), str("slow"), flags: 0)
        _ = justSet(h, ini.objPtr, a("gadget"), justDupped(gd), flags: 0)
        XCTAssertEqual(show(call(w, "configure", [ini])), "true")
        XCTAssertEqual(btLastConfig, "base=1 label=none mode=1 nums=1,2 on=true gadget=fwd0")
        let rec = JustValue.obj(justNewObject(h, proto: justIntrinsicObject(h, .objectProto)))
        _ = justSet(h, rec.objPtr, a("b"), .int(2), flags: 0)
        _ = justSet(h, rec.objPtr, a("a"), str("7"), flags: 0)
        XCTAssertEqual(show(call(w, "keysOf", [rec])), "b=2;a=7")
    }

    func testRequiredDictionaryMember() {
        let w = widget(); defer { justFree(h, w) }
        let ini = JustValue.obj(justNewObject(h, proto: justIntrinsicObject(h, .objectProto)))
        XCTAssertEqual(show(call(w, "configure", [ini])), "!Member WidgetInit.on is required and must be an instance of boolean")
    }

    func testSameObjectReplaceablePutForwardsUnforgeable() {
        let w = widget(); defer { justFree(h, w) }
        let s1 = get(w, "sub"), s2 = get(w, "sub")
        XCTAssertEqual(s1.bits, s2.bits); XCTAssertEqual(btSubMade, 1)
        justFree(h, s1); justFree(h, s2)
        XCTAssertEqual(show(get(w, "rep")), "7")
        XCTAssertEqual(set(w, "rep", str("mine")), 1)                         // [Replaceable]: own data property
        XCTAssertEqual(show(get(w, "rep")), "mine")
        XCTAssertEqual(set(w, "fwd", str("v2")), 1)                           // [PutForwards=value]
        let f = get(w, "fwd"); XCTAssertEqual(show(get(f, "value")), "v2"); justFree(h, f)
        XCTAssertEqual(keys(w), "id,rep")                                     // unforgeable `id` is own
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, w.objPtr, a("id"), &d), 1)
        XCTAssertEqual(d.flags & JP.configurable, 0); XCTAssertNotEqual(d.flags & JP.enumerable, 0)
        justFreePropDesc(h, &d)
        XCTAssertEqual(show(get(w, "id")), "w-id")
    }

    func testLazyPrototypeAndInterfaceObject() {
        let p = justIDLPrototype(h, 3)                                         // Bag: never touched yet
        XCTAssertNotEqual(p.pointee.flags & JustObjFlags.membersPending, 0)
        XCTAssertEqual(keys(.obj(p)), "constructor,length,item,namedItem")
        XCTAssertEqual(p.pointee.flags & JustObjFlags.membersPending, 0)
        let wc = g("Widget"), alias = g("OldWidget")
        XCTAssertEqual(wc.bits, alias.bits)                                   // [LegacyWindowAlias]
        XCTAssertEqual(keys(wc), "length,name,prototype,KIND_A,NEG,count,isWidget")
        XCTAssertEqual(show(get(wc, "NEG")), "-16")
        XCTAssertEqual(set(wc, "count", .int(4)), 1); XCTAssertEqual(btCount, 4)
        let thing = g("Thing")
        let parent = justGetPrototypeOf(h, wc.objPtr); defer { justFree(h, parent) }
        XCTAssertEqual(parent.bits, thing.bits)                               // Widget.__proto__ === Thing
        let w = widget(); XCTAssertEqual(show(call(wc, "isWidget", [justDupped(w)])), "true")
        XCTAssertEqual(show(call(wc, "isWidget", [.int(1)])), "false")
        justFree(h, w); justFree(h, wc); justFree(h, alias); justFree(h, thing)
        let u = g("Util"); XCTAssertEqual(show(get(u, "ANSWER")), "42"); justFree(h, u)
        let l = g("Listener"); XCTAssertEqual(show(get(l, "PHASE")), "1"); justFree(h, l)
    }

    func testIndexedAndNamedHooks() {
        let bagCls = justIDLWrapperClass(h, 3)
        XCTAssertNotEqual(bagCls, 0)
        let b = btNew(h, 3, BTBag()); defer { justFree(h, b) }
        XCTAssertEqual(justSet(h, b.objPtr, justIndexAtom(h, 0), .int(11), flags: JP.throwFlag), 1)
        XCTAssertEqual(set(b, "foo", .int(5)), 1)
        XCTAssertEqual(show(get(b, "length")), "1")
        XCTAssertEqual(show(justGet(h, b.objPtr, justIndexAtom(h, 0))), "11")
        XCTAssertEqual(show(get(b, "foo")), "5")
        XCTAssertEqual(show(call(b, "namedItem", [str("foo")])), "5")
        XCTAssertEqual(show(call(b, "namedItem", [str("nope")])), "null")
        XCTAssertEqual(keys(b), "0,foo")
        XCTAssertEqual(set(b, "item", .int(1)), 1)                            // [LegacyOverrideBuiltIns]: named wins
        XCTAssertEqual(show(get(b, "item")), "1")
        XCTAssertEqual(justDelete(h, b.objPtr, a("foo"), flags: 0), 1)
        XCTAssertEqual(keys(b), "0,item")
    }

    func testPairIterableAndForEach() {
        let p = construct("Pairs", []); defer { justFree(h, p) }
        XCTAssertEqual(show(call(p, "append", [str("a"), str("1")])), "undefined")
        XCTAssertEqual(show(call(p, "append", [str("b"), str("2")])), "undefined")
        let it = call(p, "keys"); defer { justFree(h, it) }
        let ip = justGetPrototypeOf(h, it.objPtr); defer { justFree(h, ip) }
        let tag = justGet(h, ip.objPtr, JA.symToStringTag)
        XCTAssertEqual(show(tag), "Pairs Iterator")
        var out: [String] = []
        for _ in 0..<3 {
            let r = call(it, "next")
            out.append(show(get(r, "value")) + "/" + show(get(r, "done"))); justFree(h, r)
        }
        XCTAssertEqual(out, ["a/false", "b/false", "undefined/true"])
        let proto = justIDLPrototype(h, 5)
        let e = justGet(h, proto, a("entries")), i = justGet(h, proto, JA.symIterator)
        XCTAssertEqual(e.bits, i.bits)                                        // @@iterator === entries
        justFree(h, e); justFree(h, i)
        let plain = JustValue.obj(justNewObject(h, proto: justIntrinsicObject(h, .objectProto))); defer { justFree(h, plain) }
        XCTAssertEqual(show(call(p, "forEach", [.int(1)], this: plain)), "!Can only call Pairs.forEach on instances of Pairs")
        let next = get(it, "next"); defer { justFree(h, next) }
        XCTAssertEqual(show(justCall(h, next, plain, nil, 0)), "!Cannot call next() on a non-Iterator object")
    }

    func testStubsThrowAndTeardownReleasesCache() {
        let t = g("Tags"); defer { justFree(h, t) }
        XCTAssertEqual(show(construct("Tags", [])), "!Illegal constructor")
        let w = widget(); let s = get(w, "sub"); justFree(h, s)
        justFree(h, w)
        XCTAssertEqual(btFinalized, 2)                                        // widget + cached [SameObject] gadget
    }
}
