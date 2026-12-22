// DOM Attr nodes and live Element.attributes over the host attribute list.
// The page caches attribute nodes weakly. A live Attr retains its owner and preserves its value after removal.

nonisolated let justAttrTextInUse = "The attribute is in use by another element."

/// An Attr node. `element` set = attached.
nonisolated final class JustDOMAttrNode: JustHostNode {
    var element: JustHostNode?
    var document: JustHostNode?
    let ns: String?
    var prefixName: String?
    let local: String
    var lastValue: String

    init(element: JustHostNode?, document: JustHostNode?, ns: String?, prefix: String?, local: String, value: String) {
        self.element = element; self.document = document
        self.ns = ns; self.prefixName = prefix; self.local = local; self.lastValue = value
    }

    var qualifiedName: String { prefixName.map { $0 + ":" + local } ?? local }

    /// The live attribute (attached), nil after a detach (made here when the host removed it).
    func current() -> JustHostAttribute? {
        guard let el = element else { return nil }
        if let a = el.justAttributes.first(where: { $0.namespaceURI == ns && $0.localName == local }) {
            lastValue = a.value
            prefixName = a.prefix
            return a
        }
        detach()
        return nil
    }
    func detach() {
        guard let el = element else { return }
        document = el.justOwnerDocument ?? document
        element = nil
    }

    var justKind: JustHostNodeKind { .attribute }
    var justParent: JustHostNode? { nil }
    var justFirstChild: JustHostNode? { nil }
    var justLastChild: JustHostNode? { nil }
    var justPreviousSibling: JustHostNode? { nil }
    var justNextSibling: JustHostNode? { nil }
    var justOwnerDocument: JustHostNode? { element?.justOwnerDocument ?? document }
    func justInsertChild(_ child: JustHostNode, before ref: JustHostNode?) {}
    func justRemoveChild(_ child: JustHostNode) {}
    func justAdopt(into ownerDocument: JustHostNode) { document = ownerDocument }
    var justLocalName: String { local }
    var justNamespaceURI: String? { ns }
    var justPrefix: String? { prefixName }
    var justData: String {
        get { _ = current(); return lastValue }
        set { lastValue = newValue }        // writes go through justAttrSetValue (it reports the mutation)
    }
}

/// Weak slot of the Attr cache.
nonisolated struct JustWeakAttr { weak var node: JustDOMAttrNode? }

@inline(__always) nonisolated func justAttrNode(_ n: JustHostNode) -> JustDOMAttrNode {
    guard let a = n as? JustDOMAttrNode else { preconditionFailure("DOM-24: Attr wrapper without an Attr node") }
    return a
}

/// The Attr of `el`'s attribute `a` (made on first use).
nonisolated func justAttrFor(_ h: JustHeapPtr, _ el: JustHostNode, _ a: JustHostAttribute) -> JustDOMAttrNode {
    let page = justDOMPage(h)
    let key = ObjectIdentifier(el)
    var entries = page.attrNodes[key] ?? []
    entries.removeAll { $0.node == nil || $0.node?.element !== el }
    if let node = entries.compactMap(\.node).first(where: { $0.ns == a.namespaceURI && $0.local == a.localName }) {
        node.lastValue = a.value
        node.prefixName = a.prefix
        return node
    }
    let node = JustDOMAttrNode(element: el, document: el.justOwnerDocument, ns: a.namespaceURI,
                               prefix: a.prefix, local: a.localName, value: a.value)
    entries.append(JustWeakAttr(node: node))
    page.attrNodes[key] = entries
    return node
}

/// Updates a cached attribute before mutation callbacks can observe a removal or replacement.
nonisolated func justDOMAttributeNodeChanged(_ h: JustHeapPtr, _ el: JustHostNode, _ attribute: JustHostAttribute,
                                             removed: Bool) {
    let key = ObjectIdentifier(el)
    guard let page = justHostStateIfAny(h.pointee.realm)?.page, let entries = page.attrNodes[key] else { return }
    var retained: [JustWeakAttr] = []
    for entry in entries {
        guard let node = entry.node, node.element === el else { continue }
        if node.ns == attribute.namespaceURI && node.local == attribute.localName {
            node.lastValue = attribute.value
            node.prefixName = attribute.prefix
            if removed {
                node.detach()
                continue
            }
        }
        retained.append(entry)
    }
    page.attrNodes[key] = retained.isEmpty ? nil : retained
}

/// Attr.value / nodeValue / textContent setter.
nonisolated func justAttrSetValue(_ h: JustHeapPtr, _ n: JustHostNode, _ v: String) {
    let a = justAttrNode(n)
    if let el = a.element, var cur = a.current() {
        cur.value = v
        justDOMSetAttr(h, el, cur)
    }
    a.lastValue = v
}

/// "Clone a node" for an Attr: a detached copy.
nonisolated func justAttrClone(_ n: JustHostNode, into document: JustHostNode) -> JustHostNode {
    let a = justAttrNode(n)
    _ = a.current()
    return JustDOMAttrNode(element: nil, document: document, ns: a.ns, prefix: a.prefixName, local: a.local, value: a.lastValue)
}

/// DOM "set an attribute" (setAttributeNode / setNamedItem and their NS forms). Owned result (old Attr or null).
nonisolated func justAttrSetNode(_ h: JustHeapPtr, _ el: JustHostNode, _ attrObj: UnsafeMutablePointer<JustObject>) -> JustValue {
    let attr = justAttrNode(justDOMN(attrObj))
    _ = attr.current()
    if let owner = attr.element, owner !== el { return justThrowDOMException(h, "InUseAttributeError", justAttrTextInUse) }
    let old = justDOMAttrByNS(el, attr.ns, attr.local)
    if attr.element === el, old != nil { return justDupped(.obj(attrObj)) }
    var oldNode: JustDOMAttrNode? = nil
    if let o = old {
        oldNode = justAttrFor(h, el, o)
        oldNode?.detach()
    }
    attr.element = el
    attr.document = el.justOwnerDocument
    justImplOf(attrObj, JustDOMNodeBox.self).ownerDocument = attr.document
    justDOMPage(h).attrNodes[ObjectIdentifier(el), default: []].append(JustWeakAttr(node: attr))
    // The host replaces the attribute with the same (namespace, localName) in place, else appends.
    justDOMSetAttr(h, el, JustHostAttribute(namespaceURI: attr.ns, prefix: attr.prefixName, localName: attr.local, value: attr.lastValue))
    return justDOMWrapOrNull(h, oldNode)
}

/// Removes `attr`'s attribute from `el` (attr attached to el). Owned wrapper of attr.
nonisolated func justAttrRemoveNode(_ h: JustHeapPtr, _ attr: JustDOMAttrNode) -> JustValue {
    justAttrDetachFromOwner(h, attr)
    return justDOMWrap(h, attr)
}

nonisolated func justAttrDetachFromOwner(_ h: JustHeapPtr, _ attr: JustDOMAttrNode) {
    if let owner = attr.element, let attribute = attr.current() {
        attr.detach()
        justDOMRemoveAttr(h, owner, attribute)
    }
}

nonisolated func justAttrByQNameValue(_ h: JustHeapPtr, _ el: JustHostNode, _ q: JustValue) -> JustValue {
    guard let a = justDOMAttrByQName(el, justDOMStr(h, q)) else { return .null }
    return justDOMWrap(h, justAttrFor(h, el, a))
}
nonisolated func justAttrByNSValue(_ h: JustHeapPtr, _ el: JustHostNode, _ ns: JustValue, _ local: JustValue) -> JustValue {
    let n: String? = ns.isNull || ns.isUndefined ? nil : justDOMStr(h, ns)
    guard let a = justDOMAttrByNS(el, n, justDOMStr(h, local)) else { return .null }
    return justDOMWrap(h, justAttrFor(h, el, a))
}

// MARK: - Attr

nonisolated func justImpl_Attr_get_namespaceURI(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let ns = justAttrNode(justDOMN(p0)).ns else { return .null }
    return justNewString(h, ns)
}
nonisolated func justImpl_Attr_get_prefix(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let attr = justAttrNode(justDOMN(p0))
    _ = attr.current()
    return attr.prefixName.map { justNewString(h, $0) } ?? .null
}
nonisolated func justImpl_Attr_get_localName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justAttrNode(justDOMN(p0)).local)
}
nonisolated func justImpl_Attr_get_name(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMNodeName(justDOMN(p0)))
}
nonisolated func justImpl_Attr_get_value(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMN(p0).justData)
}
nonisolated func justImpl_Attr_set_value(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justAttrSetValue(h, justDOMN(p0), justDOMStr(h, p1))
}
nonisolated func justImpl_Attr_get_ownerElement(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let a = justAttrNode(justDOMN(p0))
    _ = a.current()
    return justDOMWrapOrNull(h, a.element)
}
nonisolated func justImpl_Attr_get_specified(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { true }

// MARK: - NamedNodeMap

nonisolated final class JustNamedNodeMap: JustWrapperImpl {
    let element: JustHostNode
    init(_ element: JustHostNode) { self.element = element }
}

@inline(__always) nonisolated private func justNamedNodeMapElement(_ object: UnsafeMutablePointer<JustObject>) -> JustHostNode {
    justImplOf(object, JustNamedNodeMap.self).element
}

/// The supported property names: qualified names in order, without duplicates, minus names with ASCII upper alphas
/// on an HTML element of an HTML document.
nonisolated func justAttrSupportedNames(_ el: JustHostNode) -> [String] {
    let htmlCase = justDOMIsHTML(el) && (el.justOwnerDocument.map(justDOMIsHTMLDocument) ?? true)
    var seen = Set<String>(), out: [String] = []
    for a in el.justAttributes {
        let n = a.name
        if htmlCase && n.utf8.contains(where: { $0 >= 0x41 && $0 <= 0x5A }) { continue }
        if seen.insert(n).inserted { out.append(n) }
    }
    return out
}

nonisolated func justImpl_NamedNodeMap_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(justNamedNodeMapElement(p0).justAttributes.count)
}
nonisolated func justImpl_NamedNodeMap_item(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    let el = justNamedNodeMapElement(p0), list = el.justAttributes
    guard Int(p1) < list.count else { return .null }
    return justDOMWrap(h, justAttrFor(h, el, list[Int(p1)]))
}
nonisolated func justImpl_NamedNodeMap_getNamedItem(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justAttrByQNameValue(h, justNamedNodeMapElement(p0), p1)
}
nonisolated func justImpl_NamedNodeMap_getNamedItemNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    justAttrByNSValue(h, justNamedNodeMapElement(p0), p1, p2)
}
nonisolated func justImpl_NamedNodeMap_setNamedItem(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    justAttrSetNode(h, justNamedNodeMapElement(p0), p1)
}
nonisolated func justImpl_NamedNodeMap_setNamedItemNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    justAttrSetNode(h, justNamedNodeMapElement(p0), p1)
}
nonisolated func justImpl_NamedNodeMap_removeNamedItem(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    let el = justNamedNodeMapElement(p0)
    guard let a = justDOMAttrByQName(el, justDOMStr(h, p1)) else { return justThrowDOMException(h, "NotFoundError", justDOMTextNotFound) }
    return justAttrRemoveNode(h, justAttrFor(h, el, a))
}
nonisolated func justImpl_NamedNodeMap_removeNamedItemNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    let el = justNamedNodeMapElement(p0)
    let ns: String? = p1.isNull || p1.isUndefined ? nil : justDOMStr(h, p1)
    guard let a = justDOMAttrByNS(el, ns, justDOMStr(h, p2)) else { return justThrowDOMException(h, "NotFoundError", justDOMTextNotFound) }
    return justAttrRemoveNode(h, justAttrFor(h, el, a))
}
nonisolated func justImpl_NamedNodeMap_indexedGet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    let el = justNamedNodeMapElement(p0), list = el.justAttributes
    guard Int(p1) < list.count else { return .uninitialized }
    return justDOMWrap(h, justAttrFor(h, el, list[Int(p1)]))
}
nonisolated func justImpl_NamedNodeMap_indexedLength(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(justNamedNodeMapElement(p0).justAttributes.count)
}
nonisolated func justImpl_NamedNodeMap_namedGet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustAtom) -> JustValue {
    let el = justNamedNodeMapElement(p0)
    let name = justAtomToSwiftString(h, p1)
    guard justAttrSupportedNames(el).contains(name), let a = el.justAttributes.first(where: { $0.name == name }) else {
        return .uninitialized
    }
    return justDOMWrap(h, justAttrFor(h, el, a))
}
nonisolated func justImpl_NamedNodeMap_namedKeys(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustValueList>) -> Int32 {
    for s in justAttrSupportedNames(justNamedNodeMapElement(p0)) { justListAppend(h, &p1.pointee, justNewString(h, s)) }
    return 1
}

// MARK: - Element / Document members

nonisolated func justImpl_Element_get_attributes(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "NamedNodeMap", JustNamedNodeMap(justDOMN(p0)))
}
nonisolated func justImpl_Element_getAttributeNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justAttrByQNameValue(h, justDOMN(p0), p1)
}
nonisolated func justImpl_Element_getAttributeNodeNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    justAttrByNSValue(h, justDOMN(p0), p1, p2)
}
nonisolated func justImpl_Element_setAttributeNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    justAttrSetNode(h, justDOMN(p0), p1)
}
nonisolated func justImpl_Element_setAttributeNodeNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    justAttrSetNode(h, justDOMN(p0), p1)
}
nonisolated func justImpl_Element_removeAttributeNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    let el = justDOMN(p0), attr = justAttrNode(justDOMN(p1))
    _ = attr.current()
    guard attr.element === el else { return justThrowDOMException(h, "NotFoundError", justDOMTextNotFound) }
    return justAttrRemoveNode(h, attr)
}

nonisolated func justImpl_Document_createAttribute(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    let doc = justDOMN(p0)
    var name = justDOMStr(h, p1)
    guard justDOMValidName(name) else {
        return justThrowDOMException(h, "InvalidCharacterError", "Invalid name in '\(name)'")
    }
    if justDOMIsHTMLDocument(doc) {
        name = String(decoding: name.utf8.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF8.self)
    }
    return justDOMWrap(h, JustDOMAttrNode(element: nil, document: doc, ns: nil, prefix: nil, local: name, value: ""))
}

nonisolated func justImpl_Document_createAttributeNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    let doc = justDOMN(p0)
    let ns: String? = p1.isNull || p1.isUndefined ? nil : justDOMStr(h, p1)
    let name = justDOMStr(h, p2)
    guard let (namespace, prefix, local) = justDOMValidateAndExtract(h, ns, name, method: "createAttributeNS", iface: "Document") else {
        return .exception
    }
    return justDOMWrap(h, JustDOMAttrNode(element: nil, document: doc, ns: namespace, prefix: prefix, local: local, value: ""))
}
