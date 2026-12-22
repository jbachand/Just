// DOM/EventDispatch.swift — BRG-06: DOM §2.9 "dispatch" (capture -> target -> bubble over the event path), "invoke",
// "inner invoke", HTML's event handler processing algorithm, composedPath (§2.2), the host entry
// `justDispatchHostEvent` (trusted events from native input) and the BRG-07 seam helpers.
//
// Ported from JeffJS DOM/JeffJSEventBridge.swift (`dispatch` / `invoke` / `innerInvoke`): the listener snapshot per
// target, `once` removal before the call, passive listeners cannot cancel, listener exceptions reported and the
// dispatch goes on, the legacy prefixed types for trusted animation/transition events. Path construction, retargeting,
// closed-shadow-tree hiding and activation follow the DOM spec over `JustEventPathProvider`.
// WebKit behaviour kept: the stop-propagation flags are cleared when a dispatch starts (an event stopped before
// `dispatchEvent` still reaches its listeners); `cancelBubble = false` never clears the flag.

import Foundation

// MARK: - Dispatch

/// Text of the InvalidStateError for an event that is being dispatched or was never initialized (JeffJS's wording).
nonisolated let justEventDispatchingText = "Failed to execute 'dispatchEvent' on 'EventTarget': The event is already being dispatched."
nonisolated let justEventUninitializedText = "Failed to execute 'dispatchEvent' on 'EventTarget': The event provided is uninitialized."

/// DOM "dispatch" `event` (wrapper `ev`, payload `e`, both borrowed) to `target` (borrowed EventTarget wrapper).
/// Returns false when the event was canceled; nil when it threw InvalidStateError (already dispatching / not
/// initialized). Listener exceptions are reported (`h.errorHook`), never thrown. `legacyTargetOverride`: HTML's
/// Window-fires-at-document override.
@discardableResult
nonisolated func justEventDispatch(_ h: JustHeapPtr, target tv: JustValue, event ev: JustValue, _ e: JustEventImpl,
                                   legacyTargetOverride: Bool = false) -> Bool? {
    if e.dispatching || !e.initialized {
        _ = justThrowDOMException(h, "InvalidStateError", e.dispatching ? justEventDispatchingText : justEventUninitializedText)
        return nil
    }
    e.dispatching = true
    e.listenerThrew = false
    e.stopPropagation = false; e.stopImmediate = false
    let p = justEventProvider(h, for: tv)
    var target = justDupped(tv)
    let targetOverride = legacyTargetOverride ? p.legacyTarget(h, tv) : justDupped(tv)
    var activationTarget: JustValue = .null
    var clearTargets = false
    let originalRelated = justDupped(e.relatedTarget)
    let relatedTarget = p.retarget(h, originalRelated, against: target)

    if target.bits != relatedTarget.bits || target.bits == originalRelated.bits {
        let isActivation = e is JustMouseEventImpl && e.typeString(h) == "click"
        if isActivation && p.hasActivationBehavior(h, target) { activationTarget = justDupped(target) }
        var slottable: JustValue = p.isAssignedSlottable(h, target) ? justDupped(target) : .null
        var slotInClosedTree = false
        e.path.append(JustEventPathEntry(invocationTarget: justDupped(target), inShadowTree: p.isInShadowTree(h, target),
                                         shadowAdjustedTarget: targetOverride, relatedTarget: relatedTarget,
                                         rootOfClosedTree: p.isClosedShadowRoot(h, target), slotInClosedTree: false))
        var (parent, hostParent) = justEventGetParent(h, p, target, e)
        var guardSteps = 0
        while !parent.isNull && !parent.isUndefined && guardSteps < 100_000 {
            guardSteps += 1
            if !slottable.isNull {
                justFree(h, slottable); slottable = .null
                if p.rootIsClosedShadowRoot(h, parent) { slotInClosedTree = true }
            }
            if p.isAssignedSlottable(h, parent) { slottable = justDupped(parent) }
            let rel = p.retarget(h, originalRelated, against: parent)
            let entry = { (adjusted: JustValue) in
                JustEventPathEntry(invocationTarget: justDupped(parent), inShadowTree: p.isInShadowTree(h, parent),
                                   shadowAdjustedTarget: adjusted, relatedTarget: rel,
                                   rootOfClosedTree: p.isClosedShadowRoot(h, parent), slotInClosedTree: slotInClosedTree)
            }
            if hostParent || p.isWindow(h, parent) || (p.isNode(h, parent) && p.rootOf(h, target, isShadowIncludingInclusiveAncestorOf: parent)) {
                if isActivation && e.bubbles && activationTarget.isNull && p.hasActivationBehavior(h, parent) {
                    activationTarget = justDupped(parent)
                }
                e.path.append(entry(.null))
            } else if parent.bits == rel.bits {
                justFree(h, rel)
                justFree(h, parent); parent = .null
            } else {
                justEventSlotSet(h, &target, justDupped(parent))
                if isActivation && activationTarget.isNull && p.hasActivationBehavior(h, target) {
                    activationTarget = justDupped(target)
                }
                e.path.append(entry(justDupped(parent)))
            }
            if !parent.isNull {
                let (next, nh) = justEventGetParent(h, p, parent, e)
                justFree(h, parent)
                parent = next; hostParent = nh
            }
            slotInClosedTree = false
        }
        justFree(h, parent)
        justFree(h, slottable)

        if let last = e.path.last(where: { !$0.shadowAdjustedTarget.isNull }) {
            clearTargets = p.isInShadowTree(h, last.shadowAdjustedTarget) || p.isInShadowTree(h, last.relatedTarget)
        }
        if !activationTarget.isNull { p.legacyPreActivation(h, activationTarget, event: e) }

        // Capture: outermost first; the target's entries are AT_TARGET.
        var i = e.path.count - 1
        while i >= 0 && !justLoopTerminated(h) {
            e.phase = e.path[i].shadowAdjustedTarget.isNull ? 1 : 2
            justEventInvoke(h, ev, e, index: i, capturing: true)
            i -= 1
        }
        // Target and bubble.
        i = 0
        while i < e.path.count && !justLoopTerminated(h) {
            if !e.path[i].shadowAdjustedTarget.isNull { e.phase = 2 }
            else if !e.bubbles { i += 1; continue }
            else { e.phase = 3 }
            justEventInvoke(h, ev, e, index: i, capturing: false)
            i += 1
        }
    } else {
        justFree(h, relatedTarget)
        justFree(h, targetOverride)
    }
    justFree(h, target)
    justFree(h, originalRelated)

    e.phase = 0
    justEventSlotSet(h, &e.currentTarget, .null)
    e.clearPath(h)
    e.dispatching = false
    e.stopPropagation = false
    e.stopImmediate = false
    if clearTargets {
        justEventSlotSet(h, &e.target, .null)
        justEventSlotSet(h, &e.relatedTarget, .null)
    }
    if !activationTarget.isNull {
        if !e.canceled { p.activation(h, activationTarget, event: ev) }
        else { p.legacyCanceledActivation(h, activationTarget, event: e) }
        justFree(h, activationTarget)
    }
    return !e.canceled
}

/// "Get the parent" of `t` (owned) and whether it came from the target's impl (`JustEventTargetImpl.eventParent`).
nonisolated private func justEventGetParent(_ h: JustHeapPtr, _ p: JustEventPathProvider, _ t: JustValue,
                                            _ e: JustEventImpl) -> (JustValue, Bool) {
    if t.isObj, justIsImplWrapper(h, t.objPtr), let ti = justEventTargetImpl(h, t.objPtr), let v = ti.eventParent(h) { return (v, true) }
    return (p.parent(h, of: t, event: e), false)
}

/// DOM §2.9 legacy event types: a trusted event of one of these types that finds no listener of its own type at a
/// target is invoked there again under the prefixed name (JeffJS `legacyEventTypes`).
nonisolated let justEventLegacyTypes: [String: String] = [
    "animationend": "webkitAnimationEnd", "animationiteration": "webkitAnimationIteration",
    "animationstart": "webkitAnimationStart", "transitionend": "webkitTransitionEnd",
]

/// DOM "invoke" for path entry `index`.
nonisolated private func justEventInvoke(_ h: JustHeapPtr, _ ev: JustValue, _ e: JustEventImpl, index: Int, capturing: Bool) {
    // target = the shadow-adjusted target of the last entry at or before `index` that has one.
    var j = index
    while j >= 0 && e.path[j].shadowAdjustedTarget.isNull { j -= 1 }
    if j >= 0 { justEventSlotSet(h, &e.target, justDupped(e.path[j].shadowAdjustedTarget)) }
    justEventSlotSet(h, &e.relatedTarget, justDupped(e.path[index].relatedTarget))
    if e.stopPropagation { return }
    let ct = e.path[index].invocationTarget
    justEventSlotSet(h, &e.currentTarget, justDupped(ct))
    guard ct.isObj, let store = justEventTargetImpl(h, ct.objPtr), !store.listeners.isEmpty else { return }
    let inShadow = e.path[index].inShadowTree
    let type = e.typeString(h)
    let found = justEventInnerInvoke(h, ev, e, store: store, currentTarget: ct, type: type, capturing: capturing, inShadowTree: inShadow)
    if !found && e.isTrusted, let legacy = justEventLegacyTypes[type] {
        let original = justDupped(e.type)
        let lt = justNewString(h, legacy)
        justEventSlotSet(h, &e.type, lt)
        _ = justEventInnerInvoke(h, ev, e, store: store, currentTarget: ct, type: legacy, capturing: capturing, inShadowTree: inShadow)
        justEventSlotSet(h, &e.type, original)
    }
}

/// DOM "inner invoke": the listeners of `type` registered when the invoke began. Returns `found`.
nonisolated private func justEventInnerInvoke(_ h: JustHeapPtr, _ ev: JustValue, _ e: JustEventImpl, store: JustEventTargetImpl,
                                              currentTarget: JustValue, type: String, capturing: Bool, inShadowTree: Bool) -> Bool {
    let snapshot = store.listeners
    var found = false
    var changed = false
    let rs = justEventRealmState(h.pointee.realm)
    for l in snapshot {
        if l.removed || l.type != type { continue }
        found = true
        if capturing != l.capture { continue }
        let cb = justDupped(l.callback)
        if l.once { store.removeListener(h, l); changed = true }
        let savedEvent = rs.currentEvent
        if !inShadowTree { rs.currentEvent = ev.bits }
        if l.passive { e.inPassiveListener = true }
        let r: JustValue
        if l.isHandler {
            r = justEventHandlerProcess(h, l, cb, ev, e, currentTarget: currentTarget)
        } else {
            r = justEventCallListener(h, cb, ev, currentTarget: currentTarget)
        }
        justFree(h, cb)
        if r.isException { e.listenerThrew = true; justLoopReport(h) } else { justFree(h, r) }
        e.inPassiveListener = false
        rs.currentEvent = savedEvent
        if e.stopImmediate || justLoopTerminated(h) { break }
    }
    if changed { store.listenersChanged(h) }
    return found
}

/// Calls an EventListener (WebIDL "call a user object's operation" with this = currentTarget for callables).
nonisolated private func justEventCallListener(_ h: JustHeapPtr, _ cb: JustValue, _ ev: JustValue, currentTarget: JustValue) -> JustValue {
    var arg = ev
    if justIsCallable(h, cb) {
        return withUnsafePointer(to: &arg) { justCall(h, cb, currentTarget, $0, 1) }
    }
    guard cb.isObj else { return .undefined }
    let f = justGet(h, cb.objPtr, justStaticAtom(h, "handleEvent"))
    if f.isException { return f }
    defer { justFree(h, f) }
    if !justIsCallable(h, f) {
        return justThrow(h, .typeError, "The listener object has no callable handleEvent")   // JeffJS's text
    }
    return withUnsafePointer(to: &arg) { justCall(h, f, cb, $0, 1) }
}

// MARK: - composedPath

/// DOM §2.2 composedPath() (owned Array).
nonisolated func justEventComposedPath(_ h: JustHeapPtr, _ e: JustEventImpl) -> JustValue {
    let a = justNewArray(h, capacity: e.path.count)
    if a.isException || e.path.isEmpty || e.currentTarget.isNull { return a }
    let path = e.path
    var out: [JustValue] = [e.currentTarget]
    var ctIndex = 0, ctHidden = 0
    var index = path.count - 1
    while index >= 0 {
        if path[index].rootOfClosedTree { ctHidden += 1 }
        if path[index].invocationTarget.bits == e.currentTarget.bits { ctIndex = index; break }
        if path[index].slotInClosedTree { ctHidden -= 1 }
        index -= 1
    }
    var cur = ctHidden, maxHidden = ctHidden
    index = ctIndex - 1
    while index >= 0 {
        if path[index].rootOfClosedTree { cur += 1 }
        if cur <= maxHidden { out.insert(path[index].invocationTarget, at: 0) }
        if path[index].slotInClosedTree { cur -= 1; if cur < maxHidden { maxHidden = cur } }
        index -= 1
    }
    cur = ctHidden; maxHidden = ctHidden
    index = ctIndex + 1
    while index < path.count {
        if path[index].slotInClosedTree { cur += 1 }
        if cur <= maxHidden { out.append(path[index].invocationTarget) }
        if path[index].rootOfClosedTree { cur -= 1; if cur < maxHidden { maxHidden = cur } }
        index += 1
    }
    for v in out { _ = justArrayPush(h, a.objPtr, justDupped(v)) }
    return a
}

// MARK: - Host entry (trusted events)

/// Dispatches `event` (an Event wrapper, borrowed) at `target` as a TRUSTED event (the embedder's native taps / keys /
/// lifecycle). Returns false when canceled; nil when `event` is not an Event or is already being dispatched.
@discardableResult
nonisolated func justDispatchHostEvent(_ h: JustHeapPtr, target: JustValue, event: JustValue,
                                      legacyTargetOverride: Bool = false) -> Bool? {
    guard let e = justImplIfIs(h, event, "Event", JustEventImpl.self) else { return nil }
    e.isTrusted = true
    let r = justEventDispatch(h, target: target, event: event, e, legacyTargetOverride: legacyTargetOverride)
    if r == nil, let x = justTakeCatchableException(h) { justFree(h, x) }
    return r
}

/// Builds a trusted event from `spec` (current realm) and dispatches it at `target`. Returns the dispatch result
/// (false = canceled), nil when the realm has no such interface.
@discardableResult
nonisolated func justDispatchHostEvent(_ h: JustHeapPtr, target: JustValue, _ spec: JustHostEvent,
                                      legacyTargetOverride: Bool = false) -> Bool? {
    let ev = justNewHostEvent(h, spec)
    guard !ev.isException else { if let x = justTakeCatchableException(h) { justFree(h, x) }; return nil }
    defer { justFree(h, ev) }
    return justDispatchHostEvent(h, target: target, event: ev, legacyTargetOverride: legacyTargetOverride)
}

// MARK: - BRG-07 seam

/// A trusted `Event` of `type` (owned wrapper + its impl), current realm. nil when the realm has no Event interface.
nonisolated func justNewTrustedEvent(_ h: JustHeapPtr, _ type: String, bubbles: Bool = false,
                                     cancelable: Bool = false) -> (JustValue, JustEventImpl)? {
    let e = JustEventImpl()
    let t = justNewString(h, type)
    justEventInit(h, e, type: t, bubbles: bubbles, cancelable: cancelable, trusted: true)
    justFree(h, t)
    let v = justImplNewWrapper(h, "Event", e)
    if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return nil }
    return (v, e)
}

/// DOM "dispatch" for an impl-backed target (BRG-07's signature). `event` borrowed.
@discardableResult
nonisolated func justDispatchEvent(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ event: JustValue, _ e: JustEventImpl) -> Bool? {
    let tv = t.value()
    defer { justFree(h, tv) }
    return justEventDispatch(h, target: tv, event: event, e)
}

/// Fires a trusted, non-bubbling, non-cancelable `Event` named `type` at `t` (DOM "fire an event").
nonisolated func justFireSimpleEvent(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ type: String) {
    guard t.obj != nil, let (ev, e) = justNewTrustedEvent(h, type) else { return }
    _ = justDispatchEvent(h, t, ev, e)
    justFree(h, ev)
}

/// Fires a trusted event at any EventTarget wrapper (`target` borrowed). Returns the dispatch result.
@discardableResult
nonisolated func justFireEvent(_ h: JustHeapPtr, at target: JustValue, _ type: String, bubbles: Bool = false,
                               cancelable: Bool = false) -> Bool {
    guard let (ev, e) = justNewTrustedEvent(h, type, bubbles: bubbles, cancelable: cancelable) else { return true }
    defer { justFree(h, ev) }
    return justEventDispatch(h, target: target, event: ev, e) ?? true
}
