// DOM/IndexedDB/IDBBindings.swift — BRG-15: the generated impl contract (Bindings/Web.generated.swift, from
// Tools/just-idl/Overlay/brg15.idl) for IDBFactory, IDBDatabase, IDBTransaction, IDBRequest / IDBOpenDBRequest,
// IDBObjectStore, IDBIndex, IDBCursor / IDBCursorWithValue, IDBKeyRange, IDBVersionChangeEvent and DOMStringList.
// The algorithms follow IDB 3.0 §4 (API) step by step; the record work runs later in a task
// (DOM/IndexedDB/IDBTransaction.swift), against the model (IDBModel.swift).

import Foundation

typealias JustObjPtr = UnsafeMutablePointer<JustObject>

@inline(__always) nonisolated private func req(_ o: JustObjPtr) -> JustIDBRequestImpl { justImplOf(o, JustIDBRequestImpl.self) }
@inline(__always) nonisolated private func dbc(_ o: JustObjPtr) -> JustIDBDatabaseImpl { justImplOf(o, JustIDBDatabaseImpl.self) }
@inline(__always) nonisolated private func txn(_ o: JustObjPtr) -> JustIDBTransactionImpl { justImplOf(o, JustIDBTransactionImpl.self) }
@inline(__always) nonisolated private func sto(_ o: JustObjPtr) -> JustIDBStoreImpl { justImplOf(o, JustIDBStoreImpl.self) }
@inline(__always) nonisolated private func idx(_ o: JustObjPtr) -> JustIDBIndexImpl { justImplOf(o, JustIDBIndexImpl.self) }
@inline(__always) nonisolated private func cur(_ o: JustObjPtr) -> JustIDBCursorImpl { justImplOf(o, JustIDBCursorImpl.self) }
@inline(__always) nonisolated private func krg(_ o: JustObjPtr) -> JustIDBKeyRangeImpl { justImplOf(o, JustIDBKeyRangeImpl.self) }

nonisolated private let justIDBMaxGenerator = 9007199254740992.0    // 2^53

// MARK: - IDBFactory

nonisolated private func justIDBFactoryRequest(_ h: JustHeapPtr, _ name: JustValue, version: UInt64?, delete: Bool) -> JustValue {
    guard let origin = justIDBOrigin(h) else { return justThrowDOMException(h, "SecurityError") }
    let r = JustIDBRequestImpl()
    r.isOpen = true
    let v = justImplNewWrapper(h, "IDBOpenDBRequest", r)
    if v.isException { return v }
    let m = justIDBModel(h, origin: origin, name: justToSwiftString(h, name) ?? "")
    justIDBFactoryEnqueue(h, m, JustIDBFactoryOp(isDelete: delete, version: version, request: r))
    return v
}

nonisolated func justImpl_IDBFactory_open(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue, _ version: UInt64?) -> JustValue {
    if version == 0 { return justThrow(h, .typeError, "IDBFactory.open() called with a version of 0") }
    return justIDBFactoryRequest(h, name, version: version, delete: false)
}
nonisolated func justImpl_IDBFactory_deleteDatabase(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue) -> JustValue {
    justIDBFactoryRequest(h, name, version: nil, delete: true)
}
nonisolated func justImpl_IDBFactory_databases(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let st = justIDBHeapState(h)
    guard let origin = justIDBOrigin(h) else { return justThrowDOMException(h, "SecurityError") }
    var infos: [String: UInt64] = [:]
    do {
        for name in try st.host.backend.databaseNames(origin: origin) {
            if let image = try st.host.backend.load(origin: origin, name: name), image.version > 0 { infos[name] = image.version }
        }
    } catch { return justThrowDOMException(h, "UnknownError") }
    var vals: [JustValue] = []
    for n in infos.keys.sorted(by: justIDBNameLess) {
        let ob = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
        _ = justDefineValue(h, ob, justStaticAtom(h, "name"), justNewString(h, n), flags: JP.cwe)
        _ = justDefineValue(h, ob, justStaticAtom(h, "version"), justNumber(Double(infos[n]!)), flags: JP.cwe)
        vals.append(.obj(ob))
    }
    return justFetchResolved(h, justFetchNewArray(h, vals))
}
nonisolated func justImpl_IDBFactory_cmp(_ h: JustHeapPtr, _ o: JustObjPtr, _ a: JustValue, _ b: JustValue) -> Int16 {
    guard let ka = justIDBKeyArg(h, a), let kb = justIDBKeyArg(h, b) else { return 0 }
    return Int16(JustIDBKey.compare(ka, kb))
}

// MARK: - IDBRequest / IDBOpenDBRequest

nonisolated func justImpl_IDBRequest_get_result(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let r = req(o)
    if !r.done { return justThrowDOMException(h, "InvalidStateError") }
    return justDupped(r.result)
}
nonisolated func justImpl_IDBRequest_get_error(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let r = req(o)
    if !r.done { return justThrowDOMException(h, "InvalidStateError") }
    return justDupped(r.error)
}
nonisolated func justImpl_IDBRequest_get_source(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(req(o).source) }
nonisolated func justImpl_IDBRequest_get_transaction(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(req(o).transaction) }
nonisolated func justImpl_IDBRequest_get_readyState(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justNewString(h, req(o).done ? "done" : "pending")
}
nonisolated func justImpl_IDBRequest_get_onsuccess(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, req(o), "success") }
nonisolated func justImpl_IDBRequest_set_onsuccess(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, req(o), "success", v) }
nonisolated func justImpl_IDBRequest_get_onerror(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, req(o), "error") }
nonisolated func justImpl_IDBRequest_set_onerror(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, req(o), "error", v) }
nonisolated func justImpl_IDBOpenDBRequest_get_onblocked(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, req(o), "blocked") }
nonisolated func justImpl_IDBOpenDBRequest_set_onblocked(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, req(o), "blocked", v) }
nonisolated func justImpl_IDBOpenDBRequest_get_onupgradeneeded(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, req(o), "upgradeneeded") }
nonisolated func justImpl_IDBOpenDBRequest_set_onupgradeneeded(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, req(o), "upgradeneeded", v) }

// MARK: - IDBVersionChangeEvent

nonisolated func justImpl_IDBVersionChangeEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                           _ d: JustIDLDict_IDBVersionChangeEventInit) -> JustValue {
    let e = JustIDBVersionChangeEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.oldVersion = d.oldVersion; e.newVersion = d.newVersion
    return justImplNewWrapper(h, "IDBVersionChangeEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_IDBVersionChangeEvent_get_oldVersion(_ h: JustHeapPtr, _ o: JustObjPtr) -> UInt64 {
    justImplOf(o, JustIDBVersionChangeEventImpl.self).oldVersion
}
nonisolated func justImpl_IDBVersionChangeEvent_get_newVersion(_ h: JustHeapPtr, _ o: JustObjPtr) -> UInt64? {
    justImplOf(o, JustIDBVersionChangeEventImpl.self).newVersion
}

// MARK: - IDBDatabase

nonisolated func justImpl_IDBDatabase_get_name(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justNewString(h, dbc(o).model.name) }
nonisolated func justImpl_IDBDatabase_get_version(_ h: JustHeapPtr, _ o: JustObjPtr) -> UInt64 { dbc(o).version }
nonisolated func justImpl_IDBDatabase_get_objectStoreNames(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let c = dbc(o)
    return justNewDOMStringList(h, c.closed && c.upgradeTxn == nil && c.model.connections.isEmpty && !c.model.exists ? [] : c.model.storeNamesSorted)
}
nonisolated func justImpl_IDBDatabase_get_onabort(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, dbc(o), "abort") }
nonisolated func justImpl_IDBDatabase_set_onabort(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, dbc(o), "abort", v) }
nonisolated func justImpl_IDBDatabase_get_onclose(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, dbc(o), "close") }
nonisolated func justImpl_IDBDatabase_set_onclose(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, dbc(o), "close", v) }
nonisolated func justImpl_IDBDatabase_get_onerror(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, dbc(o), "error") }
nonisolated func justImpl_IDBDatabase_set_onerror(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, dbc(o), "error", v) }
nonisolated func justImpl_IDBDatabase_get_onversionchange(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, dbc(o), "versionchange") }
nonisolated func justImpl_IDBDatabase_set_onversionchange(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, dbc(o), "versionchange", v) }

nonisolated func justImpl_IDBDatabase_transaction(_ h: JustHeapPtr, _ o: JustObjPtr, _ names: JustIDLUnion, _ mode: Int,
                                                  _ opts: JustIDLDict_IDBTransactionOptions) -> JustValue {
    let c = dbc(o)
    if c.closePending { return justThrowDOMException(h, "InvalidStateError", justIDBTextDatabaseClosed) }
    if let u = c.upgradeTxn, u.state != .finished { return justThrowDOMException(h, "InvalidStateError") }
    let u = JustIDBUnionView(names)
    var list: [String] = u.tag == 1 ? u.list.map { justToSwiftString(h, $0) ?? "" } : [justToSwiftString(h, u.value) ?? ""]
    list = Array(Set(list))
    var ids: [Int] = []
    for n in list {
        guard let id = c.model.storeID(named: n) else { return justThrowDOMException(h, "NotFoundError", justIDBTextStoreNotFound(n)) }
        ids.append(id)
    }
    if ids.isEmpty { return justThrowDOMException(h, "InvalidAccessError") }
    guard let m = JustIDBMode(rawValue: mode), m != .versionchange else {
        return justThrow(h, .typeError, "Type error")
    }
    let t = JustIDBTransactionImpl(model: c.model, conn: c, mode: m, scope: ids)
    t.durability = opts.durability
    let v = justImplNewWrapper(h, "IDBTransaction", t)
    if v.isException { return v }
    t.dbValue = justDupped(.obj(o))
    justIDBRegister(h, t)
    return v
}

nonisolated func justImpl_IDBDatabase_close(_ h: JustHeapPtr, _ o: JustObjPtr) {
    let c = dbc(o)
    if c.closePending { return }
    c.closePending = true
    c.updateRoot(h)
    justIDBConnectionMaybeClosed(h, c)
}

/// The upgrade transaction of a connection, checked: active versionchange. nil = threw.
nonisolated private func justIDBUpgradeTxn(_ h: JustHeapPtr, _ c: JustIDBDatabaseImpl) -> JustIDBTransactionImpl? {
    guard let t = c.upgradeTxn, t.state != .finished else { _ = justThrowDOMException(h, "InvalidStateError"); return nil }
    if !t.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return nil }
    return t
}

/// The transaction's IDBObjectStore for store `id` (same object per transaction), owned.
nonisolated func justIDBStoreHandle(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, _ id: Int) -> JustValue {
    if let v = t.storeHandles[id] { return justDupped(v) }
    let s = JustIDBStoreImpl(txn: t, id: id, name: t.model.stores[id]?.name ?? "")
    let v = justImplNewWrapper(h, "IDBObjectStore", s)
    if v.isException { return v }
    s.txnValue = t.value()
    t.storeHandles[id] = justDupped(v)
    return v
}

nonisolated func justImpl_IDBDatabase_createObjectStore(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue,
                                                       _ opts: JustIDLDict_IDBObjectStoreParameters) -> JustValue {
    let c = dbc(o)
    guard let t = justIDBUpgradeTxn(h, c) else { return .exception }
    let n = justToSwiftString(h, name) ?? ""
    let kp = justIDBKeyPathFromUnion(h, JustIDBUnionView(opts.keyPath))
    if let kp, !justIDBValidKeyPath(kp) { return justThrowDOMException(h, "SyntaxError") }
    if t.model.storeID(named: n) != nil { return justThrowDOMException(h, "ConstraintError") }
    if opts.autoIncrement, let kp {
        if case .string(let s) = kp, s.isEmpty { return justThrowDOMException(h, "InvalidAccessError") }
        if case .array = kp { return justThrowDOMException(h, "InvalidAccessError") }
    }
    let m = t.model
    let id = m.nextStoreID
    m.nextStoreID += 1
    m.stores[id] = JustIDBStoreData(name: n, keyPath: kp, autoIncrement: opts.autoIncrement)
    t.changes.append(.createStore(name: n, keyPath: kp, autoIncrement: opts.autoIncrement))
    return justIDBStoreHandle(h, t, id)
}

nonisolated func justImpl_IDBDatabase_deleteObjectStore(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue) {
    let c = dbc(o)
    guard let t = justIDBUpgradeTxn(h, c) else { return }
    let n = justToSwiftString(h, name) ?? ""
    guard let id = t.model.storeID(named: n) else { _ = justThrowDOMException(h, "NotFoundError", justIDBTextStoreNotFound(n)); return }
    if let hv = t.storeHandles[id], hv.isObj { sto(hv.objPtr).lastName = n }
    t.model.stores[id] = nil
    t.changes.append(.deleteStore(n))
}

// MARK: - IDBTransaction

nonisolated func justImpl_IDBTransaction_get_objectStoreNames(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let t = txn(o)
    if t.mode == .versionchange { return justNewDOMStringList(h, t.model.storeNamesSorted) }
    let names = t.scope.compactMap { id -> String? in
        if let s = t.model.stores[id] { return s.name }
        if let hv = t.storeHandles[id], hv.isObj { return sto(hv.objPtr).lastName }
        return nil
    }
    return justNewDOMStringList(h, names.sorted(by: justIDBNameLess))
}
nonisolated func justImpl_IDBTransaction_get_mode(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justNewString(h, ["readonly", "readwrite", "versionchange"][txn(o).mode.rawValue])
}
nonisolated func justImpl_IDBTransaction_get_durability(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justNewString(h, ["default", "strict", "relaxed"][txn(o).durability])
}
nonisolated func justImpl_IDBTransaction_get_db(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(txn(o).dbValue) }
nonisolated func justImpl_IDBTransaction_get_error(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(txn(o).error) }
nonisolated func justImpl_IDBTransaction_get_onabort(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, txn(o), "abort") }
nonisolated func justImpl_IDBTransaction_set_onabort(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, txn(o), "abort", v) }
nonisolated func justImpl_IDBTransaction_get_oncomplete(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, txn(o), "complete") }
nonisolated func justImpl_IDBTransaction_set_oncomplete(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, txn(o), "complete", v) }
nonisolated func justImpl_IDBTransaction_get_onerror(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justEventHandlerGet(h, txn(o), "error") }
nonisolated func justImpl_IDBTransaction_set_onerror(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) { justEventHandlerSet(h, txn(o), "error", v) }

nonisolated func justImpl_IDBTransaction_objectStore(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue) -> JustValue {
    let t = txn(o)
    if t.state == .finished { return justThrowDOMException(h, "InvalidStateError") }
    let n = justToSwiftString(h, name) ?? ""
    guard let id = t.model.storeID(named: n) else { return justThrowDOMException(h, "NotFoundError", justIDBTextStoreNotFound(n)) }
    if !t.inScope(id) { return justThrowDOMException(h, "NotFoundError", justIDBTextNotInScope(n)) }
    return justIDBStoreHandle(h, t, id)
}
nonisolated func justImpl_IDBTransaction_abort(_ h: JustHeapPtr, _ o: JustObjPtr) {
    let t = txn(o)
    if t.state == .finished || t.state == .committing { _ = justThrowDOMException(h, "InvalidStateError"); return }
    justIDBAbort(h, t, .null)
}
nonisolated func justImpl_IDBTransaction_commit(_ h: JustHeapPtr, _ o: JustObjPtr) {
    let t = txn(o)
    if t.state == .finished || t.state == .committing { _ = justThrowDOMException(h, "InvalidStateError"); return }
    if !t.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return }
    t.state = .committing
    justIDBKick(h, t)
}

// MARK: - IDBObjectStore

nonisolated func justImpl_IDBObjectStore_get_name(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justNewString(h, sto(o).name) }
nonisolated func justImpl_IDBObjectStore_set_name(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) {
    let s = sto(o), t = s.txn
    let n = justToSwiftString(h, v) ?? ""
    if t.mode != .versionchange || s.deleted { _ = justThrowDOMException(h, "InvalidStateError"); return }
    if !t.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return }
    let old = s.name
    if n == old { return }
    if t.model.storeID(named: n) != nil { _ = justThrowDOMException(h, "ConstraintError"); return }
    t.model.stores[s.id]!.name = n
    s.lastName = n
    t.changes.append(.renameStore(from: old, to: n))
}
nonisolated func justImpl_IDBObjectStore_get_keyPath(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justIDBKeyPathToValue(h, sto(o).data?.keyPath)
}
nonisolated func justImpl_IDBObjectStore_get_indexNames(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justNewDOMStringList(h, sto(o).data?.indexNamesSorted ?? [])
}
nonisolated func justImpl_IDBObjectStore_get_transaction(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(sto(o).txnValue) }
nonisolated func justImpl_IDBObjectStore_get_autoIncrement(_ h: JustHeapPtr, _ o: JustObjPtr) -> Bool { sto(o).data?.autoIncrement ?? false }

/// IDBObjectStore put / add and IDBCursor.update: "add or put" (IDB 3.0 §4.5). `source` borrowed.
nonisolated private func justIDBAddOrPut(_ h: JustHeapPtr, _ s: JustIDBStoreImpl, source: JustValue, _ value: JustValue,
                                         _ keyArg: JustValue, noOverwrite: Bool, cursorKey: JustIDBKey? = nil) -> JustValue {
    let t = s.txn
    if cursorKey == nil { guard justIDBCheckWritable(h, t, deleted: s.deleted) else { return .exception } }
    guard let store = s.data else { return justThrowDOMException(h, "InvalidStateError") }
    if store.keyPath != nil && !keyArg.isUndefined { return justThrowDOMException(h, "DataError") }
    if store.keyPath == nil && !store.autoIncrement && keyArg.isUndefined && cursorKey == nil {
        return justThrowDOMException(h, "DataError")
    }
    var key: JustIDBKey? = cursorKey
    if !keyArg.isUndefined { guard let k = justIDBKeyArg(h, keyArg) else { return .exception }; key = k }
    t.state = .inactive
    let bytes = justSerializeForStorage(h, value)
    if t.state == .inactive { t.state = .active }
    guard let bytes else { return .exception }
    var inject: String? = nil
    if let kp = store.keyPath {
        let clone = justDeserializeFromStorage(h, bytes)
        if clone.isException { return clone }
        defer { justFree(h, clone) }
        switch justIDBExtractKey(h, clone, kp) {
        case .key(let k):
            if let ck = cursorKey, ck != k { return justThrowDOMException(h, "DataError") }
            key = k
        case .invalid: return justThrowDOMException(h, "DataError", justIDBTextInvalidKey)
        case .exception: return .exception
        case .noValue:
            if cursorKey != nil || !store.autoIncrement { return justThrowDOMException(h, "DataError") }
            guard case .string(let path) = kp, justIDBCanInject(h, clone, path) else { return justThrowDOMException(h, "DataError") }
            inject = path
        }
    }
    guard let (rv, r) = justIDBNewRequest(h, t, source: source) else { return .exception }
    let m = t.model, id = s.id
    let fixedKey = key
    justIDBQueue(h, t, r) { h in
        guard m.stores[id] != nil else { return .error("InvalidStateError", nil) }
        var k: JustIDBKey
        var b = bytes
        if let fk = fixedKey {
            k = fk
        } else {
            let g = m.stores[id]!.generator
            if g > justIDBMaxGenerator { return .error("ConstraintError", nil) }
            k = .number(g)
            if let path = inject {
                let v = justDeserializeFromStorage(h, b)
                if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return .error("DataCloneError", nil) }
                justIDBInjectKey(h, v, k, path)
                b = justSerializeForStorage(h, v) ?? b
                if justHasException(h), let x = justTakeCatchableException(h) { justFree(h, x) }
                justFree(h, v)
            }
        }
        if noOverwrite && m.stores[id]!.find(k).1 { return .error("ConstraintError", justIDBTextKeyExists(k)) }
        let ik = justIDBComputeIndexKeys(h, m.stores[id]!, b)
        for (ixID, keys) in ik { for x in keys where m.stores[id]!.indexes[ixID]!.violates(x, k) { return .error("ConstraintError", nil) } }
        // A request whose error event was canceled must leave the next key available.
        if m.stores[id]!.autoIncrement, case .number(let n) = k, n >= m.stores[id]!.generator {
            let next = n >= justIDBMaxGenerator ? justIDBMaxGenerator.nextUp : n.rounded(.down) + 1
            m.stores[id]!.generator = next
            t.changes.append(.keyGenerator(store: m.stores[id]!.name, next))
        }
        m.stores[id]!.put(k, b, indexKeys: ik)
        t.changes.append(.put(store: m.stores[id]!.name, key: k, value: b))
        return .success(justIDBKeyToValue(h, k))
    }
    return rv
}

nonisolated func justImpl_IDBObjectStore_put(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue, _ key: JustValue) -> JustValue {
    justIDBAddOrPut(h, sto(o), source: .obj(o), value, key, noOverwrite: false)
}
nonisolated func justImpl_IDBObjectStore_add(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue, _ key: JustValue) -> JustValue {
    justIDBAddOrPut(h, sto(o), source: .obj(o), value, key, noOverwrite: true)
}

/// Deletes the records of `range` from store `s` (a request with `source`).
nonisolated private func justIDBStoreDelete(_ h: JustHeapPtr, _ s: JustIDBStoreImpl, source: JustValue, _ range: JustIDBRange) -> JustValue {
    let t = s.txn, m = t.model, id = s.id
    guard let (rv, r) = justIDBNewRequest(h, t, source: source) else { return .exception }
    justIDBQueue(h, t, r) { h in
        guard m.stores[id] != nil else { return .error("InvalidStateError", nil) }
        m.stores[id]!.delete(range)
        t.changes.append(.delete(store: m.stores[id]!.name, lower: range.lower, upper: range.upper,
                                 lowerOpen: range.lowerOpen, upperOpen: range.upperOpen))
        return .success(.undefined)
    }
    return rv
}

nonisolated func justImpl_IDBObjectStore_delete(_ h: JustHeapPtr, _ o: JustObjPtr, _ query: JustValue) -> JustValue {
    let s = sto(o)
    guard justIDBCheckWritable(h, s.txn, deleted: s.deleted) else { return .exception }
    guard let range = justIDBRangeArg(h, query, nullDisallowed: true) else { return .exception }
    return justIDBStoreDelete(h, s, source: .obj(o), range)
}
nonisolated func justImpl_IDBObjectStore_clear(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let s = sto(o), t = s.txn, m = t.model, id = s.id
    guard justIDBCheckWritable(h, t, deleted: s.deleted) else { return .exception }
    guard let (rv, r) = justIDBNewRequest(h, t, source: .obj(o)) else { return .exception }
    justIDBQueue(h, t, r) { h in
        guard m.stores[id] != nil else { return .error("InvalidStateError", nil) }
        m.stores[id]!.clear()
        t.changes.append(.clear(store: m.stores[id]!.name))
        return .success(.undefined)
    }
    return rv
}

/// What a read request returns.
nonisolated private enum JustIDBRead { case value, key, values, keys, count }

/// A read request on a store (`ix` nil) or an index.
nonisolated private func justIDBRead(_ h: JustHeapPtr, _ s: JustIDBStoreImpl, _ ix: JustIDBIndexImpl?, source: JustValue,
                                     _ query: JustValue, nullDisallowed: Bool, _ what: JustIDBRead, count: UInt32?) -> JustValue {
    let t = s.txn
    guard justIDBCheckReadable(h, t, deleted: ix?.deleted ?? s.deleted) else { return .exception }
    guard let range = justIDBRangeArg(h, query, nullDisallowed: nullDisallowed) else { return .exception }
    guard let (rv, r) = justIDBNewRequest(h, t, source: source) else { return .exception }
    let m = t.model, id = s.id, ixID = ix?.id
    let limit = (count ?? 0) == 0 ? Int.max : Int(count!)
    justIDBQueue(h, t, r) { h in
        guard let st = m.stores[id] else { return .error("InvalidStateError", nil) }
        // (key, primary) pairs in range, in order
        var pairs: [(JustIDBKey, JustIDBKey)] = []
        if let ixID {
            guard let ixd = st.indexes[ixID] else { return .error("InvalidStateError", nil) }
            let sp = justIDBIndexSpan(ixd, range)
            if what == .count { return .success(justNumber(Double(sp.count))) }
            for i in sp { pairs.append((ixd.entries[i].key, ixd.entries[i].primary)); if pairs.count >= limit || what == .value || what == .key { break } }
        } else {
            let sp = st.span(range)
            if what == .count { return .success(justNumber(Double(sp.count))) }
            for i in sp { pairs.append((st.records[i].key, st.records[i].key)); if pairs.count >= limit || what == .value || what == .key { break } }
        }
        func valueOf(_ pk: JustIDBKey) -> JustIDBOutcome {
            let (i, f) = st.find(pk)
            return f ? justIDBValueOutcome(h, st.records[i].value) : .success(.undefined)
        }
        switch what {
        case .value: return pairs.first.map { valueOf($0.1) } ?? .success(.undefined)
        case .key: return .success(pairs.first.map { justIDBKeyToValue(h, $0.1) } ?? .undefined)
        case .keys: return .success(justFetchNewArray(h, pairs.map { justIDBKeyToValue(h, $0.1) }))
        case .values:
            var vals: [JustValue] = []
            for p in pairs {
                switch valueOf(p.1) {
                case .success(let v): vals.append(v)
                default: for v in vals { justFree(h, v) }; return .error("DataCloneError", nil)
                }
            }
            return .success(justFetchNewArray(h, vals))
        case .count: return .success(.int(0))
        }
    }
    return rv
}

nonisolated func justImpl_IDBObjectStore_get(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue) -> JustValue {
    justIDBRead(h, sto(o), nil, source: .obj(o), q, nullDisallowed: true, .value, count: nil)
}
nonisolated func justImpl_IDBObjectStore_getKey(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue) -> JustValue {
    justIDBRead(h, sto(o), nil, source: .obj(o), q, nullDisallowed: true, .key, count: nil)
}
nonisolated func justImpl_IDBObjectStore_getAll(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ n: UInt32?) -> JustValue {
    justIDBRead(h, sto(o), nil, source: .obj(o), q, nullDisallowed: false, .values, count: n)
}
nonisolated func justImpl_IDBObjectStore_getAllKeys(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ n: UInt32?) -> JustValue {
    justIDBRead(h, sto(o), nil, source: .obj(o), q, nullDisallowed: false, .keys, count: n)
}
nonisolated func justImpl_IDBObjectStore_count(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue) -> JustValue {
    justIDBRead(h, sto(o), nil, source: .obj(o), q, nullDisallowed: false, .count, count: nil)
}

/// The record ("iterate a cursor") operation of cursor `c` (its request is `c.request`).
nonisolated private func justIDBCursorOp(_ c: JustIDBCursorImpl, key: JustIDBKey?, primaryKey: JustIDBKey?, count: Int) -> (JustHeapPtr) -> JustIDBOutcome {
    { h in
        let m = c.txn.model
        guard let st = m.stores[c.store.id] else { return .error("InvalidStateError", nil) }
        var foundKey: JustIDBKey, foundPrimary: JustIDBKey
        if let ix = c.index {
            guard let ixd = st.indexes[ix.id] else { return .error("InvalidStateError", nil) }
            let e = ixd.entries
            let pos = c.position.map { ($0, c.objectStorePosition ?? $0) }
            guard let i = justIDBIterate(n: e.count, at: { (e[$0].key, e[$0].primary) }, range: c.range, dir: c.direction,
                                         position: pos, key: key, primaryKey: primaryKey, count: count) else {
                c.gotValue = false
                return .success(.null)
            }
            foundKey = e[i].key; foundPrimary = e[i].primary
        } else {
            let rs = st.records
            guard let i = justIDBIterate(n: rs.count, at: { (rs[$0].key, rs[$0].key) }, range: c.range, dir: c.direction,
                                         position: c.position.map { ($0, $0) }, key: key, primaryKey: nil, count: count) else {
                c.gotValue = false
                return .success(.null)
            }
            foundKey = rs[i].key; foundPrimary = rs[i].key
        }
        c.position = foundKey
        c.objectStorePosition = c.index == nil ? nil : foundPrimary
        justEventSlotSet(h, &c.key, justIDBKeyToValue(h, foundKey))
        justEventSlotSet(h, &c.primaryKey, justIDBKeyToValue(h, foundPrimary))
        if !c.keyOnly {
            let (i, f) = st.find(foundPrimary)
            if f {
                switch justIDBValueOutcome(h, st.records[i].value) {
                case .success(let v): justEventSlotSet(h, &c.value, v)
                default: return .error("DataCloneError", nil)
                }
            } else { justEventSlotSet(h, &c.value, .undefined) }
        }
        c.gotValue = true
        return .success(c.value())
    }
}

/// openCursor / openKeyCursor on a store or an index.
nonisolated private func justIDBOpenCursor(_ h: JustHeapPtr, _ s: JustIDBStoreImpl, _ ix: JustIDBIndexImpl?, source: JustValue,
                                           _ query: JustValue, _ dir: Int, keyOnly: Bool) -> JustValue {
    let t = s.txn
    guard justIDBCheckReadable(h, t, deleted: ix?.deleted ?? s.deleted) else { return .exception }
    guard let range = justIDBRangeArg(h, query, nullDisallowed: false) else { return .exception }
    let c = JustIDBCursorImpl(txn: t, store: s, index: ix, direction: JustIDBDirection(rawValue: dir) ?? .next,
                              range: range, keyOnly: keyOnly)
    let cv = justImplNewWrapper(h, keyOnly ? "IDBCursor" : "IDBCursorWithValue", c)
    if cv.isException { return cv }
    defer { justFree(h, cv) }
    c.sourceValue = justDupped(source)
    guard let (rv, r) = justIDBNewRequest(h, t, source: source) else { return .exception }
    // The pending request owns the cursor wrapper until its first result is delivered.
    r.setResult(h, justDupped(cv))
    c.request = r
    c.requestValue = justDupped(rv)
    justIDBQueue(h, t, r, justIDBCursorOp(c, key: nil, primaryKey: nil, count: 1))
    return rv
}

nonisolated func justImpl_IDBObjectStore_openCursor(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ d: Int) -> JustValue {
    justIDBOpenCursor(h, sto(o), nil, source: .obj(o), q, d, keyOnly: false)
}
nonisolated func justImpl_IDBObjectStore_openKeyCursor(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ d: Int) -> JustValue {
    justIDBOpenCursor(h, sto(o), nil, source: .obj(o), q, d, keyOnly: true)
}

/// The store's IDBIndex for index `id` (same object per store handle), owned.
nonisolated private func justIDBIndexHandle(_ h: JustHeapPtr, _ s: JustIDBStoreImpl, _ storeValue: JustValue, _ id: Int, _ name: String) -> JustValue {
    if let v = s.indexHandles[id] { return justDupped(v) }
    let ix = JustIDBIndexImpl(store: s, id: id, name: name)
    let v = justImplNewWrapper(h, "IDBIndex", ix)
    if v.isException { return v }
    ix.storeValue = justDupped(storeValue)
    s.indexHandles[id] = justDupped(v)
    return v
}

nonisolated func justImpl_IDBObjectStore_index(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue) -> JustValue {
    let s = sto(o)
    if s.deleted || s.txn.state == .finished { return justThrowDOMException(h, "InvalidStateError") }
    let n = justToSwiftString(h, name) ?? ""
    guard let id = s.data?.indexID(named: n) else { return justThrowDOMException(h, "NotFoundError", justIDBTextIndexNotFound(n)) }
    return justIDBIndexHandle(h, s, .obj(o), id, n)
}

nonisolated func justImpl_IDBObjectStore_createIndex(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue, _ keyPath: JustIDLUnion,
                                                    _ opts: JustIDLDict_IDBIndexParameters) -> JustValue {
    let s = sto(o), t = s.txn
    if t.mode != .versionchange || s.deleted { return justThrowDOMException(h, "InvalidStateError") }
    if !t.isActive { return justThrowDOMException(h, "TransactionInactiveError") }
    let n = justToSwiftString(h, name) ?? ""
    if s.data?.indexID(named: n) != nil { return justThrowDOMException(h, "ConstraintError") }
    guard let kp = justIDBKeyPathFromUnion(h, JustIDBUnionView(keyPath)), justIDBValidKeyPath(kp) else {
        return justThrowDOMException(h, "SyntaxError")
    }
    if case .array = kp, opts.multiEntry { return justThrowDOMException(h, "InvalidAccessError") }
    let m = t.model, sid = s.id
    let schema = JustIDBIndexSchema(name: n, keyPath: kp, unique: opts.unique, multiEntry: opts.multiEntry)
    let ixID = m.stores[sid]!.nextIndexID
    m.stores[sid]!.nextIndexID += 1
    m.stores[sid]!.indexes[ixID] = JustIDBIndexData(schema: schema)
    t.changes.append(.createIndex(store: m.stores[sid]!.name, schema))
    justIDBQueue(h, t, nil) { h in
        guard m.stores[sid]?.indexes[ixID] != nil else { return .done }
        return justIDBPopulateIndex(h, &m.stores[sid]!, ixID) ? .done : .abortTxn("ConstraintError", nil)
    }
    return justIDBIndexHandle(h, s, .obj(o), ixID, n)
}

nonisolated func justImpl_IDBObjectStore_deleteIndex(_ h: JustHeapPtr, _ o: JustObjPtr, _ name: JustValue) {
    let s = sto(o), t = s.txn
    if t.mode != .versionchange || s.deleted { _ = justThrowDOMException(h, "InvalidStateError"); return }
    if !t.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return }
    let n = justToSwiftString(h, name) ?? ""
    guard let id = s.data?.indexID(named: n) else { _ = justThrowDOMException(h, "NotFoundError", justIDBTextIndexNotFound(n)); return }
    if let hv = s.indexHandles[id], hv.isObj { idx(hv.objPtr).lastName = n }
    t.model.stores[s.id]!.indexes[id] = nil
    t.changes.append(.deleteIndex(store: s.name, name: n))
}

// MARK: - IDBIndex

nonisolated func justImpl_IDBIndex_get_name(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justNewString(h, idx(o).name) }
nonisolated func justImpl_IDBIndex_set_name(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) {
    let ix = idx(o), s = ix.store, t = s.txn
    let n = justToSwiftString(h, v) ?? ""
    if t.mode != .versionchange || ix.deleted { _ = justThrowDOMException(h, "InvalidStateError"); return }
    if !t.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return }
    let old = ix.name
    if n == old { return }
    if s.data?.indexID(named: n) != nil { _ = justThrowDOMException(h, "ConstraintError"); return }
    t.model.stores[s.id]!.indexes[ix.id]!.schema.name = n
    ix.lastName = n
    t.changes.append(.renameIndex(store: s.name, from: old, to: n))
}
nonisolated func justImpl_IDBIndex_get_objectStore(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(idx(o).storeValue) }
nonisolated func justImpl_IDBIndex_get_keyPath(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justIDBKeyPathToValue(h, idx(o).data?.schema.keyPath)
}
nonisolated func justImpl_IDBIndex_get_multiEntry(_ h: JustHeapPtr, _ o: JustObjPtr) -> Bool { idx(o).data?.schema.multiEntry ?? false }
nonisolated func justImpl_IDBIndex_get_unique(_ h: JustHeapPtr, _ o: JustObjPtr) -> Bool { idx(o).data?.schema.unique ?? false }
nonisolated func justImpl_IDBIndex_get(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue) -> JustValue {
    let ix = idx(o); return justIDBRead(h, ix.store, ix, source: .obj(o), q, nullDisallowed: true, .value, count: nil)
}
nonisolated func justImpl_IDBIndex_getKey(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue) -> JustValue {
    let ix = idx(o); return justIDBRead(h, ix.store, ix, source: .obj(o), q, nullDisallowed: true, .key, count: nil)
}
nonisolated func justImpl_IDBIndex_getAll(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ n: UInt32?) -> JustValue {
    let ix = idx(o); return justIDBRead(h, ix.store, ix, source: .obj(o), q, nullDisallowed: false, .values, count: n)
}
nonisolated func justImpl_IDBIndex_getAllKeys(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ n: UInt32?) -> JustValue {
    let ix = idx(o); return justIDBRead(h, ix.store, ix, source: .obj(o), q, nullDisallowed: false, .keys, count: n)
}
nonisolated func justImpl_IDBIndex_count(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue) -> JustValue {
    let ix = idx(o); return justIDBRead(h, ix.store, ix, source: .obj(o), q, nullDisallowed: false, .count, count: nil)
}
nonisolated func justImpl_IDBIndex_openCursor(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ d: Int) -> JustValue {
    let ix = idx(o); return justIDBOpenCursor(h, ix.store, ix, source: .obj(o), q, d, keyOnly: false)
}
nonisolated func justImpl_IDBIndex_openKeyCursor(_ h: JustHeapPtr, _ o: JustObjPtr, _ q: JustValue, _ d: Int) -> JustValue {
    let ix = idx(o); return justIDBOpenCursor(h, ix.store, ix, source: .obj(o), q, d, keyOnly: true)
}

// MARK: - IDBKeyRange

nonisolated private func justIDBNewKeyRange(_ h: JustHeapPtr, _ r: JustIDBRange) -> JustValue {
    justImplNewWrapper(h, "IDBKeyRange", JustIDBKeyRangeImpl(r))
}
nonisolated func justImpl_IDBKeyRange_get_lower(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justIDBOptKeyToValue(h, krg(o).range.lower) }
nonisolated func justImpl_IDBKeyRange_get_upper(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justIDBOptKeyToValue(h, krg(o).range.upper) }
nonisolated func justImpl_IDBKeyRange_get_lowerOpen(_ h: JustHeapPtr, _ o: JustObjPtr) -> Bool { krg(o).range.lowerOpen }
nonisolated func justImpl_IDBKeyRange_get_upperOpen(_ h: JustHeapPtr, _ o: JustObjPtr) -> Bool { krg(o).range.upperOpen }
nonisolated func justImpl_IDBKeyRange_static_only(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    guard let k = justIDBKeyArg(h, v) else { return .exception }
    return justIDBNewKeyRange(h, .only(k))
}
nonisolated func justImpl_IDBKeyRange_static_lowerBound(_ h: JustHeapPtr, _ v: JustValue, _ open: Bool) -> JustValue {
    guard let k = justIDBKeyArg(h, v) else { return .exception }
    return justIDBNewKeyRange(h, JustIDBRange(lower: k, upper: nil, lowerOpen: open, upperOpen: true))
}
nonisolated func justImpl_IDBKeyRange_static_upperBound(_ h: JustHeapPtr, _ v: JustValue, _ open: Bool) -> JustValue {
    guard let k = justIDBKeyArg(h, v) else { return .exception }
    return justIDBNewKeyRange(h, JustIDBRange(lower: nil, upper: k, lowerOpen: true, upperOpen: open))
}
nonisolated func justImpl_IDBKeyRange_static_bound(_ h: JustHeapPtr, _ l: JustValue, _ u: JustValue, _ lo: Bool, _ uo: Bool) -> JustValue {
    guard let kl = justIDBKeyArg(h, l), let ku = justIDBKeyArg(h, u) else { return .exception }
    let c = JustIDBKey.compare(kl, ku)
    if c > 0 || (c == 0 && (lo || uo)) { return justThrowDOMException(h, "DataError") }
    return justIDBNewKeyRange(h, JustIDBRange(lower: kl, upper: ku, lowerOpen: lo, upperOpen: uo))
}
nonisolated func justImpl_IDBKeyRange_includes(_ h: JustHeapPtr, _ o: JustObjPtr, _ v: JustValue) -> Bool {
    guard let k = justIDBKeyArg(h, v) else { return false }
    return krg(o).range.contains(k)
}

// MARK: - IDBCursor / IDBCursorWithValue

nonisolated func justImpl_IDBCursor_get_source(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(cur(o).sourceValue) }
nonisolated func justImpl_IDBCursor_get_direction(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    justNewString(h, ["next", "nextunique", "prev", "prevunique"][cur(o).direction.rawValue])
}
nonisolated func justImpl_IDBCursor_get_key(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(cur(o).key) }
nonisolated func justImpl_IDBCursor_get_primaryKey(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(cur(o).primaryKey) }
nonisolated func justImpl_IDBCursor_get_request(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(cur(o).requestValue) }
nonisolated func justImpl_IDBCursorWithValue_get_value(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue { justDupped(cur(o).value) }

/// Common checks of advance / continue / continuePrimaryKey; nil = threw.
nonisolated private func justIDBCursorIterable(_ h: JustHeapPtr, _ c: JustIDBCursorImpl) -> JustIDBRequestImpl? {
    if !c.txn.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return nil }
    if c.sourceDeleted || !c.gotValue { _ = justThrowDOMException(h, "InvalidStateError"); return nil }
    guard let r = c.request else { _ = justThrowDOMException(h, "InvalidStateError"); return nil }
    return r
}
nonisolated private func justIDBCursorRequeue(_ h: JustHeapPtr, _ c: JustIDBCursorImpl, _ r: JustIDBRequestImpl,
                                              key: JustIDBKey?, primaryKey: JustIDBKey?, count: Int) {
    c.gotValue = false
    r.done = false
    justIDBQueue(h, c.txn, r, justIDBCursorOp(c, key: key, primaryKey: primaryKey, count: count))
}

nonisolated func justImpl_IDBCursor_advance(_ h: JustHeapPtr, _ o: JustObjPtr, _ count: UInt32) {
    let c = cur(o)
    if count == 0 { _ = justThrow(h, .typeError, "Type error"); return }
    guard let r = justIDBCursorIterable(h, c) else { return }
    justIDBCursorRequeue(h, c, r, key: nil, primaryKey: nil, count: Int(count))
}
nonisolated func justImpl_IDBCursor_continue(_ h: JustHeapPtr, _ o: JustObjPtr, _ keyArg: JustValue) {
    let c = cur(o)
    guard let r = justIDBCursorIterable(h, c) else { return }
    var key: JustIDBKey? = nil
    if !keyArg.isUndefined {
        guard let k = justIDBKeyArg(h, keyArg) else { return }
        if let p = c.position {
            let cmp = JustIDBKey.compare(k, p)
            let fwd = c.direction == .next || c.direction == .nextunique
            if (fwd && cmp <= 0) || (!fwd && cmp >= 0) { _ = justThrowDOMException(h, "DataError"); return }
        }
        key = k
    }
    justIDBCursorRequeue(h, c, r, key: key, primaryKey: nil, count: 1)
}
nonisolated func justImpl_IDBCursor_continuePrimaryKey(_ h: JustHeapPtr, _ o: JustObjPtr, _ keyArg: JustValue, _ pkArg: JustValue) {
    let c = cur(o)
    if !c.txn.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return }
    if c.sourceDeleted { _ = justThrowDOMException(h, "InvalidStateError"); return }
    if c.index == nil || c.direction == .nextunique || c.direction == .prevunique {
        _ = justThrowDOMException(h, "InvalidAccessError"); return
    }
    guard let r = justIDBCursorIterable(h, c) else { return }
    guard let k = justIDBKeyArg(h, keyArg), let pk = justIDBKeyArg(h, pkArg) else { return }
    if let p = c.position, let op = c.objectStorePosition {
        let ck = JustIDBKey.compare(k, p), cp = JustIDBKey.compare(pk, op)
        if c.direction == .next && (ck < 0 || (ck == 0 && cp <= 0)) { _ = justThrowDOMException(h, "DataError"); return }
        if c.direction == .prev && (ck > 0 || (ck == 0 && cp >= 0)) { _ = justThrowDOMException(h, "DataError"); return }
    }
    justIDBCursorRequeue(h, c, r, key: k, primaryKey: pk, count: 1)
}

/// update / delete checks; nil = threw.
nonisolated private func justIDBCursorWritable(_ h: JustHeapPtr, _ c: JustIDBCursorImpl, update: Bool) -> JustIDBKey? {
    if !c.txn.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return nil }
    if c.txn.mode == .readonly { _ = justThrowDOMException(h, "ReadOnlyError"); return nil }
    if c.sourceDeleted || !c.gotValue { _ = justThrowDOMException(h, "InvalidStateError"); return nil }
    if c.keyOnly {
        _ = justThrowDOMException(h, "InvalidStateError", update ? "update not allowed on key cursor" : "delete not allowed on key cursor")
        return nil
    }
    guard let pk = c.effectivePrimary else { _ = justThrowDOMException(h, "InvalidStateError"); return nil }
    return pk
}
nonisolated func justImpl_IDBCursor_update(_ h: JustHeapPtr, _ o: JustObjPtr, _ value: JustValue) -> JustValue {
    let c = cur(o)
    guard let pk = justIDBCursorWritable(h, c, update: true) else { return .exception }
    return justIDBAddOrPut(h, c.store, source: .obj(o), value, .undefined, noOverwrite: false, cursorKey: pk)
}
nonisolated func justImpl_IDBCursor_delete(_ h: JustHeapPtr, _ o: JustObjPtr) -> JustValue {
    let c = cur(o)
    guard let pk = justIDBCursorWritable(h, c, update: false) else { return .exception }
    return justIDBStoreDelete(h, c.store, source: .obj(o), .only(pk))
}

// MARK: - DOMStringList

@inline(__always) nonisolated private func dsl(_ o: JustObjPtr) -> JustDOMStringListImpl { justImplOf(o, JustDOMStringListImpl.self) }
nonisolated func justImpl_DOMStringList_get_length(_ h: JustHeapPtr, _ o: JustObjPtr) -> UInt32 { UInt32(dsl(o).names.count) }
nonisolated func justImpl_DOMStringList_indexedLength(_ h: JustHeapPtr, _ o: JustObjPtr) -> UInt32 { UInt32(dsl(o).names.count) }
nonisolated func justImpl_DOMStringList_indexedGet(_ h: JustHeapPtr, _ o: JustObjPtr, _ i: UInt32) -> JustValue {
    let a = dsl(o).names
    return Int(i) < a.count ? justNewString(h, a[Int(i)]) : .uninitialized
}
nonisolated func justImpl_DOMStringList_item(_ h: JustHeapPtr, _ o: JustObjPtr, _ i: UInt32) -> JustValue {
    let a = dsl(o).names
    return Int(i) < a.count ? justNewString(h, a[Int(i)]) : .null
}
nonisolated func justImpl_DOMStringList_contains(_ h: JustHeapPtr, _ o: JustObjPtr, _ s: JustValue) -> Bool {
    dsl(o).names.contains(justToSwiftString(h, s) ?? "")
}
