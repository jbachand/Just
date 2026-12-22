// AbortMessagingTests — BRG-07. AbortController / AbortSignal, MessageChannel / MessagePort / MessageEvent,
// BroadcastChannel (DOM/Abort.swift, DOM/Messaging.swift, DOM/MessagingClone.swift, the temporary DOM/EventsShim.swift)
// shapes, texts and task order, plus WPT dom/abort and webmessaging basics as Swift cases. Web-API error texts are
// JeffJS's (Environment/JeffJSPolyfills.swift, DOM/JeffJSEventBridge.swift) or BRG-01's DOMException defaults.

import XCTest
@testable import Just

final class AbortMessagingTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var clock: JustManualClock!
    var errors: [String] = []

    override func setUp() { makeRuntime() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func makeRuntime() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        clock = JustManualClock(now: 1000)
        rt.clock = clock
        errors = []
        rt.onError = { [unowned self] e in self.reportError(e) }
        ctx.installTimers(lazy: true)
        _ = ctx.eval(source: "var window = globalThis; var log = []; function L(x){ log.push(String(x)) }", filename: "h.js")
    }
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
    // MARK: Shapes, texts, task order

    func testShapesAndTexts() {
        let cases: [(String, String)] = [
            ("return [AbortSignal.timeout.length, AbortSignal.any.length, MessagePort.prototype.postMessage.length, BroadcastChannel.length].join()", "OK 1,1,1,1"),
            ("return [Object.getPrototypeOf(AbortSignal)===EventTarget, Object.getPrototypeOf(MessageEvent.prototype)===Event.prototype].join()", "OK true,true"),
            ("var c=new AbortController(); return [c.signal===c.signal, c.signal.aborted, Object.prototype.toString.call(c.signal), String(c.signal.onabort)].join()", "OK true,false,[object AbortSignal],null"),
            ("var c=new AbortController(); c.abort(); var r=c.signal.reason; return [r.name, r.message, r.code].join()", "OK AbortError,signal is aborted without reason,20"),
            ("var c=new AbortController(); c.abort('x'); c.abort('y'); return c.signal.reason", "OK x"),
            ("var c=new MessageChannel(); return [Object.prototype.toString.call(c.port1), c.port1===c.port1, String(c.port1.onmessage)].join()", "OK [object MessagePort],true,null"),
            ("var c=new MessageChannel(); try { c.port1.postMessage(1, [c.port1]) } catch(e) { return e.name + e.code }", "OK DataCloneError25"),
            ("var b=new BroadcastChannel(1); return [b.name, typeof b.name].join()", "OK 1,string"),
            ("var b=new BroadcastChannel('x'); b.close(); try { b.postMessage(1) } catch(e) { return e.name + e.code }", "OK InvalidStateError11"),
            ("var e=new MessageEvent('message'); return [e.type, e.data, e.origin, e.lastEventId, e.source, Object.isFrozen(e.ports), e.ports===e.ports, e.isTrusted].join()", "OK message,,,,,true,true,false"),
            ("var t=new EventTarget(); var e=new Event('x'); var m; t.addEventListener('x', function(){ try { t.dispatchEvent(e) } catch(x) { m = x.message } }); t.dispatchEvent(e); return m", "OK Failed to execute 'dispatchEvent' on 'EventTarget': The event is already being dispatched."),
        ]
        for (body, expected) in cases { XCTAssertEqual(sync(body), expected, body) }
    }

    func testTaskOrder() {
        let cases: [(String, String)] = [
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){L('m'+e.data)}; c.port2.postMessage(1); setTimeout(function(){L('t')},0); Promise.resolve().then(function(){L('p')}); c.port2.postMessage(2)", "p,t,m1,m2"),
            ("var c=new MessageChannel(); setTimeout(function(){L('t0')},0); c.port1.onmessage=function(e){L('m'+e.data); Promise.resolve().then(function(){L('p'+e.data)})}; c.port2.postMessage(1); c.port2.postMessage(2)", "t0,m1,p1,m2,p2"),
            ("var c=new MessageChannel(); c.port1.addEventListener('message',function(e){L('l:'+e.data)}); c.port2.postMessage(1); setTimeout(function(){L('start'); c.port1.start()},20)", "start,l:1"),
            ("var c=new AbortController(); c.signal.addEventListener('abort',function(){L('A')}); setTimeout(function(){L('t')},0); c.abort(); L('sync')", "A,sync,t"),
            ("var s=AbortSignal.timeout(5); s.onabort=function(e){L(s.reason.name+':'+s.reason.message+':'+s.reason.code)}", "TimeoutError:signal timed out:23"),
        ]
        for (body, expected) in cases {
            tearDown(); makeRuntime()
            XCTAssertEqual(probe(body), expected, body)
        }
    }

    func testBroadcastOriginIsOpaque() {
        XCTAssertEqual(probe("var a=new BroadcastChannel('c'), b=new BroadcastChannel('c'); b.onmessage=function(e){L(e.origin+':'+e.data)}; a.postMessage(1)"), "null:1")
    }

    // MARK: WPT dom/abort basics

    func testWPTAbortSignal() {
        let cases: [(String, String)] = [
            // event.any.js
            ("var c=new AbortController(), s=c.signal, n=0; s.onabort=function(){n++}; c.abort(); return [n, s.aborted].join()", "OK 1,true"),
            ("var c=new AbortController(), s=c.signal, n=0; s.addEventListener('abort',function(){n++}); c.abort(); c.abort(); return n", "OK 1"),
            ("var c=new AbortController(), s=c.signal, ev; s.onabort=function(e){ev=e}; c.abort(); return [ev.type, ev.bubbles, ev.cancelable, ev.isTrusted].join()", "OK abort,false,false,true"),
            ("var c=new AbortController(); c.abort(); var e=c.signal.reason; return [e instanceof DOMException, e.name, e.code].join()", "OK true,AbortError,20"),
            ("var c=new AbortController(), r={}; c.abort(r); return c.signal.reason===r", "OK true"),
            ("var s=AbortSignal.abort(); return [s.aborted, s.reason.name].join()", "OK true,AbortError"),
            ("var r=new Error('x'), s=AbortSignal.abort(r); return s.reason===r", "OK true"),
            ("var s=AbortSignal.abort('R'); try { s.throwIfAborted(); return 'no' } catch(e) { return e }", "OK R"),
            ("var c=new AbortController(); c.signal.throwIfAborted(); return 'ok'", "OK ok"),
            // abort-signal-any.any.js
            ("var a=new AbortController(), s=AbortSignal.any([a.signal]); a.abort('x'); return [s.aborted, s.reason].join()", "OK true,x"),
            ("var a=new AbortController(), s=AbortSignal.any([a.signal, a.signal]); var n=0; s.onabort=function(){n++}; a.abort(); return n", "OK 1"),
            ("var a=new AbortController(), b=new AbortController(), s=AbortSignal.any([a.signal, b.signal]); b.abort('b'); a.abort('a'); return s.reason", "OK b"),
            ("var a=AbortSignal.abort('first'), b=AbortSignal.abort('second'); return AbortSignal.any([a,b]).reason", "OK first"),
            ("var a=new AbortController(), s1=AbortSignal.any([a.signal]), s2=AbortSignal.any([s1]); var o=[]; a.signal.onabort=function(){o.push('a'+s2.aborted)}; s1.onabort=function(){o.push('s1')}; s2.onabort=function(){o.push('s2')}; a.abort(); return o.join()", "OK atrue,s1,s2"),
            ("var a=new AbortController(); var s=AbortSignal.any([a.signal]); var r; s.onabort=function(){ r = a.signal.aborted && s.reason === a.signal.reason }; a.abort(); return r", "OK true"),
            // AddEventListenerOptions.signal (dom/events/AddEventListenerOptions-signal.any.js)
            ("var t=new EventTarget(), c=new AbortController(), n=0; t.addEventListener('x', function(){n++}, {signal: c.signal}); t.dispatchEvent(new Event('x')); c.abort(); t.dispatchEvent(new Event('x')); return n", "OK 1"),
            ("var t=new EventTarget(), n=0; t.addEventListener('x', function(){n++}, {signal: AbortSignal.abort()}); t.dispatchEvent(new Event('x')); return n", "OK 0"),
            ("var t=new EventTarget(), n=0; t.addEventListener('x', {handleEvent: function(){n++}}); t.dispatchEvent(new Event('x')); return n", "OK 1"),
            ("var t=new EventTarget(), o=[]; t.addEventListener('x', function(e){ e.stopImmediatePropagation(); o.push(1) }); t.addEventListener('x', function(){ o.push(2) }); t.dispatchEvent(new Event('x')); return o.join()", "OK 1"),
            ("var t=new EventTarget(); t.addEventListener('x', function(e){ e.preventDefault() }); return [t.dispatchEvent(new Event('x',{cancelable:true})), t.dispatchEvent(new Event('x'))].join()", "OK false,true"),
            ("var t=new EventTarget(); var e=new Event('x'); t.addEventListener('x', function(){ try { t.dispatchEvent(e) } catch(x) { L(x.name) } }); t.dispatchEvent(e); return log.join()", "OK InvalidStateError"),
        ]
        for (body, expected) in cases { XCTAssertEqual(sync(body), expected, body) }
    }

    func testAbortSignalTimeout() {
        XCTAssertEqual(probe("var s=AbortSignal.timeout(50); s.onabort=function(){L(s.reason.name)}; setTimeout(function(){L('t10')},10); setTimeout(function(){L('t100')},100)"),
                       "t10,TimeoutError,t100")
        // The internal timer takes no setTimeout id.
        XCTAssertEqual(sync("var a=setTimeout(function(){}); AbortSignal.timeout(5); var b=setTimeout(function(){}); return b-a"), "OK 1")
        // A timeout signal nobody references still fires its listener (the timer owns it).
        XCTAssertEqual(probe("(function(){ AbortSignal.timeout(1).addEventListener('abort', function(){ L('fired') }) })()"), "fired")
    }

    // MARK: WPT webmessaging basics

    func testWPTMessageChannel() {
        let cases: [(String, String)] = [
            // MessageChannel_implied_start.html / basics
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){L(e.data)}; c.port2.postMessage('ping')", "ping"),
            ("var c=new MessageChannel(); c.port2.onmessage=function(e){L(e.data)}; c.port1.postMessage('a'); c.port1.postMessage('b'); c.port1.postMessage('c')", "a,b,c"),
            // MessageChannel_transfer_xsite / ports
            ("var c=new MessageChannel(), d=new MessageChannel(); d.port2.onmessage=function(e){ var p=e.ports[0]; p.onmessage=function(m){L('got '+m.data)}; L(e.ports.length) }; d.port1.postMessage('', [c.port2]); setTimeout(function(){ c.port1.postMessage('via') }, 5)", "1,got via"),
            // close semantics
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){L(e.data)}; c.port2.close(); c.port2.postMessage(1); setTimeout(function(){L('t')},1)", "t"),
            // structured data
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){ var d=e.data; L([d.a, d.b[1], d.m.get('k'), d.s.has(2), d.d.getTime(), d.r.source, d.big, typeof d.big].join()) }; c.port2.postMessage({a:1, b:[0,'x'], m:new Map([['k','v']]), s:new Set([2]), d:new Date(7), r:/ab+/g, big:12345678901234567890n})",
             "1,x,v,true,7,ab+,12345678901234567890,bigint"),
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){ L(e.data === 'lone \\uD800' ) }; c.port2.postMessage('lone \\uD800')", "true"),
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){ var v=e.data; L([v.byteLength, v[0], v.buffer.byteLength].join()) }; var u=new Uint8Array([9,8,7,6]).subarray(1,3); c.port2.postMessage(u)", "2,8,4"),
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){ var v=e.data; L([v.getUint8(1), v.byteLength].join()) }; c.port2.postMessage(new DataView(new Uint8Array([1,2,3]).buffer, 1))", "3,2"),
            ("var c=new MessageChannel(); c.port1.onmessage=function(e){ L(e.data.x) }; c.port2.postMessage({get x(){ return 'getter' }})", "getter"),
            ("var c=new MessageChannel(); try { c.port2.postMessage({f: function(){}}) } catch(e) { L(e.name) }", "DataCloneError"),
            ("var c=new MessageChannel(); try { c.port2.postMessage(new WeakMap()) } catch(e) { L(e.name) }", "DataCloneError"),
            ("var c=new MessageChannel(); var b=new ArrayBuffer(4); try { c.port2.postMessage(1, [b, b]) } catch(e) { L(e.name + b.byteLength) }", "DataCloneError4"),
            // MessageEvent constructor (webmessaging/MessageEvent.html)
            ("var c=new MessageChannel(); var e=new MessageEvent('m', {data: 5, ports: [c.port1], source: c.port2}); L([e.data, e.ports.length, e.ports[0]===c.port1, e.source===c.port2, Object.isFrozen(e.ports), e.ports===e.ports].join())", "5,1,true,true,true,true"),
            ("var e=new MessageEvent('m'); e.initMessageEvent('n', false, false, 'D', 'O', 'I', null, []); L([e.type, e.data, e.origin, e.lastEventId].join())", "n,D,O,I"),
            // BroadcastChannel (webmessaging/broadcastchannel/basics.any.js)
            ("var a=new BroadcastChannel('x'), b=new BroadcastChannel('x'), c=new BroadcastChannel('x'); b.onmessage=function(e){L('b'+e.data)}; c.onmessage=function(e){L('c'+e.data)}; a.onmessage=function(){L('self')}; a.postMessage(1)", "b1,c1"),
            ("var a=new BroadcastChannel('x'), b=new BroadcastChannel('y'); b.onmessage=function(){L('no')}; a.postMessage(1); setTimeout(function(){L('t')},1)", "t"),
            ("var a=new BroadcastChannel('x'), b=new BroadcastChannel('x'); b.onmessage=function(e){ L(e.data); b.close() }; a.postMessage(1); a.postMessage(2)", "1"),
            ("(function(){ var b=new BroadcastChannel('gc'); b.onmessage=function(e){L('kept '+e.data)} })(); new BroadcastChannel('gc').postMessage(1)", "kept 1"),
            ("(function(){ var c=new MessageChannel(); c.port1.onmessage=function(e){L('port kept '+e.data)}; c.port2.postMessage(1) })()", "port kept 1"),
        ]
        for (body, expected) in cases {
            tearDown(); makeRuntime()
            XCTAssertEqual(probe(body), expected, body)
        }
    }

    // MARK: Retention

    func testNoLeaks() {
        _ = run("AbortController, AbortSignal, MessageChannel, MessagePort, BroadcastChannel, MessageEvent, Event, EventTarget, DOMException")
        _ = probe("var c=new AbortController(); c.signal.onabort=function(){}; c.abort()")   // materialise prototypes
        // Run the scenario once to materialise every lazy prototype / atom it touches, then again under measurement:
        // the second run must return the heap to the same live-object and payload counts.
        let pay = justPayloadLive
        for round in 0..<2 {
            run("log = []")
            rt.collectGarbage()
            let before = rt.stats.liveObjects
            _ = probe("""
                (function(){
                  var c = new AbortController(); var s = c.signal; s.onabort = function(){ L(s.aborted) };
                  s.addEventListener('abort', function(e){ e.target; c.signal }); c.abort(new Map());
                  var a = AbortSignal.any([AbortSignal.abort(), new AbortController().signal]);
                  var d = new AbortController(); var dep = AbortSignal.any([d.signal]); dep.onabort = function(){ L('dep') }; d.abort();
                  var t = AbortSignal.timeout(3); t.onabort = function(){ L('timeout') };
                  var ch = new MessageChannel(); ch.port1.onmessage = function(e){ L(e.data.m.size); ch.port1.close() };
                  ch.port2.postMessage({m: new Map([[1,2]]), self: ch.port2 === ch.port2});
                  var x = new MessageChannel(), y = new MessageChannel(); y.port1.onmessage = function(e){ e.ports[0].close(); y.port1.close() };
                  y.port2.postMessage(null, [x.port1]);
                  var b1 = new BroadcastChannel('n'), b2 = new BroadcastChannel('n'); b2.onmessage = function(e){ L(e.data); b2.close(); b1.close() };
                  b1.postMessage('bc');
                  var cyc = new EventTarget(); cyc.addEventListener('x', function(){ cyc });
                })()
                """)
            XCTAssertEqual(run("log.join()"), "true,dep,1,bc,timeout")
            run("log = []")
            rt.collectGarbage()
            XCTAssertEqual(justPayloadLive, pay)
            if round == 1 { XCTAssertEqual(rt.stats.liveObjects, before) }
        }
        // Teardown with a rooted port, a pending timeout and queued messages.
        _ = run("var keep = new MessageChannel(); keep.port1.onmessage = function(){}; AbortSignal.timeout(100000); var q = new MessageChannel(); q.port2.postMessage(new Map())")
        ctx = nil; rt.teardown(); rt = nil
        XCTAssertEqual(justPayloadLive, pay)
    }
}
