// ElementsTests — CORE-16: element storage (dense, holes, length, kinds), dictionary elements, integrity, mapped
// arguments, the push/pop/splice kernels, a randomized differential against a plain model, and Swift-level microbenchmarks.

import XCTest
@testable import Just

final class ElementsTests: XCTestCase {
    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }
    private struct Base { var live: Int; var bytes: Int }
    private func base(_ h: JustHeapPtr) -> Base { Base(live: h.pointee.liveObjects, bytes: h.pointee.bytes) }
    private func assertBack(_ h: JustHeapPtr, _ b: Base, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(h.pointee.liveObjects, b.live, "\(what): objects", file: file, line: line)
        XCTAssertEqual(h.pointee.bytes, b.bytes, "\(what): bytes", file: file, line: line)
    }
    private func arr(_ h: JustHeapPtr, _ cap: Int = 0) -> UnsafeMutablePointer<JustObject> { justNewArray(h, capacity: cap).objPtr }
    private func get(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue { justGetIndex(h, o, i) }
    private func msg(_ h: JustHeapPtr) -> String {
        let e = justTakeException(h)
        guard e.isObj else { return "<no exception>" }
        let m = justGet(h, e.objPtr, JA.message)
        defer { justFree(h, m); justFree(h, e) }
        return m.isString ? justStringCellToSwift(m.strPtr) : "<no message>"
    }
    private func desc(_ flags: UInt32, value: JustValue = .undefined, getter: JustValue = .undefined, setter: JustValue = .undefined) -> JustPropDesc {
        JustPropDesc(value: value, getter: getter, setter: setter, flags: flags)
    }
    private let hv = JP.hasValue, hw = JP.hasWritable, he = JP.hasEnumerable, hc = JP.hasConfigurable

    // MARK: basics

    func testPushGrowsGeometricallyAndFreesBack() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            var caps = Set<Int>()
            for i in 0..<1000 {
                XCTAssertEqual(justArrayPush(h, o, .int(Int32(i))), Int64(i + 1))
                caps.insert(justElemCap(o))
            }
            XCTAssertEqual(o.pointee.u32, 1000)
            XCTAssertEqual(justElemCount(o), 1000)
            XCTAssertLessThanOrEqual(caps.count, 12, "geometric growth: few distinct capacities \(caps.sorted())")
            XCTAssertEqual(justElemKind(o), JustElemKind.ints)
            for i in [0, 1, 499, 999] { XCTAssertEqual(justElemFastGet(o, UInt32(i)), .int(Int32(i))) }
            XCTAssertTrue(justElemFastGet(o, 1000).isUninitialized)
            justFree(h, .obj(o))
            assertBack(h, b, "push/free")
        }
    }

    func testKindLattice() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            _ = justArrayPush(h, o, .int(1)); XCTAssertEqual(justElemKind(o), JustElemKind.ints)
            _ = justArrayPush(h, o, .double(1.5)); XCTAssertEqual(justElemKind(o), JustElemKind.numbers)
            _ = justArrayPush(h, o, .int(2)); XCTAssertEqual(justElemKind(o), JustElemKind.numbers)
            let s = justNewString(h, "boom")
            _ = justArrayPush(h, o, s); XCTAssertEqual(justElemKind(o), JustElemKind.values)
            _ = justArrayPush(h, o, .int(3)); XCTAssertEqual(justElemKind(o), JustElemKind.values)
            // elements still read back, strings freed with the array
            XCTAssertTrue(justElemFastGet(o, 3).isString)
            justFree(h, .obj(o))
            assertBack(h, b, "kinds")
            // an overwrite that breaks the promise raises the kind
            let p = arr(h); _ = justArrayPush(h, p, .int(1))
            XCTAssertTrue(justElemFastSet(h, p, 0, .double(2.5)))
            XCTAssertEqual(justElemKind(p), JustElemKind.numbers)
            XCTAssertTrue(justElemFastSet(h, p, 0, justNewString(h, "x")))
            XCTAssertEqual(justElemKind(p), JustElemKind.values)
            XCTAssertFalse(justElemFastSet(h, p, 1, .int(0)), "past the end is the slow path")
            justFree(h, .obj(p))
        }
    }

    func testNewArrayFromConsumeAndDup() {
        withHeap { h in
            let b = base(h)
            let s = justNewString(h, "abc")
            var vals: [JustValue] = [.int(1), s, .double(2.5), .uninitialized]
            justDup(s)                                      // keep one reference for the test
            let a1 = vals.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, 4, consume: false) }.objPtr
            XCTAssertEqual(s.cellRC.pointee, 3, "dup'd: caller's + test's + array's")
            XCTAssertEqual(a1.pointee.u32, 4)
            XCTAssertEqual(justElemKind(a1), JustElemKind.values)
            XCTAssertFalse(justElemHasOwn(a1, 3), "hole")
            XCTAssertTrue(justElemHasOwn(a1, 1))
            justFree(h, .obj(a1))
            let a2 = vals.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, 4, consume: true) }.objPtr
            XCTAssertEqual(s.cellRC.pointee, 2)
            justFree(h, .obj(a2))
            XCTAssertEqual(s.cellRC.pointee, 1)
            justFree(h, s)
            vals.removeAll()
            assertBack(h, b, "from")
            // numeric-only input keeps a numeric kind
            var ns: [JustValue] = [.int(1), .int(2), .int(3)]
            let a3 = ns.withUnsafeMutableBufferPointer { justNewArrayFrom(h, $0.baseAddress!, 3, consume: true) }.objPtr
            XCTAssertEqual(justElemKind(a3), JustElemKind.ints)
            justFree(h, .obj(a3))
        }
    }

    func testCapacityRoundsToSizeClasses() {
        for need in 1...200 {
            let cap = justElemRoundCap(need, hdr: 0)
            XCTAssertGreaterThanOrEqual(cap, need)
            if cap * 8 <= 512 { XCTAssertEqual(justSizeClassSize(justSizeClass(cap * 8)), cap * 8, "need \(need) cap \(cap) wastes nothing") }
        }
        for need in 1...100 {
            let cap = justElemRoundCap(need, hdr: 1)
            XCTAssertGreaterThanOrEqual(cap, need)
            if (cap + 1) * 8 <= 512 { XCTAssertEqual(justSizeClassSize(justSizeClass((cap + 1) * 8)), (cap + 1) * 8) }
        }
    }

    // MARK: holes, gaps, dictionary

    func testHolesAndGapFill() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            XCTAssertEqual(justElemSetOwn(h, o, 0, .int(1)), 1)
            XCTAssertEqual(justElemSetOwn(h, o, 5, .int(6)), 1)          // gap of 4 holes
            XCTAssertEqual(o.pointee.u32, 6)
            XCTAssertFalse(justElemIsDict(o))
            XCTAssertFalse(justElemHasOwn(o, 3)); XCTAssertTrue(justElemHasOwn(o, 5))
            XCTAssertEqual(justElemKind(o), JustElemKind.values, "holes force the values kind")
            XCTAssertTrue(get(h, o, 3).isUndefined)
            var keys = JustValueList(ptr: nil, count: 0, cap: 0)
            XCTAssertTrue(justElemOwnKeys(h, o, [.strings], &keys))
            XCTAssertEqual(keys.count, 2)
            justListFree(h, &keys)
            // deleting the last element trims trailing holes from the dense prefix; length stays
            XCTAssertEqual(justElemDelete(h, o, 5), 1)
            XCTAssertEqual(justElemCount(o), 1); XCTAssertEqual(o.pointee.u32, 6)
            justFree(h, .obj(o))
            assertBack(h, b, "holes")
        }
    }

    func testSparseWriteGoesToDictionaryAndStaysSmall() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            XCTAssertEqual(justElemSetOwn(h, o, 1_000_000_000, .int(1)), 1)
            XCTAssertTrue(justElemIsDict(o))
            XCTAssertEqual(o.pointee.u32, 1_000_000_001)
            XCTAssertLessThan(h.pointee.bytes - b.bytes, 4096, "no giant allocation")
            XCTAssertEqual(get(h, o, 1_000_000_000), .int(1))
            XCTAssertTrue(get(h, o, 5).isUndefined)
            XCTAssertEqual(justElemSetOwn(h, o, 7, .int(7)), 1)
            XCTAssertEqual(justElemSetOwn(h, o, 3_000_000_000, .int(3)), 1, "indices above 2^31")
            XCTAssertEqual(o.pointee.u32, 3_000_000_001)
            var keys = JustValueList(ptr: nil, count: 0, cap: 0)
            XCTAssertTrue(justElemOwnKeys(h, o, [.strings], &keys))
            XCTAssertEqual(keys.count, 3)
            XCTAssertEqual((0..<3).map { justStringCellToSwift(keys.ptr![$0].strPtr) }, ["7", "1000000000", "3000000000"])
            justListFree(h, &keys)
            // setting length below drops entries, above keeps everything
            XCTAssertEqual(justArraySetLength(h, o, 8), 1)
            XCTAssertFalse(justElemHasOwn(o, 1_000_000_000)); XCTAssertTrue(justElemHasOwn(o, 7))
            justFree(h, .obj(o))
            assertBack(h, b, "sparse")
        }
    }

    func testNewArrayLengthThenFillFromTheEndStaysDense() {
        withHeap { h in
            let o = arr(h)
            XCTAssertEqual(justArraySetLength(h, o, 50_000), 1)
            XCTAssertEqual(o.pointee.u32, 50_000)
            XCTAssertEqual(justElemCount(o), 0)
            XCTAssertEqual(justElemSetOwn(h, o, 49_999, .int(1)), 1)
            XCTAssertFalse(justElemIsDict(o), "new Array(n) filled from the end stays dense")
            XCTAssertEqual(justElemSetOwn(h, o, 10, .int(2)), 1)
            XCTAssertEqual(justElemCount(o), 50_000)
            justFree(h, .obj(o))
        }
    }

    // MARK: length

    func testSetLengthTruncatesAndFrees() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            for i in 0..<100 { _ = justArrayPush(h, o, justNewString(h, "s\(i)")) }
            XCTAssertEqual(justArraySetLength(h, o, 10), 1)
            XCTAssertEqual(o.pointee.u32, 10); XCTAssertEqual(justElemCount(o), 10)
            XCTAssertLessThan(justElemCap(o), 100, "block shrank")
            XCTAssertEqual(justArraySetLength(h, o, 0), 1)
            XCTAssertEqual(justElemCap(o), 0); XCTAssertNil(justElemPtr(o))
            XCTAssertEqual(justElemKind(o), JustElemKind.ints, "emptied: back to the most specific kind")
            justFree(h, .obj(o))
            assertBack(h, b, "truncate")
        }
    }

    func testLengthReadOnlyAndPushErrors() {
        withHeap { h in
            let o = arr(h)
            _ = justArrayPush(h, o, .int(1))
            XCTAssertEqual(justArraySetLength(h, o, 1, makeReadOnly: true), 1)
            XCTAssertTrue(justElemLengthReadOnly(o))
            XCTAssertEqual(justArrayPush(h, o, .int(2)), -1)
            XCTAssertEqual(msg(h), "Attempted to assign to readonly property.")
            XCTAssertEqual(justArraySetLength(h, o, 0), 0)
            XCTAssertEqual(justArraySetLength(h, o, 0, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Array length is not writable")
            XCTAssertEqual(justArraySetLength(h, o, 1), 1, "same length is fine")
            XCTAssertEqual(justArraySetLength(h, o, 1, makeWritable: true), 0)
            XCTAssertEqual(justElemSetOwn(h, o, 1, .int(2), flags: 0), 0, "add past a read-only length")
            XCTAssertEqual(justElemSetOwn(h, o, 0, .int(9), flags: 0), 1, "existing element still writable")
            justFree(h, .obj(o))
            // max length overflow
            let p = arr(h)
            XCTAssertEqual(justArraySetLength(h, p, UInt32.max), 1)
            XCTAssertEqual(justArrayPush(h, p, .int(1)), -1)
            XCTAssertEqual(msg(h), "Length exceeded the maximum array length")
            justFree(h, .obj(p))
            // non-extensible
            let q = arr(h)
            q.pointee.shape = justShapeNonExtensibleForTest(h, q)
            XCTAssertEqual(justArrayPush(h, q, .int(1)), -1)
            XCTAssertEqual(msg(h), "Attempted to assign to readonly property.")
            justFree(h, .obj(q))
        }
    }
    /// A non-extensible shape for a test array (no CORE-07 yet): a fresh root with the flag set.
    private func justShapeNonExtensibleForTest(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustShape> {
        let s = justNewShape(h, proto: o.pointee.shape.pointee.proto, parent: nil, atom: JA.null)
        s.pointee.flags |= JustShapeFlags.nonExtensible
        s.pointee.rc = justImmortalRC
        return s
    }

    // MARK: define / attributes / accessors

    func testDefineAccessorAndAttributes() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            _ = justArrayPush(h, o, .int(1)); _ = justArrayPush(h, o, .int(2))
            // non-default attribute on an existing element -> dictionary
            var d = desc(hw | JP.hasConfigurable | he, value: .undefined)
            XCTAssertEqual(justElemDefine(h, o, 0, &d, flags: 0), 1)       // writable:false configurable:false enumerable:false
            XCTAssertTrue(justElemIsDict(o))
            var out = JustPropDesc()
            XCTAssertEqual(justElemGetOwn(h, o, 0, &out), 1)
            XCTAssertEqual(out.flags & JP.cwe, 0); XCTAssertEqual(out.value, .int(1))
            // redefinition rules of a non-configurable, non-writable property
            var d2 = desc(hv, value: .int(5))
            XCTAssertEqual(justElemDefine(h, o, 0, &d2, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Attempting to change value of a readonly property.")
            var d3 = desc(hc | JP.configurable)
            XCTAssertEqual(justElemDefine(h, o, 0, &d3, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Attempting to change configurable attribute of unconfigurable property.")
            var d4 = desc(he | JP.enumerable)
            XCTAssertEqual(justElemDefine(h, o, 0, &d4, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Attempting to change enumerable attribute of unconfigurable property.")
            var d5 = desc(hv, value: .int(1))
            XCTAssertEqual(justElemDefine(h, o, 0, &d5, flags: 0), 1, "same value is allowed")
            // delete of a non-configurable
            XCTAssertEqual(justElemDelete(h, o, 0), 0)
            XCTAssertEqual(justElemDelete(h, o, 0, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Unable to delete property.")
            // assigning a non-writable element
            XCTAssertEqual(justElemSetOwn(h, o, 0, .int(9), flags: 0), 0)
            XCTAssertEqual(justElemSetOwn(h, o, 0, .int(9)), -1)
            XCTAssertEqual(msg(h), "Attempted to assign to readonly property.")
            // accessor (getters stay unevaluated objects: only the descriptor plumbing is checked here)
            let g = justNewObject(h, proto: nil)
            var da = desc(JP.hasGet | JP.hasSet | hc | JP.configurable, getter: .obj(g))
            XCTAssertEqual(justElemDefine(h, o, 7, &da, flags: 0), 1)
            XCTAssertEqual(o.pointee.u32, 8)
            XCTAssertEqual(g.pointee.rc, 2)
            var out2 = JustPropDesc()
            XCTAssertEqual(justElemGetOwn(h, o, 7, &out2), 1)
            XCTAssertTrue(out2.flags & JP.hasGet != 0 && out2.getter == .obj(g) && out2.setter.isUndefined)
            XCTAssertEqual(g.pointee.rc, 3)
            justFree(h, out2.getter)
            // data -> accessor on a configurable element
            var da2 = desc(JP.hasGet, getter: .obj(g))
            XCTAssertEqual(justElemDefine(h, o, 1, &da2, flags: 0), 1)
            XCTAssertEqual(g.pointee.rc, 3)
            // accessor getter change on non-configurable accessor 
            var da3 = desc(JP.hasGet | hc, getter: .undefined)
            XCTAssertEqual(justElemDefine(h, o, 1, &da3, flags: 0), 1, "configurable accessor can change")
            justFree(h, .obj(g))
            justFree(h, .obj(o))
            assertBack(h, b, "define")
        }
    }

    func testDefineAbsentAndNonExtensible() {
        withHeap { h in
            let o = arr(h)
            var dd = desc(hv | hw | he | hc | JP.cwe, value: .int(4))
            XCTAssertEqual(justElemDefine(h, o, 0, &dd, flags: 0), 1)
            XCTAssertFalse(justElemIsDict(o), "all-default data define stays dense")
            XCTAssertEqual(justElemDefine(h, o, 1, &dd, flags: 0), 1)
            XCTAssertEqual(justElemCount(o), 2)
            var ro = desc(JP.hasValue | JP.hasWritable)
            XCTAssertEqual(justElemDefine(h, o, 3, &ro, flags: 0), 1)       // non-default: dictionary, length 4
            XCTAssertTrue(justElemIsDict(o)); XCTAssertEqual(o.pointee.u32, 4)
            XCTAssertEqual(justArraySetLength(h, o, 4, makeReadOnly: true), 1)
            XCTAssertEqual(justElemDefine(h, o, 9, &dd, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Attempting to define numeric property on array with non-writable length property.")
            justFree(h, .obj(o))
            let q = arr(h)
            q.pointee.shape = justShapeNonExtensibleForTest(h, q)
            XCTAssertEqual(justElemDefine(h, q, 0, &dd, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Attempting to define property on object that is not extensible.")
            justFree(h, .obj(q))
        }
    }

    func testLengthStopsAtNonConfigurableElement() {
        withHeap { h in
            let o = arr(h)
            for i in 0..<5 { _ = justArrayPush(h, o, .int(Int32(i))) }
            var d = desc(hc)                                                 // configurable:false on index 2
            XCTAssertEqual(justElemDefine(h, o, 2, &d, flags: 0), 1)
            XCTAssertEqual(justArraySetLength(h, o, 0), 0)
            XCTAssertEqual(o.pointee.u32, 3, "stopped at the non-configurable index + 1")
            XCTAssertTrue(justElemHasOwn(o, 2)); XCTAssertFalse(justElemHasOwn(o, 3))
            XCTAssertEqual(justArraySetLength(h, o, 0, flags: JP.throwFlag), -1)
            XCTAssertEqual(msg(h), "Unable to delete property.")
            justFree(h, .obj(o))
        }
    }

    // MARK: integrity

    func testFreezeSealAndTest() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            for i in 0..<4 { _ = justArrayPush(h, o, .int(Int32(i))) }
            XCTAssertFalse(justElemTestIntegrity(o, frozen: false))
            justElemSetIntegrity(h, o, frozen: false)
            XCTAssertTrue(justElemIsDict(o))
            XCTAssertTrue(justElemTestIntegrity(o, frozen: false))
            XCTAssertFalse(justElemTestIntegrity(o, frozen: true), "sealed is not frozen")
            XCTAssertEqual(justElemSetOwn(h, o, 0, .int(7), flags: 0), 1, "sealed elements stay writable")
            XCTAssertEqual(justElemDelete(h, o, 0), 0)
            justElemSetIntegrity(h, o, frozen: true)
            XCTAssertTrue(justElemTestIntegrity(o, frozen: true))
            XCTAssertEqual(justElemSetOwn(h, o, 0, .int(8), flags: 0), 0)
            XCTAssertTrue(justElemLengthReadOnly(o))
            justFree(h, .obj(o))
            // an empty array freezes without dictionary storage but with a read-only length
            let e = arr(h)
            justElemSetIntegrity(h, e, frozen: true)
            XCTAssertTrue(justElemTestIntegrity(e, frozen: true)); XCTAssertTrue(justElemLengthReadOnly(e))
            justFree(h, .obj(e))
            assertBack(h, b, "integrity")
        }
    }

    // MARK: kernels

    func testPopAndReplaceRange() {
        withHeap { h in
            let b = base(h)
            let o = arr(h)
            for i in 0..<6 { _ = justArrayPush(h, o, .int(Int32(i))) }
            XCTAssertTrue(justArrayIsFast(o))
            XCTAssertEqual(justArrayPopFast(h, o), .int(5))
            // shift
            var rem = JustValue.undefined
            XCTAssertTrue(justArrayReplaceRangeFast(h, o, start: 0, delCount: 1, removed: &rem, ins: nil, insCount: 0))
            XCTAssertEqual(rem, .int(0)); XCTAssertEqual(o.pointee.u32, 4)
            XCTAssertEqual(justElemFastGet(o, 0), .int(1))
            // unshift two
            var ins: [JustValue] = [.int(-2), .int(-1)]
            XCTAssertTrue(ins.withUnsafeBufferPointer { justArrayReplaceRangeFast(h, o, start: 0, delCount: 0, removed: nil, ins: $0.baseAddress, insCount: 2) })
            XCTAssertEqual((0..<6).map { justElemFastGet(o, UInt32($0)).int32 }, [-2, -1, 1, 2, 3, 4])
            // splice(1, 3, "a")
            let s = justNewString(h, "a")
            var rm: [JustValue] = [.undefined, .undefined, .undefined]
            var one = [s]
            XCTAssertTrue(rm.withUnsafeMutableBufferPointer { r in one.withUnsafeBufferPointer { justArrayReplaceRangeFast(h, o, start: 1, delCount: 3, removed: r.baseAddress, ins: $0.baseAddress, insCount: 1) } })
            XCTAssertEqual(rm.map { $0.int32 }, [-1, 1, 2])
            XCTAssertEqual(o.pointee.u32, 4)
            XCTAssertEqual(justElemKind(o), JustElemKind.values)
            XCTAssertTrue(justElemFastGet(o, 1).isString)
            // grow past capacity through insertion
            var many = [JustValue](repeating: .int(0), count: 500)
            XCTAssertTrue(many.withUnsafeBufferPointer { justArrayReplaceRangeFast(h, o, start: 2, delCount: 0, removed: nil, ins: $0.baseAddress, insCount: 500) })
            XCTAssertEqual(o.pointee.u32, 504)
            XCTAssertEqual(justElemFastGet(o, 502), .int(3))
            XCTAssertTrue(justArrayIsFast(o))
            justFree(h, .obj(o))
            assertBack(h, b, "kernels")
            // pop of empty / hole
            let e = arr(h)
            XCTAssertTrue(justArrayPopFast(h, e).isUndefined)
            justFree(h, .obj(e))
        }
    }

    func testIsFastRefusals() {
        withHeap { h in
            let o = arr(h)
            _ = justArrayPush(h, o, .int(1))
            XCTAssertTrue(justArrayIsFast(o))
            XCTAssertEqual(justArraySetLength(h, o, 5), 1)
            XCTAssertFalse(justArrayIsFast(o), "trailing holes")
            XCTAssertEqual(justArraySetLength(h, o, 1), 1)
            XCTAssertTrue(justArrayIsFast(o))
            justElemConvertToDictionary(h, o)
            XCTAssertFalse(justArrayIsFast(o))
            XCTAssertEqual(justArrayPush(h, o, .int(2)), 2, "push still works in dictionary mode")
            XCTAssertEqual(get(h, o, 1), .int(2))
            justFree(h, .obj(o))
        }
    }

    // MARK: arguments

    func testArgumentsObjectsAreIndependentOfLength() {
        withHeap { h in
            let b = base(h)
            var argv: [JustValue] = [.int(1), justNewString(h, "a string that is not in a shared table")]
            let a = argv.withUnsafeBufferPointer { justNewArguments(h, $0.baseAddress, 2) }.objPtr
            XCTAssertEqual(a.pointee.classID, JustClass.arguments.rawValue)
            XCTAssertEqual(argv[1].cellRC.pointee, 2)
            XCTAssertEqual(justElemFastSet(h, a, 0, .int(9)), true)
            XCTAssertEqual(get(h, a, 0), .int(9))
            XCTAssertEqual(justElemSetOwn(h, a, 5, .int(5)), 1)
            XCTAssertEqual(a.pointee.u32, 6, "bound moves; `length` is an ordinary property (BLT) and is untouched")
            justFree(h, .obj(a))
            justFree(h, argv[0]); justFree(h, argv[1]); argv.removeAll()
            assertBack(h, b, "arguments")
        }
    }

    func testMappedArguments() {
        withHeap { h in
            let b = base(h)
            var cells: [JustValue] = [.int(10), .int(20)]       // the two "parameters"
            cells.withUnsafeMutableBufferPointer { cb in
                let r0 = justNewVarRef(h, 0, cb.baseAddress!)
                let r1 = justNewVarRef(h, 1, cb.baseAddress! + 1)
                var refs: [UnsafeMutablePointer<JustVarRef>?] = [r0, r1]
                var argv: [JustValue] = [.int(10), .int(20), .int(30)]
                let a = refs.withUnsafeBufferPointer { rp in
                    argv.withUnsafeBufferPointer { justNewMappedArguments(h, $0.baseAddress, 3, rp.baseAddress, nMapped: 2) }
                }.objPtr
                XCTAssertEqual(r0.pointee.rc, 2)
                // reads see the variable
                cb[0] = .int(11)
                XCTAssertEqual(get(h, a, 0), .int(11))
                XCTAssertEqual(get(h, a, 2), .int(30))
                // writes go to the variable
                XCTAssertEqual(justElemSetOwn(h, a, 1, .int(21)), 1)
                XCTAssertEqual(cb[1], .int(21))
                // delete cuts the mapping
                XCTAssertEqual(justElemDelete(h, a, 0), 1)
                cb[0] = .int(99)
                XCTAssertTrue(get(h, a, 0).isUndefined)
                XCTAssertEqual(r0.pointee.rc, 1)
                // defineProperty writable:false syncs then unmaps
                var d = desc(hw)
                XCTAssertEqual(justElemDefine(h, a, 1, &d, flags: 0), 1)
                cb[1] = .int(55)
                XCTAssertEqual(get(h, a, 1), .int(21), "frozen at the value it had")
                XCTAssertEqual(r1.pointee.rc, 1)
                justFree(h, .obj(a))
                justReleaseVarRef(h, r0); justReleaseVarRef(h, r1)
                refs.removeAll(); argv.removeAll()
            }
            assertBack(h, b, "mapped")
        }
    }

    func testMappedArgumentsFreeReleasesRefsAndSurvivesGrowthAndDict() {
        withHeap { h in
            let b = base(h)
            var cell = JustValue.int(1)
            withUnsafeMutablePointer(to: &cell) { cp in
                let r = justNewVarRef(h, 0, cp)
                var refs: [UnsafeMutablePointer<JustVarRef>?] = [r]
                var argv: [JustValue] = [.int(1)]
                let a = refs.withUnsafeBufferPointer { rp in argv.withUnsafeBufferPointer { justNewMappedArguments(h, $0.baseAddress, 1, rp.baseAddress, nMapped: 1) } }.objPtr
                for i in 1..<40 { XCTAssertEqual(justElemSetOwn(h, a, UInt32(i), .int(Int32(i))), 1) }   // growth keeps the header word
                cp.pointee = .int(2)
                XCTAssertEqual(get(h, a, 0), .int(2))
                justElemConvertToDictionary(h, a)                                                          // table moves to the dict
                cp.pointee = .int(3)
                XCTAssertEqual(get(h, a, 0), .int(3))
                XCTAssertEqual(r.pointee.rc, 2)
                justFree(h, .obj(a))
                XCTAssertEqual(r.pointee.rc, 1)
                justReleaseVarRef(h, r)
                refs.removeAll(); argv.removeAll()
            }
            assertBack(h, b, "mapped growth")
        }
    }

    func testMappedWithNoMappedParamsAndEmpty() {
        withHeap { h in
            let b = base(h)
            let a = justNewMappedArguments(h, nil, 0, nil, nMapped: 0).objPtr
            XCTAssertEqual(justElemSetOwn(h, a, 0, .int(1)), 1)
            XCTAssertEqual(get(h, a, 0), .int(1))
            justFree(h, .obj(a))
            assertBack(h, b, "empty mapped")
        }
    }

    // MARK: classes (finalize/trace rows)

    func testClassRowsAndTrace() {
        withHeap { h in
            for c in [JustClass.array, .arguments, .mappedArguments] {
                let r = justClassInfo(h, c.rawValue).pointee
                XCTAssertNotNil(r.finalize, "\(c)"); XCTAssertNotNil(r.trace, "\(c)")
            }
            let o = arr(h)
            let s = justNewString(h, "t")
            _ = justArrayPush(h, o, s)
            _ = justArrayPush(h, o, .int(1))
            _ = justElemSetOwn(h, o, 9_999_999, justNewString(h, "u"))            // dictionary
            var seen = 0
            let visit: JustVisitFn = { ctx, _ in ctx.assumingMemoryBound(to: Int.self).pointee += 1 }
            withUnsafeMutablePointer(to: &seen) { p in
                justClassInfo(h, JustClass.array.rawValue).pointee.trace!(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), visit, UnsafeMutableRawPointer(p))
            }
            XCTAssertEqual(seen, 2, "both strings (dictionary traced)")
            justFree(h, .obj(o))
            let p = arr(h)
            _ = justArrayPush(h, p, justNewString(h, "v")); _ = justArrayPush(h, p, .int(2))
            seen = 0
            withUnsafeMutablePointer(to: &seen) { q in
                justClassInfo(h, JustClass.array.rawValue).pointee.trace!(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(p), visit, UnsafeMutableRawPointer(q))
            }
            XCTAssertEqual(seen, 1)
            justFree(h, .obj(p))
        }
    }

    func testJustGetSetIndexHooks() {
        withHeap { h in
            let o = arr(h)
            XCTAssertEqual(justSetIndex(h, o, 0, .int(5)), 1)
            XCTAssertEqual(justSetIndex(h, o, 1, .int(6)), 1)
            XCTAssertEqual(justSetIndex(h, o, 0, .int(7)), 1)
            XCTAssertEqual(justGetIndex(h, o, 0), .int(7))
            XCTAssertEqual(justGetIndex(h, o, 1), .int(6))
            XCTAssertTrue(justGetIndex(h, o, 2).isUndefined)
            justFree(h, .obj(o))
        }
    }

    // MARK: randomized differential vs a plain model

    func testRandomOpsMatchModel() {
        struct Rng { var s: UInt64; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
                     mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) } }
        for seed in 1...40 {
            withHeap { h in
                let b = base(h)
                var rng = Rng(s: UInt64(seed) &* 0x9E3779B97F4A7C15 | 1)
                let o = arr(h)
                var model: [Int: Int32] = [:]
                var length = 0
                for _ in 0..<600 {
                    switch rng.below(9) {
                    case 0, 1, 2:                       // set near
                        let i = rng.below(max(length + 3, 8)); let v = Int32(rng.below(1000))
                        XCTAssertEqual(justElemSetOwn(h, o, UInt32(i), .int(v)), 1)
                        model[i] = v; length = max(length, i + 1)
                    case 3:                             // set far
                        let i = 2000 + rng.below(200000); let v = Int32(rng.below(1000))
                        XCTAssertEqual(justElemSetOwn(h, o, UInt32(i), .int(v)), 1)
                        model[i] = v; length = max(length, i + 1)
                    case 4:                             // delete
                        let i = rng.below(max(length, 1))
                        XCTAssertEqual(justElemDelete(h, o, UInt32(i)), 1); model[i] = nil
                    case 5:                             // push
                        let v = Int32(rng.below(1000))
                        XCTAssertEqual(justArrayPush(h, o, .int(v)), Int64(length + 1))
                        model[length] = v; length += 1
                    case 6:                             // set length
                        let n = rng.below(length + 5)
                        XCTAssertEqual(justArraySetLength(h, o, UInt32(n)), 1)
                        for k in model.keys where k >= n { model[k] = nil }
                        length = n
                    case 7:                             // string value, then overwrite (kind + free paths)
                        let i = rng.below(max(length + 2, 4))
                        XCTAssertEqual(justElemSetOwn(h, o, UInt32(i), justNewString(h, "s")), 1)
                        model[i] = -1; length = max(length, i + 1)
                    default:                            // non-default attribute define on a present or absent index
                        if rng.below(6) == 0 {
                            let i = rng.below(max(length + 2, 4))
                            var d = desc(JP.hasValue | JP.hasWritable | JP.hasEnumerable | JP.hasConfigurable | JP.writable | JP.configurable, value: .int(77))   // non-enumerable: dictionary
                            if justElemDefine(h, o, UInt32(i), &d, flags: 0) == 1 { model[i] = 77; length = max(length, i + 1) }
                        }
                    }
                    XCTAssertEqual(Int(o.pointee.u32), length)
                }
                for i in 0..<length {
                    let has = justElemHasOwn(o, UInt32(i))
                    XCTAssertEqual(has, model[i] != nil, "seed \(seed) index \(i)")
                    if let m = model[i] {
                        let v = justElemGetOwnValue(h, o, UInt32(i))
                        if m == -1 { XCTAssertTrue(v.isString) } else { XCTAssertEqual(v, .int(m), "seed \(seed) index \(i)") }
                        justFree(h, v)
                    }
                }
                var keys = JustValueList(ptr: nil, count: 0, cap: 0)
                XCTAssertTrue(justElemOwnKeys(h, o, [.strings], &keys))
                XCTAssertEqual(keys.count, model.count)
                var prev: Int64 = -1
                for k in 0..<keys.count { let kv = keys.ptr![k]; let v = kv.isString ? Int64(justStringCellToSwift(kv.strPtr)) ?? -2 : -2; XCTAssertGreaterThan(v, prev); prev = v }
                justListFree(h, &keys)
                justFree(h, .obj(o))
                assertBack(h, b, "model seed \(seed)")
            }
        }
    }

    // MARK: Swift-level microbenchmarks (printed; run with -c release -enable-testing for meaningful numbers)

    private func ns(_ body: () -> Void) -> Double {
        var best = Double.infinity
        for _ in 0..<5 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            body()
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t0))
        }
        return best
    }
    func testMicrobenchmarks() {
        let n = 200_000
        withHeap { h in
            func report(_ name: String, _ total: Double, _ ops: Int) { print(String(format: "ELEMBENCH %-34@ %7.2f ns/op", name as NSString, total / Double(ops))) }
            report("push int (fresh array, n=200k)", ns { let o = arr(h); for i in 0..<n { _ = justArrayPush(h, o, .int(Int32(truncatingIfNeeded: i))) }; justFree(h, .obj(o)) }, n)
            report("push double", ns { let o = arr(h); for i in 0..<n { _ = justArrayPush(h, o, .double(Double(i) + 0.5)) }; justFree(h, .obj(o)) }, n)
            report("push + pop (steady state)", ns { let o = arr(h, 4); for _ in 0..<n { _ = justArrayPush(h, o, .int(1)); _ = justArrayPopFast(h, o) }; justFree(h, .obj(o)) }, n)
            let full = arr(h)
            for i in 0..<n { _ = justArrayPush(h, full, .int(Int32(truncatingIfNeeded: i))) }
            var sink: Int32 = 0
            report("read a[i] (fast get, sum)", ns { var s: Int32 = 0; for i in 0..<n { s = s &+ justElemFastGet(full, UInt32(i)).int32 }; sink = s }, n)
            report("write a[i] (fast set)", ns { for i in 0..<n { _ = justElemFastSet(h, full, UInt32(i), .int(Int32(truncatingIfNeeded: i))) } }, n)
            report("justGetIndex a[i] (checked)", ns { var s: Int32 = 0; for i in 0..<n { s = s &+ justGetIndex(h, full, UInt32(i)).int32 }; sink = s }, n)
            report("a[i] = v append (SetOwn)", ns { let o = arr(h); for i in 0..<n { _ = justElemSetOwn(h, o, UInt32(i), .int(1)) }; justFree(h, .obj(o)) }, n)
            report("reverse fill after length=n", ns { let o = arr(h); _ = justArraySetLength(h, o, UInt32(n)); var i = n - 1; while i >= 0 { _ = justElemSetOwn(h, o, UInt32(i), .int(1)); i -= 1 }; justFree(h, .obj(o)) }, n)
            report("sparse dict write+read", ns { let o = arr(h); for i in 0..<20_000 { _ = justElemSetOwn(h, o, UInt32(i) &* 100_003 &+ 5000, .int(1)) }; for i in 0..<20_000 { let v = justElemGetOwnValue(h, o, UInt32(i) &* 100_003 &+ 5000); sink = sink &+ v.int32 }; justFree(h, .obj(o)) }, 40_000)
            report("free 200k-int array (scan skipped)", ns { let o = arr(h); for i in 0..<n { _ = justArrayPush(h, o, .int(Int32(truncatingIfNeeded: i))) }; let t0 = DispatchTime.now().uptimeNanoseconds; justFree(h, .obj(o)); freeNs = Double(DispatchTime.now().uptimeNanoseconds - t0) }, n)
            print(String(format: "ELEMBENCH free of the 200k-int array alone   %9.0f ns total", freeNs))
            var swift: [Int32] = []
            report("Swift [Int32].append (reference)", ns { swift = []; for i in 0..<n { swift.append(Int32(truncatingIfNeeded: i)) } }, n)
            justFree(h, .obj(full))
            _ = sink
        }
    }
    private var freeNs: Double = 0
}
