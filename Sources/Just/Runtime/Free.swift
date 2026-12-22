// Free.swift — JUST_PORT.md D7 (CORE-01): freeing an object never recurses.
//
// An object whose count reached zero is unlinked from the live list and, if another free is already
// draining on this heap, parked on the worklist `h.freeWork` (threaded through its dead `gcNext`);
// the outermost free drains the list. So freeing the head of a 10^6-link chain, a long prototype
// chain, or a Map of Maps costs one native frame, not 10^6. Class `finalize` hooks and var-ref
// releases that free further objects take the same parked path.
//
// Ownership: a parked object is dead (rc 0) and out of the live list; nothing else can reach it.
// Strings, bigints and symbols are leaves and are freed in place (a rope's children are CORE-03's).
//
// The body (release slots, payload, shape) is shared with the cycle collector's free phase (Cycles.swift,
// CORE-12), which runs it on unlinked garbage whose records it returns itself.

import Foundation

/// Unlink `p` from the live list (the shape reference is dropped later, in the body).
@inline(__always) nonisolated func justUnlinkLive(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>) {
    let prev = p.pointee.gcPrev, next = p.pointee.gcNext
    if let pv = prev { pv.pointee.gcNext = next } else { h.pointee.gcHead = next }
    if let nx = next { nx.pointee.gcPrev = prev }
    h.pointee.liveObjects &-= 1
}

/// quickjs free_object for a dead, unlinked `cur`: clear its weak holders (D47), release the slots' values,
/// the class payload (finalize) and the shape. Returns true when the record is a bigger-than-standard
/// allocation (a data-slot native) that must go back with free(). The record itself is the caller's.
@inline(__always) nonisolated func justFreeObjectBody(_ h: JustHeapPtr, _ cur: UnsafeMutablePointer<JustObject>) -> Bool {
    // One 32-bit load covers classID (bits 0-15) and flags (16-23): a plain object with no flag skips both arms.
    let word = UnsafeRawPointer(cur).load(fromByteOffset: 4, as: UInt32.self)
    if _slowPath(word & (UInt32(JustObjFlags.hasWeakRefs) << 16) != 0) { justWeakTargetDied(h, .obj(cur)) }
    let shape = cur.pointee.shape
    // CORE-17: accessor slots hold JustAccessor cells (released, the slot left undefined) — one flag test.
    if _slowPath(shape.pointee.flags & JustShapeFlags.hasAccessors != 0) { justReleaseAccessorSlots(h, cur, shape) }
    let n = Int(shape.pointee.count)
    var i = 0
    while i < n { justFree(h, justSlot(cur, i).pointee); i &+= 1 }
    if let s = cur.pointee.slots { justReleaseSlots(h, s, cur.pointee.slotCap) }
    var bigRecord = false
    if word & 0xFFFF != 0 {
        let cls = UInt16(truncatingIfNeeded: word)
        if cls == JustClass.bytecodeFunction.rawValue {
            // The engine's own hot class, inline (the prototype's path; a table call here cost the closure
            // kernel 6 % instructions): release the var refs, count = code.closureVarCount.
            if cur.pointee.b != 0 {
                let refs = justFnVarRefs(cur)
                let nv = Int(justFnCode(cur).pointee.closureVarCount)
                var k = 0
                while k < nv { justReleaseVarRef(h, refs[k]); k &+= 1 }
                justReleaseRefArray(h, refs, nv)
            }
        } else if cls != 0 {
            // Every other class: its table row (D13).
            if let fin = h.pointee.classes[Int(cls)].finalize { fin(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(cur)) }
            bigRecord = cls == JustClass.nativeFunction.rawValue && justNativeMetaOf(cur).nData != 0
        }
    }
    if shape.pointee.flags & JustShapeFlags.isDict != 0 {
        justFreeDictShape(h, shape)                  // a dictionary shape dies with its object (D24)
    } else {
        shape.pointee.rc &-= 1
    }
    return bigRecord
}

/// An object's count reached zero (rc == 0, still in the live list). Never recurses: nested frees are
/// parked on `h.freeWork` and drained by the outermost call.
nonisolated func justFreeObject(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>) {
    justUnlinkLive(h, p)
    if h.pointee.freeDraining {
        p.pointee.gcNext = h.pointee.freeWork
        h.pointee.freeWork = p
        return
    }
    h.pointee.freeDraining = true
    var cur = p
    while true {
        let bigRecord = justFreeObjectBody(h, cur)
        if justPoisonObject(cur) {
            // CORE-25: debug poisoning parked the record (no-op, compiled out, in release)
        } else if bigRecord || h.pointee.useMalloc {
            free(cur)                                    // data-slot natives are a bigger record: not a free-list size
        } else {
            cur.pointee.gcNext = h.pointee.freeObjects
            h.pointee.freeObjects = cur
        }
        guard let q = h.pointee.freeWork else { break }
        h.pointee.freeWork = q.pointee.gcNext
        cur = q
    }
    h.pointee.freeDraining = false
}
