// EmitModuleTests.swift — PARSE-20 (Compiler/EmitModule*.swift): module code compiled to a module function + records,
// run through a TEST-ONLY loader (`ModuleTestLoader` below: load, ResolveExport over local / indirect / star exports,
// cells, InitializeEnvironment's hoisted functions, post-order evaluation with top-level await drained). It stands in for
// CORE-22 so the codegen is checked end to end; it is not the module runtime (no namespace objects, no async graph
// scheduling beyond draining the microtask queue after each async module).
// Expected values were captured from JavaScriptCore (`jsc w.js` with the modules as files, `w.js` =
// `import('./m0.mjs').then(ns => print(String(ns.result)), e => print('THROW ' + String(e)))`).

import Foundation
import XCTest
@testable import Just

/// The test stand-in for CORE-22 (see the header).
final class ModuleTestLoader {
    final class Mod {
        let m: JustModuleCode
        var refs: [UnsafeMutablePointer<JustVarRef>?]
        var fn: UnsafeMutablePointer<JustObject>? = nil
        var state = 0                                  // 0 new, 1 evaluating, 2 done
        init(_ m: JustModuleCode) { self.m = m; refs = Array(repeating: nil, count: m.cells.count) }
    }
    let ctx: JustContext
    let sources: [String: String]
    var mods: [String: Mod] = [:]
    var h: JustHeapPtr { ctx.h }
    init(_ ctx: JustContext, _ sources: [String: String]) { self.ctx = ctx; self.sources = sources }

    func key(_ a: JustAtom) -> String {
        var s = justAtomTable(h).name(a) ?? "?"
        if s.hasPrefix("./") { s.removeFirst(2) }
        if s.hasSuffix(".mjs") { s.removeLast(4) }
        return s
    }
    func load(_ name: String) throws -> Mod {
        if let m = mods[name] { return m }
        let code = try JustDriver.compileModule(sources[name]!, heap: h)
        let mod = Mod(code)
        mods[name] = mod
        for (k, c) in code.cells.enumerated() where c.kind != .imported && c.kind != .namespace {
            mod.refs[k] = justNewModuleCell(h, c.kind == .uninitialized ? .uninitialized : .undefined)
        }
        for r in code.requests { _ = try load(key(r)) }
        return mod
    }
    func resolve(_ mod: Mod, _ name: JustAtom, _ depth: Int = 0) -> UnsafeMutablePointer<JustVarRef>? {
        if depth > 20 { return nil }
        if let e = mod.m.localExports.first(where: { $0.exportName == name }) { return mod.refs[Int(e.cell)] }
        if let e = mod.m.indirectExports.first(where: { $0.exportName == name }) {
            return resolve(mods[key(mod.m.requests[Int(e.request)])]!, e.importName, depth + 1)
        }
        if name == JA.default_ { return nil }
        for r in mod.m.starExports {
            if let x = resolve(mods[key(mod.m.requests[Int(r)])]!, name, depth + 1) { return x }
        }
        return nil
    }
    func link() throws {
        for mod in mods.values {
            for imp in mod.m.imports {
                guard imp.importName != 0 else { throw JustDriverError.unsupported("namespace import in the test loader") }
                guard let r = resolve(mods[key(mod.m.requests[Int(imp.request)])]!, imp.importName) else {
                    throw JustDriverError.unsupported("unresolved import")
                }
                r.pointee.rc &+= 1
                mod.refs[Int(imp.cell)] = r
            }
        }
        for mod in mods.values {
            let fn = justNewModuleFunction(h, mod.m.code, mod.refs.map { $0! })
            mod.fn = fn
            for (k, c) in mod.m.cells.enumerated() where c.kind == .function {
                let f = justNewModuleHoistedFunction(h, fn, c.child)
                let r = mod.refs[k]!
                justFree(h, r.pointee.value)
                r.pointee.value = .obj(f)
            }
        }
    }
    /// Evaluate `mod` after its dependencies; nil = ok, else the thrown value's text.
    func evaluate(_ mod: Mod) -> String? {
        if mod.state != 0 { return nil }
        mod.state = 1
        for r in mod.m.requests { if let e = evaluate(mods[key(r)]!) { return e } }
        let v = justCall0(h, .obj(mod.fn!), .undefined)
        mod.state = 2
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return ctx.string(of: e) ?? "?" }
        defer { ctx.release(v) }
        if mod.m.hasTopLevelAwait {
            _ = ctx.drainMicrotasks()
            let p = justPromiseRecord(v.objPtr)
            if p.pointee.state == JustPromiseState.rejected { return ctx.string(of: p.pointee.result) ?? "?" }
        }
        return nil
    }
    func run() -> String {
        do {
            let main = try load("m0")
            try link()
            if let e = evaluate(main) { return "THROW " + e }
            _ = ctx.drainMicrotasks()
            guard let r = resolve(main, justAtom(h, "result")) else { return "no result" }
            return ctx.string(of: r.pointee.pvalue.pointee) ?? "?"
        } catch {
            return "COMPILE \(error)"
        }
    }
    deinit {
        for mod in mods.values {
            if let f = mod.fn { justFree(h, .obj(f)) }
            for r in mod.refs { if let r { justReleaseVarRef(h, r) } }
        }
    }
}

final class EmitModuleTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// (module sources by name, the main module m0's `result` per jsc)
    static let table: [([String: String], String)] = [
        (["m0": "import {a} from './m1.mjs'; export var result = a + 1;", "m1": "export var a = 41;"],
         "42"),
        (["m0": "import {c, inc} from './m1.mjs'; inc(); inc(); export var result = c;", "m1": "export var c = 0; export function inc(){ c++ }"],
         "2"),
        (["m0": "import d from './m1.mjs'; export var result = d;", "m1": "export default 6 * 7;"],
         "42"),
        (["m0": "import f from './m1.mjs'; export var result = f() * 10;", "m1": "export default function(){ return 5 }"],
         "50"),
        (["m0": "import g from './m1.mjs'; export var result = g() + 1;", "m1": "export default function named(){ return named.k } named.k = 8;"],
         "9"),
        (["m0": "import {y, z as w} from './m1.mjs'; export var result = y * 10 + w;", "m1": "var x = 3; var q = 4; export { x as y, q as z };"],
         "34"),
        (["m0": "import {r, s} from './m1.mjs'; export var result = r * 10 + s;", "m1": "export {q as r} from './m2.mjs'; export * from './m3.mjs';", "m2": "export var q = 9;", "m3": "export var s = 4;"],
         "94"),
        (["m0": "import {q} from './m1.mjs'; export var result = q;", "m1": "import {q} from './m2.mjs'; export {q};", "m2": "export var q = 6;"],
         "6"),
        (["m0": "import {f} from './m1.mjs'; export function g(){ return 7 } export var result = f();", "m1": "import {g} from './m0.mjs'; export function f(){ return g() * 2 }"],
         "14"),
        (["m0": "import {f} from './m1.mjs'; export var result = f(); export let v = 5;", "m1": "import {v} from './m0.mjs'; export function f(){ try { return v } catch (e) { return -1 } }"],
         "-1"),
        (["m0": "async function k(v){ return v } export var result = await k(3) + 1;"],
         "4"),
        (["m0": "import {x} from './m1.mjs'; export var result = x;", "m1": "export var x = 1; await 0; x = 5;"],
         "5"),
        (["m0": "let n = 1; function bump(){ n += 10 } bump(); export var result = n;"],
         "11"),
        (["m0": "var f = () => this; export var result = (this === undefined ? 1 : 0) + (f() === undefined ? 10 : 0);"],
         "11"),
        (["m0": "export const k = 8; export var result = k * 2;"],
         "16"),
        (["m0": "async function* g(){ yield 1; yield 2 } var s = 0; for await (var x of g()) s += x; export var result = s;"],
         "3"),
        (["m0": "import d from './m1.mjs'; export var result = d;", "m1": "var a = 1; export default a + 1; a = 10;"],
         "2"),
        (["m0": "import {c, set} from './m1.mjs'; set(7); export var result = c;", "m1": "export let c = 1; export function set(v){ c = v }"],
         "7"),
        (["m0": "import {a, b} from './m1.mjs'; export var result = a * 10 + b;", "m1": "export let a = 1, b = 2; { let a = 5; b = a + 1 }"],
         "16"),
        (["m0": "import {t} from './m1.mjs'; export var result = t;", "m1": "import {u} from './m2.mjs'; export var t = u * 2;", "m2": "export var u = 3; await null;"],
         "6"),
        (["m0": "async function bad(){ throw 4 } await bad(); export var result = 1;"],
         "THROW 4"),
        (["m0": "import {f} from './m1.mjs'; export var result = f;", "m1": "export var f = 1; throw 9;"],
         "THROW 9"),
        (["m0": "export var result = 0; for (let i = 0; i < 3; i++) { result += i } result *= 2;"],
         "6"),
        (["m0": "import {k} from './m1.mjs'; export var result = k();", "m1": "let z = 3; export function k(){ return z + w } var w = 4;"],
         "7"),
    ]

    func testTableMatchesJSC() {
        for (sources, want) in Self.table {
            let got = ModuleTestLoader(ctx, sources).run()
            XCTAssertEqual(got, want, "\(sources)")
        }
    }

    private func compile(_ src: String) throws -> JustModuleCode { try JustDriver.compileModule(src, heap: ctx.h) }
    private func name(_ a: JustAtom) -> String { a == 0 ? "" : justAtomTable(ctx.h).name(a) ?? "?" }

    func testRecords() throws {
        let m = try compile("""
            import d, {a as b, c} from 'x'; import * as ns from 'y'; import 'z';
            export var v = 1; export let l = 2; export function f(){ return b + c + ns }
            export {b as rb, ns as rns, l as l2}; export * from 'x'; export * as all from 'w'; export {k as kk} from 'y';
            export default 3; var local = 4;
            """)
        XCTAssertEqual(m.requests.map(name), ["x", "y", "z", "w"])
        XCTAssertEqual(m.imports.map { "\(name($0.importName))>\(name($0.localName))@\($0.request)" }, ["default>d@0", "a>b@0", "c>c@0", ">ns@1"])
        XCTAssertEqual(m.localExports.map { "\(name($0.exportName))=\(name($0.localName))" },
                       ["default=*default*", "v=v", "l=l", "f=f", "rns=ns", "l2=l"])
        XCTAssertEqual(m.indirectExports.map { "\(name($0.exportName))<\(name($0.importName))@\($0.request)" },
                       ["all<@3", "kk<k@1", "rb<a@0"])
        XCTAssertEqual(m.starExports, [0])
        XCTAssertFalse(m.hasTopLevelAwait)
        // `local` is neither exported nor captured: a plain local, not a cell.
        XCTAssertFalse(m.cells.contains { name($0.name) == "local" })
        let kinds = Dictionary(uniqueKeysWithValues: m.cells.map { (name($0.name), $0.kind) })
        XCTAssertEqual(kinds["v"], .undefined); XCTAssertEqual(kinds["l"], .uninitialized); XCTAssertEqual(kinds["f"], .function)
        XCTAssertEqual(kinds["d"], .imported); XCTAssertEqual(kinds["ns"], .namespace); XCTAssertEqual(kinds["*default*"], .uninitialized)
        XCTAssertEqual(Int(m.code.pointee.closureVarCount), m.cells.count)
        XCTAssertEqual(m.code.pointee.info.kind, JustFnKind.module)
    }

    func testTopLevelAwaitDetection() throws {
        XCTAssertTrue(try compile("await 0;").hasTopLevelAwait)
        XCTAssertTrue(try compile("async function* g(){} for await (var x of g());").hasTopLevelAwait)
        XCTAssertFalse(try compile("async function f(){ await 0 } var g = async () => { await 1 };").hasTopLevelAwait)
    }

    func testRefusals() {
        // CORE-22 compiles assignment to imports, import.meta and import(); only source-phase imports stay refused.
        for src in ["import source s from 'x';"] {
            XCTAssertThrowsError(try compile(src), src)
        }
    }
}
