// DOM/Abort.swift — BRG-07: AbortController / AbortSignal (DOM §3.1-3.2), the impl side of brg07.idl.
//
// Behaviour (DOM spec; texts from JeffJS's sources, Environment/JeffJSPolyfills.swift 450-510):
//   * `new AbortSignal()` is "Illegal constructor"; AbortController() without new: "Constructor requires 'new' operator".
//   * abort() with no reason: a created-not-thrown DOMException AbortError "signal is aborted without reason" (no
//     stack); AbortSignal.timeout: DOMException TimeoutError "signal timed out" (JeffJS's texts).
//   * "signal abort": reason set, dependents get the same reason, THEN the abort algorithms + the `abort` event of the
//     signal, then of each dependent (so a dependent reads aborted=true inside the source's listener).
//   * AbortSignal.timeout(ms): [EnforceRange] unsigned long long; the timer is BRG-02's store, internal (no id).
//   * AbortSignal.any: dependents link to non-dependent sources only (DOM "create a dependent abort signal").
// Lifetime (refcount, no tracing GC): a controller owns its signal; a timeout signal is owned by its pending timer;
// a dependent signal is rooted while it is not aborted, has `abort` listeners, and some source is alive (DOM §3.2
// "Garbage collection"). Sources and dependents know each other weakly (Swift weak refs to the impls).

import Foundation

/// Texts (JeffJS's AbortSignal, Environment/JeffJSPolyfills.swift 464 / 496).
nonisolated let justAbortDefaultMessage = "signal is aborted without reason"
nonisolated let justAbortTimeoutMessage = "signal timed out"

nonisolated final class JustWeakSignal { weak var s: JustAbortSignalImpl?; init(_ s: JustAbortSignalImpl) { self.s = s } }

nonisolated final class JustAbortSignalImpl: JustEventTargetImpl {
    var aborted = false
    var reason: JustValue = .undefined                // owned
    var algorithms: [(JustHeapPtr) -> Void] = []
    var dependent = false
    var sources: [JustWeakSignal] = []
    var dependents: [JustWeakSignal] = []

    override func release(_ h: JustHeapPtr) {
        super.release(h)
        let r = reason; reason = .undefined; justFree(h, r)
        algorithms = []
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, reason)
    }
    override func finalized(_ h: JustHeapPtr) {
        // A source died: its dependents may have lost their last live source.
        for d in dependents { if let s = d.s, s.obj != nil { s.updateRoot(h) } }
    }
    override func listenersChanged(_ h: JustHeapPtr) { updateRoot(h) }

    /// Dependent signals: rooted while they can still fire `abort` at a listener.
    func updateRoot(_ h: JustHeapPtr) {
        guard dependent, obj != nil else { return }
        let live = sources.contains { $0.s?.obj != nil }
        if !aborted && live && hasListeners("abort") { root(h) } else { unroot(h) }
    }
}

// MARK: - Seam for EventsShim (AddEventListenerOptions.signal)

nonisolated func justAbortSignalIsAborted(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justImplOf(o, JustAbortSignalImpl.self).aborted
}
nonisolated func justAbortSignalAddAlgorithm(_ o: UnsafeMutablePointer<JustObject>, _ f: @escaping (JustHeapPtr) -> Void) {
    let s = justImplOf(o, JustAbortSignalImpl.self)
    if !s.aborted { s.algorithms.append(f) }
}

// MARK: - Signal abort

/// DOM "signal abort" with `reason` (borrowed; undefined = a new AbortError DOMException).
nonisolated func justSignalAbort(_ h: JustHeapPtr, _ s: JustAbortSignalImpl, _ reason: JustValue) {
    if s.aborted { return }
    s.aborted = true
    let r = reason.isUndefined ? justNewDOMException(h, "AbortError", justAbortDefaultMessage) : justDupped(reason)
    let old = s.reason; s.reason = r; justFree(h, old)
    var toAbort: [JustAbortSignalImpl] = []
    for d in s.dependents {
        guard let ds = d.s, ds.obj != nil, !ds.aborted else { continue }
        ds.aborted = true
        let o = ds.reason; ds.reason = justDupped(r); justFree(h, o)
        toAbort.append(ds)
    }
    // Keep everything alive across the listeners (a listener may drop the last reference).
    let keep = [s] + toAbort
    let vals = keep.map { $0.value() }
    justRunAbortSteps(h, s)
    for ds in toAbort { justRunAbortSteps(h, ds) }
    for ds in toAbort { ds.updateRoot(h) }
    for v in vals { justFree(h, v) }
}

nonisolated private func justRunAbortSteps(_ h: JustHeapPtr, _ s: JustAbortSignalImpl) {
    let algs = s.algorithms
    s.algorithms = []
    for a in algs { a(h) }
    justFireSimpleEvent(h, s, "abort")
}

nonisolated private func justNewAbortSignal(_ h: JustHeapPtr) -> (JustValue, JustAbortSignalImpl) {
    let s = JustAbortSignalImpl()
    return (justImplNewWrapper(h, "AbortSignal", s), s)
}

// MARK: - Generated impl contract: AbortController

nonisolated final class JustAbortControllerImpl: JustWrapperImpl {
    var signal: JustValue = .undefined                // owned AbortSignal wrapper
    override func release(_ h: JustHeapPtr) { let s = signal; signal = .undefined; justFree(h, s) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, signal) }
}

nonisolated func justImpl_AbortController_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    let (sv, _) = justNewAbortSignal(h)
    if sv.isException { return sv }
    let c = JustAbortControllerImpl()
    c.signal = sv
    return justImplNewWrapper(h, "AbortController", c, newTarget: newTarget)
}
nonisolated func justImpl_AbortController_get_signal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustAbortControllerImpl.self).signal)
}
nonisolated func justImpl_AbortController_abort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ reason: JustValue) {
    let sv = justImplOf(o, JustAbortControllerImpl.self).signal
    guard sv.isObj else { return }
    justSignalAbort(h, justImplOf(sv.objPtr, JustAbortSignalImpl.self), reason)
}

// MARK: - Generated impl contract: AbortSignal

@inline(__always) nonisolated private func sig(_ o: UnsafeMutablePointer<JustObject>) -> JustAbortSignalImpl {
    justImplOf(o, JustAbortSignalImpl.self)
}

nonisolated func justImpl_AbortSignal_static_abort(_ h: JustHeapPtr, _ reason: JustValue) -> JustValue {
    let (v, s) = justNewAbortSignal(h)
    if v.isException { return v }
    s.aborted = true
    s.reason = reason.isUndefined ? justNewDOMException(h, "AbortError", justAbortDefaultMessage) : justDupped(reason)
    return v
}

/// The timer handler of AbortSignal.timeout: a bound function whose `this` is the signal.
nonisolated let justAbortTimeoutFire: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let v = JustValue(bits: this)
    guard v.isObj, let s = justImplIfIs(h, v, "AbortSignal", JustAbortSignalImpl.self) else { return JustValue.undefined.bits }
    let e = justNewDOMException(h, "TimeoutError", justAbortTimeoutMessage)
    justSignalAbort(h, s, e)
    justFree(h, e)
    return JustValue.undefined.bits
}

nonisolated func justImpl_AbortSignal_static_timeout(_ h: JustHeapPtr, _ ms: UInt64) -> JustValue {
    let (v, _) = justNewAbortSignal(h)
    if v.isException { return v }
    let fn = justNewBuiltinFunction(h, justAbortTimeoutFire, name: justStaticAtom(h, ""), length: 0)
    let bound = justNewBoundFunction(h, target: fn, boundThis: justDupped(v), boundArgs: nil, 0)
    justTimerInitInternal(h, realm: h.pointee.realm.pointee.index, handler: bound, timeout: Double(ms))
    return v
}

nonisolated func justImpl_AbortSignal_static_any(_ h: JustHeapPtr, _ signals: JustValueList) -> JustValue {
    let (v, r) = justNewAbortSignal(h)
    if v.isException { return v }
    var list: [JustAbortSignalImpl] = []
    for i in 0..<Int(signals.count) {
        let sv = signals.ptr.unsafelyUnwrapped[i]
        guard sv.isObj else { continue }
        list.append(sig(sv.objPtr))
    }
    for s in list where s.aborted {
        r.aborted = true
        r.reason = justDupped(s.reason)
        return v
    }
    r.dependent = true
    func link(_ s: JustAbortSignalImpl) {
        if r.sources.contains(where: { $0.s === s }) { return }
        r.sources.append(JustWeakSignal(s))
        s.dependents.append(JustWeakSignal(r))
    }
    for s in list {
        if !s.dependent { link(s) } else { for src in s.sources { if let ss = src.s, ss.obj != nil { link(ss) } } }
    }
    return v
}

nonisolated func justImpl_AbortSignal_get_aborted(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { sig(o).aborted }
nonisolated func justImpl_AbortSignal_get_reason(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(sig(o).reason) }
nonisolated func justImpl_AbortSignal_get_onabort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, sig(o), "abort")
}
nonisolated func justImpl_AbortSignal_set_onabort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, sig(o), "abort", v)
}
nonisolated func justImpl_AbortSignal_throwIfAborted(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let s = sig(o)
    if s.aborted { _ = justThrowValue(h, justDupped(s.reason)) }
}
