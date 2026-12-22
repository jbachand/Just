// FastKeys.swift — PERF-SPREAD (native-twins gate, docs/JUST.md 3k): generic fast paths for keyed access and key
// copying on ordinary objects, so library helpers (deepmerge, @wry/equality, shallowEqual, object spread) run
// without per-key descriptor round trips. Every path here answers exactly what the generic algorithm would, or
// returns nil / false-with-nothing-done so the caller runs the generic algorithm:
//   - keyed reads / `in` / writes (`o[k]`, `k in o`, `o[k] = v`) walk ordinary levels (no exotic ops, no lazy
//     members) with justShapeFind and read / write data slots; accessors, lazy slots, elements beyond the dense
//     block, guarded or non-extensible receivers and big-index string keys go generic;
//   - Object.keys copies the D26 enum cache;
//   - CopyDataProperties (`{...o}`, rest) and Object.assign take a source whose own keys are all cwe data
//     (JustEnumOwn.plainData) straight off its shape; a fresh target on the same root adopts the source's shape.

import Foundation

/// The lazy own-key flags (Props.swift justLazyOwnMask): a level carrying any of them goes generic.
nonisolated private let justFastLazyMask: UInt8 = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending

/// The atom of a string key value (interned; cached in the cell). nil for anything else, and for strings that may
/// name an element (index atoms, and the 10-character big indices of justBigIndexAtom) of an elements class.
@inline(__always) nonisolated private func justFastStringKey(_ h: JustHeapPtr, _ key: JustValue) -> JustAtom? {
    guard key.isString else { return nil }
    let s = key.strPtr
    let a = s.pointee.atom != 0 ? s.pointee.atom : justAtomFromString(h, s)
    if justAtomIsIndex(a) { return nil }
    return a
}

/// `obj[key]` for an object receiver: an owned value, or nil (generic path; nothing done).
nonisolated func justGetByValFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> JustValue? {
    if key.isInt {
        let cid = o.pointee.classID
        // PERF-OBJ: a typed array's integer key is its own element or undefined (no prototype walk, no JS).
        if justIsTypedArrayClass(cid) { return justTAGet(h, o, Int(key.int32)) }
        guard key.int32 >= 0, cid == JustClass.array.rawValue || cid == JustClass.arguments.rawValue else { return nil }
        let v = justElemFastGet(o, UInt32(key.int32))
        if v.isUninitialized { return nil }
        return justDupped(v)
    }
    return justGetByStringKeyFast(h, o, key)
}

/// justGetByValFast's string-key half, inlined into the VM's getByVal op (PERF-FORIN): the for-in body's `o[k]`.
@inline(__always) nonisolated func justGetByStringKeyFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> JustValue? {
    guard let a = justFastStringKey(h, key) else { return nil }
    let bigLen = key.strPtr.pointee.length == 10
    var cur = o
    while true {
        let cid = cur.pointee.classID
        if h.pointee.classes[Int(cid)].exotic != nil || cur.pointee.flags & justFastLazyMask != 0 { return nil }
        if justHasElements(cid) && (bigLen || (cid == JustClass.array.rawValue && a == JA.length)) { return nil }
        let s = cur.pointee.shape
        let i = justShapeFind(s, a)
        if i >= 0 {
            guard UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData else { return nil }
            return justDupped(justSlot(cur, Int(i)).pointee)
        }
        guard let p = s.pointee.proto else { return .undefined }
        cur = p
    }
}

/// `key in obj` for an object receiver: 1 / 0, or -1 for the generic path.
nonisolated func justHasByValFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> Int32 {
    if key.isInt {
        let cid = o.pointee.classID
        guard key.int32 >= 0, cid == JustClass.array.rawValue || cid == JustClass.arguments.rawValue else { return -1 }
        return justElemFastGet(o, UInt32(key.int32)).isUninitialized ? -1 : 1
    }
    guard let a = justFastStringKey(h, key) else { return -1 }
    let bigLen = key.strPtr.pointee.length == 10
    var cur = o
    while true {
        let cid = cur.pointee.classID
        if h.pointee.classes[Int(cid)].exotic != nil || cur.pointee.flags & justFastLazyMask != 0 { return -1 }
        if justHasElements(cid) && (bigLen || (cid == JustClass.array.rawValue && a == JA.length)) { return -1 }
        let s = cur.pointee.shape
        let i = justShapeFind(s, a)
        if i >= 0 { return UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindLazy ? -1 : 1 }
        guard let p = s.pointee.proto else { return 0 }
        cur = p
    }
}

/// [[Set]](key, v) on an ordinary object receiver `o` (class Object): an own writable data property is overwritten;
/// a key absent from the whole (ordinary) chain is added as an own cwe data property when `o` is extensible.
/// `v` is consumed on true; false = nothing done (generic path).
nonisolated func justPutByValFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue, _ v: JustValue) -> Bool {
    if key.isInt {
        let cid = o.pointee.classID
        // PERF-OBJ: TypedArraySetElement for a Number into a non-BigInt typed array (receiver = the array): the
        // conversion runs no JS; an index that is not valid is a no-op (still a successful [[Set]]).
        if justIsTypedArrayClass(cid) {
            guard v.isNumber else { return false }
            let k = justTAKind(o)
            if JustTAKind.isBigInt(k) { return false }
            if k <= JustTAKind.uint32 && v.isInt {
                let i = Int(key.int32)
                if i >= 0 && i < justTALen(o) {
                    let x = v.int32
                    if k <= JustTAKind.uint8 {
                        let byte = k == JustTAKind.uint8C ? UInt8(clamping: x) : UInt8(truncatingIfNeeded: x)
                        justTAData(o).storeBytes(of: byte, toByteOffset: i, as: UInt8.self)
                    } else {
                        justTAStoreRaw(k, justTAData(o) + (i << JustTAKind.shift(k)), UInt64(UInt32(bitPattern: x)))
                    }
                }
                return true
            }
            justTAPutRaw(o, Int(key.int32), justTAEncodeNumber(k, v.number))
            return true
        }
        guard key.int32 >= 0, cid == JustClass.array.rawValue || cid == JustClass.arguments.rawValue else { return false }
        return justElemFastSet(h, o, UInt32(key.int32), v)
    }
    guard o.pointee.classID == JustClass.object.rawValue, o.pointee.flags & justFastLazyMask == 0,
          let a = justFastStringKey(h, key) else { return false }
    let s0 = o.pointee.shape
    if s0.pointee.flags & (JustShapeFlags.guarded | JustShapeFlags.hasLazy) != 0 { return false }
    let i0 = justShapeFind(s0, a)
    if i0 >= 0 {
        guard UInt32(justShapePropFlags(s0, i0)) & (JP.kindMask | JP.writable) == JP.writable else { return false }
        let p = justSlot(o, Int(i0)); let old = p.pointee; p.pointee = v; justFree(h, old)
        return true
    }
    if s0.pointee.flags & JustShapeFlags.nonExtensible != 0 { return false }
    let bigLen = key.strPtr.pointee.length == 10
    var p = s0.pointee.proto
    while let cur = p {
        let cid = cur.pointee.classID
        if h.pointee.classes[Int(cid)].exotic != nil || cur.pointee.flags & justFastLazyMask != 0 { return false }
        if justHasElements(cid) && (bigLen || (cid == JustClass.array.rawValue && a == JA.length)) { return false }
        let s = cur.pointee.shape
        if justShapeFind(s, a) >= 0 { return false }
        p = s.pointee.proto
    }
    justShapeAddOwn(h, o, a, UInt8(JP.cwe), v)
    return true
}

/// Object.keys(o) off the enum cache: an owned Array, or nil (no cache: the generic path).
nonisolated func justObjectKeysFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue? {
    guard let c = justEnumCache(h, o) else { return nil }
    let l = justEnumCacheKeys(c)
    let n = Int(l.pointee.count)
    if n == 0 { return justNewArray(h, capacity: 0) }
    return justNewArrayFrom(h, justKeyListKeys(l), n, consume: false)
}

/// The JustEnumOwn summary of `o`'s own keys, or nil when `o` has no enum cache (not plain).
@inline(__always) nonisolated private func justPlainDataSource(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>)
    -> (UnsafeMutableRawPointer, UInt32)? {
    guard let c = justEnumCache(h, o) else { return nil }
    let own = justEnumCacheOwn(c)
    if own & JustEnumOwn.plainData == 0 { return nil }
    return (c, own)
}

/// Slot storage for `n` properties on an object with none yet (the doubling capacities of justAppendSlot).
@inline(__always) nonisolated private func justFastReserveSlots(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustObject>, _ n: Int) {
    if n <= justInlineSlots { return }
    var cap: UInt32 = 4
    while Int(cap) < n - justInlineSlots { cap &*= 2 }
    t.pointee.slots = justAllocSlots(h, cap)
    t.pointee.slotCap = cap
}

/// CopyDataProperties(t, o, excluded) when every own key of `o` is a cwe data property (JustEnumOwn.plainData):
/// no getter runs, so the keys and values are read off `o`'s shape in [[OwnPropertyKeys]] order. A fresh target
/// (no properties, the same root as `o`'s shape, nothing excluded) adopts `o`'s shape: the same own keys, values and
/// attributes as defining each key in turn, and the same [[OwnPropertyKeys]] order (indices sort, strings and
/// symbols keep their relative order). nil = not applicable (nothing done); else the CreateDataProperty results.
nonisolated func justCopyDataPropertiesFast(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustObject>, _ o: UnsafeMutablePointer<JustObject>,
                                            _ excl: UnsafeMutablePointer<JustValue>, _ nExcl: Int) -> Bool? {
    guard let (c, own) = justPlainDataSource(h, o) else { return nil }
    let s = o.pointee.shape
    let n = Int(s.pointee.count)
    if n == 0 { return true }
    let ts = t.pointee.shape
    if nExcl == 0, ts.pointee.count == 0, ts.pointee.proto == s.pointee.proto, ts.pointee.classKey == s.pointee.classKey,
       t.pointee.classID == JustClass.object.rawValue, o.pointee.classID == JustClass.object.rawValue,
       t.pointee.flags & justFastLazyMask == 0, t.pointee.slotCap == 0,
       ts.pointee.flags & (JustShapeFlags.isDict | JustShapeFlags.nonExtensible | JustShapeFlags.guarded | JustShapeFlags.hasLazy) == 0,
       s.pointee.flags & (JustShapeFlags.guarded | JustShapeFlags.nonExtensible) == 0 {
        justFastReserveSlots(h, t, n)
        for i in 0..<n { let v = justSlot(o, i).pointee; justDup(v); justSlot(t, i).initialize(to: v) }
        justObjectSetShape(t, s)
        return true
    }
    // Per key, in [[OwnPropertyKeys]] order: the cached list (indices ascending, then strings), then symbols.
    @inline(__always) func copy(_ a: JustAtom, _ i: Int32) -> Bool {
        for j in 0..<nExcl where justToPropertyKey(h, excl[j]) == a { return true }     // string / symbol values
        let v = justSlot(o, Int(i)).pointee
        justDup(v)
        return justDefineValue(h, t, a, v, flags: JP.cwe | JP.throwFlag) >= 0
    }
    if own & JustEnumOwn.indices == 0 {
        let at = s.pointee.atoms.unsafelyUnwrapped
        for i in 0..<n where !justAtomIsIndex(at[i]) && justAtomKind(h, at[i]) == .string {
            if !copy(at[i], Int32(i)) { return false }
        }
    } else {
        let l = justEnumCacheKeys(c)
        let keys = justKeyListKeys(l)
        for k in 0..<Int(l.pointee.count) {
            let a = justToPropertyKey(h, keys[k])
            if !copy(a, justShapeFind(s, a)) { return false }
        }
    }
    if own & JustEnumOwn.symbols != 0 {
        let at = s.pointee.atoms.unsafelyUnwrapped
        for i in 0..<n where !justAtomIsIndex(at[i]) && justAtomKind(h, at[i]) == .symbol {
            if !copy(at[i], Int32(i)) { return false }
        }
    }
    return true
}

/// PERF-OBJCREATE: no own key of `s` (the shape of an Object.assign source, enum cache `c`) exists anywhere on the
/// prototype chain of `s` (a setter, a read-only property, an exotic, lazy or elements level would all make a
/// [[Set]] on an object over that chain something other than "add a cwe data property"). The usual chain is one
/// ordinary object (Object.prototype, or the argument of Object.create): the answer for it is remembered on the
/// cache as that prototype's tree shape, which fixes its keys and that its own prototype is null, so the next call
/// is two compares instead of one lookup per key.
@inline(__always) nonisolated private func justAssignChainClear(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>,
                                                                 _ c: UnsafeMutableRawPointer) -> Bool {
    guard let p = s.pointee.proto else { return true }
    if p.pointee.shape == c.assumingMemoryBound(to: JustEnumCache.self).pointee.clearProto {
        return p.pointee.flags & justFastLazyMask == 0
    }
    return justAssignChainClearSlow(h, s, c)
}
@inline(never) nonisolated private func justAssignChainClearSlow(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustShape>,
                                                                 _ c: UnsafeMutableRawPointer) -> Bool {
    let n = Int(s.pointee.count)
    guard n > 0, let at = s.pointee.atoms else { return true }
    var p = s.pointee.proto
    var levels = 0
    while let cur = p {
        let cid = cur.pointee.classID
        if h.pointee.classes[Int(cid)].exotic != nil || cur.pointee.flags & justFastLazyMask != 0 || justHasElements(cid) { return false }
        let cs = cur.pointee.shape
        if cs.pointee.flags & JustShapeFlags.hasLazy != 0 { return false }
        for i in 0..<n where justShapeFind(cs, at[i]) >= 0 { return false }
        p = cs.pointee.proto
        levels &+= 1
    }
    if levels == 1, let p1 = s.pointee.proto, !justShapeIsDict(p1.pointee.shape) {
        c.assumingMemoryBound(to: JustEnumCache.self).pointee.clearProto = p1.pointee.shape
    }
    return true
}

/// PERF-OBJ: Object.assign into a fresh empty ordinary target (`Object.assign({}, defaults, ...)`) from a source whose
/// own keys are all cwe data strings, on the same root (proto + class) as the target: when no key exists anywhere on
/// the target's prototype chain, each [[Set]] would add a cwe data property in [[OwnPropertyKeys]] order, which is
/// exactly the source's shape (indices sort, strings keep their order) with the source's values. The target adopts
/// that shape. false = not applicable (nothing done).
nonisolated func justAssignAdoptFast(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustObject>, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let ts = t.pointee.shape, s = o.pointee.shape
    let n = Int(s.pointee.count)
    guard n > 0, ts.pointee.count == 0, t != o, t.pointee.classID == JustClass.object.rawValue,
          o.pointee.classID == JustClass.object.rawValue, t.pointee.flags & justFastLazyMask == 0, t.pointee.slotCap == 0,
          ts.pointee.proto == s.pointee.proto, ts.pointee.classKey == s.pointee.classKey,
          ts.pointee.flags & (JustShapeFlags.isDict | JustShapeFlags.nonExtensible | JustShapeFlags.guarded | JustShapeFlags.hasLazy) == 0,
          s.pointee.flags & (JustShapeFlags.isDict | JustShapeFlags.guarded | JustShapeFlags.nonExtensible) == 0,
          let (c, own) = justPlainDataSource(h, o), own & JustEnumOwn.symbols == 0 else { return false }
    // No key may meet anything on the chain (a setter, a read-only property, an exotic or lazy level).
    guard justAssignChainClear(h, s, c) else { return false }
    justFastReserveSlots(h, t, n)
    for i in 0..<n { let v = justSlot(o, i).pointee; justDup(v); justSlot(t, i).initialize(to: v) }
    justObjectSetShape(t, s)
    return true
}

/// Object.assign's per-source step for a source whose own keys are all cwe data strings (no symbols): [[Set]] on an
/// ordinary target, key by key, while each Set is a plain slot write or add (justPutByValFast's rules); at the first
/// key that is not, returns its position so the caller finishes from there with the generic steps (nothing has run
/// any JS yet, so the source still has exactly the keys and values read here). Returns the number of keys done, or
/// nil when the source does not qualify (nothing done).
///
/// PERF-OBJCREATE: a source without index keys is read in shape order (its [[OwnPropertyKeys]] order, and the order
/// of the cached list), key atoms and slots straight off the shape; onto a plain object target a key the target
/// already has as a writable data property is a slot store, and a key it lacks is added without looking at the
/// prototypes when the target has the source's prototype and justAssignChainClear holds for the source's shape.
nonisolated func justAssignFromPlainFast(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustObject>, _ o: UnsafeMutablePointer<JustObject>)
    -> (done: Int, keys: UnsafeMutablePointer<JustKeyList>)? {
    guard let (c, own) = justPlainDataSource(h, o), own & JustEnumOwn.symbols == 0 else { return nil }
    let l = justEnumCacheKeys(c)
    let keys = justKeyListKeys(l)
    let n = Int(l.pointee.count)
    var k = 0
    let s = o.pointee.shape
    if own & JustEnumOwn.indices == 0, n == Int(s.pointee.count), n > 0, t.pointee.classID == JustClass.object.rawValue,
       t.pointee.flags & justFastLazyMask == 0,
       t.pointee.shape.pointee.flags & (JustShapeFlags.guarded | JustShapeFlags.hasLazy) == 0 {
        let at = s.pointee.atoms.unsafelyUnwrapped
        var chain: Int8 = -1                                  // -1 not asked yet, 0 a prototype has a key, 1 clear
        while k < n {
            let a = at[k]
            let ts = t.pointee.shape
            let ti = justShapeFind(ts, a)
            if ti >= 0 {
                guard UInt32(justShapePropFlags(ts, ti)) & (JP.kindMask | JP.writable) == JP.writable else { break }
                let v = justSlot(o, k).pointee
                justDup(v)
                let p = justSlot(t, Int(ti)); let old = p.pointee; p.pointee = v; justFree(h, old)
            } else {
                if ts.pointee.flags & JustShapeFlags.nonExtensible != 0 { break }
                if chain < 0 { chain = ts.pointee.proto == s.pointee.proto && justAssignChainClear(h, s, c) ? 1 : 0 }
                let v = justSlot(o, k).pointee
                justDup(v)
                if chain > 0 { justShapeAddOwn(h, t, a, UInt8(JP.cwe), v) }
                else if !justPutByValFast(h, t, keys[k], v) { justFree(h, v); break }
            }
            k &+= 1
        }
        return (k, l)
    }
    while k < n {
        let kv = keys[k]
        let a = justToPropertyKey(h, kv)
        let i = justShapeFind(o.pointee.shape, a)
        if i < 0 { break }
        let v = justSlot(o, Int(i)).pointee
        justDup(v)
        if !justPutByValFast(h, t, kv, v) { justFree(h, v); break }
        k &+= 1
    }
    return (k, l)
}

/// ArraySpeciesCreate's lookups for an Array whose answer is certainly the realm's %Array% with the original
/// @@species getter: [[Prototype]] = this realm's Array.prototype, no own `constructor`, Array.prototype's own
/// `constructor` = %Array% (data), %Array%'s own @@species = the original getter (returns `this`). Every Get in
/// between is then on ordinary data / that native getter, which runs no JS: skipping them is not observable.
nonisolated func justArrSpeciesIsDefault(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    guard o.pointee.classID == JustClass.array.rawValue, let ap = justIntrinsicObject(h, .arrayProto),
          let ac = justIntrinsicObject(h, .arrayCtor) else { return false }
    let s = o.pointee.shape
    guard s.pointee.proto == ap, justShapeFind(s, JA.constructor) < 0 else { return false }
    let ps = ap.pointee.shape
    if ap.pointee.flags & justFastLazyMask != 0 { return false }
    let i = justShapeFind(ps, JA.constructor)
    guard i >= 0, UInt32(justShapePropFlags(ps, i)) & JP.kindMask == JP.kindData,
          justSlot(ap, Int(i)).pointee.bits == JustValue.obj(ac).bits else { return false }
    if ac.pointee.flags & justFastLazyMask != 0 { return false }
    let cs = ac.pointee.shape
    let j = justShapeFind(cs, JA.symSpecies)
    guard j >= 0, UInt32(justShapePropFlags(cs, j)) & JP.kindMask == JP.kindAccessor else { return false }
    return justIsNativeFn(justAccessorCell(justSlot(ac, Int(j)).pointee).pointee.getter, justSpeciesGetter)
}

/// Object.getOwnPropertySymbols(o) for a plain object whose shape has no symbol key: a new empty Array. nil = generic.
nonisolated func justObjectSymbolsFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue? {
    guard let c = justEnumCache(h, o), justEnumCacheOwn(c) & JustEnumOwn.symbols == 0 else { return nil }
    return justNewArray(h, capacity: 0)
}
