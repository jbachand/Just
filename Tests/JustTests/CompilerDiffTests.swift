// CompilerDiffTests.swift — PARSE-22 (Compiler/Driver.swift): the differential harness between the new front end
// (`JustDriver`: new parser + scope analysis + emitter) and the prototype (`Parser` + `JustCompiler`).
//
//   testBytecodeEveryOperand   every JS string literal of the JustTests suites + every bench kernel the prototype
//                              compiles: the new front end's code, instruction by instruction with EVERY operand
//                              compared (atom operands resolved to their names, since atom ids index the heap
//                              atom table, which the two front ends fill in a different order). Refusals are
//                              classified by reason; `JUST_DIFF_STRICT=1` fails on any (the gate before the
//                              prototype is deleted: every snippet the prototype compiled must compile).
//   testResultsEverySnippet    the same snippets RUN under both (each run bounded by a deadline hook): identical
//                              completion text or identical error text.
//   testKernelsIdentical       bench/just/kernels/*.js: identical code, hence identical instruction counts.
//   test*Goal / Offsets        the driver's options (REPL lexicals, strict, line/column offsets, goals).
//
// `parserDivergence` lists what the prototype parser gets WRONG where the new parser matches jsc (justified).

import XCTest
import Foundation
@testable import Just

final class CompilerDiffTests: XCTestCase {

    // MARK: Compile with either front end

    struct Compiled { var code: UnsafeMutablePointer<JustCode>?; var dump: String; var refusal: String? }

    static func compileProto(_ src: String, _ h: JustHeapPtr) -> Compiled {
        guard let program = try? Parser(src).parseProgram() else { return Compiled(code: nil, dump: "", refusal: "syntax") }
        let c = JustCompiler(heap: h, atoms: justAtomTable(h), flags: h.pointee.lowerFlags); c.dump = true
        do { return Compiled(code: try c.compileScript(program), dump: c.dumpText, refusal: nil) }
        catch { return Compiled(code: nil, dump: "", refusal: "\(error)") }
    }
    static func compileNew(_ src: String, _ h: JustHeapPtr) -> Compiled {
        var o = JustDriverOptions(goal: .script); o.dump = true
        do { let r = try JustDriver.compile(src, heap: h, options: o); return Compiled(code: r.code, dump: r.dump, refusal: nil) }
        catch let e as JustDriverError {
            if case .unsupported(let w) = e { return Compiled(code: nil, dump: "", refusal: "unsupported \(w)") }
            return Compiled(code: nil, dump: "", refusal: "syntax: \(e.message)")
        } catch { return Compiled(code: nil, dump: "", refusal: "\(error)") }
    }

    /// Operand positions that hold an atom id, per op (JustOps.swift comments).
    static let atomPositions: [String: [Int]] = [
        "arithFF": [2, 5], "arithLF2L": [3], "defineField": [0], "getField": [0], "getFieldB": [0], "getField2": [0],
        "putField": [0], "putFieldB": [0], "getLocField": [1], "getArgField": [0], "getVar": [0], "putVar": [0],
        "defineFunc": [0], "defineVar": [0], "setName": [0], "thisFieldArith": [1], "retThisField": [0],
        "getFieldIn": [0], "getFieldBIn": [0], "getLocFieldIn": [1], "getField2In": [0], "getField2Proto": [0],
        "putFieldIn": [0], "putFieldBIn": [0],
        "getArgFieldIn": [0], "getFieldALen": [0], "getFieldBALen": [0], "getLocFieldALen": [1], "getArgFieldALen": [0],
    ]

    /// A dump with atom operands replaced by `'name'`, line by line (header lines kept whole).
    static func resolved(_ dump: String, _ h: JustHeapPtr) -> String {
        let table = justAtomTable(h)
        return dump.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.hasPrefix("just ") || line.isEmpty { return String(line) }
            var parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { return parts.joined(separator: " ") }
            var positions = atomPositions[parts[1]] ?? []
            if parts[1] == "evalOp", parts.count >= 4, let sub = Int32(parts[2]) {
                switch sub {
                case JustEvalSub.initGlobalLex, JustEvalSub.defineAnnexBGlobal, JustEvalSub.putAnnexBGlobal:
                    positions = [1]
                default: break
                }
            }
            for p in positions where 2 + p < parts.count {
                if let v = Int32(parts[2 + p]) { parts[2 + p] = "'\(table.name(JustAtom(bitPattern: v)) ?? "?")'" }
            }
            return parts.joined(separator: " ")
        }.joined(separator: "\n")
    }

    // MARK: Snippets

    /// Every JS string literal in the JustTests sources (deduplicated), plus the kernels.
    static func snippets() throws -> [String] {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var out: [String] = [], seen = Set<String>()
        let scraper = ScopeAnalysisTests()
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() where f.hasSuffix(".swift") {
            guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) else { continue }
            for s in scraper.swiftStringLiterals(text) where seen.insert(s).inserted { out.append(s) }
        }
        return out
    }
    static func kernels() -> [(String, String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("bench/just/kernels")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".js") }.sorted()
        return names.compactMap { n in (try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8)).map { (n, $0) } }
    }

    /// Snippets the prototype parser parses WRONG (the new parser matches jsc): HTML-like comments, an over-large
    /// hex literal, `let` at a line end; and ones that trap the prototype lexer. Justified differences, not defects.
    static func parserDivergence(_ s: String) -> Bool {
        s.contains("<!--") || s.contains("0xFFFFFFFFFFFFFFFFF") || s.contains("\\u{")
            || s.range(of: #"\blet[ \t]*(\n|$)"#, options: .regularExpression) != nil
            // A legacy octal literal (`010` is 8): the prototype lexer reads it as decimal.
            || s.range(of: #"(?<![\w.$])0[0-7]+(?![\w.])"#, options: .regularExpression) != nil
            // PARSE-18: `var arguments` is still the arguments object (jsc: typeof "object"); the prototype was wrong.
            || s.contains("var arguments")
            || s.contains("Math.random")        // nondeterministic by design (BLT-22 seeds per realm)
            // BLT-03: Function.prototype.toString returns the source text, which only the new front end keeps (PARSE-21).
            || s.contains("Function.prototype.toString")
            // CORE-09: an Error's line/column come from PARSE-21 positions, which prototype-compiled code has none of.
            || s.contains("e.column")
    }

    // MARK: Bytecode gate

    func bytecodeReport(_ items: [(String, String)]) -> (compared: Int, same: Int, mismatches: [String], refused: [String: [String]], skipped: Int) {
        var compared = 0, same = 0, skipped = 0
        var mism: [String] = [], refused: [String: [String]] = [:]
        // PARSE-17 completion values follow the spec (the prototype's do not): compare under its compatibility hook,
        // and skip Annex B function snippets the prototype compiled wrongly (EmitStmtTests checks them against jsc).
        JustEmitter.prototypeCompletion = true
        defer { JustEmitter.prototypeCompletion = false }
        for (label, src) in items {
            var o = JustOptions(); let hp = withUnsafePointer(to: &o) { justHeapCreate($0) }
            var o2 = JustOptions(); let hn = withUnsafePointer(to: &o2) { justHeapCreate($0) }
            defer { justHeapDestroy(hp); justHeapDestroy(hn) }
            if Self.parserDivergence(src) { continue }
            let p = Self.compileProto(src, hp)
            guard p.code != nil else { continue }                       // the prototype did not compile it
            JustEmitter.annexBCompiled = 0; JustEmitter.dynamicCompiled = 0
            let n = Self.compileNew(src, hn)
            guard n.code != nil else { refused[n.refusal ?? "?", default: []].append(label); continue }
            if JustEmitter.annexBCompiled != 0 || JustEmitter.dynamicCompiled != 0 { skipped += 1; continue }
            compared += 1
            let pd = Self.resolved(p.dump, hp), nd = Self.resolved(n.dump, hn)
            if pd == nd { same += 1 } else { mism.append("--- \(label)\n\(src.prefix(300))\n\(pd)\n=== new\n\(nd)") }
        }
        _ = skipped
        return (compared, same, mism, refused, skipped)
    }

    func testBytecodeEveryOperand() throws {
        var items = try Self.snippets().map { ($0, $0) }
        for (n, s) in Self.kernels() { items.append(("kernel \(n)", s)) }
        let r = bytecodeReport(items)
        print("PARSE-22 bytecode gate: \(items.count) snippets+kernels, \(r.compared) compared (every operand), \(r.same) identical, "
              + "\(r.mismatches.count) differ, \(r.refused.values.reduce(0) { $0 + $1.count }) refused by the new front end")
        for (why, l) in r.refused.sorted(by: { $0.value.count > $1.value.count }) { print("  refused x\(l.count): \(why)") }
        for m in r.mismatches.prefix(12) { print(m) }
        // JUST_DIFF_REFUSED=<dir>: write each refused snippet as <dir>/<kind>-<n>.js (syntax-* are checked against jsc).
        if let dir = ProcessInfo.processInfo.environment["JUST_DIFF_REFUSED"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            var n = 0
            for (why, l) in r.refused {
                for src in l {
                    n += 1
                    let kind = why.hasPrefix("syntax") ? "syntax" : "unsupported"
                    try? src.write(toFile: "\(dir)/\(kind)-\(n).js", atomically: true, encoding: .utf8)
                    try? why.write(toFile: "\(dir)/\(kind)-\(n).why", atomically: true, encoding: .utf8)
                }
            }
        }
        XCTAssertGreaterThan(r.compared, 150)
        XCTAssertEqual(r.mismatches.count, 0, "operand-level bytecode differences")
        if ProcessInfo.processInfo.environment["JUST_DIFF_STRICT"] == "1" {
            let unsupported = r.refused.filter { !$0.key.hasPrefix("syntax") }.values.reduce(0) { $0 + $1.count }
            XCTAssertEqual(unsupported, 0, "the new front end cannot compile what the prototype compiled")
        }
    }

    func testKernelsIdentical() {
        let ks = Self.kernels()
        XCTAssertGreaterThan(ks.count, 10)
        var compared = 0
        for (n, src) in ks {
            var o = JustOptions(); let hp = withUnsafePointer(to: &o) { justHeapCreate($0) }
            var o2 = JustOptions(); let hn = withUnsafePointer(to: &o2) { justHeapCreate($0) }
            defer { justHeapDestroy(hp); justHeapDestroy(hn) }
            let p = Self.compileProto(src, hp), q = Self.compileNew(src, hn)
            guard p.code != nil else { print("kernel \(n): the prototype does not compile it (\(p.refusal ?? ""))"); continue }
            XCTAssertNotNil(q.code, "new \(n): \(q.refusal ?? "")")
            compared += 1
            XCTAssertEqual(Self.resolved(q.dump, hn), Self.resolved(p.dump, hp), "kernel \(n): code differs")
        }
        print("PARSE-22 kernels: \(compared) of \(ks.count) compiled by both, code identical (every operand)")
        XCTAssertGreaterThanOrEqual(compared, 12)
    }

    // MARK: Result gate

    enum Outcome: Equatable { case value(String), thrown(String), timeout, refused(String) }

    /// PARSE-24: the prototype front end records no source positions, so its runtime errors keep JSC's BASE text; the
    /// new front end's carry the source appender. This maps a new-front text back to the base text the prototype
    /// throws (" (evaluating '…')" / " (near '…')" removed, "f is not a function. (In '…', 'f' is V)" -> "V is not a
    /// function", in / instanceof forms, the named TDZ text -> the generic one).
    static func withoutSourceSuffix(_ o: Outcome) -> Outcome {
        func strip(_ s: String) -> String {
            var r = s
            while let m = r.range(of: #" \((evaluating|near) '[\s\S]*?'\)"#, options: .regularExpression) { r.removeSubrange(m) }
            if let k = r.range(of: " is not a function. (In '"), let v0 = r.range(of: "' is ", options: .backwards),
               r.hasSuffix(")") {
                var v = String(r[v0.upperBound...].dropLast())
                if v.hasPrefix("an instance of ") { v = String(v.dropFirst(15)) } else if v == "a Symbol" { v = "Symbol()" }
                let head = r[..<k.lowerBound].range(of: "Error: ").map { r[..<$0.upperBound] } ?? ""
                r = String(head) + v + " is not a function"
            }
            if let m = r.range(of: #"Cannot access '[^']*' before initialization\."#, options: .regularExpression) {
                r.replaceSubrange(m, with: "Cannot access uninitialized variable.")
            }
            return r
        }
        switch o {
        case .thrown(let t): return .thrown(strip(t))
        case .value(let t): return .value(strip(t))
        default: return o
        }
    }

    static let deadlineHook: @convention(c) (UnsafeMutableRawPointer?) -> Bool = { p in
        guard let p else { return false }
        return Date().timeIntervalSinceReferenceDate > p.assumingMemoryBound(to: Double.self).pointee
    }

    /// nil: the prototype does not compile it. `.refused`: the new front end refused it (see `refusal`).
    static func run(_ src: String, newFront: Bool, millis: Int = 150) -> Outcome? {
        var o = JustOptions(); o.maxCallDepth = 1 << 16
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        let deadline = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        deadline.pointee = Date().timeIntervalSinceReferenceDate + Double(millis) / 1000
        defer { justInterruptWatchStop(h); justHeapDestroy(h); deadline.deallocate() }
        let c = newFront ? compileNew(src, h) : compileProto(src, h)
        guard let code = c.code else { return newFront ? .refused(c.refusal ?? "?") : nil }
        justInstallMath(h)
        h.pointee.interruptHook = deadlineHook; h.pointee.interruptOpaque = UnsafeMutableRawPointer(deadline)
        justInterruptWatchStart(h, intervalMillis: 5)
        deadline.pointee = Date().timeIntervalSinceReferenceDate + Double(millis) / 1000
        let v = justRun(h, code)
        if v.bits == JustValue.exception.bits {
            let t = justExceptionText(h)
            return t.contains("terminated") ? .timeout : .thrown(t)
        }
        let t = justDisplay(v); justFree(h, v); return .value(t)
    }

    func testResultsEverySnippet() throws {
        var ran = 0, same = 0, syntaxRefused = 0, unsupportedRefused = 0, timeouts = 0
        var diffs: [String] = []
        JustEmitter.prototypeCompletion = true          // see bytecodeReport
        defer { JustEmitter.prototypeCompletion = false }
        for src in try Self.snippets() where !Self.parserDivergence(src) {
            guard let p = Self.run(src, newFront: false) else { continue }
            ran += 1
            JustEmitter.annexBCompiled = 0; JustEmitter.dynamicCompiled = 0
            guard let n = Self.run(src, newFront: true) else { continue }
            if JustEmitter.annexBCompiled != 0 || JustEmitter.dynamicCompiled != 0 { continue }
            if case .refused(let why) = n {
                // A syntax refusal is the new parser rejecting what the prototype accepted wrongly (every one is
                // checked against jsc by bench/just/diff_frontends.sh); an unsupported one is a missing emitter family.
                if why.hasPrefix("syntax") { syntaxRefused += 1 } else { unsupportedRefused += 1 }
                continue
            }
            if p == .timeout && n == .timeout { timeouts += 1; same += 1; continue }
            if p == n || p == Self.withoutSourceSuffix(n) { same += 1 } else { diffs.append("\(src.prefix(200))\n  proto=\(p) new=\(n)") }
        }
        print("PARSE-22 result gate: \(ran) snippets run by the prototype, \(same) identical (\(timeouts) both timed out), "
              + "\(syntaxRefused) refused as syntax errors (jsc agrees), \(unsupportedRefused) refused as unsupported, \(diffs.count) differ")
        for d in diffs.prefix(15) { print(d) }
        XCTAssertGreaterThan(ran, 1000)
        XCTAssertEqual(diffs.count, 0)
        if ProcessInfo.processInfo.environment["JUST_DIFF_STRICT"] == "1" { XCTAssertEqual(unsupportedRefused, 0) }
    }

    // MARK: Driver options

    func newHeap() -> JustHeapPtr { var o = JustOptions(); return withUnsafePointer(to: &o) { justHeapCreate($0) } }

    func testGoalsAndErrors() {
        let h = newHeap(); defer { justHeapDestroy(h) }
        // Script / REPL: same code; the REPL line reports its top-level lexical names.
        for g in [JustGoal.script, .repl] {
            let r = try? JustDriver.compile("let a = 1; const b = 2; var c = 3; a + b", heap: h, options: JustDriverOptions(goal: g))
            XCTAssertNotNil(r, "\(g)")
        }
        let repl = try? JustDriver.compile("let a = 1; const b = 2; var c = 3; a + b", heap: h, options: JustDriverOptions(goal: .repl))
        XCTAssertEqual(repl?.lexicals.sorted(), ["a", "b"])
        // Strictness: the option makes `with` / octal literals errors; a sloppy script accepts them.
        XCTAssertNotNil(try? JustDriver.compile("var o = {}; 010", heap: h, options: JustDriverOptions(goal: .script)))
        XCTAssertThrowsError(try JustDriver.compile("010", heap: h, options: JustDriverOptions(goal: .script, strict: true)))
        // Goals the emitter does not compile yet fail as unsupported, parse errors as located SyntaxErrors.
        for g in [JustGoal.module] {
            do { _ = try JustDriver.compile("1", heap: h, options: JustDriverOptions(goal: g)); XCTFail("\(g) compiled") }
            catch let e as JustDriverError { if case .unsupported = e {} else { XCTFail("\(g): \(e)") } }
            catch { XCTFail("\(error)") }
        }
        // CORE-21: the eval goal compiles (an indirect eval's code: no caller environment).
        XCTAssertNotNil(try? JustDriver.compile("var e = 1; e + 1", heap: h, options: JustDriverOptions(goal: .eval)))
        // BLT-03: the Function body goal compiles (params in the options); its entry evaluates to the function.
        var fo = JustDriverOptions(goal: .functionBody); fo.functionParams = "a"
        XCTAssertNotNil(try? JustDriver.compile("return a", heap: h, options: fo))
        XCTAssertThrowsError(try JustDriver.compile("}); (function(){", heap: h, options: fo))
        XCTAssertThrowsError(try JustDriver.compile("import x from 'y'", heap: h, options: JustDriverOptions(goal: .script)))
        // Module-only syntax parses under the module goal (the emitter is PARSE-21's).
        let buf = JustDriver.makeBuffer("export const a = await 1;"); defer { buf.baseAddress?.deallocate() }
        XCTAssertNoThrow(try JustDriver.parse(UnsafeBufferPointer(buf), atoms: JustParserAtoms(sink: JustAtomSink(heap: h)),
                                              options: JustDriverOptions(goal: .module)))
    }

    func testLineColumnOffsets() {
        let h = newHeap(); defer { justHeapDestroy(h) }
        func err(_ src: String, line: Int = 1, col: Int = 1) -> JustDriverError? {
            var o = JustDriverOptions(goal: .script); o.baseLine = line; o.baseColumn = col
            do { _ = try JustDriver.compile(src, heap: h, options: o) } catch let e as JustDriverError { return e } catch {}
            return nil
        }
        let e1 = err("var a = 1;\nvar b = ;")
        XCTAssertEqual(e1?.line, 2); XCTAssertEqual(e1?.column, 9)
        XCTAssertEqual(e1?.message, "Unexpected token ';'")
        // An inline <script> that starts at line 10, column 5: line 1 of the source is line 10 and shifted columns.
        let e2 = err("var b = ;", line: 10, col: 5)
        XCTAssertEqual(e2?.line, 10); XCTAssertEqual(e2?.column, 13)
        let e3 = err("\n\nvar b = ;", line: 10, col: 5)
        XCTAssertEqual(e3?.line, 12); XCTAssertEqual(e3?.column, 9)
        XCTAssertEqual(e3?.description, "SyntaxError: Unexpected token ';'")
    }

    func testRangeErrorKind() {
        let h = newHeap(); defer { justHeapDestroy(h) }
        let deep = String(repeating: "[", count: 200_000)
        do { _ = try JustDriver.compile(deep, heap: h) ; XCTFail("compiled") }
        catch let e as JustDriverError { XCTAssertEqual(e.errorType, .rangeError, "\(e)") }
        catch { XCTFail("\(error)") }
    }

    func testPublicParseFailure() {
        XCTAssertNoThrow(try JustParser.parse(source: "function f(){ return 1 }"))
        XCTAssertThrowsError(try JustParser.parse(source: "a\nb c d", name: "t.js")) { e in
            let f = e as? JustParser.Failure
            XCTAssertEqual(f?.line, 2); XCTAssertEqual(f?.column, 3)
            XCTAssertEqual(f?.description, "t.js:2:3: SyntaxError: Unexpected identifier 'c'")
        }
        XCTAssertNoThrow(try JustParser.parse(source: "export default 1", module: true))
    }
}
