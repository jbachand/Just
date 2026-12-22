// JustTierPortTests.swift — TEST-08: JeffJS's Just-tier tests (Tests/JeffJSTests/Just*.swift) rebased onto the
// standalone Just module, plus frames / Error.stack / Function.caller cases. The programs and their JSC-captured
// expected values are in JustTierPortCases.swift; each runs in a fresh runtime, filename "s.js".
//
// Cases Just does not pass yet are listed in `knownFailures` (key "group/name"): they are run and must still fail,
// so a fix that makes one pass fails the test until its key is removed from the list (ratchet).
//
//   xcrun xctest -XCTest JustTests.JustTierPortTests .build/debug/JustTests.xctest

import XCTest
@testable import Just

final class JustTierPortTests: XCTestCase {

    /// "group/name" of the cases Just does not pass yet (with what it gives instead, as of TEST-08).
    static let knownFailures: Set<String> = [
        // JeffJS exposes the initiating JavaScript caller when a native array method invokes a callback.
        // The JSC capture has null in that position; the other caller and arguments checks match.
        "P2/fn.caller: strict, generator, async, native and getter callers; fn.arguments",
        // Error.stack: a direct-eval frame is named "" (jsc: "eval code") and the `eval@[native code]` frame is missing.
        "Eval/eval that throws: runtime error, syntax error, Error.stack",   // "@,ev10@s.js:1:169"
        "Eager/eval code, new Function, errors inside them",                 // 4 stack lines, jsc 5
        "Frames+/direct eval frame",                                          // "@\nf@s.js:1:15\n..."
        // Error.stack: the caller's position for a frame entered through a getter / setter / bound function is not the
        // access or call site (jsc: the property access, the call).
        "Frames/thrown from a getter",                     // f@s.js:2:16, jsc 2:35
        "Frames+/getter and setter frames",                // global code@s.js:1:1
        // Private names: brand-check TypeErrors lack jsc's " (evaluating 'o.#x')" suffix.
        "Class/privateNamesAndBrands",
    ]

    static let prelude = #"globalThis.__out = []; globalThis.L = function(){ __out.push(Array.prototype.join.call(arguments, " ")) };"#

    /// Runs one case in a fresh runtime; returns the value compared with `want` ("THROW <text>" on an exception).
    static func run(_ c: JustTierPortCase) -> String {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        defer { rt.teardown() }
        func thrown() -> String {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        /// `String(<global name>)` evaluated in the realm.
        func stringOf(_ name: String) -> String {
            let v = ctx.eval(source: "String(\(name))", filename: "<post>")
            defer { ctx.release(v) }
            return v.isException ? thrown() : (ctx.string(of: v) ?? "?")
        }
        switch c.mode {
        case .c:
            let v = ctx.eval(source: c.src, filename: "s.js")
            if v.isException { return thrown() }
            ctx.set(ctx.global, "__c", v)
            return stringOf("__c")
        case .r:
            let v = ctx.eval(source: c.src, filename: "s.js")
            if v.isException { return thrown() }
            ctx.release(v)
            return stringOf("R")
        case .o, .m:
            let p = ctx.eval(source: prelude, filename: "pre.js")
            if p.isException { return thrown() }
            ctx.release(p)
            let v = ctx.eval(source: c.src, filename: c.mode == .m ? "s.mjs" : "s.js", kind: c.mode == .m ? .module : .global)
            if v.isException { return thrown() }
            ctx.release(v)
            ctx.drainMicrotasks()
            if ctx.hasException { return thrown() }
            let r = ctx.eval(source: #"__out.join("|")"#, filename: "<post>")
            defer { ctx.release(r) }
            return r.isException ? thrown() : (ctx.string(of: r) ?? "?")
        }
    }

    private func check(_ groups: Set<String>, file: StaticString = #filePath, line: UInt = #line) {
        let cases = justTierPortCases.filter { groups.contains($0.group) }
        XCTAssertFalse(cases.isEmpty, file: file, line: line)
        for c in cases {
            let got = Self.run(c)
            if Self.knownFailures.contains(c.key) {
                XCTAssertNotEqual(got, c.want, "\(c.key) passes now: remove it from knownFailures", file: file, line: line)
            } else {
                XCTAssertEqual(got, c.want, c.key, file: file, line: line)
            }
        }
    }

    func testCoverageA() { check(["CoverageA"]) }
    func testCoverageB() { check(["CoverageB"]) }
    func testClasses() { check(["Class"]) }
    func testGeneratorsAndAsync() { check(["Suspension"]) }
    func testWith() { check(["With"]) }
    func testEvalAndForAwait() { check(["Eval"]) }
    func testP2CallerDeleteDebuggerAsyncYieldStarModules() { check(["P2"]) }
    func testEagerCases() { check(["Eager"]) }
    func testFrames() { check(["Frames"]) }
    func testMoreFramesStackAndCaller() { check(["Frames+"]) }

    /// Every case belongs to one of the groups above, and every known failure names a case.
    func testCaseTable() {
        let groups: Set<String> = ["CoverageA", "CoverageB", "Class", "Suspension", "With", "Eval", "P2", "Eager", "Frames", "Frames+"]
        XCTAssertEqual(Set(justTierPortCases.map(\.group)), groups)
        let keys = justTierPortCases.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count, "duplicate case keys")
        XCTAssertTrue(Self.knownFailures.isSubset(of: Set(keys)), "\(Self.knownFailures.subtracting(keys))")
    }

    /// TEST-08 fix: a RegExp literal is RegExpCreate (own `lastIndex` = 0 {W}, before anything else), as jsc; the VM's
    /// literal op used to build the object itself without it (CoverageA "regexp literal is a fresh object" showed it).
    func testRegExpLiteralHasOwnLastIndex() {
        let c = JustTierPortCase(group: "fix", name: "regexp literal lastIndex", mode: .r, src: ##"""
var r = /a/g; var d = Object.getOwnPropertyDescriptor(r, "lastIndex"); var s = "aXa"; var m1 = r.exec(s).index, l1 = r.lastIndex, m2 = r.exec(s).index, l2 = r.lastIndex, m3 = r.exec(s);
var R = [JSON.stringify(d), Object.getOwnPropertyNames(r).join(), m1, l1, m2, l2, m3, /b/y.lastIndex, (function(){ return /c/; })() !== (function(){ return /c/; })()].join("|")
"""##, want: ##"{"value":0,"writable":true,"enumerable":false,"configurable":false}|lastIndex|0|1|2|3||0|true"##)   // jsc
        XCTAssertEqual(Self.run(c), c.want)
    }

    /// JustTierGCTests' shape with an exception unwinding a frame right after a collection inside it: the same values
    /// as JSC (`gc` there is jsc's own), nothing left behind once collected.
    func testCollectionInsideFramesThatThrow() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        defer { rt.teardown() }
        ctx.set(ctx.global, "gc", ctx.makeFunction(name: "gc", length: 0) { c, _, _ in c.owner.collectGarbage(); return .undefined })
        let src = """
            function g(o) { gc(); if (o.v % 7 == 3) throw new Error('x' + o.v); return o.v }
            function f(n) {
                var a = {v: n}; a.self = a;
                var c = function () { return a.v };
                var keep = {c: c}; keep.k = keep;
                gc();
                var r = c() + g(a);
                a = {v: n + 1};
                gc();
                return r + c();
            }
            function run() { var out = []; for (var n = 0; n < 40; n++) { try { out.push(f(n)) } catch (e) { out.push('E:' + e.message) } } return out.join() }
            0
            """
        ctx.release(ctx.eval(source: src, filename: "s.js"))
        func once() -> String {
            let v = ctx.eval(source: "run()", filename: "<run>")
            defer { ctx.release(v) }
            return ctx.string(of: v) ?? "?"
        }
        var parts: [String] = []
        for n in 0..<40 { parts.append(n % 7 == 3 ? "E:x\(n)" : String(3 * n + 1)) }
        let want = parts.joined(separator: ",")
        XCTAssertEqual(once(), want)
        rt.collectGarbage(); rt.collectGarbage()
        let live = rt.stats.liveObjects
        XCTAssertEqual(once(), want)
        rt.collectGarbage(); rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live, "a run left objects behind")
        XCTAssertEqual(rt.heap.pointee.cycleZombies, 0)
    }
}
