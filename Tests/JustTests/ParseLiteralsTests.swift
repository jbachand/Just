// ParseLiteralsTests.swift — PARSE-05: AST shapes of array / object / template literals and property definitions,
// the jsc error-text tables (ParseLiteralsCases.swift, ParseLiteralsHookCases.swift) against the real
// JavaScriptCore, and the two CoverInitializedName / `__proto__` protocols. Cases that need PARSE-06/07 hooks
// (methods, arrows, patterns) are in `hookShapes` / `hookErrorCases` and run with JUST_PARSE_HOOKS=1.

import XCTest
import Foundation
@testable import Just

final class ParseLiteralsTests: XCTestCase {
    var heap: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    static var hooksReady: Bool { ProcessInfo.processInfo.environment["JUST_PARSE_HOOKS"] == "1" }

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

    func run(_ src: String, _ m: PMode = .script) -> (String, String?) {
        if ProcessInfo.processInfo.environment["JUST_TRACE"] != nil { FileHandle.standardError.write(Data((src.debugDescription + "\n").utf8)) }
        let bytes = Array(src.utf8)
        var out = "", err: String?
        bytes.withUnsafeBufferPointer { b in
            do throws(JustParseError) {
                let ast = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: options(m))
                out = Self.dump(ast, ast.root)
            } catch { err = error.message }
        }
        return (out, err)
    }

    // MARK: S-expressions (literal kinds; everything else falls back to ParserTests.dump)

    static func dump(_ ast: JustAST, _ id: NodeID) -> String {
        if id == 0 { return "_" }
        let n = ast[id]
        func d(_ x: Int32) -> String { dump(ast, NodeID(x)) }
        func list(_ s: Int32, _ c: Int32) -> String {
            ast.items(ASTList(start: s, count: c)).map { dump(ast, $0) }.joined(separator: " ")
        }
        let p = n.flags & NF.parenthesized != 0 ? "^" : ""
        switch n.kind {
        case .program:
            let f = ast.funcs[0]
            return (f.flags & FF.strict != 0 ? "strict " : "") + list(f.body.start, f.body.count)
        case .exprStmt: return "expr \(d(n.a));"
        case .arrayLit: return p + "[" + list(n.a, n.b) + (n.flags & NF.trailingComma != 0 ? ",]" : "]")
        case .objectLit: return p + "{" + list(n.a, n.b) + "}"
        case .spread: return "(... \(d(n.a)))"
        case .property:
            let k = n.flags & NF.computed != 0 ? "[\(d(n.a))]" : d(n.a)
            switch PropKind(rawValue: n.op)! {
            case .initField: return "\(k):\(d(n.b))"
            case .shorthand: return n.c != 0 ? "\(k)=\(d(n.c))" : k
            case .method: return "(method \(k) \(d(n.b)))"
            case .getter: return "(get \(k) \(d(n.b)))"
            case .setter: return "(set \(k) \(d(n.b)))"
            }
        case .templateLit:
            let qs = ast.items(ASTList(start: n.a, count: n.b)).map { q -> String in
                let e = ast[q]
                let raw = ast.text(q)
                return (e.a < 0 ? "undefined" : "'" + ast.litString(ast.lit(Int(e.a))) + "'") + "|" + raw + (e.flags & NF.tail != 0 ? "." : "")
            }
            let es = ast.items(ASTList(start: n.c, count: n.d)).map { dump(ast, $0) }
            var s = "`" + qs[0]
            for i in 0..<es.count { s += " ${" + es[i] + "} " + qs[i + 1] }
            return p + s + "`"
        case .taggedTemplate: return p + "(tag \(d(n.a)) \(d(n.b)))"
        case .function: return "fn"
        case .newExpr: return p + "(new \(d(n.a))\(n.c > 0 ? " " : "")\(list(n.b, n.c)))"
        case .varDecl: return "\(["var", "let", "const"][Int(n.op)]) \(list(n.a, n.b));"
        case .declarator: return n.b == 0 ? d(n.a) : "\(d(n.a))=\(d(n.b))"
        case .forStmt: return "(for \(d(n.a)) \(d(n.b)) \(d(n.c)) \(d(n.d)))"
        case .empty: return ";"
        case .assign:
            let ops = ["=", "+=", "-=", "*=", "/=", "%=", "**=", "<<=", ">>=", ">>>=", "&=", "|=", "^=", "&&=", "||=", "??="]
            return p + "(\(ops[Int(n.op)]) \(d(n.a)) \(d(n.b)))"
        case .member: return p + "(. \(d(n.a)) \(d(n.b)))"
        case .index: return p + "([] \(d(n.a)) \(d(n.b)))"
        case .call: return p + "(call \(d(n.a))\(n.c > 0 ? " " : "")\(list(n.b, n.c))\(n.flags & NF.trailingComma != 0 ? ",)" : ")")"
        case .sequence: return p + "(, \(list(n.a, n.b)))"
        case .binary:
            let ops = ["+", "-", "*", "/", "%", "**", "<<", ">>", ">>>", "&", "|", "^", "==", "!=", "===", "!==",
                       "<", ">", "<=", ">=", "instanceof", "in"]
            return p + "(\(ops[Int(n.op)]) \(d(n.a)) \(d(n.b)))"
        case .identifier, .numberLit, .stringLit, .bigintLit, .nullLit, .boolLit, .thisExpr, .regexpLit: return p + ast.text(id)
        default: return ParserTests.dump(ast, id)
        }
    }

    // MARK: Shapes

    static let shapes: [(String, PMode, String)] = [
        ("[]", .script, "expr [];"),
        ("[1, 2, 3]", .script, "expr [1 2 3];"),
        ("[,]", .script, "expr [_];"),
        ("[,,]", .script, "expr [_ _];"),
        ("[a,]", .script, "expr [a,];"),
        ("[a,,]", .script, "expr [a _];"),
        ("[,a]", .script, "expr [_ a];"),
        ("[a,,b]", .script, "expr [a _ b];"),
        ("[...a]", .script, "expr [(... a)];"),
        ("[...a,]", .script, "expr [(... a),];"),
        ("[a, ...b, c]", .script, "expr [a (... b) c];"),
        ("[[1], [2, [3]]]", .script, "expr [[1] [2 [3]]];"),
        ("[a = 1, b]", .script, "expr [(= a 1) b];"),
        ("[a in b]", .script, "expr [(in a b)];"),
        ("for (var x = [a in b];;) ;", .script, "(for var x=[(in a b)]; _ _ ;)"),
        ("f([1,])", .script, "expr (call f [1,]);"),
        ("f(a,)", .script, "expr (call f a,);"),
        ("[].length", .script, "expr (. [] length);"),
        ("({})", .script, "expr ^{};"),
        ("({a})", .script, "expr ^{a};"),
        ("({a, b: 1, 'c': 2, 3: 4, [d]: 5, 6n: 7})", .script, "expr ^{a b:1 'c':2 3:4 [d]:5 6n:7};"),
        ("({a,})", .script, "expr ^{a};"),
        ("({...a, b})", .script, "expr ^{(... a) b};"),
        ("({if: 1, class: 2, true: 3, null: 4, \\u0069f: 5})", .script, "expr ^{if:1 class:2 true:3 null:4 \\u0069f:5};"),
        ("({a: 1, a: 2})", .script, "expr ^{a:1 a:2};"),
        ("({async, get, set, static, let, yield, await, of})", .script, "expr ^{async get set static let yield await of};"),
        ("({get: 1, set: 2, async: 3})", .script, "expr ^{get:1 set:2 async:3};"),
        ("({[a in b]: 1})", .script, "expr ^{[(in a b)]:1};"),
        ("for (var x = {a: b in c};;) ;", .script, "(for var x={a:(in b c)}; _ _ ;)"),
        ("({__proto__: a, ['__proto__']: b, __proto__, __proto__: c}) = 1", .script, "<error>"),
        ("({__proto__: a, ['__proto__']: b, __proto__})", .script, "expr ^{__proto__:a ['__proto__']:b __proto__};"),
        ("({a: {b: {c}}})", .script, "expr ^{a:{b:{c}}};"),
        ("({}).x", .script, "expr (. ^{} x);"),
        ("x = {a: 1}", .script, "expr (= x {a:1});"),
        ("({a = 1}) => 1", .script, "<hooks>"),
        ("({a = 1} = {})", .script, "<hooks>"),
        ("`abc`", .script, "expr `'abc'|abc.`;"),
        ("`a${1}b${c}d`", .script, "expr `'a'|a ${1} 'b'|b ${c} 'd'|d.`;"),
        ("`${a}`", .script, "expr `''| ${a} ''|.`;"),
        ("`${a}${b}`", .script, "expr `''| ${a} ''| ${b} ''|.`;"),
        ("`$`", .script, "expr `'$'|$.`;"),
        ("`${a,b}`", .script, "expr `''| ${(, a b)} ''|.`;"),
        ("`${`${1}`}`", .script, "expr `''| ${`''| ${1} ''|.`} ''|.`;"),
        ("`${{a: 1}}`", .script, "expr `''| ${{a:1}} ''|.`;"),
        ("`\\n\\u0041\\x41`", .script, "expr `'\nAA'|\\n\\u0041\\x41.`;"),
        ("`a\\\nb`", .script, "expr `'ab'|a\\\nb.`;"),
        ("`${a in b}`", .script, "expr `''| ${(in a b)} ''|.`;"),
        ("for (var x = `${a in b}`;;) ;", .script, "(for var x=`''| ${(in a b)} ''|.`; _ _ ;)"),
        ("tag`a${b}c`", .script, "expr (tag tag `'a'|a ${b} 'c'|c.`);"),
        ("tag`\\u`", .script, "expr (tag tag `undefined|\\u.`);"),
        ("tag`\\01${x}\\u{110000}`", .script, "expr (tag tag `undefined|\\01 ${x} undefined|\\u{110000}.`);"),
        ("a.b`c``d`", .script, "expr (tag (tag (. a b) `'c'|c.`) `'d'|d.`);"),
        ("`a`.length", .script, "expr (. `'a'|a.` length);"),
        ("new a`b`", .script, "expr (new (tag a `'b'|b.`));"),
        ("`\\0`", .script, "expr `'\0'|\\0.`;"),
        ("`\r\n`", .script, "expr `'\n'|\r\n.`;"),
    ]

    func testShapes() {
        for (src, m, want) in Self.shapes {
            if want == "<hooks>" && !Self.hooksReady { continue }
            let (got, err) = run(src, m)
            if want == "<error>" { XCTAssertNotNil(err, src); continue }
            if want == "<hooks>" { XCTAssertNil(err, src); continue }
            XCTAssertNil(err, "\(src.debugDescription): \(err ?? "")")
            XCTAssertEqual(got, want, src.debugDescription)
        }
    }

    func testSpans() {
        let src = "x = [1, {a}, `t${y}u`]"
        Array(src.utf8).withUnsafeBufferPointer { b in
            let ast = try! JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)))
            let stmt = ast.items(ast.funcs[0].body)[0]
            let arr = NodeID(ast[NodeID(ast[stmt].a)].b)
            XCTAssertEqual(ast.text(arr), "[1, {a}, `t${y}u`]")
            let l = ast.items(ASTList(start: ast[arr].a, count: ast[arr].b))
            XCTAssertEqual(ast.text(l[1]), "{a}")
            XCTAssertEqual(ast.text(l[2]), "`t${y}u`")
            let q = ast.items(ASTList(start: ast[l[2]].a, count: ast[l[2]].b))
            XCTAssertEqual(ast.text(q[0]), "t")
            XCTAssertEqual(ast.text(q[1]), "u")
        }
    }

    /// NF.trailingComma and NF.optional are separate bits: `f?.(a,)` carries both.
    func testTrailingCommaAndOptionalAreDistinct() {
        XCTAssertNotEqual(NF.trailingComma, NF.optional)
        Array("f?.(a,)".utf8).withUnsafeBufferPointer { b in
            let ast = try! JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)))
            let stmt = ast.items(ast.funcs[0].body)[0]
            let chain = NodeID(ast[stmt].a)
            XCTAssertEqual(ast[chain].kind, .optionalChain)
            let call = ast[NodeID(ast[chain].a)]
            XCTAssertEqual(call.kind, .call)
            XCTAssertTrue(call.flags & NF.optional != 0 && call.flags & NF.trailingComma != 0)
        }
        Array("f(a)".utf8).withUnsafeBufferPointer { b in
            let ast = try! JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)))
            let call = ast[NodeID(ast[ast.items(ast.funcs[0].body)[0]].a)]
            XCTAssertEqual(call.flags & (NF.optional | NF.trailingComma), 0)
        }
    }

    func testErrorTexts() {
        for (src, m, want) in Self.errorCases { XCTAssertEqual(run(src, m).1 ?? "", want, "\(m) \(src.debugDescription)") }
        guard Self.hooksReady else { return }
        for (src, m, want) in Self.hookErrorCases { XCTAssertEqual(run(src, m).1 ?? "", want, "\(m) \(src.debugDescription)") }
    }

    /// Both tables against the real JavaScriptCore (parse only: nothing is run).
    func testTextsMatchSystemJSC() throws {
        let jsc = LexerErrorTextTests.jsc
        guard FileManager.default.isExecutableFile(atPath: jsc) else { throw XCTSkip("no system jsc") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parse05-jsc-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let all = Self.errorCases + Self.hookErrorCases
        var js = "function m(e) { var s = String(e); return /^SyntaxError: /.test(s) ? s.slice(13).replace(/:\\d+$/, '') : 'no error'; }\n"
        for (i, (src, mode, _)) in all.enumerated() {
            let f = dir.appendingPathComponent("c\(i).js")
            try ((mode == .strict ? "'use strict'; " : "") + src).write(to: f, atomically: true, encoding: .utf8)
            js += "try { checkSyntax(\"\(f.path)\"); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
        }
        let file = dir.appendingPathComponent("cases.js")
        try js.write(to: file, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: jsc); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let lines = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, all.count)
        for (i, (src, mode, want)) in all.enumerated() where i < lines.count {
            let got = (try? JSONDecoder().decode(String.self, from: Data(lines[i].utf8))) ?? lines[i]
            XCTAssertEqual(got, want.isEmpty ? "no error" : want, "jsc on \(mode) \(src.debugDescription)")
        }
    }
}
