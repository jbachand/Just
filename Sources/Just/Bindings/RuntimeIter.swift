// Bindings/RuntimeIter.swift — DOM-14: iterable<K, V> (default pair iterators over the generated `pairAt` source,
// "<I> Iterator" prototypes, forEach), [SameObject] caches, [Replaceable] and [PutForwards] setters.
// Value iterables (iterable<V> with an indexed getter) need nothing here: their rows ARE %Array.prototype.x%.

import Foundation

// MARK: - Pair iterators (WebIDL §3.7.10)

nonisolated enum JustIDLIterKind { static let entries: UInt8 = 0, keys: UInt8 = 1, values: UInt8 = 2 }

/// Payload of an iterator object: the iterated wrapper (owned until exhausted), the next index, the kind.
nonisolated struct JustIDLIterRec { var target: JustRetained; var index: UInt32; var kind: UInt8; var id: UInt16 }

nonisolated let justIDLIterFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = p.assumingMemoryBound(to: JustIDLIterRec.self)
    r.pointee.target.release(justHeap(hp))
    r.deinitialize(count: 1); r.deallocate()
    o.pointee.a = 0
}
nonisolated let justIDLIterTrace: JustTraceFn = { _, op, visit, ctx in
    guard let p = justHostPayload(op.assumingMemoryBound(to: JustObject.self)) else { return }
    p.assumingMemoryBound(to: JustIDLIterRec.self).pointee.target.trace(visit, ctx)
}

/// %<I> Iterator prototype% of `id` (borrowed): [[Prototype]] %IteratorPrototype%, own `next` and @@toStringTag.
nonisolated func justIDLIterPrototype(_ h: JustHeapPtr, _ id: Int) -> UnsafeMutablePointer<JustObject> {
    let c = justIDLCacheOrDie(h)
    if c.pointee.iterProtos[id].isObj { return c.pointee.iterProtos[id].objPtr }
    let parent = justIntrinsicObject(h, .iteratorProto) ?? justIntrinsicObject(h, .objectProto)
    let o = justNewObject(h, proto: parent)
    let next = justNewBuiltinFunction(h, justIDLIterNext, name: JA.next, length: 0)
    _ = justDefineValue(h, o, JA.next, next, flags: JP.cwe)
    let tag = justNewString(h, justIDLInterfaceRow(c, id).pointee.name.description + " Iterator")
    _ = justDefineValue(h, o, JA.symToStringTag, tag, flags: JP.configurable)
    c.pointee.iterProtos[id] = .obj(o)
    return o
}

/// `entries()` / `keys()` / `values()` / `@@iterator` of a pair iterable, after the thunk's brand check.
nonisolated func justIDLPairIterator(_ h: JustHeapPtr, _ selfObj: UnsafeMutablePointer<JustObject>, _ id: Int, _ kind: UInt8) -> UInt64 {
    let c = justIDLCacheOrDie(h)
    let rec = UnsafeMutablePointer<JustIDLIterRec>.allocate(capacity: 1)
    rec.initialize(to: JustIDLIterRec(target: .retain(.obj(selfObj)), index: 0, kind: kind, id: UInt16(id)))
    return justNewHostObject(h, class: c.pointee.iterClass, proto: justIDLIterPrototype(h, id), payload: UnsafeMutableRawPointer(rec), word: 0).bits
}

nonisolated private let justIDLIterNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let tv = JustValue(bits: this)
    guard tv.isObj, let c = justIDLCacheOf(h, tv.objPtr), tv.objPtr.pointee.classID == c.pointee.iterClass,
          let p = justHostPayload(tv.objPtr) else {
        return justThrow(h, .typeError, "Cannot call next() on a non-Iterator object").bits
    }
    let r = p.assumingMemoryBound(to: JustIDLIterRec.self)
    let target = r.pointee.target.value
    guard target.isObj, let at = justIDLInterfaceRow(c, Int(r.pointee.id)).pointee.pairAt else {
        return justIterResult(h, .undefined, done: true).bits
    }
    var kb = JustValue.undefined.bits, vb = JustValue.undefined.bits
    let got = at(hp, UnsafeMutableRawPointer(target.objPtr), r.pointee.index, &kb, &vb)
    let k = JustValue(bits: kb), v = JustValue(bits: vb)
    if got < 0 { return JustValue.exception.bits }
    if got == 0 { r.pointee.target.release(h); return justIterResult(h, .undefined, done: true).bits }
    r.pointee.index &+= 1
    switch r.pointee.kind {
    case JustIDLIterKind.keys: justFree(h, v); return justIterResult(h, k, done: false).bits
    case JustIDLIterKind.values: justFree(h, k); return justIterResult(h, v, done: false).bits
    default:
        let a = withUnsafeTemporaryAllocation(of: JustValue.self, capacity: 2) { b -> JustValue in
            b[0] = k; b[1] = v
            return justNewArrayFrom(h, b.baseAddress!, 2, consume: true)
        }
        return justIterResult(h, a, done: false).bits
    }
}

/// `forEach(callback, thisArg)` of a pair iterable (after the brand check): callback(value, key, this) per pair,
/// re-reading the pairs each step (the list may change while iterating).
nonisolated func justIDLPairForEach(_ h: JustHeapPtr, _ selfObj: UnsafeMutablePointer<JustObject>, _ id: Int,
                                    _ argv: UnsafeMutableRawPointer, _ argc: Int32, _ ctx: StaticString) -> UInt64 {
    // JeffJS's text (StdLib urlSearchParamsForEach): a missing or non-callable callback is
    // "<Interface>.forEach: callback is not a function". `ctx` is kept for the generated call signature.
    let cbv = justArg(argv, argc, 0)
    guard cbv.isObj, justIsCallable(h, cbv) else {
        let name = justIDLInterfaceRow(justIDLCacheOrDie(h), id).pointee.name
        return justThrow(h, .typeError, "\(name).forEach: callback is not a function").bits
    }
    let cb = cbv
    let thisArg = justArg(argv, argc, 1)
    guard let at = justIDLInterfaceRow(justIDLCacheOrDie(h), id).pointee.pairAt else { return JustValue.undefined.bits }
    var i: UInt32 = 0
    while true {
        var kb = JustValue.undefined.bits, vb = JustValue.undefined.bits
        let got = at(UnsafeMutableRawPointer(h), UnsafeMutableRawPointer(selfObj), i, &kb, &vb)
        let k = JustValue(bits: kb), v = JustValue(bits: vb)
        if got < 0 { return JustValue.exception.bits }
        if got == 0 { return JustValue.undefined.bits }
        let r = justCall3(h, cb, thisArg, v, k, .obj(selfObj))
        justFree(h, k); justFree(h, v)
        if r.isException { return r.bits }
        justFree(h, r)
        i &+= 1
    }
}

// MARK: - [SameObject]

/// The value cached for [SameObject] slot `slot` on `o` (owned), or .uninitialized when none yet. The cache is an own
/// property under a private name (invisible to every key enumeration and to script).
nonisolated func justIDLSameObjectGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ slot: Int) -> JustValue {
    let a = justIDLSameObjectAtom(h, slot)
    var d = JustPropDesc()
    let r = justGetOwn(h, o, a, &d)
    if r <= 0 { return .uninitialized }
    let v = d.value; d.value = .undefined
    justFreePropDesc(h, &d)
    return v
}
/// Stores `v` (borrowed) as the [SameObject] value of `o`.
nonisolated func justIDLSameObjectSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ slot: Int, _ v: JustValue) {
    _ = justDefineValue(h, o, justIDLSameObjectAtom(h, slot), justDupped(v), flags: 0)
}
nonisolated private func justIDLSameObjectAtom(_ h: JustHeapPtr, _ slot: Int) -> JustAtom {
    let c = justIDLCacheOrDie(h)
    precondition(slot < c.pointee.sameObjectSlots, "DOM-14: [SameObject] slot out of range")
    var s = c.pointee.sameObject[slot]
    if !s.isSymbol {
        s = justNewSymbol(h, description: justNewStringASCII(h, "SameObject"), kind: 1)
        c.pointee.sameObject[slot] = s
    }
    return s.symPtr.pointee.atom
}

// MARK: - [Replaceable] / [PutForwards]

/// [Replaceable] setter (after the brand check): CreateDataPropertyOrThrow(this, name, V).
nonisolated func justIDLReplaceableSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: StaticString,
                                       _ v: JustValue) -> UInt64 {
    let r = justDefineValue(h, o, justStaticAtom(h, name), justDupped(v), flags: JP.cwe | JP.throwFlag)
    return r < 0 ? JustValue.exception.bits : JustValue.undefined.bits
}

/// [PutForwards=target] setter (after the brand check): Q = Get(this, name); not an object -> TypeError;
/// Set(Q, target, V, true).
nonisolated func justIDLPutForwards(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: StaticString,
                                    _ target: StaticString, _ v: JustValue) -> UInt64 {
    let q = justGet(h, o, justStaticAtom(h, name))
    if q.isException { return q.bits }
    defer { justFree(h, q) }
    guard q.isObj else { return justIDLThrowTypeError(h) }
    let r = justSet(h, q.objPtr, justStaticAtom(h, target), justDupped(v), flags: JP.throwFlag)
    return r < 0 ? JustValue.exception.bits : JustValue.undefined.bits
}
