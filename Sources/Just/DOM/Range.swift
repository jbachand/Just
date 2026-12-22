// DOM/Range.swift — DOM-25: boundary points, live ranges and the mutation hooks that keep them (and NodeIterators)
// current, plus the AbstractRange / StaticRange / Range impls of Tools/just-idl/Overlay/dom25.idl (the content
// algorithms — delete / extract / clone / insert / surround / stringify — are DOM/RangeContents.swift).
//
// LIVE STATE: `JustDOMPage.live` (one per realm page) lists the realm's live ranges and NodeIterators (weakly; each
// unregisters when its wrapper is finalized) and owns the per-document Selection wrapper (Selection.swift).
//
// MUTATION HOOKS (DOM §4.2.3 / §4.10 / §5.3 / §6.1 "pre-removing steps"): every tree / data change Just makes goes
// through the DOM-19 primitives (DOM/Impl/CoreTree.swift, CoreNode.swift, CoreHost.swift), which call
//   justDOMLiveWillRemove(h, node, parent)   before `parent.justRemoveChild(node)`
//   justDOMLiveDidInsert(h, node)            after `parent.justInsertChild(node, ...)`
//   justDOMLiveReplaceData(h, node, offset, count, newLength)   after a character-data change
// (+ splitText / normalize steps below). A host that changes its tree ITSELF while ranges or iterators may exist
// (parser, editing) reports the same three events through `JustContext.domWillRemove(_:)`, `domDidInsert(_:)`,
// `domDidReplaceData(_:offset:count:newLength:)` (Page/HostDOM.swift contract). With no live range / iterator in the
// realm each hook is one dictionary-free load and a branch.
//
// Error texts: the app's Range polyfill (JSScriptEngine.swift, "document.createRange") where it has one; otherwise
// the DOMException default message.

import Foundation

// MARK: - Live state

nonisolated struct JustDOMWeak<T: AnyObject> {
    weak var v: T?
}

nonisolated final class JustDOMLiveState {
    var ranges: [JustDOMWeak<JustRangeImpl>] = []
    var iterators: [JustDOMWeak<JustNodeIteratorImpl>] = []
    /// The Selection wrapper of the page's document (owned; Selection.swift).
    var selection: JustValue = .undefined
    var selectionDoc: ObjectIdentifier?

    var isEmpty: Bool { ranges.isEmpty && iterators.isEmpty }

    func add(_ r: JustRangeImpl) { ranges.append(JustDOMWeak(v: r)) }
    func remove(_ r: JustRangeImpl) { ranges.removeAll { $0.v == nil || $0.v === r } }
    func add(_ i: JustNodeIteratorImpl) { iterators.append(JustDOMWeak(v: i)) }
    func remove(_ i: JustNodeIteratorImpl) { iterators.removeAll { $0.v == nil || $0.v === i } }
    func liveRanges() -> [JustRangeImpl] { ranges.compactMap { $0.v } }

    func release(_ h: JustHeapPtr) {
        let s = selection
        selection = .undefined; selectionDoc = nil
        justFree(h, s)
    }
}

nonisolated func justDOMLive(_ h: JustHeapPtr) -> JustDOMLiveState {
    let p = justDOMPage(h)
    if let l = p.live { return l }
    let l = JustDOMLiveState(); p.live = l
    return l
}

/// The live state when there is anything to update, else nil (the hooks' fast exit).
@inline(__always) nonisolated func justDOMLiveIfAny(_ h: JustHeapPtr) -> JustDOMLiveState? {
    guard let st = justHostStateIfAny(h.pointee.realm), let p = st.page, let l = p.live, !l.isEmpty else { return nil }
    return l
}

// MARK: - Tree helpers

nonisolated func justDOMIndex(_ n: JustHostNode) -> Int {
    var i = 0
    var c = n.justPreviousSibling
    while let x = c { i += 1; c = x.justPreviousSibling }
    return i
}

/// DOM "length" of a node: 0 for a doctype, the UTF-16 length of character data, else the child count.
nonisolated func justDOMNodeLength(_ n: JustHostNode) -> Int {
    switch n.justKind {
    case .documentType: return 0
    case .text, .cdataSection, .comment, .processingInstruction: return n.justData.utf16.count
    default:
        var k = 0
        var c = n.justFirstChild
        while let x = c { k += 1; c = x.justNextSibling }
        return k
    }
}

nonisolated func justDOMChildAt(_ n: JustHostNode, _ index: Int) -> JustHostNode? {
    var i = 0
    var c = n.justFirstChild
    while let x = c { if i == index { return x }; i += 1; c = x.justNextSibling }
    return nil
}

@inline(__always) nonisolated func justDOMIsTextNode(_ n: JustHostNode) -> Bool { n.justKind == .text || n.justKind == .cdataSection }

/// `a` precedes `b` in tree order (same root; an ancestor precedes its descendants).
nonisolated func justDOMPrecedes(_ a: JustHostNode, _ b: JustHostNode) -> Bool {
    if a === b { return false }
    func chain(_ n: JustHostNode) -> [JustHostNode] {
        var c: [JustHostNode] = []; var x: JustHostNode? = n
        while let y = x { c.append(y); x = y.justParent }
        return c.reversed()
    }
    let ca = chain(a), cb = chain(b)
    var i = 0
    while i < ca.count && i < cb.count && ca[i] === cb[i] { i += 1 }
    if i == ca.count { return true }          // a is an ancestor of b
    if i == cb.count { return false }         // b is an ancestor of a
    if i == 0 { return ObjectIdentifier(ca[0]) < ObjectIdentifier(cb[0]) }   // different roots: stable, arbitrary
    var s = ca[i].justNextSibling
    while let x = s { if x === cb[i] { return true }; s = x.justNextSibling }
    return false
}

/// DOM "position of a boundary point" (A relative to B): -1 before, 0 equal, 1 after. Same root expected.
nonisolated func justDOMBPCompare(_ an: JustHostNode, _ ao: Int, _ bn: JustHostNode, _ bo: Int) -> Int {
    if an === bn { return ao == bo ? 0 : (ao < bo ? -1 : 1) }
    if justDOMPrecedes(bn, an) { return -justDOMBPCompare(bn, bo, an, ao) }
    if justDOMIsInclusiveAncestor(an, of: bn) {
        var child = bn
        while let p = child.justParent, p !== an { child = p }
        if justDOMIndex(child) < ao { return 1 }
    }
    return -1
}

// MARK: - Mutation hooks

/// DOM "removing steps" for live ranges and NodeIterator "pre-removing steps": call BEFORE `parent.justRemoveChild(node)`.
nonisolated func justDOMLiveWillRemove(_ h: JustHeapPtr, _ node: JustHostNode, _ parent: JustHostNode) {
    guard let l = justDOMLiveIfAny(h) else { return }
    for w in l.iterators { if let it = w.v { it.preRemove(node) } }
    let ranges = l.liveRanges()
    if ranges.isEmpty { return }
    let index = justDOMIndex(node)
    for r in ranges {
        if justDOMIsInclusiveAncestor(node, of: r.sc) { r.sc = parent; r.so = index }
        if justDOMIsInclusiveAncestor(node, of: r.ec) { r.ec = parent; r.eo = index }
        if r.sc === parent && r.so > index { r.so -= 1 }
        if r.ec === parent && r.eo > index { r.eo -= 1 }
    }
}

/// DOM "insert" step for live ranges: call AFTER `node` was inserted (one node at a time).
nonisolated func justDOMLiveDidInsert(_ h: JustHeapPtr, _ node: JustHostNode) {
    guard let l = justDOMLiveIfAny(h), let parent = node.justParent else { return }
    let ranges = l.liveRanges()
    if ranges.isEmpty { return }
    let index = justDOMIndex(node)
    for r in ranges {
        if r.sc === parent && r.so > index { r.so += 1 }
        if r.ec === parent && r.eo > index { r.eo += 1 }
    }
}

/// DOM "replace data" step for live ranges: `count` already clamped, `newLength` = UTF-16 length of the inserted data.
nonisolated func justDOMLiveReplaceData(_ h: JustHeapPtr, _ node: JustHostNode, _ offset: Int, _ count: Int, _ newLength: Int) {
    guard let l = justDOMLiveIfAny(h) else { return }
    for r in l.liveRanges() {
        if r.sc === node {
            if r.so > offset && r.so <= offset + count { r.so = offset }
            else if r.so > offset + count { r.so += newLength - count }
        }
        if r.ec === node {
            if r.eo > offset && r.eo <= offset + count { r.eo = offset }
            else if r.eo > offset + count { r.eo += newLength - count }
        }
    }
}

/// splitText step 7.2-7.5: after `newNode` was inserted after `node` in `parent`, before node's data is cut.
nonisolated func justDOMLiveSplitText(_ h: JustHeapPtr, _ node: JustHostNode, _ offset: Int, _ newNode: JustHostNode, _ parent: JustHostNode) {
    guard let l = justDOMLiveIfAny(h) else { return }
    let ranges = l.liveRanges()
    if ranges.isEmpty { return }
    let after = justDOMIndex(node) + 1
    for r in ranges {
        if r.sc === node && r.so > offset { r.sc = newNode; r.so -= offset }
        if r.ec === node && r.eo > offset { r.ec = newNode; r.eo -= offset }
        if r.sc === parent && r.so == after { r.so += 1 }
        if r.ec === parent && r.eo == after { r.eo += 1 }
    }
}

/// normalize step 6.1-6.4: `current` (a following Text sibling) is merged into `node`, whose data so far is `length`.
nonisolated func justDOMLiveMergeText(_ h: JustHeapPtr, _ node: JustHostNode, _ current: JustHostNode, _ length: Int) {
    guard let l = justDOMLiveIfAny(h) else { return }
    let ranges = l.liveRanges()
    if ranges.isEmpty { return }
    let parent = current.justParent
    let idx = justDOMIndex(current)
    for r in ranges {
        if r.sc === current { r.sc = node; r.so += length }
        if r.ec === current { r.ec = node; r.eo += length }
        if let p = parent {
            if r.sc === p && r.so == idx { r.sc = node; r.so = length }
            if r.ec === p && r.eo == idx { r.ec = node; r.eo = length }
        }
    }
}

nonisolated extension JustContext {
    /// The host is about to remove `child` from its parent itself (not through a script call): live ranges and
    /// NodeIterators move their boundary points / reference nodes (DOM-25).
    public func domWillRemove(_ child: JustHostNode) {
        live()
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        if let p = child.justParent { justDOMLiveWillRemove(h, child, p) }
    }
    /// The host inserted `child` itself (call once per inserted node, after the insertion).
    public func domDidInsert(_ child: JustHostNode) {
        live()
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        justDOMLiveDidInsert(h, child)
    }
    /// The host replaced `count` UTF-16 units at `offset` of `node`'s data with `newLength` units, itself.
    public func domDidReplaceData(_ node: JustHostNode, offset: Int, count: Int, newLength: Int) {
        live()
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        justDOMLiveReplaceData(h, node, offset, count, newLength)
    }
}

// MARK: - Range payloads

nonisolated class JustAbstractRangeImpl: JustWrapperImpl {
    final var sc: JustHostNode, so: Int
    final var ec: JustHostNode, eo: Int
    init(_ sc: JustHostNode, _ so: Int, _ ec: JustHostNode, _ eo: Int) {
        self.sc = sc; self.so = so; self.ec = ec; self.eo = eo
    }
    final var collapsed: Bool { sc === ec && so == eo }
}

nonisolated final class JustStaticRangeImpl: JustAbstractRangeImpl {}

nonisolated final class JustRangeImpl: JustAbstractRangeImpl {
    weak var state: JustDOMLiveState?
    override func finalized(_ h: JustHeapPtr) { state?.remove(self) }

    var root: JustHostNode { justDOMRoot(sc) }
    func setBoth(_ n: JustHostNode, _ o: Int) { sc = n; so = o; ec = n; eo = o }
}

/// A new live Range at (node, offset) collapsed (owned wrapper or .exception).
nonisolated func justDOMNewRange(_ h: JustHeapPtr, _ node: JustHostNode, _ offset: Int, newTarget: JustValue = .undefined) -> JustValue {
    let r = JustRangeImpl(node, offset, node, offset)
    let v = justImplNewWrapper(h, "Range", r, newTarget: newTarget)
    if v.isException { return v }
    let l = justDOMLive(h)
    r.state = l
    l.add(r)
    return v
}

@inline(__always) nonisolated func justDOMRangeOf(_ o: UnsafeMutablePointer<JustObject>) -> JustRangeImpl { justImplOf(o, JustRangeImpl.self) }

// MARK: - Errors

nonisolated func justDOMRangeThrowDoctype(_ h: JustHeapPtr, _ iface: String, _ method: String) {
    justThrowDOMException(h, "InvalidNodeTypeError", "Failed to execute '\(method)' on '\(iface)': The node provided is of type 'DocumentType'.")
}
nonisolated func justDOMRangeThrowOffset(_ h: JustHeapPtr, _ iface: String, _ method: String, _ offset: Int) {
    justThrowDOMException(h, "IndexSizeError", "Failed to execute '\(method)' on '\(iface)': The offset \(offset) is larger than the node's length.")
}
nonisolated func justDOMRangeThrowNoParent(_ h: JustHeapPtr, _ method: String) {
    justThrowDOMException(h, "InvalidNodeTypeError", "Failed to execute '\(method)' on 'Range': the given Node has no parent.")
}

/// Doctype / offset checks of "set the start or end" (and the Selection methods). false = thrown.
nonisolated func justDOMCheckBP(_ h: JustHeapPtr, _ node: JustHostNode, _ offset: Int, iface: String, method: String) -> Bool {
    if node.justKind == .documentType { justDOMRangeThrowDoctype(h, iface, method); return false }
    if offset > justDOMNodeLength(node) { justDOMRangeThrowOffset(h, iface, method, offset); return false }
    return true
}

/// DOM "set the start or end" (no checks).
nonisolated func justDOMRangeSet(_ r: JustRangeImpl, _ node: JustHostNode, _ offset: Int, start: Bool) {
    if start {
        if justDOMRoot(node) !== justDOMRoot(r.ec) || justDOMBPCompare(node, offset, r.ec, r.eo) > 0 { r.ec = node; r.eo = offset }
        r.sc = node; r.so = offset
    } else {
        if justDOMRoot(node) !== justDOMRoot(r.sc) || justDOMBPCompare(node, offset, r.sc, r.so) < 0 { r.sc = node; r.so = offset }
        r.ec = node; r.eo = offset
    }
}

nonisolated func justDOMRangeSetChecked(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ node: JustHostNode, _ offset: Int, start: Bool, method: String) {
    guard justDOMCheckBP(h, node, offset, iface: "Range", method: method) else { return }
    justDOMRangeSet(justDOMRangeOf(p0), node, offset, start: start)
}

// MARK: - AbstractRange

@inline(__always) nonisolated func justDOMAbstractRangeOf(_ o: UnsafeMutablePointer<JustObject>) -> JustAbstractRangeImpl {
    justImplOf(o, JustAbstractRangeImpl.self)
}
nonisolated func justImpl_AbstractRange_get_startContainer(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrap(h, justDOMAbstractRangeOf(p0).sc)
}
nonisolated func justImpl_AbstractRange_get_startOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justDOMAbstractRangeOf(p0).so)
}
nonisolated func justImpl_AbstractRange_get_endContainer(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrap(h, justDOMAbstractRangeOf(p0).ec)
}
nonisolated func justImpl_AbstractRange_get_endOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justDOMAbstractRangeOf(p0).eo)
}
nonisolated func justImpl_AbstractRange_get_collapsed(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMAbstractRangeOf(p0).collapsed
}

// MARK: - StaticRange

nonisolated func justImpl_StaticRange_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ p1: JustIDLDict_StaticRangeInit) -> JustValue {
    guard let so = p1.startContainer, let eo = p1.endContainer, let s = justDOMNodeOf(so), let e = justDOMNodeOf(eo) else {
        return JustValue(bits: justIDLThrowIllegalConstructor(h))
    }
    // DOM §5.4: a DocumentType or Attr container is InvalidNodeTypeError.
    if s.justKind == .documentType || e.justKind == .documentType {
        return justThrowDOMException(h, "InvalidNodeTypeError", nil)
    }
    return justImplNewWrapper(h, "StaticRange", JustStaticRangeImpl(s, Int(p1.startOffset), e, Int(p1.endOffset)), newTarget: newTarget)
}

// MARK: - Range

nonisolated func justImpl_Range_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    guard let d = justDOMCurrentDocument(h) else { return justThrowDOMException(h, "NotSupportedError", nil) }
    return justDOMNewRange(h, d, 0, newTarget: newTarget)
}
nonisolated func justImpl_Document_createRange(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewRange(h, justDOMN(p0), 0)
}

nonisolated func justDOMCommonAncestor(_ a: JustHostNode, _ b: JustHostNode) -> JustHostNode {
    var c = a
    while !justDOMIsInclusiveAncestor(c, of: b), let p = c.justParent { c = p }
    return c
}
nonisolated func justImpl_Range_get_commonAncestorContainer(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justDOMRangeOf(p0)
    return justDOMWrap(h, justDOMCommonAncestor(r.sc, r.ec))
}

nonisolated func justImpl_Range_setStart(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32) {
    justDOMRangeSetChecked(h, p0, justDOMN(p1), Int(p2), start: true, method: "setStart")
}
nonisolated func justImpl_Range_setEnd(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32) {
    justDOMRangeSetChecked(h, p0, justDOMN(p1), Int(p2), start: false, method: "setEnd")
}
nonisolated func justDOMRangeSetAround(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, after: Bool, start: Bool, method: String) {
    let n = justDOMN(p1)
    guard let parent = n.justParent else { justDOMRangeThrowNoParent(h, method); return }
    justDOMRangeSetChecked(h, p0, parent, justDOMIndex(n) + (after ? 1 : 0), start: start, method: method)
}
nonisolated func justImpl_Range_setStartBefore(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    justDOMRangeSetAround(h, p0, p1, after: false, start: true, method: "setStartBefore")
}
nonisolated func justImpl_Range_setStartAfter(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    justDOMRangeSetAround(h, p0, p1, after: true, start: true, method: "setStartAfter")
}
nonisolated func justImpl_Range_setEndBefore(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    justDOMRangeSetAround(h, p0, p1, after: false, start: false, method: "setEndBefore")
}
nonisolated func justImpl_Range_setEndAfter(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    justDOMRangeSetAround(h, p0, p1, after: true, start: false, method: "setEndAfter")
}
nonisolated func justImpl_Range_collapse(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Bool) {
    let r = justDOMRangeOf(p0)
    if p1 { r.ec = r.sc; r.eo = r.so } else { r.sc = r.ec; r.so = r.eo }
}
nonisolated func justImpl_Range_selectNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    let n = justDOMN(p1)
    guard let parent = n.justParent else { justDOMRangeThrowNoParent(h, "selectNode"); return }
    let i = justDOMIndex(n)
    let r = justDOMRangeOf(p0)
    r.sc = parent; r.so = i; r.ec = parent; r.eo = i + 1
}
nonisolated func justImpl_Range_selectNodeContents(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    let n = justDOMN(p1)
    if n.justKind == .documentType { justDOMRangeThrowDoctype(h, "Range", "selectNodeContents"); return }
    let r = justDOMRangeOf(p0)
    r.sc = n; r.so = 0; r.ec = n; r.eo = justDOMNodeLength(n)
}
nonisolated func justImpl_Range_compareBoundaryPoints(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt16, _ p2: UnsafeMutablePointer<JustObject>) -> Int16 {
    guard p1 <= 3 else { justThrowDOMException(h, "NotSupportedError", nil); return 0 }
    let r = justDOMRangeOf(p0), s = justDOMRangeOf(p2)
    guard r.root === s.root else { justThrowDOMException(h, "WrongDocumentError", nil); return 0 }
    let (an, ao): (JustHostNode, Int) = (p1 == 0 || p1 == 3) ? (r.sc, r.so) : (r.ec, r.eo)
    let (bn, bo): (JustHostNode, Int) = (p1 == 0 || p1 == 1) ? (s.sc, s.so) : (s.ec, s.eo)
    return Int16(justDOMBPCompare(an, ao, bn, bo))
}
nonisolated func justImpl_Range_cloneRange(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justDOMRangeOf(p0)
    let v = justDOMNewRange(h, r.sc, r.so)
    if v.isException { return v }
    let c = justDOMRangeOf(v.objPtr)
    c.ec = r.ec; c.eo = r.eo
    return v
}
nonisolated func justImpl_Range_detach(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}

nonisolated func justImpl_Range_isPointInRange(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32) -> Bool {
    let r = justDOMRangeOf(p0), n = justDOMN(p1), o = Int(p2)
    if justDOMRoot(n) !== r.root { return false }
    guard justDOMCheckBP(h, n, o, iface: "Range", method: "isPointInRange") else { return false }
    if justDOMBPCompare(n, o, r.sc, r.so) < 0 || justDOMBPCompare(n, o, r.ec, r.eo) > 0 { return false }
    return true
}
nonisolated func justImpl_Range_comparePoint(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32) -> Int16 {
    let r = justDOMRangeOf(p0), n = justDOMN(p1), o = Int(p2)
    if justDOMRoot(n) !== r.root { justThrowDOMException(h, "WrongDocumentError", nil); return 0 }
    guard justDOMCheckBP(h, n, o, iface: "Range", method: "comparePoint") else { return 0 }
    if justDOMBPCompare(n, o, r.sc, r.so) < 0 { return -1 }
    if justDOMBPCompare(n, o, r.ec, r.eo) > 0 { return 1 }
    return 0
}
nonisolated func justImpl_Range_intersectsNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) -> Bool {
    let r = justDOMRangeOf(p0), n = justDOMN(p1)
    if justDOMRoot(n) !== r.root { return false }
    guard let parent = n.justParent else { return true }
    let off = justDOMIndex(n)
    return justDOMBPCompare(parent, off, r.ec, r.eo) < 0 && justDOMBPCompare(parent, off + 1, r.sc, r.so) > 0
}

// MARK: - Geometry (DOM-21's DOMRect / DOMRectList later)

nonisolated func justDOMPlainRect(_ h: JustHeapPtr) -> JustValue {
    let o = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    for k: StaticString in ["x", "y", "width", "height", "top", "right", "bottom", "left"] {
        _ = justDefineValue(h, o.objPtr, justStaticAtom(h, k), .int(0), flags: JP.cwe)
    }
    return o
}
nonisolated func justImpl_Range_getClientRects(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewArray(h, capacity: 0)
}
nonisolated func justImpl_Range_getBoundingClientRect(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMPlainRect(h)
}
