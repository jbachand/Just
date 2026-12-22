import XCTest
@testable import Just

final class CoreDOMEventTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var document: FakeNode!

    override func setUp() {
        var options = JustOptions()
        options.globalScope = .window
        options.poisonFreed = true
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        document = FakeNode.document()
        context.attachDocument(document, readyState: .loading)
    }

    override func tearDown() {
        context = nil
        runtime.teardown()
        runtime = nil
        document = nil
    }

    private func run(_ source: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let value = context.eval(source: source, filename: "<dom-events>")
        defer { context.release(value) }
        if value.isException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail("JavaScript threw \(context.string(of: error) ?? "?")", file: file, line: line)
        }
        return context.string(of: value) ?? "?"
    }

    func testWindowDocumentAndNodePath() {
        XCTAssertEqual(run("""
            var seen = [], parentNode = document.body, child = document.createElement('div');
            parentNode.appendChild(child);
            for (const [name, target] of [['window', window], ['document', document], ['parent', parentNode], ['child', child]]) {
                const log = op => function(e) {
                    if (e.target !== child || e.currentTarget !== this || window.event !== e) throw Error(name);
                    seen.push(name + op + e.eventPhase);
                };
                target.addEventListener('x', log('C'), true);
                target.addEventListener('x', log('B'));
            }
            child.dispatchEvent(new Event('x', {bubbles: true}));
            seen.join(',') + '|' + typeof window.event
            """), "windowC1,documentC1,parentC1,childC2,childB2,parentB3,documentB3,windowB3|undefined")

        XCTAssertEqual(run("""
            seen.length = 0;
            addEventListener('y', () => seen.push('window'), true);
            parentNode.addEventListener('y', e => { seen.push('parent'); e.stopPropagation(); }, true);
            child.addEventListener('y', () => seen.push('child'));
            child.dispatchEvent(new Event('y', {bubbles: true}));
            seen.join(',')
            """), "window,parent")
    }

    func testOnceSurvivesWrapperSweepAndAbortRemovesListeners() {
        _ = run("""
            var fired = 0, controller = new AbortController();
            (() => {
                const element = document.createElement('div');
                element.addEventListener('x', () => fired++, {once: true});
                element.addEventListener('x', () => fired += 100, {signal: controller.signal});
                document.body.appendChild(element);
            })();
            """)
        _ = context.sweepDOMWrappers()
        _ = runtime.collectGarbage()
        XCTAssertEqual(run("""
            controller.abort();
            document.body.firstChild.dispatchEvent(new Event('x'));
            document.body.firstChild.dispatchEvent(new Event('x'));
            fired
            """), "1")
        XCTAssertGreaterThan(context.sweepDOMWrappers(), 0)
    }

    func testNativeInputAndLifecycle() {
        _ = run("""
            var seen = [];
            document.onreadystateCHANGED = () => seen.push('wrong');
            document.onreadystatechange = e => seen.push(document.readyState + '/' + e.isTrusted);
            document.addEventListener('DOMContentLoaded', e => seen.push('dcl/' + e.target.readyState));
            window.addEventListener('DOMContentLoaded', e => seen.push('bubble/' + (e.currentTarget === window)));
            document.addEventListener('load', () => seen.push('document-load'));
            document.body.setAttribute('onload', 'seen.push("body/" + (this === window))');
            window.addEventListener('load', e => seen.push('load/' + (e.target === document) + '/' + (e.currentTarget === window)));
            document.body.addEventListener('pointerdown', e => {
                seen.push(e.pointerType + '/' + e.clientX + '/' + (e.view === window) + '/' + e.isTrusted);
                e.preventDefault();
            });
            document.body.addEventListener('touchstart', e => {
                seen.push('touch/' + e.touches[0].identifier + '/' + (e.touches[0].target === document.body));
            });
            """)
        context.setDocumentReadyState(.interactive)
        XCTAssertEqual(context.dispatchHostEvent(.init(.event, "DOMContentLoaded", bubbles: true), target: document), true)
        context.setDocumentReadyState(.complete)
        context.setDocumentReadyState(.complete)
        XCTAssertEqual(context.dispatchHostEvent(.init(.event, "load"), legacyTargetOverride: true), true)
        var pointer = JustHostEvent(.pointer, "pointerdown", bubbles: true, cancelable: true, composed: true)
        pointer.pointerType = "touch"
        pointer.clientX = 12.8
        let body = justDOMDocBody(document)
        XCTAssertEqual(context.dispatchHostEvent(pointer, target: body), false)
        var touch = JustHostEvent(.touch, "touchstart", bubbles: true)
        touch.touches = [JustHostTouch(identifier: 7, clientX: 13, clientY: 24)]
        XCTAssertEqual(context.dispatchHostEvent(touch, target: body), true)
        XCTAssertEqual(run("seen.join(',')"), "interactive/true,dcl/interactive,bubble/true,complete/true,body/true,load/true/true,touch/12/true/true,touch/7/true")
    }

    func testContentHandlersAndDocumentCreateEvent() {
        XCTAssertEqual(run("""
            var element = document.createElement('button'), seen = [];
            element.setAttribute('onclick', 'seen.push(event.type + "/" + (this === element)); return false;');
            element.addEventListener('click', () => seen.push('listener'));
            var ev = document.createEvent('MouseEvents');
            ev.initMouseEvent('click', true, true, window, 1, 0, 0, 0, 0, false, false, false, false, 0, null);
            var canceled = !element.dispatchEvent(ev);
            element.onclick = 42;
            element.dispatchEvent(new Event('click'));
            element.removeAttribute('onclick');
            [canceled, element.onclick, seen.join(',')].join('|')
            """), "true||click/true,listener,listener")
    }

    func testClosedShadowRetargetsAndNonComposedStopsAtRoot() {
        let host = document.el("div")
        let root = FakeNode(.documentFragment)
        root.doc = document
        root.shadowHost = host
        root.isClosedShadowRoot = true
        let inner = document.el("span")
        root.justInsertChild(inner, before: nil)
        justDOMDocBody(document)?.justInsertChild(host, before: nil)
        let nodes = [host, root, inner]
        context.defineFunction(on: context.global, name: "part", length: 1) { context, _, args in
            guard let index = args.first.flatMap({ Int(context.string(of: $0) ?? "") }), nodes.indices.contains(index) else { return .undefined }
            return context.wrap(nodes[index])
        }
        XCTAssertEqual(run("""
            var host = part(0), root = part(1), inner = part(2), seen = [];
            root.addEventListener('x', e => seen.push('root/' + (e.target === inner) + '/' + e.composedPath().includes(root)));
            host.addEventListener('x', e => seen.push('host/' + (e.target === host) + '/' + e.composedPath().includes(root)));
            window.addEventListener('x', e => seen.push('window/' + (e.target === host) + '/' + e.composedPath().includes(root)));
            inner.dispatchEvent(new Event('x', {bubbles: true}));
            inner.dispatchEvent(new Event('x', {bubbles: true, composed: true}));
            seen.join(',')
            """), "root/true/true,root/true/true,host/true/false,window/true/false")
    }

    func testSlottedTargetAndDefaultPassiveWindowListener() {
        let host = document.el("div")
        let root = FakeNode(.documentFragment)
        root.doc = document
        root.shadowHost = host
        root.isClosedShadowRoot = true
        let slot = document.el("slot")
        root.justInsertChild(slot, before: nil)
        let light = document.el("span")
        host.justInsertChild(light, before: nil)
        light.assignedSlot = slot
        justDOMDocBody(document)?.justInsertChild(host, before: nil)
        context.defineFunction(on: context.global, name: "slotNode", length: 0) { context, _, _ in
            context.wrap(slot)
        }
        XCTAssertEqual(run("""
            var seen = [], light = document.body.firstChild.firstChild, slot = slotNode();
            slot.addEventListener('x', e => seen.push('slot/' + (e.target === light)));
            window.addEventListener('x', e => seen.push('window/' + (e.target === light) + '/' + e.composedPath().includes(slot)));
            light.dispatchEvent(new Event('x', {bubbles: true}));
            window.addEventListener('wheel', e => e.preventDefault());
            seen.push(light.dispatchEvent(new Event('wheel', {bubbles: true, cancelable: true})));
            window.addEventListener('wheel', e => e.preventDefault(), {passive: false});
            seen.push(light.dispatchEvent(new Event('wheel', {bubbles: true, cancelable: true})));
            seen.join(',')
            """), "slot/true,window/true/false,true,false")
    }
}
