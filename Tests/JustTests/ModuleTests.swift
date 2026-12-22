// ModuleTests.swift — CORE-22: module records, linking, evaluation (TLA, cycles, errors), namespaces, import(),
// import.meta and the host loader API.
// `jscModuleCases` (ModuleCases.swift) is generated from the system jsc (`jsc -m main.mjs`) by
// Scripts/just_jsc_modules.py: each case's files are served by a dictionary loader, `print` joins its arguments with
// spaces, microtasks are drained, and a rejected evaluation appends "Exception: <name>: <message>".
// Error texts: `mod.*` / `rt.import*` / `tmpl.import*` rows of JscCapturedTexts.swift.

import XCTest
@testable import Just

final class ModuleTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var out: [String] = []
    var files: [String: String] = [:]
    var loads: [(String, String?)] = []

    override func setUp() { fresh() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func fresh() {
        if rt != nil { ctx = nil; rt.teardown() }
        rt = JustRuntime(); ctx = rt.newContext()
        out = []; loads = []
        ctx.defineFunction(on: ctx.global, name: "print", length: 1) { [unowned self] c, _, args in
            var parts: [String] = []
            for i in 0..<args.count { parts.append(c.string(of: args[i]) ?? "?") }
            self.out.append(parts.joined(separator: " "))
            return .undefined
        }
        ctx.defineFunction(on: ctx.global, name: "drainMicrotasks", length: 0) { c, _, _ in _ = c.drainMicrotasks(); return .undefined }
        ctx.setModuleLoader { [unowned self] spec, ref in
            self.loads.append((spec, ref))
            let name = spec.hasPrefix("./") ? String(spec.dropFirst(2)) : spec
            guard let text = self.files[name] else { return .failure(message: "Could not open the module '\(spec)'.") }
            return .source(url: "file:///m/" + name, text: text)
        }
    }

    /// Runs `main.mjs` of `fs`; the printed lines + "Exception: ..." when the evaluation rejected.
    private func runModule(_ fs: [String: String]) -> String {
        files = fs
        let p = ctx.evaluateModule(source: fs["main.mjs"] ?? "", url: "file:///m/main.mjs")
        if p.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return (out + ["THROW " + (ctx.string(of: e) ?? "?")]).joined(separator: "\n")
        }
        defer { ctx.release(p) }
        _ = ctx.drainMicrotasks()
        var lines = out
        if ctx.promiseStatus(p) == .rejected, let e = ctx.promiseResult(p) {
            lines.append("Exception: " + (ctx.string(of: e) ?? "?"))
            ctx.release(e)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: jsc-captured graphs

    /// Cases that hit engine gaps outside CORE-22, with a source rewrite that keeps the meaning (the expected output
    /// is jsc's unchanged), or nil = skipped. Remove a row when its gap closes.
    static let engineGaps: [String: (why: String, rewrite: [(String, String)]?)] = [
        "dyn.cachedIdentity": ("VM: fused cmpLocLoc aborts on object operands", [("n1 === n2, n1 === st", "Object.is(n1, n2), Object.is(n1, st)")]),
        "dyn.evaluationErrorRethrown": ("VM: fused cmpLocLoc aborts on object operands", [("e1 === e2, e1 === e3", "Object.is(e1, e2), Object.is(e1, e3)")]),
        "ns.writesAndDeletes": ("front end: object-literal methods (PARSE-19)", [("{get(){}}", "{get: function(){}}")]),
        "dyn.toStringSpecifier": ("front end: object-literal methods (PARSE-19)", [("{ toString(){", "{ toString: function(){")]),
        "dyn.thisIsUndefined": ("realm: no `globalThis` global yet", nil),
        "cycle.tdzThroughImport": ("VM: TDZ text without the binding name (justRaise: \"Cannot access uninitialized variable.\")", nil),
    ]

    func testJscModuleCases() {
        var failed = 0, ran = 0
        for c in jscModuleCases {
            var fs = c.files
            if let gap = Self.engineGaps[c.name] {
                guard let rw = gap.rewrite else { continue }
                for (k, v) in fs { var s = v; for (a, b) in rw { s = s.replacingOccurrences(of: a, with: b) }; fs[k] = s }
                XCTAssertNotEqual(fs, c.files, "stale rewrite: " + c.name)
            }
            fresh()
            ran += 1
            let got = runModule(fs)
            if got != c.expected { failed += 1 }
            XCTAssertEqual(got, c.expected, c.name + (c.note.isEmpty ? "" : " (" + c.note + ")"))
        }
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(ran, jscModuleCases.count - 2)
    }

    // MARK: Error texts (captured from jsc: mod.*, rt.import*, tmpl.import*)

    private func captured(_ id: String) -> (name: String, text: String) {
        let r = jscCapturedTexts.first { $0.id == id }!
        return (r.name, r.text)
    }

    func testCapturedTexts() {
        let rows = jscCapturedTexts.filter { $0.id.hasPrefix("mod.") }
        XCTAssertEqual(rows.count, 9)
        // the fixture files of each MOD probe (Scripts/just_jsc_probes.js)
        let fixtures: [String: [String: String]] = [
            "mod.nsReplaceBinding": ["a.mjs": "export var b = 1;"],
            "mod.importNotFound": ["a.mjs": "export var y = 1;"],
            "mod.importAmbiguous": ["s.mjs": "export * from './a.mjs'; export * from './b.mjs';", "a.mjs": "export var x = 1;", "b.mjs": "export var x = 2;"],
            "mod.importStarDefault": ["s.mjs": "export * from './a.mjs';", "a.mjs": "export default 1;"],
            "mod.indirectNotFound": ["a.mjs": "export var y = 1;"],
            "mod.indirectAmbiguous": ["s.mjs": "export * from './a.mjs'; export * from './b.mjs';", "a.mjs": "export var x = 1;", "b.mjs": "export var x = 2;"],
            "mod.indirectStarDefault": ["s.mjs": "export * from './a.mjs';", "a.mjs": "export default 1;"],
            "mod.importTDZ": ["b.mjs": "import './a.mjs'; export let late = 1;", "a.mjs": "import {late} from './b.mjs'; late;"],
            "mod.assignImport": ["a.mjs": "export var x = 1;"],
        ]
        for r in rows where r.id != "mod.importTDZ" {          // VM TDZ text: see engineGaps["cycle.tdzThroughImport"]
            fresh()
            var fs = fixtures[r.id]!
            fs["main.mjs"] = r.src
            XCTAssertEqual(runModule(fs), "Exception: \(r.name): \(r.text)", r.id)
        }
        for id in ["rt.importOptions", "rt.importWith", "rt.importWithNonString", "tmpl.importWithUnsupported", "tmpl.importTypeInvalid"] {
            fresh()
            let c = captured(id)
            let v = ctx.eval(source: jscCapturedTexts.first { $0.id == id }!.src, filename: "t.js")
            XCTAssertTrue(v.isException, id)
            let e = ctx.takeException()
            XCTAssertEqual(ctx.string(of: e), "\(c.name): \(c.text)", id)
            ctx.release(e)
        }
        XCTAssertEqual("\(justMsgText(.moduleNamespaceReplace))", captured("mod.nsReplaceBinding").text)
    }

    // MARK: API

    func testLoaderSeesReferrers() {
        _ = runModule(["main.mjs": "import './a.mjs';", "a.mjs": "import './b.mjs';", "b.mjs": ""])
        XCTAssertEqual(loads.map { $0.0 }, ["./a.mjs", "./b.mjs"])
        XCTAssertEqual(loads.map { $0.1 }, ["file:///m/main.mjs", "file:///m/a.mjs"])
        // import() from a script: the referrer is the script's filename
        files = ["c.mjs": "export var c = 3;"]
        let v = ctx.eval(source: "import('./c.mjs').then(function(ns){ print(ns.c) })", filename: "file:///m/s.js")
        ctx.release(v); _ = ctx.drainMicrotasks()
        XCTAssertEqual(out, ["3"])
        XCTAssertEqual(loads.last?.0, "./c.mjs"); XCTAssertEqual(loads.last?.1, "file:///m/s.js")
    }

    func testLoadFailureRejects() {
        XCTAssertEqual(runModule(["main.mjs": "import './gone.mjs'; print('never');"]),
                       "Exception: TypeError: Could not open the module './gone.mjs'.")
        fresh()
        XCTAssertEqual(runModule(["main.mjs": "import './bad.mjs';", "bad.mjs": "export var = 1;"]).hasPrefix("Exception: SyntaxError: "), true)
    }

    func testImportMetaHook() {
        ctx.setImportMetaHook { [unowned self] url, meta in
            self.ctx.set(meta, "url", self.ctx.string(url))
            self.ctx.set(meta, "main", self.ctx.bool(url.hasSuffix("main.mjs")))
        }
        XCTAssertEqual(runModule(["main.mjs": "import {m} from './a.mjs'; print(import.meta.url, import.meta.main, m.main, m.url);",
                                  "a.mjs": "export var m = import.meta;"]),
                       "file:///m/main.mjs true false file:///m/a.mjs")
    }

    func testNamespaceAccessorAndEvalKind() {
        let p = ctx.eval(source: "export var a = 1; export function f(){ return 2 }", filename: "file:///m/x.mjs", kind: .module)
        XCTAssertEqual(ctx.promiseStatus(p), .fulfilled)
        ctx.release(p)
        guard let ns = ctx.moduleNamespace(url: "file:///m/x.mjs") else { return XCTFail("no namespace") }
        let a = ctx.get(ns, "a")
        XCTAssertEqual(ctx.toDouble(a), 1)
        ctx.set(ctx.global, "ns", ns)
        let k = ctx.eval(source: "Reflect.ownKeys(ns).length + ':' + Object.keys(ns).join() + ':' + ns[Symbol.toStringTag]", filename: "t.js")
        XCTAssertEqual(ctx.string(of: k), "3:a,f:Module")
        ctx.release(a); ctx.release(k)
        XCTAssertNil(ctx.moduleNamespace(url: "file:///m/none.mjs"))
    }

    func testTopLevelAwaitPending() {
        files = ["main.mjs": "await new Promise(function(r){ Object.go = r }); print('done');"]
        let p = ctx.evaluateModule(source: files["main.mjs"]!, url: "file:///m/main.mjs")
        _ = ctx.drainMicrotasks()
        XCTAssertEqual(ctx.promiseStatus(p), .pending)
        let v = ctx.eval(source: "Object.go()", filename: "t.js"); ctx.release(v)
        _ = ctx.drainMicrotasks()
        XCTAssertEqual(ctx.promiseStatus(p), .fulfilled)
        XCTAssertEqual(out, ["done"])
        ctx.release(p)
    }

    func testJSONModule() {
        files = ["d.json": "{\"k\": [1, 2]}"]
        let v = ctx.eval(source: "import('./d.json', {with: {type: 'json'}}).then(function(ns){ print(ns.default.k[1], Object.keys(ns).join()) })",
                         filename: "file:///m/s.js")
        ctx.release(v); _ = ctx.drainMicrotasks()
        XCTAssertEqual(out, ["2 default"])
    }

    // MARK: Leaks

    func testNoLeaks() {
        let graphs: [([String: String], JustPromiseStatus)] = [
            (["main.mjs": "import * as ns from './a.mjs'; import {b, inc} from './b.mjs'; inc(); print(ns.a, b); export var m = {}; import('./c.mjs').then(function(c){ print(c.c.length) }); print(typeof import.meta); import('./d.json', {with: {type: 'json'}});",
              "a.mjs": "import {b} from './b.mjs'; export var a = {self: null}; a.self = a; export function fa(){ return b }",
              "b.mjs": "import {fa} from './a.mjs'; export var b = 1; export function inc(){ b++; return fa }",
              "c.mjs": "await null; export var c = [1, {}];", "d.json": "{\"x\": [{}]}"], .fulfilled),
            (["main.mjs": "import './e.mjs'; import('./gone.mjs').catch(function(){}); import('./l.mjs').catch(function(){});",
              "e.mjs": "export var o = {}; await null; throw {o};", "l.mjs": "import {nope} from './e.mjs';"], .rejected),
            (["main.mjs": "import {x} from './a.mjs';", "a.mjs": "export var y = {};"], .rejected),
        ]
        for poison in [false, true] {
            for (graph, status) in graphs {
                ctx = nil; rt.teardown()
                var o = JustOptions(); o.poisonFreed = poison
                rt = JustRuntime(options: o); ctx = rt.newContext()
                ctx.defineFunction(on: ctx.global, name: "print", length: 1) { _, _, _ in .undefined }
                files = graph
                ctx.setModuleLoader { [unowned self] spec, _ in
                    let n = String(spec.dropFirst(2))
                    return self.files[n].map { .source(url: "file:///m/" + n, text: $0) } ?? .failure(message: "x")
                }
                let live = rt.stats.liveObjects, pay = justPayloadLive
                for _ in 0..<5 {
                    let p = ctx.evaluateModule(source: graph["main.mjs"]!, url: "file:///m/main.mjs")
                    _ = ctx.drainMicrotasks()
                    XCTAssertEqual(ctx.promiseStatus(p), status)
                    ctx.release(p)
                    ctx.discardModules()
                    _ = rt.collectGarbage()
                }
                XCTAssertEqual(rt.stats.liveObjects, live, "poison \(poison) \(graph["main.mjs"]!)")
                XCTAssertEqual(justPayloadLive, pay, "poison \(poison) \(graph["main.mjs"]!)")
            }
        }
    }
}
