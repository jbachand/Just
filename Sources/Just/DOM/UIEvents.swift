// DOM/UIEvents.swift — BRG-06: the UI event family (UI Events, Pointer Events, Touch Events, CSSOM View's MouseEvent
// members) — payload classes and the generated impl contract (Tools/just-idl/Overlay/brg06.idl). WebKit's behaviour:
// screen/client coordinates are stored as given and read floored (NaN -> 0); MouseEvent.which = button + 1 while a
// button is "down" (a constructed or initMouseEvent'd event; a createEvent one says 0); UIEvent.which = 0;
// KeyboardEvent.which = UIEventInit.which; getModifierState knows Control/Shift/Alt/Meta/CapsLock; PointerEvent tilt
// and altitude/azimuth convert both ways (Pointer Events 3 §4.1.4) — tilt given yields the angles, angles given yield
// the tilt; WheelEvent.wheelDelta{X,Y} = -delta truncated, wheelDelta = wheelDeltaY or else wheelDeltaX.
// Layout-dependent members (pageX = clientX + scroll, offsetX = clientX - target origin) ask the realm's
// `JustEventPathProvider` (no layout: scroll 0, origin 0).

import Foundation

// MARK: - Modifiers

public nonisolated struct JustEventModifiers: OptionSet, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let ctrl = JustEventModifiers(rawValue: 1), shift = JustEventModifiers(rawValue: 2), alt = JustEventModifiers(rawValue: 4)
    public static let meta = JustEventModifiers(rawValue: 8), altGraph = JustEventModifiers(rawValue: 16), capsLock = JustEventModifiers(rawValue: 32)
    public static let fn = JustEventModifiers(rawValue: 64), fnLock = JustEventModifiers(rawValue: 128), hyper = JustEventModifiers(rawValue: 256)
    public static let numLock = JustEventModifiers(rawValue: 512), scrollLock = JustEventModifiers(rawValue: 1024), superKey = JustEventModifiers(rawValue: 2048)
    public static let symbol = JustEventModifiers(rawValue: 4096), symbolLock = JustEventModifiers(rawValue: 8192)
}

/// getModifierState(key): the keys WebKit answers for (others are false).
nonisolated func justEventModifierState(_ h: JustHeapPtr, _ m: JustEventModifiers, _ key: JustValue) -> Bool {
    switch justToSwiftString(h, key) ?? "" {
    case "Control": return m.contains(.ctrl)
    case "Shift": return m.contains(.shift)
    case "Alt": return m.contains(.alt)
    case "Meta": return m.contains(.meta)
    case "CapsLock": return m.contains(.capsLock)
    default: return false
    }
}

// MARK: - Dictionary views (the generated init structs share member names)

nonisolated protocol JustUIInitFields {
    var bubbles: Bool { get }
    var cancelable: Bool { get }
    var composed: Bool { get }
    var detail: Int32 { get }
    var view: JustValue { get }
    var which: UInt32 { get }
}
nonisolated protocol JustModifierInitFields: JustUIInitFields {
    var ctrlKey: Bool { get }
    var shiftKey: Bool { get }
    var altKey: Bool { get }
    var metaKey: Bool { get }
    var modifierAltGraph: Bool { get }
    var modifierCapsLock: Bool { get }
    var modifierFn: Bool { get }
    var modifierFnLock: Bool { get }
    var modifierHyper: Bool { get }
    var modifierNumLock: Bool { get }
    var modifierScrollLock: Bool { get }
    var modifierSuper: Bool { get }
    var modifierSymbol: Bool { get }
    var modifierSymbolLock: Bool { get }
}
nonisolated protocol JustMouseInitFields: JustModifierInitFields {
    var screenX: Double { get }
    var screenY: Double { get }
    var clientX: Double { get }
    var clientY: Double { get }
    var button: Int16 { get }
    var buttons: UInt16 { get }
    var relatedTarget: UnsafeMutablePointer<JustObject>? { get }
    var movementX: Double { get }
    var movementY: Double { get }
}
nonisolated extension JustIDLDict_UIEventInit: JustUIInitFields {}
nonisolated extension JustIDLDict_FocusEventInit: JustUIInitFields {}
nonisolated extension JustIDLDict_InputEventInit: JustUIInitFields {}
nonisolated extension JustIDLDict_CompositionEventInit: JustUIInitFields {}
nonisolated extension JustIDLDict_KeyboardEventInit: JustModifierInitFields {}
nonisolated extension JustIDLDict_TouchEventInit: JustModifierInitFields {}
nonisolated extension JustIDLDict_MouseEventInit: JustMouseInitFields {}
nonisolated extension JustIDLDict_PointerEventInit: JustMouseInitFields {}
nonisolated extension JustIDLDict_WheelEventInit: JustMouseInitFields {}

nonisolated extension JustModifierInitFields {
    var modifiers: JustEventModifiers {
        var m: JustEventModifiers = []
        if ctrlKey { m.insert(.ctrl) }; if shiftKey { m.insert(.shift) }; if altKey { m.insert(.alt) }; if metaKey { m.insert(.meta) }
        if modifierAltGraph { m.insert(.altGraph) }; if modifierCapsLock { m.insert(.capsLock) }; if modifierFn { m.insert(.fn) }
        if modifierFnLock { m.insert(.fnLock) }; if modifierHyper { m.insert(.hyper) }; if modifierNumLock { m.insert(.numLock) }
        if modifierScrollLock { m.insert(.scrollLock) }; if modifierSuper { m.insert(.superKey) }; if modifierSymbol { m.insert(.symbol) }
        if modifierSymbolLock { m.insert(.symbolLock) }
        return m
    }
}

/// A WindowProxy? argument / member: kept when it is an object, else null.
@inline(__always) nonisolated func justEventViewValue(_ v: JustValue) -> JustValue { v.isObj ? justDupped(v) : .null }
@inline(__always) nonisolated func justEventViewValue(_ p: UnsafeMutablePointer<JustObject>?) -> JustValue { p.map { justDupped(.obj($0)) } ?? .null }
/// A string member whose default is "" (the dictionary leaves it undefined when absent).
@inline(__always) nonisolated func justEventStringOrEmpty(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    v.isString ? justDupped(v) : justNewString(h, "")
}
/// WebKit's integral coordinate: floored, NaN / infinities -> 0.
@inline(__always) nonisolated func justEventCoord(_ x: Double) -> Double { x.isFinite ? x.rounded(.down) : 0 }

// MARK: - Payload classes

nonisolated class JustUIEventImpl: JustEventImpl {
    final var view: JustValue = .null                 // owned
    final var detail: Int32 = 0
    final var initWhich: UInt32 = 0
    func which() -> UInt32 { 0 }
    override func release(_ h: JustHeapPtr) { let v = view; view = .null; justFree(h, v); super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, view); super.trace(visit, ctx) }
}

nonisolated class JustMouseEventImpl: JustUIEventImpl {
    final var screenX = 0.0, screenY = 0.0, clientX = 0.0, clientY = 0.0, movementX = 0.0, movementY = 0.0, force = 0.0
    final var modifiers: JustEventModifiers = []
    final var button: Int16 = 0
    final var buttons: UInt16 = 0
    final var buttonDown = true
    override func which() -> UInt32 { buttonDown ? UInt32(bitPattern: Int32(button) + 1) : 0 }
}
nonisolated final class JustPointerEventImpl: JustMouseEventImpl {
    var pointerId: Int32 = 0, tiltX: Int32 = 0, tiltY: Int32 = 0, twist: Int32 = 0
    var width = 1.0, height = 1.0, altitude = Double.pi / 2, azimuth = 0.0
    var pressure: Float = 0, tangentialPressure: Float = 0
    var pointerType: JustValue = .undefined           // owned string
    var isPrimary = false
    var coalesced: [JustValue] = [], predicted: [JustValue] = []   // owned
    override func release(_ h: JustHeapPtr) {
        let p = pointerType; pointerType = .undefined; justFree(h, p)
        let a = coalesced + predicted; coalesced = []; predicted = []
        for v in a { justFree(h, v) }
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, pointerType)
        for v in coalesced { justVisitValue(visit, ctx, v) }
        for v in predicted { justVisitValue(visit, ctx, v) }
        super.trace(visit, ctx)
    }
}
nonisolated final class JustWheelEventImpl: JustMouseEventImpl {
    var deltaX = 0.0, deltaY = 0.0, deltaZ = 0.0
    var deltaMode: UInt32 = 0
}
nonisolated final class JustKeyboardEventImpl: JustUIEventImpl {
    var key: JustValue = .undefined, code: JustValue = .undefined, keyIdentifier: JustValue = .undefined   // owned strings
    var location: UInt32 = 0, charCode: UInt32 = 0, keyCode: UInt32 = 0
    var repeat_ = false, isComposing = false
    var modifiers: JustEventModifiers = []
    override func which() -> UInt32 { initWhich }
    override func release(_ h: JustHeapPtr) {
        let a = key, b = code, c = keyIdentifier
        key = .undefined; code = .undefined; keyIdentifier = .undefined
        justFree(h, a); justFree(h, b); justFree(h, c)
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, key); justVisitValue(visit, ctx, code); justVisitValue(visit, ctx, keyIdentifier)
        super.trace(visit, ctx)
    }
}
nonisolated final class JustFocusEventImpl: JustUIEventImpl {}
nonisolated final class JustInputEventImpl: JustUIEventImpl {
    var inputType: JustValue = .undefined, data: JustValue = .null, dataTransfer: JustValue = .null   // owned
    var isComposing = false
    var targetRanges: [JustValue] = []                                                               // owned
    override func release(_ h: JustHeapPtr) {
        let a = [inputType, data, dataTransfer] + targetRanges
        inputType = .undefined; data = .null; dataTransfer = .null; targetRanges = []
        for v in a { justFree(h, v) }
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for v in [inputType, data, dataTransfer] + targetRanges { justVisitValue(visit, ctx, v) }
        super.trace(visit, ctx)
    }
}
nonisolated final class JustCompositionEventImpl: JustUIEventImpl {
    var data: JustValue = .undefined                  // owned
    override func release(_ h: JustHeapPtr) { let d = data; data = .undefined; justFree(h, d); super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, data); super.trace(visit, ctx) }
}
nonisolated final class JustTouchEventImpl: JustUIEventImpl {
    var touches: JustValue = .null, targetTouches: JustValue = .null, changedTouches: JustValue = .null   // owned TouchLists
    var modifiers: JustEventModifiers = []
    override func release(_ h: JustHeapPtr) {
        let a = [touches, targetTouches, changedTouches]
        touches = .null; targetTouches = .null; changedTouches = .null
        for v in a { justFree(h, v) }
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for v in [touches, targetTouches, changedTouches] { justVisitValue(visit, ctx, v) }
        super.trace(visit, ctx)
    }
}
nonisolated final class JustTouchImpl: JustWrapperImpl {
    var identifier: Int32 = 0
    var target: JustValue = .null                     // owned
    var screenX = 0.0, screenY = 0.0, clientX = 0.0, clientY = 0.0, pageX = 0.0, pageY = 0.0
    var radiusX: Float = 0, radiusY: Float = 0, rotationAngle: Float = 0, force: Float = 0
    var altitude: Float = 0, azimuth: Float = 0
    var touchType = 0
    override func release(_ h: JustHeapPtr) { let t = target; target = .null; justFree(h, t) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, target) }
}
nonisolated final class JustTouchListImpl: JustWrapperImpl {
    var items: [JustValue] = []                       // owned Touch wrappers
    override func release(_ h: JustHeapPtr) { let a = items; items = []; for v in a { justFree(h, v) } }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { for v in items { justVisitValue(visit, ctx, v) } }
}

// MARK: - Shared init

nonisolated private func justUIInit<D: JustUIInitFields>(_ h: JustHeapPtr, _ e: JustUIEventImpl, _ type: JustValue, _ d: D) {
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.view = justEventViewValue(d.view)
    e.detail = d.detail
    e.initWhich = d.which
}
nonisolated private func justMouseInit<D: JustMouseInitFields>(_ h: JustHeapPtr, _ e: JustMouseEventImpl, _ type: JustValue, _ d: D) {
    justUIInit(h, e, type, d)
    e.screenX = d.screenX; e.screenY = d.screenY; e.clientX = d.clientX; e.clientY = d.clientY
    e.movementX = d.movementX; e.movementY = d.movementY
    e.modifiers = d.modifiers
    e.button = d.button; e.buttons = d.buttons
    e.relatedTarget = justEventViewValue(d.relatedTarget)
}

@inline(__always) nonisolated private func ui(_ o: UnsafeMutablePointer<JustObject>) -> JustUIEventImpl { justImplOf(o, JustUIEventImpl.self) }
@inline(__always) nonisolated private func mouse(_ o: UnsafeMutablePointer<JustObject>) -> JustMouseEventImpl { justImplOf(o, JustMouseEventImpl.self) }
@inline(__always) nonisolated private func clamp32(_ x: Double) -> Int32 { x.isFinite ? Int32(clamping: Int64(x.rounded(.down))) : 0 }

// MARK: - UIEvent

nonisolated func justImpl_UIEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_UIEventInit) -> JustValue {
    let e = JustUIEventImpl(); justUIInit(h, e, type, d)
    return justImplNewWrapper(h, "UIEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_UIEvent_initUIEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue, _ bubbles: Bool,
                                              _ cancelable: Bool, _ view: JustValue, _ detail: Int32) {
    let e = ui(o)
    guard justEventReinit(h, e, type: type, bubbles: bubbles, cancelable: cancelable) else { return }
    justEventSlotSet(h, &e.view, justEventViewValue(view))
    e.detail = detail
}
nonisolated func justImpl_UIEvent_get_view(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(ui(o).view) }
nonisolated func justImpl_UIEvent_get_detail(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { ui(o).detail }
nonisolated func justImpl_UIEvent_get_which(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { ui(o).which() }
nonisolated func justImpl_UIEvent_get_pageX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    guard let m = ui(o) as? JustMouseEventImpl else { return 0 }
    return clamp32(justMousePage(h, m).x)
}
nonisolated func justImpl_UIEvent_get_pageY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    guard let m = ui(o) as? JustMouseEventImpl else { return 0 }
    return clamp32(justMousePage(h, m).y)
}
nonisolated func justImpl_UIEvent_get_layerX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { justImpl_UIEvent_get_pageX(h, o) }
nonisolated func justImpl_UIEvent_get_layerY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { justImpl_UIEvent_get_pageY(h, o) }

// MARK: - MouseEvent

nonisolated private func justMousePage(_ h: JustHeapPtr, _ m: JustMouseEventImpl) -> (x: Double, y: Double) {
    let s = justEventProvider(h, for: m.view.isObj ? m.view : m.target).scrollOffset(h, view: m.view) ?? (0, 0)
    return (justEventCoord(m.clientX) + s.x, justEventCoord(m.clientY) + s.y)
}
nonisolated private func justMouseOffset(_ h: JustHeapPtr, _ m: JustMouseEventImpl) -> (x: Double, y: Double) {
    let c = (justEventCoord(m.clientX), justEventCoord(m.clientY))
    guard m.target.isObj, let org = justEventProvider(h, for: m.target).clientOrigin(h, of: m.target) else { return c }
    return (c.0 - org.x, c.1 - org.y)
}

nonisolated func justImpl_MouseEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_MouseEventInit) -> JustValue {
    let e = JustMouseEventImpl(); justMouseInit(h, e, type, d)
    return justImplNewWrapper(h, "MouseEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_MouseEvent_getModifierState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> Bool {
    justEventModifierState(h, mouse(o).modifiers, key)
}
nonisolated func justImpl_MouseEvent_initMouseEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                    _ bubbles: Bool, _ cancelable: Bool, _ view: JustValue, _ detail: Int32,
                                                    _ screenX: Int32, _ screenY: Int32, _ clientX: Int32, _ clientY: Int32,
                                                    _ ctrl: Bool, _ alt: Bool, _ shift: Bool, _ meta: Bool, _ button: Int16,
                                                    _ related: UnsafeMutablePointer<JustObject>?) {
    let e = mouse(o)
    guard justEventReinit(h, e, type: type, bubbles: bubbles, cancelable: cancelable) else { return }
    justEventSlotSet(h, &e.view, justEventViewValue(view))
    e.detail = detail
    e.screenX = Double(screenX); e.screenY = Double(screenY); e.clientX = Double(clientX); e.clientY = Double(clientY)
    var m: JustEventModifiers = []
    if ctrl { m.insert(.ctrl) }; if alt { m.insert(.alt) }; if shift { m.insert(.shift) }; if meta { m.insert(.meta) }
    e.modifiers = m
    e.button = button; e.buttonDown = true
    justEventSlotSet(h, &e.relatedTarget, justEventViewValue(related))
}
nonisolated func justImpl_MouseEvent_get_screenX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justEventCoord(mouse(o).screenX) }
nonisolated func justImpl_MouseEvent_get_screenY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justEventCoord(mouse(o).screenY) }
nonisolated func justImpl_MouseEvent_get_clientX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justEventCoord(mouse(o).clientX) }
nonisolated func justImpl_MouseEvent_get_clientY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justEventCoord(mouse(o).clientY) }
nonisolated func justImpl_MouseEvent_get_x(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justEventCoord(mouse(o).clientX) }
nonisolated func justImpl_MouseEvent_get_y(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justEventCoord(mouse(o).clientY) }
nonisolated func justImpl_MouseEvent_get_offsetX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justMouseOffset(h, mouse(o)).x }
nonisolated func justImpl_MouseEvent_get_offsetY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justMouseOffset(h, mouse(o)).y }
nonisolated func justImpl_MouseEvent_get_ctrlKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { mouse(o).modifiers.contains(.ctrl) }
nonisolated func justImpl_MouseEvent_get_shiftKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { mouse(o).modifiers.contains(.shift) }
nonisolated func justImpl_MouseEvent_get_altKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { mouse(o).modifiers.contains(.alt) }
nonisolated func justImpl_MouseEvent_get_metaKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { mouse(o).modifiers.contains(.meta) }
nonisolated func justImpl_MouseEvent_get_button(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int16 { mouse(o).button }
nonisolated func justImpl_MouseEvent_get_buttons(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 { mouse(o).buttons }
nonisolated func justImpl_MouseEvent_get_relatedTarget(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(mouse(o).relatedTarget) }
nonisolated func justImpl_MouseEvent_get_movementX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { mouse(o).movementX }
nonisolated func justImpl_MouseEvent_get_movementY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { mouse(o).movementY }
nonisolated func justImpl_MouseEvent_get_webkitForce(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { mouse(o).force }
/// Legacy fromElement / toElement: the related target on the "entering" / "leaving" side, else the target.
nonisolated func justImpl_MouseEvent_get_fromElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let m = mouse(o), t = m.typeString(h)
    return justDupped(t == "mouseover" || t == "mouseenter" ? m.relatedTarget : m.target)
}
nonisolated func justImpl_MouseEvent_get_toElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let m = mouse(o), t = m.typeString(h)
    return justDupped(t == "mouseout" || t == "mouseleave" ? m.relatedTarget : m.target)
}

// MARK: - PointerEvent

/// Pointer Events 3: altitude / azimuth from tilt (degrees).
nonisolated func justPointerAnglesFromTilt(_ tx: Int32, _ ty: Int32) -> (altitude: Double, azimuth: Double) {
    let xr = Double(tx) * .pi / 180, yr = Double(ty) * .pi / 180
    var az = 0.0
    if tx == 0 { az = ty > 0 ? .pi / 2 : ty < 0 ? 3 * .pi / 2 : 0 }
    else if ty == 0 { az = tx < 0 ? .pi : 0 }
    else if abs(tx) == 90 || abs(ty) == 90 { az = 0 }
    else { az = atan2(tan(yr), tan(xr)); if az < 0 { az += 2 * .pi } }
    var alt: Double
    if abs(tx) == 90 || abs(ty) == 90 { alt = 0 }
    else if tx == 0 { alt = .pi / 2 - abs(yr) }
    else if ty == 0 { alt = .pi / 2 - abs(xr) }
    else { alt = atan(1 / (tan(xr) * tan(xr) + tan(yr) * tan(yr)).squareRoot()) }
    return (alt, az)
}
/// Pointer Events 3: tilt (degrees, rounded) from altitude / azimuth.
nonisolated func justPointerTiltFromAngles(_ alt: Double, _ az: Double) -> (Int32, Int32) {
    var xr = 0.0, yr = 0.0
    if alt == 0 {
        let h = Double.pi / 2
        if az == 0 || az == 2 * .pi { xr = h } else if az == h { yr = h } else if az == .pi { xr = -h } else if az == 3 * h { yr = -h }
        else if az > 0 && az < h { xr = h; yr = h } else if az > h && az < .pi { xr = -h; yr = h }
        else if az > .pi && az < 3 * h { xr = -h; yr = -h } else if az > 3 * h && az < 2 * .pi { xr = h; yr = -h }
    } else {
        let t = tan(alt)
        xr = atan(cos(az) / t); yr = atan(sin(az) / t)
    }
    func deg(_ r: Double) -> Int32 { let d = (r * 180 / .pi).rounded(); return d.isFinite ? Int32(clamping: Int64(d)) : 0 }
    return (deg(xr), deg(yr))
}

nonisolated func justImpl_PointerEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_PointerEventInit) -> JustValue {
    let e = JustPointerEventImpl(); justMouseInit(h, e, type, d)
    e.pointerId = d.pointerId; e.width = d.width; e.height = d.height; e.pressure = d.pressure
    e.tangentialPressure = d.tangentialPressure; e.twist = d.twist; e.isPrimary = d.isPrimary
    e.pointerType = justEventStringOrEmpty(h, d.pointerType)
    e.tiltX = d.tiltX ?? 0; e.tiltY = d.tiltY ?? 0
    if d.tiltX != nil || d.tiltY != nil { (e.altitude, e.azimuth) = justPointerAnglesFromTilt(e.tiltX, e.tiltY) }
    if d.altitudeAngle != nil || d.azimuthAngle != nil {
        let alt = d.altitudeAngle ?? .pi / 2, az = d.azimuthAngle ?? 0
        (e.tiltX, e.tiltY) = justPointerTiltFromAngles(alt, az)
        if d.tiltX == nil && d.tiltY == nil { e.altitude = alt; e.azimuth = az }
    }
    for i in 0..<d.coalescedEvents.count { e.coalesced.append(justDupped(d.coalescedEvents.ptr![i])) }
    for i in 0..<d.predictedEvents.count { e.predicted.append(justDupped(d.predictedEvents.ptr![i])) }
    return justImplNewWrapper(h, "PointerEvent", e, newTarget: newTarget)
}
@inline(__always) nonisolated private func ptr(_ o: UnsafeMutablePointer<JustObject>) -> JustPointerEventImpl { justImplOf(o, JustPointerEventImpl.self) }
nonisolated private func justEventArray(_ h: JustHeapPtr, _ vs: [JustValue]) -> JustValue {
    let a = justNewArray(h, capacity: vs.count)
    if a.isException { return a }
    for v in vs { _ = justArrayPush(h, a.objPtr, justDupped(v)) }
    return a
}
nonisolated func justImpl_PointerEvent_getCoalescedEvents(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventArray(h, ptr(o).coalesced) }
nonisolated func justImpl_PointerEvent_getPredictedEvents(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventArray(h, ptr(o).predicted) }
nonisolated func justImpl_PointerEvent_get_pointerId(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { ptr(o).pointerId }
nonisolated func justImpl_PointerEvent_get_width(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { ptr(o).width }
nonisolated func justImpl_PointerEvent_get_height(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { ptr(o).height }
nonisolated func justImpl_PointerEvent_get_pressure(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { ptr(o).pressure }
nonisolated func justImpl_PointerEvent_get_tangentialPressure(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { ptr(o).tangentialPressure }
nonisolated func justImpl_PointerEvent_get_tiltX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { ptr(o).tiltX }
nonisolated func justImpl_PointerEvent_get_tiltY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { ptr(o).tiltY }
nonisolated func justImpl_PointerEvent_get_twist(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { ptr(o).twist }
nonisolated func justImpl_PointerEvent_get_altitudeAngle(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { ptr(o).altitude }
nonisolated func justImpl_PointerEvent_get_azimuthAngle(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { ptr(o).azimuth }
nonisolated func justImpl_PointerEvent_get_pointerType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventStringOrEmpty(h, ptr(o).pointerType) }
nonisolated func justImpl_PointerEvent_get_isPrimary(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { ptr(o).isPrimary }

// MARK: - WheelEvent

nonisolated func justImpl_WheelEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_WheelEventInit) -> JustValue {
    let e = JustWheelEventImpl(); justMouseInit(h, e, type, d)
    e.deltaX = d.deltaX; e.deltaY = d.deltaY; e.deltaZ = d.deltaZ; e.deltaMode = d.deltaMode
    return justImplNewWrapper(h, "WheelEvent", e, newTarget: newTarget)
}
@inline(__always) nonisolated private func wheel(_ o: UnsafeMutablePointer<JustObject>) -> JustWheelEventImpl { justImplOf(o, JustWheelEventImpl.self) }
@inline(__always) nonisolated private func wheelDelta(_ d: Double) -> Int32 { d.isFinite ? Int32(clamping: Int64((-d).rounded(.towardZero))) : 0 }
nonisolated func justImpl_WheelEvent_get_deltaX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { wheel(o).deltaX }
nonisolated func justImpl_WheelEvent_get_deltaY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { wheel(o).deltaY }
nonisolated func justImpl_WheelEvent_get_deltaZ(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { wheel(o).deltaZ }
nonisolated func justImpl_WheelEvent_get_deltaMode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { wheel(o).deltaMode }
nonisolated func justImpl_WheelEvent_get_wheelDeltaX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { wheelDelta(wheel(o).deltaX) }
nonisolated func justImpl_WheelEvent_get_wheelDeltaY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { wheelDelta(wheel(o).deltaY) }
nonisolated func justImpl_WheelEvent_get_wheelDelta(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    let y = wheelDelta(wheel(o).deltaY)
    return y != 0 ? y : wheelDelta(wheel(o).deltaX)
}
nonisolated func justImpl_WheelEvent_get_webkitDirectionInvertedFromDevice(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { false }

// MARK: - KeyboardEvent

nonisolated func justImpl_KeyboardEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_KeyboardEventInit) -> JustValue {
    let e = JustKeyboardEventImpl(); justUIInit(h, e, type, d)
    e.key = justEventStringOrEmpty(h, d.key); e.code = justEventStringOrEmpty(h, d.code); e.keyIdentifier = justNewString(h, "")
    e.location = d.location; e.repeat_ = d.repeat; e.isComposing = d.isComposing
    e.charCode = d.charCode; e.keyCode = d.keyCode; e.modifiers = d.modifiers
    return justImplNewWrapper(h, "KeyboardEvent", e, newTarget: newTarget)
}
@inline(__always) nonisolated private func kb(_ o: UnsafeMutablePointer<JustObject>) -> JustKeyboardEventImpl { justImplOf(o, JustKeyboardEventImpl.self) }
nonisolated func justImpl_KeyboardEvent_getModifierState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> Bool {
    justEventModifierState(h, kb(o).modifiers, key)
}
nonisolated func justImpl_KeyboardEvent_initKeyboardEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                          _ bubbles: Bool, _ cancelable: Bool, _ view: JustValue, _ keyIdentifier: JustValue,
                                                          _ location: UInt32, _ ctrl: Bool, _ alt: Bool, _ shift: Bool, _ meta: Bool, _ altGraph: Bool) {
    let e = kb(o)
    guard justEventReinit(h, e, type: type, bubbles: bubbles, cancelable: cancelable) else { return }
    justEventSlotSet(h, &e.view, justEventViewValue(view))
    justEventSlotSet(h, &e.keyIdentifier, justEventStringOrEmpty(h, keyIdentifier))
    e.location = location
    var m: JustEventModifiers = []
    if ctrl { m.insert(.ctrl) }; if alt { m.insert(.alt) }; if shift { m.insert(.shift) }; if meta { m.insert(.meta) }
    if altGraph { m.insert(.altGraph) }
    e.modifiers = m
}
nonisolated func justImpl_KeyboardEvent_get_key(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventStringOrEmpty(h, kb(o).key) }
nonisolated func justImpl_KeyboardEvent_get_code(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventStringOrEmpty(h, kb(o).code) }
nonisolated func justImpl_KeyboardEvent_get_keyIdentifier(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventStringOrEmpty(h, kb(o).keyIdentifier) }
nonisolated func justImpl_KeyboardEvent_get_location(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { kb(o).location }
nonisolated func justImpl_KeyboardEvent_get_ctrlKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { kb(o).modifiers.contains(.ctrl) }
nonisolated func justImpl_KeyboardEvent_get_shiftKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { kb(o).modifiers.contains(.shift) }
nonisolated func justImpl_KeyboardEvent_get_altKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { kb(o).modifiers.contains(.alt) }
nonisolated func justImpl_KeyboardEvent_get_metaKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { kb(o).modifiers.contains(.meta) }
nonisolated func justImpl_KeyboardEvent_get_repeat(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { kb(o).repeat_ }
nonisolated func justImpl_KeyboardEvent_get_isComposing(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { kb(o).isComposing }
nonisolated func justImpl_KeyboardEvent_get_charCode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { kb(o).charCode }
nonisolated func justImpl_KeyboardEvent_get_keyCode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { kb(o).keyCode }

// MARK: - FocusEvent / InputEvent / CompositionEvent

nonisolated func justImpl_FocusEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_FocusEventInit) -> JustValue {
    let e = JustFocusEventImpl(); justUIInit(h, e, type, d)
    e.relatedTarget = justEventViewValue(d.relatedTarget)
    return justImplNewWrapper(h, "FocusEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_FocusEvent_get_relatedTarget(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustFocusEventImpl.self).relatedTarget)
}

nonisolated func justImpl_InputEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_InputEventInit) -> JustValue {
    let e = JustInputEventImpl(); justUIInit(h, e, type, d)
    e.inputType = justEventStringOrEmpty(h, d.inputType)
    e.data = d.data.isString ? justDupped(d.data) : .null
    e.dataTransfer = d.dataTransfer.isObj ? justDupped(d.dataTransfer) : .null
    e.isComposing = d.isComposing
    for i in 0..<d.targetRanges.count { e.targetRanges.append(justDupped(d.targetRanges.ptr![i])) }
    return justImplNewWrapper(h, "InputEvent", e, newTarget: newTarget)
}
@inline(__always) nonisolated private func inp(_ o: UnsafeMutablePointer<JustObject>) -> JustInputEventImpl { justImplOf(o, JustInputEventImpl.self) }
nonisolated func justImpl_InputEvent_getTargetRanges(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventArray(h, inp(o).targetRanges) }
nonisolated func justImpl_InputEvent_get_inputType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventStringOrEmpty(h, inp(o).inputType) }
nonisolated func justImpl_InputEvent_get_data(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(inp(o).data) }
nonisolated func justImpl_InputEvent_get_isComposing(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { inp(o).isComposing }
nonisolated func justImpl_InputEvent_get_dataTransfer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(inp(o).dataTransfer) }

nonisolated func justImpl_CompositionEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_CompositionEventInit) -> JustValue {
    let e = JustCompositionEventImpl(); justUIInit(h, e, type, d)
    e.data = justEventStringOrEmpty(h, d.data)
    return justImplNewWrapper(h, "CompositionEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_CompositionEvent_initCompositionEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                                _ bubbles: Bool, _ cancelable: Bool, _ view: JustValue, _ data: JustValue) {
    let e = justImplOf(o, JustCompositionEventImpl.self)
    guard justEventReinit(h, e, type: type, bubbles: bubbles, cancelable: cancelable) else { return }
    justEventSlotSet(h, &e.view, justEventViewValue(view))
    justEventSlotSet(h, &e.data, justEventStringOrEmpty(h, data))
}
nonisolated func justImpl_CompositionEvent_get_data(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventStringOrEmpty(h, justImplOf(o, JustCompositionEventImpl.self).data)
}

// MARK: - Touch / TouchList / TouchEvent

nonisolated func justImpl_Touch_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ d: JustIDLDict_TouchInit) -> JustValue {
    let t = JustTouchImpl()
    t.identifier = d.identifier
    t.target = justEventViewValue(d.target)
    t.screenX = d.screenX; t.screenY = d.screenY; t.clientX = d.clientX; t.clientY = d.clientY; t.pageX = d.pageX; t.pageY = d.pageY
    t.radiusX = d.radiusX; t.radiusY = d.radiusY; t.rotationAngle = d.rotationAngle; t.force = d.force
    t.altitude = Float(d.altitudeAngle); t.azimuth = Float(d.azimuthAngle); t.touchType = d.touchType
    return justImplNewWrapper(h, "Touch", t, newTarget: newTarget)
}
@inline(__always) nonisolated private func touch(_ o: UnsafeMutablePointer<JustObject>) -> JustTouchImpl { justImplOf(o, JustTouchImpl.self) }
nonisolated func justImpl_Touch_get_identifier(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 { touch(o).identifier }
nonisolated func justImpl_Touch_get_target(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(touch(o).target) }
nonisolated func justImpl_Touch_get_screenX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { touch(o).screenX }
nonisolated func justImpl_Touch_get_screenY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { touch(o).screenY }
nonisolated func justImpl_Touch_get_clientX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { touch(o).clientX }
nonisolated func justImpl_Touch_get_clientY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { touch(o).clientY }
nonisolated func justImpl_Touch_get_pageX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { touch(o).pageX }
nonisolated func justImpl_Touch_get_pageY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { touch(o).pageY }
nonisolated func justImpl_Touch_get_radiusX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { touch(o).radiusX }
nonisolated func justImpl_Touch_get_radiusY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { touch(o).radiusY }
nonisolated func justImpl_Touch_get_rotationAngle(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { touch(o).rotationAngle }
nonisolated func justImpl_Touch_get_force(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { touch(o).force }
nonisolated func justImpl_Touch_get_altitudeAngle(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { touch(o).altitude }
nonisolated func justImpl_Touch_get_azimuthAngle(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Float { touch(o).azimuth }
nonisolated func justImpl_Touch_get_touchType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, touch(o).touchType == 1 ? "stylus" : "direct")
}

/// A new TouchList wrapper (owned) holding `items` (borrowed Touch wrappers).
nonisolated func justNewTouchList(_ h: JustHeapPtr, _ items: [JustValue]) -> JustValue {
    let l = JustTouchListImpl()
    l.items = items.map { justDupped($0) }
    return justImplNewWrapper(h, "TouchList", l)
}
@inline(__always) nonisolated private func tl(_ o: UnsafeMutablePointer<JustObject>) -> JustTouchListImpl { justImplOf(o, JustTouchListImpl.self) }
nonisolated func justImpl_TouchList_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(tl(o).items.count) }
nonisolated func justImpl_TouchList_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(tl(o).items.count) }
nonisolated func justImpl_TouchList_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let a = tl(o).items
    return Int(i) < a.count ? justDupped(a[Int(i)]) : .uninitialized
}
nonisolated func justImpl_TouchList_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let a = tl(o).items
    return Int(i) < a.count ? justDupped(a[Int(i)]) : .null
}

nonisolated func justImpl_TouchEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue, _ d: JustIDLDict_TouchEventInit) -> JustValue {
    let e = JustTouchEventImpl(); justUIInit(h, e, type, d)
    e.modifiers = d.modifiers
    func list(_ l: JustValueList) -> JustValue {
        var a: [JustValue] = []
        for i in 0..<l.count { a.append(l.ptr![i]) }
        return justNewTouchList(h, a)
    }
    e.touches = list(d.touches); e.targetTouches = list(d.targetTouches); e.changedTouches = list(d.changedTouches)
    for v in [e.touches, e.targetTouches, e.changedTouches] where v.isException {
        e.release(h); return v
    }
    return justImplNewWrapper(h, "TouchEvent", e, newTarget: newTarget)
}
@inline(__always) nonisolated private func te(_ o: UnsafeMutablePointer<JustObject>) -> JustTouchEventImpl { justImplOf(o, JustTouchEventImpl.self) }
nonisolated private func justTouchListOrEmpty(_ h: JustHeapPtr, _ e: JustTouchEventImpl, _ slot: ReferenceWritableKeyPath<JustTouchEventImpl, JustValue>) -> JustValue {
    if !e[keyPath: slot].isObj {
        let l = justNewTouchList(h, [])
        if l.isException { return l }
        e[keyPath: slot] = l
    }
    return justDupped(e[keyPath: slot])
}
nonisolated func justImpl_TouchEvent_getModifierState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> Bool {
    justEventModifierState(h, te(o).modifiers, key)
}
nonisolated func justImpl_TouchEvent_get_touches(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justTouchListOrEmpty(h, te(o), \.touches) }
nonisolated func justImpl_TouchEvent_get_targetTouches(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justTouchListOrEmpty(h, te(o), \.targetTouches) }
nonisolated func justImpl_TouchEvent_get_changedTouches(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justTouchListOrEmpty(h, te(o), \.changedTouches) }
nonisolated func justImpl_TouchEvent_get_altKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { te(o).modifiers.contains(.alt) }
nonisolated func justImpl_TouchEvent_get_metaKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { te(o).modifiers.contains(.meta) }
nonisolated func justImpl_TouchEvent_get_ctrlKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { te(o).modifiers.contains(.ctrl) }
nonisolated func justImpl_TouchEvent_get_shiftKey(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { te(o).modifiers.contains(.shift) }
