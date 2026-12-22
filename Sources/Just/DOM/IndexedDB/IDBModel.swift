// DOM/IndexedDB/IDBModel.swift — BRG-15: the engine's working copy of the databases a runtime opened (IDB 3.0 §2.1
// "database", §2.7 "object store", §2.8 "index"), the record / index operations the requests run, cursor iteration
// (§6.x "iterate a cursor") and the per-runtime state.
//
// Stores and indexes are value types (sorted arrays): a read-write transaction's snapshot for rollback is a plain copy
// of `stores` (copy-on-write: free until written). Store and index ids are stable inside a database, so handles
// survive renames. Index entries are (index key, primary key) pairs sorted on both; `byPrimary` lets a put / delete
// remove a record's old entries without deserializing its old value.

import Foundation

// MARK: - Store / index data

nonisolated struct JustIDBIndexEntry {
    var key: JustIDBKey
    var primary: JustIDBKey
}

nonisolated struct JustIDBIndexData {
    var schema: JustIDBIndexSchema
    var entries: [JustIDBIndexEntry] = []
    var byPrimary: [JustIDBKey: [JustIDBKey]] = [:]

    /// First position with (key, primary) >= (k, p).
    func lowerBound(_ k: JustIDBKey, _ p: JustIDBKey) -> Int {
        var lo = 0, hi = entries.count
        while lo < hi {
            let m = (lo + hi) / 2
            let c = JustIDBKey.compare(entries[m].key, k)
            if c < 0 || (c == 0 && entries[m].primary < p) { lo = m + 1 } else { hi = m }
        }
        return lo
    }
    mutating func insert(_ k: JustIDBKey, _ p: JustIDBKey) {
        let i = lowerBound(k, p)
        entries.insert(JustIDBIndexEntry(key: k, primary: p), at: i)
        byPrimary[p, default: []].append(k)
    }
    mutating func remove(primary p: JustIDBKey) {
        guard let ks = byPrimary.removeValue(forKey: p) else { return }
        for k in ks {
            let i = lowerBound(k, p)
            if i < entries.count, entries[i].key == k, entries[i].primary == p { entries.remove(at: i) }
        }
    }
    /// Would adding key `k` for primary `p` break uniqueness?
    func violates(_ k: JustIDBKey, _ p: JustIDBKey) -> Bool {
        guard schema.unique else { return false }
        var i = lowerBound(k, JustIDBKey.number(-.infinity))
        while i < entries.count && entries[i].key == k {
            if entries[i].primary != p { return true }
            i += 1
        }
        return false
    }
}

nonisolated struct JustIDBStoreData {
    var name: String
    var keyPath: JustIDBKeyPath?
    var autoIncrement: Bool
    var generator: Double = 1
    var records: [JustIDBRecord] = []
    var indexes: [Int: JustIDBIndexData] = [:]
    var nextIndexID = 1

    func find(_ k: JustIDBKey) -> (Int, Bool) {
        var lo = 0, hi = records.count
        while lo < hi { let m = (lo + hi) / 2; if records[m].key < k { lo = m + 1 } else { hi = m } }
        return (lo, lo < records.count && records[lo].key == k)
    }
    func indexID(named n: String) -> Int? { indexes.first { $0.value.schema.name == n }?.key }
    var indexNamesSorted: [String] { indexes.values.map { $0.schema.name }.sorted(by: justIDBNameLess) }

    /// Positions of the records in `r`, ascending.
    func span(_ r: JustIDBRange) -> Range<Int> {
        var lo = 0, hi = records.count
        if let l = r.lower { let (i, f) = find(l); lo = (f && r.lowerOpen) ? i + 1 : i }
        if let u = r.upper { let (i, f) = find(u); hi = f && !r.upperOpen ? i + 1 : i }
        return lo < hi ? lo..<hi : lo..<lo
    }

    /// Stores a record (its index keys precomputed), replacing an existing one with the same key.
    mutating func put(_ key: JustIDBKey, _ value: [UInt8], indexKeys: [Int: [JustIDBKey]]) {
        let (i, f) = find(key)
        if f { records[i].value = value } else { records.insert(JustIDBRecord(key: key, value: value), at: i) }
        for id in indexes.keys {
            indexes[id]!.remove(primary: key)
            for k in indexKeys[id] ?? [] { indexes[id]!.insert(k, key) }
        }
    }
    /// Deletes the records in `r`; returns how many.
    @discardableResult
    mutating func delete(_ r: JustIDBRange) -> Int {
        let s = span(r)
        if s.isEmpty { return 0 }
        for rec in records[s] { for id in indexes.keys { indexes[id]!.remove(primary: rec.key) } }
        records.removeSubrange(s)
        return s.count
    }
    mutating func clear() {
        records = []
        for id in indexes.keys { indexes[id]!.entries = []; indexes[id]!.byPrimary = [:] }
    }
}

/// Code-unit order of names (DOMStringList "sorted list").
nonisolated func justIDBNameLess(_ a: String, _ b: String) -> Bool { Array(a.utf16).lexicographicallyPrecedes(Array(b.utf16)) }

// MARK: - Database model

nonisolated final class JustIDBDatabaseModel {
    let origin: String
    let backend: JustIndexedDBBackend
    var revision: UUID?
    let name: String
    var loaded = false
    var exists = false
    var version: UInt64 = 0
    var stores: [Int: JustIDBStoreData] = [:]
    var nextStoreID = 1
    /// Open connections (not closed), creation order.
    var connections: [JustIDBDatabaseImpl] = []
    /// Unfinished transactions, creation order.
    var transactions: [JustIDBTransactionImpl] = []
    /// Pending open / delete requests (connection queue); `factoryActive` is being processed.
    var factoryQueue: [JustIDBFactoryOp] = []
    var factoryActive: JustIDBFactoryOp?
    var factoryPosted = false

    init(origin: String, name: String, backend: JustIndexedDBBackend) {
        self.origin = origin; self.name = name; self.backend = backend
    }

    func storeID(named n: String) -> Int? { stores.first { $0.value.name == n }?.key }
    var storeNamesSorted: [String] { stores.values.map { $0.name }.sorted(by: justIDBNameLess) }
}

// MARK: - Per-runtime state

nonisolated struct JustIDBDatabaseKey: Hashable {
    let backend: ObjectIdentifier
    let origin: String
    let name: [UInt16]
}

nonisolated final class JustIDBHeapState {
    var host = JustIndexedDBHost.default
    var models: [JustIDBDatabaseKey: JustIDBDatabaseModel] = [:]
    /// Transactions to deactivate at the end of the current microtask checkpoint.
    var deactivate: [JustIDBTransactionImpl] = []
    var deactivateQueued = false
}

nonisolated func justIDBHeapState(_ h: JustHeapPtr) -> JustIDBHeapState {
    let ls = justLoopState(h)
    if let s = ls.pointee.idb { return s }
    let s = JustIDBHeapState()
    ls.pointee.idb = s
    return s
}

/// Storage is available only to a realm with a non-opaque origin.
nonisolated func justIDBOrigin(_ h: JustHeapPtr) -> String? {
    guard let origin = justStorageRealmState(h.pointee.realm).effectiveOrigin, origin != "null", !origin.isEmpty else { return nil }
    return origin
}

nonisolated func justIDBModel(_ h: JustHeapPtr, origin: String, name: String) -> JustIDBDatabaseModel {
    let st = justIDBHeapState(h)
    let k = JustIDBDatabaseKey(backend: ObjectIdentifier(st.host.backend), origin: origin, name: Array(name.utf16))
    if let m = st.models[k] { return m }
    let m = JustIDBDatabaseModel(origin: origin, name: name, backend: st.host.backend)
    st.models[k] = m
    return m
}

/// Loads `m` from the backend on first use. Index entries are rebuilt from the stored values (current realm).
nonisolated func justIDBLoadModel(_ h: JustHeapPtr, _ m: JustIDBDatabaseModel) throws {
    if m.loaded && !m.connections.isEmpty { return }
    let image = try m.backend.load(origin: m.origin, name: m.name)
    if m.loaded && m.revision == image?.revision { return }
    m.loaded = true
    m.stores.removeAll()
    m.exists = false; m.version = 0; m.nextStoreID = 1
    m.revision = image?.revision
    guard let img = image else { return }
    m.exists = img.version > 0
    m.version = img.version
    for s in img.stores {
        var d = JustIDBStoreData(name: s.name, keyPath: s.keyPath, autoIncrement: s.autoIncrement, generator: s.keyGenerator)
        d.records = s.records.sorted { $0.key < $1.key }
        for ix in s.indexes {
            d.indexes[d.nextIndexID] = JustIDBIndexData(schema: ix)
            d.nextIndexID += 1
        }
        m.stores[m.nextStoreID] = d
        m.nextStoreID += 1
    }
    for id in Array(m.stores.keys) where !(m.stores[id]!.indexes.isEmpty) {
        for ixID in Array(m.stores[id]!.indexes.keys) { justIDBPopulateIndex(h, &m.stores[id]!, ixID) }
    }
}

/// The index keys of `value` (serialized) for every index of `s` (current realm).
nonisolated func justIDBComputeIndexKeys(_ h: JustHeapPtr, _ s: JustIDBStoreData, _ value: [UInt8]) -> [Int: [JustIDBKey]] {
    if s.indexes.isEmpty { return [:] }
    let v = justDeserializeFromStorage(h, value)
    if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return [:] }
    defer { justFree(h, v) }
    var out: [Int: [JustIDBKey]] = [:]
    for (id, ix) in s.indexes {
        out[id] = justIDBIndexKeys(h, v, ix.schema.keyPath, multiEntry: ix.schema.multiEntry)
    }
    return out
}

/// (Re)builds index `ixID` of `s` from every record. False when a unique index sees a duplicate.
@discardableResult
nonisolated func justIDBPopulateIndex(_ h: JustHeapPtr, _ s: inout JustIDBStoreData, _ ixID: Int) -> Bool {
    guard var ix = s.indexes[ixID] else { return true }
    ix.entries = []; ix.byPrimary = [:]
    var ok = true
    for r in s.records {
        let v = justDeserializeFromStorage(h, r.value)
        if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; continue }
        let keys = justIDBIndexKeys(h, v, ix.schema.keyPath, multiEntry: ix.schema.multiEntry)
        justFree(h, v)
        for k in keys {
            if ix.violates(k, r.key) { ok = false }
            ix.insert(k, r.key)
        }
    }
    s.indexes[ixID] = ix
    return ok
}

// MARK: - Cursor iteration

nonisolated enum JustIDBDirection: Int { case next = 0, nextunique, prev, prevunique }

/// "Iterate a cursor" over n sorted (key, primary) pairs: the position found, nil = none.
nonisolated func justIDBIterate(n: Int, at: (Int) -> (JustIDBKey, JustIDBKey), range: JustIDBRange, dir: JustIDBDirection,
                                position: (JustIDBKey, JustIDBKey)?, key: JustIDBKey?, primaryKey: JustIDBKey?, count: Int) -> Int? {
    func cmpPair(_ i: Int, _ k: JustIDBKey, _ p: JustIDBKey) -> Int {
        let (a, b) = at(i)
        let c = JustIDBKey.compare(a, k)
        return c != 0 ? c : JustIDBKey.compare(b, p)
    }
    func search(_ pred: (Int) -> Bool) -> Int {        // first i with pred(i) true (pred monotone)
        var lo = 0, hi = n
        while lo < hi { let m = (lo + hi) / 2; if pred(m) { hi = m } else { lo = m + 1 } }
        return lo
    }
    func lbKey(_ k: JustIDBKey) -> Int { search { JustIDBKey.compare(at($0).0, k) >= 0 } }
    func ubKey(_ k: JustIDBKey) -> Int { search { JustIDBKey.compare(at($0).0, k) > 0 } }
    func lbPair(_ k: JustIDBKey, _ p: JustIDBKey) -> Int { search { cmpPair($0, k, p) >= 0 } }
    func ubPair(_ k: JustIDBKey, _ p: JustIDBKey) -> Int { search { cmpPair($0, k, p) > 0 } }

    var pos = position
    var key = key, pkey = primaryKey
    var found: Int? = nil
    for _ in 0..<max(1, count) {
        var idx: Int
        switch dir {
        case .next, .nextunique:
            var lo = 0
            if let l = range.lower { lo = range.lowerOpen ? ubKey(l) : lbKey(l) }
            if let (pk, pp) = pos { lo = max(lo, dir == .next ? ubPair(pk, pp) : ubKey(pk)) }
            if let k = key { lo = max(lo, (pkey != nil && dir == .next) ? lbPair(k, pkey!) : lbKey(k)) }
            idx = lo
            if idx >= n || range.aboveUpper(at(idx).0) { return nil }
        case .prev, .prevunique:
            var hi = n
            if let u = range.upper { hi = range.upperOpen ? lbKey(u) : ubKey(u) }
            if let (pk, pp) = pos { hi = min(hi, dir == .prev ? lbPair(pk, pp) : lbKey(pk)) }
            if let k = key { hi = min(hi, (pkey != nil && dir == .prev) ? ubPair(k, pkey!) : ubKey(k)) }
            idx = hi - 1
            if idx < 0 || range.belowLower(at(idx).0) { return nil }
            if dir == .prevunique {
                var j = lbKey(at(idx).0)
                if let l = range.lower { j = max(j, range.lowerOpen ? ubKey(l) : lbKey(l)) }
                idx = j
            }
        }
        found = idx
        pos = at(idx)
        key = nil; pkey = nil
    }
    return found
}

/// Drop pending connection/transaction cycles after the heap has finalized its wrappers.
nonisolated func justIDBDestroy(_ h: JustHeapPtr, _ state: JustIDBHeapState) {
    for model in state.models.values {
        for connection in model.connections { connection.closed = true; connection.upgradeTxn = nil }
        for txn in model.transactions { txn.requests = []; txn.openOp = nil; txn.openRequest = nil }
        var ops = model.factoryQueue
        if let active = model.factoryActive { ops.append(active) }
        model.factoryActive = nil; model.factoryQueue = []
        for op in ops { justFree(h, op.connValue); op.connValue = .null }
        model.connections = []; model.transactions = []
    }
    state.models = [:]; state.deactivate = []
}
