// NodeRef.swift (DOM-00)
// `JustNodeRef`: the borrowed, no-retain, read-mostly view of a node that the renderer, style system,
// selector engine and tree builder use (D87). One pointer, `@inline(__always)`, trivially copyable. It does
// NOT keep the node alive: hold a reference with `retain()` / `release()` (or by the tree edge) as needed.
// Mutation goes through `JustArena` (Arena.swift); this type is reads plus the few single-field setters that
// need no invariant (flags owned by other packages, wrapper pointer, ext host slots).

import Foundation

nonisolated struct JustNodeRef: Equatable {
    let p: JustNodePtr
    @inline(__always) init(_ p: JustNodePtr) { self.p = p }
    @inline(__always) static func == (a: JustNodeRef, b: JustNodeRef) -> Bool { a.p == b.p }

    // MARK: identity and arena
    @inline(__always) var arena: JustArena {
        let slab = UnsafeMutableRawPointer(bitPattern: UInt(bitPattern: p) & ~UInt(JustArenaConst.slabBytes - 1))!
        return JustArena(s: slab.load(as: UnsafeMutablePointer<JustArenaState>.self))
    }
    @inline(__always) var id: JustNodeID { JustNodeID(index: p.pointee.index, generation: p.pointee.gen) }
    @inline(__always) var refCount: UInt32 { p.pointee.rc }
    @inline(__always) @discardableResult func retain() -> JustNodeRef { p.pointee.rc &+= 1; return self }
    @inline(__always) func release() { arena.release(p) }

    // MARK: kind
    @inline(__always) var type: UInt8 { p.pointee.type }
    @inline(__always) var domNodeType: Int { JustNodeType.domNodeType(p.pointee.type) }
    @inline(__always) var isElement: Bool { p.pointee.type == JustNodeType.element }
    @inline(__always) var isText: Bool { p.pointee.type == JustNodeType.text }
    @inline(__always) var isComment: Bool { p.pointee.type == JustNodeType.comment }
    @inline(__always) var isDocument: Bool { p.pointee.type == JustNodeType.document }
    @inline(__always) var isFragment: Bool { p.pointee.type == JustNodeType.fragment }
    @inline(__always) var isShadowRoot: Bool { p.pointee.type == JustNodeType.shadowRoot }
    @inline(__always) var isDocumentType: Bool { p.pointee.type == JustNodeType.doctype }
    @inline(__always) var flags: UInt16 {
        get { p.pointee.flags } nonmutating set { p.pointee.flags = newValue }
    }
    @inline(__always) func has(_ flag: UInt16) -> Bool { p.pointee.flags & flag != 0 }
    @inline(__always) func set(_ flag: UInt16, _ on: Bool) {
        if on { p.pointee.flags |= flag } else { p.pointee.flags &= ~flag }
    }
    @inline(__always) var isConnected: Bool { has(JustNodeFlag.connected) }
    @inline(__always) var ifaceID: UInt16 {
        get { p.pointee.ifaceID } nonmutating set { p.pointee.ifaceID = newValue }
    }

    // MARK: element name
    @inline(__always) var tag: UInt32 { p.pointee.tag }
    @inline(__always) var ns: UInt8 { p.pointee.ns }
    @inline(__always) var isHTML: Bool { p.pointee.ns == JustNS.html }
    /// ASCII-lowercased tag atom (case-insensitive HTML type selectors on preserved-case names).
    var lowercasedTag: UInt32 {
        guard has(JustNodeFlag.tagHasUpper) else { return p.pointee.tag }
        let a = arena
        guard let n = a.sink.name(of: p.pointee.tag) else { return p.pointee.tag }
        return a.atom(String(n.unicodeScalars.map { $0.value >= 0x41 && $0.value <= 0x5A ? Character(Unicode.Scalar($0.value + 32)!) : Character($0) }))
    }

    // MARK: links
    @inline(__always) var parent: JustNodeRef? { p.pointee.parent.map { JustNodeRef($0) } }
    @inline(__always) var firstChild: JustNodeRef? { p.pointee.firstChild.map { JustNodeRef($0) } }
    @inline(__always) var lastChild: JustNodeRef? { p.pointee.lastChild.map { JustNodeRef($0) } }
    @inline(__always) var previousSibling: JustNodeRef? { p.pointee.prev.map { JustNodeRef($0) } }
    @inline(__always) var nextSibling: JustNodeRef? { p.pointee.next.map { JustNodeRef($0) } }
    @inline(__always) var childCount: Int { Int(p.pointee.childCount) }
    @inline(__always) var hasChildren: Bool { p.pointee.firstChild != nil }

    /// Top of this node's tree (itself when detached). A shadow root is its own root (no parent link).
    var root: JustNodeRef {
        var c = p
        while let q = c.pointee.parent { c = q }
        return JustNodeRef(c)
    }
    /// True when `ancestor` is a strict ancestor of this node (light tree).
    func isDescendant(of ancestor: JustNodeRef) -> Bool {
        var c = p.pointee.parent
        while let q = c { if q == ancestor.p { return true }; c = q.pointee.parent }
        return false
    }
    /// Pre-order successor within the subtree of `root` (nil at the end). Does not enter shadow trees.
    @inline(__always) func nextInPreOrder(root: JustNodeRef) -> JustNodeRef? {
        if let c = p.pointee.firstChild { return JustNodeRef(c) }
        var n = p
        while n != root.p {
            if let s = n.pointee.next { return JustNodeRef(s) }
            guard let up = n.pointee.parent else { return nil }
            n = up
        }
        return nil
    }
    /// Next in pre-order skipping this node's subtree.
    @inline(__always) func nextSkippingChildren(root: JustNodeRef) -> JustNodeRef? {
        var n = p
        while n != root.p {
            if let s = n.pointee.next { return JustNodeRef(s) }
            guard let up = n.pointee.parent else { return nil }
            n = up
        }
        return nil
    }

    /// Tree order within one tree: -1 if self precedes `o`, 1 if it follows (an ancestor precedes its
    /// descendants), 0 if the same node. Nodes of different trees compare arbitrarily but consistently.
    func compareTreeOrder(_ o: JustNodeRef) -> Int {
        if p == o.p { return 0 }
        func depth(_ n: JustNodePtr) -> Int { var d = 0, c = n; while let q = c.pointee.parent { d += 1; c = q }; return d }
        var a = p, b = o.p
        var da = depth(a), db = depth(b)
        while da > db { a = a.pointee.parent!; da -= 1 }
        if a == b { return 1 }                // o is an ancestor of self
        while db > da { b = b.pointee.parent!; db -= 1 }
        if a == b { return -1 }               // self is an ancestor of o
        while a.pointee.parent != b.pointee.parent { a = a.pointee.parent!; b = b.pointee.parent! }
        var n = a.pointee.next
        while let q = n { if q == b { return -1 }; n = q.pointee.next }
        return 1
    }

    // MARK: siblings (O(1) via the intrusive links; `index` is a scan)
    func nextElementSibling() -> JustNodeRef? {
        var n = p.pointee.next
        while let q = n { if q.pointee.type == JustNodeType.element { return JustNodeRef(q) }; n = q.pointee.next }
        return nil
    }
    func previousElementSibling() -> JustNodeRef? {
        var n = p.pointee.prev
        while let q = n { if q.pointee.type == JustNodeType.element { return JustNodeRef(q) }; n = q.pointee.prev }
        return nil
    }
    func firstElementChild() -> JustNodeRef? {
        var n = p.pointee.firstChild
        while let q = n { if q.pointee.type == JustNodeType.element { return JustNodeRef(q) }; n = q.pointee.next }
        return nil
    }
    func lastElementChild() -> JustNodeRef? {
        var n = p.pointee.lastChild
        while let q = n { if q.pointee.type == JustNodeType.element { return JustNodeRef(q) }; n = q.pointee.prev }
        return nil
    }
    /// The sibling `offset` places away (any node type).
    func sibling(offset: Int) -> JustNodeRef? {
        var n: JustNodePtr? = p
        var k = offset
        while k > 0, let q = n { n = q.pointee.next; k -= 1 }
        while k < 0, let q = n { n = q.pointee.prev; k += 1 }
        return n.map { JustNodeRef($0) }
    }
    /// Position among the parent's children: (index, elementIndex, elementCount); nil without a parent.
    /// One scan of the sibling list; DOM-04 caches per parent when it needs many.
    func siblingPosition() -> (index: Int, elementIndex: Int, elementCount: Int)? {
        guard let par = p.pointee.parent else { return nil }
        var i = 0, ei = 0, total = 0, myI = 0, myEI = 0
        var c = par.pointee.firstChild
        while let q = c {
            if q == p { myI = i; myEI = ei }
            if q.pointee.type == JustNodeType.element { total += 1; ei += 1 }
            i += 1
            c = q.pointee.next
        }
        return (myI, myEI, total)
    }

    // MARK: attributes
    @inline(__always) private var attrsPtr: UnsafeMutablePointer<JustAttrs>? {
        let t = p.pointee.type
        guard t == JustNodeType.element || t == JustNodeType.doctype else { return nil }
        return p.pointee.payload?.assumingMemoryBound(to: JustAttrs.self)
    }
    @inline(__always) var attributeCount: Int { Int(attrsPtr?.pointee.count ?? 0) }
    @inline(__always) private func entries(_ a: UnsafeMutablePointer<JustAttrs>) -> UnsafeMutablePointer<JustDOMAttr> {
        (UnsafeMutableRawPointer(a) + MemoryLayout<JustAttrs>.stride).assumingMemoryBound(to: JustDOMAttr.self)
    }
    @inline(__always) func attributeName(at i: Int) -> UInt32 { entries(attrsPtr!)[i].name }
    @inline(__always) func attributeFlags(at i: Int) -> UInt32 { entries(attrsPtr!)[i].flags }
    /// Borrowed; valid until the attribute changes or the node dies.
    @inline(__always) func attributeValue(at i: Int) -> JustDOMStr { JustDOMStr(h: entries(attrsPtr!)[i].value) }
    @inline(__always) func attribute(_ name: UInt32) -> JustDOMStr? {
        guard let a = attrsPtr else { return nil }
        let e = entries(a)
        var i = 0
        let n = Int(a.pointee.count)
        while i < n { if e[i].name == name { return JustDOMStr(h: e[i].value) }; i += 1 }
        return nil
    }
    @inline(__always) func hasAttribute(_ name: UInt32) -> Bool { attribute(name) != nil }
    /// Interned `id` atom (0 when absent/empty): `#id` selectors compare this integer.
    @inline(__always) var idAtom: UInt32 { has(JustNodeFlag.hasID) ? (attrsPtr?.pointee.idAtom ?? 0) : 0 }
    /// `.class` test: integer scan over the lazily built token atoms.
    func hasClass(_ atom: UInt32) -> Bool {
        guard has(JustNodeFlag.hasClass) else { return false }
        let (c, n) = arena.classAtoms(self)
        guard let c else { return false }
        for i in 0..<n where c[i] == atom { return true }
        return false
    }
    /// Class token atoms (de-duplicated, in order). Valid until the class attribute changes.
    func classTokens() -> UnsafeBufferPointer<UInt32> {
        guard has(JustNodeFlag.hasClass) else { return UnsafeBufferPointer(start: nil, count: 0) }
        let (c, n) = arena.classAtoms(self)
        return UnsafeBufferPointer(start: c, count: n)
    }

    // MARK: character data
    /// text / comment / PI data (borrowed), nil for other node types.
    @inline(__always) var data: JustDOMStr? {
        let t = p.pointee.type
        guard t == JustNodeType.text || t == JustNodeType.comment || t == JustNodeType.processingInstruction,
              let raw = p.pointee.payload else { return nil }
        return JustDOMStr(h: raw.assumingMemoryBound(to: JustDOMStrHeader.self))
    }

    // MARK: document / ext
    var ownerDocument: JustNodeRef? {
        if p.pointee.type == JustNodeType.document { return nil }
        let i = p.pointee.ownerDoc
        guard i != 0 else { return nil }
        let d = arena.nodePtr(i)
        guard d.pointee.type == JustNodeType.document,
              UInt16(truncatingIfNeeded: d.pointee.gen) == p.pointee.ownerDocGen else { return nil }
        return JustNodeRef(d)
    }
    @inline(__always) var ext: UnsafeMutablePointer<JustNodeExt>? { p.pointee.ext }
    @inline(__always) func ensureExt() -> UnsafeMutablePointer<JustNodeExt> { arena.ensureExt(p) }
    var shadowRoot: JustNodeRef? { p.pointee.ext?.pointee.shadowRoot.map { JustNodeRef($0) } }
    var shadowHost: JustNodeRef? { p.pointee.ext?.pointee.shadowHost.map { JustNodeRef($0) } }
    var templateContent: JustNodeRef? { p.pointee.ext?.pointee.templateContent.map { JustNodeRef($0) } }
    var quirksMode: UInt8 {
        get { p.pointee.ext?.pointee.quirks ?? 0 }
        nonmutating set { if newValue != 0 || p.pointee.ext != nil { ensureExt().pointee.quirks = newValue } }
    }
    /// The JS wrapper back pointer (opaque to the arena; see D84).
    @inline(__always) var wrapper: UnsafeMutableRawPointer? {
        get { p.pointee.wrapper } nonmutating set { p.pointee.wrapper = newValue }
    }
}
