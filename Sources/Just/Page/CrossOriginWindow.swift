// Page/CrossOriginWindow.swift: what script sees of a window of another origin (HTML §7.2.1, the cross-origin branches
// of WindowProxy and Location), and the same-origin test between the realms of one frame tree.
//
// Realms of one runtime are otherwise mutually reachable, so a cross-origin window is never handed out as its global.
// Script gets a view: an exotic object per (viewer realm, window) that answers only the HTML allow-list
// (window self location close closed focus blur frames length top opener parent postMessage) and throws a SecurityError
// for everything else. A view names its window by the frame element, not by the realm, so it keeps its identity and
// follows the frame across navigations, as a WindowProxy does.

import Foundation

// MARK: - Origins

/// The realm whose origin `r` has: about:blank / srcdoc and other same-origin embeddings lead to their embedder, a
/// top-level window and a cross-origin frame are their own.
private nonisolated func justOriginRoot(_ h: JustHeapPtr, _ r: JustRealmPtr) -> JustRealmPtr {
    var realm = r
    for _ in 0..<256 {
        guard let embedding = justHostWindow(realm).frameEmbedding, !embedding.crossOrigin,
              let parent = h.pointee.realms[Int(embedding.parent)] else { return realm }
        realm = parent
    }
    return realm
}

nonisolated func justRealmsShareOrigin(_ h: JustHeapPtr, _ a: JustRealmPtr, _ b: JustRealmPtr) -> Bool {
    if a == b { return true }
    let first = justOriginRoot(h, a), second = justOriginRoot(h, b)
    if first == second { return true }
    let origin = justHostWindow(first).origin
    return origin != "null" && origin == justHostWindow(second).origin
}

/// `window.origin`: the serialized origin of the realm's document.
nonisolated func justRealmOrigin(_ h: JustHeapPtr, _ r: JustRealmPtr) -> String {
    justHostWindow(justOriginRoot(h, r)).origin
}

nonisolated func justImpl_Window_get_origin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justRealmOrigin(h, h.pointee.realms[Int(o.pointee.realm)] ?? h.pointee.realm))
}

// MARK: - Views

private nonisolated final class JustCrossOriginView: JustWrapperImpl {
    enum Kind { case window, location }
    let kind: Kind
    /// The frame whose window this is; nil: the top-level window.
    weak var element: (any JustHostNode)?
    let isTop: Bool
    let top: UInt8
    private var location = JustValue.undefined   // owned

    init(_ kind: Kind, element: (any JustHostNode)?, top: UInt8) {
        self.kind = kind
        self.element = element
        isTop = element == nil
        self.top = top
    }

    override func release(_ h: JustHeapPtr) {
        let v = location
        location = .undefined
        justFree(h, v)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, location) }

    /// The realm now shown in the window; nil when the frame is gone or runs no script.
    func realm(_ h: JustHeapPtr) -> JustRealmPtr? {
        if isTop { return h.pointee.realms[Int(top)] }
        guard let element, let embedder = embedder(h), let host = justHostStateIfAny(embedder)?.page?.frameHost,
              let context = host.crossOriginContext(for: element) ?? host.sameOriginContext(for: element),
              context.h == h, !context.runtime.isTornDown else { return nil }
        return context.realm
    }

    /// The realm of the document holding the frame element; nil once the element left it.
    func embedder(_ h: JustHeapPtr) -> JustRealmPtr? {
        guard let element, let document = justDOMDocumentOf(element), justDOMRoot(element) === document else { return nil }
        return justDOMEventRealm(h, for: document)
    }

    func locationView(_ h: JustHeapPtr) -> JustValue {
        if location.isUndefined {
            location = justNewCrossOriginView(h, JustCrossOriginView(.location, element: element, top: top))
        }
        return justDupped(location)
    }
}

/// Per-realm: the view class, its functions, and the live views by window.
nonisolated final class JustCrossOriginViews {
    fileprivate var cls: UInt16 = 0
    fileprivate var functions: [String: JustValue] = [:]   // owned
    fileprivate var views: [JustValue] = []                // owned

    func release(_ h: JustHeapPtr) {
        let values = Array(functions.values) + views
        functions = [:]
        views = []
        for v in values { justFree(h, v) }
    }
}

private nonisolated func justCrossOriginImpl(_ o: UnsafeMutablePointer<JustObject>) -> JustCrossOriginView {
    justImplOf(o, JustCrossOriginView.self)
}

private nonisolated func justNewCrossOriginView(_ h: JustHeapPtr, _ impl: JustCrossOriginView) -> JustValue {
    let state = justHostWindow(h.pointee.realm).crossOriginViews
    if state.cls == 0 {
        let ops = UnsafeMutablePointer(mutating: justMakeHostExotic(h, JustHostPropertyHooks()))
        ops.pointee = justCrossOriginOps
        var info = JustClassInfo()
        info.name = justStaticAtom(h, "Object")
        info.flags = [.host, .hasPayload]
        info.finalize = justImplFinalize
        info.trace = justImplTrace
        info.exotic = UnsafePointer(ops)
        state.cls = justRegisterHostClass(h, info)
    }
    let v = justNewHostObject(h, class: state.cls, proto: nil,
                              payload: Unmanaged.passRetained(impl as AnyObject).toOpaque(), word: 0)
    impl.obj = v.objPtr
    return v
}

/// The current realm's view of the window of `element` (nil: the top-level window). Owned.
nonisolated func justCrossOriginWindowView(_ h: JustHeapPtr, element: (any JustHostNode)?, top: UInt8) -> JustValue {
    let state = justHostWindow(h.pointee.realm).crossOriginViews
    var gone: [JustValue] = []
    var found = JustValue.undefined
    state.views.removeAll { v in
        let impl = justCrossOriginImpl(v.objPtr)
        if !impl.isTop && impl.element == nil { gone.append(v); return true }
        if impl.isTop ? element == nil : (element != nil && impl.element === element) { found = v }
        return false
    }
    for v in gone { justFree(h, v) }
    if !found.isUndefined { return justDupped(found) }
    let view = justNewCrossOriginView(h, JustCrossOriginView(.window, element: element, top: top))
    state.views.append(justDupped(view))
    return view
}

/// The window of realm `target` as script in realm `viewer` may hold it: the global, or a cross-origin view. Owned.
nonisolated func justWindowReference(_ h: JustHeapPtr, viewer: JustRealmPtr, target: JustRealmPtr) -> JustValue {
    if justRealmsShareOrigin(h, viewer, target) { return justDupped(.obj(target.pointee.global)) }
    let embedding = justHostWindow(target).frameEmbedding
    return justInRealm(h, viewer) {
        justCrossOriginWindowView(h, element: embedding?.element, top: embedding?.top ?? target.pointee.index)
    }
}

nonisolated func justInRealm<T>(_ h: JustHeapPtr, _ realm: JustRealmPtr, _ body: () -> T) -> T {
    let previous = h.pointee.realm
    if realm != previous { justEnterRealm(h, realm) }
    defer { if realm != previous { justEnterRealm(h, previous) } }
    return body()
}

// MARK: - Members

private nonisolated let justCrossOriginWindowNames = [
    "window", "self", "location", "close", "closed", "focus", "blur", "frames", "length", "top", "opener", "parent", "postMessage",
]
private nonisolated let justCrossOriginLocationNames = ["href", "replace"]

@discardableResult
private nonisolated func justCrossOriginRefuse(_ h: JustHeapPtr) -> Int32 {
    _ = justThrowDOMException(h, "SecurityError", "Blocked a frame with origin \"\(justRealmOrigin(h, h.pointee.realm))\" "
        + "from accessing a cross-origin frame. Protocols, domains, and ports must match.")
    return -1
}

/// The property name; nil for a symbol.
private nonisolated func justCrossOriginName(_ h: JustHeapPtr, _ a: JustAtom) -> String? {
    guard justAtomIsIndex(a) || justAtomKind(h, a) == .string else { return nil }
    let v = justAtomToValue(h, a)
    defer { justFree(h, v) }
    return justToSwiftString(h, v)
}

/// The member's value (owned); nil: not on the allow-list.
private nonisolated func justCrossOriginMember(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: String) -> JustValue? {
    let view = justCrossOriginImpl(o)
    let viewer = h.pointee.realm
    func reference(_ realm: JustRealmPtr?) -> JustValue {
        realm.map { justWindowReference(h, viewer: viewer, target: $0) } ?? .null
    }
    if view.kind == .location {
        switch name {
        case "href": return .undefined        // a setter only
        case "replace": return justCrossOriginFunction(h, name)
        default: return nil
        }
    }
    // Indexed child windows (HTML CrossOriginGetOwnPropertyHelper step 2; Page/WindowChildFrames.swift).
    if !justWindowIndexedFramesLegacy, let i = UInt32(name), String(i) == name {
        guard let realm = view.realm(h) else { return nil }
        let v = justWindowIndexedFrame(h, realm, i)
        return v.isUninitialized ? nil : v
    }
    switch name {
    case "window", "self", "frames": return justDupped(.obj(o))
    case "location": return view.locationView(h)
    case "closed": return .bool(!view.isTop && view.embedder(h) == nil)
    case "length": return .int(view.realm(h).map { Int32(justWindowChildFrameElements(h, $0).count) } ?? 0)
    case "opener": return .null
    case "top": return reference(h.pointee.realms[Int(view.top)])
    case "parent": return view.isTop ? justDupped(.obj(o)) : reference(view.embedder(h))
    case "close", "focus", "blur", "postMessage": return justCrossOriginFunction(h, name)
    default: return nil
    }
}

private nonisolated func justCrossOriginFunction(_ h: JustHeapPtr, _ name: String) -> JustValue {
    let state = justHostWindow(h.pointee.realm).crossOriginViews
    if let f = state.functions[name] { return justDupped(f) }
    let f: JustValue
    switch name {
    case "postMessage": f = justNewNative(h, justCrossOriginPostMessage, name: justStaticAtom(h, "postMessage"), length: 1)
    case "replace": f = justNewNative(h, justCrossOriginReplace, name: justStaticAtom(h, "replace"), length: 1)
    case "close": f = justNewNative(h, justCrossOriginNoEffect, name: justStaticAtom(h, "close"), length: 0)
    case "focus": f = justNewNative(h, justCrossOriginNoEffect, name: justStaticAtom(h, "focus"), length: 0)
    default: f = justNewNative(h, justCrossOriginNoEffect, name: justStaticAtom(h, "blur"), length: 0)
    }
    state.functions[name] = justDupped(f)
    return f
}

private nonisolated func justCrossOriginThis(_ h: JustHeapPtr, _ this: UInt64, _ kind: JustCrossOriginView.Kind) -> JustCrossOriginView? {
    let v = JustValue(bits: this)
    guard v.isObj, h.pointee.classes[Int(v.objPtr.pointee.classID)].finalize != nil, justHostPayload(v.objPtr) != nil,
          justIsCrossOriginView(h, v.objPtr) else { return nil }
    let view = justCrossOriginImpl(v.objPtr)
    return view.kind == kind ? view : nil
}

private nonisolated func justIsCrossOriginView(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    guard let realm = h.pointee.realms[Int(o.pointee.realm)], let window = justHostStateIfAny(realm)?.window else { return false }
    return window.crossOriginViews.cls != 0 && window.crossOriginViews.cls == o.pointee.classID
}

/// Forwards to Window.postMessage on the target's global; a frame that runs no script receives nothing.
private nonisolated let justCrossOriginPostMessage: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let view = justCrossOriginThis(h, this, .window) else { return justIDLThrowThis(h, "Window", "postMessage") }
    guard let realm = view.realm(h) else { return JustValue.undefined.bits }
    return justIDL_Window_postMessage(hp, JustValue.obj(realm.pointee.global).bits, argv, argc, callee)
}
private nonisolated let justCrossOriginReplace: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let view = justCrossOriginThis(h, this, .location) else { return justIDLThrowThis(h, "Location", "replace") }
    if justArgc(argc) < 1 { return justIDLThrowNotEnoughArgs(h) }
    return justCrossOriginNavigate(h, view, justArg(argv, argc, 0), .replace) ? JustValue.undefined.bits : JustValue.exception.bits
}
private nonisolated let justCrossOriginNoEffect: JustNativeFn = { _, _, _, _, _ in JustValue.undefined.bits }

/// Navigates the window behind a view. false: an exception is pending.
private nonisolated func justCrossOriginNavigate(_ h: JustHeapPtr, _ view: JustCrossOriginView, _ value: JustValue,
                                                 _ kind: JustNavigationKind) -> Bool {
    let text = justToString(h, justDupped(value))
    if text.isException { return false }
    defer { justFree(h, text) }
    let viewer = justHostWindow(h.pointee.realm)
    guard let url = WHATWGURL.parse(justToSwiftString(h, text) ?? "", base: viewer.current) else {
        _ = justThrowDOMException(h, "SyntaxError", "The string did not match the expected pattern.")
        return false
    }
    // A javascript: URL would run in the other origin.
    guard url.scheme != "javascript" else { return justCrossOriginRefuse(h) > 0 }
    let holder = view.isTop ? h.pointee.realms[Int(view.top)] : view.embedder(h)
    guard let holder, let host = justHostStateIfAny(holder)?.page?.frameHost else { return true }
    host.navigateCrossOriginWindow(view.element, to: url.href, kind: kind, from: viewer.context)
    return true
}

// MARK: - Internal methods

private nonisolated func justCrossOriginObject(_ op: UnsafeMutableRawPointer) -> UnsafeMutablePointer<JustObject> {
    op.assumingMemoryBound(to: JustObject.self)
}

private nonisolated let justCrossOriginOps: JustExoticOps = {
    var ops = JustExoticOps()
    ops.getOwnProperty = { hp, op, a, out in
        let h = justHeap(hp), o = justCrossOriginObject(op)
        var value = JustValue.undefined
        if let name = justCrossOriginName(h, a) {
            if let member = justCrossOriginMember(h, o, name) { value = member }
            else if name != "then" { return justCrossOriginRefuse(h) }
        } else if a != JA.symToStringTag && a != JA.symHasInstance && a != JA.symIsConcatSpreadable {
            return justCrossOriginRefuse(h)
        }
        if value.isException { return -1 }
        guard let out = out?.assumingMemoryBound(to: JustPropDesc.self) else { justFree(h, value); return 1 }
        out.pointee = JustPropDesc(value: value, getter: .undefined, setter: .undefined,
                                   flags: JP.configurable | JP.hasConfigurable | JP.hasWritable | JP.hasEnumerable | JP.hasValue)
        return 1
    }
    ops.defineOwnProperty = { hp, _, _, _, _ in justCrossOriginRefuse(justHeap(hp)) }
    ops.delete = { hp, _, _ in justCrossOriginRefuse(justHeap(hp)) }
    ops.set = { hp, op, a, v, _, _ in
        let h = justHeap(hp), value = JustValue(bits: v)
        defer { justFree(h, value) }
        let view = justCrossOriginImpl(justCrossOriginObject(op))
        guard justCrossOriginName(h, a) == (view.kind == .window ? "location" : "href") else { return justCrossOriginRefuse(h) }
        return justCrossOriginNavigate(h, view, value, .assign) ? 1 : -1
    }
    ops.ownKeys = { hp, op, out in
        let h = justHeap(hp), list = out.assumingMemoryBound(to: JustValueList.self)
        let view = justCrossOriginImpl(justCrossOriginObject(op))
        let names = view.kind == .window ? justCrossOriginWindowNames : justCrossOriginLocationNames
        // HTML CrossOriginOwnPropertyKeys: the indices of the child windows first.
        if view.kind == .window, !justWindowIndexedFramesLegacy, let realm = view.realm(h) {
            let n = justWindowChildFrameElements(h, realm).count
            for i in 0..<n { justListAppend(h, &list.pointee, justNewString(h, String(i))) }
        }
        for name in names + ["then"] { justListAppend(h, &list.pointee, justNewString(h, name)) }
        for symbol in [JA.symToStringTag, JA.symHasInstance, JA.symIsConcatSpreadable] {
            justListAppend(h, &list.pointee, justAtomToValue(h, symbol))
        }
        return 1
    }
    ops.getPrototypeOf = { _, _ in JustValue.null.bits }
    ops.setPrototypeOf = { _, _, proto in proto == JustValue.null.bits ? 1 : 0 }
    ops.isExtensible = { _, _ in 1 }
    ops.preventExtensions = { _, _ in 0 }
    return ops
}()
