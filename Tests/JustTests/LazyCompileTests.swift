// LazyCompileTests.swift — PARSE-13 (Parser/Preparse.swift, Compiler/Lazy.swift): preparse + lazy compile.
//
//   testEarlyErrorsIdentical   every EarlyErrorTests case and every ParserTests error case gives the same verdict,
//                              message and offset with lazy (lazyMinBytes 0) as eager
//   testSnippets              hand cases: records, deferred errors, nested bodies, eval/with fallback, recursion
//   testScopesIdentical       outer analysis with records == eager analysis (closure-variable lists, binding flags)
//                             and the first-call compile of every dropped body == the eager analysis of that function
//   testCorpus                JUST_LAZY_CORPUS=dir-or-file:… (+ JUST_LAZY_MIN=bytes): the same checks on real files, and
//                             with JUST_LAZY_MEASURE=1 the measurements of docs/JUST_PARSER.md §11 (release build)

import XCTest
import Foundation
@testable import Just

final class LazyCompileTests: XCTestCase {
    var heap: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    struct Parsed { var ast: JustAST?; var scopes: JustScopes?; var atoms: JustParserAtoms; var err: JustParseError? }

    func opts(_ kind: ProgramKind, lazy: Bool, min: Int = 0) -> JustCompileOptions {
        var o = JustCompileOptions()
        o.kind = kind; o.lazy = lazy; o.lazyMinBytes = min
        o.maxStackBytes = 4 << 20
        return o
    }

    func parse(_ b: UnsafeBufferPointer<UInt8>, _ kind: ProgramKind, lazy: Bool, min: Int = 0, analyze: Bool = true) -> Parsed {
        let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
        do throws(JustParseError) {
            let ast = try JustParser.parse(source: b, atoms: atoms, options: opts(kind, lazy: lazy, min: min))
            return Parsed(ast: ast, scopes: analyze ? JustScopes.analyze(ast, atoms: atoms) : nil, atoms: atoms, err: nil)
        } catch { return Parsed(ast: nil, scopes: nil, atoms: atoms, err: error) }
    }

    func withSource<R>(_ s: String, _ f: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        let bytes = Array(s.utf8)
        return bytes.withUnsafeBufferPointer(f)
    }

    func name(_ a: JustAtom) -> String { justAtomTable(heap).name(a) ?? "?" }

    // MARK: errors

    func testEarlyErrorsIdentical() {
        var n = 0
        for (src, mode, _, _) in EarlyErrorTests.cases {
            let kind: ProgramKind = mode == .module ? .module : .script
            if mode == .function { continue }
            withSource(src) { b in
                var oe = opts(kind, lazy: false); oe.strict = mode == .strict
                var ol = opts(kind, lazy: true); ol.strict = mode == .strict
                func run(_ o: JustCompileOptions) -> (String, Int) {
                    do throws(JustParseError) {
                        _ = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o)
                        return ("", 0)
                    } catch { return (error.message, error.offset) }
                }
                let (me, oe1) = run(oe), (ml, ol1) = run(ol)
                XCTAssertEqual(ml, me, "\(mode) \(src.debugDescription)")
                XCTAssertEqual(ol1, oe1, "offset \(mode) \(src.debugDescription)")
                n += 1
            }
        }
        XCTAssertGreaterThan(n, 100)
    }

    /// Early errors inside bodies, wrapped so the function is dropped, and the ordering rules.
    func testWrappedEarlyErrors() {
        var n = 0
        for (src, mode, _, _) in EarlyErrorTests.cases where mode == .script || mode == .strict {
            for wrap in ["function f(a, b) { %s }", "var o = { m() { %s } };", "x = function g() { %s };",
                         "function p() { function q() { %s } } let z; let z;", "%s\nfunction r() { let k; let k; }"] {
                let s = wrap.replacingOccurrences(of: "%s", with: src)
                withSource(s) { b in
                    func run(_ lazy: Bool) -> (String, Int) {
                        var o = opts(.script, lazy: lazy); o.strict = mode == .strict
                        do throws(JustParseError) {
                            _ = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o)
                            return ("", 0)
                        } catch { return (error.message, error.offset) }
                    }
                    let e = run(false), l = run(true)
                    XCTAssertEqual(l.0, e.0, s.debugDescription)
                    XCTAssertEqual(l.1, e.1, "offset " + s.debugDescription)
                    n += 1
                }
            }
        }
        XCTAssertGreaterThan(n, 300)
    }

    // MARK: scopes

    /// A comparable fingerprint of one analysis keyed by source position, not indices.
    struct Fact: Hashable { var key: String }

    /// Per function (key = "srcStart-srcEnd"): its closure-variable names in order.
    func closureFacts(_ ast: JustAST, _ s: JustScopes, skip: Set<Int32> = []) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for i in 1..<ast.funcs.count {
            let f = ast.funcs[i]
            if s.fns.count <= i || s.fns[i].order < 0 { continue }
            let fr = s.fns[i]
            var names: [String] = []
            for j in 0..<fr.cvCount {
                let c = s.cvs[Int(fr.cvStart + j)]
                let r = s.bindings[Int(c.binding)]
                names.append(r.name == 0 ? "<hidden\(r.kind)>" : name(r.name))
            }
            out["\(f.srcStart)-\(f.srcEnd)"] = names
        }
        return out
    }

    /// Binding flags of every named binding in functions that exist in the lazy analysis, keyed by position.
    func bindingFacts(_ ast: JustAST, _ s: JustScopes) -> [String: UInt16] {
        var out: [String: UInt16] = [:]
        let mask = BF.captured | BF.assigned | BF.referenced | BF.needsTDZ
        for b in 0..<s.bindings.count {
            let r = s.bindings[b]
            if r.name == 0 { continue }
            let sc = s.scopes[Int(r.scope)]
            let st = sc.node == 0 ? 0 : ast.nodes[Int(sc.node)].start
            let k = "\(st)/\(sc.kind)/\(name(r.name))/\(r.kind)"
            out[k, default: 0] |= r.flags & mask
        }
        return out
    }

    /// Eager vs lazy on `b`: outer facts equal; every dropped body compiles and matches the eager function.
    @discardableResult
    func compareScopes(_ b: UnsafeBufferPointer<UInt8>, _ kind: ProgramKind, min: Int, label: String) -> Int {
        let tr = JustTestEnv.flag("JUST_LAZY_TRACE")
        if tr { print("eager"); fflush(stdout) }
        let e = parse(b, kind, lazy: false)
        if tr { print("lazy"); fflush(stdout) }
        let l = parse(b, kind, lazy: true, min: min)
        if tr { print("compare"); fflush(stdout) }
        if e.err != nil || l.err != nil {
            XCTAssertEqual(l.err?.message, e.err?.message, label)
            return 0
        }
        let ea = e.ast!, es = e.scopes!, la = l.ast!, ls = l.scopes!
        // Outer analysis: every function the lazy AST still has a body for, and the stubs' closure variables.
        let ec = closureFacts(ea, es), lc = closureFacts(la, ls)
        for (k, v) in lc { XCTAssertEqual(ec[k] ?? ["?"], v, "closure vars of \(k) in \(label)") }
        let eb = bindingFacts(ea, es), lb = bindingFacts(la, ls)
        for (k, v) in lb { XCTAssertEqual(eb[k] ?? 0xFFFF, v, "binding \(k) in \(label)") }
        // Order numbers of the functions after the dropped ones.
        for i in 1..<la.funcs.count where ls.fns[i].order >= 0 {
            let f = la.funcs[i]
            if let ei = (1..<ea.funcs.count).first(where: { ea.funcs[$0].srcStart == f.srcStart && ea.funcs[$0].srcEnd == f.srcEnd }) {
                XCTAssertEqual(ls.fns[i].order, es.fns[ei].order, "order of \(f.srcStart) in \(label)")
            }
        }
        // First call of every dropped body (recursively through the units).
        var compiled = 0
        var work: [(JustAST, JustScopes)] = [(la, ls)]
        while let (ast, sc) = work.popLast() {
            for i in 1..<ast.funcs.count where ast.funcs[i].flags & FF.lazy != 0 {
                if tr { print("payload", i); fflush(stdout) }
                let p = JustLazy.payload(ast: ast, scopes: sc, funcIndex: Int32(i), options: opts(kind, lazy: true, min: min))
                let unit: JustLazyUnit
                do throws(JustParseError) { unit = try JustLazy.compile(p, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap))) }
                catch { XCTFail("lazy compile failed: \(error.message) in \(label)"); continue }
                if tr { print("compiled", i); fflush(stdout) }
                compiled += 1
                let f = ast.funcs[i]
                let uf = unit.ast.funcs[1]
                XCTAssertEqual(uf.srcStart, f.srcStart); XCTAssertEqual(uf.srcEnd, f.srcEnd)
                XCTAssertEqual(uf.length, f.length)
                // The unit's function vs the eager one: closure variables in order and the usual flags.
                guard let ei = (1..<ea.funcs.count).first(where: { ea.funcs[$0].srcStart == f.srcStart && ea.funcs[$0].srcEnd == f.srcEnd }) else {
                    XCTFail("no eager twin of \(f.srcStart) in \(label)"); continue
                }
                let seedNames = p.seeds.map { name($0.name) }
                let efr = es.fns[ei]
                var en: [String] = []
                for j in 0..<efr.cvCount { en.append(name(es.bindings[Int(es.cvs[Int(efr.cvStart + j)].binding)].name)) }
                XCTAssertEqual(seedNames, en, "seeds of \(f.srcStart) in \(label)")
                let ufr = unit.scopes.fns[1]
                var un: [String] = []
                for j in 0..<ufr.cvCount { un.append(name(unit.scopes.bindings[Int(unit.scopes.cvs[Int(ufr.cvStart + j)].binding)].name)) }
                XCTAssertEqual(un, en, "unit closure vars of \(f.srcStart) in \(label)")
                let interesting = SFF.usesThis | SFF.usesArguments | SFF.needsArguments | SFF.mappedArguments | SFF.usesNewTarget
                    | SFF.usesSuperProperty | SFF.usesSuperCall | SFF.strict | SFF.paramScope
                XCTAssertEqual(ufr.flags & interesting, efr.flags & interesting, "flags of \(f.srcStart) in \(label)")
                // Nested functions of the unit that are not dropped again equal the eager ones.
                let uc = closureFacts(unit.ast, unit.scopes)
                for (k, v) in uc where k != "\(f.srcStart)-\(f.srcEnd)" { XCTAssertEqual(ec[k] ?? ["?"], v, "nested \(k) in \(label)") }
                work.append((unit.ast, unit.scopes))
            }
        }
        return compiled
    }

    static let snippets: [String] = [
        "var g = 1; function f(a) { var x = a + g; return function () { return x + g + a; }; } f(1)()",
        "let a = 1; const c = 2; function f() { a = 3; return c; } function h() { return a + f(); }",
        "function outer() { let t = 1; function mid() { function inner() { return t++; } return inner; } return mid; }",
        "function f(a, b = () => a) { var a; return b; }",
        "function f() { return this.x + arguments.length; } var o = { m() { return super.toString; }, get p() { return 1; } };",
        "function f() { return () => this + arguments; } function g() { return new.target; }",
        "var x = function named(n) { return n ? named(n - 1) : x; };",
        "function f() { { function k() { return z; } } var z = 1; return k; }",
        "'use strict'; function f(a) { 'use strict'; let q = 1; return () => q + a; }",
        "function* g() { var v = yield 1; return v; } async function a() { await 1; for await (const q of []) {} }",
        "function f() { class A { #p = 1; m() { return this.#p; } } return new A; }",
        "function f() { try { throw 1 } catch (e) { return () => e } finally { var r = 2 } }",
        "function f() { switch (1) { case 1: let u = 1; return () => u; } }",
        "function f(x) { for (let i = 0; i < 3; i++) { x[i] = () => i; } return x; }",
        "var a; function f() { return eval('a'); }",                // eval: the whole unit goes eager
        "var o = {}; with (o) { function f() { return q; } }",
        "function f() { with (o) { return q; } } var q;",
        "function f() { return typeof zz + delete yy.u; } var zz;",
        "let l1; function f() { return function() { return function() { return l1 = 1; }; }; }",
        "function f({a, b: [c]}, ...r) { return () => a + c + r; }",
        "label: { function f() { return label; } }",
        "function f() { var arguments; return () => arguments; }",
        "function f() { return () => () => this; } var t = { f() { return () => super.x; } };",
        "function f(a) { return class extends a { static s = a; m() { return super.m() + a; } }; }",
        "var m = { a() { return 1 }, b() { return m.a() }, set z(v) { m = v } };",
        "function f() { 'use strict'; function g() { return eval; } return g; }",
    ]

    func testSnippets() {
        var compiled = 0
        for s in Self.snippets {
            if JustTestEnv.flag("JUST_LAZY_TRACE") { print("snippet:", s); fflush(stdout) }
            for kind in [ProgramKind.script, .module] {
                withSource(s) { b in compiled += compareScopes(b, kind, min: 0, label: s) }
            }
        }
        XCTAssertGreaterThan(compiled, 30)
    }

    /// Records, shapes and the arena rewind on a simple case.
    func testRecord() {
        let src = "var g; function f(a) { var x = a + g; return function () { return x + g + h; }; } function h() {}"
        withSource(src) { b in
            let l = parse(b, .script, lazy: true)
            let ast = l.ast!
            XCTAssertEqual(ast.funcs.count, 3)                           // program, f, h (the inner function was dropped with f)
            XCTAssertTrue(ast.funcs[1].flags & FF.lazy != 0)
            XCTAssertTrue(ast.funcs[2].flags & FF.lazy != 0)
            let t = ast.lazy!
            let r = t.records[Int(ast.funcs[1].lazy)]
            // f's free names: g, h (x and a are its own; the inner function takes x, g, h through it).
            let names = (0..<r.freeCount).map { name(JustAtom(truncatingIfNeeded: t.free[Int(r.freeStart + $0)])) }
            XCTAssertEqual(names, ["g", "h"])
            XCTAssertEqual(r.orderCount, 1)
        }
    }

    func testEvalFallsBack() {
        withSource("function f() { return 1 + 2 + 3; } var q = eval('1');") { b in
            let l = parse(b, .script, lazy: true)
            XCTAssertEqual(l.ast!.funcs[1].flags & FF.lazy, 0)
        }
        withSource("function f() { return eval('1'); } function g() { return 1; }") { b in
            let l = parse(b, .script, lazy: true)
            XCTAssertEqual(l.ast!.funcs[1].flags & FF.lazy, 0)
            XCTAssertEqual(l.ast!.funcs[2].flags & FF.lazy, 0)           // fallback: the whole unit is eager
        }
    }

    // MARK: corpus

    func files(_ list: String) -> [String] {
        var out: [String] = []
        for p in list.split(separator: ":").map(String.init) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let e = FileManager.default.enumerator(atPath: p)
                while let f = e?.nextObject() as? String { if f.hasSuffix(".js") { out.append(p + "/" + f) } }
            } else { out.append(p) }
        }
        return out.sorted()
    }

    func testCorpus() throws {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["JUST_LAZY_CORPUS"] else { throw XCTSkip("JUST_LAZY_CORPUS not set") }
        let min = Int(env["JUST_LAZY_MIN"] ?? "0") ?? 0
        let maxBytes = Int(env["JUST_LAZY_MAXBYTES"] ?? "400000") ?? 400000
        var ok = 0, compiled = 0
        for path in files(list) {
            guard let data = FileManager.default.contents(atPath: path), data.count <= maxBytes else { continue }
            let bytes = [UInt8](data)
            bytes.withUnsafeBufferPointer { b in
                for kind in [ProgramKind.script, .module] {
                    let e = parse(b, kind, lazy: false, analyze: false)
                    if e.err != nil && kind == .script { continue }
                    if e.err != nil { return }
                    compiled += compareScopes(b, kind, min: min, label: path)
                    ok += 1
                    return
                }
            }
        }
        print("lazy corpus: \(ok) files, \(compiled) bodies compiled and compared")
        XCTAssertGreaterThan(ok, 0)
    }
}

extension LazyCompileTests {
    /// `JUST_LAZY_CORPUS=… JUST_LAZY_MEASURE=1 [JUST_LAZY_MINS=128,1024] [JUST_LAZY_REPS=5]` (release): per `lazyMinBytes`,
    /// totals over the corpus of: eager parse(+validate) and analysis, lazy parse and analysis, AST nodes (eager / retained /
    /// peak), first-call cost of every dropped top-level body (re-parse + analysis; the 100 %-called worst case), and the
    /// whole-file lex time (the floor of any preparser that must tokenize every byte).
    func testMeasure() throws {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["JUST_LAZY_CORPUS"], env["JUST_LAZY_MEASURE"] != nil else { throw XCTSkip("JUST_LAZY_MEASURE not set") }
        let mins = (env["JUST_LAZY_MINS"] ?? "128").split(separator: ",").compactMap { Int($0) }
        let reps = Int(env["JUST_LAZY_REPS"] ?? "5") ?? 5
        let verbose = env["JUST_LAZY_VERBOSE"] != nil
        func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
        struct Tot { var eP = 0.0, eA = 0.0, lP = 0.0, lA = 0.0, call = 0.0, lex = 0.0, bytes = 0, bodyBytes = 0
            var eNodes = 0, rNodes = 0, pNodes = 0, funcs = 0, lazyFuncs = 0, files = 0, fallback = 0, eBytes = 0, lBytes = 0 }
        var tot = [Int: Tot]()
        for path in files(list) {
            guard let data = FileManager.default.contents(atPath: path) else { continue }
            let bytes = [UInt8](data)
            bytes.withUnsafeBufferPointer { b in
                var kind = ProgramKind.script
                if parse(b, .script, lazy: false, analyze: false).err != nil {
                    kind = .module
                    if parse(b, .module, lazy: false, analyze: false).err != nil { return }
                }
                // eager
                var eP = Double.infinity, eA = Double.infinity
                var ea: Parsed? = nil
                for _ in 0..<reps {
                    let t0 = now()
                    let p = parse(b, kind, lazy: false, analyze: false)
                    eP = min(eP, now() - t0)
                    let t1 = now()
                    let s = JustScopes.analyze(p.ast!, atoms: p.atoms)
                    eA = min(eA, now() - t1)
                    ea = Parsed(ast: p.ast, scopes: s, atoms: p.atoms, err: nil)
                }
                // whole-file lex
                var lexT = Double.infinity
                for _ in 0..<reps {
                    let arena = JustLitArena()
                    let t0 = now()
                    let lx = JustLexer(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), arena: arena, options: opts(kind, lazy: false))
                    lx.standalone = true
                    do throws(JustParseError) { while true { try lx.next(); if lx.token.type == JT.eof { break } } } catch {}
                    lexT = min(lexT, now() - t0)
                }
                for m in mins {
                    var lP = Double.infinity, lA = Double.infinity, call = Double.infinity
                    var lp: Parsed? = nil
                    for _ in 0..<reps {
                        let t0 = now()
                        let p = parse(b, kind, lazy: true, min: m, analyze: false)
                        lP = min(lP, now() - t0)
                        let t1 = now()
                        let s = JustScopes.analyze(p.ast!, atoms: p.atoms)
                        lA = min(lA, now() - t1)
                        lp = Parsed(ast: p.ast, scopes: s, atoms: p.atoms, err: nil)
                    }
                    let la = lp!.ast!
                    // first call of every dropped body that is not itself inside a dropped body (the 100 % case)
                    var lazyCount = 0, body = 0
                    for i in 1..<la.funcs.count where la.funcs[i].flags & FF.lazy != 0 { lazyCount += 1; body += Int(la.funcs[i].bodyEnd - la.funcs[i].bodyStart) }
                    var payloads: [JustLazyPayload] = []
                    for i in 1..<la.funcs.count where la.funcs[i].flags & FF.lazy != 0 {
                        payloads.append(JustLazy.payload(ast: la, scopes: lp!.scopes!, funcIndex: Int32(i), options: opts(kind, lazy: true, min: m)))
                    }
                    for _ in 0..<max(1, reps / 2) {
                        let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
                        let t0 = now()
                        for p in payloads { _ = try? JustLazy.compile(p, atoms: atoms) }
                        call = min(call, now() - t0)
                    }
                    var t = tot[m] ?? Tot()
                    t.eP += eP; t.eA += eA; t.lP += lP; t.lA += lA; t.call += payloads.isEmpty ? 0 : call; t.lex += lexT
                    t.bytes += b.count; t.bodyBytes += body
                    t.eNodes += ea!.ast!.nodeCount; t.rNodes += la.nodeCount; t.funcs += la.funcs.count; t.lazyFuncs += lazyCount
                    t.eBytes += ea!.ast!.bytes; t.lBytes += la.bytes + (la.lazy?.bytes ?? 0)
                    t.files += 1
                    tot[m] = t
                    if verbose {
                        print(String(format: "  %@ %d B min=%d eager %.2f+%.2f lazy %.2f+%.2f call-all %.2f lex %.2f lazyFns %d/%d nodes %d -> %d",
                                     (path as NSString).lastPathComponent, b.count, m, eP * 1e3, eA * 1e3, lP * 1e3, lA * 1e3, call * 1e3, lexT * 1e3,
                                     lazyCount, la.funcs.count, ea!.ast!.nodeCount, la.nodeCount))
                    }
                }
            }
        }
        for m in mins {
            let t = tot[m] ?? Tot()
            let e = t.eP + t.eA, l = t.lP + t.lA
            let fstar = t.call > 0 ? (e - l) / t.call : 0
            print(String(format: "LAZY min=%d: %d files %.1f MB | eager parse %.1f + scope %.1f = %.1f ms | lazy parse %.1f + scope %.1f = %.1f ms (%+.1f%%) | first-call all %.1f ms | lex whole file %.1f ms | body bytes %.0f%% | nodes eager %d retained %d (%.0f%%) | lazy fns %d/%d | break-even called fraction %.2f",
                         m, t.files, Double(t.bytes) / 1e6, t.eP * 1e3, t.eA * 1e3, e * 1e3, t.lP * 1e3, t.lA * 1e3, l * 1e3, 100 * (l - e) / e,
                         t.call * 1e3, t.lex * 1e3, 100 * Double(t.bodyBytes) / Double(max(t.bytes, 1)), t.eNodes, t.rNodes,
                         100 * Double(t.rNodes) / Double(max(t.eNodes, 1)), t.lazyFuncs, t.funcs, fstar))
        }
    }
}
