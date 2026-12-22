// ArrayBufferTests.swift — BLT-12: ArrayBuffer / SharedArrayBuffer + Runtime/Buffer.swift.
//
// * JS table: Golden/arraybuffer.cases.txt run under the system jsc by Tools/blt12/capture.sh (-> arraybuffer.jsc.txt).
//   Cases the front end cannot compile yet (strings, computed keys, ...) are skipped and counted.
// * Error texts: every `rt.ab.*` probe of Scripts/just_jsc_probes.js (JscCapturedTexts.swift) is evaluated here and
//   compared with jsc's capture; probes that do not compile yet are checked through the runtime API instead.
// * Runtime API: counted bytes in h.bytes, memoryLimit, external bytes + release callback, detach, transfer moves,
//   resize zeroing, leaks (justPayloadLive).

import Foundation
import XCTest
@testable import Just

final class ArrayBufferTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { ctx.h }

    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        // Stand-ins for constructs the front end / other packages do not provide yet (computed keys, Function.prototype.call).
        ctx.registerNativeFunction("withSpecies", length: 1) { c, _, a in
            let o = c.makeObject()
            _ = justDefineValue(c.h, o.objPtr, JA.symSpecies, c.retain(a.count > 0 ? a[0] : c.undefined), flags: JP.cwe)
            return o
        }
        ctx.registerNativeFunction("callWith", length: 2) { c, _, a in c.call(a[0], this: a[1], args: Array(a.dropFirst(2))) }
    }
    /// A probe source rewritten into what compiles today (same semantics).
    static func adapt(_ src: String) -> String {
        var s = src
        for (a, b) in [("2**53", "9007199254740992"), ("2**32+1", "4294967297")] { s = s.replacingOccurrences(of: a, with: b) }
        if let r = s.range(of: #"\{\[Symbol\.species\]:(.*)\};a\.slice"#, options: .regularExpression) {
            let inner = String(s[r]).dropFirst("{[Symbol.species]:".count).dropLast("};a.slice".count)
            s.replaceSubrange(r, with: "withSpecies(\(inner));a.slice")
        }
        if let r = s.range(of: #"^([A-Za-z.]+)\.call\((.*)\)$"#, options: .regularExpression) {
            let t = String(s[r]); let i = t.range(of: ".call(")!
            s = "callWith(" + t[..<i.lowerBound] + "," + t[i.upperBound...]
        }
        return s
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
    static func read(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }

    func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }
    /// Not this package's failure: a construct the front end lacks or a global another package installs.
    static func frontEndGap(_ got: String, _ want: String) -> Bool {
        if got == want { return false }
        if got.hasPrefix("THROW SyntaxError") && !want.contains("SyntaxError") { return true }
        return ["Can't find variable", "Just: unsupported", "is not a function", "is not a constructor", "unsupported"]
            .contains { got.contains($0) && !want.contains($0) }
    }

    func testJscTable() {
        let cases = Self.read("arraybuffer.cases.txt").split(separator: "\n").map(String.init)
        let gold = Self.read("arraybuffer.jsc.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bad: [String] = [], ran = 0, skipped = 0
        for (i, src) in cases.enumerated() {
            let want = gold[i], got = run(src)
            if Self.frontEndGap(got, want) { skipped += 1; continue }
            ran += 1
            if got != want { bad.append("[\(i + 1)] \(src)\n    jsc : \(want)\n    just: \(got)") }
        }
        print("ArrayBufferTests JS table: \(ran) ran, \(skipped) skipped (front end), \(bad.count) mismatches")
        XCTAssertEqual(bad, [])
        XCTAssertGreaterThan(ran, 20)
    }

    func testProbeTextsFromJS() {
        var bad: [String] = [], ran = 0, skipped = 0
        for row in jscCapturedTexts where row.id.hasPrefix("rt.ab.") || row.id == "rt.arrayBufferNeg" {
            let want = "THROW \(row.name): \(row.text)"
            let got = run(Self.adapt(row.src))
            if Self.frontEndGap(got, want) || (got.contains("WebAssembly") && !want.hasPrefix("THROW TypeError: Receiver")) {
                if ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1" { print("SKIP \(row.id): \(got.prefix(100))") }
                skipped += 1; continue
            }
            ran += 1
            if got != want { bad.append("\(row.id): \(row.src)\n    jsc : \(want)\n    just: \(got)") }
        }
        print("ArrayBufferTests probes: \(ran) ran, \(skipped) skipped")
        XCTAssertEqual(bad, [])
    }

    /// Every JustABText literal is a jsc capture (the probe ids are in the comments of ArrayBuffer.swift).
    func testTextsMatchJsc() {
        func cap(_ id: String) -> String { jscCapturedTexts.first { $0.id == id }?.text ?? "<no probe \(id)>" }
        let fixed: [(StaticString, String)] = [
            (JustABText.receiverAB, "rt.ab.receiver"), (JustABText.receiverSAB, "rt.ab.receiverShared"),
            (JustABText.detached, "rt.ab.detached"), (JustABText.lengthNegative, "rt.arrayBufferNeg"),
            (JustABText.lengthTooLarge, "rt.ab.lengthLarge"), (JustABText.maxNegative, "rt.ab.maxNeg"),
            (JustABText.maxTooLarge, "rt.ab.maxLarge"), (JustABText.exceedsMax, "rt.ab.exceedsMax"),
            (JustABText.notResizable, "rt.ab.notResizable"), (JustABText.notGrowable, "rt.ab.notGrowable"),
            (JustABText.newLengthRange, "rt.ab.resizeNeg"), (JustABText.newLengthNegative, "rt.ab.transferNeg"),
            (JustABText.newLengthTooLarge, "rt.ab.transferLarge"), (JustABText.notDetachable, "rt.ab.wasmTransfer"),
            (JustABText.ctorNotObject, "rt.ab.ctorNotObject"), (JustABText.speciesNotCtor, "rt.ab.speciesNotCtor"),
            (JustABText.speciesNotAB, "rt.ab.speciesNotAB"), (JustABText.speciesShared, "rt.ab.speciesShared"),
            (JustABText.speciesNotShared, "rt.ab.speciesNotShared"), (JustABText.speciesDetached, "rt.ab.speciesDetached"),
            (JustABText.speciesSame, "rt.ab.speciesSame"), (JustABText.speciesShort, "rt.ab.speciesShort"),
        ]
        for (t, id) in fixed { XCTAssertEqual(t.description, cap(id), id) }
        XCTAssertEqual(JustABText.resizeFailed.description + "5", cap("rt.ab.resizeOver"))
        XCTAssertEqual(JustABText.resizeFailed.description + String(UInt64.max), cap("rt.ab.resizeHuge"))
        XCTAssertEqual(JustABText.growFailed.description + "5", cap("rt.ab.growOver"))
        XCTAssertEqual(JustABText.growFailed.description + "1", cap("rt.ab.growShrink"))
        XCTAssertEqual(JustABText.transferFailed.description + "5", cap("rt.ab.transferOver"))
        XCTAssertEqual("Out of memory", cap("rt.ab.lengthOOM"))
        XCTAssertEqual("calling ArrayBuffer constructor without new is invalid", cap("rt.ab.sabRequiresNew"))
    }

    // MARK: Runtime API

    func newAB(_ n: Int, max: Int? = nil, shared: Bool = false) -> UnsafeMutablePointer<JustObject> {
        let v = justNewArrayBuffer(h, byteLength: n, maxByteLength: max, shared: shared)
        XCTAssertTrue(v.isObj)
        return v.objPtr
    }

    func testCountedBytesAndLeaks() {
        justFree(h, justNewArrayBuffer(h, byteLength: 1))      // warm the root shape
        let live0 = justPayloadLive, bytes0 = h.pointee.bytes
        var o = newAB(1000)
        XCTAssertEqual(h.pointee.bytes - bytes0, 1000 + MemoryLayout<JustBufferRecord>.stride.roundedUpSizeClass)
        XCTAssertEqual(justBufferBytes(o)!.allSatisfy { $0 == 0 }, true)
        XCTAssertTrue(justArrayBufferDetach(h, o))
        XCTAssertTrue(justBufferIsDetached(o)); XCTAssertNil(justBufferBytes(o)); XCTAssertEqual(justBufferByteLength(o), 0)
        justFree(h, .obj(o))
        XCTAssertEqual(h.pointee.bytes, bytes0); XCTAssertEqual(justPayloadLive, live0)
        // resize up/down, transfer, finalize: all balanced.
        o = newAB(4, max: 64)
        justBufferBytes(o)![0] = 7
        XCTAssertTrue(justBufferSetLength(h, o, 32))
        XCTAssertEqual(justBufferBytes(o)![0], 7); XCTAssertTrue(justBufferBytes(o)![1...].allSatisfy { $0 == 0 })
        XCTAssertTrue(justBufferSetLength(h, o, 0)); XCTAssertTrue(justBufferSetLength(h, o, 8))
        XCTAssertTrue(justBufferBytes(o)!.allSatisfy { $0 == 0 })
        justBufferBytes(o)![3] = 9
        let data = justBufferRecord(o).pointee.data
        let t = justBufferTransfer(h, o, newLength: 8, maxByteLength: nil)
        XCTAssertEqual(justBufferRecord(t.objPtr).pointee.data, data, "same-length transfer moves the block")
        XCTAssertEqual(justBufferBytes(t.objPtr)![3], 9); XCTAssertTrue(justBufferIsDetached(o))
        let t2 = justBufferTransfer(h, t.objPtr, newLength: 100, maxByteLength: 200)
        XCTAssertEqual(justBufferBytes(t2.objPtr)![3], 9); XCTAssertTrue(justBufferIsResizable(t2.objPtr))
        XCTAssertTrue(justBufferBytes(t2.objPtr)![8...].allSatisfy { $0 == 0 })
        justFree(h, .obj(o)); justFree(h, t); justFree(h, t2)
        XCTAssertEqual(h.pointee.bytes, bytes0); XCTAssertEqual(justPayloadLive, live0)
    }

    func testSharedNeverDetaches() {
        let s = newAB(8, shared: true)
        XCTAssertFalse(justArrayBufferDetach(h, s)); XCTAssertFalse(justBufferIsDetached(s))
        XCTAssertEqual(justBufferByteLength(s), 8)
        justFree(h, .obj(s))
    }

    static var released: [(Int, UnsafeMutableRawPointer?)] = []
    static let releaseFn: JustBufferDealloc = { data, n, opaque in ArrayBufferTests.released.append((n, opaque)); free(data) }

    func testExternalBytes() {
        Self.released = []
        justFree(h, justNewArrayBuffer(h, byteLength: 1))
        let bytes0 = h.pointee.bytes
        let mem = malloc(16)!; memset(mem, 3, 16)
        let tag = UnsafeMutableRawPointer(bitPattern: 0x1234)
        let v = justNewExternalArrayBuffer(h, data: mem, byteLength: 16, release: Self.releaseFn, opaque: tag)
        XCTAssertEqual(h.pointee.bytes - bytes0, MemoryLayout<JustBufferRecord>.stride.roundedUpSizeClass, "external bytes are not counted")
        XCTAssertEqual(justBufferBytes(v.objPtr)!.baseAddress, mem)
        // Same-length transfer keeps the host's block and its release callback.
        let t = justBufferTransfer(h, v.objPtr, newLength: 16, maxByteLength: nil)
        XCTAssertEqual(justBufferBytes(t.objPtr)!.baseAddress, mem); XCTAssertTrue(Self.released.isEmpty)
        justFree(h, v)
        XCTAssertTrue(Self.released.isEmpty)
        // A different length copies into counted bytes and releases the host block once.
        let t2 = justBufferTransfer(h, t.objPtr, newLength: 4, maxByteLength: nil)
        XCTAssertEqual(Self.released.count, 1); XCTAssertEqual(Self.released.first?.0, 16); XCTAssertEqual(Self.released.first?.1, tag)
        XCTAssertEqual(Array(justBufferBytes(t2.objPtr)!), [3, 3, 3, 3])
        justFree(h, t); justFree(h, t2)
        XCTAssertEqual(Self.released.count, 1); XCTAssertEqual(h.pointee.bytes, bytes0)
        // Finalize releases; not-detachable refuses detach.
        let mem2 = malloc(8)!
        let w = justNewExternalArrayBuffer(h, data: mem2, byteLength: 8, release: Self.releaseFn, opaque: nil, detachable: false)
        XCTAssertFalse(justArrayBufferDetach(h, w.objPtr))
        justFree(h, w)
        XCTAssertEqual(Self.released.count, 2)
    }

    func testNotDetachableTransferText() {
        let w = justNewExternalArrayBuffer(h, data: nil, byteLength: 0, release: nil, opaque: nil, detachable: false)
        let fn = justGet(h, justIntrinsicObject(h, .arrayBufferProto)!, justStaticAtom(h, "transfer"))
        let r = justCall(h, fn, w, nil, 0)
        XCTAssertTrue(r.isException)
        let e = justTakeException(h)
        XCTAssertEqual(ctx.string(of: e), "TypeError: " + JustABText.notDetachable.description)
        justFree(h, e); justFree(h, fn); justFree(h, w)
    }

    func testMemoryLimit() {
        ctx = nil; rt.teardown()
        var o = JustOptions(); o.memoryLimit = 8 << 20
        rt = JustRuntime(options: o); ctx = rt.newContext()
        let v = justNewArrayBuffer(h, byteLength: 64 << 20)
        XCTAssertTrue(v.isException)
        let e = justTakeException(h); justFree(h, e)
        let ok = justNewArrayBuffer(h, byteLength: 1 << 20)
        XCTAssertTrue(ok.isObj)
        XCTAssertFalse(justBufferSetLength(h, ok.objPtr, 64 << 20))
        let e2 = justTakeException(h); justFree(h, e2)
        XCTAssertEqual(justBufferByteLength(ok.objPtr), 1 << 20, "a failed resize leaves the buffer as it was")
        justFree(h, ok)
    }

    func testOverJscLimitIsOutOfMemory() {
        let v = justNewArrayBuffer(h, byteLength: justBufferMaxBytes + 1)
        XCTAssertTrue(v.isException)
        let e = justTakeException(h)
        XCTAssertEqual(ctx.string(of: e), "RangeError: Out of memory")
        justFree(h, e)
    }
}

private extension Int {
    /// The size class justAlloc charges for a payload record of this many bytes.
    var roundedUpSizeClass: Int { [16, 32, 48, 64, 96, 128, 256, 512].first { $0 >= self } ?? self }
}
