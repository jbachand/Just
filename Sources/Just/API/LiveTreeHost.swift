// LiveTreeHost.swift — `JustLiveHostNode`: a `JustLiveTree` node as Just's DOM host object (`JustHostNode`,
// Page/HostDOM.swift), so page scripts run on the same tree a renderer reads.
//
// * Identity: `tree.hostNode(for:)` returns one object per live node (LiveTree.swift, HOST NODES); Just's wrapper
//   map is keyed by the object, so `===` and wrapper identity hold. A dead id gets no object.
// * Lifetime: the object holds the tree strongly and one reference on its node (dropped in deinit). Just's wrappers
//   hold the object, so a node a script can reach stays alive even after it leaves the tree; one nothing references
//   dies with its last reference. Factory results start owned by the object alone (the tree's hold is ended).
// * Threads: every member is one or more tree calls; members that read more than once take `tree.withLock`.
// * Semantics follow the app's DOMNode adapter: the tree's own parser for innerHTML (scripts already started), its
//   serializer for innerHTML / outerHTML, its selector matcher (an invalid list is `.invalid`), its shadow roots,
//   slots and template contents. Just has done every DOM validity check before a write reaches here.
// * Parsed foreign attributes report their namespace (xlink / xml / xmlns, HTML §13.2.6.1); `setAttributeNS` keeps
//   any namespace and prefix.

import Foundation

nonisolated public final class JustLiveHostNode: JustHostNode, @unchecked Sendable {
    /// Strong: a host node can outlive every other owner of the tree (Just's wrapper map holds it), and its deinit
    /// needs the tree. The tree's cache entry is weak, so there is no cycle.
    public let tree: JustLiveTree
    public let id: JustLiveID

    init(tree: JustLiveTree, id: JustLiveID) { self.tree = tree; self.id = id }

    deinit { if !id.isNone { tree.hostNodeDidDeinit(id) } }

    /// Per-node state (forms) is keyed by the arena id, not this object: the object is recreated once released, the
    /// id's generation changes when the slot is freed (`JUST_LIVETREE_STATE_KEY_LEGACY=1`: keyed by the object).
    public var justStateKey: JustHostNodeKey {
        if id.isNone || JustLiveHostNode.stateKeyLegacy { return JustHostNodeKey(owner: ObjectIdentifier(self), node: 0) }
        return JustHostNodeKey(owner: ObjectIdentifier(tree), node: id.raw)
    }
    public var justStateKeyIsLive: (() -> Bool)? {
        if id.isNone || JustLiveHostNode.stateKeyLegacy { return nil }
        let i = id
        return { [weak tree] in tree?.isAlive(i) ?? false }
    }
    static let stateKeyLegacy: Bool = {
        let on = ProcessInfo.processInfo.environment["JUST_LIVETREE_STATE_KEY_LEGACY"] == "1"
        if on { print("[JustLiveTree] form state keyed by host object (JUST_LIVETREE_STATE_KEY_LEGACY=1)") }
        return on
    }()

    /// A stand-in that is no node (`id == .none`): it answers like an empty, parentless comment and ignores writes.
    /// For callers that must return a host object for a node that is gone; it is not cached and not `===` to anything.
    public static func placeholder(in tree: JustLiveTree) -> JustLiveHostNode { JustLiveHostNode(tree: tree, id: .none) }

    @inline(__always) private func host(_ id: JustLiveID?) -> JustHostNode? { id.flatMap { tree.hostNode(for: $0) } }
    /// The id of a host node of this tree (nil for another tree's node or another host type).
    @inline(__always) private func live(_ n: JustHostNode?) -> JustLiveID? {
        guard let x = n as? JustLiveHostNode, x.tree === tree, !x.id.isNone else { return nil }
        return x.id
    }

    public var justKind: JustHostNodeKind {
        switch tree.nodeType(id) {
        case .element: return .element
        case .text: return .text
        case .processingInstruction: return .processingInstruction
        case .document: return .document
        case .documentType: return .documentType
        case .documentFragment, .shadowRoot: return .documentFragment
        case .comment, .none: return .comment
        }
    }

    // MARK: Tree (read)

    public var justParent: JustHostNode? { host(tree.parent(id)) }        // a shadow root's parent is nil
    public var justFirstChild: JustHostNode? { host(tree.firstChild(id)) }
    public var justLastChild: JustHostNode? { host(tree.lastChild(id)) }
    public var justPreviousSibling: JustHostNode? { host(tree.previousSibling(id)) }
    public var justNextSibling: JustHostNode? { host(tree.nextSibling(id)) }

    public var justOwnerDocument: JustHostNode? {
        tree.withLock {
            switch tree.nodeType(id) {
            case .document, .none: return nil
            default: break
            }
            if let d = tree.ownerDocument(id) { return host(d) }
            // A node made without one: the document at the top of its (shadow-including) tree, if any.
            guard let top = tree.root(id, composed: true), tree.nodeType(top) == .document else { return nil }
            return host(top)
        }
    }

    public var justShadowHost: JustHostNode? { host(tree.shadowHost(id)) }
    public var justTemplateContent: JustHostNode? { host(tree.templateContent(id)) }
    public var justAttachedShadowRoot: JustHostNode? { host(tree.shadowRoot(id)) }
    public var justShadowOptions: JustShadowOptions? {
        guard let i = tree.shadowInfo(id) else { return nil }
        return JustShadowOptions(open: i.open, delegatesFocus: i.delegatesFocus, manualAssignment: i.manualAssignment,
                                 clonable: i.clonable, serializable: i.serializable, declarative: i.declarative)
    }
    public func justAttachShadow(_ options: JustShadowOptions) -> JustHostNode? { host(tree.attachShadow(id, options)) }
    public var justIsClosedShadowRoot: Bool { tree.shadowInfo(id).map { !$0.open } ?? false }
    public var justAssignedSlot: JustHostNode? { host(tree.assignedSlot(id)) }
    public var justSlotAssignedNodes: [JustHostNode] {
        tree.withLock { tree.isSlot(id) ? tree.assignedNodes(id).compactMap { host($0) } : [] }
    }

    // MARK: Tree (write; Just has done the checks)

    public func justInsertChild(_ child: JustHostNode, before ref: JustHostNode?) {
        guard let c = live(child) else { return }
        tree.insert(c, into: id, before: live(ref))
    }

    public func justRemoveChild(_ child: JustHostNode) {
        guard let c = live(child) else { return }
        tree.withLock {
            guard tree.parent(c) == id else { return }
            tree.remove(c, hold: false)     // the caller's host node keeps it alive
        }
    }

    public func justAdopt(into document: JustHostNode) {
        guard let d = live(document) else { return }
        tree.adopt(id, into: d)
    }

    // MARK: Element

    public var justLocalName: String {
        tree.withLock {
            switch tree.nodeType(id) {
            case .element: return tree.localName(id) ?? ""
            case .documentType: return tree.doctypeName(id)
            default: return ""
            }
        }
    }
    public var justNamespaceURI: String? { tree.namespaceURI(id) }
    public var justPrefix: String? { tree.elementPrefix(id) }
    public var justAttributes: [JustHostAttribute] { tree.hostAttributes(id) }
    public func justAttribute(namespaceURI: String?, localName: String) -> JustHostAttribute? {
        tree.hostAttribute(id, namespaceURI: namespaceURI, localName: localName)
    }
    public func justSetAttribute(_ attribute: JustHostAttribute) { tree.setHostAttribute(id, attribute) }
    public func justRemoveAttribute(namespaceURI: String?, localName: String) {
        tree.removeHostAttribute(id, namespaceURI: namespaceURI, localName: localName)
    }

    // MARK: CharacterData / DocumentType

    public var justData: String {
        get { tree.data(id) ?? "" }
        set { tree.setData(id, newValue) }
    }
    public var justPublicId: String { tree.doctypePublicId(id) }
    public var justSystemId: String { tree.doctypeSystemId(id) }

    // MARK: Document factories (nil on anything but a document)

    @inline(__always) private var isDocument: Bool { tree.nodeType(id) == .document }
    /// Runs a factory on this document and hands its held result to a new host node (the tree's hold ends).
    private func made(_ make: () -> JustLiveID) -> JustHostNode? {
        tree.withLock {
            guard isDocument else { return nil }
            return tree.hostNodeTakingHold(make())
        }
    }

    public func justCreateElement(localName: String, namespaceURI: String?, prefix: String?) -> JustHostNode? {
        // Just passes the name already case-processed; nil namespace is the null namespace ("" here).
        made { tree.createElement(localName, namespaceURI: namespaceURI ?? "", preservingCase: true, prefix: prefix, ownerDocument: id) }
    }
    public func justCreateText(_ data: String) -> JustHostNode? { made { tree.createText(data, ownerDocument: id) } }
    public func justCreateComment(_ data: String) -> JustHostNode? { made { tree.createComment(data, ownerDocument: id) } }
    public func justCreateFragment() -> JustHostNode? { made { tree.createFragment(ownerDocument: id) } }
    public func justCreateDocumentType(name: String, publicId: String, systemId: String) -> JustHostNode? {
        made { tree.createDocumentType(name: name, publicId: publicId, systemId: systemId, ownerDocument: id) }
    }
    public func justCreateDocument(contentType: String, url: String) -> JustHostNode? {
        made {
            let d = tree.createDocument()
            tree.setDocumentURL(d, url, contentType: contentType)
            return d
        }
    }
    public func justParseHTMLDocument(_ source: String, url: String) -> JustHostNode? {
        made {
            let d = tree.parseDetachedDocument(source, scriptingEnabled: false)
            tree.setDocumentURL(d, url, contentType: "text/html")
            return d
        }
    }

    public var justURL: String { tree.documentURL(id) ?? "about:blank" }
    public var justBaseURL: String { tree.documentBaseURL(id) ?? justURL }
    public var justContentType: String { tree.documentContentType(id) ?? "text/html" }
    public var justCompatMode: String {
        tree.withLock { justContentType == "text/html" && tree.quirksMode(id) == .quirks ? "BackCompat" : "CSS1Compat" }
    }
    /// As the app's adapter: the first `<body>` (Just puts its own focus tracking in front of this).
    public var justActiveElement: JustHostNode? {
        tree.withLock { isDocument ? host(tree.querySelector(id, "body")) : nil }
    }

    public func justBoundingClientRect() -> (x: Double, y: Double, width: Double, height: Double)? {
        guard let r = tree.layoutRects(id, .bounds).first else { return nil }
        return (r.x, r.y, r.width, r.height)
    }
    public func justClientRects() -> [JustLayoutRect] { tree.layoutRects(id, .fragments) }

    // MARK: Fast paths (the tree's selector matcher, serializer and fragment parser)

    public func justQuerySelectorAll(_ selectors: String, firstOnly: Bool) -> JustHostQuery {
        tree.withLock {
            guard tree.isValidSelector(selectors) else { return .invalid }
            if firstOnly { return .nodes(host(tree.querySelector(id, selectors)).map { [$0] } ?? []) }
            return .nodes(tree.querySelectorAll(id, selectors).compactMap { host($0) })
        }
    }

    /// getElementById through the id map of a document or shadow root; elsewhere Just walks.
    public func justElement(withID elementID: String) -> JustHostNode?? {
        tree.withLock {
            switch tree.nodeType(id) {
            case .document, .shadowRoot: return .some(host(tree.elementByID(elementID, in: id)))
            default: return nil
            }
        }
    }

    public func justMatches(_ selectors: String) -> Bool? { tree.matches(id, selectors) }

    public func justInnerHTML() -> String? { tree.innerHTML(id) }

    public func justSetInnerHTML(_ html: String) -> Bool {
        tree.withLock {
            switch tree.nodeType(id) {
            case .element, .shadowRoot:
                tree.setInnerHTML(id, html)       // the fragment parser marks its scripts already started
                return true
            case .documentFragment:
                // A plain fragment has no context element: parse as in `<body>`, then replace the children.
                let frag = tree.parseFragment(html)
                tree.removeAllChildren(id)
                tree.insert(frag, into: id)
                tree.release(frag)
                return true
            default:
                return false
            }
        }
    }

    public func justOuterHTML() -> String? { tree.outerHTML(id) }
}
