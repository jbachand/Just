// StringFamily.swift — BLT-18 (the §4 row names Builtins/String.swift; Runtime/String.swift already takes that
// file name in the module): the String family (constructor, statics, the prototype table) and the helpers every
// String.prototype native shares. Logic ported from JeffJSBuiltinString.swift (constructor 599–645, statics 648–737,
// helpers 262–300); data structures are Just's: flat Latin-1 / UTF-16 cells read through JustCodeUnits, results built
// with JustStringBuilder or written straight into a fresh cell.
//
// Files of this family:
//   StringFamily.swift    family row, constructor, String.fromCharCode / fromCodePoint / raw, shared helpers
//   StringExotic.swift    the String exotic object (ES 10.4.3): index + `length` own properties, class row
//   StringAccess.swift    charAt / charCodeAt / codePointAt / at / indexOf / lastIndexOf / includes / startsWith /
//                         endsWith / slice / substring / substr / concat / toString / valueOf
//   StringTransform.swift trim*, padStart / padEnd, repeat, isWellFormed / toWellFormed, case mapping, normalize,
//                         the Annex B HTML methods
//   StringRegex*.swift    BLT-20: match / matchAll / search / replace / replaceAll / split, GetSubstitution,
//                         @@iterator + %StringIteratorPrototype%
//   IntlFormatters.swift  BLT-33: localeCompare (an Intl.Collator per call) and the locale case maps
//
// Error texts are JSC's, captured by Scripts/just_jsc_probes.js (rt.stringRawNull, rt.stringRawRaw,
// tmpl.stringThisNull, tmpl.stringRegExpArg, rt.repeatNeg, rt.fromCodePoint, rt.normalizeForm, rt.errorToStringThis).

import Foundation

// MARK: - Family

nonisolated let justStringFamily = JustFamily(
    protoSlot: .stringProto, ctorSlot: .stringCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .string,
    ctor: (name: "String", len: 1, fn: justStringCtor, flags: [.ctorOrFunc]),
    globalName: .name("String"),
    statics: [
        .constant(.atom(JA.length), .int(1), attrs: [.c]),
        .constant(.atom(JA.name), .string("String"), attrs: [.c]),
        .method(.name("fromCharCode"), len: 1, justStringFromCharCode),
        .method(.name("fromCodePoint"), len: 1, justStringFromCodePoint),
        .method(.atom(JA.raw), len: 1, justStringRaw),
        .link(.atom(JA.prototype), .stringProto, attrs: []),
    ],
    protoMembers: [
        .constant(.atom(JA.length), .int(0), attrs: []),
        .method(.name("match"), len: 1, justStringMatch),
        .method(.name("matchAll"), len: 1, justStringMatchAll),
        .method(.name("search"), len: 1, justStringSearch),
        .method(.name("split"), len: 2, justStringSplit),
        .method(.name("anchor"), len: 1, justStringHTML, magic: 0),
        .method(.name("big"), len: 0, justStringHTML, magic: 1),
        .method(.name("bold"), len: 0, justStringHTML, magic: 2),
        .method(.name("blink"), len: 0, justStringHTML, magic: 3),
        .method(.name("fixed"), len: 0, justStringHTML, magic: 4),
        .method(.name("fontcolor"), len: 1, justStringHTML, magic: 5),
        .method(.name("fontsize"), len: 1, justStringHTML, magic: 6),
        .method(.name("italics"), len: 0, justStringHTML, magic: 7),
        .method(.name("link"), len: 1, justStringHTML, magic: 8),
        .method(.name("small"), len: 0, justStringHTML, magic: 9),
        .method(.name("strike"), len: 0, justStringHTML, magic: 10),
        .method(.name("sub"), len: 0, justStringHTML, magic: 11),
        .method(.name("sup"), len: 0, justStringHTML, magic: 12),
        .method(.name("toString"), len: 0, justStringThisValue),
        .method(.atom(JA.valueOf), len: 0, justStringThisValue),
        .method(.name("charAt"), len: 1, justStringCharAt),
        .method(.name("charCodeAt"), len: 1, justStringCharCodeAt),
        .method(.name("codePointAt"), len: 1, justStringCodePointAt),
        .method(.name("concat"), len: 1, justStringConcat),
        .method(.name("indexOf"), len: 1, justStringIndexOf),
        .method(.name("lastIndexOf"), len: 1, justStringLastIndexOf),
        .method(.name("replace"), len: 2, justStringReplace, magic: 0),
        .method(.name("replaceAll"), len: 2, justStringReplace, magic: 1),
        .method(.name("repeat"), len: 1, justStringRepeat),
        .method(.name("padStart"), len: 1, justStringPad, magic: 0),
        .method(.name("padEnd"), len: 1, justStringPad, magic: 1),
        .method(.name("slice"), len: 2, justStringSlice),
        .method(.name("substr"), len: 2, justStringSubstr),
        .method(.name("at"), len: 1, justStringAt),
        .method(.name("substring"), len: 2, justStringSubstring),
        .method(.name("toLowerCase"), len: 0, justStringCase, magic: 0),
        .method(.name("toUpperCase"), len: 0, justStringCase, magic: 1),
        .method(.name("localeCompare"), len: 1, justStringLocaleCompare),
        .method(.name("toLocaleLowerCase"), len: 0, justStringCase, magic: 2),
        .method(.name("toLocaleUpperCase"), len: 0, justStringCase, magic: 3),
        .method(.name("trim"), len: 0, justStringTrim, magic: 3),
        .method(.name("startsWith"), len: 1, justStringSearchBool, magic: 0),
        .method(.name("endsWith"), len: 1, justStringSearchBool, magic: 1),
        .method(.name("includes"), len: 1, justStringSearchBool, magic: 2),
        .method(.name("normalize"), len: 0, justStringNormalizeFn),
        .method(.name("trimStart"), len: 0, justStringTrim, magic: 1),
        .alias(.name("trimLeft"), of: .name("trimStart")),
        .method(.name("trimEnd"), len: 0, justStringTrim, magic: 2),
        .alias(.name("trimRight"), of: .name("trimEnd")),
        .method(.name("isWellFormed"), len: 0, justStringWellFormed, magic: 0),
        .method(.name("toWellFormed"), len: 0, justStringWellFormed, magic: 1),
        .link(.atom(JA.constructor), .stringCtor, attrs: [.w, .c]),
        .method(.atom(JA.symIterator), len: 0, justStringIteratorFn),      // BLT-20 (StringRegexIter.swift)
    ],
    species: false)

// MARK: - Shared helpers

/// RequireObjectCoercible(this) then ToString: an owned string, or .exception. `name` selects JSC's text for
/// null/undefined: "String.prototype.<name> requires that |this| not be null or undefined"; nil = "Type error"
/// (JSC's generic text, what most String.prototype methods say).
@inline(__always) nonisolated func justThisString(_ h: JustHeapPtr, _ this: UInt64, _ name: StaticString?) -> JustValue {
    let v = JustValue(bits: this)
    if v.isString { justDup(v); return v }
    return justThisStringSlow(h, v, name)
}

@inline(never) nonisolated func justThisStringSlow(_ h: JustHeapPtr, _ v: JustValue, _ name: StaticString?) -> JustValue {
    if v.isUndefinedOrNull {
        guard let n = name else { return justThrow(h, .typeError, .genericTypeError) }
        return justThrow(h, .typeError, "String.prototype." + n.description + " requires that |this| not be null or undefined")
    }
    return justToString(h, v)
}

/// ToString of an argument: owned string or .exception.
@inline(__always) nonisolated func justArgString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isString { justDup(v); return v }
    return justToString(h, v)
}

/// ToIntegerOrInfinity with the Int32 fast path; nil = exception.
@inline(__always) nonisolated func justArgInteger(_ h: JustHeapPtr, _ v: JustValue) -> Double? {
    if v.isInt { return Double(v.int32) }
    if v.isUndefined { return 0 }
    return justToIntegerOrInfinity(h, v)
}

/// Clamp an integer-or-infinity into [0, len].
@inline(__always) nonisolated func justClampIndex(_ d: Double, _ len: Int) -> Int {
    d <= 0 ? 0 : (d >= Double(len) ? len : Int(d))
}

/// A new flat string from `n` units of `u` starting at `start` (owned).
@inline(__always) nonisolated func justStrSlice(_ h: JustHeapPtr, _ s: JustValue, _ start: Int, _ end: Int) -> JustValue {
    if end - start == 1 { return justCharString(h, justStringCellUnits(s.strPtr)[start]) }
    return justSubstring(h, s, start, end)
}

// MARK: - Constructor

/// String(value) / new String(value) (ES 22.1.1.1). `this` = new.target when constructing.
nonisolated let justStringCtor: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let construct = justIsConstruct(argc)
    var s: JustValue
    if justArgc(argc) == 0 {
        s = justEmptyString(h)
    } else {
        let v = justArg(argv, argc, 0)
        if !construct && v.isSymbol { return justSymbolDescriptiveString(h, v).bits }
        s = justArgString(h, v)
        if s.isException { return s.bits }
    }
    if !construct { return s.bits }
    // StringCreate(s, GetPrototypeFromConstructor(newTarget, %String.prototype%))
    let o = justNewFromConstructor(h, newTarget: JustValue(bits: this), fallback: .stringProto, class: .string)
    if o.isException { justFree(h, s); return o.bits }
    o.objPtr.pointee.a = s.bits                   // owned by the wrapper (class finalize frees word a)
    return o.bits
}

/// SymbolDescriptiveString (ES 20.4.3.3.1): "Symbol(" + description + ")". Owned.
nonisolated func justSymbolDescriptiveString(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    var b = JustStringBuilder(h, capacity: 16)
    b.append(ascii: "Symbol(")
    let d = v.symPtr.pointee.description
    if d.isString { b.append(string: d) }
    b.append(unit: 0x29)
    return b.finish()
}

// MARK: - Statics

/// String.fromCharCode(...codeUnits): ToUint16 of each argument.
nonisolated let justStringFromCharCode: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let n = justArgc(argc)
    if n == 1 {
        let v = justArg(argv, argc, 0)
        if v.isInt { return justCharString(h, UInt16(truncatingIfNeeded: v.int32)).bits }
        guard let d = justToNumber(h, v) else { return JustValue.exception.bits }
        return justCharString(h, UInt16(truncatingIfNeeded: justDoubleToInt32(d))).bits
    }
    var b = JustStringBuilder(h, capacity: max(n, 1))
    for i in 0..<n {
        let v = justArg(argv, argc, i)
        let u: UInt16
        if v.isInt { u = UInt16(truncatingIfNeeded: v.int32) }
        else {
            guard let d = justToNumber(h, v) else { b.discard(); return JustValue.exception.bits }
            u = UInt16(truncatingIfNeeded: justDoubleToInt32(d))
        }
        b.append(unit: u)
    }
    return b.finish().bits
}

/// String.fromCodePoint(...codePoints): RangeError for a non-integral or out-of-range number.
nonisolated let justStringFromCodePoint: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let n = justArgc(argc)
    var b = JustStringBuilder(h, capacity: max(n, 1))
    for i in 0..<n {
        let v = justArg(argv, argc, i)
        var cp: UInt32
        if v.isInt, v.int32 >= 0, v.int32 <= 0x10FFFF { cp = UInt32(v.int32) }
        else {
            guard let d = justToNumber(h, v) else { b.discard(); return JustValue.exception.bits }
            guard d >= 0, d <= 0x10FFFF, d == d.rounded(.towardZero) else {
                b.discard(); return justThrow(h, .rangeError, .fromCodePointRange).bits
            }
            cp = UInt32(d)
        }
        b.append(codePoint: cp)
    }
    return b.finish().bits
}

/// String.raw(template, ...substitutions) (ES 22.1.2.4).
nonisolated let justStringRaw: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let t = justArg(argv, argc, 0)
    if t.isUndefinedOrNull { return justThrow(h, .typeError, "String.raw requires template not be null or undefined").bits }
    let cooked = justToObject(h, t)
    if cooked.isException { return cooked.bits }
    let rawV = justGet(h, cooked.objPtr, JA.raw)
    justFree(h, cooked)
    if rawV.isException { return rawV.bits }
    if rawV.isUndefinedOrNull { return justThrow(h, .typeError, "String.raw requires template.raw not be null or undefined").bits }
    let lit = justToObject(h, rawV)
    justFree(h, rawV)
    if lit.isException { return lit.bits }
    defer { justFree(h, lit) }
    let lenV = justGet(h, lit.objPtr, JA.length)
    if lenV.isException { return lenV.bits }
    let lenO = justToLength(h, lenV)
    justFree(h, lenV)
    guard let count = lenO else { return JustValue.exception.bits }
    if count <= 0 { return justEmptyString(h).bits }
    let nSubs = max(justArgc(argc) - 1, 0)
    var b = JustStringBuilder(h, capacity: 16)
    var i: Int64 = 0
    while true {
        let seg = justGetIndex(h, lit.objPtr, UInt32(truncatingIfNeeded: i))
        if seg.isException { b.discard(); return seg.bits }
        let ss = justArgString(h, seg)
        justFree(h, seg)
        if ss.isException { b.discard(); return ss.bits }
        b.append(string: ss)
        justFree(h, ss)
        if i + 1 == count { break }
        if i < Int64(nSubs) {
            let sub = justArgString(h, justArg(argv, argc, Int(i) + 1))
            if sub.isException { b.discard(); return sub.bits }
            b.append(string: sub)
            justFree(h, sub)
        }
        i += 1
    }
    return b.finish().bits
}
