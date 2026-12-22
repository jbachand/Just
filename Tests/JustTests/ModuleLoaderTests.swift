// ModuleLoaderTests.swift — BRG-17: the HTML host module loader (Host/ModuleLoader.swift, Host/ImportMap.swift) with
// a fake fetch host: module scripts (external / inline), import(), import maps, MIME checks, JSON modules (static and
// dynamic attributes), the module map (one fetch per URL), import.meta.url / resolve, error reporting, off-thread
// answers, teardown with fetches pending, leaks.

import XCTest
@testable import Just

/// A fetch host over a dictionary: url -> (source, MIME). `deferred` keeps completions until `flush()`;
/// `offThread` answers from a background queue.
final class FakeModuleHost: JustModuleFetchHost {
    var files: [String: (String, String?)] = [:]
    var redirects: [String: String] = [:]
    var requests: [JustModuleFetchRequest] = []
    var deferred = false
    var offThread = false
    var held: [() -> Void] = []

    func fetchModule(_ request: JustModuleFetchRequest, completion: @escaping (JustModuleFetchResult) -> Void) {
        requests.append(request)
        let answer: () -> Void = { [files, redirects] in
            let final = redirects[request.url] ?? request.url
            if let (src, mime) = files[final] { completion(.success(source: src, url: final, mimeType: mime)) }
            else { completion(.failure(message: "404 \(request.url)")) }
        }
        if offThread { DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { answer() }; return }
        if deferred { held.append(answer) } else { answer() }
    }
    func flush() { let h = held; held = []; for a in h { a() } }
    func count(_ url: String) -> Int { requests.filter { $0.url == url }.count }
}

final class ModuleLoaderTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var host: FakeModuleHost!
    var out: [String] = []
    var errors: [String] = []

    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        host = FakeModuleHost()
        out = []; errors = []
        ctx.defineFunction(on: ctx.global, name: "print", length: 1) { [unowned self] c, _, args in
            var parts: [String] = []
            for i in 0..<args.count { parts.append(c.string(of: args[i]) ?? "?") }
            self.out.append(parts.joined(separator: " "))
            return .undefined
        }
        rt.onError = { [unowned self] e in self.errors.append(self.ctx.string(of: e) ?? "?") }
        ctx.baseURL = "https://ex.com/page/index.html"
        ctx.installModuleLoader(host: host)
    }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil; host = nil }

    private func js(_ s: String) -> String { s }
    private func put(_ url: String, _ src: String, _ mime: String? = "text/javascript") { host.files[url] = (src, mime) }
    private func loop() { rt.runLoop(until: .idle) }
    private func eval(_ s: String, _ file: String = "https://ex.com/page/script.js") {
        let v = ctx.eval(source: s, filename: file)
        if v.isException { let e = ctx.takeException(); errors.append(ctx.string(of: e) ?? "?"); ctx.release(e) }
        else { ctx.release(v) }
    }
    private func run(url: String) -> Bool? {
        var ran: Bool?
        justRunModuleScript(ctx, url: url) { ran = $0 }
        loop()
        return ran
    }

    // MARK: module scripts

    func testExternalGraphRunsInOrder() {
        put("https://ex.com/app/main.mjs", "import {a} from './a.mjs'; import b from '../lib/b.mjs'; print('main', a, b, import.meta.url);")
        put("https://ex.com/app/a.mjs", "import b from '/lib/b.mjs'; print('a'); export var a = 'A' + b;")
        put("https://ex.com/lib/b.mjs", "print('b'); export default 'B';")
        XCTAssertEqual(run(url: "/app/main.mjs"), true)
        XCTAssertEqual(out, ["b", "a", "main AB B https://ex.com/app/main.mjs"])
        XCTAssertEqual(errors, [])
        XCTAssertEqual(host.count("https://ex.com/lib/b.mjs"), 1)            // module map: one fetch per URL
        let top = host.requests.first { $0.url == "https://ex.com/app/main.mjs" }
        XCTAssertEqual(top?.isTopLevel, true); XCTAssertEqual(top?.destination, "script"); XCTAssertEqual(top?.moduleType, "javascript")
        let dep = host.requests.first { $0.url == "https://ex.com/app/a.mjs" }
        XCTAssertEqual(dep?.isTopLevel, false); XCTAssertEqual(dep?.referrer, "https://ex.com/app/main.mjs")
    }

    func testFetchIsAsynchronousAndParallel() {
        host.deferred = true
        put("https://ex.com/m.mjs", "import './x.mjs'; import './y.mjs'; print('m');")
        put("https://ex.com/x.mjs", "print('x')"); put("https://ex.com/y.mjs", "print('y')")
        var ran: Bool?
        justRunModuleScript(ctx, url: "https://ex.com/m.mjs") { ran = $0 }
        XCTAssertNil(ran); XCTAssertEqual(host.held.count, 1)
        host.flush(); loop()
        XCTAssertNil(ran); XCTAssertEqual(host.held.count, 2)                // both children requested together
        host.flush(); loop()
        XCTAssertEqual(ran, true); XCTAssertEqual(out, ["x", "y", "m"])
    }

    func testSameURLWhileFetchingIsFetchedOnce() {
        host.deferred = true
        put("https://ex.com/s.mjs", "print('s'); export var v = 1;")
        var n = 0
        justRunModuleScript(ctx, url: "https://ex.com/s.mjs") { _ in n += 1 }
        justRunModuleScript(ctx, url: "https://ex.com/s.mjs") { _ in n += 1 }
        eval("import('https://ex.com/s.mjs').then(function(ns){ print('ns', ns.v) })")
        XCTAssertEqual(host.held.count, 1)
        host.flush(); loop()
        XCTAssertEqual(n, 2)
        XCTAssertEqual(out, ["s", "ns 1"])                                     // evaluated once
    }

    func testInlineModuleScript() {
        put("https://ex.com/page/dep.mjs", "export const d = 'dep';")
        var ran: Bool?
        justRunModuleScript(ctx, source: "import {d} from './dep.mjs'; print(d, import.meta.url);") { ran = $0 }
        loop()
        XCTAssertEqual(ran, true)
        XCTAssertEqual(out, ["dep https://ex.com/page/index.html"])
        // A second inline script with the same base URL is a new module (inline scripts are not in the module map).
        justRunModuleScript(ctx, source: "print('second');") { _ in }
        loop()
        XCTAssertEqual(out.last, "second")
    }

    func testTwoPhaseFetchThenRun() {
        put("https://ex.com/a.mjs", "print('a ran')")
        var script: JustModuleScript?
        justFetchModuleScript(ctx, url: "https://ex.com/a.mjs") { script = $0 }
        loop()
        XCTAssertEqual(out, [])                                              // fetched, not run
        guard let s = script else { return XCTFail("no script") }
        XCTAssertFalse(s.isNull); XCTAssertEqual(s.baseURL, "https://ex.com/a.mjs")
        XCTAssertTrue(justRunModuleScript(ctx, s))
        XCTAssertEqual(out, ["a ran"])
    }

    func testFetchFailureIsNullScript() {
        put("https://ex.com/ok.mjs", "import './missing.mjs'; print('no');")
        XCTAssertEqual(run(url: "https://ex.com/ok.mjs"), false)
        XCTAssertEqual(run(url: "https://ex.com/nothing.mjs"), false)
        XCTAssertEqual(out, []); XCTAssertEqual(errors, [])                   // an `error` event, not a report
    }

    func testRedirectResponseURLIsTheBase() {
        host.redirects["https://ex.com/r.mjs"] = "https://cdn.ex.com/v2/r.mjs"
        put("https://cdn.ex.com/v2/r.mjs", "import {x} from './x.mjs'; print(x, import.meta.url);")
        put("https://cdn.ex.com/v2/x.mjs", "export var x = 'X';")
        XCTAssertEqual(run(url: "https://ex.com/r.mjs"), true)
        XCTAssertEqual(out, ["X https://cdn.ex.com/v2/r.mjs"])
    }

    func testErrorsAreReported() {
        put("https://ex.com/syn.mjs", "import './bad.mjs';")
        put("https://ex.com/bad.mjs", "let let = 1;")
        XCTAssertEqual(run(url: "https://ex.com/syn.mjs"), true)
        XCTAssertEqual(errors.count, 1); XCTAssertTrue(errors[0].hasPrefix("SyntaxError"), errors[0])
        errors = []
        put("https://ex.com/bare.mjs", "import 'react'; print('no');")
        XCTAssertEqual(run(url: "https://ex.com/bare.mjs"), true)
        XCTAssertEqual(errors, ["TypeError: Module name, 'react' does not resolve to a valid URL."])
        errors = []
        put("https://ex.com/throw.mjs", "throw new RangeError('boom');")
        XCTAssertEqual(run(url: "https://ex.com/throw.mjs"), true)
        XCTAssertEqual(errors, ["RangeError: boom"])
        errors = []
        put("https://ex.com/tla.mjs", "await null; throw new Error('late');")
        XCTAssertEqual(run(url: "https://ex.com/tla.mjs"), true)
        XCTAssertEqual(errors, ["Error: late"])
        errors = []
        put("https://ex.com/link.mjs", "import {nope} from './e.mjs';")
        put("https://ex.com/e.mjs", "export var yes = 1;")
        XCTAssertEqual(run(url: "https://ex.com/link.mjs"), true)
        XCTAssertEqual(errors.count, 1); XCTAssertTrue(errors[0].hasPrefix("SyntaxError"), errors[0])
    }

    // MARK: MIME types

    func testMIMEChecks() {
        put("https://ex.com/html.mjs", "print('x')", "text/html")
        XCTAssertEqual(run(url: "https://ex.com/html.mjs"), false)
        put("https://ex.com/js1.mjs", "print('js1')", "Application/JavaScript; charset=utf-8")
        put("https://ex.com/nomime.mjs", "print('nomime')", nil)
        XCTAssertEqual(run(url: "https://ex.com/js1.mjs"), true)
        XCTAssertEqual(run(url: "https://ex.com/nomime.mjs"), true)
        XCTAssertEqual(out, ["js1", "nomime"])
        XCTAssertTrue(justIsJSONMIMEType("application/ld+json")); XCTAssertTrue(justIsJSONMIMEType("text/json;x=1"))
        XCTAssertFalse(justIsJSONMIMEType("text/plain")); XCTAssertFalse(justIsJavaScriptMIMEType("text/json"))
    }

    // MARK: JSON modules

    func testJSONModules() {
        put("https://ex.com/d.json", "{\"k\": [1, 2]}", "application/json")
        put("https://ex.com/j.mjs", "import d from './d.json' with { type: 'json' }; export {default as d2} from './d.json' with { type: 'json' }; print(d.k[1]);")
        XCTAssertEqual(run(url: "https://ex.com/j.mjs"), true)
        XCTAssertEqual(out, ["2"]); XCTAssertEqual(errors, [])
        XCTAssertEqual(host.requests.first { $0.url == "https://ex.com/d.json" }?.destination, "json")
        // Without the attribute it is a JavaScript request: the JSON MIME type fails it.
        put("https://ex.com/nj.mjs", "import d from './d.json'; print('no');")
        XCTAssertEqual(run(url: "https://ex.com/nj.mjs"), false)
        // Dynamic, and a JSON attribute on a JS MIME type fails.
        put("https://ex.com/notjson", "{}", "text/javascript")
        eval("""
        import('https://ex.com/d.json', {with: {type: 'json'}}).then(function(ns){ print('dyn', ns.default.k.length) });
        import('https://ex.com/notjson', {with: {type: 'json'}}).catch(function(e){ print(e.name, e.message) });
        """)
        loop()
        XCTAssertEqual(Array(out.suffix(2)).sorted(), ["TypeError Importing a module script failed.", "dyn 2"].sorted())
        // An unsupported type / key is an error to rethrow.
        out = []; errors = []
        put("https://ex.com/css.mjs", "import s from './s.css' with { type: 'css' };")
        XCTAssertEqual(run(url: "https://ex.com/css.mjs"), true)
        XCTAssertEqual(errors, ["TypeError: Import attribute type \"css\" is not valid"])
        XCTAssertEqual(host.count("https://ex.com/s.css"), 0)
    }

    // MARK: import()

    func testDynamicImportFromScriptAndModule() {
        put("https://ex.com/page/lib.mjs", "export function f(){ return 'f' } print('lib');")
        put("https://ex.com/other/m.mjs", "import('./sib.mjs').then(function(ns){ print('sib', ns.s) });")
        put("https://ex.com/other/sib.mjs", "export var s = 'S';")
        eval("import('./lib.mjs').then(function(ns){ print(ns.f(), Object.keys(ns).join()) })")
        loop()
        XCTAssertEqual(out, ["lib", "f f"])
        XCTAssertEqual(run(url: "https://ex.com/other/m.mjs"), true)
        XCTAssertEqual(out.last, "sib S")
        // errors
        out = []
        put("https://ex.com/page/bad.mjs", "export var = 1")
        eval("""
        import('nope').catch(function(e){ print('1', e.name, e.message) });
        import('./missing.mjs').catch(function(e){ print('2', e.name, e.message) });
        import('./bad.mjs').catch(function(e){ print('3', e.name) });
        """)
        loop()
        XCTAssertEqual(out.sorted(), ["1 TypeError Module name, 'nope' does not resolve to a valid URL.",
                                      "2 TypeError Importing a module script failed.", "3 SyntaxError"])
        // A second import of a loaded module: no new fetch, same namespace.
        let before = host.requests.count
        out = []
        eval("Promise.all([import('./lib.mjs'), import('https://ex.com/page/lib.mjs')]).then(function(a){ print(a[0] === a[1]) })")
        loop()
        XCTAssertEqual(out, ["true"]); XCTAssertEqual(host.requests.count, before)
    }

    func testOffThreadHost() {
        host.offThread = true
        put("https://ex.com/t/a.mjs", "import {b} from './b.mjs'; print('a', b);")
        put("https://ex.com/t/b.mjs", "export var b = 2;")
        var ran: Bool?
        justRunModuleScript(ctx, url: "https://ex.com/t/a.mjs") { ran = $0 }
        rt.runLoop(until: .condition { ran != nil })
        XCTAssertEqual(ran, true); XCTAssertEqual(out, ["a 2"])
        var done = false
        eval("import('https://ex.com/t/b.mjs').then(function(n){ print('b', n.b) })")
        eval("import('https://ex.com/t/zzz.mjs').catch(function(e){ print('z', e.message) })")
        ctx.defineFunction(on: ctx.global, name: "done", length: 0) { _, _, _ in done = true; return .undefined }
        eval("import('https://ex.com/t/b.mjs').then(function(){ return import('https://ex.com/t/zzz.mjs') }).catch(done)")
        rt.runLoop(until: .condition { done })
        XCTAssertTrue(out.contains("b 2")); XCTAssertTrue(out.contains("z Importing a module script failed."))
    }

    // MARK: import.meta

    func testImportMeta() {
        XCTAssertNil(ctx.registerImportMap(#"{"imports": {"pkg": "/vendor/pkg.mjs"}}"#))
        put("https://ex.com/m/meta.mjs", """
        var d = Object.getOwnPropertyDescriptor(import.meta, 'resolve');
        print(Object.keys(import.meta).join(), Object.getPrototypeOf(import.meta), typeof d.value, d.writable, d.enumerable, d.configurable);
        print(import.meta.resolve('./x.js'), import.meta.resolve('pkg'), import.meta.resolve('https://o.org/a'), import.meta.resolve.length);
        try { import.meta.resolve('bare') } catch (e) { print(e.name, e.message) }
        """)
        XCTAssertEqual(run(url: "https://ex.com/m/meta.mjs"), true)
        XCTAssertEqual(out, ["url,resolve null function true true true",
                             "https://ex.com/m/x.js https://ex.com/vendor/pkg.mjs https://o.org/a 1",
                             "TypeError Module name, 'bare' does not resolve to a valid URL."])
    }

    // MARK: import maps

    func testImportMapsResolve() {
        XCTAssertNil(ctx.registerImportMap("""
        {"imports": {"react": "./vendor/react.mjs", "lib/": "/libs/v1/", "blocked": null, "bad/": "/nope"},
         "scopes": {"/scoped/": {"react": "/vendor/react-scoped.mjs"}},
         "integrity": {"./vendor/react.mjs": "sha384-abc"}}
        """, baseURL: "https://ex.com/page/"))
        func r(_ s: String, _ ref: String? = nil) -> String { let x = ctx.resolveModuleSpecifier(s, referrer: ref); return x.url ?? "E:" + (x.error ?? "") }
        XCTAssertEqual(r("react"), "https://ex.com/page/vendor/react.mjs")
        XCTAssertEqual(r("react", "https://ex.com/scoped/x/m.mjs"), "https://ex.com/vendor/react-scoped.mjs")
        XCTAssertEqual(r("lib/a/b.mjs"), "https://ex.com/libs/v1/a/b.mjs")
        XCTAssertEqual(r("lib/../../x"), "E:Module name, 'lib/../../x' does not resolve to a valid URL.")   // escapes the prefix
        XCTAssertEqual(r("blocked"), "E:Module name, 'blocked' does not resolve to a valid URL.")
        XCTAssertEqual(r("bad/x"), "E:Module name, 'bad/x' does not resolve to a valid URL.")
        XCTAssertEqual(r("./rel.mjs"), "https://ex.com/page/rel.mjs")
        XCTAssertEqual(r("data:text/javascript,1"), "data:text/javascript,1")
        XCTAssertEqual(r("other"), "E:Module name, 'other' does not resolve to a valid URL.")
        put("https://ex.com/page/vendor/react.mjs", "export default 'R'")
        put("https://ex.com/page/use.mjs", "import R from 'react'; print(R);")
        XCTAssertEqual(run(url: "https://ex.com/page/use.mjs"), true)
        XCTAssertEqual(out, ["R"])
        XCTAssertEqual(host.requests.first { $0.url == "https://ex.com/page/vendor/react.mjs" }?.integrity, "sha384-abc")
    }

    func testImportMapMergeAndResolvedSet() {
        var warnings: [String] = []
        ctx.installModuleLoader(host: host) { warnings.append($0) }
        XCTAssertNil(ctx.registerImportMap(#"{"imports": {"a": "/a1.mjs"}}"#))
        _ = ctx.resolveModuleSpecifier("a")                                      // "a" is now resolved
        _ = ctx.resolveModuleSpecifier("pkg/x")                                  // fails: not in the set
        XCTAssertNil(ctx.registerImportMap(#"{"imports": {"a": "/a2.mjs", "b": "/b.mjs", "pkg/": "/pkg/"}}"#))
        XCTAssertEqual(ctx.resolveModuleSpecifier("a").url, "https://ex.com/a1.mjs")   // old rule wins
        XCTAssertEqual(ctx.resolveModuleSpecifier("b").url, "https://ex.com/b.mjs")
        XCTAssertEqual(ctx.resolveModuleSpecifier("pkg/x").url, "https://ex.com/pkg/x")
        XCTAssertFalse(warnings.isEmpty)
        // A rule for an already resolved specifier is dropped.
        _ = ctx.resolveModuleSpecifier("./late.mjs")
        XCTAssertNil(ctx.registerImportMap(#"{"imports": {"https://ex.com/page/late.mjs": "/elsewhere.mjs", "c": "/c.mjs"}}"#))
        XCTAssertEqual(ctx.resolveModuleSpecifier("./late.mjs").url, "https://ex.com/page/late.mjs")
        XCTAssertEqual(ctx.resolveModuleSpecifier("c").url, "https://ex.com/c.mjs")
    }

    func testImportMapParseErrors() {
        XCTAssertEqual(ctx.registerImportMap("{"), "SyntaxError: import map is not valid JSON")
        XCTAssertEqual(ctx.registerImportMap("[]"), "TypeError: import map JSON must be an object")
        XCTAssertEqual(ctx.registerImportMap(#"{"imports": 1}"#), "TypeError: import map \"imports\" must be an object")
        XCTAssertEqual(ctx.registerImportMap(#"{"scopes": []}"#), "TypeError: import map \"scopes\" must be an object")
        XCTAssertEqual(ctx.registerImportMap(#"{"scopes": {"/x/": 2}}"#), "TypeError: import map scope \"/x/\" must be an object")
        XCTAssertEqual(errors, ["SyntaxError: import map is not valid JSON", "TypeError: import map JSON must be an object",
                                "TypeError: import map \"imports\" must be an object", "TypeError: import map \"scopes\" must be an object",
                                "TypeError: import map scope \"/x/\" must be an object"])
    }

    func testImportMapUnit() {
        let base = WHATWGURL.parse("https://h.com/d/", base: nil as WHATWGURL?)!
        guard case .success(let m) = JustImportMap.parse(#"{"imports": {"a/": "/x/", "a/b/": "/y/", "": "/e", "n": 3}}"#, baseURL: base) else {
            return XCTFail("parse")
        }
        var set: [JustImportMap.Resolved] = []
        guard case .success(let u) = m.resolve("a/b/c", baseURL: base, resolved: &set) else { return XCTFail("resolve") }
        XCTAssertEqual(u.href, "https://h.com/y/c")                              // the longest prefix wins
        XCTAssertNil(m.imports[""] ?? nil)
        guard case .failure = m.resolve("n", baseURL: base, resolved: &set) else { return XCTFail("n is blocked") }
        XCTAssertEqual(set.count, 1)
    }

    // MARK: lifetime

    func testTeardownWithPendingFetches() {
        host.deferred = true
        eval("import('https://ex.com/never.mjs'); import('https://ex.com/never2.mjs');")
        justRunModuleScript(ctx, url: "https://ex.com/never3.mjs") { _ in XCTFail("ran after teardown") }
        ctx = nil; rt.teardown(); rt = nil
        host.flush()                                                             // posts are refused
    }

    func testNoLeaks() {
        put("https://ex.com/l/a.mjs", "import {b} from './b.mjs'; import d from './d.json' with {type: 'json'}; export var a = {b: b, d: d, m: import.meta}; import('./b.mjs').then(function(n){ a.n = n });")
        put("https://ex.com/l/b.mjs", "export var b = [1, {}]; export function f(){ return b }")
        put("https://ex.com/l/d.json", "{\"x\": [{}]}", "application/json")
        let live = rt.stats.liveObjects, pay = justPayloadLive
        XCTAssertEqual(run(url: "https://ex.com/l/a.mjs"), true)
        eval("import('https://ex.com/l/a.mjs').then(function(n){ print(typeof n.a.m.resolve) })")
        loop()
        XCTAssertEqual(out, ["function"])
        ctx.discardModules()
        _ = rt.collectGarbage()
        XCTAssertLessThanOrEqual(rt.stats.liveObjects, live + 4)   // host function objects for import.meta.resolve may stay
        XCTAssertEqual(justPayloadLive, pay)
    }
}
