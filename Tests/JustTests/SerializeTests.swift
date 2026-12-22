// SerializeTests (DOM-07): HTML fragment serialization, innerHTML/outerHTML/insertAdjacentHTML/getHTML and their
// mutation records. Ports the serialization (§13.3) and template/innerHTML cases of JeffJS HTMLParsingConformance
// ("14-6 template", "14-7 serialisation", the foreign-case and source-order cases of DOMBridgeRung15Conformance) and
// HTMLParserTests' innerHTML round trips, plus html5lib-style fragment round trips.

import XCTest
@testable import Just

final class SerializeTests: XCTestCase {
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

    // MARK: helpers

    func make(_ tag: String, ns: UInt8 = JustNS.html) -> JustNodeRef {
        arena.createElement(tag: arena.atom(tag), ns: ns, mixedCase: ns != JustNS.html && tag != tag.lowercased(), ownerDocument: doc)
    }
    /// An element with `innerHTML = html`.
    func el(_ tag: String, _ html: String? = nil) -> JustNodeRef {
        let e = make(tag)
        if let html { m.setInnerHTML(e, html) }
        return e
    }
    func str(_ s: JustDOMStr) -> String { let r = s.toString(); s.release(); return r }
    func inner(_ n: JustNodeRef) -> String { str(m.innerHTML(of: n)) }
    func outer(_ n: JustNodeRef) -> String { str(m.outerHTML(of: n)) }
    /// parse `html` in a `div` and serialize it back
    func rt(_ html: String, ctx: String = "div") -> String { inner(el(ctx, html)) }
    func kids(_ n: JustNodeRef) -> [JustNodeRef] {
        var o: [JustNodeRef] = []; var c = n.firstChild
        while let x = c { o.append(x); c = x.nextSibling }; return o
    }
    func name(_ n: JustNodeRef?) -> String {
        guard let n else { return "null" }
        if n.isElement { return sink.name(of: n.tag) ?? "?" }
        if n.isText { return "#t(\(n.data!.toString()))" }
        return "#node\(n.type)"
    }
    func names(_ ns: [JustNodeRef]) -> String { ns.map(name).joined(separator: ",") }
    func err(_ body: () throws -> Void) -> String {
        do { try body(); return "none" } catch let e as JustDOMException { return e.name } catch { return "other" }
    }
    func observe(_ t: JustNodeRef) -> JustMutationObserver {
        let mo = m.hub.makeObserver { _, _ in }
        var i = JustMutationObserverInit(); i.childList = true; i.subtree = true; i.attributes = true; i.characterData = true
        try! mo.observe(t, i)
        return mo
    }
    func rec(_ r: JustMutationRecord) -> String {
        "\(r.type.rawValue)[\(name(r.target))] +\(names(r.addedNodes)) -\(names(r.removedNodes)) p=\(name(r.previousSibling)) n=\(name(r.nextSibling))"
    }

    // MARK: 14-7 serialisation

    func testTextEscaping() {
        XCTAssertEqual(rt("<p>x &amp; &lt; &gt; &quot; &nbsp; '</p>"), "<p>x &amp; &lt; &gt; \" &nbsp; '</p>")
    }

    func testAttributeEscaping() {
        XCTAssertEqual(rt("<p title=\"a&amp;b&quot;c&nbsp;d'e\"></p>"), "<p title=\"a&amp;b&quot;c&nbsp;d'e\"></p>")
    }

    func testVoidElementsAndBooleanAttributes() {
        XCTAssertEqual(rt("<br><img src=x><input disabled><hr><wbr><p></p>"), "<br><img src=\"x\"><input disabled=\"\"><hr><wbr><p></p>")
        XCTAssertEqual(rt("<area><base><embed><link><meta><source><track><param>"),
                       "<area><base><embed><link><meta><source><track><param>")
        XCTAssertEqual(rt("<col><col span=2>", ctx: "colgroup"), "<col><col span=\"2\">")
    }

    func testRawTextParentsAreVerbatimWithScriptingOn() {
        XCTAssertEqual(rt("<script>a<b&amp;</script><style>&lt;</style><noscript><b>&amp;</b></noscript><textarea><b>&amp;</textarea>"),
                       "<script>a<b&amp;</script><style>&lt;</style><noscript><b>&amp;</b></noscript><textarea>&lt;b&gt;&amp;</textarea>")
    }

    func testXmpIframeNoembedNoframesPlaintextAreRaw() {
        XCTAssertEqual(rt("<xmp>a&b<</xmp><iframe>&amp;</iframe><noembed><i></noembed><noframes>&</noframes>"),
                       "<xmp>a&b<</xmp><iframe>&amp;</iframe><noembed><i></noembed><noframes>&</noframes>")
        XCTAssertEqual(rt("<plaintext>a<b>&amp;"), "<plaintext>a<b>&amp;</plaintext>")
    }

    func testScriptCreatedTextIsRawInScriptEscapedInDiv() {
        let s = make("script"), d = make("div")
        arena.appendChild(s, arena.createText("1 < 2 && 3", ownerDocument: doc))
        arena.appendChild(d, arena.createText("1 < 2 && 3", ownerDocument: doc))
        XCTAssertEqual(outer(s), "<script>1 < 2 && 3</script>")
        XCTAssertEqual(outer(d), "<div>1 &lt; 2 &amp;&amp; 3</div>")
    }

    func testNoscriptEscapedWhereScriptingDisabled() {
        let b = el("body", "<noscript>&lt;b&gt;</noscript>")
        XCTAssertEqual(inner(b), "<noscript>&lt;b&gt;</noscript>")          // scripting on: the entity text stays verbatim
        let off = JustHTMLParser.parseFragment(arena: arena, "<noscript><b>x</b></noscript>", contextName: "body",
                                               options: JustHTMLParseOptions(scriptingEnabled: false, allowDeclarativeShadowRoots: false))
        XCTAssertEqual(str(m.innerHTML(of: off, scripting: false)), "<noscript><b>x</b></noscript>")
        // a raw-text noscript child is escaped when scripting is disabled for the node
        XCTAssertEqual(str(m.innerHTML(of: el("div", "<noscript>a&amp;b</noscript>"), scripting: false)), "<noscript>a&amp;amp;b</noscript>")
        off.release()
    }

    func testForeignElementsKeepCase() {
        let s = "<svg viewBox=\"0 0 1 1\"><foreignObject><div>x</div></foreignObject></svg>"
        XCTAssertEqual(rt(s), s)
        XCTAssertEqual(rt("<svg><linearGradient gradientUnits=\"a\"></linearGradient></svg>"), "<svg><linearGradient gradientUnits=\"a\"></linearGradient></svg>")
        XCTAssertEqual(rt("<math><mi>x</mi><annotation-xml encoding=\"t\"></annotation-xml></math>"), "<math><mi>x</mi><annotation-xml encoding=\"t\"></annotation-xml></math>")
    }

    func testAttributesSerializeInSourceThenAppendOrder() {
        let d = el("div", "<p z=\"1\" a=\"2\" m=\"3\"></p>")
        let p = d.firstChild!
        m.setAttribute(p, name: "b", value: "4"); m.removeAttribute(p, name: "a"); m.setAttribute(p, name: "a", value: "5")
        XCTAssertEqual(inner(d), "<p z=\"1\" m=\"3\" b=\"4\" a=\"5\"></p>")
    }

    func testCommentsDoctypeDocument() {
        XCTAssertEqual(rt("a<!-- c -->b"), "a<!-- c -->b")
        let d = JustHTMLParser.parse(arena: arena, "<!DOCTYPE html><title>t</title>")
        XCTAssertEqual(inner(d), "<!DOCTYPE html><html><head><title>t</title></head><body></body></html>")
        let d2 = JustHTMLParser.parse(arena: arena, "<!DOCTYPE html PUBLIC \"p\" \"s\"><p>x")
        XCTAssertEqual(inner(d2), "<!DOCTYPE html><html><head></head><body><p>x</p></body></html>")
        d.release(); d2.release()
    }

    func testProcessingInstruction() {
        let d = make("div")
        let pi = arena.createCharacterData(type: JustNodeType.processingInstruction, data: arena.string("d"), ownerDocument: doc)
        pi.p.pointee.tag = arena.atom("t")
        arena.appendChild(d, pi)
        XCTAssertEqual(inner(d), "<?t d>")
    }

    func testOuterHTMLOfLeaves() {
        XCTAssertEqual(outer(arena.createText("a<b", ownerDocument: doc)), "a&lt;b")
        XCTAssertEqual(outer(arena.createComment("c", ownerDocument: doc)), "<!--c-->")
        XCTAssertEqual(outer(make("br")), "<br>")
    }

    func testUnicodeAndWideStrings() {
        XCTAssertEqual(rt("<p title=\"\u{1F600}\u{4E2D}\">\u{1F600}é</p>"), "<p title=\"\u{1F600}\u{4E2D}\">\u{1F600}é</p>")
    }

    // MARK: html5lib-style round trips

    func testFragmentRoundTrips() {
        let cases: [(String, String, String)] = [
            ("div", "<p><b><i>x</b>y</i>z</p>", "<p><b><i>x</i></b><i>y</i>z</p>"),
            ("div", "<ul><li>a<li>b<i>c</ul>", "<ul><li>a</li><li>b<i>c</i></li></ul>"),
            ("div", "<table>stray<tr><td>cell</td></tr></table>", "stray<table><tbody><tr><td>cell</td></tr></tbody></table>"),
            ("div", "<a href=1>x<a href=2>y", "<a href=\"1\">x</a><a href=\"2\">y</a>"),
            ("div", "<p>one<p>two", "<p>one</p><p>two</p>"),
            ("div", "<select><option>a<option selected>b</select>", "<select><option>a</option><option selected=\"\">b</option></select>"),
            ("div", "<svg><g></br>x</g></svg>", "<svg><g></g></svg><br>x"),
            ("div", "<svg><g></p>x</g></svg>", "<svg><g></g></svg><p></p>x"),
            ("div", "<dl><dt>a<dd>b<dt>c</dl>", "<dl><dt>a</dt><dd>b</dd><dt>c</dt></dl>"),
            ("table", "<tr><td>a</td><td>b</td></tr>", "<tbody><tr><td>a</td><td>b</td></tr></tbody>"),
            ("tbody", "<tr><td>a</td></tr>", "<tr><td>a</td></tr>"),
            ("tr", "<td>a</td><td>b</td>", "<td>a</td><td>b</td>"),
            ("div", "<tr><td>a</td></tr>", "a"),
            ("title", "<b>x</b>", "&lt;b&gt;x&lt;/b&gt;"),
            ("div", "x<div class=\"a", "x"),
            ("div", "x</div", "x"),
            ("div", "x<br/", "x"),
            ("div", "a&amp;b&unknown;c&#65;d", "a&amp;b&amp;unknown;cAd"),
            ("div", "<p id=a id=b>", "<p id=\"a\"></p>"),
            ("div", "<frameset><frame>", ""),
        ]
        for (ctx, html, want) in cases { XCTAssertEqual(rt(html, ctx: ctx), want, "\(ctx) <- \(html)") }
    }

    func testSerializeParseIsAFixedPoint() {
        for html in ["<p>a<b>c</b><i>d</i></p><table><tbody><tr><td>x</td></tr></tbody></table>",
                     "<svg viewBox=\"0 0 1 1\"><circle cx=\"1\"></circle></svg><p title=\"&quot;&amp;\">&lt;&gt;</p>",
                     "<ul><li><a href=\"/x?a=1&amp;b=2\">l</a></li></ul><pre>x\ny</pre>"] {
            let once = rt(html)
            XCTAssertEqual(rt(once), once)
        }
    }

    func testDeepTreeSerializesWithoutRecursion() {
        let root = make("div")
        var cur = root
        for _ in 0..<50_000 { let c = make("b"); arena.appendChild(cur, c); c.release(); cur = c }
        let s = inner(root)
        XCTAssertEqual(s.utf8.count, 50_000 * 7)
    }

    // MARK: template contents

    func testTemplateInnerHTMLUsesContents() {
        let t = make("template")
        let f = arena.createFragment(ownerDocument: m.inertDocument(for: doc))
        arena.setTemplateContent(host: t, fragment: f); f.release()
        m.setInnerHTML(t, "<td>a</td>")
        XCTAssertEqual(t.childCount, 0)
        XCTAssertEqual(t.templateContent!.childCount, 1)
        XCTAssertEqual(name(t.templateContent!.firstChild), "td")
        XCTAssertEqual(inner(t), "<td>a</td>")
    }

    func testTemplateKeepsRowsColsCaptions() {
        func tmpl(_ html: String) -> JustNodeRef {
            let t = make("template"); let f = arena.createFragment(ownerDocument: m.inertDocument(for: doc))
            arena.setTemplateContent(host: t, fragment: f); f.release(); m.setInnerHTML(t, html); return t
        }
        let t = tmpl("<tr><td>x")
        XCTAssertEqual(inner(t), "<tr><td>x</td></tr>")
        XCTAssertTrue(t.templateContent!.isFragment)
        XCTAssertEqual(names(kids(tmpl("<col><col span=2>").templateContent!)), "col,col")
        XCTAssertEqual(names(kids(tmpl("<caption>c</caption><tbody>").templateContent!)), "caption,tbody")
        let d = el("div", "<template><td>a</td></template>")
        XCTAssertEqual(outer(d.firstChild!), "<template><td>a</td></template>")
        XCTAssertEqual(d.firstChild!.ownerDocument.map { $0 == doc }, true)
        XCTAssertTrue(m.isInert(d.firstChild!.templateContent!))
    }

    func testNoscriptInsideTemplateContentsIsInert() {
        let d = el("div", "<template><noscript>x</noscript></template>")
        let c = d.firstChild!.templateContent!
        arena.setData(c.firstChild!.firstChild!, arena.string("1<2"))
        // template contents belong to an inert document: scripting is disabled there, so the text is escaped
        XCTAssertEqual(inner(c), "<noscript>1&lt;2</noscript>")
        let live = el("div", "<noscript>x</noscript>")
        arena.setData(live.firstChild!.firstChild!, arena.string("1<2"))
        XCTAssertEqual(inner(live), "<noscript>1<2</noscript>")
    }

    // MARK: shadow roots

    func shadowHost(serializable: Bool, open: Bool = true, delegates: Bool = false, clonable: Bool = false) -> JustNodeRef {
        let h = el("div", "<i>light</i>")
        let sh = JustShadow(arena: arena)
        guard case .ok(let sr) = sh.attachShadow(host: h, options: JustShadowOptions(open: open, delegatesFocus: delegates, clonable: clonable, serializable: serializable)) else { fatalError() }
        m.setInnerHTML(sr, "<b>in</b><slot></slot>")
        return h
    }

    func testInnerOuterNeverIncludeShadowRoots() {
        let h = shadowHost(serializable: true)
        XCTAssertEqual(inner(h), "<i>light</i>")
        XCTAssertEqual(outer(h), "<div><i>light</i></div>")
        let p = el("section"); arena.appendChild(p, h)
        XCTAssertEqual(inner(p), "<div><i>light</i></div>")
    }

    func testGetHTMLSerializableShadowRoots() {
        let h = shadowHost(serializable: true, open: true, delegates: true, clonable: true)
        let o = JustSerializeOptions(serializableShadowRoots: true)
        XCTAssertEqual(str(m.getHTML(of: h, options: o)),
                       "<template shadowrootmode=\"open\" shadowrootdelegatesfocus=\"\" shadowrootclonable=\"\" shadowrootserializable=\"\"><b>in</b><slot></slot></template><i>light</i>")
        XCTAssertEqual(str(m.getHTML(of: h, options: JustSerializeOptions())), "<i>light</i>")
        let h2 = shadowHost(serializable: false, open: false)
        XCTAssertEqual(str(m.getHTML(of: h2, options: o)), "<i>light</i>")
        XCTAssertEqual(str(m.getHTML(of: h2, options: JustSerializeOptions(shadowRoots: [h2.shadowRoot!]))),
                       "<template shadowrootmode=\"closed\"><b>in</b><slot></slot></template><i>light</i>")
    }

    func testGetHTMLNestedShadowHostAndShadowRootReceiver() {
        let outerH = el("div")
        let inn = shadowHost(serializable: true)
        arena.appendChild(outerH, inn)
        let o = JustSerializeOptions(serializableShadowRoots: true)
        XCTAssertEqual(str(m.getHTML(of: outerH, options: o)),
                       "<div><template shadowrootmode=\"open\" shadowrootserializable=\"\"><b>in</b><slot></slot></template><i>light</i></div>")
        XCTAssertEqual(str(m.getHTML(of: inn.shadowRoot!, options: o)), "<b>in</b><slot></slot>")
    }

    // MARK: setters and mutation records

    func testInnerHTMLSetterQueuesOneReplaceAllRecord() {
        let d = el("div", "<a></a><b></b>")
        let mo = observe(d)
        m.setInnerHTML(d, "<p>x</p>y<i></i>")
        let r = mo.takeRecords().map(rec)
        XCTAssertEqual(r, ["childList[div] +p,#t(y),i -a,b p=null n=null"])
        XCTAssertEqual(inner(d), "<p>x</p>y<i></i>")
    }

    func testInnerHTMLEmptyAndNoopRecords() {
        let d = el("div", "<a></a>")
        let mo = observe(d)
        m.setInnerHTML(d, "")
        XCTAssertEqual(mo.takeRecords().map(rec), ["childList[div] + -a p=null n=null"])
        m.setInnerHTML(d, "")
        XCTAssertEqual(mo.takeRecords().count, 0)
    }

    func testInnerHTMLSetterTemplateRecordsOnContents() {
        let t = make("template"); let f = arena.createFragment(ownerDocument: m.inertDocument(for: doc))
        arena.setTemplateContent(host: t, fragment: f); f.release()
        let mo = observe(t.templateContent!)
        m.setInnerHTML(t, "<td>1</td>")
        XCTAssertEqual(mo.takeRecords().count, 1)
    }

    func testInnerHTMLOnShadowRootUsesHostAsContext() {
        let h = make("table")
        let sh = JustShadow(arena: arena)
        _ = h  // table is not a valid host: use a div host and check contextual parsing via the host name
        let host = make("div")
        guard case .ok(let sr) = sh.attachShadow(host: host, options: JustShadowOptions(open: true)) else { return XCTFail() }
        m.setInnerHTML(sr, "<tr><td>a</td></tr>")
        XCTAssertEqual(inner(sr), "a")      // div context drops the table structure
        XCTAssertEqual(sr.ownerDocument.map { $0 == doc }, true)
    }

    func testInnerHTMLScriptsAreAlreadyStarted() {
        let d = el("div", "<script>1</script>")
        XCTAssertTrue(d.firstChild!.has(JustNodeFlag.scriptAlreadyStarted))
    }

    func testInnerHTMLAdoptsIntoContextDocument() {
        let d = el("div", "<p><b></b></p>")
        var n = d.firstChild
        while let x = n { XCTAssertEqual(x.ownerDocument.map { $0 == doc }, true); n = x.nextInPreOrder(root: d) }
    }

    func testOuterHTMLSetter() {
        let p = el("div", "<span></span><b></b><i></i>")
        let b = p.firstChild!.nextSibling!
        let mo = observe(p)
        try! m.setOuterHTML(b, "<em id=nb></em>text")
        XCTAssertEqual(inner(p), "<span></span><em id=\"nb\"></em>text<i></i>")
        XCTAssertEqual(mo.takeRecords().map(rec), ["childList[div] +em,#t(text) -b p=span n=i"])
        XCTAssertNil(b.parent)
        // no parent: nothing happens; document parent: NoModificationAllowedError
        let lone = make("p")
        XCTAssertEqual(err { try m.setOuterHTML(lone, "<b></b>") }, "none")
        let html = make("html"); arena.appendChild(doc, html)
        XCTAssertEqual(err { try m.setOuterHTML(html, "<html></html>") }, "NoModificationAllowedError")
    }

    func testOuterHTMLSetterWithFragmentParentUsesBody() {
        let f = arena.createFragment(ownerDocument: doc)
        let t = make("td"); arena.appendChild(f, t)
        try! m.setOuterHTML(t, "<tr><td>q</td></tr>x")
        XCTAssertEqual(inner(f), "qx")      // body context: the table tags are dropped, the text stays
    }

    func testInsertAdjacentHTML() {
        let p = el("div"), c = make("c")
        arena.appendChild(p, c)
        try! m.insertAdjacentHTML(c, position: "beforebegin", "<i></i>")
        try! m.insertAdjacentHTML(c, position: "afterend", "<b></b>")
        try! m.insertAdjacentHTML(c, position: "AfterBegin", "x")
        try! m.insertAdjacentHTML(c, position: "beforeend", "<u></u>")
        XCTAssertEqual(inner(p), "<i></i><c>x<u></u></c><b></b>")
        XCTAssertEqual(err { try m.insertAdjacentHTML(c, position: "bogus", "x") }, "SyntaxError")
        XCTAssertEqual(err { try m.insertAdjacentHTML(p, position: "beforebegin", "x") }, "NoModificationAllowedError")
        let mo = observe(p)
        try! m.insertAdjacentHTML(c, position: "beforeend", "<s></s><s></s>")
        XCTAssertEqual(mo.takeRecords().count, 1)
    }

    func testHTMLElementContextBecomesBody() {
        let doc2 = JustHTMLParser.parse(arena: arena, "<!DOCTYPE html><p>x")
        let html = doc2.lastChild!
        try! m.insertAdjacentHTML(html, position: "beforeend", "<p>y</p>")
        XCTAssertEqual(inner(html), "<head></head><body><p>x</p></body><p>y</p>")   // appended to <html>, parsed in a body context
        doc2.release()
    }

    func testNoLeaks() {
        let before = arena.liveStrings
        let d = el("div", "<p title=a>b</p>")
        let s0 = arena.liveStrings
        for _ in 0..<5 { _ = inner(d); _ = outer(d) }
        XCTAssertEqual(arena.liveStrings, s0)
        XCTAssertGreaterThan(s0, before)
    }
}
