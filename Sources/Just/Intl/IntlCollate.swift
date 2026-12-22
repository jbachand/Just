// IntlCollate.swift — BLT-32: Intl.Collator and Intl.PluralRules cores.

import Foundation

nonisolated struct JustCollatorSpec {
    var locale: String = "en-US"
    var usage: String = "sort"
    var sensitivity: String = "variant"
    var ignorePunctuation = false
    var numeric = false
    var caseFirst = "false"
    var key: String {
        [locale, usage, sensitivity, ignorePunctuation ? "p" : "-", numeric ? "n" : "-", caseFirst].joined(separator: "|")
    }
}

nonisolated struct JustPluralSpec {
    var locale: String = "en-US"
    var type: String = "cardinal"
    var number = JustNumberSpec()
}

nonisolated extension JustIntlHost {

    static let tailoredPrimary: Set<String> = ["sv", "fi", "da", "nb", "no", "nn", "is", "tr", "pl", "cs", "sk", "hu",
                                               "et", "lv", "lt", "hr", "sl", "ro", "es", "az", "uk", "ru", "bg"]

    func resolveCollatorSpec(locales: [String], options o: JustIntlOptions) throws -> JustCollatorSpec {
        var spec = JustCollatorSpec()
        spec.locale = try resolveLocale(locales)
        spec.usage = try Self.choice(o, "usage", ["sort", "search"]) ?? "sort"
        // -u-kn / -u-kf extension keys seed numeric / caseFirst; explicit options win.
        if let kn = JustIntlLocale.unicodeKeyword(spec.locale, "kn") { spec.numeric = kn != "false" }
        if let kf = JustIntlLocale.unicodeKeyword(spec.locale, "kf"), ["upper", "lower", "false"].contains(kf) { spec.caseFirst = kf }
        spec.sensitivity = try Self.choice(o, "sensitivity", ["base", "accent", "case", "variant"]) ?? "variant"
        if let p = o.bool("ignorePunctuation") { spec.ignorePunctuation = p }
        if let n = o.bool("numeric") { spec.numeric = n }
        if let c = try Self.choice(o, "caseFirst", ["upper", "lower", "false"]) { spec.caseFirst = c }
        return spec
    }

    func resolvedCollatorOptions(_ s: JustCollatorSpec) -> [(String, JustIntlOption)] {
        [("locale", .string(s.locale)), ("usage", .string(s.usage)), ("sensitivity", .string(s.sensitivity)),
         ("ignorePunctuation", .bool(s.ignorePunctuation)), ("collation", .string("default")),
         ("numeric", .bool(s.numeric)), ("caseFirst", .string(s.caseFirst))]
    }

    /// Level-wise compare: base letters, then accents, then case. Each strength is applied
    /// explicitly so `.sort(collator.compare)` is stable and ICU-like ("a" < "b" < "B").
    /// Returns -1, 0 or 1.
    func collate(_ spec: JustCollatorSpec, _ a: String, _ b: String) -> Int {
        var x = a, y = b
        if spec.ignorePunctuation {
            let drop: (Character) -> Bool = { $0.isPunctuation || $0.isSymbol || $0.isWhitespace }
            x.removeAll(where: drop)
            y.removeAll(where: drop)
        }
        let loc = locale(spec.locale)

        // Languages whose accented letters are separate primary letters (sv "ä" > "z"): folding
        // diacritics at the base level would erase that tailoring, so only case is folded there.
        let lang = JustIntlLocale.language(spec.locale)
        var base: String.CompareOptions = Self.tailoredPrimary.contains(lang) ? [.caseInsensitive] : [.caseInsensitive, .diacriticInsensitive]
        if spec.numeric { base.insert(.numeric) }
        let r1 = x.compare(y, options: base, range: nil, locale: loc)
        if r1 != .orderedSame { return r1 == .orderedAscending ? -1 : 1 }
        if spec.sensitivity == "base" { return 0 }

        if spec.sensitivity == "accent" || spec.sensitivity == "variant" {
            var accentOpts: String.CompareOptions = [.caseInsensitive]
            if spec.numeric { accentOpts.insert(.numeric) }
            let r2 = x.compare(y, options: accentOpts, range: nil, locale: loc)
            if r2 != .orderedSame { return r2 == .orderedAscending ? -1 : 1 }
            // ICU orders "ß" after its expansion "ss" at the secondary level; Foundation ties them.
            let bx = x.filter { $0 == "ß" }.count, by = y.filter { $0 == "ß" }.count
            if bx != by { return bx > by ? 1 : -1 }
        }
        if spec.sensitivity == "accent" { return 0 }

        // Case level: lowercase sorts first unless caseFirst says otherwise.
        let ax = Array(x), ay = Array(y)
        let n = min(ax.count, ay.count)
        for i in 0..<n where ax[i] != ay[i] {
            let al = ax[i].isLowercase, bl = ay[i].isLowercase
            if al != bl {
                let lowerFirst = spec.caseFirst != "upper"
                if al { return lowerFirst ? -1 : 1 }
                return lowerFirst ? 1 : -1
            }
        }
        // "case" is base + case level only: a letter that differs by accent alone ties (jsc: 'a' vs 'á' is 0).
        if spec.sensitivity == "case" { return 0 }
        if ax.count != ay.count { return ax.count < ay.count ? -1 : 1 }
        if x == y { return 0 }
        return x < y ? -1 : 1
    }

    /// String.prototype.localeCompare(that, locales, options).
    func localeCompare(_ a: String, _ b: String, locales: [String], options: JustIntlOptions) throws -> Int {
        collate(try resolveCollatorSpec(locales: locales, options: options), a, b)
    }

    // MARK: PluralRules

    func resolvePluralSpec(locales: [String], options o: JustIntlOptions) throws -> JustPluralSpec {
        var p = JustPluralSpec()
        p.locale = try resolveLocale(locales)
        p.type = try Self.choice(o, "type", ["cardinal", "ordinal"], either: false) ?? "cardinal"
        var no = o
        for k in ["style", "currency", "unit", "notation", "signDisplay", "useGrouping"] { no.values[k] = nil }
        p.number = try resolveNumberSpec(locales: [p.locale], options: no)
        return p
    }

    func resolvedPluralOptions(_ p: JustPluralSpec) -> [(String, JustIntlOption)] {
        var r: [(String, JustIntlOption)] = [("locale", .string(p.locale)), ("type", .string(p.type))]
        r.append(("minimumIntegerDigits", .number(Double(p.number.minInt))))
        if let mn = p.number.minSig, let mx = p.number.maxSig {
            r.append(("minimumSignificantDigits", .number(Double(mn))))
            r.append(("maximumSignificantDigits", .number(Double(mx))))
        } else {
            r.append(("minimumFractionDigits", .number(Double(p.number.minFrac))))
            r.append(("maximumFractionDigits", .number(Double(p.number.maxFrac))))
        }
        return r
    }

    /// PluralRules.prototype.select: format the number with the spec's digits, then apply CLDR.
    func pluralSelect(_ p: JustPluralSpec, _ value: Double) -> String {
        if !value.isFinite { return "other" }
        var s = p.number; s.useGrouping = "false"
        let f = numberFormatter(s, grouping: false)
        let text = f.string(from: NSNumber(value: abs(value))) ?? ""
        let sym = f.decimalSeparator ?? "."
        var intPart = text, frac = ""
        if let r = text.range(of: sym) { intPart = String(text[..<r.lowerBound]); frac = String(text[r.upperBound...]) }
        let i = Double(intPart.filter { $0.isASCII && $0.isNumber }) ?? 0
        let v = frac.count
        let fr = Int(frac.filter { $0.isASCII && $0.isNumber }) ?? 0
        return Self.pluralCategory(locale: p.locale, type: p.type, i: i, v: v, f: fr)
    }

    /// CLDR plural operands: i integer digits, v visible fraction digit count, f fraction digits.
    static func pluralCategory(locale tag: String, type: String, i: Double, v: Int, f: Int) -> String {
        let lang = JustIntlLocale.language(tag)
        let iInt = Int(i.truncatingRemainder(dividingBy: 1e15))
        let mod10 = iInt % 10, mod100 = iInt % 100
        let n = i + (v == 0 ? 0 : (Double("0." + String(repeating: "0", count: max(0, v - String(f).count)) + String(f)) ?? 0))

        if type == "ordinal" {
            if v != 0 { return "other" }
            switch lang {
            case "en":
                if mod10 == 1 && mod100 != 11 { return "one" }
                if mod10 == 2 && mod100 != 12 { return "two" }
                if mod10 == 3 && mod100 != 13 { return "few" }
                return "other"
            case "fr", "ro": return n == 1 ? "one" : "other"
            case "hi": return n == 1 ? "one" : (n == 2 || n == 3) ? "two" : n == 4 ? "few" : n == 6 ? "many" : "other"
            case "it": return [11, 8, 80, 800].contains(iInt) ? "many" : "other"
            case "sv": return (mod10 == 1 || mod10 == 2) && mod100 != 11 && mod100 != 12 ? "one" : "other"
            default: return "other"
            }
        }

        switch lang {
        case "en", "de", "nl", "sv", "nb", "no", "fi", "ca", "gl", "et", "ur", "sw", "yi":
            return (i == 1 && v == 0) ? "one" : "other"
        case "da":
            return (n == 1 || (v != 0 && (i == 0 || i == 1))) ? "one" : "other"
        case "es", "it":
            if n == 1 { return "one" }
            if i != 0 && iInt % 1_000_000 == 0 && v == 0 { return "many" }
            return "other"
        case "el", "hu", "tr", "bg", "eu", "ka", "kk", "ky", "mn", "ne", "sq", "ta", "te", "az", "uz":
            return n == 1 ? "one" : "other"
        case "pt", "fr":
            if i == 0 || i == 1 { return "one" }
            if i != 0 && iInt % 1_000_000 == 0 && v == 0 { return "many" }
            return "other"
        case "hi", "bn", "fa", "gu", "kn", "zu", "am":
            return (i == 0 || n == 1) ? "one" : "other"
        case "he":
            if (i == 1 && v == 0) || (i == 0 && v != 0) { return "one" }
            if i == 2 && v == 0 { return "two" }
            return "other"
        case "ru", "uk":
            if v == 0 && mod10 == 1 && mod100 != 11 { return "one" }
            if v == 0 && (2...4).contains(mod10) && !(12...14).contains(mod100) { return "few" }
            if v == 0 && (mod10 == 0 || (5...9).contains(mod10) || (11...14).contains(mod100)) { return "many" }
            return "other"
        case "pl":
            if v == 0 && iInt == 1 { return "one" }
            if v == 0 && (2...4).contains(mod10) && !(12...14).contains(mod100) { return "few" }
            if v == 0 && ((iInt != 1 && (0...1).contains(mod10)) || (5...9).contains(mod10) || (12...14).contains(mod100)) { return "many" }
            return "other"
        case "cs", "sk":
            if i == 1 && v == 0 { return "one" }
            if (2...4).contains(iInt) && v == 0 { return "few" }
            if v != 0 { return "many" }
            return "other"
        case "ro":
            if i == 1 && v == 0 { return "one" }
            if v != 0 || n == 0 || (n != 1 && (1...19).contains(iInt % 100)) { return "few" }
            return "other"
        case "ar":
            if n == 0 { return "zero" }
            if n == 1 { return "one" }
            if n == 2 { return "two" }
            if (3...10).contains(mod100) { return "few" }
            if (11...99).contains(mod100) { return "many" }
            return "other"
        case "ja", "zh", "ko", "th", "vi", "id", "ms", "lo", "my", "km":
            return "other"
        default:
            return (i == 1 && v == 0) ? "one" : "other"
        }
    }

    /// resolvedOptions().pluralCategories, in CLDR order (zero, one, two, few, many, other) as jsc lists them.
    static func pluralCategories(locale tag: String, type: String) -> [String] {
        let order = ["zero", "one", "two", "few", "many", "other"]
        return unorderedPluralCategories(locale: tag, type: type).sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }
    }

    private static func unorderedPluralCategories(locale tag: String, type: String) -> [String] {
        let lang = JustIntlLocale.language(tag)
        if type == "ordinal" {
            switch lang {
            case "en": return ["few", "one", "two", "other"]
            case "fr", "sv", "ro": return ["one", "other"]
            case "hi": return ["few", "many", "one", "two", "other"]
            case "it": return ["many", "other"]
            default: return ["other"]
            }
        }
        switch lang {
        case "ja", "zh", "ko", "th", "vi", "id", "ms", "lo", "my", "km": return ["other"]
        case "ru", "uk", "pl", "cs", "sk": return ["few", "many", "one", "other"]
        case "ro": return ["few", "one", "other"]
        case "ar": return ["few", "many", "one", "two", "zero", "other"]
        case "he": return ["one", "two", "other"]
        case "es", "pt", "fr", "it": return ["many", "one", "other"]
        default: return ["one", "other"]
        }
    }

    /// selectRange: CLDR plural ranges. Every English range is "other" (one+other, other+one, other+other); elsewhere
    /// the end's category, which is what CLDR lists for the locales covered here.
    func pluralSelectRange(_ spec: JustPluralSpec, _ x: Double, _ y: Double) -> String {
        if JustIntlLocale.language(spec.locale) == "en" { return "other" }
        return pluralSelect(spec, y)
    }
}
