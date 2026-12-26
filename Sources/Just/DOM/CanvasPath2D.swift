// Path2D, CanvasPattern and the CanvasRenderingContext2D attributes for compositing, line shape, smoothing and shadows
// (HTML §4.12.5.1). IDL: Tools/just-idl/Overlay/dom-canvas-path2d.idl.

/// One step of a Path2D. The host builds the path from the steps in order.
nonisolated public enum JustCanvasPathSegment: Sendable {
    /// A path-building command with the same coordinates as `JustCanvasCommand.path`.
    case command(JustCanvasPathCommand, [Double])
    /// SVG path data (`new Path2D("M0 0L1 1")`); the host parses it and drops everything from the first error on.
    case svg(String)
    /// `addPath`: steps up to the matching pop are transformed by the matrix, inside the enclosing one.
    case pushTransform(JustCanvasTransform)
    case popTransform
}

/// A paint source the host registered for `createPattern`.
nonisolated public struct JustCanvasPatternSource: Sendable {
    public let id: Int
    public let originClean: Bool
    public init(id: Int, originClean: Bool) {
        self.id = id
        self.originClean = originClean
    }
}

nonisolated final class JustPath2DImpl: JustWrapperImpl {
    var segments: [JustCanvasPathSegment] = []

    func append(_ command: JustCanvasPathCommand, _ coordinates: [Double] = []) {
        if coordinates.allSatisfy(\.isFinite) { segments.append(.command(command, coordinates)) }
    }
}

nonisolated final class JustCanvasPatternImpl: JustWrapperImpl {
    let id: Int
    let originClean: Bool
    private(set) var transform = JustCanvasTransform.identity
    private(set) var revision: UInt64 = 0

    init(_ source: JustCanvasPatternSource) {
        id = source.id
        originClean = source.originClean
    }

    func setTransform(_ matrix: JustCanvasTransform) {
        transform = matrix
        revision &+= 1
    }
}

/// The six components of a DOMMatrix2DInit; nil after throwing for aliases that disagree.
nonisolated func justCanvasMatrix(_ h: JustHeapPtr, _ fields: JustIDLDict_DOMMatrix2DInit) -> JustCanvasTransform? {
    var matrix = JustIDLDict_DOMMatrixInit()
    matrix.a = fields.a; matrix.b = fields.b; matrix.c = fields.c
    matrix.d = fields.d; matrix.e = fields.e; matrix.f = fields.f
    matrix.m11 = fields.m11; matrix.m12 = fields.m12; matrix.m21 = fields.m21
    matrix.m22 = fields.m22; matrix.m41 = fields.m41; matrix.m42 = fields.m42
    guard let m = justMatrixFromDict(h, matrix) else { return nil }
    return JustCanvasTransform(a: m[0], b: m[1], c: m[4], d: m[5], e: m[12], f: m[13])
}

// MARK: - Path2D

private nonisolated func justPath2D(_ o: JustObjPtr) -> JustPath2DImpl { justImplOf(o, JustPath2DImpl.self) }

nonisolated func justImpl_Path2D_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ source: JustValue) -> JustValue {
    let path = JustPath2DImpl()
    if let other = justImplIfIs(h, source, "Path2D", JustPath2DImpl.self) {
        path.segments = other.segments
    } else if !source.isUndefined {
        guard let data = justToSwiftString(h, source) else { return .exception }
        path.segments = [.svg(data)]
    }
    return justImplNewWrapper(h, "Path2D", path, newTarget: newTarget)
}

nonisolated func justImpl_Path2D_addPath(_ h: JustHeapPtr, _ o: JustObjPtr, _ other: JustObjPtr,
                                         _ fields: JustIDLDict_DOMMatrix2DInit) {
    guard let matrix = justCanvasMatrix(h, fields), matrix.isFinite else { return }
    let added = justPath2D(other).segments
    guard !added.isEmpty else { return }
    let path = justPath2D(o)
    if matrix == .identity {
        path.segments.append(contentsOf: added)
    } else {
        path.segments.append(.pushTransform(matrix))
        path.segments.append(contentsOf: added)
        path.segments.append(.popTransform)
    }
}
nonisolated func justImpl_Path2D_closePath(_ h: JustHeapPtr, _ o: JustObjPtr) { justPath2D(o).append(.close) }
nonisolated func justImpl_Path2D_moveTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double) {
    justPath2D(o).append(.moveTo, [x, y])
}
nonisolated func justImpl_Path2D_lineTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double) {
    justPath2D(o).append(.lineTo, [x, y])
}
nonisolated func justImpl_Path2D_quadraticCurveTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ cx: Double, _ cy: Double, _ x: Double, _ y: Double) {
    justPath2D(o).append(.quadraticCurveTo, [cx, cy, x, y])
}
nonisolated func justImpl_Path2D_bezierCurveTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ c1x: Double, _ c1y: Double,
                                               _ c2x: Double, _ c2y: Double, _ x: Double, _ y: Double) {
    justPath2D(o).append(.bezierCurveTo, [c1x, c1y, c2x, c2y, x, y])
}
nonisolated func justImpl_Path2D_arcTo(_ h: JustHeapPtr, _ o: JustObjPtr, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ r: Double) {
    if let values = justCanvasArcToValues(h, x1, y1, x2, y2, r) { justPath2D(o).append(.arcTo, values) }
}
nonisolated func justImpl_Path2D_rect(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double, _ w: Double, _ height: Double) {
    justPath2D(o).append(.rect, [x, y, w, height])
}
nonisolated func justImpl_Path2D_roundRect(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double,
                                           _ w: Double, _ height: Double, _ radii: JustValue) {
    if let values = justCanvasRoundRectValues(h, x, y, w, height, radii) { justPath2D(o).append(.roundRect, values) }
}
nonisolated func justImpl_Path2D_arc(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double, _ r: Double,
                                     _ start: Double, _ end: Double, _ ccw: Bool) {
    if let values = justCanvasArcValues(h, x, y, r, start, end, ccw) { justPath2D(o).append(.arc, values) }
}
nonisolated func justImpl_Path2D_ellipse(_ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double, _ rx: Double, _ ry: Double,
                                         _ rotation: Double, _ start: Double, _ end: Double, _ ccw: Bool) {
    if let values = justCanvasEllipseValues(h, x, y, rx, ry, rotation, start, end, ccw) { justPath2D(o).append(.ellipse, values) }
}

nonisolated func justImpl_CanvasRenderingContext2D_fill_1(_ h: JustHeapPtr, _ o: JustObjPtr, _ path: JustObjPtr, _ rule: Int) {
    justCanvasState(o).send(.pathObject(justPath2D(path).segments, rule == 1 ? .fillEvenOdd : .fill))
}
nonisolated func justImpl_CanvasRenderingContext2D_stroke_1(_ h: JustHeapPtr, _ o: JustObjPtr, _ path: JustObjPtr) {
    justCanvasState(o).send(.pathObject(justPath2D(path).segments, .stroke))
}
nonisolated func justImpl_CanvasRenderingContext2D_clip_1(_ h: JustHeapPtr, _ o: JustObjPtr, _ path: JustObjPtr, _ rule: Int) {
    justCanvasState(o).send(.pathObject(justPath2D(path).segments, rule == 1 ? .clipEvenOdd : .clip))
}

// MARK: - CanvasPattern

nonisolated func justImpl_CanvasPattern_setTransform(_ h: JustHeapPtr, _ o: JustObjPtr, _ fields: JustIDLDict_DOMMatrix2DInit) {
    guard let matrix = justCanvasMatrix(h, fields), matrix.isFinite else { return }
    justImplOf(o, JustCanvasPatternImpl.self).setTransform(matrix)
}

nonisolated func justImpl_CanvasRenderingContext2D_createPattern(_ h: JustHeapPtr, _ o: JustObjPtr, _ image: JustObjPtr,
                                                                 _ repetition: JustValue) -> JustValue {
    guard let source = justCanvasImageSource(h, image) else { return .exception }
    let name = justDOMStr(h, repetition)
    let mode = name.isEmpty ? "repeat" : name
    guard ["repeat", "repeat-x", "repeat-y", "no-repeat"].contains(mode) else { return justThrowDOMException(h, "SyntaxError") }
    guard let pattern = justCanvasState(o).host?.canvasCreatePattern(source: source, repetition: mode) else { return .null }
    let clean = pattern.originClean && justCanvasRecord(h, source)?.originClean != false
    return justImplNewWrapper(h, "CanvasPattern", JustCanvasPatternImpl(JustCanvasPatternSource(id: pattern.id, originClean: clean)))
}

// MARK: - Drawing state attributes

/// A setter for a keyword attribute: unknown keywords are ignored.
private nonisolated func justCanvasSetKeyword(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue, _ allowed: Set<String>,
                                              _ field: WritableKeyPath<JustCanvasDrawingState, String>,
                                              _ command: (String) -> JustCanvasCommand?) {
    let name = justDOMStr(h, value)
    guard allowed.contains(name) else { return }
    let state = justCanvasState(o)
    state.drawing[keyPath: field] = name
    if let command = command(name) { state.send(command) }
}

private nonisolated func justCanvasSetNumber(_ o: JustObjPtr, _ value: Double, _ valid: Bool,
                                             _ field: WritableKeyPath<JustCanvasDrawingState, Double>,
                                             _ command: (Double) -> JustCanvasCommand) {
    guard value.isFinite, valid else { return }
    let state = justCanvasState(o)
    state.drawing[keyPath: field] = value
    state.send(command(value))
}

private nonisolated let justCanvasCompositeNames: Set<String> = [
    "source-over", "source-in", "source-out", "source-atop", "destination-over", "destination-in", "destination-out",
    "destination-atop", "lighter", "copy", "xor", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge",
    "color-burn", "hard-light", "soft-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity",
    "plus-lighter", "plus-darker",
]

nonisolated func justImpl_CanvasRenderingContext2D_get_lineCap(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.lineCap)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_lineCap(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) {
    justCanvasSetKeyword(h, o, value, ["butt", "round", "square"], \.lineCap) { .lineCap($0) }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_lineJoin(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.lineJoin)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_lineJoin(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) {
    justCanvasSetKeyword(h, o, value, ["round", "bevel", "miter"], \.lineJoin) { .lineJoin($0) }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_miterLimit(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double {
    justCanvasState(o).drawing.miterLimit
}
nonisolated func justImpl_CanvasRenderingContext2D_set_miterLimit(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: Double) {
    justCanvasSetNumber(o, value, value > 0, \.miterLimit) { .miterLimit($0) }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_globalCompositeOperation(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.composite)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_globalCompositeOperation(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) {
    justCanvasSetKeyword(h, o, value, justCanvasCompositeNames, \.composite) { .composite($0) }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_imageSmoothingEnabled(_ h: JustHeapPtr, _ o: JustObjPtr) -> Bool {
    justCanvasState(o).drawing.smoothing
}
nonisolated func justImpl_CanvasRenderingContext2D_set_imageSmoothingEnabled(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: Bool) {
    let state = justCanvasState(o)
    state.drawing.smoothing = value
    state.send(.imageSmoothing(value))
}
nonisolated func justImpl_CanvasRenderingContext2D_get_imageSmoothingQuality(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.smoothingQuality)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_imageSmoothingQuality(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) {
    justCanvasSetKeyword(h, o, value, ["low", "medium", "high"], \.smoothingQuality) { _ in nil }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_shadowOffsetX(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double {
    justCanvasState(o).drawing.shadowOffsetX
}
nonisolated func justImpl_CanvasRenderingContext2D_set_shadowOffsetX(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: Double) {
    justCanvasSetNumber(o, value, true, \.shadowOffsetX) { .shadowOffsetX($0) }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_shadowOffsetY(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double {
    justCanvasState(o).drawing.shadowOffsetY
}
nonisolated func justImpl_CanvasRenderingContext2D_set_shadowOffsetY(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: Double) {
    justCanvasSetNumber(o, value, true, \.shadowOffsetY) { .shadowOffsetY($0) }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_shadowBlur(_ h: JustHeapPtr, _ o: JustObjPtr) -> Double {
    justCanvasState(o).drawing.shadowBlur
}
nonisolated func justImpl_CanvasRenderingContext2D_set_shadowBlur(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: Double) {
    justCanvasSetNumber(o, value, value >= 0, \.shadowBlur) { .shadowBlur($0) }
}
nonisolated func justImpl_CanvasRenderingContext2D_get_shadowColor(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justDOMNewStr(h, justCanvasState(o).drawing.shadowColor)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_shadowColor(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) {
    let state = justCanvasState(o)
    guard let text = justToSwiftString(h, value), let color = state.host?.canvasColor(text) else { return }
    state.drawing.shadowColor = color
    state.send(.shadowColor(color))
}
