// DOM/MoreEvents.swift — MORE-EVENTS: event interfaces WebKit has and Just lacked (dom-more-events.idl):
// PopStateEvent, HashChangeEvent, ClipboardEvent, DragEvent, ToggleEvent, SecurityPolicyViolationEvent,
// DeviceMotionEvent and DeviceOrientationEvent, with WebKit's members and init defaults. The two device events have
// no constructor on iOS (WebKit: "Illegal constructor"; pages get them from `document.createEvent` or the platform)
// and `requestPermission()` rejects NotAllowedError as WebKit does without a user gesture (this host has no motion
// permission prompt). `<details>` toggles now fire a ToggleEvent (oldState / newState). JUST_MORE_EVENTS_LEGACY=1 =
// none of these interfaces and a plain toggle Event.

import Foundation

nonisolated let justMoreEventsLegacy = ProcessInfo.processInfo.environment["JUST_MORE_EVENTS_LEGACY"] == "1"

nonisolated let justMoreEventInterfaceNames: [String] = [
    "PopStateEvent", "HashChangeEvent", "ClipboardEvent", "DragEvent", "ToggleEvent", "SecurityPolicyViolationEvent",
    "DeviceMotionEvent", "DeviceOrientationEvent",
]

/// An event holding owned JS values (released with the event, visited by the cycle collector).
nonisolated class JustValuesEventImpl: JustEventImpl {
    final var values: [JustValue] = []
    override func release(_ h: JustHeapPtr) {
        for v in values { justFree(h, v) }
        values = []
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        for v in values { justVisitValue(visit, ctx, v) }
    }
    final func value(_ i: Int) -> JustValue { i < values.count ? justDupped(values[i]) : .null }
}

nonisolated final class JustPopStateEventImpl: JustValuesEventImpl { var hasUAVisualTransition = false }
nonisolated final class JustHashChangeEventImpl: JustValuesEventImpl {}
nonisolated final class JustClipboardEventImpl: JustValuesEventImpl {}
nonisolated final class JustToggleEventImpl: JustValuesEventImpl {}
nonisolated final class JustSecurityPolicyViolationEventImpl: JustValuesEventImpl {
    var disposition = "enforce"
    var statusCode: UInt16 = 0
    var lineNumber: UInt32 = 0
    var columnNumber: UInt32 = 0
}
nonisolated final class JustDeviceMotionEventImpl: JustValuesEventImpl { var interval: Double? = nil }
nonisolated final class JustDeviceOrientationEventImpl: JustEventImpl {
    var alpha: Double?, beta: Double?, gamma: Double?, heading: Double?, accuracy: Double?
}
nonisolated final class JustDragEventImpl: JustMouseEventImpl {
    var dataTransfer: JustValue = .null
    override func release(_ h: JustHeapPtr) { justFree(h, dataTransfer); dataTransfer = .null; super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, dataTransfer)
    }
}

// MARK: - PopStateEvent / HashChangeEvent / ClipboardEvent

nonisolated func justImpl_PopStateEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                    _ d: JustIDLDict_PopStateEventInit) -> JustValue {
    let e = JustPopStateEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.values = [justDupped(d.state)]
    e.hasUAVisualTransition = d.hasUAVisualTransition
    return justImplNewWrapper(h, "PopStateEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_PopStateEvent_get_state(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplOf(o, JustPopStateEventImpl.self).value(0)
}
nonisolated func justImpl_PopStateEvent_get_hasUAVisualTransition(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justImplOf(o, JustPopStateEventImpl.self).hasUAVisualTransition
}

nonisolated func justImpl_HashChangeEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                      _ d: JustIDLDict_HashChangeEventInit) -> JustValue {
    let e = JustHashChangeEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.values = [justEventStringOrEmpty(h, d.oldURL), justEventStringOrEmpty(h, d.newURL)]
    return justImplNewWrapper(h, "HashChangeEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_HashChangeEvent_get_oldURL(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplOf(o, JustHashChangeEventImpl.self).value(0)
}
nonisolated func justImpl_HashChangeEvent_get_newURL(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplOf(o, JustHashChangeEventImpl.self).value(1)
}

nonisolated func justImpl_ClipboardEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                     _ d: JustIDLDict_ClipboardEventInit) -> JustValue {
    let e = JustClipboardEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.values = [d.clipboardData.isUndefined ? .null : justDupped(d.clipboardData)]
    return justImplNewWrapper(h, "ClipboardEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_ClipboardEvent_get_clipboardData(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplOf(o, JustClipboardEventImpl.self).value(0)
}

// MARK: - DragEvent

nonisolated extension JustIDLDict_DragEventInit: JustMouseInitFields {}

nonisolated func justImpl_DragEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                _ d: JustIDLDict_DragEventInit) -> JustValue {
    let e = JustDragEventImpl()
    justMouseInit(h, e, type, d)
    e.dataTransfer = d.dataTransfer.isUndefined ? .null : justDupped(d.dataTransfer)
    return justImplNewWrapper(h, "DragEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_DragEvent_get_dataTransfer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustDragEventImpl.self).dataTransfer)
}

// MARK: - ToggleEvent

nonisolated func justImpl_ToggleEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                  _ d: JustIDLDict_ToggleEventInit) -> JustValue {
    let e = JustToggleEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.values = [justEventStringOrEmpty(h, d.oldState), justEventStringOrEmpty(h, d.newState),
                d.source.map { justDupped(.obj($0)) } ?? .null]
    return justImplNewWrapper(h, "ToggleEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_ToggleEvent_get_oldState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplOf(o, JustToggleEventImpl.self).value(0)
}
nonisolated func justImpl_ToggleEvent_get_newState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplOf(o, JustToggleEventImpl.self).value(1)
}
nonisolated func justImpl_ToggleEvent_get_source(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplOf(o, JustToggleEventImpl.self).value(2)
}

/// A trusted ToggleEvent for `<details>` (HTML §4.11.1 "queue a details toggle event task"): old / new state
/// "closed" / "open". nil when the realm has no ToggleEvent (legacy switch): the caller fires a plain Event.
nonisolated func justNewToggleEvent(_ h: JustHeapPtr, wasOpen: Bool, isOpen: Bool) -> (JustValue, JustEventImpl)? {
    guard !justMoreEventsLegacy else { return nil }
    let e = JustToggleEventImpl()
    let type = justNewString(h, "toggle")
    justEventInit(h, e, type: type, bubbles: false, cancelable: false, trusted: true)
    justFree(h, type)
    e.values = [justNewString(h, wasOpen ? "open" : "closed"), justNewString(h, isOpen ? "open" : "closed"), .null]
    let wrapper = justImplNewWrapper(h, "ToggleEvent", e)
    if wrapper.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return nil }
    return (wrapper, e)
}

// MARK: - SecurityPolicyViolationEvent

nonisolated func justImpl_SecurityPolicyViolationEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                                   _ d: JustIDLDict_SecurityPolicyViolationEventInit) -> JustValue {
    let e = JustSecurityPolicyViolationEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.values = [d.documentURI, d.referrer, d.blockedURI, d.violatedDirective, d.effectiveDirective, d.originalPolicy,
                d.sourceFile, d.sample].map { justEventStringOrEmpty(h, $0) }
    e.disposition = d.disposition == 1 ? "report" : "enforce"
    e.statusCode = d.statusCode
    e.lineNumber = d.lineNumber
    e.columnNumber = d.columnNumber
    return justImplNewWrapper(h, "SecurityPolicyViolationEvent", e, newTarget: newTarget)
}
@inline(__always) nonisolated private func spv(_ o: UnsafeMutablePointer<JustObject>) -> JustSecurityPolicyViolationEventImpl {
    justImplOf(o, JustSecurityPolicyViolationEventImpl.self)
}
nonisolated func justImpl_SecurityPolicyViolationEvent_get_documentURI(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(0) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_referrer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(1) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_blockedURI(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(2) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_violatedDirective(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(3) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_effectiveDirective(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(4) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_originalPolicy(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(5) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_sourceFile(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(6) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_sample(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { spv(o).value(7) }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_disposition(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, spv(o).disposition)
}
nonisolated func justImpl_SecurityPolicyViolationEvent_get_statusCode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 { spv(o).statusCode }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_lineno(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { spv(o).lineNumber }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_lineNumber(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { spv(o).lineNumber }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_colno(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { spv(o).columnNumber }
nonisolated func justImpl_SecurityPolicyViolationEvent_get_columnNumber(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { spv(o).columnNumber }

// MARK: - DeviceMotionEvent / DeviceOrientationEvent

nonisolated private func justDeviceRequestPermission(_ h: JustHeapPtr, motion: Bool) -> JustValue {
    let what = motion ? "device motion" : "device orientation"
    let p = justNewPromiseValue(h)
    if p.isException { return p }
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true,
                                value: justNewDOMException(h, "NotAllowedError", "Requesting \(what) access requires a user gesture to prompt"))
    return p
}

nonisolated func justImpl_DeviceMotionEvent_static_requestPermission(_ h: JustHeapPtr) -> JustValue {
    justDeviceRequestPermission(h, motion: true)
}
nonisolated func justImpl_DeviceOrientationEvent_static_requestPermission(_ h: JustHeapPtr) -> JustValue {
    justDeviceRequestPermission(h, motion: false)
}

@inline(__always) nonisolated private func motion(_ o: UnsafeMutablePointer<JustObject>) -> JustDeviceMotionEventImpl {
    justImplOf(o, JustDeviceMotionEventImpl.self)
}
nonisolated func justImpl_DeviceMotionEvent_get_acceleration(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { motion(o).value(0) }
nonisolated func justImpl_DeviceMotionEvent_get_accelerationIncludingGravity(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { motion(o).value(1) }
nonisolated func justImpl_DeviceMotionEvent_get_rotationRate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { motion(o).value(2) }
nonisolated func justImpl_DeviceMotionEvent_get_interval(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? { motion(o).interval }
nonisolated func justImpl_DeviceMotionEvent_initDeviceMotionEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                  _ type: JustValue, _ bubbles: Bool, _ cancelable: Bool,
                                                                  _ acceleration: JustValue, _ gravity: JustValue,
                                                                  _ rotationRate: JustValue, _ interval: Double?) {
    let e = motion(o)
    guard justEventReinit(h, e, type: type, bubbles: bubbles, cancelable: cancelable) else { return }
    for v in e.values { justFree(h, v) }
    e.values = [acceleration, gravity, rotationRate].map { $0.isUndefined ? .null : justDupped($0) }
    e.interval = interval
}

@inline(__always) nonisolated private func orient(_ o: UnsafeMutablePointer<JustObject>) -> JustDeviceOrientationEventImpl {
    justImplOf(o, JustDeviceOrientationEventImpl.self)
}
nonisolated func justImpl_DeviceOrientationEvent_get_alpha(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? { orient(o).alpha }
nonisolated func justImpl_DeviceOrientationEvent_get_beta(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? { orient(o).beta }
nonisolated func justImpl_DeviceOrientationEvent_get_gamma(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? { orient(o).gamma }
nonisolated func justImpl_DeviceOrientationEvent_get_webkitCompassHeading(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? { orient(o).heading }
nonisolated func justImpl_DeviceOrientationEvent_get_webkitCompassAccuracy(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? { orient(o).accuracy }
nonisolated func justImpl_DeviceOrientationEvent_initDeviceOrientationEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                            _ type: JustValue, _ bubbles: Bool, _ cancelable: Bool,
                                                                            _ alpha: Double?, _ beta: Double?, _ gamma: Double?,
                                                                            _ heading: Double?, _ accuracy: Double?) {
    let e = orient(o)
    guard justEventReinit(h, e, type: type, bubbles: bubbles, cancelable: cancelable) else { return }
    e.alpha = alpha; e.beta = beta; e.gamma = gamma; e.heading = heading; e.accuracy = accuracy
}
