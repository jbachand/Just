/// A paint-time snapshot of a canvas gradient in user-space coordinates.
nonisolated public struct JustCanvasGradient: Sendable {
    public enum Kind: Sendable {
        case linear(x0: Double, y0: Double, x1: Double, y1: Double)
        case radial(x0: Double, y0: Double, r0: Double, x1: Double, y1: Double, r1: Double)
        case conic(angle: Double, x: Double, y: Double)
    }

    public struct Stop: Sendable {
        public let offset: Double
        public let color: String
    }

    public let kind: Kind
    public let stops: [Stop]
}

nonisolated final class JustCanvasGradientImpl: JustWrapperImpl {
    let kind: JustCanvasGradient.Kind
    private(set) var stops: [JustCanvasGradient.Stop] = []
    private(set) var revision: UInt64 = 0

    init(_ kind: JustCanvasGradient.Kind) { self.kind = kind }

    var snapshot: JustCanvasGradient { JustCanvasGradient(kind: kind, stops: stops) }

    func addColorStop(_ offset: Double, _ color: String) {
        let index = stops.firstIndex { $0.offset > offset } ?? stops.endIndex
        stops.insert(JustCanvasGradient.Stop(offset: offset, color: color), at: index)
        revision &+= 1
    }
}

nonisolated enum JustCanvasPaintStyle {
    case color(String)
    case gradient(JustCanvasGradientImpl)
    case pattern(JustCanvasPatternImpl)

    /// The wrapper object the style keeps alive.
    var object: JustWrapperImpl? {
        switch self {
        case .color: nil
        case .gradient(let gradient): gradient
        case .pattern(let pattern): pattern
        }
    }
}

nonisolated func justImpl_CanvasGradient_addColorStop(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                     _ offset: Double, _ color: JustValue) {
    guard (0...1).contains(offset) else {
        _ = justThrowDOMException(h, "IndexSizeError")
        return
    }
    guard let color = justDOMPage(h).canvas?.host?.canvasColor(justDOMStr(h, color)) else {
        _ = justThrowDOMException(h, "SyntaxError")
        return
    }
    justImplOf(o, JustCanvasGradientImpl.self).addColorStop(offset, color)
}

nonisolated func justImpl_CanvasRenderingContext2D_createLinearGradient(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                                       _ x0: Double, _ y0: Double,
                                                                       _ x1: Double, _ y1: Double) -> JustValue {
    justImplNewWrapper(h, "CanvasGradient", JustCanvasGradientImpl(.linear(x0: x0, y0: y0, x1: x1, y1: y1)))
}

nonisolated func justImpl_CanvasRenderingContext2D_createRadialGradient(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                                       _ x0: Double, _ y0: Double, _ r0: Double,
                                                                       _ x1: Double, _ y1: Double, _ r1: Double) -> JustValue {
    guard r0 >= 0, r1 >= 0 else { return justThrowDOMException(h, "IndexSizeError") }
    return justImplNewWrapper(h, "CanvasGradient", JustCanvasGradientImpl(.radial(x0: x0, y0: y0, r0: r0, x1: x1, y1: y1, r1: r1)))
}

nonisolated func justImpl_CanvasRenderingContext2D_createConicGradient(_ h: JustHeapPtr, _ o: JustObjPtr,
                                                                      _ angle: Double, _ x: Double, _ y: Double) -> JustValue {
    justImplNewWrapper(h, "CanvasGradient", JustCanvasGradientImpl(.conic(angle: angle, x: x, y: y)))
}
