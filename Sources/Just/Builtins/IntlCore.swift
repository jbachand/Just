// IntlCore.swift — BLT-33: core of the Intl binding layer.
// Intl objects are class `.intlObject`; word b = JustIntlKind, word a = a retained JustIntlRecord (Swift class).
// The class finalize releases the record; the trace visits the one object it owns (the cached bound function).
// Option reads follow ECMA-402 GetOption (Get, ToString / ToBoolean, then the allowed-set check, one at a time).
// Formatting is the BLT-32 host (Sources/Just/Intl/*).
//
// Laziness: `justInstallFamilies` does not install the Intl families; it reserves the global `Intl` as a kind-lazy
// entry (Runtime/LazyGlobal.swift) with code `justIntlLazyCode`. The first touch installs them (`justIntlMaterialize`).

import Foundation

nonisolated enum JustIntlKind: UInt64 {
    case collator = 1, numberFormat, dateTimeFormat, pluralRules, relativeTimeFormat, listFormat, segmenter, displayNames,
         locale, segments, segmentIterator
}

/// Per-object state of an Intl object.
nonisolated final class JustIntlRecord {
    let kind: JustIntlKind
    init(_ kind: JustIntlKind) { self.kind = kind }
    var collator = JustCollatorSpec()
    var collation = "default"
    var number = JustNumberSpec()
    var date = JustDateSpec()
    var plural = JustPluralSpec()
    var relative = JustRelativeTimeSpec()
    var list = JustListSpec()
    var names = JustDisplayNamesSpec()
    var segLocale = "en-US"
    var segDataLocale = "en-US"
    var granularity = "grapheme"
    var localeID = JustLocaleID()
    var text: JustValue = .undefined        // segments / iterator: the input string (owned)
    var units: [UInt16] = []
    var segs: [JustSegment] = []
    var position = 0
    var bound: JustValue = .undefined       // cached bound format / compare (owned)
}

/// A JS exception is already pending.
nonisolated struct JustIntlThrown: Error {}

nonisolated let justIntlLazyCode: UInt32 = 0x7FFF_0001

@inline(__always) nonisolated func justIntlRecordOf(_ o: UnsafeMutablePointer<JustObject>) -> JustIntlRecord {
    Unmanaged<JustIntlRecord>.fromOpaque(UnsafeRawPointer(bitPattern: UInt(o.pointee.a))!).takeUnretainedValue()
}

/// New Intl object for `rec`; `proto` consumed.
nonisolated func justNewIntlObject(_ h: JustHeapPtr, proto: JustValue, _ rec: JustIntlRecord) -> JustValue {
    let a = UInt64(UInt(bitPattern: Unmanaged.passRetained(rec).toOpaque()))
    let v = justNewWithPayload(h, proto: proto.isObj ? proto.objPtr : nil, class: JustClass.intlObject.rawValue,
                               a: a, b: rec.kind.rawValue)
    justFree(h, proto)
    justPayloadLive &+= 1
    return v
}

nonisolated let justFinalizeIntl: JustFinalizeFn = { hp, op in
    let o = justObjOf(op)
    guard o.pointee.a != 0 else { return }
    let h = justHeapOf(hp)
    let rec = Unmanaged<JustIntlRecord>.fromOpaque(UnsafeRawPointer(bitPattern: UInt(o.pointee.a))!).takeRetainedValue()
    o.pointee.a = 0
    let b = rec.bound, t = rec.text
    rec.bound = .undefined; rec.text = .undefined
    justFree(h, b); justFree(h, t)
    justPayloadLive &-= 1
}

nonisolated let justTraceIntl: JustTraceFn = { _, op, visit, ctx in
    let o = justObjOf(op)
    guard o.pointee.a != 0 else { return }
    let rec = justIntlRecordOf(o)
    if rec.bound.isObj { justVisitValue(visit, ctx, rec.bound) }
}

@inline(__always) nonisolated func justIntlRecordIf(_ v: JustValue, _ kind: JustIntlKind) -> JustIntlRecord? {
    guard v.isObj, v.objPtr.pointee.classID == JustClass.intlObject.rawValue, v.objPtr.pointee.b == kind.rawValue,
          v.objPtr.pointee.a != 0 else { return nil }
    return justIntlRecordOf(v.objPtr)
}

/// Brand check with jsc's text.
nonisolated func justIntlThis(_ h: JustHeapPtr, _ this: UInt64, _ kind: JustIntlKind, _ method: String, _ type: String) -> JustIntlRecord? {
    if let r = justIntlRecordIf(JustValue(bits: this), kind) { return r }
    _ = justThrow(h, .typeError, JustIntlText.notA(method, type))
    return nil
}

@inline(__always) nonisolated func justIntlHost() -> JustIntlHost { justThreadIntlHost() }

nonisolated func justIntlFail(_ h: JustHeapPtr, _ e: Error) -> UInt64 {
    if e is JustIntlThrown { return JustValue.exception.bits }
    return justThrowIntlError(h, e)
}

// MARK: - reading arguments and options

nonisolated func justIntlLocales(_ h: JustHeapPtr, _ v: JustValue) throws -> [String] {
    guard let raw = justReadLocaleList(h, v) else { throw JustIntlThrown() }
    return try JustIntlLocale.canonicalTagList(raw)
}

/// CoerceOptionsToObject (strict false) or GetOptionsObject (strict true). Owned result; undefined = none.
nonisolated func justIntlOptions(_ h: JustHeapPtr, _ v: JustValue, strict: Bool) throws -> JustValue {
    if v.isUndefined { return .undefined }
    if v.isObj { justDup(v); return v }
    if strict { _ = justThrow(h, .typeError, JustIntlText.optionsNotObject); throw JustIntlThrown() }
    if v.isNull { _ = justThrowNotAnObject(h, v); throw JustIntlThrown() }
    let o = justToObject(h, v)
    if o.isException { throw JustIntlThrown() }
    return o
}

nonisolated func justIntlGet(_ h: JustHeapPtr, _ o: JustValue, _ name: String) throws -> JustValue {
    guard o.isObj else { return .undefined }
    let v = justGet(h, o.objPtr, justAtom(h, name))
    if v.isException { throw JustIntlThrown() }
    return v
}

nonisolated func justIntlString(_ h: JustHeapPtr, _ v: JustValue) throws -> String {
    if v.isString { return justStringCellToSwift(v.strPtr) }
    let s = justToString(h, v)
    if s.isException { throw JustIntlThrown() }
    defer { justFree(h, s) }
    return justStringCellToSwift(s.strPtr)
}

nonisolated func justIntlOptString(_ h: JustHeapPtr, _ o: JustValue, _ name: String, _ allowed: [String]? = nil,
                                   either: Bool = true) throws -> String? {
    let v = try justIntlGet(h, o, name)
    defer { justFree(h, v) }
    if v.isUndefined { return nil }
    let s = try justIntlString(h, v)
    if let a = allowed, !a.contains(s) { throw JustIntlError.range(JustIntlMsg.badOption(name, a, either: either)) }
    return s
}

nonisolated func justIntlOptBool(_ h: JustHeapPtr, _ o: JustValue, _ name: String) throws -> Bool? {
    let v = try justIntlGet(h, o, name)
    defer { justFree(h, v) }
    if v.isUndefined { return nil }
    return justToBoolean(v)
}

nonisolated func justIntlOptNumber(_ h: JustHeapPtr, _ o: JustValue, _ name: String) throws -> Double? {
    let v = try justIntlGet(h, o, name)
    defer { justFree(h, v) }
    if v.isUndefined { return nil }
    guard let d = justToNumber(h, v) else { throw JustIntlThrown() }
    return d
}

nonisolated func justIntlLocaleMatcher(_ h: JustHeapPtr, _ o: JustValue) throws {
    _ = try justIntlOptString(h, o, "localeMatcher", ["lookup", "best fit"])
}

/// A `-u-` type value: (3*8alphanum) ("-" (3*8alphanum))*.
nonisolated func justIntlIsTypeValue(_ s: String) -> Bool { JustIntlLocale.isTypeSequence(s) }

/// The prototype for a construction: new.target's (or the callee's when called as a function).
nonisolated func justIntlProto(_ h: JustHeapPtr, _ this: UInt64, _ argc: Int32, _ callee: UnsafeMutableRawPointer,
                               _ slot: JustIntrinsic) -> JustValue {
    let nt = justIsConstruct(argc) ? JustValue(bits: this) : JustValue.obj(justCallee(callee))
    return justWeakCtorProto(h, nt, callee, slot)
}

// MARK: - small value builders

nonisolated func justIntlObject(_ h: JustHeapPtr) -> JustValue {
    .obj(justNewObject(h, proto: justIntrinsicObject(h, .objectProto)))
}

nonisolated func justIntlPut(_ h: JustHeapPtr, _ o: JustValue, _ name: String, _ v: JustValue) {
    _ = justDefineValue(h, o.objPtr, justAtom(h, name), v, flags: JP.cwe)      // consumes v
}

nonisolated func justIntlOptionValue(_ h: JustHeapPtr, _ v: JustIntlOption) -> JustValue {
    switch v {
    case .string(let s): return justNewString(h, s)
    case .number(let d): return justNumber(d)
    case .bool(let b): return .bool(b)
    }
}

nonisolated func justIntlStringArray(_ h: JustHeapPtr, _ items: [String]) -> JustValue {
    let a = justNewArray(h, capacity: items.count)
    for s in items { _ = justArrayPush(h, a.objPtr, justNewString(h, s)) }
    return a
}

/// [{type, value}] (+ source / unit when given).
nonisolated func justIntlParts(_ h: JustHeapPtr, _ parts: [(String, String)], source: String? = nil, into arr: JustValue? = nil) -> JustValue {
    let a = arr ?? justNewArray(h, capacity: parts.count)
    for (t, v) in parts {
        let o = justIntlObject(h)
        justIntlPut(h, o, "type", justNewString(h, t))
        justIntlPut(h, o, "value", justNewString(h, v))
        if let s = source { justIntlPut(h, o, "source", justNewString(h, s)) }
        _ = justArrayPush(h, a.objPtr, o)
    }
    return a
}

/// A cached bound function (name "", data slot 0 = the Intl object).
nonisolated func justIntlBound(_ h: JustHeapPtr, _ this: UInt64, _ rec: JustIntlRecord, _ fn: @escaping JustNativeFn, length: Int) -> UInt64 {
    if rec.bound.isObj { justDup(rec.bound); return rec.bound.bits }
    var d = JustValue(bits: this)
    justDup(d)
    let f = withUnsafePointer(to: &d) { justNewNative(h, fn, name: JA.emptyString, length: length, data: $0, nData: 1) }
    f.objPtr.pointee.flags |= JustObjFlags.lazyNameLength      // `length` / `name` ("") on first observation (D29)
    rec.bound = f
    justDup(f)
    return f.bits
}

// MARK: - namespace statics

nonisolated let justIntlGetCanonicalLocales: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    do { return justIntlStringArray(h, try justIntlLocales(h, justArg(argv, argc, 0))).bits }
    catch { return justIntlFail(h, error) }
}

nonisolated let justIntlSupportedValuesOf: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    do {
        let key = try justIntlString(h, justArg(argv, argc, 0))
        guard let vals = justIntlHost().supportedValues(key) else {
            return justThrow(h, .rangeError, JustIntlText.unknownSupportedKey).bits
        }
        return justIntlStringArray(h, vals).bits
    } catch { return justIntlFail(h, error) }
}

/// <Ctor>.supportedLocalesOf(locales, options)
nonisolated let justIntlSupportedLocalesOf: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    do {
        let tags = try justIntlLocales(h, justArg(argv, argc, 0))
        let o = try justIntlOptions(h, justArg(argv, argc, 1), strict: false)
        defer { justFree(h, o) }
        try justIntlLocaleMatcher(h, o)
        return justIntlStringArray(h, JustIntlLocale.supportedLocales(tags)).bits
    } catch { return justIntlFail(h, error) }
}

// MARK: - families and lazy install

@inline(__always) nonisolated func justIntrinsicIsIntl(_ s: JustIntrinsic?) -> Bool {
    guard let s = s else { return false }
    return s.rawValue >= JustIntrinsic.intlObject.rawValue && s.rawValue <= JustIntrinsic.intlSegmentIteratorProto.rawValue
}
nonisolated func justFamilyIsIntl(_ f: JustFamily) -> Bool { justIntrinsicIsIntl(f.protoSlot) || justIntrinsicIsIntl(f.ctorSlot) }

nonisolated let justIntlNamespaceFamily = JustFamily(
    protoSlot: nil, ctorSlot: .intlObject, protoProto: nil, ctorProto: .objectProto, instanceClass: nil, ctor: nil,
    globalName: .name("Intl"),
    statics: [
        .method(.name("getCanonicalLocales"), len: 1, justIntlGetCanonicalLocales),
        .method(.name("supportedValuesOf"), len: 1, justIntlSupportedValuesOf),
        .link(.name("Collator"), .intlCollatorCtor, attrs: [.w, .c]),
        .link(.name("DateTimeFormat"), .intlDateTimeFormatCtor, attrs: [.w, .c]),
        .link(.name("DisplayNames"), .intlDisplayNamesCtor, attrs: [.w, .c]),
        .link(.name("ListFormat"), .intlListFormatCtor, attrs: [.w, .c]),
        .link(.name("Locale"), .intlLocaleCtor, attrs: [.w, .c]),
        .link(.name("NumberFormat"), .intlNumberFormatCtor, attrs: [.w, .c]),
        .link(.name("PluralRules"), .intlPluralRulesCtor, attrs: [.w, .c]),
        .link(.name("RelativeTimeFormat"), .intlRelativeTimeFormatCtor, attrs: [.w, .c]),
        .link(.name("Segmenter"), .intlSegmenterCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl"), attrs: [.c]),
    ], protoMembers: [], species: false)

/// Every Intl family, in install order (constructors and their prototypes, the segment prototypes, the namespace).
nonisolated let justIntlFamilies: [JustFamily] = [
    justIntlCollatorFamily, justIntlDateTimeFormatFamily, justIntlDisplayNamesFamily, justIntlListFormatFamily,
    justIntlLocaleFamily, justIntlNumberFormatFamily, justIntlPluralRulesFamily, justIntlRelativeTimeFormatFamily,
    justIntlSegmenterFamily, justIntlSegmentsFamily, justIntlSegmentIteratorFamily, justIntlNamespaceFamily,
]

/// The lazy `Intl` entry's value: installs the Intl families into the current realm, returns the namespace (owned).
nonisolated func justIntlMaterialize(_ h: JustHeapPtr) -> JustValue {
    if let ns = justIntrinsicObject(h, .intlObject) { let v = JustValue.obj(ns); justDup(v); return v }
    var defs: [JustGlobalDef] = []
    withUnsafeMutablePointer(to: &defs) { dp in
        for f in justIntlFamilies { justInstallFamily(h, f, defs: dp) }
    }
    for d in defs { justFree(h, d.value) }
    let v = justIntrinsic(h, .intlObject)
    justDup(v)
    return v
}
