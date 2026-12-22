// TokenListTests (DOM-10): DOMTokenList over any attribute (DOM §7.1) and the hyperlink URL glue.

import XCTest
@testable import Just

final class TokenListTests: XCTestCase {
    private func make() -> (JustArena, JustNodeRef, JustNodeRef) {
        let arena = JustArena.create(sink: JustSimpleAtomSink())
        let doc = arena.createDocument()
        let e = arena.createElement(tag: arena.atom("div"), ownerDocument: doc)
        arena.appendChild(doc, e); e.release()
        return (arena, doc, e)
    }
    private func set(_ a: JustArena, _ e: JustNodeRef, _ name: String, _ v: String) {
        let s = a.string(v); a.setAttr(e, name: a.atom(name), value: s); s.release()
    }
    private func attr(_ a: JustArena, _ e: JustNodeRef, _ name: String) -> String? { e.attribute(a.atom(name))?.toString() }

    func testParseOrderedSetAndIndexView() throws {
        let (a, _, e) = make()
        set(a, e, "class", " a\tb\nc\u{0C}a\r b  d ")
        let l = JustTokenList(classOf: e)
        XCTAssertEqual(l.length, 4)
        XCTAssertEqual((0..<4).map { l.itemString($0)! }, ["a", "b", "c", "d"])
        XCTAssertNil(l.itemString(4)); XCTAssertNil(l.itemString(-1))
        XCTAssertEqual(l.valueString, " a\tb\nc\u{0C}a\r b  d ")
        XCTAssertTrue(l.contains("c")); XCTAssertFalse(l.contains("e")); XCTAssertFalse(l.contains("A"))
        // non-class attribute takes the code-unit path
        set(a, e, "rel", "noopener  noreferrer noopener")
        let r = JustTokenList(node: e, attribute: a.atom("rel"))
        XCTAssertEqual(r.length, 2); XCTAssertTrue(r.contains("noreferrer")); XCTAssertEqual(r.itemString(1), "noreferrer")
        // U+00A0 and U+2003 are not ASCII whitespace
        set(a, e, "class", "a\u{00A0}b\u{2003}c")
        XCTAssertEqual(JustTokenList(classOf: e).length, 1)
    }

    func testAddRemoveToggleReplaceAndUpdateSteps() throws {
        let (a, _, e) = make()
        let l = JustTokenList(classOf: e)
        // update steps: no attribute is created for an empty set
        try l.remove("x"); try l.add()
        XCTAssertNil(attr(a, e, "class"))
        XCTAssertFalse(try l.toggle("x", force: false))
        XCTAssertNil(attr(a, e, "class"))
        try l.add("a", "b", "a")
        XCTAssertEqual(attr(a, e, "class"), "a b")
        set(a, e, "class", "  a   b  a c ")
        try l.add("b")                                   // rewrites normalised
        XCTAssertEqual(attr(a, e, "class"), "a b c")
        try l.remove("b", "zz")
        XCTAssertEqual(attr(a, e, "class"), "a c")
        try l.remove("a", "c")
        XCTAssertEqual(attr(a, e, "class"), "")          // present attribute stays, empty
        XCTAssertTrue(try l.toggle("t"))
        XCTAssertFalse(try l.toggle("t"))
        XCTAssertTrue(try l.toggle("t", force: true)); XCTAssertTrue(try l.toggle("t", force: true))
        XCTAssertFalse(try l.toggle("t", force: false)); XCTAssertFalse(try l.toggle("t", force: false))
        XCTAssertEqual(attr(a, e, "class"), "")
        // the class cache follows
        try l.add("p", "q"); XCTAssertTrue(e.hasClass(a.atom("q"))); try l.remove("q"); XCTAssertFalse(e.hasClass(a.atom("q")))
        XCTAssertTrue(e.has(JustNodeFlag.hasClass))
        // replace: first instance of either keeps the slot
        set(a, e, "class", "a b c d")
        XCTAssertTrue(try l.replace("b", with: "x")); XCTAssertEqual(attr(a, e, "class"), "a x c d")
        XCTAssertTrue(try l.replace("d", with: "a")); XCTAssertEqual(attr(a, e, "class"), "a x c")
        XCTAssertTrue(try l.replace("c", with: "x")); XCTAssertEqual(attr(a, e, "class"), "a x")
        XCTAssertTrue(try l.replace("a", with: "x")); XCTAssertEqual(attr(a, e, "class"), "x")
        XCTAssertFalse(try l.replace("nope", with: "y")); XCTAssertEqual(attr(a, e, "class"), "x")
        XCTAssertTrue(try l.replace("x", with: "x")); XCTAssertEqual(attr(a, e, "class"), "x")
    }

    func testValidationErrors() throws {
        let (a, _, e) = make()
        set(a, e, "class", "a b")
        let l = JustTokenList(classOf: e)
        func expect(_ kind: JustTokenListError.Kind, _ msg: String, _ f: () throws -> Void, line: UInt = #line) {
            XCTAssertThrowsError(try f(), line: line) { err in
                let x = err as! JustTokenListError
                XCTAssertEqual(x.kind, kind, line: line); XCTAssertEqual(x.message, msg, line: line)
            }
        }
        expect(.syntax, "The token provided must not be empty.") { try l.add("") }
        expect(.invalidCharacter, "The token provided ('x y') contains HTML space characters, which are not valid in tokens.") { try l.add("x y") }
        // all tokens are validated before any change
        expect(.syntax, "The token provided must not be empty.") { try l.add("ok", "") }
        XCTAssertEqual(attr(a, e, "class"), "a b")
        expect(.invalidCharacter, "The token provided ('\t') contains HTML space characters, which are not valid in tokens.") { try l.remove("a", "\t") }
        expect(.syntax, "The token provided must not be empty.") { try l.toggle("") }
        expect(.syntax, "The token provided must not be empty.") { try l.replace("a", with: "") }
        expect(.invalidCharacter, "The token provided ('a b') contains HTML space characters, which are not valid in tokens.") { try l.replace("a b", with: "c") }
        XCTAssertEqual(JustTokenListError(kind: .syntax, message: "").name, "SyntaxError")
        XCTAssertEqual(JustTokenListError(kind: .invalidCharacter, message: "").name, "InvalidCharacterError")
        // contains does not validate
        XCTAssertFalse(l.contains("")); XCTAssertFalse(l.contains("a b"))
        XCTAssertEqual(attr(a, e, "class"), "a b")
    }

    func testValueAndSupports() throws {
        let (a, _, e) = make()
        let l = JustTokenList(classOf: e)
        XCTAssertEqual(l.valueString, "")
        l.setValue("  x  y ")
        XCTAssertEqual(attr(a, e, "class"), "  x  y ")
        XCTAssertEqual(l.length, 2)
        let rel = JustTokenList(node: e, attribute: a.atom("rel"))
        XCTAssertTrue(try rel.supports("NoReferrer", element: "a", attribute: "rel"))
        XCTAssertFalse(try rel.supports("bogus", element: "a", attribute: "rel"))
        XCTAssertTrue(try rel.supports("preload", element: "link", attribute: "rel"))
        XCTAssertThrowsError(try l.supports("x", element: "div", attribute: "class")) {
            XCTAssertEqual(($0 as! JustTokenListError).kind, .type)
            XCTAssertEqual(($0 as! JustTokenListError).message, "DOMTokenList has no supported tokens.")
        }
    }

    private static var seen: [String] = []
    func testHostWriterAndNoLeaks() throws {
        Self.seen = []
        let w: JustAttrWriter = { _, node, atom, str in
            let n = JustNodeRef(node.assumingMemoryBound(to: JustNode.self))
            let s = JustDOMStr(h: str.assumingMemoryBound(to: JustDOMStrHeader.self))
            TokenListTests.seen.append(s.toString()); n.arena.setAttr(n, name: atom, value: s)
        }
        let (a, doc, e) = make()
        let l = JustTokenList(classOf: e, writer: w)
        try l.add("a", "b"); try l.toggle("a"); try l.replace("b", with: "c")
        XCTAssertEqual(Self.seen, ["a b", "b", "c"])
        doc.release()
        XCTAssertEqual(a.liveStrings, 0)
        XCTAssertEqual(a.destroy(), 0)
    }

    func testClassAtomFastPathIsConsistentWithManyTokens() throws {
        let (a, _, e) = make()
        let l = JustTokenList(classOf: e)
        for i in 0..<200 { try l.add("c\(i)") }
        XCTAssertEqual(l.length, 200)
        for i in stride(from: 0, to: 200, by: 7) { XCTAssertTrue(l.contains("c\(i)")) }
        XCTAssertFalse(l.contains("c200"))
        try l.remove("c0", "c1")
        XCTAssertEqual(l.length, 198)
        try l.add("c5", "c5"); XCTAssertEqual(l.length, 198)
        _ = a
    }

    // MARK: hyperlink URL

    func testHyperlinkParts() {
        let base = WHATWGURL.parse("https://example.com/dir/page?x=1#h")!
        var u = JustHyperlinkURL("../a b?q=1#frag", base: base)!
        XCTAssertEqual(u.href, "https://example.com/a%20b?q=1#frag")
        XCTAssertEqual(u.get(.origin), "https://example.com")
        XCTAssertEqual(u.get(.protocol), "https:")
        XCTAssertEqual(u.get(.host), "example.com")
        XCTAssertEqual(u.get(.port), "")
        XCTAssertEqual(u.get(.pathname), "/a%20b")
        XCTAssertEqual(u.get(.search), "?q=1")
        XCTAssertEqual(u.get(.hash), "#frag")
        XCTAssertTrue(u.set(.port, "8080")); XCTAssertEqual(u.href, "https://example.com:8080/a%20b?q=1#frag")
        XCTAssertEqual(u.get(.origin), "https://example.com:8080")
        XCTAssertTrue(u.set(.port, "443")); XCTAssertEqual(u.get(.port), "")
        XCTAssertTrue(u.set(.hostname, "EXAMPLE.org")); XCTAssertEqual(u.get(.host), "example.org")
        XCTAssertTrue(u.set(.search, "z=2")); XCTAssertEqual(u.get(.search), "?z=2")
        XCTAssertTrue(u.set(.hash, "")); XCTAssertEqual(u.get(.hash), "")
        XCTAssertTrue(u.set(.username, "me")); XCTAssertEqual(u.href, "https://me@example.org/a%20b?z=2")
        XCTAssertTrue(u.set(.pathname, "/x/../y")); XCTAssertEqual(u.get(.pathname), "/y")
        XCTAssertFalse(u.set(.origin, "http://a")); XCTAssertFalse(u.set(.pathname, "/y"))
        XCTAssertTrue(u.set(.protocol, "http")); XCTAssertEqual(u.get(.protocol), "http:")
        XCTAssertFalse(u.set(.protocol, "mailto"))                 // special -> non-special refused
        // opaque path / no host
        var m = JustHyperlinkURL("mailto:a@b.c", base: base)!
        XCTAssertEqual(m.get(.origin), "null"); XCTAssertEqual(m.get(.pathname), "a@b.c"); XCTAssertEqual(m.get(.host), "")
        XCTAssertFalse(m.set(.pathname, "/x")); XCTAssertFalse(m.set(.port, "1"))
        // empty string resolves to the base, bad input fails
        XCTAssertEqual(JustHyperlinkURL("", base: base)!.href, "https://example.com/dir/page?x=1")
        XCTAssertNil(JustHyperlinkURL("http://[bad", base: base))
        XCTAssertNil(JustHyperlinkURL("rel", base: nil))
        XCTAssertEqual(JustHyperlinkURL("  https://A.com  ", base: nil)!.href, "https://a.com/")
    }

    func testHrefElementsAndReferrerPolicy() {
        XCTAssertTrue(["a", "area", "link", "base"].allSatisfy { JustHyperlinkURL.resolvesHref(tag: $0) })
        XCTAssertFalse(JustHyperlinkURL.resolvesHref(tag: "div"))
        XCTAssertEqual(JustHyperlinkURL.referrerPolicy("Strict-Origin"), "strict-origin")
        XCTAssertEqual(JustHyperlinkURL.referrerPolicy("bogus"), "")
        XCTAssertEqual(JustHyperlinkURL.referrerPolicy(nil), "")
    }
}
