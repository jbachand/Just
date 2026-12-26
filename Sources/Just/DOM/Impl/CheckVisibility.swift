// Element.checkVisibility(options) (CSSOM View §6, dom-check-visibility.idl) over the realm's style reader
// (DOM/InnerText.swift `JustDOMStyleReader`: the host's computed values, else inline / UA declarations).
//   1. no box: not connected (composed), `display: none` on it or a flat-tree ancestor, `display: contents` on it,
//      or hidden by a closed <details> -> false;
//   2. a flat-tree ancestor with `content-visibility: hidden` -> false;
//   3. checkOpacity / opacityProperty: computed opacity 0 on it or an ancestor -> false;
//   4. checkVisibilityCSS / visibilityProperty: its computed visibility is not `visible` -> false.
// `contentVisibilityAuto` is accepted (no skipped-content state here). Before this the member did not exist:
// `JUST_CHECK_VISIBILITY_LEGACY=1` removes it from Element.prototype (DOM/Console.swift install).

import Foundation

nonisolated let justCheckVisibilityLegacy = ProcessInfo.processInfo.environment["JUST_CHECK_VISIBILITY_LEGACY"] == "1"

/// The flat-tree parent: a shadow root's host, else the parent element (nil at the document).
nonisolated private func justFlatParent(_ n: JustHostNode) -> JustHostNode? {
    guard let p = n.justParent else { return nil }
    if p.justKind == .documentFragment, let host = p.justShadowHost { return host }
    return p.justKind == .element ? p : nil
}

nonisolated func justDOMCheckVisibility(_ node: JustHostNode, _ style: JustDOMStyleReader,
                                        opacity: Bool, visibility: Bool) -> Bool {
    guard node.justKind == .element, justDOMRoot(node, composed: true).justKind == .document else { return false }
    if style.display(node) == "contents" { return false }
    var cur: JustHostNode? = node
    while let n = cur {
        if style.display(n) == "none" || justDOMIsHiddenByClosedDetails(n) { return false }
        if n !== node, style.value(n, "content-visibility") == "hidden" { return false }
        if opacity, let o = style.value(n, "opacity"), let d = Double(o), d == 0 { return false }
        cur = justFlatParent(n)
    }
    if visibility, let v = style.inherited(node, "visibility"), v != "visible" { return false }
    return true
}

nonisolated func justImpl_Element_checkVisibility(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                  _ options: JustIDLDict_CheckVisibilityOptions) -> Bool {
    justDOMCheckVisibility(justDOMN(o), justDOMStyle(h),
                           opacity: options.checkOpacity || options.opacityProperty,
                           visibility: options.checkVisibilityCSS || options.visibilityProperty)
}
