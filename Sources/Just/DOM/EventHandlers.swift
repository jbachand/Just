// DOM/EventHandlers.swift — BRG-06: HTML §8.1.8 event handler IDL attributes (`on<type>`) as a reusable helper for
// HTMLElement / Document / Window / AbortSignal / MessagePort impls. An impl of `attribute EventHandler onclick` is
//
//     justImpl_X_get_onclick(h, o) -> JustValue  { justEventHandlerGet(h, justEventTargetImpl(h, o)!, "click") }
//     justImpl_X_set_onclick(h, o, v)            { justEventHandlerSet(h, justEventTargetImpl(h, o)!, "click", v) }
//
// (the binding already applied [LegacyTreatNonObjectAsNull]: a non-object arrives as null). Ordering semantics (HTML,
// and JeffJS's `on<type>` handling): the handler's listener is appended to the target's list when it is first set
// non-null; changing the value keeps its position; setting null removes it (setting it again appends at the end).
// Content attributes: `justEventHandlerSetSource` stores the body uncompiled; it is compiled on first get / invoke
// through the provider's `compileEventHandler` (a SyntaxError is reported and the handler becomes null).
// Return value (the event handler processing algorithm): EventHandler `false` cancels; OnErrorEventHandler on an
// ErrorEvent `error` gets (message, filename, lineno, colno, error) and `true` cancels; OnBeforeUnloadEventHandler: a
// non-null return cancels. Cancel = preventDefault's rules (cancelable, not in a passive listener).

import Foundation

/// Event types whose listeners default to passive on Window / Document / <html> / <body> (DOM "default passive value").
nonisolated let justEventDefaultPassiveTypes: Set<String> = ["touchstart", "touchmove", "wheel", "mousewheel"]

/// DOM "default passive value" for `type` at target `t` (borrowed wrapper value).
nonisolated func justEventDefaultPassive(_ h: JustHeapPtr, _ t: JustValue, _ type: String) -> Bool {
    justEventDefaultPassiveTypes.contains(type) && justEventProvider(h, for: t).isDefaultPassiveTarget(h, t)
}

nonisolated private func justEventHandlerEntry(_ t: JustEventTargetImpl, _ type: String) -> JustEventListener? {
    t.listeners.first { $0.isHandler && $0.type == type }
}

/// The handler value (+1) of `on<type>`, or null. An uncompiled content-attribute handler is compiled first.
nonisolated func justEventHandlerGet(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ type: String) -> JustValue {
    guard let l = justEventHandlerEntry(t, type) else { return .null }
    justEventHandlerCompileIfNeeded(h, t, l)
    return l.callback.isUndefined ? .null : justDupped(l.callback)
}

/// Sets `on<type>` to `v` (borrowed; null/undefined removes). `kind` = the attribute's IDL type.
nonisolated func justEventHandlerSet(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ type: String, _ v: JustValue,
                                     kind: JustEventHandlerKind = .normal) {
    let existing = justEventHandlerEntry(t, type)
    if v.isUndefinedOrNull || !v.isObj {
        guard let l = existing else { return }
        t.removeListener(h, l)
    } else if let l = existing {
        l.handlerSource = nil
        l.handlerKind = kind
        let old = l.callback
        l.callback = justDupped(v)
        justFree(h, old)
        return                                       // position kept; the list did not change
    } else {
        justEventHandlerAppend(h, t, type, callback: justDupped(v), source: nil, kind: kind)
    }
    t.listenersChanged(h)
}

/// Sets `on<type>` from a content attribute (`body` = the attribute value), compiled lazily. nil removes.
nonisolated func justEventHandlerSetSource(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ type: String, _ body: String?,
                                           kind: JustEventHandlerKind = .normal) {
    let existing = justEventHandlerEntry(t, type)
    guard let body else {
        if let l = existing { t.removeListener(h, l); t.listenersChanged(h) }
        return
    }
    if let l = existing {
        let old = l.callback
        l.callback = .undefined
        l.handlerSource = body
        l.handlerKind = kind
        justFree(h, old)
        return
    }
    justEventHandlerAppend(h, t, type, callback: .undefined, source: body, kind: kind)
    t.listenersChanged(h)
}

nonisolated private func justEventHandlerAppend(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ type: String, callback: JustValue,
                                                source: String?, kind: JustEventHandlerKind) {
    let tv = t.value()
    let passive = justEventDefaultPassive(h, tv, type)
    justFree(h, tv)
    let l = JustEventListener(type: type, callback: callback, capture: false, once: false, passive: passive, isHandler: true)
    l.handlerSource = source
    l.handlerKind = kind
    t.listeners.append(l)
}

/// HTML "getting the current value of the event handler": compiles an uncompiled handler.
nonisolated private func justEventHandlerCompileIfNeeded(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ l: JustEventListener) {
    guard let body = l.handlerSource else { return }
    l.handlerSource = nil
    let tv = t.value()
    defer { justFree(h, tv) }
    let params: [String]
    switch l.handlerKind {
    case .onError: params = ["event", "source", "lineno", "colno", "error"]
    default: params = ["event"]
    }
    let f = justEventProvider(h, for: tv).compileEventHandler(h, target: tv, name: "on" + l.type, params: params, body: body)
    if f.isException { justLoopReport(h); return }
    let old = l.callback
    l.callback = f
    justFree(h, old)
}

/// HTML "the event handler processing algorithm" for handler listener `l` (`cb` = its value at invoke time, borrowed).
/// Returns the call's result (owned) or .exception (the caller reports it).
nonisolated func justEventHandlerProcess(_ h: JustHeapPtr, _ l: JustEventListener, _ cb0: JustValue, _ ev: JustValue,
                                         _ e: JustEventImpl, currentTarget: JustValue) -> JustValue {
    var cb = cb0
    var compiled = false
    if l.handlerSource != nil, let t = justEventTargetImpl(h, currentTarget.objPtr) {
        justEventHandlerCompileIfNeeded(h, t, l)
        cb = justDupped(l.callback); compiled = true
    }
    defer { if compiled { justFree(h, cb) } }
    if cb.isUndefinedOrNull { return .undefined }
    let type = e.typeString(h)
    let r: JustValue
    var specialError = false
    if l.handlerKind == .onError && type == "error" && justImplIfIs(h, ev, "ErrorEvent", JustEventImpl.self) != nil {
        // (event's message, filename, lineno, colno, error)
        specialError = true
        var args: [JustValue] = []
        for n: StaticString in ["message", "filename", "lineno", "colno", "error"] {
            let v = justGet(h, ev.objPtr, justStaticAtom(h, n))
            if v.isException { for a in args { justFree(h, a) }; return v }
            args.append(v)
        }
        r = args.withUnsafeBufferPointer { justIDLInvokeCallback(h, cb, this: currentTarget, $0) }
        for a in args { justFree(h, a) }
    } else {
        var arg = ev
        r = withUnsafePointer(to: &arg) { justIDLInvokeCallback(h, cb, this: currentTarget, UnsafeBufferPointer(start: $0, count: 1)) }
    }
    if r.isException { return r }
    switch l.handlerKind {
    case .onBeforeUnload where type == "beforeunload":
        if !r.isUndefinedOrNull {
            justEventCancel(e)
            if let unload = e as? JustBeforeUnloadEvent,
               unload.returnText.isUndefined || justToSwiftString(h, unload.returnText)?.isEmpty == true {
                let text = justIDLToDOMString(h, r)
                if text.isException { justFree(h, r); return text }
                justFree(h, unload.returnText)
                unload.returnText = text
            }
        }
    default:
        if specialError ? (r.isBool && r.boolValue) : (r.isBool && !r.boolValue) { justEventCancel(e) }
    }
    return r
}

/// DOM "set the canceled flag" (preventDefault's rules).
@inline(__always) nonisolated func justEventCancel(_ e: JustEventImpl) {
    if e.cancelable && !e.inPassiveListener { e.canceled = true }
}
