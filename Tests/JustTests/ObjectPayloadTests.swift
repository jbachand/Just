// ObjectPayloadTests — CORE-05: object record probe, class-table rows, and every payload record's
// lifecycle (alloc, ownership, finalize frees everything: live objects, payload records and h.bytes return to baseline).

import XCTest
@testable import Just

final class ObjectPayloadTests: XCTestCase {
    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }
    private struct Base { var live: Int; var payloads: Int; var bytes: Int }
    private func base(_ h: JustHeapPtr) -> Base { Base(live: h.pointee.liveObjects, payloads: justPayloadLive, bytes: h.pointee.bytes) }
    private func assertBack(_ h: JustHeapPtr, _ b: Base, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(h.pointee.liveObjects, b.live, "\(what): objects", file: file, line: line)
        XCTAssertEqual(justPayloadLive, b.payloads, "\(what): payload records", file: file, line: line)
        XCTAssertEqual(h.pointee.bytes, b.bytes, "\(what): bytes", file: file, line: line)
    }
    private func str(_ h: JustHeapPtr, _ s: String) -> JustValue { justNewString(h, s) }

    func testObjectRecordIs96BytesAndReused() {
        withHeap { h in
            XCTAssertEqual(MemoryLayout<JustObject>.size, 64)
            XCTAssertEqual(justRecordBytes, 96)
            let a = justNewObject(h, proto: nil)
            let addr = a
            justFree(h, .obj(a))
            let b = justNewObject(h, proto: nil)
            XCTAssertEqual(b, addr, "freed record is the next allocation (free list)")
            XCTAssertEqual(b.pointee.rc, 1)
            XCTAssertEqual(b.pointee.a, 0); XCTAssertEqual(b.pointee.b, 0); XCTAssertEqual(b.pointee.u32, 0)
            justFree(h, .obj(b))
        }
    }

    func testClassRowsForPayloadClasses() {
        withHeap { h in
            let withFin: [JustClass] = [.number, .string, .boolean, .symbol, .bigint, .forInIterator, .proxy, .promise, .map, .set, .weakMap, .weakSet,
                                        .mapIterator, .setIterator, .arrayIterator, .stringIterator, .iteratorHelper, .wrapForValidIterator,
                                        .asyncFromSyncIterator, .regexp, .regexpStringIterator, .arrayBuffer, .sharedArrayBuffer, .dataView,
                                        .uint8ClampedArray, .int8Array, .uint8Array, .int16Array, .uint16Array, .int32Array, .uint32Array,
                                        .float16Array, .float32Array, .float64Array, .bigInt64Array, .bigUint64Array, .weakRef, .finalizationRegistry]
            for c in withFin {
                let r = justClassInfo(h, c.rawValue).pointee
                XCTAssertNotNil(r.finalize, "\(c)")
                XCTAssertTrue(r.flags.contains(.hasPayload), "\(c)")
            }
            XCTAssertNil(justClassInfo(h, JustClass.date.rawValue).pointee.finalize)
            XCTAssertEqual(justClassInfo(h, JustClass.promise.rawValue).pointee.protoSlot, JustIntrinsic.promiseProto.rawValue)
        }
    }

    func testBoxedAndDate() {
        withHeap { h in
            let b = base(h)
            let s = str(h, "boxed")
            justDup(s)
            let o = justNewBoxed(h, proto: nil, class: .string, value: s)
            XCTAssertEqual(s.cellRC.pointee, 2)
            XCTAssertTrue(justBoxedValue(o.objPtr).bits == s.bits)
            justFree(h, o)
            XCTAssertEqual(s.cellRC.pointee, 1)
            justFree(h, s)
            let d = justNewDate(h, proto: nil, time: 1234.5)
            XCTAssertEqual(justDateTime(d.objPtr), 1234.5)
            justSetDateTime(d.objPtr, .nan)
            XCTAssertTrue(justDateTime(d.objPtr).isNaN)
            justFree(h, d)
            assertBack(h, b, "boxed")
        }
    }

    func testForInIteratorSharesKeyList() {
        withHeap { h in
            let b = base(h)
            var keys = [str(h, "a"), str(h, "b"), str(h, "c")]
            let list = keys.withUnsafeMutableBufferPointer { justNewKeyList(h, $0.baseAddress, 3, consume: true) }
            let i1 = justNewForInIterator(h, proto: nil, list: list)
            let i2 = justNewForInIterator(h, proto: nil, list: list)
            XCTAssertEqual(list.pointee.rc, 3)
            var got: [String] = []
            while true {
                let k = justForInNext(i1.objPtr)
                if k.isUninitialized { break }
                got.append(justToSwiftString(h, k)!); justFree(h, k)
            }
            XCTAssertEqual(got, ["a", "b", "c"])
            justFree(h, i1)
            XCTAssertEqual(list.pointee.rc, 2)
            justKeyListRelease(h, list)          // creator's reference
            let k = justForInNext(i2.objPtr)
            XCTAssertEqual(justToSwiftString(h, k), "a"); justFree(h, k)
            justFree(h, i2)                       // last holder frees the keys
            assertBack(h, b, "forIn")
        }
    }

    func testProxyRevokeDropsTargetAndHandler() {
        withHeap { h in
            let b = base(h)
            let t = justNewObjectValue(h, proto: nil), hd = justNewObjectValue(h, proto: nil)
            let p = justNewProxyObject(h, target: t, handler: hd, isFunc: false, isConstructor: false)
            XCTAssertEqual(t.cellRC.pointee, 2); XCTAssertEqual(hd.cellRC.pointee, 2)
            justProxyRevoke(h, p.objPtr)
            XCTAssertTrue(justProxyRevoked(p.objPtr))
            XCTAssertEqual(t.cellRC.pointee, 1); XCTAssertEqual(hd.cellRC.pointee, 1)
            justProxyRevoke(h, p.objPtr)          // idempotent
            XCTAssertTrue(justProxyRecord(p.objPtr).pointee.target.bits == JustValue.null.bits)
            justFree(h, p); justFree(h, t); justFree(h, hd)
            let p2 = justNewProxyObject(h, target: .null, handler: .null, isFunc: true, isConstructor: true)
            XCTAssertEqual(p2.objPtr.pointee.b & JustProxyFlags.isFunc, JustProxyFlags.isFunc)
            justFree(h, p2)
            assertBack(h, b, "proxy")
        }
    }

    func testPromiseSettleTakesReactionsInOrderAndFreesTheOtherHandlers() {
        // PERF-PROMISE: one reaction per then (both handlers), the first inline, the rest pushed at the head and
        // reversed when taken; the handler of the other kind is freed when the reaction is enqueued.
        withHeap { h in
            let b = base(h)
            let p = justNewPromiseObject(h, proto: nil)
            let r = justPromiseRecord(p.objPtr)
            let f1 = justNewObjectValue(h, proto: nil), f2 = justNewObjectValue(h, proto: nil)
            justPromiseAddReaction(h, r, JustReaction(onFulfilled: f1, onRejected: f2, resultPromise: .undefined, contData: .undefined, cont: nil))
            for k in 0..<5 { justPromiseAddReaction(h, r, JustReaction(onFulfilled: .undefined, onRejected: .undefined, resultPromise: .int(Int32(k)), contData: .undefined, cont: nil)) }
            XCTAssertTrue(r.pointee.hasFirst)
            XCTAssertTrue(justPromiseSettle(h, r, rejected: false, result: .int(7)))
            XCTAssertEqual(r.pointee.state, JustPromiseState.fulfilled)
            let (first, rest) = justPromiseTakeReactions(r)
            XCTAssertEqual(first?.onFulfilled.bits, f1.bits)
            XCTAssertFalse(r.pointee.hasFirst)
            XCTAssertNil(r.pointee.more)
            var order: [Int32] = [], n = rest
            while let c = n { order.append(c.pointee.r.resultPromise.int32); n = c.pointee.next; justReactionNodeDelete(h, c) }
            XCTAssertEqual(order, [0, 1, 2, 3, 4])                 // PerformPromiseThen order
            XCTAssertEqual(h.pointee.liveObjects, b.live + 3)       // promise + f1 + f2 (held by the taken reaction)
            justReactionFree(h, first!)
            XCTAssertFalse(justPromiseSettle(h, r, rejected: true, result: str(h, "late")))
            XCTAssertEqual(r.pointee.state, JustPromiseState.fulfilled)
            justFree(h, p)
            assertBack(h, b, "promise")
        }
    }

    func testMapSemantics() {
        withHeap { h in
            let b = base(h)
            let m = justNewMapObject(h, proto: nil, class: .map)
            let t = justMapTable(m.objPtr)
            justMapSet(h, t, key: .int(1), value: str(h, "int"))
            justMapSet(h, t, key: .double(1.0), value: str(h, "dbl"))      // same key as 1
            XCTAssertEqual(t.pointee.live, 1)
            justMapSet(h, t, key: .double(-0.0), value: .int(10))
            justMapSet(h, t, key: .int(0), value: .int(11))                // -0 and +0 are one key
            justMapSet(h, t, key: .double(.nan), value: .int(20))
            justMapSet(h, t, key: .double(.nan), value: .int(21))
            justMapSet(h, t, key: str(h, "k"), value: .int(1))
            justMapSet(h, t, key: str(h, "k"), value: .int(2))             // equal strings, distinct cells
            XCTAssertEqual(t.pointee.live, 4)
            let i0 = justMapFind(h, t, .double(0.0)); XCTAssertGreaterThanOrEqual(i0, 0)
            XCTAssertEqual((t.pointee.entries! + Int(i0)).pointee.value.int32, 11)
            let ks = str(h, "k")
            XCTAssertEqual((t.pointee.entries! + Int(justMapFind(h, t, ks))).pointee.value.int32, 2)
            justFree(h, ks)
            XCTAssertTrue(justMapDelete(h, t, .double(1)))
            XCTAssertFalse(justMapDelete(h, t, .int(1)))
            XCTAssertEqual(t.pointee.live, 3)
            var idx: Int32 = 0
            var order: [Double] = []
            while let e = justMapNext(t, &idx) { order.append(e.pointee.key.isString ? -99 : e.pointee.key.number) }
            XCTAssertEqual(order.count, 3)
            XCTAssertEqual(order[0], 0); XCTAssertTrue(order[1].isNaN); XCTAssertEqual(order[2], -99)
            justFree(h, m)
            assertBack(h, b, "map")
        }
    }

    func testMapGrowsDeletesCompactsAndKeepsOrder() {
        withHeap { h in
            let b = base(h)
            let m = justNewMapObject(h, proto: nil, class: .set)
            let t = justMapTable(m.objPtr)
            for i in 0..<1000 { justMapSet(h, t, key: .int(Int32(i)), value: .undefined) }
            for i in stride(from: 0, to: 1000, by: 2) { XCTAssertTrue(justMapDelete(h, t, .int(Int32(i)))) }
            XCTAssertEqual(t.pointee.live, 500)
            for i in 1000..<2000 { justMapSet(h, t, key: .int(Int32(i)), value: .undefined) }   // compacts/grows
            var idx: Int32 = 0, prev = -1.0, n = 0
            while let e = justMapNext(t, &idx) { XCTAssertGreaterThan(e.pointee.key.number, prev); prev = e.pointee.key.number; n += 1 }
            XCTAssertEqual(n, 1500)
            for i in 0..<2000 { XCTAssertEqual(justMapFind(h, t, .int(Int32(i))) >= 0, i % 2 == 1 || i >= 1000) }
            justMapClear(h, t)
            XCTAssertEqual(t.pointee.live, 0); XCTAssertEqual(t.pointee.used, 0)
            justMapSet(h, t, key: .int(5), value: .undefined)
            XCTAssertGreaterThanOrEqual(justMapFind(h, t, .int(5)), 0)
            justFree(h, m)
            assertBack(h, b, "set growth")
        }
    }

    func testMapIteratorSurvivesMutationAndPinsIndices() {
        withHeap { h in
            let b = base(h)
            let m = justNewMapObject(h, proto: nil, class: .map)
            let t = justMapTable(m.objPtr)
            for i in 0..<4 { justMapSet(h, t, key: .int(Int32(i)), value: .int(Int32(i * 10))) }
            let it = justNewMapIterator(h, proto: nil, class: .mapIterator, map: m.objPtr, kind: JustIterKind.entries)
            XCTAssertEqual(t.pointee.iterating, 1)
            XCTAssertEqual(justMapIteratorNext(h, it.objPtr)!.pointee.key.int32, 0)
            XCTAssertTrue(justMapDelete(h, t, .int(1)))                     // tombstone ahead of the cursor
            justMapSet(h, t, key: .int(9), value: .undefined)                 // appended after
            var seen: [Int32] = []
            while let e = justMapIteratorNext(h, it.objPtr) { seen.append(e.pointee.key.int32) }
            XCTAssertEqual(seen, [2, 3, 9])
            XCTAssertTrue(justMapIterDone(it.objPtr))
            XCTAssertEqual(t.pointee.iterating, 0)
            justFree(h, m)                                                    // exhausted iterator already let go of the map
            XCTAssertEqual(h.pointee.liveObjects, b.live + 1)
            justFree(h, it)
            assertBack(h, b, "map iterator")
            // abandoned iterator: finalize unpins
            let m2 = justNewMapObject(h, proto: nil, class: .set)
            let it2 = justNewMapIterator(h, proto: nil, class: .setIterator, map: m2.objPtr, kind: JustIterKind.keys)
            justFree(h, it2)
            XCTAssertEqual(justMapTable(m2.objPtr).pointee.iterating, 0)
            justFree(h, m2)
            assertBack(h, b, "abandoned iterator")
        }
    }

    func testWeakTableDoesNotOwnKeys() {
        withHeap { h in
            let b = base(h)
            let m = justNewMapObject(h, proto: nil, class: .weakMap)
            let key = justNewObjectValue(h, proto: nil)
            justMapSet(h, justMapTable(m.objPtr), key: key, value: str(h, "v"))
            XCTAssertEqual(key.cellRC.pointee, 1, "weak key not retained")
            justFree(h, m)
            XCTAssertEqual(key.cellRC.pointee, 1)
            justFree(h, key)
            assertBack(h, b, "weakMap")
        }
    }

    func testIterRecordAndRegExpAndBuffers() {
        withHeap { h in
            let b = base(h)
            let it = justNewIterRecordObject(h, proto: nil, class: .iteratorHelper, kind: JustIterHelperKind.flatMap)
            let r = justIterRecord(it.objPtr)
            r.pointee.iterator = justNewObjectValue(h, proto: nil)
            r.pointee.inner = justNewObjectValue(h, proto: nil); r.pointee.innerAlive = true
            var items = [str(h, "x"), str(h, "y")]
            items.withUnsafeBufferPointer { justIterRecordSetItems(h, r, $0.baseAddress!, 2) }
            justIterRecordClearInner(h, r)
            XCTAssertFalse(r.pointee.innerAlive)
            justFree(h, it)

            let src = str(h, "a+"), fl = str(h, "g")
            let re = justNewRegExpObject(h, proto: nil, source: src, flagsText: fl, flagBits: JustRegExpFlag.global,
                                         compiled: malloc(16), compiledBytes: 16)
            XCTAssertEqual(justRegExpRecord(re.objPtr).pointee.flagBits, 2)
            let s = str(h, "subject")
            justDup(re); 
            let ri = justNewRegExpIterator(h, proto: nil, regexp: re, string: s, global: true, unicode: false)
            justFree(h, ri)
            justFree(h, re)

            let bytes = malloc(64)
            let buf = justNewBufferObject(h, proto: nil, class: .arrayBuffer, data: bytes, byteLength: 64)
            let v = justNewViewObject(h, proto: nil, class: JustClass.uint8Array.rawValue, buffer: buf.objPtr, byteOffset: 8, length: 16, lengthTracking: false)
            XCTAssertEqual(buf.objPtr.pointee.rc, 2)
            justFree(h, buf)
            XCTAssertEqual(justViewRecord(v.objPtr).pointee.buffer.pointee.rc, 1)
            justFree(h, v)                                          // frees the view, then the buffer and its bytes
            var freed = 0
            let ext = justNewBufferObject(h, proto: nil, class: .sharedArrayBuffer, data: malloc(8), byteLength: 8, maxByteLength: 8,
                                          dealloc: { d, _, _ in free(d) }, opaque: nil)
            XCTAssertEqual(justBufferRecord(ext.objPtr).pointee.flags & (JustBufferFlag.shared | JustBufferFlag.external | JustBufferFlag.resizable), 14)
            justBufferDetach(justBufferRecord(ext.objPtr)); freed += 1
            XCTAssertEqual(justBufferRecord(ext.objPtr).pointee.byteLength, 0)
            justFree(h, ext)
            assertBack(h, b, "records")
        }
    }

    func testWeakRefAndFinReg() {
        withHeap { h in
            let b = base(h)
            let t = justNewObjectValue(h, proto: nil)
            let w = justNewWeakRef(h, proto: nil, target: t)
            XCTAssertEqual(t.cellRC.pointee, 1)
            XCTAssertTrue(justWeakRefTarget(w.objPtr).bits == t.bits)
            justFree(h, w)
            let cb = justNewObjectValue(h, proto: nil)
            let fr = justNewFinRegObject(h, proto: nil, cleanup: cb)
            let rec = justFinRegRecord(fr.objPtr)
            for i in 0..<9 { justFinRegAdd(h, rec, target: t.bits, held: str(h, "held\(i)"), token: 0) }
            XCTAssertEqual(rec.pointee.count, 9)
            justFinRegRemoveAt(h, rec, 3)
            XCTAssertEqual(rec.pointee.count, 8)
            justFree(h, fr)
            justFree(h, t)
            assertBack(h, b, "weakref/finreg")
        }
    }

    func testChurnDoesNotLeak() {
        withHeap { h in
            let b = base(h)
            for _ in 0..<2000 {
                let m = justNewMapObject(h, proto: nil, class: .map)
                for k in 0..<10 { justMapSet(h, justMapTable(m.objPtr), key: str(h, "key\(k)"), value: justNewObjectValue(h, proto: nil)) }
                let p = justNewPromiseObject(h, proto: nil)
                let rec = justPromiseRecord(p.objPtr)
                justPromiseAddReaction(h, rec, JustReaction(onFulfilled: m, onRejected: .undefined, resultPromise: .undefined, contData: .undefined, cont: nil))
                justPromiseAddReaction(h, rec, JustReaction(onFulfilled: .undefined, onRejected: justDupped(m), resultPromise: .undefined, contData: .undefined, cont: nil))
                justFree(h, p)
            }
            assertBack(h, b, "churn")
        }
    }
}
