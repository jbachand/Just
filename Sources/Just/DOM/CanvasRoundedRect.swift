private nonisolated func justCanvasCornerRadius(_ h: JustHeapPtr, _ value: JustValue) -> (Double, Double)? {
    // An object or nullish value selects DOMPointInit before numeric coercion.
    if value.isObj || value.isUndefinedOrNull {
        var point = JustIDLDict_DOMPointInit()
        guard justIDLConvert_DOMPointInit(h, value, &point) else { return nil }
        return (point.x, point.y)
    }
    guard let radius = justIDLToDouble(h, value, restricted: false) else { return nil }
    return (radius, radius)
}

/// Converts the union of a number, DOMPointInit, or sequence of either. Keep just
/// enough converted corners to detect an overlong list, without skipping getters
/// or conversion exceptions on later values.
private nonisolated func justCanvasRoundRectRadii(_ h: JustHeapPtr, _ value: JustValue) -> [(Double, Double)]? {
    var method = JustValue.undefined
    let iterable = justIDLIteratorMethod(h, value, &method)
    if iterable < 0 { return nil }
    if iterable == 0 { return justCanvasCornerRadius(h, value).map { [$0] } }

    let iterator = justCall0(h, method, value)
    justFree(h, method)
    if iterator.isException { return nil }
    guard iterator.isObj else {
        justFree(h, iterator)
        _ = justThrow(h, .typeError, .iteratorResultNotObject)
        return nil
    }
    let next = justGet(h, iterator.objPtr, JA.next)
    guard !next.isException, justIsCallable(h, next) else {
        justFree(h, iterator)
        if !next.isException {
            justFree(h, next)
            _ = justIDLThrowTypeError(h)
        }
        return nil
    }

    return justColWithRecord(h) { record in
        record.pointee = iterator
        (record + 1).pointee = next
        var points: [(Double, Double)] = []
        while true {
            var item = JustValue.undefined
            let result = justForOfStep(h, record, &item)
            if result == 0 { return points }
            if result < 0 { justColDropRecord(h, record); return nil }
            let radius = justCanvasCornerRadius(h, item)
            justFree(h, item)
            guard let radius else { justIteratorCloseOnThrow(h, record); return nil }
            if points.count < 5 { points.append(radius) }
        }
    }
}

nonisolated func justImpl_CanvasRenderingContext2D_roundRect(
    _ h: JustHeapPtr, _ o: JustObjPtr, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ radii: JustValue
) {
    guard let values = justCanvasRoundRectValues(h, x, y, width, height, radii) else { return }
    justCanvasState(o).send(.path(.roundRect, values))
}

/// The rectangle and its four corner radii; nil for a no-op (a value is not finite) or after throwing.
nonisolated func justCanvasRoundRectValues(_ h: JustHeapPtr, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
                                           _ radii: JustValue) -> [Double]? {
    guard let corners = justCanvasRoundRectRadii(h, radii),
          x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return nil }
    guard (1...4).contains(corners.count) else {
        _ = justThrow(h, .rangeError, "roundRect requires one to four corner radii")
        return nil
    }
    for (rx, ry) in corners {
        guard rx.isFinite, ry.isFinite else { return nil }
        guard rx >= 0, ry >= 0 else {
            _ = justThrow(h, .rangeError, "roundRect corner radii must be nonnegative")
            return nil
        }
    }

    let topLeft = corners[0]
    let topRight = corners.count > 1 ? corners[1] : topLeft
    let bottomRight = corners.count > 2 ? corners[2] : topLeft
    let bottomLeft = corners.count > 3 ? corners[3] : topRight
    return [x, y, width, height, topLeft.0, topLeft.1, topRight.0, topRight.1,
            bottomRight.0, bottomRight.1, bottomLeft.0, bottomLeft.1]
}
