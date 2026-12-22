// BuiltinsFunction.swift: TEST-04. Port of JeffJSTestRunner.swift groups (FunctionToString 13312 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsFunctionGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("FunctionToString", { $0.runBuiltinsGroup("FunctionToString") { $0.testFunctionToString() } })
        ]
    }
}

extension JustTestRunner {
    /// `Function.prototype.toString` returns the exact source text of every
    /// bytecode function (QuickJS `js_function_toString` reading
    /// `JSFunctionDef.source`). Expected values below were taken from
    /// `/opt/homebrew/bin/qjs` verbatim.
    mutating func testFunctionToString() {
        let (_, ctx) = makeCtx()

        // --- Function declarations / expressions ---------------------------
        evalCheckStr(ctx, "function fts1(){ return 1; } fts1.toString()",
                     expect: "function fts1(){ return 1; }")
        evalCheckBool(ctx, "function fts1b(){ return 1; } fts1b.toString().indexOf('return 1') > 0",
                      expect: true)
        // Whitespace and comments inside the span are preserved verbatim.
        evalCheckStr(ctx, "var fts2 = function   (  a , b ) { /*c*/ return a+b }   ; fts2.toString()",
                     expect: "function   (  a , b ) { /*c*/ return a+b }")
        evalCheckStr(ctx, "var fts3 = function ftsInner(){ /*x*/ }; fts3.toString()",
                     expect: "function ftsInner(){ /*x*/ }")
        evalCheckStr(ctx, "(function*(){yield 1}).toString()", expect: "function*(){yield 1}")
        evalCheckStr(ctx, "(async function foo(){}).toString()", expect: "async function foo(){}")
        evalCheckStr(ctx, "(async function*(){}).toString()", expect: "async function*(){}")
        evalCheckStr(ctx, "function ftsOuter(){ return function ftsIn(){ return 2 } } ftsOuter().toString()",
                     expect: "function ftsIn(){ return 2 }")

        // --- Arrows --------------------------------------------------------
        evalCheckStr(ctx, "(x=>x*2).toString()", expect: "x=>x*2")
        evalCheckStr(ctx, "((a,b)=>{return a}).toString()", expect: "(a,b)=>{return a}")
        evalCheckStr(ctx, "(()=>{}).toString()", expect: "()=>{}")
        evalCheckStr(ctx, "(async (a)=>a).toString()", expect: "async (a)=>a")
        evalCheckStr(ctx, "(([a,b])=>a).toString()", expect: "([a,b])=>a")
        evalCheckStr(ctx, "(function(a = (b)=>b, ...r){}).toString()",
                     expect: "function(a = (b)=>b, ...r){}")
        // The span starts at the parameter list, comments included.
        evalCheckStr(ctx, "var fts4 = (a) /* cmt */ => a; fts4.toString()",
                     expect: "(a) /* cmt */ => a")
        // Nested arrows each keep their own span.
        evalCheckStr(ctx, "var fts5 = a => b => a + b; fts5.toString() + '|' + fts5(1).toString()",
                     expect: "a => b => a + b|b => a + b")

        // --- Object literal methods and accessors --------------------------
        evalCheckStr(ctx, "({ m(){ return 2 } }).m.toString()", expect: "m(){ return 2 }")
        evalCheckStr(ctx, "({ *g(){} }).g.toString()", expect: "*g(){}")
        evalCheckStr(ctx, "({ async am(){} }).am.toString()", expect: "async am(){}")
        evalCheckStr(ctx, "({ ar: ()=>3 }).ar.toString()", expect: "()=>3")
        evalCheckStr(ctx, "({ f: function(){return 9} }).f.toString()", expect: "function(){return 9}")
        evalCheckStr(ctx, "Object.getOwnPropertyDescriptor({ get x(){ return 1 } }, 'x').get.toString()",
                     expect: "get x(){ return 1 }")
        evalCheckStr(ctx, "Object.getOwnPropertyDescriptor({ set y(v){} }, 'y').set.toString()",
                     expect: "set y(v){}")
        evalCheckStr(ctx, "({ ['k'+1](){return 5} }).k1.toString()", expect: "['k'+1](){return 5}")

        // --- Classes -------------------------------------------------------
        // A class constructor stringifies as the whole class definition.
        evalCheckStr(ctx, "(class A { m(){} }).toString()", expect: "class A { m(){} }")
        evalCheckBool(ctx, "(class A2 { m(){} }).toString().indexOf('class A2') === 0", expect: true)
        evalCheckStr(ctx, "class FtsD { constructor(a) { this.a=a } } FtsD.toString()",
                     expect: "class FtsD { constructor(a) { this.a=a } }")
        evalCheckStr(ctx, "class FtsD2 { constructor(a) { this.a=a } } FtsD2.prototype.constructor.toString()",
                     expect: "class FtsD2 { constructor(a) { this.a=a } }")
        evalCheckStr(ctx, "class FtsE extends Object { constructor(){super()} } FtsE.toString()",
                     expect: "class FtsE extends Object { constructor(){super()} }")
        evalCheckStr(ctx, "(class A3 { m(){} }).prototype.m.toString()", expect: "m(){}")
        // `static` is not part of a method's span; `get` / `async` / `*` are.
        evalCheckStr(ctx, "class FtsC { static s(){ return 1 } } FtsC.s.toString()",
                     expect: "s(){ return 1 }")
        evalCheckStr(ctx, "class FtsC2 { async *ag(){} } FtsC2.prototype.ag.toString()",
                     expect: "async *ag(){}")
        evalCheckStr(ctx, "class FtsC3 { static get sg(){return 2} } Object.getOwnPropertyDescriptor(FtsC3,'sg').get.toString()",
                     expect: "get sg(){return 2}")
        evalCheckStr(ctx, "class FtsC4 { ['c'+'k'](){} } FtsC4.prototype.ck.toString()",
                     expect: "['c'+'k'](){}")

        // --- Native, bound and Function-constructor functions --------------
        evalCheckBool(ctx, "/\\[native code\\]/.test(Function.prototype.toString.call(Math.max))",
                      expect: true)
        evalCheckBool(ctx, "/\\[native code\\]/.test(Function.prototype.toString.call(JSON.parse))",
                      expect: true)
        evalCheckBool(ctx, "function ftsB(){} /\\[native code\\]/.test(ftsB.bind(null).toString())",
                      expect: true)
        // QuickJS synthesizes `function anonymous(<params>\n) {\n<body>\n}`.
        evalCheckStr(ctx, "new Function('a','return a*2').toString()",
                     expect: "function anonymous(a\n) {\nreturn a*2\n}")
        evalCheckBool(ctx, "new Function('a','return a*2').toString().indexOf('return a*2') > 0",
                      expect: true)
        evalCheckStr(ctx, "new Function('a','b','return 1').toString()",
                     expect: "function anonymous(a,b\n) {\nreturn 1\n}")
        evalCheckStr(ctx, "new Function().toString()", expect: "function anonymous(\n) {\n\n}")
        // Round-trips: the synthesized text re-parses to the same function.
        evalCheck(ctx, "eval('(' + new Function('a','return a*2').toString() + ')')(21)", expectInt: 42)
        evalCheck(ctx, "function ftsR(a){ return a + 1; } eval('(' + ftsR.toString() + ')')(41)",
                  expectInt: 42)
        // Indirect eval keeps its own source buffer alive.
        evalCheckStr(ctx, "(0,eval)('(function(){return 42})').toString()",
                     expect: "function(){return 42}")

        // --- Bytecode cache round trip -------------------------------------
        // JeffJS's serializer half (parse -> serialize -> deserialize -> compare source spans / BigInt constants)
        // drives JeffJS internals; Just's code cache tests own that (TEST-11). The JS-visible half stays: the second
        // eval of the same source gives the same text.
        let ftsCache = "(function ftsCache(z){ return z + 5; }).toString() + '|' + ((w)=>w).toString()"
            + " + '|' + (0x1Fn + 1_0n + 123456789012345678901234567890n)"
        for _ in 0..<2 {
            evalCheckStr(ctx, ftsCache, expect: "function ftsCache(z){ return z + 5; }|(w)=>w|123456789012345678901234567931")
        }
    }
}
