// Atoms.swift — JUST_PORT.md §2.6 (Core v2 contract; CORE-02).
// Property and variable names as 32-bit ids. String atoms are immortal (D30): there is no free/dup of an atom
// anywhere. Bit 31 tags an integer (array-index) atom. Symbol and private-name atoms are table entries that point
// at their symbol cell (D3); their id is recycled when the cell dies.
//
// The table is plain memory (entries + open-addressing buckets). Interning goes straight from Latin-1 bytes,
// UTF-16 units or UTF-8 bytes: no String, no Array, no ARC on the way. The same name always has the same hash
// whatever width it arrives in, and is stored narrow (Latin-1) when every unit is < 256, so one name has exactly
// one atom. Engine thread only.

import Foundation

typealias JustAtom = UInt32
/// Tagged integer atom: array index < 2^31 - 1.
nonisolated let justAtomIntTag: UInt32 = 0x8000_0000

nonisolated enum JustAtomKind: UInt8 { case string, symbol, privateName, index }

/// One table slot (40 B). Predefined names point into the generated static blob (`static` flag).
nonisolated struct JustAtomEntry {
    var chars: UnsafeMutableRawPointer?          // string: units (Latin-1 or UTF-16 per `wide`); well-known symbol: description
    var sym: UnsafeMutablePointer<JustSymbol>?   // symbol/private atom: its live cell; string atom: its Symbol.for symbol
    var cell: UnsafeMutablePointer<JustString>?  // string atom: cached immortal string cell
    var len: UInt32
    var hash: UInt32
    var kind: UInt8                              // 0 string, 1 symbol, 2 private name, 0xFF dead (reserved or freed symbol)
    var flags: UInt8
    var pad: UInt16
    var nextFree: UInt32                         // dead symbol entries: free list link
}
nonisolated enum JustAtomFlags {
    static let wide: UInt8 = 1                   // chars are UTF-16 (some unit >= 256)
    static let isStatic: UInt8 = 2               // chars live in the generated blob (never freed)
    static let customElement: UInt8 = 4          // a "valid custom element name" (HTML §4.13.3, PotentialCustomElementName)
    static let wellKnown: UInt8 = 8              // predefined well-known symbol atom (cell made on first use)
    static let ownCell: UInt8 = 16               // `cell` is a private immortal cell of this table (not one of the string tables' shared cells)
}
nonisolated let justAtomDead: UInt8 = 0xFF

/// The heap's atom table (behind `h.atoms`). A class only so `Heap.swift` can hold it as an opaque retained
/// pointer; everything inside is raw memory and the VM loop never touches it (§14).
/// Number of threads that asked for padded atom tables (0 in every ordinary process: one load, no lookup).
nonisolated(unsafe) var justAtomPadArmed = 0
nonisolated let justAtomPadKey = "Just.atomPad"

nonisolated final class JustAtomTable {
    private(set) var entries: UnsafeMutablePointer<JustAtomEntry>
    private var cap: Int
    /// Next fresh id; also the number of ids including id 0.
    private(set) var count: Int
    private var buckets: UnsafeMutablePointer<UInt32>
    private var mask: Int
    private var hashed: Int = 0
    private var freeHead: UInt32 = 0
    /// Live (non-dead) symbol and private-name atoms, for stats.
    private(set) var liveSymbols: Int = 0

    init() {
        cap = 2048; count = 0
        entries = UnsafeMutablePointer<JustAtomEntry>.allocate(capacity: cap)
        mask = 4095
        buckets = UnsafeMutablePointer<UInt32>.allocate(capacity: mask + 1)
        buckets.initialize(repeating: 0, count: mask + 1)
        appendDead()                                                   // id 0 = JA.null
        let blob = justPredefinedAtomBlob
        let base = blob.utf8Start, n = blob.utf8CodeUnitCount
        var i = 0
        while i < n {
            let kind = base[i]
            var j = i + 1
            var textStart = i + 1
            if j < n, base[j] == 0x20 { textStart = j + 1; j = textStart }
            while j < n, base[j] != 0x0A { j += 1 }
            let text = UnsafeMutableRawPointer(mutating: base + textStart)
            let len = textStart <= j ? j - textStart : 0
            switch kind {
            case 0x73:   // s
                let id = appendString(chars: text, len: len, hash: Self.hashLatin1(base + textStart, len), flags: JustAtomFlags.isStatic)
                insertBucket(id)
            case 0x77:   // w
                let id = appendDead()
                entries[Int(id)].kind = 1; entries[Int(id)].chars = text; entries[Int(id)].len = UInt32(len)
                entries[Int(id)].flags = JustAtomFlags.isStatic | JustAtomFlags.wellKnown
            default: appendDead()   // r
            }
            i = j + 1
        }
        precondition(count == justPredefinedAtomCount, "atom blob and justPredefinedAtomCount disagree")
        // AOT (Bytecode/BytecodeCompile.swift): the bytecode compiler makes heaps whose dynamic atom ids are shifted
        // by a known amount, to find every atom the compiled words hold. Dead ids, exactly like a freed symbol's.
        if justAtomPadArmed != 0 {
            let pad = (Thread.current.threadDictionary[justAtomPadKey] as? Int) ?? 0
            for _ in 0..<pad { appendDead() }
        }
    }

    deinit {
        // Heap teardown: free what the table owns. Symbol cells still alive here were reachable only from freed
        // records, so they are released as one dead group (descriptions are flat cells or ropes-to-leak).
        // Symbols first: a description may be another atom's cached cell (`Symbol(name)` reuses it), which the
        // second pass frees; releasing after it was a use-after-free (ASan, SymbolBuiltinTests teardown).
        for i in 0..<count {
            let e = entries[i]
            if e.kind == 1 || e.kind == 2, let s = e.sym { Self.freeSymbolCell(s) }   // registry refs (string entries) name the same cells
        }
        for i in 0..<count {
            let e = entries[i]
            if e.flags & JustAtomFlags.isStatic == 0, let c = e.chars { free(c) }
            if let c = e.cell, e.flags & JustAtomFlags.ownCell != 0 { free(c) }
        }
        entries.deallocate(); buckets.deallocate()
    }

    private static func freeSymbolCell(_ s: UnsafeMutablePointer<JustSymbol>) {
        let d = s.pointee.description
        // Drop the symbol's reference to its description; shared and immortal cells (string tables) are not ours to free.
        if d.isString, d.strPtr.pointee.flags & JustStringFlag.interned == 0 {
            d.strPtr.pointee.rc &-= 1
            if d.strPtr.pointee.rc == 0 { justFreeStringCell(d.strPtr) }
        }
        s.deallocate()
    }

    // MARK: hashing

    @inline(__always) static func finish(_ h: UInt32) -> UInt32 { h ^ (h >> 15) }
    @inline(__always) static func hashLatin1(_ p: UnsafePointer<UInt8>, _ n: Int) -> UInt32 {
        var h: UInt32 = 2166136261
        for i in 0..<n { h = (h ^ UInt32(p[i])) &* 16777619 }
        return finish(h)
    }

    // MARK: entries

    @discardableResult
    private func appendDead() -> UInt32 {
        let id = reserveID()
        entries[Int(id)] = JustAtomEntry(chars: nil, sym: nil, cell: nil, len: 0, hash: 0, kind: justAtomDead, flags: 0, pad: 0, nextFree: 0)
        return id
    }
    private func reserveID() -> UInt32 {
        if count == cap {
            let ncap = cap * 2
            let ne = UnsafeMutablePointer<JustAtomEntry>.allocate(capacity: ncap)
            ne.moveInitialize(from: entries, count: count)
            entries.deallocate(); entries = ne; cap = ncap
        }
        count += 1
        return UInt32(count - 1)
    }
    private func appendString(chars: UnsafeMutableRawPointer?, len: Int, hash: UInt32, flags: UInt8) -> UInt32 {
        let id = reserveID()
        entries[Int(id)] = JustAtomEntry(chars: chars, sym: nil, cell: nil, len: UInt32(len), hash: hash, kind: 0, flags: flags, pad: 0, nextFree: 0)
        return id
    }
    private func insertBucket(_ id: UInt32) {
        if (hashed + 1) * 2 > mask + 1 { growBuckets() }
        var slot = Int(entries[Int(id)].hash) & mask
        while buckets[slot] != 0 { slot = (slot + 1) & mask }
        buckets[slot] = id
        hashed += 1
    }
    private func growBuckets() {
        let nmask = (mask + 1) * 2 - 1
        let nb = UnsafeMutablePointer<UInt32>.allocate(capacity: nmask + 1)
        nb.initialize(repeating: 0, count: nmask + 1)
        for s in 0...mask {
            let id = buckets[s]
            if id == 0 { continue }
            var slot = Int(entries[Int(id)].hash) & nmask
            while nb[slot] != 0 { slot = (slot + 1) & nmask }
            nb[slot] = id
        }
        buckets.deallocate(); buckets = nb; mask = nmask
    }

    // MARK: interning

    /// Interns Latin-1 bytes. `index == false` keeps canonical index strings as table entries (Symbol.for registry).
    func internLatin1(_ p: UnsafePointer<UInt8>, _ n: Int, index: Bool = true) -> UInt32 {
        if index, n > 0, n <= 10, p[0] &- 48 < 10, let i = Self.canonicalIndex(latin1: p, n) { return justAtomIntTag | i }
        var h: UInt32 = 2166136261
        for i in 0..<n { h = (h ^ UInt32(p[i])) &* 16777619 }
        h = Self.finish(h)
        var slot = Int(h) & mask
        while true {
            let id = buckets[slot]
            if id == 0 { break }
            let e = entries + Int(id)
            if e.pointee.hash == h, Int(e.pointee.len) == n, e.pointee.flags & JustAtomFlags.wide == 0,
               n == 0 || memcmp(e.pointee.chars!, p, n) == 0 { return id }
            slot = (slot + 1) & mask
        }
        let mem = malloc(max(n, 1))!
        if n > 0 { memcpy(mem, p, n) }
        var fl: UInt8 = 0
        if n >= 2, Self.isCustomElementName(latin1: p, nil, n) { fl |= JustAtomFlags.customElement }
        let id = appendString(chars: mem, len: n, hash: h, flags: fl)
        insertBucket(id)
        return id
    }

    /// Interns UTF-16 units (narrowed to Latin-1 when every unit is < 256).
    func internUTF16(_ p: UnsafePointer<UInt16>, _ n: Int, index: Bool = true) -> UInt32 {
        if index, n > 0, n <= 10, p[0] &- 48 < 10, let i = Self.canonicalIndex(utf16: p, n) { return justAtomIntTag | i }
        var h: UInt32 = 2166136261
        var acc: UInt16 = 0
        for i in 0..<n { let u = p[i]; acc |= u; h = (h ^ UInt32(u)) &* 16777619 }
        h = Self.finish(h)
        let narrow = acc < 256
        var slot = Int(h) & mask
        while true {
            let id = buckets[slot]
            if id == 0 { break }
            let e = entries + Int(id)
            if e.pointee.hash == h, Int(e.pointee.len) == n {
                if e.pointee.flags & JustAtomFlags.wide != 0 {
                    if !narrow, memcmp(e.pointee.chars!, p, n * 2) == 0 { return id }
                } else if narrow {
                    let c = e.pointee.chars!.assumingMemoryBound(to: UInt8.self)
                    var k = 0
                    while k < n, UInt16(c[k]) == p[k] { k += 1 }
                    if k == n { return id }
                }
            }
            slot = (slot + 1) & mask
        }
        var fl: UInt8 = 0
        let mem: UnsafeMutableRawPointer
        if narrow {
            mem = malloc(max(n, 1))!
            let d = mem.assumingMemoryBound(to: UInt8.self)
            for i in 0..<n { d[i] = UInt8(truncatingIfNeeded: p[i]) }
            if n >= 2, Self.isCustomElementName(latin1: d, nil, n) { fl |= JustAtomFlags.customElement }
        } else {
            mem = malloc(n * 2)!
            memcpy(mem, p, n * 2)
            fl |= JustAtomFlags.wide
            if n >= 2, Self.isCustomElementName(latin1: nil, p, n) { fl |= JustAtomFlags.customElement }
        }
        let id = appendString(chars: mem, len: n, hash: h, flags: fl)
        insertBucket(id)
        return id
    }

    /// Interns UTF-8 (ASCII straight through; otherwise decoded to UTF-16, WTF-8 surrogates kept, invalid bytes -> U+FFFD).
    func internUTF8(_ p: UnsafePointer<UInt8>, _ n: Int, index: Bool = true) -> UInt32 {
        var ascii = true
        for i in 0..<n where p[i] >= 0x80 { ascii = false; break }
        if ascii { return internLatin1(p, n, index: index) }
        return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: n) { buf in
            let m = Self.decodeUTF8(p, n, buf.baseAddress!)
            return internUTF16(buf.baseAddress!, m, index: index)
        }
    }

    /// Decodes `n` UTF-8 bytes into at most `n` UTF-16 units; returns the unit count.
    static func decodeUTF8(_ p: UnsafePointer<UInt8>, _ n: Int, _ out: UnsafeMutablePointer<UInt16>) -> Int {
        var i = 0, m = 0
        while i < n {
            let b = p[i]
            if b < 0x80 { out[m] = UInt16(b); m += 1; i += 1; continue }
            var need = 0, cp: UInt32 = 0, minCP: UInt32 = 0
            if b >= 0xC2 && b <= 0xDF { need = 1; cp = UInt32(b & 0x1F); minCP = 0x80 }
            else if b >= 0xE0 && b <= 0xEF { need = 2; cp = UInt32(b & 0x0F); minCP = 0x800 }
            else if b >= 0xF0 && b <= 0xF4 { need = 3; cp = UInt32(b & 0x07); minCP = 0x10000 }
            else { out[m] = 0xFFFD; m += 1; i += 1; continue }
            if i + need >= n { out[m] = 0xFFFD; m += 1; i += 1; continue }
            var ok = true
            for k in 1...need {
                let c = p[i + k]
                if c & 0xC0 != 0x80 { ok = false; break }
                cp = (cp << 6) | UInt32(c & 0x3F)
            }
            if !ok || cp < minCP || cp > 0x10FFFF { out[m] = 0xFFFD; m += 1; i += 1; continue }
            i += need + 1
            if cp >= 0x10000 {
                let v = cp - 0x10000
                out[m] = UInt16(0xD800 + (v >> 10)); out[m + 1] = UInt16(0xDC00 + (v & 0x3FF)); m += 2
            } else { out[m] = UInt16(cp); m += 1 }       // includes WTF-8 lone surrogates (ED A0..BF xx)
        }
        return m
    }

    @inline(__always) private static func canonicalIndex(latin1 p: UnsafePointer<UInt8>, _ n: Int) -> UInt32? {
        if p[0] == 48 { return n == 1 ? 0 : nil }
        var x: UInt64 = 0
        for i in 0..<n { let d = p[i] &- 48; if d > 9 { return nil }; x = x &* 10 &+ UInt64(d) }
        return x < 0x7FFF_FFFF ? UInt32(x) : nil
    }
    @inline(__always) private static func canonicalIndex(utf16 p: UnsafePointer<UInt16>, _ n: Int) -> UInt32? {
        if p[0] == 48 { return n == 1 ? 0 : nil }
        var x: UInt64 = 0
        for i in 0..<n { let d = p[i] &- 48; if d > 9 { return nil }; x = x &* 10 &+ UInt64(d) }
        return x < 0x7FFF_FFFF ? UInt32(x) : nil
    }

    // MARK: valid custom element name (HTML §4.13.3)

    private static let reservedElementNames: [String] = ["annotation-xml", "color-profile", "font-face", "font-face-src",
                                                         "font-face-uri", "font-face-format", "font-face-name", "missing-glyph"]
    @inline(__always) private static func isPCENChar(_ c: UInt32) -> Bool {
        switch c {
        case 0x2D, 0x2E, 0x30...0x39, 0x5F, 0x61...0x7A, 0xB7, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x37D, 0x37F...0x1FFF,
             0x200C...0x200D, 0x203F...0x2040, 0x2070...0x218F, 0x2C00...0x2FEF, 0x3001...0xD7FF, 0xF900...0xFDCF,
             0xFDF0...0xFFFD, 0x10000...0xEFFFF: return true
        default: return false
        }
    }
    /// `[a-z] PCENChar* '-' PCENChar*`, not one of the eight reserved names.
    static func isCustomElementName(latin1: UnsafePointer<UInt8>?, _ u16: UnsafePointer<UInt16>?, _ n: Int) -> Bool {
        var i = 0, dash = false
        func next() -> UInt32 {
            if let l = latin1 { i += 1; return UInt32(l[i - 1]) }
            let u = u16.unsafelyUnwrapped
            let c = UInt32(u[i]); i += 1
            if c >= 0xD800 && c <= 0xDBFF && i < n {
                let d = UInt32(u[i])
                if d >= 0xDC00 && d <= 0xDFFF { i += 1; return 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00) }
            }
            return c
        }
        let f = next()
        guard f >= 0x61 && f <= 0x7A else { return false }
        while i < n {
            let c = next()
            if c == 0x2D { dash = true }
            if !isPCENChar(c) { return false }
        }
        guard dash else { return false }
        if latin1 != nil, n <= 16 {
            let s = String(decoding: UnsafeBufferPointer(start: latin1, count: n), as: UTF8.self)
            if reservedElementNames.contains(s) { return false }
        }
        return true
    }

    // MARK: lookup

    @inline(__always) func entry(_ a: UInt32) -> UnsafeMutablePointer<JustAtomEntry>? {
        Int(a) < count && a != 0 ? entries + Int(a) : nil
    }

    /// Swift string of a string atom or symbol description (debug, tests, host glue; not a hot path).
    func name(_ a: UInt32) -> String? {
        if a & justAtomIntTag != 0 { return String(a & ~justAtomIntTag) }
        guard let e = entry(a), e.pointee.kind != justAtomDead || e.pointee.chars != nil else { return nil }
        if e.pointee.kind == 0 || e.pointee.flags & JustAtomFlags.wellKnown != 0 { return textOf(e) }
        if e.pointee.kind == 1 || e.pointee.kind == 2, let s = e.pointee.sym {
            let d = s.pointee.description
            return d.isString ? justStringCellToSwift(d.strPtr) : ""
        }
        return nil
    }
    func textOf(_ e: UnsafeMutablePointer<JustAtomEntry>) -> String {
        guard let c = e.pointee.chars else { return "" }
        let n = Int(e.pointee.len)
        if e.pointee.flags & JustAtomFlags.wide != 0 {
            return String(decoding: UnsafeBufferPointer(start: c.assumingMemoryBound(to: UInt16.self), count: n), as: UTF16.self)
        }
        let b = UnsafeBufferPointer(start: c.assumingMemoryBound(to: UInt8.self), count: n)
        // ASCII (the common case) is valid UTF-8 as is; Latin-1 above 0x7F goes scalar by scalar.
        var hi: UInt8 = 0
        for x in b { hi |= x }
        if hi < 0x80 { return String(decoding: b, as: UTF8.self) }
        return String(String.UnicodeScalarView(b.lazy.map { Unicode.Scalar($0) }))
    }

    /// Interns a Swift string (setup and host glue; engine paths use the pointer entry points).
    func atom(_ s: String) -> UInt32 {
        var s = s
        return s.withUTF8 { b in internUTF8(b.baseAddress ?? UnsafePointer(bitPattern: 1)!, b.count) }
    }

    // MARK: symbol atoms

    /// A fresh symbol or private-name atom bound to `cell`.
    func newSymbolAtom(_ cell: UnsafeMutablePointer<JustSymbol>, private isPrivate: Bool) -> UInt32 {
        let id: UInt32
        if freeHead != 0 { id = freeHead; freeHead = entries[Int(id)].nextFree }
        else { id = reserveID() }
        entries[Int(id)] = JustAtomEntry(chars: nil, sym: cell, cell: nil, len: 0, hash: 0, kind: isPrivate ? 2 : 1, flags: 0, pad: 0, nextFree: 0)
        liveSymbols += 1
        return id
    }
    /// Recycles a freed symbol's atom id.
    func releaseSymbolAtom(_ a: UInt32) {
        let e = entries + Int(a)
        e.pointee = JustAtomEntry(chars: nil, sym: nil, cell: nil, len: 0, hash: 0, kind: justAtomDead, flags: 0, pad: 0, nextFree: freeHead)
        freeHead = a
        liveSymbols -= 1
    }
    /// A well-known symbol's cell is created on first use (immortal).
    func wellKnownCell(_ h: JustHeapPtr, _ a: UInt32) -> UnsafeMutablePointer<JustSymbol> {
        let e = entries + Int(a)
        if let s = e.pointee.sym { return s }
        let s = UnsafeMutablePointer<JustSymbol>.allocate(capacity: 1)
        let desc = justNewStringLatin1(h, UnsafePointer(e.pointee.chars!.assumingMemoryBound(to: UInt8.self)), Int(e.pointee.len))
        s.initialize(to: JustSymbol(rc: Int32.max / 2, kind: 2, flags: JustSymbolFlags.immortal, pad: 0, atom: a, pad2: 0, description: desc))
        e.pointee.sym = s
        liveSymbols += 1
        return s
    }
    /// Cached immortal string cell of a string atom.
    func stringCell(_ h: JustHeapPtr, _ a: UInt32) -> UnsafeMutablePointer<JustString> {
        let e = entries + Int(a)
        if let c = e.pointee.cell { return c }
        let n = Int(e.pointee.len)
        let v: JustValue
        if e.pointee.flags & JustAtomFlags.wide != 0 {
            v = justNewStringUTF16(h, UnsafePointer(e.pointee.chars!.assumingMemoryBound(to: UInt16.self)), n)
        } else {
            v = justNewStringLatin1(h, e.pointee.chars.map { UnsafePointer($0.assumingMemoryBound(to: UInt8.self)) } ?? UnsafePointer(bitPattern: 1)!, n)
        }
        let c = v.strPtr
        if c.pointee.flags & JustStringFlag.interned == 0 {    // a fresh cell: make it ours and immortal; else it is a shared table cell
            c.pointee.rc = Int32.max / 2
            c.pointee.flags |= JustStringFlag.interned
            e.pointee.flags |= JustAtomFlags.ownCell
        }
        if c.pointee.atom == 0 { c.pointee.atom = a }
        e.pointee.cell = c
        return c
    }
}

// MARK: - Predefined access and the heap's table

/// The heap's atom table.
@inline(__always) nonisolated func justAtomTable(_ h: JustHeapPtr) -> JustAtomTable {
    Unmanaged<JustAtomTable>.fromOpaque(h.pointee.atoms).takeUnretainedValue()
}
@inline(__always) nonisolated func withAtomTable<R>(_ h: JustHeapPtr, _ body: (JustAtomTable) -> R) -> R {
    Unmanaged<JustAtomTable>.fromOpaque(h.pointee.atoms)._withUnsafeGuaranteedRef(body)
}

/// Immortal string atom for a name (interns; never freed).
nonisolated func justAtom(_ h: JustHeapPtr, _ s: String) -> JustAtom { withAtomTable(h) { $0.atom(s) } }

nonisolated func justAtomFromLatin1(_ h: JustHeapPtr, _ bytes: UnsafeBufferPointer<UInt8>) -> JustAtom {
    withAtomTable(h) { $0.internLatin1(bytes.baseAddress ?? UnsafePointer(bitPattern: 1)!, bytes.count) }
}
nonisolated func justAtomFromUTF16(_ h: JustHeapPtr, _ units: UnsafeBufferPointer<UInt16>) -> JustAtom {
    withAtomTable(h) { $0.internUTF16(units.baseAddress ?? UnsafePointer(bitPattern: 2)!, units.count) }
}
nonisolated func justAtomFromUTF8(_ h: JustHeapPtr, _ bytes: UnsafeBufferPointer<UInt8>) -> JustAtom {
    withAtomTable(h) { $0.internUTF8(bytes.baseAddress ?? UnsafePointer(bitPattern: 1)!, bytes.count) }
}

/// Interns a string cell (caches the atom in the cell).
nonisolated func justAtomFromString(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustString>) -> JustAtom {
    if s.pointee.atom != 0 { return s.pointee.atom }
    let u = justStringCellUnits(s)
    let a = withAtomTable(h) { t -> JustAtom in
        if let l = u.latin1 { return t.internLatin1(l, u.count) }
        return t.internUTF16(u.utf16.unsafelyUnwrapped, u.count)
    }
    s.pointee.atom = a
    return a
}

/// ToPropertyKey (may run JS). Returns JA.null with h.exception set on throw. Symbol keys return the symbol's atom.
nonisolated func justToPropertyKey(_ h: JustHeapPtr, _ v: JustValue) -> JustAtom {
    if v.isInt { return v.int32 >= 0 ? justAtomIntTag | UInt32(v.int32) : justAtom(h, String(v.int32)) }
    if v.isString { return justAtomFromString(h, v.strPtr) }
    if v.isSymbol { return v.symPtr.pointee.atom }
    if v.isDouble {
        let d = v.dbl
        if d >= 0, d < 2147483647, d == d.rounded(.towardZero) { return justAtomIntTag | UInt32(d) }
        return justToPropertyKeyDouble(h, d)
    }
    switch v.bits {
    case JustValue.undefined.bits: return JA.undefined
    case JustValue.null.bits: return JA.null_
    case JustValue.trueValue.bits: return JA.true_
    case JustValue.falseValue.bits: return JA.false_
    default: return justToPropertyKeySlow(h, v)
    }
}

/// Owned string or symbol value for an atom (index atoms produce their decimal string).
/// PERF-STRCAT: the immortal string cell of a string atom, BORROWED (no rc change; never freed). nil for index
/// atoms, symbols and dead atoms.
nonisolated func justAtomStringCell(_ h: JustHeapPtr, _ a: JustAtom) -> JustStrPtr? {
    if justAtomIsIndex(a) { return nil }
    return withAtomTable(h) { t -> JustStrPtr? in
        guard let e = t.entry(a), e.pointee.kind == 0 else { return nil }
        return e.pointee.cell ?? t.stringCell(h, a)
    }
}

/// PERF-FIELD-QUICK (`pushStr` in the VM loop): the cached immortal cell of string atom `a`; nil for anything
/// justAtomToValue has work to do for (index atom, symbol, dead or unknown id, cell not built yet).
@inline(__always) nonisolated func justAtomCachedCell(_ h: JustHeapPtr, _ a: JustAtom) -> UnsafeMutablePointer<JustString>? {
    withAtomTable(h) { t -> UnsafeMutablePointer<JustString>? in
        guard Int(a) < t.count, a != 0 else { return nil }          // an index atom has the top bit set: out of range
        let e = t.entries + Int(a)
        return e.pointee.kind == 0 ? e.pointee.cell : nil
    }
}

nonisolated func justAtomToValue(_ h: JustHeapPtr, _ a: JustAtom) -> JustValue {
    if justAtomIsIndex(a) { return justNewString(h, String(justAtomIndex(a))) }
    return withAtomTable(h) { t -> JustValue in
        guard let e = t.entry(a) else { return .undefined }
        if e.pointee.kind == 0 {
            let c = t.stringCell(h, a)
            c.pointee.rc &+= 1
            return .string(c)
        }
        if e.pointee.kind == justAtomDead { return .undefined }
        let s = e.pointee.sym ?? t.wellKnownCell(h, a)
        s.pointee.rc &+= 1
        return .symbol(s)
    }
}

nonisolated func justAtomKind(_ h: JustHeapPtr, _ a: JustAtom) -> JustAtomKind {
    if justAtomIsIndex(a) { return .index }
    return withAtomTable(h) { t in
        switch t.entry(a)?.pointee.kind {
        case 2: return .privateName
        case 1: return .symbol
        default: return .string
        }
    }
}

@inline(__always) nonisolated func justAtomIsIndex(_ a: JustAtom) -> Bool { a & justAtomIntTag != 0 }
@inline(__always) nonisolated func justAtomIndex(_ a: JustAtom) -> UInt32 { a & ~justAtomIntTag }

/// Index atom for i < 2^31 - 1, else the string atom of its decimal form.
nonisolated func justIndexAtom(_ h: JustHeapPtr, _ i: UInt32) -> JustAtom {
    i < 0x7FFF_FFFF ? justAtomIntTag | i : justAtom(h, String(i))
}

nonisolated func justAtomToSwiftString(_ h: JustHeapPtr, _ a: JustAtom) -> String {
    if justAtomIsIndex(a) { return String(justAtomIndex(a)) }
    return withAtomTable(h) { $0.name(a) } ?? ""
}

/// "0", "1", … "2147483646" without leading zeros: the strings that are index atoms.
nonisolated func justCanonicalIndex(_ s: String) -> UInt32? {
    let u = s.utf8
    guard let f = u.first, f >= 48, f <= 57, u.count <= 10, !(f == 48 && u.count > 1) else { return nil }
    var x: UInt64 = 0
    for c in u { guard c >= 48 && c <= 57 else { return nil }; x = x * 10 + UInt64(c - 48) }
    return x < 0x7FFF_FFFF ? UInt32(x) : nil
}

/// True for a string atom whose name is a valid custom element name (HTML §4.13.3). Computed once, at intern time.
nonisolated func justAtomIsValidCustomElementName(_ h: JustHeapPtr, _ a: JustAtom) -> Bool {
    withAtomTable(h) { (t: JustAtomTable) -> Bool in
        guard !justAtomIsIndex(a), let e = t.entry(a) else { return false }
        return e.pointee.flags & JustAtomFlags.customElement != 0
    }
}
/// Number of atom ids ever handed out (including recycled symbol ids and id 0), for `--stats`.
nonisolated func justAtomCount(_ h: JustHeapPtr) -> Int { withAtomTable(h) { $0.count } }

// MARK: - Interning handles

/// Compile-time interning handle for the lexer/compiler (PARSE-00). Engine thread only.
nonisolated struct JustAtomSink {
    var heap: JustHeapPtr
    func intern(_ utf8: UnsafeBufferPointer<UInt8>) -> JustAtom { justAtomFromUTF8(heap, utf8) }
    func intern(units16: UnsafeBufferPointer<UInt16>) -> JustAtom { justAtomFromUTF16(heap, units16) }
    func intern(latin1: UnsafeBufferPointer<UInt8>) -> JustAtom { justAtomFromLatin1(heap, latin1) }
}

/// The DOM's `JustDOMAtomSink`, interning into the engine atom table (no String on any entry point).
/// DOM atoms are engine atoms: a numeric name such as "5" is the tagged index atom, never 0.
nonisolated final class JustEngineDOMAtomSink: JustDOMAtomSink {
    unowned(unsafe) let table: JustAtomTable
    let heap: JustHeapPtr
    init(heap: JustHeapPtr) { self.heap = heap; self.table = justAtomTable(heap) }
    func atom(latin1: UnsafeBufferPointer<UInt8>) -> UInt32 { table.internLatin1(latin1.baseAddress ?? UnsafePointer(bitPattern: 1)!, latin1.count) }
    func atom(utf16: UnsafeBufferPointer<UInt16>) -> UInt32 { table.internUTF16(utf16.baseAddress ?? UnsafePointer(bitPattern: 2)!, utf16.count) }
    func atom(utf8: UnsafeBufferPointer<UInt8>) -> UInt32 { table.internUTF8(utf8.baseAddress ?? UnsafePointer(bitPattern: 1)!, utf8.count) }
    func name(of atom: UInt32) -> String? { atom == 0 ? nil : table.name(atom) }
}

/// The HTML tokenizer's `JustHTMLAtomSink` (lowercased UTF-8 name bytes).
nonisolated struct JustEngineHTMLAtomSink: JustHTMLAtomSink {
    unowned(unsafe) let table: JustAtomTable
    init(heap: JustHeapPtr) { table = justAtomTable(heap) }
    mutating func atom(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt32 { table.internUTF8(bytes, count) }
}

/// The selector parser's `JustSelectorAtomSink` (UTF-16 units).
nonisolated struct JustEngineSelectorAtomSink: JustSelectorAtomSink {
    unowned(unsafe) let table: JustAtomTable
    init(heap: JustHeapPtr) { table = justAtomTable(heap) }
    mutating func atom(_ units: UnsafeBufferPointer<UInt16>) -> UInt32 {
        table.internUTF16(units.baseAddress ?? UnsafePointer(bitPattern: 2)!, units.count)
    }
}
