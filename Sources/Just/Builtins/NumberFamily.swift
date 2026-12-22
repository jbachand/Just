// NumberFamily.swift — BLT-21: the Number family (constructor, statics, prototype table), thisNumberValue, and the
// global value properties NaN / undefined / Infinity (their first owner; justInstallMath only fills them in for a
// realm made without the registered families). Logic ported from JeffJSBuiltinNumber.swift 197–490 (constructor,
// statics); the prototype natives are in NumberProto.swift, the locale bridge in NumberLocale.swift.
//
// Own-key order is JSC's (Tests/JustTests/Golden/intrinsics.jsc.txt): statics
// `length name isFinite isNaN isSafeInteger prototype EPSILON MAX_VALUE MIN_VALUE MAX_SAFE_INTEGER MIN_SAFE_INTEGER
// NEGATIVE_INFINITY POSITIVE_INFINITY NaN parseInt parseFloat isInteger`; prototype
// `toLocaleString valueOf toFixed toExponential toPrecision toString constructor`.
// `Number.parseInt/parseFloat` are placeholders here, replaced by the global functions themselves in
// justLinkNumberParseFunctions (BLT-01) once the installer has defined the deferred globals.

import Foundation

// MARK: - Families

nonisolated let justNumberFamily = JustFamily(
    protoSlot: .numberProto, ctorSlot: .numberCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .number,
    ctor: (name: "Number", len: 1, fn: justNumberCtor, flags: [.ctorOrFunc]),
    globalName: .name("Number"),
    statics: [
        .constant(.atom(JA.length), .int(1), attrs: [.c]),
        .constant(.atom(JA.name), .string("Number"), attrs: [.c]),
        .method(.name("isFinite"), len: 1, justNumberStaticTest, magic: 0),
        .method(.name("isNaN"), len: 1, justNumberStaticTest, magic: 1),
        .method(.name("isSafeInteger"), len: 1, justNumberStaticTest, magic: 2),
        .link(.atom(JA.prototype), .numberProto, attrs: []),
        .constant(.name("EPSILON"), .double(Double.ulpOfOne)),
        .constant(.name("MAX_VALUE"), .double(Double.greatestFiniteMagnitude)),
        .constant(.name("MIN_VALUE"), .double(Double.leastNonzeroMagnitude)),
        .constant(.name("MAX_SAFE_INTEGER"), .double(9007199254740991)),
        .constant(.name("MIN_SAFE_INTEGER"), .double(-9007199254740991)),
        .constant(.name("NEGATIVE_INFINITY"), .double(-Double.infinity)),
        .constant(.name("POSITIVE_INFINITY"), .double(Double.infinity)),
        .constant(.atom(JA.NaN), .double(Double.nan)),
        // Placeholders at JSC's positions: justLinkNumberParseFunctions stores the global functions here.
        .constant(.atom(JA.parseInt), .undefined, attrs: [.w, .c]),
        .constant(.atom(JA.parseFloat), .undefined, attrs: [.w, .c]),
        .method(.name("isInteger"), len: 1, justNumberStaticTest, magic: 3),
    ],
    protoMembers: [
        .method(.atom(JA.toLocaleString), len: 0, justNumberToLocaleString),
        .method(.atom(JA.valueOf), len: 0, justNumberValueOf),
        .method(.atom(JA.toFixed), len: 1, justNumberToFixed),
        .method(.name("toExponential"), len: 1, justNumberToExponential),
        .method(.name("toPrecision"), len: 1, justNumberToPrecision),
        .method(.name("toString"), len: 1, justNumberToStringFn),
        .link(.atom(JA.constructor), .numberCtor, attrs: [.w, .c]),
    ],
    species: false)

/// The global value properties (ES 19.1.1–3): non-writable, non-enumerable, non-configurable. Global members, so
/// the installer defines them in `justGlobalOrderNames` order (JSC: NaN, undefined, Infinity come first).
nonisolated let justGlobalValuesFamily = JustFamily(
    protoSlot: nil, ctorSlot: nil, protoProto: nil, ctorProto: .objectProto, instanceClass: nil, ctor: nil, globalName: nil,
    statics: [
        .constant(.atom(JA.NaN), .double(Double.nan)),
        .constant(.atom(JA.undefined), .undefined),
        .constant(.atom(JA.Infinity), .double(Double.infinity)),
    ],
    protoMembers: [], species: false)

// MARK: - thisNumberValue

/// thisNumberValue (ES 21.1.3.7.1): a number primitive, or the [[NumberData]] of a Number wrapper (any realm).
@inline(__always) nonisolated func justThisNumber(_ this: UInt64) -> JustValue? {
    let v = JustValue(bits: this)
    if v.isNumber { return v }
    if v.isObj, v.objPtr.pointee.classID == JustClass.number.rawValue { return justBoxedValue(v.objPtr) }
    return nil
}

/// JSC's text: "thisNumberValue called on incompatible <typeof this>" (probes tmpl.numberThis*).
@inline(never) nonisolated func justThrowThisNotNumber(_ h: JustHeapPtr, _ this: UInt64) -> UInt64 {
    justThrow(h, .typeError, justJscThisNumberText(justTypeofName(h, JustValue(bits: this)))).bits
}

/// "thisNumberValue called on incompatible string"   (tmpl.numberThisString & co)
nonisolated func justJscThisNumberText(_ typeofName: String) -> String { "thisNumberValue called on incompatible " + typeofName }

/// `typeof v` as a Swift string (error texts only).
nonisolated func justTypeofName(_ h: JustHeapPtr, _ v: JustValue) -> String {
    if v.isUndefined { return "undefined" }
    if v.isNumber { return "number" }
    if v.isBool { return "boolean" }
    if v.isString { return "string" }
    if v.isSymbol { return "symbol" }
    if v.isBigInt { return "bigint" }
    if v.isObj && justIsCallable(h, v) { return "function" }
    return "object"
}

// MARK: - Constructor

/// Number(value) / new Number(value) (ES 21.1.1.1): ToNumeric, a BigInt becomes its Number value. `this` = new.target.
nonisolated let justNumberCtor: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    var n = JustValue.int(0)
    if justArgc(argc) > 0 {
        let v = justArg(argv, argc, 0)
        if v.isNumber { n = v }
        else {
            let p = justToNumeric(h, v)
            if p.isException { return p.bits }
            if p.isBigInt { n = justNumber(justBigIntToDouble(p)); justFree(h, p) } else { n = p }
        }
    }
    if !justIsConstruct(argc) { return n.bits }
    let o = justNewFromConstructor(h, newTarget: JustValue(bits: this), fallback: .numberProto, class: .number)
    if o.isException { return o.bits }
    o.objPtr.pointee.a = n.bits
    return o.bits
}

// MARK: - Statics

/// Number.isFinite (magic 0), isNaN (1), isSafeInteger (2), isInteger (3): no coercion, false for non-numbers.
nonisolated let justNumberStaticTest: JustNativeFn = { _, _, argv, argc, callee in
    let v = justArg(argv, argc, 0)
    if v.isInt { return JustValue.bool(justMagic(callee) != 1).bits }
    if !v.isDouble { return JustValue.falseValue.bits }
    let d = v.dbl
    let r: Bool
    switch justMagic(callee) {
    case 0: r = d.isFinite
    case 1: r = d.isNaN
    case 2: r = d.isFinite && d.rounded(.towardZero) == d && abs(d) <= 9007199254740991
    default: r = d.isFinite && d.rounded(.towardZero) == d
    }
    return JustValue.bool(r).bits
}
