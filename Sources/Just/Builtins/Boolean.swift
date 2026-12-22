// Boolean.swift — BLT-21: the Boolean family (ES 20.3). Logic ported from JeffJSBuiltinNumber.swift 852–950.
// Own keys (jsc golden): constructor `length name prototype`; prototype `toString valueOf constructor`.
// A wrong `this` is JSC's generic "Type error" (probe rt.booleanThis).

import Foundation

nonisolated let justBooleanFamily = JustFamily(
    protoSlot: .booleanProto, ctorSlot: .booleanCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .boolean,
    ctor: (name: "Boolean", len: 1, fn: justBooleanCtor, flags: [.ctorOrFunc]),
    globalName: .name("Boolean"),
    statics: [],
    protoMembers: [
        .method(.name("toString"), len: 0, justBooleanProtoFn, magic: 0),
        .method(.atom(JA.valueOf), len: 0, justBooleanProtoFn, magic: 1),
        .link(.atom(JA.constructor), .booleanCtor, attrs: [.w, .c]),
    ],
    species: false)

/// Boolean(value) / new Boolean(value): ToBoolean, a wrapper (prototype from new.target) when constructing.
nonisolated let justBooleanCtor: JustNativeFn = { hp, this, argv, argc, _ in
    let b = JustValue.bool(justToBoolean(justArg(argv, argc, 0)))
    if !justIsConstruct(argc) { return b.bits }
    let h = justHeap(hp)
    let o = justNewFromConstructor(h, newTarget: JustValue(bits: this), fallback: .booleanProto, class: .boolean)
    if o.isException { return o.bits }
    o.objPtr.pointee.a = b.bits
    return o.bits
}

/// thisBooleanValue (ES 20.3.3.3.1): a boolean primitive or the [[BooleanData]] of a Boolean wrapper.
@inline(__always) nonisolated func justThisBoolean(_ this: UInt64) -> JustValue? {
    let v = JustValue(bits: this)
    if v.isBool { return v }
    if v.isObj, v.objPtr.pointee.classID == JustClass.boolean.rawValue { return justBoxedValue(v.objPtr) }
    return nil
}

/// Boolean.prototype.toString (magic 0) / valueOf (magic 1).
nonisolated let justBooleanProtoFn: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let b = justThisBoolean(this) else { return justThrow(h, .typeError, .genericTypeError).bits }
    if justMagic(callee) == 1 { return b.bits }
    return (b.bits == JustValue.trueValue.bits ? justNewStringASCII(h, "true") : justNewStringASCII(h, "false")).bits
}
