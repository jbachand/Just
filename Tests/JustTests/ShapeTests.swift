// ShapeTests — CORE-04: per-property flags, (atom, flags, op) transitions, hashed lookup, dictionary mode,
// integrity levels, [[Prototype]] changes, the enumerable-key cache. Ports LargeObjectShapeTests (both tests, at the
// shape API: the JS forms need strings/element access/delete/for-in, which the compiler does not take yet) and the
// order rules OwnPropertyOrderConformance relies on (hidden / reorder are not ported, D28).

import XCTest
@testable import Just

final class ShapeTests: XCTestCase {
    private func withHeap(memoryLimit: Int = 0, _ body: (JustHeapPtr) -> Void) {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        o.memoryLimit = memoryLimit
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }
    private func a(_ h: JustHeapPtr, _ s: String) -> JustAtom { justAtom(h, s) }
    private func getInt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ k: JustAtom) -> Int32? {
        let v = justGet(h, o, k)
        defer { justFree(h, v) }
        return v.isInt ? v.int32 : nil
    }
    private func ownKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> [String] {
        var l = JustValueList(ptr: nil, count: 0, cap: 0)
        _ = justOwnKeys(h, o, [.strings], &l)
        var r: [String] = []
        for i in 0..<l.count { r.append(justToSwiftString(h, l.ptr![i]) ?? "?") }
        justListFree(h, &l)
        return r
    }
    private func objProto(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
        h.pointee.realm.pointee.objectRoot.pointee.proto!
    }

    // MARK: flags and transitions

    func testTransitionsAreKeyedByAtomAndFlags() {
        withHeap { h in
            let root = justRootShape(h, proto: nil)
            let x = a(h, "x")
            let s1 = justShapeAdd(h, root, x, UInt8(JP.cwe))
            let s2 = justShapeAdd(h, root, x, UInt8(JP.cwe))
            let s3 = justShapeAdd(h, root, x, UInt8(JP.wc))
            XCTAssertEqual(s1, s2, "same (atom, flags): cached transition")
            XCTAssertNotEqual(s1, s3, "other flags: another shape")
            XCTAssertEqual(justShapePropFlags(s3, 0), UInt8(JP.wc))
            let acc = justShapeAdd(h, s1, a(h, "g"), UInt8(JP.kindAccessor | JP.configurable))
            XCTAssertNotEqual(acc.pointee.flags & JustShapeFlags.hasAccessors, 0)
            XCTAssertEqual(s1.pointee.flags & JustShapeFlags.hasAccessors, 0)
            // reconfigure: cached, same count, other flags; a no-op returns the shape itself
            let r1 = justShapeReconfigure(h, acc, index: 0, UInt8(JP.enumerable))
            let r2 = justShapeReconfigure(h, acc, index: 0, UInt8(JP.enumerable))
            XCTAssertEqual(r1, r2)
            XCTAssertEqual(r1.pointee.count, 2)
            XCTAssertEqual(justShapePropFlags(r1, 0), UInt8(JP.enumerable))
            XCTAssertEqual(justShapePropFlags(r1, 1), UInt8(JP.kindAccessor | JP.configurable))
            XCTAssertEqual(justShapeReconfigure(h, r1, index: 0, UInt8(JP.enumerable)), r1)
            XCTAssertEqual(justShapeFind(r1, x), 0)
        }
    }

    func testDeepEdgeCachePreservesTransitionKeysAndRespectsMemoryLimit() {
        withHeap(memoryLimit: 1) { h in
            let first = justRootShape(h, proto: nil)
            let other = justRootShape(h, proto: objProto(h))
            let key = a(h, "deepEdge")
            let writable = UInt8(JP.cwe)
            let readOnly = UInt8(JP.configurable)
            let firstWrite = justShapeAdd(h, first, key, writable)
            let firstRead = justShapeAdd(h, first, key, readOnly)
            let otherWrite = justShapeAdd(h, other, key, writable)
            let reconfigured = justShapeReconfigure(h, firstWrite, index: 0, readOnly)
            let sealed = justShapeIntegrity(h, firstWrite, .seal)
            for i in 0..<48 {
                let next = a(h, "added\(i)")
                _ = justShapeAdd(h, first, next, writable)
                _ = justShapeAdd(h, other, next, writable)
                _ = justShapeAdd(h, firstWrite, next, writable)
            }

            XCTAssertEqual(justShapeAdd(h, first, key, writable), firstWrite)
            XCTAssertNil(h.pointee.shapeEdgeCache)
            h.pointee.memoryLimit = 0

            for _ in 0..<3 {
                XCTAssertEqual(justShapeAdd(h, first, key, writable), firstWrite)
                XCTAssertEqual(justShapeAdd(h, first, key, readOnly), firstRead)
                XCTAssertEqual(justShapeAdd(h, other, key, writable), otherWrite)
                XCTAssertEqual(justShapeIntegrity(h, firstWrite, .seal), sealed)
                XCTAssertEqual(justShapeReconfigure(h, firstWrite, index: 0, readOnly), reconfigured)
                XCTAssertEqual(justShapePropFlags(firstRead, 0), readOnly)
            }
            XCTAssertNotNil(h.pointee.shapeEdgeCache)
        }
    }

    func testIntegrityTransitions() {
        withHeap { h in
            let o1 = justNewObject(h, proto: objProto(h)), o2 = justNewObject(h, proto: objProto(h))
            for o in [o1, o2] {
                justSetOwn(h, o, a(h, "d"), .int(1))
                _ = justDefineValue(h, o, a(h, "ro"), .int(2), flags: JP.enumerable | JP.configurable)
            }
            XCTAssertEqual(o1.pointee.shape, o2.pointee.shape)
            justObjectIntegrity(h, o1, .freeze)
            justObjectIntegrity(h, o2, .freeze)
            let fz = o1.pointee.shape
            XCTAssertEqual(fz, o2.pointee.shape, "freeze is a cached transition")
            XCTAssertNotEqual(fz.pointee.flags & JustShapeFlags.frozen, 0)
            XCTAssertNotEqual(fz.pointee.flags & JustShapeFlags.sealed, 0)
            XCTAssertNotEqual(fz.pointee.flags & JustShapeFlags.nonExtensible, 0)
            XCTAssertEqual(justShapePropFlags(fz, 0), UInt8(JP.enumerable))
            XCTAssertEqual(justShapeIntegrity(h, fz, .freeze), fz, "already frozen")
            XCTAssertEqual(justShapeIntegrity(h, fz, .seal), fz)
            XCTAssertEqual(justShapeIntegrity(h, fz, .preventExtensions), fz)
            XCTAssertEqual(justIsExtensible(h, o1), 0)
            // writes and adds now fail (sloppy: 0; strict: the JSC TypeError)
            XCTAssertEqual(justSet(h, o1, a(h, "d"), .int(5), flags: 0), 0)
            XCTAssertEqual(getInt(h, o1, a(h, "d")), 1)
            XCTAssertEqual(justSet(h, o1, a(h, "new"), .int(5), flags: 0), 0)
            XCTAssertEqual(justSet(h, o1, a(h, "new"), .int(5)), -1)
            justFree(h, h.pointee.exception); h.pointee.exception = .undefined
            XCTAssertEqual(justDelete(h, o1, a(h, "d"), flags: 0), 0)
            XCTAssertEqual(justDelete(h, o1, a(h, "d"), flags: JP.throwFlag), -1)
            let msg = justToSwiftString(h, justGet(h, h.pointee.exception.objPtr, JA.message))
            XCTAssertEqual(msg, "Unable to delete property.")
            justFree(h, h.pointee.exception); h.pointee.exception = .undefined
            // seal keeps writability; preventExtensions on an empty object
            let s = justNewObject(h, proto: nil)
            justSetOwn(h, s, a(h, "w"), .int(1))
            justObjectIntegrity(h, s, .seal)
            XCTAssertNotEqual(s.pointee.shape.pointee.flags & JustShapeFlags.sealed, 0)
            XCTAssertEqual(s.pointee.shape.pointee.flags & JustShapeFlags.frozen, 0)
            XCTAssertEqual(justSet(h, s, a(h, "w"), .int(9)), 1)
            XCTAssertEqual(getInt(h, s, a(h, "w")), 9)
            let e = justNewObject(h, proto: nil)
            justObjectIntegrity(h, e, .preventExtensions)
            XCTAssertEqual(justIsExtensible(h, e), 0)
            XCTAssertNotEqual(e.pointee.shape.pointee.flags & JustShapeFlags.frozen, 0, "an empty non-extensible object is frozen")
            for o in [o1, o2, s, e] { justFree(h, .obj(o)) }
        }
    }

    func testSetProtoKeepsKeysAndIsCached() {
        withHeap { h in
            let p1 = justNewObject(h, proto: nil), p2 = justNewObject(h, proto: nil)
            justSetOwn(h, p2, a(h, "inherited"), .int(42))
            let o = justNewObject(h, proto: p1), q = justNewObject(h, proto: p1)
            for x in [o, q] { justSetOwn(h, x, a(h, "k"), .int(1)); _ = justDefineValue(h, x, a(h, "ro"), .int(2), flags: JP.enumerable) }
            justObjectSetProto(h, o, p2); justObjectSetProto(h, q, p2)
            XCTAssertEqual(o.pointee.shape, q.pointee.shape)
            XCTAssertEqual(o.pointee.shape.pointee.proto, p2)
            XCTAssertEqual(justShapePropFlags(o.pointee.shape, 1), UInt8(JP.enumerable))
            XCTAssertEqual(getInt(h, o, a(h, "inherited")), 42)
            XCTAssertEqual(getInt(h, o, a(h, "k")), 1)
            // dictionary: in place, old proto released
            justMakeDictionary(h, o)
            let d = o.pointee.shape
            let rc1 = p1.pointee.rc
            justObjectSetProto(h, o, p1)
            XCTAssertEqual(o.pointee.shape, d)
            XCTAssertEqual(p1.pointee.rc, rc1 + 1)
            for x in [o, q, p1, p2] { justFree(h, .obj(x)) }
        }
    }

    // MARK: lookup

    func testHashedLookupAndOneTablePerChain() {
        withHeap { h in
            let p = justNewObject(h, proto: nil)
            let keys = (0..<300).map { a(h, "h\($0)") }
            for (i, k) in keys.enumerated() {
                XCTAssertEqual(justShapeFind(p.pointee.shape, k), -1)
                justSetOwn(h, p, k, .int(Int32(i)))
            }
            let s = p.pointee.shape
            for (i, k) in keys.enumerated() { XCTAssertEqual(justShapeFind(s, k), Int32(i)) }
            XCTAssertEqual(justShapeFind(s, a(h, "absent")), -1)
            var tables = Set<UInt>()
            var c: UnsafeMutablePointer<JustShape>? = s
            while let x = c {
                if x.pointee.count > 8 { XCTAssertNotNil(x.pointee.hash) }
                if let t = x.pointee.hash { tables.insert(UInt(bitPattern: t)) }
                c = x.pointee.parent
            }
            XCTAssertLessThanOrEqual(tables.count, 8, "one table shared down the chain, rebuilt on doubling")
            // a sibling branch off a hashed shape still finds every key
            let q = justNewObject(h, proto: nil)
            for k in keys.prefix(20) { justSetOwn(h, q, k, .int(1)) }
            justSetOwn(h, q, a(h, "branch"), .int(5))
            XCTAssertEqual(justShapeFind(q.pointee.shape, a(h, "branch")), 20)
            XCTAssertEqual(justShapeFind(q.pointee.shape, keys[20]), -1, "the other branch's key is not ours")
            XCTAssertEqual(justShapeFind(s, a(h, "branch")), -1)
            for (i, k) in keys.prefix(20).enumerated() { XCTAssertEqual(justShapeFind(q.pointee.shape, k), Int32(i)) }
            justFree(h, .obj(q))
            justFree(h, .obj(p))
        }
    }

    // MARK: LargeObjectShapeTests (JeffJS) at the shape API

    func testBuildingLargeObjectsStaysLinear() {
        withHeap { h in
            let before = justShapeStats(h).keyCapacity
            var objs: [UnsafeMutablePointer<JustObject>] = []
            for r in 0..<4 {
                let m = justNewObject(h, proto: objProto(h))
                justSetOwn(h, m, a(h, "first"), .int(1))
                for i in 0..<2000 { XCTAssertEqual(justSet(h, m, a(h, "p\(r)_\(i)"), .int(Int32(i))), 1) }
                XCTAssertTrue(justShapeIsDict(m.pointee.shape), "past 256 keys: dictionary")
                XCTAssertEqual(getInt(h, m, a(h, "p\(r)_1999")), 1999)
                XCTAssertEqual(ownKeys(h, m).count, 2001)
                objs.append(m)
            }
            let big = justNewObject(h, proto: objProto(h))
            justSetOwn(h, big, a(h, "a"), .int(1))
            for i in 0..<300 { justSetOwn(h, big, a(h, "k\(i)"), .int(Int32(i))) }
            XCTAssertEqual(justDelete(h, big, a(h, "k10")), 1)
            XCTAssertEqual(justSet(h, big, a(h, "k10"), .int(10)), 1)
            var sum: Int32 = 0
            for k in ownKeys(h, big) { sum += getInt(h, big, a(h, k)) ?? 0 }
            XCTAssertEqual(sum, 44851)
            XCTAssertEqual(ownKeys(h, big).count, 301)
            XCTAssertEqual(ownKeys(h, big).last, "k10")
            let slots = justShapeStats(h).keyCapacity - before
            XCTAssertLessThan(slots, 20_000, "key entries held by tree shapes after 4 x 2000-key maps: \(slots)")
            // A prototype keeps a tree shape at any size, with linear key storage (buffers shared down the chain).
            let base = justShapeStats(h).keyCapacity
            let proto = justNewObject(h, proto: nil)
            let child = justNewObject(h, proto: proto)
            for i in 0..<3000 { justSetOwn(h, proto, a(h, "m\(i)"), .int(Int32(i))) }
            XCTAssertFalse(justShapeIsDict(proto.pointee.shape))
            XCTAssertEqual(getInt(h, child, a(h, "m2999")), 2999)
            XCTAssertLessThan(justShapeStats(h).keyCapacity - base, 20_000, "linear (quadratic would be ~4.5 M)")
            for o in objs + [big, child, proto] { justFree(h, .obj(o)) }
        }
    }

    func testPrivateShapeGrowthKeepsCachesCorrect() {
        withHeap { h in
            let d = justNewObject(h, proto: objProto(h))
            for i in 0..<300 { justSetOwn(h, d, a(h, "k\(i)"), .int(Int32(i))) }
            XCTAssertTrue(justShapeIsDict(d.pointee.shape))
            let ts = a(h, "toString")
            justSetOwn(h, objProto(h), ts, .int(-1), flags: UInt8(JP.wc))
            var ic = JustIC()
            justFree(h, justGetFieldSlow(h, d, ts, &ic))
            XCTAssertNil(ic.shape, "a dictionary receiver is never cached")
            justSetOwn(h, d, ts, .int(7))
            XCTAssertEqual(getInt(h, d, ts), 7)
            var put = JustIC()
            justPutFieldSlow(h, d, a(h, "zz"), .int(1), &put)
            justPutFieldSlow(h, d, a(h, "zz"), .int(2), &put)
            XCTAssertNil(put.shape)
            XCTAssertEqual(getInt(h, d, a(h, "zz")), 2)
            XCTAssertEqual(getInt(h, d, a(h, "k299")), 299)
            // a proto hit through a dictionary holder is not cached either
            let pd = justNewObject(h, proto: nil)
            justSetOwn(h, pd, a(h, "x"), .int(1)); justSetOwn(h, pd, a(h, "y"), .int(2))
            let kid = justNewObject(h, proto: pd)          // pd is a prototype now
            _ = justDelete(h, pd, a(h, "x"))                  // non-last: dictionary
            XCTAssertTrue(justShapeIsDict(pd.pointee.shape))
            var pic = JustIC()
            justFree(h, justGetFieldSlow(h, kid, a(h, "y"), &pic))
            XCTAssertNil(pic.shape)
            for o in [d, kid, pd] { justFree(h, .obj(o)) }
        }
    }

    // MARK: delete and dictionaries

    func testDeleteRewindsAndDictionaryOrder() {
        withHeap { h in
            let live = h.pointee.liveObjects
            let o = justNewObject(h, proto: nil)
            for i in 0..<5 { justSetOwn(h, o, a(h, "k\(i)"), .int(Int32(i))) }
            let before = o.pointee.shape
            let held = justNewObject(h, proto: nil)
            justSetOwn(h, o, a(h, "last"), .obj(held))
            XCTAssertEqual(justDelete(h, o, a(h, "last")), 1)
            XCTAssertEqual(o.pointee.shape, before, "deleting the last-added key rewinds to the parent shape")
            XCTAssertEqual(h.pointee.liveObjects, live + 1, "the deleted value was released")
            // jsc: o[2]=1; o[1]=1; delete o.k1; o.k1=9  ->  1,2,k0,k2,k3,k4,k1
            justSetOwn(h, o, justIndexAtom(h, 2), .int(1)); justSetOwn(h, o, justIndexAtom(h, 1), .int(1))
            XCTAssertEqual(justDelete(h, o, a(h, "k1")), 1)
            XCTAssertTrue(justShapeIsDict(o.pointee.shape))
            XCTAssertNil(justEnumCache(h, o))
            XCTAssertEqual(justShapeFind(o.pointee.shape, a(h, "k1")), -1)
            XCTAssertNil(getInt(h, o, a(h, "k1")))
            justSetOwn(h, o, a(h, "k1"), .int(9))
            XCTAssertEqual(ownKeys(h, o), ["1", "2", "k0", "k2", "k3", "k4", "k1"])
            XCTAssertEqual(getInt(h, o, a(h, "k1")), 9)
            XCTAssertEqual(getInt(h, o, a(h, "k4")), 4)
            // many deletes compact; values stay with their keys
            let m = justNewObject(h, proto: nil)
            for i in 0..<100 { justSetOwn(h, m, a(h, "x\(i)"), .int(Int32(i))) }
            for i in stride(from: 0, to: 99, by: 2) { XCTAssertEqual(justDelete(h, m, a(h, "x\(i)")), 1) }
            XCTAssertLessThan(m.pointee.shape.pointee.count, 100, "holes were compacted")
            XCTAssertEqual(ownKeys(h, m), stride(from: 1, to: 100, by: 2).map { "x\($0)" })
            for i in stride(from: 1, to: 100, by: 2) { XCTAssertEqual(getInt(h, m, a(h, "x\(i)")), Int32(i)) }
            // delete everything from the front: no residue
            for i in stride(from: 1, to: 100, by: 2) { _ = justDelete(h, m, a(h, "x\(i)")) }
            XCTAssertEqual(ownKeys(h, m), [])
            justFree(h, .obj(m))
            justFree(h, .obj(o))
            XCTAssertEqual(h.pointee.liveObjects, live)
        }
    }

    func testDictionaryShapeDiesWithItsObject() {
        withHeap { h in
            let live = h.pointee.liveObjects
            let p = justNewObject(h, proto: nil)
            let o = justNewObject(h, proto: p)
            justFree(h, .obj(p))                             // o's shape keeps p alive
            justSetOwn(h, o, a(h, "a"), .int(1)); justSetOwn(h, o, a(h, "b"), .int(2))
            justMakeDictionary(h, o)
            XCTAssertTrue(justShapeIsDict(o.pointee.shape))
            justFree(h, .obj(o))
            XCTAssertEqual(h.pointee.liveObjects, live + 1, "p is held by the immortal tree shapes, not by the freed dictionary")
        }
    }

    func testBecomingAPrototypeLeavesDictionaryMode() {
        withHeap { h in
            let d = justNewObject(h, proto: nil)
            for i in 0..<10 { justSetOwn(h, d, a(h, "q\(i)"), .int(Int32(i))) }
            _ = justDelete(h, d, a(h, "q3"))
            XCTAssertTrue(justShapeIsDict(d.pointee.shape))
            let kid = justNewObject(h, proto: d)
            XCTAssertFalse(justShapeIsDict(d.pointee.shape))
            XCTAssertEqual(ownKeys(h, d), (0..<10).filter { $0 != 3 }.map { "q\($0)" })
            XCTAssertEqual(getInt(h, kid, a(h, "q9")), 9)
            var ic = JustIC()
            justFree(h, justGetFieldSlow(h, kid, a(h, "q9"), &ic))
            XCTAssertNotNil(ic.holder, "proto-chain IC through a (now fast) prototype")
            justFree(h, .obj(kid)); justFree(h, .obj(d))
        }
    }

    func testGlobalObjectNeverGoesDictionary() {
        withHeap { h in
            let g = h.pointee.realm.pointee.global
            for i in 0..<400 { justSetOwn(h, g, a(h, "g\(i)"), .int(Int32(i))) }
            XCTAssertFalse(justShapeIsDict(g.pointee.shape))
            XCTAssertEqual(justDelete(h, g, a(h, "g5")), 1)
            XCTAssertFalse(justShapeIsDict(g.pointee.shape))
            XCTAssertNil(getInt(h, g, a(h, "g5")))
            XCTAssertEqual(getInt(h, g, a(h, "g6")), 6)
            XCTAssertEqual(getInt(h, g, a(h, "g399")), 399)
        }
    }

    // MARK: symbols

    func testSymbolKeysAreKeptBySomeShape() {
        withHeap { h in
            let sym = justNewSymbol(h, description: .undefined)
            let sa = sym.symPtr.pointee.atom
            let o = justNewObject(h, proto: nil)
            justSetOwn(h, o, sa, .int(3))
            XCTAssertNotEqual(sym.symPtr.pointee.flags & JustSymbolFlags.keyed, 0)
            justFree(h, sym)                                // the shape's reference keeps the cell
            XCTAssertEqual(getInt(h, o, sa), 3)
            let d = justNewObject(h, proto: nil)
            justMakeDictionary(h, d)
            let s2 = justNewSymbol(h, description: .undefined)
            justSetOwn(h, d, s2.symPtr.pointee.atom, .int(4))
            XCTAssertNotEqual(s2.symPtr.pointee.flags & JustSymbolFlags.keyed, 0, "dictionary adds keep symbols too")
            justFree(h, s2)
            justFree(h, .obj(o)); justFree(h, .obj(d))
        }
    }

    // MARK: enumerable-key cache

    func testEnumCache() {
        withHeap { h in
            let p = justNewObject(h, proto: objProto(h))
            justSetOwn(h, p, a(h, "hidden"), .int(0), flags: UInt8(JP.wc))   // non-enumerable: for-in still cacheable
            let o = justNewObject(h, proto: p), o2 = justNewObject(h, proto: p)
            let sym = justNewSymbol(h, description: .undefined)
            for x in [o, o2] {
                justSetOwn(h, x, a(h, "b"), .int(1))
                justSetOwn(h, x, justIndexAtom(h, 7), .int(1))
                justSetOwn(h, x, justIndexAtom(h, 3), .int(1))
                _ = justDefineValue(h, x, a(h, "ne"), .int(1), flags: JP.wc)
                justSetOwn(h, x, sym.symPtr.pointee.atom, .int(1))
                justSetOwn(h, x, a(h, "a"), .int(1))
            }
            justFree(h, sym)
            guard let c = justEnumCache(h, o) else { return XCTFail("no cache") }
            XCTAssertEqual(justEnumCache(h, o2), c, "one cache per shape")
            let l = justEnumCacheKeys(c)
            let ks = (0..<Int(l.pointee.count)).map { justToSwiftString(h, justKeyListKeys(l)[$0]) ?? "?" }
            XCTAssertEqual(ks, ["3", "7", "b", "a"])
            XCTAssertTrue(justEnumCacheValidForIn(h, c, o))
            // a prototype gaining a non-enumerable key: re-validated
            justSetOwn(h, p, a(h, "hidden2"), .int(0), flags: UInt8(JP.wc))
            XCTAssertTrue(justEnumCacheValidForIn(h, c, o))
            // ... an enumerable one: for-in must walk the chain
            justSetOwn(h, p, a(h, "visible"), .int(0))
            XCTAssertFalse(justEnumCacheValidForIn(h, c, o))
            let arr = justNewObject(h, proto: nil, class: .arguments)
            XCTAssertNil(justEnumCache(h, arr), "array-likes keep elements outside the shape")
            justFree(h, .obj(arr))
            for x in [o, o2, p] { justFree(h, .obj(x)) }
        }
    }
}
