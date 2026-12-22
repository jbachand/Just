// ScopeAnalysisCases.swift — PARSE-11 semantic cases beyond the prototype's subset (Annex B, arguments, parameter
// scopes, classes and field regions, super / new.target in arrows, modules, PARSE-12 consumption).
//
// `refs(src)` lists every identifier / private name in source order as `name:K` where K is L (local binding),
// C (closure variable), G (global / script-level), with `!` = TDZ check, `d` = the declaration itself,
// `~` = dynamic (PARSE-12: passes a `with` / var object). Binding kinds by name: `kinds(src)`.

import XCTest
import Foundation
@testable import Just

extension ScopeAnalysisTests {
    func refs(_ src: String, _ kind: ProgramKind = .script) -> String {
        guard let (ast, s) = analyze(src, kind) else { return "PARSE ERROR" }
        var items: [(UInt32, String)] = []
        for id in 1..<Int32(ast.nodes.count) {
            let k = ast.kind(id)
            guard k == .identifier || k == .privateName else { continue }
            let w = s.word(id)
            if w == 0 { continue }
            var t = w & RW.closure != 0 ? "C" : w & RW.global != 0 ? "G" : "L"
            if w & RW.decl != 0 { t += "d" }
            if w & RW.tdz != 0 { t += "!" }
            if w & RW.dynamic != 0 { t += "~" }
            items.append((ast[id].start, "\(ast.text(id)):\(t)"))
        }
        return items.sorted { $0.0 < $1.0 }.map { $0.1 }.joined(separator: " ")
    }
    /// The function record of the n-th function in source order (0 = program).
    func fnRec(_ s: JustScopes, _ ast: JustAST, _ n: Int) -> JustFnScope {
        let order = (1..<ast.funcs.count).sorted { ast.funcs[$0].srcStart < ast.funcs[$1].srcStart }
        return s.fns[n == 0 ? 0 : order[n - 1]]
    }
    func bindingFlags(_ s: JustScopes, _ name: String) -> [UInt16] {
        (0..<s.bindings.count).filter { s.bindings[$0].name != 0 && self.name(s.bindings[$0].name) == name }.map { s.bindings[$0].flags }
    }

    func testAnnexB() {
        // Sloppy: the block function has a var twin the earlier call sees; the block sees its own binding.
        XCTAssertEqual(refs("function f(){ g(); { function g(){} g(); } }"), "f:Gd g:L g:Ld g:L")
        let (_, s) = analyze("function f(){ g(); { function g(){} } }")!
        XCTAssertEqual(bindingFlags(s, "g").filter { $0 & BF.annexB != 0 }.count, 1)
        XCTAssertEqual(bindingFlags(s, "g").filter { $0 & BF.annexBVar != 0 }.count, 1)
        // Strict, lexical conflict, parameter of the same name, generator: no twin.
        XCTAssertEqual(refs("'use strict'; function f(){ g; { function g(){} } }"), "f:Gd g:G g:Ld")
        XCTAssertEqual(refs("function f(){ let g; { function g(){} } g; }"), "f:Gd g:Ld g:Ld g:L")
        XCTAssertEqual(refs("function f(g){ { function g(){} } g; }"), "f:Gd g:Ld g:Ld g:L")
        XCTAssertEqual(bindingFlags(analyze("function f(){ { function* g(){} } }")!.1, "g").count, 1)
        // Script level: a global var twin; an if body gets its own scope.
        let (_, t) = analyze("{ function h(){} } if (1) function k(){}")!
        XCTAssertEqual(bindingFlags(t, "h").filter { $0 & (BF.annexBVar | BF.global) == BF.annexBVar | BF.global }.count, 1)
        XCTAssertEqual(bindingFlags(t, "k").count, 2)
        // Switch cases are one block.
        XCTAssertEqual(bindingFlags(analyze("function f(x){ switch (x) { case 1: function q(){} } q; }")!.1, "q").count, 2)
    }

    func testArguments() {
        let (a1, s1) = analyze("function f(a){ return arguments[0]; }")!
        let f1 = fnRec(s1, a1, 1)
        XCTAssertNotEqual(f1.flags & SFF.needsArguments, 0)
        XCTAssertNotEqual(f1.flags & SFF.mappedArguments, 0)
        XCTAssertNotEqual(a1.funcs[1].flags & FF.usesArguments, 0)
        let (a2, s2) = analyze("function f(a = 1){ return arguments; }")!
        XCTAssertEqual(fnRec(s2, a2, 1).flags & SFF.mappedArguments, 0)
        XCTAssertEqual(analyze("'use strict'; function f(a){ return arguments; }").map { fnRec($0.1, $0.0, 1).flags & SFF.mappedArguments }, 0)
        // Through arrows: the arrow captures the function's object.
        XCTAssertEqual(refs("function f(){ return () => arguments; }"), "f:Gd arguments:C")
        let (a3, s3) = analyze("function f(){ return () => () => arguments; }")!
        XCTAssertNotEqual(fnRec(s3, a3, 1).flags & SFF.needsArguments, 0)
        XCTAssertNotEqual(fnRec(s3, a3, 2).flags & SFF.usesArguments, 0)
        // Shadowing: a parameter, a lexical; `var arguments` is the object's binding; program level is a global.
        XCTAssertEqual(refs("function f(arguments){ return arguments; }"), "f:Gd arguments:Ld arguments:L")
        let (a4, s4) = analyze("function f(){ let arguments = 1; return arguments; }")!
        XCTAssertEqual(fnRec(s4, a4, 1).flags & SFF.needsArguments, 0)
        let (_, s5) = analyze("function f(){ var arguments; return arguments; }")!
        XCTAssertEqual(bindingFlags(s5, "arguments").filter { $0 & BF.argumentsObject != 0 }.count, 1)
        XCTAssertEqual(refs("arguments; () => arguments;"), "arguments:G arguments:G")
        // Class field initializers have no arguments object; a static block's arrow cannot see one either.
        XCTAssertEqual(bindingFlags(analyze("function f(){ return class { static { () => 0; } }; }")!.1, "arguments").count, 0)
    }

    func testParameterScope() {
        // A later parameter read by an earlier default is in its TDZ; an earlier one is not.
        XCTAssertEqual(refs("function f(a = b, b){}"), "f:Gd a:Ld b:L! b:Ld")
        XCTAssertEqual(refs("function f(a, b = a){}"), "f:Gd a:Ld b:Ld a:L")
        // Parameter expressions do not see the body; a body var named like a parameter is a copy.
        XCTAssertEqual(refs("function f(a = () => x){ var x; }"), "f:Gd a:Ld x:G x:Ld")
        let (_, s) = analyze("function f(a = 1){ var a; return a; }")!
        XCTAssertEqual(bindingFlags(s, "a").filter { $0 & BF.paramCopy != 0 }.count, 1)
        // Closures over parameters check the TDZ only with parameter expressions.
        XCTAssertEqual(refs("function f(a){ return () => a; }"), "f:Gd a:Ld a:C")
        XCTAssertEqual(refs("function f(a, b = () => a){}"), "f:Gd a:Ld b:Ld a:C!")
        // A named function expression's own name, shadowed by a parameter.
        XCTAssertEqual(refs("(function g(){ return g; }); (function g(g){ return g; });"), "g:Ld g:L g:Ld g:Ld g:L")
    }

    func testLexicalTDZ() {
        XCTAssertEqual(refs("{ C; class C {} C; }"), "C:L! C:Ld C:L")
        XCTAssertEqual(refs("{ let x = x; x; }"), "x:Ld x:L! x:L")
        XCTAssertEqual(refs("{ let [a, b = a] = [b]; }"), "a:Ld b:Ld a:L b:L!")
        XCTAssertEqual(refs("{ for (let k of k) { k; } }"), "k:Ld k:L! k:L")
        XCTAssertEqual(refs("switch (1) { case 0: let a; a; }"), "a:Ld a:L!")
        XCTAssertEqual(refs("{ let x; x = 1; } { y = 1; let y; }"), "x:Ld x:L y:L! y:Ld")
        // Closures always check lexicals; script-level lexicals are globals (checked from other functions).
        XCTAssertEqual(refs("{ let x = 1; (() => x); }"), "x:Ld x:C!")
        XCTAssertEqual(refs("let g = 1; g; function f(){ return g; }"), "g:Gd g:G f:Gd g:G!")
        // Catch parameters: initialized at entry; a pattern default sees later leaves in their TDZ.
        XCTAssertEqual(refs("try {} catch (e) { e; }"), "e:Ld e:L")
        XCTAssertEqual(refs("try {} catch ({a = b, b}) {}"), "a:Ld b:L! b:Ld")
    }

    func testClasses() {
        // The inner name is in its TDZ in the heritage and computed keys; a declaration's outer binding after.
        XCTAssertEqual(refs("class C extends C { [C]() {} } C;"), "C:Gd C:L! C:L! C:G")
        // Methods capture the inner name and private names (QuickJS: consts of the class scope).
        XCTAssertEqual(refs("class C { #p = 1; m(){ return this.#p + C; } }"), "C:Gd #p:Ld m #p:C C:C!".replacingOccurrences(of: "m ", with: ""))
        // Field initializers are regions: `this` there is direct, an arrow captures the region's.
        let (ast, s) = analyze("class C { x = this; y = () => this; static z = 1; }")!
        var regions: [Int32] = []
        for m in ast.items(ast.listCD(ast.funcs[0].body.count > 0 ? ast.items(ast.funcs[0].body)[0] : 0)) {
            let r = s.regionOf(m); if r >= 0 { regions.append(r) }
        }
        XCTAssertEqual(regions.count, 3)
        XCTAssertNotEqual(s.fns[Int(regions[2])].flags & SFF.staticFields, 0)
        XCTAssertGreaterThanOrEqual(s.fns[Int(regions[1])].thisB, 0)       // y's region owns the captured `this`
        XCTAssertEqual(s.fns[Int(regions[0])].thisB, -1)                   // x reads it directly
    }

    func testSuperAndNewTargetInArrows() {
        let src = "class A extends Object { constructor(){ const f = () => super(); f(); } m(){ return () => super.m() + new.target; } }"
        let (ast, s) = analyze(src)!
        let ctor = fnRec(s, ast, 1), arrow1 = fnRec(s, ast, 2), m = fnRec(s, ast, 3), arrow2 = fnRec(s, ast, 4)
        XCTAssertNotEqual(ctor.flags & SFF.usesSuperCall, 0)
        XCTAssertGreaterThanOrEqual(ctor.thisB, 0); XCTAssertGreaterThanOrEqual(ctor.newTargetB, 0); XCTAssertGreaterThanOrEqual(ctor.activeB, 0)
        XCTAssertEqual(arrow1.cvCount, 3)
        XCTAssertNotEqual(m.flags & (SFF.usesSuperProperty | SFF.usesNewTarget), 0)
        XCTAssertGreaterThanOrEqual(m.homeB, 0)
        XCTAssertEqual(arrow2.cvCount, 3)                                   // home object, this, new.target
        XCTAssertNotEqual(ast.funcs[Int(m.funcIndex)].flags & FF.usesSuperProperty, 0)
    }

    func testModules() {
        XCTAssertEqual(refs("import {a} from 'm'; import * as ns from 'n'; export let b = 1; function f(){ return a + b + ns; } a;", .module),
                       "a:Ld ns:Ld b:Ld f:Ld a:C! b:C! ns:C a:L!")
        let (_, s) = analyze("let x = 1; export { x }; export function g(){}", .module)!
        XCTAssertNotEqual(bindingFlags(s, "x")[0] & BF.exported, 0)
        XCTAssertNotEqual(bindingFlags(s, "g")[0] & BF.exported, 0)
    }

    func testDynamicScopes() {
        // A direct eval sees x: PARSE-12 marks it, it lives in a cell.
        let (ast, s) = analyze("function f(){ var x; let y; eval('x'); }")!
        XCTAssertNotEqual(bindingFlags(s, "x")[0] & (BF.evalVisible | BF.captured), 0)
        XCTAssertNotEqual(fnRec(s, ast, 1).flags & SFF.hasDirectEval, 0)
        XCTAssertNotEqual(fnRec(s, ast, 1).flags & SFF.needsArguments, 0)
        // An eval in an arrow keeps the enclosing this / new.target / arguments reachable.
        let (a2, s2) = analyze("function f(){ return () => eval('this'); }")!
        XCTAssertGreaterThanOrEqual(fnRec(s2, a2, 1).thisB, 0)
        XCTAssertGreaterThanOrEqual(fnRec(s2, a2, 2).cvCount, 2)
        // `with`: names inside are dynamic, outside they are not.
        XCTAssertEqual(refs("var o, x; with (o) { x; } x;"), "o:Gd x:Gd o:G x:G~ x:G")
        XCTAssertEqual(refs("function f(o){ var x; with (o) { x; } return () => x; }"), "f:Gd o:Ld x:Ld o:L x:L~ x:C")
    }
}

extension ScopeAnalysisTests {
    /// Speed gate: `JUST_SCOPE_CORPUS=dir-or-file:… [JUST_SCOPE_REPS=3]` (release). Parses each file (script, else
    /// module), then times PARSE-12 + PARSE-11 on the same AST; prints the totals and analysis / parse.
    func testCorpusSpeed() throws {
        guard let list = ProcessInfo.processInfo.environment["JUST_SCOPE_CORPUS"] else { throw XCTSkip("JUST_SCOPE_CORPUS not set") }
        let reps = Int(ProcessInfo.processInfo.environment["JUST_SCOPE_REPS"] ?? "3") ?? 3
        var files: [String] = []
        for p in list.split(separator: ":").map(String.init) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let e = FileManager.default.enumerator(atPath: p)
                while let f = e?.nextObject() as? String { if f.hasSuffix(".js") { files.append(p + "/" + f) } }
            } else { files.append(p) }
        }
        var parseT = 0.0, dynT = 0.0, scopeT = 0.0, bytes = 0, ok = 0, worst: (Double, String) = (0, "")
        var nBindings = 0, nCV = 0, nFns = 0
        func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
        for path in files.sorted() {
            guard let data = FileManager.default.contents(atPath: path) else { continue }
            let src = [UInt8](data)
            src.withUnsafeBufferPointer { b in
                var o = JustCompileOptions()
                o.maxStackBytes = 4 << 20
                var ast: JustAST? = nil, atoms: JustParserAtoms? = nil
                var bestP = Double.infinity
                for kind in [ProgramKind.script, .module] {
                    o.kind = kind
                    for _ in 0..<reps {
                        let a = JustParserAtoms(sink: JustAtomSink(heap: heap))
                        let t0 = now()
                        guard let r = try? JustParser.parse(source: b, atoms: a, options: o) else { break }
                        bestP = min(bestP, now() - t0)
                        ast = r; atoms = a
                    }
                    if ast != nil { break }
                }
                guard let ast, let atoms else { return }
                var bestD = Double.infinity, bestS = Double.infinity
                for _ in 0..<reps {
                    let t0 = now()
                    let d = JustDynamicScopes.analyze(ast: ast, atoms: atoms)
                    let t1 = now()
                    let s = JustScopes.analyze(ast, atoms: atoms, dyn: d)
                    let t2 = now()
                    bestD = min(bestD, t1 - t0); bestS = min(bestS, t2 - t1)
                    nBindings = max(nBindings, s.bindings.count); nCV = max(nCV, s.cvs.count); nFns = max(nFns, s.fns.count)
                }
                parseT += bestP; dynT += bestD; scopeT += bestS; bytes += src.count; ok += 1
                if src.count > 100_000 && bestS / bestP > worst.0 { worst = (bestS / bestP, (path as NSString).lastPathComponent) }
                if JustTestEnv.flag("JUST_SCOPE_VERBOSE") {
                    print(String(format: "scope %@ %d B parse %.2f ms dyn %.2f ms scope %.2f ms (%.1f%%)", (path as NSString).lastPathComponent,
                                 src.count, bestP * 1e3, bestD * 1e3, bestS * 1e3, 100 * bestS / bestP))
                }
            }
        }
        print(String(format: "PARSE-11 speed: %d files, %.1f MB: parse %.1f ms, PARSE-12 %.1f ms (%.1f%%), PARSE-11 %.1f ms (%.1f%%), worst file > 100 KB %.1f%% (%@)",
                     ok, Double(bytes) / 1e6, parseT * 1e3, dynT * 1e3, 100 * dynT / parseT, scopeT * 1e3, 100 * scopeT / parseT,
                     100 * worst.0, worst.1))
    }
}
