// Elements.swift — JUST_PORT.md D10 / §2.3 (CORE-16): indexed element storage of Array, Arguments and mapped
// Arguments objects. Dense storage with holes, length, dictionary elements, mapped-arguments slots.
//
// Layout (the frozen words of JustObject, see Object.swift):
//   a    = elements pointer (JustValue*), or JustDictElements* when JustObjFlags.dictElements is set
//   b    = bits 0-31 count (initialised dense prefix) | bits 32-60 capacity | bit 61 length read-only | bits 62-63 kind
//   u32  = length (Array: the real length, count <= length; Arguments: an informational bound, not magic)
//
// Dense mode holds ONLY default-attribute data elements (writable, enumerable, configurable): indices
// >= count and `.uninitialized` entries are holes. Anything else (an accessor, a non-default attribute, freeze/seal, a
// write far past the end) converts the object to dictionary elements (hashed, ascending-sorted at ownKeys);
// dictionary mode never converts back. In dictionary mode the low 32 bits of `b` are zero, so the inline
// `i < count` fast tests miss and the caller falls to the slow path.
//
// Element KINDS (V8-style, but the bit layout never changes, so a kind is a promise, not a representation):
//   ints    every initialised element is an int32 value (the state of a new array)
//   numbers every element is an int32 or a double
//   values  anything (cells, holes)
// Kinds only move up (ints -> numbers -> values) on the store that breaks the promise: one compare on the write path,
// none on the read path. Free and trace skip the per-element scan for ints/numbers; Builtins use the kind to pick
// number loops (sum, sort, indexOf) with no per-element tag test.
//
// Mapped arguments (class mappedArguments): the dense block carries one hidden header word before element 0 (the
// mapped-slot table, JustMapRefs); element i < table.count with a non-nil ref reads and writes the closure
// variable. The element itself is a synced shadow copy used when the mapping is cut. dictionary mode keeps the
// table in JustDictElements.refs.
//
// Ownership: values in elements are owned by the array (+1 each); every function says "consumed"/"borrowed".
// No Swift Array/class/closure on any path; allocation goes through the heap size classes (justAlloc).

import Foundation

// MARK: - Layout helpers

nonisolated enum JustElemKind {
    static let ints: UInt64 = 0, numbers: UInt64 = 1, values: UInt64 = 2
}
nonisolated let justElemLenROBit: UInt64 = 1 << 61
nonisolated let justElemMaxCap = (1 << 29) - 1
nonisolated private let elemHighMask: UInt64 = 0xE000_0000_0000_0000   // lenRO | kind

@inline(__always) nonisolated func justElemCount(_ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(truncatingIfNeeded: o.pointee.b)
}
@inline(__always) nonisolated func justElemCap(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    Int((o.pointee.b >> 32) & 0x1FFF_FFFF)
}
@inline(__always) nonisolated func justElemKind(_ o: UnsafeMutablePointer<JustObject>) -> UInt64 { o.pointee.b >> 62 }
@inline(__always) nonisolated func justElemPtr(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustValue>? {
    UnsafeMutablePointer<JustValue>(bitPattern: UInt(o.pointee.a))
}
@inline(__always) nonisolated func justElemIsDict(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.flags & JustObjFlags.dictElements != 0
}
@inline(__always) nonisolated func justElemLengthReadOnly(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.b & justElemLenROBit != 0
}
@inline(__always) nonisolated private func setCountCap(_ o: UnsafeMutablePointer<JustObject>, _ count: Int, _ cap: Int) {
    o.pointee.b = (o.pointee.b & elemHighMask) | (UInt64(cap) << 32) | UInt64(count)
}
@inline(__always) nonisolated private func setCount(_ o: UnsafeMutablePointer<JustObject>, _ count: Int) {
    o.pointee.b = (o.pointee.b & ~0xFFFF_FFFF) | UInt64(count)
}
/// Kind a stored value requires: int32 -> 0, double -> 1, anything else (cells, hole) -> 2.
@inline(__always) nonisolated func justElemKindFor(_ v: JustValue) -> UInt64 {
    let t = v.tag
    return t == JustValue.tagInt ? 0 : (t < JustValue.tagInt ? 1 : 2)
}
@inline(__always) nonisolated private func raiseKind(_ o: UnsafeMutablePointer<JustObject>, _ k: UInt64) {
    if k > o.pointee.b >> 62 { o.pointee.b = (o.pointee.b & ~(3 << 62)) | (k << 62) }
}
@inline(__always) nonisolated private func hdrWords(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    o.pointee.classID == JustClass.mappedArguments.rawValue ? 1 : 0
}
@inline(__always) nonisolated private func isArrayClass(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.classID == JustClass.array.rawValue
}
nonisolated func justArrayGetLength(_ o: UnsafeMutablePointer<JustObject>) -> UInt32 { o.pointee.u32 }

// MARK: - Dense blocks (size-class allocator, geometric growth)

/// Capacity (elements) for a block of at least `need` elements: blocks up to 512 bytes are rounded UP to the
/// allocator's size class (16/32/48/64/96/128/256/512 bytes), so the rounding is free; bigger ones to a multiple of 8.
nonisolated func justElemRoundCap(_ need: Int, hdr: Int) -> Int {
    let bytes = (need + hdr) * 8
    if bytes <= 512 { return justSizeClassSize(justSizeClass(bytes)) / 8 - hdr }
    return (need + 7) & ~7
}
@inline(__always) nonisolated private func blockBytes(_ cap: Int, _ hdr: Int) -> Int { (cap + hdr) * 8 }

nonisolated func justElemAllocBlock(_ h: JustHeapPtr, _ cap: Int, hdr: Int) -> UnsafeMutablePointer<JustValue> {
    let raw = justAlloc(h, bytes: blockBytes(cap, hdr))
    if hdr != 0 { raw.storeBytes(of: 0, as: UInt64.self) }
    return (raw + hdr * 8).assumingMemoryBound(to: JustValue.self)
}
nonisolated func justElemFreeBlock(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ cap: Int, hdr: Int) {
    justDealloc(h, UnsafeMutableRawPointer(p) - hdr * 8, bytes: blockBytes(cap, hdr))
}

/// Make room for `need` elements (dense mode). false when `need` exceeds the maximum block (the caller converts to
/// dictionary mode). Grows geometrically: x2 up to 64K elements, x1.5 beyond; big blocks use realloc.
@inline(never) nonisolated func justElemReserve(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ need: Int) -> Bool {
    let cap = justElemCap(o)
    if need <= cap { return true }
    if need > justElemMaxCap { return false }
    let hdr = hdrWords(o)
    var target = cap < (1 << 16) ? cap &* 2 : cap &+ (cap >> 1)
    if target < need { target = need }
    var ncap = justElemRoundCap(max(target, 2), hdr: hdr)
    if ncap > justElemMaxCap { ncap = justElemMaxCap }
    let count = Int(justElemCount(o))
    let old = justElemPtr(o)
    let oldBytes = blockBytes(cap, hdr), newBytes = blockBytes(ncap, hdr)
    if let old, oldBytes > 512, newBytes > 512 {
        let raw = UnsafeMutableRawPointer(old) - hdr * 8
        let nr = realloc(raw, newBytes)!
        h.pointee.bytes &+= newBytes &- oldBytes
        o.pointee.a = UInt64(UInt(bitPattern: nr + hdr * 8))
    } else {
        let nb = justElemAllocBlock(h, ncap, hdr: hdr)
        if let old {
            (UnsafeMutableRawPointer(nb) - hdr * 8).copyMemory(from: UnsafeRawPointer(old) - hdr * 8, byteCount: (count + hdr) * 8)
            justElemFreeBlock(h, old, cap, hdr: hdr)
        }
        o.pointee.a = UInt64(UInt(bitPattern: nb))
    }
    setCountCap(o, count, ncap)
    return true
}

/// Shrink the block to fit `count` when it is much bigger (after truncation); frees it at 0.
nonisolated private func shrinkBlock(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let cap = justElemCap(o), count = Int(justElemCount(o))
    guard let p = justElemPtr(o), cap > 0 else { return }
    let hdr = hdrWords(o)
    if count == 0 && hdr == 0 {
        justElemFreeBlock(h, p, cap, hdr: 0)
        o.pointee.a = 0
        setCountCap(o, 0, 0)
        o.pointee.b &= ~(3 << 62)       // empty again: kind ints
        return
    }
    guard cap >= 32, cap > count &* 4 else { return }
    let ncap = justElemRoundCap(max(count, 2), hdr: hdr)
    guard ncap < cap else { return }
    let nb = justElemAllocBlock(h, ncap, hdr: hdr)
    (UnsafeMutableRawPointer(nb) - hdr * 8).copyMemory(from: UnsafeRawPointer(p) - hdr * 8, byteCount: (count + hdr) * 8)
    justElemFreeBlock(h, p, cap, hdr: hdr)
    o.pointee.a = UInt64(UInt(bitPattern: nb))
    setCountCap(o, count, ncap)
}

// MARK: - Dictionary elements

nonisolated struct JustDictEntry { var key: UInt32; var flags: UInt32; var bits: UInt64 }   // 16 B
nonisolated struct JustDictElements {
    var count: UInt32                 // live entries
    var used: UInt32                  // live + tombstones
    var mask: UInt32                  // capacity - 1 (power of two)
    var shift: UInt32                 // 32 - log2(capacity)
    var entries: UnsafeMutablePointer<JustDictEntry>
    var refs: UnsafeMutableRawPointer? // JustMapRefs* (mapped arguments)
}
nonisolated private let entOccupied: UInt32 = 1 << 31
nonisolated private let entTomb: UInt32 = 1 << 30
nonisolated private let entAttrMask: UInt32 = JP.cwe | JP.kindAccessor

@inline(__always) nonisolated func justDictOf(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustDictElements> {
    UnsafeMutablePointer<JustDictElements>(bitPattern: UInt(o.pointee.a)).unsafelyUnwrapped
}
@inline(__always) nonisolated private func dictHash(_ d: UnsafeMutablePointer<JustDictElements>, _ key: UInt32) -> Int {
    Int((key &* 0x9E37_79B1) >> d.pointee.shift)
}
nonisolated private func dictFind(_ d: UnsafeMutablePointer<JustDictElements>, _ key: UInt32) -> UnsafeMutablePointer<JustDictEntry>? {
    let e = d.pointee.entries, mask = Int(d.pointee.mask)
    var i = dictHash(d, key)
    while true {
        let f = e[i].flags
        if f == 0 { return nil }
        if f & entOccupied != 0 && e[i].key == key { return e + i }
        i = (i &+ 1) & mask
    }
}
nonisolated private func dictAllocEntries(_ h: JustHeapPtr, _ cap: Int) -> UnsafeMutablePointer<JustDictEntry> {
    let p = justAlloc(h, bytes: cap * 16).bindMemory(to: JustDictEntry.self, capacity: cap)
    p.initialize(repeating: JustDictEntry(key: 0, flags: 0, bits: 0), count: cap)
    return p
}
nonisolated private func dictRehash(_ h: JustHeapPtr, _ d: UnsafeMutablePointer<JustDictElements>, _ newCap: Int) {
    let oldE = d.pointee.entries, oldCap = Int(d.pointee.mask) + 1
    d.pointee.entries = dictAllocEntries(h, newCap)
    d.pointee.mask = UInt32(newCap - 1)
    d.pointee.shift = UInt32(32 - newCap.trailingZeroBitCount)
    d.pointee.used = d.pointee.count
    let e = d.pointee.entries, mask = newCap - 1
    for k in 0..<oldCap where oldE[k].flags & entOccupied != 0 {
        var i = dictHash(d, oldE[k].key)
        while e[i].flags != 0 { i = (i &+ 1) & mask }
        e[i] = oldE[k]
    }
    justDealloc(h, UnsafeMutableRawPointer(oldE), bytes: oldCap * 16)
}
/// Insert a key known to be absent. Returns the entry (value bits and flags are the caller's to fill).
nonisolated private func dictInsert(_ h: JustHeapPtr, _ d: UnsafeMutablePointer<JustDictElements>, _ key: UInt32,
                        _ flags: UInt32, _ bits: UInt64) {
    let cap = Int(d.pointee.mask) + 1
    if Int(d.pointee.used + 1) * 4 > cap * 3 {
        // grow when the live set needs it, otherwise just clear tombstones at the same size
        dictRehash(h, d, Int(d.pointee.count + 1) * 2 > cap ? cap * 2 : cap)
    }
    let e = d.pointee.entries, mask = Int(d.pointee.mask)
    var i = dictHash(d, key)
    while e[i].flags & entOccupied != 0 { i = (i &+ 1) & mask }
    if e[i].flags == 0 { d.pointee.used &+= 1 }      // reusing a tombstone keeps `used`
    e[i] = JustDictEntry(key: key, flags: flags | entOccupied, bits: bits)
    d.pointee.count &+= 1
}
nonisolated private func dictNew(_ h: JustHeapPtr, capacityFor n: Int) -> UnsafeMutablePointer<JustDictElements> {
    var cap = 8
    while cap < n * 2 { cap <<= 1 }
    let d = justAlloc(h, bytes: MemoryLayout<JustDictElements>.stride).bindMemory(to: JustDictElements.self, capacity: 1)
    d.initialize(to: JustDictElements(count: 0, used: 0, mask: UInt32(cap - 1), shift: UInt32(32 - cap.trailingZeroBitCount),
                                      entries: dictAllocEntries(h, cap), refs: nil))
    return d
}

/// Accessor element cell (JustAccessor in Cell.swift): rc 1, owns its two values.
nonisolated private func newAccessorCell(_ h: JustHeapPtr, _ g: JustValue, _ s: JustValue) -> UInt64 {
    let c = justAlloc(h, bytes: MemoryLayout<JustAccessor>.stride).bindMemory(to: JustAccessor.self, capacity: 1)
    c.initialize(to: JustAccessor(rc: 1, pad: 0, getter: g, setter: s))
    return UInt64(UInt(bitPattern: c))
}
@inline(__always) nonisolated private func accessorOf(_ bits: UInt64) -> UnsafeMutablePointer<JustAccessor> {
    UnsafeMutablePointer<JustAccessor>(bitPattern: UInt(bits)).unsafelyUnwrapped
}
nonisolated private func releaseAccessor(_ h: JustHeapPtr, _ bits: UInt64) {
    let c = accessorOf(bits)
    c.pointee.rc &-= 1
    if c.pointee.rc == 0 {
        justFree(h, c.pointee.getter); justFree(h, c.pointee.setter)
        justDealloc(h, UnsafeMutableRawPointer(c), bytes: MemoryLayout<JustAccessor>.stride)
    }
}
nonisolated private func releaseEntryValue(_ h: JustHeapPtr, _ e: UnsafeMutablePointer<JustDictEntry>) {
    if e.pointee.flags & JP.kindAccessor != 0 { releaseAccessor(h, e.pointee.bits) }
    else { justFree(h, JustValue(bits: e.pointee.bits)) }
}
nonisolated private func dictRemove(_ h: JustHeapPtr, _ d: UnsafeMutablePointer<JustDictElements>, _ e: UnsafeMutablePointer<JustDictEntry>) {
    releaseEntryValue(h, e)
    e.pointee = JustDictEntry(key: 0, flags: entTomb, bits: 0)
    d.pointee.count &-= 1
}

// MARK: - Mapped-slot table (mapped arguments)

nonisolated struct JustMapRefs { var count: UInt32; var pad: UInt32 }   // followed by `count` UnsafeMutablePointer<JustVarRef>?
@inline(__always) nonisolated private func mapSlots(_ m: UnsafeMutablePointer<JustMapRefs>) -> UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>?> {
    (UnsafeMutableRawPointer(m) + 8).assumingMemoryBound(to: UnsafeMutablePointer<JustVarRef>?.self)
}
nonisolated private func mapRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustMapRefs>? {
    guard o.pointee.classID == JustClass.mappedArguments.rawValue else { return nil }
    if justElemIsDict(o) { return justDictOf(o).pointee.refs?.assumingMemoryBound(to: JustMapRefs.self) }
    guard let p = justElemPtr(o) else { return nil }
    return (UnsafeMutableRawPointer(p) - 8).load(as: UnsafeMutablePointer<JustMapRefs>?.self)
}
nonisolated private func setMapRecord(_ o: UnsafeMutablePointer<JustObject>, _ m: UnsafeMutablePointer<JustMapRefs>?) {
    if justElemIsDict(o) { justDictOf(o).pointee.refs = m.map { UnsafeMutableRawPointer($0) }; return }
    (UnsafeMutableRawPointer(justElemPtr(o)!) - 8).storeBytes(of: m, as: UnsafeMutablePointer<JustMapRefs>?.self)
}
/// The var ref still mapping index `i` of a mapped arguments object, or nil.
nonisolated func justMappedRef(_ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> UnsafeMutablePointer<JustVarRef>? {
    guard let m = mapRecord(o), i < m.pointee.count else { return nil }
    return mapSlots(m)[Int(i)]
}
/// Cut the mapping of index `i` (the shadow element is synced first). No-op when unmapped.
nonisolated func justMappedUnmap(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) {
    guard let m = mapRecord(o), i < m.pointee.count, let r = mapSlots(m)[Int(i)] else { return }
    syncShadow(h, o, i, r)
    mapSlots(m)[Int(i)] = nil
    justReleaseVarRef(h, r)
}
/// Copy the live variable value into the shadow element (dense element or dictionary data entry).
nonisolated private func syncShadow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32, _ r: UnsafeMutablePointer<JustVarRef>) {
    let v = justDupped(r.pointee.pvalue.pointee)
    if justElemIsDict(o) {
        if let e = dictFind(justDictOf(o), i), e.pointee.flags & JP.kindAccessor == 0 {
            let old = JustValue(bits: e.pointee.bits); e.pointee.bits = v.bits; justFree(h, old); return
        }
        justFree(h, v); return
    }
    if i < justElemCount(o) {
        let p = justElemPtr(o).unsafelyUnwrapped + Int(i)
        let old = p.pointee; p.pointee = v; raiseKind(o, justElemKindFor(v)); justFree(h, old)
    } else { justFree(h, v) }
}
@inline(__always) nonisolated private func refsFree(_ h: JustHeapPtr, _ m: UnsafeMutablePointer<JustMapRefs>) {
    let n = Int(m.pointee.count)
    for k in 0..<n { if let r = mapSlots(m)[k] { justReleaseVarRef(h, r) } }
    justDealloc(h, UnsafeMutableRawPointer(m), bytes: 8 + 8 * n)
}

// MARK: - Release (class finalize) and trace

/// Releases every element, the storage and the mapped table. The class `finalize` of array/arguments/mappedArguments.
nonisolated func justElemRelease(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    if let m = mapRecord(o) { refsFree(h, m); setMapRecordNil(o) }
    if justElemIsDict(o) {
        let d = justDictOf(o)
        let cap = Int(d.pointee.mask) + 1
        let e = d.pointee.entries
        for k in 0..<cap where e[k].flags & entOccupied != 0 { releaseEntryValue(h, e + k) }
        justDealloc(h, UnsafeMutableRawPointer(e), bytes: cap * 16)
        justDealloc(h, UnsafeMutableRawPointer(d), bytes: MemoryLayout<JustDictElements>.stride)
        o.pointee.a = 0; o.pointee.flags &= ~JustObjFlags.dictElements; o.pointee.b &= elemHighMask
        return
    }
    guard let p = justElemPtr(o) else { return }
    if justElemKind(o) == JustElemKind.values {
        let n = Int(justElemCount(o))
        var i = 0
        while i < n { justFree(h, p[i]); i &+= 1 }
    }
    justElemFreeBlock(h, p, justElemCap(o), hdr: hdrWords(o))
    o.pointee.a = 0
    o.pointee.b &= elemHighMask
}
nonisolated private func setMapRecordNil(_ o: UnsafeMutablePointer<JustObject>) {
    if justElemIsDict(o) { justDictOf(o).pointee.refs = nil }
    else if let p = justElemPtr(o) { (UnsafeMutableRawPointer(p) - 8).storeBytes(of: nil, as: UnsafeMutablePointer<JustMapRefs>?.self) }
}

nonisolated let justFinalizeElements: JustFinalizeFn = { hp, op in
    justElemRelease(hp.assumingMemoryBound(to: JustHeap.self), op.assumingMemoryBound(to: JustObject.self))
}
nonisolated let justTraceElements: JustTraceFn = { _, op, visit, ctx in
    let o = op.assumingMemoryBound(to: JustObject.self)
    if let m = mapRecord(o) {                 // mapped arguments: each mapped slot owns +1 on its var ref (CORE-12)
        let ms = mapSlots(m)
        for k in 0..<Int(m.pointee.count) { if let r = ms[k] { justVisitVarRef(visit, ctx, r) } }
    }
    if justElemIsDict(o) {
        let d = justDictOf(o)
        let cap = Int(d.pointee.mask) + 1
        for k in 0..<cap where d.pointee.entries[k].flags & entOccupied != 0 {
            let e = d.pointee.entries[k]
            if e.flags & JP.kindAccessor != 0 {
                let c = accessorOf(e.bits)
                if c.pointee.getter.isCell { visit(ctx, c.pointee.getter.bits) }
                if c.pointee.setter.isCell { visit(ctx, c.pointee.setter.bits) }
            } else if JustValue(bits: e.bits).isCell { visit(ctx, e.bits) }
        }
        return
    }
    guard justElemKind(o) == JustElemKind.values, let p = justElemPtr(o) else { return }
    let n = Int(justElemCount(o))
    var i = 0
    while i < n { if p[i].isCell { visit(ctx, p[i].bits) }; i &+= 1 }
}

/// Class rows for array, arguments, mappedArguments (called from justInitBuiltinClasses).
nonisolated func justInitElementClasses(_ t: UnsafeMutablePointer<JustClassInfo>) {
    for c in [JustClass.array, .arguments, .mappedArguments] {
        let r = t + Int(c.rawValue)
        r.pointee.finalize = justFinalizeElements
        r.pointee.trace = justTraceElements
    }
}

// MARK: - Creation (contract entries)

nonisolated private let newArrayMaxPrealloc = 1 << 20

/// New empty array (length 0), rc 1, with room for `capacity` elements (clamped to 1M: more grows on demand).
nonisolated func justNewArray(_ h: JustHeapPtr, capacity: Int) -> JustValue {
    .obj(justNewArrayObject(h, capacity: capacity))
}
nonisolated func justNewArrayObject(_ h: JustHeapPtr, capacity: Int) -> UnsafeMutablePointer<JustObject> {
    let o = justNewObjectOnShape(h, h.pointee.realm.pointee.arrayShape, classID: JustClass.array.rawValue)
    if capacity > 0 {
        let cap = justElemRoundCap(min(capacity, newArrayMaxPrealloc), hdr: 0)
        o.pointee.a = UInt64(UInt(bitPattern: justElemAllocBlock(h, cap, hdr: 0)))
        setCountCap(o, 0, cap)
    }
    return o
}

/// PERF-FILL: no object on `o`'s prototype chain can answer an index key below 2^31 - 1: every level is a plain
/// object or an Array with no elements, has no exotic hooks, no pending lazy members, and no index key in its shape.
/// A [[Set]] of a missing index on `o` then ends in CreateDataProperty on the receiver, with no JS run.
nonisolated func justProtoChainHasNoIndexKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    var p = o.pointee.shape.pointee.proto
    var depth = 0
    while let c = p {
        let cid = c.pointee.classID
        guard cid == JustClass.object.rawValue || cid == JustClass.array.rawValue,
              c.pointee.flags & JustObjFlags.membersPending == 0 else { return false }
        if cid == JustClass.array.rawValue && (justElemIsDict(c) || justElemCount(c) != 0) { return false }
        let s = c.pointee.shape
        if justShapeIsDict(s) { return false }
        if let atoms = s.pointee.atoms {
            var i = 0
            let n = Int(s.pointee.count)
            while i < n { if justAtomIsIndex(atoms[i]) { return false }; i &+= 1 }
        }
        depth &+= 1
        if depth > 16 { return false }
        p = s.pointee.proto
    }
    return true
}

/// PERF-FILL: Array.prototype.fill's loop `Set(O, k, v, true)` for k in [from, to) on a dense-mode Array, done in
/// the element block. `v` borrowed (dup'd per element). false = nothing was changed, use the generic loop. Taken when
/// the range starts inside or at the end of the initialised prefix and ends at or before `length`, and either every
/// index in it is an own element (a store into a default-attribute data element) or the missing ones can only be
/// created on the receiver: it is extensible and its prototype chain answers no index key.
nonisolated func justArrayFillDense(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ from: Int, _ to: Int, _ v: JustValue) -> Bool {
    guard o.pointee.classID == JustClass.array.rawValue, !justElemIsDict(o), from < to,
          to <= Int(o.pointee.u32), to < 0x7FFF_FFFE else { return false }
    let count = Int(justElemCount(o))
    guard from <= count else { return false }
    var creates = to > count
    if !creates, justElemKind(o) == JustElemKind.values, let p = justElemPtr(o) {
        var i = from
        while i < to { if p[i].isUninitialized { creates = true; break }; i &+= 1 }
    }
    if creates {
        let sf = o.pointee.shape.pointee.flags
        guard sf & (JustShapeFlags.nonExtensible | JustShapeFlags.guarded) == 0, justProtoChainHasNoIndexKeys(h, o) else { return false }
        if to > justElemCap(o) { guard justElemReserve(h, o, to) else { return false } }
    }
    guard let p = justElemPtr(o) else { return false }
    let stop = to < count ? to : count
    var i = from
    if v.isCell { v.cellRC.pointee &+= Int32(to - from) }
    if justElemKind(o) == JustElemKind.values {
        while i < stop { let old = p[i]; p[i] = v; justFree(h, old); i &+= 1 }
    } else {
        while i < stop { p[i] = v; i &+= 1 }
    }
    while i < to { p[i] = v; i &+= 1 }
    if to > count { setCount(o, to) }
    raiseKind(o, justElemKindFor(v))
    return true
}

/// Takes `n` values; `consume: true` moves them, false dups them. Length n. A value of `.uninitialized` is a hole.
nonisolated func justNewArrayFrom(_ h: JustHeapPtr, _ p: UnsafePointer<JustValue>, _ n: Int, consume: Bool) -> JustValue {
    let o = justNewObjectOnShape(h, h.pointee.realm.pointee.arrayShape, classID: JustClass.array.rawValue)
    if n > 0 { fillFrom(h, o, p, n, consume: consume) }
    return .obj(o)
}
/// Fills a new dense block and publishes it on the object once the values are initialized.
@inline(__always) nonisolated func justFillDenseElements(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: Int,
    _ initialize: (UnsafeMutablePointer<JustValue>) -> UInt64) {
    let hdr = hdrWords(o)
    let cap = justElemRoundCap(n, hdr: hdr)
    let b = justElemAllocBlock(h, cap, hdr: hdr)
    let kind = initialize(b)
    o.pointee.a = UInt64(UInt(bitPattern: b))
    o.pointee.b = (kind << 62) | (UInt64(cap) << 32) | UInt64(n)
    o.pointee.u32 = UInt32(n)
}

/// Dense block of exactly n elements copied from p (object has no storage yet).
nonisolated private func fillFrom(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ p: UnsafePointer<JustValue>, _ n: Int, consume: Bool) {
    justFillDenseElements(h, o, n) { b in
        var k: UInt64 = 0
        var i = 0
        while i < n {
            let v = p[i]
            b[i] = v
            let vk = justElemKindFor(v)
            if vk > k { k = vk }
            if !consume { justDup(v) }
            i &+= 1
        }
        return k
    }
}

/// `arguments` object (unmapped): class arguments on the realm's argumentsShape, elements = the n values (dup'd).
nonisolated func justNewArguments(_ h: JustHeapPtr, _ argv: UnsafePointer<JustValue>?, _ argc: Int) -> JustValue {
    let o = justNewObjectOnShape(h, h.pointee.realm.pointee.argumentsShape, classID: JustClass.arguments.rawValue)
    if argc > 0, let argv { fillFrom(h, o, argv, argc, consume: false) }
    return .obj(o)
}
/// Mapped `arguments` object: elements 0..<argc are the values; the first `nMapped` (<= argc) indices are mapped to
/// `refs[i]` (nil entries are unmapped). Each non-nil ref gains +1.
nonisolated func justNewMappedArguments(_ h: JustHeapPtr, _ argv: UnsafePointer<JustValue>?, _ argc: Int,
                                        _ refs: UnsafePointer<UnsafeMutablePointer<JustVarRef>?>?, nMapped: Int) -> JustValue {
    let o = justNewObjectOnShape(h, h.pointee.realm.pointee.mappedArgumentsShape, classID: JustClass.mappedArguments.rawValue)
    if argc > 0, let argv { fillFrom(h, o, argv, argc, consume: false) }
    let n = min(nMapped, argc)
    if n > 0, let refs {
        let m = justAlloc(h, bytes: 8 + 8 * n).bindMemory(to: JustMapRefs.self, capacity: 1)
        m.initialize(to: JustMapRefs(count: UInt32(n), pad: 0))
        for k in 0..<n {
            let r = refs[k]
            if let r { r.pointee.rc &+= 1 }
            mapSlots(m)[k] = r
        }
        setMapRecord(o, m)
    }
    return .obj(o)
}

// MARK: - Dense <-> dictionary

nonisolated private func convertToDict(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    if justElemIsDict(o) { return }
    let n = Int(justElemCount(o))
    var present = 0
    if let p = justElemPtr(o) { for i in 0..<n where !p[i].isUninitialized { present += 1 } }
    let d = dictNew(h, capacityFor: present)
    let m = mapRecord(o)
    if let p = justElemPtr(o) {
        for i in 0..<n where !p[i].isUninitialized { dictInsert(h, d, UInt32(i), JP.cwe, p[i].bits) }   // values move
        justElemFreeBlock(h, p, justElemCap(o), hdr: hdrWords(o))
    }
    d.pointee.refs = m.map { UnsafeMutableRawPointer($0) }
    o.pointee.a = UInt64(UInt(bitPattern: d))
    o.pointee.b &= elemHighMask & ~(3 << 62)          // count/cap zero; kind bits are meaningless in dict mode
    o.pointee.flags |= JustObjFlags.dictElements
}
/// Force dictionary mode (tests, integrity, attribute changes).
nonisolated func justElemConvertToDictionary(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) { convertToDict(h, o) }

// MARK: - Dense store primitives

/// Where may a dense store at `i` go? Within the dense prefix, appending, or filling a gap: allowed when the gap is
/// small (i <= max(1024, 8 * count)) or the index is inside a not-too-large length (new Array(n); fill from the end).
@inline(__always) nonisolated private func denseEligible(_ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> Bool {
    // Int64: `i` reaches 2^32 - 2, past a 32-bit Int (arm64_32); the same code as Int on 64-bit.
    let cnt = Int64(justElemCount(o)), ii = Int64(i), maxCap = Int64(justElemMaxCap)
    if ii <= cnt { return ii <= maxCap - 1 }
    if ii >= maxCap { return false }
    return ii <= max(1024, 8 &* cnt) || (i < o.pointee.u32 && o.pointee.u32 <= 1 << 20)
}

/// Store a default-attribute data element at `i` (dense mode, `denseEligible`), growing and hole-filling. v consumed.
/// Updates `u32` for index >= length. false (v untouched) if the block cannot grow.
nonisolated private func denseStore(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32, _ v: JustValue) -> Bool {
    let cnt = Int(justElemCount(o)), ii = Int(i)
    if ii < cnt {
        let p = justElemPtr(o).unsafelyUnwrapped + ii
        let old = p.pointee; p.pointee = v; raiseKind(o, justElemKindFor(v)); justFree(h, old)
        return true
    }
    guard justElemReserve(h, o, ii + 1) else { return false }
    let p = justElemPtr(o).unsafelyUnwrapped
    if ii > cnt {
        var k = cnt
        while k < ii { p[k] = .uninitialized; k &+= 1 }
        raiseKind(o, JustElemKind.values)
    }
    p[ii] = v
    raiseKind(o, justElemKindFor(v))
    setCount(o, ii + 1)
    if i >= o.pointee.u32 { o.pointee.u32 = i &+ 1 }
    return true
}

// MARK: - Fast paths (what the VM and Builtins inline or call first)

/// Borrowed element or `.uninitialized` (absent, hole, dictionary mode, out of range). For classes array/arguments.
/// One compare and one load: dictionary mode has count 0 in `b`, so it misses.
@inline(__always) nonisolated func justElemFastGet(_ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    if i < UInt32(truncatingIfNeeded: o.pointee.b) {
        return UnsafeMutablePointer<JustValue>(bitPattern: UInt(o.pointee.a)).unsafelyUnwrapped[Int(i)]
    }
    return .uninitialized
}
/// Overwrite an EXISTING (non-hole) dense element; `v` consumed only on true. For classes array/arguments.
@inline(__always) nonisolated func justElemFastSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                                   _ v: JustValue) -> Bool {
    let b = o.pointee.b
    guard i < UInt32(truncatingIfNeeded: b) else { return false }
    let p = UnsafeMutablePointer<JustValue>(bitPattern: UInt(o.pointee.a)).unsafelyUnwrapped + Int(i)
    let old = p.pointee
    if old.isUninitialized { return false }
    p.pointee = v
    let k = justElemKindFor(v)
    if k > b >> 62 { o.pointee.b = (b & ~(3 << 62)) | (k << 62) }
    justFree(h, old)
    return true
}
/// The array is in the state Array.prototype fast paths need: class array, dense, length == count (no trailing
/// holes), length writable, extensible. (With the Array.prototype/Object.prototype "no indexed property" protector
/// intact, holes inside are then equivalent to absent properties.)
@inline(__always) nonisolated func justArrayIsFast(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let b = o.pointee.b
    return o.pointee.classID == JustClass.array.rawValue && o.pointee.flags & JustObjFlags.dictElements == 0
        && b & justElemLenROBit == 0 && UInt32(truncatingIfNeeded: b) == o.pointee.u32
        && o.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible == 0
}

/// The initialized prefix covers every index and contains only own data elements.
nonisolated func justPackedArrayCount(_ v: JustValue) -> Int? {
    guard v.isObj else { return nil }
    let o = v.objPtr
    guard o.pointee.classID == JustClass.array.rawValue, !justElemIsDict(o),
          justElemCount(o) == o.pointee.u32 else { return nil }
    let count = Int(o.pointee.u32)
    if justElemKind(o) == JustElemKind.values, let elements = justElemPtr(o) {
        for i in 0..<count where elements[i].isUninitialized { return nil }
    }
    return count
}

@inline(__always) nonisolated func justCopyPackedElements(_ array: JustValue,
    _ dest: UnsafeMutablePointer<JustValue>, _ count: Int) {
    guard count > 0 else { return }
    let elements = justElemPtr(array.objPtr).unsafelyUnwrapped
    if justElemKind(array.objPtr) < JustElemKind.values {
        dest.update(from: elements, count: count)
    } else {
        for i in 0..<count { dest[i] = justDupped(elements[i]) }
    }
}

/// Append elements of an array with ordinary iteration to a private array literal or argument list.
nonisolated func justAppendPackedSpread(_ h: JustHeapPtr, _ dst: UnsafeMutablePointer<JustObject>, _ src: JustValue) -> Bool {
    guard justArrayIsFast(dst), let count = justPackedArrayCount(src) else { return false }
    if count == 0 { return true }
    let length = Int(dst.pointee.u32), total = length + count
    guard justElemReserve(h, dst, total) else { return false }
    justCopyPackedElements(src, justElemPtr(dst).unsafelyUnwrapped + length, count)
    raiseKind(dst, justElemKind(src.objPtr))
    setCount(dst, total)
    dst.pointee.u32 = UInt32(total)
    return true
}

/// Array.prototype.push of one value (the `arraypush` kernel). Consumes `v`. Returns the new length, or -1 with the
/// exception set (length 2^32-1 overflow; read-only length or non-extensible: TypeError).
nonisolated func justArrayPush(_ h: JustHeapPtr, _ arr: UnsafeMutablePointer<JustObject>, _ v: JustValue) -> Int64 {
    let r = justArrayPushInPlace(arr, v)
    if r >= 0 { return Int64(r) }
    return justArrayPushSlow(h, arr, v)
}
/// The in-place half of justArrayPush (class array): the block has room, no tail holes, length writable, extensible.
/// Returns the new length (moves `v` in), or -1 with nothing changed and `v` not consumed.
@inline(__always) nonisolated func justArrayPushInPlace(_ arr: UnsafeMutablePointer<JustObject>, _ v: JustValue) -> Int32 {
    let b = arr.pointee.b
    let cnt = UInt32(truncatingIfNeeded: b)
    if cnt == arr.pointee.u32 && cnt < UInt32(truncatingIfNeeded: (b >> 32) & 0x1FFF_FFFF)
        && b & justElemLenROBit == 0 && arr.pointee.flags & JustObjFlags.dictElements == 0
        && arr.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible == 0 {
        UnsafeMutablePointer<JustValue>(bitPattern: UInt(arr.pointee.a)).unsafelyUnwrapped[Int(cnt)] = v
        let k = justElemKindFor(v)
        let nb = b &+ 1
        arr.pointee.b = k > b >> 62 ? (nb & ~(3 << 62)) | (k << 62) : nb
        arr.pointee.u32 = cnt &+ 1
        return Int32(bitPattern: cnt &+ 1)                 // cnt < cap <= justElemMaxCap: positive
    }
    return -1
}
/// PERF-FIELD-QUICK (`callMethodPush`): the append that needs a bigger block and can neither throw nor run code
/// (class array, dense, no tail holes, length writable, extensible, the block can grow). Returns the new length
/// (moves `v` in), or -1 with nothing changed and `v` not consumed: the caller takes the generic call.
@inline(never) nonisolated func justArrayPushGrow(_ h: JustHeapPtr, _ arr: UnsafeMutablePointer<JustObject>, _ v: JustValue) -> Int32 {
    let len = arr.pointee.u32
    guard !justElemIsDict(arr), len == justElemCount(arr), !justElemLengthReadOnly(arr),
          arr.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible == 0,
          Int(len) < justElemMaxCap, justElemReserve(h, arr, Int(len) + 1) else { return -1 }
    justElemPtr(arr).unsafelyUnwrapped[Int(len)] = v
    raiseKind(arr, justElemKindFor(v))
    setCount(arr, Int(len) + 1)
    arr.pointee.u32 = len &+ 1
    return Int32(bitPattern: len &+ 1)
}
@inline(never) nonisolated private func justArrayPushSlow(_ h: JustHeapPtr, _ arr: UnsafeMutablePointer<JustObject>, _ v: JustValue) -> Int64 {
    let len = arr.pointee.u32
    if len == UInt32.max {
        justFree(h, v); _ = justThrow(h, .rangeError, .arrayLengthExceeded); return -1
    }
    if justElemLengthReadOnly(arr) || arr.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible != 0 {
        justFree(h, v); _ = justThrow(h, .typeError, .readOnlyProperty); return -1
    }
    if !justElemIsDict(arr) && len == justElemCount(arr) {
        if justElemReserve(h, arr, Int(len) + 1) {
            let p = justElemPtr(arr).unsafelyUnwrapped
            p[Int(len)] = v
            raiseKind(arr, justElemKindFor(v))
            setCount(arr, Int(len) + 1)
            arr.pointee.u32 = len &+ 1
            return Int64(len) &+ 1
        }
    }
    // dictionary mode, tail holes, or a block that cannot grow: the general add
    if elemAdd(h, arr, len, v, flags: JP.cwe, accessor: nil) == 0 {
        _ = justThrow(h, .typeError, .readOnlyProperty); return -1
    }
    return Int64(arr.pointee.u32)
}

// MARK: - Own element queries

nonisolated private func syncMapped(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) {
    if o.pointee.classID == JustClass.mappedArguments.rawValue, let r = justMappedRef(o, i) { syncShadow(h, o, i, r) }
}

/// [[HasOwnProperty]] of index `i`.
nonisolated func justElemHasOwn(_ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> Bool {
    if justElemIsDict(o) { return dictFind(justDictOf(o), i) != nil }
    return i < justElemCount(o) && !justElemPtr(o).unsafelyUnwrapped[Int(i)].isUninitialized
}

/// [[GetOwnProperty]] of index `i`: 1 found / 0 absent. `out` (optional) gets an owned descriptor. Mapped slots
/// report the live variable value.
nonisolated func justElemGetOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                _ out: UnsafeMutablePointer<JustPropDesc>?) -> Int32 {
    let full = JP.hasConfigurable | JP.hasEnumerable
    if justElemIsDict(o) {
        guard let e = dictFind(justDictOf(o), i) else { return 0 }
        if let out {
            let f = e.pointee.flags
            if f & JP.kindAccessor != 0 {
                let c = accessorOf(e.pointee.bits)
                out.pointee = JustPropDesc(value: .undefined, getter: justDupped(c.pointee.getter), setter: justDupped(c.pointee.setter),
                                           flags: (f & (JP.configurable | JP.enumerable)) | full | JP.hasGet | JP.hasSet)
            } else {
                var v = JustValue(bits: e.pointee.bits)
                if let r = justMappedRef(o, i) { v = r.pointee.pvalue.pointee }
                out.pointee = JustPropDesc(value: justDupped(v), getter: .undefined, setter: .undefined,
                                           flags: (f & JP.cwe) | full | JP.hasWritable | JP.hasValue)
            }
        }
        return 1
    }
    guard i < justElemCount(o) else { return 0 }
    var v = justElemPtr(o).unsafelyUnwrapped[Int(i)]
    if v.isUninitialized { return 0 }
    if let out {
        if let r = justMappedRef(o, i) { v = r.pointee.pvalue.pointee }
        out.pointee = JustPropDesc(value: justDupped(v), getter: .undefined, setter: .undefined,
                                   flags: JP.cwe | full | JP.hasWritable | JP.hasValue)
    }
    return 1
}

/// Own element value, owned: data value, the result of calling a getter (this = o), `.uninitialized` when absent,
/// `.exception` when the getter throws. Mapped slots read the variable.
nonisolated func justElemGetOwnValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    if justElemIsDict(o) {
        guard let e = dictFind(justDictOf(o), i) else { return .uninitialized }
        if e.pointee.flags & JP.kindAccessor != 0 {
            let g = accessorOf(e.pointee.bits).pointee.getter
            if g.isUndefined { return .undefined }
            let gg = justDupped(g)
            let r = justCall(h, gg, .obj(o), nil, 0)
            justFree(h, gg)
            return r
        }
        if let r = justMappedRef(o, i) { return justDupped(r.pointee.pvalue.pointee) }
        return justDupped(JustValue(bits: e.pointee.bits))
    }
    guard i < justElemCount(o) else { return .uninitialized }
    var v = justElemPtr(o).unsafelyUnwrapped[Int(i)]
    if v.isUninitialized { return .uninitialized }
    if o.pointee.classID == JustClass.mappedArguments.rawValue, let r = justMappedRef(o, i) { v = r.pointee.pvalue.pointee }
    return justDupped(v)
}

// MARK: - Add / set / define / delete

/// Add an absent element (writes the new `length`). flags = JP.cwe bits | kindAccessor. For data, `v` consumed; for
/// accessors `accessor` = (getter, setter) consumed. Returns 1 ok, 0 refused (non-extensible / length read-only),
/// -1 never (kept for symmetry). Caller has already ruled the element absent.
nonisolated private func elemAdd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32, _ v: JustValue, flags: UInt32,
                     accessor: (JustValue, JustValue)?) -> Int32 {
    func refuse() -> Int32 {
        if let a = accessor { justFree(h, a.0); justFree(h, a.1) } else { justFree(h, v) }
        return 0
    }
    if o.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible != 0 { return refuse() }
    let isArr = isArrayClass(o)
    if isArr && i >= o.pointee.u32 && justElemLengthReadOnly(o) { return refuse() }
    if accessor == nil && flags & entAttrMask == JP.cwe && !justElemIsDict(o) && denseEligible(o, i) {
        if denseStore(h, o, i, v) { return 1 }
    }
    convertToDict(h, o)
    let d = justDictOf(o)
    if let a = accessor { dictInsert(h, d, i, flags | JP.kindAccessor, newAccessorCell(h, a.0, a.1)) }
    else { dictInsert(h, d, i, flags & JP.cwe, v.bits) }
    if i >= o.pointee.u32 { o.pointee.u32 = i &+ 1 }
    return 1
}

/// The own part of [[Set]] for an element (OrdinarySet after the prototype chain has been ruled clear): assigns an
/// existing writable data element, calls an own setter, or adds a new default-attribute element. `v` consumed.
/// Returns 1 ok, 0 refused (read-only, non-extensible, length read-only; TypeError "Attempted to assign to readonly
/// property." when `flags` has throwFlag), -1 exception (setter threw).
nonisolated func justElemSetOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32, _ v: JustValue,
                                flags: UInt32 = JP.throwFlag) -> Int32 {
    func fail() -> Int32 {
        justFree(h, v)
        if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .readOnlyProperty); return -1 }
        return 0
    }
    let mapped = o.pointee.classID == JustClass.mappedArguments.rawValue ? justMappedRef(o, i) : nil
    if justElemIsDict(o) {
        if let e = dictFind(justDictOf(o), i) {
            let f = e.pointee.flags
            if f & JP.kindAccessor != 0 {
                let s = accessorOf(e.pointee.bits).pointee.setter
                if s.isUndefined { return fail() }
                let ss = justDupped(s)
                var arg = v
                let r2 = withUnsafePointer(to: &arg) { justCall(h, ss, .obj(o), $0, 1) }
                justFree(h, ss); justFree(h, v)
                if r2.isException { return -1 }
                justFree(h, r2)
                return 1
            }
            if f & JP.writable == 0 { return fail() }
            if let r = mapped {
                let old = r.pointee.pvalue.pointee
                justDup(v); r.pointee.pvalue.pointee = v; justFree(h, old)
            }
            let old = JustValue(bits: e.pointee.bits); e.pointee.bits = v.bits; justFree(h, old)
            return 1
        }
    } else if i < justElemCount(o), !justElemPtr(o).unsafelyUnwrapped[Int(i)].isUninitialized {
        if let r = mapped {
            let old = r.pointee.pvalue.pointee
            justDup(v); r.pointee.pvalue.pointee = v; justFree(h, old)
        }
        let p = justElemPtr(o).unsafelyUnwrapped + Int(i)
        let old = p.pointee; p.pointee = v; raiseKind(o, justElemKindFor(v)); justFree(h, old)
        return 1
    }
    if elemAdd(h, o, i, v, flags: JP.cwe, accessor: nil) == 0 {
        // elemAdd freed v
        if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .readOnlyProperty); return -1 }
        return 0
    }
    return 1
}

/// [[Delete]] of an element: 1 deleted or absent, 0 non-configurable (TypeError "Unable to delete property." with
/// throwFlag, then -1). Cuts a mapped slot.
nonisolated func justElemDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32, flags: UInt32 = 0) -> Int32 {
    if justElemIsDict(o) {
        let d = justDictOf(o)
        guard let e = dictFind(d, i) else { return 1 }
        if e.pointee.flags & JP.configurable == 0 {
            if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .deleteFailed); return -1 }
            return 0
        }
        justMappedUnmap(h, o, i)
        dictRemove(h, d, dictFind(d, i)!)
        return 1
    }
    let n = Int(justElemCount(o))
    guard UInt(i) < UInt(n), let p = justElemPtr(o) else { return 1 }   // UInt: i may pass a 32-bit Int
    let old = p[Int(i)]
    if old.isUninitialized { return 1 }
    justMappedUnmap(h, o, i)
    p[Int(i)] = .uninitialized
    justFree(h, old)
    // trailing holes leave the dense prefix (length is unchanged)
    var c = n
    if Int(i) == n - 1 { while c > 0 && p[c - 1].isUninitialized { c -= 1 }; setCount(o, c) }
    else { raiseKind(o, JustElemKind.values) }
    return 1
}

/// ValidateAndApplyPropertyDescriptor for an element (ArrayDefineOwnProperty's index case; for mapped arguments also
/// the map update). Descriptor values borrowed. 1 ok, 0 refused (TypeError texts as JSC with throwFlag), -1 exception.
nonisolated func justElemDefine(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                _ d: UnsafePointer<JustPropDesc>, flags: UInt32) -> Int32 {
    func refuse(_ m: JustMsg) -> Int32 {
        if flags & JP.throwFlag != 0 { _ = justThrow(h, justMsgType(m), m); return -1 }
        return 0
    }
    let df = d.pointee.flags
    let isAcc = df & (JP.hasGet | JP.hasSet) != 0
    let isData = df & (JP.hasValue | JP.hasWritable) != 0
    if isAcc && isData { return refuse(.descriptorMixed) }
    let mappedClass = o.pointee.classID == JustClass.mappedArguments.rawValue
    if mappedClass { syncMapped(h, o, i) }
    // current state
    var exists = false
    var cur: UInt32 = 0                       // cwe | kindAccessor
    var curVal = JustValue.undefined, curG = JustValue.undefined, curS = JustValue.undefined
    if justElemIsDict(o) {
        if let e = dictFind(justDictOf(o), i) {
            exists = true; cur = e.pointee.flags & entAttrMask
            if cur & JP.kindAccessor != 0 { let c = accessorOf(e.pointee.bits).pointee; curG = c.getter; curS = c.setter }
            else { curVal = JustValue(bits: e.pointee.bits) }
        }
    } else if i < justElemCount(o), !justElemPtr(o).unsafelyUnwrapped[Int(i)].isUninitialized {
        exists = true; cur = JP.cwe; curVal = justElemPtr(o).unsafelyUnwrapped[Int(i)]
    }
    func attr(_ has: UInt32, _ bit: UInt32, _ base: UInt32) -> UInt32 { df & has != 0 ? (df & bit) : base }
    if !exists {
        if o.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible != 0 { return refuse(.notExtensible) }
        if isArrayClass(o) && i >= o.pointee.u32 && justElemLengthReadOnly(o) { return refuse(.arrayDefineNonWritableLength) }
        let ca = attr(JP.hasConfigurable, JP.configurable, 0), ce = attr(JP.hasEnumerable, JP.enumerable, 0)
        if isAcc {
            let g = df & JP.hasGet != 0 ? justDupped(d.pointee.getter) : .undefined
            let s = df & JP.hasSet != 0 ? justDupped(d.pointee.setter) : .undefined
            return elemAdd(h, o, i, .undefined, flags: ca | ce, accessor: (g, s))
        }
        let cw = attr(JP.hasWritable, JP.writable, 0)
        let v = df & JP.hasValue != 0 ? justDupped(d.pointee.value) : .undefined
        return elemAdd(h, o, i, v, flags: ca | ce | cw, accessor: nil)
    }
    // existing element
    let curAcc = cur & JP.kindAccessor != 0
    if cur & JP.configurable == 0 {
        if df & JP.hasConfigurable != 0 && df & JP.configurable != 0 { return refuse(.nonConfigurable) }
        if df & JP.hasEnumerable != 0 && (df & JP.enumerable) != (cur & JP.enumerable) { return refuse(.nonConfigurableEnumerable) }
        if (isAcc && !curAcc) || (isData && curAcc) { return refuse(.nonConfigurableAccessor) }
        if curAcc {
            if df & JP.hasGet != 0 && !justSameValue(d.pointee.getter, curG) { return refuse(.nonConfigurableGetter) }
            if df & JP.hasSet != 0 && !justSameValue(d.pointee.setter, curS) { return refuse(.nonConfigurableSetter) }
        } else if cur & JP.writable == 0 {
            if df & JP.hasWritable != 0 && df & JP.writable != 0 { return refuse(.nonConfigurableWritable) }
            if df & JP.hasValue != 0 && !justSameValue(d.pointee.value, curVal) { return refuse(.readonlyValue) }
        }
    }
    // build the new state
    let nc = attr(JP.hasConfigurable, JP.configurable, cur & JP.configurable)
    let ne = attr(JP.hasEnumerable, JP.enumerable, cur & JP.enumerable)
    var nflags: UInt32, nVal = JustValue.undefined, nG = JustValue.undefined, nS = JustValue.undefined
    var toAcc = curAcc
    if isAcc && !curAcc { toAcc = true; nflags = nc | ne }
    else if isData && curAcc { toAcc = false; nflags = nc | ne }
    else { nflags = nc | ne | (cur & JP.writable) }
    if toAcc {
        nG = df & JP.hasGet != 0 ? d.pointee.getter : (curAcc ? curG : .undefined)
        nS = df & JP.hasSet != 0 ? d.pointee.setter : (curAcc ? curS : .undefined)
    } else {
        if df & JP.hasWritable != 0 { nflags = (nflags & ~JP.writable) | (df & JP.writable) }
        nVal = df & JP.hasValue != 0 ? d.pointee.value : (curAcc ? .undefined : curVal)
    }
    // write it back
    if !toAcc && nflags == JP.cwe && !justElemIsDict(o) {
        let p = justElemPtr(o).unsafelyUnwrapped + Int(i)
        let old = p.pointee; p.pointee = justDupped(nVal); raiseKind(o, justElemKindFor(nVal)); justFree(h, old)
    } else {
        convertToDict(h, o)
        let dd = justDictOf(o)
        let e = dictFind(dd, i).unsafelyUnwrapped
        if toAcc {
            let g = justDupped(nG), s = justDupped(nS)         // dup before releasing the old cell (they may alias)
            releaseEntryValue(h, e)
            e.pointee.bits = newAccessorCell(h, g, s)
            e.pointee.flags = (nflags & (JP.configurable | JP.enumerable)) | JP.kindAccessor | entOccupied
        } else {
            let nv = justDupped(nVal)
            releaseEntryValue(h, e)
            e.pointee.bits = nv.bits
            e.pointee.flags = (nflags & JP.cwe) | entOccupied
        }
    }
    // mapped arguments: [[DefineOwnProperty]] map update (the value written is the descriptor's)
    if mappedClass, let r = justMappedRef(o, i) {
        if isAcc { justMappedUnmap(h, o, i) }
        else {
            if df & JP.hasValue != 0 {
                let old = r.pointee.pvalue.pointee
                justDup(d.pointee.value); r.pointee.pvalue.pointee = d.pointee.value; justFree(h, old)
            }
            if df & JP.hasWritable != 0 && df & JP.writable == 0 { justMappedUnmap(h, o, i) }
        }
    }
    return 1
}

// MARK: - Own keys

/// Appends the own index keys, ascending, as property-key values (int atoms below 2^31, strings above). `filter`
/// honours `.enumerableOnly`; returns false never (kept for the justOwnKeys shape).
nonisolated func justElemOwnKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ filter: JustKeyFilter,
                                 _ out: inout JustValueList) -> Bool {
    guard filter.contains(.strings) else { return true }
    @inline(__always) func emit(_ i: UInt32) {
        justListAppend(h, &out, i < 0x8000_0000 ? justAtomToValue(h, justAtomIntTag | i) : justNewString(h, String(i)))
    }
    if justElemIsDict(o) {
        let d = justDictOf(o)
        let n = Int(d.pointee.count)
        if n == 0 { return true }
        let keys = UnsafeMutablePointer<UInt32>.allocate(capacity: n)
        defer { keys.deallocate() }
        var m = 0
        let cap = Int(d.pointee.mask) + 1
        for k in 0..<cap {
            let e = d.pointee.entries[k]
            if e.flags & entOccupied != 0 && (!filter.contains(.enumerableOnly) || e.flags & JP.enumerable != 0) { keys[m] = e.key; m += 1 }
        }
        var kb = UnsafeMutableBufferPointer(start: keys, count: m); kb.sort()
        for k in 0..<m { emit(keys[k]) }
        return true
    }
    let n = Int(justElemCount(o))
    guard let p = justElemPtr(o) else { return true }
    for i in 0..<n where !p[i].isUninitialized { emit(UInt32(i)) }
    return true
}

// MARK: - length

/// ArraySetLength core (the caller has done ToUint32/ToNumber and the RangeError for invalid lengths): set the length
/// to `newLen`, deleting elements from the end (stopping at the first non-configurable one), and optionally make
/// it non-writable (`makeReadOnly`). Returns 1 ok; 0 if refused (read-only length, or a non-configurable element
/// stopped the truncation: length is then that element's index + 1); with throwFlag the TypeError is thrown and -1
/// returned (JSC texts: "Array length is not writable" / "Unable to delete property.").
nonisolated func justArraySetLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ newLen: UInt32,
                                    makeReadOnly: Bool = false, makeWritable: Bool = false, flags: UInt32 = 0) -> Int32 {
    let old = o.pointee.u32
    if justElemLengthReadOnly(o) {
        if newLen != old || makeWritable {
            if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .arrayLengthNotWritable); return -1 }
            return 0
        }
        return 1
    }
    var result: Int32 = 1
    var target = newLen
    if newLen < old {
        if justElemIsDict(o) {
            let d = justDictOf(o)
            // highest non-configurable key >= newLen stops the truncation
            var stop: UInt32? = nil
            let cap = Int(d.pointee.mask) + 1
            for k in 0..<cap {
                let e = d.pointee.entries[k]
                if e.flags & entOccupied != 0 && e.key >= newLen && e.flags & JP.configurable == 0 {
                    if stop == nil || e.key > stop! { stop = e.key }
                }
            }
            if let s = stop { target = s &+ 1; result = 0 }
            for k in 0..<cap {
                let e = d.pointee.entries + k
                if e.pointee.flags & entOccupied != 0 && e.pointee.key >= target {
                    justMappedUnmap(h, o, e.pointee.key)
                    dictRemove(h, d, e)
                }
            }
        } else {
            let cnt = Int(justElemCount(o))
            if UInt(target) < UInt(cnt) {   // UInt: target may pass a 32-bit Int
                let p = justElemPtr(o).unsafelyUnwrapped
                if justElemKind(o) == JustElemKind.values {
                    var i = Int(target)
                    while i < cnt { justFree(h, p[i]); i &+= 1 }
                }
                if mapRecord(o) != nil { var i = Int(target); while i < cnt { justMappedUnmap(h, o, UInt32(i)); i &+= 1 } }
                setCount(o, Int(target))
                if target == 0 { o.pointee.b &= ~(3 << 62) }
                shrinkBlock(h, o)
            }
        }
    }
    o.pointee.u32 = target
    if result == 1 && makeReadOnly { o.pointee.b |= justElemLenROBit }
    if result == 0 {
        if makeReadOnly { o.pointee.b |= justElemLenROBit }
        if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .deleteFailed); return -1 }
    }
    return result
}

// MARK: - Integrity (SetIntegrityLevel / TestIntegrityLevel on elements; preventExtensions is the shape's)

/// Seal (elements non-configurable) or freeze (also data non-writable, and an Array's length read-only). Converts to
/// dictionary mode when there is anything to mark. The caller makes the object non-extensible.
nonisolated func justElemSetIntegrity(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, frozen: Bool) {
    if justElemIsDict(o) || justElemCount(o) > 0 { convertToDict(h, o) }
    if justElemIsDict(o) {
        let d = justDictOf(o)
        let cap = Int(d.pointee.mask) + 1
        if frozen { for k in 0..<cap where d.pointee.entries[k].flags & entOccupied != 0 {
            justMappedUnmap(h, o, d.pointee.entries[k].key)     // freezing a mapped index: writable=false cuts the map
        } }
        for k in 0..<cap {
            let e = d.pointee.entries + k
            guard e.pointee.flags & entOccupied != 0 else { continue }
            e.pointee.flags &= ~JP.configurable
            if frozen && e.pointee.flags & JP.kindAccessor == 0 { e.pointee.flags &= ~JP.writable }
        }
    }
    if frozen && isArrayClass(o) { o.pointee.b |= justElemLenROBit }
}
/// TestIntegrityLevel on elements (not the named properties, not extensibility).
nonisolated func justElemTestIntegrity(_ o: UnsafeMutablePointer<JustObject>, frozen: Bool) -> Bool {
    if frozen && isArrayClass(o) && !justElemLengthReadOnly(o) { return false }
    if justElemIsDict(o) {
        let d = justDictOf(o)
        let cap = Int(d.pointee.mask) + 1
        for k in 0..<cap {
            let e = d.pointee.entries[k]
            guard e.flags & entOccupied != 0 else { continue }
            if e.flags & JP.configurable != 0 { return false }
            if frozen && e.flags & JP.kindAccessor == 0 && e.flags & JP.writable != 0 { return false }
        }
        return true
    }
    let n = Int(justElemCount(o))
    guard let p = justElemPtr(o) else { return true }
    for i in 0..<n where !p[i].isUninitialized { return false }     // dense elements are configurable
    return true
}

// MARK: - Dense bulk helpers for Array.prototype fast paths (guard with justArrayIsFast)

/// Array.prototype.pop on a fast array: the removed value (owned), `.undefined` when empty. Precondition justArrayIsFast.
nonisolated func justArrayPopFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let n = Int(justElemCount(o))
    if n == 0 { return .undefined }
    let p = justElemPtr(o).unsafelyUnwrapped
    var v = p[n - 1]
    if v.isUninitialized { v = .undefined }                  // hole: proto lookup is clean by the protector
    setCount(o, n - 1)
    o.pointee.u32 = UInt32(n - 1)
    if n == 1 { o.pointee.b &= ~(3 << 62) } else if n - 1 < justElemCap(o) / 4 { shrinkBlock(h, o) }
    return v
}

/// splice core on a fast array: remove `delCount` values at `start` (moved into `removed`, or freed when nil), insert
/// `insCount` values from `ins` (consumed), update length. shift = (0,1), unshift = (0,0,ins), pop-like trims too.
/// false (nothing changed, `ins` not consumed) when the block cannot hold the result. Preconditions: justArrayIsFast,
/// start + delCount <= length. With the "no indexed accessors on the prototype chain" protector intact, moving holes
/// as holes matches the spec's HasProperty/DeleteProperty loop.
nonisolated func justArrayReplaceRangeFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, start: Int, delCount: Int,
                                           removed: UnsafeMutablePointer<JustValue>?, ins: UnsafePointer<JustValue>?, insCount: Int) -> Bool {
    let n = Int(justElemCount(o))
    let newN = n - delCount + insCount
    if newN > justElemMaxCap { return false }
    if newN > justElemCap(o) && !justElemReserve(h, o, newN) { return false }
    if newN == 0 && n == 0 { return true }
    let p = justElemPtr(o).unsafelyUnwrapped
    let tail = n - start - delCount
    if delCount > 0 {
        if let removed { removed.update(from: p + start, count: delCount) }
        else if justElemKind(o) == JustElemKind.values { for k in 0..<delCount { justFree(h, p[start + k]) } }
    }
    if tail > 0 && delCount != insCount { (p + start + insCount).update(from: p + start + delCount, count: tail) }
    if insCount > 0, let ins {
        var k = 0
        while k < insCount { p[start + k] = ins[k]; raiseKind(o, justElemKindFor(ins[k])); k &+= 1 }
    }
    setCount(o, newN)
    o.pointee.u32 = UInt32(newN)
    if newN == 0 { o.pointee.b &= ~(3 << 62) } else if newN < justElemCap(o) / 4 { shrinkBlock(h, o) }
    return true
}
