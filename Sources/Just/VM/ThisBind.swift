// ThisBind.swift — FIX-02: OrdinaryCallBindThis (ES 10.2.1.2) for sloppy functions called with a primitive `this`.
// Strict code keeps `this` as passed; sloppy code maps undefined / null to the realm's global (done inline by the
// arms) and boxes every other primitive with ToObject ONCE per activation, so `this === this` holds.
//
// Nothing here is on a hot path. Two entry points:
//   * `justCallBytecode` (native -> JS: f.call / apply / Reflect.apply / getters / setters / callbacks) boxes at entry
//     and frees the box after the activation (one `isObj` test per native -> JS call);
//   * the VM's method frames (`'ab'.m()`, callMethod / callMethodJ) box lazily in the cold branch of the arms that
//     read `this` (pushThis / pushThisB, thisFieldArith, retThisField, FusedSlow's thisFieldArith) and of generator /
//     async record creation: the box replaces the frame's `this` slot (`callee`), which the frame then owns (the
//     primitive is released, or the slot stops being borrowed), so `ret` / the unwinder free it like any owned this.

import Foundation

/// The frame's `this` after OrdinaryCallBindThis, for a sloppy frame whose `thisV` is a primitive other than
/// undefined / null. Borrowed (the frame owns the box); `.exception` = an unsupported frame kind (raised).
@inline(never) nonisolated func justBindSloppyThis(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>) -> JustValue {
    let v = fp.pointee.thisV
    if v.isObj { return v }
    if v.isUndefinedOrNull { return .obj(h.pointee.realmGlobal.unsafelyUnwrapped) }
    let flags = fp.pointee.flags
    // Base frames get an object from their entry (justCallBytecode, generator records); only a VM method frame's
    // `this` slot can take the box.
    guard flags & (JustCallFlags.method | JustCallFlags.base) == JustCallFlags.method else {
        return justRaise(h, JustError.unsupported, Int32(JOp.pushThis.rawValue), 0)
    }
    let box = justToObject(h, v)
    let slot = fp.pointee.callee
    if flags & JustCallFlags.thisBorrowed == 0 { justFree(h, slot.pointee) }
    else { fp.pointee.flags = flags & ~JustCallFlags.thisBorrowed }
    slot.pointee = box
    fp.pointee.thisV = box
    return box
}

/// For record creation (generators, async functions): box a sloppy frame's primitive `this` first so the record,
/// and every resumed activation that borrows `this` from it, sees the object.
@inline(__always) nonisolated func justBindSloppyThisIfNeeded(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>) {
    let v = fp.pointee.thisV
    if v.isObj || v.isUndefinedOrNull || fp.pointee.code.pointee.isStrict { return }
    if fp.pointee.flags & (JustCallFlags.method | JustCallFlags.base) == JustCallFlags.method { _ = justBindSloppyThis(h, fp) }
}
