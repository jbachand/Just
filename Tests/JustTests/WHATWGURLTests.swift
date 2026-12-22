// WHATWGURLTests — BRG-05a. WPT url/urltestdata.json is not available offline (no downloads), and JeffJS has no
// URL parser tests of its own (its URL leaned on Foundation), so this is a hand-written table of well-known WPT
// cases, written from the URL Standard. Entry: (input, base, expected href or nil for failure).

import XCTest
@testable import Just

final class WHATWGURLTests: XCTestCase {
    typealias Row = (String, String?, String?)

    private func href(_ input: String, _ base: String?) -> String? {
        WHATWGURL.parse(input, base: base)?.href
    }
    private func run(_ rows: [Row], file: StaticString = #filePath, line: UInt = #line) {
        for (i, b, e) in rows {
            XCTAssertEqual(href(i, b), e, "input=\(i.debugDescription) base=\(b ?? "nil")", file: file, line: line)
        }
    }

    func testBasic() {
        run([
            ("http://example\t.\norg", "http://example.org/foo/bar", "http://example.org/"),
            ("http://user:pass@foo:21/bar;par?b#c", "http://example.org/foo/bar", "http://user:pass@foo:21/bar;par?b#c"),
            ("https://test:@test", nil, "https://test@test/"),
            ("https://:@test", nil, "https://test/"),
            ("non-special://test:@test/x", nil, "non-special://test@test/x"),
            ("non-special://:@test/x", nil, "non-special://test/x"),
            ("http:foo.com", "http://example.org/foo/bar", "http://example.org/foo/foo.com"),
            ("\t   :foo.com   \n", "http://example.org/foo/bar", "http://example.org/foo/:foo.com"),
            (" foo.com  ", "http://example.org/foo/bar", "http://example.org/foo/foo.com"),
            ("a:\t foo.com", "http://example.org/foo/bar", "a: foo.com"),
            ("http://f:21/ b ? d # e ", "http://example.org/foo/bar", "http://f:21/%20b%20?%20d%20#%20e"),
            ("lolscheme:x x#x x", nil, "lolscheme:x x#x%20x"),
            ("http://f:/c", "http://example.org/foo/bar", "http://f/c"),
            ("http://f:0/c", "http://example.org/foo/bar", "http://f:0/c"),
            ("http://f:00000000000000/c", "http://example.org/foo/bar", "http://f:0/c"),
            ("http://f:00000000000000000000080/c", "http://example.org/foo/bar", "http://f/c"),
            ("http://f:b/c", "http://example.org/foo/bar", nil),
            ("http://f: /c", "http://example.org/foo/bar", nil),
            ("http://f:999999/c", "http://example.org/foo/bar", nil),
            ("http://f:65535/c", nil, "http://f:65535/c"),
            ("http://f:65536/c", nil, nil),
            ("http://example.com:80/", nil, "http://example.com/"),
            ("https://example.com:443/", nil, "https://example.com/"),
            ("https://example.com:80/", nil, "https://example.com:80/"),
            ("ftp://example.com:21/", nil, "ftp://example.com/"),
            ("ws://example.com:80/", nil, "ws://example.com/"),
            ("wss://example.com:443/", nil, "wss://example.com/"),
            ("", "http://example.org/foo/bar", "http://example.org/foo/bar"),
            ("  \t", "http://example.org/foo/bar", "http://example.org/foo/bar"),
            (":foo.com\\", "http://example.org/foo/bar", "http://example.org/foo/:foo.com/"),
            (":", "http://example.org/foo/bar", "http://example.org/foo/:"),
            (":a", "http://example.org/foo/bar", "http://example.org/foo/:a"),
            (":/", "http://example.org/foo/bar", "http://example.org/foo/:/"),
            (":\\", "http://example.org/foo/bar", "http://example.org/foo/:/"),
            (":#", "http://example.org/foo/bar", "http://example.org/foo/:#"),
            ("#", "http://example.org/foo/bar", "http://example.org/foo/bar#"),
            ("#/", "http://example.org/foo/bar", "http://example.org/foo/bar#/"),
            ("#\\", "http://example.org/foo/bar", "http://example.org/foo/bar#\\"),
            ("#;?", "http://example.org/foo/bar", "http://example.org/foo/bar#;?"),
            ("?", "http://example.org/foo/bar", "http://example.org/foo/bar?"),
            ("/", "http://example.org/foo/bar", "http://example.org/"),
            ("/foo/bar/..", "http://example.org/foo/bar", "http://example.org/foo/"),
            ("/foo/../../..", "http://example.org/foo/bar", "http://example.org/"),
            ("/foo/../../../ton", "http://example.org/foo/bar", "http://example.org/ton"),
            ("/foo/%2e%2E", "http://example.org/", "http://example.org/"),
            ("/foo/bar/%2e./baz", "http://example.org/", "http://example.org/foo/baz"),
            ("/foo/.%2e/", "http://example.org/", "http://example.org/"),
            ("http://example.com/foo/%2e", nil, "http://example.com/foo/"),
            ("http://example.com/foo/%2E", nil, "http://example.com/foo/"),
            ("http://example.com/foo/.", nil, "http://example.com/foo/"),
            ("http://example.com/foo/..", nil, "http://example.com/"),
            ("http://example.com/foo/bar/..", nil, "http://example.com/foo/"),
            ("http://example.com/a/b/c/./../../g", nil, "http://example.com/a/g"),
            ("http://example.com\\\\foo\\\\bar", nil, "http://example.com//foo//bar"),
            ("\\\\server\\file", "http://example.org/", "http://server/file"),
            ("//foo/bar", "http://example.org/", "http://foo/bar"),
            ("///foo/bar", "http://example.org/", "http://foo/bar"),
            ("http:///foo", nil, "http://foo/"),
            ("http://", nil, nil),
            ("http://?", nil, nil),
            ("http://#", nil, nil),
            ("http:", nil, nil),
            ("http:/example.com/", "about:blank", "http://example.com/"),
            ("http://@www.example.com", nil, "http://www.example.com/"),
            ("http://:@www.example.com", nil, "http://www.example.com/"),
            ("http://@:www.example.com", nil, nil),
            ("http://user@/www.example.com", nil, nil),
            ("http://a:b@/www.example.com", nil, nil),
            ("http://a@b@c/", nil, "http://a%40b@c/"),
            ("http://a:b:c@d/", nil, "http://a:b%3Ac@d/"),
            ("http://user:pa/ss@host/", nil, nil),
            ("http://%25DOMAIN:foobar@foodomain.com/", nil, "http://%25DOMAIN:foobar@foodomain.com/"),
            ("http://foo:\u{1F4A9}@example.com/", nil, "http://foo:%F0%9F%92%A9@example.com/"),
            ("http://&a:foo(b]c@d:2/", nil, "http://&a:foo(b%5Dc@d:2/"),
            ("http://::@c@d:2", nil, "http://:%3A%40c@d:2/"),
            ("http://foo.com:b@d/", nil, "http://foo.com:b@d/"),
            ("http://foo.com/\\@", nil, "http://foo.com//@"),
            ("http:\\\\foo.com\\", nil, "http://foo.com/"),
            ("http:\\\\a\\b:c\\d@foo.com\\", nil, "http://a/b:c/d@foo.com/"),
            ("foo:/", nil, "foo:/"),
            ("foo:/bar.com/", nil, "foo:/bar.com/"),
            ("foo://///////", nil, "foo://///////"),
            ("foo://///////bar.com/", nil, "foo://///////bar.com/"),
            ("foo:////://///", nil, "foo:////://///"),
            ("c:/foo", "http://example.org/foo/bar", "c:/foo"),
            ("//foo/bar", "http://example.org/foo/bar", "http://foo/bar"),
            ("http://foo/path;a??e#f#g", nil, "http://foo/path;a??e#f#g"),
            ("http://foo/abcd?efgh?ijkl", nil, "http://foo/abcd?efgh?ijkl"),
            ("http://foo/abcd#foo?bar", nil, "http://foo/abcd#foo?bar"),
            ("[61:24:74]:98", "http://example.org/foo/bar", "http://example.org/foo/[61:24:74]:98"),
            ("http:[61:27]/:foo", "http://example.org/foo/bar", "http://example.org/foo/[61:27]/:foo"),
            ("http://[1::2]:3:4", "http://example.org/foo/bar", nil),
            ("http://2001::1", "http://example.org/foo/bar", nil),
            ("http://2001::1]", "http://example.org/foo/bar", nil),
            ("http://2001::1]:80", "http://example.org/foo/bar", nil),
            ("http://[::127.0.0.1]", nil, "http://[::7f00:1]/"),
            ("http://[0:0:0:0:0:0:13.1.68.3]", nil, "http://[::d01:4403]/"),
            ("http://[2001::1]:80", nil, "http://[2001::1]/"),
            ("http://[::127.0.0.1.]", nil, nil),
            ("http://[::127.0.0.1]/", nil, "http://[::7f00:1]/"),
            ("http://[1:0::]", nil, "http://[1::]/"),
            ("http://[0:0:0:0:0:0:0:0]", nil, "http://[::]/"),
            ("http://[1:2:3:4:5:6:7:8]", nil, "http://[1:2:3:4:5:6:7:8]/"),
            ("http://[1:0:0:2:0:0:0:3]", nil, "http://[1:0:0:2::3]/"),
            ("http://[1:2:3:4:5:6:7]", nil, nil),
            ("http://[1:2:3:4:5:6:7:8:9]", nil, nil),
            ("http://[::1::]", nil, nil),
            ("http://[:1]", nil, nil),
            ("http://[1:]", nil, nil),
            ("http://[ffff::1.2.3.256]", nil, nil),
            ("http://[::1.2.3]", nil, nil),
            ("http://[::01.2.3.4]", nil, nil),
            ("http://[1:2:3:4:5:6:7:8", nil, nil),
        ])
    }

    func testIPv4() {
        run([
            ("http://192.0x00A80001", nil, "http://192.168.0.1/"),
            ("http://0300.0250.0.1", nil, "http://192.168.0.1/"),
            ("http://0xC0.0xA8.0.0x1", nil, "http://192.168.0.1/"),
            ("http://3232235521", nil, "http://192.168.0.1/"),
            ("http://0xffffffff", nil, "http://255.255.255.255/"),
            ("http://256.256.256.256", nil, nil),
            ("http://4294967296", nil, nil),
            ("http://0x100000000", nil, nil),
            ("http://1.2.3.4.5", nil, nil),
            ("http://1.2.3.4.", nil, "http://1.2.3.4/"),
            ("http://1.2.3.08", nil, nil),
            ("http://1.2.3.09", nil, nil),
            ("http://1.2.3.0x", nil, "http://1.2.3.0/"),
            ("http://0x", nil, "http://0.0.0.0/"),
            ("http://256", nil, "http://0.0.1.0/"),
            ("http://1.2.65536", nil, nil),
            ("http://1.2.3", nil, "http://1.2.0.3/"),
            ("http://1.65535", nil, "http://1.0.255.255/"),
            ("http://999999999999999999999", nil, nil),
            ("http://foo.0x4", nil, nil),
            ("http://foo.09", nil, nil),
            ("http://foo.0", nil, nil),
            ("http://foo.1.2.3.4", nil, nil),
            ("http://example.com.", nil, "http://example.com./"),
            ("http://0.0.0.0x300/", nil, nil),
            ("http://%30%78%63%30%2e%30%32%35%30.01", nil, "http://192.168.0.1/"),
            ("http://127.1", nil, "http://127.0.0.1/"),
            ("http://1.2.3.4/", nil, "http://1.2.3.4/"),
        ])
    }

    func testHosts() {
        run([
            ("http://EXAMPLE.com/", nil, "http://example.com/"),
            ("http://ExAmPlE.CoM/", nil, "http://example.com/"),
            ("http://ex%41mple.com/", nil, "http://example.com/"),
            ("http://exa%23mple.org", nil, nil),
            ("http://a<b", nil, nil),
            ("http://a>b", nil, nil),
            ("http://a^b", nil, nil),
            ("http://a|b", nil, nil),
            ("http://a b/", nil, nil),
            ("http://a%b/", nil, nil),
            ("http://a\u{0}b/", nil, nil),
            ("http://a\u{7f}b/", nil, nil),
            ("http://a_b/", nil, "http://a_b/"),
            ("http://a-b.com/", nil, "http://a-b.com/"),
            ("http://a\u{AD}b/", nil, "http://ab/"),
            ("http://\u{ff21}.com/", nil, "http://a.com/"),
            ("http://\u{ff10}\u{ff38}\u{ff43}0\u{ff0e}0\u{ff10}\u{ff12}\u{ff15}0\u{ff0e}0\u{ff11}", nil, "http://192.168.0.1/"),
            ("http://B\u{fc}cher.de/", nil, "http://xn--bcher-kva.de/"),
            ("http://\u{4f8b}\u{3048}.jp/", nil, "http://xn--r8jz45g.jp/"),
            ("http://\u{4f8b}\u{3048}\u{3002}jp/", nil, "http://xn--r8jz45g.jp/"),
            ("http://m\u{fc}nchen.de/", nil, "http://xn--mnchen-3ya.de/"),
            ("http://xn--mnchen-3ya.de/", nil, "http://xn--mnchen-3ya.de/"),
            ("http://XN--MNCHEN-3YA.DE/", nil, "http://xn--mnchen-3ya.de/"),
            ("http://xn--/", nil, nil),
                        ("http://\u{1F4A9}.com/", nil, "http://xn--ls8h.com/"),
            ("http://\u{df}.de/", nil, "http://xn--zca.de/"),
            ("http://a\u{300}.com/", nil, "http://xn--0ca.com/"),
            ("http://a\u{200b}b.com/", nil, "http://ab.com/"),
            ("http://caf\u{e9}.example/", nil, "http://xn--caf-dma.example/"),
            ("http://cafe\u{301}.example/", nil, "http://xn--caf-dma.example/"),
            ("http://\u{5f20}\u{4e09}/", nil, "http://xn--ehq892b/"),
            ("http://ab.com./", nil, "http://ab.com./"),
            ("http://.ab.com/", nil, "http://.ab.com/"),
            ("http://a..b/", nil, "http://a..b/"),
            // non-special hosts are opaque
            ("foo://EXAMPLE.com/", nil, "foo://EXAMPLE.com/"),
            ("foo://ex%41mple/", nil, "foo://ex%41mple/"),
            ("foo://a b/", nil, nil),
            ("foo://\u{e9}/", nil, "foo://%C3%A9/"),
            ("foo://[::1]/", nil, "foo://[::1]/"),
            ("foo://1.2.3.4/", nil, "foo://1.2.3.4/"),
            ("foo://1.2.3.4.5/", nil, "foo://1.2.3.4.5/"),
            ("foo://a%/", nil, "foo://a%/"),
            ("foo://a|b/", nil, nil),
            ("foo://ho<st/", nil, nil),
            ("foo://", nil, "foo://"),
            ("foo://?x", nil, "foo://?x"),
            ("foo://user@/x", nil, nil),
        ])
    }

    func testSpecialAndOpaqueSchemes() {
        run([
            ("mailto:user@example.org", nil, "mailto:user@example.org"),
            ("javascript:alert('hi')", nil, "javascript:alert('hi')"),
            ("data:text/plain,hello world", nil, "data:text/plain,hello world"),
            ("data:text/plain,hello world ", nil, "data:text/plain,hello world"),
            ("data:text/html,<b>x</b>#frag", nil, "data:text/html,<b>x</b>#frag"),
            ("data:,a b?x y#z w", nil, "data:,a b?x%20y#z%20w"),
            ("about:blank", nil, "about:blank"),
            ("tel:+1 (555) 123", nil, "tel:+1 (555) 123"),
            ("sc:\\../", nil, "sc:\\../"),
            ("sc:\u{e9}?\u{e9}#\u{e9}", nil, "sc:%C3%A9?%C3%A9#%C3%A9"),
            ("a:/", nil, "a:/"),
            ("a://", nil, "a://"),
            ("a:b", "a:c", "a:b"),
            ("x", "mailto:a@b", nil),
            ("#x", "mailto:a@b", "mailto:a@b#x"),
            ("", "mailto:a@b", nil),
            ("?x", "mailto:a@b", nil),
            ("a+b-c.d:x", nil, "a+b-c.d:x"),
            ("1a:x", "http://h/", "http://h/1a:x"),
            ("-a:x", "http://h/", "http://h/-a:x"),
            ("HTTP://H/", nil, "http://h/"),
            ("MAILTO:X", nil, "mailto:X"),
            ("blob:https://example.com:443/uuid", nil, "blob:https://example.com:443/uuid"),
            ("http://h/?q'x", nil, "http://h/?q%27x"),
            ("foo://h/?q'x", nil, "foo://h/?q'x"),
            ("http://h/p'q", nil, "http://h/p'q"),
            ("http://h/a b^c`d{e}f|g\"h<i>j", nil, "http://h/a%20b%5Ec%60d%7Be%7Df|g%22h%3Ci%3Ej"),
            ("http://h/?a b\"c<d>e#f g\"h<i>j`k", nil, "http://h/?a%20b%22c%3Cd%3Ee#f%20g%22h%3Ci%3Ej%60k"),
            ("http://h/%zz%41%", nil, "http://h/%zz%41%"),
            ("http://h/\u{1F4A9}", nil, "http://h/%F0%9F%92%A9"),
            ("http://h/?\u{1F4A9}", nil, "http://h/?%F0%9F%92%A9"),
            ("http://h/#\u{1F4A9}", nil, "http://h/#%F0%9F%92%A9"),
            ("http://h/#a\u{0}b", nil, "http://h/#a%00b"),
            ("http://h/?\u{7f}", nil, "http://h/?%7F"),
            ("http://h/\u{7f}", nil, "http://h/%7F"),
            ("http://h/a\u{1}b", nil, "http://h/a%01b"),
            ("  \u{1}http://h/\u{1}  ", nil, "http://h/"),
        ])
    }

    func testRelative() {
        let base = "http://example.org/a/b/c?q#f"
        run([
            ("d", base, "http://example.org/a/b/d"),
            ("./d", base, "http://example.org/a/b/d"),
            ("../d", base, "http://example.org/a/d"),
            ("../../../d", base, "http://example.org/d"),
            ("/d", base, "http://example.org/d"),
            ("?x", base, "http://example.org/a/b/c?x"),
            ("#y", base, "http://example.org/a/b/c?q#y"),
            ("", base, "http://example.org/a/b/c?q"),
            ("//other/p", base, "http://other/p"),
            ("https://o/p", base, "https://o/p"),
            ("http:d", base, "http://example.org/a/b/d"),
            ("https:d", base, "https://d/"),
            ("http:/d", base, "http://example.org/d"),
            ("http://d", base, "http://d/"),
            ("d/", base, "http://example.org/a/b/d/"),
            (".", base, "http://example.org/a/b/"),
            ("..", base, "http://example.org/a/"),
            ("d?x#y", base, "http://example.org/a/b/d?x#y"),
            ("\\d", base, "http://example.org/d"),
            ("\\\\d\\e", base, "http://d/e"),
            ("foo:d", base, "foo:d"),
            ("d", "foo://h/a/b", "foo://h/a/d"),
            ("//x", "foo://h/a/b", "foo://x"),
            ("/z", "foo://h/a/b", "foo://h/z"),
            ("\\z", "foo://h/a/b", "foo://h/a/\\z"),
            ("d", "foo:/a/b", "foo:/a/d"),
            ("../../../../x", "foo:/a/b", "foo:/x"),
            ("d", "foo:a/b", nil),
            ("d", "not a url", nil),
        ])
    }

    func testFile() {
        run([
            ("file:///foo/bar", nil, "file:///foo/bar"),
            ("file://localhost/foo", nil, "file:///foo"),
            ("file://LOCALHOST/foo", nil, "file:///foo"),
            ("file://host/foo", nil, "file://host/foo"),
            ("file:///C:/x", nil, "file:///C:/x"),
            ("file:///C|/x", nil, "file:///C:/x"),
            ("file:///c|/x", nil, "file:///c:/x"),
            ("file:C|/x", nil, "file:///C:/x"),
            ("file:/C|/x", nil, "file:///C:/x"),
            ("file://C|/x", nil, "file:///C:/x"),
            ("file:///C:/../x", nil, "file:///C:/x"),
            ("file:///C:/a/../../x", nil, "file:///C:/x"),
            ("file:", nil, "file:///"),
            ("file:/", nil, "file:///"),
            ("file://", nil, "file:///"),
            ("file:?q", nil, "file:///?q"),
            ("file:#f", nil, "file:///#f"),
            ("file:\\\\\\a\\b", nil, "file:///a/b"),
            ("file:a", nil, "file:///a"),
            ("file://a:80/", nil, nil),
            ("file://user:pass@host/", nil, nil),
            ("x", "file:///C:/a/b", "file:///C:/a/x"),
            ("/x", "file:///C:/a/b", "file:///C:/x"),
            ("/D:/x", "file:///C:/a/b", "file:///D:/x"),
            ("D:/x", "file:///C:/a/b", "d:/x"),
            ("//h/x", "file:///C:/a/b", "file://h/x"),
            ("..", "file:///C:/a/b", "file:///C:/"),
            ("../..", "file:///C:/a/b", "file:///C:/"),
            ("?q", "file:///a/b", "file:///a/b?q"),
            ("#f", "file:///a/b", "file:///a/b#f"),
            ("", "file:///a/b?q#f", "file:///a/b?q"),
            ("file:x", "file:///a/b", "file:///a/x"),
            ("/", "file://h/a", "file://h/"),
            ("file:///a/./b/../c", nil, "file:///a/c"),
            ("http://h/", "file:///a", "http://h/"),
            ("x", "http://h/", "http://h/x"),
        ])
    }

    func testComponents() {
        let u = WHATWGURL.parse("https://user:pa%20ss@Example.COM:8443/a/b%20c/../d?x=1&y=2#frag")!
        XCTAssertEqual(u.protocolGetter, "https:")
        XCTAssertEqual(u.username, "user")
        XCTAssertEqual(u.password, "pa%20ss")
        XCTAssertEqual(u.hostGetter, "example.com:8443")
        XCTAssertEqual(u.hostnameGetter, "example.com")
        XCTAssertEqual(u.portGetter, "8443")
        XCTAssertEqual(u.pathname, "/a/d")
        XCTAssertEqual(u.search, "?x=1&y=2")
        XCTAssertEqual(u.hash, "#frag")
        XCTAssertEqual(u.origin, "https://example.com:8443")
        XCTAssertEqual(WHATWGURL.parse("http://h/?#")!.search, "")
        XCTAssertEqual(WHATWGURL.parse("http://h/?#")!.hash, "")
        XCTAssertEqual(WHATWGURL.parse("http://h/?#")!.href, "http://h/?#")
        XCTAssertEqual(WHATWGURL.parse("file:///a")!.origin, "null")
        XCTAssertEqual(WHATWGURL.parse("data:,x")!.origin, "null")
        XCTAssertEqual(WHATWGURL.parse("foo://h/")!.origin, "null")
        XCTAssertEqual(WHATWGURL.parse("blob:https://a.com/x")!.origin, "https://a.com")
        XCTAssertEqual(WHATWGURL.parse("blob:ftp://a.com/x")!.origin, "null")
        XCTAssertEqual(WHATWGURL.parse("ws://a.com:81/")!.origin, "ws://a.com:81")
        // path starting "//" with null host needs "/." in serialization
        let w = WHATWGURL.parse("web+demo:/.//not-a-host/")!
        XCTAssertEqual(w.href, "web+demo:/.//not-a-host/")
        XCTAssertEqual(w.pathname, "//not-a-host/")
        XCTAssertEqual(w.hostGetter, "")
        XCTAssertEqual(WHATWGURL.parse("foo:/a/..//b")!.href, "foo:/.//b")
        // lone surrogate becomes U+FFFD
        let lone = WHATWGURL.parse(utf16: Array("http://h/".utf16) + [0xD800])!
        XCTAssertEqual(lone.href, "http://h/%EF%BF%BD")
    }

    func testSetters() {
        var u = WHATWGURL.parse("http://example.org:8080/a/b?q=1#f")!
        u.setProtocol("https"); XCTAssertEqual(u.href, "https://example.org:8080/a/b?q=1#f")
        u.setProtocol("ftp:foo"); XCTAssertEqual(u.scheme, "ftp")
        u.setProtocol("foo"); XCTAssertEqual(u.scheme, "ftp")      // special -> non-special refused
        u.setProtocol("http")
        u.setPort("80"); XCTAssertEqual(u.portGetter, "")
        u.setPort("8081abc"); XCTAssertEqual(u.portGetter, "8081")
        u.setPort("99999"); XCTAssertEqual(u.portGetter, "8081")
        u.setPort(""); XCTAssertEqual(u.portGetter, "")
        u.setHost("other.com:123"); XCTAssertEqual(u.hostGetter, "other.com:123")
        u.setHostname("x.org:99"); XCTAssertEqual(u.hostGetter, "other.com:123")  // hostname setter refuses ':'
        u.setHostname("x.org"); XCTAssertEqual(u.hostGetter, "x.org:123")
        u.setHostname(""); XCTAssertEqual(u.hostnameGetter, "x.org")             // special: empty host refused
        u.setHost("BAD HOST"); XCTAssertEqual(u.hostnameGetter, "x.org")
        u.setUsername("a b"); XCTAssertEqual(u.username, "a%20b")
        u.setPassword("p:@"); XCTAssertEqual(u.password, "p%3A%40")
        XCTAssertEqual(u.href, "http://a%20b:p%3A%40@x.org:123/a/b?q=1#f")
        u.setPathname("/x y/../z"); XCTAssertEqual(u.pathname, "/z")
        u.setPathname("a?b#c"); XCTAssertEqual(u.pathname, "/a%3Fb%23c")
        u.setSearch("?a=b c"); XCTAssertEqual(u.search, "?a=b%20c")
        u.setSearch("x#y"); XCTAssertEqual(u.search, "?x%23y")
        u.setSearch(""); XCTAssertEqual(u.search, ""); XCTAssertNil(u.query)
        u.setHash("#h i"); XCTAssertEqual(u.hash, "#h%20i")
        u.setHash(""); XCTAssertNil(u.fragment)
        var m = WHATWGURL.parse("mailto:a@b")!
        m.setHost("x"); m.setPathname("/y"); m.setUsername("u")
        XCTAssertEqual(m.href, "mailto:a@b")
        var f = WHATWGURL.parse("file:///a")!
        f.setUsername("u"); f.setPort("1"); XCTAssertEqual(f.href, "file:///a")
        f.setHost("localhost"); XCTAssertEqual(f.href, "file:///a")
        var s = WHATWGURL.parse("data:text/plain,a  ")!
        XCTAssertEqual(s.href, "data:text/plain,a")
        s = WHATWGURL.parse("data:x  ?q#f")!
        // Current URL Standard (and WebKit): a space before "?" / "#" in an opaque path is "%20" (BRG-05b).
        s.setHash(""); XCTAssertEqual(s.href, "data:x %20?q")
        s.setSearch(""); XCTAssertEqual(s.href, "data:x %20")
        var g = WHATWGURL.parse("foo://h/")!
        g.setHost(""); XCTAssertEqual(g.href, "foo:///")
        var h = WHATWGURL.parse("http://a/")!
        XCTAssertTrue(h.setHref("https://b/c")); XCTAssertEqual(h.href, "https://b/c")
        XCTAssertFalse(h.setHref("nope")); XCTAssertEqual(h.href, "https://b/c")
    }

    func testPunycodeAndHelpers() {
        XCTAssertEqual(WHATWGURL.punycodeEncode(Array("bücher".unicodeScalars.map { $0.value })), "bcher-kva")
        XCTAssertEqual(WHATWGURL.punycodeEncode(Array("他们为什么不说中文".unicodeScalars.map { $0.value })), "ihqwcrb4cv8a8dqg056pqjye")
        XCTAssertEqual(WHATWGURL.punycodeDecode("bcher-kva")!, Array("bücher".unicodeScalars.map { $0.value }))
        XCTAssertNil(WHATWGURL.punycodeDecode("!!"))
        XCTAssertEqual(WHATWGURL.serializeIPv6([0, 0, 0, 0, 0, 0, 0, 1]), "::1")
        XCTAssertEqual(WHATWGURL.serializeIPv6([1, 0, 0, 0, 1, 0, 0, 0]), "1::1:0:0:0")
        XCTAssertEqual(WHATWGURL.serializeIPv6([0x2001, 0xdb8, 0, 0, 0, 0, 0, 1]), "2001:db8::1")
        XCTAssertEqual(WHATWGURL.serializeIPv6([1, 0, 2, 0, 3, 0, 4, 0]), "1:0:2:0:3:0:4:0")
        XCTAssertEqual(WHATWGURL.encode("a b/c", .component), "a%20b%2Fc")
        XCTAssertEqual(WHATWGURL.percentDecodeToString("a%20b%zz%e4%bd%a0"), "a b%zz你")
    }

    func testFormURLEncoded() {
        let p = WHATWGURL.formURLEncodedParse(Array("a=b+c&d=%41&&e&=f&g=h=i".utf8))
        XCTAssertEqual(p.map { "\($0.0)|\($0.1)" }, ["a|b c", "d|A", "e|", "|f", "g|h=i"])
        XCTAssertEqual(WHATWGURL.formURLEncodedSerialize([("a b", "c&d"), ("é", "*-._~")]), "a+b=c%26d&%C3%A9=*-._%7E")
    }

    func testIdempotentReparse() {
        for s in ["http://a.com/%7Efoo?x y#z", "foo://h/..//x", "file:///C:/a", "http://[::1]:81/", "data:a b", "http://1.2.3/"] {
            let a = WHATWGURL.parse(s)!
            XCTAssertEqual(WHATWGURL.parse(a.href)?.href, a.href, s)
        }
    }
}
