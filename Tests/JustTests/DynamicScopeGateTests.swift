// DynamicScopeGateTests.swift — PARSE-12 gate: parse + dynamic-scope analysis of test262 `language/eval-code`,
// `language/statements/with` (and the Annex B eval-code directory when present). Never crashes; checks the invariants
// of the analysis on every file (sloppy and strict where the metadata allows). Skipped without a test262 checkout
// (`JUST_TEST262` = its root, default /private/tmp/test262).

import XCTest
import Foundation
@testable import Just

final class DynamicScopeGateTests: XCTestCase {
    var heap: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    struct Stats { var files = 0, parsed = 0, withDynamic = 0, sites = 0, refs = 0, errors: [String] = [] }

    /// Invariants over one analysis result; returns the first violation or nil.
    func check(_ d: JustDynamicScopes) -> String? {
        for s in d.sites {
            for it in d.siteItems(s) {
                let b = d.bindings[Int(it.binding)]
                if b.flags & DBF.marked == 0 { return "item not marked" }
                if b.flags & DBF.global != 0 { return "global binding in items" }
                let owner = d.scopes[Int(b.scope)].fn
                if (owner != s.fn) != (it.flags & DynItemFlag.outside != 0) { return "outside flag" }
                var f = s.fn
                while f != owner && f >= 0 {                      // every function on the way carries it
                    if !d.forcedCaptures(Int(f)).contains(it.binding) { return "missing forced capture" }
                    f = d.funcs[Int(f)].parent
                }
                if f < 0 { return "owner not an ancestor" }
            }
            let strict = d.funcs[Int(s.fn)].flags & DYF.strict != 0
            if strict != (s.flags & DynSiteFlag.strict != 0) { return "strict flag" }
            if strict != (s.varEnv == .own) { return "varEnv/strict mismatch" }
            if s.varEnv == .functionBody && d.funcs[Int(s.fn)].varObject < 0 { return "functionBody without var object" }
            if s.varEnv == .parameters && d.funcs[Int(s.fn)].argVarObject < 0 { return "parameters without argvar" }
        }
        for r in d.refs {
            if r.hopCount <= 0 { return "ref without hops" }
            for h in d.hops[Int(r.hopStart) ..< Int(r.hopStart + r.hopCount)] where d.bindings[Int(h)].flags & DBF.objectEnv == 0 {
                return "hop is not an object env"
            }
        }
        for (i, f) in d.funcs.enumerated() where f.flags & DYF.hasDirectEval != 0 {
            if f.flags & DYF.subtreeHasEval == 0 { return "subtree flag" }
            if f.parent >= 0 && d.funcs[Int(f.parent)].flags & DYF.subtreeHasEval == 0 { return "parent subtree flag \(i)" }
        }
        return nil
    }

    func run(_ dirs: [String]) throws -> Stats {
        let root = ProcessInfo.processInfo.environment["JUST_TEST262"] ?? "/private/tmp/test262"
        var st = Stats()
        for dir in dirs {
            let base = root + "/test/" + dir
            guard let en = FileManager.default.enumerator(atPath: base) else { continue }
            for case let rel as String in en where rel.hasSuffix(".js") && !rel.hasSuffix("_FIXTURE.js") {
                guard let text = try? String(contentsOfFile: base + "/" + rel, encoding: .utf8) else { continue }
                st.files += 1
                let isModule = text.contains("flags: [module") || text.contains(", module")
                let onlyStrict = text.contains("onlyStrict"), noStrict = text.contains("noStrict") || text.contains("raw")
                var modes: [Bool] = onlyStrict ? [true] : noStrict ? [false] : [false, true]
                if isModule { modes = [false] }
                for strict in modes {
                    var o = JustCompileOptions()
                    o.strict = strict
                    if isModule { o.kind = .module }
                    let bytes = Array(text.utf8)
                    let msg: String? = bytes.withUnsafeBufferPointer { b in
                        let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
                        guard let ast = try? JustParser.parse(source: b, atoms: atoms, options: o) else { return nil }
                        st.parsed += 1
                        let d = JustDynamicScopes.analyze(ast: ast, atoms: atoms)
                        if !d.isEmpty { st.withDynamic += 1 }
                        st.sites += d.sites.count; st.refs += d.refs.count
                        if let v = check(d) { return "\(rel) strict=\(strict): \(v)" }
                        return nil
                    }
                    if let m = msg { st.errors.append(m) }
                }
            }
        }
        return st
    }

    func testEvalCodeAndWith() throws {
        guard FileManager.default.fileExists(atPath: "/private/tmp/test262/test/language") ||
              ProcessInfo.processInfo.environment["JUST_TEST262"] != nil else { throw XCTSkip("no test262 checkout") }
        let st = try run(["language/eval-code", "language/statements/with", "annexB/language/eval-code"])
        print("PARSE-12 gate: files \(st.files), parsed \(st.parsed), with eval/with \(st.withDynamic), sites \(st.sites), dynamic refs \(st.refs), violations \(st.errors.count)")
        XCTAssertTrue(st.errors.isEmpty, st.errors.prefix(10).joined(separator: "\n"))
        XCTAssertGreaterThan(st.parsed, 300)
        XCTAssertGreaterThan(st.sites, 200)
    }
}
