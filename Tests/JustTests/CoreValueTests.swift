// CoreValueTests — CORE-01: values, cells, the iterative free (D7) and the size-class allocator.
// Ports the ownership intent of JeffJS's FreedValueConformance / RefcountLeakTests / RefcountLeftovers
// (no value freed while referenced, nothing left behind) onto Just's records, plus the number and
// equality edge cases of language/types and typeof checked against jsc.

import XCTest
@testable import Just

final class CoreValueTests: XCTestCase {
    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }

    // MARK: numbers and predicates (language/types)

    func testNumberNormalisation() {
        XCTAssertEqual(justNumber(3).bits, JustValue.int(3).bits)
        XCTAssertTrue(justNumber(-0.0).isDouble)                         // -0 is not an int
        XCTAssertTrue(justNumber(0.0).isInt)
        XCTAssertTrue(justNumber(2147483647).isInt)
        XCTAssertTrue(justNumber(2147483648).isDouble)
        XCTAssertTrue(justNumber(-2147483648).isInt)
        XCTAssertTrue(justNumber(-2147483649).isDouble)
        XCTAssertTrue(justNumber(1.5).isDouble)
        XCTAssertEqual(justNumber(.nan).bits, 0x7FF8_0000_0000_0000)
        XCTAssertTrue(justNumberFromInt64(Int64(Int32.max) + 1).isDouble)
        XCTAssertTrue(justNumberFromInt64(-5).isInt)
        XCTAssertTrue(justNumberFromUInt32(0x7FFF_FFFF).isInt)
        XCTAssertTrue(justNumberFromUInt32(0x8000_0000).isDouble)
        XCTAssertEqual(justNumberFromUInt32(0xFFFF_FFFF).dbl, 4294967295.0)
    }

    func testNaNsAreCanonical() {
        let weird = Double(bitPattern: 0xFFFF_FFFF_FFFF_FFFF)            // would alias tagSymbol if boxed raw
        XCTAssertTrue(JustValue.double(weird).isDouble)
        XCTAssertEqual(JustValue.double(weird).bits, 0x7FF8_0000_0000_0000)
        XCTAssertEqual(JustValue.double(-.nan).bits, 0x7FF8_0000_0000_0000)
        XCTAssertTrue(JustValue.double(.infinity).isNumber)
        XCTAssertTrue(JustValue.double(-.infinity).isDouble)             // -Infinity = 0xFFF0..., below tagInt
        XCTAssertFalse(JustValue.double(-.infinity).isCell)
    }

    func testToInt32() {
        let cases: [(Double, Int32)] = [
            (0, 0), (-0.0, 0), (1.9, 1), (-1.9, -1), (2147483648, -2147483648), (4294967296, 0), (4294967297, 1),
            (-2147483649, 2147483647), (.nan, 0), (.infinity, 0), (-.infinity, 0), (1e20, 1661992960),
            (-1e20, -1661992960), (4294967295.5, -1), (9007199254740993, 0), (1.7976931348623157e308, 0),
        ]
        for (d, e) in cases { XCTAssertEqual(justDoubleToInt32(d), e, "ToInt32(\(d))") }
    }

    func testToBoolean() {
        XCTAssertFalse(justToBoolean(.undefined)); XCTAssertFalse(justToBoolean(.null))
        XCTAssertFalse(justToBoolean(.falseValue)); XCTAssertTrue(justToBoolean(.trueValue))
        XCTAssertFalse(justToBoolean(.int(0))); XCTAssertTrue(justToBoolean(.int(-1)))
        XCTAssertFalse(justToBoolean(.double(0))); XCTAssertFalse(justToBoolean(.double(-0.0)))
        XCTAssertFalse(justToBoolean(.double(.nan))); XCTAssertTrue(justToBoolean(.double(.infinity)))
        XCTAssertTrue(justToBoolean(.double(-.infinity))); XCTAssertTrue(justToBoolean(.double(5e-324)))
        withHeap { h in
            let e = justNewString(h, ""), s = justNewString(h, "0")
            XCTAssertFalse(justToBoolean(e)); XCTAssertTrue(justToBoolean(s))
            let o = justNewObjectValue(h, proto: nil)
            XCTAssertTrue(justToBoolean(o))
            justFree(h, e); justFree(h, s); justFree(h, o)
        }
    }

    func testEqualityFamilies() {
        let nan = JustValue.double(.nan), z = JustValue.double(0), nz = JustValue.double(-0.0)
        XCTAssertTrue(justSameValue(nan, nan)); XCTAssertFalse(justSameValue(z, nz))
        XCTAssertTrue(justSameValueZero(z, nz)); XCTAssertTrue(justSameValueZero(nan, nan))
        XCTAssertFalse(justStrictEquals(nan, nan)); XCTAssertTrue(justStrictEquals(z, nz))
        XCTAssertTrue(justStrictEquals(.int(0), nz)); XCTAssertFalse(justSameValue(.int(0), nz))
        XCTAssertTrue(justSameValue(.int(7), .double(7)))               // D6: two encodings, one number
        XCTAssertFalse(justStrictEquals(.undefined, .null)); XCTAssertTrue(justStrictEquals(.null, .null))
        XCTAssertFalse(justStrictEquals(.int(1), .trueValue))
        XCTAssertFalse(justSameValue(.undefined, .uninitialized))
        withHeap { h in
            let a = justNewString(h, "abc"), b = justNewString(h, "abc"), c = justNewString(h, "abd")
            XCTAssertTrue(justStrictEquals(a, b)); XCTAssertFalse(justStrictEquals(a, c))
            XCTAssertTrue(justSameValue(a, b)); XCTAssertFalse(justSameValueZero(a, .int(1)))
            let o1 = justNewObjectValue(h, proto: nil), o2 = justNewObjectValue(h, proto: nil)
            XCTAssertTrue(justStrictEquals(o1, o1)); XCTAssertFalse(justStrictEquals(o1, o2))
            for v in [a, b, c, o1, o2] { justFree(h, v) }
        }
    }

    func testTypeofKinds() {
        withHeap { h in
            let o = justNewObjectValue(h, proto: nil)
            let f = justNewNative(h, { _, _, _, _, _ in JustValue.undefined.bits }, name: justAtom(h, "f"), length: 0)
            let s = justNewString(h, "s")
            // jsc: undefined object boolean number number number string function object
            let got = [JustValue.undefined, .null, .trueValue, .int(1), .double(1.5), .double(.nan), s, f, o]
                .map { justTypeofKind(h, $0).rawValue }
            XCTAssertEqual(got, [0, 1, 2, 3, 3, 3, 4, 5, 1])
            XCTAssertEqual(JustTypeof.symbol.rawValue, 6); XCTAssertEqual(JustTypeof.bigint.rawValue, 7)
            XCTAssertEqual(justTypeofKind(h, .double(-.infinity)), .number)
            XCTAssertEqual(justTypeofKind(h, .symbol(UnsafeMutablePointer(bitPattern: 0x2000)!)), .symbol)
            XCTAssertEqual(justTypeofKind(h, .bigint(UnsafeMutablePointer(bitPattern: 0x3000)!)), .bigint)
            for v in [s, f, o] { justFree(h, v) }
        }
    }

    // MARK: dup / free

    func testDupFreeCountsAndImmediates() {
        withHeap { h in
            let before = h.pointee.liveObjects
            let o = justNewObjectValue(h, proto: nil)
            XCTAssertEqual(o.cellRC.pointee, 1)
            justDup(o); justDup(o)
            XCTAssertEqual(o.cellRC.pointee, 3)
            XCTAssertEqual(justDupped(o).bits, o.bits)
            justFree(h, o); justFree(h, o); justFree(h, o)
            XCTAssertEqual(h.pointee.liveObjects, before + 1)          // one reference left
            justFree(h, o)
            XCTAssertEqual(h.pointee.liveObjects, before)
            for v in [JustValue.undefined, .null, .int(5), .double(1.5), .trueValue, .exception, .uninitialized] {
                justDup(v); justFree(h, v)                                // no-ops: no cell behind them
            }
            let s = justNewString(h, "not a shared table cell")
            justDup(s); XCTAssertEqual(s.cellRC.pointee, 2)
            justFree(h, s); justFree(h, s)
        }
    }

    func testImmortalCellsNeverReachZero() {
        withHeap { h in
            let s = justNewString(h, "immortal")
            s.cellRC.pointee = justImmortalRC
            for _ in 0..<1000 { justFree(h, s) }
            XCTAssertEqual(s.cellRC.pointee, justImmortalRC - 1000)
            XCTAssertEqual(String(describing: justStringUnits(h, s).count), "8")   // still readable
            s.cellRC.pointee = 1
            justFree(h, s)
        }
    }

    // MARK: the iterative free (D7)

    /// head -> o -> o -> ... : `n` objects each owning the next in slot 0.
    private func makeChain(_ h: JustHeapPtr, _ n: Int) -> JustValue {
        let atom = justAtom(h, "next")
        var tail = JustValue.null
        for _ in 0..<n {
            let o = justNewObject(h, proto: nil)
            justSetOwn(h, o, atom, tail)
            tail = .obj(o)
        }
        return tail
    }

    func testFreeingAMillionLinkChainDoesNotRecurse() {
        withHeap { h in
            let base = h.pointee.liveObjects
            let head = makeChain(h, 1_000_000)
            XCTAssertEqual(h.pointee.liveObjects, base + 1_000_000)
            justFree(h, head)                                           // would overflow the stack if recursive
            XCTAssertEqual(h.pointee.liveObjects, base)
            XCTAssertNil(h.pointee.freeWork)
            XCTAssertFalse(h.pointee.freeDraining)
        }
    }

    func testFreeWideAndSharedGraph() {
        withHeap { h in
            let base = h.pointee.liveObjects
            // A diamond: root -> a, b; a -> shared; b -> shared. shared dies exactly once.
            let shared = justNewObjectValue(h, proto: nil)
            let a = justNewObject(h, proto: nil), b = justNewObject(h, proto: nil), root = justNewObject(h, proto: nil)
            justSetOwn(h, a, justAtom(h, "s"), justDupped(shared))
            justSetOwn(h, b, justAtom(h, "s"), shared)
            justSetOwn(h, root, justAtom(h, "a"), .obj(a))
            justSetOwn(h, root, justAtom(h, "b"), .obj(b))
            XCTAssertEqual(shared.cellRC.pointee, 2)
            justFree(h, .obj(root))
            XCTAssertEqual(h.pointee.liveObjects, base)
            // 200 properties (out-of-line slot block), each its own object and string.
            let big = justNewObject(h, proto: nil)
            for i in 0..<200 {
                justSetOwn(h, big, justAtom(h, "p\(i)"), i % 2 == 0 ? justNewObjectValue(h, proto: nil) : justNewString(h, "v\(i)"))
            }
            XCTAssertEqual(h.pointee.liveObjects, base + 101)
            justFree(h, .obj(big))
            XCTAssertEqual(h.pointee.liveObjects, base)
        }
    }

    func testOverwritingAPropertyReleasesTheOldValue() {
        withHeap { h in
            let base = h.pointee.liveObjects
            let o = justNewObject(h, proto: nil)
            let k = justAtom(h, "k")
            justSetOwn(h, o, k, justNewObjectValue(h, proto: nil))
            XCTAssertEqual(h.pointee.liveObjects, base + 2)
            justSetOwn(h, o, k, .int(1))
            XCTAssertEqual(h.pointee.liveObjects, base + 1)
            justFree(h, .obj(o))
            XCTAssertEqual(h.pointee.liveObjects, base)
        }
    }

    // A host class whose finalize frees a value kept in payload word a: nested frees reached through
    // `finalize` must park on the worklist too (a chain of 300k such objects, then a Map-like fan-out).
    func testChainThroughFinalizersDoesNotRecurse() {
        withHeap { h in
            var info = JustClassInfo()
            info.flags = [.hasPayload]
            info.finalize = { hp, op in
                let h = hp.assumingMemoryBound(to: JustHeap.self)
                let p = op.assumingMemoryBound(to: JustObject.self)
                justFree(h, JustValue(bits: p.pointee.a))
            }
            let cls = justRegisterHostClass(h, info)
            let base = h.pointee.liveObjects
            var tail = JustValue.undefined
            for _ in 0..<300_000 {
                tail = justNewWithPayload(h, proto: nil, class: cls, a: tail.bits, b: 0)
            }
            XCTAssertEqual(h.pointee.liveObjects, base + 300_000)
            justFree(h, tail)
            XCTAssertEqual(h.pointee.liveObjects, base)
            XCTAssertFalse(h.pointee.freeDraining)
        }
    }

    func testFreedObjectRecordsAreReused() {
        withHeap { h in
            let o = justNewObject(h, proto: nil)
            let addr = o
            justFree(h, .obj(o))
            let o2 = justNewObject(h, proto: nil)
            XCTAssertEqual(o2, addr)                                    // LIFO free list
            justFree(h, .obj(o2))
        }
    }

    func testDeepListInJS() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let h = rt.heap
        let base = h.pointee.liveObjects
        let r = ctx.eval(source: """
            var head = null;
            for (var i = 0; i < 400000; i++) head = {next: head, v: i};
            var n = 0; for (var p = head; p; p = p.next) n++;
            head = null; p = null;
            n;
            """, filename: "<t>")
        if r.isException { XCTFail("threw \(ctx.string(of: ctx.takeException()) ?? "?")") }
        XCTAssertEqual(ctx.string(of: r), "400000")
        XCTAssertEqual(h.pointee.liveObjects, base)                     // the whole chain died in the assignment
        let c = ctx.eval(source: """
            var total = 0;
            for (var i = 0; i < 1000; i++) { var f = function(x) { return x + i; }; total += f(1); f = null; }
            total;
            """, filename: "<t>")
        if c.isException { XCTFail("threw \(ctx.string(of: ctx.takeException()) ?? "?")") }
        XCTAssertEqual(ctx.string(of: c), String(1000 + 999 * 1000 / 2))
        rt.teardown()
    }

    // MARK: size-class allocator

    func testSizeClassMapping() {
        let expect: [(Int, Int, Int)] = [(1, 5, 16), (16, 5, 16), (17, 0, 32), (32, 0, 32), (33, 6, 48), (48, 6, 48),
                                         (49, 1, 64), (64, 1, 64), (65, 7, 96), (96, 7, 96), (97, 2, 128), (128, 2, 128),
                                         (129, 3, 256), (256, 3, 256), (257, 4, 512), (512, 4, 512)]
        for (bytes, cls, size) in expect {
            XCTAssertEqual(justSizeClass(bytes), cls, "class of \(bytes)")
            XCTAssertEqual(justSizeClassSize(cls), size)
        }
        XCTAssertEqual(justSizeClass(513), -1)
        XCTAssertEqual(justSizeClass(1 << 20), -1)
        // the slot blocks share lists with the same-sized records
        for cap: UInt32 in [4, 8, 16, 32, 64] { XCTAssertEqual(justSizeClassSize(justSlotClass(cap)), Int(cap) * 8) }
    }

    func testAllocRecyclesAndAccountsBytes() {
        withHeap { h in
            let b0 = h.pointee.bytes
            for bytes in [10, 16, 24, 40, 64, 80, 120, 200, 500, 512, 513, 4096] {
                let p = justAlloc(h, bytes: bytes)
                XCTAssertEqual(UInt(bitPattern: p) % 16, 0)
                memset(p, 0xAB, bytes)                                  // the whole request is usable
                justDealloc(h, p, bytes: bytes)
                if bytes <= 512 {
                    let q = justAlloc(h, bytes: bytes)                  // same class: the freed block comes back
                    XCTAssertEqual(q, p)
                    justDealloc(h, q, bytes: bytes)
                }
            }
            XCTAssertEqual(h.pointee.bytes, b0)
            // a slot block and a same-sized record are one pool
            let blk = justAllocSlots(h, 8)
            justReleaseSlots(h, blk, 8)
            XCTAssertEqual(justAlloc(h, bytes: 60), UnsafeMutableRawPointer(blk))
        }
    }

    func testHeapDestroyReleasesPooledBlocks() {
        // Leaves blocks in every class's free list; justHeapDestroy must walk them all (leaks show under malloc debugging).
        withHeap { h in
            var ps: [(UnsafeMutableRawPointer, Int)] = []
            for bytes in [16, 32, 48, 64, 96, 128, 256, 512] { ps.append((justAlloc(h, bytes: bytes), bytes)) }
            for (p, b) in ps { justDealloc(h, p, bytes: b) }
        }
    }
}
