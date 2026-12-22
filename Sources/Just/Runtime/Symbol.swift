// Symbol.swift — JUST_PORT.md §2.6 (Core v2 contract; CORE-02).
// Symbol cells: a symbol's atom is its identity and its property key (D3). Private names are symbol cells with
// kind 1 (never enumerated, never exposed). Well-known symbols are predefined atoms (JA.symIterator …) whose cell
// is made on first use and is immortal. Symbol.for symbols are held by the registry (the string atom's entry) for
// the life of the heap, so a registered symbol is never freed.

import Foundation

/// Symbol cell (tag 0xFFFF). Its atom is its identity and its property key.
nonisolated struct JustSymbol {
    var rc: Int32
    var kind: UInt8          // 0 symbol, 1 private, 2 well-known
    var flags: UInt8         // JustSymbolFlags
    var pad: UInt16
    var atom: JustAtom
    var pad2: UInt32
    var description: JustValue   // string or undefined, owned
}
nonisolated enum JustSymbolFlags {
    static let registered: UInt8 = 1   // Symbol.for
    static let keyed: UInt8 = 2        // a shape holds the extra reference (justSymbolKeep)
    static let immortal: UInt8 = 4     // well-known
    static let hasWeakRefs: UInt8 = 8  // a weak key / WeakRef target in the heap weak table (CORE-12)
}

nonisolated func justNewSymbol(_ h: JustHeapPtr, description: JustValue /*consumed*/, kind: UInt8 = 0) -> JustValue {
    let s = UnsafeMutablePointer<JustSymbol>.allocate(capacity: 1)
    s.initialize(to: JustSymbol(rc: 1, kind: kind, flags: 0, pad: 0, atom: 0, pad2: 0, description: description))
    s.pointee.atom = justAtomTable(h).newSymbolAtom(s, private: kind == 1)
    return .symbol(s)
}

/// A well-known symbol (`JA.symIterator` …) as an owned value.
nonisolated func justWellKnownSymbol(_ h: JustHeapPtr, _ a: JustAtom) -> JustValue { justAtomToValue(h, a) }

/// A shape that adds `atom` as a key calls this once per transition: a symbol that was ever a key lives as long
/// as its immortal shape (D3). Idempotent per symbol; a no-op for string and index atoms.
nonisolated func justSymbolKeep(_ h: JustHeapPtr, _ atom: JustAtom) {
    if justAtomIsIndex(atom) { return }
    let t = justAtomTable(h)
    guard let e = t.entry(atom), e.pointee.kind == 1 || e.pointee.kind == 2, let s = e.pointee.sym else { return }
    if s.pointee.flags & (JustSymbolFlags.keyed | JustSymbolFlags.immortal) != 0 { return }
    s.pointee.flags |= JustSymbolFlags.keyed
    s.pointee.rc &+= 1
}

/// Symbol.for registry: one symbol per key string, held for the life of the heap.
nonisolated func justSymbolFor(_ h: JustHeapPtr, _ key: JustValue /*borrowed string*/) -> JustValue {
    let t = justAtomTable(h)
    let u = justStringCellUnits(key.strPtr)
    let id = u.latin1 != nil ? t.internLatin1(u.latin1!, u.count, index: false) : t.internUTF16(u.utf16.unsafelyUnwrapped, u.count, index: false)
    let e = t.entry(id).unsafelyUnwrapped
    if let s = e.pointee.sym { s.pointee.rc &+= 1; return .symbol(s) }
    justDup(key)
    let v = justNewSymbol(h, description: key)
    let s = v.symPtr
    s.pointee.flags |= JustSymbolFlags.registered
    s.pointee.rc &+= 1                       // the registry's reference
    t.entry(id).unsafelyUnwrapped.pointee.sym = s   // (re-fetch: newSymbolAtom may have moved the entries)
    return v
}
/// string or undefined (owned)
nonisolated func justSymbolKeyFor(_ h: JustHeapPtr, _ sym: JustValue) -> JustValue {
    let s = sym.symPtr
    guard s.pointee.flags & JustSymbolFlags.registered != 0 else { return .undefined }
    return justDupped(s.pointee.description)
}

/// justFreeCell's symbol arm. Reached only for symbols nothing keeps alive (never keyed, registered or well-known).
nonisolated func justFreeSymbol(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustSymbol>) {
    if s.pointee.flags & JustSymbolFlags.hasWeakRefs != 0 { justWeakTargetDied(h, .symbol(s)) }
    justAtomTable(h).releaseSymbolAtom(s.pointee.atom)
    justFree(h, s.pointee.description)
    s.deinitialize(count: 1)
    s.deallocate()
}
