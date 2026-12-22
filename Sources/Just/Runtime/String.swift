// String.swift — JUST_PORT.md §2.7 (Core v2 contract; owner: CORE-03).
// String cells: a 24-byte header with the code units inline (one allocation, D33).
//   flat  : latin1 (kind 0) or utf16 (kind 1), units at +24, `capacity` units allocated.
//   rope  : kind 2, left at +24, right at +32, flat cache at +40 (48-byte cell). `flags & wide` says some leaf is UTF-16.
//           Flattening happens once, in place of the cache slot: the rope then drops its children (left = right = nil).
// Values are immutable once visible: the only in-place mutation is the append of justConcat / JustStringBuilder
// on a flat cell whose rc == 1 (the consumed accumulator), never on an interned or immortal cell.
// String cells use malloc/free, with bounded per-heap caches for short flat cells (32-, 48- and 64-byte blocks). Heap byte accounting (CORE-11, memoryLimit): a cell allocated with a heap
// handle is charged to h.bytes and carries JustStringFlag.counted; freeing it through the heap gives the bytes back.
// A rope is charged once for its node plus the flat cache it will need (flatten has no heap handle), so the flat
// cache itself is never charged. Cells made without a heap (tables, atoms, the toUpper fast path) are uncounted.

import Foundation

nonisolated struct JustString {
    var rc: Int32
    var kind: UInt8          // 0 latin1, 1 utf16, 2 rope
    var flags: UInt8         // interned, hashValid, builder (spare capacity), indexChecked, wide (ropes)
    var depth: UInt16        // rope depth (saturating)
    var length: UInt32       // UTF-16 code units
    var hash: UInt32
    var atom: JustAtom       // cached key atom, 0 none
    var capacity: UInt32     // flat: units capacity
}
nonisolated enum JustStringKind { static let latin1: UInt8 = 0, utf16: UInt8 = 1, rope: UInt8 = 2 }
nonisolated enum JustStringFlag {
    static let interned: UInt8 = 1       // in a table / atom: immortal, never appended to
    static let hashValid: UInt8 = 2
    static let builder: UInt8 = 4        // spare capacity left by a builder or an append
    static let indexChecked: UInt8 = 8   // checked and NOT a canonical array index
    static let wide: UInt8 = 16          // rope: at least one UTF-16 leaf
    static let counted: UInt8 = 32       // charged to h.bytes (see the header)
    static let shortBlock: UInt8 = 64    // allocated in a 32-byte block suitable for per-heap reuse
    static let midBlock: UInt8 = 128     // PERF-STRING-METHODS: a 48-byte block; with shortBlock, a 64-byte block
}
/// JSC: strings are at most 2^31 - 1 units; beyond that "Out of memory" (RangeError).
nonisolated let justStringMaxLength = 0x7FFF_FFFF
/// PERF-STRINGS: string cells smaller than this (bytes) are not counted toward the cycle collector's trigger.
nonisolated let justStringCycleChargeMin = 1024
/// Results shorter than this are copied flat instead of making a rope node.
nonisolated let justRopeMinLength = 32

/// Borrowed view of a string's units; valid until `v` may be freed. Flattens ropes in place.
nonisolated struct JustCodeUnits {
    let latin1: UnsafePointer<UInt8>?
    let utf16: UnsafePointer<UInt16>?
    let count: Int
    @inline(__always) subscript(i: Int) -> UInt16 {
        if let l = latin1 { return UInt16(l[i]) }
        return utf16.unsafelyUnwrapped[i]
    }
}

typealias JustStrPtr = UnsafeMutablePointer<JustString>

@inline(__always) nonisolated func justStringData(_ s: JustStrPtr) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(s) + MemoryLayout<JustString>.stride
}

// MARK: Rope fields

@inline(__always) nonisolated func justRopeLeft(_ s: JustStrPtr) -> JustStrPtr? {
    UnsafeMutableRawPointer(s).load(fromByteOffset: 24, as: JustStrPtr?.self)
}
@inline(__always) nonisolated func justRopeRight(_ s: JustStrPtr) -> JustStrPtr? {
    UnsafeMutableRawPointer(s).load(fromByteOffset: 32, as: JustStrPtr?.self)
}
@inline(__always) nonisolated func justRopeFlat(_ s: JustStrPtr) -> JustStrPtr? {
    UnsafeMutableRawPointer(s).load(fromByteOffset: 40, as: JustStrPtr?.self)
}
@inline(__always) nonisolated private func justRopeSet(_ s: JustStrPtr, left: JustStrPtr?, right: JustStrPtr?, flat: JustStrPtr?) {
    let r = UnsafeMutableRawPointer(s)
    r.storeBytes(of: left, toByteOffset: 24, as: JustStrPtr?.self)
    r.storeBytes(of: right, toByteOffset: 32, as: JustStrPtr?.self)
    r.storeBytes(of: flat, toByteOffset: 40, as: JustStrPtr?.self)
}
/// Free-list link of a dead rope node (threaded through its hash/atom words, no allocation).
@inline(__always) nonisolated private func justDeadLink(_ s: JustStrPtr) -> JustStrPtr? {
    UnsafeMutableRawPointer(s).loadUnaligned(fromByteOffset: 12, as: JustStrPtr?.self)
}
@inline(__always) nonisolated private func justSetDeadLink(_ s: JustStrPtr, _ n: JustStrPtr?) {
    UnsafeMutableRawPointer(s).storeBytes(of: n, toByteOffset: 12, as: JustStrPtr?.self)
}

// MARK: Allocation and free

nonisolated let justRopeCellBytes = 48

/// Raw blocks only. Headers and payloads are initialized afresh before being observed by JS.
nonisolated struct JustShortStringCache {
    static let blockBytes = 32
    static let maxBlocks = 128
    var head: UnsafeMutableRawPointer?
    var count = 0

    mutating func take() -> UnsafeMutableRawPointer {
        guard let raw = head else { return malloc(Self.blockBytes)! }
        head = raw.load(as: UnsafeMutableRawPointer?.self)
        count -= 1
        return raw
    }

    mutating func recycle(_ raw: UnsafeMutableRawPointer) {
        guard count < Self.maxBlocks else { free(raw); return }
        raw.storeBytes(of: head, as: UnsafeMutableRawPointer?.self)
        head = raw
        count += 1
    }

    mutating func drain() {
        while let raw = head {
            head = raw.load(as: UnsafeMutableRawPointer?.self)
            free(raw)
        }
        count = 0
    }
}

/// PERF-STRING-METHODS: raw 48- and 64-byte blocks (flat cells of 9 to 24 and 25 to 40 payload bytes: a CSV field,
/// a line, a trimmed name, an `<li>` pushed to an array and joined). The sizes are malloc's own for those cells, so
/// a live string takes what it took before; only the freed blocks kept here are extra.
/// PERF-SHORT-STRING-POOL: each list keeps up to 256 KiB (it was 128 blocks, 14 KiB in all): a page that builds a
/// few thousand short strings, joins them and drops them (5000 per round in `template-html`) gets them all back
/// from the list on the next round instead of 5000 frees and 5000 mallocs. At most 512 KiB per heap sit here; the
/// lists are freed with the heap.
nonisolated struct JustMidStringCache {
    static let maxBytes = 256 << 10
    static let maxBlocks48 = maxBytes / 48
    static let maxBlocks64 = maxBytes / 64
    static let maxPayload = 40
    var head48: UnsafeMutableRawPointer?
    var head64: UnsafeMutableRawPointer?
    var count48 = 0
    var count64 = 0

    @inline(__always) mutating func take(big: Bool) -> UnsafeMutableRawPointer {
        if big {
            guard let raw = head64 else { return malloc(64)! }
            head64 = raw.load(as: UnsafeMutableRawPointer?.self)
            count64 -= 1
            return raw
        }
        guard let raw = head48 else { return malloc(48)! }
        head48 = raw.load(as: UnsafeMutableRawPointer?.self)
        count48 -= 1
        return raw
    }

    @inline(__always) mutating func recycle(_ raw: UnsafeMutableRawPointer, big: Bool) {
        if big {
            guard count64 < Self.maxBlocks64 else { free(raw); return }
            raw.storeBytes(of: head64, as: UnsafeMutableRawPointer?.self)
            head64 = raw
            count64 += 1
        } else {
            guard count48 < Self.maxBlocks48 else { free(raw); return }
            raw.storeBytes(of: head48, as: UnsafeMutableRawPointer?.self)
            head48 = raw
            count48 += 1
        }
    }

    mutating func drain() {
        while let raw = head48 { head48 = raw.load(as: UnsafeMutableRawPointer?.self); free(raw) }
        while let raw = head64 { head64 = raw.load(as: UnsafeMutableRawPointer?.self); free(raw) }
        count48 = 0; count64 = 0
    }
}

/// A flat cell of `n` units (uninitialised), rc 1, capacity `cap` (>= n).
nonisolated func justAllocString(_ h: JustHeapPtr, kind: UInt8, _ n: Int, capacity cap: Int = -1) -> JustStrPtr {
    let capacity = max(n, cap)
    let unitBytes = kind == JustStringKind.latin1 ? 1 : 2
    let s: JustStrPtr
    let payload = capacity &* unitBytes
    if payload <= JustMidStringCache.maxPayload, !h.pointee.useMalloc, h.pointee.memoryLimit == 0 {
        if payload <= JustShortStringCache.blockBytes - MemoryLayout<JustString>.stride {
            s = justInitializeFlat(h.pointee.shortStrings.take(), kind, n, capacity, flags: JustStringFlag.shortBlock)
        } else if payload <= 48 - MemoryLayout<JustString>.stride {
            s = justInitializeFlat(h.pointee.midStrings.take(big: false), kind, n, capacity, flags: JustStringFlag.midBlock)
        } else {
            s = justInitializeFlat(h.pointee.midStrings.take(big: true), kind, n, capacity,
                                   flags: JustStringFlag.midBlock | JustStringFlag.shortBlock)
        }
    } else {
        s = justAllocFlat(kind: kind, n, capacity: capacity)
    }
    justChargeString(h, s)
    return s
}

/// Bytes a cell accounts for: a flat cell's allocation, or a rope's node plus its future flat cache.
@inline(__always) nonisolated func justStringCellBytes(_ s: JustStrPtr) -> Int {
    let hdr = MemoryLayout<JustString>.stride
    if s.pointee.kind == JustStringKind.rope {
        return justRopeCellBytes + hdr + max(Int(s.pointee.length) * (s.pointee.flags & JustStringFlag.wide != 0 ? 2 : 1), 1)
    }
    return hdr + max(Int(s.pointee.capacity) * (s.pointee.kind == JustStringKind.latin1 ? 1 : 2), 1)
}
/// Charge a freshly made, uncounted cell to the heap and mark it counted.
@inline(__always) nonisolated func justChargeString(_ h: JustHeapPtr, _ s: JustStrPtr) {
    let b = justStringCellBytes(s)
    h.pointee.bytes &+= b
    // PERF-STRINGS: a string holds no references, so short-lived small strings (template / `+` / join churn) do not
    // push the cycle collector's allocation count: that walked the whole live object graph every few MB of string
    // temporaries. Big cells still count; a string kept alive only by cyclic garbage is still seen by the trigger's
    // net-growth test (`justMemoryUsed`, which includes h.bytes).
    if b >= justStringCycleChargeMin { h.pointee.bytesSinceCycle &+= b }
    s.pointee.flags |= JustStringFlag.counted
}
/// Free a flat cell (not a rope), returning its bytes to the heap when it was counted.
@inline(__always) nonisolated func justReleaseFlat(_ h: JustHeapPtr, _ s: JustStrPtr) {
    justReleaseStringStorage(s, h)
}

@inline(__always) private nonisolated func justReleaseStringStorage(_ s: JustStrPtr, _ h: JustHeapPtr?) {
    if let h, s.pointee.flags & JustStringFlag.counted != 0 { h.pointee.bytes &-= justStringCellBytes(s) }
    if justPoisonString(s) { return }
    let block = s.pointee.flags & (JustStringFlag.shortBlock | JustStringFlag.midBlock)
    if let h, block != 0, !h.pointee.useMalloc, h.pointee.memoryLimit == 0 {
        if block == JustStringFlag.shortBlock { h.pointee.shortStrings.recycle(UnsafeMutableRawPointer(s)) }
        else { h.pointee.midStrings.recycle(UnsafeMutableRawPointer(s), big: block != JustStringFlag.midBlock) }
    } else {
        free(s)
    }
}

nonisolated func justAllocFlat(kind: UInt8, _ n: Int, capacity cap: Int = -1) -> JustStrPtr {
    let c = cap < n ? n : cap
    let unit = kind == JustStringKind.latin1 ? 1 : 2
    let raw = malloc(MemoryLayout<JustString>.stride + max(c * unit, 1))!
    return justInitializeFlat(raw, kind, n, c, flags: 0)
}

@inline(__always) private nonisolated func justInitializeFlat(_ raw: UnsafeMutableRawPointer, _ kind: UInt8,
                                                              _ n: Int, _ c: Int, flags: UInt8) -> JustStrPtr {
    let s = raw.bindMemory(to: JustString.self, capacity: 1)
    s.initialize(to: JustString(rc: 1, kind: kind, flags: flags | (c > n ? JustStringFlag.builder : 0), depth: 0,
                                length: UInt32(truncatingIfNeeded: n), hash: 0, atom: 0, capacity: UInt32(truncatingIfNeeded: c)))
    return s
}

/// Frees a cell whose rc reached 0. Ropes release their children through a worklist (no recursion).
/// With `h`, counted cells give their bytes back.
nonisolated func justFreeStringCell(_ s: JustStrPtr, _ h: JustHeapPtr? = nil) {
    @inline(__always) func release(_ c: JustStrPtr) { justReleaseStringStorage(c, h) }
    if s.pointee.kind != JustStringKind.rope { release(s); return }
    justSetDeadLink(s, nil)
    var head: JustStrPtr? = s
    while let n = head {
        head = justDeadLink(n)
        let l = justRopeLeft(n), r = justRopeRight(n), f = justRopeFlat(n)
        release(n)
        if let c = l { c.pointee.rc &-= 1; if c.pointee.rc == 0 { if c.pointee.kind == JustStringKind.rope { justSetDeadLink(c, head); head = c } else { release(c) } } }
        if let c = r { c.pointee.rc &-= 1; if c.pointee.rc == 0 { if c.pointee.kind == JustStringKind.rope { justSetDeadLink(c, head); head = c } else { release(c) } } }
        if let c = f { c.pointee.rc &-= 1; if c.pointee.rc == 0 { release(c) } }   // the flat cache is uncounted (the rope paid)
    }
}

nonisolated func justFreeString(_ h: JustHeapPtr, _ s: JustStrPtr) { justFreeStringCell(s, h) }

@inline(__always) nonisolated private func justStrRelease(_ s: JustStrPtr) {
    s.pointee.rc &-= 1
    if s.pointee.rc == 0 { justFreeStringCell(s, justAccountingHeap()) }
}

// MARK: Flattening

/// Fills `out` (flat, length == the rope's) from the rope's leaves, right to left, with an explicit stack.
nonisolated private func justFlattenInto(_ rope: JustStrPtr, _ out: JustStrPtr) {
    let outWide = out.pointee.kind == JustStringKind.utf16
    let o8 = justStringData(out).assumingMemoryBound(to: UInt8.self)
    let o16 = justStringData(out).assumingMemoryBound(to: UInt16.self)
    var cap = 64, sp = 0
    var stack = UnsafeMutablePointer<JustStrPtr>.allocate(capacity: cap)
    defer { stack.deallocate() }
    stack[0] = rope; sp = 1
    var pos = Int(out.pointee.length)
    while sp > 0 {
        sp -= 1
        var c = stack[sp]
        if c.pointee.kind == JustStringKind.rope {
            if let f = justRopeFlat(c) { c = f } else {
                if sp + 2 > cap {
                    let ns = UnsafeMutablePointer<JustStrPtr>.allocate(capacity: cap * 2)
                    ns.moveInitialize(from: stack, count: sp)
                    stack.deallocate(); stack = ns; cap *= 2
                }
                stack[sp] = justRopeLeft(c)!; stack[sp + 1] = justRopeRight(c)!; sp += 2
                continue
            }
        }
        let n = Int(c.pointee.length)
        if n == 0 { continue }
        pos -= n
        let d = justStringData(c)
        if c.pointee.kind == JustStringKind.latin1 {
            if outWide { let s8 = d.assumingMemoryBound(to: UInt8.self); for i in 0..<n { o16[pos + i] = UInt16(s8[i]) } }
            else { memcpy(o8 + pos, d, n) }
        } else {
            memcpy(o16 + pos, d, n * 2)
        }
    }
}

@inline(never) nonisolated private func justFlatten(_ s: JustStrPtr) -> JustStrPtr {
    let wide = s.pointee.flags & JustStringFlag.wide != 0
    let out = justAllocFlat(kind: wide ? JustStringKind.utf16 : JustStringKind.latin1, Int(s.pointee.length))
    justFlattenInto(s, out)
    let l = justRopeLeft(s), r = justRopeRight(s)
    justRopeSet(s, left: nil, right: nil, flat: out)
    s.pointee.depth = 0
    if let l = l { justStrRelease(l) }
    if let r = r { justStrRelease(r) }
    return out
}

/// The flat cell holding the units (the cell itself, or a rope's flat cache, flattening on first use).
@inline(__always) nonisolated func justStringFlatCell(_ s: JustStrPtr) -> JustStrPtr {
    if s.pointee.kind != JustStringKind.rope { return s }
    return justRopeFlat(s) ?? justFlatten(s)
}

nonisolated func justStringCellUnits(_ s: JustStrPtr) -> JustCodeUnits {
    let f = justStringFlatCell(s)
    let d = justStringData(f), n = Int(f.pointee.length)
    if f.pointee.kind == JustStringKind.latin1 {
        return JustCodeUnits(latin1: UnsafePointer(d.assumingMemoryBound(to: UInt8.self)), utf16: nil, count: n)
    }
    return JustCodeUnits(latin1: nil, utf16: UnsafePointer(d.assumingMemoryBound(to: UInt16.self)), count: n)
}

nonisolated func justStringUnits(_ h: JustHeapPtr, _ v: JustValue) -> JustCodeUnits { justStringCellUnits(v.strPtr) }
/// PERF-STRING-METHODS: code unit `i` (0 <= i < length) of a string cell, without building a JustCodeUnits view.
@inline(__always) nonisolated func justStringUnitAt(_ s: JustStrPtr, _ i: Int) -> UInt16 {
    let f = justStringFlatCell(s)
    let d = justStringData(f)
    if f.pointee.kind == JustStringKind.latin1 { return UInt16(d.load(fromByteOffset: i, as: UInt8.self)) }
    return d.load(fromByteOffset: i &* 2, as: UInt16.self)
}
/// PERF-STRING-METHODS: the string of units [a, b) of `s`, whose flat view is `u` (owned). The same results as
/// justSubstring (the whole string is `s` itself, one unit is the shared character cell, UTF-16 narrows to Latin-1
/// when it can) without a second flat-cell lookup.
@inline(__always) nonisolated func justUnitsSlice(_ h: JustHeapPtr, _ s: JustValue, _ u: JustCodeUnits, _ a: Int, _ b: Int) -> JustValue {
    let n = b &- a
    if n <= 0 { return justEmptyString(h) }
    if n == u.count { return justDupped(s) }
    if let l = u.latin1 {
        if n == 1 { return justCharString(h, UInt16(l[a])) }
        let c = justAllocString(h, kind: JustStringKind.latin1, n)
        justStringData(c).copyMemory(from: l + a, byteCount: n)
        return .string(c)
    }
    return justNewStringUnitsNarrowing(h, u.utf16.unsafelyUnwrapped + a, n)
}
@inline(__always) nonisolated func justStringLength(_ v: JustValue) -> Int { Int(v.strPtr.pointee.length) }
@inline(__always) nonisolated func justStringIsRope(_ v: JustValue) -> Bool { v.strPtr.pointee.kind == JustStringKind.rope && justRopeFlat(v.strPtr) == nil }

// MARK: Constructors

nonisolated func justNewStringLatin1(_ h: JustHeapPtr, _ p: UnsafePointer<UInt8>, _ n: Int) -> JustValue {
    if n == 0 { return justEmptyString(h) }
    if n == 1 { return justCharString(h, UInt16(p[0])) }
    let c = justAllocString(h, kind: JustStringKind.latin1, n)
    justStringData(c).copyMemory(from: p, byteCount: n)
    return .string(c)
}
/// Always UTF-16 storage (use justNewStringUTF16Narrowing when the content may be Latin-1).
nonisolated func justNewStringUTF16(_ h: JustHeapPtr, _ p: UnsafePointer<UInt16>, _ n: Int) -> JustValue {
    if n == 0 { return justEmptyString(h) }
    let c = justAllocString(h, kind: JustStringKind.utf16, n)
    justStringData(c).copyMemory(from: p, byteCount: n * 2)
    return .string(c)
}
/// UTF-16 units in, Latin-1 storage out when every unit is < 256.
nonisolated func justNewStringUnitsNarrowing(_ h: JustHeapPtr, _ p: UnsafePointer<UInt16>, _ n: Int) -> JustValue {
    var i = 0
    while i < n && p[i] < 256 { i += 1 }
    if i < n { return justNewStringUTF16(h, p, n) }
    if n == 0 { return justEmptyString(h) }
    if n == 1 { return justCharString(h, p[0]) }
    let c = justAllocString(h, kind: JustStringKind.latin1, n)
    let d = justStringData(c).assumingMemoryBound(to: UInt8.self)
    for k in 0..<n { d[k] = UInt8(truncatingIfNeeded: p[k]) }
    return .string(c)
}
nonisolated func justNewStringASCII(_ h: JustHeapPtr, _ s: StaticString) -> JustValue {
    s.withUTF8Buffer { justNewStringLatin1(h, $0.baseAddress ?? UnsafePointer(bitPattern: 1)!, $0.count) }
}

// MARK: UTF-8 (WTF-8) in and out

/// Decodes one scalar at p[i]; WTF-8 surrogates (ED A0..BF xx) decode to the lone surrogate, bad bytes to U+FFFD (1 byte).
@inline(__always) nonisolated func justUTF8Decode(_ p: UnsafePointer<UInt8>, _ i: Int, _ n: Int, _ cp: inout UInt32) -> Int {
    let b0 = UInt32(p[i])
    if b0 < 0x80 { cp = b0; return 1 }
    @inline(__always) func cont(_ k: Int) -> UInt32? { i + k < n && p[i + k] & 0xC0 == 0x80 ? UInt32(p[i + k] & 0x3F) : nil }
    if b0 >= 0xC2 && b0 < 0xE0, let c1 = cont(1) { cp = ((b0 & 0x1F) << 6) | c1; return 2 }
    if b0 >= 0xE0 && b0 < 0xF0, let c1 = cont(1), let c2 = cont(2) {
        let v = ((b0 & 0x0F) << 12) | (c1 << 6) | c2
        if v >= 0x800 { cp = v; return 3 }
    }
    if b0 >= 0xF0 && b0 < 0xF5, let c1 = cont(1), let c2 = cont(2), let c3 = cont(3) {
        let v = ((b0 & 0x07) << 18) | (c1 << 12) | (c2 << 6) | c3
        if v >= 0x10000 && v <= 0x10FFFF { cp = v; return 4 }
    }
    cp = 0xFFFD; return 1
}

nonisolated func justNewStringUTF8(_ h: JustHeapPtr, _ p: UnsafePointer<UInt8>, _ n: Int) -> JustValue {
    // Pass 1: ASCII?
    var i = 0
    while i < n && p[i] < 0x80 { i += 1 }
    if i == n { return justNewStringLatin1(h, p, n) }
    // Pass 2: count units and detect wideness.
    var units = i, wide = false, cp: UInt32 = 0
    var j = i
    while j < n {
        j += justUTF8Decode(p, j, n, &cp)
        if cp >= 0x10000 { units += 2; wide = true } else { units += 1; if cp >= 256 { wide = true } }
    }
    let c = justAllocString(h, kind: wide ? JustStringKind.utf16 : JustStringKind.latin1, units)
    let d = justStringData(c)
    let d8 = d.assumingMemoryBound(to: UInt8.self), d16 = d.assumingMemoryBound(to: UInt16.self)
    var o = 0
    j = 0
    while j < n {
        j += justUTF8Decode(p, j, n, &cp)
        if !wide { d8[o] = UInt8(truncatingIfNeeded: cp); o += 1 }
        else if cp >= 0x10000 {
            let v = cp - 0x10000
            d16[o] = UInt16(0xD800 + (v >> 10)); d16[o + 1] = UInt16(0xDC00 + (v & 0x3FF)); o += 2
        } else { d16[o] = UInt16(cp); o += 1 }
    }
    if units == 1 { let u = wide ? d16[0] : UInt16(d8[0]); justReleaseFlat(h, c); return justCharString(h, u) }
    return .string(c)
}

/// UTF-8 → Latin-1 fast path.
nonisolated func justNewString(_ h: JustHeapPtr, _ s: String) -> JustValue {
    var s = s
    return s.withUTF8 { $0.baseAddress == nil ? justEmptyString(h) : justNewStringUTF8(h, $0.baseAddress!, $0.count) }
}

/// UTF-8 or WTF-8 length of the units (a lone surrogate occupies three bytes either way).
nonisolated func justStringUTF8Length(_ s: JustStrPtr) -> Int {
    let u = justStringCellUnits(s)
    if let l = u.latin1 { var n = u.count; for i in 0..<u.count where l[i] >= 0x80 { n += 1 }; return n }
    let w = u.utf16.unsafelyUnwrapped
    var n = 0, i = 0
    while i < u.count {
        let c = w[i]
        if c < 0x80 { n += 1 } else if c < 0x800 { n += 2 }
        else if c >= 0xD800 && c < 0xDC00 && i + 1 < u.count && w[i + 1] >= 0xDC00 && w[i + 1] < 0xE000 { n += 4; i += 1 }
        else { n += 3 }
        i += 1
    }
    return n
}
/// Writes UTF-8 into `out` (capacity >= justStringUTF8Length). Internal JS source uses WTF-8 to preserve
/// lone surrogates. The default external UTF-8 path replaces lone surrogates with U+FFFD.
nonisolated func justStringWriteUTF8(_ s: JustStrPtr, into out: UnsafeMutablePointer<UInt8>,
                                    preservingSurrogates: Bool = false) -> Int {
    let u = justStringCellUnits(s)
    var o = 0
    if let l = u.latin1 {
        for i in 0..<u.count {
            let c = l[i]
            if c < 0x80 { out[o] = c; o += 1 } else { out[o] = 0xC0 | (c >> 6); out[o + 1] = 0x80 | (c & 0x3F); o += 2 }
        }
        return o
    }
    let w = u.utf16.unsafelyUnwrapped
    var i = 0
    while i < u.count {
        var c = UInt32(w[i])
        if c >= 0xD800 && c < 0xE000 {
            if c < 0xDC00 && i + 1 < u.count && w[i + 1] >= 0xDC00 && w[i + 1] < 0xE000 {
                c = 0x10000 + ((c - 0xD800) << 10) + (UInt32(w[i + 1]) - 0xDC00); i += 1
            } else if !preservingSurrogates { c = 0xFFFD }
        }
        if c < 0x80 { out[o] = UInt8(c); o += 1 }
        else if c < 0x800 { out[o] = UInt8(0xC0 | (c >> 6)); out[o + 1] = UInt8(0x80 | (c & 0x3F)); o += 2 }
        else if c < 0x10000 { out[o] = UInt8(0xE0 | (c >> 12)); out[o + 1] = UInt8(0x80 | ((c >> 6) & 0x3F)); out[o + 2] = UInt8(0x80 | (c & 0x3F)); o += 3 }
        else { out[o] = UInt8(0xF0 | (c >> 18)); out[o + 1] = UInt8(0x80 | ((c >> 12) & 0x3F)); out[o + 2] = UInt8(0x80 | ((c >> 6) & 0x3F)); out[o + 3] = UInt8(0x80 | (c & 0x3F)); o += 4 }
        i += 1
    }
    return o
}

/// ECMAScript source can contain every UTF-16 code unit. Encode it without a Swift String round trip.
nonisolated func justStringSourceBytes(_ s: JustStrPtr) -> [UInt8] {
    let length = justStringUTF8Length(s)
    guard length != 0 else { return [] }
    return Array(unsafeUninitializedCapacity: length) { buffer, count in
        count = justStringWriteUTF8(s, into: buffer.baseAddress!, preservingSurrogates: true)
    }
}

nonisolated func justStringCellToSwift(_ s: JustStrPtr) -> String {
    let u = justStringCellUnits(s)
    if u.count == 0 { return "" }
    if let l = u.latin1 {
        var ascii = true
        for i in 0..<u.count where l[i] >= 0x80 { ascii = false; break }
        if ascii { return String(decoding: UnsafeBufferPointer(start: l, count: u.count), as: UTF8.self) }
        return String(unsafeUninitializedCapacity: u.count * 2) { buf in
            var o = 0
            for i in 0..<u.count {
                let c = l[i]
                if c < 0x80 { buf[o] = c; o += 1 } else { buf[o] = 0xC0 | (c >> 6); buf[o + 1] = 0x80 | (c & 0x3F); o += 2 }
            }
            return o
        }
    }
    return String(decoding: UnsafeBufferPointer(start: u.utf16, count: u.count), as: UTF16.self)
}

// MARK: Concat, substring

/// Consumes a and b; returns a rope, an in-place append, or a flat copy. RangeError "Out of memory" past 2^31 - 1 units.
/// BOTH operands are consumed on EVERY path, including when the result is `.exception` (length overflow, memoryLimit):
/// the caller must not free or reuse a or b afterwards.
nonisolated func justConcat(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue {
    let pa = a.strPtr, pb = b.strPtr
    let la = Int(pa.pointee.length), lb = Int(pb.pointee.length)
    if lb == 0 { justFree(h, b); return a }
    if la == 0 { justFree(h, a); return b }
    let n = la + lb
    if n > justStringMaxLength {
        justFree(h, a); justFree(h, b)
        return justThrow(h, .rangeError, "Out of memory")
    }
    if h.pointee.memoryLimit != 0 && !justMemoryFits(h, n) {     // memoryLimit: terminate instead of growing past it
        justFree(h, a); justFree(h, b)
        return justThrowOutOfMemory(h)
    }
    // b's flat form if it already has one (a rope b is never flattened just to be appended).
    let fb: JustStrPtr? = pb.pointee.kind != JustStringKind.rope ? pb : justRopeFlat(pb)
    if let fb = fb {
        let ka = pa.pointee.kind
        if ka != JustStringKind.rope && pa.pointee.rc == 1 && pa.pointee.flags & JustStringFlag.interned == 0 {
            // In-place append into the consumed accumulator (grows geometrically).
            let r = justAppendInPlace(h, pa, fb, n)
            justFree(h, b)
            return .string(r)
        }
        if n < justRopeMinLength {
            let r = justFlatCopyConcat(h, justStringFlatCell(pa), fb, n)
            justFree(h, a); justFree(h, b)
            return .string(r)
        }
    }
    let rope = malloc(justRopeCellBytes)!.bindMemory(to: JustString.self, capacity: 1)
    var f: UInt8 = 0
    if pa.pointee.kind == JustStringKind.utf16 || (pa.pointee.kind == JustStringKind.rope && pa.pointee.flags & JustStringFlag.wide != 0) { f |= JustStringFlag.wide }
    if pb.pointee.kind == JustStringKind.utf16 || (pb.pointee.kind == JustStringKind.rope && pb.pointee.flags & JustStringFlag.wide != 0) { f |= JustStringFlag.wide }
    let d = Int(max(pa.pointee.kind == JustStringKind.rope ? pa.pointee.depth : 0, pb.pointee.kind == JustStringKind.rope ? pb.pointee.depth : 0))
    rope.initialize(to: JustString(rc: 1, kind: JustStringKind.rope, flags: f, depth: UInt16(min(d + 1, 0xFFFF)),
                                   length: UInt32(n), hash: 0, atom: 0, capacity: 0))
    justRopeSet(rope, left: pa, right: pb, flat: nil)
    justChargeString(h, rope)
    return .string(rope)
}

nonisolated func justFlatCopyConcat(_ h: JustHeapPtr, _ a: JustStrPtr, _ b: JustStrPtr, _ n: Int) -> JustStrPtr {
    let la = Int(a.pointee.length), lb = Int(b.pointee.length)
    let wide = a.pointee.kind == JustStringKind.utf16 || b.pointee.kind == JustStringKind.utf16
    let c = justAllocString(h, kind: wide ? JustStringKind.utf16 : JustStringKind.latin1, n)
    justCopyUnits(into: c, at: 0, from: a, la)
    justCopyUnits(into: c, at: la, from: b, lb)
    return c
}

/// Copies `n` units of flat `src` into flat `dst` at unit offset `at` (widening Latin-1 into UTF-16). dst must not be narrower than src.
@inline(__always) nonisolated func justCopyUnits(into dst: JustStrPtr, at: Int, from src: JustStrPtr, _ n: Int) {
    let d = justStringData(dst), s = justStringData(src)
    if dst.pointee.kind == JustStringKind.latin1 { memcpy(d + at, s, n); return }
    let d16 = d.assumingMemoryBound(to: UInt16.self) + at
    if src.pointee.kind == JustStringKind.latin1 {
        let s8 = s.assumingMemoryBound(to: UInt8.self)
        for i in 0..<n { d16[i] = UInt16(s8[i]) }
    } else { memcpy(d16, s, n * 2) }
}

/// Appends flat `b` to the uniquely-owned flat cell `a` (rc == 1); returns the (possibly moved) cell. `n` = new length.
nonisolated private func justAppendInPlace(_ h: JustHeapPtr, _ a: JustStrPtr, _ b: JustStrPtr, _ n: Int) -> JustStrPtr {
    let la = Int(a.pointee.length), lb = n - la
    let needWide = b.pointee.kind == JustStringKind.utf16 && a.pointee.kind == JustStringKind.latin1
    if !needWide && n <= Int(a.pointee.capacity) {
        justCopyUnits(into: a, at: la, from: b, lb)
        a.pointee.length = UInt32(n)
        a.pointee.flags &= ~(JustStringFlag.hashValid | JustStringFlag.indexChecked)
        a.pointee.atom = 0
        return a
    }
    let kind = (needWide || a.pointee.kind == JustStringKind.utf16) ? JustStringKind.utf16 : JustStringKind.latin1
    var cap = n <= 32 ? n : min(n + n / 2, justStringMaxLength)
    if n <= JustMidStringCache.maxPayload, n > 8, kind == JustStringKind.latin1, h.pointee.memoryLimit == 0 {
        cap = n <= 24 ? 24 : JustMidStringCache.maxPayload         // PERF-APPEND-VALUE: all of the 48- / 64-byte block
    }
    let c = justAllocString(h, kind: kind, n, capacity: cap)
    justCopyUnits(into: c, at: 0, from: a, la)
    justCopyUnits(into: c, at: la, from: b, lb)
    justReleaseFlat(h, a)
    return c
}

nonisolated func justSubstring(_ h: JustHeapPtr, _ s: JustValue, _ start: Int, _ end: Int) -> JustValue {
    let p = s.strPtr
    let n = end - start
    if n <= 0 { return justEmptyString(h) }
    if start == 0 && n == Int(p.pointee.length) { return justDupped(s) }
    let u = justStringCellUnits(p)
    if let l = u.latin1 { return justNewStringLatin1(h, l + start, n) }
    return justNewStringUnitsNarrowing(h, u.utf16! + start, n)
}

// MARK: Equality, order, hash

nonisolated func justStringEqualsCells(_ a: JustStrPtr, _ b: JustStrPtr) -> Bool {
    if a == b { return true }
    guard a.pointee.length == b.pointee.length else { return false }
    // PERF-SPREAD: interned cells (atom cached) are equal exactly when their atoms are.
    let aa = a.pointee.atom, ab = b.pointee.atom
    if aa != 0 && ab != 0 { return aa == ab }
    if a.pointee.flags & b.pointee.flags & JustStringFlag.hashValid != 0 && a.pointee.hash != b.pointee.hash { return false }
    let ua = justStringCellUnits(a), ub = justStringCellUnits(b)
    if let la = ua.latin1 {
        if let lb = ub.latin1 { return memcmp(la, lb, ua.count) == 0 }
        let wb = ub.utf16.unsafelyUnwrapped
        for i in 0..<ua.count where UInt16(la[i]) != wb[i] { return false }
        return true
    }
    let wa = ua.utf16.unsafelyUnwrapped
    if let lb = ub.latin1 { for i in 0..<ua.count where wa[i] != UInt16(lb[i]) { return false }; return true }
    return memcmp(wa, ub.utf16!, ua.count * 2) == 0
}
nonisolated func justStringEquals(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> Bool { justStringEqualsCells(a.strPtr, b.strPtr) }

/// Equality with a Latin-1/ASCII buffer.
nonisolated func justStringEqualsLatin1(_ v: JustValue, _ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
    let u = justStringCellUnits(v.strPtr)
    guard u.count == n else { return false }
    if let l = u.latin1 { return memcmp(l, p, n) == 0 }
    let w = u.utf16.unsafelyUnwrapped
    for i in 0..<n where w[i] != UInt16(p[i]) { return false }
    return true
}
nonisolated func justStringEqualsASCII(_ v: JustValue, _ s: StaticString) -> Bool {
    s.withUTF8Buffer { justStringEqualsLatin1(v, $0.baseAddress ?? UnsafePointer(bitPattern: 1)!, $0.count) }
}

/// code-unit order
nonisolated func justStringCompare(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> Int32 {
    let ua = justStringCellUnits(a.strPtr), ub = justStringCellUnits(b.strPtr)
    let n = min(ua.count, ub.count)
    if let la = ua.latin1, let lb = ub.latin1 {
        let r = memcmp(la, lb, n)
        if r != 0 { return r < 0 ? -1 : 1 }
    } else {
        for i in 0..<n where ua[i] != ub[i] { return ua[i] < ub[i] ? -1 : 1 }
    }
    return ua.count == ub.count ? 0 : (ua.count < ub.count ? -1 : 1)
}

/// FNV-1a over code units; Latin-1 and UTF-16 spellings of the same text hash equal.
nonisolated func justHashLatin1(_ p: UnsafePointer<UInt8>, _ n: Int) -> UInt32 {
    var x: UInt32 = 2166136261
    for i in 0..<n { x = (x ^ UInt32(p[i])) &* 16777619 }
    return x
}
nonisolated func justHashUTF16(_ p: UnsafePointer<UInt16>, _ n: Int) -> UInt32 {
    var x: UInt32 = 2166136261
    for i in 0..<n { x = (x ^ UInt32(p[i])) &* 16777619 }
    return x
}
nonisolated func justStringCellHash(_ c: JustStrPtr) -> UInt32 {
    if c.pointee.flags & JustStringFlag.hashValid != 0 { return c.pointee.hash }
    let u = justStringCellUnits(c)
    let x = u.latin1 != nil ? justHashLatin1(u.latin1!, u.count) : justHashUTF16(u.utf16!, u.count)
    c.pointee.hash = x; c.pointee.flags |= JustStringFlag.hashValid
    return x
}
nonisolated func justStringHash(_ h: JustHeapPtr, _ s: JustValue) -> UInt32 { justStringCellHash(s.strPtr) }

/// Canonical array index (0 ... 2^32 - 2, no leading zeros) of the string, if it is one. Caches the negative answer.
nonisolated func justStringArrayIndex(_ v: JustValue) -> UInt32? {
    let c = v.strPtr
    let n = Int(c.pointee.length)
    if n == 0 || n > 10 || c.pointee.flags & JustStringFlag.indexChecked != 0 { return nil }
    let u = justStringCellUnits(c)
    let d0 = u[0]
    var ok = d0 >= 0x30 && d0 <= 0x39 && (n == 1 || d0 != 0x30)
    var x: UInt64 = 0
    if ok { for i in 0..<n { let d = u[i]; if d < 0x30 || d > 0x39 { ok = false; break }; x = x * 10 + UInt64(d - 0x30) } }
    if ok && x < 0xFFFF_FFFF { return UInt32(x) }
    c.pointee.flags |= JustStringFlag.indexChecked
    return nil
}

// MARK: Host boundary

/// Host boundary only (DOM attribute output, console, SDK). Runs ToString; nil = exception pending.
nonisolated func justToSwiftString(_ h: JustHeapPtr, _ v: JustValue) -> String? {
    if v.isString { return justStringCellToSwift(v.strPtr) }
    let s = justToString(h, v)
    if s.isException { return nil }
    defer { justFree(h, s) }
    return justStringCellToSwift(s.strPtr)
}

// MARK: Case mapping and normalization (over Sources/Just/Unicode; BLT-18 calls these)

/// String.prototype.toLowerCase / toUpperCase (locale-independent, full mapping). Owned; returns the argument (dup'd) when unchanged.
nonisolated func justStringCaseMap(_ h: JustHeapPtr, _ v: JustValue, upper: Bool) -> JustValue {
    let u = justStringCellUnits(v.strPtr)
    let n = u.count
    if let l = u.latin1 {
        // Latin-1 fast path: only ASCII letters, the 0xC0-0xFE letters and (upper) 0xDF, 0xFF, 0xB5 can change.
        var change = false
        var needSlow = false
        for i in 0..<n {
            let c = l[i]
            if upper {
                if (c >= 0x61 && c <= 0x7A) || (c >= 0xE0 && c != 0xF7) { change = true; if c == 0xFF { needSlow = true } }
                if c == 0xDF || c == 0xB5 { change = true; needSlow = true }
            } else if (c >= 0x41 && c <= 0x5A) || (c >= 0xC0 && c <= 0xDE && c != 0xD7) { change = true }
        }
        if !change { return justDupped(v) }
        if !needSlow {
            let r = justAllocFlat(kind: JustStringKind.latin1, n)
            let d = justStringData(r).assumingMemoryBound(to: UInt8.self)
            for i in 0..<n {
                let c = l[i]
                if upper { d[i] = ((c >= 0x61 && c <= 0x7A) || (c >= 0xE0 && c <= 0xFE && c != 0xF7)) ? c &- 0x20 : c }
                else { d[i] = ((c >= 0x41 && c <= 0x5A) || (c >= 0xC0 && c <= 0xDE && c != 0xD7)) ? c &+ 0x20 : c }
            }
            return .string(r)
        }
    }
    var src = [UInt16](repeating: 0, count: n)
    for i in 0..<n { src[i] = u[i] }
    var out: [UInt16] = []
    src.withUnsafeBufferPointer { b in
        if upper { JustUnicode.toUpperCase(b, into: &out) } else { JustUnicode.toLowerCase(b, into: &out) }
    }
    if out.count == n && out == src { return justDupped(v) }
    return out.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
}

/// String.prototype.normalize. Owned; the argument (dup'd) when already normalized by the cheap tests.
nonisolated func justStringNormalize(_ h: JustHeapPtr, _ v: JustValue, form: JustNormalizationForm) -> JustValue {
    let u = justStringCellUnits(v.strPtr)
    let n = u.count
    if let l = u.latin1 {
        // ASCII is stable in every form; all of Latin-1 is NFC-stable.
        var lim: UInt8 = form == .nfc ? 0xFF : 0x7F
        if form == .nfd || form == .nfkd { lim = 0x7F }
        var ok = true
        for i in 0..<n where l[i] > lim { ok = false; break }
        if ok { return justDupped(v) }
    }
    var src = [UInt16](repeating: 0, count: n)
    for i in 0..<n { src[i] = u[i] }
    var out: [UInt16] = []
    src.withUnsafeBufferPointer { JustUnicode.normalize($0, form: form, into: &out) }
    if out == src { return justDupped(v) }
    return out.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
}
