// ParserClassTests.swift — PARSE-08: classes. AST shapes (S-expressions) and every error text against the system
// jsc (`testTextsMatchSystemJSC` re-runs jsc on the whole table, parse only). The table avoids constructs owned by
// other packages (function / arrow / object / array / template literals, patterns), so it runs on any base.

import XCTest
import Foundation
@testable import Just

final class ParserClassTests: XCTestCase {
    var heap: JustHeapPtr!

    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    /// Parse `src` as the body of `Function(src)` (jsc's wrapper) or a script; returns (S-expression, error).
    func run(_ src: String, script: Bool = false) -> (String, String?) {
        var out = "", err: String?
        Array(src.utf8).withUnsafeBufferPointer { b in
            var o = JustCompileOptions()
            if !script { o.kind = .functionBody }
            do throws(JustParseError) {
                let ast = try JustParser.parse(source: b, atoms: JustParserAtoms(sink: JustAtomSink(heap: heap)), options: o)
                out = Self.dump(ast, ast.root)
            } catch { err = error.message }
        }
        return (out, err)
    }

    // MARK: S-expressions

    static func dump(_ ast: JustAST, _ id: NodeID) -> String {
        if id == 0 { return "_" }
        let n = ast[id]
        func d(_ x: Int32) -> String { dump(ast, NodeID(x)) }
        func list(_ l: ASTList) -> String { ast.items(l).map { dump(ast, $0) }.joined(separator: " ") }
        switch n.kind {
        case .program: return list(ast.funcs[0].body)
        case .classNode:
            return "(class\(n.op == 0 ? "" : "-expr") \(d(n.a)) \(d(n.b)) ctor=\(n.e) [\(list(ASTList(start: n.c, count: n.d)))])"
        case .classMember:
            let kinds = ["method", "get", "set", "field", "ctor", "static-block", "accessor"]
            let key = n.flags & NF.computed != 0 ? "[\(d(n.a))]" : d(n.a)
            return "(\(n.flags & NF.static != 0 ? "static " : "")\(kinds[Int(n.op)]) \(key) \(d(n.b)))"
        case .function:
            let f = ast.funcs[Int(n.a)]
            var fl = ""
            for (bit, name) in [(FF.async, "async"), (FF.generator, "gen"), (FF.derived, "derived"), (FF.simpleParams, "simple")]
                where f.flags & bit != 0 { fl += " " + name }
            return "(fn k\(f.kind) len=\(f.length)\(fl) (\(list(f.params))) {\(list(f.body))})"
        case .identifier, .numberLit, .stringLit, .bigintLit, .privateName, .thisExpr: return ast.text(id)
        case .exprStmt: return d(n.a) + ";"
        case .returnStmt: return "(return \(d(n.a)))"
        case .assignPattern: return "(= \(d(n.a)) \(d(n.b)))"
        case .rest: return "(... \(d(n.a)))"
        case .member: return "(. \(d(n.a)) \(d(n.b)))"
        case .superExpr: return "super"
        case .binary: return "(bin \(d(n.a)) \(d(n.b)))"
        default: return "<\(n.kind)>"
        }
    }


    /// Source, expected S-expression of the body (a class declaration / expression statement).
    static let shapeCases: [(String, String)] = [
        ("class A {}", "(class A _ ctor=-1 [])"),
        ("class A extends B {}", "(class A B ctor=-1 [])"),
        ("class A { constructor(a, b = 1, ...c) { return a } }", "(class A _ ctor=0 [(ctor constructor (fn k5 len=1 (a (= b 1) (... c)) {(return a)}))])"),
        ("class A extends B { constructor() { super(); this.x } }", "(class A B ctor=0 [(ctor constructor (fn k6 len=0 derived simple () {<superCall>; (. this x);}))])"),
        ("class A { m() {} static n() {} get g() { return 1 } set s(v) {} *gen() {} async am() {} async *ag() {} }", "(class A _ ctor=-1 [(method m (fn k2 len=0 simple () {})) (static method n (fn k2 len=0 simple () {})) (get g (fn k3 len=0 simple () {(return 1)})) (set s (fn k4 len=1 simple (v) {})) (method gen (fn k7 len=0 gen simple () {})) (method am (fn k8 len=0 async simple () {})) (method ag (fn k9 len=0 async gen simple () {}))])"),
        ("class A { x; y = 1; static z = 2; 'k' = 3; 4 = 5; [c] = 6 }", "(class A _ ctor=-1 [(field x _) (field y 1) (static field z 2) (field 'k' 3) (field 4 5) (field [c] 6)])"),
        ("class A { #p = 1; #m() {} get #g() {} static #s; m() { return this.#p } }", "(class A _ ctor=-1 [(field #p 1) (method #m (fn k2 len=0 simple () {})) (get #g (fn k3 len=0 simple () {})) (static field #s _) (method m (fn k2 len=0 simple () {(return (. this #p))}))])"),
        ("class A { static { this.x } static {} }", "(class A _ ctor=-1 [(static static-block _ (fn k12 len=0 simple () {(. this x);})) (static static-block _ (fn k12 len=0 simple () {}))])"),
        ("class A { static static() {} static = 1; get; set; async() {} }", "(class A _ ctor=-1 [(static method static (fn k2 len=0 simple () {})) (field static 1) (field get _) (field set _) (method async (fn k2 len=0 simple () {}))])"),
        ("class A { [k]() {} static [k]() {} get [k]() {} }", "(class A _ ctor=-1 [(method [k] (fn k2 len=0 simple () {})) (static method [k] (fn k2 len=0 simple () {})) (get [k] (fn k3 len=0 simple () {}))])"),
        ("class A { ; ; m() {} ; }", "(class A _ ctor=-1 [(method m (fn k2 len=0 simple () {}))])"),
        ("class A { static async *[k](a) {} }", "(class A _ ctor=-1 [(static method [k] (fn k9 len=1 async gen simple (a) {}))])"),
    ]

    func testShapes() {
        for (src, want) in Self.shapeCases {
            let (out, err) = run(src)
            XCTAssertNil(err, src)
            XCTAssertEqual(out, want, src)
        }
    }

    /// (source as the body of `Function(src)`, expected message; "" = no error). All verified against the system jsc.
    static let errorCases: [(String, String)] = [
        ("class {}", "Class statements must have a name."),
        ("class A extends B {}", ""),
        ("class A { constructor(){} constructor(){} }", "Cannot declare multiple constructors in a single class."),
        ("class A { get constructor(){} }", "Cannot declare a getter or setter named 'constructor'."),
        ("class A { set constructor(v){} }", "Cannot declare a getter or setter named 'constructor'."),
        ("class A { *constructor(){} }", "Cannot declare a generator method named 'constructor'."),
        ("class A { async constructor(){} }", "Cannot declare an async method named 'constructor'."),
        ("class A { async *constructor(){} }", "Cannot declare an async generator method named 'constructor'."),
        ("class A { static prototype(){} }", "Cannot declare a static method named 'prototype'."),
        ("class A { static get prototype(){} }", "Cannot declare a static method named 'prototype'."),
        ("class A { static prototype = 1 }", "Cannot declare a static field named 'prototype'."),
        ("class A { static 'prototype' = 1 }", "Cannot declare a static field named 'prototype'."),
        ("class A { 'constructor' = 1 }", "Cannot declare class field named 'constructor'."),
        ("class A { static constructor = 1 }", "Cannot declare class field named 'constructor'."),
        ("class A { #constructor }", "Cannot declare private class field named '#constructor'."),
        ("class A { #constructor(){} }", "Cannot declare a private method named '#constructor'."),
        ("class A { #a; #a }", "Cannot declare private field twice."),
        ("class A { #a; #a(){} }", "Cannot declare private method twice."),
        ("class A { get #a(){} set #a(v){} }", ""),
        ("class A { get #a(){} get #a(){} }", "Declared private setter with an already used name."),
        ("class A { static get #a(){} set #a(v){} }", "Cannot declare a private non-static setter if there is a static private getter with used name."),
        ("class A { get #a(){} static set #a(v){} }", "Cannot declare a private static setter if there is a non-static private getter with used name."),
        ("class A { foo(){ this.#b } }", "Cannot reference undeclared private names: \"#b\""),
        ("class A { foo(){ this.#a } #a }", ""),
        ("class A { foo(){ delete this.#a } #a }", "Cannot delete private field #a."),
        ("class A { foo(){ delete (this.#a) } #a }", "Cannot delete private field #a."),
        ("class A { foo(){ #a in this } #a }", ""),
        ("class A { foo(){ #b in this } }", "Cannot reference undeclared private names: \"#b\""),
        ("class A { foo(){ #a } #a }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; foo(){ class B { #a; x = this.#a } } }", ""),
        ("class A extends (class { #x }) { foo(){ this.#x } }", "Cannot reference undeclared private names: \"#x\""),
        ("class A { static { } }", ""),
        ("class A { static { await } }", "Unexpected identifier 'await'. Cannot use 'await' within static block."),
        ("class A { static { var await } }", "Cannot use 'await' as a variable name in a static block."),
        ("class A { static { arguments } }", "Cannot use 'arguments' as an identifier in static block."),
        ("class A { static { return } }", "Return statements are only valid inside functions."),
        ("class A { static { super() } }", "super is not valid in this context."),
        ("class A { static { super.x } }", ""),
        ("class A { static { yield } }", "Unexpected keyword 'yield'. Cannot use 'yield' within static block."),
        ("class A { static { break } }", "'break' cannot cross static block boundary."),
        ("class A { static async { } }", "Unexpected token '{'. Cannot parse static block without 'static'."),
        ("class A { static async *{ } }", "Unexpected token '{'. Cannot parse static block without 'static'."),
        ("class A { constructor(){ super() } }", "super is not valid in this context."),
        ("class A extends B { constructor(){ super() } }", ""),
        ("class A extends B { foo(){ super() } }", "super is not valid in this context."),
        ("class A { foo(){ super.x } }", ""),
        ("class A { static x = new.target }", ""),
        ("class A { [await 1] }", "Unexpected number '1'. Expected ']' to end a computed property name."),
        ("class A { x\n y }", ""),
        ("class A { x y }", "Unexpected identifier 'y'. Expected a ';' following a class field."),
        ("class A { x\n = 1 }", ""),
        ("class A { get\n x(){} }", ""),
        ("class A { get\n x }", "Unexpected token '}'. Expected a parameter list for getter definition."),
        ("class A { get; set; static; async }", "Unexpected token '}'"),
        ("class A { static\n x }", ""),
        ("class A { async\n x(){} }", ""),
        ("class A { async\n x }", ""),
        ("class A { static static(){} }", ""),
        ("class A { static static }", ""),
        ("class A { static async *x(){} }", ""),
        ("class A { *x(){} }", ""),
        ("class A { * x }", "Unexpected token '}'. Expected an opening '(' before a generator method's parameter list."),
        ("class A { get x }", "Unexpected token '}'. Expected a parameter list for getter definition."),
        ("class A { get *x(){} }", "Unexpected token '*'. Expected a ';' following a class field."),
        ("class A { get x(a){} }", "Unexpected identifier 'a'. getter functions must have no parameters."),
        ("class A { set x(){} }", "Unexpected token ')'. setter functions must have one parameter."),
        ("class A { set x(a,b){} }", "Unexpected token ','. setter functions must have one parameter."),
        ("class A { set x(...a){} }", "Unexpected token '...'. Expected a parameter pattern or a ')' in parameter list."),
        ("class A { set x(a=1){} }", ""),
        ("class A { foo(a,a){} }", "Cannot declare a parameter named 'a' in strict mode as it has already been declared."),
        ("class A { foo(a){ 'use strict' } }", ""),
        ("class A { foo(a=1){ 'use strict' } }", "'use strict' directive not allowed inside a function with a non-simple parameter list."),
        ("class A { foo(){ var yield } }", "Cannot use 'yield' as a variable name in strict mode."),
        ("class A { foo(){ var let } }", "Cannot use 'let' as a variable name in strict mode."),
        ("class A { foo(){ with(a){} } }", "'with' statements are not valid in strict mode."),
        ("class A { foo(){ 010 } }", "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("class A { foo(eval){} }", "Cannot destructure to a parameter name 'eval' in strict mode."),
        ("class A { foo(){ var package } }", "Cannot use the reserved word 'package' as a variable name in strict mode."),
        ("class A { 'x' = 1; 1 = 2; 0x10 = 3; 1n = 2; [a] = 3 }", ""),
        ("class A { 1(){} 'a b'(){} [x](){} 1n(){} }", ""),
        ("class A { accessor x }", "Unexpected identifier 'x'. Expected a ';' following a class field."),
        ("class A { static accessor x }", "Unexpected identifier 'x'. Expected a ';' following a class field."),
        ("class A { ; ; }", ""),
        ("class A { , }", "Unexpected token ','"),
        ("class A { static x = 1, y }", "Unexpected token ','. Expected a ';' following a class field."),
        ("class A { foo() }", "Unexpected token '}'. Expected an opening '{' at the start of a method body."),
        ("class A { foo(){}() }", "Unexpected token '('"),
        ("class A { #a = 1; foo(){ this.#a = 2; this?.#a; this.#a++ } }", ""),
        ("class A { foo(){ super.#a } #a }", "Unexpected private name #a. Cannot access private names from super."),
        ("class A { foo(){ a?.#b } }", "Cannot reference undeclared private names: \"#b\""),
        ("class A { #a; foo(){ a?.#a } }", ""),
        ("class A { #a; foo(){ #a } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; foo(){ #a + 1 in x } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; foo(){ 1 + #a in x } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; foo(){ (#a) in x } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; foo(){ #a in #a in x } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; foo(){ #a in x in y } }", ""),
        ("class A { #a; foo(){ #a = 1 } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A extends B, C {}", "Unexpected token ','. Expected opening '{' at the start of a class body."),
        ("class A extends a = b {}", "Unexpected token '='. Expected opening '{' at the start of a class body."),
        ("class A extends a ? b : c {}", "Unexpected token '?'. Expected opening '{' at the start of a class body."),
        ("class A extends (a, b) {}", ""),
        ("class A extends a.b {}", ""),
        ("class A extends a() {}", ""),
        ("class A extends new B {}", ""),
        ("class A extends class {} {}", ""),
        ("class A extends -a {}", "Unexpected token '-'"),
        ("class A extends a++ {}", "Unexpected token '++'. Expected opening '{' at the start of a class body."),
        ("class yield {}", "Cannot use 'yield' as a class name in strict mode."),
        ("class let {}", "Cannot use 'let' as a class name in strict mode."),
        ("class static {}", "Cannot use the reserved word 'static' as a class name in strict mode."),
        ("class await {}", ""),
        ("class eval {}", "Unexpected token '{'. 'eval' is not a valid class name."),
        ("class arguments {}", "Unexpected token '{'. 'arguments' is not a valid class name."),
        ("class A extends B { constructor(){ super(); } foo(){} }", ""),
        ("class implements {}", "Cannot use the reserved word 'implements' as a class name in strict mode."),
        ("class enum {}", "Cannot use the reserved word 'enum' as a class name."),
        ("class if {}", "Cannot use the keyword 'if' as a class name."),
        ("class A { if(){} else = 1; class(){} }", ""),
        ("class A { static { class B { static { await } } } }", "Unexpected identifier 'await'. Cannot use 'await' within static block."),
        ("class A { static { class await {} } }", "Cannot use 'await' as a class name within static block."),
        ("class A { static { (await) } }", "The 'await' keyword is disallowed in the IdentifierReference position within static block."),
        ("x = class {}", ""),
        ("x = class A {}", ""),
        ("x = class A extends B {}", ""),
        ("(class {})", ""),
        ("class A { static { this } }", ""),
        ("class A { static async x(){} static async *y(){} static get z(){} }", ""),
        ("class A { async *[x](){} async [x](){} get [x](){} set [x](v){} static [x] = 1 }", ""),
        ("class A { static #a; static #b(){}; static get #c(){}; static async #d(){}; static *#e(){} }", ""),
        ("class A { async get x(){} }", "Unexpected identifier 'x'. Expected an opening '(' before a async method's parameter list."),
        ("class A { get async x(){} }", "Unexpected identifier 'x'. Expected a parameter list for getter definition."),
        ("class A { static get static(){} }", ""),
        ("class A { 'constructor'(){} }", ""),
        ("class A { ['constructor'](){} ['constructor'](){} }", ""),
        ("class A { static constructor(){} static constructor(){} }", ""),
        ("class A { 'use strict'; }", ""),
        ("class A { constructor(){} 'constructor'(){} }", "Cannot declare multiple constructors in a single class."),
        ("class A { #a(){} #a }", "Cannot declare private field twice."),
        ("class A { #a(){} #a(){} }", "Cannot declare private method twice."),
        ("class A { #a; get #a(){} }", "Declared private setter with an already used name."),
        ("class A { get #a(){} #a }", "Cannot declare private field twice."),
        ("class A { get #a(){} #a(){} }", "Cannot declare private method twice."),
        ("class A { #a(){} get #a(){} }", "Declared private setter with an already used name."),
        ("class A { #a(){} set #a(v){} }", "Declared private setter with an already used name."),
        ("class A { get #a(){} get #a(){} }", "Declared private setter with an already used name."),
        ("class A { set #a(v){} set #a(v){} }", "Declared private setter with an already used name."),
        ("class A { set #a(v){} get #a(){} }", ""),
        ("class A { static get #a(){} static set #a(v){} }", ""),
        ("class A { static get #a(){} set #a(v){} }", "Cannot declare a private non-static setter if there is a static private getter with used name."),
        ("class A { get #a(){} static set #a(v){} }", "Cannot declare a private static setter if there is a non-static private getter with used name."),
        ("class A { static set #a(v){} get #a(){} }", "Cannot declare a private non-static getter if there is a static private setter with used name."),
        ("class A { set #a(v){} static get #a(){} }", "Cannot declare a private static getter if there is a non-static private setter with used name."),
        ("class A { static #a; #a }", "Cannot declare private field twice."),
        ("class A { #a; static #a }", "Cannot declare private field twice."),
        ("class A { static #a(){} #a(){} }", "Cannot declare private method twice."),
        ("class A { static get #a(){} get #a(){} }", "Declared private setter with an already used name."),
        ("class A { static set #a(v){} set #a(v){} }", "Declared private setter with an already used name."),
        ("class A { get #a(){} static get #a(){} }", "Declared private setter with an already used name."),
        ("class A { get #a(){} set #a(v){} #a }", "Cannot declare private field twice."),
        ("class A { get #a(){} set #a(v){} get #a(){} }", ""),
        ("class A { get #a(){} set #a(v){} set #a(v){} }", ""),
        ("class A { #a; foo(){ this.#a; this.#b; this.#c } }", "Cannot reference undeclared private names: \"#b\""),
        ("class A { foo(){ this.#c; this.#b } }", "Cannot reference undeclared private names: \"#c\""),
        ("class A { static async *#a(){} static async #b(){} async *#c(){} *#d(){} }", ""),
        ("class A { async #constructor(){} }", "Cannot declare a private method named '#constructor'."),
        ("class A { get #constructor(){} }", "Cannot declare a private accessor named '#constructor'."),
        ("class A { static #constructor; }", "Cannot declare private class field named '#constructor'."),
        ("class A { static #prototype; static #x(){} }", ""),
        ("class A { { } }", "Unexpected token '{'. Cannot parse static block without 'static'."),
        ("class A { async { } }", "Unexpected token '{'. Cannot parse static block without 'static'."),
        ("class A { static x { } }", "Unexpected token '{'. Expected a ';' following a class field."),
        ("class A { 1 }", ""),
        ("class A { (){} }", "Unexpected token '('"),
        ("class A { = 1 }", "Unexpected token '='"),
        ("class A { +x(){} }", "Unexpected token '+'"),
        ("class A { foo(){}", "Unexpected end of script"),
        ("class A { foo(){", "Unexpected end of script"),
        ("class A {", "Unexpected end of script"),
        ("class 1 {}", "Unexpected number '1'"),
        ("class A { static }", "Unexpected token '}'"),
        ("class A { static; }", ""),
        ("class A { static(){} }", ""),
        ("class A { static\n(){} }", ""),
        ("class A { static\n{ } }", ""),
        ("class A { static\n static }", ""),
        ("class A { async }", "Unexpected token '}'"),
        ("class A { async; }", ""),
        ("class A { get }", ""),
        ("class A { get; }", ""),
        ("class A { set; }", ""),
        ("class A { static; }", ""),
        ("class A { get; set; static; }", ""),
        ("class A { async; get }", ""),
        ("class A { static; async }", "Unexpected token '}'"),
        ("class A { get(){} set(){} async(){} static(){} constructor(){} }", ""),
        ("class A { get\n(){} }", ""),
        ("class A { async\n(){} }", ""),
        ("class A { get ['a'](){} }", ""),
        ("class A { get 'a'(){} get 1(){} get 1n(){} }", ""),
        ("class A { get if(){} set class(v){} static get static(){} async *get(){} }", ""),
        ("class A { async static(){} }", ""),
        ("class A { async static x(){} }", "Unexpected identifier 'x'. Expected an opening '(' before a async method's parameter list."),
        ("class A { static async static(){} }", ""),
        ("class A { static get get(){} }", ""),
        ("class A { static *[x](){} }", ""),
        ("class A { foo(...a){} foo(a,){} foo(a,,b){} }", "Unexpected token ','. Expected a parameter pattern or a ')' in parameter list."),
        ("class A { foo(...a,){} }", "Unexpected token ','. Rest parameter should be the last parameter in a function declaration."),
        ("class A { foo(...a, b){} }", "Unexpected token ','. Rest parameter should be the last parameter in a function declaration."),
        ("class A { foo(...a = 1){} }", "Unexpected token '='. Expected a ')' or a ',' after a parameter declaration."),
        ("class A { foo(a b){} }", "Unexpected identifier 'b'. Expected a ')' or a ',' after a parameter declaration."),
        ("class A { foo(a, ){} }", ""),
        ("class A { foo(,){} }", "Unexpected token ','. Expected a parameter pattern or a ')' in parameter list."),
        ("class A { foo(1){} }", "Unexpected number '1'. Expected a parameter pattern or a ')' in parameter list."),
        ("class A { foo(a = yield){} }", "Unexpected keyword 'yield'. Cannot use yield expression out of generator."),
        ("class A { *foo(a = yield){} }", "Unexpected keyword 'yield'. Cannot use yield expression within parameters."),
        ("class A { async foo(a = await 1){} }", "Cannot use 'await' within a parameter default expression."),
        ("class A { async foo(await){} }", "Cannot use 'await' as a parameter name in an async function."),
        ("class A { foo(await){} }", ""),
        ("class A { foo(yield){} }", "Cannot use 'yield' as a parameter name in strict mode."),
        ("class A { *foo(yield){} }", "Cannot use 'yield' as a parameter name in strict mode."),
        ("class A { *foo(){ yield } *bar(){ var yield } }", "Cannot use 'yield' as a variable name in strict mode."),
        ("class A { async foo(){ await 1 } foo(){ var await } }", ""),
        ("class A { foo(){ return } }", ""),
        ("class A { foo(){ new.target } }", ""),
        ("class A { foo(){ break } }", "'break' is only valid inside a switch or loop statement."),
        ("class A { foo(){ super() } }", "super is not valid in this context."),
        ("class A { static x = super.y; static { super.z } }", ""),
        ("class A { static x = this; y = this }", ""),
        ("class A { [arguments] = 1 }", ""),
        ("class A { [arguments](){} }", ""),
        ("class A { static { class B { [arguments]; } } }", "Cannot use 'arguments' as an identifier in static block."),
        ("class A { static { class B { [await] } } }", "The 'await' keyword is disallowed in the IdentifierReference position within static block."),
        ("class A { static { let await } }", "Cannot use 'await' as a lexical variable name in a static block."),
        ("class A { static { try {} catch (await) {} } }", "Cannot use 'await' as identifier within static block."),
        ("class A { static { await; } }", "Unexpected identifier 'await'. Cannot use 'await' within static block."),
        ("class A { static { this.await } }", ""),
        ("class A { static { 'use strict'; 010 } }", "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("class A { static { 'use strict' } }", ""),
        ("class A { static { var x; var x } }", ""),
        ("class A { static { var arguments } }", "Cannot use 'arguments' as an identifier in static block."),
        ("class A { static { for await (x of y) ; } }", "for-await-of can only be used in an async function or async generator."),
        ("class A { static { continue } }", "'continue' cannot cross static block boundary."),
        ("class A { static { continue; } while(1) }", "'continue' cannot cross static block boundary."),
        ("class A { static { this.#x } #x }", ""),
        ("class A { static { #x in A } static #x }", ""),
        ("class A { static #x; static { this.#x } }", ""),
        ("class A { static x = 1 static y = 2 }", "Unexpected use of reserved word 'static' in strict mode. Expected a ';' following a class field."),
        ("class A { static x = 1\n static y = 2 }", ""),
        ("class A { x\n *y(){} }", ""),
        ("class A { x\n [y](){} }", ""),
        ("class A { x\n ['y'] }", ""),
        ("class A { get\n *x(){} }", ""),
        ("class A { static x = 1; static { } static y }", ""),
        ("class A { [a = 1](){} }", ""),
        ("class A { [a, b](){} }", "Unexpected token ','. Expected ']' to end a computed property name."),
        ("class A { [a in b](){} }", ""),
        ("class A { 'a' = 1 }", ""),
        ("class A { 1.5 = 1 }", ""),
        ("class A { .5(){} }", ""),
        ("class A { 010(){} }", "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("class A { '\\\\01'(){} }", ""),
        ("class A { [010](){} }", "Decimal integer literals with a leading zero are forbidden in strict mode"),
        ("class A { foo(){ '\\\\01' } }", ""),
        ("class A { ", "Unexpected end of script"),
        ("class A { foo(){ this.#c; this.#b; this.#c } }", "Cannot reference undeclared private names: \"#c\""),
        ("class A { foo(){ this.#b; this.#c } }", "Cannot reference undeclared private names: \"#b\""),
        ("this.#a", "Cannot reference undeclared private names: \"#a\""),
        ("class A { #a = 1; static { class B { m(){ this.#a } } } }", ""),
        ("class A { m(){ class B { #b; m(){ this.#a; this.#b } } } #a }", ""),
        ("class A extends (class { #x }, this.#x) { }", "Cannot reference undeclared private names: \"#x\""),
        ("class A { [this.#x] = 1; #x }", ""),
        ("class A { static #x; [this.#x] = 1 }", ""),
        ("class A { #x; [(class { m(){ this.#x } })] = 1 }", ""),
        ("class A { #x; foo(){ return class extends (this.#x) {} } }", ""),
        ("class A { foo(){ class B extends this.#x {} } #x }", ""),
        ("class A { foo(){ class B extends this.#x {} } }", "Cannot reference undeclared private names: \"#x\""),
        ("class A { #x; foo(){ class B { [this.#x] = 1 } } }", ""),
        ("class A { #x; foo(){ class B { #x; [this.#x] = 1 } } }", ""),
        ("class A { foo(){ class B { #x; } this.#x } }", "Cannot reference undeclared private names: \"#x\""),
        ("class A { async get(){} }", ""),
        ("class A { async set x(v){} }", "Unexpected identifier 'x'. Expected an opening '(' before a async method's parameter list."),
        ("class A { static get\n x(){} }", ""),
        ("class A { static x }", ""),
        ("class A { get x(){} }", ""),
        ("class A { async x(){} }", ""),
        ("class A { constructor(){} constructor(){} }", "Cannot declare multiple constructors in a single class."),
        ("class A { 'constructor'(){} constructor(){} }", "Cannot declare multiple constructors in a single class."),
        ("class A { 'constructor'(){} }", ""),
        ("class A { static 'prototype'(){} }", "Cannot declare a static method named 'prototype'."),
        ("class A { static prototype(){} }", "Cannot declare a static method named 'prototype'."),
        ("class A { static ['prototype'](){} static prototype }", "Cannot declare a static field named 'prototype'."),
        ("class A { prototype(){} prototype = 1 }", ""),
        ("class A { static 'constructor' = 1 }", "Cannot declare class field named 'constructor'."),
        ("class A { #a; static m(o){ return #a in o } }", ""),
        ("class A { #a; static m(o){ return !(#a in o) } }", ""),
        ("class A { #a; static m(o){ return #a in o in o } }", ""),
        ("class A { #a; static m(o){ return (#a in o) in o } }", ""),
        ("class A { #a; static m(o){ return #a in o && #a in o } }", ""),
        ("class A { #a; static m(o){ return 1 + #a in o } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; static m(o){ return o + #a in o } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A { #a; static m(o){ return #a instanceof o } }", "Bare private name can only be used as the left-hand side of an `in` expression."),
        ("class A extends B { constructor(){ super(); super.x; this.#a } #a }", ""),
        ("class A { static async *[Symbol.iterator](){} }", ""),
        ("class A { static async *#x(){} }", ""),
        ("class A extends B { constructor(...args){ super(...args) } }", ""),
        ("class A { constructor(a, b = 1, ...c){} }", ""),
        ("class A { constructor(){} ; ; foo(){} }", ""),
        ("var a = class A { foo(){ return A } }", ""),
        ("var a = class { }, b = class { }", ""),
        ("class A { }\nclass B { }", ""),
        ("class A { } class B { }", ""),
        ("class A { }.x", "Unexpected token '.'"),
        ("(class A { }).x", ""),
        ("class A { } + 1", ""),
        ("class A { x } ", ""),
        ("class A { static x = 1; static y = this.x }", ""),
        ("let class A {}", "Unexpected keyword 'class'"),
        ("export default class {}", "Unexpected keyword 'export'"),
        ("class A { 'a'(){} \"b\"(){} }", ""),
        ("class A { 0x10(){} 1e3(){} .5(){} 1_0(){} }", ""),
        ("class A { get 1n(){} }", ""),
        ("class A { get [x]; }", "Unexpected token ';'. Expected a parameter list for getter definition."),
        ("class A { static get; static set; static async; }", ""),
        ("class A { static get = 1; static set = 2; static async = 3 }", ""),
        ("class A { get\n x(){ } set\n x(v){ } }", ""),
        ("class A { static\n get x(){ } }", ""),
        ("class A extends B { 'constructor'(){ super() } }", ""),
        ("class A { foo(){}\n bar(){} }", ""),
        ("class A { foo(){} bar(){} ; }", ""),
        ("class A { static *[Symbol.iterator](){} }", ""),
        ("class A { set #x(v){} get #x(){} static #y; }", ""),
        ("class A { #x\n #y }", ""),
        ("class A { #x #y }", "Unexpected private name #y. Expected a ';' following a class field."),
        ("class A { #x = 1\n #y = 2 }", ""),
        ("class A { # x }", "Invalid character: '#'"),
        ("class A { #a }", ""),
        ("class A { #a; foo(){ this.#a } }", ""),
        ("class A { #a; foo(){ this.# a } }", "Invalid character: '#'"),
        ("class A { static { } static { } }", ""),
        ("class A { static {} ; static {} }", ""),
        ("class A { static { var x = 1; let y = 2; const z = 3 } }", ""),
        ("class A { static { class B {} } }", ""),
        ("class A { static { try { } catch (e) { } } }", ""),
        ("class A { static { super.x = 1 } }", ""),
        ("class A { static { new.target } }", ""),
        ("class A { static { this.x = 1 } }", ""),
        ("class A { static { await\n 1 } }", "Unexpected identifier 'await'. Cannot use 'await' within static block."),
        ("class A { static\n{ } }", ""),
        ("class A { static { } foo(){} }", ""),
    ]

    func testErrorTexts() {
        for (src, want) in Self.errorCases {
            XCTAssertEqual(run(src).1 ?? "", want, src.debugDescription)
        }
    }

    /// Texts JSC does not produce inside `Function(…)` (a script has no wrapper), and Just-only decisions.
    func testScriptTexts() {
        XCTAssertEqual(run("class A", script: true).1, "Unexpected end of script")
        XCTAssertEqual(run("class", script: true).1, "Unexpected end of script")
        // Undeclared private names outside any class are reported at the end of the program.
        XCTAssertEqual(run("this.#a", script: true).1, "Cannot reference undeclared private names: \"#a\"")
        XCTAssertEqual(run("class C {} new C().#x", script: true).1, "Cannot reference undeclared private names: \"#x\"")
        XCTAssertEqual(run("class C extends (this.#foo) { #foo }", script: true).1, "Cannot reference undeclared private names: \"#foo\"")
        XCTAssertNil(run("class C { #foo; m() { class D { m(o) { return o.#foo } } } }", script: true).1)
    }

    /// The whole table against the real JavaScriptCore (parse only: nothing is run).
    func testTextsMatchSystemJSC() throws {
        let jsc = LexerErrorTextTests.jsc
        guard FileManager.default.isExecutableFile(atPath: jsc) else { throw XCTSkip("no system jsc") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parser-class-jsc-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func lit(_ s: String) -> String { "\"" + s.utf16.map { String(format: "\\u%04x", $0) }.joined() + "\"" }
        var js = "function m(e) { var s = String(e); return /^SyntaxError: /.test(s) ? s.slice(13).replace(/:\\d+$/, '') : 'no error'; }\n"
        for (src, _) in Self.errorCases {
            js += "try { Function(\(lit(src))); print('\"no error\"') } catch (e) { print(JSON.stringify(m(e))) }\n"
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
        for (i, (src, want)) in Self.errorCases.enumerated() where i < lines.count {
            let got = (try? JSONDecoder().decode(String.self, from: Data(lines[i].utf8))) ?? lines[i]
            XCTAssertEqual(got, want.isEmpty ? "no error" : want, "jsc on \(src.debugDescription)")
        }
    }
}
