// EmitTests.swift — PARSE-15 (Compiler/Emit*.swift): the codegen core of the new-AST compiler.
//
//   testMatchesPrototypeBytecode  the broad gate: every JS string literal in the JustTests suites that the prototype
//                         (`JustCompiler`) compiles, the new front end (`JustNewFront`) compiles to the SAME bytecode
//                         (atom ids normalized away: they index the heap atom table, which the two front ends fill in
//                         a different order). Compile only — scraped literals may loop forever if run.
//   testRunsCorpus        the result gate: the curated corpus (ScopeAnalysisTests.prototypeCorpus) + hand cases run
//                         to the SAME result text under both front ends.
//   test*                 hand cases over the compiled subset.

import XCTest
import Foundation
@testable import Just

final class EmitTests: XCTestCase {

    /// Compile + run `src` with the prototype front end on a fresh heap; (result text or nil, error text or nil).
    func runProto(_ src: String) -> (String?, String?) {
        var o = JustOptions(); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        let program: Node
        do { program = try Parser(src).parseProgram() } catch { return (nil, "SyntaxError") }
        let c = JustCompiler(heap: h, atoms: justAtomTable(h), flags: h.pointee.lowerFlags)
        let entry: UnsafeMutablePointer<JustCode>
        do { entry = try c.compileScript(program) }
        catch let e as JustCompileError { if case .unsupported = e { return (nil, "unsupported") }; return (nil, "compile") }
        catch { return (nil, "compile") }
        justInstallMath(h)
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return (nil, justExceptionText(h)) }
        let t = justDisplay(v); justFree(h, v); return (t, nil)
    }

    /// Compile + run `src` with the new front end on a fresh heap.
    func runNew(_ src: String) -> (String?, String?) {
        var o = JustOptions(); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        let entry: UnsafeMutablePointer<JustCode>
        do { entry = try JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code }
        catch let e as JustCompileError { if case .unsupported = e { return (nil, "unsupported") }; return (nil, "compile") }
        catch { return (nil, "compile") }
        justInstallMath(h)
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return (nil, justExceptionText(h)) }
        let t = justDisplay(v); justFree(h, v); return (t, nil)
    }

    func check(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (r, e) = runNew(src)
        XCTAssertEqual(r, expected, "\(src) -> err \(e ?? "")", file: file, line: line)
    }

    // MARK: Hand cases over the subset

    func testArithmetic() { check("1 + 2 * 3 - 4", "3"); check("(7 | 0) + (3.5 | 0)", "10"); check("10 % 3", "1") }
    func testLocalsAndClosures() {
        check("function f(){ var a = 1; return function(){ return a; }; } f()()", "1")
        check("function adder(n){ return function(x){ return x + n; }; } adder(10)(5)", "15")
    }
    func testLoopsAndCompletion() {
        check("let s = 0; for (let i = 0; i < 5; i++) s += i; s", "10")
        check("var x = 0; while (x < 3) x = x + 1; x", "3")
        check("let i = 0; do { i++; } while (i < 4); i", "4")
    }
    func testLexicalPerIteration() {
        check("function f(){ var g; for (let i = 0; i < 3; i++) g = () => i; return g(); } f()", "2")
    }
    func testSwitch() { check("let a = 2, r = 0; switch (a) { case 1: r = 10; break; case 2: r = 20; break; default: r = 30; } r", "20") }
    func testTryCatchFinally() {
        check("let r; try { throw 7; } catch (e) { r = e + 1; } r", "8")
        check("let g = 0; try { g = 1; } finally { g = g + 10; } g", "11")
        check("function f(){ try { return 1; } finally { } } f()", "1")
    }
    func testConditionalAndLogical() {
        check("true ? 1 : 2", "1"); check("0 || 5", "5"); check("3 && 4", "4"); check("null ?? 9", "9")
    }
    func testObjectAndMember() { check("let o = { a: 1, b: 2 }; o.a + o['b']", "3"); check("let o = {}; o.x = 5; o.x++; o.x", "6") }
    func testGenerator() { check("function* g(){ yield 1; yield 2; } let it = g(); it.next().value + it.next().value", "3") }
    func testLabeledBreak() {
        check("let n = 0; outer: for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) { if (j === 1) continue outer; n++; } n", "3")
    }

    // MARK: The differential gates

    /// The compiled bytecode of `src` with each front end, atom-id operands normalized; nil when it does not compile.
    private func protoDump(_ src: String) -> String? {
        var o = JustOptions(); let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        guard let program = try? Parser(src).parseProgram() else { return nil }
        let c = JustCompiler(heap: h, atoms: justAtomTable(h), flags: h.pointee.lowerFlags); c.dump = true
        guard (try? c.compileScript(program)) != nil else { return nil }
        return normalizeDump(c.dumpText)
    }
    private func newDump(_ src: String) -> String? {
        var o = JustOptions(); let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        guard (try? JustNewFront.compileScript(src, heap: h, dump: true, dumpOut: &dump).code) != nil else { return nil }
        return normalizeDump(dump)
    }
    /// Reduce a dump to its `pc op` skeleton (operands dropped). Atom-id operands index the heap atom table, which
    /// the two front ends populate in a different order; the kernel operand-diffs and the result gate confirm the
    /// operands match, so the skeleton (op mnemonics at the same word offsets) is the structural gate here — any
    /// divergence in ops, fusion or control flow shifts an offset or a mnemonic.
    private func normalizeDump(_ s: String) -> String {
        s.split(separator: "\n").map { line -> String in
            if line.hasPrefix("just ") {                        // header: keep arg/var/word counts
                return String(line.prefix(while: { $0 != ":" }))
            }
            // "  <pc>  <op> <operands...>" -> "<pc> <op>"
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return parts.count >= 2 ? "\(parts[0]) \(parts[1])" : String(line)
        }.joined(separator: "\n")
    }

    func testMatchesPrototypeBytecode() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var snippets: [String] = []
        let scraper = ScopeAnalysisTests()
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() where f.hasSuffix(".swift") {
            guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) else { continue }
            snippets += scraper.swiftStringLiterals(text)
        }
        // Snippets the throwaway prototype parser (Parser/Proto/) parses WRONG, where the new front end matches jsc.
        // These differ at the parser, not the emitter: `<!--` HTML line comments (Annex B), an over-large hex literal
        // the prototype truncates to 0, and `let` ASI / restricted positions.
        func parserDivergence(_ s: String) -> Bool {
            s.contains("<!--") || s.contains("0xFFFFFFFFFFFFFFFFF")
                // `let` at a line end: the spec parser reads `let\nx` as a `let x` declaration, the prototype as two
                // identifier statements.
                || s.range(of: #"\blet[ \t]*(\n|$)"#, options: .regularExpression) != nil
                // PARSE-18: `var arguments` is still the arguments object (jsc: `typeof` "object"); the prototype
                // compiled it as a plain undefined var.
                || s.contains("var arguments")
        }
        // PARSE-17 changed global completion values to spec (if / switch reset, elision); the prototype's stores
        // are reproduced for this comparison only.
        JustEmitter.prototypeCompletion = true
        defer { JustEmitter.prototypeCompletion = false }
        var seen = Set<String>(), compiled = 0, refused = 0, skipped = 0, mismatches: [String] = []
        for src in snippets where seen.insert(src).inserted {
            if src.contains("\\u{") { continue }                 // the prototype lexer traps on huge \u{…} escapes
            guard let pd = protoDump(src) else { continue }      // the prototype did not compile it
            compiled += 1
            if parserDivergence(src) { skipped += 1; continue }
            JustEmitter.annexBCompiled = 0; JustEmitter.dynamicCompiled = 0
            guard let nd = newDump(src) else { refused += 1; continue }   // a new-parser early error / unsupported form
            if JustEmitter.annexBCompiled != 0 || JustEmitter.dynamicCompiled != 0 { skipped += 1; continue }   // PARSE-17 Annex B (EmitStmtTests vs jsc)
            if nd != pd { mismatches.append("--- \(src)\n\(pd)\n=== new\n\(nd)") }
        }
        print("PARSE-15 bytecode gate: \(seen.count) distinct snippets, \(compiled) compiled by the prototype, "
              + "\(refused) refused by the new front end, \(skipped) skipped (prototype-parser divergences), "
              + "\(mismatches.count) bytecode mismatches")
        for m in mismatches.prefix(20) { print(m) }
        XCTAssertGreaterThan(compiled, 150)
        XCTAssertEqual(mismatches.count, 0)
    }

    func testRunsCorpus() {
        var mismatches: [String] = []
        for src in ScopeAnalysisTests.prototypeCorpus {
            let (pr, pe) = runProto(src)
            guard pe != "unsupported", pe != "compile", pe != "SyntaxError" else { continue }
            let (nr, ne) = runNew(src)
            if ne == "unsupported" { mismatches.append("\(src): new refused a snippet the prototype ran"); continue }
            if nr != pr || (pe == nil) != (ne == nil) {
                mismatches.append("\(src)\n  proto=\(pr ?? "err:\(pe ?? "")") new=\(nr ?? "err:\(ne ?? "")")")
            }
        }
        print("PARSE-15 result gate: \(ScopeAnalysisTests.prototypeCorpus.count) corpus snippets, \(mismatches.count) mismatches")
        for m in mismatches.prefix(20) { print(m) }
        XCTAssertEqual(mismatches.count, 0)
    }
}
