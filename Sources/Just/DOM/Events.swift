// DOM/Events.swift — BRG-06: the event model. Impl-backed wrappers (`JustWrapperImpl`), EventTarget listener storage
// (`JustEventTargetImpl`, traced), the Event payload (`JustEventImpl`), the event path seam (`JustEventPathProvider`)
// and per-realm event state. The dispatch algorithm is DOM/EventDispatch.swift; the generated impl contract for
// EventTarget / Event / CustomEvent is DOM/EventImpls.swift; on<type> handler attributes DOM/EventHandlers.swift; the
// UI event family DOM/UIEvents.swift. IDL: Tools/just-idl/Overlay/brg06.idl.
//
// Ported logic: JeffJS DOM/JeffJSEventBridge.swift (dispatch, listener records, options, legacy types, default
// passive, the `load`-stops-at-document rule), rewritten against the DOM spec §2.7–§2.10.
//
// Seam for the node bindings (DOM-19) and Window (BRG-19): a realm registers a `JustEventPathProvider`
// (`justSetEventPathProvider`). Every question dispatch asks about trees — "get the parent", shadow roots, slots,
// retargeting, activation behaviour, default passive — goes through it; with no provider every target is a lone,
// non-node target (path = [target]). Listener lists live in the wrapper's payload: a payload that is a
// `JustEventTargetImpl` (subclass it for node payloads) is used directly, any other payload is resolved with
// `provider.listenerStore(h, o)`.
//
// Seam kept for BRG-07 (its DOM/EventsShim.swift is deleted when both merge): `JustWrapperImpl`, `justImplNewWrapper`,
// `justImplOf`, `justImplIfIs`, `JustEventTargetImpl.listenersChanged/hasListeners`, `justEventHandlerGet/Set`,
// `JustEventImpl`, `justNewTrustedEvent`, `justDispatchEvent`, `justFireSimpleEvent`. AbortSignal is reached through
// `justEventSignalHooks` (BRG-07 sets it: aborted test + "add an abort algorithm").

import Foundation

// MARK: - Impl-backed wrappers

/// The payload of an impl-backed wrapper (a Swift object retained +1 by the wrapper; released by its finalize).
nonisolated class JustWrapperImpl {
    /// The wrapper (not owned); nil once it was finalized.
    final var obj: UnsafeMutablePointer<JustObject>? = nil
    /// The wrapper holds +1 on itself (engine-side root, see `root`).
    final var rooted = false
    /// Frees the owned JS values (finalize, or teardown).
    func release(_ h: JustHeapPtr) {}
    /// Visits the owned JS values (cycle collector).
    func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {}
    /// Called by the finalizer after `release`: unlink from peers (no JS may run).
    func finalized(_ h: JustHeapPtr) {}

    /// Keeps the wrapper alive while the host needs it (an untraced +1: the cycle collector sees an external ref).
    final func root(_ h: JustHeapPtr) {
        guard !rooted, let o = obj else { return }
        rooted = true
        justDup(.obj(o))
    }
    /// Drops the root. May free the wrapper (and run its finalize): call last.
    final func unroot(_ h: JustHeapPtr) {
        guard rooted, let o = obj else { rooted = false; return }
        rooted = false
        if justCycleDying(o) { return }
        justFree(h, .obj(o))
    }
    /// The wrapper as a value (+1), null when it is gone.
    final func value() -> JustValue {
        guard let o = obj else { return .null }
        return justDupped(.obj(o))
    }
}

nonisolated let justImplFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    o.pointee.a = 0
    let impl = Unmanaged<JustWrapperImpl>.fromOpaque(p).takeRetainedValue()
    let h = justHeap(hp)
    impl.obj = nil
    impl.rooted = false
    impl.release(h)
    impl.finalized(h)
}
nonisolated let justImplTrace: JustTraceFn = { _, op, visit, ctx in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    Unmanaged<JustWrapperImpl>.fromOpaque(p).takeUnretainedValue().trace(visit, ctx)
}

/// A new wrapper of interface `iface` (current realm) owning `impl` (owned result, or .exception).
nonisolated func justImplNewWrapper(_ h: JustHeapPtr, _ iface: StaticString, _ impl: JustWrapperImpl,
                                    newTarget: JustValue = .undefined) -> JustValue {
    guard let id = justIDLInterfaceId(h, iface) else { impl.release(h); return JustValue(bits: justIDLThrowIllegalConstructor(h)) }
    let cls = justIDLWrapperClass(h, id, finalize: justImplFinalize, trace: justImplTrace)
    let p = Unmanaged.passRetained(impl).toOpaque()
    let v = justIDLNewWrapper(h, id, payload: p, cls: cls, newTarget: newTarget)
    if v.isException {
        Unmanaged<JustWrapperImpl>.fromOpaque(p).release()
        impl.release(h)
        return v
    }
    impl.obj = v.objPtr
    return v
}

/// Is `o` a wrapper whose payload is a `JustWrapperImpl`?
@inline(__always) nonisolated func justIsImplWrapper(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    guard justIDLWrapperID(o) >= 0, justHostPayload(o) != nil,
          let f = justClassInfo(h, o.pointee.classID).pointee.finalize else { return false }
    return unsafeBitCast(f, to: UnsafeRawPointer.self) == unsafeBitCast(justImplFinalize, to: UnsafeRawPointer.self)
}

/// The impl of a wrapper that passed the brand check of an interface whose payload is a `T`.
@inline(__always) nonisolated func justImplOf<T: JustWrapperImpl>(_ o: UnsafeMutablePointer<JustObject>, _: T.Type) -> T {
    unsafeDowncast(Unmanaged<JustWrapperImpl>.fromOpaque(justHostPayload(o).unsafelyUnwrapped).takeUnretainedValue(), to: T.self)
}
/// The impl of `v` when it is an impl-backed wrapper implementing `iface`, else nil.
nonisolated func justImplIfIs<T: JustWrapperImpl>(_ h: JustHeapPtr, _ v: JustValue, _ iface: StaticString, _: T.Type) -> T? {
    guard v.isObj, let id = justIDLInterfaceId(h, iface), justIDLImplements(h, v, id), justIsImplWrapper(h, v.objPtr) else { return nil }
    return Unmanaged<JustWrapperImpl>.fromOpaque(justHostPayload(v.objPtr).unsafelyUnwrapped).takeUnretainedValue() as? T
}

// MARK: - Listeners

/// HTML event handler flavours (§8.1.8.1): what the handler is called with and how its return value cancels.
nonisolated enum JustEventHandlerKind: UInt8 {
    case normal          // EventHandler: `false` cancels
    case onError         // OnErrorEventHandler: an ErrorEvent "error" passes (message, source, lineno, colno, error); `true` cancels
    case onBeforeUnload  // OnBeforeUnloadEventHandler: a non-null return cancels
}

/// One registered listener (DOM "event listener"). A class: a dispatch snapshot sees `removed`.
nonisolated final class JustEventListener {
    let type: String
    var callback: JustValue                           // owned; for a handler entry, the handler value (null while uncompiled)
    let capture: Bool, once: Bool, passive: Bool
    let isHandler: Bool                               // the listener of an `on<type>` event handler attribute
    var handlerKind: JustEventHandlerKind = .normal
    var handlerSource: String? = nil                  // uncompiled content-attribute handler body
    var removed = false
    init(type: String, callback: JustValue, capture: Bool, once: Bool, passive: Bool, isHandler: Bool) {
        self.type = type; self.callback = callback; self.capture = capture; self.once = once; self.passive = passive
        self.isHandler = isHandler
    }
}

/// The listener list of an EventTarget (the payload of EventTarget wrappers; subclass it for node payloads).
nonisolated class JustEventTargetImpl: JustWrapperImpl {
    final var listeners: [JustEventListener] = []

    /// Called after a listener or handler was added / removed (node wrapper promotion D84, MessagePort start, ...).
    func listenersChanged(_ h: JustHeapPtr) {}

    /// "Get the parent" of a non-node target that has one (BRG-15: IDBRequest -> IDBTransaction -> IDBDatabase), owned;
    /// nil = ask the realm's path provider. Such a parent joins the path like a Window (target unchanged, bubble phase).
    func eventParent(_ h: JustHeapPtr) -> JustValue? { nil }

    final func hasListeners(_ type: String) -> Bool { listeners.contains { $0.type == type && !$0.removed } }

    /// Removes `l` (DOM "remove an event listener"): flagged removed, its callback released.
    final func removeListener(_ h: JustHeapPtr, _ l: JustEventListener) {
        guard !l.removed else { return }
        l.removed = true
        if let i = listeners.firstIndex(where: { $0 === l }) { listeners.remove(at: i) }
        let cb = l.callback
        l.callback = .undefined
        justFree(h, cb)
    }

    /// Drops every listener (wrapper finalize, node adoption into a dead document, teardown).
    final func removeAllListeners(_ h: JustHeapPtr) {
        let ls = listeners
        listeners = []
        for l in ls { l.removed = true; let cb = l.callback; l.callback = .undefined; justFree(h, cb) }
    }

    override func release(_ h: JustHeapPtr) { removeAllListeners(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for l in listeners { justVisitValue(visit, ctx, l.callback) }
    }
}

// MARK: - AbortSignal seam (BRG-07)

/// How listeners reach AbortSignal (BRG-07 sets `justEventSignalHooks` when it installs): `isAborted(signal)` and
/// "add an abort algorithm" (`addAbortStep(h, signal, step)`). Nil = no AbortSignal in this build: `signal` is ignored.
nonisolated struct JustEventSignalHooks {
    var isAborted: (UnsafeMutablePointer<JustObject>) -> Bool
    var addAbortStep: (JustHeapPtr, UnsafeMutablePointer<JustObject>, @escaping (JustHeapPtr) -> Void) -> Void
}
nonisolated(unsafe) var justEventSignalHooks: JustEventSignalHooks? = nil

/// `AddEventListenerOptions.signal` as an object pointer: the member is `object` while AbortSignal is outside the
/// generated set and an interface pointer once BRG-07's IDL is in it (both spellings compile).
@inline(__always) nonisolated func justEventSignalObject(_ v: JustValue) -> UnsafeMutablePointer<JustObject>? { v.isObj ? v.objPtr : nil }
@inline(__always) nonisolated func justEventSignalObject(_ p: UnsafeMutablePointer<JustObject>?) -> UnsafeMutablePointer<JustObject>? { p }

// MARK: - Event payload

/// One struct of an event's path (DOM §2.9).
nonisolated struct JustEventPathEntry {
    var invocationTarget: JustValue          // owned
    var inShadowTree: Bool                   // invocation-target-in-shadow-tree
    var shadowAdjustedTarget: JustValue      // owned, .null when none
    var relatedTarget: JustValue             // owned, .null when none
    var rootOfClosedTree: Bool
    var slotInClosedTree: Bool
}

/// The payload of every Event wrapper (UI events subclass it).
nonisolated class JustEventImpl: JustWrapperImpl {
    final var type: JustValue = .undefined            // owned string
    final var bubbles = false, cancelable = false, composed = false, isTrusted = false
    final var canceled = false, dispatching = false, initialized = false
    final var stopPropagation = false, stopImmediate = false, inPassiveListener = false
    final var phase: UInt16 = 0
    final var target: JustValue = .null               // owned
    final var relatedTarget: JustValue = .null        // owned (MouseEvent / FocusEvent; retargeted during dispatch)
    final var currentTarget: JustValue = .null        // owned
    final var path: [JustEventPathEntry] = []         // owned values; non-empty only while dispatching
    /// DOM "legacyOutputDidListenersThrowFlag" (BRG-15: IndexedDB aborts the transaction): set when a listener threw.
    final var listenerThrew = false
    final var timeStamp: Double = 0

    final func setType(_ h: JustHeapPtr, _ v: JustValue) { let o = type; type = justDupped(v); justFree(h, o) }
    final func typeString(_ h: JustHeapPtr) -> String { type.isString ? (justToSwiftString(h, type) ?? "") : "" }

    final func clearPath(_ h: JustHeapPtr) {
        let p = path
        path = []
        for e in p { justFree(h, e.invocationTarget); justFree(h, e.shadowAdjustedTarget); justFree(h, e.relatedTarget) }
    }

    override func release(_ h: JustHeapPtr) {
        let a = type, b = target, c = currentTarget, d = relatedTarget
        type = .undefined; target = .null; currentTarget = .null; relatedTarget = .null
        justFree(h, a); justFree(h, b); justFree(h, c); justFree(h, d)
        clearPath(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, type); justVisitValue(visit, ctx, target)
        justVisitValue(visit, ctx, currentTarget); justVisitValue(visit, ctx, relatedTarget)
        for e in path {
            justVisitValue(visit, ctx, e.invocationTarget); justVisitValue(visit, ctx, e.shadowAdjustedTarget)
            justVisitValue(visit, ctx, e.relatedTarget)
        }
    }
}

/// Replaces an owned slot (`v` consumed).
@inline(__always) nonisolated func justEventSlotSet(_ h: JustHeapPtr, _ slot: inout JustValue, _ v: JustValue) {
    let o = slot; slot = v; justFree(h, o)
}

// MARK: - Event path provider (DOM-19 / BRG-19 seam)

/// Tree questions of the dispatch algorithm. Every value argument is borrowed; values returned are owned. The default
/// implementations describe a target that is not a node (no parent, no shadow tree, no activation behaviour).
nonisolated protocol JustEventPathProvider: AnyObject {
    /// DOM "get the parent" of `target` for `event` (Node: assigned slot or parent; ShadowRoot: host unless the event
    /// is not composed and the root is the event's path's first invocation target's root; Document: the Window unless
    /// the event is `load`; Window: null). `.null` = none.
    func parent(_ h: JustHeapPtr, of target: JustValue, event: JustEventImpl) -> JustValue
    /// `t` is a node.
    func isNode(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    /// `t` is a Window (a global with a document).
    func isWindow(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    /// `t` is a node whose root is a shadow root.
    func isInShadowTree(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    /// `t` is a shadow root whose mode is "closed".
    func isClosedShadowRoot(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    /// `t`'s root is a shadow root whose mode is "closed".
    func rootIsClosedShadowRoot(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    /// `t` is a slottable that is assigned.
    func isAssignedSlottable(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    /// `ancestor` is a node and `node`'s root is a shadow-including inclusive ancestor of it.
    func rootOf(_ h: JustHeapPtr, _ node: JustValue, isShadowIncludingInclusiveAncestorOf ancestor: JustValue) -> Bool
    /// DOM "retarget `a` against `b`" (`a` may be .null).
    func retarget(_ h: JustHeapPtr, _ a: JustValue, against b: JustValue) -> JustValue
    /// The document of a Window for HTML's legacy load-event target override.
    func legacyTarget(_ h: JustHeapPtr, _ t: JustValue) -> JustValue
    /// Activation behaviour hooks (HTML: links, form controls, labels, details summary, ...).
    func hasActivationBehavior(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    func legacyPreActivation(_ h: JustHeapPtr, _ t: JustValue, event: JustEventImpl)
    func activation(_ h: JustHeapPtr, _ t: JustValue, event: JustValue)
    func legacyCanceledActivation(_ h: JustHeapPtr, _ t: JustValue, event: JustEventImpl)
    /// DOM "default passive value" (touchstart/touchmove/wheel/mousewheel on Window, Document, <html>, <body>).
    func isDefaultPassiveTarget(_ h: JustHeapPtr, _ t: JustValue) -> Bool
    /// The listener list of a wrapper whose payload is not a `JustEventTargetImpl` (nil: not an EventTarget).
    func listenerStore(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl?
    /// Layout for MouseEvent: the view's scroll offset (pageX = clientX + scrollX) and the target's padding-box
    /// origin in client coordinates (offsetX = clientX - originX). nil = no layout.
    func scrollOffset(_ h: JustHeapPtr, view: JustValue) -> (x: Double, y: Double)?
    func clientOrigin(_ h: JustHeapPtr, of target: JustValue) -> (x: Double, y: Double)?
    /// Compiles a content-attribute event handler (HTML "getting the current value of the event handler": the
    /// element / form owner / document scopes). Owned function, or .exception. Default: a function in global scope.
    func compileEventHandler(_ h: JustHeapPtr, target: JustValue, name: String, params: [String], body: String) -> JustValue
}

nonisolated extension JustEventPathProvider {
    func parent(_ h: JustHeapPtr, of target: JustValue, event: JustEventImpl) -> JustValue { .null }
    func isNode(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func isWindow(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func isInShadowTree(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func isClosedShadowRoot(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func rootIsClosedShadowRoot(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func isAssignedSlottable(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func rootOf(_ h: JustHeapPtr, _ node: JustValue, isShadowIncludingInclusiveAncestorOf ancestor: JustValue) -> Bool { false }
    func retarget(_ h: JustHeapPtr, _ a: JustValue, against b: JustValue) -> JustValue { justDupped(a) }
    func legacyTarget(_ h: JustHeapPtr, _ t: JustValue) -> JustValue { justDupped(t) }
    func hasActivationBehavior(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func legacyPreActivation(_ h: JustHeapPtr, _ t: JustValue, event: JustEventImpl) {}
    func activation(_ h: JustHeapPtr, _ t: JustValue, event: JustValue) {}
    func legacyCanceledActivation(_ h: JustHeapPtr, _ t: JustValue, event: JustEventImpl) {}
    func isDefaultPassiveTarget(_ h: JustHeapPtr, _ t: JustValue) -> Bool { false }
    func listenerStore(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl? { nil }
    func scrollOffset(_ h: JustHeapPtr, view: JustValue) -> (x: Double, y: Double)? { nil }
    func clientOrigin(_ h: JustHeapPtr, of target: JustValue) -> (x: Double, y: Double)? { nil }
    func compileEventHandler(_ h: JustHeapPtr, target: JustValue, name: String, params: [String], body: String) -> JustValue {
        justEventCompileGlobalHandler(h, params: params, body: body)
    }
}

/// The provider used when a realm registered none (every target is a lone target).
nonisolated final class JustNoTreePathProvider: JustEventPathProvider {
    static let shared = JustNoTreePathProvider()
}

// MARK: - Per-realm state

/// Per-realm event state (on `JustHostState.eventState`).
nonisolated final class JustEventRealmState {
    var provider: JustEventPathProvider? = nil
    /// The realm's time origin on the loop clock (ms): `timeStamp` is relative to it.
    var timeOrigin: Double = 0
    /// HTML "current event" of the realm's global (window.event): borrowed bits while a listener runs, 0 = undefined.
    var currentEvent: UInt64 = 0
}

nonisolated func justEventRealmState(_ r: JustRealmPtr) -> JustEventRealmState {
    let hs = justHostState(r)
    if let s = hs.eventState { return s }
    let s = JustEventRealmState()
    s.timeOrigin = justLoopNow(r.pointee.heap)
    hs.eventState = s
    return s
}

/// Sets the realm's time origin now (the web surface install calls it; BRG-08's Performance may call it with its own).
nonisolated func justEventRealmInit(_ h: JustHeapPtr, timeOrigin: Double? = nil) {
    justEventRealmState(h.pointee.realm).timeOrigin = timeOrigin ?? justLoopNow(h)
}

/// Registers the realm's event path provider (DOM-19 / BRG-19). nil = no trees.
nonisolated func justSetEventPathProvider(_ r: JustRealmPtr, _ p: JustEventPathProvider?) {
    justEventRealmState(r).provider = p
}

/// The provider of the realm that created `o` (or of the current realm for non-objects).
nonisolated func justEventProvider(_ h: JustHeapPtr, for v: JustValue) -> JustEventPathProvider {
    var r = h.pointee.realm
    if v.isObj, let rr = h.pointee.realms[Int(v.objPtr.pointee.realm)] { r = rr }
    return justHostStateIfAny(r)?.eventState?.provider ?? JustNoTreePathProvider.shared
}

/// The current event of the current realm's global (window.event): owned, undefined outside a listener.
nonisolated func justEventCurrentEvent(_ h: JustHeapPtr) -> JustValue {
    guard let s = justHostStateIfAny(h.pointee.realm)?.eventState, s.currentEvent != 0 else { return .undefined }
    return justDupped(JustValue(bits: s.currentEvent))
}

/// An event's `timeStamp` now: milliseconds from the realm's time origin on `JustRuntime.clock`, coarsened to 1 ms.
nonisolated func justEventNow(_ h: JustHeapPtr) -> Double {
    let s = justEventRealmState(h.pointee.realm)
    return max(0, (justLoopNow(h) - s.timeOrigin).rounded(.down))
}

/// The listener list of EventTarget wrapper `o`, nil when it has none.
nonisolated func justEventTargetImpl(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl? {
    if justIsImplWrapper(h, o) {
        return Unmanaged<JustWrapperImpl>.fromOpaque(justHostPayload(o).unsafelyUnwrapped).takeUnretainedValue() as? JustEventTargetImpl
    }
    return justEventProvider(h, for: .obj(o)).listenerStore(h, o)
}

/// Compiles `body` as a function of `params` in the current realm's global scope (owned, or .exception).
nonisolated func justEventCompileGlobalHandler(_ h: JustHeapPtr, params: [String], body: String) -> JustValue {
    var args: [JustValue] = params.map { justNewString(h, $0) }
    args.append(justNewString(h, body))
    defer { for a in args { justFree(h, a) } }
    return args.withUnsafeMutableBufferPointer { b in
        justCreateDynamicFunction(h, kind: .normal, newTarget: .undefined, UnsafeMutableRawPointer(b.baseAddress!), Int32(b.count))
    }
}
