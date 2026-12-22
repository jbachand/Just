// CloneTests (DOM-07): cloneNode / importNode / isEqualNode / isSameNode. Ports the clone, importNode, isSameNode and
// isEqualNode cases of JeffJS HTMLParsingConformance, DOMNodeInterfaceConformance and DOMBridgeRung15Conformance, plus
// clone record/identity checks (no MutationObserver record for a detached copy), shadow root and template contents.

import XCTest
@testable import Just

final class CloneTests: XCTestCase {
    let sink = JustSimpleAtomSink()
    var arena: JustArena!
    var m: JustMutator!
    var doc: JustNodeRef!

    override func setUp() {
        arena = JustArena.create(sink: sink)
        m = JustMutator(arena: arena)
        m.hub.installWillFree()
        doc = arena.createDocument()
    }
    override func tearDown() { m = nil; doc.release() }

    func make(_ tag: String, ns: UInt8 = JustNS.html) -> JustNodeRef {
        arena.createElement(tag: arena.atom(tag), ns: ns, ownerDocument: doc)
    }
    func el(_ tag: String, _ html: String? = nil) -> JustNodeRef {
        let e = make(tag)
        if let html { m.setInnerHTML(e, html) }
        return e
    }
    func text(_ s: String) -> JustNodeRef { arena.createText(s, ownerDocument: doc) }
    func str(_ s: JustDOMStr) -> String { let r = s.toString(); s.release(); return r }
    func inner(_ n: JustNodeRef) -> String { str(m.innerHTML(of: n)) }
    func outer(_ n: JustNodeRef) -> String { str(m.outerHTML(of: n)) }
    func clone(_ n: JustNodeRef, deep: Bool = true) -> JustNodeRef { try! m.cloneNode(n, deep: deep) }
    func err(_ body: () throws -> Void) -> String {
        do { try body(); return "none" } catch let e as JustDOMException { return e.name } catch { return "other" }
    }
    func tmpl(_ html: String) -> JustNodeRef {
        let t = make("template"); let f = arena.createFragment(ownerDocument: m.inertDocument(for: doc))
        arena.setTemplateContent(host: t, fragment: f); f.release(); m.setInnerHTML(t, html); return t
    }

    // MARK: cloneNode

    func testShallowAndDeepClone() {
        let d = el("div", "<p class=a id=x>t<b>u</b></p>")
        let c = clone(d)
        XCTAssertEqual(inner(c), "<p class=\"a\" id=\"x\">t<b>u</b></p>")
        XCTAssertNil(c.parent)
        XCTAssertNotEqual(c, d)
        XCTAssertNotEqual(c.firstChild, d.firstChild)
        XCTAssertTrue(c.firstChild!.has(JustNodeFlag.hasID))
        XCTAssertEqual(c.ownerDocument.map { $0 == doc }, true)
        XCTAssertEqual(clone(d, deep: false).childCount, 0)
        XCTAssertEqual(outer(clone(d, deep: false)), "<div></div>")
    }

    func testCloneKeepsAttributeSourceThenAppendOrder() {
        let d = el("div", "<p z=\"1\" a=\"2\" m=\"3\"></p>")
        let p = d.firstChild!
        m.setAttribute(p, name: "b", value: "4"); m.removeAttribute(p, name: "a"); m.setAttribute(p, name: "a", value: "5")
        XCTAssertEqual(outer(clone(p, deep: false)), "<p z=\"1\" m=\"3\" b=\"4\" a=\"5\"></p>")
    }

    func testCloneDoesNotAliasAttributeOrCharacterData() {
        let p = el("p", "abc")
        m.setAttribute(p, name: "title", value: "t")
        let c = clone(p)
        m.setAttribute(c, name: "title", value: "changed")
        m.appendData(c.firstChild!, "XYZ")
        XCTAssertEqual(outer(p), "<p title=\"t\">abc</p>")
        XCTAssertEqual(outer(c), "<p title=\"changed\">abcXYZ</p>")
    }

    func testCloneRecordsNothingAndSourceUnchanged() {
        let d = el("div", "<i></i>")
        let mo = m.hub.makeObserver { _, _ in }
        var i = JustMutationObserverInit(); i.childList = true; i.subtree = true; i.attributes = true; i.characterData = true
        try! mo.observe(d, i)
        let c = clone(d)
        m.setAttribute(c, name: "q", value: "1")
        XCTAssertEqual(mo.takeRecords().count, 0)
        XCTAssertEqual(outer(d), "<div><i></i></div>")
    }

    func testCloneOfEveryNodeType() {
        let t = clone(text("hi")); XCTAssertEqual(t.data!.toString(), "hi"); XCTAssertTrue(t.isText)
        let cm = clone(arena.createComment("c", ownerDocument: doc)); XCTAssertEqual(cm.data!.toString(), "c")
        let f = arena.createFragment(ownerDocument: doc); arena.appendChild(f, make("b"))
        let fc = clone(f); XCTAssertTrue(fc.isFragment); XCTAssertEqual(fc.childCount, 1)
        let a = arena.string("html"), b = arena.string("p"), c = arena.string("s")
        let dt = arena.createDoctype(name: a, publicId: b, systemId: c, ownerDocument: doc)
        a.release(); b.release(); c.release()
        let dc = clone(dt)
        XCTAssertTrue(dc.isDocumentType)
        XCTAssertEqual(dc.attribute(arena.wk.name)!.toString(), "html")
        XCTAssertEqual(dc.attribute(arena.wk.publicId)!.toString(), "p")
        XCTAssertEqual(dc.attribute(arena.wk.systemId)!.toString(), "s")
    }

    func testCloneDocumentOwnsItsChildren() {
        let d = JustHTMLParser.parse(arena: arena, "<!DOCTYPE html><html><body><p id=a>x")
        let c = clone(d)
        XCTAssertTrue(c.isDocument)
        XCTAssertNotEqual(c, d)
        XCTAssertEqual(inner(c), inner(d))
        XCTAssertEqual(c.quirksMode, d.quirksMode)
        XCTAssertTrue(m.isEqualNode(c, d))
        XCTAssertEqual(c.firstChild!.nextSibling!.ownerDocument.map { $0 == c }, true)
        XCTAssertTrue(c.isConnected)
        c.release(); d.release()
    }

    func testShadowRootCannotBeCloned() {
        let sr = arena.createShadowRoot(ownerDocument: doc)
        XCTAssertEqual(err { _ = try m.cloneNode(sr, deep: true) }, "NotSupportedError")
        XCTAssertEqual(err { _ = try m.importNode(sr, into: doc, deep: true) }, "NotSupportedError")
        XCTAssertEqual(err { _ = try m.importNode(doc, into: doc, deep: true) }, "NotSupportedError")
    }

    func testDeepCloneIsIterative() {
        let root = make("div")
        var cur = root
        for _ in 0..<50_000 { let c = make("b"); arena.appendChild(cur, c); c.release(); cur = c }
        let c = clone(root)
        XCTAssertTrue(m.isEqualNode(root, c))
        XCTAssertEqual(c.childCount, 1)
    }

    func testFlagsAndInterfaceCopied() {
        let s = make("script"); s.set(JustNodeFlag.scriptAlreadyStarted, true); s.ifaceID = 77
        let c = clone(s, deep: false)
        XCTAssertTrue(c.has(JustNodeFlag.scriptAlreadyStarted))
        XCTAssertEqual(c.ifaceID, 77)
        let i = make("input"); i.set(JustNodeFlag.dirtyValue, true)
        XCTAssertTrue(clone(i).has(JustNodeFlag.dirtyValue))
    }

    func testOnClonedHookSeesEveryPair() {
        let d = el("div", "<p>t</p>")
        var n = 0
        let c = try! m.cloneNode(d, deep: true) { src, copy in n += 1; XCTAssertEqual(src.type, copy.type) }
        XCTAssertEqual(n, 3)
        c.release()
    }

    func testForeignNamespaceCaseSurvivesClone() {
        let d = el("div", "<svg viewBox=\"0 0 1 1\"><foreignObject><linearGradient></linearGradient></foreignObject></svg>")
        let c = clone(d)
        XCTAssertEqual(inner(c), inner(d))
        XCTAssertEqual(c.firstChild!.ns, JustNS.svg)
    }

    // MARK: template contents

    func testTemplateCloneCarriesContentsWhenDeep() {
        let d = el("div", "<template><td>a</td></template>")
        let t = d.firstChild!
        let c = clone(t)
        XCTAssertEqual(outer(t), "<template><td>a</td></template>")
        XCTAssertEqual(inner(c), "<td>a</td>")
        XCTAssertNotEqual(c.templateContent!.firstChild, t.templateContent!.firstChild)
        XCTAssertNotEqual(c.templateContent, t.templateContent)
        XCTAssertEqual(inner(clone(t, deep: false)), "")
        XCTAssertNotNil(clone(t, deep: false).templateContent)
        XCTAssertTrue(m.isInert(c.templateContent!))
        XCTAssertEqual(c.templateContent!.ownerDocument, t.templateContent!.ownerDocument)
        // nested templates
        let n = tmpl("<template><i>x</i></template>")
        XCTAssertEqual(inner(clone(n)), "<template><i>x</i></template>")
    }

    // MARK: shadow roots

    func testClonableShadowRootIsClonedEvenShallow() {
        let h = el("div", "<i>light</i>")
        let sh = JustShadow(arena: arena)
        guard case .ok(let sr) = sh.attachShadow(host: h, options: JustShadowOptions(open: true, clonable: true, serializable: true)) else { return XCTFail() }
        m.setInnerHTML(sr, "<b>in</b>")
        for deep in [true, false] {
            let c = clone(h, deep: deep)
            let csr = c.shadowRoot
            XCTAssertNotNil(csr)
            XCTAssertNotEqual(csr, sr)
            XCTAssertEqual(csr!.shadowHost, c)
            XCTAssertTrue(JustShadow.isOpen(csr!)); XCTAssertTrue(JustShadow.isClonable(csr!)); XCTAssertTrue(JustShadow.isSerializable(csr!))
            XCTAssertEqual(str(m.getHTML(of: c, options: JustSerializeOptions(serializableShadowRoots: true))),
                           "<template shadowrootmode=\"open\" shadowrootclonable=\"\" shadowrootserializable=\"\"><b>in</b></template>" + (deep ? "<i>light</i>" : ""))
        }
    }

    func testNonClonableShadowRootIsNotCloned() {
        let h = el("div")
        let sh = JustShadow(arena: arena)
        guard case .ok = sh.attachShadow(host: h, options: JustShadowOptions(open: true)) else { return XCTFail() }
        XCTAssertNil(clone(h).shadowRoot)
    }

    // MARK: importNode

    func testImportNodeSetsOwnerDocument() {
        let d2 = arena.createDocument()
        let n = el("div", "<p><b></b></p>")
        let imp = try! m.importNode(n, into: d2, deep: true)
        var x: JustNodeRef? = imp
        while let c = x { XCTAssertEqual(c.ownerDocument.map { $0 == d2 }, true); x = c.nextInPreOrder(root: imp) }
        XCTAssertEqual(n.ownerDocument.map { $0 == doc }, true)         // the source is untouched
        let shallow = try! m.importNode(el("i"), into: d2, deep: false)
        XCTAssertEqual(shallow.ownerDocument.map { $0 == d2 }, true)
        // template contents of an imported template live in d2's inert document
        let t = try! m.importNode(tmpl("<td>a</td>"), into: d2, deep: true)
        XCTAssertEqual(inner(t), "<td>a</td>")
        XCTAssertEqual(t.templateContent!.ownerDocument.map { $0 == m.inertDocument(for: d2) }, true)
        d2.release()
    }

    // MARK: isSameNode / isEqualNode

    func testIsSameNode() {
        let d = el("div")
        XCTAssertTrue(m.isSameNode(d, d))
        XCTAssertFalse(m.isSameNode(d, clone(d)))
        XCTAssertFalse(m.isSameNode(d, nil))
        XCTAssertTrue(m.isSameNode(doc, doc))
    }

    func testIsEqualNodeAttributesUnorderedValuesAndChildrenMatter() {
        func p(_ attrs: [(String, String)], _ t: String? = nil) -> JustNodeRef {
            let e = make("p")
            for (k, v) in attrs { m.setAttribute(e, name: k, value: v) }
            if let t { arena.appendChild(e, text(t)) }
            return e
        }
        let a = p([("x", "1"), ("y", "2")], "t"), b = p([("y", "2"), ("x", "1")], "t")
        XCTAssertTrue(m.isEqualNode(a, b)); XCTAssertTrue(m.isEqualNode(b, a))
        XCTAssertFalse(m.isEqualNode(a, p([("x", "1"), ("y", "3")], "t")))
        XCTAssertFalse(m.isEqualNode(a, p([("x", "1")], "t")))
        XCTAssertFalse(m.isEqualNode(a, p([("x", "1"), ("y", "2")], "u")))
        XCTAssertFalse(m.isEqualNode(a, p([("x", "1"), ("y", "2")])))
        XCTAssertTrue(m.isEqualNode(a, clone(a)))
        XCTAssertFalse(m.isEqualNode(a, nil))
    }

    func testIsEqualNodeTypeNameNamespaceDataStructure() {
        XCTAssertTrue(m.isEqualNode(text("q"), text("q")))
        XCTAssertFalse(m.isEqualNode(text("q"), text("r")))
        XCTAssertFalse(m.isEqualNode(arena.createComment("q", ownerDocument: doc), text("q")))
        XCTAssertTrue(m.isEqualNode(arena.createComment("q", ownerDocument: doc), arena.createComment("q", ownerDocument: doc)))
        XCTAssertFalse(m.isEqualNode(make("div"), make("span")))
        XCTAssertFalse(m.isEqualNode(make("g", ns: JustNS.svg), make("g")))
        XCTAssertTrue(m.isEqualNode(make("g", ns: JustNS.svg), make("g", ns: JustNS.svg)))
        let x = el("div", "<ul><li>a</li><li>b<i>c</i></li></ul>"), y = el("div", "<ul><li>a</li><li>b<i>c</i></li></ul>")
        let z = el("div", "<ul><li>a</li><li>b<i>C</i></li></ul>"), w = el("div", "<ul><li>a</li><li>b<i>c</i></li><li></li></ul>")
        XCTAssertTrue(m.isEqualNode(x, y)); XCTAssertFalse(m.isEqualNode(x, z)); XCTAssertFalse(m.isEqualNode(x, w))
        XCTAssertFalse(m.isEqualNode(x, x.firstChild!))
    }

    func testIsEqualNodeFragmentsAndDocuments() {
        let f = arena.createFragment(ownerDocument: doc), g = arena.createFragment(ownerDocument: doc), h = arena.createFragment(ownerDocument: doc)
        arena.appendChild(f, make("b")); arena.appendChild(g, make("b"))
        XCTAssertTrue(m.isEqualNode(f, g)); XCTAssertFalse(m.isEqualNode(f, h)); XCTAssertFalse(m.isEqualNode(f, make("b")))
        XCTAssertTrue(m.isEqualNode(doc, doc)); XCTAssertFalse(m.isEqualNode(doc, make("body")))
    }

    func testIsEqualNodeDoctypesAndForeignAttributes() {
        func dt(_ n: String, _ p: String, _ s: String) -> JustNodeRef {
            let a = arena.string(n), b = arena.string(p), c = arena.string(s); defer { a.release(); b.release(); c.release() }
            return arena.createDoctype(name: a, publicId: b, systemId: c, ownerDocument: doc)
        }
        XCTAssertTrue(m.isEqualNode(dt("html", "p", "s"), dt("html", "p", "s")))
        XCTAssertFalse(m.isEqualNode(dt("html", "p", "s"), dt("html", "p", "t")))
        XCTAssertFalse(m.isEqualNode(dt("html", "p", "s"), dt("htm", "p", "s")))
        let a = el("div", "<svg xlink:href=\"u\"></svg>"), b = el("div", "<svg xlink:href=\"u\"></svg>"), c = el("div", "<svg href=\"u\"></svg>")
        XCTAssertTrue(m.isEqualNode(a, b)); XCTAssertFalse(m.isEqualNode(a, c))
    }

    // MARK: ownership

    func testCloneAndEqualityLeakNothing() {
        let base = arena.liveNodes
        let d = el("div", "<p class=a>t<b>u</b></p><template><td>1</td></template>")
        let h = el("div", "<i></i>")
        let sh = JustShadow(arena: arena)
        _ = sh.attachShadow(host: h, options: JustShadowOptions(open: true, clonable: true))
        for _ in 0..<3 {
            let c = clone(d); XCTAssertTrue(m.isEqualNode(c, d)); c.release()
            let c2 = clone(h); c2.release()
        }
        d.release(); h.release()
        XCTAssertEqual(arena.liveNodes, base + 0 + inertAllocated())
    }

    /// The inert template document created for the fixtures (kept alive by the mutator).
    func inertAllocated() -> Int { 1 }
}
