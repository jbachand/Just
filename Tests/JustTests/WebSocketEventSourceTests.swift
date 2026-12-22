// WebSocketEventSourceTests — BRG-14: WebSocket / CloseEvent / EventSource (DOM/WebSocket.swift, DOM/EventSource.swift,
// Net/SocketHosts.swift, Net/EventStreamParser.swift) with fake hosts (no network): shapes, texts, readyState
// transitions, event order, binaryType, bufferedAmount, close validation, protocols, EventSource reconnection /
// lastEventId / retry and the text/event-stream parser (WPT eventsource/ format-* cases as parser tables).

import XCTest
@testable import Just

final class FakeWSConnection: JustWebSocketConnection {
    let request: JustWebSocketRequest
    let client: JustWebSocketClient
    var sent: [String] = []
    var closed: (Int?, String)? = nil
    var cancelled = false
    init(_ r: JustWebSocketRequest, _ c: JustWebSocketClient) { request = r; client = c }
    func send(text: String) { sent.append("T:" + text) }
    func send(data: Data) { sent.append("B:" + data.map(String.init).joined(separator: ".")) }
    func close(code: Int?, reason: String) { closed = (code, reason) }
    func cancel() { cancelled = true }
}
final class FakeWSHost: JustWebSocketHost {
    var conns: [FakeWSConnection] = []
    var last: FakeWSConnection { conns.last! }
    func connect(_ request: JustWebSocketRequest, client: JustWebSocketClient) -> JustWebSocketConnection {
        let c = FakeWSConnection(request, client); conns.append(c); return c
    }
}
final class FakeESConnection: JustEventSourceConnection {
    let request: JustEventSourceRequest
    let client: JustEventSourceClient
    var cancelled = false
    init(_ r: JustEventSourceRequest, _ c: JustEventSourceClient) { request = r; client = c }
    func cancel() { cancelled = true }
    func ok(_ type: String = "text/event-stream") { client.didReceiveResponse(status: 200, contentType: type, url: request.url) }
    func body(_ s: String) { client.didReceive(data: Data(s.utf8)) }
}
final class FakeESHost: JustEventSourceHost {
    var conns: [FakeESConnection] = []
    var last: FakeESConnection { conns.last! }
    func open(_ request: JustEventSourceRequest, client: JustEventSourceClient) -> JustEventSourceConnection {
        let c = FakeESConnection(request, client); conns.append(c); return c
    }
}

final class WebSocketEventSourceTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var clock: JustManualClock!
    var ws: FakeWSHost!
    var es: FakeESHost!

    override func setUp() { makeRuntime() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func makeRuntime(hosts: Bool = true) {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        clock = JustManualClock(now: 1000)
        rt.clock = clock
        ctx.installTimers(lazy: true)
        ctx.baseURL = "https://example.com/app/page.html"
        ws = FakeWSHost(); es = FakeESHost()
        if hosts { ctx.webSocketHost = ws; ctx.eventSourceHost = es }
        _ = ctx.eval(source: "var log = []; function L(x){ log.push(String(x)) }", filename: "h.js")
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
    private func loop() { ctx.drainMicrotasks(); rt.runLoop() }
    private func takeLog() -> String { let r = run("log.join(',')"); run("log = []"); return r }

    // MARK: WebSocket shapes and texts

    func testPageWebSocketOriginComesFromDocument() {
        ctx.baseURL = "https://assets.example.test/subdirectory/"
        ctx.fetchSettings.documentURL = "https://page.example.test/document"
        run("globalThis.socket = new WebSocket('/socket')")
        XCTAssertEqual(ws.last.request.url, "wss://assets.example.test/socket")
        XCTAssertEqual(ws.last.request.origin, "https://page.example.test")
    }

    func testRetiringFrameClosesSocketsAndDropsLaterReports() {
        let parent = ctx!
        let document = FakeNode.document()
        let frame = document.el("iframe")
        document.kids[0].kids[1].justInsertChild(frame, before: nil)
        parent.attachDocument(document)
        parent.window.url = "https://example.com/app/page.html"
        parent.fetchSettings.documentURL = parent.baseURL
        let child = parent.newRealm()
        let childDocument = FakeNode.document()
        child.configureSameOriginFrame(parent: parent, element: frame, url: "about:blank",
                                       baseURL: "https://example.com/app/page.html", inheritsOrigin: true)
        child.attachDocument(childDocument)
        ctx = child
        run("""
            globalThis.messages = 0;
            globalThis.socket = new WebSocket('/socket');
            socket.onmessage = () => { messages += 1; };
            """)
        let connection = ws.last
        XCTAssertEqual(connection.request.origin, "https://example.com")
        connection.client.didOpen()
        XCTAssertTrue(rt.tick())
        XCTAssertEqual(run("String(socket.readyState)"), "1")
        connection.client.didReceive(text: "already queued")
        child.retireFrameDocument()
        XCTAssertTrue(connection.cancelled)
        connection.client.didReceive(text: "late")
        while rt.tick() {}
        XCTAssertEqual(run("[socket.readyState, messages].join()"), "3,0")
        run("globalThis.afterRetirement = new WebSocket('/socket')")
        XCTAssertEqual(ws.conns.count, 1)
    }

    func testWebSocketShapes() {
        let cases: [(String, String)] = [
            ("return [WebSocket.length, WebSocket.CONNECTING, WebSocket.OPEN, WebSocket.CLOSING, WebSocket.CLOSED, WebSocket.prototype.CLOSED].join()", "OK 1,0,1,2,3,3"),
            ("return Object.getPrototypeOf(WebSocket.prototype) === EventTarget.prototype", "OK true"),
            ("var w = new WebSocket('ws://h/x'); return [w.url, w.readyState, w.bufferedAmount, w.protocol, w.extensions, w.binaryType, String(w.onopen), Object.prototype.toString.call(w)].join()", "OK ws://h/x,0,0,,,blob,null,[object WebSocket]"),
            ("return new WebSocket('http://h:80/a?b').url", "OK ws://h/a?b"),
            ("return new WebSocket('https://h/').url", "OK wss://h/"),
            ("return new WebSocket('/sock').url", "OK wss://example.com/sock"),
            ("new WebSocket('ftp://h/')", "SyntaxError: The string did not match the expected pattern."),
            ("new WebSocket('ws://h/#frag')", "SyntaxError: The string did not match the expected pattern."),
            ("new WebSocket('ws://[bad')", "SyntaxError: The string did not match the expected pattern."),
            ("new WebSocket('ws://h/', ['a', 'a'])", "SyntaxError: The string did not match the expected pattern."),
            ("new WebSocket('ws://h/', 'a b')", "SyntaxError: The string did not match the expected pattern."),
            ("new WebSocket('ws://h/', '')", "SyntaxError: The string did not match the expected pattern."),
            ("new WebSocket('ws://h/', ['é'])", "SyntaxError: The string did not match the expected pattern."),
            ("return new WebSocket('ws://h/', ['a', 'A']).readyState", "OK 0"),
            ("new WebSocket('ws://h/').send('x')", "InvalidStateError: The object is in an invalid state."),
            ("new WebSocket('ws://h/').close(1001)", "InvalidAccessError: The object does not support the operation or argument."),
            ("new WebSocket('ws://h/').close(2999)", "InvalidAccessError: The object does not support the operation or argument."),
            ("new WebSocket('ws://h/').close(5000)", "InvalidAccessError: The object does not support the operation or argument."),
            ("new WebSocket('ws://h/').close(1000, 'x'.repeat(124))", "SyntaxError: The string did not match the expected pattern."),
            ("new WebSocket('ws://h/').close(1000, '\\u00e9'.repeat(62))", "SyntaxError: The string did not match the expected pattern."),
            ("var w = new WebSocket('ws://h/'); w.close(4999, 'x'.repeat(123)); return w.readyState", "OK 2"),
            ("var w = new WebSocket('ws://h/'); w.binaryType = 'arraybuffer'; w.binaryType = 'nope'; return w.binaryType", "OK arraybuffer"),
            ("WebSocket('ws://h/')", "TypeError: Constructor requires 'new' operator"),
            ("var e = new CloseEvent('close', {code: 4000, reason: 'r', wasClean: true}); return [e.type, e.code, e.reason, e.wasClean, e instanceof Event, e.isTrusted].join()", "OK close,4000,r,true,true,false"),
            ("var e = new CloseEvent('x'); return [e.code, e.reason, e.wasClean].join()", "OK 0,,false"),
        ]
        for (body, expected) in cases { XCTAssertEqual(sync(body), expected, body) }
        XCTAssertEqual(ws.conns.first?.request.url, "ws://h/x")
    }

    func testRequestCarriesProtocolsAndOrigin() {
        run("var w = new WebSocket('wss://h/p', ['chat', 'v2.json'])")
        XCTAssertEqual(ws.last.request.protocols, ["chat", "v2.json"])
        XCTAssertEqual(ws.last.request.origin, "https://example.com")
        run("var w2 = new WebSocket('wss://h/p', 'one')")
        XCTAssertEqual(ws.last.request.protocols, ["one"])
        run("var w3 = new WebSocket('wss://h/p')")
        XCTAssertEqual(ws.last.request.protocols, [])
    }

    // MARK: WebSocket lifecycle

    func testOpenMessageCloseOrder() {
        run("""
            var w = new WebSocket('ws://h/');
            w.onopen = function(e){ L('open:' + w.readyState + ':' + w.protocol + ':' + e.isTrusted) };
            w.addEventListener('message', function(e){ L('msg:' + e.data + ':' + e.origin + ':' + (e instanceof MessageEvent)); Promise.resolve().then(function(){ L('micro') }) });
            w.onerror = function(){ L('error') };
            w.onclose = function(e){ L('close:' + w.readyState + ':' + e.code + ':' + e.reason + ':' + e.wasClean + ':' + (e instanceof CloseEvent)) };
            """)
        let c = ws.last.client
        c.didOpen(protocol: "chat")
        c.didReceive(text: "hi")
        c.didReceive(text: "there")
        c.didClose(code: 1000, reason: "bye", wasClean: true)
        loop()
        XCTAssertEqual(takeLog(), "open:1:chat:true,msg:hi:ws://h:true,micro,msg:there:ws://h:true,micro,close:3:1000:bye:true:true")
        // Nothing after close.
        c.didReceive(text: "late")
        loop()
        XCTAssertEqual(takeLog(), "")
    }

    func testBinaryType() {
        run("""
            var w = new WebSocket('ws://h/');
            w.onmessage = function(e){ var d = e.data; if (d instanceof Blob) { L('blob' + d.size); d.text().then(function(t){ L('text:' + t) }) } else L(Object.prototype.toString.call(d) + new Uint8Array(d).join('.')) };
            """)
        ws.last.client.didOpen()
        ws.last.client.didReceive(data: Data([104, 105]))
        loop()
        XCTAssertEqual(takeLog(), "blob2,text:hi")
        run("w.binaryType = 'arraybuffer'")
        ws.last.client.didReceive(data: Data([1, 2, 255]))
        loop()
        XCTAssertEqual(takeLog(), "[object ArrayBuffer]1.2.255")
    }

    func testSendAndBufferedAmount() {
        run("var w = new WebSocket('ws://h/'); w.onclose = function(){}")
        ws.last.client.didOpen()
        loop()
        XCTAssertEqual(sync("w.send('h\\u00e9'); w.send(new Uint8Array([1,2,3]).subarray(1)); w.send(new Uint16Array([258]).buffer); w.send(new Blob(['ab'])); w.send(5); return w.bufferedAmount"), "OK 10")
        XCTAssertEqual(ws.last.sent, ["T:hé", "B:2.3", "B:2.1", "B:97.98", "T:5"])
        ws.last.client.didSend(byteCount: 3)
        ws.last.client.didSend(byteCount: 2)
        loop()
        XCTAssertEqual(run("w.bufferedAmount"), "5")
        // After close() a send only grows bufferedAmount.
        XCTAssertEqual(sync("w.close(); w.send('abcd'); return [w.readyState, w.bufferedAmount].join()"), "OK 2,9")
        XCTAssertEqual(ws.last.sent.count, 5)
        XCTAssertEqual(ws.last.closed?.0, nil)
        XCTAssertEqual(ws.last.closed?.1, "")
        XCTAssertEqual(sync("w.send(); return 1"), "TypeError: Not enough arguments")
    }

    func testCloseWhileConnectingFails() {
        run("""
            var w = new WebSocket('ws://h/');
            w.onopen = function(){ L('open') };
            w.onerror = function(e){ L('error:' + w.readyState + ':' + e.constructor.name) };
            w.onclose = function(e){ L('close:' + e.code + ':' + e.wasClean) };
            w.close(); L('sync:' + w.readyState);
            """)
        XCTAssertTrue(ws.last.cancelled)
        ws.last.client.didOpen()     // stale: the connection was abandoned
        loop()
        XCTAssertEqual(takeLog(), "sync:2,error:3:Event,close:1006:false")
        XCTAssertEqual(sync("w.close(); return w.readyState"), "OK 3")
    }

    func testCloseWhileOpenUsesHandshake() {
        run("var w = new WebSocket('ws://h/'); w.onclose = function(e){ L(e.code + ':' + e.reason + ':' + e.wasClean) }; w.onmessage = function(e){ L('m:' + e.data + ':' + w.readyState) }")
        ws.last.client.didOpen()
        loop()
        run("w.close(3000, 'done'); w.close(1000)")
        XCTAssertEqual(ws.last.closed?.0, 3000)
        XCTAssertEqual(ws.last.closed?.1, "done")
        ws.last.client.didReceive(text: "after")      // delivered while CLOSING (JeffJS)
        ws.last.client.didClose(code: 3000, reason: "done", wasClean: true)
        loop()
        XCTAssertEqual(takeLog(), "m:after:2,3000:done:true")
    }

    func testFailureFiresErrorThenClose() {
        run("var w = new WebSocket('ws://h/'); ['open','error','close'].forEach(function(t){ w.addEventListener(t, function(e){ L(t + ':' + w.readyState + (t == 'close' ? ':' + e.code + ':' + e.wasClean : '')) }) })")
        ws.last.client.didOpen()
        ws.last.client.didFail("reset")
        loop()
        XCTAssertEqual(takeLog(), "open:1,error:3,close:3:1006:false")
    }

    func testNoHostFails() {
        tearDown(); makeRuntime(hosts: false)
        run("var w = new WebSocket('ws://h/'); w.onerror = function(){ L('error') }; w.onclose = function(e){ L('close' + e.code) }")
        loop()
        XCTAssertEqual(takeLog(), "error,close1006")
    }

    func testDefaultHostUsedWithoutRealmHost() {
        tearDown(); makeRuntime(hosts: false)
        let h = FakeWSHost()
        JustNetworkHosts.webSocket = h
        defer { JustNetworkHosts.webSocket = nil }
        run("var w = new WebSocket('ws://d/'); w.onopen = function(){ L('open') }")
        h.last.client.didOpen()
        loop()
        XCTAssertEqual(takeLog(), "open")
    }

    func testReportsFromAnotherThread() {
        run("var w = new WebSocket('ws://h/'); var n = 0; w.onmessage = function(){ n++ }; w.onclose = function(){ L('n' + n) }")
        let c = ws.last.client
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            c.didOpen()
            for i in 0..<100 { c.didReceive(text: "\(i)") }
            c.didClose(code: 1000, reason: "", wasClean: true)
            done.signal()
        }
        done.wait()
        loop()
        XCTAssertEqual(takeLog(), "n100")
    }

    func testUnreferencedSocketWithListenersKeepsFiring() {
        run("(function(){ var w = new WebSocket('ws://h/'); w.onmessage = function(e){ L('kept ' + e.data) } })()")
        rt.collectGarbage()
        ws.last.client.didOpen()
        ws.last.client.didReceive(text: "x")
        loop()
        XCTAssertEqual(takeLog(), "kept x")
    }

    // MARK: EventSource

    func testEventSourceShapes() {
        let cases: [(String, String)] = [
            ("return [EventSource.length, EventSource.CONNECTING, EventSource.OPEN, EventSource.CLOSED].join()", "OK 1,0,1,2"),
            ("var s = new EventSource('/ev'); return [s.url, s.readyState, s.withCredentials, String(s.onmessage), Object.getPrototypeOf(EventSource.prototype) === EventTarget.prototype].join()", "OK https://example.com/ev,0,false,null,true"),
            ("return new EventSource('x', {withCredentials: true}).withCredentials", "OK true"),
            ("new EventSource('http://[x')", "SyntaxError: The string did not match the expected pattern."),
            ("var s = new EventSource('/e'); s.close(); return s.readyState", "OK 2"),
        ]
        for (body, expected) in cases { XCTAssertEqual(sync(body), expected, body) }
        XCTAssertEqual(es.conns.first?.request.headers.map { $0.0 + ":" + $0.1 }, ["Accept:text/event-stream"])
        XCTAssertEqual(es.conns.first?.request.origin, "https://example.com")
    }

    func testEventSourceStream() {
        run("""
            var s = new EventSource('/ev');
            s.onopen = function(e){ L('open:' + s.readyState) };
            s.onmessage = function(e){ L('m:' + JSON.stringify(e.data) + ':' + e.lastEventId + ':' + e.origin + ':' + e.isTrusted) };
            s.addEventListener('ping', function(e){ L('ping:' + e.data + ':' + (e instanceof MessageEvent)) });
            """)
        let c = es.last
        c.ok("text/event-stream; charset=utf-8")
        c.body("\u{FEFF}data: one\n\n: comment\nid: 7\ndata: two\ndata:three\n\nevent: ping\ndata")
        c.body(": x\n\ndata: half")
        loop()
        XCTAssertEqual(takeLog(), "open:1,m:\"one\"::https://example.com:true,m:\"two\\nthree\":7:https://example.com:true,ping:x:true")
        c.body("\r\n\r")
        c.body("\ndata: end\r\r")
        loop()
        XCTAssertEqual(takeLog(), "m:\"half\":7:https://example.com:true,m:\"end\":7:https://example.com:true")
    }

    func testEventSourceBadResponseFails() {
        for (status, type) in [(200, "text/plain"), (204, "text/event-stream"), (500, "text/event-stream")] {
            tearDown(); makeRuntime()
            run("var s = new EventSource('/e'); s.onerror = function(){ L('error:' + s.readyState) }; s.onopen = function(){ L('open') }")
            es.last.client.didReceiveResponse(status: status, contentType: type)
            loop()
            XCTAssertEqual(takeLog(), "error:2", "\(status) \(type)")
            XCTAssertTrue(es.last.cancelled)
            XCTAssertEqual(es.conns.count, 1)
        }
    }

    func testEventSourceReconnects() {
        run("""
            var s = new EventSource('/e');
            s.onopen = function(){ L('open') };
            s.onerror = function(){ L('error:' + s.readyState) };
            s.onmessage = function(e){ L(e.data + '@' + e.lastEventId) };
            """)
        es.last.ok()
        es.last.body("retry: 500\nid: 42\ndata: a\n\ndata: cut")
        es.last.client.didFinish()
        loop()
        XCTAssertEqual(takeLog(), "open,a@42,error:0")
        XCTAssertEqual(es.conns.count, 2)
        XCTAssertEqual(clock.now, 1500)
        XCTAssertEqual(es.conns[1].request.lastEventId, "42")
        XCTAssertTrue(es.conns[1].request.headers.contains { $0 == ("Last-Event-ID", "42") })
        // A stream that dispatches without an id keeps the last event ID.
        es.last.ok()
        es.last.body("data: b\n\n")
        loop()
        XCTAssertEqual(takeLog(), "open,b@42")
        // Network error -> reconnect too; close() during the wait cancels it.
        es.last.client.didFail()
        loop(); run("0")
        XCTAssertEqual(es.conns.count, 3)
        XCTAssertEqual(takeLog(), "error:0")
        es.last.client.didFail()
        ctx.drainMicrotasks(); rt.tick()
        run("s.close()")
        loop()
        XCTAssertEqual(es.conns.count, 3)
        XCTAssertEqual(takeLog(), "error:0")
        XCTAssertEqual(run("s.readyState"), "2")
    }

    func testEventSourceCloseInErrorStopsReconnect() {
        run("var s = new EventSource('/e'); s.onerror = function(){ L('error'); s.close() }")
        es.last.ok()
        es.last.client.didFinish()
        loop()
        XCTAssertEqual(takeLog(), "error")
        XCTAssertEqual(es.conns.count, 1)
    }

    func testEventSourceAbortedFails() {
        run("var s = new EventSource('/e'); s.onerror = function(){ L('error:' + s.readyState) }")
        es.last.client.didFail(aborted: true)
        loop()
        XCTAssertEqual(takeLog(), "error:2")
        XCTAssertEqual(es.conns.count, 1)
    }

    func testEventSourceCloseDuringDispatch() {
        run("var s = new EventSource('/e'); s.onmessage = function(e){ L(e.data); s.close() }")
        es.last.ok()
        es.last.body("data: 1\n\ndata: 2\n\n")
        loop()
        XCTAssertEqual(takeLog(), "1")
        XCTAssertTrue(es.last.cancelled)
    }

    // MARK: Parser (WPT eventsource/format-*.htm as tables)

    private func parse(_ chunks: [[UInt8]]) -> [String] {
        var p = JustEventStreamParser()
        p.beginStream()
        var out: [String] = []
        for c in chunks { out += p.feed(c).map { "\($0.type)|\($0.data)|\($0.lastEventId)" } }
        return out
    }
    private func parse(_ s: String) -> [String] { parse([Array(s.utf8)]) }

    func testParser() {
        XCTAssertEqual(parse("data:1\n\ndata: 2\n\n"), ["message|1|", "message|2|"])                     // format-field-data
        XCTAssertEqual(parse("data:  x\n\n"), ["message| x|"])                                          // one space dropped
        XCTAssertEqual(parse("data\n\ndata\ndata\n\n"), ["message||", "message|\n|"])                    // empty data lines
        XCTAssertEqual(parse("data: x"), [])                                                            // no blank line
        XCTAssertEqual(parse("event: e\n\ndata: y\n\n"), ["message|y|"])                                 // event reset on empty data
        XCTAssertEqual(parse("event:test\ndata:x\n\n"), ["test|x|"])                                    // format-field-event
        XCTAssertEqual(parse("Data: x\n\ndata : y\n\n"), [])                                            // case-sensitive names
        XCTAssertEqual(parse("id: 1\ndata: a\n\nid\ndata: b\n\n"), ["message|a|1", "message|b|"])        // empty id resets
        XCTAssertEqual(parse("id: a\u{0}b\ndata: x\n\n"), ["message|x|"])                                // NUL in id ignored
        XCTAssertEqual(parse("data:a\r\ndata:b\rdata:c\n\r\n"), ["message|a\nb\nc|"])                   // CR / LF / CRLF
        XCTAssertEqual(parse([Array("data: a\r".utf8), Array("\ndata: b\n\n".utf8)]), ["message|a\nb|"])  // CRLF across chunks
        XCTAssertEqual(parse([[0xEF, 0xBB], [0xBF] + Array("data: x\n\n".utf8)]), ["message|x|"])        // BOM across chunks
        XCTAssertEqual(parse([[0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF] + Array("data: x\n\n".utf8)]), [])       // second BOM = field name
        XCTAssertEqual(parse([Array("data: \u{00E9}".utf8.prefix(7)), Array("\u{00E9}\n\n".utf8.suffix(3))]), ["message|\u{00E9}|"])
        XCTAssertEqual(parse([Array("data: ".utf8) + [0xFF] + Array("\n\n".utf8)]), ["message|\u{FFFD}|"])
        var p = JustEventStreamParser(); p.beginStream()
        _ = p.feed(Array("retry: 1000\nretry: 1a\nretry:\n".utf8))
        XCTAssertEqual(p.reconnectionTime, 1000)
        _ = p.feed(Array("id: 9\n".utf8))
        XCTAssertEqual(p.lastEventId, "")                                                               // set at dispatch only
        _ = p.feed(Array("\n".utf8))
        XCTAssertEqual(p.lastEventId, "9")
    }

    // MARK: Lifetime

    func testNoLeaksAndTeardown() {
        _ = run("WebSocket, EventSource, CloseEvent, MessageEvent, Event, Blob")
        let pay = justPayloadLive
        for round in 0..<2 {
            run("log = []")
            rt.collectGarbage()
            let before = rt.stats.liveObjects
            run("""
                (function(){
                  var w = new WebSocket('ws://h/'); w.onmessage = function(e){ L(e.data) }; w.onclose = function(){ w };
                  var s = new EventSource('/e'); s.onmessage = function(e){ L(e.data); s.close() };
                  var x = new WebSocket('ws://h/'); x.onerror = function(){}; x.close();
                })()
                """)
            let n = ws.conns.count
            ws.conns[n - 2].client.didOpen()
            ws.conns[n - 2].client.didReceive(data: Data([1]))
            ws.conns[n - 2].client.didClose(code: 1000, reason: "", wasClean: true)
            es.last.ok(); es.last.body("data: z\n\n")
            loop()
            rt.collectGarbage()
            XCTAssertEqual(justPayloadLive, pay)
            if round == 1 { XCTAssertEqual(rt.stats.liveObjects, before) }
        }
        // Teardown with open sockets, a pending reconnection and a report posted after teardown.
        run("var keep = new WebSocket('ws://h/'); keep.onmessage = function(){}; var src = new EventSource('/e'); src.onerror = function(){}")
        es.last.ok(); es.last.client.didFinish()
        loop()
        let late = ws.last.client
        late.didOpen()
        ctx = nil; rt.teardown(); rt = nil
        late.didReceive(text: "after teardown")
        XCTAssertEqual(justPayloadLive, pay)
    }

    func testWorkerScopeExposesAndNoneDoesNot() {
        var o = JustOptions(); o.globalScope = .worker
        let r = JustRuntime(options: o); defer { r.teardown() }
        let c = r.newContext()
        let v = c.eval(source: "[typeof WebSocket, typeof EventSource, typeof CloseEvent].join()", filename: "w.js")
        XCTAssertEqual(c.string(of: v), "function,function,function"); c.release(v)
        let n = JustRuntime(options: JustOptions()); defer { n.teardown() }
        let nc = n.newContext()
        let nv = nc.eval(source: "typeof WebSocket", filename: "n.js")
        XCTAssertEqual(nc.string(of: nv), "undefined"); nc.release(nv)
    }
}
