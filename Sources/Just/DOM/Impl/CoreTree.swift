// DOM/Impl/CoreTree.swift — DOM-19: the DOM Standard's tree mutation algorithms over `JustHostNode` (pre-insert
// validity, insert / pre-insert / append / replace / remove / replace all, "convert nodes into a node"), with the
// change notification every script mutation goes through (`justDOMMutated`: page version, host hook).
//
// Error texts are JeffJS's (JeffJSDOMBridge*.swift) where JeffJS has one; otherwise the DOMException defaults.

import Foundation

// MARK: - Notification

nonisolated func justDOMMutated(_ h: JustHeapPtr, _ kind: JustDOMMutation.Kind, _ target: JustHostNode,
                               attribute: JustHostAttribute? = nil, oldValue: String? = nil,
                               added: [JustHostNode] = [], removed: [JustHostNode] = [],
                               previous: JustHostNode? = nil, next: JustHostNode? = nil) {
    let p = justDOMPage(h)
    p.version &+= 1
    if kind != .attributes && kind != .characterData { p.childListVersion &+= 1 }
    justInlineStyleDOMChanged(h, p, kind, target, attribute: attribute)
    if let observations = p.mutations {
        switch kind {
        case .shadowRoot: break
        case .attributes: observations.queue(h, .attributes, target: target, attribute: attribute, oldValue: oldValue)
        case .characterData: observations.queue(h, .characterData, target: target, oldValue: oldValue)
        case .childList:
            if !added.isEmpty || !removed.isEmpty {
                observations.queue(h, .childList, target: target, added: added, removed: removed, previous: previous, next: next)
            }
        }
    }
    if kind == .childList, let document = p.document,
       target === document || target === justDOMDocumentElement(document) { justDOMInstallWindowContentEventHandlers(h, p) }
    if kind == .attributes, attribute?.namespaceURI == nil {
        let name = attribute?.localName
        justFormsAttributeChanged(h, target, name)
        if (name == "type" || name == "value"), let entry = p.forms?.entry(target) {
            if name == "type", justFormTag(target) == "input" {
                // Type changes rerun value sanitization and can change the selection surface.
                _ = justFormInputValue(p.forms, target)
                if justTextSelectionApplies(target) {
                    justTextControlClampSelection(h, target)
                } else {
                    entry.textSelection = .init(start: 0, end: 0)
                    entry.hasEstablishedTextSelection = false
                    entry.rawValueUnits = nil
                }
            } else if name == "value", !entry.dirtyValue, justFormTag(target) == "input" {
                justTextControlClampSelection(h, target)
            }
        }
    } else if let forms = p.forms, kind == .childList || kind == .characterData,
              let node = (kind == .childList ? target : target.justParent), justFormTag(node) == "textarea",
              let entry = forms.entry(node), !entry.dirtyValue {
        justTextControlClampSelection(h, node)
    }
    p.mutationHook?(JustDOMMutation(kind: kind, target: target, addedNodes: added, attributeName: attribute?.localName))
    if let scripts = p.scripts { justScriptOnMutation(h, scripts, kind, target) }
}

// MARK: - Errors

nonisolated let justDOMTextHierarchy = "The operation would yield an incorrect node tree."
nonisolated let justDOMTextNotFound = "The object can not be found here."
nonisolated let justDOMTextBadSelector = "The string did not match the expected pattern."
nonisolated let justDOMTextInvalidChar = "The string contains invalid characters."

@discardableResult
nonisolated func justDOMThrowContainsParent(_ h: JustHeapPtr, _ method: String) -> JustValue {
    justThrowDOMException(h, "HierarchyRequestError", "Failed to execute '\(method)' on 'Node': The new child element contains the parent.")
}

// MARK: - Tree queries

nonisolated func justDOMIsInclusiveAncestor(_ a: JustHostNode, of b: JustHostNode, includingShadowHosts: Bool = false) -> Bool {
    var n: JustHostNode? = b
    while let c = n {
        if c === a { return true }
        n = c.justParent ?? (includingShadowHosts && c.justKind == .documentFragment ? c.justShadowHost : nil)
    }
    return false
}

nonisolated func justDOMRoot(_ n: JustHostNode, composed: Bool = false) -> JustHostNode {
    var r = n
    while let p = r.justParent ?? (composed && r.justKind == .documentFragment ? r.justShadowHost : nil) { r = p }
    return r
}

nonisolated func justDOMIsCharacterData(_ k: JustHostNodeKind) -> Bool {
    k == .text || k == .comment || k == .cdataSection || k == .processingInstruction
}

nonisolated func justDOMChildren(_ n: JustHostNode) -> [JustHostNode] {
    var out: [JustHostNode] = []
    var c = n.justFirstChild
    while let x = c { out.append(x); c = x.justNextSibling }
    return out
}

nonisolated func justDOMDocumentOf(_ n: JustHostNode) -> JustHostNode? {
    n.justKind == .document ? n : n.justOwnerDocument
}

// MARK: - Validity

/// DOM "ensure pre-insert validity" (+ the replace variant when `replacing` is set). Throws and returns false.
nonisolated func justDOMEnsureValidity(_ h: JustHeapPtr, _ method: String, node: JustHostNode, parent: JustHostNode,
                                       child: JustHostNode?, replacing: Bool) -> Bool {
    let pk = parent.justKind
    guard pk == .document || pk == .documentFragment || pk == .element else {
        justThrowDOMException(h, "HierarchyRequestError", justDOMTextHierarchy); return false
    }
    if justDOMIsInclusiveAncestor(node, of: parent, includingShadowHosts: true) { justDOMThrowContainsParent(h, method); return false }
    if let c = child, c.justParent !== parent {
        if replacing {
            justThrowDOMException(h, "NotFoundError", "Failed to execute 'replaceChild' on 'Node': The node to be replaced is not a child of this node.")
        } else {
            justThrowDOMException(h, "NotFoundError", justDOMTextNotFound)
        }
        return false
    }
    let nk = node.justKind
    guard nk == .documentFragment || nk == .documentType || nk == .element || justDOMIsCharacterData(nk) else {
        justThrowDOMException(h, "HierarchyRequestError", justDOMTextHierarchy); return false
    }
    if (nk == .text && pk == .document) || (nk == .documentType && pk != .document) {
        justThrowDOMException(h, "HierarchyRequestError", justDOMTextHierarchy); return false
    }
    guard pk == .document else { return true }
    let kids = justDOMChildren(parent)
    func elementCount(_ list: [JustHostNode]) -> Int { list.reduce(0) { $0 + ($1.justKind == .element ? 1 : 0) } }
    func doctypeFollows(_ c: JustHostNode) -> Bool {
        var s = c.justNextSibling
        while let x = s { if x.justKind == .documentType { return true }; s = x.justNextSibling }
        return false
    }
    func elementPrecedes(_ c: JustHostNode) -> Bool {
        var s = c.justPreviousSibling
        while let x = s { if x.justKind == .element { return true }; s = x.justPreviousSibling }
        return false
    }
    let others = kids.filter { !(replacing && $0 === child) }
    var bad = false
    switch nk {
    case .documentFragment:
        let fk = justDOMChildren(node)
        let ec = elementCount(fk)
        if ec > 1 || fk.contains(where: { $0.justKind == .text }) { bad = true }
        else if ec == 1 {
            if elementCount(others) > 0 { bad = true }
            else if let c = child, (replacing ? doctypeFollows(c) : (c.justKind == .documentType || doctypeFollows(c))) { bad = true }
        }
    case .element:
        if elementCount(others) > 0 { bad = true }
        else if let c = child, (replacing ? doctypeFollows(c) : (c.justKind == .documentType || doctypeFollows(c))) { bad = true }
    case .documentType:
        if others.contains(where: { $0.justKind == .documentType }) { bad = true }
        else if let c = child { if elementPrecedes(c) { bad = true } }
        else if elementCount(kids) > 0 { bad = true }
    default: break
    }
    if bad { justThrowDOMException(h, "HierarchyRequestError", justDOMTextHierarchy); return false }
    return true
}

// MARK: - Primitive steps

/// Removes `node` from its parent (no checks).
nonisolated func justDOMRemove(_ h: JustHeapPtr, _ node: JustHostNode) {
    guard let p = node.justParent else { return }
    let wasConnected = justCustomElementsDefined(h) && justDOMRoot(node, composed: true).justKind == .document
    justInlineStyleWillRemove(h, node)
    let observations = justHostMutationsIfAny(h)
    let previous = observations == nil ? nil : node.justPreviousSibling
    let next = observations == nil ? nil : node.justNextSibling
    observations?.willRemove(h, node, from: p)
    justDOMLiveWillRemove(h, node, p)
    p.justRemoveChild(node)
    justDOMMutated(h, .childList, p, removed: observations == nil ? [] : [node], previous: previous, next: next)
    if wasConnected { justCustomDisconnected(h, node) }
}

/// Inserts `node` (a fragment's children when it is a fragment) into `parent` before `child` (no checks).
nonisolated func justDOMInsert(_ h: JustHeapPtr, _ node: JustHostNode, into parent: JustHostNode, before child: JustHostNode?,
                              replacing removed: [JustHostNode] = []) {
    justCustomReactions(h) {
        justDOMInsertWithReactions(h, node, into: parent, before: child, replacing: removed)
    }
}

private nonisolated func justDOMInsertWithReactions(_ h: JustHeapPtr, _ node: JustHostNode, into parent: JustHostNode,
                                                   before child: JustHostNode?, replacing removed: [JustHostNode]) {
    let observations = justHostMutationsIfAny(h)
    let nodes: [JustHostNode]
    if node.justKind == .documentFragment {
        nodes = justDOMChildren(node)
        for n in nodes {
            observations?.willRemove(h, n, from: node)
            justDOMLiveWillRemove(h, n, node); node.justRemoveChild(n)
        }
        if !nodes.isEmpty { justDOMMutated(h, .childList, node, removed: nodes) }
    } else {
        if node.justParent != nil { justDOMRemove(h, node) }
        nodes = [node]
    }
    let previous = observations == nil ? nil : (child == nil ? parent.justLastChild : child?.justPreviousSibling)
    let doc = justDOMDocumentOf(parent)
    for n in nodes {
        if let d = doc { justDOMAdopt(h, n, into: d) }
        parent.justInsertChild(n, before: child)
        justDOMLiveDidInsert(h, n)
        justCustomConnected(h, n)
    }
    justDOMMutated(h, .childList, parent, added: nodes, removed: removed, previous: previous, next: child)
    if let scripts = justScriptRegistryIfAny(h) { justScriptPostConnection(h, scripts, nodes) }
}

/// DOM "pre-insert": returns the inserted node's wrapper (owned) or .exception.
nonisolated func justDOMPreInsert(_ h: JustHeapPtr, _ method: String, _ node: JustHostNode, _ parent: JustHostNode, _ child: JustHostNode?) -> JustValue {
    guard justDOMEnsureValidity(h, method, node: node, parent: parent, child: child, replacing: false) else { return .exception }
    var ref = child
    if ref === node { ref = node.justNextSibling }
    justDOMInsert(h, node, into: parent, before: ref)
    return justDOMWrap(h, node)
}

/// DOM "replace a child".
nonisolated func justDOMReplace(_ h: JustHeapPtr, _ child: JustHostNode, with node: JustHostNode, in parent: JustHostNode) -> JustValue {
    guard justDOMEnsureValidity(h, "replaceChild", node: node, parent: parent, child: child, replacing: true) else { return .exception }
    return justCustomReactions(h) {
        var ref = child.justNextSibling
        if ref === node { ref = node.justNextSibling }
        if child.justParent != nil, child !== node {
            let wasConnected = justCustomElementsDefined(h) && justDOMRoot(child, composed: true).justKind == .document
            justInlineStyleWillRemove(h, child)
            justHostMutationsIfAny(h)?.willRemove(h, child, from: parent)
            justDOMLiveWillRemove(h, child, parent)
            parent.justRemoveChild(child)
            justDOMMutated(h, .childList, parent)
            if wasConnected { justCustomDisconnected(h, child) }
        }
        if child !== node { justDOMInsert(h, node, into: parent, before: ref, replacing: [child]) }
        return justDOMWrap(h, child)
    }
}

/// DOM "replace all" with `node` (nil = remove every child).
nonisolated func justDOMReplaceAll(_ h: JustHeapPtr, _ node: JustHostNode?, in parent: JustHostNode) {
    justCustomReactions(h) {
        let kids = justDOMChildren(parent)
        let wasConnected = justCustomElementsDefined(h) && justDOMRoot(parent, composed: true).justKind == .document
        for k in kids {
            justInlineStyleWillRemove(h, k)
            justHostMutationsIfAny(h)?.willRemove(h, k, from: parent)
            justDOMLiveWillRemove(h, k, parent); parent.justRemoveChild(k)
            if wasConnected { justCustomDisconnected(h, k) }
        }
        if !kids.isEmpty { justDOMMutated(h, .childList, parent, removed: node == nil ? kids : []) }
        if let n = node { justDOMInsert(h, n, into: parent, before: nil, replacing: kids) }
    }
}

// MARK: - (Node or DOMString)... arguments

/// DOM "convert nodes into a node": one node, or a new fragment holding them. nil = exception pending.
nonisolated func justDOMConvertNodes(_ h: JustHeapPtr, _ list: JustValueList, document: JustHostNode) -> JustHostNode?? {
    var nodes: [JustHostNode] = []
    for i in 0..<list.count {
        let v = list.ptr![i]
        if let n = justDOMHostNode(h, v) { nodes.append(n); continue }
        let s = justToSwiftString(h, v) ?? ""
        guard let t = document.justCreateText(s) else {
            justThrowDOMException(h, "NotSupportedError", nil); return nil
        }
        nodes.append(t)
    }
    if nodes.isEmpty { return .some(nil) }
    if nodes.count == 1 { return .some(nodes[0]) }
    guard let frag = document.justCreateFragment() else { justThrowDOMException(h, "NotSupportedError", nil); return nil }
    for n in nodes {
        if n.justParent != nil { justDOMRemove(h, n) }
        justDOMAdopt(h, n, into: document)
        frag.justInsertChild(n, before: nil)
        justDOMLiveDidInsert(h, n)
    }
    return .some(frag)
}

/// ParentNode.prepend / append / replaceChildren (`mode` 0 / 1 / 2).
nonisolated func justDOMParentNodeOp(_ h: JustHeapPtr, _ self_: UnsafeMutablePointer<JustObject>, _ list: JustValueList, mode: Int) {
    guard let parent = justDOMNodeOf(self_), let doc = justDOMDocumentOf(parent) else { return }
    guard let conv = justDOMConvertNodes(h, list, document: doc) else { return }
    let method = mode == 0 ? "prepend" : mode == 1 ? "append" : "replaceChildren"
    switch mode {
    case 2:
        if let n = conv, !justDOMEnsureValidity(h, method, node: n, parent: parent, child: nil, replacing: false) { return }
        justDOMReplaceAll(h, conv, in: parent)
    default:
        guard let n = conv else { return }
        let ref = mode == 0 ? parent.justFirstChild : nil
        let r = justDOMPreInsert(h, method, n, parent, ref)
        justFree(h, r)
    }
}

/// ChildNode.before / after / replaceWith (`mode` 0 / 1 / 2).
nonisolated func justDOMChildNodeOp(_ h: JustHeapPtr, _ self_: UnsafeMutablePointer<JustObject>, _ list: JustValueList, mode: Int) {
    guard let node = justDOMNodeOf(self_), let parent = node.justParent, let doc = justDOMDocumentOf(parent) else { return }
    var inList = Set<ObjectIdentifier>()
    for i in 0..<list.count { if let n = justDOMHostNode(h, list.ptr![i]) { inList.insert(ObjectIdentifier(n)) } }
    // viable previous / next sibling: the first one not in `nodes`
    var prev = node.justPreviousSibling
    while let p = prev, inList.contains(ObjectIdentifier(p)) { prev = p.justPreviousSibling }
    var next = node.justNextSibling
    while let n = next, inList.contains(ObjectIdentifier(n)) { next = n.justNextSibling }
    guard let conv = justDOMConvertNodes(h, list, document: doc) else { return }
    switch mode {
    case 0:
        guard let n = conv else { return }
        let ref = prev == nil ? parent.justFirstChild : prev!.justNextSibling
        justFree(h, justDOMPreInsert(h, "before", n, parent, ref))
    case 1:
        guard let n = conv else { return }
        justFree(h, justDOMPreInsert(h, "after", n, parent, next))
    default:
        if node.justParent === parent {
            if let n = conv { justFree(h, justDOMReplace(h, node, with: n, in: parent)) } else { justDOMRemove(h, node) }
        } else if let n = conv {
            justFree(h, justDOMPreInsert(h, "replaceWith", n, parent, next))
        }
    }
}
