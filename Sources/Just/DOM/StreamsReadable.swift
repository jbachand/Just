// DOM/StreamsReadable.swift — BRG-20: ReadableStream (Streams §4): the stream, ReadableStreamDefaultController,
// ReadableStreamDefaultReader / the generic reader steps, tee (default), ReadableStream.from, async iteration.
// The byte-stream half is StreamsBytes.swift; header of Streams.swift has the model. Spec names are kept in comments.

import Foundation

// MARK: - Records

nonisolated enum JustRSState { case readable, closed, errored }

nonisolated final class JustRSImpl: JustWrapperImpl {
    var state = JustRSState.readable
    var storedError: JustValue = .undefined     // owned
    var disturbed = false
    var reader: JustValue = .undefined          // owned reader wrapper or undefined
    var controller: JustValue = .undefined      // owned controller wrapper
    override func release(_ h: JustHeapPtr) {
        let a = storedError, b = reader, c = controller
        storedError = .undefined; reader = .undefined; controller = .undefined
        justFree(h, a); justFree(h, b); justFree(h, c)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, storedError); justVisitValue(visit, ctx, reader); justVisitValue(visit, ctx, controller)
    }
    var readerImpl: JustRSReaderImpl? { reader.isObj ? justStreamImpl(reader, JustRSReaderImpl.self) : nil }
    var ctrl: JustRSControllerImpl? { controller.isObj ? justStreamImpl(controller, JustRSControllerImpl.self) : nil }
    var isByteStream: Bool { ctrl is JustRBCImpl }
    func setStoredError(_ h: JustHeapPtr, _ e: JustValue) { let o = storedError; storedError = justDupped(e); justFree(h, o) }
}

/// The wrapper of an impl as a borrowed value (undefined once it is gone).
@inline(__always) nonisolated func justStreamSelf(_ i: JustWrapperImpl) -> JustValue {
    if let o = i.obj { return .obj(o) }
    return .undefined
}

/// A read request (Streams §4.3: chunk / close / error steps) or a read-into request (§4.5: the close steps get the
/// view or undefined). Values the steps use are in `keep`. Each step runs once, then the request is released.
nonisolated final class JustReadRequest {
    var keep = JustStreamKeep()
    var onChunk: ((JustHeapPtr, JustValue) -> Void)?
    var onClose: ((JustHeapPtr, JustValue) -> Void)?
    var onError: ((JustHeapPtr, JustValue) -> Void)?
    init(keep: [JustValue], chunk: ((JustHeapPtr, JustValue) -> Void)?, close: ((JustHeapPtr, JustValue) -> Void)?,
         error: ((JustHeapPtr, JustValue) -> Void)?) {
        for v in keep { self.keep.add(v) }
        onChunk = chunk; onClose = close; onError = error
    }
    func release(_ h: JustHeapPtr) { onChunk = nil; onClose = nil; onError = nil; keep.release(h) }
    func chunk(_ h: JustHeapPtr, _ v: JustValue) { let f = onChunk; f?(h, v); release(h) }
    func close(_ h: JustHeapPtr, _ v: JustValue = .undefined) { let f = onClose; f?(h, v); release(h) }
    func error(_ h: JustHeapPtr, _ e: JustValue) { let f = onError; f?(h, e); release(h) }
}

/// The read request of `reader.read()`: settles `promise` with { value, done }.
nonisolated func justReadRequestForPromise(_ h: JustHeapPtr, _ promise: JustValue) -> JustReadRequest {
    JustReadRequest(keep: [promise], chunk: { h, v in
        let r = justIterResult(h, justDupped(v), done: false); justStreamResolve(h, promise, r); justFree(h, r)
    }, close: { h, v in
        let r = justIterResult(h, justDupped(v), done: true); justStreamResolve(h, promise, r); justFree(h, r)
    }, error: { h, e in justStreamReject(h, promise, e) })
}

/// ReadableStreamDefaultReader and ReadableStreamBYOBReader.
nonisolated final class JustRSReaderImpl: JustWrapperImpl {
    var stream: JustValue = .undefined          // owned
    var closedPromise: JustValue = .undefined   // owned
    var byob = false
    var requests: [JustReadRequest] = []        // [[readRequests]] / [[readIntoRequests]]
    override func release(_ h: JustHeapPtr) {
        let a = stream, b = closedPromise
        stream = .undefined; closedPromise = .undefined
        let rs = requests; requests = []
        for r in rs { r.release(h) }
        justFree(h, a); justFree(h, b)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, stream); justVisitValue(visit, ctx, closedPromise)
        for r in requests { r.keep.trace(visit, ctx) }
    }
    var streamImpl: JustRSImpl? { stream.isObj ? justStreamImpl(stream, JustRSImpl.self) : nil }
    func setClosed(_ h: JustHeapPtr, _ p: JustValue /*consumed*/) { let o = closedPromise; closedPromise = p; justFree(h, o) }
}

/// The controller base: ReadableStreamDefaultController or ReadableByteStreamController.
nonisolated class JustRSControllerImpl: JustWrapperImpl {
    var stream: JustValue = .undefined          // owned
    var algo: JustStreamAlgo? = nil
    var started = false, closeRequested = false, pullAgain = false, pulling = false
    var hwm: Double = 1
    override func release(_ h: JustHeapPtr) {
        let s = stream; stream = .undefined
        algo?.release(h); algo = nil
        justFree(h, s)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, stream); algo?.trace(visit, ctx)
    }
    var rs: JustRSImpl? { stream.isObj ? justStreamImpl(stream, JustRSImpl.self) : nil }
    func clearAlgorithms(_ h: JustHeapPtr) { algo?.release(h); algo = nil }
    /// [[CancelSteps]] (owned promise), [[PullSteps]], [[ReleaseSteps]].
    func cancelSteps(_ h: JustHeapPtr, _ reason: JustValue) -> JustValue { justStreamResolved(h, .undefined) }
    func pullSteps(_ h: JustHeapPtr, _ req: JustReadRequest) {}
    func releaseSteps(_ h: JustHeapPtr) {}
}

nonisolated final class JustRSDefaultControllerImpl: JustRSControllerImpl {
    var queue = JustStreamQueue()
    var sizeFn: JustValue = .undefined          // owned; undefined = 1 per chunk
    override func release(_ h: JustHeapPtr) {
        queue.reset(h)
        let s = sizeFn; sizeFn = .undefined; justFree(h, s)
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx); queue.trace(visit, ctx); justVisitValue(visit, ctx, sizeFn)
    }
    override func clearAlgorithms(_ h: JustHeapPtr) {
        super.clearAlgorithms(h)
        let s = sizeFn; sizeFn = .undefined; justFree(h, s)
    }
    override func cancelSteps(_ h: JustHeapPtr, _ reason: JustValue) -> JustValue {
        queue.reset(h)
        let r = algo?.cancel?(h, reason) ?? justStreamResolved(h, .undefined)
        clearAlgorithms(h)
        return r
    }
    override func pullSteps(_ h: JustHeapPtr, _ req: JustReadRequest) {
        guard let s = rs else { return }
        if !queue.isEmpty {
            let chunk = queue.dequeue()
            if closeRequested && queue.isEmpty { clearAlgorithms(h); justRSClose(h, s) }
            else { justRSDCCallPullIfNeeded(h, self) }
            req.chunk(h, chunk)
            justFree(h, chunk)
        } else {
            justRSAddReadRequest(s, req)
            justRSDCCallPullIfNeeded(h, self)
        }
    }
}

// MARK: - Stream abstract operations (§4.9)

@inline(__always) nonisolated func justRSOf(_ v: JustValue) -> JustRSImpl { justStreamImpl(v, JustRSImpl.self) }
@inline(__always) nonisolated func justRSIsLocked(_ s: JustRSImpl) -> Bool { s.reader.isObj }

/// InitializeReadableStream + a new wrapper. Owned (or .exception).
nonisolated func justRSNew(_ h: JustHeapPtr, newTarget: JustValue = .undefined) -> (JustValue, JustRSImpl) {
    let s = JustRSImpl()
    return (justImplNewWrapper(h, "ReadableStream", s, newTarget: newTarget), s)
}

nonisolated func justRSAddReadRequest(_ s: JustRSImpl, _ req: JustReadRequest) {
    s.readerImpl?.requests.append(req)
}
nonisolated func justRSNumReadRequests(_ s: JustRSImpl) -> Int { s.readerImpl?.requests.count ?? 0 }
nonisolated func justRSHasDefaultReader(_ s: JustRSImpl) -> Bool { s.readerImpl.map { !$0.byob } ?? false }
nonisolated func justRSHasBYOBReader(_ s: JustRSImpl) -> Bool { s.readerImpl.map { $0.byob } ?? false }

/// ReadableStreamFulfillReadRequest (chunk borrowed).
nonisolated func justRSFulfillReadRequest(_ h: JustHeapPtr, _ s: JustRSImpl, _ chunk: JustValue, done: Bool) {
    guard let r = s.readerImpl, !r.requests.isEmpty else { return }
    let req = r.requests.removeFirst()
    if done { req.close(h) } else { req.chunk(h, chunk) }
}

/// ReadableStreamClose.
nonisolated func justRSClose(_ h: JustHeapPtr, _ s: JustRSImpl) {
    s.state = .closed
    guard let r = s.readerImpl else { return }
    let keepR = r.value()
    defer { justFree(h, keepR) }
    justStreamResolve(h, r.closedPromise, .undefined)
    if !r.byob {
        let reqs = r.requests; r.requests = []
        for q in reqs { q.close(h) }
    }
}

/// ReadableStreamError (e borrowed).
nonisolated func justRSError(_ h: JustHeapPtr, _ s: JustRSImpl, _ e: JustValue) {
    s.state = .errored
    s.setStoredError(h, e)
    guard let r = s.readerImpl else { return }
    let keepR = r.value()
    defer { justFree(h, keepR) }
    justStreamReject(h, r.closedPromise, e)
    justStreamMarkHandled(r.closedPromise)
    let reqs = r.requests; r.requests = []
    for q in reqs { q.error(h, e) }
}

/// ReadableStreamCancel: an owned promise.
nonisolated func justRSCancel(_ h: JustHeapPtr, _ s: JustRSImpl, _ reason: JustValue) -> JustValue {
    s.disturbed = true
    if s.state == .closed { return justStreamResolved(h, .undefined) }
    if s.state == .errored { return justStreamRejected(h, s.storedError) }
    justRSClose(h, s)
    if let r = s.readerImpl, r.byob {
        let reqs = r.requests; r.requests = []
        for q in reqs { q.close(h, .undefined) }
    }
    guard let c = s.ctrl else { return justStreamResolved(h, .undefined) }
    let sv = s.value()
    let p = c.cancelSteps(h, reason)
    let out = justStreamThen(h, p, keep: [], { _, _ in .undefined })
    justFree(h, p); justFree(h, sv)
    return out
}

// MARK: Readers

/// ReadableStreamReaderGenericInitialize.
nonisolated func justRSReaderInit(_ h: JustHeapPtr, _ r: JustRSReaderImpl, _ s: JustRSImpl) {
    let o = r.stream; r.stream = s.value(); justFree(h, o)
    let ro = s.reader; s.reader = r.value(); justFree(h, ro)
    switch s.state {
    case .readable: r.setClosed(h, justStreamPromise(h))
    case .closed: r.setClosed(h, justStreamResolved(h, .undefined))
    case .errored:
        r.setClosed(h, justStreamRejected(h, s.storedError))
        justStreamMarkHandled(r.closedPromise)
    }
}

/// ReadableStreamReaderGenericRelease.
nonisolated func justRSReaderGenericRelease(_ h: JustHeapPtr, _ r: JustRSReaderImpl) {
    guard let s = r.streamImpl else { return }
    let keepS = s.value(), keepR = r.value()
    defer { justFree(h, keepS); justFree(h, keepR) }
    let e = justStreamTypeError(h, JustStreamText.released)
    if s.state == .readable { justStreamReject(h, r.closedPromise, e) }
    else { r.setClosed(h, justStreamRejected(h, e)) }
    justStreamMarkHandled(r.closedPromise)
    justFree(h, e)
    s.ctrl?.releaseSteps(h)
    let a = s.reader; s.reader = .undefined
    let b = r.stream; r.stream = .undefined
    justFree(h, a); justFree(h, b)
}

/// ReadableStreamDefaultReaderRelease / ReadableStreamBYOBReaderRelease.
nonisolated func justRSReaderRelease(_ h: JustHeapPtr, _ r: JustRSReaderImpl) {
    let keepR = r.value()
    defer { justFree(h, keepR) }
    justRSReaderGenericRelease(h, r)
    let e = justStreamTypeError(h, JustStreamText.released)
    let reqs = r.requests; r.requests = []
    for q in reqs { q.error(h, e) }
    justFree(h, e)
}

/// ReadableStreamDefaultReaderRead.
nonisolated func justRSDefaultReaderRead(_ h: JustHeapPtr, _ r: JustRSReaderImpl, _ req: JustReadRequest) {
    guard let s = r.streamImpl else { req.release(h); return }
    s.disturbed = true
    switch s.state {
    case .closed: req.close(h)
    case .errored: req.error(h, s.storedError)
    case .readable:
        guard let c = s.ctrl else { req.release(h); return }
        c.pullSteps(h, req)
    }
}

/// AcquireReadableStreamDefaultReader: (wrapper, impl) or (.exception, nil).
nonisolated func justRSAcquireDefaultReader(_ h: JustHeapPtr, _ s: JustRSImpl, newTarget: JustValue = .undefined) -> (JustValue, JustRSReaderImpl?) {
    if justRSIsLocked(s) { return (justThrow(h, .typeError, JustStreamText.rsLocked), nil) }
    let r = JustRSReaderImpl()
    let v = justImplNewWrapper(h, "ReadableStreamDefaultReader", r, newTarget: newTarget)
    if v.isException { return (v, nil) }
    justRSReaderInit(h, r, s)
    return (v, r)
}

// MARK: - Default controller (§4.7)

/// ReadableStreamDefaultControllerCanCloseOrEnqueue.
nonisolated func justRSDCCanCloseOrEnqueue(_ c: JustRSControllerImpl) -> Bool {
    !c.closeRequested && c.rs?.state == .readable
}
nonisolated func justRSDCDesiredSize(_ c: JustRSDefaultControllerImpl) -> Double? {
    guard let s = c.rs else { return nil }
    switch s.state {
    case .errored: return nil
    case .closed: return 0
    case .readable: return c.hwm - c.queue.totalSize
    }
}
nonisolated func justRSDCShouldCallPull(_ c: JustRSDefaultControllerImpl) -> Bool {
    guard let s = c.rs, justRSDCCanCloseOrEnqueue(c), c.started else { return false }
    if justRSIsLocked(s) && justRSNumReadRequests(s) > 0 { return true }
    return (justRSDCDesiredSize(c) ?? 0) > 0
}
nonisolated func justRSDCHasBackpressure(_ c: JustRSDefaultControllerImpl) -> Bool { !justRSDCShouldCallPull(c) }

/// ReadableStreamDefaultControllerCallPullIfNeeded.
nonisolated func justRSDCCallPullIfNeeded(_ h: JustHeapPtr, _ c: JustRSDefaultControllerImpl) {
    if !justRSDCShouldCallPull(c) { return }
    if c.pulling { c.pullAgain = true; return }
    c.pulling = true
    let me = justStreamSelf(c)
    let p = c.algo?.pull?(h, me) ?? justStreamResolved(h, .undefined)
    justStreamUpon(h, p, keep: [me], { h, _ in
        c.pulling = false
        if c.pullAgain { c.pullAgain = false; justRSDCCallPullIfNeeded(h, c) }
    }, { h, e in justRSDCError(h, c, e) })
    justFree(h, p)
}

/// ReadableStreamDefaultControllerClose.
nonisolated func justRSDCClose(_ h: JustHeapPtr, _ c: JustRSDefaultControllerImpl) {
    guard justRSDCCanCloseOrEnqueue(c), let s = c.rs else { return }
    c.closeRequested = true
    if c.queue.isEmpty { c.clearAlgorithms(h); justRSClose(h, s) }
}

/// ReadableStreamDefaultControllerEnqueue (chunk borrowed). false = an exception is pending (size threw).
@discardableResult
nonisolated func justRSDCEnqueue(_ h: JustHeapPtr, _ c: JustRSDefaultControllerImpl, _ chunk: JustValue) -> Bool {
    guard justRSDCCanCloseOrEnqueue(c), let s = c.rs else { return true }
    let keep = c.value()
    defer { justFree(h, keep) }
    if justRSIsLocked(s) && justRSNumReadRequests(s) > 0 {
        justRSFulfillReadRequest(h, s, chunk, done: false)
    } else {
        let sizeFn = justDupped(c.sizeFn)
        let size = justStreamRunSize(h, sizeFn, chunk)
        justFree(h, sizeFn)
        guard let sz = size else {
            let e = justStreamTakeError(h)
            justRSDCError(h, c, e)
            _ = justThrowValue(h, e)
            return false
        }
        if !c.queue.enqueue(h, chunk, size: sz) {
            let e = justStreamTakeError(h)
            justRSDCError(h, c, e)
            _ = justThrowValue(h, e)
            return false
        }
    }
    justRSDCCallPullIfNeeded(h, c)
    return true
}

/// ReadableStreamDefaultControllerError (e borrowed).
nonisolated func justRSDCError(_ h: JustHeapPtr, _ c: JustRSDefaultControllerImpl, _ e: JustValue) {
    guard let s = c.rs, s.state == .readable else { return }
    c.queue.reset(h)
    c.clearAlgorithms(h)
    justRSError(h, s, e)
}

/// SetUpReadableStreamDefaultController. `start` runs synchronously (its exception is rethrown: false).
nonisolated func justRSSetUpDefaultController(_ h: JustHeapPtr, _ s: JustRSImpl, _ c: JustRSDefaultControllerImpl, cv: JustValue,
                                              start: (JustHeapPtr, JustValue) -> JustValue, algo: JustStreamAlgo,
                                              hwm: Double, sizeFn: JustValue) -> Bool {
    c.stream = s.value()
    c.hwm = hwm
    c.sizeFn = justDupped(sizeFn)
    c.algo = algo
    let old = s.controller; s.controller = justDupped(cv); justFree(h, old)
    let r = start(h, cv)
    if r.isException { return false }
    let p = justStreamResolved(h, r)
    justFree(h, r)
    justStreamUpon(h, p, keep: [cv], { h, _ in
        c.started = true
        justRSDCCallPullIfNeeded(h, c)
    }, { h, e in justRSDCError(h, c, e) })
    justFree(h, p)
    return true
}

/// The algorithms of a JS underlying source (`src` borrowed; callables owned by the algo).
nonisolated func justRSSourceAlgo(_ h: JustHeapPtr, src: JustValue, pull: JustValue, cancel: JustValue) -> JustStreamAlgo {
    let a = JustStreamAlgo()
    a.keep.add(src); a.keep.add(pull); a.keep.add(cancel)
    a.pull = { h, c in justStreamPromiseCall(h, pull, src, [c]) }
    a.cancel = { h, r in justStreamPromiseCall(h, cancel, src, [r]) }
    return a
}

/// CreateReadableStream with internal algorithms (start does nothing). Owned stream wrapper + impls.
nonisolated func justRSCreate(_ h: JustHeapPtr, algo: JustStreamAlgo, hwm: Double = 1, sizeFn: JustValue = .undefined) -> (JustValue, JustRSImpl, JustRSDefaultControllerImpl)? {
    let (sv, s) = justRSNew(h)
    if sv.isException { algo.release(h); return nil }
    let c = JustRSDefaultControllerImpl()
    let cv = justImplNewWrapper(h, "ReadableStreamDefaultController", c)
    if cv.isException { algo.release(h); justFree(h, sv); return nil }
    _ = justRSSetUpDefaultController(h, s, c, cv: cv, start: { _, _ in .undefined }, algo: algo, hwm: hwm, sizeFn: sizeFn)
    justFree(h, cv)
    return (sv, s, c)
}

// MARK: - Generated impl contract: ReadableStream

/// The UnderlyingSource dictionary, read in member order (autoAllocateChunkSize, cancel, pull, start, type).
nonisolated struct JustRSSourceDict {
    var autoAllocate: UInt64? = nil
    var cancel: JustValue = .undefined, pull: JustValue = .undefined, start: JustValue = .undefined   // owned
    var bytes = false
    mutating func free(_ h: JustHeapPtr) { justFree(h, cancel); justFree(h, pull); justFree(h, start); cancel = .undefined; pull = .undefined; start = .undefined }
}

nonisolated func justRSReadSourceDict(_ h: JustHeapPtr, _ src: JustValue) -> JustRSSourceDict? {
    var d = JustRSSourceDict()
    guard src.isObj else { return d }
    let aa = justGet(h, src.objPtr, justStaticAtom(h, "autoAllocateChunkSize"))
    if aa.isException { return nil }
    if !aa.isUndefined {
        let n = justIDLToUnsignedLongLong(h, aa, .enforce)
        justFree(h, aa)
        guard let n else { return nil }
        d.autoAllocate = n
    }
    guard let cancel = justStreamGetCallback(h, src, "cancel", "UnderlyingSource.cancel") else { return nil }
    d.cancel = cancel
    guard let pull = justStreamGetCallback(h, src, "pull", "UnderlyingSource.pull") else { d.free(h); return nil }
    d.pull = pull
    guard let start = justStreamGetCallback(h, src, "start", "UnderlyingSource.start") else { d.free(h); return nil }
    d.start = start
    let t = justGet(h, src.objPtr, justStaticAtom(h, "type"))
    if t.isException { d.free(h); return nil }
    if !t.isUndefined {
        let ts = justToString(h, t)
        justFree(h, t)
        if ts.isException { d.free(h); return nil }
        let str = justFetchSwift(h, ts)
        justFree(h, ts)
        if str != "bytes" {
            d.free(h)
            _ = justThrow(h, .typeError, "Type error")
            return nil
        }
        d.bytes = true
    }
    return d
}

nonisolated func justImpl_ReadableStream_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ src: JustValue,
                                                     _ strategy: JustIDLDict_QueuingStrategy) -> JustValue {
    let (sv, s) = justRSNew(h, newTarget: newTarget)
    if sv.isException { return sv }
    guard var d = justRSReadSourceDict(h, src) else { justFree(h, sv); return .exception }
    defer { d.free(h) }
    if d.bytes {
        if !strategy.size.isUndefined {
            justFree(h, sv)
            return justThrow(h, .rangeError, "The strategy for a byte stream cannot have a size function")
        }
        guard let hwm = justStreamHWM(h, strategy, 0) else { justFree(h, sv); return .exception }
        if !justRBCSetUpFromSource(h, s, src: src, d, hwm: hwm) { justFree(h, sv); return .exception }
        return sv
    }
    guard let hwm = justStreamHWM(h, strategy, 1) else { justFree(h, sv); return .exception }
    let c = JustRSDefaultControllerImpl()
    let cv = justImplNewWrapper(h, "ReadableStreamDefaultController", c)
    if cv.isException { justFree(h, sv); return cv }
    defer { justFree(h, cv) }
    let start = d.start
    let srcV = src
    let ok = justRSSetUpDefaultController(h, s, c, cv: cv, start: { h, cv in
        start.isUndefined ? .undefined : justStreamCall(h, start, srcV, [cv])
    }, algo: justRSSourceAlgo(h, src: src, pull: d.pull, cancel: d.cancel), hwm: hwm, sizeFn: strategy.size)
    if !ok { justFree(h, sv); return .exception }
    return sv
}

nonisolated func justImpl_ReadableStream_get_locked(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justRSIsLocked(justImplOf(o, JustRSImpl.self))
}
nonisolated func justImpl_ReadableStream_cancel(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ reason: JustValue) -> JustValue {
    let s = justImplOf(o, JustRSImpl.self)
    if justRSIsLocked(s) { return justStreamRejectedOwned(h, justStreamTypeError(h, "Cannot cancel a locked ReadableStream")) }
    return justRSCancel(h, s, reason)
}
nonisolated func justImpl_ReadableStream_getReader(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                   _ opts: JustIDLDict_ReadableStreamGetReaderOptions) -> JustValue {
    let s = justImplOf(o, JustRSImpl.self)
    if opts.mode == nil { return justRSAcquireDefaultReader(h, s).0 }
    return justRSAcquireBYOBReader(h, s).0
}
nonisolated func justImpl_ReadableStream_pipeThrough(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                     _ pair: JustIDLDict_ReadableWritablePair, _ opts: JustIDLDict_StreamPipeOptions) -> JustValue {
    let s = justImplOf(o, JustRSImpl.self)
    guard let rp = pair.readable, let wp = pair.writable else { return .exception }
    if justRSIsLocked(s) { return justThrow(h, .typeError, JustStreamText.pipeThroughLocked) }
    let ws = justImplOf(wp, JustWSImpl.self)
    if justWSIsLocked(ws) { return justThrow(h, .typeError, JustStreamText.pipeLockedDest) }
    let p = justRSPipeTo(h, s, ws, opts)
    justStreamMarkHandled(p)
    justFree(h, p)
    return justDupped(.obj(rp))
}
nonisolated func justImpl_ReadableStream_pipeTo(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                _ dest: UnsafeMutablePointer<JustObject>, _ opts: JustIDLDict_StreamPipeOptions) -> JustValue {
    let s = justImplOf(o, JustRSImpl.self)
    let ws = justImplOf(dest, JustWSImpl.self)
    if justRSIsLocked(s) { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.rsLocked)) }
    if justWSIsLocked(ws) { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.wsLocked)) }
    return justRSPipeTo(h, s, ws, opts)
}
nonisolated func justImpl_ReadableStream_tee(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let s = justImplOf(o, JustRSImpl.self)
    let pair = s.isByteStream ? justRBCTee(h, s) : justRSDefaultTee(h, s, cloneForBranch2: false)
    guard let (a, b) = pair else { return .exception }
    return justFetchNewArray(h, [a, b])
}
nonisolated func justImpl_ReadableStream_static_from(_ h: JustHeapPtr, _ iterable: JustValue) -> JustValue {
    justRSFromIterable(h, iterable)
}
nonisolated func justImpl_ReadableStream_values(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                _ opts: JustIDLDict_ReadableStreamIteratorOptions) -> JustValue {
    justRSNewAsyncIterator(h, justImplOf(o, JustRSImpl.self), preventCancel: opts.preventCancel)
}

// MARK: - Generated impl contract: ReadableStreamDefaultController

@inline(__always) nonisolated private func dc(_ o: UnsafeMutablePointer<JustObject>) -> JustRSDefaultControllerImpl {
    justImplOf(o, JustRSDefaultControllerImpl.self)
}
nonisolated func justImpl_ReadableStreamDefaultController_get_desiredSize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? {
    justRSDCDesiredSize(dc(o))
}
nonisolated func justImpl_ReadableStreamDefaultController_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let c = dc(o)
    if !justRSDCCanCloseOrEnqueue(c) { _ = justThrow(h, .typeError, JustStreamText.cannotClose); return }
    justRSDCClose(h, c)
}
nonisolated func justImpl_ReadableStreamDefaultController_enqueue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ chunk: JustValue) {
    let c = dc(o)
    if !justRSDCCanCloseOrEnqueue(c) { _ = justThrow(h, .typeError, JustStreamText.cannotEnqueue); return }
    justRSDCEnqueue(h, c, chunk)
}
nonisolated func justImpl_ReadableStreamDefaultController_error(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ e: JustValue) {
    justRSDCError(h, dc(o), e)
}

// MARK: - Generated impl contract: ReadableStreamDefaultReader

@inline(__always) nonisolated private func rdr(_ o: UnsafeMutablePointer<JustObject>) -> JustRSReaderImpl {
    justImplOf(o, JustRSReaderImpl.self)
}
nonisolated func justImpl_ReadableStreamDefaultReader_constructor(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                                  _ stream: UnsafeMutablePointer<JustObject>) -> JustValue {
    justRSAcquireDefaultReader(h, justImplOf(stream, JustRSImpl.self), newTarget: newTarget).0
}
nonisolated func justImpl_ReadableStreamDefaultReader_get_closed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(rdr(o).closedPromise)
}
nonisolated func justImpl_ReadableStreamDefaultReader_cancel(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ reason: JustValue) -> JustValue {
    let r = rdr(o)
    guard let s = r.streamImpl else { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.noStream)) }
    return justRSCancel(h, s, reason)
}
nonisolated func justImpl_ReadableStreamDefaultReader_read(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = rdr(o)
    if r.streamImpl == nil { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.noStream)) }
    let p = justStreamPromise(h)
    justRSDefaultReaderRead(h, r, justReadRequestForPromise(h, p))
    return p
}
nonisolated func justImpl_ReadableStreamDefaultReader_releaseLock(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let r = rdr(o)
    if r.streamImpl == nil { return }
    justRSReaderRelease(h, r)
}

// MARK: - Tee (§4.9.1 ReadableStreamDefaultTee)

nonisolated final class JustTeeState: JustWrapperImpl {
    var stream: JustValue = .undefined, reader: JustValue = .undefined
    var branch1: JustValue = .undefined, branch2: JustValue = .undefined
    var reason1: JustValue = .undefined, reason2: JustValue = .undefined
    var cancelPromise: JustValue = .undefined
    var reading = false, readAgain = false, readAgainForBranch1 = false, readAgainForBranch2 = false
    var canceled1 = false, canceled2 = false
    var values: [JustValue] { [stream, reader, branch1, branch2, reason1, reason2, cancelPromise] }
    override func release(_ h: JustHeapPtr) {
        let vs = values
        stream = .undefined; reader = .undefined; branch1 = .undefined; branch2 = .undefined
        reason1 = .undefined; reason2 = .undefined; cancelPromise = .undefined
        for v in vs { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { for v in values { justVisitValue(visit, ctx, v) } }
    func set(_ h: JustHeapPtr, _ k: ReferenceWritableKeyPath<JustTeeState, JustValue>, _ v: JustValue /*borrowed*/) {
        let o = self[keyPath: k]; self[keyPath: k] = justDupped(v); justFree(h, o)
    }
    var ctrl1: JustRSControllerImpl? { branch1.isObj ? justRSOf(branch1).ctrl : nil }
    var ctrl2: JustRSControllerImpl? { branch2.isObj ? justRSOf(branch2).ctrl : nil }
}

/// The cancel algorithm of tee branch 1 / 2 (shared by the default and byte tees).
nonisolated func justTeeCancel(_ h: JustHeapPtr, _ t: JustTeeState, branch: Int, _ reason: JustValue) -> JustValue {
    if branch == 1 { t.canceled1 = true; t.set(h, \.reason1, reason) } else { t.canceled2 = true; t.set(h, \.reason2, reason) }
    if t.canceled1 && t.canceled2 {
        let composite = justFetchNewArray(h, [justDupped(t.reason1), justDupped(t.reason2)])
        let r = justRSCancel(h, justRSOf(t.stream), composite)
        justFree(h, composite)
        justStreamResolve(h, t.cancelPromise, r)
        justFree(h, r)
    }
    return justDupped(t.cancelPromise)
}

/// Queues a microtask running `f` (keep borrowed).
nonisolated func justStreamQueueMicrotask(_ h: JustHeapPtr, keep: [JustValue], _ f: @escaping (JustHeapPtr) -> Void) {
    let p = justStreamResolved(h, .undefined)
    justStreamUpon(h, p, keep: keep, { h, _ in f(h) })
    justFree(h, p)
}

/// ReadableStreamDefaultTee: two owned branch wrappers, or nil with an exception pending.
nonisolated func justRSDefaultTee(_ h: JustHeapPtr, _ s: JustRSImpl, cloneForBranch2: Bool) -> (JustValue, JustValue)? {
    let (rv, r) = justRSAcquireDefaultReader(h, s)
    guard let reader = r else { return nil }
    let t = JustTeeState()
    let tv = justStreamNewCell(h, t)
    defer { justFree(h, tv); justFree(h, rv) }
    t.set(h, \.stream, justStreamSelf(s)); t.set(h, \.reader, rv)
    let cp = justStreamPromise(h); t.set(h, \.cancelPromise, cp); justFree(h, cp)

    func pull(_ h: JustHeapPtr) -> JustValue {
        if t.reading { t.readAgain = true; return justStreamResolved(h, .undefined) }
        t.reading = true
        let req = JustReadRequest(keep: [tv], chunk: { h, chunk in
            let ck = justDupped(chunk)
            justStreamQueueMicrotask(h, keep: [tv, ck], { h in
                t.readAgain = false
                var second = justDupped(ck)
                defer { justFree(h, second) }
                if cloneForBranch2, !t.canceled2 {
                    let cl = justStructuredCloneValue(h, ck)
                    if cl.isException {
                        let e = justStreamTakeError(h)
                        if let c = t.ctrl1 as? JustRSDefaultControllerImpl { justRSDCError(h, c, e) }
                        if let c = t.ctrl2 as? JustRSDefaultControllerImpl { justRSDCError(h, c, e) }
                        let p = justRSCancel(h, justRSOf(t.stream), e)
                        justStreamResolve(h, t.cancelPromise, p)
                        justFree(h, p); justFree(h, e)
                        return
                    }
                    justFree(h, second)
                    second = cl
                }
                if !t.canceled1, let c = t.ctrl1 as? JustRSDefaultControllerImpl {
                    if !justRSDCEnqueue(h, c, ck) { justFree(h, justStreamTakeError(h)) }
                }
                if !t.canceled2, let c = t.ctrl2 as? JustRSDefaultControllerImpl {
                    if !justRSDCEnqueue(h, c, second) { justFree(h, justStreamTakeError(h)) }
                }
                t.reading = false
                if t.readAgain { justFree(h, pull(h)) }
            })
            justFree(h, ck)
        }, close: { h, _ in
            t.reading = false
            if !t.canceled1, let c = t.ctrl1 as? JustRSDefaultControllerImpl { justRSDCClose(h, c) }
            if !t.canceled2, let c = t.ctrl2 as? JustRSDefaultControllerImpl { justRSDCClose(h, c) }
            if !t.canceled1 || !t.canceled2 { justStreamResolve(h, t.cancelPromise, .undefined) }
        }, error: { _, _ in t.reading = false })
        justRSDefaultReaderRead(h, reader, req)
        return justStreamResolved(h, .undefined)
    }
    func makeBranch(_ n: Int) -> JustValue? {
        let a = JustStreamAlgo()
        a.keep.add(tv)
        a.pull = { h, _ in pull(h) }
        a.cancel = { h, r in justTeeCancel(h, t, branch: n, r) }
        guard let (bv, _, _) = justRSCreate(h, algo: a) else { return nil }
        return bv
    }
    guard let b1 = makeBranch(1) else { return nil }
    guard let b2 = makeBranch(2) else { justFree(h, b1); return nil }
    t.set(h, \.branch1, b1); t.set(h, \.branch2, b2)
    justStreamUpon(h, reader.closedPromise, keep: [tv], nil, { h, e in
        if let c = t.ctrl1 as? JustRSDefaultControllerImpl { justRSDCError(h, c, e) }
        if let c = t.ctrl2 as? JustRSDefaultControllerImpl { justRSDCError(h, c, e) }
        if !t.canceled1 || !t.canceled2 { justStreamResolve(h, t.cancelPromise, .undefined) }
    })
    return (b1, b2)
}

// MARK: - ReadableStream.from (§4.9 ReadableStreamFromIterable)

nonisolated func justRSFromIterable(_ h: JustHeapPtr, _ iterable: JustValue) -> JustValue {
    guard let (it, next) = justGetAsyncIterator(h, iterable) else { return .exception }
    let a = JustStreamAlgo()
    a.keep.add(it); a.keep.add(next)
    justFree(h, it); justFree(h, next)
    a.pull = { h, cv in
        let c = justStreamImpl(cv, JustRSDefaultControllerImpl.self)
        let r = justStreamCall(h, next, it, [])
        if r.isException { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
        let p = justStreamResolved(h, r)
        justFree(h, r)
        let out = justStreamThen(h, p, keep: [cv], { h, res in
            guard res.isObj else { return justThrow(h, .typeError, JustStreamText.iterNotObject) }
            let d = justGet(h, res.objPtr, JA.done)
            if d.isException { return d }
            let done = justToBoolean(d)
            justFree(h, d)
            if done { justRSDCClose(h, c); return .undefined }
            let v = justGet(h, res.objPtr, JA.value)
            if v.isException { return v }
            let ok = justRSDCEnqueue(h, c, v)
            justFree(h, v)
            return ok ? .undefined : .exception
        })
        justFree(h, p)
        return out
    }
    a.cancel = { h, reason in
        let m = justGetMethod(h, it, JA.return_)
        if m.isException { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
        if m.isUndefined { return justStreamResolved(h, .undefined) }
        let r = justStreamCall(h, m, it, [reason])
        justFree(h, m)
        if r.isException { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
        let p = justStreamResolved(h, r)
        justFree(h, r)
        let out = justStreamThen(h, p, keep: [], { h, res in
            res.isObj ? .undefined : justThrow(h, .typeError, "The iterator's return() result is not an object")
        })
        justFree(h, p)
        return out
    }
    guard let (sv, _, _) = justRSCreate(h, algo: a, hwm: 0) else { return .exception }
    return sv
}

// MARK: - Async iteration (§4.2.5)

nonisolated final class JustRSIteratorImpl: JustWrapperImpl {
    var reader: JustValue = .undefined          // owned
    var ongoing: JustValue = .undefined         // owned promise or undefined
    var preventCancel = false
    var finished = false
    override func release(_ h: JustHeapPtr) {
        let a = reader, b = ongoing; reader = .undefined; ongoing = .undefined
        justFree(h, a); justFree(h, b)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, reader); justVisitValue(visit, ctx, ongoing)
    }
    func setOngoing(_ h: JustHeapPtr, _ p: JustValue /*borrowed*/) { let o = ongoing; ongoing = justDupped(p); justFree(h, o) }
}

nonisolated func justRSAsyncIteratorProto(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
    let st = justStreamsState(h)
    if st.iterProto.isObj { return st.iterProto.objPtr }
    let p = justNewObject(h, proto: justAsyncIteratorProtoObject(h))
    let next = justNewNative(h, justRSIteratorNative, name: JA.next, length: 0, magic: 0)
    _ = justDefineValue(h, p, JA.next, next, flags: JP.cwe)
    let ret = justNewNative(h, justRSIteratorNative, name: JA.return_, length: 1, magic: 1)
    _ = justDefineValue(h, p, JA.return_, ret, flags: JP.cwe)
    _ = justDefineValue(h, p, JA.symToStringTag, justNewString(h, "ReadableStream AsyncIterator"), flags: JP.configurable)
    st.iterProto = .obj(p)
    return p
}

nonisolated func justRSNewAsyncIterator(_ h: JustHeapPtr, _ s: JustRSImpl, preventCancel: Bool) -> JustValue {
    let (rv, r) = justRSAcquireDefaultReader(h, s)
    guard r != nil else { return rv }
    let it = JustRSIteratorImpl()
    it.reader = rv
    it.preventCancel = preventCancel
    return justStreamNewCell(h, it, proto: justRSAsyncIteratorProto(h))
}

/// next() / return(value) of %ReadableStreamAsyncIteratorPrototype% (magic 0 / 1).
nonisolated let justRSIteratorNative: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let isReturn = justMagic(callee) == 1
    guard let it = justStreamCellIfIs(h, JustValue(bits: this), JustRSIteratorImpl.self) else {
        return justStreamRejectedOwned(h, justStreamTypeError(h, "Can only call ReadableStream AsyncIterator.\(isReturn ? "return" : "next") on instances of ReadableStream AsyncIterator")).bits
    }
    let me = JustValue(bits: this)
    if !isReturn {
        let steps: (JustHeapPtr) -> JustValue = { h in justRSIterNextSteps(h, it, me) }
        let p: JustValue
        if justIsPromise(it.ongoing) {
            p = justStreamThen(h, it.ongoing, keep: [me], { h, _ in steps(h) }, { h, _ in steps(h) })
        } else { p = steps(h) }
        it.setOngoing(h, p)
        return p.bits
    }
    let value = justDupped(justArg(argv, argc, 0))
    let steps: (JustHeapPtr) -> JustValue = { h in
        if it.finished { return justIterResult(h, justDupped(value), done: true) }
        it.finished = true
        guard it.reader.isObj else { return .undefined }
        let r = justStreamImpl(it.reader, JustRSReaderImpl.self)
        if !it.preventCancel, let s = r.streamImpl {
            let res = justRSCancel(h, s, value)
            justRSReaderRelease(h, r)
            return res
        }
        justRSReaderRelease(h, r)
        return .undefined
    }
    let inner: JustValue
    if justIsPromise(it.ongoing) {
        inner = justStreamThen(h, it.ongoing, keep: [me, value], { h, _ in steps(h) }, { h, _ in steps(h) })
    } else {
        let v = steps(h)
        inner = justStreamResolved(h, v)
        justFree(h, v)
    }
    let out = justStreamThen(h, inner, keep: [value], { h, _ in justIterResult(h, justDupped(value), done: true) })
    justFree(h, inner)
    justFree(h, value)
    return out.bits
}

/// The next steps: one read through the iterator's reader. Owned promise of an iterator result.
nonisolated func justRSIterNextSteps(_ h: JustHeapPtr, _ it: JustRSIteratorImpl, _ me: JustValue) -> JustValue {
    if it.finished || !it.reader.isObj { return justStreamResolvedOwned(h, justIterResult(h, .undefined, done: true)) }
    let r = justStreamImpl(it.reader, JustRSReaderImpl.self)
    let p = justStreamPromise(h)
    let req = JustReadRequest(keep: [me, p], chunk: { h, v in
        let res = justIterResult(h, justDupped(v), done: false); justStreamResolve(h, p, res); justFree(h, res)
    }, close: { h, _ in
        it.finished = true
        justRSReaderRelease(h, r)
        let res = justIterResult(h, .undefined, done: true); justStreamResolve(h, p, res); justFree(h, res)
    }, error: { h, e in
        it.finished = true
        justRSReaderRelease(h, r)
        justStreamReject(h, p, e)
    })
    justRSDefaultReaderRead(h, r, req)
    return p
}

/// A promise resolved with an owned value (consumed).
nonisolated func justStreamResolvedOwned(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let p = justStreamResolved(h, v)
    justFree(h, v)
    return p
}
