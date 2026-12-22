// WorkersTests — DOM-23: dedicated workers (DOM/Workers.swift, WorkersScope.swift, WorkersClone.swift). Real threads:
// every worker runs its own JustRuntime on its own thread; scripts come from a fake `JustWorkerHost`. Behaviour and
// texts follow the app's WebWorkers.swift / WebWorkersGlue.swift.

import XCTest
@testable import Just

/// Serves scripts from a table; records lifecycle calls. Thread-safe.
final class FakeWorkerHost: JustWorkerHost, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [String: String]
    private(set) var loads: [String] = []
    private(set) var started: [Int] = []
    private(set) var ended: [Int] = []
    private(set) var uncaught: [JustWorkerError] = []
    private(set) var console: [String] = []
    init(_ scripts: [String: String]) { self.scripts = scripts }

    func loadWorkerScript(url: String, kind: JustWorkerScriptKind, worker: JustWorkerInfo) -> JustWorkerScript? {
        lock.lock(); defer { lock.unlock() }
        loads.append("\(kind):\(url)")
        guard let s = scripts[url] else { return nil }
        return JustWorkerScript(source: s, url: url)
    }
    func workerStarted(_ worker: JustWorkerInfo, runtime: JustRuntime, context: JustContext) {
        lock.lock(); started.append(worker.id); lock.unlock()
        runtime.consoleSink = { [weak self] m in
            guard let self else { return }
            self.lock.lock(); self.console.append(m.text); self.lock.unlock()
        }
    }
    func workerEnding(_ worker: JustWorkerInfo, runtime: JustRuntime) {
        lock.lock(); ended.append(worker.id); lock.unlock()
    }
    func workerUncaughtError(_ error: JustWorkerError, worker: JustWorkerInfo) {
        lock.lock(); uncaught.append(error); lock.unlock()
    }
    func snapshot<T>(_ f: (FakeWorkerHost) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(self) }
}

final class WorkersTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var host: FakeWorkerHost!
    var errors: [String] = []
    let base = "https://example.com/app/"

    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil; host = nil }

    private func make(_ scripts: [String: String], scope: JustGlobalScope = .window) {
        var o = JustOptions(); o.globalScope = scope
        o.poisonFreed = ProcessInfo.processInfo.environment["JUST_POISON"] == "1"
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        errors = []
        rt.onError = { [unowned self] e in self.errors.append(self.ctx.string(of: e) ?? "?") }
        ctx.installTimers(lazy: true)
        var full: [String: String] = [:]
        for (k, v) in scripts { full[k.hasPrefix("http") || k.hasPrefix("data:") ? k : base + k] = v }
        host = FakeWorkerHost(full)
        ctx.workerHost = host
        ctx.baseURL = base
        _ = run("var log = []; function L(x){ log.push(String(x)) }")
    }

    @discardableResult
    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }

    /// Runs the creating loop until `count` log entries exist (or 10 s pass); returns the log.
    @discardableResult
    private func waitLog(_ count: Int, timeout: Double = 10) -> String {
        let end = Date().addingTimeInterval(timeout)
        while Int(run("log.length")) ?? 0 < count && Date() < end {
            rt.runLoop(until: .deadline(rt.clock.now + 20))
        }
        return run("log.join('|')")
    }
    /// Runs the loop for `ms` more milliseconds (to see that nothing else arrives).
    private func settle(_ ms: Double = 150) { rt.runLoop(until: .deadline(rt.clock.now + ms)) }
    private func waitEnded(_ n: Int, timeout: Double = 10) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while host.snapshot({ $0.ended.count }) < n && Date() < end { rt.runLoop(until: .deadline(rt.clock.now + 20)) }
        return host.snapshot({ $0.ended.count }) >= n
    }

    // MARK: Shapes

    func testWindowSurface() {
        make([:])
        XCTAssertEqual(run("[typeof Worker, Worker.length, Object.getPrototypeOf(Worker.prototype)===EventTarget.prototype, typeof ErrorEvent, typeof WorkerGlobalScope, typeof DedicatedWorkerGlobalScope, typeof WorkerLocation].join()"),
                       "function,1,true,function,undefined,undefined,undefined")
        XCTAssertEqual(run("var e = new ErrorEvent('error', {message:'m', filename:'f', lineno:3, colno:4, error:7, cancelable:true}); [e.type, e.message, e.filename, e.lineno, e.colno, e.error, e.cancelable, e instanceof Event].join()"),
                       "error,m,f,3,4,7,true,true")
        XCTAssertEqual(run("var e = new ErrorEvent('x'); [e.message, e.filename, e.lineno, e.colno, e.error].join()"), ",,0,0,")
        XCTAssertEqual(run("try { new Worker('http://[bad') } catch (e) { e.name + ': ' + e.message }"),
                       "SyntaxError: The string did not match the expected pattern.")
        XCTAssertEqual(run("try { Worker('x.js') } catch (e) { e.name }"), "TypeError")
        XCTAssertEqual(run("var w = new Worker('none.js'); [String(w.onmessage), String(w.onerror), Object.prototype.toString.call(w)].join()"),
                       "null,null,[object Worker]")
    }

    func testWorkerGlobalScope() {
        make(["w.js": """
            postMessage([self === globalThis, Object.getPrototypeOf(self) === DedicatedWorkerGlobalScope.prototype,
              self instanceof WorkerGlobalScope, self instanceof EventTarget, typeof window, typeof document,
              location.href, location.pathname, location.origin, String(location), name, typeof importScripts,
              navigator.userAgent.indexOf('Mozilla') === 0, navigator.languages === navigator.languages,
              typeof setTimeout, typeof console.log, typeof MessageEvent, typeof ErrorEvent, typeof Worker,
              typeof WorkerLocation, Object.prototype.toString.call(self), onmessage, typeof DOMException].join());
            """])
        _ = run("var w = new Worker('w.js', {name: 'nm'}); w.onmessage = function (e) { L(e.data) }")
        XCTAssertEqual(waitLog(1),
                       "true,true,true,true,undefined,undefined,https://example.com/app/w.js,/app/w.js,https://example.com,https://example.com/app/w.js,nm,function,true,true,function,function,function,function,function,function,[object DedicatedWorkerGlobalScope],,function")
    }

    // MARK: Messages

    func testPostMessageBothWays() {
        make(["echo.js": """
            onmessage = function (e) {
              var d = e.data;
              postMessage({ got: d, isArr: Array.isArray(d.list), map: d.m instanceof Map ? d.m.get('k') : null,
                            date: d.when instanceof Date ? d.when.getTime() : null, type: e.type, trusted: e.isTrusted,
                            origin: e.origin, ports: e.ports.length, cyc: d.self === d });
            };
            """])
        _ = run("""
            var w = new Worker('echo.js');
            w.onmessage = function (e) { var d = e.data; L(JSON.stringify([d.got.n, d.got.s, d.got.list, d.isArr, d.map, d.date, d.type, d.trusted, d.origin, d.ports, d.cyc])); L(e.isTrusted) };
            var msg = { n: -0.5, s: 'x\\u2603', list: [1, , 3], m: new Map([['k', 'v']]), when: new Date(5) }; msg.self = msg;
            w.postMessage(msg);
            """)
        XCTAssertEqual(waitLog(2), #"[-0.5,"x☃",[1,null,3],true,"v",5,"message",true,"",0,true]|true"#)
    }

    func testMessagesQueuedBeforeStartAndOrder() {
        make(["count.js": "var n = 0; onmessage = function (e) { postMessage(e.data + ':' + (++n)) };"])
        _ = run("var w = new Worker('count.js'); w.onmessage = function (e) { L(e.data) }; for (var i = 0; i < 20; i++) w.postMessage('m' + i);")
        let expected = (0..<20).map { "m\($0):\($0 + 1)" }.joined(separator: "|")
        XCTAssertEqual(waitLog(20), expected)
    }

    func testAddEventListenerOnWorkerGlobal() {
        make(["l.js": "addEventListener('message', function (e) { postMessage('L' + e.data + (this === self)) }); self.addEventListener('message', { handleEvent: function (e) { postMessage('H' + e.data) } });"])
        _ = run("var w = new Worker('l.js'); w.addEventListener('message', function (e) { L(e.data) }); w.postMessage(1)")
        XCTAssertEqual(waitLog(2), "L1true|H1")
    }

    func testTransferAndCloneErrors() {
        make(["buf.js": "onmessage = function (e) { var b = e.data; postMessage([b instanceof ArrayBuffer, b.byteLength, new Uint8Array(b)[2]].join()) };"])
        XCTAssertEqual(run("var w = new Worker('buf.js'); w.onmessage = function (e) { L(e.data) }; var b = new Uint8Array([7,8,9]).buffer; w.postMessage(b, [b]); b.byteLength"), "0")
        XCTAssertEqual(waitLog(1), "true,3,9")
        XCTAssertEqual(run("try { w.postMessage(function(){}) } catch (e) { e.name + e.code }"), "DataCloneError25")
        XCTAssertEqual(run("try { w.postMessage(Symbol()) } catch (e) { e.name }"), "DataCloneError")
        XCTAssertEqual(run("var c = new MessageChannel(); try { w.postMessage(c.port1, [c.port1]) } catch (e) { e.name }"), "DataCloneError")
        XCTAssertEqual(run("var b2 = new ArrayBuffer(2); w.postMessage(b2, {transfer: [b2]}); b2.byteLength"), "0")
        XCTAssertEqual(waitLog(2), "true,3,9|true,2,")
    }

    // MARK: importScripts

    func testImportScripts() {
        make(["main.js": """
            importScripts('lib/a.js', 'https://example.com/b.js');
            var r = [A, B];
            try { importScripts('missing.js') } catch (e) { r.push(e.name + ':' + e.message) }
            try { importScripts('http://[x') } catch (e) { r.push(e.name) }
            try { importScripts('lib/throws.js') } catch (e) { r.push('threw ' + e.message) }
            postMessage(r.join('|'));
            """,
              "lib/a.js": "var A = 'a' + (typeof B);",
              "https://example.com/b.js": "var B = 'b';",
              "lib/throws.js": "throw new Error('inner')"])
        _ = run("var w = new Worker('main.js'); w.onmessage = function (e) { L(e.data) }")
        XCTAssertEqual(waitLog(1), "aundefined|b|NetworkError:Importing a module script failed.|SyntaxError|threw inner")
        let loads = host.snapshot { $0.loads }
        XCTAssertEqual(loads.first, "worker:https://example.com/app/main.js")
        XCTAssertTrue(loads.contains("importScripts:https://example.com/app/lib/a.js"), "\(loads)")
    }

    // MARK: Errors

    func testUncaughtErrorReachesWorkerAndHost() {
        make(["boom.js": "var x = 1;\nthrow new TypeError('boom');"])
        _ = run("""
            var w = new Worker('boom.js');
            w.onerror = function (e) { L([e.constructor.name, e.type, e.message, e.filename, e.lineno, e.error, e.cancelable, e.isTrusted].join()) };
            """)
        XCTAssertEqual(waitLog(1), "ErrorEvent,error,Uncaught TypeError: boom,https://example.com/app/boom.js,2,,true,true")
        settle()
        XCTAssertEqual(host.snapshot { $0.uncaught.map(\.message) }, ["Uncaught TypeError: boom"])
    }

    func testErrorCanceledAtWorkerObjectSkipsHost() {
        make(["boom.js": "setTimeout(function () { null.x })"])
        _ = run("var w = new Worker('boom.js'); w.addEventListener('error', function (e) { e.preventDefault(); L('caught ' + (e.message.indexOf('Uncaught TypeError') === 0)) })")
        XCTAssertEqual(waitLog(1), "caught true")
        settle()
        XCTAssertEqual(host.snapshot { $0.uncaught.count }, 0)
    }

    func testErrorHandledInWorkerScope() {
        make(["h.js": """
            onerror = function (message, source, lineno, colno, error) { postMessage([message, source, lineno, colno, error && error.message].join()); return true };
            addEventListener('error', function (e) { postMessage('listener ' + e.defaultPrevented) });
            throw new Error('inside');
            """])
        _ = run("var w = new Worker('h.js'); w.onmessage = function (e) { L(e.data) }; w.onerror = function () { L('leaked') }")
        XCTAssertEqual(waitLog(2), "Uncaught Error: inside,https://example.com/app/h.js,3,16,inside|listener true")
        settle()
        XCTAssertEqual(run("log.length"), "2")
        XCTAssertEqual(host.snapshot { $0.uncaught.count }, 0)
    }

    func testLoadFailuresFireErrorEvent() {
        make(["ok.js": "postMessage(1)"])
        _ = run("""
            var w1 = new Worker('nope.js'); w1.onerror = function (e) { L('missing ' + e.constructor.name + ' ' + e.type) };
            var w2 = new Worker('https://other.example/ok.js'); w2.onerror = function (e) { L('cross ' + e.constructor.name) };
            var w3 = new Worker('data:text/javascript,postMessage(42)'); w3.onmessage = function (e) { L('data ' + e.data) };
            """)
        XCTAssertEqual(waitLog(3).split(separator: "|").sorted(), ["cross Event", "data 42", "missing Event error"])
        XCTAssertFalse(host.snapshot { $0.loads }.contains { $0.contains("other.example") })
    }

    // MARK: Lifetime

    func testTerminateStopsRunningScript() {
        make(["spin.js": "postMessage('up'); onmessage = function () { for (;;) {} }"])
        _ = run("var w = new Worker('spin.js'); w.onmessage = function (e) { L(e.data); w.postMessage('go') }")
        XCTAssertEqual(waitLog(1), "up")
        Thread.sleep(forTimeInterval: 0.05)
        _ = run("w.terminate(); w.terminate(); w.postMessage('after')")
        XCTAssertTrue(waitEnded(1), "worker thread did not end")
        settle()
        XCTAssertEqual(run("log.join('|')"), "up")
        XCTAssertEqual(ctx.liveWorkers.count, 0)
    }

    func testTerminateDropsPendingMessages() {
        make(["slow.js": "onmessage = function (e) { var t = Date.now(); while (Date.now() - t < 30) {} postMessage(e.data) }"])
        _ = run("var w = new Worker('slow.js'); w.onmessage = function (e) { L(e.data); w.terminate() }; w.postMessage(1); w.postMessage(2); w.postMessage(3)")
        XCTAssertEqual(waitLog(1), "1")
        XCTAssertTrue(waitEnded(1))
        settle()
        XCTAssertEqual(run("log.join('|')"), "1")
    }

    func testSelfClose() {
        make(["c.js": "postMessage('a'); close(); postMessage('b'); setTimeout(function () { postMessage('never') }, 0); onmessage = function () { postMessage('never2') }"])
        _ = run("var w = new Worker('c.js'); w.onmessage = function (e) { L(e.data) }")
        XCTAssertTrue(waitEnded(1))
        _ = run("w.postMessage('late')")
        settle()
        // Messages posted in the closing task are delivered (the app's worker does so); later tasks are discarded.
        XCTAssertEqual(run("log.join('|')"), "a|b")
    }

    /// Stress: the creator keeps posting while workers close themselves and tear their runtimes down. Posts must be
    /// refused once a worker's loop is over (they used to land in the destroyed heap's task queue).
    func testPostsRacingWorkerTeardown() {
        make(["c.js": "close()",
              "outer.js": "var i = new Worker('spin.js'); i.onmessage = function () {}; onmessage = function () {}; postMessage('up')",
              "spin.js": "setInterval(function () { postMessage(1) }, 0)"])
        for _ in 0..<40 {
            _ = run("var w = new Worker('c.js')")
            let end = Date().addingTimeInterval(10)
            while !ctx.liveWorkers.isEmpty && Date() < end { _ = run("w.postMessage({n: [1, 2, 3]})") }
            XCTAssertTrue(ctx.liveWorkers.isEmpty)
        }
        // Nested: terminating the outer worker tears down its heap while the inner one keeps posting to it.
        for _ in 0..<15 {
            _ = run("log.length = 0; var o = new Worker('outer.js'); o.onmessage = function (e) { L(e.data) }")
            XCTAssertEqual(waitLog(1), "up")
            _ = run("o.postMessage(1); o.terminate()")
        }
        XCTAssertEqual(errors, [])
    }

    func testConsoleAndHostLifecycle() {
        make(["log.js": "console.log('hi', 1 + 1); postMessage('done')"])
        _ = run("var w = new Worker('log.js'); w.onmessage = function (e) { L(e.data); w.terminate() }")
        XCTAssertEqual(waitLog(1), "done")
        XCTAssertTrue(waitEnded(1))
        XCTAssertEqual(host.snapshot { $0.console }, ["hi 2"])
        XCTAssertEqual(host.snapshot { $0.started.count }, 1)
    }

    func testNestedWorker() {
        make(["outer.js": "var inner = new Worker('inner.js'); inner.onmessage = function (e) { postMessage('via outer: ' + e.data + ' ' + location.pathname) }; inner.postMessage(3)",
              "inner.js": "onmessage = function (e) { postMessage(e.data * 2) }"])
        _ = run("var w = new Worker('outer.js'); w.onmessage = function (e) { L(e.data) }")
        XCTAssertEqual(waitLog(1), "via outer: 6 /app/outer.js")
        _ = run("w.terminate()")
        XCTAssertTrue(waitEnded(2), "inner worker should end with its creator")
    }

    func testModuleWorker() {
        make(["m.js": "import { v } from './dep.js'; postMessage('module ' + v + ' ' + typeof importScripts)",
              "dep.js": "export const v = 7;"])
        _ = run("var w = new Worker('m.js', {type: 'module'}); w.onmessage = function (e) { L(e.data) }")
        XCTAssertEqual(waitLog(1), "module 7 function")
    }

    func testTeardownTerminatesLiveWorkers() {
        make(["idle.js": "postMessage('up'); setInterval(function () {}, 5)"])
        _ = run("var w = new Worker('idle.js'); w.onmessage = function (e) { L(e.data) }")
        XCTAssertEqual(waitLog(1), "up")
        let h = host!
        ctx = nil
        rt.teardown(); rt = nil
        let end = Date().addingTimeInterval(10)
        while h.snapshot({ $0.ended.count }) < 1 && Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(h.snapshot { $0.ended.count }, 1)
    }

    func testUnreferencedWorkerIsCollectedAndTerminated() {
        make(["idle.js": "setInterval(function () {}, 5)"])
        _ = run("(function () { new Worker('idle.js') })()")
        rt.collectGarbage()
        // The worker may end before its runtime exists (no workerEnding call): watch the agent instead.
        let end = Date().addingTimeInterval(10)
        while !ctx.liveWorkers.isEmpty && Date() < end { rt.runLoop(until: .deadline(rt.clock.now + 20)) }
        XCTAssertTrue(ctx.liveWorkers.isEmpty, "a collected Worker terminates its worker")
    }

    // MARK: A worker-scope realm without a worker

    func testStandaloneWorkerScope() {
        make([:], scope: .worker)
        XCTAssertEqual(run("[typeof DedicatedWorkerGlobalScope, Object.getPrototypeOf(globalThis) === DedicatedWorkerGlobalScope.prototype, self === globalThis, name, location.href, typeof postMessage, typeof window].join()"),
                       "function,true,true,,about:blank,function,undefined")
        XCTAssertEqual(run("onmessage = function () {}; typeof onmessage"), "function")
        XCTAssertEqual(run("addEventListener('x', function () { L('x') }); dispatchEvent(new Event('x')); log.join()"), "x")
        XCTAssertEqual(run("postMessage(1); close(); 'ok'"), "ok")
    }
}
