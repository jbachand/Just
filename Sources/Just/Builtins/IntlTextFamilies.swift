// IntlTextFamilies.swift — BLT-33: Intl.RelativeTimeFormat, Intl.ListFormat, Intl.Segmenter (+ %SegmentsPrototype%,
// %SegmentIteratorPrototype%), Intl.DisplayNames over the host in Intl/IntlText.swift.

import Foundation

/// The resolved locale of a constructor with no relevant keys other than `relevant`.
nonisolated func justIntlResolve(_ tags: [String], _ relevant: [String] = [], _ ext: [String: String] = [:]) -> JustResolvedLocale {
    justIntlHost().resolveLocaleExt(tags, relevant: relevant, options: ext)
}

// MARK: - RelativeTimeFormat (ECMA-402 §18)

nonisolated let justIntlRelativeTimeFormatCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "RelativeTimeFormat").bits }
    let rec = JustIntlRecord(.relativeTimeFormat)
    do {
        let tags = try justIntlLocales(h, justArg(argv, argc, 0))
        let o = try justIntlOptions(h, justArg(argv, argc, 1), strict: false)
        defer { justFree(h, o) }
        try justIntlLocaleMatcher(h, o)
        let nu = try justIntlOptString(h, o, "numberingSystem")
        if let n = nu, !justIntlIsTypeValue(n) { throw JustIntlError.range(JustIntlText.illFormed("numberingSystem", "numbering system")) }
        var ext: [String: String] = [:]
        if let n = nu { ext["nu"] = n }
        let r = justIntlResolve(tags, ["nu"], ext)
        var s = JustRelativeTimeSpec()
        s.locale = r.locale
        s.dataLocale = r.dataLocale
        s.numberingSystem = r.keywords["nu"] ?? "latn"
        s.style = try justIntlOptString(h, o, "style", ["long", "short", "narrow"]) ?? "long"
        s.numeric = try justIntlOptString(h, o, "numeric", ["always", "auto"]) ?? "always"
        rec.relative = s
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlRelativeTimeFormatProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

/// format (magic 0) / formatToParts (magic 1)
nonisolated let justIntlRelativeTimeFormatFormat: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let toParts = justMagic(callee) == 1
    let name = toParts ? "Intl.RelativeTimeFormat.prototype.formatToParts" : "Intl.RelativeTimeFormat.prototype.format"
    guard let rec = justIntlThis(h, this, .relativeTimeFormat, name, "RelativeTimeFormat") else { return JustValue.exception.bits }
    do {
        guard let value = justToNumber(h, justArg(argv, argc, 0)) else { throw JustIntlThrown() }
        let unitText = try justIntlString(h, justArg(argv, argc, 1))
        if !value.isFinite { throw JustIntlError.range(JustIntlText.numberNotFinite) }
        guard let unit = JustIntlHost.singularRelativeUnit(unitText) else { throw JustIntlError.range(JustIntlText.badUnit) }
        let parts = justIntlHost().relativeTimeParts(rec.relative, value, unit)
        if !toParts { return justNewString(h, parts.map { $0.1 }.joined()).bits }
        let arr = justNewArray(h, capacity: parts.count)
        for (t, v, u) in parts {
            let o = justIntlObject(h)
            justIntlPut(h, o, "type", justNewString(h, t))
            justIntlPut(h, o, "value", justNewString(h, v))
            if let u = u { justIntlPut(h, o, "unit", justNewString(h, u)) }
            _ = justArrayPush(h, arr.objPtr, o)
        }
        return arr.bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlRelativeTimeFormatResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .relativeTimeFormat, "Intl.RelativeTimeFormat.prototype.resolvedOptions", "RelativeTimeFormat") else { return JustValue.exception.bits }
    let s = rec.relative
    let o = justIntlObject(h)
    justIntlPut(h, o, "locale", justNewString(h, s.locale))
    justIntlPut(h, o, "style", justNewString(h, s.style))
    justIntlPut(h, o, "numeric", justNewString(h, s.numeric))
    justIntlPut(h, o, "numberingSystem", justNewString(h, s.numberingSystem))
    return o.bits
}

// MARK: - ListFormat (ECMA-402 §14)

nonisolated let justIntlListFormatCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "ListFormat").bits }
    let rec = JustIntlRecord(.listFormat)
    do {
        let tags = try justIntlLocales(h, justArg(argv, argc, 0))
        let o = try justIntlOptions(h, justArg(argv, argc, 1), strict: true)
        defer { justFree(h, o) }
        try justIntlLocaleMatcher(h, o)
        let r = justIntlResolve(tags)
        var s = JustListSpec()
        s.locale = r.locale
        s.dataLocale = r.dataLocale
        s.type = try justIntlOptString(h, o, "type", ["conjunction", "disjunction", "unit"]) ?? "conjunction"
        s.style = try justIntlOptString(h, o, "style", ["long", "short", "narrow"]) ?? "long"
        rec.list = s
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlListFormatProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

/// StringListFromIterable.
nonisolated func justIntlStringList(_ h: JustHeapPtr, _ v: JustValue) throws -> [String] {
    if v.isUndefined { return [] }
    if v.isNull { _ = justThrowNotAnObject(h, v); throw JustIntlThrown() }
    var out: [String] = []
    let ok: Bool = justColWithRecord(h) { p in
        guard justColGetIterator(h, v, p) else { return false }
        var x = JustValue.undefined
        while true {
            let r = justForOfStep(h, p, &x)
            if r < 0 { justColDropRecord(h, p); return false }
            if r == 0 { return true }
            guard x.isString else {
                justFree(h, x)
                _ = justThrow(h, .typeError, JustIntlText.listNonString)
                justIteratorCloseOnThrow(h, p)
                return false
            }
            out.append(justStringCellToSwift(x.strPtr))
            justFree(h, x)
        }
    }
    if !ok { throw JustIntlThrown() }
    return out
}

/// format (magic 0) / formatToParts (magic 1)
nonisolated let justIntlListFormatFormat: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let toParts = justMagic(callee) == 1
    let name = toParts ? "Intl.ListFormat.prototype.formatToParts" : "Intl.ListFormat.prototype.format"
    guard let rec = justIntlThis(h, this, .listFormat, name, "ListFormat") else { return JustValue.exception.bits }
    do {
        let items = try justIntlStringList(h, justArg(argv, argc, 0))
        let parts = justIntlHost().listParts(rec.list, items)
        if !toParts { return justNewString(h, parts.map { $0.1 }.joined()).bits }
        return justIntlParts(h, parts).bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlListFormatResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .listFormat, "Intl.ListFormat.prototype.resolvedOptions", "ListFormat") else { return JustValue.exception.bits }
    let o = justIntlObject(h)
    justIntlPut(h, o, "locale", justNewString(h, rec.list.locale))
    justIntlPut(h, o, "type", justNewString(h, rec.list.type))
    justIntlPut(h, o, "style", justNewString(h, rec.list.style))
    return o.bits
}

// MARK: - Segmenter (ECMA-402 §19)

nonisolated let justIntlSegmenterCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "Segmenter").bits }
    let rec = JustIntlRecord(.segmenter)
    do {
        let tags = try justIntlLocales(h, justArg(argv, argc, 0))
        let o = try justIntlOptions(h, justArg(argv, argc, 1), strict: true)
        defer { justFree(h, o) }
        try justIntlLocaleMatcher(h, o)
        let r = justIntlResolve(tags)
        rec.segLocale = r.locale
        rec.segDataLocale = r.dataLocale
        rec.granularity = try justIntlOptString(h, o, "granularity", ["grapheme", "word", "sentence"]) ?? "grapheme"
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlSegmenterProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

nonisolated let justIntlSegmenterSegment: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let seg = justIntlThis(h, this, .segmenter, "Intl.Segmenter.prototype.segment", "Segmenter") else { return JustValue.exception.bits }
    let s = justToString(h, justArg(argv, argc, 0))
    if s.isException { return s.bits }
    let rec = JustIntlRecord(.segments)
    rec.granularity = seg.granularity
    rec.segDataLocale = seg.segDataLocale
    rec.text = s
    let swift = justStringCellToSwift(s.strPtr)
    rec.units = Array(swift.utf16)
    rec.segs = justIntlHost().segments(swift, granularity: seg.granularity, dataLocale: seg.segDataLocale)
    let proto = justIntrinsic(h, .intlSegmentsProto)
    justDup(proto)
    return justNewIntlObject(h, proto: proto, rec).bits
}

nonisolated let justIntlSegmenterResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .segmenter, "Intl.Segmenter.prototype.resolvedOptions", "Segmenter") else { return JustValue.exception.bits }
    let o = justIntlObject(h)
    justIntlPut(h, o, "locale", justNewString(h, rec.segLocale))
    justIntlPut(h, o, "granularity", justNewString(h, rec.granularity))
    return o.bits
}

/// CreateSegmentDataObject.
nonisolated func justIntlSegmentData(_ h: JustHeapPtr, _ rec: JustIntlRecord, _ sg: JustSegment) -> JustValue {
    let o = justIntlObject(h)
    let piece = String(decoding: rec.units[sg.start..<sg.end], as: UTF16.self)
    justIntlPut(h, o, "segment", justNewString(h, piece))
    justIntlPut(h, o, "index", .int(Int32(sg.start)))
    justDup(rec.text)
    justIntlPut(h, o, "input", rec.text)
    if rec.granularity == "word" { justIntlPut(h, o, "isWordLike", .bool(sg.wordLike)) }
    return o
}

nonisolated let justIntlSegmentsContaining: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .segments, "%Segments.prototype%.containing", "Segments") else { return JustValue.exception.bits }
    guard let n = justToIntegerOrInfinity(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    if n < 0 || n >= Double(rec.units.count) { return JustValue.undefined.bits }
    let i = Int(n)
    guard let sg = rec.segs.first(where: { $0.start <= i && i < $0.end }) else { return JustValue.undefined.bits }
    return justIntlSegmentData(h, rec, sg).bits
}

nonisolated let justIntlSegmentsIterator: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .segments, "%Segments.prototype%[@@iterator]", "Segments") else { return JustValue.exception.bits }
    let it = JustIntlRecord(.segmentIterator)
    it.granularity = rec.granularity
    justDup(rec.text)
    it.text = rec.text
    it.units = rec.units
    it.segs = rec.segs
    let proto = justIntrinsic(h, .intlSegmentIteratorProto)
    justDup(proto)
    return justNewIntlObject(h, proto: proto, it).bits
}

nonisolated let justIntlSegmentIteratorNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let it = justIntlThis(h, this, .segmentIterator, "Intl.SegmentIterator.prototype.next", "SegmentIterator") else { return JustValue.exception.bits }
    if it.position >= it.segs.count { return justIterResult(h, .undefined, done: true).bits }
    let sg = it.segs[it.position]
    it.position += 1
    return justIterResult(h, justIntlSegmentData(h, it, sg), done: false).bits
}

// MARK: - DisplayNames (ECMA-402 §12)

nonisolated let justIntlDisplayNamesCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "DisplayNames").bits }
    let rec = JustIntlRecord(.displayNames)
    do {
        let tags = try justIntlLocales(h, justArg(argv, argc, 0))
        let o = try justIntlOptions(h, justArg(argv, argc, 1), strict: true)
        defer { justFree(h, o) }
        try justIntlLocaleMatcher(h, o)
        let r = justIntlResolve(tags)
        var s = JustDisplayNamesSpec()
        s.locale = r.locale
        s.dataLocale = r.dataLocale
        s.style = try justIntlOptString(h, o, "style", ["narrow", "short", "long"]) ?? "long"
        guard let type = try justIntlOptString(h, o, "type", ["language", "region", "script", "currency", "calendar", "dateTimeField"]) else {
            throw JustIntlError.type(JustIntlText.typeUndefined)
        }
        s.type = type
        s.fallback = try justIntlOptString(h, o, "fallback", ["code", "none"]) ?? "code"
        s.languageDisplay = try justIntlOptString(h, o, "languageDisplay", ["dialect", "standard"]) ?? "dialect"
        rec.names = s
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlDisplayNamesProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

/// The canonical code for DisplayNames.prototype.of, or a RangeError.
nonisolated func justIntlDisplayCode(_ type: String, _ code: String) throws -> String {
    let ascii = code.allSatisfy { $0.isASCII }
    let alpha = ascii && !code.isEmpty && code.allSatisfy { $0.isLetter }
    switch type {
    case "region":
        let digits = ascii && code.count == 3 && code.allSatisfy { $0.isNumber }
        guard (alpha && code.count == 2) || digits else { throw JustIntlError.range(JustIntlText.notRegion) }
        return code.uppercased()
    case "script":
        guard alpha && code.count == 4 else { throw JustIntlError.range(JustIntlText.notScript) }
        return code.prefix(1).uppercased() + code.dropFirst().lowercased()
    case "currency":
        guard alpha && code.count == 3 else { throw JustIntlError.range(JustIntlText.notCurrency) }
        return code.uppercased()
    case "calendar":
        guard justIntlIsTypeValue(code) else { throw JustIntlError.range(JustIntlText.notCalendar) }
        let c = code.lowercased()
        return c == "gregorian" ? "gregory" : c
    case "dateTimeField":
        let fields = ["era", "year", "quarter", "month", "weekOfYear", "weekday", "day", "dayPeriod", "hour", "minute",
                      "second", "timeZoneName"]
        guard fields.contains(code) else { throw JustIntlError.range(JustIntlText.notDateTimeField) }
        return code
    default:
        guard let id = JustIntlLocale.parseLocaleID(code), id.keywords.isEmpty, id.attributes.isEmpty, id.others.isEmpty,
              id.privateUse.isEmpty, !code.lowercased().hasPrefix("root"), !code.contains("_") else {
            throw JustIntlError.range(JustIntlText.notLanguage)
        }
        return id.tag
    }
}

nonisolated let justIntlDisplayNamesOf: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .displayNames, "Intl.DisplayNames.prototype.of", "DisplayNames") else { return JustValue.exception.bits }
    do {
        let code = try justIntlDisplayCode(rec.names.type, try justIntlString(h, justArg(argv, argc, 0)))
        if let name = justIntlHost().displayName(rec.names, code) { return justNewString(h, name).bits }
        return rec.names.fallback == "code" ? justNewString(h, code).bits : JustValue.undefined.bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlDisplayNamesResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .displayNames, "Intl.DisplayNames.prototype.resolvedOptions", "DisplayNames") else { return JustValue.exception.bits }
    let s = rec.names
    let o = justIntlObject(h)
    justIntlPut(h, o, "locale", justNewString(h, s.locale))
    justIntlPut(h, o, "style", justNewString(h, s.style))
    justIntlPut(h, o, "type", justNewString(h, s.type))
    justIntlPut(h, o, "fallback", justNewString(h, s.fallback))
    if s.type == "language" { justIntlPut(h, o, "languageDisplay", justNewString(h, s.languageDisplay)) }
    return o.bits
}

// MARK: - families

nonisolated let justIntlRelativeTimeFormatFamily = JustFamily(
    protoSlot: .intlRelativeTimeFormatProto, ctorSlot: .intlRelativeTimeFormatCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: nil, ctor: (name: "RelativeTimeFormat", len: 0, fn: justIntlRelativeTimeFormatCtor, flags: [.constructor]),
    globalName: nil, statics: justIntlStatics("RelativeTimeFormat", 0, .intlRelativeTimeFormatProto),
    protoMembers: [
        .method(.name("format"), len: 2, justIntlRelativeTimeFormatFormat, magic: 0),
        .method(.name("formatToParts"), len: 2, justIntlRelativeTimeFormatFormat, magic: 1),
        .method(.name("resolvedOptions"), len: 0, justIntlRelativeTimeFormatResolved),
        .link(.name("constructor"), .intlRelativeTimeFormatCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.RelativeTimeFormat"), attrs: [.c]),
    ], species: false)

nonisolated let justIntlListFormatFamily = JustFamily(
    protoSlot: .intlListFormatProto, ctorSlot: .intlListFormatCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "ListFormat", len: 0, fn: justIntlListFormatCtor, flags: [.constructor]), globalName: nil,
    statics: justIntlStatics("ListFormat", 0, .intlListFormatProto),
    protoMembers: [
        .method(.name("format"), len: 1, justIntlListFormatFormat, magic: 0),
        .method(.name("formatToParts"), len: 1, justIntlListFormatFormat, magic: 1),
        .method(.name("resolvedOptions"), len: 0, justIntlListFormatResolved),
        .link(.name("constructor"), .intlListFormatCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.ListFormat"), attrs: [.c]),
    ], species: false)

nonisolated let justIntlSegmenterFamily = JustFamily(
    protoSlot: .intlSegmenterProto, ctorSlot: .intlSegmenterCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "Segmenter", len: 0, fn: justIntlSegmenterCtor, flags: [.constructor]), globalName: nil,
    statics: justIntlStatics("Segmenter", 0, .intlSegmenterProto),
    protoMembers: [
        .method(.name("segment"), len: 1, justIntlSegmenterSegment),
        .method(.name("resolvedOptions"), len: 0, justIntlSegmenterResolved),
        .link(.name("constructor"), .intlSegmenterCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.Segmenter"), attrs: [.c]),
    ], species: false)

nonisolated let justIntlSegmentsFamily = JustFamily(
    protoSlot: .intlSegmentsProto, ctorSlot: nil, protoProto: .objectProto, ctorProto: .functionProto, instanceClass: nil,
    ctor: nil, globalName: nil, statics: [],
    protoMembers: [
        .method(.name("containing"), len: 1, justIntlSegmentsContaining),
        .method(.atom(JA.symIterator), len: 0, justIntlSegmentsIterator),
    ], species: false)

nonisolated let justIntlSegmentIteratorFamily = JustFamily(
    protoSlot: .intlSegmentIteratorProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto, instanceClass: nil,
    ctor: nil, globalName: nil, statics: [],
    protoMembers: [
        .method(.name("next"), len: 0, justIntlSegmentIteratorNext),
        .constant(.atom(JA.symToStringTag), .string("Segment String Iterator"), attrs: [.c]),
    ], species: false)

nonisolated let justIntlDisplayNamesFamily = JustFamily(
    protoSlot: .intlDisplayNamesProto, ctorSlot: .intlDisplayNamesCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "DisplayNames", len: 2, fn: justIntlDisplayNamesCtor, flags: [.constructor]), globalName: nil,
    statics: justIntlStatics("DisplayNames", 2, .intlDisplayNamesProto),
    protoMembers: [
        .method(.name("of"), len: 1, justIntlDisplayNamesOf),
        .method(.name("resolvedOptions"), len: 0, justIntlDisplayNamesResolved),
        .link(.name("constructor"), .intlDisplayNamesCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.DisplayNames"), attrs: [.c]),
    ], species: false)
