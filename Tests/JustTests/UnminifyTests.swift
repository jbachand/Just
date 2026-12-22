// UnminifyTests.swift — MISC-11: JustUnminifier (Tooling/Unminifier.swift) and JustScriptSources
// (Tooling/ScriptSources.swift). Port of JeffJS's Tests/JeffJSTests/UnminifierTests.swift: the formatted text
// tokenizes to the same tokens and runs the same; ASI, templates, regex literals, the position map, excerpts,
// enclosing functions, stack rewriting, the script-source registry. Plus: every case of
// Golden/unminify.jeffjs.json (captured from jeffjs-cli --unminify by Tools/misc11/capture.py) formats to
// JeffJS's exact text. (JeffJS's bytecode-hash checks have no Just equivalent: the run comparisons stand in.)

import XCTest
@testable import Just

final class UnminifyTests: XCTestCase {

    // MARK: helpers

    /// Formats `src`, checks the token round trip and returns the result.
    @discardableResult
    private func roundTrip(_ src: String, _ options: JustUnminifyOptions = JustUnminifyOptions(),
                           file: StaticString = #filePath, line: UInt = #line) -> JustUnminified {
        let r = JustUnminifier.format(src, options: options)
        XCTAssertTrue(r.ok, "did not tokenize: \(r.error ?? "")", file: file, line: line)
        let a = JustUnminifier.tokenSignature(src)
        let b = JustUnminifier.tokenSignature(r.text)
        XCTAssertNil(b.error, "formatted text does not tokenize", file: file, line: line)
        XCTAssertEqual(a.types, b.types, "token types differ for:\n\(src)\n---\n\(r.text)", file: file, line: line)
        XCTAssertEqual(a.texts, b.texts, "token texts differ for:\n\(src)\n---\n\(r.text)", file: file, line: line)
        return r
    }

    /// Runs `src` in a fresh runtime: the completion value as a string, or "THROW <text>".
    private func run(_ src: String, filename: String = "<test>") -> String {
        let rt = JustRuntime()
        defer { rt.teardown() }
        let ctx = rt.newContext()
        let v = ctx.eval(source: src, filename: filename)
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }

    private static let fixtures = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("rn_fixtures")
    /// Large minified bundles to round-trip: paths relative to ~/rn_fixtures, one per line of
    /// ~/rn_fixtures/unminify_bundles.txt, or absolute paths in JUST_UNMINIFY_BUNDLES separated by ":".
    private static let bundles: [String] = {
        if let env = ProcessInfo.processInfo.environment["JUST_UNMINIFY_BUNDLES"], !env.isEmpty {
            return env.split(separator: ":").map(String.init)
        }
        let list = fixtures.appendingPathComponent("unminify_bundles.txt")
        guard let text = try? String(contentsOf: list, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }()

    // MARK: identical to JeffJS

    private struct GoldenCase: Decodable { let src: String; let indent: Int; let width: Int; let pos: Int; let ok: Bool; let out: String }

    /// Every captured case formats to jeffjs-cli's exact output.
    func testOutputsMatchJeffJS() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/unminify.jeffjs.json")
        let cases = try JSONDecoder().decode([GoldenCase].self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(cases.count, 30)
        // Deliberate deviation: JeffJS prints comments after the last token twice (its trailing gap was scanned
        // again after EOF); Just prints them once.
        let deviations: [String: String] = ["a\n// trailing\n/* end */": "a\n// trailing\n/* end */\n"]
        for c in cases {
            var o = JustUnminifyOptions()
            if c.indent > 0 { o.indentWidth = c.indent }
            if c.width > 0 { o.maxLineLength = max(20, c.width) }
            if c.pos > 0 { o.positionCommentEvery = c.pos }
            let r = JustUnminifier.format(c.src, options: o)
            XCTAssertEqual(r.ok, c.ok, c.src)
            XCTAssertEqual(r.text, deviations[c.src] ?? c.out, "differs from JeffJS for:\n\(c.src)")
            if r.ok { roundTrip(c.src, o) }
        }
    }

    // MARK: real bundles

    /// Real bundles (when a list is given, see `bundles`): identical tokens, position map spot check.
    func testRealBundlesRoundTrip() throws {
        var found = 0
        for rel in Self.bundles {
            let url = rel.hasPrefix("/") ? URL(fileURLWithPath: rel) : Self.fixtures.appendingPathComponent(rel)
            guard let data = FileManager.default.contents(atPath: url.path) else { continue }
            found += 1
            let src = String(decoding: data, as: UTF8.self)
            let r = JustUnminifier.format(src)
            XCTAssertTrue(r.ok, rel)
            let a = JustUnminifier.tokenSignature(src)
            let b = JustUnminifier.tokenSignature(r.text)
            XCTAssertTrue(a.types == b.types && a.texts == b.texts, "\(rel): token sequence differs")
            let srcBytes = Array(src.utf8), outBytes = Array(r.text.utf8)
            let runs = r.mapRuns()
            var checked = 0
            for o in stride(from: 0, to: runs.count - 1, by: 97) {
                let orig = runs[o].original
                guard let (l, c) = r.originalLineColumn(offset: orig),
                      let (fl, fc) = r.formattedPosition(line: l, column: c),
                      let fo = r.formattedOffsetOf(line: fl, column: fc) else { XCTFail("unmapped"); continue }
                let n = min(12, runs[o + 1].original - orig, outBytes.count - fo)
                if n <= 0 || srcBytes[orig] == 0x20 || srcBytes[orig] == 0x0A { continue }
                XCTAssertEqual(Array(srcBytes[orig ..< orig + n]), Array(outBytes[fo ..< fo + n]), "\(rel) @\(l):\(c)")
                if let (bl, bc) = r.originalPosition(line: fl, column: fc) { XCTAssertEqual(bl, l); XCTAssertEqual(bc, c) }
                checked += 1
                if checked > 400 { break }
            }
        }
        if found == 0 { throw XCTSkip("no bundle list (JUST_UNMINIFY_BUNDLES or ~/rn_fixtures/unminify_bundles.txt)") }
    }

    // MARK: ASI

    func testASIHazardsKeepMeaning() {
        let cases: [String] = [
            "var a=1,b=2,c=3\na\n++b\nc;[a,b,c].join()",
            "function f(){return\n42}; String(f())",
            "function g(){return(\n42)}; g()",
            "var x=function(){return 7}\n(function(){return 1})\n; typeof x",
            "var y=[1,2]\n[0]\n; String(y)",
            "var t=String.raw\n`a${1}`\n; t",
            "var i=0;for(;;){if(++i>3)break\n}i",
            "var k=0;a:for(;;){k++\nbreak a\n}k",
            "function* h(){yield\n1}; String(h().next().value)",
            "var o={a:1}\nvar p=o.a\n-1\n;p",
            "var s='x'\n;/re/g.test(s)",
            "let q=1\nlet r=2\nq+r",
            "var u=1;u\n--\nu;u",
            "var n=1;n++\n;n",
            "throw0=1;try{throw new Error('e'+\n1)}catch(e){e.message}",
            "async function af(){return await\n1}; typeof af",
            "var obj={get\nx(){return 5}}; obj.x",
            "var v = 1 /*\n*/ + 2; v",
            "var w=function(){return 2}\n/*c*/(w)\n;w",
        ]
        for src in cases {
            let r = roundTrip(src)
            XCTAssertEqual(run(src), run(r.text), "runs differently:\n\(src)\n---\n\(r.text)")
        }
    }

    func testNoNewlineAfterRestrictedKeywords() {
        let long = (0 ..< 60).map { "aa\($0)" }.joined(separator: "&&")
        let r = roundTrip("function f(){return \(long)}", JustUnminifyOptions(maxLineLength: 40))
        XCTAssertFalse(r.text.contains("return\n"), r.text)
        let r2 = roundTrip("function f(){throw new Error(\"\(String(repeating: "x", count: 200))\")}",
                           JustUnminifyOptions(maxLineLength: 40))
        XCTAssertTrue(r2.text.contains("throw new Error("), r2.text)
        let r3 = roundTrip("for(var i=0,j=\(long);i<j;i++){}", JustUnminifyOptions(maxLineLength: 40))
        let header = r3.text.components(separatedBy: "{").first ?? ""
        XCTAssertFalse(header.contains("\n"), "newline in a for header:\n\(r3.text)")
    }

    // MARK: templates, regex, syntax coverage

    func testTemplateLiterals() {
        let src = "var a=1,b={c:2};var s=`x${a}y${`in${b.c}ner${`deep${a+1}`}`}z${{k:3}.k}w`,m=`line1\n  line2 ${a}\nline3`,t=String.raw`\\n${a}`;[s,m,t].join('|')"
        let r = roundTrip(src)
        XCTAssertEqual(run(src), run(r.text))
        XCTAssertTrue(r.text.contains("`line1\n  line2 ${a}\nline3`"), "template text changed:\n\(r.text)")
    }

    func testRegexAndDivision() {
        let src = """
        var a=4,b=2,g=1,x='a/b';if(a)/a\\/b/.test(x)&&(g=a/b/g);var r=[/[/]/,/=/g,a/=b,x.replace(/\\//g,'|')];\
        function f(){return/z+/i.test('ZZ')}var o={k:1}/2;{}/foo/.test('foo');var c=a++/2;typeof/x/;\
        var d=(a)/b/1;String([g,r,f(),o,c,d])
        """
        let r = roundTrip(src)
        XCTAssertEqual(run(src), run(r.text), r.text)
    }

    func testSyntaxCoverage() {
        let src = """
        "use strict";class A extends Object{#p=1;static s=2;static{A.t=3}get v(){return this.#p}set v(x){this.#p=x}\
        static async*gen(){yield*[1,2]}#m(){return #p in this}m(){return this.#m()}['comp'+1](){return 1}}\
        const{a:aa=1,...rest}={b:2},[p1,,p3=3]=[1,2];let n=1_000_000+0x1F+0b11+0o7+1n.toString().length;\
        var oc={d:{e:null}}?.d?.e??'dflt',lbl=0;outer:for(const k of[1,2]){for(const j in{z:1}){if(k>1)break outer;else if(j)continue outer;else{lbl++}}}\
        switch(n){case 1:case 2:lbl+=2;break;default:lbl+=1}do{lbl++}while(lbl<5);try{null.x}catch{lbl++}finally{lbl++}\
        var fnE=function*(){},arrow=async(x,y=2)=>({x,y}),iife=(function(){return this})(),nt=function(){return new.target}();\
        var obj={async*ag(){},get [Symbol.iterator](){return null},set z(v){},if:1,class:2,default:3,'q-r':4,5:6};\
        label2:{break label2}if(!n)n=-(-n)+ +n- -n;var del=delete obj.if,vo=void 0,io='if'in obj,ins=obj instanceof Object;\
        [new A().v,A.s,A.t,aa,rest.b,p1,p3,n,oc,lbl,obj.default,obj.class,del,vo,io,ins,typeof nt].join()
        """
        let r = roundTrip(src)
        XCTAssertEqual(run(src), run(r.text), r.text)
    }

    func testCommentsKeptAndPositionComments() {
        let src = "/*! license */\nvar a=1;// trailing\nvar b=/*inline*/2;\n/* block\n   two lines */\nfunction f(){return a+b}f()"
        let r = roundTrip(src)
        XCTAssertTrue(r.text.contains("/*! license */"))
        XCTAssertTrue(r.text.contains("// trailing\n"))
        XCTAssertTrue(r.text.contains("/*inline*/"))
        XCTAssertEqual(run(src), run(r.text))
        let r2 = roundTrip("var a=1;var b=2;var c=3;var d=4;function f(){return a}", JustUnminifyOptions(positionCommentEvery: 2))
        XCTAssertTrue(r2.text.contains("// <1:"), r2.text)
        XCTAssertEqual(run("var a=1;var b=2;var c=3;var d=4;function f(){return a};f()"), run(r2.text + ";f()"))
        // Comments after the last token appear once.
        XCTAssertEqual(JustUnminifier.format("a\n// t\n/* e */").text, "a\n// t\n/* e */\n")
        XCTAssertEqual(JustUnminifier.format("/* only */").text, "/* only */\n")
    }

    func testFormattingShape() {
        let r = roundTrip("function f(a,b){if(a){return b}else{return{x:1,y:[1,2,3]}}}")
        XCTAssertEqual(r.text, """
        function f(a, b) {
          if (a) {
            return b
          } else {
            return { x: 1, y: [1, 2, 3] }
          }
        }

        """)
        let r2 = roundTrip("switch(x){case 1:a();break;default:b()}")
        XCTAssertEqual(r2.text, "switch (x) {\n  case 1:\n    a();\n    break;\n  default:\n    b()\n}\n")
    }

    func testBrokenSourceComesBackUnchanged() {
        let src = "var s = 'unterminated"
        let r = JustUnminifier.format(src)
        XCTAssertFalse(r.ok)
        XCTAssertNotNil(r.error)
        XCTAssertEqual(r.text, src)
        XCTAssertEqual(r.formattedPosition(line: 1, column: 5)?.column, 5)
        XCTAssertNotNil(JustUnminifier.tokenSignature(src).error)
        XCTAssertTrue(JustUnminifier.format("").ok)
        XCTAssertEqual(JustUnminifier.format("").text, "")
    }

    // MARK: position map, excerpt, enclosing function, stacks

    func testPositionMapExcerptAndEnclosingFunction() {
        let src = "var a=1;function outer(x){var y=x+1;function inner(z){return z.missing.deep}return inner(y)}outer(a)"
        let r = roundTrip(src)
        let col = (src.range(of: ".deep")!.lowerBound.utf16Offset(in: src)) + 1
        guard let (l, c) = r.formattedPosition(line: 1, column: col) else { return XCTFail() }
        let line = r.formattedLine(l)!
        let idx = line.utf8.index(line.utf8.startIndex, offsetBy: c - 1)
        XCTAssertTrue(String(line[idx...]).hasPrefix(".deep"), line)
        let ex = r.excerpt(originalLine: 1, column: col, context: 2)!
        XCTAssertEqual(ex.targetLine, l)
        XCTAssertEqual(ex.lines.count, 5)
        XCTAssertTrue(ex.lines[ex.targetLine - ex.firstLine].contains("return z.missing.deep"))
        let fn = r.enclosingFunction(originalLine: 1, column: col)!
        XCTAssertTrue(fn.text.hasPrefix("function inner(z) {"), fn.text)
        XCTAssertTrue(fn.text.hasSuffix("}"), fn.text)
        let outerCol = (src.range(of: "x+1")!.lowerBound.utf16Offset(in: src)) + 1
        XCTAssertTrue(r.enclosingFunction(originalLine: 1, column: outerCol)!.text.hasPrefix("function outer(x) {"))
        XCTAssertNil(r.enclosingFunction(originalLine: 1, column: 3))
        let src2 = "var o={m(a){return[1].map(v=>{return v.q.w})}};o.m()"
        let r2 = roundTrip(src2)
        let c2 = (src2.range(of: ".w")!.lowerBound.utf16Offset(in: src2)) + 1
        XCTAssertTrue(r2.enclosingFunction(originalLine: 1, column: c2)!.text.hasPrefix("v => {"))
        let c3 = (src2.range(of: "[1]")!.lowerBound.utf16Offset(in: src2)) + 1
        XCTAssertTrue(r2.enclosingFunction(originalLine: 1, column: c3)!.text.hasPrefix("m(a) {"))
    }

    func testUTF16Columns() {
        // "é" = 2 bytes / 1 unit, "😀" = 4 bytes / 2 units.
        let src = "var é='😀';var t=1;\nnull.x"
        let r = roundTrip(src)
        let u16 = (src.range(of: "var t")!.lowerBound.utf16Offset(in: src)) + 1
        let b = src.utf8.distance(from: src.utf8.startIndex, to: src.range(of: "var t")!.lowerBound) + 1
        XCTAssertEqual(r.originalByteColumn(line: 1, utf16Column: u16), b)
        XCTAssertEqual(r.originalByteColumn(line: 1, utf16Column: 3), 3)
        XCTAssertEqual(r.originalByteColumn(line: 2, utf16Column: 5), 5)
        guard let (fl, fc) = r.formattedPosition(line: 1, utf16Column: u16) else { return XCTFail() }
        let line = r.formattedLine(fl)!
        XCTAssertTrue(String(line.utf16.dropFirst(fc - 1))!.hasPrefix("var t"), "\(line) @\(fc)")
        XCTAssertEqual(r.formattedUTF16Column(line: 1, byteColumn: 1), 1)
    }

    func testEngineStackPositionsMapThroughTheFormatter() {
        // Just's Error.stack line:col (UTF-16 columns) map to the throwing expression in the formatted text.
        let src = "function f(){var é='ü';return null.x}function g(){return f()}var s;try{g()}catch(e){s=e.stack}s"
        let stack = run(src, filename: "https://example.com/app.min.js?v=3")
        let loc = JustStackLocation.parse(stack)
        XCTAssertEqual(loc?.url, "https://example.com/app.min.js", stack)
        let r = roundTrip(src)
        guard let loc, let (l, c) = r.formattedPosition(line: loc.line, utf16Column: loc.column) else { return XCTFail(stack) }
        let line = r.formattedLine(l)!
        XCTAssertTrue(line.contains("return null.x"), line)
        let rest = String(line.utf16.dropFirst(c - 1))!
        XCTAssertTrue(rest.hasPrefix(".x") || rest.hasPrefix("null.x"), "\(line) @\(c)")
        let rewritten = r.rewriteStack(stack) { $0.hasSuffix("app.min.js") }
        XCTAssertTrue(rewritten.contains("-> unminified \(l):\(c)"), rewritten)
        XCTAssertTrue(rewritten.contains("return null.x"), rewritten)
    }

    func testStackLocationParsing() {
        XCTAssertEqual(JustStackLocation.parse("foo@https://a.b/c.js:1:234"),
                       JustStackLocation(url: "https://a.b/c.js", line: 1, column: 234))
        XCTAssertEqual(JustStackLocation.parse("[https://a.b/c.js?x=1:2:3] TypeError: x"),
                       JustStackLocation(url: "https://a.b/c.js?x=1", line: 2, column: 3))
        XCTAssertEqual(JustStackLocation.parse("    at f (https://a.b/c.js:10:20)"),
                       JustStackLocation(url: "https://a.b/c.js", line: 10, column: 20))
        XCTAssertEqual(JustStackLocation.parse("[JeffJS #3] https://a.b/c.js?v=1: TypeError: no\nf@https://a.b/c.js:1:9"),
                       JustStackLocation(url: "https://a.b/c.js", line: 1, column: 9))
        XCTAssertNil(JustStackLocation.parse("global code@"))
        XCTAssertEqual(JustStackLocation.all(in: "a@file:///x/y.js:1:2\nb@/tmp/z.js:3:4").count, 2)
    }

    // MARK: script-source registry

    func testScriptSourceRegistry() {
        let url = "https://cdn.example.com/bundle.min.js?h=abc"
        let key = "https://cdn.example.com/bundle.min.js"
        let src = "function keep(){return 1}var x=keep();x"
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let v = ctx.eval(source: src, filename: url)
        ctx.release(v)
        XCTAssertEqual(JustScriptSources.sourceText(forURL: key), src)
        XCTAssertEqual(JustScriptSources.sourceText(forURL: key + "#frag"), src)
        XCTAssertEqual(JustScriptSources.sourceByteCount(forURL: url), src.utf8.count)
        XCTAssertTrue(JustScriptSources.liveURLs.contains(key))
        XCTAssertEqual(JustScriptSources.unminified(forURL: key)?.text, "function keep() {\n  return 1\n}\nvar x = keep();\nx\n")
        // A later script with the same stripped URL wins; eval code and placeholder names are not registered.
        let v2 = ctx.eval(source: "var y=eval('2');y", filename: key + "?h=def")
        ctx.release(v2)
        XCTAssertEqual(JustScriptSources.sourceText(forURL: key), "var y=eval('2');y")
        let v3 = ctx.eval(source: "3", filename: "<inline>")
        ctx.release(v3)
        XCTAssertNil(JustScriptSources.sourceText(forURL: "<inline>"))
        // File paths keep their query (no scheme), as stack frames print them.
        let v4 = ctx.eval(source: "4", filename: "/tmp/misc11.js")
        ctx.release(v4)
        XCTAssertEqual(JustScriptSources.sourceText(forURL: "/tmp/misc11.js"), "4")
        // Never keeps a text alive: teardown frees every code, and the sources leave the registry.
        rt.teardown()
        XCTAssertNil(JustScriptSources.sourceBytes(forURL: key))
        XCTAssertNil(JustScriptSources.sourceBytes(forURL: "/tmp/misc11.js"))
        XCTAssertFalse(JustScriptSources.liveURLs.contains(key))
    }

    func testScriptSourceRegistryOnSyntaxError() {
        let rt = JustRuntime()
        defer { rt.teardown() }
        let ctx = rt.newContext()
        let v = ctx.eval(source: "var = ;", filename: "https://e.example/bad.js")
        if v.isException { ctx.release(ctx.takeException()) } else { ctx.release(v) }
        XCTAssertNil(JustScriptSources.sourceBytes(forURL: "https://e.example/bad.js"))
    }
}

extension JustUnminified {
    /// Formatted byte offset of a formatted line:column (tests).
    func formattedOffsetOf(line: Int, column: Int) -> Int? {
        Self.offset(line: line, column: column, starts: outLineStarts, limit: text.utf8.count)
    }
}
