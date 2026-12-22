// StringTests.swift — CORE-03: string cells, ropes, builder, tables.
// Ports of JeffJS StringCodeUnitPointerTests / StringConcatConformance / LoneSurrogateConformance at the cell API level.
import XCTest
@testable import Just

final class JustStringTests: XCTestCase {
    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }
    private func units(_ h: JustHeapPtr, _ v: JustValue) -> [UInt16] {
        let u = justStringUnits(h, v); return (0..<u.count).map { u[$0] }
    }
    private func str(_ h: JustHeapPtr, _ units: [UInt16]) -> JustValue {
        units.withUnsafeBufferPointer { justNewStringUTF16(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
    }
    private func ascii(_ h: JustHeapPtr, _ s: String) -> JustValue { justNewString(h, s) }

    // MARK: StringCodeUnitPointerTests

    func testEveryCreatorHoldsItsUnits() {
        withHeap { h in
            func chk(_ v: JustValue, _ want: [UInt16], wide: Bool, _ l: String) {
                XCTAssertEqual(units(h, v), want, l)
                let u = justStringUnits(h, v)
                if want.isEmpty { return }
                XCTAssertEqual(u.utf16 != nil, wide, l); XCTAssertEqual(u.latin1 != nil, !wide, l)
                justFree(h, v)
            }
            chk(ascii(h, ""), [], wide: false, "empty")
            chk(ascii(h, "a"), [97], wide: false, "one")
            chk(ascii(h, "caf\u{e9}"), [99, 97, 102, 0xE9], wide: false, "latin1")
            chk(ascii(h, "\u{3b1}\u{3b2}\u{3b3}"), [0x3b1, 0x3b2, 0x3b3], wide: true, "greek")
            chk(ascii(h, "a\u{1F600}b"), [97, 0xD83D, 0xDE00, 98], wide: true, "pair")
            chk(str(h, [0x3b1, 0x41]), [0x3b1, 0x41], wide: true, "utf16")
            let big = String(repeating: "xy", count: 5000)
            chk(ascii(h, big), Array(big.utf16), wide: false, "long")
            let cell = justAllocString(h, kind: JustStringKind.latin1, 17)
            XCTAssertEqual(cell.pointee.length, 17); XCTAssertEqual(cell.pointee.capacity, 17)
            free(cell)
        }
    }

    /// PERF-STRING-METHODS: 9 to 24 payload bytes use 48-byte blocks, 25 to 40 use 64-byte blocks; both lists are
    /// bounded, a memory limit bypasses them, contents and heap accounting are those of a malloc'd cell.
    func testMidStringsReuseStorageWithinTheHeapBudget() {
        withHeap { h in
            let before = h.pointee.bytes
            let both = JustStringFlag.shortBlock | JustStringFlag.midBlock
            func block(_ v: JustValue) -> UInt8 { v.strPtr.pointee.flags & both }
            let texts = (0..<200).map { String(format: "field-%06d", $0) }                       // 12 bytes
            let lines = (0..<200).map { String(format: "  Name%04d, 17 , city12 ,tag%04d ", $0, $0) }   // 33 bytes
            var cells: [JustValue] = []
            for t in texts { cells.append(ascii(h, t)) }
            for t in lines { cells.append(ascii(h, t)) }
            #if DEBUG
            if !h.pointee.useMalloc {
                XCTAssertEqual(block(cells[0]), JustStringFlag.midBlock)
                XCTAssertEqual(block(cells[200]), both)
                for (n, want) in [(8, JustStringFlag.shortBlock), (9, JustStringFlag.midBlock), (24, JustStringFlag.midBlock),
                                  (25, both), (40, both), (41, 0)] {
                    let v = ascii(h, String(repeating: "q", count: n))
                    XCTAssertEqual(block(v), want, "\(n) bytes")
                    XCTAssertEqual(units(h, v), Array(repeating: 113, count: n))
                    justFree(h, v)
                }
                let wide = (0..<13).map { UInt16(0x4E00 + $0) }                                   // 26 bytes
                let w = str(h, wide)
                XCTAssertEqual(block(w), both); XCTAssertEqual(units(h, w), wide)
                let w12 = str(h, Array(wide.prefix(12))), w21 = str(h, wide + wide.prefix(8))     // 24 and 42 bytes
                XCTAssertEqual(block(w12), JustStringFlag.midBlock); XCTAssertEqual(block(w21), 0)
                justFree(h, w); justFree(h, w12); justFree(h, w21)
            }
            #endif
            for (i, v) in cells.enumerated() {
                XCTAssertEqual(units(h, v), Array((i < 200 ? texts[i] : lines[i - 200]).utf16))
                justFree(h, v)
            }
            #if DEBUG
            if !justPoisonEnabled && !h.pointee.useMalloc {
                XCTAssertGreaterThanOrEqual(h.pointee.midStrings.count48, 200)        // every freed block is kept
                XCTAssertGreaterThanOrEqual(h.pointee.midStrings.count64, 200)
            }
            #endif
            // PERF-SHORT-STRING-POOL: both lists stop at 256 KiB; what is freed beyond that goes back to malloc
            XCTAssertEqual(JustMidStringCache.maxBlocks48 * 48 + JustMidStringCache.maxBlocks64 * 64 <= 512 << 10, true)
            var many: [JustValue] = []
            for i in 0..<(JustMidStringCache.maxBlocks48 + 300) { many.append(ascii(h, String(format: "row-%08d", i))) }       // 12 bytes
            for i in 0..<(JustMidStringCache.maxBlocks64 + 300) { many.append(ascii(h, String(format: "a longer row, number %08d", i))) }   // 29 bytes
            XCTAssertEqual(units(h, many[0]), Array("row-00000000".utf16))
            XCTAssertEqual(units(h, many[many.count - 1]), Array(String(format: "a longer row, number %08d", JustMidStringCache.maxBlocks64 + 299).utf16))
            for v in many { justFree(h, v) }
            #if DEBUG
            if !justPoisonEnabled && !h.pointee.useMalloc {
                XCTAssertEqual(h.pointee.midStrings.count48, JustMidStringCache.maxBlocks48)
                XCTAssertEqual(h.pointee.midStrings.count64, JustMidStringCache.maxBlocks64)
                // the next round takes its blocks from the lists
                let again = (0..<1000).map { ascii(h, String(format: "row-%08d", $0)) }
                XCTAssertEqual(h.pointee.midStrings.count48, JustMidStringCache.maxBlocks48 - 1000)
                XCTAssertEqual(units(h, again[999]), Array("row-00000999".utf16))
                for v in again { justFree(h, v) }
                XCTAssertEqual(h.pointee.midStrings.count48, JustMidStringCache.maxBlocks48)
            }
            #endif
            XCTAssertLessThanOrEqual(h.pointee.midStrings.count48, JustMidStringCache.maxBlocks48)
            XCTAssertLessThanOrEqual(h.pointee.midStrings.count64, JustMidStringCache.maxBlocks64)
            // a reused block starts from a fresh header: no stale hash, atom, length or contents
            let a = ascii(h, "first-string-here"); _ = justStringHash(h, a)
            justFree(h, a)
            let b = ascii(h, "other-text")
            XCTAssertEqual(units(h, b), Array("other-text".utf16))
            XCTAssertEqual(b.strPtr.pointee.flags & JustStringFlag.hashValid, 0)
            XCTAssertEqual(b.strPtr.pointee.atom, 0); XCTAssertEqual(b.strPtr.pointee.rc, 1)
            justFree(h, b)
            let c48 = h.pointee.midStrings.count48, c64 = h.pointee.midStrings.count64
            h.pointee.memoryLimit = before + 1_000_000
            let limited = ascii(h, "under-a-memory-limit")
            XCTAssertEqual(block(limited), 0)
            justFree(h, limited)
            XCTAssertEqual(h.pointee.midStrings.count48, c48); XCTAssertEqual(h.pointee.midStrings.count64, c64)
            h.pointee.memoryLimit = 0
            XCTAssertEqual(h.pointee.bytes, before)
        }
    }

    func testShortStringsReuseStorageWithinTheHeapBudget() {
        withHeap { h in
            let before = h.pointee.bytes
            var cells: [JustValue] = []
            for i in 0..<200 {
                cells.append(ascii(h, String(format: "v%05d", i)))
            }
            for (i, v) in cells.enumerated() {
                XCTAssertEqual(units(h, v), Array(String(format: "v%05d", i).utf16))
                justFree(h, v)
            }
            #if DEBUG
            if !justPoisonEnabled && !h.pointee.useMalloc {
                XCTAssertEqual(h.pointee.shortStrings.count, JustShortStringCache.maxBlocks)
            }
            #endif
            XCTAssertLessThanOrEqual(h.pointee.shortStrings.count, JustShortStringCache.maxBlocks)
            let cached = h.pointee.shortStrings.count
            h.pointee.memoryLimit = before + 1_000_000
            let limited = ascii(h, "limit")
            XCTAssertEqual(limited.strPtr.pointee.flags & JustStringFlag.shortBlock, 0)
            justFree(h, limited)
            XCTAssertEqual(h.pointee.shortStrings.count, cached)
            h.pointee.memoryLimit = 0
            let wide = [UInt16(0x4E2D), 0xD800, 0x4E00]
            let value = wide.withUnsafeBufferPointer { justNewStringUTF16(h, $0.baseAddress!, $0.count) }
            XCTAssertEqual(units(h, value), wide)
            justFree(h, value)
            XCTAssertEqual(h.pointee.bytes, before)
        }
    }

    func testHeaderLayoutAndRopeCell() {
        XCTAssertEqual(MemoryLayout<JustString>.size, 24)
        XCTAssertEqual(justRopeCellBytes, 48)
    }

    func testInPlaceAppendOnUniqueAccumulator() {
        withHeap { h in
            var acc = ascii(h, "ab")
            var want: [UInt16] = [97, 98]
            for i in 0..<200 {
                let piece = "chunk\(i)"
                acc = justConcat(h, acc, ascii(h, piece)); want += Array(piece.utf16)
                XCTAssertEqual(acc.strPtr.pointee.kind, JustStringKind.latin1)
            }
            XCTAssertEqual(units(h, acc), want)
            // geometric growth: far fewer reallocations than appends
            var moves = 0
            var p = acc.strPtr
            for _ in 0..<1000 { acc = justConcat(h, acc, ascii(h, "z")); if acc.strPtr != p { moves += 1; p = acc.strPtr } }
            XCTAssertLessThan(moves, 20)
            acc = justConcat(h, acc, ascii(h, ""))
            acc = justConcat(h, acc, ascii(h, "\u{3c9}"))            // widens
            XCTAssertEqual(acc.strPtr.pointee.kind, JustStringKind.utf16)
            XCTAssertEqual(units(h, acc).count, want.count + 1001)
            XCTAssertEqual(units(h, acc).last, 0x3c9)
            for i in 0..<50 { acc = justConcat(h, acc, i & 1 == 0 ? ascii(h, "zz") : str(h, [0x3b1])) }
            XCTAssertEqual(units(h, acc).count, want.count + 1001 + 75)
            justFree(h, acc)
            // empty accumulators of either width
            var e = justConcat(h, justEmptyString(h), ascii(h, "q")); XCTAssertEqual(units(h, e), [113]); justFree(h, e)
            e = justConcat(h, justEmptyString(h), str(h, [0x3b1])); XCTAssertEqual(units(h, e), [0x3b1]); justFree(h, e)
            // self append: rc 2, builds a fresh value
            let d = ascii(h, String(repeating: "abc", count: 20))
            let r = justConcat(h, justDupped(d), justDupped(d))
            justFree(h, d)
            XCTAssertEqual(units(h, r).count, 120)
            justFree(h, r)
        }
    }

    // MARK: StringConcatConformance — a string value never changes after it is made

    func testCopyThenAppendKeepsTheCopy() {
        withHeap { h in
            var a = justNewStringASCII(h, "")
            for i in 0..<200 { a = justConcat(h, a, ascii(h, "ab\(i);")) }
            let n = justStringLength(a)
            let b0 = justDupped(a)                                  // b = a (rc 2)
            let b = justConcat(h, b0, ascii(h, "z"))
            XCTAssertEqual(justStringLength(a), n)
            XCTAssertEqual(justStringLength(b), n + 1)
            XCTAssertEqual(Array(units(h, b).dropLast()), units(h, a))
            let c = justConcat(h, justDupped(a), ascii(h, "tail")), d = justConcat(h, justDupped(a), ascii(h, "tail"))
            XCTAssertTrue(justStringEquals(h, c, d))
            XCTAssertEqual(justStringLength(a), n)
            XCTAssertTrue(justStringEquals(h, a, a))
            for v in [a, b, c, d] { justFree(h, v) }
        }
    }

    func testSharedHolderKeepsItsValue() {
        withHeap { h in
            var l = justNewStringASCII(h, "")
            for i in 0..<200 { l = justConcat(h, l, ascii(h, "ab\(i)")) }
            let n = justStringLength(l)
            let held = justDupped(l)                                // property / array / closure holder
            l = justConcat(h, l, ascii(h, "q"))
            l = justConcat(h, l, ascii(h, "r"))
            XCTAssertEqual(justStringLength(held), n)
            XCTAssertEqual(justStringLength(l), n + 2)
            justFree(h, held); justFree(h, l)
        }
    }

    func testInternedAndImmortalNeverAppendInPlace() {
        withHeap { h in
            let t = justTypeofString(h, .int(1))                    // "number", immortal, rc huge
            let r = justConcat(h, justDupped(t), ascii(h, " of things"))
            XCTAssertEqual(justToSwiftString(h, t), "number")
            XCTAssertEqual(justToSwiftString(h, r), "number of things")
            // a fresh rc == 1 cell flagged interned must not grow in place either
            let x = ascii(h, "internedcell")
            x.strPtr.pointee.flags |= JustStringFlag.interned
            let y = justConcat(h, justDupped(x), ascii(h, "!!"))
            XCTAssertNotEqual(y.strPtr, x.strPtr)
            XCTAssertEqual(justToSwiftString(h, x), "internedcell")
            x.strPtr.pointee.flags &= ~JustStringFlag.interned
            justFree(h, x); justFree(h, y); justFree(h, r); justFree(h, t)
        }
    }

    func testWideCharactersAppendedToAccumulatorAndSharedCopy() {
        withHeap { h in
            var l = justNewStringASCII(h, "")
            for _ in 0..<300 { l = justConcat(h, l, ascii(h, "ab")) }
            let n = justStringLength(l)
            let a = justDupped(l)
            l = justConcat(h, l, ascii(h, "\u{e9}\u{4e2d}"))
            let b = justConcat(h, justDupped(a), str(h, [0xD83D, 0xDE00]))
            XCTAssertEqual(justStringLength(a), n)
            XCTAssertTrue(units(h, a).allSatisfy { $0 < 256 })
            XCTAssertEqual(units(h, l)[n + 1], 0x4e2d)
            XCTAssertEqual(justStringLength(b), n + 2); XCTAssertEqual(units(h, b)[n], 0xD83D)
            for v in [a, b, l] { justFree(h, v) }
        }
    }

    func testBuildingLongStringsStaysLinear() {
        withHeap { h in
            let t0 = Date()
            var s = justNewStringASCII(h, ""), o = justNewStringASCII(h, "")
            for _ in 0..<200_000 { s = justConcat(h, s, ascii(h, "abc")); o = justConcat(h, o, justCharString(h, 0x78)) }
            XCTAssertEqual(justStringLength(s), 600_000); XCTAssertEqual(justStringLength(o), 200_000)
            XCTAssertLessThan(Date().timeIntervalSince(t0), 5)
            justFree(h, s); justFree(h, o)
        }
    }

    // MARK: ropes

    func testRopesFlattenLazilyAndCorrectly() {
        withHeap { h in
            let a = ascii(h, String(repeating: "A", count: 40)), b = ascii(h, String(repeating: "B", count: 40))
            let r = justConcat(h, justDupped(a), justDupped(b))      // a shared -> rope
            XCTAssertEqual(r.strPtr.pointee.kind, JustStringKind.rope)
            XCTAssertTrue(justStringIsRope(r))
            XCTAssertEqual(justStringLength(r), 80)
            XCTAssertEqual(justToSwiftString(h, r), String(repeating: "A", count: 40) + String(repeating: "B", count: 40))
            XCTAssertFalse(justStringIsRope(r))                      // flat cache now
            XCTAssertNil(justRopeLeft(r.strPtr))
            XCTAssertEqual(a.strPtr.pointee.rc, 1)                   // children released by the flatten
            justFree(h, a); justFree(h, b); justFree(h, r)
        }
    }

    func testDeepRopesFlattenAndFreeWithoutRecursion() {
        withHeap { h in
            let seed = ascii(h, String(repeating: "x", count: 40))
            var l = justDupped(seed)
            var right = justDupped(seed)
            for i in 0..<300_000 {
                let piece = ascii(h, String(repeating: "L", count: 33))   // >= 32 so no flat copy
                l = justConcat(h, justDupped(l), piece)                  // l shared: never in place
                if i % 3 == 0 { justFree(h, l); l = justDupped(seed); continue }
            }
            // left-deep chain of 100k and right-deep chain of 100k
            var ld = justDupped(seed), rd = justDupped(seed)
            for _ in 0..<100_000 {
                ld = justConcat(h, justDupped(ld), justDupped(seed))
                rd = justConcat(h, justDupped(seed), justDupped(rd))
            }
            XCTAssertEqual(justStringLength(ld), 40 * 100_001)
            XCTAssertEqual(ld.strPtr.pointee.kind, JustStringKind.rope)
            let u = justStringUnits(h, ld), w = justStringUnits(h, rd)
            XCTAssertEqual(u.count, 4_000_040); XCTAssertEqual(w.count, 4_000_040)
            XCTAssertEqual(memcmp(u.latin1!, w.latin1!, u.count), 0)
            // free an unflattened deep rope
            var deep = justDupped(seed)
            for _ in 0..<200_000 { deep = justConcat(h, justDupped(deep), justDupped(seed)) }
            justFree(h, deep)
            justFree(h, l); justFree(h, right); right = .undefined
            justFree(h, ld); justFree(h, rd); justFree(h, seed)
        }
    }

    func testMixedWidthRope() {
        withHeap { h in
            let a = ascii(h, String(repeating: "a", count: 40))
            let w = str(h, Array(repeating: 0x4e2d, count: 40))
            let r = justConcat(h, justConcat(h, justDupped(a), justDupped(w)), justDupped(a))
            XCTAssertTrue(justStringIsRope(r))
            let u = units(h, r)
            XCTAssertEqual(u.count, 120)
            XCTAssertEqual(u[0], 97); XCTAssertEqual(u[40], 0x4e2d); XCTAssertEqual(u[119], 97)
            justFree(h, a); justFree(h, w); justFree(h, r)
        }
    }

    func testConcatTooLongThrowsRangeError() {
        withHeap { h in
            // two ropes that claim 2^30 units each: build via header surgery on small cells
            let a = ascii(h, String(repeating: "a", count: 40))
            a.strPtr.pointee.length = UInt32(1 << 30); a.strPtr.pointee.capacity = UInt32(1 << 30)
            let b = justDupped(a)
            let r = justConcat(h, a, b)
            XCTAssertTrue(r.isException)
            justFree(h, justTakeException(h))
            XCTAssertEqual(h.pointee.exception.bits, JustValue.undefined.bits)
            // (the fake cells were freed via justFree; their length lie never exposed units)
        }
    }

    // MARK: lone surrogates / UTF-8

    func testLoneSurrogatesSurvive() {
        withHeap { h in
            let s = str(h, [0x61, 0xD800, 0x62])
            XCTAssertEqual(justStringLength(s), 3)
            XCTAssertEqual(units(h, s), [0x61, 0xD800, 0x62])
            let u8 = justToSwiftString(h, s)
            XCTAssertEqual(u8, "a\u{FFFD}b")                         // host boundary repairs
            XCTAssertEqual(justStringUTF8Length(s.strPtr), 5)
            let w = justConcat(h, justDupped(s), str(h, [0xDC00]))
            XCTAssertEqual(units(h, w), [0x61, 0xD800, 0x62, 0xDC00])
            // equals the string made by code unit
            let lone = str(h, [0xD800])
            XCTAssertTrue(justStringEquals(h, lone, str(h, [0xD800])))
            // reversed pair and two highs stay separate; adjacent concat of high+low is the pair (same units)
            let pair = justConcat(h, str(h, [0xD83D]), str(h, [0xDE00]))
            XCTAssertTrue(justStringEquals(h, pair, ascii(h, "\u{1F600}")))
            XCTAssertEqual(justStringUTF8Length(pair.strPtr), 4)
            for v in [s, w, pair] { justFree(h, v) }
        }
    }

    func testUTF8RoundTripAndWTF8() {
        withHeap { h in
            for t in ["", "plain", "h\u{e9}llo w\u{f6}rld", "\u{20AC}uro", "a\u{1F600}b\u{10FFFF}"] {
                let v = ascii(h, t)
                XCTAssertEqual(justToSwiftString(h, v), t)
                let n = justStringUTF8Length(v.strPtr)
                XCTAssertEqual(n, t.utf8.count)
                var buf = [UInt8](repeating: 0, count: n + 1)
                XCTAssertEqual(justStringWriteUTF8(v.strPtr, into: &buf), n)
                XCTAssertEqual(Array(buf.prefix(n)), Array(t.utf8))
                justFree(h, v)
            }
            // WTF-8 lone surrogate ED A0 80 -> D800; bad bytes -> FFFD
            let bytes: [UInt8] = [0x61, 0xED, 0xA0, 0x80, 0xFF, 0x62]
            let v = bytes.withUnsafeBufferPointer { justNewStringUTF8(h, $0.baseAddress!, $0.count) }
            XCTAssertEqual(units(h, v), [0x61, 0xD800, 0xFFFD, 0x62])
            justFree(h, v)
            var b = JustStringBuilder(h)
            let more: [UInt8] = Array("x\u{e9}\u{1F600}".utf8)
            more.withUnsafeBufferPointer { b.append(utf8: $0.baseAddress!, $0.count) }
            let r = b.finish()
            XCTAssertEqual(justToSwiftString(h, r), "x\u{e9}\u{1F600}")
            justFree(h, r)
        }
    }

    // MARK: equality, order, hash, substring

    func testEqualityCompareHashAcrossKindsAndRopes() {
        withHeap { h in
            let a = ascii(h, "caf\u{e9}-long-enough-for-a-rope-xxxxxxxxxxxx")
            let b = str(h, Array("caf\u{e9}-long-enough-for-a-rope-xxxxxxxxxxxx".utf16))     // same text, UTF-16 storage
            XCTAssertTrue(justStringEquals(h, a, b))
            XCTAssertEqual(justStringHash(h, a), justStringHash(h, b))
            XCTAssertEqual(justStringCompare(h, a, b), 0)
            let q = ascii(h, String(repeating: "q", count: 33))
            let r = justConcat(h, justDupped(q), justDupped(a))
            let r2 = justConcat(h, justDupped(q), justDupped(b))
            XCTAssertTrue(justStringIsRope(r))
            XCTAssertTrue(justStringEquals(h, r, r2))
            XCTAssertEqual(justStringHash(h, r), justStringHash(h, r2))
            XCTAssertEqual(justStringCompare(h, ascii(h, "abc"), ascii(h, "abd")), -1)
            XCTAssertEqual(justStringCompare(h, ascii(h, "abc"), ascii(h, "ab")), 1)
            XCTAssertEqual(justStringCompare(h, ascii(h, "\u{e9}"), str(h, [0x3b1])), -1)       // code-unit order, not locale
            XCTAssertEqual(justStringCompare(h, str(h, [0xFFFF]), str(h, [0xD83D, 0xDE00])), 1)  // unit order: FFFF > D83D
            XCTAssertFalse(justStringEquals(h, ascii(h, "abc"), ascii(h, "abd")))
            XCTAssertTrue(justStringEqualsASCII(ascii(h, "typeof"), "typeof"))
        }
    }

    func testSubstringAndCharCache() {
        withHeap { h in
            let s = str(h, Array("ab\u{3b1}cdef".utf16))
            let t = justSubstring(h, s, 3, 6)
            XCTAssertEqual(units(h, t), Array("cde".utf16))
            XCTAssertNotNil(justStringUnits(h, t).latin1)               // narrowed
            XCTAssertEqual(justSubstring(h, s, 2, 2).strPtr, justEmptyString(h).strPtr)
            let one = justSubstring(h, s, 1, 2)
            XCTAssertEqual(one.strPtr, justCharString(h, 0x62).strPtr)  // shared one-unit cell
            XCTAssertEqual(justSubstring(h, s, 0, 7).strPtr, s.strPtr)  // whole string: same cell
            justFree(h, s); justFree(h, s)
        }
    }

    func testArrayIndexDetection() {
        withHeap { h in
            XCTAssertEqual(justStringArrayIndex(ascii(h, "0")), 0)
            XCTAssertEqual(justStringArrayIndex(ascii(h, "4294967294")), 4294967294)
            XCTAssertNil(justStringArrayIndex(ascii(h, "4294967295")))
            XCTAssertNil(justStringArrayIndex(ascii(h, "01")))
            XCTAssertNil(justStringArrayIndex(ascii(h, "-1")))
            XCTAssertNil(justStringArrayIndex(ascii(h, "1.5")))
            XCTAssertNil(justStringArrayIndex(ascii(h, "")))
            XCTAssertEqual(justStringArrayIndex(ascii(h, "123456")), 123456)
        }
    }

    // MARK: builder

    func testBuilder() {
        withHeap { h in
            var b = JustStringBuilder(h, capacity: 4)
            b.append(ascii: "hello"); b.append(unit: 0x20); b.append(latin1: [0x77, 0x6F], 2)
            b.append(int: -123); b.append(unit: 0x2C); b.append(number: 1.5); b.append(unit: 0x2C); b.append(number: 1e21)
            b.append(unit: 0x20); b.append(unit: 0x3b1)                              // widens
            b.append(unit: 0x78, repeating: 3); b.append(codePoint: 0x1F600)
            let v = ascii(h, "tail")
            b.append(string: v)
            let r = b.finish()
            XCTAssertEqual(justToSwiftString(h, r), "hello wo-123,1.5,1e+21 \u{3b1}xxx\u{1F600}tail")
            // spare capacity: a unique result appends in place
            if r.strPtr.pointee.capacity > r.strPtr.pointee.length {
                let p = r.strPtr
                let r2 = justConcat(h, r, ascii(h, "!"))
                XCTAssertEqual(r2.strPtr, p)
                justFree(h, r2)
            } else { justFree(h, r) }
            var e = JustStringBuilder(h); XCTAssertEqual(e.finish().strPtr, justEmptyString(h).strPtr)
            var one = JustStringBuilder(h); one.append(unit: 0x41); XCTAssertEqual(one.finish().strPtr, justCharString(h, 0x41).strPtr)
            var d = JustStringBuilder(h); d.append(ascii: "gone"); d.discard()
            // a long builder: 1M units
            var big = JustStringBuilder(h, capacity: 1)
            for i in 0..<1_000_000 { big.append(unit: UInt16(0x30 + i % 10)) }
            let bv = big.finish()
            XCTAssertEqual(justStringLength(bv), 1_000_000)
            XCTAssertEqual(justStringUnits(h, bv)[999_999], 0x39)
            justFree(h, bv)
        }
    }

    // MARK: tables, numbers

    func testTablesTypeofAndNumbers() {
        withHeap { h in
            func ty(_ v: JustValue) -> String { let s = justTypeofString(h, v); defer { justFree(h, s) }; return justToSwiftString(h, s)! }
            XCTAssertEqual(ty(.undefined), "undefined"); XCTAssertEqual(ty(.null), "object")
            XCTAssertEqual(ty(.trueValue), "boolean"); XCTAssertEqual(ty(.int(3)), "number"); XCTAssertEqual(ty(.double(1.5)), "number")
            XCTAssertEqual(ty(ascii(h, "s")), "string")
            XCTAssertEqual(justTypeofString(h, .int(1)).strPtr, justTypeofString(h, .double(2.5)).strPtr)   // interned
            XCTAssertTrue(justTypeofString(h, .int(1)).strPtr.pointee.flags & JustStringFlag.interned != 0)
            XCTAssertEqual(justIntString(h, 7).strPtr, justIntString(h, 7).strPtr)
            func num(_ d: Double) -> String { let s = justNumberString(h, d); defer { justFree(h, s) }; return justToSwiftString(h, s)! }
            let cases: [(Double, String)] = [(0, "0"), (-0.0, "0"), (1, "1"), (-1, "-1"), (123456, "123456"), (1.5, "1.5"), (0.1, "0.1"),
                (-2147483648, "-2147483648"), (2147483647, "2147483647"), (2147483648, "2147483648"), (1e21, "1e+21"),
                (1e-7, "1e-7"), (123456789012345680000, "123456789012345680000"), (.nan, "NaN"), (.infinity, "Infinity"),
                (-.infinity, "-Infinity"), (5e-324, "5e-324"), (1.7976931348623157e308, "1.7976931348623157e+308"), (0.000001, "0.000001"), (100, "100")]
            for (d, s) in cases { XCTAssertEqual(num(d), s, "\(d)") }
            XCTAssertEqual(justToSwiftString(h, justIntString(h, Int32.min)), "-2147483648")
            XCTAssertEqual(justToSwiftString(h, justIntString(h, -5)), "-5")
        }
    }

    // MARK: case and normalization

    func testCaseAndNormalize() {
        withHeap { h in
            func up(_ s: String) -> String { let v = ascii(h, s), r = justStringCaseMap(h, v, upper: true); defer { justFree(h, v); justFree(h, r) }; return justToSwiftString(h, r)! }
            func lo(_ s: String) -> String { let v = ascii(h, s), r = justStringCaseMap(h, v, upper: false); defer { justFree(h, v); justFree(h, r) }; return justToSwiftString(h, r)! }
            XCTAssertEqual(up("hello"), "HELLO"); XCTAssertEqual(lo("HeLLo"), "hello")
            XCTAssertEqual(up("caf\u{e9}"), "CAF\u{c9}"); XCTAssertEqual(lo("\u{c0}\u{d7}\u{de}"), "\u{e0}\u{d7}\u{fe}")
            XCTAssertEqual(up("stra\u{df}e"), "STRASSE"); XCTAssertEqual(up("\u{ff}"), "\u{178}"); XCTAssertEqual(up("\u{b5}"), "\u{39c}")
            XCTAssertEqual(lo("\u{3a3}\u{391}\u{3a3}"), "\u{3c3}\u{3b1}\u{3c2}")
            XCTAssertEqual(up("\u{1F600}x"), "\u{1F600}X")
            let same = ascii(h, "abc"); let r = justStringCaseMap(h, same, upper: false)
            XCTAssertEqual(r.strPtr, same.strPtr)                                       // unchanged: same cell
            justFree(h, r); justFree(h, same)
            func nf(_ s: String, _ f: JustNormalizationForm) -> [UInt16] {
                let v = ascii(h, s), r = justStringNormalize(h, v, form: f); defer { justFree(h, v); justFree(h, r) }; return units(h, r)
            }
            XCTAssertEqual(nf("e\u{301}", .nfc), [0xE9]); XCTAssertEqual(nf("\u{e9}", .nfd), [0x65, 0x301])
            XCTAssertEqual(nf("\u{e9}", .nfc), [0xE9]); XCTAssertEqual(nf("\u{FB01}", .nfkc), [0x66, 0x69])
        }
    }

    func testPerFlatFreeRoundTrip() {
        withHeap { h in
            for _ in 0..<10_000 {
                let a = ascii(h, "some string value that is fairly long"), b = ascii(h, "\u{3b1} more text that is fairly long too")
                let r = justConcat(h, a, b)
                _ = justStringHash(h, r)
                justFree(h, r)
            }
        }
    }
}
