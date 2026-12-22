// WeakCollections.swift — BLT-09: WeakMap / WeakSet (ES 24.3, 24.4) over CORE-05's weak `JustMapTable` (keys
// borrowed, flag `JustMapFlags.weak`). Every live entry's key is registered in CORE-12's weak table (kind
// weakMapEntry / weakSetEntry, holder = the collection object): the key's death deletes the entry (its value
// released); the collection's own finalize deregisters what is left; the cycle collector treats values as ephemerons.
// An entry is registered exactly once, when it is created (`justWeakColPut`), and deregistered when `delete` removes it.
// Texts are JSC's (`rt.weak.*` probes); jsc checks the key before getOrInsertComputed's callback.

import Foundation

@inline(__always) nonisolated private func justWeakMapThis(_ h: JustHeapPtr, _ this: UInt64) -> UnsafeMutablePointer<JustObject>? {
    justWeakThis(h, this, .weakMap, .weakMapThisNotObject, .weakMapThisWrongClass)
}
@inline(__always) nonisolated private func justWeakSetThis(_ h: JustHeapPtr, _ this: UInt64) -> UnsafeMutablePointer<JustObject>? {
    justWeakThis(h, this, .weakSet, .weakSetThisNotObject, .weakSetThisWrongClass)
}

/// Sets `key` (borrowed; CanBeHeldWeakly) to `value` (consumed) in weak collection `o`; registers a new entry.
nonisolated func justWeakColPut(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, key: JustValue, value: JustValue) {
    let t = justMapTable(o)
    let before = t.pointee.live
    justMapSet(h, t, key: key, value: value)
    if t.pointee.live != before {
        let kind: JustWeakKind = o.pointee.classID == JustClass.weakSet.rawValue ? .weakSetEntry : .weakMapEntry
        justWeakAddValue(h, target: key, holder: UnsafeMutableRawPointer(o), kind: kind)
    }
}

/// Deletes `key` (borrowed) from weak collection `o`; true when it was there.
nonisolated func justWeakColDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> Bool {
    guard justCanBeHeldWeakly(key), justMapDelete(h, justMapTable(o), key) else { return false }
    justWeakRemoveValue(h, target: key, holder: UnsafeMutableRawPointer(o))
    return true
}

// MARK: - Constructors

@inline(__always) nonisolated private func justWeakColConstruct(_ hp: UnsafeMutableRawPointer, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                                               _ argc: Int32, _ callee: UnsafeMutableRawPointer, isSet: Bool) -> UInt64 {
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, isSet ? "WeakSet" : "WeakMap").bits }
    let proto = justWeakCtorProto(h, JustValue(bits: this), callee, isSet ? .weakSetProto : .weakMapProto)
    if proto.isException { return proto.bits }
    let res = justNewMapObject(h, proto: proto.isObj ? proto.objPtr : nil, class: isSet ? .weakSet : .weakMap)
    justFree(h, proto)
    let iterable = justArg(argv, argc, 0)
    if iterable.isUndefinedOrNull { return res.bits }
    let adder = justGet(h, res.objPtr, isSet ? JA.add : JA.set)
    if adder.isException { justFree(h, res); return JustValue.exception.bits }
    guard justIsCallable(h, adder) else {
        justFree(h, adder); justFree(h, res)
        return justThrow(h, .typeError, isSet ? .weakSetAddNotCallable : .weakMapSetNotCallable).bits
    }
    let ok = justWeakColFill(h, res.objPtr, iterable, adder: adder, isSet: isSet)
    justFree(h, adder)
    if !ok { justFree(h, res); return JustValue.exception.bits }
    return res.bits
}

/// AddEntriesFromIterable / the WeakSet constructor loop; the built-in adder is a direct insert. false = exception.
nonisolated private func justWeakColFill(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ iterable: JustValue,
                                         adder: JustValue, isSet: Bool) -> Bool {
    let fast = justIsNativeFn(adder, isSet ? justWeakSetAdd : justWeakMapSet)
    return justColWithRecord(h) { p in
        guard justColGetIterator(h, iterable, p) else { return false }
        var v = JustValue.undefined
        while true {
            let r = justForOfStep(h, p, &v)
            if r < 0 { justColDropRecord(h, p); return false }
            if r == 0 { return true }
            if isSet {
                if fast {
                    if !justCanBeHeldWeakly(v) {
                        justFree(h, v); _ = justThrow(h, .typeError, .weakSetValueInvalid)
                        justIteratorCloseOnThrow(h, p); return false
                    }
                    justWeakColPut(h, o, key: v, value: .undefined); justFree(h, v)
                    continue
                }
                let res = justCall1(h, adder, .obj(o), v)
                justFree(h, v)
                if res.isException { justIteratorCloseOnThrow(h, p); return false }
                justFree(h, res)
                continue
            }
            guard v.isObj else {
                justFree(h, v); _ = justThrow(h, .typeError, .weakMapEntryNotObject)
                justIteratorCloseOnThrow(h, p); return false
            }
            let k = justGetIndex(h, v.objPtr, 0)
            let val = k.isException ? k : justGetIndex(h, v.objPtr, 1)
            justFree(h, v)
            if k.isException || val.isException {
                if !k.isException { justFree(h, k) }
                justIteratorCloseOnThrow(h, p); return false
            }
            if fast {
                if !justCanBeHeldWeakly(k) {
                    justFree(h, k); justFree(h, val); _ = justThrow(h, .typeError, .weakKeyInvalid)
                    justIteratorCloseOnThrow(h, p); return false
                }
                justWeakColPut(h, o, key: k, value: val); justFree(h, k)
                continue
            }
            let res = justCall2(h, adder, .obj(o), k, val)
            justFree(h, k); justFree(h, val)
            if res.isException { justIteratorCloseOnThrow(h, p); return false }
            justFree(h, res)
        }
    }
}

nonisolated let justWeakMapConstruct: JustNativeFn = { hp, this, argv, argc, callee in justWeakColConstruct(hp, this, argv, argc, callee, isSet: false) }
nonisolated let justWeakSetConstruct: JustNativeFn = { hp, this, argv, argc, callee in justWeakColConstruct(hp, this, argv, argc, callee, isSet: true) }

// MARK: - WeakMap.prototype

nonisolated let justWeakMapDelete: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakMapThis(h, this) else { return JustValue.exception.bits }
    return JustValue.bool(justWeakColDelete(h, o, justArg(argv, argc, 0))).bits
}
nonisolated let justWeakMapGet: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakMapThis(h, this) else { return JustValue.exception.bits }
    let key = justArg(argv, argc, 0)
    guard justCanBeHeldWeakly(key) else { return JustValue.undefined.bits }
    let t = justMapTable(o)
    let i = justMapFind(h, t, key)
    if i < 0 { return JustValue.undefined.bits }
    let v = t.pointee.entries.unsafelyUnwrapped[Int(i)].value
    justDup(v)
    return v.bits
}
nonisolated let justWeakMapHas: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakMapThis(h, this) else { return JustValue.exception.bits }
    let key = justArg(argv, argc, 0)
    return JustValue.bool(justCanBeHeldWeakly(key) && justMapFind(h, justMapTable(o), key) >= 0).bits
}
nonisolated let justWeakMapSet: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakMapThis(h, this) else { return JustValue.exception.bits }
    let key = justArg(argv, argc, 0)
    guard justCanBeHeldWeakly(key) else { return justThrow(h, .typeError, .weakKeyInvalid).bits }
    justWeakColPut(h, o, key: key, value: justDupped(justArg(argv, argc, 1)))
    return justDupped(.obj(o)).bits
}
nonisolated let justWeakMapGetOrInsert: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakMapThis(h, this) else { return JustValue.exception.bits }
    let key = justArg(argv, argc, 0)
    guard justCanBeHeldWeakly(key) else { return justThrow(h, .typeError, .weakKeyInvalid).bits }
    let t = justMapTable(o)
    let i = justMapFind(h, t, key)
    if i >= 0 { let v = t.pointee.entries.unsafelyUnwrapped[Int(i)].value; justDup(v); return v.bits }
    let v = justArg(argv, argc, 1)
    justWeakColPut(h, o, key: key, value: justDupped(v))
    return justDupped(v).bits
}
nonisolated let justWeakMapGetOrInsertComputed: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakMapThis(h, this) else { return JustValue.exception.bits }
    let key = justArg(argv, argc, 0)
    guard justCanBeHeldWeakly(key) else { return justThrow(h, .typeError, .weakKeyInvalid).bits }
    let cb = justArg(argv, argc, 1)
    guard justIsCallable(h, cb) else { return justThrow(h, .typeError, .weakMapComputedNotCallable).bits }
    let t = justMapTable(o)
    let i = justMapFind(h, t, key)
    if i >= 0 { let v = t.pointee.entries.unsafelyUnwrapped[Int(i)].value; justDup(v); return v.bits }
    let v = justCall1(h, cb, .undefined, key)
    if v.isException { return v.bits }
    justWeakColPut(h, o, key: key, value: justDupped(v))         // the callback may have added the key: put replaces
    return v.bits
}

// MARK: - WeakSet.prototype

nonisolated let justWeakSetDelete: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakSetThis(h, this) else { return JustValue.exception.bits }
    return JustValue.bool(justWeakColDelete(h, o, justArg(argv, argc, 0))).bits
}
nonisolated let justWeakSetHas: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakSetThis(h, this) else { return JustValue.exception.bits }
    let key = justArg(argv, argc, 0)
    return JustValue.bool(justCanBeHeldWeakly(key) && justMapFind(h, justMapTable(o), key) >= 0).bits
}
nonisolated let justWeakSetAdd: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakSetThis(h, this) else { return JustValue.exception.bits }
    let key = justArg(argv, argc, 0)
    guard justCanBeHeldWeakly(key) else { return justThrow(h, .typeError, .weakSetValueInvalid).bits }
    justWeakColPut(h, o, key: key, value: .undefined)
    return justDupped(.obj(o)).bits
}

// MARK: - Families (jsc key order)

nonisolated let justWeakMapFamily = JustFamily(
    protoSlot: .weakMapProto, ctorSlot: .weakMapCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .weakMap,
    ctor: (name: "WeakMap", len: 0, fn: justWeakMapConstruct, flags: [.constructor]), globalName: .name("WeakMap"),
    statics: [],
    protoMembers: [
        .method(.name("delete"), len: 1, justWeakMapDelete),
        .method(.name("get"), len: 1, justWeakMapGet),
        .method(.name("has"), len: 1, justWeakMapHas),
        .method(.name("set"), len: 2, justWeakMapSet),
        .method(.name("getOrInsert"), len: 2, justWeakMapGetOrInsert),
        .method(.name("getOrInsertComputed"), len: 2, justWeakMapGetOrInsertComputed),
        .link(.name("constructor"), .weakMapCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("WeakMap"), attrs: [.c]),
    ], species: false)

nonisolated let justWeakSetFamily = JustFamily(
    protoSlot: .weakSetProto, ctorSlot: .weakSetCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .weakSet,
    ctor: (name: "WeakSet", len: 0, fn: justWeakSetConstruct, flags: [.constructor]), globalName: .name("WeakSet"),
    statics: [],
    protoMembers: [
        .method(.name("delete"), len: 1, justWeakSetDelete),
        .method(.name("has"), len: 1, justWeakSetHas),
        .method(.name("add"), len: 1, justWeakSetAdd),
        .link(.name("constructor"), .weakSetCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("WeakSet"), attrs: [.c]),
    ], species: false)
