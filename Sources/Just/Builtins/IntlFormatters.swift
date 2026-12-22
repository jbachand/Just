// IntlFormatters.swift — BLT-33: Intl.Collator, Intl.NumberFormat, Intl.DateTimeFormat, Intl.PluralRules over the
// BLT-32 host. Constructors read options in ECMA-402 order; the locale is resolved with the constructor's relevant
// extension keys (`resolveLocaleExt`), the formatting spec by the host.

import Foundation

// MARK: - Collator (ECMA-402 §10)

/// InitializeCollator's reads and resolution (shared with String.prototype.localeCompare).
nonisolated func justIntlCollatorSetup(_ h: JustHeapPtr, _ localesV: JustValue, _ optionsV: JustValue, _ rec: JustIntlRecord) throws {
    let tags = try justIntlLocales(h, localesV)
    let o = try justIntlOptions(h, optionsV, strict: false)
    defer { justFree(h, o) }
    let usage = try justIntlOptString(h, o, "usage", ["sort", "search"]) ?? "sort"
    try justIntlLocaleMatcher(h, o)
    let collation = try justIntlOptString(h, o, "collation")
    if let c = collation, !justIntlIsTypeValue(c) { throw JustIntlError.range(JustIntlText.illFormed("collation", "collation")) }
    let numeric = try justIntlOptBool(h, o, "numeric")
    let caseFirst = try justIntlOptString(h, o, "caseFirst", ["upper", "lower", "false"])
    var extOpts: [String: String] = [:]
    if let c = collation { extOpts["co"] = c }
    if let n = numeric { extOpts["kn"] = n ? "true" : "false" }
    if let c = caseFirst { extOpts["kf"] = c }
    let host = justIntlHost()
    let r = host.resolveLocaleExt(tags, relevant: ["co", "kf", "kn"], options: extOpts)
    let sensitivity = try justIntlOptString(h, o, "sensitivity", ["base", "accent", "case", "variant"]) ?? "variant"
    let ignore = try justIntlOptBool(h, o, "ignorePunctuation")
    var s = JustCollatorSpec()
    s.locale = r.locale
    s.usage = usage
    s.sensitivity = sensitivity
    s.ignorePunctuation = ignore ?? (JustIntlLocale.language(r.dataLocale) == "th")
    if let kn = r.keywords["kn"] { s.numeric = kn != "false" }
    if let kf = r.keywords["kf"], ["upper", "lower", "false"].contains(kf) { s.caseFirst = kf }
    rec.collator = s
    rec.collation = r.keywords["co"] ?? "default"
}

nonisolated let justIntlCollatorCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let rec = JustIntlRecord(.collator)
    do { try justIntlCollatorSetup(h, justArg(argv, argc, 0), justArg(argv, argc, 1), rec) }
    catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlCollatorProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

nonisolated let justIntlCollatorCompareGetter: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .collator, "Intl.Collator.prototype.compare", "Collator") else { return JustValue.exception.bits }
    return justIntlBound(h, this, rec, justIntlBoundCompare, length: 2)
}

nonisolated let justIntlBoundCompare: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let obj = justData(callee, 0).pointee
    guard let rec = justIntlRecordIf(obj, .collator) else { return JustValue.undefined.bits }
    do {
        let a = try justIntlString(h, justArg(argv, argc, 0))
        let b = try justIntlString(h, justArg(argv, argc, 1))
        return JustValue.int(Int32(justIntlHost().collate(rec.collator, a, b))).bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlCollatorResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .collator, "Intl.Collator.prototype.resolvedOptions", "Collator") else { return JustValue.exception.bits }
    let s = rec.collator
    let o = justIntlObject(h)
    justIntlPut(h, o, "locale", justNewString(h, s.locale))
    justIntlPut(h, o, "usage", justNewString(h, s.usage))
    justIntlPut(h, o, "sensitivity", justNewString(h, s.sensitivity))
    justIntlPut(h, o, "ignorePunctuation", .bool(s.ignorePunctuation))
    justIntlPut(h, o, "collation", justNewString(h, rec.collation))
    justIntlPut(h, o, "numeric", .bool(s.numeric))
    justIntlPut(h, o, "caseFirst", justNewString(h, s.caseFirst))
    return o.bits
}

/// String.prototype.localeCompare(that, locales, options)
nonisolated let justStringLocaleCompare: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, "localeCompare")
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    do {
        let a = justStringCellToSwift(s.strPtr)
        let b = try justIntlString(h, justArg(argv, argc, 0))
        let rec = JustIntlRecord(.collator)
        try justIntlCollatorSetup(h, justArg(argv, argc, 1), justArg(argv, argc, 2), rec)
        return JustValue.int(Int32(justIntlHost().collate(rec.collator, a, b))).bits
    } catch { return justIntlFail(h, error) }
}

/// toLocaleLowerCase / toLocaleUpperCase with a locales argument (`s` borrowed).
nonisolated func justStringLocaleCase(_ h: JustHeapPtr, _ s: JustValue, _ locales: JustValue, upper: Bool) -> JustValue {
    do {
        let tags = try justIntlLocales(h, locales)
        let lang = JustIntlLocale.language(tags.first ?? justIntlHost().defaultLocale)
        if !JustIntlHost.caseLanguages.contains(lang) { return justStringCaseMap(h, s, upper: upper) }
        return justNewString(h, justIntlHost().caseMap(justStringCellToSwift(s.strPtr), language: lang, upper: upper))
    } catch { return JustValue(bits: justIntlFail(h, error)) }
}

// MARK: - NumberFormat (ECMA-402 §15)

nonisolated let justIntlNumberFormatCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let rec = JustIntlRecord(.numberFormat)
    do {
        let tags = try justIntlLocales(h, justArg(argv, argc, 0))
        guard let opts = justReadNumberFormatOptions(h, justArg(argv, argc, 1)) else { throw JustIntlThrown() }
        _ = try JustIntlHost.choice(opts, "localeMatcher", ["lookup", "best fit"])
        if let nu = opts.string("numberingSystem"), !justIntlIsTypeValue(nu) {
            throw JustIntlError.range(JustIntlText.illFormed("numberingSystem", "numbering system"))
        }
        let host = justIntlHost()
        var spec = try host.resolveNumberSpec(locales: tags, options: opts)
        var ext: [String: String] = [:]
        if let nu = opts.string("numberingSystem") { ext["nu"] = nu }
        spec.locale = host.resolveLocaleExt(tags, relevant: ["nu"], options: ext).locale
        rec.number = spec
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlNumberFormatProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

/// ToIntlMathematicalValue as text the host formats: BigInt -> exact digits, else a Number.
nonisolated enum JustIntlNumeric { case number(Double), digits(String) }

nonisolated func justIntlToNumeric(_ h: JustHeapPtr, _ v: JustValue) throws -> JustIntlNumeric {
    if v.isBigInt {
        let d = justBigIntToString(h, v, radix: 10)
        if d.isException { throw JustIntlThrown() }
        defer { justFree(h, d) }
        return .digits(justStringCellToSwift(d.strPtr))
    }
    let p = justToPrimitive(h, v, .number)
    if p.isException { throw JustIntlThrown() }
    defer { justFree(h, p) }
    if p.isBigInt { return try justIntlToNumeric(h, p) }
    guard let d = justToNumber(h, p) else { throw JustIntlThrown() }
    return .number(d)
}

nonisolated func justIntlFormatNumeric(_ spec: JustNumberSpec, _ x: JustIntlNumeric) -> String {
    switch x {
    case .number(let d): return justIntlHost().formatNumber(spec, d)
    case .digits(let s): return justIntlHost().formatDecimalString(spec, s)
    }
}

nonisolated let justIntlNumberFormatGetter: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .numberFormat, "Intl.NumberFormat.prototype.format", "NumberFormat") else { return JustValue.exception.bits }
    return justIntlBound(h, this, rec, justIntlBoundNumberFormat, length: 1)
}

nonisolated let justIntlBoundNumberFormat: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    guard let rec = justIntlRecordIf(justData(callee, 0).pointee, .numberFormat) else { return JustValue.undefined.bits }
    do { return justNewString(h, justIntlFormatNumeric(rec.number, try justIntlToNumeric(h, justArg(argv, argc, 0)))).bits }
    catch { return justIntlFail(h, error) }
}

nonisolated let justIntlNumberFormatToParts: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .numberFormat, "Intl.NumberFormat.prototype.formatToParts", "NumberFormat") else { return JustValue.exception.bits }
    do {
        let x = try justIntlToNumeric(h, justArg(argv, argc, 0))
        let d: Double
        switch x { case .number(let n): d = n; case .digits(let s): d = Double(s) ?? .nan }
        return justIntlParts(h, justIntlHost().numberParts(rec.number, d)).bits
    } catch { return justIntlFail(h, error) }
}

/// The two ends of formatRange (validated), or nil with the exception set.
nonisolated func justIntlRangeNumbers(_ h: JustHeapPtr, _ argv: UnsafeMutableRawPointer, _ argc: Int32) throws -> (Double, Double) {
    let a = justArg(argv, argc, 0), b = justArg(argv, argc, 1)
    if a.isUndefined || b.isUndefined { throw JustIntlError.type(JustIntlText.startOrEndUndefined) }
    func num(_ v: JustValue) throws -> Double {
        switch try justIntlToNumeric(h, v) { case .number(let d): return d; case .digits(let s): return Double(s) ?? .nan }
    }
    let x = try num(a), y = try num(b)
    if x.isNaN || y.isNaN { throw JustIntlError.range(JustIntlText.numbersOutOfRange) }
    return (x, y)
}

/// The separator between the two formatted ends ("–" between bare numbers, " – " when either has an affix).
nonisolated func justIntlRangeSeparator(_ a: String, _ b: String) -> String {
    func bare(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, let l = s.unicodeScalars.last else { return false }
        let first = CharacterSet.decimalDigits.contains(f) || f == "-" || f == "\u{2212}"
        return first && CharacterSet.decimalDigits.contains(l)
    }
    return bare(a) && bare(b) ? "–" : " – "
}

/// formatRange (magic 0) / formatRangeToParts (magic 1).
nonisolated let justIntlNumberFormatRange: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let toParts = justMagic(callee) == 1
    let name = toParts ? "Intl.NumberFormat.prototype.formatRangeToParts" : "Intl.NumberFormat.prototype.formatRange"
    guard let rec = justIntlThis(h, this, .numberFormat, name, "NumberFormat") else { return JustValue.exception.bits }
    do {
        let (x, y) = try justIntlRangeNumbers(h, argv, argc)
        let host = justIntlHost()
        let a = host.formatNumber(rec.number, x), b = host.formatNumber(rec.number, y)
        if !toParts {
            if a == b { return justNewString(h, "~" + a).bits }
            return justNewString(h, a + justIntlRangeSeparator(a, b) + b).bits
        }
        if a == b {
            let arr = justIntlParts(h, [("approximatelySign", "~")], source: "shared")
            return justIntlParts(h, host.numberParts(rec.number, x), source: "shared", into: arr).bits
        }
        let arr = justIntlParts(h, host.numberParts(rec.number, x), source: "startRange")
        _ = justIntlParts(h, [("literal", justIntlRangeSeparator(a, b))], source: "shared", into: arr)
        return justIntlParts(h, host.numberParts(rec.number, y), source: "endRange", into: arr).bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlNumberFormatResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .numberFormat, "Intl.NumberFormat.prototype.resolvedOptions", "NumberFormat") else { return JustValue.exception.bits }
    let o = justIntlObject(h)
    for (k, v) in justIntlHost().resolvedNumberOptions(rec.number) { justIntlPut(h, o, k, justIntlOptionValue(h, v)) }
    return o.bits
}

// MARK: - DateTimeFormat (ECMA-402 §11)

nonisolated func justIntlDateSpec(_ h: JustHeapPtr, locales: JustValue, options: JustValue,
                                  required: JustDateRequired, defaults: JustDateDefaults) throws -> JustDateSpec {
    let tags = try justIntlLocales(h, locales)
    guard let opts = justDateOptions(h, options) else { throw JustIntlThrown() }
    _ = try JustIntlHost.choice(opts, "localeMatcher", ["lookup", "best fit"])
    if let c = opts.string("calendar"), !justIntlIsTypeValue(c) { throw JustIntlError.range(JustIntlText.illFormed("calendar", "calendar")) }
    if let nu = opts.string("numberingSystem"), !justIntlIsTypeValue(nu) {
        throw JustIntlError.range(JustIntlText.illFormed("numberingSystem", "numbering system"))
    }
    let host = justIntlHost()
    var ext: [String: String] = [:]
    if let c = opts.string("calendar") { ext["ca"] = c }
    if let nu = opts.string("numberingSystem") { ext["nu"] = nu }
    if let hc = opts.string("hourCycle") { ext["hc"] = hc }
    var r = host.resolveLocaleExt(tags, relevant: ["ca", "hc", "nu"], options: ext)
    if opts.has("hour12") || opts.has("hourCycle") {      // hour12 / hourCycle replace the tag's hc
        var id = JustIntlLocale.parseLocaleID(r.locale) ?? JustLocaleID()
        if opts.has("hour12") || id.keyword("hc") != opts.string("hourCycle") { id.setKeyword("hc", nil) }
        r.locale = id.tag
    }
    var o2 = opts
    if !opts.has("hour12"), !opts.has("hourCycle"), let hc = r.keywords["hc"] { o2["hourCycle"] = .string(hc) }
    // Explicit options affect ICU formatting even when absent from the public resolved locale.
    var effective = JustIntlLocale.parseLocaleID(r.locale) ?? JustLocaleID()
    for key in ["ca", "nu"] { effective.setKeyword(key, r.keywords[key]) }
    var spec = try host.resolveDateSpec(locales: [effective.tag], options: o2, required: required, defaults: defaults)
    spec.reportedLocale = r.locale
    return spec
}

nonisolated let justIntlDateTimeFormatCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let rec = JustIntlRecord(.dateTimeFormat)
    do {
        rec.date = try justIntlDateSpec(h, locales: justArg(argv, argc, 0), options: justArg(argv, argc, 1),
                                       required: .any, defaults: .date)
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlDateTimeFormatProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

/// The time value of a DateTimeFormat argument (undefined = now), TimeClip'd. Throws RangeError when not finite.
nonisolated func justIntlDateValue(_ h: JustHeapPtr, _ v: JustValue, _ msg: String) throws -> Double {
    let d: Double
    if v.isUndefined { d = (Date().timeIntervalSince1970 * 1000).rounded(.down) }
    else { guard let n = justToNumber(h, v) else { throw JustIntlThrown() }; d = n }
    if !d.isFinite || abs(d) > 8.64e15 { throw JustIntlError.range(msg) }
    return d.rounded(.towardZero) + 0
}

nonisolated let justIntlDateTimeFormatGetter: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .dateTimeFormat, "Intl.DateTimeFormat.prototype.format", "DateTimeFormat") else { return JustValue.exception.bits }
    return justIntlBound(h, this, rec, justIntlBoundDateFormat, length: 1)
}

nonisolated let justIntlBoundDateFormat: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    guard let rec = justIntlRecordIf(justData(callee, 0).pointee, .dateTimeFormat) else { return JustValue.undefined.bits }
    do {
        let t = try justIntlDateValue(h, justArg(argv, argc, 0), JustIntlText.dateNotFinite)
        return justNewString(h, justIntlHost().formatDate(rec.date, t)).bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlDateTimeFormatToParts: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .dateTimeFormat, "Intl.DateTimeFormat.prototype.formatToParts", "DateTimeFormat") else { return JustValue.exception.bits }
    do {
        let t = try justIntlDateValue(h, justArg(argv, argc, 0), JustIntlText.dateNotFinite)
        return justIntlParts(h, justIntlHost().dateParts(rec.date, t)).bits
    } catch { return justIntlFail(h, error) }
}

/// Range parts: the parts common to both ends at the front / back are shared when the range text keeps them once.
nonisolated func justIntlDateRangeParts(_ spec: JustDateSpec, _ a: Double, _ b: Double) -> [(String, String, String)] {
    let host = justIntlHost()
    let p = host.dateParts(spec, a), q = host.dateParts(spec, b)
    let text = host.formatDateRange(spec, a, b)
    if host.formatDate(spec, a) == host.formatDate(spec, b) { return p.map { ($0.0, $0.1, "shared") } }
    var k = 0
    while k < p.count && k < q.count && p[k] == q[k] { k += 1 }
    var m = 0
    while m < p.count - k && m < q.count - k && p[p.count - 1 - m] == q[q.count - 1 - m] { m += 1 }
    for sep in [" – ", "–"] {
        for (kk, mm) in [(k, m), (0, 0)] {
            var out: [(String, String, String)] = []
            for x in p[0..<kk] { out.append((x.0, x.1, "shared")) }
            for x in p[kk..<(p.count - mm)] { out.append((x.0, x.1, "startRange")) }
            out.append(("literal", sep, "shared"))
            for x in q[kk..<(q.count - mm)] { out.append((x.0, x.1, "endRange")) }
            for x in p[(p.count - mm)...] { out.append((x.0, x.1, "shared")) }
            if out.map({ $0.1 }).joined() == text { return out }
        }
    }
    var out: [(String, String, String)] = p.map { ($0.0, $0.1, "startRange") }
    out.append(("literal", " – ", "shared"))
    out += q.map { ($0.0, $0.1, "endRange") }
    return out
}

/// formatRange (magic 0) / formatRangeToParts (magic 1).
nonisolated let justIntlDateTimeFormatRange: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let toParts = justMagic(callee) == 1
    let name = toParts ? "Intl.DateTimeFormat.prototype.formatRangeToParts" : "Intl.DateTimeFormat.prototype.formatRange"
    guard let rec = justIntlThis(h, this, .dateTimeFormat, name, "DateTimeFormat") else { return JustValue.exception.bits }
    do {
        let av = justArg(argv, argc, 0), bv = justArg(argv, argc, 1)
        if av.isUndefined || bv.isUndefined { throw JustIntlError.type(JustIntlText.startOrEndDateUndefined) }
        let a = try justIntlDateValue(h, av, JustIntlText.dateOutOfRange)
        let b = try justIntlDateValue(h, bv, JustIntlText.dateOutOfRange)
        if !toParts { return justNewString(h, justIntlHost().formatDateRange(rec.date, a, b)).bits }
        let parts = justIntlDateRangeParts(rec.date, a, b)
        let arr = justNewArray(h, capacity: parts.count)
        for (t, v, s) in parts { _ = justIntlParts(h, [(t, v)], source: s, into: arr) }
        return arr.bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlDateTimeFormatResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .dateTimeFormat, "Intl.DateTimeFormat.prototype.resolvedOptions", "DateTimeFormat") else { return JustValue.exception.bits }
    let o = justIntlObject(h)
    for (k, v) in justIntlHost().resolvedDateOptions(rec.date) {
        switch k {
        case "hour12": justIntlPut(h, o, k, .bool(v == "true"))
        case "fractionalSecondDigits": justIntlPut(h, o, k, justNumber(Double(v) ?? 0))
        default: justIntlPut(h, o, k, justNewString(h, v))
        }
    }
    return o.bits
}

// MARK: - PluralRules (ECMA-402 §17)

nonisolated let justIntlPluralRulesCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "PluralRules").bits }
    let rec = JustIntlRecord(.pluralRules)
    do {
        let tags = try justIntlLocales(h, justArg(argv, argc, 0))
        let o = try justIntlOptions(h, justArg(argv, argc, 1), strict: false)
        defer { justFree(h, o) }
        var opts = JustIntlOptions()
        try justIntlLocaleMatcher(h, o)
        if let t = try justIntlOptString(h, o, "type", ["cardinal", "ordinal"], either: false) { opts["type"] = .string(t) }
        if let n = try justIntlOptString(h, o, "notation") { opts["notation"] = .string(n) }
        for k in ["minimumIntegerDigits", "minimumFractionDigits", "maximumFractionDigits", "minimumSignificantDigits",
                  "maximumSignificantDigits", "roundingIncrement"] {
            if let d = try justIntlOptNumber(h, o, k) { opts[k] = .number(d) }
        }
        for k in ["roundingMode", "roundingPriority", "trailingZeroDisplay"] {
            if let s = try justIntlOptString(h, o, k) { opts[k] = .string(s) }
        }
        let host = justIntlHost()
        var p = try host.resolvePluralSpec(locales: tags, options: opts)
        p.locale = host.resolveLocaleExt(tags, relevant: []).locale
        rec.plural = p
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlPluralRulesProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

nonisolated let justIntlPluralRulesSelect: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .pluralRules, "Intl.PluralRules.prototype.select", "PluralRules") else { return JustValue.exception.bits }
    guard let d = justToNumber(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    return justNewString(h, justIntlHost().pluralSelect(rec.plural, d)).bits
}

nonisolated let justIntlPluralRulesSelectRange: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .pluralRules, "Intl.PluralRules.prototype.selectRange", "PluralRules") else { return JustValue.exception.bits }
    do {
        let (x, y) = try justIntlRangeNumbers(h, argv, argc)
        return justNewString(h, justIntlHost().pluralSelectRange(rec.plural, x, y)).bits
    } catch { return justIntlFail(h, error) }
}

nonisolated let justIntlPluralRulesResolved: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let rec = justIntlThis(h, this, .pluralRules, "Intl.PluralRules.prototype.resolvedOptions", "PluralRules") else { return JustValue.exception.bits }
    let p = rec.plural
    let o = justIntlObject(h)
    let base = justIntlHost().resolvedPluralOptions(p)
    for (k, v) in base.prefix(2) { justIntlPut(h, o, k, justIntlOptionValue(h, v)) }
    justIntlPut(h, o, "notation", justNewString(h, p.number.notation))
    for (k, v) in base.dropFirst(2) { justIntlPut(h, o, k, justIntlOptionValue(h, v)) }
    justIntlPut(h, o, "pluralCategories", justIntlStringArray(h, JustIntlHost.pluralCategories(locale: p.locale, type: p.type)))
    justIntlPut(h, o, "roundingIncrement", .int(1))
    justIntlPut(h, o, "roundingMode", justNewString(h, p.number.roundingMode))
    justIntlPut(h, o, "roundingPriority", justNewString(h, "auto"))
    justIntlPut(h, o, "trailingZeroDisplay", justNewString(h, "auto"))
    return o.bits
}

// MARK: - families

nonisolated let justIntlCollatorFamily = JustFamily(
    protoSlot: .intlCollatorProto, ctorSlot: .intlCollatorCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "Collator", len: 0, fn: justIntlCollatorCtor, flags: [.constructor]), globalName: nil,
    statics: justIntlStatics("Collator", 0, .intlCollatorProto),
    protoMembers: [
        .getter(.name("compare"), justIntlCollatorCompareGetter),
        .method(.name("resolvedOptions"), len: 0, justIntlCollatorResolved),
        .link(.name("constructor"), .intlCollatorCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.Collator"), attrs: [.c]),
    ], species: false)

nonisolated let justIntlNumberFormatFamily = JustFamily(
    protoSlot: .intlNumberFormatProto, ctorSlot: .intlNumberFormatCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "NumberFormat", len: 0, fn: justIntlNumberFormatCtor, flags: [.constructor]), globalName: nil,
    statics: justIntlStatics("NumberFormat", 0, .intlNumberFormatProto),
    protoMembers: [
        .getter(.name("format"), justIntlNumberFormatGetter),
        .method(.name("formatRange"), len: 2, justIntlNumberFormatRange, magic: 0),
        .method(.name("formatRangeToParts"), len: 2, justIntlNumberFormatRange, magic: 1),
        .method(.name("formatToParts"), len: 1, justIntlNumberFormatToParts),
        .method(.name("resolvedOptions"), len: 0, justIntlNumberFormatResolved),
        .link(.name("constructor"), .intlNumberFormatCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.NumberFormat"), attrs: [.c]),
    ], species: false)

nonisolated let justIntlDateTimeFormatFamily = JustFamily(
    protoSlot: .intlDateTimeFormatProto, ctorSlot: .intlDateTimeFormatCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "DateTimeFormat", len: 0, fn: justIntlDateTimeFormatCtor, flags: [.constructor]), globalName: nil,
    statics: justIntlStatics("DateTimeFormat", 0, .intlDateTimeFormatProto),
    protoMembers: [
        .getter(.name("format"), justIntlDateTimeFormatGetter),
        .method(.name("formatRange"), len: 2, justIntlDateTimeFormatRange, magic: 0),
        .method(.name("formatRangeToParts"), len: 2, justIntlDateTimeFormatRange, magic: 1),
        .method(.name("formatToParts"), len: 1, justIntlDateTimeFormatToParts),
        .method(.name("resolvedOptions"), len: 0, justIntlDateTimeFormatResolved),
        .link(.name("constructor"), .intlDateTimeFormatCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.DateTimeFormat"), attrs: [.c]),
    ], species: false)

nonisolated let justIntlPluralRulesFamily = JustFamily(
    protoSlot: .intlPluralRulesProto, ctorSlot: .intlPluralRulesCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "PluralRules", len: 0, fn: justIntlPluralRulesCtor, flags: [.constructor]), globalName: nil,
    statics: justIntlStatics("PluralRules", 0, .intlPluralRulesProto),
    protoMembers: [
        .method(.name("select"), len: 1, justIntlPluralRulesSelect),
        .method(.name("selectRange"), len: 2, justIntlPluralRulesSelectRange),
        .method(.name("resolvedOptions"), len: 0, justIntlPluralRulesResolved),
        .link(.name("constructor"), .intlPluralRulesCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("Intl.PluralRules"), attrs: [.c]),
    ], species: false)
