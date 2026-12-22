// BindingsTestImpl — DOM-14: the hand-written impl side of Tools/just-idl/Emitter/Tests/bindingstest.idl (Thing, Widget,
// Gadget, Bag, Pairs), called by the generated thunks in Generated/BindingsTest.generated.swift. Test code: the
// payloads are Swift objects (the engine sees only the opaque payload word); the other interfaces use generated stubs.

@testable import Just

// MARK: payload records

class BTRec {
    var pokes = 0
    func release(_ h: JustHeapPtr) {}
    func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {}
}
final class BTWidget: BTRec {
    var name: String
    var size: Int32
    var level: UInt8 = 0
    var mode = 0
    var ratio = 0.0
    var gadget: JustRetained? = nil          // Widget.gadget
    var fwd: JustRetained? = nil             // the [PutForwards] target, made on first read
    init(name: String, size: Int32) { self.name = name; self.size = size }
    override func release(_ h: JustHeapPtr) { gadget?.release(h); fwd?.release(h); gadget = nil; fwd = nil }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { gadget?.trace(visit, ctx); fwd?.trace(visit, ctx) }
}
final class BTGadget: BTRec { var value = "" }
final class BTBag: BTRec { var items: [Int32] = []; var names: [String: Int32] = [:]; var order: [String] = [] }
final class BTPairs: BTRec { var pairs: [(String, String)] = [] }

nonisolated(unsafe) var btFinalized = 0
nonisolated(unsafe) var btSubMade = 0
nonisolated(unsafe) var btCount: Int32 = 0
nonisolated(unsafe) var btLastConfig = ""
nonisolated(unsafe) var btEachSeen: [Int32] = []

let btFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = Unmanaged<BTRec>.fromOpaque(p).takeRetainedValue()
    r.release(justHeap(hp))
    o.pointee.a = 0
    btFinalized += 1
}
let btTrace: JustTraceFn = { _, op, visit, ctx in
    guard let p = justHostPayload(op.assumingMemoryBound(to: JustObject.self)) else { return }
    Unmanaged<BTRec>.fromOpaque(p).takeUnretainedValue().trace(visit, ctx)
}

func btRec<T: BTRec>(_ o: UnsafeMutablePointer<JustObject>, _: T.Type = T.self) -> T {
    Unmanaged<BTRec>.fromOpaque(justIDLPayload(o)!).takeUnretainedValue() as! T
}
func btStr(_ h: JustHeapPtr, _ v: JustValue) -> String { justToSwiftString(h, v) ?? "?" }
func btNew(_ h: JustHeapPtr, _ id: Int, _ r: BTRec, newTarget: JustValue = .undefined) -> JustValue {
    justIDLNewWrapper(h, id, payload: Unmanaged<BTRec>.passRetained(r).toOpaque(), newTarget: newTarget)
}
/// Registers the payload-owning wrapper classes (after justIDLAttach).
func btRegisterClasses(_ h: JustHeapPtr) {
    for id in 0...5 { _ = justIDLWrapperClass(h, id, finalize: btFinalize, trace: btTrace) }
}

// MARK: Thing

nonisolated func justImpl_Thing_poke(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) { btRec(p0, BTRec.self).pokes += 1 }
nonisolated func justImpl_Thing_get_kind(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, btRec(p0, BTRec.self) is BTWidget ? "widget" : "thing")
}

// MARK: Widget

nonisolated func justImpl_Widget_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ name: JustValue, _ size: Int32) -> JustValue {
    btNew(h, 1, BTWidget(name: btStr(h, name), size: size), newTarget: nt)
}
nonisolated func justImpl_Widget_resize(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ w: Int32, _ hh: Int32?) {
    btRec(p0, BTWidget.self).size = w &+ (hh ?? 0)
}
nonisolated func justImpl_Widget_describe(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ m: Int) -> JustValue {
    justNewString(h, "mode:" + justIDLEnum_WidgetMode[m].description)
}
nonisolated func justImpl_Widget_sum(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ l: JustValueList) -> Int32 {
    var s: Int32 = 0
    for i in 0..<l.count { s &+= l.ptr![i].int32 }
    return s
}
nonisolated func justImpl_Widget_pick_0(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ x: Int32) -> JustValue {
    justNewString(h, "long:\(x)")
}
nonisolated func justImpl_Widget_pick_1(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ s: JustValue) -> JustValue {
    justNewString(h, "string:" + btStr(h, s))
}
nonisolated func justImpl_Widget_pick_2(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ g: UnsafeMutablePointer<JustObject>, _ f: Bool) -> JustValue {
    justNewString(h, "gadget:\(btRec(g, BTGadget.self).value):\(f)")
}
nonisolated func justImpl_Widget_configure(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ d: JustIDLDict_WidgetInit) -> Bool {
    var nums = "-"
    if let l = d.nums { nums = (0..<l.count).map { String(l.ptr![$0].int32) }.joined(separator: ",") }
    let g = d.gadget.map { btRec($0, BTGadget.self).value } ?? "null"
    btLastConfig = "base=\(d.base) label=\(btStr(h, d.label)) mode=\(d.mode) nums=\(nums) on=\(d.on) gadget=\(g)"
    return d.on
}
nonisolated func justImpl_Widget_each(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ cb: JustValue) {
    for i: Int32 in 1...3 {
        var a = JustValue.int(i)
        let r = justCall(h, cb, .undefined, &a, 1)
        if r.isException { return }
        justFree(h, r)
    }
}
nonisolated func justImpl_Widget_join(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ l: JustValueList, _ sep: JustValue) -> JustValue {
    justNewString(h, (0..<l.count).map { btStr(h, l.ptr![$0]) }.joined(separator: btStr(h, sep)))
}
nonisolated func justImpl_Widget_keysOf(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ l: JustValueList) -> JustValue {
    var parts: [String] = []
    var i = 0
    while i + 1 < l.count { parts.append(btStr(h, l.ptr![i]) + "=" + String(l.ptr![i + 1].int32)); i += 2 }
    return justNewString(h, parts.joined(separator: ";"))
}
nonisolated func justImpl_Widget_which(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ u: JustIDLUnion) -> JustValue {
    let v = u.tag == 2 ? btRec(u.value.objPtr, BTGadget.self).value : btStr(h, u.value)
    return justNewString(h, "\(u.tag):\(v)")
}
nonisolated func justImpl_Widget_usv(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ s: JustValue) -> JustValue { justDupped(s) }
nonisolated func justImpl_Widget_big(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ x: UInt64) -> UInt64 { x &+ 1 }
nonisolated func justImpl_Widget_static_isWidget(_ h: JustHeapPtr, _ v: JustValue) -> Bool { justIDLImplements(h, v, 1) }
nonisolated func justImpl_Widget_get_name(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, btRec(p0, BTWidget.self).name)
}
nonisolated func justImpl_Widget_get_size(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { btRec(p0, BTWidget.self).size }
nonisolated func justImpl_Widget_set_size(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ v: Int32) { btRec(p0, BTWidget.self).size = v }
nonisolated func justImpl_Widget_get_level(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt8 { btRec(p0, BTWidget.self).level }
nonisolated func justImpl_Widget_set_level(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ v: UInt8) { btRec(p0, BTWidget.self).level = v }
nonisolated func justImpl_Widget_get_mode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justIDLEnum_WidgetMode[btRec(p0, BTWidget.self).mode].description)
}
nonisolated func justImpl_Widget_set_mode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ v: Int) { btRec(p0, BTWidget.self).mode = v }
nonisolated func justImpl_Widget_get_ratio(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double { btRec(p0, BTWidget.self).ratio }
nonisolated func justImpl_Widget_set_ratio(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ v: Double) { btRec(p0, BTWidget.self).ratio = v }
nonisolated func justImpl_Widget_get_gadget(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let g = btRec(p0, BTWidget.self).gadget else { return .null }
    return justDupped(g.value)
}
nonisolated func justImpl_Widget_set_gadget(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ g: UnsafeMutablePointer<JustObject>?) {
    let r = btRec(p0, BTWidget.self)
    r.gadget?.release(h)
    r.gadget = g.map { .retain(.obj($0)) }
}
nonisolated func justImpl_Widget_get_sub(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    btSubMade += 1
    let g = BTGadget(); g.value = "sub"
    return btNew(h, 2, g)
}
nonisolated func justImpl_Widget_get_rep(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { 7 }
nonisolated func justImpl_Widget_get_fwd(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = btRec(p0, BTWidget.self)
    if r.fwd == nil {
        let g = BTGadget(); g.value = "fwd0"
        let v = btNew(h, 2, g)
        r.fwd = .retain(v); justFree(h, v)
    }
    return justDupped(r.fwd!.value)
}
nonisolated func justImpl_Widget_get_id(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, "w-id") }
nonisolated func justImpl_Widget_static_get_count(_ h: JustHeapPtr) -> Int32 { btCount }
nonisolated func justImpl_Widget_static_set_count(_ h: JustHeapPtr, _ v: Int32) { btCount = v }
nonisolated func justImpl_Widget_toString(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, "Widget(\(btRec(p0, BTWidget.self).name))")
}

// MARK: Gadget

nonisolated func justImpl_Gadget_get_value(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, btRec(p0, BTGadget.self).value)
}
nonisolated func justImpl_Gadget_set_value(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    btRec(p0, BTGadget.self).value = btStr(h, v)
}

// MARK: Bag (indexed + named getters/setters, deleter)

nonisolated func justImpl_Bag_item(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> Int32 {
    let r = btRec(p0, BTBag.self); return Int(i) < r.items.count ? r.items[Int(i)] : 0
}
nonisolated func justImpl_Bag_namedItem(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ n: JustValue) -> Int32? {
    btRec(p0, BTBag.self).names[btStr(h, n)]
}
nonisolated func justImpl_Bag_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(btRec(p0, BTBag.self).items.count) }
nonisolated func justImpl_Bag_indexedGet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let r = btRec(p0, BTBag.self); return Int(i) < r.items.count ? .int(r.items[Int(i)]) : .uninitialized
}
nonisolated func justImpl_Bag_indexedLength(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(btRec(p0, BTBag.self).items.count) }
nonisolated func justImpl_Bag_indexedSet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ i: UInt32, _ v: Int32) -> Int32 {
    let r = btRec(p0, BTBag.self)
    while r.items.count <= Int(i) { r.items.append(0) }
    r.items[Int(i)] = v
    return 1
}
nonisolated func justImpl_Bag_namedGet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue {
    btRec(p0, BTBag.self).names[justAtomToSwiftString(h, a)].map { .int($0) } ?? .uninitialized
}
nonisolated func justImpl_Bag_namedKeys(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ l: UnsafeMutablePointer<JustValueList>) -> Int32 {
    for n in btRec(p0, BTBag.self).order { justListAppend(h, &l.pointee, justNewString(h, n)) }
    return 1
}
nonisolated func justImpl_Bag_namedSet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ v: Int32) -> Int32 {
    let r = btRec(p0, BTBag.self), n = justAtomToSwiftString(h, a)
    if r.names[n] == nil { r.order.append(n) }
    r.names[n] = v
    return 1
}
nonisolated func justImpl_Bag_namedDelete(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int32 {
    let r = btRec(p0, BTBag.self), n = justAtomToSwiftString(h, a)
    r.names[n] = nil; r.order.removeAll { $0 == n }
    return 1
}

// MARK: Pairs (pair iterable)

nonisolated func justImpl_Pairs_constructor(_ h: JustHeapPtr, _ nt: JustValue) -> JustValue { btNew(h, 5, BTPairs(), newTarget: nt) }
nonisolated func justImpl_Pairs_append(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ k: JustValue, _ v: JustValue) {
    btRec(p0, BTPairs.self).pairs.append((btStr(h, k), btStr(h, v)))
}
nonisolated func justImpl_Pairs_pairAt(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                       _ k: UnsafeMutablePointer<UInt64>, _ v: UnsafeMutablePointer<UInt64>) -> Int32 {
    let r = btRec(p0, BTPairs.self)
    guard Int(i) < r.pairs.count else { return 0 }
    k.pointee = justNewString(h, r.pairs[Int(i)].0).bits
    v.pointee = justNewString(h, r.pairs[Int(i)].1).bits
    return 1
}

// MARK: a script-free iterable (BLT-00 has no %Array.prototype%[@@iterator] yet): `{ [@@iterator]() { return this },
// next() }` over the object's own indexed elements `0..<length` (a plain array object).

let btIterSelf: JustNativeFn = { _, this, _, _, _ in justDupped(JustValue(bits: this)).bits }
let btIterNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp), o = JustValue(bits: this).objPtr
    let i = justGet(h, o, justAtom(h, "__i")), src = justGet(h, o, justAtom(h, "__src"))
    defer { justFree(h, src) }
    let n = justGet(h, src.objPtr, JA.length)
    let k = i.isInt ? i.int32 : 0
    if k >= n.int32 { return justIterResult(h, .undefined, done: true).bits }
    _ = justSet(h, o, justAtom(h, "__i"), .int(k + 1), flags: 0)
    return justIterResult(h, justGet(h, src.objPtr, justIndexAtom(h, UInt32(k))), done: false).bits
}
/// An iterable over `array` (consumed).
func btIterable(_ h: JustHeapPtr, _ array: JustValue) -> JustValue {
    let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    _ = justSet(h, o, justAtom(h, "__src"), array, flags: 0)
    _ = justDefineValue(h, o, JA.symIterator, justNewNative(h, btIterSelf, name: JA.symIterator, length: 0, flags: []), flags: JP.cwe)
    _ = justDefineValue(h, o, JA.next, justNewNative(h, btIterNext, name: JA.next, length: 0, flags: []), flags: JP.cwe)
    return .obj(o)
}
