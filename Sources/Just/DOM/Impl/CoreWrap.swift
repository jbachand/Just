// DOM/Impl/CoreWrap.swift — DOM-19: wrappers of host nodes, the per-realm wrapper map and its sweep, and the payload
// of the live NodeList / HTMLCollection objects.
//
// * A node wrapper's payload is a retained `JustDOMNodeBox` (Swift object holding the host node strongly). The class
//   finalize releases it, so a wrapper can outlive the page (the map entry is gone, the node stays valid).
// * The page's map (`JustDOMPage.wrappers`) owns +1 on every wrapper: one host node = one wrapper while the entry lives.
// * The sweep drops entries whose wrapper holds no JS-visible state and that nothing but the map references; they are
//   recreated on demand (same prototype, no own properties or listeners, extensible, no weak references or veto).
// * Collections hold the HOST node they are rooted at (not its wrapper), so a cached `childNodes` on a wrapper never
//   makes a JS cycle. Live ones recompute when the page version moves (every script mutation bumps it, and so does
//   `JustContext.domTreeDidChange()`).

import Foundation

/// HTML-DOCUMENT: `JUST_HTML_DOCUMENT_LEGACY=1` = HTML documents wrap as Document and no HTMLDocument interface.
nonisolated let justHTMLDocumentLegacy = ProcessInfo.processInfo.environment["JUST_HTML_DOCUMENT_LEGACY"] == "1"

/// Interface ids of the core DOM in the realm's table.
nonisolated struct JustDOMIDs {
    var node = -1, document = -1, xmlDocument = -1, htmlDocument = -1, fragment = -1, doctype = -1, element = -1, characterData = -1, text = -1, comment = -1
    var nodeList = -1, htmlCollection = -1, attribute = -1, shadowRoot = -1
}

nonisolated func justDOMIDs(_ h: JustHeapPtr) -> JustDOMIDs {
    let page = justDOMPage(h)
    if let ids = page.ids { return ids }
    var ids = JustDOMIDs()
    ids.node = justIDLInterfaceId(h, "Node") ?? -1
    ids.document = justIDLInterfaceId(h, "Document") ?? -1
    ids.xmlDocument = justIDLInterfaceId(h, "XMLDocument") ?? -1
    if !justHTMLDocumentLegacy { ids.htmlDocument = justIDLInterfaceId(h, "HTMLDocument") ?? -1 }
    ids.fragment = justIDLInterfaceId(h, "DocumentFragment") ?? -1
    ids.shadowRoot = justIDLInterfaceId(h, "ShadowRoot") ?? -1
    ids.doctype = justIDLInterfaceId(h, "DocumentType") ?? -1
    ids.element = justIDLInterfaceId(h, "Element") ?? -1
    ids.characterData = justIDLInterfaceId(h, "CharacterData") ?? -1
    ids.text = justIDLInterfaceId(h, "Text") ?? -1
    ids.comment = justIDLInterfaceId(h, "Comment") ?? -1
    ids.nodeList = justIDLInterfaceId(h, "NodeList") ?? -1
    ids.htmlCollection = justIDLInterfaceId(h, "HTMLCollection") ?? -1
    ids.attribute = justIDLInterfaceId(h, "Attr") ?? -1
    page.ids = ids
    return ids
}

/// The payload of a node wrapper.
nonisolated final class JustDOMNodeBox: JustEventTargetImpl {
    let node: JustHostNode
    // The host's parent and ownerDocument links can be weak. A live wrapper keeps its document alive.
    var ownerDocument: JustHostNode?
    let shadowHost: JustHostNode?
    var customElement: JustCustomElementDefinition?
    var customElementUpgradeAttempted = false
    var canvas2DContext: JustRetained?
    init(_ node: JustHostNode) {
        self.node = node
        ownerDocument = node.justOwnerDocument
        shadowHost = node.justKind == .documentFragment ? node.justShadowHost : nil
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        canvas2DContext?.trace(visit, ctx)
    }

    override func release(_ h: JustHeapPtr) {
        var context = canvas2DContext
        canvas2DContext = nil
        context?.release(h)
        super.release(h)
    }
}

/// Finalize of collections: the payload is an `Unmanaged` retained Swift object.
nonisolated let justDOMSwiftPayloadFinalize: JustFinalizeFn = { _, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    Unmanaged<AnyObject>.fromOpaque(p).release()
    o.pointee.a = 0
}

nonisolated func justDOMInterfaceFor(_ h: JustHeapPtr, _ node: JustHostNode, _ ids: JustDOMIDs) -> Int {
    switch node.justKind {
    case .element:
        return justHTMLElementInterfaceFor(h, node) ?? ids.element
    case .attribute: return ids.attribute
    case .text, .cdataSection: return ids.text
    case .comment: return ids.comment
    case .processingInstruction: return ids.characterData
    case .document:
        // HTML-DOCUMENT: an HTML document is an HTMLDocument (WebKit, HTML §3.1.1), other documents XMLDocument.
        if node.justContentType == "text/html" { return ids.htmlDocument >= 0 ? ids.htmlDocument : ids.document }
        return ids.xmlDocument < 0 ? ids.document : ids.xmlDocument
    case .documentType: return ids.doctype
    case .documentFragment: return node.justShadowHost != nil && ids.shadowRoot >= 0 ? ids.shadowRoot : ids.fragment
    }
}

/// The wrapper of `node` (owned), made on first use. `.undefined` when the realm has no DOM interfaces.
nonisolated func justDOMWrap(_ h: JustHeapPtr, _ node: JustHostNode, newTarget: JustValue = .undefined) -> JustValue {
    let page = justDOMPage(h)
    let key = ObjectIdentifier(node)
    if let bits = page.wrappers[key] { let v = JustValue(bits: bits); justDup(v); return v }
    if let v = justDOMWrapperInOtherRealm(h, key) { return v }
    let ids = justDOMIDs(h)
    let id = justDOMInterfaceFor(h, node, ids)
    if id < 0 { return .undefined }
    let box = JustDOMNodeBox(node)
    let cls = justIDLWrapperClass(h, id, finalize: justImplFinalize, trace: justImplTrace)
    let payload = Unmanaged<JustWrapperImpl>.passRetained(box).toOpaque()
    let v = justIDLNewWrapper(h, id, payload: payload, cls: cls, newTarget: newTarget)
    if v.isException { Unmanaged<JustWrapperImpl>.fromOpaque(payload).release(); return v }
    box.obj = v.objPtr
    page.wrappers[key] = v.bits                       // the map's +1 is the new object's own count
    justDup(v)
    justDOMInstallContentEventHandlers(h, box)
    if page.wrappers.count >= page.sweepThreshold {
        _ = justDOMSweep(h, page)
        page.sweepThreshold = max(1024, page.wrappers.count * 2)
    }
    return v
}

/// FIX-REALMCALL (WebKit: one wrapper per node per world, shared by the world's realms): a node already wrapped by
/// another realm's page keeps that wrapper, e.g. after it moves into an iframe's document (owned, nil = none).
nonisolated func justDOMWrapperInOtherRealm(_ h: JustHeapPtr, _ key: ObjectIdentifier) -> JustValue? {
    let cur = Int(h.pointee.realmIndex)
    for i in 0..<256 where i != cur {
        guard let r = h.pointee.realms[i], let p = justHostStateIfAny(r)?.page, !p.released,
              let bits = p.wrappers[key] else { continue }
        let v = JustValue(bits: bits); justDup(v); return v
    }
    return nil
}

/// Preserves existing wrappers across adoption and updates their retained document.
nonisolated func justDOMAdopt(_ h: JustHeapPtr, _ node: JustHostNode, into document: JustHostNode) {
    guard node.justOwnerDocument !== document else { return }
    let oldDocument = node.justOwnerDocument
    if oldDocument != nil { justClearAdoptedCSSOnDocumentChange(h, node) }
    node.justAdopt(into: document)
    let page = justDOMPage(h)
    func update(_ changed: JustHostNode) {
        if changed.justKind == .element, let root = changed.justAttachedShadowRoot {
            update(root)
            justDOMForEachDescendant(root, update)
        }
        let key = ObjectIdentifier(changed)
        for entry in page.attrNodes[key] ?? [] {
            if let attribute = entry.node, attribute.element === changed {
                attribute.document = document
                update(attribute)
            }
        }
        if let bits = page.wrappers[key] {
            justImplOf(JustValue(bits: bits).objPtr, JustDOMNodeBox.self).ownerDocument = document
        } else if let wrapper = justDOMWrapperInOtherRealm(h, key) {
            justImplOf(wrapper.objPtr, JustDOMNodeBox.self).ownerDocument = document
            justFree(h, wrapper)
        }
    }
    update(node)
    justDOMForEachDescendant(node, update)
    if let oldDocument { justCustomAdopted(h, node, oldDocument: oldDocument, newDocument: document) }
}

/// `node`'s wrapper or null (owned).
@inline(__always) nonisolated func justDOMWrapOrNull(_ h: JustHeapPtr, _ node: JustHostNode?) -> JustValue {
    guard let n = node else { return .null }
    return justDOMWrap(h, n)
}

/// The host node behind a node wrapper (any realm's), nil otherwise.
nonisolated func justDOMHostNode(_ h: JustHeapPtr, _ v: JustValue) -> JustHostNode? {
    guard v.isObj, justIsImplWrapper(h, v.objPtr) else { return nil }
    return justDOMNodeOf(v.objPtr)
}

/// The host node of a wrapper object (the generated code has already brand-checked it as a Node).
@inline(__always) nonisolated func justDOMNodeOf(_ o: UnsafeMutablePointer<JustObject>) -> JustHostNode? {
    guard justIDLWrapperID(o) >= 0, let p = justHostPayload(o) else { return nil }
    return (Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue() as? JustDOMNodeBox)?.node
}

/// Drops the map entries whose wrapper nothing else references and that hold no JS-visible state.
nonisolated func justDOMSweep(_ h: JustHeapPtr, _ page: JustDOMPage) -> Int {
    var drop: [ObjectIdentifier] = []
    for (k, bits) in page.wrappers {
        let v = JustValue(bits: bits)
        let o = v.objPtr
        if o.pointee.rc != 1 { continue }
        let box = justImplOf(o, JustDOMNodeBox.self)
        if !box.listeners.isEmpty || box.customElementUpgradeAttempted { continue }
        // A canvas with a DOM parent can be rediscovered by walking that tree
        // while no JavaScript reference to the element wrapper is held.
        if box.canvas2DContext != nil, box.node.justParent != nil { continue }
        let sh = o.pointee.shape
        if sh.pointee.count != 0 || sh.pointee.flags & (JustShapeFlags.nonExtensible | JustShapeFlags.isDict) != 0 { continue }
        if o.pointee.flags & JustObjFlags.hasWeakRefs != 0 { continue }
        let id = justIDLWrapperID(o)
        if id < 0 { continue }
        if Int(o.pointee.realm) != Int(h.pointee.realm.pointee.index) { continue }
        if sh.pointee.proto != justIDLPrototype(h, id) { continue }
        if page.sweepVetoes.contains(where: { $0(o) }) { continue }
        drop.append(k)
    }
    for k in drop {
        if let bits = page.wrappers.removeValue(forKey: k) { justFree(h, JustValue(bits: bits)) }
    }
    page.mutations?.sweep(h)
    page.sweeps += 1
    if !page.attrNodes.isEmpty {
        page.attrNodes = page.attrNodes.compactMapValues { entries in
            let attached = entries.filter { $0.node?.element != nil }
            return attached.isEmpty ? nil : attached
        }
    }
    return drop.count
}

// MARK: - Collections

nonisolated let justCollectionVersionLegacy = ProcessInfo.processInfo.environment["JUST_COLLECTION_VERSION_LEGACY"] == "1"

nonisolated let justAllElementsQueryLegacy = ProcessInfo.processInfo.environment["JUST_ALL_ELEMENTS_QUERY_LEGACY"] == "1"
nonisolated let justCollectionDebug = ProcessInfo.processInfo.environment["JUST_COLLECTION_DEBUG"] == "1"

nonisolated final class JustDOMCollection {
    enum Kind {
        case childNodes                     // NodeList, live
        case children                       // HTMLCollection, live
        case tagName(String)                // HTMLCollection, live (qualified name; "*" = all; HTML elements match lowercased)
        case className([String])            // HTMLCollection, live
        case name(String)                   // NodeList (getElementsByName), live
        case scripts                        // HTMLCollection of HTML script elements, live
        case htmlElements(Set<String>, requiring: String?)
        case formControls                   // HTMLFormControlsCollection, live
        case formNamed(String, includeImages: Bool)   // RadioNodeList, live
        case fieldsetControls               // HTMLCollection, live
        case selectOptions                  // HTMLOptionsCollection, live
        case selectedOptions                // HTMLCollection, live
        case table(JustTableCollection)     // HTMLCollection, live
        case snapshot                       // NodeList (querySelectorAll), static
        case windowNamed(String)            // HTMLCollection of the window's named objects, live
    }
    let root: JustHostNode
    let kind: Kind
    var version: UInt64 = 0
    var items: [JustHostNode] = []
    init(root: JustHostNode, kind: Kind, items: [JustHostNode] = []) {
        self.root = root; self.kind = kind; self.items = items
    }

    func refresh(_ page: JustDOMPage) {
        if case .snapshot = kind { return }
        // A child list changes only with a child-list mutation: attribute and text writes between reads of
        // `childNodes[i]` / `children.length` no longer re-walk it. `JUST_COLLECTION_VERSION_LEGACY=1` = any change.
        let now: UInt64
        switch kind {
        // Tag names never change, so a tag / script / attribute-free element filter depends on child lists only.
        case .childNodes, .children, .tagName, .scripts, .htmlElements(_, requiring: nil):
            now = justCollectionVersionLegacy ? page.version : page.childListVersion
        default: now = page.version
        }
        if version == now && version != 0 { return }
        if justCollectionDebug { print("[JustCollection] refresh \(kind)") }
        version = now
        items.removeAll(keepingCapacity: true)
        switch kind {
        case .childNodes:
            var c = root.justFirstChild
            while let n = c { items.append(n); c = n.justNextSibling }
        case .children:
            var c = root.justFirstChild
            while let n = c { if n.justKind == .element { items.append(n) }; c = n.justNextSibling }
        case .tagName(let q):
            // `*`: every element descendant in tree order, from the host in one call when it runs selectors
            // (one host call per node before; a script re-reading `getElementsByTagName('*')` while the page grows
            // walked the whole document on each read). `JUST_ALL_ELEMENTS_QUERY_LEGACY=1` = the walk.
            if q == "*", !justAllElementsQueryLegacy, case .nodes(let found) = root.justQuerySelectorAll("*", firstOnly: false) {
                items = found
                return
            }
            let lower = q.lowercased()
            justDOMForEachDescendant(root) { n in
                guard n.justKind == .element else { return }
                if q == "*" { items.append(n); return }
                let qn = justDOMQualifiedName(n)
                if n.justNamespaceURI == justHTMLNamespace { if qn == lower { items.append(n) } } else if qn == q { items.append(n) }
            }
        case .scripts:
            justDOMForEachDescendant(root) { n in
                if justScriptIsHTMLScript(n) { items.append(n) }
            }
        case .htmlElements(let tags, let attribute):
            justDOMForEachDescendant(root) { node in
                guard node.justKind == .element, justDOMIsHTML(node), tags.contains(node.justLocalName) else { return }
                if let attribute, justDOMAttr(node, attribute) == nil { return }
                items.append(node)
            }
        case .className(let classes):
            if classes.isEmpty { return }
            justDOMForEachDescendant(root) { n in
                guard n.justKind == .element else { return }
                let have = justDOMSplitSpaces(justDOMAttr(n, "class") ?? "")
                if classes.allSatisfy({ have.contains($0) }) { items.append(n) }
            }
        case .name(let nm):
            justDOMForEachDescendant(root) { n in
                if n.justKind == .element, justDOMAttr(n, "name") == nm { items.append(n) }
            }
        case .formControls:
            items = justFormListedControls(root)
        case .formNamed(let name, let includeImages):
            items = justFormMatchingControls(root, name: name, includeImages: includeImages)
        case .fieldsetControls:
            items = justFormCollect(root, includeRoot: false) { justFormListed.contains(justFormTag($0)) }
        case .selectOptions:
            items = justFormOptions(root)
        case .selectedOptions:
            items = justFormSelectedOptions(page.forms, root)
        case .table(let collection):
            items = collection.nodes(in: root)
        case .windowNamed(let name):
            justDOMForEachDescendant(root) { n in
                if justWindowIsNamedObject(n, name) { items.append(n) }
            }
        case .snapshot: break
        }
    }
}

nonisolated func justDOMNewCollection(_ h: JustHeapPtr, _ c: JustDOMCollection, list: Bool) -> JustValue {
    let ids = justDOMIDs(h)
    let id = list ? ids.nodeList : ids.htmlCollection
    return justDOMNewCollection(h, c, interface: id)
}

nonisolated func justDOMNewCollection(_ h: JustHeapPtr, _ c: JustDOMCollection, interface id: Int) -> JustValue {
    if id < 0 { return .undefined }
    let cls = justIDLWrapperClass(h, id, finalize: justDOMSwiftPayloadFinalize)
    let p = Unmanaged.passRetained(c as AnyObject).toOpaque()
    let v = justIDLNewWrapper(h, id, payload: p, cls: cls)
    if v.isException { Unmanaged<AnyObject>.fromOpaque(p).release() }
    return v
}

@inline(__always) nonisolated func justDOMCollectionOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustDOMCollection? {
    guard let p = justHostPayload(o), let c = Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue() as? JustDOMCollection else { return nil }
    c.refresh(justDOMPage(h))
    return c
}

// MARK: - Tree helpers

nonisolated let justHTMLNamespace = "http://www.w3.org/1999/xhtml"

/// Pre-order descendants of `root` (not `root` itself), iterative.
nonisolated func justDOMForEachDescendant(_ root: JustHostNode, _ body: (JustHostNode) -> Void) {
    var n = root.justFirstChild
    while let cur = n {
        body(cur)
        if let f = cur.justFirstChild { n = f; continue }
        var up: JustHostNode? = cur
        n = nil
        while let u = up, u !== root {
            if let s = u.justNextSibling { n = s; break }
            up = u.justParent
        }
    }
}

nonisolated func justDOMQualifiedName(_ n: JustHostNode) -> String {
    if let p = n.justPrefix, !p.isEmpty { return p + ":" + n.justLocalName }
    return n.justLocalName
}

nonisolated func justDOMAttr(_ n: JustHostNode, _ name: String) -> String? {
    for a in n.justAttributes where a.name == name { return a.value }
    return nil
}

/// ASCII whitespace split (DOM "split on ASCII whitespace").
nonisolated func justDOMSplitSpaces(_ s: String) -> [String] {
    s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" }).map(String.init)
}
