// ArrayIterateTests.swift — BLT-11 (Builtins/ArrayIterate*.swift): Array.prototype iteration / search / non-mutating
// methods, join/toString/toLocaleString, keys/values/entries + %ArrayIteratorPrototype%.
//
// * JS table: Golden/arrayiterate.cases.txt run under the system jsc by Tools/blt11/capture.sh (-> arrayiterate.jsc.txt)
//   after Golden/arrayiterate.prelude.js; each result is rendered by the prelude's `show` in BOTH engines, so the
//   comparison never depends on Swift-side formatting. Cases the front end cannot compile yet are skipped and counted.
// * Error texts: every BLT-11 `rt.arr.*` probe of Scripts/just_jsc_probes.js evaluated here against jsc's capture.
// * Runtime API: leaks (objects + payload records) after throwing callbacks / species / iterators, cycle-collected
//   iterator cycles.

import Foundation
import XCTest
@testable import Just

final class ArrayIterateTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!

    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
    static func read(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }

    override func setUp() {
        rt = JustRuntime(options: JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)); ctx = rt.newContext()   // JUST_POISON=1 honoured
        let v = ctx.eval(source: Self.read("arrayiterate.prelude.js"), filename: "prelude.js")
        XCTAssertFalse(v.isException, "prelude")
        if v.isException { ctx.release(ctx.takeException()) } else { ctx.release(v) }
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// Evaluates `src`, renders the completion value with the prelude's `show` (or "THROW <ToString(error)>").
    func run(_ src: String) -> String {
        func thrown() -> String {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException { return thrown() }
        defer { ctx.release(v) }
        let show = ctx.get(ctx.global, "show"); defer { ctx.release(show) }
        let r = ctx.call(show, this: .undefined, args: [v])
        if r.isException { return thrown() }
        defer { ctx.release(r) }
        return ctx.string(of: r) ?? "?"
    }

    func testIntegerSearchAfterFromIndexChangesTheReceiver() {
        XCTAssertEqual(run("""
        (() => {
            for (const name of ['indexOf', 'lastIndexOf', 'includes']) {
                const start = name === 'lastIndexOf' ? 2 : 0;
                const a = [1, 2, 3];
                let reads = 0;
                const result = a[name](9, {valueOf() {
                    a.length = 1;
                    const proto = Object.create(Array.prototype);
                    Object.defineProperty(proto, 2, {get() { ++reads; return 9; }});
                    Object.setPrototypeOf(a, proto);
                    return start;
                }});
                if (reads !== 1 || result !== (name === 'includes' ? true : 2)) return 'shrink';
                const b = [1, 2];
                const grown = b[name](9, {valueOf() { b.push(9); return start; }});
                if (grown !== (name === 'includes' ? false : -1)) return 'grow';
            }
            return 'ok';
        })()
        """), "ok")
    }

    /// PERF-ARRAY-INPLACE: the callback frame restarts inside the VM for dense Arrays; every guard (hole, shrink,
    /// dictionary elements, getters, species results, non-Array receivers, non-bytecode callbacks, boxed `this`,
    /// throws, nested and re-entrant calls) falls back to the ordinary fetch. Expected text captured from jsc.
    func testInPlaceCallbackIterationMatchesJsc() {
        let v = ctx.eval(source: Self.read("arrayinplace.js"), filename: "arrayinplace.js")
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return XCTFail("THROW " + (ctx.string(of: e) ?? "?"))
        }
        defer { ctx.release(v) }
        let got = (ctx.string(of: v) ?? "?").split(separator: "\n", omittingEmptySubsequences: false)
        let want = Self.read("arrayinplace.jsc.txt").split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(got.count, want.count)
        XCTAssertGreaterThan(want.count, 30)
        for (g, w) in zip(got, want) { XCTAssertEqual(String(g), String(w)) }
    }

    func testInPlaceCallbackIterationLeaksNothing() {
        // Warm the shapes and atoms this script creates, then count.
        let src = """
        (() => {
            const names = ['forEach', 'map', 'filter', 'some', 'every', 'find', 'findIndex', 'findLast', 'findLastIndex'];
            let n = 0;
            for (const name of names) {
                const a = [{v: 1}, {v: 2}, {v: 3}, {v: 4}, {v: 5}, {v: 6}];
                n += [a[name](function (o, i) { return o.v === 4; })].length;
                try { a[name](function (o, i) { if (o.v === 3 || o.v === 4) throw {at: i}; return [o]; }); } catch (e) { n += e.at; }
                a[name](function (o, i, arr) { if (i === 2) arr.length = 3; return false; });
                a[name](function (o, i, arr) { delete arr[1]; return arr[name](function (p) { return p === o; }); });
            }
            return n;
        })()
        """
        func once() -> String {
            let v = ctx.eval(source: src, filename: "leak.js")
            if v.isException { ctx.release(ctx.takeException()); return "THROW" }
            defer { ctx.release(v) }
            return ctx.string(of: v) ?? "?"
        }
        XCTAssertEqual(once(), "17")
        let before = rt.stats.liveObjects, payloads = justPayloadLive
        XCTAssertEqual(once(), "17")
        XCTAssertEqual(rt.stats.liveObjects, before)
        XCTAssertEqual(justPayloadLive, payloads)
    }

    func testOversizedConcatObservesSourceBeforeTheLengthError() {
        XCTAssertEqual(run("""
        (() => {
            const marker = {};
            const source = {length: Number.MAX_SAFE_INTEGER, [Symbol.isConcatSpreadable]: true};
            const parent = {};
            Object.setPrototypeOf(source, parent);
            Object.defineProperty(parent, "4294967298", {get() {
                Object.defineProperty(source, "4294967310", {get() { throw marker; }});
                return 4;
            }});
            try { [].concat(source); } catch (error) { return String(error === marker); }
        })()
        """), "true")
        XCTAssertEqual(run("""
        (() => {
            const marker = {};
            const checks = [];
            const source = new Proxy({length: 2**32 + 1, [Symbol.isConcatSpreadable]: true}, {
                has(target, key) { checks.push(key); if (key === "1") throw marker; return false; },
                ownKeys() { throw new Error("unobservable enumeration"); }
            });
            try { [].concat(source); } catch (error) { return [error === marker, ...checks].join("|"); }
        })()
        """), "true|0|1")
        XCTAssertEqual(run("""
        (() => {
            const source = {length: 2**32 + 1, [Symbol.isConcatSpreadable]: true};
            const marker = {};
            const after = {get [Symbol.isConcatSpreadable]() { throw marker; }};
            try { [].concat(source, after); } catch (error) { return String(error === marker); }
        })()
        """), "true")
        XCTAssertEqual(run("""
        (() => {
            const source = {length: Number.MAX_SAFE_INTEGER, [Symbol.isConcatSpreadable]: true,
                            get 0() { throw "unexpected read"; }};
            try { [0].concat(source); } catch (error) { return error.name; }
        })()
        """), "TypeError")
    }

    func testJscTable() {
        let cases = Self.read("arrayiterate.cases.txt").split(separator: "\n").map(String.init)
        let gold = Self.read("arrayiterate.jsc.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bad: [String] = [], ran = 0, skipped = 0
        let trace = ProcessInfo.processInfo.environment["JUST_TRACE"] == "1"   // a case number before each run (crash hunting)
        for (i, src) in cases.enumerated() {
            if trace { FileHandle.standardError.write("CASE [\(i + 1)]\n".data(using: .utf8)!) }
            let want = gold[i], got = run(src)
            if ArrayBufferTests.frontEndGap(got, want) {
                if ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1" { print("SKIP [\(i + 1)] \(src)\n    \(got)") }
                skipped += 1; continue
            }
            ran += 1
            if got != want { bad.append("[\(i + 1)] \(src)\n    jsc : \(want)\n    just: \(got)") }
        }
        print("ArrayIterateTests JS table: \(ran) ran, \(skipped) skipped (front end), \(bad.count) mismatches")
        XCTAssertEqual(bad, [])
        XCTAssertGreaterThan(ran, 290)
    }

    static let probeIds: Set<String> = {
        var s: Set<String> = ["rt.reduceEmpty", "rt.arr.reduceRightEmpty", "rt.arr.iterNextThis", "rt.arr.toLocaleStringNotCallable",
                              "rt.arr.concatTooLong", "rt.arr.concatOutOfMemory", "rt.arr.joinSymbol", "rt.arr.joinDeep"]
        for m in ["concat", "includes", "find", "findIndex", "findLast", "findLastIndex", "filter", "map", "forEach", "some",
                  "every", "reduce", "reduceRight", "flat", "flatMap"] { s.insert("rt.arr.\(m)Nullish") }
        for m in ["find", "findIndex", "findLast", "findLastIndex", "filter", "map", "forEach", "some", "every", "reduce",
                  "reduceRight", "flatMap"] { s.insert("rt.arr.\(m)Callback") }
        return s
    }()

    func testProbeTextsFromJS() {
        var bad: [String] = [], ran = 0
        for row in jscCapturedTexts where Self.probeIds.contains(row.id) {
            let want = "THROW \(row.name): \(row.text)"
            let got = run(row.src)
            ran += 1
            if got != want { bad.append("\(row.id): \(row.src)\n    jsc : \(want)\n    just: \(got)") }
        }
        XCTAssertEqual(ran, Self.probeIds.count)
        XCTAssertEqual(bad, [])
    }

    // MARK: runtime-API layer

    func arrayFn(_ name: String) -> JustValue {
        let a = ctx.get(ctx.global, "Array"); let p = ctx.get(a, "prototype"); defer { ctx.release(a); ctx.release(p) }
        return ctx.get(p, name)
    }

    func testThrowingCallbacksLeakNothing() {
        let before = rt.stats.liveObjects, payloads = justPayloadLive
        let a = ctx.makeArray([.int(1), .int(2), .int(3)])
        let boom = ctx.makeFunction(name: "boom", length: 1) { c, _, _ in c.throwTypeError("cb") }
        for m in ["forEach", "map", "filter", "some", "every", "find", "findIndex", "findLast", "findLastIndex", "reduce",
                  "reduceRight", "flatMap"] {
            let f = arrayFn(m)
            XCTAssertTrue(ctx.call(f, this: a, args: [boom]).isException, m)
            ctx.release(ctx.takeException())
            ctx.release(f)
        }
        for m in ["join", "toLocaleString", "slice", "concat", "flat", "indexOf", "lastIndexOf", "includes", "toString"] {
            let f = arrayFn(m)
            let r = ctx.call(f, this: a, args: [.int(1)])
            XCTAssertFalse(r.isException, m)
            ctx.release(r); ctx.release(f)
        }
        ctx.release(boom); ctx.release(a)
        XCTAssertEqual(rt.stats.liveObjects, before)
        XCTAssertEqual(justPayloadLive, payloads)
    }

    func testReduceOwnsEscapingArgumentsAfterNestedAndThrowingCalls() {
        XCTAssertEqual(run("""
        (() => {
            const values = [{n: 1}, {n: 2}, {n: 3}];
            const seen = [];
            const stop = {};
            try {
                values.reduce(function(acc, value, index, array) {
                    seen.push(() => [acc.n, value.n, arguments.length, array === values].join(':'));
                    if (index === 2) throw stop;
                    array[index] = null;
                    return [value].reduce((unused, item) => item, acc);
                }, {n: 0});
            } catch (error) {
                if (error !== stop) throw error;
            }
            return seen.map(read => read()).join('|');
        })()
        """), "0:1:4:true|1:2:4:true|2:3:4:true")
    }

    func testIteratorsReleaseTheirArray() {
        let before = rt.stats.liveObjects
        let v = ctx.eval(source: "var a = [1, 2, 3]; var i = a.entries(); i.next(); var j = a.keys(); for (var x of a.values()) {} a = i = j = null; 1",
                         filename: "t.js")
        XCTAssertFalse(v.isException); ctx.release(v)
        // An iterator over an array that holds the iterator: a cycle only the collector breaks.
        let w = ctx.eval(source: "var c = [0]; c[0] = c.values(); c = null; 2", filename: "t.js")
        XCTAssertFalse(w.isException); ctx.release(w)
        rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, before)
    }

    func testDeepJoinThrowsRangeErrorInsteadOfOverflowing() {
        XCTAssertEqual(run("var a = []; for (var i = 0; i < 300000; i++) a = [a]; String(a)"),
                       "THROW RangeError: Maximum call stack size exceeded.")
        // The join stack unwinds on the throw: a later join of an unrelated array is not mistaken for a cycle.
        XCTAssertEqual(run("[1, [2, 3]].join()"), "1,2,3")
    }

    func testFlatIsIterative() {
        XCTAssertEqual(run("var d = [7]; for (var i = 0; i < 100000; i++) d = [d]; d.flat(Infinity)"), "[7]/1")
    }
}
