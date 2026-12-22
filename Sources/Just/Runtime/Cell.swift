// Cell.swift — JUST_PORT.md §2.2 (Core v2 contract; owner after CORE-00: CORE-01).
// Refcounted records other than objects, the free dispatch, and the size-class allocator.

import Foundation

/// Every refcounted record starts with `rc` at offset 0 (objects, strings, bigints, symbols, shapes,
/// var refs, accessor cells). The other 4 header bytes are type-specific.
nonisolated struct JustCellHeader { var rc: Int32; var b4: UInt16; var b6: UInt8; var b7: UInt8 }

/// Accessor property storage: the slot holds this cell's raw pointer bits; the shape flag says kind = accessor.
nonisolated struct JustAccessor { var rc: Int32; var pad: UInt32; var getter: JustValue; var setter: JustValue } // 24 B

/// Slow path of justFree: dispatches on the tag. Objects normally go to justFreeObject directly
/// (justFree tests isObj first; the iterative worklist is in Free.swift); strings, bigints and symbols
/// are leaves and are freed in place.
@inline(never) nonisolated func justFreeCell(_ h: JustHeapPtr, _ v: JustValue) {
    let t = v.tag
    if t == JustValue.tagObj { justFreeObject(h, v.objPtr); return }   // the hot case: a tail call
    if t == JustValue.tagString { justFreeString(h, v.strPtr) }
    else if t == JustValue.tagBigInt { justFreeBigInt(h, v.bigPtr) }
    else if t == JustValue.tagSymbol { justFreeSymbol(h, v.symPtr) }
}

// MARK: Size classes

/// Free-list size classes of the heap (`h.freeSlots[k]`, a block's first word links the next free block).
/// Bytes by class index: 0:32 1:64 2:128 3:256 4:512 (the 4/8/16/32/64-value slot blocks) and 5:16 6:48 7:96.
nonisolated let justSizeClassCount = 8

/// Class index for a request of `bytes`, -1 above 512 (plain malloc).
@inline(__always) nonisolated func justSizeClass(_ bytes: Int) -> Int {
    if bytes <= 64 {
        if bytes <= 32 { return bytes <= 16 ? 5 : 0 }
        return bytes <= 48 ? 6 : 1
    }
    if bytes <= 128 { return bytes <= 96 ? 7 : 2 }
    if bytes <= 256 { return 3 }
    return bytes <= 512 ? 4 : -1
}

@inline(__always) nonisolated func justSizeClassSize(_ cls: Int) -> Int {
    switch cls { case 0: return 32; case 1: return 64; case 2: return 128; case 3: return 256
                 case 4: return 512; case 5: return 16; case 6: return 48; default: return 96 }
}

/// Size-class allocation from the heap's free lists (uninitialised, 16-byte aligned). Requests up to 512 bytes
/// are rounded up to the next class (16/32/48/64/96/128/256/512); bigger ones are malloc. Pair every
/// call with `justDealloc` of the SAME `bytes`. Counted in `h.bytes` at the rounded size.
nonisolated func justAlloc(_ h: JustHeapPtr, bytes: Int) -> UnsafeMutableRawPointer {
    let cls = justSizeClass(bytes)
    if cls < 0 {
        h.pointee.bytes &+= bytes
        h.pointee.bytesSinceCycle &+= bytes
        justCycleNoteGrowth(h)
        return malloc(bytes)!
    }
    let size = justSizeClassSize(cls)
    h.pointee.bytes &+= size
    h.pointee.bytesSinceCycle &+= size
    if !h.pointee.useMalloc, let b = h.pointee.freeSlots[cls] {
        h.pointee.freeSlots[cls] = b.load(as: UnsafeMutableRawPointer?.self)
        return b
    }
    justCycleNoteGrowth(h)          // CORE-12: the slow path only
    return malloc(size)!
}

nonisolated func justDealloc(_ h: JustHeapPtr, _ p: UnsafeMutableRawPointer, bytes: Int) {
    let cls = justSizeClass(bytes)
    if cls < 0 {
        h.pointee.bytes &-= bytes
        if justPoisonSized(p, bytes: bytes) { return }
        free(p)
        return
    }
    h.pointee.bytes &-= justSizeClassSize(cls)
    if justPoisonSized(p, bytes: justSizeClassSize(cls)) { return }     // CORE-25 (debug only)
    if h.pointee.useMalloc { free(p); return }
    p.storeBytes(of: h.pointee.freeSlots[cls], as: UnsafeMutableRawPointer?.self)
    h.pointee.freeSlots[cls] = p
}

// MARK: Slot blocks (the prototype's size classes)

@inline(__always) nonisolated func justSlotClass(_ cap: UInt32) -> Int {
    switch cap { case 4: return 0; case 8: return 1; case 16: return 2; case 32: return 3; case 64: return 4; default: return -1 }
}

nonisolated func justAllocSlots(_ h: JustHeapPtr, _ cap: UInt32) -> UnsafeMutablePointer<JustValue> {
    let cls = justSlotClass(cap)
    if cls >= 0, !h.pointee.useMalloc, let b = h.pointee.freeSlots[cls] {
        h.pointee.freeSlots[cls] = b.load(as: UnsafeMutableRawPointer?.self)
        return b.assumingMemoryBound(to: JustValue.self)
    }
    return UnsafeMutableRawPointer(malloc(Int(cap) * 8)!).bindMemory(to: JustValue.self, capacity: Int(cap))
}

@inline(__always) nonisolated func justReleaseSlots(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ cap: UInt32) {
    let cls = justSlotClass(cap)
    if justPoisonSized(UnsafeMutableRawPointer(p), bytes: Int(cap) * 8) { return }     // CORE-25 (debug only)
    if cls >= 0, !h.pointee.useMalloc {
        let raw = UnsafeMutableRawPointer(p)
        raw.storeBytes(of: h.pointee.freeSlots[cls], as: UnsafeMutableRawPointer?.self)
        h.pointee.freeSlots[cls] = raw
    } else {
        free(p)
    }
}
