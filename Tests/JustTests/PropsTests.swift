// PropsTests — CORE-06: [[Get]] / [[Set]] / [[HasProperty]] / [[Delete]] / [[GetOwnProperty]] with a receiver,
// OrdinarySet (inherited setters, inherited read-only data, receiver-side define), element routing (CORE-16) and
// Array `length`, primitive bases, exotic dispatch through the class table, and the VM's IC slow paths.
//
// Ports InheritedReadOnlySetTests (all four groups), InterfaceShadowICConformance (the plain-object case) and the
// [[Set]]-vs-define rules of ObjectLiteralDefineConformance at the property API: the JS forms need strings,
// Object.defineProperty, Reflect and try/catch, which the Just front end does not compile yet. Expected values and
// error texts are the system jsc's (probed; strict-mode texts where JSC throws).

import XCTest
@testable import Just

final class PropsTests: XCTestCase {
    private var h: JustHeapPtr!
    override func setUp() { var o = JustOptions(); h = withUnsafePointer(to: &o) { justHeapCreate($0) } }
    override func tearDown() { justHeapDestroy(h); h = nil }

    private func a(_ s: String) -> JustAtom { justAtom(h, s) }
    private var objProto: UnsafeMutablePointer<JustObject> { justIntrinsicObject(h, .objectProto)! }
    private func obj(_ proto: UnsafeMutablePointer<JustObject>? = nil) -> UnsafeMutablePointer<JustObject> {
        justNewObject(h, proto: proto ?? objProto)
    }
    private func int(_ v: JustValue) -> Int32? { defer { justFree(h, v) }; return v.isInt ? v.int32 : nil }
    private func getInt(_ o: UnsafeMutablePointer<JustObject>, _ k: String) -> Int32? { int(justGet(h, o, a(k))) }
    private func ownNames(_ o: UnsafeMutablePointer<JustObject>) -> String {
        var l = JustValueList(ptr: nil, count: 0, cap: 0)
        _ = justOwnKeys(h, o, [.strings], &l)
        var r: [String] = []
        for i in 0..<l.count { r.append(justToSwiftString(h, l.ptr![i]) ?? "?") }
        justListFree(h, &l)
        return r.joined(separator: "/")
    }
    /// "Name: message" of the pending exception (taken).
    private func exception() -> String {
        let e = justTakeException(h)
        defer { justFree(h, e) }
        guard e.isObj else { return "?" }
        let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
        let t = justErrorType(e).map { justErrorTypeName($0) } ?? "?"
        return t + ": " + (justToSwiftString(h, m) ?? "?")
    }
    private func readOnly(_ o: UnsafeMutablePointer<JustObject>, _ k: String, _ v: Int32) {
        XCTAssertEqual(justDefineValue(h, o, a(k), .int(v), flags: 0), 1)
    }

    // Natives for accessors (non-capturing): getter returns this.v (or 1 with magic 1); setter stores this._q = arg.
    private static let getV: JustNativeFn = { hp, this, _, _, c in
        let h = justHeap(hp)
        if justMagic(c) == 1 { return JustValue.int(1).bits }
        let t = JustValue(bits: this)
        return t.isObj ? justGet(h, t.objPtr, justAtom(h, "v")).bits : JustValue.undefined.bits
    }
    private static let setQ: JustNativeFn = { hp, this, argv, argc, _ in
        let h = justHeap(hp)
        let t = JustValue(bits: this)
        let x = justArg(argv, argc, 0)
        if t.isObj { _ = justSet(h, t.objPtr, justAtom(h, "_q"), justDupped(x)) }
        return JustValue.undefined.bits
    }
    private func getter(magic: Int16 = 0) -> JustValue { justNewNative(h, Self.getV, name: a("get"), length: 0, magic: magic) }
    private func setter() -> JustValue { justNewNative(h, Self.setQ, name: a("set"), length: 1) }

    // MARK: InheritedReadOnlySet

    /// sloppyWriteIsIgnored: a non-writable data property two levels up refuses the write and defines nothing.
    func testInheritedReadOnlySloppy() {
        let P = obj(); readOnly(P, "r", 1)
        let o = obj(obj(P))
        XCTAssertEqual(justSet(h, o, a("r"), .int(5), flags: 0), 0)
        XCTAssertEqual(justSetIndex(h, o, 0, .int(1), flags: 0), 1)          // unrelated keys still add
        XCTAssertEqual(justSet(h, o, a("w"), .int(2), flags: 0), 1)
        XCTAssertEqual(getInt(o, "r"), 1)
        XCTAssertEqual(ownNames(o), "0/w")
        XCTAssertEqual(justSetWithReceiver(h, o, a("r"), .int(8), receiver: .obj(o), flags: 0), 0)   // Reflect.set → false
        XCTAssertEqual(justSetWithReceiver(h, o, a("z"), .int(8), receiver: .obj(o), flags: 0), 1)
        XCTAssertEqual(getInt(o, "z"), 8)
    }

    /// strictWriteThrows: TypeError "Attempted to assign to readonly property." for a frozen prototype; an own
    /// redefinition then shadows; a read-only prototype property of a constructor's instances refuses too.
    func testInheritedReadOnlyStrict() {
        let P = obj(); XCTAssertEqual(justDefineValue(h, P, a("k"), .int(1), flags: JP.cwe), 1)
        justObjectIntegrity(h, P, .freeze)
        let q = obj(P)
        XCTAssertEqual(justSet(h, q, a("k"), .int(2)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(getInt(q, "k"), 1)
        XCTAssertEqual(ownNames(q), "")
        XCTAssertEqual(justDefineValue(h, q, a("k"), .int(3), flags: JP.cwe), 1)
        XCTAssertEqual(justSet(h, q, a("k"), .int(4)), 1)
        XCTAssertEqual(getInt(q, "k"), 4)
        // the getter-only accessor (own and inherited) refuses with the same text
        let g = obj(); XCTAssertEqual(justDefineAccessor(h, g, a("a"), getter: getter(magic: 1), setter: .undefined, flags: JP.configurable), 1)
        XCTAssertEqual(justSet(h, g, a("a"), .int(2)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justSet(h, obj(g), a("a"), .int(2)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        // non-extensible ordinary receiver: JSC's not-extensible text
        let ne = obj(); justObjectIntegrity(h, ne, .preventExtensions)
        XCTAssertEqual(justSet(h, ne, a("b"), .int(2)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempting to define property on object that is not extensible.")
        XCTAssertEqual(justSet(h, ne, a("b"), .int(2), flags: 0), 0)
    }

    /// writablePrototypePropertiesStillShadow: writable data on the chain adds an own property; an inherited
    /// setter runs with this = the receiver and defines nothing on it except what the setter does.
    func testWritablePrototypePropertiesStillShadow() {
        let D = obj(); XCTAssertEqual(justSet(h, D, a("b"), .int(5)), 1)
        let d = obj(D); XCTAssertEqual(justSet(h, d, a("a"), .int(1)), 1)
        XCTAssertEqual(justSet(h, d, a("b"), .int(6)), 1)
        XCTAssertEqual(getInt(d, "b"), 6); XCTAssertEqual(getInt(D, "b"), 5)
        XCTAssertEqual(ownNames(d), "a/b")
        let A = obj()
        XCTAssertEqual(justDefineAccessor(h, A, a("q"), getter: getter(magic: 1), setter: setter(), flags: JP.configurable | JP.enumerable), 1)
        let acc = obj(A)
        XCTAssertEqual(justSet(h, acc, a("q"), .int(9)), 1)
        XCTAssertEqual(getInt(acc, "_q"), 9)
        XCTAssertEqual(getInt(acc, "q"), 1)
        XCTAssertEqual(ownNames(acc), "_q")
    }

    /// functionsOnTheChain: a function's lazy `name`/`length` (non-writable) count when met on the chain.
    func testFunctionsOnTheChain() {
        let fn = justNewBuiltinFunction(h, Self.getV, name: a("f"), length: 2)
        let o = obj(fn.objPtr)
        XCTAssertEqual(justSet(h, o, JA.name, justNewString(h, "n"), flags: 0), 0)
        XCTAssertEqual(justSet(h, o, JA.length, .int(9), flags: 0), 0)
        XCTAssertEqual(justSet(h, o, a("other"), .int(2), flags: 0), 1)
        XCTAssertEqual(ownNames(o), "other")
        XCTAssertEqual(getInt(o, "length"), 2)
        let n = justGet(h, o, JA.name); XCTAssertEqual(justToSwiftString(h, n), "f"); justFree(h, n)
        justFree(h, fn)
    }

    // MARK: receivers (Reflect.set / Reflect.get shapes; jsc-probed results)

    func testForeignReceiver() {
        let target = obj(); XCTAssertEqual(justSet(h, target, a("x"), .int(1)), 1)
        // writable data on the target: an own data property of the receiver
        let r = obj()
        XCTAssertEqual(justSetWithReceiver(h, target, a("x"), .int(3), receiver: .obj(r), flags: 0), 1)
        XCTAssertEqual(getInt(r, "x"), 3); XCTAssertEqual(getInt(target, "x"), 1)
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, r, a("x"), &d), 1)
        XCTAssertEqual(d.flags & JP.cwe, JP.cwe); justFreePropDesc(h, &d)
        // existing receiver data: value replaced in place
        XCTAssertEqual(justSetWithReceiver(h, target, a("x"), .int(4), receiver: .obj(r), flags: 0), 1)
        XCTAssertEqual(getInt(r, "x"), 4)
        // receiver read-only / accessor / non-extensible / primitive: false
        let r3 = obj(); readOnly(r3, "x", 1)
        XCTAssertEqual(justSetWithReceiver(h, target, a("x"), .int(3), receiver: .obj(r3), flags: 0), 0)
        XCTAssertEqual(getInt(r3, "x"), 1)
        let r4 = obj(); XCTAssertEqual(justDefineAccessor(h, r4, a("x"), getter: getter(magic: 1), setter: setter(), flags: JP.configurable), 1)
        XCTAssertEqual(justSetWithReceiver(h, target, a("x"), .int(3), receiver: .obj(r4), flags: 0), 0)
        XCTAssertEqual(getInt(r4, "_q"), nil, "the receiver's own setter is not called")
        let r5 = obj(); justObjectIntegrity(h, r5, .preventExtensions)
        XCTAssertEqual(justSetWithReceiver(h, target, a("x"), .int(3), receiver: .obj(r5), flags: 0), 0)
        XCTAssertEqual(justSetWithReceiver(h, obj(), a("x"), .int(1), receiver: .int(5), flags: 0), 0)
        XCTAssertEqual(justSetWithReceiver(h, obj(), a("x"), .int(1), receiver: .int(5), flags: JP.throwFlag), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        // a setter on the target runs with this = the receiver
        let ts = obj(); XCTAssertEqual(justDefineAccessor(h, ts, a("x"), getter: .undefined, setter: setter(), flags: JP.configurable), 1)
        let r6 = obj()
        XCTAssertEqual(justSetWithReceiver(h, ts, a("x"), .int(3), receiver: .obj(r6), flags: 0), 1)
        XCTAssertEqual(getInt(r6, "_q"), 3); XCTAssertEqual(getInt(ts, "_q"), nil)
        // [[Get]] with a receiver: the getter's this
        let tg = obj(); XCTAssertEqual(justDefineAccessor(h, tg, a("g"), getter: getter(), setter: .undefined, flags: JP.configurable), 1)
        let rv = obj(); XCTAssertEqual(justSet(h, rv, a("v"), .int(77)), 1)
        XCTAssertEqual(int(justGetWithReceiver(h, tg, a("g"), receiver: .obj(rv))), 77)
        XCTAssertEqual(int(justGet(h, obj(tg), a("g"))), nil)        // this.v absent → undefined
    }

    // MARK: InterfaceShadowIC (plain objects): the nearest definition answers, every time

    func testNearestDefinitionWins() {
        let C = obj(); XCTAssertEqual(justSet(h, C, a("kind"), .int(3)), 1)
        let B = obj(C), A = obj(B)
        XCTAssertEqual(justDefineAccessor(h, A, a("kind"), getter: getter(magic: 1), setter: .undefined, flags: JP.configurable), 1)
        let x = obj(A), y = obj(A)
        for _ in 0..<2 { XCTAssertEqual(getInt(x, "kind"), 1); XCTAssertEqual(getInt(y, "kind"), 1) }
        XCTAssertEqual(justHas(h, x, a("kind")), 1)
        XCTAssertEqual(justHasOwn(h, x, a("kind")), 0)
    }

    // MARK: ObjectLiteralDefine: define never consults the chain

    func testDefineIgnoresTheChain() {
        let P = obj()
        XCTAssertEqual(justDefineAccessor(h, P, a("__olx"), getter: getter(magic: 1), setter: setter(), flags: JP.configurable), 1)
        readOnly(P, "ro", 1)
        let o = obj(P)
        XCTAssertEqual(justDefineValue(h, o, a("__olx"), .int(2), flags: JP.cwe), 1)
        XCTAssertEqual(justDefineValue(h, o, a("ro"), .int(2), flags: JP.cwe), 1)
        XCTAssertEqual(getInt(o, "_q"), nil)
        XCTAssertEqual(getInt(o, "__olx"), 2); XCTAssertEqual(getInt(o, "ro"), 2)
        // an index key of an array goes to its elements
        let arr = justNewArrayObject(h, capacity: 0)
        XCTAssertEqual(justDefineValue(h, arr, justIndexAtom(h, 7), .int(5), flags: JP.cwe), 1)
        XCTAssertEqual(justArrayGetLength(arr), 8)
        XCTAssertEqual(int(justGetIndex(h, arr, 7)), 5)
        justFree(h, .obj(arr))
    }

    // MARK: elements and Array length

    func testArrayLength() {
        let arr = justNewArrayObject(h, capacity: 0)
        for i: UInt32 in 0..<3 { XCTAssertEqual(justSetIndex(h, arr, i, .int(Int32(i) + 1)), 1) }
        XCTAssertEqual(int(justGet(h, arr, JA.length)), 3)
        XCTAssertEqual(justHas(h, arr, JA.length), 1)
        XCTAssertEqual(justHasOwn(h, arr, JA.length), 1)
        XCTAssertEqual(justSet(h, arr, JA.length, .int(1)), 1)
        XCTAssertEqual(justArrayGetLength(arr), 1)
        XCTAssertEqual(int(justGetIndex(h, arr, 1)), nil)
        XCTAssertEqual(justSet(h, arr, JA.length, .int(-1)), -1)
        XCTAssertEqual(exception(), "RangeError: Invalid array length")
        XCTAssertEqual(justSet(h, arr, JA.length, .double(1.5), flags: 0), -1)        // RangeError even when sloppy
        XCTAssertEqual(exception(), "RangeError: Invalid array length")
        XCTAssertEqual(justSet(h, arr, JA.length, .double(4294967296)), -1)
        XCTAssertEqual(exception(), "RangeError: Invalid array length")
        XCTAssertEqual(justDelete(h, arr, JA.length, flags: JP.throwFlag), -1)
        XCTAssertEqual(exception(), "TypeError: Unable to delete property.")
        XCTAssertEqual(justDelete(h, arr, JA.length), 0)
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, arr, JA.length, &d), 1)
        XCTAssertEqual(d.flags & JP.cwe, JP.writable); XCTAssertEqual(int(d.value), 1)
        // read-only length: JSC's text (even for the same value)
        _ = justArraySetLength(h, arr, 1, makeReadOnly: true)
        XCTAssertEqual(justSet(h, arr, JA.length, .int(1)), -1)
        XCTAssertEqual(exception(), "TypeError: Array length is not writable")
        XCTAssertEqual(justSetIndex(h, arr, 5, .int(1)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        // length through a foreign receiver: an own data property of the receiver (jsc: {"value":1,...})
        let arr2 = justNewArrayObject(h, capacity: 0)
        _ = justSetIndex(h, arr2, 0, .int(1)); _ = justSetIndex(h, arr2, 1, .int(2))
        let r = obj()
        XCTAssertEqual(justSetWithReceiver(h, arr2, JA.length, .int(1), receiver: .obj(r), flags: 0), 1)
        XCTAssertEqual(getInt(r, "length"), 1); XCTAssertEqual(justArrayGetLength(arr2), 2)
        // an object inheriting from an array gets its own `length`
        let o = obj(arr2)
        XCTAssertEqual(justSet(h, o, JA.length, .int(1)), 1)
        XCTAssertEqual(ownNames(o), "length"); XCTAssertEqual(justArrayGetLength(arr2), 2)
        XCTAssertEqual(justSet(h, o, justIndexAtom(h, 1), .int(9)), 1)
        XCTAssertEqual(int(justGetIndex(h, arr2, 1)), 2)
        justFree(h, .obj(o)); justFree(h, .obj(arr)); justFree(h, .obj(arr2))
    }

    /// The follow-up CORE-16 named: an inherited setter / read-only index is checked before justElemSetOwn.
    func testInheritedIndexOnTheChain() {
        let p = obj(); readOnly(p, "0", 1)                     // "0" is the index atom 0 (shape key on p)
        let arr = justNewArrayObject(h, capacity: 0)
        justObjectSetProto(h, arr, p)
        XCTAssertEqual(justSetIndex(h, arr, 0, .int(9)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justArrayGetLength(arr), 0)
        XCTAssertEqual(int(justGetIndex(h, arr, 0)), 1)        // a hole reads through the chain
        let ps = obj()
        XCTAssertEqual(justDefineAccessor(h, ps, justIndexAtom(h, 0), getter: .undefined, setter: setter(), flags: JP.configurable), 1)
        let arr2 = justNewArrayObject(h, capacity: 0)
        justObjectSetProto(h, arr2, ps)
        XCTAssertEqual(justSetIndex(h, arr2, 0, .int(9)), 1)
        XCTAssertEqual(getInt(arr2, "_q"), 9)
        XCTAssertEqual(justArrayGetLength(arr2), 0); XCTAssertFalse(justElemHasOwn(arr2, 0))
        // an own element wins over the chain
        _ = justElemSetOwn(h, arr, 3, .int(4))
        XCTAssertEqual(justSetIndex(h, arr, 3, .int(5)), 1)
        XCTAssertEqual(int(justGetIndex(h, arr, 3)), 5)
        // elements of a frozen array prototype refuse an inheriting object's write
        let fa = justNewArrayObject(h, capacity: 0)
        _ = justSetIndex(h, fa, 1, .int(2)); _ = justSetIndex(h, fa, 0, .int(1))
        justElemSetIntegrity(h, fa, frozen: true); justObjectIntegrity(h, fa, .freeze)
        let child = obj(fa)
        XCTAssertEqual(justSet(h, child, justIndexAtom(h, 1), .int(9)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(int(justGet(h, child, justIndexAtom(h, 0))), 1)
        justFree(h, .obj(child)); justFree(h, .obj(arr)); justFree(h, .obj(arr2))
    }

    func testBigIndexAtomsAreElements() {
        let arr = justNewArrayObject(h, capacity: 0)
        let big: UInt32 = 3_000_000_000
        let k = justIndexAtom(h, big)
        XCTAssertFalse(justAtomIsIndex(k))
        XCTAssertEqual(justSet(h, arr, k, .int(1)), 1)
        XCTAssertEqual(justArrayGetLength(arr), big + 1)
        XCTAssertEqual(int(justGetIndex(h, arr, big)), 1)
        XCTAssertEqual(int(justGet(h, arr, k)), 1)
        XCTAssertEqual(justHas(h, arr, k), 1)
        XCTAssertEqual(justDelete(h, arr, k), 1)
        XCTAssertEqual(justHas(h, arr, k), 0)
        // 2^32 - 1 is not an index: an ordinary key
        let notIdx = a("4294967295")
        XCTAssertEqual(justSet(h, arr, notIdx, .int(2)), 1)
        XCTAssertEqual(justArrayGetLength(arr), big + 1)
        XCTAssertEqual(ownNames(arr), "length/4294967295")      // CORE-07: Array `length` is an own key (indices, length, strings)
        justFree(h, .obj(arr))
    }

    // MARK: has / delete / getOwn

    func testDeleteAndHas() {
        let o = obj()
        XCTAssertEqual(justSet(h, o, a("a"), .int(1)), 1)
        XCTAssertEqual(justSet(h, o, a("b"), .int(2)), 1)
        readOnly(o, "nc", 3)
        XCTAssertEqual(justDefineAccessor(h, o, a("acc"), getter: getter(magic: 1), setter: setter(), flags: JP.configurable), 1)
        XCTAssertEqual(justDelete(h, o, a("nc"), flags: JP.throwFlag), -1)
        XCTAssertEqual(exception(), "TypeError: Unable to delete property.")
        XCTAssertEqual(justDelete(h, o, a("nc")), 0)
        XCTAssertEqual(justDelete(h, o, a("acc")), 1)          // the accessor cell is released
        XCTAssertEqual(justHas(h, o, a("acc")), 0)
        XCTAssertEqual(justDelete(h, o, a("a")), 1)
        XCTAssertEqual(justDelete(h, o, a("missing")), 1)
        XCTAssertEqual(ownNames(o), "b/nc")
        XCTAssertEqual(justHas(h, obj(o), a("b")), 1)
        XCTAssertEqual(justHas(h, obj(o), a("a")), 0)
        var d = JustPropDesc()
        XCTAssertEqual(justDefineAccessor(h, o, a("g"), getter: getter(magic: 1), setter: .undefined, flags: JP.enumerable), 1)
        XCTAssertEqual(justGetOwn(h, o, a("g"), &d), 1)
        XCTAssertEqual(d.flags & (JP.hasGet | JP.hasSet | JP.hasValue | JP.enumerable | JP.configurable), JP.hasGet | JP.hasSet | JP.enumerable)
        XCTAssertTrue(justIsCallable(h, d.getter)); XCTAssertTrue(d.setter.isUndefined)
        justFreePropDesc(h, &d)
        // element delete
        let arr = justNewArrayObject(h, capacity: 0)
        _ = justSetIndex(h, arr, 0, .int(1))
        XCTAssertEqual(justHas(h, arr, justIndexAtom(h, 0)), 1)
        XCTAssertEqual(justDelete(h, arr, justIndexAtom(h, 0)), 1)
        XCTAssertEqual(justHas(h, arr, justIndexAtom(h, 0)), 0)
        XCTAssertEqual(justArrayGetLength(arr), 1)
        justFree(h, .obj(arr))
    }

    // MARK: primitive bases

    func testPrimitiveBases() {
        let s = justNewString(h, "ab")
        XCTAssertEqual(int(justGetV(h, s, JA.length)), 2)
        let c = justGetV(h, s, justIndexAtom(h, 1)); XCTAssertEqual(justToSwiftString(h, c), "b"); justFree(h, c)
        XCTAssertTrue(justGetV(h, s, justIndexAtom(h, 2)).isUndefined)
        XCTAssertTrue(justGetV(h, .int(5), a("foo")).isUndefined)
        XCTAssertTrue(justGetV(h, .undefined, a("x")).isException)
        XCTAssertEqual(exception(), "TypeError: undefined is not an object")
        XCTAssertTrue(justGetV(h, .null, a("x")).isException)
        XCTAssertEqual(exception(), "TypeError: null is not an object")
        // PutValue on primitives: strict refusal (jsc: readonly text), null/undefined always throw
        XCTAssertEqual(justSetV(h, s, JA.length, .int(3)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justSetV(h, s, justIndexAtom(h, 0), .int(3), flags: 0), 0)
        XCTAssertEqual(justSetV(h, .int(5), a("foo"), .int(3)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justSetV(h, .null, a("x"), .int(1), flags: 0), -1)
        XCTAssertEqual(exception(), "TypeError: null is not an object")
        justFree(h, s)
    }

    // MARK: exotic dispatch through the class table

    /// getOwnProperty only: "magic" is an own read-only 42 of every instance; everything else is ordinary.
    private static let magicOps: JustExoticOps = {
        var ops = JustExoticOps()
        ops.getOwnProperty = { hp, op, atom, out in
            let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
            if atom == justAtom(h, "magic") {
                if let out { out.assumingMemoryBound(to: JustPropDesc.self).pointee =
                    JustPropDesc(value: .int(42), flags: JP.hasValue | JP.hasWritable | JP.hasConfigurable | JP.hasEnumerable) }
                return 1
            }
            return justOrdinaryGetOwn(h, o, atom, out?.assumingMemoryBound(to: JustPropDesc.self))
        }
        return ops
    }()
    /// get/set/has/delete: a "logging" object answering 7 for every key, refusing every write and delete.
    private static let fullOps: JustExoticOps = {
        var ops = JustExoticOps()
        ops.get = { _, _, _, _ in JustValue.int(7).bits }
        ops.set = { hp, _, _, v, _, _ in justFree(justHeap(hp), JustValue(bits: v)); return 0 }
        ops.has = { _, _, _ in 1 }
        ops.delete = { _, _, _ in 0 }
        return ops
    }()

    private func exoticObject(_ ops: JustExoticOps) -> UnsafeMutablePointer<JustObject> {
        let p = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1)
        p.initialize(to: ops)
        addTeardownBlock { p.deallocate() }
        var info = JustClassInfo(); info.exotic = UnsafePointer(p)
        let id = justRegisterHostClass(h, info)
        return justNewObjectOnShape(h, justRootShape(h, proto: objProto, classKey: id), classID: id)
    }

    func testExoticGetOwnPropertyDrivesGetSetHas() {
        let e = exoticObject(Self.magicOps)
        XCTAssertEqual(getInt(e, "magic"), 42)
        XCTAssertEqual(justHas(h, e, a("magic")), 1)
        XCTAssertEqual(justHasOwn(h, e, a("magic")), 1)
        XCTAssertEqual(justSet(h, e, a("magic"), .int(1)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justSet(h, e, a("plain"), .int(5)), 1)          // ordinary add through the receiver path
        XCTAssertEqual(getInt(e, "plain"), 5)
        let child = obj(e)                                             // met on the chain
        XCTAssertEqual(getInt(child, "magic"), 42)
        XCTAssertEqual(justSet(h, child, a("magic"), .int(1), flags: 0), 0)
        XCTAssertEqual(justSet(h, child, a("plain"), .int(6)), 1)
        XCTAssertEqual(getInt(child, "plain"), 6); XCTAssertEqual(getInt(e, "plain"), 5)
    }

    func testExoticFullOps() {
        let e = exoticObject(Self.fullOps)
        XCTAssertEqual(getInt(e, "anything"), 7)
        XCTAssertEqual(getInt(obj(e), "anything"), 7)
        XCTAssertEqual(justHas(h, obj(e), a("q")), 1)
        XCTAssertEqual(justSet(h, e, a("x"), .int(1), flags: 0), 0)
        XCTAssertEqual(justSet(h, e, a("x"), .int(1)), -1)
        XCTAssertEqual(exception(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(justDelete(h, e, a("x"), flags: JP.throwFlag), -1)
        XCTAssertEqual(exception(), "TypeError: Unable to delete property.")
        XCTAssertEqual(justSet(h, obj(e), a("x"), .int(1), flags: 0), 0)   // the exotic [[Set]] decides for its heirs
    }
}

// MARK: the VM slow paths (compiled JS, host-built prototypes)

final class PropsVMTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    private func fn(_ src: String, _ name: String) -> JustValue {
        let v = ctx.eval(source: src, filename: "t.js"); ctx.release(v)
        return ctx.get(ctx.global, name)
    }

    /// putField: an inherited read-only property drops the write (sloppy), at a cold and a warm site.
    func testVMInheritedReadOnly() {
        let f = fn("function w(o){ o.r = 5; o.n = 2; return o.r + o.n; }", "w"); defer { ctx.release(f) }
        let P = ctx.makeObject(); defer { ctx.release(P) }
        ctx.define(P, "r", .int(1), attributes: [])
        for _ in 0..<3 {
            let o = ctx.makeObject(proto: P)
            XCTAssertEqual(ctx.call(f, this: .undefined, args: [o]).asInt32, 3)
            XCTAssertFalse(justHasOwn(ctx.h, o.objPtr, justAtom(ctx.h, "r")) == 1)
            ctx.release(o)
        }
        // the same site on an object whose chain is clean adds the property
        let q = ctx.makeObject(); defer { ctx.release(q) }
        XCTAssertEqual(ctx.call(f, this: .undefined, args: [q]).asInt32, 7)
    }

    /// putField on a non-extensible receiver: dropped (was a CORE-06 trap); getField of an inherited value.
    func testVMNonExtensibleAndInheritedRead() {
        let f = fn("function w(o){ o.z = 1; return o.k; }", "w"); defer { ctx.release(f) }
        let P = ctx.makeObject(); defer { ctx.release(P) }
        ctx.set(P, "k", .int(4))
        let o = ctx.makeObject(proto: P); defer { ctx.release(o) }
        justObjectIntegrity(ctx.h, o.objPtr, .preventExtensions)
        XCTAssertEqual(ctx.call(f, this: .undefined, args: [o]).asInt32, 4)
        XCTAssertTrue(ctx.get(o, "z").isUndefined)
    }

    /// getField / putField of an Array's `length` (no shape key: the elements header answers).
    func testVMArrayLength() {
        let f = fn("function L(a){ a.length = 1; return a.length; }", "L"); defer { ctx.release(f) }
        let arr = ctx.makeArray([.int(1), .int(2), .int(3)]); defer { ctx.release(arr) }
        XCTAssertEqual(ctx.call(f, this: .undefined, args: [arr]).asInt32, 1)
        XCTAssertEqual(ctx.arrayLength(arr), 1)
    }
}
