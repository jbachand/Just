// Page/Observers.swift — DOM-22: ResizeObserver / ResizeObserverEntry / ResizeObserverSize, IntersectionObserver /
// IntersectionObserverEntry (Tools/just-idl/Overlay/dom22.idl), the layout host protocol and the rendering-update
// steps the host drives.
//
// HOST CONTRACT
//  * Layout belongs to the host. `JustLayoutObservationHost` (on `JustContext.window.layout`) answers, for a host
//    element, its box after the last layout (`layoutBox(of:)`, nil = no box: display:none / not rendered) and the
//    target's rect clipped by its ancestors up to an intersection root (`intersectionRect(of:root:)`, default = the
//    unclipped border box). Rects are viewport coordinates in CSS px (getBoundingClientRect's). A non-replaced inline
//    element reports 0 x 0 sizes (the host knows the display type).
//  * Observations run when the host calls them, at its rendering update after layout (HTML "update the rendering"):
//    `JustContext.runLayoutObservations()` = "gather / broadcast active resize observations" (callbacks run now,
//    deeper targets loop as the spec says) then "run the update intersection observations steps" (entries queued, the
//    callbacks run in ONE posted host task, kind 22, as the spec's "queue an intersection observer task").
//    `JustContext.reportMediaQueryChanges()` (Page/MediaQuery.swift) is the step before the animation frames.
//  * `observe()` asks the host for a rendering update through `JustFrameScheduler.scheduleAnimationFrame()` (the same
//    hook rAF uses): a first observation must be delivered even if nothing else changes.
//
// BEHAVIOUR (ported from the host app's polyfill, JSScriptEngine.swift "IntersectionObserver
// (W3C IntersectionObserver §3) and ResizeObserver"): the first observation of a connected ResizeObserver target is
// always reported, 0 x 0 included (WebKit starts lastReportedSizes at -1 x -1); a disconnected target is skipped; an
// element with no box is reported 0 x 0 (Resize) / never intersects (Intersection, §3.2.10); the implicit root is the
// viewport (0, 0, innerWidth, innerHeight); an element root uses its client box (padding box without scrollbars);
// rootMargin percentages are of the root's width / height; edge-adjacent rects intersect; ratio = intersection area /
// target area (1 for a zero-area intersecting target); an entry is queued when the threshold index (thresholds <=
// ratio while intersecting, else 0) or isIntersecting changed (first observation: always). rootMargin parsing and
// texts are the polyfill's (empty string = 0px, > 4 values or a unitless non-zero value: SyntaxError).
//
// LIFETIME: an observer with targets is rooted by the realm's `JustPageObservers` (untraced +1, like rAF callbacks)
// and holds its targets and callback (traced); disconnect / the last unobserve unroots it. Realm destroy / teardown
// release everything (`JustHostWindow.release`).
// GAPS: no "resize loop" ErrorEvent (skipped deeper observations are delivered at the next update, which is requested);
// rects are native DOMRectReadOnly wrappers; scrollMargin is parsed
// and reported only.

import Foundation

// MARK: - Host protocol

/// A rectangle in CSS px.
nonisolated public struct JustLayoutRect: Sendable, Equatable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var left: Double { min(x, x + width) }
    public var right: Double { max(x, x + width) }
    public var top: Double { min(y, y + height) }
    public var bottom: Double { max(y, y + height) }
}

/// One element's layout after the host's last layout pass, in CSS px.
nonisolated public struct JustLayoutBox: Sendable, Equatable {
    /// Border box in viewport coordinates (what getBoundingClientRect reports).
    public var borderBox: JustLayoutRect
    /// Untransformed border dimensions for ResizeObserver.
    public var borderWidth: Double, borderHeight: Double
    /// Content box size.
    public var contentWidth: Double, contentHeight: Double
    /// Padding-left / padding-top: ResizeObserverEntry.contentRect's x / y.
    public var paddingLeft: Double, paddingTop: Double
    /// The client area (padding box without scrollbars) in viewport coordinates: the intersection root rect when this
    /// element is an IntersectionObserver root. nil = the border box.
    public var clientBox: JustLayoutRect?
    /// A vertical writing mode swaps inline / block in ResizeObserverSize.
    public var verticalWritingMode: Bool
    public init(borderBox: JustLayoutRect, contentWidth: Double, contentHeight: Double, paddingLeft: Double = 0, paddingTop: Double = 0,
                clientBox: JustLayoutRect? = nil, verticalWritingMode: Bool = false, borderWidth: Double? = nil, borderHeight: Double? = nil) {
        self.borderBox = borderBox; self.contentWidth = contentWidth; self.contentHeight = contentHeight
        self.paddingLeft = paddingLeft; self.paddingTop = paddingTop; self.clientBox = clientBox
        self.verticalWritingMode = verticalWritingMode
        self.borderWidth = borderWidth ?? abs(borderBox.width)
        self.borderHeight = borderHeight ?? abs(borderBox.height)
    }
}

/// The host's layout, read at the rendering update (`JustContext.runLayoutObservations()`).
nonisolated public protocol JustLayoutObservationHost: AnyObject {
    /// `element`'s box after the last layout; nil = no box (display: none, not rendered).
    func layoutBox(of element: JustHostNode) -> JustLayoutBox?
    /// `target`'s border box clipped by every ancestor clip (overflow, clip-path) up to `root` (exclusive; nil = the
    /// viewport), viewport coordinates; nil = clipped away. Default: the unclipped border box.
    func intersectionRect(of target: JustHostNode, root: JustHostNode?) -> JustLayoutRect?
}
nonisolated public extension JustLayoutObservationHost {
    func intersectionRect(of target: JustHostNode, root: JustHostNode?) -> JustLayoutRect? { layoutBox(of: target)?.borderBox }
}

// MARK: - Per-realm registry

/// Weak entry of the live MediaQueryList registry.
nonisolated struct JustWeakMQL { weak var impl: JustMQLImpl? }

/// The realm's registered observers (rooted while they have targets) and live MediaQueryLists (weak; rooted by
/// themselves while they have change listeners). Runtime thread only.
nonisolated final class JustPageObservers {
    var resize: [JustResizeObserverImpl] = []
    var intersection: [JustIntersectionObserverImpl] = []
    var mqls: [JustWeakMQL] = []
    var ioTaskQueued = false
    var frameRequested = false

    /// Realm destroy / teardown: drop every root (may run finalizers).
    func release(_ h: JustHeapPtr) {
        let ro = resize, io = intersection, mq = mqls
        resize = []; intersection = []; mqls = []
        for o in ro { o.registered = false; o.dropObservations(h); o.unroot(h) }
        for o in io { o.registered = false; o.dropTargets(h); o.dropQueue(h); o.unroot(h) }
        for m in mq { if let i = m.impl { i.registered = false; i.unroot(h) } }
    }
}

@inline(__always) nonisolated func justPageObservers(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustPageObservers {
    justHostWindowOf(h, o).observers
}

/// Asks the host for a rendering update (once until the next `runLayoutObservations`).
nonisolated func justObserversRequestUpdate(_ w: JustHostWindow) {
    if w.observers.frameRequested { return }
    w.observers.frameRequested = true
    w.frameScheduler?.scheduleAnimationFrame()
}

// MARK: - Shared helpers

/// The host element behind `v` (a Node wrapper of an element), nil otherwise.
nonisolated func justObserverElement(_ h: JustHeapPtr, _ v: JustValue) -> JustHostNode? {
    guard let n = justDOMHostNode(h, v), n.justKind == .element else { return nil }
    return n
}

/// Layout follows a connected shadow host across its shadow root.
nonisolated func justObserverIsConnected(_ n: JustHostNode) -> Bool {
    var c: JustHostNode = n
    var guardSteps = 0
    while let p = c.justParent ?? c.justShadowHost, guardSteps < 1_000_000 { c = p; guardSteps += 1 }
    return c.justKind == .document
}

/// Number of ancestors (ResizeObserver depth).
nonisolated func justObserverDepth(_ n: JustHostNode) -> Int {
    var d = 0, c = n.justParent ?? n.justShadowHost
    while let p = c, d < 1_000_000 { d += 1; c = p.justParent ?? p.justShadowHost }
    return d
}

/// `a` is an inclusive ancestor of `b`.
nonisolated func justObserverContains(_ a: JustHostNode, _ b: JustHostNode) -> Bool {
    var c: JustHostNode? = b
    var steps = 0
    while let n = c, steps < 1_000_000 { if n === a { return true }; c = n.justParent ?? n.justShadowHost; steps += 1 }
    return false
}

/// An array (owned) of `vs` (consumed).
nonisolated func justObserverArray(_ h: JustHeapPtr, _ vs: [JustValue], frozen: Bool = false) -> JustValue {
    let a = vs.withUnsafeBufferPointer { b in justNewArrayFrom(h, b.baseAddress ?? UnsafePointer(bitPattern: 8)!, b.count, consume: true) }
    if frozen { _ = justSetIntegrity(h, a.objPtr, .frozen) }
    return a
}

/// Calls `cb(entries, observer)` with this = observer; exceptions reported, the step goes on. false = terminate.
nonisolated func justObserverInvoke(_ h: JustHeapPtr, _ cb: JustValue, _ entries: JustValue, _ observer: JustValue) -> Bool {
    var args = [entries, observer]
    let r = args.withUnsafeMutableBufferPointer { b in justIDLInvokeCallback(h, cb, this: observer, UnsafeBufferPointer(b)) }
    if r.isException { justLoopReport(h) } else { justFree(h, r) }
    return !justLoopTerminated(h)
}

nonisolated let justObserverCallbackText = "parameter 1 is not of type 'Function'."
nonisolated let justObserverElementText = "parameter 1 is not of type 'Element'."

// MARK: - ResizeObserver

nonisolated final class JustResizeObservation {
    let target: JustValue                 // owned Element wrapper
    let node: JustHostNode
    let box: Int                          // ResizeObserverBoxOptions: 0 border-box, 1 content-box, 2 device-pixel-content-box
    var lastInline = -1.0, lastBlock = -1.0
    init(target: JustValue, node: JustHostNode, box: Int) { self.target = target; self.node = node; self.box = box }
}

nonisolated final class JustResizeObserverImpl: JustWrapperImpl {
    var callback: JustValue = .undefined
    var observations: [JustResizeObservation] = []
    var active: [JustResizeObservation] = []
    var skipped = false
    var registered = false

    func dropObservations(_ h: JustHeapPtr) {
        let os = observations
        observations = []; active = []; skipped = false
        for o in os { justFree(h, o.target) }
    }
    override func release(_ h: JustHeapPtr) {
        dropObservations(h)
        let cb = callback; callback = .undefined
        justFree(h, cb)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, callback)
        for o in observations { justVisitValue(visit, ctx, o.target) }
    }
    /// Unregisters (and unroots: call last) when no observation is left.
    func unregisterIfIdle(_ h: JustHeapPtr, _ reg: JustPageObservers) {
        guard observations.isEmpty, registered else { return }
        registered = false
        reg.resize.removeAll { $0 === self }
        unroot(h)
    }
}

nonisolated final class JustResizeObserverSizeImpl: JustWrapperImpl {
    var inlineSize = 0.0, blockSize = 0.0
}

nonisolated final class JustResizeObserverEntryImpl: JustWrapperImpl {
    var target: JustValue = .null, contentRect: JustValue = .null
    var borderBoxSize: JustValue = .null, contentBoxSize: JustValue = .null
    override func release(_ h: JustHeapPtr) {
        let vs = [target, contentRect, borderBoxSize, contentBoxSize]
        target = .null; contentRect = .null; borderBoxSize = .null; contentBoxSize = .null
        for v in vs { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for v in [target, contentRect, borderBoxSize, contentBoxSize] { justVisitValue(visit, ctx, v) }
    }
}

nonisolated func justImpl_ResizeObserver_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ callback: JustValue) -> JustValue {
    guard justIsCallable(h, callback) else {
        return justThrow(h, .typeError, "Failed to construct 'ResizeObserver': " + justObserverCallbackText)
    }
    let o = JustResizeObserverImpl()
    o.callback = justDupped(callback)
    return justImplNewWrapper(h, "ResizeObserver", o, newTarget: newTarget)
}

nonisolated func justImpl_ResizeObserver_observe(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ target: JustValue,
                                                 _ options: JustIDLDict_ResizeObserverOptions) {
    let o = justImplOf(p0, JustResizeObserverImpl.self)
    guard let node = justObserverElement(h, target) else {
        _ = justThrow(h, .typeError, "Failed to execute 'observe' on 'ResizeObserver': " + justObserverElementText); return
    }
    if let i = o.observations.firstIndex(where: { $0.node === node }) {
        let old = o.observations.remove(at: i)
        o.active.removeAll { $0 === old }
        justFree(h, old.target)
    }
    o.observations.append(JustResizeObservation(target: justDupped(target), node: node, box: options.box))
    let w = justHostWindowOf(h, p0)
    if !o.registered {
        o.registered = true
        w.observers.resize.append(o)
        o.root(h)
    }
    justObserversRequestUpdate(w)
}

nonisolated func justImpl_ResizeObserver_unobserve(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ target: JustValue) {
    let o = justImplOf(p0, JustResizeObserverImpl.self)
    guard let node = justObserverElement(h, target) else {
        _ = justThrow(h, .typeError, "Failed to execute 'unobserve' on 'ResizeObserver': " + justObserverElementText); return
    }
    guard let i = o.observations.firstIndex(where: { $0.node === node }) else { return }
    let old = o.observations.remove(at: i)
    o.active.removeAll { $0 === old }
    justFree(h, old.target)
    o.unregisterIfIdle(h, justPageObservers(h, p0))
}

nonisolated func justImpl_ResizeObserver_disconnect(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    let o = justImplOf(p0, JustResizeObserverImpl.self)
    o.dropObservations(h)
    o.unregisterIfIdle(h, justPageObservers(h, p0))
}

nonisolated func justImpl_ResizeObserverEntry_get_target(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustResizeObserverEntryImpl.self).target)
}
nonisolated func justImpl_ResizeObserverEntry_get_contentRect(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustResizeObserverEntryImpl.self).contentRect)
}
nonisolated func justImpl_ResizeObserverEntry_get_borderBoxSize(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustResizeObserverEntryImpl.self).borderBoxSize)
}
nonisolated func justImpl_ResizeObserverEntry_get_contentBoxSize(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustResizeObserverEntryImpl.self).contentBoxSize)
}
nonisolated func justImpl_ResizeObserverSize_get_inlineSize(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double {
    justImplOf(p0, JustResizeObserverSizeImpl.self).inlineSize
}
nonisolated func justImpl_ResizeObserverSize_get_blockSize(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double {
    justImplOf(p0, JustResizeObserverSizeImpl.self).blockSize
}

/// The observed sizes of `n` now: (content inline/block, border inline/block, content rect origin). nil box = 0 x 0.
nonisolated func justResizeSizes(_ b: JustLayoutBox?) -> (ci: Double, cb: Double, bi: Double, bb: Double, px: Double, py: Double, cw: Double, ch: Double) {
    guard let b else { return (0, 0, 0, 0, 0, 0, 0, 0) }
    let cw = max(0, b.contentWidth), ch = max(0, b.contentHeight)
    let bw = b.borderWidth, bh = b.borderHeight
    if b.verticalWritingMode { return (ch, cw, bh, bw, b.paddingLeft, b.paddingTop, cw, ch) }
    return (cw, ch, bw, bh, b.paddingLeft, b.paddingTop, cw, ch)
}

/// The size an observation compares (its `box`): inline, block.
nonisolated func justResizeObservedSize(_ s: (ci: Double, cb: Double, bi: Double, bb: Double, px: Double, py: Double, cw: Double, ch: Double),
                                        box: Int, dpr: Double) -> (Double, Double) {
    switch box {
    case 0: return (s.bi, s.bb)
    case 2: return (s.ci * dpr, s.cb * dpr)
    default: return (s.ci, s.cb)
    }
}

/// "Gather active resize observations at depth": every changed observation deeper than `depth` becomes active, the
/// others are skipped. Returns whether any is active.
nonisolated func justResizeGather(_ w: JustHostWindow, depth: Int) -> Bool {
    var any = false
    for o in w.observers.resize {
        o.active = []; o.skipped = false
        for ob in o.observations where justObserverIsConnected(ob.node) {
            let s = justResizeSizes(w.layout?.layoutBox(of: ob.node))
            let (i, b) = justResizeObservedSize(s, box: ob.box, dpr: w.viewport.devicePixelRatio)
            guard i != ob.lastInline || b != ob.lastBlock else { continue }
            if justObserverDepth(ob.node) > depth { o.active.append(ob); any = true } else { o.skipped = true }
        }
    }
    return any
}

/// "Broadcast active resize observations": one callback per observer with active observations. Returns the shallowest
/// depth broadcast (Int.max when none), nil on termination.
nonisolated func justResizeBroadcast(_ h: JustHeapPtr, _ w: JustHostWindow) -> Int? {
    var shallowest = Int.max
    let observers = w.observers.resize
    for o in observers where !o.active.isEmpty {
        guard let ov = o.obj else { continue }
        let observerValue = justDupped(.obj(ov))
        defer { justFree(h, observerValue) }
        var entries: [JustValue] = []
        let act = o.active
        o.active = []
        for ob in act {
            let s = justResizeSizes(w.layout?.layoutBox(of: ob.node))
            let dpr = w.viewport.devicePixelRatio
            let e = JustResizeObserverEntryImpl()
            e.target = justDupped(ob.target)
            e.contentRect = justNewDOMRect(h, JustLayoutRect(x: s.px, y: s.py, width: s.cw, height: s.ch))
            e.borderBoxSize = justObserverArray(h, [justNewResizeObserverSize(h, s.bi, s.bb)], frozen: true)
            e.contentBoxSize = justObserverArray(h, [justNewResizeObserverSize(h, s.ci, s.cb)], frozen: true)
            let ev = justImplNewWrapper(h, "ResizeObserverEntry", e)
            if ev.isException { justLoopReport(h); continue }
            entries.append(ev)
            (ob.lastInline, ob.lastBlock) = justResizeObservedSize(s, box: ob.box, dpr: dpr)
            shallowest = min(shallowest, justObserverDepth(ob.node))
        }
        if entries.isEmpty { continue }
        let arr = justObserverArray(h, entries)
        let cb = justDupped(o.callback)
        let go = justObserverInvoke(h, cb, arr, observerValue)
        justFree(h, cb); justFree(h, arr)
        if !go { return nil }
    }
    return shallowest
}

nonisolated func justNewResizeObserverSize(_ h: JustHeapPtr, _ i: Double, _ b: Double) -> JustValue {
    let s = JustResizeObserverSizeImpl()
    s.inlineSize = i; s.blockSize = b
    let v = justImplNewWrapper(h, "ResizeObserverSize", s)
    if v.isException { justLoopReport(h); return .null }
    return v
}

// MARK: - IntersectionObserver

nonisolated final class JustIntersectionTarget {
    let target: JustValue                 // owned Element wrapper
    let node: JustHostNode
    var previousThresholdIndex = -1
    var previousIsIntersecting = false
    init(target: JustValue, node: JustHostNode) { self.target = target; self.node = node }
}

/// One rootMargin / scrollMargin side: a length in px or a percentage.
nonisolated struct JustObserverMargin: Equatable { var value: Double; var percent: Bool }

nonisolated final class JustIntersectionObserverImpl: JustWrapperImpl {
    var callback: JustValue = .undefined
    var root: JustValue = .null           // owned Element / Document wrapper, or null (implicit root)
    var rootNode: JustHostNode?
    var rootMargin: [JustObserverMargin] = []
    var scrollMargin: [JustObserverMargin] = []
    var thresholds: [Double] = [0]
    var thresholdsArray: JustValue = .null   // owned frozen array, made on first get
    var targets: [JustIntersectionTarget] = []
    var queue: [JustValue] = []           // owned IntersectionObserverEntry wrappers
    var registered = false

    func dropTargets(_ h: JustHeapPtr) {
        let ts = targets; targets = []
        for t in ts { justFree(h, t.target) }
    }
    func dropQueue(_ h: JustHeapPtr) {
        let q = queue; queue = []
        for e in q { justFree(h, e) }
    }
    override func release(_ h: JustHeapPtr) {
        dropTargets(h); dropQueue(h)
        let vs = [callback, root, thresholdsArray]
        callback = .undefined; root = .null; thresholdsArray = .null; rootNode = nil
        for v in vs { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, callback); justVisitValue(visit, ctx, root); justVisitValue(visit, ctx, thresholdsArray)
        for t in targets { justVisitValue(visit, ctx, t.target) }
        for e in queue { justVisitValue(visit, ctx, e) }
    }
    func unregisterIfIdle(_ h: JustHeapPtr, _ reg: JustPageObservers) {
        guard targets.isEmpty, queue.isEmpty, registered else { return }
        registered = false
        reg.intersection.removeAll { $0 === self }
        unroot(h)
    }
}

nonisolated final class JustIntersectionObserverEntryImpl: JustWrapperImpl {
    var time = 0.0
    var rootBounds: JustValue = .null, boundingClientRect: JustValue = .null, intersectionRect: JustValue = .null
    var isIntersecting = false
    var intersectionRatio = 0.0
    var target: JustValue = .null
    override func release(_ h: JustHeapPtr) {
        let vs = [rootBounds, boundingClientRect, intersectionRect, target]
        rootBounds = .null; boundingClientRect = .null; intersectionRect = .null; target = .null
        for v in vs { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for v in [rootBounds, boundingClientRect, intersectionRect, target] { justVisitValue(visit, ctx, v) }
    }
}

/// The polyfill's rootMargin parser: up to four `<number>(px|%)` tokens (unit case-insensitive, a unitless 0 allowed),
/// CSS 1-4 value expansion (top right bottom left); empty = 0px. nil = SyntaxError.
nonisolated func justParseObserverMargin(_ text: String) -> [JustObserverMargin]? {
    let parts = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" })
    if parts.count > 4 { return nil }
    var out: [JustObserverMargin] = []
    for p in parts {
        var s = String(p).lowercased()
        var percent = false, unit = false
        if s.hasSuffix("px") { s.removeLast(2); unit = true } else if s.hasSuffix("%") { s.removeLast(); percent = true; unit = true }
        guard justObserverIsCSSNumber(s), let v = Double(s) else { return nil }
        if !unit && v != 0 { return nil }
        out.append(JustObserverMargin(value: v, percent: percent))
    }
    if out.isEmpty { out = [JustObserverMargin(value: 0, percent: false)] }
    switch out.count {
    case 1: out = [out[0], out[0], out[0], out[0]]
    case 2: out = [out[0], out[1], out[0], out[1]]
    case 3: out = [out[0], out[1], out[2], out[1]]
    default: break
    }
    return out
}

/// `[+-]?(digits[.digits*] | .digits)([eE][+-]?digits)?` (the polyfill's regex).
nonisolated func justObserverIsCSSNumber(_ s: String) -> Bool {
    var u = Array(s.utf8)[...]
    if let f = u.first, f == UInt8(ascii: "+") || f == UInt8(ascii: "-") { u = u.dropFirst() }
    func digits() -> Int { var n = 0; while let c = u.first, c >= 48 && c <= 57 { u = u.dropFirst(); n += 1 }; return n }
    let a = digits()
    var b = 0
    if u.first == UInt8(ascii: ".") { u = u.dropFirst(); b = digits() }
    if a == 0 && b == 0 { return false }
    if let e = u.first, e == UInt8(ascii: "e") {
        u = u.dropFirst()
        if let f = u.first, f == UInt8(ascii: "+") || f == UInt8(ascii: "-") { u = u.dropFirst() }
        if digits() == 0 { return false }
    }
    return u.isEmpty
}

nonisolated func justSerializeObserverMargin(_ m: [JustObserverMargin]) -> String {
    m.map { justNumberToString($0.value) + ($0.percent ? "%" : "px") }.joined(separator: " ")
}

nonisolated func justImpl_IntersectionObserver_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ callback: JustValue,
                                                           _ options: JustIDLDict_IntersectionObserverInit) -> JustValue {
    let ctx = "Failed to construct 'IntersectionObserver': "
    guard justIsCallable(h, callback) else { return justThrow(h, .typeError, ctx + justObserverCallbackText) }
    var rootNode: JustHostNode? = nil
    if !options.root.isUndefinedOrNull {
        guard let n = justDOMHostNode(h, options.root), n.justKind == .element || n.justKind == .document else {
            return justThrow(h, .typeError, ctx + "member root is not of type (Element or Document).")
        }
        rootNode = n
    }
    guard let rm = justParseObserverMargin(justWindowString(h, options.rootMargin)) else {
        return justThrowDOMException(h, "SyntaxError", ctx + "rootMargin must be specified in pixels or percent.")
    }
    guard let sm = justParseObserverMargin(justWindowString(h, options.scrollMargin)) else {
        return justThrowDOMException(h, "SyntaxError", ctx + "scrollMargin must be specified in pixels or percent.")
    }
    // threshold: a number or a list of numbers, each in [0, 1]; sorted.
    var th: [Double] = []
    let t = options.threshold
    if t.isUndefined {
        th = [0]
    } else if justIsArray(h, t) > 0 {
        guard let n = justLengthOfArrayLike(h, t.objPtr) else { return .exception }
        for k in 0..<n {
            let e = justGet(h, t.objPtr, justIndexAtom(h, UInt32(truncatingIfNeeded: k)))
            if e.isException { return e }
            let d = justToNumber(h, e)
            justFree(h, e)
            guard let d else { return .exception }
            th.append(d)
        }
    } else {
        guard let d = justToNumber(h, t) else { return .exception }
        th = [d]
    }
    for d in th where !(d >= 0 && d <= 1) {
        return justThrow(h, .rangeError, ctx + "Threshold values must be numbers between 0 and 1")
    }
    th.sort()
    if th.isEmpty { th = [0] }
    let o = JustIntersectionObserverImpl()
    o.callback = justDupped(callback)
    o.root = rootNode == nil ? .null : justDupped(options.root)
    o.rootNode = rootNode
    o.rootMargin = rm; o.scrollMargin = sm
    o.thresholds = th
    return justImplNewWrapper(h, "IntersectionObserver", o, newTarget: newTarget)
}

nonisolated func justImpl_IntersectionObserver_get_root(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustIntersectionObserverImpl.self).root)
}
nonisolated func justImpl_IntersectionObserver_get_rootMargin(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justSerializeObserverMargin(justImplOf(p0, JustIntersectionObserverImpl.self).rootMargin))
}
nonisolated func justImpl_IntersectionObserver_get_scrollMargin(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justSerializeObserverMargin(justImplOf(p0, JustIntersectionObserverImpl.self).scrollMargin))
}
/// FrozenArray<double>, the same object on every get.
nonisolated func justImpl_IntersectionObserver_get_thresholds(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let o = justImplOf(p0, JustIntersectionObserverImpl.self)
    if !o.thresholdsArray.isObj { o.thresholdsArray = justObserverArray(h, o.thresholds.map { justNumber($0) }, frozen: true) }
    return justDupped(o.thresholdsArray)
}

nonisolated func justImpl_IntersectionObserver_observe(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ target: JustValue) {
    let o = justImplOf(p0, JustIntersectionObserverImpl.self)
    guard let node = justObserverElement(h, target) else {
        _ = justThrow(h, .typeError, "Failed to execute 'observe' on 'IntersectionObserver': " + justObserverElementText); return
    }
    if o.targets.contains(where: { $0.node === node }) { return }
    o.targets.append(JustIntersectionTarget(target: justDupped(target), node: node))
    let w = justHostWindowOf(h, p0)
    if !o.registered {
        o.registered = true
        w.observers.intersection.append(o)
        o.root(h)
    }
    justObserversRequestUpdate(w)
}

nonisolated func justImpl_IntersectionObserver_unobserve(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ target: JustValue) {
    let o = justImplOf(p0, JustIntersectionObserverImpl.self)
    guard let node = justObserverElement(h, target) else {
        _ = justThrow(h, .typeError, "Failed to execute 'unobserve' on 'IntersectionObserver': " + justObserverElementText); return
    }
    guard let i = o.targets.firstIndex(where: { $0.node === node }) else { return }
    let t = o.targets.remove(at: i)
    justFree(h, t.target)
    o.unregisterIfIdle(h, justPageObservers(h, p0))
}

nonisolated func justImpl_IntersectionObserver_disconnect(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    let o = justImplOf(p0, JustIntersectionObserverImpl.self)
    o.dropTargets(h)
    o.unregisterIfIdle(h, justPageObservers(h, p0))
}

nonisolated func justImpl_IntersectionObserver_takeRecords(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let o = justImplOf(p0, JustIntersectionObserverImpl.self)
    let q = o.queue
    o.queue = []
    let a = justObserverArray(h, q)
    o.unregisterIfIdle(h, justPageObservers(h, p0))
    return a
}

// IntersectionObserverEntry

nonisolated func justImpl_IntersectionObserverEntry_constructor(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                                _ d: JustIDLDict_IntersectionObserverEntryInit) -> JustValue {
    func rect(_ v: JustValue) -> JustValue? {
        guard v.isObj else { return justNewDOMRect(h, JustLayoutRect(x: 0, y: 0, width: 0, height: 0)) }
        var vals = [0.0, 0.0, 0.0, 0.0]
        for (i, k) in ["x", "y", "width", "height"].enumerated() {
            let m = justGet(h, v.objPtr, justAtom(h, k))
            if m.isException { return nil }
            if !m.isUndefined {
                let n = justToNumber(h, m)
                justFree(h, m)
                guard let n else { return nil }
                vals[i] = n
            }
        }
        let r = JustLayoutRect(x: vals[0], y: vals[1], width: vals[2], height: vals[3])
        return justNewDOMRect(h, r)
    }
    let e = JustIntersectionObserverEntryImpl()
    e.time = d.time
    e.isIntersecting = d.isIntersecting
    e.intersectionRatio = d.intersectionRatio
    e.target = justDupped(d.target)
    if !d.rootBounds.isUndefinedOrNull {
        guard let r = rect(d.rootBounds) else { e.release(h); return .exception }
        e.rootBounds = r
    }
    guard let b = rect(d.boundingClientRect) else { e.release(h); return .exception }
    e.boundingClientRect = b
    guard let i = rect(d.intersectionRect) else { e.release(h); return .exception }
    e.intersectionRect = i
    return justImplNewWrapper(h, "IntersectionObserverEntry", e, newTarget: newTarget)
}
nonisolated func justImpl_IntersectionObserverEntry_get_time(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double {
    justImplOf(p0, JustIntersectionObserverEntryImpl.self).time
}
nonisolated func justImpl_IntersectionObserverEntry_get_rootBounds(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustIntersectionObserverEntryImpl.self).rootBounds)
}
nonisolated func justImpl_IntersectionObserverEntry_get_boundingClientRect(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustIntersectionObserverEntryImpl.self).boundingClientRect)
}
nonisolated func justImpl_IntersectionObserverEntry_get_intersectionRect(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustIntersectionObserverEntryImpl.self).intersectionRect)
}
nonisolated func justImpl_IntersectionObserverEntry_get_isIntersecting(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justImplOf(p0, JustIntersectionObserverEntryImpl.self).isIntersecting
}
nonisolated func justImpl_IntersectionObserverEntry_get_intersectionRatio(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double {
    justImplOf(p0, JustIntersectionObserverEntryImpl.self).intersectionRatio
}
nonisolated func justImpl_IntersectionObserverEntry_get_target(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustIntersectionObserverEntryImpl.self).target)
}

/// The root intersection rect of `o` (margins applied), nil when an element root has no box.
nonisolated func justIntersectionRootRect(_ w: JustHostWindow, _ o: JustIntersectionObserverImpl) -> JustLayoutRect? {
    var r: JustLayoutRect
    if let root = o.rootNode, root.justKind == .element {
        guard justObserverIsConnected(root), let b = w.layout?.layoutBox(of: root) else { return nil }
        r = b.clientBox ?? b.borderBox
    } else {
        r = JustLayoutRect(x: 0, y: 0, width: Double(w.viewport.innerWidth), height: Double(w.viewport.innerHeight))
    }
    let m = o.rootMargin
    func val(_ x: JustObserverMargin, _ base: Double) -> Double { x.percent ? base * x.value / 100 : x.value }
    let top = r.top - val(m[0], r.height), right = r.right + val(m[1], r.width)
    let bottom = r.bottom + val(m[2], r.height), left = r.left - val(m[3], r.width)
    return JustLayoutRect(x: left, y: top, width: right - left, height: bottom - top)
}

/// "Run the update intersection observations steps" for every observer of the realm: entries queued, one task posted.
nonisolated func justIntersectionUpdate(_ h: JustHeapPtr, _ w: JustHostWindow) -> Int {
    let time = justPerfNow(h, justIDLCache(h))
    var queued = 0
    for o in w.observers.intersection where !o.targets.isEmpty {
        let rootRect = justIntersectionRootRect(w, o)
        for t in o.targets {
            let connected = justObserverIsConnected(t.node)
            let box = connected ? w.layout?.layoutBox(of: t.node) : nil
            let targetRect = box?.borderBox ?? JustLayoutRect(x: 0, y: 0, width: 0, height: 0)
            var isIntersecting = false
            var inter = JustLayoutRect(x: 0, y: 0, width: 0, height: 0)
            var inScope = true
            if let root = o.rootNode {
                if root.justKind == .element { inScope = root !== t.node && justObserverContains(root, t.node) }
                else { inScope = justObserverContains(root, t.node) }
            }
            if box != nil, inScope, let rr = rootRect, let clip = w.layout?.intersectionRect(of: t.node, root: o.rootNode) {
                let l = max(clip.left, rr.left), r = min(clip.right, rr.right)
                let tp = max(clip.top, rr.top), bt = min(clip.bottom, rr.bottom)
                if l <= r && tp <= bt {
                    isIntersecting = true
                    inter = JustLayoutRect(x: l, y: tp, width: r - l, height: bt - tp)
                }
            }
            let area = abs(targetRect.width * targetRect.height)
            var ratio = isIntersecting ? (area > 0 ? (inter.width * inter.height) / area : 1) : 0
            if ratio > 1 { ratio = 1 }
            var idx = 0
            if isIntersecting { while idx < o.thresholds.count && o.thresholds[idx] <= ratio { idx += 1 } }
            if idx == t.previousThresholdIndex && isIntersecting == t.previousIsIntersecting { continue }
            t.previousThresholdIndex = idx; t.previousIsIntersecting = isIntersecting
            let e = JustIntersectionObserverEntryImpl()
            e.time = time
            e.target = justDupped(t.target)
            e.rootBounds = rootRect.map { justNewDOMRect(h, $0) } ?? .null
            e.boundingClientRect = justNewDOMRect(h, targetRect)
            e.intersectionRect = justNewDOMRect(h, inter)
            e.isIntersecting = isIntersecting
            e.intersectionRatio = ratio
            let ev = justImplNewWrapper(h, "IntersectionObserverEntry", e)
            if ev.isException { justLoopReport(h); continue }
            o.queue.append(ev)
            queued += 1
        }
    }
    if queued > 0 && !w.observers.ioTaskQueued {
        w.observers.ioTaskQueued = true
        justSetTaskHandler(h, kind: justIntersectionTaskKind, justIntersectionTaskHandler)
        justPostTask(h, kind: justIntersectionTaskKind, payload: UnsafeMutableRawPointer(bitPattern: UInt(w.realmIndex) + 1))
    }
    return queued
}

/// Host task kind of the intersection observer task (payload = realm index + 1).
nonisolated let justIntersectionTaskKind: UInt16 = 22

/// "Notify intersection observers": each observer with queued entries gets them (callback(entries, observer)).
nonisolated let justIntersectionTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard run, let payload else { return }
    let h = justHeap(hp)
    let idx = Int(UInt(bitPattern: payload)) - 1
    guard idx >= 0, idx < 256, let r = h.pointee.realms[idx], let w = justHostStateIfAny(r)?.window else { return }
    w.observers.ioTaskQueued = false
    guard r.pointee.idl != nil else { return }
    let saved = h.pointee.realm
    if saved != r { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(saved.pointee.index)] == saved { justEnterRealm(h, saved) } }
    let observers = w.observers.intersection
    for o in observers where !o.queue.isEmpty {
        guard let ov = o.obj else { continue }
        let observerValue = justDupped(.obj(ov))
        let q = o.queue
        o.queue = []
        let arr = justObserverArray(h, q)
        let cb = justDupped(o.callback)
        let go = justObserverInvoke(h, cb, arr, observerValue)
        justFree(h, cb); justFree(h, arr)
        o.unregisterIfIdle(h, w.observers)
        justFree(h, observerValue)
        if !go { return }
    }
}

// MARK: - Public API

nonisolated public extension JustContext {
    /// HTML "update the rendering", after layout: gathers and broadcasts resize observations (ResizeObserver callbacks
    /// run now; deeper targets changed by a callback loop as the spec says), then runs the update intersection
    /// observations steps (IntersectionObserver callbacks run in a posted task). Reads `window.layout`. Returns the
    /// number of resize callbacks run and intersection entries queued.
    @discardableResult
    func runLayoutObservations() -> (resizeCallbacks: Int, intersectionEntries: Int) {
        live()
        let w = justHostWindow(realm)
        w.observers.frameRequested = false
        if w.observers.resize.isEmpty && w.observers.intersection.isEmpty { return (0, 0) }
        let saved = h.pointee.realm
        if saved != realm { justEnterRealm(h, realm) }
        defer { if h.pointee.realm != saved { justEnterRealm(h, saved) } }
        var calls = 0
        var depth = 0
        var guardRounds = 0
        while justResizeGather(w, depth: depth), guardRounds < 10_000 {
            guardRounds += 1
            calls += w.observers.resize.filter { !$0.active.isEmpty }.count
            guard let d = justResizeBroadcast(h, w) else { return (calls, 0) }
            depth = d
        }
        if w.observers.resize.contains(where: { $0.skipped }) { justObserversRequestUpdate(w) }
        let n = justIntersectionUpdate(h, w)
        return (calls, n)
    }

    /// Whether any Resize / Intersection observer of this realm has targets (the host can skip
    /// `runLayoutObservations` while false).
    var hasLayoutObservers: Bool {
        guard let w = justHostStateIfAny(realm)?.window else { return false }
        return !w.observers.resize.isEmpty || !w.observers.intersection.isEmpty
    }
}
