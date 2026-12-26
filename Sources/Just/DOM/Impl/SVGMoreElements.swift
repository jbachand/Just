// DOM/Impl/SVGMoreElements.swift — SVG-MORE-ELEMENTS (Overlay/dom-svg-more.idl): the interfaces of SVG filter primitives,
// transfer functions, light sources, animation elements and <mpath>, by local name (consulted by
// `justHTMLElementInterfaceFor` after `justSVGTagInterfaces`). SVGAnimationElement.targetElement is the href target or
// the parent element; begin / end are no-ops (Just runs no SMIL). `JUST_SVG_MORE_ELEMENTS_LEGACY=1` = SVGElement.

import Foundation

nonisolated let justSVGMoreElementsLegacy = ProcessInfo.processInfo.environment["JUST_SVG_MORE_ELEMENTS_LEGACY"] == "1"

nonisolated let justSVGMoreTagInterfaces: [String: StaticString] = [
    "feBlend": "SVGFEBlendElement", "feColorMatrix": "SVGFEColorMatrixElement", "feComponentTransfer": "SVGFEComponentTransferElement",
    "feComposite": "SVGFECompositeElement", "feConvolveMatrix": "SVGFEConvolveMatrixElement", "feDiffuseLighting": "SVGFEDiffuseLightingElement",
    "feDisplacementMap": "SVGFEDisplacementMapElement", "feDistantLight": "SVGFEDistantLightElement", "feDropShadow": "SVGFEDropShadowElement",
    "feFlood": "SVGFEFloodElement", "feGaussianBlur": "SVGFEGaussianBlurElement", "feImage": "SVGFEImageElement",
    "feMerge": "SVGFEMergeElement", "feMergeNode": "SVGFEMergeNodeElement", "feMorphology": "SVGFEMorphologyElement",
    "feOffset": "SVGFEOffsetElement", "fePointLight": "SVGFEPointLightElement", "feSpecularLighting": "SVGFESpecularLightingElement",
    "feSpotLight": "SVGFESpotLightElement", "feTile": "SVGFETileElement", "feTurbulence": "SVGFETurbulenceElement",
    "feFuncA": "SVGFEFuncAElement", "feFuncB": "SVGFEFuncBElement", "feFuncG": "SVGFEFuncGElement",
    "feFuncR": "SVGFEFuncRElement", "animate": "SVGAnimateElement", "set": "SVGSetElement",
    "animateMotion": "SVGAnimateMotionElement", "animateTransform": "SVGAnimateTransformElement", "mpath": "SVGMPathElement",
]

nonisolated let justSVGMoreInterfaceNames: [String] = [
    "SVGAnimateElement", "SVGAnimateMotionElement", "SVGAnimateTransformElement", "SVGAnimationElement",
    "SVGComponentTransferFunctionElement", "SVGFEBlendElement", "SVGFEColorMatrixElement", "SVGFEComponentTransferElement",
    "SVGFECompositeElement", "SVGFEConvolveMatrixElement", "SVGFEDiffuseLightingElement", "SVGFEDisplacementMapElement",
    "SVGFEDistantLightElement", "SVGFEDropShadowElement", "SVGFEFloodElement", "SVGFEFuncAElement",
    "SVGFEFuncBElement", "SVGFEFuncGElement", "SVGFEFuncRElement", "SVGFEGaussianBlurElement",
    "SVGFEImageElement", "SVGFEMergeElement", "SVGFEMergeNodeElement", "SVGFEMorphologyElement",
    "SVGFEOffsetElement", "SVGFEPointLightElement", "SVGFESpecularLightingElement", "SVGFESpotLightElement",
    "SVGFETileElement", "SVGFETurbulenceElement", "SVGMPathElement", "SVGSetElement",
]

nonisolated func justImpl_SVGAnimationElement_get_targetElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let el = justDOMN(o)
    let href = justDOMAttrByNS(el, nil, "href")?.value ?? justDOMAttrByNS(el, "http://www.w3.org/1999/xlink", "href")?.value
    if let href, href.hasPrefix("#") {
        guard let doc = el.justOwnerDocument, let t = justDOMGetElementById(doc, String(href.dropFirst())) else { return .null }
        return justDOMWrap(h, t)
    }
    guard let p = el.justParent, p.justKind == .element, p.justNamespaceURI == "http://www.w3.org/2000/svg" else { return .null }
    return justDOMWrap(h, p)
}
nonisolated func justImpl_SVGAnimationElement_beginElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_SVGAnimationElement_beginElementAt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ offset: Float) {}
nonisolated func justImpl_SVGAnimationElement_endElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_SVGAnimationElement_endElementAt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ offset: Float) {}
