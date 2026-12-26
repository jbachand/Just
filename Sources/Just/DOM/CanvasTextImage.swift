// Text and image drawing over the native canvas backend.

nonisolated public struct JustCanvasTextStyle: Sendable {
    public internal(set) var font = "10px sans-serif"
    public internal(set) var alignment = "start"
    public internal(set) var baseline = "alphabetic"
    public internal(set) var direction = "inherit"
}

nonisolated public enum JustCanvasImageResult: Sendable {
    case unavailable
    case drawn(originClean: Bool)
}

/// Canvas buffers belong to the host node even after adoption into a different realm.
nonisolated func justCanvasRecord(_ h: JustHeapPtr, _ node: JustHostNode) -> JustCanvasState? {
    let key = ObjectIdentifier(node)
    let current = h.pointee.realm
    if let record = justHostStateIfAny(current)?.page?.canvas?.records[key], record.node === node { return record }
    for index in 0..<256 {
        guard let realm = h.pointee.realms[index], realm != current,
              let record = justHostStateIfAny(realm)?.page?.canvas?.records[key], record.node === node else { continue }
        return record
    }
    return nil
}

/// The canvas must have a native 2D record in its own active document, even when detached.
nonisolated func justCanvasTextureRecord(_ h: JustHeapPtr, _ canvas: JustHostNode) -> JustCanvasState? {
    let page = justDOMPage(h)
    guard let document = page.document, canvas.justOwnerDocument === document,
          let record = page.canvas?.records[ObjectIdentifier(canvas)], record.node === canvas,
          record.originClean, record.textureSourceVerified else { return nil }
    return record
}

nonisolated func justImpl_CanvasRenderingContext2D_get_font(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.text.font)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_font(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    let state = justCanvasState(o)
    guard let font = state.host?.canvasFont(justDOMStr(h, value)) else { return }
    state.drawing.text.font = font
    state.send(.textFont(font))
}
nonisolated func justImpl_CanvasRenderingContext2D_get_textAlign(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.text.alignment)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_textAlign(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    let name = justDOMStr(h, value)
    guard ["start", "end", "left", "right", "center"].contains(name) else { return }
    let state = justCanvasState(o)
    state.drawing.text.alignment = name
    state.send(.textAlign(name))
}
nonisolated func justImpl_CanvasRenderingContext2D_get_textBaseline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.text.baseline)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_textBaseline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    let name = justDOMStr(h, value)
    guard ["top", "hanging", "middle", "alphabetic", "ideographic", "bottom"].contains(name) else { return }
    let state = justCanvasState(o)
    state.drawing.text.baseline = name
    state.send(.textBaseline(name))
}
nonisolated func justImpl_CanvasRenderingContext2D_get_direction(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.text.direction)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_direction(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    let name = justDOMStr(h, value)
    guard ["inherit", "ltr", "rtl"].contains(name) else { return }
    let state = justCanvasState(o)
    state.drawing.text.direction = name
    state.send(.textDirection(name))
}

private nonisolated func justCanvasPaintText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                             _ text: JustValue, _ x: Double, _ y: Double, _ width: Double?, stroke: Bool) {
    guard x.isFinite, y.isFinite, width.map({ $0.isFinite && $0 > 0 }) != false else { return }
    justCanvasState(o).send(.paintText(justDOMStr(h, text), x: x, y: y, maxWidth: width, stroke: stroke))
}

nonisolated func justImpl_CanvasRenderingContext2D_fillText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                            _ text: JustValue, _ x: Double, _ y: Double, _ width: Double?) {
    justCanvasPaintText(h, o, text, x, y, width, stroke: false)
}
nonisolated func justImpl_CanvasRenderingContext2D_strokeText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                              _ text: JustValue, _ x: Double, _ y: Double, _ width: Double?) {
    justCanvasPaintText(h, o, text, x, y, width, stroke: true)
}

private nonisolated final class JustCanvasTextMetrics: JustWrapperImpl {
    let values: [Double]
    init(_ values: [Double]) { self.values = values }
}

nonisolated func justImpl_CanvasRenderingContext2D_measureText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                               _ text: JustValue) -> JustValue {
    let state = justCanvasState(o)
    let values = state.host?.canvasMeasureText(justDOMStr(h, text), style: state.drawing.text) ?? []
    let metrics = (0..<12).map { index in index < values.count && values[index].isFinite ? values[index] : 0 }
    return justImplNewWrapper(h, "TextMetrics", JustCanvasTextMetrics(metrics))
}

private nonisolated func justCanvasMetric(_ o: UnsafeMutablePointer<JustObject>, _ index: Int) -> Double {
    justImplOf(o, JustCanvasTextMetrics.self).values[index]
}
nonisolated func justImpl_TextMetrics_get_width(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 0) }
nonisolated func justImpl_TextMetrics_get_actualBoundingBoxLeft(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 1) }
nonisolated func justImpl_TextMetrics_get_actualBoundingBoxRight(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 2) }
nonisolated func justImpl_TextMetrics_get_fontBoundingBoxAscent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 3) }
nonisolated func justImpl_TextMetrics_get_fontBoundingBoxDescent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 4) }
nonisolated func justImpl_TextMetrics_get_actualBoundingBoxAscent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 5) }
nonisolated func justImpl_TextMetrics_get_actualBoundingBoxDescent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 6) }
nonisolated func justImpl_TextMetrics_get_emHeightAscent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 7) }
nonisolated func justImpl_TextMetrics_get_emHeightDescent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 8) }
nonisolated func justImpl_TextMetrics_get_hangingBaseline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 9) }
nonisolated func justImpl_TextMetrics_get_alphabeticBaseline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 10) }
nonisolated func justImpl_TextMetrics_get_ideographicBaseline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justCanvasMetric(o, 11) }

/// The node of a CanvasImageSource argument; nil after throwing (not an image source, or an empty canvas).
nonisolated func justCanvasImageSource(_ h: JustHeapPtr, _ sourceObject: UnsafeMutablePointer<JustObject>) -> JustHostNode? {
    let source = justDOMN(sourceObject)
    let name = source.justLocalName
    let html = justDOMIsHTML(source)
    guard (html && ["img", "canvas", "video"].contains(name)) ||
          (name == "image" && source.justNamespaceURI == "http://www.w3.org/2000/svg") else {
        _ = justThrow(h, .typeError, "The image argument is not a supported canvas image source.")
        return nil
    }
    if html && name == "canvas",
       justImpl_HTMLCanvasElement_get_width(h, sourceObject) == 0 || justImpl_HTMLCanvasElement_get_height(h, sourceObject) == 0 {
        justThrowDOMException(h, "InvalidStateError")
        return nil
    }
    return source
}

private nonisolated func justCanvasDrawSource(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                              _ sourceObject: UnsafeMutablePointer<JustObject>, _ coordinates: [Double]) {
    guard let source = justCanvasImageSource(h, sourceObject) else { return }
    let name = source.justLocalName
    guard coordinates.allSatisfy(\.isFinite) else { return }
    let state = justCanvasState(o)
    guard let target = state.node, let host = state.host,
          case .drawn(let originClean) = host.canvasDrawImage(target, source: source, coordinates: coordinates) else { return }
    if name != "canvas" || justCanvasTextureRecord(h, source) == nil { state.textureSourceVerified = false }
    if !originClean || (name == "canvas" && justCanvasRecord(h, source)?.originClean == false) {
        state.originClean = false
    }
}

nonisolated func justImpl_CanvasRenderingContext2D_drawImage_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                               _ source: UnsafeMutablePointer<JustObject>, _ x: Double, _ y: Double) {
    justCanvasDrawSource(h, o, source, [x, y])
}
nonisolated func justImpl_CanvasRenderingContext2D_drawImage_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                               _ source: UnsafeMutablePointer<JustObject>,
                                                               _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
    justCanvasDrawSource(h, o, source, [x, y, width, height])
}
nonisolated func justImpl_CanvasRenderingContext2D_drawImage_2(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                               _ source: UnsafeMutablePointer<JustObject>,
                                                               _ sx: Double, _ sy: Double, _ sw: Double, _ sh: Double,
                                                               _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
    justCanvasDrawSource(h, o, source, [sx, sy, sw, sh, x, y, width, height])
}
