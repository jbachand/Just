// Weak.swift — JUST_PORT.md §2.14 (Core v2 contract; CORE-12). The heap weak table (D47).
//
// Weak references are not counted. A target (an object, or a non-registered symbol: ES2023 weak keys) that is
// weakly held is in the table: `target bits -> list of holder nodes`, and carries a flag (JustObjFlags.hasWeakRefs,
// JustSymbolFlags.hasWeakRefs) so the common free path skips the lookup. When the target dies — by refcount
// (justFreeObjectBody / justFreeSymbol) or in the cycle collector's free phase — `justWeakTargetDied` clears every
// holder:
//   weakRef             the WeakRef object's word `a` (target bits) becomes undefined
//   weakMapEntry/SetEntry  the entry keyed by the target is deleted from the holder's table (its value released)
//   finalization        every cell of the FinalizationRegistry holder with that target gets target 0 (the cell
//                       waits for cleanup; its held value stays owned) and the registry is queued for cleanup once
//                       (`justWeakTakePendingCleanup`, drained by BLT-09/BLT-28); a cell whose unregister token is the
//                       target gets token 0
//   wrapperBackPointer  `holder` points at a 64-bit word, set to 0
// Holders deregister with justWeakRemove(Value) from their own finalize. A node counts registrations of one
// (target, holder, kind): a registry with two cells on one target registers twice and removes twice.
//
// Every weak reference a holder keeps is therefore to a live target, so a holder may test the target's flag
// (`justWeakIsRegistered`) before calling justWeakRemove.
//
// KeepDuringJob (D47): justWeakKeepDuringJob dups a WeakRef target until the microtask checkpoint calls
// justWeakClearKeptObjects (BLT-28). Both lists are plain malloc'd arrays; nothing here is a Swift collection.

import Foundation

nonisolated enum JustWeakKind: UInt8 { case weakRef, weakMapEntry, weakSetEntry, finalization, wrapperBackPointer }

nonisolated struct JustWeakNode {
    var holder: UnsafeMutableRawPointer?
    var count: Int32          // registrations of (target, holder, kind)
    var next: Int32           // next node of the same target, -1 end; free list link when unused
    var kind: UInt8
}

/// Open addressing on the target's bits (0 empty, 1 tombstone); `heads[i]` = first node of keys[i].
nonisolated struct JustWeakTable {
    var keys: UnsafeMutablePointer<UInt64>
    var heads: UnsafeMutablePointer<Int32>
    var mask: Int
    var used: Int                     // live keys + tombstones
    var live: Int                     // live keys (targets)
    var nodes: UnsafeMutablePointer<JustWeakNode>
    var nodeCap: Int
    var nodeTop: Int
    var freeNode: Int32
    var kept: UnsafeMutablePointer<JustValue>?; var keptCount: Int; var keptCap: Int          // KeepDuringJob, owned
    var pending: UnsafeMutablePointer<JustValue>?; var pendingCount: Int; var pendingCap: Int  // registries to clean, owned
}

@inline(__always) nonisolated private func justWeakHash(_ bits: UInt64) -> Int {
    var x = bits &* 0x9E37_79B9_7F4A_7C15
    x ^= x >> 29
    return Int(truncatingIfNeeded: x)
}

nonisolated private func justWeakTable(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustWeakTable> {
    if let w = h.pointee.weak { return w.assumingMemoryBound(to: JustWeakTable.self) }
    let t = UnsafeMutablePointer<JustWeakTable>.allocate(capacity: 1)
    let cap = 64
    let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: cap); keys.initialize(repeating: 0, count: cap)
    let heads = UnsafeMutablePointer<Int32>.allocate(capacity: cap); heads.initialize(repeating: -1, count: cap)
    let nodes = UnsafeMutablePointer<JustWeakNode>.allocate(capacity: 64)
    t.initialize(to: JustWeakTable(keys: keys, heads: heads, mask: cap - 1, used: 0, live: 0, nodes: nodes, nodeCap: 64,
                                   nodeTop: 0, freeNode: -1, kept: nil, keptCount: 0, keptCap: 0,
                                   pending: nil, pendingCount: 0, pendingCap: 0))
    h.pointee.weak = UnsafeMutableRawPointer(t)
    return t
}

/// Slot of `bits`, or -1.
nonisolated private func justWeakFind(_ t: UnsafeMutablePointer<JustWeakTable>, _ bits: UInt64) -> Int {
    var i = justWeakHash(bits) & t.pointee.mask
    while true {
        let k = t.pointee.keys[i]
        if k == bits { return i }
        if k == 0 { return -1 }
        i = (i &+ 1) & t.pointee.mask
    }
}

nonisolated private func justWeakRehash(_ t: UnsafeMutablePointer<JustWeakTable>, _ ncap: Int) {
    let ok = t.pointee.keys, oh = t.pointee.heads, ocap = t.pointee.mask + 1
    let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: ncap); keys.initialize(repeating: 0, count: ncap)
    let heads = UnsafeMutablePointer<Int32>.allocate(capacity: ncap); heads.initialize(repeating: -1, count: ncap)
    for i in 0..<ocap where ok[i] > 1 {
        var j = justWeakHash(ok[i]) & (ncap - 1)
        while keys[j] != 0 { j = (j + 1) & (ncap - 1) }
        keys[j] = ok[i]; heads[j] = oh[i]
    }
    ok.deallocate(); oh.deallocate()
    t.pointee.keys = keys; t.pointee.heads = heads; t.pointee.mask = ncap - 1; t.pointee.used = t.pointee.live
}

/// Slot for `bits`, inserting the key (head -1) when absent.
nonisolated private func justWeakSlot(_ t: UnsafeMutablePointer<JustWeakTable>, _ bits: UInt64) -> Int {
    let f = justWeakFind(t, bits)
    if f >= 0 { return f }
    if (t.pointee.used + 1) * 2 > t.pointee.mask + 1 {
        let cap = t.pointee.mask + 1
        justWeakRehash(t, t.pointee.live * 4 > cap ? cap * 2 : cap)
    }
    var i = justWeakHash(bits) & t.pointee.mask
    while t.pointee.keys[i] > 1 { i = (i &+ 1) & t.pointee.mask }
    if t.pointee.keys[i] == 0 { t.pointee.used += 1 }
    t.pointee.keys[i] = bits; t.pointee.heads[i] = -1
    t.pointee.live += 1
    return i
}

nonisolated private func justWeakDeleteKey(_ t: UnsafeMutablePointer<JustWeakTable>, _ i: Int) {
    t.pointee.keys[i] = 1; t.pointee.heads[i] = -1
    t.pointee.live -= 1
}

nonisolated private func justWeakNewNode(_ t: UnsafeMutablePointer<JustWeakTable>) -> Int32 {
    if t.pointee.freeNode >= 0 {
        let n = t.pointee.freeNode
        t.pointee.freeNode = t.pointee.nodes[Int(n)].next
        return n
    }
    if t.pointee.nodeTop == t.pointee.nodeCap {
        let ncap = t.pointee.nodeCap * 2
        let nn = UnsafeMutablePointer<JustWeakNode>.allocate(capacity: ncap)
        nn.moveInitialize(from: t.pointee.nodes, count: t.pointee.nodeTop)
        t.pointee.nodes.deallocate()
        t.pointee.nodes = nn; t.pointee.nodeCap = ncap
    }
    let n = Int32(t.pointee.nodeTop)
    t.pointee.nodeTop += 1
    return n
}

@inline(__always) nonisolated private func justWeakFreeNode(_ t: UnsafeMutablePointer<JustWeakTable>, _ n: Int32) {
    t.pointee.nodes[Int(n)].holder = nil
    t.pointee.nodes[Int(n)].next = t.pointee.freeNode
    t.pointee.freeNode = n
}

@inline(__always) nonisolated private func justWeakSetFlag(_ v: JustValue, _ on: Bool) {
    if v.isObj {
        if on { v.objPtr.pointee.flags |= JustObjFlags.hasWeakRefs } else { v.objPtr.pointee.flags &= ~JustObjFlags.hasWeakRefs }
    } else if v.isSymbol {
        if on { v.symPtr.pointee.flags |= JustSymbolFlags.hasWeakRefs } else { v.symPtr.pointee.flags &= ~JustSymbolFlags.hasWeakRefs }
    }
}

/// The target is in the weak table (some holder references it weakly).
@inline(__always) nonisolated func justWeakIsRegistered(_ v: JustValue) -> Bool {
    if v.isObj { return v.objPtr.pointee.flags & JustObjFlags.hasWeakRefs != 0 }
    if v.isSymbol { return v.symPtr.pointee.flags & JustSymbolFlags.hasWeakRefs != 0 }
    return false
}

/// Contract entry: `target` is an OBJECT cell (JustObject*). Symbols: justWeakAddValue. `index` is unused (holders
/// locate their entries by the target's bits: map entries and registry cells move).
nonisolated func justWeakAdd(_ h: JustHeapPtr, target: UnsafeMutableRawPointer /*cell*/, holder: UnsafeMutableRawPointer, kind: JustWeakKind, index: Int32) {
    justWeakAddValue(h, target: .obj(target.assumingMemoryBound(to: JustObject.self)), holder: holder, kind: kind)
}
/// Contract entry: `target` is an OBJECT cell. Symbols: justWeakRemoveValue.
nonisolated func justWeakRemove(_ h: JustHeapPtr, target: UnsafeMutableRawPointer, holder: UnsafeMutableRawPointer) {
    justWeakRemoveValue(h, target: .obj(target.assumingMemoryBound(to: JustObject.self)), holder: holder)
}

/// Registers one weak reference from `holder` to `target` (an object or a symbol; borrowed, not retained).
nonisolated func justWeakAddValue(_ h: JustHeapPtr, target: JustValue, holder: UnsafeMutableRawPointer, kind: JustWeakKind) {
    precondition(target.isObj || target.isSymbol, "justWeakAdd: target must be an object or a symbol")
    let t = justWeakTable(h)
    let i = justWeakSlot(t, target.bits)
    var n = t.pointee.heads[i]
    while n >= 0 {
        let nd = t.pointee.nodes + Int(n)
        if nd.pointee.holder == holder && nd.pointee.kind == kind.rawValue { nd.pointee.count += 1; return }
        n = nd.pointee.next
    }
    let m = justWeakNewNode(t)
    (t.pointee.nodes + Int(m)).initialize(to: JustWeakNode(holder: holder, count: 1, next: t.pointee.heads[i], kind: kind.rawValue))
    t.pointee.heads[i] = m
    justWeakSetFlag(target, true)
}

/// Drops one registration of `holder` on `target` (any kind; no-op when there is none).
nonisolated func justWeakRemoveValue(_ h: JustHeapPtr, target: JustValue, holder: UnsafeMutableRawPointer) {
    guard let w = h.pointee.weak else { return }
    let t = w.assumingMemoryBound(to: JustWeakTable.self)
    let i = justWeakFind(t, target.bits)
    if i < 0 { return }
    var prev: Int32 = -1
    var n = t.pointee.heads[i]
    while n >= 0 {
        let nd = t.pointee.nodes + Int(n)
        if nd.pointee.holder == holder {
            nd.pointee.count -= 1
            if nd.pointee.count == 0 {
                if prev < 0 { t.pointee.heads[i] = nd.pointee.next } else { t.pointee.nodes[Int(prev)].next = nd.pointee.next }
                justWeakFreeNode(t, n)
                if t.pointee.heads[i] < 0 { justWeakDeleteKey(t, i); justWeakSetFlag(target, false) }
            }
            return
        }
        prev = n; n = nd.pointee.next
    }
}

/// Calls `body(holder, kind)` for every node of `target` (read-only walk; the collector's ephemeron step).
@inline(__always) nonisolated func justWeakForEachHolder(_ h: JustHeapPtr, _ target: JustValue,
                                                         _ body: (UnsafeMutableRawPointer, UInt8) -> Void) {
    guard let w = h.pointee.weak else { return }
    let t = w.assumingMemoryBound(to: JustWeakTable.self)
    let i = justWeakFind(t, target.bits)
    if i < 0 { return }
    var n = t.pointee.heads[i]
    while n >= 0 {
        let nd = t.pointee.nodes[Int(n)]
        if let hd = nd.holder { body(hd, nd.kind) }
        n = nd.next
    }
}

/// `target` is dying (its count reached zero or the collector found it garbage): clear every holder. Called with
/// the target's memory still valid; the target is not retained by anything here.
@inline(never) nonisolated func justWeakTargetDied(_ h: JustHeapPtr, _ target: JustValue) {
    justWeakSetFlag(target, false)
    guard let w = h.pointee.weak else { return }
    var t = w.assumingMemoryBound(to: JustWeakTable.self)
    let i = justWeakFind(t, target.bits)
    if i < 0 { return }
    var n = t.pointee.heads[i]
    justWeakDeleteKey(t, i)            // detached first: the handlers below may add or remove other registrations
    while n >= 0 {
        t = h.pointee.weak.unsafelyUnwrapped.assumingMemoryBound(to: JustWeakTable.self)
        let nd = t.pointee.nodes[Int(n)]
        let next = nd.next
        justWeakFreeNode(t, n)
        if let holder = nd.holder { justWeakClearHolder(h, holder, JustWeakKind(rawValue: nd.kind) ?? .weakRef, target) }
        n = next
    }
}

nonisolated private func justWeakClearHolder(_ h: JustHeapPtr, _ holder: UnsafeMutableRawPointer, _ kind: JustWeakKind, _ target: JustValue) {
    switch kind {
    case .weakRef:
        let o = holder.assumingMemoryBound(to: JustObject.self)
        if o.pointee.a == target.bits { o.pointee.a = JustValue.undefined.bits }
    case .weakMapEntry, .weakSetEntry:
        let o = holder.assumingMemoryBound(to: JustObject.self)
        if let tbl = justPayloadPtr(o, JustMapTable.self) { _ = justMapDelete(h, tbl, target) }
    case .finalization:
        let o = holder.assumingMemoryBound(to: JustObject.self)
        guard let r = justPayloadPtr(o, JustFinRegRecord.self), let c = r.pointee.cells else { return }
        var emptied = false
        var k = 0
        while k < Int(r.pointee.count) {
            if c[k].target == target.bits { c[k].target = 0; emptied = true }
            if c[k].token == target.bits { c[k].token = 0 }
            k += 1
        }
        if emptied && !justCycleDying(o) { justWeakQueueCleanup(h, o) }
    case .wrapperBackPointer:
        holder.storeBytes(of: 0, as: UInt64.self)
    }
}

nonisolated private func justWeakPush(_ p: inout UnsafeMutablePointer<JustValue>?, _ count: inout Int, _ cap: inout Int, _ v: JustValue) {
    if count == cap {
        let ncap = cap == 0 ? 8 : cap * 2
        let n = UnsafeMutablePointer<JustValue>.allocate(capacity: ncap)
        if let old = p { n.moveInitialize(from: old, count: count); old.deallocate() }
        p = n; cap = ncap
    }
    (p.unsafelyUnwrapped + count).initialize(to: v)
    count += 1
}

// MARK: FinalizationRegistry cleanup queue (D47: callbacks fire)

/// A registry with emptied cells waiting for its cleanup job (owned; its record's `cleanupPending` is set), or
/// .undefined. BLT-09/BLT-28 enqueue a `finalizationCleanup` job per registry, clear `cleanupPending` and run
/// CleanupFinalizationRegistry over the cells whose target is 0.
nonisolated func justWeakTakePendingCleanup(_ h: JustHeapPtr) -> JustValue {
    guard let w = h.pointee.weak else { return .undefined }
    let t = w.assumingMemoryBound(to: JustWeakTable.self)
    if t.pointee.pendingCount == 0 { return .undefined }
    t.pointee.pendingCount -= 1
    return t.pointee.pending.unsafelyUnwrapped[t.pointee.pendingCount]
}
/// Queues FinalizationRegistry `o` for cleanup once (no-op while its record's `cleanupPending` is set). BLT-09: also
/// re-queues a registry whose cleanup job stopped on an exception with emptied cells left.
nonisolated func justWeakQueueCleanup(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    guard let r = justPayloadPtr(o, JustFinRegRecord.self), !r.pointee.cleanupPending else { return }
    r.pointee.cleanupPending = true
    let t = justWeakTable(h)
    justWeakPush(&t.pointee.pending, &t.pointee.pendingCount, &t.pointee.pendingCap, justDupped(.obj(o)))
}
/// BLT-09: the microtask checkpoint has weak work at its end (kept objects to clear or registries to clean up).
@inline(__always) nonisolated func justWeakHasCheckpointWork(_ h: JustHeapPtr) -> Bool {
    guard let w = h.pointee.weak else { return false }
    let t = w.assumingMemoryBound(to: JustWeakTable.self)
    return t.pointee.keptCount != 0 || t.pointee.pendingCount != 0
}
nonisolated func justWeakHasPendingCleanup(_ h: JustHeapPtr) -> Bool {
    guard let w = h.pointee.weak else { return false }
    return w.assumingMemoryBound(to: JustWeakTable.self).pointee.pendingCount != 0
}

// MARK: KeepDuringJob

/// AddToKeptObjects: `v` (borrowed) stays alive until the next justWeakClearKeptObjects.
nonisolated func justWeakKeepDuringJob(_ h: JustHeapPtr, _ v: JustValue) {
    let t = justWeakTable(h)
    // BLT-09: a deref loop on one target keeps it once (the list is a multiset otherwise; any entry suffices).
    if t.pointee.keptCount != 0 && t.pointee.kept.unsafelyUnwrapped[t.pointee.keptCount - 1].bits == v.bits { return }
    justWeakPush(&t.pointee.kept, &t.pointee.keptCount, &t.pointee.keptCap, justDupped(v))
}
/// ClearKeptObjects (the microtask checkpoint).
nonisolated func justWeakClearKeptObjects(_ h: JustHeapPtr) {
    guard let w = h.pointee.weak else { return }
    let t = w.assumingMemoryBound(to: JustWeakTable.self)
    while t.pointee.keptCount > 0 {
        t.pointee.keptCount -= 1
        let v = t.pointee.kept.unsafelyUnwrapped[t.pointee.keptCount]
        justFree(h, v)
    }
}

/// Registered targets (diagnostics, tests).
nonisolated func justWeakTargetCount(_ h: JustHeapPtr) -> Int {
    guard let w = h.pointee.weak else { return 0 }
    return w.assumingMemoryBound(to: JustWeakTable.self).pointee.live
}

/// Heap teardown: the table's memory only (the values it holds die with the heap as one group).
nonisolated func justWeakTableDestroy(_ h: JustHeapPtr) {
    guard let w = h.pointee.weak else { return }
    let t = w.assumingMemoryBound(to: JustWeakTable.self)
    t.pointee.keys.deallocate(); t.pointee.heads.deallocate(); t.pointee.nodes.deallocate()
    t.pointee.kept?.deallocate(); t.pointee.pending?.deallocate()
    t.deallocate()
    h.pointee.weak = nil
}

/// The collector entry (D48): synchronous trial deletion over the live list (Cycles.swift). Returns freed objects.
nonisolated func justRunCycleCollector(_ h: JustHeapPtr) -> Int {
    justCollectCycles(h)
}
