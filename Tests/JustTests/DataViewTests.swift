// DataViewTests.swift — BLT-14: DataView.
//
// * JS table: Golden/dataview.cases.txt run under the system jsc by Tools/blt14/capture.sh (-> dataview.jsc.txt):
//   constructor check order (byteOffset / prototype / byteLength / detached / range), detach and resize during the
//   argument conversions, length-tracking views over resizable / growable buffers, endianness of every type,
//   NaN canonicalization, Float16 rounding, ToBigInt conversions, brand checks, property shapes.
// * Error texts: every `rt.dv.*` probe of Scripts/just_jsc_probes.js is evaluated here and compared with the capture;
//   every JustDVText literal is checked against its probe.
// * Runtime API: leaks (justPayloadLive), view queries.

import Foundation
import XCTest
@testable import Just

final class DataViewTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { ctx.h }

    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }

    /// Lines (1-based) of dataview.cases.txt waiting for another package (value = what Just gives until then).
    static let pending: [Int: (prefix: String, now: String, who: String)] = [:]
    /// Lines where the spec (25.3.2.1) and iOS 27 JSC agree and macOS 26 jsc (the capture) does not: the buffer checks
    /// and both ToIndex calls come before GetPrototypeFromConstructor. Values: Tools/smoke/ios_capture.sh (iOS 27.1 simulator).
    static let iosOverJsc: [Int: (prefix: String, ios: String, why: String)] = [
        14: ("var b=new ArrayBuffer(1); b.transfer(); new DataView(b, 5)", "THROW TypeError: Buffer is already detached",
             "25.3.2.1: detached / range / brand before the prototype"),
        62: ("var b=new ArrayBuffer(1); b.transfer(); new DataView(b, 0, -", "THROW TypeError: Buffer is already detached",
             "25.3.2.1: detached / range / brand before the prototype"),
        68: ("var log=[]; var b=new ArrayBuffer(4); var nt=function(){}.bi", "o,l,Length out of range of buffer",
             "25.3.2.1: detached / range / brand before the prototype"),
        69: ("var log=[]; var nt=function(){}.bind(); Object.definePropert", "Expected ArrayBuffer for the first argument.",
             "25.3.2.1: detached / range / brand before the prototype"),
        70: ("var log=[]; var b=new ArrayBuffer(4); b.transfer(); var nt=f", "Buffer is already detached",
             "25.3.2.1: detached / range / brand before the prototype"),
    ]

    func testJscTable() {
        let cases = ArrayBufferTests.read("dataview.cases.txt").split(separator: "\n").map(String.init)
        let gold = ArrayBufferTests.read("dataview.jsc.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bad: [String] = [], ran = 0, skipped: [String] = []
        for (i, src) in cases.enumerated() {
            var want = gold[i]
            if let d = Self.iosOverJsc[i + 1] {
                XCTAssertTrue(src.hasPrefix(d.prefix), "iosOverJsc line \(i + 1) moved")
                want = d.ios
            }
            if let p = Self.pending[i + 1] {
                XCTAssertTrue(src.hasPrefix(p.prefix), "pending line \(i + 1) moved")
                want = p.now
            }
            let got = run(src)
            if ArrayBufferTests.frontEndGap(got, want) { skipped.append("[\(i + 1)] \(got.prefix(90))"); continue }
            ran += 1
            if got != want { bad.append("[\(i + 1)] \(src)\n    want: \(want)\n    just: \(got)") }
        }
        print("DataViewTests JS table: \(ran) ran, \(skipped.count) skipped (front end / other packages), \(bad.count) mismatches")
        if ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1" { skipped.forEach { print("SKIP " + $0) } }
        XCTAssertEqual(bad, [])
        XCTAssertGreaterThan(ran, 150)
    }

    func testProbeTextsFromJS() {
        var bad: [String] = [], ran = 0
        for row in jscCapturedTexts where row.id.hasPrefix("rt.dv.") {
            let want = "THROW \(row.name): \(row.text)"
            let got = run(row.src)
            ran += 1
            if got != want { bad.append("\(row.id): \(row.src)\n    jsc : \(want)\n    just: \(got)") }
        }
        XCTAssertEqual(bad, [])
        XCTAssertEqual(ran, 21)
    }

    /// Every JustDVText literal (and each JustTAText literal DataView shares) is a jsc capture.
    func testTextsMatchJsc() {
        func cap(_ id: String) -> String { jscCapturedTexts.first { $0.id == id }?.text ?? "<no probe \(id)>" }
        typealias D = JustDVText
        typealias T = JustTAText
        let fixed: [(StaticString, String)] = [
            (D.noArguments, "rt.dv.noArgs"), (D.notBuffer, "rt.dv.notBuffer"), (D.lengthNegative, "rt.dv.lengthNeg"),
            (D.lengthTooLarge, "rt.dv.lengthLarge"), (D.receiver, "rt.dv.receiver"), (D.receiver, "rt.dv.receiverSet"),
            (D.bounds, "rt.dv.bounds"), (D.bounds, "rt.dv.boundsSet"),
            (T.offsetNegative, "rt.dv.offsetNeg"), (T.offsetTooLarge, "rt.dv.offsetLarge"),
            (T.offsetNegative, "rt.dv.indexNeg"), (T.offsetTooLarge, "rt.dv.indexLarge"),
            (T.offsetExceeds, "rt.dv.offsetExceeds"), (T.lengthOutOfRange, "rt.dv.lengthRange"),
            (T.bufferDetached, "rt.dv.detachedCtor"), (T.detached, "rt.dv.detached"), (T.detached, "rt.dv.detachedLength"),
        ]
        for (t, id) in fixed { XCTAssertEqual(t.description, cap(id), id) }
        for (n, id) in [("buffer", "rt.dv.getterBuffer"), ("byteLength", "rt.dv.getterByteLength"),
                        ("byteOffset", "rt.dv.getterByteOffset")] {
            XCTAssertEqual(D.getterPrefix.description + n + D.getterSuffix.description, cap(id), id)
        }
        XCTAssertEqual(D.getterNames.map { $0.description }, ["buffer", "byteLength", "byteOffset"])
        XCTAssertEqual(justThrowRequiresNewText("DataView"), cap("rt.dv.requiresNew"))
    }
    private func justThrowRequiresNewText(_ n: String) -> String { "calling \(n) constructor without new is invalid" }

    // MARK: Runtime API

    func testViewQueries() {
        let b = justNewArrayBuffer(h, byteLength: 8, maxByteLength: 16)
        XCTAssertTrue(b.isObj)
        let p = justIntrinsicObject(h, .dataViewProto)
        let fixed = justNewViewObject(h, proto: p, class: JustClass.dataView.rawValue, buffer: b.objPtr, byteOffset: 2,
                                      length: 4, lengthTracking: false)
        let track = justNewViewObject(h, proto: p, class: JustClass.dataView.rawValue, buffer: b.objPtr, byteOffset: 2,
                                      length: 0, lengthTracking: true)
        XCTAssertTrue(justIsBufferView(fixed))
        XCTAssertEqual(justDVLen(fixed.objPtr), 4)
        XCTAssertEqual(justDVLen(track.objPtr), 6)
        XCTAssertTrue(justBufferSetLength(h, b.objPtr, 16))
        XCTAssertEqual(justDVLen(fixed.objPtr), 4)
        XCTAssertEqual(justDVLen(track.objPtr), 14)
        XCTAssertTrue(justBufferSetLength(h, b.objPtr, 5))
        XCTAssertEqual(justDVLen(fixed.objPtr), -1)
        XCTAssertEqual(justDVLen(track.objPtr), 3)
        XCTAssertTrue(justBufferSetLength(h, b.objPtr, 1))
        XCTAssertEqual(justDVLen(track.objPtr), -1)
        justFree(h, fixed); justFree(h, track); justFree(h, b)
    }

    func testNoLeaks() {
        _ = run("new DataView(new ArrayBuffer(1)); 0")
        let live0 = justPayloadLive
        for src in [
            "var d=new DataView(new ArrayBuffer(16), 4); d.setBigInt64(0, -5n, true); d.getBigUint64(0, true); d.setFloat16(8, 1.5); d.getFloat16(8)",
            "var b=new ArrayBuffer(8,{maxByteLength:16}); var v=new DataView(b); b.resize(16); v.setFloat64(8, 1); v.byteLength",
            "try { new DataView(new ArrayBuffer(2), 0, 9) } catch (e) { e.message }",
            "var b2=new ArrayBuffer(8); var w=new DataView(b2); try { w.setInt8(0, {valueOf(){ b2.transfer(); return 1 }}) } catch (e) { e.message }",
            "class D extends DataView {}; var x=new D(new SharedArrayBuffer(4), 1); x.byteLength",
        ] { _ = run(src) }
        _ = run("d=b=v=b2=w=x=undefined; 0")
        _ = rt.collectGarbage()
        XCTAssertEqual(justPayloadLive, live0)
    }
}
