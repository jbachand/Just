// SVGMoreElementsTests — SVG-MORE-ELEMENTS (DOM/Impl/SVGMoreElements.swift): filter primitive, transfer function,
// light source, animation and <mpath> elements wrap as WebKit's interfaces. Expected values are WKWebView's.

import XCTest
@testable import Just

final class SVGMoreElementsTests: XCTestCase {
    func testInterfacesByTag() {
        let page = PageHarness()
        let r = page.check("""
            const NS = 'http://www.w3.org/2000/svg';
            const pairs = {feBlend: 'SVGFEBlendElement', feGaussianBlur: 'SVGFEGaussianBlurElement', feTile: 'SVGFETileElement',
                feFuncA: 'SVGFEFuncAElement', fePointLight: 'SVGFEPointLightElement', animate: 'SVGAnimateElement',
                set: 'SVGSetElement', mpath: 'SVGMPathElement', animateTransform: 'SVGAnimateTransformElement'};
            const bad = Object.keys(pairs).filter(t => {
                const e = document.createElementNS(NS, t), I = globalThis[pairs[t]];
                return !(typeof I === 'function' && e instanceof I && String(e) === '[object ' + pairs[t] + ']');
            });
            const g = document.createElementNS(NS, 'g'), a = g.appendChild(document.createElementNS(NS, 'animate'));
            const chain = [Object.getPrototypeOf(SVGFEFuncAElement.prototype) === SVGComponentTransferFunctionElement.prototype,
                Object.getPrototypeOf(SVGAnimateElement.prototype) === SVGAnimationElement.prototype,
                Object.getPrototypeOf(SVGFEBlendElement.prototype) === SVGElement.prototype,
                SVGComponentTransferFunctionElement.SVG_FECOMPONENTTRANSFER_TYPE_GAMMA, a.targetElement === g];
            bad.length === 0 && chain.join() === 'true,true,true,5,true' || bad.join() + '|' + chain.join()
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
