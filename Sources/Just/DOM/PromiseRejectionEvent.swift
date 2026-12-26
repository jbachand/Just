// HTML "Unhandled promise rejections": a microtask checkpoint queues notifications as tasks.
nonisolated final class JustPromiseRejectionEvent: JustEventImpl {
    private(set) var promise: JustValue
    private(set) var reason: JustValue

    init(promise: JustValue, reason: JustValue) {
        self.promise = justDupped(promise)
        self.reason = justDupped(reason)
    }

    override func release(_ h: JustHeapPtr) {
        justFree(h, promise)
        justFree(h, reason)
        promise = .undefined
        reason = .undefined
        super.release(h)
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, promise)
        justVisitValue(visit, ctx, reason)
    }
}

nonisolated func justImpl_PromiseRejectionEvent_constructor(
    _ h: JustHeapPtr, _ target: JustValue, _ type: JustValue, _ options: JustIDLDict_PromiseRejectionEventInit
) -> JustValue {
    let event = JustPromiseRejectionEvent(promise: options.promise, reason: options.reason)
    justEventInit(h, event, type: type, bubbles: options.bubbles, cancelable: options.cancelable,
                  composed: options.composed, trusted: false)
    return justImplNewWrapper(h, "PromiseRejectionEvent", event, newTarget: target)
}

nonisolated func justImpl_PromiseRejectionEvent_get_promise(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justDupped(justImplOf(object, JustPromiseRejectionEvent.self).promise)
}

nonisolated func justImpl_PromiseRejectionEvent_get_reason(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justDupped(justImplOf(object, JustPromiseRejectionEvent.self).reason)
}

nonisolated final class JustPromiseRejectionTask {
    let token: UInt32
    let promises: [JustValue]
    let handled: Bool

    // Values are owned until the queue dispatches or discards the task.
    init(token: UInt32, promises: [JustValue], handled: Bool) {
        self.token = token
        self.promises = promises
        self.handled = handled
    }
}

nonisolated private let justPromiseRejectionTaskKind: UInt16 = 24

/// Why a rejection was sent to the embedder's native console.
nonisolated public enum JustPromiseRejectionDiagnostic: Sendable, Equatable {
    case unhandled
    case mutedScript
    case unattributed
}

nonisolated extension JustRuntime {
    /// Installs HTML rejection events in this runtime's Window and Worker realms. The reporter receives
    /// a native diagnostic after a trusted, uncanceled event or a rejection that cannot be shared with page code.
    public func installPromiseRejectionEvents(report: @escaping (String, JustPromiseRejectionDiagnostic) -> Void) {
        precondition(!isTornDown, "JustRuntime.installPromiseRejectionEvents after teardown")
        browserRejectionReport = report
        refreshPromiseRejectionHook()
        heap.pointee.rejectionCheckpoint = { _, owner in
            guard let owner else { return }
            Unmanaged<JustRuntime>.fromOpaque(owner).takeUnretainedValue().queuePromiseRejectionNotifications()
        }
        justSetTaskHandler(heap, kind: justPromiseRejectionTaskKind, { hp, _, payload, run in
            guard let payload else { return }
            let h = justHeap(hp)
            let task = Unmanaged<JustPromiseRejectionTask>.fromOpaque(payload).takeRetainedValue()
            defer { for promise in task.promises { justFree(h, promise) } }
            guard run, let owner = h.pointee.rejectionOpaque else { return }
            Unmanaged<JustRuntime>.fromOpaque(owner).takeUnretainedValue().dispatchPromiseRejectionTask(task)
        })
    }

    func trackBrowserPromiseRejection(_ promise: JustValue, handled: Bool) {
        guard browserRejectionReport != nil, let realm = justBrowserRejectionRealm(heap) else { return }
        let record = justPromiseRecord(promise.objPtr)
        if handled {
            let script = justPromiseRejectionScriptStatus(heap)
            let token = record.pointee.reportedRejection
            record.pointee.reportedRejection = 0
            guard script != .muted, token != 0,
                  token == justHostStateIfAny(realm)?.promiseRejectionToken else { return }
            postPromiseRejectionTask(token, promises: [justDupped(promise)], handled: true)
            return
        }

        let state = justHostState(realm)
        if state.promiseRejectionToken == 0 {
            browserRejectionRealmSerial += 1
            state.promiseRejectionToken = (browserRejectionRealmSerial << 8) | UInt32(realm.pointee.index)
        }
        browserRejections[state.promiseRejectionToken, default: []].append(justDupped(promise))
    }

    func discardPromiseRejectionNotifications() {
        for promises in browserRejections.values {
            for promise in promises { justFree(heap, promise) }
        }
        browserRejections.removeAll()
        browserRejectionReport = nil
        heap.pointee.rejectionCheckpoint = nil
    }

    private func queuePromiseRejectionNotifications() {
        guard !browserRejections.isEmpty else { return }
        let pending = browserRejections
        browserRejections.removeAll(keepingCapacity: true)
        for token in pending.keys.sorted() {
            guard let promises = pending[token] else { continue }
            postPromiseRejectionTask(token, promises: promises, handled: false)
        }
    }

    private func postPromiseRejectionTask(_ token: UInt32, promises: [JustValue], handled: Bool) {
        let task = JustPromiseRejectionTask(token: token, promises: promises, handled: handled)
        justPostTask(heap, kind: justPromiseRejectionTaskKind, payload: Unmanaged.passRetained(task).toOpaque())
    }

    private func dispatchPromiseRejectionTask(_ task: JustPromiseRejectionTask) {
        let h = heap
        let index = Int(UInt8(truncatingIfNeeded: task.token))
        guard let realm = h.pointee.realms[index], let state = justHostStateIfAny(realm),
              state.promiseRejectionToken == task.token, state.window?.retiredFrameDocument != true else { return }
        let saved = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, saved) }
        let target = JustValue.obj(realm.pointee.global)
        let type = justNewString(h, task.handled ? "rejectionhandled" : "unhandledrejection")
        defer { justFree(h, type) }

        for promise in task.promises {
            let record = justPromiseRecord(promise.objPtr)
            if !task.handled && record.pointee.isHandled { continue }
            let reason = record.pointee.result
            if justRejectionDebug, !task.handled {
                justDebugRejection(h, reason, String(describing: JustRejectionScriptStatus(rawValue: record.pointee.rejectionScript) ?? .unattributed))
            }
            if !task.handled {
                switch JustRejectionScriptStatus(rawValue: record.pointee.rejectionScript) ?? .unattributed {
                case .muted:
                    browserRejectionReport?(justRejectionDiagnosticText(reason), .mutedScript)
                    continue
                case .unattributed:
                    browserRejectionReport?(justRejectionDiagnosticText(reason), .unattributed)
                    continue
                case .unmuted: break
                }
            }
            let event = JustPromiseRejectionEvent(promise: promise, reason: reason)
            justEventInit(h, event, type: type, bubbles: false, cancelable: !task.handled, trusted: true)
            let wrapper = justImplNewWrapper(h, "PromiseRejectionEvent", event)
            if wrapper.isException { return }
            let dispatch = justEventDispatch(h, target: target, event: wrapper, event)
            justFree(h, wrapper)
            if justLoopTerminated(h) { return }
            if !task.handled {
                if dispatch == true { browserRejectionReport?(justRejectionDiagnosticText(reason), .unhandled) }
                // Keeping this flag on the promise gives the outstanding set weak lifetime.
                if !record.pointee.isHandled { record.pointee.reportedRejection = task.token }
            }
        }
    }
}

nonisolated private func justBrowserRejectionRealm(_ h: JustHeapPtr) -> JustRealmPtr? {
    let realm = h.pointee.realm
    guard let state = justHostStateIfAny(realm), state.window?.retiredFrameDocument != true,
          state.window != nil || state.page?.document != nil || state.workers?.scope != nil else { return nil }
    return realm
}

// Native diagnostics must not run a reason's getters, proxies, or conversion methods.
nonisolated private func justRejectionDiagnosticText(_ reason: JustValue) -> String {
    guard reason.isObj, reason.objPtr.pointee.classID == JustClass.error.rawValue else { return justDisplay(reason) }
    let error = reason.objPtr
    let name = justErrorTypeName(JustErrorType(rawValue: UInt8(truncatingIfNeeded: error.pointee.u32)) ?? .error)
    let shape = error.pointee.shape
    let slot = justShapeFind(shape, JA.message)
    guard slot >= 0, UInt32(justShapePropFlags(shape, slot)) & JP.kindMask == JP.kindData else { return name }
    let message = justSlot(error, Int(slot)).pointee
    return message.isString ? name + ": " + justStringCellToSwift(message.strPtr) : name
}

nonisolated enum JustRejectionScriptStatus: UInt8 {
    case unattributed, unmuted, muted
}

nonisolated func justRejectionCallbackStatus(_ callback: JustValue) -> JustRejectionScriptStatus {
    guard callback.isObj, callback.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue else {
        return .unattributed
    }
    let info = justFnCode(callback.objPtr).pointee.info
    if justIsMutedScript(info) { return .muted }
    return info.source == nil ? .unattributed : .unmuted
}

nonisolated private func justIsMutedScript(_ info: JustFunctionInfo) -> Bool {
    info.flags & JustFnFlags.mutedErrors != 0 || (info.source?.pointee.flags ?? 0) & JustSourceFlags.mutedErrors != 0
}

nonisolated func justPromiseRejectionScriptStatus(_ h: JustHeapPtr) -> JustRejectionScriptStatus {
    guard let top = h.pointee.vmFP, top > h.pointee.frames else { return .unattributed }
    var frame = top
    let hasSource = (top - 1).pointee.code.pointee.info.source != nil
    while frame > h.pointee.frames {
        frame -= 1
        let info = frame.pointee.code.pointee.info
        if justIsMutedScript(info) { return .muted }
    }
    return hasSource ? .unmuted : .unattributed
}

nonisolated func justSetClassicScriptMuted(_ code: UnsafeMutablePointer<JustCode>) {
    if let source = code.pointee.info.source {
        source.pointee.flags |= JustSourceFlags.mutedErrors
    } else {
        // The transitional prototype compiler does not keep a shared source.
        code.pointee.info.flags |= JustFnFlags.mutedErrors
        for index in 0..<Int(code.pointee.childCount) {
            if let child = code.pointee.children[index] { justSetClassicScriptMuted(child) }
        }
    }
}
