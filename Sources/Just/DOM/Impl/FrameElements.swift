/// The embedder's active iframe documents admitted to this runtime. Implementations must resolve
/// origin and sandbox policy for the active document, including after redirects and navigation.
public nonisolated protocol JustFrameHost: AnyObject {
    func sameOriginContext(for element: any JustHostNode) -> JustContext?
    /// Begin, feed and finish the active same-origin frame's native parser.
    func beginDocumentStream(_ document: any JustHostNode, in context: JustContext, entryURL: String) -> Bool
    func writeDocumentStream(_ text: String, document: any JustHostNode, in context: JustContext,
                             atInsertionPoint: Bool) -> Bool
    func endDocumentStream(_ document: any JustHostNode, in context: JustContext) -> Bool
}

public nonisolated extension JustFrameHost {
    func beginDocumentStream(_ document: any JustHostNode, in context: JustContext, entryURL: String) -> Bool { false }
    func writeDocumentStream(_ text: String, document: any JustHostNode, in context: JustContext,
                             atInsertionPoint: Bool) -> Bool { false }
    func endDocumentStream(_ document: any JustHostNode, in context: JustContext) -> Bool { false }
}

nonisolated final class JustFrameEmbedding {
    weak var element: (any JustHostNode)?
    let parent: UInt8
    let top: UInt8
    let cookieURL: String?

    init(element: any JustHostNode, parent: UInt8, top: UInt8, cookieURL: String?) {
        self.element = element
        self.parent = parent
        self.top = top
        self.cookieURL = cookieURL
    }
}

nonisolated extension JustContext {
    public var frameHost: (any JustFrameHost)? {
        get { justHostStateIfAny(realm)?.page?.frameHost }
        set { withRealm { justDOMPage(h).frameHost = newValue } }
    }

    /// Allocates another realm if the runtime can still service it. Escaped objects keep their
    /// originating realm until runtime teardown, including objects from a navigated frame.
    public func tryNewRealm() -> JustContext? {
        live()
        guard runtime.prewarmedRealmCount > 0 || (0..<256).contains(where: { h.pointee.realms[$0] == nil }) else { return nil }
        return newRealm()
    }

    /// Connects a fresh realm to its same-origin embedder. The caller supplies the real document
    /// URL, its resolved base, and whether about:blank/srcdoc inherited the embedder's origin.
    public func configureSameOriginFrame(parent: JustContext, element: any JustHostNode, url: String,
                                         baseURL: String, inheritsOrigin: Bool) {
        precondition(parent.runtime === runtime && parent !== self, "frame realms must share their embedder runtime")
        let embedding = parent.window
        let cookieURL = inheritsOrigin ? (embedding.frameEmbedding?.cookieURL ?? embedding.url) : nil
        window.frameEmbedding = JustFrameEmbedding(element: element, parent: parent.realm.pointee.index,
                                                   top: embedding.frameEmbedding?.top ?? parent.realm.pointee.index,
                                                   cookieURL: cookieURL)
        window.url = url
        window.navigator = embedding.navigator
        window.screen = embedding.screen
        window.prefersDark = embedding.prefersDark
        window.computedStyle = embedding.computedStyle
        window.cssSupports = embedding.cssSupports
        window.animationInterpolate = embedding.animationInterpolate
        window.animationEasing = embedding.animationEasing
        window.parseCSSTransform = embedding.parseCSSTransform
        self.baseURL = baseURL
        frameHost = parent.frameHost
        elementGeometryHost = parent.elementGeometryHost
        blobURLHost = parent.blobURLHost
        webSocketHost = parent.webSocketHost

        let source = parent.fetchSettings, destination = fetchSettings
        destination.host = source.host
        destination.cookieJar = source.cookieJar
        destination.documentURL = cookieURL ?? url
        destination.origin = source.origin ?? (embedding.current.origin == "null" ? nil : embedding.current.origin)
        destination.enforceCORS = source.enforceCORS
        destination.sendsRequestMetadata = source.sendsRequestMetadata
        destination.referrerPolicy = source.referrerPolicy
        destination.userAgent = source.userAgent
        if let storage = justHostStateIfAny(parent.realm)?.storage {
            configureWebStorage(origin: storage.effectiveOrigin, url: url,
                                browsingContext: storage.browsingContext, host: storage.host)
        }
        installTimers()
        resetTimeOrigin()
    }

    /// Retires pending document tasks without freeing a realm with escaped JavaScript references.
    public func retireFrameDocument() {
        live()
        guard window.frameEmbedding != nil else { return }
        window.frameEmbedding = nil
        window.retiredFrameDocument = true
        window.navigation = nil
        window.frameScheduler = nil
        frameHost = nil
        if let page = justHostStateIfAny(realm)?.page {
            page.visibility = .hidden
            page.scripts?.release()
            page.scripts = nil
            page.mutationHook = nil
        }
        justTimersReleaseRealm(h, realm.pointee.index)
        justWebSocketsReleaseRealm(h, realm.pointee.index)
        webSocketHost = nil
        justFetchReleaseRealm(h, realm)
        justWorkersReleaseRealm(h, realm)
        justWindowReleaseRealm(h, realm)
    }
}

nonisolated func justActiveFrameEmbedding(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustFrameEmbedding? {
    guard let embedding = justHostWindowOf(h, o).frameEmbedding, let node = embedding.element,
          let document = justDOMDocumentOf(node), justDOMRoot(node) === document,
          let parent = h.pointee.realms[Int(embedding.parent)],
          justHostStateIfAny(parent)?.page?.document === document else { return nil }
    return embedding
}

nonisolated func justFrameRelativeWindow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, top: Bool) -> JustValue {
    guard let embedding = justActiveFrameEmbedding(h, o),
          let realm = h.pointee.realms[Int(top ? embedding.top : embedding.parent)] else { return justDupped(.obj(o)) }
    return justDupped(.obj(realm.pointee.global))
}

nonisolated func justFrameElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let embedding = justActiveFrameEmbedding(h, o), let node = embedding.element,
          let parent = h.pointee.realms[Int(embedding.parent)] else { return .null }
    let previous = h.pointee.realm
    if parent != previous { justEnterRealm(h, parent) }
    defer { if parent != previous { justEnterRealm(h, previous) } }
    return justDOMWrap(h, node)
}

private nonisolated func justContentContext(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustContext? {
    let node = justDOMN(o)
    guard let document = justDOMDocumentOf(node), justDOMRoot(node) === document,
          let frameHost = justDOMEventPage(h, for: document)?.frameHost,
          let context = frameHost.sameOriginContext(for: node), context.h == h,
          !context.runtime.isTornDown else { return nil }
    return context
}

nonisolated func justImpl_HTMLIFrameElement_get_contentDocument(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let context = justContentContext(h, o), let doc = justHostStateIfAny(context.realm)?.page?.document else { return .null }
    return context.wrap(doc)
}

nonisolated func justImpl_HTMLIFrameElement_get_contentWindow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let context = justContentContext(h, o) else { return .null }
    return context.retain(context.global)
}

nonisolated func justImpl_HTMLIFrameElement_get_sandbox(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "DOMTokenList", JustHostTokenList(justDOMN(o), attribute: "sandbox"))
}
