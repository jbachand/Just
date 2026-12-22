// CanvasPathDrawingStyles: keep the dash list in the ordinary saved drawing state.

nonisolated func justImpl_CanvasRenderingContext2D_setLineDash(_ h: JustHeapPtr, _ object: JustObjPtr,
                                                              _ segments: JustValueList) {
    let input = UnsafeBufferPointer(start: segments.ptr, count: segments.count).map(\.number)
    guard input.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return }
    let dash = input.count.isMultiple(of: 2) ? input : input + input
    let canvas = justCanvasState(object)
    canvas.drawing.lineDash = dash
    canvas.send(.lineDash(dash))
}

nonisolated func justImpl_CanvasRenderingContext2D_getLineDash(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justFetchNewArray(h, justCanvasState(object).drawing.lineDash.map(JustValue.double))
}

nonisolated func justImpl_CanvasRenderingContext2D_get_lineDashOffset(_ h: JustHeapPtr, _ object: JustObjPtr) -> Double {
    justCanvasState(object).drawing.lineDashOffset
}

nonisolated func justImpl_CanvasRenderingContext2D_set_lineDashOffset(_ h: JustHeapPtr, _ object: JustObjPtr, _ offset: Double) {
    guard offset.isFinite else { return }
    let canvas = justCanvasState(object)
    canvas.drawing.lineDashOffset = offset
    canvas.send(.lineDashOffset(offset))
}
