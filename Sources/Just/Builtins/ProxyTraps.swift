// ProxyTraps.swift — BLT-08: the proxy's property internal methods (ES 10.5.5 - 10.5.10), each with every invariant
// check: [[GetOwnProperty]], [[DefineOwnProperty]], [[HasProperty]], [[Get]], [[Set]], [[Delete]].
// Conventions are CORE-06/07's exotic-op ones (docs/JUST_PORT.md §2.4): 1 / 0 / -1, descriptors out OWNED, in
// BORROWED, `set` consumes `v`. A trap result `false` under JP.throwFlag throws JSC's proxy text here (the generic
// justExoticResult text would be wrong).

import Foundation

// MARK: - Descriptor helpers

@inline(__always) nonisolated private func justDescHasFields(_ d: UnsafePointer<JustPropDesc>) -> Bool {
    d.pointee.flags & (JP.hasConfigurable | JP.hasEnumerable | JP.hasWritable | JP.hasValue | JP.hasGet | JP.hasSet) != 0
}
@inline(__always) nonisolated private func justDescIsData(_ d: UnsafePointer<JustPropDesc>) -> Bool {
    d.pointee.flags & (JP.hasValue | JP.hasWritable) != 0
}

/// IsCompatiblePropertyDescriptor (ES 10.1.6.2) = ValidateAndApplyPropertyDescriptor with O undefined.
/// `current` nil = the target has no such own property.
nonisolated func justProxyCompatible(_ extensible: Bool, _ d: UnsafePointer<JustPropDesc>, _ current: UnsafePointer<JustPropDesc>?) -> Bool {
    guard let cur = current else { return extensible }
    if !justDescHasFields(d) { return true }
    let df = d.pointee.flags, cf = cur.pointee.flags
    if cf & JP.configurable == 0 {
        if df & JP.hasConfigurable != 0 && df & JP.configurable != 0 { return false }
        if df & JP.hasEnumerable != 0 && (df & JP.enumerable != 0) != (cf & JP.enumerable != 0) { return false }
        let dAcc = justIsAccessorDesc(d), cAcc = justIsAccessorDesc(cur)
        if (dAcc || justDescIsData(d)) && dAcc != cAcc { return false }
        if cAcc {
            if df & JP.hasGet != 0 && !justSameValue(d.pointee.getter, cur.pointee.getter) { return false }
            if df & JP.hasSet != 0 && !justSameValue(d.pointee.setter, cur.pointee.setter) { return false }
        } else if cf & JP.writable == 0 {
            if df & JP.hasWritable != 0 && df & JP.writable != 0 { return false }
            if df & JP.hasValue != 0 && !justSameValue(d.pointee.value, cur.pointee.value) { return false }
        }
    }
    return true
}

/// CompletePropertyDescriptor (ES 6.2.6.6): every field present.
nonisolated func justProxyCompleteDesc(_ d: UnsafeMutablePointer<JustPropDesc>) {
    if justIsAccessorDesc(d) {
        d.pointee.flags |= JP.hasGet | JP.hasSet
    } else {
        d.pointee.flags |= JP.hasValue | JP.hasWritable
    }
    d.pointee.flags |= JP.hasEnumerable | JP.hasConfigurable
}

/// The target's own descriptor of `a` into `d`: 1 found, 0 absent, -1 exception.
@inline(__always) nonisolated private func justTargetDesc(_ h: JustHeapPtr, _ p: JustProxyOpen, _ a: JustAtom,
                                                          _ d: UnsafeMutablePointer<JustPropDesc>) -> Int32 {
    justGetOwn(h, p.targetObj, a, d)
}

/// PERF-OBJ: the [[Get]] / [[Set]] invariant checks look only at a NON-configurable own property of the target. A plain
/// ordinary target (class Object, nothing lazy) whose shape lacks `a` or has it configurable passes them for certain,
/// and [[GetOwnProperty]] on it runs no JS: the descriptor read can be skipped. false = do the full check.
@inline(__always) nonisolated private func justProxyTargetUnconstrained(_ h: JustHeapPtr, _ p: JustProxyOpen, _ a: JustAtom) -> Bool {
    let t = p.targetObj
    let lazy = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending
    guard t.pointee.classID == JustClass.object.rawValue, t.pointee.flags & lazy == 0,
          t.pointee.shape.pointee.flags & JustShapeFlags.hasLazy == 0 else { return false }
    let i = justShapeFind(t.pointee.shape, a)
    return i < 0 || UInt32(justShapePropFlags(t.pointee.shape, i)) & JP.configurable != 0
}

// MARK: - [[GetOwnProperty]] (10.5.5)

nonisolated func justProxyGetOwnProperty(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                         _ out: UnsafeMutablePointer<JustPropDesc>?) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.getOwnPropertyDescriptor) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justGetOwn(h, p.targetObj, a, out) }
    let key = justAtomToValue(h, a)
    let res = justProxyCallTrap(h, p, p.target, key, n: 2)
    justFree(h, key)
    if res.isException { return -1 }
    defer { justFree(h, res) }
    if !res.isObj && !res.isUndefined { return justProxyThrow(h, JustProxyText.gopdBadResult) }
    var td = JustPropDesc()
    let tr = justTargetDesc(h, p, a, &td)
    if tr < 0 { return -1 }
    defer { justFreePropDesc(h, &td) }
    if res.isUndefined {
        if tr == 0 { return 0 }
        if td.flags & JP.configurable == 0 { return justProxyThrow(h, JustProxyText.gopdUndefNonConfig) }
        let ext = justIsExtensible(h, p.targetObj)
        if ext < 0 { return -1 }
        if ext == 0 { return justProxyThrow(h, JustProxyText.gopdUndefNonExt) }
        return 0
    }
    let ext = justIsExtensible(h, p.targetObj)
    if ext < 0 { return -1 }
    var rd = JustPropDesc()
    guard justToPropDesc(h, res, &rd) else { return -1 }
    justProxyCompleteDesc(&rd)
    let ok = withUnsafePointer(to: &td) { tp in justProxyCompatible(ext == 1, &rd, tr > 0 ? tp : nil) }
    if !ok { justFreePropDesc(h, &rd); return justProxyThrow(h, JustProxyText.gopdIncompatible) }
    if rd.flags & JP.configurable == 0 {
        if tr == 0 || td.flags & JP.configurable != 0 { justFreePropDesc(h, &rd); return justProxyThrow(h, JustProxyText.gopdNonConfig) }
        if rd.flags & JP.hasWritable != 0 && rd.flags & JP.writable == 0 && td.flags & JP.writable != 0 {
            justFreePropDesc(h, &rd); return justProxyThrow(h, JustProxyText.gopdNonWritable)
        }
    }
    if let out { out.pointee = rd } else { justFreePropDesc(h, &rd) }
    return 1
}

// MARK: - [[DefineOwnProperty]] (10.5.6)

nonisolated func justProxyDefineOwnProperty(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom,
                                            _ d: UnsafePointer<JustPropDesc>, _ flags: UInt32) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.defineProperty) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justDefine(h, p.targetObj, a, d, flags: flags & ~JP.noExotic) }
    let descObj = justFromPropDesc(h, d)
    let key = justAtomToValue(h, a)
    let res = justProxyCallTrap(h, p, p.target, key, descObj, n: 3)
    justFree(h, key); justFree(h, descObj)
    guard let b = justProxyBool(h, res) else { return -1 }
    if !b {
        if flags & JP.throwFlag != 0 { return justProxyThrow(h, JustProxyText.defineFalsy(justProxyKeyName(h, a))) }
        return 0
    }
    var td = JustPropDesc()
    let tr = justTargetDesc(h, p, a, &td)
    if tr < 0 { return -1 }
    defer { justFreePropDesc(h, &td) }
    let ext = justIsExtensible(h, p.targetObj)
    if ext < 0 { return -1 }
    let settingConfigFalse = d.pointee.flags & JP.hasConfigurable != 0 && d.pointee.flags & JP.configurable == 0
    if tr == 0 {
        if ext == 0 { return justProxyThrow(h, JustProxyText.defNonExt) }
        if settingConfigFalse { return justProxyThrow(h, JustProxyText.defNonConfigMissing) }
        return 1
    }
    if !justProxyCompatible(ext == 1, d, &td) { return justProxyThrow(h, JustProxyText.defIncompatible) }
    if settingConfigFalse && td.flags & JP.configurable != 0 { return justProxyThrow(h, JustProxyText.defNonConfigTargetConfig) }
    if !justIsAccessorDesc(&td) && td.flags & JP.configurable == 0 && td.flags & JP.writable != 0 {
        if d.pointee.flags & JP.hasWritable != 0 && d.pointee.flags & JP.writable == 0 {
            return justProxyThrow(h, JustProxyText.defNonWritable)
        }
    }
    return 1
}

// MARK: - [[HasProperty]] (10.5.7)

nonisolated func justProxyHas(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.has) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justHas(h, p.targetObj, a) }
    let key = justAtomToValue(h, a)
    let res = justProxyCallTrap(h, p, p.target, key, n: 2)
    justFree(h, key)
    guard let b = justProxyBool(h, res) else { return -1 }
    if b { return 1 }
    var td = JustPropDesc()
    let tr = justTargetDesc(h, p, a, &td)
    if tr < 0 { return -1 }
    if tr > 0 {
        let nonConfig = td.flags & JP.configurable == 0
        justFreePropDesc(h, &td)
        if nonConfig { return justProxyThrow(h, JustProxyText.hasNonConfig) }
        let ext = justIsExtensible(h, p.targetObj)
        if ext < 0 { return -1 }
        if ext == 0 { return justProxyThrow(h, JustProxyText.hasNonExt) }
    }
    return 0
}

// MARK: - [[Get]] (10.5.8)

nonisolated func justProxyGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ receiver: JustValue) -> JustValue {
    guard let p = justProxyOpen(h, o, JA.get) else { return .exception }
    defer { p.close(h) }
    if !p.hasTrap { return justGetWithReceiver(h, p.targetObj, a, receiver: receiver) }
    let key = justAtomToValue(h, a)
    let res = justProxyCallTrap(h, p, p.target, key, receiver, n: 3)
    justFree(h, key)
    if res.isException { return res }
    if justProxyTargetUnconstrained(h, p, a) { return res }
    var td = JustPropDesc()
    let tr = justTargetDesc(h, p, a, &td)
    if tr < 0 { justFree(h, res); return .exception }
    defer { justFreePropDesc(h, &td) }
    if tr > 0 && td.flags & JP.configurable == 0 {
        if justIsAccessorDesc(&td) {
            if td.getter.isUndefined && !res.isUndefined { justFree(h, res); _ = justProxyThrow(h, JustProxyText.getNoGetter); return .exception }
        } else if td.flags & JP.writable == 0 && !justSameValue(res, td.value) {
            justFree(h, res); _ = justProxyThrow(h, JustProxyText.getNonWritable); return .exception
        }
    }
    return res
}

// MARK: - [[Set]] (10.5.9)

nonisolated func justProxySet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom, _ v: JustValue,
                              _ receiver: JustValue, _ flags: UInt32) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.set) else { justFree(h, v); return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justSetWithReceiver(h, p.targetObj, a, v, receiver: receiver, flags: flags) }
    defer { justFree(h, v) }
    let key = justAtomToValue(h, a)
    let res = justProxyCallTrap(h, p, p.target, key, v, receiver, n: 4)
    justFree(h, key)
    guard let b = justProxyBool(h, res) else { return -1 }
    if !b {
        if flags & JP.throwFlag != 0 { return justProxyThrow(h, JustProxyText.setFalsy(justProxyKeyName(h, a))) }
        return 0
    }
    if justProxyTargetUnconstrained(h, p, a) { return 1 }
    var td = JustPropDesc()
    let tr = justTargetDesc(h, p, a, &td)
    if tr < 0 { return -1 }
    defer { justFreePropDesc(h, &td) }
    if tr > 0 && td.flags & JP.configurable == 0 {
        if justIsAccessorDesc(&td) {
            if td.setter.isUndefined { return justProxyThrow(h, JustProxyText.setNoSetter) }
        } else if td.flags & JP.writable == 0 && !justSameValue(v, td.value) {
            return justProxyThrow(h, JustProxyText.setNonWritable)
        }
    }
    return 1
}

// MARK: - [[Delete]] (10.5.10)

nonisolated func justProxyDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.deleteProperty) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justDelete(h, p.targetObj, a) }
    let key = justAtomToValue(h, a)
    let res = justProxyCallTrap(h, p, p.target, key, n: 2)
    justFree(h, key)
    guard let b = justProxyBool(h, res) else { return -1 }
    if !b { return 0 }
    var td = JustPropDesc()
    let tr = justTargetDesc(h, p, a, &td)
    if tr < 0 { return -1 }
    if tr == 0 { return 1 }
    let nonConfig = td.flags & JP.configurable == 0
    justFreePropDesc(h, &td)
    if nonConfig { return justProxyThrow(h, JustProxyText.deleteNonConfig) }
    let ext = justIsExtensible(h, p.targetObj)
    if ext < 0 { return -1 }
    if ext == 0 { return justProxyThrow(h, JustProxyText.deleteNonExt) }
    return 1
}
