// Bindings/RuntimeConvert2.swift — DOM-14: ES -> IDL conversions of object-ish types (WebIDL §3.2): interfaces,
// callback functions / interfaces, `object`, enumerations, sequences, records, dictionaries and unions' tests.
// `ctx` is the text WebKit puts before "must be ..." ("Argument 1 ('node') to Node.appendChild").

import Foundation

/// Interface type: the wrapper (borrowed) or nil with a TypeError "<ctx> must be an instance of <type>".
@inline(__always) nonisolated func justIDLToInterface(_ h: JustHeapPtr, _ v: JustValue, _ id: Int, _ ctx: StaticString,
                                                      _ type: StaticString) -> UnsafeMutablePointer<JustObject>? {
    if justIDLImplements(h, v, id) { return v.objPtr }
    _ = justIDLThrowInstanceOf(h, ctx, type)
    return nil
}

/// Callback function type: the callable (borrowed) or nil with "<ctx> must be a function".
/// [LegacyTreatNonObjectAsNull]: a non-object becomes null (the caller passes `treatNonObjectAsNull`).
@inline(__always) nonisolated func justIDLToCallback(_ h: JustHeapPtr, _ v: JustValue, _ ctx: StaticString,
                                                     treatNonObjectAsNull: Bool = false) -> JustValue? {
    if v.isObj && justIsCallable(h, v) { return v }
    if treatNonObjectAsNull && !v.isObj { return .null }
    if treatNonObjectAsNull { return v }                  // an object that is not callable: kept, called later per spec
    _ = justIDLThrowMust(h, ctx, "a function")
    return nil
}

/// Callback interface type / `object`: any object (borrowed) or nil with "<ctx> must be an object".
@inline(__always) nonisolated func justIDLToObject(_ h: JustHeapPtr, _ v: JustValue, _ ctx: StaticString) -> JustValue? {
    if v.isObj { return v }
    _ = justIDLThrowMust(h, ctx, "an object")
    return nil
}

/// Enumeration: the index of the value, -1 when it is not one of `values` (operations throw, attribute setters
/// ignore; the generated code decides), nil when ToString threw.
nonisolated func justIDLToEnumIndex(_ h: JustHeapPtr, _ v: JustValue, _ values: [StaticString]) -> Int? {
    let s = justIDLToDOMString(h, v)
    if s.isException { return nil }
    defer { justFree(h, s) }
    for i in 0..<values.count where justStringEqualsASCII(s, values[i]) { return i }
    return -1
}
/// Enumeration argument: the index, or nil with "<ctx> must be one of: ..." / the ToString exception.
nonisolated func justIDLToEnum(_ h: JustHeapPtr, _ v: JustValue, _ values: [StaticString], _ ctx: StaticString) -> Int? {
    guard let i = justIDLToEnumIndex(h, v, values) else { return nil }
    if i < 0 { _ = justIDLThrowEnum(h, ctx, values); return nil }
    return i
}

// MARK: - Sequences and records

/// GetMethod(V, @@iterator): 1 = iterable (`method` owned), 0 = not, -1 = exception. For overload/union tests.
nonisolated func justIDLIteratorMethod(_ h: JustHeapPtr, _ v: JustValue, _ method: inout JustValue) -> Int32 {
    guard v.isObj else { return 0 }
    let m = justGet(h, v.objPtr, JA.symIterator)
    if m.isException { return -1 }
    if m.isUndefinedOrNull { return 0 }
    if !justIsCallable(h, m) { justFree(h, m); _ = justIDLThrowNotSequence(h); return -1 }
    method = m
    return 1
}

/// sequence<T> / FrozenArray<T> step 1: the iterated values (owned, unconverted) into `out`. Throws "Value is not a
/// sequence" for a non-object or an object without @@iterator. `method` (consumed) is a method already fetched by
/// an overload/union test, or .undefined.
nonisolated func justIDLToSequence(_ h: JustHeapPtr, _ v: JustValue, _ out: inout JustValueList, method pre: JustValue = .undefined) -> Bool {
    var method = pre
    if method.isUndefined {
        let r = justIDLIteratorMethod(h, v, &method)
        if r < 0 { return false }
        if r == 0 { _ = justIDLThrowNotSequence(h); return false }
    }
    let it = justCall0(h, method, v)
    justFree(h, method)
    if it.isException { return false }
    guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
    let next = justGet(h, it.objPtr, JA.next)
    if next.isException { justFree(h, it); return false }
    defer { justFree(h, next); justFree(h, it) }
    while true {
        let r = justCall0(h, next, it)
        if r.isException { return false }
        guard r.isObj else { justFree(h, r); _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
        let done = justGet(h, r.objPtr, JA.done)
        if done.isException { justFree(h, r); return false }
        let isDone = justToBoolean(done); justFree(h, done)
        if isDone { justFree(h, r); return true }
        let x = justGet(h, r.objPtr, JA.value)
        justFree(h, r)
        if x.isException { return false }
        justListAppend(h, &out, x)
    }
}

/// record<K, V> step 1: (key string, value) pairs, owned and unconverted, appended to `out` in [[OwnPropertyKeys]]
/// order (enumerable own string keys only). A non-object is "Type error" (WebKit).
nonisolated func justIDLToRecord(_ h: JustHeapPtr, _ v: JustValue, _ out: inout JustValueList) -> Bool {
    guard v.isObj else { _ = justIDLThrowTypeError(h); return false }
    let o = v.objPtr
    var keys = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &keys) }
    if !justOwnKeys(h, o, [.strings], &keys) { return false }
    for i in 0..<keys.count {
        let k = keys.ptr.unsafelyUnwrapped[i]
        let a = justToPropertyKey(h, k)
        var d = JustPropDesc()
        let r = justGetOwn(h, o, a, &d)
        if r < 0 { return false }
        if r == 0 { continue }
        let enumerable = d.flags & JP.enumerable != 0
        justFreePropDesc(h, &d)
        if !enumerable { continue }
        let x = justGet(h, o, a)
        if x.isException { return false }
        justListAppend(h, &out, justIDLKeyString(h, k))
        justListAppend(h, &out, x)
    }
    return true
}
/// A property key as an owned string value (index keys come back as numbers from some key paths).
nonisolated private func justIDLKeyString(_ h: JustHeapPtr, _ k: JustValue) -> JustValue {
    if k.isString { justDup(k); return k }
    return justToString(h, k)
}

// MARK: - Dictionaries

/// Dictionary step 1-2: undefined/null = all defaults (returns nil, no exception), an object (borrowed pointer), else
/// "Type error" (`failed` set).
@inline(__always) nonisolated func justIDLDictionaryObject(_ h: JustHeapPtr, _ v: JustValue, _ failed: inout Bool) -> UnsafeMutablePointer<JustObject>? {
    if v.isObj { return v.objPtr }
    if !v.isUndefinedOrNull { _ = justIDLThrowTypeError(h); failed = true }
    return nil
}
/// One member's value (owned; .undefined when absent; .exception when the getter threw).
@inline(__always) nonisolated func justIDLDictionaryMember(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>?, _ name: StaticString) -> JustValue {
    guard let o else { return .undefined }
    return justGet(h, o, justStaticAtom(h, name))
}
/// "Member <D>.<m> is required and must be an instance of <T>"
@inline(never) nonisolated func justIDLThrowRequired(_ h: JustHeapPtr, _ dict: StaticString, _ member: StaticString, _ type: StaticString) -> UInt64 {
    justThrow(h, .typeError, "Member \(dict).\(member) is required and must be an instance of \(type)").bits
}

// MARK: - Unions

/// A converted union value: `tag` = index of the flattened member type that matched (emitter order), `value` owned,
/// `list` for sequence/record members (owned elements).
nonisolated struct JustIDLUnion {
    var tag: Int16 = -1
    var value: JustValue = .undefined
    var list = JustValueList(ptr: nil, count: 0, cap: 0)
}
nonisolated func justIDLUnionFree(_ h: JustHeapPtr, _ u: inout JustIDLUnion) {
    justFree(h, u.value); u.value = .undefined
    justListFree(h, &u.list)
}
