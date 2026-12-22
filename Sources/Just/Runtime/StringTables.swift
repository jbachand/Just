// StringTables.swift — JUST_PORT.md §2.9 `h.strings` (CORE-03): the per-heap shared string tables.
// Immortal cells (rc = justImmortalRC, flags.interned): the empty string, the 256 one-unit Latin-1 strings, the typeof results,
// and the small-integer strings. Entries are created on first use. The 64-byte block at `h.strings` holds one word:
// the pointer to the table record. `justStringTablesDestroy(h)` must run before `free(h.pointee.strings)` in justHeapDestroy
// (CORE-11) to give the record back; the cells themselves are immortal and are released there too.

import Foundation

nonisolated let justSmallIntStringCount = 1024

nonisolated struct JustStringTables {
    var empty: JustStrPtr?
    var chars: UnsafeMutablePointer<JustStrPtr?>       // [256]
    var typeofs: UnsafeMutablePointer<JustStrPtr?>     // [8]: see JustTypeof
    var ints: UnsafeMutablePointer<JustStrPtr?>        // [justSmallIntStringCount]
}
nonisolated let justTypeofNames: [StaticString] = ["undefined", "object", "boolean", "number", "string", "function", "symbol", "bigint"]

@inline(never) nonisolated private func justStringTablesCreate(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustStringTables> {
    func zeroed(_ n: Int) -> UnsafeMutablePointer<JustStrPtr?> {
        let p = UnsafeMutablePointer<JustStrPtr?>.allocate(capacity: n); p.initialize(repeating: nil, count: n); return p
    }
    let t = UnsafeMutablePointer<JustStringTables>.allocate(capacity: 1)
    t.initialize(to: JustStringTables(empty: nil, chars: zeroed(256), typeofs: zeroed(8), ints: zeroed(justSmallIntStringCount)))
    h.pointee.strings.storeBytes(of: t, as: UnsafeMutablePointer<JustStringTables>?.self)
    return t
}

@inline(__always) nonisolated func justStringTables(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustStringTables> {
    if let t = h.pointee.strings.load(as: UnsafeMutablePointer<JustStringTables>?.self) { return t }
    return justStringTablesCreate(h)
}

nonisolated func justStringTablesDestroy(_ h: JustHeapPtr) {
    guard let t = h.pointee.strings.load(as: UnsafeMutablePointer<JustStringTables>?.self) else { return }
    if let e = t.pointee.empty { free(e) }
    for i in 0..<256 { if let c = t.pointee.chars[i] { free(c) } }
    for i in 0..<8 { if let c = t.pointee.typeofs[i] { free(c) } }
    for i in 0..<justSmallIntStringCount { if let c = t.pointee.ints[i] { free(c) } }
    t.pointee.chars.deallocate(); t.pointee.typeofs.deallocate(); t.pointee.ints.deallocate()
    t.deallocate()
    h.pointee.strings.storeBytes(of: nil, as: UnsafeMutablePointer<JustStringTables>?.self)
}

/// An immortal Latin-1 cell.
nonisolated private func justImmortalLatin1(_ p: UnsafePointer<UInt8>, _ n: Int) -> JustStrPtr {
    let c = justAllocFlat(kind: JustStringKind.latin1, n)
    if n > 0 { justStringData(c).copyMemory(from: p, byteCount: n) }
    c.pointee.rc = justImmortalRC
    c.pointee.flags |= JustStringFlag.interned
    return c
}

/// "" (owned: dup'd immortal)
nonisolated func justEmptyString(_ h: JustHeapPtr) -> JustValue {
    let t = justStringTables(h)
    if let e = t.pointee.empty { return justDupped(.string(e)) }
    var z: UInt8 = 0
    let e = justImmortalLatin1(&z, 0)
    t.pointee.empty = e
    return justDupped(.string(e))
}

/// The one-unit string for `u` (owned). < 256: shared immortal Latin-1 cell.
/// PERF-STRING-METHODS: a cell already in the table is returned inline (charAt, `s[i]`, fromCharCode, split('')).
@inline(__always) nonisolated func justCharString(_ h: JustHeapPtr, _ u: UInt16) -> JustValue {
    if u < 256, let t = h.pointee.strings.load(as: UnsafeMutablePointer<JustStringTables>?.self), let c = t.pointee.chars[Int(u)] {
        return justDupped(.string(c))
    }
    return justCharStringSlow(h, u)
}
@inline(never) nonisolated func justCharStringSlow(_ h: JustHeapPtr, _ u: UInt16) -> JustValue {
    if u < 256 {
        let t = justStringTables(h)
        if let c = t.pointee.chars[Int(u)] { return justDupped(.string(c)) }
        var b = UInt8(u)
        let c = justImmortalLatin1(&b, 1)
        t.pointee.chars[Int(u)] = c
        return justDupped(.string(c))
    }
    let c = justAllocFlat(kind: JustStringKind.utf16, 1)
    justStringData(c).assumingMemoryBound(to: UInt16.self)[0] = u
    return .string(c)
}

/// The string of a code point (owned): one unit, or a surrogate pair.
nonisolated func justCodePointString(_ h: JustHeapPtr, _ cp: UInt32) -> JustValue {
    if cp < 0x10000 { return justCharString(h, UInt16(cp)) }
    let c = justAllocFlat(kind: JustStringKind.utf16, 2)
    let d = justStringData(c).assumingMemoryBound(to: UInt16.self)
    let v = cp - 0x10000
    d[0] = UInt16(0xD800 + (v >> 10)); d[1] = UInt16(0xDC00 + (v & 0x3FF))
    return .string(c)
}

/// typeof result, interned, owned.
nonisolated func justTypeofString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    justTypeofString(h, justTypeofKind(h, v))
}
nonisolated func justTypeofString(_ h: JustHeapPtr, _ k: JustTypeof) -> JustValue {
    let t = justStringTables(h)
    if let c = t.pointee.typeofs[Int(k.rawValue)] { return justDupped(.string(c)) }
    let c = justTypeofNames[Int(k.rawValue)].withUTF8Buffer { justImmortalLatin1($0.baseAddress!, $0.count) }
    c.pointee.atom = justTypeofNames[Int(k.rawValue)].withUTF8Buffer { justAtomFromLatin1(h, $0) }   // PERF-SPREAD: atom equality
    t.pointee.typeofs[Int(k.rawValue)] = c
    return justDupped(.string(c))
}

// MARK: Numbers to strings

/// Decimal digits of an integer into `buf` (capacity >= 12); returns the count.
@inline(__always) nonisolated func justWriteInt32(_ i: Int32, _ buf: UnsafeMutablePointer<UInt8>) -> Int {
    var u = i < 0 ? UInt32(bitPattern: 0 &- i) : UInt32(i)
    var o = 0
    if i < 0 { buf[0] = 0x2D; o = 1 }
    // The digit count first, then two digits a step from the end (no scratch buffer, no reversing copy).
    var n = 1
    if u >= 10 {
        n = u < 100 ? 2 : u < 1000 ? 3 : u < 10000 ? 4 : u < 100_000 ? 5 : u < 1_000_000 ? 6
            : u < 10_000_000 ? 7 : u < 100_000_000 ? 8 : u < 1_000_000_000 ? 9 : 10
    }
    let pairs = justDigitPairs.utf8Start
    var k = o + n
    while u >= 100 {
        let r = Int(u % 100)
        u /= 100
        k -= 2
        buf[k] = pairs[2 * r]; buf[k + 1] = pairs[2 * r + 1]
    }
    if u >= 10 { buf[k - 2] = pairs[2 * Int(u)]; buf[k - 1] = pairs[2 * Int(u) + 1] }
    else { buf[k - 1] = UInt8(0x30 + u) }
    return o + n
}
/// "00" "01" … "99".
nonisolated let justDigitPairs: StaticString = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"

/// small-int cache (0 ..< 1024), else formatted. Owned.
nonisolated func justIntString(_ h: JustHeapPtr, _ i: Int32) -> JustValue {
    if i >= 0 && i < Int32(justSmallIntStringCount) {
        let t = justStringTables(h)
        if let c = t.pointee.ints[Int(i)] { return justDupped(.string(c)) }
        var b: (UInt64, UInt64) = (0, 0)
        let c = withUnsafeMutableBytes(of: &b) { raw -> JustStrPtr in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            return justImmortalLatin1(p, justWriteInt32(i, p))
        }
        t.pointee.ints[Int(i)] = c
        return justDupped(.string(c))
    }
    var b: (UInt64, UInt64) = (0, 0)
    return withUnsafeMutableBytes(of: &b) { raw -> JustValue in
        let p = raw.bindMemory(to: UInt8.self).baseAddress!
        return justNewStringLatin1(h, p, justWriteInt32(i, p))
    }
}

/// ES Number::toString(10) as a string value (owned): int fast path, shortest round-trip digits via JustDtoa.
nonisolated func justNumberString(_ h: JustHeapPtr, _ d: Double) -> JustValue {
    if let i = Int32(exactly: d), !(d == 0 && d.sign == .minus) { return justIntString(h, i) }
    var b: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0)      // 48 bytes
    return withUnsafeMutableBytes(of: &b) { raw -> JustValue in
        let p = raw.bindMemory(to: UInt8.self).baseAddress!
        return justNewStringLatin1(h, p, JustDtoa.numberToString(d, into: p))
    }
}
nonisolated func justNumberString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    v.isInt ? justIntString(h, v.int32) : justNumberString(h, v.dbl)
}
