// DOM-21: MutationObserver over JustHostNode. The host tree differs from the engine-owned arena,
// but both implementations use the same option validation and record kinds.

import Foundation

nonisolated private final class JustHostMutationRegistration {
    /// The target by state key (`JustNodeStateRef`): a registration lives as long as its node, not the host object
    /// (WebKit: the node owns its registered observers), so a released and recreated host object is still observed.
    var target: JustNodeStateRef
    weak var observer: JustHostMutationObserver?
    var targetID: JustHostNodeKey { target.key }
    let sourceID: ObjectIdentifier?
    var options: JustMutationOptions
    var attributeFilter: Set<String>?

    init(_ target: JustHostNode, observer: JustHostMutationObserver, options: JustMutationOptions,
         attributeFilter: Set<String>?, sourceID: ObjectIdentifier? = nil) {
        self.target = JustNodeStateRef(target)
        self.observer = observer
        self.options = options
        self.attributeFilter = attributeFilter
        self.sourceID = sourceID
    }

    func matches(_ type: JustMutationType, attribute: JustHostAttribute?) -> Bool {
        switch type {
        case .childList: return options.childList
        case .characterData: return options.characterData
        case .attributes:
            guard options.attributes, let attribute else { return false }
            guard let attributeFilter else { return true }
            return attribute.namespaceURI == nil && attributeFilter.contains(attribute.localName)
        }
    }
}

nonisolated private final class JustHostMutationObserver: JustWrapperImpl {
    let id: Int
    weak var state: JustHostMutationState?
    var callback: JustValue
    var registrations: [JustHostMutationRegistration] = []
    var records: [JustHostMutationRecord] = []

    init(id: Int, state: JustHostMutationState, callback: JustValue) {
        self.id = id
        self.state = state
        self.callback = justDupped(callback)
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, callback)
    }

    override func release(_ h: JustHeapPtr) {
        justFree(h, callback)
        callback = .undefined
        records.removeAll()
    }

    func takeRecords() -> [JustHostMutationRecord] {
        let batch = records
        records = []
        return batch
    }
}

nonisolated private final class JustHostMutationRecord: JustWrapperImpl {
    let type: JustMutationType
    let target: JustHostNode
    let added: [JustHostNode]
    let removed: [JustHostNode]
    let previous: JustHostNode?
    let next: JustHostNode?
    let attributeName: String?
    let attributeNamespace: String?
    let oldValue: String?

    init(_ type: JustMutationType, target: JustHostNode, added: [JustHostNode], removed: [JustHostNode],
         previous: JustHostNode?, next: JustHostNode?, attribute: JustHostAttribute?, oldValue: String?) {
        self.type = type
        self.target = target
        self.added = added
        self.removed = removed
        self.previous = previous
        self.next = next
        self.attributeName = attribute?.localName
        self.attributeNamespace = attribute?.namespaceURI
        self.oldValue = oldValue
    }
}

nonisolated final class JustHostMutationState {
    private var registrations: [JustHostNodeKey: [JustHostMutationRegistration]] = [:]
    private var observers: [Int: JustHostMutationObserver] = [:]
    private var pending: [Int: JustHostMutationObserver] = [:]
    private var nextID = 0
    private var scheduled = false

    var hasRegistrations: Bool { !registrations.isEmpty }

    fileprivate func makeObserver(_ callback: JustValue) -> JustHostMutationObserver {
        nextID += 1
        return JustHostMutationObserver(id: nextID, state: self, callback: callback)
    }

    fileprivate func observe(_ h: JustHeapPtr, _ observer: JustHostMutationObserver, target: JustHostNode,
                             options: JustMutationOptions, filter: Set<String>?) {
        let key = target.justStateKey
        if let existing = observer.registrations.first(where: { $0.target.matches(target) && $0.sourceID == nil }) {
            existing.target.node = target
            let source = ObjectIdentifier(existing)
            removeRegistrations(for: observer) { $0.sourceID == source }
            existing.options = options
            existing.attributeFilter = filter
        } else {
            let registration = JustHostMutationRegistration(target, observer: observer, options: options, attributeFilter: filter)
            registrations[key, default: []].append(registration)
            observer.registrations.append(registration)
        }
        observers[observer.id] = observer
        observer.root(h)
    }

    private func removeRegistrations(for observer: JustHostMutationObserver,
                                     where predicate: (JustHostMutationRegistration) -> Bool) {
        observer.registrations.removeAll { registration in
            guard predicate(registration) else { return false }
            let key = registration.targetID
            registrations[key]?.removeAll { $0 === registration }
            if registrations[key]?.isEmpty == true { registrations.removeValue(forKey: key) }
            return true
        }
    }

    fileprivate func disconnect(_ h: JustHeapPtr, _ observer: JustHostMutationObserver) {
        removeRegistrations(for: observer) { _ in true }
        observer.records.removeAll()
        observers.removeValue(forKey: observer.id)
        pending.removeValue(forKey: observer.id)
        observer.unroot(h)
    }

    func sweep(_ h: JustHeapPtr) {
        for observer in Array(observers.values) {
            removeRegistrations(for: observer) { !$0.target.alive }
            if observer.registrations.isEmpty && observer.records.isEmpty { disconnect(h, observer) }
        }
    }

    func release(_ h: JustHeapPtr) {
        for observer in Array(observers.values) { disconnect(h, observer) }
        pending.removeAll()
    }

    /// When a subtree leaves its parent, subtree observers are copied to its root for this checkpoint.
    func willRemove(_ h: JustHeapPtr, _ node: JustHostNode, from parent: JustHostNode) {
        var ancestor: JustHostNode? = parent
        let key = node.justStateKey
        while let current = ancestor {
            for registration in registrations[current.justStateKey] ?? [] where registration.options.subtree {
                guard registration.target.matches(current), let observer = registration.observer else { continue }
                let source = registration.sourceID ?? ObjectIdentifier(registration)
                if registrations[key]?.contains(where: { $0.observer === observer && $0.sourceID == source }) == true { continue }
                let transient = JustHostMutationRegistration(node, observer: observer, options: registration.options,
                                                             attributeFilter: registration.attributeFilter, sourceID: source)
                observer.registrations.append(transient)
                registrations[key, default: []].append(transient)
                schedule(h, observer: observer)
            }
            ancestor = current.justParent
        }
    }

    func queue(_ h: JustHeapPtr, _ type: JustMutationType, target: JustHostNode,
               added: [JustHostNode] = [], removed: [JustHostNode] = [], previous: JustHostNode? = nil,
               next: JustHostNode? = nil, attribute: JustHostAttribute? = nil, oldValue: String? = nil) {
        guard !registrations.isEmpty else { return }
        var interested: [Int: (observer: JustHostMutationObserver, wantsOldValue: Bool)] = [:]
        var ancestor: JustHostNode? = target
        while let current = ancestor {
            for r in registrations[current.justStateKey] ?? [] {
                guard r.target.matches(current), r.options.subtree || current === target,
                      r.matches(type, attribute: attribute), let observer = r.observer else { continue }
                let wantsOld = type == .attributes ? r.options.attributeOldValue : r.options.characterDataOldValue
                interested[observer.id] = (observer, interested[observer.id]?.wantsOldValue == true || wantsOld)
            }
            ancestor = current.justParent
        }
        for (observer, wantsOldValue) in interested.values {
            observer.records.append(JustHostMutationRecord(type, target: target, added: added, removed: removed,
                                                           previous: previous, next: next, attribute: attribute,
                                                           oldValue: wantsOldValue ? oldValue : nil))
            schedule(h, observer: observer)
        }
    }

    private func schedule(_ h: JustHeapPtr, observer: JustHostMutationObserver) {
        pending[observer.id] = observer
        if !scheduled {
            scheduled = true
            justEnqueueHostJob(h, justHostMutationDelivery)
        }
    }

    fileprivate func notify(_ h: JustHeapPtr) {
        scheduled = false
        let batch = pending.values.sorted { $0.id < $1.id }
        pending.removeAll()
        for observer in batch {
            let records = observer.takeRecords()
            removeRegistrations(for: observer) { $0.sourceID != nil }
            guard !records.isEmpty, observer.obj != nil else { continue }
            let value = observer.value()
            let callback = justDupped(observer.callback)
            let entries = justHostMutationArray(h, records)
            defer { justFree(h, value); justFree(h, callback); justFree(h, entries) }
            if entries.isException {
                justLoopReport(h)
                if justLoopTerminated(h) { break }
            } else if !justObserverInvoke(h, callback, entries, value) { break }
        }
        sweep(h)
    }
}

nonisolated private let justHostMutationDelivery: JustHostJobFn = { heap, _, _, _ in
    let h = justHeap(heap)
    justHostMutationsIfAny(h)?.notify(h)
}

@inline(__always) nonisolated func justHostMutationsIfAny(_ h: JustHeapPtr) -> JustHostMutationState? {
    justHostStateIfAny(h.pointee.realm)?.page?.mutations
}

nonisolated private func justHostMutationArray(_ h: JustHeapPtr, _ records: [JustHostMutationRecord]) -> JustValue {
    var entries: [JustValue] = []
    entries.reserveCapacity(records.count)
    for record in records {
        let value = justImplNewWrapper(h, "MutationRecord", record)
        if value.isException {
            for entry in entries { justFree(h, entry) }
            return value
        }
        entries.append(value)
    }
    return justObserverArray(h, entries)
}

nonisolated func justImpl_MutationObserver_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ callback: JustValue) -> JustValue {
    let page = justDOMPage(h)
    let state = page.mutations ?? JustHostMutationState()
    page.mutations = state
    return justImplNewWrapper(h, "MutationObserver", state.makeObserver(callback), newTarget: newTarget)
}

nonisolated func justImpl_MutationObserver_observe(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>,
                                                   _ target: UnsafeMutablePointer<JustObject>, _ options: JustIDLDict_MutationObserverInit) {
    let observer = justImplOf(object, JustHostMutationObserver.self)
    var initOptions = JustMutationObserverInit()
    initOptions.childList = options.childList
    initOptions.subtree = options.subtree
    initOptions.attributes = options.attributes
    initOptions.characterData = options.characterData
    initOptions.attributeOldValue = options.attributeOldValue
    initOptions.characterDataOldValue = options.characterDataOldValue
    if let names = options.attributeFilter {
        initOptions.attributeFilter = (0..<names.count).map { justDOMStr(h, names.ptr![$0]) }
    }
    do {
        let validated = try justNormalizeMutationOptions(initOptions)
        observer.state?.observe(h, observer, target: justDOMN(target), options: validated, filter: initOptions.attributeFilter.map(Set.init))
    } catch {
        _ = justThrow(h, .typeError, error.message)
    }
}

nonisolated func justImpl_MutationObserver_disconnect(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) {
    let observer = justImplOf(object, JustHostMutationObserver.self)
    observer.state?.disconnect(h, observer)
}

nonisolated func justImpl_MutationObserver_takeRecords(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justHostMutationArray(h, justImplOf(object, JustHostMutationObserver.self).takeRecords())
}

nonisolated private func justHostMutationRecord(_ object: UnsafeMutablePointer<JustObject>) -> JustHostMutationRecord {
    justImplOf(object, JustHostMutationRecord.self)
}

nonisolated func justImpl_MutationRecord_get_type(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justHostMutationRecord(object).type.rawValue)
}
nonisolated func justImpl_MutationRecord_get_target(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrap(h, justHostMutationRecord(object).target)
}
nonisolated func justImpl_MutationRecord_get_addedNodes(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    let record = justHostMutationRecord(object)
    return justDOMNewCollection(h, JustDOMCollection(root: record.target, kind: .snapshot, items: record.added), list: true)
}
nonisolated func justImpl_MutationRecord_get_removedNodes(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    let record = justHostMutationRecord(object)
    return justDOMNewCollection(h, JustDOMCollection(root: record.target, kind: .snapshot, items: record.removed), list: true)
}
nonisolated func justImpl_MutationRecord_get_previousSibling(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justHostMutationRecord(object).previous)
}
nonisolated func justImpl_MutationRecord_get_nextSibling(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDOMWrapOrNull(h, justHostMutationRecord(object).next)
}
nonisolated func justImpl_MutationRecord_get_attributeName(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justHostMutationRecord(object).attributeName.map { justNewString(h, $0) } ?? .null
}
nonisolated func justImpl_MutationRecord_get_attributeNamespace(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justHostMutationRecord(object).attributeNamespace.map { justNewString(h, $0) } ?? .null
}
nonisolated func justImpl_MutationRecord_get_oldValue(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justHostMutationRecord(object).oldValue.map { justNewString(h, $0) } ?? .null
}
