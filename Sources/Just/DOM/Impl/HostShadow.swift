// ShadowRoot bindings operate on the same host tree used by the renderer, selectors and events.
nonisolated func justImpl_Element_attachShadow(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                               _ initDict: JustIDLDict_ShadowRootInit) -> JustValue {
    let host = justDOMN(object)
    let options = JustShadowOptions(open: initDict.mode == 0, delegatesFocus: initDict.delegatesFocus,
                                    manualAssignment: initDict.slotAssignment == 0, clonable: initDict.clonable,
                                    serializable: initDict.serializable)
    if let existing = host.justAttachedShadowRoot, let flags = existing.justShadowOptions,
       flags.declarative && flags.open == options.open {
        justDOMReplaceAll(h, nil, in: existing)
    }
    guard let root = host.justAttachShadow(options) else { return justThrowDOMException(h, "NotSupportedError", nil) }
    let page = justDOMPage(h)
    page.version &+= 1
    page.childListVersion &+= 1
    page.mutationHook?(JustDOMMutation(kind: .shadowRoot, target: host, addedNodes: [], attributeName: nil))
    return justDOMWrap(h, root)
}

nonisolated func justImpl_Element_get_shadowRoot(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let root = justDOMN(object).justAttachedShadowRoot, !root.justIsClosedShadowRoot else { return .null }
    return justDOMWrap(h, root)
}

nonisolated func justImpl_ShadowRoot_get_host(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justDOMN(object).justShadowHost)
}
nonisolated func justImpl_ShadowRoot_get_mode(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMN(object).justIsClosedShadowRoot ? "closed" : "open")
}
nonisolated func justImpl_ShadowRoot_get_slotAssignment(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDOMN(object).justShadowOptions?.manualAssignment == true ? "manual" : "named")
}
nonisolated func justImpl_ShadowRoot_get_delegatesFocus(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMN(object).justShadowOptions?.delegatesFocus == true
}
nonisolated func justImpl_ShadowRoot_get_clonable(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMN(object).justShadowOptions?.clonable == true
}
nonisolated func justImpl_ShadowRoot_get_serializable(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMN(object).justShadowOptions?.serializable == true
}
nonisolated func justImpl_ShadowRoot_get_innerHTML(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMInnerHTML(h, justDOMN(object))
}
nonisolated func justImpl_ShadowRoot_set_innerHTML(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    _ = justDOMSetInnerHTML(h, justDOMN(object), justDOMStr(h, value))
}
