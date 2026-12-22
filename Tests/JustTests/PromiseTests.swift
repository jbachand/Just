// PromiseTests.swift — BLT-28: the Promise family, the job ring and queueMicrotask.
// Ordering tables are captured from the system jsc (JSC_useJIT=false): `(case); drainMicrotasks(); print(String(log))`;
// the microtask order of every job is in the log's digits. Error texts are the JustMsg rows (probed, ErrorTextTests).

import XCTest
@testable import Just

final class PromiseTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }
    /// `runAsync` on a fresh runtime (order cases must not see each other's pending jobs).
    private func runFresh(_ src: String, options: JustOptions = JustOptions()) -> String {
        let saved = (rt, ctx)
        rt = JustRuntime(options: options); ctx = rt.newContext()
        // the jsc shell's drainMicrotasks(), which some captured cases call
        ctx.defineFunction(on: ctx.global, name: "drainMicrotasks", length: 0) { c, _, _ in _ = c.drainMicrotasks(); return .undefined }
        defer { ctx = nil; rt.teardown(); (rt, ctx) = saved }
        return runAsync(src)
    }
    private func runAsync(_ src: String, read: String = "log") -> String {
        let r = run(src)
        if r.hasPrefix("THROW") { return r }
        _ = ctx.drainMicrotasks()
        return run(read)
    }

    /// jsc-captured: then chains, thenables, resolve-with-promise ticks, async/await interleaving, finally, species.
    static let orderTable: [(String, String)] = [
        ("var log = 0; var p = Promise.resolve(); p.then(function(){ log = log*10+1 }).then(function(){ log = log*10+3 }); p.then(function(){ log = log*10+2 }).then(function(){ log = log*10+4 });", "1234"),
        ("var log = 0; new Promise(function(r){ r(Promise.resolve()) }).then(function(){ log = log*10+9 }); var q = Promise.resolve(); q.then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 }).then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 });", "12934"),
        ("var log = 0; var p = Promise.resolve(1); log = Promise.resolve(p) === p ? 1 : 2;", "1"),
        ("var log = 0; Promise.resolve({then: function(r){ r(5) }}).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 }).then(function(){ log = log*10+3 });", "1523"),
        ("var log = 0; Promise.resolve({then: function(r, j){ r(5); j(6); throw 7 }}).then(function(v){ log = v }, function(e){ log = e + 100 });", "5"),
        ("var log = 0; Promise.reject(3).then(function(){ log = 1 }).catch(function(e){ log = e });", "3"),
        ("var log = 0; Promise.resolve(1).then(function(){ throw 4 }).then(null, function(e){ log = e*10 });", "40"),
        ("var log = 0; Promise.resolve(2).finally(function(){ log = log*10+1 }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 });", "132456"),
        ("var log = 0; Promise.reject(2).finally(function(){ log = log*10+1 }).catch(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 });", "132456"),
        ("var log = 0; Promise.resolve(2).finally(function(){ throw 8 }).catch(function(v){ log = v });", "8"),
        ("var log = 0; Promise.resolve(2).finally(function(){ return Promise.reject(9) }).catch(function(v){ log = v });", "9"),
        ("var log = 0; Promise.resolve(2).finally(7).then(function(v){ log = v });", "2"),
        ("var log = 0; async function f(){ log = log*10+1; await null; log = log*10+3 } f(); Promise.resolve().then(function(){ log = log*10+4 }); log = log*10+2;", "1234"),
        ("var log = 0; async function f(){ return Promise.resolve(1) } f().then(function(){ log = log*10+9 }); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 }).then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 });", "12934"),
        ("var log = 0; async function f(){ await Promise.resolve(); log = log*10+9 } f(); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 });", "912"),
        ("var log = 0; async function f(){ var p = new Promise(function(r){ r(1) }); await p; log = log*10+9 } f(); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 });", "912"),
        ("var log = 0; var w = Promise.withResolvers(); w.promise.then(function(v){ log = v }); w.resolve(7);", "7"),
        ("var log = 0; var w = Promise.withResolvers(); w.promise.catch(function(v){ log = v }); w.reject(8); w.resolve(1);", "8"),
        ("var log = 0; Promise.try(function(a, b){ return a + b }, 2, 3).then(function(v){ log = v });", "5"),
        ("var log = 0; Promise.try(function(){ throw 6 }).catch(function(v){ log = v });", "6"),
        ("var log = 0; new Promise(function(){ throw 5 }).catch(function(e){ log = e });", "5"),
        ("var log = 0; new Promise(function(r, j){ r(1); j(2); throw 3 }).then(function(v){ log = v }, function(e){ log = e + 10 });", "1"),
        ("var log = 0; var o = {then: function(a, b){ log = 5; return 7 }}; log = log*10 + Promise.prototype.catch.call(o, 1);", "7"),
        ("var log = 0; var o = {then: function(a, b){ log = (a === 4 ? 1 : 0) + (b === 4 ? 2 : 0); return 7 }}; Promise.prototype.finally.call(o, 4);", "3"),
        ("var log = 0; var p = Promise.resolve(); var p2 = p.then(); log = (p2 !== p ? 1 : 0) + (Object.getPrototypeOf(p2) === Promise.prototype ? 2 : 0);", "3"),
        ("var log = 0; var p = Promise.resolve(3); p.then(function(v){ log = log*10+v; return {then: function(r){ r(4) }} }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 });", "312456"),
        ("var log = 0; var p = Promise.resolve(); p.then(function(){ return p2 }); var p2 = p.then(function(){ return p2 }); p2.catch(function(e){ log = Object.getPrototypeOf(e) === TypeError.prototype ? 1 : 2 });", "1"),
        ("var log = 0; async function a(){ await 0; log = log*10+1; await 0; log = log*10+4 } async function b(){ await Promise.resolve(); log = log*10+2; await {then: function(r){ r() }}; log = log*10+5 } a(); b(); Promise.resolve().then(function(){ log = log*10+3 });", "12345"),
        ("var log = 0; async function f(){ try { await Promise.reject(4) } catch (e) { log = e } } f();", "4"),
        ("var log = 0; async function f(){ throw 3 } f().catch(function(e){ log = e*10 }); Promise.resolve().then(function(){ log = log + 1 });", "31"),
        ("var log = 0; var thenCalls = 0; var p = Promise.resolve(1); p.then = function(a, b){ thenCalls++; return Promise.prototype.then.call(this, a, b) }; async function f(){ await p; log = thenCalls*10 } f();", "0"),
        ("var log = 0; var p = Promise.resolve(1); p.then = function(a, b){ log = log*10+7; return Promise.prototype.then.call(this, a, b) }; new Promise(function(r){ r(p) }).then(function(){ log = log*10+8 });", "78"),
        ("var log = 0; Promise.resolve(1).then(2, 3).then(function(v){ log = v });", "1"),
        ("var log = 0; function C(ex){ log = log*10+1; return new Promise(ex) } Object.defineProperty(C, Symbol.species, {value: C}); var p = Promise.resolve(4); p.constructor = C; p.then(function(v){ log = log*10+v });", "14"),
        ("var log = 0; function C(ex){ log = log*10+1; return new Promise(ex) } var p = Promise.resolve(4); p.constructor = C; p.then(function(v){ log = log*10+v });", "4"),
        ("var log = 0; function C(ex){ log = log*10+1; return new Promise(ex) } Object.defineProperty(C, Symbol.species, {value: C}); var p = Promise.resolve(4); p.constructor = C; p.finally(function(){ log = log*10+2 }).then(function(v){ log = log*10+v });", "1214"),
        ("var log = 0; function C(ex){ log = log*10+1; ex(function(v){ log = log*10+v }, function(){}) } var r = Promise.resolve.call(C, 7); log = log*10 + (r === undefined ? 5 : 6);", "176"),
        ("var log = 0; function C(ex){ log = log*10+1; ex(function(){}, function(v){ log = log*10+v }) } Promise.reject.call(C, 3);", "13"),
        ("var log = 0; function C(ex){ log = log*10+1; return new Promise(ex) } var p = Promise.resolve(1); log = Promise.resolve.call(C, p) === p ? 2 : 3;", "2"),
        ("var log = 0; function C(ex){ log = log*10+1; return new Promise(ex) } var p = Promise.resolve(1); p.constructor = C; log = log*10 + (Promise.resolve.call(C, p) === p ? 2 : 3);", "2"),
        ("var log = 0; var w = Promise.withResolvers.call(function(ex){ ex(function(v){ log = v }, function(){}) }); w.resolve(9);", "9"),
        ("var log = 0; function C(ex){ log = log*10+1; return new Promise(ex) } Promise.try.call(C, function(){ return 2 }).then(function(v){ log = log*10+v });", "12"),
        ("var log = 0; var a = Promise.resolve(1); var b = a.then(function(v){ return v + 1 }); var c = b.then(function(v){ return Promise.resolve(v * 10) }); c.then(function(v){ log = v });", "20"),
        ("var log = 0; var t = {then: function(r){ log = log*10+1; r(2) }}; Promise.resolve(t).then(function(v){ log = log*10+v }); log = log*10+3;", "312"),
        ("var log = 0; Promise.resolve().then(function(){ log = log*10+1; return {then: 5} }).then(function(v){ log = log*10 + (v.then) });", "15"),
        ("var log = 0; var th = {}; var gets = 0; Object.defineProperty(th, Symbol.iterator, {value: 0}); var t2 = {get then(){ gets++; return function(r){ r(gets) } }}; Promise.resolve(t2).then(function(v){ log = v*10 + gets });", "11"),
        ("var log = 0; var p = Promise.resolve(1); var gets = 0; Object.defineProperty(p, Symbol.iterator, {value: 0}); var c = {get constructor(){ gets++; return Promise }}; p.then(function(){ log = gets });", "0"),
        ("var log = 0; async function f(){ var p = Promise.resolve(1); var n = 0; var o = Object.create(p); await 0; log = 1 } f();", "1"),
        ("var log = 0; var p = Promise.resolve(1); var gets = 0; Object.defineProperty(p, 1, {get: function(){ gets++; return 0 }}); var c = Object.defineProperty(p, 2, {value: 0}); async function f(){ await p; log = log*10+1 } f(); log = log*10+2;", "21"),
        ("var log = 0; var resolveP; var p = new Promise(function(r){ resolveP = r }); p.then(function(v){ log = log*10+v }); resolveP(3); resolveP(4); Promise.resolve().then(function(){ log = log*10+5 });", "35"),
        ("var log = 0; Promise.reject(1).then(function(){ log = 9 }).then(function(){ log = 8 }, function(e){ log = log*10+e }); Promise.resolve().then(function(){ log = log*10+2 }).then(function(){ log = log*10+3 });", "213"),
        ("var log = 0; Promise.resolve(Promise.reject(4)).catch(function(e){ log = e });", "4"),
        ("var log = 0; var f1 = function(){ log = log*10+1 }; var p = Promise.resolve(); p.then(f1); p.then(f1); p.then(function(){ log = log*10+2 });", "112"),
        ("var log = 0; Promise.resolve(2).finally(function(){ log = log*10+1 }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "1324567"),
        ("var log = 0; Promise.resolve(2).finally(function(){ log = log*10+1; return 9 }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "1324567"),
        ("var log = 0; Promise.resolve(2).finally(function(){ log = log*10+1; return {} }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "1324567"),
        ("var log = 0; Promise.resolve(2).finally(function(){ log = log*10+1; return Promise.resolve(8) }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "1342567"),
        ("var log = 0; Promise.resolve(2).finally(function(){ log = log*10+1; return {then: function(r){ r() }} }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "1342567"),
        ("var log = 0; var t = 0; var o = Promise.prototype.then; Promise.prototype.then = function(a,b){ t++; return o.call(this,a,b) }; Promise.resolve(2).finally(function(){ log = log*10+1 }); drainMicrotasks(); log = t;", "3"),
        ("var log = 0; Promise.resolve(2).then(function(v){ log = log*10+1; return Promise.resolve(v) }).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "1345267"),
        ("var log = 0; Promise.reject(2).finally(function(){ log = log*10+1 }).catch(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+3 }).then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "1324567"),
    ]

    /// Cases that need Function.prototype.call/bind (BLT-03) are skipped while it is missing.
    private func blocked(_ src: String) -> Bool {
        (src.contains(".call(") || src.contains(".bind(")) && run("(function(){}).call === undefined ? 1 : 0") == "1"
    }

    func testOrderMatchesJSC() {
        var compiled = 0
        for (src, want) in PromiseTests.orderTable where !blocked(src) {
            let got = runFresh(src)
            if got.contains("unsupported") || got.contains("not supported") {           // construct not compiled yet (PARSE-16)
                if ProcessInfo.processInfo.environment["JUST_PROMISE_SKIPS"] != nil { print("SKIP", got.prefix(60), "<=", src.prefix(80)) }
                continue
            }
            compiled += 1
            XCTAssertEqual(got, want, src)
        }
        print("PromiseTests: \(compiled)/\(PromiseTests.orderTable.count) order cases compiled")
        XCTAssertGreaterThan(compiled, PromiseTests.orderTable.count * 3 / 4)
    }

    func testOrderWithPassesOff() {
        for (v, passes) in JustPassesOff.configs {
            do {
                let probe = JustRuntime(options: JustPassesOff.options(passes))
                JustPassesOff.assertTookEffect(probe.heap, passes, v)
                probe.teardown()
            }
            for (src, want) in PromiseTests.orderTable where !blocked(src) {
                let got = runFresh(src, options: JustPassesOff.options(passes))
                if got.contains("unsupported") || got.contains("not supported") { continue }
                XCTAssertEqual(got, want, "\(v): \(src)")
            }
        }
    }

    /// Texts: the JustMsg rows (captured from jsc by Scripts/just_jsc_texts.sh).
    func testErrorTexts() {
        let cases: [(String, JustMsg)] = [
            ("Promise(function(){})", .promiseCtorNoNew),
            ("new Promise(1)", .promiseExecutorNotFunction),
            ("Promise.prototype.then.call(1)", .promiseThisNotPromise),
            ("Promise.prototype.then.call({})", .promiseThisNotPromise),
            ("Promise.resolve.call(1)", .promiseThisNotObject),
            ("Promise.reject.call(1)", .promiseThisNotObject),
            ("Promise.try.call(1)", .promiseThisNotObject),
            ("Promise.prototype.finally.call(1)", .promiseThisNotObject),
            ("Promise.prototype.catch.call({})", .promiseThenNotFunction),
            ("Promise.prototype.catch.call(1)", .promiseThenNotFunction),
            ("Promise.prototype.finally.call({})", .promiseThenNotFunction),
            ("Promise.resolve.call({})", .promiseArgNotConstructor),
            ("Promise.withResolvers.call(1)", .promiseArgNotConstructor),
            ("Promise.reject.call(function(){}.bind())", .promiseNoResolveFunction),
            ("Promise.resolve.call(function(ex){ ex(undefined, function(){}) })", .promiseNoResolveFunction),
            ("Promise.resolve.call(function(ex){ ex(function(){}, 1) })", .promiseNoRejectFunction),
            ("Promise.resolve.call(function(ex){ ex(function(){}, function(){}); ex() })", .promiseResolveAlreadySet),
            ("Promise.resolve.call(function(ex){ ex(undefined, function(){}); ex() })", .promiseRejectAlreadySet),
            ("var p = Promise.resolve(); var c = {}; Object.defineProperty(c, Symbol.species, {value: 5}); p.constructor = c; p.then()", .promiseSpeciesNotConstructor),
            ("var p = Promise.resolve(); p.constructor = 5; p.then()", .promiseConstructorNotObject),
            ("var p = Promise.resolve(); p.constructor = 5; p.finally(function(){})", .promiseConstructorNotObject),
        ]
        for (src, m) in cases where !blocked(src) {
            let got = run(src)
            if got.contains("unsupported") { continue }
            XCTAssertEqual(got, "THROW TypeError: " + justMsgText(m).description, src)
        }
        // jsc: a non-callable onFinally skips the species lookup; Promise.try's constructor check is jsc's generic text.
        if !blocked(".call(") { XCTAssertEqual(run("var o = {constructor: 5, then: function(){ return 1 }}; Promise.prototype.finally.call(o, 1)"), "1") }
        if !blocked(".call(") { XCTAssertEqual(run("Promise.try.call({})"), "THROW TypeError: Object is not a constructor") }
    }

    func testSelfResolutionRejectsWithTypeError() {
        XCTAssertEqual(runAsync("var log = 0; var r; var p = new Promise(function(f){ r = f }); r(p); p.catch(function(e){ log = Object.getPrototypeOf(e) === TypeError.prototype ? 1 : 2 });"), "1")
    }

    func testFunctionShapes() {
        // resolving functions (length 1) and the capability executor (length 2), as jsc.
        XCTAssertEqual(run("var r0, r1; new Promise(function(a, b){ r0 = a; r1 = b }); r0.length * 10 + r1.length"), "11")
        if !blocked(".call(") { XCTAssertEqual(run("var ex; Promise.resolve.call(function(e){ ex = e; e(function(){}, function(){}) }, 1); ex.length"), "2") }
        XCTAssertEqual(run("var w = Promise.withResolvers(); (Object.getPrototypeOf(w.promise) === Promise.prototype ? 1 : 0) + (w.resolve.length === 1 ? 2 : 0)"), "3")
    }

    // MARK: queueMicrotask (HTML; WebKit texts from Tools/just-idl/Emitter/webkit_probe)

    func testQueueMicrotask() {
        justInstallQueueMicrotask(rt.heap, rt.heap.pointee.realm.pointee.global)
        // FIFO with promise jobs (HTML: the same microtask queue).
        XCTAssertEqual(runAsync("var log = 0; queueMicrotask(function(){ log = log*10+1 }); Promise.resolve().then(function(){ log = log*10+2 }); queueMicrotask(function(){ log = log*10+3 });"), "123")
        XCTAssertEqual(runAsync("var log = 0; Promise.resolve().then(function(){ queueMicrotask(function(){ log = log*10+3 }); log = log*10+1 }).then(function(){ log = log*10+2 });"), "132")
        let webkit = try! String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Golden/bindings.webkit.txt"), encoding: .utf8)
        for (src, line) in [("queueMicrotask(1)", "return queueMicrotask(1)\t=> "), ("queueMicrotask()", "return queueMicrotask()\t=> ")] {
            let got = run(src)
            XCTAssertTrue(got.hasPrefix("THROW "))
            XCTAssertTrue(webkit.contains(line + got.dropFirst(6) + "\n"), "not the WebKit capture: \(got)")
        }
        XCTAssertEqual(run("queueMicrotask.length"), "1")
        XCTAssertEqual(run("queueMicrotask(function(){})"), "undefined")
        _ = ctx.drainMicrotasks()
        // A throwing callback goes to the error hook and the drain goes on.
        XCTAssertEqual(runAsync("var log = 0; queueMicrotask(function(){ throw 1 }); queueMicrotask(function(){ log = 2 });"), "2")
    }

    // MARK: Job ring

    func testRingGrowsAndKeepsFIFO() {
        XCTAssertEqual(runAsync("var log = 0; var p = Promise.resolve(); for (var i = 0; i < 100; i++) p.then(function(){ log = log + 1 }); p.then(function(){ log = log * 2 });"), "200")
        XCTAssertEqual(runAsync("var log = 0; function step(n){ if (n > 0) return Promise.resolve(n - 1).then(step); log = 7 } step(500);"), "7")
    }

    func testNestedDrainIsBounded() {
        let h = rt.heap
        nestedRan = -1
        justEnqueueHostJob(h, { hp, _, _, _ in nestedRan = justRunJobs(justHeap(hp)) })
        _ = run("var log = 0; var p = Promise.resolve(); for (var i = 0; i < 1500; i++) p.then(function(){ log = log + 1 });")
        let total = ctx.drainMicrotasks()
        XCTAssertEqual(nestedRan, justMaxJobsPerNestedDrain)
        XCTAssertEqual(total, 1501 - justMaxJobsPerNestedDrain)
        XCTAssertEqual(run("log"), "1500")
    }

    // MARK: Rejection tracking (JustRuntime.onPromiseRejection, D46)

    func testRejectionHook() {
        var events: [(Bool, String)] = []
        rt.onPromiseRejection = { [unowned self] _, reason, handled in events.append((handled, self.ctx.string(of: reason) ?? "?")) }
        _ = runAsync("var p = Promise.reject(5);")
        XCTAssertEqual(events.map { $0.0 }, [false])
        _ = runAsync("p.catch(function(){});")
        XCTAssertEqual(events.map { $0.0 }, [false, true])
        XCTAssertEqual(events.map { $0.1 }, ["5", "5"])
        events.removeAll()
        _ = runAsync("Promise.reject(1).catch(function(){}); new Promise(function(r, j){ j(2) }).then(null, function(){});")
        XCTAssertEqual(events.map { $0.0 }, [false, true, false, true])
        events.removeAll()
        // Handled before rejection: no event. An async function's rejected promise with no handler: one event.
        _ = runAsync("var q = new Promise(function(r, j){ setTimeoutLike = j }); var setTimeoutLike; q.catch(function(){}); setTimeoutLike(3);")
        XCTAssertEqual(events.count, 0)
        _ = runAsync("async function f(){ throw 4 } f();")
        XCTAssertEqual(events.map { $0.0 }, [false])
        events.removeAll()
        // await counts as a handler.
        _ = runAsync("async function g(){ try { await Promise.reject(6) } catch (e) {} } g();")
        XCTAssertEqual(events.map { $0.0 }, [false, true])
        rt.onPromiseRejection = nil
    }

    // MARK: Leaks

    private func assertNoLeak(_ setup: String, _ body: String, file: StaticString = #file, line: UInt = #line) {
        let s = run(setup)
        XCTAssertFalse(s.hasPrefix("THROW"), s, file: file, line: line)
        _ = run(body); _ = ctx.drainMicrotasks()
        let live = rt.stats.liveObjects, pay = justPayloadLive
        for _ in 0..<30 { _ = run(body); _ = ctx.drainMicrotasks() }
        XCTAssertEqual(rt.stats.liveObjects, live, body, file: file, line: line)
        XCTAssertEqual(justPayloadLive, pay, body, file: file, line: line)
    }

    func testNoLeaks() {
        assertNoLeak("var u = 0;", "Promise.resolve({}).then(function(v){ return {} }).then(function(){ throw {} }).catch(function(e){ return e })")
        assertNoLeak("var u = 0;", "new Promise(function(r){ r(Promise.resolve({})) }).then(function(){})")
        assertNoLeak("var u = 0;", "Promise.resolve({then: function(r){ r({}) }}).then(function(){})")
        assertNoLeak("var u = 0;", "Promise.reject({}).finally(function(){}).catch(function(){}); Promise.resolve({}).finally(function(){ return {} })")
        assertNoLeak("var u = 0;", "var w = Promise.withResolvers(); w.promise.then(function(){}); w.resolve({}); w = 0")
        assertNoLeak("var u = 0;", "Promise.try(function(a){ return a }, {}).then(function(){})")
        assertNoLeak("function C(ex){ return new Promise(ex) } Object.defineProperty(C, Symbol.species, {value: C});",
                     "var p = Promise.resolve({}); p.constructor = C; p.then(function(){}).finally(function(){}); Promise.reject.call(C, {}).catch(function(){}); p = 0")
        assertNoLeak("var u = 0;", "new Promise(function(){}).then(function(){})")      // pending forever: goes with its promise
        assertNoLeak("async function f(a){ var b = await Promise.resolve(a); return Promise.resolve({}) } var u = 0;", "f({}).then(function(){})")
        assertNoLeak("var u = 0;", "Promise.reject({})")                                 // unhandled
    }
}

nonisolated(unsafe) var nestedRan = -1
