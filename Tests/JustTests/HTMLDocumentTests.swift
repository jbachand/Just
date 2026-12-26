// HTMLDocumentTests — HTML-DOCUMENT (DOM/Impl/CoreWrap.swift, Overlay/dom-document.idl): HTML documents wrap as
// HTMLDocument, XML documents as XMLDocument. Expected values are WKWebView's.

import XCTest
@testable import Just

final class HTMLDocumentTests: XCTestCase {
    func testHTMLDocumentInterface() {
        let page = PageHarness()
        let r = page.check("""
            const x = new DOMParser().parseFromString('<r/>', 'application/xml');
            const hd = document.implementation.createHTMLDocument('t');
            JSON.stringify([typeof HTMLDocument, String(document), document instanceof HTMLDocument,
                Object.getPrototypeOf(HTMLDocument.prototype) === Document.prototype, HTMLDocument.length,
                String(x), x instanceof HTMLDocument, String(hd), hd.constructor === HTMLDocument])
            === '["function","[object HTMLDocument]",true,true,0,"[object XMLDocument]",false,"[object HTMLDocument]",true]'
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
