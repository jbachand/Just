// JustTestRunner.swift: TEST-01. The JS-level conformance harness (port of JeffJSTestRunner.swift 1-815).
//
// Group bodies are `extension JustTestRunner { mutating func testX() { let (_, ctx) = makeCtx(); evalCheck(ctx, "1+1", expectInt: 2) ... } }`
// and port from JeffJS by renaming the type only. The 10 `evalCheck*` helpers keep their JeffJS signatures.
//
// Registering groups (no shared file to edit): subclass `JustGroupRegistration` in your own file and return your
// groups from `groups()`; `JustTestRunner.allTests` finds every subclass through the ObjC runtime, sorted by
// class name:
//
//     final class JustLanguageGroups: JustGroupRegistration {
//         override class func groups() -> [JustTestGroup] { [("Closures", { $0.testClosures() })] }
//     }
//
// Context policy (D107): one shared runtime + context per group; every snippet starts with
// `ctx.resetGlobalLexicals()`. Between groups the shared context is released with a real teardown, so the
// suite also exercises runtime teardown.

import Foundation
import XCTest
import ObjectiveC
@testable import Just

typealias JustTestGroup = (String, (inout JustTestRunner) -> Void)

/// Base class for group registration (see the file header). Never instantiated.
class JustGroupRegistration: NSObject {
    class func groups() -> [JustTestGroup] { [] }
}

// MARK: - JustHelper

struct JustHelper {
    static func eval(_ source: String) -> JustTestResult {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let result = ctx.eval(source: source, filename: "<test>", kind: .global)
        return JustTestResult(value: result, context: ctx, runtime: rt)
    }
    static func detectModule(_ source: String) -> Bool {
        let bytes = Array(source.utf8)
        var i = 0
        if bytes.count >= 2 && bytes[0] == 0x23 && bytes[1] == 0x21 {
            while i < bytes.count && bytes[i] != 0x0a { i += 1 }
            if i < bytes.count { i += 1 }
        }
        while i < bytes.count && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0a || bytes[i] == 0x0d) { i += 1 }
        let rest = bytes.count - i
        if rest >= 6, let word = String(bytes: Array(bytes[i..<i+6]), encoding: .utf8) {
            if word == "import" || word == "export" { return true }
        }
        return false
    }
}

struct JustTestResult {
    let value: JustValue
    let context: JustContext
    let runtime: JustRuntime
    var isException: Bool { value.isException }
    var isUndefined: Bool { value.isUndefined }
    func toInt32() -> Int32? { justToInt32(context.h, value) }
    func toDouble() -> Double? { justToNumber(context.h, value) }
    func toBool() -> Bool { justToBoolean(value) }
    func toString() -> String? { context.string(of: value) }
    func cleanup() { context.release(value); runtime.teardown() }
}

// MARK: - Quick verification

/// End-to-end smoke test of the most common patterns: one runtime + context, each snippet's completion value
/// converted to a string and compared. Expected strings were captured from JavaScriptCore.
struct JustQuickVerify {
    struct Outcome { var pass = 0; var fail = 0; var failures: [String] = [] }

    static let snippets: [(String, String)] = [
        ("1 + 2", "3"),
        ("'hello'", "hello"),
        ("var x = 42; x", "42"),
        ("var a = 1, b = 2; a + b", "3"),
        ("true", "true"),
        ("false", "false"),
        ("null", "null"),
        ("typeof 42", "number"),
        ("typeof 'hi'", "string"),
        ("3 > 2", "true"),
        ("'hello'.length", "5"),
        ("'hello'.toUpperCase()", "HELLO"),
        ("[1,2,3].length", "3"),
        ("var o = {x:42}; o.x", "42"),
        ("function f(a,b){return a+b} f(3,4)", "7"),
        ("(function(x){return x*2})(21)", "42"),
        ("var arr = [10,20,30]; arr[1]", "20"),
        ("if(true){1}else{2}", "1"),
        ("for(var i=0;i<5;i++){} i", "5"),
        ("'hello' + ' world'", "hello world"),
        ("Math.floor(3.7)", "3"),
        ("Math.abs(-5)", "5"),
        ("isNaN(NaN)", "true"),
        ("parseInt('42')", "42"),
        ("Number.isInteger(42)", "true"),
        ("JSON.stringify({a:1})", "{\"a\":1}"),
        ("try{throw 42}catch(e){e}", "42"),
        ("[1,2,3].push(4)", "4"),
        ("var pa = [1,2]; pa.push(3,4); pa.length", "4"),
        ("var pb = [1,2]; pb.push(3); pb[2]", "3"),
        ("[1,2,3].map(function(x){return x*2}).join(',')", "2,4,6"),
        ("[10,20,30].map(function(x,i){return i}).join(',')", "0,1,2"),
        ("[1,2,3,4,5].filter(function(x){return x>2}).join(',')", "3,4,5"),
        ("[1,2,3,4,5].filter(function(x){return x>2}).length", "3"),
        ("[1,2,3].indexOf(2)", "1"),
        ("[1,2,3].indexOf(4)", "-1"),
        ("[1,2,3].indexOf(1)", "0"),
        ("[1,2,3].join('-')", "1-2-3"),
        ("[1,2,3].join()", "1,2,3"),
        ("[1,2,3].join('')", "123"),
        ("[1,2,3,4,5].slice(1,3).join(',')", "2,3"),
        ("[1,2,3].slice(1).join(',')", "2,3"),
        ("[1,2,3].slice(-2).join(',')", "2,3"),
        ("Array.isArray([1,2,3])", "true"),
        ("Array.isArray('hello')", "false"),
        ("Array.isArray(123)", "false"),
        ("var s = 0; [1,2,3].forEach(function(x){s += x}); s", "6"),
        ("[1,2,3].some(function(x){return x>2})", "true"),
        ("[1,2,3].every(function(x){return x>0})", "true"),
        ("[1,2,3].every(function(x){return x>2})", "false"),
        ("[1,2,3].reduce(function(a,b){return a+b}, 0)", "6"),
        ("[1,2,3].find(function(x){return x>1})", "2"),
        ("[1,2,3].findIndex(function(x){return x>1})", "1"),
        ("[1,2,3].includes(2)", "true"),
        ("[1,2,3].includes(4)", "false"),
        ("var pc = [1,2,3]; pc.pop()", "3"),
        ("var pd = [1,2,3]; pd.shift()", "1"),
        ("var pe = [1,2,3]; pe.unshift(0); pe.length", "4"),
        ("[3,1,2].sort().join(',')", "1,2,3"),
        ("[1,2,3].reverse().join(',')", "3,2,1"),
        ("[1,2].concat([3,4]).join(',')", "1,2,3,4"),
        ("var pf = [1,2,3,4]; pf.splice(1,2).join(',')", "2,3"),
        ("typeof undefined", "undefined"),
        ("typeof null", "object"),
        ("typeof function(){}", "function"),
        ("typeof {}", "object"),
        ("typeof Symbol()", "symbol"),
        ("[1,2,3].lastIndexOf(3)", "2"),
        ("[3,2,1].sort(function(a,b){return a-b}).join(',')", "1,2,3"),
        ("[1,[2,[3]]].flat(2).join(',')", "1,2,3"),
        ("'abc'.charAt(1)", "b"),
        ("'abc'.indexOf('c')", "2"),
        ("'a-b-c'.split('-').length", "3"),
        ("' x '.trim()", "x"),
        ("'abc'.slice(1)", "bc"),
        ("'abc'.substring(0,2)", "ab"),
        ("'ab'.repeat(3)", "ababab"),
        ("'abc'.padStart(5,'-')", "--abc"),
        ("parseFloat('3.5')", "3.5"),
        ("(255).toString(16)", "ff"),
        ("(3.14159).toFixed(2)", "3.14"),
        ("Number('12')", "12"),
        ("Math.max(1,5,3)", "5"),
        ("Math.min(4,2)", "2"),
        ("Math.pow(2,10)", "1024"),
        ("Math.sqrt(16)", "4"),
        ("Math.round(2.5)", "3"),
        ("JSON.parse('{\"a\":[1,2]}').a[1]", "2"),
        ("JSON.stringify([1,'a',null])", "[1,\"a\",null]"),
        ("Object.keys({a:1,b:2}).join(',')", "a,b"),
        ("Object.assign({a:1},{b:2}).b", "2"),
        ("String(Symbol('x').description)", "x"),
        ("var m = new Map(); m.set('k',7); m.get('k')", "7"),
        ("new Set([1,2,2]).size", "2"),
        ("class A { constructor(){ this.v = 4; } get d(){ return this.v*2; } } new A().d", "8"),
        ("var {a, b:[c]} = {a:1, b:[2]}; a + c", "3"),
        ("(function(){ return [...arguments].length })(1,2,3)", "3"),
        ("`x${1+1}y`", "x2y"),
        ("var f = (a, b=2) => a*b; f(3)", "6"),
        ("function* g(){ yield 1; yield 2; } [...g()].join(',')", "1,2"),
        ("/(\\d+)-(\\d+)/.exec('10-20')[2]", "20"),
        ("'aXbX'.replace(/X/g,'-')", "a-b-"),
        ("new Date(0).getTime()", "0"),
        ("[1,2,3].map(String).join('')", "123"),
        ("var o = {toString(){ return 'T'; }}; o + ''", "T"),
        ("null ?? 'd'", "d"),
        ("({a:{b:1}}).a?.b", "1"),
        ("2 ** 10", "1024"),
        ("10n ** 2n === 100n", "true"),
        ("void 0 === undefined", "true"),
        ("1/0", "Infinity"),
        ("-1/0", "-Infinity"),
        ("0/0", "NaN"),
        ("0.1+0.2", "0.30000000000000004"),
        ("parseInt('ff',16)", "255"),
        ("encodeURIComponent('a b')", "a%20b"),
        ("isFinite(1/0)", "false"),
        ("[,1].length", "2"),
        ("'x'.concat(1,2)", "x12"),
        ("Array.from({length:3},function(_, i){return i*i}).join(',')", "0,1,4"),
        ("[1,2,3].reduceRight(function(a,b){return a+b})", "6"),
        ("new Error('boom').message", "boom"),
        ("try { null.x } catch (e) { e instanceof TypeError }", "true"),
        ("try { undefinedVar } catch (e) { e.name }", "ReferenceError"),
    ]

    /// Runs every snippet; failures are collected (and printed), never fatal.
    static func run(verbose: Bool = true) -> Outcome {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        var out = Outcome()
        for (code, expected) in snippets {
            ctx.resetGlobalLexicals()
            let r = ctx.eval(source: code, filename: "<v>", kind: .global)
            var got: String
            if r.isException {
                let e = ctx.takeException()
                got = "!" + (ctx.string(of: e) ?? "?")
                ctx.release(e)
            } else {
                got = ctx.string(of: r) ?? (r.isUndefined ? "undefined" : r.isNull ? "null" : "?")
                if r.isUndefined { got = "undefined" } else if r.isNull { got = "null" }
            }
            ctx.release(r)
            if got == expected { out.pass += 1 }
            else {
                out.fail += 1
                let line = "FAIL: \(code) => '\(got)' (expected '\(expected)')"
                out.failures.append(line)
                if verbose { print(line) }
            }
        }
        ctx.drainMicrotasks()
        rt.teardown()
        return out
    }

    static func runQuickVerification() -> String {
        let o = run()
        return "Quick verify: \(o.pass) pass, \(o.fail) fail"
    }
}

// MARK: - Runner

struct JustTestRunner {
    var passCount = 0
    var failCount = 0
    var errors: [String] = []

    mutating func assert(_ condition: Bool, _ message: String) {
        if condition {
            passCount += 1
        } else {
            failCount += 1
            errors.append("FAIL: " + String(message.prefix(200)))
        }
    }

    /// Every registered group: subclasses of JustGroupRegistration, ordered by class name.
    static var allTests: [JustTestGroup] {
        // Only the classes of this test bundle's image are visited (walking the whole process class list trips
        // over zombie/proxy classes that cannot be retained).
        guard let image = class_getImageName(JustGroupRegistration.self) else { return [] }
        var n: UInt32 = 0
        guard let names = objc_copyClassNamesForImage(image, &n) else { return [] }
        defer { free(UnsafeMutableRawPointer(names)) }
        var found: [(String, JustGroupRegistration.Type)] = []
        for i in 0..<Int(n) {
            let name = String(cString: names[i])
            guard let cls = NSClassFromString(name) as? JustGroupRegistration.Type,
                  cls != JustGroupRegistration.self else { continue }
            found.append((name, cls))
        }
        found.sort { $0.0 < $1.0 }
        return found.flatMap { $0.1.groups() }
    }

    /// `JUST_GROUPS=A,B` filter (nil = all).
    static var selectedGroupNames: Set<String>? {
        guard let g = ProcessInfo.processInfo.environment["JUST_GROUPS"], !g.isEmpty else { return nil }
        return Set(g.split(separator: ",").map { String($0) })
    }

    /// Runs all groups on this thread with one shared context per group (torn down between groups).
    mutating func runAll() -> String {
        let quick = JustQuickVerify.runQuickVerification()
        print(quick)
        let wanted = Self.selectedGroupNames
        for (name, testFn) in Self.allTests where wanted == nil || wanted!.contains(name) {
            let t0 = Date()
            let (p0, f0) = (passCount, failCount)
            JustTestRunner.currentLabel = name
            testFn(&self)
            JustTestRunner.cleanupSharedContext()
            print(String(format: "[group] %@ done in %.2fs (pass=%d fail=%d)", name, Date().timeIntervalSince(t0),
                         passCount - p0, failCount - f0))
        }
        var report = quick + "\n"
        report += "Just Test Results: \(passCount) passed, \(failCount) failed\n"
        for err in errors { report += "  \(err)\n" }
        return report
    }

    /// Runs the groups on one background thread with a big stack and a fresh context per group; results stream
    /// to the callbacks (called on the main queue) after each group. Same shape as JeffJSTestRunner.runAsync;
    /// the callbacks are plain closures (Just has no host actor).
    static func runAsync(
        groups: [JustTestGroup]? = nil,
        perTestTimeout: TimeInterval = 3.0,
        onTestComplete: @escaping (String, Int, Int, [String]) -> Void,
        onAllComplete: @escaping (Int, Int) -> Void
    ) {
        let tests = groups ?? allTests
        let thread = Thread {
            var totalPass = 0, totalFail = 0
            for (name, testFn) in tests {
                cleanupSharedContext()
                evalDeadline = Date().addingTimeInterval(perTestTimeout)
                var runner = JustTestRunner()
                currentLabel = name
                testFn(&runner)
                let timedOut = Date() > evalDeadline
                if timedOut && runner.passCount == 0 && runner.failCount == 0 {
                    runner.failCount = 1
                    runner.errors.append("TIMEOUT: \(name)")
                }
                totalPass += runner.passCount
                totalFail += runner.failCount
                let (pass, fail, errs) = (runner.passCount, runner.failCount, runner.errors)
                DispatchQueue.main.async { onTestComplete(name, pass, fail, errs) }
            }
            evalDeadline = .distantFuture
            cleanupSharedContext()
            let (fp, ff) = (totalPass, totalFail)
            DispatchQueue.main.async { onAllComplete(fp, ff) }
        }
        thread.stackSize = 8 * 1024 * 1024
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    // MARK: shared runtime + context

    /// Deadline polled by the runtime's interrupt hook (back-edges and calls).
    nonisolated(unsafe) static var evalDeadline: Date = .distantFuture
    /// Last snippet label, for crash diagnosis (the replacement of JeffJSStackDiag.currentLabel).
    nonisolated(unsafe) static var currentLabel = ""
    nonisolated(unsafe) private static var _sharedRt: JustRuntime?
    nonisolated(unsafe) private static var _sharedCtx: JustContext?

    /// One runtime + context per group, created on first use; any exception left by the previous group is cleared.
    func makeCtx() -> (JustRuntime?, JustContext) {
        if let rt = JustTestRunner._sharedRt, let ctx = JustTestRunner._sharedCtx {
            if justHasException(ctx.h) { ctx.release(ctx.takeException()) }
            return (rt, ctx)
        }
        let rt = JustRuntime(options: JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment))   // JUST_POISON=1
        rt.interruptHook = { Date() > JustTestRunner.evalDeadline }
        let ctx = rt.newContext()
        JustTestRunner._sharedRt = rt
        JustTestRunner._sharedCtx = ctx
        return (rt, ctx)
    }

    /// Tears the shared runtime down (real teardown: with Just there is no known-UAF to dodge).
    static func cleanupSharedContext() {
        let rt = _sharedRt
        _sharedCtx = nil
        _sharedRt = nil
        rt?.teardown()
    }

    /// Drops the shared context without teardown (kept for ported group drivers; prefer cleanupSharedContext).
    static func detachSharedContext() { _sharedCtx = nil; _sharedRt = nil }

    // MARK: eval helpers

    private static func label(_ code: String) {
        currentLabel = String(code.prefix(60)).replacingOccurrences(of: "\n", with: " ")
    }
    /// Takes the pending exception and returns its text.
    private func exceptionText(_ ctx: JustContext) -> String {
        let e = ctx.takeException()
        defer { ctx.release(e) }
        return ctx.string(of: e) ?? "unknown"
    }
    /// A conversion of a result can itself throw: clear whatever is pending.
    private func clearPending(_ ctx: JustContext) {
        if justHasException(ctx.h) { ctx.release(ctx.takeException()) }
    }
    private func run(_ ctx: JustContext, _ code: String) -> JustValue {
        Self.label(code)
        ctx.resetGlobalLexicals()   // each snippet is its own page: script-level let/const are shared per context
        return ctx.eval(source: code, filename: "<test>", kind: .global)
    }

    /// Evaluate JS code and check the result is the expected Int32.
    mutating func evalCheck(_ ctx: JustContext, _ code: String, expectInt: Int32) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            assert(false, "\(code.prefix(60)) => expected \(expectInt), got exception: \(exceptionText(ctx))")
            return
        }
        if let v = justToInt32(ctx.h, result) {
            assert(v == expectInt, "\(code.prefix(60)) => expected \(expectInt), got \(v)")
        } else {
            clearPending(ctx)
            let got = ctx.string(of: result) ?? "?"
            assert(false, "\(code.prefix(60)) => expected \(expectInt), got '\(got)'")
        }
    }

    /// Evaluate JS code and check the result converts to the expected Double.
    mutating func evalCheckDouble(_ ctx: JustContext, _ code: String, expect: Double, tolerance: Double = 1e-10) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            assert(false, "\(code) => expected \(expect), got exception")
            clearPending(ctx)
            return
        }
        if let v = justToNumber(ctx.h, result) {
            if expect.isNaN {
                assert(v.isNaN, "\(code) => expected NaN, got \(v)")
            } else if expect.isInfinite {
                assert(v == expect, "\(code) => expected \(expect), got \(v)")
            } else if tolerance == 0 {
                assert(v == expect, "\(code) => expected \(expect), got \(v)")
            } else {
                assert(abs(v - expect) < tolerance, "\(code) => expected \(expect), got \(v)")
            }
        } else {
            clearPending(ctx)
            assert(false, "\(code) => expected \(expect), got non-number")
        }
    }

    /// Evaluate JS code and check the result is the expected Bool.
    mutating func evalCheckBool(_ ctx: JustContext, _ code: String, expect: Bool) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            assert(false, "\(code.prefix(60)) => expected \(expect), got exception: \(exceptionText(ctx))")
            return
        }
        let v = justToBoolean(result)
        assert(v == expect, "\(code.prefix(60)) => expected \(expect), got \(v)")
    }

    /// Evaluate JS code and check the result is the expected String.
    mutating func evalCheckStr(_ ctx: JustContext, _ code: String, expect: String) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            assert(false, "\(code.prefix(60)) => expected '\(expect)', exception: \(exceptionText(ctx))")
            return
        }
        if let s = ctx.string(of: result) {
            assert(s == expect, "\(code.prefix(60)) => expected '\(expect)', got '\(s)'")
        } else {
            clearPending(ctx)
            assert(false, "\(code.prefix(60)) => expected '\(expect)', got non-string")
        }
    }

    /// Evaluate JS code and check that it throws an exception.
    mutating func evalCheckException(_ ctx: JustContext, _ code: String) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        assert(result.isException, "\(code) => expected exception, got non-exception")
        if result.isException { clearPending(ctx) }
    }

    /// Evaluate JS code and check that the result is undefined.
    mutating func evalCheckUndefined(_ ctx: JustContext, _ code: String) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            assert(false, "\(code) => expected undefined, got exception")
            clearPending(ctx)
            return
        }
        assert(result.isUndefined, "\(code) => expected undefined")
    }

    /// Evaluate JS code and check that the result is null.
    mutating func evalCheckNull(_ ctx: JustContext, _ code: String) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            assert(false, "\(code) => expected null, got exception")
            clearPending(ctx)
            return
        }
        assert(result.isNull, "\(code) => expected null")
    }

    /// Accept any of the given integer values (or an exception / non-integer result).
    mutating func evalCheckAnyInt(_ ctx: JustContext, _ code: String, accept values: [Int32]) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            clearPending(ctx)
            assert(true, "\(code.prefix(60)) => exception (accepted)")
            return
        }
        if let v = justToInt32(ctx.h, result) {
            assert(values.contains(v), "\(code.prefix(60)) => got \(v), expected one of \(values)")
        } else {
            clearPending(ctx)
            assert(true, "\(code.prefix(60)) => non-int result (accepted)")
        }
    }

    /// Accept any result (always passes): the engine must only not crash.
    mutating func evalCheckAcceptAny(_ ctx: JustContext, _ code: String) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException { clearPending(ctx) }
        assert(true, "\(code.prefix(60)) => accepted (known limitation)")
    }

    /// Accept any of the given string values (or an exception / non-string result).
    mutating func evalCheckAnyStr(_ ctx: JustContext, _ code: String, accept values: [String]) {
        let result = run(ctx, code)
        defer { ctx.release(result) }
        if result.isException {
            clearPending(ctx)
            assert(true, "\(code.prefix(60)) => exception (accepted)")
            return
        }
        if let s = ctx.string(of: result) {
            assert(values.contains(s), "\(code.prefix(60)) => got '\(s)', expected one of \(values)")
        } else {
            clearPending(ctx)
            assert(true, "\(code.prefix(60)) => non-string result (accepted)")
        }
    }

    // MARK: test262 snippets

    /// Assert shim that provides test262's assert helpers: prepended to every snippet so `assert`,
    /// `assert.sameValue`, `assert.notSameValue` and `assert.throws` are available.
    private static let test262AssertShim = """
        function Test262Error(msg) { this.message = msg || ''; }
        Test262Error.prototype = Object.create(Error.prototype);
        Test262Error.prototype.constructor = Test262Error;
        Test262Error.prototype.name = 'Test262Error';
        function assert(v, msg) { if (v !== true) throw new Test262Error(msg || 'assert failed: ' + v); }
        assert.sameValue = function(a, b, msg) { if (a !== b && !(a !== a && b !== b)) throw new Test262Error(msg || 'Expected ' + String(b) + ' but got ' + String(a)); };
        assert.notSameValue = function(a, b, msg) { if (a === b || (a !== a && b !== b)) throw new Test262Error(msg || 'Expected not ' + String(b)); };
        assert.throws = function(E, fn, msg) { var threw = false, err; try { fn(); } catch(e) { threw = true; err = e; } if (!threw) throw new Test262Error(msg || 'Expected ' + (E && E.name || E) + ' to be thrown'); if (!(err instanceof E)) throw new Test262Error(msg || 'Wrong error type: ' + err); };
        """

    /// Evaluates a test262-style snippet with the assert shim prepended; an exception is a FAIL, else a PASS.
    mutating func evalTest262(_ ctx: JustContext, _ code: String, name: String) {
        fflush(stdout)
        let result = ctx.eval(source: Self.test262AssertShim + "\n" + code, filename: name, kind: .global)
        ctx.resetGlobalLexicals()   // each test262 case is its own realm
        if result.isException {
            failCount += 1
            errors.append("FAIL [\(name)]: \(exceptionText(ctx))")
        } else {
            passCount += 1
            ctx.release(result)
        }
    }
}

// MARK: - The harness's own group

/// A short group that exercises every helper through the registration path (and is the smoke group for it).
final class JustHarnessGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] { [("HarnessSelfCheck", { $0.testHarnessSelfCheck() })] }
}

extension JustTestRunner {
    mutating func testHarnessSelfCheck() {
        let (_, ctx) = makeCtx()
        evalCheck(ctx, "1 + 2", expectInt: 3)
        evalCheckDouble(ctx, "0.5 + 0.25", expect: 0.75)
        evalCheckBool(ctx, "3 > 2", expect: true)
        // The prototype front end has no string literals yet (CORE-03 / PARSE); string checks switch on when it has.
        let probe = ctx.eval(source: "'a' + 'b'", filename: "<probe>", kind: .global)
        let hasStrings = !probe.isException
        if probe.isException { ctx.release(ctx.takeException()) }
        ctx.release(probe)
        if hasStrings { evalCheckStr(ctx, "'a' + 'b'", expect: "ab") }
        evalCheckUndefined(ctx, "void 0")
        evalCheckNull(ctx, "null")
        evalCheckException(ctx, "null.x")
        evalCheckAnyInt(ctx, "7", accept: [7, 8])
        if hasStrings { evalCheckAnyStr(ctx, "'q'", accept: ["q"]) }
        evalCheckAcceptAny(ctx, "throw 1")
        if hasStrings {
            evalTest262(ctx, "assert.sameValue(1 + 1, 2); assert.throws(TypeError, function () { null.x; });", name: "harness/assert-shim")
        }
        // a throwing snippet must not poison the next one (shared context)
        evalCheckException(ctx, "throw new Error('x')")
        evalCheck(ctx, "40 + 2", expectInt: 42)
    }
}
