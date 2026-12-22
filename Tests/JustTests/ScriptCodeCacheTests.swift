import XCTest
@testable import Just

/// API/ScriptCodeCache.swift: classic `<script>` elements run a host's bytecode file instead of their source, with
/// the same results, and fall back to the source when the file is refused.
final class ScriptCodeCacheTests: XCTestCase {

    final class MemoryCache: JustScriptCodeCache {
        var files: [String: Data] = [:]
        var hits = 0, misses = 0, refused = 0
        var forced: Data?
        func bytecode(forScript source: String, filename: String) -> Data? {
            if let forced { return forced }
            if let f = files[source] { hits += 1; return f }
            return nil
        }
        func scriptRanFromSource(_ source: String, filename: String, passes: JustPassSwitches) {
            misses += 1
            var o = JustBytecode.CompileOptions(filename: filename)
            o.passes = passes
            files[source] = try? JustBytecode.compile(source: source, options: o)
        }
        func bytecodeRefused(_ error: JustBytecodeError, forScript source: String, filename: String) { refused += 1 }
    }

    /// One fresh window runtime with a document; runs `script` as a dynamically inserted classic script and returns
    /// `report()`'s text plus any uncaught exception.
    private func page(_ cache: MemoryCache?, script: String) -> String {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let rt = JustRuntime(options: options)
        defer { rt.teardown() }
        rt.scriptCodeCache = cache
        let ctx = rt.newContext()
        let doc = FakeNode.document()
        ctx.attachDocument(doc)
        ctx.scriptingEnabled = true
        var uncaught: [String] = []
        rt.onError = { e in uncaught.append(ctx.errorText(e) ?? "?") }
        let insert = ctx.eval(source: """
            const s = document.createElement('script'); s.text = \(jsString(script)); document.body.appendChild(s);
            typeof report === 'function' ? report() : 'no report'
            """, filename: "https://example.test/boot")
        defer { ctx.release(insert) }
        if insert.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "boot threw " + (ctx.errorText(e) ?? "") }
        return (ctx.string(of: insert) ?? "") + (uncaught.isEmpty ? "" : " | uncaught: " + uncaught.joined(separator: "; "))
    }

    private func jsString(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        return String(String(data: data, encoding: .utf8)!.dropFirst().dropLast())
    }

    private let library = """
        var lib = (function () {
          function add(a, b) { return a + b; }
          const table = {}; for (let i = 0; i < 20; i++) table['k' + i] = i * i;
          class Point { constructor(x, y) { this.x = x; this.y = y; } len() { return Math.hypot(this.x, this.y); } }
          return { add, table, Point, text: add.toString() };
        })();
        function report() {
          return [lib.add(2, 3), lib.table.k7, new lib.Point(3, 4).len(), lib.text, typeof Point,
                  document.currentScript === null].join(',');
        }
        """

    func testSecondLoadRunsTheFileWithTheSameResults() {
        let cache = MemoryCache()
        let fromSource = page(nil, script: library)
        XCTAssertEqual(fromSource, "5,49,5,function add(a, b) { return a + b; },undefined,true")
        XCTAssertEqual(page(cache, script: library), fromSource)
        XCTAssertEqual(cache.misses, 1)
        XCTAssertNotNil(cache.files[library], "the host compiled the script")
        XCTAssertEqual(page(cache, script: library), fromSource)
        XCTAssertEqual(cache.hits, 1)
        XCTAssertEqual(cache.misses, 1)
    }

    func testRefusedFileFallsBackToSource() {
        let cache = MemoryCache()
        cache.forced = Data("not bytecode".utf8)
        XCTAssertEqual(page(cache, script: library), page(nil, script: library))
        XCTAssertEqual(cache.refused, 1)
        XCTAssertEqual(cache.misses, 1)
    }

    func testUncaughtErrorFromTheFileMatchesSource() {
        let script = "function report() { return 'ran'; }\nnull.boom;"
        let cache = MemoryCache()
        let fromSource = page(nil, script: script)
        XCTAssertTrue(fromSource.contains("uncaught"), fromSource)
        _ = page(cache, script: script)
        XCTAssertEqual(page(cache, script: script), fromSource)
        XCTAssertEqual(cache.hits, 1)
    }

    // MARK: ES modules

    final class ModuleCache: JustScriptCodeCache {
        var files: [String: Data] = [:]
        var hits: [String] = [], misses: [String] = [], refused = 0, problems: [String] = []
        var forced: Data?
        func bytecode(forScript source: String, filename: String) -> Data? { nil }
        func scriptRanFromSource(_ source: String, filename: String, passes: JustPassSwitches) {}
        func bytecodeRefused(_ error: JustBytecodeError, forScript source: String, filename: String) {}
        func bytecode(forModule source: String, url: String) -> Data? {
            if let forced { return forced }
            if let f = files[source] { hits.append(url); return f }
            return nil
        }
        func moduleCompiledFromSource(_ source: String, url: String, passes: JustPassSwitches) {
            misses.append(url)
            var o = JustBytecode.CompileOptions(filename: url)
            o.module = true; o.passes = passes
            do { files[source] = try JustBytecode.compile(source: source, options: o) } catch { problems.append("\(url): \(error)") }
        }
        func bytecodeRefused(_ error: JustBytecodeError, forModule source: String, url: String) { refused += 1 }
    }

    /// Loads `main` with a fake fetch host on a fresh runtime; everything printed plus the uncaught errors.
    private func modules(_ cache: ModuleCache?, _ files: [String: String], main: String = "https://ex.com/main.mjs") -> [String] {
        let rt = JustRuntime(options: JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment))
        defer { rt.teardown() }
        rt.scriptCodeCache = cache
        let ctx = rt.newContext()
        var out: [String] = []
        ctx.defineFunction(on: ctx.global, name: "print", length: 1) { c, _, args in
            var parts: [String] = []
            for i in 0..<args.count { parts.append(c.string(of: args[i]) ?? "?") }
            out.append(parts.joined(separator: " "))
            return .undefined
        }
        rt.onError = { e in out.append("uncaught " + (ctx.errorText(e) ?? "?")) }
        ctx.baseURL = "https://ex.com/index.html"
        let host = FakeModuleHost()
        for (u, t) in files { host.files[u] = (t, u.hasSuffix("json") ? "application/json" : "text/javascript") }
        ctx.installModuleLoader(host: host)
        justRunModuleScript(ctx, url: main) { out.append("ran \($0)") }
        rt.runLoop(until: .idle)
        return out
    }

    private let graph: [String: String] = [
        "https://ex.com/main.mjs": """
            import def, { count, bump, Shape as S, big } from './a.mjs';
            import * as ns from './b.mjs';
            import data from './d.json' with { type: 'json' };
            import { again } from './b.mjs';
            print(def.name, count, big); bump(); print('live', count);
            print(Object.keys(ns).join(), ns.default, ns.star, again());
            print(new S(3).area(), data.k, import.meta.url, typeof this);
            try { count = 9 } catch (e) { print(e.name + ': ' + e.message) }
            const late = await import('./c.mjs');
            print(late.tla, late.self === late.ns, (await import('./a.mjs')).count);
            print(bump.toString());
            """,
        "https://ex.com/a.mjs": """
            export let count = 1; export function bump() { count++; }
            export class Shape { #r; constructor(r) { this.#r = r } area() { return this.#r ** 2 } }
            export const big = `t${[1, 2, 3].map((x) => x * 2)}`;
            export default function named() { return hoisted(); }
            function hoisted() { return 'h' }
            """,
        "https://ex.com/b.mjs": """
            export * from './e.mjs'; export { count as again_ } from './a.mjs'; export * as a from './a.mjs';
            import { later } from './e.mjs';
            export const again = () => later('x'); export default 40 + 2;
            """,
        "https://ex.com/e.mjs": "import './b.mjs'; export const star = '*'; export function later(x) { return x + star }",
        "https://ex.com/c.mjs": "import * as ns from './c.mjs'; export { ns, ns as self }; export const tla = await Promise.resolve('tla');",
        "https://ex.com/d.json": "{\"k\": \"json\"}",
    ]

    func testModuleGraphRunsFromTheFilesWithTheSameResults() {
        let fromSource = modules(nil, graph)
        XCTAssertTrue(fromSource.contains("ran true"), "\(fromSource)")
        XCTAssertTrue(fromSource.contains("live 2"), "\(fromSource)")
        XCTAssertFalse(fromSource.contains { $0.hasPrefix("uncaught") }, "\(fromSource)")
        let cache = ModuleCache()
        XCTAssertEqual(modules(cache, graph), fromSource)
        XCTAssertEqual(cache.problems, [])
        XCTAssertEqual(Set(cache.misses), Set(graph.keys.filter { $0.hasSuffix("mjs") }))
        let compiles = cache.misses.count, before = justSourceCompiles
        XCTAssertEqual(modules(cache, graph), fromSource)
        XCTAssertEqual(cache.misses.count, compiles)
        XCTAssertEqual(Set(cache.hits), Set(cache.misses))
        XCTAssertLessThanOrEqual(justSourceCompiles - before, 1)   // only the JSON module's empty body
        XCTAssertEqual(cache.refused, 0)
    }

    func testModuleErrorsFromTheFilesMatchSource() {
        for files in [
            ["https://ex.com/main.mjs": "print('a');\nnull.boom;"],
            ["https://ex.com/main.mjs": "import { nope } from './a.mjs';", "https://ex.com/a.mjs": "export const yes = 1"],
            ["https://ex.com/main.mjs": "let x = ;"],
            ["https://ex.com/main.mjs": "print(tdz); let tdz = 1; export { tdz }"],
        ] {
            let fromSource = modules(nil, files), cache = ModuleCache()
            XCTAssertTrue(fromSource.contains { $0.hasPrefix("uncaught") }, "\(fromSource)")
            XCTAssertEqual(modules(cache, files), fromSource)
            XCTAssertEqual(modules(cache, files), fromSource)
        }
    }

    func testRefusedModuleFileFallsBackToSource() throws {
        let cache = ModuleCache(), files = ["https://ex.com/main.mjs": "print('m', import.meta.url)"]
        cache.forced = try JustBytecode.compile(source: "print('a script file')")   // not a module file
        XCTAssertEqual(modules(cache, files), modules(nil, files))
        XCTAssertEqual(cache.refused, 1)
    }

    func testModuleFileIsNotAScript() throws {
        var o = JustBytecode.CompileOptions(filename: "m.mjs")
        o.module = true
        let file = try JustBytecode.compile(source: "export const x = 1", options: o)
        XCTAssertTrue(try JustBytecode.info(of: file).module)
        XCTAssertFalse(try JustBytecode.info(of: JustBytecode.compile(source: "1")).module)
        let rt = JustRuntime(); defer { rt.teardown() }
        XCTAssertThrowsError(try rt.newContext().eval(bytecode: file))
        for n in stride(from: 0, to: file.count, by: 7) { XCTAssertThrowsError(try JustBytecode.validate(file.prefix(n))) }
    }
}

/// DOM/DocumentDomain.swift: `document.domain` and `document.referrer`.
final class DocumentDomainTests: XCTestCase {
    func testDomainAndReferrer() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let rt = JustRuntime(options: options)
        defer { rt.teardown() }
        let ctx = rt.newContext()
        ctx.window.url = "https://gist.github.com/x?y"
        ctx.window.referrer = "https://www.google.com/"
        ctx.attachDocument(FakeNode.document())
        func eval(_ s: String) -> String {
            let v = ctx.eval(source: s, filename: "t.js"); defer { ctx.release(v) }
            return ctx.string(of: v) ?? "?"
        }
        XCTAssertEqual(eval("document.domain + '|' + document.referrer"), "gist.github.com|https://www.google.com/")
        let set = { (d: String) in "try { document.domain = '\(d)'; document.domain } catch (e) { e.name + ': ' + e.message }" }
        for bad in ["com", "example.com", "", "ist.github.com"] { XCTAssertEqual(eval(set(bad)), "SecurityError: The operation is insecure.", bad) }
        XCTAssertEqual(eval(set("github.com")), "github.com")
        XCTAssertEqual(eval(set("gist.github.com")), "SecurityError: The operation is insecure.")
        XCTAssertEqual(eval("document.implementation.createHTMLDocument('').domain"), "")
        XCTAssertEqual(eval("document.referrer = 'x'; document.referrer"), "https://www.google.com/")
        XCTAssertEqual(eval("typeof Object.getOwnPropertyDescriptor(Document.prototype, 'domain').set"), "function")
    }

    func testReportErrorGoesWhereUncaughtErrorsGo() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let rt = JustRuntime(options: options)
        defer { rt.teardown() }
        let ctx = rt.newContext()
        var seen: [String] = []
        rt.onError = { e in seen.append(ctx.errorText(e) ?? "?") }
        let v = ctx.eval(source: "reportError(new TypeError('x')); window.reportError(7); try { reportError() } catch (e) { '' + e }", filename: "t.js")
        defer { ctx.release(v) }
        XCTAssertEqual(ctx.string(of: v), "TypeError: Not enough arguments")
        XCTAssertEqual(seen.count, 2, "\(seen)")
        XCTAssertTrue(seen.first?.contains("TypeError: x") ?? false, "\(seen)")
    }
}
