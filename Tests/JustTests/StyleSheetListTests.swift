// StyleSheetListTests — STYLE-SHEET-LIST (DOM/Impl/StyleSheetList.swift): document.styleSheets is a live
// StyleSheetList of the <style> sheets in tree order, the same object each time, and its items are the elements'
// sheet objects. Expected values are WKWebView's.

import XCTest
@testable import Just

final class StyleSheetListTests: XCTestCase {
    func testDocumentStyleSheets() {
        let page = PageHarness()
        let r = page.check("""
            const l = document.styleSheets, n0 = l.length;
            const s1 = document.createElement('style'); s1.textContent = 'a{}'; document.head.appendChild(s1);
            const s2 = document.createElement('style'); s2.textContent = 'b{}'; document.body.appendChild(s2);
            let ctor; try { new StyleSheetList(); ctor = 'no throw'; } catch (e) { ctor = e.message; }
            const got = [String(l), l === document.styleSheets, n0, l.length, l[0] === s1.sheet, l.item(1) === s2.sheet,
                l.item(2), l[2], ctor, Object.getPrototypeOf(StyleSheetList.prototype) === Object.prototype];
            s1.remove(); got.push(l.length, l[0] === s2.sheet);
            JSON.stringify(got) === JSON.stringify(['[object StyleSheetList]', true, 0, 2, true, true, null, undefined,
                'Illegal constructor', true, 1, true]) || JSON.stringify(got)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
