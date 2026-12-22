import XCTest
@testable import Just

/// PARSE-07: binding patterns, assignment patterns, assignment-target rules. Texts are compared with the real
/// JavaScriptCore (`/System/.../jsc`, parse only); AST shapes are pinned.
final class ParsePatternTests: XCTestCase {
    var heap: UnsafeMutablePointer<JustHeap>!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    /// (S-expression of the program body, error message).
    func run(_ src: String, strict: Bool = false) -> (String, String?) {
        let bytes = Array(src.utf8)
        var out = "", err: String?
        bytes.withUnsafeBufferPointer { b in
            var o = JustCompileOptions()
            o.strict = strict
            do throws(JustParseError) {
                let ast = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o)
                out = Self.dump(ast, ast.root)
            } catch { err = error.message }
        }
        return (out, err)
    }

    /// PARSE-05 (array / object literals) may not have landed in this tree: its stub traps.
    static var literalsLanded: Bool {
        let f = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Just/Parser/ParseLiterals.swift")
        guard let s = try? String(contentsOf: f, encoding: .utf8) else { return true }
        return !s.contains("fatalError(\"PARSE-05")
    }

    // MARK: AST shapes

    /// S-expressions of the node kinds the pattern tests build.
    static func dump(_ ast: JustAST, _ id: NodeID) -> String {
        if id == 0 { return "_" }
        let n = ast[id]
        func d(_ x: Int32) -> String { dump(ast, NodeID(x)) }
        func list(_ s: Int32, _ c: Int32) -> String { ast.items(ASTList(start: s, count: c)).map { dump(ast, $0) }.joined(separator: " ") }
        switch n.kind {
        case .program: return "(program " + list(ast.funcs[0].body.start, ast.funcs[0].body.count) + ")"
        case .identifier, .numberLit, .stringLit, .bigintLit: return ast.text(id)
        case .member: return "(. \(d(n.a)) \(d(n.b)))"
        case .assign: return "(\(n.op == 0 ? "=" : "op=") \(d(n.a)) \(d(n.b)))"
        case .exprStmt: return "(expr \(d(n.a)))"
        case .arrayPattern: return "(array \(list(n.a, n.b)))"
        case .objectPattern: return "(object \(list(n.a, n.b)))"
        case .patternProp:
            return "(prop\(n.flags & NF.computed != 0 ? ":computed" : "")\(n.flags & NF.shorthand != 0 ? ":short" : "") \(d(n.a)) \(d(n.b)))"
        case .assignPattern: return "(default \(d(n.a)) \(d(n.b)))"
        case .rest: return "(rest \(d(n.a)))"
        case .varDecl: return "(\(["var", "let", "const"][Int(n.op)]) \(list(n.a, n.b)))"
        case .declarator: return "(= \(d(n.a)) \(d(n.b)))"
        case .forOf: return "(for-of \(d(n.a)) \(d(n.b)) \(d(n.c)))"
        case .empty: return "(empty)"
        case .block: return "(block \(list(n.a, n.b)))"
        case .tryStmt: return "(try \(d(n.a)) \(d(n.b)))"
        case .catchClause: return "(catch \(d(n.a)) \(d(n.b)))"
        default: return "<\(n.kind)>"
        }
    }

    static let bindingShapes: [(String, String)] = [
        ("var [a, , b = 1, ...c] = x", "(var (= (array a _ (default b 1) (rest c)) x))"),
        ("let {a, b: c, [k]: d = 2, 's': e, 7: f, ...g} = x",
         "(let (= (object (prop:short a a) (prop b c) (prop:computed k (default d 2)) (prop 's' e) (prop 7 f) (rest g)) x))"),
        ("const {a = 1, b: {c}, d: [e]} = x",
         "(const (= (object (prop:short a (default a 1)) (prop b (object (prop:short c c))) (prop d (array e))) x))"),
        ("try {} catch ({a, b}) {}", "(try (block ) (catch (object (prop:short a a) (prop:short b b)) (block )))"),
    ]

    static let assignShapes: [(String, String)] = [
        ("[a, , b = 1, ...c.d] = x", "(expr (= (array a _ (default b 1) (rest (. c d))) x))"),
        ("({a, b: c, [k]: d = 2, e = 3, ...f.g} = x)",
         "(expr (= (object (prop:short a a) (prop b c) (prop:computed k (default d 2)) (prop:short e (default e 3)) (rest (. f g))) x))"),
        ("[[a], {b}] = x", "(expr (= (array (array a) (object (prop:short b b))) x))"),
        ("[(a), (b.c)] = x", "(expr (= (array a (. b c)) x))"),
        ("for ({a = 1} of x);", "(for-of (object (prop:short a (default a 1))) x (empty))"),
    ]

    func testBindingShapes() {
        for (src, want) in Self.bindingShapes {
            let (out, err) = run(src)
            XCTAssertNil(err, src)
            XCTAssertEqual(out, "(program " + want + ")", src)
        }
    }

    func testAssignShapes() throws {
        try XCTSkipUnless(Self.literalsLanded, "PARSE-05 not merged")
        for (src, want) in Self.assignShapes {
            let (out, err) = run(src)
            XCTAssertNil(err, src)
            XCTAssertEqual(out, "(program " + want + ")", src)
        }
    }

    // MARK: JSC

    static let jsc = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"

    /// jsc's SyntaxError message for each source (nil = parses), script goal, optionally strict.
    func jscMessages(_ sources: [String], strict: Bool) throws -> [String?] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pat-jsc-\(getpid())-\(strict)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var js = "function m(e) { var s = String(e); return /^SyntaxError: /.test(s) ? s.slice(13).replace(/:\\d+$/, '') : 'ERR ' + s; }\n"
        for (i, s) in sources.enumerated() {
            let f = dir.appendingPathComponent("c\(i).js")
            try ((strict ? "'use strict'; " : "") + s).write(to: f, atomically: true, encoding: .utf8)
            js += "try { checkSyntax(\"\(f.path)\"); print('null') } catch (e) { print(JSON.stringify(m(e))) }\n"
        }
        let file = dir.appendingPathComponent("cases.js")
        try js.write(to: file, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: Self.jsc); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let lines = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, sources.count)
        return lines.map { $0 == "null" ? nil : (try? JSONDecoder().decode(String.self, from: Data($0.utf8))) ?? $0 }
    }

    func compare(_ sources: [String], strict: Bool) throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: Self.jsc), "no system jsc")
        let want = try jscMessages(sources, strict: strict)
        var bad: [String] = []
        for (i, s) in sources.enumerated() where i < want.count && !ParsePatternForeign.sources.contains(s) {
            let (_, got) = run((strict ? "'use strict'; " : "") + s)
            if got != want[i] { bad.append("\(strict ? "strict" : "sloppy") \(s.debugDescription)\n   jsc : \(want[i] ?? "ok")\n   just: \(got ?? "ok")") }
        }
        XCTAssertTrue(bad.isEmpty, "\(bad.count) of \(sources.count) differ from jsc:\n" + bad.joined(separator: "\n"))
    }

    var allSources: [String] { ParsePatternCasesA.sources + ParsePatternCasesB.sources + ParsePatternCasesC.sources }

    func testBindingTextsMatchJSC() throws {
        try XCTSkipUnless(Self.literalsLanded, "PARSE-05 not merged (defaults may be literals)")
        let src = allSources.filter { $0.hasPrefix("var ") || $0.hasPrefix("let ") || $0.hasPrefix("const ") || $0.hasPrefix("try ") }
        try compare(src, strict: false)
        try compare(src, strict: true)
    }

    func testAssignmentTextsMatchJSC() throws {
        try XCTSkipUnless(Self.literalsLanded, "PARSE-05 not merged")
        let src = allSources.filter { !($0.hasPrefix("var ") || $0.hasPrefix("let ") || $0.hasPrefix("const ") || $0.hasPrefix("try ")) }
        try compare(src, strict: false)
        try compare(src, strict: true)
    }
}
