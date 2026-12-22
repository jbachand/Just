// FetchTests.swift — BRG-10b: fetch() + navigator.sendBeacon over a fake JustFetchHost (no network): scheme fetch
// (data:, blob:, about:blank), tainting / CORS / preflight cache, redirects (follow / error / manual), cookies through a
// JustMemoryCookieJar, Referer / Sec-Fetch / Origin, AbortSignal, keepalive quota, sendBeacon, teardown, cross-thread
// answers. Texts are JeffJS's (JeffJSFetchBridge) and the app's (BeaconAPI.swift).

import XCTest
@testable import Just

/// Records requests; answers through `respond` (nil = keep pending, answer later with `answer`).
final class FakeFetchHost: JustFetchHost {
    var requests: [JustFetchHTTPRequest] = []
    var cancelled: [Int] = []
    var pending: [Int: (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void] = [:]
    var respond: (JustFetchHTTPRequest) -> Result<JustFetchHTTPResponse, JustFetchFailure>? = { r in
        .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: r.url, headers: [("Content-Type", "text/plain")], body: Array("hello".utf8)))
    }
    var async = false
    func startFetch(_ request: JustFetchHTTPRequest,
                    completion: @escaping @Sendable (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void) {
        requests.append(request)
        guard let r = respond(request) else { pending[request.id] = completion; return }
        if async { DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { completion(r) } } else { completion(r) }
    }
    func cancelFetch(id: Int) { cancelled.append(id); pending.removeValue(forKey: id) }
    func header(_ r: JustFetchHTTPRequest, _ name: String) -> String? {
        r.headers.first { $0.name.lowercased() == name.lowercased() }?.value
    }
}

final class FakeBlobHost: JustBlobURLHost {
    var store: [String: JustBlobContents] = [:]
    func createObjectURL(_ blob: JustBlobContents) -> String? {
        let u = "blob:https://a.test/\(store.count + 1)"; store[u] = blob; return u
    }
    func revokeObjectURL(_ url: String) { store.removeValue(forKey: url) }
    func resolveObjectURL(_ url: String) -> JustBlobContents? { store[url] }
}

final class FetchTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var host: FakeFetchHost!
    private var errors: [String] = []

    override func setUp() { make() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil; host = nil }

    private func make(scope: JustGlobalScope = .window, base: String? = "https://a.test/page.html") {
        var o = JustOptions(); o.globalScope = scope
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        errors = []
        rt.onError = { [unowned self] e in self.errors.append(self.ctx.string(of: e) ?? "?") }
        host = FakeFetchHost()
        if scope != .none {
            ctx.fetchSettings.host = host
            ctx.baseURL = base
        }
        _ = ctx.eval(source: "var log = []; function L(x){ log.push(String(x)) }", filename: "h.js")
    }

    @discardableResult
    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }
    /// Runs `body` (which logs with L), then the loop until idle; returns the log.
    private func probe(_ body: String) -> String {
        run("log = []")
        let r = run("(function(){ try { \(body) } catch (e) { L('sync ' + e) } })()")
        XCTAssertFalse(r.hasPrefix("THROW"), r)
        ctx.drainMicrotasks()
        rt.runLoop()
        return run("log.join('|')")
    }
    private let fail = "function(e){ L(e.name + ': ' + e.message) }"

    // MARK: Surface

    func testSurface() {
        XCTAssertEqual(run("[typeof fetch, fetch.length, fetch.name, Object.getOwnPropertyNames(globalThis).indexOf('fetch') >= 0].join()"),
                       "function,1,fetch,true")
        XCTAssertEqual(run("var d = Object.getOwnPropertyDescriptor(globalThis, 'fetch'); [d.writable, d.enumerable, d.configurable].join()"),
                       "true,true,true")
        XCTAssertEqual(run("[typeof navigator.sendBeacon, navigator.sendBeacon.length, Navigator.prototype.hasOwnProperty('sendBeacon')].join()"),
                       "function,1,true")
        XCTAssertEqual(run("fetch('data:,x') instanceof Promise"), "true")
        XCTAssertEqual(probe("fetch.call({}, 'data:,x').then(null, \(fail))"), "TypeError: Can only call Window.fetch on instances of Window")
        XCTAssertEqual(probe("fetch().then(null, \(fail))"), "TypeError: Not enough arguments")
    }

    func testWorkerAndNoneScopes() {
        tearDown(); make(scope: .worker)
        XCTAssertEqual(run("typeof fetch"), "function")
        XCTAssertEqual(probe("fetch('data:,w').then(function(r){ return r.text() }).then(L)"), "w")
        tearDown(); make(scope: .none)
        XCTAssertEqual(run("typeof fetch"), "undefined")
    }

    // MARK: Basic

    func testBasicGet() {
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: r.url,
            headers: [("Content-Type", "text/plain"), ("X-Thing", "1"), ("Set-Cookie", "a=b")], body: Array("hello".utf8))) }
        let out = probe("""
            fetch('data.txt').then(function(r){ L([r.status, r.ok, r.statusText, r.type, r.url, r.redirected, r.body instanceof ReadableStream,
              r.headers.get('x-thing'), r.headers.get('set-cookie')].join()); return r.text() }).then(L, \(fail))
            """)
        XCTAssertEqual(out, "200,true,OK,basic,https://a.test/data.txt,false,true,1,|hello")
        XCTAssertEqual(host.requests.count, 1)
        let req = host.requests[0]
        XCTAssertEqual(req.method, "GET"); XCTAssertEqual(req.mode, "cors"); XCTAssertEqual(req.credentials, "same-origin")
        XCTAssertEqual(host.header(req, "accept"), "*/*")
        XCTAssertNil(host.header(req, "origin"))
        XCTAssertEqual(host.header(req, "referer"), "https://a.test/page.html")
        XCTAssertEqual(host.header(req, "sec-fetch-site"), "same-origin")
        XCTAssertEqual(host.header(req, "sec-fetch-mode"), "cors")
        XCTAssertEqual(host.header(req, "sec-fetch-dest"), "empty")
    }

    func testPostBodyAndRequestInput() {
        let out = probe("""
            fetch(new Request('/api', {method: 'POST', body: 'x=1', headers: {'Content-Type': 'application/x-www-form-urlencoded'}}),
                  {headers: {'X-A': 'b'}}).then(function(r){ L(r.status) }, \(fail))
            """)
        XCTAssertEqual(out, "200")
        let req = host.requests[0]
        XCTAssertEqual(req.url, "https://a.test/api"); XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.body.map { String(decoding: $0, as: UTF8.self) }, "x=1")
        XCTAssertEqual(host.header(req, "x-a"), "b")
        XCTAssertEqual(host.header(req, "origin"), "https://a.test")
        XCTAssertEqual(probe("fetch('/x', {method: 'GET', body: 'no'}).then(null, \(fail))"),
                       "TypeError: Request with GET/HEAD method cannot have body.")
        XCTAssertEqual(probe("var r = new Request('/y', {method: 'POST', body: 'b'}); fetch(r); L(r.bodyUsed)"), "true")
    }

    func testNetworkErrorAndNoHost() {
        host.respond = { _ in .failure(JustFetchFailure(message: "The Internet connection appears to be offline.")) }
        XCTAssertEqual(probe("fetch('/x').then(null, \(fail))"), "TypeError: The Internet connection appears to be offline.")
        ctx.fetchSettings.host = nil
        XCTAssertEqual(probe("fetch('/x').then(null, \(fail))"), "TypeError: Failed to fetch")
        XCTAssertEqual(probe("fetch('ftp://a.test/x').then(null, \(fail))"), "TypeError: Failed to fetch")
    }

    // MARK: Scheme fetch

    func testDataURLs() {
        XCTAssertEqual(probe("fetch('data:,Hello%20World').then(function(r){ L(r.headers.get('content-type')); L(r.type); return r.text() }).then(L)"),
                       "text/plain;charset=US-ASCII|basic|Hello World")
        XCTAssertEqual(probe("fetch('data:text/html;base64,PGI+aGk8L2I+').then(function(r){ L(r.headers.get('content-type')); return r.text() }).then(L)"),
                       "text/html|<b>hi</b>")
        XCTAssertEqual(probe("fetch('data:;charset=utf-8;base64 ,QQ').then(function(r){ L(r.headers.get('content-type')); return r.text() }).then(L)"),
                       "text/plain;charset=utf-8|A")
        XCTAssertEqual(probe("fetch('data:;base64,%%%').then(null, \(fail))"), "TypeError: Failed to fetch")
        XCTAssertEqual(probe("fetch('data:nocomma').then(null, \(fail))"), "TypeError: Failed to fetch")
        XCTAssertEqual(probe("fetch('data:,x', {mode: 'same-origin'}).then(function(r){ L(r.status) })"), "200")
        XCTAssertTrue(host.requests.isEmpty)
    }

    func testAboutBlankAndBlob() {
        // about:blank has an opaque origin: a cors-mode fetch from an https page is a network error (Fetch main fetch).
        XCTAssertEqual(probe("fetch('about:blank').then(null, \(fail))"), "TypeError: Failed to fetch")
        ctx.fetchSettings.enforceCORS = false
        XCTAssertEqual(probe("fetch('about:blank').then(function(r){ L(r.status + ' ' + r.headers.get('content-type')); return r.text() }).then(function(t){ L(t.length) })"),
                       "200 text/html;charset=utf-8|0")
        XCTAssertEqual(probe("fetch('about:srcdoc').then(null, \(fail))"), "TypeError: Failed to fetch")
        let b = FakeBlobHost()
        ctx.blobURLHost = b
        XCTAssertEqual(probe("""
            var u = URL.createObjectURL(new Blob(['abc'], {type: 'text/x'}));
            fetch(u).then(function(r){ L(r.headers.get('content-type') + ' ' + r.headers.get('content-length')); return r.text() }).then(L);
            """), "text/x 3|abc")
        XCTAssertEqual(probe("fetch('blob:https://a.test/none').then(null, \(fail))"), "TypeError: Failed to fetch")
    }

    // MARK: CORS

    func testCORSCheckAndFiltering() {
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: r.url,
            headers: [("Content-Type", "text/plain")], body: [])) }
        XCTAssertEqual(probe("fetch('https://b.test/x').then(null, \(fail))"),
                       "TypeError: Failed to fetch: CORS check failed for https://b.test/x — Access-Control-Allow-Origin: <missing> does not allow origin https://a.test")
        XCTAssertEqual(host.header(host.requests[0], "origin"), "https://a.test")
        XCTAssertEqual(host.header(host.requests[0], "sec-fetch-site"), "cross-site")
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: r.url,
            headers: [("Access-Control-Allow-Origin", "*"), ("Content-Type", "text/plain"), ("X-Hidden", "1"),
                      ("X-Shown", "2"), ("Access-Control-Expose-Headers", "X-Shown")], body: Array("ok".utf8))) }
        XCTAssertEqual(probe("""
            fetch('https://b.test/x').then(function(r){ var k = []; r.headers.forEach(function(v, n){ k.push(n) });
              L(r.type + ' ' + k.join(',')); return r.text() }).then(L, \(fail))
            """), "cors content-type,x-shown|ok")
        // credentials include needs the exact origin + Allow-Credentials.
        XCTAssertEqual(probe("fetch('https://b.test/x', {credentials: 'include'}).then(null, \(fail))"),
                       "TypeError: Failed to fetch: CORS check failed for https://b.test/x — Access-Control-Allow-Origin: * does not allow origin https://a.test")
        XCTAssertEqual(probe("fetch('https://b.test/x', {mode: 'same-origin'}).then(null, \(fail))"),
                       "TypeError: Failed to fetch: request mode is 'same-origin' but the URL is cross-origin")
        ctx.fetchSettings.enforceCORS = false
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, url: r.url)) }
        XCTAssertEqual(probe("fetch('https://b.test/x').then(function(r){ L(r.type) }, \(fail))"), "basic")
    }

    func testNoCorsIsOpaque() {
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: r.url, headers: [("X", "1")], body: [1, 2])) }
        XCTAssertEqual(probe("""
            fetch('https://b.test/img', {mode: 'no-cors'}).then(function(r){ L([r.type, r.status, r.ok, r.statusText, r.url, r.headers.has('x')].join());
              return r.arrayBuffer() }).then(function(b){ L(b.byteLength) })
            """), "opaque,0,false,,,false|0")
        XCTAssertNil(host.header(host.requests[0], "origin"))
        XCTAssertEqual(host.header(host.requests[0], "sec-fetch-mode"), "no-cors")
        XCTAssertEqual(probe("fetch('https://b.test/img', {mode: 'no-cors', redirect: 'error'}).then(null, \(fail))"), "TypeError: Failed to fetch")
    }

    func testPreflightAndCache() {
        host.respond = { r in
            if r.isPreflight {
                return .success(JustFetchHTTPResponse(status: 204, url: r.url, headers: [
                    ("Access-Control-Allow-Origin", "https://a.test"), ("Access-Control-Allow-Methods", "PUT"),
                    ("Access-Control-Allow-Headers", "x-token"), ("Access-Control-Max-Age", "60")]))
            }
            return .success(JustFetchHTTPResponse(status: 200, url: r.url, headers: [("Access-Control-Allow-Origin", "https://a.test")]))
        }
        let call = "fetch('https://b.test/r', {method: 'PUT', headers: {'X-Token': 't'}}).then(function(r){ L(r.status + r.type) }, \(fail))"
        XCTAssertEqual(probe(call), "200cors")
        XCTAssertEqual(host.requests.map { $0.method }, ["OPTIONS", "PUT"])
        let pf = host.requests[0]
        XCTAssertEqual(host.header(pf, "access-control-request-method"), "PUT")
        XCTAssertEqual(host.header(pf, "access-control-request-headers"), "x-token")
        XCTAssertEqual(host.header(pf, "origin"), "https://a.test")
        XCTAssertEqual(pf.credentials, "omit"); XCTAssertNil(host.header(pf, "x-token"))
        XCTAssertEqual(probe(call), "200cors")
        XCTAssertEqual(host.requests.map { $0.method }, ["OPTIONS", "PUT", "PUT"], "the preflight cache answers the second one")
        XCTAssertEqual(probe("fetch('https://b.test/r', {method: 'DELETE'}).then(null, \(fail))"),
                       "TypeError: Failed to fetch: method DELETE is not allowed by Access-Control-Allow-Methods")
        host.respond = { r in .success(JustFetchHTTPResponse(status: 500, url: r.url)) }
        XCTAssertEqual(probe("fetch('https://c.test/r', {method: 'PATCH'}).then(null, \(fail))"),
                       "TypeError: Failed to fetch: preflight returned HTTP 500")
    }

    // MARK: Redirects

    private func redirecting(_ status: Int, to: String, final: [(String, String)] = []) {
        host.respond = { r in
            if r.url.hasSuffix("/start") {
                return .success(JustFetchHTTPResponse(status: status, url: r.url, headers: [("Location", to)]))
            }
            return .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: r.url, headers: final, body: Array(r.method.utf8)))
        }
    }

    func testRedirectFollow() {
        redirecting(302, to: "/end")
        XCTAssertEqual(probe("fetch('/start').then(function(r){ L([r.status, r.redirected, r.url].join()); return r.text() }).then(L, \(fail))"),
                       "200,true,https://a.test/end|GET")
        redirecting(303, to: "https://a.test/end")
        XCTAssertEqual(probe("fetch('/start', {method: 'POST', body: 'x', headers: {'Content-Type': 'text/plain'}}).then(function(r){ return r.text() }).then(L, \(fail))"), "GET")
        let last = host.requests.last!
        XCTAssertNil(last.body); XCTAssertNil(host.header(last, "content-type"))
        XCTAssertEqual(host.header(last, "sec-fetch-site"), "same-origin")
        redirecting(307, to: "/end")
        XCTAssertEqual(probe("fetch('/start', {method: 'POST', body: 'x'}).then(function(r){ return r.text() }).then(L, \(fail))"), "POST")
        XCTAssertEqual(host.requests.last!.body.map { String(decoding: $0, as: UTF8.self) }, "x")
    }

    func testRedirectModes() {
        redirecting(301, to: "/end")
        XCTAssertEqual(probe("fetch('/start', {redirect: 'error'}).then(null, \(fail))"),
                       "TypeError: Failed to fetch: redirect was not followed (redirect: \"error\")")
        XCTAssertEqual(probe("fetch('/start', {redirect: 'manual'}).then(function(r){ L([r.type, r.status, r.url, r.headers.has('location')].join()) }, \(fail))"),
                       "opaqueredirect,0,https://a.test/start,false")
        redirecting(302, to: "https://b.test/end")
        XCTAssertEqual(probe("fetch('/start').then(null, \(fail))"),
                       "TypeError: Failed to fetch: CORS check failed for https://b.test/end — Access-Control-Allow-Origin: <missing> does not allow origin null")
        XCTAssertEqual(host.header(host.requests.last!, "origin"), "null", "a cross-origin hop taints the origin")
        redirecting(302, to: "ftp://a.test/x")
        XCTAssertEqual(probe("fetch('/start').then(null, \(fail))"), "TypeError: Failed to fetch: redirect to a non-HTTP(S) URL")
        host.respond = { r in .success(JustFetchHTTPResponse(status: 302, url: r.url, headers: [("Location", r.url + "x")])) }
        XCTAssertEqual(probe("fetch('/start').then(null, \(fail))"), "TypeError: Failed to fetch: too many redirects")
        XCTAssertEqual(host.requests.count, 26)
    }

    // MARK: Cookies

    func testCookieJar() {
        let jar = JustMemoryCookieJar()
        ctx.fetchSettings.cookieJar = jar
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, url: r.url, headers: [("Set-Cookie", "sid=42; Path=/")])) }
        XCTAssertEqual(probe("fetch('/login').then(function(r){ L(r.headers.get('set-cookie')) })"), "null")
        XCTAssertTrue(host.requests[0].engineHandlesCookies)
        XCTAssertNil(host.header(host.requests[0], "cookie"))
        XCTAssertEqual(probe("fetch('/next').then(function(r){ L(r.status) })"), "200")
        XCTAssertEqual(host.header(host.requests[1], "cookie"), "sid=42")
        XCTAssertEqual(probe("fetch('/next', {credentials: 'omit'}).then(function(r){ L(r.status) })"), "200")
        XCTAssertNil(host.header(host.requests[2], "cookie"))
        // Cross-origin: only with credentials include.
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, url: r.url, headers: [
            ("Access-Control-Allow-Origin", "https://a.test"), ("Access-Control-Allow-Credentials", "true"), ("Set-Cookie", "t=1")])) }
        XCTAssertEqual(probe("fetch('https://b.test/c').then(function(r){ L(r.type) })"), "cors")
        XCTAssertEqual(jar.cookieHeader(for: URL(string: "https://b.test/")!, sameSite: true), nil)
        XCTAssertEqual(probe("fetch('https://b.test/c', {credentials: 'include'}).then(function(r){ L(r.type) })"), "cors")
        XCTAssertEqual(jar.cookieHeader(for: URL(string: "https://b.test/")!, sameSite: true), "t=1")
    }

    // MARK: Abort

    func testAbort() {
        XCTAssertEqual(probe("var c = new AbortController(); c.abort(); fetch('/x', {signal: c.signal}).then(null, function(e){ L(e.name + ' ' + e.message) })"),
                       "AbortError signal is aborted without reason")
        XCTAssertTrue(host.requests.isEmpty)
        XCTAssertEqual(probe("var c = new AbortController(); c.abort('why'); fetch(new Request('/x', {signal: c.signal})).then(null, L)"), "why")
        host.respond = { _ in nil }
        run("log = []; var c2 = new AbortController(); fetch('/slow', {signal: c2.signal}).then(L, function(e){ L(e.name) })")
        ctx.drainMicrotasks()
        XCTAssertEqual(host.requests.count, 1)
        run("c2.abort()")
        ctx.drainMicrotasks()
        rt.runLoop()
        XCTAssertEqual(run("log.join('|')"), "AbortError")
        XCTAssertEqual(host.cancelled, [host.requests[0].id])
        // Abort after the response: nothing happens.
        host.respond = { r in .success(JustFetchHTTPResponse(status: 200, url: r.url)) }
        XCTAssertEqual(probe("var c3 = new AbortController(); fetch('/x', {signal: c3.signal}).then(function(r){ c3.abort(); L(r.status) }, L)"), "200")
    }

    // MARK: keepalive + sendBeacon

    func testKeepaliveAndBeacon() {
        XCTAssertEqual(probe("fetch('/k', {method: 'POST', keepalive: true, body: new Uint8Array(70000)}).then(null, \(fail))"),
                       "TypeError: Failed to fetch: keepalive request bodies in flight exceed 65536 bytes")
        XCTAssertTrue(host.requests.isEmpty)
        XCTAssertEqual(probe("fetch('/k', {method: 'POST', keepalive: true, body: 'abc'}).then(function(r){ L(r.status) })"), "200")
        XCTAssertTrue(host.requests[0].keepalive)

        host.respond = { _ in nil }
        XCTAssertEqual(run("navigator.sendBeacon('/b', 'payload')"), "true")
        let b = host.requests.last!
        XCTAssertEqual(b.method, "POST"); XCTAssertEqual(b.credentials, "include"); XCTAssertTrue(b.keepalive)
        XCTAssertEqual(b.mode, "no-cors"); XCTAssertEqual(host.header(b, "content-type"), "text/plain;charset=UTF-8")
        XCTAssertEqual(run("navigator.sendBeacon('/b', new Blob(['{}'], {type: 'application/json'}))"), "true")
        XCTAssertEqual(host.requests.last!.mode, "cors")
        XCTAssertEqual(run("navigator.sendBeacon('/b', new Uint8Array(65536))"), "false", "quota shared with the beacons in flight")
        XCTAssertEqual(run("navigator.sendBeacon('/b')"), "true")
        XCTAssertNil(host.requests.last!.body)
        XCTAssertEqual(run("navigator.sendBeacon('ftp://x/')"), "THROW TypeError: Beacons can only be sent over HTTP(S)")
        XCTAssertEqual(run("navigator.sendBeacon('http://[')"), "THROW TypeError: This URL is invalid")
        XCTAssertEqual(run("navigator.sendBeacon()"), "THROW TypeError: Not enough arguments")
        // Answer the pending beacons: the quota frees.
        for (_, c) in host.pending { c(.success(JustFetchHTTPResponse(status: 204, url: "https://a.test/b"))) }
        host.pending = [:]
        rt.runLoop()
        XCTAssertEqual(run("navigator.sendBeacon('/b', new Uint8Array(65536))"), "true")
    }

    // MARK: Threads, teardown

    func testAnswersFromAnotherThread() {
        host.async = true
        XCTAssertEqual(probe("Promise.all([fetch('/1'), fetch('/2'), fetch('/3')]).then(function(rs){ return Promise.all(rs.map(function(r){ return r.text() })) }).then(function(t){ L(t.join()) })"),
                       "hello,hello,hello")
    }

    func testTeardownWithPendingFetch() {
        host.respond = { _ in nil }
        run("fetch('/never').then(L, L); fetch('/k', {method: 'POST', keepalive: true, body: 'x'})")
        let reqs = host.requests
        XCTAssertEqual(reqs.count, 2)
        let completions = host.pending
        rt.teardown(); rt = nil; ctx = nil
        XCTAssertEqual(host.cancelled, [reqs[0].id], "keepalive survives the teardown")
        for (_, c) in completions { c(.success(JustFetchHTTPResponse(status: 200, url: "x"))) }   // refused, no crash
    }

    func testNoLeaks() {
        let before = justPayloadLive
        for _ in 0..<3 {
            _ = probe("fetch('/x').then(function(r){ return r.text() }).then(L); fetch('data:,y').then(function(r){ return r.blob() }).then(function(b){ L(b.size) })")
        }
        run("log = []")
        _ = rt.collectGarbage()
        XCTAssertLessThanOrEqual(justPayloadLive, before + 2)
    }
}
