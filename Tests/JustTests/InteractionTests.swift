// InteractionTests — DOM-08. innerText (getter / setter), focus (focusable areas, tabIndex, activeElement, focus /
// blur events, sequential navigation, autofocus, host focus), click() and activation behaviour (checkbox / radio with
// legacy-pre-activation and cancel, label forwarding, summary -> details toggle task, hyperlinks and form submit /
// reset to the host, form owner), over the DOM-19 fake host tree (`FakeNode`, CoreDOMTests.swift).

import XCTest
@testable import Just

final class FakeInteractionHost: JustInteractionHost {
    var styles: [ObjectIdentifier: [String: String]] = [:]
    var focusLog: [String] = []
    var activations: [(String, JustActivationKind)] = []
    var handle = true
    func justComputedStyle(_ element: JustHostNode, _ property: String) -> String? { styles[ObjectIdentifier(element)]?[property] }
    func justFocusChanged(to new: JustHostNode?, from old: JustHostNode?) {
        focusLog.append("\(old.map { justDOMAttr($0, "id") ?? $0.justLocalName } ?? "-")>\(new.map { justDOMAttr($0, "id") ?? $0.justLocalName } ?? "-")")
    }
    func justActivate(_ element: JustHostNode, _ kind: JustActivationKind) -> Bool {
        activations.append((justDOMAttr(element, "id") ?? element.justLocalName, kind)); return handle
    }
}

final class InteractionTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var doc: FakeNode!
    private var host: FakeInteractionHost!
    private var errors: [String] = []
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        doc = FakeNode.document()
        ctx.attachDocument(doc)
        host = FakeInteractionHost()
        ctx.interactionHost = host
        errors = []
        rt.onError = { [unowned self] e in self.errors.append(self.ctx.string(of: e) ?? "?") }
    }
    override func tearDown() {
        ctx = nil; rt.teardown(); rt = nil; doc = nil; host = nil
    }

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
    private func node(_ js: String) -> JustHostNode {
        let v = ctx.eval(source: js, filename: "n.js")
        defer { justFree(h, v) }
        return justDOMHostNode(h, v)!
    }

    /// `B('<tag>', attrs, children...)` builds elements from JS (FakeNode's innerHTML takes no attributes).
    private let builder = """
    function B(tag, attrs) {
      const e = document.createElement(tag);
      for (const k in attrs || {}) e.setAttribute(k, attrs[k]);
      for (let i = 2; i < arguments.length; i++) { const c = arguments[i]; e.append(c); }
      return e;
    }
    """

    // MARK: innerText

    func testInnerTextGetter() {
        check(builder + """
            const d = B('div', {}, B('p', {}, 'Hello   world'), B('p', {}, 'Second'), 'tail', B('br'), 'x');
            document.body.append(d);
            return JSON.stringify(d.innerText)
            """, #""Hello world\n\nSecond\n\ntail\nx""#)
        check(builder + """
            const d = B('div', {}, B('span', {}, ' a '), B('span', {}, ' b '), B('div', {}, 'c'), B('span', {style: 'display:none'}, 'hidden'),
                      B('span', {hidden: ''}, 'h2'), B('script', {}, 'code'), B('span', {style: 'text-transform: uppercase'}, 'up'),
                      B('pre', {}, 'p  re\\n x'));
            document.body.append(d);
            return JSON.stringify(d.innerText)
            """, #""a b\nc\nUP\np  re\n x\n""#)
        check(builder + """
            const t = B('table', {}, B('tr', {}, B('td', {}, 'a'), B('td', {}, 'b')), B('tr', {}, B('td', {}, 'c'), B('td', {}, 'd')));
            document.body.append(t);
            return JSON.stringify(t.innerText)
            """, #""a\tb\nc\td""#)
        // Not being rendered: textContent.
        check(builder + "const d = B('div', {}, B('p', {}, 'a  b'), 'c'); return JSON.stringify(d.innerText)", #""a  bc""#)
        check(builder + "const d = B('div', {style: 'display: none'}, B('p', {}, 'a'), 'c'); document.body.append(d); return JSON.stringify(d.innerText)", #""ac""#)
        // Closed details: only the summary.
        check(builder + """
            const d = B('details', {}, B('summary', {}, 'S'), B('div', {}, 'body'));
            document.body.append(d);
            const a = JSON.stringify(d.innerText);
            d.setAttribute('open', '');
            return a + ' ' + JSON.stringify(d.innerText)
            """, #""S\n" "S\nbody\n""#)
        check(builder + "const s = B('span', {style: 'visibility: hidden'}, 'a', B('b', {style: 'visibility: visible'}, 'b')); document.body.append(B('div', {}, s)); return JSON.stringify(s.innerText)", #""b""#)
    }

    func testInnerTextHostStyle() {
        let el = node(builder + "const e = B('div', {id: 'x'}, B('span', {id: 'y'}, 'one'), B('span', {}, 'two')); document.body.append(e); e")
        let y = (el as! FakeNode).kids[0]
        host.styles[ObjectIdentifier(y)] = ["display": "block"]
        XCTAssertEqual(ctx.innerText(of: el), "one\ntwo")
        host.styles[ObjectIdentifier(y)] = ["display": "none"]
        XCTAssertEqual(ctx.innerText(of: el), "two")
    }

    func testInnerTextSetter() {
        check("""
            const d = document.createElement('div'); d.append(document.createElement('i'));
            d.innerText = 'a\\nb\\r\\nc\\rd\\n';
            return Array.from(d.childNodes, n => n.nodeName === '#text' ? n.data : n.localName).join(',')
            """, "a,br,b,br,c,br,d,br")
        check("const d = document.createElement('div'); d.textContent = 'x'; d.innerText = ''; return d.childNodes.length", "0")
        check("const d = document.createElement('div'); d.innerText = null; return d.childNodes.length", "0")
        check("const d = document.createElement('div'); d.innerText = 42; return d.textContent", "42")
        check("return Object.getOwnPropertyNames(HTMLElement.prototype).filter(n => ['innerText','click','focus','blur','tabIndex'].includes(n)).sort().join()",
              "blur,click,focus,innerText,tabIndex")
    }

    // MARK: Focus

    func testTabIndex() {
        check(builder + """
            const r = [B('a'), B('a', {href: '#'}), B('button'), B('input'), B('div'), B('span', {tabindex: ' 3x'}),
                       B('div', {tabindex: '-2'}), B('div', {tabindex: 'z'}), B('div', {contenteditable: ''}), B('select')];
            return r.map(e => e.tabIndex).join()
            """, "0,0,0,0,-1,3,-2,-1,0,0")
        check("const d = document.createElement('div'); d.tabIndex = 5; return d.getAttribute('tabindex') + ' ' + d.tabIndex", "5 5")
        check("const d = document.createElementNS('http://www.w3.org/2000/svg', 'a'); return d.tabIndex", "0")
        check(builder + "const det = B('details', {}, B('summary'), B('summary')); return det.firstChild.tabIndex + ' ' + det.lastChild.tabIndex", "0 -1")
    }

    func testFocusAndActiveElement() {
        check(builder + """
            const i = B('input', {id: 'i'}), d = B('div', {id: 'd'}), t = B('div', {id: 't', tabindex: '-1'});
            document.body.append(i, d, t);
            const r = [document.activeElement === document.body];
            d.focus(); r.push(document.activeElement === document.body);       // not focusable
            i.focus(); r.push(document.activeElement === i);
            t.focus(); r.push(document.activeElement === t);                    // tabindex -1 is focusable
            t.blur(); r.push(document.activeElement === document.body);
            i.focus(); i.remove(); r.push(document.activeElement === document.body);   // focus fixup
            return r.join()
            """, "true,true,true,true,true,true")
        XCTAssertEqual(host.focusLog, ["->i", "i>t", "t>-", "->i"])
        check(builder + """
            const a = B('button', {disabled: ''}), f = B('fieldset', {disabled: ''}, B('legend', {}, B('input', {id: 'inLegend'})), B('input', {id: 'out'})),
                  h = B('input', {type: 'hidden'}), n = B('div', {style: 'display:none'}, B('button', {id: 'none'})),
                  v = B('button', {style: 'visibility:hidden'}), c = B('input');
            document.body.append(a, f, h, n, v);
            const r = [];
            for (const e of [a, f.querySelector('#inLegend') || f.firstChild.firstChild, f.lastChild, h, n.firstChild, v, c]) { e.focus(); r.push(document.activeElement === e); }
            return r.join()
            """, "false,true,false,false,false,false,false")
    }

    func testFocusEvents() {
        check(builder + """
            var log = [];
            const a = B('input', {id: 'a'}), b = B('input', {id: 'b'});
            document.body.append(a, b);
            const L = (n, t) => n.addEventListener(t, e => log.push(t + '@' + e.target.id + '/' + e.currentTarget.localName + ':' +
                (e.relatedTarget ? e.relatedTarget.id : '-') + (e.isTrusted ? 'T' : 'U') + (e.bubbles ? 'b' : '') + (e instanceof FocusEvent ? 'F' : '')));
            for (const t of ['focus', 'blur', 'focusin', 'focusout']) { L(a, t); L(b, t); L(document.body, t); }
            a.focus(); b.focus(); b.blur();
            return log.join(' ')
            """, "focus@a/input:-TF focusin@a/input:-TbF focusin@a/body:-TbF " +
                 "blur@a/input:bTF focusout@a/input:bTbF focusout@a/body:bTbF focus@b/input:aTF focusin@b/input:aTbF focusin@b/body:aTbF " +
                 "blur@b/input:-TF focusout@b/input:-TbF focusout@b/body:-TbF")
        // activeElement during blur is already body; a blur listener that moves focus wins.
        check(builder + """
            const a = B('input', {id: 'a2'}), b = B('input', {id: 'b2'}), c = B('input', {id: 'c2'});
            document.body.append(a, b, c);
            var seen = '';
            a.addEventListener('blur', () => { seen = document.activeElement.localName; c.focus(); });
            a.focus(); b.focus();
            return seen + ' ' + document.activeElement.id
            """, "body c2")
        XCTAssertEqual(errors, [])
    }

    func testHostFocusAndSequentialNavigation() {
        let a = node(builder + """
            const els = [B('input', {id: 'z1'}), B('div', {id: 't2', tabindex: '2'}), B('a', {id: 'nohref'}), B('a', {id: 'l', href: '#'}),
                         B('div', {id: 't1', tabindex: '1'}), B('div', {id: 'neg', tabindex: '-1'}), B('button', {id: 'z2'}), B('div', {id: 't1b', tabindex: '1'})];
            document.body.append(...els); els[0]
            """)
        let ids = { (ns: [JustHostNode]) in ns.map { justDOMAttr($0, "id") ?? "?" }.joined(separator: ",") }
        XCTAssertEqual(ids(ctx.sequentialFocusOrder()), "t1,t1b,t2,z1,l,z2")
        XCTAssertEqual(ctx.moveFocus().map { justDOMAttr($0, "id")! }, "t1")
        XCTAssertEqual(ctx.moveFocus().map { justDOMAttr($0, "id")! }, "t1b")
        XCTAssertEqual(ctx.moveFocus(backward: true).map { justDOMAttr($0, "id")! }, "t1")
        XCTAssertEqual(ctx.moveFocus(backward: true).map { justDOMAttr($0, "id")! }, "z2")   // wraps
        check("document.getElementById('neg').focus(); return document.activeElement.id", "neg")
        XCTAssertEqual(ctx.moveFocus().map { justDOMAttr($0, "id")! }, "z2")                  // tree order after #neg
        host.focusLog = []
        ctx.hostFocusChanged(to: a)
        check("return document.activeElement.id", "z1")
        XCTAssertEqual(host.focusLog, [])                                                      // host-made: no callback
        ctx.hostFocusChanged(to: nil)
        check("return document.activeElement === document.body", "true")
    }

    func testAutofocus() {
        check(builder + "document.body.append(B('input', {id: 'x', autofocus: '', disabled: ''}), B('input', {id: 'y', autofocus: ''})); return 1", "1")
        XCTAssertEqual(ctx.runAutofocus().map { justDOMAttr($0, "id")! }, "y")
        check("return document.activeElement.id", "y")
        XCTAssertNil(ctx.runAutofocus())                                                       // already focused
    }

    // MARK: click / activation

    func testCheckboxWithoutProvider() {
        let cb = node(builder + "var cb = B('input', {type: 'checkbox', id: 'cb'}); document.body.append(cb); cb")
        XCTAssertFalse(ctx.isChecked(cb))
        check("cb.click(); return 1", "1")
        XCTAssertTrue(ctx.isChecked(cb))
        check("cb.click(); return 1", "1")
        XCTAssertFalse(ctx.isChecked(cb))
        let dis = node(builder + "var d = B('input', {type: 'checkbox', disabled: ''}); document.body.append(d); d.click(); d")
        XCTAssertFalse(ctx.isChecked(dis))
    }

    func testCheckboxEventsAndCancel() {
        let cb = node(builder + """
            var log = [];
            var cb = B('input', {type: 'checkbox', id: 'cb'});
            document.body.append(cb);
            cb.addEventListener('click', e => log.push('click:' + (e instanceof PointerEvent) + (e.isTrusted ? 'T' : 'U') + e.bubbles + e.cancelable + e.composed + e.detail));
            cb.addEventListener('input', e => log.push('input:' + e.bubbles + e.composed + e.isTrusted));
            cb.addEventListener('change', e => log.push('change:' + e.bubbles + e.composed));
            cb
            """)
        check("cb.click(); return log.join(' ')", "click:trueUtruetruetrue1 input:truetruetrue change:truefalse")
        XCTAssertTrue(ctx.isChecked(cb))
        // Canceled: the checkedness comes back, no input / change.
        check("log = []; cb.addEventListener('click', e => e.preventDefault()); const r = cb.click(); return r + ' ' + log.join(' ')",
              "undefined click:trueUtruetruetrue1")
        XCTAssertTrue(ctx.isChecked(cb))
        XCTAssertTrue(ctx.click(cb) == false)
        XCTAssertEqual(errors, [])
    }

    func testCheckedDuringListenerIsNewState() {
        let cb = node(builder + "var cb = B('input', {type: 'checkbox', checked: ''}); document.body.append(cb); cb")
        var seen: [Bool] = []
        ctx.defineFunction(on: ctx.global, name: "__checked", length: 0) { [unowned self] _, _, _ in seen.append(self.ctx.isChecked(cb)); return .undefined }
        check("cb.addEventListener('click', () => __checked()); cb.click(); return 1", "1")
        XCTAssertEqual(seen, [false])
        XCTAssertFalse(ctx.isChecked(cb))
    }

    func testRadioGroup() {
        let a = node(builder + """
            var f = B('form', {}, B('input', {type: 'radio', name: 'g', id: 'r1', checked: ''}), B('input', {type: 'radio', name: 'g', id: 'r2'}));
            var other = B('input', {type: 'radio', name: 'g', id: 'r3', checked: ''});
            document.body.append(f, other);
            var log = [];
            f.addEventListener('change', e => log.push('change:' + e.target.id));
            f.firstChild
            """)
        let b = (a.justNextSibling)!
        let other = node("other")
        check("f.lastChild.click(); return log.join()", "change:r2")
        XCTAssertEqual([ctx.isChecked(a), ctx.isChecked(b), ctx.isChecked(other)], [false, true, true])   // other form owner
        check("log = []; f.lastChild.click(); return log.join()", "")                                 // already checked: no change
        // Canceled click on r1: r1 back to unchecked, r2 re-checked.
        check("log = []; f.firstChild.addEventListener('click', e => e.preventDefault()); f.firstChild.click(); return log.join()", "")
        XCTAssertEqual([ctx.isChecked(a), ctx.isChecked(b)], [false, true])
    }

    func testLabelForwarding() {
        let cb = node(builder + """
            var log = [];
            var cb = B('input', {type: 'checkbox', id: 'c'});
            var l1 = B('label', {for: 'c'}, 'text'), l2 = B('label', {}, B('span', {}, 'x'), B('input', {type: 'checkbox', id: 'inner'}));
            document.body.append(cb, l1, l2);
            document.body.addEventListener('click', e => log.push(e.target.id || e.target.localName));
            cb
            """)
        check("l1.click(); return log.join()", "label,c")
        XCTAssertTrue(ctx.isChecked(cb))
        let inner = node("l2.lastChild")
        check("log = []; l2.firstChild.click(); return log.join()", "span,inner")
        XCTAssertTrue(ctx.isChecked(inner))
        check("log = []; l2.lastChild.click(); return log.join()", "inner")                           // from the control: once
        XCTAssertFalse(ctx.isChecked(inner))
        XCTAssertTrue(justDOMLabeledControl(node("l1")) === cb)
        XCTAssertEqual(justDOMLabels(cb).count, 1)
        check(builder + "const l = B('label', {for: 'nope'}); document.body.append(l); l.click(); return 1", "1")
    }

    func testDetailsToggle() {
        check(builder + """
            globalThis.log = [];
            const d = globalThis.d = B('details', {}, B('summary', {}, 'S'), 'body');
            document.body.append(d);
            d.addEventListener('toggle', e => log.push('toggle:' + d.hasAttribute('open') + e.bubbles + e.isTrusted));
            d.firstChild.click();
            return d.hasAttribute('open') + ' ' + log.length
            """, "true 0")
        _ = rt.runLoop(until: .idle)
        check("return log.join()", "toggle:truefalsetrue")
        // Coalesced: open then close in one task -> one event.
        check("log = []; d.removeAttribute('open'); d.setAttribute('open', ''); d.removeAttribute('open'); return log.length", "0")
        _ = rt.runLoop(until: .idle)
        check("return log.join()", "toggle:falsefalsetrue")
        // Value change while open: no toggle.
        check("log = []; d.setAttribute('open', ''); return 1", "1")
        _ = rt.runLoop(until: .idle)
        check("log = []; d.setAttribute('open', 'x'); return 1", "1")
        _ = rt.runLoop(until: .idle)
        check("return log.length", "0")
        // A second summary is not the details' summary.
        check(builder + "const e = B('details', {}, B('summary'), B('summary')); document.body.append(e); e.lastChild.click(); return e.hasAttribute('open')", "false")
    }

    func testHyperlinkAndForms() {
        check(builder + """
            const f = B('form', {id: 'f'}, B('button', {id: 'sub'}), B('button', {id: 'rst', type: 'reset'}), B('button', {id: 'btn', type: 'button'}),
                        B('input', {type: 'submit', id: 'isub'}), B('a', {id: 'link', href: '/x'}, B('span', {id: 'inlink'})));
            const outside = B('input', {type: 'submit', id: 'out', form: 'f'}), loose = B('button', {id: 'loose'}), na = B('a', {id: 'nohref'});
            document.body.append(f, outside, loose, na);
            for (const id of ['sub', 'rst', 'btn', 'isub', 'inlink', 'out', 'loose', 'nohref']) document.getElementById(id).click();
            return 1
            """, "1")
        XCTAssertEqual(host.activations.map { "\($0.0):\($0.1)" },
                       ["sub:submit", "rst:reset", "isub:submit", "link:hyperlink", "out:submit"])
        // Canceled click: no activation. Provider not forwarding: click() runs it itself.
        host.activations = []
        justSetEventPathProvider(ctx.realm, nil)
        check("document.getElementById('sub').addEventListener('click', e => e.preventDefault()); document.getElementById('sub').click(); document.getElementById('link').click(); return 1", "1")
        XCTAssertEqual(host.activations.map { "\($0.0):\($0.1)" }, ["link:hyperlink"])
    }

    func testFormOwner() {
        let i = node(builder + """
            var f1 = B('form', {id: 'f1'}), f2 = B('form', {id: 'f2'});
            f1.append(B('input', {id: 'a'}), B('input', {id: 'b', form: 'f2'}), B('input', {id: 'c', form: 'nope'}), B('label', {id: 'lab', form: 'f2'}));
            document.body.append(f1, f2, B('div', {id: 'f3'}), B('input', {id: 'd', form: 'f3'}));
            document.getElementById('a')
            """)
        let id = { (n: JustHostNode?) in n.flatMap { justDOMAttr($0, "id") } ?? "-" }
        XCTAssertEqual(id(justDOMFormOwner(i)), "f1")
        XCTAssertEqual(id(justDOMFormOwner(node("document.getElementById('b')"))), "f2")
        XCTAssertEqual(id(justDOMFormOwner(node("document.getElementById('c')"))), "-")
        XCTAssertEqual(id(justDOMFormOwner(node("document.getElementById('lab')"))), "f1")   // not listed: ancestor
        XCTAssertEqual(id(justDOMFormOwner(node("document.getElementById('d')"))), "-")      // id names a div
    }

    func testNoLeaks() {
        var before = 0
        for round in 0..<4 {
            if round == 1 {                          // after a warm-up round (lazy prototypes, interface objects)
                ctx.sweepDOMWrappers(); _ = rt.collectGarbage()
                before = rt.heap.pointee.liveObjects
            }
            _ = run(builder + """
                const cb = B('input', {type: 'checkbox'}), d = B('details', {}, B('summary'));
                document.body.append(cb, d);
                cb.addEventListener('click', () => {}, { once: true });
                cb.click(); cb.focus(); cb.blur(); d.firstChild.click(); d.innerText = 'a\\nb'; void d.innerText;
                cb.remove(); d.remove();
                """)
            _ = rt.runLoop(until: .idle)
        }
        ctx.sweepDOMWrappers()
        _ = rt.collectGarbage()
        XCTAssertLessThanOrEqual(rt.heap.pointee.liveObjects, before + 4)
        XCTAssertEqual(errors, [])
    }
}
