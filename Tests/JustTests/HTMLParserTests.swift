// HTMLParserTests: DOM-02. The tree builder (Sources/Just/DOM/HTMLParser.swift) on the node arena.
//
//  * `testHTML5LibTreeConstruction`: the html5lib tree-construction corpus (.dat files), run when the corpus is on
//    disk (env JUST_HTML5LIB_TREE_CONSTRUCTION, else the Go module cache copy).
//  * the JeffJS HTMLParserTests / HTMLParsingConformance / DeclarativeShadowDOMConformance cases that do not need
//    the JS bridge, ported to the arena API (the known JeffJS adoption/foster/template failures pass here).
//  * leak checks: every test releases what it parsed and the arena must end with 0 live nodes / strings.
//  * `testFixtureDifferential` (env JUST_DOM02_DIFF_DIR) compares serialized trees against JeffJS dumps.

import XCTest
@testable import Just

final class HTMLParserTests: XCTestCase {

    var arena: JustArena!
    var sink: JustSimpleAtomSink!
    var held: [JustNodeRef] = []

    override func setUp() {
        sink = JustSimpleAtomSink()
        arena = JustArena.create(sink: sink)
        held = []
    }

    override func tearDown() {
        for n in held { n.release() }
        held = []
        XCTAssertEqual(arena.liveNodes, 0, "node leak")
        XCTAssertEqual(arena.liveStrings, 0, "string leak")
        arena.destroy()
    }

    // MARK: helpers

    func parse(_ html: String, scripting: Bool = true, dsd: Bool = true) -> JustNodeRef {
        let d = JustHTMLParser.parse(arena: arena, html, options: JustHTMLParseOptions(scriptingEnabled: scripting, allowDeclarativeShadowRoots: dsd))
        held.append(d)
        return d
    }

    func fragment(_ html: String, _ ctx: String, ns: UInt8 = JustNS.html, scripting: Bool = true) -> JustNodeRef {
        let f = JustHTMLParser.parseFragment(arena: arena, html, contextName: ctx, contextNS: ns,
                                             options: JustHTMLParseOptions(scriptingEnabled: scripting, allowDeclarativeShadowRoots: false))
        held.append(f)
        return f
    }

    func name(_ n: JustNodeRef) -> String { n.isElement ? (sink.name(of: n.tag) ?? "?") : "" }

    func kids(_ n: JustNodeRef) -> [JustNodeRef] {
        var out: [JustNodeRef] = []
        var c = (n.templateContent ?? n).firstChild
        while let x = c { out.append(x); c = x.nextSibling }
        return out
    }

    func all(_ n: JustNodeRef, _ tag: String) -> [JustNodeRef] {
        var out: [JustNodeRef] = []
        func walk(_ x: JustNodeRef) {
            for c in kids(x) {
                if c.isElement && name(c) == tag { out.append(c) }
                walk(c)
            }
        }
        walk(n)
        return out
    }

    func first(_ n: JustNodeRef, _ tag: String) -> JustNodeRef? { all(n, tag).first }

    func text(_ n: JustNodeRef) -> String {
        var s = ""
        func walk(_ x: JustNodeRef) {
            for c in kids(x) {
                if c.isText { s += c.data!.toString() } else { walk(c) }
            }
        }
        walk(n)
        return s
    }

    func attr(_ n: JustNodeRef, _ a: String) -> String? { n.attribute(arena.atom(a))?.toString() }

    func dump(_ root: JustNodeRef) -> String { html5libDump(arena, sink, root) }

    // MARK: - noscript and tokenizer states

    func testNoscriptIsRawTextWhenScriptingEnabled() {
        let d = parse("<!doctype html><body><noscript><picture class=static><source srcset=a.jpg><img src=b.jpg></picture></noscript>")
        let ns = first(d, "noscript")!
        XCTAssertEqual(kids(ns).count, 1)
        XCTAssertTrue(kids(ns)[0].isText)
        XCTAssertEqual(all(d, "picture").count, 0)
        XCTAssertEqual(all(d, "img").count, 0)
        XCTAssertTrue(text(ns).contains("<picture class=static>"))
    }

    func testNoscriptRawTextSurvivesNestedMarkup() {
        let d = parse("<!doctype html><body><noscript><div><span>x</span></div></noscript><p>after")
        XCTAssertEqual(all(d, "div").count, 0)
        XCTAssertEqual(text(first(d, "p")!), "after")
    }

    func testNoscriptInHeadIsRawText() {
        let d = parse("<!doctype html><html><head><noscript><link rel=stylesheet href=a.css></noscript></head><body>y")
        XCTAssertEqual(all(d, "link").count, 0)
        XCTAssertEqual(name(first(d, "head")!.firstChild!), "noscript")
    }

    func testNoscriptParsesNormallyWhenScriptingDisabled() {
        let d = parse("<!doctype html><body><noscript><picture><img src=b.jpg></picture></noscript>", scripting: false)
        XCTAssertEqual(all(d, "picture").count, 1)
        XCTAssertEqual(all(d, "img").count, 1)
    }

    func testScriptDataAndRawTextElements() {
        var d = parse("<body><script>var s = \"<b>not a tag</b>\";</script><p>after")
        XCTAssertEqual(all(d, "b").count, 0)
        XCTAssertEqual(text(first(d, "script")!), "var s = \"<b>not a tag</b>\";")
        XCTAssertEqual(text(first(d, "p")!), "after")
        d = parse("<body><script>var s = \"</script>\";</script><p>after")
        XCTAssertEqual(text(first(d, "script")!), "var s = \"")
        d = parse("<body><script>var s = \"</scr\" + \"ipt>\";</script><p>after")
        XCTAssertEqual(text(first(d, "script")!), "var s = \"</scr\" + \"ipt>\";")
        let src = "<!-- <script> var x = 1; </script> --> after();"
        d = parse("<body><script>\(src)</script><p>tail")
        XCTAssertEqual(text(first(d, "script")!), src)
        XCTAssertEqual(text(first(d, "p")!), "tail")
        d = parse("<body><style>a::after { content: \"<b>\" } </style><p>x")
        XCTAssertEqual(all(d, "b").count, 0)
        XCTAssertEqual(text(first(d, "style")!), "a::after { content: \"<b>\" } ")
        for tag in ["xmp", "iframe", "noembed", "noframes"] {
            let r = parse("<body><\(tag)><b>raw</b></\(tag)>")
            XCTAssertEqual(all(r, "b").count, 0, tag)
            XCTAssertEqual(text(first(r, tag)!), "<b>raw</b>", tag)
        }
    }

    func testRCDATA() {
        let d = parse("<head><title>&lt;b&gt;&amp;</title></head><body><textarea>&amp;<b>x</b></textarea>")
        XCTAssertEqual(text(first(d, "title")!), "<b>&")
        XCTAssertEqual(all(d, "b").count, 0)
        XCTAssertEqual(text(first(d, "textarea")!), "&<b>x</b>")
    }

    func testLeadingNewlineAfterTextareaAndPreIsDropped() {
        XCTAssertEqual(text(first(parse("<body><textarea>\nfirst</textarea>"), "textarea")!), "first")
        XCTAssertEqual(text(first(parse("<body><pre>\ncode</pre>"), "pre")!), "code")
        XCTAssertEqual(text(first(parse("<body><pre>\n\ncode</pre>"), "pre")!), "\ncode")
        XCTAssertEqual(text(first(parse("<body><pre>&#10;code</pre>"), "pre")!), "code")
    }

    func testPlaintext() {
        let d = parse("<body><plaintext><p>never an element</p>")
        XCTAssertEqual(all(d, "p").count, 0)
        XCTAssertEqual(text(first(d, "plaintext")!), "<p>never an element</p>")
    }

    func testCDATAOnlyInForeignContent() {
        let f = parse("<body><svg><![CDATA[raw <b> text]]></svg>")
        XCTAssertEqual(text(first(f, "svg")!), "raw <b> text")
        XCTAssertEqual(all(f, "b").count, 0)
        let h = parse("<body><![CDATA[x]]>")
        let c = first(h, "body")!.firstChild!
        XCTAssertTrue(c.isComment)
        XCTAssertEqual(c.data!.toString(), "[CDATA[x]]")
    }

    func testCommentEdgeCases() {
        func fc(_ html: String) -> String? {
            let b = first(parse("<body>\(html)"), "body")!
            for c in kids(b) where c.isComment { return c.data!.toString() }
            return nil
        }
        XCTAssertEqual(fc("<!-->"), "")
        XCTAssertEqual(fc("<!--->"), "")
        XCTAssertEqual(fc("<!---->"), "")
        XCTAssertEqual(fc("<!--a--!>"), "a")
        XCTAssertEqual(fc("<!--a--->"), "a-")
        XCTAssertEqual(fc("<!--a--b-->"), "a--b")
        XCTAssertEqual(fc("<!c>"), "c")
        XCTAssertEqual(fc("<?pi>"), "?pi")
        XCTAssertEqual(fc("<!--unterminated"), "unterminated")
        XCTAssertNil(fc("</>"))
    }

    // MARK: - doctype and quirks

    func quirks(_ html: String) -> UInt8 { parse(html).quirksMode }

    func testQuirksModeDetermination() {
        XCTAssertEqual(quirks("<!doctype html><p>x"), 0)
        XCTAssertEqual(quirks("<!DOCTYPE HTML><p>x"), 0)
        XCTAssertEqual(quirks("<html><body><p>x"), 1)
        XCTAssertEqual(quirks("<!doctype xml><p>x"), 1)
        XCTAssertEqual(quirks("<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.0 Transitional//EN\">"), 1)
        XCTAssertEqual(quirks("<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">"), 1)
        XCTAssertEqual(quirks("<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\" \"http://www.w3.org/TR/html4/loose.dtd\">"), 2)
        XCTAssertEqual(quirks("<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0 Transitional//EN\" \"x\">"), 2)
        XCTAssertEqual(quirks("<!DOCTYPE html SYSTEM \"about:legacy-compat\"><p>x"), 0)
        XCTAssertEqual(quirks("<!DOCTYPE html PUBLIC>"), 1)
        XCTAssertEqual(quirks("<p>x<!doctype html>"), 1)
        // quirks decides whether <table> closes an open <p>
        XCTAssertEqual(kids(first(parse("<p><table>"), "body")!).map { name($0) }, ["p", "table"].dropLast())
        XCTAssertEqual(kids(first(parse("<!DOCTYPE html><p><table>"), "body")!).map { name($0) }, ["p", "table"])
    }

    func testDocumentTypeNode() {
        let d = parse("<!--a--><!DOCTYPE html PUBLIC \"p\" \"s\"><p>x")
        let k = kids(d)
        XCTAssertEqual(k.count, 3)
        XCTAssertTrue(k[0].isComment)
        XCTAssertTrue(k[1].isDocumentType)
        XCTAssertEqual(k[1].attribute(arena.wk.name)!.toString(), "html")
        XCTAssertEqual(k[1].attribute(arena.wk.publicId)!.toString(), "p")
        XCTAssertEqual(k[1].attribute(arena.wk.systemId)!.toString(), "s")
        let second = parse("<!DOCTYPE html><!DOCTYPE foo><p>")
        XCTAssertEqual(kids(second).count, 2)
        XCTAssertFalse(kids(parse("<p>x")).contains { $0.isDocumentType })
    }

    // MARK: - attributes and character references

    func testAttributes() {
        var d = parse("<body><a href=/foo/ class=b>x</a>")
        XCTAssertEqual(attr(first(d, "a")!, "href"), "/foo/")
        XCTAssertEqual(attr(first(d, "a")!, "class"), "b")
        XCTAssertEqual(text(first(d, "a")!), "x")
        d = parse("<body><p a=1 a=2 A=3 b=4>x</p>")
        XCTAssertEqual(attr(first(d, "p")!, "a"), "1")
        XCTAssertEqual(attr(first(d, "p")!, "b"), "4")
        XCTAssertEqual(first(d, "p")!.attributeCount, 2)
        d = parse("<body><a b = \"c\" d =e f= g >x</a>")
        let a = first(d, "a")!
        XCTAssertEqual(attr(a, "b"), "c"); XCTAssertEqual(attr(a, "d"), "e"); XCTAssertEqual(attr(a, "f"), "g")
    }

    func testEntityDecodingInAttributesUsesTheLegacyRules() {
        func t(_ s: String) -> String? { attr(first(parse("<body><p title='\(s)'>"), "p")!, "title") }
        XCTAssertEqual(t("a&ampb"), "a&ampb")
        XCTAssertEqual(t("a&amp;b"), "a&b")
        XCTAssertEqual(t("a&amp"), "a&")
        XCTAssertEqual(t("a&amp=b"), "a&amp=b")
        XCTAssertEqual(t("&notit;"), "&notit;")
        XCTAssertEqual(t("&not;"), "\u{00AC}")
    }

    func testEntityDecodingInText() {
        func b(_ s: String) -> String { text(first(parse("<body>\(s)"), "body")!) }
        XCTAssertEqual(b("&amp;amp;"), "&amp;")
        XCTAssertEqual(b("&ampx"), "&x")
        XCTAssertEqual(b("&notit;"), "\u{00AC}it;")
        XCTAssertEqual(b("&AMP;&AMP"), "&&")
        XCTAssertEqual(b("&nbsp;"), "\u{00A0}")
        XCTAssertEqual(b("&bogus;"), "&bogus;")
        XCTAssertEqual(b("&CounterClockwiseContourIntegral;"), "\u{2233}")
        XCTAssertEqual(b("&#65;&#x42;&#X43;"), "ABC")
        XCTAssertEqual(b("&#153;"), "\u{2122}")
        XCTAssertEqual(b("&#0;"), "\u{FFFD}")
        XCTAssertEqual(b("&#xD800;"), "\u{FFFD}")
        XCTAssertEqual(b("&#;"), "&#;")
    }

    func testNulHandling() {
        XCTAssertEqual(text(first(parse("<body>a\0b"), "body")!), "ab")
        XCTAssertEqual(text(first(parse("<body><style>a\0b</style>"), "style")!), "a\u{FFFD}b")
        XCTAssertEqual(text(first(parse("<body><textarea>a\0b</textarea>"), "textarea")!), "a\u{FFFD}b")
        XCTAssertEqual(text(first(parse("<body><svg>a\0b</svg>"), "svg")!), "a\u{FFFD}b")
        XCTAssertEqual(attr(first(parse("<body><p a=\"x\0y\">"), "p")!, "a"), "x\u{FFFD}y")
    }

    func testNonLatin1TextAndAttributes() {
        let d = parse("<body title=\"é€\">a é € 😀 b<p>\u{1F600}x</p>")
        XCTAssertEqual(attr(first(d, "body")!, "title"), "é€")
        XCTAssertEqual(text(first(d, "body")!), "a é € 😀 b\u{1F600}x")
        // a text run split across tokens still ends as one Text node
        XCTAssertEqual(kids(first(d, "body")!).filter { $0.isText }.count, 1)
    }

    func testInputStreamPreprocessing() {
        XCTAssertEqual(text(first(parse("<div>a\r\nb\rc\n<pre>\r\nx</pre>"), "div")!), "a\nb\nc\nx")
        XCTAssertEqual(attr(first(parse("<p title=\"a\r\nb\rc\"></p>"), "p")!, "title"), "a\nb\nc")
        XCTAssertEqual(text(first(parse("<body>a&#13;b"), "body")!), "a\rb")
        // EOF inside tags drops them
        XCTAssertEqual(text(first(parse("<body>x<a b=c"), "body")!), "x")
        XCTAssertEqual(all(parse("<body>x<a b=c"), "a").count, 0)
        XCTAssertEqual(kids(first(parse("<body>x<div class=\"a"), "body")!).count, 1)
        XCTAssertEqual(text(first(parse("<body><script>a</script"), "script")!), "a</script")
    }

    // MARK: - tree construction

    func testAdoptionAgencyReordersMisnestedFormatting() {
        let d = parse("<!doctype html><body><p><b><i>x</b>y</i>z")
        XCTAssertEqual(dump(d), """
        | <!DOCTYPE html>
        | <html>
        |   <head>
        |   <body>
        |     <p>
        |       <b>
        |         <i>
        |           "x"
        |       <i>
        |         "y"
        |       "z"
        """)
    }

    func testAnchorInsideAnchorClosesTheOuterOne() {
        let d = parse("<!doctype html><body><a href=1>one<a href=2>two</a>")
        let a = all(d, "a")
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(a.map { attr($0, "href")! }, ["1", "2"])
        XCTAssertEqual(name(a[0].parent!), "body")
        XCTAssertEqual(name(a[1].parent!), "body")
    }

    func testFormattingIsSplitAcrossBlockBoundaries() {
        let d = parse("<!doctype html><body><b>1<p>2</b>3")
        XCTAssertEqual(all(d, "b").count, 2)
        XCTAssertEqual(text(all(d, "b")[1]), "2")
        XCTAssertEqual(text(first(d, "p")!), "23")
        XCTAssertEqual(name(all(d, "b")[0].parent!), "body")
        XCTAssertEqual(name(all(d, "b")[1].parent!), "p")
        let n = parse("<!doctype html><body><b>1<p>2</p>3</b>")
        XCTAssertEqual(all(n, "b").count, 1)
        XCTAssertEqual(name(first(n, "p")!.parent!), "b")
    }

    func testAdoptionAgencyDeepNesting() {
        // Noah's Ark: only three identical <b> are kept open.
        let d = parse("<!doctype html><body><b><b><b><b>x")
        XCTAssertEqual(all(d, "b").count, 4)
    }

    func testImpliedEndTags() {
        var d = parse("<!doctype html><body><p>a<div>b</div>")
        XCTAssertEqual(text(first(d, "p")!), "a")
        XCTAssertEqual(name(first(d, "div")!.parent!), "body")
        d = parse("<!doctype html><body><ul><li>a<li>b</ul>")
        XCTAssertEqual(all(d, "li").map { text($0) }, ["a", "b"])
        XCTAssertEqual(name(first(d, "li")!.parent!), "ul")
        d = parse("<!doctype html><body><dl><dt>a<dd>b<dt>c</dl>")
        XCTAssertEqual(kids(first(d, "dl")!).map { name($0) }, ["dt", "dd", "dt"])
        d = parse("<!doctype html><body><select><option>a<option>b</select>")
        XCTAssertEqual(kids(first(d, "select")!).map { name($0) }, ["option", "option"])
        d = parse("<!doctype html><table><tr><td>1<td>2<tr><td>3</table>")
        XCTAssertEqual(all(d, "tr").count, 2)
        XCTAssertEqual(all(d, "td").count, 3)
        XCTAssertEqual(kids(all(d, "tr")[0]).count, 2)
    }

    func testParagraphInsideButton() {
        var d = parse("<!doctype html><body><button><p>inside</p></button>")
        XCTAssertEqual(name(first(d, "p")!.parent!), "button")
        d = parse("<!doctype html><body><p>a<button><p>b")
        XCTAssertEqual(all(d, "p").count, 2)
        XCTAssertEqual(name(all(d, "p")[1].parent!), "button")
    }

    func testFosterParenting() {
        XCTAssertEqual(dump(parse("<!doctype html><body><table>text<tr><td>cell</table>")), """
        | <!DOCTYPE html>
        | <html>
        |   <head>
        |   <body>
        |     "text"
        |     <table>
        |       <tbody>
        |         <tr>
        |           <td>
        |             "cell"
        """)
        let e = parse("<!doctype html><body><table><b>bold</b><tr><td>c</table>")
        XCTAssertEqual(name(first(e, "b")!.parent!), "body")
        let w = parse("<!doctype html><body><table>\n  <tr><td>c</table>")
        XCTAssertEqual(name(first(w, "body")!.firstChild!), "table")
        // foster parenting through the adoption agency (a formatting element split inside a table)
        XCTAssertEqual(dump(parse("<!doctype html><body><b><table><tr><td></b>x")), """
        | <!DOCTYPE html>
        | <html>
        |   <head>
        |   <body>
        |     <b>
        |       <table>
        |         <tbody>
        |           <tr>
        |             <td>
        |               "x"
        """)
    }

    func testTableSectionsAndImplicitTbody() {
        var d = parse("<!doctype html><body><table><tr><td>a</table>")
        XCTAssertEqual(name(kids(first(d, "table")!)[0]), "tbody")
        d = parse("<!doctype html><table><caption>c</caption><colgroup><col></colgroup><thead><tr><th>h</thead><tbody><tr><td>d</table>")
        XCTAssertEqual(kids(first(d, "table")!).map { name($0) }, ["caption", "colgroup", "thead", "tbody"])
    }

    func testDuplicateHtmlHeadBodyTagsMergeAttributes() {
        let d = parse("<!doctype html><html lang=en><head></head><body id=b><html dir=rtl><body class=c id=second>x")
        XCTAssertEqual(all(d, "html").count + (name(kids(d).last!) == "html" ? 1 : 0), 2)
        let html = kids(d).last!
        XCTAssertEqual(attr(html, "lang"), "en")
        XCTAssertEqual(attr(html, "dir"), "rtl")
        let body = first(d, "body")!
        XCTAssertEqual(attr(body, "id"), "b")
        XCTAssertEqual(attr(body, "class"), "c")
    }

    func testImpliedHtmlHeadAndBodyAlwaysExist() {
        for s in ["", "<!doctype html>", "x", "<p>x", "<!-- c -->"] {
            let d = parse(s)
            XCTAssertNotNil(kids(d).first { name($0) == "html" }, s)
            XCTAssertEqual(all(d, "head").count, 1, s)
            XCTAssertEqual(all(d, "body").count, 1, s)
        }
    }

    func testTemplates() {
        var d = parse("<!doctype html><body><template><tr><td>x</td></tr></template>")
        let t = first(d, "template")!
        XCTAssertEqual(all(t, "tr").count, 1)
        XCTAssertEqual(text(first(t, "td")!), "x")
        XCTAssertEqual(all(d, "table").count, 0)
        XCTAssertEqual(t.childCount, 0)                       // contents live in the content fragment
        XCTAssertNotNil(t.templateContent)
        d = parse("<!doctype html><template><template><p>deep</p></template></template>")
        XCTAssertEqual(all(d, "template").count, 2)
        XCTAssertEqual(text(first(d, "p")!), "deep")
        XCTAssertEqual(dump(parse("<template><div>a</div></template>")), """
        | <html>
        |   <head>
        |     <template>
        |       content
        |         <div>
        |           "a"
        |   <body>
        """)
    }

    func testForms() {
        var d = parse("<!doctype html><body><form action=a><input name=x><form action=b><input name=y></form>")
        XCTAssertEqual(all(d, "form").count, 1)
        XCTAssertEqual(attr(first(d, "form")!, "action"), "a")
        XCTAssertEqual(all(d, "input").count, 2)
        d = parse("<!doctype html><body><table><form action=a><tr><td>x</table>")
        XCTAssertEqual(all(d, "form").count, 1)
        XCTAssertEqual(all(d, "td").count, 1)
    }

    func testSelect() {
        var d = parse("<!doctype html><body><select><option>1<div>nope</div><optgroup><option>2</select>")
        XCTAssertEqual(all(d, "div").count, 1)      // customizable select: ordinary content is allowed
        XCTAssertEqual(all(d, "option").count, 2)
        XCTAssertEqual(name(all(d, "option")[1].parent!), "optgroup")
        d = parse("<!doctype html><body><select><option>1<input name=x>")
        XCTAssertEqual(name(first(d, "input")!.parent!), "body")
        d = parse("<!doctype html><table><tr><td><select><option>a</select></td></tr></table>")
        XCTAssertEqual(name(first(d, "option")!.parent!), "select")
    }

    func testSelectedContentIsClonedFromTheSelectedOption() {
        let d = parse("<!doctype html><select><button><selectedcontent></button><option>X<option selected>Y<b>z</b>")
        XCTAssertEqual(text(first(d, "selectedcontent")!), "Yz")
        XCTAssertEqual(all(first(d, "selectedcontent")!, "b").count, 1)
        let e = parse("<!doctype html><select><button><selectedcontent></button><option>X<option>Y")
        XCTAssertEqual(text(first(e, "selectedcontent")!), "X")
    }

    func testRuby() {
        let d = parse("<!doctype html><body><ruby><rb>b<rt>t<rtc>c<rp>p</ruby>")
        XCTAssertEqual(kids(first(d, "ruby")!).map { name($0) }, ["rb", "rt", "rtc"])
        XCTAssertEqual(name(first(d, "rp")!.parent!), "rtc")
    }

    func testFramesetAndSpecials() {
        XCTAssertEqual(dump(parse("<!doctype html><frameset><frame>x <frame>y</frameset>")), """
        | <!DOCTYPE html>
        | <html>
        |   <head>
        |   <frameset>
        |     <frame>
        |     " "
        |     <frame>
        """)
        let d = parse("<!doctype html><body><div>x</div></br>")
        XCTAssertEqual(all(d, "br").count, 1)
        XCTAssertEqual(all(parse("<!doctype html><body><image src=a.png>"), "img").count, 1)
        let s = parse("<!doctype html><body><p>a</p></p></div></span>b")
        XCTAssertEqual(text(first(s, "body")!), "ab")
        XCTAssertEqual(all(s, "p").count, 2)
    }

    // MARK: - foreign content

    func testForeignContent() {
        let d = parse("<!doctype html><body><svg viewBox=\"0 0 24 24\" preserveAspectRatio=\"none\"><circle cx=1/></svg>")
        let svg = first(d, "svg")!
        XCTAssertEqual(svg.ns, JustNS.svg)
        XCTAssertEqual(attr(svg, "viewBox"), "0 0 24 24")
        XCTAssertNil(attr(svg, "viewbox"))
        XCTAssertEqual(attr(svg, "preserveAspectRatio"), "none")
        XCTAssertEqual(svg.attributeCount, 2)
        XCTAssertEqual(first(d, "circle")!.ns, JustNS.svg)
        for spelling in ["VIEWBOX", "viewbox", "ViewBox"] {
            let r = parse("<body><svg \(spelling)=\"1 2 3 4\"></svg>")
            XCTAssertEqual(attr(first(r, "svg")!, "viewBox"), "1 2 3 4", spelling)
        }
        let n = parse("<body><svg><linearGradient/><clipPath/><foreignObject><div>html</div></foreignObject></svg>")
        let s2 = first(n, "svg")!
        XCTAssertEqual(kids(s2).map { name($0) }, ["linearGradient", "clipPath", "foreignObject"])
        XCTAssertTrue(first(n, "linearGradient")!.has(JustNodeFlag.tagHasUpper))
        XCTAssertEqual(first(n, "div")!.ns, JustNS.html)
        let m = parse("<body><math><mi>x</mi><annotation-xml encoding=\"text/html\"><p>y</p></annotation-xml></math>")
        XCTAssertEqual(first(m, "math")!.ns, JustNS.mathml)
        XCTAssertEqual(first(m, "p")!.ns, JustNS.html)
        let b = parse("<!doctype html><body><svg><circle/><p>out</p>")
        XCTAssertEqual(first(b, "circle")!.ns, JustNS.svg)
        XCTAssertEqual(name(first(b, "p")!.parent!), "body")
        // xlink attributes carry their namespace id
        let x = parse("<svg><use xlink:href=\"#a\" xmlns:xlink=\"u\"/></svg>")
        let use = first(x, "use")!
        XCTAssertEqual(use.attributeFlags(at: 0), JustAttrNS.xlink)
        XCTAssertEqual(use.attributeFlags(at: 1), JustAttrNS.xmlns)
    }

    // MARK: - fragments

    func testFragmentParsing() {
        var f = fragment("<tr><td>a</td></tr>", "table")
        XCTAssertEqual(kids(f).map { name($0) }, ["tbody"])
        XCTAssertEqual(text(first(f, "td")!), "a")
        f = fragment("<tr><td>a</td></tr>", "tbody")
        XCTAssertEqual(name(kids(f)[0]), "tr")
        f = fragment("<td>a</td><td>b</td>", "tr")
        XCTAssertEqual(kids(f).map { name($0) }, ["td", "td"])
        f = fragment("<tr><td>a</td></tr>", "div")
        XCTAssertEqual(kids(f).count, 1)
        XCTAssertTrue(kids(f)[0].isText)
        f = fragment("<b>x</b>", "title")
        XCTAssertEqual(kids(f).count, 1)
        XCTAssertEqual(text(f), "<b>x</b>")
        f = fragment("a\r\nb\rc", "div")
        XCTAssertEqual(text(f), "a\nb\nc")
        f = fragment("<circle/><div>x</div>", "svg", ns: JustNS.svg)
        XCTAssertEqual(kids(f).map { name($0) }, ["circle", "div"])
        XCTAssertEqual(kids(f)[0].ns, JustNS.svg)
        XCTAssertEqual(kids(f)[1].ns, JustNS.html)
        f = fragment("<rect/><p>q</p><g><b>z</b></g>", "svg", ns: JustNS.svg)
        XCTAssertEqual(kids(f).map { name($0) }, ["rect", "p", "g", "b"])
        f = fragment("<mi>x</mi><div>y</div>t", "math", ns: JustNS.mathml)
        XCTAssertEqual(kids(f).map { name($0) }.prefix(2), ["mi", "div"])
        f = fragment("<td>a</td>", "template")
        XCTAssertEqual(kids(f).map { name($0) }, ["td"])
        // fragment-parsed scripts never run
        f = fragment("<script>1</script>", "div")
        XCTAssertTrue(first(f, "script")!.has(JustNodeFlag.scriptAlreadyStarted))
        let d = parse("<script>1</script>")
        XCTAssertFalse(first(d, "script")!.has(JustNodeFlag.scriptAlreadyStarted))
    }

    func testFragmentOwnerAndFormPointer() {
        let d = parse("<!doctype html><form id=f><div id=c></div></form>")
        let div = first(d, "div")!
        let f = JustHTMLParser.parseFragment(arena: arena, "<form id=inner><input>", context: div)
        held.append(f)
        // the context sits inside a form, so a nested <form> is dropped
        XCTAssertEqual(all(f, "form").count, 0)
        XCTAssertEqual(all(f, "input").count, 1)
        XCTAssertEqual(f.firstChild!.ownerDocument?.id, d.id)
    }

    // MARK: - declarative shadow DOM

    func testDeclarativeShadowDOM() {
        let d = parse("""
            <!doctype html><body>
            <div id=h1><template shadowrootmode=open shadowrootdelegatesfocus><b id=in1>x</b><slot></slot></template><i id=l1>light</i></div>
            <x-el id=h2><template shadowrootmode="closed" shadowrootclonable><p id=in2></p></template></x-el>
            <img id=h3><template shadowrootmode=open><u id=in3></u></template>
            <div id=h4><template shadowrootmode=bogus><s id=in4></s></template></div>
            <div id=h5><template shadowrootmode=open><em id=in5a></em></template><template shadowrootmode=open><em id=in5b></em></template></div>
            </body>
            """)
        let idAtom = arena.atom("id")
        func find(_ id: String) -> JustNodeRef? {
            var stack = [d]
            while let x = stack.popLast() {
                if x.isElement, attr(x, "id") == id { return x }
                var c = x.firstChild
                while let k = c { stack.append(k); c = k.nextSibling }
                if let sr = x.shadowRoot { stack.append(sr) }
            }
            _ = idAtom
            return nil
        }
        let h1 = find("h1")!
        let r1 = h1.shadowRoot!
        XCTAssertEqual(r1.ext!.pointee.shadowFlags,
                       JustHTMLShadowFlags.declarative | JustHTMLShadowFlags.open | JustHTMLShadowFlags.delegatesFocus)
        XCTAssertEqual(find("in1")!.parent, r1)
        XCTAssertFalse(kids(h1).contains { name($0) == "template" })
        XCTAssertEqual(kids(h1).map { name($0) }, ["i"])
        let h2 = find("h2")!
        XCTAssertEqual(h2.shadowRoot!.ext!.pointee.shadowFlags,
                       JustHTMLShadowFlags.declarative | JustHTMLShadowFlags.clonable)
        XCTAssertEqual(find("in2")!.parent, h2.shadowRoot)
        XCTAssertNil(find("h3")!.shadowRoot)
        XCTAssertNil(find("h4")!.shadowRoot)
        XCTAssertTrue(kids(find("h4")!).contains { name($0) == "template" })
        let h5 = find("h5")!
        XCTAssertNotNil(h5.shadowRoot)
        XCTAssertEqual(find("in5a")!.parent, h5.shadowRoot)
        XCTAssertTrue(kids(h5).contains { name($0) == "template" })
        XCTAssertTrue(h1.isConnected && r1.isConnected)
        // fragment parsing and DOMParser never attach one
        let fr = JustHTMLParser.parseFragment(arena: arena, "<div id=f><template shadowrootmode=open><b></b></template></div>", contextName: "body")
        held.append(fr)
        XCTAssertNil(first(fr, "div")!.shadowRoot)
        XCTAssertEqual(kids(first(fr, "div")!).map { name($0) }, ["template"])
        let dp = parse("<div id=d><template shadowrootmode=open><b></b></template></div>", dsd: false)
        XCTAssertNil(first(dp, "div")!.shadowRoot)
    }

    // MARK: - structure limits and leaks

    func testDepthCapMatchesWebKit() {
        let n = 600
        let d = parse(String(repeating: "<div>", count: n))
        var depth = 0
        var c = first(d, "body")
        while let x = c { depth += 1; c = x.lastElementChild() }
        // html (1) > body (2) > ... capped: html + 511 more open elements
        var maxDepth = 0
        var cur: JustNodeRef? = kids(d).first
        func deepest(_ x: JustNodeRef, _ dd: Int) {
            maxDepth = max(maxDepth, dd)
            var k = x.firstChild
            while let y = k { deepest(y, dd + 1); k = y.nextSibling }
        }
        if let r = cur { deepest(r, 1) }
        cur = nil
        XCTAssertLessThanOrEqual(maxDepth, 512)
        XCTAssertGreaterThan(maxDepth, 500)
        XCTAssertEqual(all(d, "div").count, n)
    }

    func testDeepStacksDoNotRecurse() {
        // 200k unclosed formatting elements / divs: iterative free, no recursion on parse or teardown.
        let d = parse(String(repeating: "<div><b>", count: 20_000))
        XCTAssertGreaterThan(arena.liveNodes, 500)
        _ = d
    }

    func testUTF16Input() {
        let u = Array("<p>é€ <b>x</p>".utf16)
        let d = u.withUnsafeBufferPointer { JustHTMLParser.parse(arena: arena, utf16: $0) }
        held.append(d)
        XCTAssertEqual(text(first(d, "p")!), "é€ x")
    }

    func testParsingStaysLinearOnALargeDocument() {
        let block = """
        <section class="row" data-index="1"><div class="col"><h2>Heading</h2>\
        <p>Some <b>bold</b> and <i>italic</i> text with an &amp; entity and a \
        <a href="/link/path?a=1&amp;b=2">link</a>.</p><ul><li>one<li>two<li>three</ul>\
        <table><tr><td>a<td>b<tr><td>c<td>d</table>\
        <svg viewBox="0 0 10 10"><circle cx="5" cy="5" r="4"/></svg>\
        <script>var x = "</scr" + "ipt>"; /* <!-- <script> --> */</script>\
        <noscript><picture><img src="fallback.png"></picture></noscript></div></section>
        """
        var small = "<!doctype html><html><body>"
        while small.utf8.count < 300_000 { small += block }
        small += "</body></html>"
        let large = small + small
        func time(_ h: String) -> Double {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let d = parse(h)
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            XCTAssertNotNil(first(d, "body"))
            return dt
        }
        _ = time("&amp;")
        let s = max(time(small), 0.01)
        let l = time(large)
        XCTAssertLessThan(l / s, 3.0, "doubling the input took \(l / s)x as long")
        let d = parse(small)
        XCTAssertEqual(all(d, "picture").count, 0)
        XCTAssertEqual(all(d, "circle").count, all(d, "section").count)
    }

    // MARK: - html5lib corpus

    static var corpusDir: String? {
        if let e = ProcessInfo.processInfo.environment["JUST_HTML5LIB_TREE_CONSTRUCTION"] { return e }
        let p = NSHomeDirectory() + "/go/pkg/mod/golang.org/x/net@v0.60.0/html/testdata/html5lib-tests/tree-construction"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    struct DatCase { var data = ""; var fragment: String?; var scriptOff = false; var document = ""; var file = ""; var index = 0 }

    static func parseDat(_ s: String, file: String) -> [DatCase] {
        var out: [DatCase] = []
        let lines = s.components(separatedBy: "\n")
        var cur: DatCase?
        var section = ""
        var buf: [String] = []
        func flushSection() {
            guard cur != nil else { return }
            switch section {
            case "#data": cur!.data = buf.joined(separator: "\n")
            case "#document-fragment": cur!.fragment = buf.joined(separator: "\n")
            case "#document":
                while let l = buf.last, l.isEmpty { buf.removeLast() }
                cur!.document = buf.joined(separator: "\n")
            default: break
            }
            buf = []
        }
        for l in lines {
            if l == "#data" {
                flushSection()
                if var c = cur { c.index = out.count; out.append(c) }
                cur = DatCase(); cur!.file = file
                section = "#data"
                continue
            }
            if cur != nil, l.hasPrefix("#"), ["#errors", "#new-errors", "#document-fragment", "#document", "#script-on", "#script-off"].contains(l) {
                flushSection()
                section = l
                if l == "#script-off" { cur!.scriptOff = true }
                continue
            }
            buf.append(l)
        }
        flushSection()
        if var c = cur { c.index = out.count; out.append(c) }
        return out
    }

    func runCase(_ c: DatCase) -> String {
        let localSink = JustSimpleAtomSink()
        let a = JustArena.create(sink: localSink)
        defer { a.destroy() }
        let opts = JustHTMLParseOptions(scriptingEnabled: !c.scriptOff, allowDeclarativeShadowRoots: false)
        var root: JustNodeRef
        var data = c.data
        if let fr = c.fragment {
            let parts = fr.split(separator: " ").map(String.init)
            var ns = JustNS.html
            var cname = parts[0]
            if parts.count == 2 { cname = parts[1]; ns = parts[0] == "svg" ? JustNS.svg : JustNS.mathml }
            root = JustHTMLParser.parseFragment(arena: a, data, contextName: cname, contextNS: ns, options: opts)
        } else {
            root = data.withUTF8 { JustHTMLParser.parse(arena: a, utf8: $0, options: opts) }
        }
        let out = html5libDump(a, localSink, root)
        root.release()
        if a.liveNodes != 0 || a.liveStrings != 0 { return out + "\n!!LEAK nodes=\(a.liveNodes) strings=\(a.liveStrings)" }
        return out
    }

    func testHTML5LibTreeConstruction() throws {
        guard let dir = Self.corpusDir else { throw XCTSkip("html5lib tree-construction corpus not found") }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".dat") }.sorted()
        var total = 0, failed = 0
        var perFile: [String] = []
        var report = ""
        for f in files {
            let s = try String(contentsOfFile: dir + "/" + f, encoding: .utf8)
            let cases = Self.parseDat(s, file: f)
            var ff = 0
            for c in cases {
                total += 1
                let got = runCase(c)
                if got != c.document {
                    ff += 1; failed += 1
                    if report.count < 60_000 {
                        report += "---- \(f) #\(c.index) fragment=\(c.fragment ?? "-")\n\(c.data.prefix(600))\nEXPECTED\n\(c.document.prefix(1200))\nGOT\n\(got.prefix(1200))\n"
                    }
                }
            }
            perFile.append("\(f): \(cases.count - ff)/\(cases.count)")
        }
        let summary = "html5lib tree-construction: \(total - failed)/\(total) pass\n" + perFile.joined(separator: "\n")
        try? (summary + "\n\n" + report).write(toFile: NSTemporaryDirectory() + "dom02_html5lib_report.txt", atomically: true, encoding: .utf8)
        print(summary)
        XCTAssertEqual(failed, 0, "\(failed) html5lib cases failed; see \(NSTemporaryDirectory())dom02_html5lib_report.txt")
    }

    // MARK: - fixtures and the JeffJS differential

    func testFixtureDifferential() throws {
        let fm = FileManager.default
        let root = NSHomeDirectory() + "/rn_fixtures"
        guard fm.fileExists(atPath: root) else { throw XCTSkip("no ~/rn_fixtures") }
        let names = try fm.contentsOfDirectory(atPath: root).sorted().filter { fm.fileExists(atPath: root + "/" + $0 + "/index.html") }
        let diffDir = ProcessInfo.processInfo.environment["JUST_DOM02_DIFF_DIR"]
        var times = ""
        var diffs: [String] = []
        for n in names {
            guard let data = fm.contents(atPath: root + "/" + n + "/index.html") else { continue }
            var best = Double.infinity
            var last: String = ""
            for rep in 0..<3 {
                let s = JustSimpleAtomSink()
                let a = JustArena.create(sink: s)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let d = data.withUnsafeBytes { raw in
                    JustHTMLParser.parse(arena: a, utf8: raw.bindMemory(to: UInt8.self))
                }
                let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                best = min(best, dt)
                if rep == 0 && diffDir != nil { last = canonicalDump(a, s, d) }
                d.release()
                XCTAssertEqual(a.liveNodes, 0, n)
                XCTAssertEqual(a.liveStrings, 0, n)
                a.destroy()
            }
            times += "\(n)\t\(data.count)\t\(String(format: "%.2f", best))\n"
            if let dd = diffDir {
                try? fm.createDirectory(atPath: dd + "/mine", withIntermediateDirectories: true)
                try last.write(toFile: dd + "/mine/\(n).txt", atomically: true, encoding: .utf8)
                if let theirs = try? String(contentsOfFile: dd + "/jeffjs/\(n).txt", encoding: .utf8), theirs != last { diffs.append(n) }
            }
        }
        if let dd = diffDir {
            try times.write(toFile: dd + "/mine_times.tsv", atomically: true, encoding: .utf8)
            try diffs.joined(separator: "\n").write(toFile: dd + "/diffs.txt", atomically: true, encoding: .utf8)
            print("differential: \(diffs.count) of \(names.count) pages differ: \(diffs)")
        }
    }
}

// MARK: - dumps

nonisolated func escDump(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\t", with: "\\t")
}

/// html5lib's tree-construction dump format (the `#document` section), without the trailing newline.
nonisolated func html5libDump(_ arena: JustArena, _ sink: JustSimpleAtomSink, _ root: JustNodeRef) -> String {
    var out: [String] = []
    func nm(_ a: UInt32) -> String { sink.name(of: a) ?? "?" }
    func walk(_ n: JustNodeRef, _ indent: Int) {
        let pad = "| " + String(repeating: " ", count: indent)
        switch n.type {
        case JustNodeType.element:
            var name = nm(n.tag)
            if n.ns == JustNS.svg { name = "svg " + name } else if n.ns == JustNS.mathml { name = "math " + name }
            out.append("\(pad)<\(name)>")
            var attrs: [(String, String)] = []
            for i in 0..<n.attributeCount {
                var an = nm(n.attributeName(at: i))
                if n.attributeFlags(at: i) != 0, let c = an.firstIndex(of: ":") { an.replaceSubrange(c...c, with: " ") }
                attrs.append((an, n.attributeValue(at: i).toString()))
            }
            for (k, v) in attrs.sorted(by: { $0.0 < $1.0 }) { out.append("\(pad)  \(k)=\"\(v)\"") }
            if let tc = n.templateContent {
                out.append("\(pad)  content")
                var c = tc.firstChild
                while let x = c { walk(x, indent + 4); c = x.nextSibling }
            }
        case JustNodeType.text: out.append("\(pad)\"\(n.data!.toString())\"")
        case JustNodeType.comment: out.append("\(pad)<!-- \(n.data!.toString()) -->")
        case JustNodeType.doctype:
            let name = n.attribute(arena.wk.name)!.toString()
            let p = n.attribute(arena.wk.publicId)!.toString(), s = n.attribute(arena.wk.systemId)!.toString()
            if p.isEmpty && s.isEmpty { out.append("\(pad)<!DOCTYPE \(name)>") }
            else { out.append("\(pad)<!DOCTYPE \(name) \"\(p)\" \"\(s)\">") }
        default: break
        }
        if n.type == JustNodeType.element && n.templateContent != nil { return }
        var c = n.firstChild
        while let x = c { walk(x, indent + 2); c = x.nextSibling }
    }
    var c = root.firstChild
    while let x = c { walk(x, 0); c = x.nextSibling }
    return out.joined(separator: "\n")
}

/// The canonical format shared with the JeffJS dumper of the differential (template contents inline).
nonisolated func canonicalDump(_ arena: JustArena, _ sink: JustSimpleAtomSink, _ root: JustNodeRef) -> String {
    var out = ""
    func nm(_ a: UInt32) -> String { sink.name(of: a) ?? "?" }
    // iterative: pages can be deep
    var stack: [(JustNodeRef, Int)] = []
    var c = root.lastChild
    while let x = c { stack.append((x, 0)); c = x.previousSibling }
    while let (n, depth) = stack.popLast() {
        let pad = String(repeating: " ", count: depth)
        switch n.type {
        case JustNodeType.element:
            var name = nm(n.tag)
            if n.ns == JustNS.svg { name = "svg:" + name } else if n.ns == JustNS.mathml { name = "math:" + name }
            out += "\(pad)<\(name)"
            var attrs: [(String, String)] = []
            for i in 0..<n.attributeCount { attrs.append((nm(n.attributeName(at: i)), n.attributeValue(at: i).toString())) }
            for (k, v) in attrs.sorted(by: { $0.0 < $1.0 }) { out += " \(escDump(k))=\"\(escDump(v))\"" }
            out += ">\n"
        case JustNodeType.text: out += "\(pad)\"\(escDump(n.data!.toString()))\"\n"
        case JustNodeType.comment: out += "\(pad)<!--\(escDump(n.data!.toString()))-->\n"
        case JustNodeType.doctype:
            out += "\(pad)<!DOCTYPE \(escDump(n.attribute(arena.wk.name)!.toString())) \(escDump(n.attribute(arena.wk.publicId)!.toString())) \(escDump(n.attribute(arena.wk.systemId)!.toString()))>\n"
        default: break
        }
        let host = n.templateContent ?? n
        var k = host.lastChild
        while let y = k { stack.append((y, depth + 1)); k = y.previousSibling }
    }
    return out
}
