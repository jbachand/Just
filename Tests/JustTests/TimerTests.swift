// TimerTests.swift — BRG-02: timers, the host task runner and the event-loop driver, on a fake clock.
// WebKit goldens (WKWebView, Tools/brg02/capture.sh): Golden/timers.webkit.txt (sync: key order, descriptors, texts)
// and Golden/timers.async.webkit.txt (async: task / microtask / timer order logs). Spec-only behaviour (nesting
// clamp times, (deadline, sequence) order on a fake clock, retention, teardown) is checked against HTML 8.6 directly.

import XCTest
@testable import Just

final class TimerTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var clock: JustManualClock!
    var errors: [String] = []

    override func setUp() { makeRuntime() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func makeRuntime(lazy: Bool = true, options: JustOptions = JustOptions()) {
        rt = JustRuntime(options: options)
        ctx = rt.newContext()
        clock = JustManualClock(now: 1000)
        rt.clock = clock
        errors = []
        rt.onError = { [unowned self] e in self.reportError(e) }
        ctx.installTimers(lazy: lazy)
        // The page-side helpers the WebKit probes used: window, L(x) -> log, and onerror (HTML "report an exception").
        _ = ctx.eval(source: "var window = globalThis; var log = []; function L(x){ log.push(String(x)) }", filename: "h.js")
        clock.now = 1000
    }
    /// The error hook: the message window.onerror receives in WebKit (ToString of the value), passed on when a
    /// script set `onerror`.
    private func reportError(_ e: JustValue) {
        let text = ctx.string(of: e) ?? "?"
        errors.append(text)
        let oe = ctx.get(ctx.global, "onerror")
        defer { ctx.release(oe) }
        if ctx.isCallable(oe) {
            let m = ctx.string(text)
            let r = ctx.call(oe, this: ctx.global, args: [m])
            ctx.release(m); ctx.release(r)
            if ctx.hasException { ctx.release(ctx.takeException()) }
        }
    }

    @discardableResult
    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }
    /// The WebKit probe's protocol: the body runs inside a function, then the loop runs; the log is joined by ",".
    private func probe(_ body: String) -> String {
        run("log = []")
        let r = run("(function(){ try { (function(){\(body)})() } catch (e) { L('sync ' + e) } })()")
        XCTAssertFalse(r.hasPrefix("THROW"), r)
        ctx.drainMicrotasks()
        rt.runLoop()
        return run("log.join(',')")
    }

    // MARK: WebKit goldens

    func testWebKitAsyncOrder() throws {
        let lines = try golden("timers.async.webkit.txt")
        XCTAssertGreaterThan(lines.count, 20)
        for (body, expected) in lines {
            tearDown(); makeRuntime()
            XCTAssertEqual(probe(body), expected, body)
        }
    }

    func testWebKitSyncTexts() throws {
        // Lines about the rest of the window surface (other members, Window.prototype) are not this package's.
        let foreign = ["reportError|structuredClone", "' of '", "Window.prototype", ".slice(Object", "setTimeout.toString()"]
        var checked = 0
        for (body, expected) in try golden("timers.webkit.txt") where !foreign.contains(where: { body.contains($0) }) {
            tearDown(); makeRuntime()
            let got = run("(function(){ try { var r = (function(){\(body)})(); return 'OK ' + String(r) } catch (e) { return (e && e.name) + ': ' + (e && e.message) } })()")
            XCTAssertEqual(got, expected, body)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 25)
        // The key order line, restricted to this package's members (WebKit window order).
        XCTAssertEqual(run("Object.getOwnPropertyNames(globalThis).filter(function(k){ return /^(setTimeout|setInterval|clearTimeout|clearInterval|queueMicrotask)$/.test(k) }).join()"),
                       "setTimeout,clearTimeout,setInterval,clearInterval,queueMicrotask")
    }

    private func golden(_ name: String) throws -> [(String, String)] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/" + name)
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
            guard let r = line.range(of: "\t=> ") else { return nil }
            return (String(line[..<r.lowerBound]), String(line[r.upperBound...]))
        }
    }

    // MARK: Exposure

    func testLazyExposureAndEagerParity() {
        let g = ctx.global
        XCTAssertGreaterThan(justLazyEntryCount(g.objPtr), 0)
        let shape = "Object.getOwnPropertyNames(globalThis).filter(function(k){ return /^(set|clear)(Timeout|Interval)$|^queueMicrotask$/.test(k) }).map(function(k){ var d = Object.getOwnPropertyDescriptor(globalThis, k); return k + ':' + d.value.length + d.value.name + d.writable + d.enumerable + d.configurable }).join()"
        let lazy = run(shape)
        XCTAssertEqual(justLazyEntryCount(g.objPtr), 0)
        tearDown(); makeRuntime(lazy: false)
        let builtinLazyCount = justLazyEntryCount(ctx.global.objPtr)
        XCTAssertEqual(run(shape), lazy)
        XCTAssertEqual(lazy, "setTimeout:1setTimeouttruetruetrue,clearTimeout:0clearTimeouttruetruetrue,setInterval:1setIntervaltruetruetrue,clearInterval:0clearIntervaltruetruetrue,queueMicrotask:1queueMicrotasktruetruetrue")
        // Nothing is made before the first touch; touching one makes only that one.
        tearDown(); makeRuntime()
        XCTAssertEqual(justLazyEntryCount(ctx.global.objPtr), builtinLazyCount + 5)
        XCTAssertEqual(run("typeof setTimeout"), "function")
        XCTAssertEqual(justLazyEntryCount(ctx.global.objPtr), builtinLazyCount + 4)
    }

    // MARK: Order, clamping, nesting

    func testOrderByDeadlineThenSequence() {
        XCTAssertEqual(probe("setTimeout(function(){L('a')},5); setTimeout(function(){L('b')},3); setTimeout(function(){L('c')},5); setTimeout(function(){L('d')},3); setTimeout(function(){L('z')})"), "z,b,d,a,c")
        // A timer set later for the same deadline runs after the earlier ones (sequence).
        tearDown(); makeRuntime()
        XCTAssertEqual(probe("setTimeout(function(){L('a')},10); setTimeout(function(){ setTimeout(function(){L('late')},5); L('t5') },5); setTimeout(function(){L('b')},10)"), "t5,a,b,late")
    }

    func testNestingLevelClamp() {
        // HTML: nesting level > 5 and timeout < 4 -> 4. A setTimeout(0) chain: tasks 1..6 at +0, then +4 each.
        _ = run("var t0 = -1, times = []; function step(n){ times.push(n); if (n < 9) setTimeout(function(){ step(n + 1) }, 0) } setTimeout(function(){ step(1) }, 0)")
        var at: [Double] = []
        while let d = rt.nextTimerDeadline { clock.now = max(clock.now, d); at.append(clock.now - 1000); rt.tick() }
        XCTAssertEqual(at, [0, 0, 0, 0, 0, 0, 4, 8, 12])
        // An interval re-arms from its own task's level: the same clamp after five runs.
        tearDown(); makeRuntime()
        _ = run("var k = 0; var iv = setInterval(function(){ if (++k == 9) clearInterval(iv) }, 1)")
        at = []
        while let d = rt.nextTimerDeadline { clock.now = max(clock.now, d); at.append(clock.now - 1000); rt.tick() }
        XCTAssertEqual(at, [1, 2, 3, 4, 5, 6, 10, 14, 18])
        // Timers set by a host task or a microtask outside a timer task start at level 0; timeouts >= 4 are kept.
        tearDown(); makeRuntime()
        _ = run("var c = 0; function f(){ if (++c < 10) setTimeout(f, 7) } setTimeout(f, 7)")
        at = []
        while let d = rt.nextTimerDeadline { clock.now = max(clock.now, d); at.append(clock.now - 1000); rt.tick() }
        XCTAssertEqual(at, [7, 14, 21, 28, 35, 42, 49, 56, 63, 70])
    }

    func testNegativeAndWrappedTimeouts() {
        XCTAssertEqual(probe("setTimeout(function(){L('w')}, -1); setTimeout(function(){L('big')}, 2147483648); setTimeout(function(){L('one')}, 4294967297); setTimeout(function(){L('n')}, {valueOf(){ return 2 }})"), "w,big,one,n")
    }

    // MARK: Intervals, clearing, arguments, this, strings

    func testIntervalRearmAndClear() {
        XCTAssertEqual(probe("var n = 0; var id = setInterval(function(){ L(++n); if (n == 4) clearInterval(id) }, 10)"), "1,2,3,4")
        XCTAssertEqual(rt.pendingTimerCount, 0)
        // Cleared from a microtask of its own task: not re-armed.
        tearDown(); makeRuntime()
        XCTAssertEqual(probe("var id = setInterval(function(){ L('i'); Promise.resolve().then(function(){ clearInterval(id) }) }, 1)"), "i")
        // Cleared by another timer before it runs; clearing an unknown / foreign id is a no-op.
        tearDown(); makeRuntime()
        XCTAssertEqual(probe("var b = setTimeout(function(){L('b')}, 5); setTimeout(function(){ clearTimeout(b); clearTimeout(12345); clearTimeout(-1); clearTimeout(); L('a') }, 1)"), "a")
    }

    func testArgumentsThisAndStrings() {
        XCTAssertEqual(probe("setTimeout(function(a, b, c){ L(a + '|' + b + '|' + c + '|' + arguments.length + '|' + (this === globalThis)) }, 0, 1, 2, 3)"), "1|2|3|3|true")
        XCTAssertEqual(probe("setTimeout('var sq = 5; L(sq + \\':\\' + (this === globalThis))'); setTimeout(function(){ L(globalThis.sq) })"), "5:true,5")
        // A let in a string handler is a script-scope binding of that global (visible to later scripts).
        XCTAssertEqual(probe("setTimeout('let lx = 3'); setTimeout('L(lx)')"), "3")
        // A non-callable handler is converted at call time (WebKit: null -> "null" compiled later).
        XCTAssertEqual(probe("setTimeout({ toString(){ return \"L('conv')\" } })"), "conv")
    }

    // MARK: Errors and the checkpoint

    func testExceptionsReportedAndLoopContinues() {
        XCTAssertEqual(probe("setTimeout(function(){ throw new TypeError('t1') }); setTimeout(function(){ L('next'); Promise.reject(1) }); queueMicrotask(function(){ throw 5 }); setTimeout(function(){ L('last') }, 1)"), "next,last")
        XCTAssertEqual(errors, ["5", "TypeError: t1"])
        // A string handler's SyntaxError is reported when the timer fires (jsc's text).
        tearDown(); makeRuntime()
        XCTAssertEqual(probe("setTimeout('syntax error here'); setTimeout(function(){ L('ok') })"), "ok")
        XCTAssertEqual(errors, ["SyntaxError: Unexpected identifier 'error'"])
    }

    func testMicrotaskCheckpointAfterEachTask() {
        XCTAssertEqual(probe("setTimeout(function(){ L('t1'); Promise.resolve().then(function(){ L('p1'); queueMicrotask(function(){ L('q1') }) }) }); setTimeout(function(){ L('t2') })"), "t1,p1,q1,t2")
        // A host task gets its checkpoint before the next timer.
        tearDown(); makeRuntime()
        _ = run("setTimeout(function(){ L('t1') }); setTimeout(function(){ L('t2') })")
        rt.taskPort.post { rt in
            let c = rt.newContext()
            _ = c.eval(source: "L('host'); Promise.resolve().then(function(){ L('hm') })", filename: "p.js")
        }
        rt.runLoop()
        XCTAssertEqual(run("log.join()"), "t1,host,hm,t2")
    }

    func testFinalizationRegistryAfterMicrotasks() {
        XCTAssertEqual(probe("var fr = new FinalizationRegistry(function(v){ L('fr' + v) }); setTimeout(function(){ (function(){ var o = {}; fr.register(o, 1) })(); Promise.resolve().then(function(){ L('m') }); L('t') }); setTimeout(function(){ L('t2') })"), "t,m,fr1,t2")
    }

    // MARK: Ids, realms, brand

    func testIdsPerGlobal() {
        let other = ctx.newRealm()
        other.installTimers()
        XCTAssertEqual(run("[setTimeout(function(){}), setInterval(function(){}), setTimeout(function(){})].join()"), "1,2,3")
        let v = other.eval(source: "var fired = 0; setTimeout(function(){ fired = 1 })", filename: "o.js")
        XCTAssertEqual(other.string(of: v), "1")
        other.release(v)
        _ = run("clearTimeout(1); clearInterval(2); clearTimeout(3)")   // this global's ids, not the other's
        rt.runLoop()
        let f = other.eval(source: "fired", filename: "o.js")
        XCTAssertEqual(other.string(of: f), "1")
        // A timer set on the other global through its function runs there (`this` = that global).
        let w = other.eval(source: "var self = globalThis; setTimeout(function(){ fired = this === self ? 2 : 3 })", filename: "o.js")
        other.release(w)
        rt.runLoop()
        let f2 = other.eval(source: "fired", filename: "o.js")
        XCTAssertEqual(other.string(of: f2), "2")
        XCTAssertEqual(run("setTimeout.call({}, function(){})"), "THROW TypeError: Can only call Window.setTimeout on instances of Window")
    }

    // MARK: Loop driver

    func testTickRunLoopDeadline() {
        XCTAssertNil(rt.nextTimerDeadline)
        _ = run("setTimeout(function(){ L('a') }, 50); setTimeout(function(){ L('b') }, 100)")
        XCTAssertEqual(rt.nextTimerDeadline, 1050)
        XCTAssertFalse(rt.tick())                         // nothing due yet
        rt.runLoop(until: .deadline(1060))
        XCTAssertEqual(clock.now, 1060)
        XCTAssertEqual(run("log.join()"), "a")
        rt.runLoop(until: .condition({ [unowned self] in self.run("log.length") == "2" }))
        XCTAssertEqual(run("log.join()"), "a,b")
        XCTAssertEqual(rt.runLoop(), 0)
    }

    func testHostTasksFromOtherThreads() {
        let port = rt.taskPort
        let n = 4, per = 50
        let done = DispatchGroup()
        for t in 0..<n {
            done.enter()
            Thread { for i in 0..<per { port.post { _ in gTimerHostLog.append(t * 1000 + i) } }; done.leave() }.start()
        }
        rt.runLoop(until: .condition({ gTimerHostLog.count == n * per }))
        done.wait()
        XCTAssertEqual(gTimerHostLog.count, n * per)
        for t in 0..<n {                                  // FIFO per posting thread
            let mine = gTimerHostLog.filter { $0 / 1000 == t }
            XCTAssertEqual(mine, mine.sorted())
        }
        gTimerHostLog = []
        // Host tasks and due timers alternate.
        _ = run("setTimeout(function(){ L('t1') }); setTimeout(function(){ L('t2') })")
        for i in 0..<2 { port.post { rt in let c = rt.newContext(); c.release(c.eval(source: "L('h\(i)')", filename: "p.js")) } }
        rt.runLoop()
        XCTAssertEqual(run("log.join()"), "t1,h0,t2,h1")
        rt.teardown()
        XCTAssertFalse(port.post { _ in })
        rt = nil
    }

    func testTerminationStopsLoop() {
        _ = run("setTimeout(function(){ for(;;){} }); setTimeout(function(){ L('never') }, 5)")
        var calls = 0
        rt.interruptHook = { calls += 1; return calls > 2 }
        rt.runLoop()
        XCTAssertTrue(ctx.hasException)
        ctx.release(ctx.takeException())
        rt.interruptHook = nil
        XCTAssertEqual(rt.pendingTimerCount, 1)
    }

    // MARK: Retention

    func testRetentionAndLeaks() {
        _ = run("setTimeout, clearTimeout, setInterval, clearInterval")   // materialise the lazy globals first
        let live = rt.stats.liveObjects, pay = justPayloadLive
        _ = run("""
            (function(){
              var m1 = new Map(), m2 = new Map(), m3 = new Map(), m4 = new Map();
              setTimeout(function(x){ L(m1.size + x.size) }, 1, new Map());           // fires once: released after
              var c = setTimeout(function(){ L(m2.size) }, 5, new Map()); clearTimeout(c);   // cleared: released at once
              var iv = setInterval(function(){ clearInterval(iv); L(m3.size) }, 1);   // clears itself while running
              setTimeout('L(1)');
              var self = setTimeout(function(){ clearTimeout(self); clearTimeout(self); L(m4.size) }, 2);
            })()
            """)
        rt.runLoop()
        XCTAssertEqual(run("log.length"), "4")
        _ = run("log = []")
        rt.collectGarbage()
        XCTAssertEqual(justPayloadLive, pay)
        XCTAssertEqual(rt.stats.liveObjects, live)
        // Teardown with pending timers releases their callbacks and arguments (their Maps' payloads go).
        _ = run("(function(){ var m = new Map(); setTimeout(function(){ m.size }, 100000, new Map()); setInterval(function(){ m.size }, 7, new Map()) })()")
        XCTAssertEqual(justPayloadLive, pay + 3)
        ctx = nil; rt.teardown(); rt = nil
        XCTAssertEqual(justPayloadLive, pay)
    }

    func testRealmDestroyReleasesItsTimers() {
        let pay = justPayloadLive
        let other = ctx.newRealm()
        other.installTimers()
        other.release(other.eval(source: "(function(){ var m = new Map(); setInterval(function(){ m.size }, 3, new Map()) })()", filename: "o.js"))
        XCTAssertEqual(justPayloadLive, pay + 2)
        let r = other.realm
        justEnterRealm(rt.heap, ctx.realm)
        justRealmDestroy(rt.heap, r)
        XCTAssertEqual(justPayloadLive, pay)
        XCTAssertEqual(rt.pendingTimerCount, 0)
        rt.runLoop()
    }
}

nonisolated(unsafe) var gTimerHostLog: [Int] = []
