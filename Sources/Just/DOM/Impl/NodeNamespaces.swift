// Node.lookupPrefix / lookupNamespaceURI / isDefaultNamespace (DOM §4.4, Tools/just-idl/Overlay/node-namespaces.idl):
// "locate a namespace" and "locate a namespace prefix" over the element's namespace, prefix and xmlns attributes,
// walking up parent elements; a document asks its document element, an Attr its owner element, a doctype or a
// fragment answers null. Before this the members did not exist: `JUST_NODE_NAMESPACES_LEGACY=1` removes them from
// Node.prototype (DOM/Console.swift install).

import Foundation

nonisolated let justNodeNamespacesLegacy = ProcessInfo.processInfo.environment["JUST_NODE_NAMESPACES_LEGACY"] == "1"

nonisolated private let justXMLNamespaceURI = "http://www.w3.org/XML/1998/namespace"
nonisolated private let justXMLNSNamespaceURI = "http://www.w3.org/2000/xmlns/"

nonisolated private func justNSParentElement(_ n: JustHostNode) -> JustHostNode? {
    guard let p = n.justParent, p.justKind == .element else { return nil }
    return p
}

/// The element a non-element node asks (DOM "locate a namespace" / "locate a namespace prefix" dispatch); nil = null.
nonisolated private func justNSContextElement(_ n: JustHostNode) -> JustHostNode? {
    switch n.justKind {
    case .element: return n
    case .document: return justDOMDocumentElement(n)
    case .documentType, .documentFragment: return nil
    case .attribute:
        let a = justAttrNode(n)
        _ = a.current()
        return a.element
    default: return justNSParentElement(n)
    }
}

/// DOM "locate a namespace" for `prefix` (nil = the default namespace).
nonisolated func justDOMLocateNamespace(_ node: JustHostNode, _ prefix: String?) -> String? {
    guard var el = justNSContextElement(node) else { return nil }
    while true {
        if prefix == "xml" { return justXMLNamespaceURI }
        if prefix == "xmlns" { return justXMLNSNamespaceURI }
        if let ns = el.justNamespaceURI, el.justPrefix == prefix { return ns }
        for a in el.justAttributes where a.namespaceURI == justXMLNSNamespaceURI {
            if (prefix != nil && a.prefix == "xmlns" && a.localName == prefix) || (prefix == nil && a.prefix == nil && a.localName == "xmlns") {
                return a.value.isEmpty ? nil : a.value
            }
        }
        guard let p = justNSParentElement(el) else { return nil }
        el = p
    }
}

/// DOM "locate a namespace prefix" for `namespace` from `node`'s context element.
nonisolated func justDOMLocatePrefix(_ node: JustHostNode, _ namespace: String) -> String? {
    guard var el = justNSContextElement(node) else { return nil }
    while true {
        if el.justNamespaceURI == namespace, let p = el.justPrefix { return p }
        for a in el.justAttributes where a.prefix == "xmlns" && a.value == namespace { return a.localName }
        guard let p = justNSParentElement(el) else { return nil }
        el = p
    }
}

@inline(__always) nonisolated private func justNSArg(_ h: JustHeapPtr, _ v: JustValue) -> String? {
    if v.isNull || v.isUndefined { return nil }
    let s = justDOMStr(h, v)
    return s.isEmpty ? nil : s
}

nonisolated func justImpl_Node_lookupPrefix(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    guard let ns = justNSArg(h, p1), let prefix = justDOMLocatePrefix(justDOMN(p0), ns) else { return .null }
    return justNewString(h, prefix)
}
nonisolated func justImpl_Node_lookupNamespaceURI(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    guard let ns = justDOMLocateNamespace(justDOMN(p0), justNSArg(h, p1)) else { return .null }
    return justNewString(h, ns)
}
nonisolated func justImpl_Node_isDefaultNamespace(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> Bool {
    justDOMLocateNamespace(justDOMN(p0), nil) == justNSArg(h, p1)
}
