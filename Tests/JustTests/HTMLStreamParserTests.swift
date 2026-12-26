// HTMLStreamParserTests: the streaming parser (Sources/Just/DOM/HTMLStreamParser.swift) and its JustLiveTree front
// (Sources/Just/API/LiveTreeWrite.swift).
//
//  * chunking invariance: any split of an input (every byte boundary that is a character boundary, sizes 1...n,
//    seeded random splits) builds the tree the one-shot `JustHTMLParser.parse` builds: hand cases for splits inside
//    tags, attributes, entities, comments, DOCTYPE, CDATA, <script>/<style>/<title>/<textarea> text, <plaintext>,
//    <pre> newlines, CR LF, the BOM; the html5lib tree-construction corpus (when on disk); ~/rn_fixtures pages.
//  * scripts: `.script` at each HTML </script>, input after it not parsed until `advance` is called again;
//    `document.write` re-entrancy at the insertion point (written markup before the rest of the input, split writes,
//    nested written scripts reported in order, a write that leaves a tag open).
//  * leaks: every arena ends with 0 live nodes / strings.

import XCTest
@testable import Just

final class HTMLStreamParserTests: XCTestCase {

    // MARK: helpers

    /// One-shot parse dump.
    func oneShot(_ html: String, scripting: Bool = true, canonical: Bool = false) -> String {
        let sink = JustSimpleAtomSink()
        let a = JustArena.create(sink: sink)
        defer { a.destroy() }
        let d = JustHTMLParser.parse(arena: a, html, options: JustHTMLParseOptions(scriptingEnabled: scripting))
        let out = (canonical ? canonicalDump(a, sink, d) : html5libDump(a, sink, d)) + "\nquirks=\(d.quirksMode)"
        d.release()
        XCTAssertEqual(a.liveNodes, 0)
        return out
    }

    /// Streams `pieces` (scripts are skipped: `.script` just continues) and dumps the document.
    func streamed(_ pieces: [String], scripting: Bool = true, canonical: Bool = false,
                  scripts: UnsafeMutablePointer<Int>? = nil) -> String {
        let sink = JustSimpleAtomSink()
        let a = JustArena.create(sink: sink)
        defer { a.destroy() }
        let d = a.createDocument()
        var p: JustHTMLStreamParser? = JustHTMLStreamParser(arena: a, document: d,
                                                            options: JustHTMLParseOptions(scriptingEnabled: scripting))
        func drain(until final: Bool) {
            while true {
                switch p!.advance() {
                case .inputNeeded: if final { XCTFail("inputNeeded after closeInput") }; return
                case .script: scripts?.pointee += 1
                case .finished: return
                }
            }
        }
        for piece in pieces { p!.write(piece, atInsertionPoint: false); drain(until: false) }
        p!.closeInput()
        drain(until: true)
        let out = (canonical ? canonicalDump(a, sink, d) : html5libDump(a, sink, d)) + "\nquirks=\(d.quirksMode)"
        p = nil
        d.release()
        XCTAssertEqual(a.liveNodes, 0, "node leak")
        XCTAssertEqual(a.liveStrings, 0, "string leak")
        return out
    }

    /// Splits at character offsets.
    func split(_ s: String, at cuts: [Int]) -> [String] {
        let chars = Array(s)
        var out: [String] = []
        var last = 0
        for c in cuts.sorted() where c > last && c < chars.count { out.append(String(chars[last..<c])); last = c }
        out.append(String(chars[last...]))
        return out
    }

    func chunks(_ s: String, size: Int) -> [String] {
        let chars = Array(s)
        return stride(from: 0, to: chars.count, by: size).map { String(chars[$0..<min($0 + size, chars.count)]) }
    }

    struct Rng { var s: UInt64; mutating func next(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % UInt64(max(n, 1))) } }

    func randomSplits(_ s: String, seed: UInt64, maxPieces: Int) -> [String] {
        var r = Rng(s: seed)
        let n = s.count
        let k = r.next(maxPieces) + 1
        return split(s, at: (0..<k).map { _ in r.next(n) })
    }

    /// Every two-way split, every chunk size up to 12, and random splits match the one-shot tree.
    func assertInvariant(_ html: String, scripting: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        let want = oneShot(html, scripting: scripting)
        let n = html.count
        for c in 0...n {
            let got = streamed(split(html, at: [c]), scripting: scripting)
            if got != want { XCTFail("split at \(c) of \(html.debugDescription)\nwant\n\(want)\ngot\n\(got)", file: file, line: line); return }
        }
        for size in 1...min(12, max(n, 1)) {
            let got = streamed(chunks(html, size: size), scripting: scripting)
            if got != want { XCTFail("chunks of \(size): \(html.debugDescription)\nwant\n\(want)\ngot\n\(got)", file: file, line: line); return }
        }
        for seed in 0..<20 {
            let got = streamed(randomSplits(html, seed: UInt64(seed), maxPieces: 8), scripting: scripting)
            if got != want { XCTFail("random seed \(seed): \(html.debugDescription)\nwant\n\(want)\ngot\n\(got)", file: file, line: line); return }
        }
    }

    // MARK: chunking invariance

    func testSplitsInsideTagsAndAttributes() {
        assertInvariant(#"<!DOCTYPE html><html lang="en"><head><meta charset=utf-8><title>T &amp; t</title></head><body class="a b" data-x='1>2'><div id=x>hi<br/><img src=a.png alt="a&quot;b">there</div></body></html>"#)
        assertInvariant(#"<p class="unterminated>text"#)
        assertInvariant(#"<div><a href="/x?a=1&b=2&amp;c=3">link &notin; &not; &#x41;&#65;&#0; &#x110000;</a></div>"#)
        assertInvariant("<p>caf\u{e9} \u{1F600} \u{4E2D}\u{6587}</p><b>x</b>")
        assertInvariant("<table><tr><td>a</td> <td>b</td></tr>text<tr><td>c</table><p>after")
        assertInvariant("<b><i>x</b>y</i>z<p>1<b>2<p>3</b>4")
        assertInvariant("< p>lt <3 and </ x> and </> and <?pi?> done")
    }

    func testSplitsInsideCommentsDoctypeCDATA() {
        assertInvariant("<!DOCTYPE html PUBLIC \"-//W3C//DTD HTML 4.01//EN\" \"http://www.w3.org/TR/html4/strict.dtd\"><p>q")
        assertInvariant("<!DOCTYPE html PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\"><p>quirks")
        assertInvariant("<!doctype html><!-- a -- b --><!----><!-- x --!><!--><!---><p>t<!-- open")
        assertInvariant("<p>x<! bogus ><!-x-></p>")
        assertInvariant("<svg><![CDATA[ a < b ]]><title>s</title><foreignObject><p>h</p></foreignObject></svg><math><mi>x</mi></math>")
        assertInvariant("<p><![CDATA[not cdata]]></p>")
        assertInvariant("<!DOCTYPE")
    }

    func testSplitsInsideRawText() {
        assertInvariant("<script>if (a < b && c) { x = '</scr' + 'ipt>'; }</script><p>after</p>")
        assertInvariant("<script><!-- <script> x </script> y --></script><p>z")
        assertInvariant("<script>var s = '<!--'; </SCRIPT ><p>case</p>")
        assertInvariant("<style>a > b { content: '</sty'; } p::after{content:'&amp;'}</style><p>s</p>")
        assertInvariant("<title>a &amp; b </tit</title><textarea>\nline &lt;1&gt; </textare</textarea>")
        assertInvariant("<xmp><b>x</b></xmp><noscript><p>ns</p></noscript><iframe><p>if</p></iframe>")
        assertInvariant("<pre>\n\nkeep</pre><listing>\nl</listing>")
        assertInvariant("<p>a</p><plaintext><b>all </plaintext> text")
        assertInvariant("<script>unterminated <!-- <script> ")
    }

    func testNoscriptWithScriptingOff() {
        assertInvariant("<head><noscript><link rel=x><style>a{}</style></noscript></head><body><noscript><p>shown</p></noscript>", scripting: false)
    }

    func testNormalisationCRLFAndBOM() {
        let html = "\u{FEFF}<p>a\r\nb\rc\r\r\nd</p>\r\n<pre>\r\nx</pre>"
        let want = oneShot(html)
        // Splits between \r and \n (Character treats "\r\n" as one, so split the bytes by hand).
        let pieces = ["\u{FEFF}<p>a\r", "\nb\r", "c\r", "\r", "\nd</p>\r", "\n<pre>\r", "\nx</pre>"]
        XCTAssertEqual(streamed(pieces), want)
        XCTAssertEqual(streamed(["\u{FEFF}", "<p>a\r\nb\rc\r\r\nd</p>\r\n<pre>\r\nx</pre>"]), want)
        assertInvariant(html)
    }

    func testTemplatesAndDeclarativeShadowRoots() {
        let html = #"<template id=t><tr><td>x</td></tr></template><div><template shadowrootmode="open"><b>in</b><slot></slot></template><i>light</i></div>"#
        let want = oneShot(html, canonical: true)
        for size in [1, 2, 3, 7, 13] { XCTAssertEqual(streamed(chunks(html, size: size), canonical: true), want, "size \(size)") }
        assertInvariant(html)
    }

    func testLongScriptAndCommentInManyChunksWaitOncePerChunk() {
        var body = ""
        for i in 0..<4000 { body += "var v\(i) = \(i) < 3 ? '<x>' : 1;\n" }
        let html = "<p>a</p><script>" + body + "</script><!--" + String(repeating: "c", count: 50_000) + "--><p>b</p>"
        let want = oneShot(html)
        let sink = JustSimpleAtomSink()
        let a = JustArena.create(sink: sink)
        defer { a.destroy() }
        let d = a.createDocument()
        var p: JustHTMLStreamParser? = JustHTMLStreamParser(arena: a, document: d)
        var scripts = 0
        let pieces = chunks(html, size: 512)
        for piece in pieces {
            p!.write(piece, atInsertionPoint: false)
            while case .script = p!.advance() { scripts += 1 }
        }
        p!.closeInput()
        while true { if case .finished = p!.advance() { break } else { scripts += 1 } }
        XCTAssertEqual(scripts, 1)
        XCTAssertLessThanOrEqual(p!.rollbacks, pieces.count + 8)
        XCTAssertEqual(html5libDump(a, sink, d) + "\nquirks=\(d.quirksMode)", want)
        p = nil
        d.release()
        XCTAssertEqual(a.liveNodes, 0)
    }

    func testTextAppearsBeforeTheChunkEnds() {
        let sink = JustSimpleAtomSink()
        let a = JustArena.create(sink: sink)
        defer { a.destroy() }
        let d = a.createDocument()
        var p: JustHTMLStreamParser? = JustHTMLStreamParser(arena: a, document: d)
        p!.write("<p>Hello wor", atInsertionPoint: false)
        _ = p!.advance()
        XCTAssertTrue(html5libDump(a, sink, d).contains("\"Hello wor\""))
        p!.write("ld &am", atInsertionPoint: false)
        _ = p!.advance()
        XCTAssertTrue(html5libDump(a, sink, d).contains("\"Hello world \""), html5libDump(a, sink, d))
        p!.write("p; <b", atInsertionPoint: false)
        _ = p!.advance()
        XCTAssertTrue(html5libDump(a, sink, d).contains("\"Hello world & \""))
        XCTAssertFalse(html5libDump(a, sink, d).contains("<b>"))
        p!.write(">x", atInsertionPoint: false)
        _ = p!.advance()
        XCTAssertTrue(html5libDump(a, sink, d).contains("<b>"))
        p = nil
        d.release()
    }

    // MARK: corpora

    func testHTML5LibCorpusStreamed() throws {
        guard let dir = HTMLParserTests.corpusDir else { throw XCTSkip("html5lib tree-construction corpus not found") }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".dat") }.sorted()
        var total = 0, failed = 0
        var report = ""
        for f in files {
            let cases = HTMLParserTests.parseDat(try String(contentsOfFile: dir + "/" + f, encoding: .utf8), file: f)
            for c in cases where c.fragment == nil {
                total += 1
                let want = oneShot(c.data, scripting: !c.scriptOff)
                var bad: String?
                for pieces in [chunks(c.data, size: 1), chunks(c.data, size: 3), randomSplits(c.data, seed: UInt64(total), maxPieces: 6)] {
                    let got = streamed(pieces, scripting: !c.scriptOff)
                    if got != want { bad = got; break }
                }
                if let bad {
                    failed += 1
                    if report.count < 40_000 { report += "---- \(f) #\(c.index)\n\(c.data.prefix(400))\nWANT\n\(want.prefix(800))\nGOT\n\(bad.prefix(800))\n" }
                }
            }
        }
        print("html5lib streamed: \(total - failed)/\(total) match the one-shot parse")
        if failed > 0 { print(report) }
        XCTAssertEqual(failed, 0)
    }

    func testFixturePagesStreamed() throws {
        let fm = FileManager.default
        let root = NSHomeDirectory() + "/rn_fixtures"
        guard fm.fileExists(atPath: root) else { throw XCTSkip("no ~/rn_fixtures") }
        let names = try fm.contentsOfDirectory(atPath: root).sorted().filter { fm.fileExists(atPath: root + "/" + $0 + "/index.html") }
        var checked = 0
        var differ: [String] = []
        var oneMs = 0.0, streamMs = 0.0
        for n in names.prefix(JustTestEnv.scale(full: 120, fast: 30)) {
            guard let data = fm.contents(atPath: root + "/" + n + "/index.html"),
                  let html = String(data: data, encoding: .utf8) else { continue }
            checked += 1
            let t0 = DispatchTime.now().uptimeNanoseconds
            let want = oneShot(html, canonical: true)
            let t1 = DispatchTime.now().uptimeNanoseconds
            var r = Rng(s: UInt64(checked))
            var pieces: [String] = []
            var rest = Substring(html)
            while !rest.isEmpty {
                let k = min(rest.count, 200 + r.next(4000))
                pieces.append(String(rest.prefix(k)))
                rest = rest.dropFirst(k)
            }
            let t2 = DispatchTime.now().uptimeNanoseconds
            let got = streamed(pieces, canonical: true)
            let t3 = DispatchTime.now().uptimeNanoseconds
            oneMs += Double(t1 - t0) / 1e6
            streamMs += Double(t3 - t2) / 1e6
            if got != want { differ.append(n) }
        }
        print(String(format: "fixtures streamed: %d pages, %d differ %@; one-shot %.1f ms, streamed %.1f ms (dumps included)",
                     checked, differ.count, differ.description, oneMs, streamMs))
        XCTAssertEqual(differ, [])
    }

    // MARK: scripts and document.write

    /// Drives a stream like an embedder: `scripts[text]` is run for a script whose text is `text` (it may write).
    final class Host {
        let sink = JustSimpleAtomSink()
        let arena: JustArena
        let doc: JustNodeRef
        var parser: JustHTMLStreamParser!
        var ran: [String] = []
        var behaviours: [String: (Host) -> Void] = [:]
        var deferredScripts: [JustNodeRef] = []
        var depth = 0
        init() {
            arena = JustArena.create(sink: sink)
            doc = arena.createDocument()
            parser = JustHTMLStreamParser(arena: arena, document: doc)
        }
        func text(_ el: JustNodeRef) -> String {
            var s = ""
            var c = el.firstChild
            while let x = c { if x.type == JustNodeType.text { s += x.data!.toString() }; c = x.nextSibling }
            return s
        }
        /// `document.write` from a running script: insert, then parse up to the insertion point.
        func write(_ s: String) {
            parser.write(s, atInsertionPoint: true)
            pump()
        }
        /// Parses; a script found while another runs (nested) is held and runs after the writer returns.
        func pump() {
            // A pending parsing-blocking script (found by a nested parse) pauses the parser until it ran.
            if !deferredScripts.isEmpty { return }
            while true {
                switch parser.advance() {
                case .inputNeeded, .finished: return
                case .script(let el):
                    if depth > 0 { el.retain(); deferredScripts.append(el); return }
                    run(el)
                }
            }
        }
        func run(_ el: JustNodeRef) {
            var next: JustNodeRef? = el
            while let s = next {
                next = nil
                let t = text(s)
                ran.append(t)
                depth += 1
                parser.duringScript { behaviours[t]?(self) }
                depth -= 1
                if !deferredScripts.isEmpty {
                    let n = deferredScripts.removeFirst()
                    n.release()
                    next = n
                }
            }
        }
        func feed(_ s: String) { parser.write(s, atInsertionPoint: false); pump() }
        func end() { parser.closeInput(); pump() }
        var dump: String { html5libDump(arena, sink, doc) }
        func destroy() -> Int {
            parser = nil
            doc.release()
            let live = arena.liveNodes
            arena.destroy()
            return live
        }
    }

    func testScriptPausesParsing() {
        let sink = JustSimpleAtomSink()
        let a = JustArena.create(sink: sink)
        defer { a.destroy() }
        let d = a.createDocument()
        var p: JustHTMLStreamParser? = JustHTMLStreamParser(arena: a, document: d)
        p!.write("<p>a</p><script>one</script><p>b</p><svg><script>svg</script></svg><script>two</script><p>c", atInsertionPoint: false)
        guard case .script(let s1) = p!.advance() else { return XCTFail("no first script") }
        XCTAssertEqual(s1.firstChild?.data?.toString(), "one")
        XCTAssertFalse(html5libDump(a, sink, d).contains("\"b\""), "parsed past the script")
        guard case .script(let s2) = p!.advance() else { return XCTFail("no second script") }
        XCTAssertEqual(s2.firstChild?.data?.toString(), "two")   // the SVG script is not an HTML script
        XCTAssertTrue(html5libDump(a, sink, d).contains("\"b\""))
        if case .inputNeeded = p!.advance() {} else { XCTFail("expected inputNeeded") }
        p!.closeInput()
        if case .finished = p!.advance() {} else { XCTFail("expected finished") }
        XCTAssertTrue(html5libDump(a, sink, d).contains("\"c\""))
        p = nil
        d.release()
        XCTAssertEqual(a.liveNodes, 0)
    }

    func testDocumentWriteInsertsBeforeTheRestOfTheInput() {
        let h = Host()
        h.behaviours["w"] = { $0.write("<i>written</i>") }
        h.feed("<body><p>a</p><script>w</script><p>b</p>")
        h.end()
        XCTAssertEqual(h.ran, ["w"])
        XCTAssertEqual(h.dump, """
            | <html>
            |   <head>
            |   <body>
            |     <p>
            |       "a"
            |     <script>
            |       "w"
            |     <i>
            |       "written"
            |     <p>
            |       "b"
            """)
        XCTAssertEqual(h.destroy(), 0)
    }

    func testDocumentWriteSplitAcrossCallsAndOpenAtReturn() {
        let h = Host()
        // The tag is only complete after the second write; the third leaves a <table> open across the return.
        h.behaviours["w"] = { $0.write("<di"); $0.write("v id=d>in"); $0.write("</div><table><tr><td>cell") }
        h.feed("<body><script>w</script>after</td></tr></table><p>end")
        h.end()
        let want = oneShot("<body><script>w</script><div id=d>in</div><table><tr><td>cellafter</td></tr></table><p>end")
        XCTAssertEqual(h.dump + "\nquirks=\(h.doc.quirksMode)", want)
        XCTAssertEqual(h.destroy(), 0)
    }

    func testNestedWrittenScriptsRunInOrder() {
        let h = Host()
        // a writes a script b and more text; b writes c's markup; a's second write lands after b's output.
        h.behaviours["a"] = { h in
            h.write("<script>b</script>[a1]")
            h.write("[a2]")
        }
        h.behaviours["b"] = { $0.write("[b1]<script>c</script>[b2]") }
        h.behaviours["c"] = { $0.write("[c1]") }
        h.feed("<body><script>a</script>[net]")
        h.end()
        XCTAssertEqual(h.ran, ["a", "b", "c"])
        // HTML §8.4.3: b is pending when a writes "[a2]" (not parsed then); b runs after a returns and writes at its
        // own insertion point (before "[a1]"), c likewise before "[b2]".
        let body = h.dump.components(separatedBy: "\n").filter { $0.contains("\"[") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "| ")) }
        XCTAssertEqual(body, ["\"[b1]\"", "\"[c1][b2][a1][a2][net]\""])
        XCTAssertEqual(h.destroy(), 0)
    }

    func testWriteChunkedNetworkAroundScripts() {
        // The same document, network-chunked at every size, with a script that writes.
        let html = "<!doctype html><p>x</p><script>w</script><p>y &amp; z</p><script>w</script><b>end</b>"
        var want: String?
        for size in 1...20 {
            let h = Host()
            h.behaviours["w"] = { $0.write("<em>w</em>") }
            for piece in chunks(html, size: size) { h.feed(piece) }
            h.end()
            XCTAssertEqual(h.ran, ["w", "w"], "size \(size)")
            if let want { XCTAssertEqual(h.dump, want, "size \(size)") } else { want = h.dump }
            XCTAssertEqual(h.destroy(), 0)
        }
        XCTAssertTrue(want?.contains("<em>") ?? false)
    }

    // MARK: JustLiveTree front

    func testLiveDocumentWriterBuildsTheParseDocumentTree() {
        let html = #"<!DOCTYPE html><html><head><title>t</title><style>p{color:red}</style></head><body><div id="a" class="x y">hi &amp; bye<span>s</span></div><script>var a = 1 < 2;</script><p>after</p></body></html>"#
        let ref = JustLiveTree()
        ref.parseDocument(html)
        let want = ref.outerHTML(ref.childElements(ref.document).first!)

        let t = JustLiveTree()
        let doc = t.createDocument()
        XCTAssertTrue(t.setDocument(doc))
        var mutations = 0
        t.mutationHook = { m in if m.kind == .childList, m.target == doc { mutations += 1 } }
        let w = JustLiveDocumentWriter(tree: t, document: doc)
        var scripts: [JustLiveID] = []
        var v = t.version
        for piece in chunks(html, size: 9) {
            w.write(piece)
            loop: while true {
                switch w.advance() {
                case .inputNeeded: break loop
                case .script(let s): scripts.append(s)
                case .finished: XCTFail("finished early")
                }
            }
            XCTAssertGreaterThanOrEqual(t.version, v)
            v = t.version
        }
        w.closeInput()
        XCTAssertEqual(w.advance(), .finished)
        XCTAssertTrue(w.isFinished)
        XCTAssertEqual(scripts.count, 1)
        XCTAssertEqual(t.localName(scripts[0]), "script")
        XCTAssertEqual(t.outerHTML(t.childElements(doc).first!), want)
        XCTAssertEqual(t.quirksMode(doc), .noQuirks)
        XCTAssertGreaterThan(mutations, 0)
        XCTAssertEqual(t.querySelector(doc, "#a").map { t.classNames($0) }, ["x", "y"])
    }

    func testLiveDocumentWriterWriteDuringScript() {
        let t = JustLiveTree()
        let doc = t.createDocument()
        let w = JustLiveDocumentWriter(tree: t, document: doc)
        w.write("<body><script>s</script><p>net</p>")
        guard case .script(let s) = w.advance() else { return XCTFail("no script") }
        XCTAssertEqual(t.textContent(s), "s")
        w.duringScript {
            w.write("<p id=w>written</p>", atInsertionPoint: true)
            XCTAssertEqual(w.advance(), .inputNeeded)
            // document.write's nodes are readable before the script returns; the network input is not parsed yet.
            XCTAssertNotNil(t.querySelector(doc, "#w"))
            XCTAssertEqual(t.querySelectorAll(doc, "p").count, 1)
        }
        w.closeInput()
        XCTAssertEqual(w.advance(), .finished)
        XCTAssertEqual(t.querySelectorAll(doc, "p").map { t.textContent($0) }, ["written", "net"])
    }

    func testLiveDocumentWriterOnADeadDocument() {
        let t = JustLiveTree()
        let w = JustLiveDocumentWriter(tree: t, document: .none)
        w.write("<p>x")
        XCTAssertEqual(w.advance(), .finished)
    }
}
