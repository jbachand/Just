// CollectionsMap.swift — BLT-16: Map.prototype / Set.prototype methods and the Map/Set iterators over `JustMapTable`.
// Natives are non-capturing, read arguments with justArg/justArgc, and use raw-pointer table calls on the hot ones
// (get/set/has/add/delete). Args borrowed, results owned; keys/values handed to the table are dup'd first.

import Foundation

// MARK: - get / set / has / delete / add

nonisolated let justMapGetFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .map) else { return JustValue.exception.bits }
    let t = justMapTable(o)
    let i = justMapFind(h, t, justArg(argv, argc, 0))
    if i < 0 { return JustValue.undefined.bits }
    let v = t.pointee.entries.unsafelyUnwrapped[Int(i)].value
    justDup(v)
    return v.bits
}
nonisolated let justMapSetFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .map) else { return JustValue.exception.bits }
    let v = justArg(argv, argc, 1)
    justDup(v)
    justMapPut(h, justMapTable(o), key: justArg(argv, argc, 0), value: v)
    justDup(.obj(o))
    return this
}
nonisolated let justMapHasFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .map) else { return JustValue.exception.bits }
    return JustValue.bool(justMapFind(h, justMapTable(o), justArg(argv, argc, 0)) >= 0).bits
}
nonisolated let justMapDeleteFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .map) else { return JustValue.exception.bits }
    return JustValue.bool(justMapDelete(h, justMapTable(o), justArg(argv, argc, 0))).bits
}
nonisolated let justSetAdd: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .set) else { return JustValue.exception.bits }
    justMapPut(h, justMapTable(o), key: justArg(argv, argc, 0), value: .undefined)
    justDup(.obj(o))
    return this
}
nonisolated let justSetHasFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .set) else { return JustValue.exception.bits }
    return JustValue.bool(justMapFind(h, justMapTable(o), justArg(argv, argc, 0)) >= 0).bits
}
nonisolated let justSetDeleteFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, .set) else { return JustValue.exception.bits }
    return JustValue.bool(justMapDelete(h, justMapTable(o), justArg(argv, argc, 0))).bits
}

// MARK: - clear / size / forEach (magic 0 = Map, 1 = Set)

nonisolated let justColClear: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, justMagic(callee) == 0 ? .map : .set) else { return JustValue.exception.bits }
    justMapClear(h, justMapTable(o))
    return JustValue.undefined.bits
}
nonisolated let justColSize: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let o = justColThis(h, this, justMagic(callee) == 0 ? .map : .set) else { return JustValue.exception.bits }
    return JustValue.int(justMapTable(o).pointee.live).bits
}
nonisolated let justColForEach: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let isSet = justMagic(callee) != 0
    let tv = JustValue(bits: this)
    // JSC (a JS builtin there): any receiver that is not a Map / Set, primitives included, gets the class text.
    guard tv.isObj, tv.objPtr.pointee.classID == (isSet ? JustClass.set : JustClass.map).rawValue else {
        return justThrowNonClass(h, isSet ? "Set" : "Map").bits
    }
    let o = tv.objPtr
    let cb = justArg(argv, argc, 0)
    guard justIsCallable(h, cb) else {
        return justThrow(h, .typeError, isSet ? "Set.prototype.forEach callback must be a function"
                                              : "Map.prototype.forEach callback must be a function").bits
    }
    let thisArg = justArg(argv, argc, 1)
    let t = justMapTable(o)
    let me = JustValue.obj(o)
    t.pointee.iterating &+= 1                            // indices stay put while user code may mutate the table
    var idx: Int32 = 0
    var failed = false
    let callback = JustArrayCallback(h, cb, this: thisArg, count: 3)   // PERF-MAPSET: the Array methods' guarded frame reuse
    while let e = justMapNext(t, &idx) {
        let k = e.pointee.key, v = e.pointee.value
        justDup(k); justDup(v)
        let r = callback.visit(h, thisArg, isSet ? k : v, k, me)
        justFree(h, k); justFree(h, v)
        if r.isException { failed = true; break }
        justFree(h, r)
    }
    t.pointee.iterating &-= 1
    return failed ? JustValue.exception.bits : JustValue.undefined.bits
}

// MARK: - iterators (magic: bit 2 = Set, low bits = JustIterKind)

nonisolated let justColIterate: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    let isSet = m & 4 != 0
    guard let o = justColThis(h, this, isSet ? .set : .map) else { return JustValue.exception.bits }
    return justNewMapIterator(h, proto: justIntrinsicObject(h, isSet ? .setIteratorProto : .mapIteratorProto),
                              class: isSet ? .setIterator : .mapIterator, map: o, kind: UInt64(m & 3)).bits
}

/// %MapIteratorPrototype%.next / %SetIteratorPrototype%.next (magic 0 / 1).
nonisolated let justColIterNext: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let isSet = justMagic(callee) != 0
    let tv = JustValue(bits: this)
    guard tv.isObj, tv.objPtr.pointee.classID == (isSet ? JustClass.setIterator : JustClass.mapIterator).rawValue else {
        return justThrow(h, .typeError, isSet ? "%SetIteratorPrototype%.next requires that |this| be a Set Iterator instance"
                                              : "%MapIteratorPrototype%.next requires that |this| be an Map Iterator instance").bits
    }
    let it = tv.objPtr
    guard let e = justMapIteratorNext(h, it) else { return justIterResult(h, .undefined, done: true).bits }
    return justIterResult(h, justColIterValue(h, it, e, isSet: isSet), done: false).bits
}

/// The value (owned) a Map / Set iterator yields for entry `e`: the key, the value, or a fresh [key, value] array
/// (a Set's entries are [key, key]). Shared by `next` and the for-of step (VM/Iteration.swift, PERF-MAPSET).
@inline(__always) nonisolated func justColIterValue(_ h: JustHeapPtr, _ it: UnsafeMutablePointer<JustObject>,
                                                    _ e: UnsafeMutablePointer<JustMapEntry>, isSet: Bool) -> JustValue {
    let kind = justMapIterKind(it)
    let k = e.pointee.key
    if kind == JustIterKind.entries {
        var pair = (k, isSet ? k : e.pointee.value)
        return withUnsafeBytes(of: &pair) {
            justNewArrayFrom(h, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), 2, consume: false)
        }
    }
    let v = (kind == JustIterKind.keys || isSet) ? k : e.pointee.value
    justDup(v)
    return v
}
