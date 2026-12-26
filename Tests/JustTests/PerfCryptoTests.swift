// PerfCryptoTests.swift — BRG-08: performance (HR-Time, Performance Timeline, User Timing, PerformanceObserver) and
// crypto (getRandomValues, randomUUID, subtle.digest): shapes, hr-time / user-timing / WebCryptoAPI-style checks.
// Web-API error texts are JeffJS's / the app polyfill's (JeffJSWebAPIsBridge.swift, NavigationTiming.swift).

import XCTest
@testable import Just

final class PerfCryptoTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var errors: [String] = []

    override func setUp() { makeRuntime() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func makeRuntime(scope: JustGlobalScope = .window, clock: JustClock? = nil) {
        var o = JustOptions(); o.globalScope = scope
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        if let clock { rt.clock = clock; ctx.resetTimeOrigin() }
        errors = []
        rt.onError = { [unowned self] e in
            let text = self.ctx.string(of: e) ?? "?"
            self.errors.append(text)
            let oe = self.ctx.get(self.ctx.global, "onerror")
            defer { self.ctx.release(oe) }
            if self.ctx.isCallable(oe) {
                let m = self.ctx.string(text)
                let r = self.ctx.call(oe, this: self.ctx.global, args: [m])
                self.ctx.release(m); self.ctx.release(r)
                if self.ctx.hasException { self.ctx.release(self.ctx.takeException()) }
            }
        }
        ctx.installTimers()
        _ = ctx.eval(source: "var window = globalThis; var log = []; function L(x){ log.push(String(x)) }", filename: "h.js")
    }

    @discardableResult
    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }
    private func sync(_ body: String) -> String {
        run("(function(){ try { var r = (function(){\(body)})(); return 'OK ' + String(r) } catch (e) { return (e && e.name) + ': ' + (e && e.message) } })()")
    }
    private func probe(_ body: String) -> String {
        run("log = []")
        let r = run("(function(){ try { (function(){\(body)})() } catch (e) { L('sync ' + e) } })()")
        XCTAssertFalse(r.hasPrefix("THROW"), r)
        ctx.drainMicrotasks()
        rt.runLoop()
        return run("log.join(',')")
    }
    // MARK: Surface

    func testSurfaceShapes() {
        XCTAssertEqual(sync("return Object.getOwnPropertyNames(Performance.prototype).join()"),
                       "OK constructor,timeOrigin,timing,now,toJSON,getEntries,getEntriesByType,getEntriesByName,clearResourceTimings,setResourceTimingBufferSize,mark,clearMarks,measure,clearMeasures")
        XCTAssertEqual(sync("return Object.getOwnPropertyNames(PerformanceEntry.prototype).join()"), "OK constructor,name,entryType,startTime,duration,toJSON")
        XCTAssertEqual(sync("return Object.getOwnPropertyNames(PerformanceObserver.prototype).join()"), "OK constructor,observe,disconnect,takeRecords")
        XCTAssertEqual(sync("return Object.getOwnPropertyNames(Crypto.prototype).join()"), "OK constructor,subtle,getRandomValues,randomUUID")
        XCTAssertEqual(sync("return Object.getOwnPropertyNames(SubtleCrypto.prototype).join()"),
                       "OK constructor,encrypt,decrypt,sign,verify,digest,generateKey,deriveKey,deriveBits,importKey,exportKey,wrapKey,unwrapKey")
        XCTAssertEqual(sync("return Object.getPrototypeOf(PerformanceMark.prototype) === PerformanceEntry.prototype"), "OK true")
        XCTAssertEqual(sync("return [Performance.length, PerformanceMark.length, PerformanceObserver.length, Crypto.length].join()"), "OK 0,1,1,0")
        XCTAssertEqual(sync("return Object.keys(performance.toJSON()).join()"), "OK timeOrigin")
        XCTAssertEqual(sync("return Object.getOwnPropertyNames(globalThis).filter(function(k){ return k == 'crypto' || k == 'performance' }).join()"),
                       "OK crypto,performance")
        XCTAssertEqual(sync("return JSON.stringify(PerformanceObserver.supportedEntryTypes)"),
                       "OK [\"event\",\"first-input\",\"largest-contentful-paint\",\"mark\",\"measure\",\"navigation\",\"paint\",\"resource\"]")
        XCTAssertEqual(sync("var a = PerformanceObserver.supportedEntryTypes; return a !== PerformanceObserver.supportedEntryTypes && Object.isFrozen(a)"), "OK true")
        XCTAssertEqual(sync("return crypto.subtle === crypto.subtle && Object.prototype.toString.call(crypto.subtle)"), "OK [object SubtleCrypto]")
        XCTAssertEqual(sync("return new Performance()"), "TypeError: Illegal constructor")
        XCTAssertEqual(sync("return new PerformanceObserver(1)"), "TypeError: Argument 1 ('callback') to the PerformanceObserver constructor must be a function")
        XCTAssertEqual(sync("return performance.mark()"), "TypeError: Not enough arguments")
        XCTAssertEqual(sync("return crypto.getRandomValues()"), "TypeError: Not enough arguments")
    }

    func testObserveTexts() {
        XCTAssertEqual(sync("return new PerformanceObserver(function(){}).observe({})"), "TypeError: no type or entryTypes were provided")
        XCTAssertEqual(sync("return new PerformanceObserver(function(){}).observe({type: 'mark', entryTypes: ['mark']})"),
                       "TypeError: either 'entryTypes' or 'type' must be provided")
        XCTAssertEqual(sync("var o = new PerformanceObserver(function(){}); o.observe({entryTypes: ['mark']}); try { o.observe({type: 'mark'}) } catch (e) { return e instanceof DOMException && e.name }"),
                       "OK InvalidModificationError")
        XCTAssertEqual(sync("performance.clearMarks(); performance.mark('b1'); var o = new PerformanceObserver(function(){}); o.observe({type: 'mark', buffered: true}); performance.mark('b2'); return o.takeRecords().length + ',' + o.takeRecords().length"),
                       "OK 2,0")
    }

    func testObserverAsyncOrder() {
        XCTAssertEqual(probe("L('sync'); Promise.resolve().then(function(){ L('micro') }); var o = new PerformanceObserver(function(l, obs){ L(this === obs); L(String(l)); L(l.getEntries().map(function(e){ return e.name }).join('+')) }); o.observe({type: 'mark'}); performance.mark('a1'); performance.mark('a2'); setTimeout(function(){ L('t0') }, 0)"),
                       "sync,micro,t0,true,[object PerformanceObserverEntryList],a1+a2")   // BRG-02: a due timer runs before a host task
        tearDown(); makeRuntime()
        XCTAssertEqual(probe("var o = new PerformanceObserver(function(){ L('cb') }); o.observe({type: 'mark'}); performance.mark('d'); o.disconnect()"), "")
        tearDown(); makeRuntime()
        XCTAssertEqual(probe("var o = new PerformanceObserver(function(l){ L('cb ' + l.getEntries().map(function(e){ return e.name }).join()) }); o.observe({entryTypes: ['measure']}); o.observe({entryTypes: ['mark']}); performance.measure('h1'); performance.mark('h2')"), "cb h2")
        tearDown(); makeRuntime()
        XCTAssertEqual(probe("crypto.subtle.digest('SHA-256', new Uint8Array(1)).then(function(){ L('digest') }); setTimeout(function(){ L('timeout') }, 0); Promise.resolve().then(function(){ L('micro') })"),
                       "micro,timeout,digest")
    }

    // MARK: Lazy / eager

    func testGlobalAttributesLazy() {
        let g = ctx.global.objPtr
        XCTAssertGreaterThan(justLazyEntryCount(g), 0)
        XCTAssertEqual(sync("return performance === performance && crypto === crypto && performance instanceof Performance"), "OK true")
        XCTAssertEqual(sync("var d = Object.getOwnPropertyDescriptor(globalThis, 'performance'); return d.get.name + '/' + d.set.name + '/' + d.enumerable"),
                       "OK get performance/set performance/true")
        XCTAssertEqual(sync("performance = 5; return performance"), "OK 5")
        XCTAssertEqual(sync("crypto = 5; return typeof crypto"), "OK object")
        // A realm without the web surface has neither.
        tearDown(); makeRuntime(scope: .none)
        XCTAssertEqual(sync("return typeof performance + typeof crypto"), "OK undefinedundefined")
        // Worker scope: both, and timing names are ordinary mark names.
        tearDown(); makeRuntime(scope: .worker)
        XCTAssertEqual(sync("return typeof performance.now() + performance.mark('navigationStart').name"), "OK numbernavigationStart")
    }

    // MARK: hr-time

    func testHrTimeCoarsenedOnLoopClock() {
        let clock = JustManualClock(now: 5000)
        tearDown(); makeRuntime(clock: clock)
        XCTAssertEqual(run("performance.now()"), "0")
        clock.advance(by: 12.75)
        XCTAssertEqual(run("performance.now()"), "12")             // floored to 1 ms (WebKit)
        clock.advance(by: 0.3)
        XCTAssertEqual(run("performance.now()"), "13")
        XCTAssertEqual(run("performance.timeOrigin % 1"), "0")
        XCTAssertEqual(run("performance.mark('m').startTime"), "13")
        XCTAssertEqual(run("performance.mark('x', {startTime: 1.5}).startTime"), "1.5")
        // Host-set origin: timeOrigin + now() stays the wall clock.
        let wall = Date().timeIntervalSince1970 * 1000
        ctx.timeOrigin = wall - 60_000
        XCTAssertEqual(Double(run("performance.now()"))!, 60_000, accuracy: 50)
        XCTAssertEqual(Double(run("performance.timeOrigin"))!, (wall - 60_000).rounded(.down), accuracy: 1)
        ctx.resetTimeOrigin()
        XCTAssertEqual(run("performance.now()"), "0")
    }

    func testHrTimeSystemClock() {
        XCTAssertEqual(sync("var a = performance.now(), b = performance.now(); return b >= a && a >= 0 && a % 1 === 0"), "OK true")
        XCTAssertEqual(sync("return Math.abs(performance.timeOrigin + performance.now() - Date.now()) <= 2"), "OK true")
        XCTAssertEqual(sync("return JSON.stringify(performance.toJSON()) === JSON.stringify({timeOrigin: performance.timeOrigin})"), "OK true")
    }

    // MARK: user-timing

    func testUserTiming() {
        let clock = JustManualClock(now: 0)
        tearDown(); makeRuntime(clock: clock)
        clock.advance(by: 10); run("performance.mark('a')")
        clock.advance(by: 20); run("performance.mark('b'); performance.mark('a')")
        XCTAssertEqual(run("performance.getEntriesByName('a').map(function(e){ return e.startTime }).join()"), "10,30")
        XCTAssertEqual(run("var m = performance.measure('ab', 'a', 'b'); m.startTime + '/' + m.duration"), "30/0")   // latest 'a'
        XCTAssertEqual(run("var m = performance.measure('x', {start: 'b', duration: 5, detail: [1]}); m.startTime + '/' + m.duration + '/' + m.detail[0]"), "30/5/1")
        XCTAssertEqual(run("performance.measure('y').duration"), "30")
        XCTAssertEqual(run("performance.getEntries().map(function(e){ return e.name }).join()"), "y,a,b,a,ab,x")
        XCTAssertEqual(run("performance.clearMarks('a'); performance.getEntriesByType('mark').length"), "1")
        XCTAssertEqual(run("performance.clearMeasures(); performance.getEntriesByType('measure').length"), "0")
        XCTAssertEqual(sync("return performance.measure('z', 'nope')"), "SyntaxError: No mark named 'nope' exists")
        XCTAssertEqual(sync("return performance.measure('z', 'redirectStart')"), "InvalidAccessError: 'redirectStart' is empty: either the event hasn't happened yet, or it would provide cross-origin timing information.")
        XCTAssertEqual(sync("return performance.mark('navigationStart')"), "SyntaxError: 'navigationStart' is part of the PerformanceTiming interface, and cannot be used as a mark name.")
        XCTAssertEqual(sync("return performance.mark('n', {startTime: -1})"), "TypeError: 'startTime' cannot be negative")
        XCTAssertEqual(sync("return performance.measure('n', {start: -1})"), "TypeError: 'start' cannot be negative")
        XCTAssertEqual(sync("return performance.measure('n', {end: -1})"), "TypeError: 'end' cannot be negative")
        XCTAssertEqual(sync("return performance.measure('n', {start: 1}, 'b')"), "TypeError: If a non-empty PerformanceMeasureOptions object was passed, |endMark| must not be passed.")
        XCTAssertEqual(sync("return performance.measure('n', {duration: 5})"), "TypeError: If a non-empty PerformanceMeasureOptions object was passed, at least one of its 'start' or 'end' members must be present.")
        XCTAssertEqual(sync("return performance.measure('n', {start: 1, duration: 1, end: 3})"), "TypeError: If a non-empty PerformanceMeasureOptions object was passed, it must not have all of its 'start', 'duration', and 'end' members present.")
        // detail is copied, functions are not cloneable.
        XCTAssertEqual(sync("var d = {a: {b: 1}}; d.self = d; var m = performance.mark('d', {detail: d}); return m.detail !== d && m.detail.a.b === 1 && m.detail.self === m.detail && m.detail === m.detail"), "OK true")
        XCTAssertEqual(sync("try { performance.mark('f', {detail: [function(){}]}) } catch (e) { return (e instanceof DOMException ? 'DOMException ' : '') + e.name }").replacingOccurrences(of: "OK ", with: ""), "DOMException DataCloneError")
    }

    func testObserverDeliveryAndErrors() {
        XCTAssertEqual(probe("var o = new PerformanceObserver(function(l, obs){ L(l.getEntries().map(function(e){ return e.name }).join('+')); obs.disconnect() }); o.observe({type: 'mark'}); performance.mark('p1'); performance.mark('p2'); performance.measure('q')"), "p1+p2")
        XCTAssertEqual(probe("performance.mark('after')"), "")
        // A throwing callback is reported; the next observer still runs.
        XCTAssertEqual(probe("new PerformanceObserver(function(){ throw new Error('x') }).observe({type: 'measure'}); new PerformanceObserver(function(l){ L('ok ' + l.getEntries().length) }).observe({type: 'measure'}); performance.measure('m')"), "ok 1")
        XCTAssertEqual(errors.last, "Error: x")
    }

    // MARK: WebCryptoAPI

    func testGetRandomValues() {
        XCTAssertEqual(sync("var a = new Uint32Array(64); crypto.getRandomValues(a); return a.some(function(x){ return x > 255 })"), "OK true")
        XCTAssertEqual(sync("var a = new BigUint64Array(8); return crypto.getRandomValues(a) === a && a.some(function(x){ return x > 0xffffffffn })"), "OK true")
        XCTAssertEqual(sync("var a = new Uint8Array(new ArrayBuffer(16), 4, 8); crypto.getRandomValues(a); return a.length"), "OK 8")
        for t in ["Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array", "BigInt64Array", "BigUint64Array"] {
            XCTAssertEqual(sync("var a = new \(t)(65536 / \(t).BYTES_PER_ELEMENT); return crypto.getRandomValues(a) === a"), "OK true", t)
            XCTAssertEqual(sync("return crypto.getRandomValues(new \(t)(65536 / \(t).BYTES_PER_ELEMENT + 1))"), "QuotaExceededError: The quota has been exceeded.", t)
        }
        for t in ["Float32Array", "Float64Array", "DataView"] {
            let mk = t == "DataView" ? "new DataView(new ArrayBuffer(4))" : "new \(t)(1)"
            XCTAssertEqual(sync("return crypto.getRandomValues(\(mk))"), "TypeMismatchError: The type of an object was incompatible with the expected type of the parameter associated to the object.", t)
        }
    }

    func testRandomUUID() {
        XCTAssertEqual(sync("var s = new Set(); for (var i = 0; i < 1000; i++) { var u = crypto.randomUUID(); if (!/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(u)) return u; s.add(u) } return s.size"), "OK 1000")
    }

    func testDigestVectors() {
        let hex = "function hx(b){ return Array.from(new Uint8Array(b)).map(function(x){ return (x < 16 ? '0' : '') + x.toString(16) }).join('') }"
        let cases: [(String, String, String)] = [
            ("SHA-256", "[]", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            ("SHA-1", "[97,98,99]", "a9993e364706816aba3e25717850c26c9cd0d89d"),
            ("sha-384", "[97,98,99]", "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7"),
            ("Sha-512", "[97,98,99]", "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"),
        ]
        for (alg, bytes, want) in cases {
            XCTAssertEqual(probe("\(hex); crypto.subtle.digest({name: '\(alg)'}, new Uint8Array(\(bytes))).then(function(b){ L(hx(b)) })"), want, alg)
        }
        // The bytes are copied at call time.
        XCTAssertEqual(probe("\(hex); var a = new Uint8Array([97,98,99]); crypto.subtle.digest('SHA-1', a).then(function(b){ L(hx(b)) }); a[0] = 0"),
                       "a9993e364706816aba3e25717850c26c9cd0d89d")
        // Algorithms outside the secret-key set (DOM/CryptoSubtle.swift) reject with NotSupportedError.
        XCTAssertEqual(probe("crypto.subtle.generateKey({name: 'RSA-OAEP', modulusLength: 2048, publicExponent: new Uint8Array([1,0,1]), hash: 'SHA-256'}, true, ['encrypt']).catch(function(e){ L(e.name + ': ' + e.message) })"),
                       "NotSupportedError: crypto.subtle.generateKey is not supported")
        XCTAssertEqual(probe("crypto.subtle.digest('MD5', new Uint8Array(1)).catch(function(e){ L(e.name + ': ' + e.message) }); crypto.subtle.digest({}, new Uint8Array(1)).catch(function(e){ L(e.name + ': ' + e.message) })"),
                       "NotSupportedError: Unrecognized algorithm name,NotSupportedError: Unrecognized algorithm name")
    }

    // MARK: Lifetime

    func testTeardownWithPendingTasks() {
        run("crypto.subtle.digest('SHA-256', new Uint8Array(4)); new PerformanceObserver(function(){}).observe({type: 'mark'}); performance.mark('t')")
        XCTAssertEqual(rt.pendingTaskCount, 2)
        tearDown()   // discards the tasks (run = false) with the heap whole
    }

    func testNoLeaks() {
        run("performance; crypto.subtle; 0")
        var live = 0
        for i in 0..<4 {
            if i == 1 { rt.collectGarbage(); live = rt.stats.liveObjects }   // after the first-use interface objects
            _ = probe("var d = {}; var m = performance.mark('l', {detail: d}); d.m = m; d.p = performance; var o = new PerformanceObserver(function(l){ L(l.getEntries().length); o.disconnect() }); o.observe({entryTypes: ['mark', 'measure']}); performance.measure('lm'); crypto.subtle.digest('SHA-1', new Uint8Array(1)).then(function(){}); crypto.getRandomValues(new Uint8Array(4)); new PerformanceMark('x')")
            run("performance.clearMarks(); performance.clearMeasures(); d = m = o = undefined; log = []")
        }
        rt.collectGarbage()
        XCTAssertLessThanOrEqual(rt.stats.liveObjects, live + 4)
    }
}
