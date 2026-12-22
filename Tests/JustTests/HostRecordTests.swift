// HostRecordTests — CORE-24 (Runtime/Host.swift): host classes (finalize, trace through the cycle collector,
// identity), retained values, named / indexed property hooks through the exotic ops, IsHTMLDDA, teardown counts and
// the MPSC task post. IsHTMLDDA rows are the system jsc's (`makeMasquerader()`), checked at the conversion functions
// (the VM's truthiness arm is a reported hook, see the package report).

import XCTest
@testable import Just

// MARK: shared state of the @convention(c) hooks (no captures): single-threaded tests, reset in setUp.

nonisolated(unsafe) private var gFinalized = 0
nonisolated(unsafe) private var gPeerSkipped = 0
nonisolated(unsafe) private var gPeerTouched = 0
nonisolated(unsafe) private var gTaskRan: [Int] = []
nonisolated(unsafe) private var gTaskDiscarded = 0
nonisolated(unsafe) private var gWakes = 0

/// A host record: indexed items, named items, an optional retained JS value and an optional peer object.
private final class Rec {
    var items: [Int32] = []
    var names: [String: Int32] = [:]
    var order: [String] = []
    var retained: JustRetained? = nil
    var peer: UInt64 = 0                          // a peer object's bits (borrowed; finalize checks justCycleDying)
    var sets: [String] = []
}
private func rec(_ o: UnsafeMutablePointer<JustObject>) -> Rec { Unmanaged<Rec>.fromOpaque(justHostPayload(o)!).takeUnretainedValue() }
private func recRaw(_ p: UnsafeMutableRawPointer) -> Rec { rec(p.assumingMemoryBound(to: JustObject.self)) }

private let recFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = Unmanaged<Rec>.fromOpaque(p).takeRetainedValue()
    gFinalized += 1
    if r.peer != 0 {
        let peer = JustValue(bits: r.peer).objPtr
        if justCycleDying(peer) { gPeerSkipped += 1 } else { _ = rec(peer).items.count; gPeerTouched += 1 }
    }
    r.retained?.release(justHeap(hp))
    o.pointee.a = 0
}
private let recTrace: JustTraceFn = { _, op, visit, ctx in
    guard let p = justHostPayload(op.assumingMemoryBound(to: JustObject.self)) else { return }
    Unmanaged<Rec>.fromOpaque(p).takeUnretainedValue().retained?.trace(visit, ctx)
}

private let hIdxGet: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> UInt64 = { _, o, i in
    let r = recRaw(o)
    return Int(i) < r.items.count ? JustValue.int(r.items[Int(i)]).bits : JustValue.uninitialized.bits
}
private let hIdxSet: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32, UInt64) -> Int32 = { _, o, i, v in
    let r = recRaw(o); let x = JustValue(bits: v)
    guard x.isInt else { return 0 }
    while r.items.count <= Int(i) { r.items.append(0) }
    r.items[Int(i)] = x.int32
    return 1
}
private let hIdxLen: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> UInt32 = { _, o in UInt32(recRaw(o).items.count) }
private let hNamGet: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom) -> UInt64 = { hp, o, a in
    let n = justAtomToSwiftString(justHeap(hp), a)
    if let x = recRaw(o).names[n] { return JustValue.int(x).bits }
    return JustValue.uninitialized.bits
}
private let hNamSet: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom, UInt64) -> Int32 = { hp, o, a, v in
    let n = justAtomToSwiftString(justHeap(hp), a); let x = JustValue(bits: v)
    guard x.isInt else { return 0 }
    let r = recRaw(o)
    if r.names[n] == nil { r.order.append(n) }
    r.names[n] = x.int32; r.sets.append(n)
    return 1
}
private let hNamDel: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom) -> Int32 = { hp, o, a in
    let n = justAtomToSwiftString(justHeap(hp), a); let r = recRaw(o)
    r.names[n] = nil; r.order.removeAll { $0 == n }
    return 1
}
private let hNamKeys: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32 = { hp, o, l in
    let h = justHeap(hp); let list = l.assumingMemoryBound(to: JustValueList.self)
    for n in recRaw(o).order { justListAppend(h, &list.pointee, justNewString(h, n)) }
    return 1
}

final class HostRecordTests: XCTestCase {
    private var rt: JustRuntime!
    private var h: JustHeapPtr { rt.heap }
    override func setUp() {
        rt = JustRuntime()
        gFinalized = 0; gPeerSkipped = 0; gPeerTouched = 0; gTaskRan = []; gTaskDiscarded = 0; gWakes = 0
    }
    override func tearDown() { rt.teardown(); rt = nil }

    private var objProto: UnsafeMutablePointer<JustObject> { justIntrinsicObject(h, .objectProto)! }
    private func a(_ s: String) -> JustAtom { justAtom(h, s) }

    private func plainClass(trace: Bool = true) -> UInt16 {
        var info = JustClassInfo()
        info.flags = [.hasPayload]; info.finalize = recFinalize; info.trace = trace ? recTrace : nil
        return justRegisterHostClass(h, info)
    }
    private func hookClass(indexed: Bool = true, named: Bool = true, flags: UInt8 = 0,
                           setters: Bool = true, deleter: Bool = true) -> UInt16 {
        var hk = JustHostPropertyHooks()
        if indexed { hk.indexedGet = hIdxGet; hk.indexedLength = hIdxLen; if setters { hk.indexedSet = hIdxSet } }
        if named { hk.namedGet = hNamGet; hk.namedKeys = hNamKeys; if setters { hk.namedSet = hNamSet }; if deleter { hk.namedDelete = hNamDel } }
        hk.flags = flags
        var info = JustClassInfo()
        info.flags = [.hasPayload]; info.finalize = recFinalize; info.trace = recTrace
        info.exotic = justMakeHostExotic(h, hk)
        return justRegisterHostClass(h, info)
    }
    private func newRec(_ cls: UInt16, _ r: Rec = Rec()) -> UnsafeMutablePointer<JustObject> {
        justNewHostObject(h, class: cls, proto: objProto, payload: Unmanaged.passRetained(r).toOpaque(), word: 0).objPtr
    }
    private func num(_ v: JustValue) -> String {
        defer { justFree(h, v) }
        if v.isInt { return String(v.int32) }
        if v.isUndefined { return "undefined" }
        if v.isException { _ = justTakeException(h); return "!" }
        return "?"
    }
    private func get(_ o: UnsafeMutablePointer<JustObject>, _ k: String) -> String { num(justGet(h, o, a(k))) }
    private func set(_ o: UnsafeMutablePointer<JustObject>, _ k: String, _ v: Int32, strict: Bool = false) -> Int32 {
        justSet(h, o, a(k), .int(v), flags: strict ? JP.throwFlag : 0)
    }
    private func keys(_ o: UnsafeMutablePointer<JustObject>, _ f: JustKeyFilter = [.strings]) -> String {
        var l = JustValueList(ptr: nil, count: 0, cap: 0)
        _ = justOwnKeys(h, o, f, &l)
        var r: [String] = []
        for i in 0..<l.count { r.append(justToSwiftString(h, l.ptr![i]) ?? "?") }
        justListFree(h, &l)
        return r.joined(separator: ",")
    }
    private func drainException() -> String? {
        guard justHasException(h) else { return nil }
        let e = justTakeException(h); defer { justFree(h, e) }
        let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
        return justToSwiftString(h, m)
    }

    // MARK: finalize / trace / retained

    func testFinalizeRunsOnceOnRelease() {
        let cls = plainClass()
        let v = justNewHostObject(h, class: cls, proto: objProto, payload: Unmanaged.passRetained(Rec()).toOpaque(), word: 7)
        XCTAssertEqual(v.objPtr.pointee.b, 7)
        XCTAssertNotNil(justHostPayload(v.objPtr))
        XCTAssertEqual(gFinalized, 0)
        justFree(h, v)
        XCTAssertEqual(gFinalized, 1)
    }

    func testRetainedValueHeldAndReleasedByFinalize() {
        let cls = plainClass()
        let inner = justNewObject(h, proto: objProto)
        let r = Rec()
        r.retained = .retain(.obj(inner))                  // +1 held by the record
        let before = h.pointee.liveObjects
        let o = newRec(cls, r)
        justFree(h, .obj(inner))                           // drop our own count: only the record holds `inner`
        XCTAssertEqual(h.pointee.liveObjects, before + 1)   // inner (kept) + host object, minus nothing yet
        justFree(h, .obj(o))
        XCTAssertEqual(gFinalized, 1)
        XCTAssertEqual(h.pointee.liveObjects, before - 1)   // both gone: the finalize released the retained value
    }

    func testTraceThroughCycleCollector() {
        let cls = plainClass()
        rt.collectGarbage()
        let base = h.pointee.liveObjects
        for _ in 0..<50 {
            // host object -> retained inner -> back to the host object through a property: only the collector frees it
            let r = Rec()
            let inner = justNewObject(h, proto: objProto)
            r.retained = .retain(.obj(inner))
            let o = newRec(cls, r)
            XCTAssertEqual(justDefineValue(h, inner, a("back"), justDupped(.obj(o)), flags: JP.cwe), 1)
            justFree(h, .obj(inner)); justFree(h, .obj(o))
        }
        XCTAssertEqual(h.pointee.liveObjects, base + 100)
        XCTAssertEqual(gFinalized, 0)
        rt.collectGarbage()
        XCTAssertEqual(h.pointee.liveObjects, base)
        XCTAssertEqual(gFinalized, 50)
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    func testTraceKeepsLiveRetainedValues() {
        let cls = plainClass()
        let r = Rec()
        let inner = justNewObject(h, proto: objProto)
        XCTAssertEqual(justDefineValue(h, inner, a("v"), .int(41), flags: JP.cwe), 1)
        r.retained = .retain(.obj(inner))
        let o = newRec(cls, r)
        XCTAssertEqual(justDefineValue(h, inner, a("host"), justDupped(.obj(o)), flags: JP.cwe), 1)   // a cycle
        justFree(h, .obj(inner))
        // `o` is still referenced by us: the cycle is live and its retained inner must survive collections.
        rt.collectGarbage(); rt.collectGarbage()
        XCTAssertEqual(gFinalized, 0)
        XCTAssertEqual(num(justGet(h, rec(o).retained!.value.objPtr, a("v"))), "41")
        justFree(h, .obj(o))
        rt.collectGarbage()
        XCTAssertEqual(gFinalized, 1)
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    func testFinalizeChecksCycleDyingBeforeTouchingPeer() {
        let cls = plainClass()
        rt.collectGarbage()
        for _ in 0..<20 {
            let ra = Rec(), rb = Rec()
            let x = newRec(cls, ra), y = newRec(cls, rb)
            ra.peer = JustValue.obj(y).bits; rb.peer = JustValue.obj(x).bits
            XCTAssertEqual(justDefineValue(h, x, a("p"), justDupped(.obj(y)), flags: JP.cwe), 1)
            XCTAssertEqual(justDefineValue(h, y, a("p"), justDupped(.obj(x)), flags: JP.cwe), 1)
            justFree(h, .obj(x)); justFree(h, .obj(y))
        }
        rt.collectGarbage()
        XCTAssertEqual(gFinalized, 40)
        XCTAssertEqual(gPeerTouched, 0)               // every peer was dying: its payload was never read
        XCTAssertEqual(gPeerSkipped, 40)
    }

    // MARK: identity (wrapper slot)

    func testWrapperSlotWeakIdentityAndDeath() {
        let cls = plainClass()
        let slot = UnsafeMutablePointer<JustWrapperSlot>.allocate(capacity: 1)
        slot.initialize(to: JustWrapperSlot())
        defer { slot.deallocate() }
        XCTAssertTrue(justWrapperGet(h, slot).isUndefined)
        let w = newRec(cls)
        justWrapperSet(h, slot, .obj(w))
        let again = justWrapperGet(h, slot)
        XCTAssertEqual(again.bits, JustValue.obj(w).bits)             // the same wrapper every time (identity)
        justFree(h, again)
        justFree(h, .obj(w))                                          // the last count: stateless wrapper dies
        XCTAssertEqual(gFinalized, 1)
        XCTAssertEqual(slot.pointee.bits, 0)                          // the engine cleared the back pointer
        XCTAssertTrue(justWrapperGet(h, slot).isUndefined)            // a new wrapper is made on next touch
    }

    func testWrapperSlotPromoteKeepsWrapperAliveUntilDemoteOrClear() {
        let cls = plainClass()
        let slot = UnsafeMutablePointer<JustWrapperSlot>.allocate(capacity: 2)
        slot.initialize(repeating: JustWrapperSlot(), count: 2)
        defer { slot.deallocate() }
        let w = newRec(cls)
        justWrapperSet(h, slot, .obj(w))
        justWrapperPromote(h, slot)
        justWrapperPromote(h, slot)                                   // idempotent
        justFree(h, .obj(w))
        rt.collectGarbage()
        XCTAssertEqual(gFinalized, 0)                                 // JS-visible state: the node keeps it
        let got = justWrapperGet(h, slot)
        XCTAssertTrue(got.isObj)
        justFree(h, got)
        justWrapperDemote(h, slot)                                    // weak again: nothing else holds it
        XCTAssertEqual(gFinalized, 1)
        XCTAssertEqual(slot.pointee.bits, 0)
        // clear from the node's finalize (strong and weak)
        let w2 = newRec(cls); justWrapperSet(h, slot + 1, .obj(w2)); justWrapperPromote(h, slot + 1)
        justFree(h, .obj(w2))
        justWrapperClear(h, slot + 1)
        XCTAssertEqual(gFinalized, 2)
        let w3 = newRec(cls); justWrapperSet(h, slot + 1, .obj(w3))
        justWrapperClear(h, slot + 1)                                 // weak clear: deregisters, wrapper untouched
        XCTAssertEqual(gFinalized, 2)
        justFree(h, .obj(w3))
        XCTAssertEqual(gFinalized, 3)
        XCTAssertEqual(slot[1].bits, 0)
    }

    // MARK: indexed hooks

    func testIndexedGetSetLengthKeys() {
        let cls = hookClass(named: false)
        let r = Rec(); r.items = [10, 20, 30]
        let o = newRec(cls, r)
        XCTAssertEqual(get(o, "0"), "10"); XCTAssertEqual(get(o, "2"), "30"); XCTAssertEqual(get(o, "3"), "undefined")
        XCTAssertEqual(justHas(h, o, justIndexAtom(h, 1)), 1)
        XCTAssertEqual(justHas(h, o, justIndexAtom(h, 5)), 0)
        XCTAssertEqual(set(o, "1", 99), 1); XCTAssertEqual(r.items, [10, 99, 30])
        XCTAssertEqual(justSetIndex(h, o, 4, .int(7)), 1); XCTAssertEqual(r.items, [10, 99, 30, 0, 7])
        XCTAssertEqual(keys(o), "0,1,2,3,4")
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, o, justIndexAtom(h, 0), &d), 1)
        XCTAssertEqual(d.flags & (JP.writable | JP.enumerable | JP.configurable), JP.writable | JP.enumerable | JP.configurable)
        justFreePropDesc(h, &d)
        // delete of a supported index is refused, of an unsupported one succeeds
        XCTAssertEqual(justDelete(h, o, justIndexAtom(h, 0)), 0)
        XCTAssertEqual(justDelete(h, o, justIndexAtom(h, 50)), 1)
        // expandos still work for non-index keys
        XCTAssertEqual(set(o, "expando", 5), 1)
        XCTAssertEqual(get(o, "expando"), "5")
        XCTAssertEqual(keys(o), "0,1,2,3,4,expando")
        justFree(h, .obj(o))
    }

    func testIndexedWithoutSetterIsReadOnly() {
        let cls = hookClass(named: false, setters: false)
        let r = Rec(); r.items = [1]
        let o = newRec(cls, r)
        XCTAssertEqual(set(o, "0", 9), 0)                              // sloppy: refused silently
        XCTAssertEqual(r.items, [1])
        XCTAssertEqual(set(o, "0", 9, strict: true), -1)
        XCTAssertNotNil(drainException())
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, o, justIndexAtom(h, 0), &d), 1)
        XCTAssertEqual(d.flags & JP.writable, 0)
        justFreePropDesc(h, &d)
        var def = JustPropDesc(value: .int(3), getter: .undefined, setter: .undefined, flags: JP.hasValue)
        XCTAssertEqual(justDefine(h, o, justIndexAtom(h, 0), &def, flags: 0), 0)
        XCTAssertEqual(justDefine(h, o, justIndexAtom(h, 9), &def, flags: 0), 0)   // not even a new index
        justFree(h, .obj(o))
    }

    func testIndexedSetThroughForeignReceiverDefinesOnReceiver() {
        // OrdinarySetWithOwnDescriptor: a writable data own property seen with a different receiver writes the receiver.
        let cls = hookClass(named: false)
        let r = Rec(); r.items = [1]
        let o = newRec(cls, r)
        let recv = justNewObject(h, proto: objProto)
        XCTAssertEqual(justSetWithReceiver(h, o, justIndexAtom(h, 0), .int(8), receiver: .obj(recv), flags: 0), 1)
        XCTAssertEqual(r.items, [1])
        XCTAssertEqual(num(justGet(h, recv, justIndexAtom(h, 0))), "8")
        justFree(h, .obj(recv)); justFree(h, .obj(o))
    }

    // MARK: named hooks

    func testNamedGetSetDeleteKeys() {
        let cls = hookClass(indexed: false)
        let r = Rec(); r.names = ["a": 1, "b": 2]; r.order = ["a", "b"]
        let o = newRec(cls, r)
        XCTAssertEqual(get(o, "a"), "1"); XCTAssertEqual(get(o, "zz"), "undefined")
        XCTAssertEqual(justHas(h, o, a("b")), 1); XCTAssertEqual(justHas(h, o, a("c")), 0)
        XCTAssertEqual(set(o, "c", 3), 1); XCTAssertEqual(r.names["c"], 3)
        XCTAssertEqual(keys(o), "a,b,c")
        XCTAssertEqual(justDelete(h, o, a("a")), 1)
        XCTAssertNil(r.names["a"])
        XCTAssertEqual(keys(o), "b,c")
        // the setter, not an own data property, got the write
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, o, a("b"), &d), 1)
        XCTAssertEqual(d.flags & (JP.writable | JP.enumerable | JP.configurable), JP.writable | JP.enumerable | JP.configurable)
        justFreePropDesc(h, &d)
        // defineProperty with a data descriptor routes to the named setter; an accessor descriptor is refused
        var dd = JustPropDesc(value: .int(77), getter: .undefined, setter: .undefined, flags: JP.hasValue)
        XCTAssertEqual(justDefine(h, o, a("n"), &dd, flags: 0), 1); XCTAssertEqual(r.names["n"], 77)
        var acc = JustPropDesc(value: .undefined, getter: .undefined, setter: .undefined, flags: JP.hasGet)
        XCTAssertEqual(justDefine(h, o, a("b"), &acc, flags: 0), 0)
        justFree(h, .obj(o))
    }

    func testNamedPropertiesAreShadowedByOwnAndPrototypeUnlessOverrideBuiltIns() {
        for override in [false, true] {
            let cls = hookClass(indexed: false, flags: override ? JustHostHookFlags.legacyOverrideBuiltIns : 0, setters: false)
            let r = Rec()
            let proto = justNewObject(h, proto: objProto)
            XCTAssertEqual(justDefineValue(h, proto, a("inherited"), .int(200), flags: JP.cwe), 1)
            let o = justNewHostObject(h, class: cls, proto: proto, payload: Unmanaged.passRetained(r).toOpaque(), word: 0).objPtr
            XCTAssertEqual(justDefineValue(h, o, a("own"), .int(100), flags: JP.cwe), 1)       // an expando (name not supported yet)
            XCTAssertTrue(r.names.isEmpty)
            r.names = ["own": 1, "inherited": 2, "plain": 3]; r.order = ["own", "inherited", "plain"]
            XCTAssertEqual(get(o, "plain"), "3")
            XCTAssertEqual(get(o, "own"), override ? "1" : "100")
            XCTAssertEqual(get(o, "inherited"), override ? "2" : "200")
            XCTAssertEqual(keys(o), override ? "own,inherited,plain" : "plain,own")      // named first, then own keys, no duplicates
            justFree(h, .obj(o)); justFree(h, .obj(proto))
        }
    }

    func testLegacyUnenumerableNamedProperties() {
        let cls = hookClass(indexed: false, flags: JustHostHookFlags.legacyUnenumerableNamed)
        let r = Rec(); r.names = ["a": 1]; r.order = ["a"]
        let o = newRec(cls, r)
        XCTAssertEqual(keys(o, [.strings]), "a")                       // still an own key
        XCTAssertEqual(keys(o, [.strings, .enumerableOnly]), "")       // but not enumerable (Object.keys / for-in)
        XCTAssertEqual(get(o, "a"), "1")
        justFree(h, .obj(o))
    }

    func testNamedWithoutSetterOrDeleter() {
        let cls = hookClass(indexed: false, setters: false, deleter: false)
        let r = Rec(); r.names = ["a": 1]; r.order = ["a"]
        let o = newRec(cls, r)
        XCTAssertEqual(set(o, "a", 5), 0)                              // supported name, no setter: read-only
        XCTAssertEqual(set(o, "new", 5), 1)                            // unsupported name: an ordinary expando
        XCTAssertEqual(get(o, "new"), "5")
        XCTAssertEqual(justDelete(h, o, a("a")), 0)                    // visible named property without a deleter
        XCTAssertEqual(justDelete(h, o, a("new")), 1)
        var dd = JustPropDesc(value: .int(1), getter: .undefined, setter: .undefined, flags: JP.hasValue)
        XCTAssertEqual(justDefine(h, o, a("a"), &dd, flags: 0), 0)     // existing named, no setter: refused
        justFree(h, .obj(o))
    }

    func testSymbolKeysSkipTheHooks() {
        let cls = hookClass()
        let o = newRec(cls)
        let symv = justNewSymbol(h, description: .undefined); defer { justFree(h, symv) }
        let sym = justToPropertyKey(h, symv)
        XCTAssertEqual(justHas(h, o, sym), 0)
        XCTAssertEqual(justDefineValue(h, o, sym, .int(4), flags: JP.cwe), 1)
        XCTAssertEqual(justHas(h, o, sym), 1)
        justFree(h, .obj(o))
    }

    func testHostObjectsDoNotUseICs() {
        XCTAssertTrue(justClassIsExotic(h, hookClass()))
        XCTAssertFalse(justClassIsExotic(h, plainClass()))
    }

    // MARK: IsHTMLDDA (rows from the system jsc: makeMasquerader())

    func testIsHTMLDDARowsMatchJSC() {
        // jsc: typeof undefined, !!d false, d == null true, d == undefined true, d === undefined false,
        //      d != null false, (d == 0 / d == "" go through ToPrimitive: no Object.prototype methods yet, BLT-01), (d ?? x) is d, d ? 1 : 2 -> 2, d === d true.
        var hk = JustHostPropertyHooks(); hk.flags = JustHostHookFlags.isHTMLDDA; hk.namedGet = hNamGet
        var info = JustClassInfo(); info.flags = [.hasPayload]; info.finalize = recFinalize
        info.exotic = justMakeHostExotic(h, hk)
        let cls = justRegisterHostClass(h, info)
        let o = newRec(cls)
        let d = JustValue.obj(o)
        XCTAssertTrue(justIsHTMLDDA(o))
        XCTAssertEqual(justTypeofKind(h, d), .undefined)
        XCTAssertFalse(justToBoolean(d))
        XCTAssertEqual(justLooseEquals(h, d, .null), 1); XCTAssertEqual(justLooseEquals(h, .null, d), 1)
        XCTAssertEqual(justLooseEquals(h, d, .undefined), 1); XCTAssertEqual(justLooseEquals(h, .undefined, d), 1)
        XCTAssertFalse(justStrictEquals(d, .undefined))
        XCTAssertEqual(justLooseEquals(h, d, d), 1)
        XCTAssertFalse(d.isUndefinedOrNull)                                  // `??` / `?.` see an object
        // ordinary objects and other host objects are unaffected
        let plain = newRec(plainClass())
        XCTAssertEqual(justTypeofKind(h, .obj(plain)), .object)
        XCTAssertTrue(justToBoolean(.obj(plain)))
        XCTAssertEqual(justLooseEquals(h, .obj(plain), .null), 0)
        XCTAssertEqual(justLooseEquals(h, .null, .null), 1)
        XCTAssertEqual(justLooseEquals(h, .undefined, .int(0)), 0)
        // the per-instance mark works on a class without the hook flag
        justMarkHTMLDDA(plain)
        XCTAssertEqual(justTypeofKind(h, .obj(plain)), .undefined)
        justFree(h, .obj(plain)); justFree(h, d)
    }

    func testIsHTMLDDACallableStillUndefinedTypeof() {
        // document.all is callable in browsers: the IsHTMLDDA test precedes the callable one.
        var info = JustClassInfo(); info.flags = [.hasPayload, .callable, .isHTMLDDA]; info.finalize = recFinalize
        let cls = justRegisterHostClass(h, info)
        let o = newRec(cls)
        XCTAssertTrue(justIsCallable(h, .obj(o)))
        XCTAssertEqual(justTypeofKind(h, .obj(o)), .undefined)
        XCTAssertEqual(num(justTypeofString(h, .obj(o))), "?")             // interned "undefined" string, not a number
        let s = justTypeofString(h, .obj(o)); defer { justFree(h, s) }
        XCTAssertEqual(justToSwiftString(h, s), "undefined")
        justFree(h, .obj(o))
    }

    // MARK: teardown counts

    func testTeardownFinalizesEveryLiveHostRecordOnce() {
        let cls = plainClass()
        let slotHolder = hookClass()
        var keep: [JustValue] = []
        for i in 0..<25 {
            let r = Rec()
            r.retained = .retain(.obj(justNewObject(h, proto: objProto)))
            // a host object reachable only from another object's slot (a leaked-cycle shape at teardown)
            let o = newRec(i % 2 == 0 ? cls : slotHolder, r)
            keep.append(.obj(o))
        }
        let holder = justNewObject(h, proto: objProto)
        XCTAssertEqual(justDefineValue(h, holder, a("x"), justDupped(keep[0]), flags: JP.cwe), 1)
        XCTAssertEqual(gFinalized, 0)
        rt.teardown()                                                       // values in `keep` were never released
        XCTAssertEqual(gFinalized, 25)
        rt.teardown()                                                       // idempotent
        XCTAssertEqual(gFinalized, 25)
    }

    func testTeardownDiscardsUnrunTasks() {
        justSetTaskHandler(h, kind: 3, { _, _, _, run in if run { gTaskRan.append(1) } else { gTaskDiscarded += 1 } })
        for _ in 0..<5 { justPostTask(h, kind: 3, payload: nil) }
        rt.teardown()
        XCTAssertEqual(gTaskDiscarded, 5)
        XCTAssertEqual(gTaskRan, [])
    }

    // MARK: MPSC task post

    func testTaskPostFromManyThreads() {
        justSetTaskHandler(h, kind: 1, { _, _, p, run in
            guard run, let p else { return }
            gTaskRan.append(Int(bitPattern: p))
        })
        justSetTaskWake(h, { _ in gWakes += 1 }, opaque: nil)   // called from poster threads: racy counter, only >0 is asserted
        let threads = 8, per = 500
        let hp = h
        let group = DispatchGroup()
        for t in 0..<threads {
            group.enter()
            Thread.detachNewThread {
                for i in 0..<per { justPostTask(hp, kind: 1, payload: UnsafeMutableRawPointer(bitPattern: (t << 20) | (i + 1))) }
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(justPendingTaskCount(h), threads * per)
        XCTAssertEqual(gTaskRan.count, 0)                                // nothing runs until pumped
        rt.drainTasks()
        // options.maxJobsPerDrain (1000) bounds one drain; keep pumping
        var guardN = 0
        while justPendingTaskCount(h) > 0 && guardN < 100 { rt.drainTasks(); guardN += 1 }
        XCTAssertEqual(gTaskRan.count, threads * per)
        XCTAssertEqual(justPendingTaskCount(h), 0)
        // per-thread FIFO and no loss / duplication
        var next = [Int](repeating: 1, count: threads)
        for x in gTaskRan {
            let t = x >> 20, i = x & 0xFFFFF
            XCTAssertEqual(i, next[t], "thread \(t) out of order")
            next[t] += 1
        }
        XCTAssertEqual(next, [Int](repeating: per + 1, count: threads))
    }

    func testDrainHonorsMaxAndKeepsOrder() {
        justSetTaskHandler(h, kind: 2, { _, _, p, run in if run { gTaskRan.append(Int(bitPattern: p)) } })
        for i in 1...10 { justPostTask(h, kind: 2, payload: UnsafeMutableRawPointer(bitPattern: i)) }
        XCTAssertEqual(justDrainTasks(h, max: 4), 4)
        justPostTask(h, kind: 2, payload: UnsafeMutableRawPointer(bitPattern: 11))
        XCTAssertEqual(justDrainTasks(h), 7)
        XCTAssertEqual(gTaskRan, Array(1...11))                          // the unrun rest stays ahead of later posts
        XCTAssertEqual(justDrainTasks(h), 0)
    }

    func testTaskHandlerPostingDuringDrainRunsNextDrain() {
        justSetTaskHandler(h, kind: 4, { hp, _, p, run in
            guard run else { return }
            gTaskRan.append(Int(bitPattern: p))
            if Int(bitPattern: p) == 1 { justPostTask(justHeap(hp), kind: 4, payload: UnsafeMutableRawPointer(bitPattern: 2)) }
        })
        justPostTask(h, kind: 4, payload: UnsafeMutableRawPointer(bitPattern: 1))
        XCTAssertEqual(justDrainTasks(h), 1)
        XCTAssertEqual(justDrainTasks(h), 1)
        XCTAssertEqual(gTaskRan, [1, 2])
    }
}

