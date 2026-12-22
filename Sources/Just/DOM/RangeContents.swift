// DOM/RangeContents.swift — DOM-25: the Range content algorithms of the DOM Standard §5.5 (delete / extract / clone
// the contents, insert, surround, stringifier) and DOM Parsing's createContextualFragment, over the host tree. Every
// tree / data change goes through the DOM-19 primitives (CoreTree.swift / CoreNode.swift), so live ranges (this one
// included) are updated by the same hooks as any other mutation; the final "set start and end" steps run last.

import Foundation

// MARK: - Containment

/// DOM "contained": node's root is the range's root, (node, 0) after start and (node, length) before end.
nonisolated func justDOMRangeContains(_ r: JustAbstractRangeImpl, _ n: JustHostNode) -> Bool {
    justDOMBPCompare(n, 0, r.sc, r.so) > 0 && justDOMBPCompare(n, justDOMNodeLength(n), r.ec, r.eo) < 0
}
/// DOM "partially contained": an inclusive ancestor of the start node but not the end node, or vice versa.
nonisolated func justDOMRangePartial(_ r: JustAbstractRangeImpl, _ n: JustHostNode) -> Bool {
    justDOMIsInclusiveAncestor(n, of: r.sc) != justDOMIsInclusiveAncestor(n, of: r.ec)
}

nonisolated func justDOMSubstring(_ n: JustHostNode, _ from: Int, _ count: Int) -> String {
    let u = Array(n.justData.utf16)
    let a = min(from, u.count), b = min(u.count, a + max(0, count))
    return String(decoding: u[a..<b], as: UTF16.self)
}

/// A non-live range (the "subrange" of extract / clone).
nonisolated final class JustDOMTempRange: JustAbstractRangeImpl {}

// MARK: - Stringifier

nonisolated func justDOMRangeText(_ r: JustAbstractRangeImpl) -> String {
    if r.sc === r.ec && justDOMIsTextNode(r.sc) { return justDOMSubstring(r.sc, r.so, r.eo - r.so) }
    var s = ""
    if justDOMIsTextNode(r.sc) { s += justDOMSubstring(r.sc, r.so, Int.max / 2) }
    let ca = justDOMCommonAncestor(r.sc, r.ec)
    justDOMForEachDescendant(ca) { n in
        if justDOMIsTextNode(n) && justDOMRangeContains(r, n) { s += n.justData }
    }
    if justDOMIsTextNode(r.ec) { s += justDOMSubstring(r.ec, 0, r.eo) }
    return s
}
nonisolated func justImpl_Range_toString(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justDOMRangeText(justDOMRangeOf(p0)))
}

// MARK: - Helpers

nonisolated func justDOMAppend(_ h: JustHeapPtr, _ node: JustHostNode, to parent: JustHostNode) {
    justDOMInsert(h, node, into: parent, before: nil)
}

/// The (node, offset) where the range collapses after delete / extract (steps 10 / 5 of the algorithms).
nonisolated func justDOMRangeNewPoint(_ osn: JustHostNode, _ oso: Int, _ oen: JustHostNode) -> (JustHostNode, Int) {
    if justDOMIsInclusiveAncestor(osn, of: oen) { return (osn, oso) }
    var ref = osn
    while let p = ref.justParent, !justDOMIsInclusiveAncestor(p, of: oen) { ref = p }
    return (ref.justParent ?? ref, justDOMIndex(ref) + 1)
}

/// first / last partially contained child and the contained children of the common ancestor.
nonisolated func justDOMRangeChildren(_ r: JustAbstractRangeImpl) -> (JustHostNode, JustHostNode?, JustHostNode?, [JustHostNode]) {
    let ca = justDOMCommonAncestor(r.sc, r.ec)
    let kids = justDOMChildren(ca)
    var first: JustHostNode? = nil, last: JustHostNode? = nil
    if !justDOMIsInclusiveAncestor(r.sc, of: r.ec) { first = kids.first { justDOMRangePartial(r, $0) } }
    if !justDOMIsInclusiveAncestor(r.ec, of: r.sc) { last = kids.last { justDOMRangePartial(r, $0) } }
    let contained = kids.filter { justDOMRangeContains(r, $0) }
    return (ca, first, last, contained)
}

// MARK: - Delete

nonisolated func justDOMRangeDelete(_ h: JustHeapPtr, _ r: JustRangeImpl) {
    if r.collapsed { return }
    let osn = r.sc, oso = r.so, oen = r.ec, oeo = r.eo
    if osn === oen && justDOMIsCharacterData(osn.justKind) {
        _ = justDOMReplaceData(h, osn, UInt32(oso), UInt32(oeo - oso), "")
        return
    }
    var remove: [JustHostNode] = []
    let ca = justDOMCommonAncestor(osn, oen)
    justDOMForEachDescendant(ca) { n in
        guard justDOMRangeContains(r, n) else { return }
        if let p = n.justParent, justDOMRangeContains(r, p) { return }
        remove.append(n)
    }
    let (nn, no) = justDOMRangeNewPoint(osn, oso, oen)
    if justDOMIsCharacterData(osn.justKind) {
        _ = justDOMReplaceData(h, osn, UInt32(oso), UInt32(justDOMNodeLength(osn) - oso), "")
    }
    for n in remove { justDOMRemove(h, n) }
    if justDOMIsCharacterData(oen.justKind) { _ = justDOMReplaceData(h, oen, 0, UInt32(oeo), "") }
    r.setBoth(nn, no)
}
nonisolated func justImpl_Range_deleteContents(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    justDOMRangeDelete(h, justDOMRangeOf(p0))
}

// MARK: - Extract / clone

/// DOM "extract" (`clone == false`) and "clone the contents" (`clone == true`). nil = exception pending.
/// `live` is set when extracting a real range (its boundary points are set at the end).
nonisolated func justDOMRangeExtract(_ h: JustHeapPtr, _ r: JustAbstractRangeImpl, clone: Bool, live: JustRangeImpl?) -> JustHostNode? {
    guard let doc = justDOMDocumentOf(r.sc), let frag = doc.justCreateFragment() else {
        justThrowDOMException(h, "NotSupportedError", nil); return nil
    }
    if r.collapsed { return frag }
    let osn = r.sc, oso = r.so, oen = r.ec, oeo = r.eo
    if osn === oen && justDOMIsCharacterData(osn.justKind) {
        guard let c = justDOMClone(h, osn, document: nil, deep: false) else { return nil }
        c.justData = justDOMSubstring(osn, oso, oeo - oso)
        justDOMAppend(h, c, to: frag)
        if !clone { _ = justDOMReplaceData(h, osn, UInt32(oso), UInt32(oeo - oso), "") }
        return frag
    }
    let (_, first, last, contained) = justDOMRangeChildren(r)
    if contained.contains(where: { $0.justKind == .documentType }) {
        justThrowDOMException(h, "HierarchyRequestError", justDOMTextHierarchy); return nil
    }
    let newPoint = clone ? nil : Optional(justDOMRangeNewPoint(osn, oso, oen))
    if let f = first {
        if justDOMIsCharacterData(f.justKind) {
            guard let c = justDOMClone(h, osn, document: nil, deep: false) else { return nil }
            let len = justDOMNodeLength(osn)
            c.justData = justDOMSubstring(osn, oso, len - oso)
            justDOMAppend(h, c, to: frag)
            if !clone { _ = justDOMReplaceData(h, osn, UInt32(oso), UInt32(len - oso), "") }
        } else {
            guard let c = justDOMClone(h, f, document: nil, deep: false) else { return nil }
            justDOMAppend(h, c, to: frag)
            let sub = JustDOMTempRange(osn, oso, f, justDOMNodeLength(f))
            guard let sf = justDOMRangeExtract(h, sub, clone: clone, live: nil) else { return nil }
            justDOMAppend(h, sf, to: c)
        }
    }
    for k in contained {
        if clone {
            guard let c = justDOMClone(h, k, document: nil, deep: true) else { return nil }
            justDOMAppend(h, c, to: frag)
        } else {
            justDOMAppend(h, k, to: frag)
        }
    }
    if let l = last {
        if justDOMIsCharacterData(l.justKind) {
            guard let c = justDOMClone(h, oen, document: nil, deep: false) else { return nil }
            c.justData = justDOMSubstring(oen, 0, oeo)
            justDOMAppend(h, c, to: frag)
            if !clone { _ = justDOMReplaceData(h, oen, 0, UInt32(oeo), "") }
        } else {
            guard let c = justDOMClone(h, l, document: nil, deep: false) else { return nil }
            justDOMAppend(h, c, to: frag)
            let sub = JustDOMTempRange(l, 0, oen, oeo)
            guard let sf = justDOMRangeExtract(h, sub, clone: clone, live: nil) else { return nil }
            justDOMAppend(h, sf, to: c)
        }
    }
    if let r = live, let (nn, no) = newPoint { r.setBoth(nn, no) }
    return frag
}
nonisolated func justImpl_Range_extractContents(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justDOMRangeOf(p0)
    guard let f = justDOMRangeExtract(h, r, clone: false, live: r) else { return .exception }
    return justDOMWrap(h, f)
}
nonisolated func justImpl_Range_cloneContents(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let f = justDOMRangeExtract(h, justDOMRangeOf(p0), clone: true, live: nil) else { return .exception }
    return justDOMWrap(h, f)
}

// MARK: - Insert / surround

/// DOM "insert" a node into a range. false = exception pending.
nonisolated func justDOMRangeInsert(_ h: JustHeapPtr, _ r: JustRangeImpl, _ node: JustHostNode) -> Bool {
    let sk = r.sc.justKind
    if sk == .processingInstruction || sk == .comment || (justDOMIsTextNode(r.sc) && r.sc.justParent == nil) || r.sc === node {
        justThrowDOMException(h, "HierarchyRequestError", justDOMTextHierarchy); return false
    }
    var ref: JustHostNode? = justDOMIsTextNode(r.sc) ? r.sc : justDOMChildAt(r.sc, r.so)
    let parent: JustHostNode = ref?.justParent ?? r.sc
    guard justDOMEnsureValidity(h, "insertNode", node: node, parent: parent, child: ref, replacing: false) else { return false }
    if justDOMIsTextNode(r.sc) {
        guard let t = justDOMSplitText(h, r.sc, r.so) else { return false }
        ref = t
    }
    if let x = ref, x === node { ref = x.justNextSibling }
    if node.justParent != nil { justDOMRemove(h, node) }
    var newOffset = ref.map { justDOMIndex($0) } ?? justDOMNodeLength(parent)
    newOffset += node.justKind == .documentFragment ? justDOMNodeLength(node) : 1
    let v = justDOMPreInsert(h, "insertNode", node, parent, ref)
    if v.isException { return false }
    justFree(h, v)
    if r.collapsed { r.ec = parent; r.eo = newOffset }
    return true
}
nonisolated func justImpl_Range_insertNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    _ = justDOMRangeInsert(h, justDOMRangeOf(p0), justDOMN(p1))
}
nonisolated func justImpl_Range_surroundContents(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    let r = justDOMRangeOf(p0), np = justDOMN(p1)
    // a non-Text node partially contained -> InvalidStateError
    var bad = false
    var a: JustHostNode? = r.sc
    while let x = a { if !justDOMIsTextNode(x) && justDOMRangePartial(r, x) { bad = true }; a = x.justParent }
    a = r.ec
    while let x = a { if !justDOMIsTextNode(x) && justDOMRangePartial(r, x) { bad = true }; a = x.justParent }
    if bad { justThrowDOMException(h, "InvalidStateError", nil); return }
    let k = np.justKind
    if k == .document || k == .documentType || k == .documentFragment { justThrowDOMException(h, "InvalidNodeTypeError", nil); return }
    guard let frag = justDOMRangeExtract(h, r, clone: false, live: r) else { return }
    if np.justFirstChild != nil { justDOMReplaceAll(h, nil, in: np) }
    guard justDOMRangeInsert(h, r, np) else { return }
    justDOMAppend(h, frag, to: np)
    // select newParent
    guard let parent = np.justParent else { return }
    let i = justDOMIndex(np)
    r.sc = parent; r.so = i; r.ec = parent; r.eo = i + 1
}

// MARK: - createContextualFragment (DOM Parsing; the app polyfill's context rules)

nonisolated func justImpl_Range_createContextualFragment(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    let r = justDOMRangeOf(p0)
    let start = r.sc
    var el: JustHostNode? = start.justKind == .element ? start : start.justParent
    if let e = el, e.justKind != .element { el = nil }
    guard let doc = justDOMDocumentOf(start) else { return justThrowDOMException(h, "NotSupportedError", nil) }
    // no element, or an HTML <html>: parse as <body> (the document context does that in justDOMParseFragment)
    var context: JustHostNode = doc
    if let e = el, !(justDOMIsHTML(e) && e.justLocalName.lowercased() == "html") { context = e }
    guard let nodes = justDOMParseFragment(h, justDOMStr(h, p1), context: context) else { return .exception }
    guard let frag = doc.justCreateFragment() else { return justThrowDOMException(h, "NotSupportedError", nil) }
    for n in nodes { frag.justInsertChild(n, before: nil) }
    return justDOMWrap(h, frag)
}
