// RangeTraversalTests — DOM-25. Range (live boundary points), StaticRange, Selection, TreeWalker / NodeIterator and
// DOM XPath over DOM-19's FakeNode host tree (CoreDOMTests.swift). JeffJS has no tests for these (the app shipped them
// as JS polyfills / XPathGlue); cases follow the DOM Standard and WPT dom/ranges, dom/traversal shapes.

import XCTest
@testable import Just

final class RangeTraversalTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var doc: FakeNode!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        doc = FakeNode.document()
        ctx.attachDocument(doc)
        _ = run(Self.build)
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil; doc = nil }

    /// <body><div id=a>hello<b>bold</b>world</div><p id=p>para</p></body>, rebuilt before every `check`.
    static let build = """
        document.getSelection().removeAllRanges(); document.body.replaceChildren();
        const d = document.createElement('div'); d.id = 'a';
        d.append('hello'); const b = document.createElement('b'); b.append('bold'); d.append(b, 'world');
        const p = document.createElement('p'); p.id = 'p'; p.append('para');
        document.body.append(d, p); return 1
        """

    private func run(_ src: String) -> String {
        let pre = "const A = document.getElementById('a'), P = document.getElementById('p'), B = document.body;"
        let v = ctx.eval(source: "(function(){ try { \(pre) \(src) } catch (e) { return (e instanceof DOMException ? 'D:' : '') + e.name + ': ' + e.message } })()", filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return justErrorText(h, e)
        }
        if v.isUndefined { return "undefined" }
        return justToSwiftString(h, justToString(h, justDupped(v))) ?? "?"
    }
    private func check(_ src: String, _ expected: String, reset: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        if reset { _ = run(Self.build) }
        XCTAssertEqual(run(src), expected, src, file: file, line: line)
    }

    // MARK: - Range

    func testRangeBasics() {
        check("const r = document.createRange(); return [r.startContainer === document, r.startOffset, r.collapsed, r instanceof AbstractRange, Object.prototype.toString.call(r)].join()",
              "true,0,true,true,[object Range]")
        check("const r = new Range(); return r.startContainer.nodeType + ' ' + Range.END_TO_START + ' ' + r.START_TO_END", "9 3 1")
        check("const r = document.createRange(); r.setStart(A.firstChild, 1); r.setEnd(A.lastChild, 3); return r.toString()", "ellobold" + "wor")
        check("const r = document.createRange(); r.setStart(A.firstChild, 1); r.setEnd(A.lastChild, 3); return r.commonAncestorContainer === A", "true")
        check("const r = document.createRange(); r.selectNode(A.childNodes[1]); return [r.startContainer === A, r.startOffset, r.endOffset, r.toString()].join()", "true,1,2,bold")
        check("const r = document.createRange(); r.selectNodeContents(A); return r.endOffset + ' ' + r.toString()", "3 helloboldworld")
        // setting the end before the start collapses the range to it
        check("const r = document.createRange(); r.setStart(P, 1); r.setEnd(A, 0); return [r.startContainer === A, r.collapsed].join()", "true,true")
        check("const r = document.createRange(); r.setStart(A, 1); r.collapse(true); return r.endContainer === A && r.endOffset === 1", "true")
        check("const r = document.createRange(); r.setStartBefore(P); r.setEndAfter(P); return r.startOffset + ' ' + r.endOffset + ' ' + r.toString()", "1 2 para")
        check("const r = document.createRange(); r.selectNodeContents(A); const c = r.cloneRange(); r.collapse(); return c.toString() + ' ' + r.toString().length", "helloboldworld 0")
    }

    func testRangeComparisons() {
        check("""
            const r = document.createRange(); r.selectNodeContents(A);
            return [r.comparePoint(A, 0), r.comparePoint(B, 0), r.comparePoint(P, 0), r.isPointInRange(A.firstChild, 2),
                    r.isPointInRange(P, 0), r.intersectsNode(A.childNodes[1]), r.intersectsNode(P), r.intersectsNode(A)].join()
            """, "0,-1,1,true,false,true,false,true")
        check("""
            const r1 = document.createRange(), r2 = document.createRange();
            r1.selectNode(A); r2.selectNode(P);
            return [r1.compareBoundaryPoints(Range.START_TO_START, r2), r2.compareBoundaryPoints(Range.END_TO_END, r1),
                    r1.compareBoundaryPoints(Range.START_TO_END, r2), r1.compareBoundaryPoints(Range.END_TO_START, r2)].join()
            """, "-1,1,0,-1")
        check("const r = document.createRange(); try { r.compareBoundaryPoints(9, r) } catch (e) { return e.name }", "NotSupportedError")
        check("const r = document.createRange(); const f = document.createDocumentFragment(); try { r.comparePoint(f, 0) } catch (e) { return e.name }", "WrongDocumentError")
    }

    func testRangeErrors() {
        check("document.createRange().setStart(A.firstChild, 9)", "D:IndexSizeError: Failed to execute 'setStart' on 'Range': The offset 9 is larger than the node's length.")
        check("document.createRange().setStartBefore(document.createElement('x'))", "D:InvalidNodeTypeError: Failed to execute 'setStartBefore' on 'Range': the given Node has no parent.")
        check("document.createRange().selectNode(document)", "D:InvalidNodeTypeError: Failed to execute 'selectNode' on 'Range': the given Node has no parent.")
        check("document.createRange().setStart({}, 0)", "TypeError: Argument 1 ('node') to Range.setStart must be an instance of Node")
        check("const r = document.createRange(); r.selectNode(A); r.surroundContents(document.createDocumentFragment())", "D:InvalidNodeTypeError: ")
    }

    func testLiveRangeUpdates() {
        // removal of an ancestor of the boundary moves it to (parent, index)
        check("const r = document.createRange(); r.setStart(A.childNodes[1].firstChild, 2); A.childNodes[1].remove(); return [r.startContainer === A, r.startOffset].join()", "true,1")
        // insertion before the boundary shifts the offset
        check("const r = document.createRange(); r.setStart(B, 1); B.insertBefore(document.createElement('i'), B.firstChild); return r.startOffset", "2")
        // removal before the boundary
        check("const r = document.createRange(); r.setStart(B, 2); B.firstChild.remove(); return r.startOffset + ' ' + r.endOffset", "1 1")
        // character data
        check("const t = A.firstChild; const r = document.createRange(); r.setStart(t, 1); r.setEnd(t, 4); t.insertData(0, 'XX'); return r.startOffset + ' ' + r.endOffset", "3 6")
        check("const t = A.firstChild; const r = document.createRange(); r.setStart(t, 1); r.setEnd(t, 4); t.deleteData(0, 3); return r.startOffset + ' ' + r.endOffset", "0 1")
        check("const t = A.firstChild; const r = document.createRange(); r.setStart(t, 3); t.data = 'zz'; return r.startOffset", "0")
        // splitText moves boundaries after the split point into the new node
        check("""
            const t = A.firstChild; const r = document.createRange(); r.setStart(t, 1); r.setEnd(t, 4);
            const n = t.splitText(2); return [r.startContainer === t, r.startOffset, r.endContainer === n, r.endOffset, r.toString()].join()
            """, "true,1,true,2,ell")
        // normalize merges boundary points into the first text node
        check("""
            A.firstChild.after('xyz'); const second = A.childNodes[1]; const r = document.createRange(); r.setStart(second, 1); r.setEnd(A, 2);
            A.normalize(); return [A.childNodes.length, r.startContainer === A.firstChild, r.startOffset, r.endContainer === A.firstChild, r.endOffset].join()
            """, "3,true,6,false,1")
        // innerHTML replacement collapses ranges inside to the element
        check("const r = document.createRange(); r.setStart(A.firstChild, 2); A.innerHTML = '<i>x</i>'; return [r.startContainer === A, r.startOffset].join()", "true,0")
    }

    func testHostMutationHooks() {
        _ = run("globalThis.R = document.createRange(); R.setStart(document.getElementById('a').childNodes[1].firstChild, 1); return 1")
        // the host removes <b> itself and reports it
        let a = (doc.kids[0].kids[1].kids[0])
        let bold = a.kids[1]
        ctx.domWillRemove(bold)
        a.justRemoveChild(bold)
        ctx.domTreeDidChange()
        check("return [R.startContainer === A, R.startOffset].join()", "true,1", reset: false)
        let t = FakeNode(.text); t.justData = "new"; t.doc = doc
        a.justInsertChild(t, before: a.kids.first)
        ctx.domDidInsert(t)
        check("return R.startOffset", "2", reset: false)
    }

    func testRangeContents() {
        check("const r = document.createRange(); r.setStart(A.firstChild, 2); r.setEnd(A.lastChild, 2); const f = r.cloneContents(); return f.textContent + '|' + A.textContent + '|' + f.childNodes.length", "llobold" + "wo|helloboldworld|3")
        check("""
            const r = document.createRange(); r.setStart(A.firstChild, 2); r.setEnd(A.lastChild, 2);
            const f = r.extractContents(); return [f.textContent, A.textContent, r.collapsed, r.startContainer === A, r.startOffset].join()
            """, "llobold" + "wo,herld,true,true,1")
        check("""
            const r = document.createRange(); r.setStart(A.childNodes[1].firstChild, 1); r.setEnd(P.firstChild, 2);
            r.deleteContents(); return A.textContent + '|' + P.textContent + '|' + B.childNodes.length
            """, "hellob|ra|2")
        check("const r = document.createRange(); r.setStart(A.firstChild, 2); const i = document.createElement('i'); r.insertNode(i); return [A.childNodes.length, A.childNodes[1] === i, A.firstChild.data, r.endContainer === A, r.endOffset].join()",
              "5,true,he,true,2")
        check("const r = document.createRange(); r.setStart(A.firstChild, 1); r.setEnd(A.firstChild, 3); const s = document.createElement('span'); r.surroundContents(s); return A.innerHTML + ' ' + r.startOffset + ' ' + r.endOffset",
              "h<span>el</span>lo<b>bold</b>world 1 2")
        check("const r = document.createRange(); r.setStart(A.firstChild, 1); r.setEnd(P.firstChild, 1); r.surroundContents(document.createElement('s'))", "D:InvalidStateError: ")
        check("const r = document.createRange(); r.selectNodeContents(P); const f = r.createContextualFragment('<i>x</i>y'); return f.childNodes.length + ' ' + f.firstChild.localName", "2 i")
        check("const r = document.createRange(); return JSON.stringify(r.getBoundingClientRect()) + ' ' + r.getClientRects().length", "{\"x\":0,\"y\":0,\"width\":0,\"height\":0,\"top\":0,\"right\":0,\"bottom\":0,\"left\":0} 0")
    }

    func testStaticRange() {
        check("const s = new StaticRange({startContainer: A, startOffset: 1, endContainer: P, endOffset: 0}); return [s.startOffset, s.endContainer === P, s.collapsed, s instanceof AbstractRange, 'setStart' in s].join()",
              "1,true,false,true,false")
        // static: not updated
        check("const s = new StaticRange({startContainer: B, startOffset: 2, endContainer: B, endOffset: 2}); B.firstChild.remove(); return s.startOffset", "2")
        check("new StaticRange({startContainer: document.createDocumentType ? A : A, startOffset: 0})", "TypeError: Member StaticRangeInit.endContainer is required and must be an instance of Node")
    }

    // MARK: - Selection

    func testSelection() {
        check("const s = getSelection(); return [s === document.getSelection(), window.getSelection() === s, s.rangeCount, s.type, s.isCollapsed, s.anchorNode, String(s)].join()",
              "true,true,0,None,true,,")
        check("const s = document.getSelection(); const r = document.createRange(); r.selectNodeContents(A); s.addRange(r); return [s.rangeCount, s.getRangeAt(0) === r, s.type, s.toString(), s.anchorNode === A, s.focusOffset, s.direction].join()",
              "1,true,Range,helloboldworld,true,3,forward")
        check("const s = document.getSelection(); s.collapse(P.firstChild, 2); return [s.type, s.anchorOffset, s.baseNode === P.firstChild, s.isCollapsed].join()", "Caret,2,true,true")
        check("const s = document.getSelection(); s.collapse(P.firstChild, 2); s.extend(A.firstChild, 1); return [s.anchorNode === P.firstChild, s.focusOffset, s.direction, s.getRangeAt(0).startContainer === A.firstChild, s.toString()].join()",
              "true,1,backward,true,ellobold" + "worldpa")
        check("const s = document.getSelection(); s.setBaseAndExtent(A.firstChild, 0, A.firstChild, 5); return [s.containsNode(A.firstChild), s.containsNode(A), s.containsNode(A, true)].join()", "true,false,true")
        check("const s = document.getSelection(); s.selectAllChildren(P); s.deleteFromDocument(); return P.childNodes.length + ' ' + s.isCollapsed", "0 true")
        check("const s = document.getSelection(); s.removeAllRanges(); return s.rangeCount", "0")
        check("document.getSelection().removeAllRanges(); document.getSelection().getRangeAt(0)", "D:IndexSizeError: Failed to execute 'getRangeAt' on 'Selection': 0 is not a valid index.")
        check("document.getSelection().removeAllRanges(); document.getSelection().collapseToEnd()", "D:InvalidStateError: ")
        // a selected range stays live
        check("const s = document.getSelection(); s.collapse(B, 2); B.firstChild.remove(); return s.anchorOffset", "1")
    }

    // MARK: - Traversal

    func testTreeWalker() {
        check("""
            const w = document.createTreeWalker(A); const out = [];
            for (let n = w.nextNode(); n; n = w.nextNode()) out.push(n.nodeName);
            return out.join() + ' ' + w.whatToShow + ' ' + w.filter + ' ' + (w.root === A)
            """, "#text,B,#text,#text 4294967295 null true")
        check("const w = document.createTreeWalker(B, NodeFilter.SHOW_ELEMENT); const out = []; while (w.nextNode()) out.push(w.currentNode.localName); return out.join()", "div,b,p")
        check("const w = document.createTreeWalker(B, NodeFilter.SHOW_TEXT, n => n.data.length > 4 ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP); const out = []; while (w.nextNode()) out.push(w.currentNode.data); return out.join()", "hello,world")
        check("const w = document.createTreeWalker(B, 0xFFFFFFFF, {acceptNode(n) { return n.localName === 'div' ? 2 : 1 }}); const out = []; while (w.nextNode()) out.push(w.currentNode.nodeName); return out.join()", "P,#text")
        check("const w = document.createTreeWalker(B, 1); w.currentNode = A.childNodes[1]; return [w.parentNode().id, w.parentNode().localName, w.parentNode(), w.currentNode === B].join()", "a,body,,true")
        check("const w = document.createTreeWalker(B, 1); return [w.firstChild().id, w.nextSibling().id, w.previousSibling().id, w.lastChild().localName].join()", "a,p,a,b")
        check("const w = document.createTreeWalker(B); w.currentNode = P.firstChild; const out = []; for (let n = w.previousNode(); n; n = w.previousNode()) out.push(n.nodeName); return out.join()", "P,#text,#text,B,#text,DIV,BODY")
        check("const w = document.createTreeWalker(B, 1, () => { w.nextNode(); return 1 }); w.nextNode()", "D:InvalidStateError: Recursive traversal")
        check("const w = document.createTreeWalker(B, 1, () => { throw new RangeError('boom') }); w.nextNode()", "RangeError: boom")
        check("const w = document.createTreeWalker(B, 1, {}); w.nextNode()", "TypeError: 'acceptNode' property of callback interface should be callable")
        check("document.createTreeWalker(null)", "TypeError: Argument 1 ('root') to Document.createTreeWalker must be an instance of Node")
        check("return [typeof NodeFilter, NodeFilter.SHOW_COMMENT, NodeFilter.FILTER_SKIP, 'prototype' in NodeFilter].join()", "function,128,3,false")
    }

    func testNodeIterator() {
        check("""
            const it = document.createNodeIterator(A); const out = [];
            for (let n = it.nextNode(); n; n = it.nextNode()) out.push(n.nodeName);
            const back = []; for (let n = it.previousNode(); n; n = it.previousNode()) back.push(n.nodeName);
            return out.join() + ' / ' + back.join()
            """, "DIV,#text,B,#text,#text / #text,#text,B,#text,DIV")
        check("const it = document.createNodeIterator(B, NodeFilter.SHOW_TEXT); it.nextNode(); it.nextNode(); return it.referenceNode.data + ' ' + it.pointerBeforeReferenceNode", "bold false")
        // pre-removing steps: the reference node moves when it is removed
        check("""
            const it = document.createNodeIterator(B, NodeFilter.SHOW_ELEMENT); it.nextNode(); it.nextNode(); it.nextNode();
            const ref = it.referenceNode.localName; A.childNodes[1].remove();
            return ref + ' ' + it.referenceNode.nodeName + ' ' + it.pointerBeforeReferenceNode + ' ' + it.nextNode().localName
            """, "b #text false p")
        check("""
            const it = document.createNodeIterator(B, NodeFilter.SHOW_ELEMENT); it.nextNode(); it.nextNode(); it.previousNode();
            const before = it.pointerBeforeReferenceNode; A.remove();
            return before + ' ' + (it.referenceNode === P) + ' ' + it.pointerBeforeReferenceNode
            """, "true true true")
        check("const it = document.createNodeIterator(B); it.detach(); return it.whatToShow", "4294967295")
    }

    // MARK: - XPath

    func testXPathBasics() {
        _ = run("A.setAttribute('class', 'x y'); P.setAttribute('lang', 'en-US'); const l = document.createElement('link'); l.setAttribute('as', 'fetch'); l.setAttribute('rel', 'preload'); document.head.append(l); return 1")
        check("return document.evaluate('count(//*)', document, null, XPathResult.NUMBER_TYPE, null).numberValue", "7", reset: false)
        check("return document.evaluate('//div', document).resultType + ' ' + document.evaluate('//DIV', document).iterateNext().id", "4 a", reset: false)
        check("const r = document.evaluate(\"//link[@as='fetch' and @rel='preload']\", document, null, XPathResult.FIRST_ORDERED_NODE_TYPE, null); return r.singleNodeValue.localName", "link", reset: false)
        check("const r = document.evaluate('//text()', document, null, 7, null); const out = []; for (let i = 0; i < r.snapshotLength; i++) out.push(r.snapshotItem(i).data); return out.join() + ' ' + r.snapshotItem(9)", "hello,bold,world,para null", reset: false)
        check("return document.evaluate('string(//p)', document, null, 2).stringValue + document.evaluate('//p', document, null, XPathResult.STRING_TYPE).stringValue", "parapara", reset: false)
        check("return document.evaluate('boolean(//b) and not(//table)', document, null, 3).booleanValue", "true", reset: false)
        check("return document.evaluate('//div/@class', document, null, 9).singleNodeValue.value + ' ' + document.evaluate('name(//div/@class)', document).stringValue", "x y class", reset: false)
        check("const a = document.evaluate('//@id', document, null, 7); return a.snapshotLength + ' ' + a.snapshotItem(0).nodeType + ' ' + (a.snapshotItem(0).ownerElement === A)", "2 2 true", reset: false)
        check("return document.evaluate('//b/ancestor::*[1]/@id', document, null, 2).stringValue", "a", reset: false)
        check("return document.evaluate('//b/following::text()', document, null, 7).snapshotLength + ' ' + document.evaluate('count(//p/preceding::*)', document, null, 1).numberValue", "2 4", reset: false)
        check("return document.evaluate('id(\"p\")/text()', document, null, 2).stringValue + ' ' + document.evaluate('lang(\"en\")', P, null, 3).booleanValue", "para true", reset: false)
        check("return document.evaluate('//div/node()[last()]', document, null, 9).singleNodeValue.data + document.evaluate('//div/node()[2]', document, null, 9).singleNodeValue.nodeName", "worldB", reset: false)
        check("return document.evaluate('//div | //p | //div', document, null, 7).snapshotLength", "2", reset: false)
    }

    func testXPathFunctions() {
        let cases: [(String, String)] = [
            ("concat('a', 1, true())", "a1true"),
            ("substring('12345', 1.5, 2.6)", "234"),
            ("substring('12345', 0, 3)", "12"),
            ("substring-before('1999/04/01', '/')", "1999"),
            ("substring-after('1999/04/01', '/')", "04/01"),
            ("translate('bar', 'abc', 'ABC')", "BAr"),
            ("translate('--aaa--', 'abc-', 'ABC')", "AAA"),
            ("normalize-space('  a   b  ')", "a b"),
            ("string(1 div 0)", "Infinity"),
            ("string(0 div 0)", "NaN"),
            ("string(-0)", "0"),
            ("string(3.5 mod 2)", "1.5"),
            ("string(round(2.5))", "3"),
            ("string(round(-2.5))", "-2"),
            ("string(floor(-1.5) + ceiling(1.2))", "0"),
            ("string(number(' 12.5 '))", "12.5"),
            ("string(number('1e3'))", "NaN"),
            ("string(string-length('héllo'))", "5"),
            ("string(starts-with('abc', 'ab') and contains('abc', 'bc'))", "true"),
            ("string(sum(//p) + 1)", "NaN"),
            ("string(1 = 1.0)", "true"),
            ("string('1' = 1)", "true"),
            ("string(//nothing = false())", "true"),
            ("string(//p = 'para')", "true"),
            ("string(//p != 'para')", "false"),
            ("string(2 > 1 and 1 >= 1 and 1 <= 2 and not(2 < 1))", "true"),
            ("string(-3 * 2 - -1)", "-5"),
            ("local-name(//b)", "b"),
            ("name(/*)", "html"),
            ("string(count(//div/descendant-or-self::node()))", "5"),
            ("string(position())", "1"),
        ]
        for (e, want) in cases {
            XCTAssertEqual(run("return document.evaluate(\(e.debugDescription), document, null, 2).stringValue"), want, e)
        }
    }

    func testXPathErrorsAndInterfaces() {
        check("document.evaluate('//[', document)", "D:SyntaxError: The string did not match the expected pattern.")
        check("document.evaluate('foo(1)', document)", "D:SyntaxError: The string did not match the expected pattern.")
        check("document.evaluate('$x', document)", "D:SyntaxError: Variables are not supported")
        check("document.evaluate('1 | //p', document)", "TypeError: The expression does not evaluate to a node-set")
        check("document.evaluate('1', document, null, 4)", "TypeError: The result is not a node set, and therefore cannot be converted to the desired type.")
        check("document.evaluate('1', document).stringValue", "TypeError: The result type is not a string.")
        check("document.evaluate('//p', document).snapshotLength", "TypeError: The result type is not a snapshot.")
        check("document.evaluate('//p', document, null, 7).iterateNext()", "TypeError: The result type is not an iterator.")
        check("document.evaluate('1', document, null, 12)", "D:NotSupportedError: ")
        check("document.evaluate('//p', null)", "TypeError: Argument 2 ('contextNode') to Document.evaluate must be an instance of Node")
        check("new XPathResult()", "TypeError: Illegal constructor")
        check("""
            const e = new XPathEvaluator(); const x = e.createExpression('count(//p)');
            return [x instanceof XPathExpression, x.evaluate(document, 1).numberValue, e.evaluate('string(//b)', document, null, 2).stringValue,
                    e.createNSResolver(A) === A, document.createNSResolver(P) === P, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE].join()
            """, "true,1,bold,true,true,7")
        // iterator results go stale on mutation
        check("const r = document.evaluate('//*', document); r.iterateNext(); const before = r.invalidIteratorState; B.append('x'); return before + ' ' + r.invalidIteratorState", "false true")
        check("const r = document.evaluate('//*', document); B.append('x'); r.iterateNext()", "D:InvalidStateError: ")
        check("return document.evaluate('.', A, null, 9).singleNodeValue === A && document.evaluate('..', A, null, 9).singleNodeValue === B", "true")
    }

    // MARK: - Lifetime

    func testLiveRegistryDropsDeadRangesAndIterators() {
        _ = run("for (let i = 0; i < 200; i++) { document.createRange(); document.createNodeIterator(B) } return 1")
        _ = rt.collectGarbage()
        let l = justDOMPage(h).live
        XCTAssertEqual(l?.liveRanges().count ?? 0, 0)
        XCTAssertEqual(l?.iterators.filter { $0.v != nil }.count ?? 0, 0)
        // a kept one survives and is still updated
        _ = run("globalThis.K = document.createRange(); K.setStart(B, 2); return 1")
        _ = rt.collectGarbage()
        check("B.firstChild.remove(); return K.startOffset", "1", reset: false)
        check("const s = getSelection(); s.selectAllChildren(A); return s.rangeCount", "1")
    }
}
