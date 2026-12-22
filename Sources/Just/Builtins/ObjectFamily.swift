// ObjectFamily.swift — BLT-02: the Object family (constructor, statics, Object.prototype incl. `__proto__` and the
// `__defineGetter__` family). Table rows in JSC own-key order (golden: Tests/JustTests/Golden/intrinsics.jsc.txt);
// natives on ABI v2 over Runtime/ObjectOps + Props (CORE-06/07). Statics live in ObjectStatics.swift and
// ObjectStaticsIter.swift; this file has the table, the shared helpers, the constructor and Object.prototype.
//
// JSC specifics (probed with the system jsc): ToObject failures are "<v> is not an object" (not ES's generic text);
// hasOwnProperty / propertyIsEnumerable convert the key before `this`; isPrototypeOf answers false for a primitive
// argument before touching `this`; `set __proto__` has length 0.

import Foundation

nonisolated let justObjectFamily = JustFamily(
    protoSlot: .objectProto, ctorSlot: .objectCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "Object", len: 1, fn: justObjectCtor, flags: [.ctorOrFunc]), globalName: .name("Object"),
    statics: [
        .method(.name("getPrototypeOf"), len: 1, justObjectGetPrototypeOf),
        .method(.name("setPrototypeOf"), len: 2, justObjectSetPrototypeOf),
        .method(.name("getOwnPropertyDescriptor"), len: 2, justObjectGetOwnPropertyDescriptor),
        .method(.name("getOwnPropertyDescriptors"), len: 1, justObjectGetOwnPropertyDescriptors),
        .method(.name("getOwnPropertyNames"), len: 1, justObjectKeysNative, magic: justObjectKeysNames),
        .method(.name("getOwnPropertySymbols"), len: 1, justObjectKeysNative, magic: justObjectKeysSymbols),
        .method(.name("keys"), len: 1, justObjectKeysNative, magic: justObjectKeysEnumerable),
        .method(.name("defineProperty"), len: 3, justObjectDefineProperty),
        .method(.name("defineProperties"), len: 2, justObjectDefinePropertiesNative),
        .method(.name("create"), len: 2, justObjectCreate),
        .method(.name("seal"), len: 1, justObjectSetIntegrityNative, magic: 0),
        .method(.name("freeze"), len: 1, justObjectSetIntegrityNative, magic: 1),
        .method(.name("preventExtensions"), len: 1, justObjectPreventExtensions),
        .method(.name("isSealed"), len: 1, justObjectTestIntegrityNative, magic: 0),
        .method(.name("isFrozen"), len: 1, justObjectTestIntegrityNative, magic: 1),
        .method(.name("isExtensible"), len: 1, justObjectIsExtensible),
        .method(.name("is"), len: 2, justObjectIs),
        .method(.name("assign"), len: 2, justObjectAssign),
        .method(.name("values"), len: 1, justObjectValuesEntries, magic: 0),
        .method(.name("entries"), len: 1, justObjectValuesEntries, magic: 1),
        .method(.name("fromEntries"), len: 1, justObjectFromEntries),
        .constant(.name("length"), .int(1), attrs: [.c]),
        .constant(.name("name"), .string("Object"), attrs: [.c]),
        .link(.name("prototype"), .objectProto, attrs: []),
        .method(.name("hasOwn"), len: 2, justObjectHasOwn),
        .method(.name("groupBy"), len: 2, justObjectGroupBy),
    ],
    protoMembers: [
        .method(.name("toString"), len: 0, justObjectProtoToString),
        .method(.name("toLocaleString"), len: 0, justObjectProtoToLocaleString),
        .method(.name("valueOf"), len: 0, justObjectProtoValueOf),
        .method(.name("hasOwnProperty"), len: 1, justObjectProtoHasOwnProperty),
        .method(.name("propertyIsEnumerable"), len: 1, justObjectProtoPropertyIsEnumerable),
        .method(.name("isPrototypeOf"), len: 1, justObjectProtoIsPrototypeOf),
        .method(.name("__defineGetter__"), len: 2, justObjectProtoDefineAccessor, magic: 0),
        .method(.name("__defineSetter__"), len: 2, justObjectProtoDefineAccessor, magic: 1),
        .method(.name("__lookupGetter__"), len: 1, justObjectProtoLookupAccessor, magic: 0),
        .method(.name("__lookupSetter__"), len: 1, justObjectProtoLookupAccessor, magic: 1),
        .accessor(.name("__proto__"), get: justObjectProtoGetProto, set: justObjectProtoSetProto),
        .link(.name("constructor"), .objectCtor, attrs: [.w, .c]),
    ],
    species: false)

// MARK: - Shared helpers (internal: the three Object files)

nonisolated let justExc: UInt64 = JustValue.exception.bits
nonisolated let justUndef: UInt64 = JustValue.undefined.bits

/// ToObject with JSC's text for null/undefined ("null is not an object"). Owned, or .exception.
@inline(__always) nonisolated func justObjToObject(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isObj { justDup(v); return v }
    if v.isUndefinedOrNull { return justThrowNotAnObject(h, v) }
    return justToObject(h, v)
}

/// ToPropertyKey; nil = exception pending (atoms are immortal: nothing to free).
@inline(__always) nonisolated func justObjKey(_ h: JustHeapPtr, _ v: JustValue) -> JustAtom? {
    let a = justToPropertyKey(h, v)
    if a == JA.null && justHasException(h) { return nil }
    return a
}

/// An object whose own properties are all in its shape (no exotic ops, no elements, no lazy members): its own
/// string keys and data values can be read off the shape directly.
@inline(__always) nonisolated func justObjIsPlain(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let cid = o.pointee.classID
    if justHasElements(cid) || h.pointee.classes[Int(cid)].exotic != nil { return false }
    if o.pointee.flags & (JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending) != 0 { return false }
    return o.pointee.shape.pointee.flags & (JustShapeFlags.hasLazy | JustShapeFlags.isDict) == 0
}

/// Moves a key list into a new Array (the list is emptied).
@inline(__always) nonisolated func justObjListToArray(_ h: JustHeapPtr, _ l: inout JustValueList) -> JustValue {
    let a: JustValue
    if let p = l.ptr { a = justNewArrayFrom(h, p, l.count, consume: true); p.deallocate() }
    else { a = justNewArray(h, capacity: 0) }
    l = JustValueList(ptr: nil, count: 0, cap: 0)
    return a
}

// MARK: - The constructor (ES 20.1.1.1)

nonisolated let justObjectCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if justIsConstruct(argc) {
        let nt = JustValue(bits: this)
        if !(nt.isObj && nt.objPtr == justCallee(callee)) {
            return justNewFromConstructor(h, newTarget: nt, fallback: .objectProto, class: .object).bits
        }
    }
    let v = justArg(argv, argc, 0)
    if v.isUndefinedOrNull { return justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto)).bits }
    return justToObject(h, v).bits
}

// MARK: - Object.prototype

/// Object.prototype.toString (ES 20.1.3.6).
nonisolated let justObjectProtoToString: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let tv = JustValue(bits: this)
    if tv.isUndefined { return justNewStringASCII(h, "[object Undefined]").bits }
    if tv.isNull { return justNewStringASCII(h, "[object Null]").bits }
    let ov = justObjToObject(h, tv)
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    let o = ov.objPtr
    // PERF-SPREAD: the builtin tag's whole text, returned as its (immortal, interned) atom string: no allocation,
    // and `=== "[object Array]"` against a literal compares atoms.
    let builtin: StaticString
    let ia = justIsArray(h, ov)
    if ia < 0 { return justExc }
    if ia > 0 { builtin = "[object Array]" }
    else {
        switch JustClass(rawValue: o.pointee.classID) {
        case .some(.arguments), .some(.mappedArguments): builtin = "[object Arguments]"
        case .some(.error): builtin = "[object Error]"
        case .some(.boolean): builtin = "[object Boolean]"
        case .some(.number): builtin = "[object Number]"
        case .some(.string): builtin = "[object String]"
        case .some(.date): builtin = "[object Date]"
        case .some(.regexp): builtin = "[object RegExp]"
        default: builtin = justIsCallable(h, ov) ? "[object Function]" : "[object Object]"
        }
    }
    let tag = justGet(h, o, JA.symToStringTag)
    if tag.isException { return justExc }
    if tag.isString {
        return justConcat(h, justConcat(h, justNewStringASCII(h, "[object "), tag), justNewStringASCII(h, "]")).bits
    }
    justFree(h, tag)
    let a = builtin.withUTF8Buffer { justAtomFromLatin1(h, $0) }
    return justAtomToValue(h, a).bits
}

/// Object.prototype.toLocaleString: Invoke(this, "toString").
nonisolated let justObjectProtoToLocaleString: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let tv = JustValue(bits: this)
    let f = justGetV(h, tv, JA.toStringAtom)
    if f.isException { return justExc }
    defer { justFree(h, f) }
    guard justIsCallable(h, f) else { return justThrow(h, .typeError, .genericTypeError).bits }
    return justCall(h, f, tv, nil, 0).bits
}

nonisolated let justObjectProtoValueOf: JustNativeFn = { hp, this, _, _, _ in
    justObjToObject(justHeap(hp), JustValue(bits: this)).bits
}

/// hasOwnProperty(V): ToPropertyKey(V) first, then ToObject(this) (ES 20.1.3.2; JSC agrees).
nonisolated let justObjectProtoHasOwnProperty: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let tv = JustValue(bits: this)
    guard let a = justObjKey(h, justArg(argv, argc, 0)) else { return justExc }
    if tv.isObj {
        let r = justHasOwn(h, tv.objPtr, a)
        return r < 0 ? justExc : JustValue.bool(r > 0).bits
    }
    let ov = justObjToObject(h, tv)
    if ov.isException { return justExc }
    let r = justHasOwn(h, ov.objPtr, a)
    justFree(h, ov)
    return r < 0 ? justExc : JustValue.bool(r > 0).bits
}

nonisolated let justObjectProtoPropertyIsEnumerable: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let a = justObjKey(h, justArg(argv, argc, 0)) else { return justExc }
    let ov = justObjToObject(h, JustValue(bits: this))
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    var d = JustPropDesc()
    let r = justGetOwn(h, ov.objPtr, a, &d)
    if r < 0 { return justExc }
    if r == 0 { return JustValue.falseValue.bits }
    let e = d.flags & JP.enumerable != 0
    justFreePropDesc(h, &d)
    return JustValue.bool(e).bits
}

nonisolated let justObjectProtoIsPrototypeOf: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let v = justArg(argv, argc, 0)
    guard v.isObj else { return JustValue.falseValue.bits }
    let ov = justObjToObject(h, JustValue(bits: this))
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    var cur = justDupped(v)
    while true {
        let p = justGetPrototypeOf(h, cur.objPtr)
        justFree(h, cur)
        if p.isException { return justExc }
        if !p.isObj { return JustValue.falseValue.bits }
        if p.objPtr == ov.objPtr { justFree(h, p); return JustValue.trueValue.bits }
        cur = p
    }
}

/// __defineGetter__ (magic 0) / __defineSetter__ (magic 1), Annex B.2.2.2-3.
nonisolated let justObjectProtoDefineAccessor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let isSet = justMagic(callee) != 0
    let ov = justObjToObject(h, JustValue(bits: this))
    if ov.isException { return justExc }
    defer { justFree(h, ov) }
    let fn = justArg(argv, argc, 1)
    guard justIsCallable(h, fn) else {
        return justThrow(h, .typeError, isSet ? JustMsg.invalidSetterUsage : .invalidGetterUsage).bits
    }
    guard let a = justObjKey(h, justArg(argv, argc, 0)) else { return justExc }
    var d = JustPropDesc()
    d.flags = JP.enumerable | JP.hasEnumerable | JP.configurable | JP.hasConfigurable
    if isSet { d.setter = fn; d.flags |= JP.hasSet } else { d.getter = fn; d.flags |= JP.hasGet }
    let r = justDefine(h, ov.objPtr, a, &d, flags: JP.throwFlag)        // descriptor values borrowed
    return r < 0 ? justExc : justUndef
}

/// __lookupGetter__ (magic 0) / __lookupSetter__ (magic 1), Annex B.2.2.4-5.
nonisolated let justObjectProtoLookupAccessor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let isSet = justMagic(callee) != 0
    let ov = justObjToObject(h, JustValue(bits: this))
    if ov.isException { return justExc }
    guard let a = justObjKey(h, justArg(argv, argc, 0)) else { justFree(h, ov); return justExc }
    var cur = ov
    while true {
        var d = JustPropDesc()
        let r = justGetOwn(h, cur.objPtr, a, &d)
        if r < 0 { justFree(h, cur); return justExc }
        if r > 0 {
            justFree(h, cur)
            var out = JustValue.undefined
            if d.flags & (JP.hasGet | JP.hasSet) != 0 {
                out = isSet ? d.setter : d.getter
                justDup(out)
            }
            justFreePropDesc(h, &d)
            return out.bits
        }
        let p = justGetPrototypeOf(h, cur.objPtr)
        justFree(h, cur)
        if p.isException { return justExc }
        if !p.isObj { return justUndef }
        cur = p
    }
}

/// get Object.prototype.__proto__ (B.2.2.1.1).
nonisolated let justObjectProtoGetProto: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let tv = JustValue(bits: this)
    if tv.isObj { return justGetPrototypeOf(h, tv.objPtr).bits }
    let ov = justObjToObject(h, tv)
    if ov.isException { return justExc }
    let p = justGetPrototypeOf(h, ov.objPtr)
    justFree(h, ov)
    return p.bits
}

/// set Object.prototype.__proto__ (B.2.2.1.2).
nonisolated let justObjectProtoSetProto: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let tv = JustValue(bits: this)
    if tv.isUndefinedOrNull { return justThrow(h, .typeError, .protoSetterNullish).bits }
    let p = justArg(argv, argc, 0)
    guard p.isObj || p.isNull, tv.isObj else { return justUndef }
    return justSetPrototypeOf(h, tv.objPtr, p, throwOnFail: true) < 0 ? justExc : justUndef
}
