import Foundation
/// The embedder's active iframe documents admitted to this runtime. Implementations must resolve
/// origin and sandbox policy for the active document, including after redirects and navigation.
public nonisolated protocol JustFrameHost: AnyObject {
    func sameOriginContext(for element: any JustHostNode) -> JustContext?
    /// Whether the element's active document has another origin than its embedder. Its window is then only a view
    /// (Page/CrossOriginWindow.swift), with or without a realm behind it.
    func isCrossOriginFrame(_ element: any JustHostNode) -> Bool
    /// The realm of that document; nil when its scripts do not run.
    func crossOriginContext(for element: any JustHostNode) -> JustContext?
    /// Script of another origin set the window's location (`element` nil: the top-level window). The host decides
    /// whether `context` may navigate it.
    func navigateCrossOriginWindow(_ element: (any JustHostNode)?, to url: String, kind: JustNavigationKind,
                                   from context: JustContext?)
    /// Begin, feed and finish the active same-origin frame's native parser.
    func beginDocumentStream(_ document: any JustHostNode, in context: JustContext, entryURL: String) -> Bool
    func writeDocumentStream(_ text: String, document: any JustHostNode, in context: JustContext,
                             atInsertionPoint: Bool) -> Bool
    func endDocumentStream(_ document: any JustHostNode, in context: JustContext) -> Bool
}

public nonisolated extension JustFrameHost {
    func isCrossOriginFrame(_ element: any JustHostNode) -> Bool { crossOriginContext(for: element) != nil }
    func crossOriginContext(for element: any JustHostNode) -> JustContext? { nil }
    func navigateCrossOriginWindow(_ element: (any JustHostNode)?, to url: String, kind: JustNavigationKind,
                                   from context: JustContext?) {}
    func beginDocumentStream(_ document: any JustHostNode, in context: JustContext, entryURL: String) -> Bool { false }
    func writeDocumentStream(_ text: String, document: any JustHostNode, in context: JustContext,
                             atInsertionPoint: Bool) -> Bool { false }
    func endDocumentStream(_ document: any JustHostNode, in context: JustContext) -> Bool { false }
}

/// `JUST_FRAME_OPAQUE_ORIGIN_LEGACY=1`: `configureCrossOriginFrame(opaqueOrigin:)` is ignored; `JUST_FRAME_OPAQUE_ORIGIN_DEBUG=1`
/// prints each configured frame's origin.
nonisolated let justFrameOpaqueOriginLegacy = ProcessInfo.processInfo.environment["JUST_FRAME_OPAQUE_ORIGIN_LEGACY"] == "1"
nonisolated let justFrameOpaqueOriginDebug = ProcessInfo.processInfo.environment["JUST_FRAME_OPAQUE_ORIGIN_DEBUG"] == "1"

nonisolated final class JustFrameEmbedding {
    weak var element: (any JustHostNode)?
    let parent: UInt8
    let top: UInt8
    let cookieURL: String?
    /// The document has another origin than its embedder.
    let crossOrigin: Bool

    init(element: any JustHostNode, parent: UInt8, top: UInt8, cookieURL: String?, crossOrigin: Bool) {
        self.element = element
        self.parent = parent
        self.top = top
        self.cookieURL = cookieURL
        self.crossOrigin = crossOrigin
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
        configureFrame(parent: parent, element: element, url: url, baseURL: baseURL,
                       inheritsOrigin: inheritsOrigin, crossOrigin: false)
    }

    /// Connects a fresh realm to an embedder of another origin. The document gets the origin of `url` for messages,
    /// fetches, cookies and storage; the two sides see each other only through cross-origin window views. The caller
    /// sets `window.referrer`, and may replace the storage host and cookie jar with partitioned ones.
    /// `opaqueOrigin`: a sandboxed document without allow-same-origin (HTML "sandboxed origin browsing context flag"):
    /// its origin is a new opaque one ("null" for `window.origin`, `event.origin`, fetch `Origin`), it shares no
    /// origin with any other window, and it has no Web Storage or cookies (SecurityError). `location` still shows `url`.
    /// `JUST_FRAME_OPAQUE_ORIGIN_LEGACY=1`: the flag is ignored (the URL's origin, as before).
    public func configureCrossOriginFrame(parent: JustContext, element: any JustHostNode, url: String, baseURL: String,
                                          opaqueOrigin: Bool = false) {
        configureFrame(parent: parent, element: element, url: url, baseURL: baseURL, inheritsOrigin: false, crossOrigin: true,
                       opaqueOrigin: opaqueOrigin)
    }

    private func configureFrame(parent: JustContext, element: any JustHostNode, url: String, baseURL: String,
                                inheritsOrigin: Bool, crossOrigin: Bool, opaqueOrigin: Bool = false) {
        precondition(parent.runtime === runtime && parent !== self, "frame realms must share their embedder runtime")
        let embedding = parent.window
        let cookieURL = inheritsOrigin ? (embedding.frameEmbedding?.cookieURL ?? embedding.url) : nil
        window.frameEmbedding = JustFrameEmbedding(element: element, parent: parent.realm.pointee.index,
                                                   top: embedding.frameEmbedding?.top ?? parent.realm.pointee.index,
                                                   cookieURL: cookieURL, crossOrigin: crossOrigin)
        window.url = url
        window.opaqueOrigin = opaqueOrigin
        if justFrameOpaqueOriginDebug { print("[JustFrameOrigin] \(url.prefix(90)): origin \(window.origin)") }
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
        let ownOrigin = window.origin
        destination.origin = crossOrigin ? ownOrigin
            : source.origin ?? (embedding.origin == "null" ? nil : embedding.origin)
        destination.enforceCORS = source.enforceCORS
        destination.sendsRequestMetadata = source.sendsRequestMetadata
        destination.referrerPolicy = crossOrigin ? .empty : source.referrerPolicy
        destination.userAgent = source.userAgent
        if let storage = justHostStateIfAny(parent.realm)?.storage {
            configureWebStorage(origin: crossOrigin ? (ownOrigin == "null" ? nil : ownOrigin) : storage.effectiveOrigin, url: url,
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
          let realm = h.pointee.realms[Int(top ? embedding.top : embedding.parent)],
          let viewer = h.pointee.realms[Int(o.pointee.realm)] else { return justDupped(.obj(o)) }
    return justWindowReference(h, viewer: viewer, target: realm)
}

nonisolated func justFrameElement(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let embedding = justActiveFrameEmbedding(h, o), let node = embedding.element, !embedding.crossOrigin,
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
    if let context = justContentContext(h, o) { return context.retain(context.global) }
    let node = justDOMN(o)
    guard let document = justDOMDocumentOf(node), justDOMRoot(node) === document,
          let embedder = justDOMEventRealm(h, for: document),
          justHostStateIfAny(embedder)?.page?.frameHost?.isCrossOriginFrame(node) == true else { return .null }
    let top = justHostWindow(embedder).frameEmbedding?.top ?? embedder.pointee.index
    return justInRealm(h, embedder) { justCrossOriginWindowView(h, element: node, top: top) }
}

nonisolated func justImpl_HTMLIFrameElement_get_sandbox(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "DOMTokenList", JustHostTokenList(justDOMN(o), attribute: "sandbox"))
}
