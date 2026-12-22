// ObjectStatics.swift — BLT-02: Object.* statics that do not iterate (prototype, descriptors, keys, integrity,
// define/create, is, hasOwn). The iterating statics (values/entries/assign/fromEntries/groupBy) are in
// ObjectStaticsIter.swift. Error texts: JustMsg rows captured by Scripts/just_jsc_texts.sh.

import Foundation

nonisolated let justObjectKeysNames: Int16 = 0
nonisolated let justObjectKeysSymbols: Int16 = 1
nonisolated let justObjectKeysEnumerable: Int16 = 2

nonisolated let justObjectGetPrototypeOf: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let v = justArg(argv, argc, 0)
    if v.isObj { return justGetPrototypeOf(h, v.objPtr).bits }
    let ov = justObjToObject(h, v)
    if ov.isException { return justExc }
    let p = justGetPrototypeOf(h, ov.objPtr)
    justFree(h, ov)
    return p.bits
}

nonisolated let justObjectSetPrototypeOf: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let o = justArg(argv, argc, 0), p = justArg(argv, argc, 1)
    if o.isUndefinedOrNull { return justThrow(h, .typeError, .setProtoOfNullish).bits }
    guard p.isObj || p.isNull else { return justThrow(h, .typeError, .protoValueNotObjectOrNull).bits }
    if o.isObj, justSetPrototypeOf(h, o.objPtr, p, throwOnFail: true) < 0 { return justExc }
    return justDupped(o).bits
}

nonisolated let justObjectGetOwnPropertyDescriptor: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justObjToObject(h, justArg(argv, argc, 0))
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    guard let a = justObjKey(h, justArg(argv, argc, 1)) else { return justExc }
    var d = JustPropDesc()
    let r = justGetOwn(h, ov.objPtr, a, &d)
    if r < 0 { return justExc }
    if r == 0 { return justUndef }
    let res = justFromPropDesc(h, &d)
    justFreePropDesc(h, &d)
    return res.bits
}

nonisolated let justObjectGetOwnPropertyDescriptors: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justObjToObject(h, justArg(argv, argc, 0))
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    var keys = JustValueList(ptr: nil, count: 0, cap: 0)
    guard justOwnKeys(h, ov.objPtr, [.strings, .symbols], &keys) else { return justExc }
    defer { justListFree(h, &keys) }
    let res = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    for i in 0..<keys.count {
        let a = justToPropertyKey(h, keys.ptr.unsafelyUnwrapped[i])
        var d = JustPropDesc()
        let r = justGetOwn(h, ov.objPtr, a, &d)
        if r < 0 { justFree(h, .obj(res)); return justExc }
        if r == 0 { continue }
        let dv = justFromPropDesc(h, &d)
        justFreePropDesc(h, &d)
        _ = justDefineValue(h, res, a, dv, flags: JP.cwe)          // CreateDataProperty on a fresh object
    }
    return JustValue.obj(res).bits
}

/// getOwnPropertyNames (magic 0) / getOwnPropertySymbols (1) / keys (2).
nonisolated let justObjectKeysNative: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let a0 = justArg(argv, argc, 0)
    if a0.isObj {                                                   // PERF-SPREAD
        let m = justMagic(callee)
        if m == justObjectKeysEnumerable, let r = justObjectKeysFast(h, a0.objPtr) { return r.bits }
        if m == justObjectKeysSymbols, let r = justObjectSymbolsFast(h, a0.objPtr) { return r.bits }
    }
    let ov = justObjToObject(h, justArg(argv, argc, 0))
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    let filter: JustKeyFilter
    switch justMagic(callee) {
    case justObjectKeysNames: filter = [.strings]
    case justObjectKeysSymbols: filter = [.symbols]
    default: filter = [.strings, .enumerableOnly]
    }
    var keys = JustValueList(ptr: nil, count: 0, cap: 0)
    guard justOwnKeys(h, ov.objPtr, filter, &keys) else { return justExc }
    return justObjListToArray(h, &keys).bits
}

nonisolated let justObjectDefineProperty: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let o = justArg(argv, argc, 0)
    guard o.isObj else { return justThrow(h, .typeError, .definePropertyNonObject).bits }
    guard let a = justObjKey(h, justArg(argv, argc, 1)) else { return justExc }
    var d = JustPropDesc()
    guard justToPropDesc(h, justArg(argv, argc, 2), &d) else { return justExc }
    let r = justDefine(h, o.objPtr, a, &d, flags: JP.throwFlag)
    justFreePropDesc(h, &d)
    return r < 0 ? justExc : justDupped(o).bits
}

/// ObjectDefineProperties (ES 20.1.2.3.1): every descriptor is read before any is applied. false = exception.
nonisolated func justObjectDefineProperties(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ props: JustValue) -> Bool {
    let pv = justObjToObject(h, props)
    if pv.isException { return false }
    defer { justFree(h, pv) }
    let po = pv.objPtr
    var keys = JustValueList(ptr: nil, count: 0, cap: 0)
    guard justOwnKeys(h, po, [.strings, .symbols], &keys) else { return false }
    defer { justListFree(h, &keys) }
    let n = keys.count
    if n == 0 { return true }
    let atoms = UnsafeMutablePointer<JustAtom>.allocate(capacity: n)
    let descs = UnsafeMutablePointer<JustPropDesc>.allocate(capacity: n)
    var m = 0
    defer {
        for i in 0..<m { justFreePropDesc(h, descs + i) }
        descs.deinitialize(count: m); descs.deallocate(); atoms.deallocate()
    }
    for i in 0..<n {
        let a = justToPropertyKey(h, keys.ptr.unsafelyUnwrapped[i])
        var cur = JustPropDesc()
        let r = justGetOwn(h, po, a, &cur)
        if r < 0 { return false }
        if r == 0 { continue }
        let en = cur.flags & JP.enumerable != 0
        justFreePropDesc(h, &cur)
        if !en { continue }
        let dv = justGet(h, po, a)
        if dv.isException { return false }
        var d = JustPropDesc()
        let ok = justToPropDesc(h, dv, &d)
        justFree(h, dv)
        if !ok { return false }
        atoms[m] = a; (descs + m).initialize(to: d); m += 1
    }
    for i in 0..<m where justDefine(h, o, atoms[i], descs + i, flags: JP.throwFlag) < 0 { return false }
    return true
}

nonisolated let justObjectDefinePropertiesNative: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let o = justArg(argv, argc, 0)
    guard o.isObj else { return justThrow(h, .typeError, .definePropertyNonObject).bits }
    return justObjectDefineProperties(h, o.objPtr, justArg(argv, argc, 1)) ? justDupped(o).bits : justExc
}

nonisolated let justObjectCreate: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let p = justArg(argv, argc, 0)
    guard p.isObj || p.isNull else { return justThrow(h, .typeError, .protoNotObjectOrNull).bits }
    let o = justNewObject(h, proto: p.isObj ? p.objPtr : nil)
    let props = justArg(argv, argc, 1)
    if !props.isUndefined && !justObjectDefineProperties(h, o, props) { justFree(h, .obj(o)); return justExc }
    return JustValue.obj(o).bits
}

/// seal (magic 0) / freeze (magic 1).
nonisolated let justObjectSetIntegrityNative: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let o = justArg(argv, argc, 0)
    guard o.isObj else { return justDupped(o).bits }
    let frozen = justMagic(callee) != 0
    let r = justSetIntegrity(h, o.objPtr, frozen ? .frozen : .sealed)
    if r < 0 { return justExc }
    if r == 0 {
        return justThrow(h, .typeError, frozen ? JustMsg.freezePreventExtensionsFailed : .sealPreventExtensionsFailed).bits
    }
    return justDupped(o).bits
}

nonisolated let justObjectPreventExtensions: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let o = justArg(argv, argc, 0)
    guard o.isObj else { return justDupped(o).bits }
    let r = justPreventExtensions(h, o.objPtr)
    if r < 0 { return justExc }
    if r == 0 { return justThrow(h, .typeError, .preventExtensionsFailed).bits }
    return justDupped(o).bits
}

/// isSealed (magic 0) / isFrozen (magic 1).
nonisolated let justObjectTestIntegrityNative: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let o = justArg(argv, argc, 0)
    guard o.isObj else { return JustValue.trueValue.bits }
    let r = justTestIntegrity(h, o.objPtr, justMagic(callee) != 0 ? .frozen : .sealed)
    return r < 0 ? justExc : JustValue.bool(r > 0).bits
}

nonisolated let justObjectIsExtensible: JustNativeFn = { hp, _, argv, argc, _ in
    let o = justArg(argv, argc, 0)
    guard o.isObj else { return JustValue.falseValue.bits }
    let r = justIsExtensible(justHeap(hp), o.objPtr)
    return r < 0 ? justExc : JustValue.bool(r > 0).bits
}

nonisolated let justObjectIs: JustNativeFn = { _, _, argv, argc, _ in
    JustValue.bool(justSameValue(justArg(argv, argc, 0), justArg(argv, argc, 1))).bits
}

nonisolated let justObjectHasOwn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let ov = justObjToObject(h, justArg(argv, argc, 0))
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    guard let a = justObjKey(h, justArg(argv, argc, 1)) else { return justExc }
    let r = justHasOwn(h, ov.objPtr, a)
    return r < 0 ? justExc : JustValue.bool(r > 0).bits
}
