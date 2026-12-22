// TypedArrayTests.swift — BLT-13: %TypedArray%, the 12 typed array constructors, the integer-indexed exotic object,
// %ArrayIteratorPrototype%.
//
// * JS table: Golden/typedarray.cases.txt run under the system jsc by Tools/blt13/capture.sh (-> typedarray.jsc.txt):
//   conversion order, detach / resize during callbacks and argument conversions, resizable buffers and length-tracking
//   views, NaN canonicalization, Float16 rounding, sort comparator semantics, species, from/of, exotic [[Get]] ...
//   `specOverJsc` lists the lines where Just follows the spec and jsc does not (expected value = the spec's).
// * Error texts: every `rt.ta.*` probe of Scripts/just_jsc_probes.js is evaluated here and compared with the capture;
//   every JustTAText literal is checked against its probe.
// * Runtime API: Float16 codec, store encodings, leaks (justPayloadLive), exotic ops through the object API.

import Foundation
import XCTest
@testable import Just

final class TypedArrayTests: XCTestCase {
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

    func testLengthCacheAndIntegerStoresObserveViewChanges() {
        XCTAssertEqual(run("""
            (() => {
              const a = new Uint8ClampedArray(4), first = Object.getPrototypeOf(a);
              const common = Object.getPrototypeOf(first), original = Object.getOwnPropertyDescriptor(common, "length");
              const read = x => x.length, seen = [read(a), read(a)];
              Object.defineProperty(common, "length", {configurable:true, get() { return 91; }});
              seen.push(read(a));
              Object.defineProperty(common, "length", original);
              Object.defineProperty(first, "length", {configurable:true, value:17});
              seen.push(read(a)); delete first.length;
              Object.defineProperty(a, "length", {configurable:true, value:23});
              seen.push(read(a)); delete a.length;
              seen.push(read(a));
              for (const [i,v] of [-10, 500, 2.5, 3.5].entries()) a[i] = v;
              const signed = new Int8Array(2); signed[0] = 255; signed[1] = -129;
              return [seen.join(','), a.join(','), signed.join(',')].join('|');
            })()
            """), "4,4,91,17,23,4|0,255,2,4|-1,127")
    }

    /// Lines (1-based) of typedarray.cases.txt where the spec and jsc disagree; the value is the spec's result.
    static let specOverJsc: [Int: (prefix: String, spec: String, why: String)] = [
        63: ("(function(){ var t=new Int8Array(2); var o=Object.create(t); o[5]", "undefined,false",
             "10.4.5.5 [[Set]]: a foreign receiver with an invalid index returns true without defining (jsc defines on o)"),
        65: ("(function(){ var t=new Int8Array(2); var r={}; Reflect.set", "{\"0\":5}0",
             "10.4.5.5 [[Set]]: a foreign receiver goes to OrdinarySet (jsc writes the typed array)"),
        203: ("new BigUint64Array([2n**64n-1n]).indexOf(-1n)", "-1",
              "IsStrictlyEqual(-1n, 2^64-1n) is false (jsc compares the 64 raw bits)"),
        285: ("(function(){ var t=new Int8Array([1, 2, 3]); t.constructor={[Symbol.species]: function(n){ return new Int8Array(t.buffer, 1, n)",
              "1,1:1,1,1", "23.2.3.27 step 14.h: same-type slice is a forward byte loop (jsc memmoves)"),
        // 23.2.5.1 / 23.2.5.1.3 order (iOS 27 JSC gives these; macOS 26 jsc reads the prototype at another step
        // and checks alignment after the range, with other texts). Values: Tools/smoke/ios_capture.sh (iOS 27.1 simulator).
        85: ("(function(){ var log=''; function L(){ for (var j = 0; j < a", "length cannot be negative",
             "23.2.5.1: ToIndex(length) before the prototype; a buffer reads the prototype first"),
        86: ("(function(){ var log=''; function L(){ for (var j = 0; j < a", "prototype,byteOffset cannot be negative",
             "23.2.5.1: ToIndex(length) before the prototype; a buffer reads the prototype first"),
        95: ("new Int32Array(new ArrayBuffer(4), 6)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        96: ("new Int32Array(new ArrayBuffer(4), 9)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        97: ("new Int32Array(new ArrayBuffer(5), 1)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        98: ("new Int32Array(new ArrayBuffer(5), 9)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        102: ("new Int32Array(new ArrayBuffer(8), 2)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        103: ("new Int32Array(new ArrayBuffer(8), 1, 1)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        104: ("new Int32Array(new ArrayBuffer(3), 1, 1)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        105: ("new Int32Array(new ArrayBuffer(4), 1, 1)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
        111: ("new Int32Array(new ArrayBuffer(5, {maxByteLength: 16}), 1)", "THROW RangeError: byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0",
             "23.2.5.1.3 step 3: byteOffset modulo elementSize first (iOS 27 text)"),
    ]
    /// Lines waiting for another package (value = what Just gives until then).
    static let pending: [Int: (prefix: String, now: String, who: String)] = [:]
    func testJscTable() {
        let cases = ArrayBufferTests.read("typedarray.cases.txt").split(separator: "\n").map(String.init)
        let gold = ArrayBufferTests.read("typedarray.jsc.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bad: [String] = [], ran = 0, skipped: [String] = []
        for (i, src) in cases.enumerated() {
            var want = gold[i]
            if let d = Self.specOverJsc[i + 1] {
                XCTAssertTrue(src.hasPrefix(d.prefix), "specOverJsc line \(i + 1) moved")
                want = d.spec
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
        print("TypedArrayTests JS table: \(ran) ran, \(skipped.count) skipped (front end / other packages), \(bad.count) mismatches")
        if ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1" { skipped.forEach { print("SKIP " + $0) } }
        XCTAssertEqual(bad, [])
        XCTAssertGreaterThan(ran, 320)
    }

    func testProbeTextsFromJS() {
        var bad: [String] = [], ran = 0, skipped = 0
        for row in jscCapturedTexts where row.id.hasPrefix("rt.ta.") {
            // macOS 26 jsc's late alignment check; Just has the spec's (iOS 27 JSC: JustTAText.offsetModulo).
            let want = row.id == "rt.ta.notAligned" ? "THROW RangeError: \(JustTAText.offsetModulo)" : "THROW \(row.name): \(row.text)"
            let got = run(row.src)
            if ArrayBufferTests.frontEndGap(got, want) { skipped += 1; continue }
            ran += 1
            if got != want { bad.append("\(row.id): \(row.src)\n    jsc : \(want)\n    just: \(got)") }
        }
        print("TypedArrayTests probes: \(ran) ran, \(skipped) skipped")
        XCTAssertEqual(bad, [])
        XCTAssertGreaterThan(ran, 50)
    }

    /// Every JustTAText literal is a jsc capture (probe ids in the comments of TypedCore.swift).
    func testTextsMatchJsc() {
        func cap(_ id: String) -> String { jscCapturedTexts.first { $0.id == id }?.text ?? "<no probe \(id)>" }
        typealias T = JustTAText
        let fixed: [(StaticString, String)] = [
            (T.abstractCtor, "rt.ta.abstract"), (T.lengthNegative, "rt.ta.lengthNeg"), (T.lengthTooLarge, "rt.ta.lengthLarge"),
            (T.offsetNegative, "rt.ta.offsetNeg"), (T.offsetTooLarge, "rt.ta.offsetLarge"), (T.notAligned, "rt.ta.notAligned"),
            (T.notMultiple, "rt.ta.notMultiple"), (T.lengthOutOfRange, "rt.ta.lengthRange"), (T.offsetExceeds, "rt.ta.offsetExceeds"),
            (T.bufferDetached, "rt.ta.bufferDetached"), (T.contentNew, "rt.ta.contentNew"), (T.receiver, "rt.ta.receiver"),
            (T.receiverNotObject, "rt.ta.receiverPrim"), (T.detached, "rt.ta.detached"), (T.indexRange, "rt.ta.withRange"),
            (T.setOffsetNegative, "rt.ta.setOffsetNeg"), (T.setRange, "rt.ta.setRange"), (T.setContent, "rt.ta.setContent"),
            (T.setNoArgument, "rt.ta.setNoArg"), (T.fromThis, "rt.ta.fromThis"), (T.fromMap, "rt.ta.fromMap"),
            (T.fromIterator, "rt.ta.fromIter"), (T.fromShort, "rt.ta.fromShort"), (T.ofThis, "rt.ta.ofThis"),
            (T.ofShort, "rt.ta.ofShort"), (T.speciesNotTA, "rt.ta.speciesNotTA"), (T.speciesShort, "rt.ta.speciesShort"),
            (T.speciesShort, "rt.ta.speciesShortMap"), (T.speciesContent, "rt.ta.speciesContent"),
            (T.speciesNotCtor, "rt.ta.speciesNotCtor"), (T.ctorNotObject, "rt.ta.ctorNotObject"),
            (T.iteratorNotObject, "rt.ta.iterNotObject"), (T.arrayIteratorThis, "rt.ta.iterNextThis"),
            (T.storeCanonical, "rt.ta.defCanonical"), (T.storeCanonical, "rt.ta.defCanonicalNeg"),
        ]
        for (t, id) in fixed { XCTAssertEqual(t.description, cap(id), id) }
        let m = T.methodPrefix.description
        XCTAssertEqual(m + "forEach" + T.callbackSuffix.description, cap("rt.ta.callback"))
        XCTAssertEqual(m + "map" + T.callbackSuffix.description, cap("rt.ta.callbackMap"))
        XCTAssertEqual(m + "reduce" + T.reduceEmptySuffix.description, cap("rt.ta.reduceEmpty"))
        XCTAssertEqual(m + "reduceRight" + T.reduceEmptySuffix.description, cap("rt.ta.reduceRightEmpty"))
        XCTAssertEqual(m + "sort" + T.comparatorSuffix.description, cap("rt.ta.sortComparator"))
        XCTAssertEqual(m + "toSorted" + T.comparatorSuffix.description, cap("rt.ta.toSortedComparator"))
        for (what, id) in [("out-of-bounds", "rt.ta.defOOB"), ("non-configurable", "rt.ta.defNonConfig"),
                           ("non-enumerable", "rt.ta.defNonEnum"), ("non-writable", "rt.ta.defNonWritable"),
                           ("accessor", "rt.ta.defAccessor")] {
            XCTAssertTrue(cap(id).hasPrefix(T.storePrefix.description + what + T.storeSuffix.description), id)
        }
        XCTAssertEqual(justMsgText(.iteratorResultNotObject).description, cap("rt.ta.iterResult"))
        XCTAssertEqual("Out of memory", cap("rt.ta.oom"))
    }

    // MARK: Runtime API

    func testFloat16Codec() {
        // Every half round-trips through Double; every half's neighbours' midpoints round to even.
        for bits in 0...0xFFFF {
            let d = justHalfToDouble(UInt16(bits))
            if d.isNaN { XCTAssertEqual(justDoubleToHalf(d), 0x7E00); continue }
            XCTAssertEqual(justDoubleToHalf(d), UInt16(bits), "bits \(bits)")
            if bits < 0x7BFF {                              // positive halves; negatives mirror
                XCTAssertEqual(justDoubleToHalf(-d), UInt16(bits) | 0x8000)
                let next = justHalfToDouble(UInt16(bits + 1))
                let mid = (d + next) / 2
                let even = bits & 1 == 0 ? UInt16(bits) : UInt16(bits + 1)
                XCTAssertEqual(justDoubleToHalf(mid), even, "midpoint above \(bits)")
                XCTAssertEqual(justDoubleToHalf(mid.nextUp), UInt16(bits + 1))
                XCTAssertEqual(justDoubleToHalf(mid.nextDown), UInt16(bits))
            }
        }
        XCTAssertEqual(justDoubleToHalf(65520), 0x7C00)
        XCTAssertEqual(justDoubleToHalf(65519.99999), 0x7BFF)
        XCTAssertEqual(justDoubleToHalf(-.infinity), 0xFC00)
        XCTAssertEqual(justDoubleToHalf(-0.0), 0x8000)
        XCTAssertEqual(justDoubleToHalf(.leastNonzeroMagnitude), 0)
        if #available(macOS 11.0, iOS 14.0, *) {
            #if arch(arm64)
            for d in [0.1, 1.0 / 3, 1e-6, 6.1e-5, 2049, 65504, 1e-7] { XCTAssertEqual(justDoubleToHalf(d), Float16(d).bitPattern, "\(d)") }
            #endif
        }
    }

    func testEncodings() {
        typealias K = JustTAKind
        XCTAssertEqual(justTAEncodeNumber(K.uint8C, 2.5), 2)
        XCTAssertEqual(justTAEncodeNumber(K.uint8C, 3.5), 4)
        XCTAssertEqual(justTAEncodeNumber(K.uint8C, -1), 0)
        XCTAssertEqual(justTAEncodeNumber(K.uint8C, .nan), 0)
        XCTAssertEqual(justTAEncodeNumber(K.int8, 255), 0xFF)
        XCTAssertEqual(justTAEncodeNumber(K.uint32, -1), 0xFFFF_FFFF)
        XCTAssertEqual(justTAEncodeNumber(K.int32, 1e10) & 0xFFFF_FFFF, UInt64(UInt32(truncatingIfNeeded: 1410065408)))
        XCTAssertEqual(justTAEncodeNumber(K.float32, Double(bitPattern: 0x7FF0_0000_0000_0001)), UInt64(Float.nan.bitPattern))
        XCTAssertEqual(justTAEncodeNumber(K.float64, Double(bitPattern: 0xFFF8_0000_0000_0001)), 0x7FF8_0000_0000_0000)
        XCTAssertEqual(justTAEncodeNumber(K.float16, .nan), 0x7E00)
    }

    func testExoticThroughObjectAPI() {
        let v = justNewTypedArray(h, kind: JustTAKind.int16, length: 3)
        XCTAssertTrue(v.isObj)
        let o = v.objPtr
        XCTAssertTrue(justTASet(h, o, 1, .int(-2)))
        let g = justGetIndex(h, o, 1)
        XCTAssertEqual(g.int32, -2)
        XCTAssertEqual(justTALen(o), 3)
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        XCTAssertTrue(justOwnKeys(h, o, [.strings, .symbols], &keys))
        XCTAssertEqual(keys.count, 3)
        justListFree(h, &keys)
        XCTAssertTrue(justArrayBufferDetach(h, justTABuffer(o)))
        XCTAssertEqual(justTALen(o), -1)
        XCTAssertTrue(justGetIndex(h, o, 1).isUndefined)
        justFree(h, v)
    }

    func testNoLeaks() {
        _ = run("new Int8Array(1); 0")
        let live0 = justPayloadLive
        for src in [
            "var t=new Float64Array([1,2,3]); t.map(function(x){return x*2}).filter(function(x){return x>2}).slice(1).subarray(0).join()",
            "var b=new ArrayBuffer(8,{maxByteLength:16}); var u=new Int32Array(b); b.resize(16); u.fill(3); [...u.entries()].length",
            "Int8Array.from(new Set([1,2])).toSorted(function(a,b){return b-a}).with(0,5).toReversed().join()",
            "try { new Int8Array(new ArrayBuffer(5), 1, 9) } catch (e) { e.message }",
            "var s=new Int8Array(4); s.constructor={[Symbol.species]: function(n){ return new Int8Array(n) }}; s.slice().length",
            "var it=new BigInt64Array([1n,2n]).values(); it.next(); it = null; 1",
        ] { _ = run(src) }
        _ = run("t=b=u=s=it=undefined; 0")
        _ = rt.collectGarbage()
        XCTAssertEqual(justPayloadLive, live0)
    }
}
