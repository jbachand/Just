// PromiseCombinatorTests.swift — BLT-29: Promise.all / allSettled / any / race.
// The table is captured from the system jsc (JSC_useJIT=false), one fresh jsc per case:
// `try { (case); drainMicrotasks(); print(String(log)) } catch (e) { print('THROW ' + e) }`. Cases cover microtask
// order (thenable ticks, rejects, empty iterables, pending inputs), the observable call order (C, resolve, @@iterator,
// next, C.resolve, then), IteratorClose on a throwing C.resolve / `then` (not on a throwing iterator), element
// function shapes and [[AlreadyCalled]], custom C and class subclasses, AggregateError's shape.

import XCTest
@testable import Just

final class PromiseCombinatorTests: XCTestCase {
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
    /// The case on a fresh runtime with jsc's drainMicrotasks(); then a drain and `String(log)`.
    private func runFresh(_ src: String, options: JustOptions = JustOptions()) -> String {
        let saved = (rt, ctx)
        rt = JustRuntime(options: options); ctx = rt.newContext()
        ctx.defineFunction(on: ctx.global, name: "drainMicrotasks", length: 0) { c, _, _ in _ = c.drainMicrotasks(); return .undefined }
        defer { ctx = nil; rt.teardown(); (rt, ctx) = saved }
        let r = run("try { " + src + " } catch (e) { var __t = 'THROW ' + e }")
        if r.hasPrefix("THROW") { return r }
        _ = ctx.drainMicrotasks()
        return run("typeof __t === 'string' ? __t : String(log)")
    }

    static let table: [(String, String)] = [
        ("var log = 0; Promise.all([1, Promise.resolve(2)]).then(function(v){ log = log*10 + v[0] + v[1] }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 });", "4356"),
        ("var log = 0; Promise.all([{then: function(r){ r(2) }}, 1]).then(function(v){ log = log*10 + v[0] }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "45267"),
        ("var log = 0; Promise.all([]).then(function(v){ log = log*10 + 9 + v.length }); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 });", "912"),
        ("var log = 0; Promise.allSettled([]).then(function(v){ log = log*10 + 9 + v.length }); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 });", "912"),
        ("var log = 0; Promise.any([]).catch(function(e){ log = log*10 + 9 + e.errors.length }); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 });", "912"),
        ("var log = 0; Promise.race([]).then(function(){ log = 9 }, function(){ log = 8 }); Promise.resolve().then(function(){ log = log*10+1 }).then(function(){ log = log*10+2 });", "12"),
        ("var log = 0; Promise.all([Promise.resolve(1), Promise.reject(2), Promise.reject(3)]).then(function(){ log = 9 }, function(e){ log = log*10+e }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 });", "425"),
        ("var log = 0; Promise.allSettled([Promise.reject(1), 2, {then: function(r, j){ j(3) }}]).then(function(v){ log = log*10 + v.length; log = log*10 + v[0].reason + v[2].reason + v[1].value }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "453667"),
        ("var log = 0; Promise.any([Promise.reject(1), Promise.resolve(2), 3]).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 });", "425"),
        ("var log = 0; Promise.any([Promise.reject(1), {then: function(r, j){ j(2) }}]).catch(function(e){ log = log*10 + e.errors[0] + e.errors[1] + (e instanceof AggregateError ? 10 : 0) }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 }).then(function(){ log = log*10+7 });", "46367"),
        ("var log = 0; Promise.race([{then: function(r){ r(1) }}, Promise.resolve(2)]).then(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 });", "425"),
        ("var log = 0; Promise.race([new Promise(function(){}), Promise.reject(3)]).catch(function(v){ log = log*10+v }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 });", "435"),
        ("var log = 0; var r1, r2; Promise.all([new Promise(function(r){ r1 = r }), new Promise(function(r){ r2 = r })]).then(function(v){ log = log*10 + v[0]*10 + v[1] }); r2(2); Promise.resolve().then(function(){ log = log*10+4; r1(1) }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 });", "4626"),
        ("var log = 0; var c = 0; var it = {}; it[Symbol.iterator] = function(){ return {next: function(){ return {done: false, value: 1} }, return: function(){ c++; return {} }} }; function C(ex){ return new Promise(ex) } C.resolve = function(){ throw 7 }; Promise.all.call(C, it).catch(function(e){ log = e*10 + c });", "71"),
        ("var log = 0; var c = 0; var it = {}; it[Symbol.iterator] = function(){ return {next: function(){ return {done: false, value: 1} }, return: function(){ c++; throw 8 }} }; function C(ex){ return new Promise(ex) } C.resolve = function(){ return {then: function(){ throw 7 }} }; Promise.race.call(C, it).catch(function(e){ log = e*10 + c });", "71"),
        ("var log = 0; var c = 0; var it = {}; it[Symbol.iterator] = function(){ return {next: function(){ throw 3 }, return: function(){ c++ }} }; Promise.any(it).catch(function(e){ log = e*10 + c });", "30"),
        ("var log = 0; var c = 0; var it = {}; it[Symbol.iterator] = function(){ var n = 0; return {next: function(){ return {done: n++ > 1, value: n} }, return: function(){ c++ }} }; Promise.allSettled(it).then(function(v){ log = v.length*10 + c });", "20"),
        ("var log = 0; Promise.all(5).catch(function(e){ log = (e instanceof TypeError) ? 1 : 2 });", "1"),
        ("var log = 0; var s = new Set([1, 2]); Promise.all(s).then(function(v){ log = v[0]*10 + v[1] });", "12"),
        ("var log = 0; Promise.all('ab').then(function(v){ log = v[0] + v[1] === 'ab' ? 1 : 2 });", "1"),
        ("var log = 0; function C(ex){ log = log*10+1; return new Promise(ex) } C.resolve = function(x){ log = log*10+2; return Promise.resolve(x) }; Promise.all.call(C, [5]).then(function(v){ log = log*10 + v[0] });", "125"),
        ("var log = 0; class MyP extends Promise {} var p = MyP.all([1, 2]); log = (p instanceof MyP ? 1 : 0); p.then(function(v){ log = log*10 + v[1] });", "12"),
        ("var log = 0; class MyP extends Promise {} var p = MyP.race([MyP.resolve(3)]); log = (p instanceof MyP ? 1 : 0); p.then(function(v){ log = log*10 + v }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 });", "14356"),
        ("var log = 0; class MyP extends Promise {} MyP.any([MyP.reject(1)]).catch(function(e){ log = log*10 + e.errors[0] }); MyP.allSettled([2]).then(function(v){ log = log*10 + v[0].value }); Promise.resolve().then(function(){ log = log*10+4 }).then(function(){ log = log*10+5 }).then(function(){ log = log*10+6 });", "41256"),
        ("var log = 0; function C(ex){ ex(function(v){ log = log*10 + 1 }, function(e){ log = log*10 + 2; throw 9 }) } C.resolve = 5; try { Promise.all.call(C, []) } catch (e) { log = log*10 + e }", "29"),
        ("var log = 0; var w = []; function C(ex){ ex(function(v){ w.push('r' + v.length) }, function(e){ w.push('j') }) } C.resolve = function(x){ return {then: function(a, b){ a(x) }} }; Promise.all.call(C, [1, 2]); log = JSON.stringify(w);", "[\"r2\"]"),
        ("var log = 0; var th = 0; var p = Promise.resolve(1); p.then = function(a, b){ th++; return Promise.prototype.then.call(this, a, b) }; Promise.all([p, p]).then(function(v){ log = th*10 + v.length });", "22"),
        ("var log = 0; var p = Promise.resolve(1); p.then = 5; Promise.all([p]).catch(function(e){ log = (e instanceof TypeError) ? 1 : 2 });", "1"),
        ("var log = 0; var r = []; Promise.all([1, 2, 3]).then(function(v){ r.push(JSON.stringify(v)) }); Promise.allSettled([1]).then(function(v){ r.push(v[0].status) }); Promise.any([Promise.reject(0), 4]).then(function(v){ r.push(v) }); Promise.race([5]).then(function(v){ r.push(v) }); drainMicrotasks(); log = JSON.stringify(r);", "[\"[1,2,3]\",\"fulfilled\",4,5]"),
        ("var log = ''; var p = Promise.resolve(1); Object.defineProperty(p, 'constructor', {get: function(){ log += 'c'; return Promise }}); Promise.all([p]);", "cc"),
        ("var log = ''; var p = Promise.resolve(1); Object.defineProperty(p, 'then', {get: function(){ log += 't'; return Promise.prototype.then }}); Promise.all([p]);", "t"),
        ("var log = ''; var p = Promise.resolve(1); Object.defineProperty(p, 'constructor', {get: function(){ log += 'c'; return Promise }}); Promise.race([p]); Promise.any([p]); Promise.allSettled([p]);", "cccccc"),
        ("var log = ''; var C = function(ex){ log += 'C'; return new Promise(ex) }; Object.defineProperty(C, 'resolve', {get: function(){ log += 'r'; return function(x){ log += 'R'; return Promise.resolve(x) } }}); var it = {}; it[Symbol.iterator] = function(){ log += 'i'; var n = 0; return {next: function(){ log += 'n'; return {done: n++ >= 2, value: n} }} }; Promise.all.call(C, it); Promise.race.call(C, it); Promise.any.call(C, it); Promise.allSettled.call(C, it);", "CrinRnRnCrinRnRnCrinRnRnCrinRnRn"),
        ("var log = ''; var it = {}; it[Symbol.iterator] = function(){ return {next: function(){ return {done: false, value: 1} }, return: function(){ log += 'R'; return {} }} }; Promise.resolve = function(){ throw 7 }; Promise.all(it).catch(function(e){ log += e });", "R7"),
        ("var log = ''; var it = {}; it[Symbol.iterator] = function(){ return Object.defineProperty({next: function(){ return {done: false, value: 1} }}, 'return', {get: function(){ log += 'g'; return 5 }}) }; Promise.resolve = function(){ throw 7 }; Promise.allSettled(it).catch(function(e){ log += e });", "g7"),
        ("var log = ''; var it = {}; it[Symbol.iterator] = function(){ var n=0; return {next: function(){ n++; if (n > 1) throw 3; return {done: false, value: 1} }, return: function(){ log += 'R' }} }; Promise.all(it).catch(function(e){ log += e });", "3"),
        ("var log = ''; var it = {}; it[Symbol.iterator] = function(){ return {next: function(){ return Object.defineProperty({done: false}, 'value', {get: function(){ throw 4 }}) }, return: function(){ log += 'R' }} }; Promise.race(it).catch(function(e){ log += e });", "4"),
        ("var log = ''; Promise.resolve = function(x){ return {then: function(a, b){ log += typeof a + a.length + a.name + '|' + typeof b + b.length + b.name + ';' }} }; Promise.all([1]); Promise.allSettled([1]); Promise.any([1]); Promise.race([1]);", "function1|function1;function1|function1;function1|function1;function1|function1;"),
        ("var log = ''; var fs = []; Promise.resolve = function(x){ return {then: function(a, b){ fs.push(a, b) }} }; Promise.all([1,2]).then(function(v){ log += JSON.stringify(v) }); fs[0](5); fs[0](6); fs[2](7);", "[5,7]"),
        ("var log = ''; var fs = []; Promise.resolve = function(x){ return {then: function(a, b){ fs.push(a, b) }} }; Promise.allSettled([1,2]).then(function(v){ log += JSON.stringify(v) }); fs[0](5); fs[1](6); fs[3](7); fs[2](8);", "[{\"status\":\"fulfilled\",\"value\":5},{\"status\":\"rejected\",\"reason\":7}]"),
        ("var log = ''; var fs = []; Promise.resolve = function(x){ return {then: function(a, b){ fs.push(a, b) }} }; Promise.any([1,2]).catch(function(v){ log += JSON.stringify(v.errors) }); fs[1](5); fs[1](6); fs[3](7);", "[5,7]"),
        ("var log = ''; var fs = []; Promise.resolve = function(x){ return {then: function(a, b){ fs.push(a, b) }} }; Promise.all([1]).then(function(v){ log += JSON.stringify(v) }); var r = fs[0](5); log += String(r) + ';';", "undefined;[5]"),
        ("var log = ''; var fs = []; Promise.resolve = function(x){ return {then: function(a, b){ fs.push(a, b) }} }; Promise.all([1,2]); Promise.race([1,2]); Promise.any([3,4]); log = JSON.stringify([fs[1] === fs[3], fs[4] === fs[6], fs[5] === fs[7], fs[8] === fs[10], fs[9] === fs[11]]);", "[true,true,true,true,false]"),
        ("var log = ''; Promise.any([]).catch(function(e){ log = Object.getOwnPropertyNames(e)[0] + ',' + Object.getOwnPropertyNames(e)[1] + '|' + JSON.stringify(Object.getOwnPropertyDescriptor(e, 'cause')) + '|' + JSON.stringify(Object.getOwnPropertyDescriptor(e, 'errors')) + '|' + e.hasOwnProperty('message') + (e instanceof AggregateError) });", "cause,errors|{\"writable\":true,\"enumerable\":false,\"configurable\":true}|{\"value\":[],\"writable\":true,\"enumerable\":false,\"configurable\":true}|falsetrue"),
        ("var log = ''; Promise.all([1]).then(function(v){ log = JSON.stringify(Object.getOwnPropertyDescriptor(v, 0)) + Array.isArray(v) });", "{\"value\":1,\"writable\":true,\"enumerable\":true,\"configurable\":true}true"),
        ("var log = ''; Promise.allSettled([1, Promise.reject(2)]).then(function(v){ log = JSON.stringify(v) + JSON.stringify(Object.keys(v[0])) + (Object.getPrototypeOf(v[1]) === Object.prototype) });", "[{\"status\":\"fulfilled\",\"value\":1},{\"status\":\"rejected\",\"reason\":2}][\"status\",\"value\"]true"),
        ("var log = ''; Promise.all(undefined).catch(function(e){ log = e.constructor.name });", "TypeError"),
        ("var log = ''; var it = {}; it[Symbol.iterator] = function(){ return {next: function(){ return 5 }} }; Promise.all(it).catch(function(e){ log = String(e) });", "TypeError: Iterator result interface is not an object."),
        ("var log = ''; function C(ex){ return new Promise(ex) } C.resolve = function(){ return null }; Promise.any.call(C, [1]).catch(function(e){ log = e.constructor.name });", "TypeError"),
        ("var log = ''; function C(ex){ return new Promise(ex) } C.resolve = function(){ return 5 }; Promise.allSettled.call(C, [1]).catch(function(e){ log = String(e) });", "TypeError: then is not a function"),
        ("var log = ''; log = JSON.stringify([Promise.all.length, Promise.all.name, Promise.allSettled.name, Promise.any.length, Promise.race.name]);", "[1,\"all\",\"allSettled\",1,\"race\"]"),
        ("var log = 0; var big = []; for (var i = 0; i < 300; i++) big.push(i % 3 ? i : Promise.resolve(i)); Promise.all(big).then(function(v){ var s = 0; for (var i = 0; i < v.length; i++) s += v[i]; log = s });", "44850"),
        ("var log = 0; async function f(){ var v = await Promise.all([1, Promise.resolve(2), {then: function(r){ r(3) }}]); log = '' + v[0] + v[1] + v[2] } f();", "123"),
    ]

    func testMatchesJSC() {
        var compiled = 0
        for (src, want) in PromiseCombinatorTests.table {
            let got = runFresh(src)
            if got.contains("unsupported") || got.contains("not supported") {
                if ProcessInfo.processInfo.environment["JUST_PROMISE_SKIPS"] != nil { print("SKIP", got.prefix(60), "<=", src.prefix(80)) }
                continue
            }
            compiled += 1
            XCTAssertEqual(got, want, src)
        }
        print("PromiseCombinatorTests: \(compiled)/\(PromiseCombinatorTests.table.count) cases compiled")
        XCTAssertEqual(compiled, PromiseCombinatorTests.table.count)
    }

    func testWithPassesOff() {
        for (v, passes) in JustPassesOff.configs {
            do {
                let probe = JustRuntime(options: JustPassesOff.options(passes))
                JustPassesOff.assertTookEffect(probe.heap, passes, v)
                probe.teardown()
            }
            for (src, want) in PromiseCombinatorTests.table {
                let got = runFresh(src, options: JustPassesOff.options(passes))
                if got.contains("unsupported") || got.contains("not supported") { continue }
                XCTAssertEqual(got, want, "\(v): \(src)")
            }
        }
    }

    /// Texts: the JustMsg rows (probes rt.promiseAll*, rt.promiseRaceNotCtor).
    func testErrorTexts() {
        let sync: [(String, JustMsg)] = [
            ("Promise.all.call(5, [])", .promiseThisNotObject),
            ("Promise.allSettled.call(undefined, [])", .promiseThisNotObject),
            ("Promise.race.call({}, [])", .promiseArgNotConstructor),
            ("Promise.any.call(function(){}.bind(), [])", .promiseNoResolveFunction),
        ]
        for (src, m) in sync { XCTAssertEqual(run(src), "THROW TypeError: " + justMsgText(m).description, src) }
        // (setup, the combinator call): the promise is rejected with the text
        let rejected: [(String, String, JustMsg)] = [
            ("function C(x){ return new Promise(x) } C.resolve = 5;", "Promise.all.call(C, [])", .promiseResolveNotFunction),
            ("var p = Promise.resolve(1); p.then = 5;", "Promise.race([p])", .promiseCombinatorThenNotFunction),
            ("", "Promise.any(5)", .genericTypeError),
            ("", "Promise.allSettled({})", .genericTypeError),
            ("var it = {}; it[Symbol.iterator] = function(){ return {next: 5} };", "Promise.all(it)", .genericTypeError),
        ]
        for (setup, call, m) in rejected {
            XCTAssertEqual(runFresh("var log; " + setup + " " + call + ".catch(function(e){ log = String(e) })"),
                           "TypeError: " + justMsgText(m).description, call)
        }
    }

    /// Combinators attach handlers to every input: no unhandled-rejection event for an input, one for the result.
    func testRejectionHook() {
        var events: [Bool] = []
        rt.onPromiseRejection = { _, _, handled in events.append(handled) }
        _ = run("Promise.all([1, Promise.resolve(2)]); Promise.allSettled([Promise.reject(1)]); Promise.race([2]);")
        _ = ctx.drainMicrotasks()
        XCTAssertEqual(events, [false, true])                 // the rejected input, then its handler
        events.removeAll()
        _ = run("Promise.all([Promise.resolve(), 2]).then(function(){})")
        _ = ctx.drainMicrotasks()
        XCTAssertEqual(events, [])
        _ = run("Promise.any([])")
        _ = ctx.drainMicrotasks()
        XCTAssertEqual(events, [false])                       // the result promise, rejected with no handler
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
        assertNoLeak("var u = 0;", "Promise.all([{}, Promise.resolve({}), {then: function(r){ r({}) }}]).then(function(v){ return v })")
        assertNoLeak("var u = 0;", "Promise.allSettled([Promise.reject({}), {}]).then(function(v){ return v })")
        assertNoLeak("var u = 0;", "Promise.any([Promise.reject({}), Promise.reject({})]).catch(function(e){ return e })")
        assertNoLeak("var u = 0;", "Promise.any([]).catch(function(){}); Promise.all([]); Promise.race([])")
        assertNoLeak("var u = 0;", "Promise.race([new Promise(function(){}), Promise.resolve({})]).then(function(){})")
        assertNoLeak("var u = 0;", "Promise.all([new Promise(function(){}), 1]).then(function(){})")      // pending forever
        assertNoLeak("var u = 0;", "Promise.all([Promise.reject({}), new Promise(function(){})]).catch(function(){})")
        assertNoLeak("var u = 0;", "Promise.all(5).catch(function(){}); var it = {}; it[Symbol.iterator] = function(){ return {next: function(){ return {done: false, value: {}} }, return: function(){ return {} }} }; var o = Promise.resolve; Promise.resolve = function(){ throw {} }; Promise.any(it).catch(function(){}); Promise.resolve = o")
        assertNoLeak("function C(ex){ return new Promise(ex) } C.resolve = function(x){ return Promise.resolve(x) };",
                     "Promise.all.call(C, [{}, 2]).then(function(){}); Promise.allSettled.call(C, [Promise.reject({})]).then(function(){}); Promise.any.call(C, [Promise.reject({})]).catch(function(){})")
        assertNoLeak("var fs = []; var origResolve = Promise.resolve; function fake(x){ return {then: function(a, b){ fs.push(a, b) }} }",
                     "Promise.resolve = fake; Promise.all([1, 2]); Promise.allSettled([3]); Promise.resolve = origResolve; fs[0]({}); fs[4]({}); fs = []")
    }
}
