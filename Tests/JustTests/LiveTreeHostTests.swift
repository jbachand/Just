// LiveTreeHostTests — `JustLiveHostNode`: page scripts on a `JustLiveTree` document (API/LiveTreeHost.swift) through
// Just's generated DOM bindings, plus the identity cache, node lifetime and the tree's mutation hook.

import XCTest
@testable import Just

final class LiveTreeHostTests: XCTestCase {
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
        doc = tree.parseDocument("<!DOCTYPE html><html><head><title>t</title></head><body><div id=a class=x>hi</div><p>two</p></body></html>")
        tree.setDocumentURL(doc, "https://example.test/dir/page")
        ctx.attachDocument(tree.hostNode(for: doc)!)
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil; tree = nil }

    private func run(_ src: String) -> String {
        let v = ctx.eval(source: "(function(){ try { \(src) } catch (e) { return (e instanceof DOMException ? 'D:' : '') + e.name + ': ' + e.message } })()", filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return justErrorText(h, e)
        }
        if v.isUndefined { return "undefined" }
        return justToSwiftString(h, justToString(h, justDupped(v))) ?? "?"
    }

    private func check(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(run(src), expected, src, file: file, line: line)
    }

    private var body: JustLiveID { tree.querySelector(doc, "body")! }

    func testDocumentBasicsAndIdentity() {
        check("return document.nodeType + ' ' + document.documentElement.tagName + ' ' + document.body.localName", "9 HTML body")
        check("return document.body === document.body && document.body.parentNode === document.documentElement", "true")
        check("return document.getElementById('a') === document.querySelector('.x')", "true")
        check("return document.URL + ' ' + document.compatMode + ' ' + document.title + ' ' + document.doctype.name",
              "https://example.test/dir/page CSS1Compat t html")
        check("return Object.prototype.toString.call(document.body)", "[object HTMLBodyElement]")
        let a = tree.elementByID("a", in: doc)!
        XCTAssertTrue(tree.hostNode(for: a) === tree.hostNode(for: a))
    }

    func testCreateElementAppendChildSetAttribute() {
        check("""
            const d = document.createElement('SECTION');
            d.setAttribute('Data-K', 'v'); d.id = 'made';
            d.appendChild(document.createTextNode('t'));
            document.body.appendChild(d);
            return d.outerHTML + ' ' + d.getAttribute('data-k') + ' ' + d.getAttributeNames().join(',') + ' ' + d.ownerDocument.nodeType
            """, "<section data-k=\"v\" id=\"made\">t</section> v data-k,id 9")
        // The renderer sees the script's write in the tree.
        let made = tree.querySelector(doc, "#made")!
        XCTAssertEqual(tree.parent(made), body)
        XCTAssertEqual(tree.attributes(made).map(\.name), ["data-k", "id"])
        XCTAssertEqual(tree.elementByID("made", in: doc), made)
        check("return document.getElementById('made').textContent", "t")
    }

    func testQuerySelectorMatchesClosest() {
        check("return document.querySelectorAll('body > *').length + ' ' + document.querySelector('p').textContent", "2 two")
        check("return document.body.querySelector('#a').matches('div.x') + ' ' + document.querySelector('#a').closest('body').localName", "true body")
        check("document.querySelector('a[') ; return 'no'", "D:SyntaxError: The string did not match the expected pattern.")
        check("return document.querySelector('nope') === null", "true")
    }

    func testInnerHTMLRoundTripAndScriptsDoNotRun() {
        check("""
            const a = document.getElementById('a');
            a.innerHTML = '<p class=q>x &amp; <b>y</b></p><!--c--><script>globalThis.ran = 1</script>';
            return a.innerHTML + ' ' + a.querySelector('b').textContent + ' ' + (globalThis.ran === undefined)
            """, "<p class=\"q\">x &amp; <b>y</b></p><!--c--><script>globalThis.ran = 1</script> y true")
        let a = tree.elementByID("a", in: doc)!
        XCTAssertEqual(tree.childCount(a), 3)
        XCTAssertTrue(tree.scriptAlreadyStarted(tree.querySelector(a, "script")!))
        check("const t = document.createElement('template'); t.innerHTML = '<i>in</i>'; return t.childNodes.length + ' ' + t.content.firstChild.localName + ' ' + t.innerHTML",
              "0 i <i>in</i>")
        check("const t = document.createElement('template'); t.content.appendChild(document.createElement('u')); return t.content.childNodes.length + ' ' + (t.content.ownerDocument !== document)",
              "1 true")
    }

    func testTextContent() {
        check("return document.body.textContent", "hitwo")
        check("const a = document.getElementById('a'); a.textContent = 'new <b>'; return a.innerHTML + ' ' + a.childNodes.length", "new &lt;b&gt; 1")
        check("const t = document.getElementById('a').firstChild; t.data = 'zz'; return t.nodeValue + document.body.textContent", "zzzztwo")
        XCTAssertEqual(tree.textContent(tree.elementByID("a", in: doc)!), "zz")
    }

    func testRemoveChildKeepsReferencedNodesAlive() {
        check("""
            const p = document.querySelector('p'); document.body.removeChild(p);
            const a = document.getElementById('a'), t = a.firstChild;
            a.innerHTML = '';                                   // the script still references t
            globalThis.keep = [p, t];
            return (p.parentNode === null) + ' ' + p.textContent + ' ' + t.data + ' ' + document.body.children.length
            """, "true two hi 1")
        XCTAssertNil(tree.querySelector(doc, "p"))
        check("document.body.appendChild(keep[0]); keep[0].appendChild(keep[1]); return document.body.innerHTML",
              "<div id=\"a\" class=\"x\"></div><p>twohi</p>")
        check("const e = document.body.lastChild; e.remove(); return document.body.childNodes.length", "1")
    }

    func testShadowRootsAndSlots() {
        check("""
            const host = document.getElementById('a');
            const root = host.attachShadow({mode: 'open'});
            root.innerHTML = '<b>s</b><slot></slot>';
            const slot = root.querySelector('slot');
            return (host.shadowRoot === root) + ' ' + (root.host === host) + ' ' + root.mode + ' ' +
                slot.assignedNodes().length + ' ' + (host.firstChild.assignedSlot === slot) + ' ' + root.innerHTML
            """, "true true open 1 true <b>s</b><slot></slot>")
        let a = tree.elementByID("a", in: doc)!
        let root = tree.shadowRoot(a)!
        XCTAssertEqual(tree.shadowInfo(root)?.open, true)
        XCTAssertEqual(tree.flatTreeChildren(a).count, 2)
        check("try { document.createElement('input').attachShadow({mode: 'open'}); return 'no' } catch (e) { return e.name }", "NotSupportedError")
        check("const s = document.createElement('span'); const r = s.attachShadow({mode: 'closed'}); return (s.shadowRoot === null) + ' ' + r.mode", "true closed")
    }

    func testNamespacesAndDocuments() {
        check("""
            const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
            svg.setAttribute('viewBox', '0 0 1 1');
            const u = document.createElementNS('http://www.w3.org/2000/svg', 's:use');
            u.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', '#a');
            svg.appendChild(u);
            const n = document.createElementNS(null, 'x');
            return svg.namespaceURI + ' ' + svg.getAttribute('viewBox') + ' ' + u.prefix + ':' + u.localName + ' ' +
                u.getAttributeNS('http://www.w3.org/1999/xlink', 'href') + ' ' + u.attributes[0].prefix + ' ' + n.namespaceURI
            """, "http://www.w3.org/2000/svg 0 0 1 1 s:use #a xlink null")
        check("""
            const d = new DOMParser().parseFromString('<p id=z>q</p>', 'text/html');
            const i = document.implementation.createHTMLDocument('x');
            return d.getElementById('z').textContent + ' ' + (d !== document) + ' ' + i.title + ' ' + (document.adoptNode(d.getElementById('z')).ownerDocument === document)
            """, "q true x true")
    }

    func testMutationHookSeesScriptWrites() {
        var seen: [JustLiveMutation] = []
        tree.mutationHook = { seen.append($0) }
        check("const d = document.createElement('i'); document.body.appendChild(d); d.setAttribute('k', '1'); d.textContent = 'x'; return 'ok'", "ok")
        let i = tree.querySelector(doc, "i")!
        XCTAssertTrue(seen.contains(JustLiveMutation(kind: .childList, target: body, addedNodes: [i])))
        XCTAssertTrue(seen.contains { $0.kind == .attributes && $0.target == i && $0.attributeName == "k" })
        XCTAssertTrue(seen.contains { $0.kind == .childList && $0.target == i && $0.addedNodes.count == 1 })
        var scripted = 0
        ctx.domMutationHook = { _ in scripted += 1 }
        check("document.body.lastChild.remove(); return 'ok'", "ok")
        XCTAssertEqual(scripted, 1)
        XCTAssertEqual(seen.last, JustLiveMutation(kind: .childList, target: body, removedNodes: [i]))
    }

    func testIdentityCacheAndLifetime() {
        let t = JustLiveTree()
        let d = t.parseDocument("<body>")
        let e = t.createElement("div")
        weak var weakHost: JustLiveHostNode?
        do {
            let host = t.hostNode(for: e)!
            weakHost = host
            XCTAssertTrue(t.hostNode(for: e) === host)
            t.release(e)                                   // the tree's hold ends; the host node keeps it alive
            XCTAssertTrue(t.isAlive(e))
            XCTAssertEqual(t.hostNodeCount, 1)
        }
        XCTAssertNil(weakHost)
        XCTAssertFalse(t.isAlive(e))                       // last reference gone: the node died
        XCTAssertNil(t.hostNode(for: e))                   // never an object for a dead id
        XCTAssertEqual(t.hostNodeCount, 0)
        // A host node of a node in the tree does not change its lifetime there.
        let b = t.querySelector(d, "body")!
        do { _ = t.hostNode(for: b) }
        XCTAssertTrue(t.isAlive(b))
        // A factory result made through the host API is owned by its host node alone.
        let docHost = t.hostNode(for: d)!
        var made: JustHostNode? = docHost.justCreateElement(localName: "p", namespaceURI: justHTMLNamespace, prefix: nil)
        let pid = (made as! JustLiveHostNode).id
        XCTAssertFalse(t.isHeld(pid))
        made = nil
        XCTAssertFalse(t.isAlive(pid))
        XCTAssertNil(JustLiveHostNode.placeholder(in: t).justParent)
    }

    /// Form state lives on nodes whose host objects come and go: a select's chosen option, a checkbox's dirty and
    /// indeterminate flags and a custom validity message must survive the option / input objects being released.
    func testFormStateSurvivesHostObjectRelease() {
        check("""
            document.body.innerHTML = '<select id=s><option value=s>S</option><option value=l>L</option></select>';
            const s = document.getElementById('s'); s.value = 'l';
            return s.value + ' ' + s.selectedIndex
            """, "l 1")
        check("const s = document.getElementById('s'); return s.value + ' ' + s.selectedIndex + ' ' + s.options[1].selected", "l 1 true")
        check("""
            document.body.innerHTML = '<input id=c type=checkbox><input id=t required>';
            const c = document.getElementById('c'); c.checked = true; c.indeterminate = true;
            document.getElementById('t').setCustomValidity('nope'); document.getElementById('t').value = 'typed';
            return 'ok'
            """, "ok")
        check("""
            const c = document.getElementById('c'), t = document.getElementById('t');
            return c.checked + ' ' + c.indeterminate + ' ' + t.validationMessage + ' ' + t.value + ' ' + t.validity.customError
            """, "true true nope typed true")
    }

    /// Selector calls from script match the form pseudo-classes against the control's state, not its content
    /// attributes (FORM-FACTS): checkedness (radio groups too), selectedness (a single select with none selected shows
    /// its first option), the value for `:placeholder-shown` (a cleared textarea included) and the indeterminate flag.
    /// `:default` keeps reading the attributes.
    func testFormPseudoClassesFollowControlState() {
        check("""
            document.body.innerHTML = '<input id=c type=checkbox><input id=d type=checkbox checked>' +
              '<input type=radio name=r id=r1 checked><input type=radio name=r id=r2>' +
              '<select id=s><option id=o0>a</option><option id=o1>b</option><option id=o2>c</option></select>' +
              '<input id=t placeholder=p value=v><textarea id=a placeholder=p>x</textarea><input id=i type=checkbox>';
            const q = s => [...document.querySelectorAll(s)].map(e => e.id).join(',') || '-';
            const all = () => q(':checked') + ' ' + q(':placeholder-shown') + ' ' + q(':indeterminate');
            const before = all();
            const g = id => document.getElementById(id);
            g('c').checked = true; g('d').checked = false; g('r2').checked = true;
            g('s').selectedIndex = 2; g('t').value = ''; g('a').value = ''; g('i').indeterminate = true;
            return before + ' | ' + all() + ' ' + g('c').matches(':checked') + ' ' + g('d').matches(':checked') + ' ' +
              document.querySelector('#s option:checked').id + ' ' + g('o0').closest(':checked') + ' ' + q(':default')
            """, "d,r1,o0 - - | c,r2,o2 t,a i true false o2 null d,r1")
        // The answers follow the state after the host objects are released and recreated.
        ctx.sweepDOMWrappers()
        check("return [...document.querySelectorAll(':checked')].map(e => e.id).join()", "c,r2,o2")
        // form.reset(): back to the attributes.
        check("""
            document.body.innerHTML = '<form id=f><input id=c type=checkbox checked><textarea id=a placeholder=p></textarea></form>';
            const c = document.getElementById('c'), a = document.getElementById('a');
            c.checked = false; a.value = 'typed';
            const mid = document.querySelectorAll(':checked, :placeholder-shown').length;
            document.getElementById('f').reset();
            return mid + ' ' + [...document.querySelectorAll(':checked, :placeholder-shown')].map(e => e.id).join()
            """, "0 c,a")
    }

    /// The host hears a select's change and reads the chosen option back (the drawn control follows script).
    func testSelectChangeReachesHost() {
        var heard: [String] = []
        ctx.formValueDidChange = { n, v in heard.append(n.justLocalName + "=" + v) }
        check("document.body.innerHTML = '<select id=s><option value=s>S</option><option value=l>L</option></select>'; document.getElementById('s').value = 'l'; return 'ok'", "ok")
        XCTAssertEqual(heard, ["select=l"])
        let sel = tree.hostNode(for: tree.elementByID("s", in: doc)!)!
        XCTAssertEqual(ctx.formSelectedOptions(sel).map { $0.justAttribute(namespaceURI: nil, localName: "value")?.value }, ["l"])
        check("document.getElementById('s').selectedIndex = 0; return 'ok'", "ok")
        XCTAssertEqual(ctx.formSelectedOptions(sel).map { $0.justAttribute(namespaceURI: nil, localName: "value")?.value }, ["s"])
        XCTAssertEqual(heard.last, "select=s")
    }

    // MARK: Per-node state across host object release (wrappers swept, objects recreated)

    /// A MutationObserver keeps observing a node whose wrapper (and so host object) was dropped: WebKit's node owns
    /// its registered observers, so a write through a fresh lookup is still delivered.
    func testMutationObserverSurvivesHostObjectRelease() {
        check("""
            globalThis.seen = [];
            globalThis.mo = new MutationObserver(rs => { for (const r of rs) seen.push(r.type + ':' + (r.attributeName || r.addedNodes.length)) });
            mo.observe(document.getElementById('a'), { attributes: true });
            mo.observe(document.querySelector('p'), { childList: true, subtree: true });
            return 'ok'
            """, "ok")
        ctx.sweepDOMWrappers()
        check("document.getElementById('a').setAttribute('k', '1'); document.querySelector('p').append('x'); return 'ok'", "ok")
        _ = ctx.drainMicrotasks()
        check("return seen.join()", "attributes:k,childList:1")
        ctx.sweepDOMWrappers()
        check("mo.observe(document.getElementById('a'), { attributes: true, attributeFilter: ['z'] }); document.getElementById('a').setAttribute('k', '2'); document.getElementById('a').setAttribute('z', '2'); return 'ok'", "ok")
        _ = ctx.drainMicrotasks()
        check("return seen.join()", "attributes:k,childList:1,attributes:z")
    }

    /// A script element that already ran does not run again when moved after its host object was released.
    func testScriptAlreadyStartedSurvivesHostObjectRelease() {
        ctx.scriptingEnabled = true
        check("""
            globalThis.runs = 0;
            const s = document.createElement('script'); s.textContent = 'runs++'; document.body.appendChild(s);
            return runs
            """, "1")
        ctx.sweepDOMWrappers()
        check("const s = document.querySelector('script'); document.getElementById('a').appendChild(s); return runs", "1")
    }

    /// Parser hooks get whatever host object the embedder looked up: "already started" set through one object holds
    /// for the next one.
    func testScriptStateFromParserHooksSurvivesHostObjectRelease() {
        ctx.scriptingEnabled = true
        let s = tree.createElement("script")
        _ = tree.appendChild(s, to: body)
        tree.release(s)
        do { ctx.markScriptsAlreadyStarted(in: [tree.hostNode(for: s)!]) }
        XCTAssertTrue(ctx.scriptAlreadyStarted(tree.hostNode(for: s)!))
    }

    /// A style element's sheet (identity, inserted rules, disabled) belongs to the element, not its host object.
    func testStyleSheetSurvivesHostObjectRelease() {
        check("""
            document.head.innerHTML = '<style>p { color: red }</style>';
            const sh = document.querySelector('style').sheet; sh.insertRule('i { color: blue }', 1); sh.disabled = true;
            globalThis.sh = sh; return sh.cssRules.length
            """, "2")
        ctx.sweepDOMWrappers()
        check("const st = document.querySelector('style'); return (st.sheet === sh) + ' ' + st.sheet.cssRules.length + ' ' + st.sheet.disabled + ' ' + st.disabled + ' ' + (sh.ownerNode === st)", "true 2 true true true")
    }

    /// Media element state (volume, rate) lives on the element across host object release.
    func testMediaStateSurvivesHostObjectRelease() {
        check("document.body.innerHTML = '<video id=v></video>'; const v = document.getElementById('v'); v.volume = 0.25; v.playbackRate = 2; return v.volume", "0.25")
        rt.runLoop(until: .idle)                          // the queued volumechange / ratechange tasks hold the node
        XCTAssertGreaterThan(ctx.sweepDOMWrappers(), 0)
        check("const v = document.getElementById('v'); return v.volume + ' ' + v.playbackRate", "0.25 2")
    }

    /// The details toggle task fires at the element even when nothing kept its host object until the task ran.
    func testDetailsToggleSurvivesHostObjectRelease() {
        check("""
            document.body.innerHTML = '<details id=d><summary>s</summary>x</details>';
            globalThis.log = []; window.addEventListener('toggle', e => log.push(e.target.id + ':' + e.target.open), true);
            document.getElementById('d').open = true; return 'ok'
            """, "ok")
        ctx.sweepDOMWrappers()
        rt.runLoop(until: .idle)
        check("return log.join()", "d:true")
    }

    /// A canceled click on a radio restores the previously checked radio of the group, which nothing else holds.
    func testCanceledRadioClickRestoresUnheldPreviousRadio() {
        check("document.body.innerHTML = '<input type=radio name=g id=r1 checked><input type=radio name=g id=r2>'; return 'ok'", "ok")
        ctx.sweepDOMWrappers()
        check("const r2 = document.getElementById('r2'); r2.addEventListener('click', e => e.preventDefault()); r2.click(); return r2.checked", "false")
        check("return document.getElementById('r1').checked", "true")
    }

    /// Nodes a parser-inserted script wrote are reported to the parser insertion sink once, though nothing holds their
    /// host objects until the parser's next boundary.
    func testDocumentWriteNodesReportedOnceWithoutHeldHostObjects() {
        ctx.scriptingEnabled = true
        var inserted: [String] = []
        let bodyHost = tree.hostNode(for: body)!
        ctx.parserInsertionSink = { parent, node, _ in if parent === bodyHost { inserted.append(node.justLocalName) } }
        let s = tree.createElement("script")
        let text = tree.createText("document.write('<b>w</b>')")
        _ = tree.appendChild(text, to: s); tree.release(text)
        let script = tree.hostNode(for: s)!                // held: this test is about the written nodes
        tree.release(s)
        ctx.scriptCreatedByParser(script)
        _ = tree.appendChild(s, to: body)
        XCTAssertFalse(ctx.parserPrepareScript(script))
        ctx.finishParsing(tree.hostNode(for: doc)!) {}
        XCTAssertEqual(inserted, ["div", "p", "script", "b"])
        check("return document.body.lastElementChild.outerHTML", "<b>w</b>")
    }

    /// The wrapper map stays keyed by the host object: a wrapper script holds keeps its object, so a fresh lookup
    /// after a sweep returns that same wrapper (expandos included); an unheld one is remade unobservably.
    func testWrapperIdentityAcrossSweep() {
        check("globalThis.held = document.getElementById('a'); held.expando = 1; document.querySelector('p'); return 'ok'", "ok")
        XCTAssertGreaterThan(ctx.sweepDOMWrappers(), 0)
        check("const a = document.getElementById('a'); return (a === held) + ' ' + a.expando + ' ' + (document.querySelector('p') === document.body.lastElementChild)", "true 1 true")
    }
}
