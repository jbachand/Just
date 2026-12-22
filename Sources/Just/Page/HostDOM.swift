// Page/HostDOM.swift — DOM-19: the embedder's side of the core DOM. Just does not own the document tree: the host
// (the host app's DOM node, or a test's fake tree) implements `JustHostNode`, and the generated Node /
// Document / Element / CharacterData / ... bindings (Tools/just-idl/Overlay/dom19.idl -> Bindings/Web.generated.swift,
// impls in DOM/Impl/Core*.swift) operate on it through this protocol only.
//
// CONTRACT
//  * Identity: one host object = one node. Just keeps one wrapper per node (`ObjectIdentifier` map on the realm's
//    `JustDOMPage`), holding the host node strongly while the wrapper lives.
//  * Reads (`justParent`, siblings, children, attributes, data) must be cheap; Just calls them freely.
//  * Writes come only through `justInsertChild` / `justRemoveChild` / `justSetAttribute` / `justRemoveAttribute` /
//    `justData` with every DOM validity check already done by Just (pre-insert validity, hierarchy, NotFound):
//    `justInsertChild(child, before:)` is called with a parentless `child` and a `ref` that is nil or a child of self.
//  * The host tells Just about changes it makes ITSELF (parser, layout, user input) with
//    `JustContext.domTreeDidChange()`: live collections (childNodes, children, getElementsBy*) are keyed on
//    a version counter.
//  * Just tells the host about script-made changes through `JustContext.domMutationHook` (after each change).
//  * DOM-25: while live Ranges / NodeIterators may exist, a host that changes its tree ITSELF also reports each
//    removal BEFORE it happens (`JustContext.domWillRemove`), each insertion after (`domDidInsert`) and each
//    character-data change (`domDidReplaceData`), so boundary points move as the DOM Standard says (DOM/Range.swift).
//  * Selectors and HTML come from the host: `justQuerySelectorAll`, `justMatches`, `justInnerHTML`,
//    `justSetInnerHTML`, `justOuterHTML` (+ optional `justBoundingClientRect`). A host that returns `.unsupported` /
//    nil makes the call throw NotSupportedError (DOM/Impl/CoreHost.swift).
//  * Document-only: the factories (`justCreateElement` / `justCreateText` / `justCreateComment` /
//    `justCreateFragment` / `justCreateDocumentType`) and `justURL` / `justTitle` / `justContentType` /
//    `justActiveElement`. A host document returning nil from a factory makes the call throw NotSupportedError.

import Foundation

/// DOM node types the host tree can hold (DOM `nodeType` numbers).
nonisolated public enum JustHostNodeKind: UInt16, Sendable {
    case element = 1, attribute = 2, text = 3, cdataSection = 4, processingInstruction = 7, comment = 8, document = 9,
         documentType = 10, documentFragment = 11
}

/// One attribute, in the element's attribute-list order. `name` is the qualified name.
nonisolated public struct JustHostAttribute: Equatable, Sendable {
    public var namespaceURI: String?
    public var prefix: String?
    public var localName: String
    public var value: String
    public var name: String { prefix.map { $0 + ":" + localName } ?? localName }
    public init(namespaceURI: String? = nil, prefix: String? = nil, localName: String, value: String) {
        self.namespaceURI = namespaceURI; self.prefix = prefix; self.localName = localName; self.value = value
    }
    /// A no-namespace attribute named `name`.
    public init(_ name: String, _ value: String) { self.init(localName: name, value: value) }
}

/// Result of a host selector fast path.
nonisolated public enum JustHostQuery {
    case unsupported          // Just runs its own matcher
    case invalid              // SyntaxError
    case nodes([JustHostNode])     // tree order; descendants of the receiver only
}

/// A node of the embedder's tree. See the file header for the contract.
nonisolated public protocol JustHostNode: AnyObject {
    var justKind: JustHostNodeKind { get }

    // Tree (read)
    var justParent: JustHostNode? { get }
    var justFirstChild: JustHostNode? { get }
    var justLastChild: JustHostNode? { get }
    var justPreviousSibling: JustHostNode? { get }
    var justNextSibling: JustHostNode? { get }
    /// The node document (nil only for a document itself).
    var justOwnerDocument: JustHostNode? { get }
    /// The host element of a shadow root. The ordinary parent of a shadow root is nil.
    var justShadowHost: JustHostNode? { get }
    /// Inert contents of an HTML template, independent of its DOM children.
    var justTemplateContent: JustHostNode? { get }
    var justAttachedShadowRoot: JustHostNode? { get }
    var justShadowOptions: JustShadowOptions? { get }
    func justAttachShadow(_ options: JustShadowOptions) -> JustHostNode?
    /// Whether this node is a shadow root with mode "closed".
    var justIsClosedShadowRoot: Bool { get }
    /// The slot assigned to this node, including a slot in a closed shadow tree.
    var justAssignedSlot: JustHostNode? { get }
    /// The slot's directly assigned children in distribution order, without fallback.
    var justSlotAssignedNodes: [JustHostNode] { get }

    // Tree (write; checks done by Just)
    func justInsertChild(_ child: JustHostNode, before ref: JustHostNode?)
    func justRemoveChild(_ child: JustHostNode)
    /// Moves a parentless subtree into `document` (sets the node document of every inclusive descendant).
    func justAdopt(into document: JustHostNode)

    // Element
    var justLocalName: String { get }          // element local name; doctype name; PI target
    var justNamespaceURI: String? { get }
    var justPrefix: String? { get }
    var justAttributes: [JustHostAttribute] { get }
    /// Looks up one attribute by expanded name.
    func justAttribute(namespaceURI: String?, localName: String) -> JustHostAttribute?
    /// Replaces the attribute with the same (namespaceURI, localName) in place, else appends.
    func justSetAttribute(_ attribute: JustHostAttribute)
    func justRemoveAttribute(namespaceURI: String?, localName: String)

    // CharacterData (text, comment, cdata, PI)
    var justData: String { get set }
    // DocumentType
    var justPublicId: String { get }
    var justSystemId: String { get }

    // Document only
    func justCreateElement(localName: String, namespaceURI: String?, prefix: String?) -> JustHostNode?
    func justCreateText(_ data: String) -> JustHostNode?
    func justCreateComment(_ data: String) -> JustHostNode?
    func justCreateFragment() -> JustHostNode?
    func justCreateDocumentType(name: String, publicId: String, systemId: String) -> JustHostNode?
    /// Creates an empty detached document using the same node type as this document.
    func justCreateDocument(contentType: String, url: String) -> JustHostNode?
    /// Parses a detached HTML document with scripting disabled.
    func justParseHTMLDocument(_ source: String, url: String) -> JustHostNode?
    var justURL: String { get }
    /// The document's base URL for resolving relative URLs, including any active HTML base element.
    var justBaseURL: String { get }
    var justContentType: String { get }
    var justCompatMode: String { get }
    var justActiveElement: JustHostNode? { get }

    // Optional fast paths
    func justQuerySelectorAll(_ selectors: String, firstOnly: Bool) -> JustHostQuery
    /// getElementById below this node: .some(result), or nil: unsupported (Just walks the tree). `id` is not empty.
    func justElement(withID id: String) -> JustHostNode??
    /// nil: unsupported (Just validates the selector itself first).
    func justMatches(_ selectors: String) -> Bool?
    func justInnerHTML() -> String?
    /// true: handled (the host replaced the children itself).
    func justSetInnerHTML(_ html: String) -> Bool
    func justOuterHTML() -> String?
    func justBoundingClientRect() -> (x: Double, y: Double, width: Double, height: Double)?
    /// Rendered boxes in content order. The default reports the single box supplied by justBoundingClientRect.
    func justClientRects() -> [JustLayoutRect]
}

nonisolated public extension JustHostNode {
    func justElement(withID id: String) -> JustHostNode?? { nil }
    var justShadowHost: JustHostNode? { nil }
    var justTemplateContent: JustHostNode? { nil }
    var justAttachedShadowRoot: JustHostNode? { nil }
    var justShadowOptions: JustShadowOptions? { nil }
    func justAttachShadow(_ options: JustShadowOptions) -> JustHostNode? { nil }
    var justIsClosedShadowRoot: Bool { false }
    var justAssignedSlot: JustHostNode? { nil }
    var justSlotAssignedNodes: [JustHostNode] {
        guard let host = justDOMRoot(self).justShadowHost else { return [] }
        var assigned: [JustHostNode] = []
        var child = host.justFirstChild
        while let node = child {
            if node.justAssignedSlot === self { assigned.append(node) }
            child = node.justNextSibling
        }
        return assigned
    }
    var justLastChild: JustHostNode? {
        var c = justFirstChild
        while let n = c, let next = n.justNextSibling { c = next }
        return c
    }
    var justPreviousSibling: JustHostNode? {
        guard let p = justParent else { return nil }
        var prev: JustHostNode? = nil, c = p.justFirstChild
        while let n = c { if n === self { return prev }; prev = n; c = n.justNextSibling }
        return nil
    }
    func justAdopt(into document: JustHostNode) {}
    var justLocalName: String { "" }
    var justNamespaceURI: String? { nil }
    var justPrefix: String? { nil }
    var justAttributes: [JustHostAttribute] { [] }
    func justAttribute(namespaceURI: String?, localName: String) -> JustHostAttribute? {
        justAttributes.first { $0.namespaceURI == namespaceURI && $0.localName == localName }
    }
    func justSetAttribute(_ attribute: JustHostAttribute) {}
    func justRemoveAttribute(namespaceURI: String?, localName: String) {}
    var justPublicId: String { "" }
    var justSystemId: String { "" }
    func justCreateElement(localName: String, namespaceURI: String?, prefix: String?) -> JustHostNode? { nil }
    func justCreateText(_ data: String) -> JustHostNode? { nil }
    func justCreateComment(_ data: String) -> JustHostNode? { nil }
    func justCreateFragment() -> JustHostNode? { nil }
    func justCreateDocumentType(name: String, publicId: String, systemId: String) -> JustHostNode? { nil }
    func justCreateDocument(contentType: String, url: String) -> JustHostNode? { nil }
    func justParseHTMLDocument(_ source: String, url: String) -> JustHostNode? { nil }
    var justURL: String { "about:blank" }
    var justBaseURL: String { justURL }
    var justContentType: String { "text/html" }
    var justCompatMode: String {
        guard justContentType == "text/html" else { return "CSS1Compat" }
        var child = justFirstChild
        while let node = child {
            if node.justKind == .documentType { return "CSS1Compat" }
            child = node.justNextSibling
        }
        return "BackCompat"
    }
    var justActiveElement: JustHostNode? { nil }
    func justQuerySelectorAll(_ selectors: String, firstOnly: Bool) -> JustHostQuery { .unsupported }
    func justMatches(_ selectors: String) -> Bool? { nil }
    func justInnerHTML() -> String? { nil }
    func justSetInnerHTML(_ html: String) -> Bool { false }
    func justOuterHTML() -> String? { nil }
    func justBoundingClientRect() -> (x: Double, y: Double, width: Double, height: Double)? { nil }
    func justClientRects() -> [JustLayoutRect] {
        guard let box = justBoundingClientRect() else { return [] }
        return [JustLayoutRect(x: box.x, y: box.y, width: box.width, height: box.height)]
    }
}

/// A change made by script, reported after it happened (`JustContext.domMutationHook`).
nonisolated public struct JustDOMMutation {
    public enum Kind: Sendable { case childList, attributes, characterData, shadowRoot }
    public let kind: Kind
    public let target: JustHostNode
    /// The roots inserted by a child-list mutation, in tree order.
    public let addedNodes: [JustHostNode]
    /// `.attributes`: the attribute's local name.
    public let attributeName: String?
}

/// Per-realm DOM state (`JustHostState.page`): the document, the wrapper map, the version counter.
/// Released by `justDOMPageRelease` before the realm's IDL cache goes (justRealmDestroy / justHeapDestroy /
/// JustRuntime.teardown).
nonisolated final class JustDOMPage {
    var document: JustHostNode?
    var documentReadyState: JustDocumentReadyState = .complete
    var visibility: JustDocumentVisibility = .hidden
    var windowEvents: JustEventTargetImpl?
    weak var windowHandlerBody: (any JustHostNode)?
    var mutations: JustHostMutationState?
    /// node -> wrapper bits; the map owns +1 on each wrapper.
    var wrappers: [ObjectIdentifier: UInt64] = [:]
    var version: UInt64 = 1
    var mutationHook: ((JustDOMMutation) -> Void)?
    var hitTest: ((Double, Double) -> [JustHostNode]?)?
    var styleSheets: [ObjectIdentifier: JustInlineStyleSheet] = [:]
    var styleSheetHook: ((JustHostNode, JustStyleSheetChange) -> Void)?
    var adoptedStyleSheets: [UInt64: JustAdoptedSheetList] = [:]
    var adoptedStyleSheetsHook: ((JustHostNode, [JustAdoptedSheetSnapshot]) -> Void)?
    var fontHost: JustFontHost?
    var imageHost: JustImageHost?
    var imageDecodes: [UUID: JustImageDecodeRequest] = [:]
    var pendingDetachedImageSources: Set<ObjectIdentifier> = []
    weak var activeFontSet: JustFontFaceSet?
    weak var elementGeometryHost: (any JustElementGeometryHost)?
    weak var frameHost: (any JustFrameHost)?
    /// BRG-06 and friends: return true to keep a wrapper the sweep would drop (e.g. it has event listeners).
    var sweepVetoes: [(UnsafeMutablePointer<JustObject>) -> Bool] = []
    var sweepThreshold = 1024
    var sweeps = 0
    /// Interface ids of the realm's table, looked up by name once (the table order changes as overlays are added).
    var ids: JustDOMIDs?
    var elementInterfaces: [String: Int] = [:]
    var forms: JustFormsState?
    var attrNodes: [ObjectIdentifier: [JustWeakAttr]] = [:]
    /// DOM-25: live ranges, NodeIterators and the document's Selection (DOM/Range.swift).
    var live: JustDOMLiveState?
    /// BRG-18: media element records (DOM/HTMLMediaElement+Host.swift); released with the page.
    var media: JustMediaRealmState?
    var canvas: JustCanvasRealmState?
    var canvasBlobRequests: [UUID: JustCanvasBlobRequest] = [:]
    /// DOM-09: script elements and parser-driven script scheduling.
    var scripts: JustScriptRegistry?
    var customElements: JustCustomElementRegistry?
    var released = false
    init() {}
}

nonisolated func justDOMPage(_ h: JustHeapPtr) -> JustDOMPage {
    let st = justHostState(h.pointee.realm)
    if let p = st.page { return p }
    let p = JustDOMPage(); st.page = p
    return p
}

/// Drops the page of realm `r`: every wrapper the map holds is released.
nonisolated func justDOMPageRelease(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    guard let st = justHostStateIfAny(r), let p = st.page else { return }
    st.page = nil
    p.released = true
    p.mutations?.release(h)
    p.mutations = nil
    if let events = p.windowEvents {
        p.windowEvents = nil
        events.obj = nil
        events.release(h)
    }
    if let m = p.media { p.media = nil; justMediaRealmRelease(h, m) }   // BRG-18: play promises, MediaError objects
    let ws = p.wrappers; p.wrappers = [:]
    p.attrNodes.removeAll()
    for (_, bits) in ws { justFree(h, JustValue(bits: bits)) }
    p.forms = nil
    p.hitTest = nil
    let sheets = p.styleSheets
    p.styleSheets.removeAll()
    for sheet in sheets.values { sheet.unroot(h) }
    p.styleSheetHook = nil
    let adoptedSheets = p.adoptedStyleSheets
    p.adoptedStyleSheets.removeAll()
    for list in adoptedSheets.values { justFree(h, list.proxy) }
    p.adoptedStyleSheetsHook = nil
    p.fontHost = nil
    p.imageHost = nil
    p.pendingDetachedImageSources.removeAll()
    let imageDecodes = p.imageDecodes
    p.imageDecodes.removeAll()
    for request in imageDecodes.values { justFree(h, request.promise) }
    justCanvasReleaseBlobRequests(h, p)
    p.activeFontSet = nil
    p.document = nil; p.mutationHook = nil; p.sweepVetoes = []
    if let l = p.live { p.live = nil; l.release(h) }
    p.scripts?.release()
    p.scripts = nil
    p.customElements?.release(h)
    p.customElements = nil
}

nonisolated func justDOMPagesReleaseAll(_ h: JustHeapPtr) {
    for i in 0..<256 { if let r = h.pointee.realms[i] { justDOMPageRelease(h, r) } }
}

// MARK: - Embedding API

nonisolated extension JustContext {
    /// Makes `document` this realm's document: `globalThis.document` (an accessor, like WebKit's
    /// [LegacyUnforgeable] Window.document) returns its wrapper. Needs the window web surface
    /// (`JustOptions.globalScope = .window`).
    public func attachDocument(_ document: JustHostNode, readyState: JustDocumentReadyState = .complete,
                               visibility: JustDocumentVisibility = .visible) {
        withRealm {
            precondition(document.justKind == .document, "attachDocument: not a document node")
            let page = justDOMPage(h)
            if page.document !== document, !page.canvasBlobRequests.isEmpty { justCanvasReleaseBlobRequests(h, page) }
            page.document = document
            page.documentReadyState = readyState
            page.visibility = visibility
            page.version &+= 1
            justDOMInstallWindowContentEventHandlers(h, page)
            let g = realm.pointee.global
            let getter = justNewNative(h, justDOMDocumentGetter, name: justStaticAtom(h, "get document"), length: 0)
            _ = justDefineAccessor(h, g, justStaticAtom(h, "document"), getter: getter, setter: .undefined, flags: JP.enumerable)
        }
    }

    /// The JS wrapper of a host node (owned), creating it if needed. Undefined without the window surface.
    public func wrap(_ node: JustHostNode) -> JustValue {
        withRealm {
            guard justIDLCache(h) != nil else { return .undefined }
            return justDOMWrap(h, node)
        }
    }

    /// The host node behind a wrapper (borrowed value), nil when `value` is not a Node wrapper.
    public func hostNode(_ value: JustValue) -> JustHostNode? {
        withRealm { justDOMHostNode(h, value) }
    }

    /// The host changed its tree itself: live collections and cached selector state are recomputed.
    public func domTreeDidChange() {
        live()
        guard let page = justHostStateIfAny(realm)?.page else { return }
        page.version &+= 1
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        justDOMInstallWindowContentEventHandlers(h, page)
    }

    /// Called after every script-made DOM change in this realm.
    public var domMutationHook: ((JustDOMMutation) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.mutationHook }
        set { withRealm { justDOMPage(h).mutationHook = newValue } }
    }

    /// Drops wrappers that hold no JS-visible state and that nothing but the map references (they are recreated on
    /// demand, unobservably). Returns how many were dropped. Also runs on its own as the map grows.
    @discardableResult public func sweepDOMWrappers() -> Int {
        withRealm {
            guard let p = justHostStateIfAny(realm)?.page else { return 0 }
            return justDOMSweep(h, p)
        }
    }

    /// Number of live node wrappers in this realm's map (diagnostics, tests).
    public var domWrapperCount: Int { justHostStateIfAny(realm)?.page?.wrappers.count ?? 0 }
}

nonisolated let justDOMDocumentGetter: JustNativeFn = { hp, _, _, _, _ in
    let h = justHeap(hp)
    guard let d = justDOMPage(h).document, justIDLCache(h) != nil else { return JustValue.undefined.bits }
    return justDOMWrap(h, d).bits
}
