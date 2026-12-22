// Buffered Fetch and Blob bodies expose real readable byte streams to both reader modes. A Request / Response made from
// a script's ReadableStream keeps that stream as its body (`streamBody`) and reads it when consumed.
// Error texts of the stream half are WebKit's (WKWebView probe, 2026-12-19; "Uin8Array" is its spelling).

nonisolated func justNewBufferedByteStream(_ h: JustHeapPtr, _ bytes: [UInt8]) -> JustValue {
    var offset = 0
    let algorithm = JustStreamAlgo()
    algorithm.pull = { h, controller in
        let stream = justStreamImpl(controller, JustRBCImpl.self)
        if offset < bytes.count {
            let length = min(bytes.count - offset, 64 * 1024)
            let next = justStreamNewBytes(h, bytes[offset..<(offset + length)])
            if next.isException { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
            defer { justFree(h, next) }
            offset += length
            if !justRBCEnqueue(h, stream, next) { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
        }
        if offset == bytes.count {
            if !justRBCClose(h, stream) { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
            if stream.rs?.state == .closed, !stream.pendingPullIntos.isEmpty, !justRBCRespond(h, stream, 0) {
                return justStreamRejectedOwned(h, justStreamTakeError(h))
            }
        }
        return justStreamResolved(h, .undefined)
    }
    return justRBCCreate(h, algo: algorithm)?.0 ?? .exception
}

nonisolated func justFetchBodyUsed(_ record: JustFetchBodyOwner) -> Bool {
    record.disturbed || (record.bodyStream.isObj && justRSOf(record.bodyStream).disturbed)
}

nonisolated func justFetchBodyUnavailable(_ record: JustFetchBodyOwner) -> Bool {
    justFetchBodyUsed(record) || (record.bodyStream.isObj && justRSIsLocked(justRSOf(record.bodyStream)))
}

nonisolated func justFetchLockConsumedBody(_ h: JustHeapPtr, _ value: JustValue) {
    let stream = justRSOf(value)
    if !justRSIsLocked(stream) {
        let (reader, _) = justRSAcquireDefaultReader(h, stream)
        justFree(h, reader)
    }
    let cancelled = justRSCancel(h, stream, .undefined)
    justStreamMarkHandled(cancelled)
    justFree(h, cancelled)
}

nonisolated func justFetchMarkBodyConsumed(_ h: JustHeapPtr, _ record: JustFetchBodyOwner) {
    record.disturbed = true
    if record.bodyStream.isObj { justFetchLockConsumedBody(h, record.bodyStream) }
}

nonisolated func justFetchBodyStream(_ h: JustHeapPtr, _ record: JustFetchBodyOwner) -> JustValue {
    if record.bodyStream.isObj { return justDupped(record.bodyStream) }
    guard let bytes = record.body else { return .null }
    let stream = justNewBufferedByteStream(h, record.disturbed ? [] : bytes)
    guard stream.isObj else { return stream }
    record.bodyStream = justDupped(stream)
    if record.disturbed { justFetchLockConsumedBody(h, stream) }
    return stream
}

nonisolated func justFetchCloneBodyStream(_ h: JustHeapPtr, _ source: JustFetchBodyOwner,
                                         _ destination: JustFetchBodyOwner) -> Bool {
    // An untouched stream can stay lazy. An exposed stream must be locked and replaced with a tee branch.
    let previous = source.bodyStream
    guard previous.isObj else { return true }
    guard let (original, clone) = justRSTeeBody(h, justRSOf(previous)) else { return false }
    source.bodyStream = original
    destination.bodyStream = clone
    destination.streamBody = source.streamBody
    justFree(h, previous)
    return true
}

/// Fetch "clone a body": the tee with structured clones for the second branch.
nonisolated private func justRSTeeBody(_ h: JustHeapPtr, _ s: JustRSImpl) -> (JustValue, JustValue)? {
    s.isByteStream ? justRBCTee(h, s) : justRSDefaultTee(h, s, cloneForBranch2: true)
}

// MARK: - A script's ReadableStream as the body

/// `v` as a body stream: nil = not a ReadableStream; .some(nil) = it is locked or disturbed (thrown). Borrowed.
nonisolated func justFetchStreamBody(_ h: JustHeapPtr, _ v: JustValue) -> JustValue?? {
    guard v.isObj, let id = justIDLInterfaceId(h, "ReadableStream"), justIDLImplements(h, v, id) else { return nil }
    let s = justRSOf(v)
    if s.disturbed { _ = justThrow(h, .typeError, "Input body is disturbed."); return .some(nil) }
    if justRSIsLocked(s) { _ = justThrow(h, .typeError, "Input body is locked."); return .some(nil) }
    return .some(v)
}

/// Streams "read all bytes" from the record's stream (checked available by the caller), then `done` makes the value the
/// returned promise (owned) settles with. The stream stays locked. `failed` maps a stream error (borrowed) to the
/// rejection (owned). `keep`: values `done` / `failed` use.
nonisolated func justFetchReadStreamBody(_ h: JustHeapPtr, _ record: JustFetchBodyOwner, keep: [JustValue] = [],
                                         _ done: @escaping (JustHeapPtr, [UInt8]) -> JustValue,
                                         failed: ((JustHeapPtr, JustValue) -> JustValue)? = nil) -> JustValue {
    let (rv, r) = justRSAcquireDefaultReader(h, justRSOf(record.bodyStream))
    guard let reader = r else { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
    record.disturbed = true
    let out = justStreamPromise(h)
    let pump = JustBodyPump(readerImpl: reader, promise: out, keep: [rv, out] + keep, done: done, failed: failed)
    pump.run(h)
    justFree(h, rv)     // the stream owns its reader
    return out
}

/// One whole-body read. Queued chunks arrive inside `read`, so `run` loops instead of recursing per chunk.
nonisolated private final class JustBodyPump {
    let promise: JustValue, keep: [JustValue]       // borrowed: each pending request keeps them
    let readerImpl: JustRSReaderImpl
    let done: (JustHeapPtr, [UInt8]) -> JustValue
    let failed: ((JustHeapPtr, JustValue) -> JustValue)?
    var bytes: [UInt8] = []
    var running = false, again = false
    init(readerImpl: JustRSReaderImpl, promise: JustValue, keep: [JustValue],
         done: @escaping (JustHeapPtr, [UInt8]) -> JustValue, failed: ((JustHeapPtr, JustValue) -> JustValue)?) {
        self.readerImpl = readerImpl; self.promise = promise; self.keep = keep; self.done = done; self.failed = failed
    }

    func run(_ h: JustHeapPtr) {
        if running { again = true; return }
        running = true
        for v in keep { justDup(v) }
        repeat {
            again = false
            justRSDefaultReaderRead(h, readerImpl, JustReadRequest(keep: keep, chunk: { h, v in
                self.chunk(h, v)
            }, close: { h, _ in self.settle(h, self.done(h, self.bytes)) }, error: { h, e in
                if let f = self.failed { let x = f(h, e); justStreamReject(h, self.promise, x); justFree(h, x) }
                else { justStreamReject(h, self.promise, e) }
            }))
        } while again
        running = false
        for v in keep { justFree(h, v) }
    }

    func chunk(_ h: JustHeapPtr, _ v: JustValue) {
        guard v.isObj, justIsTypedArrayClass(v.objPtr.pointee.classID), justTAKind(v.objPtr) == JustTAKind.uint8 else {
            let e = justStreamTypeError(h, "Unable to convert chunk to Uin8Array")
            justStreamReject(h, promise, e)
            justFree(h, e)
            return
        }
        if let b = justIDLBufferBytes(v) { bytes.append(contentsOf: UnsafeRawBufferPointer(b)) }
        run(h)
    }

    func settle(_ h: JustHeapPtr, _ r: JustValue) {
        bytes = []
        if r.isException { let e = justStreamTakeError(h); justStreamReject(h, promise, e); justFree(h, e) }
        else { justStreamResolve(h, promise, r); justFree(h, r) }
    }
}

/// Fetch "create a proxy": a new stream that takes over (locks) `source`. Owned or .exception.
nonisolated func justRSProxy(_ h: JustHeapPtr, _ source: JustRSImpl) -> JustValue {
    let (rv, r) = justRSAcquireDefaultReader(h, source)
    guard let reader = r else { return .exception }
    let a = JustStreamAlgo()
    a.keep.add(rv)
    justFree(h, rv)
    a.pull = { h, cv in
        let c = justStreamImpl(cv, JustRSDefaultControllerImpl.self)
        let p = justStreamPromise(h)
        justRSDefaultReaderRead(h, reader, JustReadRequest(keep: [p, cv], chunk: { h, v in
            if justRSDCEnqueue(h, c, v) { justStreamResolve(h, p, .undefined) }
            else { let e = justStreamTakeError(h); justStreamReject(h, p, e); justFree(h, e) }
        }, close: { h, _ in justRSDCClose(h, c); justStreamResolve(h, p, .undefined) },
           error: { h, e in justRSDCError(h, c, e); justStreamResolve(h, p, .undefined) }))
        return p
    }
    a.cancel = { h, reason in
        guard let s = reader.streamImpl else { return justStreamResolved(h, .undefined) }
        return justRSCancel(h, s, reason)
    }
    return justRSCreate(h, algo: a, hwm: 0)?.0 ?? .exception
}
