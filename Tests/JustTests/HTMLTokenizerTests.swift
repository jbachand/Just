// HTMLTokenizerTests: DOM-01. The tokenizer (Sources/Just/DOM/HTMLTokenizer.swift) and the packed entity
// table (HTMLEntities.swift). Cases are the HTML Standard tokenizer edge cases the JeffJS tokenizer encodes
// (html5lib tokenizer JSON is not available locally), rendered as html5lib-style token strings.

import XCTest
@testable import Just

/// Test atom sink: interns names in a dictionary (tests only; the engine uses its atom table).
nonisolated struct TestAtomSink: JustHTMLAtomSink {
    final class Table { var ids: [String: UInt32] = [:]; var names: [String] = [] }
    let table = Table()
    mutating func atom(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt32 {
        let s = String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
        if let id = table.ids[s] { return id }
        let id = UInt32(table.names.count)
        table.ids[s] = id; table.names.append(s)
        return id
    }
}

nonisolated func htmlTokens(_ html: String, cdata: Bool = false, steps: Bool = true) -> [String] {
    var u = Array(html.utf8)
    return u.withUnsafeMutableBufferPointer { buf in htmlTokens(bytes: UnsafeBufferPointer(buf), cdata: cdata, steps: steps) }
}

nonisolated func render<S: JustHTMLAtomSink>(_ tk: borrowing JustHTMLTokenizer<S>, _ names: [String], _ b: UnsafeBufferPointer<UInt8>) -> String {
    String(decoding: b, as: UTF8.self)
}

nonisolated func htmlTokens(bytes: UnsafeBufferPointer<UInt8>, cdata: Bool = false, steps: Bool = true) -> [String] {
    let sink = TestAtomSink()
    var tk = JustHTMLTokenizer(utf8: bytes, sink: sink)
    return drain(&tk, sink, cdata: cdata, steps: steps)
}

nonisolated func drain(_ tk: inout JustHTMLTokenizer<TestAtomSink>, _ sink: TestAtomSink, cdata: Bool, steps: Bool) -> [String] {
    tk.allowCDATA = cdata
    var out: [String] = []
    func str(_ s: JustHTMLSlice) -> String { String(decoding: tk.bytes(s), as: UTF8.self) }
    while true {
        let k = tk.next()
        let t = tk.token
        switch k {
        case .eof: return out
        case .text:
            let s = str(t.data)
            if let last = out.last, last.hasPrefix("T:") { out[out.count - 1] = last + s } else { out.append("T:" + s) }
        case .comment: out.append("C:" + str(t.data))
        case .endTag: out.append("E:" + sink.table.names[Int(t.nameAtom)])
        case .startTag:
            let name = sink.table.names[Int(t.nameAtom)]
            var r = "S:" + name
            for i in 0..<t.attrCount {
                let a = tk.attr(i)
                r += " " + sink.table.names[Int(a.nameAtom)] + "=" + str(a.value)
            }
            if t.selfClosing { r += " /" }
            out.append(r)
            if steps {
                switch name {
                case "script": tk.contentState = .scriptData
                case "style", "xmp", "iframe", "noembed", "noframes", "noscript": tk.contentState = .rawtext
                case "title", "textarea": tk.contentState = .rcdata
                case "plaintext": tk.contentState = .plaintext
                default: break
                }
            }
        case .doctype:
            var r = "D:" + (t.hasName ? sink.table.names[Int(t.nameAtom)] : "<none>")
            r += "|" + (t.hasPublicID ? str(t.publicID) : "<none>")
            r += "|" + (t.hasSystemID ? str(t.systemID) : "<none>")
            r += t.forceQuirks ? "|quirks" : ""
            out.append(r)
        }
    }
}

final class HTMLTokenizerTests: XCTestCase {
    private func check(_ html: String, _ expected: [String], cdata: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(htmlTokens(html, cdata: cdata), expected, html.debugDescription, file: file, line: line)
    }

    // MARK: tags and attributes
    func testBasicTags() {
        check("<p>Hi</p>", ["S:p", "T:Hi", "E:p"])
        check("<DIV Class=A ID='b' data-x=\"c d\">", ["S:div class=A id=b data-x=c d"])
        check("<br/>", ["S:br /"])
        check("<br />", ["S:br /"])
        check("<a b>", ["S:a b="])
        check("<a b=c d>", ["S:a b=c d="])
    }
    func testAttributeQuirks() {
        check("<a href=/foo/>", ["S:a href=/foo/"])               // `/` is ordinary in an unquoted value
        check("<a =b>", ["S:a =b="])                              // `=` starts the name
        check("<a b=1 b=2 B=3>", ["S:a b=1"])                     // first duplicate wins
        check("<a b=\"x\"c=d>", ["S:a b=x c=d"])
        check("<a / b>", ["S:a b="])
        check("<a b = c>", ["S:a b=c"])
        check("<a b='1\"2'>", ["S:a b=1\"2"])
    }
    func testEndTagsAttributesDiscarded() {
        check("</a b=c>", ["E:a"])
        check("</A>", ["E:a"])
    }
    func testEOFInTagDropsTag() {
        check("x<a b=c", ["T:x"])
        check("<a", [])
        check("<a b=\"c", [])
        check("<a b", [])
        check("</a", [])
        check("<a b='c' /", [])
    }
    func testTagOpenEdges() {
        check("<", ["T:<"])
        check("</", ["T:</"])
        check("</>", [])
        check("a</>b", ["T:ab"])
        check("<3", ["T:<3"])
        check("a<3b", ["T:a<3b"])
        check("</ x>", ["C: x"])
        check("<?php echo?>", ["C:?php echo?"])
    }
    func testNULInNames() {
        check("<a\u{0}b c\u{0}d=e\u{0}f>", ["S:a\u{FFFD}b c\u{FFFD}d=e\u{FFFD}f"])
    }

    // MARK: character references
    func testNamedReferences() {
        check("&amp; &lt;&gt; &quot;", ["T:& <> \""])
        check("&amp", ["T:&"])
        check("&ampx", ["T:&x"])                      // legacy name, text context
        check("&notit; &notin;", ["T:\u{AC}it; \u{2209}"])
        check("&copy2 &copy", ["T:\u{A9}2 \u{A9}"])
        check("&bogus; &; & x &#; &#x;", ["T:&bogus; &; & x &#; &#x;"])
        check("&NotEqualTilde;", ["T:\u{2242}\u{338}"]) // two-scalar value
        check("&CounterClockwiseContourIntegral;", ["T:\u{2233}"])
        check("&frac34;x &frac34x", ["T:\u{BE}x \u{BE}x"])
    }
    func testAmbiguousAmpersandInAttribute() {
        check("<a b=\"&ampx\">", ["S:a b=&ampx"])
        check("<a b=\"&amp=1\">", ["S:a b=&amp=1"])
        check("<a b=\"&amp;x&amp \">", ["S:a b=&x& "])
        check("<a b=&amp>", ["S:a b=&"])
        check("<a b=\"?x=1&y=2&copy=3\">", ["S:a b=?x=1&y=2&copy=3"])
    }
    func testNumericReferences() {
        check("&#65;&#x41;&#X42;&#67", ["T:AABC"])
        check("&#153;&#x80;&#129;", ["T:\u{2122}\u{20AC}\u{81}"])   // C1 via windows-1252; 0x81 unassigned
        check("&#0;&#xD800;&#x110000;&#99999999999;", ["T:\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}"])
        check("&#x1F600;", ["T:\u{1F600}"])
        check("&#13;", ["T:\r"])
        check("<a b=\"&#65;&#x42;\">", ["S:a b=AB"])
    }
    func testReferencesInRCDATAButNotRAWTEXT() {
        check("<title>&amp;<b></title>x", ["S:title", "T:&<b>", "E:title", "T:x"])
        check("<style>&amp;</style>", ["S:style", "T:&amp;", "E:style"])
        check("<textarea>&lt;</textarea>", ["S:textarea", "T:<", "E:textarea"])
    }

    // MARK: comments
    func testComments() {
        check("<!---->", ["C:"])
        check("<!-->", ["C:"])
        check("<!--->", ["C:"])
        check("<!--a-->", ["C:a"])
        check("<!--a-b-->", ["C:a-b"])
        check("<!--a--->", ["C:a-"])
        check("<!--a--!>", ["C:a"])
        check("<!--a---!>", ["C:a-"])
        check("<!--a--b-->", ["C:a--b"])
        check("<!-- <!-- -->", ["C: <!-- "])
        check("<!--a\u{0}b-->", ["C:a\u{FFFD}b"])
    }
    func testCommentEOF() {
        check("<!--a", ["C:a"])
        check("<!--a-", ["C:a"])
        check("<!--a--", ["C:a"])
        check("<!--a--!", ["C:a"])
        check("<!--a---", ["C:a-"])
        check("<!--", ["C:"])
    }
    func testBogusComments() {
        check("<!foo>", ["C:foo"])
        check("<!>", ["C:"])
        check("<![CDATA[x]]>", ["C:[CDATA[x]]"])
        check("<![CDATA[x]]>", ["T:x"], cdata: true)
        check("<![CDATA[x", ["T:x"], cdata: true)
        check("<![CDATA[]]>a", ["T:a"], cdata: true)
    }

    // MARK: doctype
    func testDoctype() {
        check("<!DOCTYPE html>", ["D:html|<none>|<none>"])
        check("<!doctype HTML>", ["D:html|<none>|<none>"])
        check("<!DOCTYPE>", ["D:<none>|<none>|<none>|quirks"])
        check("<!DOCTYPE ", ["D:<none>|<none>|<none>|quirks"])
        check("<!DOCTYPE html", ["D:html|<none>|<none>|quirks"])
        check("<!DOCTYPE html PUBLIC \"-//W3C//DTD HTML 4.01//EN\" \"http://www.w3.org/TR/html4/strict.dtd\">",
              ["D:html|-//W3C//DTD HTML 4.01//EN|http://www.w3.org/TR/html4/strict.dtd"])
        check("<!DOCTYPE html PUBLIC 'a'>", ["D:html|a|<none>"])
        check("<!DOCTYPE html SYSTEM 'about:legacy-compat'>", ["D:html|<none>|about:legacy-compat"])
        check("<!DOCTYPE html PUBLIC \"a>", ["D:html|a|<none>|quirks"])        // abrupt identifier
        check("<!DOCTYPE html PUBLIC>", ["D:html|<none>|<none>|quirks"])
        check("<!DOCTYPE html FOO>", ["D:html|<none>|<none>|quirks"])
        check("<!DOCTYPE html PUBLIC \"a\" junk>", ["D:html|a|<none>|quirks"])  // missing-quote-before-system-identifier
        check("<!DOCTYPE html PUBLIC \"a\" \"b\" junk>x", ["D:html|a|b", "T:x"])        // bogus tail after both ids does not force quirks
        check("<!DOCTYPE html PUBLIC \"a\"", ["D:html|a|<none>|quirks"])
        check("<!DOCTYPE html PUBLIC \"a\u{0}b\">", ["D:html|a\u{FFFD}b|<none>"])
    }

    // MARK: rawtext / script
    func testRawtextEndTags() {
        check("<style>a<b</style>", ["S:style", "T:a<b", "E:style"])
        check("<style></style>", ["S:style", "E:style"])
        check("<style>a</STYLE >b", ["S:style", "T:a", "E:style", "T:b"])
        check("<style>a</stylex>b</style foo=bar>", ["S:style", "T:a</stylex>b", "E:style"])
        check("<style>a</style", ["S:style", "T:a</style"])        // eof: the unmatched `</style` is text
        check("<xmp>&amp;<p></xmp>", ["S:xmp", "T:&amp;<p>", "E:xmp"])
        check("<noscript><p></noscript>", ["S:noscript", "T:<p>", "E:noscript"])
        check("<title>a\u{0}b</title>", ["S:title", "T:a\u{FFFD}b", "E:title"])
    }
    func testScriptData() {
        check("<script>var a = 1 < 2;</script>x", ["S:script", "T:var a = 1 < 2;", "E:script", "T:x"])
        check("<script>var s = \"</script>\";", ["S:script", "T:var s = \"", "E:script", "T:\";"])
        check("<script><!-- </script> -->", ["S:script", "T:<!-- ", "E:script", "T: -->"])
        check("<script><!-- <script></script> --></script>x",
              ["S:script", "T:<!-- <script></script> -->", "E:script", "T:x"])
        check("<script><!-- <SCRIPT>x</script> y</script>z",
              ["S:script", "T:<!-- <SCRIPT>x</script> y", "E:script", "T:z"])      // source case preserved
        check("<script><!--a--></script>b", ["S:script", "T:<!--a-->", "E:script", "T:b"])
        check("<script>a\u{0}b</script>", ["S:script", "T:a\u{FFFD}b", "E:script"])
        check("<script></script>", ["S:script", "E:script"])
        check("<script>x", ["S:script", "T:x"])
    }
    func testPlaintext() {
        check("<plaintext><b>&amp;\u{0}</plaintext>", ["S:plaintext", "T:<b>&amp;\u{FFFD}</plaintext>"])
    }
    func testNoStateSwitchTreatsScriptAsMarkup() {
        XCTAssertEqual(htmlTokens("<script><b></script>", steps: false), ["S:script", "S:b", "E:script"])
    }

    // MARK: preprocessing
    func testCRNormalization() {
        check("a\r\nb\rc\n\rd", ["T:a\nb\nc\n\nd"])
        check("<a b=\"x\r\ny\">", ["S:a b=x\ny"])
        check("&#13;", ["T:\r"])
        check("\r", ["T:\n"])
    }
    func testBOMAndEmpty() {
        check("\u{FEFF}<p>", ["S:p"])
        check("", [])
        check("\u{FEFF}", [])
    }
    func testUTF16Input() {
        let src = "<p title=\"h\u{E9}llo \u{1F600}\">&amp;\u{4E2D}</p>"
        let u16 = Array(src.utf16)
        let sink = TestAtomSink()
        let out = u16.withUnsafeBufferPointer { b -> [String] in
            var tk = JustHTMLTokenizer(utf16: b, sink: sink)
            return drain(&tk, sink, cdata: false, steps: true)
        }
        XCTAssertEqual(out, htmlTokens(src))
        XCTAssertEqual(out, ["S:p title=h\u{E9}llo \u{1F600}", "T:&\u{4E2D}", "E:p"])
        // lone surrogates become U+FFFD; CRs are normalised after transcoding
        let bad: [UInt16] = [0x61, 0xD800, 0x62, 0xDC00, 0x0D, 0x0A, 0x63]
        let out2 = bad.withUnsafeBufferPointer { b -> [String] in
            var tk = JustHTMLTokenizer(utf16: b, sink: sink)
            return drain(&tk, sink, cdata: false, steps: true)
        }
        XCTAssertEqual(out2, ["T:a\u{FFFD}b\u{FFFD}\nc"])
    }
    func testAtomsAreSharedAndLowercased() {
        let sink = TestAtomSink()
        let html = Array("<DIV id=a><div ID=b></Div>".utf8)
        html.withUnsafeBufferPointer { b in
            var tk = JustHTMLTokenizer(utf8: b, sink: sink)
            var atoms: [UInt32] = []
            while true {
                let k = tk.next()
                if k == .eof { break }
                atoms.append(tk.token.nameAtom)
                if k == .startTag { atoms.append(tk.attr(0).nameAtom) }
            }
            XCTAssertEqual(atoms.count, 5)
            XCTAssertEqual(atoms[0], atoms[2]); XCTAssertEqual(atoms[0], atoms[4])
            XCTAssertEqual(atoms[1], atoms[3])
            XCTAssertEqual(sink.table.names, ["div", "id"])
        }
    }
    func testValueSlicesAreZeroCopyUnlessDecoded() {
        let html = Array("<a href=\"/x?a=1\" t=\"&amp;\">plain &amp; text".utf8)
        html.withUnsafeBufferPointer { b in
            var tk = JustHTMLTokenizer(utf8: b, sink: TestAtomSink())
            XCTAssertEqual(tk.next(), .startTag)
            XCTAssertFalse(tk.attr(0).value.inArena)
            XCTAssertEqual(tk.bytes(tk.attr(0).value).baseAddress, b.baseAddress! + 9)
            XCTAssertTrue(tk.attr(1).value.inArena)
            XCTAssertEqual(tk.next(), .text)
            XCTAssertTrue(tk.token.data.inArena)
            XCTAssertEqual(String(decoding: tk.bytes(tk.token.data), as: UTF8.self), "plain & text")
        }
    }

    func testManyAttributesGrowTheScratch() {
        var html = "<a"
        for i in 0..<100 { html += " a\(i)=v\(i)" }
        html += ">"
        let t = htmlTokens(html)
        XCTAssertEqual(t.count, 1)
        XCTAssertTrue(t[0].hasSuffix("a99=v99"))
        XCTAssertTrue(t[0].contains("a50=v50"))
    }

    // MARK: entity table
    func testEntityTableShape() {
        XCTAssertEqual(JustHTMLEntities.entryCount, 2231)
        // walk the blob: count records, legacy (no `;`), sortedness, longest name
        let b = JustHTMLEntities.blobStart
        let cnt = JustHTMLEntities.blobCount
        var i = 0, records = 0, legacy = 0, maxName = 0
        var prev: [UInt8] = []
        while i < cnt {
            var e = i
            while b[e] != 1 { e += 1 }
            let name = Array(UnsafeBufferPointer(start: b + i, count: e - i))
            if name.last != 0x3B { legacy += 1 }
            maxName = max(maxName, name.count)
            XCTAssertTrue(prev.lexicographicallyPrecedes(name), "unsorted at \(records)")
            prev = name
            while b[e] != 2 { e += 1 }
            i = e + 1
            records += 1
        }
        XCTAssertEqual(records, 2231)
        XCTAssertEqual(legacy, 106)
        XCTAssertEqual(maxName, JustHTMLEntities.maxNameLength)
        XCTAssertEqual(JustHTMLEntities.checksum(), 9135086002699573514, "entity blob changed")
    }
    func testEntityLookup() {
        func look(_ s: String) -> String? {
            var a = Array(s.utf8)
            return a.withUnsafeMutableBufferPointer { p in
                JustHTMLEntities.lookup(UnsafePointer(p.baseAddress!), p.count).map {
                    String(decoding: UnsafeBufferPointer(start: $0.ptr, count: $0.len), as: UTF8.self)
                }
            }
        }
        XCTAssertEqual(look("amp;"), "&")
        XCTAssertEqual(look("amp"), "&")
        XCTAssertEqual(look("AMP"), "&")
        XCTAssertEqual(look("AElig;"), "\u{C6}")
        XCTAssertEqual(look("zwnj;"), "\u{200C}")
        XCTAssertEqual(look("NewLine;"), "\n")
        XCTAssertEqual(look("Tab;"), "\t")
        XCTAssertEqual(look("nbsp"), "\u{A0}")
        XCTAssertEqual(look("fjlig;"), "fj")
        XCTAssertNil(look("ampx"))
        XCTAssertNil(look("am"))
        XCTAssertNil(look("zzzz;"))
        XCTAssertNil(look("a"))
        XCTAssertNil(look("~"))
    }
}
