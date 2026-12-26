// HTML cross-document messaging between the windows of one frame tree, same-origin or not.

private nonisolated struct JustWindowMessageEndpoint {
    let realm: UInt8
    let identity: ObjectIdentifier
    let origin: String
    let top: UInt8

    init(_ h: JustHeapPtr, realm: JustRealmPtr) {
        let window = justHostWindow(realm)
        self.realm = realm.pointee.index
        identity = ObjectIdentifier(window)
        // A sandboxed frame's opaque origin is "null" (FrameElements configureCrossOriginFrame(opaqueOrigin:)).
        origin = window.opaqueOrigin && !justFrameOpaqueOriginLegacy ? "null"
            : window.frameEmbedding?.cookieURL.flatMap { WHATWGURL.parse($0)?.origin } ?? window.current.origin
        top = window.frameEmbedding?.top ?? self.realm
    }

    func resolve(_ h: JustHeapPtr) -> JustRealmPtr? {
        guard let r = h.pointee.realms[Int(realm)], let window = justHostStateIfAny(r)?.window,
              ObjectIdentifier(window) == identity, !window.retiredFrameDocument,
              JustWindowMessageEndpoint(h, realm: r).origin == origin else { return nil }
        return r
    }
}

private nonisolated enum JustWindowMessageTarget {
    case any
    case incumbent
    case origin(String)
}

private nonisolated final class JustWindowMessageTask {
    let source: JustWindowMessageEndpoint
    let target: JustWindowMessageEndpoint
    let filter: JustWindowMessageTarget
    let data: JustSerialized

    init(source: JustWindowMessageEndpoint, target: JustWindowMessageEndpoint,
         filter: JustWindowMessageTarget, data: JustSerialized) {
        self.source = source
        self.target = target
        self.filter = filter
        self.data = data
    }

    func deliver(_ h: JustHeapPtr) {
        guard let sourceRealm = source.resolve(h), let targetRealm = target.resolve(h),
              justWindowMessageCanReach(h, source, target, sourceRealm, targetRealm) else { return }
        switch filter {
        case .any: break
        case .incumbent:
            guard justRealmsShareOrigin(h, sourceRealm, targetRealm) else { return }
        case .origin(let required):
            guard required != "null", target.origin == required else { return }
        }
        let saved = h.pointee.realm
        let savedIndex = saved.pointee.index
        if targetRealm != saved { justEnterRealm(h, targetRealm) }
        defer {
            if h.pointee.realm != saved, h.pointee.realms[Int(savedIndex)] == saved { justEnterRealm(h, saved) }
        }
        let sourceValue = justWindowReference(h, viewer: targetRealm, target: sourceRealm)
        defer { justFree(h, sourceValue) }
        guard let (event, impl) = justMakeDeliveredMessageEvent(h, data, origin: source.origin, source: sourceValue)
        else { return }
        justEventDispatch(h, target: .obj(targetRealm.pointee.global), event: event, impl)
        justFree(h, event)
    }
}

/// Confirm that the embedder still admits the active frame and every ancestor in its original tree.
private nonisolated func justWindowMessageConnected(_ h: JustHeapPtr, _ initial: JustRealmPtr, top: UInt8) -> Bool {
    var realm = initial
    for _ in 0..<256 {
        let window = justHostWindow(realm)
        guard !window.retiredFrameDocument else { return false }
        if window.frameEmbedding == nil { return realm.pointee.index == top }
        guard let frame = justActiveFrameEmbedding(h, realm.pointee.global), let element = frame.element,
              let parent = h.pointee.realms[Int(frame.parent)],
              let host = justHostStateIfAny(parent)?.page?.frameHost,
              let active = frame.crossOrigin ? host.crossOriginContext(for: element) : host.sameOriginContext(for: element),
              active.h == h, active.realm == realm else { return false }
        realm = parent
    }
    return false
}

private nonisolated func justWindowMessageCanReach(_ h: JustHeapPtr, _ source: JustWindowMessageEndpoint,
                                                   _ target: JustWindowMessageEndpoint, _ sourceRealm: JustRealmPtr,
                                                   _ targetRealm: JustRealmPtr) -> Bool {
    guard source.top == target.top, justWindowMessageConnected(h, sourceRealm, top: source.top) else { return false }
    if sourceRealm == targetRealm { return true }
    return justWindowMessageConnected(h, targetRealm, top: target.top)
}

private nonisolated let justWindowMessageTaskKind: UInt16 = 0x1903

private nonisolated let justWindowMessageHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let task = Unmanaged<JustWindowMessageTask>.fromOpaque(payload).takeRetainedValue()
    if run { task.deliver(justHeap(hp)) }
}

private nonisolated func justWindowPostMessage(_ h: JustHeapPtr, _ target: UnsafeMutablePointer<JustObject>,
                                               _ message: JustValue, _ origin: JustValue, _ transfer: JustValueList) {
    let targetOrigin = justToSwiftString(h, origin) ?? "/"
    let filter: JustWindowMessageTarget
    switch targetOrigin {
    case "*": filter = .any
    case "/": filter = .incumbent
    default:
        guard let parsed = WHATWGURL.parse(targetOrigin) else {
            _ = justThrowDOMException(h, "SyntaxError")
            return
        }
        filter = .origin(parsed.origin)
    }

    // A cross-realm native call may already be in the destination realm. The most recent JS
    // frame belongs to the caller, with its global in the this slot for a top-level script.
    var incumbent = h.pointee.realm.pointee.index
    if let top = h.pointee.vmFP, top > h.pointee.frames {
        let frame = (top - 1).pointee
        if let function = frame.fn { incumbent = function.pointee.realm }
        else if frame.thisV.isObj { incumbent = frame.thisV.objPtr.pointee.realm }
    }
    guard let sourceRealm = h.pointee.realms[Int(incumbent)],
          let targetRealm = h.pointee.realms[Int(target.pointee.realm)] else { return }
    let source = JustWindowMessageEndpoint(h, realm: sourceRealm)
    let destination = JustWindowMessageEndpoint(h, realm: targetRealm)
    guard justWindowMessageCanReach(h, source, destination, sourceRealm, targetRealm),
          let data = justSerializeForMessage(h, message, transfer: UnsafeBufferPointer(start: transfer.ptr, count: Int(transfer.count)))
    else { return }
    let task = JustWindowMessageTask(source: source, target: destination, filter: filter, data: data)
    let q = justTaskQ(h)
    if Int(justWindowMessageTaskKind) >= q.pointee.handlerCap
        || q.pointee.handlers.unsafelyUnwrapped[Int(justWindowMessageTaskKind)] == nil {
        justSetTaskHandler(h, kind: justWindowMessageTaskKind, justWindowMessageHandler)
    }
    justPostTask(h, kind: justWindowMessageTaskKind, payload: Unmanaged.passRetained(task).toOpaque())
}

nonisolated func justImpl_Window_postMessage_0(_ h: JustHeapPtr, _ window: UnsafeMutablePointer<JustObject>,
                                              _ message: JustValue, _ origin: JustValue, _ transfer: JustValueList) {
    justWindowPostMessage(h, window, message, origin, transfer)
}

nonisolated func justImpl_Window_postMessage_1(_ h: JustHeapPtr, _ window: UnsafeMutablePointer<JustObject>,
                                              _ message: JustValue, _ options: JustIDLDict_WindowPostMessageOptions) {
    justWindowPostMessage(h, window, message, options.targetOrigin, options.transfer)
}
