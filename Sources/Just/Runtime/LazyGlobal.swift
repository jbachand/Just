// LazyGlobal.swift — DOM-15 (WD-13): kind-lazy shape entries (JP.kindLazy, D89) and the one dispatch for every
// reify-pending object (JustObjFlags.membersPending). JUST_ENGINE.md §9c rule 2.
//
// A LAZY ENTRY is an ordinary shape entry whose kind is lazy: the key is in the shape at its final index with its final
// attributes (so own-key sets, order, `in`, enumerability and attribute bits are right before anything exists), and
// its slot holds `.int(code)` (an IDL table code, IDLTable.swift). The object carries `membersPending`, the bit every
// property path already tests before looking at own keys (Props `justPrepareOwn`, IC `justICPrepare`, ObjectOps
// `justMaterializeOwn`); their cold halves call `justLazyPrepareSlow` / `justLazyMaterializeAll` here. Nothing on a
// hot path changed: an object without the bit pays the same single flag-byte test as before.
//
// First touch of a lazy key (get, set, has, getOwnProperty, define, delete, the VM's getVar/putVar/getField misses):
// the value is made in the global's realm, the slot gets it and the entry's kind becomes data IN PLACE
// (`justShapeMaterializeLazyEntry`: no new shape, no IC invalidated; the soundness argument is at that function).
// ownKeys / for-in / Object.keys and integrity changes materialise every lazy entry first (§9c: enumeration
// materialises every exposed interface, in order), so no consumer ever reads a lazy slot.
// When the realm's last lazy entry is gone the global loses `membersPending` and its shape summary is refreshed
// (enum caches and the for-in fast path apply again).
//
// Reify-pending objects without lazy entries are IDL prototypes (DOM-14): own-key observation (`walk == false`)
// reifies them all at once; a chain walk passing through (`walk == true`, level >= 1) reifies only when the key is
// one of their members (IDLTable.swift member sets): "a prototype that is only reached by a chain walk to a parent's
// member is not reified".

import Foundation

/// Reserves `a` on global `g` as a lazy entry (`flags`: {W, C} for interface objects, {W, E, C} for BRG-02's global
/// operations) standing for `code`. An existing key is defined eagerly instead (same position and result as the eager
/// installer's redefinition).
nonisolated func justLazyGlobalReserve(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ code: UInt32,
                                       flags: UInt32 = JP.wc) {
    if justShapeFind(g.pointee.shape, a) >= 0 {
        let v = justIDLLazyGlobalValue(h, code)
        if (code >> 16) & 0xF == JustIDLLazyWhat.hostAccessor {           // BRG-12b: an accessor cell
            let c = justAccessorCell(v)
            let getter = justDupped(c.pointee.getter), setter = justDupped(c.pointee.setter)
            justReleaseAccessorCell(h, v)
            _ = justDefineAccessor(h, g, a, getter: getter, setter: setter, flags: flags & (JP.enumerable | JP.configurable))
            return
        }
        _ = justDefineValue(h, g, a, v, flags: flags)
        return
    }
    justShapeAddOwn(h, g, a, UInt8(flags | JP.kindLazy), .int(Int32(bitPattern: code)))
    g.pointee.flags |= JustObjFlags.membersPending
    justIDLLazyGlobalAdded(h)
}

/// The cold half of the property paths' lazy test for a `membersPending` object, before looking up `a`.
/// `walk`: `o` is a prototype reached by a chain walk (not the object the operation was asked of).
@inline(never) nonisolated func justLazyPrepareSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, walk: Bool) {
    let s = o.pointee.shape
    if s.pointee.flags & JustShapeFlags.hasLazy != 0 {
        let i = justShapeFind(s, a)
        if i >= 0 && UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindLazy { justLazyMaterializeEntry(h, o, i) }
        return
    }
    if walk && !justIDLPendingMayHave(h, o, a) { return }
    justLazyReifyNow(h, o)
}

/// Every lazy own property of `o` made real (before ownKeys and integrity changes): lazy entries, then the class reify.
nonisolated func justLazyMaterializeAll(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    if o.pointee.flags & JustObjFlags.membersPending == 0 { return }
    if o.pointee.shape.pointee.flags & JustShapeFlags.hasLazy != 0 {
        var i: Int32 = 0
        while o.pointee.flags & JustObjFlags.membersPending != 0 && i < o.pointee.shape.pointee.count {
            let s = o.pointee.shape
            if justShapeKeyAt(s, i) != 0 && UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindLazy {
                justLazyMaterializeEntry(h, o, i)
            }
            i += 1
        }
        if o.pointee.flags & JustObjFlags.membersPending == 0 { return }
    }
    justLazyReifyNow(h, o)
}

/// The class `reify` of a reify-pending object (IDL prototypes), unconditionally.
nonisolated func justLazyReifyNow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    if o.pointee.flags & JustObjFlags.membersPending != 0,
       let ex = h.pointee.classes[Int(o.pointee.classID)].exotic, let reify = ex.pointee.reify {
        _ = reify(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(o))
    }
}

/// Lazy entry `i` of `o` made real: the value is made in `o`'s realm, then the slot and the entry's kind change.
@inline(never) nonisolated func justLazyMaterializeEntry(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int32) {
    // CORE-09: an Error's lazy line/column/sourceURL/stack (Runtime/Stack.swift; all at once, by reconfigure transitions).
    if o.pointee.classID == JustClass.error.rawValue { justErrorMaterialize(h, o); return }
    let a = justShapeKeyAt(o.pointee.shape, i)
    let code = UInt32(bitPattern: justSlot(o, Int(i)).pointee.int32)
    let saved = h.pointee.realm
    let realm = h.pointee.realms[Int(o.pointee.realm)] ?? saved
    if realm != saved { justEnterRealm(h, realm) }
    // BRG-19: a [Global] interface's attribute row becomes an accessor (cell in the slot, kind accessor, {E, C} kept).
    let intl = code == justIntlLazyCode                      // BLT-33: the Intl namespace (Builtins/IntlCore.swift)
    let wasm = code == justWasmLazyCode
    var accessor = false
    let v: JustValue
    if intl { v = justIntlMaterialize(h) }
    else if wasm { v = justWasmMaterialize(h) }
    else if (code >> 16) & 0xF == JustIDLLazyWhat.instanceRow { (v, accessor) = justIDLInstanceRowValue(h, code) }
    else { v = justIDLLazyGlobalValue(h, code); accessor = (code >> 16) & 0xF == JustIDLLazyWhat.hostAttr || (code >> 16) & 0xF == JustIDLLazyWhat.hostAccessor }   // BRG-08 host attrs too             // may run table code: re-find the entry afterwards
    if realm != saved { justEnterRealm(h, saved) }
    let s = o.pointee.shape
    let j = justShapeFind(s, a)
    guard j >= 0, UInt32(justShapePropFlags(s, j)) & JP.kindMask == JP.kindLazy else {
        if accessor { justReleaseAccessorCell(h, v) } else { justFree(h, v) }
        return
    }
    var nf = justShapePropFlags(s, j) & ~UInt8(JP.kindMask)
    if accessor { nf = (nf & UInt8(JP.configurable | JP.enumerable)) | UInt8(JP.kindAccessor) }
    justShapeMaterializeLazyEntry(s, index: j, nf)
    justSlot(o, Int(j)).pointee = v                          // the old slot was an int code: nothing to free
    if accessor { justShapeRefreshSummary(s) }               // hasAccessors (hasLazy stays while entries remain)
    if intl || wasm || justIDLLazyGlobalDone(h, realm) || realm.pointee.idl == nil {
        justShapeRefreshSummary(o.pointee.shape)
        if o.pointee.shape.pointee.flags & JustShapeFlags.hasLazy == 0 { o.pointee.flags &= ~JustObjFlags.membersPending }
    }
}

/// Lazy entries left on `o` (tests, census).
nonisolated func justLazyEntryCount(_ o: UnsafeMutablePointer<JustObject>) -> Int {
    let s = o.pointee.shape
    var n = 0
    for i in 0..<s.pointee.count where justShapeKeyAt(s, i) != 0 && UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindLazy { n += 1 }
    return n
}
