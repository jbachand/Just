// WindowNamedProperties.swift — HTML "named access on the Window object" (HTML 7.2.3.1, WindowProperties).
//
// The window's prototype chain is global -> Window.prototype -> WindowProperties -> EventTarget.prototype, as in
// WebKit (`Object.getPrototypeOf(Window.prototype)` is "[object WindowProperties]"). The WindowProperties object is a
// host exotic whose named getter answers the window's supported property names: the target name of each child
// navigable (an iframe / frame `name` -> its contentWindow), `name` on embed / form / img / object, and every `id` in
// the document tree. One element -> that element; several -> a live HTMLCollection of them. Own properties of the global
// and of Window.prototype shadow the names (they come first on the chain); named properties are not enumerable.
// Writes go to the global (ordinary [[Set]] over a writable data property defines on the receiver); defining or
// deleting on the WindowProperties object itself is refused.
//
// The name table is built by one walk of the document and kept until the page's DOM version moves.
// `JUST_WINDOW_NAMED_LEGACY=1` = no WindowProperties object (no named access), `JUST_WINDOW_NAMED_DEBUG=1` prints
// each table rebuild.

import Foundation

nonisolated let justWindowNamedLegacy = ProcessInfo.processInfo.environment["JUST_WINDOW_NAMED_LEGACY"] == "1"
nonisolated let justWindowNamedDebug = ProcessInfo.processInfo.environment["JUST_WINDOW_NAMED_DEBUG"] == "1"

/// Per realm (on its `JustDOMPage`): the WindowProperties object's class and the cached name table.
nonisolated final class JustWindowNamedState {
    var installed = false
    var version: UInt64 = 0
    /// Supported property names in tree order (first occurrence).
    var order: [String] = []
    /// name -> named elements in tree order.
    var elements: [String: [JustHostNode]] = [:]
    /// Target names of child navigables (iframe / frame with a `name`) -> the first container.
    var navigables: [String: JustHostNode] = [:]

    func clear() { order = []; elements = [:]; navigables = [:]; version = 0 }
}

/// The tags whose `name` makes them a named object of the window (HTML: embed, form, img, object).
nonisolated private let justWindowNamedTags: Set<String> = ["embed", "form", "img", "object"]

/// Whether `n` is a named object of the window for `name` (the HTMLCollection filter).
nonisolated func justWindowIsNamedObject(_ n: JustHostNode, _ name: String) -> Bool {
    guard n.justKind == .element, !name.isEmpty else { return false }
    if justDOMAttr(n, "id") == name { return true }
    return justDOMIsHTML(n) && justWindowNamedTags.contains(n.justLocalName) && justDOMAttr(n, "name") == name
}

nonisolated private func justWindowNamedRefresh(_ st: JustWindowNamedState, _ page: JustDOMPage, _ document: JustHostNode) {
    if st.version == page.version && st.version != 0 { return }
    st.order.removeAll(keepingCapacity: true)
    st.elements.removeAll(keepingCapacity: true)
    st.navigables.removeAll(keepingCapacity: true)
    st.version = page.version
    var count = 0
    justDOMForEachDescendant(document) { n in
        guard n.justKind == .element else { return }
        count += 1
        let html = justDOMIsHTML(n)
        let tag = n.justLocalName
        if html, tag == "iframe" || tag == "frame", let nm = justDOMAttr(n, "name"), !nm.isEmpty, st.navigables[nm] == nil {
            st.navigables[nm] = n
            if st.elements[nm] == nil { st.order.append(nm); st.elements[nm] = [] }
        }
        var idName: String? = nil
        if let id = justDOMAttr(n, "id"), !id.isEmpty {
            idName = id
            if st.elements[id] == nil { st.order.append(id); st.elements[id] = [n] } else { st.elements[id]!.append(n) }
        }
        if html, justWindowNamedTags.contains(tag), let nm = justDOMAttr(n, "name"), !nm.isEmpty, nm != idName {
            if st.elements[nm] == nil { st.order.append(nm); st.elements[nm] = [n] } else { st.elements[nm]!.append(n) }
        }
    }
    if justWindowNamedDebug { print("[JustWindowNamed] table v\(page.version): \(count) elements, \(st.order.count) names") }
}

/// The page + state of the realm that owns WindowProperties object `o`.
nonisolated private func justWindowNamedContext(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>)
    -> (JustRealmPtr, JustDOMPage, JustWindowNamedState, JustHostNode)? {
    guard let realm = h.pointee.realms[Int(o.pointee.realm)], let page = justHostStateIfAny(realm)?.page,
          let st = page.windowNamed, let document = page.document else { return nil }
    return (realm, page, st, document)
}

nonisolated private let justWindowNamedGet: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom) -> UInt64 = { hp, op, a in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    guard let (realm, page, st, document) = justWindowNamedContext(h, o) else { return JustValue.uninitialized.bits }
    let name = justAtomToSwiftString(h, a)
    if name.isEmpty { return JustValue.uninitialized.bits }
    justWindowNamedRefresh(st, page, document)
    guard let list = st.elements[name] else { return JustValue.uninitialized.bits }
    return justInRealm(h, realm) { () -> JustValue in
        if let frame = st.navigables[name] {
            let w = justDOMWrap(h, frame)
            guard w.isObj else { return w }
            let cw = justImpl_HTMLIFrameElement_get_contentWindow(h, w.objPtr)
            justFree(h, w)
            if !cw.isNull && !cw.isUndefined { return cw }
            if list.isEmpty { return .uninitialized }
        }
        if list.count == 1 { return justDOMWrap(h, list[0]) }
        if list.isEmpty { return .uninitialized }
        return justDOMNewCollection(h, JustDOMCollection(root: document, kind: .windowNamed(name)), list: false)
    }.bits
}

nonisolated private let justWindowNamedKeys: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32 = { hp, op, l in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    guard let (_, page, st, document) = justWindowNamedContext(h, o) else { return 1 }
    justWindowNamedRefresh(st, page, document)
    let list = l.assumingMemoryBound(to: JustValueList.self)
    for s in st.order { justListAppend(h, &list.pointee, justNewString(h, s)) }
    return 1
}

/// Inserts the WindowProperties object between Window.prototype and its prototype (once per realm; the current realm
/// is the window's). Called when a document is attached.
nonisolated func justWindowInstallNamedProperties(_ h: JustHeapPtr, _ page: JustDOMPage) {
    if justWindowNamedLegacy { return }
    let st: JustWindowNamedState
    if let s = page.windowNamed { st = s } else { st = JustWindowNamedState(); page.windowNamed = st }
    st.clear()
    if st.installed { return }
    let r = h.pointee.realm
    let g = r.pointee.global
    guard let windowProto = g.pointee.shape.pointee.proto else { return }
    let next = windowProto.pointee.shape.pointee.proto
    var hooks = JustHostPropertyHooks()
    hooks.namedGet = justWindowNamedGet
    hooks.namedKeys = justWindowNamedKeys
    // `window[i]`: the child navigables (Page/WindowChildFrames.swift).
    if !justWindowIndexedFramesLegacy {
        hooks.indexedGet = justWindowIndexedGet
        hooks.indexedLength = justWindowIndexedLength
    }
    // Present so a named property reads as writable (HTML: {writable: true}); defining on the WindowProperties
    // object itself is refused. A write through the window lands on the global (the receiver).
    hooks.namedSet = { _, _, _, _ in 0 }
    hooks.flags = JustHostHookFlags.legacyUnenumerableNamed | JustHostHookFlags.legacyOverrideBuiltIns
    var info = JustClassInfo()
    info.name = justStaticAtom(h, "WindowProperties")
    info.exotic = justMakeHostExotic(h, hooks)
    let cls = justRegisterHostClass(h, info)
    let wp = justNewHostObject(h, class: cls, proto: next, payload: nil, word: 0)
    guard wp.isObj else { return }
    _ = justDefineValue(h, wp.objPtr, JA.symToStringTag, justNewStringASCII(h, "WindowProperties"), flags: JP.configurable)
    justObjectSetProto(h, windowProto, wp.objPtr)
    justFree(h, wp)   // Window.prototype's shape holds it
    st.installed = true
}
