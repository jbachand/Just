// DOM/StreamsWritable.swift — BRG-20: WritableStream (Streams §5): the stream, WritableStreamDefaultWriter and
// WritableStreamDefaultController. Header of Streams.swift has the model. Spec names are kept in comments.

import Foundation

nonisolated enum JustWSState { case writable, closed, erroring, errored }

nonisolated final class JustWSImpl: JustWrapperImpl {
    var state = JustWSState.writable
    var storedError: JustValue = .undefined         // owned
    var writer: JustValue = .undefined              // owned writer wrapper
    var controller: JustValue = .undefined          // owned controller wrapper
    var inFlightWriteRequest: JustValue = .undefined // owned promise
    var closeRequest: JustValue = .undefined        // owned promise
    var inFlightCloseRequest: JustValue = .undefined // owned promise
    var writeRequests: [JustValue] = []             // owned promises
    var backpressure = false
    // [[pendingAbortRequest]]
    var pendingAbort: JustValue = .undefined        // owned promise (undefined = none)
    var pendingAbortReason: JustValue = .undefined  // owned
    var pendingAbortWasAlreadyErroring = false

    var values: [JustValue] {
        [storedError, writer, controller, inFlightWriteRequest, closeRequest, inFlightCloseRequest, pendingAbort, pendingAbortReason] + writeRequests
    }
    override func release(_ h: JustHeapPtr) {
        let vs = values
        storedError = .undefined; writer = .undefined; controller = .undefined; inFlightWriteRequest = .undefined
        closeRequest = .undefined; inFlightCloseRequest = .undefined; pendingAbort = .undefined; pendingAbortReason = .undefined
        writeRequests = []
        for v in vs { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { for v in values { justVisitValue(visit, ctx, v) } }
    func set(_ h: JustHeapPtr, _ k: ReferenceWritableKeyPath<JustWSImpl, JustValue>, _ v: JustValue /*consumed*/) {
        let o = self[keyPath: k]; self[keyPath: k] = v; justFree(h, o)
    }
    var writerImpl: JustWSWriterImpl? { writer.isObj ? justStreamImpl(writer, JustWSWriterImpl.self) : nil }
    var ctrl: JustWSControllerImpl? { controller.isObj ? justStreamImpl(controller, JustWSControllerImpl.self) : nil }
}

nonisolated final class JustWSWriterImpl: JustWrapperImpl {
    var stream: JustValue = .undefined              // owned
    var readyPromise: JustValue = .undefined        // owned
    var closedPromise: JustValue = .undefined       // owned
    override func release(_ h: JustHeapPtr) {
        let a = stream, b = readyPromise, c = closedPromise
        stream = .undefined; readyPromise = .undefined; closedPromise = .undefined
        justFree(h, a); justFree(h, b); justFree(h, c)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, stream); justVisitValue(visit, ctx, readyPromise); justVisitValue(visit, ctx, closedPromise)
    }
    var streamImpl: JustWSImpl? { stream.isObj ? justStreamImpl(stream, JustWSImpl.self) : nil }
    func setReady(_ h: JustHeapPtr, _ p: JustValue /*consumed*/) { let o = readyPromise; readyPromise = p; justFree(h, o) }
    func setClosed(_ h: JustHeapPtr, _ p: JustValue /*consumed*/) { let o = closedPromise; closedPromise = p; justFree(h, o) }
}

/// The close sentinel in the controller's queue.
nonisolated let justWSCloseSentinel = JustValue.uninitialized

nonisolated final class JustWSControllerImpl: JustWrapperImpl {
    var stream: JustValue = .undefined              // owned
    var queue = JustStreamQueue()
    var algo: JustStreamAlgo? = nil
    var sizeFn: JustValue = .undefined              // owned
    var hwm: Double = 1
    var started = false
    var signalController: JustValue = .undefined    // owned AbortSignal wrapper ([[abortController]].signal)
    override func release(_ h: JustHeapPtr) {
        queue.reset(h)
        algo?.release(h); algo = nil
        let a = stream, b = sizeFn, c = signalController
        stream = .undefined; sizeFn = .undefined; signalController = .undefined
        justFree(h, a); justFree(h, b); justFree(h, c)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, stream); queue.trace(visit, ctx); algo?.trace(visit, ctx)
        justVisitValue(visit, ctx, sizeFn); justVisitValue(visit, ctx, signalController)
    }
    var ws: JustWSImpl? { stream.isObj ? justStreamImpl(stream, JustWSImpl.self) : nil }
    func clearAlgorithms(_ h: JustHeapPtr) {
        algo?.release(h); algo = nil
        let s = sizeFn; sizeFn = .undefined; justFree(h, s)
    }
}

// MARK: - Stream abstract operations (§5.5)

@inline(__always) nonisolated func justWSIsLocked(_ s: JustWSImpl) -> Bool { s.writer.isObj }

nonisolated func justWSCloseQueuedOrInFlight(_ s: JustWSImpl) -> Bool {
    s.closeRequest.isObj || s.inFlightCloseRequest.isObj
}
nonisolated func justWSHasOperationMarkedInFlight(_ s: JustWSImpl) -> Bool {
    s.inFlightWriteRequest.isObj || s.inFlightCloseRequest.isObj
}

/// WritableStreamAbort: owned promise.
nonisolated func justWSAbort(_ h: JustHeapPtr, _ s: JustWSImpl, _ reasonIn: JustValue) -> JustValue {
    if s.state == .closed || s.state == .errored { return justStreamResolved(h, .undefined) }
    let keep = s.value()
    defer { justFree(h, keep) }
    if let c = s.ctrl, c.signalController.isObj {
        let sig = justStreamImpl(c.signalController, JustAbortSignalImpl.self)
        let sv = justDupped(c.signalController)
        justSignalAbort(h, sig, reasonIn)
        justFree(h, sv)
    }
    let state = s.state
    if state == .closed || state == .errored { return justStreamResolved(h, .undefined) }
    if s.pendingAbort.isObj { return justDupped(s.pendingAbort) }
    var wasAlreadyErroring = false
    var reason = reasonIn
    if state == .erroring { wasAlreadyErroring = true; reason = .undefined }
    let p = justStreamPromise(h)
    s.set(h, \.pendingAbort, justDupped(p))
    s.set(h, \.pendingAbortReason, justDupped(reason))
    s.pendingAbortWasAlreadyErroring = wasAlreadyErroring
    if !wasAlreadyErroring { justWSStartErroring(h, s, reason) }
    return p
}

/// WritableStreamClose: owned promise.
nonisolated func justWSClose(_ h: JustHeapPtr, _ s: JustWSImpl) -> JustValue {
    if s.state == .closed || s.state == .errored {
        return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.streamClosed))
    }
    let p = justStreamPromise(h)
    s.set(h, \.closeRequest, justDupped(p))
    if let w = s.writerImpl, s.backpressure, s.state == .writable { justStreamResolve(h, w.readyPromise, .undefined) }
    if let c = s.ctrl { justWSDCClose(h, c) }
    return p
}

/// WritableStreamAddWriteRequest: owned promise.
nonisolated func justWSAddWriteRequest(_ h: JustHeapPtr, _ s: JustWSImpl) -> JustValue {
    let p = justStreamPromise(h)
    s.writeRequests.append(justDupped(p))
    return p
}

nonisolated func justWSDealWithRejection(_ h: JustHeapPtr, _ s: JustWSImpl, _ e: JustValue) {
    if s.state == .writable { justWSStartErroring(h, s, e); return }
    justWSFinishErroring(h, s)
}

nonisolated func justWSStartErroring(_ h: JustHeapPtr, _ s: JustWSImpl, _ reason: JustValue) {
    guard let c = s.ctrl else { return }
    s.state = .erroring
    s.set(h, \.storedError, justDupped(reason))
    if let w = s.writerImpl { justWSWriterEnsureReadyRejected(h, w, reason) }
    if !justWSHasOperationMarkedInFlight(s) && c.started { justWSFinishErroring(h, s) }
}

nonisolated func justWSFinishErroring(_ h: JustHeapPtr, _ s: JustWSImpl) {
    let keep = s.value()
    defer { justFree(h, keep) }
    s.state = .errored
    if let c = s.ctrl { c.queue.reset(h) }   // [[ErrorSteps]]
    let err = justDupped(s.storedError)
    defer { justFree(h, err) }
    let reqs = s.writeRequests; s.writeRequests = []
    for p in reqs { justStreamReject(h, p, err); justFree(h, p) }
    if !s.pendingAbort.isObj { justWSRejectCloseAndClosedIfNeeded(h, s); return }
    let abortP = s.pendingAbort, reason = s.pendingAbortReason
    let was = s.pendingAbortWasAlreadyErroring
    s.pendingAbort = .undefined; s.pendingAbortReason = .undefined
    defer { justFree(h, abortP); justFree(h, reason) }
    if was {
        justStreamReject(h, abortP, err)
        justWSRejectCloseAndClosedIfNeeded(h, s)
        return
    }
    guard let c = s.ctrl else { return }
    let p = c.algo?.abort?(h, reason) ?? justStreamResolved(h, .undefined)
    c.clearAlgorithms(h)
    let sv = s.value()
    justStreamUpon(h, p, keep: [sv, abortP], { h, _ in
        justStreamResolve(h, abortP, .undefined)
        justWSRejectCloseAndClosedIfNeeded(h, s)
    }, { h, e in
        justStreamReject(h, abortP, e)
        justWSRejectCloseAndClosedIfNeeded(h, s)
    })
    justFree(h, sv); justFree(h, p)
}

nonisolated func justWSFinishInFlightWrite(_ h: JustHeapPtr, _ s: JustWSImpl) {
    justStreamResolve(h, s.inFlightWriteRequest, .undefined)
    s.set(h, \.inFlightWriteRequest, .undefined)
}
nonisolated func justWSFinishInFlightWriteWithError(_ h: JustHeapPtr, _ s: JustWSImpl, _ e: JustValue) {
    justStreamReject(h, s.inFlightWriteRequest, e)
    s.set(h, \.inFlightWriteRequest, .undefined)
    justWSDealWithRejection(h, s, e)
}
nonisolated func justWSFinishInFlightClose(_ h: JustHeapPtr, _ s: JustWSImpl) {
    justStreamResolve(h, s.inFlightCloseRequest, .undefined)
    s.set(h, \.inFlightCloseRequest, .undefined)
    if s.state == .erroring {
        s.set(h, \.storedError, .undefined)
        if s.pendingAbort.isObj {
            justStreamResolve(h, s.pendingAbort, .undefined)
            s.set(h, \.pendingAbort, .undefined); s.set(h, \.pendingAbortReason, .undefined)
        }
    }
    s.state = .closed
    if let w = s.writerImpl { justStreamResolve(h, w.closedPromise, .undefined) }
}
nonisolated func justWSFinishInFlightCloseWithError(_ h: JustHeapPtr, _ s: JustWSImpl, _ e: JustValue) {
    justStreamReject(h, s.inFlightCloseRequest, e)
    s.set(h, \.inFlightCloseRequest, .undefined)
    if s.pendingAbort.isObj {
        justStreamReject(h, s.pendingAbort, e)
        s.set(h, \.pendingAbort, .undefined); s.set(h, \.pendingAbortReason, .undefined)
    }
    justWSDealWithRejection(h, s, e)
}
nonisolated func justWSMarkCloseRequestInFlight(_ h: JustHeapPtr, _ s: JustWSImpl) {
    let p = s.closeRequest; s.closeRequest = .undefined
    s.set(h, \.inFlightCloseRequest, p)
}
nonisolated func justWSMarkFirstWriteRequestInFlight(_ h: JustHeapPtr, _ s: JustWSImpl) {
    let p = s.writeRequests.removeFirst()
    s.set(h, \.inFlightWriteRequest, p)
}
nonisolated func justWSRejectCloseAndClosedIfNeeded(_ h: JustHeapPtr, _ s: JustWSImpl) {
    if s.closeRequest.isObj {
        justStreamReject(h, s.closeRequest, s.storedError)
        s.set(h, \.closeRequest, .undefined)
    }
    if let w = s.writerImpl {
        justStreamReject(h, w.closedPromise, s.storedError)
        justStreamMarkHandled(w.closedPromise)
    }
}
nonisolated func justWSUpdateBackpressure(_ h: JustHeapPtr, _ s: JustWSImpl, _ bp: Bool) {
    if let w = s.writerImpl, bp != s.backpressure {
        if bp { w.setReady(h, justStreamPromise(h)) }
        else { justStreamResolve(h, w.readyPromise, .undefined) }
    }
    s.backpressure = bp
}

// MARK: - Writer abstract operations

nonisolated func justWSWriterEnsureReadyRejected(_ h: JustHeapPtr, _ w: JustWSWriterImpl, _ e: JustValue) {
    if justStreamIsPending(w.readyPromise) { justStreamReject(h, w.readyPromise, e) }
    else { w.setReady(h, justStreamRejected(h, e)) }
    justStreamMarkHandled(w.readyPromise)
}
nonisolated func justWSWriterEnsureClosedRejected(_ h: JustHeapPtr, _ w: JustWSWriterImpl, _ e: JustValue) {
    if justStreamIsPending(w.closedPromise) { justStreamReject(h, w.closedPromise, e) }
    else { w.setClosed(h, justStreamRejected(h, e)) }
    justStreamMarkHandled(w.closedPromise)
}
nonisolated func justWSWriterDesiredSize(_ w: JustWSWriterImpl) -> Double? {
    guard let s = w.streamImpl else { return nil }
    switch s.state {
    case .errored, .erroring: return nil
    case .closed: return 0
    case .writable: return s.ctrl.map { $0.hwm - $0.queue.totalSize } ?? 0
    }
}

/// SetUpWritableStreamDefaultWriter / AcquireWritableStreamDefaultWriter: (wrapper, impl) or (.exception, nil).
nonisolated func justWSAcquireWriter(_ h: JustHeapPtr, _ s: JustWSImpl, newTarget: JustValue = .undefined) -> (JustValue, JustWSWriterImpl?) {
    if justWSIsLocked(s) { return (justThrow(h, .typeError, JustStreamText.wsLocked), nil) }
    let w = JustWSWriterImpl()
    let v = justImplNewWrapper(h, "WritableStreamDefaultWriter", w, newTarget: newTarget)
    if v.isException { return (v, nil) }
    w.stream = s.value()
    s.set(h, \.writer, w.value())
    switch s.state {
    case .writable:
        w.setReady(h, (!justWSCloseQueuedOrInFlight(s) && s.backpressure) ? justStreamPromise(h) : justStreamResolved(h, .undefined))
        w.setClosed(h, justStreamPromise(h))
    case .erroring:
        w.setReady(h, justStreamRejected(h, s.storedError)); justStreamMarkHandled(w.readyPromise)
        w.setClosed(h, justStreamPromise(h))
    case .closed:
        w.setReady(h, justStreamResolved(h, .undefined))
        w.setClosed(h, justStreamResolved(h, .undefined))
    case .errored:
        w.setReady(h, justStreamRejected(h, s.storedError)); justStreamMarkHandled(w.readyPromise)
        w.setClosed(h, justStreamRejected(h, s.storedError)); justStreamMarkHandled(w.closedPromise)
    }
    return (v, w)
}

/// WritableStreamDefaultWriterRelease.
nonisolated func justWSWriterRelease(_ h: JustHeapPtr, _ w: JustWSWriterImpl) {
    guard let s = w.streamImpl else { return }
    let keepS = s.value(), keepW = w.value()
    defer { justFree(h, keepS); justFree(h, keepW) }
    let e = justStreamTypeError(h, JustStreamText.writerReleased)
    justWSWriterEnsureReadyRejected(h, w, e)
    justWSWriterEnsureClosedRejected(h, w, e)
    justFree(h, e)
    s.set(h, \.writer, .undefined)
    let o = w.stream; w.stream = .undefined; justFree(h, o)
}

/// WritableStreamDefaultWriterWrite: owned promise (chunk borrowed).
nonisolated func justWSWriterWrite(_ h: JustHeapPtr, _ w: JustWSWriterImpl, _ chunk: JustValue) -> JustValue {
    guard let s = w.streamImpl, let c = s.ctrl else {
        return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.writerNoStream))
    }
    let keep = s.value()
    defer { justFree(h, keep) }
    let size = justWSDCGetChunkSize(h, c, chunk)
    guard w.streamImpl === s else { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.writerNoStream)) }
    if s.state == .errored { return justStreamRejected(h, s.storedError) }
    if justWSCloseQueuedOrInFlight(s) || s.state == .closed {
        return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.closing))
    }
    if s.state == .erroring { return justStreamRejected(h, s.storedError) }
    let p = justWSAddWriteRequest(h, s)
    justWSDCWrite(h, c, chunk, size)
    return p
}

/// WritableStreamDefaultWriterCloseWithErrorPropagation: owned promise.
nonisolated func justWSWriterCloseWithErrorPropagation(_ h: JustHeapPtr, _ w: JustWSWriterImpl) -> JustValue {
    guard let s = w.streamImpl else { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.writerNoStream)) }
    if justWSCloseQueuedOrInFlight(s) || s.state == .closed { return justStreamResolved(h, .undefined) }
    if s.state == .errored { return justStreamRejected(h, s.storedError) }
    return justWSClose(h, s)
}

// MARK: - Controller (§5.6)

nonisolated func justWSDCGetChunkSize(_ h: JustHeapPtr, _ c: JustWSControllerImpl, _ chunk: JustValue) -> Double {
    if c.sizeFn.isUndefined { return 1 }
    let f = justDupped(c.sizeFn)
    let r = justStreamRunSize(h, f, chunk)
    justFree(h, f)
    if let r { return r }
    let e = justStreamTakeError(h)
    justWSDCErrorIfNeeded(h, c, e)
    justFree(h, e)
    return 1
}
nonisolated func justWSDCDesiredSize(_ c: JustWSControllerImpl) -> Double { c.hwm - c.queue.totalSize }
nonisolated func justWSDCGetBackpressure(_ c: JustWSControllerImpl) -> Bool { justWSDCDesiredSize(c) <= 0 }

nonisolated func justWSDCWrite(_ h: JustHeapPtr, _ c: JustWSControllerImpl, _ chunk: JustValue, _ size: Double) {
    guard let s = c.ws else { return }
    if !c.queue.enqueue(h, chunk, size: size) {
        let e = justStreamTakeError(h)
        justWSDCErrorIfNeeded(h, c, e)
        justFree(h, e)
        return
    }
    if !justWSCloseQueuedOrInFlight(s) && s.state == .writable {
        justWSUpdateBackpressure(h, s, justWSDCGetBackpressure(c))
    }
    justWSDCAdvanceQueueIfNeeded(h, c)
}

nonisolated func justWSDCClose(_ h: JustHeapPtr, _ c: JustWSControllerImpl) {
    _ = c.queue.enqueue(h, justWSCloseSentinel, size: 0)
    justWSDCAdvanceQueueIfNeeded(h, c)
}

nonisolated func justWSDCErrorIfNeeded(_ h: JustHeapPtr, _ c: JustWSControllerImpl, _ e: JustValue) {
    if c.ws?.state == .writable { justWSDCError(h, c, e) }
}
nonisolated func justWSDCError(_ h: JustHeapPtr, _ c: JustWSControllerImpl, _ e: JustValue) {
    guard let s = c.ws else { return }
    c.clearAlgorithms(h)
    justWSStartErroring(h, s, e)
}

nonisolated func justWSDCAdvanceQueueIfNeeded(_ h: JustHeapPtr, _ c: JustWSControllerImpl) {
    guard let s = c.ws, c.started, !s.inFlightWriteRequest.isObj else { return }
    if s.state == .erroring { justWSFinishErroring(h, s); return }
    if s.state != .writable && s.state != .erroring { return }
    if c.queue.isEmpty { return }
    let v = justDupped(c.queue.peek)
    if v.isUninitialized { justWSDCProcessClose(h, c) } else { justWSDCProcessWrite(h, c, v) }
    justFree(h, v)
}

nonisolated func justWSDCProcessClose(_ h: JustHeapPtr, _ c: JustWSControllerImpl) {
    guard let s = c.ws else { return }
    justWSMarkCloseRequestInFlight(h, s)
    justFree(h, c.queue.dequeue())
    let p = c.algo?.close?(h) ?? justStreamResolved(h, .undefined)
    c.clearAlgorithms(h)
    let sv = s.value()
    justStreamUpon(h, p, keep: [sv], { h, _ in justWSFinishInFlightClose(h, s) },
                   { h, e in justWSFinishInFlightCloseWithError(h, s, e) })
    justFree(h, sv); justFree(h, p)
}

nonisolated func justWSDCProcessWrite(_ h: JustHeapPtr, _ c: JustWSControllerImpl, _ chunk: JustValue) {
    guard let s = c.ws else { return }
    justWSMarkFirstWriteRequestInFlight(h, s)
    let me = justStreamSelf(c)
    let p = c.algo?.write?(h, chunk, me) ?? justStreamResolved(h, .undefined)
    justStreamUpon(h, p, keep: [me], { h, _ in
        guard let s = c.ws else { return }
        justWSFinishInFlightWrite(h, s)
        justFree(h, c.queue.dequeue())
        if !justWSCloseQueuedOrInFlight(s) && s.state == .writable {
            justWSUpdateBackpressure(h, s, justWSDCGetBackpressure(c))
        }
        justWSDCAdvanceQueueIfNeeded(h, c)
    }, { h, e in
        guard let s = c.ws else { return }
        if s.state == .writable { c.clearAlgorithms(h) }
        justWSFinishInFlightWriteWithError(h, s, e)
    })
    justFree(h, p)
}

/// SetUpWritableStreamDefaultController. false = start threw.
nonisolated func justWSSetUpController(_ h: JustHeapPtr, _ s: JustWSImpl, start: (JustHeapPtr, JustValue) -> JustValue,
                                       algo: JustStreamAlgo, hwm: Double, sizeFn: JustValue) -> Bool {
    let c = JustWSControllerImpl()
    let cv = justImplNewWrapper(h, "WritableStreamDefaultController", c)
    if cv.isException { algo.release(h); return false }
    defer { justFree(h, cv) }
    c.stream = s.value()
    s.set(h, \.controller, justDupped(cv))
    c.algo = algo
    c.sizeFn = justDupped(sizeFn)
    c.hwm = hwm
    let sig = JustAbortSignalImpl()
    let sigV = justImplNewWrapper(h, "AbortSignal", sig)
    if sigV.isException { justFree(h, justStreamTakeError(h)) } else { c.signalController = sigV }
    justWSUpdateBackpressure(h, s, justWSDCGetBackpressure(c))
    let r = start(h, cv)
    if r.isException { return false }
    let p = justStreamResolved(h, r)
    justFree(h, r)
    justStreamUpon(h, p, keep: [cv], { h, _ in
        c.started = true
        justWSDCAdvanceQueueIfNeeded(h, c)
    }, { h, e in
        c.started = true
        if let s = c.ws { justWSDealWithRejection(h, s, e) }
    })
    justFree(h, p)
    return true
}

/// CreateWritableStream with internal algorithms. Owned wrapper + impl.
nonisolated func justWSCreate(_ h: JustHeapPtr, algo: JustStreamAlgo, hwm: Double = 1, sizeFn: JustValue = .undefined) -> (JustValue, JustWSImpl)? {
    let s = JustWSImpl()
    let sv = justImplNewWrapper(h, "WritableStream", s)
    if sv.isException { algo.release(h); return nil }
    if !justWSSetUpController(h, s, start: { _, _ in .undefined }, algo: algo, hwm: hwm, sizeFn: sizeFn) { justFree(h, sv); return nil }
    return (sv, s)
}

// MARK: - Generated impl contract: WritableStream

nonisolated func justImpl_WritableStream_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ sink: JustValue,
                                                     _ strategy: JustIDLDict_QueuingStrategy) -> JustValue {
    let s = JustWSImpl()
    let sv = justImplNewWrapper(h, "WritableStream", s, newTarget: newTarget)
    if sv.isException { return sv }
    // UnderlyingSink members in order: abort, close, start, type, write.
    var abort = JustValue.undefined, close = JustValue.undefined, start = JustValue.undefined, write = JustValue.undefined
    func fail() -> JustValue { justFree(h, abort); justFree(h, close); justFree(h, start); justFree(h, write); justFree(h, sv); return .exception }
    if sink.isObj {
        guard let a = justStreamGetCallback(h, sink, "abort", "UnderlyingSink.abort") else { return fail() }
        abort = a
        guard let c = justStreamGetCallback(h, sink, "close", "UnderlyingSink.close") else { return fail() }
        close = c
        guard let st = justStreamGetCallback(h, sink, "start", "UnderlyingSink.start") else { return fail() }
        start = st
        let t = justGet(h, sink.objPtr, justStaticAtom(h, "type"))
        if t.isException { return fail() }
        let hasType = !t.isUndefined
        justFree(h, t)
        guard let w = justStreamGetCallback(h, sink, "write", "UnderlyingSink.write") else { return fail() }
        write = w
        if hasType { _ = justThrow(h, .rangeError, JustStreamText.sinkType); return fail() }
    }
    defer { justFree(h, abort); justFree(h, close); justFree(h, start); justFree(h, write) }
    guard let hwm = justStreamHWM(h, strategy, 1) else { justFree(h, sv); return .exception }
    let a = JustStreamAlgo()
    a.keep.add(sink); a.keep.add(abort); a.keep.add(close); a.keep.add(write)
    let sinkV = sink, abortF = abort, closeF = close, writeF = write
    a.write = { h, chunk, c in justStreamPromiseCall(h, writeF, sinkV, [chunk, c]) }
    a.close = { h in justStreamPromiseCall(h, closeF, sinkV, []) }
    a.abort = { h, r in justStreamPromiseCall(h, abortF, sinkV, [r]) }
    let startF = start
    let ok = justWSSetUpController(h, s, start: { h, cv in
        startF.isUndefined ? .undefined : justStreamCall(h, startF, sinkV, [cv])
    }, algo: a, hwm: hwm, sizeFn: strategy.size)
    if !ok { justFree(h, sv); return .exception }
    return sv
}

nonisolated func justImpl_WritableStream_get_locked(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justWSIsLocked(justImplOf(o, JustWSImpl.self))
}
nonisolated func justImpl_WritableStream_abort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ reason: JustValue) -> JustValue {
    let s = justImplOf(o, JustWSImpl.self)
    if justWSIsLocked(s) { return justStreamRejectedOwned(h, justStreamTypeError(h, "Cannot abort a locked WritableStream")) }
    return justWSAbort(h, s, reason)
}
nonisolated func justImpl_WritableStream_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let s = justImplOf(o, JustWSImpl.self)
    if justWSIsLocked(s) { return justStreamRejectedOwned(h, justStreamTypeError(h, "Cannot close a locked WritableStream")) }
    if justWSCloseQueuedOrInFlight(s) { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.closing)) }
    return justWSClose(h, s)
}
nonisolated func justImpl_WritableStream_getWriter(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justWSAcquireWriter(h, justImplOf(o, JustWSImpl.self)).0
}

// MARK: - Generated impl contract: WritableStreamDefaultWriter

@inline(__always) nonisolated private func wr(_ o: UnsafeMutablePointer<JustObject>) -> JustWSWriterImpl { justImplOf(o, JustWSWriterImpl.self) }

nonisolated func justImpl_WritableStreamDefaultWriter_constructor(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                                  _ stream: UnsafeMutablePointer<JustObject>) -> JustValue {
    justWSAcquireWriter(h, justImplOf(stream, JustWSImpl.self), newTarget: newTarget).0
}
nonisolated func justImpl_WritableStreamDefaultWriter_get_closed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(wr(o).closedPromise)
}
nonisolated func justImpl_WritableStreamDefaultWriter_get_ready(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(wr(o).readyPromise)
}
nonisolated func justImpl_WritableStreamDefaultWriter_get_desiredSize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? {
    let w = wr(o)
    if w.streamImpl == nil { _ = justThrow(h, .typeError, JustStreamText.writerReleased); return nil }
    return justWSWriterDesiredSize(w)
}
nonisolated func justImpl_WritableStreamDefaultWriter_abort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ reason: JustValue) -> JustValue {
    guard let s = wr(o).streamImpl else { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.writerNoStream)) }
    return justWSAbort(h, s, reason)
}
nonisolated func justImpl_WritableStreamDefaultWriter_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let s = wr(o).streamImpl else { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.writerNoStream)) }
    if justWSCloseQueuedOrInFlight(s) { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.closing)) }
    return justWSClose(h, s)
}
nonisolated func justImpl_WritableStreamDefaultWriter_write(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ chunk: JustValue) -> JustValue {
    let w = wr(o)
    if w.streamImpl == nil { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.writerNoStream)) }
    return justWSWriterWrite(h, w, chunk)
}
nonisolated func justImpl_WritableStreamDefaultWriter_releaseLock(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    justWSWriterRelease(h, wr(o))
}

// MARK: - Generated impl contract: WritableStreamDefaultController

nonisolated func justImpl_WritableStreamDefaultController_get_signal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustWSControllerImpl.self).signalController)
}
nonisolated func justImpl_WritableStreamDefaultController_error(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ e: JustValue) {
    let c = justImplOf(o, JustWSControllerImpl.self)
    guard c.ws?.state == .writable else { return }
    justWSDCError(h, c, e)
}
