// IDLTable.swift — DOM-15 (WD-13): the per-realm side of the generated `JustIDLTable` (JUST_ENGINE.md §9c rule 2, D89).
//
// DOM-14 (Bindings/) makes interface objects and prototypes on first use and reifies a prototype's members on the
// first own-key observation. This file adds what makes the generated surface cost nothing until touched:
//
//   * `justIDLInstall(h, table, exposed:, eager:)`: attach the table to the current realm and reserve every exposed
//     interface name (+ [LegacyWindowAlias] names, [LegacyFactoryFunction]s) on the global, in table (= Safari capture)
//     order, as kind-lazy shape entries (Runtime/LazyGlobal.swift). Nothing else is made: no function, no prototype.
//     `eager: true` (default from `JUST_IDL_EAGER=1`) is the reference form: DOM-14's `justIDLDefineGlobal` for every
//     row, then every prototype reified. Lazy and eager must agree on every observation (IDLLazyTests).
//   * `JustIDLLazyState` (hung off the realm cache): the count of lazy global entries left (when it reaches 0 the
//     global drops its `membersPending` bit and goes back to the plain paths), and per-interface MEMBER SETS.
//   * Member sets implement the chain-walk half of §9c rule 2: "a prototype that is only reached by a chain walk to a
//     parent's member is not reified". A pending prototype met at walk level >= 1 (Props/IC) reifies only when the key
//     is one of its members; the set (open-addressed atoms, built on the first such walk, freed at reify) answers that
//     without making any function. Own-key observations (level 0, ownKeys, define, delete) still reify all at once.
//   * The value of a lazy global entry (`justIDLLazyGlobalValue`): the interface object, an alias of it, or a factory.
//
// Teardown: `justIDLDetach` frees the state (DOM-14's cache owns the pointer); justRealmDestroy / justHeapDestroy /
// JustRuntime.teardown call `justIDLDetach` / `justIDLDetachAll`.

import Foundation

/// Per-realm lazy state (owned by `JustIDLRealmCache.lazy`).
nonisolated struct JustIDLLazyState {
    var lazyGlobals: Int                                        // kind-lazy entries still on the realm's global
    var memberSets: UnsafeMutablePointer<UnsafeMutablePointer<UInt32>?>   // [count]: nil until a walk asks
    var count: Int
}

/// `JUST_IDL_EAGER=1`: install every table eagerly (materialise + reify all at realm setup), the parity reference.
/// Read at each install (not cached in a `let`): DOM-17's parity tests make lazy and eager realms in one process.
nonisolated var justIDLEagerDefault: Bool { getenv("JUST_IDL_EAGER").map { String(cString: $0) == "1" } ?? false }

nonisolated func justIDLLazyStateOf(_ c: UnsafeMutablePointer<JustIDLRealmCache>) -> UnsafeMutablePointer<JustIDLLazyState> {
    if let s = c.pointee.lazy { return s }
    let n = max(c.pointee.count, 1)
    let sets = UnsafeMutablePointer<UnsafeMutablePointer<UInt32>?>.allocate(capacity: n)
    sets.initialize(repeating: nil, count: n)
    let s = UnsafeMutablePointer<JustIDLLazyState>.allocate(capacity: 1)
    s.initialize(to: JustIDLLazyState(lazyGlobals: 0, memberSets: sets, count: n))
    c.pointee.lazy = s
    return s
}

/// Called by `justIDLDetach`.
nonisolated func justIDLLazyStateFree(_ c: UnsafeMutablePointer<JustIDLRealmCache>) {
    guard let s = c.pointee.lazy else { return }
    c.pointee.lazy = nil
    for i in 0..<s.pointee.count { s.pointee.memberSets[i]?.deallocate() }
    s.pointee.memberSets.deallocate()
    s.deallocate()
}

/// Detaches the IDL tables of every realm of `h` (teardown; idempotent).
nonisolated func justIDLDetachAll(_ h: JustHeapPtr) {
    for i in 0..<256 { if let r = h.pointee.realms[i], r.pointee.idl != nil { justIDLDetach(h, r) } }
}

// MARK: - Install

@inline(__always) nonisolated func justIDLIsExposed(_ row: UnsafeMutablePointer<JustIDLInterface>, _ mask: UInt16) -> Bool {
    row.pointee.exposed == 0 || row.pointee.exposed & mask != 0          // 0: no [Exposed] (callback interfaces)
}

/// Lazy global entry codes: interface id | what << 16 | factory index << 20.
/// `hostOp` (BRG-02): a global operation from `justTimerOps` (Host/Timers.swift), low 16 bits = its index; needs no table.
/// Indices from `justBase64OpBase` (0x100) are BRG-04's atob / btoa (DOM/Base64Global.swift).
/// `hostAttr` (BRG-08): a global ACCESSOR from `justWebGlobalAttrs` (DOM/Performance.swift), low 16 bits = its index;
/// the entry materialises as an accessor property (value = an accessor cell, Runtime/LazyGlobal.swift).
/// `instanceRow` (BRG-19): row (code >> 20) of the [Global] interface's instance rows (`unforgeable`), defined on the
/// global itself; an attribute row materialises as an accessor (`justIDLInstanceRowValue`).
/// `hostAccessor` (BRG-12b): a getter-only global accessor from `justStorageGlobalAccessors` (DOM/Storage.swift); the
/// value is an accessor cell and the entry materialises as an accessor.
nonisolated enum JustIDLLazyWhat {
    static let interface: UInt32 = 0, alias: UInt32 = 1, factory: UInt32 = 2, hostOp: UInt32 = 3, hostAttr: UInt32 = 4,
                     instanceRow: UInt32 = 5, hostAccessor: UInt32 = 6
}

/// Attaches `table` to the current realm and puts its exposed interfaces on the global (lazy unless `eager`).
/// `include` (HOST-03 profiles, API/Profiles.swift): per interface id, false = left off the global (nil = all).
nonisolated func justIDLInstall(_ h: JustHeapPtr, _ table: JustIDLTable, exposed: UInt16 = JustIDLExposed.window,
                                eager: Bool = justIDLEagerDefault, include: [Bool]? = nil) {
    justIDLAttach(h, table)
    let c = justIDLCacheOrDie(h)
    // Rows are in ascending emitted position within each list. Remove from the end before
    // creating any prototype or pending-member index.
    for member in table.memberExposures.reversed() where member.mask & exposed == 0 {
        let row = justIDLInterfaceRow(c, member.interfaceID)
        switch member.kind {
        case .prototype: row.pointee.proto.remove(at: member.index)
        case .staticMembers: row.pointee.statics.remove(at: member.index)
        case .instance: row.pointee.unforgeable.remove(at: member.index)
        }
    }
    let n = c.pointee.count
    justIDLInstallGlobalInterface(h, c, exposed: exposed, eager: eager, include: include)   // BRG-19: before the interface objects (WebKit order)
    if eager {
        for id in 0..<n where justIDLIsExposed(justIDLInterfaceRow(c, id), exposed) && include?[id] != false
            && justIDLInterfaceRow(c, id).pointee.flags & JustIDLFlags.hostInstalled == 0 { justIDLDefineGlobal(h, id) }
        justIDLReifyAll(h)
        return
    }
    let g = h.pointee.realm.pointee.global
    for id in 0..<n {
        let row = justIDLInterfaceRow(c, id)
        if !justIDLIsExposed(row, exposed) || row.pointee.flags & (JustIDLFlags.noInterfaceObject | JustIDLFlags.hostInstalled) != 0 || include?[id] == false { continue }
        justLazyGlobalReserve(h, g, justStaticAtom(h, row.pointee.name), UInt32(id))
        for a in row.pointee.aliases {
            justLazyGlobalReserve(h, g, justStaticAtom(h, a), UInt32(id) | JustIDLLazyWhat.alias << 16)
        }
        for (k, f) in row.pointee.factories.enumerated() {
            justLazyGlobalReserve(h, g, justStaticAtom(h, f.name), UInt32(id) | JustIDLLazyWhat.factory << 16 | UInt32(k) << 20)
        }
    }
}

// MARK: - [Global] interface (BRG-19)

/// The first exposed [Global] interface of the table becomes the global's interface: `globalID`, the global's
/// [[Prototype]] = its interface prototype object, and its instance rows as own properties of the global (lazy entries,
/// in row order; `justIDLGlobalRowDeferred` rows are left for the host to add later, Page/Window.swift).
nonisolated func justIDLInstallGlobalInterface(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustIDLRealmCache>, exposed: UInt16, eager: Bool,
                                               include: [Bool]? = nil) {
    var gid = -1
    if exposed & JustIDLExposed.window != 0 {
        for id in 0..<c.pointee.count where include?[id] != false {
            let row = justIDLInterfaceRow(c, id)
            if row.pointee.flags & JustIDLFlags.global != 0 && justIDLIsExposed(row, exposed)
                && row.pointee.exposed & JustIDLExposed.window != 0 { gid = id; break }
        }
    } else {
        // DOM-23 (worker scopes): the most derived exposed [Global] interface (DedicatedWorkerGlobalScope over
        // WorkerGlobalScope).
        var best = -1
        for id in 0..<c.pointee.count where include?[id] != false {
            let row = justIDLInterfaceRow(c, id)
            guard row.pointee.flags & JustIDLFlags.global != 0, row.pointee.exposed != 0, row.pointee.exposed & exposed != 0 else { continue }
            var d = 0, k = Int(row.pointee.parent)
            while k >= 0 && k < c.pointee.count && d < 64 { d += 1; k = Int(justIDLInterfaceRow(c, k).pointee.parent) }
            if d > best { best = d; gid = id }
        }
    }
    guard gid >= 0 else { return }
    c.pointee.globalID = gid
    let g = h.pointee.realm.pointee.global
    justObjectSetProto(h, g, justIDLPrototype(h, gid))
    // The instance rows of the [Global] interface and of its [Global] ancestors (ancestors first).
    var chain: [Int] = []
    var k = gid
    while k >= 0 && k < c.pointee.count && chain.count < 64 {
        if justIDLInterfaceRow(c, k).pointee.flags & JustIDLFlags.global != 0 { chain.insert(k, at: 0) }
        k = Int(justIDLInterfaceRow(c, k).pointee.parent)
    }
    for id in chain {
        let rows = justIDLInterfaceRow(c, id).pointee.unforgeable
        for k in rows.indices where !justIDLGlobalRowDeferred(h, rows[k]) { justIDLReserveInstanceRow(h, g, id, k, eager: eager) }
    }
}

/// Puts instance row `k` of interface `gid` on global `g`: a lazy entry (attributes kept, W dropped for accessors),
/// or the property itself when `eager`. A key the global already has is left alone.
nonisolated func justIDLReserveInstanceRow(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ gid: Int, _ k: Int, eager: Bool) {
    let c = justIDLCacheOrDie(h)
    let m = justIDLInterfaceRow(c, gid).pointee.unforgeable[k]
    let a = justIDLRowAtom(h, m)
    if justShapeFind(g.pointee.shape, a) >= 0 { return }   // an existing global property wins (host / builtin)
    if eager { justIDLDefineRows(h, c, g, [m]); return }
    var flags: UInt32
    switch m {
    case .method(_, _, _, _, let at), .methodNamed(_, _, _, _, _, let at), .constant(_, _, let at): flags = UInt32(at.rawValue)
    case .getter(_, _, _, let at), .accessor(_, _, _, _, let at): flags = UInt32(at.rawValue) & (JP.configurable | JP.enumerable)
    default: flags = JP.wc
    }
    justShapeAddOwn(h, g, a, UInt8(flags | JP.kindLazy), .int(Int32(bitPattern: UInt32(gid) | JustIDLLazyWhat.instanceRow << 16 | UInt32(k) << 20)))
    g.pointee.flags |= JustObjFlags.membersPending
    justIDLLazyGlobalAdded(h)
}

/// The value of an instance-row lazy entry (owned; current realm = the global's): (data value, false) or
/// (accessor cell, true). The row is defined on a scratch object and its descriptor taken over.
nonisolated func justIDLInstanceRowValue(_ h: JustHeapPtr, _ code: UInt32) -> (JustValue, Bool) {
    guard let c = justIDLCache(h) else { return (.undefined, false) }
    let id = Int(code & 0xFFFF), k = Int(code >> 20)
    guard id < c.pointee.count else { return (.undefined, false) }
    let rows = justIDLInterfaceRow(c, id).pointee.unforgeable
    guard k < rows.count else { return (.undefined, false) }
    let tmp = justNewObject(h, proto: nil)
    justIDLDefineRows(h, c, tmp, [rows[k]])
    var d = JustPropDesc()
    var out: (JustValue, Bool) = (.undefined, false)
    if justGetOwn(h, tmp, justIDLRowAtom(h, rows[k]), &d) > 0 {
        if d.flags & (JP.hasGet | JP.hasSet) != 0 {
            out = (justNewAccessorCell(h, getter: d.getter, setter: d.setter), true)
            d.getter = .undefined; d.setter = .undefined
        } else {
            out = (d.value, false); d.value = .undefined
        }
        justFreePropDesc(h, &d)
    }
    justFree(h, .obj(tmp))
    return out
}

/// Eager reference: every interface's prototype made and reified (namespaces and callback interfaces have none).
nonisolated func justIDLReifyAll(_ h: JustHeapPtr) {
    let c = justIDLCacheOrDie(h)
    for id in 0..<c.pointee.count {
        let f = justIDLInterfaceRow(c, id).pointee.flags
        if f & (JustIDLFlags.namespace | JustIDLFlags.callbackInterface) != 0 { continue }
        justLazyReifyNow(h, justIDLPrototype(h, id))
    }
}

/// The value a lazy global entry stands for (owned), in the CURRENT realm (the caller entered the global's realm).
/// `.undefined` when the table is detached.
nonisolated func justIDLLazyGlobalValue(_ h: JustHeapPtr, _ code: UInt32) -> JustValue {
    if (code >> 16) & 0xF == JustIDLLazyWhat.hostOp {                                   // BRG-02 timers, BRG-04 atob/btoa
        let i = Int(code & 0xFFFF)
        if i == justStructuredCloneOpIndex { return justStructuredCloneOpValue(h) }                    // BRG-16
        if i == justReportErrorOpIndex { return justReportErrorOpValue(h) }
        if i >= justFetchOpBase { return justFetchOpValue(h, i - justFetchOpBase) }                      // BRG-10b fetch
        return i >= justBase64OpBase ? justBase64OpValue(h, i - justBase64OpBase) : justTimerOpValue(h, i)
    }
    if (code >> 16) & 0xF == JustIDLLazyWhat.hostAttr { return justWebGlobalAttrCell(h, Int(code & 0xFFFF)) }   // BRG-08
    if (code >> 16) & 0xF == JustIDLLazyWhat.instanceRow {                                                 // BRG-19 (data rows)
        let (v, acc) = justIDLInstanceRowValue(h, code)
        if acc { justReleaseAccessorCell(h, v); return .undefined }
        return v
    }
    if (code >> 16) & 0xF == JustIDLLazyWhat.hostAccessor { return justStorageAccessorCell(h, Int(code & 0xFFFF)) }   // BRG-12b
    guard let c = justIDLCache(h) else { return .undefined }
    let id = Int(code & 0xFFFF)
    guard id < c.pointee.count else { return .undefined }
    switch (code >> 16) & 0xF {
    case JustIDLLazyWhat.factory: return justIDLNewFactory(h, id, Int(code >> 20))
    default: return justDupped(justIDLInterfaceObject(h, id))                    // the interface object, or its alias
    }
}

/// One lazy global entry fewer; true when none is left (the global may drop `membersPending`).
nonisolated func justIDLLazyGlobalDone(_ h: JustHeapPtr, _ realm: JustRealmPtr) -> Bool {
    guard let raw = realm.pointee.idl else { return true }
    let s = justIDLLazyStateOf(raw.assumingMemoryBound(to: JustIDLRealmCache.self))
    if s.pointee.lazyGlobals > 0 { s.pointee.lazyGlobals -= 1 }
    return s.pointee.lazyGlobals == 0
}
nonisolated func justIDLLazyGlobalAdded(_ h: JustHeapPtr) {
    // BRG-02: a realm without a table may hold host-op entries; with none counted, each materialisation refreshes the
    // shape summary and the global drops `membersPending` once its shape has no lazy entry left.
    guard let c = justIDLCache(h) else { return }
    justIDLLazyStateOf(c).pointee.lazyGlobals += 1
}

// MARK: - Member sets (chain-walk reify filter)

/// The atom of a prototype row's key (every row kind has one; `.tag` is @@toStringTag).
@inline(__always) nonisolated func justIDLRowAtom(_ h: JustHeapPtr, _ m: JustMember) -> JustAtom {
    switch m {
    case .method(let k, _, _, _, _), .methodNamed(let k, _, _, _, _, _), .getter(let k, _, _, _), .accessor(let k, _, _, _, _), .constant(let k, _, _),
         .alias(let k, _), .link(let k, _, _), .accessorNamed(let k, _, _, _, _, _): return justKeyAtom(h, k)
    case .tag: return JA.symToStringTag
    }
}

/// Open-addressed atom set: word 0 = mask, then mask + 1 slots (0 = empty; atom 0 is never a key).
nonisolated private func justIDLBuildMemberSet(_ h: JustHeapPtr, _ rows: [JustMember]) -> UnsafeMutablePointer<UInt32> {
    var cap = 8
    while cap < rows.count * 2 { cap <<= 1 }
    let t = UnsafeMutablePointer<UInt32>.allocate(capacity: cap + 1)
    t.initialize(repeating: 0, count: cap + 1)
    t[0] = UInt32(cap - 1)
    for m in rows {
        let a = justIDLRowAtom(h, m)
        var j = justAtomSlotHash(a) & t[0]
        while t[Int(j) + 1] != 0 && t[Int(j) + 1] != a { j = (j &+ 1) & t[0] }
        t[Int(j) + 1] = a
    }
    return t
}

@inline(__always) nonisolated private func justIDLSetHas(_ t: UnsafeMutablePointer<UInt32>, _ a: JustAtom) -> Bool {
    let mask = t[0]
    var j = justAtomSlotHash(a) & mask
    while true {
        let e = t[Int(j) + 1]
        if e == a { return true }
        if e == 0 { return false }
        j = (j &+ 1) & mask
    }
}

/// Frees interface `id`'s member set (its prototype was reified).
nonisolated func justIDLDropMemberSet(_ c: UnsafeMutablePointer<JustIDLRealmCache>, _ id: Int) {
    guard let s = c.pointee.lazy, id < s.pointee.count, let t = s.pointee.memberSets[id] else { return }
    t.deallocate()
    s.pointee.memberSets[id] = nil
}

/// A chain walk reached reify-pending `o` looking for `a`: must `o` reify first? Exactly when `a` is one of its
/// members, for an IDL prototype; any other reify-pending object answers true (conservative).
nonisolated func justIDLPendingMayHave(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Bool {
    guard let c = justIDLCacheOf(h, o), o.pointee.classID == c.pointee.protoClass,
          o.pointee.b & justIDLMarkMask == justIDLProtoMark else { return true }
    let id = Int(UInt16(truncatingIfNeeded: o.pointee.b))
    guard id < c.pointee.count else { return true }
    let s = justIDLLazyStateOf(c)
    if let t = s.pointee.memberSets[id] { return justIDLSetHas(t, a) }
    let t = justIDLBuildMemberSet(h, justIDLInterfaceRow(c, id).pointee.proto)
    s.pointee.memberSets[id] = t
    return justIDLSetHas(t, a)
}
