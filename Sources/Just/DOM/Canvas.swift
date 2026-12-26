import Foundation

nonisolated public enum JustCanvasCommand: Sendable {
    case reset, save, restore
    case lineDash([Double]), lineDashOffset(Double)
    case path(JustCanvasPathCommand, [Double])
    /// Fill, stroke or clip (the command) a Path2D. The context's own current path is not touched.
    case pathObject([JustCanvasPathSegment], JustCanvasPathCommand)
    case lineCap(String), lineJoin(String), miterLimit(Double)
    case composite(String), imageSmoothing(Bool)
    case shadowColor(String), shadowBlur(Double), shadowOffsetX(Double), shadowOffsetY(Double)
    /// A pattern the host registered (`canvasCreatePattern`) with its CanvasPattern.setTransform matrix.
    case fillStylePattern(Int, JustCanvasTransform), strokeStylePattern(Int, JustCanvasTransform)
    case fillStyle(String), strokeStyle(String), alpha(Double), lineWidth(Double)
    case fillStyleGradient(JustCanvasGradient), strokeStyleGradient(JustCanvasGradient)
    case clearRect(JustLayoutRect), fillRect(JustLayoutRect), strokeRect(JustLayoutRect)
    /// A snapshot of the full, tightly packed RGBA8 source, with a dirty rectangle in source coordinates.
    case putImageData([UInt8], width: Int, height: Int, x: Int, y: Int,
                      dirtyX: Int, dirtyY: Int, dirtyWidth: Int, dirtyHeight: Int)
    case translate(Double, Double), scale(Double, Double), rotate(Double)
    case transform(JustCanvasTransform), setTransform(JustCanvasTransform)
    case textFont(String), textAlign(String), textBaseline(String), textDirection(String)
    case paintText(String, x: Double, y: Double, maxWidth: Double?, stroke: Bool)
}

nonisolated public struct JustCanvasTransform: Equatable, Sendable {
    public let a: Double, b: Double, c: Double, d: Double, e: Double, f: Double

    static let identity = Self(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)
    var isFinite: Bool { a.isFinite && b.isFinite && c.isFinite && d.isFinite && e.isFinite && f.isFinite }

    /// Canvas applies a new transform on the right of the current matrix.
    func appending(_ next: Self) -> Self {
        Self(a: a * next.a + c * next.b, b: b * next.a + d * next.b,
             c: a * next.c + c * next.d, d: b * next.c + d * next.d,
             e: a * next.e + c * next.f + e, f: b * next.e + d * next.f + f)
    }
}

/// A graphics backend for the window's native canvas bindings. Pixels are unpremultiplied RGBA in row order.
nonisolated public protocol JustCanvasHost: AnyObject {
    func canvasColor(_ value: String) -> String?
    func canvasDraw(_ canvas: JustHostNode, _ command: JustCanvasCommand)
    func canvasPixels(_ canvas: JustHostNode, x: Int, y: Int, width: Int, height: Int) -> [UInt8]?
    func canvasDataURL(_ canvas: JustHostNode, type: String, quality: Double?) -> String?
    /// Capture the current bitmap and return its encoder. Encoding may run off the page thread.
    func canvasBlobEncoding(_ canvas: JustHostNode, type: String, quality: Double?) -> JustCanvasImageEncoding?
    func canvasFont(_ value: String) -> String?
    func canvasMeasureText(_ text: String, style: JustCanvasTextStyle) -> [Double]?
    func canvasDrawImage(_ canvas: JustHostNode, source: JustHostNode, coordinates: [Double]) -> JustCanvasImageResult
    /// Register the source's current pixels as a repeating paint. nil: the source has no pixels yet.
    func canvasCreatePattern(source: JustHostNode, repetition: String) -> JustCanvasPatternSource?
}

nonisolated public extension JustCanvasHost {
    func canvasBlobEncoding(_ canvas: JustHostNode, type: String, quality: Double?) -> JustCanvasImageEncoding? {
        guard let url = canvasDataURL(canvas, type: type, quality: quality) else { return nil }
        return justCanvasDataURLEncoding(url)
    }
    func canvasFont(_ value: String) -> String? { nil }
    func canvasMeasureText(_ text: String, style: JustCanvasTextStyle) -> [Double]? { nil }
    func canvasDrawImage(_ canvas: JustHostNode, source: JustHostNode, coordinates: [Double]) -> JustCanvasImageResult { .unavailable }
    func canvasCreatePattern(source: JustHostNode, repetition: String) -> JustCanvasPatternSource? { nil }
}

/// The optional GL backend uses the canvas's DOM wrapper and the engine's ordinary context selection.
nonisolated public protocol JustCanvasWebGLHost: AnyObject {
    /// Returns an owned JavaScript value. Return null when a drawing buffer could not be created.
    func makeContext(in context: JustContext, canvas: JustValue, version: Int, options: JustValue) -> JustValue
    func dataURL(in context: JustContext, canvas: JustValue, type: String, quality: Double?) -> JustValue
    func canvasResized(_ node: JustHostNode)
}

nonisolated private struct JustCanvasWebGLSelection {
    weak var node: JustHostNode?
    let version: Int
}

nonisolated final class JustCanvasRealmState {
    weak var host: JustCanvasHost?
    weak var webGLHost: JustCanvasWebGLHost?
    weak var webGLContext: JustContext?
    weak var runtime: JustRuntime?
    var serializationWake: (@Sendable () -> Void)?
    fileprivate var webGLSelections: [ObjectIdentifier: JustCanvasWebGLSelection] = [:]
    fileprivate var webGLPruneThreshold = 32
    fileprivate var creatingWebGL: Set<ObjectIdentifier> = []
    var records: [ObjectIdentifier: JustCanvasState] = [:]
    fileprivate var pruneThreshold = 32
}

nonisolated extension JustContext {
    /// Optional wake for embedders that pump the page without blocking in runLoop.
    public var canvasSerializationWake: (@Sendable () -> Void)? {
        get { withRealm { justDOMPage(h).canvas?.serializationWake } }
        set {
            withRealm {
                let page = justDOMPage(h)
                let state = page.canvas ?? JustCanvasRealmState()
                state.serializationWake = newValue
                page.canvas = state
            }
        }
    }

    public var canvasWebGLHost: JustCanvasWebGLHost? {
        get { withRealm { justDOMPage(h).canvas?.webGLHost } }
        set {
            withRealm {
                let page = justDOMPage(h)
                let state = page.canvas ?? JustCanvasRealmState()
                state.webGLHost = newValue
                state.webGLContext = newValue == nil ? nil : self
                state.runtime = owner
                page.canvas = state
            }
        }
    }

    /// Reads a current, owned 2D bitmap for an optional GPU host. The pixels are unpremultiplied RGBA.
    public func canvasTexturePixels(_ canvas: JustHostNode, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0, width <= 16_777_216 / height else { return nil }
        return withRealm {
            guard let source = justCanvasTextureRecord(h, canvas),
                  let pixels = source.host?.canvasPixels(canvas, x: 0, y: 0, width: width, height: height),
                  pixels.count == width * height * 4 else { return nil }
            return pixels
        }
    }

    public var canvasHost: JustCanvasHost? {
        get { withRealm { justDOMPage(h).canvas?.host } }
        set {
            withRealm {
                let page = justDOMPage(h)
                let state = page.canvas ?? JustCanvasRealmState()
                state.host = newValue
                state.runtime = owner
                page.canvas = state
            }
        }
    }
}

nonisolated struct JustCanvasDrawingState {
    var fillStyle = JustCanvasPaintStyle.color("#000000")
    var strokeStyle = JustCanvasPaintStyle.color("#000000")
    var alpha = 1.0
    var lineWidth = 1.0
    var lineDash: [Double] = []
    var lineDashOffset = 0.0
    var lineCap = "butt"
    var lineJoin = "miter"
    var miterLimit = 10.0
    var composite = "source-over"
    var smoothing = true
    var smoothingQuality = "low"
    var shadowColor = "rgba(0, 0, 0, 0)"
    var shadowBlur = 0.0
    var shadowOffsetX = 0.0
    var shadowOffsetY = 0.0
    var transform = JustCanvasTransform.identity
    var text = JustCanvasTextStyle()
}

/// Drawing state belongs to the host node, even if its JS wrappers are swept.
nonisolated final class JustCanvasState {
    weak var node: JustHostNode?
    weak var host: JustCanvasHost?
    weak var wrapper: JustCanvas2DImpl?
    var drawing = JustCanvasDrawingState()
    var stack: [JustCanvasDrawingState] = []
    private var appliedFillGradient: UInt64?
    private var appliedStrokeGradient: UInt64?
    var originClean = true
    /// The texture path accepts procedural 2D drawing and copies of a verified, owned 2D canvas.
    var textureSourceVerified = true
    /// The current default path, flattened in device space, for isPointInPath / isPointInStroke (DOM/CanvasHitTest.swift).
    var geometry = JustCanvasGeometry()

    init(node: JustHostNode, host: JustCanvasHost) {
        self.node = node
        self.host = host
    }

    func send(_ command: JustCanvasCommand) {
        if case .path(let c, let v) = command, !justCanvasHitTestLegacy { geometry.apply(c, v, drawing.transform) }
        guard let node, let host else { return }
        switch command {
        case .fillRect, .path(.fill, _), .path(.fillEvenOdd, _), .pathObject(_, .fill), .pathObject(_, .fillEvenOdd):
            applyGradient(stroke: false)
        case .strokeRect, .path(.stroke, _), .pathObject(_, .stroke):
            applyGradient(stroke: true)
        case .paintText(_, _, _, _, let stroke):
            applyGradient(stroke: stroke)
        case .reset, .restore:
            appliedFillGradient = nil
            appliedStrokeGradient = nil
        default: break
        }
        host.canvasDraw(node, command)
    }

    func setPaint(_ style: JustCanvasPaintStyle, stroke: Bool) {
        if stroke {
            drawing.strokeStyle = style
            appliedStrokeGradient = nil
        } else {
            drawing.fillStyle = style
            appliedFillGradient = nil
        }
        switch style {
        case .color(let color): send(stroke ? .strokeStyle(color) : .fillStyle(color))
        case .gradient, .pattern: applyGradient(stroke: stroke)
        }
    }

    private func applyGradient(stroke: Bool) {
        let style = stroke ? drawing.strokeStyle : drawing.fillStyle
        guard let node, let host else { return }
        let revision: UInt64
        let command: () -> JustCanvasCommand
        switch style {
        case .color: return
        case .gradient(let gradient):
            revision = gradient.revision
            command = { stroke ? .strokeStyleGradient(gradient.snapshot) : .fillStyleGradient(gradient.snapshot) }
        case .pattern(let pattern):
            revision = pattern.revision
            command = { stroke ? .strokeStylePattern(pattern.id, pattern.transform) : .fillStylePattern(pattern.id, pattern.transform) }
        }
        guard revision != (stroke ? appliedStrokeGradient : appliedFillGradient) else { return }
        host.canvasDraw(node, command())
        if stroke { appliedStrokeGradient = revision }
        else { appliedFillGradient = revision }
    }

    func reset(_ h: JustHeapPtr) {
        drawing = JustCanvasDrawingState()
        stack.removeAll()
        geometry.clear()
        wrapper?.pruneGradientReferences(h)
        originClean = true
        textureSourceVerified = true
        send(.reset)
    }

    func appendTransform(_ matrix: JustCanvasTransform, command: JustCanvasCommand) {
        guard matrix.isFinite else { return }
        drawing.transform = drawing.transform.appending(matrix)
        send(command)
    }

    func replaceTransform(_ matrix: JustCanvasTransform) {
        guard matrix.isFinite else { return }
        drawing.transform = matrix
        send(.setTransform(matrix))
    }
}

nonisolated final class JustCanvas2DImpl: JustWrapperImpl {
    let canvas: JustHostNode
    let state: JustCanvasState
    private var retainedGradients: [ObjectIdentifier: JustRetained] = [:]

    init(canvas: JustHostNode, state: JustCanvasState) {
        self.canvas = canvas
        self.state = state
    }

    /// Saved states and the active fill/stroke styles share their gradient objects.
    func updateGradientReferences(_ h: JustHeapPtr) {
        var selected: [ObjectIdentifier: JustWrapperImpl] = [:]
        func collect(_ drawing: JustCanvasDrawingState) {
            if let fill = drawing.fillStyle.object { selected[ObjectIdentifier(fill)] = fill }
            if let stroke = drawing.strokeStyle.object { selected[ObjectIdentifier(stroke)] = stroke }
        }
        collect(state.drawing)
        for drawing in state.stack { collect(drawing) }
        for key in retainedGradients.keys where selected[key] == nil {
            if var value = retainedGradients.removeValue(forKey: key) { value.release(h) }
        }
        for (key, gradient) in selected where retainedGradients[key] == nil {
            if let object = gradient.obj { retainedGradients[key] = .retain(.obj(object)) }
        }
    }

    func pruneGradientReferences(_ h: JustHeapPtr) {
        if !retainedGradients.isEmpty { updateGradientReferences(h) }
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for value in retainedGradients.values { value.trace(visit, ctx) }
    }

    override func release(_ h: JustHeapPtr) {
        let values = retainedGradients
        retainedGradients.removeAll()
        for var value in values.values { value.release(h) }
    }
}

/// Canvas dimensions reset the backing bitmap and the drawing state, even when set to the same value.
nonisolated func justCanvasAttributeChanged(_ h: JustHeapPtr, _ node: JustHostNode, _ attribute: JustHostAttribute) {
    guard attribute.namespaceURI == nil, attribute.localName == "width" || attribute.localName == "height",
          node.justLocalName == "canvas", justDOMIsHTML(node) else { return }
    if let realm = justDOMPage(h).canvas,
       realm.webGLSelections[ObjectIdentifier(node)]?.node === node {
        realm.webGLHost?.canvasResized(node)
    } else {
        justCanvasRecord(h, node)?.reset(h)
    }
}

nonisolated func justImpl_HTMLCanvasElement_get_width(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justReflectGetULong(h, o, "width", 300, .plain)
}
nonisolated func justImpl_HTMLCanvasElement_set_width(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32) {
    justReflectSetULong(h, o, "width", value, 300, .plain)
}
nonisolated func justImpl_HTMLCanvasElement_get_height(_ h: JustHeapPtr, _ o: JustHTMLElementObject) -> UInt32 {
    justReflectGetULong(h, o, "height", 150, .plain)
}
nonisolated func justImpl_HTMLCanvasElement_set_height(_ h: JustHeapPtr, _ o: JustHTMLElementObject, _ value: UInt32) {
    justReflectSetULong(h, o, "height", value, 150, .plain)
}

nonisolated func justImpl_HTMLCanvasElement_getContext(_ h: JustHeapPtr, _ o: JustHTMLElementObject,
                                                      _ kind: JustValue, _ options: JustValue) -> JustValue {
    let node = justDOMN(o)
    guard let realm = justDOMPage(h).canvas else { return .null }
    let key = ObjectIdentifier(node)
    let name = justDOMStr(h, kind)
    let selection = realm.webGLSelections[key].flatMap { $0.node === node ? $0 : nil }
    if name != "2d" {
        guard name == "webgl" || name == "experimental-webgl" || name == "webgl2",
              justCanvasRecord(h, node) == nil, let backend = realm.webGLHost,
              let context = realm.webGLContext else { return .null }
        let version = name == "webgl2" ? 2 : 1
        guard selection == nil || selection?.version == version else { return .null }
        guard realm.creatingWebGL.insert(key).inserted else { return .null }
        defer { realm.creatingWebGL.remove(key) }
        let value = backend.makeContext(in: context, canvas: .obj(o), version: version, options: options)
        if value.isObj && selection == nil {
            if realm.webGLSelections.count >= realm.webGLPruneThreshold {
                realm.webGLSelections = realm.webGLSelections.filter { $0.value.node != nil }
                realm.webGLPruneThreshold = max(32, realm.webGLSelections.count * 2)
            }
            realm.webGLSelections[key] = JustCanvasWebGLSelection(node: node, version: version)
        }
        return value
    }
    guard selection == nil, !realm.creatingWebGL.contains(key), let host = realm.host else { return .null }
    let box = justImplOf(o, JustDOMNodeBox.self)
    if let retained = box.canvas2DContext { return justDupped(retained.value) }
    let state: JustCanvasState
    if let existing = justCanvasRecord(h, node) {
        if let wrapper = existing.wrapper, wrapper.obj != nil {
            let value = wrapper.value()
            box.canvas2DContext = .retain(value)
            return value
        }
        state = existing
    } else {
        if realm.records.count >= realm.pruneThreshold {
            realm.records = realm.records.filter { $0.value.node != nil }
            realm.pruneThreshold = max(32, realm.records.count * 2)
        }
        state = JustCanvasState(node: node, host: host)
        realm.records[key] = state
    }
    let wrapper = JustCanvas2DImpl(canvas: node, state: state)
    let value = justImplNewWrapper(h, "CanvasRenderingContext2D", wrapper)
    if value.isObj {
        box.canvas2DContext = .retain(value)
        state.wrapper = wrapper
        wrapper.updateGradientReferences(h)
    }
    return value
}

nonisolated func justImpl_HTMLCanvasElement_toDataURL(_ h: JustHeapPtr, _ o: JustHTMLElementObject,
                                                     _ type: JustValue, _ quality: JustValue) -> JustValue {
    let node = justDOMN(o)
    guard justImpl_HTMLCanvasElement_get_width(h, o) > 0, justImpl_HTMLCanvasElement_get_height(h, o) > 0 else {
        return justDOMNewStr(h, "data:,")
    }
    guard justCanvasRecord(h, node)?.originClean != false else { return justThrowDOMException(h, "SecurityError") }
    let name = justDOMStr(h, type).lowercased()
    let fraction = justCanvasImageQuality(quality)
    if let realm = justDOMPage(h).canvas, realm.webGLSelections[ObjectIdentifier(node)]?.node === node,
       let backend = realm.webGLHost, let context = realm.webGLContext {
        return backend.dataURL(in: context, canvas: .obj(o), type: name, quality: fraction)
    }
    return justDOMNewStr(h, justDOMPage(h).canvas?.host?.canvasDataURL(node, type: name, quality: fraction) ?? "data:,")
}

nonisolated func justCanvasImageQuality(_ quality: JustValue) -> Double? {
    quality.isNumber && (0...1).contains(quality.number) ? quality.number : nil
}

nonisolated func justCanvasBlobEncoding(_ h: JustHeapPtr, _ o: JustHTMLElementObject,
                                       type: String, quality: Double?) -> JustCanvasImageEncoding? {
    let node = justDOMN(o)
    guard let realm = justDOMPage(h).canvas else { return nil }
    if realm.webGLSelections[ObjectIdentifier(node)]?.node === node,
       let backend = realm.webGLHost, let context = realm.webGLContext {
        let url = backend.dataURL(in: context, canvas: .obj(o), type: type, quality: quality)
        guard !url.isException else { return nil }
        defer { justFree(h, url) }
        guard url.isString else { return nil }
        return justCanvasDataURLEncoding(justDOMStr(h, url))
    }
    return realm.host?.canvasBlobEncoding(node, type: type, quality: quality)
}

nonisolated func justCanvasState(_ o: UnsafeMutablePointer<JustObject>) -> JustCanvasState {
    justImplOf(o, JustCanvas2DImpl.self).state
}

nonisolated func justImpl_CanvasRenderingContext2D_get_canvas(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let canvas = justDOMWrap(h, justImplOf(o, JustCanvas2DImpl.self).canvas)
    if canvas.isObj {
        let box = justImplOf(canvas.objPtr, JustDOMNodeBox.self)
        if box.canvas2DContext == nil { box.canvas2DContext = .retain(.obj(o)) }
    }
    return canvas
}

private nonisolated func justCanvasGetPaint(_ h: JustHeapPtr, _ o: JustObjPtr, stroke: Bool) -> JustValue {
    let context = justImplOf(o, JustCanvas2DImpl.self)
    let drawing = context.state.drawing
    switch stroke ? drawing.strokeStyle : drawing.fillStyle {
    case .color(let color): return justDOMNewStr(h, color)
    case .gradient(let gradient):
        if gradient.obj != nil { return gradient.value() }
        let wrapper = justImplNewWrapper(h, "CanvasGradient", gradient)
        if wrapper.isObj { context.updateGradientReferences(h) }
        return wrapper
    case .pattern(let pattern):
        if pattern.obj != nil { return pattern.value() }
        let wrapper = justImplNewWrapper(h, "CanvasPattern", pattern)
        if wrapper.isObj { context.updateGradientReferences(h) }
        return wrapper
    }
}

private nonisolated func justCanvasSetPaint(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue, stroke: Bool) {
    let context = justImplOf(o, JustCanvas2DImpl.self)
    let state = context.state
    let style: JustCanvasPaintStyle
    if let gradient = justImplIfIs(h, value, "CanvasGradient", JustCanvasGradientImpl.self) {
        style = .gradient(gradient)
    } else if let pattern = justImplIfIs(h, value, "CanvasPattern", JustCanvasPatternImpl.self) {
        style = .pattern(pattern)
        if !pattern.originClean { state.originClean = false }
        state.textureSourceVerified = false
    } else {
        guard let text = justToSwiftString(h, value), let color = state.host?.canvasColor(text) else { return }
        style = .color(color)
    }
    let wasGradient = (stroke ? state.drawing.strokeStyle : state.drawing.fillStyle).object != nil
    state.setPaint(style, stroke: stroke)
    if wasGradient || style.object != nil { context.updateGradientReferences(h) }
}

nonisolated func justImpl_CanvasRenderingContext2D_get_fillStyle(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justCanvasGetPaint(h, o, stroke: false)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_fillStyle(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) {
    justCanvasSetPaint(h, o, value, stroke: false)
}
nonisolated func justImpl_CanvasRenderingContext2D_get_strokeStyle(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justCanvasGetPaint(h, o, stroke: true)
}
nonisolated func justImpl_CanvasRenderingContext2D_set_strokeStyle(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) {
    justCanvasSetPaint(h, o, value, stroke: true)
}
nonisolated func justImpl_CanvasRenderingContext2D_get_globalAlpha(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justCanvasState(o).drawing.alpha
}
nonisolated func justImpl_CanvasRenderingContext2D_set_globalAlpha(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: Double) {
    guard (0...1).contains(value) else { return }
    let state = justCanvasState(o)
    state.drawing.alpha = value
    state.send(.alpha(value))
}
nonisolated func justImpl_CanvasRenderingContext2D_get_lineWidth(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justCanvasState(o).drawing.lineWidth
}
nonisolated func justImpl_CanvasRenderingContext2D_set_lineWidth(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: Double) {
    guard value.isFinite, value > 0 else { return }
    let state = justCanvasState(o)
    state.drawing.lineWidth = value
    state.send(.lineWidth(value))
}

nonisolated func justImpl_CanvasRenderingContext2D_save(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let state = justCanvasState(o)
    state.stack.append(state.drawing)
    state.send(.save)
}
nonisolated func justImpl_CanvasRenderingContext2D_restore(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let state = justCanvasState(o)
    guard let previous = state.stack.popLast() else { return }
    state.drawing = previous
    state.wrapper?.pruneGradientReferences(h)
    state.send(.restore)
}
nonisolated func justImpl_CanvasRenderingContext2D_reset(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    justCanvasState(o).reset(h)
}

nonisolated private func justCanvasRect(_ o: UnsafeMutablePointer<JustObject>, _ x: Double, _ y: Double,
                                      _ width: Double, _ height: Double, _ op: (JustLayoutRect) -> JustCanvasCommand) {
    guard x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return }
    justCanvasState(o).send(op(JustLayoutRect(x: x, y: y, width: width, height: height)))
}
nonisolated func justImpl_CanvasRenderingContext2D_clearRect(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                            _ x: Double, _ y: Double, _ w: Double, _ height: Double) {
    justCanvasRect(o, x, y, w, height, JustCanvasCommand.clearRect)
}
nonisolated func justImpl_CanvasRenderingContext2D_fillRect(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                           _ x: Double, _ y: Double, _ w: Double, _ height: Double) {
    justCanvasRect(o, x, y, w, height, JustCanvasCommand.fillRect)
}
nonisolated func justImpl_CanvasRenderingContext2D_strokeRect(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                             _ x: Double, _ y: Double, _ w: Double, _ height: Double) {
    justCanvasRect(o, x, y, w, height, JustCanvasCommand.strokeRect)
}
nonisolated func justImpl_CanvasRenderingContext2D_translate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                            _ x: Double, _ y: Double) {
    let matrix = JustCanvasTransform(a: 1, b: 0, c: 0, d: 1, e: x, f: y)
    justCanvasState(o).appendTransform(matrix, command: .translate(x, y))
}
nonisolated func justImpl_CanvasRenderingContext2D_scale(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                        _ x: Double, _ y: Double) {
    let matrix = JustCanvasTransform(a: x, b: 0, c: 0, d: y, e: 0, f: 0)
    justCanvasState(o).appendTransform(matrix, command: .scale(x, y))
}
nonisolated func justImpl_CanvasRenderingContext2D_rotate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ angle: Double) {
    guard angle.isFinite else { return }
    let sine = sin(angle), cosine = cos(angle)
    let matrix = JustCanvasTransform(a: cosine, b: sine, c: -sine, d: cosine, e: 0, f: 0)
    justCanvasState(o).appendTransform(matrix, command: .rotate(angle))
}

nonisolated func justImpl_CanvasRenderingContext2D_transform(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                            _ a: Double, _ b: Double, _ c: Double,
                                                            _ d: Double, _ e: Double, _ f: Double) {
    let matrix = JustCanvasTransform(a: a, b: b, c: c, d: d, e: e, f: f)
    justCanvasState(o).appendTransform(matrix, command: .transform(matrix))
}

nonisolated func justImpl_CanvasRenderingContext2D_setTransform_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                 _ a: Double, _ b: Double, _ c: Double,
                                                                 _ d: Double, _ e: Double, _ f: Double) {
    justCanvasState(o).replaceTransform(JustCanvasTransform(a: a, b: b, c: c, d: d, e: e, f: f))
}

nonisolated func justImpl_CanvasRenderingContext2D_setTransform_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                 _ fields: JustIDLDict_DOMMatrix2DInit) {
    guard let matrix = justCanvasMatrix(h, fields) else { return }
    justCanvasState(o).replaceTransform(matrix)
}

nonisolated func justImpl_CanvasRenderingContext2D_resetTransform(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    justCanvasState(o).replaceTransform(.identity)
}

nonisolated func justImpl_CanvasRenderingContext2D_getTransform(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let transform = justCanvasState(o).drawing.transform
    var matrix = JustMatrixValue()
    matrix[0] = transform.a; matrix[1] = transform.b
    matrix[4] = transform.c; matrix[5] = transform.d
    matrix[12] = transform.e; matrix[13] = transform.f
    return justImplNewWrapper(h, "DOMMatrix", JustGeometryMatrix(matrix))
}

nonisolated private final class JustCanvasImageData: JustWrapperImpl {
    let width: UInt32
    let height: UInt32
    let data: JustValue

    init(width: UInt32, height: UInt32, data: JustValue) {
        self.width = width
        self.height = height
        self.data = data
    }

    override func trace(_ visit: JustVisitFn, _ c: UnsafeMutableRawPointer) { justVisitValue(visit, c, data) }
    override func release(_ h: JustHeapPtr) { justFree(h, data) }
}

nonisolated private func justCanvasImageData(_ h: JustHeapPtr, width: Int64, height: Int64,
                                             read: (() -> [UInt8]?)? = nil, newTarget: JustValue? = nil) -> JustValue {
    guard width * height <= 16_777_216 else {
        if newTarget != nil { return justThrow(h, .rangeError, "Cannot allocate a buffer of this size") }
        return justThrow(h, .rangeError, .outOfMemory)
    }
    let length = Int(width * height) * 4
    let bytes = justNewTypedArray(h, kind: JustTAKind.uint8C, length: length)
    if bytes.isException { return bytes }
    if let pixels = read?(), pixels.count == length, let target = justBufferBytes(justTABuffer(bytes.objPtr)) {
        pixels.withUnsafeBytes { target.copyMemory(from: $0) }
    }
    return justImplNewWrapper(h, "ImageData", JustCanvasImageData(width: UInt32(width), height: UInt32(height), data: bytes),
                              newTarget: newTarget ?? .undefined)
}

/// `JUST_IMAGEDATA_CTOR_LEGACY=1`: `new ImageData(...)` throws "Illegal constructor" (the old behaviour).
nonisolated let justImageDataCtorLegacy = ProcessInfo.processInfo.environment["JUST_IMAGEDATA_CTOR_LEGACY"] == "1"

/// The settings argument of either constructor: only sRGB rgba-unorm8 storage exists here.
nonisolated private func justImageDataSettingsOK(_ h: JustHeapPtr, _ v: JustValue) -> JustValue? {
    var settings = JustIDLDict_ImageDataSettings()
    if !justIDLConvert_ImageDataSettings(h, v, &settings) { return .exception }
    defer { justIDLFree_ImageDataSettings(h, &settings) }
    let colorSpace = settings.colorSpace.map { justIDLEnum_PredefinedColorSpace[$0].description } ?? "srgb"
    guard colorSpace == "srgb", justIDLEnum_ImageDataPixelFormat[settings.pixelFormat].description == "rgba-unorm8" else {
        return justThrowDOMException(h, "NotSupportedError", "Canvas image data supports sRGB rgba-unorm8 only.")
    }
    return nil
}

/// HTML §4.12.5.1.14 `new ImageData(sw, sh [, settings])` / `new ImageData(data, sw [, sh [, settings]])`
/// (WebKit ImageData::create: the data overload wraps the caller's Uint8ClampedArray, no copy). The overload is the
/// first argument's: a Uint8ClampedArray picks the data form (WebIDL §3.6.8 overload resolution).
nonisolated func justImpl_ImageData_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ a: JustValue, _ b: JustValue,
                                                _ c: JustValue, _ d: JustValue) -> JustValue {
    if justImageDataCtorLegacy { return JustValue(bits: justIDLThrowIllegalConstructor(h)) }
    if a.isObj, justIsTypedArray(a), justTAKind(a.objPtr) == JustTAKind.uint8C {
        guard let sw = justIDLToUnsignedLong(h, b) else { return .exception }
        var sh: UInt32? = nil
        if !c.isUndefined { guard let v = justIDLToUnsignedLong(h, c) else { return .exception }; sh = v }
        if let e = justImageDataSettingsOK(h, d) { return e }
        let length = max(justTALen(a.objPtr), 0)
        guard length > 0, length % 4 == 0 else {
            return justThrowDOMException(h, "InvalidStateError", "Length is not a non-zero multiple of 4")
        }
        let pixels = length / 4
        guard sw > 0, pixels % Int(sw) == 0 else {
            return justThrowDOMException(h, "IndexSizeError", "Length is not a multiple of sw")
        }
        let height = pixels / Int(sw)
        if let sh, Int(sh) != height {
            return justThrowDOMException(h, "IndexSizeError", "sh value is not equal to height")
        }
        justDup(a)
        return justImplNewWrapper(h, "ImageData", JustCanvasImageData(width: sw, height: UInt32(height), data: a),
                                  newTarget: newTarget)
    }
    guard let sw = justIDLToUnsignedLong(h, a), let sh = justIDLToUnsignedLong(h, b) else { return .exception }
    if let e = justImageDataSettingsOK(h, c) { return e }
    guard sw != 0, sh != 0 else { return justThrowDOMException(h, "IndexSizeError") }
    return justCanvasImageData(h, width: Int64(sw), height: Int64(sh), newTarget: newTarget)
}

nonisolated func justImpl_CanvasRenderingContext2D_createImageData_0(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                                   _ sw: Int32, _ sh: Int32,
                                                                   _ settings: JustIDLDict_ImageDataSettings) -> JustValue {
    guard sw != 0, sh != 0 else { return justThrowDOMException(h, "IndexSizeError") }
    let colorSpace = settings.colorSpace.map { justIDLEnum_PredefinedColorSpace[$0].description } ?? "srgb"
    guard colorSpace == "srgb", justIDLEnum_ImageDataPixelFormat[settings.pixelFormat].description == "rgba-unorm8" else {
        return justThrowDOMException(h, "NotSupportedError", "Canvas image data supports sRGB rgba-unorm8 only.")
    }
    return justCanvasImageData(h, width: abs(Int64(sw)), height: abs(Int64(sh)))
}

nonisolated func justImpl_CanvasRenderingContext2D_createImageData_1(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                                   _ source: JustObjPtr) -> JustValue {
    let image = justImplOf(source, JustCanvasImageData.self)
    return justCanvasImageData(h, width: Int64(image.width), height: Int64(image.height))
}

nonisolated func justImpl_CanvasRenderingContext2D_getImageData(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                               _ sx: Int32, _ sy: Int32, _ sw: Int32, _ sh: Int32) -> JustValue {
    guard sw != 0, sh != 0 else { return justThrowDOMException(h, "IndexSizeError", nil) }
    let impl = justImplOf(o, JustCanvas2DImpl.self)
    guard impl.state.originClean else { return justThrowDOMException(h, "SecurityError") }
    let width = abs(Int64(sw)), height = abs(Int64(sh))
    let x = Int64(sx) + min(Int64(sw), 0), y = Int64(sy) + min(Int64(sh), 0)
    return justCanvasImageData(h, width: width, height: height) {
        impl.state.host?.canvasPixels(impl.canvas, x: Int(clamping: x), y: Int(clamping: y), width: Int(width), height: Int(height))
    }
}

nonisolated private func justCanvasPutImageData(_ h: JustHeapPtr, _ o: JustObjPtr, _ image: JustCanvasImageData,
                                                _ x: Int32, _ y: Int32,
                                                _ dirtyX: Int, _ dirtyY: Int, _ dirtyWidth: Int, _ dirtyHeight: Int) {
    let width = Int(image.width), height = Int(image.height)
    let data = image.data.objPtr
    let length = justTALen(data)
    guard length == width * height * 4 else {
        _ = justThrowDOMException(h, "InvalidStateError")
        return
    }
    guard dirtyWidth != 0, dirtyHeight != 0 else { return }
    let source = justTAData(data).assumingMemoryBound(to: UInt8.self)
    let pixels = Array(UnsafeBufferPointer(start: source, count: length))
    justCanvasState(o).send(.putImageData(pixels, width: width, height: height, x: Int(x), y: Int(y),
                                        dirtyX: dirtyX, dirtyY: dirtyY, dirtyWidth: dirtyWidth, dirtyHeight: dirtyHeight))
}

nonisolated func justImpl_CanvasRenderingContext2D_putImageData_0(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                                _ source: JustObjPtr, _ x: Int32, _ y: Int32) {
    let image = justImplOf(source, JustCanvasImageData.self)
    justCanvasPutImageData(h, o, image, x, y, 0, 0, Int(image.width), Int(image.height))
}

nonisolated func justImpl_CanvasRenderingContext2D_putImageData_1(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                                _ source: JustObjPtr, _ x: Int32, _ y: Int32,
                                                                _ dirtyX: Int32, _ dirtyY: Int32,
                                                                _ dirtyWidth: Int32, _ dirtyHeight: Int32) {
    let image = justImplOf(source, JustCanvasImageData.self)
    justCanvasPutImageData(h, o, image, x, y, Int(dirtyX), Int(dirtyY), Int(dirtyWidth), Int(dirtyHeight))
}

nonisolated func justImpl_ImageData_get_width(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justImplOf(o, JustCanvasImageData.self).width
}
nonisolated func justImpl_ImageData_get_height(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justImplOf(o, JustCanvasImageData.self).height
}
nonisolated func justImpl_ImageData_get_data(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustCanvasImageData.self).data)
}
nonisolated func justImpl_ImageData_get_colorSpace(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justNewString(h, "srgb")
}
nonisolated func justImpl_ImageData_get_pixelFormat(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justNewString(h, "rgba-unorm8")
}
