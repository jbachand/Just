// EvalWithTests.swift — CORE-21 (VM/Eval.swift, Compiler/EmitEval.swift, Compiler/ScopeEval.swift): direct and
// indirect eval, `with`.
//
// * JS table: Golden/evalwith.cases.txt, each case run as a Script in a FRESH jsc ($262.evalScript) by
//   Tools/core21/capture.sh (-> evalwith.jsc.txt: String(completion) or "THROW Name: message"). Here each case runs
//   in a fresh runtime through `JustContext.eval` (script semantics), new front end only.
// * Error texts: the CORE-21 `tmpl.eval*` / `tmpl.with*` probes against jsc's capture.
// * Leaks: objects / var refs after eval, closures over eval-created vars and with objects.

import Foundation
import XCTest
@testable import Just

final class EvalWithTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
    static func read(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }

    /// Runs `src` as a script in a fresh runtime: String(completion) or "THROW <Name>: <message>".
    static func run(_ src: String) -> String {
        var env = ProcessInfo.processInfo.environment
        env["JUST_NEWFRONT"] = "1"
        let rt = JustRuntime(options: JustOptions().applyingEnvironment(env))      // JUST_POISON=1 honoured
        defer { rt.teardown() }
        let ctx = rt.newContext()
        func thrown() -> String {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException { return thrown() }
        defer { ctx.release(v) }
        let str = ctx.get(ctx.global, "String"); defer { ctx.release(str) }
        let r = ctx.call(str, this: .undefined, args: [v])
        if r.isException { return thrown() }
        defer { ctx.release(r) }
        return (ctx.string(of: r) ?? "?").replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Cases whose difference is another package's: case text -> why.
    static let knownGaps: [String: String] = [:]   // (FIX-01 closed the script `var` configurability gap)

    func testJscTable() {
        let cases = Self.read("evalwith.cases.txt").split(separator: "\n").map(String.init)
        let gold = Self.read("evalwith.jsc.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bad: [String] = []
        let trace = ProcessInfo.processInfo.environment["JUST_TRACE"] == "1"
        for (i, src) in cases.enumerated() {
            if trace { FileHandle.standardError.write("CASE [\(i + 1)]\n".data(using: .utf8)!) }
            let got = Self.run(src)
            if let why = Self.knownGaps[src] {           // outside CORE-21: must still differ (fixing it updates this list)
                XCTAssertNotEqual(got, gold[i], "known gap fixed, drop it from knownGaps: \(why)")
                continue
            }
            if got != gold[i] { bad.append("[\(i + 1)] \(src)\n    jsc : \(gold[i])\n    just: \(got)") }
        }
        print("EvalWithTests: \(cases.count - bad.count)/\(cases.count) cases match jsc")
        XCTAssertTrue(bad.isEmpty, "\(bad.count) mismatches:\n" + bad.joined(separator: "\n"))
    }

    /// The CORE-21 template probes: the Swift templates and the engine's own throw, each against jsc's capture.
    func testErrorTexts() {
        func cap(_ id: String) -> (name: String, text: String, src: String) {
            let r = jscCapturedTexts.first { $0.id == id }!
            return (r.name, r.text, r.src)
        }
        XCTAssertEqual(justJscEvalDuplicateText("core21x"), cap("tmpl.evalDupVar").text)
        XCTAssertEqual(justJscEvalDuplicateText("core21f"), cap("tmpl.evalDupFunc").text)
        XCTAssertEqual(justJscGlobalFunctionText("core21nc"), cap("tmpl.evalGlobalFunc").text)
        XCTAssertEqual(justJscGlobalVarText("core21zz"), cap("tmpl.evalGlobalVar").text)
        for id in ["tmpl.withNull", "tmpl.withUndefinedMember", "tmpl.evalDupVar", "tmpl.evalDupFunc", "tmpl.evalGlobalFunc",
                   "tmpl.evalGlobalVar"] {
            let c = cap(id)
            XCTAssertEqual(Self.run(c.src), "THROW \(c.name): \(c.text)", id)
        }
    }

    /// Every case of the table run twice more in ONE runtime (fresh names per round are not needed: the cases are
    /// functions or idempotent scripts): no object outlives a round once cycles are collected.
    func testNoLeaks() {
        var env = ProcessInfo.processInfo.environment
        env["JUST_NEWFRONT"] = "1"
        let rt = JustRuntime(options: JustOptions().applyingEnvironment(env))
        defer { rt.teardown() }
        let ctx = rt.newContext()
        let srcs = [
            "(function(){ var x = 1; var g = eval('(function(){ return x })'); x = 2; return g() })()",
            "(function(){ eval('var c2 = 10; var g = function(){ return c2 }'); c2 = 11; return g() })()",
            "(function(){ var w = { z: 1 }; with (w) { return function(){ return z } } })()()",
            "(function(){ var fs = []; for (let i = 0; i < 3; i++) eval('fs.push(function(){ return i })'); return fs.length })()",
            "(function(){ var w = { q: 1 }; with (w) { var g = eval('(function(){ return q })') } return g() })()",
            "(function(){ try { eval('(') } catch (e) { return 1 } })()",
            "(function(){ var o = {}; with (o) { (function(){ return typeof o })() } return 1 })()",
            "(0, eval)('1 + 1')",
        ]
        func round() {
            for s in srcs {
                let v = ctx.eval(source: s, filename: "t.js")
                if v.isException { ctx.release(ctx.takeException()); XCTFail(s) } else { ctx.release(v) }
            }
            rt.collectGarbage()
        }
        round()
        let before = rt.stats.liveObjects, payloads = justPayloadLive
        round(); round()
        XCTAssertEqual(rt.stats.liveObjects, before)
        XCTAssertEqual(justPayloadLive, payloads)
    }
}
