// Clone.swift (DOM-07)
// DOM §4.5 "clone a node" (cloneNode, importNode), "equals" (isEqualNode) and isSameNode. normalize stays in
// MutationOps.swift (DOM-06): it needs the records machinery and shares nothing with this file.
//
//  * Clones are built detached with the arena factories, so no MutationObserver record or hook fires (nothing can
//    observe a node that does not exist yet). The copy is returned at +1: release it, or insert it.
//  * Deep clone and isEqualNode are iterative (paired pre-order walks), so deep trees cost no stack. Recursion
//    happens only across shadow-root / template-contents boundaries.
//  * Cloning steps: attributes (with their namespace flags), character data (the string cell is shared and
//    copy-on-write), doctype ids, template contents (deep only, into the inert document), a clonable shadow root
//    (always, with its children), and the node flags `scriptAlreadyStarted`, `scriptNonBlocking`, `dirtyValue`,
//    `dirtyChecked`, plus `ifaceID`. Form control values live in the embedder's `formState`: pass `onCloned` to
//    copy them (HTML "cloning steps": input value/checkedness, textarea raw value, option selectedness).

import Foundation

nonisolated extension JustMutator {

    /// Flags a copy inherits from its source.
    private static let copiedFlags = JustNodeFlag.scriptAlreadyStarted | JustNodeFlag.scriptNonBlocking
        | JustNodeFlag.dirtyValue | JustNodeFlag.dirtyChecked

    // MARK: cloneNode / importNode

    /// `Node.cloneNode(deep)`. NotSupportedError for a shadow root. The copy belongs to `node`'s document (a cloned
    /// Document owns itself). Returns +1. `onCloned(source, copy)` runs for each pair right after the copy has its
    /// own fields and before its children are cloned (the embedder's cloning steps).
    func cloneNode(_ node: JustNodeRef, deep: Bool, onCloned: ((JustNodeRef, JustNodeRef) -> Void)? = nil) throws -> JustNodeRef {
        if node.isShadowRoot { throw JustDOMException.notSupported("Cannot clone a ShadowRoot.") }
        return cloneTree(node, document: nodeDocument(of: node), deep: deep, onCloned: onCloned)
    }

    /// `Document.importNode(node, deep)`: NotSupportedError for a document or shadow root. Returns +1, owned by `doc`.
    func importNode(_ node: JustNodeRef, into doc: JustNodeRef, deep: Bool,
                    onCloned: ((JustNodeRef, JustNodeRef) -> Void)? = nil) throws -> JustNodeRef {
        if node.isDocument { throw JustDOMException.notSupported("The node provided is a document, which may not be imported.") }
        if node.isShadowRoot { throw JustDOMException.notSupported("The node provided is a shadow root, which may not be imported.") }
        return cloneTree(node, document: doc, deep: deep, onCloned: onCloned)
    }

    /// "Clone a node" with an explicit node document (+1 result).
    func cloneTree(_ node: JustNodeRef, document: JustNodeRef?, deep: Bool,
                   onCloned: ((JustNodeRef, JustNodeRef) -> Void)? = nil) -> JustNodeRef {
        let top = cloneShallow(node, document: document, deep: deep, onCloned: onCloned)
        if deep { cloneChildren(of: node, into: top, document: top.isDocument ? top : document, onCloned: onCloned) }
        return top
    }

    /// Clones every child subtree of `src` under `dst` (iterative).
    private func cloneChildren(of src: JustNodeRef, into dst: JustNodeRef, document: JustNodeRef?,
                               onCloned: ((JustNodeRef, JustNodeRef) -> Void)?) {
        var cur = src.firstChild
        var sp = src, dp = dst
        while true {
            if let c = cur {
                let cp = cloneShallow(c, document: document, deep: true, onCloned: onCloned)
                _ = arena.appendChild(dp, cp)
                cp.release()
                if let fc = c.firstChild { sp = c; dp = cp; cur = fc } else { cur = c.nextSibling }
            } else {
                if sp == src { return }
                cur = sp.nextSibling
                sp = sp.parent!; dp = dp.parent!
            }
        }
    }

    /// One node without its children, plus the node's template contents (when `deep`) and clonable shadow root.
    private func cloneShallow(_ n: JustNodeRef, document: JustNodeRef?, deep: Bool,
                              onCloned: ((JustNodeRef, JustNodeRef) -> Void)?) -> JustNodeRef {
        let copy: JustNodeRef
        switch n.type {
        case JustNodeType.element:
            copy = arena.createElement(tag: n.tag, ns: n.ns, mixedCase: n.has(JustNodeFlag.tagHasUpper), ownerDocument: document)
            if n.ns == JustNS.other, let e = n.ext, e.pointee.nsAtom != 0 { copy.ensureExt().pointee.nsAtom = e.pointee.nsAtom }
            for i in 0..<n.attributeCount {
                arena.setAttr(copy, name: n.attributeName(at: i), value: n.attributeValue(at: i), flags: n.attributeFlags(at: i))
            }
            copy.flags |= n.flags & Self.copiedFlags
            copy.ifaceID = n.ifaceID
        case JustNodeType.text, JustNodeType.comment, JustNodeType.processingInstruction:
            let data = n.data ?? arena.string("")
            copy = arena.createCharacterData(type: n.type, data: n.data != nil ? data.retain() : data, ownerDocument: document)
            copy.p.pointee.tag = n.tag
            copy.ifaceID = n.ifaceID
        case JustNodeType.doctype:
            let empty = arena.string("")
            defer { empty.release() }
            copy = arena.createDoctype(name: n.attribute(arena.wk.name) ?? empty, publicId: n.attribute(arena.wk.publicId) ?? empty,
                                       systemId: n.attribute(arena.wk.systemId) ?? empty, ownerDocument: document)
            copy.ifaceID = n.ifaceID
        case JustNodeType.document:
            copy = arena.createDocument()
            copy.quirksMode = n.quirksMode
            copy.ifaceID = n.ifaceID
        default:   // fragment (a shadow root is never cloned as a node)
            copy = arena.createFragment(ownerDocument: document)
            copy.ifaceID = n.ifaceID
        }
        onCloned?(n, copy)
        guard n.isElement else { return copy }
        if let tc = n.templateContent {
            // HTML cloning steps for <template>: the copy always has contents; they are copied only for a deep clone.
            let inert = (document ?? nodeDocument(of: n)).map { inertDocument(for: $0) }
            let f = arena.createFragment(ownerDocument: inert)
            arena.setTemplateContent(host: copy, fragment: f)
            f.release()
            if deep { cloneChildren(of: tc, into: f, document: inert, onCloned: onCloned) }
        }
        if let sr = n.shadowRoot, JustShadow.isClonable(sr) {
            let root = arena.createShadowRoot(ownerDocument: document)
            root.ensureExt().pointee.shadowFlags = JustShadow.flags(sr) & ~JustShadowFlag.declarative
            arena.setShadowRoot(host: copy, root: root)
            root.release()
            cloneChildren(of: sr, into: root, document: document, onCloned: onCloned)
        }
        return copy
    }

    // MARK: isSameNode / isEqualNode

    /// `isSameNode(other)`: identity; null is false.
    func isSameNode(_ a: JustNodeRef, _ b: JustNodeRef?) -> Bool { b != nil && a == b! }

    /// `isEqualNode(other)` (DOM §4.4 "equals"): same type; type fields (doctype name/ids, element namespace,
    /// local name and attributes as an unordered set, PI target/data, text/comment data); same child count and
    /// pairwise equal children. Template contents and shadow roots are not compared (the spec compares children).
    func isEqualNode(_ a: JustNodeRef, _ b: JustNodeRef?) -> Bool {
        guard let b else { return false }
        var x = a, y = b
        while true {
            guard shallowEqual(x, y), x.childCount == y.childCount else { return false }
            if let fc = x.firstChild { x = fc; y = y.firstChild!; continue }
            while true {
                if x == a { return true }
                if let nx = x.nextSibling { x = nx; y = y.nextSibling!; break }
                x = x.parent!; y = y.parent!
            }
        }
    }

    private func sameString(_ a: JustDOMStr?, _ b: JustDOMStr?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let s?, let t?): return s.equals(t)
        case (let s?, nil): return s.count == 0
        case (nil, let t?): return t.count == 0
        }
    }

    private func shallowEqual(_ x: JustNodeRef, _ y: JustNodeRef) -> Bool {
        if x == y { return true }
        guard x.domNodeType == y.domNodeType, x.type == y.type else { return false }
        switch x.type {
        case JustNodeType.doctype:
            let wk = arena.wk
            return sameString(x.attribute(wk.name), y.attribute(wk.name)) && sameString(x.attribute(wk.publicId), y.attribute(wk.publicId))
                && sameString(x.attribute(wk.systemId), y.attribute(wk.systemId))
        case JustNodeType.element:
            guard x.ns == y.ns, x.tag == y.tag, x.attributeCount == y.attributeCount else { return false }
            if x.ns == JustNS.other, (x.ext?.pointee.nsAtom ?? 0) != (y.ext?.pointee.nsAtom ?? 0) { return false }
            for i in 0..<x.attributeCount {
                let name = x.attributeName(at: i)
                guard let j = arena.attrIndex(y.p, name), y.attributeFlags(at: j) == x.attributeFlags(at: i),
                      x.attributeValue(at: i).equals(y.attributeValue(at: j)) else { return false }
            }
            return true
        case JustNodeType.processingInstruction:
            return x.tag == y.tag && sameString(x.data, y.data)
        case JustNodeType.text, JustNodeType.comment:
            return sameString(x.data, y.data)
        default: return true
        }
    }
}
