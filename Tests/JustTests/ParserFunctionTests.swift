// ParserFunctionTests.swift — PARSE-06: function records (kind, syntax, flags, parameters, length) of function
// declarations / expressions, generators, async functions, methods, accessors and arrows; the jsc error-text
// table (ParserFunctionCases{A,B}.swift, captured from the system jsc) parsed by Just and re-checked against jsc.

import XCTest
import Foundation
@testable import Just

final class ParserFunctionTests: XCTestCase {
    var heap: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    func options(_ m: PMode) -> JustCompileOptions {
        var o = JustCompileOptions()
        switch m {
        case .script: break
        case .strict: o.strict = true
        case .function: o.kind = .functionBody
        case .module: o.kind = .module
        }
        return o
    }

    /// Parse; returns one line per function record (source order) or the error message.
    func run(_ src: String, _ m: PMode = .script) -> (String, String?) {
        let bytes = Array(src.utf8)
        var out = "", err: String?
        bytes.withUnsafeBufferPointer { b in
            do throws(JustParseError) {
                let ast = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: options(m))
                out = (1..<ast.funcs.count).map { Self.describe(ast, ast.funcs[$0]) }.joined(separator: " | ")
            } catch { err = error.message }
        }
        return (out, err)
    }

    static let syntaxNames = ["decl", "expr", "arrow", "method", "get", "set", "ctor", "field", "static"]
    static let flagNames: [(UInt32, String)] = [
        (FF.async, "async"), (FF.generator, "gen"), (FF.method, "method"), (FF.named, "named"),
        (FF.expressionBody, "exprbody"), (FF.strict, "strict"), (FF.useStrictDirective, "usd"),
        (FF.simpleParams, "simple"), (FF.hasParamExpressions, "paramexpr"), (FF.duplicateParams, "dup"),
    ]

    /// `syntax name? flags… len=N (params) body=N`.
    static func describe(_ ast: JustAST, _ f: ASTFunc) -> String {
        var s = syntaxNames[Int(f.syntax)]
        if f.name != 0 { s += " " + ast.text(f.name) }
        for (bit, name) in flagNames where f.flags & bit != 0 { s += " " + name }
        s += " len=\(f.length) (" + ast.items(f.params).map { param(ast, $0) }.joined(separator: " ") + ")"
        return s + " body=\(f.body.count)"
    }

    static func param(_ ast: JustAST, _ id: NodeID) -> String {
        if id == 0 { return "_" }
        let n = ast[id]
        func list() -> String { ast.items(ASTList(start: n.a, count: n.b)).map { param(ast, $0) }.joined(separator: " ") }
        switch n.kind {
        case .identifier: return ast.text(id)
        case .assignPattern: return "(= \(param(ast, NodeID(n.a))) \(ast.text(NodeID(n.b))))"
        case .rest: return "(... \(param(ast, NodeID(n.a))))"
        case .arrayPattern: return "[\(list())]"
        case .objectPattern: return "{\(list())}"
        case .patternProp: return "\(ast.text(NodeID(n.a))):\(param(ast, NodeID(n.b)))"
        default: return "<\(n.kind)>"
        }
    }

    static let shapes: [(String, PMode, String)] = [
        ("function f(a, b) {}", .script, "decl f simple len=2 (a b) body=0"),
        ("function f() { 'use strict'; return 1 }", .script, "decl f strict usd simple len=0 () body=2"),
        ("function f(a = 1, b) {}", .script, "decl f paramexpr len=0 ((= a 1) b) body=0"),
        ("function f(a, ...r) {}", .script, "decl f len=1 (a (... r)) body=0"),
        ("function f([a, b], {c, d: e}, f = 2) {}", .script, "decl f paramexpr len=2 ([a b] {c:c d:e} (= f 2)) body=0"),
        ("function f(a, a) {}", .script, "decl f simple dup len=2 (a a) body=0"),
        ("function f(a, b,) {}", .script, "decl f simple len=2 (a b) body=0"),
        ("x = function () {}", .script, "expr simple len=0 () body=0"),
        ("x = function g() {}", .script, "expr g named simple len=0 () body=0"),
        ("x = function* g(a) { yield a }", .script, "expr g gen named simple len=1 (a) body=1"),
        ("async function f(a) { await a }", .script, "decl f async simple len=1 (a) body=1"),
        ("async function* f() { yield await 1 }", .script, "decl f async gen simple len=0 () body=1"),
        ("x = async function () {}", .script, "expr async simple len=0 () body=0"),
        ("function* yield_() {} function yield() {}", .script, "decl yield_ gen simple len=0 () body=0 | decl yield simple len=0 () body=0"),
        ("async function f() { x = function await() {} }", .script, "decl f async simple len=0 () body=1 | expr await named simple len=0 () body=0"),
        ("function* g() { x = function yield() {} }", .script, "decl g gen simple len=0 () body=1 | expr yield named simple len=0 () body=0"),
        ("x = a => a", .script, "arrow exprbody simple len=1 (a) body=1"),
        ("x = (a, b) => { return a }", .script, "arrow simple len=2 (a b) body=1"),
        ("x = () => {}", .script, "arrow simple len=0 () body=0"),
        ("x = (a = 1, [b], {c}, ...d) => 0", .script, "arrow exprbody paramexpr len=0 ((= a 1) [b] {c:c} (... d)) body=1"),
        ("x = async a => a", .script, "arrow async exprbody simple len=1 (a) body=1"),
        ("x = async (a, b) => await a", .script, "arrow async exprbody simple len=2 (a b) body=1"),
        ("x = async () => {}", .script, "arrow async simple len=0 () body=0"),
        ("x = (a) => b => c", .script, "arrow exprbody simple len=1 (a) body=1 | arrow exprbody simple len=1 (b) body=1"),
        ("x = ({a = 1}) => a", .script, "arrow exprbody paramexpr len=1 ({a:(= a 1)}) body=1"),
        ("x = ([a, ...b]) => a", .script, "arrow exprbody len=1 ([a (... b)]) body=1"),
        ("x = (a) => { 'use strict' }", .script, "arrow strict usd simple len=1 (a) body=1"),
        ("x = { m(a) {}, get g() { return 1 }, set s(v) {}, *gen() {}, async am() {}, async *ag() {} }", .script, "method method simple len=1 (a) body=0 | get method simple len=0 () body=1 | set method simple len=1 (v) body=0 | method gen method simple len=0 () body=0 | method async method simple len=0 () body=0 | method async gen method simple len=0 () body=0"),
        ("x = { 'k'(a, b = 1) {} }", .script, "method method paramexpr len=1 (a (= b 1)) body=0"),
        ("x = { [k]() {} }", .script, "method method simple len=0 () body=0"),
        ("function f(a) {}", .strict, "decl f strict simple len=1 (a) body=0"),
        ("x = await => await", .script, "arrow exprbody simple len=1 (await) body=1"),
        ("x = yield => yield", .script, "arrow exprbody simple len=1 (yield) body=1"),
        ("async\nfunction f() {}", .script, "decl f simple len=0 () body=0"),
        ("x = async\n(a)", .script, ""),
        ("return a => a", .function, "arrow exprbody simple len=1 (a) body=1"),
        ("export default async function f() {}", .module, "decl f async strict simple len=0 () body=0"),
        ("x = (a) => (b) => (c) => a + b + c", .script, "arrow exprbody simple len=1 (a) body=1 | arrow exprbody simple len=1 (b) body=1 | arrow exprbody simple len=1 (c) body=1"),
        ("f(function () {}, () => 1)", .script, "expr simple len=0 () body=0 | arrow exprbody simple len=0 () body=1"),
    ]

    func testAsyncArrowUsesTokenLineTerminatorsThroughComments() {
        let (shape, error) = run("let f = async /* comment */ (x) /* another */ => x;")
        XCTAssertNil(error)
        XCTAssertTrue(shape.contains("arrow async"))
        XCTAssertNotNil(run("let f = async /* \n */ (x) => x;").1)
        XCTAssertNotNil(run("let f = async (x) /* \u{2028} */ => x;").1)
        XCTAssertNotNil(run(#"let f = as\u0079nc /* comment */ (x) => x;"#).1)
        XCTAssertNil(run("let value = async /* \n */ (1);").1)
    }

    func testShapes() {
        for (src, m, want) in Self.shapes {
            let (got, err) = run(src, m)
            XCTAssertNil(err, "\(src.debugDescription): \(err ?? "")")
            XCTAssertEqual(got, want, src.debugDescription)
        }
    }

    /// Every row of the error table parses in Just to exactly jsc's text ("" = parses).
    func testErrorTexts() {
        for (src, m, want) in Self.errorCases {
            let (_, err) = run(src, m)
            XCTAssertEqual(err ?? "", want, "\(m) \(src.debugDescription)")
        }
    }

    /// The table is jsc's: re-run every row through the system jsc (`checkScriptSyntax` / `checkModuleSyntax` /
    /// `Function`; strict rows get a `'use strict'; ` prefix).
    func testErrorTextsMatchSystemJSC() throws {
        let jsc = LexerErrorTextTests.jsc
        guard FileManager.default.isExecutableFile(atPath: jsc) else { throw XCTSkip("no system jsc") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parse06-jsc-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func lit(_ s: String) -> String { "\"" + s.utf16.map { String(format: "\\u%04x", $0) }.joined() + "\"" }
        var js = "function m(e) { var s = String(e); return /^SyntaxError: /.test(s) ? s.slice(13).replace(/:\\d+$/, '') : 'other ' + s; }\n"
        for (src, mode, _) in Self.errorCases {
            let call: String
            switch mode {
            case .script: call = "checkScriptSyntax(\(lit(src)))"
            case .strict: call = "checkScriptSyntax(\(lit("'use strict'; " + src)))"
            case .function: call = "Function(\(lit(src)))"
            case .module: call = "checkModuleSyntax(\(lit(src)))"
            }
            js += "try { \(call); print('\"\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
        }
        let file = dir.appendingPathComponent("cases.js")
        try js.write(to: file, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: jsc); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let lines = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, Self.errorCases.count)
        for (i, (src, mode, want)) in Self.errorCases.enumerated() where i < lines.count {
            let got = (try? JSONDecoder().decode(String.self, from: Data(lines[i].utf8))) ?? lines[i]
            XCTAssertEqual(got, want, "jsc on \(mode) \(src.debugDescription)")
        }
    }
}
