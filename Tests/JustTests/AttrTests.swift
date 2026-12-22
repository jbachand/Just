import XCTest
@testable import Just

final class AttrTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!

    override func setUp() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        context.attachDocument(FakeNode.document())
    }

    override func tearDown() {
        runtime.teardown()
        context = nil
        runtime = nil
    }

    private func check(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let value = context.eval(source: source, filename: "attribute-node.js")
        defer { context.release(value) }
        if value.isException {
            let exception = context.takeException()
            defer { context.release(exception) }
            XCTFail(context.errorText(exception) ?? "Attribute script threw", file: file, line: line)
            return
        }
        XCTAssertTrue(context.toBool(value), file: file, line: line)
    }

    func testAttributePrototypeAndLiveNamedNodeMap() {
        check("""
            const element = document.createElement('div');
            const attributes = element.attributes;
            element.id = 'first';
            element.setAttribute('data-test', 'other');
            const attr = attributes.getNamedItem('ID');
            const setter = Object.getOwnPropertyDescriptor(Attr.prototype, 'value').set;
            const start = attributes instanceof NamedNodeMap && attributes === element.attributes &&
                attr instanceof Attr && attr instanceof Node && attr.nodeType === Node.ATTRIBUTE_NODE &&
                attr.name === 'id' && attr.nodeName === 'id' && attr.ownerElement === element &&
                attr.ownerDocument === document && attr.parentNode === null && attr.specified &&
                attributes[0] === attr && attributes.id === attr && !('ID' in attributes) &&
                attributes.item(0) === attr && attributes.item(5) === null &&
                attributes[5] === undefined && Array.from(attributes)[1].value === 'other' &&
                Object.keys(attributes).join(',') === '0,1';

            setter.call(attr, 'changed');
            start && attr === element.getAttributeNode('id') && element.id === 'changed' &&
                attr.textContent === 'changed' && attr.nodeValue === 'changed';
            """)
    }

    func testReplacementAndRemovalDetachTheOldAttribute() {
        check("""
            const element = document.createElement('div');
            element.setAttribute('id', 'old');
            const attributes = element.attributes;
            const previous = attributes.getNamedItem('id');
            const replacement = document.createAttribute('ID');
            replacement.value = 'new';
            const displaced = attributes.setNamedItem(replacement);
            const afterReplace = displaced === previous && previous.ownerElement === null &&
                previous.value === 'old' && replacement.ownerElement === element &&
                attributes.getNamedItem('id') === replacement && attributes.length === 1;

            let error;
            try { document.createElement('span').setAttributeNode(replacement); }
            catch (e) { error = e.name; }
            element.id = 'retained';
            element.removeAttribute('id');
            element.id = 'fresh';
            afterReplace && error === 'InUseAttributeError' && replacement.ownerElement === null &&
                replacement.value === 'retained' && attributes.getNamedItem('id') !== replacement &&
                element.removeAttributeNode(attributes.id).value === 'fresh' && attributes.length === 0;
            """)
    }

    func testNamespaceValueSettersAndDocumentOwnership() {
        check("""
            const element = document.createElement('div');
            const attr = document.createAttributeNS('urn:test', 'p:name');
            element.setAttributeNodeNS(attr);
            attr.textContent = 'first';
            attr.nodeValue = 'second';
            const detached = document.implementation.createHTMLDocument();
            const imported = detached.importNode(attr, true);
            let namespaceError;
            try { document.createAttributeNS(null, 'p:name'); } catch (e) { namespaceError = e.name; }
            const before = attr.namespaceURI === 'urn:test' && attr.prefix === 'p' &&
                attr.localName === 'name' && attr.value === 'second' && attr.name === 'p:name' &&
                element.attributes.getNamedItemNS('urn:test', 'name') === attr &&
                element.attributes['p:name'] === attr && imported !== attr && imported.ownerElement === null &&
                imported.ownerDocument === detached && imported.isEqualNode(attr);
            const adopted = detached.adoptNode(attr);
            before && adopted === attr && attr.ownerElement === null && attr.ownerDocument === detached &&
                attr.value === 'second' && !element.hasAttributeNS('urn:test', 'name') &&
                namespaceError === 'NamespaceError';
            """)
    }
}
