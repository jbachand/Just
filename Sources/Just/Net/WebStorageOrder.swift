// WebStorageOrder.swift
// Just — WebKit's key order for a Web Storage area (BRG-12b).
//
// HTML leaves `key(n)` / named-property order to the user agent ("stable while the key count does not change").
// WebKit's StorageMap keeps the items in a `WTF::HashMap<String, String>`, so `key(n)`, `Object.keys(localStorage)`
// and for-in walk that hash table's buckets in index order. `JustWebStorageOrder` replays that table over the keys
// only (no values): the same string hash, the same open addressing (quadratic probe `i = (i + n) & mask`), the same
// deleted buckets, growth, in-place rehash and shrink (WTF HashTable.h, safari-7624-branch = macOS 26 / iOS 26).
//
// String hash (WTF StringHasher, 24 bits + avoidZero over UTF-16 code units): SuperFastHash; on macOS strings longer
// than 48 code units use WYHash (ENABLE_WYHASH_STRING_HASHER is PLATFORM(MAC) only, so iOS hashes everything with
// SuperFastHash). Checked against a WKWebView: Tests/JustTests/Golden/storage.webkit.txt (Tools/brg12b/capture.sh).
//
// The replay is exact for mutations made through the engine. An area the host filled or changed behind the engine's
// back is replayed by inserting its keys in the store's order (WebKit's importItems equivalent).

import Foundation

nonisolated public struct JustWebStorageOrder: Sendable {
    // MARK: - WTF string hash

    /// WTF `StringImpl::hash()` of `s` (24 bits, never 0). `longStringsUseWYHash`: macOS WebKit's choice (above 48
    /// code units); iOS / watchOS / visionOS WebKit hash every string with SuperFastHash.
    public static func hash(_ s: String, longStringsUseWYHash: Bool = defaultLongStringsUseWYHash) -> UInt32 {
        let u = Array(s.utf16)
        if longStringsUseWYHash && u.count > 48 { return wyHash(u) }
        return superFastHash(u)
    }

    public static var defaultLongStringsUseWYHash: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    @inline(__always) static func avoidZero(_ h: UInt32) -> UInt32 { h != 0 ? h : 0x8000_0000 >> 8 }
    static let maskHash: UInt32 = (1 << 24) - 1

    static func superFastHash(_ u: [UInt16]) -> UInt32 {
        var r: UInt32 = 0x9E37_79B9
        var i = 0
        while i + 1 < u.count {
            r &+= UInt32(u[i])
            r = (r << 16) ^ ((UInt32(u[i + 1]) << 11) ^ r)
            r &+= r >> 11
            i += 2
        }
        if u.count & 1 != 0 {
            r &+= UInt32(u[u.count - 1])
            r ^= r << 11
            r &+= r >> 17
        }
        r ^= r << 3; r &+= r >> 5; r ^= r << 2; r &+= r >> 15; r ^= r << 10
        return avoidZero(r & maskHash)
    }

    private static let wySecret: [UInt64] = [0xa076_1d64_78bd_642f, 0xe703_7ed1_a0b4_28db, 0x8ebc_6af0_9c88_c6e3, 0x5899_65cc_7537_4cc3]
    @inline(__always) private static func wymum(_ a: inout UInt64, _ b: inout UInt64) {
        let r = a.multipliedFullWidth(by: b)
        a = r.low; b = r.high
    }
    @inline(__always) private static func wymix(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var x = a, y = b; wymum(&x, &y); return x ^ y
    }

    /// WTF WYHash over UTF-16 code units (Reader16Bit, little endian; Latin-1 strings read the same zero-extended).
    static func wyHash(_ u: [UInt16]) -> UInt32 {
        @inline(__always) func r4(_ p: Int) -> UInt64 { UInt64(u[p]) | UInt64(u[p + 1]) << 16 }
        @inline(__always) func r8(_ p: Int) -> UInt64 { UInt64(u[p]) | UInt64(u[p + 1]) << 16 | UInt64(u[p + 2]) << 32 | UInt64(u[p + 3]) << 48 }
        let n = u.count
        let byteCount = UInt64(n) << 1
        var seed = wymix(wySecret[0], wySecret[1])
        var a: UInt64 = 0, b: UInt64 = 0
        if n <= 8 {
            if n >= 2 {
                let offset = Int(((byteCount >> 3) << 2) >> 1)
                a = (r4(0) << 32) | r4(offset)
                let p2 = n - 2
                b = (r4(p2) << 32) | r4(p2 - offset)
            } else if n > 0 {
                let v = u[0]
                let lo = UInt64(UInt8(truncatingIfNeeded: v)), hi = UInt64(UInt8(truncatingIfNeeded: v >> 8))
                a = (lo << 16) | (hi << 8) | hi
            }
        } else {
            var i = n, p = 0
            if i > 24 {
                var see1 = seed, see2 = seed          // handleGreaterThan8CharactersCase takes them by value
                repeat {
                    seed = wymix(r8(p) ^ wySecret[1], r8(p + 4) ^ seed)
                    see1 = wymix(r8(p + 8) ^ wySecret[2], r8(p + 12) ^ see1)
                    see2 = wymix(r8(p + 16) ^ wySecret[3], r8(p + 20) ^ see2)
                    p += 24; i -= 24
                } while i > 24
                seed ^= see1 ^ see2
            }
            while i > 8 {
                seed = wymix(r8(p) ^ wySecret[1], r8(p + 4) ^ seed)
                i -= 8; p += 8
            }
            a = r8(p + i - 8)
            b = r8(p + i - 4)
        }
        a ^= wySecret[1]
        b ^= seed
        wymum(&a, &b)
        let h = UInt32(truncatingIfNeeded: wymix(a ^ wySecret[0] ^ byteCount, b ^ wySecret[1]))
        return avoidZero(h & maskHash)
    }

    // MARK: - WTF HashTable replay (keys only)

    private enum Bucket: Sendable, Equatable { case empty, deleted, key(String, UInt32) }
    private var table: [Bucket] = []
    private var deleted = 0
    public private(set) var count = 0
    public let longStringsUseWYHash: Bool

    public init(longStringsUseWYHash: Bool = JustWebStorageOrder.defaultLongStringsUseWYHash) {
        self.longStringsUseWYHash = longStringsUseWYHash
    }

    /// The table WebKit would hold after inserting `keys` in order (importItems / a store loaded from disk).
    public init(keys: [String], longStringsUseWYHash: Bool = JustWebStorageOrder.defaultLongStringsUseWYHash) {
        self.init(longStringsUseWYHash: longStringsUseWYHash)
        for k in keys { insert(k) }
    }

    /// The keys in WebKit's iteration order (bucket order).
    public var keys: [String] {
        var out: [String] = []
        out.reserveCapacity(count)
        for b in table { if case .key(let k, _) = b { out.append(k) } }
        return out
    }

    public var tableSize: Int { table.count }

    private static func shouldExpand(_ keyAndDeleted: Int, _ size: Int) -> Bool {
        size <= 1024 ? keyAndDeleted * 4 >= size * 3 : keyAndDeleted * 2 >= size
    }

    private func find(_ k: String, _ h: UInt32) -> Int? {
        guard !table.isEmpty else { return nil }
        let mask = table.count - 1
        var i = Int(h) & mask, probe = 0
        while true {
            switch table[i] {
            case .empty: return nil
            case .key(let e, _) where e == k: return i
            default: break
            }
            probe += 1
            i = (i + probe) & mask
        }
    }

    private mutating func rehash(_ newSize: Int) {
        let old = table
        table = Array(repeating: .empty, count: newSize)
        deleted = 0
        let mask = newSize - 1
        for b in old {
            guard case .key(_, let h) = b else { continue }
            var i = Int(h) & mask, probe = 0
            while table[i] != .empty { probe += 1; i = (i + probe) & mask }
            table[i] = b
        }
    }

    private mutating func expand() {
        if table.isEmpty { rehash(8) }
        else if count * 6 < table.count * 2 { rehash(table.count) }     // mustRehashInPlace
        else { rehash(table.count * 2) }
    }

    /// `HashMap::set` / `add` of a key (a key already there keeps its bucket).
    public mutating func insert(_ k: String) {
        let h = Self.hash(k, longStringsUseWYHash: longStringsUseWYHash)
        if table.isEmpty { expand() }
        let mask = table.count - 1
        var i = Int(h) & mask, probe = 0
        var deletedAt: Int? = nil
        loop: while true {
            switch table[i] {
            case .empty: break loop
            case .deleted: deletedAt = i                       // WTF keeps the LAST deleted bucket on the path
            case .key(let e, _): if e == k { return }
            }
            probe += 1
            i = (i + probe) & mask
        }
        if let d = deletedAt { i = d; deleted -= 1 }
        table[i] = .key(k, h)
        count += 1
        if Self.shouldExpand(count + deleted, table.count) { expand() }
    }

    /// `HashMap::remove`: the bucket becomes deleted; the table halves when it is under 1/6 full.
    public mutating func remove(_ k: String) {
        let h = Self.hash(k, longStringsUseWYHash: longStringsUseWYHash)
        guard let i = find(k, h) else { return }
        table[i] = .deleted
        deleted += 1
        count -= 1
        if count * 6 < table.count && table.count > 8 { rehash(table.count / 2) }
    }

    /// `HashMap::clear`: the table is freed.
    public mutating func removeAll() {
        table = []; deleted = 0; count = 0
    }
}
