// XMLSerializerTests — XML-SERIALIZER (DOM/Impl/XMLSerializer.swift): XML serialization of HTML, SVG and XML trees
// with namespace declarations, `<br />` / `<c/>`, escaping and doctypes. Expected values are WKWebView's.

import XCTest
@testable import Just

final class XMLSerializerTests: XCTestCase {
    func testSerializeToString() {
        let page = PageHarness()
        let r = page.check(#"""
            const s = new XMLSerializer(), d = document.createElement('div');
            const b = d.appendChild(document.createElement('b')); b.setAttribute('class', 'x');
            b.appendChild(document.createTextNode('a&')); b.appendChild(document.createElement('br'));
            d.appendChild(document.createComment('c'));
            const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
            svg.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'rect')).setAttribute('x', '1');
            const x = new DOMParser().parseFromString('<r xmlns="urn:a"><c a="1"/><p:d xmlns:p="urn:p">t</p:d></r>', 'application/xml');
            let bad; try { s.serializeToString({}); bad = 'no throw'; } catch (e) { bad = e.message; }
            const got = [s.serializeToString(d), s.serializeToString(document.createTextNode('a<b>&')), s.serializeToString(x),
                s.serializeToString(svg), s.serializeToString(document.implementation.createDocumentType('html', '', '')),
                bad, String(s)];
            const want = ['<div xmlns="http://www.w3.org/1999/xhtml"><b class="x">a&amp;<br /></b><!--c--></div>',
                'a&lt;b&gt;&amp;', '<r xmlns="urn:a"><c a="1"/><p:d xmlns:p="urn:p">t</p:d></r>',
                '<svg xmlns="http://www.w3.org/2000/svg"><rect x="1"/></svg>', '<!DOCTYPE html>', "Argument 1 ('node') to XMLSerializer.serializeToString must be an instance of Node",
                '[object XMLSerializer]'];
            JSON.stringify(got) === JSON.stringify(want) || JSON.stringify(got)
            """#)
        XCTAssertTrue(r.ok, r.detail)
    }
}
