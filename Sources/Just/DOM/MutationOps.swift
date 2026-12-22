// MutationOps.swift (DOM-06)
// The remaining script-initiated changes, all through the observer machinery: attributes (DOM §4.9 change /
// append / remove an attribute), CharacterData (§4.10 replace data, substring, split text, whole text), the
// ChildNode/ParentNode mixin methods (before/after/replaceWith/prepend/append/replaceChildren), textContent and
// normalize. Lengths and offsets are UTF-16 code units; a lone surrogate survives (storage is code units).

import Foundation

nonisolated extension JustMutator {

    // MARK: attributes

    /// Set (change or append) an attribute, queueing an `attributes` record with the old value (nil when appended).
    /// `value` is borrowed. The name atom is already case-folded by the caller (HTML elements lowercase).
    func setAttribute(_ el: JustNodeRef, name: UInt32, value: JustDOMStr, flags: UInt32 = 0) {
        let old = el.attribute(name)?.retain()
        defer { old?.release() }
        hub.queueAttribute(target: el, name: name, flags: flags, oldValue: old)
        arena.setAttr(el, name: name, value: value, flags: flags)
        hooks.attributeChanged?(el, name, old, value)
    }

    /// `setAttribute(name, value)`: HTML-namespace elements lowercase the name, foreign elements keep its case.
    func setAttribute(_ el: JustNodeRef, name: String, value: String) {
        let key = el.isHTML ? name.lowercased() : name
        let v = arena.string(value)
        setAttribute(el, name: arena.atom(key), value: v)
        v.release()
    }

    /// Remove an attribute; queues a record only if it existed. True if it did.
    @discardableResult
    func removeAttribute(_ el: JustNodeRef, name: UInt32) -> Bool {
        guard let old = el.attribute(name)?.retain() else { return false }
        defer { old.release() }
        let flags = arena.attrIndex(el.p, name).map { el.attributeFlags(at: $0) } ?? 0
        hub.queueAttribute(target: el, name: name, flags: flags, oldValue: old)
        arena.removeAttr(el, name: name)
        hooks.attributeChanged?(el, name, old, nil)
        return true
    }

    @discardableResult
    func removeAttribute(_ el: JustNodeRef, name: String) -> Bool {
        removeAttribute(el, name: arena.atom(el.isHTML ? name.lowercased() : name))
    }

    // MARK: CharacterData

    /// "Replace data" (DOM §4.10): IndexSizeError when `offset` is past the end; `count` is clamped. Queues one
    /// `characterData` record (old value) before the change.
    func replaceData(_ node: JustNodeRef, offset: Int, count: Int, with data: UnsafeBufferPointer<UInt16>) throws {
        guard let old = node.data else { return }
        let len = old.count
        guard offset >= 0, offset <= len else { throw JustDOMException.indexSize() }
        let removed = min(max(count, 0), len - offset)
        hub.queueCharacterData(target: node, oldValue: old)
        if offset == len && removed == 0 {
            arena.appendData(node, utf16: data)
        } else {
            var u = [UInt16](); u.reserveCapacity(len - removed + data.count)
            for i in 0..<offset { u.append(old.unit(i)) }
            u.append(contentsOf: data)
            for i in (offset + removed)..<len { u.append(old.unit(i)) }
            let s = u.withUnsafeBufferPointer { arena.string(utf16: $0) }
            arena.setData(node, s); s.release()
        }
        hooks.characterDataReplaced?(node, offset, removed, data.count)
    }

    func replaceData(_ node: JustNodeRef, offset: Int, count: Int, with s: String) throws {
        let u = Array(s.utf16)
        try u.withUnsafeBufferPointer { try replaceData(node, offset: offset, count: count, with: $0) }
    }

    /// `data = value`.
    func setData(_ node: JustNodeRef, _ s: String) {
        try? replaceData(node, offset: 0, count: node.data?.count ?? 0, with: s)
    }

    func appendData(_ node: JustNodeRef, _ s: String) { try? replaceData(node, offset: node.data?.count ?? 0, count: 0, with: s) }
    func insertData(_ node: JustNodeRef, offset: Int, _ s: String) throws { try replaceData(node, offset: offset, count: 0, with: s) }
    func deleteData(_ node: JustNodeRef, offset: Int, count: Int) throws { try replaceData(node, offset: offset, count: count, with: "") }

    /// `substringData`: a new +1 string (release it).
    func substringData(_ node: JustNodeRef, offset: Int, count: Int) throws -> JustDOMStr {
        guard let d = node.data else { return arena.string("") }
        guard offset >= 0, offset <= d.count else { throw JustDOMException.indexSize() }
        let end = min(d.count, offset + max(count, 0))
        let u = (offset..<end).map { d.unit($0) }
        return u.withUnsafeBufferPointer { arena.string(utf16: $0) }
    }

    /// `Text.splitText(offset)`. The tail becomes a new Text node inserted after `node` (when it has a parent).
    /// Records: characterData (the truncation) then childList (the insertion), as WebKit and Blink queue them.
    /// Returns the new node at +1: release it (the tree holds its own reference when it has a parent).
    func splitText(_ node: JustNodeRef, offset: Int) throws -> JustNodeRef {
        guard node.isText, let d = node.data else { throw JustDOMException.hierarchy("Can only split Text nodes.") }
        guard offset >= 0, offset <= d.count else { throw JustDOMException.indexSize() }
        let tail = try substringData(node, offset: offset, count: d.count - offset)
        let doc = nodeDocument(of: node)
        let newNode = arena.createCharacterData(type: JustNodeType.text, data: tail, ownerDocument: doc)
        let next = node.nextSibling
        try replaceData(node, offset: offset, count: d.count - offset, with: "")
        hooks.textSplit?(node, newNode, offset)
        if let parent = node.parent { _ = insert(newNode, into: parent, before: next) }
        return newNode
    }

    /// The node's contiguous Text siblings, itself included, in tree order.
    func contiguousTextNodes(of node: JustNodeRef) -> [JustNodeRef] {
        guard node.isText else { return [node] }
        var first = node
        while let p = first.previousSibling, p.isText { first = p }
        var out: [JustNodeRef] = []
        var c: JustNodeRef? = first
        while let x = c, x.isText { out.append(x); c = x.nextSibling }
        return out
    }

    /// `Text.wholeText`: a new +1 string (release it).
    func wholeText(of node: JustNodeRef) -> JustDOMStr {
        var u = [UInt16]()
        for t in contiguousTextNodes(of: node) { if let d = t.data { for i in 0..<d.count { u.append(d.unit(i)) } } }
        return u.withUnsafeBufferPointer { arena.string(utf16: $0) }
    }

    // MARK: textContent / normalize

    /// `textContent = s` on an element, fragment or shadow root (replace all with one Text node, or none when empty)
    /// or on character data (replace data).
    func setTextContent(_ node: JustNodeRef, _ s: String) {
        switch node.type {
        case JustNodeType.element, JustNodeType.fragment, JustNodeType.shadowRoot:
            if s.isEmpty { replaceAll(with: nil, in: node); return }
            let t = arena.createText(s, ownerDocument: nodeDocument(of: node))
            replaceAll(with: t, in: node)
            t.release()
        case JustNodeType.text, JustNodeType.comment, JustNodeType.processingInstruction: setData(node, s)
        default: break
        }
    }

    /// `Node.normalize()`: removes empty Text descendants and merges contiguous ones, in tree order. Records follow
    /// WebKit: each following Text node is appended into the first (characterData, skipped when empty) then removed.
    func normalize(_ root: JustNodeRef) {
        var texts: [JustNodeRef] = []
        var n = root.nextInPreOrder(root: root)
        while let c = n { if c.isText { texts.append(c.retain()) }; n = c.nextInPreOrder(root: root) }
        defer { for t in texts { t.release() } }
        for node in texts where node.parent != nil {
            guard let d = node.data else { continue }
            if d.count == 0 { remove(node); continue }
            while let next = node.nextSibling, next.isText {
                if let nd = next.data, nd.count > 0 {
                    hooks.textMerged?(node, next, node.data?.count ?? 0)
                    let u = (0..<nd.count).map { nd.unit($0) }
                    try? u.withUnsafeBufferPointer { try replaceData(node, offset: node.data?.count ?? 0, count: 0, with: $0) }
                }
                remove(next)
            }
        }
    }

    // MARK: ChildNode / ParentNode mixins (DOM §4.2.6-4.2.8)

    /// "Convert nodes into a node": one node is used as is, otherwise the items are appended to a new fragment;
    /// strings become Text nodes. `body` runs with the result; temporaries are released after it.
    private func withConverted(_ items: [JustNodeOrString], doc: JustNodeRef?, _ body: (JustNodeRef) throws -> Void) throws {
        var made: [JustNodeRef] = []
        defer { for m in made { m.release() } }
        let nodes: [JustNodeRef] = items.map {
            switch $0 {
            case .node(let n): return n
            case .string(let s): let t = arena.createText(s, ownerDocument: doc); made.append(t); return t
            }
        }
        if nodes.count == 1 { try body(nodes[0]); return }
        let frag = arena.createFragment(ownerDocument: doc); made.append(frag)
        for n in nodes { try preInsert(n, into: frag, before: nil) }
        try body(frag)
    }

    private func nodeSet(_ items: [JustNodeOrString]) -> [JustNodeRef] { items.compactMap { if case .node(let n) = $0 { return n }; return nil } }

    func prepend(_ items: [JustNodeOrString], to parent: JustNodeRef) throws {
        try withConverted(items, doc: nodeDocument(of: parent)) { try preInsert($0, into: parent, before: parent.firstChild) }
    }
    func append(_ items: [JustNodeOrString], to parent: JustNodeRef) throws {
        try withConverted(items, doc: nodeDocument(of: parent)) { try preInsert($0, into: parent, before: nil) }
    }
    func replaceChildren(_ items: [JustNodeOrString], of parent: JustNodeRef) throws {
        try withConverted(items, doc: nodeDocument(of: parent)) {
            try ensurePreInsertValidity($0, parent: parent, child: nil)
            replaceAll(with: $0, in: parent)
        }
    }
    /// `node.before(...items)`.
    func before(_ items: [JustNodeOrString], _ node: JustNodeRef) throws {
        guard let parent = node.parent else { return }
        let set = nodeSet(items)
        var vp = node.previousSibling
        while let x = vp, set.contains(x) { vp = x.previousSibling }
        let viable = vp
        try withConverted(items, doc: nodeDocument(of: node)) {
            try preInsert($0, into: parent, before: viable == nil ? parent.firstChild : viable!.nextSibling)
        }
    }
    /// `node.after(...items)`.
    func after(_ items: [JustNodeOrString], _ node: JustNodeRef) throws {
        guard let parent = node.parent else { return }
        let set = nodeSet(items)
        var vn = node.nextSibling
        while let x = vn, set.contains(x) { vn = x.nextSibling }
        let viable = vn
        try withConverted(items, doc: nodeDocument(of: node)) { try preInsert($0, into: parent, before: viable) }
    }
    /// `node.replaceWith(...items)`.
    func replaceWith(_ items: [JustNodeOrString], _ node: JustNodeRef) throws {
        guard let parent = node.parent else { return }
        node.retain(); defer { node.release() }
        let set = nodeSet(items)
        var vn = node.nextSibling
        while let x = vn, set.contains(x) { vn = x.nextSibling }
        let viable = vn
        try withConverted(items, doc: nodeDocument(of: node)) {
            if node.parent == parent { try replaceChild(node, with: $0, in: parent) } else { try preInsert($0, into: parent, before: viable) }
        }
    }
    /// `node.remove()`.
    func removeSelf(_ node: JustNodeRef) { remove(node) }
}
