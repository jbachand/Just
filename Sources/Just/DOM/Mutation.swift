// Mutation.swift (DOM-06)
// DOM §4.2.3 mutation algorithms over the node arena: ensure pre-insert validity, pre-insert, insert, replace,
// replace all, pre-remove, remove, adopt. Exact DOMException names (`JustDOMException`). Every change queues its
// MutationObserver records through `JustMutationHub` and calls the embedder hooks (live ranges, node iterators,
// live-collection invalidation, custom-element and focus fixups). The arena primitives underneath do no
// validation (Arena.swift header); this layer is the only one scripts should reach.
//
// Ownership: a function that takes a node never consumes the caller's reference; internally every node that must
// outlive a tree-edge drop is retained and released. A function returning a removed node returns it BORROWED:
// hold your own reference to keep it. `splitText` returns +1 (see MutationOps.swift).

import Foundation

/// Embedder callbacks fired by the algorithms. All optional; they run synchronously inside the algorithm.
nonisolated struct JustMutationHooks {
    /// `node` is about to leave `parent` (live-range and NodeIterator pre-removing steps, focus fixup).
    var willRemove: ((_ node: JustNodeRef, _ parent: JustNodeRef) -> Void)?
    /// `node` (a subtree top) has left `parent`: removal steps (custom element disconnected, details, ...).
    var didRemove: ((_ node: JustNodeRef, _ parent: JustNodeRef) -> Void)?
    /// `count` nodes are about to be inserted into `parent` before `before` (live-range offsets).
    var willInsert: ((_ parent: JustNodeRef, _ before: JustNodeRef?, _ count: Int) -> Void)?
    /// `node` (a subtree top) was inserted into `parent`: insertion steps (connected, scripts, custom elements).
    var didInsert: ((_ node: JustNodeRef, _ parent: JustNodeRef) -> Void)?
    /// `parent`'s child list changed (live HTMLCollection/NodeList invalidation; the arena version also moves).
    var childrenChanged: ((_ parent: JustNodeRef) -> Void)?
    /// An attribute was set (`new` non-nil) or removed (`new` nil); `old` nil when it was added.
    var attributeChanged: ((_ el: JustNodeRef, _ name: UInt32, _ old: JustDOMStr?, _ new: JustDOMStr?) -> Void)?
    /// "Replace data" (live ranges): `offset`, units removed, units added.
    var characterDataReplaced: ((_ node: JustNodeRef, _ offset: Int, _ removed: Int, _ added: Int) -> Void)?
    /// `splitText` created `newNode` from the tail of `node` starting at `offset` (live-range fixups).
    var textSplit: ((_ node: JustNodeRef, _ newNode: JustNodeRef, _ offset: Int) -> Void)?
    /// `normalize` is merging `from` into `into`, whose old length is `offset`, just before `from` is removed.
    var textMerged: ((_ into: JustNodeRef, _ from: JustNodeRef, _ offset: Int) -> Void)?
}

nonisolated enum JustNodeOrString {
    case node(JustNodeRef)
    case string(String)
}

nonisolated final class JustMutator {
    let arena: JustArena
    let hub: JustMutationHub
    var hooks = JustMutationHooks()
    private var inertDocs: [UInt32: JustNodeRef] = [:]      // document index -> its template-contents document (+1)
    private(set) var inertSet = Set<UInt32>()   // DOM-07 reads it (scripting is disabled in inert documents)

    init(arena: JustArena) { self.arena = arena; hub = JustMutationHub(arena: arena) }
    deinit { for d in inertDocs.values { d.release() } }

    // MARK: node documents

    /// The node document: the node itself for a document, else its owner document (nil when none was recorded).
    func nodeDocument(of n: JustNodeRef) -> JustNodeRef? { n.isDocument ? n : n.ownerDocument }

    /// The inert document that owns `<template>` contents for `doc` (a template document owns its own).
    func inertDocument(for doc: JustNodeRef) -> JustNodeRef {
        if inertSet.contains(doc.p.pointee.index) { return doc }
        if let d = inertDocs[doc.p.pointee.index] { return d }
        let d = arena.createDocument()
        inertDocs[doc.p.pointee.index] = d
        inertSet.insert(d.p.pointee.index)
        return d
    }

    /// Whether `a` is a host-including inclusive ancestor of `b` (the parent chain, hopping a shadow root to its host).
    func isHostIncludingInclusiveAncestor(_ a: JustNodeRef, of b: JustNodeRef) -> Bool {
        var c = b
        while true {
            if c == a { return true }
            if let p = c.parent { c = p } else if c.isShadowRoot, let h = c.shadowHost { c = h } else { return false }
        }
    }

    // MARK: validity (DOM §4.2.3 "ensure pre-insertion validity", and its replace variant)

    func ensurePreInsertValidity(_ node: JustNodeRef, parent: JustNodeRef, child: JustNodeRef?, replacing: Bool = false) throws {
        switch parent.type {
        case JustNodeType.element, JustNodeType.document, JustNodeType.fragment, JustNodeType.shadowRoot: break
        default: throw JustDOMException.hierarchy("This node type does not support this method.")
        }
        if isHostIncludingInclusiveAncestor(node, of: parent) { throw JustDOMException.hierarchy("The new child element contains the parent.") }
        if let c = child, c.parent != parent {
            throw JustDOMException.notFound(replacing ? "The node to be replaced is not a child of this node."
                                                      : "The node before which the new node is to be inserted is not a child of this node.")
        }
        switch node.type {
        case JustNodeType.element, JustNodeType.text, JustNodeType.comment, JustNodeType.processingInstruction,
             JustNodeType.doctype, JustNodeType.fragment: break
        default: throw JustDOMException.hierarchy("This node type cannot be inserted into a node.")
        }
        if node.isText && parent.isDocument { throw JustDOMException.hierarchy("Nodes of type 'Text' may not be inserted inside nodes of type 'Document'.") }
        if node.isDocumentType && !parent.isDocument { throw JustDOMException.hierarchy("Nodes of type 'DocumentType' may only be inserted inside nodes of type 'Document'.") }
        guard parent.isDocument else { return }
        func exceptChild(_ n: JustNodeRef) -> Bool { !(replacing && n == child) }
        func elementOK() throws {
            var c = parent.firstChild
            while let x = c { if x.isElement && exceptChild(x) { throw JustDOMException.hierarchy() }; c = x.nextSibling }
            if !replacing, child?.isDocumentType == true { throw JustDOMException.hierarchy() }
            var f = child?.nextSibling
            while let x = f { if x.isDocumentType { throw JustDOMException.hierarchy() }; f = x.nextSibling }
        }
        switch node.type {
        case JustNodeType.fragment:
            var elements = 0
            var c = node.firstChild
            while let x = c {
                if x.isElement { elements += 1 } else if x.isText { throw JustDOMException.hierarchy() }
                c = x.nextSibling
            }
            if elements > 1 { throw JustDOMException.hierarchy() }
            if elements == 1 { try elementOK() }
        case JustNodeType.element: try elementOK()
        case JustNodeType.doctype:
            var c = parent.firstChild
            while let x = c { if x.isDocumentType && exceptChild(x) { throw JustDOMException.hierarchy() }; c = x.nextSibling }
            if let ch = child {
                var p = ch.previousSibling
                while let x = p { if x.isElement { throw JustDOMException.hierarchy() }; p = x.previousSibling }
            } else if parent.firstElementChild() != nil { throw JustDOMException.hierarchy() }
        default: break
        }
    }

    // MARK: adopt (DOM §4.2.3)

    /// `Document.adoptNode`: removes `node` from its parent (with records) and moves its subtree, shadow trees and
    /// template contents into `doc`.
    func adoptNode(_ node: JustNodeRef, into doc: JustNodeRef) throws {
        if node.isDocument { throw JustDOMException.notSupported("The node provided is a document, which may not be adopted.") }
        if node.isShadowRoot { throw JustDOMException.hierarchy("The node provided is a shadow root, which may not be adopted.") }
        adopt(node, into: doc)
    }

    func adopt(_ node: JustNodeRef, into doc: JustNodeRef) {
        node.retain(); defer { node.release() }
        if node.parent != nil { remove(node) }
        var stack: [(JustNodeRef, JustNodeRef)] = [(node, doc)]
        while let (top, d) = stack.popLast() {
            let idx = d.p.pointee.index, gen = UInt16(truncatingIfNeeded: d.p.pointee.gen)
            var n: JustNodeRef? = top
            while let c = n {
                c.p.pointee.ownerDoc = idx; c.p.pointee.ownerDocGen = gen
                if let e = c.ext {
                    if let sr = e.pointee.shadowRoot { stack.append((JustNodeRef(sr), d)) }
                    if let tc = e.pointee.templateContent { stack.append((JustNodeRef(tc), inertDocument(for: d))) }
                }
                n = c.nextInPreOrder(root: top)
            }
        }
    }

    // MARK: pre-insert / insert

    /// "Pre-insert": validates, then inserts `node` into `parent` before `child` (nil = append). A DocumentFragment
    /// contributes its children. Returns `node`.
    @discardableResult
    func preInsert(_ node: JustNodeRef, into parent: JustNodeRef, before child: JustNodeRef?) throws -> JustNodeRef {
        try ensurePreInsertValidity(node, parent: parent, child: child)
        var ref = child
        if ref == node { ref = node.nextSibling }
        _ = insert(node, into: parent, before: ref)
        return node
    }

    /// "Insert": no validity checks (callers did them). Returns the nodes now in the tree (a fragment's children).
    @discardableResult
    func insert(_ node: JustNodeRef, into parent: JustNodeRef, before child: JustNodeRef?, suppress: Bool = false) -> [JustNodeRef] {
        var nodes: [JustNodeRef] = []
        node.retain(); defer { node.release() }
        let doc = nodeDocument(of: parent)
        if node.isFragment {
            var c = node.firstChild
            while let x = c { nodes.append(x.retain()); c = x.nextSibling }
            for x in nodes { remove(x, suppress: true) }
            hub.queueChildList(target: node, added: [], removed: nodes, previous: nil, next: nil)
        } else {
            if let d = doc { adopt(node, into: d) } else if node.parent != nil { remove(node) }
            nodes = [node.retain()]
        }
        defer { for x in nodes { x.release() } }
        guard !nodes.isEmpty else { return [] }
        if node.isFragment, let d = doc { for x in nodes { adopt(x, into: d) } }
        hooks.willInsert?(parent, child, nodes.count)
        let previous = child != nil ? child!.previousSibling : parent.lastChild
        for x in nodes { _ = arena.insertBefore(parent, x, ref: child) }
        hooks.childrenChanged?(parent)
        for x in nodes { hooks.didInsert?(x, parent) }
        if !suppress { hub.queueChildList(target: parent, added: nodes, removed: [], previous: previous, next: child) }
        return nodes
    }

    // MARK: remove

    /// "Remove": takes `node` out of its parent (no-op without one). Adds transient registered observers, then queues
    /// the childList record unless `suppress`.
    func remove(_ node: JustNodeRef, suppress: Bool = false) {
        guard let parent = node.parent else { return }
        node.retain(); defer { node.release() }
        hooks.willRemove?(node, parent)
        let prev = node.previousSibling, next = node.nextSibling
        arena.remove(node)
        hub.addTransientRegistrations(for: node, removedFrom: parent)
        hooks.childrenChanged?(parent)
        hooks.didRemove?(node, parent)
        if !suppress { hub.queueChildList(target: parent, added: [], removed: [node], previous: prev, next: next) }
    }

    /// "Pre-remove" (`removeChild`): NotFoundError unless `child` is a child of `parent`.
    @discardableResult
    func removeChild(_ child: JustNodeRef, from parent: JustNodeRef) throws -> JustNodeRef {
        guard child.parent == parent else { throw JustDOMException.notFound("The node to be removed is not a child of this node.") }
        remove(child)
        return child
    }

    // MARK: replace / replace all

    /// `parent.replaceChild(node, child)`. Returns `child` (borrowed; hold it to keep it alive).
    @discardableResult
    func replaceChild(_ child: JustNodeRef, with node: JustNodeRef, in parent: JustNodeRef) throws -> JustNodeRef {
        try ensurePreInsertValidity(node, parent: parent, child: child, replacing: true)
        node.retain(); child.retain()
        defer { node.release(); child.release() }
        var ref = child.nextSibling
        if ref == node { ref = node.nextSibling }
        let prev = child.previousSibling
        var removed: [JustNodeRef] = []
        if child.parent != nil { removed = [child]; remove(child, suppress: true) }
        let added = insert(node, into: parent, before: ref, suppress: true)
        hub.queueChildList(target: parent, added: added, removed: removed, previous: prev, next: ref)
        return child
    }

    /// "Replace all" with `node` (nil = just empty): one record with every removed and added node.
    /// Callers validate (`ensurePreInsertValidity(node, parent, nil)`) when `node` is user input.
    func replaceAll(with node: JustNodeRef?, in parent: JustNodeRef) {
        node?.retain(); defer { node?.release() }
        if let n = node, let d = nodeDocument(of: parent) { adopt(n, into: d) }
        var removed: [JustNodeRef] = []
        var c = parent.firstChild
        while let x = c { removed.append(x.retain()); c = x.nextSibling }
        defer { for x in removed { x.release() } }
        var added: [JustNodeRef] = []
        if let n = node {
            if n.isFragment {
                var k = n.firstChild
                while let x = k { added.append(x); k = x.nextSibling }
            } else { added = [n] }
        }
        for x in removed { remove(x, suppress: true) }
        if let n = node { _ = insert(n, into: parent, before: nil, suppress: true) }
        if !added.isEmpty || !removed.isEmpty { hub.queueChildList(target: parent, added: added, removed: removed, previous: nil, next: nil) }
    }
}
