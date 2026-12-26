// SVG element interfaces (Tools/just-idl/Overlay/dom-svg.idl): the per-tag wrapper interface (WebKit's
// SVGElementTypeHelpers: `svg` -> SVGSVGElement, `path` -> SVGPathElement, ...; unknown tags stay SVGElement) and
// SVGElement.className as an SVGAnimatedString over the `class` attribute (no SMIL: animVal = baseVal).
// `JUST_SVG_INTERFACES_LEGACY=1` = every SVG element an SVGElement (SVGScriptElement aside) and `className` the
// `class` string, as before.

import Foundation

nonisolated let justSVGInterfacesLegacy = ProcessInfo.processInfo.environment["JUST_SVG_INTERFACES_LEGACY"] == "1"

nonisolated let justSVGNamespace = "http://www.w3.org/2000/svg"

nonisolated let justSVGTagInterfaces: [String: StaticString] = [
    "svg": "SVGSVGElement", "g": "SVGGElement", "defs": "SVGDefsElement", "use": "SVGUseElement",
    "image": "SVGImageElement", "switch": "SVGSwitchElement", "foreignObject": "SVGForeignObjectElement",
    "a": "SVGAElement", "path": "SVGPathElement", "rect": "SVGRectElement", "circle": "SVGCircleElement",
    "ellipse": "SVGEllipseElement", "line": "SVGLineElement", "polyline": "SVGPolylineElement",
    "polygon": "SVGPolygonElement", "text": "SVGTextElement", "tspan": "SVGTSpanElement",
    "textPath": "SVGTextPathElement", "symbol": "SVGSymbolElement", "title": "SVGTitleElement",
    "desc": "SVGDescElement", "metadata": "SVGMetadataElement", "style": "SVGStyleElement",
    "clipPath": "SVGClipPathElement", "mask": "SVGMaskElement", "pattern": "SVGPatternElement",
    "marker": "SVGMarkerElement", "stop": "SVGStopElement", "linearGradient": "SVGLinearGradientElement",
    "radialGradient": "SVGRadialGradientElement", "filter": "SVGFilterElement", "view": "SVGViewElement",
]

nonisolated final class JustSVGAnimatedString: JustWrapperImpl {
    let node: JustHostNode
    init(_ node: JustHostNode) { self.node = node }
}

nonisolated func justImpl_SVGElement_get_className(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    if justSVGInterfacesLegacy { return justNewString(h, justDOMAttr(justDOMN(o), "class") ?? "") }
    return justImplNewWrapper(h, "SVGAnimatedString", JustSVGAnimatedString(justDOMN(o)))
}

nonisolated func justImpl_SVGAnimatedString_get_baseVal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMAttr(justImplOf(o, JustSVGAnimatedString.self).node, "class") ?? "")
}
nonisolated func justImpl_SVGAnimatedString_set_baseVal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justDOMSetAttrQName(h, justImplOf(o, JustSVGAnimatedString.self).node, "class", justDOMStr(h, v))
}
nonisolated func justImpl_SVGAnimatedString_get_animVal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_SVGAnimatedString_get_baseVal(h, o)
}

/// The nearest ancestor `svg` element (SVG 2 ownerSVGElement); nil for the outermost one.
nonisolated private func justSVGOwner(_ n: JustHostNode) -> JustHostNode? {
    var p = n.justParent
    while let cur = p, cur.justKind == .element {
        if cur.justNamespaceURI == justSVGNamespace && cur.justLocalName == "svg" { return cur }
        p = cur.justParent
    }
    return nil
}
nonisolated func justImpl_SVGElement_get_ownerSVGElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justSVGOwner(justDOMN(o)))
}
/// The nearest ancestor that establishes a viewport (`svg` or `symbol`-instanced; here `svg`).
nonisolated func justImpl_SVGElement_get_viewportElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justSVGOwner(justDOMN(o)))
}
