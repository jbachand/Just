import XCTest
@testable import Just

/// `JustHostHTML.parseDocument(…, declarativeShadowRoots:)`: a `<template shadowrootmode>` in a document parse becomes
/// the host element's shadow root through `justAttachShadow` (HTML §13.2.6.4.1), or stays a template when off.
final class HostHTMLShadowTests: XCTestCase {
    private func parse(_ html: String, shadow: Bool) -> FakeNode {
        let d = FakeNode(.document)
        XCTAssertTrue(JustHostHTML.parseDocument(html, into: d, declarativeShadowRoots: shadow))
        return d
    }

    private func find(_ n: FakeNode, _ name: String) -> FakeNode? {
        if n.justKind == .element && n.localName == name { return n }
        for k in n.kids { if let f = find(k, name) { return f } }
        return nil
    }

    private let page = "<!DOCTYPE html><body><div id=host><template shadowrootmode=open shadowrootdelegatesfocus>"
        + "<b>inside</b><slot></slot></template><i>light</i></div><span><template shadowrootmode=closed><u>c</u></template></span>"

    func testDeclarativeShadowRootsAttach() throws {
        let d = parse(page, shadow: true)
        let host = try XCTUnwrap(find(d, "div"))
        let root = try XCTUnwrap(host.attachedRoot)
        XCTAssertEqual(root.shadowOptions?.open, true)
        XCTAssertEqual(root.shadowOptions?.delegatesFocus, true)
        XCTAssertEqual(root.shadowOptions?.declarative, true)
        XCTAssertEqual(root.kids.map(\.localName), ["b", "slot"])
        XCTAssertEqual(host.kids.map(\.localName), ["i"])           // the template is not in the light tree
        let closed = try XCTUnwrap(find(d, "span")?.attachedRoot)
        XCTAssertEqual(closed.shadowOptions?.open, false)
        XCTAssertEqual(closed.kids.map(\.localName), ["u"])
    }

    func testOffKeepsTheTemplate() throws {
        let d = parse(page, shadow: false)
        let host = try XCTUnwrap(find(d, "div"))
        XCTAssertNil(host.attachedRoot)
        XCTAssertEqual(host.kids.map(\.localName), ["template", "i"])
    }

    /// A host that refuses the root (here: an element that cannot host one) drops the template's contents, as a
    /// browser does when attachShadow fails during parsing.
    func testRefusedRootDropsTemplate() throws {
        let d = parse("<!DOCTYPE html><body><p><template shadowrootmode=open><b>x</b></template>t</p>", shadow: true)
        let p = try XCTUnwrap(find(d, "p"))
        XCTAssertNil(p.attachedRoot)
        XCTAssertNil(find(d, "b"))
    }
}
