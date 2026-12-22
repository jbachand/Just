// ArrayMutate.swift — BLT-10: the Array family (D50 table), the constructor, Array.from / Array.of / Array.isArray,
// and the helpers every Array.prototype method shares (generic element ops on array-likes up to 2^53-1, ToObject of
// `this`, LengthOfArrayLike, ArrayCreate, ArraySpeciesCreate). Methods: ArrayMutateStack.swift (push, pop, shift,
// unshift, splice, toSpliced), ArrayMutateSort.swift (sort, toSorted: JSC's stable sort), ArrayMutateCopy.swift
// (reverse, fill, copyWithin, toReversed, with, at). BLT-11's rows: ArrayIterate*.swift.
// Texts are JSC's (Scripts/just_jsc_probes.js `rt.arr.*`); behaviours were captured from the system jsc.
//
// Fast paths never change observable behaviour: they apply to class-array receivers in the state
// `justArrayIsFast` describes, and only where holes cannot be observed (no holes in the touched range), because
// Just has no "no indexed property on the prototype chain" protector yet.

import Foundation

// MARK: - The family

nonisolated let justArrayFamily = JustFamily(
    protoSlot: .arrayProto, ctorSlot: .arrayCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .array,
    ctor: (name: "Array", len: 1, fn: justArrayCtor, flags: [.ctorOrFunc]), globalName: .name("Array"),
    statics: [
        .method(.name("from"), len: 1, justArrayFrom),
        .constant(.name("length"), .int(1), attrs: [.c]),
        .constant(.name("name"), .string("Array"), attrs: [.c]),
        .link(.name("prototype"), .arrayProto, attrs: []),
        .method(.name("of"), len: 0, justArrayOf),
        .method(.name("isArray"), len: 1, justArrayIsArrayFn),
        .method(.name("fromAsync"), len: 1, justArrayFromAsync),   // MISC-02: Builtins/ArrayFromAsync.swift
    ],
    // JSC order (golden). `length` is the array's own virtual length. BLT-11's natives live in ArrayIterate*.swift.
    protoMembers: [
        .method(.name("toString"), len: 0, justArrayToString),   // jsc: the same object as %TypedArray%.prototype.toString
        .method(.name("values"), len: 0, justArrayIterate, magic: Int16(JustIterKind.values)),
        .method(.name("toLocaleString"), len: 0, justArrayToLocaleString),
        .method(.name("concat"), len: 1, justArrayConcat),
        .method(.name("fill"), len: 1, justArrayFill),
        .method(.name("join"), len: 1, justArrayJoin),
        .method(.name("pop"), len: 0, justArrayPop),
        .method(.name("push"), len: 1, justArrayPushFn),
        .method(.name("reverse"), len: 0, justArrayReverse),
        .method(.name("shift"), len: 0, justArrayShift),
        .method(.name("slice"), len: 2, justArraySlice),
        .method(.name("sort"), len: 1, justArraySort),
        .method(.name("splice"), len: 2, justArraySplice),
        .method(.name("unshift"), len: 1, justArrayUnshift),
        .method(.name("every"), len: 1, justArrayCallbackMethod, magic: JustArrCb.every),
        .method(.name("forEach"), len: 1, justArrayCallbackMethod, magic: JustArrCb.forEach),
        .method(.name("some"), len: 1, justArrayCallbackMethod, magic: JustArrCb.some),
        .method(.name("indexOf"), len: 1, justArraySearch, magic: 0),
        .method(.name("lastIndexOf"), len: 1, justArraySearch, magic: 1),
        .method(.name("filter"), len: 1, justArrayCallbackMethod, magic: JustArrCb.filter),
        .method(.name("flat"), len: 0, justArrayFlat),
        .method(.name("flatMap"), len: 1, justArrayFlatMap),
        .method(.name("reduce"), len: 1, justArrayReduce, magic: 0),
        .method(.name("reduceRight"), len: 1, justArrayReduce, magic: 1),
        .method(.name("map"), len: 1, justArrayCallbackMethod, magic: JustArrCb.map),
        .method(.name("keys"), len: 0, justArrayIterate, magic: Int16(JustIterKind.keys)),
        .method(.name("entries"), len: 0, justArrayIterate, magic: Int16(JustIterKind.entries)),
        .method(.name("find"), len: 1, justArrayCallbackMethod, magic: JustArrCb.find),
        .method(.name("findLast"), len: 1, justArrayCallbackMethod, magic: JustArrCb.findLast),
        .method(.name("findIndex"), len: 1, justArrayCallbackMethod, magic: JustArrCb.findIndex),
        .method(.name("findLastIndex"), len: 1, justArrayCallbackMethod, magic: JustArrCb.findLastIndex),
        .method(.name("includes"), len: 1, justArraySearch, magic: 2),
        .method(.name("copyWithin"), len: 2, justArrayCopyWithin),
        .method(.name("at"), len: 1, justArrayAt),
        .method(.name("toReversed"), len: 0, justArrayToReversed),
        .method(.name("toSorted"), len: 1, justArrayToSorted),
        .method(.name("toSpliced"), len: 2, justArrayToSpliced),
        .method(.name("with"), len: 2, justArrayWith),
        .link(.name("constructor"), .arrayCtor, attrs: [.w, .c]),
        .alias(.atom(JA.symIterator), of: .name("values")),
        // @@unscopables: justLinkArrayIterate (BLT-11) defines it last, after the realm slot is made.
    ],
    species: true)

// MARK: - Generic element operations (index k in [0, 2^53-1])

nonisolated let justArrMaxSafe: Int64 = 9007199254740991

@inline(__always) nonisolated func justArrKey(_ h: JustHeapPtr, _ k: Int64) -> JustAtom {
    k <= Int64(UInt32.max) ? justIndexAtom(h, UInt32(k)) : justAtom(h, String(k))
}
@inline(__always) nonisolated func justArrIsArrayClass(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.classID == JustClass.array.rawValue
}
/// Get(O, k): owned or .exception.
@inline(__always) nonisolated func justArrGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ k: Int64) -> JustValue {
    if k < Int64(UInt32.max) { return justGetIndex(h, o, UInt32(k)) }
    return justGet(h, o, justArrKey(h, k))
}
/// HasProperty(O, k): 1 / 0 / -1.
@inline(__always) nonisolated func justArrHas(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ k: Int64) -> Int32 {
    if justArrIsArrayClass(o) && k < Int64(UInt32.max) && !justElemFastGet(o, UInt32(k)).isUninitialized { return 1 }
    return justHas(h, o, justArrKey(h, k))
}
/// Set(O, k, v, true); `v` consumed. false = exception.
@inline(__always) nonisolated func justArrSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ k: Int64, _ v: JustValue) -> Bool {
    let r = k < Int64(UInt32.max) ? justSetIndex(h, o, UInt32(k), v) : justSet(h, o, justArrKey(h, k), v)
    return justArrCheck(h, r, .readOnlyProperty)
}
/// DeletePropertyOrThrow(O, k). false = exception.
@inline(__always) nonisolated func justArrDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ k: Int64) -> Bool {
    justArrCheck(h, justDelete(h, o, justArrKey(h, k), flags: JP.throwFlag), .deleteFailed)
}
/// CreateDataPropertyOrThrow(A, k, v); `v` consumed. false = exception.
@inline(__always) nonisolated func justArrDefine(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<JustObject>, _ k: Int64, _ v: JustValue) -> Bool {
    justArrCheck(h, justDefineValue(h, a, justArrKey(h, k), v, flags: JP.cwe | JP.throwFlag), .notExtensible)
}
@inline(__always) nonisolated func justArrCheck(_ h: JustHeapPtr, _ r: Int32, _ m: JustMsg) -> Bool {
    if r == 1 { return true }
    if r == 0 && !justHasException(h) { _ = justThrow(h, .typeError, m) }
    return false
}

/// LengthOfArrayLike(O). nil = exception.
@inline(__always) nonisolated func justArrLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int64? {
    if justArrIsArrayClass(o) { return Int64(o.pointee.u32) }
    let v = justGet(h, o, JA.length)
    if v.isException { return nil }
    let r = justToLength(h, v)
    justFree(h, v)
    return r
}
/// Set(O, "length", len, true). An Array with a read-only length says "Attempted to assign to readonly property."
/// whatever the value (JSC; `a.length = x` says "Array length is not writable" instead).
nonisolated func justArrSetLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ len: Int64) -> Bool {
    if justArrIsArrayClass(o) {
        if justElemLengthReadOnly(o) { _ = justThrow(h, .typeError, .readOnlyProperty); return false }
        if len == Int64(o.pointee.u32) { return true }
    }
    return justArrCheck(h, justSet(h, o, JA.length, justNumberFromInt64(len), flags: JP.throwFlag), .readOnlyProperty)
}

/// ToObject(this) (owned). null/undefined: `msg`, or JSC's "<v> is not an object" for the methods JSC implements in C++.
@inline(__always) nonisolated func justArrThis(_ h: JustHeapPtr, _ this: UInt64, _ msg: JustMsg?) -> JustValue {
    let v = JustValue(bits: this)
    if v.isObj { justDup(v); return v }
    if v.isUndefinedOrNull {
        if let m = msg { return justThrow(h, .typeError, m) }
        return justThrowNotAnObject(h, v)
    }
    return justToObject(h, v)
}

/// The relative-index arguments (start / end / target): ToIntegerOrInfinity clamped to [0, len]. nil = exception.
@inline(__always) nonisolated func justArrRelIndex(_ h: JustHeapPtr, _ v: JustValue, _ len: Int64, _ d: Int64) -> Int64? {
    if v.isInt { let i = Int64(v.int32); return i < 0 ? max(len + i, 0) : min(i, len) }
    return justRelativeIndex(h, v, length: len, default: d)
}

// MARK: - ArrayCreate / ArraySpeciesCreate

/// A new Array with [[Prototype]] `proto` (nil = the realm's Array.prototype) and room for `capacity` elements.
nonisolated func justArrNew(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, capacity: Int) -> UnsafeMutablePointer<JustObject> {
    if let p = proto, p != justIntrinsicObject(h, .arrayProto) { return justNewObject(h, proto: p, class: .array) }
    return justNewArrayObject(h, capacity: capacity)
}
/// ArrayCreate(len): RangeError above 2^32-1. nil = exception.
nonisolated func justArrCreate(_ h: JustHeapPtr, _ len: Int64) -> UnsafeMutablePointer<JustObject>? {
    if len > Int64(UInt32.max) { _ = justThrow(h, .rangeError, .arrayLengthRange); return nil }
    let a = justNewArrayObject(h, capacity: Int(clamping: len))
    if len > 0 { _ = justArraySetLength(h, a, UInt32(len)) }
    return a
}
/// ArraySpeciesCreate(O, len) (ES 10.4.2.3): owned object or .exception.
nonisolated func justArrSpeciesCreate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ len: Int64) -> JustValue {
    let r = justArrSpeciesCreateOrDefault(h, o, len)
    if !r.isUninitialized { return r }
    guard let a = justArrCreate(h, len) else { return .exception }
    return .obj(a)
}
/// ArraySpeciesCreate with every observable step done, except that the default ArrayCreate(len) (len already checked
/// <= 2^32-1) is reported as `.uninitialized` so the caller can build the plain result itself.
nonisolated func justArrSpeciesCreateOrDefault(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ len: Int64) -> JustValue {
    @inline(__always) func dflt() -> JustValue {
        if len > Int64(UInt32.max) { return justThrow(h, .rangeError, .arrayLengthRange) }
        return .uninitialized
    }
    if justIsArray(h, .obj(o)) == 0 { return dflt() }
    if justArrSpeciesIsDefault(h, o) { return dflt() }                 // PERF-SPREAD: no observable step differs
    var c = justGet(h, o, JA.constructor)
    if c.isException { return c }
    if c.isObj && justIsConstructor(h, c) {
        // A constructor from another realm that is that realm's %Array%: use this realm's.
        let ri = Int(c.objPtr.pointee.realm)
        if ri != Int(h.pointee.realmIndex), let r = h.pointee.realms[ri], r.pointee.intrinsics[Int(JustIntrinsic.arrayCtor.rawValue)].bits == c.bits {
            justFree(h, c); c = .undefined
        }
    }
    if c.isObj {
        let s = justGet(h, c.objPtr, JA.symSpecies)
        justFree(h, c)
        if s.isException { return s }
        c = s.isNull ? .undefined : s
    }
    if c.isUndefined { return dflt() }
    // C = this realm's %Array%: Construct(%Array%, [len]) is ArrayCreate(len) (same RangeError, prototype from the
    // non-writable Array.prototype), so the caller may build the plain result itself (BLT-11).
    if justArrIsIntrinsicCtor(h, c) { justFree(h, c); return dflt() }
    if !justIsConstructor(h, c) { justFree(h, c); return justThrow(h, .typeError, .speciesNotConstructor) }
    var arg = justNumberFromInt64(len)
    let r = justConstruct(h, c, newTarget: c, &arg, 1)
    justFree(h, c)
    return r
}

// MARK: - The constructor (ES 23.1.1.1)

/// GetPrototypeFromConstructor(newTarget, %Array.prototype%); `.some(nil)` never happens. nil = exception.
nonisolated func justArrProtoFromNewTarget(_ h: JustHeapPtr, _ nt: JustValue, _ callee: UnsafeMutableRawPointer)
    -> UnsafeMutablePointer<JustObject>?? {
    if !nt.isObj || nt.objPtr == justCallee(callee) { return .some(justIntrinsicObject(h, .arrayProto)) }
    let pv = justGet(h, nt.objPtr, JA.prototype)
    if pv.isException { return nil }
    defer { justFree(h, pv) }
    if pv.isObj { return .some(pv.objPtr) }               // borrowed: newTarget keeps it alive through the call
    if let r = h.pointee.realms[Int(nt.objPtr.pointee.realm)] {
        let v = r.pointee.intrinsics[Int(JustIntrinsic.arrayProto.rawValue)]
        if v.isObj { return .some(v.objPtr) }
    }
    return .some(justIntrinsicObject(h, .arrayProto))
}

nonisolated let justArrayCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let nt = justIsConstruct(argc) ? JustValue(bits: this) : JustValue.obj(justCallee(callee))
    guard let proto = justArrProtoFromNewTarget(h, nt, callee) else { return JustValue.exception.bits }
    let n = justArgc(argc)
    if n == 1 {
        let len = justArg(argv, argc, 0)
        let a = justArrNew(h, proto: proto, capacity: 0)
        if !len.isNumber {
            justDup(len)
            _ = justArrayPush(h, a, len)
            return JustValue.obj(a).bits
        }
        let d = len.number
        let u = UInt32(bitPattern: justDoubleToInt32(d))
        if Double(u) != d { justFree(h, .obj(a)); return justThrow(h, .rangeError, .arrayLengthRange).bits }
        if u > 0 { _ = justArraySetLength(h, a, u) }
        return JustValue.obj(a).bits
    }
    let a = justArrNew(h, proto: proto, capacity: n)
    var i = 0
    while i < n { let v = justArg(argv, argc, i); justDup(v); _ = justArrayPush(h, a, v); i &+= 1 }
    return JustValue.obj(a).bits
}

// MARK: - Array.isArray / Array.of / Array.from

nonisolated let justArrayIsArrayFn: JustNativeFn = { hp, _, argv, argc, _ in
    let r = justIsArray(justHeap(hp), justArg(argv, argc, 0))
    return r < 0 ? JustValue.exception.bits : JustValue.bool(r == 1).bits
}

/// `this` is this realm's %Array% (the fast paths build a plain Array directly).
@inline(__always) nonisolated func justArrIsIntrinsicCtor(_ h: JustHeapPtr, _ c: JustValue) -> Bool {
    c.isObj && c.objPtr == justIntrinsicObject(h, .arrayCtor)
}

/// IsConstructor(C) ? Construct(C, args) : ArrayCreate(len). Owned object or .exception.
nonisolated func justArrConstructOrCreate(_ h: JustHeapPtr, _ c: JustValue, _ len: Int64?) -> JustValue {
    if justIsConstructor(h, c) && !justArrIsIntrinsicCtor(h, c) {
        var arg = len.map { justNumberFromInt64($0) } ?? .undefined
        let r = justConstruct(h, c, newTarget: c, &arg, len == nil ? 0 : 1)
        if r.isException || r.isObj { return r }
        justFree(h, r)                                       // a constructor result is always an object
        return justThrow(h, .typeError, .genericTypeError)
    }
    guard let a = justArrCreate(h, 0) else { return .exception }
    if let l = len, l > 0 {
        if l > Int64(UInt32.max) { justFree(h, .obj(a)); return justThrow(h, .rangeError, .arrayLengthRange) }
        _ = justElemReserve(h, a, Int(min(l, 1 << 20)))
    }
    return .obj(a)
}

nonisolated let justArrayOf: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let n = justArgc(argc)
    let c = JustValue(bits: this)
    if !justIsConstructor(h, c) || justArrIsIntrinsicCtor(h, c) {
        return justNewArrayFrom(h, argv.assumingMemoryBound(to: JustValue.self), n, consume: false).bits
    }
    let av = justArrConstructOrCreate(h, c, Int64(n))
    if av.isException { return av.bits }
    let a = av.objPtr
    var k = 0
    while k < n {
        let v = justArg(argv, argc, k); justDup(v)
        if !justArrDefine(h, a, Int64(k), v) { justFree(h, av); return JustValue.exception.bits }
        k &+= 1
    }
    if !justArrSetLength(h, a, Int64(n)) { justFree(h, av); return JustValue.exception.bits }
    return av.bits
}

/// Appends `v` (consumed) at index k of A: a push on the fresh plain Array of the fast path, else
/// CreateDataPropertyOrThrow.
@inline(__always) nonisolated func justArrAppend(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<JustObject>, _ k: Int64, _ v: JustValue,
                                                _ plain: Bool) -> Bool {
    if plain { return justArrayPush(h, a, v) >= 0 }
    return justArrDefine(h, a, k, v)
}

nonisolated let justArrayFrom: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    let items = justArg(argv, argc, 0), mapFn = justArg(argv, argc, 1), thisArg = justArg(argv, argc, 2)
    let mapping = !mapFn.isUndefined
    if mapping && !justIsCallable(h, mapFn) { return justThrow(h, .typeError, .arrayFromMapFnNotCallable).bits }
    if items.isUndefinedOrNull { return justThrow(h, .typeError, .arrayFromNullish).bits }
    let plain = !justIsConstructor(h, c) || justArrIsIntrinsicCtor(h, c)
    let m = justGetV(h, items, JA.symIterator)
    if m.isException { return m.bits }
    if !m.isUndefinedOrNull {
        guard justIsCallable(h, m) else { justFree(h, m); return justThrow(h, .typeError, .arrayFromIteratorNotCallable).bits }
        let av = justArrConstructOrCreate(h, c, nil)
        if av.isException { justFree(h, m); return av.bits }
        let r = justColWithRecord(h) { p -> Bool in
            guard justArrOpenIterator(h, items, m, p) else { return false }
            var k: Int64 = 0
            var v = JustValue.undefined
            while true {
                let s = justForOfStep(h, p, &v)
                if s < 0 { justColDropRecord(h, p); return false }
                if s == 0 { return plain || justArrSetLength(h, av.objPtr, k) }
                if mapping {
                    let mv = justCall2(h, mapFn, thisArg, v, justNumberFromInt64(k))
                    justFree(h, v)
                    if mv.isException { justIteratorCloseOnThrow(h, p); return false }
                    v = mv
                }
                if !justArrAppend(h, av.objPtr, k, v, plain) { justIteratorCloseOnThrow(h, p); return false }
                k &+= 1
            }
        }
        justFree(h, m)
        if !r { justFree(h, av); return JustValue.exception.bits }
        return av.bits
    }
    // Array-like path.
    let ov = justToObject(h, items)
    if ov.isException { return ov.bits }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    guard let len = justArrLength(h, o) else { return JustValue.exception.bits }
    let av = justArrConstructOrCreate(h, c, len)
    if av.isException { return av.bits }
    var k: Int64 = 0
    while k < len {
        var v = justArrGet(h, o, k)
        if v.isException { justFree(h, av); return v.bits }
        if mapping {
            let mv = justCall2(h, mapFn, thisArg, v, justNumberFromInt64(k))
            justFree(h, v)
            if mv.isException { justFree(h, av); return mv.bits }
            v = mv
        }
        if !justArrAppend(h, av.objPtr, k, v, plain) { justFree(h, av); return JustValue.exception.bits }
        k &+= 1
    }
    if !plain && !justArrSetLength(h, av.objPtr, len) { justFree(h, av); return JustValue.exception.bits }
    return av.bits
}

/// GetIteratorFromMethod(items, method) into record p (the CORE-19 for-of record). The engine's own array / string
/// iteration when the method is the original one. false = exception.
nonisolated func justArrOpenIterator(_ h: JustHeapPtr, _ items: JustValue, _ m: JustValue, _ p: UnsafeMutablePointer<JustValue>) -> Bool {
    if (items.isObj && justArrayIterFast(h, items.objPtr)) || (items.isString && justStringIterFast(h)) {
        justDup(items)
        return justForOfStart(h, p, items)
    }
    let it = justCall(h, m, items, nil, 0)
    if it.isException { return false }
    guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
    let next = justGet(h, it.objPtr, JA.next)
    if next.isException { justFree(h, it); return false }
    p.pointee = it; (p + 1).pointee = next
    return true
}
