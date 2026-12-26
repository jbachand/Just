// TransformStream coordinates the existing controllers and their backpressure.

nonisolated final class JustTransformState: JustWrapperImpl {
    var readable: JustValue = .undefined
    var writable: JustValue = .undefined
    var controller: JustValue = .undefined
    var transformer: JustValue = .undefined
    var transform: JustValue = .undefined
    var flush: JustValue = .undefined
    var cancel: JustValue = .undefined
    var finishPromise: JustValue = .undefined
    var codec: (any JustStreamsCodec)?
    var pressureChanged: JustValue = .undefined
    var backpressure = true
    var finished = false

    var readableController: JustRSDefaultControllerImpl? {
        guard readable.isObj else { return nil }
        return justRSOf(readable).ctrl as? JustRSDefaultControllerImpl
    }

    var values: [JustValue] { [readable, writable, controller, transformer, transform, flush, cancel, finishPromise, pressureChanged] }

    override func trace(_ visit: JustVisitFn, _ context: UnsafeMutableRawPointer) {
        for value in values { justVisitValue(visit, context, value) }
    }

    override func release(_ h: JustHeapPtr) {
        let owned = values
        readable = .undefined; writable = .undefined; controller = .undefined
        transformer = .undefined; transform = .undefined; flush = .undefined; cancel = .undefined; finishPromise = .undefined
        pressureChanged = .undefined
        for value in owned { justFree(h, value) }
    }

    func changeBackpressure(_ h: JustHeapPtr, _ pressure: Bool) {
        guard backpressure != pressure, !finished else { return }
        let previous = pressureChanged
        pressureChanged = justStreamPromise(h)
        backpressure = pressure
        justStreamResolve(h, previous, .undefined)
        justFree(h, previous)
    }

    func finish(_ h: JustHeapPtr) {
        guard !finished else { return }
        finished = true
        let previous = pressureChanged
        pressureChanged = .undefined
        justStreamResolve(h, previous, .undefined)
        justFree(h, previous)
    }

    func clearAlgorithms(_ h: JustHeapPtr) {
        let callbacks = [transformer, transform, flush, cancel]
        transformer = .undefined
        transform = .undefined
        flush = .undefined
        cancel = .undefined
        for callback in callbacks { justFree(h, callback) }
    }

    func callTransformer(_ h: JustHeapPtr, _ callback: JustValue, _ arguments: [JustValue]) -> JustValue {
        // User callbacks can clear the transformer's algorithms while they run.
        let function = justDupped(callback)
        let receiver = justDupped(transformer)
        defer {
            justFree(h, function)
            justFree(h, receiver)
        }
        return justStreamPromiseCall(h, function, receiver, arguments)
    }

    func errorWritable(_ h: JustHeapPtr, _ error: JustValue) {
        clearAlgorithms(h)
        guard writable.isObj else { return }
        let stream = justStreamImpl(writable, JustWSImpl.self)
        if stream.state == .writable { justWSStartErroring(h, stream, error) }
    }

    func error(_ h: JustHeapPtr, _ error: JustValue) {
        if let readableController { justRSDCError(h, readableController, error) }
        errorWritable(h, error)
        finish(h)
    }

    func enqueue(_ h: JustHeapPtr, _ chunk: JustValue) -> Bool {
        guard let target = readableController, justRSDCCanCloseOrEnqueue(target) else {
            _ = justThrow(h, .typeError, "The readable side of the stream has been closed")
            return false
        }
        if !justRSDCEnqueue(h, target, chunk) {
            let reason = justStreamTakeError(h)
            error(h, reason)
            _ = justThrowValue(h, reason)
            return false
        }
        if justRSDCHasBackpressure(target) { changeBackpressure(h, true) }
        return true
    }

    func runTransform(_ h: JustHeapPtr, _ chunk: JustValue) -> JustValue {
        let target = justStreamImpl(writable, JustWSImpl.self)
        if target.state == .erroring || target.state == .errored {
            return justStreamRejected(h, target.storedError)
        }
        if let codec {
            return resolveCodecOutput(h, codec.transform(h, chunk))
        }
        if transform.isUndefined {
            if enqueue(h, chunk) { return justStreamResolved(h, .undefined) }
            return justStreamRejectedOwned(h, justStreamTakeError(h))
        }
        let transformed = callTransformer(h, transform, [chunk, controller])
        defer { justFree(h, transformed) }
        return justStreamThen(h, transformed, keep: [justStreamSelf(self)], nil, { h, reason in
            self.error(h, reason)
            return justThrowValue(h, justDupped(reason))
        })
    }

    func write(_ h: JustHeapPtr, _ chunk: JustValue) -> JustValue {
        if !backpressure || finished { return runTransform(h, chunk) }
        return justStreamThen(h, pressureChanged, keep: [justStreamSelf(self), chunk], { h, _ in
            self.runTransform(h, chunk)
        })
    }

    func resolveCodecOutput(_ h: JustHeapPtr, _ output: JustValue) -> JustValue {
        defer { justFree(h, output) }
        if !output.isException && (output.isUndefined || enqueue(h, output)) {
            return justStreamResolved(h, .undefined)
        }
        let reason = justStreamTakeError(h)
        error(h, reason)
        return justStreamRejectedOwned(h, reason)
    }

    func close(_ h: JustHeapPtr) -> JustValue {
        if finishPromise.isObj { return justDupped(finishPromise) }
        let output = justStreamPromise(h)
        finishPromise = justDupped(output)
        let flushed = codec.map { resolveCodecOutput(h, $0.flush(h)) }
            ?? callTransformer(h, flush, [controller])
        defer { justFree(h, flushed) }
        clearAlgorithms(h)
        justStreamUpon(h, flushed, keep: [justStreamSelf(self), output], { h, _ in
            self.finish(h)
            if let target = self.readableController, let stream = target.rs {
                if stream.state == .errored {
                    justStreamReject(h, output, stream.storedError)
                    return
                }
                justRSDCClose(h, target)
            }
            justStreamResolve(h, output, .undefined)
        }, { h, reason in
            if let target = self.readableController { justRSDCError(h, target, reason) }
            self.finish(h)
            justStreamReject(h, output, reason)
        })
        return output
    }

    func cancelStream(_ h: JustHeapPtr, _ reason: JustValue, fromReadable: Bool) -> JustValue {
        if finishPromise.isObj { return justDupped(finishPromise) }
        let output = justStreamPromise(h)
        finishPromise = justDupped(output)
        let cancelled = callTransformer(h, cancel, [reason])
        defer { justFree(h, cancelled) }
        clearAlgorithms(h)
        justStreamUpon(h, cancelled, keep: [justStreamSelf(self), output, reason], { h, _ in
            self.finish(h)
            if fromReadable {
                let stream = justStreamImpl(self.writable, JustWSImpl.self)
                if stream.state == .errored {
                    justStreamReject(h, output, stream.storedError)
                    return
                }
                self.errorWritable(h, reason)
            } else if let target = self.readableController {
                if let stream = target.rs, stream.state == .errored {
                    justStreamReject(h, output, stream.storedError)
                    return
                }
                justRSDCError(h, target, reason)
            }
            justStreamResolve(h, output, .undefined)
        }, { h, error in
            if fromReadable {
                self.errorWritable(h, error)
            } else if let target = self.readableController {
                justRSDCError(h, target, error)
            }
            self.finish(h)
            justStreamReject(h, output, error)
        })
        return output
    }
}

/// Both exposed wrappers keep the shared state cell alive.
nonisolated final class JustTransformWrapper: JustWrapperImpl {
    var stateValue: JustValue

    init(_ stateValue: JustValue) { self.stateValue = justDupped(stateValue) }

    var state: JustTransformState { justStreamImpl(stateValue, JustTransformState.self) }

    override func trace(_ visit: JustVisitFn, _ context: UnsafeMutableRawPointer) {
        justVisitValue(visit, context, stateValue)
    }

    override func release(_ h: JustHeapPtr) {
        let old = stateValue
        stateValue = .undefined
        justFree(h, old)
    }
}

nonisolated func justImpl_TransformStream_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ transformer: JustValue,
                                                      _ writableStrategy: JustIDLDict_QueuingStrategy,
                                                      _ readableStrategy: JustIDLDict_QueuingStrategy) -> JustValue {
    let state = JustTransformState()
    let cell = justStreamNewCell(h, state)
    if cell.isException { return cell }
    defer { justFree(h, cell) }

    var start = JustValue.undefined
    defer { justFree(h, start) }
    if transformer.isObj {
        guard let cancel = justStreamGetCallback(h, transformer, "cancel", "Transformer.cancel") else { return .exception }
        state.cancel = cancel
        guard let flush = justStreamGetCallback(h, transformer, "flush", "Transformer.flush") else { return .exception }
        state.flush = flush
        let readableType = justGet(h, transformer.objPtr, justStaticAtom(h, "readableType"))
        defer { justFree(h, readableType) }
        if readableType.isException { return readableType }
        guard let startCallback = justStreamGetCallback(h, transformer, "start", "Transformer.start") else { return .exception }
        start = startCallback
        guard let transform = justStreamGetCallback(h, transformer, "transform", "Transformer.transform") else { return .exception }
        state.transform = transform
        let writableType = justGet(h, transformer.objPtr, justStaticAtom(h, "writableType"))
        defer { justFree(h, writableType) }
        if writableType.isException { return writableType }
        if !readableType.isUndefined || !writableType.isUndefined {
            return justThrow(h, .rangeError, "The transformer specifies an unsupported readable or writable type")
        }
        state.transformer = justDupped(transformer)
    }

    return justBuildTransformStream(h, state, cell, "TransformStream", newTarget, start: start,
                                    writableStrategy: writableStrategy, readableStrategy: readableStrategy)
}

nonisolated func justBuildTransformStream(_ h: JustHeapPtr, _ state: JustTransformState, _ cell: JustValue,
                                         _ brand: StaticString, _ newTarget: JustValue, start: JustValue = .undefined,
                                         writableStrategy: JustIDLDict_QueuingStrategy = .init(),
                                         readableStrategy: JustIDLDict_QueuingStrategy = .init()) -> JustValue {
    guard let readableHWM = justStreamHWM(h, readableStrategy, 0),
          let writableHWM = justStreamHWM(h, writableStrategy, 1) else { return .exception }
    let readableSize = justStreamSizeFn(readableStrategy) ?? .undefined
    let writableSize = justStreamSizeFn(writableStrategy) ?? .undefined
    state.pressureChanged = justStreamPromise(h)
    let startup = justStreamPromise(h)
    defer { justFree(h, startup) }

    let (readable, reader) = justRSNew(h)
    if readable.isException { return readable }
    state.readable = readable
    let readableController = JustRSDefaultControllerImpl()
    let readableControl = justImplNewWrapper(h, "ReadableStreamDefaultController", readableController)
    if readableControl.isException { return readableControl }
    defer { justFree(h, readableControl) }

    let writer = JustWSImpl()
    let writable = justImplNewWrapper(h, "WritableStream", writer)
    if writable.isException { return writable }
    state.writable = writable
    let controller = justImplNewWrapper(h, "TransformStreamDefaultController", JustTransformWrapper(cell))
    if controller.isException { return controller }
    state.controller = controller
    let wrapper = justImplNewWrapper(h, brand, JustTransformWrapper(cell), newTarget: newTarget)
    if wrapper.isException { return wrapper }

    let source = JustStreamAlgo()
    source.keep.add(cell)
    source.pull = { h, _ in
        state.changeBackpressure(h, false)
        return state.finished ? justStreamResolved(h, .undefined) : justDupped(state.pressureChanged)
    }
    source.cancel = { h, reason in state.cancelStream(h, reason, fromReadable: true) }
    let sink = JustStreamAlgo()
    sink.keep.add(cell)
    sink.write = { h, chunk, _ in state.write(h, chunk) }
    sink.close = { h in state.close(h) }
    sink.abort = { h, reason in state.cancelStream(h, reason, fromReadable: false) }
    let readableReady = justRSSetUpDefaultController(h, reader, readableController, cv: readableControl,
                                                    start: { _, _ in justDupped(startup) }, algo: source,
                                                    hwm: readableHWM, sizeFn: readableSize)
    if !readableReady {
        sink.release(h)
        justFree(h, wrapper)
        return .exception
    }
    guard justWSSetUpController(h, writer, start: { _, _ in justDupped(startup) }, algo: sink,
                                hwm: writableHWM, sizeFn: writableSize) else {
        justFree(h, wrapper)
        return .exception
    }
    if let signal = writer.ctrl?.signalController, signal.isObj {
        justStreamImpl(signal, JustAbortSignalImpl.self).algorithms.append { [weak state] h in
            state?.finish(h)
        }
    }

    let initialized = start.isUndefined ? .undefined : justStreamCall(h, start, state.transformer, [controller])
    if initialized.isException {
        let reason = justStreamTakeError(h)
        justStreamReject(h, startup, reason)
        justFree(h, wrapper)
        return justThrowValue(h, reason)
    }
    justStreamResolve(h, startup, initialized)
    justFree(h, initialized)
    return wrapper
}

nonisolated func justImpl_TransformStream_get_readable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustTransformWrapper.self).state.readable)
}

nonisolated func justImpl_TransformStream_get_writable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustTransformWrapper.self).state.writable)
}

nonisolated func justImpl_TransformStreamDefaultController_get_desiredSize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double? {
    guard let controller = justImplOf(o, JustTransformWrapper.self).state.readableController else { return nil }
    return justRSDCDesiredSize(controller)
}

nonisolated func justImpl_TransformStreamDefaultController_enqueue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                   _ chunk: JustValue) {
    _ = justImplOf(o, JustTransformWrapper.self).state.enqueue(h, chunk)
}

nonisolated func justImpl_TransformStreamDefaultController_error(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                 _ reason: JustValue) {
    justImplOf(o, JustTransformWrapper.self).state.error(h, reason)
}

nonisolated func justImpl_TransformStreamDefaultController_terminate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let state = justImplOf(o, JustTransformWrapper.self).state
    if let controller = state.readableController { justRSDCClose(h, controller) }
    let error = justStreamTypeError(h, "The transform stream was terminated")
    state.errorWritable(h, error)
    state.finish(h)
    justFree(h, error)
}
