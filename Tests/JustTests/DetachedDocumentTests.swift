import XCTest
@testable import Just

extension FakeNode {
    func justCreateDocument(contentType: String, url: String) -> JustHostNode? {
        guard justKind == .document else { return nil }
        let document = FakeNode(.document)
        document.contentType = contentType
        document.documentURL = url
        return document
    }

    func justParseHTMLDocument(_ source: String, url: String) -> JustHostNode? {
        guard justKind == .document else { return nil }
        let document = FakeNode.document()
        document.documentURL = url
        return document.kids[0].kids[1].justSetInnerHTML(source) ? document : nil
    }
}

final class DetachedDocumentTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var document: FakeNode!

    override func setUp() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        document = FakeNode.document()
        context.attachDocument(document)
        context.scriptingEnabled = true
    }

    override func tearDown() {
        runtime.teardown()
        context = nil
        runtime = nil
        document = nil
    }

    private func expect(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let value = context.eval(source: source, filename: "detached-document.js")
        if value.isException {
            let exception = context.takeException()
            XCTFail(context.errorText(exception) ?? "Unknown exception", file: file, line: line)
            context.release(exception)
            return
        }
        defer { context.release(value) }
        XCTAssertEqual(context.string(of: value), expected, file: file, line: line)
    }

    func testHTMLDocumentIsDetachedAndScriptsStayInertAfterAdoption() {
        expect("""
            const parser = new DOMParser();
            const doc = parser.parseFromString("<section>kept<script>globalThis.touched = true</script></section>", "text/html");
            const element = doc.body.firstElementChild;
            const before = [doc instanceof Document, doc instanceof XMLDocument, doc.URL, doc.defaultView,
                            doc.readyState, doc.hasFocus(), element.ownerDocument === doc, element.localName];
            document.body.appendChild(document.adoptNode(element));
            [...before, element.ownerDocument === document, document.defaultView === window, typeof touched].join(",");
            """, "true,false,https://example.test/page,,complete,false,true,section,true,true,undefined")
    }

    func testDocumentLocationAndScriptCollection() {
        context.window.url = "https://example.test/shop"
        expect("""
            const inactive = document.implementation.createHTMLDocument();
            const descriptor = Object.getOwnPropertyDescriptor(document, 'location');
            const scripts = document.scripts;
            const s = document.createElement('script');
            s.id = 'checkout';
            document.body.appendChild(s);
            document.body.appendChild(document.createElementNS('http://www.w3.org/2000/svg','script'));
            const checks = [document.location === window.location, document.location.pathname === '/shop',
                            inactive.location === null, descriptor.configurable === false, typeof descriptor.set === 'function',
                            scripts === document.scripts, scripts.length === 1, Array.from(scripts)[0] === s,
                            scripts.namedItem('checkout') === s];
            s.remove();
            checks.concat(scripts.length === 0).every(Boolean);
            """, "true")
    }

    func testLiveDocumentCollectionsFollowHrefAndNamespace() {
        expect("""
            const links=document.links, anchors=document.anchors, imgs=document.images, forms=document.forms;
            const a=document.createElement('a'), area=document.createElement('area'), svg=document.createElementNS('http://www.w3.org/2000/svg','a');
            a.id='home'; a.setAttribute('name',''); area.setAttribute('href',''); svg.setAttribute('href','ignored');
            const img=document.createElement('img'), form=document.createElement('form'), embed=document.createElement('embed');
            document.body.append(a,area,svg,img,form,embed);
            const before=links.length===1 && links[0]===area && anchors.length===1 && imgs[0]===img &&
                forms[0]===form && document.plugins===document.embeds && document.plugins[0]===embed;
            a.setAttribute('href','/'); area.remove(); a.removeAttribute('name');
            before && links===document.links && links.length===1 && links.namedItem('home')===a && anchors.length===0;
            """, "true")
    }

    func testXMLNamespaceMetadataAndMalformedInput() {
        expect("""
            const parser = new DOMParser();
            const doc = parser.parseFromString('<?xml version="1.0" encoding="ISO-8859-1"?><p:Root xmlns:p="urn:p" xmlns:q="urn:q" q:value="one"><Child>café</Child></p:Root>', "application/xml");
            const root = doc.documentElement;
            const error = parser.parseFromString("<q:missing/>", "text/xml").documentElement;
            const faults = [];
            try { parser.parseFromString("<x/>", "text/plain"); } catch(e) { faults.push(e.name); }
            [doc instanceof XMLDocument, doc.contentType, root.nodeName, root.prefix, root.namespaceURI,
             root.getAttributeNS("urn:q", "value"), root.firstElementChild.namespaceURI, root.textContent,
             error.localName, error.namespaceURI, ...faults].join(",");
            """, "true,application/xml,p:Root,p,urn:p,one,,café,parsererror,http://www.mozilla.org/newlayout/xml/parsererror.xml,TypeError")
    }

    func testDOMImplementationFactoriesAndDoctypeAdoption() {
        expect("""
            const impl = document.implementation;
            const blank = impl.createHTMLDocument();
            const html = impl.createHTMLDocument("  A < B  ");
            const doctype = impl.createDocumentType("q:item", "public", "system");
            const xml = impl.createDocument("urn:example", "q:item", doctype);
            const faults = [];
            try { impl.createDocumentType("a::b", "", "") } catch(e) { faults.push(e.name) }
            try { impl.createDocument(null, "p:x") } catch(e) { faults.push(e.name) }
            [impl === document.implementation, impl instanceof DOMImplementation, impl.hasFeature("old"),
             html.title, html.head.firstChild.textContent, blank.head.children.length, html.doctype.name,
             html.body.tagName, html.URL, html.compatMode, xml instanceof XMLDocument, xml.doctype === doctype,
             xml.documentElement.ownerDocument === xml, doctype.publicId, doctype.systemId,
             xml.documentElement.nodeName, ...faults].join(",");
            """, "true,true,true,A < B,  A < B  ,0,html,BODY,about:blank,CSS1Compat,true,true,true,public,system,q:item,InvalidCharacterError,NamespaceError")
    }

    func testChildKeepsDetachedDocumentAliveAcrossSweep() {
        expect("""
            globalThis.child = new DOMParser().parseFromString("<root><child/></root>", "text/xml").documentElement.firstChild;
            child.localName;
            """, "child")
        _ = context.sweepDOMWrappers()
        expect("[child.parentNode.localName, child.ownerDocument.contentType].join(',')", "root,text/xml")
        expect("""
            document.adoptNode(child);
            [child.parentNode, child.ownerDocument === document].join(',');
            """, ",true")
    }
}

