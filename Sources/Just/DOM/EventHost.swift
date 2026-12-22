// DOM/EventHost.swift — BRG-06: the embedder's description of a native input event (`JustHostEvent`) and its
// conversion into a trusted Event / MouseEvent / PointerEvent / KeyboardEvent / FocusEvent / InputEvent / WheelEvent /
// TouchEvent wrapper. `justDispatchHostEvent(h, target:, spec)` (EventDispatch.swift) builds one and dispatches it.

import Foundation

/// One touch point of a host TouchEvent. `target` borrowed.
public nonisolated struct JustHostTouch {
    public var identifier: Int32
    public var target: JustValue
    public var clientX: Double, clientY: Double, screenX: Double, screenY: Double, pageX: Double, pageY: Double
    public var radiusX: Float = 0, radiusY: Float = 0, force: Float = 0
    public init(identifier: Int32, target: JustValue? = nil, clientX: Double, clientY: Double) {
        self.identifier = identifier; self.target = target ?? .null; self.clientX = clientX; self.clientY = clientY
        self.screenX = clientX; self.screenY = clientY; self.pageX = clientX; self.pageY = clientY
    }
}

/// A native input event. Fields a kind does not use are ignored. Values are borrowed.
public nonisolated struct JustHostEvent {
    public enum Kind { case event, mouse, pointer, keyboard, focus, input, wheel, touch, transition, animation, pageTransition, beforeUnload }
    public var kind: Kind
    public var type: String
    public var bubbles = false, cancelable = false, composed = false
    public var detail: Int32 = 0
    public var view: JustValue = .null
    // Mouse / pointer / wheel
    public var screenX = 0.0, screenY = 0.0, clientX = 0.0, clientY = 0.0, movementX = 0.0, movementY = 0.0
    public var button: Int16 = 0, buttons: UInt16 = 0
    public var modifiers: JustEventModifiers = []
    public var relatedTarget: JustValue = .null
    // Pointer
    public var pointerId: Int32 = 0, pointerType = "", isPrimary = false
    public var pressure: Float = 0, width = 1.0, height = 1.0, tiltX: Int32 = 0, tiltY: Int32 = 0
    // Keyboard
    public var key = "", code = "", location: UInt32 = 0, isRepeat = false, isComposing = false
    public var keyCode: UInt32 = 0, charCode: UInt32 = 0
    // Input
    public var inputType = "", data: String? = nil
    // Wheel
    public var deltaX = 0.0, deltaY = 0.0, deltaZ = 0.0, deltaMode: UInt32 = 0
    // Touch
    public var touches: [JustHostTouch] = [], targetTouches: [JustHostTouch] = [], changedTouches: [JustHostTouch] = []
    // CSS transition or animation name and elapsed active time in seconds.
    public var cssName = "", pseudoElement = "", elapsedTime = 0.0
    public var persisted = false

    public init(_ kind: Kind, _ type: String, bubbles: Bool = false, cancelable: Bool = false, composed: Bool = false) {
        self.kind = kind; self.type = type; self.bubbles = bubbles; self.cancelable = cancelable; self.composed = composed
    }
}

/// The current readiness of an attached document.
public nonisolated enum JustDocumentReadyState: String, Sendable {
    case loading, interactive, complete
}

nonisolated extension JustContext {
    /// Dispatches a trusted event at a host node, or at Window when `node` is nil. Returns false if canceled.
    /// A nil result means the target or event type is unavailable. For the top-level load event, set
    /// `legacyTargetOverride` so listeners on Window see its document as `event.target`.
    @discardableResult
    public func dispatchHostEvent(_ event: JustHostEvent, target node: (any JustHostNode)? = nil,
                                  relatedTarget: (any JustHostNode)? = nil,
                                  legacyTargetOverride: Bool = false) -> Bool? {
        live()
        runtime.depth += 1
        defer { runtime.depth -= 1 }
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        guard justIDLCache(h) != nil else { return nil }
        let target = node.map { justDOMEventNodeValue(h, $0) } ?? justDupped(global)
        defer { justFree(h, target) }
        guard target.isObj, node != nil || justDOMIsWindow(h, target) else { return nil }
        let related = justDOMEventNodeValue(h, relatedTarget)
        defer { justFree(h, related) }
        var event = event
        if relatedTarget != nil { event.relatedTarget = related }
        if event.view.isNull, justDOMIsWindow(h, global) { event.view = global }
        for keyPath in [\JustHostEvent.touches, \.targetTouches, \.changedTouches] {
            for index in event[keyPath: keyPath].indices where event[keyPath: keyPath][index].target.isNull {
                event[keyPath: keyPath][index].target = target
            }
        }
        return justDispatchHostEvent(h, target: target, event, legacyTargetOverride: legacyTargetOverride)
    }

    /// Updates the attached document and fires a trusted `readystatechange` on a change.
    public func setDocumentReadyState(_ state: JustDocumentReadyState) {
        live()
        guard let page = justHostStateIfAny(realm)?.page, let document = page.document,
              page.documentReadyState != state else { return }
        page.documentReadyState = state
        dispatchHostEvent(JustHostEvent(.event, "readystatechange"), target: document)
        withRealm { page.activeFontSet?.documentReady(h) }
    }
}

nonisolated private func justHostTouchList(_ h: JustHeapPtr, _ ts: [JustHostTouch]) -> JustValue {
    var items: [JustValue] = []
    defer { for v in items { justFree(h, v) } }
    for t in ts {
        let impl = JustTouchImpl()
        impl.identifier = t.identifier; impl.target = t.target.isObj ? justDupped(t.target) : .null
        impl.clientX = t.clientX; impl.clientY = t.clientY; impl.screenX = t.screenX; impl.screenY = t.screenY
        impl.pageX = t.pageX; impl.pageY = t.pageY; impl.radiusX = t.radiusX; impl.radiusY = t.radiusY; impl.force = t.force
        let v = justImplNewWrapper(h, "Touch", impl)
        if v.isException { return v }
        items.append(v)
    }
    return justNewTouchList(h, items)
}

/// A new trusted event wrapper (owned) for `s`, current realm; .exception when the interface is missing.
nonisolated func justNewHostEvent(_ h: JustHeapPtr, _ s: JustHostEvent) -> JustValue {
    let e: JustEventImpl, iface: StaticString
    func mouseFields(_ m: JustMouseEventImpl) {
        m.screenX = s.screenX; m.screenY = s.screenY; m.clientX = s.clientX; m.clientY = s.clientY
        m.movementX = s.movementX; m.movementY = s.movementY
        m.button = s.button; m.buttons = s.buttons; m.modifiers = s.modifiers
        m.relatedTarget = s.relatedTarget.isObj ? justDupped(s.relatedTarget) : .null
    }
    switch s.kind {
    case .event: e = JustEventImpl(); iface = "Event"
    case .pageTransition:
        let transition = JustPageTransitionEvent()
        transition.persisted = s.persisted
        e = transition; iface = "PageTransitionEvent"
    case .beforeUnload: e = JustBeforeUnloadEvent(); iface = "BeforeUnloadEvent"
    case .transition, .animation:
        let styleEvent = JustCSSAnimationEvent()
        styleEvent.name = justNewString(h, s.cssName)
        styleEvent.pseudo = justNewString(h, s.pseudoElement)
        styleEvent.elapsedTime = s.elapsedTime
        e = styleEvent
        iface = s.kind == .transition ? "TransitionEvent" : "AnimationEvent"
    case .mouse: let m = JustMouseEventImpl(); mouseFields(m); e = m; iface = "MouseEvent"
    case .pointer:
        let p = JustPointerEventImpl(); mouseFields(p)
        p.pointerId = s.pointerId; p.pointerType = justNewString(h, s.pointerType); p.isPrimary = s.isPrimary
        p.pressure = s.pressure; p.width = s.width; p.height = s.height; p.tiltX = s.tiltX; p.tiltY = s.tiltY
        (p.altitude, p.azimuth) = justPointerAnglesFromTilt(s.tiltX, s.tiltY)
        e = p; iface = "PointerEvent"
    case .wheel:
        let w = JustWheelEventImpl(); mouseFields(w)
        w.deltaX = s.deltaX; w.deltaY = s.deltaY; w.deltaZ = s.deltaZ; w.deltaMode = s.deltaMode
        e = w; iface = "WheelEvent"
    case .keyboard:
        let k = JustKeyboardEventImpl()
        k.key = justNewString(h, s.key); k.code = justNewString(h, s.code); k.keyIdentifier = justNewString(h, "")
        k.location = s.location; k.repeat_ = s.isRepeat; k.isComposing = s.isComposing
        k.keyCode = s.keyCode; k.charCode = s.charCode; k.modifiers = s.modifiers
        k.initWhich = s.keyCode != 0 ? s.keyCode : s.charCode
        e = k; iface = "KeyboardEvent"
    case .focus:
        let f = JustFocusEventImpl()
        f.relatedTarget = s.relatedTarget.isObj ? justDupped(s.relatedTarget) : .null
        e = f; iface = "FocusEvent"
    case .input:
        let i = JustInputEventImpl()
        i.inputType = justNewString(h, s.inputType); i.data = s.data.map { justNewString(h, $0) } ?? .null
        i.isComposing = s.isComposing
        e = i; iface = "InputEvent"
    case .touch:
        let t = JustTouchEventImpl()
        t.modifiers = s.modifiers
        for (slot, list) in [(\JustTouchEventImpl.touches, s.touches), (\.targetTouches, s.targetTouches), (\.changedTouches, s.changedTouches)] {
            let v = justHostTouchList(h, list)
            if v.isException { t.release(h); return v }
            t[keyPath: slot] = v
        }
        e = t; iface = "TouchEvent"
    }
    if let u = e as? JustUIEventImpl {
        u.view = s.view.isObj ? justDupped(s.view) : .null
        u.detail = s.detail
    }
    let t = justNewString(h, s.type)
    justEventInit(h, e, type: t, bubbles: s.bubbles, cancelable: s.cancelable, composed: s.composed, trusted: true)
    justFree(h, t)
    return justImplNewWrapper(h, iface, e)
}
