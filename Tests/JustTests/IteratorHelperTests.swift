// IteratorHelperTests — BLT-06 (Builtins/Iterator.swift): the Iterator constructor, Iterator.from / concat,
// %Iterator.prototype% helpers and consumers, %IteratorHelperPrototype%, %WrapForValidIteratorPrototype%.
//
// * JS table: Golden/iterator.cases.txt run under the system jsc by Tools/blt06/capture.sh (-> iterator.jsc.txt) after
//   Golden/iterator.prelude.js. Each line is "<call log>|<show(result)>" (the prelude's logging iterators record every
//   next / done / value / return read and call), so call ORDER is compared, not only results. Lines starting with "!"
//   mutate intrinsics and run in a fresh context (as capture.sh runs them in a fresh jsc).
// * Error texts: every `rt.it.*` probe against jsc's capture.
// * Leaks: helpers that complete, throw, or are dropped mid-iteration release everything.

import Foundation
import XCTest
@testable import Just

final class IteratorHelperTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
    static func read(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }

    static let runner = """
    (function (s) { L = []; var r; try { r = fin((0, eval)(s)); } catch (e) { r = thr(e); } return r; })
    """

    final class Env {
        let rt: JustRuntime, ctx: JustContext, fn: JustValue
        init() {
            rt = JustRuntime(options: JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment))
            ctx = rt.newContext()
            let p = ctx.eval(source: IteratorHelperTests.read("iterator.prelude.js"), filename: "prelude.js")
            precondition(!p.isException, "prelude")
            ctx.release(p)
            fn = ctx.eval(source: IteratorHelperTests.runner, filename: "runner.js")
            precondition(!fn.isException, "runner")
        }
        func run(_ src: String) -> String {
            let s = ctx.string(src); defer { ctx.release(s) }
            let r = ctx.call(fn, this: .undefined, args: [s])
            if r.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "ENGINE " + (ctx.string(of: e) ?? "?") }
            defer { ctx.release(r) }
            return ctx.string(of: r) ?? "?"
        }
        func close() { ctx.release(fn); rt.teardown() }
    }

    /// Lines where the system jsc predates a spec feature Just implements (case number -> expected).
    /// [24]: Iterator.prototype[@@dispose] (explicit resource management, T262-DISP); jsc 26 has none.
    static let specOverJsc: [Int: String] = [24: "|\"function\""]

    func testJscTable() {
        let cases = Self.read("iterator.cases.txt").split(separator: "\n").map(String.init)
        let gold = Self.read("iterator.jsc.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(cases.count, 311)
        let shared = Env(); defer { shared.close() }
        var bad: [String] = []
        let trace = ProcessInfo.processInfo.environment["JUST_TRACE"] == "1"
        for (i, line) in cases.enumerated() {
            if trace { FileHandle.standardError.write("CASE [\(i + 1)]\n".data(using: .utf8)!) }
            let got: String
            if line.hasPrefix("!") {
                let e = Env(); got = e.run(String(line.dropFirst())); e.close()
            } else {
                got = shared.run(line)
            }
            let want = Self.specOverJsc[i + 1] ?? gold[i]
            if got != want { bad.append("[\(i + 1)] \(line)\n    jsc : \(want)\n    just: \(got)") }
        }
        print("IteratorHelperTests JS table: \(cases.count) ran, \(bad.count) mismatches")
        XCTAssertEqual(bad, [])
    }

    func testProbeTextsMatchCapture() {
        let cap = Dictionary(jscCapturedTexts.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        let ids: [(String, JustMsg)] = [
            ("rt.it.abstract", .iteratorAbstract), ("rt.it.fromNotObject", .iteratorFlattenableNotObjectOrString),
            ("rt.it.flatMapNotObject", .iteratorFlattenableNotObject), ("rt.it.notObject", .iteratorNotObject),
            ("rt.it.wrapThis", .wrapForValidThis), ("rt.it.helperThis", .iteratorHelperThis),
            ("rt.it.concatNotObject", .iteratorConcatNotObject), ("rt.it.concatNotIterable", .iteratorConcatNotIterable),
            ("rt.it.reduceEmpty", .iteratorReduceEmpty), ("rt.it.setterThis", .setterIgnoresThisNotObject),
            ("rt.it.setterHome", .setterIgnoresHomeObject), ("rt.it.reduceCallback", .iteratorReduceNotCallable),
            ("rt.it.forEachCallback", .iteratorForEachNotCallable),
        ]
        for (id, m) in ids {
            guard let t = cap[id] else { continue }   // probe not captured on this branch: the JS table covers the text
            XCTAssertEqual(justMsgText(m).description, t, id)
        }
    }

    func testNoLeaks() {
        let e = Env(); defer { e.close() }
        let src = """
        (function(){ var n = 0;
          for (var i = 0; i < 30; i++) {
            n += [1,2,3].values().map(function(x){ return x * 2 }).filter(function(x){ return x > 2 }).take(5).toArray().length;
            var h = [1,2,3].values().flatMap(function(x){ return [x, x] }); h.next(); h.return();
            try { [1,2].values().map(function(){ throw 1 }).next() } catch (e) {}
            var c = Iterator.concat([1], new Set([2])); c.next();
            var w = Iterator.from({ next(){ return { done: true } } }); w.next(); w.return();
            n += [4,5].values().drop(1).reduce(function(a, b){ return a + b }, 0);
            var cyc = [1].values().map(function(x){ return cyc }); cyc.next();
          }
          return n; })()
        """
        func run() { let v = e.ctx.eval(source: src, filename: "l.js"); XCTAssertFalse(v.isException); e.ctx.release(v) }
        run()
        e.rt.collectGarbage()
        let objs = e.ctx.h.pointee.liveObjects, payloads = justPayloadLive
        run()
        e.rt.collectGarbage()
        XCTAssertEqual(e.ctx.h.pointee.liveObjects, objs)
        XCTAssertEqual(justPayloadLive, payloads)
    }
}
