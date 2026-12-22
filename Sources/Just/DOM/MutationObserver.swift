// MutationObserver.swift (DOM-06)
// DOM §4.3 MutationObserver core, pure Swift (no JS). Observers, registrations (including transient ones),
// mutation records and the "queue a mutation record" / "notify mutation observers" algorithms.
//
//  * `JustMutationHub` owns the observers' shared state for one arena. The mutation algorithms (Mutation*.swift)
//    call its `queue*` entry points. Delivery goes to the embedder: the hub calls `scheduleDelivery` once when a
//    record is first queued (the embedder queues a microtask), and the embedder then calls `notify()`. Each
//    observer's callback receives its records. The JS bindings (DOM-21) wrap `JustMutationObserver`.
//  * Registrations live on the observed node: `JustNodeExt.mutationRegs` holds an Unmanaged `JustMutationRegBox`.
//    A node's registrations are dropped when the node is freed: the arena's `willFree` hook must call
//    `hub.nodeWillFree(_:)` (or use `hub.installWillFree()` when nothing else needs the hook).
//  * Records retain every node they mention (+1) and release them when the record dies, so a queued record keeps
//    a removed subtree alive until delivery. Observers are retained by registrations; an embedder that drops an
//    observer without `disconnect()` leaks it until its nodes die (the JS layer owns that policy).
//  * Delivery order is observer creation order (WebKit and Blink sort by creation), not the spec's first-queued
//    order. Records for one observer keep queue order.

import Foundation

nonisolated struct JustDOMException: Error, Equatable, CustomStringConvertible {
    /// A DOMException name, or "TypeError" for the JS TypeError the algorithm throws (observe() option checks).
    let name: String
    let message: String
    var description: String { "\(name): \(message)" }
    var isTypeError: Bool { name == "TypeError" }
    static func hierarchy(_ m: String = "The operation would yield an incorrect node tree.") -> JustDOMException { .init(name: "HierarchyRequestError", message: m) }
    static func notFound(_ m: String = "The object can not be found here.") -> JustDOMException { .init(name: "NotFoundError", message: m) }
    static func indexSize(_ m: String = "The index is not in the allowed range.") -> JustDOMException { .init(name: "IndexSizeError", message: m) }
    static func notSupported(_ m: String = "The operation is not supported.") -> JustDOMException { .init(name: "NotSupportedError", message: m) }
    static func typeError(_ m: String) -> JustDOMException { .init(name: "TypeError", message: m) }
}

/// `MutationObserverInit` as the binding reads it (every member optional where the IDL has no default).
nonisolated struct JustMutationObserverInit {
    var childList = false
    var attributes: Bool?
    var characterData: Bool?
    var subtree = false
    var attributeOldValue: Bool?
    var characterDataOldValue: Bool?
    var attributeFilter: [String]?
    init() {}
}

/// Validated options (DOM §4.3.1 observe steps 1-6).
nonisolated struct JustMutationOptions: Equatable {
    var childList = false
    var attributes = false
    var characterData = false
    var subtree = false
    var attributeOldValue = false
    var characterDataOldValue = false
    var attributeFilter: Set<UInt32>?
}

nonisolated enum JustMutationType: String { case childList, attributes, characterData }

/// Shared option validation for the native arena and host-tree bindings.
nonisolated func justNormalizeMutationOptions(_ i: JustMutationObserverInit) throws(JustDOMException) -> JustMutationOptions {
    var o = JustMutationOptions()
    o.childList = i.childList; o.subtree = i.subtree
    o.attributes = i.attributes ?? (i.attributeOldValue != nil || i.attributeFilter != nil)
    o.characterData = i.characterData ?? (i.characterDataOldValue != nil)
    o.attributeOldValue = i.attributeOldValue ?? false
    o.characterDataOldValue = i.characterDataOldValue ?? false
    let prefix = "Failed to execute 'observe' on 'MutationObserver': "
    if !o.childList && !o.attributes && !o.characterData {
        throw .typeError(prefix + "The options object must set at least one of 'attributes', 'characterData', or 'childList' to true.")
    }
    if o.attributeOldValue && !o.attributes {
        throw .typeError(prefix + "The options object may only set 'attributeOldValue' to true when 'attributes' is true or not present.")
    }
    if i.attributeFilter != nil && !o.attributes {
        throw .typeError(prefix + "The options object may only set 'attributeFilter' when 'attributes' is true or not present.")
    }
    if o.characterDataOldValue && !o.characterData {
        throw .typeError(prefix + "The options object may only set 'characterDataOldValue' to true when 'characterData' is true or not present.")
    }
    return o
}

/// One MutationRecord. Node members are retained by the record.
nonisolated final class JustMutationRecord {
    let type: JustMutationType
    let target: JustNodeRef
    let addedNodes: [JustNodeRef]
    let removedNodes: [JustNodeRef]
    let previousSibling: JustNodeRef?
    let nextSibling: JustNodeRef?
    let attributeName: UInt32          // 0 when not an attributes record
    let attributeNamespace: String?
    let oldValue: JustDOMStr?          // nil reads as null
    private let arena: JustArena

    init(arena: JustArena, type: JustMutationType, target: JustNodeRef, added: [JustNodeRef] = [], removed: [JustNodeRef] = [],
         previous: JustNodeRef? = nil, next: JustNodeRef? = nil, attributeName: UInt32 = 0, attributeNamespace: String? = nil,
         oldValue: JustDOMStr? = nil) {
        self.arena = arena; self.type = type; self.target = target.retain()
        for n in added { n.retain() }
        for n in removed { n.retain() }
        addedNodes = added; removedNodes = removed
        previousSibling = previous?.retain(); nextSibling = next?.retain()
        self.attributeName = attributeName; self.attributeNamespace = attributeNamespace
        self.oldValue = oldValue?.retain()
    }
    deinit {
        target.release()
        for n in addedNodes { n.release() }
        for n in removedNodes { n.release() }
        previousSibling?.release(); nextSibling?.release()
        oldValue?.release()
    }
    var oldValueString: String? { oldValue?.toString() }
}

nonisolated struct JustMutationRegistration {
    let id: Int
    let observer: JustMutationObserver
    var options: JustMutationOptions
    /// 0 for an ordinary registration; for a transient one, the id of the registration it was copied from.
    let transientSource: Int
}

nonisolated final class JustMutationRegBox { var regs: [JustMutationRegistration] = [] }

nonisolated final class JustMutationObserver {
    let id: Int
    let callback: (JustMutationObserver, [JustMutationRecord]) -> Void
    fileprivate(set) var records: [JustMutationRecord] = []
    /// Nodes this observer is registered on (weak: removed by `nodeWillFree`).
    fileprivate var nodes: [JustNodePtr] = []
    fileprivate var isActive = false
    unowned let hub: JustMutationHub

    fileprivate init(id: Int, hub: JustMutationHub, callback: @escaping (JustMutationObserver, [JustMutationRecord]) -> Void) {
        self.id = id; self.hub = hub; self.callback = callback
    }
    func observe(_ target: JustNodeRef, _ options: JustMutationObserverInit) throws { try hub.observe(self, target, options) }
    func disconnect() { hub.disconnect(self) }
    func takeRecords() -> [JustMutationRecord] { let r = records; records = []; return r }
    var observedNodeCount: Int { nodes.count }
}

nonisolated final class JustMutationHub {
    let arena: JustArena
    /// The embedder queues a microtask that calls `notify()`. Called at most once per delivery.
    var scheduleDelivery: (() -> Void)?
    /// Resolves an attribute's namespace flag id (`JustDOMAttr.flags`, 0 = none) to its namespace URI.
    var attributeNamespaceName: ((UInt32) -> String?)?
    private var nextObserverID = 1
    private var nextRegistrationID = 1
    private var registrationCount = 0
    private var active: [JustMutationObserver] = []
    private var deliveryQueued = false

    init(arena: JustArena) { self.arena = arena }

    /// True while any node has a registration (the mutation algorithms skip record work otherwise).
    var hasRegistrations: Bool { registrationCount > 0 }

    func makeObserver(callback: @escaping (JustMutationObserver, [JustMutationRecord]) -> Void) -> JustMutationObserver {
        defer { nextObserverID += 1 }
        return JustMutationObserver(id: nextObserverID, hub: self, callback: callback)
    }

    // MARK: node registration storage

    private func box(_ n: JustNodePtr, create: Bool = false) -> JustMutationRegBox? {
        if let raw = n.pointee.ext?.pointee.mutationRegs { return Unmanaged<JustMutationRegBox>.fromOpaque(raw).takeUnretainedValue() }
        guard create else { return nil }
        let b = JustMutationRegBox()
        arena.ensureExt(n).pointee.mutationRegs = Unmanaged.passRetained(b).toOpaque()
        return b
    }
    private func dropIfEmpty(_ n: JustNodePtr, _ b: JustMutationRegBox) {
        guard b.regs.isEmpty, let raw = n.pointee.ext?.pointee.mutationRegs else { return }
        n.pointee.ext?.pointee.mutationRegs = nil
        Unmanaged<JustMutationRegBox>.fromOpaque(raw).release()
    }

    /// Arena `willFree` step: drops the node's registrations. Call from the embedder's hook.
    func nodeWillFree(_ n: UnsafeMutableRawPointer) {
        let p = n.assumingMemoryBound(to: JustNode.self)
        guard let raw = p.pointee.ext?.pointee.mutationRegs else { return }
        let b = Unmanaged<JustMutationRegBox>.fromOpaque(raw).takeUnretainedValue()
        for r in b.regs { r.observer.nodes.removeAll { $0 == p } }
        registrationCount -= b.regs.count
        b.regs = []
        p.pointee.ext?.pointee.mutationRegs = nil
        Unmanaged<JustMutationRegBox>.fromOpaque(raw).release()
    }

    /// Installs `nodeWillFree` as the arena's hook (for embedders and tests with no other willFree user).
    func installWillFree() {
        arena.setWillFree(ctx: Unmanaged.passUnretained(self).toOpaque()) { ctx, node in
            Unmanaged<JustMutationHub>.fromOpaque(ctx!).takeUnretainedValue().nodeWillFree(node)
        }
    }

    /// The registrations on `node` (ordinary and transient), in registration order.
    func registrations(on node: JustNodeRef) -> [JustMutationRegistration] { box(node.p)?.regs ?? [] }

    // MARK: observe / disconnect (DOM §4.3.1)

    func normalize(_ i: JustMutationObserverInit) throws -> JustMutationOptions {
        var o = try justNormalizeMutationOptions(i)
        if let f = i.attributeFilter { o.attributeFilter = Set(f.map { arena.atom($0) }) }
        return o
    }

    func observe(_ mo: JustMutationObserver, _ target: JustNodeRef, _ init_: JustMutationObserverInit) throws {
        let options = try normalize(init_)
        let b = box(target.p, create: true)!
        if let i = b.regs.firstIndex(where: { $0.observer === mo && $0.transientSource == 0 }) {
            let sid = b.regs[i].id
            for np in mo.nodes { removeRegistrations(np) { $0.observer === mo && $0.transientSource == sid } }
            // Transient removal may have emptied and dropped the box on `target`; re-fetch.
            let b2 = box(target.p, create: true)!
            if let j = b2.regs.firstIndex(where: { $0.id == sid }) { b2.regs[j].options = options }
            return
        }
        b.regs.append(JustMutationRegistration(id: nextRegistrationID, observer: mo, options: options, transientSource: 0))
        nextRegistrationID += 1; registrationCount += 1
        if !mo.nodes.contains(target.p) { mo.nodes.append(target.p) }
    }

    func disconnect(_ mo: JustMutationObserver) {
        for np in mo.nodes { removeRegistrations(np) { $0.observer === mo } }
        mo.nodes = []
        mo.records = []
    }

    private func removeRegistrations(_ n: JustNodePtr, where pred: (JustMutationRegistration) -> Bool) {
        guard let b = box(n) else { return }
        let before = b.regs.count
        b.regs.removeAll(where: pred)
        registrationCount -= before - b.regs.count
        dropIfEmpty(n, b)
    }

    // MARK: transient registered observers (DOM "remove" step)

    /// Called by `remove` after `node` left `parent`: observers with `subtree` on an inclusive ancestor of `parent`
    /// keep seeing `node`'s subtree until their next delivery.
    func addTransientRegistrations(for node: JustNodeRef, removedFrom parent: JustNodeRef) {
        guard registrationCount > 0 else { return }
        var cur: JustNodeRef? = parent
        var add: [JustMutationRegistration] = []
        while let a = cur {
            if let b = box(a.p) {
                for r in b.regs where r.options.subtree {
                    add.append(JustMutationRegistration(id: nextRegistrationID, observer: r.observer, options: r.options, transientSource: r.id))
                    nextRegistrationID += 1
                }
            }
            cur = a.parent
        }
        guard !add.isEmpty else { return }
        let b = box(node.p, create: true)!
        for r in add {
            b.regs.append(r); registrationCount += 1
            if !r.observer.nodes.contains(node.p) { r.observer.nodes.append(node.p) }
        }
    }

    // MARK: queue a mutation record (DOM §4.3.3)

    func queueChildList(target: JustNodeRef, added: [JustNodeRef], removed: [JustNodeRef], previous: JustNodeRef?, next: JustNodeRef?) {
        guard registrationCount > 0 else { return }
        for (mo, _) in interested(target, .childList, 0, 0) {
            enqueue(mo, JustMutationRecord(arena: arena, type: .childList, target: target, added: added, removed: removed, previous: previous, next: next))
        }
    }

    /// `oldValue` is the attribute's value before the change (nil when it was added). `flags` is the attribute's namespace id.
    func queueAttribute(target: JustNodeRef, name: UInt32, flags: UInt32, oldValue: JustDOMStr?) {
        guard registrationCount > 0 else { return }
        for (mo, wantsOld) in interested(target, .attributes, name, flags) {
            enqueue(mo, JustMutationRecord(arena: arena, type: .attributes, target: target, attributeName: name,
                                           attributeNamespace: flags == 0 ? nil : attributeNamespaceName?(flags),
                                           oldValue: wantsOld ? oldValue : nil))
        }
    }

    func queueCharacterData(target: JustNodeRef, oldValue: JustDOMStr) {
        guard registrationCount > 0 else { return }
        for (mo, wantsOld) in interested(target, .characterData, 0, 0) {
            enqueue(mo, JustMutationRecord(arena: arena, type: .characterData, target: target, oldValue: wantsOld ? oldValue : nil))
        }
    }

    /// Steps 1-4: the observers interested in a mutation of `target`, walking its inclusive ancestors (a subtree
    /// registration never reaches across a shadow root), each paired with whether it wants the old value.
    private func interested(_ target: JustNodeRef, _ type: JustMutationType, _ name: UInt32, _ flags: UInt32)
        -> [(JustMutationObserver, Bool)] {
        var out: [(JustMutationObserver, Bool)] = []
        var cur: JustNodeRef? = target
        while let node = cur {
            if let b = box(node.p) {
                for r in b.regs {
                    let o = r.options
                    if node != target && !o.subtree { continue }
                    var wants = false
                    switch type {
                    case .attributes:
                        if !o.attributes { continue }
                        if let f = o.attributeFilter, !f.contains(name) || flags != 0 { continue }
                        wants = o.attributeOldValue
                    case .characterData:
                        if !o.characterData { continue }
                        wants = o.characterDataOldValue
                    case .childList:
                        if !o.childList { continue }
                    }
                    if let i = out.firstIndex(where: { $0.0 === r.observer }) { out[i].1 = out[i].1 || wants }
                    else { out.append((r.observer, wants)) }
                }
            }
            cur = node.parent
        }
        return out
    }

    private func enqueue(_ mo: JustMutationObserver, _ r: JustMutationRecord) {
        mo.records.append(r)
        if !mo.isActive { mo.isActive = true; active.append(mo) }
        if !deliveryQueued { deliveryQueued = true; scheduleDelivery?() }
    }

    // MARK: notify mutation observers (DOM §4.3.2)

    /// Delivers every queued record: observers in creation order, transient registrations dropped first.
    /// Records queued by a callback schedule a new delivery.
    func notify() {
        deliveryQueued = false
        let set = active.sorted { $0.id < $1.id }
        active = []
        for mo in set { mo.isActive = false }
        for mo in set {
            let recs = mo.records
            mo.records = []
            for np in mo.nodes { removeRegistrations(np) { $0.observer === mo && $0.transientSource != 0 } }
            mo.nodes.removeAll { box($0) == nil }
            if !recs.isEmpty { mo.callback(mo, recs) }
        }
    }
}
