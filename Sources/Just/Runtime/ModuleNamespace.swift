// ModuleNamespace.swift — CORE-22: the module namespace exotic object (ES 10.4.6), class `.moduleNamespace`.
//
// The ordinary part of the object is fixed at creation: [[Prototype]] null (immutable: `immutableProto`, so
// Object.setPrototypeOf to anything else throws jsc's "Cannot set prototype of immutable prototype object"),
// non-extensible, one own symbol property @@toStringTag = "Module" {W: false, E: false, C: false}. The string keys
// are the exports (ModuleNamespaceCreate's sorted [[Exports]]): word `a` = `JustNSRecord` (names in code-unit order
// + the var ref each name reads, +1 each, + an atom-sorted index for lookup). A binding read is the var ref's value:
// live by construction; `.uninitialized` (TDZ) throws jsc's "Cannot access 'x' before initialization.".
// Symbol keys go to the ordinary methods. Writes always refuse ([[Set]] false; strict code throws jsc's readonly
// text); a define that would change the value throws jsc's own "Cannot replace module namespace object's binding's
// value" under JP.throwFlag (Object.defineProperty), plain false otherwise (Reflect.defineProperty).

import Foundation

nonisolated struct JustNSRecord {
    var count: Int
    var names: UnsafeMutablePointer<JustAtom>?                       // [count], export order (sorted by code units)
    var refs: UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>>? // [count], owned
    var byAtom: UnsafeMutablePointer<Int32>?                          // [count], indices sorted by atom value
}

@inline(__always) nonisolated private func justNSRecordOf(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustNSRecord> {
    UnsafeMutablePointer<JustNSRecord>(bitPattern: UInt(o.pointee.a)).unsafelyUnwrapped
}

/// The export index of `a` (-1: not an export).
@inline(__always) nonisolated private func justNSFind(_ r: UnsafeMutablePointer<JustNSRecord>, _ a: JustAtom) -> Int {
    guard let idx = r.pointee.byAtom, let names = r.pointee.names else { return -1 }
    var lo = 0, hi = r.pointee.count
    while lo < hi {
        let mid = (lo + hi) >> 1
        let k = Int(idx[mid])
        let v = names[k]
        if v == a { return k }
        if v < a { lo = mid + 1 } else { hi = mid }
    }
    return -1
}

/// A new, empty namespace object for `m` (entries are set by `justModuleNamespaceSetEntries`). Owned.
nonisolated func justNewModuleNamespaceObject(_ h: JustHeapPtr, _ m: JustModuleRecord) -> UnsafeMutablePointer<JustObject> {
    let o = justNewObject(h, proto: nil, class: .moduleNamespace)
    let r = justPayloadNew(h, JustNSRecord.self)
    o.pointee.a = UInt64(UInt(bitPattern: r))
    o.pointee.flags |= JustObjFlags.immutableProto
    justShapeAddOwn(h, o, JA.symToStringTag, 0, justNewStringASCII(h, "Module"))
    _ = justOrdinaryPreventExtensions(h, o)
    return o
}

/// [[Exports]] in code-unit order with the var ref each reads (borrowed: each gets one more count).
nonisolated func justModuleNamespaceSetEntries(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                               _ entries: [(JustAtom, UnsafeMutablePointer<JustVarRef>)]) {
    let r = justNSRecordOf(o)
    let n = entries.count
    guard n > 0 else { return }
    let names = UnsafeMutablePointer<JustAtom>.allocate(capacity: n)
    let refs = UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>>.allocate(capacity: n)
    let idx = UnsafeMutablePointer<Int32>.allocate(capacity: n)
    for (k, e) in entries.enumerated() {
        names[k] = e.0
        e.1.pointee.rc &+= 1
        refs[k] = e.1
    }
    let order = (0..<n).sorted { names[$0] < names[$1] }
    for (k, i) in order.enumerated() { idx[k] = Int32(i) }
    r.pointee.names = names; r.pointee.refs = refs; r.pointee.byAtom = idx; r.pointee.count = n
}

/// The binding value of export `k` (owned), or a TDZ ReferenceError (.exception).
nonisolated private func justNSValue(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustNSRecord>, _ k: Int) -> JustValue {
    let v = r.pointee.refs.unsafelyUnwrapped[k].pointee.pvalue.pointee
    if v.isUninitialized {
        return justThrowTDZ(h, justAtomToSwiftString(h, r.pointee.names.unsafelyUnwrapped[k]))
    }
    return justDupped(v)
}

/// A key the ordinary methods answer (symbols, private names).
@inline(__always) nonisolated private func justNSOrdinaryKey(_ h: JustHeapPtr, _ a: JustAtom) -> Bool {
    if justAtomIsIndex(a) { return false }
    let k = justAtomKind(h, a)
    return k == .symbol || k == .privateName
}

nonisolated private let justNSFinalize: JustFinalizeFn = { hp, op in
    let h = justHeap(hp)
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let r = UnsafeMutablePointer<JustNSRecord>(bitPattern: UInt(o.pointee.a)) else { return }
    o.pointee.a = 0
    if let refs = r.pointee.refs {
        for k in 0..<r.pointee.count { justReleaseVarRef(h, refs[k]) }
        refs.deallocate()
    }
    r.pointee.names?.deallocate(); r.pointee.byAtom?.deallocate()
    justPayloadDelete(h, r)
}

nonisolated private let justNSTrace: JustTraceFn = { _, op, visit, ctx in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let r = UnsafeMutablePointer<JustNSRecord>(bitPattern: UInt(o.pointee.a)), let refs = r.pointee.refs else { return }
    for k in 0..<r.pointee.count { justVisitVarRef(visit, ctx, refs[k]) }
}

nonisolated(unsafe) let justModuleNamespaceOps: UnsafePointer<JustExoticOps> = {
    let p = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1)
    p.initialize(to: JustExoticOps(
        getOwnProperty: { hp, op, a, outp in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            let r = justNSRecordOf(o)
            let k = justNSFind(r, a)
            if k < 0 {
                return justNSOrdinaryKey(h, a) ? justOrdinaryGetOwn(h, o, a, outp?.assumingMemoryBound(to: JustPropDesc.self)) : 0
            }
            let v = justNSValue(h, r, k)
            if v.isException { return -1 }
            if let out = outp?.assumingMemoryBound(to: JustPropDesc.self) {
                out.pointee = JustPropDesc(value: v, getter: .undefined, setter: .undefined,
                                           flags: JP.writable | JP.enumerable | JP.hasWritable | JP.hasEnumerable | JP.hasConfigurable | JP.hasValue)
            } else { justFree(h, v) }
            return 1
        },
        defineOwnProperty: { hp, op, a, dp, flags in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            let r = justNSRecordOf(o)
            let k = justNSFind(r, a)
            if k < 0 {
                if justNSOrdinaryKey(h, a) { return justOrdinaryDefine(h, o, a, dp.assumingMemoryBound(to: JustPropDesc.self), flags: flags) }
                return 0
            }
            let cur = justNSValue(h, r, k)                       // [[GetOwnProperty]] (TDZ throws)
            if cur.isException { return -1 }
            defer { justFree(h, cur) }
            let d = dp.assumingMemoryBound(to: JustPropDesc.self)
            let f = d.pointee.flags
            if f & JP.hasConfigurable != 0 && f & JP.configurable != 0 { return 0 }
            if f & JP.hasEnumerable != 0 && f & JP.enumerable == 0 { return 0 }
            if f & (JP.hasGet | JP.hasSet) != 0 { return 0 }
            if f & JP.hasWritable != 0 && f & JP.writable == 0 { return 0 }
            if f & JP.hasValue != 0 && !justSameValue(d.pointee.value, cur) {
                if d.pointee.value.isString && cur.isString && justStringEqualsCells(d.pointee.value.strPtr, cur.strPtr) { return 1 }
                if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .moduleNamespaceReplace); return -1 }
                return 0
            }
            return 1
        },
        has: { hp, op, a in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            if justNSFind(justNSRecordOf(o), a) >= 0 { return 1 }
            return justNSOrdinaryKey(h, a) ? justOrdinaryHas(h, o, a) : 0
        },
        get: { hp, op, a, receiver in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            let r = justNSRecordOf(o)
            let k = justNSFind(r, a)
            if k < 0 {
                return justNSOrdinaryKey(h, a) ? justOrdinaryGet(h, o, a, receiver: JustValue(bits: receiver)).bits : JustValue.undefined.bits
            }
            return justNSValue(h, r, k).bits
        },
        set: { hp, _, _, v, _, _ in
            justFree(justHeap(hp), JustValue(bits: v))
            return 0
        },
        delete: { hp, op, a in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            if justNSFind(justNSRecordOf(o), a) >= 0 { return 0 }
            return justNSOrdinaryKey(h, a) ? justOrdinaryDelete(h, o, a, flags: 0) : 1
        },
        ownKeys: { hp, op, lp in
            let h = justHeap(hp)
            let o = op.assumingMemoryBound(to: JustObject.self)
            let list = lp.assumingMemoryBound(to: JustValueList.self)
            let r = justNSRecordOf(o)
            if let names = r.pointee.names {
                for k in 0..<r.pointee.count { justListAppend(h, &list.pointee, justAtomToValue(h, names[k])) }
            }
            return justOrdinaryOwnKeys(h, o, [.symbols], &list.pointee) ? 1 : -1
        }))
    return UnsafePointer(p)
}()

nonisolated func justInitModuleNamespaceClass(_ t: UnsafeMutablePointer<JustClassInfo>) {
    let p = t + Int(JustClass.moduleNamespace.rawValue)
    p.pointee.flags = [.exotic, .hasPayload]
    p.pointee.exotic = justModuleNamespaceOps
    p.pointee.finalize = justNSFinalize
    p.pointee.trace = justNSTrace
}
