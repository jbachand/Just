// RealmConformance.swift
// Just (TEST-07, ported from Tests/JeffJSTests/RealmConformance.swift) — conformance group "Realms" (iframe realms, 2026-09-30).
// ES §9.3 realms / HTML §7.1: every global object (an `<iframe>`'s window, a
// worker's global) has its own intrinsics. `JeffJSRuntime.newRealm()` makes
// one next to the main context; values pass between them by reference, and a
// call runs in the callee's realm (ES §10.2.1.1 PrepareForOrdinaryCall, §10.3.1
// for built-ins). Each case runs in a main context where `w` is a second
// realm's global object; every case is a JS expression that must be `true`
// (the answers are WebKit's for `w = iframe.contentWindow`).

import Foundation
@testable import Just

extension JustTestRunner {

    static let realmCases: [(String, String)] = [
        ("a realm has its own global and intrinsics",
         "w !== globalThis && w.Array !== Array && w.Object !== Object && w.Function !== Function && w.Array.prototype !== Array.prototype && typeof w.Array === 'function' && w.globalThis === w"),
        ("the Function constructor compiles in its own realm",
         "w.Function('return this')() === w && new w.Function('a', 'return a + 1')(1) === 2 && Object.getPrototypeOf(w.Function('return 1')) === w.Function.prototype"),
        ("indirect eval runs in the eval function's realm",
         "w.eval('this') === w && (w.eval('var zzRealm = 5'), w.zzRealm === 5 && typeof zzRealm === 'undefined') && w.eval('[1, 2]') instanceof w.Array && !(w.eval('[1]') instanceof Array) && Array.isArray(w.eval('[1]'))"),
        ("a sloppy function's this is its own realm's global",
         "w.eval('(function(){ return this; })')() === w && (function(){ return this; })() === globalThis && w.eval('(function(f){ return f(); })')(function(){ return this; }) === globalThis"),
        ("constructors and literals create objects in the callee's realm",
         "new w.Array() instanceof w.Array && !(new w.Array() instanceof Array) && Object.getPrototypeOf(w.eval('({})')) === w.Object.prototype && w.eval('/x/') instanceof w.RegExp && w.eval('(function(){})') instanceof w.Function && new w.Map() instanceof w.Map"),
        ("built-ins create their results in their own realm",
         "w.JSON.parse('[]') instanceof w.Array && w.Object.keys({ a: 1 }) instanceof w.Array && JSON.parse('[]') instanceof Array && w.Array.of(1) instanceof w.Array && w.Promise.resolve(1) instanceof w.Promise && !(w.Promise.resolve(1) instanceof Promise)"),
        ("changing one realm's prototypes does not touch the other",
         "(w.eval('Array.prototype.__realmMark = 1'), [].__realmMark === undefined && w.eval('[].__realmMark') === 1)"),
        ("Function.prototype.toString of another realm reads this realm's functions",
         "w.Function.prototype.toString.call(Math.max) === 'function max() {\\n    [native code]\\n}' && w.Function.prototype.toString.call(function f(a){ return a; }) === 'function f(a){ return a; }' && Function.prototype.toString.call(w.Math.max) === 'function max() {\\n    [native code]\\n}'"),
        ("cross-realm instanceof and identity follow the prototypes",
         "!(w.eval('[]') instanceof Array) && w.eval('[]') instanceof w.Array && Object.prototype.toString.call(w.eval('[]')) === '[object Array]' && w.Array.isArray([]) && w.Symbol.iterator === Symbol.iterator && w.Symbol.for('x') === Symbol.for('x')"),
        ("a generator from another realm runs there",
         "(function(){ var g = w.eval('(function*(){ yield this === globalThis; yield [] instanceof Array; })'); var it = g(); return it.next().value === true && it.next().value === true && Object.getPrototypeOf(it) === g.prototype; })()"),
        ("errors thrown in a realm are that realm's error objects and cross back",
         "(function(){ try { w.eval('null.x'); return false; } catch (e) { return e instanceof w.TypeError && !(e instanceof TypeError) && e.message.length > 0; } })() && (function(){ try { w.eval('(function(f){ f(); })')(function(){ throw new RangeError('r'); }); return false; } catch (e) { return e instanceof RangeError && e.message === 'r'; } })()"),
        ("a call stack spans realms (Error().stack, fn.caller)",
         "(function outerMain(){ var s = w.eval('(function inW(f){ return f(); })')(function innerMain(){ return new Error().stack; }); return s.indexOf('innerMain') >= 0 && s.indexOf('inW') >= 0 && s.indexOf('outerMain') >= 0; })()"),
        ("fixed-arity Array callbacks box receivers and create errors in the callee realm",
         """
         (function(){
             var visit = w.eval('(function(){return Object.getPrototypeOf(this) === Number.prototype})');
             if (![1, 2].every(visit, 7)) return false;
             var compare = w.eval('(function(){throw new RangeError("foreign comparator")})');
             try { [2, 1].sort(compare); return false; }
             catch (error) { return error instanceof w.RangeError && !(error instanceof RangeError); }
         })()
         """),
        ("callbacks passed to another realm's built-ins run in their own realm",
         "[1, 2].map(w.eval('(function(x){ return [] instanceof Array && this === globalThis; })')).join() === 'true,true' && w.eval('[1]').map(function(){ return [] instanceof Array; })[0] === true"),
    ]

    // TEST-07: RealmsDOM (JeffJSEnvironment.makeChildRealm + DOM) is not ported here: not pure JS.


    mutating func testRealms() {
        // A runtime of its own: the shared test context stays single-realm.
        let rt = JustRuntime()
        rt.interruptHook = { Date() > JustTestRunner.evalDeadline }
        let ctx = rt.newContext()
        let realm = ctx.newRealm()
        let mainGlobal = ctx.retain(ctx.global)
        ctx.set(mainGlobal, "w", justDupped(realm.global))
        for (name, js) in JustTestRunner.realmCases {
            JustTestRunner.currentLabel = "Realms: \(name)"
            let result = ctx.eval(source: js, filename: "<Realms>", kind: .global)
            if result.isException {
                let exc = ctx.takeException()
                assert(false, "Realms: \(name) threw \(ctx.string(of: exc) ?? "?")")
                ctx.release(exc)
            } else {
                let ok = result.isBool && ctx.toBool(result)
                assert(ok, "Realms: \(name) -> \(ctx.string(of: result) ?? "?")")
            }
            ctx.release(result)
        }
        ctx.release(mainGlobal)
        rt.teardown()
    }
}

// MARK: - TEST-07 registration and known failures (exact runner error texts, actual output included)

extension JustTestRunner {
    static let knownRealms: [String] = [
    ]
}

final class JustConfRealm: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("Realms", { $0.runKnown("Realms", JustTestRunner.knownRealms) { $0.testRealms() } }),
        ]
    }
}
