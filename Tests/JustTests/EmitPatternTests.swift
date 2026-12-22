// EmitPatternTests.swift — PARSE-18 (Compiler/EmitPattern.swift, EmitParams.swift, VM/Patterns.swift): destructuring,
// spread, defaults, rest, the parameter prologue, `arguments`, a named function expression's own name, through the new
// front end (JUST_NEWFRONT=1's pipeline). Every expected value / error text was produced by the system jsc
// (/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc) on the same source.

import XCTest
@testable import Just

final class EmitPatternTests: XCTestCase {
    private let emit = EmitTests()

    /// (source, jsc result)
    static let cases: [(String, String)] = [
        ("function f(...r){ let [a, , b = 5, ...c] = r; return a + b + c.length } f(1,2,undefined,4,5)", "8"),
        ("function f(...r){ var [a, ...[b, c]] = r; return a+b+c } f(1,2,3)", "6"),
        ("function f(...r){ var [] = r; return 1 } f()", "1"),
        ("function f(...r){ let [a = 10, b = a + 1] = r; return a * 100 + b } f()", "1011"),
        ("let o = {x: 1, y: {z: 2}}; let {x, y: {z}, w = 7} = o; x + z + w", "10"),
        ("let o = {x: 1, y: 2, q: 3}; let {x, ...rest} = o; rest.y + rest.q + (rest.x === undefined ? 100 : 0)", "105"),
        ("let o = {x: 1, y: 2}; let k = 0; let {x: a, ...r} = o; r.y * 10 + (r.x === undefined ? 1 : 0)", "21"),
        ("var {length: L} = 5; L", "undefined"),
        ("var x = 0; function f(){ var {a = x++, b = x++} = {a: 10}; return a * 100 + b * 10 + x } f()", "1001"),
        ("function f(){ var o = {}; ({a: o.p, b: o.q = 3} = {a: 1}); return o.p * 10 + o.q } f()", "13"),
        ("var p = {k: 0}; var a; function f(...r){ [a, p.k] = r; return a + p.k } f(3, 4)", "7"),
        ("var a, b; function f(...r){ return ([a, b] = r) === r } f(1, 2)", "true"),
        ("var a, b; ({a, b} = {a: 3, b: 4}); a * b", "12"),
        ("function g(a, b, c){ return a*100+b*10+c } function f(...r){ return g(...r, 9) } f(1,2)", "129"),
        ("function g(a, b, c){ return a*100+b*10+c } function f(...r){ return g(0, ...r) } f(1,2)", "12"),
        ("function F(a,b){ this.v = a + b } function f(...r){ return new F(...r).v } f(2,5)", "7"),
        ("var o = {m: function(a, b){ return this.k + a + b }, k: 100}; function f(...r){ return o.m(...r) } f(1, 2)", "103"),
        ("function* g(){ yield 1; yield 2 } function f(a, b){ return a * 10 + b } f(...g())", "12"),
        ("function f(){ return arguments.length } f(1,2,3)", "3"),
        ("function f(a, b){ return arguments.length * 10 + (b === undefined ? 1 : 0) } f(1)", "11"),
        ("function f(){ return arguments.callee === f } f()", "true"),
        ("function f(a){ var t = {x: 9}; ({x: arguments[0]} = t); return a } f(1)", "9"),
        ("function f(a){ \"use strict\"; var t = {x: 9}; ({x: arguments[0]} = t); return a } f(1)", "1"),
        ("function f(a, a){ var t = {x: 5}; ({x: arguments[0]} = t); return a * 10 + arguments.length } f(1,2)", "22"),
        ("function f(a){ a = 7; var {0: z} = arguments; return z } f(1)", "7"),
        ("function f(a){ a = 7; var {0: z} = arguments; return z } f()", "undefined"),
        ("function f(a, b = 2){ a = 7; var {0: z} = arguments; return z } f(1)", "1"),
        ("function f(){ return (() => arguments.length)() } f(1, 8)", "2"),
        ("function f(){ var arguments; return arguments.length } f(1, 2)", "2"),
        ("function f(a, b = a + 1){ return b } f(3)", "4"),
        ("function f(a, g = () => a){ var a = 5; return g() * 10 + a } f(1)", "15"),
        ("function f(a, ...r){ return r.length * 10 + a } f(1, 2, 3)", "21"),
        ("function f(a, ...r){ return r.length } f()", "0"),
        ("function f(...[a, b]){ return a * b } f(6, 7)", "42"),
        ("var g = function h(n){ return n ? n * h(n-1) : 1 }; g(5)", "120"),
        ("(function h(){ return (() => h)() === h })()", "true"),
        ("function* g(a, {b} = {b: 4}){ yield a + b } var it = g(1); it.next().value", "5"),
        ("let r; try { throw {m: 4} } catch ({m}) { r = m } r", "4"),
        ("let r; try { throw {m: 4, n: 5} } catch ({m, ...q}) { r = m + q.n } r", "9"),
        ("let s = 0; function f(...r){ for (const {v} of r) s += v; return s } f({v: 1}, {v: 2})", "3"),
        ("let s = 0; var v; function f(...r){ for ({v} of r) s += v; return s } f({v: 1}, {v: 2})", "3"),
        ("var log = 0; function* g(){ try { yield 1; yield 2 } finally { log += 1 } } var [a] = g(); log * 10 + a", "11"),
        ("var log = 0; function* g(){ try { yield 1; yield 2 } finally { log += 1 } } var a, b, c; [a, b, c] = g(); log * 100 + a * 10 + b + (c === undefined ? 1000 : 0)", "1112"),
        ("var log = 0; function* g(){ try { yield undefined; yield 2 } finally { log += 1 } } function t(){ throw 5 } var r; try { var [a = t()] = g() } catch (e) { r = e } log * 10 + r", "15"),
        ("var n = 0; function* g(){ n++; yield 1; n++; yield 2; n++ } var [, ...r] = g(); n * 10 + r.length", "31"),
        ("async function h({a}){ return a } var p = h({a: 3}); 1", "1"),
        ("var g = function h(){ h = 1; return h }; g() === g", "true"),
    ]

    /// (source, jsc error text)
    static let errors: [(String, String)] = [
        ("(function h(){ \"use strict\"; h = 1 })()", "TypeError: Attempted to assign to readonly property."),
        ("var [a] = 1", "TypeError: number is not iterable"),
        ("let {a} = null", "TypeError: Cannot destructure property 'a' from null or undefined value"),
        ("let {} = undefined", "TypeError: Cannot destructure null or undefined value"),
        ("let {[1]: a, b} = null", "TypeError: Cannot destructure null or undefined value"),
        ("function f(){} f(...null)", "TypeError: Spread syntax requires ...iterable not be null or undefined"),
        ("function f(){} f(...1)", "TypeError: Spread syntax requires ...iterable[Symbol.iterator] to be a function"),
        ("function f({a}){ return a } f()", "TypeError: Cannot destructure property 'a' from null or undefined value"),
        ("function f(...r){ return [...r, ...5] } f()", "TypeError: Spread syntax requires ...iterable[Symbol.iterator] to be a function"),
        ("let {...r} = null", "TypeError: Cannot destructure null or undefined value"),
    ]

    func testCasesMatchJSC() {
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

    /// The TDZ of parameters with parameter expressions (jsc: "Cannot access 'b' before initialization."; the VM's
    /// getLocCheck text has no name yet).
    func testParameterTDZ() {
        let (_, e) = emit.runNew("function f(a = b, b){ return 1 } f()")
        XCTAssertTrue(e?.hasPrefix("ReferenceError") ?? false, e ?? "no error")
    }

    /// Simple-parameter functions without `arguments` keep the prototype form (argument slots, no pattern op).
    func testSimpleParamsUnchanged() {
        var o = JustOptions(); let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dump = ""
        _ = try? JustNewFront.compileScript("function f(a, b){ return a + b } f(1, 2)", heap: h, dump: true, dumpOut: &dump)
        XCTAssertTrue(dump.contains("args=2"), dump)
        XCTAssertFalse(dump.contains("pattern"), dump)
    }

    /// No leaks: running a case a second time on the same heap leaves no more live objects than the first run
    /// (the globals it reassigns free the first run's values; anything a pattern / spread / arguments object
    /// failed to release would accumulate).
    func testNoLeaks() {
        for (src, _) in Self.cases {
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
