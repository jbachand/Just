import Foundation
import XCTest
@testable import Just

final class DocumentCookieTests: XCTestCase {
    private var page: PageHarness!
    private var jar: JustMemoryCookieJar!
    private var host: FakeFetchHost!
    private let address = URL(string: "https://example.test/dir/page")!

    override func setUp() {
        page = PageHarness(poison: true)
        jar = JustMemoryCookieJar()
        host = FakeFetchHost()
        page.ctx.window.url = address.absoluteString
        page.ctx.baseURL = address.absoluteString
        page.ctx.fetchSettings.documentURL = address.absoluteString
        page.ctx.fetchSettings.cookieJar = jar
        page.ctx.fetchSettings.host = host
    }

    override func tearDown() { page = nil; jar = nil; host = nil }

    private func check(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = page.check(source)
        XCTAssertTrue(result.ok, result.detail, file: file, line: line)
    }

    func testDocumentCookieHonorsHttpOnlyAndHistoryPath() {
        jar.store(setCookieLines: ["sid=private; HttpOnly; Path=/"], for: address)
        check("""
            var hidden = document.cookie === '';
            document.cookie = 'sid=wrong; Path=/';
            document.cookie = 'script=blocked; HttpOnly; Path=/';
            document.cookie = 'near=1';
            hidden && document.cookie === 'near=1'
            """)
        XCTAssertEqual(jar.cookieHeader(for: address, sameSite: true), "near=1; sid=private")
        check("""
            history.pushState(null, '', '/elsewhere/page');
            var moved = document.cookie === '';
            document.cookie = 'far=2';
            moved && document.cookie === 'far=2'
            """)
        XCTAssertEqual(jar.documentCookie(for: address), "near=1")
    }

    func testDetachedAndNonHTTPDocumentsCannotReadOrWriteJar() {
        jar.store(setCookieLines: ["public=1; Path=/"], for: address)
        let detached = FakeNode.document()
        page.ctx.set(page.ctx.global, "detachedDoc", page.ctx.wrap(detached))
        check("detachedDoc.cookie = 'blocked=1; Path=/'; detachedDoc.cookie === '' && document.cookie === 'public=1'")
        page.ctx.window.url = "data:text/html,example"
        check("document.cookie = 'blocked=1'; document.cookie === ''")
        XCTAssertEqual(jar.documentCookie(for: address), "public=1")
        page.ctx.window.url = address.absoluteString
        page.ctx.fetchSettings.origin = "null"
        check("""
            var blocked = 0;
            try { void document.cookie; } catch (e) { if (e.name === 'SecurityError') blocked++; }
            try { document.cookie = 'blocked=1'; } catch (e) { if (e.name === 'SecurityError') blocked++; }
            blocked === 2
            """)
    }

    func testFetchAndXHRShareCredentialsAndExcludeCrossSchemeStrictCookies() {
        page.run("document.cookie = 'script=1; Path=/'; document.cookie = 'strict=1; SameSite=Strict; Path=/'")
        jar.store(setCookieLines: ["sid=private; HttpOnly; Path=/"], for: address)
        host.respond = { request in
            return .success(.init(status: 200, url: request.url, headers: [
                ("Access-Control-Allow-Origin", "https://example.test"),
                ("Access-Control-Allow-Credentials", "true"),
                ("Set-Cookie", request.url.hasSuffix("/omit") ? "ignored=1; Path=/" : "updated=1; Path=/"),
            ]))
        }
        page.run("""
            fetch('/sent');
            fetch('/omit', {credentials: 'omit'});
            fetch('http://example.test/included', {credentials: 'include'});
            var request = new XMLHttpRequest();
            request.open('GET', '/xhr');
            request.send();
            var offSite = new XMLHttpRequest();
            offSite.open('GET', 'http://example.test/default');
            offSite.send();
            """)
        page.settle()
        XCTAssertEqual(host.requests.count, 5)
        XCTAssertTrue(host.requests.allSatisfy(\.engineHandlesCookies))
        func header(_ path: String) -> String? {
            host.requests.first { $0.url.hasSuffix(path) }.flatMap { host.header($0, "cookie") }
        }
        XCTAssertTrue(header("/sent")?.contains("sid=private") == true)
        XCTAssertTrue(header("/sent")?.contains("strict=1") == true)
        XCTAssertNil(header("/omit"))
        XCTAssertTrue(header("/included")?.contains("script=1") == true)
        XCTAssertTrue(header("/included")?.contains("strict=1") == false)
        XCTAssertTrue(header("/xhr")?.contains("sid=private") == true)
        XCTAssertNil(header("/default"))
        check("request.status === 200 && document.cookie.includes('updated=1') && !document.cookie.includes('sid') && !document.cookie.includes('ignored')")
    }
}
