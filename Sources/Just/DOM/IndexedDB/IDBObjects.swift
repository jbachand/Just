// DOM/IndexedDB/IDBObjects.swift — BRG-15: the payloads of IDBObjectStore / IDBIndex / IDBCursor / IDBKeyRange /
// DOMStringList / IDBVersionChangeEvent, the indexedDB global attribute hook, and the shared checks / helpers the
// generated impl contract (IDBBindings.swift) uses.
//
// Texts: JeffJS's IndexedDB glue where it has one (the app's JSScriptEngine.swift indexedDBBridgeGlue): "Invalid key"
// (DataError), "Key already exists in object store: <key>" (ConstraintError), "Index '<n>' not found",
// "Object store '<n>' not found", "Object store '<n>' not in transaction scope" (NotFoundError), "Database is closed"
// (InvalidStateError), "update / delete not allowed on key cursor" (InvalidStateError). Everything JeffJS never
// checked throws the DOMException with BRG-01's default message for its name.

import Foundation

nonisolated let justIDBTextInvalidKey = "Invalid key"
nonisolated let justIDBTextDatabaseClosed = "Database is closed"
nonisolated func justIDBTextKeyExists(_ k: JustIDBKey) -> String { "Key already exists in object store: " + k.description }
nonisolated func justIDBTextIndexNotFound(_ n: String) -> String { "Index '" + n + "' not found" }
nonisolated func justIDBTextStoreNotFound(_ n: String) -> String { "Object store '" + n + "' not found" }
nonisolated func justIDBTextNotInScope(_ n: String) -> String { "Object store '" + n + "' not in transaction scope" }

// MARK: - Payloads

nonisolated final class JustIDBStoreImpl: JustWrapperImpl {
    let txn: JustIDBTransactionImpl
    var txnValue: JustValue = .null                     // owned
    let id: Int
    var lastName: String
    var indexHandles: [Int: JustValue] = [:]            // owned IDBIndex wrappers
    init(txn: JustIDBTransactionImpl, id: Int, name: String) { self.txn = txn; self.id = id; self.lastName = name }

    var data: JustIDBStoreData? { txn.model.stores[id] }
    var deleted: Bool { txn.model.stores[id] == nil }
    var name: String { data?.name ?? lastName }

    override func release(_ h: JustHeapPtr) {
        let t = txnValue; txnValue = .null; justFree(h, t)
        let ih = indexHandles; indexHandles = [:]
        for v in ih.values { justFree(h, v) }
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, txnValue)
        for v in indexHandles.values { justVisitValue(visit, ctx, v) }
    }
}

nonisolated final class JustIDBIndexImpl: JustWrapperImpl {
    let store: JustIDBStoreImpl
    var storeValue: JustValue = .null                   // owned
    let id: Int
    var lastName: String
    init(store: JustIDBStoreImpl, id: Int, name: String) { self.store = store; self.id = id; self.lastName = name }

    var data: JustIDBIndexData? { store.data?.indexes[id] }
    var deleted: Bool { data == nil }
    var name: String { data?.schema.name ?? lastName }

    override func release(_ h: JustHeapPtr) { let s = storeValue; storeValue = .null; justFree(h, s) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, storeValue) }
}

nonisolated final class JustIDBCursorImpl: JustWrapperImpl {
    let txn: JustIDBTransactionImpl
    let store: JustIDBStoreImpl
    let index: JustIDBIndexImpl?
    var sourceValue: JustValue = .null                  // owned
    var requestValue: JustValue = .null                 // owned
    weak var request: JustIDBRequestImpl?
    let direction: JustIDBDirection
    let range: JustIDBRange
    let keyOnly: Bool
    var position: JustIDBKey?
    var objectStorePosition: JustIDBKey?
    var key: JustValue = .undefined                     // owned
    var primaryKey: JustValue = .undefined              // owned
    var value: JustValue = .undefined                   // owned
    var gotValue = false

    init(txn: JustIDBTransactionImpl, store: JustIDBStoreImpl, index: JustIDBIndexImpl?, direction: JustIDBDirection,
         range: JustIDBRange, keyOnly: Bool) {
        self.txn = txn; self.store = store; self.index = index; self.direction = direction; self.range = range
        self.keyOnly = keyOnly
    }
    var sourceDeleted: Bool { index?.deleted ?? store.deleted }
    /// The effective object store key of the current record.
    var effectivePrimary: JustIDBKey? { index == nil ? position : objectStorePosition }

    override func release(_ h: JustHeapPtr) {
        let a = sourceValue, b = requestValue, c = key, d = primaryKey, e = value
        sourceValue = .null; requestValue = .null; key = .undefined; primaryKey = .undefined; value = .undefined
        justFree(h, a); justFree(h, b); justFree(h, c); justFree(h, d); justFree(h, e)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        justVisitValue(visit, ctx, sourceValue); justVisitValue(visit, ctx, requestValue)
        justVisitValue(visit, ctx, key); justVisitValue(visit, ctx, primaryKey); justVisitValue(visit, ctx, value)
    }
}

nonisolated final class JustIDBKeyRangeImpl: JustWrapperImpl {
    let range: JustIDBRange
    init(_ r: JustIDBRange) { range = r }
}

nonisolated final class JustDOMStringListImpl: JustWrapperImpl {
    let names: [String]
    init(_ n: [String]) { names = n }
}

nonisolated final class JustIDBVersionChangeEventImpl: JustEventImpl {
    var oldVersion: UInt64 = 0
    var newVersion: UInt64? = nil
}

// MARK: - Helpers

nonisolated func justNewDOMStringList(_ h: JustHeapPtr, _ names: [String]) -> JustValue {
    justImplNewWrapper(h, "DOMStringList", JustDOMStringListImpl(names))
}

/// A trusted IDBVersionChangeEvent (owned; .exception / non-object when the interface is missing).
nonisolated func justIDBNewVersionChangeEvent(_ h: JustHeapPtr, _ type: String, old: UInt64, new: UInt64?) -> JustValue {
    let e = JustIDBVersionChangeEventImpl()
    let t = justNewString(h, type)
    justEventInit(h, e, type: t, bubbles: false, cancelable: false, trusted: true)
    justFree(h, t)
    e.oldVersion = old; e.newVersion = new
    let v = justImplNewWrapper(h, "IDBVersionChangeEvent", e)
    if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return .undefined }
    return v
}

/// A new request (owned wrapper + impl) of `t` with `source` (borrowed).
nonisolated func justIDBNewRequest(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, source: JustValue) -> (JustValue, JustIDBRequestImpl)? {
    let r = JustIDBRequestImpl()
    let v = justImplNewWrapper(h, "IDBRequest", r)
    if v.isException { return nil }
    r.source = justDupped(source)
    r.transaction = t.value()
    return (v, r)
}

/// Converts a key argument; nil = threw (DataError "Invalid key", or a getter's exception).
nonisolated func justIDBKeyArg(_ h: JustHeapPtr, _ v: JustValue) -> JustIDBKey? {
    switch justIDBValueToKey(h, v) {
    case .key(let k): return k
    case .invalid: _ = justThrowDOMException(h, "DataError", justIDBTextInvalidKey); return nil
    case .exception: return nil
    }
}

/// IDB "convert a value to a key range"; nil = threw.
nonisolated func justIDBRangeArg(_ h: JustHeapPtr, _ v: JustValue, nullDisallowed: Bool) -> JustIDBRange? {
    if let kr = justImplIfIs(h, v, "IDBKeyRange", JustIDBKeyRangeImpl.self) { return kr.range }
    if v.isUndefinedOrNull {
        if nullDisallowed { _ = justThrowDOMException(h, "DataError", justIDBTextInvalidKey); return nil }
        return .all
    }
    guard let k = justIDBKeyArg(h, v) else { return nil }
    return .only(k)
}

/// The checks every store / index request starts with. Throws and returns false on failure.
nonisolated func justIDBCheckReadable(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, deleted: Bool) -> Bool {
    if deleted { _ = justThrowDOMException(h, "InvalidStateError"); return false }
    if !t.isActive { _ = justThrowDOMException(h, "TransactionInactiveError"); return false }
    return true
}
nonisolated func justIDBCheckWritable(_ h: JustHeapPtr, _ t: JustIDBTransactionImpl, deleted: Bool) -> Bool {
    if !justIDBCheckReadable(h, t, deleted: deleted) { return false }
    if t.mode == .readonly { _ = justThrowDOMException(h, "ReadOnlyError"); return false }
    return true
}

/// The positions of an index's entries whose key is in `r`.
nonisolated func justIDBIndexSpan(_ ix: JustIDBIndexData, _ r: JustIDBRange) -> Range<Int> {
    let e = ix.entries
    func search(_ pred: (Int) -> Bool) -> Int {
        var lo = 0, hi = e.count
        while lo < hi { let m = (lo + hi) / 2; if pred(m) { hi = m } else { lo = m + 1 } }
        return lo
    }
    var lo = 0, hi = e.count
    if let l = r.lower { lo = r.lowerOpen ? search { e[$0].key > l } : search { e[$0].key >= l } }
    if let u = r.upper { hi = r.upperOpen ? search { e[$0].key >= u } : search { e[$0].key > u } }
    return lo < hi ? lo..<hi : lo..<lo
}

/// A stored value as a JS value (owned) or an outcome error.
nonisolated func justIDBValueOutcome(_ h: JustHeapPtr, _ bytes: [UInt8]) -> JustIDBOutcome {
    let v = justDeserializeFromStorage(h, bytes)
    if v.isException {
        if let x = justTakeCatchableException(h) { justFree(h, x) }
        return .error("DataCloneError", nil)
    }
    return .success(v)
}

// MARK: - indexedDB (host global attribute, DOM/Performance.swift `justWebGlobalAttrs`)

/// The `indexedDB` getter's object: an IDBFactory wrapper (no payload: the factory state is per runtime).
nonisolated func justIDBNewFactory(_ h: JustHeapPtr, _ id: Int) -> JustValue {
    justIDLNewWrapper(h, id, payload: nil)
}
