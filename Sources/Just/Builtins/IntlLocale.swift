// IntlLocale.swift — BLT-33: Intl.Locale (ECMA-402 §14 + Intl Locale Info) over JustLocaleID (Intl/IntlLocaleID.swift).

import Foundation

/// The relevant keyword options in the order the constructor reads them: (option, key, allowed values).
nonisolated let justIntlLocaleKeywordOptions: [(String, String, [String]?)] = [
    ("calendar", "ca", nil), ("collation", "co", nil), ("firstDayOfWeek", "fw", nil),
    ("hourCycle", "hc", ["h11", "h12", "h23", "h24"]), ("caseFirst", "kf", ["upper", "lower", "false"]),
    ("numeric", "kn", nil), ("numberingSystem", "nu", nil),
]

/// WeekdayToString: "0".."7" -> sun..sun; anything else unchanged.
nonisolated func justIntlWeekdayToString(_ s: String) -> String {
    let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    if s.count == 1, let d = Int(s), d >= 0, d <= 7 { return days[d] }
    return s
}

nonisolated let justIntlLocaleCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "Locale").bits }
    let rec = JustIntlRecord(.locale)
    do {
        let tv = justArg(argv, argc, 0)
        guard tv.isString || tv.isObj else { throw JustIntlError.type(JustIntlText.localeFirstArg) }
        let raw: String
        if let r = justIntlRecordIf(tv, .locale) { raw = r.localeID.tag } else { raw = try justIntlString(h, tv) }
        let o = try justIntlOptions(h, justArg(argv, argc, 1), strict: false)
        defer { justFree(h, o) }
        // ApplyOptionsToTag
        guard var id = JustIntlLocale.parseLocaleID(raw) else { throw JustIntlError.range(JustIntlText.localeInvalidTag) }
        let language = try justIntlOptString(h, o, "language")
        if let l = language, !JustIntlLocale.isLanguageSubtag(Substring(l)) || l.lowercased() == "root" {
            throw JustIntlError.range(JustIntlText.illFormed("language", "language"))
        }
        let script = try justIntlOptString(h, o, "script")
        if let s = script, !JustIntlLocale.isScriptSubtag(Substring(s)) { throw JustIntlError.range(JustIntlText.illFormed("script", "script")) }
        let region = try justIntlOptString(h, o, "region")
        if let r = region, !JustIntlLocale.isRegionSubtag(Substring(r)) { throw JustIntlError.range(JustIntlText.illFormed("region", "region")) }
        if let l = language { id.language = l.lowercased() }
        if let s = script { id.script = s.prefix(1).uppercased() + s.dropFirst().lowercased() }
        if let r = region { id.region = r.uppercased() }
        // the keyword options
        for (name, key, allowed) in justIntlLocaleKeywordOptions {
            var value: String?
            if name == "numeric" {
                if let b = try justIntlOptBool(h, o, name) { value = b ? "true" : "false" }
            } else {
                value = try justIntlOptString(h, o, name, allowed, either: name != "hourCycle")
                if name == "firstDayOfWeek", let v = value { value = justIntlWeekdayToString(v) }
                if allowed == nil, let v = value, !justIntlIsTypeValue(v) {
                    let what = name == "numberingSystem" ? "numbering system" : name
                    throw JustIntlError.range(JustIntlText.illFormed(name, what))
                }
            }
            if let v = value { id.setKeyword(key, v.lowercased()) }
        }
        rec.localeID = JustIntlLocale.parseLocaleID(id.tag) ?? id
    } catch { return justIntlFail(h, error) }
    let proto = justIntlProto(h, this, argc, callee, .intlLocaleProto)
    if proto.isException { return proto.bits }
    return justNewIntlObject(h, proto: proto, rec).bits
}

/// A new Intl.Locale (with %Intl.Locale.prototype%) for `id`.
nonisolated func justIntlNewLocale(_ h: JustHeapPtr, _ id: JustLocaleID) -> JustValue {
    let rec = JustIntlRecord(.locale)
    rec.localeID = id
    let proto = justIntrinsic(h, .intlLocaleProto)
    justDup(proto)
    return justNewIntlObject(h, proto: proto, rec)
}

nonisolated let justIntlLocaleMethodNames = [
    "Intl.Locale.prototype.maximize", "Intl.Locale.prototype.minimize", "Intl.Locale.prototype.toString",
    "Intl.Locale.prototype.getCalendars", "Intl.Locale.prototype.getCollations", "Intl.Locale.prototype.getHourCycles",
    "Intl.Locale.prototype.getNumberingSystems", "Intl.Locale.prototype.getTimeZones", "Intl.Locale.prototype.getTextInfo",
    "Intl.Locale.prototype.getWeekInfo",
]

/// The ten prototype methods (magic = index into justIntlLocaleMethodNames).
nonisolated let justIntlLocaleMethod: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let m = Int(justMagic(callee))
    guard let rec = justIntlThis(h, this, .locale, justIntlLocaleMethodNames[m], "Locale") else { return JustValue.exception.bits }
    let id = rec.localeID
    let host = justIntlHost()
    switch m {
    case 0: return justIntlNewLocale(h, host.maximize(id)).bits
    case 1: return justIntlNewLocale(h, host.minimize(id)).bits
    case 2: return justNewString(h, id.tag).bits
    case 3: return justIntlStringArray(h, host.localeCalendars(id)).bits
    case 4: return justIntlStringArray(h, host.localeCollations(id)).bits
    case 5: return justIntlStringArray(h, host.localeHourCycles(id)).bits
    case 6: return justIntlStringArray(h, host.localeNumberingSystems(id)).bits
    case 7:
        guard let z = host.localeTimeZones(id) else { return JustValue.undefined.bits }
        return justIntlStringArray(h, z).bits
    case 8:
        let o = justIntlObject(h)
        justIntlPut(h, o, "direction", justNewString(h, host.localeTextDirectionRTL(id) ? "rtl" : "ltr"))
        return o.bits
    default:
        let w = host.localeWeekInfo(id)
        let o = justIntlObject(h)
        justIntlPut(h, o, "firstDay", .int(Int32(w.firstDay)))
        let a = justNewArray(h, capacity: w.weekend.count)
        for d in w.weekend { _ = justArrayPush(h, a.objPtr, .int(Int32(d))) }
        justIntlPut(h, o, "weekend", a)
        return o.bits
    }
}

nonisolated let justIntlLocaleGetterNames = [
    "baseName", "calendar", "caseFirst", "collation", "firstDayOfWeek", "hourCycle", "numeric", "numberingSystem",
    "language", "script", "region", "variants",
]

/// The twelve accessors (magic = index into justIntlLocaleGetterNames).
nonisolated let justIntlLocaleGetter: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let m = Int(justMagic(callee))
    guard let rec = justIntlThis(h, this, .locale, "Intl.Locale.prototype." + justIntlLocaleGetterNames[m], "Locale") else {
        return JustValue.exception.bits
    }
    let id = rec.localeID
    func str(_ s: String?) -> UInt64 { s.map { justNewString(h, $0).bits } ?? JustValue.undefined.bits }
    switch m {
    case 0: return str(id.baseName)
    case 1: return str(id.keyword("ca"))
    case 2: return str(id.keyword("kf"))
    case 3: return str(id.keyword("co"))
    case 4: return str(id.keyword("fw"))
    case 5: return str(id.keyword("hc"))
    case 6:
        guard let kn = id.keyword("kn") else { return JustValue.bool(false).bits }
        return JustValue.bool(kn.isEmpty || kn == "true").bits
    case 7: return str(id.keyword("nu"))
    case 8: return str(id.language)
    case 9: return str(id.script)
    case 10: return str(id.region)
    default: return str(id.variants.isEmpty ? nil : id.variants.joined(separator: "-"))
    }
}

nonisolated let justIntlLocaleFamily: JustFamily = {
    var proto: [JustMember] = [
        .method(.name("maximize"), len: 0, justIntlLocaleMethod, magic: 0),
        .method(.name("minimize"), len: 0, justIntlLocaleMethod, magic: 1),
        .method(.name("toString"), len: 0, justIntlLocaleMethod, magic: 2),
        .method(.name("getCalendars"), len: 0, justIntlLocaleMethod, magic: 3),
        .method(.name("getCollations"), len: 0, justIntlLocaleMethod, magic: 4),
        .method(.name("getHourCycles"), len: 0, justIntlLocaleMethod, magic: 5),
        .method(.name("getNumberingSystems"), len: 0, justIntlLocaleMethod, magic: 6),
        .method(.name("getTimeZones"), len: 0, justIntlLocaleMethod, magic: 7),
        .method(.name("getTextInfo"), len: 0, justIntlLocaleMethod, magic: 8),
        .method(.name("getWeekInfo"), len: 0, justIntlLocaleMethod, magic: 9),
    ]
    let getters: [StaticString] = ["baseName", "calendar", "caseFirst", "collation", "firstDayOfWeek", "hourCycle",
                                   "numeric", "numberingSystem", "language", "script", "region", "variants"]
    for (i, g) in getters.enumerated() { proto.append(.getter(.name(g), justIntlLocaleGetter, magic: Int16(i))) }
    proto.append(.link(.name("constructor"), .intlLocaleCtor, attrs: [.w, .c]))
    proto.append(.constant(.atom(JA.symToStringTag), .string("Intl.Locale"), attrs: [.c]))
    return JustFamily(
        protoSlot: .intlLocaleProto, ctorSlot: .intlLocaleCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
        ctor: (name: "Locale", len: 1, fn: justIntlLocaleCtor, flags: [.constructor]), globalName: nil,
        statics: justIntlStatics("Locale", 1, .intlLocaleProto, supported: false), protoMembers: proto, species: false)
}()
