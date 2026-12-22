// Collections.swift — BLT-16: Map / Set / %MapIteratorPrototype% / %SetIteratorPrototype% (D50 table families).
// Storage is CORE-05's `JustMapTable` (insertion-ordered SameValueZero hash; tombstones; `iterating` pins indices).
// This file: the family rows, the shared helpers (brand checks, original-native tests, iterator-record setup) and the
// constructors. Methods: CollectionsMap.swift (Map + Set methods, iterators), CollectionsSetOps.swift (union & co),
// CollectionsGroup.swift (Map.groupBy, getOrInsert*). Texts are JSC's (Scripts/just_jsc_probes.js `rt.coll.*`).

import Foundation

// MARK: - Helpers

@inline(never) nonisolated func justColThrowBrand(_ h: JustHeapPtr, _ this: JustValue, _ cls: JustClass) {
    if !this.isCell { _ = justThrowNotAnObject(h, this) }   // JSC: a string / symbol / bigint receiver gets the class text
    else if cls == .map { _ = justThrowNonClass(h, "Map") }
    else { _ = justThrowNonClass(h, "Set") }
}

/// `this` as a Map / Set object (borrowed), or nil with the TypeError set (a non-cell primitive: "x is not an object").
@inline(__always) nonisolated func justColThis(_ h: JustHeapPtr, _ this: UInt64, _ cls: JustClass) -> UnsafeMutablePointer<JustObject>? {
    let v = JustValue(bits: this)
    if _fastPath(v.isObj && v.objPtr.pointee.classID == cls.rawValue) { return v.objPtr }
    justColThrowBrand(h, v, cls)
    return nil
}

@inline(never) nonisolated func justColThrowGeneric(_ h: JustHeapPtr) -> JustValue { justThrow(h, .typeError, .genericTypeError) }

/// `v` is a native function object whose body is `fn` (a built-in not replaced by user code).
@inline(__always) nonisolated func justIsNativeFn(_ v: JustValue, _ fn: JustNativeFn) -> Bool {
    guard v.isObj, v.objPtr.pointee.classID == JustClass.nativeFunction.rawValue else { return false }
    return v.objPtr.pointee.a == UInt64(UInt(bitPattern: unsafeBitCast(fn, to: UnsafeRawPointer.self)))
}

/// New Map/Set whose [[Prototype]] is newTarget.prototype (OrdinaryCreateFromConstructor). nil + exception on a throwing getter.
nonisolated func justColCreate(_ h: JustHeapPtr, newTarget nt: JustValue, callee: UnsafeMutableRawPointer, _ cls: JustClass) -> JustValue? {
    let fallback: JustIntrinsic = cls == .set ? .setProto : .mapProto
    if !nt.isObj || nt.objPtr == justCallee(callee) {
        return justNewMapObject(h, proto: justIntrinsicObject(h, fallback), class: cls)   // `prototype` is non-writable: no read
    }
    let pv = justGet(h, nt.objPtr, JA.prototype)
    if pv.isException { return nil }
    let r = justNewMapObject(h, proto: pv.isObj ? pv.objPtr : justIntrinsicObject(h, fallback), class: cls)
    justFree(h, pv)
    return r
}

/// GetIterator for a collection argument into the two record slots p[0], p[1] (the CORE-19 for-of record, so
/// justForOfStep / justForOfClose / justIteratorCloseOnThrow apply). `v` borrowed. JSC reports every
/// "not iterable" shape as plain "Type error" (or `text`); user exceptions propagate. false = exception.
nonisolated func justColGetIterator(_ h: JustHeapPtr, _ v: JustValue, _ p: UnsafeMutablePointer<JustValue>, text: String? = nil) -> Bool {
    if (v.isObj && justArrayIterFast(h, v.objPtr)) || (v.isString && justStringIterFast(h)) {
        justDup(v)
        return justForOfStart(h, p, v)
    }
    @inline(__always) func fail() -> Bool { _ = text.map { justThrow(h, .typeError, $0) } ?? justColThrowGeneric(h); return false }
    let m = justGetV(h, v, JA.symIterator)
    if m.isException { return false }
    guard justIsCallable(h, m) else { justFree(h, m); return fail() }
    let it = justCall(h, m, v, nil, 0)
    justFree(h, m)
    if it.isException { return false }
    guard it.isObj else { justFree(h, it); return fail() }
    let next = justGet(h, it.objPtr, JA.next)
    if next.isException { justFree(h, it); return false }
    guard justIsCallable(h, next) else { justFree(h, it); justFree(h, next); return fail() }
    p.pointee = it; (p + 1).pointee = next
    return true
}

/// Runs `body` with a zeroed iterator record (released on the way out if the body left it set).
@inline(__always) nonisolated func justColWithRecord<R>(_ h: JustHeapPtr, _ body: (UnsafeMutablePointer<JustValue>) -> R) -> R {
    var rec: (JustValue, JustValue) = (.undefined, .undefined)
    return withUnsafeMutableBytes(of: &rec) { body($0.baseAddress!.assumingMemoryBound(to: JustValue.self)) }
}
/// A step failed with an exception: the record is dropped without IteratorClose.
@inline(__always) nonisolated func justColDropRecord(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>) {
    let a = p.pointee, b = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    justFree(h, a); justFree(h, b)
}

// MARK: - Constructors (ES 24.1.1.1, 24.2.1.1)

/// AddEntriesFromIterable / the Set constructor's loop. `adder` borrowed (callable). false = exception.
nonisolated func justColFill(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ iterable: JustValue, adder: JustValue, isSet: Bool) -> Bool {
    let t = justMapTable(o)
    let fast = justIsNativeFn(adder, isSet ? justSetAdd : justMapSetFn)
    return justColWithRecord(h) { p in
        guard justColGetIterator(h, iterable, p) else { return false }
        var v = JustValue.undefined
        while true {
            let r = justForOfStep(h, p, &v)
            if r < 0 { justColDropRecord(h, p); return false }
            if r == 0 { return true }
            if isSet {
                if fast { justMapSet(h, t, key: v, value: .undefined); continue }
                let res = justCall1(h, adder, .obj(o), v)
                justFree(h, v)
                if res.isException { justIteratorCloseOnThrow(h, p); return false }
                justFree(h, res)
                continue
            }
            guard v.isObj else { justFree(h, v); _ = justColThrowGeneric(h); justIteratorCloseOnThrow(h, p); return false }
            let k = justGetIndex(h, v.objPtr, 0)
            let val = k.isException ? k : justGetIndex(h, v.objPtr, 1)
            justFree(h, v)
            if k.isException || val.isException {
                if !k.isException { justFree(h, k) }
                justIteratorCloseOnThrow(h, p); return false
            }
            if fast { justMapSet(h, t, key: k, value: val); continue }
            let res = justCall2(h, adder, .obj(o), k, val)
            justFree(h, k); justFree(h, val)
            if res.isException { justIteratorCloseOnThrow(h, p); return false }
            justFree(h, res)
        }
    }
}

@inline(__always) nonisolated func justColConstruct(_ hp: UnsafeMutableRawPointer, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                                    _ argc: Int32, _ callee: UnsafeMutableRawPointer, _ cls: JustClass) -> UInt64 {
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, cls == .set ? "Set" : "Map").bits }
    guard let res = justColCreate(h, newTarget: JustValue(bits: this), callee: callee, cls) else { return JustValue.exception.bits }
    let iterable = justArg(argv, argc, 0)
    if iterable.isUndefinedOrNull { return res.bits }
    let isSet = cls == .set
    let adder = justGet(h, res.objPtr, isSet ? JA.add : JA.set)
    if adder.isException { justFree(h, res); return JustValue.exception.bits }
    guard justIsCallable(h, adder) else {
        justFree(h, adder); justFree(h, res)
        return justThrow(h, .typeError, isSet ? "'add' property of a Set should be callable." : "'set' property of a Map should be callable.").bits
    }
    let ok = justColFill(h, res.objPtr, iterable, adder: adder, isSet: isSet)
    justFree(h, adder)
    if !ok { justFree(h, res); return JustValue.exception.bits }
    return res.bits
}
nonisolated let justMapConstruct: JustNativeFn = { hp, this, argv, argc, callee in justColConstruct(hp, this, argv, argc, callee, .map) }
nonisolated let justSetConstruct: JustNativeFn = { hp, this, argv, argc, callee in justColConstruct(hp, this, argv, argc, callee, .set) }

// MARK: - Families

nonisolated let justMapFamily = JustFamily(
    protoSlot: .mapProto, ctorSlot: .mapCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .map,
    ctor: (name: "Map", len: 0, fn: justMapConstruct, flags: [.constructor]), globalName: .name("Map"),
    statics: [.method(.name("groupBy"), len: 2, justMapGroupBy),
              .getter(.atom(JA.symSpecies), justSpeciesGetter)],
    protoMembers: [
        .method(.name("clear"), len: 0, justColClear, magic: 0),
        .method(.name("delete"), len: 1, justMapDeleteFn),
        .method(.name("entries"), len: 0, justColIterate, magic: 2),
        .method(.name("forEach"), len: 1, justColForEach, magic: 0),
        .method(.name("get"), len: 1, justMapGetFn),
        .method(.name("has"), len: 1, justMapHasFn),
        .method(.name("keys"), len: 0, justColIterate, magic: 0),
        .method(.name("set"), len: 2, justMapSetFn),
        .method(.name("getOrInsert"), len: 2, justMapGetOrInsert),
        .method(.name("getOrInsertComputed"), len: 2, justMapGetOrInsertComputed),
        .getter(.name("size"), justColSize, magic: 0),
        .method(.name("values"), len: 0, justColIterate, magic: 1),
        .link(.name("constructor"), .mapCtor, attrs: [.w, .c]),
        .alias(.atom(JA.symIterator), of: .name("entries")),
        .constant(.atom(JA.symToStringTag), .string("Map"), attrs: [.c]),
    ], species: false)

nonisolated let justSetFamily = JustFamily(
    protoSlot: .setProto, ctorSlot: .setCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .set,
    ctor: (name: "Set", len: 0, fn: justSetConstruct, flags: [.constructor]), globalName: .name("Set"),
    statics: [.getter(.atom(JA.symSpecies), justSpeciesGetter)],
    protoMembers: [
        .method(.name("add"), len: 1, justSetAdd),
        .method(.name("clear"), len: 0, justColClear, magic: 1),
        .method(.name("delete"), len: 1, justSetDeleteFn),
        .method(.name("entries"), len: 0, justColIterate, magic: 6),
        .method(.name("forEach"), len: 1, justColForEach, magic: 1),
        .method(.name("has"), len: 1, justSetHasFn),
        .methodNamed(.name("keys"), name: .name("values"), len: 0, justColIterate, magic: 5),
        .getter(.name("size"), justColSize, magic: 1),
        .alias(.name("values"), of: .name("keys")),
        .method(.name("union"), len: 1, justSetOp, magic: 0),
        .method(.name("intersection"), len: 1, justSetOp, magic: 1),
        .method(.name("difference"), len: 1, justSetOp, magic: 2),
        .method(.name("symmetricDifference"), len: 1, justSetOp, magic: 3),
        .method(.name("isSubsetOf"), len: 1, justSetOp, magic: 4),
        .method(.name("isSupersetOf"), len: 1, justSetOp, magic: 5),
        .method(.name("isDisjointFrom"), len: 1, justSetOp, magic: 6),
        .link(.name("constructor"), .setCtor, attrs: [.w, .c]),
        .alias(.atom(JA.symIterator), of: .name("keys")),
        .constant(.atom(JA.symToStringTag), .string("Set"), attrs: [.c]),
    ], species: false)

nonisolated let justMapIteratorFamily = JustFamily(
    protoSlot: .mapIteratorProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto, instanceClass: .mapIterator,
    ctor: nil, globalName: nil, statics: [],
    protoMembers: [.method(.name("next"), len: 0, justColIterNext, magic: 0),
                   .constant(.atom(JA.symToStringTag), .string("Map Iterator"), attrs: [.c])], species: false)

nonisolated let justSetIteratorFamily = JustFamily(
    protoSlot: .setIteratorProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto, instanceClass: .setIterator,
    ctor: nil, globalName: nil, statics: [],
    protoMembers: [.method(.name("next"), len: 0, justColIterNext, magic: 1),
                   .constant(.atom(JA.symToStringTag), .string("Set Iterator"), attrs: [.c])], species: false)
