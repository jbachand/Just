// DynamicScopeTests.swift — PARSE-12: eval sites, `with`, var objects, marks and forced captures
// (Compiler/DynamicScope*.swift). Snippets are described as text and compared.

import XCTest
import Foundation
@testable import Just

final class DynamicScopeTests: XCTestCase {
    var heap: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        heap = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(heap) }

    /// Parse + analyze, call `body` while the source and AST are alive.
    func with<T>(_ src: String, _ kind: ProgramKind = .script, strict: Bool = false,
                 _ body: (DynView) -> T) -> T? {
        let bytes = Array(src.utf8)
        var o = JustCompileOptions()
        o.kind = kind; o.strict = strict
        return bytes.withUnsafeBufferPointer { b -> T? in
            let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
            guard let ast = try? JustParser.parse(source: b, atoms: atoms, options: o) else { return nil }
            let d = JustDynamicScopes.analyze(ast: ast, atoms: atoms)
            return body(DynView(d))
        }
    }

    /// Text views over a `JustDynamicScopes` (atoms are named through the identifier nodes of the AST).
    struct DynView {
        let d: JustDynamicScopes
        var names: [Int32: String] = [:]
        init(_ d: JustDynamicScopes) {
            self.d = d
            names[Int32(bitPattern: d.atoms.arguments)] = "arguments"
            for i in 1..<max(d.ast.nodes.count, 1) {
                let n = d.ast.nodes[i]
                if n.kind == .identifier || n.kind == .privateName { names[n.a] = d.ast.text(NodeID(i)) }
            }
        }
        func name(_ a: Int32) -> String { names[a] ?? "?\(a)" }
        func item(_ it: DynItem) -> String {
            let b = d.bindings[Int(it.binding)]
            let n: String
            switch b.kind {
            case .withObject: n = "<with>"
            case .varObject: n = "<var>"
            case .argVarObject: n = "<argvar>"
            default: n = name(it.name)
            }
            return "\(n)/\(it.region)" + (it.flags & DynItemFlag.outside != 0 ? "^" : "")
        }
        /// Items of site `i` as "name/region" (`^` = owned by an enclosing function).
        func items(_ i: Int = 0) -> String { d.siteItems(d.sites[i]).map { item($0) }.joined(separator: " ") }
        func site(_ i: Int = 0) -> DynSite { d.sites[i] }
        /// Names of the marked bindings.
        func marked() -> String {
            d.bindings.enumerated().filter { $0.element.flags & DBF.marked != 0 && $0.element.name != 0 }
                .map { name($0.element.name) }.sorted().joined(separator: " ")
        }
        func fallbacks() -> String {
            d.bindings.filter { $0.flags & DBF.withFallback != 0 && $0.name != 0 }.map { name($0.name) }.sorted().joined(separator: " ")
        }
        func captures(_ fn: Int) -> String {
            d.forcedCaptures(fn).map { b in
                let bd = d.bindings[Int(b)]
                return bd.name != 0 ? name(bd.name) : "<obj>"
            }.sorted().joined(separator: " ")
        }
        func flags(_ fn: Int) -> String {
            let f = d.funcs[fn].flags
            let t: [(UInt32, String)] = [(DYF.hasDirectEval, "eval"), (DYF.subtreeHasEval, "subEval"), (DYF.hasWith, "with"),
                (DYF.subtreeHasWith, "subWith"), (DYF.needsVarObject, "var"), (DYF.needsArgVarObject, "argvar"),
                (DYF.evalNeedsThis, "this"), (DYF.evalNeedsArguments, "args"), (DYF.evalNeedsNewTarget, "nt"),
                (DYF.evalNeedsSuper, "super"), (DYF.strict, "strict")]
            return t.filter { f & $0.0 != 0 }.map { $0.1 }.joined(separator: " ")
        }
        func ref(_ text: String, occurrence: Int = 0) -> String? {
            var k = 0
            for r in d.refs where d.ast.text(r.node) == text {
                if k == occurrence { return hops(r) }
                k += 1
            }
            return nil
        }
        func hops(_ r: DynRef) -> String {
            let hs = d.hops[Int(r.hopStart) ..< Int(r.hopStart + r.hopCount)].map { h -> String in
                switch d.bindings[Int(h)].kind { case .withObject: return "with"; case .varObject: return "var"; default: return "argvar" }
            }.joined(separator: ",")
            return hs + "->" + (r.binding >= 0 ? name(d.bindings[Int(r.binding)].name) : "global")
        }
    }

    // MARK: Cases

    func testNoDynamicScopeIsEmpty() {
        XCTAssertEqual(with("function f(a){ return a + g(a) } var o = { eval: 1 }; o.eval(2); (0, eval)(1); eval?.(2)") { $0.d.isEmpty }, true)
    }

    func testDirectEvalForms() {
        XCTAssertEqual(with("eval('1')") { $0.d.sites.count }, 1)
        XCTAssertEqual(with("(eval)('1')") { $0.d.sites.count }, 1)           // jsc: direct
        XCTAssertEqual(with("eval()") { $0.d.sites.count }, 1)
        XCTAssertEqual(with("eval(...a)") { $0.site().flags & DynSiteFlag.spreadArgs != 0 }, true)
        XCTAssertEqual(with("eval?.('1')") { $0.d.isEmpty }, true)             // jsc: indirect
        XCTAssertEqual(with("(0, eval)('1')") { $0.d.isEmpty }, true)
        XCTAssertEqual(with("eval`1`") { $0.d.isEmpty }, true)
        XCTAssertEqual(with("a.eval('1')") { $0.d.isEmpty }, true)
        XCTAssertEqual(with("function f(){ eval(eval('1')) }") { $0.d.sites.count }, 2)
    }

    func testItemsInnermostFirstShadowedDropped() {
        let r = with("function f(a, b){ var c; { let d; eval('x') } }") { $0.items() }
        XCTAssertEqual(r, "d/0 a/1 b/1 arguments/1 c/1 <var>/1")
        // the inner `a` shadows the outer one
        let s = with("function f(a){ function g(a){ eval('x') } }") { $0.items() }
        XCTAssertEqual(s, "a/1 arguments/1 <var>/1 g/2^")
    }

    func testOuterBindingsAreMarkedAndCaptured() {
        let src = "function f(x){ let y; function g(){ function h(){ eval('x') } } }"
        XCTAssertEqual(with(src) { $0.items() }, "arguments/1 <var>/1 h/2^ x/2^ y/2^ g/2^")
        XCTAssertEqual(with(src) { [$0.captures(1), $0.captures(2), $0.captures(3)] }, ["", "g x y", "g h x y"])
    }

    func testRegionsLexicalTopLevelAndBlocks() {
        let r = with("function f(){ let a; var b; { const c = 1; eval('x') } }") { $0.items() }
        XCTAssertEqual(r, "c/0 arguments/1 b/1 a/0 <var>/1")
    }

    func testStrictFunctionNeedsNoVarObject() {
        XCTAssertEqual(with("function f(){ 'use strict'; eval('1') }") { $0.flags(1) }, "eval subEval this args nt strict")
        XCTAssertEqual(with("function f(){ eval('1') }") { $0.flags(1) }, "eval subEval var this args nt")
        XCTAssertEqual(with("function f(){ eval('1') }") { $0.site().varEnv }, .functionBody)
        XCTAssertEqual(with("function f(){ 'use strict'; eval('1') }") { $0.site().varEnv }, .own)
        XCTAssertEqual(with("eval('1')") { $0.site().varEnv }, .global)
        XCTAssertEqual(with("'use strict'; eval('1')") { $0.site().varEnv }, .own)
        XCTAssertEqual(with("class C { m(){ eval('1') } }") { $0.site().varEnv }, .own)
    }

    func testEvalInParametersUsesArgVarObject() {
        let src = "function f(a = eval('var z = 1')){ eval('2') }"
        XCTAssertEqual(with(src) { $0.flags(1) }, "eval subEval var argvar this args nt")
        XCTAssertEqual(with(src) { $0.site(0).varEnv }, .parameters)
        XCTAssertEqual(with(src) { $0.site(1).varEnv }, .functionBody)
        // from the parameters the parameter scope is region 0, from the body it is outside the variable environment
        XCTAssertEqual(with(src) { $0.items(0) }, "a/0 arguments/0 <argvar>/1")
        XCTAssertEqual(with(src) { $0.items(1) }, "<var>/1 a/2 arguments/2 <argvar>/1")
    }

    func testNamedFunctionExpressionNameIsOutside() {
        XCTAssertEqual(with("var g = function h(a){ eval('1') }") { $0.items() }, "a/1 arguments/1 <var>/1 h/2")
    }

    func testArrowChainKeepsThisAndArgumentsOfTheOuterFunction() {
        let src = "function f(){ return () => () => eval('this') }"
        XCTAssertEqual(with(src) { [$0.flags(1), $0.flags(2), $0.flags(3)] }, ["subEval this args nt", "subEval this args", "eval subEval var this args"])
        XCTAssertEqual(with(src) { $0.d.ast.funcs[1].flags & FF.usesThis != 0 && $0.d.ast.funcs[3].flags & FF.hasDirectEval != 0 }, true)
        XCTAssertEqual(with("class A extends B { constructor(){ super(); eval('super.x') } m(){ eval('1') } }") { $0.flags(2) }, "eval subEval this args nt super strict")
    }

    func testEvalRootSloppyAndStrict() {
        XCTAssertEqual(with("var a; function b(){} let c; { function d(){} } eval('x')", .eval) {
            [$0.d.evalVarNames.map($0.name).joined(separator: " "), $0.d.evalFuncNames.map($0.name).joined(separator: " "),
             $0.d.evalAnnexBNames.map($0.name).joined(separator: " "), $0.items(0)] }, ["a", "b", "d", "c/0"])
        XCTAssertEqual(with("var a; eval('x')", .eval) { $0.site().varEnv }, .inherited)
        XCTAssertEqual(with("var a; eval('x')", .eval) { $0.site().flags & DynSiteFlag.inheritsCaller != 0 }, true)
        XCTAssertEqual(with("'use strict'; var a; eval('x')", .eval) { [$0.items(0), "\($0.site().varEnv)"] }, ["a/1", "own"])
        XCTAssertEqual(with("var a; function f(){ eval('x') }", .eval) { $0.site().varEnv }, .functionBody)
    }

    func testWithReferencesAndFallbacks() {
        let src = "var g; function f(x){ with (o) { x; g; y = 1; typeof z; delete w; m(); } }"
        with(src) { v in
            XCTAssertEqual(v.ref("x"), "with->x")
            XCTAssertEqual(v.ref("g"), "with->global")
            XCTAssertEqual(v.ref("y"), "with->global")
            XCTAssertEqual(v.ref("m"), "with->global")
            XCTAssertNil(v.ref("o"))            // evaluated outside the with
            XCTAssertEqual(v.fallbacks(), "x")
            XCTAssertEqual(v.flags(1), "with subWith")
            let t = v.d.refs.first { v.d.ast.text($0.node) == "z" }!
            XCTAssertTrue(t.flags & DynRefFlag.typeofOperand != 0)
            XCTAssertTrue(v.d.refs.first { v.d.ast.text($0.node) == "m" }!.flags & DynRefFlag.callee != 0)
        }
    }

    func testWithBodyShadowingAndNestedFunctions() {
        with("function f(){ with (o) { let a = 1; a; function g(){ return b } } }") { v in
            XCTAssertNil(v.ref("a", occurrence: 0))            // declared inside the with body: no object lookup
            XCTAssertEqual(v.ref("b"), "with->global")
            XCTAssertEqual(v.captures(2), "<obj>")             // g carries the with object
            XCTAssertEqual(v.captures(1), "")                  // f owns it
        }
        with("with (o) { var x = 1 }") { v in XCTAssertEqual(v.ref("x"), "with->global") }   // var initialisation goes through the object
    }

    func testVarObjectIsTriedByReferencesPassingIt() {
        with("function f(){ eval('var q'); return q + h } var h") { v in
            XCTAssertEqual(v.ref("q"), "var->global")
            XCTAssertEqual(v.ref("h"), "var->global")
        }
        with("function f(){ var q; eval('1'); return q } ") { v in XCTAssertNil(v.ref("q")) }   // found before the object
        with("function f(){ eval('1'); return function(){ return k } }") { v in
            XCTAssertEqual(v.ref("k"), "var->global")
            XCTAssertEqual(v.captures(2), "<obj>")
        }
    }

    func testPrivateNamesAndFieldInitializers() {
        let src = "class A { #p = 1; static #q; m(){ eval('this.#p') } f = eval('1'); }"
        with(src) { v in
            XCTAssertEqual(v.d.privNames[Int(v.site(0).privStart)...].prefix(Int(v.site(0).privCount)).map { v.name($0) }, ["#p", "#q"])
            XCTAssertEqual(v.d.sites.count, 2)
            XCTAssertTrue(v.site(1).flags & DynSiteFlag.inFieldInit != 0)
            XCTAssertEqual(v.site(1).varEnv, .own)
        }
    }

    func testAnnexBFunctionInBlockIsAVarOfASloppyFunction() {
        XCTAssertEqual(with("function f(){ { function g(){} } eval('1') }") { $0.items() }, "arguments/1 g/1 <var>/1")
        // blocked by an enclosing let of the same name, strict code, generators
        XCTAssertEqual(with("function f(){ { let g; { function g(){} } } eval('1') }") { $0.items() }, "arguments/1 <var>/1")
        XCTAssertEqual(with("function f(){ 'use strict'; { function g(){} } eval('1') }") { $0.items() }, "arguments/1")
    }

    func testCatchSwitchForScopes() {
        XCTAssertEqual(with("function f(){ try {} catch (e) { eval('1') } }") { $0.items() }, "e/0 arguments/1 <var>/1")
        XCTAssertEqual(with("function f(){ for (let i = 0;;) { eval('1') } }") { $0.items() }, "i/0 arguments/1 <var>/1")
        XCTAssertEqual(with("function f(){ switch (1) { case 1: let s; eval('1') } }") { $0.items() }, "s/0 arguments/1 <var>/1")
        XCTAssertEqual(with("function f(){ class C { m(){ eval('1') } } }") { $0.items() }, "arguments/1 C/2^")
    }

    func testScriptGlobalsAreNotItems() {
        XCTAssertEqual(with("var a; let b; function c(){} eval('1')") { $0.items() }, "")
        XCTAssertEqual(with("var a; let b; eval('1')", .module) { $0.items() }, "a/1 b/0")
    }
}
