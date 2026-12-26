// CoreDOMTests — DOM-19. Node / Document / Element / CharacterData / NodeList / HTMLCollection over a fake
// embedder tree (`FakeNode`, a plain Swift class implementing JustHostNode). Selectors and HTML come from the host
// (option A): the fake answers simple tag / #id / .class selectors and serializes for innerHTML.

import XCTest
@testable import Just

final class FakeNode: JustHostNode {
    let justKind: JustHostNodeKind
    weak var parentRef: FakeNode?
    var kids: [FakeNode] = []
    weak var doc: FakeNode?
    var attachedRoot: FakeNode?
    var shadowOptions: JustShadowOptions?
    weak var shadowHost: FakeNode?
    weak var assignedSlot: FakeNode?
    var isClosedShadowRoot = false
    var localName = "", ns: String? = nil, prefix: String? = nil
    var attrs: [JustHostAttribute] = []
    var justData = ""
    var dtPublic = "", dtSystem = ""
    var contentType = "text/html"
    var justCompatMode = "CSS1Compat"
    var documentURL = "https://example.test/page"

    init(_ kind: JustHostNodeKind) { justKind = kind }

    static func document() -> FakeNode {
        let d = FakeNode(.document)
        let html = d.el("html"), head = d.el("head"), body = d.el("body")
        d.justInsertChild(html, before: nil); html.justInsertChild(head, before: nil); html.justInsertChild(body, before: nil)
        return d
    }
    func el(_ name: String) -> FakeNode {
        let e = FakeNode(.element); e.localName = name; e.ns = justHTMLNamespace; e.doc = self; return e
    }

    var justParent: JustHostNode? { parentRef }
    var justShadowHost: JustHostNode? { shadowHost }
    var justAttachedShadowRoot: JustHostNode? { attachedRoot }
    var justShadowOptions: JustShadowOptions? { shadowOptions }
    func justAttachShadow(_ options: JustShadowOptions) -> JustHostNode? {
        guard localName == "div" || localName == "span" else { return nil }
        if let root = attachedRoot {
            guard root.shadowOptions?.declarative == true && root.shadowOptions?.open == options.open else { return nil }
            root.shadowOptions?.declarative = false
            return root
        }
        let root = FakeNode(.documentFragment)
        root.doc = doc
        root.shadowHost = self
        root.isClosedShadowRoot = !options.open
        root.shadowOptions = options
        attachedRoot = root
        return root
    }
    var justAssignedSlot: JustHostNode? { assignedSlot }
    var justIsClosedShadowRoot: Bool { isClosedShadowRoot }
    var justFirstChild: JustHostNode? { kids.first }
    var justLastChild: JustHostNode? { kids.last }
    var justPreviousSibling: JustHostNode? {
        guard let p = parentRef, let i = p.kids.firstIndex(where: { $0 === self }), i > 0 else { return nil }
        return p.kids[i - 1]
    }
    var justNextSibling: JustHostNode? {
        guard let p = parentRef, let i = p.kids.firstIndex(where: { $0 === self }), i + 1 < p.kids.count else { return nil }
        return p.kids[i + 1]
    }
    var justOwnerDocument: JustHostNode? { justKind == .document ? nil : doc }
    func justInsertChild(_ child: JustHostNode, before ref: JustHostNode?) {
        let c = child as! FakeNode
        precondition(c.parentRef == nil, "insert of a parented node")
        c.parentRef = self
        if let r = ref, let i = kids.firstIndex(where: { $0 === r }) { kids.insert(c, at: i) } else { kids.append(c) }
    }
    func justRemoveChild(_ child: JustHostNode) {
        kids.removeAll { $0 === child }
        (child as! FakeNode).parentRef = nil
    }
    func justAdopt(into document: JustHostNode) {
        doc = (document as! FakeNode)
        attachedRoot?.justAdopt(into: document)
        for k in kids { k.justAdopt(into: document) }
    }
    var justLocalName: String { localName }
    var justNamespaceURI: String? { ns }
    var justPrefix: String? { prefix }
    var justAttributes: [JustHostAttribute] { attrs }
    func justSetAttribute(_ a: JustHostAttribute) {
        if let i = attrs.firstIndex(where: { $0.namespaceURI == a.namespaceURI && $0.localName == a.localName }) { attrs[i] = a } else { attrs.append(a) }
    }
    func justRemoveAttribute(namespaceURI: String?, localName: String) {
        attrs.removeAll { $0.namespaceURI == namespaceURI && $0.localName == localName }
    }
    var justPublicId: String { dtPublic }
    var justSystemId: String { dtSystem }
    func justCreateElement(localName: String, namespaceURI: String?, prefix: String?) -> JustHostNode? {
        let e = FakeNode(.element); e.localName = localName; e.ns = namespaceURI; e.prefix = prefix; e.doc = self; return e
    }
    func justCreateText(_ data: String) -> JustHostNode? { let t = FakeNode(.text); t.justData = data; t.doc = self; return t }
    func justCreateComment(_ data: String) -> JustHostNode? { let t = FakeNode(.comment); t.justData = data; t.doc = self; return t }
    func justCreateFragment() -> JustHostNode? { let f = FakeNode(.documentFragment); f.doc = self; return f }
    func justCreateDocumentType(name: String, publicId: String, systemId: String) -> JustHostNode? {
        let t = FakeNode(.documentType); t.localName = name; t.dtPublic = publicId; t.dtSystem = systemId; t.doc = self; return t
    }
    var justURL: String { documentURL }
    var justContentType: String { contentType }

    // Host selectors: one simple selector (tag, #id, .class, or tag.class); anything with a bad char is invalid.
    private func simpleMatch(_ n: FakeNode, _ sel: String) -> Bool {
        guard n.justKind == .element else { return false }
        var s = Substring(sel)
        var tag = ""
        while let c = s.first, c != "." && c != "#" { tag.append(c); s.removeFirst() }
        if !tag.isEmpty && tag != "*" && tag.lowercased() != n.localName { return false }
        while let c = s.first {
            s.removeFirst()
            var name = ""
            while let d = s.first, d != "." && d != "#" { name.append(d); s.removeFirst() }
            if c == "#" && n.attrs.first(where: { $0.localName == "id" })?.value != name { return false }
            if c == "." && !(n.attrs.first(where: { $0.localName == "class" })?.value.split(separator: " ").contains(Substring(name)) ?? false) { return false }
        }
        return true
    }
    private func valid(_ sel: String) -> Bool {
        !sel.isEmpty && sel.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "#" || $0 == "-" || $0 == "*" || $0 == "," || $0 == " " }
    }
    func justQuerySelectorAll(_ selectors: String, firstOnly: Bool) -> JustHostQuery {
        guard valid(selectors) else { return .invalid }
        let list = selectors.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [JustHostNode] = []
        justDOMForEachDescendant(self) { d in
            if firstOnly && !out.isEmpty { return }
            let f = d as! FakeNode
            if list.contains(where: { simpleMatch(f, $0) }) { out.append(f) }
        }
        return .nodes(out)
    }
    func justMatches(_ selectors: String) -> Bool? {
        selectors.split(separator: ",").contains { simpleMatch(self, $0.trimmingCharacters(in: .whitespaces)) }
    }
    func serialize() -> String {
        switch justKind {
        case .text: return justData
        case .comment: return "<!--\(justData)-->"
        case .element:
            let a = attrs.map { " \($0.name)=\"\($0.value)\"" }.joined()
            return "<\(localName)\(a)>" + kids.map { $0.serialize() }.joined() + "</\(localName)>"
        default: return kids.map { $0.serialize() }.joined()
        }
    }
    func justInnerHTML() -> String? { kids.map { $0.serialize() }.joined() }
    func justOuterHTML() -> String? { serialize() }
    /// Tiny fixture parser for tags, text, simple quoted attributes, and script source.
    func justSetInnerHTML(_ html: String) -> Bool {
        for k in kids { k.parentRef = nil }
        kids = []
        var stack: [FakeNode] = [self]
        var i = html.startIndex
        let d = justKind == .document ? self : doc!
        while i < html.endIndex {
            if html[i] == "<", let close = html[i...].firstIndex(of: ">") {
                let tag = String(html[html.index(after: i)..<close])
                if tag.hasPrefix("/") { if stack.count > 1 { stack.removeLast() } } else {
                    let words = tag.split(separator: " ")
                    let e = d.el(words.first.map { $0.lowercased() } ?? "div")
                    for word in words.dropFirst() {
                        let pair = word.split(separator: "=", maxSplits: 1)
                        if pair.count == 2 {
                            e.justSetAttribute(JustHostAttribute(String(pair[0]), String(pair[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))))
                        }
                    }
                    stack.last!.justInsertChild(e, before: nil)
                    if e.justLocalName == "script", let end = html[html.index(after: close)...].range(of: "</script>") {
                        let source = String(html[html.index(after: close)..<end.lowerBound])
                        if !source.isEmpty, let text = d.justCreateText(source) { e.justInsertChild(text, before: nil) }
                        i = end.upperBound
                        continue
                    }
                    stack.append(e)
                }
                i = html.index(after: close)
            } else {
                let end = html[i...].firstIndex(of: "<") ?? html.endIndex
                let t = FakeNode(.text); t.justData = String(html[i..<end]); t.doc = d
                stack.last!.justInsertChild(t, before: nil)
                i = end
            }
        }
        return true
    }
}

private final class FrameHost: JustFrameHost {
    private let element: FakeNode
    var active: JustContext?

    init(element: FakeNode) { self.element = element }

    func sameOriginContext(for node: any JustHostNode) -> JustContext? {
        node === element ? active : nil
    }
}

final class CoreDOMTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var doc: FakeNode!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        doc = FakeNode.document()
        ctx.attachDocument(doc)
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil; doc = nil }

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

    func testBasicsAndIdentity() {
        doc.justCompatMode = "BackCompat"
        check("return document.nodeType + ' ' + document.nodeName", "9 #document")
        check("return document.documentElement.tagName + ' ' + document.body.localName + ' ' + document.head.nodeName", "HTML body HEAD")
        check("return document.body === document.body && document.body.parentNode === document.documentElement", "true")
        check("return Object.prototype.toString.call(document.body)", "[object HTMLBodyElement]")
        check("return document.URL + ' ' + document.compatMode + ' ' + document.characterSet", "https://example.test/page BackCompat UTF-8")
        check("document.prepend(document.implementation.createDocumentType('html', '', '')); return document.compatMode", "BackCompat")
        check("return document.body instanceof Node && document instanceof Document && !(document instanceof Element)", "true")
    }

    func testSVGScriptElementBrandAndReflection() {
        check("""
            const svg = 'http://www.w3.org/2000/svg';
            const script = document.createElementNS(svg, 'script');
            script.type = 'application/ecmascript';
            script.async = true;
            return script instanceof SVGScriptElement && script instanceof SVGElement &&
                !(script instanceof HTMLScriptElement) && !(document.createElement('script') instanceof SVGScriptElement) &&
                Object.prototype.toString.call(script) === '[object SVGScriptElement]' &&
                script.getAttribute('type') === 'application/ecmascript' && script.hasAttribute('async');
            """, "true")
    }

    func testIFrameRealmAndNavigation() throws {
        let frame = doc.el("iframe")
        let body = try XCTUnwrap(doc.kids.first?.kids.last)
        body.justInsertChild(frame, before: nil)
        let host = FrameHost(element: frame)
        ctx.frameHost = host
        ctx.configureWebStorage(origin: "https://example.test", host: JustWebStorageHost())
        check("localStorage.setItem('shared', 'parent'); return document.querySelector('iframe').contentWindow === null", "true")

        let first = try XCTUnwrap(ctx.tryNewRealm())
        let firstDocument = FakeNode.document()
        firstDocument.documentURL = "about:blank"
        first.configureSameOriginFrame(parent: ctx, element: frame, url: "about:blank",
                                       baseURL: doc.documentURL, inheritsOrigin: true)
        first.attachDocument(firstDocument)
        host.active = first
        check("""
            const frame = document.querySelector('iframe');
            const child = frame.contentWindow;
            window.firstFrame = child;
            window.firstFrameDocument = frame.contentDocument;
            return child !== window && child === frame.contentWindow &&
                child.Array !== Array && child.parent === window && child.top === window &&
                child.frameElement === frame && child.document === firstFrameDocument &&
                firstFrameDocument.defaultView === child && firstFrameDocument.URL === 'about:blank' &&
                child.localStorage.getItem('shared') === 'parent';
            """, "true")
        check("return firstFrame.setTimeout(() => {}, 1000) > 0", "true")
        XCTAssertEqual(rt.pendingTimerCount, 1)
        check("""
            const frame = document.querySelector('iframe');
            frame.sandbox.add('allow-same-origin');
            return frame.sandbox === frame.sandbox && frame.getAttribute('sandbox') === 'allow-same-origin';
            """, "true")

        first.retireFrameDocument()
        XCTAssertEqual(rt.pendingTimerCount, 0)
        check("return firstFrame.setTimeout(() => {}, 1000)", "0")
        XCTAssertEqual(rt.pendingTimerCount, 0)
        let second = try XCTUnwrap(ctx.tryNewRealm())
        let secondDocument = FakeNode.document()
        secondDocument.documentURL = "about:srcdoc"
        second.configureSameOriginFrame(parent: ctx, element: frame, url: "about:srcdoc",
                                        baseURL: doc.documentURL, inheritsOrigin: true)
        second.attachDocument(secondDocument, readyState: .complete)
        host.active = second
        check("""
            const frame = document.querySelector('iframe');
            return frame.contentDocument !== firstFrameDocument && firstFrameDocument.URL === 'about:blank' &&
                frame.contentDocument.URL === 'about:srcdoc' && frame.contentDocument.readyState === 'complete';
            """, "true")
        check("""
            const frame = document.querySelector('iframe');
            frame.remove();
            return frame.contentDocument === null && frame.contentWindow === null;
            """, "true")
    }

    func testTableCollectionsTrackRowAndCellMutations() {
        check("""
            const table = document.createElement('table');
            const rows = table.rows, bodies = table.tBodies;
            const first = table.insertRow();
            const cells = first.cells;
            const data = first.insertCell();
            const header = document.createElement('th');
            first.insertBefore(header, data);
            first.id = 'first';
            if (!(rows instanceof HTMLCollection) || table.rows !== rows || table.tBodies !== bodies ||
                rows.first !== first || rows.item(0) !== first || bodies.length !== 1 ||
                first.parentNode !== bodies[0] || first.rowIndex !== 0 || first.sectionRowIndex !== 0 ||
                first.cells !== cells || cells.length !== 2 || cells[0] !== header || header.cellIndex !== 0 ||
                data.tagName !== 'TD' || data.cellIndex !== 1) return 'initial';

            const footer = table.createTFoot();
            const footerRow = footer.insertRow();
            table.insertBefore(footer, bodies[0]);
            const heading = table.createTHead();
            const headRow = heading.insertRow();
            const direct = document.createElement('tr');
            table.insertBefore(direct, bodies[0]);
            const before = table.insertRow(2);
            const after = table.insertRow(rows.length);
            if ([headRow, direct, before, first, footerRow, after].some((row, index) => rows[index] !== row) ||
                direct.rowIndex !== 1 || direct.sectionRowIndex !== 1 || after.parentNode !== footer ||
                before.parentNode !== bodies[0] || first.sectionRowIndex !== 1) return 'row order';

            const nested = document.createElement('table');
            data.appendChild(nested);
            nested.insertRow();
            table.deleteRow(-1);
            bodies[0].deleteRow(0);
            first.deleteCell(0);
            if (rows.length !== 4 || rows[2] !== first || footer.rows.length !== 1 ||
                rows.item(4) !== null || rows[4] !== undefined || before.rowIndex !== -1 ||
                cells.length !== 1 || cells[0] !== data || header.cellIndex !== -1 || data.cellIndex !== 0) return 'deletion';
            return 'ok';
            """, "ok")
    }

    func testTableSectionsAndIndexErrors() {
        check("""
            const table = document.createElement('table');
            const body = table.createTBody(), foot = table.createTFoot();
            const extraBody = table.createTBody(), caption = table.createCaption(), head = table.createTHead();
            let errors = [];
            for (const fn of [
                () => table.insertRow(-2), () => table.deleteRow(0),
                () => body.insertRow(1), () => body.deleteRow(-2),
                () => { table.tHead = foot; },
            ]) {
                try { fn(); } catch (e) { errors.push(e.name); }
            }
            if (table.caption !== caption || table.createCaption() !== caption ||
                table.tHead !== head || table.tFoot !== foot ||
                Array.from(table.children, node => node.tagName).join(',') !== 'CAPTION,THEAD,TBODY,TBODY,TFOOT' ||
                table.tBodies[1] !== extraBody) return 'section order';

            const row = body.insertRow();
            try { row.insertCell(1); } catch (e) { errors.push(e.name); }
            try { row.deleteCell(0); } catch (e) { errors.push(e.name); }
            row.deleteCell(-1);
            extraBody.deleteRow(-1);
            table.caption = null;
            table.deleteTHead();
            table.deleteTFoot();
            if (table.caption !== null || table.tHead !== null || table.tFoot !== null) return 'section removal';
            return errors.join(',');
            """, "IndexSizeError,IndexSizeError,IndexSizeError,IndexSizeError,HierarchyRequestError,IndexSizeError,IndexSizeError")
    }

    func testAutonomousCustomElementLifecycle() {
        check("""
            const order = [];
            const before = document.createElement('score-panel');
            before.setAttribute('score', '1');
            document.body.appendChild(before);
            class ScorePanel extends HTMLElement {
                static get observedAttributes() { return ['score']; }
                constructor() { super(); order.push('constructor'); }
                connectedCallback() { order.push('connected'); this.textContent = 'Score ready'; }
                disconnectedCallback() { order.push('disconnected'); }
                attributeChangedCallback(name, oldValue, newValue) { order.push(name + '=' + oldValue + '>' + newValue); }
            }
            customElements.define('score-panel', ScorePanel);
            if (before !== document.querySelector('score-panel') || !(before instanceof ScorePanel) ||
                before.textContent !== 'Score ready' || customElements !== window.customElements ||
                customElements.get('score-panel') !== ScorePanel || customElements.getName(ScorePanel) !== 'score-panel') return 'upgrade';
            before.setAttribute('irrelevant', 'yes');
            before.setAttribute('score', '2');
            before.removeAttribute('score');
            before.remove();
            const later = document.createElement('score-panel');
            if (!(later instanceof ScorePanel) || later.parentNode !== null) return 'createElement';
            document.body.appendChild(later);
            const made = new ScorePanel();
            if (!(made instanceof HTMLElement) || made.localName !== 'score-panel') return 'new';
            return order.join(',');
            """, "constructor,score=null>1,connected,score=1>2,score=2>null,disconnected,constructor,connected,constructor")
    }

    func testCustomElementRegistryUpgradeAndWhenDefined() {
        check("""
            const pending = customElements.whenDefined('late-widget');
            if (pending !== customElements.whenDefined('late-widget')) return 'promise identity';
            pending.then(ctor => { window.customConstructor = ctor; });
            const detached = document.createElement('late-widget');
            const fragment = document.createDocumentFragment();
            fragment.appendChild(detached);
            class LateWidget extends HTMLElement {
                constructor() { super(); this.constructed = true; }
                connectedCallback() { this.mounted = true; }
            }
            customElements.define('late-widget', LateWidget);
            if (detached instanceof LateWidget) return 'too early';
            customElements.upgrade(fragment);
            if (!(detached instanceof LateWidget) || !detached.constructed || detached.mounted) return 'detached upgrade';
            document.body.appendChild(fragment);
            if (!detached.mounted) return 'not connected';
            document.body.innerHTML = '<late-widget></late-widget>';
            if (!(document.body.firstChild instanceof LateWidget) || !document.body.firstChild.mounted) return 'fragment insert';
            try { customElements.define('late-widget', class extends HTMLElement {}); return 'duplicate'; }
            catch (e) { return e.name; }
            """, "NotSupportedError")
        ctx.drainMicrotasks()
        check("return customConstructor === customElements.get('late-widget')", "true")
    }

    func testHTMLElementBrandsAndReflection() {
        check("""
            const a = document.createElement('a'), img = document.createElement('img');
            const svg = document.createElementNS('http://www.w3.org/2000/svg', 'a');
            const xml = document.createElementNS('urn:test', 'div');
            return [a instanceof HTMLAnchorElement, a instanceof HTMLElement, img instanceof HTMLImageElement,
                    svg instanceof SVGElement, svg instanceof HTMLElement, xml instanceof HTMLElement,
                    document.createElement('frob') instanceof HTMLUnknownElement,
                    document.createElement('my-widget').constructor === HTMLElement].join();
            """, "true,true,true,true,false,false,true,true")
        check("""
            const input = document.createElement('input');
            input.setAttributeNS('urn:test', 'disabled', 'yes');
            const before = input.disabled;
            input.disabled = true;
            input.setAttribute('size', '  +18px');
            input.setAttribute('maxlength', '-8');
            input.type = 'CHECKBOX';
            const value = [before, input.disabled, input.size, input.maxLength, input.type, input.getAttribute('type')];
            input.disabled = false;
            value.push(input.getAttributeNS('urn:test', 'disabled'));
            return value.join();
            """, "false,true,18,-1,checkbox,CHECKBOX,yes")
        check("const input = document.createElement('input'); try { input.size = 0 } catch (e) { return e.name }", "IndexSizeError")
    }

    func testURLReflectionAndInheritedHTMLAttributes() {
        check("""
            const base = document.createElement('base');
            base.href = '/assets/';
            document.head.appendChild(base);
            const a = document.createElement('a');
            a.href = 'main.js?x=1';
            const results = [a.href, a.baseURI, a.pathname, a.search, base.href, String(a)];
            a.hash = 'done';
            results.push(a.getAttribute('href'), a.hash);
            return results.join('|');
            """, "https://example.test/assets/main.js?x=1|https://example.test/assets/|/assets/main.js|?x=1|https://example.test/assets/|https://example.test/assets/main.js?x=1|https://example.test/assets/main.js?x=1#done|#done")
        check("""
            const parent = document.createElement('div'), child = document.createElement('span');
            parent.translate = false;
            parent.contentEditable = 'PLAINTEXT-ONLY';
            parent.appendChild(child);
            child.hidden = 'until-found';
            const before = [child.translate, child.isContentEditable, child.contentEditable, child.hidden];
            child.hidden = false;
            child.contentEditable = 'false';
            return before.concat(child.hidden, child.isContentEditable).join();
            """, "false,true,inherit,until-found,false,false")
    }

    func testLiveFormStateAndHostEdits() {
        let input = doc.el("input")
        input.justSetAttribute(JustHostAttribute("id", "native"))
        input.justSetAttribute(JustHostAttribute("value", "original"))
        doc.kids[0].kids[1].justInsertChild(input, before: nil)
        ctx.domTreeDidChange()
        ctx.setFormControlValue(input, "typed")
        check("const input = document.getElementById('native'); return input.value + '/' + input.defaultValue", "typed/original")
        var changed: [String] = []
        ctx.formValueDidChange = { _, value in changed.append(value) }
        check("""
            const i = document.getElementById('native');
            i.value = 'script';
            i.defaultValue = 'new default';
            return [i.value, i.cloneNode().value, i.getAttribute('value')].join();
            """, "script,script,new default")
        XCTAssertEqual(changed, ["script"])
        check("""
            const form = document.createElement('form'), select = document.createElement('select');
            document.body.appendChild(form);
            form.appendChild(select);
            for (const label of ['one','two']) {
                const option = document.createElement('option');
                option.text = label;
                select.appendChild(option);
            }
            const results = [select.value, select.selectedIndex];
            select.value = 'two';
            results.push(select.value, select.selectedIndex);
            form.reset();
            results.push(select.value, select.selectedIndex);
            return results.join();
            """, "one,0,two,1,one,0")
    }

    func testInlineStyleDeclaration() {
        check("""
            const d = document.createElement('div'), style = d.style;
            d.style = 'display: inline; color: #f00';
            const initial = [style === d.style, style instanceof CSSStyleDeclaration, style[0], style.color, style.display];
            d.setAttribute('style', 'margin: 1px 2px; --Brand: X');
            const synced = [style.marginTop, style.marginLeft, style.getPropertyValue('--Brand'), style.getPropertyValue('--brand')];
            style.backgroundColor = 'blue';
            style.setProperty('display', 'none', 'important');
            style.display = 'made-up-display';
            const priority = [style.display, style.getPropertyPriority('DISPLAY'), style.removeProperty('background-color')];
            return initial.concat(synced, priority, [...style].includes('margin-top')).join('|');
            """, "true|true|display|rgb(255, 0, 0)|inline|1px|2px|X||none|important|blue|true")
        check("""
            const d = document.createElement('div');
            d.style.cssText = 'content: "a;b:c"; --Rule: {a:b}; color: green !important; color: red';
            return [d.style.getPropertyValue('content'), d.style.getPropertyValue('--Rule'),
                    d.style.color, d.getAttribute('style').includes('!important')].join('|');
            """, "\"a;b:c\"|{a:b}|green|true")
    }

    func testDOMRectGeometry() {
        check("""
            const measured = document.body.getBoundingClientRect(), boxes = document.body.getClientRects();
            const rect = new DOMRect(5, 10, -3, -6);
            const copy = DOMRectReadOnly.fromRect(rect);
            rect.width = 2;
            return [measured instanceof DOMRect, copy instanceof DOMRectReadOnly, copy instanceof DOMRect,
                    copy.left, copy.top, copy.right, copy.bottom, rect.right,
                    Object.keys(copy.toJSON()).join(' '), Number.isNaN(new DOMRect(NaN).left), boxes.length, boxes.item(0)].join('|');
            """, "true|true|false|2|4|5|10|7|x y width height top right bottom left|true|0|")
    }

    func testScriptAttachedShadowRoots() {
        check("""
        var host=document.createElement('div'); document.body.appendChild(host);
        var root=host.attachShadow({mode:'open',clonable:true,serializable:true,slotAssignment:'manual',delegatesFocus:true});
        var child=document.createElement('span'); child.id='inside'; child.textContent='scores'; root.appendChild(child);
        return [root instanceof ShadowRoot,root instanceof DocumentFragment,root.host===host,host.shadowRoot===root,
                root.mode,root.clonable,root.serializable,root.delegatesFocus,root.slotAssignment,root.parentNode===null,
                child.getRootNode()===root,child.getRootNode({composed:true})===document,child.isConnected,
                root.querySelector('#inside')===child,document.querySelector('#inside')===null,
                host.cloneNode(false).shadowRoot.firstChild.textContent].join('|')
        """, "true|true|true|true|open|true|true|true|manual|true|true|true|true|true|true|scores")
        check("""
        var host=document.createElement('span'),root=host.attachShadow({mode:'closed'});
        var kinds=[]; for (const fn of [()=>root.appendChild(host),()=>host.attachShadow({mode:'open'}),
            ()=>document.adoptNode(root),()=>root.cloneNode(),()=>document.createElement('input').attachShadow({mode:'open'}),
            ()=>document.createElement('div').attachShadow({mode:'other'})]) {
            try { fn() } catch(e) { kinds.push(e.name) }
        }
        return [host.shadowRoot===null,root.mode,root.slotAssignment,kinds.join(',')].join('|')
        """, "true|closed|named|HierarchyRequestError,NotSupportedError,HierarchyRequestError,NotSupportedError,NotSupportedError,TypeError")
    }

    func testTreeMutation() {
        check("""
            const d = document.createElement('DIV'), t = document.createTextNode('hi');
            d.appendChild(t); document.body.appendChild(d);
            const s = document.createElement('span'); d.insertBefore(s, t);
            return d.childNodes.length + ' ' + d.firstChild.nodeName + ' ' + d.lastChild.data + ' ' + d.textContent + ' ' + d.isConnected
            """, "2 SPAN hi hi true")
        check("""
            const b = document.body, a = document.createElement('a'), c = document.createElement('c');
            b.append(a, 'x', c); a.after('y'); c.before('z'); a.remove();
            return Array.from(b.childNodes, n => n.nodeName === '#text' ? n.data : n.localName).join(',')
            """, "div,y,x,z,c")
        check("""
            const p = document.createElement('p'); p.textContent = 'one';
            const r = p.replaceChild(document.createElement('b'), p.firstChild);
            return r.data + ' ' + p.innerHTML + ' ' + p.outerHTML
            """, "one <b></b> <p><b></b></p>")
        check("""
            const f = document.createDocumentFragment(); f.append('a', document.createElement('i'));
            document.body.replaceChildren(f);
            return f.childNodes.length + ' ' + document.body.childNodes.length + ' ' + document.body.children.length
            """, "0 2 1")
    }

    func testErrors() {
        check("const d = document.createElement('div'); d.appendChild(d)",
              "D:HierarchyRequestError: Failed to execute 'appendChild' on 'Node': The new child element contains the parent.")
        check("document.body.removeChild(document.createElement('x'))",
              "D:NotFoundError: Failed to execute 'removeChild' on 'Node': The node to be removed is not a child of this node.")
        check("document.body.replaceChild(document.createElement('a'), document.createElement('b'))",
              "D:NotFoundError: Failed to execute 'replaceChild' on 'Node': The node to be replaced is not a child of this node.")
        check("document.body.insertBefore(document.createElement('a'), document.createElement('b'))",
              "D:NotFoundError: The object can not be found here.")
        check("document.appendChild(document.createElement('x'))",
              "D:HierarchyRequestError: The operation would yield an incorrect node tree.")
        check("document.createElement('1bad')", "D:InvalidCharacterError: The string contains invalid characters.")
        check("document.body.setAttributeNS(null, 'a:b', '1')",
              "D:NamespaceError: Failed to execute 'setAttributeNS' on 'Element': 'a:b' is not valid in namespace 'null'.")
        check("document.importNode(document)",
              "D:NotSupportedError: Failed to execute 'importNode' on 'Document': The node provided is a document, which may not be imported.")
        check("document.createTextNode('abc').substringData(9, 1)", "D:IndexSizeError: The index is not in the allowed range.")
        check("document.querySelector('a[')", "D:SyntaxError: The string did not match the expected pattern.")
        check("Node.prototype.appendChild.call({}, document.body)", "TypeError: Can only call Node.appendChild on instances of Node")
    }

    func testAttributes() {
        check("""
            const e = document.createElement('div');
            e.setAttribute('ID', 'x'); e.className = 'a b'; e.toggleAttribute('hidden');
            return e.getAttributeNames().join() + '|' + e.id + '|' + e.getAttribute('CLASS') + '|' + e.hasAttribute('hidden')
            """, "id,class,hidden|x|a b|true")
        check("""
            const e = document.createElement('div'); e.setAttributeNS('urn:x', 'p:q', 'v');
            return e.getAttributeNS('urn:x', 'q') + ' ' + e.getAttribute('p:q') + ' ' + e.hasAttributeNS('urn:x', 'q');
            """, "v v true")
        check("const e = document.createElement('div'); e.setAttribute('a','1'); e.removeAttribute('a'); return e.hasAttributes()", "false")
    }

    func testCollectionsAreLive() {
        check("""
            const b = document.body, kids = b.childNodes, els = b.children, divs = document.getElementsByTagName('div');
            const before = kids.length + '/' + els.length + '/' + divs.length;
            const d = document.createElement('div'); d.id = 'k'; b.append(d, 't');
            return before + ' ' + kids.length + '/' + els.length + '/' + divs.length + ' ' + (b.childNodes === kids) + ' ' + els.k.id + ' ' + divs[0].id
            """, "0/0/0 2/1/1 true k k")
        check("""
            document.body.innerHTML = '<p></p><p></p>';
            document.body.children[0].className = 'x y';
            const c = document.getElementsByClassName('y');
            return c.length + ' ' + [...document.body.childNodes].length + ' ' + Object.keys(document.body.children).join()
            """, "1 2 0,1")
        // Child lists stay live across attribute / text writes between reads (cached by the child-list version).
        check("""
            const b = document.body; b.innerHTML = '<p>a</p>'; const kids = b.childNodes, els = b.children, cls = document.getElementsByClassName('z');
            const n0 = kids.length + '/' + els.length + '/' + cls.length;
            b.firstChild.className = 'z'; b.firstChild.firstChild.data = 'b';
            const n1 = kids.length + '/' + els.length + '/' + cls.length;
            b.append(document.createElement('i')); b.firstChild.remove();
            return n0 + ' ' + n1 + ' ' + kids.length + '/' + els.length + '/' + cls.length + ' ' + els[0].localName
            """, "1/1/0 1/1/1 1/1/0 i")
        check("""
            document.body.innerHTML = '<p><b></b></p>'; const bs = document.getElementsByTagName('b'), ss = document.scripts;
            const n0 = bs.length; bs[0].setAttribute('x', '1'); const n1 = bs.length;
            document.body.firstChild.append(document.createElement('b'), document.createElement('script'));
            const n2 = bs.length + '/' + ss.length; bs[0].remove();
            return n0 + ' ' + n1 + ' ' + n2 + ' ' + bs.length
            """, "1 1 2/1 1")
        check("""
            document.body.innerHTML = '<p><b></b></p><i></i>'; const all = document.body.getElementsByTagName('*');
            const a = Array.from(all, e => e.localName).join(); document.body.append(document.createElement('u'));
            return a + ' ' + Array.from(all, e => e.localName).join()
            """, "p,b,i p,b,i,u")
    }

    func testSelectorsThroughHost() {
        check("""
            document.body.innerHTML = '<div><span></span><span></span></div>';
            const s = document.body.querySelectorAll('span'); document.body.querySelector('span').id = 'first';
            return s.length + ' ' + document.querySelector('#first').localName + ' ' + document.querySelector('span').matches('#first') +
                ' ' + document.getElementById('first').closest('div').localName
            """, "2 span true div")
    }

    func testTextAndClone() {
        check("""
            const p = document.createElement('p'); p.append('ab', 'cd', ''); p.normalize();
            const t = p.firstChild, u = t.splitText(1);
            return p.childNodes.length + ' ' + t.data + ' ' + u.data + ' ' + u.wholeText
            """, "2 a bcd abcd")
        check("""
            const p = document.createElement('p'); p.setAttribute('x','1'); p.append(document.createElement('i'), 'z');
            const c = p.cloneNode(true), s = p.cloneNode();
            return c.isEqualNode(p) + ' ' + s.childNodes.length + ' ' + c.outerHTML + ' ' + (c !== p)
            """, "true 0 <p x=\"1\"><i></i>z</p> true")
        check("""
            const a = document.createElement('a'), b = document.createElement('b'); document.body.append(a, b);
            return a.compareDocumentPosition(b) + ' ' + b.compareDocumentPosition(a) + ' ' + document.body.compareDocumentPosition(a) + ' ' + a.compareDocumentPosition(document.body)
            """, "4 2 20 10")
        check("document.title = 'Hello  there'; return document.title + ' ' + document.head.firstChild.localName", "Hello there title")
        check("const t = new Text('q'), c = new Comment('c'), f = new DocumentFragment(); return t.data + c.nodeType + f.nodeType + (t.ownerDocument === document)", "q811true")
    }

    func testMutationHookAndHostChanges() {
        var seen: [JustDOMMutation] = []
        ctx.domMutationHook = { seen.append($0) }
        _ = run("document.body.append('x'); document.body.setAttribute('a','b'); document.body.firstChild.data = 'y'")
        XCTAssertEqual(seen.map(\.kind), [.childList, .attributes, .characterData])
        let body = doc.kids[0].kids[1]
        XCTAssertEqual(seen.map { $0.addedNodes.count }, [1, 0, 0])
        XCTAssertTrue(seen.first?.addedNodes.first === body.kids.first)
        // A change the host makes itself shows in live collections after domTreeDidChange.
        check("globalThis.kids = document.body.childNodes; return kids.length", "1")
        body.justInsertChild(doc.el("em"), before: nil)
        ctx.domTreeDidChange()
        check("return kids.length", "2")
        seen.removeAll()
        _ = run("document.body.firstChild.remove()")
        XCTAssertEqual(seen.map(\.kind), [.childList])
        XCTAssertEqual(seen.first?.addedNodes.count, 0)
    }

    func testWrapperSweep() {
        _ = run("for (let i = 0; i < 50; i++) document.body.append(document.createElement('i'))")
        XCTAssertGreaterThan(ctx.domWrapperCount, 50)
        _ = run("document.body.firstChild.expando = 1")
        let dropped = ctx.sweepDOMWrappers()
        XCTAssertGreaterThan(dropped, 40)
        check("return document.body.firstChild.expando + ' ' + (document.body.lastChild === document.body.lastChild)", "1 true")
    }
}
