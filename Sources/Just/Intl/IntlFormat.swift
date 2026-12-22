// IntlFormat.swift — BLT-32: the Intl host (ECMA-402 formatting core).
//
// Engine-independent: Foundation formatters behind plain Swift option records.
// The native Intl constructors (BLT-33) and the locale-sensitive natives
// (D61: localeCompare, Number/Date/Array toLocaleString, toLocale{Lower,Upper}Case
// locale selection) read their JS arguments into `JustIntlOptions` / `[String]`
// and call the methods here. One `JustIntlHost` per runtime owns the caches
// (Locale, NumberFormatter, DateFormatter objects are expensive to build);
// `teardown()` drops them.
//
// Behaviour target is Safari/JavaScriptCore: halfExpand rounding, WebKit's
// U+202F/U+2009 -> ASCII space rewrite, ICU CLDR data through Foundation.
//
// Contract gaps (reported, see the BLT-32 report): option reading from JS
// objects (GetOption order / coercions) belongs to the binding layer; this file
// takes the already-read values.

import Foundation

/// One already-read option value (the binding layer maps JS undefined to "absent").
nonisolated enum JustIntlOption: Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
}

/// The options bag a constructor read from its JS `options` argument.
nonisolated struct JustIntlOptions {
    var values: [String: JustIntlOption] = [:]
    init(_ values: [String: JustIntlOption] = [:]) { self.values = values }
    subscript(_ k: String) -> JustIntlOption? {
        get { values[k] }
        set { values[k] = newValue }
    }

    func string(_ k: String) -> String? {
        switch values[k] {
        case .string(let s)?: return s
        case .bool(let b)?: return b ? "true" : "false"
        case .number(let d)?:
            if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
            return String(d)
        case nil: return nil
        }
    }
    /// nil: absent. `.nan` marks a present-but-invalid number (RangeError for digit options).
    func double(_ k: String) -> Double? {
        switch values[k] {
        case .number(let d)?: return d
        case .string(let s)?: return Double(s.trimmingCharacters(in: .whitespaces)) ?? .nan
        case .bool(let b)?: return b ? 1 : 0
        case nil: return nil
        }
    }
    func bool(_ k: String) -> Bool? {
        switch values[k] {
        case .bool(let b)?: return b
        case .number(let d)?: return d != 0 && !d.isNaN
        case .string(let s)?: return !s.isEmpty
        case nil: return nil
        }
    }
    func has(_ k: String) -> Bool { values[k] != nil }
}

/// A RangeError / TypeError for the binding layer to throw (message already JSC-worded).
nonisolated struct JustIntlError: Error, Equatable {
    enum Kind { case range, type }
    var kind: Kind
    var message: String
    static func range(_ m: String) -> JustIntlError { .init(kind: .range, message: m) }
    static func type(_ m: String) -> JustIntlError { .init(kind: .type, message: m) }
}

/// Error texts live in one place so the JSC wording can be adjusted without hunting.
nonisolated enum JustIntlMsg {
    static func badTag(_ t: String) -> String { "invalid language tag: \(t)" }
    static func badOption(_ name: String, _ allowed: [String], either: Bool = true) -> String {
        let q = allowed.map { name == "useGrouping" && ($0 == "true" || $0 == "false") ? $0 : "\"\($0)\"" }
        let list = q.count <= 2 ? q.joined(separator: " or ")
            : q.dropLast().joined(separator: ", ") + ", or " + q[q.count - 1]
        return "\(name) must be \(either ? "either " : "")\(list)"
    }
    static func outOfRange(_ name: String) -> String { "\(name) is out of range" }
    static let badCurrency = "currency is not a well-formed currency code"
    static let currencyRequired = "currency must be a string"
    static let unitRequired = "unit must be a string"
    static let badUnit = "unit is not a well-formed unit identifier"
    static let fracOrder = "Computed minimumFractionDigits is larger than maximumFractionDigits"
    static func badTimeZone(_ z: String) -> String { "invalid time zone: \(z)" }
    static let styleAndComponents = "dateStyle and timeStyle may not be used with other DateTimeFormat options"
    static func styleMismatch(_ n: String, wantsDate: Bool) -> String {
        "\(n) is specified while formatting \(wantsDate ? "date" : "time") is requested"
    }
}

/// Locale helpers (pure, no host state).
nonisolated enum JustIntlLocale {

    /// Legacy language subtags ECMA-402 canonicalises (CLDR aliases).
    static let languageAlias: [String: String] = [
        "iw": "he", "in": "id", "ji": "yi", "jw": "jv", "mo": "ro", "sh": "sr-Latn", "tl": "fil",
    ]

    /// BCP 47 structural validation + canonical casing; nil when ill-formed.
    static func canonicalize(_ raw: String, allowUnderscore: Bool = false) -> String? {
        if !allowUnderscore && raw.contains("_") { return nil }
        let tag = raw.replacingOccurrences(of: "_", with: "-")
        if tag.isEmpty { return nil }
        var parts = tag.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return nil }
        let lang = parts[0]
        guard lang.count >= 2, lang.count <= 8, lang.count != 4,
              lang.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        parts[0] = lang.lowercased()
        var i = 1
        var seenExtension = false
        var seenSingletons = Set<String>()
        while i < parts.count {
            let p = parts[i]
            if p.isEmpty { return nil }
            guard p.count <= 8, p.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            if p.count == 1 {
                let s = p.lowercased()
                if seenSingletons.contains(s) { return nil }
                seenSingletons.insert(s)
                seenExtension = true; parts[i] = s; i += 1
                // a singleton must be followed by at least one subtag
                if i >= parts.count { return nil }
                if s == "x" {
                    for j in i..<parts.count {
                        let q = parts[j]
                        guard !q.isEmpty, q.count <= 8, q.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
                        else { return nil }
                        parts[j] = q.lowercased()
                    }
                    break
                }
                continue
            }
            if seenExtension { parts[i] = p.lowercased(); i += 1; continue }
            if p.count == 4, p.allSatisfy({ $0.isLetter }) {
                parts[i] = p.prefix(1).uppercased() + p.dropFirst().lowercased()
            } else if p.count == 2, p.allSatisfy({ $0.isLetter }) {
                parts[i] = p.uppercased()
            } else if p.count == 3, p.allSatisfy({ $0.isNumber }) {
                parts[i] = p
            } else {
                parts[i] = p.lowercased()
            }
            i += 1
        }
        if let alias = languageAlias[parts[0]] {
            let a = alias.split(separator: "-").map(String.init)
            parts.replaceSubrange(0...0, with: a)
        }
        return parts.joined(separator: "-")
    }

    /// Language subtag of a tag ("en-US" -> "en").
    static func language(_ tag: String) -> String {
        tag.split(separator: "-", maxSplits: 1).first.map { $0.lowercased() } ?? "en"
    }

    /// The tag without private-use (`-x-...`) subtags.
    static func stripPrivateUse(_ tag: String) -> String {
        if let r = tag.range(of: "-x-") { return String(tag[..<r.lowerBound]) }
        return tag
    }

    /// The tag without any extension (`-u-...`, `-t-...`, `-x-...`).
    static func baseName(_ tag: String) -> String {
        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        var out: [Substring] = []
        for p in parts { if p.count == 1 { break }; out.append(p) }
        return out.joined(separator: "-")
    }

    /// Value of a `-u-` keyword ("en-u-nu-arab" , "nu" -> "arab").
    static func unicodeKeyword(_ tag: String, _ key: String) -> String? {
        let parts = tag.lowercased().split(separator: "-").map(String.init)
        guard let u = parts.firstIndex(of: "u") else { return nil }
        var i = u + 1
        while i < parts.count, parts[i].count > 1 {
            if parts[i].count == 2 {
                if parts[i] == key {
                    var vals: [String] = []
                    var j = i + 1
                    while j < parts.count, parts[j].count > 2 { vals.append(parts[j]); j += 1 }
                    return vals.isEmpty ? "true" : vals.joined(separator: "-")
                }
            }
            i += 1
        }
        return nil
    }

    /// Languages ICU has data for (lazily built once; ids are immutable system data).
    static let supportedLanguages: Set<String> = {
        var s = Set<String>()
        for id in Locale.availableIdentifiers {
            if let l = id.split(whereSeparator: { $0 == "_" || $0 == "-" }).first { s.insert(String(l).lowercased()) }
        }
        return s
    }()

    static func isSupported(_ tag: String) -> Bool {
        supportedLanguages.contains(language(tag))
    }

    /// `Intl.getCanonicalLocales`-style list canonicalisation: de-duplicated, order kept.
    static func canonicalizeList(_ tags: [String]) throws -> [String] {
        var out: [String] = []
        for raw in tags {
            guard let c = canonicalize(raw) else { throw JustIntlError.range(JustIntlMsg.badTag(raw)) }
            if !out.contains(c) { out.append(c) }
        }
        return out
    }

    /// `supportedLocalesOf`: the requested tags ICU has data for.
    static func supportedLocalesOf(_ tags: [String]) throws -> [String] {
        try canonicalizeList(tags).filter { isSupported($0) }
    }
}

/// Per-runtime Intl host: caches + the formatting entry points.
nonisolated final class JustIntlHost {

    /// System default locale tag (overridable for deterministic embedding/tests).
    var defaultLocale: String
    /// Default IANA zone (overridable for the same reason).
    var defaultTimeZone: String

    var locales: [String: Locale] = [:]
    var numberFormatters: [String: NumberFormatter] = [:]
    var dateFormatters: [String: DateFormatter] = [:]
    var intervalFormatters: [String: DateIntervalFormatter] = [:]
    static let cacheLimit = 256

    init(defaultLocale: String? = nil, defaultTimeZone: String? = nil) {
        self.defaultLocale = defaultLocale
            ?? JustIntlLocale.canonicalize(Locale.current.identifier, allowUnderscore: true) ?? "en-US"
        self.defaultTimeZone = defaultTimeZone ?? justSystemTimeZone.identifier
    }

    func teardown() {
        locales.removeAll()
        numberFormatters.removeAll()
        dateFormatters.removeAll()
        intervalFormatters.removeAll()
    }

    /// Foundation Locale for a canonical BCP 47 tag (cached).
    func locale(_ tag: String) -> Locale {
        if let l = locales[tag] { return l }
        let l = Locale(identifier: tag)
        if locales.count > Self.cacheLimit { locales.removeAll() }
        locales[tag] = l
        return l
    }

    /// ResolveLocale: validate every requested tag (RangeError before any option is
    /// read, as ECMA-402 does), then the first one ICU supports, else the default.
    func resolveLocale(_ requested: [String]) throws -> String {
        var first: String? = nil
        for raw in requested {
            guard let c = JustIntlLocale.canonicalize(raw) else {
                throw JustIntlError.range(JustIntlMsg.badTag(raw))
            }
            if first == nil && JustIntlLocale.isSupported(c) { first = JustIntlLocale.stripPrivateUse(c) }
        }
        return first ?? defaultLocale
    }

    // MARK: option helpers shared by the spec resolvers

    /// GetOption with an allowed set (RangeError when present but not allowed).
    static func choice(_ o: JustIntlOptions, _ name: String, _ allowed: [String],
                       either: Bool = true, shown: [String]? = nil) throws -> String? {
        guard let v = o.string(name) else { return nil }
        guard allowed.contains(v) else {
            throw JustIntlError.range(JustIntlMsg.badOption(name, shown ?? allowed, either: either))
        }
        return v
    }

    /// WebKit's Intl writes ICU's U+202F / U+2009 as an ASCII space (web compat).
    static func webKitSpaces(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value == 0x202F || $0.value == 0x2009 }) else { return s }
        return s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{2009}", with: " ")
    }
}
