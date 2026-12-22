// EmitClassTests.swift — PARSE-19 (Compiler/EmitClass*.swift, VM/Classes.swift): class declarations / expressions,
// base + derived constructors (explicit and synthesized), methods / accessors / statics, instance + static fields,
// private methods / fields / accessors (brands), static blocks, `super.x` / `super(...)` (also from arrows), home
// objects, `new.target`, the derived-constructor `this` TDZ, through the new front end. Every expected value / error
// text was produced by the system jsc (/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc) on
// the same source (error texts: jsc's message before its " (evaluating ...)" suffix, which CORE-09 appends).

import XCTest
@testable import Just

final class EmitClassTests: XCTestCase {
    private let emit = EmitTests()

    /// (source, jsc result)
    static let cases: [(String, String)] = [
        ("class A { constructor(x){ this.x = x } get() { return this.x } }; new A(5).get()", "5"),
        ("class A { m(){ return 1 } }; class B extends A { m(){ return super.m() + 10 } }; new B().m()", "11"),
        ("class A { constructor(a){ this.a = a } }; class B extends A { constructor(){ super(7); this.b = 1 } }; var b = new B(); b.a + b.b", "8"),
        ("class A { constructor(a){ this.a = a } }; class B extends A {}; new B(3).a", "3"),
        ("class A { x = 1; y = this.x + 1 }; var a = new A(); a.x * 10 + a.y", "12"),
        ("class A { #x = 4; get(){ return this.#x } set(v){ this.#x = v } }; var a = new A(); a.set(9); a.get()", "9"),
        ("class A { #m(){ return 3 } call(){ return this.#m() } }; new A().call()", "3"),
        ("class A { static s = 5; static t = A.s + 1 }; A.t", "6"),
        ("class A { static #c = 2; static g(){ return A.#c } }; A.g()", "2"),
        ("class A { static { this.q = 8 } }; A.q", "8"),
        ("class A { get v(){ return 2 } set v(x){ this.w = x } }; var a = new A(); a.v = 5; a.v * 10 + a.w", "25"),
        ("class A { static m(){ return 4 } }; class B extends A { static m(){ return super.m() * 2 } }; B.m()", "8"),
        ("class A {}; class B extends A { constructor(){ super(); return {k: 3} } }; new B().k", "3"),
        ("class A {}; class B extends A { constructor(){ var f = () => super(); f(); this.z = 1 } }; new B().z", "1"),
        ("class A { constructor(){ this.t = new.target === B } }; class B extends A {}; new B().t", "true"),
        ("function F(){ return new.target === F }; new F()", "[object Object]"),
        ("function F(){ return new.target === undefined }; F()", "true"),
        ("class A { #x = 1; static has(o){ return #x in o } }; A.has(new A()) && !A.has({})", "true"),
        ("var C = class { m(){ return 6 } }; new C().m()", "6"),
        ("class A { #x = 0; inc(){ return ++this.#x } }; var a = new A(); a.inc(); a.inc()", "2"),
        ("class A { #x = 5; f(){ this.#x += 3; return this.#x } }; new A().f()", "8"),
        ("class A { #x = 5; f(){ var o = this.#x++; return o * 100 + this.#x } }; new A().f()", "506"),
        ("class A { x = 1 }; class B extends A { y = this.x + 1 }; new B().y", "2"),
        ("class A { constructor(){ this.n = 1 } }; class B extends A { constructor(){ super(); this.n += 1 } }; class C extends B {}; new C().n", "2"),
        ("class A {}; A.prototype.constructor === A", "true"),
        ("class A { m(){ return () => this.v } }; var a = new A(); a.v = 4; a.m()()", "4"),
        ("class A { static f = () => this }; A.f() === A", "true"),
        ("class A { a = () => this }; var o = new A(); o.a() === o", "true"),
        ("var n = 0; class A { [n++] = n++; [n++] = n++ }; var a = new A(); n", "4"),
        ("class A { get #g(){ return 11 } r(){ return this.#g } }; new A().r()", "11"),
        ("class A { set #s(v){ this.o = v } w(){ this.#s = 4; return this.o } }; new A().w()", "4"),
        ("class A { static #m(){ return 2 } static c(){ return this.#m() } }; A.c()", "2"),
        ("class A { constructor(){ this.c = 1 } }; class B extends A { constructor(...a){ super(...a); } }; new B().c", "1"),
        ("var x = 1; { class X { static v = x } x = X.v + 1 }; x", "2"),
        ("class A { foo(){ return 1 } }; class B extends A { foo(){ return 2 } bar(){ return super.foo() } }; new B().bar()", "1"),
        ("class A { x = 1 }; class B extends A { constructor(){ super(); super.y = 5 } }; new B().y", "5"),
        ("function f(){ class C { m(){ return 3 } }; return C }; new (f())().m() + new (f())().m()", "6"),
        ("class A { static name2(){ return 1 } }; A.name2()", "1"),
        ("class A { #a = 1; #b = 2; s(){ return this.#a + this.#b } }; new A().s()", "3"),
        ("class A { static async m(){ return 1 } }; 1", "1"),
        ("class A { *g(){ yield 3 } }; new A().g().next().value", "3"),
        ("class P { get k(){ return 7 } }; class A extends P { m(){ return () => super.k } }; new A().m()()", "7"),
        ("class P { k(){ return this.v } }; class A extends P { constructor(){ super(); this.v = 3 } m(){ return () => () => super.k() } }; new A().m()()()", "3"),
        ("class P { constructor(x){ this.x = x } }; class A extends P { constructor(){ var f = () => { super(4); return () => this.x }; var g = f(); this.g = g } }; new A().g()", "4"),
        ("class A { static #x = 1; static { this.y = A.#x + 1 } }; A.y", "2"),
        ("class P { set v(x){ this.w = x } }; class A extends P { f(){ super.v = 9; return this.w } }; new A().f()", "9"),
        ("class P {}; P.prototype.n = 2; class A extends P { f(){ super.n += 1; return this.n * 10 + super.n } }; new A().f()", "32"),
        ("class A { static m(){ return this === A } }; A.m()", "true"),
        ("class A { constructor(){ this.k = 1 } }; var B = class extends A { constructor(){ super(); this.k++ } }; new B().k", "2"),
        ("class A { #x = 1; static eq(a, b){ return a.#x === b.#x } }; A.eq(new A(), new A())", "true"),
    ]

    static let errors: [(String, String)] = [
        ("class A {}; A()", "TypeError: Cannot call a class constructor A without |new|"),
        ("var A = class {}; A()", "TypeError: Cannot call a class constructor without |new|"),
        ("class A {}; class B extends A { constructor(){ this.x = 1; super() } }; new B()", "ReferenceError: 'super()' must be called in derived constructor before accessing |this| or returning non-object."),
        ("class A {}; class B extends A { constructor(){ } }; new B()", "ReferenceError: 'super()' must be called in derived constructor before accessing |this| or returning non-object."),
        ("class A {}; class B extends A { constructor(){ super(); super() } }; new B()", "ReferenceError: 'super()' can't be called more than once in a constructor."),
        ("class A {}; class B extends A { constructor(){ super(); return 1 } }; new B()", "TypeError: Cannot return a non-object type in the constructor of a derived class B."),
        ("class B extends 1 {}", "TypeError: The superclass is not a constructor."),
        ("function F(){}; F.prototype = 1; class B extends F {}", "TypeError: The value of the superclass's prototype property is not an object or null."),
        ("class A { #x = 1; static g(o){ return o.#x } }; A.g({})", "TypeError: Cannot access invalid private field"),
        ("class A { #x = 1; static s(o){ o.#x = 2 } }; A.s({})", "TypeError: Cannot access invalid private field"),
        ("class A { #m(){} constructor(){ this.#m = 1 } }; new A()", "TypeError: Trying to access an undefined private setter"),
        ("class A { #m(){} static g(o){ return o.#m } }; A.g({})", "TypeError: Cannot access private method or acessor"),
        ("class A { get #a(){ return 1 } constructor(){ this.#a = 1 } }; new A()", "TypeError: Trying to access an undefined private setter"),
        ("class A { set #a(v){} constructor(){ return this.#a } }; new A()", "TypeError: Trying to access an undefined private getter"),
        ("class A { #x; static t(o){ return #x in o } }; A.t(1)", "TypeError: 1 is not an Object."),
        ("class P { constructor(o){ return o } }; class A extends P { #x = 1; constructor(o){ super(o) } }; var o = {}; new A(o); new A(o)", "TypeError: Cannot redefine existing private field"),
        ("class P { constructor(o){ return o } }; class A extends P { #m(){} constructor(o){ super(o) } }; var o = {}; new A(o); new A(o)", "TypeError: Cannot install same private methods on object more than once"),
        ("class A { static m(){ A = 1 } }; A.m()", "TypeError: Attempted to assign to readonly property."),
        ("class A {}; class B extends A { constructor(){ var f = () => this; f(); super() } }; new B()", "ReferenceError: 'super()' must be called in derived constructor before accessing |this| or returning non-object."),
    ]

    func testResultsMatchJSC() {
        for (src, want) in Self.cases {
            let (r, e) = emit.runNew(src)
            XCTAssertEqual(r, want, "\(src) -> \(e ?? "")")
        }
    }

    func testErrorTextsMatchJSC() {
        for (src, want) in Self.errors {
            let (r, e) = emit.runNew(src)
            XCTAssertNil(r, src)
            XCTAssertEqual(e, want, src)
        }
    }

    /// `new.target` in a field initializer is undefined (ES 15.7.10 / 9.4: the initializer is a method without
    /// [[ConstructorKind]] call). jsc agrees in a script; only its indirect `eval` (the harness above) fails on it.
    func testNewTargetInFieldInitializer() {
        XCTAssertEqual(emit.runNew("class A { static x = new.target }; A.x === undefined").0, "true")
        XCTAssertEqual(emit.runNew("class A { x = new.target }; new A().x === undefined").0, "true")
    }

    /// Class TDZ: a reference before the declaration throws (jsc: "Cannot access 'C' before initialization."; the
    /// VM's checked-read text has no name yet).
    func testClassTDZ() {
        let (_, e) = emit.runNew("{ C; class C {} }")
        XCTAssertTrue(e?.hasPrefix("ReferenceError") ?? false, e ?? "no error")
        let (_, e2) = emit.runNew("class C extends C {}")
        XCTAssertTrue(e2?.hasPrefix("ReferenceError") ?? false, e2 ?? "no error")
    }

    /// Every static text of VM/Classes.swift is in the jsc capture (Scripts/just_jsc_probes.js rt.class* / rt.private*).
    func testClassTextsCaptured() {
        let captured = Set(jscCapturedTexts.map { $0.text.components(separatedBy: " (evaluating")[0] })   // CORE-09 appends the suffix
        for t in [JustClassText.thisBeforeSuper, JustClassText.superTwice, JustClassText.notCtorHeritage,
                  JustClassText.badProtoHeritage, JustClassText.invalidField, JustClassText.invalidMethod,
                  JustClassText.noGetter, JustClassText.noSetter, JustClassText.fieldTwice, JustClassText.methodsTwice] {
            XCTAssertTrue(captured.contains(t), t)
        }
    }

    /// No leaks: a second / third run on the same heap leaves no more live objects than the first two.
    func testNoLeaks() {
        for (src, _) in Self.cases + Self.errors {
            var o = JustOptions(); o.maxCallDepth = 1 << 16
            let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
            defer { justHeapDestroy(h) }
            var dump = ""
            guard let entry = try? JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code else {
                XCTFail("compile: \(src)"); continue
            }
            justInstallMath(h)
            func run() -> Int {
                let v = justRun(h, entry)
                if v.bits != JustValue.exception.bits { justFree(h, v) } else { justFree(h, justTakeException(h)) }
                _ = justCollectCycles(h)
                return h.pointee.liveObjects
            }
            let first = run(), second = run(), third = run()
            XCTAssertLessThanOrEqual(third, max(first, second), src)
        }
    }
}
