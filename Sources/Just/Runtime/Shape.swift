// Shape.swift — JUST_PORT.md §2.5 (Core v2 contract; CORE-04).
// Hidden classes with per-property flags, (atom, flags, op) transitions, hashed lookup above 8 properties,
// the dictionary mode (D24) and the enumerable-key cache (D26).
//
// Tree shapes (everything but dictionaries) are immutable and immortal (heap.allShapes): an IC compares their
// addresses, so one never moves or dies. A transition is keyed (edgeAtom, edgeFlags, edgeOp):
//   add          parent + one property (edgeAtom, edgeFlags)                     count = parent + 1
//   reconfigure  parent with property `edgeAtom` re-flagged to edgeFlags         count = parent
//   preventExtensions / seal / freeze   parent with the integrity level applied  count = parent, edgeAtom 0
// Key storage: a shape's `atoms`/`propFlags` arrays are shared with its first add-child (the child writes entry
// `count` of the parent's buffer when it is still free), so a chain of N adds costs O(N) key bytes, not O(N²).
// The buffer starts with an 8-byte header [cap: Int32, used: Int32] just before atoms[0]; the shape that
// allocated a buffer has the private `justShapeOwnsKeys` flag and frees it at heap teardown.
//
// Dictionary shapes (`isDict`): one per object, mutable in place, never IC-cached (every fill site refuses
// them), freed with their object (Free.swift). Deleted entries are holes (atom 0, flags 0, slot undefined), as
// in quickjs's delete_property; the header's `used` word counts holes and compact_properties runs when they are
// >= 8 and >= half. CONSUMERS THAT ITERATE `atoms[0..<count]` MUST SKIP ATOM 0 (JA.null).
//
// Lookup: backwards scan for count <= 8; above that an open-addressing table of indices (`hash`, `hashMask`),
// made with the shape. Tables only grow, so a chain shares one (each add inserts its key while the load is <= 1/2,
// then the next shape builds one twice the size): O(n) table bytes per chain, not one table per shape. A table
// may hold entries that are not the probing shape's (a descendant's index >= count, a sibling's key, a deleted
// dictionary key); a probe checks `index < count && atoms[index] == a`, so they are skipped.

import Foundation

/// Define-word bits (32-bit, JeffJS JS_PROP_* values). The low 8 bits are what a shape stores per property.
nonisolated enum JP {
    static let configurable: UInt32 = 1, writable: UInt32 = 2, enumerable: UInt32 = 4, lengthMarker: UInt32 = 8
    static let kindMask: UInt32 = 0x30, kindData: UInt32 = 0x00, kindAccessor: UInt32 = 0x10, kindLazy: UInt32 = 0x20
    static let cwe: UInt32 = 7, wc: UInt32 = 3
    static let hasConfigurable: UInt32 = 1 << 8, hasWritable: UInt32 = 1 << 9, hasEnumerable: UInt32 = 1 << 10
    static let hasGet: UInt32 = 1 << 11, hasSet: UInt32 = 1 << 12, hasValue: UInt32 = 1 << 13
    static let throwFlag: UInt32 = 1 << 14, noAdd: UInt32 = 1 << 16, noExotic: UInt32 = 1 << 17, defineProperty: UInt32 = 1 << 18
}
nonisolated enum JustShapeOp: UInt8 { case add = 0, reconfigure, preventExtensions, seal, freeze, guardWrites }
nonisolated enum JustShapeFlags {
    static let isDict: UInt32 = 1, nonExtensible: UInt32 = 2, hasAccessors: UInt32 = 4,
        hasLazy: UInt32 = 8, guarded: UInt32 = 16 /* protector: writes take the slow path */, frozen: UInt32 = 32, sealed: UInt32 = 64, needsIntegrityCheck: UInt32 = 128
}

/// Immutable, immortal (except isDict) shape. Holds +1 on `proto`.
nonisolated struct JustShape {
    var rc: Int32
    var count: Int32
    var flags: UInt32                                 // JustShapeFlags
    var classKey: UInt16                              // 0 ordinary; exotic class id (roots keyed by proto + class)
    var edgeFlags: UInt8                              // flags of the transition that produced this shape
    var edgeOp: UInt8                                 // JustShapeOp
    var proto: UnsafeMutablePointer<JustObject>?
    var atoms: UnsafeMutablePointer<JustAtom>?        // [count], insertion order
    var propFlags: UnsafeMutablePointer<UInt8>?       // [count], low 8 bits of JP
    var hash: UnsafeMutablePointer<Int32>?            // lazily built when count > 8 (dict: always)
    var hashMask: UInt32
    var edgeAtom: JustAtom
    var parent: UnsafeMutablePointer<JustShape>?
    var firstChild: UnsafeMutablePointer<JustShape>?
    var nextSibling: UnsafeMutablePointer<JustShape>?
    var enumCache: UnsafeMutableRawPointer?           // JustEnumCache* (string keys of enumerable own props + proto validity)
}

/// Thresholds (D24, D25).
nonisolated let justShapeLinearMax: Int32 = 8           // justShapeFind scans up to this many entries
nonisolated let justShapeDictCount: Int32 = 256         // a non-prototype object adding its 257th key goes dictionary

/// Private shape bit: this shape allocated its key buffer (and frees it at teardown). Never inherited.
nonisolated let justShapeOwnsKeys: UInt32 = 1 << 31
/// Private shape bit: this shape allocated its lookup table. Never inherited.
nonisolated let justShapeOwnsHash: UInt32 = 1 << 30
/// Bits a transition copies from its parent.
nonisolated let justShapeInherited: UInt32 = JustShapeFlags.nonExtensible | JustShapeFlags.hasAccessors |
    JustShapeFlags.hasLazy | JustShapeFlags.guarded | JustShapeFlags.frozen | JustShapeFlags.sealed

// MARK: Key buffers

@inline(__always) nonisolated private func justKeysHeader(_ atoms: UnsafeMutablePointer<JustAtom>) -> UnsafeMutablePointer<Int32> {
    UnsafeMutableRawPointer(atoms).advanced(by: -8).assumingMemoryBound(to: Int32.self)
}
/// Capacity of the key buffer `atoms` points into.
@inline(__always) nonisolated func justShapeKeyCap(_ s: UnsafeMutablePointer<JustShape>) -> Int32 {
    guard let a = s.pointee.atoms else { return 0 }
    return justKeysHeader(a)[0]
}
nonisolated private func justAllocKeys(_ cap: Int) -> (UnsafeMutablePointer<JustAtom>, UnsafeMutablePointer<UInt8>) {
    let raw = malloc(8 + cap * 4)!
    let hd = raw.assumingMemoryBound(to: Int32.self)
    hd[0] = Int32(cap); hd[1] = 0
    let a = (raw + 8).bindMemory(to: JustAtom.self, capacity: cap)
    let f = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
    return (a, f)
}
nonisolated private func justFreeKeys(_ a: UnsafeMutablePointer<JustAtom>?, _ f: UnsafeMutablePointer<UInt8>?) {
    if let a { free(UnsafeMutableRawPointer(a) - 8) }
    f?.deallocate()
}
/// Growth policy for a fresh buffer holding `n` entries.
@inline(__always) nonisolated private func justKeysCapFor(_ n: Int) -> Int { n <= 4 ? 4 : n &+ (n >> 1) }

// MARK: Hash

/// A lookup table: Int32 indices (-1 empty) after an 8-byte header [used entries, reserved]. Entries are only ever
/// added, so one table serves every shape whose (key, index) pairs it holds: an add-child inserts its new key into
/// its parent's table while the load stays <= 1/2 and shares it; a probe skips entries that are not its own.
/// The shape that allocated a table has `justShapeOwnsHash` and frees it.
@inline(__always) nonisolated func justAtomSlotHash(_ a: JustAtom) -> UInt32 {
    let x = a &* 0x9E37_79B1
    return x ^ (x >> 15)
}
@inline(__always) nonisolated private func justHashUsed(_ t: UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<Int32> { t - 2 }
@inline(__always) nonisolated private func justHashInsert(_ t: UnsafeMutablePointer<Int32>, _ mask: UInt32, _ a: JustAtom, _ idx: Int32) {
    var i = justAtomSlotHash(a) & mask
    while t[Int(i)] >= 0 { i = (i &+ 1) & mask }
    t[Int(i)] = idx
    justHashUsed(t).pointee &+= 1
}
/// Room for one more entry at load <= 1/2.
@inline(__always) nonisolated private func justHashHasRoom(_ s: UnsafeMutablePointer<JustShape>) -> Bool {
    guard let t = s.pointee.hash else { return false }
    return (Int(justHashUsed(t).pointee) + 1) * 2 <= Int(s.pointee.hashMask) + 1
}
nonisolated private func justFreeHash(_ t: UnsafeMutablePointer<Int32>?) { if let t { (t - 2).deallocate() } }
/// A fresh table owned by `s`, sized for `room` entries (load 1/2), holding s's keys.
nonisolated private func justShapeBuildHash(_ s: UnsafeMutablePointer<JustShape>, room: Int) {
    let n = Int(s.pointee.count)
    var size = 16
    while size < room * 2 { size <<= 1 }
    let raw = UnsafeMutablePointer<Int32>.allocate(capacity: size + 2)
    raw.initialize(repeating: -1, count: size + 2)
    let t = raw + 2
    justHashUsed(t).pointee = 0
    let mask = UInt32(size - 1)
    let at = s.pointee.atoms.unsafelyUnwrapped
    var i = 0
    while i < n { if at[i] != 0 { justHashInsert(t, mask, at[i], Int32(i)) }; i &+= 1 }
    if s.pointee.flags & justShapeOwnsHash != 0 { justFreeHash(s.pointee.hash) }
    s.pointee.hash = t
    s.pointee.hashMask = mask
    s.pointee.flags |= justShapeOwnsHash
}
nonisolated private func justShapeDropHash(_ s: UnsafeMutablePointer<JustShape>) {
    if s.pointee.flags & justShapeOwnsHash != 0 { justFreeHash(s.pointee.hash) }
    s.pointee.hash = nil
    s.pointee.hashMask = 0
    s.pointee.flags &= ~justShapeOwnsHash
}

/// Index of `a` in `s`, -1 absent. Linear backwards scan for count <= 8, hashed above (every shape with more
/// than 8 entries has a table: built or shared when the shape is made, kept current on dictionaries). No call on
/// any path: this is inlined into the VM loop, where a call changes its register allocation (+4 % instructions).
@inline(__always) nonisolated func justShapeFind(_ s: UnsafeMutablePointer<JustShape>, _ a: JustAtom) -> Int32 {
    let n = Int(s.pointee.count)
    guard n > 0, let at = s.pointee.atoms else { return -1 }
    if let t = s.pointee.hash {
        let mask = s.pointee.hashMask
        var j = justAtomSlotHash(a) & mask
        while true {
            let e = t[Int(j)]
            if e < 0 { return -1 }
            if Int(e) < n && at[Int(e)] == a { return e }
            j = (j &+ 1) & mask
        }
    }
    var i = n &- 1
    while i >= 0 { if at[i] == a { return Int32(i) }; i &-= 1 }
    return -1
}

/// The stored flags (low 8 bits of JP) of property `index`.
@inline(__always) nonisolated func justShapePropFlags(_ s: UnsafeMutablePointer<JustShape>, _ index: Int32) -> UInt8 {
    s.pointee.propFlags.unsafelyUnwrapped[Int(index)]
}
/// The key at `index`; 0 (JA.null) for a dictionary hole.
@inline(__always) nonisolated func justShapeKeyAt(_ s: UnsafeMutablePointer<JustShape>, _ index: Int32) -> JustAtom {
    s.pointee.atoms.unsafelyUnwrapped[Int(index)]
}
@inline(__always) nonisolated func justShapeIsDict(_ s: UnsafeMutablePointer<JustShape>) -> Bool {
    s.pointee.flags & JustShapeFlags.isDict != 0
}

// MARK: Tree shapes

/// hasAccessors / hasLazy / sealed / frozen recomputed from the per-property flags.
nonisolated private func justShapeSummary(_ s: UnsafeMutablePointer<JustShape>) {
    var f = s.pointee.flags & ~(JustShapeFlags.hasAccessors | JustShapeFlags.hasLazy | JustShapeFlags.sealed | JustShapeFlags.frozen | JustShapeFlags.needsIntegrityCheck)
    var sealed = true, frozen = true
    let n = Int(s.pointee.count)
    if n > 0 {
        let at = s.pointee.atoms.unsafelyUnwrapped, pf = s.pointee.propFlags.unsafelyUnwrapped
        for i in 0..<n where at[i] != 0 {
            let p = UInt32(pf[i]), k = p & JP.kindMask
            if k == JP.kindAccessor { f |= JustShapeFlags.hasAccessors }
            if k == JP.kindLazy { f |= JustShapeFlags.hasLazy }
            if p & JP.configurable != 0 { sealed = false; frozen = false }
            if k != JP.kindAccessor && p & JP.writable != 0 { frozen = false }
        }
    }
    if f & JustShapeFlags.nonExtensible != 0 {
        if sealed { f |= JustShapeFlags.sealed }
        if frozen { f |= JustShapeFlags.frozen }
    }
    s.pointee.flags = f
}

@inline(__always) nonisolated private func justKindBits(_ flags: UInt8) -> UInt32 {
    let k = UInt32(flags) & JP.kindMask
    return k == JP.kindAccessor ? JustShapeFlags.hasAccessors : k == JP.kindLazy ? JustShapeFlags.hasLazy : 0
}

/// A shape `parent` + one (atom, flags) edge, or a root (parent nil). Immortal (heap.allShapes).
/// A symbol / private-name key is kept alive for the life of the shape (justSymbolKeep, D3).
nonisolated func justNewShape(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, parent: UnsafeMutablePointer<JustShape>?,
                              atom: JustAtom, flags: UInt8 = UInt8(JP.cwe), classKey: UInt16 = 0) -> UnsafeMutablePointer<JustShape> {
    let s = UnsafeMutablePointer<JustShape>.allocate(capacity: 1)
    let pc = parent.map { Int($0.pointee.count) } ?? 0
    let n = parent == nil ? 0 : pc + 1
    var atoms: UnsafeMutablePointer<JustAtom>? = nil
    var pflags: UnsafeMutablePointer<UInt8>? = nil
    var sflags: UInt32 = 0
    if let p = parent {
        sflags = (p.pointee.flags & justShapeInherited) | justKindBits(flags)
        if let pa = p.pointee.atoms, justKeysHeader(pa)[1] == Int32(pc), Int32(pc) < justKeysHeader(pa)[0] {
            // The parent's buffer has room right after its last entry and no other child claimed it: share.
            atoms = pa; pflags = p.pointee.propFlags
            justKeysHeader(pa)[1] = Int32(n)
        } else {
            let (a, f) = justAllocKeys(justKeysCapFor(n))
            if let pa = p.pointee.atoms { a.update(from: pa, count: pc) }
            if let pf = p.pointee.propFlags { f.update(from: pf, count: pc) }
            justKeysHeader(a)[1] = Int32(n)
            atoms = a; pflags = f
            sflags |= justShapeOwnsKeys
        }
        atoms.unsafelyUnwrapped[pc] = atom
        pflags.unsafelyUnwrapped[pc] = flags
        justSymbolKeep(h, atom)
    }
    if let p = proto { p.pointee.rc &+= 1 }
    s.initialize(to: JustShape(rc: 0, count: Int32(n), flags: sflags, classKey: parent?.pointee.classKey ?? classKey,
                               edgeFlags: flags, edgeOp: JustShapeOp.add.rawValue, proto: proto, atoms: atoms,
                               propFlags: pflags, hash: nil, hashMask: 0, edgeAtom: atom, parent: parent,
                               firstChild: nil, nextSibling: nil, enumCache: nil))
    if let p = parent {
        // Hand the parent's lookup table down when the new key still fits (one table per chain, not per shape).
        if n > Int(justShapeLinearMax) {
            if justHashHasRoom(p) {
                let t = p.pointee.hash.unsafelyUnwrapped
                justHashInsert(t, p.pointee.hashMask, atom, Int32(pc))
                s.pointee.hash = t; s.pointee.hashMask = p.pointee.hashMask
            } else {
                justShapeBuildHash(s, room: n * 2)       // doubling: a chain rebuilds O(log n) times
            }
        }
        s.pointee.nextSibling = p.pointee.firstChild
        p.pointee.firstChild = s
    }
    h.pointee.allShapes.append(s)
    return s
}

/// A same-count child of `s` (reconfigure / integrity edge): its own copy of the keys with `apply` run on it.
nonisolated private func justNewSiblingShape(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>, op: JustShapeOp,
                                             atom: JustAtom, flags: UInt8, extraShapeFlags: UInt32,
                                             _ apply: (UnsafeMutablePointer<UInt8>, Int) -> Void) -> UnsafeMutablePointer<JustShape> {
    let n = Int(s.pointee.count)
    var atoms: UnsafeMutablePointer<JustAtom>? = nil
    var pflags: UnsafeMutablePointer<UInt8>? = nil
    var sflags = (s.pointee.flags & justShapeInherited) | extraShapeFlags
    if n > 0 {
        let (a, f) = justAllocKeys(justKeysCapFor(n))
        a.update(from: s.pointee.atoms.unsafelyUnwrapped, count: n)
        f.update(from: s.pointee.propFlags.unsafelyUnwrapped, count: n)
        justKeysHeader(a)[1] = Int32(n)
        apply(f, n)
        atoms = a; pflags = f
        sflags |= justShapeOwnsKeys
    }
    if let p = s.pointee.proto { p.pointee.rc &+= 1 }
    let c = UnsafeMutablePointer<JustShape>.allocate(capacity: 1)
    c.initialize(to: JustShape(rc: 0, count: Int32(n), flags: sflags, classKey: s.pointee.classKey, edgeFlags: flags,
                               edgeOp: op.rawValue, proto: s.pointee.proto, atoms: atoms, propFlags: pflags, hash: nil,
                               hashMask: 0, edgeAtom: atom, parent: s, firstChild: nil, nextSibling: s.pointee.firstChild,
                               enumCache: nil))
    if let t = s.pointee.hash {                      // same keys at the same indices: share the table
        c.pointee.hash = t; c.pointee.hashMask = s.pointee.hashMask
    }
    s.pointee.firstChild = c
    justShapeSummary(c)
    h.pointee.allShapes.append(c)
    return c
}

/// Most shapes have few children and stay on the linked-list path. Broad shapes (notably the Object root)
/// otherwise scan hundreds of nodes for every repeated transition, including creating an arguments object.
nonisolated private let justShapeEdgeCacheSize = 4_096
nonisolated private let justShapeEdgeCacheBytes = justShapeEdgeCacheSize * MemoryLayout<UnsafeMutablePointer<JustShape>?>.stride

@inline(__always) nonisolated private func justMatchesEdge(_ edge: UnsafeMutablePointer<JustShape>, _ a: JustAtom,
                                                            _ flags: UInt8, _ op: UInt8) -> Bool {
    edge.pointee.edgeAtom == a && edge.pointee.edgeFlags == flags && edge.pointee.edgeOp == op
}

@inline(__always) nonisolated private func justFindEdge(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>,
                                                       _ a: JustAtom, _ flags: UInt8, _ op: UInt8) -> UnsafeMutablePointer<JustShape>? {
    var cursor = s.pointee.firstChild
    var shortSearch = 8
    while let child = cursor {
        if justMatchesEdge(child, a, flags, op) { return child }
        cursor = child.pointee.nextSibling
        shortSearch &-= 1
        if _slowPath(shortSearch == 0), let cursor {
            return justFindDeepEdge(h, s, cursor, a, flags, op)
        }
    }
    return nil
}

/// Cache only repeated deep transitions. Collisions fall back to the existing list. Tree shape records keep
/// their address for the life of the heap, including retired shapes, so a borrowed pointer cannot alias a new edge.
@inline(never) nonisolated private func justFindDeepEdge(_ h: JustHeapPtr, _ parent: UnsafeMutablePointer<JustShape>,
                                                          _ start: UnsafeMutablePointer<JustShape>, _ atom: JustAtom,
                                                          _ flags: UInt8, _ op: UInt8) -> UnsafeMutablePointer<JustShape>? {
    let hash = (UInt(bitPattern: parent) >> 4) ^ (UInt(atom) &* 0x9E37_79B1) ^ (UInt(flags) &* 33) ^ (UInt(op) << 8)
    let index = Int(hash & UInt(justShapeEdgeCacheSize - 1))
    if let hit = h.pointee.shapeEdgeCache?[index], hit.pointee.parent == parent,
       justMatchesEdge(hit, atom, flags, op) { return hit }
    var next: UnsafeMutablePointer<JustShape>? = start
    while let child = next {
        if justMatchesEdge(child, atom, flags, op) {
            if let cache = h.pointee.shapeEdgeCache {
                cache[index] = child
            } else if justMemoryFits(h, justShapeEdgeCacheBytes) {
                let cache = justAlloc(h, bytes: justShapeEdgeCacheBytes)
                    .bindMemory(to: UnsafeMutablePointer<JustShape>?.self, capacity: justShapeEdgeCacheSize)
                cache.initialize(repeating: nil, count: justShapeEdgeCacheSize)
                cache[index] = child
                h.pointee.shapeEdgeCache = cache
            }
            return child
        }
        next = child.pointee.nextSibling
    }
    return nil
}

nonisolated func justRootShape(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, classKey: UInt16 = 0) -> UnsafeMutablePointer<JustShape> {
    let key = UInt64(UInt(bitPattern: proto)) | UInt64(classKey) << 48     // pointers are below 2^48; UInt64 (arm64_32)
    // PERF-OBJCREATE: `Object.create(proto)` in a loop asks for the same root every time (no hashing).
    if let s = h.pointee.rootShapeLast, h.pointee.rootShapeLastKey == key { return s }
    if let s = h.pointee.rootShapes[key] {
        h.pointee.rootShapeLastKey = key; h.pointee.rootShapeLast = s
        return s
    }
    // An object becoming a prototype leaves dictionary mode so proto-chain ICs can cache through it (D24).
    if let p = proto, justShapeIsDict(p.pointee.shape), h.pointee.classes[Int(p.pointee.classID)].exotic == nil {
        justMakeFast(h, p)
    }
    let s = justNewShape(h, proto: proto, parent: nil, atom: JA.null, classKey: classKey)
    h.pointee.rootShapes[key] = s
    return s
}

/// Add-transition (cached). Flags = low 8 bits of JP. `s` must not be a dictionary (use justShapeAddOwn on objects).
nonisolated func justShapeAdd(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>, _ a: JustAtom, _ flags: UInt8) -> UnsafeMutablePointer<JustShape> {
    assert(!justShapeIsDict(s), "justShapeAdd on a dictionary shape")
    if let ch = justFindEdge(h, s, a, flags, JustShapeOp.add.rawValue) { return ch }
    return justNewShape(h, proto: s.pointee.proto, parent: s, atom: a, flags: flags)
}

/// The prototype's transition: an ordinary data property (writable, enumerable, configurable).
@inline(__always) nonisolated func justShapeChild(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>, _ a: JustAtom) -> UnsafeMutablePointer<JustShape> {
    justShapeAdd(h, s, a, UInt8(JP.cwe))
}

/// Property `index` re-flagged to `flags` (cached transition). A dictionary shape is changed in place and returned.
nonisolated func justShapeReconfigure(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>, index: Int32, _ flags: UInt8) -> UnsafeMutablePointer<JustShape> {
    precondition(index >= 0 && index < s.pointee.count)
    if justShapePropFlags(s, index) == flags { return s }
    if justShapeIsDict(s) {
        s.pointee.propFlags.unsafelyUnwrapped[Int(index)] = flags
        justShapeSummary(s)
        return s
    }
    let a = justShapeKeyAt(s, index)
    if let ch = justFindEdge(h, s, a, flags, JustShapeOp.reconfigure.rawValue) { return ch }
    return justNewSiblingShape(h, s, op: .reconfigure, atom: a, flags: flags, extraShapeFlags: 0) { f, _ in f[Int(index)] = flags }
}

/// The per-property flags after an integrity op (quickjs JS_PreventExtensions / js_object_seal).
@inline(__always) nonisolated private func justIntegrityFlags(_ p: UInt8, _ op: JustShapeOp) -> UInt8 {
    switch op {
    case .seal: return p & ~UInt8(JP.configurable)
    case .freeze:
        let k = UInt32(p) & JP.kindMask
        return k == JP.kindAccessor ? p & ~UInt8(JP.configurable) : p & ~UInt8(JP.configurable | JP.writable)
    default: return p
    }
}

/// DOM-15 (D89): lazy (kind 2) entry `index` of `s` made real IN PLACE: its stored flags become `flags` (data kind,
/// same attributes), seen by every shape that shares the flag buffer. The one exception to "tree shapes are
/// immutable", sound because (1) lazy entries are only made by LazyGlobal on a realm's global, so the shapes sharing
/// that buffer are the global's own chain (lazy flags are on no other object's transition path); (2) nothing caches
/// a lazy entry (IC fills, global cells and enum caches require data kind, and refuse `hasLazy`), so no cached
/// answer changes; (3) the key, index and attributes stay, only the kind leaves lazy. No new shape: a first touch
/// costs no shape bytes and invalidates no IC. `hasLazy` stays set (conservative) until `justShapeRefreshSummary`.
nonisolated func justShapeMaterializeLazyEntry(_ s: UnsafeMutablePointer<JustShape>, index: Int32, _ flags: UInt8) {
    precondition(index >= 0 && index < s.pointee.count && UInt32(justShapePropFlags(s, index)) & JP.kindMask == JP.kindLazy
                 && UInt32(flags) & JP.kindMask != JP.kindLazy, "justShapeMaterializeLazyEntry: not a lazy entry")
    s.pointee.propFlags.unsafelyUnwrapped[Int(index)] = flags
}
/// Recomputes `s`'s hasAccessors / hasLazy / sealed / frozen summary (after in-place lazy materialisation).
nonisolated func justShapeRefreshSummary(_ s: UnsafeMutablePointer<JustShape>) { justShapeSummary(s) }

/// preventExtensions / seal / freeze (cached transitions). Returns `s` when nothing changes. Dictionaries: in place.
nonisolated func justShapeIntegrity(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>, _ op: JustShapeOp) -> UnsafeMutablePointer<JustShape> {
    precondition(op != .add && op != .reconfigure, "justShapeIntegrity: not an integrity op")
    let n = Int(s.pointee.count)
    var changes = s.pointee.flags & JustShapeFlags.nonExtensible == 0
    if !changes && n > 0 {
        let pf = s.pointee.propFlags.unsafelyUnwrapped
        for i in 0..<n where justIntegrityFlags(pf[i], op) != pf[i] { changes = true; break }
    }
    if !changes { return s }
    if justShapeIsDict(s) {
        if n > 0 {
            let pf = s.pointee.propFlags.unsafelyUnwrapped
            for i in 0..<n { pf[i] = justIntegrityFlags(pf[i], op) }
        }
        s.pointee.flags |= JustShapeFlags.nonExtensible
        justShapeSummary(s)
        return s
    }
    if let ch = justFindEdge(h, s, 0, 0, op.rawValue) { return ch }
    return justNewSiblingShape(h, s, op: op, atom: 0, flags: 0, extraShapeFlags: JustShapeFlags.nonExtensible) { f, n in
        for i in 0..<n { f[i] = justIntegrityFlags(f[i], op) }
    }
}

/// The tree shape for (proto, classKey) holding `atoms`/`flags` (holes and index `skip` left out), then made
/// non-extensible if `nonExtensible`. Transitions are cached, so equal inputs give the same shape.
nonisolated private func justShapeBuildFast(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, classKey: UInt16,
                                            _ src: UnsafeMutablePointer<JustShape>, skip: Int32 = -1) -> UnsafeMutablePointer<JustShape> {
    var t = justRootShape(h, proto: proto, classKey: classKey)
    let n = Int(src.pointee.count)
    if n > 0 {
        let at = src.pointee.atoms.unsafelyUnwrapped, pf = src.pointee.propFlags.unsafelyUnwrapped
        for i in 0..<n where at[i] != 0 && i != Int(skip) { t = justShapeAdd(h, t, at[i], pf[i]) }
    }
    if src.pointee.flags & JustShapeFlags.nonExtensible != 0 { t = justShapeIntegrity(h, t, .preventExtensions) }
    if src.pointee.flags & JustShapeFlags.guarded != 0 { t = justShapeGuard(h, t) }
    return t
}

/// The same keys with the `guarded` flag (MISC-02): a protector holder's own shape. Transitions inherit the flag, so
/// the holder keeps it through adds, reconfigures, integrity ops, rebuilds and the switch to a dictionary; no other
/// object reaches the guarded subtree (roots are per prototype). Dictionaries are flagged in place.
nonisolated func justShapeGuard(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>) -> UnsafeMutablePointer<JustShape> {
    if s.pointee.flags & JustShapeFlags.guarded != 0 { return s }
    if justShapeIsDict(s) { s.pointee.flags |= JustShapeFlags.guarded; return s }
    if let ch = justFindEdge(h, s, 0, 0, JustShapeOp.guardWrites.rawValue) { return ch }
    return justNewSiblingShape(h, s, op: .guardWrites, atom: 0, flags: 0, extraShapeFlags: JustShapeFlags.guarded) { _, _ in }
}
/// Puts `o` on a guarded shape: every write, define or delete of its own properties takes a cold path that calls
/// `justGuardedWrite`; the ICs never cache a guarded shape for a write.
nonisolated func justObjectGuard(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    justObjectSetShape(o, justShapeGuard(h, o.pointee.shape))
}

/// The same keys and flags with another [[Prototype]]. Dictionaries: in place (the old proto is released).
nonisolated func justShapeSetProto(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>, _ proto: UnsafeMutablePointer<JustObject>?) -> UnsafeMutablePointer<JustShape> {
    if s.pointee.proto == proto { return s }
    if justShapeIsDict(s) {
        if let p = proto { p.pointee.rc &+= 1 }
        let old = s.pointee.proto
        s.pointee.proto = proto
        if let o = old { justFree(h, .obj(o)) }
        return s
    }
    return justShapeBuildFast(h, proto: proto, classKey: s.pointee.classKey, s)
}

// MARK: Objects on shapes

/// Moves `o` onto `ns` (shape counts adjusted). A dictionary shape left behind must already be freed or reused.
@inline(__always) nonisolated func justObjectSetShape(_ o: UnsafeMutablePointer<JustObject>, _ ns: UnsafeMutablePointer<JustShape>) {
    let old = o.pointee.shape
    if old == ns { return }
    ns.pointee.rc &+= 1
    old.pointee.rc &-= 1
    o.pointee.shape = ns
}

/// Object-level wrappers for CORE-06/07: they handle dictionary and tree shapes alike.
nonisolated func justObjectReconfigure(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, index: Int32, _ flags: UInt8) {
    justObjectSetShape(o, justShapeReconfigure(h, o.pointee.shape, index: index, flags))
}
nonisolated func justObjectIntegrity(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ op: JustShapeOp) {
    justObjectSetShape(o, justShapeIntegrity(h, o.pointee.shape, op))
}
nonisolated func justObjectSetProto(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ proto: UnsafeMutablePointer<JustObject>?) {
    // MISC-02: a protector holder's new prototype may answer `next` / `return` (VM/Iteration.swift).
    if o.pointee.shape.pointee.flags & JustShapeFlags.guarded != 0 { justGuardedWrite(h, o, JA.return_) }
    justObjectSetShape(o, justShapeSetProto(h, o.pointee.shape, proto))
}

/// Room for slot `idx` (cold: the dictionary and rebuild paths; the VM's add path is justAppendSlot).
nonisolated private func justEnsureSlot(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ idx: Int32) {
    let out = idx &- 4
    if out < Int32(bitPattern: o.pointee.slotCap) { return }
    var ncap: UInt32 = o.pointee.slotCap == 0 ? 4 : o.pointee.slotCap &* 2
    while Int32(bitPattern: ncap) <= out { ncap &*= 2 }
    let ns = justAllocSlots(h, ncap)
    if let old = o.pointee.slots {
        ns.update(from: old, count: Int(o.pointee.slotCap))
        justReleaseSlots(h, old, o.pointee.slotCap)
    }
    o.pointee.slots = ns
    o.pointee.slotCap = ncap
}

/// Does `o` serve as some shape's [[Prototype]] (has an ordinary root shape)? Cold: the count threshold only.
nonisolated private func justIsPrototypeObject(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    h.pointee.rootShapes[UInt64(UInt(bitPattern: o))] != nil
}

/// Objects that keep tree shapes on delete and count (their caches outlive any dictionary): the global object,
/// whose getVar/putVar caches the VM fills without a dictionary check.
@inline(__always) nonisolated private func justStaysFast(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.classID == JustClass.global.rawValue
}

/// Add a new own property `a` (absent; the caller checked extensibility). `v` is moved in.
/// Tree shapes take the cached add transition; a non-prototype object adding its 257th key, and any
/// dictionary object, grow a dictionary shape in place.
nonisolated func justShapeAddOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ flags: UInt8, _ v: JustValue) {
    let s = o.pointee.shape
    if !justShapeIsDict(s) {
        if s.pointee.count < justShapeDictCount || justStaysFast(o) || justIsPrototypeObject(h, o) {
            justAppendSlot(h, o, justShapeAdd(h, s, a, flags), v)
            return
        }
        justMakeDictionary(h, o)
    }
    justDictAppend(h, o, a, flags, v)
}

nonisolated private func justDictAppend(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ flags: UInt8, _ v: JustValue) {
    let d = o.pointee.shape
    let n = Int(d.pointee.count)
    let cap = Int(justShapeKeyCap(d))
    if n >= cap {
        let (na, nf) = justAllocKeys(max(8, cap * 2))
        if n > 0 {
            na.update(from: d.pointee.atoms.unsafelyUnwrapped, count: n)
            nf.update(from: d.pointee.propFlags.unsafelyUnwrapped, count: n)
        }
        justKeysHeader(na)[1] = d.pointee.atoms.map { justKeysHeader($0)[1] } ?? 0
        justFreeKeys(d.pointee.atoms, d.pointee.propFlags)
        d.pointee.atoms = na; d.pointee.propFlags = nf
        justShapeDropHash(d)
    }
    d.pointee.atoms.unsafelyUnwrapped[n] = a
    d.pointee.propFlags.unsafelyUnwrapped[n] = flags
    d.pointee.count = Int32(n + 1)
    d.pointee.flags |= justKindBits(flags)
    if n + 1 > Int(justShapeLinearMax) {
        if justHashHasRoom(d) { justHashInsert(d.pointee.hash.unsafelyUnwrapped, d.pointee.hashMask, a, Int32(n)) }
        else { justShapeBuildHash(d, room: max(Int(justShapeKeyCap(d)), (n + 1) * 2)) }
    }
    justSymbolKeep(h, a)
    justEnsureSlot(h, o, Int32(n))
    justSlot(o, n).pointee = v
}

/// Moves `o` to a private dictionary shape (delete of a non-last key, > 256 props).
nonisolated func justMakeDictionary(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let s = o.pointee.shape
    if justShapeIsDict(s) { return }
    let n = Int(s.pointee.count)
    let (a, f) = justAllocKeys(max(8, n + (n >> 1)))
    if n > 0 {
        a.update(from: s.pointee.atoms.unsafelyUnwrapped, count: n)
        f.update(from: s.pointee.propFlags.unsafelyUnwrapped, count: n)
    }
    justKeysHeader(a)[1] = 0                                 // dictionary: holes
    if let p = s.pointee.proto { p.pointee.rc &+= 1 }
    let d = UnsafeMutablePointer<JustShape>.allocate(capacity: 1)
    d.initialize(to: JustShape(rc: 1, count: Int32(n), flags: (s.pointee.flags & justShapeInherited) | JustShapeFlags.isDict,
                               classKey: s.pointee.classKey, edgeFlags: 0, edgeOp: 0, proto: s.pointee.proto, atoms: a,
                               propFlags: f, hash: nil, hashMask: 0, edgeAtom: 0, parent: nil, firstChild: nil,
                               nextSibling: nil, enumCache: nil))
    if n > Int(justShapeLinearMax) { justShapeBuildHash(d, room: Int(justShapeKeyCap(d))) }
    s.pointee.rc &-= 1
    o.pointee.shape = d
}

/// Frees a dictionary shape whose object died (Free.swift) or left dictionary mode. Releases its proto.
nonisolated func justFreeDictShape(_ h: JustHeapPtr, _ d: UnsafeMutablePointer<JustShape>) {
    justFreeKeys(d.pointee.atoms, d.pointee.propFlags)
    justShapeDropHash(d)
    let p = d.pointee.proto
    d.deallocate()
    if let p { justFree(h, .obj(p)) }
}

/// quickjs compact_properties: squeeze the holes out of a dictionary object (keys and slots keep their order).
nonisolated private func justDictCompact(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let d = o.pointee.shape
    let n = Int(d.pointee.count)
    let at = d.pointee.atoms.unsafelyUnwrapped, pf = d.pointee.propFlags.unsafelyUnwrapped
    var j = 0
    for i in 0..<n where at[i] != 0 {
        if i != j { at[j] = at[i]; pf[j] = pf[i]; justSlot(o, j).pointee = justSlot(o, i).pointee }
        j &+= 1
    }
    var k = j
    while k < n { justSlot(o, k).pointee = .undefined; k &+= 1 }
    d.pointee.count = Int32(j)
    justKeysHeader(at)[1] = 0
    if j > Int(justShapeLinearMax) { justShapeBuildHash(d, room: Int(justShapeKeyCap(d))) } else { justShapeDropHash(d) }
}

/// A dictionary object back on a tree shape (holes compacted first). Used when it becomes a prototype.
nonisolated func justMakeFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let d = o.pointee.shape
    guard justShapeIsDict(d) else { return }
    justDictCompact(h, o)
    let t = justShapeBuildFast(h, proto: d.pointee.proto, classKey: d.pointee.classKey, d)
    t.pointee.rc &+= 1
    o.pointee.shape = t
    justFreeDictShape(h, d)
}

/// Removes own property `index` from `o` (rewind to parent if last, else dictionary). Frees the slot value.
nonisolated func justShapeDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, index: Int32) {
    let s = o.pointee.shape
    let n = s.pointee.count
    precondition(index >= 0 && index < n)
    let sp = justSlot(o, Int(index))
    let old = sp.pointee
    sp.pointee = .undefined
    if !justShapeIsDict(s) {
        if index == n &- 1, s.pointee.edgeOp == JustShapeOp.add.rawValue, let p = s.pointee.parent {
            justObjectSetShape(o, p)                       // the last-added key: rewind (common deletes stay fast)
            justFree(h, old)
            return
        }
        if justStaysFast(o) {
            // Rebuild on the tree without the key and close the slot gap (the global object never goes dictionary).
            let t = justShapeBuildFast(h, proto: s.pointee.proto, classKey: s.pointee.classKey, s, skip: index)
            var i = Int(index)
            while i < Int(n) - 1 { justSlot(o, i).pointee = justSlot(o, i + 1).pointee; i &+= 1 }
            justSlot(o, Int(n) - 1).pointee = .undefined
            justObjectSetShape(o, t)
            justFree(h, old)
            return
        }
        justMakeDictionary(h, o)
    }
    let d = o.pointee.shape
    let at = d.pointee.atoms.unsafelyUnwrapped
    at[Int(index)] = 0
    d.pointee.propFlags.unsafelyUnwrapped[Int(index)] = 0
    let hd = justKeysHeader(at)
    if index == d.pointee.count &- 1 {
        d.pointee.count &-= 1                               // a trailing entry: just shorten (and drop trailing holes)
        while d.pointee.count > 0 && at[Int(d.pointee.count) - 1] == 0 { d.pointee.count &-= 1; hd[1] &-= 1 }
    } else {
        hd[1] &+= 1
        if hd[1] >= 8 && hd[1] >= d.pointee.count / 2 { justDictCompact(h, o) }
    }
    // Removing the last configurable or writable property can make a non-extensible object sealed or frozen.
    d.pointee.flags |= JustShapeFlags.needsIntegrityCheck
    justFree(h, old)
}

// MARK: Enumerable-key cache (D26)

/// The cache a tree shape keeps for for-in / Object.keys / entries / values / assign / spread / JSON.stringify:
/// the own enumerable string keys (index keys ascending, then strings in insertion order; no symbols, no private
/// names) as a shared JustKeyList, plus the [[Prototype]] chain's shapes when the cache was built, valid for
/// for-in only while each prototype still has a shape with no enumerable string keys.
nonisolated struct JustEnumCache {
    var keys: UnsafeMutablePointer<JustKeyList>   // +1 held by the cache
    var protoCount: Int32                         // shapes recorded below; -1 = the chain is not cacheable for for-in
    var protoCap: Int32
    var own: UInt32                               // PERF-SPREAD: JustEnumOwn summary of ALL the shape's own keys
    var pad: UInt32
    /// PERF-OBJCREATE: the (tree) shape the shape's [[Prototype]] had when Object.assign last proved that none of
    /// this shape's keys exists on the prototype chain, for a chain of exactly that one ordinary object (a tree shape
    /// fixes its keys and its own null prototype). nil = not proven. See justAssignChainClear (FastKeys.swift).
    var clearProto: UnsafeMutablePointer<JustShape>? = nil
    // protoCap shape pointers follow
}
/// PERF-SPREAD: what a shape's own keys are, beyond the cached enumerable strings (CopyDataProperties / assign fast
/// paths). `plainData`: every own key is a string or symbol (no private name) on an enumerable writable configurable
/// data property, so the key list is exactly [[OwnPropertyKeys]] and every value is a slot read.
nonisolated enum JustEnumOwn {
    static let plainData: UInt32 = 1       // all own properties: cwe data, no private names
    static let symbols: UInt32 = 2         // some own key is a symbol
    static let indices: UInt32 = 4         // some own key is an index (the cached list puts them first)
}
@inline(__always) nonisolated func justEnumCacheProtoShapes(_ c: UnsafeMutablePointer<JustEnumCache>) -> UnsafeMutablePointer<UnsafeMutablePointer<JustShape>?> {
    (UnsafeMutableRawPointer(c) + MemoryLayout<JustEnumCache>.stride).assumingMemoryBound(to: UnsafeMutablePointer<JustShape>?.self)
}
/// The shared own-key list (borrowed: retain it to keep it past the shape, as a for-in iterator does).
@inline(__always) nonisolated func justEnumCacheKeys(_ c: UnsafeMutableRawPointer) -> UnsafeMutablePointer<JustKeyList> {
    c.assumingMemoryBound(to: JustEnumCache.self).pointee.keys
}

/// An object whose own keys are its shape's keys (no elements, no exotic hooks, nothing pending to materialise).
@inline(__always) nonisolated private func justEnumPlain(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let cls = o.pointee.classID
    if h.pointee.classes[Int(cls)].exotic != nil { return false }
    if cls == JustClass.array.rawValue || cls == JustClass.arguments.rawValue || cls == JustClass.mappedArguments.rawValue { return false }
    if o.pointee.flags & JustObjFlags.membersPending != 0 { return false }
    let f = o.pointee.shape.pointee.flags
    return f & (JustShapeFlags.isDict | JustShapeFlags.hasLazy) == 0
}

nonisolated private func justShapeHasEnumerableString(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>) -> Bool {
    let n = Int(s.pointee.count)
    guard n > 0 else { return false }
    let at = s.pointee.atoms.unsafelyUnwrapped, pf = s.pointee.propFlags.unsafelyUnwrapped
    for i in 0..<n where at[i] != 0 && UInt32(pf[i]) & JP.enumerable != 0 {
        if justAtomIsIndex(at[i]) || justAtomKind(h, at[i]) == .string { return true }
    }
    return false
}

/// Walks `o`'s chain; records the prototypes' shapes into `out` (capacity `cap`). -1 when some prototype has
/// enumerable string keys or keys the shape does not describe; else the chain length (may exceed cap).
nonisolated private func justEnumProtoScan(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                           _ out: UnsafeMutablePointer<UnsafeMutablePointer<JustShape>?>?, _ cap: Int) -> Int {
    var n = 0
    var p = o.pointee.shape.pointee.proto
    while let q = p {
        if !justEnumPlain(h, q) || justShapeHasEnumerableString(h, q.pointee.shape) { return -1 }
        if let out, n < cap { out[n] = q.pointee.shape }
        n &+= 1
        p = q.pointee.shape.pointee.proto
    }
    return n
}

/// The enumerable-string-key cache (D26), built on first use and kept by the (immortal) shape. nil = no cache:
/// callers take the generic own-keys path (dictionaries, exotic and array-like objects, lazy properties).
nonisolated func justEnumCache(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutableRawPointer? {
    guard justEnumPlain(h, o) else { return nil }
    let s = o.pointee.shape
    if let c = s.pointee.enumCache { return c }
    // Own keys in [[OwnPropertyKeys]] order.
    let n = Int(s.pointee.count)
    var idx = 0, str = 0
    let tmp = UnsafeMutablePointer<JustAtom>.allocate(capacity: max(n, 1))
    defer { tmp.deallocate() }
    if n > 0 {
        let at = s.pointee.atoms.unsafelyUnwrapped, pf = s.pointee.propFlags.unsafelyUnwrapped
        for i in 0..<n where UInt32(pf[i]) & JP.enumerable != 0 {
            if let index = justElemIndexOf(h, at[i]) { tmp[idx] = index; idx &+= 1 }
        }
        // insertion sort of the index keys (few in practice)
        var i = 1
        while i < idx {
            let x = tmp[i]; var j = i &- 1
            while j >= 0 && tmp[j] > x { tmp[j &+ 1] = tmp[j]; j &-= 1 }
            tmp[j &+ 1] = x; i &+= 1
        }
        for i in 0..<idx { tmp[i] = justIndexAtom(h, tmp[i]) }
        str = idx
        for i in 0..<n where UInt32(pf[i]) & JP.enumerable != 0 && justElemIndexOf(h, at[i]) == nil && justAtomKind(h, at[i]) == .string {
            tmp[str] = at[i]; str &+= 1
        }
    }
    var own: UInt32 = JustEnumOwn.plainData
    if n > 0 {
        let at = s.pointee.atoms.unsafelyUnwrapped, pf = s.pointee.propFlags.unsafelyUnwrapped
        for i in 0..<n {
            if UInt32(pf[i]) & (JP.kindMask | JP.cwe) != JP.cwe { own &= ~JustEnumOwn.plainData }
            if justElemIndexOf(h, at[i]) != nil { own |= JustEnumOwn.indices; continue }
            switch justAtomKind(h, at[i]) {
            case .string: break
            case .symbol: own |= JustEnumOwn.symbols
            default: own &= ~JustEnumOwn.plainData
            }
        }
    }
    let list = justNewKeyList(h, nil, str, consume: true)
    let keys = justKeyListKeys(list)
    for i in 0..<str { keys[i] = justAtomToValue(h, tmp[i]) }
    let depth = justEnumProtoScan(h, o, nil, 0)
    let cap = max(depth, 0)
    let raw = malloc(MemoryLayout<JustEnumCache>.stride + cap * 8)!
    let c = raw.bindMemory(to: JustEnumCache.self, capacity: 1)
    c.initialize(to: JustEnumCache(keys: list, protoCount: Int32(depth), protoCap: Int32(cap), own: own, pad: 0, clearProto: nil))
    if depth > 0 { _ = justEnumProtoScan(h, o, justEnumCacheProtoShapes(c), cap) }
    s.pointee.enumCache = raw
    return raw
}

/// PERF-SPREAD: the JustEnumOwn summary of the cache's shape.
@inline(__always) nonisolated func justEnumCacheOwn(_ c: UnsafeMutableRawPointer) -> UInt32 {
    c.assumingMemoryBound(to: JustEnumCache.self).pointee.own
}

/// for-in may use the cached keys as the whole enumeration: the chain still adds no enumerable string keys.
/// A changed chain is re-scanned (and the recorded shapes refreshed) before giving up.
nonisolated func justEnumCacheValidForIn(_ h: JustHeapPtr, _ craw: UnsafeMutableRawPointer, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let c = craw.assumingMemoryBound(to: JustEnumCache.self)
    let n = Int(c.pointee.protoCount)
    if n >= 0 {
        let ps = justEnumCacheProtoShapes(c)
        var p = o.pointee.shape.pointee.proto
        var i = 0
        var ok = true
        while let q = p {
            if i >= n || q.pointee.shape != ps[i] { ok = false; break }
            p = q.pointee.shape.pointee.proto; i &+= 1
        }
        if ok && i == n { return true }
    }
    let depth = justEnumProtoScan(h, o, nil, 0)
    if depth < 0 || depth > Int(c.pointee.protoCap) { return false }
    _ = justEnumProtoScan(h, o, justEnumCacheProtoShapes(c), depth)
    c.pointee.protoCount = Int32(depth)
    return true
}

// MARK: Teardown and stats

/// Heap teardown: dictionary shapes of objects still alive, then every tree shape with its buffers and caches.
nonisolated func justShapesDestroy(_ h: JustHeapPtr) {
    if let cache = h.pointee.shapeEdgeCache {
        justDealloc(h, UnsafeMutableRawPointer(cache), bytes: justShapeEdgeCacheBytes)
        h.pointee.shapeEdgeCache = nil
    }
    var o = h.pointee.gcHead
    while let p = o {
        let d = p.pointee.shape
        if justShapeIsDict(d) { justFreeKeys(d.pointee.atoms, d.pointee.propFlags); justShapeDropHash(d); d.deallocate() }
        o = p.pointee.gcNext
    }
    for s in h.pointee.allShapes {
        if s.pointee.flags & justShapeOwnsKeys != 0 { justFreeKeys(s.pointee.atoms, s.pointee.propFlags) }
        if s.pointee.flags & justShapeOwnsHash != 0 { justFreeHash(s.pointee.hash) }
        if let c = s.pointee.enumCache {
            justKeyListRelease(h, c.assumingMemoryBound(to: JustEnumCache.self).pointee.keys)
            free(c)
        }
        s.deallocate()
    }
    h.pointee.allShapes = []
}

/// FIX-02: a tree shape the cycle collector retires (its proto died: Cycles.swift) keeps only its record, which IC
/// compares need to stay ABA-safe. Everything else it owns goes now: the enum cache (a key-list payload record plus
/// the malloc'd cache), its key buffer and its lookup table. The collector retires EVERY shape over the dead proto in
/// the same run (no live object can sit on any of them), and buffers / tables are only ever shared down one tree
/// (one proto), so freeing the owners' blocks here leaves no live shape pointing into them; every retired shape is
/// cleared to count 0 with nil keys, so `justShapeFind` and the teardown / census walks of `allShapes` never touch
/// a freed block.
nonisolated func justShapeReleaseRetired(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>) {
    if let c = s.pointee.enumCache {
        s.pointee.enumCache = nil
        justKeyListRelease(h, c.assumingMemoryBound(to: JustEnumCache.self).pointee.keys)
        free(c)
    }
    justShapeDropHash(s)
    if s.pointee.flags & justShapeOwnsKeys != 0 { justFreeKeys(s.pointee.atoms, s.pointee.propFlags) }
    s.pointee.flags &= ~justShapeOwnsKeys
    s.pointee.atoms = nil
    s.pointee.propFlags = nil
    s.pointee.count = 0
}

/// Tree shapes and the key entries their buffers hold (the LargeObjectShape gate: linear, not quadratic).
nonisolated func justShapeStats(_ h: JustHeapPtr) -> (shapes: Int, keyCapacity: Int) {
    var cap = 0
    for s in h.pointee.allShapes where s.pointee.flags & justShapeOwnsKeys != 0 { cap += Int(justShapeKeyCap(s)) }
    return (h.pointee.allShapes.count, cap)
}

// MARK: Slot growth and own data properties (the prototype's paths)

/// Append a slot for a new own property and move to `newShape`. `v` is moved in.
@inline(__always) nonisolated func justAppendSlot(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                  _ newShape: UnsafeMutablePointer<JustShape>, _ v: JustValue) {
    let idx = o.pointee.shape.pointee.count
    let out = idx &- 4                      // index into the out-of-line block
    if out >= Int32(bitPattern: o.pointee.slotCap) {   // signed: in-object indices (< 4) never grow
        let ncap: UInt32 = o.pointee.slotCap == 0 ? 4 : o.pointee.slotCap &* 2
        let ns = justAllocSlots(h, ncap)
        if let old = o.pointee.slots {
            ns.update(from: old, count: Int(out))
            justReleaseSlots(h, old, o.pointee.slotCap)
        }
        o.pointee.slots = ns
        o.pointee.slotCap = ncap
    }
    justSlot(o, Int(idx)).pointee = v
    newShape.pointee.rc &+= 1
    o.pointee.shape.pointee.rc &-= 1
    o.pointee.shape = newShape
}

/// Add or overwrite an own data property (cold paths: globals, setup). `v` is moved in.
nonisolated func justSetOwn(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom, _ v: JustValue,
                            flags: UInt8 = UInt8(JP.cwe)) {
    let i = justShapeFind(o.pointee.shape, atom)
    if i >= 0 {
        let p = justSlot(o, Int(i))
        let old = p.pointee
        p.pointee = v
        justFree(h, old)
    } else {
        justShapeAddOwn(h, o, atom, flags, v)
    }
}
