// DOM/IndexedDB/IDBBackend.swift — BRG-15: the IndexedDB storage backend as a public host protocol, the in-memory
// default (`JustMemoryIndexedDB`), the host object (`JustIndexedDBHost`), and value storage.
//
// Model: the engine keeps a working copy of every database it opened (per runtime, DOM/IndexedDB/IDBModel.swift);
// the backend is the durable side. On first open the engine `load`s the database image; every committed transaction
// is sent as one `commit` (its change log, in order); `deleteDatabase` calls `delete`. Calls come on the runtime thread. Concurrent runtimes use revision-checked commits.
// Reopening the last connection reloads the current durable image.
//
// Values are byte-encoded structured clones for storage.

import Foundation

// MARK: - Public types

/// An index's schema.
nonisolated public struct JustIDBIndexSchema: Sendable, Codable, Equatable {
    public var name: String
    public var keyPath: JustIDBKeyPath
    public var unique: Bool
    public var multiEntry: Bool
    public init(name: String, keyPath: JustIDBKeyPath, unique: Bool, multiEntry: Bool) {
        self.name = name; self.keyPath = keyPath; self.unique = unique; self.multiEntry = multiEntry
    }
}

/// One stored record: key + serialized value.
nonisolated public struct JustIDBRecord: Sendable, Codable {
    public var key: JustIDBKey
    public var value: [UInt8]
    public init(key: JustIDBKey, value: [UInt8]) { self.key = key; self.value = value }
}

/// An object store as the backend keeps it (records sorted by key).
nonisolated public struct JustIDBStoreImage: Sendable, Codable {
    public var name: String
    public var keyPath: JustIDBKeyPath?
    public var autoIncrement: Bool
    /// The key generator's current number (next generated key).
    public var keyGenerator: Double
    public var indexes: [JustIDBIndexSchema]
    public var records: [JustIDBRecord]
    public init(name: String, keyPath: JustIDBKeyPath?, autoIncrement: Bool, keyGenerator: Double = 1,
                indexes: [JustIDBIndexSchema] = [], records: [JustIDBRecord] = []) {
        self.name = name; self.keyPath = keyPath; self.autoIncrement = autoIncrement; self.keyGenerator = keyGenerator
        self.indexes = indexes; self.records = records
    }
}

/// A whole database as the backend keeps it.
nonisolated public struct JustIDBDatabaseImage: Sendable, Codable {
    public var name: String
    public var version: UInt64
    public var stores: [JustIDBStoreImage]
    public var revision = UUID()
    public init(name: String, version: UInt64, stores: [JustIDBStoreImage] = []) {
        self.name = name; self.version = version; self.stores = stores
    }
}

/// One change of a committed transaction. Store and index names are the names at the time of the change.
nonisolated public enum JustIDBChange: Sendable {
    case setVersion(UInt64)
    case createStore(name: String, keyPath: JustIDBKeyPath?, autoIncrement: Bool)
    case deleteStore(String)
    case renameStore(from: String, to: String)
    case createIndex(store: String, JustIDBIndexSchema)
    case deleteIndex(store: String, name: String)
    case renameIndex(store: String, from: String, to: String)
    case put(store: String, key: JustIDBKey, value: [UInt8])
    /// Deletes every record whose key is in [lower, upper] (bounds open as flagged; nil = unbounded).
    case delete(store: String, lower: JustIDBKey?, upper: JustIDBKey?, lowerOpen: Bool, upperOpen: Bool)
    case clear(store: String)
    case keyGenerator(store: String, Double)
}

/// The durable side of IndexedDB for a non-opaque document origin.
nonisolated public protocol JustIndexedDBBackend: AnyObject {
    /// Names of the databases of `origin`.
    func databaseNames(origin: String) throws -> [String]
    /// The stored database, nil when it does not exist.
    func load(origin: String, name: String) throws -> JustIDBDatabaseImage?
    /// Atomically apply the changes if the revision still matches. Return the new durable revision.
    func commit(origin: String, name: String, expectedRevision: UUID?, changes: [JustIDBChange]) throws -> UUID
    /// Deletes the database.
    func delete(origin: String, name: String, expectedRevision: UUID?) throws
}

/// The in-memory backend (the default): images per origin + name, guarded by a lock (shareable across runtimes).
nonisolated public final class JustMemoryIndexedDB: JustIndexedDBBackend, @unchecked Sendable {
    private var dbs: [String: JustIDBDatabaseImage] = [:]
    private let lock = NSLock()
    public init() {}

    private func k(_ o: String, _ n: String) -> String { o + "\u{0}" + n }

    public func databaseNames(origin: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let p = origin + "\u{0}"
        return dbs.keys.filter { $0.hasPrefix(p) }.map { String($0.dropFirst(p.count)) }.sorted()
    }
    public func load(origin: String, name: String) -> JustIDBDatabaseImage? {
        lock.lock(); defer { lock.unlock() }
        return dbs[k(origin, name)]
    }
    public func delete(origin: String, name: String, expectedRevision: UUID?) throws {
        lock.lock(); defer { lock.unlock() }
        guard dbs[k(origin, name)]?.revision == expectedRevision else { throw JustIDBStorageError.staleSnapshot }
        dbs[k(origin, name)] = nil
    }
    public func commit(origin: String, name: String, expectedRevision: UUID?, changes: [JustIDBChange]) throws -> UUID {
        lock.lock(); defer { lock.unlock() }
        let next = try JustIDBDatabaseImage.applying(changes, to: dbs[k(origin, name)], name: name, expected: expectedRevision)
        dbs[k(origin, name)] = next
        return next.revision
    }
}

nonisolated enum JustIDBStorageError: Error { case staleSnapshot }

nonisolated extension JustIDBDatabaseImage {
    static func applying(_ changes: [JustIDBChange], to current: Self?, name: String, expected: UUID?) throws -> Self {
        guard current?.revision == expected else { throw JustIDBStorageError.staleSnapshot }
        var db = current ?? JustIDBDatabaseImage(name: name, version: 0)
        db.revision = UUID()
        func si(_ s: String) -> Int? { db.stores.firstIndex { $0.name == s } }
        func pos(_ recs: [JustIDBRecord], _ key: JustIDBKey) -> (Int, Bool) {
            var lo = 0, hi = recs.count
            while lo < hi { let m = (lo + hi) / 2; if recs[m].key < key { lo = m + 1 } else { hi = m } }
            return (lo, lo < recs.count && recs[lo].key == key)
        }
        for c in changes {
            switch c {
            case .setVersion(let v): db.version = v
            case .createStore(let n, let kp, let ai): db.stores.append(JustIDBStoreImage(name: n, keyPath: kp, autoIncrement: ai))
            case .deleteStore(let n): db.stores.removeAll { $0.name == n }
            case .renameStore(let a, let b): if let i = si(a) { db.stores[i].name = b }
            case .createIndex(let s, let ix): if let i = si(s) { db.stores[i].indexes.append(ix) }
            case .deleteIndex(let s, let n): if let i = si(s) { db.stores[i].indexes.removeAll { $0.name == n } }
            case .renameIndex(let s, let a, let b):
                if let i = si(s), let j = db.stores[i].indexes.firstIndex(where: { $0.name == a }) { db.stores[i].indexes[j].name = b }
            case .put(let s, let key, let v):
                guard let i = si(s) else { continue }
                let (p, found) = pos(db.stores[i].records, key)
                if found { db.stores[i].records[p].value = v } else { db.stores[i].records.insert(JustIDBRecord(key: key, value: v), at: p) }
            case .delete(let s, let l, let u, let lo, let uo):
                guard let i = si(s) else { continue }
                let r = JustIDBRange(lower: l, upper: u, lowerOpen: lo, upperOpen: uo)
                db.stores[i].records.removeAll { r.contains($0.key) }
            case .clear(let s): if let i = si(s) { db.stores[i].records = [] }
            case .keyGenerator(let s, let g): if let i = si(s) { db.stores[i].keyGenerator = g }
            }
        }
        return db
    }
}

/// Where a runtime's IndexedDB lives. One host may serve many runtimes.
nonisolated public final class JustIndexedDBHost: @unchecked Sendable {
    /// The host every realm uses unless configured otherwise.
    public static let `default` = JustIndexedDBHost()
    public let backend: JustIndexedDBBackend
    public init(backend: JustIndexedDBBackend = JustMemoryIndexedDB()) { self.backend = backend }
}

nonisolated extension JustContext {
    /// The IndexedDB host of this realm's runtime (`JustIndexedDBHost.default` until set). Set before the first
    /// `indexedDB` use: databases already opened stay on the backend they were loaded from.
    public var indexedDBHost: JustIndexedDBHost {
        get { justIDBHeapState(h).host }
        set { justIDBHeapState(h).host = newValue }
    }
}

// MARK: - Value storage

/// The backend record format retains the original tags and appends tags for newer clone payloads.
nonisolated func justSerializeForStorage(_ h: JustHeapPtr, _ value: JustValue) -> [UInt8]? {
    guard let serialized = justStructuredSerialize(h, value, forStorage: true) else { return nil }
    var writer = JustIDBWriter()
    guard writer.value(serialized.root, depth: 0) else { justThrowDataClone(h); return nil }
    return writer.out
}

/// A backend can return damaged bytes. Validate lengths and references before passing a graph to the deserializer.
nonisolated func justDeserializeFromStorage(_ h: JustHeapPtr, _ bytes: [UInt8]) -> JustValue {
    var reader = JustIDBReader(bytes: bytes)
    guard let root = reader.value(depth: 0), reader.remaining == 0 else { return justThrowDataClone(h) }
    let value = justStructuredDeserialize(h, JustSerialized(root: root, ports: []))
    if value.isException, !h.pointee.exceptionUncatchable {
        if justHasException(h) { justFree(h, justTakeException(h)) }
        return justThrowDataClone(h)
    }
    return value
}

// Bound recursive decoding on short stacks as well as on threads with the usual native-stack guard.
nonisolated private let justIDBGraphDepth = 512

// These indices are the DOMException and Blob/File rows of justSerializableHooks.
nonisolated private let justIDBDOMExceptionHook = 0
nonisolated private let justIDBBlobHook = 1

nonisolated private struct JustIDBWriter {
    var out: [UInt8] = []

    mutating func tag(_ value: UInt8) { out.append(value) }
    mutating func u64(_ value: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) {
            out.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }
    mutating func integer(_ value: Int) { u64(UInt64(bitPattern: Int64(value))) }
    mutating func units(_ units: [UInt16]) {
        integer(units.count)
        for unit in units {
            out.append(UInt8(truncatingIfNeeded: unit))
            out.append(UInt8(unit >> 8))
        }
    }
    mutating func string(_ string: String) { units(Array(string.utf16)) }
    mutating func optionalUnits(_ units: [UInt16]?) {
        tag(units == nil ? 0 : 1)
        if let units { self.units(units) }
    }
    mutating func bytes(_ bytes: [UInt8]) {
        integer(bytes.count)
        out.append(contentsOf: bytes)
    }
    mutating func properties(_ properties: [([UInt16], JustSer)], depth: Int) -> Bool {
        integer(properties.count)
        for (key, entry) in properties {
            units(key)
            if !value(entry, depth: depth) { return false }
        }
        return true
    }

    mutating func value(_ value: JustSer, depth: Int) -> Bool {
        guard depth <= justIDBGraphDepth, !justNativeStackLow() else { return false }
        switch value {
        case .undefined: tag(0)
        case .null: tag(1)
        case .bool(let flag): tag(flag ? 3 : 2)
        case .number(let number): tag(4); u64(number.bitPattern)
        case .string(let string): tag(5); units(string)
        case .bigint(let digits): tag(6); units(digits)
        case .ref(let index): tag(7); integer(index)
        case .object(let props): tag(8); return properties(props, depth: depth + 1)
        case .array(let length, let props): tag(9); u64(UInt64(length)); return properties(props, depth: depth + 1)
        case .date(let time): tag(10); u64(time.bitPattern)
        case .regexp(let pattern, let flags): tag(11); units(pattern); units(flags)
        case .boxed(let primitive): tag(12); return self.value(primitive, depth: depth + 1)
        case .map(let entries):
            tag(13); integer(entries.count)
            for (key, entry) in entries {
                guard self.value(key, depth: depth + 1), self.value(entry, depth: depth + 1) else { return false }
            }
        case .set(let entries):
            tag(14); integer(entries.count)
            for entry in entries where !self.value(entry, depth: depth + 1) { return false }
        case .error(let name, let message, let stack):
            tag(19); string(name); optionalUnits(message); optionalUnits(stack)
        case .arrayBuffer(let contents, let maxLength):
            tag(maxLength == nil ? 16 : 20)
            bytes(contents)
            if let maxLength { integer(maxLength) }
        case .view(let kind, let buffer, let offset, let length, let tracksLength):
            tag(tracksLength ? 21 : 17)
            integer(kind)
            guard self.value(buffer, depth: depth + 1) else { return false }
            integer(offset)
            integer(length)
        case .platform(let hook, let payload):
            switch hook {
            case justIDBDOMExceptionHook:
                guard let exception = payload as? JustSerDOMException else { return false }
                tag(18); string(exception.name); string(exception.message)
            case justIDBBlobHook:
                guard let blob = payload as? JustBlobData else { return false }
                tag(22); bytes(blob.bytes); string(blob.type); optionalUnits(blob.name.map { Array($0.utf16) })
                u64(UInt64(bitPattern: blob.lastModified))
            default:
                return false
            }
        case .port, .transferred:
            return false
        }
        return true
    }
}

nonisolated private struct JustIDBReader {
    private enum Reference {
        case object
        case pendingView
        case buffer(length: Int, resizable: Bool)
    }

    private enum MapKey: Hashable {
        case undefined, null, boolean(Bool), number(UInt64), string([UInt16]), bigint([UInt16]), object(Int)
    }

    let bytes: [UInt8]
    private var position = 0
    private var references: [Reference] = []

    init(bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - position }

    private mutating func tag() -> UInt8? {
        guard remaining > 0 else { return nil }
        defer { position += 1 }
        return bytes[position]
    }

    private mutating func u64() -> UInt64? {
        guard remaining >= 8 else { return nil }
        var result: UInt64 = 0
        for i in 0..<8 { result |= UInt64(bytes[position + i]) << (8 * i) }
        position += 8
        return result
    }

    private mutating func integer() -> Int? { u64().flatMap { Int(exactly: Int64(bitPattern: $0)) } }
    private mutating func number() -> Double? { u64().map(Double.init(bitPattern:)) }

    private mutating func count(elementBytes: Int) -> Int? {
        guard let count = integer(), count >= 0, count <= remaining / elementBytes else { return nil }
        return count
    }

    private mutating func units() -> [UInt16]? {
        guard let count = count(elementBytes: 2) else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(count)
        for _ in 0..<count {
            units.append(UInt16(bytes[position]) | UInt16(bytes[position + 1]) << 8)
            position += 2
        }
        return units
    }

    private mutating func string() -> String? { units().map { String(decoding: $0, as: UTF16.self) } }

    private mutating func optionalUnits() -> [UInt16]?? {
        switch tag() {
        case 0: return .some(nil)
        case 1: return units().map(Optional.some)
        default: return nil
        }
    }

    private mutating func blobBytes() -> [UInt8]? {
        guard let count = count(elementBytes: 1) else { return nil }
        defer { position += count }
        return Array(bytes[position..<(position + count)])
    }

    private mutating func properties(depth: Int, array: Bool = false) -> [([UInt16], JustSer)]? {
        guard let count = count(elementBytes: 9) else { return nil }
        var properties: [([UInt16], JustSer)] = []
        var keys: Set<[UInt16]> = []
        for _ in 0..<count {
            guard let key = units(), keys.insert(key).inserted,
                  !(array && key.elementsEqual("length".utf16)),
                  let value = value(depth: depth) else { return nil }
            properties.append((key, value))
        }
        return properties
    }

    private func mapKey(_ value: JustSer, firstReference: Int) -> MapKey {
        switch value {
        case .undefined: return .undefined
        case .null: return .null
        case .bool(let flag): return .boolean(flag)
        case .number(let number):
            return .number(number.isNaN ? Double.nan.bitPattern : number == 0 ? 0 : number.bitPattern)
        case .string(let units): return .string(units)
        case .bigint(let digits): return .bigint(digits)
        case .ref(let index): return .object(index)
        default: return .object(firstReference)
        }
    }

    private func canonicalBigInt(_ digits: [UInt16]) -> Bool {
        guard let first = digits.first else { return false }
        let magnitude = first == 45 ? digits.dropFirst() : digits[...]
        guard let mostSignificant = magnitude.first else { return false }
        if mostSignificant == 48 { return digits.count == 1 }
        return magnitude.allSatisfy { (48...57).contains($0) }
    }

    private mutating func readView(depth: Int, tracksLength: Bool) -> JustSer? {
        guard let kind = integer(), kind >= -1, kind < JustTAKind.count else { return nil }
        let slot = references.count
        references.append(.pendingView)
        guard let buffer = value(depth: depth), let offset = integer(), offset >= 0,
              let length = integer(), length >= 0 else { return nil }
        let bufferInfo: Reference
        switch buffer {
        case .ref(let index):
            bufferInfo = references[index]
        case .arrayBuffer(let bytes, let maximum):
            bufferInfo = .buffer(length: bytes.count, resizable: maximum != nil)
        default:
            return nil
        }
        guard case .buffer(let byteLength, let resizable) = bufferInfo, offset <= byteLength else { return nil }
        let elementBytes = kind < 0 ? 1 : 1 << JustTAKind.shift(kind)
        guard offset % elementBytes == 0 else { return nil }
        if tracksLength {
            guard resizable, length == 0 else { return nil }
        } else {
            guard length <= (byteLength - offset) / elementBytes else { return nil }
        }
        references[slot] = .object
        return .view(kind, buffer, offset, length, tracksLength)
    }

    mutating func value(depth: Int) -> JustSer? {
        guard depth <= justIDBGraphDepth, !justNativeStackLow(), let tag = tag() else { return nil }
        switch tag {
        case 0: return .undefined
        case 1: return .null
        case 2: return .bool(false)
        case 3: return .bool(true)
        case 4: return number().map(JustSer.number)
        case 5: return units().map(JustSer.string)
        case 6:
            guard let digits = units(), canonicalBigInt(digits) else { return nil }
            return .bigint(digits)
        case 7:
            guard let index = integer(), references.indices.contains(index) else { return nil }
            if case .pendingView = references[index] { return nil }
            return .ref(index)
        case 8:
            references.append(.object)
            return properties(depth: depth + 1).map(JustSer.object)
        case 9:
            references.append(.object)
            guard let rawLength = u64(), let length = UInt32(exactly: rawLength),
                  let props = properties(depth: depth + 1, array: true) else { return nil }
            return .array(length, props)
        case 10:
            references.append(.object)
            return number().map(JustSer.date)
        case 11:
            references.append(.object)
            guard let pattern = units(), let flags = units() else { return nil }
            return .regexp(pattern, flags)
        case 12:
            references.append(.object)
            guard let primitive = value(depth: depth + 1) else { return nil }
            switch primitive {
            case .bool, .number, .string, .bigint: return .boxed(primitive)
            default: return nil
            }
        case 13:
            references.append(.object)
            guard let count = count(elementBytes: 2) else { return nil }
            var entries: [(JustSer, JustSer)] = []
            var keys: Set<MapKey> = []
            for _ in 0..<count {
                let firstReference = references.count
                guard let key = value(depth: depth + 1), keys.insert(mapKey(key, firstReference: firstReference)).inserted,
                      let entry = value(depth: depth + 1) else { return nil }
                entries.append((key, entry))
            }
            return .map(entries)
        case 14:
            references.append(.object)
            guard let count = count(elementBytes: 1) else { return nil }
            var entries: [JustSer] = []
            for _ in 0..<count {
                guard let entry = value(depth: depth + 1) else { return nil }
                entries.append(entry)
            }
            return .set(entries)
        case 15, 19:
            references.append(.object)
            guard let name = string(), let message = optionalUnits() else { return nil }
            if tag == 15 { return .error(name, message, nil) }
            guard let stack = optionalUnits() else { return nil }
            return .error(name, message, stack)
        case 16, 20:
            guard let bytes = blobBytes(), bytes.count <= justBufferMaxBytes else { return nil }
            if tag == 16 {
                references.append(.buffer(length: bytes.count, resizable: false))
                return .arrayBuffer(bytes, nil)
            }
            guard let maximum = integer(), maximum >= bytes.count, maximum <= justBufferMaxBytes else { return nil }
            references.append(.buffer(length: bytes.count, resizable: true))
            return .arrayBuffer(bytes, maximum)
        case 17, 21:
            return readView(depth: depth + 1, tracksLength: tag == 21)
        case 18:
            references.append(.object)
            guard let name = string(), let message = string() else { return nil }
            return .platform(justIDBDOMExceptionHook, JustSerDOMException(name: name, message: message))
        case 22:
            references.append(.object)
            guard let bytes = blobBytes(), let type = string(), let fileName = optionalUnits(),
                  let modified = u64() else { return nil }
            let name = fileName.map { String(decoding: $0, as: UTF16.self) }
            return .platform(justIDBBlobHook, JustBlobData(bytes: bytes, type: type, name: name,
                                                        lastModified: Int64(bitPattern: modified)))
        default:
            return nil
        }
    }
}
