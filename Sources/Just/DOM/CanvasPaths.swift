nonisolated public enum JustCanvasPathCommand: Sendable {
    case begin, close, moveTo, lineTo, quadraticCurveTo, bezierCurveTo, rect, roundRect, arc, arcTo, ellipse
    case fill, fillEvenOdd, stroke, clip, clipEvenOdd
}

private nonisolated func sendCanvasPath(_ o: JustObjPtr, _ command: JustCanvasPathCommand, _ coordinates: [Double] = []) {
    if coordinates.allSatisfy(\.isFinite) { justCanvasState(o).send(.path(command, coordinates)) }
}

/// Coordinates of an arc segment; nil when a value is not finite (no-op) or after throwing for a negative radius.
nonisolated func justCanvasArcValues(_ h: JustHeapPtr, _ x: Double, _ y: Double, _ r: Double,
                                     _ start: Double, _ end: Double, _ ccw: Bool) -> [Double]? {
    let values = [x, y, r, start, end, ccw ? 1 : 0]
    guard values.allSatisfy(\.isFinite) else { return nil }
    guard r >= 0 else { _ = justThrowDOMException(h, "IndexSizeError"); return nil }
    return values
}
nonisolated func justCanvasArcToValues(_ h: JustHeapPtr, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double,
                                       _ r: Double) -> [Double]? {
    let values = [x1, y1, x2, y2, r]
    guard values.allSatisfy(\.isFinite) else { return nil }
    guard r >= 0 else { _ = justThrowDOMException(h, "IndexSizeError"); return nil }
    return values
}
nonisolated func justCanvasEllipseValues(_ h: JustHeapPtr, _ x: Double, _ y: Double, _ rx: Double, _ ry: Double,
                                         _ rotation: Double, _ start: Double, _ end: Double, _ ccw: Bool) -> [Double]? {
    let values = [x, y, rx, ry, rotation, start, end, ccw ? 1 : 0]
    guard values.allSatisfy(\.isFinite) else { return nil }
    guard rx >= 0 && ry >= 0 else { _ = justThrowDOMException(h, "IndexSizeError"); return nil }
    return values
}

nonisolated func justImpl_CanvasRenderingContext2D_beginPath(_ h: JustHeapPtr, _ o: JustObjPtr) {
    sendCanvasPath(o, .begin)
}
nonisolated func justImpl_CanvasRenderingContext2D_closePath(_ h: JustHeapPtr, _ o: JustObjPtr) {
    sendCanvasPath(o, .close)
}
nonisolated func justImpl_CanvasRenderingContext2D_moveTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double) {
    sendCanvasPath(o, .moveTo, [x, y])
}
nonisolated func justImpl_CanvasRenderingContext2D_lineTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double) {
    sendCanvasPath(o, .lineTo, [x, y])
}
nonisolated func justImpl_CanvasRenderingContext2D_quadraticCurveTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ cx: Double, _ cy: Double, _ x: Double, _ y: Double) {
    sendCanvasPath(o, .quadraticCurveTo, [cx, cy, x, y])
}
nonisolated func justImpl_CanvasRenderingContext2D_bezierCurveTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ c1x: Double, _ c1y: Double, _ c2x: Double, _ c2y: Double, _ x: Double, _ y: Double) {
    sendCanvasPath(o, .bezierCurveTo, [c1x, c1y, c2x, c2y, x, y])
}
nonisolated func justImpl_CanvasRenderingContext2D_rect(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double, _ w: Double, _ height: Double) {
    sendCanvasPath(o, .rect, [x, y, w, height])
}
nonisolated func justImpl_CanvasRenderingContext2D_arc(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double, _ r: Double, _ start: Double, _ end: Double, _ ccw: Bool) {
    guard let values = justCanvasArcValues(h, x, y, r, start, end, ccw) else { return }
    justCanvasState(o).send(.path(.arc, values))
}
nonisolated func justImpl_CanvasRenderingContext2D_arcTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ r: Double) {
    guard let values = justCanvasArcToValues(h, x1, y1, x2, y2, r) else { return }
    justCanvasState(o).send(.path(.arcTo, values))
}
nonisolated func justImpl_CanvasRenderingContext2D_ellipse(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ rotation: Double, _ start: Double, _ end: Double, _ ccw: Bool) {
    guard let values = justCanvasEllipseValues(h, x, y, rx, ry, rotation, start, end, ccw) else { return }
    justCanvasState(o).send(.path(.ellipse, values))
}
nonisolated func justImpl_CanvasRenderingContext2D_fill_0(_ h: JustHeapPtr, _ o: JustObjPtr, _ rule: Int) {
    sendCanvasPath(o, rule == 1 ? .fillEvenOdd : .fill)
}
nonisolated func justImpl_CanvasRenderingContext2D_stroke_0(_ h: JustHeapPtr, _ o: JustObjPtr) {
    sendCanvasPath(o, .stroke)
}
nonisolated func justImpl_CanvasRenderingContext2D_clip_0(_ h: JustHeapPtr, _ o: JustObjPtr, _ rule: Int) {
    sendCanvasPath(o, rule == 1 ? .clipEvenOdd : .clip)
}
