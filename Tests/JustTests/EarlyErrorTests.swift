// EarlyErrorTests.swift — PARSE-10: the early-error validator (Parser/EarlyErrors*.swift). Every case was run
// through the system jsc (`checkSyntax` / `checkModuleSyntax`, re-checked by `testTextsMatchSystemJSC`); "" = parses.
//
// Cases marked `hooks` need the PARSE-05..09 hooks (object/array literals, functions, patterns, classes, modules),
// which are stubs (fatalError) on this branch: they run only with JUST_PARSE_FULL=1.
// Left out on purpose (other packages' texts): duplicate parameters inside a parenthesized / nested arrow cover
// (jsc reports "Unexpected token '('…" from its arrow re-parse, PARSE-06), `(a, ...a) => 1` ("Unexpected token
// '...'", PARSE-06), `function* yield` / `async function await` names (PARSE-06), duplicate `__proto__` in an
// assignment pattern (JSC rejects; Just follows the spec, see EarlyErrors.swift), `let undefined` at the global
// top level (jsc's global-object shadowing check, not an early error).

import XCTest
import Foundation
@testable import Just

final class EarlyErrorTests: XCTestCase {
    var heap: JustHeapPtr!

    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    static let full = JustTestEnv.flag("JUST_PARSE_FULL")

    /// The parse error message of `src`, or nil.
    func parse(_ src: String, module: Bool) -> String? {
        let bytes = Array(src.utf8)
        var err: String?
        bytes.withUnsafeBufferPointer { b in
            var o = JustCompileOptions()
            if module { o.kind = .module }
            do throws(JustParseError) {
                _ = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o)
            } catch { err = error.message }
        }
        return err
    }

    func testCases() {
        var ran = 0
        for (src, mode, hooks, want) in Self.cases where !hooks || Self.full {
            XCTAssertEqual(parse(src, module: mode == .module) ?? "", want, "\(mode) \(src.debugDescription)")
            ran += 1
        }
        XCTAssertGreaterThan(ran, 40)
    }

    /// The validator's hash table grows past its initial 256 slots (many distinct names in one scope).
    func testManyNames() {
        var s = ""
        for i in 0..<2000 { s += "let v\(i); { var w\(i); } " }
        XCTAssertNil(parse(s, module: false))
        XCTAssertEqual(parse(s + "let v1999;", module: false), "Cannot declare a let variable twice: 'v1999'.")
        XCTAssertEqual(parse(s + "var v7;", module: false),
                       "Cannot declare a var variable that shadows a let/const/class variable: 'v7'.")
    }

    /// A long left-nested chain does not recurse in the validator.
    func testDeepChain() {
        let s = "x = a" + String(repeating: " + a", count: 20000) + "; let q; let q;"
        XCTAssertEqual(parse(s, module: false), "Cannot declare a let variable twice: 'q'.")
    }

    /// The table against the real JavaScriptCore (parse only).
    func testTextsMatchSystemJSC() throws {
        let jsc = LexerErrorTextTests.jsc
        guard FileManager.default.isExecutableFile(atPath: jsc) else { throw XCTSkip("no system jsc") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("early-jsc-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func lit(_ s: String) -> String { "\"" + s.utf16.map { String(format: "\\u%04x", $0) }.joined() + "\"" }
        var js = "function m(e) { var s = String(e); return /^SyntaxError: /.test(s) ? s.slice(13).replace(/:\\d+$/, '') : 'no error'; }\n"
        for (i, (src, mode, _, _)) in Self.cases.enumerated() {
            if mode == .module {
                js += "try { checkModuleSyntax(\(lit(src))); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
            } else {
                let f = dir.appendingPathComponent("c\(i).js")
                try src.write(to: f, atomically: true, encoding: .utf8)
                js += "try { checkSyntax(\(lit(f.path))); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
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
        XCTAssertEqual(lines.count, Self.cases.count)
        for (i, (src, mode, _, want)) in Self.cases.enumerated() where i < lines.count {
            let got = (try? JSONDecoder().decode(String.self, from: Data(lines[i].utf8))) ?? lines[i]
            XCTAssertEqual(got, want.isEmpty ? "no error" : want, "jsc on \(mode) \(src.debugDescription)")
        }
    }
}

extension EarlyErrorTests {
    /// (source, mode, needs PARSE-05..09 hooks, JSC's SyntaxError message; "" = parses).
    static let cases: [(String, PMode, Bool, String)] = [
        ("let a; let a;", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("let a; var a;", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("var a; let a;", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("const a = 1; let a;", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("let a; const a = 1;", .script, false, "Cannot declare a const variable twice: 'a'."),
        ("class a {}; let a;", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("let a; class a {}", .script, true, "Cannot declare a class twice: 'a'."),
        ("function a(){} let a;", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("let a; function a(){}", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("var a; function a(){} let a;", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("{ function a(){} let a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("{ let a; function a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("{ function a(){} function a(){} }", .script, true, ""),
        ("\"use strict\"; { function a(){} function a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("{ function* a(){} function a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("{ async function a(){} function a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("{ var a; let a; }", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("{ let a; var a; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("{ let a; { var a; } }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("let a; { var a; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("function f(a){ let a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("function f(a){ var a; }", .script, true, ""),
        ("function f(a){ { let a; } }", .script, true, ""),
        ("function f(){ let a; var a; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("try {} catch (e) { let e; }", .script, false, "Cannot declare a let variable twice: 'e'."),
        ("try {} catch (e) { var e; }", .script, false, ""),
        ("try {} catch ([e]) { var e; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'e'."),
        ("try {} catch (e) { for (var e of []); }", .script, true, ""),
        ("try {} catch (e) { for (var e in []); }", .script, true, ""),
        ("try {} catch (e) { for (var e;;); }", .script, false, ""),
        ("try {} catch (e) { function e(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'e'."),
        ("try {} catch ([e, e]) {}", .script, true, "Unexpected identifier 'e'. Cannot declare a lexical variable twice: 'e'."),
        ("try {} catch (e) { { let e; } }", .script, false, ""),
        ("function f(a, a) {}", .script, true, ""),
        ("function f(a, a) {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("\"use strict\"; function f(a, a) {}", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("function f(a, [a]) {}", .script, true, "Duplicate parameter 'a' not allowed in function with destructuring parameters."),
        ("(a, a) => 1", .script, true, "Duplicate parameter 'a' not allowed in an arrow function."),
        ("function f(a = 1) {\"use strict\"}", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("function f([a]) {\"use strict\"}", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("function f(...a) {\"use strict\"}", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("function eval() {\"use strict\"}", .script, true, "'eval' is not a valid function name in strict mode."),
        ("function f(eval) {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function f(arguments) {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function f(yield) {\"use strict\"}", .script, true, ""),
        ("function f(static) {\"use strict\"}", .script, true, ""),
        ("function f(interface) {\"use strict\"}", .script, true, ""),
        ("function f() {\"\\07\"; \"use strict\"}", .script, true, "The only valid numeric escape in strict mode is '\\0'"),
        ("\"\\07\"; \"use strict\";", .script, false, "The only valid numeric escape in strict mode is '\\0'"),
        ("let [a, a] = [];", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let {a, b: a} = {};", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("var [a, a] = [];", .script, true, ""),
        ("const a = 1, a = 2;", .script, false, "Cannot declare a const variable twice: 'a'."),
        ("for (let a, a;;);", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("for (let [a, a] of []);", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("for (let a of []) { var a; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("for (let a in []) { var a; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("for (let a;;) { var a; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("for (let a of []) { let a; }", .script, true, ""),
        ("switch (0) { case 1: let a; case 2: let a; }", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("switch (0) { case 1: let a; default: var a; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("switch (0) { case 1: function a(){} case 2: function a(){} }", .script, true, ""),
        ("label: function a(){} let a;", .script, true, ""),
        ("({__proto__: 1, __proto__: 2})", .script, true, "Attempted to redefine __proto__ property."),
        ("({__proto__: 1, \"__proto__\": 2})", .script, true, "Attempted to redefine __proto__ property."),
        ("({__proto__: 1, __proto__})", .script, true, ""),
        ("({__proto__: 1, [\"__proto__\"]: 2})", .script, true, ""),
        ("({__proto__: 1, __proto__(){}})", .script, true, ""),
        ("/(?<a>.)(?<a>.)/", .script, false, "Invalid regular expression: duplicate group specifier name"),
        ("/a/gg", .script, false, "Invalid regular expression: invalid flags"),
        ("/a/x", .script, false, "Invalid regular expression: invalid flags"),
        ("/(/", .script, false, "Invalid regular expression: missing )"),
        ("/[b-a]/", .script, false, "Invalid regular expression: range out of order in character class"),
        ("/\\u{110000}/u", .script, false, "Invalid regular expression: invalid Unicode code point \\u{} escape"),
        ("/a{2,1}/", .script, false, "Invalid regular expression: numbers out of order in {} quantifier"),
        ("function static() {\"use strict\"}", .script, true, ""),
        ("function yield() {\"use strict\"}", .script, true, "'yield' is not a valid function name in strict mode."),
        ("function f(a) {\"use strict\"; var a;}", .script, true, ""),
        ("(function eval() {\"use strict\"})", .script, true, "'eval' is not a valid function name in strict mode."),
        ("(function arguments() {\"use strict\"})", .script, true, "'arguments' is not a valid function name in strict mode."),
        ("({ eval() {\"use strict\"} })", .script, true, ""),
        ("(function(a, a) {\"use strict\"})", .script, true, "Invalid parameters or function name in strict mode."),
        ("((a) => {\"use strict\"; })", .script, true, ""),
        ("((a = 1) => {\"use strict\"; })", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("(async function(a = 1) {\"use strict\"})", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("({ m(a = 1) {\"use strict\"} })", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("function f(a, ...a) {}", .script, true, "Duplicate parameter 'a' not allowed in function with a rest parameter."),
        ("function f(a, a = 1) {}", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("function f(a = 1, a) {}", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("function f({a}, {a}) {}", .script, true, "Duplicate parameter 'a' not allowed in function with destructuring parameters."),
        ("function f(a) { function a(){} }", .script, true, ""),
        ("function f(a) { let b; function b(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'b'."),
        ("function f() { function a(){} let a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("function f() { var a; function a(){} }", .script, true, ""),
        ("function f() { function a(){} function a(){} }", .script, true, ""),
        ("function a(){} function a(){}", .module, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("function a(){} var a;", .module, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("var a; function a(){}", .module, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("let a; var a;", .module, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("function a(){} function a(){}", .script, true, ""),
        ("function a(){} var a;", .script, true, ""),
        ("var a; function a(){}", .script, true, ""),
        ("{ function a(){} var a; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("{ var a; function a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("{ class a {} var a; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("class C { m() { let a; var a; } }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("class C { static { let a; var a; } }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("class C { static { var a; let a; } }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("class C { static { function a(){} let a; } }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("x = { m() { let a; let a; } }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("(() => { let a; let a; })", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("(a) => { let a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("(a) => { var a; }", .script, true, ""),
        ("async (a) => { let a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("for (const a of []) { var a; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("for (var a of []) { let a; }", .script, true, ""),
        ("for (let a of []) { function a(){} }", .script, true, ""),
        ("for (;;) { let a; let a; }", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("if (1) function a(){}", .script, true, ""),
        ("while (0) { let x; var x; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'x'."),
        ("label: { let a; var a; }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("let let = 1;", .script, false, "Unexpected keyword 'let'. Cannot use 'let' as an identifier name for a LexicalDeclaration."),
        ("let a, b, a;", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("try {} catch (e) { let a; var a; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("try {} catch ({e}) { let e; }", .script, true, "Cannot declare a let variable twice: 'e'."),
        ("try {} catch (e) { class e {} }", .script, true, "Cannot declare a class twice: 'e'."),
        ("try {} catch (e) { const e = 1; }", .script, false, "Cannot declare a const variable twice: 'e'."),
        ("try {} catch (e) { { var e; } }", .script, false, ""),
        ("try {} catch ([e]) { { var e; } }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'e'."),
        ("try {} catch ([e]) { for (var e of []); }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'e'."),
        ("try {} catch (e) { let x; var x; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'x'."),
        ("try {} catch { let a; var a; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("{ function a(){} } let a;", .script, true, ""),
        ("let a; { function a(){} }", .script, true, ""),
        ("{ var a; } let a;", .script, false, "Cannot declare a let variable twice: 'a'."),
        ("function f() { { var a; } let a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("{ l: function a(){} let a; }", .script, true, ""),
        ("{ let a; l: function a(){} }", .script, true, ""),
        ("l: function a(){} var a;", .script, true, ""),
        ("let a; l: function a(){}", .script, true, ""),
        ("{ l: function a(){} l2: function a(){} }", .script, true, ""),
        ("function f(a, [a] = 1){}", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("function f([a], ...a){}", .script, true, "Duplicate parameter 'a' not allowed in function with destructuring parameters."),
        ("function f(a = 1, ...a){}", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("function f([a], a = 1){}", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("({m(a, a){}})", .script, true, "Duplicate parameter 'a' not allowed in a method."),
        ("({m(a, a){\"use strict\"}})", .script, true, "Duplicate parameter 'a' not allowed in a method."),
        ("({set m(a){}, get m(){}})", .script, true, ""),
        ("({set m(a){}}) ", .script, true, ""),
        ("class C { m(a, a){} }", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("(function(a, a){})", .script, true, ""),
        ("(async function(a, a){})", .script, true, ""),
        ("(function*(a, a){})", .script, true, ""),
        ("async function f(a, a){}", .script, true, ""),
        ("function* g(a, a){}", .script, true, ""),
        ("async (a, a) => 1", .script, true, "Duplicate parameter 'a' not allowed in an arrow function."),
        ("(eval) => {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("(arguments) => {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function let() {\"use strict\"}", .script, true, ""),
        ("function implements() {\"use strict\"}", .script, true, ""),
        ("function f(let) {\"use strict\"}", .script, true, ""),
        ("function f(implements) {\"use strict\"}", .script, true, ""),
        ("function f(a, eval) {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function f(eval, a, a) {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("\"use strict\"; function f(eval) {}", .script, true, "Cannot destructure to a parameter name 'eval' in strict mode."),
        ("let [a], a = [];", .script, true, "Unexpected token ','. Expected an initializer in destructuring variable declaration."),
        ("let a, [a] = [];", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let {a}, {a} = {};", .script, true, "Unexpected token ','. Expected an initializer in destructuring variable declaration."),
        ("var a; var a;", .script, false, ""),
        ("import a from 'x'; let a;", .module, true, "Cannot declare a let variable twice: 'a'."),
        ("let a; import a from 'x';", .module, true, "Cannot declare an imported binding name twice: 'a'."),
        ("import a from 'x'; var a;", .module, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("import a from 'x'; function a(){}", .module, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("import {a, a} from 'x';", .module, true, "Cannot declare an imported binding name twice: 'a'."),
        ("import a, * as a from 'x';", .module, true, "Cannot declare an imported binding name twice: 'a'."),
        ("export var a; let a;", .module, true, "Cannot declare a let variable twice: 'a'."),
        ("export default function a(){} let a;", .module, true, "Cannot declare a let variable twice: 'a'."),
        ("export default class a{} let a;", .module, true, "Cannot declare a let variable twice: 'a'."),
        ("export let a; export let a;", .module, true, "Cannot declare a let variable twice: 'a'."),
        ("for (let a of []) { var b; let b; }", .script, true, "Cannot declare a let variable twice: 'b'."),
        ("switch (0) { case 0: let a; } let a;", .script, false, ""),
        ("try {} catch (e) { var e; let e; }", .script, false, "Cannot declare a let variable twice: 'e'."),
        ("function f() { var arguments; let arguments; }", .script, true, "Cannot declare a let variable twice: 'arguments'."),
        ("const a = 1; { var a; }", .script, false, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("function eval(a, a) {\"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function eval(a = 1) {\"use strict\"}", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("function f(a, a = 1) {\"use strict\"}", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("function f(a, a) {\"use strict\"; let a;}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function f(a) {\"use strict\"; let a;}", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("function f(a) { let a; var a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("function f(a) { var b; let a; }", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("({set m([a, a]){}})", .script, true, "Duplicate parameter 'a' not allowed in function with non-simple parameter list."),
        ("({set m(a = 1){\"use strict\"}})", .script, true, "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("class C { constructor(a, a){} }", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("function f() { \"use strict\"; var eval; }", .script, true, "Cannot declare a variable named eval in strict mode."),
        ("let [a, ...a] = [];", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let {a, ...a} = {};", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("const {a, b: {a}} = {};", .script, true, "Unexpected token '}'. Cannot declare a lexical variable twice: 'a'."),
        ("try {} catch ({a, a}) {}", .script, true, "Unexpected token '}'. Cannot declare a lexical variable twice: 'a'."),
        ("for (const [a, a] of []);", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("for (let {a, a} in {});", .script, true, "Unexpected token '}'. Cannot declare a lexical variable twice: 'a'."),
        ("function f() { let a; { var a; } }", .script, true, "Cannot declare a var variable that shadows a let/const/class variable: 'a'."),
        ("\"use strict\"; { function a(){} } { function a(){} }", .script, true, ""),
        ("{ function a(){} } { function a(){} }", .script, true, ""),
        ("switch (0) { case 0: function* a(){} case 1: function a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("{ async function* a(){} function a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("{ function a(){} class a{} }", .script, true, "Cannot declare a class twice: 'a'."),
        ("{ function a(){} const a = 1; }", .script, true, "Cannot declare a const variable twice: 'a'."),
        ("let {a, a = 1} = {};", .script, true, "Unexpected token '='. Cannot declare a lexical variable twice: 'a'."),
        ("let {a, b: a, c} = {};", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let {a, b: a /* x */ } = {};", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let {a, b: [a]} = {};", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let [a, [a]] = [];", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let [a, a = 1] = [];", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let [a, {a}] = [];", .script, true, "Unexpected token '}'. Cannot declare a lexical variable twice: 'a'."),
        ("let [a, ...[a]] = [];", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let a, {b: a} = {};", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let {a} = {}, a = 1;", .script, true, "Cannot declare a let variable twice: 'a'."),
        ("try {} catch ([a, a]) {}", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("let [{a}, a] = [];", .script, true, "Unexpected identifier 'a'. Cannot declare a lexical variable twice: 'a'."),
        ("({m([a, a]){}})", .script, true, "Duplicate parameter 'a' not allowed in function with destructuring parameters."),
        ("({m(a, a = 1){}})", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("({m(a, ...a){}})", .script, true, "Duplicate parameter 'a' not allowed in function with a rest parameter."),
        ("({set m({a, a}){}})", .script, true, "Duplicate parameter 'a' not allowed in function with non-simple parameter list."),
        ("({set m([a, a] = 1){}})", .script, true, "Duplicate parameter 'a' not allowed in function with non-simple parameter list."),
        ("({get m(){}, set m(a){}})", .script, true, ""),
        ("({async m(a, a){}})", .script, true, "Duplicate parameter 'a' not allowed in a method."),
        ("({*m(a, a){}})", .script, true, "Duplicate parameter 'a' not allowed in a method."),
        ("({m: function(a, a){}})", .script, true, ""),
        ("function f(a, a, b = 1){}", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("function f(a, [b], a){}", .script, true, "Duplicate parameter 'a' not allowed in function with destructuring parameters."),
        ("\"use strict\"; function f(a, [a]){}", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("\"use strict\"; (a, a) => 1", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("\"use strict\"; ({m(a, a){}})", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("(a, a = 1) => 1", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("(a, [a]) => 1", .script, true, "Duplicate parameter 'a' not allowed in function with destructuring parameters."),
        ("x = (a, a) => 1", .script, true, "Duplicate parameter 'a' not allowed in an arrow function."),
        ("async (a, a = 1) => 1", .script, true, "Duplicate parameter 'a' not allowed in function with default parameter values."),
        ("/é(/", .script, false, "Invalid regular expression: missing )"),
        ("/é[b-a]/u", .script, false, "Invalid regular expression: range out of order in character class"),
        ("/😀{2,1}/", .script, false, "Invalid regular expression: numbers out of order in {} quantifier"),
        ("/(?<é>.)\\k<é>/", .script, false, ""),
        ("/[😀-a]/u", .script, false, "Invalid regular expression: range out of order in character class"),
        ("({\"__proto__\": 1, '__proto__': 2})", .script, true, "Attempted to redefine __proto__ property."),
        ("({\"\\u005f_proto__\": 1, __proto__: 2})", .script, true, "Attempted to redefine __proto__ property."),
        ("({__proto__: 1, get __proto__(){}})", .script, true, ""),
        ("({__proto__: 1, ...x, __proto__: 2})", .script, true, "Attempted to redefine __proto__ property."),
        ("({__proto__: 1, a: {__proto__: 2}})", .script, true, ""),
        ("function f(a, a) {'use strict'}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function f(a, a) {\"use\\x20strict\"}", .script, true, ""),
        ("function f(a, a) {(\"use strict\")}", .script, true, ""),
        ("function f(a, a) {\"a\"; \"use strict\"}", .script, true, "Invalid parameters or function name in strict mode."),
        ("function f(a, a) {x; \"use strict\"}", .script, true, ""),
        ("\"use strict\"; function eval() {}", .script, true, "'eval' is not a valid function name in strict mode."),
        ("function f() {\"use strict\"; function g(a, a) {}}", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("function f() {\"use strict\"} function g(a, a) {}", .script, true, ""),
        ("function g(a, a) {} \"use strict\";", .script, true, ""),
        ("class C { constructor(a, a) {} }", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("class C { static m(a, a) {} }", .script, true, "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("x = function eval() {\"use strict\"}", .script, true, "'eval' is not a valid function name in strict mode."),
        ("({ set eval(a) {\"use strict\"} })", .script, true, ""),
        ("(function arguments() {\"use strict\"; })", .script, true, "'arguments' is not a valid function name in strict mode."),
        ("{ let a; } { let a; }", .script, false, ""),
        ("let a; { let a; }", .script, false, ""),
        ("{ async function a(){} async function a(){} }", .script, true, "Cannot declare an async function that shadows a let/const/class/function variable 'a'."),
        ("{ function* a(){} function* a(){} }", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("\"use strict\"; label: function a(){}", .script, true, "Function declarations are only allowed inside blocks or switch statements in strict mode."),
        ("export default function(){} let a;", .module, true, ""),
        ("export default function a(){} function a(){}", .module, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("export function a(){} let a;", .module, true, "Cannot declare a let variable twice: 'a'."),
        ("{ let a; async function a(){} }", .script, true, "Cannot declare an async function that shadows a let/const/class/function variable 'a'."),
        ("let a; async function a(){}", .script, true, "Cannot declare an async function that shadows a let/const/class/function variable 'a'."),
        ("{ async function* a(){} async function* a(){} }", .script, true, "Cannot declare an async function that shadows a let/const/class/function variable 'a'."),
        ("{ function a(){} async function a(){} }", .script, true, "Cannot declare an async function that shadows a let/const/class/function variable 'a'."),
        ("let a; function* a(){}", .script, true, "Cannot declare a function that shadows a let/const/class/function variable 'a'."),
        ("let a; async function a(){}", .module, true, "Cannot declare an async function that shadows a let/const/class/function variable 'a'."),
        ("function f(a){ let b; async function b(){} }", .script, true, "Cannot declare an async function that shadows a let/const/class/function variable 'b'."),
    ]
}
