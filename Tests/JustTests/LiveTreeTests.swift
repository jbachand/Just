import XCTest
import Foundation
import Just

/// `JustLiveTree` (API/LiveTree.swift): the arena as a live, locked tree an embedder renders directly. Public API
/// only (plain `import Just`).
final class LiveTreeTests: XCTestCase {

    private let page = """
        <!DOCTYPE html><html lang="EN"><head><title>t</title></head><body class="b  x b">\
        <div id="a" data-k="v" class="one two">hi<!--c--><span>s</span></div>\
        <svg viewBox="0 0 10 10"><linearGradient id="g"/></svg>\
        <template id="tp"><p>in template</p></template>\
        <div id="host"><template shadowrootmode="open"><b>inside</b><slot></slot><slot name="n"></slot></template>\
        <i>light</i><u slot="n">named</u></div>\
        </body></html>
        """

    private func parsed() -> (JustLiveTree, JustLiveID) {
        let t = JustLiveTree()
        let d = t.parseDocument(page)
        return (t, d)
    }

    private func body(_ t: JustLiveTree) -> JustLiveID {
        t.querySelector(t.document, "body")!
    }

    // MARK: parse and reads

    func testParseDocumentReads() throws {
        let (t, d) = parsed()
        XCTAssertEqual(t.document, d)
        XCTAssertEqual(t.nodeType(d), .document)
        XCTAssertEqual(t.quirksMode(d), .noQuirks)
        let dt = try XCTUnwrap(t.doctype(d))
        XCTAssertEqual(t.nodeType(dt), .documentType)
        XCTAssertEqual(t.doctypeName(dt), "html")
        XCTAssertEqual(t.doctypePublicId(dt), "")
        let kids = t.children(d)
        XCTAssertEqual(kids.count, 2)
        XCTAssertEqual(kids.first, dt)
        let html = kids[1]
        XCTAssertEqual(t.localName(html), "html")
        XCTAssertEqual(t.namespaceURI(html), "http://www.w3.org/1999/xhtml")
        XCTAssertEqual(t.parent(html), d)
        XCTAssertEqual(t.ownerDocument(html), d)
        XCTAssertNil(t.ownerDocument(d))
        XCTAssertTrue(t.isConnected(html))
        XCTAssertEqual(t.childElements(html).map { t.localName($0) }, ["head", "body"])
        XCTAssertEqual(t.language(html), "en")

        let a = try XCTUnwrap(t.querySelector(d, "#a"))
        XCTAssertEqual(t.attributes(a).map(\.name), ["id", "data-k", "class"])
        XCTAssertEqual(t.attribute(a, "data-k"), "v")
        XCTAssertTrue(t.hasAttribute(a, "id"))
        XCTAssertFalse(t.hasAttribute(a, "nope"))
        XCTAssertNil(t.attribute(a, "never-interned-name-xyz"))
        XCTAssertEqual(t.idAttribute(a), "a")
        XCTAssertEqual(t.classNames(a), ["one", "two"])
        XCTAssertTrue(t.hasClass(a, "two"))
        XCTAssertFalse(t.hasClass(a, "three"))
        XCTAssertEqual(t.classNames(body(t)), ["b", "x"])
        XCTAssertEqual(t.language(a), "en")              // inherited
        XCTAssertEqual(t.childCount(a), 3)
        let text = try XCTUnwrap(t.firstChild(a))
        XCTAssertEqual(t.nodeType(text), .text)
        XCTAssertEqual(t.data(text), "hi")
        XCTAssertNil(t.localName(text))
        let comment = try XCTUnwrap(t.nextSibling(text))
        XCTAssertEqual(t.nodeType(comment), .comment)
        XCTAssertEqual(t.data(comment), "c")
        XCTAssertEqual(t.previousSibling(comment), text)
        let span = try XCTUnwrap(t.lastChild(a))
        XCTAssertEqual(t.elementSibling(text, forward: true), span)
        XCTAssertEqual(t.sibling(span, offset: -2), text)
        XCTAssertEqual(t.textContent(a), "his")
        XCTAssertEqual(t.descendantText(a, skippingElementsNamed: ["span"]), "hi")
        XCTAssertNil(t.textContent(d))
        XCTAssertEqual(t.siblingPosition(span)?.index, 2)
        XCTAssertEqual(t.siblingPosition(span)?.elementIndex, 0)
        XCTAssertEqual(t.siblingPosition(span)?.elementCount, 1)
        XCTAssertEqual(t.elementByID("a", in: d), a)

        // Foreign content keeps authored case; lookups can ignore ASCII case.
        let svg = try XCTUnwrap(t.querySelector(d, "svg"))
        XCTAssertEqual(t.namespaceURI(svg), "http://www.w3.org/2000/svg")
        XCTAssertFalse(t.isHTMLElement(svg))
        XCTAssertEqual(t.attributes(svg).map(\.name), ["viewBox"])
        XCTAssertNil(t.attribute(svg, "viewbox"))
        XCTAssertEqual(t.attribute(svg, "viewbox", ignoringASCIICase: true), "0 0 10 10")
        let grad = try XCTUnwrap(t.firstChild(svg))
        XCTAssertEqual(t.localName(grad), "linearGradient")
        XCTAssertEqual(t.lowercasedLocalName(grad), "lineargradient")

        // Template contents are not children.
        let tp = try XCTUnwrap(t.querySelector(d, "#tp"))
        XCTAssertEqual(t.childCount(tp), 0)
        let content = try XCTUnwrap(t.templateContent(tp))
        XCTAssertEqual(t.nodeType(content), .documentFragment)
        XCTAssertEqual(t.textContent(content), "in template")

        XCTAssertTrue(t.innerHTML(a).hasPrefix("hi<!--c--><span>s</span>"))
        XCTAssertEqual(t.outerHTML(span), "<span>s</span>")
    }

    func testQuirksAndFragments() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<p>no doctype")
        XCTAssertEqual(t.quirksMode(d), .quirks)
        let p = try XCTUnwrap(t.querySelector(d, "p"))
        let frag = t.parseFragment("<li>a</li><li>b</li>", context: p)
        XCTAssertEqual(t.nodeType(frag), .documentFragment)
        XCTAssertTrue(t.isHeld(frag))
        XCTAssertEqual(t.children(frag).count, 2)
        let lis = t.children(frag)
        XCTAssertTrue(t.appendChild(frag, to: p))
        XCTAssertEqual(t.children(p).suffix(2), ArraySlice(lis))
        XCTAssertEqual(t.childCount(frag), 0)
        for li in lis { XCTAssertFalse(t.isHeld(li)); XCTAssertEqual(t.parent(li), p) }
        let free = t.parseFragment("<td>x</td>", contextLocalName: "tr")
        XCTAssertEqual(t.children(free).map { t.localName($0) }, ["td"])
    }

    // MARK: shadow DOM and the flat tree

    func testDeclarativeShadowRootAndFlatTree() throws {
        let (t, d) = parsed()
        XCTAssertTrue(JustLiveTree.anyShadowRoots)
        let host = try XCTUnwrap(t.querySelector(d, "#host"))
        let root = try XCTUnwrap(t.shadowRoot(host))
        XCTAssertEqual(t.nodeType(root), .shadowRoot)
        XCTAssertEqual(t.nodeType(root).domNodeType, 11)
        let info = try XCTUnwrap(t.shadowInfo(root))
        XCTAssertEqual(info.host, host)
        XCTAssertTrue(info.open)
        XCTAssertTrue(info.declarative)
        XCTAssertNil(t.parent(root))
        XCTAssertEqual(t.parent(root, crossingShadowRoot: true), host)
        XCTAssertEqual(t.shadowHost(root), host)
        XCTAssertEqual(t.children(host).map { t.localName($0) }, ["i", "u"])
        let slots = t.querySelectorAll(root, "slot")
        XCTAssertEqual(slots.count, 2)
        let i = t.children(host)[0], u = t.children(host)[1]
        XCTAssertEqual(t.assignedNodes(slots[0]), [i])
        XCTAssertEqual(t.assignedNodes(slots[1]), [u])
        XCTAssertEqual(t.assignedSlot(u), slots[1])
        XCTAssertEqual(t.flatTreeChildren(host).map { t.localName($0) }, ["b", "slot", "slot"])
        XCTAssertEqual(t.flatTreeChildren(slots[0]), [i])
        XCTAssertEqual(t.flatTreeParent(i), slots[0])
        XCTAssertFalse(t.isUnslottedLightChild(i))
        XCTAssertEqual(t.root(slots[0]), root)
        XCTAssertEqual(t.root(slots[0], composed: true), d)
        XCTAssertTrue(t.isConnected(slots[0]))

        // A light child no slot takes.
        let extra = t.createElement("em")
        t.setAttribute(extra, "slot", "missing")
        XCTAssertTrue(t.appendChild(extra, to: host))
        XCTAssertTrue(t.isUnslottedLightChild(extra))
        XCTAssertNil(t.flatTreeParent(extra))

        // attachShadow on a fresh host; a second attach is refused.
        let h2 = t.createElement("section")
        XCTAssertTrue(t.appendChild(h2, to: body(t)))
        let r2 = try XCTUnwrap(t.attachShadow(h2, JustShadowOptions(open: false, manualAssignment: true)))
        XCTAssertEqual(t.shadowInfo(r2)?.open, false)
        XCTAssertNil(t.attachShadow(h2, JustShadowOptions(open: true)))
        XCTAssertNil(t.attachShadow(t.createElement("img"), JustShadowOptions(open: true)))
        let s = t.createElement("slot")
        XCTAssertTrue(t.appendChild(s, to: r2))
        let light = t.createText("L")
        XCTAssertTrue(t.appendChild(light, to: h2))
        XCTAssertEqual(t.assignedNodes(s), [])          // manual: nothing until assign
        t.assignSlot(s, [light])
        XCTAssertEqual(t.assignedNodes(s), [light])
        XCTAssertEqual(t.flatTreeChildren(s), [light])
    }

    // MARK: mutations

    func testMutationsAndVersion() throws {
        let (t, d) = parsed()
        let b = body(t)
        let v0 = t.version, e0 = JustLiveTree.globalEpoch
        let el = t.createElement("ARTICLE")
        XCTAssertEqual(t.localName(el), "article")
        XCTAssertEqual(t.ownerDocument(el), d)
        XCTAssertGreaterThan(t.version, v0)
        XCTAssertGreaterThan(JustLiveTree.globalEpoch, e0)
        XCTAssertTrue(t.isHeld(el))
        XCTAssertFalse(t.isConnected(el))
        t.setAttribute(el, "Data-X", "1")
        XCTAssertEqual(t.attributes(el).map(\.name), ["data-x"])
        t.setAttribute(el, "camelCase", "2", preservingCase: true)
        XCTAssertEqual(t.attribute(el, "camelCase"), "2")
        XCTAssertTrue(t.removeAttribute(el, "camelCase", preservingCase: true))
        XCTAssertFalse(t.removeAttribute(el, "absent"))
        XCTAssertTrue(t.appendChild(el, to: b))
        XCTAssertFalse(t.isHeld(el))
        XCTAssertTrue(t.isConnected(el))
        XCTAssertEqual(t.lastChild(b), el)

        let first = t.createElement("h1")
        let a = try XCTUnwrap(t.querySelector(d, "#a"))
        XCTAssertTrue(t.insert(first, into: b, before: a))
        XCTAssertEqual(t.nextSibling(first), a)
        XCTAssertEqual(t.siblingPosition(a)?.index, 1)          // cache refreshed after the write
        XCTAssertFalse(t.insert(b, into: first))                // an ancestor into its descendant: refused
        XCTAssertFalse(t.insert(t.createText("x"), into: d))   // text under a document: refused

        // remove holds by default; the node stays usable and re-insertable.
        t.remove(a)
        XCTAssertTrue(t.isAlive(a))
        XCTAssertTrue(t.isHeld(a))
        XCTAssertNil(t.parent(a))
        XCTAssertFalse(t.isConnected(a))
        XCTAssertNil(t.querySelector(d, "#a"))
        XCTAssertNil(t.elementByID("a", in: d))
        XCTAssertTrue(t.appendChild(a, to: b))
        XCTAssertFalse(t.isHeld(a))
        XCTAssertEqual(t.elementByID("a", in: d), a)

        // replaceChild: the old child becomes held.
        let rep = t.createElement("nav")
        XCTAssertTrue(t.replaceChild(first, with: rep, in: b))
        XCTAssertEqual(t.parent(rep), b)
        XCTAssertTrue(t.isHeld(first))
        XCTAssertFalse(t.isHeld(rep))

        // Character data and textContent.
        let txt = try XCTUnwrap(t.firstChild(a))
        t.setData(txt, "hello")
        XCTAssertEqual(t.data(txt), "hello")
        t.setTextContent(a, "only")
        XCTAssertFalse(t.isAlive(txt))                          // replaced children die (not held)
        XCTAssertEqual(t.childCount(a), 1)
        XCTAssertEqual(t.textContent(a), "only")
        t.setTextContent(a, "")
        XCTAssertEqual(t.childCount(a), 0)

        // innerHTML into the same arena.
        t.setInnerHTML(a, "<b class=k>1</b><i>2</i>")
        XCTAssertEqual(t.children(a).map { t.localName($0) }, ["b", "i"])
        XCTAssertEqual(t.classNames(t.children(a)[0]), ["k"])
        XCTAssertEqual(t.textContent(a), "12")

        // removeAllChildren with and without holds.
        let kids = t.children(a)
        t.removeAllChildren(a, hold: true)
        XCTAssertEqual(t.childCount(a), 0)
        for k in kids { XCTAssertTrue(t.isHeld(k)); XCTAssertNil(t.parent(k)) }
        XCTAssertGreaterThanOrEqual(t.releaseDetached(), kids.count)   // the kids and the replaced h1
        for k in kids { XCTAssertFalse(t.isAlive(k)) }

        // Script flags.
        let sc = t.createElement("script")
        XCTAssertTrue(t.scriptNonBlocking(sc))
        XCTAssertFalse(t.scriptAlreadyStarted(sc))
        t.setScriptAlreadyStarted(sc, true)
        XCTAssertTrue(t.scriptAlreadyStarted(sc))
        t.setQuirksMode(d, .limitedQuirks)
        XCTAssertEqual(t.quirksMode(d), .limitedQuirks)

        // Foreign elements.
        let circle = t.createElement("circle", namespaceURI: "http://www.w3.org/2000/svg")
        t.setAttribute(circle, "pathLength", "3")
        XCTAssertEqual(t.attributes(circle).map(\.name), ["pathLength"])
        let custom = t.createElement("Thing", namespaceURI: "urn:x")
        XCTAssertEqual(t.localName(custom), "Thing")
        XCTAssertEqual(t.namespaceURI(custom), "urn:x")
    }

    // MARK: dead handles and retention

    func testDeadHandlesAnswerEmpty() throws {
        let t = JustLiveTree()
        _ = t.parseDocument("<body><div id=x class=c lang=fr>t<p>p</p></div></body>")
        let x = try XCTUnwrap(t.querySelector(t.document, "#x"))
        let p = try XCTUnwrap(t.querySelector(x, "p"))
        t.remove(x, hold: false)
        for id in [x, p] {
            XCTAssertFalse(t.isAlive(id))
            XCTAssertEqual(t.nodeType(id), .none)
            XCTAssertNil(t.localName(id))
            XCTAssertNil(t.parent(id))
            XCTAssertNil(t.firstChild(id))
            XCTAssertEqual(t.children(id), [])
            XCTAssertEqual(t.childCount(id), 0)
            XCTAssertEqual(t.attributes(id).count, 0)
            XCTAssertNil(t.attribute(id, "id"))
            XCTAssertEqual(t.classNames(id), [])
            XCTAssertFalse(t.hasClass(id, "c"))
            XCTAssertNil(t.textContent(id))
            XCTAssertEqual(t.descendantText(id), "")
            XCTAssertNil(t.language(id))
            XCTAssertNil(t.siblingPosition(id))
            XCTAssertNil(t.shadowRoot(id))
            XCTAssertFalse(t.isConnected(id))
            XCTAssertEqual(t.outerHTML(id), "")
            XCTAssertEqual(t.matches(id, "div"), false)
            XCTAssertNil(t.closest(id, "body"))
            XCTAssertEqual(t.querySelectorAll(id, "*"), [])
            // Writes to a dead handle are ignored.
            t.setAttribute(id, "a", "b")
            t.setTextContent(id, "zzz")
            XCTAssertFalse(t.appendChild(id, to: t.document))
            t.remove(id)
            t.release(id)
        }
        XCTAssertEqual(t.nodeType(.none), .none)

        // A freed slot is reused with a new generation: the old handle never resolves to the new node.
        let c1 = t.createComment("one")
        t.release(c1)
        XCTAssertFalse(t.isAlive(c1))
        let c2 = t.createComment("two")
        XCTAssertNotEqual(c1, c2)
        if c1.index == c2.index { XCTAssertNotEqual(c1.generation, c2.generation) }
        XCTAssertNil(t.data(c1))
        XCTAssertEqual(t.data(c2), "two")
    }

    func testRetentionRules() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<body></body>")
        let base = t.liveNodeCount
        let held = t.heldCount                                 // the document
        let div = t.createElement("div"), span = t.createElement("span"), txt = t.createText("x")
        XCTAssertTrue(t.appendChild(span, to: div))            // span: hold -> tree edge
        XCTAssertTrue(t.appendChild(txt, to: span))
        XCTAssertEqual(t.heldCount, held + 1)                  // only the detached top
        XCTAssertEqual(t.releaseDetached(), 1)
        XCTAssertFalse(t.isAlive(div)); XCTAssertFalse(t.isAlive(span)); XCTAssertFalse(t.isAlive(txt))
        XCTAssertEqual(t.liveNodeCount, base)
        XCTAssertTrue(t.isAlive(d))                            // the document is never swept
        // A new document releases the old one.
        let b = try XCTUnwrap(t.querySelector(d, "body"))
        let d2 = t.parseDocument("<p>second</p>")
        XCTAssertFalse(t.isAlive(d)); XCTAssertFalse(t.isAlive(b))
        XCTAssertEqual(t.document, d2)
        // A node removed from the old document survives it while held.
        let p = try XCTUnwrap(t.querySelector(d2, "p"))
        t.remove(p)
        _ = t.parseDocument("<i></i>")
        XCTAssertTrue(t.isAlive(p))
        XCTAssertEqual(t.textContent(p), "second")
        t.release(p)
        XCTAssertFalse(t.isAlive(p))
    }

    // MARK: synthetic links

    func testSyntheticLinksLeaveTheTreeAlone() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<table><tr><td>1</td><td>2</td></tr></table>")
        let tr = try XCTUnwrap(t.querySelector(d, "tr"))
        let tds = t.children(tr)
        let cell = t.createElement("-rn-anonymous-cell", preservingCase: true)
        let v0 = t.version, e0 = JustLiveTree.globalEpoch
        t.setSyntheticParent(cell, tr)
        t.setSyntheticChildren(cell, tds)
        XCTAssertEqual(t.version, v0)                           // the tree did not change
        XCTAssertGreaterThan(JustLiveTree.globalEpoch, e0)      // the cache stamp moved
        XCTAssertNil(t.parent(cell))
        XCTAssertEqual(t.children(cell), [])
        XCTAssertEqual(t.children(tr), tds)
        for td in tds { XCTAssertEqual(t.parent(td), tr) }
        XCTAssertEqual(t.linkedParent(cell), tr)
        XCTAssertEqual(t.linkedChildren(cell), tds)
        XCTAssertEqual(t.linkedChildren(tr), tds)
        XCTAssertTrue(t.hasSyntheticLinks(cell))
        // Linked nodes survive the sweep; a link to no parent reads as such.
        let box = t.createElement("b")
        t.setSyntheticParent(box, nil)
        XCTAssertEqual(t.syntheticParent(box), .some(nil))
        XCTAssertNil(t.syntheticParent(tr))
        _ = t.releaseDetached()
        XCTAssertTrue(t.isAlive(cell)); XCTAssertTrue(t.isAlive(box))
        // A dead target reads as absent.
        t.remove(tds[0], hold: false)
        XCTAssertEqual(t.linkedChildren(cell), [tds[1]])
        t.release(cell)
        XCTAssertFalse(t.isAlive(cell))
        XCTAssertNil(t.linkedParent(cell))
    }

    /// Synthetic links are per node: a node without one reads its real links while others have them, and
    /// clearing the links of a node restores its real parent and children.
    func testSyntheticLinksArePerNode() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<div id=a><p>1</p><p>2</p></div><div id=b><i>3</i></div>")
        let a = try XCTUnwrap(t.querySelector(d, "#a")), b = try XCTUnwrap(t.querySelector(d, "#b"))
        let ps = t.children(a), i = try XCTUnwrap(t.firstChild(b))
        let body = try XCTUnwrap(t.parent(a))
        t.setSyntheticParent(ps[0], b)
        t.setSyntheticChildren(a, [ps[1]])
        XCTAssertEqual(t.linkedParent(ps[0]), b)
        XCTAssertEqual(t.linkedParent(ps[1]), a)          // no link of its own: the real parent
        XCTAssertEqual(t.linkedParent(i), b)
        XCTAssertEqual(t.linkedParent(a), body)
        XCTAssertEqual(t.linkedChildren(a), [ps[1]])
        XCTAssertEqual(t.linkedChildren(b), [i])          // no list of its own: the real children
        XCTAssertEqual(t.linkedChildCount(b), 1)
        XCTAssertNil(t.syntheticChildren(b)); XCTAssertNil(t.syntheticParent(ps[1]))
        XCTAssertFalse(t.hasSyntheticLinks(b)); XCTAssertTrue(t.hasSyntheticLinks(ps[0]))
        var seen: [JustLiveID] = []
        t.forEachLinkedChild(a) { seen.append($0) }
        XCTAssertEqual(seen, [ps[1]])
        t.clearSyntheticLinks(ps[0]); t.clearSyntheticLinks(a)
        XCTAssertEqual(t.linkedParent(ps[0]), a)
        XCTAssertEqual(t.linkedChildren(a), ps)
        XCTAssertFalse(t.hasSyntheticLinks(ps[0])); XCTAssertFalse(t.hasSyntheticLinks(a))
        // A node set again after a clear is linked again.
        t.setSyntheticParent(ps[0], nil)
        XCTAssertNil(t.linkedParent(ps[0]))
        XCTAssertEqual(t.syntheticParent(ps[0]), .some(nil))
    }

    /// Descendant text: one Text child, several pieces, Latin-1 above ASCII, UTF-16, skipped elements, a split pair.
    func testDescendantTextPieces() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<p id=a>caf\u{E9} \u{1F600}</p><p id=b>x<b>y</b><script>s</script>z\u{E9}</p><p id=c></p>")
        let a = try XCTUnwrap(t.querySelector(d, "#a")), b = try XCTUnwrap(t.querySelector(d, "#b"))
        XCTAssertEqual(t.textContent(a), "caf\u{E9} \u{1F600}")
        XCTAssertEqual(t.descendantText(b), "xysz\u{E9}")
        XCTAssertEqual(t.descendantText(b, skippingElementsNamed: ["script"]), "xyz\u{E9}")
        XCTAssertEqual(t.descendantText(try XCTUnwrap(t.querySelector(d, "#c"))), "")
        let c = try XCTUnwrap(t.querySelector(d, "#c"))
        t.appendChild(t.createText("\u{E9}"), to: c)
        t.appendChild(t.createText("\u{1F600}"), to: c)
        t.appendChild(t.createText("!"), to: c)
        XCTAssertEqual(t.textContent(c), "\u{E9}\u{1F600}!")
    }

    /// `idAttribute` follows every `id` write (answered from the interned atom when non-empty).
    func testIDAttributeFollowsWrites() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<div id=first></div><p id=''></p><i></i>")
        let div = try XCTUnwrap(t.querySelector(d, "div"))
        XCTAssertEqual(t.idAttribute(div), "first")
        t.setAttribute(div, "id", "second")
        XCTAssertEqual(t.idAttribute(div), "second")
        t.setAttribute(div, "id", "")
        XCTAssertEqual(t.idAttribute(div), "")
        t.setAttribute(div, "id", "x-\u{1F600}")
        XCTAssertEqual(t.idAttribute(div), "x-\u{1F600}")
        _ = t.removeAttribute(div, "id")
        XCTAssertNil(t.idAttribute(div))
        XCTAssertEqual(t.idAttribute(try XCTUnwrap(t.querySelector(d, "p"))), "")
        XCTAssertNil(t.idAttribute(try XCTUnwrap(t.querySelector(d, "i"))))
        XCTAssertNil(t.idAttribute(d))
    }

    /// `attributeVersion` moves on attribute writes only; class tokens follow attribute writes across other writes.
    func testAttributeVersionMovesOnAttributeWritesOnly() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<div id=a class='x y'><p>t</p></div>")
        let a = try XCTUnwrap(t.querySelector(d, "#a"))
        let p = try XCTUnwrap(t.firstChild(a)), text = try XCTUnwrap(t.firstChild(p))
        XCTAssertEqual(t.classNames(a), ["x", "y"])
        let v0 = t.attributeVersion, tv0 = t.version
        t.setData(text, "u")
        t.appendChild(t.createElement("span"), to: a)
        t.remove(p)
        XCTAssertGreaterThan(t.version, tv0)
        XCTAssertEqual(t.attributeVersion, v0)
        XCTAssertEqual(t.classNames(a), ["x", "y"])
        t.setAttribute(a, "class", "z")
        XCTAssertGreaterThan(t.attributeVersion, v0)
        XCTAssertEqual(t.classNames(a), ["z"])
        let v1 = t.attributeVersion
        _ = t.removeAttribute(a, "class")
        XCTAssertGreaterThan(t.attributeVersion, v1)
        XCTAssertEqual(t.classNames(a), [])
        let v2 = t.attributeVersion
        t.setAttribute(a, "data-k", "1")
        XCTAssertGreaterThan(t.attributeVersion, v2)
        XCTAssertEqual(t.attribute(a, "data-k"), "1")
    }

    // MARK: selectors

    func testSelectors() throws {
        let (t, d) = parsed()
        XCTAssertEqual(t.querySelectorAll(d, "div").count, 2)
        XCTAssertEqual(t.querySelectorAll(d, "body > div[data-k] span").count, 1)
        XCTAssertEqual(t.querySelectorAll(d, "linearGradient").count, 1)
        XCTAssertEqual(t.querySelectorAll(d, "lineargradient").count, 1)
        let a = try XCTUnwrap(t.querySelector(d, ".one.two"))
        XCTAssertEqual(t.matches(a, "div#a"), true)
        XCTAssertEqual(t.matches(a, "span"), false)
        XCTAssertNil(t.matches(a, "div["))
        XCTAssertNil(t.querySelector(d, "div["))
        XCTAssertEqual(t.querySelectorAll(d, "::"), [])
        XCTAssertFalse(t.isValidSelector("a >"))
        XCTAssertTrue(t.isValidSelector("a > b"))
        let span = try XCTUnwrap(t.querySelector(a, "span"))
        XCTAssertEqual(t.closest(span, "div"), a)
        XCTAssertEqual(t.closest(span, "span"), span)
        XCTAssertEqual(t.matches(span, ":scope > span", scope: a), true)
        XCTAssertEqual(t.matches(span, ":lang(en)"), true)
        XCTAssertNil(t.querySelector(a, "#a"))                 // descendants only
        // Shadow tree content is not reached from the document.
        XCTAssertNil(t.querySelector(d, "b"))

        // Interaction state.
        XCTAssertEqual(t.matches(span, ":hover"), false)
        t.setInteraction(JustLiveInteraction(hovered: span, focused: a, targetFragment: "a",
                                             definedCustomElements: ["x-y"]))
        XCTAssertEqual(t.matches(span, ":hover"), true)
        XCTAssertEqual(t.matches(a, ":hover"), true)           // an ancestor of the hovered node
        XCTAssertEqual(t.matches(a, ":focus"), true)
        XCTAssertEqual(t.matches(a, ":target"), true)
        let xy = t.createElement("x-y"), xz = t.createElement("x-z")
        XCTAssertEqual(t.matches(xy, ":defined"), true)
        XCTAssertEqual(t.matches(xz, ":defined"), false)
        // A dead hovered node matches nothing.
        t.remove(span, hold: false)
        XCTAssertEqual(t.matches(a, ":hover"), false)
        t.setInteraction(JustLiveInteraction())
        XCTAssertEqual(t.matches(a, ":focus"), false)
        XCTAssertEqual(t.matches(xy, ":defined"), false)
    }

    // MARK: threads

    /// One thread mutates the document in a loop for about a second while another walks it, reading everything.
    func testReadsWhileMutatingFromAnotherThread() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<body><ul id=list></ul><div id=box class=a>text</div></body>")
        let list = try XCTUnwrap(t.querySelector(d, "#list"))
        let box = try XCTUnwrap(t.querySelector(d, "#box"))
        let deadline = Date().addingTimeInterval(1.0)
        let stop = ManagedFlag()
        let readerDone = expectation(description: "reader")
        let reads = ManagedCount()
        let reader = Thread {
            var stack: [JustLiveID] = []
            while !stop.isSet {
                stack = [d]
                while let n = stack.popLast() {
                    _ = t.nodeType(n); _ = t.localName(n); _ = t.attributes(n); _ = t.data(n)
                    _ = t.classNames(n); _ = t.siblingPosition(n); _ = t.textContent(n); _ = t.parent(n)
                    _ = t.language(n); _ = t.flatTreeChildren(n)
                    stack.append(contentsOf: t.children(n))
                    reads.add()
                }
                _ = t.querySelectorAll(d, "li.odd")
                _ = t.outerHTML(list)
            }
            readerDone.fulfill()
        }
        reader.stackSize = 8 << 20
        reader.start()
        var i = 0
        while Date() < deadline {
            let li = t.createElement("li")
            if i % 2 == 1 { t.setAttribute(li, "class", "odd") }
            t.appendChild(t.createText("item \(i)"), to: li)
            t.appendChild(li, to: list)
            if t.childCount(list) > 40, let first = t.firstChild(list) { t.remove(first, hold: false) }
            t.setAttribute(box, "class", "a\(i % 7)")
            if i % 50 == 0 { t.setInnerHTML(box, "<b>\(i)</b>") }
            if i % 200 == 0 { t.releaseDetached() }
            i += 1
        }
        stop.set()
        wait(for: [readerDone], timeout: 10)
        XCTAssertGreaterThan(i, 100)
        XCTAssertGreaterThan(reads.value, 0)
        XCTAssertLessThanOrEqual(t.childCount(list), 41)
    }
}

/// A counter one thread writes and another reads afterwards.
private final class ManagedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add() { lock.lock(); n += 1; lock.unlock() }
}

/// A flag two threads share.
private final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

extension LiveTreeTests {

    // MARK: string reads and embedder storage

    func testLatin1AndWideStringReads() throws {
        let t = JustLiveTree()
        t.parseDocument("<p id=\"caf\u{E9}\" title=\"a\u{FF}b\u{80}\" class=\"x \u{E9}t\u{E9}\">plain \u{2603} snow</p><i id=\"ascii\">r</i>")
        let p = t.querySelector(t.document, "p")!
        XCTAssertEqual(t.idAttribute(p), "caf\u{E9}")
        XCTAssertEqual(t.attribute(p, "title"), "a\u{FF}b\u{80}")
        XCTAssertEqual(t.classNames(p), ["x", "\u{E9}t\u{E9}"])
        XCTAssertEqual(t.textContent(p), "plain \u{2603} snow")
        XCTAssertEqual(t.idAttribute(t.querySelector(t.document, "i")!), "ascii")
        XCTAssertEqual(t.attribute(t.querySelector(t.document, "i")!, "id"), "ascii")
    }

    func testEmbedderStorage() throws {
        final class Box { var n = 0 }
        weak var gone: Box?
        do {
            let t = JustLiveTree()
            XCTAssertNil(t.embedderStorage)
            let b = Box()
            gone = b
            t.embedderStorage = b
            t.withLock { (t.embedderStorage as? Box)?.n += 1 }   // nests inside the lock
            XCTAssertEqual((t.embedderStorage as? Box)?.n, 1)
            XCTAssertTrue(t.embedderStorage === b)
        }
        XCTAssertNil(gone, "released with the tree")
    }

    func testHandleOutlivesTree() throws {
        var t: JustLiveTree? = JustLiveTree()
        let h = t!.handle
        XCTAssertTrue(h === t!.handle, "one handle per tree")
        XCTAssertTrue(h.isAlive)
        XCTAssertTrue(h.tree === t)
        let d = h.tree.parseDocument("<p>x</p>")
        XCTAssertEqual(t!.document, d)
        weak var w = t
        t = nil
        XCTAssertNil(w, "the handle does not keep the tree")
        XCTAssertFalse(h.isAlive)
    }

    func testForEachLinkedChild() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<body><p>a</p>t<i></i><!--c--></body>")
        let body = try XCTUnwrap(t.querySelector(d, "body"))
        var seen: [JustLiveID] = []
        XCTAssertEqual(t.forEachLinkedChild(body) { seen.append($0) }, 4)
        XCTAssertEqual(seen, t.linkedChildren(body))
        XCTAssertEqual(t.linkedChildCount(body), 4)
        let p = try XCTUnwrap(t.querySelector(d, "p")), i = try XCTUnwrap(t.querySelector(d, "i"))
        t.setSyntheticChildren(body, [i, p])
        seen = []
        XCTAssertEqual(t.forEachLinkedChild(body) { seen.append($0) }, 2)
        XCTAssertEqual(seen, [i, p])
        XCTAssertEqual(t.linkedChildCount(body), 2)
        XCTAssertEqual(t.forEachLinkedChild(JustLiveID.none) { _ in XCTFail() }, 0)
    }
}

extension LiveTreeTests {

    // MARK: read batches

    func testReadBatchNestsAndAnswersLikeSingleCalls() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<body><p class=a>x</p><i></i></body>")
        let body = try XCTUnwrap(t.querySelector(d, "body"))
        let single = t.children(body).map { (t.nodeType($0), t.localName($0), t.classNames($0)) }
        let batched = t.withReadBatch {
            t.withReadBatch {   // a batch inside a batch is a plain call
                t.children(body).map { (t.nodeType($0), t.localName($0), t.classNames($0)) }
            }
        }
        XCTAssertEqual(single.count, batched.count)
        for (a, b) in zip(single, batched) { XCTAssertEqual(a.0, b.0); XCTAssertEqual(a.1, b.1); XCTAssertEqual(a.2, b.2) }
        // A batch inside `withLock` (and the reverse) nests too.
        XCTAssertEqual(t.withLock { t.withReadBatch { t.childCount(body) } }, 2)
        XCTAssertEqual(t.withReadBatch { t.withLock { t.childCount(body) } }, 2)
    }

    /// Two threads read in back-to-back batches while a third writes: a `withLock` block inside a batch sees one
    /// consistent tree (the child count it reads twice agrees) even though the batch lets the others in between its
    /// calls; both readers keep making progress (the hand-off), the writer is not shut out.
    func testReadBatchesShareTheLockFairly() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<body><ul id=list><li>0</li></ul></body>")
        let list = try XCTUnwrap(t.querySelector(d, "#list"))
        let stop = ManagedFlag()
        let torn = ManagedCount()
        var counts: [ManagedCount] = []
        var done: [XCTestExpectation] = []
        for k in 0..<2 {
            let c = ManagedCount(), e = expectation(description: "reader \(k)")
            counts.append(c); done.append(e)
            let th = Thread {
                while !stop.isSet {
                    t.withReadBatch {
                        _ = t.childCount(list)
                        t.withLock {
                            let a = t.childCount(list)
                            var n = 0
                            t.forEachLinkedChild(list) { id in _ = t.nodeType(id); _ = t.localName(id); n += 1 }
                            if n != a || t.childCount(list) != a { torn.add() }
                        }
                        t.forEachLinkedChild(list) { id in _ = t.nodeType(id) }
                    }
                    c.add()
                }
                e.fulfill()
            }
            th.stackSize = 4 << 20
            th.start()
        }
        var writes = 0
        let deadline = Date().addingTimeInterval(0.8)
        while Date() < deadline {
            t.appendChild(t.createElement("li"), to: list)
            if t.childCount(list) > 30, let f = t.firstChild(list) { t.remove(f, hold: false) }
            writes += 1
        }
        stop.set()
        wait(for: done, timeout: 10)
        XCTAssertEqual(torn.value, 0)
        XCTAssertGreaterThan(writes, 50)
        for c in counts { XCTAssertGreaterThan(c.value, 50) }
    }
}

extension LiveTreeTests {
    /// `outsideReadBatch` gives the hold up for its body (another thread can write meanwhile) and takes it back.
    func testOutsideReadBatchLetsOthersIn() throws {
        let t = JustLiveTree()
        let d = t.parseDocument("<body><ul id=list></ul></body>")
        let list = try XCTUnwrap(t.querySelector(d, "#list"))
        XCTAssertEqual(t.outsideReadBatch { t.childCount(list) }, 0)   // no hold: a plain call
        let wrote = expectation(description: "writer")
        let (before, after) = t.withReadBatch { () -> (Int, Int) in
            t.withLock {   // nested holds are given up and restored too
                let b = t.childCount(list)
                t.outsideReadBatch {
                    let th = Thread { t.appendChild(t.createElement("li"), to: list); wrote.fulfill() }
                    th.start()
                    wait(for: [wrote], timeout: 5)
                }
                return (b, t.childCount(list))
            }
        }
        XCTAssertEqual(before, 0)
        XCTAssertEqual(after, 1)
        XCTAssertEqual(t.withReadBatch { t.withLock { t.childCount(list) } }, 1)   // the lock is usable after
    }
}
