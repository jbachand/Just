// DOM/EventImpls.swift — BRG-06: the generated impl contract (Bindings/Web.generated.swift, Tools/just-idl/Overlay/
// brg06.idl) for EventTarget, Event and CustomEvent. Listener options and the "add / remove an event listener" steps
// follow DOM §2.7 (ported from JeffJS `addEventListener` / `parseListenerOptions`).

import Foundation

// MARK: - Event initialization

/// DOM "initialize" `e`: type, flags, time stamp. `type` borrowed.
nonisolated func justEventInit(_ h: JustHeapPtr, _ e: JustEventImpl, type: JustValue, bubbles: Bool, cancelable: Bool,
                               composed: Bool = false, trusted: Bool) {
    e.setType(h, type)
    e.bubbles = bubbles; e.cancelable = cancelable; e.composed = composed; e.isTrusted = trusted
    e.initialized = true
    e.timeStamp = justEventNow(h)
}

/// DOM "initialize" for the legacy init*Event methods: ignored while dispatching; clears the flags.
nonisolated func justEventReinit(_ h: JustHeapPtr, _ e: JustEventImpl, type: JustValue, bubbles: Bool, cancelable: Bool) -> Bool {
    if e.dispatching { return false }
    e.initialized = true
    e.stopPropagation = false; e.stopImmediate = false; e.canceled = false; e.isTrusted = false
    justEventSlotSet(h, &e.target, .null)
    e.setType(h, type)
    e.bubbles = bubbles; e.cancelable = cancelable
    return true
}

// MARK: - EventTarget

nonisolated func justImpl_EventTarget_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justImplNewWrapper(h, "EventTarget", JustEventTargetImpl(), newTarget: newTarget)
}

/// The listener list of a brand-checked EventTarget `o`; a TypeError is pending when it has none.
nonisolated private func justEventStoreOrThrow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl? {
    if let t = justEventTargetImpl(h, o) { return t }
    _ = justThrow(h, .typeError, "Illegal invocation")
    return nil
}

/// (AddEventListenerOptions or boolean) / (EventListenerOptions or boolean) flattened. nil: threw. `signal` borrowed
/// for the duration of `body`.
nonisolated private func justListenerOptions(_ h: JustHeapPtr, _ u: JustIDLUnion, add: Bool,
                                             _ body: (_ capture: Bool, _ once: Bool, _ passive: Bool?, _ signal: UnsafeMutablePointer<JustObject>?) -> Void) {
    if u.tag == 1 { body(u.value.isBool && u.value.boolValue, false, nil, nil); return }
    if !add {
        var d = JustIDLDict_EventListenerOptions()
        guard justIDLConvert_EventListenerOptions(h, u.value, &d) else { return }
        body(d.capture, false, nil, nil)
        return
    }
    var d = JustIDLDict_AddEventListenerOptions()
    guard justIDLConvert_AddEventListenerOptions(h, u.value, &d) else { return }
    defer { justIDLFree_AddEventListenerOptions(h, &d) }
    body(d.capture, d.once, d.passive, justEventSignalObject(d.signal))
}

/// DOM "add an event listener" (also the Swift API for host code). `callback` borrowed.
nonisolated func justEventAddListener(_ h: JustHeapPtr, _ t: JustEventTargetImpl, type: String, callback: JustValue,
                                      capture: Bool = false, once: Bool = false, passive: Bool? = nil,
                                      signal: UnsafeMutablePointer<JustObject>? = nil) {
    if let s = signal, let hooks = justEventSignalHooks, hooks.isAborted(s) { return }
    if callback.isUndefinedOrNull { return }
    if t.listeners.contains(where: { !$0.isHandler && !$0.removed && $0.type == type && $0.capture == capture && $0.callback.bits == callback.bits }) { return }
    var pas = passive ?? false
    if passive == nil {
        let tv = t.value()
        pas = justEventDefaultPassive(h, tv, type)
        justFree(h, tv)
    }
    let l = JustEventListener(type: type, callback: justDupped(callback), capture: capture, once: once, passive: pas, isHandler: false)
    t.listeners.append(l)
    if let s = signal, let hooks = justEventSignalHooks {
        hooks.addAbortStep(h, s) { [weak t, weak l] h in
            guard let t, let l, t.obj != nil, !l.removed else { return }
            t.removeListener(h, l)
            t.listenersChanged(h)
        }
    }
    t.listenersChanged(h)
}

/// DOM "remove an event listener" by (type, callback, capture). `callback` borrowed.
nonisolated func justEventRemoveListener(_ h: JustHeapPtr, _ t: JustEventTargetImpl, type: String, callback: JustValue, capture: Bool = false) {
    guard let l = t.listeners.first(where: { !$0.isHandler && $0.type == type && $0.capture == capture && $0.callback.bits == callback.bits }) else { return }
    t.removeListener(h, l)
    t.listenersChanged(h)
}

nonisolated func justImpl_EventTarget_addEventListener(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                       _ callback: JustValue, _ options: JustIDLUnion) {
    guard let t = justEventStoreOrThrow(h, o) else { return }
    justListenerOptions(h, options, add: true) { capture, once, passive, signal in
        justEventAddListener(h, t, type: justToSwiftString(h, type) ?? "", callback: callback, capture: capture,
                             once: once, passive: passive, signal: signal)
    }
}

nonisolated func justImpl_EventTarget_removeEventListener(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                          _ callback: JustValue, _ options: JustIDLUnion) {
    guard let t = justEventStoreOrThrow(h, o) else { return }
    justListenerOptions(h, options, add: false) { capture, _, _, _ in
        if callback.isUndefinedOrNull { return }
        justEventRemoveListener(h, t, type: justToSwiftString(h, type) ?? "", callback: callback, capture: capture)
    }
}

nonisolated func justImpl_EventTarget_dispatchEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                    _ ev: UnsafeMutablePointer<JustObject>) -> Bool {
    let e = justImplOf(ev, JustEventImpl.self)
    if e.dispatching || !e.initialized {
        _ = justThrowDOMException(h, "InvalidStateError", e.dispatching ? justEventDispatchingText : justEventUninitializedText)
        return false
    }
    e.isTrusted = false
    return justEventDispatch(h, target: .obj(o), event: .obj(ev), e) ?? false
}

// MARK: - Event

@inline(__always) nonisolated func justEventOf(_ o: UnsafeMutablePointer<JustObject>) -> JustEventImpl { justImplOf(o, JustEventImpl.self) }

nonisolated func justImpl_Event_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                            _ d: JustIDLDict_EventInit) -> JustValue {
    let e = JustEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    return justImplNewWrapper(h, "Event", e, newTarget: newTarget)
}
nonisolated func justImpl_Event_composedPath(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventComposedPath(h, justEventOf(o))
}
nonisolated func justImpl_Event_stopPropagation(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) { justEventOf(o).stopPropagation = true }
nonisolated func justImpl_Event_stopImmediatePropagation(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let e = justEventOf(o); e.stopPropagation = true; e.stopImmediate = true
}
nonisolated func justImpl_Event_preventDefault(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) { justEventCancel(justEventOf(o)) }
nonisolated func justImpl_Event_initEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                          _ bubbles: Bool, _ cancelable: Bool) {
    _ = justEventReinit(h, justEventOf(o), type: type, bubbles: bubbles, cancelable: cancelable)
}
nonisolated func justImpl_Event_get_type(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let t = justEventOf(o).type
    return t.isString ? justDupped(t) : justNewString(h, "")
}
nonisolated func justImpl_Event_get_target(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(justEventOf(o).target) }
nonisolated func justImpl_Event_get_currentTarget(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(justEventOf(o).currentTarget) }
nonisolated func justImpl_Event_get_eventPhase(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 { justEventOf(o).phase }
nonisolated func justImpl_Event_get_cancelBubble(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { justEventOf(o).stopPropagation }
nonisolated func justImpl_Event_set_cancelBubble(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    if v { justEventOf(o).stopPropagation = true }
}
nonisolated func justImpl_Event_get_bubbles(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { justEventOf(o).bubbles }
nonisolated func justImpl_Event_get_cancelable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { justEventOf(o).cancelable }
nonisolated func justImpl_Event_get_defaultPrevented(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { justEventOf(o).canceled }
nonisolated func justImpl_Event_get_composed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { justEventOf(o).composed }
nonisolated func justImpl_Event_get_timeStamp(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { justEventOf(o).timeStamp }
nonisolated func justImpl_Event_get_srcElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(justEventOf(o).target) }
nonisolated func justImpl_Event_get_returnValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { !justEventOf(o).canceled }
nonisolated func justImpl_Event_set_returnValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    if !v { justEventCancel(justEventOf(o)) }
}
nonisolated func justImpl_Event_get_isTrusted(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { justEventOf(o).isTrusted }

// MARK: - CustomEvent

nonisolated final class JustCustomEventImpl: JustEventImpl {
    var detail: JustValue = .null                     // owned
    override func release(_ h: JustHeapPtr) { let d = detail; detail = .null; justFree(h, d); super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, detail); super.trace(visit, ctx) }
}

nonisolated func justImpl_CustomEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                  _ d: JustIDLDict_CustomEventInit) -> JustValue {
    let e = JustCustomEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.detail = d.detail.isUndefined ? .null : justDupped(d.detail)
    return justImplNewWrapper(h, "CustomEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_CustomEvent_initCustomEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                      _ bubbles: Bool, _ cancelable: Bool, _ detail: JustValue) {
    let e = justImplOf(o, JustCustomEventImpl.self)
    guard justEventReinit(h, e, type: type, bubbles: bubbles, cancelable: cancelable) else { return }
    justEventSlotSet(h, &e.detail, detail.isUndefined ? .null : justDupped(detail))
}
nonisolated func justImpl_CustomEvent_get_detail(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustCustomEventImpl.self).detail)
}

// MARK: - createEvent (Document.createEvent, DOM-19)

/// DOM "createEvent": a new UNINITIALIZED event (owned) of the interface `name` names (ASCII case-insensitive, DOM
/// §4.5 table, restricted to this package's interfaces), timeStamp set, isTrusted false. nil: not supported (the caller
/// throws NotSupportedError).
nonisolated func justCreateEvent(_ h: JustHeapPtr, _ name: String) -> JustValue? {
    let impl: JustEventImpl, iface: StaticString
    switch name.lowercased() {
    case "event", "events", "htmlevents", "svgevents": impl = JustEventImpl(); iface = "Event"
    case "customevent": impl = JustCustomEventImpl(); iface = "CustomEvent"
    case "uievent", "uievents": impl = JustUIEventImpl(); iface = "UIEvent"
    case "mouseevent", "mouseevents": impl = JustMouseEventImpl(); iface = "MouseEvent"
    case "focusevent": impl = JustFocusEventImpl(); iface = "FocusEvent"
    case "keyboardevent": impl = JustKeyboardEventImpl(); iface = "KeyboardEvent"
    case "compositionevent": impl = JustCompositionEventImpl(); iface = "CompositionEvent"
    case "touchevent": impl = JustTouchEventImpl(); iface = "TouchEvent"
    // MORE-EVENTS (DOM/MoreEvents.swift): the names WebKit's createEvent also takes for these.
    case "dragevent" where !justMoreEventsLegacy: impl = JustDragEventImpl(); iface = "DragEvent"
    case "devicemotionevent" where !justMoreEventsLegacy: impl = JustDeviceMotionEventImpl(); iface = "DeviceMotionEvent"
    case "deviceorientationevent" where !justMoreEventsLegacy: impl = JustDeviceOrientationEventImpl(); iface = "DeviceOrientationEvent"
    default: return nil
    }
    let empty = justNewString(h, "")
    justEventInit(h, impl, type: empty, bubbles: false, cancelable: false, trusted: false)
    justFree(h, empty)
    impl.initialized = false
    if let m = impl as? JustMouseEventImpl { m.buttonDown = false }
    let v = justImplNewWrapper(h, iface, impl)
    if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return nil }
    return v
}
