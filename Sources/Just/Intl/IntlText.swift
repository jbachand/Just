// IntlText.swift — BLT-33: Foundation formatting for Intl.RelativeTimeFormat, Intl.ListFormat, Intl.DisplayNames and
// Intl.Segmenter. Engine-independent; the binding layer is Builtins/Intl*.swift.
// APIs: RelativeDateTimeFormatter, ListFormatter, Locale display names, CFStringTokenizer, NSString enumeration.
// Where Foundation has no API, English CLDR patterns are used for English locales only; other locales are listed as
// known diffs in IntlBuiltinTests.

import Foundation

// MARK: - RelativeTimeFormat

nonisolated struct JustRelativeTimeSpec {
    var locale = "en-US"
    var dataLocale = "en-US"
    var style = "long"
    var numeric = "always"
    var numberingSystem = "latn"
}

nonisolated extension JustIntlHost {

    static func singularRelativeUnit(_ u: String) -> String? {
        switch u {
        case "second", "seconds": return "second"
        case "minute", "minutes": return "minute"
        case "hour", "hours": return "hour"
        case "day", "days": return "day"
        case "week", "weeks": return "week"
        case "month", "months": return "month"
        case "quarter", "quarters": return "quarter"
        case "year", "years": return "year"
        default: return nil
        }
    }

    func relativeFormatter(_ spec: JustRelativeTimeSpec, named: Bool) -> RelativeDateTimeFormatter {
        let f = RelativeDateTimeFormatter()
        f.locale = locale(spec.dataLocale)
        switch spec.style {
        case "long": f.unitsStyle = .full
        case "short": f.unitsStyle = .short
        default: f.unitsStyle = .abbreviated
        }
        f.dateTimeStyle = named ? .named : .numeric
        return f
    }

    static func relativeComponents(_ unit: String, _ n: Int) -> DateComponents {
        var c = DateComponents()
        switch unit {
        case "second": c.second = n
        case "minute": c.minute = n
        case "hour": c.hour = n
        case "day": c.day = n
        case "week": c.weekOfMonth = n
        case "month": c.month = n
        default: c.year = n
        }
        return c
    }

    /// English quarter text with "\u{1}" where the number goes (or the named form when `named` is set).
    static func englishQuarter(_ style: String, past: Bool, plural: Bool, named: Int?) -> String {
        if let n = named { return n < 0 ? "last quarter" : (n == 0 ? "this quarter" : "next quarter") }
        let unit: String
        switch style {
        case "long": unit = plural ? " quarters" : " quarter"
        case "short": unit = plural ? " qtrs." : " qtr."
        default: unit = "q"
        }
        return past ? "\u{1}" + unit + " ago" : "in \u{1}" + unit
    }

    /// The decimal text Foundation writes for integer `n` in the locale (to find it inside a formatted phrase).
    func plainIntegerText(_ dataLocale: String, _ n: Int) -> String {
        let f = NumberFormatter()
        f.locale = locale(dataLocale)
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    /// FormatRelativeTimeToParts. Each part is (type, value, unit-or-nil). `value` is finite, `unit` singular.
    func relativeTimeParts(_ spec: JustRelativeTimeSpec, _ value: Double, _ unit: String) -> [(String, String, String?)] {
        let past = value < 0 || (value == 0 && value.sign == .minus)
        let mag = abs(value)
        let isInt = mag == mag.rounded(.towardZero) && mag < 1e9
        let english = JustIntlLocale.language(spec.dataLocale) == "en"
        if spec.numeric == "auto" && isInt && mag <= 2 && !(value == 0 && past) {
            let n = Int(value)
            if unit == "quarter" {
                if english && mag <= 1 {
                    return [("literal", Self.englishQuarter(spec.style, past: past, plural: false, named: n), nil)]
                }
            } else {
                let s = relativeFormatter(spec, named: true).localizedString(from: Self.relativeComponents(unit, n))
                if !s.contains(where: { $0.isNumber }) { return [("literal", s, nil)] }
            }
        }
        // Pattern: format an integer with the same plural category, then replace its digits by the real number.
        let category = Self.pluralCategory(locale: spec.dataLocale, type: "cardinal", i: mag.rounded(.towardZero),
                                           v: isInt ? 0 : 1, f: isInt ? 0 : 1)
        var rep = 2
        for k in [2, 3, 5, 7, 11, 21, 1, 0, 100, 1000] {
            if Self.pluralCategory(locale: spec.dataLocale, type: "cardinal", i: Double(k), v: 0, f: 0) == category { rep = k; break }
        }
        var pattern: String
        if unit == "quarter" {
            pattern = Self.englishQuarter(spec.style, past: past, plural: category != "one", named: nil)
        } else {
            let s = relativeFormatter(spec, named: false).localizedString(from: Self.relativeComponents(unit, past ? -rep : rep))
            let repText = plainIntegerText(spec.dataLocale, rep)
            if let r = s.range(of: repText) {
                pattern = s.replacingCharacters(in: r, with: "\u{1}")
            } else {
                pattern = s
            }
        }
        var nspec = JustNumberSpec()
        nspec.locale = spec.locale
        let numParts = numberParts(nspec, mag)
        var out: [(String, String, String?)] = []
        if let r = pattern.range(of: "\u{1}") {
            let before = String(pattern[..<r.lowerBound]), after = String(pattern[r.upperBound...])
            if !before.isEmpty { out.append(("literal", before, nil)) }
            for (t, v) in numParts { out.append((t, v, unit)) }
            if !after.isEmpty { out.append(("literal", after, nil)) }
        } else {
            out.append(("literal", pattern, nil))
        }
        return out
    }
}

// MARK: - ListFormat

nonisolated struct JustListSpec {
    var locale = "en-US"
    var dataLocale = "en-US"
    var type = "conjunction"
    var style = "long"
}

nonisolated extension JustIntlHost {

    /// English CLDR list patterns: (middle separator, separator before the last of 3+, separator of a pair).
    static func englishListPatterns(_ type: String, _ style: String) -> (String, String, String) {
        switch type {
        case "disjunction": return (", ", ", or ", " or ")
        case "unit":
            return style == "narrow" ? (" ", " ", " ") : (", ", ", ", ", ")
        default:
            switch style {
            case "short": return (", ", ", & ", " & ")
            case "narrow": return (", ", ", ", ", ")
            default: return (", ", ", and ", " and ")
            }
        }
    }

    /// Disjunction words for a few languages (CLDR "or" patterns of the form "{0}, {1} X {2}").
    static let disjunctionWords: [String: String] = ["fr": "ou", "de": "oder", "es": "o", "it": "o", "pt": "ou", "nl": "of"]

    /// FormatListToParts: (type, value) with type "element" or "literal".
    func listParts(_ spec: JustListSpec, _ items: [String]) -> [(String, String)] {
        if items.isEmpty { return [] }
        if items.count == 1 { return [("element", items[0])] }
        let lang = JustIntlLocale.language(spec.dataLocale)
        var seps: [String]
        if lang == "en" {
            let (mid, last, pair) = Self.englishListPatterns(spec.type, spec.style)
            seps = items.count == 2 ? [pair] : Array(repeating: mid, count: items.count - 2) + [last]
        } else if spec.type == "disjunction", let w = Self.disjunctionWords[lang] {
            seps = items.count == 2 ? [" " + w + " "] : Array(repeating: ", ", count: items.count - 2) + [" " + w + " "]
        } else {
            seps = foundationListSeparators(spec.dataLocale, items.count)
        }
        var out: [(String, String)] = []
        for (i, s) in items.enumerated() {
            out.append(("element", s))
            if i < seps.count { out.append(("literal", seps[i])) }
        }
        return out
    }

    /// The separators ListFormatter puts between `count` placeholder elements.
    func foundationListSeparators(_ dataLocale: String, _ count: Int) -> [String] {
        let f = ListFormatter()
        f.locale = locale(dataLocale)
        let marks = (0..<count).map { "\u{E000}\($0)\u{E001}" }
        let s = f.string(from: marks) ?? marks.joined(separator: ", ")
        var seps: [String] = []
        var rest = Substring(s)
        for (i, m) in marks.enumerated() {
            guard let r = rest.range(of: m) else { return Array(repeating: ", ", count: count - 1) }
            if i > 0 { seps.append(String(rest[..<r.lowerBound])) }
            rest = rest[r.upperBound...]
        }
        return seps
    }
}

// MARK: - DisplayNames

nonisolated struct JustDisplayNamesSpec {
    var locale = "en-US"
    var dataLocale = "en-US"
    var style = "long"
    var type = "language"
    var fallback = "code"
    var languageDisplay = "dialect"
}

nonisolated extension JustIntlHost {

    static let calendarIDs: [String: Calendar.Identifier] = [
        "gregory": .gregorian, "buddhist": .buddhist, "chinese": .chinese, "coptic": .coptic,
        "ethioaa": .ethiopicAmeteAlem, "ethiopic": .ethiopicAmeteMihret, "hebrew": .hebrew, "indian": .indian,
        "islamic": .islamic, "islamic-civil": .islamicCivil, "islamic-tbla": .islamicTabular,
        "islamic-umalqura": .islamicUmmAlQura, "iso8601": .iso8601, "japanese": .japanese, "persian": .persian,
        "roc": .republicOfChina,
    ]

    /// English CLDR date-field display names (long, short, narrow).
    static let englishDateFields: [String: (String, String, String)] = [
        "era": ("era", "era", "era"), "year": ("year", "yr.", "yr"), "quarter": ("quarter", "qtr.", "qtr"),
        "month": ("month", "mo.", "mo"), "weekOfYear": ("week", "wk.", "wk"),
        "weekday": ("day of the week", "day of wk.", "day of wk."), "day": ("day", "day", "day"),
        "dayPeriod": ("AM/PM", "AM/PM", "AM/PM"), "hour": ("hour", "hr.", "hr"), "minute": ("minute", "min.", "min"),
        "second": ("second", "sec.", "sec"), "timeZoneName": ("time zone", "zone", "zone"),
    ]

    /// Intl.DisplayNames.prototype.of after validation and canonicalization of `code`; nil = no data.
    func displayName(_ spec: JustDisplayNamesSpec, _ code: String) -> String? {
        let l = locale(spec.dataLocale)
        switch spec.type {
        case "region":
            return l.localizedString(forRegionCode: code)
        case "script":
            return l.localizedString(forScriptCode: code)
        case "currency":
            if spec.style == "long" { return l.localizedString(forCurrencyCode: code) }
            let f = NumberFormatter()
            f.locale = l
            f.numberStyle = .currency
            f.currencyCode = code
            let sym = f.currencySymbol ?? code
            return sym == code && l.localizedString(forCurrencyCode: code) == nil ? nil : sym
        case "calendar":
            guard let id = Self.calendarIDs[code] else { return nil }
            return l.localizedString(for: id)
        case "dateTimeField":
            guard JustIntlLocale.language(spec.dataLocale) == "en", let row = Self.englishDateFields[code] else { return nil }
            return spec.style == "long" ? row.0 : (spec.style == "short" ? row.1 : row.2)
        default:
            if !code.contains("-") { return l.localizedString(forLanguageCode: code) }
            return l.localizedString(forIdentifier: code.replacingOccurrences(of: "-", with: "_"))
        }
    }
}

// MARK: - Segmenter

nonisolated struct JustSegment {
    var start: Int          // UTF-16 offset
    var end: Int
    var wordLike: Bool
}

nonisolated extension JustIntlHost {

    /// Segments of `text` (UTF-16 offsets) for granularity grapheme / word / sentence.
    func segments(_ text: String, granularity: String, dataLocale: String) -> [JustSegment] {
        let ns = text as NSString
        let n = ns.length
        var out: [JustSegment] = []
        if n == 0 { return out }
        switch granularity {
        #if !canImport(Darwin)
        case "word":
            // Android / Linux (no CFStringTokenizer): runs of letters / digits / marks / connectors are words.
            let units = Array(text.utf16)
            func isWordUnit(_ u: UInt16) -> Bool {
                if u >= 0xD800 && u <= 0xDFFF { return true }
                guard let sc = Unicode.Scalar(u) else { return false }
                return CharacterSet.alphanumerics.contains(sc) || u == 0x5F || u == 0x27
            }
            var pos = 0
            while pos < n {
                let w = isWordUnit(units[pos])
                var e = pos + 1
                if w { while e < n && isWordUnit(units[e]) { e += 1 } }
                let piece = ns.substring(with: NSRange(location: pos, length: e - pos))
                let wordLike = w && piece.unicodeScalars.contains { CharacterSet.letters.contains($0) }
                out.append(JustSegment(start: pos, end: e, wordLike: wordLike))
                pos = e
            }
        case "sentence":
            // Sentence ends after . ! ? (and closing quotes / brackets) plus the following spaces.
            let units = Array(text.utf16)
            var pos = 0, i = 0
            while i < n {
                let u = units[i]; i += 1
                if u == 0x2E || u == 0x21 || u == 0x3F || u == 0x0A {
                    while i < n, [0x2E, 0x21, 0x3F, 0x22, 0x27, 0x29, 0x5D, 0x201D].contains(units[i]) { i += 1 }
                    while i < n, units[i] == 0x20 || units[i] == 0x0A || units[i] == 0x09 { i += 1 }
                    out.append(JustSegment(start: pos, end: i, wordLike: false)); pos = i
                }
            }
            if pos < n { out.append(JustSegment(start: pos, end: n, wordLike: false)) }
        #else
        case "word":
            let cf = text as CFString
            let tok = CFStringTokenizerCreate(nil, cf, CFRangeMake(0, n), kCFStringTokenizerUnitWordBoundary,
                                              locale(dataLocale) as CFLocale)
            var pos = 0
            while true {
                let t = CFStringTokenizerAdvanceToNextToken(tok)
                if t.isEmpty { break }
                let r = CFStringTokenizerGetCurrentTokenRange(tok)
                if r.location > pos { out.append(JustSegment(start: pos, end: r.location, wordLike: false)) }
                let piece = ns.substring(with: NSRange(location: r.location, length: r.length))
                // ICU word status: letters / kana / ideographs are word-like, numbers ("3.14") are not (jsc).
                let wordLike = piece.unicodeScalars.contains { CharacterSet.letters.contains($0) }
                out.append(JustSegment(start: r.location, end: r.location + r.length, wordLike: wordLike))
                pos = r.location + r.length
            }
            if pos < n { out.append(JustSegment(start: pos, end: n, wordLike: false)) }
        case "sentence":
            var pos = 0
            ns.enumerateSubstrings(in: NSRange(location: 0, length: n), options: [.bySentences, .substringNotRequired]) { _, _, er, _ in
                if er.location > pos { out.append(JustSegment(start: pos, end: er.location, wordLike: false)) }
                out.append(JustSegment(start: er.location, end: er.location + er.length, wordLike: false))
                pos = er.location + er.length
            }
            if pos < n { out.append(JustSegment(start: pos, end: n, wordLike: false)) }
        #endif
        default:
            var pos = 0
            for c in text {
                let len = c.utf16.count
                out.append(JustSegment(start: pos, end: pos + len, wordLike: false))
                pos += len
            }
        }
        return out
    }
}
