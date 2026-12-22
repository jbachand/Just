// RequestHeadersTests.swift (Just, BRG-10a)
// Referer (Referrer Policy), Fetch Metadata (`Sec-Fetch-*`) and the pure CORS /
// preflight / redirect rules. Ported from JeffJSTests/RequestHeadersTests (the
// pure half; the fetch()/XHR end-to-end half belongs to BRG-10b FetchBridgeTests)
// plus new CORS logic tests.
import XCTest
@testable import Just

final class RequestHeadersTests: XCTestCase {

    private func u(_ s: String) -> JustNetURL { JustNetURL(s)! }

    private func referer(_ source: String, _ target: String, _ policy: JustReferrerPolicy) -> String? {
        JustRequestHeaders.referrerValue(source: u(source), target: u(target), policy: policy)
    }

    // MARK: Referrer Policy §8.3 — every policy × same-origin / cross-origin / downgrade

    func testEveryPolicyAgainstSameOriginCrossOriginAndDowngrade() {
        let page = "https://www.example.com/a/b.html?q=1"
        let same = "https://www.example.com/api"
        let cross = "https://cdn.other.net/x.js"
        let down = "http://www.example.com/insecure"
        let full = page
        let origin = "https://www.example.com/"
        // policy: (same-origin, cross-origin https, https→http)
        let table: [(JustReferrerPolicy, String?, String?, String?)] = [
            (.empty,                        full, origin, nil),
            (.strictOriginWhenCrossOrigin,  full, origin, nil),
            (.noReferrer,                   nil,  nil,    nil),
            (.noReferrerWhenDowngrade,      full, full,   nil),
            (.sameOrigin,                   full, nil,    nil),
            (.origin,                       origin, origin, origin),
            (.strictOrigin,                 origin, origin, nil),
            (.originWhenCrossOrigin,        full, origin, origin),
            (.unsafeURL,                    full, full,   full),
        ]
        for (policy, s, c, d) in table {
            XCTAssertEqual(referer(page, same, policy), s, "\(policy.rawValue) same-origin")
            XCTAssertEqual(referer(page, cross, policy), c, "\(policy.rawValue) cross-origin")
            XCTAssertEqual(referer(page, down, policy), d, "\(policy.rawValue) downgrade")
        }
    }

    func testHTTPPageToHTTPSIsNotADowngrade() {
        XCTAssertEqual(referer("http://example.com/p", "https://example.com/p", .empty), "http://example.com/")
        XCTAssertEqual(referer("http://example.com/p", "http://other.org/", .strictOrigin), "http://example.com/")
        XCTAssertEqual(referer("http://example.com/p", "http://example.com/q", .empty), "http://example.com/p")
    }

    func testReferrerIsStrippedOfCredentialsFragmentAndDefaultPort() {
        let src = "https://user:pw@Example.com:443/path/p.html?x=1#section"
        XCTAssertEqual(referer(src, "https://example.com/y", .unsafeURL), "https://example.com/path/p.html?x=1")
        XCTAssertEqual(referer(src, "https://example.org/y", .empty), "https://example.com/")
        XCTAssertEqual(referer("https://example.com:8443/p", "https://example.org/", .empty), "https://example.com:8443/")
        XCTAssertEqual(referer("https://example.com", "https://example.com/y", .unsafeURL), "https://example.com/")
    }

    func testNonHTTPReferrerSourcesSendNothing() {
        XCTAssertNil(referer("file:///tmp/fixture/index.html", "https://example.com/", .unsafeURL))
        XCTAssertNil(referer("about:blank", "https://example.com/", .unsafeURL))
        XCTAssertNil(referer("data:text/html,hi", "https://example.com/", .unsafeURL))
    }

    func testLongReferrerIsCutToItsOrigin() {
        let long = "https://example.com/p?" + String(repeating: "a", count: 5000)
        XCTAssertEqual(referer(long, "https://example.com/q", .unsafeURL), "https://example.com/")
    }

    // MARK: Policy parsing

    func testPolicyParsing() {
        XCTAssertEqual(JustReferrerPolicy(token: "No-Referrer"), .noReferrer)
        XCTAssertNil(JustReferrerPolicy(token: "bogus"))
        XCTAssertEqual(JustReferrerPolicy.fromHeader("unsafe-url, bogus, origin"), .origin)
        XCTAssertEqual(JustReferrerPolicy.fromHeader("same-origin, bogus"), .sameOrigin)
        XCTAssertNil(JustReferrerPolicy.fromHeader("bogus"))
        XCTAssertEqual(JustReferrerPolicy.fromMetaContent("NEVER"), .noReferrer)
        XCTAssertEqual(JustReferrerPolicy.fromMetaContent("always"), .unsafeURL)
        XCTAssertEqual(JustReferrerPolicy.fromMetaContent("default"), .strictOriginWhenCrossOrigin)
        XCTAssertEqual(JustReferrerPolicy.fromMetaContent("origin-when-crossorigin"), .originWhenCrossOrigin)
        XCTAssertEqual(JustReferrerPolicy.fromMetaContent(" Origin "), .origin)
        XCTAssertNil(JustReferrerPolicy.fromMetaContent(""))
        XCTAssertNil(JustReferrerPolicy.fromMetaContent("nope"))
        XCTAssertEqual(JustReferrerPolicy.effective(request: .empty, document: .empty), .strictOriginWhenCrossOrigin)
        XCTAssertEqual(JustReferrerPolicy.effective(request: .empty, document: .origin), .origin)
        XCTAssertEqual(JustReferrerPolicy.effective(request: .unsafeURL, document: .origin), .unsafeURL)
    }

    func testFetchInitReferrer() {
        let client = u("https://a.example/page")
        XCTAssertEqual(JustRequestReferrer.fromInit(nil, baseURL: client, clientURL: client), .client)
        XCTAssertEqual(JustRequestReferrer.fromInit("", baseURL: client, clientURL: client), .noReferrer)
        XCTAssertEqual(JustRequestReferrer.fromInit("about:client", baseURL: client, clientURL: client), .client)
        XCTAssertEqual(JustRequestReferrer.fromInit("/other?x", baseURL: client, clientURL: client),
                       .url(u("https://a.example/other?x")))
        // A cross-origin referrer URL falls back to the client (Fetch, Request constructor).
        XCTAssertEqual(JustRequestReferrer.fromInit("https://evil.example/", baseURL: client, clientURL: client), .client)
    }

    // MARK: Sites

    func testRegistrableDomain() {
        typealias H = JustRequestHeaders
        XCTAssertEqual(H.registrableDomain("www.apple.com"), "apple.com")
        XCTAssertEqual(H.registrableDomain("images.apple.com"), "apple.com")
        XCTAssertEqual(H.registrableDomain("apple.com"), "apple.com")
        XCTAssertEqual(H.registrableDomain("www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertNil(H.registrableDomain("co.uk"))
        XCTAssertEqual(H.registrableDomain("user.github.io"), "user.github.io")
        XCTAssertNil(H.registrableDomain("127.0.0.1"))
        XCTAssertNil(H.registrableDomain("localhost"))
        XCTAssertNil(H.registrableDomain("::1"))
    }

    func testSecFetchSiteClassification() {
        typealias H = JustRequestHeaders
        let doc = u("https://www.apple.com/iphone/")
        XCTAssertEqual(H.fetchSite(initiator: doc, urls: [u("https://www.apple.com/x.js")]), "same-origin")
        XCTAssertEqual(H.fetchSite(initiator: doc, urls: [u("https://images.apple.com/a.png")]), "same-site")
        XCTAssertEqual(H.fetchSite(initiator: doc, urls: [u("https://www.apple.com:8443/a")]), "same-site")
        XCTAssertEqual(H.fetchSite(initiator: doc, urls: [u("https://cdn.example.net/a")]), "cross-site")
        XCTAssertEqual(H.fetchSite(initiator: doc, urls: [u("https://a.github.io/")]), "cross-site")
        XCTAssertEqual(H.fetchSite(initiator: u("https://a.github.io/"), urls: [u("https://b.github.io/")]), "cross-site")
        XCTAssertEqual(H.fetchSite(initiator: u("https://www.bbc.co.uk/"), urls: [u("https://static.bbc.co.uk/")]), "same-site")
        XCTAssertEqual(H.fetchSite(initiator: u("https://bbc.co.uk/"), urls: [u("https://itv.co.uk/")]), "cross-site")
        // Schemeful: http and https of one host are not the same site.
        XCTAssertEqual(H.fetchSite(initiator: u("http://www.apple.com/"), urls: [u("https://www.apple.com/")]), "cross-site")
        // A file: document has an opaque origin.
        XCTAssertEqual(H.fetchSite(initiator: u("file:///tmp/index.html"), urls: [u("https://www.apple.com/")]), "cross-site")
        // Redirect chain: the worst hop wins.
        XCTAssertEqual(H.fetchSite(initiator: doc, urls: [u("https://cdn.example.net/r"), u("https://www.apple.com/final")]), "cross-site")
        XCTAssertEqual(H.fetchSite(initiator: doc, urls: [u("https://images.apple.com/r"), u("https://www.apple.com/final")]), "same-site")
    }

    func testPotentiallyTrustworthy() {
        typealias H = JustRequestHeaders
        XCTAssertTrue(H.isPotentiallyTrustworthy(u("https://example.com/")))
        XCTAssertTrue(H.isPotentiallyTrustworthy(u("wss://example.com/")))
        XCTAssertTrue(H.isPotentiallyTrustworthy(u("http://localhost:8000/")))
        XCTAssertTrue(H.isPotentiallyTrustworthy(u("http://app.localhost/")))
        XCTAssertTrue(H.isPotentiallyTrustworthy(u("http://127.0.0.1:9/")))
        XCTAssertTrue(H.isPotentiallyTrustworthy(u("http://127.1.2.3/")))
        XCTAssertTrue(H.isPotentiallyTrustworthy(u("http://[::1]:80/")))
        XCTAssertFalse(H.isPotentiallyTrustworthy(u("http://example.com/")))
        XCTAssertFalse(H.isPotentiallyTrustworthy(u("http://192.168.1.2/")))
        XCTAssertFalse(H.isPotentiallyTrustworthy(u("ws://example.com/")))
    }

    // MARK: Header sets (Dest / Mode / Site / User)

    func testDestinationAndModeMapping() {
        let doc = u("https://www.apple.com/")
        let cases: [(String, String, String)] = [
            ("no-cors", "script", "script"), ("no-cors", "style", "style"), ("no-cors", "image", "image"),
            ("cors", "font", "font"), ("cors", "", "empty"), ("cors", "script", "script"),
        ]
        for (mode, dest, sentDest) in cases {
            let h = JustRequestHeaders.headers(documentURL: doc, target: u("https://www.apple.com/r"),
                                                 mode: mode, destination: dest)
            XCTAssertEqual(h["Sec-Fetch-Mode"], mode)
            XCTAssertEqual(h["Sec-Fetch-Dest"], sentDest)
            XCTAssertEqual(h["Sec-Fetch-Site"], "same-origin")
            XCTAssertEqual(h["Referer"], "https://www.apple.com/")
            XCTAssertNil(h["Sec-Fetch-User"])
        }
    }

    func testNavigationHeaders() {
        let h = JustRequestHeaders.headers(documentURL: nil, target: u("https://www.apple.com/"),
                                             mode: "navigate", destination: "document",
                                             userNavigation: true, sendUserHeader: true)
        XCTAssertEqual(h, ["Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "navigate",
                           "Sec-Fetch-Dest": "document", "Sec-Fetch-User": "?1"])
        let noUser = JustRequestHeaders.headers(documentURL: u("https://a.example/"), target: u("https://www.apple.com/"),
                                                  mode: "navigate", destination: "document", userNavigation: true)
        XCTAssertNil(noUser["Sec-Fetch-User"])
        XCTAssertNil(noUser["Referer"], "a user navigation has no referrer")
        XCTAssertEqual(noUser["Sec-Fetch-Site"], "none")
    }

    func testHTTPTargetGetsNoFetchMetadata() {
        let h = JustRequestHeaders.headers(documentURL: u("http://example.com/p"), target: u("http://example.com/api"),
                                             mode: "cors", destination: "")
        XCTAssertNil(h["Sec-Fetch-Site"])
        XCTAssertNil(h["Sec-Fetch-Mode"])
        XCTAssertNil(h["Sec-Fetch-Dest"])
        XCTAssertEqual(h["Referer"], "http://example.com/p")
        // https page → http subresource: neither Referer (downgrade) nor Sec-Fetch-*.
        XCTAssertEqual(JustRequestHeaders.headers(documentURL: u("https://example.com/p"),
                                                    target: u("http://img.example.com/a.png"),
                                                    mode: "no-cors", destination: "image"), [:])
    }

    func testWebKitTrimsCrossSiteReferrerToOrigin() {
        let doc = u("https://www.example.com/a/page?x=1")
        func ref(_ target: String, trim: Bool = true) -> String? {
            JustRequestHeaders.headers(documentURL: doc, target: u(target), mode: "cors", destination: "",
                                         policy: .unsafeURL, trimCrossSiteReferrer: trim)["Referer"]
        }
        XCTAssertEqual(ref("https://cdn.other.net/x"), "https://www.example.com/")
        XCTAssertEqual(ref("https://cdn.other.net/x", trim: false), "https://www.example.com/a/page?x=1")
        // Same site (another subdomain) keeps what the policy allows.
        XCTAssertEqual(ref("https://img.example.com/x"), "https://www.example.com/a/page?x=1")
    }

    func testApplyReplacesPageSetForbiddenHeaders() {
        var r: [(name: String, value: String)] = [
            ("Referer", "https://spoof.example/"), ("sec-fetch-site", "same-origin"), ("X-Custom", "keep")]
        JustRequestHeaders.apply(to: &r, documentURL: u("https://www.example.com/page?x"),
                                 target: u("https://cdn.other.net/x"), mode: "cors", destination: "")
        func v(_ n: String) -> String? { r.first { $0.name.lowercased() == n.lowercased() }?.value }
        XCTAssertEqual(v("Referer"), "https://www.example.com/")
        XCTAssertEqual(v("Sec-Fetch-Site"), "cross-site")
        XCTAssertEqual(v("X-Custom"), "keep")
        XCTAssertEqual(r.filter { $0.name.lowercased() == "referer" }.count, 1)
    }

    // MARK: URL record

    func testURLParseAndResolve() {
        let b = u("https://User:pw@Example.com:443/a/b/c.html?q=1#f")
        XCTAssertEqual(b.host, "example.com"); XCTAssertNil(b.port)
        XCTAssertEqual(b.username, "User"); XCTAssertEqual(b.path, "/a/b/c.html")
        XCTAssertEqual(b.query, "q=1"); XCTAssertEqual(b.fragment, "f")
        XCTAssertEqual(b.resolving("../d?x")?.string, "https://User:pw@example.com/a/d?x")
        XCTAssertEqual(b.resolving("/z")?.string, "https://User:pw@example.com/z")
        XCTAssertEqual(b.resolving("//other.org/p")?.string, "https://other.org/p")
        XCTAssertEqual(b.resolving("http://h:8080/")?.port, 8080)
        XCTAssertEqual(b.resolving("?n=2")?.string, "https://User:pw@example.com/a/b/c.html?n=2")
        XCTAssertEqual(u("http://[::1]:8000/x").host, "::1")
        XCTAssertEqual(JustRequestHeaders.serializedOrigin(u("http://[::1]:8000/x")), "http://[::1]:8000")
        XCTAssertNil(JustNetURL("/relative"))
        XCTAssertEqual(JustRequestHeaders.serializedOrigin(u("blob:https://a.example/uuid")), "https://a.example")
    }
}


final class CORSTests: XCTestCase {
    private func u(_ s: String) -> JustNetURL { JustNetURL(s)! }
    private typealias C = JustCORS

    func testNeedsPreflight() {
        XCTAssertFalse(C.needsPreflight(method: "get", headers: [("Accept", "*/*")]))
        XCTAssertFalse(C.needsPreflight(method: "POST", headers: [("Content-Type", "text/plain; charset=utf-8")]))
        XCTAssertTrue(C.needsPreflight(method: "POST", headers: [("Content-Type", "application/json")]))
        XCTAssertTrue(C.needsPreflight(method: "PUT", headers: []))
        XCTAssertTrue(C.needsPreflight(method: "GET", headers: [("X-Token", "1")]))
    }

    func testAllowOrigin() {
        XCTAssertTrue(C.allowOriginOK(["access-control-allow-origin": "*"], origin: "https://a", credentials: false))
        XCTAssertFalse(C.allowOriginOK(["access-control-allow-origin": "*"], origin: "https://a", credentials: true))
        XCTAssertFalse(C.allowOriginOK(["access-control-allow-origin": "https://a"], origin: "https://a", credentials: true))
        XCTAssertTrue(C.allowOriginOK(["access-control-allow-origin": " https://a ", "access-control-allow-credentials": "True"],
                                      origin: "https://a", credentials: true))
        XCTAssertFalse(C.allowOriginOK([:], origin: "https://a", credentials: false))
        XCTAssertFalse(C.allowOriginOK(["access-control-allow-origin": "https://b"], origin: "https://a", credentials: false))
    }

    func testResponseHeaderFiltering() {
        let h = ["content-type": "t", "x-secret": "s", "x-pub": "p", "access-control-expose-headers": "X-Pub"]
        XCTAssertEqual(C.filterResponseHeaders(h, credentials: false).keys.sorted(),
                       ["content-type", "x-pub"])
        let star = ["x-a": "1", "access-control-expose-headers": "*"]
        XCTAssertEqual(C.filterResponseHeaders(star, credentials: false), star)
        XCTAssertEqual(C.filterResponseHeaders(star, credentials: true), [:])
    }

    func testForbiddenNames() {
        XCTAssertTrue(C.isForbiddenRequestHeader("Referer"))
        XCTAssertTrue(C.isForbiddenRequestHeader("Sec-Fetch-Site"))
        XCTAssertTrue(C.isForbiddenRequestHeader("Proxy-Authorization"))
        XCTAssertFalse(C.isForbiddenRequestHeader("X-Custom"))
        XCTAssertTrue(C.forbiddenMethods.contains("TRACE"))
    }

    func testPlan() {
        let t = u("https://api.other.net/x")
        let same = C.plan(method: "", mode: "", headers: [], bodyContentType: nil,
                          target: u("https://app.example/y"), documentOrigin: "https://app.example")
        XCTAssertFalse(same.corsActive); XCTAssertFalse(same.needsPreflight); XCTAssertEqual(same.method, "GET")
        let sameOriginMode = C.plan(method: "GET", mode: "same-origin", headers: [], bodyContentType: nil,
                                    target: t, documentOrigin: "https://app.example")
        XCTAssertNotNil(sameOriginMode.early)
        let noCors = C.plan(method: "PUT", mode: "no-cors", headers: [("X-A", "1"), ("Accept", "x")], bodyContentType: nil,
                            target: t, documentOrigin: "https://app.example")
        XCTAssertEqual(noCors.method, "GET"); XCTAssertEqual(noCors.headers.count, 1); XCTAssertFalse(noCors.needsPreflight)
        let json = C.plan(method: "POST", mode: "cors", headers: [], bodyContentType: "application/json",
                          target: t, documentOrigin: "https://app.example")
        XCTAssertTrue(json.needsPreflight)
        let off = C.plan(method: "PUT", mode: "no-cors", headers: [], bodyContentType: nil,
                         target: t, documentOrigin: "https://app.example", enforceCORS: false)
        XCTAssertEqual(off.mode, "cors"); XCTAssertEqual(off.method, "PUT"); XCTAssertFalse(off.corsActive)
    }

    func testPreflightBuildCheckAndCache() {
        var cache = JustPreflightCache()
        let hdrs: [(name: String, value: String)] = [("X-B", "1"), ("content-type", "application/json"), ("Accept", "*/*")]
        let pf = C.makePreflight(url: "https://api.other.net/x", method: "PUT", headers: hdrs,
                                 origin: "https://app.example", credentials: false, cache: &cache, now: 100)!
        XCTAssertEqual(pf.headerNames, ["content-type", "x-b"])
        XCTAssertEqual(pf.requestHeaders.first { $0.name == "Access-Control-Request-Headers" }?.value, "content-type,x-b")
        XCTAssertEqual(pf.requestHeaders.first { $0.name == "Access-Control-Request-Method" }?.value, "PUT")
        let ok = ["access-control-allow-origin": "https://app.example", "access-control-allow-methods": "GET, put",
                  "access-control-allow-headers": "Content-Type, X-B", "access-control-max-age": "9999"]
        guard case .success(let age) = C.checkPreflight(pf, status: 204, headers: ok) else { return XCTFail() }
        XCTAssertEqual(age, 600)
        cache.store(pf.cacheKey, maxAge: age, now: 100)
        XCTAssertNil(C.makePreflight(url: "https://api.other.net/x", method: "PUT", headers: hdrs,
                                     origin: "https://app.example", credentials: false, cache: &cache, now: 200))
        XCTAssertNotNil(C.makePreflight(url: "https://api.other.net/x", method: "PUT", headers: hdrs,
                                        origin: "https://app.example", credentials: false, cache: &cache, now: 701))
        // default max-age 5
        var noAge = ok; noAge["access-control-max-age"] = nil
        guard case .success(let five) = C.checkPreflight(pf, status: 200, headers: noAge) else { return XCTFail() }
        XCTAssertEqual(five, 5)
        // failures
        func failure(_ status: Int, _ h: [String: String]) -> String? {
            if case .failure(let f) = C.checkPreflight(pf, status: status, headers: h) { return f.message }; return nil
        }
        XCTAssertEqual(failure(500, ok), "Failed to fetch: preflight returned HTTP 500")
        XCTAssertEqual(failure(0, ok), "Failed to fetch: preflight did not return an HTTP response")
        XCTAssertEqual(failure(200, [:]), "Failed to fetch: preflight Access-Control-Allow-Origin does not allow https://app.example")
        var noMethod = ok; noMethod["access-control-allow-methods"] = "GET"
        XCTAssertEqual(failure(200, noMethod), "Failed to fetch: method PUT is not allowed by Access-Control-Allow-Methods")
        var noHeader = ok; noHeader["access-control-allow-headers"] = "x-b"
        XCTAssertEqual(failure(200, noHeader), "Failed to fetch: header content-type is not allowed by Access-Control-Allow-Headers")
        var wild = ok; wild["access-control-allow-headers"] = "*"; wild["access-control-allow-methods"] = "*"
        XCTAssertNil(failure(200, wild))
        // wildcards do not apply with credentials
        let pfc = C.makePreflight(url: "https://api.other.net/x", method: "PUT", headers: hdrs,
                                  origin: "https://app.example", credentials: true, cache: &cache, now: 0)!
        wild["access-control-allow-credentials"] = "true"
        if case .success = C.checkPreflight(pfc, status: 200, headers: wild) { XCTFail("wildcard with credentials") }
    }

    private func verdict(_ status: Int, _ loc: String?, mode: String = "follow", from: String = "https://app.example/a",
                         method: String = "POST", reqMode: String = "cors",
                         headers: [String: String] = [:], state: JustCORS.RedirectState = .init()) -> JustCORS.RedirectVerdict {
        C.redirect(status: status, location: loc, redirectMode: mode, current: u(from), method: method,
                   requestMode: reqMode, documentOrigin: "https://app.example", credentialsInclude: false,
                   responseHeaders: headers, state: state)
    }

    func testRedirectRules() {
        guard case .follow(let n301) = verdict(301, "/b") else { return XCTFail() }
        XCTAssertEqual(n301.method, "GET"); XCTAssertTrue(n301.dropBody)
        XCTAssertTrue(n301.removeHeaders.contains("content-type"))
        XCTAssertFalse(n301.removeHeaders.contains("authorization"))
        XCTAssertEqual(n301.url.string, "https://app.example/b")
        guard case .follow(let n307) = verdict(307, "/b") else { return XCTFail() }
        XCTAssertEqual(n307.method, "POST"); XCTAssertFalse(n307.dropBody)
        guard case .follow(let n303) = verdict(303, "/b", method: "PUT") else { return XCTFail() }
        XCTAssertEqual(n303.method, "GET")
        guard case .follow(let n303h) = verdict(303, "/b", method: "HEAD") else { return XCTFail() }
        XCTAssertEqual(n303h.method, "HEAD"); XCTAssertFalse(n303h.dropBody)
        // cross-origin hop strips Authorization and taints the origin
        guard case .follow(let x) = verdict(307, "https://app.example:8443/b") else { return XCTFail() }
        XCTAssertTrue(x.removeHeaders.contains("authorization")); XCTAssertTrue(x.state.originTainted)
        // modes
        if case .manual = verdict(302, "/b", mode: "manual") {} else { XCTFail() }
        if case .failure(let f) = verdict(302, "/b", mode: "error") {
            XCTAssertEqual(f.message, "Failed to fetch: redirect was not followed (redirect: \"error\")")
        } else { XCTFail() }
        if case .notRedirect = verdict(200, "/b") {} else { XCTFail() }
        if case .notRedirect = verdict(302, nil) {} else { XCTFail() }
        // bad targets
        if case .failure = verdict(302, "ftp://h/x") {} else { XCTFail("non-http") }
        if case .failure = verdict(307, "https://u:p@other.net/") {} else { XCTFail("credentials") }
        // hop limit
        var st = JustCORS.RedirectState(); st.count = 20
        if case .failure(let f) = verdict(302, "/b", state: st) { XCTAssertEqual(f.message, "Failed to fetch: too many redirects") } else { XCTFail() }
        // a cross-origin redirect response must pass the CORS check in cors mode
        if case .failure = verdict(302, "/b", from: "https://other.net/a") {} else { XCTFail("cors check on redirect") }
        if case .follow = verdict(302, "/b", from: "https://other.net/a",
                                  headers: ["access-control-allow-origin": "https://app.example"]) {} else { XCTFail() }
        // no-cors cross-origin redirects are not CORS-checked
        if case .follow = verdict(302, "/b", from: "https://other.net/a", reqMode: "no-cors") {} else { XCTFail() }
    }
}
