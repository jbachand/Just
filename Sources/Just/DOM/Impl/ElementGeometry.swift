/// Layout-backed numeric properties of an Element or HTMLElement.
public nonisolated enum JustElementMetric: Sendable {
    case offsetTop, offsetLeft, offsetWidth, offsetHeight
    case clientTop, clientLeft, clientWidth, clientHeight
    case scrollTop, scrollLeft, scrollWidth, scrollHeight
}

public nonisolated struct JustScrollableAxes: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let horizontal = JustScrollableAxes(rawValue: 1)
    public static let vertical = JustScrollableAxes(rawValue: 2)
}

public nonisolated enum JustScrollAlignment: String, Sendable {
    case start, center, end, nearest
}

/// Layout and scrolling for the attached document. Calls are on the runtime thread.
public nonisolated protocol JustElementGeometryHost: AnyObject {
    func metric(_ metric: JustElementMetric, of node: any JustHostNode) -> Double
    func scrollIntoView(_ node: any JustHostNode, block: JustScrollAlignment, inline: JustScrollAlignment, behavior: JustScrollBehavior)
    func offsetParent(of node: any JustHostNode) -> (any JustHostNode)?
    /// An omitted axis keeps its current position (or adds zero for a relative scroll).
    func scroll(_ node: any JustHostNode, left: Double?, top: Double?, relative: Bool, behavior: JustScrollBehavior)
    /// The quirks-mode body's potentially scrollable axes, based on its rendered box and computed overflow.
    func potentiallyScrollableBodyAxes(_ body: any JustHostNode) -> JustScrollableAxes
}

public nonisolated extension JustElementGeometryHost {
    func potentiallyScrollableBodyAxes(_ body: any JustHostNode) -> JustScrollableAxes { [] }
}

public nonisolated extension JustElementGeometryHost {
    func scrollIntoView(_ node: any JustHostNode, block: JustScrollAlignment, inline: JustScrollAlignment, behavior: JustScrollBehavior) {}
}

nonisolated extension JustContext {
    public var elementGeometryHost: (any JustElementGeometryHost)? {
        get { withRealm { justDOMPage(h).elementGeometryHost } }
        set { withRealm { justDOMPage(h).elementGeometryHost = newValue } }
    }
}

private nonisolated func justElementGeometry(_ h: JustHeapPtr, _ node: any JustHostNode) -> (any JustElementGeometryHost)? {
    let root = justDOMRoot(node, composed: true)
    guard root.justKind == .document else { return nil }
    return justDOMEventPage(h, for: root)?.elementGeometryHost
}

private nonisolated func justElementMetric(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                           _ metric: JustElementMetric) -> Double {
    let node = justDOMN(object)
    guard let host = justElementGeometry(h, node) else { return 0 }
    if let document = node.justOwnerDocument, document.justCompatMode == "BackCompat",
       let root = justDOMDocumentElement(document) {
        switch metric {
        case .scrollLeft, .scrollTop:
            if node === root { return 0 }
            if node === justDOMDocBody(document), !host.potentiallyScrollableBodyAxes(node).contains([.horizontal, .vertical]) {
                return host.metric(metric, of: root)
            }
        case .scrollWidth, .scrollHeight:
            if node === justDOMDocBody(document),
               !host.potentiallyScrollableBodyAxes(node).contains(metric == .scrollWidth ? .horizontal : .vertical) {
                return host.metric(metric, of: root)
            }
        default: break
        }
    }
    return host.metric(metric, of: node)
}

private nonisolated func justElementLongMetric(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                               _ metric: JustElementMetric) -> Int32 {
    let rounded = justScrollFinite(justElementMetric(h, object, metric)).rounded()
    return Int32(max(Double(Int32.min), min(Double(Int32.max), rounded)))
}

private nonisolated func justElementScroll(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                           left: Double?, top: Double?, relative: Bool = false,
                                           behavior: JustScrollBehavior = .auto, propertySetter: Bool = false) {
    var node = justDOMN(object)
    guard let host = justElementGeometry(h, node) else { return }
    if let document = node.justOwnerDocument, document.justCompatMode == "BackCompat",
       let root = justDOMDocumentElement(document) {
        if node === root { return }
        if node === justDOMDocBody(document) {
            let axes = host.potentiallyScrollableBodyAxes(node)
            if propertySetter ? !axes.contains([.horizontal, .vertical]) : axes.isEmpty { node = root }
        }
    }
    host.scroll(node, left: left.map(justScrollFinite), top: top.map(justScrollFinite),
                relative: relative, behavior: behavior)
}

nonisolated func justImpl_Document_get_scrollingElement(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    let document = justDOMN(object)
    if document.justCompatMode != "BackCompat" { return justDOMWrapOrNull(h, justDOMDocumentElement(document)) }
    guard let body = justDOMDocBody(document),
          justElementGeometry(h, body)?.potentiallyScrollableBodyAxes(body).isEmpty != false else { return .null }
    return justDOMWrap(h, body)
}

private nonisolated func justElementScrollOptions(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                  _ options: JustIDLDict_ScrollToOptions, relative: Bool = false) {
    let behavior: JustScrollBehavior = options.behavior == 2 ? .smooth : options.behavior == 1 ? .instant : .auto
    justElementScroll(h, object, left: options.left, top: options.top, relative: relative, behavior: behavior)
}

nonisolated func justImpl_Element_scroll_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ options: JustIDLDict_ScrollToOptions) {
    justElementScrollOptions(h, o, options)
}
nonisolated func justImpl_Element_scroll_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ x: Double, _ y: Double) {
    justElementScroll(h, o, left: x, top: y)
}
nonisolated func justImpl_Element_scrollTo_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ options: JustIDLDict_ScrollToOptions) {
    justElementScrollOptions(h, o, options)
}
nonisolated func justImpl_Element_scrollTo_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ x: Double, _ y: Double) {
    justElementScroll(h, o, left: x, top: y)
}
nonisolated func justImpl_Element_scrollBy_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ options: JustIDLDict_ScrollToOptions) {
    justElementScrollOptions(h, o, options, relative: true)
}
nonisolated func justImpl_Element_scrollBy_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ x: Double, _ y: Double) {
    justElementScroll(h, o, left: x, top: y, relative: true)
}
nonisolated func justImpl_Element_get_scrollLeft(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justElementMetric(h, o, .scrollLeft)
}
nonisolated func justImpl_Element_set_scrollLeft(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ left: Double) {
    justElementScroll(h, o, left: left, top: nil, propertySetter: true)
}
nonisolated func justImpl_Element_get_scrollTop(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justElementMetric(h, o, .scrollTop)
}
nonisolated func justImpl_Element_set_scrollTop(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ top: Double) {
    justElementScroll(h, o, left: nil, top: top, propertySetter: true)
}
nonisolated func justImpl_Element_get_scrollWidth(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .scrollWidth)
}
nonisolated func justImpl_Element_get_scrollHeight(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .scrollHeight)
}
nonisolated func justImpl_Element_get_clientTop(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .clientTop)
}
nonisolated func justImpl_Element_get_clientLeft(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .clientLeft)
}
nonisolated func justImpl_Element_get_clientWidth(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .clientWidth)
}
nonisolated func justImpl_Element_get_clientHeight(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .clientHeight)
}
nonisolated func justImpl_HTMLElement_get_offsetParent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let node = justDOMN(o)
    return justDOMWrapOrNull(h, justElementGeometry(h, node)?.offsetParent(of: node))
}
nonisolated func justImpl_HTMLElement_get_offsetTop(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .offsetTop)
}
nonisolated func justImpl_HTMLElement_get_offsetLeft(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .offsetLeft)
}
nonisolated func justImpl_HTMLElement_get_offsetWidth(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .offsetWidth)
}
nonisolated func justImpl_HTMLElement_get_offsetHeight(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    justElementLongMetric(h, o, .offsetHeight)
}

nonisolated func justImpl_Element_scrollIntoView(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ arg: JustValue) {
    let node = justDOMN(o)
    var d = JustIDLDict_ScrollIntoViewOptions()
    if arg.isObj {
        defer { justIDLFree_ScrollIntoViewOptions(h, &d) }
        guard justIDLConvert_ScrollIntoViewOptions(h, arg, &d) else { return }
    } else if !arg.isUndefined && !arg.isNull && !justToBoolean(arg) {
        d.block = 2
    }
    func align(_ v: Int) -> JustScrollAlignment {
        switch v { case 0: return .start; case 1: return .center; case 2: return .end; default: return .nearest }
    }
    justElementGeometry(h, node)?.scrollIntoView(node, block: align(d.block), inline: align(d.inline),
                                                 behavior: d.behavior == 2 ? .smooth : d.behavior == 1 ? .instant : .auto)
}
nonisolated func justImpl_Element_scrollIntoViewIfNeeded(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ center: Bool) {
    let node = justDOMN(o)
    justElementGeometry(h, node)?.scrollIntoView(node, block: center ? .center : .nearest, inline: center ? .center : .nearest, behavior: .auto)
}
