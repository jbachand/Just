// DOM/Selection.swift — DOM-25: Selection (Selection API, no UI): one per attached document (`document.getSelection()`
// === `window.getSelection()`), owned by the page's live state (`JustDOMLiveState.selection`). Its range is a live
// Range wrapper the Selection owns (traced), so `getRangeAt(0)` returns the object `addRange` was given. Documents
// without a browsing context (not the page's attached document) have no selection: getSelection returns null.
// WebKit extras: baseNode / baseOffset / extentNode / extentOffset (= anchor / focus), `modify` (no-op: no layout).
// Error texts: the Range ones (DOM/Range.swift) with 'Selection' as the interface; otherwise DOMException defaults.

import Foundation

nonisolated final class JustSelectionImpl: JustWrapperImpl {
    /// The selection's range wrapper (owned) or .null.
    var range: JustValue = .null
    /// 0 = directionless, 1 = forwards, 2 = backwards.
    var direction = 0
    let document: JustHostNode
    init(_ d: JustHostNode) { document = d }

    override func release(_ h: JustHeapPtr) { let r = range; range = .null; justFree(h, r) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, range) }

    var r: JustRangeImpl? { range.isObj ? justDOMRangeOf(range.objPtr) : nil }
    func set(_ h: JustHeapPtr, _ v: JustValue, _ dir: Int) {
        let old = range
        range = v; direction = dir
        justFree(h, old)
    }
    var anchor: (JustHostNode, Int)? {
        guard let r else { return nil }
        return direction == 2 ? (r.ec, r.eo) : (r.sc, r.so)
    }
    var focus: (JustHostNode, Int)? {
        guard let r else { return nil }
        return direction == 2 ? (r.sc, r.so) : (r.ec, r.eo)
    }
}

/// The Selection wrapper of `doc` (owned), null when `doc` is not the page's document.
nonisolated func justDOMSelectionFor(_ h: JustHeapPtr, _ doc: JustHostNode?) -> JustValue {
    guard let d = doc, let pd = justDOMCurrentDocument(h), d === pd else { return .null }
    let l = justDOMLive(h)
    if l.selection.isObj, l.selectionDoc == ObjectIdentifier(d) { return justDupped(l.selection) }
    let v = justImplNewWrapper(h, "Selection", JustSelectionImpl(d))
    if v.isException { return v }
    let old = l.selection
    l.selection = justDupped(v); l.selectionDoc = ObjectIdentifier(d)
    justFree(h, old)
    return v
}
nonisolated func justImpl_Document_getSelection(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMSelectionFor(h, justDOMN(p0))
}
nonisolated func justImpl_Window_getSelection(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMSelectionFor(h, justDOMCurrentDocument(h))
}

@inline(__always) nonisolated func justDOMSelOf(_ o: UnsafeMutablePointer<JustObject>) -> JustSelectionImpl { justImplOf(o, JustSelectionImpl.self) }

/// A new live range (start, end) for the selection; false = exception pending.
nonisolated func justDOMSelSetRange(_ h: JustHeapPtr, _ s: JustSelectionImpl, _ sn: JustHostNode, _ so: Int,
                                    _ en: JustHostNode, _ eo: Int, dir: Int) {
    let v = justDOMNewRange(h, sn, so)
    if v.isException { return }
    let r = justDOMRangeOf(v.objPtr)
    r.ec = en; r.eo = eo
    s.set(h, v, dir)
}

// MARK: - Attributes

nonisolated func justImpl_Selection_get_anchorNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMSelOf(p0).anchor?.0)
}
nonisolated func justImpl_Selection_get_anchorOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justDOMSelOf(p0).anchor?.1 ?? 0)
}
nonisolated func justImpl_Selection_get_focusNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMSelOf(p0).focus?.0)
}
nonisolated func justImpl_Selection_get_focusOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justDOMSelOf(p0).focus?.1 ?? 0)
}
nonisolated func justImpl_Selection_get_baseNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justImpl_Selection_get_anchorNode(h, p0) }
nonisolated func justImpl_Selection_get_baseOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justImpl_Selection_get_anchorOffset(h, p0) }
nonisolated func justImpl_Selection_get_extentNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justImpl_Selection_get_focusNode(h, p0) }
nonisolated func justImpl_Selection_get_extentOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justImpl_Selection_get_focusOffset(h, p0) }
nonisolated func justImpl_Selection_get_isCollapsed(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMSelOf(p0).r?.collapsed ?? true
}
nonisolated func justImpl_Selection_get_rangeCount(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justDOMSelOf(p0).range.isObj ? 1 : 0
}
nonisolated func justImpl_Selection_get_type(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let r = justDOMSelOf(p0).r else { return justNewStringASCII(h, "None") }
    return justNewStringASCII(h, r.collapsed ? "Caret" : "Range")
}
nonisolated func justImpl_Selection_get_direction(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let s = justDOMSelOf(p0)
    guard let r = s.r, !r.collapsed else { return justNewStringASCII(h, "none") }
    return justNewStringASCII(h, s.direction == 2 ? "backward" : s.direction == 1 ? "forward" : "none")
}

// MARK: - Operations

nonisolated func justImpl_Selection_getRangeAt(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UInt32) -> JustValue {
    let s = justDOMSelOf(p0)
    guard p1 == 0, s.range.isObj else {
        return justThrowDOMException(h, "IndexSizeError", "Failed to execute 'getRangeAt' on 'Selection': \(p1) is not a valid index.")
    }
    return justDupped(s.range)
}
nonisolated func justImpl_Selection_addRange(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    let s = justDOMSelOf(p0)
    let r = justDOMRangeOf(p1)
    guard r.root === s.document, !s.range.isObj else { return }
    s.set(h, justDupped(.obj(p1)), 1)
}
nonisolated func justImpl_Selection_removeRange(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    let s = justDOMSelOf(p0)
    guard s.range.isObj, s.range.objPtr == p1 else { justThrowDOMException(h, "NotFoundError", nil); return }
    s.set(h, .null, 0)
}
nonisolated func justImpl_Selection_removeAllRanges(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    justDOMSelOf(p0).set(h, .null, 0)
}
nonisolated func justImpl_Selection_empty(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    justDOMSelOf(p0).set(h, .null, 0)
}
nonisolated func justDOMSelCollapse(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>?, _ p2: UInt32, method: String) {
    let s = justDOMSelOf(p0)
    guard let o = p1 else { s.set(h, .null, 0); return }
    let n = justDOMN(o), off = Int(p2)
    guard justDOMCheckBP(h, n, off, iface: "Selection", method: method) else { return }
    guard justDOMRoot(n) === s.document else { return }
    justDOMSelSetRange(h, s, n, off, n, off, dir: 1)
}
nonisolated func justImpl_Selection_collapse(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>?, _ p2: UInt32) {
    justDOMSelCollapse(h, p0, p1, p2, method: "collapse")
}
nonisolated func justImpl_Selection_setPosition(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>?, _ p2: UInt32) {
    justDOMSelCollapse(h, p0, p1, p2, method: "setPosition")
}
nonisolated func justImpl_Selection_collapseToStart(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    let s = justDOMSelOf(p0)
    guard let r = s.r else { justThrowDOMException(h, "InvalidStateError", nil); return }
    justDOMSelSetRange(h, s, r.sc, r.so, r.sc, r.so, dir: 1)
}
nonisolated func justImpl_Selection_collapseToEnd(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    let s = justDOMSelOf(p0)
    guard let r = s.r else { justThrowDOMException(h, "InvalidStateError", nil); return }
    justDOMSelSetRange(h, s, r.ec, r.eo, r.ec, r.eo, dir: 1)
}
nonisolated func justImpl_Selection_extend(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32) {
    let s = justDOMSelOf(p0)
    let n = justDOMN(p1), off = Int(p2)
    guard justDOMRoot(n) === s.document else { return }
    guard let r = s.r, let (an, ao) = s.anchor else { justThrowDOMException(h, "InvalidStateError", nil); return }
    guard justDOMCheckBP(h, n, off, iface: "Selection", method: "extend") else { return }
    if justDOMRoot(n) !== r.root {
        justDOMSelSetRange(h, s, n, off, n, off, dir: 1)
    } else if justDOMBPCompare(an, ao, n, off) <= 0 {
        justDOMSelSetRange(h, s, an, ao, n, off, dir: 1)
    } else {
        justDOMSelSetRange(h, s, n, off, an, ao, dir: 2)
    }
}
nonisolated func justImpl_Selection_setBaseAndExtent(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: UInt32, _ p3: UnsafeMutablePointer<JustObject>, _ p4: UInt32) {
    let s = justDOMSelOf(p0)
    let an = justDOMN(p1), ao = Int(p2), fn = justDOMN(p3), fo = Int(p4)
    guard justDOMCheckBP(h, an, ao, iface: "Selection", method: "setBaseAndExtent"),
          justDOMCheckBP(h, fn, fo, iface: "Selection", method: "setBaseAndExtent") else { return }
    guard justDOMRoot(an) === s.document, justDOMRoot(fn) === s.document else { return }
    if justDOMBPCompare(fn, fo, an, ao) < 0 {
        justDOMSelSetRange(h, s, fn, fo, an, ao, dir: 2)
    } else {
        justDOMSelSetRange(h, s, an, ao, fn, fo, dir: 1)
    }
}
nonisolated func justImpl_Selection_selectAllChildren(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>) {
    let s = justDOMSelOf(p0)
    let n = justDOMN(p1)
    if n.justKind == .documentType { justDOMRangeThrowDoctype(h, "Selection", "selectAllChildren"); return }
    guard justDOMRoot(n) === s.document else { return }
    justDOMSelSetRange(h, s, n, 0, n, justDOMChildren(n).count, dir: 1)
}
nonisolated func justImpl_Selection_deleteFromDocument(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    if let r = justDOMSelOf(p0).r { justDOMRangeDelete(h, r) }
}
nonisolated func justImpl_Selection_containsNode(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: UnsafeMutablePointer<JustObject>, _ p2: Bool) -> Bool {
    let s = justDOMSelOf(p0)
    let n = justDOMN(p1)
    guard let r = s.r, justDOMRoot(n) === s.document else { return false }
    let len = justDOMNodeLength(n)
    if p2 {
        return justDOMBPCompare(r.sc, r.so, n, len) <= 0 && justDOMBPCompare(r.ec, r.eo, n, 0) >= 0
    }
    return justDOMBPCompare(r.sc, r.so, n, 0) <= 0 && justDOMBPCompare(r.ec, r.eo, n, len) >= 0
}
nonisolated func justImpl_Selection_toString(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let r = justDOMSelOf(p0).r else { return justNewStringASCII(h, "") }
    return justDOMNewStr(h, justDOMRangeText(r))
}
nonisolated func justImpl_Selection_modify(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue, _ p3: JustValue) {}
