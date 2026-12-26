// SVGElementInterfaceTests — per-tag SVG interfaces and SVGElement.className (DOM/Impl/SVGElements.swift,
// Tools/just-idl/Overlay/dom-svg.idl): constructor, brand chain and toString tag by local name; className an
// SVGAnimatedString over the `class` attribute; ownerSVGElement.

import XCTest
@testable import Just

final class SVGElementInterfaceTests: XCTestCase {
    private func check(_ page: PageHarness, _ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = page.check(source)
        XCTAssertTrue(result.ok, result.detail, file: file, line: line)
    }

    func testPerTagInterfaces() {
        let page = PageHarness()
        check(page, """
            const ns = 'http://www.w3.org/2000/svg';
            const svg = document.createElementNS(ns, 'svg'), path = document.createElementNS(ns, 'path');
            const g = document.createElementNS(ns, 'g'), text = document.createElementNS(ns, 'text');
            const grad = document.createElementNS(ns, 'linearGradient'), odd = document.createElementNS(ns, 'blink');
            svg.constructor === SVGSVGElement && path.constructor === SVGPathElement && g.constructor === SVGGElement
                && path instanceof SVGGeometryElement && path instanceof SVGGraphicsElement && path instanceof SVGElement
                && svg instanceof SVGGraphicsElement && !(svg instanceof SVGGeometryElement)
                && text instanceof SVGTextPositioningElement && text instanceof SVGTextContentElement
                && grad instanceof SVGGradientElement && grad.constructor === SVGLinearGradientElement
                && odd.constructor === SVGElement
                && Object.prototype.toString.call(path) === '[object SVGPathElement]'
                && Object.getPrototypeOf(SVGPathElement.prototype) === SVGGeometryElement.prototype
                && document.createElementNS(ns, 'script') instanceof SVGScriptElement
            """)
    }

    func testClassNameIsAnimatedString() {
        let page = PageHarness()
        check(page, """
            const ns = 'http://www.w3.org/2000/svg';
            const svg = document.createElementNS(ns, 'svg'), rect = document.createElementNS(ns, 'rect');
            svg.appendChild(rect);
            rect.setAttribute('class', 'a b');
            const cn = rect.className;
            let ok = cn instanceof SVGAnimatedString && cn === rect.className && cn.baseVal === 'a b' && cn.animVal === 'a b';
            cn.baseVal = 'c';
            ok &&= rect.getAttribute('class') === 'c' && rect.classList.contains('c') && typeof rect.className !== 'string';
            ok &&= document.createElement('div').className === '' && rect.ownerSVGElement === svg && svg.ownerSVGElement === null;
            ok && rect.viewportElement === svg
            """)
    }
}
