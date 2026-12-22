// ObjectOpsTests — CORE-07: ToPropertyDescriptor / FromPropertyDescriptor, ValidateAndApplyPropertyDescriptor (data <->
// accessor redefinition, non-configurable rules, Array length), [[OwnPropertyKeys]] order, integrity levels,
// [[SetPrototypeOf]] with the cycle check. Ports DefineOverExistingConformance, ArrayIntegrityConformance and the
// built-ins/Object/{defineProperty,getOwnPropertyDescriptor,getOwnPropertyNames,isFrozen,isSealed,preventExtensions}
// cases at the property API (the JS front end cannot run them yet). Expected values and error texts are the system
// jsc's (probed).

import XCTest
@testable import Just

final class ObjectOpsTests: XCTestCase {
    private var h: JustHeapPtr!
    override func setUp() { var o = JustOptions(); h = withUnsafePointer(to: &o) { justHeapCreate($0) } }
    override func tearDown() { justHeapDestroy(h); h = nil }

    private func a(_ s: String) -> JustAtom { justAtom(h, s) }
    private var objProto: UnsafeMutablePointer<JustObject> { justIntrinsicObject(h, .objectProto)! }
    private func obj() -> UnsafeMutablePointer<JustObject> { justNewObject(h, proto: objProto) }
    private func exception() -> String {
        let e = justTakeException(h)
        defer { justFree(h, e) }
        guard e.isObj else { return "?" }
        let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
        let t = justErrorType(e).map { justErrorTypeName($0) } ?? "?"
        return t + ": " + (justToSwiftString(h, m) ?? "?")
    }
    private func keys(_ o: UnsafeMutablePointer<JustObject>, _ f: JustKeyFilter = [.strings, .symbols]) -> String {
        var l = JustValueList(ptr: nil, count: 0, cap: 0)
        _ = justOwnKeys(h, o, f, &l)
        var r: [String] = []
        for i in 0..<l.count {
            let v = l.ptr![i]
            r.append(v.isSymbol ? "Symbol" : (justToSwiftString(h, v) ?? "?"))
        }
        justListFree(h, &l)
        return r.joined(separator: ",")
    }
    private func def(_ o: UnsafeMutablePointer<JustObject>, _ k: String, _ d: JustPropDesc, throwing: Bool = true) -> Int32 {
        var d = d
        return justDefine(h, o, a(k), &d, flags: throwing ? JP.throwFlag : 0)
    }
    private func data(_ v: JustValue, _ f: UInt32 = 0, has: UInt32 = JP.hasValue) -> JustPropDesc {
        JustPropDesc(value: v, getter: .undefined, setter: .undefined, flags: f | has)
    }
    private func fn() -> JustValue { justNewNative(h, { _, _, _, _, _ in JustValue.undefined.bits }, name: JA.get, length: 0) }
    private func expectRefused(_ r: Int32, _ text: String, line: UInt = #line) {
        XCTAssertEqual(r, -1, line: line)
        XCTAssertEqual(exception(), text, line: line)
    }
    private func ownDesc(_ o: UnsafeMutablePointer<JustObject>, _ k: String) -> (flags: UInt32, value: JustValue, g: JustValue, s: JustValue)? {
        var d = JustPropDesc()
        guard justGetOwn(h, o, a(k), &d) == 1 else { return nil }
        return (d.flags, d.value, d.getter, d.setter)
    }

    // MARK: Descriptors

    func testToFromPropDesc() {
        let src = obj()
        _ = justDefineValue(h, src, a("value"), .int(5), flags: JP.cwe)
        _ = justDefineValue(h, src, a("writable"), .trueValue, flags: JP.cwe)
        _ = justDefineValue(h, src, a("enumerable"), .falseValue, flags: JP.cwe)
        var d = JustPropDesc()
        XCTAssertTrue(justToPropDesc(h, .obj(src), &d))
        XCTAssertEqual(d.flags, JP.hasValue | JP.hasWritable | JP.writable | JP.hasEnumerable)
        XCTAssertEqual(d.value.int32, 5)
        let out = justFromPropDesc(h, &d)
        XCTAssertEqual(keys(out.objPtr), "value,writable,enumerable")
        justFree(h, out)
        justFreePropDesc(h, &d)
    }
    func testToPropDescErrors() {
        var d = JustPropDesc()
        XCTAssertFalse(justToPropDesc(h, .int(1), &d)); XCTAssertEqual(exception(), "TypeError: Property description must be an object.")
        let g = obj(); _ = justDefineValue(h, g, JA.get, .int(1), flags: JP.cwe)
        XCTAssertFalse(justToPropDesc(h, .obj(g), &d)); XCTAssertEqual(exception(), "TypeError: Getter must be a function.")
        let s = obj(); _ = justDefineValue(h, s, JA.set, .int(1), flags: JP.cwe)
        XCTAssertFalse(justToPropDesc(h, .obj(s), &d)); XCTAssertEqual(exception(), "TypeError: Setter must be a function.")
        let m = obj(); _ = justDefineValue(h, m, JA.get, fn(), flags: JP.cwe); _ = justDefineValue(h, m, JA.value, .int(1), flags: JP.cwe)
        XCTAssertFalse(justToPropDesc(h, .obj(m), &d))
        XCTAssertEqual(exception(), "TypeError: Invalid property.  'value' present on property with getter or setter.")
    }
    func testGetOwnDescriptorKeyOrder() {
        let o = obj()
        _ = justDefineAccessor(h, o, a("acc"), getter: fn(), setter: .undefined, flags: JP.configurable | JP.enumerable)
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, o, a("acc"), &d), 1)
        let r = justFromPropDesc(h, &d)
        XCTAssertEqual(keys(r.objPtr), "get,set,enumerable,configurable")
        justFree(h, r); justFreePropDesc(h, &d)
    }

    // MARK: ValidateAndApplyPropertyDescriptor

    func testAddDefaultsFalse() {
        let o = obj()
        XCTAssertEqual(def(o, "x", data(.int(1))), 1)
        XCTAssertEqual(ownDesc(o, "x")?.flags, JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
        XCTAssertEqual(def(o, "acc", JustPropDesc(value: .undefined, getter: fn(), setter: .undefined, flags: JP.hasGet)), 1)
        let d = ownDesc(o, "acc")!
        XCTAssertEqual(d.flags, JP.hasConfigurable | JP.hasEnumerable | JP.hasGet | JP.hasSet)
        XCTAssertTrue(d.s.isUndefined)
    }
    func testNonExtensibleAdd() {
        let o = obj(); _ = justPreventExtensions(h, o)
        expectRefused(def(o, "x", data(.int(1))), "TypeError: Attempting to define property on object that is not extensible.")
        XCTAssertEqual(def(o, "x", data(.int(1)), throwing: false), 0)
        XCTAssertNil(ownDesc(o, "x"))
    }
    func testDataToAccessorAndBack() {
        let o = obj()
        XCTAssertEqual(justDefineValue(h, o, a("x"), .int(1), flags: JP.cwe), 1)
        let g = fn()
        XCTAssertEqual(def(o, "x", JustPropDesc(value: .undefined, getter: g, setter: .undefined, flags: JP.hasGet)), 1)
        var d = ownDesc(o, "x")!
        XCTAssertEqual(d.flags & JP.hasGet, JP.hasGet)
        XCTAssertEqual(d.flags & (JP.configurable | JP.enumerable), JP.configurable | JP.enumerable)   // kept
        XCTAssertEqual(d.g.bits, g.bits)
        XCTAssertEqual(justShapeFind(o.pointee.shape, a("x")) >= 0, true)
        XCTAssertNotEqual(o.pointee.shape.pointee.flags & JustShapeFlags.hasAccessors, 0)
        // back to data
        XCTAssertEqual(def(o, "x", data(.int(7), JP.writable, has: JP.hasValue | JP.hasWritable)), 1)
        d = ownDesc(o, "x")!
        XCTAssertEqual(d.flags & JP.hasValue, JP.hasValue)
        XCTAssertEqual(d.value.int32, 7)
        XCTAssertEqual(d.flags & (JP.writable | JP.configurable | JP.enumerable), JP.cwe)
        justFree(h, g)
    }
    func testAccessorMergesGetSet() {
        let o = obj()
        let g = fn(), s = fn()
        XCTAssertEqual(justDefineAccessor(h, o, a("x"), getter: justDupped(g), setter: .undefined, flags: JP.configurable), 1)
        XCTAssertEqual(def(o, "x", JustPropDesc(value: .undefined, getter: .undefined, setter: s, flags: JP.hasSet)), 1)
        let d = ownDesc(o, "x")!
        XCTAssertEqual(d.g.bits, g.bits); XCTAssertEqual(d.s.bits, s.bits)
        justFree(h, g); justFree(h, s)
    }
    func testNonConfigurableMatrix() {
        let o = obj()
        _ = def(o, "x", data(.int(1)))                                             // {value:1} non-everything
        expectRefused(def(o, "x", JustPropDesc(value: .undefined, getter: fn(), setter: .undefined, flags: JP.hasGet)),
                      "TypeError: Attempting to change access mechanism for an unconfigurable property.")
        expectRefused(def(o, "x", data(.undefined, JP.enumerable, has: JP.hasEnumerable)),
                      "TypeError: Attempting to change enumerable attribute of unconfigurable property.")
        expectRefused(def(o, "x", data(.undefined, JP.writable, has: JP.hasWritable)),
                      "TypeError: Attempting to change writable attribute of unconfigurable property.")
        expectRefused(def(o, "x", data(.int(2))), "TypeError: Attempting to change value of a readonly property.")
        expectRefused(def(o, "x", data(.undefined, JP.configurable, has: JP.hasConfigurable)),
                      "TypeError: Attempting to change configurable attribute of unconfigurable property.")
        XCTAssertEqual(def(o, "x", data(.int(1))), 1)                              // same value: ok
        // NaN / -0 are SameValue-distinguished
        _ = def(o, "n", data(.double(.nan)))
        XCTAssertEqual(def(o, "n", data(.double(.nan))), 1)
        expectRefused(def(o, "z", data(.double(0))) == 1 ? def(o, "z", data(.double(-0.0))) : 0,
                      "TypeError: Attempting to change value of a readonly property.")
        // accessor
        let g = fn(), g2 = fn()
        _ = def(o, "acc", JustPropDesc(value: .undefined, getter: g, setter: .undefined, flags: JP.hasGet))
        expectRefused(def(o, "acc", data(.int(1))), "TypeError: Attempting to change access mechanism for an unconfigurable property.")
        expectRefused(def(o, "acc", JustPropDesc(value: .undefined, getter: g2, setter: .undefined, flags: JP.hasGet)),
                      "TypeError: Attempting to change the getter of an unconfigurable property.")
        expectRefused(def(o, "acc", JustPropDesc(value: .undefined, getter: .undefined, setter: g2, flags: JP.hasSet)),
                      "TypeError: Attempting to change the setter of an unconfigurable property.")
        XCTAssertEqual(def(o, "acc", JustPropDesc(value: .undefined, getter: g, setter: .undefined, flags: JP.hasGet)), 1)
        justFree(h, g); justFree(h, g2)
    }
    func testConfigurableRedefineAndReconfigure() {
        let o = obj()
        _ = justDefineValue(h, o, a("a"), .int(1), flags: JP.cwe)
        _ = justDefineValue(h, o, a("b"), .int(2), flags: JP.cwe)
        XCTAssertEqual(def(o, "a", data(.int(9), JP.configurable, has: JP.hasValue | JP.hasWritable | JP.hasEnumerable | JP.hasConfigurable)), 1)
        let d = ownDesc(o, "a")!
        XCTAssertEqual(d.flags & JP.cwe, JP.configurable); XCTAssertEqual(d.value.int32, 9)
        XCTAssertEqual(keys(o), "a,b")                                              // order kept
        XCTAssertEqual(justGet(h, o, a("b")).int32, 2)
    }
    func testGenericDescriptorKeepsKind() {
        let o = obj()
        let g = fn()
        _ = justDefineAccessor(h, o, a("x"), getter: justDupped(g), setter: .undefined, flags: JP.configurable | JP.enumerable)
        XCTAssertEqual(def(o, "x", data(.undefined, 0, has: JP.hasEnumerable)), 1)  // enumerable:false only
        let d = ownDesc(o, "x")!
        XCTAssertEqual(d.g.bits, g.bits); XCTAssertEqual(d.flags & JP.enumerable, 0)
        justFree(h, g)
    }
    func testDictionaryObjectRedefine() {
        let o = obj()
        for i in 0..<300 { _ = justDefineValue(h, o, a("k\(i)"), .int(Int32(i)), flags: JP.cwe) }
        XCTAssertTrue(justShapeIsDict(o.pointee.shape))
        XCTAssertEqual(def(o, "k5", data(.undefined, 0, has: JP.hasWritable | JP.hasConfigurable)), 1)
        expectRefused(def(o, "k5", data(.int(1))), "TypeError: Attempting to change value of a readonly property.")
        XCTAssertEqual(def(o, "k6", JustPropDesc(value: .undefined, getter: fn(), setter: .undefined, flags: JP.hasGet)), 1)
        XCTAssertEqual(justGet(h, o, a("k7")).int32, 7)
    }
    func testDefineValueOverFrozenAndLength() {
        let o = obj()
        _ = justDefineValue(h, o, a("x"), .int(1), flags: 0)
        XCTAssertEqual(justDefineValue(h, o, a("x"), .int(2), flags: JP.throwFlag), -1)
        XCTAssertEqual(exception(), "TypeError: Attempting to change value of a readonly property.")
        XCTAssertEqual(justDefineValue(h, o, a("x"), .int(1), flags: JP.throwFlag), 1)
    }

    // MARK: Array length

    private func arr(_ n: Int) -> UnsafeMutablePointer<JustObject> {
        var vs = (0..<n).map { JustValue.int(Int32($0 + 1)) }
        return vs.withUnsafeMutableBufferPointer { justNewArrayFrom(h, $0.baseAddress!, n, consume: true) }.objPtr
    }
    func testArrayLengthDefine() {
        let x = arr(2)
        XCTAssertEqual(def(x, "length", data(.int(1))), 1); XCTAssertEqual(justArrayGetLength(x), 1)
        XCTAssertEqual(def(x, "length", data(.double(1.5))), -1); XCTAssertEqual(exception(), "RangeError: Invalid array length")
        XCTAssertEqual(def(x, "length", data(.int(-1))), -1); XCTAssertEqual(exception(), "RangeError: Invalid array length")
        expectRefused(def(x, "length", JustPropDesc(value: .undefined, getter: fn(), setter: .undefined, flags: JP.hasGet)),
                      "TypeError: Attempting to change access mechanism for an unconfigurable property.")
        expectRefused(def(x, "length", data(.undefined, JP.enumerable, has: JP.hasEnumerable)),
                      "TypeError: Attempting to change enumerable attribute of unconfigurable property.")
        expectRefused(def(x, "length", data(.undefined, JP.configurable, has: JP.hasConfigurable)),
                      "TypeError: Attempting to change configurable attribute of unconfigurable property.")
        // writable:false then everything that would change it is refused
        XCTAssertEqual(def(x, "length", data(.undefined, 0, has: JP.hasWritable)), 1)
        expectRefused(def(x, "length", data(.undefined, JP.writable, has: JP.hasWritable)),
                      "TypeError: Attempting to change writable attribute of unconfigurable property.")
        expectRefused(def(x, "length", data(.int(5))), "TypeError: Attempting to change value of a readonly property.")
        XCTAssertEqual(def(x, "length", data(.int(1))), 1)
        expectRefused(def(x, "5", data(.int(2))), "TypeError: Attempting to define numeric property on array with non-writable length property.")
        XCTAssertEqual(justDefineValue(h, x, JA.length, .int(1), flags: 0), 1)       // via the VM-style define too
    }

    // MARK: Own keys

    func testOwnKeysOrder() {
        let o = obj()
        let s = justNewSymbol(h, description: .undefined)
        _ = justDefineValue(h, o, a("b"), .int(1), flags: JP.cwe)
        _ = justDefineValue(h, o, a("2"), .int(1), flags: JP.cwe)
        _ = justDefineValue(h, o, s.symPtr.pointee.atom, .int(1), flags: JP.cwe)
        _ = justDefineValue(h, o, a("a"), .int(1), flags: JP.cwe)
        _ = justDefineValue(h, o, a("1"), .int(1), flags: JP.cwe)
        XCTAssertEqual(keys(o), "1,2,b,a,Symbol")
        XCTAssertEqual(keys(o, [.strings]), "1,2,b,a")                              // the .strings filter lists no symbols
        XCTAssertEqual(keys(o, [.symbols]), "Symbol")
        XCTAssertEqual(keys(o, []), "")
        justFree(h, s)
    }
    func testOwnKeysEnumerableOnlyAndHoles() {
        let o = obj()
        _ = justDefineValue(h, o, a("a"), .int(1), flags: JP.cwe)
        _ = justDefineValue(h, o, a("h"), .int(1), flags: JP.wc)
        _ = justDefineValue(h, o, a("c"), .int(1), flags: JP.cwe)
        XCTAssertEqual(keys(o, [.strings, .enumerableOnly]), "a,c")
        _ = justDelete(h, o, a("a"))
        XCTAssertEqual(keys(o), "h,c")
    }
    func testOwnKeysDictionaryOrder() {
        let o = obj()
        for i in 0..<300 { _ = justDefineValue(h, o, a("k\(i)"), .int(1), flags: JP.cwe) }
        _ = justDefineValue(h, o, a("7"), .int(1), flags: JP.cwe)
        _ = justDelete(h, o, a("k3"))
        let l = keys(o).split(separator: ",")
        XCTAssertEqual(l.first, "7"); XCTAssertEqual(l.count, 300); XCTAssertEqual(l[1], "k0"); XCTAssertEqual(l[3], "k2"); XCTAssertEqual(l[4], "k4")
    }
    func testOwnKeysArray() {
        let x = arr(2)
        _ = justDefineValue(h, x, a("b"), .int(1), flags: JP.cwe)
        let s = justNewSymbol(h, description: .undefined)
        _ = justDefineValue(h, x, s.symPtr.pointee.atom, .int(1), flags: JP.cwe)
        _ = justDefineValue(h, x, a("a"), .int(1), flags: JP.cwe)
        XCTAssertEqual(keys(x), "0,1,length,b,a,Symbol")                            // jsc: 0,1,length,b,a
        XCTAssertEqual(keys(x, [.strings, .enumerableOnly]), "0,1,b,a")
        justFree(h, s)
    }
    func testOwnKeysFunctionLazy() {
        let f = fn()
        f.objPtr.pointee.flags |= JustObjFlags.lazyNameLength
        XCTAssertEqual(keys(f.objPtr, [.strings]), "length,name")
        justFree(h, f)
    }

    // MARK: Integrity

    func testPreventExtensionsSealFreeze() {
        let o = obj()
        _ = justDefineValue(h, o, a("a"), .int(1), flags: JP.cwe)
        XCTAssertEqual(justIsExtensible(h, o), 1)
        XCTAssertEqual(justTestIntegrity(h, o, .sealed), 0)
        XCTAssertEqual(justPreventExtensions(h, o), 1)
        XCTAssertEqual(justIsExtensible(h, o), 0)
        XCTAssertEqual(justTestIntegrity(h, o, .sealed), 0)                         // a is still configurable
        XCTAssertEqual(justSetIntegrity(h, o, .sealed), 1)
        XCTAssertEqual(justTestIntegrity(h, o, .sealed), 1)
        XCTAssertEqual(justTestIntegrity(h, o, .frozen), 0)                         // a is still writable
        XCTAssertEqual(justSetIntegrity(h, o, .frozen), 1)
        XCTAssertEqual(justTestIntegrity(h, o, .frozen), 1)
        expectRefused(def(o, "a", data(.int(2))), "TypeError: Attempting to change value of a readonly property.")
        XCTAssertEqual(justDelete(h, o, a("a")), 0)
        let z = obj(); _ = justPreventExtensions(h, z)                              // empty non-extensible is frozen
        XCTAssertEqual(justTestIntegrity(h, z, .frozen), 1)
    }
    func testFreezeAccessorStaysCallable() {
        let o = obj()
        let g = fn()
        _ = justDefineAccessor(h, o, a("x"), getter: g, setter: .undefined, flags: JP.cwe)
        XCTAssertEqual(justTestIntegrity(h, o, .frozen), 0)
        _ = justSetIntegrity(h, o, .frozen)
        XCTAssertEqual(justTestIntegrity(h, o, .frozen), 1)
        XCTAssertEqual(ownDesc(o, "x")!.flags & JP.configurable, 0)
    }
    func testFreezeSealArrays() {
        let x = arr(2)
        XCTAssertEqual(justSetIntegrity(h, x, .sealed), 1)
        XCTAssertEqual(justTestIntegrity(h, x, .sealed), 1)
        XCTAssertEqual(justTestIntegrity(h, x, .frozen), 0)
        XCTAssertEqual(justDelete(h, x, justIndexAtom(h, 0)), 0)
        XCTAssertEqual(justSetIntegrity(h, x, .frozen), 1)
        XCTAssertEqual(justTestIntegrity(h, x, .frozen), 1)                         // jsc: true
        XCTAssertEqual(justSet(h, x, justIndexAtom(h, 0), .int(9), flags: 0), 0)
        XCTAssertEqual(justGetIndex(h, x, 0).int32, 1)
        let p = arr(1); _ = justPreventExtensions(h, p)
        XCTAssertEqual(justTestIntegrity(h, p, .frozen), 0)                         // jsc: Object.isFrozen(Object.preventExtensions([1])) false
        let e = arr(0); _ = justPreventExtensions(h, e)
        XCTAssertEqual(justTestIntegrity(h, e, .sealed), 1)
        XCTAssertEqual(justTestIntegrity(h, e, .frozen), 0)                         // length still writable
    }
    func testSealedObjectKeepsValuesWritable() {
        let o = obj()
        _ = justDefineValue(h, o, a("a"), .int(1), flags: JP.cwe)
        _ = justSetIntegrity(h, o, .sealed)
        XCTAssertEqual(justSet(h, o, a("a"), .int(5), flags: 0), 1)
        XCTAssertEqual(justGet(h, o, a("a")).int32, 5)
    }
    func testFrozenSharedShapeTransitionsCached() {
        let o1 = obj(), o2 = obj()
        for o in [o1, o2] { _ = justDefineValue(h, o, a("p"), .int(1), flags: JP.cwe); _ = justSetIntegrity(h, o, .frozen) }
        XCTAssertEqual(o1.pointee.shape, o2.pointee.shape)
    }

    // MARK: [[SetPrototypeOf]]

    func testSetPrototypeOf() {
        let a1 = obj(), b1 = obj()
        XCTAssertEqual(justSetPrototypeOf(h, b1, .obj(a1), throwOnFail: true), 1)
        let gp = justGetPrototypeOf(h, b1); XCTAssertEqual(gp.bits, JustValue.obj(a1).bits); justFree(h, gp)
        XCTAssertEqual(justSetPrototypeOf(h, a1, .obj(b1), throwOnFail: true), -1)
        XCTAssertEqual(exception(), "TypeError: cyclic __proto__ value")
        XCTAssertEqual(justSetPrototypeOf(h, a1, .obj(a1), throwOnFail: false), 0)
        XCTAssertEqual(justSetPrototypeOf(h, a1, .null, throwOnFail: true), 1)
        XCTAssertNil(a1.pointee.shape.pointee.proto)
        // data and lookups follow the new prototype
        _ = justDefineValue(h, a1, a("inh"), .int(42), flags: JP.cwe)
        XCTAssertEqual(justGet(h, b1, a("inh")).int32, 42)
        XCTAssertEqual(justSetPrototypeOf(h, b1, .null, throwOnFail: true), 1)
        XCTAssertTrue(justGet(h, b1, a("inh")).isUndefined)
    }
    func testSetPrototypeOfRefusals() {
        let o = obj(), p = obj()
        _ = justPreventExtensions(h, o)
        XCTAssertEqual(justSetPrototypeOf(h, o, .obj(p), throwOnFail: true), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justSetPrototypeOf(h, o, .obj(p), throwOnFail: false), 0)
        XCTAssertEqual(justSetPrototypeOf(h, o, .obj(objProto), throwOnFail: true), 1)       // same prototype: ok
        XCTAssertEqual(justSetPrototypeOf(h, objProto, .obj(p), throwOnFail: true), -1)
        XCTAssertEqual(exception(), "TypeError: Cannot set prototype of immutable prototype object")
        XCTAssertEqual(justSetPrototypeOf(h, objProto, .null, throwOnFail: false), 1)
        XCTAssertEqual(justSetPrototypeOf(h, o, .int(1), throwOnFail: true), -1)
        XCTAssertEqual(exception(), "TypeError: Prototype value can only be an object or null")
    }
    func testSetPrototypeOfKeepsDictionaryAndKeys() {
        let o = obj(), p = obj()
        for i in 0..<300 { _ = justDefineValue(h, o, a("k\(i)"), .int(Int32(i)), flags: JP.cwe) }
        XCTAssertEqual(justSetPrototypeOf(h, o, .obj(p), throwOnFail: true), 1)
        XCTAssertEqual(justGet(h, o, a("k299")).int32, 299)
        XCTAssertEqual(keys(o).split(separator: ",").count, 300)
        let q = obj(), r = obj()
        _ = justDefineValue(h, q, a("x"), .int(1), flags: JP.cwe)
        _ = justDefineValue(h, r, a("x"), .int(1), flags: JP.cwe)
        _ = justSetPrototypeOf(h, q, .obj(p), throwOnFail: true); _ = justSetPrototypeOf(h, r, .obj(p), throwOnFail: true)
        XCTAssertEqual(q.pointee.shape, r.pointee.shape)
    }

    // MARK: Exotic dispatch

    func testExoticOwnKeysFilteredAndGenericIntegrity() {
        // a class with ownKeys + getOwnProperty + defineOwnProperty ops answering a fixed virtual key "v"
        var ops = JustExoticOps()
        ops.ownKeys = { hp, _, lp in
            let h = justHeap(hp)
            justListAppend(h, &lp.assumingMemoryBound(to: JustValueList.self).pointee, justNewString(h, "v"))
            justListAppend(h, &lp.assumingMemoryBound(to: JustValueList.self).pointee, justNewString(h, "hidden"))
            return 1
        }
        ops.getOwnProperty = { hp, _, atom, out in
            let h = justHeap(hp)
            guard atom == justAtom(h, "v") || atom == justAtom(h, "hidden") else { return 0 }
            let en: UInt32 = atom == justAtom(h, "v") ? JP.enumerable : 0
            out?.assumingMemoryBound(to: JustPropDesc.self).pointee =
                JustPropDesc(value: .int(1), getter: .undefined, setter: .undefined,
                             flags: en | JP.hasValue | JP.hasWritable | JP.hasEnumerable | JP.hasConfigurable)
            return 1
        }
        let opsP = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1)
        opsP.initialize(to: ops)
        defer { opsP.deallocate() }
        var info = JustClassInfo()
        info.exotic = UnsafePointer(opsP)
        let cid = justRegisterHostClass(h, info)
        let o = justNewObjectOnShape(h, justRootShape(h, proto: objProto, classKey: cid), classID: cid)
        XCTAssertEqual(keys(o, [.strings]), "v,hidden")
        XCTAssertEqual(keys(o, [.strings, .enumerableOnly]), "v")
        XCTAssertEqual(keys(o, [.symbols]), "")
    }
}
