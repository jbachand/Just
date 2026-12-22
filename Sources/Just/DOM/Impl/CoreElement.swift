// DOM/Impl/CoreElement.swift — DOM-19: impls of Element (attributes, selectors, adjacent insertion, HTML, geometry)
// over `JustHostNode`. Selectors and HTML go through the host (CoreHost.swift).

import Foundation

// MARK: - Attributes

/// HTML elements in an HTML document match attribute names ASCII-lowercased (DOM "get an attribute by name").
nonisolated func justDOMAttrQName(_ el: JustHostNode, _ q: String) -> String {
    if justDOMIsHTML(el), let d = el.justOwnerDocument, justDOMIsHTMLDocument(d) { return q.lowercased() }
    return q
}

nonisolated func justDOMAttrByQName(_ el: JustHostNode, _ q: String) -> JustHostAttribute? {
    let name = justDOMAttrQName(el, q)
    return el.justAttributes.first { $0.name == name }
}

nonisolated func justDOMAttrByNS(_ el: JustHostNode, _ ns: String?, _ local: String) -> JustHostAttribute? {
    let n = (ns?.isEmpty ?? true) ? nil : ns
    return el.justAttribute(namespaceURI: n, localName: local)
}

nonisolated func justDOMSetAttr(_ h: JustHeapPtr, _ el: JustHostNode, _ a: JustHostAttribute) {
    let oldValue = justHostMutationsIfAny(h) != nil || justCustomElementsDefined(h)
        ? justDOMAttrByNS(el, a.namespaceURI, a.localName)?.value : nil
    let wasOpen = justDOMOpenStateBefore(el, localName: a.localName, namespaceURI: a.namespaceURI)   // DOM-08
    let srcAdded = justScriptAttrWillSet(h, el, a)
    el.justSetAttribute(a)
    justDOMAttributeNodeChanged(h, el, a, removed: false)
    justDOMEventAttributeChanged(h, el, attribute: a, source: a.value)
    justDOMMutated(h, .attributes, el, attribute: a, oldValue: oldValue)
    justDOMOpenStateAfter(h, el, wasOpen: wasOpen)
    if srcAdded { justScriptSrcAdded(h, el) }
    justMediaContentAttributeSet(h, el, a)
    justCanvasAttributeChanged(h, el, a)
    justImageSourceDidChange(h, el, a)
    justCustomAttributeChanged(h, el, a, oldValue: oldValue, removed: false)
}

nonisolated func justDOMRemoveAttr(_ h: JustHeapPtr, _ el: JustHostNode, _ a: JustHostAttribute) {
    let wasOpen = justDOMOpenStateBefore(el, localName: a.localName, namespaceURI: a.namespaceURI)   // DOM-08
    el.justRemoveAttribute(namespaceURI: a.namespaceURI, localName: a.localName)
    justDOMAttributeNodeChanged(h, el, a, removed: true)
    justDOMEventAttributeChanged(h, el, attribute: a, source: nil)
    justDOMMutated(h, .attributes, el, attribute: a, oldValue: a.value)
    justDOMOpenStateAfter(h, el, wasOpen: wasOpen)
    justCanvasAttributeChanged(h, el, a)
    justImageSourceDidChange(h, el, a)
    justCustomAttributeChanged(h, el, a, oldValue: a.value, removed: true)
}

/// setAttribute(qualifiedName, value) by the spec: an existing attribute keeps its namespace / prefix.
nonisolated func justDOMSetAttrQName(_ h: JustHeapPtr, _ el: JustHostNode, _ q: String, _ value: String) {
    if var a = justDOMAttrByQName(el, q) { a.value = value; justDOMSetAttr(h, el, a); return }
    justDOMSetAttr(h, el, JustHostAttribute(justDOMAttrQName(el, q), value))
}

nonisolated func justImpl_Element_hasAttributes(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    !justDOMN(p0).justAttributes.isEmpty
}
nonisolated func justImpl_Element_getAttributeNames(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let names = justDOMN(p0).justAttributes.map { justNewString(h, $0.name) }
    return names.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
}
nonisolated func justImpl_Element_getAttribute(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    guard let a = justDOMAttrByQName(justDOMN(p0), justDOMStr(h, p1)) else { return .null }
    return justNewString(h, a.value)
}
nonisolated func justImpl_Element_getAttributeNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    let ns: String? = p1.isNull || p1.isUndefined ? nil : justDOMStr(h, p1)
    guard let a = justDOMAttrByNS(justDOMN(p0), ns, justDOMStr(h, p2)) else { return .null }
    return justNewString(h, a.value)
}
nonisolated func justImpl_Element_setAttribute(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) {
    let q = justDOMStr(h, p1)
    guard justDOMValidName(q) else { justThrowDOMException(h, "InvalidCharacterError", justDOMTextInvalidChar); return }
    justDOMSetAttrQName(h, justDOMN(p0), q, justDOMStr(h, p2))
}
nonisolated func justImpl_Element_setAttributeNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue, _ p3: JustValue) {
    let ns: String? = p1.isNull || p1.isUndefined ? nil : justDOMStr(h, p1)
    guard let (n, prefix, local) = justDOMValidateAndExtract(h, ns, justDOMStr(h, p2), method: "setAttributeNS", iface: "Element") else { return }
    justDOMSetAttr(h, justDOMN(p0), JustHostAttribute(namespaceURI: n, prefix: prefix, localName: local, value: justDOMStr(h, p3)))
}
nonisolated func justImpl_Element_removeAttribute(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let el = justDOMN(p0)
    if let a = justDOMAttrByQName(el, justDOMStr(h, p1)) { justDOMRemoveAttr(h, el, a) }
}
nonisolated func justImpl_Element_removeAttributeNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) {
    let el = justDOMN(p0)
    let ns: String? = p1.isNull || p1.isUndefined ? nil : justDOMStr(h, p1)
    if let a = justDOMAttrByNS(el, ns, justDOMStr(h, p2)) { justDOMRemoveAttr(h, el, a) }
}
nonisolated func justImpl_Element_toggleAttribute(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: Bool?) -> Bool {
    let el = justDOMN(p0)
    let q = justDOMStr(h, p1)
    guard justDOMValidName(q) else { justThrowDOMException(h, "InvalidCharacterError", justDOMTextInvalidChar); return false }
    if let a = justDOMAttrByQName(el, q) {
        if p2 == true { return true }
        justDOMRemoveAttr(h, el, a); return false
    }
    if p2 == false { return false }
    justDOMSetAttr(h, el, JustHostAttribute(justDOMAttrQName(el, q), ""))
    return true
}
nonisolated func justImpl_Element_hasAttribute(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> Bool {
    justDOMAttrByQName(justDOMN(p0), justDOMStr(h, p1)) != nil
}
nonisolated func justImpl_Element_hasAttributeNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> Bool {
    let ns: String? = p1.isNull || p1.isUndefined ? nil : justDOMStr(h, p1)
    return justDOMAttrByNS(justDOMN(p0), ns, justDOMStr(h, p2)) != nil
}

// MARK: - Selectors

nonisolated func justImpl_Element_closest(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    let s = justDOMStr(h, p1)
    var cur: JustHostNode? = justDOMN(p0)
    while let c = cur, c.justKind == .element {
        guard let m = justDOMMatches(h, c, s) else { return .exception }
        if m { return justDOMWrap(h, c) }
        cur = c.justParent
    }
    return .null
}
nonisolated func justImpl_Element_matches(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> Bool {
    justDOMMatches(h, justDOMN(p0), justDOMStr(h, p1)) ?? false
}
nonisolated func justImpl_Element_webkitMatchesSelector(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> Bool {
    justDOMMatches(h, justDOMN(p0), justDOMStr(h, p1)) ?? false
}
nonisolated func justImpl_Element_getElementsByTagName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(p0), kind: .tagName(justDOMStr(h, p1))), list: false)
}
nonisolated func justImpl_Element_getElementsByClassName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(p0), kind: .className(justDOMSplitSpaces(justDOMStr(h, p1)))), list: false)
}
nonisolated func justImpl_Element_querySelector(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMQuerySelector(h, justDOMN(p0), justDOMStr(h, p1))
}
nonisolated func justImpl_Element_querySelectorAll(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMQuerySelectorAll(h, justDOMN(p0), justDOMStr(h, p1))
}

// MARK: - Adjacent insertion

/// DOM "insert adjacent": nil = nothing inserted (no parent for before/after); .some(false) = threw.
nonisolated func justDOMInsertAdjacent(_ h: JustHeapPtr, _ el: JustHostNode, _ whereText: String, _ node: JustHostNode, method: String) -> Bool? {
    switch whereText.lowercased() {
    case "beforebegin":
        guard let p = el.justParent else { return nil }
        let r = justDOMPreInsert(h, method, node, p, el); if r.isException { return false }; justFree(h, r)
    case "afterbegin":
        let r = justDOMPreInsert(h, method, node, el, el.justFirstChild); if r.isException { return false }; justFree(h, r)
    case "beforeend":
        let r = justDOMPreInsert(h, method, node, el, nil); if r.isException { return false }; justFree(h, r)
    case "afterend":
        guard let p = el.justParent else { return nil }
        let r = justDOMPreInsert(h, method, node, p, el.justNextSibling); if r.isException { return false }; justFree(h, r)
    default:
        justThrowDOMException(h, "SyntaxError", justDOMTextBadSelector); return false
    }
    return true
}
nonisolated func justImpl_Element_insertAdjacentElement(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: UnsafeMutablePointer<JustObject>) -> JustValue {
    let node = justDOMN(p2)
    switch justDOMInsertAdjacent(h, justDOMN(p0), justDOMStr(h, p1), node, method: "insertAdjacentElement") {
    case .none: return .null
    case .some(false): return .exception
    case .some(true): return justDOMWrap(h, node)
    }
}
nonisolated func justImpl_Element_insertAdjacentText(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) {
    let el = justDOMN(p0)
    guard let d = justDOMDocumentOf(el), let t = d.justCreateText(justDOMStr(h, p2)) else {
        justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported); return
    }
    _ = justDOMInsertAdjacent(h, el, justDOMStr(h, p1), t, method: "insertAdjacentText")
}
nonisolated func justImpl_Element_insertAdjacentHTML(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) {
    let el = justDOMN(p0)
    let pos = justDOMStr(h, p1).lowercased()
    let context: JustHostNode
    switch pos {
    case "beforebegin", "afterend":
        guard let p = el.justParent, p.justKind == .element else {
            if el.justParent == nil { justThrowDOMException(h, "NoModificationAllowedError", "The object can not be modified."); return }
            context = el; break
        }
        context = p
    case "afterbegin", "beforeend": context = el
    default: justThrowDOMException(h, "SyntaxError", justDOMTextBadSelector); return
    }
    guard let nodes = justDOMParseFragment(h, justDOMStr(h, p2), context: context), let d = justDOMDocumentOf(el) else { return }
    if nodes.isEmpty { return }
    guard let frag = d.justCreateFragment() else { justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported); return }
    for n in nodes { frag.justInsertChild(n, before: nil) }
    _ = justDOMInsertAdjacent(h, el, pos, frag, method: "insertAdjacentHTML")
}

// MARK: - HTML

nonisolated func justImpl_Element_get_innerHTML(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMInnerHTML(h, justDOMN(p0))
}
nonisolated func justImpl_Element_set_innerHTML(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    _ = justDOMSetInnerHTML(h, justDOMN(p0), justDOMStr(h, p1))
}
nonisolated func justImpl_Element_get_outerHTML(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMOuterHTML(h, justDOMN(p0))
}
nonisolated func justImpl_Element_set_outerHTML(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let el = justDOMN(p0)
    guard let parent = el.justParent else { return }
    if parent.justKind == .document {
        justThrowDOMException(h, "NoModificationAllowedError", "The object can not be modified."); return
    }
    let context = parent.justKind == .element ? parent : el
    guard let nodes = justDOMParseFragment(h, justDOMStr(h, p1), context: context), let d = justDOMDocumentOf(el) else { return }
    guard let frag = d.justCreateFragment() else { justThrowDOMException(h, "NotSupportedError", justDOMTextNotSupported); return }
    for n in nodes { frag.justInsertChild(n, before: nil) }
    justFree(h, justDOMReplace(h, el, with: frag, in: parent))
}

// MARK: - Geometry

nonisolated func justImpl_Element_getClientRects(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewDOMRectList(h, justDOMN(o).justClientRects())
}

nonisolated func justImpl_Element_getBoundingClientRect(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justDOMN(p0).justBoundingClientRect() ?? (0, 0, 0, 0)
    return justNewDOMRect(h, JustLayoutRect(x: r.x, y: r.y, width: r.width, height: r.height), mutable: true)
}

// MARK: - ParentNode / ChildNode / NonDocumentTypeChildNode

nonisolated func justImpl_Element_prepend(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 0) }
nonisolated func justImpl_Element_append(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 1) }
nonisolated func justImpl_Element_replaceChildren(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 2) }
nonisolated func justImpl_Element_before(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 0) }
nonisolated func justImpl_Element_after(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 1) }
nonisolated func justImpl_Element_replaceWith(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 2) }
nonisolated func justImpl_Element_remove(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) { justDOMRemove(h, justDOMN(p0)) }
nonisolated func justImpl_Element_get_children(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMChildrenCollection(h, p0) }
nonisolated func justImpl_Element_get_firstElementChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMFirstElementChild(justDOMN(p0))) }
nonisolated func justImpl_Element_get_lastElementChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMLastElementChild(justDOMN(p0))) }
nonisolated func justImpl_Element_get_childElementCount(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justDOMChildElementCount(justDOMN(p0)) }
nonisolated func justImpl_Element_get_previousElementSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMPreviousElementSibling(justDOMN(p0))) }
nonisolated func justImpl_Element_get_nextElementSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMNextElementSibling(justDOMN(p0))) }

// MARK: - Names and reflected attributes

nonisolated func justImpl_Element_get_namespaceURI(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let ns = justDOMN(p0).justNamespaceURI else { return .null }
    return justNewString(h, ns)
}
nonisolated func justImpl_Element_get_prefix(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let p = justDOMN(p0).justPrefix, !p.isEmpty else { return .null }
    return justNewString(h, p)
}
nonisolated func justImpl_Element_get_localName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMN(p0).justLocalName)
}
nonisolated func justImpl_Element_get_tagName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMNodeName(justDOMN(p0)))
}
nonisolated func justImpl_Element_get_id(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMAttr(justDOMN(p0), "id") ?? "")
}
nonisolated func justImpl_Element_set_id(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justDOMSetAttrQName(h, justDOMN(p0), "id", justDOMStr(h, p1))
}
nonisolated func justImpl_Element_get_className(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMAttr(justDOMN(p0), "class") ?? "")
}
nonisolated func justImpl_Element_set_className(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justDOMSetAttrQName(h, justDOMN(p0), "class", justDOMStr(h, p1))
}
