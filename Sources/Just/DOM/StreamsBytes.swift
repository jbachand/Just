// DOM/StreamsBytes.swift — BRG-20: readable byte streams (Streams §4.7.3 ReadableByteStreamController, §4.6
// ReadableStreamBYOBReader, §4.8 ReadableStreamBYOBRequest, §4.9.1 ReadableByteStreamTee). Header of Streams.swift
// has the model. Buffers handed to the stream are transferred (the source's ArrayBuffer is detached), as the spec says.

import Foundation

// MARK: - Records

nonisolated enum JustPullIntoReader { case `default`, byob, none }

/// A pull-into descriptor. `buffer` (ArrayBuffer) is owned and traced through the controller.
nonisolated final class JustPullInto {
    var buffer: JustValue
    var bufferByteLength: Int
    var byteOffset: Int
    var byteLength: Int
    var bytesFilled = 0
    var minimumFill: Int
    var elementSize: Int
    var kind: Int?                  // typed-array kind of the view constructor; nil = DataView
    var readerType: JustPullIntoReader
    init(buffer: JustValue, bufferByteLength: Int, byteOffset: Int, byteLength: Int, minimumFill: Int, elementSize: Int,
         kind: Int?, readerType: JustPullIntoReader) {
        self.buffer = buffer; self.bufferByteLength = bufferByteLength; self.byteOffset = byteOffset
        self.byteLength = byteLength; self.minimumFill = minimumFill; self.elementSize = elementSize; self.kind = kind
        self.readerType = readerType
    }
    func setBuffer(_ h: JustHeapPtr, _ b: JustValue /*consumed*/) { let o = buffer; buffer = b; justFree(h, o) }
}

nonisolated final class JustRBCImpl: JustRSControllerImpl {
    var queue: [(buffer: JustValue, byteOffset: Int, byteLength: Int)] = []   // buffers owned
    var queueTotalSize = 0
    var pendingPullIntos: [JustPullInto] = []
    var byobRequest: JustValue = .null                                     // owned
    var autoAllocateChunkSize: Int? = nil

    override func release(_ h: JustHeapPtr) {
        resetQueue(h)
        let p = pendingPullIntos; pendingPullIntos = []
        for d in p { let b = d.buffer; d.buffer = .undefined; justFree(h, b) }
        let r = byobRequest; byobRequest = .null; justFree(h, r)
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        for e in queue { justVisitValue(visit, ctx, e.buffer) }
        for d in pendingPullIntos { justVisitValue(visit, ctx, d.buffer) }
        justVisitValue(visit, ctx, byobRequest)
    }
    func resetQueue(_ h: JustHeapPtr) {
        let q = queue; queue = []; queueTotalSize = 0
        for e in q { justFree(h, e.buffer) }
    }
    func shiftPendingPullInto(_ h: JustHeapPtr) -> JustPullInto { pendingPullIntos.removeFirst() }
    /// Frees a descriptor that left every list.
    func drop(_ h: JustHeapPtr, _ d: JustPullInto) { let b = d.buffer; d.buffer = .undefined; justFree(h, b) }

    override func cancelSteps(_ h: JustHeapPtr, _ reason: JustValue) -> JustValue {
        justRBCClearPendingPullIntos(h, self)
        resetQueue(h)
        let r = algo?.cancel?(h, reason) ?? justStreamResolved(h, .undefined)
        clearAlgorithms(h)
        return r
    }
    override func pullSteps(_ h: JustHeapPtr, _ req: JustReadRequest) {
        guard let s = rs else { req.release(h); return }
        if queueTotalSize > 0 { justRBCFillReadRequestFromQueue(h, self, req); return }
        if let size = autoAllocateChunkSize {
            let b = justNewArrayBuffer(h, byteLength: size)
            if b.isException { let e = justStreamTakeError(h); req.error(h, e); justFree(h, e); return }
            pendingPullIntos.append(JustPullInto(buffer: b, bufferByteLength: size, byteOffset: 0, byteLength: size,
                                                 minimumFill: 1, elementSize: 1, kind: JustTAKind.uint8, readerType: .default))
        }
        justRSAddReadRequest(s, req)
        justRBCCallPullIfNeeded(h, self)
    }
    override func releaseSteps(_ h: JustHeapPtr) {
        guard let first = pendingPullIntos.first else { return }
        first.readerType = .none
        let rest = pendingPullIntos.dropFirst()
        pendingPullIntos = [first]
        for d in rest { drop(h, d) }
    }
}

nonisolated final class JustBYOBRequestImpl: JustWrapperImpl {
    var controller: JustValue = .undefined      // owned
    var view: JustValue = .null                 // owned
    override func release(_ h: JustHeapPtr) {
        let a = controller, b = view; controller = .undefined; view = .null
        justFree(h, a); justFree(h, b)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, controller); justVisitValue(visit, ctx, view)
    }
}

// MARK: - Controller abstract operations (§4.9.4)

nonisolated func justRBCDesiredSize(_ c: JustRBCImpl) -> Double? {
    guard let s = c.rs else { return nil }
    switch s.state {
    case .errored: return nil
    case .closed: return 0
    case .readable: return c.hwm - Double(c.queueTotalSize)
    }
}

nonisolated func justRBCShouldCallPull(_ c: JustRBCImpl) -> Bool {
    guard let s = c.rs, s.state == .readable, !c.closeRequested, c.started else { return false }
    if justRSHasDefaultReader(s) && justRSNumReadRequests(s) > 0 { return true }
    if justRSHasBYOBReader(s) && justRSNumReadRequests(s) > 0 { return true }
    return (justRBCDesiredSize(c) ?? 0) > 0
}

nonisolated func justRBCCallPullIfNeeded(_ h: JustHeapPtr, _ c: JustRBCImpl) {
    if !justRBCShouldCallPull(c) { return }
    if c.pulling { c.pullAgain = true; return }
    c.pulling = true
    let me = justStreamSelf(c)
    let p = c.algo?.pull?(h, me) ?? justStreamResolved(h, .undefined)
    justStreamUpon(h, p, keep: [me], { h, _ in
        c.pulling = false
        if c.pullAgain { c.pullAgain = false; justRBCCallPullIfNeeded(h, c) }
    }, { h, e in justRBCError(h, c, e) })
    justFree(h, p)
}

nonisolated func justRBCInvalidateBYOBRequest(_ h: JustHeapPtr, _ c: JustRBCImpl) {
    guard c.byobRequest.isObj else { return }
    let r = justStreamImpl(c.byobRequest, JustBYOBRequestImpl.self)
    let a = r.controller, b = r.view
    r.controller = .undefined; r.view = .null
    let old = c.byobRequest; c.byobRequest = .null
    justFree(h, a); justFree(h, b); justFree(h, old)
}

nonisolated func justRBCClearPendingPullIntos(_ h: JustHeapPtr, _ c: JustRBCImpl) {
    justRBCInvalidateBYOBRequest(h, c)
    let p = c.pendingPullIntos; c.pendingPullIntos = []
    for d in p { c.drop(h, d) }
}

nonisolated func justRBCError(_ h: JustHeapPtr, _ c: JustRBCImpl, _ e: JustValue) {
    guard let s = c.rs, s.state == .readable else { return }
    let keep = c.value()
    defer { justFree(h, keep) }
    justRBCClearPendingPullIntos(h, c)
    c.resetQueue(h)
    c.clearAlgorithms(h)
    justRSError(h, s, e)
}

nonisolated func justRBCHandleQueueDrain(_ h: JustHeapPtr, _ c: JustRBCImpl) {
    if c.queueTotalSize == 0 && c.closeRequested {
        c.clearAlgorithms(h)
        if let s = c.rs { justRSClose(h, s) }
    } else {
        justRBCCallPullIfNeeded(h, c)
    }
}

/// ReadableByteStreamControllerClose. false = threw.
@discardableResult
nonisolated func justRBCClose(_ h: JustHeapPtr, _ c: JustRBCImpl) -> Bool {
    guard let s = c.rs, !c.closeRequested, s.state == .readable else { return true }
    if c.queueTotalSize > 0 { c.closeRequested = true; return true }
    if let first = c.pendingPullIntos.first, first.bytesFilled % first.elementSize != 0 {
        let e = justStreamTypeError(h, "Insufficient bytes to fill elements in the given buffer")
        justRBCError(h, c, e)
        _ = justThrowValue(h, e)
        return false
    }
    c.clearAlgorithms(h)
    justRSClose(h, s)
    return true
}

/// A view of `kind` over the descriptor's (transferred) buffer holding the filled bytes. Owned or .exception.
nonisolated func justRBCConvertPullInto(_ h: JustHeapPtr, _ d: JustPullInto) -> JustValue {
    let nb = justStreamTransfer(h, d.buffer.objPtr)
    if nb.isException { return nb }
    let v = justStreamNewView(h, kind: d.kind, buffer: nb.objPtr, byteOffset: d.byteOffset, length: d.bytesFilled / d.elementSize)
    justFree(h, nb)
    return v
}

nonisolated func justRBCCommitPullInto(_ h: JustHeapPtr, _ s: JustRSImpl, _ d: JustPullInto) {
    let done = s.state == .closed
    let view = justRBCConvertPullInto(h, d)
    if view.isException { justFree(h, justStreamTakeError(h)); return }
    if d.readerType == .default { justRSFulfillReadRequest(h, s, view, done: done) }
    else { justRSFulfillReadIntoRequest(h, s, view, done: done) }
    justFree(h, view)
}

nonisolated func justRSFulfillReadIntoRequest(_ h: JustHeapPtr, _ s: JustRSImpl, _ chunk: JustValue, done: Bool) {
    guard let r = s.readerImpl, !r.requests.isEmpty else { return }
    let req = r.requests.removeFirst()
    if done { req.close(h, chunk) } else { req.chunk(h, chunk) }
}

nonisolated func justRBCEnqueueChunk(_ c: JustRBCImpl, _ buffer: JustValue /*consumed*/, _ off: Int, _ len: Int) {
    c.queue.append((buffer, off, len))
    c.queueTotalSize += len
}

nonisolated func justRBCEnqueueClonedChunk(_ h: JustHeapPtr, _ c: JustRBCImpl, _ buffer: JustValue, _ off: Int, _ len: Int) {
    let clone = justStreamCopyBuffer(h, buffer.objPtr, off, len)
    if clone.isException { let e = justStreamTakeError(h); justRBCError(h, c, e); justFree(h, e); return }
    justRBCEnqueueChunk(c, clone, 0, len)
}

nonisolated func justRBCEnqueueDetachedPullInto(_ h: JustHeapPtr, _ c: JustRBCImpl, _ d: JustPullInto) {
    if d.bytesFilled > 0 { justRBCEnqueueClonedChunk(h, c, d.buffer, d.byteOffset, d.bytesFilled) }
    let x = c.shiftPendingPullInto(h)
    c.drop(h, x)
}

nonisolated func justRBCFillHeadPullInto(_ c: JustRBCImpl, _ size: Int, _ d: JustPullInto) {
    d.bytesFilled += size
}

nonisolated func justRBCFillPullIntoFromQueue(_ h: JustHeapPtr, _ c: JustRBCImpl, _ d: JustPullInto) -> Bool {
    let maxBytesToCopy = min(c.queueTotalSize, d.byteLength - d.bytesFilled)
    let maxBytesFilled = d.bytesFilled + maxBytesToCopy
    var remaining = maxBytesToCopy
    var ready = false
    let maxAligned = maxBytesFilled - maxBytesFilled % d.elementSize
    if maxAligned >= d.minimumFill { remaining = maxAligned - d.bytesFilled; ready = true }
    while remaining > 0 && !c.queue.isEmpty {
        let head = c.queue[0]
        let n = min(remaining, head.byteLength)
        let destStart = d.byteOffset + d.bytesFilled
        if let src = justBufferBytes(head.buffer.objPtr), let dst = justBufferBytes(d.buffer.objPtr), n > 0 {
            dst.baseAddress!.advanced(by: destStart).copyMemory(from: src.baseAddress!.advanced(by: head.byteOffset), byteCount: n)
        }
        if head.byteLength == n {
            c.queue.removeFirst()
            justFree(h, head.buffer)
        } else {
            c.queue[0].byteOffset += n
            c.queue[0].byteLength -= n
        }
        c.queueTotalSize -= n
        justRBCFillHeadPullInto(c, n, d)
        remaining -= n
    }
    return ready
}

nonisolated func justRBCFillReadRequestFromQueue(_ h: JustHeapPtr, _ c: JustRBCImpl, _ req: JustReadRequest) {
    let e = c.queue.removeFirst()
    c.queueTotalSize -= e.byteLength
    justRBCHandleQueueDrain(h, c)
    let view = justNewTypedArrayView(h, kind: JustTAKind.uint8, buffer: e.buffer.objPtr, byteOffset: e.byteOffset,
                                     length: e.byteLength, lengthTracking: false)
    justFree(h, e.buffer)
    req.chunk(h, view)
    justFree(h, view)
}

nonisolated func justRBCProcessPullIntosUsingQueue(_ h: JustHeapPtr, _ c: JustRBCImpl) -> [JustPullInto] {
    var filled: [JustPullInto] = []
    while let d = c.pendingPullIntos.first {
        if c.queueTotalSize == 0 { break }
        if justRBCFillPullIntoFromQueue(h, c, d) { _ = c.shiftPendingPullInto(h); filled.append(d) }
        else { break }
    }
    return filled
}

nonisolated func justRBCProcessReadRequestsUsingQueue(_ h: JustHeapPtr, _ c: JustRBCImpl) {
    guard let s = c.rs, let r = s.readerImpl else { return }
    while !r.requests.isEmpty {
        if c.queueTotalSize == 0 { return }
        let req = r.requests.removeFirst()
        justRBCFillReadRequestFromQueue(h, c, req)
    }
}

/// Commits then frees descriptors that left the pending list.
nonisolated func justRBCCommitAll(_ h: JustHeapPtr, _ c: JustRBCImpl, _ s: JustRSImpl, _ ds: [JustPullInto]) {
    for d in ds { justRBCCommitPullInto(h, s, d); c.drop(h, d) }
}

/// ReadableByteStreamControllerEnqueue (chunk borrowed view). false = threw.
@discardableResult
nonisolated func justRBCEnqueue(_ h: JustHeapPtr, _ c: JustRBCImpl, _ chunk: JustValue) -> Bool {
    guard let s = c.rs, !c.closeRequested, s.state == .readable else { return true }
    let keep = c.value()
    defer { justFree(h, keep) }
    let (buf, off, len) = justStreamViewParts(chunk)
    if justBufferIsDetached(buf) { _ = justThrow(h, .typeError, JustStreamText.detachedView); return false }
    let transferred = justStreamTransfer(h, buf)
    if transferred.isException { return false }
    if let first = c.pendingPullIntos.first {
        if justBufferIsDetached(first.buffer.objPtr) {
            justFree(h, transferred)
            _ = justThrow(h, .typeError, JustStreamText.detachedView); return false
        }
        justRBCInvalidateBYOBRequest(h, c)
        let nb = justStreamTransfer(h, first.buffer.objPtr)
        if nb.isException { justFree(h, transferred); return false }
        first.setBuffer(h, nb)
        if first.readerType == .none { justRBCEnqueueDetachedPullInto(h, c, first) }
    }
    if justRSHasDefaultReader(s) {
        justRBCProcessReadRequestsUsingQueue(h, c)
        if justRSNumReadRequests(s) == 0 {
            justRBCEnqueueChunk(c, transferred, off, len)
        } else {
            if !c.pendingPullIntos.isEmpty { c.drop(h, c.shiftPendingPullInto(h)) }
            let view = justNewTypedArrayView(h, kind: JustTAKind.uint8, buffer: transferred.objPtr, byteOffset: off,
                                             length: len, lengthTracking: false)
            justFree(h, transferred)
            justRSFulfillReadRequest(h, s, view, done: false)
            justFree(h, view)
        }
    } else if justRSHasBYOBReader(s) {
        justRBCEnqueueChunk(c, transferred, off, len)
        justRBCCommitAll(h, c, s, justRBCProcessPullIntosUsingQueue(h, c))
    } else {
        justRBCEnqueueChunk(c, transferred, off, len)
    }
    justRBCCallPullIfNeeded(h, c)
    return true
}

/// ReadableByteStreamControllerGetBYOBRequest: owned value (null or the request).
nonisolated func justRBCGetBYOBRequest(_ h: JustHeapPtr, _ c: JustRBCImpl) -> JustValue {
    if c.byobRequest.isNull, let first = c.pendingPullIntos.first {
        let view = justNewTypedArrayView(h, kind: JustTAKind.uint8, buffer: first.buffer.objPtr,
                                         byteOffset: first.byteOffset + first.bytesFilled,
                                         length: first.byteLength - first.bytesFilled, lengthTracking: false)
        if view.isException { return view }
        let r = JustBYOBRequestImpl()
        r.controller = c.value()
        r.view = view
        let rv = justImplNewWrapper(h, "ReadableStreamBYOBRequest", r)
        if rv.isException { return rv }
        c.byobRequest = rv
    }
    return justDupped(c.byobRequest)
}

/// ReadableByteStreamControllerPullInto (view borrowed).
nonisolated func justRBCPullInto(_ h: JustHeapPtr, _ c: JustRBCImpl, _ view: JustValue, min: Int, _ req: JustReadRequest) {
    guard let s = c.rs else { req.release(h); return }
    let (es, kind) = justStreamViewKind(view)
    let (buf, off, len) = justStreamViewParts(view)
    let nb = justStreamTransfer(h, buf)
    if nb.isException { let e = justStreamTakeError(h); req.error(h, e); justFree(h, e); return }
    let d = JustPullInto(buffer: nb, bufferByteLength: justBufferByteLength(nb.objPtr), byteOffset: off, byteLength: len,
                         minimumFill: min * es, elementSize: es, kind: kind, readerType: .byob)
    if !c.pendingPullIntos.isEmpty {
        c.pendingPullIntos.append(d)
        justRSAddReadRequest(s, req)
        return
    }
    if s.state == .closed {
        let empty = justStreamNewView(h, kind: kind, buffer: d.buffer.objPtr, byteOffset: d.byteOffset, length: 0)
        c.drop(h, d)
        req.close(h, empty)
        justFree(h, empty)
        return
    }
    if c.queueTotalSize > 0 {
        if justRBCFillPullIntoFromQueue(h, c, d) {
            let filled = justRBCConvertPullInto(h, d)
            c.drop(h, d)
            justRBCHandleQueueDrain(h, c)
            if filled.isException { let e = justStreamTakeError(h); req.error(h, e); justFree(h, e); return }
            req.chunk(h, filled)
            justFree(h, filled)
            return
        }
        if c.closeRequested {
            let e = justStreamTypeError(h, "Insufficient bytes to fill elements in the given buffer")
            justRBCError(h, c, e)
            c.drop(h, d)
            req.error(h, e)
            justFree(h, e)
            return
        }
    }
    c.pendingPullIntos.append(d)
    justRSAddReadRequest(s, req)
    justRBCCallPullIfNeeded(h, c)
}

nonisolated func justRBCRespondInClosedState(_ h: JustHeapPtr, _ c: JustRBCImpl, _ first: JustPullInto) {
    if first.readerType == .none { c.drop(h, c.shiftPendingPullInto(h)) }
    guard let s = c.rs else { return }
    if justRSHasBYOBReader(s) {
        var filled: [JustPullInto] = []
        while filled.count < justRSNumReadRequests(s) && !c.pendingPullIntos.isEmpty { filled.append(c.shiftPendingPullInto(h)) }
        justRBCCommitAll(h, c, s, filled)
    }
}

nonisolated func justRBCRespondInReadableState(_ h: JustHeapPtr, _ c: JustRBCImpl, _ n: Int, _ d: JustPullInto) {
    guard let s = c.rs else { return }
    justRBCFillHeadPullInto(c, n, d)
    if d.readerType == .none {
        justRBCEnqueueDetachedPullInto(h, c, d)
        justRBCCommitAll(h, c, s, justRBCProcessPullIntosUsingQueue(h, c))
        return
    }
    if d.bytesFilled < d.minimumFill { return }
    _ = c.shiftPendingPullInto(h)
    let rem = d.bytesFilled % d.elementSize
    if rem > 0 {
        let end = d.byteOffset + d.bytesFilled
        justRBCEnqueueClonedChunk(h, c, d.buffer, end - rem, rem)
    }
    d.bytesFilled -= rem
    let filled = justRBCProcessPullIntosUsingQueue(h, c)
    justRBCCommitPullInto(h, s, d)
    c.drop(h, d)
    justRBCCommitAll(h, c, s, filled)
}

nonisolated func justRBCRespondInternal(_ h: JustHeapPtr, _ c: JustRBCImpl, _ n: Int) {
    guard let first = c.pendingPullIntos.first, let s = c.rs else { return }
    let keep = c.value()
    defer { justFree(h, keep) }
    justRBCInvalidateBYOBRequest(h, c)
    if s.state == .closed { justRBCRespondInClosedState(h, c, first) }
    else { justRBCRespondInReadableState(h, c, n, first) }
    justRBCCallPullIfNeeded(h, c)
}

/// ReadableByteStreamControllerRespond. false = threw.
@discardableResult
nonisolated func justRBCRespond(_ h: JustHeapPtr, _ c: JustRBCImpl, _ n: UInt64) -> Bool {
    guard let first = c.pendingPullIntos.first, let s = c.rs else { return true }
    if s.state == .closed {
        if n != 0 { _ = justThrow(h, .typeError, "bytesWritten must be 0 when calling respond() on a closed stream"); return false }
    } else {
        if n == 0 { _ = justThrow(h, .typeError, "bytesWritten must be greater than 0 when calling respond() on a readable stream"); return false }
        if UInt64(first.bytesFilled) + n > UInt64(first.byteLength) { _ = justThrow(h, .rangeError, "bytesWritten out of range"); return false }
    }
    let nb = justStreamTransfer(h, first.buffer.objPtr)
    if nb.isException { return false }
    first.setBuffer(h, nb)
    justRBCRespondInternal(h, c, Int(n))
    return true
}

/// ReadableByteStreamControllerRespondWithNewView (view borrowed). false = threw.
@discardableResult
nonisolated func justRBCRespondWithNewView(_ h: JustHeapPtr, _ c: JustRBCImpl, _ view: JustValue) -> Bool {
    guard let first = c.pendingPullIntos.first, let s = c.rs else { return true }
    let (buf, off, len) = justStreamViewParts(view)
    if s.state == .closed {
        if len != 0 { _ = justThrow(h, .typeError, "The view's length must be 0 when calling respondWithNewView() on a closed stream"); return false }
    } else if len == 0 {
        _ = justThrow(h, .typeError, "The view's length must be greater than 0 when calling respondWithNewView() on a readable stream"); return false
    }
    if first.byteOffset + first.bytesFilled != off { _ = justThrow(h, .rangeError, "The region specified by view does not match byobRequest"); return false }
    if first.bufferByteLength != justBufferByteLength(buf) { _ = justThrow(h, .rangeError, "The buffer of view has different capacity than byobRequest"); return false }
    if first.bytesFilled + len > first.byteLength { _ = justThrow(h, .rangeError, "The region specified by view is larger than byobRequest"); return false }
    let nb = justStreamTransfer(h, buf)
    if nb.isException { return false }
    first.setBuffer(h, nb)
    justRBCRespondInternal(h, c, len)
    return true
}

// MARK: - Set up

nonisolated func justRBCSetUp(_ h: JustHeapPtr, _ s: JustRSImpl, start: (JustHeapPtr, JustValue) -> JustValue, algo: JustStreamAlgo,
                              hwm: Double, autoAllocate: Int?) -> Bool {
    let c = JustRBCImpl()
    let cv = justImplNewWrapper(h, "ReadableByteStreamController", c)
    if cv.isException { algo.release(h); return false }
    defer { justFree(h, cv) }
    c.stream = s.value()
    c.hwm = hwm
    c.algo = algo
    c.autoAllocateChunkSize = autoAllocate
    let old = s.controller; s.controller = justDupped(cv); justFree(h, old)
    let r = start(h, cv)
    if r.isException { return false }
    let p = justStreamResolved(h, r)
    justFree(h, r)
    justStreamUpon(h, p, keep: [cv], { h, _ in
        c.started = true
        justRBCCallPullIfNeeded(h, c)
    }, { h, e in justRBCError(h, c, e) })
    justFree(h, p)
    return true
}

nonisolated func justRBCSetUpFromSource(_ h: JustHeapPtr, _ s: JustRSImpl, src: JustValue, _ d: JustRSSourceDict, hwm: Double) -> Bool {
    if d.autoAllocate == 0 { _ = justThrow(h, .typeError, JustStreamText.autoAllocate); return false }
    var auto: Int? = nil
    if let a = d.autoAllocate {
        guard let n = Int(exactly: a), n <= justBufferMaxBytes else { _ = justThrow(h, .rangeError, "Out of memory"); return false }
        auto = n
    }
    let start = d.start
    return justRBCSetUp(h, s, start: { h, cv in start.isUndefined ? .undefined : justStreamCall(h, start, src, [cv]) },
                        algo: justRSSourceAlgo(h, src: src, pull: d.pull, cancel: d.cancel), hwm: hwm, autoAllocate: auto)
}

/// CreateReadableByteStream (internal algorithms, hwm 0). Owned wrapper.
nonisolated func justRBCCreate(_ h: JustHeapPtr, algo: JustStreamAlgo) -> (JustValue, JustRSImpl)? {
    let (sv, s) = justRSNew(h)
    if sv.isException { algo.release(h); return nil }
    if !justRBCSetUp(h, s, start: { _, _ in .undefined }, algo: algo, hwm: 0, autoAllocate: nil) { justFree(h, sv); return nil }
    return (sv, s)
}

// MARK: - BYOB reader

nonisolated func justRSAcquireBYOBReader(_ h: JustHeapPtr, _ s: JustRSImpl, newTarget: JustValue = .undefined) -> (JustValue, JustRSReaderImpl?) {
    if justRSIsLocked(s) { return (justThrow(h, .typeError, JustStreamText.rsLocked), nil) }
    if !s.isByteStream { return (justThrow(h, .typeError, JustStreamText.byobNotBytes), nil) }
    let r = JustRSReaderImpl()
    r.byob = true
    let v = justImplNewWrapper(h, "ReadableStreamBYOBReader", r, newTarget: newTarget)
    if v.isException { return (v, nil) }
    justRSReaderInit(h, r, s)
    return (v, r)
}

/// ReadableStreamBYOBReaderRead.
nonisolated func justRSBYOBReaderRead(_ h: JustHeapPtr, _ r: JustRSReaderImpl, _ view: JustValue, min: Int, _ req: JustReadRequest) {
    guard let s = r.streamImpl else { req.release(h); return }
    s.disturbed = true
    if s.state == .errored { req.error(h, s.storedError); return }
    guard let c = s.ctrl as? JustRBCImpl else { req.release(h); return }
    justRBCPullInto(h, c, view, min: min, req)
}

@inline(__always) nonisolated private func br(_ o: UnsafeMutablePointer<JustObject>) -> JustRSReaderImpl {
    justImplOf(o, JustRSReaderImpl.self)
}
nonisolated func justImpl_ReadableStreamBYOBReader_constructor(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                               _ stream: UnsafeMutablePointer<JustObject>) -> JustValue {
    justRSAcquireBYOBReader(h, justImplOf(stream, JustRSImpl.self), newTarget: newTarget).0
}
nonisolated func justImpl_ReadableStreamBYOBReader_get_closed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(br(o).closedPromise)
}
nonisolated func justImpl_ReadableStreamBYOBReader_cancel(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ reason: JustValue) -> JustValue {
    guard let s = br(o).streamImpl else { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.noStream)) }
    return justRSCancel(h, s, reason)
}
nonisolated func justImpl_ReadableStreamBYOBReader_read(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ view: JustValue,
                                                        _ opts: JustIDLDict_ReadableStreamBYOBReaderReadOptions) -> JustValue {
    let r = br(o)
    let (buf, _, len) = justStreamViewParts(view)
    if justBufferIsDetached(buf) { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.detachedView)) }
    if len == 0 { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.emptyView)) }
    if justBufferByteLength(buf) == 0 { return justStreamRejectedOwned(h, justStreamTypeError(h, "The view's buffer has byte length 0")) }
    if opts.min == 0 { return justStreamRejectedOwned(h, justStreamTypeError(h, "options.min must be greater than 0")) }
    let (es, kind) = justStreamViewKind(view)
    let count = kind == nil ? len : len / es
    if opts.min > UInt64(count) { return justStreamRejectedOwned(h, justStreamRangeError(h, "options.min must be less than or equal to the view's length")) }
    if r.streamImpl == nil { return justStreamRejectedOwned(h, justStreamTypeError(h, JustStreamText.noStream)) }
    let p = justStreamPromise(h)
    justRSBYOBReaderRead(h, r, view, min: Int(opts.min), justReadRequestForPromise(h, p))
    return p
}
nonisolated func justImpl_ReadableStreamBYOBReader_releaseLock(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let r = br(o)
    if r.streamImpl == nil { return }
    justRSReaderRelease(h, r)
}

// MARK: - Generated impl contract: ReadableByteStreamController

@inline(__always) nonisolated private func bc(_ o: UnsafeMutablePointer<JustObject>) -> JustRBCImpl { justImplOf(o, JustRBCImpl.self) }

nonisolated func justImpl_ReadableByteStreamController_get_byobRequest(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justRBCGetBYOBRequest(h, bc(o))
}
nonisolated func justImpl_ReadableByteStreamController_get_desiredSize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? {
    justRBCDesiredSize(bc(o))
}
nonisolated func justImpl_ReadableByteStreamController_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let c = bc(o)
    if c.closeRequested { _ = justThrow(h, .typeError, "Close has already been requested"); return }
    if c.rs?.state != .readable { _ = justThrow(h, .typeError, JustStreamText.cannotClose); return }
    justRBCClose(h, c)
}
nonisolated func justImpl_ReadableByteStreamController_enqueue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ chunk: JustValue) {
    let c = bc(o)
    let (buf, _, len) = justStreamViewParts(chunk)
    if len == 0 { _ = justThrow(h, .typeError, "chunk's byte length is 0"); return }
    if justBufferByteLength(buf) == 0 { _ = justThrow(h, .typeError, "chunk's buffer has byte length 0"); return }
    if c.closeRequested { _ = justThrow(h, .typeError, "Close has already been requested"); return }
    if c.rs?.state != .readable { _ = justThrow(h, .typeError, JustStreamText.cannotEnqueue); return }
    justRBCEnqueue(h, c, chunk)
}
nonisolated func justImpl_ReadableByteStreamController_error(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ e: JustValue) {
    justRBCError(h, bc(o), e)
}

// MARK: - Generated impl contract: ReadableStreamBYOBRequest

nonisolated func justImpl_ReadableStreamBYOBRequest_get_view(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustBYOBRequestImpl.self).view)
}
nonisolated func justImpl_ReadableStreamBYOBRequest_respond(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: UInt64) {
    let r = justImplOf(o, JustBYOBRequestImpl.self)
    guard r.controller.isObj else { _ = justThrow(h, .typeError, "This BYOB request has been invalidated"); return }
    if justBufferIsDetached(justStreamViewParts(r.view).buffer) { _ = justThrow(h, .typeError, JustStreamText.detachedView); return }
    let cv = justDupped(r.controller)
    justRBCRespond(h, justStreamImpl(cv, JustRBCImpl.self), n)
    justFree(h, cv)
}
nonisolated func justImpl_ReadableStreamBYOBRequest_respondWithNewView(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ view: JustValue) {
    let r = justImplOf(o, JustBYOBRequestImpl.self)
    guard r.controller.isObj else { _ = justThrow(h, .typeError, "This BYOB request has been invalidated"); return }
    if justBufferIsDetached(justStreamViewParts(view).buffer) { _ = justThrow(h, .typeError, JustStreamText.detachedView); return }
    let cv = justDupped(r.controller)
    justRBCRespondWithNewView(h, justStreamImpl(cv, JustRBCImpl.self), view)
    justFree(h, cv)
}

// MARK: - Byte tee (ReadableByteStreamTee)

/// CloneAsUint8Array. Owned or .exception.
nonisolated func justStreamCloneAsUint8Array(_ h: JustHeapPtr, _ view: JustValue) -> JustValue {
    let (buf, off, len) = justStreamViewParts(view)
    let b = justStreamCopyBuffer(h, buf, off, len)
    if b.isException { return b }
    let v = justNewTypedArrayView(h, kind: JustTAKind.uint8, buffer: b.objPtr, byteOffset: 0, length: len, lengthTracking: false)
    justFree(h, b)
    return v
}

nonisolated func justRBCTee(_ h: JustHeapPtr, _ s: JustRSImpl) -> (JustValue, JustValue)? {
    let (rv, r) = justRSAcquireDefaultReader(h, s)
    guard r != nil else { return nil }
    let t = JustTeeState()
    let tv = justStreamNewCell(h, t)
    defer { justFree(h, tv); justFree(h, rv) }
    t.set(h, \.stream, justStreamSelf(s)); t.set(h, \.reader, rv)
    let cp = justStreamPromise(h); t.set(h, \.cancelPromise, cp); justFree(h, cp)

    func c1() -> JustRBCImpl? { t.ctrl1 as? JustRBCImpl }
    func c2() -> JustRBCImpl? { t.ctrl2 as? JustRBCImpl }
    func errBoth(_ h: JustHeapPtr, _ e: JustValue) {
        if let c = c1() { justRBCError(h, c, e) }
        if let c = c2() { justRBCError(h, c, e) }
    }
    func forwardReaderError(_ h: JustHeapPtr, _ rd: JustRSReaderImpl) {
        let rdv = justStreamSelf(rd)
        justStreamUpon(h, rd.closedPromise, keep: [tv, rdv], nil, { h, e in
            guard t.reader.isObj, t.reader.objPtr == rd.obj else { return }
            errBoth(h, e)
            if !t.canceled1 || !t.canceled2 { justStreamResolve(h, t.cancelPromise, .undefined) }
        })
    }
    func cancelStreamWith(_ h: JustHeapPtr, _ e: JustValue) {
        errBoth(h, e)
        let r = justRSCancel(h, justRSOf(t.stream), e)
        justStreamResolve(h, t.cancelPromise, r)
        justFree(h, r)
    }
    func swallow(_ h: JustHeapPtr) { if justHasException(h) { justFree(h, justStreamTakeError(h)) } }
    func readAgain(_ h: JustHeapPtr) {
        if t.readAgainForBranch1 { pullBranch(h, 1) } else if t.readAgainForBranch2 { pullBranch(h, 2) }
    }
    func pullWithDefaultReader(_ h: JustHeapPtr) {
        var rd = justStreamImpl(t.reader, JustRSReaderImpl.self)
        if rd.byob {
            justRSReaderRelease(h, rd)
            let (nv, nr) = justRSAcquireDefaultReader(h, justRSOf(t.stream))
            guard let n = nr else { swallow(h); return }
            t.set(h, \.reader, nv); justFree(h, nv)
            rd = n
            forwardReaderError(h, n)
        }
        let req = JustReadRequest(keep: [tv], chunk: { h, chunk in
            let ck = justDupped(chunk)
            justStreamQueueMicrotask(h, keep: [tv, ck], { h in
                t.readAgainForBranch1 = false; t.readAgainForBranch2 = false
                var chunk2 = justDupped(ck)
                if !t.canceled1 && !t.canceled2 {
                    let clone = justStreamCloneAsUint8Array(h, ck)
                    if clone.isException { justFree(h, chunk2); let e = justStreamTakeError(h); cancelStreamWith(h, e); justFree(h, e); return }
                    justFree(h, chunk2); chunk2 = clone
                }
                if !t.canceled1, let c = c1() { justRBCEnqueue(h, c, ck); swallow(h) }
                if !t.canceled2, let c = c2() { justRBCEnqueue(h, c, chunk2); swallow(h) }
                justFree(h, chunk2)
                t.reading = false
                readAgain(h)
            })
            justFree(h, ck)
        }, close: { h, _ in
            t.reading = false
            if !t.canceled1, let c = c1() { justRBCClose(h, c); swallow(h) }
            if !t.canceled2, let c = c2() { justRBCClose(h, c); swallow(h) }
            if let c = c1(), !c.pendingPullIntos.isEmpty { justRBCRespond(h, c, 0); swallow(h) }
            if let c = c2(), !c.pendingPullIntos.isEmpty { justRBCRespond(h, c, 0); swallow(h) }
            if !t.canceled1 || !t.canceled2 { justStreamResolve(h, t.cancelPromise, .undefined) }
        }, error: { _, _ in t.reading = false })
        justRSDefaultReaderRead(h, rd, req)
    }
    func pullWithBYOBReader(_ h: JustHeapPtr, _ view: JustValue, forBranch2: Bool) {
        var rd = justStreamImpl(t.reader, JustRSReaderImpl.self)
        if !rd.byob {
            justRSReaderRelease(h, rd)
            let (nv, nr) = justRSAcquireBYOBReader(h, justRSOf(t.stream))
            guard let n = nr else { swallow(h); return }
            t.set(h, \.reader, nv); justFree(h, nv)
            rd = n
            forwardReaderError(h, n)
        }
        func byobC() -> JustRBCImpl? { forBranch2 ? c2() : c1() }
        func otherC() -> JustRBCImpl? { forBranch2 ? c1() : c2() }
        let req = JustReadRequest(keep: [tv], chunk: { h, chunk in
            let ck = justDupped(chunk)
            justStreamQueueMicrotask(h, keep: [tv, ck], { h in
                t.readAgainForBranch1 = false; t.readAgainForBranch2 = false
                let byobCanceled = forBranch2 ? t.canceled2 : t.canceled1
                let otherCanceled = forBranch2 ? t.canceled1 : t.canceled2
                if !otherCanceled {
                    let clone = justStreamCloneAsUint8Array(h, ck)
                    if clone.isException { let e = justStreamTakeError(h); cancelStreamWith(h, e); justFree(h, e); return }
                    if !byobCanceled, let c = byobC() { justRBCRespondWithNewView(h, c, ck); swallow(h) }
                    if let c = otherC() { justRBCEnqueue(h, c, clone); swallow(h) }
                    justFree(h, clone)
                } else if !byobCanceled, let c = byobC() {
                    justRBCRespondWithNewView(h, c, ck); swallow(h)
                }
                t.reading = false
                readAgain(h)
            })
            justFree(h, ck)
        }, close: { h, chunk in
            t.reading = false
            let byobCanceled = forBranch2 ? t.canceled2 : t.canceled1
            let otherCanceled = forBranch2 ? t.canceled1 : t.canceled2
            if !byobCanceled, let c = byobC() { justRBCClose(h, c); swallow(h) }
            if !otherCanceled, let c = otherC() { justRBCClose(h, c); swallow(h) }
            if !chunk.isUndefined {
                if !byobCanceled, let c = byobC() { justRBCRespondWithNewView(h, c, chunk); swallow(h) }
                if !otherCanceled, let c = otherC(), !c.pendingPullIntos.isEmpty { justRBCRespond(h, c, 0); swallow(h) }
            }
            if !byobCanceled || !otherCanceled { justStreamResolve(h, t.cancelPromise, .undefined) }
        }, error: { _, _ in t.reading = false })
        justRSBYOBReaderRead(h, rd, view, min: 1, req)
    }
    func pullBranch(_ h: JustHeapPtr, _ n: Int) {
        if t.reading {
            if n == 1 { t.readAgainForBranch1 = true } else { t.readAgainForBranch2 = true }
            return
        }
        t.reading = true
        guard let c = n == 1 ? c1() : c2() else { return }
        let req = justRBCGetBYOBRequest(h, c)
        if req.isException { swallow(h); t.reading = false; return }
        if req.isNull { pullWithDefaultReader(h) }
        else {
            let view = justStreamImpl(req, JustBYOBRequestImpl.self).view
            let vk = justDupped(view)
            pullWithBYOBReader(h, vk, forBranch2: n == 2)
            justFree(h, vk)
        }
        justFree(h, req)
    }
    func makeBranch(_ n: Int) -> JustValue? {
        let a = JustStreamAlgo()
        a.keep.add(tv)
        a.pull = { h, _ in pullBranch(h, n); return justStreamResolved(h, .undefined) }
        a.cancel = { h, r in justTeeCancel(h, t, branch: n, r) }
        guard let (bv, _) = justRBCCreate(h, algo: a) else { return nil }
        return bv
    }
    guard let b1 = makeBranch(1) else { return nil }
    guard let b2 = makeBranch(2) else { justFree(h, b1); return nil }
    t.set(h, \.branch1, b1); t.set(h, \.branch2, b2)
    forwardReaderError(h, justStreamImpl(t.reader, JustRSReaderImpl.self))
    return (b1, b2)
}
