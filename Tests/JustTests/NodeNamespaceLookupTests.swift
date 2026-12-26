// NodeNamespaceLookupTests — Node.lookupPrefix / lookupNamespaceURI / isDefaultNamespace (DOM/Impl/NodeNamespaces.swift).
// The expected answers are the DOM standard's "locate a namespace" results (the same script prints true in WKWebView).

import XCTest
@testable import Just

final class NodeNamespaceLookupTests: XCTestCase {
    func testLocateNamespaceAndPrefix() {
        let page = PageHarness()
        let r = page.check("""
            const HTML = 'http://www.w3.org/1999/xhtml', SVG = 'http://www.w3.org/2000/svg', XMLNS = 'http://www.w3.org/2000/xmlns/';
            const div = document.createElement('div'); document.body.appendChild(div);
            const svg = document.createElementNS(SVG, 'svg'); div.appendChild(svg);
            const pref = document.createElementNS('urn:x', 'p:item'); svg.appendChild(pref);
            pref.setAttributeNS(XMLNS, 'xmlns:q', 'urn:q');
            const child = document.createElement('span'); pref.appendChild(child);
            const text = document.createTextNode('t'); child.appendChild(text);
            const frag = document.createDocumentFragment();
            typeof Node.prototype.lookupPrefix === 'function' && Node.prototype.lookupNamespaceURI.length === 1
                && div.lookupNamespaceURI(null) === HTML && div.isDefaultNamespace(HTML) && !div.isDefaultNamespace(SVG)
                && svg.lookupNamespaceURI(null) === SVG && svg.isDefaultNamespace(SVG)
                && pref.lookupNamespaceURI('p') === 'urn:x' && pref.lookupPrefix('urn:x') === 'p'
                && pref.lookupNamespaceURI('q') === 'urn:q' && child.lookupNamespaceURI('q') === 'urn:q'
                && text.lookupNamespaceURI('p') === 'urn:x' && text.lookupPrefix('urn:q') === 'q'
                && div.lookupNamespaceURI('xml') === 'http://www.w3.org/XML/1998/namespace'
                && div.lookupNamespaceURI('xmlns') === XMLNS
                && div.lookupNamespaceURI('') === div.lookupNamespaceURI(null)
                && div.lookupPrefix(HTML) === null && div.lookupPrefix(null) === null && div.lookupPrefix('') === null
                && document.lookupNamespaceURI(null) === HTML && document.isDefaultNamespace(HTML)
                && frag.lookupNamespaceURI(null) === null && frag.lookupPrefix('urn:x') === null
                && (document.doctype === null || document.doctype.lookupNamespaceURI(null) === null)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }

    func testAttrAsksItsElement() {
        let page = PageHarness()
        let r = page.check("""
            const el = document.createElementNS('urn:x', 'p:item'); document.body.appendChild(el);
            el.setAttribute('a', '1');
            const attr = el.getAttributeNode('a');
            const lone = document.createAttribute('b');
            attr.lookupNamespaceURI('p') === 'urn:x' && attr.lookupPrefix('urn:x') === 'p'
                && lone.lookupNamespaceURI('p') === null && lone.isDefaultNamespace(null)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
