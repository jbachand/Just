// IC.swift — CORE-18: the VM's inline caches, completed (docs/JUST_PORT.md §4 CORE-18).
//
// The prototype's IC is kept: one `JustIC` per property site, its index an instruction operand (Runtime/Code.swift,
// layout unchanged), a primary entry the VM arms test inline and up to `justPolyEntries` polymorphic entries. This
// file adds what the prototype left out, with the rules of JeffJS's `jeffJS_icFillDeep/icProtoHit/icPolyRead`:
//
//  * proto-chain reads at any depth (a cached site must still find the NEAREST definition: InterfaceShadowIC);
//  * add-transition writes that stay valid only while the prototype chain is unchanged (OrdinarySet: an inherited
//    read-only property or setter added later must refuse the add);
//  * polymorphic writes (miss path only: the inline write test stays one compare);
//  * a megamorphic stub cache per heap for read sites past the polymorphic entries;
//  * global property cells for getVar/putVar (the slot is the cell, revalidated by key, so a global object that
//    adds keys or goes dictionary never serves a stale slot);
//  * exotic refusal (D18: an object whose class has lookup hooks is never cached, nor is a dictionary shape);
//  * strict-mode [[Set]] with an exception return (JSC texts).
//
// Entry kinds (all pointers raw; tree shapes are immortal and hold +1 on their [[Prototype]], so every pointer an
// entry holds outlives it):
//   read site   holder == nil → own data slot `slot` of an object on `shape`.
//               holder != nil → data slot `slot` of `holder`, a prototype, while holder.shape == holderShape;
//                               depth >= 2: newShape = the JustICChain of the expected shapes of the prototypes in
//                               between (receiver shape fixes the first prototype; each recorded shape the next).
//   write site  newShape == nil → own writable data slot `slot`.
//               newShape != nil → add transition shape → newShape (the value goes to `slot`), while the chain the
//                               [[Set]] walked is unchanged: holderShape = expected shape of shape.proto (nil: no
//                               prototype), holder != nil = the JustICChain of the levels after it.
//   global site shape = the global's (tree) shape when the cell was last checked, nil while it is a dictionary;
//               slot = the property's index, valid while the key at `slot` is still the atom (a data property).
// Chain records live in a per-heap list (`h.icState`) and are reused in place when an entry is refilled.

import Foundation

// MARK: - Records

/// The expected shapes of a run of prototypes (count entries follow the header).
nonisolated struct JustICChain {
    var next: UnsafeMutablePointer<JustICChain>?
    var count: Int32
    var cap: Int32
}

/// One megamorphic stub entry: (receiver shape, atom) → own slot or a depth-1 prototype slot.
nonisolated struct JustICStub {
    var shape: UnsafeMutablePointer<JustShape>? = nil
    var holderShape: UnsafeMutablePointer<JustShape>? = nil
    var holder: UnsafeMutablePointer<JustObject>? = nil
    var atom: JustAtom = 0
    var slot: Int32 = 0
}

/// Per-heap IC state (`JustHeap.icState`): the stub cache (allocated on the first megamorphic site) and the
/// chain records.
nonisolated struct JustICState {
    var stubs: UnsafeMutablePointer<JustICStub>? = nil
    var chains: UnsafeMutablePointer<JustICChain>? = nil
    var chainBytes: Int = 0
}

nonisolated let justICStubCount = 1024              // 32 KB, lazily
nonisolated let justICMaxDepth = 8                  // prototypes a cached read or add may depend on

@inline(__always) nonisolated func justICChainShapes(_ c: UnsafeMutablePointer<JustICChain>) -> UnsafeMutablePointer<UnsafeMutablePointer<JustShape>> {
    (UnsafeMutableRawPointer(c) + MemoryLayout<JustICChain>.stride).assumingMemoryBound(to: UnsafeMutablePointer<JustShape>.self)
}
/// The chain record a read entry keeps in `newShape` / an add entry in `holder` (bit-cast, never dereferenced as
/// the field's type).
@inline(__always) nonisolated func justICChainFromShapeField(_ p: UnsafeMutablePointer<JustShape>) -> UnsafeMutablePointer<JustICChain> {
    UnsafeMutablePointer<JustICChain>(OpaquePointer(p))
}
@inline(__always) nonisolated func justICChainFromHolderField(_ p: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustICChain> {
    UnsafeMutablePointer<JustICChain>(OpaquePointer(p))
}

@inline(__always) nonisolated private func justICState(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustICState> {
    if let s = h.pointee.icState { return s.assumingMemoryBound(to: JustICState.self) }
    return justICStateCreate(h)
}
@inline(never) nonisolated private func justICStateCreate(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustICState> {
    let s = UnsafeMutablePointer<JustICState>.allocate(capacity: 1)
    s.initialize(to: JustICState())
    h.pointee.icState = UnsafeMutableRawPointer(s)
    return s
}

/// Heap teardown: the stub cache and every chain record.
nonisolated func justICStateDestroy(_ h: JustHeapPtr) {
    guard let raw = h.pointee.icState else { return }
    let s = raw.assumingMemoryBound(to: JustICState.self)
    s.pointee.stubs?.deallocate()
    var c = s.pointee.chains
    while let p = c { c = p.pointee.next; free(p) }
    s.deallocate()
    h.pointee.icState = nil
}

/// A chain record with room for `n` shapes: `old` reused when it is big enough.
nonisolated private func justICChainFor(_ h: JustHeapPtr, _ old: UnsafeMutablePointer<JustICChain>?, _ n: Int) -> UnsafeMutablePointer<JustICChain> {
    if let o = old, Int(o.pointee.cap) >= n { o.pointee.count = Int32(n); return o }
    let st = justICState(h)
    let cap = max(n, 4)
    let bytes = MemoryLayout<JustICChain>.stride + cap * MemoryLayout<UnsafeMutablePointer<JustShape>>.stride
    let c = malloc(bytes)!.assumingMemoryBound(to: JustICChain.self)
    c.initialize(to: JustICChain(next: st.pointee.chains, count: Int32(n), cap: Int32(cap)))
    st.pointee.chains = c
    st.pointee.chainBytes &+= bytes
    return c
}

// MARK: - Validity (inlined into the VM arms)

/// The prototypes after shape `s0` still have the recorded shapes (each recorded shape fixes the next prototype).
@inline(__always) nonisolated func justICChainHolds(_ s0: UnsafeMutablePointer<JustShape>, _ c: UnsafeMutablePointer<JustICChain>) -> Bool {
    let n = Int(c.pointee.count)
    let sh = justICChainShapes(c)
    var s = s0
    var k = 0
    while k < n {
        let e = sh[k]
        guard s.pointee.proto.unsafelyUnwrapped.pointee.shape == e else { return false }
        s = e
        k &+= 1
    }
    return true
}
/// PERF-ACCESSOR: a deep accessor entry's chain check out of line, for the nested getter probe (justGetFieldMissSlow
/// is at the size where the optimizer stops inlining into it; the loop's own entry checks inline).
@inline(never) nonisolated func justICChainHoldsColdS(_ s0: UnsafeMutablePointer<JustShape>, _ c: UnsafeMutablePointer<JustShape>) -> Bool {
    justICChainHolds(s0, justICChainFromShapeField(c))
}
/// The add-entry chain check out of line (keeps the loop's register allocation: a call inlined into the arms spills).
@inline(never) nonisolated func justICChainHoldsColdH(_ s0: UnsafeMutablePointer<JustShape>, _ c: UnsafeMutablePointer<JustObject>) -> Bool {
    justICChainHolds(s0, justICChainFromHolderField(c))
}

/// An add-transition entry (receiver already on `ic.shape`) is still allowed: the walked chain is unchanged.
@inline(__always) nonisolated func justICAddHolds(_ ic: UnsafeMutablePointer<JustIC>) -> Bool {
    guard let ps = ic.pointee.holderShape else { return true }          // no prototype
    guard ic.pointee.shape.unsafelyUnwrapped.pointee.proto.unsafelyUnwrapped.pointee.shape == ps else { return false }
    guard let c = ic.pointee.holder else { return true }
    return justICChainHoldsColdH(ps, c)
}

/// One read entry against receiver shape `sh` (already equal to e.shape): the borrowed value, nil when stale.
@inline(__always) nonisolated private func justICEntryRead(_ o: UnsafeMutablePointer<JustObject>, _ sh: UnsafeMutablePointer<JustShape>,
                                                           _ e: UnsafeMutablePointer<JustIC>) -> JustValue? {
    if let hold = e.pointee.holder {
        // depth >= 2 (a chain record) is served by justGetFieldMiss: no call here, so no spills in the VM arms
        guard hold.pointee.shape == e.pointee.holderShape, e.pointee.newShape == nil else { return nil }
        return justSlot(hold, Int(e.pointee.slot)).pointee
    }
    return justSlot(o, Int(e.pointee.slot)).pointee
}

/// A deep (depth >= 2) entry of `ic` for `o`'s shape that still holds: the borrowed value.
@inline(__always) nonisolated private func justICDeepRead(_ o: UnsafeMutablePointer<JustObject>, _ ic: UnsafeMutablePointer<JustIC>) -> JustValue? {
    let sh = o.pointee.shape
    var e = ic
    if sh != ic.pointee.shape {
        guard let p = ic.pointee.poly else { return nil }
        var k = 0
        let n = Int(ic.pointee.polyCount)
        while k < n && p[k].shape != sh { k &+= 1 }
        if k == n { return nil }
        e = p + k
    }
    guard let hold = e.pointee.holder, let c = e.pointee.newShape, hold.pointee.shape == e.pointee.holderShape,
          justICChainHolds(sh, justICChainFromShapeField(c)) else { return nil }
    return justSlot(hold, Int(e.pointee.slot)).pointee
}

/// A borrowed read through an inline cache: nil = miss (take justGetFieldMiss).
/// The primary entry first, then the polymorphic entries.
@inline(__always) nonisolated func justICRead(_ o: UnsafeMutablePointer<JustObject>, _ ic: UnsafeMutablePointer<JustIC>) -> JustValue? {
    let sh = o.pointee.shape
    if sh == ic.pointee.shape { return justICEntryRead(o, sh, ic) }
    guard let p = ic.pointee.poly else { return nil }
    let n = Int(ic.pointee.polyCount)
    var k = 0
    while k < n {
        let e = p + k
        if e.pointee.shape == sh { return justICEntryRead(o, sh, e) }
        k &+= 1
    }
    return nil
}

/// The quickening test for a read site: a monomorphic hit on an own in-object slot.
@inline(__always) nonisolated func justICMonoInline(_ o: UnsafeMutablePointer<JustObject>, _ ic: UnsafeMutablePointer<JustIC>) -> Bool {
    o.pointee.shape == ic.pointee.shape && ic.pointee.holder == nil && ic.pointee.polyCount == 0 && ic.pointee.slot < 4
}

/// The quickening test for getField2Proto (holder one level up, no chain record to check).
@inline(__always) nonisolated func justICDepth1(_ ic: UnsafeMutablePointer<JustIC>) -> Bool {
    ic.pointee.holder != nil && ic.pointee.newShape == nil
}

// MARK: - Lookup helpers (cold)

/// An object whose class hooks property lookup: never cached, and the VM leaves it to the property algorithms.
@inline(__always) nonisolated private func justICRefuses(_ h: JustHeapPtr, _ cid: UInt16) -> Bool {
    guard let ex = h.pointee.classes[Int(cid)].exotic else { return false }
    let e = ex.pointee
    return e.getOwnProperty != nil || e.get != nil || e.set != nil || e.has != nil || e.defineOwnProperty != nil
        || e.getPrototypeOf != nil
}

nonisolated private let justICLazyMask: UInt8 = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending

/// Materialise what key `a` would observe on `o` (a lazy IDL prototype's members, a function's prototype/name/length):
/// afterwards the shape is the truth, so caching it is sound.
@inline(__always) nonisolated private func justICPrepare(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) {
    if o.pointee.flags & justICLazyMask != 0 { justICPrepareSlow(h, o, a, walk: false) }
}
/// A prototype `o` met by a chain walk (DOM-15, §9c rule 2): reified only for one of its own members.
@inline(__always) nonisolated private func justICPrepareWalk(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) {
    if o.pointee.flags & justICLazyMask != 0 { justICPrepareSlow(h, o, a, walk: true) }
}
@inline(never) nonisolated private func justICPrepareSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, walk: Bool) {
    if o.pointee.flags & JustObjFlags.membersPending != 0 { justLazyPrepareSlow(h, o, a, walk: walk) }   // lazy entries / IDL reify
    justMaterializeLazyKey(h, o, a)
}

/// Key `a` is answered by the elements or the elements header of an object of class `cid` (array / arguments /
/// mapped arguments): an index key, a big index string atom, or an Array's `length`. Never shape-cached.
@inline(__always) nonisolated private func justICElementKey(_ h: JustHeapPtr, _ cid: UInt16, _ a: JustAtom) -> Bool {
    guard cid &- 1 < 3 else { return false }
    if justAtomIsIndex(a) { return true }
    if cid == JustClass.array.rawValue && a == JA.length { return true }
    return justICBigIndex(h, a) != nil
}
/// The index of a string atom in [2^31 - 1, 2^32 - 2] (an Array element whose atom is not a tagged index).
@inline(never) nonisolated private func justICBigIndex(_ h: JustHeapPtr, _ a: JustAtom) -> UInt32? {
    Unmanaged<JustAtomTable>.fromOpaque(h.pointee.atoms)._withUnsafeGuaranteedRef { t -> UInt32? in
        guard let e = t.entry(a), e.pointee.kind == 0, e.pointee.len == 10,
              e.pointee.flags & JustAtomFlags.wide == 0, let c = e.pointee.chars else { return nil }
        let p = c.assumingMemoryBound(to: UInt8.self)
        guard p[0] >= 0x31 && p[0] <= 0x39 else { return nil }
        var x: UInt64 = 0
        for k in 0..<10 { let d = p[k]; guard d >= 0x30 && d <= 0x39 else { return nil }; x = x * 10 + UInt64(d - 0x30) }
        return x >= 0x7FFF_FFFF && x <= 0xFFFF_FFFE ? UInt32(x) : nil
    }
}
@inline(__always) nonisolated private func justICElementIndex(_ h: JustHeapPtr, _ a: JustAtom) -> UInt32? {
    justAtomIsIndex(a) ? justAtomIndex(a) : justICBigIndex(h, a)
}

/// The shapes of the prototypes 1 ..< depth of receiver shape `s0` into chain record `c` (from index `from`).
@inline(__always) nonisolated private func justICRecordChain(_ s0: UnsafeMutablePointer<JustShape>, skip: Int, _ n: Int,
                                                             _ c: UnsafeMutablePointer<JustICChain>) {
    let sh = justICChainShapes(c)
    var s = s0
    var k = 0
    var j = 0
    while j < n {
        s = s.pointee.proto.unsafelyUnwrapped.pointee.shape
        if k >= skip { sh[j] = s; j &+= 1 }
        k &+= 1
    }
}

// MARK: - Fills

/// The chain record an entry already owns (reused by a refill of the same receiver shape).
@inline(__always) nonisolated private func justICReadChain(_ e: UnsafeMutablePointer<JustIC>) -> UnsafeMutablePointer<JustICChain>? {
    e.pointee.holder != nil ? e.pointee.newShape.map(justICChainFromShapeField) : nil
}
@inline(__always) nonisolated private func justICAddChain(_ e: UnsafeMutablePointer<JustIC>) -> UnsafeMutablePointer<JustICChain>? {
    e.pointee.newShape != nil ? e.pointee.holder.map(justICChainFromHolderField) : nil
}

/// The entry of `ic` a fill for receiver shape `s` goes to: the primary when empty or on `s`, else the polymorphic
/// entry on `s` or the next free one; nil when the site is megamorphic.
nonisolated private func justICSlotFor(_ ic: UnsafeMutablePointer<JustIC>, _ s: UnsafeMutablePointer<JustShape>) -> UnsafeMutablePointer<JustIC>? {
    if ic.pointee.shape == nil || ic.pointee.shape == s { return ic }
    if ic.pointee.poly == nil {
        let p = UnsafeMutablePointer<JustIC>.allocate(capacity: Int(justPolyEntries))
        p.initialize(repeating: JustIC(), count: Int(justPolyEntries))
        p[0].polyCount = justICEvictCreditMax          // PERF-OBJCREATE: a write site's eviction credit starts full
        ic.pointee.poly = p
    }
    let p = ic.pointee.poly.unsafelyUnwrapped
    var k = 0
    let n = Int(ic.pointee.polyCount)
    while k < n { if p[k].shape == s { return p + k }; k &+= 1 }
    if ic.pointee.polyCount < justPolyEntries { ic.pointee.polyCount &+= 1; return p + n }
    return nil
}

/// PERF-OBJCREATE: a full site's polymorphic entry whose receiver shape no live object has any more (shape.rc == 0:
/// the objects of an earlier call, e.g. made on a prototype that call created), for reuse by a new fill; nil when
/// every entry's shape is still in use. Which entry a site keeps is policy only: every entry is validated on use.
/// The scan starts after the entry evicted last (the cursor is the unused `polyCount` of polymorphic entry 1), so
/// the entries are reused in turn. An accessor entry (tagged shape, never dereferenced) and the primary entry (the
/// quickened ops read it without a kind test) are never evicted.
nonisolated private func justICEvictDead(_ ic: UnsafeMutablePointer<JustIC>) -> UnsafeMutablePointer<JustIC>? {
    guard ic.pointee.polyCount == justPolyEntries, let p = ic.pointee.poly else { return nil }
    let n = Int(justPolyEntries)
    let start = Int(p[1].polyCount)
    var j = 0
    while j < n {
        let k = (start &+ j) % n
        let e = p + k
        if !justICIsAccessor(e), let es = e.pointee.shape, es.pointee.rc == 0 {
            p[1].polyCount = Int32((k &+ 1) % n)
            return e
        }
        j &+= 1
    }
    return nil
}

/// PERF-OBJCREATE: a polymorphic write entry that hit at full eviction credit trades places with the primary entry
/// when the primary's shape is dead (no live object: the site moved on to new shapes), so the next writes hit the
/// VM's inline test instead of coming through the miss path. Full credit means the site has had many more hits
/// than evictions: a site that keeps cycling through more shapes than it has entries never gets there, and keeps
/// its entries where they are. Write sites only: every write arm tests the primary's kind (`newShape`) on each
/// use, and a quickened putFieldIn has been despecialized for good before its site can miss.
@inline(__always) nonisolated private func justICPromoteWrite(_ ic: UnsafeMutablePointer<JustIC>, _ e: UnsafeMutablePointer<JustIC>) {
    guard !justICIsAccessor(ic), let ps = ic.pointee.shape, ps.pointee.rc == 0 else { return }
    let a = ic.pointee, b = e.pointee
    ic.pointee = JustIC(shape: b.shape, holderShape: b.holderShape, holder: b.holder, newShape: b.newShape, slot: b.slot,
                        polyCount: a.polyCount, poly: a.poly)
    e.pointee = JustIC(shape: a.shape, holderShape: a.holderShape, holder: a.holder, newShape: a.newShape, slot: a.slot,
                       polyCount: b.polyCount, poly: b.poly)
}

/// A write site's eviction credit (the unused `polyCount` of polymorphic entry 0): a polymorphic write hit earns 1
/// (up to the max), an eviction costs `justICEvictCost`. A site whose shapes come and go in a cycle longer than its
/// entries therefore keeps a stable set of entries (as before) instead of refilling one on every miss.
nonisolated let justICEvictCreditMax: Int32 = 64
nonisolated let justICEvictCost: Int32 = 8

/// Writes entry fields, keeping the primary's polymorphic list.
@inline(__always) nonisolated private func justICSet(_ e: UnsafeMutablePointer<JustIC>, _ v: JustIC) {
    let poly = e.pointee.poly, n = e.pointee.polyCount
    e.pointee = v
    e.pointee.poly = poly; e.pointee.polyCount = n
}

/// Read fill: `holder` nil = own slot; else the data slot of the prototype `depth` levels up.
nonisolated private func justICFillRead(_ h: JustHeapPtr, _ ic: UnsafeMutablePointer<JustIC>, _ s0: UnsafeMutablePointer<JustShape>,
                                        _ holder: UnsafeMutablePointer<JustObject>?, _ depth: Int, _ slot: Int32, _ atom: JustAtom) {
    var slotE = justICSlotFor(ic, s0)
    if slotE == nil, depth <= 1 {
        // Megamorphic: the heap's stub cache answers this shape from now on (a stub hit never gets here, so a site
        // whose shapes alternate keeps its entries), and an entry whose shape is dead is given to it (PERF-OBJCREATE).
        justICStubInsert(h, s0, atom, holder, slot)
        slotE = justICEvictDead(ic)
    }
    guard let e = slotE else { return }
    var chain: UnsafeMutablePointer<JustShape>? = nil
    if depth >= 2 {
        let c = justICChainFor(h, justICReadChain(e), depth - 1)
        justICRecordChain(s0, skip: 0, depth - 1, c)
        chain = UnsafeMutablePointer<JustShape>(OpaquePointer(c))
    }
    justICSet(e, JustIC(shape: s0, holderShape: holder?.pointee.shape, holder: holder, newShape: chain, slot: slot))
}

/// PERF-ACCESSOR: the accessor entry (VM/Accessors.swift: tagged receiver shape) of a read site for a getter found
/// `depth` >= 2 prototypes up at `holder` slot `slot`: a deep read entry's fields (holder + its shape, the chain
/// record of the shapes between in `newShape`), validated the same way on every use (justICAccessorSlot). The entry
/// already on this key gives its chain record back; a full site keeps what it has.
@inline(never) nonisolated private func justICFillAccessorDeep(_ h: JustHeapPtr, _ ic: UnsafeMutablePointer<JustIC>, _ s0: UnsafeMutablePointer<JustShape>,
                                                _ holder: UnsafeMutablePointer<JustObject>, _ depth: Int, _ slot: Int32) {
    let key = justICAccessorKey(s0)
    var old: UnsafeMutablePointer<JustICChain>? = nil
    if ic.pointee.shape == key { old = justICReadChain(ic) }
    else if let p = ic.pointee.poly {
        var k = 0
        let n = Int(ic.pointee.polyCount)
        while k < n && p[k].shape != key { k &+= 1 }
        if k < n { old = justICReadChain(p + k) }
        else if ic.pointee.shape != nil && n == Int(justPolyEntries) { return }
    }
    let c = justICChainFor(h, old, depth - 1)
    justICRecordChain(s0, skip: 0, depth - 1, c)
    justICFill(ic, JustIC(shape: key, holderShape: holder.pointee.shape, holder: holder,
                          newShape: UnsafeMutablePointer<JustShape>(OpaquePointer(c)), slot: slot))
}

/// PERF-STRING-METHODS: the miss of justVMPrimGetPush's cache probe. `atom` (not `length`, not an index) as an own
/// data property of %String.prototype% `p`: the owned value, with the site filled as an own-slot read of an object
/// on p's shape (which is what the entry means for any receiver the site sees later). nil = not that case (absent,
/// accessor, lazy members): the caller runs the generic lookup. A dictionary shape is read but never cached.
@inline(never) nonisolated func justICStringProtoFill(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                      _ ic: UnsafeMutablePointer<JustIC>) -> JustValue? {
    guard p.pointee.flags & (JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending) == 0 else { return nil }
    let s = p.pointee.shape
    let i = justShapeFind(s, atom)
    guard i >= 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData else { return nil }
    if !justShapeIsDict(s) { justICFillRead(h, ic, s, nil, 0, i, atom) }
    return justDupped(justSlot(p, Int(i)).pointee)
}

/// Write fill: own writable slot (`ns` nil) or add transition s0 → ns validated over `levels` prototypes.
nonisolated private func justICFillWrite(_ h: JustHeapPtr, _ ic: UnsafeMutablePointer<JustIC>, _ s0: UnsafeMutablePointer<JustShape>,
                                         _ ns: UnsafeMutablePointer<JustShape>?, _ slot: Int32, levels: Int) {
    var slotE = justICSlotFor(ic, s0)
    if slotE == nil, let p = ic.pointee.poly, p[0].polyCount >= justICEvictCost, let d = justICEvictDead(ic) {
        p[0].polyCount &-= justICEvictCost               // PERF-OBJCREATE
        slotE = d
    }
    guard let e = slotE else { return }
    guard ns != nil else {
        justICSet(e, JustIC(shape: s0, holderShape: nil, holder: nil, newShape: nil, slot: slot))
        return
    }
    var ps: UnsafeMutablePointer<JustShape>? = nil
    var chain: UnsafeMutablePointer<JustObject>? = nil
    if levels >= 1 { ps = s0.pointee.proto.unsafelyUnwrapped.pointee.shape }
    if levels >= 2 {
        let c = justICChainFor(h, justICAddChain(e), levels - 1)
        justICRecordChain(s0, skip: 1, levels - 1, c)
        chain = UnsafeMutablePointer<JustObject>(OpaquePointer(c))
    }
    justICSet(e, JustIC(shape: s0, holderShape: ps, holder: chain, newShape: ns, slot: slot))
}

// MARK: - Megamorphic stub cache

@inline(__always) nonisolated private func justICStubIndex(_ s: UnsafeMutablePointer<JustShape>, _ a: JustAtom) -> Int {
    let x = UInt(bitPattern: s) >> 4 ^ UInt(a) &* 0x9E37_79B9
    return Int(truncatingIfNeeded: (x ^ x >> 11) & UInt(justICStubCount - 1))
}
nonisolated private func justICStubInsert(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>, _ a: JustAtom,
                                          _ holder: UnsafeMutablePointer<JustObject>?, _ slot: Int32) {
    let st = justICState(h)
    if st.pointee.stubs == nil {
        let t = UnsafeMutablePointer<JustICStub>.allocate(capacity: justICStubCount)
        t.initialize(repeating: JustICStub(), count: justICStubCount)
        st.pointee.stubs = t
    }
    st.pointee.stubs.unsafelyUnwrapped[justICStubIndex(s, a)] =
        JustICStub(shape: s, holderShape: holder?.pointee.shape, holder: holder, atom: a, slot: slot)
}
@inline(__always) nonisolated private func justICStubProbe(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue? {
    guard let raw = h.pointee.icState, let t = raw.assumingMemoryBound(to: JustICState.self).pointee.stubs else { return nil }
    let s = o.pointee.shape
    let e = t + justICStubIndex(s, a)
    guard e.pointee.shape == s, e.pointee.atom == a else { return nil }
    if let hold = e.pointee.holder {
        guard hold.pointee.shape == e.pointee.holderShape else { return nil }
        return justSlot(hold, Int(e.pointee.slot)).pointee
    }
    return justSlot(o, Int(e.pointee.slot)).pointee
}

// MARK: - The VM's miss paths

/// getField miss: the stub cache for a megamorphic site, then [[Get]] over ordinary data properties with the
/// fill (own, or a prototype at any depth up to justICMaxDepth; never a dictionary or exotic level). Anything else
/// (elements, Array length, exotic objects, lazy slots) goes to Props' justGetFieldSlow with a scratch IC (its fills
/// do not know the chain rules); a getter is called here (CORE-17: the accessor entry probed first, filled by
/// justVMGetterHit at depth 0/1). Returns an owned value or `.exception`.
///
/// PERF-FORIN: this entry is a frameless leaf for the one read that misses on every execution, an Array's `length`
/// (it lives in the elements header, never shape-cached: `i < a.length` in every counted loop); the rest tail-calls
/// justGetFieldMissSlow, whose frame (ten saved registers, stack guard) the length read used to pay for.
@inline(never) nonisolated func justGetFieldMiss(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                 _ ic: UnsafeMutablePointer<JustIC>) -> JustValue {
    if atom == JA.length {
        let cid = o.pointee.classID
        if cid == JustClass.array.rawValue {
            let n = o.pointee.u32
            if n <= UInt32(Int32.max) { return .int(Int32(bitPattern: n)) }
        } else if justIsTypedArrayClass(cid), let v = justTALengthCached(h, o) { return v }   // PERF-TYPED-LOOP
    }
    // PERF-CLASS: a data property two or more prototypes up (a method of a grandparent class) is served by its chain
    // entry here, without the slow half's frame. No entry can hold a proxy's or an Array `length`'s answer (never
    // filled), so this is the slow half's own deep read, moved ahead of tests it does not depend on.
    if let v = justICDeepRead(o, ic) { return justDupped(v) }
    return justGetFieldMissSlow(h, o, atom, ic)
}
/// PERF-ACCESSOR: justGetFieldMiss for the loop's plain read arms (getField[B], getField2, getLocField, getArgField),
/// which also pass their `ip`. A hit on an accessor entry whose getter is a bytecode function of this realm prepares
/// the getter's frame instead of nesting a call (VM/Accessors.swift justICGetterEnter): the answer is then
/// `.exception` with h.vmRedirect set, and the arm's `break unwind` enters the frame. Tested after the two answers
/// above (the Array `length` path stays what it was) and never for a proxy or `length` (the slow half answers those
/// before its own accessor probe).
@inline(never) nonisolated func justGetFieldMissVM(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                   _ ic: UnsafeMutablePointer<JustIC>, _ ip: UnsafePointer<Int32>) -> JustValue {
    if atom == JA.length && o.pointee.classID == JustClass.array.rawValue {
        let n = o.pointee.u32
        if n <= UInt32(Int32.max) { return .int(Int32(bitPattern: n)) }
    }
    if let v = justICDeepRead(o, ic) { return justDupped(v) }
    if atom != JA.length, o.pointee.classID != JustClass.proxy.rawValue, justICGetterEnter(h, o, ic, ip) { return .exception }
    return justGetFieldMissSlow(h, o, atom, ic)
}
@inline(never) nonisolated private func justGetFieldMissSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                             _ ic: UnsafeMutablePointer<JustIC>) -> JustValue {
    // PERF-PROXY: a proxy receiver is never cached and has no own shape keys: straight to its [[Get]] (what the probes,
    // justGetFieldSlow and the generic [[Get]] walk arrive at).
    if o.pointee.classID == JustClass.proxy.rawValue { return justProxyGet(h, o, atom, .obj(o)) }
    // An Array's `length` past Int32.max (a double): answer it before the probes.
    if atom == JA.length && o.pointee.classID == JustClass.array.rawValue { return justNumberFromUInt32(o.pointee.u32) }
    if atom == JA.length && justIsTypedArrayClass(o.pointee.classID), let v = justTALengthFast(h, o) { return v }   // PERF-OBJ
    // (the deep read of a chain entry: justGetFieldMiss, the only caller, did it)
    if ic.pointee.polyCount == justPolyEntries, let v = justICStubProbe(h, o, atom) { return justDupped(v) }
    if let v = justICGetterProbe(h, o, ic) { return v }                 // CORE-17 accessor entry (tagged shape)
    var cur = o
    var depth = 0
    var cacheable = true
    while true {
        let cid = cur.pointee.classID
        if justICRefuses(h, cid) { break }
        if depth == 0 { justICPrepare(h, cur, atom) } else { justICPrepareWalk(h, cur, atom) }
        if justICElementKey(h, cid, atom) { break }
        let s = cur.pointee.shape
        if justShapeIsDict(s) { cacheable = false }
        let i = justShapeFind(s, atom)
        if i >= 0 {
            let kind = UInt32(justShapePropFlags(s, i)) & JP.kindMask
            if kind != JP.kindData {
                // CORE-17: a getter (filled at depth 0/1 on tree shapes); a lazy slot goes to Props
                if kind == JP.kindAccessor {
                    // PERF-ACCESSOR: two or more prototypes up, the data rules (no dictionary / exotic level on the way)
                    if depth >= 2 && cacheable && depth <= justICMaxDepth { justICFillAccessorDeep(h, ic, o.pointee.shape, cur, depth, i) }
                    return justVMGetterHit(h, o, cur, i, depth, ic)
                }
                break
            }
            let v = justSlot(cur, Int(i)).pointee
            if cacheable && depth <= justICMaxDepth {
                justICFillRead(h, ic, o.pointee.shape, depth == 0 ? nil : cur, depth, i, atom)
            }
            return justDupped(v)
        }
        guard let p = s.pointee.proto else { return .undefined }
        cur = p
        depth &+= 1
    }
    var scratch = JustIC()
    return justGetFieldSlow(h, o, atom, &scratch)
}

// MARK: - instanceof (PERF-INSTANCEOF)

/// The borrowed value of `atom` on `o` when the lookup ends at an ordinary DATA property (own or inherited), through
/// the site cache `ic` (filled here, by the read rules of justGetFieldMissSlow). nil = anything else: an accessor,
/// absent, a lazy slot, an exotic or element-answering level. Runs no JS and throws nothing.
@inline(__always) nonisolated func justICPeekData(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                          _ ic: UnsafeMutablePointer<JustIC>) -> JustValue? {
    if let v = justICRead(o, ic) { return v }
    if let v = justICDeepRead(o, ic) { return v }
    return justICPeekDataSlow(h, o, atom, ic)
}
@inline(never) nonisolated private func justICPeekDataSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                           _ ic: UnsafeMutablePointer<JustIC>) -> JustValue? {
    var cur = o
    var depth = 0
    var cacheable = true
    while true {
        let cid = cur.pointee.classID
        if justICRefuses(h, cid) { return nil }
        if depth == 0 { justICPrepare(h, cur, atom) } else { justICPrepareWalk(h, cur, atom) }
        if justICElementKey(h, cid, atom) { return nil }
        let s = cur.pointee.shape
        if justShapeIsDict(s) { cacheable = false }
        let i = justShapeFind(s, atom)
        if i >= 0 {
            guard UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData else { return nil }
            if cacheable && depth <= justICMaxDepth {
                justICFillRead(h, ic, o.pointee.shape, depth == 0 ? nil : cur, depth, i, atom)
            }
            return justSlot(cur, Int(i)).pointee
        }
        guard let p = s.pointee.proto else { return nil }
        cur = p
        depth &+= 1
    }
}

/// `val instanceof target` without a call, for the common case: 1 / 0, or -2 = not that case (the caller runs
/// justInstanceOf, which owns every error and every observable step). The case: `target` is a bytecode or native
/// function (callable, not bound, not a proxy); its @@hasInstance lookup ends at a data property holding
/// Function.prototype[@@hasInstance] of any realm (cache `ic`), which is OrdinaryHasInstance; `val` not an object =
/// false before `prototype` is read (ES 7.3.21 step 3); `target.prototype` is a data property holding an object
/// (cache `ic + 1`); and no object on val's chain has an exotic [[GetPrototypeOf]] (a proxy is observable). Nothing
/// here runs JS, so both lookups and the walk see one state of the heap.
@inline(never) nonisolated func justICInstanceOf(_ h: JustHeapPtr, _ val: JustValue, _ target: JustValue,
                                                 _ ic: UnsafeMutablePointer<JustIC>) -> Int32 {
    guard target.isObj else { return -2 }
    let t = target.objPtr
    let cid = t.pointee.classID
    guard cid == JustClass.bytecodeFunction.rawValue || cid == JustClass.nativeFunction.rawValue else { return -2 }
    guard let m = justICPeekData(h, t, JA.symHasInstance, ic), justIsNativeFn(m, justFunctionHasInstance) else { return -2 }
    guard val.isObj else { return 0 }
    guard let pv = justICPeekData(h, t, JA.prototype, ic + 1), pv.isObj else { return -2 }
    let p = pv.objPtr
    var cur = val.objPtr
    while true {
        if let ex = h.pointee.classes[Int(cur.pointee.classID)].exotic, ex.pointee.getPrototypeOf != nil { return -2 }
        guard let n = cur.pointee.shape.pointee.proto else { return 0 }
        if n == p { return 1 }
        cur = n
    }
}

/// Strict-mode [[Set]] refusals the VM raises itself (JSC texts). Returns false.
@inline(never) nonisolated private func justICRefuse(_ h: JustHeapPtr, _ v: JustValue, _ strict: Bool, _ m: JustMsg) -> Bool {
    justFree(h, v)
    if !strict { return true }
    _ = justThrow(h, .typeError, m)
    return false
}

/// putField miss: [[Set]] of `atom` on `o` with `v` moved in. Ordinary data properties are written here with the
/// fill (own writable slot; or an add transition valid while the walked chain is unchanged). Read-only and
/// non-extensible refusals are silent when sloppy and a TypeError when `strict`. An own or inherited setter is called
/// here (CORE-17's justVMSetterHit: fills the accessor entry at depth 0/1; a getter-only accessor refuses, a TypeError
/// when `strict`); exotic objects and element accessors go to Props' justPutFieldSlow. Returns false with the
/// exception pending.
@inline(never) nonisolated func justPutFieldMiss(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                 _ v: JustValue, _ ic: UnsafeMutablePointer<JustIC>, _ strict: Bool) -> Bool {
    // PERF-PROXY: a proxy receiver goes straight to its [[Set]] (the end of justICDelegatePut's route for it).
    if o.pointee.classID == JustClass.proxy.rawValue {
        justGuardCheck(h, o, atom)
        let pf: UInt32 = strict ? JP.throwFlag : 0
        return justExoticResult(h, justProxySet(h, o, atom, v, .obj(o), pf), pf, .readOnlyProperty) >= 0
    }
    justMaterializeAllLazy(h, o)
    var s0 = o.pointee.shape
    let flags: UInt32 = strict ? JP.throwFlag : 0
    if let r = justICSetterProbe(h, o, v, ic, flags) { return r >= 0 }   // CORE-17 accessor entry (tagged shape)
    // A polymorphic write entry (the inline test saw only the primary).
    if let p = ic.pointee.poly {
        var k = 0
        let n = Int(ic.pointee.polyCount)
        while k < n {
            let e = p + k
            if e.pointee.shape == s0 {
                // PERF-OBJCREATE: a hit earns eviction credit; at full credit (a settled site) it may be promoted.
                let settled = p.pointee.polyCount >= justICEvictCreditMax
                if !settled { p.pointee.polyCount &+= 1 }
                if let ns = e.pointee.newShape {
                    if justICAddHolds(e) {
                        if settled { justICPromoteWrite(ic, e) }
                        justAppendSlot(h, o, ns, v); return true
                    }
                } else {
                    let q = justSlot(o, Int(e.pointee.slot)); let old = q.pointee; q.pointee = v
                    if settled { justICPromoteWrite(ic, e) }
                    justFree(h, old)
                    return true
                }
                break
            }
            k &+= 1
        }
    }
    let cid = o.pointee.classID
    if justICRefuses(h, cid) { return justICDelegatePut(h, o, atom, v, strict) }
    justICPrepare(h, o, atom)
    s0 = o.pointee.shape                                // a reify on the receiver moved it to a new shape
    // A protector holder (MISC-02): never cached, the slow path tells the protectors.
    if s0.pointee.flags & JustShapeFlags.guarded != 0 { return justICDelegatePut(h, o, atom, v, strict) }
    if justICElementKey(h, cid, atom) { return justICElementPut(h, o, cid, atom, v, strict) }
    let i = justShapeFind(s0, atom)
    if i >= 0 {
        let f = UInt32(justShapePropFlags(s0, i))
        if f & JP.kindMask == JP.kindAccessor { return justVMSetterHit(h, o, o, i, 0, v, ic, flags) >= 0 }
        if f & JP.kindMask != JP.kindData { return justICDelegatePut(h, o, atom, v, strict) }
        if f & JP.writable == 0 { return justICRefuse(h, v, strict, .readOnlyProperty) }
        if !justShapeIsDict(s0) { justICFillWrite(h, ic, s0, nil, i, levels: 0) }
        let q = justSlot(o, Int(i)); let old = q.pointee; q.pointee = v; justFree(h, old)
        return true
    }
    // OrdinarySet: the nearest inherited definition decides before the add.
    var cacheable = !justShapeIsDict(s0)
    var levels = 0
    var q = s0.pointee.proto
    while let p = q {
        let pc = p.pointee.classID
        if justICRefuses(h, pc) { return justICDelegatePut(h, o, atom, v, strict) }
        justICPrepareWalk(h, p, atom)
        if justICElementKey(h, pc, atom) { return justICDelegatePut(h, o, atom, v, strict) }
        let ps = p.pointee.shape
        if justShapeIsDict(ps) { cacheable = false }
        levels &+= 1
        let j = justShapeFind(ps, atom)
        if j >= 0 {
            let f = UInt32(justShapePropFlags(ps, j))
            if f & JP.kindMask == JP.kindAccessor { return justVMSetterHit(h, o, p, j, levels, v, ic, flags) >= 0 }
            if f & JP.kindMask != JP.kindData { return justICDelegatePut(h, o, atom, v, strict) }
            if f & JP.writable == 0 { return justICRefuse(h, v, strict, .readOnlyProperty) }
            break
        }
        q = ps.pointee.proto
    }
    if s0.pointee.flags & JustShapeFlags.nonExtensible != 0 { return justICRefuse(h, v, strict, .notExtensible) }
    if justShapeIsDict(s0) || s0.pointee.count >= justShapeDictCount {
        justShapeAddOwn(h, o, atom, UInt8(JP.cwe), v)      // dictionary (or about to be): no add cache
        return true
    }
    let ns = justShapeChild(h, s0, atom)
    if cacheable && levels <= justICMaxDepth { justICFillWrite(h, ic, s0, ns, s0.pointee.count, levels: levels) }
    justAppendSlot(h, o, ns, v)
    return true
}

/// thisFieldArith's write miss: the atom from the instruction (ip[2]), strictness from the code (both read here,
/// not in the arm: keeps the loop's register allocation).
/// PERF-CLASS: a write site that has seen several receiver shapes (`this.x += d` in a method shared by subclasses)
/// keeps the others in its polymorphic entries, which only the miss path reads. This is that path's own-slot case,
/// done before its frame: the entry for the receiver's shape names a writable own data slot (justICFillWrite), so
/// the store is the whole [[Set]]. Left to the miss: add transitions, a receiver with lazy members pending, and a
/// slot whose old value must be released (a call). true = stored.
@inline(__always) nonisolated func justICPolyOwnStore(_ o: UnsafeMutablePointer<JustObject>, _ v: JustValue,
                                                              _ ic: UnsafeMutablePointer<JustIC>) -> Bool {
    guard let p = ic.pointee.poly, o.pointee.flags & (JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength) == 0 else { return false }
    let s = o.pointee.shape
    let n = Int(ic.pointee.polyCount)
    var k = 0
    while k < n {
        let e = p + k
        if e.pointee.shape == s {
            guard e.pointee.newShape == nil else { return false }
            let q = justSlot(o, Int(e.pointee.slot))
            guard !q.pointee.isCell else { return false }
            q.pointee = v
            return true
        }
        k &+= 1
    }
    return false
}

@inline(never) nonisolated func justPutFieldMissC(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ ip: UnsafePointer<Int32>,
                                                  _ v: JustValue, _ ic: UnsafeMutablePointer<JustIC>, _ code: UnsafeMutablePointer<JustCode>) -> Bool {
    if justICPolyOwnStore(o, v, ic) { return true }
    return justPutFieldMiss(h, o, UInt32(bitPattern: ip[2]), v, ic, code.pointee.isStrict)
}

/// putField's miss (atom = ip[1]); putVar's miss (atom = ip[1]); same reason.
@inline(never) nonisolated func justPutFieldMissOp(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ ip: UnsafePointer<Int32>,
                                                   _ v: JustValue, _ ic: UnsafeMutablePointer<JustIC>, _ code: UnsafeMutablePointer<JustCode>) -> Bool {
    if justICPolyOwnStore(o, v, ic) { return true }
    // PERF-ACCESSOR: the putField arm is the only caller: a bytecode setter of this realm gets its frame prepared
    // (false with h.vmRedirect set; the arm's `break unwind` enters it).
    if justICSetterEnter(h, o, v, ic, ip) { return false }
    return justPutFieldMiss(h, o, UInt32(bitPattern: ip[1]), v, ic, code.pointee.isStrict)
}
@inline(never) nonisolated func justPutVarMissOp(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ ip: UnsafePointer<Int32>,
                                                 _ v: JustValue, _ ic: UnsafeMutablePointer<JustIC>, _ code: UnsafeMutablePointer<JustCode>) -> Bool {
    let atom = UInt32(bitPattern: ip[1])
    let lex = h.pointee.realm.pointee.globalLex, shape = lex.pointee.shape
    let index = justShapeFind(shape, atom)
    if index >= 0 {
        let cell = justSlot(lex, Int(index))
        let old = cell.pointee
        if old.isUninitialized {
            justFree(h, v)
            _ = justRaise(h, JustError.tdz, 0, UInt64(atom))
            return false
        }
        if justShapePropFlags(shape, index) & UInt8(JP.writable) == 0 {
            return justICRefuse(h, v, true, .readOnlyProperty)
        }
        cell.pointee = v; justFree(h, old)
        return true
    }
    return justPutVarMiss(h, g, atom, v, ic, code.pointee.isStrict)
}

/// The paths that may run JS (accessors, exotic objects): Props' VM slow path (CORE-17 owns running them).
@inline(never) nonisolated private func justICDelegatePut(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                          _ v: JustValue, _ strict: Bool) -> Bool {
    var scratch = JustIC()
    return justPutFieldSlow(h, o, atom, v, &scratch, flags: strict ? JP.throwFlag : 0) >= 0
}

/// An element key or an Array's `length` on an elements object: the strict refusals checked here, the write left
/// to Props (which drops a sloppy refusal).
@inline(never) nonisolated private func justICElementPut(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ cid: UInt16,
                                                         _ atom: JustAtom, _ v: JustValue, _ strict: Bool) -> Bool {
    if strict {
        if cid == JustClass.array.rawValue && atom == JA.length {
            if justElemLengthReadOnly(o) { return justICRefuse(h, v, true, .arrayLengthNotWritable) }
        } else if let i = justICElementIndex(h, atom) {
            var d = JustPropDesc()
            if justElemGetOwn(h, o, i, &d) == 1 {
                let acc = d.flags & (JP.hasGet | JP.hasSet) != 0, w = d.flags & JP.writable != 0
                justFreePropDesc(h, &d)
                if !acc && !w { return justICRefuse(h, v, true, .readOnlyProperty) }
            } else {
                if o.pointee.shape.pointee.flags & JustShapeFlags.nonExtensible != 0 { return justICRefuse(h, v, true, .notExtensible) }
                if cid == JustClass.array.rawValue && justElemLengthReadOnly(o) && i >= o.pointee.u32 {
                    return justICRefuse(h, v, true, .readOnlyProperty)
                }
            }
        }
    }
    return justICDelegatePut(h, o, atom, v, strict)
}

/// defineField miss (object literal property, CreateDataProperty: the prototype chain is not consulted): an add
/// transition on an ordinary extensible tree object, cached without a chain; anything else through justDefineValue.
@inline(never) nonisolated func justDefineFieldMiss(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                    _ v: JustValue, _ ic: UnsafeMutablePointer<JustIC>) {
    let s0 = o.pointee.shape
    let cid = o.pointee.classID
    if h.pointee.classes[Int(cid)].exotic == nil, !justShapeIsDict(s0), s0.pointee.flags & JustShapeFlags.nonExtensible == 0,
       s0.pointee.count < justShapeDictCount, !justICElementKey(h, cid, atom) {
        justICPrepare(h, o, atom)
        if o.pointee.shape == s0 && justShapeFind(s0, atom) < 0 {
            let ns = justShapeChild(h, s0, atom)
            ic.pointee = JustIC(shape: s0, holderShape: nil, holder: nil, newShape: ns, slot: s0.pointee.count)
            justAppendSlot(h, o, ns, v)
            return
        }
    }
    _ = justDefineValue(h, o, atom, v, flags: JP.cwe)
}

// MARK: - Global property cells (getVar / putVar)

/// The cell of `ic` on the global `g` for `atom`: its slot if the key there is still `atom` (a data property;
/// `write`: writable). On a hit the IC's shape is brought up to date (tree shapes only) so the inline test passes.
@inline(__always) nonisolated private func justICGlobalCell(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                                           _ ic: UnsafeMutablePointer<JustIC>, write: Bool) -> Int32? {
    let s = g.pointee.shape
    let i = ic.pointee.slot
    guard i >= 0, i < s.pointee.count, justShapeKeyAt(s, i) == atom else { return nil }
    let f = UInt32(justShapePropFlags(s, i))
    guard f & JP.kindMask == JP.kindData, !write || f & JP.writable != 0 else { return nil }
    justFillObjectGlobalIC(h, s, atom, ic, i)
    return i
}

nonisolated private func justFillObjectGlobalIC(_ h: JustHeapPtr, _ shape: UnsafeMutablePointer<JustShape>, _ atom: JustAtom,
                                                _ ic: UnsafeMutablePointer<JustIC>, _ index: Int32) {
    ic.pointee.slot = index
    ic.pointee.shape = !justShapeIsDict(shape) && justWatchGlobalBinding(h, atom, ic) ? shape : nil
}

@inline(never) nonisolated func justDefineAnnexBGlobal(_ h: JustHeapPtr, _ atom: JustAtom) {
    let r = h.pointee.realm
    let g = r.pointee.global
    guard justShapeFind(r.pointee.globalLex.pointee.shape, atom) < 0,
          justHasOwn(h, g, atom) == 0, justIsExtensible(h, g) == 1 else { return }
    justSetOwn(h, g, atom, .undefined, flags: UInt8(JP.writable | JP.enumerable))
}

@inline(never) nonisolated func justPutAnnexBGlobal(_ h: JustHeapPtr, _ atom: JustAtom, _ v: JustValue) -> Bool {
    let r = h.pointee.realm
    let g = r.pointee.global
    guard justShapeFind(r.pointee.globalLex.pointee.shape, atom) < 0,
          justHasOwn(h, g, atom) == 1 || justIsExtensible(h, g) == 1 else {
        justFree(h, v)
        return true
    }
    var scratch = JustIC()
    return justPutFieldMiss(h, g, atom, v, &scratch, false)
}


/// getVar miss: the cell, then the global's own key (filled), then the global's prototype chain or a ReferenceError.
@inline(never) nonisolated func justGetVarMiss(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                               _ ic: UnsafeMutablePointer<JustIC>) -> JustValue {
    let lex = h.pointee.realm.pointee.globalLex, shape = lex.pointee.shape
    let index = justShapeFind(shape, atom)
    if index >= 0 {
        let value = justSlot(lex, Int(index)).pointee
        if value.isUninitialized { return justRaise(h, JustError.tdz, 0, UInt64(atom)) }
        return justDupped(value)
    }
    if let i = justICGlobalCell(h, g, atom, ic, write: false) { return justDupped(justSlot(g, Int(i)).pointee) }
    justICPrepare(h, g, atom)
    let s = g.pointee.shape
    let i = justShapeFind(s, atom)
    if i >= 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData {
        justFillObjectGlobalIC(h, s, atom, ic, i)
        return justDupped(justSlot(g, Int(i)).pointee)
    }
    let r = justHas(h, g, atom)
    if r < 0 { return .exception }
    if r == 0 { return justRaise(h, JustError.notDefined, 0, UInt64(atom)) }
    var scratch = JustIC()
    return justGetFieldSlow(h, g, atom, &scratch)
}

/// putVar miss (`v` moved in): the cell, then [[Set]] on the global; strict code throws a ReferenceError for an
/// unresolvable name (sloppy creates the global). Returns false with the exception pending.
@inline(never) nonisolated func justPutVarMiss(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                               _ v: JustValue, _ ic: UnsafeMutablePointer<JustIC>, _ strict: Bool) -> Bool {
    if let i = justICGlobalCell(h, g, atom, ic, write: true) {
        let p = justSlot(g, Int(i)); let old = p.pointee; p.pointee = v; justFree(h, old)
        return true
    }
    justICPrepare(h, g, atom)
    let s = g.pointee.shape
    let i = justShapeFind(s, atom)
    if i >= 0 {
        let f = UInt32(justShapePropFlags(s, i))
        if f & JP.kindMask == JP.kindData && f & JP.writable != 0 {
            justFillObjectGlobalIC(h, s, atom, ic, i)
            let p = justSlot(g, Int(i)); let old = p.pointee; p.pointee = v; justFree(h, old)
            return true
        }
    } else if strict {
        let r = justHas(h, g, atom)
        if r <= 0 {
            justFree(h, v)
            if r == 0 { _ = justRaise(h, JustError.notDefined, 0, UInt64(atom)) }
            return false
        }
    }
    var scratch = JustIC()
    return justPutFieldMiss(h, g, atom, v, &scratch, strict)
}
