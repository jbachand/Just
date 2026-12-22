// DOM/StreamsPipe.swift — BRG-20: ReadableStreamPipeTo (Streams §4.9.2): one reader + one writer, a read loop
// paced by the writer's ready promise, the four error / close propagation rules, shutdown with and without an action
// (waiting for the writes already started), and the AbortSignal. pipeThrough is in StreamsReadable.swift.

import Foundation

nonisolated final class JustPipeState: JustWrapperImpl {
    var source: JustValue = .undefined, dest: JustValue = .undefined
    var reader: JustValue = .undefined, writer: JustValue = .undefined
    var promise: JustValue = .undefined          // the pipeTo result
    var currentWrite: JustValue = .undefined     // the last write's promise
    var signal: JustValue = .undefined
    var shuttingDown = false, finished = false
    var preventClose = false, preventAbort = false, preventCancel = false
    var values: [JustValue] { [source, dest, reader, writer, promise, currentWrite, signal] }
    override func release(_ h: JustHeapPtr) {
        let vs = values
        source = .undefined; dest = .undefined; reader = .undefined; writer = .undefined
        promise = .undefined; currentWrite = .undefined; signal = .undefined
        for v in vs { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { for v in values { justVisitValue(visit, ctx, v) } }
    func set(_ h: JustHeapPtr, _ k: ReferenceWritableKeyPath<JustPipeState, JustValue>, _ v: JustValue /*borrowed*/) {
        let o = self[keyPath: k]; self[keyPath: k] = justDupped(v); justFree(h, o)
    }
    var rs: JustRSImpl { justRSOf(source) }
    var ws: JustWSImpl { justStreamImpl(dest, JustWSImpl.self) }
    var rd: JustRSReaderImpl { justStreamImpl(reader, JustRSReaderImpl.self) }
    var wr: JustWSWriterImpl { justStreamImpl(writer, JustWSWriterImpl.self) }
}

/// ReadableStreamPipeTo: an owned promise.
nonisolated func justRSPipeTo(_ h: JustHeapPtr, _ s: JustRSImpl, _ ws: JustWSImpl, _ opts: JustIDLDict_StreamPipeOptions) -> JustValue {
    let (rv, r) = justRSAcquireDefaultReader(h, s)
    guard r != nil else { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
    let (wv, w) = justWSAcquireWriter(h, ws)
    guard w != nil else {
        justRSReaderRelease(h, justStreamImpl(rv, JustRSReaderImpl.self))
        justFree(h, rv)
        return justStreamRejectedOwned(h, justStreamTakeError(h))
    }
    s.disturbed = true
    let ps = JustPipeState()
    let pv = justStreamNewCell(h, ps)
    defer { justFree(h, pv); justFree(h, rv); justFree(h, wv) }
    ps.set(h, \.source, justStreamSelf(s)); ps.set(h, \.dest, justStreamSelf(ws))
    ps.set(h, \.reader, rv); ps.set(h, \.writer, wv)
    ps.preventClose = opts.preventClose; ps.preventAbort = opts.preventAbort; ps.preventCancel = opts.preventCancel
    let promise = justStreamPromise(h)
    ps.set(h, \.promise, promise)

    // Finalize.
    func finalize(_ h: JustHeapPtr, _ error: JustValue?) {
        if ps.finished { return }
        ps.finished = true
        justWSWriterRelease(h, ps.wr)
        justRSReaderRelease(h, ps.rd)
        if let e = error { justStreamReject(h, ps.promise, e) } else { justStreamResolve(h, ps.promise, .undefined) }
    }
    /// Runs `then` once every write already started has settled (and only when the destination still accepts writes).
    func afterPendingWrites(_ h: JustHeapPtr, _ then: @escaping (JustHeapPtr) -> Void) {
        let d = ps.ws
        if d.state == .writable && !justWSCloseQueuedOrInFlight(d) && justIsPromise(ps.currentWrite) {
            let cw = justDupped(ps.currentWrite)
            justStreamUpon(h, cw, keep: [pv], { h, _ in then(h) }, { h, _ in then(h) })
            justFree(h, cw)
        } else {
            then(h)
        }
    }
    /// Shutdown with an action (`action` returns an owned promise); `original` borrowed.
    func shutdownWithAction(_ h: JustHeapPtr, _ action: @escaping (JustHeapPtr) -> JustValue, _ original: JustValue?) {
        if ps.shuttingDown { return }
        ps.shuttingDown = true
        let orig = original.map { justDupped($0) }
        let k: [JustValue] = [pv] + (orig.map { [$0] } ?? [])
        let holder = JustReadRequest(keep: k, chunk: nil, close: nil, error: nil)
        if let o = orig { justFree(h, o) }
        afterPendingWrites(h) { h in
            let p = action(h)
            justStreamUpon(h, p, keep: holder.keep.values, { h, _ in finalize(h, orig) }, { h, e in finalize(h, e) })
            justFree(h, p)
            holder.release(h)
        }
    }
    func shutdown(_ h: JustHeapPtr, _ error: JustValue?) {
        if ps.shuttingDown { return }
        ps.shuttingDown = true
        let orig = error.map { justDupped($0) }
        let holder = JustReadRequest(keep: [pv] + (orig.map { [$0] } ?? []), chunk: nil, close: nil, error: nil)
        if let o = orig { justFree(h, o) }
        afterPendingWrites(h) { h in finalize(h, orig); holder.release(h) }
    }

    // The propagation rules.
    func sourceErrored(_ h: JustHeapPtr, _ e: JustValue) {
        if !ps.preventAbort { shutdownWithAction(h, { h in justWSAbort(h, ps.ws, e) }, e) } else { shutdown(h, e) }
    }
    func destErrored(_ h: JustHeapPtr, _ e: JustValue) {
        if !ps.preventCancel { shutdownWithAction(h, { h in justRSCancel(h, ps.rs, e) }, e) } else { shutdown(h, e) }
    }
    func sourceClosed(_ h: JustHeapPtr) {
        if !ps.preventClose { shutdownWithAction(h, { h in justWSWriterCloseWithErrorPropagation(h, ps.wr) }, nil) }
        else { shutdown(h, nil) }
    }
    func destClosed(_ h: JustHeapPtr) {
        let e = justStreamTypeError(h, "the destination writable stream closed before all the data could be piped to it")
        if !ps.preventCancel { shutdownWithAction(h, { h in justRSCancel(h, ps.rs, e) }, e) } else { shutdown(h, e) }
        justFree(h, e)
    }
    /// The checks, in spec order, against the current states.
    func check(_ h: JustHeapPtr) -> Bool {
        if ps.shuttingDown { return true }
        let src = ps.rs, d = ps.ws
        if src.state == .errored { let e = justDupped(src.storedError); sourceErrored(h, e); justFree(h, e); return true }
        if d.state == .errored || d.state == .erroring { let e = justDupped(d.storedError); destErrored(h, e); justFree(h, e); return true }
        if src.state == .closed { sourceClosed(h); return true }
        if justWSCloseQueuedOrInFlight(d) || d.state == .closed { destClosed(h); return true }
        return false
    }

    // Step: wait for the writer to be ready, then read one chunk and write it.
    func step(_ h: JustHeapPtr) {
        if check(h) { return }
        let ready = justDupped(ps.wr.readyPromise)
        justStreamUpon(h, ready, keep: [pv], { h, _ in
            if check(h) { return }
            let req = JustReadRequest(keep: [pv], chunk: { h, chunk in
                if ps.shuttingDown { return }
                let p = justWSWriterWrite(h, ps.wr, chunk)
                justStreamMarkHandled(p)
                ps.set(h, \.currentWrite, p)
                justFree(h, p)
                let ck = justDupped(chunk)
                justStreamQueueMicrotask(h, keep: [pv], { h in step(h) })
                justFree(h, ck)
            }, close: { h, _ in _ = check(h) }, error: { h, _ in _ = check(h) })
            justRSDefaultReaderRead(h, ps.rd, req)
        }, { h, _ in _ = check(h) })
        justFree(h, ready)
    }

    // Abort signal.
    if let sp = opts.signal {
        let sig = justImplOf(sp, JustAbortSignalImpl.self)
        ps.set(h, \.signal, .obj(sp))
        let abortAlgo: (JustHeapPtr) -> Void = { h in
            guard ps.obj != nil, !ps.shuttingDown else { return }
            let pkeep = ps.value()
            let e = justDupped(sig.reason)
            shutdownWithAction(h, { h in
                var ps1: [JustValue] = []
                if !ps.preventAbort { ps1.append(ps.ws.state == .writable ? justWSAbort(h, ps.ws, e) : justStreamResolved(h, .undefined)) }
                if !ps.preventCancel { ps1.append(ps.rs.state == .readable ? justRSCancel(h, ps.rs, e) : justStreamResolved(h, .undefined)) }
                let all = justStreamWaitAll(h, ps1)
                for p in ps1 { justFree(h, p) }
                return all
            }, e)
            justFree(h, e)
            justFree(h, pkeep)
        }
        if sig.aborted { abortAlgo(h); return promise }
        justAbortSignalAddAlgorithm(sp, abortAlgo)
    }

    // Closed / errored notifications.
    justStreamUpon(h, ps.rd.closedPromise, keep: [pv], { h, _ in _ = check(h) }, { h, _ in _ = check(h) })
    justStreamUpon(h, ps.wr.closedPromise, keep: [pv], { h, _ in _ = check(h) }, { h, _ in _ = check(h) })
    step(h)
    return promise
}

/// "Waiting for all" of `ps` (borrowed promises): an owned promise fulfilled when all are, rejected with the first
/// rejection.
nonisolated func justStreamWaitAll(_ h: JustHeapPtr, _ ps: [JustValue]) -> JustValue {
    let out = justStreamPromise(h)
    if ps.isEmpty { justStreamResolve(h, out, .undefined); return out }
    var left = ps.count
    for p in ps {
        justStreamUpon(h, p, keep: [out], { h, _ in
            left -= 1
            if left == 0 { justStreamResolve(h, out, .undefined) }
        }, { h, e in justStreamReject(h, out, e) })
    }
    return out
}
