import XCTest
@testable import Just

final class XHRTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var host: FakeFetchHost!
    private var clock: JustManualClock!

    override func setUp() {
        var options = JustOptions()
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        context.baseURL = "https://example.test/dir/page"
        host = FakeFetchHost()
        context.fetchSettings.host = host
        clock = JustManualClock()
        runtime.clock = clock
    }

    override func tearDown() {
        runtime.teardown()
        runtime = nil
        context = nil
        host = nil
        clock = nil
    }

    @discardableResult
    private func run(_ source: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let value = context.eval(source: source, filename: "xhr.js")
        if value.isException {
            let error = context.takeException()
            XCTFail(context.errorText(error) ?? "Unknown exception", file: file, line: line)
            context.release(error)
            return ""
        }
        defer { context.release(value) }
        return context.string(of: value) ?? ""
    }

    func testEventsHeadersAndEncodedText() {
        host.respond = { request in
            .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: request.url,
                                           headers: [("Content-Type", "text/plain; charset=windows-1252"),
                                                     ("Content-Length", "1"), ("Set-Cookie", "secret=1"),
                                                     ("X-Custom", "first"), ("X-Custom", "second")],
                                           body: [0xE9]))
        }
        XCTAssertEqual(run("""
            globalThis.trace = [];
            globalThis.x = new XMLHttpRequest();
            x.onreadystatechange = () => trace.push(String(x.readyState));
            x.onloadstart = e => trace.push(e.type);
            x.addEventListener('progress', e => trace.push(e.isTrusted + ':' + e.loaded + ':' + e.total));
            x.onload = e => trace.push(e instanceof ProgressEvent ? 'load' : 'wrong');
            x.onloadend = () => trace.push('end');
            x.open('post', 'answer#ignored');
            x.setRequestHeader('x-author', ' one ');
            x.setRequestHeader('X-Author', 'two');
            x.setRequestHeader('Cookie', 'forbidden');
            x.send('sent');
            trace.join(',');
            """), "1,loadstart")
        runtime.runLoop(until: .idle)
        XCTAssertEqual(run("""
            [trace.join('|'), x.response, x.responseText, x.status, x.statusText, x.responseURL,
             x.getResponseHeader('X-CUSTOM'), x.getResponseHeader('set-cookie'), x.upload === x.upload].join(',');
            """), "1|loadstart|2|3|true:1:1|4|load|end,é,é,200,OK,https://example.test/dir/answer,first, second,,true")
        guard let request = host.requests.first else { return XCTFail("Missing XHR request") }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.body, Array("sent".utf8))
        XCTAssertEqual(host.header(request, "x-author"), "one, two")
        XCTAssertNil(host.header(request, "cookie"))
    }

    func testAbortTimeoutAndLateResponse() {
        host.respond = { _ in nil }
        run("""
            globalThis.trace = [];
            globalThis.x = new XMLHttpRequest();
            x.onreadystatechange = () => trace.push(String(x.readyState));
            x.onabort = () => trace.push('abort');
            x.ontimeout = () => trace.push('timeout');
            x.onloadend = () => trace.push('end');
            x.open('GET', '/slow');
            x.send();
            """)
        guard let id = host.requests.first?.id, let reply = host.pending[id] else { return XCTFail("Missing pending request") }
        XCTAssertEqual(run("x.abort(); [x.readyState,trace.join('|')].join(',')"), "0,1|4|abort|end")
        XCTAssertEqual(host.cancelled, [id])
        reply(.success(.init(status: 200, url: "https://example.test/slow", body: [1])))
        runtime.runLoop(until: .idle)
        run("x.open('GET','/timeout'); x.timeout = 15; x.send()")
        clock.advance(by: 16)
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(run("[x.status,x.readyState,trace.join('|')].join(',')"), "0,4,1|4|abort|end|1|4|timeout|end")
        XCTAssertEqual(host.cancelled.count, 2)
    }

    func testReuseJSONAndRequestError() {
        host.respond = { request in
            if request.url.hasSuffix("/json") {
                return .success(.init(status: 200, url: request.url, body: Array(#"{"value":7}"#.utf8)))
            }
            return .failure(JustFetchFailure(message: "Network down"))
        }
        run("""
            globalThis.x = new XMLHttpRequest();
            globalThis.trace = [];
            x.responseType = 'json';
            x.onload = () => {
                trace.push(x.response.value + ':' + (x.response === x.response));
                try { x.responseText; } catch(e) { trace.push(e.name); }
                x.open('GET', '/failure');
                x.send();
            };
            x.onerror = () => trace.push(String(x.status) + ':' + x.response);
            x.onloadend = () => trace.push('end');
            x.open('GET', '/json');
            x.setRequestHeader('x-first-request', 'discard on open');
            x.send();
            """)
        runtime.runLoop(until: .idle)
        XCTAssertEqual(run("trace.join(',')"), "7:true,InvalidStateError,0:null,end")
        guard host.requests.count == 2 else { return XCTFail("Expected two requests") }
        XCTAssertEqual(host.header(host.requests[0], "x-first-request"), "discard on open")
        XCTAssertNil(host.header(host.requests[1], "x-first-request"))
    }

    func testProgressEventConstructorAndAsyncPolicy() {
        XCTAssertEqual(run("""
            const e = new ProgressEvent('progress', {lengthComputable:true, loaded:2, total:3});
            const x = new XMLHttpRequest();
            const faults = [];
            try { x.send() } catch(e) { faults.push(e.name) }
            try { x.open('TRACE','/blocked') } catch(e) { faults.push(e.name) }
            try { x.open('GET','/sync',false) } catch(e) { faults.push(e.name) }
            [e.isTrusted, e.loaded, e.total, e.lengthComputable, ...faults].join(',');
            """), "false,2,3,true,InvalidStateError,SecurityError,InvalidAccessError")
    }

    func testRedirectUsesFetchCORSAndFiltersTheResponse() {
        host.respond = { request in
            if request.url.hasSuffix("/redirect") {
                return .success(.init(status: 302, url: request.url, headers: [("Location", "https://second.test/answer")]))
            }
            return .success(.init(status: 200, url: request.url,
                                  headers: [("Access-Control-Allow-Origin", "*"), ("X-Unexposed", "private")],
                                  body: Array("ok".utf8)))
        }
        run("""
            globalThis.x = new XMLHttpRequest();
            x.open('GET', '/redirect');
            x.send();
            """)
        runtime.runLoop(until: .idle)
        XCTAssertEqual(host.requests.map(\.url), ["https://example.test/redirect", "https://second.test/answer"])
        XCTAssertEqual(host.requests.map(\.credentials), ["same-origin", "omit"])
        XCTAssertEqual(run("[x.status, x.responseURL, x.responseText, x.getResponseHeader('X-Unexposed')].join(',')"),
                       "200,https://second.test/answer,ok,")
    }

    func testDocumentResponsesUseDetachedHostTrees() {
        context.attachDocument(FakeNode.document())
        host.respond = { request in
            let data: (String, String)
            if request.url.hasSuffix("/html") { data = ("text/html", "<main>Hello</main>") }
            else if request.url.hasSuffix("/broken") { data = ("text/xml", "<x") }
            else { data = ("application/xml", "<catalog><item/></catalog>") }
            return .success(.init(status: 200, url: request.url, headers: [("Content-Type", data.0)], body: Array(data.1.utf8)))
        }
        run("""
            globalThis.x = new XMLHttpRequest();
            globalThis.y = new XMLHttpRequest();
            globalThis.z = new XMLHttpRequest();
            y.responseType = 'document';
            x.open('GET','/xml'); x.send();
            y.open('GET','/html'); y.send();
            z.open('GET','/broken'); z.send();
            """)
        runtime.runLoop(until: .idle)
        XCTAssertEqual(run("""
            [x.responseText, x.responseXML instanceof XMLDocument, x.responseXML.documentElement.localName,
             x.responseXML.URL, x.responseXML === x.responseXML, x.responseXML.defaultView,
             y.response === y.responseXML, y.response.body.textContent, z.responseXML].join(',');
            """), "<catalog><item/></catalog>,true,catalog,https://example.test/xml,true,,true,Hello,")
    }
}

