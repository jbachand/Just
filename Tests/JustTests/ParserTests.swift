// ParserTests.swift — PARSE-03/04: JustParser statements + expressions. AST shapes (S-expressions), every error
// text against JavaScriptCore (captured with the system jsc; `testTextsMatchSystemJSC` re-runs jsc on the whole
// table when the binary exists), and the corpus gate (`JUST_PARSE_CORPUS=f1:f2`, node counts + MB/s).
// Only constructs of PARSE-03/04 appear here: functions, classes, array/object/template literals and patterns
// are other packages' hooks (stubs until they land).

import XCTest
import Foundation
@testable import Just

/// How a case is compiled (jsc: script, "'use strict'; " + script, or `Function(src)`).
enum PMode { case script, strict, function, module }

final class ParserTests: XCTestCase {
    var heap: JustHeapPtr!
    var atoms: JustParserAtoms!

    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
        atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
    }
    override func tearDown() { atoms = nil; justHeapDestroy(heap) }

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

    /// Parse (a fresh `JustParserAtoms` per source: its cache is keyed by source offsets); returns (S-expression of the program body, error message).
    func run(_ src: String, _ m: PMode = .script) -> (String, String?) {
        let bytes = Array(src.utf8)
        var out = ""
        var err: String?
        bytes.withUnsafeBufferPointer { b in
            do throws(JustParseError) {
                let ast = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: options(m))
                out = ParserTests.dump(ast, ast.root)
            } catch { err = error.message }
        }
        return (out, err)
    }

    // MARK: S-expressions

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
        case .identifier, .numberLit, .stringLit, .bigintLit, .privateName, .regexpLit: return p + ast.text(id)
        case .nullLit, .boolLit, .thisExpr: return p + ast.text(id)
        case .superExpr: return "super"
        case .newTarget: return p + "new.target"
        case .importMeta: return p + "import.meta"
        case .member: return p + "(.\(n.flags & NF.optional != 0 ? "?" : "") \(d(n.a)) \(d(n.b)))"
        case .index: return p + "([]\(n.flags & NF.optional != 0 ? "?" : "") \(d(n.a)) \(d(n.b)))"
        case .call: return p + "(call\(n.flags & NF.optional != 0 ? "?" : "") \(d(n.a))\(n.c > 0 ? " " : "")\(list(n.b, n.c)))"
        case .newExpr: return p + "(new \(d(n.a))\(n.flags & NF.hasArgs != 0 ? " args" : "")\(n.c > 0 ? " " : "")\(list(n.b, n.c)))"
        case .superCall: return p + "(super()\(n.c > 0 ? " " : "")\(list(n.b, n.c)))"
        case .importCall: return p + "(import \(d(n.a))\(n.b != 0 ? " " + d(n.b) : ""))"
        case .optionalChain: return p + "(?chain \(d(n.a)))"
        case .taggedTemplate: return p + "(tag \(d(n.a)))"
        case .unary: return p + "(\(["-", "+", "!", "~", "typeof", "void", "delete"][Int(n.op)]) \(d(n.a)))"
        case .update: return p + "(\(["++x", "--x", "x++", "x--"][Int(n.op)]) \(d(n.a)))"
        case .binary:
            let ops = ["+", "-", "*", "/", "%", "**", "<<", ">>", ">>>", "&", "|", "^", "==", "!=", "===", "!==",
                       "<", ">", "<=", ">=", "instanceof", "in"]
            return p + "(\(ops[Int(n.op)]) \(d(n.a)) \(d(n.b)))"
        case .logical: return p + "(\(["&&", "||", "??"][Int(n.op)]) \(d(n.a)) \(d(n.b)))"
        case .conditional: return p + "(? \(d(n.a)) \(d(n.b)) \(d(n.c)))"
        case .assign:
            let ops = ["=", "+=", "-=", "*=", "/=", "%=", "**=", "<<=", ">>=", ">>>=", "&=", "|=", "^=", "&&=", "||=", "??="]
            return p + "(\(ops[Int(n.op)]) \(d(n.a)) \(d(n.b)))"
        case .sequence: return p + "(, \(list(n.a, n.b)))"
        case .spread: return "(... \(d(n.a)))"
        case .yieldExpr: return p + "(yield\(n.flags & NF.delegate != 0 ? "*" : "") \(d(n.a)))"
        case .awaitExpr: return p + "(await \(d(n.a)))"
        case .exprStmt: return "\(n.flags & NF.directive != 0 ? "directive" : "expr") \(d(n.a));"
        case .varDecl: return "\(["var", "let", "const", "using", "await using"][Int(n.op)]) \(list(n.a, n.b));"
        case .declarator: return n.b == 0 ? d(n.a) : "\(d(n.a))=\(d(n.b))"
        case .block: return "{ \(list(n.a, n.b)) }"
        case .empty: return ";"
        case .debugger: return "debugger;"
        case .ifStmt: return "(if \(d(n.a)) \(d(n.b))\(n.c != 0 ? " else " + d(n.c) : ""))"
        case .forStmt: return "(for \(d(n.a)) \(d(n.b)) \(d(n.c)) \(d(n.d)))"
        case .forIn: return "(for-in \(d(n.a)) \(d(n.b)) \(d(n.c)))"
        case .forOf: return "(for-of\(n.flags & NF.await != 0 ? "-await" : "") \(d(n.a)) \(d(n.b)) \(d(n.c)))"
        case .whileStmt: return "(while \(d(n.a)) \(d(n.b)))"
        case .doWhile: return "(do \(d(n.a)) \(d(n.b)))"
        case .returnStmt: return "(return \(d(n.a)))"
        case .throwStmt: return "(throw \(d(n.a)))"
        case .breakStmt: return n.a == 0 ? "break;" : "(break label)"
        case .continueStmt: return n.a == 0 ? "continue;" : "(continue label)"
        case .labeled: return "(label \(d(n.b)))"
        case .switchStmt: return "(switch \(d(n.a)) \(list(n.b, n.c)))"
        case .switchCase: return "(\(n.a == 0 ? "default" : "case " + d(n.a)): \(list(n.b, n.c)))"
        case .tryStmt: return "(try \(d(n.a)) \(d(n.b)) \(d(n.c)))"
        case .catchClause: return "(catch \(d(n.a)) \(d(n.b)))"
        case .withStmt: return "(with \(d(n.a)) \(d(n.b)))"
        default: return "<\(n.kind)>"
        }
    }

    // MARK: Shapes

    static let shapes: [(String, PMode, String)] = [
        ("a + b * c", .script, "expr (+ a (* b c));"),
        ("a * b + c", .script, "expr (+ (* a b) c);"),
        ("a - b - c", .script, "expr (- (- a b) c);"),
        ("a ** b ** c", .script, "expr (** a (** b c));"),
        ("(-a) ** b", .script, "expr (** ^(- a) b);"),
        ("a ** -b", .script, "expr (** a (- b));"),
        ("++a ** 2", .script, "expr (** (++x a) 2);"),
        ("a = b = c", .script, "expr (= a (= b c));"),
        ("a += b ? c : d", .script, "expr (+= a (? b c d));"),
        ("a ? b : c ? d : e", .script, "expr (? a b (? c d e));"),
        ("a || b && c", .script, "expr (|| a (&& b c));"),
        ("a ?? b ?? c", .script, "expr (?? (?? a b) c);"),
        ("(a || b) ?? c", .script, "expr (?? ^(|| a b) c);"),
        ("a in b instanceof c", .script, "expr (instanceof (in a b) c);"),
        ("a < b == c", .script, "expr (== (< a b) c);"),
        ("a | b ^ c & d", .script, "expr (| a (^ b (& c d)));"),
        ("a << b + c", .script, "expr (<< a (+ b c));"),
        ("a, b, c", .script, "expr (, a b c);"),
        ("!typeof void -a", .script, "expr (! (typeof (void (- a))));"),
        ("delete a.b", .script, "expr (delete (. a b));"),
        // A keyword ended by a non-ASCII non-IdentifierPart (NBSP, LS, U+3000) is still the keyword.
        ("x = delete\u{A0}0", .script, "expr (= x (delete 0));"),
        ("x = delete\u{2028}0", .script, "expr (= x (delete 0));"),
        ("x = typeof\u{3000}a", .script, "expr (= x (typeof a));"),
        ("x = a\u{A0}in\u{A0}b", .script, "expr (= x (in a b));"),
        ("a++ + ++b", .script, "expr (+ (x++ a) (++x b));"),
        ("a\n++b", .script, "expr a; expr (++x b);"),
        ("a.b.c", .script, "expr (. (. a b) c);"),
        ("a.if.class", .script, "expr (. (. a if) class);"),
        ("a[b][c]", .script, "expr ([] ([] a b) c);"),
        ("a.b(c, d)(e)", .script, "expr (call (call (. a b) c d) e);"),
        ("f(...a, b,)", .script, "expr (call f (... a) b);"),
        ("new a", .script, "expr (new a);"),
        ("new a()", .script, "expr (new a args);"),
        ("new a.b(c)", .script, "expr (new (. a b) args c);"),
        ("new a()()", .script, "expr (call (new a args));"),
        ("new new a()()", .script, "expr (new (new a args) args);"),
        ("new (a.b)()", .script, "expr (new ^(. a b) args);"),
        ("new a.b().c", .script, "expr (. (new (. a b) args) c);"),
        ("a?.b", .script, "expr (?chain (.? a b));"),
        ("a?.b.c(d)", .script, "expr (?chain (call (. (.? a b) c) d));"),
        ("a?.[0]?.(1)", .script, "expr (?chain (call? ([]? a 0) 1));"),
        ("(a?.b).c", .script, "expr (. ^(?chain (.? a b)) c);"),
        ("x = /a+/g.test(b)", .script, "expr (= x (call (. /a+/g test) b));"),
        ("a / b / c", .script, "expr (/ (/ a b) c);"),
        ("(a)", .script, "expr ^a;"),
        ("((a, b))", .script, "expr ^(, a b);"),
        ("(a) = 1", .script, "expr (= ^a 1);"),
        ("a.b = c.d", .script, "expr (= (. a b) (. c d));"),
        ("a &&= b", .script, "expr (&&= a b);"),
        ("a ??= b", .script, "expr (??= a b);"),
        ("x = 1, y = 2", .script, "expr (, (= x 1) (= y 2));"),
        ("import(a)", .script, "expr (import a);"),
        ("import(a, b,)", .script, "expr (import a b);"),
        ("import.meta.url", .module, "strict expr (. import.meta url);"),
        ("await x", .module, "strict expr (await x);"),
        ("new.target", .function, "expr new.target;"),
        ("a = b in c", .script, "expr (= a (in b c));"),
        ("let = 1", .script, "expr (= let 1);"),
        ("yield + 1", .script, "expr (+ yield 1);"),
        ("await(1)", .script, "expr (call await 1);"),
        ("async(x)", .script, "expr (call async x);"),
        ("async\n(x)", .script, "expr (call async x);"),
        ("var a, b = 1; let c = 2; const d = 3", .script, "var a b=1; let c=2; const d=3;"),
        ("let\nx = 1", .script, "let x=1;"),
        ("let; let.x; let(1)", .script, "expr let; expr (. let x); expr (call let 1);"),
        ("if (1) let\nx", .script, "(if 1 expr let;) expr x;"),
        ("if (a) b; else c", .script, "(if a expr b; else expr c;)"),
        ("if (a) b\nelse c", .script, "(if a expr b; else expr c;)"),
        ("while (a) b", .script, "(while a expr b;)"),
        ("do a; while (b) c", .script, "(do expr a; b) expr c;"),
        ("do ; while (0) 1", .script, "(do ; 0) expr 1;"),
        ("for (;;) ;", .script, "(for _ _ _ ;)"),
        ("for (var i = 0, n = 1; i < n; i++) x", .script, "(for var i=0 n=1; (< i n) (x++ i) expr x;)"),
        ("for (let i in o) ;", .script, "(for-in let i; o ;)"),
        ("for (const x of a, b) ;", .script, "<error>"),
        ("for (const x of y) ;", .script, "(for-of const x; y ;)"),
        ("for (x.y in o) ;", .script, "(for-in (. x y) o ;)"),
        ("for (var x = 1 in o) ;", .script, "(for-in var x=1; o ;)"),
        ("for (a in b in c) ;", .script, "(for-in a (in b c) ;)"),
        ("for (x = (a in b);;) ;", .script, "(for (= x ^(in a b)) _ _ ;)"),
        ("for (let of of x) ;", .script, "(for-of let of; x ;)"),
        ("for ((async) of x) ;", .script, "(for-of ^async x ;)"),
        ("for await (x of y) ;", .module, "strict (for-of-await x y ;)"),
        ("switch (a) { case 1: b; case 2: default: c }", .script, "(switch a (case 1: expr b;) (case 2: ) (default: expr c;))"),
        ("try { a } catch (e) { b } finally { c }", .script, "(try { expr a; } (catch e { expr b; }) { expr c; })"),
        ("try {} catch {}", .script, "(try {  } (catch _ {  }) _)"),
        ("L: while (1) { break L; continue L }", .script, "(label (while 1 { (break label) (continue label) }))"),
        ("a: b: while (1) continue a", .script, "(label (label (while 1 (continue label))))"),
        ("L: { break L }", .script, "(label { (break label) })"),
        ("yield: 1", .script, "(label expr 1;)"),
        ("x: if (1) ;", .script, "(label (if 1 ;))"),
        ("while (1) { break\nx }", .script, "(while 1 { break; expr x; })"),
        ("return\n1", .function, "(return _) expr 1;"),
        ("return a, b", .function, "(return (, a b))"),
        ("throw a", .script, "(throw a)"),
        ("with (a) b", .script, "(with a expr b;)"),
        ("debugger", .script, "debugger;"),
        ("{ a; { b } }", .script, "{ expr a; { expr b; } }"),
        (";;", .script, "; ;"),
        ("'use strict'; a", .script, "strict directive 'use strict'; expr a;"),
        ("'a'; \"use strict\"\n b", .script, "strict directive 'a'; directive \"use strict\"; expr b;"),
        ("('use strict'); with (a) b", .script, "expr ^'use strict'; (with a expr b;)"),
        ("'use\\x20strict'; with (a) b", .script, "directive 'use\\x20strict'; (with a expr b;)"),
        ("x = 1n + 0x10 + 1e3", .script, "expr (= x (+ (+ 1n 0x10) 1e3));"),
        ("a\n/b/g", .script, "expr (/ (/ a b) g);"),
        ("x\n/b/g", .script, "expr (/ (/ x b) g);"),
        ("/=/", .script, "expr /=/;"),
        ("a = 1 ? /b/ : /c/", .script, "expr (= a (? 1 /b/ /c/));"),
    ]

    func testShapes() {
        for (src, m, want) in Self.shapes {
            let (got, err) = run(src, m)
            if want == "<error>" { XCTAssertNotNil(err, src); continue }
            XCTAssertNil(err, "\(src.debugDescription): \(err ?? "")")
            XCTAssertEqual(got, want, src.debugDescription)
        }
    }

    func testSpansAndPrevEnd() {
        let src = "  foo.bar(1 , 2) ;"
        let bytes = Array(src.utf8)
        bytes.withUnsafeBufferPointer { b in
            let ast = try! JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)))
            let stmt = ast.items(ast.funcs[0].body)[0]
            XCTAssertEqual(ast.text(stmt), "foo.bar(1 , 2) ;")
            XCTAssertEqual(ast.text(NodeID(ast[stmt].a)), "foo.bar(1 , 2)")
        }
    }
}

extension ParserTests {
    /// Dev probe: `JUST_PARSE_PROBE=file` (one snippet per line, `\n` escapes) prints Just's verdict per line in the
    /// probe.sh format, to diff against jsc.
    func testProbeFile() throws {
        guard let path = ProcessInfo.processInfo.environment["JUST_PARSE_PROBE"] else { throw XCTSkip("JUST_PARSE_PROBE not set") }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var out = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) where !line.isEmpty {
            let src = String(line).replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\\", with: "\\")
            var m: PMode = .script
            var s = src
            if s.hasPrefix("@f ") { m = .function; s = String(s.dropFirst(3)) }
            if s.hasPrefix("@m ") { m = .module; s = String(s.dropFirst(3)) }
            let (_, err) = run(s, m)
            out += "\(line)\t=> \(err.map { "SyntaxError: " + $0 } ?? "OK")\n"
        }
        try out.write(toFile: path + ".just", atomically: true, encoding: .utf8)
    }
}

/// (source, mode, JSC's SyntaxError message; "" = parses). Captured from the system jsc (`checkSyntax` /
/// `checkModuleSyntax` / `Function`), re-verified by `testTextsMatchSystemJSC`.
extension ParserTests {
    static let errorCases: [(String, PMode, String)] = [
        ("a b", .script, "Unexpected identifier 'b'"),
        ("var a = 1 2", .script, "Unexpected number '2'. Expected ';' after variable declaration."),
        ("if (a b) {}", .script, "Unexpected identifier 'b'. Expected ')' to end an 'if' condition."),
        ("if a", .script, "Unexpected identifier 'a'. Expected '(' to start an 'if' condition."),
        ("while (a b) {}", .script, "Unexpected identifier 'b'. Expected ')' to end a while loop condition."),
        ("while a", .script, "Unexpected identifier 'a'. Expected '(' to start a while loop condition."),
        ("do x; while (a b)", .script, "Unexpected identifier 'b'. Expected ')' to end a do-while loop condition."),
        ("do x while a", .script, "Unexpected keyword 'while'"),
        ("do x; foo", .script, "Unexpected identifier 'foo'. Expected 'while' to end a do-while loop."),
        ("for (a b) {}", .script, "Unexpected identifier 'b'. Expected either 'in' or 'of' in enumeration syntax."),
        ("for (var i = 0; i < 1 b;) {}", .script, "Unexpected identifier 'b'. Expected a ';' after the for loop condition expression."),
        ("for (var i = 0; i < 1; i b) {}", .script, "Unexpected identifier 'b'. Expected ')' to end a for-loop header."),
        ("for (var x of y z) {}", .script, "Unexpected identifier 'z'. Expected ')' to end a for-of header."),
        ("for (var x in y z) {}", .script, "Unexpected identifier 'z'. Expected ')' to end a for-in header."),
        ("for (var x, y of z) {}", .script, "Unexpected identifier 'of'. can only declare a single variable in an enumeration."),
        ("for (var x = 1 of z) {}", .script, "Cannot assign to the loop variable inside a for-of loop header."),
        ("for (let x = 1 in z) {}", .script, "Cannot assign to the loop variable inside a for-in loop header."),
        ("for (var x = 1 in z) {}", .script, ""),
        ("\"use strict\"; for (var x = 1 in z) {}", .script, "Cannot assign to the loop variable inside a for-in loop header."),
        ("for (const x;;) {}", .script, "Unexpected token ';'. const variables in for loops must have initializers."),
        ("for (1 of z) {}", .script, "Left side of assignment is not a reference."),
        ("for (1 in z) {}", .script, "Left side of assignment is not a reference."),
        ("for (a + b in z) {}", .script, "Unexpected keyword 'in'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (let of x) {}", .script, "Unexpected identifier 'x'. Expected either 'in' or 'of' in enumeration syntax."),
        ("for (async of x) {}", .script, "Unexpected identifier 'of'"),
        ("for await (x of y) {}", .script, "for-await-of can only be used in an async function or async generator."),
        ("switch (a) { case 1 }", .script, "Unexpected token '}'. Expected a ':' after switch clause expression."),
        ("switch (a) { case 1: default: default: }", .script, "Unexpected keyword 'default'. Expected '}' to end a body of a 'switch'."),
        ("switch (a) { foo }", .script, "Unexpected identifier 'foo'. Expected '}' to end a body of a 'switch'."),
        ("switch a {}", .script, "Unexpected identifier 'a'. Expected '(' to start a subject of a 'switch'."),
        ("switch (a) ", .script, "Unexpected end of script"),
        ("try {}", .script, "Unexpected end of script"),
        ("try {} catch {} catch {}", .script, "Unexpected keyword 'catch'"),
        ("try {} catch (e {}", .script, "Unexpected token '{'. Expected ')' to end a 'catch' target."),
        ("try {} catch (e) ", .script, "Unexpected end of script"),
        ("try {} finally ", .script, "Unexpected end of script"),
        ("return", .script, "Return statements are only valid inside functions."),
        ("throw", .script, "Cannot have a newline after 'throw'."),
        ("throw\n1", .script, "Cannot have a newline after 'throw'."),
        ("break", .script, "'break' is only valid inside a switch or loop statement."),
        ("continue", .script, "'continue' is only valid inside a loop statement."),
        ("x: break y", .script, "Cannot use the undeclared label 'y'."),
        ("x: continue x", .script, "Cannot continue to the label 'x' as it is not targeting a loop."),
        ("while(1) { x: continue x }", .script, "Cannot continue to the label 'x' as it is not targeting a loop."),
        ("x: x: ;", .script, "Unexpected token ';'. Attempted to redeclare the label 'x'."),
        ("with (a) b", .script, ""),
        ("\"use strict\"; with (a) b", .script, "'with' statements are not valid in strict mode."),
        ("debugger 1", .script, "Unexpected number '1'. Debugger keyword must be followed by a ';'."),
        ("var", .script, "Unexpected end of script"),
        ("var 1", .script, "Unexpected number '1'. Expected a parameter pattern or a ')' in parameter list."),
        ("var a,", .script, "Unexpected end of script"),
        ("let a,", .script, "Unexpected end of script"),
        ("const a", .script, "Unexpected end of script"),
        ("const a = 1, b", .script, "Unexpected end of script"),
        ("let let = 1", .script, "Unexpected keyword 'let'. Cannot use 'let' as an identifier name for a LexicalDeclaration."),
        ("var a = ", .script, "Unexpected end of script"),
        ("if (a) let x = 1", .script, "Unexpected identifier 'x'"),
        ("if (a) const x = 1", .script, "Unexpected keyword 'const'"),
        ("if (a) class C {}", .script, "Unexpected keyword 'class'. 'class' declaration is not directly within a block statement."),
        ("while (a) function f(){}", .script, "Unexpected keyword 'function'. Function declarations are only allowed inside block statements or at the top level of a program."),
        ("\"use strict\"; if (a) function f(){}", .script, "Function declarations are only allowed inside blocks or switch statements in strict mode."),
        ("\"use strict\"; x: function f(){}", .script, "Function declarations are only allowed inside blocks or switch statements in strict mode."),
        ("while(1) x: function f(){}", .script, "Unexpected keyword 'function'. Function declarations are only allowed inside block statements or at the top level of a program."),
        ("if (a) let [x] = 1", .script, "Unexpected token '['. Cannot use lexical declaration in single-statement context."),
        ("let \n x = 1", .script, ""),
        ("{ ", .script, "Unexpected end of script"),
        ("}", .script, "Parser error"),
        (")", .script, "Unexpected token ')'"),
        ("var class = 1", .script, "Cannot use the keyword 'class' as a variable name."),
        ("var enum = 1", .script, "Cannot use the reserved word 'enum' as a variable name."),
        ("\"use strict\"; var implements = 1", .script, "Cannot use the reserved word 'implements' as a variable name in strict mode."),
        ("\"use strict\"; var let = 1", .script, "Cannot use 'let' as a variable name in strict mode."),
        ("\"use strict\"; var yield = 1", .script, "Cannot use 'yield' as a variable name in strict mode."),
        ("\"use strict\"; var static = 1", .script, "Cannot use the reserved word 'static' as a variable name in strict mode."),
        ("\"use strict\"; var eval = 1", .script, "Cannot declare a variable named eval in strict mode."),
        ("\"use strict\"; var arguments = 1", .script, "Cannot declare a variable named arguments in strict mode."),
        ("\"use strict\"; let eval = 1", .script, "Cannot declare a variable named eval in strict mode."),
        ("\"use strict\"; try {} catch (eval) {}", .script, "Cannot declare a catch variable named 'eval' in strict mode."),
        ("\"use strict\"; eval = 1", .script, "Cannot modify 'eval' in strict mode."),
        ("\"use strict\"; arguments++", .script, "Cannot modify 'arguments' in strict mode."),
        ("\"use strict\"; ++eval", .script, "Cannot modify 'eval' in strict mode."),
        ("\"use strict\"; implements", .script, "Unexpected use of reserved word 'implements' in strict mode"),
        ("\"use strict\"; yield", .script, "Unexpected keyword 'yield'. Cannot use yield expression out of generator."),
        ("\"use strict\"; let", .script, "Unexpected end of script"),
        ("var yield = 1; yield", .script, ""),
        ("var await = 1; await", .script, ""),
        ("let await = 1", .script, ""),
        ("try {} catch (class) {}", .script, "Cannot use the keyword 'class' as a catch parameter name."),
        ("x: x", .script, ""),
        ("\"use strict\"; yield: x", .script, "Cannot use 'yield' as a label in strict mode."),
        ("var x", .script, ""),
        ("var x = var", .script, "Unexpected keyword 'var'"),
        ("var var = 1", .script, "Cannot use the keyword 'var' as a variable name."),
        ("let = 1", .script, ""),
        ("\"use strict\"; let = 1", .script, "Unexpected token '='. Expected a parameter pattern or a ')' in parameter list."),
        ("1 = 2", .script, "Left side of assignment is not a reference."),
        ("a + b = 2", .script, "Left hand side of operator '=' must be a reference."),
        ("f() = 1", .script, ""),
        ("f() += 1", .script, ""),
        ("++f()", .script, ""),
        ("f()++", .script, ""),
        ("++1", .script, "Prefix ++ operator applied to value that is not a reference."),
        ("1++", .script, "Postfix ++ operator applied to value that is not a reference."),
        ("a\n++b", .script, ""),
        ("(a) = 1", .script, ""),
        ("(a.b) = 1", .script, ""),
        ("((a)) = 1", .script, ""),
        ("a?.b = 1", .script, "Left side of assignment is not a reference."),
        ("a?.b++", .script, "Postfix ++ operator applied to value that is not a reference."),
        ("new a?.b", .script, "Cannot call constructor in an optional chain."),
        ("a?.`x`", .script, "Cannot use tagged templates in an optional chain."),
        ("a?.b`x`", .script, "Cannot use tagged templates in an optional chain."),
        ("-a ** 2", .script, "Unexpected token '**'. Ambiguous unary expression in the left hand side of the exponentiation expression; parentheses must be used to disambiguate the expression."),
        ("(-a) ** 2", .script, ""),
        ("typeof a ** 2", .script, "Unexpected token '**'. Ambiguous unary expression in the left hand side of the exponentiation expression; parentheses must be used to disambiguate the expression."),
        ("a ?? b || c", .script, "Unexpected token '||'. Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate."),
        ("a || b ?? c", .script, "Unexpected token '??'. Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate."),
        ("a && b ?? c", .script, "Unexpected token '??'. Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate."),
        ("(a ?? b) || c", .script, ""),
        ("delete x", .script, ""),
        // t262 follow-ups: logical assignment to a call; generator / async declarations as an if / label body.
        ("f() &&= 1", .script, "Left side of assignment is not a reference."),
        ("f() ||= 1", .script, "Left side of assignment is not a reference."),
        ("(f()) ??= 1", .script, "Left side of assignment is not a reference."),
        ("f() += 1", .script, ""),
        ("a.b &&= 1", .script, ""),
        ("if (true) function* g() {}", .script, "Unexpected token '*'. Cannot use generator function declaration in single-statement context."),
        ("if (true) ; else function* g() {}", .script, "Unexpected token '*'. Cannot use generator function declaration in single-statement context."),
        ("label: function* g() {}", .script, "Unexpected token '*'. Cannot use generator function declaration in single-statement context."),
        ("a: b: function* g() {}", .script, "Unexpected token '*'. Cannot use generator function declaration in single-statement context."),
        ("label: async function g() {}", .script, "Unexpected keyword 'function'. Cannot use async function declaration in single-statement context."),
        ("{ l: async function g() {} }", .script, "Unexpected keyword 'function'. Cannot use async function declaration in single-statement context."),
        ("while (0) function* g() {}", .script, "Unexpected keyword 'function'. Function declarations are only allowed inside block statements or at the top level of a program."),
        ("l: async", .script, ""),
        ("var\u{A0}x = 1", .script, ""),
        ("if\u{A0}(a) b", .script, ""),
        ("x = new\u{2029}a", .script, ""),
        ("x = this\u{A0}.y", .script, ""),
        ("\"use strict\"; delete x", .script, "Cannot delete unqualified property 'x' in strict mode."),
        ("\"use strict\"; delete (x)", .script, "Cannot delete unqualified property 'x' in strict mode."),
        ("\"use strict\"; delete ((x))", .script, "Cannot delete unqualified property 'x' in strict mode."),
        ("f(a b)", .script, "Unexpected identifier 'b'. Expected ')' to end an argument list."),
        ("f(a,", .script, "Unexpected end of script"),
        ("f(,)", .script, "Unexpected token ','"),
        ("a ? b", .script, "Unexpected end of script"),
        ("a ? b c", .script, "Unexpected identifier 'c'. Expected ':' in ternary operator."),
        ("a ? b : ", .script, "Unexpected end of script"),
        ("a.", .script, "Unexpected end of script"),
        ("a.1", .script, "Unexpected number '.1'"),
        ("a[b", .script, "Unexpected end of script"),
        ("new.target", .script, "new.target is only valid inside functions or static blocks."),
        ("new.foo", .script, "Unexpected identifier 'foo'. \"new.\" can only be followed with target."),
        ("import.meta", .script, "import.meta is only valid inside modules."),
        ("import.foo", .script, "Unexpected identifier 'foo'. \"import.\" can only be followed with meta."),
        ("import(a, b, c)", .script, "Unexpected identifier 'c'. import call expects one or two arguments."),
        ("import()", .script, "Unexpected token ')'"),
        ("import(...a)", .script, "Unexpected token '...'"),
        ("super.x", .script, "super is not valid in this context."),
        ("super()", .script, "super is not valid in this context."),
        ("#x", .script, "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("a in #x", .script, "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("(x) \n => 1", .script, "Unexpected token '=>'"),
        ("x \n => 1", .script, "Unexpected token '=>'"),
        ("()", .script, "Unexpected token ')'"),
        ("(a, b)", .script, ""),
        ("(a,)", .script, "Unexpected token ')'"),
        ("(...a)", .script, "Unexpected token '...'"),
        ("(a, ...b, c) => 1", .script, "Unexpected token '...'"),
        ("async(x)", .script, ""),
        ("yield = 1", .script, ""),
        ("a ?. b", .script, ""),
        ("a?.[1]", .script, ""),
        ("a?.(1)", .script, ""),
        ("1 ? 2 : 3 = 4", .script, "Left side of assignment is not a reference."),
        ("a = b = c", .script, ""),
        ("a + b += 1", .script, "Left hand side of operator '+=' must be a reference."),
        ("!a = 1", .script, "Left hand side of operator '=' must be a reference."),
        ("typeof a = 1", .script, "Left hand side of operator '=' must be a reference."),
        ("\"s\" = 1", .script, "Left side of assignment is not a reference."),
        ("this = 1", .script, "Left side of assignment is not a reference."),
        ("(a + b) = 1", .script, "Left side of assignment is not a reference."),
        ("a.b + c = 1", .script, "Left hand side of operator '=' must be a reference."),
        ("a++ = 1", .script, "Left hand side of operator '=' must be a reference."),
        ("new a = 1", .script, "Left side of assignment is not a reference."),
        ("a ? b : c = 1", .script, ""),
        ("\"use strict\"; f() = 1", .script, "Left side of assignment is not a reference."),
        ("\"use strict\"; f() += 1", .script, "Left side of assignment is not a reference."),
        ("\"use strict\"; ++f()", .script, "Prefix ++ operator applied to value that is not a reference."),
        ("for (f() in a) ;", .script, ""),
        ("\"use strict\"; for (f() in a) ;", .script, "Left side of assignment is not a reference."),
        ("for (a + b of c) ;", .script, "Unexpected identifier 'of'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (a.b in c) ;", .script, ""),
        ("for ((a) in c) ;", .script, ""),
        ("for (let.x in c) ;", .script, "Unexpected token '.'. Expected a parameter pattern or a ')' in parameter list."),
        ("for (let in c) ;", .script, "Cannot use the keyword 'in' as a lexical variable name."),
        ("for (let x in c, d) ;", .script, ""),
        ("for (var x of c, d) ;", .script, "Unexpected token ','. Expected ')' to end a for-of header."),
        ("for (x of a, b) ;", .script, "Unexpected token ','. Expected ')' to end a for-of header."),
        ("\"use strict\"; for (let in c) ;", .script, "Cannot use the keyword 'in' as a lexical variable name."),
        ("for (const x in c) ;", .script, ""),
        ("for (const x of c) ;", .script, ""),
        ("for (let x, y;;) ;", .script, ""),
        ("for (var a = 1 in b) ;", .script, ""),
        ("for (let a; a < 1; ) x", .script, ""),
        ("a = 1 ++", .script, "Postfix ++ operator applied to value that is not a reference."),
        ("a +", .script, "Unexpected end of script"),
        ("a * * b", .script, "Unexpected token '*'"),
        ("*", .script, "Unexpected token '*'"),
        ("a ...", .script, "Unexpected token '...'"),
        ("...", .script, "Unexpected token '...'"),
        ("=> 1", .script, "Unexpected token '=>'"),
        ("a !", .script, "Unexpected token '!'"),
        ("{ a b }", .script, "Unexpected identifier 'b'"),
        ("( a", .script, "Unexpected end of script"),
        ("a ;; b", .script, ""),
        ("if (a) else b", .script, "Unexpected keyword 'else'"),
        ("else", .script, "Unexpected keyword 'else'"),
        ("case 1:", .script, "Parser error"),
        ("default:", .script, "Parser error"),
        ("async", .script, ""),
        ("yield", .script, ""),
        ("await", .script, ""),
        ("await 1", .script, "Unexpected number '1'"),
        ("new", .script, "Unexpected end of script"),
        ("new new", .script, "Unexpected end of script"),
        ("typeof", .script, "Unexpected end of script"),
        ("@", .script, "Invalid character: '@'"),
        ("a @ b", .script, "Invalid character: '@'"),
        ("\\", .script, "Incomplete unicode escape in identifier: '\\'"),
        ("\"use strict\"; 010", .script, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("\"use strict\"; \"\\01\"", .script, "The only valid numeric escape in strict mode is '\\0'"),
        ("'use strict'; with(a) b", .script, "'with' statements are not valid in strict mode."),
        ("\"use strict\" \n 010", .script, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("\"use\\x20strict\"; with(a) b", .script, ""),
        ("(\"use strict\"); with (a) b", .script, ""),
        ("\"a\"; \"use strict\"; with(a) b", .script, "'with' statements are not valid in strict mode."),
        ("x = 1; \"use strict\"; with(a) b", .script, ""),
        ("\"use strict\" + 1; with(a) b", .script, ""),
        ("var a, , b", .script, "Unexpected token ','. Expected a parameter pattern or a ')' in parameter list."),
        ("var a = 1,", .script, "Unexpected end of script"),
        ("x\n:1", .script, ""),
        ("label: { break label }", .script, ""),
        ("label: { continue label }", .script, "Cannot continue to the label 'label' as it is not targeting a loop."),
        ("switch (1) { case 1: break; }", .script, ""),
        ("switch (1) { case 1: continue; }", .script, "'continue' is only valid inside a loop statement."),
        ("do ; while (0) x", .script, ""),
        ("do ; while (0) 1 2", .script, "Unexpected number '2'"),
        ("throw 1 2", .script, "Unexpected number '2'. Expected a ';' after a throw statement."),
        ("return 1", .script, "Return statements are only valid inside functions."),
        ("const x;", .script, "Unexpected token ';'. const declared variable 'x' must have an initializer."),
        ("const x = 1, y;", .script, "Unexpected token ';'. const declared variable 'y' must have an initializer."),
        ("for (let;;) ;", .script, "Unexpected token ';'. Expected a parameter pattern or a ')' in parameter list."),
        ("let;", .script, ""),
        ("let.x", .script, ""),
        ("let(1)", .script, ""),
        ("let yield = 1", .script, ""),
        ("let await", .script, ""),
        ("let static", .script, ""),
        ("let\nlet", .script, "Unexpected keyword 'let'. Cannot use 'let' as an identifier name for a LexicalDeclaration."),
        ("if (1) let\nx = 1", .script, ""),
        ("if (1) let", .script, ""),
        ("var let = 1", .script, ""),
        ("{ case 1: }", .script, "Unexpected keyword 'case'. Expected a closing '}' at the end of a block statement."),
        ("{ } }", .script, "Parser error"),
        ("\"use strict\"; var a = 010", .script, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("\"use strict\"; (\"\\01\")", .script, "The only valid numeric escape in strict mode is '\\0'"),
        ("eval\n++", .script, "Unexpected end of script"),
        ("for (x of y) {} ", .script, ""),
        ("for (let of of y) ;", .script, ""),
        ("for (async of y) ;", .script, "Unexpected identifier 'of'"),
        ("for ((async) of y) ;", .script, ""),
        ("for (async.x of y) ;", .script, ""),
        ("for (var x = 1 of y) ;", .script, "Cannot assign to the loop variable inside a for-of loop header."),
        ("for (x = 1 of y) ;", .script, "Unexpected identifier 'of'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (x in y;;) ;", .script, "Unexpected token ';'. Expected ')' to end a for-in header."),
        ("while (1) break\nx", .script, ""),
        ("yield: 1", .script, ""),
        ("await: 1", .script, ""),
        ("\"use strict\"; let: 1", .script, "Unexpected token ':'. Expected a parameter pattern or a ')' in parameter list."),
        ("\"use strict\"; implements: 1", .script, "Unexpected use of reserved word 'implements' in strict mode"),
        ("debugger", .script, ""),
        ("debugger;", .script, ""),
        ("if (a) ; else ;", .script, ""),
        ("if (a) async function f(){}", .script, "Unexpected keyword 'function'. Cannot use async function declaration in single-statement context."),
        ("label: class C {}", .script, "Unexpected keyword 'class'. 'class' declaration is not directly within a block statement."),
        ("label: let x", .script, "Unexpected identifier 'x'"),
        ("label: let\nx", .script, ""),
        ("label: const x = 1", .script, "Unexpected keyword 'const'"),
        ("while (0) let\nx", .script, ""),
        ("do let\n while(0)", .script, ""),
        ("switch (a) { default: let x = 1 }", .script, ""),
        ("try {} catch (a, b) {}", .script, "Unexpected token ','. Expected ')' to end a 'catch' target."),
        ("try {} catch (a = 1) {}", .script, "Unexpected token '='. Expected ')' to end a 'catch' target."),
        ("try {} catch () {}", .script, "Unexpected token ')'. Expected a parameter pattern or a ')' in parameter list."),
        ("try {} catch {} finally {}", .script, ""),
        ("try 1", .script, "Unexpected number '1'. Expected a block statement as body of a try statement."),
        ("try {} catch e {}", .script, "Unexpected identifier 'e'. Expected '(' to start a 'catch' target."),
        ("with a", .script, "Unexpected identifier 'a'. Expected '(' to start a subject of a 'with' statement."),
        ("with (a", .script, "Unexpected end of script"),
        ("if (a", .script, "Unexpected end of script"),
        ("while (a", .script, "Unexpected end of script"),
        ("switch (a", .script, "Unexpected end of script"),
        ("for a", .script, "Unexpected identifier 'a'. Expected '(' to start a for-loop header."),
        ("for (var x y) ;", .script, "Unexpected identifier 'y'. Expected either 'in' or 'of' in enumeration syntax."),
        ("for (var x = 1 y) ;", .script, "Unexpected identifier 'y'. Expected either 'in' or 'of' in enumeration syntax."),
        ("for (var x = 1; y z) ;", .script, "Unexpected identifier 'z'. Expected a ';' after the for loop condition expression."),
        ("switch (a b) {}", .script, "Unexpected identifier 'b'. Expected ')' to end a subject of a 'switch'."),
        ("switch (a) b", .script, "Unexpected identifier 'b'. Expected '{' to start a body of a 'switch'."),
        ("switch (a) { default 1 }", .script, "Unexpected number '1'. Expected a ':' after switch default clause."),
        ("switch (a) { case }", .script, "Unexpected token '}'"),
        ("with (a b) c", .script, "Unexpected identifier 'b'. Expected ')' to start a subject of a 'with' statement."),
        ("do x; while a", .script, "Unexpected identifier 'a'. Expected '(' to start a do-while loop condition."),
        ("do x; while (a) ", .script, ""),
        ("try {} catch (e) x", .script, "Unexpected identifier 'x'. Expected exception handler to be a block statement."),
        ("try {} finally x", .script, "Unexpected identifier 'x'. Expected block statement for finally body."),
        ("try {} x", .script, "Unexpected identifier 'x'. Try statements must have at least a catch or finally block."),
        ("let a = 1 2", .script, "Unexpected number '2'. Expected ';' after variable declaration."),
        ("const a = 1 2", .script, "Unexpected number '2'. Expected ';' after variable declaration."),
        ("\"use strict\"; try {} catch (arguments) {}", .script, "Cannot declare a catch variable named 'arguments' in strict mode."),
        ("\"use strict\"; label: eval", .script, ""),
        ("\"use strict\"; for (eval in x) ;", .script, ""),
        ("\"use strict\"; eval += 1", .script, "Cannot modify 'eval' in strict mode."),
        ("\"use strict\"; let x, eval", .script, "Cannot declare a variable named eval in strict mode."),
        ("if (a) {} else", .script, "Unexpected end of script"),
        ("x = 1 \n ++ \n y", .script, ""),
        ("\"use strict\"; package: 1", .script, "Unexpected use of reserved word 'package' in strict mode"),
        ("a[b c]", .script, "Unexpected identifier 'c'. Expected ']' to end a subscript expression."),
        ("/a/gg", .script, "Invalid regular expression: invalid flags"),
        ("/a/x", .script, "Invalid regular expression: invalid flags"),
        ("x = /a/gimsuyd", .script, ""),
        ("x = /a/uv", .script, "Invalid regular expression: invalid flags"),
        ("new a()()", .script, ""),
        ("new new a()()", .script, ""),
        ("new a.b.c", .script, ""),
        ("new (a.b)()", .script, ""),
        ("f(...a, ...b,)", .script, ""),
        ("f(a,)", .script, ""),
        ("async(a,) ", .script, ""),
        ("a\n(b)", .script, ""),
        ("1..toString()", .script, ""),
        ("1 .toString()", .script, ""),
        ("a?.b?.c.d()", .script, ""),
        ("a?.[0]?.(1)", .script, ""),
        ("typeof typeof a", .script, ""),
        ("void 0", .script, ""),
        ("x = new.target", .script, "new.target is only valid inside functions or static blocks."),
        ("a = b ? c : d ? e : f", .script, ""),
        ("a in b in c", .script, ""),
        ("for (var i = a in b;;) ;", .script, "Unexpected token ';'. Expected ')' to end a for-in header."),
        ("for (var i = (a in b);;) ;", .script, ""),
        ("a ** -b", .script, ""),
        ("a ** b ** c", .script, ""),
        ("(-a) ** b", .script, ""),
        ("++a ** 2", .script, ""),
        ("a++ ** 2", .script, ""),
        ("await a ** 2", .script, "Unexpected identifier 'a'"),
        ("-1n", .script, ""),
        ("x = 08", .script, ""),
        ("x = 0x", .script, "No hexadecimal digits after '0x'"),
        ("x = 1_", .script, "No identifiers allowed directly after numeric literal"),
        ("return 1 2", .function, "Unexpected number '2'. Expected a ';' following a return statement."),
        ("return\n1", .function, ""),
        ("return; x", .function, ""),
        ("new.target", .function, ""),
        ("new.target = 1", .function, "new.target can't be the left hand side of an assignment expression."),
        ("x: while (0) break x", .function, ""),
        ("arguments = 1", .function, ""),
        ("'use strict'; arguments = 1", .function, "Cannot modify 'arguments' in strict mode."),
        ("'use strict'; delete x", .function, "Cannot delete unqualified property 'x' in strict mode."),
        ("await", .module, "Unexpected end of script"),
        ("await 1", .module, ""),
        ("var await", .module, "Cannot use 'await' as a variable name in a module."),
        ("await: 1", .module, "Cannot use 'await' as a label in a module."),
        ("import.meta", .module, ""),
        ("import.meta = 1", .module, "import.meta can't be the left hand side of an assignment expression."),
        ("with (a) b", .module, "'with' statements are not valid in strict mode."),
        ("010", .module, "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("yield", .module, "Unexpected keyword 'yield'. Cannot use yield expression out of generator."),
        ("let = 1", .module, "Unexpected token '='. Expected a parameter pattern or a ')' in parameter list."),
        ("x = 1; \"use strict\"; with (a) b", .module, "'with' statements are not valid in strict mode."),
        ("import(a)", .module, ""),
        ("new.target", .module, "new.target is only valid inside functions or static blocks."),
        ("a?.b = 1", .module, "Left side of assignment is not a reference."),
        ("x = a ? b : c ? d", .script, "Unexpected end of script"),
        ("x = typeof", .script, "Unexpected end of script"),
        ("x = (1", .script, "Unexpected end of script"),
        ("x = (1 2)", .script, "Unexpected number '2'. Expected ')' to end a compound expression."),
        ("x = (1, 2", .script, "Unexpected end of script"),
        ("x = (1,, 2)", .script, "Unexpected token ','"),
        ("f(1 2)", .script, "Unexpected number '2'. Expected ')' to end an argument list."),
        ("f(1,, 2)", .script, "Unexpected token ','"),
        ("new a(1 2)", .script, "Unexpected number '2'. Expected ')' to end an argument list."),
        ("a?.b c", .script, "Unexpected identifier 'c'"),
        ("a?.(1 2)", .script, "Unexpected number '2'. Expected ')' to end an argument list."),
        ("a?.[1 2]", .script, "Unexpected number '2'. Expected ']' to end a subscript expression."),
        ("a?.", .script, "Unexpected end of script"),
        ("a?.1:2", .script, ""),
        ("a ?.5 : 1", .script, ""),
        ("x = a?.5:1", .script, ""),
        ("a.b?.c = 1", .script, "Left side of assignment is not a reference."),
        ("delete a?.b", .script, ""),
        ("delete (a)", .script, ""),
        ("\"use strict\"; delete a.b", .script, ""),
        ("\"use strict\"; delete a[b]", .script, ""),
        ("\"use strict\"; delete (a.b)", .script, ""),
        ("typeof a.b = 1", .script, "Left hand side of operator '=' must be a reference."),
        ("x = 1 + + 2", .script, ""),
        ("x = 1 + - 2", .script, ""),
        ("x = a +++ b", .script, ""),
        ("x = a ++ + b", .script, ""),
        ("x = a ++ ++ b", .script, "Unexpected token '++'"),
        ("x = a-- -b", .script, ""),
        ("x = !a++", .script, ""),
        ("-x--", .script, ""),
        ("x = ~~a", .script, ""),
        ("x = a ? b : c, d", .script, ""),
        ("a = b, c = d", .script, ""),
        ("x = a !== b === c", .script, ""),
        ("x = a instanceof b in c", .script, ""),
        ("x = (a, b) = 1", .script, "Left side of assignment is not a reference."),
        ("x = (a = 1) = 2", .script, "Left side of assignment is not a reference."),
        ("++a++", .script, "The increment operator requires a reference expression."),
        ("++(a)", .script, ""),
        ("(a)++", .script, ""),
        ("(a.b)++", .script, ""),
        ("++(a, b)", .script, "Prefix ++ operator applied to value that is not a reference."),
        ("++this", .script, "Prefix ++ operator applied to value that is not a reference."),
        ("this++", .script, "Postfix ++ operator applied to value that is not a reference."),
        ("++new.target", .script, "new.target is only valid inside functions or static blocks."),
        ("x = new a?.()", .script, "Cannot call constructor in an optional chain."),
        ("x = super", .script, "super is not valid in this context."),
        ("x = import", .script, "Unexpected end of script"),
        ("x = import.meta", .script, "import.meta is only valid inside modules."),
        ("x = new import(a)", .script, "Cannot use new with import."),
        ("x = new (import(a))", .script, ""),
        ("x = new.target.x", .script, "new.target is only valid inside functions or static blocks."),
        ("x = 1 ? 2 : 3 ? 4 : 5 ? 6 : 7", .script, ""),
        ("1 2", .script, "Unexpected number '2'"),
        ("\"a\" \"b\"", .script, "Unexpected string literal \"b\""),
        ("a . b", .script, ""),
        ("a .\nb", .script, ""),
        ("a\n.b", .script, ""),
        ("a\n?.b", .script, ""),
        ("a?.\nb", .script, ""),
        ("a\n[b]", .script, ""),
        ("a ?? b ?? c", .script, ""),
        ("a ?? (b || c)", .script, ""),
        ("(a && b) ?? c", .script, ""),
        ("a ?? b ? c : d", .script, ""),
        ("a || b ? c : d", .script, ""),
        ("x = a ?? b && c", .script, "Unexpected token '&&'. Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate."),
        ("x = a | b ?? c", .script, ""),
        ("x = #x", .script, "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("x = a + #x in b", .script, "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("x = #x in #y in z", .script, "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("x = (#x) in o", .script, "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("for (x of y) ;", .script, ""),
        ("for (x in y) ;", .script, ""),
        ("for (x.y of z) ;", .script, ""),
        ("for ((x) of z) ;", .script, ""),
        ("for (x() of z) ;", .script, ""),
        ("for (new x of z) ;", .script, "Left side of assignment is not a reference."),
        ("for (this of z) ;", .script, "Left side of assignment is not a reference."),
        ("for (x = 1 in z) ;", .script, "Unexpected keyword 'in'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (x, y in z) ;", .script, "Unexpected keyword 'in'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (x, y of z) ;", .script, "Unexpected identifier 'of'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (!x in z) ;", .script, "Unexpected keyword 'in'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (x++ of z) ;", .script, "Unexpected identifier 'of'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (typeof x in z) ;", .script, "Unexpected keyword 'in'. Expected a reference on the left hand side of an enumeration statement."),
        ("for (var x in y, z) ;", .script, ""),
        ("for (let x of y = 1) ;", .script, ""),
        ("for (let x of y, z) ;", .script, "Unexpected token ','. Expected ')' to end a for-of header."),
        ("for (let x = 1; ; ) break", .script, ""),
        ("for (let\nx of y) ;", .script, ""),
        ("for (var x of y) ;", .script, ""),
        ("for (var x\nof y) ;", .script, ""),
        ("for (const x = 1 of y) ;", .script, "Cannot assign to the loop variable inside a for-of loop header."),
        ("for (const x = 1 in y) ;", .script, "Cannot assign to the loop variable inside a for-in loop header."),
        ("for (let in x) ;", .script, "Cannot use the keyword 'in' as a lexical variable name."),
        ("for (var in x) ;", .script, "Cannot use the keyword 'in' as a variable name."),
        ("for (var x in) ;", .script, "Unexpected token ')'"),
        ("for (var x of) ;", .script, "Unexpected token ')'"),
        ("for (x of) ;", .script, "Unexpected token ')'"),
        ("for (;) ;", .script, "Unexpected token ')'"),
        ("for (;;;) ;", .script, "Unexpected token ';'"),
        ("for (a;b) ;", .script, "Unexpected token ')'. Expected a ';' after the for loop condition expression."),
        ("for (a;b;c;) ;", .script, "Unexpected token ';'. Expected ')' to end a for-loop header."),
        ("for (var i, j of x) ;", .script, "Unexpected identifier 'of'. can only declare a single variable in an enumeration."),
        ("for (var a = 1, b in x) ;", .script, "Unexpected keyword 'in'. can only declare a single variable in an enumeration."),
        ("for (in x) ;", .script, "Unexpected keyword 'in'"),
        ("for (of x) ;", .script, "Unexpected identifier 'x'. Expected either 'in' or 'of' in enumeration syntax."),
        ("for (of of x) ;", .script, ""),
        ("for (of in x) ;", .script, ""),
        ("for (async in x) ;", .script, ""),
        ("for (async.x in x) ;", .script, ""),
        ("for (let.x of y) ;", .script, "Unexpected token '.'. Expected a parameter pattern or a ')' in parameter list."),
        ("if (a) ; else else", .script, "Unexpected keyword 'else'"),
        ("if () ;", .script, "Unexpected token ')'"),
        ("while () ;", .script, "Must provide an expression as a while loop condition."),
        ("switch () {}", .script, "Unexpected token ')'"),
        ("do ; while ()", .script, "Must provide an expression as a do-while loop condition."),
        ("with () ;", .script, "Unexpected token ')'"),
        ("x = a ? b, c : d", .script, "Unexpected token ','. Expected ':' in ternary operator."),
        ("x = a ? (b, c) : d", .script, ""),
        ("x = yield", .script, ""),
        ("x = yield 1", .script, "Unexpected number '1'"),
        ("x = await 1", .script, "Unexpected number '1'"),
        ("a\n++\nb", .script, ""),
        ("a\n--\nb", .script, ""),
        ("a ++\nb", .script, ""),
        ("++a--", .script, "The increment operator requires a reference expression."),
        ("--a++", .script, "The decrement operator requires a reference expression."),
        ("++(a++)", .script, "Prefix ++ operator applied to value that is not a reference."),
        ("++-a", .script, "The prefix-increment operator requires a reference expression."),
        ("++!a", .script, "The prefix-increment operator requires a reference expression."),
        ("--typeof a", .script, "The prefix-decrement operator requires a reference expression."),
        ("++a.b++", .script, "The increment operator requires a reference expression."),
        ("++1++", .script, "Prefix ++ operator applied to value that is not a reference."),
        ("new.target++", .function, "new.target can't come before a postfix operator."),
        ("++new.target", .function, "new.target can't come after a prefix operator."),
        ("new.target += 1", .function, "new.target can't be the left hand side of an assignment expression."),
        ("import.meta++", .module, "import.meta can't come before a postfix operator."),
        ("new.target &&= 1", .function, "new.target can't be the left hand side of an assignment expression."),
        ("#x in o", .script, "Cannot reference undeclared private names: \"#x\""),
        ("x = (a b, c)", .script, "Unexpected identifier 'b'. Expected ')' to end a compound expression."),
        ("x = (a, b c)", .script, "Unexpected identifier 'c'. Expected ')' to end a compound expression."),
    ]

    func testErrorTexts() {
        for (src, m, want) in Self.errorCases {
            let (_, err) = run(src, m)
            XCTAssertEqual(err ?? "", want, "\(m) \(src.debugDescription)")
        }
    }

    /// The whole table against the real JavaScriptCore (parse only: nothing is run).
    func testTextsMatchSystemJSC() throws {
        let jsc = LexerErrorTextTests.jsc
        guard FileManager.default.isExecutableFile(atPath: jsc) else { throw XCTSkip("no system jsc") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parser-jsc-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func lit(_ s: String) -> String { "\"" + s.utf16.map { String(format: "\\u%04x", $0) }.joined() + "\"" }
        var js = "function m(e) { var s = String(e); return /^SyntaxError: /.test(s) ? s.slice(13).replace(/:\\d+$/, '') : 'no error'; }\n"
        for (i, (src, mode, _)) in Self.errorCases.enumerated() {
            switch mode {
            case .script, .strict:
                let f = dir.appendingPathComponent("c\(i).js")
                try ((mode == .strict ? "'use strict'; " : "") + src).write(to: f, atomically: true, encoding: .utf8)
                js += "try { checkSyntax(\(lit(f.path))); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
            case .function:
                js += "try { Function(\(lit(src))); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
            case .module:
                js += "try { checkModuleSyntax(\(lit(src))); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
            }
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
            XCTAssertEqual(got, want.isEmpty ? "no error" : want, "jsc on \(mode) \(src.debugDescription)")
        }
    }
}

extension ParserTests {
    /// Corpus gate: `JUST_PARSE_CORPUS=f1:f2 [JUST_PARSE_REPS=5]` (release build for speed): parses each file
    /// (best of N), prints nodes / functions / time / MB/s, or the error with its line and column.
    func testCorpus() throws {
        guard let list = ProcessInfo.processInfo.environment["JUST_PARSE_CORPUS"] else { throw XCTSkip("JUST_PARSE_CORPUS not set") }
        let reps = Int(ProcessInfo.processInfo.environment["JUST_PARSE_REPS"] ?? "5") ?? 5
        let module = ProcessInfo.processInfo.environment["JUST_PARSE_MODULE"] == "1"
        var totalBytes = 0, totalSec = 0.0
        for path in list.split(separator: ":").map(String.init) {
            guard let data = FileManager.default.contents(atPath: path) else { continue }
            let bytes = [UInt8](data)
            var best = Double.infinity
            var line = ""
            for _ in 0..<reps {
                let t0 = DispatchTime.now().uptimeNanoseconds
                bytes.withUnsafeBufferPointer { b in
                    var o = JustCompileOptions()
                    if module { o.kind = .module }
                    o.maxStackBytes = 4 << 20
                    do throws(JustParseError) {
                        let ast = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o)
                        line = "nodes=\(ast.nodeCount) funcs=\(ast.funcs.count) lists=\(ast.lists.count)"
                    } catch { line = "ERROR \(error.line):\(error.column) \(error.message)" }
                }
                best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9)
            }
            if !line.hasPrefix("ERROR") { totalBytes += bytes.count; totalSec += best }
            print(String(format: "parse %@ bytes=%d %@ best=%.2fms %.1f MB/s", (path as NSString).lastPathComponent,
                         bytes.count, line, best * 1e3, Double(bytes.count) / 1e6 / best))
            fflush(stdout)
        }
        if totalSec > 0 { print(String(format: "parse TOTAL bytes=%d %.2fms %.1f MB/s", totalBytes, totalSec * 1e3, Double(totalBytes) / 1e6 / totalSec)) }
    }
}
