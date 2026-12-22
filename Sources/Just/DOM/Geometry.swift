// Geometry.swift (DOM-11)
//
// Layout geometry and scroll state, dense by arena node index. The host layout pass writes border-box
// rectangles in DOCUMENT coordinates (and optionally each node's computed `position`); the DOM reads them for
// getBoundingClientRect / getClientRects / offset* / client* / scroll* / offsetParent / scrollTo*.
//
// STORE
//  * `JustGeometry` is a handle over a malloc'd `JustGeoState`: one `JustGeoRecord` (88 bytes) per arena slot
//    index, grown by doubling on first touch of a higher index. No per-node dictionary, no Swift objects.
//  * Staleness: a record carries the node generation it was written for; a freed/reused slot reads as empty
//    (and its scroll offset as 0) without any hook into the arena. Nothing needs freeing per node.
//  * Layout epoch: `beginLayout()` invalidates every rectangle in O(1) (a layout pass pushes the full set);
//    `setRect` is also valid incrementally. Any rect change bumps `changeEpoch`, which invalidates the cached
//    scrollWidth/scrollHeight of every node (recomputed on demand from the subtree).
//  * Scroll state: per-node scrollLeft/Top live here (non-negative, clamped on write); the root element
//    (`<html>`) maps to the viewport scroll offset (`scrollX/scrollY`). Writes return whether anything
//    changed; the caller notifies (mutation callback, scroll event, host scroll view).
//  * scrollIntoView requests are queued as `JustNodeID`s for the host to drain.
//
// SEMANTICS (ported from JeffJSDOMBridge geometry, DOMGeometryTests)
//  * viewport rect = document rect minus the root scroll offset; getClientRects is one rect.
//  * offset*/client*/scroll* are rounded integers (`long`); detached/rect-less nodes read 0 unless a fallback
//    style store is given: then inline left/top/width/height in px stand in (elements created after the last
//    layout pass).
//  * client size = border box, except the document element reports the viewport.
//  * scroll size = max(own size, extent of all laid-out descendants measured from the node's origin).
//  * offsetParent = nearest ancestor element with a layout rect and a non-static position, else <body>;
//    nil for <html>, <body>, fixed-position nodes and nodes not under an element chain.
//  * Position comes from the host-pushed kind when set, else the inline `position` declaration, else static.

import Foundation

nonisolated struct JustRect: Equatable {
    var x: Double, y: Double, width: Double, height: Double
    init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    static let zero = JustRect(x: 0, y: 0, width: 0, height: 0)
    var minX: Double { x }
    var minY: Double { y }
    var maxX: Double { x + width }
    var maxY: Double { y + height }
}

nonisolated enum JustPositionKind {
    static let unknown: UInt8 = 0       // not pushed by the host: fall back to the inline declaration
    static let `static`: UInt8 = 1
    static let relative: UInt8 = 2
    static let absolute: UInt8 = 3
    static let fixed: UInt8 = 4
    static let sticky: UInt8 = 5
}

nonisolated struct JustGeoRecord {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var scrollX: Double
    var scrollY: Double
    var cacheW: Double                // cached scrollWidth/Height (valid iff cacheEpoch == changeEpoch)
    var cacheH: Double
    var gen: UInt32                   // node generation this record belongs to (0 = never written)
    var rectEpoch: UInt32             // == state.layoutEpoch when the rect is current
    var cacheEpoch: UInt32
    var cacheVersion: UInt32          // low bits of arena.version the cache was computed at (tree/attr changes)
    var position: UInt8
    var pad: UInt8
}

nonisolated struct JustGeoState {
    var recs: UnsafeMutablePointer<JustGeoRecord>
    var cap: Int
    var layoutEpoch: UInt32
    var changeEpoch: UInt32
    var viewportW: Double
    var viewportH: Double
    var rootScrollX: Double
    var rootScrollY: Double
    var htmlAtom: UInt32
    var bodyAtom: UInt32
    var requests: UnsafeMutablePointer<UInt64>?
    var reqCount: Int
    var reqCap: Int
}

nonisolated struct JustGeometry {
    let s: UnsafeMutablePointer<JustGeoState>

    static func create(arena: JustArena) -> JustGeometry {
        let p = UnsafeMutablePointer<JustGeoState>.allocate(capacity: 1)
        let cap = 64
        let recs = UnsafeMutablePointer<JustGeoRecord>.allocate(capacity: cap)
        recs.initialize(repeating: JustGeoRecord(x: 0, y: 0, w: 0, h: 0, scrollX: 0, scrollY: 0, cacheW: 0, cacheH: 0,
                                                 gen: 0, rectEpoch: 0, cacheEpoch: 0, cacheVersion: 0, position: 0, pad: 0), count: cap)
        p.initialize(to: JustGeoState(recs: recs, cap: cap, layoutEpoch: 1, changeEpoch: 1, viewportW: 0, viewportH: 0,
                                      rootScrollX: 0, rootScrollY: 0, htmlAtom: arena.atom("html"), bodyAtom: arena.atom("body"),
                                      requests: nil, reqCount: 0, reqCap: 0))
        return JustGeometry(s: p)
    }

    func destroy() {
        s.pointee.recs.deallocate()
        s.pointee.requests?.deallocate()
        s.deinitialize(count: 1)
        s.deallocate()
    }

    /// Bytes held by the dense store (for the §11b accounting).
    var bytes: Int { s.pointee.cap * MemoryLayout<JustGeoRecord>.stride }
    var capacity: Int { s.pointee.cap }

    // MARK: records

    private func grow(to index: Int) {
        guard index >= s.pointee.cap else { return }
        var ncap = s.pointee.cap
        while ncap <= index { ncap *= 2 }
        let n = UnsafeMutablePointer<JustGeoRecord>.allocate(capacity: ncap)
        n.moveInitialize(from: s.pointee.recs, count: s.pointee.cap)
        (n + s.pointee.cap).initialize(repeating: JustGeoRecord(x: 0, y: 0, w: 0, h: 0, scrollX: 0, scrollY: 0, cacheW: 0,
                                                                cacheH: 0, gen: 0, rectEpoch: 0, cacheEpoch: 0, cacheVersion: 0, position: 0, pad: 0),
                                       count: ncap - s.pointee.cap)
        s.pointee.recs.deallocate()
        s.pointee.recs = n
        s.pointee.cap = ncap
    }

    /// Record for writing: allocated on demand; a record left by a previous occupant of the slot is reset.
    private func writable(_ node: JustNodeRef) -> UnsafeMutablePointer<JustGeoRecord> {
        let i = Int(node.p.pointee.index)
        grow(to: i)
        let r = s.pointee.recs + i
        let g = node.p.pointee.gen
        if r.pointee.gen != g {
            r.pointee = JustGeoRecord(x: 0, y: 0, w: 0, h: 0, scrollX: 0, scrollY: 0, cacheW: 0, cacheH: 0,
                                      gen: g, rectEpoch: 0, cacheEpoch: 0, cacheVersion: 0, position: 0, pad: 0)
        }
        return r
    }

    /// Record for reading: nil when never written for this node (or a stale occupant).
    @inline(__always) private func readable(_ node: JustNodeRef) -> UnsafeMutablePointer<JustGeoRecord>? {
        let i = Int(node.p.pointee.index)
        guard i < s.pointee.cap else { return nil }
        let r = s.pointee.recs + i
        return r.pointee.gen == node.p.pointee.gen ? r : nil
    }

    // MARK: host writes

    /// Starts a full layout push: every rectangle becomes absent (O(1)); positions and scroll are kept.
    func beginLayout() { s.pointee.layoutEpoch &+= 1; s.pointee.changeEpoch &+= 1 }

    func setRect(_ node: JustNodeRef, _ rect: JustRect) {
        let r = writable(node)
        r.pointee.x = rect.x; r.pointee.y = rect.y; r.pointee.w = rect.width; r.pointee.h = rect.height
        r.pointee.rectEpoch = s.pointee.layoutEpoch
        s.pointee.changeEpoch &+= 1
    }

    func clearRect(_ node: JustNodeRef) {
        guard let r = readable(node) else { return }
        r.pointee.rectEpoch = 0
        s.pointee.changeEpoch &+= 1
    }

    func setPosition(_ node: JustNodeRef, _ kind: UInt8) { writable(node).pointee.position = kind }

    func setViewport(width: Double, height: Double) { s.pointee.viewportW = width; s.pointee.viewportH = height }
    var viewport: (width: Double, height: Double) { (s.pointee.viewportW, s.pointee.viewportH) }

    // MARK: reads

    func rect(_ node: JustNodeRef) -> JustRect? {
        guard let r = readable(node), r.pointee.rectEpoch == s.pointee.layoutEpoch else { return nil }
        return JustRect(x: r.pointee.x, y: r.pointee.y, width: r.pointee.w, height: r.pointee.h)
    }

    /// The rect geometry APIs use: the host's, else inline px left/top/width/height (elements created after the
    /// last layout), else zeros.
    func resolvedRect(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> JustRect {
        if let r = rect(node) { return r }
        guard node.isElement, let st = style else { return .zero }
        func px(_ name: String) -> Double {
            var t = st.propertyValue(node, name).trimmingCharacters(in: .whitespaces)
            if t.hasSuffix("px") { t.removeLast(2) }
            return Double(t) ?? 0
        }
        return JustRect(x: px("left"), y: px("top"), width: px("width"), height: px("height"))
    }

    /// getBoundingClientRect: viewport coordinates (document rect minus the root scroll offset).
    func boundingClientRect(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> JustRect {
        let r = resolvedRect(node, style: style)
        return JustRect(x: r.x - s.pointee.rootScrollX, y: r.y - s.pointee.rootScrollY, width: r.width, height: r.height)
    }
    /// getClientRects().length (always one box for a rendered or unrendered element here).
    var clientRectCount: Int { 1 }

    func isDocumentElement(_ node: JustNodeRef) -> Bool {
        node.isElement && node.isHTML && node.tag == s.pointee.htmlAtom
    }
    private func isBody(_ node: JustNodeRef) -> Bool { node.isElement && node.isHTML && node.tag == s.pointee.bodyAtom }

    @inline(__always) private static func round(_ v: Double) -> Int { v.isFinite ? Int(v.rounded()) : 0 }

    func offsetWidth(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int { Self.round(resolvedRect(node, style: style).width) }
    func offsetHeight(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int { Self.round(resolvedRect(node, style: style).height) }

    func clientSize(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> (width: Double, height: Double) {
        if isDocumentElement(node), s.pointee.viewportW != 0 || s.pointee.viewportH != 0 {
            return (s.pointee.viewportW, s.pointee.viewportH)
        }
        let r = resolvedRect(node, style: style)
        return (r.width, r.height)
    }
    func clientWidth(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int { Self.round(clientSize(node, style: style).width) }
    func clientHeight(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int { Self.round(clientSize(node, style: style).height) }
    /// Borders are not modelled yet (JeffJS parity): 0.
    func clientTop(_ node: JustNodeRef) -> Int { 0 }
    func clientLeft(_ node: JustNodeRef) -> Int { 0 }

    /// max(own size, extent of all laid-out descendants measured from the node's origin); cached per node
    /// until the next rect change or arena mutation (arena.version).
    func scrollSize(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> (width: Double, height: Double) {
        if let r = readable(node), r.pointee.cacheEpoch == s.pointee.changeEpoch,
           r.pointee.cacheVersion == UInt32(truncatingIfNeeded: node.arena.version) { return (r.pointee.cacheW, r.pointee.cacheH) }
        let own = resolvedRect(node, style: style)
        var maxX = own.maxX, maxY = own.maxY
        var c = node.nextInPreOrder(root: node)
        while let n = c {
            if let r = rect(n) { maxX = max(maxX, r.maxX); maxY = max(maxY, r.maxY) }
            c = n.nextInPreOrder(root: node)
        }
        let w = max(own.width, maxX - own.minX), h = max(own.height, maxY - own.minY)
        let rec = writable(node)
        rec.pointee.cacheW = w; rec.pointee.cacheH = h; rec.pointee.cacheEpoch = s.pointee.changeEpoch
        rec.pointee.cacheVersion = UInt32(truncatingIfNeeded: node.arena.version)
        return (w, h)
    }
    func scrollWidth(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int { Self.round(scrollSize(node, style: style).width) }
    func scrollHeight(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int { Self.round(scrollSize(node, style: style).height) }

    // MARK: position and offsetParent

    private func effectivePosition(_ node: JustNodeRef, style: JustInlineStyleStore?) -> UInt8 {
        if let r = readable(node), r.pointee.position != JustPositionKind.unknown { return r.pointee.position }
        guard let st = style, node.isElement else { return JustPositionKind.static }
        switch st.propertyValue(node, "position").trimmingCharacters(in: .whitespaces).lowercased() {
        case "relative": return JustPositionKind.relative
        case "absolute": return JustPositionKind.absolute
        case "fixed": return JustPositionKind.fixed
        case "sticky": return JustPositionKind.sticky
        default: return JustPositionKind.static
        }
    }

    func offsetParent(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> JustNodeRef? {
        guard node.isElement, !isDocumentElement(node), !isBody(node) else { return nil }
        if effectivePosition(node, style: style) == JustPositionKind.fixed { return nil }
        var cursor = node.parent
        while let cur = cursor, cur.isElement {
            if isBody(cur) { return cur }
            if rect(cur) != nil, effectivePosition(cur, style: style) != JustPositionKind.static { return cur }
            cursor = cur.parent
        }
        return nil
    }

    func offsetTop(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int {
        let r = resolvedRect(node, style: style)
        guard let p = offsetParent(node, style: style) else { return Self.round(r.minY) }
        return Self.round(r.minY - resolvedRect(p, style: style).minY)
    }
    func offsetLeft(_ node: JustNodeRef, style: JustInlineStyleStore? = nil) -> Int {
        let r = resolvedRect(node, style: style)
        guard let p = offsetParent(node, style: style) else { return Self.round(r.minX) }
        return Self.round(r.minX - resolvedRect(p, style: style).minX)
    }

    // MARK: scroll state

    /// Viewport scroll offset (`window.scrollX/Y`, the document element's scrollLeft/Top).
    var rootScroll: (x: Double, y: Double) { (s.pointee.rootScrollX, s.pointee.rootScrollY) }

    /// Sets the viewport offset (clamped >= 0). True when it changed.
    @discardableResult
    func setRootScroll(x: Double, y: Double) -> Bool {
        let nx = Self.clamp(x), ny = Self.clamp(y)
        let changed = nx != s.pointee.rootScrollX || ny != s.pointee.rootScrollY
        s.pointee.rootScrollX = nx; s.pointee.rootScrollY = ny
        return changed
    }

    private static func clamp(_ v: Double) -> Double { v.isFinite && v > 0 ? v : 0 }

    func scrollPosition(_ node: JustNodeRef) -> (x: Double, y: Double) {
        if isDocumentElement(node) { return rootScroll }
        guard let r = readable(node) else { return (0, 0) }
        return (r.pointee.scrollX, r.pointee.scrollY)
    }
    func scrollLeft(_ node: JustNodeRef) -> Int { Self.round(scrollPosition(node).x) }
    func scrollTop(_ node: JustNodeRef) -> Int { Self.round(scrollPosition(node).y) }

    /// Stores the scroll position (clamped >= 0). True when it changed (the caller then notifies).
    @discardableResult
    func setScroll(_ node: JustNodeRef, x: Double, y: Double) -> Bool {
        if isDocumentElement(node) { return setRootScroll(x: x, y: y) }
        let nx = Self.clamp(x), ny = Self.clamp(y)
        let old = scrollPosition(node)
        if nx == old.x && ny == old.y { return false }
        let r = writable(node)
        r.pointee.scrollX = nx; r.pointee.scrollY = ny
        return true
    }
    @discardableResult func setScrollTop(_ node: JustNodeRef, _ y: Double) -> Bool { setScroll(node, x: scrollPosition(node).x, y: y) }
    @discardableResult func setScrollLeft(_ node: JustNodeRef, _ x: Double) -> Bool { setScroll(node, x: x, y: scrollPosition(node).y) }
    /// `scrollBy(dx, dy)`.
    @discardableResult func scrollBy(_ node: JustNodeRef, dx: Double, dy: Double) -> Bool {
        let p = scrollPosition(node)
        return setScroll(node, x: p.x + dx, y: p.y + dy)
    }

    // MARK: scrollIntoView requests

    func requestScrollIntoView(_ node: JustNodeRef) {
        if s.pointee.reqCount == s.pointee.reqCap {
            let ncap = max(8, s.pointee.reqCap * 2)
            let n = UnsafeMutablePointer<UInt64>.allocate(capacity: ncap)
            if let o = s.pointee.requests { n.moveInitialize(from: o, count: s.pointee.reqCount); o.deallocate() }
            s.pointee.requests = n; s.pointee.reqCap = ncap
        }
        s.pointee.requests![s.pointee.reqCount] = node.id.raw
        s.pointee.reqCount += 1
    }

    /// The queued requests in order (resolve each with `arena.node(_:)`; freed nodes resolve to nil).
    func drainScrollIntoViewRequests() -> [JustNodeID] {
        var out: [JustNodeID] = []
        for i in 0..<s.pointee.reqCount { out.append(JustNodeID(raw: s.pointee.requests![i])) }
        s.pointee.reqCount = 0
        return out
    }
}
