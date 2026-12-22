/// The display state of a document attached to a window.
public nonisolated enum JustDocumentVisibility: String, Sendable {
    case visible, hidden
}

nonisolated final class JustPageTransitionEvent: JustEventImpl {
    var persisted = false
}

nonisolated final class JustBeforeUnloadEvent: JustEventImpl {
    var returnText: JustValue = .undefined

    override func release(_ h: JustHeapPtr) {
        justFree(h, returnText)
        returnText = .undefined
        super.release(h)
    }
}

nonisolated func justImpl_PageTransitionEvent_constructor(_ h: JustHeapPtr, _ nt: JustValue, _ type: JustValue,
                                                          _ options: JustIDLDict_PageTransitionEventInit) -> JustValue {
    let event = JustPageTransitionEvent()
    event.persisted = options.persisted
    justEventInit(h, event, type: type, bubbles: options.bubbles, cancelable: options.cancelable,
                  composed: options.composed, trusted: false)
    return justImplNewWrapper(h, "PageTransitionEvent", event, newTarget: nt)
}

nonisolated func justImpl_PageTransitionEvent_get_persisted(_ h: JustHeapPtr, _ object: JustObjPtr) -> Bool {
    justImplOf(object, JustPageTransitionEvent.self).persisted
}

nonisolated func justImpl_BeforeUnloadEvent_get_returnValue(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    let value = justImplOf(object, JustBeforeUnloadEvent.self).returnText
    return value.isUndefined ? justNewString(h, "") : justDupped(value)
}

nonisolated func justImpl_BeforeUnloadEvent_set_returnValue(_ h: JustHeapPtr, _ object: JustObjPtr, _ value: JustValue) {
    let event = justImplOf(object, JustBeforeUnloadEvent.self)
    let old = event.returnText
    event.returnText = justDupped(value)
    justFree(h, old)
}

nonisolated private func justDocumentVisibility(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustDocumentVisibility {
    justDOMEventPage(h, for: justDOMN(object))?.visibility ?? .hidden
}

nonisolated func justImpl_Document_get_visibilityState(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justNewString(h, justDocumentVisibility(h, object).rawValue)
}

nonisolated func justImpl_Document_get_hidden(_ h: JustHeapPtr, _ object: JustObjPtr) -> Bool {
    justDocumentVisibility(h, object) == .hidden
}

nonisolated extension JustContext {
    /// The current visibility of the attached document, or hidden before attachment.
    public var documentVisibility: JustDocumentVisibility {
        justHostStateIfAny(realm)?.page?.visibility ?? .hidden
    }

    /// Sets what this document observes and fires a trusted bubbling event for a change.
    /// Set `notify: false` before the document's first script runs.
    @discardableResult
    public func setDocumentVisibility(_ visibility: JustDocumentVisibility, notify: Bool = true) -> Bool {
        live()
        guard let page = justHostStateIfAny(realm)?.page, let document = page.document,
              page.visibility != visibility else { return false }
        page.visibility = visibility
        if notify { dispatchHostEvent(JustHostEvent(.event, "visibilitychange", bubbles: true), target: document) }
        return true
    }
}
