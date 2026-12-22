// IntlLocaleID.swift — BLT-33: UTS 35 unicode_locale_id parsing / canonicalisation, ResolveLocale with relevant
// extension keys, and the Intl.Locale data the binding layer (Builtins/Intl*.swift) reads. Engine-independent;
// Foundation allowed here (BLT-32 host rule).
//
// Behaviour target is jsc (ICU). The canonicaliser does the structural rules exactly (validation, casing, variant and
// extension ordering, `-u-` keyword ordering, `true` removal) and a SUBSET of CLDR's alias data (language / region /
// keyword-value aliases that jsc's probes showed): full CLDR alias data is not ported (IntlBuiltinTests known diffs).

import Foundation

/// A parsed, canonical unicode_locale_id.
nonisolated struct JustLocaleID: Equatable {
    var language = "und"
    var script: String? = nil
    var region: String? = nil
    var variants: [String] = []
    var attributes: [String] = []                    // -u- attributes
    var keywords: [(key: String, value: String)] = [] // -u- keywords, sorted by key; "" = true
    var others: [(singleton: Character, subtags: [String])] = []   // other extensions (t, a, ...), sorted
    var privateUse: [String] = []

    static func == (a: JustLocaleID, b: JustLocaleID) -> Bool { a.tag == b.tag }

    /// language[-script][-region][-variants]
    var baseName: String {
        var s = language
        if let x = script { s += "-" + x }
        if let r = region { s += "-" + r }
        for v in variants { s += "-" + v }
        return s
    }

    var tag: String {
        var s = baseName
        var exts: [(Character, String)] = others.map { ($0.singleton, $0.subtags.joined(separator: "-")) }
        if !attributes.isEmpty || !keywords.isEmpty {
            var u: [String] = attributes
            for k in keywords { u.append(k.key); if !k.value.isEmpty { u.append(k.value) } }
            exts.append(("u", u.joined(separator: "-")))
        }
        exts.sort { $0.0 < $1.0 }
        for e in exts { s += "-" + String(e.0) + "-" + e.1 }
        if !privateUse.isEmpty { s += "-x-" + privateUse.joined(separator: "-") }
        return s
    }

    func keyword(_ k: String) -> String? { keywords.first(where: { $0.key == k })?.value }

    mutating func setKeyword(_ k: String, _ v: String?) {
        keywords.removeAll { $0.key == k }
        if let v = v {
            keywords.append((k, v == "true" ? "" : v))
            keywords.sort { $0.key < $1.key }
        }
    }
}

nonisolated extension JustIntlLocale {

    private static func isAlpha(_ s: Substring) -> Bool { s.utf8.allSatisfy { ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A } }
    private static func isDigit(_ s: Substring) -> Bool { s.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }
    private static func isAlnum(_ s: Substring) -> Bool {
        s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || (($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A) }
    }
    static func isLanguageSubtag(_ s: Substring) -> Bool { (s.count >= 2 && s.count <= 3 || s.count >= 5 && s.count <= 8) && isAlpha(s) }
    static func isScriptSubtag(_ s: Substring) -> Bool { s.count == 4 && isAlpha(s) }
    static func isRegionSubtag(_ s: Substring) -> Bool { (s.count == 2 && isAlpha(s)) || (s.count == 3 && isDigit(s)) }
    static func isVariantSubtag(_ s: Substring) -> Bool {
        (s.count >= 5 && s.count <= 8 && isAlnum(s)) || (s.count == 4 && isDigit(s.prefix(1)) && isAlnum(s))
    }
    /// A Unicode `type` sequence (3-8 alphanum subtags joined by '-').
    static func isTypeSequence(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { $0.count >= 3 && $0.count <= 8 && isAlnum($0) }
    }

    // MARK: alias data (subset of CLDR supplemental/metadata.xml that jsc's answers exercise)

    static let languageAliases: [String: String] = [
        "iw": "he", "in": "id", "ji": "yi", "jw": "jv", "mo": "ro", "tl": "fil", "cmn": "zh", "sh": "sr-Latn",
        "aju": "jrb", "als": "sq", "arb": "ar", "ayr": "ay", "azj": "az", "bcc": "bal", "bcl": "bik", "bxk": "luy",
        "bxr": "bua", "cld": "syr", "cwd": "cr", "dgo": "doi", "dhd": "mwr", "dik": "din", "diq": "zza", "lbk": "bnc",
        "ekk": "et", "emk": "man", "esk": "ik", "fat": "ak", "fuc": "ff", "gaz": "om", "gbo": "grb", "gno": "gon",
        "gug": "gn", "gya": "gba", "hdn": "hai", "hea": "hmn", "ike": "iu", "kmr": "ku", "knc": "kr", "kng": "kg",
        "knn": "kok", "kpv": "kv", "lvs": "lv", "mhr": "chm", "mup": "raj", "khk": "mn", "npi": "ne", "ojg": "oj",
        "ory": "or", "pbu": "ps", "pes": "fa", "plt": "mg", "pnb": "lah", "quz": "qu", "rmy": "rom", "spy": "kln",
        "src": "sc", "swh": "sw", "ttq": "tmh", "tw": "ak", "umu": "del", "uzn": "uz", "xpe": "kpe", "xsl": "den",
        "ydd": "yi", "zai": "zap", "zsm": "ms", "zyb": "za", "him": "srx", "mnk": "man", "sgn-GR": "gss",
    ]
    static let regionAliases: [String: String] = [
        "DD": "DE", "BU": "MM", "FX": "FR", "TP": "TL", "YD": "YE", "ZR": "CD", "UK": "GB",
        "840": "US", "826": "GB", "276": "DE", "250": "FR", "392": "JP", "156": "CN", "124": "CA", "036": "AU",
        "380": "IT", "724": "ES", "076": "BR", "356": "IN", "643": "RU", "484": "MX", "410": "KR",
    ]
    /// `-u-` keyword value aliases (key, value) -> value.
    static let keywordValueAliases: [String: String] = [
        "ca:islamicc": "islamic-civil", "ca:ethiopic-amete-alem": "ethioaa", "ca:gregorian": "gregory",
        "ks:primary": "level1", "ks:secondary": "level2", "ks:tertiary": "level3", "ks:quarternary": "level4",
        "ks:quaternary": "level4", "ks:identical": "identic", "kv:space": "space", "ms:imperial": "uksystem",
        "co:dictionary": "dict", "co:gb2312han": "gb2312", "co:phonebook": "phonebk", "co:traditional": "trad",
        "nu:traditional": "traditio", "tz:est5edt": "est5edt",
    ]

    /// Parses `raw` as a unicode_locale_id (BCP 47 casing ignored). nil = ill-formed (jsc: "invalid language tag").
    static func parseLocaleID(_ raw: String) -> JustLocaleID? {
        if raw.isEmpty || !raw.utf8.allSatisfy({ $0 < 0x80 }) { return nil }
        let lower = raw.lowercased()
        let parts = lower.split(separator: "-", omittingEmptySubsequences: false)
        if parts.contains(where: { $0.isEmpty }) { return nil }
        var id = JustLocaleID()
        var i = 0
        guard isLanguageSubtag(parts[0]), parts[0] != "root" else { return nil }
        id.language = String(parts[0]); i = 1
        if i < parts.count, isScriptSubtag(parts[i]) {
            id.script = parts[i].prefix(1).uppercased() + parts[i].dropFirst(); i += 1
        }
        if i < parts.count, isRegionSubtag(parts[i]) { id.region = parts[i].uppercased(); i += 1 }
        while i < parts.count, isVariantSubtag(parts[i]) {
            let v = String(parts[i])
            if id.variants.contains(v) { return nil }
            id.variants.append(v); i += 1
        }
        var seen = Set<Character>()
        while i < parts.count {
            let p = parts[i]
            guard p.count == 1 else { return nil }
            let s = p.first!
            if seen.contains(s) { return nil }
            seen.insert(s)
            i += 1
            if s == "x" {
                guard i < parts.count else { return nil }
                while i < parts.count {
                    guard parts[i].count >= 1, parts[i].count <= 8, isAlnum(parts[i]) else { return nil }
                    id.privateUse.append(String(parts[i])); i += 1
                }
                break
            }
            var subs: [Substring] = []
            while i < parts.count, parts[i].count > 1 { subs.append(parts[i]); i += 1 }
            if subs.isEmpty { return nil }
            switch s {
            case "u":
                var j = 0
                while j < subs.count, subs[j].count >= 3 {
                    guard subs[j].count <= 8, isAlnum(subs[j]) else { return nil }
                    id.attributes.append(String(subs[j])); j += 1
                }
                var kws: [(String, String)] = []
                while j < subs.count {
                    let k = subs[j]
                    guard k.count == 2, isAlnum(k.prefix(1)), isAlpha(k.suffix(1)) else { return nil }
                    j += 1
                    var vals: [String] = []
                    while j < subs.count, subs[j].count >= 3 {
                        guard subs[j].count <= 8, isAlnum(subs[j]) else { return nil }
                        vals.append(String(subs[j])); j += 1
                    }
                    var v = vals.joined(separator: "-")
                    if v == "true" { v = "" }
                    if !kws.contains(where: { $0.0 == String(k) }) { kws.append((String(k), v)) }
                }
                id.keywords = kws.sorted { $0.0 < $1.0 }.map { (key: $0.0, value: $0.1) }
            case "t":
                // tlang (a unicode_language_id) then tfields (key = alpha digit, values 3-8 alnum)
                var j = 0
                if isLanguageSubtag(subs[0]) {
                    j = 1
                    if j < subs.count, isScriptSubtag(subs[j]) { j += 1 }
                    if j < subs.count, isRegionSubtag(subs[j]) { j += 1 }
                    while j < subs.count, isVariantSubtag(subs[j]) { j += 1 }
                }
                while j < subs.count {
                    let k = subs[j]
                    guard k.count == 2, isAlpha(k.prefix(1)), isDigit(k.suffix(1)) else { return nil }
                    j += 1
                    var n = 0
                    while j < subs.count, subs[j].count >= 3 {
                        guard subs[j].count <= 8, isAlnum(subs[j]) else { return nil }
                        j += 1; n += 1
                    }
                    if n == 0 { return nil }
                }
                id.others.append(("t", subs.map(String.init)))
            default:
                guard subs.allSatisfy({ $0.count >= 2 && $0.count <= 8 && isAlnum($0) }) else { return nil }
                id.others.append((s, subs.map(String.init)))
            }
        }
        id.variants.sort()
        id.attributes = Array(Set(id.attributes)).sorted()
        id.others.sort { $0.singleton < $1.singleton }
        applyAliases(&id)
        return id
    }

    /// CLDR alias substitution (the subset above).
    static func applyAliases(_ id: inout JustLocaleID) {
        if id.language == "sgn", let r = id.region, let a = languageAliases["sgn-" + r] { id.language = a; id.region = nil }
        if id.language == "art", id.variants == ["lojban"] { id.language = "jbo"; id.variants = [] }
        if let a = languageAliases[id.language] {
            let p = a.split(separator: "-")
            id.language = String(p[0])
            if p.count > 1, id.script == nil { id.script = String(p[1]) }
        } else if id.language.count == 3,
                  let two = Locale.LanguageCode(id.language).identifier(.alpha2), two.count == 2, two != id.language {
            id.language = two
        }
        if let r = id.region, let a = regionAliases[r] { id.region = a }
        if let i = id.variants.firstIndex(of: "posix") { id.variants.remove(at: i); if id.keyword("va") == nil { id.setKeyword("va", "posix") } }
        for (n, k) in id.keywords.enumerated() {
            if let a = keywordValueAliases[k.key + ":" + k.value] { id.keywords[n].value = a }
        }
    }

    /// CanonicalizeUnicodeLocaleId; nil = ill-formed.
    static func canonicalTag(_ raw: String) -> String? { parseLocaleID(raw)?.tag }

    /// CanonicalizeLocaleList's canonicalisation step (de-duplicated, order kept); RangeError on an ill-formed tag.
    static func canonicalTagList(_ tags: [String]) throws -> [String] {
        var out: [String] = []
        for raw in tags {
            guard let c = canonicalTag(raw) else { throw JustIntlError.range(JustIntlMsg.badTag(raw)) }
            if !out.contains(c) { out.append(c) }
        }
        return out
    }

    // MARK: availability (BestAvailableLocale over the system's ICU locale list)

    static let availableLowercased: Set<String> = {
        var s = Set<String>()
        for id in Locale.availableIdentifiers { s.insert(id.replacingOccurrences(of: "_", with: "-").lowercased()) }
        return s
    }()

    /// BestAvailableLocale: the longest available prefix of `base` (a tag without extensions), nil if none.
    static func bestAvailable(_ base: String) -> String? {
        var probe = base
        while true {
            if availableLowercased.contains(probe.lowercased()) { return probe }
            guard let dash = probe.lastIndex(of: "-") else { return nil }
            probe = String(probe[..<dash])
            if probe.count >= 2, probe[probe.index(before: probe.endIndex)] == "-" { probe.removeLast() }
        }
    }

    /// SupportedLocales (lookup and best fit give the same answer here): the requested tags with an available locale.
    static func supportedLocales(_ canonical: [String]) -> [String] {
        canonical.filter { t in parseLocaleID(t).map { bestAvailable(stripExtensions($0).baseName) != nil } ?? false }
    }

    static func stripExtensions(_ id: JustLocaleID) -> JustLocaleID {
        var b = id; b.attributes = []; b.keywords = []; b.others = []; b.privateUse = []; return b
    }

    // MARK: per-key supported values (ResolveLocale)

    static let calendars: [String] = [
        "bangla", "buddhist", "chinese", "coptic", "dangi", "ethioaa", "ethiopic", "gregory", "gujarati", "hebrew", "indian",
        "islamic", "islamic-civil", "islamic-rgsa", "islamic-tbla", "islamic-umalqura", "iso8601", "japanese", "kannada",
        "marathi", "odia", "persian", "roc", "tamil", "telugu", "vikram",
    ]
    static let collations: [String] = ["compat", "dict", "emoji", "eor", "phonebk", "phonetic", "pinyin", "searchjl",
                                       "stroke", "trad", "unihan", "zhuyin"]
    /// Collations ICU tailors per language (beyond emoji / eor, which every locale has), in ICU's order.
    static let languageCollations: [String: [String]] = [
        "de": ["phonebk"], "es": ["trad"], "zh": ["pinyin", "stroke", "unihan", "zhuyin"], "ja": ["unihan"],
        "ko": ["searchjl", "unihan"], "ar": ["compat"], "bn": ["trad"], "fi": ["trad"], "hi": ["trad"], "ln": ["phonetic"],
        "si": ["dict"], "sv": ["trad"], "vi": ["trad"], "kn": ["trad"], "dsb": ["phonebk"], "hsb": ["phonebk"],
    ]
    /// Numbering systems with decimal digits (ICU's non-algorithmic systems), sorted.
    static let numberingSystems: [String] = {
        let algorithmic: Set<String> = ["armn", "armnlow", "cyrl", "ethi", "geor", "grek", "greklow", "hanidays", "hans",
                                        "hansfin", "hant", "hantfin", "hebr", "jpan", "jpanfin", "jpanyear", "roman",
                                        "romanlow", "taml"]
        return Locale.NumberingSystem.availableNumberingSystems.map { $0.identifier }
            .filter { !algorithmic.contains($0) && !$0.hasPrefix("tithi") }.sorted()
    }()

    /// Whether `value` is a supported value of `key` for the locale `lang` (ResolveLocale's keyLocaleData).
    static func supportsKeyword(_ key: String, _ value: String, language lang: String) -> Bool {
        switch key {
        case "co": return value != "standard" && value != "search" && (["emoji", "eor"].contains(value) || (languageCollations[lang] ?? []).contains(value))
        case "kn": return value == "" || value == "false"
        case "kf": return ["upper", "lower", "false"].contains(value)
        case "nu": return numberingSystems.contains(value)
        case "ca": return calendars.contains(value)
        case "hc": return ["h11", "h12", "h23", "h24"].contains(value)
        default: return false
        }
    }
}

/// ResolveLocale's result: the resolved tag (`locale` in resolvedOptions) and the keyword values used.
nonisolated struct JustResolvedLocale {
    var locale: String
    var dataLocale: String                       // without extensions
    var keywords: [String: String]               // relevant key -> value ("" = true) taken from the tag or an option
}

nonisolated extension JustIntlHost {

    /// ResolveLocale (ECMA-402 9.2.7) over canonical requested tags. `relevant` = the constructor's relevant extension
    /// keys in ECMA order; `options[key]` (nil = absent) overrides a tag keyword (a differing option drops it from the tag).
    func resolveLocaleExt(_ requested: [String], relevant: [String], options: [String: String] = [:]) -> JustResolvedLocale {
        var found: JustLocaleID? = nil
        var dataLocale: String? = nil
        for t in requested {
            guard let id = JustIntlLocale.parseLocaleID(t) else { continue }
            if let b = JustIntlLocale.bestAvailable(JustIntlLocale.stripExtensions(id).baseName) { found = id; dataLocale = b; break }
        }
        let base = dataLocale ?? defaultLocale
        let lang = JustIntlLocale.language(base)
        var out = JustIntlLocale.parseLocaleID(base) ?? JustLocaleID()
        out = JustIntlLocale.stripExtensions(out)
        var kw: [String: String] = [:]
        for key in relevant {
            var value: String? = nil
            var inTag = false
            if let id = found, let v = id.keyword(key), JustIntlLocale.supportsKeyword(key, v, language: lang) {
                value = v; inTag = true
            }
            if let ov = options[key] {
                let norm = ov == "true" ? "" : ov
                if JustIntlLocale.supportsKeyword(key, norm, language: lang) || key == "kn" || key == "kf" || key == "hc" {
                    if norm != value { inTag = false }
                    value = norm
                }
            }
            if let v = value { kw[key] = v; if inTag { out.keywords.append((key, v)) } }
        }
        out.keywords.sort { $0.key < $1.key }
        // the resolved tag keeps the extension keys in the relevant order (jsc: ca, hc, nu; co, kf, kn)
        var tag = out.baseName
        if !out.keywords.isEmpty {
            let ordered = relevant.compactMap { k in out.keywords.first(where: { $0.key == k }) }
            tag += "-u-" + ordered.map { $0.value.isEmpty ? $0.key : $0.key + "-" + $0.value }.joined(separator: "-")
        }
        return JustResolvedLocale(locale: tag, dataLocale: base, keywords: kw)
    }

    // MARK: Intl.Locale data

    /// maximize (Add Likely Subtags) of the base name; extensions are kept by the caller.
    func maximize(_ id: JustLocaleID) -> JustLocaleID {
        var base = JustIntlLocale.stripExtensions(id)
        let src = base.language == "und" && base.script == nil && base.region == nil ? "en" : base.baseName
        let lang = Locale.Language(identifier: src)
        var r = id
        if let l = lang.languageCode?.identifier { r.language = l }
        if r.script == nil, let s = lang.script?.identifier { r.script = s }
        if r.region == nil, let g = lang.region?.identifier { r.region = g }
        if base.language == "und" { base.language = r.language }
        let full = Locale.Language(identifier: lang.maximalIdentifier)
        if let s = full.script?.identifier, id.script == nil { r.script = s }
        if let g = full.region?.identifier, id.region == nil { r.region = g }
        if let l = full.languageCode?.identifier, id.language == "und" { r.language = l }
        return r
    }

    /// minimize (Remove Likely Subtags, UTS #35 4.4): the shortest of language, language-region, language-script whose
    /// maximized form equals the maximized input; variants and extensions are kept.
    func minimize(_ id: JustLocaleID) -> JustLocaleID {
        var max = JustIntlLocale.stripExtensions(maximize(id))
        max.variants = []
        let key = { (x: JustLocaleID) in [x.language, x.script ?? "", x.region ?? ""] }
        let want = key(max)
        var trial = JustLocaleID()
        trial.language = max.language
        var trials = [trial]
        trial.region = max.region; trials.append(trial)
        trial.region = nil; trial.script = max.script; trials.append(trial)
        var r = id
        var pick = max
        for t in trials where key(JustIntlLocale.stripExtensions(maximize(t))) == want { pick = t; break }
        r.language = pick.language
        r.script = pick.script
        r.region = pick.region
        return r
    }

    func localeCalendars(_ id: JustLocaleID) -> [String] {
        if let ca = id.keyword("ca") { return [ca] }
        let l = locale(maximize(id).baseName)
        var out = ["gregory"]
        let pref: String
        switch l.calendar.identifier {
        case .japanese: pref = "japanese"
        case .buddhist: pref = "buddhist"
        case .persian: pref = "persian"
        case .islamicUmmAlQura: pref = "islamic-umalqura"
        case .republicOfChina: pref = "roc"
        default: pref = "gregory"
        }
        if pref != "gregory" { out = ["gregory", pref] }
        if JustIntlLocale.language(id.language) == "ja" { out = ["gregory", "japanese"] }
        return out
    }

    func localeCollations(_ id: JustLocaleID) -> [String] {
        if let co = id.keyword("co") { return [co] }
        return (JustIntlLocale.languageCollations[id.language] ?? []) + ["emoji", "eor"]
    }

    func localeHourCycles(_ id: JustLocaleID) -> [String] {
        if let hc = id.keyword("hc") { return [hc] }
        switch locale(maximize(id).baseName).hourCycle {
        case .zeroToEleven: return ["h11"]
        case .oneToTwelve: return ["h12"]
        case .zeroToTwentyThree: return ["h23"]
        case .oneToTwentyFour: return ["h24"]
        @unknown default: return ["h23"]
        }
    }

    func localeNumberingSystems(_ id: JustLocaleID) -> [String] {
        if let nu = id.keyword("nu") { return [nu] }
        return [locale(maximize(id).baseName).numberingSystem.identifier]
    }

    /// IANA zones of the locale's region (system tzdata zone.tab), sorted; nil without a region.
    func localeTimeZones(_ id: JustLocaleID) -> [String]? {
        guard let region = id.region else { return nil }
        if Self.zonesByRegion.isEmpty { return [] }
        return (Self.zonesByRegion[region] ?? []).sorted()
    }

    static let zonesByRegion: [String: [String]] = {
        var m: [String: [String]] = [:]
        guard let text = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return m }
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let c = line.split(separator: "\t")
            if c.count >= 3 { m[String(c[0]), default: []].append(String(c[2])) }
        }
        return m
    }()

    func localeTextDirectionRTL(_ id: JustLocaleID) -> Bool {
        Locale.Language(identifier: maximize(id).baseName).characterDirection == .rightToLeft
    }

    /// (firstDay 1 = Monday ... 7 = Sunday, weekend days) for getWeekInfo.
    func localeWeekInfo(_ id: JustLocaleID) -> (firstDay: Int, weekend: [Int]) {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale(maximize(id).baseName)
        var first = cal.firstWeekday == 1 ? 7 : cal.firstWeekday - 1
        if let fw = id.keyword("fw"), let i = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"].firstIndex(of: fw) { first = i + 1 }
        // weekend: the days `isDateInWeekend` reports over one known week (2024-01-01 is a Monday)
        var weekend: [Int] = []
        let monday = Date(timeIntervalSince1970: 1704067200 + 43200)
        var gc = Calendar(identifier: .gregorian)
        gc.locale = cal.locale; gc.timeZone = TimeZone(identifier: "UTC")!
        for d in 0..<7 where gc.isDateInWeekend(monday.addingTimeInterval(Double(d) * 86400)) { weekend.append(d + 1) }
        return (first, weekend)
    }

    // MARK: Intl.supportedValuesOf

    func supportedValues(_ key: String) -> [String]? {
        switch key {
        case "calendar": return JustIntlLocale.calendars
        case "collation": return JustIntlLocale.collations
        case "currency": return Array(Set(Locale.isoCurrencyCodes)).sorted()
        case "numberingSystem": return JustIntlLocale.numberingSystems
        case "timeZone": return TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") || $0 == "UTC" }.sorted()
        case "unit": return Self.sanctionedUnits.sorted()
        default: return nil
        }
    }

    // MARK: locale-sensitive case mapping (String.prototype.toLocale{Lower,Upper}Case)

    /// Languages whose case mapping differs from the root mapping (ICU's special casing: tr/az dotted i, lt soft-dotted
    /// i, el accent removal in upper case). Others use Just's own tables (D61).
    static let caseLanguages: Set<String> = ["tr", "az", "lt", "el"]

    func caseMap(_ s: String, language lang: String, upper: Bool) -> String {
        let l = locale(lang)
        return upper ? s.uppercased(with: l) : s.lowercased(with: l)
    }
}
