// Arena.swift (DOM-00)
//
// ===================================================================================================
// DOM node arena: the stable API for DOM-01..10 (parser, selectors, shadow DOM, mutation, ...).
// ===================================================================================================
//
// MODEL (D83-D87, D91-D93)
//  * Nodes are plain 96-byte `JustNode` records in 64 KiB-aligned slabs (682 nodes each). Slabs never move
//    or shrink while the arena lives, so a `JustNodePtr` is stable. Index 0 is reserved ("no node").
//    Freed slots go on a LIFO free list and get a new generation; allocation order = arena order = parse
//    order until the first free (D92 reconstructs parserOrder from it).
//  * `JustArena` is a thin handle over a malloc'd `JustArenaState`. `JustNodeRef` (NodeRef.swift) is the
//    borrowed, no-retain, read API for renderer/style/selectors. Any node pointer finds its arena through
//    the slab header (mask the pointer), so `JustNodeRef` methods need no arena argument.
//  * One thread per arena (D83). No locks. Cross-thread readers use snapshots (not this package).
//
// OWNERSHIP
//  * `rc` counts: references handed to creators/hosts (a create call returns rc == 1), +1 per tree edge
//    (parent -> child), +1 per owned ext slot (shadowRoot, templateContent), +1 per wrapper strong hold
//    (the wrapper layer calls retain/release itself). `parent` and `shadowHost` are NON-owning.
//  * Typical parser pattern:   let n = arena.createElement(...)   // rc 1
//                              arena.appendChild(parent, n)        // rc 2
//                              n.release()                         // rc 1, owned by the tree
//  * `remove` drops the tree edge's +1, so it frees the node if the caller holds no reference. Retain
//    first to keep it. Moving a node between parents is rc-neutral.
//  * Freeing is iterative (never recurses): 1M-deep chains are fine. Freeing a node detaches its
//    surviving children (parent = nil) and releases the tree edges.
//  * Strings (`JustDOMStr`) are +1 owned by the node that stores them; setters take a BORROWED string and
//    retain it. Create with `arena.string(...)` (+1) and release your own reference after storing.
//  * `willFree(ctx, node)` hook runs once per node, first thing when it dies (also for live nodes at
//    `destroy()`): the wrapper layer clears its weak back pointer, DOM state clears focused/hovered/
//    active/currentScript, and packages free their opaque `JustNodeExt` host slots.
//
// INVARIANTS the primitives maintain (callers must not break them by poking fields)
//  * links: parent/first/last/prev/next/childCount are consistent; a node has at most one parent.
//  * flags `connected` (root is a Document, shadow-including via setShadowRoot), `inIDScope`, `hasID`,
//    `hasClass`, `hasLang`, `hasShadow`, `hasAttrs`, `tagHasUpper`.
//  * ownerDoc: insert adopts the subtree into the parent's document when they differ.
//  * id map: each Document / ShadowRoot root keeps id atom -> elements for nodes in its tree; maintained by
//    insert/remove/setAttr/removeAttr. `getElementById` returns the first in tree order.
//  * `arena.version` increments on every structural or attribute change (cheap cache stamp for DOM-04).
//  The primitives do NOT validate DOM pre-insertion rules (hierarchy, doctype count, ...): DOM-06 does.
//  They only refuse what would corrupt memory: cycles, a document/shadow root as a child, a childless parent.
//
// ATTRIBUTES: insertion-ordered array of (name atom, flags, string). HTML elements: the caller lowercases the
//  name before interning; foreign elements pass the exact name (no aliases). `flags` carries the attribute
//  namespace/prefix id (DOM-02). Linear lookup (typical < 8 attributes).
//
// TEXT: text/comment/PI nodes store a `JustDOMStr` in `payload`; `appendText` grows in place when unique.
//
// ATOMS: every name is a UInt32 from the injected `JustDOMAtomSink`. Well-known atoms the arena needs
//  (id, class, lang, xml:lang, name, publicId, systemId) are interned at creation: `arena.wk`.
// ===================================================================================================

import Foundation

nonisolated enum JustArenaConst {
    static let slabBytes = 65536
    static let slabHeader = 64
    #if _pointerBitWidth(_64)
    static let nodeSize = 96
    #else
    static let nodeSize = MemoryLayout<JustNode>.stride   // arm64_32: 4-byte links, a smaller record
    #endif
    static let nodesPerSlab = (slabBytes - slabHeader) / nodeSize   // 682
}

nonisolated struct JustArenaState {
    var slabs: UnsafeMutablePointer<UnsafeMutableRawPointer>
    var slabCap: Int
    var slabCount: Int
    var bump: Int                      // next never-used global slot index
    var freeHead: JustNodePtr?
    var queue: JustNodePtr?            // destroy queue (rc reached 0)
    var draining: Bool
    var destroying: Bool
    var sink: any JustDOMAtomSink
    var wk: JustDOMWellKnown
    var hookCtx: UnsafeMutableRawPointer?
    var willFree: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer) -> Void)?
    var version: UInt64
    /// Bumped by every attribute write (`attributeChanged`): readers that cache attribute-derived values (names,
    /// values, class tokens) per node stay valid across child-list and text writes.
    var attrVersion: UInt64
    var liveNodes: Int
    var liveStrings: Int
    var liveAttrs: Int
    var liveExts: Int
    var liveIDMaps: Int
    var totalAllocated: Int
}

nonisolated struct JustArena {
    let s: UnsafeMutablePointer<JustArenaState>

    // MARK: lifecycle

    static func create(sink: any JustDOMAtomSink) -> JustArena {
        precondition(MemoryLayout<JustNode>.stride == JustArenaConst.nodeSize, "JustNode must be 96 bytes (64-bit)")
        let p = UnsafeMutablePointer<JustArenaState>.allocate(capacity: 1)
        let table = UnsafeMutablePointer<UnsafeMutableRawPointer>.allocate(capacity: 8)
        p.initialize(to: JustArenaState(
            slabs: table, slabCap: 8, slabCount: 0, bump: 1, freeHead: nil, queue: nil, draining: false,
            destroying: false, sink: sink, wk: JustDOMWellKnown(), hookCtx: nil, willFree: nil, version: 1,
            attrVersion: 1, liveNodes: 0, liveStrings: 0, liveAttrs: 0, liveExts: 0, liveIDMaps: 0, totalAllocated: 0))
        let a = JustArena(s: p)
        p.pointee.wk = JustDOMWellKnown(
            id: sink.atom("id"), class: sink.atom("class"), lang: sink.atom("lang"), xmlLang: sink.atom("xml:lang"),
            name: sink.atom("name"), publicId: sink.atom("publicId"), systemId: sink.atom("systemId"))
        a.addSlab()
        return a
    }

    /// Frees every live node regardless of rc (running `willFree` for each) and all slabs. Returns the number
    /// of nodes that were still live (0 for a leak-free run when the host released everything it held).
    /// Strings handed out by `string(...)` must have been released first.
    @discardableResult
    func destroy() -> Int {
        s.pointee.destroying = true
        let live = s.pointee.liveNodes
        for i in 1..<max(s.pointee.bump, 1) {
            let n = nodePtr(UInt32(i))
            if n.pointee.type != JustNodeType.free { finalize(n) }
        }
        for i in 0..<s.pointee.slabCount { free(s.pointee.slabs[i]) }
        s.pointee.slabs.deallocate()
        s.deinitialize(count: 1)
        s.deallocate()
        return live
    }

    var sink: any JustDOMAtomSink { s.pointee.sink }
    var wk: JustDOMWellKnown { s.pointee.wk }
    var version: UInt64 { s.pointee.version }
    /// Moves on attribute writes only (see `JustArenaState.attrVersion`).
    var attrVersion: UInt64 { s.pointee.attrVersion }
    var liveNodes: Int { s.pointee.liveNodes }
    var liveStrings: Int { s.pointee.liveStrings }
    var liveAttrs: Int { s.pointee.liveAttrs }
    var liveExts: Int { s.pointee.liveExts }
    var liveIDMaps: Int { s.pointee.liveIDMaps }
    var slabCount: Int { s.pointee.slabCount }
    var totalAllocated: Int { s.pointee.totalAllocated }

    func setWillFree(ctx: UnsafeMutableRawPointer?, _ fn: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer) -> Void)?) {
        s.pointee.hookCtx = ctx; s.pointee.willFree = fn
    }

    func atom(_ name: String) -> UInt32 { s.pointee.sink.atom(name) }
    func string(_ v: String) -> JustDOMStr { JustDOMStr.make(s, v) }
    func string(latin1 p: UnsafeBufferPointer<UInt8>) -> JustDOMStr { JustDOMStr.make(s, latin1: p) }
    func string(utf16 p: UnsafeBufferPointer<UInt16>) -> JustDOMStr { JustDOMStr.make(s, utf16: p) }

    // MARK: slots

    private func addSlab() {
        var raw: UnsafeMutableRawPointer?
        posix_memalign(&raw, JustArenaConst.slabBytes, JustArenaConst.slabBytes)
        memset(raw!, 0, JustArenaConst.slabBytes)
        raw!.storeBytes(of: s, as: UnsafeMutablePointer<JustArenaState>.self)
        if s.pointee.slabCount == s.pointee.slabCap {
            let nt = UnsafeMutablePointer<UnsafeMutableRawPointer>.allocate(capacity: s.pointee.slabCap * 2)
            nt.update(from: s.pointee.slabs, count: s.pointee.slabCount)
            s.pointee.slabs.deallocate()
            s.pointee.slabs = nt; s.pointee.slabCap *= 2
        }
        s.pointee.slabs[s.pointee.slabCount] = raw!
        s.pointee.slabCount += 1
    }

    @inline(__always) func nodePtr(_ index: UInt32) -> JustNodePtr {
        let i = Int(index)
        let slab = i / JustArenaConst.nodesPerSlab
        let off = i - slab * JustArenaConst.nodesPerSlab
        return (s.pointee.slabs[slab] + JustArenaConst.slabHeader + off * JustArenaConst.nodeSize)
            .assumingMemoryBound(to: JustNode.self)
    }

    /// Resolves an ID; nil if the slot was freed or reused since.
    func node(_ id: JustNodeID) -> JustNodeRef? {
        let i = Int(id.index)
        guard i != 0, i < s.pointee.bump else { return nil }
        let p = nodePtr(id.index)
        guard p.pointee.type != JustNodeType.free, p.pointee.gen == id.generation else { return nil }
        return JustNodeRef(p)
    }

    private func allocNode(type: UInt8) -> JustNodePtr {
        let p: JustNodePtr
        if let f = s.pointee.freeHead {
            s.pointee.freeHead = f.pointee.next
            p = f
        } else {
            if s.pointee.bump == s.pointee.slabCount * JustArenaConst.nodesPerSlab { addSlab() }
            let idx = UInt32(s.pointee.bump)
            s.pointee.bump += 1
            p = nodePtr(idx)
            p.pointee.index = idx
            p.pointee.gen = 1
        }
        let idx = p.pointee.index, gen = p.pointee.gen
        p.initialize(to: JustNode(
            rc: 1, type: type, ns: 0, flags: 0, index: idx, gen: gen, parent: nil, firstChild: nil, lastChild: nil,
            prev: nil, next: nil, tag: 0, ownerDoc: 0, payload: nil, wrapper: nil, ext: nil, childCount: 0,
            ifaceID: 0, ownerDocGen: 0))
        s.pointee.liveNodes += 1
        s.pointee.totalAllocated += 1
        return p
    }

    // MARK: factories (all return rc == 1)

    private func setOwner(_ n: JustNodePtr, _ doc: JustNodeRef?) {
        if let d = doc?.p { n.pointee.ownerDoc = d.pointee.index; n.pointee.ownerDocGen = UInt16(truncatingIfNeeded: d.pointee.gen) }
    }

    func createDocument() -> JustNodeRef {
        let p = allocNode(type: JustNodeType.document)
        p.pointee.flags = JustNodeFlag.connected
        return JustNodeRef(p)
    }
    func createFragment(ownerDocument: JustNodeRef? = nil) -> JustNodeRef {
        let p = allocNode(type: JustNodeType.fragment); setOwner(p, ownerDocument); return JustNodeRef(p)
    }
    func createShadowRoot(ownerDocument: JustNodeRef? = nil) -> JustNodeRef {
        let p = allocNode(type: JustNodeType.shadowRoot); setOwner(p, ownerDocument); return JustNodeRef(p)
    }
    /// `mixedCase`: the atom preserves authored case (SVG `linearGradient`); HTML tags are lowercase atoms.
    func createElement(tag: UInt32, ns: UInt8 = JustNS.html, mixedCase: Bool = false,
                       ownerDocument: JustNodeRef? = nil) -> JustNodeRef {
        let p = allocNode(type: JustNodeType.element)
        p.pointee.tag = tag; p.pointee.ns = ns
        if mixedCase { p.pointee.flags |= JustNodeFlag.tagHasUpper }
        setOwner(p, ownerDocument)
        return JustNodeRef(p)
    }
    /// Takes ownership of `data` (+1 transferred); the node stores it.
    func createCharacterData(type: UInt8, data: JustDOMStr, ownerDocument: JustNodeRef? = nil) -> JustNodeRef {
        precondition(type == JustNodeType.text || type == JustNodeType.comment || type == JustNodeType.processingInstruction)
        let p = allocNode(type: type)
        p.pointee.payload = UnsafeMutableRawPointer(data.h)
        setOwner(p, ownerDocument)
        return JustNodeRef(p)
    }
    func createText(_ s: String, ownerDocument: JustNodeRef? = nil) -> JustNodeRef {
        createCharacterData(type: JustNodeType.text, data: string(s), ownerDocument: ownerDocument)
    }
    func createComment(_ s: String, ownerDocument: JustNodeRef? = nil) -> JustNodeRef {
        createCharacterData(type: JustNodeType.comment, data: string(s), ownerDocument: ownerDocument)
    }
    /// Doctype name/public/system ids are stored as attributes (well-known atoms), borrowed strings.
    func createDoctype(name: JustDOMStr, publicId: JustDOMStr, systemId: JustDOMStr,
                       ownerDocument: JustNodeRef? = nil) -> JustNodeRef {
        let p = allocNode(type: JustNodeType.doctype)
        setOwner(p, ownerDocument)
        let r = JustNodeRef(p)
        _ = setAttr(r, name: wk.name, value: name)
        _ = setAttr(r, name: wk.publicId, value: publicId)
        _ = setAttr(r, name: wk.systemId, value: systemId)
        return r
    }

    // MARK: refcounting and destruction

    @inline(__always) func retain(_ p: JustNodePtr) { p.pointee.rc &+= 1 }

    func release(_ p: JustNodePtr) {
        precondition(p.pointee.rc > 0, "node over-released")
        p.pointee.rc -= 1
        guard p.pointee.rc == 0 else { return }
        p.pointee.next = s.pointee.queue
        s.pointee.queue = p
        if s.pointee.draining { return }
        s.pointee.draining = true
        while let n = s.pointee.queue {
            s.pointee.queue = n.pointee.next
            n.pointee.next = nil
            finalize(n)
        }
        s.pointee.draining = false
    }

    private func releaseAttrs(_ p: JustNodePtr) {
        guard p.pointee.type == JustNodeType.element || p.pointee.type == JustNodeType.doctype,
              let raw = p.pointee.payload else { return }
        let a = raw.assumingMemoryBound(to: JustAttrs.self)
        let e = attrEntries(a)
        for i in 0..<Int(a.pointee.count) { JustDOMStr(h: e[i].value).release() }
        a.pointee.classAtoms?.deallocate()
        a.deallocate()
        s.pointee.liveAttrs -= 1
        p.pointee.payload = nil
    }

    /// Frees one node whose rc is 0 (or, when destroying, any live node).
    private func finalize(_ n: JustNodePtr) {
        let destroying = s.pointee.destroying
        s.pointee.willFree?(s.pointee.hookCtx, UnsafeMutableRawPointer(n))
        let t = n.pointee.type
        if t == JustNodeType.element || t == JustNodeType.doctype {
            releaseAttrs(n)
        } else if t == JustNodeType.text || t == JustNodeType.comment || t == JustNodeType.processingInstruction {
            if let raw = n.pointee.payload {
                JustDOMStr(h: raw.assumingMemoryBound(to: JustDOMStrHeader.self)).release()
                n.pointee.payload = nil
            }
        }
        if !destroying {
            let isMapRoot = t == JustNodeType.document || t == JustNodeType.shadowRoot
            var c = n.pointee.firstChild
            while let ch = c {
                let nx = ch.pointee.next
                if isMapRoot { leaveScope(ch, root: n, unregister: false) }
                ch.pointee.parent = nil; ch.pointee.prev = nil; ch.pointee.next = nil
                release(ch)
                c = nx
            }
        }
        if let e = n.pointee.ext {
            if let m = e.pointee.idMap { m.pointee.slots.deallocate(); m.deallocate(); s.pointee.liveIDMaps -= 1 }
            if !destroying {
                if let sr = e.pointee.shadowRoot {
                    sr.pointee.ext?.pointee.shadowHost = nil
                    release(sr)
                }
                if let tc = e.pointee.templateContent { release(tc) }
            }
            e.deinitialize(count: 1); e.deallocate()
            s.pointee.liveExts -= 1
        }
        n.pointee.firstChild = nil; n.pointee.lastChild = nil; n.pointee.ext = nil
        n.pointee.type = JustNodeType.free
        s.pointee.liveNodes -= 1
        if !destroying {
            var g = n.pointee.gen &+ 1
            if g == 0 { g = 1 }
            n.pointee.gen = g
            n.pointee.next = s.pointee.freeHead
            s.pointee.freeHead = n
        }
    }

    // MARK: ext

    @discardableResult
    func ensureExt(_ n: JustNodePtr) -> UnsafeMutablePointer<JustNodeExt> {
        if let e = n.pointee.ext { return e }
        let e = UnsafeMutablePointer<JustNodeExt>.allocate(capacity: 1)
        e.initialize(to: JustNodeExt())
        n.pointee.ext = e
        s.pointee.liveExts += 1
        return e
    }

    // MARK: tree primitives

    /// Appends `child` (moving it if it has a parent). False if refused (cycle / bad types).
    @discardableResult
    func appendChild(_ parent: JustNodeRef, _ child: JustNodeRef) -> Bool { insertBefore(parent, child, ref: nil) }

    /// DOM "insert": `child` before `ref` (nil = append). Moves `child` out of its old parent first; rc-neutral
    /// for a move, +1 for a new edge. Adopts the subtree into the parent's document.
    @discardableResult
    func insertBefore(_ parent: JustNodeRef, _ child: JustNodeRef, ref: JustNodeRef?) -> Bool {
        let P = parent.p, C = child.p
        switch P.pointee.type {
        case JustNodeType.element, JustNodeType.document, JustNodeType.fragment, JustNodeType.shadowRoot: break
        default: return false
        }
        if C.pointee.type == JustNodeType.document || C.pointee.type == JustNodeType.shadowRoot { return false }
        if C == P { return false }
        if C.pointee.firstChild != nil && parent.isDescendant(of: child) { return false }
        var R = ref?.p
        if let r = R, r.pointee.parent != P { return false }
        if R == C { R = C.pointee.next }
        // Leave the old position.
        let hadParent = C.pointee.parent != nil
        if let op = C.pointee.parent {
            let oldRoot = scopeRoot(op)
            unlink(C)
            if let r = oldRoot { leaveScope(C, root: r, unregister: true) }
        } else {
            retain(C)                                  // new tree edge
        }
        _ = hadParent
        // Link.
        C.pointee.parent = P
        if let r = R {
            C.pointee.next = r
            C.pointee.prev = r.pointee.prev
            if let pv = r.pointee.prev { pv.pointee.next = C } else { P.pointee.firstChild = C }
            r.pointee.prev = C
        } else {
            C.pointee.prev = P.pointee.lastChild
            C.pointee.next = nil
            if let l = P.pointee.lastChild { l.pointee.next = C } else { P.pointee.firstChild = C }
            P.pointee.lastChild = C
        }
        P.pointee.childCount += 1
        s.pointee.version &+= 1
        // Adopt and enter the new scope.
        let doc = P.pointee.type == JustNodeType.document ? P.pointee.index : P.pointee.ownerDoc
        if doc != 0 && C.pointee.ownerDoc != doc {
            let dp = nodePtr(doc)
            adopt(C, doc: doc, gen: UInt16(truncatingIfNeeded: dp.pointee.gen))
        }
        if let r = scopeRoot(P) { enterScope(C, root: r) }
        return true
    }

    /// Removes `child` from its parent; releases the tree edge (frees the node if nothing else holds it).
    func remove(_ child: JustNodeRef) {
        let C = child.p
        guard let op = C.pointee.parent else { return }
        let oldRoot = scopeRoot(op)
        unlink(C)
        if let r = oldRoot { leaveScope(C, root: r, unregister: true) }
        s.pointee.version &+= 1
        release(C)
    }

    /// Replaces `old` by `new` (insert before old, then remove old). False if refused.
    @discardableResult
    func replaceChild(_ parent: JustNodeRef, old: JustNodeRef, with new: JustNodeRef) -> Bool {
        guard old.p.pointee.parent == parent.p else { return false }
        if new.p == old.p { return true }
        guard insertBefore(parent, new, ref: old) else { return false }
        remove(old)
        return true
    }

    /// Removes every child (releasing each tree edge).
    func clearChildren(_ parent: JustNodeRef) {
        while let c = parent.p.pointee.firstChild { remove(JustNodeRef(c)) }
    }

    /// Unlinks from the parent's child list without touching rc or scope.
    private func unlink(_ C: JustNodePtr) {
        let P = C.pointee.parent!
        if let pv = C.pointee.prev { pv.pointee.next = C.pointee.next } else { P.pointee.firstChild = C.pointee.next }
        if let nx = C.pointee.next { nx.pointee.prev = C.pointee.prev } else { P.pointee.lastChild = C.pointee.prev }
        P.pointee.childCount -= 1
        C.pointee.parent = nil; C.pointee.prev = nil; C.pointee.next = nil
    }

    // MARK: scope (connected flag, id maps, owner document)

    @inline(__always) private func isMapRoot(_ r: JustNodePtr) -> Bool {
        r.pointee.type == JustNodeType.document || r.pointee.type == JustNodeType.shadowRoot
    }

    /// The Document/ShadowRoot at the top of `n`'s tree, or nil when the tree is detached. O(1) for detached
    /// trees (every node in a map root's tree carries `inIDScope`), O(depth) otherwise.
    private func scopeRoot(_ n: JustNodePtr) -> JustNodePtr? {
        if isMapRoot(n) { return n }
        if n.pointee.flags & JustNodeFlag.inIDScope == 0 { return nil }
        var c = n
        while let q = c.pointee.parent { c = q }
        return c
    }

    private func adopt(_ top: JustNodePtr, doc: UInt32, gen: UInt16) {
        var n: JustNodePtr? = top
        while let c = n {
            c.pointee.ownerDoc = doc; c.pointee.ownerDocGen = gen
            if let e = c.pointee.ext, let sr = e.pointee.shadowRoot { adopt(sr, doc: doc, gen: gen) }
            n = JustNodeRef(c).nextInPreOrder(root: JustNodeRef(top))?.p
        }
    }

    /// Called after `top` has been linked under a parent whose root is `root`.
    private func enterScope(_ top: JustNodePtr, root: JustNodePtr) {
        guard isMapRoot(root) else { return }
        let conn = root.pointee.flags & JustNodeFlag.connected != 0
        var n: JustNodePtr? = top
        while let c = n {
            c.pointee.flags |= JustNodeFlag.inIDScope
            if c.pointee.type == JustNodeType.element {
                if c.pointee.flags & JustNodeFlag.hasID != 0, let a = attrs(c) { idMapAdd(root, a.pointee.idAtom, c) }
            }
            if conn { setConnected(c, true) }
            n = JustNodeRef(c).nextInPreOrder(root: JustNodeRef(top))?.p
        }
    }

    /// Called after `top` was unlinked from a tree whose root was `root`.
    private func leaveScope(_ top: JustNodePtr, root: JustNodePtr, unregister: Bool) {
        guard isMapRoot(root) else { return }
        var n: JustNodePtr? = top
        while let c = n {
            if c.pointee.flags & JustNodeFlag.inIDScope != 0 {
                if unregister, c.pointee.flags & JustNodeFlag.hasID != 0, let a = attrs(c) { idMapRemove(root, a.pointee.idAtom, c) }
                c.pointee.flags &= ~JustNodeFlag.inIDScope
            }
            if c.pointee.flags & JustNodeFlag.connected != 0 { setConnected(c, false) }
            n = JustNodeRef(c).nextInPreOrder(root: JustNodeRef(top))?.p
        }
    }

    /// Sets the flag on `c` and, for a shadow host, on its whole shadow tree (shadow-including connectedness).
    private func setConnected(_ c: JustNodePtr, _ on: Bool) {
        if on { c.pointee.flags |= JustNodeFlag.connected } else { c.pointee.flags &= ~JustNodeFlag.connected }
        if let e = c.pointee.ext {
            if let sr = e.pointee.shadowRoot { setConnectedTree(sr, on) }
        }
    }
    private func setConnectedTree(_ top: JustNodePtr, _ on: Bool) {
        var n: JustNodePtr? = top
        while let c = n {
            setConnected(c, on)
            n = JustNodeRef(c).nextInPreOrder(root: JustNodeRef(top))?.p
        }
    }

    // MARK: shadow root / template content slots

    /// Attaches `root` (type shadowRoot) to `host` (element). The host owns +1 on the root. False if refused.
    @discardableResult
    func setShadowRoot(host: JustNodeRef, root: JustNodeRef) -> Bool {
        guard host.p.pointee.type == JustNodeType.element, root.p.pointee.type == JustNodeType.shadowRoot,
              root.p.pointee.ext?.pointee.shadowHost == nil, host.p.pointee.ext?.pointee.shadowRoot == nil else { return false }
        ensureExt(host.p).pointee.shadowRoot = root.p
        retain(root.p)
        ensureExt(root.p).pointee.shadowHost = host.p
        host.p.pointee.flags |= JustNodeFlag.hasShadow
        setConnectedTree(root.p, host.p.pointee.flags & JustNodeFlag.connected != 0)
        s.pointee.version &+= 1
        return true
    }

    /// Detaches and releases the host's shadow root.
    func removeShadowRoot(host: JustNodeRef) {
        guard let e = host.p.pointee.ext, let sr = e.pointee.shadowRoot else { return }
        e.pointee.shadowRoot = nil
        sr.pointee.ext?.pointee.shadowHost = nil
        host.p.pointee.flags &= ~JustNodeFlag.hasShadow
        setConnectedTree(sr, false)
        s.pointee.version &+= 1
        release(sr)
    }

    /// Stores `<template>` contents (a fragment); the template owns +1. Replaces any previous one.
    func setTemplateContent(host: JustNodeRef, fragment: JustNodeRef) {
        let e = ensureExt(host.p)
        retain(fragment.p)
        if let old = e.pointee.templateContent { release(old) }
        e.pointee.templateContent = fragment.p
    }

    // MARK: attributes

    @inline(__always) func attrs(_ n: JustNodePtr) -> UnsafeMutablePointer<JustAttrs>? {
        n.pointee.payload?.assumingMemoryBound(to: JustAttrs.self)
    }
    @inline(__always) func attrEntries(_ a: UnsafeMutablePointer<JustAttrs>) -> UnsafeMutablePointer<JustDOMAttr> {
        (UnsafeMutableRawPointer(a) + MemoryLayout<JustAttrs>.stride).assumingMemoryBound(to: JustDOMAttr.self)
    }

    private func ensureAttrs(_ n: JustNodePtr) -> UnsafeMutablePointer<JustAttrs> {
        if let a = attrs(n) {
            if a.pointee.count < a.pointee.cap { return a }
            let ncap = a.pointee.cap * 2
            let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<JustAttrs>.stride + Int(ncap) * MemoryLayout<JustDOMAttr>.stride, alignment: 8)
            let b = raw.bindMemory(to: JustAttrs.self, capacity: 1)
            b.initialize(to: a.pointee)
            b.pointee.cap = ncap
            attrEntries(b).update(from: attrEntries(a), count: Int(a.pointee.count))
            a.deallocate()
            n.pointee.payload = raw
            return b
        }
        let cap = 4
        let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<JustAttrs>.stride + cap * MemoryLayout<JustDOMAttr>.stride, alignment: 8)
        let b = raw.bindMemory(to: JustAttrs.self, capacity: 1)
        b.initialize(to: JustAttrs(count: 0, cap: UInt32(cap), idAtom: 0, classCount: 0, classAtoms: nil))
        n.pointee.payload = raw
        s.pointee.liveAttrs += 1
        return b
    }

    func attrIndex(_ n: JustNodePtr, _ name: UInt32) -> Int? {
        guard let a = attrs(n) else { return nil }
        let e = attrEntries(a)
        for i in 0..<Int(a.pointee.count) where e[i].name == name { return i }
        return nil
    }

    /// Sets (adds or replaces) an attribute; `value` is borrowed (retained by the node). True if newly added.
    @discardableResult
    func setAttr(_ node: JustNodeRef, name: UInt32, value: JustDOMStr, flags: UInt32 = 0) -> Bool {
        let n = node.p
        let a = ensureAttrs(n)
        let e = attrEntries(a)
        var added = true
        if let i = attrIndex(n, name) {
            JustDOMStr(h: e[i].value).release()
            e[i].value = value.retain().h
            e[i].flags = flags
            added = false
        } else {
            let i = Int(a.pointee.count)
            let a2 = a.pointee.count < a.pointee.cap ? a : ensureAttrs(n)
            attrEntries(a2)[i] = JustDOMAttr(name: name, flags: flags, value: value.retain().h)
            a2.pointee.count += 1
        }
        attributeChanged(n, name)
        return added
    }

    /// Parser rule (HTML 13.2.5.33): the first occurrence of a duplicate name wins. False if ignored.
    @discardableResult
    func appendParsedAttr(_ node: JustNodeRef, name: UInt32, value: JustDOMStr, flags: UInt32 = 0) -> Bool {
        if attrIndex(node.p, name) != nil { return false }
        return setAttr(node, name: name, value: value, flags: flags)
    }

    /// Removes an attribute (order of the others preserved). True if it existed.
    @discardableResult
    func removeAttr(_ node: JustNodeRef, name: UInt32) -> Bool {
        let n = node.p
        guard let i = attrIndex(n, name), let a = attrs(n) else { return false }
        let e = attrEntries(a)
        JustDOMStr(h: e[i].value).release()
        let cnt = Int(a.pointee.count)
        if i + 1 < cnt { (e + i).update(from: e + i + 1, count: cnt - i - 1) }
        a.pointee.count -= 1
        attributeChanged(n, name)
        return true
    }

    private func attributeChanged(_ n: JustNodePtr, _ name: UInt32) {
        s.pointee.version &+= 1
        s.pointee.attrVersion &+= 1
        guard let a = attrs(n) else { return }
        if n.pointee.type == JustNodeType.doctype { return }
        let wk = s.pointee.wk
        if name == wk.id {
            let oldAtom = a.pointee.idAtom
            var newAtom: UInt32 = 0
            if let i = attrIndex(n, name) {
                let v = JustDOMStr(h: attrEntries(a)[i].value)
                if v.count > 0 { newAtom = v.intern(s.pointee.sink) }
            }
            a.pointee.idAtom = newAtom
            if newAtom != 0 { n.pointee.flags |= JustNodeFlag.hasID } else { n.pointee.flags &= ~JustNodeFlag.hasID }
            if n.pointee.flags & JustNodeFlag.inIDScope != 0, oldAtom != newAtom {
                let root = JustNodeRef(n).root.p
                if oldAtom != 0 { idMapRemove(root, oldAtom, n) }
                if newAtom != 0 { idMapAdd(root, newAtom, n) }
            }
        } else if name == wk.class {
            a.pointee.classAtoms?.deallocate(); a.pointee.classAtoms = nil
            if let i = attrIndex(n, name), JustDOMStr(h: attrEntries(a)[i].value).count > 0 {
                n.pointee.flags |= JustNodeFlag.hasClass
            } else { n.pointee.flags &= ~JustNodeFlag.hasClass }
        } else if name == wk.lang || name == wk.xmlLang {
            if attrIndex(n, wk.lang) != nil || attrIndex(n, wk.xmlLang) != nil { n.pointee.flags |= JustNodeFlag.hasLang }
            else { n.pointee.flags &= ~JustNodeFlag.hasLang }
        }
        if a.pointee.count > 0 { n.pointee.flags |= JustNodeFlag.hasAttrs } else { n.pointee.flags &= ~JustNodeFlag.hasAttrs }
    }

    /// Class tokens (ASCII-whitespace split, de-duplicated, in order) as atoms; built lazily, cached until the
    /// `class` attribute changes. Returns (pointer, count); pointer valid until the next class change.
    func classAtoms(_ node: JustNodeRef) -> (UnsafeMutablePointer<UInt32>?, Int) {
        let n = node.p
        guard let a = attrs(n), let i = attrIndex(n, s.pointee.wk.class) else { return (nil, 0) }
        if let c = a.pointee.classAtoms { return (c, Int(a.pointee.classCount)) }
        let v = JustDOMStr(h: attrEntries(a)[i].value)
        let len = v.count
        let out = UnsafeMutablePointer<UInt32>.allocate(capacity: max(len / 2 + 1, 1))
        var cnt = 0
        var j = 0
        @inline(__always) func ws(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0C || u == 0x0D }
        while j < len {
            while j < len, ws(v.unit(j)) { j += 1 }
            let start = j
            while j < len, !ws(v.unit(j)) { j += 1 }
            if j > start {
                let at: UInt32
                if v.isWide { at = s.pointee.sink.atom(utf16: UnsafeBufferPointer(start: v.utf16 + start, count: j - start)) }
                else { at = s.pointee.sink.atom(latin1: UnsafeBufferPointer(start: v.latin1 + start, count: j - start)) }
                var dup = false
                for k in 0..<cnt where out[k] == at { dup = true; break }
                if !dup { out[cnt] = at; cnt += 1 }
            }
        }
        a.pointee.classAtoms = out
        a.pointee.classCount = UInt32(cnt)
        return (out, cnt)
    }

    // MARK: character data

    /// Replaces the data (borrowed; retained).
    func setData(_ node: JustNodeRef, _ data: JustDOMStr) {
        let n = node.p
        if let old = n.pointee.payload { JustDOMStr(h: old.assumingMemoryBound(to: JustDOMStrHeader.self)).release() }
        n.pointee.payload = UnsafeMutableRawPointer(data.retain().h)
        s.pointee.version &+= 1
    }
    func appendData(_ node: JustNodeRef, latin1 p: UnsafeBufferPointer<UInt8>) {
        let n = node.p
        let cur = JustDOMStr(h: n.pointee.payload!.assumingMemoryBound(to: JustDOMStrHeader.self))
        n.pointee.payload = UnsafeMutableRawPointer(cur.appending(latin1: p).h)
        s.pointee.version &+= 1
    }
    func appendData(_ node: JustNodeRef, utf16 p: UnsafeBufferPointer<UInt16>) {
        let n = node.p
        let cur = JustDOMStr(h: n.pointee.payload!.assumingMemoryBound(to: JustDOMStrHeader.self))
        n.pointee.payload = UnsafeMutableRawPointer(cur.appending(utf16: p).h)
        s.pointee.version &+= 1
    }

    // MARK: id map

    private func idMapEnsure(_ root: JustNodePtr) -> UnsafeMutablePointer<JustIDMap> {
        let e = ensureExt(root)
        if let m = e.pointee.idMap { return m }
        let m = UnsafeMutablePointer<JustIDMap>.allocate(capacity: 1)
        let cap = 16
        let sl = UnsafeMutablePointer<JustIDSlot>.allocate(capacity: cap)
        sl.initialize(repeating: JustIDSlot(atom: 0, pad: 0, node: nil), count: cap)
        m.initialize(to: JustIDMap(slots: sl, cap: UInt32(cap), used: 0, live: 0))
        e.pointee.idMap = m
        s.pointee.liveIDMaps += 1
        return m
    }

    @inline(__always) private func idHash(_ atom: UInt32, _ cap: UInt32) -> Int { Int((atom &* 0x9E37_79B1) & (cap - 1)) }

    private func idMapAdd(_ root: JustNodePtr, _ atom: UInt32, _ node: JustNodePtr) {
        let m = idMapEnsure(root)
        if (m.pointee.used + 1) * 4 > m.pointee.cap * 3 { idMapGrow(m) }
        let cap = m.pointee.cap
        var i = idHash(atom, cap)
        while true {
            let sl = m.pointee.slots + i
            if sl.pointee.atom == 0 || sl.pointee.atom == 0xFFFF_FFFF {
                if sl.pointee.atom == 0 { m.pointee.used += 1 }
                sl.pointee = JustIDSlot(atom: atom, pad: 0, node: node)
                m.pointee.live += 1
                return
            }
            i = (i + 1) & Int(cap - 1)
        }
    }

    private func idMapGrow(_ m: UnsafeMutablePointer<JustIDMap>) {
        let old = m.pointee.slots, oc = Int(m.pointee.cap)
        var nc = oc
        if m.pointee.live * 2 >= m.pointee.cap { nc = oc * 2 }
        let ns = UnsafeMutablePointer<JustIDSlot>.allocate(capacity: nc)
        ns.initialize(repeating: JustIDSlot(atom: 0, pad: 0, node: nil), count: nc)
        for k in 0..<oc where old[k].atom != 0 && old[k].atom != 0xFFFF_FFFF {
            var i = idHash(old[k].atom, UInt32(nc))
            while ns[i].atom != 0 { i = (i + 1) & (nc - 1) }
            ns[i] = old[k]
        }
        old.deallocate()
        m.pointee.slots = ns; m.pointee.cap = UInt32(nc); m.pointee.used = m.pointee.live
    }

    private func idMapRemove(_ root: JustNodePtr, _ atom: UInt32, _ node: JustNodePtr) {
        guard let m = root.pointee.ext?.pointee.idMap else { return }
        let cap = m.pointee.cap
        var i = idHash(atom, cap)
        while m.pointee.slots[i].atom != 0 {
            let sl = m.pointee.slots + i
            if sl.pointee.atom == atom && sl.pointee.node == node {
                sl.pointee.atom = 0xFFFF_FFFF; sl.pointee.node = nil
                m.pointee.live -= 1
                return
            }
            i = (i + 1) & Int(cap - 1)
        }
    }

    /// First element (tree order) with this id in `root`'s tree (a Document or ShadowRoot).
    func getElementById(root: JustNodeRef, atom: UInt32) -> JustNodeRef? {
        guard atom != 0, let m = root.p.pointee.ext?.pointee.idMap else { return nil }
        let cap = m.pointee.cap
        var i = idHash(atom, cap)
        var best: JustNodePtr?
        while m.pointee.slots[i].atom != 0 {
            let sl = m.pointee.slots[i]
            if sl.atom == atom, let c = sl.node {
                if let b = best { if JustNodeRef(c).compareTreeOrder(JustNodeRef(b)) < 0 { best = c } } else { best = c }
            }
            i = (i + 1) & Int(cap - 1)
        }
        return best.map { JustNodeRef($0) }
    }

    /// Number of elements registered under `root` (any id). Tests / diagnostics.
    func idMapCount(root: JustNodeRef) -> Int { Int(root.p.pointee.ext?.pointee.idMap?.pointee.live ?? 0) }
}
