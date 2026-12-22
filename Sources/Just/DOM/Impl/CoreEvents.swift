// DOM-19ev: events over the attached host tree. Each node wrapper owns and traces its listeners.
// The realm owns a separate listener store for its Window, which is the global object.

import Foundation

nonisolated func justDOMInstallEventProvider(_ realm: JustRealmPtr) {
    justSetEventPathProvider(realm, JustDOMEventPathProvider.shared)
}

nonisolated func justDOMIsWindow(_ h: JustHeapPtr, _ value: JustValue) -> Bool {
    guard value.isObj, let id = justIDLInterfaceId(h, "Window") else { return false }
    return justIDLGlobalImplements(h, value.objPtr, id)
}

/// The attached realm of a document. A document created by script may have no Window.
nonisolated func justDOMEventRealm(_ h: JustHeapPtr, for document: JustHostNode) -> JustRealmPtr? {
    if justHostStateIfAny(h.pointee.realm)?.page?.document === document { return h.pointee.realm }
    for i in 0..<256 {
        if let realm = h.pointee.realms[i], justHostStateIfAny(realm)?.page?.document === document { return realm }
    }
    return nil
}

nonisolated func justDOMEventPage(_ h: JustHeapPtr, for document: JustHostNode) -> JustDOMPage? {
    guard let realm = justDOMEventRealm(h, for: document) else { return nil }
    return justHostStateIfAny(realm)?.page
}

/// An owned node wrapper for dispatch. An unavailable wrapper ends that branch of the event path.
nonisolated func justDOMEventNodeValue(_ h: JustHeapPtr, _ node: JustHostNode?) -> JustValue {
    guard let node else { return .null }
    let value = justDOMWrap(h, node)
    if value.isObj { return value }
    if value.isException, let error = justTakeCatchableException(h) { justFree(h, error) }
    return .null
}

nonisolated private func justDOMWindowEvents(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl? {
    guard justDOMIsWindow(h, .obj(object)), let realm = h.pointee.realms[Int(object.pointee.realm)] else { return nil }
    let host = justHostState(realm)
    let page = host.page ?? JustDOMPage()
    host.page = page
    if let events = page.windowEvents { return events }
    let events = JustEventTargetImpl()
    events.obj = object
    page.windowEvents = events
    return events
}

nonisolated private func justDOMShadowIncludingRootContains(_ root: JustHostNode, _ node: JustHostNode?) -> Bool {
    var cursor = node
    while let current = cursor {
        let currentRoot = justDOMRoot(current)
        if currentRoot === root { return true }
        cursor = currentRoot.justShadowHost
    }
    return false
}

nonisolated private final class JustDOMEventPathProvider: JustEventPathProvider {
    static let shared = JustDOMEventPathProvider()

    func parent(_ h: JustHeapPtr, of target: JustValue, event: JustEventImpl) -> JustValue {
        guard let node = justDOMHostNode(h, target) else { return .null }
        if let slot = node.justAssignedSlot { return justDOMEventNodeValue(h, slot) }
        if let parent = node.justParent { return justDOMEventNodeValue(h, parent) }
        if let host = node.justShadowHost {
            if !event.composed, let first = event.path.first,
               let original = justDOMHostNode(h, first.invocationTarget), justDOMRoot(original) === node { return .null }
            return justDOMEventNodeValue(h, host)
        }
        if node.justKind == .document, event.typeString(h) != "load",
           let realm = justDOMEventRealm(h, for: node) { return justDupped(.obj(realm.pointee.global)) }
        return .null
    }

    func isNode(_ h: JustHeapPtr, _ target: JustValue) -> Bool { justDOMHostNode(h, target) != nil }
    func isWindow(_ h: JustHeapPtr, _ target: JustValue) -> Bool { justDOMIsWindow(h, target) }

    func isInShadowTree(_ h: JustHeapPtr, _ target: JustValue) -> Bool {
        guard let node = justDOMHostNode(h, target) else { return false }
        return justDOMRoot(node).justShadowHost != nil
    }

    func isClosedShadowRoot(_ h: JustHeapPtr, _ target: JustValue) -> Bool {
        justDOMHostNode(h, target)?.justIsClosedShadowRoot == true
    }

    func rootIsClosedShadowRoot(_ h: JustHeapPtr, _ target: JustValue) -> Bool {
        guard let node = justDOMHostNode(h, target) else { return false }
        return justDOMRoot(node).justIsClosedShadowRoot
    }

    func isAssignedSlottable(_ h: JustHeapPtr, _ target: JustValue) -> Bool {
        justDOMHostNode(h, target)?.justAssignedSlot != nil
    }

    func rootOf(_ h: JustHeapPtr, _ target: JustValue, isShadowIncludingInclusiveAncestorOf other: JustValue) -> Bool {
        guard let node = justDOMHostNode(h, target) else { return false }
        return justDOMShadowIncludingRootContains(justDOMRoot(node), justDOMHostNode(h, other))
    }

    func retarget(_ h: JustHeapPtr, _ target: JustValue, against other: JustValue) -> JustValue {
        guard let node = justDOMHostNode(h, target) else { return justDupped(target) }
        let related = justDOMHostNode(h, other)
        var result = node
        while true {
            let root = justDOMRoot(result)
            guard let host = root.justShadowHost, !justDOMShadowIncludingRootContains(root, related) else { break }
            result = host
        }
        return result === node ? justDupped(target) : justDOMEventNodeValue(h, result)
    }

    func legacyTarget(_ h: JustHeapPtr, _ target: JustValue) -> JustValue {
        guard isWindow(h, target), let realm = h.pointee.realms[Int(target.objPtr.pointee.realm)],
              let document = justHostStateIfAny(realm)?.page?.document else { return justDupped(target) }
        let value = justDOMEventNodeValue(h, document)
        return value.isNull ? justDupped(target) : value
    }

    func hasActivationBehavior(_ h: JustHeapPtr, _ target: JustValue) -> Bool {
        justDOMProviderHasActivationBehavior(h, target)
    }
    func legacyPreActivation(_ h: JustHeapPtr, _ target: JustValue, event: JustEventImpl) {
        justDOMProviderLegacyPreActivation(h, target, event: event)
    }
    func activation(_ h: JustHeapPtr, _ target: JustValue, event: JustValue) {
        justDOMProviderActivation(h, target, event: event)
    }
    func legacyCanceledActivation(_ h: JustHeapPtr, _ target: JustValue, event: JustEventImpl) {
        justDOMProviderLegacyCanceledActivation(h, target, event: event)
    }

    func isDefaultPassiveTarget(_ h: JustHeapPtr, _ target: JustValue) -> Bool {
        if isWindow(h, target) { return true }
        guard let node = justDOMHostNode(h, target) else { return false }
        if node.justKind == .document { return true }
        guard let document = node.justOwnerDocument else { return false }
        return node === justDOMDocumentElement(document) || node === justDOMDocBody(document)
    }

    func listenerStore(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl? {
        justDOMWindowEvents(h, object)
    }

    func scrollOffset(_ h: JustHeapPtr, view: JustValue) -> (x: Double, y: Double)? {
        guard isWindow(h, view) else { return nil }
        let viewport = justVP(h, view.objPtr)
        return (viewport.scrollX, viewport.scrollY)
    }

    func clientOrigin(_ h: JustHeapPtr, of target: JustValue) -> (x: Double, y: Double)? {
        guard let rect = justDOMHostNode(h, target)?.justBoundingClientRect() else { return nil }
        return (rect.x, rect.y)
    }
}

// MARK: - IDL and content event handlers

nonisolated func justImpl_Window_get_event(_ h: JustHeapPtr, _ window: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let realm = h.pointee.realms[Int(window.pointee.realm)],
          let state = justHostStateIfAny(realm)?.eventState, state.currentEvent != 0 else { return .undefined }
    return justDupped(JustValue(bits: state.currentEvent))
}

nonisolated func justImpl_Document_createEvent(_ h: JustHeapPtr, _ document: UnsafeMutablePointer<JustObject>, _ type: JustValue) -> JustValue {
    if let event = justCreateEvent(h, justDOMStr(h, type)) { return event }
    return justThrowDOMException(h, "NotSupportedError", "The operation is not supported.")
}

/// Global handlers whose getters/setters on <body> and <frameset> act on Window.
nonisolated private let justDOMBodyWindowHandlers: Set<String> = [
    "blur", "error", "focus", "load", "resize", "scroll", "orientationchange",
    "afterprint", "beforeprint", "beforeunload", "hashchange", "languagechange", "message", "messageerror",
    "offline", "online", "pagehide", "pagereveal", "pageshow", "pageswap", "popstate",
    "rejectionhandled", "storage", "unhandledrejection", "unload", "gamepadconnected", "gamepaddisconnected",
]

nonisolated private func justDOMIsBodyOrFrameset(_ node: JustHostNode) -> Bool {
    let tag = justDOMHTMLTag(node)
    return tag == "body" || tag == "frameset"
}

nonisolated private func justDOMWindowEventHandlerKind(_ type: String) -> JustEventHandlerKind {
    switch type {
    case "error": return .onError
    case "beforeunload": return .onBeforeUnload
    default: return .normal
    }
}

nonisolated private func justDOMEventHandlerTarget(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                   _ type: String) -> JustEventTargetImpl? {
    if let node = justDOMHostNode(h, .obj(object)), justDOMBodyWindowHandlers.contains(type),
       justDOMIsBodyOrFrameset(node) {
        guard let document = node.justOwnerDocument, let realm = justDOMEventRealm(h, for: document) else { return nil }
        return justDOMWindowEvents(h, realm.pointee.global)
    }
    return justEventTargetImpl(h, object)
}

nonisolated func justDOMEventHandlerGet(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ type: String) -> JustValue {
    guard let store = justDOMEventHandlerTarget(h, object, type) else { return .null }
    return justEventHandlerGet(h, store, type)
}

nonisolated func justDOMEventHandlerSet(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ type: String, _ value: JustValue) {
    guard let store = justDOMEventHandlerTarget(h, object, type) else { return }
    let window = store.obj.map { justDOMIsWindow(h, .obj($0)) } ?? false
    justEventHandlerSet(h, store, type, value, kind: window ? justDOMWindowEventHandlerKind(type) : .normal)
}

/// Applies parsed handler source before JavaScript can register listeners on the newly wrapped element.
nonisolated func justDOMInstallContentEventHandlers(_ h: JustHeapPtr, _ box: JustDOMNodeBox) {
    let node = box.node
    guard node.justKind == .element, justDOMIsHTML(node) else { return }
    for attribute in node.justAttributes {
        guard let type = justDOMContentEventType(attribute, on: node) else { continue }
        if justDOMBodyWindowHandlers.contains(type), justDOMIsBodyOrFrameset(node) { continue }
        justEventHandlerSetSource(h, box, type, attribute.value)
    }
}

nonisolated func justDOMEventAttributeChanged(_ h: JustHeapPtr, _ node: JustHostNode, attribute: JustHostAttribute, source: String?) {
    guard justDOMIsHTML(node), let type = justDOMContentEventType(attribute, on: node) else { return }
    if justDOMBodyWindowHandlers.contains(type), justDOMIsBodyOrFrameset(node) {
        guard let document = node.justOwnerDocument, let realm = justDOMEventRealm(h, for: document),
              let store = justDOMWindowEvents(h, realm.pointee.global) else { return }
        justEventHandlerSetSource(h, store, type, source, kind: justDOMWindowEventHandlerKind(type))
    } else {
        let value = justDOMEventNodeValue(h, node)
        defer { justFree(h, value) }
        guard value.isObj, let store = justEventTargetImpl(h, value.objPtr) else { return }
        justEventHandlerSetSource(h, store, type, source)
    }
}

nonisolated func justDOMInstallWindowContentEventHandlers(_ h: JustHeapPtr, _ page: JustDOMPage) {
    guard let document = page.document, let body = justDOMDocBody(document), body !== page.windowHandlerBody else { return }
    page.windowHandlerBody = body
    for attribute in body.justAttributes {
        guard let type = justDOMContentEventType(attribute, on: body), justDOMBodyWindowHandlers.contains(type) else { continue }
        justDOMEventAttributeChanged(h, body, attribute: attribute, source: attribute.value)
    }
}

nonisolated private func justDOMContentEventType(_ attribute: JustHostAttribute, on node: JustHostNode) -> String? {
    guard attribute.namespaceURI == nil, attribute.localName.hasPrefix("on") else { return nil }
    let type = String(attribute.localName.dropFirst(2))
    if justDOMContentEventTypes_Web_HTMLElement.contains(type) { return type }
    return justDOMIsBodyOrFrameset(node) && justDOMContentEventTypes_Web_HTMLBodyElement.contains(type) ? type : nil
}
