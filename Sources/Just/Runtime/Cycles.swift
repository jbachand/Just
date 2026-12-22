// Cycles.swift — CORE-12: the cycle collector (D48). Refcount is the only count; this only finds and frees
// garbage cycles. Synchronous trial deletion (Bacon–Rajan, quickjs gc_decref / gc_scan / gc_free_cycles) over the
// live list, with the child enumeration done once per phase through the class table's `trace` hooks. No tracing of
// live data for liveness, no write barriers, nothing on the hot paths.
//
// Graph nodes (each carries its own trial count, mutated in place and restored before anything is freed):
//   objects      every record on the live list (rc)
//   var refs     DETACHED closure cells reached from bytecode functions / mapped arguments (rc; marked by
//                `slot = Int32.min`, the slot is unused once detached and is put back). Open var refs belong to a
//                running frame: they are roots and are not entered.
//   tree shapes  rc = the objects on the shape; each holds +1 on its [[Prototype]] (immortal shapes, D27). Treating
//                the shape as a node is what lets `F.prototype` die once no live object has a shape over it
//                (instances, ctor <-> prototype cycles, destroyed realms). A garbage shape whose proto is garbage is
//                RETIRED: it drops the proto (proto = nil) and leaves `rootShapes`, so it is unreachable for ever and
//                its address can never match a live object again (IC compares stay ABA-safe: the record is not freed).
// Edges: an object's slot values; its shape (tree: the shape node; dictionary: the dict's proto, owned by the
// object); class payload values via `trace` (bytecode functions: their var refs, inline here like Free.swift);
// var ref -> its value; shape -> proto. Strings, bigints and symbols are leaves and not nodes.
//
// Ephemerons (D47): a WeakMap/WeakSet value is a child of (map AND key). Decref decrements every weak entry's value
// (map -> value edge). In the scan, the edge is restored when the SECOND of {map, key} is processed live: a live map
// increfs the values whose key is already processed (symbol keys count as live: symbols are not nodes); a live key
// with `hasWeakRefs` increfs its entry in every already-processed live map that holds it. The edges of live maps
// with garbage keys are restored after the scan; the key's death then deletes the entry.
//
// Phases: (1) decref over the live list, var refs on discovery, every shape -> proto edge; (2) scan with an
// explicit worklist (no recursion): seeds = nodes with count > 0, a node whose count goes 0 -> 1 is pushed;
// (3) restore every edge of garbage nodes so counts are exact again; (4) free: garbage is unlinked, flagged
// `gcBuffered` (justCycleDying), pinned with a bias so frees from other garbage never reach zero, then each
// object's body runs (Free.swift: weak holders cleared, slots, payload, shape), retired shapes drop their proto,
// and the records go back to the free lists. A garbage record whose count is not exactly the bias afterwards is
// referenced from somewhere the collector does not see (a broken trace): it is kept allocated, never reused, and
// counted in `h.cycleZombies` (tests assert 0).
//
// Safe points: JustRuntime.collectGarbage/idleTick (no script running, or a native that holds nothing borrowed),
// and the VM's interrupt poll (back-edges, the call stack guard), reached when allocation growth (`bytesSinceCycle`
// >= `cycleThreshold`, counted only on the malloc slow paths) requested a collection. Never inside an allocator or
// while a free drains.

import Foundation

/// Pseudo-tag a class `trace` uses to visit a JustVarRef* (not a JustValue; only the collector understands it).
nonisolated let justVarRefVisitTag: UInt64 = 0xFFF8
@inline(__always) nonisolated func justVisitVarRef(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer, _ r: UnsafeMutablePointer<JustVarRef>) {
    visit(ctx, UInt64(UInt(bitPattern: r)) | justVarRefVisitTag << 48)
}

/// True while the collector frees `o` as garbage: a finalize that reaches into ANOTHER object's payload (a map
/// iterator's table, a host record's peer) must check this first (quickjs JS_IsLiveObject); that object may
/// already have been finalized.
@inline(__always) nonisolated func justCycleDying(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.flags & JustObjFlags.gcBuffered != 0
}

nonisolated private let justCyclePin: Int32 = 0x2000_0000
nonisolated private let justVarRefMark: Int32 = Int32.min
nonisolated private enum CycleMode { static let decref: Int32 = 0, scan: Int32 = 1, restore: Int32 = 2 }
nonisolated private enum NodeTag { static let obj: UInt = 0, varRef: UInt = 1, shape: UInt = 2 }

/// A growable array of words (malloc'd; the collector allocates nothing else).
nonisolated private struct WordBuf {
    var p: UnsafeMutablePointer<UInt>? = nil
    var count = 0
    var cap = 0
    @inline(__always) mutating func push(_ w: UInt) {
        if count == cap { grow() }
        p.unsafelyUnwrapped[count] = w
        count &+= 1
    }
    mutating func grow() {
        cap = cap == 0 ? 1024 : cap * 2
        p = realloc(p, cap * MemoryLayout<UInt>.stride)!.assumingMemoryBound(to: UInt.self)
    }
    @inline(__always) mutating func pop() -> UInt { count &-= 1; return p.unsafelyUnwrapped[count] }
    func release() { free(p) }
}

nonisolated private struct JustCycleState {
    var h: JustHeapPtr
    var mode: Int32
    var work = WordBuf()            // tagged node pointers to process live
    var refs = WordBuf()            // discovered detached var refs
    var refSlots = WordBuf()        // their saved `slot`
    init(h: JustHeapPtr) { self.h = h; self.mode = 0 }
}

// MARK: Edge operations

@inline(__always) nonisolated private func cycObj(_ st: UnsafeMutablePointer<JustCycleState>, _ p: UnsafeMutablePointer<JustObject>) {
    switch st.pointee.mode {
    case CycleMode.decref: p.pointee.rc &-= 1
    case CycleMode.scan:
        p.pointee.rc &+= 1
        if p.pointee.rc == 1 { st.pointee.work.push(UInt(bitPattern: p) | NodeTag.obj) }
    default: p.pointee.rc &+= 1
    }
}

@inline(__always) nonisolated private func cycValue(_ st: UnsafeMutablePointer<JustCycleState>, _ v: JustValue) {
    if v.isObj { cycObj(st, v.objPtr) }
}

nonisolated private func cycVarRef(_ st: UnsafeMutablePointer<JustCycleState>, _ r: UnsafeMutablePointer<JustVarRef>) {
    guard r.pointee.detached else { return }       // open: owned by its frame, a root
    switch st.pointee.mode {
    case CycleMode.decref:
        r.pointee.rc &-= 1
        if r.pointee.slot != justVarRefMark {
            st.pointee.refs.push(UInt(bitPattern: r))
            st.pointee.refSlots.push(UInt(bitPattern: Int(r.pointee.slot)))
            r.pointee.slot = justVarRefMark
            cycValue(st, r.pointee.value)           // the node's own child, once
        }
    case CycleMode.scan:
        r.pointee.rc &+= 1
        if r.pointee.rc == 1 { st.pointee.work.push(UInt(bitPattern: r) | NodeTag.varRef) }
    default: r.pointee.rc &+= 1
    }
}

/// The visit function handed to class `trace` hooks.
nonisolated private let justCycleVisit: JustVisitFn = { ctx, bits in
    let st = ctx.assumingMemoryBound(to: JustCycleState.self)
    let tag = bits >> 48
    if tag == JustValue.tagObj {
        cycObj(st, UnsafeMutablePointer<JustObject>(bitPattern: UInt(bits & 0x0000_FFFF_FFFF_FFFF)).unsafelyUnwrapped)
    } else if tag == justVarRefVisitTag {
        cycVarRef(st, UnsafeMutablePointer<JustVarRef>(bitPattern: UInt(bits & 0x0000_FFFF_FFFF_FFFF)).unsafelyUnwrapped)
    }
}

@inline(__always) nonisolated private func isWeakTable(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let c = o.pointee.classID
    guard c == JustClass.weakMap.rawValue || c == JustClass.weakSet.rawValue,
          let t = justPayloadPtr(o, JustMapTable.self) else { return false }
    return t.pointee.flags & JustMapFlags.weak != 0
}

/// A key counts as processed-live for the ephemeron rule: an object already scanned live, or any non-object key.
@inline(__always) nonisolated private func keyLive(_ k: JustValue) -> Bool {
    !k.isObj || k.objPtr.pointee.flags & JustObjFlags.gcMark != 0
}

/// CORE-17: an accessor-kind slot holds a JustAccessor cell's raw pointer bits (a double to cycValue: skipped); the
/// cell's getter and setter are the object's edges. Cells are never shared (rc 1); a shared one would not be owned
/// by this record alone, so it is not visited (a leak at worst, never an extra visit).
@inline(never) nonisolated private func cycAccessorSlots(_ st: UnsafeMutablePointer<JustCycleState>, _ o: UnsafeMutablePointer<JustObject>,
                                                         _ s: UnsafeMutablePointer<JustShape>) {
    let n = Int(s.pointee.count)
    let pf = s.pointee.propFlags.unsafelyUnwrapped
    var i = 0
    while i < n {
        if UInt32(pf[i]) & JP.kindMask == JP.kindAccessor {
            let c = justAccessorCell(justSlot(o, i).pointee)
            if c.pointee.rc == 1 { cycValue(st, c.pointee.getter); cycValue(st, c.pointee.setter) }
        }
        i &+= 1
    }
}

/// Every edge of object `o`, in the current mode.
nonisolated private func cycChildren(_ st: UnsafeMutablePointer<JustCycleState>, _ o: UnsafeMutablePointer<JustObject>) {
    let h = st.pointee.h
    let s = o.pointee.shape
    if s.pointee.flags & JustShapeFlags.isDict != 0 {
        if let p = s.pointee.proto { cycObj(st, p) }
    } else if s.pointee.proto != nil {
        switch st.pointee.mode {
        case CycleMode.decref: s.pointee.rc &-= 1
        case CycleMode.scan:
            s.pointee.rc &+= 1
            if s.pointee.rc == 1 { st.pointee.work.push(UInt(bitPattern: s) | NodeTag.shape) }
        default: s.pointee.rc &+= 1
        }
    }
    let n = Int(s.pointee.count)
    var i = 0
    while i < n { cycValue(st, justSlot(o, i).pointee); i &+= 1 }
    if _slowPath(s.pointee.flags & JustShapeFlags.hasAccessors != 0) { cycAccessorSlots(st, o, s) }
    let cls = o.pointee.classID
    if cls == 0 { return }
    if cls == JustClass.bytecodeFunction.rawValue {
        if o.pointee.b != 0 {
            let refs = justFnVarRefs(o)
            let nv = Int(justFnCode(o).pointee.closureVarCount)
            var k = 0
            while k < nv { cycVarRef(st, refs[k]); k &+= 1 }
        }
        return
    }
    if isWeakTable(o) {
        let t = justPayloadPtr(o, JustMapTable.self).unsafelyUnwrapped
        guard let entries = t.pointee.entries else { return }
        let scan = st.pointee.mode == CycleMode.scan
        var k = 0
        while k < Int(t.pointee.used) {
            let e = entries + k
            if !e.pointee.key.isUninitialized && (!scan || keyLive(e.pointee.key)) { cycValue(st, e.pointee.value) }
            k &+= 1
        }
        return
    }
    if let tr = h.pointee.classes[Int(cls)].trace {
        tr(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o), justCycleVisit, UnsafeMutableRawPointer(st))
    }
}

/// Scan-phase processing of a live node.
nonisolated private func cycProcess(_ st: UnsafeMutablePointer<JustCycleState>, _ w: UInt) {
    let tag = w & 3, p = w & ~3
    if tag == NodeTag.obj {
        let o = UnsafeMutablePointer<JustObject>(bitPattern: p).unsafelyUnwrapped
        o.pointee.flags |= JustObjFlags.gcMark
        if o.pointee.flags & JustObjFlags.hasWeakRefs != 0 {
            // Ephemeron, key side: entries for `o` in maps already processed live (a map keyed by itself is its own case).
            let h = st.pointee.h
            justWeakForEachHolder(h, .obj(o)) { holder, kind in
                guard kind == JustWeakKind.weakMapEntry.rawValue || kind == JustWeakKind.weakSetEntry.rawValue else { return }
                let m = holder.assumingMemoryBound(to: JustObject.self)
                guard m != o, m.pointee.flags & JustObjFlags.gcMark != 0, let t = justPayloadPtr(m, JustMapTable.self) else { return }
                let idx = justMapFind(h, t, .obj(o))
                if idx >= 0 { cycValue(st, t.pointee.entries.unsafelyUnwrapped[Int(idx)].value) }
            }
        }
        cycChildren(st, o)
    } else if tag == NodeTag.varRef {
        cycValue(st, UnsafeMutablePointer<JustVarRef>(bitPattern: p).unsafelyUnwrapped.pointee.value)
    } else {
        if let pr = UnsafeMutablePointer<JustShape>(bitPattern: p).unsafelyUnwrapped.pointee.proto { cycObj(st, pr) }
    }
}

@inline(__always) nonisolated private func cycDrain(_ st: UnsafeMutablePointer<JustCycleState>) {
    while st.pointee.work.count > 0 { cycProcess(st, st.pointee.work.pop()) }
}

// MARK: The collector

/// Runs one collection; returns the number of objects freed. A no-op while a free drains or a collection runs.
nonisolated func justCollectCycles(_ h: JustHeapPtr) -> Int {
    if h.pointee.freeDraining || h.pointee.cycleRunning { return 0 }
    h.pointee.cycleRunning = true
    h.pointee.cycleRequested = false
    let t0 = DispatchTime.now().uptimeNanoseconds
    let stp = UnsafeMutablePointer<JustCycleState>.allocate(capacity: 1)
    stp.initialize(to: JustCycleState(h: h))
    defer { stp.pointee.work.release(); stp.pointee.refs.release(); stp.pointee.refSlots.release(); stp.deallocate() }

    // (1) decref
    stp.pointee.mode = CycleMode.decref
    var o = h.pointee.gcHead
    while let p = o { cycChildren(stp, p); o = p.pointee.gcNext }
    let shapes = h.pointee.allShapes
    for s in shapes { if let pr = s.pointee.proto { pr.pointee.rc &-= 1 } }

    // (2) scan: seeds first (before any increment), then every object still counted
    stp.pointee.mode = CycleMode.scan
    let nrefs = stp.pointee.refs.count
    for k in 0..<nrefs {
        let r = UnsafeMutablePointer<JustVarRef>(bitPattern: stp.pointee.refs.p.unsafelyUnwrapped[k]).unsafelyUnwrapped
        if r.pointee.rc > 0 { stp.pointee.work.push(UInt(bitPattern: r) | NodeTag.varRef) }
    }
    for s in shapes where s.pointee.proto != nil && s.pointee.rc > 0 { stp.pointee.work.push(UInt(bitPattern: s) | NodeTag.shape) }
    cycDrain(stp)
    o = h.pointee.gcHead
    while let p = o {
        assert(p.pointee.rc >= 0, "cycle collector: negative trial count (a trace visits a value it does not own)")
        if p.pointee.rc > 0 && p.pointee.flags & JustObjFlags.gcMark == 0 {
            cycProcess(stp, UInt(bitPattern: p) | NodeTag.obj)
            cycDrain(stp)
        }
        o = p.pointee.gcNext
    }

    // (3) restore the edges of garbage nodes. Shapes and var refs first: garbage objects re-count them below.
    stp.pointee.mode = CycleMode.restore
    var retire = WordBuf()
    defer { retire.release() }
    for s in shapes {
        guard let pr = s.pointee.proto, s.pointee.rc == 0 else { continue }
        pr.pointee.rc &+= 1
        if pr.pointee.flags & JustObjFlags.gcMark == 0 { retire.push(UInt(bitPattern: s)) }
    }
    for k in 0..<nrefs {
        let r = UnsafeMutablePointer<JustVarRef>(bitPattern: stp.pointee.refs.p.unsafelyUnwrapped[k]).unsafelyUnwrapped
        if r.pointee.rc == 0 { cycValue(stp, r.pointee.value) }
    }
    var garbage = WordBuf()
    defer { garbage.release() }
    o = h.pointee.gcHead
    while let p = o {
        if p.pointee.flags & JustObjFlags.gcMark == 0 {
            cycChildren(stp, p)
            garbage.push(UInt(bitPattern: p))
        } else if isWeakTable(p), let entries = justPayloadPtr(p, JustMapTable.self).unsafelyUnwrapped.pointee.entries {
            // live map, garbage key: the value edge the scan left out
            let t = justPayloadPtr(p, JustMapTable.self).unsafelyUnwrapped
            var k = 0
            while k < Int(t.pointee.used) {
                let e = entries + k
                if !e.pointee.key.isUninitialized && !keyLive(e.pointee.key) { cycValue(stp, e.pointee.value) }
                k &+= 1
            }
        }
        o = p.pointee.gcNext
    }
    // Var refs get their slots back now: the bodies below may free (and the allocator reuse) them.
    for k in 0..<nrefs {
        let r = UnsafeMutablePointer<JustVarRef>(bitPattern: stp.pointee.refs.p.unsafelyUnwrapped[k]).unsafelyUnwrapped
        r.pointee.slot = Int32(truncatingIfNeeded: Int(bitPattern: stp.pointee.refSlots.p.unsafelyUnwrapped[k]))
    }

    // (4) free
    let ng = garbage.count
    let gp = garbage.p
    for k in 0..<ng {
        let g = UnsafeMutablePointer<JustObject>(bitPattern: gp.unsafelyUnwrapped[k]).unsafelyUnwrapped
        justUnlinkLive(h, g)
        g.pointee.flags |= JustObjFlags.gcBuffered
        g.pointee.rc &+= justCyclePin
    }
    o = h.pointee.gcHead
    while let p = o { p.pointee.flags &= ~JustObjFlags.gcMark; o = p.pointee.gcNext }

    let wasDraining = h.pointee.freeDraining
    h.pointee.freeDraining = true                    // frees of non-garbage park on freeWork, drained below
    var big = WordBuf()
    defer { big.release() }
    for k in 0..<ng {
        let g = UnsafeMutablePointer<JustObject>(bitPattern: gp.unsafelyUnwrapped[k]).unsafelyUnwrapped
        if justFreeObjectBody(h, g) { big.push(UInt(bitPattern: g)) }
    }
    for k in 0..<retire.count {
        let s = UnsafeMutablePointer<JustShape>(bitPattern: retire.p.unsafelyUnwrapped[k]).unsafelyUnwrapped
        let pr = s.pointee.proto.unsafelyUnwrapped
        s.pointee.proto = nil
        if s.pointee.parent == nil {
            let key = UInt64(UInt(bitPattern: pr)) | UInt64(s.pointee.classKey) << 48
            if h.pointee.rootShapes[key] == s { h.pointee.rootShapes[key] = nil }
            if h.pointee.rootShapeLast == s { h.pointee.rootShapeLast = nil }
        }
        justShapeReleaseRetired(h, s)               // FIX-02: enum cache, keys, lookup table (only the record stays)
        justFree(h, .obj(pr))
        h.pointee.cycleShapesRetired &+= 1
    }
    while let q = h.pointee.freeWork {
        h.pointee.freeWork = q.pointee.gcNext
        let b = justFreeObjectBody(h, q)
        if justPoisonObject(q) {} else if b || h.pointee.useMalloc { free(q) } else { q.pointee.gcNext = h.pointee.freeObjects; h.pointee.freeObjects = q }
    }
    h.pointee.freeDraining = wasDraining

    var freed = 0
    var bi = 0
    for k in 0..<ng {
        let g = UnsafeMutablePointer<JustObject>(bitPattern: gp.unsafelyUnwrapped[k]).unsafelyUnwrapped
        let isBig = bi < big.count && big.p.unsafelyUnwrapped[bi] == UInt(bitPattern: g)
        if isBig { bi += 1 }
        if g.pointee.rc != justCyclePin { h.pointee.cycleZombies &+= 1; continue }   // still referenced: never reuse
        freed &+= 1
        if justPoisonObject(g) {} else if isBig || h.pointee.useMalloc { free(g) } else { g.pointee.gcNext = h.pointee.freeObjects; h.pointee.freeObjects = g }
    }

    h.pointee.bytesSinceCycle = 0
    let used = justMemoryUsed(h)                    // PERF-PROMISE: scale the trigger with the live set (Heap.swift)
    h.pointee.cycleLastUsed = used
    h.pointee.cycleSlack = max(0, used &- h.pointee.cycleBootLive) / 2
    h.pointee.cycleRuns &+= 1
    h.pointee.cycleFreed &+= freed
    h.pointee.cycleLastNanos = Int(DispatchTime.now().uptimeNanoseconds &- t0)
    h.pointee.cycleRunning = false
    return freed
}

/// PERF-PROMISE / FIX-COLLECTORTRIG: the end of boot. What is live now (the realm, the web surface, the pre-warm
/// list) is the boot graph, not growth and not garbage: the growth count and any request it made restart here, and
/// the slack is measured from here. `justHeapCreate` calls it, then `JustRuntime.init` again after its installs.
nonisolated func justCycleMarkBoot(_ h: JustHeapPtr) {
    h.pointee.bytesSinceCycle = 0
    h.pointee.cycleRequested = false
    h.pointee.cycleBootLive = justMemoryUsed(h)
    h.pointee.cycleLastUsed = h.pointee.cycleBootLive
    h.pointee.cycleSlack = 0
}

/// Allocation slow paths (malloc, not a free-list hit) call this after counting their bytes: past the threshold a
/// collection is requested at the next VM interrupt poll (never run from inside an allocator).
@inline(never) nonisolated func justCycleNoteGrowth(_ h: JustHeapPtr) {
    let th = h.pointee.cycleThreshold
    guard th > 0 && h.pointee.bytesSinceCycle >= th else { return }
    if h.pointee.cycleRequested {
        // FIX-COLLECTORTRIG: the back-edge poll is advisory (VM/Poll.swift): a request patches only the codes that
        // existed then, so a loop compiled later (no calls) never sees it. Ask again every threshold of growth.
        if h.pointee.bytesSinceCycle &- h.pointee.cycleRequestedAt >= th {
            h.pointee.cycleRequestedAt = h.pointee.bytesSinceCycle
            justRequestInterrupt(h)
        }
        return
    }
    let window = th &+ h.pointee.cycleSlack
    if h.pointee.bytesSinceCycle >= window || justMemoryUsed(h) &- h.pointee.cycleLastUsed >= window {
        h.pointee.cycleRequested = true
        h.pointee.cycleRequestedAt = h.pointee.bytesSinceCycle
        justRequestInterrupt(h)
    }
}
