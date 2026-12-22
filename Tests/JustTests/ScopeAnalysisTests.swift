// ScopeAnalysisTests.swift — PARSE-11 (Compiler/Scope*.swift): scope analysis over the new AST.
//
//   testMatchesPrototypePass  the gate: every JS snippet in the JustTests suites (every string literal of
//                             Tests/JustTests/*.swift) that the prototype compiler compiles: its closure-variable lists
//                             (per function, in order), captured bindings, checked TDZ reads and `this` bindings equal
//                             JustScopes' on the new parser's AST
//   test*                     hand cases (Annex B, arguments, params, classes, super / new.target in arrows, PARSE-12)
//   testCorpusSpeed           JUST_SCOPE_CORPUS=f1:f2 (release): analysis time as a share of parse time

import XCTest
import Foundation
@testable import Just

final class ScopeAnalysisTests: XCTestCase {
    var heap: JustHeapPtr!

    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    func name(_ a: JustAtom) -> String { justAtomTable(heap).name(a) ?? "?" }

    /// Parse + analyze (nil on a parse error).
    func analyze(_ src: String, _ kind: ProgramKind = .script, strict: Bool = false) -> (JustAST, JustScopes)? {
        let bytes = Array(src.utf8)
        return bytes.withUnsafeBufferPointer { b -> (JustAST, JustScopes)? in
            let copy = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(b.count, 1))
            _ = copy.initialize(from: b)
            var o = JustCompileOptions()
            o.kind = kind; o.strict = strict
            let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
            do {
                let ast = try JustParser.parse(source: UnsafeBufferPointer(copy), atoms: atoms, options: o)
                leaked.append(copy)
                return (ast, JustScopes.analyze(ast, atoms: atoms))
            } catch { copy.deallocate(); return nil }
        }
    }
    var leaked: [UnsafeMutableBufferPointer<UInt8>] = []

    /// The facts the prototype logs, computed from JustScopes (functions renumbered by visit order).
    func facts(_ ast: JustAST, _ s: JustScopes) -> (cv: [String], cap: [String], tdz: [String], this: [String]) {
        var ord = [Int32](repeating: -1, count: s.fns.count)
        for i in 0..<s.fns.count { ord[i] = s.fns[i].order }
        func bname(_ b: Int32) -> String {
            let r = s.bindings[Int(b)]
            return r.kind == BK.this ? "<this>" : r.name == 0 ? "<hidden\(r.kind)>" : name(r.name)
        }
        var cv: [(Int32, String)] = [], cap: [String] = [], tdz: [String] = [], this: [String] = []
        for f in 0..<s.fns.count where s.fns[f].order >= 0 {
            let fr = s.fns[f]
            for i in 0..<fr.cvCount {
                let c = s.cvs[Int(fr.cvStart + i)]
                cv.append((ord[f], "cv \(ord[f]) \(ord[Int(s.fnOf(binding: c.binding))]) \(bname(c.binding)) \(c.isLocal)"))
            }
            if fr.thisB >= 0 { this.append("this \(ord[f])") }
        }
        for b in 0..<Int32(s.bindings.count) where s.bindings[Int(b)].flags & BF.captured != 0 {
            cap.append("cap \(ord[Int(s.fnOf(binding: b))]) \(bname(b))")
        }
        for id in 1..<Int32(ast.nodes.count) where ast.kind(id) == .identifier {
            let w = s.word(id)
            if w & RW.tdz != 0 && w & (RW.closure | RW.global | RW.decl) == 0 {
                let b = Int32(w & RW.indexMask) - 1
                tdz.append("tdz \(ord[Int(s.fnOf(binding: b))]) \(bname(b))")
            }
        }
        let cvs = cv.sorted { $0.0 < $1.0 }.map { $0.1 }       // stable: per function, in its own order
        return (cvs, cap.sorted(), tdz.sorted(), this.sorted())
    }

    /// The prototype's pass-2 log for `src`, or nil when it does not compile it.
    func prototypeFacts(_ src: String) -> (cv: [String], cap: [String], tdz: [String], this: [String])? {
        guard let program = try? Parser(src).parseProgram() else { return nil }
        let c = JustCompiler(heap: heap, atoms: justAtomTable(heap), flags: heap.pointee.lowerFlags)
        var log: [String] = []
        c.scopeLog = { log.append($0) }
        guard (try? c.compileScript(program)) != nil else { return nil }
        var cv: [String] = [], cap: [String] = [], tdz: [String] = [], this: [String] = []
        for l in log {
            if l.hasPrefix("cv ") { cv.append(l) } else if l.hasPrefix("cap ") { if !cap.contains(l) { cap.append(l) } }
            else if l.hasPrefix("tdz ") { tdz.append(l) } else if l.hasPrefix("this ") { this.append(l) }
        }
        let cvByFn = cv.enumerated().sorted {
            let a = Int($0.element.split(separator: " ")[1])!, b = Int($1.element.split(separator: " ")[1])!
            return a != b ? a < b : $0.offset < $1.offset
        }.map { $0.element }
        let caps = cap.map { $0.split(separator: " ").dropLast().joined(separator: " ") }    // drop the binding key
        return (cvByFn, caps.sorted(), tdz.sorted(), this.sorted())
    }

    // MARK: The gate

    func testMatchesPrototypePass() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var snippets: [String] = []
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() where f.hasSuffix(".swift") {
            guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) else { continue }
            snippets += swiftStringLiterals(text)
        }
        var seen = Set<String>(), compiled = 0, rejected = 0, withCaptures = 0, withTDZ = 0, withThis = 0, mismatches: [String] = []
        let trace = JustTestEnv.flag("JUST_SCOPE_TRACE")
        for src in snippets where seen.insert(src).inserted {
            if trace { FileHandle.standardError.write(("--- " + src + "\n").data(using: .utf8)!) }
            if src.contains("\\u{") { continue }                 // the prototype lexer traps on huge \u{…} escapes
            guard let p = prototypeFacts(src) else { continue }
            guard let (ast, s) = analyze(src) else { rejected += 1; continue }   // early errors the prototype misses
            compiled += 1
            let m = facts(ast, s)
            if !p.cv.isEmpty { withCaptures += 1 }
            if !p.tdz.isEmpty { withTDZ += 1 }
            if !p.this.isEmpty { withThis += 1 }
            if m.cv != p.cv || m.cap != p.cap || m.tdz != p.tdz || m.this != p.this {
                mismatches.append("""
                    \(src)
                      proto cv \(p.cv) cap \(p.cap) tdz \(p.tdz) this \(p.this)
                      new   cv \(m.cv) cap \(m.cap) tdz \(m.tdz) this \(m.this)
                    """)
            }
        }
        print("PARSE-11 gate: \(snippets.count) literals, \(seen.count) distinct, \(compiled) compiled by the prototype "
              + "(\(rejected) more rejected by the new parser's early errors; \(withCaptures) with closure variables, \(withTDZ) with checked TDZ reads, \(withThis) with captured this); "
              + "\(mismatches.count) mismatches")
        for m in mismatches.prefix(20) { print(m) }
        XCTAssertGreaterThan(compiled, 200)
        XCTAssertEqual(mismatches.count, 0)
    }

    /// String literals of a Swift source ("…" without interpolation, and """…""" blocks), unescaped.
    func swiftStringLiterals(_ text: String) -> [String] {
        var out: [String] = []
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces).hasSuffix("\"\"\"") && line.filter({ $0 == "\"" }).count == 3 {
                var body: [String] = []
                var j = i + 1
                while j < lines.count && !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("\"\"\"") { body.append(lines[j]); j += 1 }
                if j < lines.count {
                    let indent = lines[j].prefix { $0 == " " }.count
                    let s = body.map { String($0.dropFirst(min(indent, $0.prefix { $0 == " " }.count))) }.joined(separator: "\n")
                    if !s.contains("\\(") { out.append(unescape(s)) }
                }
                i = j + 1
                continue
            }
            var chars = Array(line), k = 0
            while k < chars.count {
                if chars[k] == "/" && k + 1 < chars.count && chars[k + 1] == "/" { break }
                if chars[k] == "\"" {
                    var e = k + 1, raw = ""
                    var ok = false
                    while e < chars.count {
                        if chars[e] == "\\" && e + 1 < chars.count { raw.append(chars[e]); raw.append(chars[e + 1]); e += 2; continue }
                        if chars[e] == "\"" { ok = true; break }
                        raw.append(chars[e]); e += 1
                    }
                    if ok && !raw.contains("\\(") && raw.count >= 3 { out.append(unescape(raw)) }
                    k = e + 1
                    continue
                }
                k += 1
            }
            chars.removeAll()
            i += 1
        }
        return out
    }
    func unescape(_ s: String) -> String {
        var r = "", it = Array(s), i = 0
        while i < it.count {
            if it[i] == "\\" && i + 1 < it.count {
                switch it[i + 1] {
                case "n": r.append("\n"); case "t": r.append("\t"); case "r": r.append("\r"); case "0": r.append("\0")
                default: r.append(it[i + 1])
                }
                i += 2
            } else { r.append(it[i]); i += 1 }
        }
        return r
    }
}

// MARK: - A dense corpus for the prototype comparison (only constructs the prototype compiles)

extension ScopeAnalysisTests {
    static let prototypeCorpus: [String] = [
        "function f(){ var a = 1; return function(){ return a; }; } f()();",
        "function f(a, b){ return () => a + b; } f(1, 2)();",
        "function f(){ let x = 1; { let y = 2; return () => x + y; } } f()();",
        "function f(){ var a = 0; function g(){ return function(){ return a; }; } return g()(); } f();",
        "function f(){ var a = 0, b = 1; function g(){ return b; } return () => a + g(); } f()();",
        "function o(){ var x = 1; return function m(){ return function i(){ return x; }; }; } o()()();",
        "function o(){ var x = 1, y = 2; return function(){ var z = y; return function(){ return x + z; }; }; } o()()();",
        "let s = 0; for (let i = 0; i < 3; i++) { s += i; } s;",
        "function f(){ var fs = 0; for (let i = 0; i < 3; i++) { fs = () => i; } return fs(); } f();",
        "function f(){ { x; } let x = 1; return x; } 0;",
        "function f(){ let x = 1; x; x = 2; return x; } f();",
        "function f(){ let x = x + 1; return x; } 0;",
        "function f(){ const c = 1; function g(){ return c; } return g(); } f();",
        "function f(){ g(); let v = 1; function g(){ return v; } return v; } 0;",
        "function f(n){ switch (n) { case 1: let a = 1; return a; case 2: return a; } return 0; } f(1);",
        "function f(n){ switch (n) { case 1: let a = 1; return () => a; } return 0; } f(1);",
        "function f(){ try { throw 1; } catch (e) { return () => e; } } f()();",
        "function f(){ try { return 1; } finally { let q = 2; q; } } f();",
        "function f(){ var t = this; return () => this; } f();",
        "function f(){ return () => () => this; } f()()();",
        "var a = () => this; a();",
        "function P(x){ this.x = x; this.g = () => this.x; } new P(1).g();",
        "function f(){ let a = 1; while (a < 3) { let b = a; a = a + b; } return a; } f();",
        "function f(){ let a = 1; do { a++; } while (a < 3); return a; } f();",
        "function f(){ var k = 0; for (var i = 0; i < 2; i++) { let j = i; k = function(){ return j + i; }; } return k(); } f();",
        "function f(){ let a = 1; if (a) { let a = 2; return () => a; } return 0; } f()();",
        "function f(){ let x = 1; return function(){ let y = x; return function(){ return y + x; }; }; } f()()();",
        "function* g(){ let a = 1; yield a; return () => a; } g().next();",
        "async function af(){ let a = 1; await 0; return () => a; } af();",
        "{ let z = 1; var q = () => z; } q();",
        "{ function hz(){ return 1; } } 0;",
        "function f(){ { function h(){ return 1; } return h(); } } f();",
        "function f(){ var x = 1; { let x = 2; } return () => x; } f()();",
        "l1: for (let i = 0; i < 2; i++) { for (let j = 0; j < 2; j++) { if (j) continue l1; } } 0;",
        "function f(){ let a = 1; let b = () => a; let c = () => b(); return c(); } f();",
        "function f(a){ a = a + 1; return () => a; } f(1)();",
        "function f(){ var u; u = 1; return u; } f();",
        "function f(){ let r = 0; for (const k of [1]) {} return r; } 0;",
        "function f(o){ let n = 0; for (const k in o) { n = () => k; } return n; } f({a: 1});",
        "function f(o){ for (let k of k) {} } 0;",
        "function f(){ let i = 0; for (; i < 3; ) { i++; } return () => i; } f()();",
        "function f(){ let a = 0; a++; ++a; a += 2; return a; } f();",
        "function f(){ let b; b = 3; return b; } f();",
        "function f(c){ let v = c ? 1 : 2; return c && v || 0; } f(1);",
        "function f(){ var g = function(){ return this; }; return g; } f();",
        "function f(){ return { m: () => this }; } f();",
        "function f(){ let a = 1; return { a: a, g: function(){ return a; } }; } f();",
    ]

    func testPrototypeCorpus() {
        var compared = 0, mismatches: [String] = []
        for src in Self.prototypeCorpus {
            guard let p = prototypeFacts(src), let (ast, s) = analyze(src) else { continue }
            compared += 1
            let m = facts(ast, s)
            if m.cv != p.cv || m.cap != p.cap || m.tdz != p.tdz || m.this != p.this {
                mismatches.append("\(src)\n  proto \(p)\n  new   \(m)")
            }
        }
        print("PARSE-11 corpus: \(compared)/\(Self.prototypeCorpus.count) compiled by the prototype, \(mismatches.count) mismatches")
        for m in mismatches { print(m) }
        XCTAssertGreaterThan(compared, 35)
        XCTAssertEqual(mismatches.count, 0)
    }
}
