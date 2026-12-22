// DOM/Streams.swift — BRG-20: shared machinery of the WHATWG Streams port (streams.spec.whatwg.org) and the
// queuing strategies. IDL: Tools/just-idl/Overlay/streams.idl.
//
// Files: Streams.swift (realm state, internal cells, promise helpers, queue-with-sizes, strategies),
// StreamsReadable.swift (ReadableStream, default controller, readers, tee, from, async iteration),
// StreamsBytes.swift (byte streams: ReadableByteStreamController, BYOB reader / request, byte tee),
// StreamsWritable.swift (WritableStream, writer, controller), StreamsPipe.swift (pipeTo / pipeThrough),
// StreamsBody.swift (byte streams for buffered Request, Response and Blob bodies).
//
// Model (D96: wrappers own their payload; no tracing GC):
//   * Every stream object is an IDL wrapper whose payload is a `JustWrapperImpl` subclass (DOM/Events.swift). Impls
//     point at each other only through OWNED JS values (the wrappers), which their `trace` visits, so the cycles a
//     stream graph makes (stream <-> controller, stream <-> reader) are the cycle collector's.
//   * Promise reactions run Swift closures through `justStreamUpon`: the closure lives in an internal host object
//     (a "cell", `JustStreamCell`) passed as the reaction's contData; the cell OWNS (and traces) every JS value the
//     closure touches (`keep`), including the wrappers of the impls it captures, so a pending reaction keeps its
//     streams alive exactly like a JS closure would. Closures capture Swift impls and borrowed values from `keep` only.
//   * Algorithms (underlying source / sink / transformer, tee, pipe, from, body sources) are `JustStreamAlgo`s owned
//     by one controller: closures + `keep`, released by the spec's ClearAlgorithms.
//   * Shared mutable state (tee, pipe, iterators) is itself a cell (an internal host object), held as a JS value.
// Promises are the engine's (Runtime/Jobs.swift): no JS runs at install or per operation beyond the user callbacks.
// Texts: JeffJS's where its polyfill has one ("ReadableStream is already locked", "WritableStream is already locked",
// "Stream is not writable"; the host app's ReadableStream polyfill); every other condition keeps
// the spec's / WebKit's wording.

import Foundation

// MARK: - Texts

nonisolated enum JustStreamText {
    static let rsLocked = "ReadableStream is already locked"                       // JeffJS
    static let wsLocked = "WritableStream is already locked"                       // JeffJS
    static let notWritable = "Stream is not writable"                              // JeffJS
    static let hwm = "highWaterMark value is negative or not a number"
    static let size = "Size is not a finite non-negative number"
    static let cannotEnqueue = "ReadableStreamDefaultController is not in a state where chunk can be enqueued"
    static let cannotClose = "ReadableStreamDefaultController is not in a state where it can be closed"
    static let released = "Reader was released"
    static let noStream = "This reader has no stream"
    static let writerReleased = "This writer has been released and cannot be used to monitor the stream's state"
    static let writerNoStream = "This writer has no stream"
    static let closing = "Stream is closing or closed"
    static let streamClosed = "The stream is closed"
    static let byteType = "The type of the underlying source must be undefined or 'bytes'"
    static let autoAllocate = "autoAllocateChunkSize must be greater than 0"
    static let pipeLockedDest = "WritableStream is locked"
    static let pipeThroughLocked = "ReadableStream is locked"
    static let teeCloned = "Cannot tee a ReadableStream whose chunks cannot be cloned"
    static let byobNotBytes = "Cannot get a BYOB reader for a stream that is not a byte stream"
    static let emptyView = "The view's byte length is 0"
    static let detachedView = "The view's buffer is detached"
    static let iterNotObject = "The iterator's next() result is not an object"
    static let transformTerminated = "TransformStream terminated"
    static let readableType = "TransformStream readableType must be undefined"
    static let writableType = "TransformStream writableType must be undefined"
    static let sinkType = "WritableStream underlyingSink.type must be undefined"
}

// MARK: - Realm state

/// Per-realm Streams state (on `JustHostState.streams`): the internal cell class, the async iterator prototype, the
/// two strategy size functions (WebIDL: one function object per realm).
nonisolated final class JustStreamsRealmState {
    var cellClass: UInt16 = 0
    var iterProto: JustValue = .undefined      // owned
    var byteLengthSize: JustValue = .undefined // owned
    var countSize: JustValue = .undefined      // owned
    func release(_ h: JustHeapPtr) {
        let vs = [iterProto, byteLengthSize, countSize]
        iterProto = .undefined; byteLengthSize = .undefined; countSize = .undefined
        for v in vs { justFree(h, v) }
    }
}

nonisolated func justStreamsState(_ h: JustHeapPtr) -> JustStreamsRealmState {
    let hs = justHostState(h.pointee.realm)
    if let s = hs.streams { return s }
    let s = JustStreamsRealmState()
    hs.streams = s
    return s
}

// MARK: - Internal cells

/// A new internal host object owning `impl` (finalize / trace = the impl's). Owned.
nonisolated func justStreamNewCell(_ h: JustHeapPtr, _ impl: JustWrapperImpl, proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
    let st = justStreamsState(h)
    if st.cellClass == 0 {
        var info = JustClassInfo()
        info.name = justStaticAtom(h, "Object")
        info.flags = [.host, .hasPayload]
        info.finalize = justImplFinalize
        info.trace = justImplTrace
        st.cellClass = justRegisterHostClass(h, info)
    }
    let v = justNewHostObject(h, class: st.cellClass, proto: proto, payload: Unmanaged.passRetained(impl as AnyObject).toOpaque(), word: 0)
    impl.obj = v.objPtr
    return v
}

/// The impl of a cell / wrapper value made by this package (unchecked).
@inline(__always) nonisolated func justStreamImpl<T: JustWrapperImpl>(_ v: JustValue, _: T.Type) -> T {
    justImplOf(v.objPtr, T.self)
}

/// The impl of `v` when it is an internal cell of type `T`.
nonisolated func justStreamCellIfIs<T: JustWrapperImpl>(_ h: JustHeapPtr, _ v: JustValue, _: T.Type) -> T? {
    guard v.isObj, let st = justHostStateIfAny(h.pointee.realm)?.streams, st.cellClass != 0,
          v.objPtr.pointee.classID == st.cellClass, let p = justHostPayload(v.objPtr) else { return nil }
    return Unmanaged<JustWrapperImpl>.fromOpaque(p).takeUnretainedValue() as? T
}

/// A list of owned JS values freed at release and visited by trace.
nonisolated struct JustStreamKeep {
    var values: [JustValue] = []
    mutating func add(_ v: JustValue) { justDup(v); values.append(v) }
    mutating func release(_ h: JustHeapPtr) { let vs = values; values = []; for v in vs { justFree(h, v) } }
    func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { for v in values { justVisitValue(visit, ctx, v) } }
}

// MARK: - Promises

/// A new pending promise of the current realm. Owned.
@inline(__always) nonisolated func justStreamPromise(_ h: JustHeapPtr) -> JustValue { justNewPromiseValue(h) }

@inline(__always) nonisolated func justStreamIsPending(_ p: JustValue) -> Bool {
    justIsPromise(p) && justPromiseRecord(p.objPtr).pointee.state == JustPromiseState.pending
}

/// "Resolve p with v" (both borrowed): a no-op unless p is pending. Thenables are followed.
nonisolated func justStreamResolve(_ h: JustHeapPtr, _ p: JustValue, _ v: JustValue) {
    guard justStreamIsPending(p) else { return }
    if v.isObj { justPromiseResolveWith(h, p.objPtr, v) }
    else { justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: justDupped(v)) }
}
/// "Reject p with r" (both borrowed).
nonisolated func justStreamReject(_ h: JustHeapPtr, _ p: JustValue, _ r: JustValue) {
    guard justStreamIsPending(p) else { return }
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(r))
}
/// "A promise resolved with v" (PromiseResolve(%Promise%, v)). Owned; never .exception (a throwing `constructor`
/// getter becomes a rejection).
nonisolated func justStreamResolved(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    let p = justPromiseResolve(h, v)
    if !p.isException { return p }
    return justStreamRejectedOwned(h, justStreamTakeError(h))
}
/// "A promise rejected with r" (borrowed). Owned.
nonisolated func justStreamRejected(_ h: JustHeapPtr, _ r: JustValue) -> JustValue {
    let p = justNewPromiseValue(h)
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(r))
    return p
}
/// A promise rejected with an error the caller owns (consumed).
nonisolated func justStreamRejectedOwned(_ h: JustHeapPtr, _ r: JustValue) -> JustValue {
    let p = justStreamRejected(h, r)
    justFree(h, r)
    return p
}
/// Sets [[PromiseIsHandled]].
@inline(__always) nonisolated func justStreamMarkHandled(_ p: JustValue) {
    if justIsPromise(p) { justPromiseRecord(p.objPtr).pointee.isHandled = true }
}

/// The pending exception as a value (owned; undefined when it was a termination, which stays pending).
nonisolated func justStreamTakeError(_ h: JustHeapPtr) -> JustValue {
    justTakeCatchableException(h) ?? .undefined
}

/// A new TypeError object (not thrown). Owned.
nonisolated func justStreamTypeError(_ h: JustHeapPtr, _ msg: String) -> JustValue {
    _ = justThrow(h, .typeError, msg)
    return justStreamTakeError(h)
}
/// A new RangeError object (not thrown). Owned.
nonisolated func justStreamRangeError(_ h: JustHeapPtr, _ msg: String) -> JustValue {
    _ = justThrow(h, .rangeError, msg)
    return justStreamTakeError(h)
}

/// The reaction cell: closures run once, then the cell drops everything.
nonisolated final class JustStreamCell: JustWrapperImpl {
    var keep = JustStreamKeep()
    var onFulfilled: ((JustHeapPtr, JustValue) -> Void)?
    var onRejected: ((JustHeapPtr, JustValue) -> Void)?
    override func release(_ h: JustHeapPtr) { onFulfilled = nil; onRejected = nil; keep.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { keep.trace(visit, ctx) }
}

nonisolated let justStreamCellCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let cv = JustValue(bits: data)
    guard cv.isObj, let p = justHostPayload(cv.objPtr),
          let cell = Unmanaged<JustWrapperImpl>.fromOpaque(p).takeUnretainedValue() as? JustStreamCell else { return }
    let f = rejected ? cell.onRejected : cell.onFulfilled
    cell.onFulfilled = nil; cell.onRejected = nil
    f?(h, JustValue(bits: value))
    cell.release(h)
}

/// "React to" / "upon fulfillment / rejection of" promise `p` (borrowed; marks it handled). `keep` (borrowed) are
/// held until the reaction ran: every JS value or impl wrapper the closures use.
nonisolated func justStreamUpon(_ h: JustHeapPtr, _ p: JustValue, keep: [JustValue],
                                _ onFulfilled: ((JustHeapPtr, JustValue) -> Void)?,
                                _ onRejected: ((JustHeapPtr, JustValue) -> Void)? = nil) {
    guard justIsPromise(p) else { return }
    let cell = JustStreamCell()
    for v in keep { cell.keep.add(v) }
    cell.onFulfilled = onFulfilled
    cell.onRejected = onRejected
    let cv = justStreamNewCell(h, cell)
    justPerformPromiseThen(h, p.objPtr, .undefined, .undefined, result: .undefined, cont: justStreamCellCont, contData: cv)
    justFree(h, cv)
}

/// "Transforming" a promise: a new promise settled from `p`'s reactions. `f` returns an owned value (resolves the
/// result, a thenable is followed) or .exception (rejects with it); nil handlers pass the settlement through.
nonisolated func justStreamThen(_ h: JustHeapPtr, _ p: JustValue, keep: [JustValue],
                                _ onFulfilled: ((JustHeapPtr, JustValue) -> JustValue)?,
                                _ onRejected: ((JustHeapPtr, JustValue) -> JustValue)? = nil) -> JustValue {
    let out = justStreamPromise(h)
    func settle(_ h: JustHeapPtr, _ r: JustValue) {
        if r.isException { let e = justStreamTakeError(h); justStreamReject(h, out, e); justFree(h, e) }
        else { justStreamResolve(h, out, r); justFree(h, r) }
    }
    justStreamUpon(h, p, keep: keep + [out], { h, v in
        if let f = onFulfilled { settle(h, f(h, v)) } else { justStreamResolve(h, out, v) }
    }, { h, e in
        if let f = onRejected { settle(h, f(h, e)) } else { justStreamReject(h, out, e) }
    })
    return out
}

// MARK: - Calls

/// Calls `f` (borrowed) with `this` and `args` (borrowed). Owned result or .exception.
nonisolated func justStreamCall(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue, _ args: [JustValue]) -> JustValue {
    if args.isEmpty { return justCall(h, f, this, nil, 0) }
    return args.withUnsafeBufferPointer { justCall(h, f, this, $0.baseAddress, $0.count) }
}
/// "Invoke" a promise-returning callback: an undefined `f` = a promise resolved with undefined; a throw = a rejected
/// promise; else a promise resolved with the result. Owned.
nonisolated func justStreamPromiseCall(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue, _ args: [JustValue]) -> JustValue {
    if f.isUndefined { return justStreamResolved(h, .undefined) }
    let r = justStreamCall(h, f, this, args)
    if r.isException { return justStreamRejectedOwned(h, justStreamTakeError(h)) }
    let p = justStreamResolved(h, r)
    justFree(h, r)
    return p
}

/// Reads callback member `name` of dictionary-like object `o` (borrowed): undefined, a callable (owned), or nil with a
/// TypeError pending.
nonisolated func justStreamGetCallback(_ h: JustHeapPtr, _ o: JustValue, _ name: StaticString, _ ctx: StaticString) -> JustValue? {
    guard o.isObj else { return .undefined }
    let v = justGet(h, o.objPtr, justStaticAtom(h, name))
    if v.isException { return nil }
    if v.isUndefined { return .undefined }
    if justIsCallable(h, v) { return v }
    justFree(h, v)
    _ = justIDLThrowMust(h, ctx, "a function")
    return nil
}

// MARK: - Algorithms

/// The algorithms a controller runs (underlying source / sink / transformer or an internal producer). Owned by one
/// controller; ClearAlgorithms = `release`.
nonisolated final class JustStreamAlgo {
    var keep = JustStreamKeep()
    /// pull(controller) / write(chunk, controller) / transform(chunk, controller) / close() / flush(controller) /
    /// cancel(reason) / abort(reason): each returns an owned promise.
    var pull: ((JustHeapPtr, JustValue) -> JustValue)?
    var cancel: ((JustHeapPtr, JustValue) -> JustValue)?
    var write: ((JustHeapPtr, JustValue, JustValue) -> JustValue)?
    var close: ((JustHeapPtr) -> JustValue)?
    var abort: ((JustHeapPtr, JustValue) -> JustValue)?
    var transform: ((JustHeapPtr, JustValue, JustValue) -> JustValue)?
    var flush: ((JustHeapPtr, JustValue) -> JustValue)?
    func release(_ h: JustHeapPtr) {
        pull = nil; cancel = nil; write = nil; close = nil; abort = nil; transform = nil; flush = nil
        keep.release(h)
    }
    func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { keep.trace(visit, ctx) }
}

// MARK: - Queue with sizes (§8.1)

nonisolated struct JustStreamQueue {
    var items: [(value: JustValue, size: Double)] = []   // values owned
    var head = 0
    var totalSize: Double = 0
    var isEmpty: Bool { head >= items.count }
    var count: Int { items.count - head }
    /// EnqueueValueWithSize: false = RangeError thrown.
    mutating func enqueue(_ h: JustHeapPtr, _ v: JustValue, size: Double) -> Bool {
        if !size.isFinite || size < 0 { _ = justThrow(h, .rangeError, JustStreamText.size); return false }
        items.append((justDupped(v), size))
        totalSize += size
        return true
    }
    /// DequeueValue: owned.
    mutating func dequeue() -> JustValue {
        let (v, s) = items[head]
        items[head] = (.undefined, 0)
        head += 1
        totalSize -= s
        if totalSize < 0 { totalSize = 0 }
        if head > 32 && head * 2 > items.count { items.removeFirst(head); head = 0 }
        return v
    }
    var peek: JustValue { items[head].value }
    mutating func reset(_ h: JustHeapPtr) {
        let old = items
        items = []; head = 0; totalSize = 0
        for e in old { justFree(h, e.value) }
    }
    func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        var i = head
        while i < items.count { justVisitValue(visit, ctx, items[i].value); i += 1 }
    }
}

// MARK: - Strategies (§7)

/// ExtractHighWaterMark: nil = RangeError thrown.
nonisolated func justStreamHWM(_ h: JustHeapPtr, _ s: JustIDLDict_QueuingStrategy, _ def: Double) -> Double? {
    guard let m = s.highWaterMark else { return def }
    if m.isNaN || m < 0 { _ = justThrow(h, .rangeError, JustStreamText.hwm); return nil }
    return m
}

/// The size algorithm of a strategy: nil = every chunk is 1. Returns `size` (borrowed) or nil.
nonisolated func justStreamSizeFn(_ s: JustIDLDict_QueuingStrategy) -> JustValue? {
    s.size.isUndefined ? nil : s.size
}

/// Runs a size algorithm (nil = 1): the size or nil with the exception pending.
nonisolated func justStreamRunSize(_ h: JustHeapPtr, _ f: JustValue, _ chunk: JustValue) -> Double? {
    if f.isUndefined { return 1 }
    let r = justStreamCall(h, f, .undefined, [chunk])
    if r.isException { return nil }
    defer { justFree(h, r) }
    return justToNumber(h, r)
}

nonisolated final class JustQueuingStrategyImpl: JustWrapperImpl {
    var highWaterMark: Double = 0
}

/// The size functions (magic 0 = byte length: `chunk.byteLength`; 1 = count: 1).
nonisolated let justStreamSizeNative: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    if justMagic(callee) == 1 { return JustValue.int(1).bits }
    let c = justArg(argv, argc, 0)
    if c.isUndefinedOrNull { return justThrow(h, .typeError, "undefined is not an object").bits }
    return justGetV(h, c, justStaticAtom(h, "byteLength")).bits
}

nonisolated func justStreamSizeFunction(_ h: JustHeapPtr, count: Bool) -> JustValue {
    let st = justStreamsState(h)
    let cur = count ? st.countSize : st.byteLengthSize
    if cur.isObj { return justDupped(cur) }
    let f = justNewNative(h, justStreamSizeNative, name: justStaticAtom(h, "size"), length: 1, magic: count ? 1 : 0)
    if count { st.countSize = justDupped(f) } else { st.byteLengthSize = justDupped(f) }
    return f
}

nonisolated func justImpl_ByteLengthQueuingStrategy_constructor(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                                 _ ini: JustIDLDict_QueuingStrategyInit) -> JustValue {
    let s = JustQueuingStrategyImpl()
    s.highWaterMark = ini.highWaterMark
    return justImplNewWrapper(h, "ByteLengthQueuingStrategy", s, newTarget: newTarget)
}
nonisolated func justImpl_ByteLengthQueuingStrategy_get_highWaterMark(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justImplOf(o, JustQueuingStrategyImpl.self).highWaterMark
}
nonisolated func justImpl_ByteLengthQueuingStrategy_get_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justStreamSizeFunction(h, count: false)
}
nonisolated func justImpl_CountQueuingStrategy_constructor(_ h: JustHeapPtr, _ newTarget: JustValue,
                                                           _ ini: JustIDLDict_QueuingStrategyInit) -> JustValue {
    let s = JustQueuingStrategyImpl()
    s.highWaterMark = ini.highWaterMark
    return justImplNewWrapper(h, "CountQueuingStrategy", s, newTarget: newTarget)
}
nonisolated func justImpl_CountQueuingStrategy_get_highWaterMark(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justImplOf(o, JustQueuingStrategyImpl.self).highWaterMark
}
nonisolated func justImpl_CountQueuingStrategy_get_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justStreamSizeFunction(h, count: true)
}

// MARK: - Buffers

/// The (buffer, byteOffset, byteLength) of an ArrayBufferView (borrowed buffer object).
nonisolated func justStreamViewParts(_ v: JustValue) -> (buffer: UnsafeMutablePointer<JustObject>, offset: Int, length: Int) {
    let r = justViewRecord(v.objPtr)
    let n = justIDLBufferBytes(v)?.count ?? 0
    return (r.pointee.buffer, r.pointee.byteOffset, n)
}

/// The element size of a view (1 for a DataView) and its typed-array kind (nil for a DataView).
nonisolated func justStreamViewKind(_ v: JustValue) -> (elementSize: Int, kind: Int?) {
    let c = v.objPtr.pointee.classID
    if justIsTypedArrayClass(c) { let k = justTAKind(v.objPtr); return (1 << JustTAKind.shift(k), k) }
    return (1, nil)
}

/// A new view of `kind` (nil = DataView) over `buffer` (borrowed). `length` in elements. Owned.
nonisolated func justStreamNewView(_ h: JustHeapPtr, kind: Int?, buffer: UnsafeMutablePointer<JustObject>, byteOffset: Int, length: Int) -> JustValue {
    if let k = kind {
        return justNewTypedArrayView(h, kind: k, buffer: buffer, byteOffset: byteOffset, length: length, lengthTracking: false)
    }
    return justNewViewObject(h, proto: justIntrinsicObject(h, .dataViewProto), class: JustClass.dataView.rawValue,
                             buffer: buffer, byteOffset: byteOffset, length: length, lengthTracking: false)
}

/// TransferArrayBuffer: a new ArrayBuffer taking the bytes of `o` (borrowed), which is detached. Owned or .exception.
nonisolated func justStreamTransfer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    if justBufferIsDetached(o) { return justThrow(h, .typeError, JustStreamText.detachedView) }
    if justBufferIsShared(o) { return justThrow(h, .typeError, "Cannot transfer a SharedArrayBuffer") }
    return justBufferTransfer(h, o, newLength: justBufferByteLength(o), maxByteLength: nil)
}

/// CanTransferArrayBuffer (not detached, not shared).
@inline(__always) nonisolated func justStreamCanTransfer(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    !justBufferIsDetached(o) && !justBufferIsShared(o)
}

/// A new ArrayBuffer holding a copy of `n` bytes at `off` of buffer `o`. Owned or .exception.
nonisolated func justStreamCopyBuffer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ off: Int, _ n: Int) -> JustValue {
    let v = justNewArrayBuffer(h, byteLength: n)
    if v.isException || n == 0 { return v }
    if let src = justBufferBytes(o), let dst = justBufferBytes(v.objPtr) {
        dst.baseAddress!.copyMemory(from: src.baseAddress! + off, byteCount: n)
    }
    return v
}

/// A Uint8Array over a new buffer holding `bytes`. Owned.
nonisolated func justStreamNewBytes(_ h: JustHeapPtr, _ bytes: ArraySlice<UInt8>) -> JustValue {
    let v = justNewTypedArray(h, kind: JustTAKind.uint8, length: bytes.count)
    if v.isException || bytes.isEmpty { return v }
    if let dst = justIDLBufferBytes(v) { bytes.withUnsafeBytes { dst.copyMemory(from: $0) } }
    return v
}
