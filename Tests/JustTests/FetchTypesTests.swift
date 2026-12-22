// FetchTypesTests — BRG-09: Headers, Blob, File, FormData, the Body mixin, Request, Response
// (Tools/just-idl/Overlay/fetchtypes.idl -> Bindings/Web.generated.swift; DOM/FetchTypes.swift, FetchBlob.swift,
// FetchBody.swift).
//
// WebKit goldens (one WKWebView capture made before the owner rule below; the probe tooling is removed and is not
// to be re-run; page base URL https://example.com/):
//   Golden/fetchtypes.webkit.txt        sync: shapes, lengths, error texts, values
//   Golden/fetchtypes.async.webkit.txt  async: body readers (each line logs through L(x))
// Owner rule (2026-12-10): web-API error TEXTS come from JeffJS / the app's polyfills, not from Safari. The goldens
// stay the reference for shapes, values and error TYPES; `jeffjsText` maps each golden text that JeffJS words
// differently to JeffJS's wording (sources named in DOM/FetchBody.swift's header).
// The rest are WPT fetch/api/{headers,request,response} and FileAPI/blob basics written as Swift tests.

import XCTest
@testable import Just

final class FetchTypesTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() { makeRuntime() }
    override func tearDown() { ctx = nil; rt?.teardown(); rt = nil }

    private func makeRuntime(scope: JustGlobalScope = .window) {
        var o = JustOptions(); o.globalScope = scope
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        ctx.baseURL = "https://example.com/"
        _ = ctx.eval(source: "var window = globalThis; var log = []; function L(x){ log.push(String(x)) }", filename: "h.js")
    }

    @discardableResult
    private func run(_ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }
    /// The sync probe protocol (Tools/just-idl/Emitter/webkit_probe/probe.swift).
    private func probe(_ body: String) -> String {
        run("(function(){ try { var r = (function(){\(body)})(); return 'OK ' + String(r) } catch (e) { return (e && e.name) + ': ' + (e && e.message) } })()")
    }
    /// The async probe protocol (Tools/brg02/aprobe.swift): the body logs through L(x); microtasks drained.
    private func aprobe(_ body: String) -> String {
        run("log = []")
        let r = run("(function(){ try { (function(){\(body)})() } catch (e) { L('sync ' + e) } })()")
        XCTAssertFalse(r.hasPrefix("THROW"), r)
        _ = ctx.drainMicrotasks()
        return run("log.join(',')")
    }
    private func golden(_ name: String) throws -> [(String, String)] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/" + name)
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
            guard let r = line.range(of: "\t=> ") else { return nil }
            return (String(line[..<r.lowerBound]), String(line[r.upperBound...]))
        }
    }

    private let jeffjsText: [(String, String)] = [
        ("Header sub-sequence must contain exactly two items", "Header pair must have exactly two items"),
        ("Request has method 'GET' and cannot have a body", "Request with GET/HEAD method cannot have body."),
        ("Request has method 'HEAD' and cannot have a body", "Request with GET/HEAD method cannot have body."),
        ("200 is not a redirection status code", "Invalid redirect status: 200"),
        ("Request input is disturbed or locked.", "Request body already used"),
    ]
    private func jeffjs(_ expected: String, body: String, async: Bool) -> String {
        var e = expected
        for (a, b) in jeffjsText { e = e.replacingOccurrences(of: a, with: b) }
        if !async && body.contains("r.clone()") { e = e.replacingOccurrences(of: "Body is disturbed or locked", with: "Response body already used") }
        if async {
            e = e.replacingOccurrences(of: "Body is disturbed or locked", with: "Body already consumed")
            if body.contains("formData()") { e = e.replacingOccurrences(of: "TypeError: Type error", with: "TypeError: Could not parse content as FormData") }
        }
        // Binding-level texts (enum / sequence conversion) are the shared WebIDL runtime's (DOM-14 / BRG-05b), not
        // this package's: WebKit's generic "Type error" is not used there.
        for (b, t) in bindingText where body.contains(b) { e = e.replacingOccurrences(of: "TypeError: Type error", with: t) }
        // Spec ("extract a body": a COPY of the bytes): a later write to the source buffer does not reach the body.
        // WebKit reads the live buffer; JeffJS copies, as the spec says.
        if async && body.contains("u[0]=66") { e = e.replacingOccurrences(of: "B", with: "A") }
        return e
    }
    private let bindingText: [(String, String)] = [
        ("mode:'bogus'", "TypeError: Member RequestInit.mode must be one of: \"navigate\", \"same-origin\", \"no-cors\", \"cors\""),
        ("new Blob({})", "TypeError: Value is not a sequence"),
        ("endings:'x'", "TypeError: Member BlobPropertyBag.endings must be one of: \"transparent\", \"native\""),
    ]

    // MARK: WebKit goldens

    func testWebKitSyncGolden() throws {
        var checked = 0
        for (body, expected) in try golden("fetchtypes.webkit.txt") {
            let want = jeffjs(expected, body: body, async: false)
            XCTAssertEqual(probe(body), want, body)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 100)
    }

    func testWebKitAsyncGolden() throws {
        var checked = 0
        for (body, expected) in try golden("fetchtypes.async.webkit.txt") {
            tearDown(); makeRuntime()
            XCTAssertEqual(aprobe(body), jeffjs(expected, body: body, async: true), body)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 30)
    }

    // MARK: Exposure

    func testExposureAndLaziness() {
        XCTAssertEqual(run("['Headers','Blob','File','FormData','Request','Response'].map(function(n){ var d = Object.getOwnPropertyDescriptor(globalThis, n); return typeof d.value + d.writable + d.enumerable + d.configurable }).join()"),
                       Array(repeating: "functiontruefalsetrue", count: 6).joined(separator: ","))
        tearDown(); makeRuntime(scope: .worker)
        XCTAssertEqual(run("typeof Headers + typeof Blob + typeof Response"), "functionfunctionfunction")
        tearDown(); makeRuntime(scope: .none)
        XCTAssertEqual(run("typeof Headers"), "undefined")
    }

    // MARK: Headers (WPT fetch/api/headers)

    func testHeadersBasics() {
        XCTAssertEqual(run("var h = new Headers({'Content-Type':'a', 'x':'1'}); h.append('X', '2'); [h.get('x'), h.has('content-type'), h.get('nope')].join('|')"), "1, 2|true|")
        XCTAssertEqual(run("var h = new Headers([['b','1'],['a','2']]); h.set('B','3'); [...h.entries()].join(';')"), "a,2;b,3")
        XCTAssertEqual(run("var h = new Headers(new Headers({a:'1'})); h.get('a')"), "1")
        XCTAssertEqual(run("var h = new Headers({a:'1'}); var o=[]; h.forEach(function(v,k,t){ o.push(k+'='+v+(t===h)) }); o.join()"), "a=1true")
        XCTAssertEqual(run("var h = new Headers(); h.append('a','\\t x \\n'); JSON.stringify(h.get('a'))"), "\"x\"")
        XCTAssertEqual(run("var it = new Headers({a:'1'}).keys(); [typeof it.next, it[Symbol.iterator]() === it, Object.prototype.toString.call(it)].join()"),
                       "function,true,[object Headers Iterator]")
        XCTAssertEqual(run("try { new Headers({'a':'x\\ry'}) } catch (e) { e.constructor.name }"), "TypeError")
        // Forbidden request headers are dropped silently from a Request's headers; Response drops Set-Cookie.
        XCTAssertEqual(run("var r = new Request('/', {headers:{'Host':'x','Proxy-A':'1','Sec-B':'2','X-HTTP-Method-Override':'TRACE','ok':'1'}}); [...r.headers].join('|')"), "ok,1")
        XCTAssertEqual(run("var r = new Response('', {headers:{'Set-Cookie':'a','Set-Cookie2':'b','c':'d'}}); [...r.headers].join('|')"), "c,d|content-type,text/plain;charset=UTF-8")
    }

    func testHeadersSubclass() {
        XCTAssertEqual(run("class H extends Headers { constructor(i){ super(i); this.k = 1 } }; var x = new H({a:'1'}); [x instanceof Headers, x.get('a'), x.k].join()"), "true,1,1")
    }

    // MARK: Blob / File (WPT FileAPI/blob)

    func testBlobBasics() {
        XCTAssertEqual(run("var b = new Blob(); [b.size, b.type, b instanceof Blob].join()"), "0,,true")
        XCTAssertEqual(run("new Blob([new ArrayBuffer(4), new Uint16Array([1,2]), new DataView(new ArrayBuffer(3))]).size"), "11")
        XCTAssertEqual(run("new Blob(['a','b']).slice(-1).size + ',' + new Blob(['abc']).slice(1, 1e20).size"), "1,2")
        XCTAssertEqual(aprobe("new Blob(['ab']).slice(0, 1, 'x/y').text().then(L)"), "a")
        XCTAssertEqual(aprobe("var b = new Blob(['abc']); b.arrayBuffer().then(function(a){ L(new Uint8Array(a).join()) })"), "97,98,99")
        XCTAssertEqual(run("class B extends Blob {}; var b = new B(['q']); [b instanceof B, b.size].join()"), "true,1")
        XCTAssertEqual(run("var f = new File([], 'n'); [f.name, f.size, f.webkitRelativePath === '', Math.abs(f.lastModified - Date.now()) < 60000].join()"), "n,0,true,true")
        XCTAssertEqual(run("var bytes = new Blob([]).stream(); [bytes instanceof ReadableStream, bytes.locked].join()"), "true,false")
    }

    // MARK: FormData

    func testFormData() {
        XCTAssertEqual(run("var f = new FormData(); f.append('a', 1); f.set('b', new Blob(['xy'])); [f.get('a'), f.get('b').name, f.get('b').size, [...f.keys()].join('')].join()"), "1,blob,2,ab")
        XCTAssertEqual(aprobe("var f = new FormData(); f.append('k','v'); f.append('f', new File(['zz'],'z.bin',{type:'a/b'})); new Request('/', {method:'POST', body:f}).formData().then(function(g){ L(g.get('k') + g.get('f').name + g.get('f').type + g.get('f').size) })"), "vz.bina/b2")
    }

    // MARK: Request (WPT fetch/api/request)

    func testRequestBasics() {
        XCTAssertEqual(run("var r = new Request('https://x.test/p', {method:'PUT', body:'b', headers:[['k','v']], cache:'no-store', redirect:'manual', credentials:'include', integrity:'sha', keepalive:true, referrerPolicy:'origin'}); [r.method, r.url, r.headers.get('k'), r.cache, r.redirect, r.credentials, r.integrity, r.keepalive, r.referrerPolicy, r.mode].join()"),
                       "PUT,https://x.test/p,v,no-store,manual,include,sha,true,origin,cors")
        XCTAssertEqual(run("var r = new Request('/a'); r.headers === r.headers"), "true")
        XCTAssertEqual(run("var a = new Request('/a', {method:'POST', body:'x'}); var b = new Request(a, {method:'PUT'}); [b.method, a.bodyUsed].join()"), "PUT,true")
        XCTAssertEqual(aprobe("var a = new Request('/a', {method:'POST', body:'x'}); var b = new Request(a); b.text().then(L)"), "x")
        XCTAssertEqual(run("var s = {}; new Request('/', {signal: s}).signal === s"), "true")
        XCTAssertEqual(run("new Request('/', {signal: null}).signal"), "null")
        XCTAssertEqual(run("var r = new Request('/', {mode:'same-origin', cache:'only-if-cached'}); r.cache"), "only-if-cached")
    }

    func testRequestNoBaseURL() {
        ctx.baseURL = nil
        XCTAssertEqual(probe("return new Request('/x')"), "TypeError: URL is not valid or contains user credentials.")
        XCTAssertEqual(probe("return new Request('https://a.test/x').url"), "OK https://a.test/x")
    }

    // MARK: Response (WPT fetch/api/response)

    func testResponseBasics() {
        XCTAssertEqual(run("var r = new Response('x', {status: 201, statusText: 'Created'}); [r.status, r.ok, r.statusText, r.type].join()"), "201,true,Created,default")
        XCTAssertEqual(aprobe("Response.json([1,{a:null}], {status: 202}).json().then(function(j){ L(JSON.stringify(j)) })"), "[1,{\"a\":null}]")
        XCTAssertEqual(aprobe("new Response(new Blob(['b'], {type: 'x/y'})).text().then(L)"), "b")
        XCTAssertEqual(run("new Response(new Blob(['b'], {type: 'x/y'})).headers.get('content-type')"), "x/y")
        XCTAssertEqual(run("class R extends Response {}; var r = new R('a'); [r instanceof R, r.status].join()"), "true,200")
        XCTAssertEqual(aprobe("var r = new Response('a'); var c = r.clone(); c.text().then(function(t){ L(t + r.bodyUsed + c.bodyUsed) })"), "afalsetrue")
        XCTAssertEqual(aprobe("new Response('{bad').json().catch(function(e){ L(e instanceof DOMException) ; L(e.name) })"), "true,SyntaxError")
    }

    // MARK: Retention

    func testNoLeaks() {
        var before = 0
        for i in 0..<4 {
            if i == 1 { before = h.pointee.liveObjects }   // after a warm-up pass (prototypes, interface objects)
            run("""
            (function(){
              var f = new FormData(); f.append('a', new File(['x'], 'y')); f.append('b', 'c');
              var r = new Request('/', {method:'POST', body: f, signal: {}}); r.headers.get('content-type'); r.clone();
              var s = new Response(new Blob(['z']), {headers: {a: '1'}}); s.headers; s.clone().text();
              for (var e of f) {}; for (var p of s.headers) {}
              f.self = f;   // a cycle through an expando
            })()
            """)
            _ = ctx.drainMicrotasks()
            _ = rt.collectGarbage()
        }
        XCTAssertEqual(h.pointee.liveObjects, before)
    }
}
