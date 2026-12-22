// ParserModulesTests.swift — PARSE-09: module goal. AST shapes of import / export, JSC error texts (tables in
// ParserModulesCases{1,2,Ext}.swift, re-run against the system jsc), early errors, spans, error locations.
// The base tables use only constructs of PARSE-03/04. `JUST_PARSE_MODULES_FULL=1` adds the cases that need the
// function / class / pattern / literal hooks (PARSE-05..08), which are stubs until those packages land.

import XCTest
import Foundation
@testable import Just

final class ParserModulesTests: XCTestCase {
    var heap: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    static var full: Bool { ProcessInfo.processInfo.environment["JUST_PARSE_MODULES_FULL"] != nil }

    func parse(_ src: String, _ body: (JustAST?, JustParseError?) -> Void) {
        let bytes = Array(src.utf8)
        bytes.withUnsafeBufferPointer { b in
            var o = JustCompileOptions(); o.kind = .module
            do throws(JustParseError) {
                let ast = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o)
                body(ast, nil)
            } catch { body(nil, error) }
        }
    }

    // MARK: S-expressions

    static func dump(_ ast: JustAST, _ id: NodeID) -> String {
        if id == 0 { return "_" }
        let n = ast[id]
        func d(_ x: Int32) -> String { dump(ast, NodeID(x)) }
        func items(_ s: Int32, _ c: Int32) -> [NodeID] { Array(ast.items(ASTList(start: s, count: c))) }
        func attrs(_ s: Int32, _ c: Int32) -> String {
            c == 0 ? "" : " with {" + items(s, c).map { "\(d(ast[$0].a)):\(d(ast[$0].b))" }.joined(separator: ",") + "}"
        }
        switch n.kind {
        case .program: return items(ast.funcs[0].body.start, ast.funcs[0].body.count).map { dump(ast, $0) }.joined(separator: " ")
        case .importSpecifier:
            switch ImportKind(rawValue: n.op)! {
            case .default: return "default:" + d(n.b)
            case .namespace: return "*:" + d(n.b)
            case .named: return n.a == n.b ? d(n.a) : "\(d(n.a)) as \(d(n.b))"
            }
        case .importDecl:
            return "(import \(d(n.a)) [\(items(n.b, n.c).map { dump(ast, $0) }.joined(separator: " "))]\(attrs(n.d, n.e)))"
        case .exportSpecifier: return n.a == n.b ? d(n.a) : "\(d(n.a)) as \(d(n.b))"
        case .exportNamed:
            if n.a != 0 { return "(export \(ParserTests.dump(ast, NodeID(n.a))))" }
            let specs = items(n.b, n.c).map { dump(ast, $0) }.joined(separator: " ")
            return "(export {\(specs)}" + (n.d != 0 ? " from \(d(n.d))" + attrs(n.e, Int32(n.op)) : "") + ")"
        case .exportDefault: return "(export-default\(["", ".fn", ".class"][Int(n.op)]) \(ParserTests.dump(ast, NodeID(n.a))))"
        case .exportAll: return "(export* \(n.b != 0 ? "as \(d(n.b)) " : "")from \(d(n.a))\(attrs(n.c, n.d)))"
        default: return ParserTests.dump(ast, id)
        }
    }

    func shape(_ src: String) -> String {
        var out = ""
        parse(src) { ast, err in out = err.map { "ERR " + $0.message } ?? ParserModulesTests.dump(ast!, ast!.root) }
        return out
    }

    static let shapes: [(String, String)] = [
        ("import a from 'x'", "(import 'x' [default:a])"),
        ("import * as ns from \"x\";", "(import \"x\" [*:ns])"),
        ("import 'x'", "(import 'x' [])"),
        ("import {a, b as c, default as d, 'e f' as g} from 'x'", "(import 'x' [a b as c default as d 'e f' as g])"),
        ("import {a,} from 'x'", "(import 'x' [a])"),
        ("import {} from 'x'", "(import 'x' [])"),
        ("import a, {b} from 'x'", "(import 'x' [default:a b])"),
        ("import a, * as b from 'x'", "(import 'x' [default:a *:b])"),
        ("import {as as as} from 'x'", "(import 'x' [as as as])"),
        ("import async, {of, get as set} from 'x'", "(import 'x' [default:async of get as set])"),
        ("import a from 'x' with {type: 'json'}", "(import 'x' [default:a] with {type:'json'})"),
        ("import a from 'x' with {'type': 'json', k: 'v',}", "(import 'x' [default:a] with {'type':'json',k:'v'})"),
        ("import 'x' with {}", "(import 'x' [])"),
        ("import a from 'x'\nwith {type: 'json'}", "(import 'x' [default:a] with {type:'json'})"),
        ("import(a); import.meta", "expr (import a); expr import.meta;"),
        ("export var a = 1, b", "(export var a=1 b;)"),
        ("export let a = 1", "(export let a=1;)"),
        ("export const a = 1", "(export const a=1;)"),
        ("var a, b; export {a, b as c, a as 'd e', b as default}",
         "var a b; (export {a b as c a as 'd e' b as default})"),
        ("export {}", "(export {})"),
        ("export {a as b} from 'x'", "(export {a as b} from 'x')"),
        ("export {a, if as b, 'c' as 'd'} from 'x' with {type: 'json'}", "(export {a if as b 'c' as 'd'} from 'x' with {type:'json'})"),
        ("export * from 'x'", "(export* from 'x')"),
        ("export * as ns from 'x'", "(export* as ns from 'x')"),
        ("export * as 'str' from 'x' with {type: 'json'}", "(export* as 'str' from 'x' with {type:'json'})"),
        ("export * as default from 'x'", "(export* as default from 'x')"),
        ("export default 1 + 2", "(export-default (+ 1 2))"),
        ("export default a = 1;", "(export-default (= a 1))"),
        ("export default (a, b)", "(export-default ^(, a b))"),
        ("export default await 1", "(export-default (await 1))"),
        ("export default async\nx", "(export-default async) expr x;"),
        ("import a from 'x'; export {a}; export {a as b}", "(import 'x' [default:a]) (export {a}) (export {a as b})"),
        ("export default 1; export {x as y} from 'z'", "(export-default 1) (export {x as y} from 'z')"),
        ("await 1; for await (x of y) ;", "expr (await 1); (for-of-await x y ;)"),
        ("export var await_ = await 1", "(export var await_=(await 1);)"),
    ]

    func testShapes() {
        for (src, want) in Self.shapes { XCTAssertEqual(shape(src), want, src.debugDescription) }
    }

    static let shapesFull: [(String, String)] = [
        ("export default function(){}", "(export-default.fn <function>)"),
        ("export default function f(){}", "(export-default.fn <function>)"),
        ("export default async function(){}", "(export-default.fn <function>)"),
        ("export default class{}", "(export-default.class <classNode>)"),
        ("export default class C{}", "(export-default.class <classNode>)"),
        ("export function f(){}", "(export <function>)"),
        ("export class C{}", "(export <classNode>)"),
        ("export var [a, b] = x, {c} = y", "(export var <arrayPattern>=x <objectPattern>=y;)"),
        ("export default (function(){})", "(export-default <function>)"),
    ]

    func testShapesFull() throws {
        guard Self.full else { throw XCTSkip("JUST_PARSE_MODULES_FULL not set") }
        for (src, want) in Self.shapesFull { XCTAssertEqual(shape(src), want, src.debugDescription) }
    }

    /// Anonymous default declarations are parsed with expression syntax; named ones as declarations (they bind).
    func testDefaultFunctionSyntax() throws {
        guard Self.full else { throw XCTSkip("JUST_PARSE_MODULES_FULL not set") }
        for (src, syntax) in [("export default function(){}", FuncSyntax.expression), ("export default function f(){}", .declaration),
                              ("export default function*(){}", .expression), ("export default async function(){}", .expression),
                              ("export default async function f(){}", .declaration)] {
            parse(src) { ast, err in
                XCTAssertNil(err?.message, src)
                guard let ast = ast else { return }
                let item = ast.items(ast.funcs[0].body)[0]
                let fnNode = ast[NodeID(ast[item].a)]
                XCTAssertEqual(ast[item].op, 1, src)
                XCTAssertEqual(ast.funcs[Int(fnNode.a)].syntax, syntax.rawValue, src)
            }
        }
    }

    // MARK: Spans, locations, errors

    func testSpans() {
        let src = "import a from 'x';\nexport var b = 1;\nexport default a;"
        parse(src) { ast, err in
            XCTAssertNil(err?.message)
            guard let ast = ast else { return }
            let items = ast.items(ast.funcs[0].body)
            XCTAssertEqual(items.map { ast.text($0) }, ["import a from 'x';", "export var b = 1;", "export default a;"])
        }
    }

    func testErrorLocations() {
        for (src, line, col, msg) in [("var a;\nexport {a, a}", 2, 12, "Cannot export a duplicate name 'a'."),
                                      ("export {zz}", 1, 9, "Exported binding 'zz' needs to refer to a top-level declared variable."),
                                      ("import {a, a} from 'x'", 1, 12, "Cannot declare an imported binding name twice: 'a'."),
                                      ("export default 1 2", 1, 18, "Unexpected number '2'. Expected a ';' following a targeted export declaration.")] {
            parse(src) { _, err in
                XCTAssertEqual(err?.message, msg, src)
                XCTAssertEqual(err?.line, line, src)
                XCTAssertEqual(err?.column, col, src)
            }
        }
    }

    /// import / export are only module top-level items; module code is strict and has top-level await.
    func testModuleContexts() {
        for (src, msg) in [("{ export var a }", "Unexpected keyword 'export'"), ("if (1) export var a", "Unexpected keyword 'export'"),
                           ("x: export var a", "Unexpected keyword 'export'"), ("await: 1", "Cannot use 'await' as a label in a module."),
                           ("var await", "Cannot use 'await' as a variable name in a module."), ("with (a) b", "'with' statements are not valid in strict mode."),
                           ("export var a; await a", ""), ("await 1; import a from 'x'", "")] {
            parse(src) { _, err in XCTAssertEqual(err?.message ?? "", msg, src) }
        }
        var o = JustCompileOptions()   // as a script, `import a from` is an error and `export` is not a statement
        o.kind = .script
        for src in ["import a from 'x'", "export var a"] {
            Array(src.utf8).withUnsafeBufferPointer { b in
                var failed = false
                do throws(JustParseError) { _ = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o) }
                catch { failed = true }
                XCTAssertTrue(failed, src)
            }
        }
    }

    // MARK: JSC texts

    func check(_ table: [(String, String)]) {
        for (src, want) in table {
            parse(src) { _, err in XCTAssertEqual(err?.message ?? "", want, src.debugDescription) }
        }
    }

    func testModuleErrorTexts() {
        check(Self.baseCases); check(Self.baseCases2)
        if Self.full { check(Self.extendedCases); check(Self.extraExtended) }
    }

    static let extraExtended: [(String, String)] = [
        ("export function(){}", "Function statements must have a name."),
        ("export function* (){}", "Unexpected token '('"),
        ("export async function(){}", "Async function statements must have a name."),
        ("export class{}", "Class statements must have a name."),
        ("export class extends B{}", "Cannot use the keyword 'extends' as a class name."),
    ]

    /// The whole table against the real JavaScriptCore (`checkModuleSyntax`, parse only).
    func testModuleTextsMatchSystemJSC() throws {
        let jsc = LexerErrorTextTests.jsc
        guard FileManager.default.isExecutableFile(atPath: jsc) else { throw XCTSkip("no system jsc") }
        var cases = Self.baseCases + Self.baseCases2
        if Self.full { cases += Self.extendedCases + Self.extraExtended }
        func lit(_ s: String) -> String { "\"" + s.utf16.map { String(format: "\\u%04x", $0) }.joined() + "\"" }
        var js = "function m(e) { var s = String(e); return /^SyntaxError: /.test(s) ? s.slice(13).replace(/:\\d+$/, '') : 'no error'; }\n"
        for (src, _) in cases {
            js += "try { checkModuleSyntax(\(lit(src))); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parsemod-jsc-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cases.js")
        try js.write(to: file, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: jsc); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, (src, want)) in cases.enumerated() {
            let got = String(lines[i]).trimmingCharacters(in: CharacterSet(charactersIn: "\"")).replacingOccurrences(of: "\\\\", with: "\\")
            XCTAssertEqual(got == "no error" ? "" : got, want, src.debugDescription)
        }
    }
}
