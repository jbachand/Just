import XCTest
@testable import Just

final class HostMutationObserverTests: XCTestCase {
    private var page: PageHarness!

    override func setUp() { page = PageHarness(poison: true) }
    override func tearDown() { page = nil }

    private func check(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = page.check(source)
        XCTAssertTrue(result.ok, result.detail, file: file, line: line)
    }

    func testTakeRecordsSnapshotsAndOldValues() {
        check("""
            var body = document.body, element = document.createElement('div'), text = document.createTextNode('old');
            element.appendChild(text);
            body.appendChild(element);
            var mo = new MutationObserver(() => {});
            mo.observe(body, {subtree: true, childList: true, attributeOldValue: true,
                              attributeFilter: ['id'], characterDataOldValue: true});
            element.setAttribute('class', 'ignored');
            element.setAttribute('id', 'first');
            element.setAttribute('id', 'second');
            text.appendData(' text');
            var last = document.createElement('span');
            body.appendChild(last);
            body.removeChild(element);
            var all = mo.takeRecords();
            WebKitMutationObserver === MutationObserver &&
            all.length === 5 &&
            all[0] instanceof MutationRecord && all[0].type === 'attributes' && all[0].attributeName === 'id' &&
            all[0].attributeNamespace === null && all[0].oldValue === null &&
            all[1].target === element && all[1].oldValue === 'first' &&
            all[2].type === 'characterData' && all[2].target === text && all[2].oldValue === 'old' &&
            all[3].type === 'childList' && all[3].target === body && all[3].addedNodes[0] === last &&
            all[3].addedNodes === all[3].addedNodes && all[3].previousSibling === element && all[3].nextSibling === null &&
            all[4].removedNodes[0] === element && all[4].previousSibling === null && all[4].nextSibling === last &&
            mo.takeRecords().length === 0
            """)
    }

    func testDeliveryOrderAndReentrantDisconnect() {
        page.run("""
            var body = document.body, seen = [], first = new MutationObserver(function(records, observer) {
                seen.push('first/' + (this === observer && observer === first) + '/' + records.length);
                this.disconnect();
                body.setAttribute('id', 'second');
            });
            var second = new MutationObserver((records) => seen.push('second/' + records.length));
            second.observe(body, {attributes: true});
            first.observe(body, {attributes: true});
            Promise.resolve().then(() => seen.push('before'));
            body.setAttribute('id', 'first');
            Promise.resolve().then(() => seen.push('after'));
            """)
        page.settle()
        check("seen.join() === 'before,first/true/1,second/2,after'")
    }

    func testRemovedSubtreeIsObservedUntilCheckpoint() {
        page.run("""
            var seen = [], body = document.body, child = document.createElement('section'), nested = document.createElement('i');
            child.appendChild(nested);
            body.appendChild(child);
            new MutationObserver(records => seen.push(...records.map(record => record.type)))
                .observe(body, {childList: true, attributes: true, subtree: true});
            child.remove();
            nested.setAttribute('id', 'before');
            """)
        page.settle()
        page.run("nested.setAttribute('id', 'after')")
        page.settle()
        check("seen.join() === 'childList,attributes'")
    }

    func testReplaceAndInnerHTMLQueueOneRecordEach() {
        check("""
            var body = document.body, first = document.createElement('div'), last = document.createElement('span');
            body.appendChild(first);
            body.appendChild(last);
            var observer = new MutationObserver(() => {});
            observer.observe(body, {childList: true});
            var fragment = document.createDocumentFragment(), a = document.createElement('i'), b = document.createElement('b');
            fragment.appendChild(a);
            fragment.appendChild(b);
            body.replaceChild(fragment, first);
            body.innerHTML = '<p>new</p>';
            var records = observer.takeRecords();
            records.length === 2 &&
            records[0].addedNodes[0] === a && records[0].addedNodes[1] === b &&
            records[0].removedNodes[0] === first && records[0].nextSibling === last &&
            records[1].addedNodes[0] === body.firstChild && records[1].removedNodes.length === 3
            """)
    }

    func testOptionValidationAndObserveUpdatesRegistration() {
        check("""
            var m = new MutationObserver(function(){}), node = document.body, failures = [];
            for (const opts of [{}, {childList: true, attributes: false, attributeOldValue: true},
                                {childList: true, attributes: false, attributeFilter: []},
                                {childList: true, characterData: false, characterDataOldValue: true}]) {
                try { m.observe(node, opts); } catch (error) { failures.push(error.name); }
            }
            m.observe(node, {attributes: true});
            m.observe(node, {childList: true});
            node.setAttribute('id', 'ignored');
            node.appendChild(document.createElement('small'));
            var records = m.takeRecords();
            failures.join() === 'TypeError,TypeError,TypeError,TypeError' &&
            records.length === 1 && records[0].type === 'childList'
            """)
    }

    func testParserInsertionsReachObserversAtNextBoundary() {
        let document = page.doc!
        let body = document.kids[0].kids[1]
        let first = document.el("script")
        body.justInsertChild(first, before: nil)
        page.ctx.scriptCreatedByParser(first)
        page.ctx.parserPrepareScript(first)
        page.run("""
            var seen = [];
            new MutationObserver(records => {
                seen.push(...records.map(record => record.previousSibling.localName + '>' + record.addedNodes[0].localName));
            }).observe(document.body, {childList: true});
            """)

        let node = document.el("p")
        let next = document.el("script")
        body.justInsertChild(node, before: nil)
        body.justInsertChild(next, before: nil)
        page.ctx.scriptCreatedByParser(next)
        page.ctx.parserPrepareScript(next)
        check("seen.join() === 'script>p,p>script'")

        body.justInsertChild(document.el("span"), before: nil)
        page.ctx.finishParsing(document) {}
        check("seen.join() === 'script>p,p>script,script>span'")
    }

    /// A custom element defined before the parser creates it is constructed at the next parser boundary (HTML "create
    /// an element for a token" with a definition) and connected, before the next script runs.
    func testParserCreatedCustomElementIsUpgraded() {
        let document = page.doc!
        let body = document.kids[0].kids[1]
        let first = document.el("script")
        body.justInsertChild(first, before: nil)
        page.ctx.scriptCreatedByParser(first)
        page.ctx.parserPrepareScript(first)
        page.run("""
            var built = [];
            customElements.define('x-e', class extends HTMLElement {
                constructor() { super(); built.push('c'); this.made = true; }
                connectedCallback() { built.push('connected'); }
            });
            """)
        let element = document.el("x-e")
        body.justInsertChild(element, before: nil)
        let other = document.el("x-other")
        body.justInsertChild(other, before: nil)
        let next = document.el("script")
        body.justInsertChild(next, before: nil)
        page.ctx.scriptCreatedByParser(next)
        page.ctx.parserPrepareScript(next)
        check("""
            var e = document.querySelector('x-e');
            built.join() === 'c,connected' && e.made === true &&
            e instanceof customElements.get('x-e') && document.querySelector('x-other').made === undefined
                || [built.join(), e.made, e instanceof customElements.get('x-e')].join('|')
            """)
        body.justInsertChild(document.el("x-e"), before: nil)
        page.ctx.finishParsing(document) {}
        check("built.join() === 'c,connected,c,connected' && document.querySelectorAll('x-e')[1].made === true || built.join()")
    }

    /// The host hears each definition (it answers `:defined` on its own tree), once, before the upgrades run.
    func testCustomElementDefinedHook() {
        var names: [String] = []
        page.ctx.customElementDefinedHook = { names.append($0) }
        page.run("""
            customElements.define('x-one', class extends HTMLElement {});
            try { customElements.define('x-one', class extends HTMLElement {}); } catch (e) {}
            customElements.define('x-two', class extends HTMLElement {});
            """)
        XCTAssertEqual(names, ["x-one", "x-two"])
    }
}
