// ArrayReduceRightConformance.swift
// Just (TEST-07, ported from Tests/JeffJSTests/ArrayReduceRightConformance.swift) — conformance group "ArrayReduceRight" (2026-10-18). `Array.prototype.reduceRight`
// (QuickJS `js_array_reduce`, special_reduceRight) returned the caller's initial value without a
// reference of its own when no callback ran (`[].reduceRight(f, [])`, or only holes): the caller
// then released it twice and the array was freed while still in use — a site's
// view stack (`children: stack.reduceRight(…, [])` on an empty push-view stack) crashed
// the app. It also leaked every element it read and every accumulator a callback replaced.
// Expected values are JavaScriptCore's (`jsc`).

import Foundation
@testable import Just

extension JustTestRunner {

    mutating func testArrayReduceRight() {
        let (_, ctx) = makeCtx()
        func ev(_ js: String) -> JustValue { ctx.eval(source: js, filename: "<ArrayReduceRight>", kind: .global) }
        func str(_ js: String) -> String {
            let v = ev(js); defer { ctx.release(v) }
            return ctx.string(of: v) ?? "?"
        }

        // The initial value comes back with its own reference (no callback ran).
        let initial = ev("var __rrInit = []; __rrInit")
        let rc0 = justConfRC(initial)
        let r = ev("[].reduceRight(function (t) { return t; }, __rrInit)")
        assert(justConfRC(initial) == rc0 + 1,
               "ArrayReduceRight: an empty array returns the initial value with a new reference (\(rc0) -> \(justConfRC(initial)))")
        ctx.release(r)
        assert(justConfRC(initial) == rc0, "ArrayReduceRight: releasing the result leaves the initial value alive")
        let holes = ev("[, , ].reduceRight(function (t) { return t; }, __rrInit)")
        assert(justConfRC(initial) == rc0 + 1, "ArrayReduceRight: only holes: the initial value with a new reference")
        ctx.release(holes)
        ctx.release(initial)

        // The same accumulator returned through every call: no count gained or lost.
        let acc = ev("var __rrAcc = []; __rrAcc")
        let accRc = justConfRC(acc)
        ctx.release(ev("var __rrOut = [1, 2, 3].reduceRight(function (t, v) { t.unshift(v); return t; }, __rrAcc); 0"))
        assert(justConfRC(acc) == accRc + 1,
               "ArrayReduceRight: an accumulator returned by every callback is held once more, by __rrOut (\(accRc) -> \(justConfRC(acc)))")
        ctx.release(acc)

        // Elements read are released (an element object keeps only the array's reference).
        let el = ev("var __rrEl = {}; var __rrArr = [__rrEl, __rrEl]; __rrEl")
        let elRc = justConfRC(el)
        ctx.release(ev("__rrArr.reduceRight(function (t, v) { return 0; }, 0)"))
        ctx.release(ev("__rrArr.reduceRight(function (t, v) { return t; })"))
        assert(justConfRC(el) == elRc, "ArrayReduceRight: element reads are released (\(elRc) -> \(justConfRC(el)))")
        ctx.release(el)

        // Behaviour (JSC).
        assert(str("[1, 2, 3].reduceRight(function (a, b) { return a + '' + b; })") == "321", "ArrayReduceRight: no initial value starts at the last element")
        assert(str("JSON.stringify([1, 2].reduceRight(function (a, v, i) { a.push(i); return a; }, []))") == "[1,0]", "ArrayReduceRight: indices run backwards")
        assert(str("try { [].reduceRight(function () {}); 'no' } catch (e) { e.constructor.name }") == "TypeError", "ArrayReduceRight: empty without initial value throws")
        assert(str("var __rrCyc = [], __rrS = { children: [].reduceRight(function (t) { return t; }, __rrCyc) }; __rrS.children === __rrCyc") == "true",
               "ArrayReduceRight: the result is the initial value itself")
    }
}

// MARK: - TEST-07 registration and known failures (exact runner error texts, actual output included)

extension JustTestRunner {
    static let knownArrayReduceRight: [String] = [
    ]
}

final class JustConfArrayReduceRight: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("ArrayReduceRight", { $0.runKnown("ArrayReduceRight", JustTestRunner.knownArrayReduceRight) { $0.testArrayReduceRight() } }),
        ]
    }
}
