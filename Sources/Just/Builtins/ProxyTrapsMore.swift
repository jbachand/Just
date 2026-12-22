// ProxyTrapsMore.swift — BLT-08: the rest of the proxy exotic object (ES 10.5.1 - 10.5.4, 10.5.11 - 10.5.13):
// [[GetPrototypeOf]], [[SetPrototypeOf]], [[IsExtensible]], [[PreventExtensions]], [[OwnPropertyKeys]], [[Call]],
// [[Construct]], plus the JustExoticOps table and the class row (`justInitProxyClass`, called by justInitBuiltinClasses).

import Foundation

// MARK: - [[GetPrototypeOf]] (10.5.1)

nonisolated func justProxyGetPrototypeOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let p = justProxyOpen(h, o, JA.getPrototypeOf) else { return .exception }
    defer { p.close(h) }
    if !p.hasTrap { return justGetPrototypeOf(h, p.targetObj) }
    let hp = justProxyCallTrap(h, p, p.target, n: 1)
    if hp.isException { return hp }
    if !hp.isObj && !hp.isNull { justFree(h, hp); _ = justProxyThrow(h, JustProxyText.gpoBadResult); return .exception }
    let ext = justIsExtensible(h, p.targetObj)
    if ext < 0 { justFree(h, hp); return .exception }
    if ext == 1 { return hp }
    let tp = justGetPrototypeOf(h, p.targetObj)
    if tp.isException { justFree(h, hp); return .exception }
    let same = tp.bits == hp.bits
    justFree(h, tp)
    if !same { justFree(h, hp); _ = justProxyThrow(h, JustProxyText.gpoNonExt); return .exception }
    return hp
}

// MARK: - [[SetPrototypeOf]] (10.5.2)

/// `proto` borrowed (object or null). 0 = the trap said false (justSetPrototypeOf throws JSC's proxy text under
/// throwOnFail).
nonisolated func justProxySetPrototypeOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ proto: JustValue) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.setPrototypeOf) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justSetPrototypeOf(h, p.targetObj, proto, throwOnFail: false) }
    guard let b = justProxyBool(h, justProxyCallTrap(h, p, p.target, proto, n: 2)) else { return -1 }
    if !b { return 0 }
    let ext = justIsExtensible(h, p.targetObj)
    if ext < 0 { return -1 }
    if ext == 1 { return 1 }
    let tp = justGetPrototypeOf(h, p.targetObj)
    if tp.isException { return -1 }
    let same = tp.bits == proto.bits
    justFree(h, tp)
    if !same { return justProxyThrow(h, JustProxyText.spoNonExt) }
    return 1
}

// MARK: - [[IsExtensible]] / [[PreventExtensions]] (10.5.3, 10.5.4)

nonisolated func justProxyIsExtensible(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.isExtensible) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justIsExtensible(h, p.targetObj) }
    guard let b = justProxyBool(h, justProxyCallTrap(h, p, p.target, n: 1)) else { return -1 }
    let t = justIsExtensible(h, p.targetObj)
    if t < 0 { return -1 }
    if b != (t == 1) { return justProxyThrow(h, b ? JustProxyText.isExtTrue : JustProxyText.isExtFalse) }
    return b ? 1 : 0
}

nonisolated func justProxyPreventExtensions(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.preventExtensions) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justPreventExtensions(h, p.targetObj) }
    guard let b = justProxyBool(h, justProxyCallTrap(h, p, p.target, n: 1)) else { return -1 }
    if b {
        let t = justIsExtensible(h, p.targetObj)
        if t < 0 { return -1 }
        if t == 1 { return justProxyThrow(h, JustProxyText.prevExtTrue) }
    }
    return b ? 1 : 0
}

// MARK: - [[OwnPropertyKeys]] (10.5.11)

/// Index of `a` in `keys[0..<n]`, -1 absent (linear: lists are short; the duplicate check switches to a set above 32).
@inline(__always) nonisolated private func justKeyIndex(_ keys: UnsafeMutablePointer<JustAtom>, _ n: Int, _ a: JustAtom) -> Int {
    var i = 0
    while i < n { if keys[i] == a { return i }; i &+= 1 }
    return -1
}

/// Appends the trap's (validated) key list to `out`: 1, or -1 with an exception.
nonisolated func justProxyOwnKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ out: UnsafeMutablePointer<JustValueList>) -> Int32 {
    guard let p = justProxyOpen(h, o, JA.ownKeys) else { return -1 }
    defer { p.close(h) }
    if !p.hasTrap { return justOwnKeys(h, p.targetObj, [.strings, .symbols], &out.pointee) ? 1 : -1 }
    let arr = justProxyCallTrap(h, p, p.target, n: 1)
    if arr.isException { return -1 }
    defer { justFree(h, arr) }
    if !arr.isObj { return justProxyThrow(h, JustProxyText.ownKeysNotObject) }
    // CreateListFromArrayLike(trapResultArray, « String, Symbol »)
    var list = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &list) }
    let lv = justGet(h, arr.objPtr, JA.length)
    if lv.isException { return -1 }
    guard let len = justToLength(h, lv) else { justFree(h, lv); return -1 }
    justFree(h, lv)
    var i: Int64 = 0
    while i < len {
        let e = i < 0x7FFF_FFFF ? justGetIndex(h, arr.objPtr, UInt32(i)) : justGet(h, arr.objPtr, justToPropertyKey(h, justNumber(Double(i))))
        if e.isException { return -1 }
        if !e.isString && !e.isSymbol { justFree(h, e); return justProxyThrow(h, JustProxyText.ownKeysBadElement) }
        justListAppend(h, &list, e)
        i &+= 1
    }
    let n = list.count
    let keys = UnsafeMutablePointer<JustAtom>.allocate(capacity: max(n, 1))
    defer { keys.deallocate() }
    for k in 0..<n { keys[k] = justToPropertyKey(h, list.ptr.unsafelyUnwrapped[k]) }
    if n <= 32 {
        for k in 1..<max(n, 1) where justKeyIndex(keys, k, keys[k]) >= 0 { return justProxyThrow(h, JustProxyText.ownKeysDuplicate) }
    } else {
        var seen = Set<JustAtom>(minimumCapacity: n)
        for k in 0..<n where !seen.insert(keys[k]).inserted { return justProxyThrow(h, JustProxyText.ownKeysDuplicate) }
    }
    let ext = justIsExtensible(h, p.targetObj)
    if ext < 0 { return -1 }
    var tkeys = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &tkeys) }
    guard justOwnKeys(h, p.targetObj, [.strings, .symbols], &tkeys) else { return -1 }
    // Partition the target keys (nonconfigurable first in the checks, as the spec orders them).
    let tn = tkeys.count
    let tatoms = UnsafeMutablePointer<JustAtom>.allocate(capacity: max(tn, 1))
    let nonConf = UnsafeMutablePointer<Bool>.allocate(capacity: max(tn, 1))
    defer { tatoms.deallocate(); nonConf.deallocate() }
    var anyNonConf = false
    for k in 0..<tn {
        let a = justToPropertyKey(h, tkeys.ptr.unsafelyUnwrapped[k])
        tatoms[k] = a
        var d = JustPropDesc()
        let r = justGetOwn(h, p.targetObj, a, &d)
        if r < 0 { return -1 }
        nonConf[k] = r > 0 && d.flags & JP.configurable == 0
        if nonConf[k] { anyNonConf = true }
        justFreePropDesc(h, &d)
    }
    if ext == 1 && !anyNonConf { return justProxyMoveKeys(h, &list, out) }
    let unchecked = UnsafeMutablePointer<Bool>.allocate(capacity: max(n, 1))      // true = still unchecked
    defer { unchecked.deallocate() }
    unchecked.initialize(repeating: true, count: max(n, 1))
    for pass in 0..<2 {
        if pass == 1 && ext == 1 { break }
        for k in 0..<tn where nonConf[k] == (pass == 0) {
            let at = justKeyIndex(keys, n, tatoms[k])
            if at < 0 || !unchecked[at] {
                let name = justProxyKeyName(h, tatoms[k])
                return justProxyThrow(h, pass == 0 ? JustProxyText.ownKeysMissingNonConfig(name) : JustProxyText.ownKeysMissingConfig(name))
            }
            unchecked[at] = false
        }
    }
    if ext == 1 { return justProxyMoveKeys(h, &list, out) }
    for k in 0..<n where unchecked[k] { return justProxyThrow(h, JustProxyText.ownKeysExtra) }
    return justProxyMoveKeys(h, &list, out)
}

nonisolated private func justProxyMoveKeys(_ h: JustHeapPtr, _ list: inout JustValueList, _ out: UnsafeMutablePointer<JustValueList>) -> Int32 {
    for k in 0..<list.count {
        justListAppend(h, &out.pointee, list.ptr.unsafelyUnwrapped[k])
        list.ptr.unsafelyUnwrapped[k] = .undefined
    }
    return 1
}

// MARK: - [[Call]] / [[Construct]] (10.5.12, 10.5.13)

/// The class `call` row: `callee` is the proxy. Not callable (an object target) → JSC's "x is not a function".
nonisolated let justProxyCall: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let o = justCallee(callee)
    if o.pointee.b & JustProxyFlags.isFunc == 0 { return justThrowNotCallable(h, .obj(o)).bits }
    guard let p = justProxyOpen(h, o, JA.apply) else { return JustValue.exception.bits }
    defer { p.close(h) }
    let n = justArgc(argc)
    let args = UnsafePointer(argv.assumingMemoryBound(to: JustValue.self))
    if !p.hasTrap { return justCall(h, p.target, JustValue(bits: this), n > 0 ? args : nil, n).bits }
    let arr = justNewArrayFrom(h, args, n, consume: false)
    let r = justProxyCallTrap(h, p, p.target, JustValue(bits: this), arr, n: 3)
    justFree(h, arr)
    return r.bits
}

/// The class `construct` row: `this` = new.target.
nonisolated let justProxyConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let o = justCallee(callee)
    if o.pointee.b & JustProxyFlags.isConstructor == 0 { return justThrowNotConstructor(h, .obj(o)).bits }
    guard let p = justProxyOpen(h, o, JA.construct) else { return JustValue.exception.bits }
    defer { p.close(h) }
    let n = justArgc(argc)
    let args = UnsafePointer(argv.assumingMemoryBound(to: JustValue.self))
    let nt = JustValue(bits: this)
    if !p.hasTrap { return justConstruct(h, p.target, newTarget: nt, n > 0 ? args : nil, n).bits }
    let arr = justNewArrayFrom(h, args, n, consume: false)
    let r = justProxyCallTrap(h, p, p.target, arr, nt, n: 3)
    justFree(h, arr)
    if r.isException { return r.bits }
    if !r.isObj { justFree(h, r); return justThrow(h, .typeError, JustProxyText.constructNotObject).bits }
    return r.bits
}

// MARK: - The exotic ops table and the class row

nonisolated(unsafe) let justProxyExoticOps: UnsafePointer<JustExoticOps> = {
    let t = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1)
    t.initialize(to: JustExoticOps(
        getOwnProperty: { hp, op, a, out in
            justProxyGetOwnProperty(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), a, out?.assumingMemoryBound(to: JustPropDesc.self))
        },
        defineOwnProperty: { hp, op, a, dp, flags in
            justProxyDefineOwnProperty(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), a, dp.assumingMemoryBound(to: JustPropDesc.self), flags)
        },
        has: { hp, op, a in justProxyHas(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), a) },
        get: { hp, op, a, recv in justProxyGet(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), a, JustValue(bits: recv)).bits },
        set: { hp, op, a, v, recv, flags in
            justProxySet(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), a, JustValue(bits: v), JustValue(bits: recv), flags)
        },
        delete: { hp, op, a in justProxyDelete(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), a) },
        ownKeys: { hp, op, lp in
            justProxyOwnKeys(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), lp.assumingMemoryBound(to: JustValueList.self))
        },
        getPrototypeOf: { hp, op in justProxyGetPrototypeOf(justHeap(hp), op.assumingMemoryBound(to: JustObject.self)).bits },
        setPrototypeOf: { hp, op, v in justProxySetPrototypeOf(justHeap(hp), op.assumingMemoryBound(to: JustObject.self), JustValue(bits: v)) },
        isExtensible: { hp, op in justProxyIsExtensible(justHeap(hp), op.assumingMemoryBound(to: JustObject.self)) },
        preventExtensions: { hp, op in justProxyPreventExtensions(justHeap(hp), op.assumingMemoryBound(to: JustObject.self)) }))
    return UnsafePointer(t)
}()

/// Class-table hook (Class.swift justInitBuiltinClasses): `.proxy` = exotic ops + [[Call]] / [[Construct]] rows.
/// Callability stays per instance (JustProxyFlags), so the class carries neither `.callable` nor `.constructor`.
nonisolated func justInitProxyClass(_ t: UnsafeMutablePointer<JustClassInfo>) {
    let p = t + Int(JustClass.proxy.rawValue)
    p.pointee.flags.formUnion([.exotic, .hasPayload])
    p.pointee.exotic = justProxyExoticOps
    p.pointee.call = justProxyCall
    p.pointee.construct = justProxyConstruct
}
