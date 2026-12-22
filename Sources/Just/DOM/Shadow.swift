// Shadow.swift (DOM-05)
//
// Shadow DOM core on the DOM-00 arena: attachShadow validity, the shadow root flag byte, named and manual slot
// assignment, assignedNodes/assignedElements, the flat tree (CSS Scoping 1 §2.1), the slotchange signal queue
// (plain data) and the event retargeting helpers. No JS values, no engine dependency; event dispatch, mutation
// records and the IDL thunks live in other packages and call into this file.
//
// MODEL
//  * A shadow root is a `JustNodeType.shadowRoot` node owned by its host through `ext.shadowRoot` (arena
//    `setShadowRoot`). It has NO parent link: its children point at it, `ext.shadowHost` points back (unowned).
//    `JustNodeRef.root` therefore stops at the shadow root (getRootNode() without `composed`).
//  * `ext.shadowFlags` on the root: mode / delegatesFocus / slot assignment / clonable / serializable /
//    declarative (`JustShadowFlag`).
//  * `ext.shadowData` (opaque `JustShadowData`, malloc'd on demand, freed by `JustShadow.willFree`, which the
//    host's arena `willFree` hook MUST call for every dying node):
//      - any node:        manualSlot (a slottable's "manual slot assignment"), manualNodes (a slot's "manually
//                         assigned nodes"), both as `JustNodeID`s so a freed node can never dangle;
//      - a shadow root:   the slot assignment cache (validated against `arena.version`) and the snapshot of what
//                         was last reported through slotchange.
//  * The assignment ("assign slottables for a tree") is recomputed lazily when `arena.version` moved, grouped by
//    slot in tree order, with pointer-sorted lookup tables for slot-of-node and range-of-slot (O(log n)).
//  * slotchange: `JustSlotChangeQueue` is an ordered set of slot ids. `JustShadow.afterChildListChange`,
//    `afterAttributeChange` and `assignSlottablesForTree` diff the new assignment against the last reported one
//    and append changed slots; DOM-06 owns the microtask that drains the queue and fires the events.
//
// Everything is static on `JustShadow` (an immutable struct holding the arena and a few atoms).

import Foundation

nonisolated enum JustShadowFlag {
    static let open: UInt8 = 1 << 0
    static let delegatesFocus: UInt8 = 1 << 1
    static let manual: UInt8 = 1 << 2
    static let clonable: UInt8 = 1 << 3
    static let serializable: UInt8 = 1 << 4
    static let declarative: UInt8 = 1 << 5
}

/// ShadowRootInit as plain data.
nonisolated public struct JustShadowOptions: Sendable {
    public var open: Bool
    public var delegatesFocus = false
    public var manualAssignment = false
    public var clonable = false
    public var serializable = false
    /// Set by the HTML parser for `<template shadowrootmode>` (HTML §13.2.6.4.1).
    public var declarative = false
    public init(open: Bool, delegatesFocus: Bool = false, manualAssignment: Bool = false, clonable: Bool = false,
         serializable: Bool = false, declarative: Bool = false) {
        self.open = open; self.delegatesFocus = delegatesFocus; self.manualAssignment = manualAssignment
        self.clonable = clonable; self.serializable = serializable; self.declarative = declarative
    }
}

nonisolated enum JustAttachShadowResult {
    case ok(JustNodeRef)      // borrowed: the host owns the root
    case notSupported         // NotSupportedError
}

/// Ordered set of slots whose assigned nodes changed ("signal slots"). Plain data; DOM-06 drains it.
nonisolated struct JustSlotChangeQueue {
    var slots: [JustNodeID] = []
    init() {}
    mutating func signal(_ slot: JustNodeRef) {
        let id = slot.id
        if !slots.contains(id) { slots.append(id) }
    }
    /// Returns the queued slots (resolved, dead ones dropped) and clears the queue.
    mutating func take(in arena: JustArena) -> [JustNodeRef] {
        let ids = slots
        slots.removeAll(keepingCapacity: true)
        return ids.compactMap { arena.node($0) }
    }
    var isEmpty: Bool { slots.isEmpty }
}

// MARK: records

nonisolated struct JustPtrIdx { var key: UInt; var idx: UInt32 }

nonisolated struct JustSlotCache {
    var version: UInt64
    var slotCount: Int
    var slots: UnsafeMutablePointer<JustNodePtr>?        // tree order
    var start: UnsafeMutablePointer<UInt32>?             // slotCount + 1 offsets into `nodes`
    var nodes: UnsafeMutablePointer<JustNodePtr>?        // grouped by slot
    var nodeCount: Int
    var slotKeys: UnsafeMutablePointer<JustPtrIdx>?      // sorted by pointer -> slot index
    var nodeKeys: UnsafeMutablePointer<JustPtrIdx>?      // sorted by pointer -> slot index
}

nonisolated struct JustShadowData {
    var manualSlot: JustNodeID = .none
    var manualNodes: UnsafeMutablePointer<JustNodeID>? = nil
    var manualCount: Int = 0
    var manualCap: Int = 0
    var cache: UnsafeMutablePointer<JustSlotCache>? = nil
    /// Snapshot of the last reported assignment: [slotID, count, nodeID...] repeated.
    var sig: UnsafeMutablePointer<UInt64>? = nil
    var sigLen: Int = 0
}

/// Allocation-free iterator over a node's children in the flat tree.
nonisolated struct JustFlatChildren {
    fileprivate var light: JustNodePtr?
    fileprivate var list: UnsafeMutablePointer<JustNodePtr>?
    fileprivate var idx = 0
    fileprivate var end = 0
    mutating func next() -> JustNodeRef? {
        if let l = list {
            if idx < end { let n = l[idx]; idx += 1; return JustNodeRef(n) }
            return nil
        }
        guard let c = light else { return nil }
        light = c.pointee.next
        return JustNodeRef(c)
    }
}

// MARK: JustShadow

nonisolated struct JustShadow {
    let arena: JustArena
    let slotTag: UInt32
    let slotAttr: UInt32
    let nameAttr: UInt32
    let hostTags: [UInt32]

    init(arena: JustArena) {
        self.arena = arena
        slotTag = arena.atom("slot")
        slotAttr = arena.atom("slot")
        nameAttr = arena.wk.name
        hostTags = ["article", "aside", "blockquote", "body", "div", "footer", "h1", "h2", "h3", "h4", "h5", "h6",
                    "header", "main", "nav", "p", "section", "span"].map { arena.atom($0) }
    }

    /// Call from the arena's `willFree` hook for every dying node: frees `ext.shadowData`.
    static func willFree(_ n: JustNodeRef) {
        guard let e = n.ext, let raw = e.pointee.shadowData else { return }
        let d = raw.assumingMemoryBound(to: JustShadowData.self)
        d.pointee.manualNodes?.deallocate()
        if let c = d.pointee.cache { JustShadow.freeCache(c) }
        d.pointee.sig?.deallocate()
        d.deallocate()
        e.pointee.shadowData = nil
    }

    // MARK: shadow root reads

    @inline(__always) static func flags(_ root: JustNodeRef) -> UInt8 { root.ext?.pointee.shadowFlags ?? 0 }
    static func isOpen(_ root: JustNodeRef) -> Bool { flags(root) & JustShadowFlag.open != 0 }
    static func delegatesFocus(_ root: JustNodeRef) -> Bool { flags(root) & JustShadowFlag.delegatesFocus != 0 }
    static func isManualAssignment(_ root: JustNodeRef) -> Bool { flags(root) & JustShadowFlag.manual != 0 }
    static func isClonable(_ root: JustNodeRef) -> Bool { flags(root) & JustShadowFlag.clonable != 0 }
    static func isSerializable(_ root: JustNodeRef) -> Bool { flags(root) & JustShadowFlag.serializable != 0 }
    static func isDeclarative(_ root: JustNodeRef) -> Bool { flags(root) & JustShadowFlag.declarative != 0 }
    /// The host of a shadow root (nil for anything else).
    static func host(of root: JustNodeRef) -> JustNodeRef? { root.isShadowRoot ? root.shadowHost : nil }
    /// `element.shadowRoot` as scripts see it: only an open root.
    static func exposedShadowRoot(of host: JustNodeRef) -> JustNodeRef? {
        guard let r = host.shadowRoot, isOpen(r) else { return nil }
        return r
    }

    // MARK: attachShadow

    /// HTML §4.13.2 "valid custom element name".
    static func isValidCustomElementName(_ name: String) -> Bool {
        let u = Array(name.unicodeScalars)
        guard let f = u.first, f.value >= 0x61, f.value <= 0x7A, u.contains("-") else { return false }
        for c in u {
            let v = c.value
            if v >= 0x41 && v <= 0x5A { return false }
            let ok = v == 0x2D || v == 0x2E || (v >= 0x30 && v <= 0x39) || v == 0x5F || (v >= 0x61 && v <= 0x7A)
                || v == 0xB7 || (v >= 0xC0 && v <= 0xD6) || (v >= 0xD8 && v <= 0xF6) || (v >= 0xF8 && v <= 0x37D)
                || (v >= 0x37F && v <= 0x1FFF) || v == 0x200C || v == 0x200D || v == 0x203F || v == 0x2040
                || (v >= 0x2070 && v <= 0x218F) || (v >= 0x2C00 && v <= 0x2FEF) || (v >= 0x3001 && v <= 0xD7FF)
                || (v >= 0xF900 && v <= 0xFDCF) || (v >= 0xFDF0 && v <= 0xFFFD) || (v >= 0x10000 && v <= 0xEFFFF)
            if !ok { return false }
        }
        switch name {
        case "annotation-xml", "color-profile", "font-face", "font-face-src", "font-face-uri",
             "font-face-format", "font-face-name", "missing-glyph": return false
        default: return true
        }
    }

    /// DOM §4.9 "valid shadow host name" check on an element (HTML namespace, one of the listed names or a valid
    /// custom element name).
    func canHaveShadowRoot(_ host: JustNodeRef) -> Bool {
        guard host.isElement, host.ns == JustNS.html else { return false }
        let t = host.tag
        if hostTags.contains(t) { return true }
        guard let s = arena.sink.name(of: t) else { return false }
        return JustShadow.isValidCustomElementName(s)
    }

    /// `Element.attachShadow(init)` after the IDL layer converted the dictionary (an invalid `mode` is the
    /// caller's TypeError). `definitionDisallowsShadow` is the custom element definition's
    /// `disableShadow` (or a non-"undefined"/"uncustomized" custom element state without a definition).
    /// A declarative root of the same mode is reused: its children are removed and the declarative flag cleared.
    func attachShadow(host: JustNodeRef, options: JustShadowOptions,
                      definitionDisallowsShadow: Bool = false) -> JustAttachShadowResult {
        guard canHaveShadowRoot(host), !definitionDisallowsShadow else { return .notSupported }
        if let existing = host.shadowRoot {
            guard JustShadow.isDeclarative(existing), JustShadow.isOpen(existing) == options.open,
                  !options.declarative else { return .notSupported }
            arena.clearChildren(existing)
            existing.ensureExt().pointee.shadowFlags &= ~JustShadowFlag.declarative
            invalidate(existing)
            return .ok(existing)
        }
        let root = arena.createShadowRoot(ownerDocument: host.ownerDocument)
        var f: UInt8 = 0
        if options.open { f |= JustShadowFlag.open }
        if options.delegatesFocus { f |= JustShadowFlag.delegatesFocus }
        if options.manualAssignment { f |= JustShadowFlag.manual }
        if options.clonable { f |= JustShadowFlag.clonable }
        if options.serializable { f |= JustShadowFlag.serializable }
        if options.declarative { f |= JustShadowFlag.declarative }
        root.ensureExt().pointee.shadowFlags = f
        let ok = arena.setShadowRoot(host: host, root: root)
        root.release()                       // the host owns it now
        guard ok else { return .notSupported }
        return .ok(root)
    }

    // MARK: slot / slottable predicates

    @inline(__always) func isSlot(_ n: JustNodeRef) -> Bool { n.isElement && n.ns == JustNS.html && n.tag == slotTag }
    @inline(__always) func isSlottable(_ n: JustNodeRef) -> Bool { n.isElement || n.isText }

    private func sameName(_ a: JustDOMStr?, _ b: JustDOMStr?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, nil): return x.count == 0
        case (nil, let y?): return y.count == 0
        case (let x?, let y?): return x.equals(y)
        }
    }

    /// Slot name (`name` attribute) and slottable name (`slot` attribute) are compared by value, "" when absent.
    func slotNameMatches(slot: JustNodeRef, slottable: JustNodeRef) -> Bool {
        sameName(slot.attribute(nameAttr), slottable.isElement ? slottable.attribute(slotAttr) : nil)
    }

    /// The shadow root whose tree contains `n` (nil in a document tree or detached tree).
    func containingShadowRoot(_ n: JustNodeRef) -> JustNodeRef? {
        let r = n.root
        return r.isShadowRoot ? r : nil
    }

    // MARK: data records

    private func data(_ n: JustNodeRef, create: Bool) -> UnsafeMutablePointer<JustShadowData>? {
        if let e = n.ext, let raw = e.pointee.shadowData { return raw.assumingMemoryBound(to: JustShadowData.self) }
        guard create else { return nil }
        let d = UnsafeMutablePointer<JustShadowData>.allocate(capacity: 1)
        d.initialize(to: JustShadowData())
        n.ensureExt().pointee.shadowData = UnsafeMutableRawPointer(d)
        return d
    }

    private func invalidate(_ root: JustNodeRef) {
        if let d = data(root, create: false), let c = d.pointee.cache { c.pointee.version = 0 }
    }

    private static func freeCache(_ c: UnsafeMutablePointer<JustSlotCache>) {
        c.pointee.slots?.deallocate(); c.pointee.start?.deallocate(); c.pointee.nodes?.deallocate()
        c.pointee.slotKeys?.deallocate(); c.pointee.nodeKeys?.deallocate()
        c.deallocate()
    }

    // MARK: assignment cache

    /// The assignment for a shadow root, recomputed when the arena changed since it was built.
    private func cache(_ root: JustNodeRef) -> UnsafeMutablePointer<JustSlotCache> {
        let d = data(root, create: true)!
        if let c = d.pointee.cache, c.pointee.version == arena.version { return c }
        if let c = d.pointee.cache { JustShadow.freeCache(c); d.pointee.cache = nil }
        let c = UnsafeMutablePointer<JustSlotCache>.allocate(capacity: 1)
        c.initialize(to: JustSlotCache(version: arena.version, slotCount: 0, slots: nil, start: nil, nodes: nil,
                                       nodeCount: 0, slotKeys: nil, nodeKeys: nil))
        build(root, into: c)
        d.pointee.cache = c
        return c
    }

    /// DOM "assign slottables for a tree" over one shadow root.
    private func build(_ root: JustNodeRef, into c: UnsafeMutablePointer<JustSlotCache>) {
        // Slots in tree order (descendants of the root; nested shadow trees are not entered).
        var slotList: [JustNodePtr] = []
        var n = root.firstChild
        while let x = n {
            if isSlot(x) { slotList.append(x.p) }
            n = x.nextInPreOrder(root: root)
        }
        let sc = slotList.count
        c.pointee.slotCount = sc
        guard sc > 0, let host = root.shadowHost else { return }
        let slots = UnsafeMutablePointer<JustNodePtr>.allocate(capacity: sc)
        for i in 0..<sc { slots[i] = slotList[i] }
        let start = UnsafeMutablePointer<UInt32>.allocate(capacity: sc + 1)
        start.initialize(repeating: 0, count: sc + 1)
        c.pointee.slots = slots; c.pointee.start = start

        var pairNode: [JustNodePtr] = []     // slottables in final grouped order
        var pairSlot: [UInt32] = []
        if JustShadow.isManualAssignment(root) {
            for i in 0..<sc {
                let slot = JustNodeRef(slots[i])
                start[i] = UInt32(pairNode.count)
                guard let d = data(slot, create: false), let ids = d.pointee.manualNodes else { continue }
                for k in 0..<d.pointee.manualCount {
                    guard let node = arena.node(ids[k]), node.p.pointee.parent == host.p, isSlottable(node),
                          let nd = data(node, create: false), nd.pointee.manualSlot == slot.id else { continue }
                    pairNode.append(node.p); pairSlot.append(UInt32(i))
                }
            }
            start[sc] = UInt32(pairNode.count)
        } else {
            var tmpNode: [JustNodePtr] = []
            var tmpSlot: [UInt32] = []
            var counts = [UInt32](repeating: 0, count: sc)
            var ch = host.firstChild
            while let x = ch {
                if isSlottable(x) {
                    var i = 0
                    while i < sc {
                        if slotNameMatches(slot: JustNodeRef(slots[i]), slottable: x) { break }
                        i += 1
                    }
                    if i < sc { tmpNode.append(x.p); tmpSlot.append(UInt32(i)); counts[i] += 1 }
                }
                ch = x.nextSibling
            }
            var acc: UInt32 = 0
            for i in 0..<sc { start[i] = acc; acc += counts[i] }
            start[sc] = acc
            var fill = [UInt32](repeating: 0, count: sc)
            pairNode = [JustNodePtr](repeating: tmpNode.first ?? slots[0], count: tmpNode.count)
            pairSlot = [UInt32](repeating: 0, count: tmpNode.count)
            for j in 0..<tmpNode.count {
                let s = Int(tmpSlot[j])
                let pos = Int(start[s] + fill[s]); fill[s] += 1
                pairNode[pos] = tmpNode[j]; pairSlot[pos] = tmpSlot[j]
            }
        }
        let total = pairNode.count
        c.pointee.nodeCount = total
        if total > 0 {
            let nodes = UnsafeMutablePointer<JustNodePtr>.allocate(capacity: total)
            let keys = UnsafeMutablePointer<JustPtrIdx>.allocate(capacity: total)
            for j in 0..<total {
                nodes[j] = pairNode[j]
                keys[j] = JustPtrIdx(key: UInt(bitPattern: pairNode[j]), idx: pairSlot[j])
            }
            var kb = UnsafeMutableBufferPointer(start: keys, count: total); kb.sort { $0.key < $1.key }
            c.pointee.nodes = nodes; c.pointee.nodeKeys = keys
        }
        let sk = UnsafeMutablePointer<JustPtrIdx>.allocate(capacity: sc)
        for i in 0..<sc { sk[i] = JustPtrIdx(key: UInt(bitPattern: slots[i]), idx: UInt32(i)) }
        var sb = UnsafeMutableBufferPointer(start: sk, count: sc); sb.sort { $0.key < $1.key }
        c.pointee.slotKeys = sk
    }

    private func search(_ keys: UnsafeMutablePointer<JustPtrIdx>?, _ count: Int, _ p: JustNodePtr) -> UInt32? {
        guard let k = keys else { return nil }
        let key = UInt(bitPattern: p)
        var lo = 0, hi = count
        while lo < hi {
            let m = (lo + hi) >> 1
            if k[m].key < key { lo = m + 1 } else { hi = m }
        }
        return lo < count && k[lo].key == key ? k[lo].idx : nil
    }

    // MARK: find a slot / find slottables

    /// DOM "find a slot": the slot `slottable` is assigned to. `openOnly` = the "open" flag (`assignedSlot`).
    func findSlot(_ slottable: JustNodeRef, openOnly: Bool = false) -> JustNodeRef? {
        guard isSlottable(slottable), let parent = slottable.parent, let root = parent.shadowRoot else { return nil }
        if openOnly && !JustShadow.isOpen(root) { return nil }
        let c = cache(root)
        guard let i = search(c.pointee.nodeKeys, c.pointee.nodeCount, slottable.p) else { return nil }
        return JustNodeRef(c.pointee.slots![Int(i)])
    }

    /// Raw view of a slot's assigned nodes (DOM "find slottables"): valid until the next tree change.
    func assignedBuffer(_ slot: JustNodeRef) -> (UnsafeMutablePointer<JustNodePtr>?, Int) {
        guard isSlot(slot), let root = containingShadowRoot(slot) else { return (nil, 0) }
        let c = cache(root)
        guard let i = search(c.pointee.slotKeys, c.pointee.slotCount, slot.p) else { return (nil, 0) }
        let s = Int(c.pointee.start![Int(i)]), e = Int(c.pointee.start![Int(i) + 1])
        guard e > s, let nodes = c.pointee.nodes else { return (nil, 0) }
        return (nodes + s, e - s)
    }

    /// `slot.assignedNodes()` / `assignedNodes({flatten:true})`.
    func assignedNodes(_ slot: JustNodeRef, flatten: Bool = false) -> [JustNodeRef] {
        guard isSlot(slot), containingShadowRoot(slot) != nil else { return [] }
        var out: [JustNodeRef] = []
        if flatten { flattened(slot, into: &out, depth: 0) }
        else { let (b, n) = assignedBuffer(slot); for i in 0..<n { out.append(JustNodeRef(b![i])) } }
        return out
    }

    /// `slot.assignedElements(...)`.
    func assignedElements(_ slot: JustNodeRef, flatten: Bool = false) -> [JustNodeRef] {
        assignedNodes(slot, flatten: flatten).filter { $0.isElement }
    }

    /// DOM "find flattened slottables".
    private func flattened(_ slot: JustNodeRef, into out: inout [JustNodeRef], depth: Int) {
        guard depth < 64, containingShadowRoot(slot) != nil else { return }
        var list: [JustNodeRef] = []
        let (b, n) = assignedBuffer(slot)
        for i in 0..<n { list.append(JustNodeRef(b![i])) }
        if list.isEmpty {
            var c = slot.firstChild
            while let x = c { if isSlottable(x) { list.append(x) }; c = x.nextSibling }
        }
        for x in list {
            if isSlot(x), containingShadowRoot(x) != nil { flattened(x, into: &out, depth: depth + 1) }
            else { out.append(x) }
        }
    }

    // MARK: manual assignment

    /// `slot.assign(...nodes)` (HTMLSlotElement.assign). `nodes` are already Element/Text (IDL `(Element or Text)`).
    func assign(slot: JustNodeRef, nodes: [JustNodeRef]) {
        guard isSlot(slot) else { return }
        let sd = data(slot, create: true)!
        // 1. clear the manual slot assignment of this slot's current nodes
        for k in 0..<sd.pointee.manualCount {
            if let old = arena.node(sd.pointee.manualNodes![k]), let od = data(old, create: false),
               od.pointee.manualSlot == slot.id { od.pointee.manualSlot = .none }
        }
        invalidateRoot(of: slot)
        sd.pointee.manualCount = 0
        // 2. ordered set; take each node out of the slot it was assigned to
        var set: [JustNodeRef] = []
        for n in nodes where isSlottable(n) && !set.contains(n) {
            if let nd = data(n, create: false), !nd.pointee.manualSlot.isNone, nd.pointee.manualSlot != slot.id,
               let other = arena.node(nd.pointee.manualSlot) {
                removeManual(slot: other, node: n)
                invalidateRoot(of: other)
            }
            set.append(n)
        }
        // 3. record
        for n in set {
            data(n, create: true)!.pointee.manualSlot = slot.id
            appendManual(sd, n.id)
        }
    }

    private func invalidateRoot(of slot: JustNodeRef) {
        let r = slot.root
        if r.isShadowRoot { invalidate(r) }
    }

    private func removeManual(slot: JustNodeRef, node: JustNodeRef) {
        guard let d = data(slot, create: false), let ids = d.pointee.manualNodes else { return }
        var w = 0
        for k in 0..<d.pointee.manualCount where ids[k] != node.id { ids[w] = ids[k]; w += 1 }
        d.pointee.manualCount = w
    }

    private func appendManual(_ d: UnsafeMutablePointer<JustShadowData>, _ id: JustNodeID) {
        if d.pointee.manualCount == d.pointee.manualCap {
            let ncap = max(4, d.pointee.manualCap * 2)
            let p = UnsafeMutablePointer<JustNodeID>.allocate(capacity: ncap)
            if let o = d.pointee.manualNodes { p.update(from: o, count: d.pointee.manualCount); o.deallocate() }
            d.pointee.manualNodes = p; d.pointee.manualCap = ncap
        }
        d.pointee.manualNodes![d.pointee.manualCount] = id
        d.pointee.manualCount += 1
    }

    // MARK: slotchange signalling

    /// Spec "signal a slot change" for fallback content: `parent` is a slot in a shadow tree with no assigned nodes.
    func signalFallbackChange(parent: JustNodeRef, _ q: inout JustSlotChangeQueue) {
        guard isSlot(parent), containingShadowRoot(parent) != nil else { return }
        let (_, n) = assignedBuffer(parent)
        if n == 0 { q.signal(parent) }
    }

    /// "Assign slottables for a tree" on `root` plus the diff against what was last reported: every slot whose
    /// assigned nodes differ (or that gained nodes) is appended to `q` in tree order.
    func assignSlottablesForTree(root: JustNodeRef, _ q: inout JustSlotChangeQueue) {
        guard root.isShadowRoot else { return }
        let c = cache(root)
        let d = data(root, create: true)!
        let sc = c.pointee.slotCount
        var out: [UInt64] = []
        for i in 0..<sc {
            let slot = JustNodeRef(c.pointee.slots![i])
            let s = Int(c.pointee.start![i]), e = Int(c.pointee.start![i + 1])
            let from = out.count
            out.append(UInt64(slot.id.raw)); out.append(UInt64(e - s))
            for j in s..<e { out.append(UInt64(JustNodeRef(c.pointee.nodes![j]).id.raw)) }
            // find the old entry
            var changed = e > s
            var o = 0
            while o + 1 < d.pointee.sigLen {
                let cnt = Int(d.pointee.sig![o + 1])
                if d.pointee.sig![o] == UInt64(slot.id.raw) {
                    changed = cnt != e - s
                    if !changed { for k in 0..<cnt where d.pointee.sig![o + 2 + k] != out[from + 2 + k] { changed = true; break } }
                    break
                }
                o += 2 + cnt
            }
            if changed { q.signal(slot) }
        }
        d.pointee.sig?.deallocate()
        if out.isEmpty { d.pointee.sig = nil; d.pointee.sigLen = 0 }
        else {
            let p = UnsafeMutablePointer<UInt64>.allocate(capacity: out.count)
            for k in 0..<out.count { p[k] = out[k] }
            d.pointee.sig = p; d.pointee.sigLen = out.count
        }
    }

    /// After children of `parent` were inserted or removed (spec insert/remove steps): fallback signal for a slot
    /// parent, and re-assignment of the host's shadow tree and of the tree `parent` lives in.
    func afterChildListChange(parent: JustNodeRef, _ q: inout JustSlotChangeQueue) {
        signalFallbackChange(parent: parent, &q)
        if let r = parent.shadowRoot { assignSlottablesForTree(root: r, &q) }
        let r = parent.root
        if r.isShadowRoot { assignSlottablesForTree(root: r, &q) }
    }

    /// After attribute `name` changed on `element` (spec attribute change steps for `slot` and `name`).
    func afterAttributeChange(element: JustNodeRef, name: UInt32, _ q: inout JustSlotChangeQueue) {
        if name == slotAttr, let p = element.parent, let r = p.shadowRoot { assignSlottablesForTree(root: r, &q) }
        if name == nameAttr, isSlot(element) {
            let r = element.root
            if r.isShadowRoot { assignSlottablesForTree(root: r, &q) }
        }
    }

    // MARK: flat tree

    /// This node's children in the flat tree: a host shows its shadow root's children, a slot its assigned nodes
    /// (its own children as fallback), everything else its children.
    func flatTreeChildren(of n: JustNodeRef) -> JustFlatChildren {
        var it = JustFlatChildren()
        if n.has(JustNodeFlag.hasShadow), let r = n.shadowRoot { it.light = r.p.pointee.firstChild; return it }
        if isSlot(n) {
            let (b, cnt) = assignedBuffer(n)
            if cnt > 0 { it.list = b; it.idx = 0; it.end = cnt; return it }
        }
        it.light = n.p.pointee.firstChild
        return it
    }

    /// The flat-tree parent: the host for the top of a shadow tree, the slot for an assigned light child, nil for
    /// an unassigned light child of a host (it has no box) and for a shadow root.
    func flatTreeParent(of n: JustNodeRef) -> JustNodeRef? {
        guard !n.isShadowRoot, let p = n.parent else { return nil }
        if p.isShadowRoot { return p.shadowHost }
        if p.has(JustNodeFlag.hasShadow) { return findSlot(n) }
        return p
    }

    /// A light child of a shadow host that no slot takes: not rendered (CSS Scoping 1 §2.1).
    func isUnslottedLightChild(_ n: JustNodeRef) -> Bool {
        guard let p = n.parent, p.has(JustNodeFlag.hasShadow) else { return false }
        return findSlot(n) == nil
    }

    // MARK: shadow-including tree helpers

    /// DOM "shadow-including root": climbs through shadow hosts.
    static func shadowIncludingRoot(_ n: JustNodeRef) -> JustNodeRef {
        var r = n.root
        while r.isShadowRoot, let h = r.shadowHost { r = h.root }
        return r
    }

    /// `getRootNode({composed})`.
    static func rootNode(_ n: JustNodeRef, composed: Bool) -> JustNodeRef {
        composed ? shadowIncludingRoot(n) : n.root
    }

    /// True when `a` is a shadow-including inclusive ancestor of `b`.
    static func isShadowIncludingInclusiveAncestor(_ a: JustNodeRef, of b: JustNodeRef) -> Bool {
        var cur: JustNodeRef? = b
        while let c = cur {
            if c == a { return true }
            if let p = c.parent { cur = p }
            else if c.isShadowRoot { cur = c.shadowHost }
            else { cur = nil }
        }
        return false
    }

    /// Pre-condition check for inserting `node` under `parent` that the arena does not do: a host (or an ancestor
    /// of one) inserted into its own shadow tree would make the shadow-including tree cyclic. DOM-06 throws
    /// HierarchyRequestError when this is true.
    static func wouldCreateShadowCycle(inserting node: JustNodeRef, under parent: JustNodeRef) -> Bool {
        isShadowIncludingInclusiveAncestor(node, of: parent)
    }

    /// Shadow-including pre-order successor: node, its shadow tree, then its children.
    static func nextShadowIncluding(_ n: JustNodeRef, root: JustNodeRef) -> JustNodeRef? {
        if let sr = n.shadowRoot { return sr }
        if let c = n.firstChild { return c }
        var cur = n
        while true {
            if cur == root { return nil }
            if cur.isShadowRoot {
                guard let h = cur.shadowHost else { return nil }
                if let c = h.firstChild { return c }
                cur = h
                continue
            }
            if let s = cur.nextSibling { return s }
            guard let p = cur.parent else { return nil }
            cur = p
        }
    }

    // MARK: retargeting (DOM §2.5 "retarget") and the event "get the parent"

    /// DOM "retarget A against B".
    static func retarget(_ a: JustNodeRef, against b: JustNodeRef?) -> JustNodeRef {
        var a = a
        while true {
            let r = a.root
            guard r.isShadowRoot else { return a }
            if let b = b, isShadowIncludingInclusiveAncestor(r, of: b) { return a }
            guard let h = r.shadowHost else { return a }
            a = h
        }
    }

    /// DOM "get the parent" of an event path node: the assigned slot for a slottable, a shadow root's host (unless
    /// the event is not composed and the shadow root is the root of the original target), else the parent.
    /// `stopAtRoot` is the shadow root that a non-composed event must not leave (nil when composed).
    func eventParent(of n: JustNodeRef, stopAtRoot: JustNodeRef?) -> JustNodeRef? {
        if n.isShadowRoot {
            if let s = stopAtRoot, s == n { return nil }
            return n.shadowHost
        }
        if isSlottable(n), let s = findSlot(n) { return s }
        return n.parent
    }

    /// The event path from `target` up (target first), as plain nodes. `composed == false` stops at the shadow root
    /// the target lives in. Closed shadow roots are included: filtering by mode is `composedPath`'s job.
    func eventPath(from target: JustNodeRef, composed: Bool) -> [JustNodeRef] {
        let stop: JustNodeRef? = composed ? nil : (target.root.isShadowRoot ? target.root : nil)
        var out: [JustNodeRef] = []
        var cur: JustNodeRef? = target
        while let c = cur {
            out.append(c)
            cur = eventParent(of: c, stopAtRoot: stop)
        }
        return out
    }
}
