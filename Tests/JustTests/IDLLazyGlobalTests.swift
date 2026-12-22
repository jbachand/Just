// IDLLazyGlobalTests — DOM-15: lazy materialization of the generated WebIDL surface (Runtime/IDLTable.swift,
// Runtime/LazyGlobal.swift). The gate: a lazy realm agrees with an eager one (JUST_IDL_EAGER form: everything
// materialised and reified at install) on keys, order and descriptors of the global, every interface object, every
// prototype and a fresh instance, after EVERY kind of first touch. Plus: untouched means unmade, chain walks do not
// reify the prototypes they pass, teardown releases everything, and the startup cost of lazy vs eager.
// The interface set is DOM-14's generated BindingsTest (Generated/BindingsTest.generated.swift).

import XCTest
@testable import Just

final class IDLLazyGlobalTests: XCTestCase {

    // MARK: - Realms

    private final class Realm {
        let rt = JustRuntime()
        let ctx: JustContext
        var h: JustHeapPtr { rt.heap }
        var g: UnsafeMutablePointer<JustObject> { h.pointee.realm.pointee.global }
        init(eager: Bool) {
            ctx = rt.newContext()
            justFree(rt.heap, ctx.eval(source: "void Intl; void WebAssembly", filename: "t.js"))   // Count the fixture IDL table.
            justIDLInstall(rt.heap, justIDLTable_BindingsTest, eager: eager)
            btRegisterClasses(rt.heap)
        }
        deinit { rt.teardown() }
        func a(_ s: String) -> JustAtom { justAtom(h, s) }
        func js(_ src: String) -> String { show(ctx.eval(source: src, filename: "t.js")) }
        func show(_ v: JustValue) -> String {
            defer { justFree(h, v) }
            if v.isException {
                let e = justTakeException(h); defer { justFree(h, e) }
                guard e.isObj else { return "!" + (justToSwiftString(h, e) ?? "?") }
                let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
                return "!" + (justToSwiftString(h, m) ?? "?")
            }
            return describeValue(v)
        }
        /// Values as text: primitives, functions by their `name`, other objects by class + interface mark.
        func describeValue(_ v: JustValue) -> String {
            if v.isUndefined { return "undefined" }
            if v.isNull { return "null" }
            if v.isBool { return v.boolValue ? "true" : "false" }
            if v.isObj {
                let o = v.objPtr
                if justIsCallable(h, v) {
                    var d = JustPropDesc()
                    if justGetOwn(h, o, JA.name, &d) > 0 { defer { justFreePropDesc(h, &d) }; return "fn(" + describeValue(d.value) + ")" }
                    return "fn(?)"
                }
                let mark = o.pointee.b & justIDLMarkMask == justIDLProtoMark ? "proto\(UInt16(truncatingIfNeeded: o.pointee.b))" : "obj"
                return mark
            }
            if v.isString { return "'" + (justToSwiftString(h, v) ?? "?") + "'" }
            return justToSwiftString(h, v) ?? "?"
        }
        /// Own keys in order with their descriptors (materialises everything: ownKeys + getOwnProperty).
        func describe(_ o: UnsafeMutablePointer<JustObject>) -> [String] {
            var l = JustValueList(ptr: nil, count: 0, cap: 0)
            _ = justOwnKeys(h, o, [.strings, .symbols], &l)
            defer { justListFree(h, &l) }
            var out: [String] = []
            for i in 0..<l.count {
                let k = justToPropertyKey(h, l.ptr![i])
                var d = JustPropDesc()
                guard justGetOwn(h, o, k, &d) > 0 else { out.append("\(justAtomToSwiftString(h, k)):absent"); continue }
                defer { justFreePropDesc(h, &d) }
                let f = d.flags
                var s = justAtomToSwiftString(h, k) + ":" + (f & JP.configurable != 0 ? "C" : "-") + (f & JP.enumerable != 0 ? "E" : "-")
                if f & (JP.hasGet | JP.hasSet) != 0 {
                    s += " get=" + describeValue(d.getter) + " set=" + describeValue(d.setter)
                } else {
                    s += (f & JP.writable != 0 ? "W" : "-") + " " + describeValue(d.value)
                }
                out.append(s)
            }
            return out
        }
        /// The whole observable surface: global, then per interface its object, prototype and a fresh instance.
        func snapshot() -> [String] {
            var out = ["global:"] + describe(g)
            let c = justIDLCacheOrDie(h)
            for id in 0..<c.pointee.count {
                let row = justIDLInterfaceRow(c, id)
                let name = row.pointee.name.description
                let iv = justIDLInterfaceObject(h, id)
                out += ["\(name):"] + describe(iv.objPtr)
                if row.pointee.flags & (JustIDLFlags.namespace | JustIDLFlags.callbackInterface) != 0 { continue }
                let p = justIDLPrototype(h, id)
                out += ["\(name).prototype:"] + describe(p)
                let w = justIDLNewWrapper(h, id, payload: nil, cls: c.pointee.plainClass)
                out += ["new \(name):"] + describe(w.objPtr)
                justFree(h, w)
            }
            return out
        }
        /// Global keys straight from the shape (no materialisation): key, attributes, lazy-or-not.
        func shapeKeys() -> [String] {
            let s = g.pointee.shape
            return (0..<s.pointee.count).compactMap { i -> String? in
                let at = justShapeKeyAt(s, i)
                if at == 0 { return nil }
                return justAtomToSwiftString(h, at) + ":\(justShapePropFlags(s, i) & 7)"
            }
        }
        var lazyLeft: Int { justLazyEntryCount(g) }
        func protoPending(_ name: String) -> Bool {
            let c = justIDLCacheOrDie(h)
            let id = justIDLInterfaceID(h, name)
            let p = c.pointee.protos[id]
            return p.isObj && p.objPtr.pointee.flags & JustObjFlags.membersPending != 0
        }
        func protoMade(_ name: String) -> Bool { justIDLCacheOrDie(h).pointee.protos[justIDLInterfaceID(h, name)].isObj }
        func ctorMade(_ name: String) -> Bool { justIDLCacheOrDie(h).pointee.ctors[justIDLInterfaceID(h, name)].isObj }
    }

    private let names = ["Thing", "Widget", "OldWidget", "Gadget", "Bag", "Coll", "Pairs", "Tags", "Table", "Listener", "Util"]

    // MARK: - Untouched = unmade

    func testInstallReservesKeysInOrderAndMakesNothing() {
        let lazy = Realm(eager: false), eager = Realm(eager: true)
        XCTAssertEqual(lazy.shapeKeys(), eager.shapeKeys())          // same keys, same order, same attributes, untouched
        XCTAssertEqual(lazy.lazyLeft, names.count)
        XCTAssertEqual(eager.lazyLeft, 0)
        for n in ["Thing", "Widget", "Util"] { XCTAssertFalse(lazy.ctorMade(n)); XCTAssertFalse(lazy.protoMade(n)) }
        XCTAssertNotEqual(lazy.g.pointee.flags & JustObjFlags.membersPending, 0)
        XCTAssertEqual(eager.g.pointee.flags & JustObjFlags.membersPending, 0)
        XCTAssertLessThan(lazy.h.pointee.liveObjects, eager.h.pointee.liveObjects)
    }

    // MARK: - Lazy == eager after every first-touch kind

    /// One first touch, applied to both realms (mutations too), then the full surfaces must be identical.
    private func check(_ kind: String, file: StaticString = #filePath, line: UInt = #line,
                       expectLeft: Int? = nil, _ touch: (Realm) -> String) {
        let lazy = Realm(eager: false), eager = Realm(eager: true)
        let rl = touch(lazy), re = touch(eager)
        XCTAssertEqual(rl, re, "\(kind): result", file: file, line: line)
        if let n = expectLeft { XCTAssertEqual(lazy.lazyLeft, n, "\(kind): lazy entries left", file: file, line: line) }
        XCTAssertEqual(lazy.shapeKeys(), eager.shapeKeys(), "\(kind): global keys before materialisation", file: file, line: line)
        let sl = lazy.snapshot(), se = eager.snapshot()
        XCTAssertEqual(sl.count, se.count, "\(kind): surface size", file: file, line: line)
        for (x, y) in zip(sl, se) where x != y { XCTFail("\(kind): lazy \(x) != eager \(y)", file: file, line: line); break }
        XCTAssertEqual(lazy.lazyLeft, 0, file: file, line: line)
        XCTAssertEqual(lazy.g.pointee.flags & JustObjFlags.membersPending, 0, "\(kind): global back to plain", file: file, line: line)
    }

    func testMatrixGlobalReadIdentifier() {
        check("getVar", expectLeft: names.count - 1) { $0.js("Widget") }
    }
    func testMatrixGlobalReadMember() {
        check("getField", expectLeft: names.count - 1) { $0.js("this.Gadget") }
    }
    func testMatrixAliasAndIdentity() {
        check("alias") { r in
            let w = justGet(r.h, r.g, r.a("Widget")), o = justGet(r.h, r.g, r.a("OldWidget"))
            defer { justFree(r.h, w); justFree(r.h, o) }
            return "\(w.bits == o.bits) \(r.describeValue(o))"
        }
    }
    func testMatrixHas() {
        check("in", expectLeft: names.count - 1) { r in "\(justHas(r.h, r.g, r.a("Pairs")))" }
    }
    func testMatrixHasOwnProperty() {
        check("hasOwnProperty", expectLeft: names.count - 1) { r in "\(justHasOwn(r.h, r.g, r.a("Tags")))" }
    }
    func testMatrixGetOwnPropertyDescriptor() {
        check("getOwnPropertyDescriptor", expectLeft: names.count - 1) { r in
            var d = JustPropDesc()
            let f = justGetOwn(r.h, r.g, r.a("Util"), &d)
            defer { justFreePropDesc(r.h, &d) }
            return "\(f) \(d.flags & JP.cwe) \(r.describeValue(d.value))"
        }
    }
    func testMatrixGetOwnPropertyNames() {
        check("getOwnPropertyNames", expectLeft: 0) { r in
            var l = JustValueList(ptr: nil, count: 0, cap: 0)
            _ = justOwnKeys(r.h, r.g, [.strings], &l)
            defer { justListFree(r.h, &l) }
            return (0..<l.count).map { justToSwiftString(r.h, l.ptr![$0]) ?? "?" }.joined(separator: ",")
        }
    }
    func testMatrixObjectKeys() {
        check("Object.keys") { r in
            var l = JustValueList(ptr: nil, count: 0, cap: 0)
            _ = justOwnKeys(r.h, r.g, [.strings, .enumerableOnly], &l)
            defer { justListFree(r.h, &l) }
            return (0..<l.count).map { justToSwiftString(r.h, l.ptr![$0]) ?? "?" }.joined(separator: ",")
        }
    }
    func testMatrixForIn() {
        check("for-in") { $0.js("var n = 0; for (var k in this) n++; n") }
    }
    func testMatrixDefine() {
        check("define", expectLeft: names.count - 1) { r in
            var d = JustPropDesc(value: .undefined, getter: .undefined, setter: .undefined, flags: JP.hasWritable | JP.hasEnumerable | JP.enumerable)
            return "\(justDefine(r.h, r.g, r.a("Coll"), &d, flags: 0))"
        }
    }
    func testMatrixRedefineValue() {
        check("redefine") { r in "\(justDefineValue(r.h, r.g, r.a("Bag"), .int(7), flags: JP.cwe))" }
    }
    func testMatrixDelete() {
        check("delete") { r in "\(justDelete(r.h, r.g, r.a("Table"), flags: 0))" }
    }
    func testMatrixAssignIdentifier() {
        check("putVar", expectLeft: names.count - 1) { $0.js("Listener = 5; Listener") }
    }
    func testMatrixSetMember() {
        check("set") { r in "\(justSet(r.h, r.g, r.a("Thing"), .int(3), flags: JP.throwFlag))" }
    }
    func testMatrixConstructThenChainWalk() {
        check("chain walk") { r in r.js("var w = new Widget(1); var a = w.kind; var b = w.name; w.size") }
    }
    func testMatrixFreeze() {
        check("freeze") { r in "\(justSetIntegrity(r.h, r.g, .frozen))" }
    }
    func testMatrixEveryNameRead() {
        check("all reads") { r in self.names.map { r.js($0) }.joined(separator: " ") }
    }

    // MARK: - §9c rule 2: chain walks do not reify what they pass

    func testChainWalkReifiesOnlyTheHolder() {
        let r = Realm(eager: false)
        XCTAssertEqual(r.js("var w = new Widget(1); w.kind"), "'widget'")     // Thing member: walks Widget.prototype
        XCTAssertTrue(r.protoMade("Widget"))
        XCTAssertTrue(r.protoPending("Widget"), "Widget.prototype passed by the walk stays pending")
        XCTAssertFalse(r.protoPending("Thing"), "Thing.prototype holds `kind`: reified")
        XCTAssertEqual(r.js("w.size"), "3")                                      // own member: reifies Widget.prototype
        XCTAssertFalse(r.protoPending("Widget"))
    }

    func testChainWalkMissDoesNotReify() {
        let r = Realm(eager: false)
        XCTAssertEqual(r.js("var w = new Widget(1); w.nothingHere"), "undefined")
        XCTAssertTrue(r.protoPending("Widget"))
        XCTAssertTrue(r.protoPending("Thing"))
        XCTAssertEqual(r.js("w.nothingHere = 1; w.nothingHere"), "1")              // add on the receiver only
        XCTAssertTrue(r.protoPending("Widget"))
    }

    func testOwnObservationReifiesAll() {
        let r = Realm(eager: false)
        let w = r.js("var w = new Widget(1); 0")
        XCTAssertEqual(w, "0")
        let p = justIDLPrototype(r.h, justIDLInterfaceID(r.h, "Thing"))
        XCTAssertEqual(justHasOwn(r.h, p, r.a("notAMember")), 0)                 // own lookup: reifies anyway
        XCTAssertFalse(r.protoPending("Thing"))
    }

    func testPendingPrototypeAddKeepsMemberOrder() {
        // A write of a new key on a pending prototype must reify first, so the member order stays Safari's.
        let lazy = Realm(eager: false), eager = Realm(eager: true)
        for r in [lazy, eager] { XCTAssertEqual(r.js("Thing.prototype.extra = 1; 0"), "0") }
        let id = justIDLInterfaceID(lazy.h, "Thing")
        XCTAssertEqual(lazy.describe(justIDLPrototype(lazy.h, id)), eager.describe(justIDLPrototype(eager.h, id)))
    }

    func testGlobalICAfterMaterialisation() {
        let r = Realm(eager: false)
        XCTAssertEqual(r.js("function f() { return Gadget; } var a = f(); var b = f(); a === b && b === this.Gadget"), "true")
        XCTAssertEqual(r.js("var n = 0; for (var i = 0; i < 100; i++) { if (Gadget === a) n++; } n"), "100")
    }

    func testCrossRealmTouchMaterialisesInTheGlobalsRealm() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let h = rt.heap
        let main = h.pointee.realm
        let b = justRealmCreate(h)
        justEnterRealm(h, b)
        justIDLInstall(h, justIDLTable_BindingsTest, eager: false)
        justEnterRealm(h, main)                                   // touched from the other realm
        let v = justGet(h, b.pointee.global, justAtom(h, "Gadget"))
        XCTAssertTrue(v.isObj)
        XCTAssertEqual(v.objPtr.pointee.realm, b.pointee.index)
        XCTAssertNil(main.pointee.idl)
        let c = b.pointee.idl!.assumingMemoryBound(to: JustIDLRealmCache.self)
        XCTAssertEqual(c.pointee.ctors[justIDLInterfaceIDIn(c, "Gadget")].bits, v.bits)
        justFree(h, v)
        justRealmDestroy(h, b)
    }

    // MARK: - Teardown

    func testRealmDestroyReleasesTheSurface() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let h = rt.heap
        func cycle(_ idl: Bool) -> Int {
            let before = h.pointee.liveObjects
            let main = h.pointee.realm
            let r = justRealmCreate(h)
            justEnterRealm(h, r)
            if idl {
                justIDLInstall(h, justIDLTable_BindingsTest, eager: false)
                for n in names { justFree(h, justGet(h, r.pointee.global, justAtom(h, n))) }
                justIDLReifyAll(h)
            }
            justEnterRealm(h, main)
            justRealmDestroy(h, r)
            _ = rt.collectGarbage()
            return h.pointee.liveObjects - before
        }
        let base = cycle(false)
        XCTAssertEqual(cycle(true), base, "an IDL realm leaves nothing behind once destroyed")
    }

    /// Runtime teardown runs justIDLDetachAll: the per-realm cache (row copies, value tables, lazy state, member sets)
    /// is freed. Measured as malloc growth per create/install/teardown cycle against a plain runtime.
    /// (Touched surfaces still show the GENERIC teardown leak of live accessor cells and heap strings held in slots,
    /// which justHeapDestroy frees with the raw records: 32 B per accessor cell, 64 B per string, any runtime. That is
    /// printed, not asserted: it is CORE-11's, see the DOM-15 report.)
    func testRuntimeTeardownLeavesNoPayloadsOrMemory() {
        let payloads = justPayloadLive
        func growth(_ f: () -> Void) -> Int {
            f()
            var st0 = malloc_statistics_t(); malloc_zone_statistics(nil, &st0)
            for _ in 0..<30 { f() }
            var st1 = malloc_statistics_t(); malloc_zone_statistics(nil, &st1)
            return (Int(st1.size_in_use) - Int(st0.size_in_use)) / 30
        }
        let plain = growth { let rt = JustRuntime(); rt.teardown() }
        let installed = growth { let rt = JustRuntime(); justIDLInstall(rt.heap, justIDLTable_BindingsTest, eager: false); rt.teardown() }
        let walked = growth {
            let rt = JustRuntime(); justIDLInstall(rt.heap, justIDLTable_BindingsTest, eager: false)
            let h = rt.heap, id = justIDLInterfaceID(h, "Widget")
            _ = justIDLPendingMayHave(h, justIDLPrototype(h, id), justAtom(h, "kind"))   // a member set built, never reified
            rt.teardown()
        }
        let touched = growth {
            let r = Realm(eager: false)
            _ = r.js("var w = new Widget(1); w.kind; w.size; for (var k in this) {}")
        }
        print("DOM-15 teardown: malloc growth per runtime: plain \(plain) B, lazy install \(installed) B, + member set \(walked) B, touched surface \(touched) B (generic slot-value leak)")
        XCTAssertEqual(justPayloadLive, payloads)
        // Exact on the dev Mac. On a CI runner the allocator's per-cycle growth jitters by hundreds of bytes even for
        // the plain runtime (+253 / -481 / +725 seen), so there the payload count above is the gate and this prints.
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertEqual(installed, plain, "the IDL cache / lazy state leaks")
            XCTAssertEqual(walked, plain, "member sets leak")
        }
    }

    // MARK: - Startup cost (lazy vs eager)

    func testStartupCostLazyVsEager() {
        func measure(_ eager: Bool) -> (objects: Int, bytes: Int, shapeKeys: Int, micros: Double) {
            let n = 40
            var t: UInt64 = 0
            var objs = 0, bytes = 0, keys = 0
            for _ in 0..<n {
                let rt = JustRuntime()
                let h = rt.heap
                let o0 = h.pointee.liveObjects, b0 = justMemoryUsed(h), k0 = justShapeStats(h).keyCapacity
                let s = DispatchTime.now().uptimeNanoseconds
                justIDLInstall(h, justIDLTable_BindingsTest, eager: eager)
                t += DispatchTime.now().uptimeNanoseconds - s
                objs = h.pointee.liveObjects - o0; bytes = justMemoryUsed(h) - b0; keys = justShapeStats(h).keyCapacity - k0
                rt.teardown()
            }
            return (objs, bytes, keys, Double(t) / Double(n) / 1000)
        }
        _ = measure(false); _ = measure(true)                  // warm (atoms are immortal per heap; code paths)
        let l = measure(false), e = measure(true)
        print("DOM-15 startup (BindingsTest, \(justIDLTable_BindingsTest.interfaces.count) interfaces): lazy \(l.objects) objects, \(l.bytes) B, \(l.shapeKeys) shape key slots, \(String(format: "%.1f", l.micros)) us; eager \(e.objects) objects, \(e.bytes) B, \(e.shapeKeys) shape key slots, \(String(format: "%.1f", e.micros)) us")
        XCTAssertEqual(l.objects, 0, "a lazy install makes no object")
        XCTAssertLessThan(l.bytes, e.bytes)
        XCTAssertLessThan(l.micros, e.micros)
    }
}

private func justIDLInterfaceIDIn(_ c: UnsafeMutablePointer<JustIDLRealmCache>, _ name: String) -> Int {
    for i in 0..<c.pointee.count where c.pointee.rows[i].name.description == name { return i }
    return -1
}
