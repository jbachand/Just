// DOM/Impl/CoreNode.swift — DOM-19: impls of Node, Document, DocumentFragment, DocumentType, CharacterData, Text,
// Comment, NodeList and HTMLCollection (Tools/just-idl/Overlay/dom19.idl). Element is CoreElement.swift.
// Arguments are borrowed, results owned; a throw leaves the exception pending (the generated code checks it).

import Foundation

// MARK: - Small helpers

@inline(__always) nonisolated func justDOMStr(_ h: JustHeapPtr, _ v: JustValue) -> String { justToSwiftString(h, v) ?? "" }
@inline(__always) nonisolated func justDOMNewStr(_ h: JustHeapPtr, _ s: String) -> JustValue { justNewString(h, s) }

/// The node of a brand-checked wrapper. Wrappers always carry one; a missing one is an engine bug.
@inline(__always) nonisolated func justDOMN(_ o: UnsafeMutablePointer<JustObject>) -> JustHostNode {
    guard let n = justDOMNodeOf(o) else { preconditionFailure("DOM-19: node wrapper without a node") }
    return n
}

nonisolated func justDOMCurrentDocument(_ h: JustHeapPtr) -> JustHostNode? { justDOMPage(h).document }

nonisolated func justDOMIsHTML(_ n: JustHostNode) -> Bool { n.justNamespaceURI == justHTMLNamespace }

nonisolated func justDOMNodeName(_ n: JustHostNode) -> String {
    switch n.justKind {
    case .element:
        let q = justDOMQualifiedName(n)
        return justDOMIsHTML(n) && justDOMDocumentOf(n).map(justDOMIsHTMLDocument) == true ? q.uppercased() : q
    case .attribute:
        let attribute = justAttrNode(n)
        _ = attribute.current()
        return attribute.qualifiedName
    case .text: return "#text"
    case .cdataSection: return "#cdata-section"
    case .comment: return "#comment"
    case .processingInstruction: return n.justLocalName
    case .document: return "#document"
    case .documentType: return n.justLocalName
    case .documentFragment: return "#document-fragment"
    }
}

nonisolated func justDOMTextContent(_ n: JustHostNode) -> String? {
    switch n.justKind {
    case .document, .documentType: return nil
    case .text, .cdataSection, .comment, .processingInstruction, .attribute: return n.justData
    case .element, .documentFragment:
        var s = ""
        justDOMForEachDescendant(n) { d in if d.justKind == .text || d.justKind == .cdataSection { s += d.justData } }
        return s
    }
}

nonisolated func justDOMSetTextContent(_ h: JustHeapPtr, _ n: JustHostNode, _ s: String) {
    switch n.justKind {
    case .document, .documentType: return
    case .attribute: justAttrSetValue(h, n, s)
    case .text, .cdataSection, .comment, .processingInstruction:
        justDOMSetData(h, n, s)
    case .element, .documentFragment:
        var t: JustHostNode? = nil
        if !s.isEmpty, let d = justDOMDocumentOf(n) { t = d.justCreateText(s) }
        justDOMReplaceAll(h, t, in: n)
    }
}

/// DOM "clone a node" through the document's factories. nil + pending exception when the host cannot make a node.
nonisolated func justDOMClone(_ h: JustHeapPtr, _ n: JustHostNode, document: JustHostNode?, deep: Bool) -> JustHostNode? {
    guard let doc = document ?? justDOMDocumentOf(n) else { justThrowDOMException(h, "NotSupportedError", nil); return nil }
    var copy: JustHostNode?
    switch n.justKind {
    case .element:
        copy = doc.justCreateElement(localName: n.justLocalName, namespaceURI: n.justNamespaceURI, prefix: n.justPrefix)
        if let c = copy {
            for a in n.justAttributes { c.justSetAttribute(a) }
            justScriptCloned(h, from: n, to: c)
        }
    case .text, .cdataSection: copy = doc.justCreateText(n.justData)
    case .comment: copy = doc.justCreateComment(n.justData)
    case .documentFragment: copy = n.justShadowHost == nil ? doc.justCreateFragment() : nil
    case .documentType: copy = doc.justCreateDocumentType(name: n.justLocalName, publicId: n.justPublicId, systemId: n.justSystemId)
    case .attribute: copy = justAttrClone(n, into: doc)
    case .processingInstruction, .document: copy = nil
    }
    guard let c = copy else { justThrowDOMException(h, "NotSupportedError", nil); return nil }
    func copyChildren(_ from: JustHostNode, to parent: JustHostNode, into owner: JustHostNode? = nil) -> Bool {
        var child = from.justFirstChild
        while let current = child {
            guard let cloned = justDOMClone(h, current, document: owner ?? doc, deep: true) else { return false }
            parent.justInsertChild(cloned, before: nil)
            child = current.justNextSibling
        }
        return true
    }
    if deep {
        if !copyChildren(n, to: c) { return nil }
        if let contents = n.justTemplateContent, let copiedContents = c.justTemplateContent,
           !copyChildren(contents, to: copiedContents, into: copiedContents.justOwnerDocument) { return nil }
    }
    if n.justKind == .element, let root = n.justAttachedShadowRoot, let options = root.justShadowOptions, options.clonable {
        guard let copiedRoot = c.justAttachShadow(options) else { justThrowDOMException(h, "NotSupportedError", nil); return nil }
        if !copyChildren(root, to: copiedRoot) { return nil }
    }
    justFormsCloneState(h, from: n, to: c)
    return c
}

nonisolated func justDOMIsEqual(_ a: JustHostNode, _ b: JustHostNode) -> Bool {
    if a === b { return true }
    if a.justKind != b.justKind { return false }
    switch a.justKind {
    case .documentType:
        if a.justLocalName != b.justLocalName || a.justPublicId != b.justPublicId || a.justSystemId != b.justSystemId { return false }
    case .element:
        if a.justNamespaceURI != b.justNamespaceURI || a.justPrefix != b.justPrefix || a.justLocalName != b.justLocalName { return false }
        let aa = a.justAttributes, ba = b.justAttributes
        if aa.count != ba.count { return false }
        for x in aa where !ba.contains(where: { $0.namespaceURI == x.namespaceURI && $0.localName == x.localName && $0.value == x.value }) { return false }
    case .processingInstruction:
        if a.justLocalName != b.justLocalName || a.justData != b.justData { return false }
    case .attribute:
        if a.justNamespaceURI != b.justNamespaceURI || a.justLocalName != b.justLocalName || a.justData != b.justData { return false }
    case .text, .comment, .cdataSection:
        if a.justData != b.justData { return false }
    default: break
    }
    var x = a.justFirstChild, y = b.justFirstChild
    while let p = x, let q = y {
        if !justDOMIsEqual(p, q) { return false }
        x = p.justNextSibling; y = q.justNextSibling
    }
    return x == nil && y == nil
}

// MARK: - Node

nonisolated func justImpl_Node_getRootNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustIDLDict_GetRootNodeOptions) -> JustValue {
    justDOMWrap(h, justDOMRoot(justDOMN(p0), composed: p1.composed))
}
nonisolated func justImpl_Node_hasChildNodes(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMN(p0).justFirstChild != nil
}
nonisolated func justImpl_Node_normalize(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    let root = justDOMN(p0)
    var texts: [JustHostNode] = []
    justDOMForEachDescendant(root) { n in if n.justKind == .text { texts.append(n) } }
    for t in texts {
        guard let parent = t.justParent else { continue }       // merged into an earlier node already
        var length = t.justData.utf16.count
        if length == 0 { justDOMRemove(h, t); continue }
        // only the first of a run of adjacent text nodes gathers the rest
        if let prev = t.justPreviousSibling, prev.justKind == .text { continue }
        var run: [JustHostNode] = []
        var next = t.justNextSibling
        while let s = next, s.justKind == .text { run.append(s); next = s.justNextSibling }
        if run.isEmpty { continue }
        let data = run.reduce("") { $0 + $1.justData }
        let old = t.justData
        t.justData = old + data
        justDOMLiveReplaceData(h, t, length, 0, data.utf16.count)
        justDOMMutated(h, .characterData, t, oldValue: old)
        // DOM-25: boundary points in or between the merged nodes move into `t` (normalize step 6)
        for s in run { justDOMLiveMergeText(h, t, s, length); length += s.justData.utf16.count }
        for s in run { justDOMRemove(h, s) }
    }
}
nonisolated func justImpl_Node_cloneNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Bool) -> JustValue {
    let n = justDOMN(p0)
    if n.justKind == .document { return justThrowDOMException(h, "NotSupportedError", nil) }
    guard let c = justDOMClone(h, n, document: nil, deep: p1) else { return .exception }
    return justDOMWrap(h, c)
}
nonisolated func justImpl_Node_isEqualNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>?) -> Bool {
    guard let o = p1, let b = justDOMNodeOf(o) else { return false }
    return justDOMIsEqual(justDOMN(p0), b)
}
nonisolated func justImpl_Node_isSameNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>?) -> Bool {
    guard let o = p1, let b = justDOMNodeOf(o) else { return false }
    return justDOMN(p0) === b
}
nonisolated func justImpl_Node_compareDocumentPosition(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> UInt16 {
    let ref = justDOMN(p0), other = justDOMN(p1)
    if ref === other { return 0 }
    func chain(_ n: JustHostNode) -> [JustHostNode] {
        var c: [JustHostNode] = []; var x: JustHostNode? = n
        while let y = x { c.append(y); x = y.justParent }
        return c.reversed()
    }
    let a = chain(other), b = chain(ref)
    if a[0] !== b[0] {
        let ptrOrder = UInt(bitPattern: ObjectIdentifier(a[0]).hashValue) < UInt(bitPattern: ObjectIdentifier(b[0]).hashValue)
        return 0x01 | 0x20 | (ptrOrder ? 0x02 : 0x04)
    }
    if b.count < a.count && a[b.count - 1] === ref { return 0x10 | 0x04 }      // other is a descendant of ref
    if a.count < b.count && b[a.count - 1] === other { return 0x08 | 0x02 }    // other is an ancestor of ref
    var i = 0
    while i < a.count && i < b.count && a[i] === b[i] { i += 1 }
    // a[i] and b[i] are siblings under a[i-1]
    var s = a[i].justNextSibling
    while let x = s { if x === b[i] { return 0x02 }; s = x.justNextSibling }  // other precedes ref
    return 0x04
}
nonisolated func justImpl_Node_contains(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>?) -> Bool {
    guard let o = p1, let b = justDOMNodeOf(o) else { return false }
    return justDOMIsInclusiveAncestor(justDOMN(p0), of: b)
}
nonisolated func justImpl_Node_insertBefore(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UnsafeMutablePointer<JustObject>?) -> JustValue {
    justDOMPreInsert(h, "insertBefore", justDOMN(p1), justDOMN(p0), p2.map { justDOMN($0) })
}
nonisolated func justImpl_Node_appendChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMPreInsert(h, "appendChild", justDOMN(p1), justDOMN(p0), nil)
}
nonisolated func justImpl_Node_replaceChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMReplace(h, justDOMN(p2), with: justDOMN(p1), in: justDOMN(p0))
}
nonisolated func justImpl_Node_removeChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    let parent = justDOMN(p0), child = justDOMN(p1)
    guard child.justParent === parent else {
        return justThrowDOMException(h, "NotFoundError", "Failed to execute 'removeChild' on 'Node': The node to be removed is not a child of this node.")
    }
    justDOMRemove(h, child)
    return justDOMWrap(h, child)
}
nonisolated func justImpl_Node_get_nodeType(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt16 {
    justDOMN(p0).justKind.rawValue
}
nonisolated func justImpl_Node_get_nodeName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justDOMNodeName(justDOMN(p0)))
}
nonisolated func justImpl_Node_get_baseURI(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let n = justDOMN(p0)
    return justDOMNewStr(h, justDOMDocumentBaseURL(n))
}
nonisolated func justImpl_Node_get_isConnected(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMRoot(justDOMN(p0), composed: true).justKind == .document
}
nonisolated func justImpl_Node_get_ownerDocument(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let n = justDOMN(p0)
    return n.justKind == .document ? .null : justDOMWrapOrNull(h, n.justOwnerDocument)
}
nonisolated func justImpl_Node_get_parentNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMN(p0).justParent)
}
nonisolated func justImpl_Node_get_parentElement(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let p = justDOMN(p0).justParent, p.justKind == .element else { return .null }
    return justDOMWrap(h, p)
}
nonisolated func justImpl_Node_get_childNodes(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(p0), kind: .childNodes), list: true)
}
nonisolated func justImpl_Node_get_firstChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMN(p0).justFirstChild)
}
nonisolated func justImpl_Node_get_lastChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMN(p0).justLastChild)
}
nonisolated func justImpl_Node_get_previousSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMN(p0).justPreviousSibling)
}
nonisolated func justImpl_Node_get_nextSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMN(p0).justNextSibling)
}
nonisolated func justImpl_Node_get_nodeValue(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let n = justDOMN(p0)
    return justDOMIsCharacterData(n.justKind) || n.justKind == .attribute ? justDOMNewStr(h, n.justData) : .null
}
nonisolated func justImpl_Node_set_nodeValue(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let n = justDOMN(p0)
    if n.justKind == .attribute {
        justAttrSetValue(h, n, p1.isNull ? "" : justDOMStr(h, p1))
        return
    }
    guard justDOMIsCharacterData(n.justKind) else { return }
    justDOMSetData(h, n, p1.isNull ? "" : justDOMStr(h, p1))
}
nonisolated func justImpl_Node_get_textContent(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let s = justDOMTextContent(justDOMN(p0)) else { return .null }
    return justDOMNewStr(h, s)
}
nonisolated func justImpl_Node_set_textContent(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justDOMSetTextContent(h, justDOMN(p0), p1.isNull ? "" : justDOMStr(h, p1))
}

// MARK: - Document

nonisolated func justDOMDocumentElement(_ d: JustHostNode) -> JustHostNode? {
    var c = d.justFirstChild
    while let x = c { if x.justKind == .element { return x }; c = x.justNextSibling }
    return nil
}
nonisolated func justDOMChildElement(_ p: JustHostNode?, _ localNames: Set<String>) -> JustHostNode? {
    var c = p?.justFirstChild
    while let x = c {
        if x.justKind == .element, justDOMIsHTML(x), localNames.contains(x.justLocalName) { return x }
        c = x.justNextSibling
    }
    return nil
}
nonisolated func justDOMDocBody(_ d: JustHostNode) -> JustHostNode? {
    guard let html = justDOMDocumentElement(d), html.justLocalName == "html" else { return nil }
    return justDOMChildElement(html, ["body", "frameset"])
}
nonisolated func justDOMDocHead(_ d: JustHostNode) -> JustHostNode? {
    guard let html = justDOMDocumentElement(d), html.justLocalName == "html" else { return nil }
    return justDOMChildElement(html, ["head"])
}

nonisolated func justDOMValidName(_ s: String) -> Bool {
    // XML Name, the subset WebKit's isValidName accepts for ASCII; non-ASCII letters pass.
    guard let f = s.unicodeScalars.first else { return false }
    func start(_ c: Unicode.Scalar) -> Bool { c == ":" || c == "_" || (c >= "A" && c <= "Z") || (c >= "a" && c <= "z") || c.value > 0x7F }
    func rest(_ c: Unicode.Scalar) -> Bool { start(c) || c == "-" || c == "." || (c >= "0" && c <= "9") }
    if !start(f) { return false }
    return s.unicodeScalars.dropFirst().allSatisfy(rest)
}

/// DOM "validate and extract": (namespace, prefix, localName) or nil with an exception pending.
nonisolated func justDOMValidateAndExtract(_ h: JustHeapPtr, _ ns: String?, _ qname: String, method: String, iface: String) -> (String?, String?, String)? {
    let namespace = (ns?.isEmpty ?? true) ? nil : ns
    let parts = qname.split(separator: ":", omittingEmptySubsequences: false)
    if !justDOMValidName(qname) || parts.count > 2 || parts.contains(where: { $0.isEmpty }) {
        justThrowDOMException(h, "InvalidCharacterError", "Failed to execute '\(method)' on '\(iface)': '\(qname)' is not a valid qualified name.")
        return nil
    }
    let prefix: String? = parts.count == 2 ? String(parts[0]) : nil
    let local = String(parts.last!)
    let xml = "http://www.w3.org/XML/1998/namespace", xmlns = "http://www.w3.org/2000/xmlns/"
    let bad = (prefix != nil && namespace == nil) || (prefix == "xml" && namespace != xml)
        || ((qname == "xmlns" || prefix == "xmlns") != (namespace == xmlns))
    if bad {
        justThrowDOMException(h, "NamespaceError", "Failed to execute '\(method)' on '\(iface)': '\(qname)' is not valid in namespace '\(namespace ?? "null")'.")
        return nil
    }
    return (namespace, prefix, local)
}

nonisolated func justDOMIsHTMLDocument(_ d: JustHostNode) -> Bool { d.justContentType == "text/html" }

nonisolated func justImpl_Document_getElementsByTagName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(p0), kind: .tagName(justDOMStr(h, p1))), list: false)
}
nonisolated func justImpl_Document_getElementsByClassName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(p0), kind: .className(justDOMSplitSpaces(justDOMStr(h, p1)))), list: false)
}
nonisolated func justImpl_Document_createElement(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    let d = justDOMN(p0)
    var name = justDOMStr(h, p1)
    guard justDOMValidName(name) else { return justThrowDOMException(h, "InvalidCharacterError", justDOMTextInvalidChar) }
    let html = justDOMIsHTMLDocument(d)
    if html { name = name.lowercased() }
    guard let e = d.justCreateElement(localName: name, namespaceURI: html || d.justContentType == "application/xhtml+xml" ? justHTMLNamespace : nil, prefix: nil) else {
        return justThrowDOMException(h, "NotSupportedError", nil)
    }
    return justCustomCreateElement(h, e)
}
nonisolated func justImpl_Document_createElementNS(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue, _ p3: JustValue) -> JustValue {
    let d = justDOMN(p0)
    let ns: String? = p1.isNull || p1.isUndefined ? nil : justDOMStr(h, p1)
    guard let (n, prefix, local) = justDOMValidateAndExtract(h, ns, justDOMStr(h, p2), method: "createElementNS", iface: "Document") else { return .exception }
    guard let e = d.justCreateElement(localName: local, namespaceURI: n, prefix: prefix) else { return justThrowDOMException(h, "NotSupportedError", nil) }
    return justCustomCreateElement(h, e)
}
nonisolated func justImpl_Document_createDocumentFragment(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let f = justDOMN(p0).justCreateFragment() else { return justThrowDOMException(h, "NotSupportedError", nil) }
    return justDOMWrap(h, f)
}
nonisolated func justImpl_Document_createTextNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    guard let t = justDOMN(p0).justCreateText(justDOMStr(h, p1)) else { return justThrowDOMException(h, "NotSupportedError", nil) }
    return justDOMWrap(h, t)
}
nonisolated func justImpl_Document_createComment(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    guard let t = justDOMN(p0).justCreateComment(justDOMStr(h, p1)) else { return justThrowDOMException(h, "NotSupportedError", nil) }
    return justDOMWrap(h, t)
}
nonisolated func justImpl_Document_importNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: Bool) -> JustValue {
    let n = justDOMN(p1)
    if n.justKind == .document {
        return justThrowDOMException(h, "NotSupportedError", "Failed to execute 'importNode' on 'Document': The node provided is a document, which may not be imported.")
    }
    guard let c = justDOMClone(h, n, document: justDOMN(p0), deep: p2) else { return .exception }
    return justDOMWrap(h, c)
}
nonisolated func justImpl_Document_adoptNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> JustValue {
    let n = justDOMN(p1)
    if n.justKind == .document {
        return justThrowDOMException(h, "NotSupportedError", "Failed to execute 'adoptNode' on 'Document': The node provided is a document, which may not be adopted.")
    }
    if n.justKind == .documentFragment, n.justShadowHost != nil {
        return justThrowDOMException(h, "HierarchyRequestError", nil)
    }
    if let attribute = n as? JustDOMAttrNode {
        justAttrDetachFromOwner(h, attribute)
    } else {
        justDOMRemove(h, n)
    }
    let d = justDOMN(p0)
    justDOMAdopt(h, n, into: d)
    return justDOMWrap(h, n)
}
nonisolated func justImpl_Document_getElementsByName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(p0), kind: .name(justDOMStr(h, p1))), list: true)
}
nonisolated func justImpl_Document_hasFocus(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMEventPage(h, for: justDOMN(p0)) != nil
}

nonisolated func justDOMGetElementById(_ root: JustHostNode, _ id: String) -> JustHostNode? {
    if id.isEmpty { return nil }
    if let known = root.justElement(withID: id) { return known }
    var n = root.justFirstChild
    while let cur = n {
        if cur.justKind == .element, justDOMAttr(cur, "id") == id { return cur }
        if let f = cur.justFirstChild { n = f; continue }
        var up: JustHostNode? = cur
        n = nil
        while let u = up, u !== root {
            if let s = u.justNextSibling { n = s; break }
            up = u.justParent
        }
    }
    return nil
}
nonisolated func justImpl_Document_getElementById(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMWrapOrNull(h, justDOMGetElementById(justDOMN(p0), justDOMStr(h, p1)))
}
nonisolated func justImpl_Document_prepend(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 0) }
nonisolated func justImpl_Document_append(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 1) }
nonisolated func justImpl_Document_replaceChildren(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 2) }
nonisolated func justImpl_Document_querySelector(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMQuerySelector(h, justDOMN(p0), justDOMStr(h, p1))
}
nonisolated func justImpl_Document_querySelectorAll(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMQuerySelectorAll(h, justDOMN(p0), justDOMStr(h, p1))
}
nonisolated func justImpl_Document_get_URL(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMNewStr(h, justDOMN(p0).justURL) }
nonisolated func justImpl_Document_get_documentURI(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMNewStr(h, justDOMN(p0).justURL) }
nonisolated func justImpl_Document_get_compatMode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justDOMN(p0).justCompatMode)
}
nonisolated func justImpl_Document_get_characterSet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, "UTF-8") }
nonisolated func justImpl_Document_get_charset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, "UTF-8") }
nonisolated func justImpl_Document_get_inputEncoding(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, "UTF-8") }
nonisolated func justImpl_Document_get_contentType(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMNewStr(h, justDOMN(p0).justContentType) }
nonisolated func justImpl_Document_get_doctype(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    var c = justDOMN(p0).justFirstChild
    while let x = c { if x.justKind == .documentType { return justDOMWrap(h, x) }; c = x.justNextSibling }
    return .null
}
nonisolated func justImpl_Document_get_documentElement(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMDocumentElement(justDOMN(p0)))
}
nonisolated func justImpl_Document_get_readyState(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let state = justDOMEventPage(h, for: justDOMN(p0))?.documentReadyState ?? .complete
    return justNewString(h, state.rawValue)
}

nonisolated func justDOMTitleElement(_ d: JustHostNode) -> JustHostNode? {
    var found: JustHostNode? = nil
    justDOMForEachDescendant(d) { n in
        if found == nil, n.justKind == .element, n.justLocalName == "title" { found = n }
    }
    return found
}
nonisolated func justImpl_Document_get_title(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let t = justDOMTitleElement(justDOMN(p0)) else { return justNewStringASCII(h, "") }
    var s = ""
    var c = t.justFirstChild
    while let x = c { if x.justKind == .text { s += x.justData }; c = x.justNextSibling }
    return justDOMNewStr(h, justDOMSplitSpaces(s).joined(separator: " "))
}
nonisolated func justImpl_Document_set_title(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let d = justDOMN(p0)
    let s = justDOMStr(h, p1)
    if let t = justDOMTitleElement(d) { justDOMSetTextContent(h, t, s); return }
    guard let head = justDOMDocHead(d), let t = d.justCreateElement(localName: "title", namespaceURI: justHTMLNamespace, prefix: nil) else { return }
    justDOMInsert(h, t, into: head, before: nil)
    justDOMSetTextContent(h, t, s)
}
nonisolated func justImpl_Document_get_body(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMDocBody(justDOMN(p0)))
}
nonisolated func justImpl_Document_get_head(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMDocHead(justDOMN(p0)))
}
nonisolated func justImpl_Document_get_activeElement(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMActiveElement(h, justDOMN(p0)))   // DOM-08 focus state (DOM/Interaction.swift)
}

// ParentNode shared by Document / DocumentFragment / Element
nonisolated func justDOMChildrenCollection(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewCollection(h, JustDOMCollection(root: justDOMN(p0), kind: .children), list: false)
}
nonisolated func justDOMFirstElementChild(_ n: JustHostNode) -> JustHostNode? {
    var c = n.justFirstChild
    while let x = c { if x.justKind == .element { return x }; c = x.justNextSibling }
    return nil
}
nonisolated func justDOMLastElementChild(_ n: JustHostNode) -> JustHostNode? {
    var c = n.justLastChild
    while let x = c { if x.justKind == .element { return x }; c = x.justPreviousSibling }
    return nil
}
nonisolated func justDOMChildElementCount(_ n: JustHostNode) -> UInt32 {
    var k: UInt32 = 0
    var c = n.justFirstChild
    while let x = c { if x.justKind == .element { k += 1 }; c = x.justNextSibling }
    return k
}
nonisolated func justImpl_Document_get_children(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMChildrenCollection(h, p0) }
nonisolated func justImpl_Document_get_firstElementChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMFirstElementChild(justDOMN(p0))) }
nonisolated func justImpl_Document_get_lastElementChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMLastElementChild(justDOMN(p0))) }
nonisolated func justImpl_Document_get_childElementCount(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justDOMChildElementCount(justDOMN(p0)) }

// MARK: - DocumentFragment

nonisolated func justImpl_DocumentFragment_constructor(_ h: JustHeapPtr, _ p0: JustValue) -> JustValue {
    guard let d = justDOMCurrentDocument(h), let f = d.justCreateFragment() else { return justThrowDOMException(h, "NotSupportedError", nil) }
    return justDOMWrap(h, f)
}
nonisolated func justImpl_DocumentFragment_getElementById(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMWrapOrNull(h, justDOMGetElementById(justDOMN(p0), justDOMStr(h, p1)))
}
nonisolated func justImpl_DocumentFragment_prepend(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 0) }
nonisolated func justImpl_DocumentFragment_append(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 1) }
nonisolated func justImpl_DocumentFragment_replaceChildren(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMParentNodeOp(h, p0, p1, mode: 2) }
nonisolated func justImpl_DocumentFragment_querySelector(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMQuerySelector(h, justDOMN(p0), justDOMStr(h, p1))
}
nonisolated func justImpl_DocumentFragment_querySelectorAll(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    justDOMQuerySelectorAll(h, justDOMN(p0), justDOMStr(h, p1))
}
nonisolated func justImpl_DocumentFragment_get_children(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMChildrenCollection(h, p0) }
nonisolated func justImpl_DocumentFragment_get_firstElementChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMFirstElementChild(justDOMN(p0))) }
nonisolated func justImpl_DocumentFragment_get_lastElementChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMLastElementChild(justDOMN(p0))) }
nonisolated func justImpl_DocumentFragment_get_childElementCount(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justDOMChildElementCount(justDOMN(p0)) }

// MARK: - DocumentType

nonisolated func justImpl_DocumentType_before(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 0) }
nonisolated func justImpl_DocumentType_after(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 1) }
nonisolated func justImpl_DocumentType_replaceWith(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 2) }
nonisolated func justImpl_DocumentType_remove(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) { justDOMRemove(h, justDOMN(p0)) }
nonisolated func justImpl_DocumentType_get_name(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMNewStr(h, justDOMN(p0).justLocalName) }
nonisolated func justImpl_DocumentType_get_publicId(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMNewStr(h, justDOMN(p0).justPublicId) }
nonisolated func justImpl_DocumentType_get_systemId(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMNewStr(h, justDOMN(p0).justSystemId) }

// MARK: - CharacterData (offsets in UTF-16 code units)

nonisolated func justDOMReplaceData(_ h: JustHeapPtr, _ n: JustHostNode, _ offset: UInt32, _ count: UInt32, _ data: String) -> Bool {
    let old = n.justData
    var u = Array(old.utf16)
    let len = UInt32(u.count)
    guard offset <= len else { justThrowDOMException(h, "IndexSizeError", "The index is not in the allowed range."); return false }
    let end = Int(offset) + Int(min(count, len - offset))
    let ins = Array(data.utf16)
    u.replaceSubrange(Int(offset)..<end, with: ins)
    n.justData = String(decoding: u, as: UTF16.self)
    justDOMLiveReplaceData(h, n, Int(offset), end - Int(offset), ins.count)
    justDOMMutated(h, .characterData, n, oldValue: old)
    return true
}

nonisolated func justImpl_CharacterData_substringData(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32, _ p2: UInt32) -> JustValue {
    let u = Array(justDOMN(p0).justData.utf16)
    let len = UInt32(u.count)
    guard p1 <= len else { return justThrowDOMException(h, "IndexSizeError", "The index is not in the allowed range.") }
    let end = Int(p1) + Int(min(p2, len - p1))
    return justDOMNewStr(h, String(decoding: u[Int(p1)..<end], as: UTF16.self))
}
nonisolated func justImpl_CharacterData_appendData(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let n = justDOMN(p0)
    _ = justDOMReplaceData(h, n, UInt32(n.justData.utf16.count), 0, justDOMStr(h, p1))
}
nonisolated func justImpl_CharacterData_insertData(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32, _ p2: JustValue) {
    _ = justDOMReplaceData(h, justDOMN(p0), p1, 0, justDOMStr(h, p2))
}
nonisolated func justImpl_CharacterData_deleteData(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32, _ p2: UInt32) {
    _ = justDOMReplaceData(h, justDOMN(p0), p1, p2, "")
}
nonisolated func justImpl_CharacterData_replaceData(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32, _ p2: UInt32, _ p3: JustValue) {
    _ = justDOMReplaceData(h, justDOMN(p0), p1, p2, justDOMStr(h, p3))
}
nonisolated func justImpl_CharacterData_before(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 0) }
nonisolated func justImpl_CharacterData_after(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 1) }
nonisolated func justImpl_CharacterData_replaceWith(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValueList) { justDOMChildNodeOp(h, p0, p1, mode: 2) }
nonisolated func justImpl_CharacterData_remove(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) { justDOMRemove(h, justDOMN(p0)) }
nonisolated func justImpl_CharacterData_get_data(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMNewStr(h, justDOMN(p0).justData) }
nonisolated func justImpl_CharacterData_set_data(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justDOMSetData(h, justDOMN(p0), justDOMStr(h, p1))
}

/// "Replace data" of the whole data (data / nodeValue / textContent setters).
nonisolated func justDOMSetData(_ h: JustHeapPtr, _ n: JustHostNode, _ s: String) {
    let old = n.justData
    n.justData = s
    justDOMLiveReplaceData(h, n, 0, old.utf16.count, s.utf16.count)
    justDOMMutated(h, .characterData, n, oldValue: old)
}
nonisolated func justImpl_CharacterData_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(justDOMN(p0).justData.utf16.count) }

nonisolated func justDOMPreviousElementSibling(_ n: JustHostNode) -> JustHostNode? {
    var c = n.justPreviousSibling
    while let x = c { if x.justKind == .element { return x }; c = x.justPreviousSibling }
    return nil
}
nonisolated func justDOMNextElementSibling(_ n: JustHostNode) -> JustHostNode? {
    var c = n.justNextSibling
    while let x = c { if x.justKind == .element { return x }; c = x.justNextSibling }
    return nil
}
nonisolated func justImpl_CharacterData_get_previousElementSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMPreviousElementSibling(justDOMN(p0))) }
nonisolated func justImpl_CharacterData_get_nextElementSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrapOrNull(h, justDOMNextElementSibling(justDOMN(p0))) }

// MARK: - Text / Comment

nonisolated func justImpl_Text_constructor(_ h: JustHeapPtr, _ p0: JustValue, _ p1: JustValue) -> JustValue {
    guard let d = justDOMCurrentDocument(h), let t = d.justCreateText(p1.isUndefined ? "" : justDOMStr(h, p1)) else {
        return justThrowDOMException(h, "NotSupportedError", nil)
    }
    return justDOMWrap(h, t)
}
nonisolated func justImpl_Text_splitText(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    guard let t = justDOMSplitText(h, justDOMN(p0), Int(p1)) else { return .exception }
    return justDOMWrap(h, t)
}
/// DOM "split a Text node" (live-range steps included); nil with an exception pending.
nonisolated func justDOMSplitText(_ h: JustHeapPtr, _ n: JustHostNode, _ offset: Int) -> JustHostNode? {
    let old = n.justData
    let u = Array(old.utf16)
    guard offset <= u.count else { justThrowDOMException(h, "IndexSizeError", "The index is not in the allowed range."); return nil }
    let tail = String(decoding: u[offset...], as: UTF16.self)
    guard let d = justDOMDocumentOf(n), let t = d.justCreateText(tail) else { justThrowDOMException(h, "NotSupportedError", nil); return nil }
    if let p = n.justParent {
        let next = n.justNextSibling
        p.justInsertChild(t, before: next)
        justDOMLiveDidInsert(h, t)
        justDOMLiveSplitText(h, n, offset, t, p)
        justDOMMutated(h, .childList, p, added: [t], previous: n, next: next)
    }
    n.justData = String(decoding: u[..<offset], as: UTF16.self)
    justDOMLiveReplaceData(h, n, offset, u.count - offset, 0)
    justDOMMutated(h, .characterData, n, oldValue: old)
    return t
}
nonisolated func justImpl_Text_get_wholeText(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    var start = justDOMN(p0)
    while let p = start.justPreviousSibling, p.justKind == .text { start = p }
    var s = ""
    var c: JustHostNode? = start
    while let x = c, x.justKind == .text { s += x.justData; c = x.justNextSibling }
    return justDOMNewStr(h, s)
}
nonisolated func justImpl_Comment_constructor(_ h: JustHeapPtr, _ p0: JustValue, _ p1: JustValue) -> JustValue {
    guard let d = justDOMCurrentDocument(h), let t = d.justCreateComment(p1.isUndefined ? "" : justDOMStr(h, p1)) else {
        return justThrowDOMException(h, "NotSupportedError", nil)
    }
    return justDOMWrap(h, t)
}

// MARK: - NodeList / HTMLCollection

nonisolated func justImpl_NodeList_item(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    guard let c = justDOMCollectionOf(h, p0), Int(p1) < c.items.count else { return .null }
    return justDOMWrap(h, c.items[Int(p1)])
}
nonisolated func justImpl_NodeList_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(justDOMCollectionOf(h, p0)?.items.count ?? 0)
}
nonisolated func justImpl_NodeList_indexedGet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    guard let c = justDOMCollectionOf(h, p0), Int(p1) < c.items.count else { return .uninitialized }
    return justDOMWrap(h, c.items[Int(p1)])
}
nonisolated func justImpl_NodeList_indexedLength(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(justDOMCollectionOf(h, p0)?.items.count ?? 0)
}
nonisolated func justImpl_HTMLCollection_item(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    justImpl_NodeList_item(h, p0, p1)
}
nonisolated func justDOMCollectionNamed(_ c: JustDOMCollection, _ name: String) -> JustHostNode? {
    if name.isEmpty { return nil }
    for n in c.items where justDOMAttr(n, "id") == name { return n }
    for n in c.items where justDOMIsHTML(n) && justDOMAttr(n, "name") == name { return n }
    return nil
}
nonisolated func justImpl_HTMLCollection_namedItem(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    guard let c = justDOMCollectionOf(h, p0) else { return .null }
    return justDOMWrapOrNull(h, justDOMCollectionNamed(c, justDOMStr(h, p1)))
}
nonisolated func justImpl_HTMLCollection_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(justDOMCollectionOf(h, p0)?.items.count ?? 0)
}
nonisolated func justImpl_HTMLCollection_indexedGet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    justImpl_NodeList_indexedGet(h, p0, p1)
}
nonisolated func justImpl_HTMLCollection_indexedLength(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(justDOMCollectionOf(h, p0)?.items.count ?? 0)
}
nonisolated func justImpl_HTMLCollection_namedGet(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustAtom) -> JustValue {
    guard let c = justDOMCollectionOf(h, p0), let n = justDOMCollectionNamed(c, justAtomToSwiftString(h, p1)) else { return .uninitialized }
    return justDOMWrap(h, n)
}
nonisolated func justImpl_HTMLCollection_namedKeys(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustValueList>) -> Int32 {
    guard let c = justDOMCollectionOf(h, p0) else { return 1 }
    var seen = Set<String>()
    var names: [String] = []
    for n in c.items {
        if let id = justDOMAttr(n, "id"), !id.isEmpty, seen.insert(id).inserted { names.append(id) }
        if justDOMIsHTML(n), let nm = justDOMAttr(n, "name"), !nm.isEmpty, seen.insert(nm).inserted { names.append(nm) }
    }
    for s in names { justListAppend(h, &p1.pointee, justNewString(h, s)) }
    return 1
}
