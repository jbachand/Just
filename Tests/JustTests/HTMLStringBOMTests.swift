// HTMLStringBOMTests — a leading U+FEFF in a string handed to the HTML parser is a character, not a byte order mark.
// Only the decoder of the page's bytes drops a BOM (HTML §8.2.3.1, Encoding "decode"); innerHTML, the other fragment
// parses and DOMParser parse strings and keep it, as WebKit does. A dropped U+FEFF made a page's client render of
// HTML-string content differ from the server's text node, so React hydration failed (#425 / #418).
// `JUST_HTML_STRING_BOM_LEGACY=1` = every parse drops it (old behaviour).

import XCTest
@testable import Just

final class HTMLStringBOMTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var tree: JustLiveTree!
    private var doc: JustLiveID = .none
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        tree = JustLiveTree()
        doc = tree.parseDocument("\u{FEFF}<!DOCTYPE html><html><head></head><body><p id=p>\u{FEFF}x</p></body></html>")
        tree.setDocumentURL(doc, "https://example.test/")
        ctx.attachDocument(tree.hostNode(for: doc)!)
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil; tree = nil }

    private func run(_ src: String) -> String {
        let v = ctx.eval(source: "(function(){ try { \(src) } catch (e) { return e.name + ': ' + e.message } })()", filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return justErrorText(h, e)
        }
        return justToSwiftString(h, justToString(h, justDupped(v))) ?? "?"
    }

    func testDocumentParseDropsOnlyTheLeadingBOM() {
        // The page's own input: the leading BOM goes, one inside the text stays.
        XCTAssertEqual(run("return document.doctype.name + ' ' + document.getElementById('p').firstChild.data.charCodeAt(0)"), "html 65279")
    }

    func testFragmentParsesKeepALeadingBOM() {
        let probes = [
            "var d = document.createElement('div'); d.innerHTML = '\\uFEFFa<b>b</b>'; return d.firstChild.data.length + ' ' + d.firstChild.data.charCodeAt(0)",
            "var t = document.createElement('template'); t.innerHTML = '\\uFEFFa'; return t.content.firstChild.data.length + ' ' + t.content.firstChild.data.charCodeAt(0)",
            "var d = document.createElement('div'); d.insertAdjacentHTML('beforeend', '\\uFEFFa'); return d.firstChild.data.length + ' ' + d.firstChild.data.charCodeAt(0)",
            "var f = document.createRange().createContextualFragment('\\uFEFFa'); return f.firstChild.data.length + ' ' + f.firstChild.data.charCodeAt(0)",
        ]
        for p in probes { XCTAssertEqual(run(p), "2 65279", p) }
    }

    func testDOMParserKeepsALeadingBOM() {
        XCTAssertEqual(run("var d = new DOMParser().parseFromString('\\uFEFFa', 'text/html'); return d.body.textContent.length + ' ' + d.body.textContent.charCodeAt(0)"), "2 65279")
    }

    func testFragmentParserKeepsBOMAtArenaLevel() {
        let sink = JustSimpleAtomSink()
        let arena = JustArena.create(sink: sink)
        defer { arena.destroy() }
        let f = JustHTMLParser.parseFragment(arena: arena, "\u{FEFF}a", contextName: "body", contextNS: JustNS.html,
                                             options: JustHTMLParseOptions(scriptingEnabled: true, allowDeclarativeShadowRoots: false))
        XCTAssertEqual(f.firstChild?.data?.toString(), "\u{FEFF}a")
        f.release()
        let d = JustHTMLParser.parse(arena: arena, "\u{FEFF}<p>a")
        XCTAssertNil(d.firstChild.flatMap { $0.isText ? $0 : nil }, "a document parse drops the BOM")
        d.release()
    }
}
