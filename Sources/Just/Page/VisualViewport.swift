// The visual viewport's layout-independent inputs and CSSOM View events.

nonisolated struct JustVisualViewportMetrics: Equatable {
    var offsetLeft: Double
    var offsetTop: Double
    var pageLeft: Double
    var pageTop: Double
    var width: Double
    var height: Double
    var scale: Double
}

nonisolated final class JustVisualViewportState {
    var bottomInset: Double = 0
    var offsetLeft: Double = 0
    var offsetTop: Double = 0
    var scale: Double = 1
    var zoom: Double = 1
    var lastReported: JustVisualViewportMetrics?
    var hasPendingScrollEnd = false
    weak var target: JustEventTargetImpl?

    func metrics(for viewport: JustViewport) -> JustVisualViewportMetrics {
        JustVisualViewportMetrics(offsetLeft: offsetLeft, offsetTop: offsetTop,
                                  pageLeft: viewport.scrollX + offsetLeft, pageTop: viewport.scrollY + offsetTop,
                                  width: max(0, Double(viewport.innerWidth)) / zoom,
                                  height: max(0, Double(viewport.innerHeight) - bottomInset) / zoom,
                                  scale: scale)
    }
}

nonisolated func justImpl_Window_get_visualViewport(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    let window = justHostWindowOf(h, object)
    let target = JustEventTargetImpl()
    let wrapper = justImplNewWrapper(h, "VisualViewport", target)
    if !wrapper.isException {
        let state = window.visualViewportState
        state.target = target
        state.lastReported = state.metrics(for: window.viewport)
    }
    return wrapper
}

nonisolated private func justVisualViewportMetrics(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustVisualViewportMetrics {
    let window = justHostWindowOf(h, object)
    return window.visualViewportState.metrics(for: window.viewport)
}

nonisolated func justImpl_VisualViewport_get_offsetLeft(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Double {
    justVisualViewportMetrics(h, object).offsetLeft
}
nonisolated func justImpl_VisualViewport_get_offsetTop(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Double {
    justVisualViewportMetrics(h, object).offsetTop
}
nonisolated func justImpl_VisualViewport_get_pageLeft(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Double {
    justVisualViewportMetrics(h, object).pageLeft
}
nonisolated func justImpl_VisualViewport_get_pageTop(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Double {
    justVisualViewportMetrics(h, object).pageTop
}
nonisolated func justImpl_VisualViewport_get_width(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Double {
    justVisualViewportMetrics(h, object).width
}
nonisolated func justImpl_VisualViewport_get_height(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Double {
    justVisualViewportMetrics(h, object).height
}
nonisolated func justImpl_VisualViewport_get_scale(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Double {
    justVisualViewportMetrics(h, object).scale
}

nonisolated public extension JustContext {
    /// Updates the visible part of the layout viewport in CSS pixels. `scale` is the page scale,
    /// and `zoom` is the scale relative to the initial fit. Report changes after updating the
    /// layout viewport and delivering its own events.
    func configureVisualViewport(bottomInset: Double, offsetLeft: Double, offsetTop: Double, scale: Double, zoom: Double) {
        let state = window.visualViewportState
        state.bottomInset = max(0, justScrollFinite(bottomInset))
        state.offsetLeft = justScrollFinite(offsetLeft)
        state.offsetTop = justScrollFinite(offsetTop)
        state.scale = scale.isFinite && scale > 0 ? scale : 1
        state.zoom = zoom.isFinite && zoom > 0 ? zoom : 1
    }

    /// Fires trusted resize and scroll events when the published visual viewport changes.
    @discardableResult
    func reportVisualViewportChanges() -> Bool {
        let w = window
        let state = w.visualViewportState
        guard let target = state.target, let previous = state.lastReported else { return false }
        let current = state.metrics(for: w.viewport)
        guard current != previous else { return false }
        state.lastReported = current
        let resized = current.width != previous.width || current.height != previous.height || current.scale != previous.scale
        let scrolled = current.offsetLeft != previous.offsetLeft || current.offsetTop != previous.offsetTop ||
            current.pageLeft != previous.pageLeft || current.pageTop != previous.pageTop
        if scrolled { state.hasPendingScrollEnd = true }
        runtime.depth += 1
        defer { runtime.depth -= 1 }
        withRealm {
            if resized { justFireSimpleEvent(h, target, "resize") }
            if scrolled { justFireSimpleEvent(h, target, "scroll") }
        }
        return true
    }

    /// Completes a native scroll gesture that moved the visual viewport.
    @discardableResult
    func reportVisualViewportScrollEnd() -> Bool {
        let state = window.visualViewportState
        guard state.hasPendingScrollEnd, let target = state.target else { return false }
        state.hasPendingScrollEnd = false
        runtime.depth += 1
        defer { runtime.depth -= 1 }
        withRealm { justFireSimpleEvent(h, target, "scrollend") }
        return true
    }
}
