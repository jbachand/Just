// DOM/TreeWalker.swift — DOM-25: NodeIterator and TreeWalker (DOM §6) over the host tree, ported from the app's
// JS polyfill (JSScriptEngine.swift, "document.createTreeWalker / createNodeIterator": the spec's traversal
// algorithms, `currentNode` settable, the full whatToShow mask, function or {acceptNode} filters, re-entrant filter
// calls throw InvalidStateError "Recursive traversal") as native WebIDL interfaces. NodeIterators are registered in
// the page's live state and run the "pre-removing steps" from `justDOMLiveWillRemove` (DOM/Range.swift), which the
// polyfill did not track.

import Foundation

/// Shared by both: root, whatToShow, filter (owned, traced), the active flag.
nonisolated class JustTraversalImpl: JustWrapperImpl {
    final let root: JustHostNode
    final let whatToShow: UInt32
    final var filter: JustValue
    final var active = false
    init(_ root: JustHostNode, _ what: UInt32, _ filter: JustValue) { self.root = root; whatToShow = what; self.filter = filter }
    override func release(_ h: JustHeapPtr) { let f = filter; filter = .null; justFree(h, f) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, filter) }
}

nonisolated let justDOMFilterAccept: UInt16 = 1, justDOMFilterReject: UInt16 = 2, justDOMFilterSkip: UInt16 = 3

/// DOM "filter": nil with an exception pending.
nonisolated func justDOMTraversalFilter(_ h: JustHeapPtr, _ t: JustTraversalImpl, _ node: JustHostNode) -> UInt16? {
    if t.active { justThrowDOMException(h, "InvalidStateError", "Recursive traversal"); return nil }
    let bit = Int(node.justKind.rawValue) - 1
    if (t.whatToShow >> UInt32(bit)) & 1 == 0 { return justDOMFilterSkip }
    if !t.filter.isObj { return justDOMFilterAccept }
    var arg = justDOMWrap(h, node)
    if arg.isException { return nil }
    defer { justFree(h, arg) }
    t.active = true
    let f = justDupped(t.filter)                     // the call may not drop it, but keep it alive regardless
    let r = withUnsafePointer(to: &arg) { justIDLCallUserObjectOperation(h, f, "acceptNode", UnsafeBufferPointer(start: $0, count: 1)) }
    justFree(h, f)
    t.active = false
    if r.isException { return nil }
    defer { justFree(h, r) }
    return justIDLToUnsignedShort(h, r)
}

nonisolated func justDOMNewTraversal(_ h: JustHeapPtr, _ iface: StaticString, _ impl: JustTraversalImpl) -> JustValue {
    justImplNewWrapper(h, iface, impl)
}

// MARK: - NodeIterator

nonisolated final class JustNodeIteratorImpl: JustTraversalImpl {
    var reference: JustHostNode
    var pointerBefore = true
    weak var state: JustDOMLiveState?
    override init(_ root: JustHostNode, _ what: UInt32, _ filter: JustValue) {
        reference = root
        super.init(root, what, filter)
    }
    override func finalized(_ h: JustHeapPtr) { state?.remove(self) }

    /// DOM §6.1 NodeIterator pre-removing steps.
    func preRemove(_ toBeRemoved: JustHostNode) {
        if !justDOMIsInclusiveAncestor(toBeRemoved, of: reference) || toBeRemoved === root { return }
        if pointerBefore {
            var n: JustHostNode? = toBeRemoved
            while let x = n, x !== root {
                if let s = x.justNextSibling {
                    if justDOMIsInclusiveAncestor(root, of: s) { reference = s; return }
                    break
                }
                n = x.justParent
            }
            pointerBefore = false
        }
        if var p = toBeRemoved.justPreviousSibling {
            while let l = p.justLastChild { p = l }
            reference = p
        } else if let parent = toBeRemoved.justParent {
            reference = parent
        }
    }
}

nonisolated func justImpl_Document_createNodeIterator(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32, _ p3: JustValue) -> JustValue {
    let it = JustNodeIteratorImpl(justDOMN(p1), p2, justDupped(p3))
    let v = justDOMNewTraversal(h, "NodeIterator", it)
    if v.isException { return v }
    let l = justDOMLive(h)
    it.state = l
    l.add(it)
    return v
}

@inline(__always) nonisolated func justDOMIterOf(_ o: UnsafeMutablePointer<JustObject>) -> JustNodeIteratorImpl { justImplOf(o, JustNodeIteratorImpl.self) }

nonisolated func justImpl_NodeIterator_get_root(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrap(h, justDOMIterOf(p0).root) }
nonisolated func justImpl_NodeIterator_get_referenceNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrap(h, justDOMIterOf(p0).reference) }
nonisolated func justImpl_NodeIterator_get_pointerBeforeReferenceNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { justDOMIterOf(p0).pointerBefore }
nonisolated func justImpl_NodeIterator_get_whatToShow(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justDOMIterOf(p0).whatToShow }
nonisolated func justImpl_NodeIterator_get_filter(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(justDOMIterOf(p0).filter) }
nonisolated func justImpl_NodeIterator_detach(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}

/// The node following `node` in tree order within `root` (nil past the end).
nonisolated func justDOMFollowing(_ node: JustHostNode, _ root: JustHostNode) -> JustHostNode? {
    if let f = node.justFirstChild { return f }
    var n: JustHostNode? = node
    while let x = n, x !== root {
        if let s = x.justNextSibling { return s }
        n = x.justParent
    }
    return nil
}
/// The node preceding `node` in tree order within `root`.
nonisolated func justDOMPreceding(_ node: JustHostNode, _ root: JustHostNode) -> JustHostNode? {
    if node === root { return nil }
    guard var p = node.justPreviousSibling else { return node.justParent }
    while let l = p.justLastChild { p = l }
    return p
}

nonisolated func justDOMIterTraverse(_ h: JustHeapPtr, _ it: JustNodeIteratorImpl, next: Bool) -> JustValue {
    var node = it.reference
    var before = it.pointerBefore
    while true {
        if next {
            if !before { guard let n = justDOMFollowing(node, it.root) else { return .null }; node = n } else { before = false }
        } else {
            if before { guard let n = justDOMPreceding(node, it.root) else { return .null }; node = n } else { before = true }
        }
        guard let r = justDOMTraversalFilter(h, it, node) else { return .exception }
        if r == justDOMFilterAccept { break }
    }
    it.reference = node; it.pointerBefore = before
    return justDOMWrap(h, node)
}
nonisolated func justImpl_NodeIterator_nextNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMIterTraverse(h, justDOMIterOf(p0), next: true) }
nonisolated func justImpl_NodeIterator_previousNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMIterTraverse(h, justDOMIterOf(p0), next: false) }

// MARK: - TreeWalker

nonisolated final class JustTreeWalkerImpl: JustTraversalImpl {
    var current: JustHostNode
    override init(_ root: JustHostNode, _ what: UInt32, _ filter: JustValue) {
        current = root
        super.init(root, what, filter)
    }
}

nonisolated func justImpl_Document_createTreeWalker(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32, _ p3: JustValue) -> JustValue {
    justDOMNewTraversal(h, "TreeWalker", JustTreeWalkerImpl(justDOMN(p1), p2, justDupped(p3)))
}

@inline(__always) nonisolated func justDOMWalkerOf(_ o: UnsafeMutablePointer<JustObject>) -> JustTreeWalkerImpl { justImplOf(o, JustTreeWalkerImpl.self) }

nonisolated func justImpl_TreeWalker_get_root(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrap(h, justDOMWalkerOf(p0).root) }
nonisolated func justImpl_TreeWalker_get_whatToShow(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justDOMWalkerOf(p0).whatToShow }
nonisolated func justImpl_TreeWalker_get_filter(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(justDOMWalkerOf(p0).filter) }
nonisolated func justImpl_TreeWalker_get_currentNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWrap(h, justDOMWalkerOf(p0).current) }
nonisolated func justImpl_TreeWalker_set_currentNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    justDOMWalkerOf(p0).current = justDOMN(p1)
}

/// Accept `node`: it becomes the current node; returns its wrapper.
@inline(__always) nonisolated func justDOMWalkerAccept(_ h: JustHeapPtr, _ w: JustTreeWalkerImpl, _ node: JustHostNode) -> JustValue {
    w.current = node
    return justDOMWrap(h, node)
}

nonisolated func justImpl_TreeWalker_parentNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let w = justDOMWalkerOf(p0)
    var node: JustHostNode? = w.current
    while let n = node, n !== w.root {
        node = n.justParent
        if let p = node {
            guard let r = justDOMTraversalFilter(h, w, p) else { return .exception }
            if r == justDOMFilterAccept { return justDOMWalkerAccept(h, w, p) }
        }
    }
    return .null
}

nonisolated func justDOMWalkerChildren(_ h: JustHeapPtr, _ w: JustTreeWalkerImpl, first: Bool) -> JustValue {
    var node: JustHostNode? = first ? w.current.justFirstChild : w.current.justLastChild
    while let n0 = node {
        var n = n0
        guard let r = justDOMTraversalFilter(h, w, n) else { return .exception }
        if r == justDOMFilterAccept { return justDOMWalkerAccept(h, w, n) }
        if r == justDOMFilterSkip, let c = first ? n.justFirstChild : n.justLastChild { node = c; continue }
        while true {
            if let s = first ? n.justNextSibling : n.justPreviousSibling { node = s; break }
            guard let p = n.justParent, p !== w.root, p !== w.current else { return .null }
            n = p
        }
    }
    return .null
}
nonisolated func justImpl_TreeWalker_firstChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWalkerChildren(h, justDOMWalkerOf(p0), first: true) }
nonisolated func justImpl_TreeWalker_lastChild(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWalkerChildren(h, justDOMWalkerOf(p0), first: false) }

nonisolated func justDOMWalkerSiblings(_ h: JustHeapPtr, _ w: JustTreeWalkerImpl, next: Bool) -> JustValue {
    var node = w.current
    if node === w.root { return .null }
    while true {
        var sibling = next ? node.justNextSibling : node.justPreviousSibling
        while let s = sibling {
            node = s
            guard let r = justDOMTraversalFilter(h, w, node) else { return .exception }
            if r == justDOMFilterAccept { return justDOMWalkerAccept(h, w, node) }
            sibling = next ? node.justFirstChild : node.justLastChild
            if r == justDOMFilterReject || sibling == nil { sibling = next ? node.justNextSibling : node.justPreviousSibling }
        }
        guard let p = node.justParent, p !== w.root else { return .null }
        node = p
        guard let r = justDOMTraversalFilter(h, w, node) else { return .exception }
        if r == justDOMFilterAccept { return .null }
    }
}
nonisolated func justImpl_TreeWalker_previousSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWalkerSiblings(h, justDOMWalkerOf(p0), next: false) }
nonisolated func justImpl_TreeWalker_nextSibling(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDOMWalkerSiblings(h, justDOMWalkerOf(p0), next: true) }

nonisolated func justImpl_TreeWalker_previousNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let w = justDOMWalkerOf(p0)
    var node = w.current
    while node !== w.root {
        var sibling = node.justPreviousSibling
        while let s = sibling {
            node = s
            guard var r = justDOMTraversalFilter(h, w, node) else { return .exception }
            while r != justDOMFilterReject, let l = node.justLastChild {
                node = l
                guard let r2 = justDOMTraversalFilter(h, w, node) else { return .exception }
                r = r2
            }
            if r == justDOMFilterAccept { return justDOMWalkerAccept(h, w, node) }
            sibling = node.justPreviousSibling
        }
        guard node !== w.root, let p = node.justParent else { return .null }
        node = p
        guard let r = justDOMTraversalFilter(h, w, node) else { return .exception }
        if r == justDOMFilterAccept { return justDOMWalkerAccept(h, w, node) }
    }
    return .null
}

nonisolated func justImpl_TreeWalker_nextNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let w = justDOMWalkerOf(p0)
    var node = w.current
    var r = justDOMFilterAccept
    while true {
        while r != justDOMFilterReject, let c = node.justFirstChild {
            node = c
            guard let r2 = justDOMTraversalFilter(h, w, node) else { return .exception }
            r = r2
            if r == justDOMFilterAccept { return justDOMWalkerAccept(h, w, node) }
        }
        var temp: JustHostNode? = node
        var found: JustHostNode? = nil
        while let t = temp {
            if t === w.root { return .null }
            if let s = t.justNextSibling { found = s; break }
            temp = t.justParent
        }
        guard let f = found else { return .null }
        node = f
        guard let r2 = justDOMTraversalFilter(h, w, node) else { return .exception }
        r = r2
        if r == justDOMFilterAccept { return justDOMWalkerAccept(h, w, node) }
    }
}
