// IntlDate.swift — BLT-32: Intl.DateTimeFormat core over DateFormatter / DateIntervalFormatter.

import Foundation

nonisolated struct JustDateSpec {
    var locale: String = "en-US"
    var reportedLocale: String?
    var timeZone: String = "UTC"
    /// ICU pattern the formatter runs.
    var pattern: String = "M/d/y"
    /// The ICU skeleton the pattern came from (component path), for interval formatting.
    var template: String? = nil
    var dateStyle: String? = nil
    var timeStyle: String? = nil
    var calendar: String = "gregory"
    /// hour12 / hourCycle was given: interval formatting cannot honour it.
    var hourOverride = false
    /// resolvedOptions() component entries, in ECMA-402 order (name, value).
    var echo: [(String, String)] = []
    var key: String { locale + "|" + timeZone + "|" + pattern }
}

/// ToDateTimeOptions `required` / `defaults` (ECMA-402 §11.1.2).
nonisolated enum JustDateRequired { case any, date, time }
nonisolated enum JustDateDefaults { case date, time, all }

nonisolated extension JustIntlHost {

    private static func style(_ s: String?) -> DateFormatter.Style? {
        switch s {
        case "full": return .full
        case "long": return .long
        case "medium": return .medium
        case "short": return .short
        default: return nil
        }
    }

    /// Splits an ICU pattern into (field char, text) runs, honouring '' quoting.
    static func patternTokens(_ pattern: String) -> [(field: Character?, text: String)] {
        var out: [(Character?, String)] = []
        let chars = Array(pattern)
        var i = 0
        var literal = ""
        func flush() { if !literal.isEmpty { out.append((nil, literal)); literal = "" } }
        while i < chars.count {
            let c = chars[i]
            if c == "'" {
                if i + 1 < chars.count && chars[i + 1] == "'" { literal.append("'"); i += 2; continue }
                i += 1
                while i < chars.count {
                    if chars[i] == "'" {
                        if i + 1 < chars.count && chars[i + 1] == "'" { literal.append("'"); i += 2; continue }
                        i += 1
                        break
                    }
                    literal.append(chars[i]); i += 1
                }
                continue
            }
            if c.isLetter && c.isASCII {
                flush()
                var run = String(c)
                var j = i + 1
                while j < chars.count && chars[j] == c { run.append(c); j += 1 }
                out.append((c, run))
                i = j
                continue
            }
            literal.append(c)
            i += 1
        }
        flush()
        return out
    }

    static func partType(for field: Character, run: String = "") -> String {
        switch field {
        case "G": return "era"
        case "y", "Y", "u", "U", "r": return "year"
        case "M", "L": return "month"
        case "d": return "day"
        case "D": return "dayOfYear"
        case "E", "e", "c": return "weekday"
        case "a", "b", "B": return "dayPeriod"
        case "h", "H", "K", "k": return "hour"
        case "m": return "minute"
        case "s": return "second"
        case "S": return "fractionalSecond"
        case "z", "Z", "v", "V", "O", "X", "x": return "timeZoneName"
        case "w", "W": return "weekOfYear"
        case "q", "Q": return "quarter"
        default: return "literal"
        }
    }

    /// Rewrites the hour field of a pattern for an explicit hour12/hourCycle.
    /// The 12-hour letter hour12:true maps to for a locale (ja counts 0-11, everyone else 1-12).
    static func twelveHourChar(_ locale: String) -> Character { JustIntlLocale.language(locale) == "ja" ? "K" : "h" }

    static func applyHourCycle(_ pattern: String, hour12: Bool?, hourCycle: String?, padTwentyFour: Bool = false,
                               twelve: Character = "h") -> String {
        var target: Character? = nil
        var wantPeriod: Bool? = nil
        if let hc = hourCycle {
            switch hc {
            case "h11": target = "K"; wantPeriod = true
            case "h12": target = "h"; wantPeriod = true
            case "h23": target = "H"; wantPeriod = false
            case "h24": target = "k"; wantPeriod = false
            default: break
            }
        }
        if let h12 = hour12 { target = h12 ? twelve : "H"; wantPeriod = h12 }
        guard let t = target else { return pattern }
        var out = ""
        var hadHour = false, hasPeriod = false
        for tok in patternTokens(pattern) {
            guard let f = tok.field else {
                out += quoteLiteral(tok.text)
                continue
            }
            if "hHKk".contains(f) {
                hadHour = true
                out += String(repeating: String(t), count: padTwentyFour && (t == "H" || t == "k") ? 2 : tok.text.count)
            } else if f == "a" || f == "b" || f == "B" {
                hasPeriod = true
                if wantPeriod == false {
                    // drop the period and the separator space before it
                    while let l = out.last, l.isWhitespace || l == "\u{200F}" || l == "\u{200E}" || l == "\u{061C}" { out.removeLast() }
                    continue
                }
                out += tok.text
            } else {
                out += tok.text
            }
        }
        if hadHour, wantPeriod == true, !hasPeriod { out += " a" }
        return out
    }

    private static func quoteLiteral(_ s: String) -> String {
        if s.allSatisfy({ !($0.isLetter && $0.isASCII) && $0 != "'" }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// Canonical timeZone id for the option, or RangeError. Accepts IANA names (any case),
    /// UTC/GMT spellings and `+HH:MM` offsets; rejects abbreviations ("PST"), as JSC does.
    func canonicalTimeZone(_ name: String) throws -> String {
        let upper = name.uppercased()
        if upper == "UTC" || upper == "GMT" || upper == "ETC/UTC" || upper == "ETC/GMT" || upper == "Z"
            || upper == "ETC/UCT" || upper == "UCT" || upper == "ETC/ZULU" || upper == "ZULU" || upper == "ETC/GREENWICH" {
            return "UTC"
        }
        // +HH, +HHMM, +HH:MM
        if let f = name.first, f == "+" || f == "-" {
            let body = name.dropFirst().replacingOccurrences(of: ":", with: "")
            if (body.count == 2 || body.count == 4), body.allSatisfy({ $0.isASCII && $0.isNumber }),
               let h = Int(body.prefix(2)), h < 24, (body.count == 2 || Int(body.suffix(2))! < 60) {
                let mm = body.count == 4 ? String(body.suffix(2)) : "00"
                return "\(f)\(String(format: "%02d", h)):\(mm)"
            }
            throw JustIntlError.range(JustIntlMsg.badTimeZone(name))
        }
        if let known = Self.timeZoneByLowercase[name.lowercased()] { return known }
        // IANA aliases Foundation resolves but does not list (Asia/Kolkata, Europe/Kyiv, ...):
        // re-case each segment ("asia/kolkata" -> "Asia/Kolkata").
        let cased = name.split(separator: "/", omittingEmptySubsequences: false).map { seg in
            seg.split(separator: "_", omittingEmptySubsequences: false).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
                .joined(separator: "_")
        }.joined(separator: "/")
        if name.contains("/"), TimeZone(identifier: cased) != nil { return cased }
        throw JustIntlError.range(JustIntlMsg.badTimeZone(name))
    }

    static let timeZoneByLowercase: [String: String] = {
        var m: [String: String] = [:]
        for id in TimeZone.knownTimeZoneIdentifiers { m[id.lowercased()] = id }
        return m
    }()

    func foundationTimeZone(_ id: String) -> TimeZone {
        if let f = id.first, f == "+" || f == "-" {
            let p = id.dropFirst().split(separator: ":")
            let secs = ((Int(p[0]) ?? 0) * 3600 + (Int(p.count > 1 ? p[1] : "0") ?? 0) * 60) * (f == "-" ? -1 : 1)
            return TimeZone(secondsFromGMT: secs) ?? .gmt
        }
        // Etc/UTC carries the CLDR names "UTC" / "Coordinated Universal Time" ("UTC" itself maps to GMT).
        if id == "UTC" { return TimeZone(identifier: "Etc/UTC") ?? .gmt }
        return TimeZone(identifier: id) ?? .current
    }

    /// The DateTimeFormat constructor's option resolution (ECMA-402 §11.1.2).
    func resolveDateSpec(locales: [String], options o: JustIntlOptions,
                         required: JustDateRequired = .any,
                         defaults: JustDateDefaults = .date) throws -> JustDateSpec {
        var spec = JustDateSpec()
        spec.locale = try resolveLocale(locales)
        spec.timeZone = try o.string("timeZone").map(canonicalTimeZone) ?? defaultTimeZone
        let loc = locale(spec.locale)
        spec.calendar = JustIntlLocale.unicodeKeyword(spec.locale, "ca") ?? "gregory"

        let hour12 = o.has("hour12") ? o.bool("hour12") : nil
        let hourCycle = try Self.choice(o, "hourCycle", ["h11", "h12", "h23", "h24"], either: false)

        let textual = ["narrow", "short", "long"]
        let numeric = ["2-digit", "numeric"]
        func comp(_ name: String, _ allowed: [String]) throws -> String? {
            try Self.choice(o, name, allowed, either: false)
        }
        let weekday = try comp("weekday", textual)
        let era = try comp("era", textual)
        let year = try comp("year", numeric)
        let month = try comp("month", numeric + textual)
        let day = try comp("day", numeric)
        let dayPeriod = try comp("dayPeriod", textual)
        let hour = try comp("hour", numeric)
        let minute = try comp("minute", numeric)
        let second = try comp("second", numeric)
        var fsd: Int? = nil
        if let d = o.double("fractionalSecondDigits") {
            guard d.isFinite, d >= 1, d <= 3 else { throw JustIntlError.range(JustIntlMsg.outOfRange("fractionalSecondDigits")) }
            fsd = Int(d.rounded(.down))
        }
        let tzName = try comp("timeZoneName",
                              ["short", "long", "shortOffset", "longOffset", "shortGeneric", "longGeneric"])

        _ = try Self.choice(o, "formatMatcher", ["basic", "best fit"])
        let dateStyle = try Self.choice(o, "dateStyle", ["full", "long", "medium", "short"], either: false)
        let timeStyle = try Self.choice(o, "timeStyle", ["full", "long", "medium", "short"], either: false)

        let anyComponent = [weekday, era, year, month, day, dayPeriod, hour, minute, second, tzName]
            .contains { $0 != nil } || fsd != nil

        if dateStyle != nil || timeStyle != nil {
            if anyComponent { throw JustIntlError.type(JustIntlMsg.styleAndComponents) }
            if required == .date && timeStyle != nil { throw JustIntlError.type(JustIntlMsg.styleMismatch("timeStyle", wantsDate: true)) }
            if required == .time && dateStyle != nil { throw JustIntlError.type(JustIntlMsg.styleMismatch("dateStyle", wantsDate: false)) }
            let df = DateFormatter()
            df.locale = loc
            df.dateStyle = Self.style(dateStyle) ?? .none
            df.timeStyle = Self.style(timeStyle) ?? .none
            spec.pattern = df.dateFormat ?? "M/d/y"
            if hour12 != nil || hourCycle != nil {
                let native24 = !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: loc) ?? "h").contains(where: { $0 == "h" || $0 == "K" })
                spec.pattern = Self.applyHourCycle(spec.pattern, hour12: hour12, hourCycle: hourCycle, padTwentyFour: !native24,
                                                   twelve: Self.twelveHourChar(spec.locale))
                spec.hourOverride = true
            }
            spec.dateStyle = dateStyle; spec.timeStyle = timeStyle
            if let d = dateStyle { spec.echo.append(("dateStyle", d)) }
            if let t = timeStyle { spec.echo.append(("timeStyle", t)) }
            if timeStyle != nil { appendHourEcho(&spec, hour12: hour12, hourCycle: hourCycle, loc: loc) }
            return spec
        }

        // ToDateTimeOptions: do the requested fields need defaults?
        var needDefaults = true
        let dateFields = [weekday, year, month, day]
        let timeFields = [dayPeriod, hour, minute, second]
        if required == .date || required == .any, dateFields.contains(where: { $0 != nil }) { needDefaults = false }
        if required == .time || required == .any, timeFields.contains(where: { $0 != nil }) || fsd != nil { needDefaults = false }

        var template = ""
        func put(_ name: String, _ v: String?, _ map: [String: String]) {
            guard let v else { return }
            template += map[v] ?? ""
            spec.echo.append((name, v))
        }
        put("weekday", weekday, ["narrow": "EEEEE", "short": "E", "long": "EEEE"])
        put("era", era, ["narrow": "GGGGG", "short": "G", "long": "GGGG"])
        put("year", year, ["numeric": "y", "2-digit": "yy"])
        put("month", month, ["numeric": "M", "2-digit": "MM", "narrow": "MMMMM", "short": "MMM", "long": "MMMM"])
        put("day", day, ["numeric": "d", "2-digit": "dd"])

        var hourChar = "j"
        if let h12 = hour12 { hourChar = h12 ? String(Self.twelveHourChar(spec.locale)) : "H" }
        else if let hc = hourCycle {
            hourChar = ["h11": "K", "h12": "h", "h23": "H", "h24": "k"][hc] ?? "j"
        }
        if let hv = hour {
            template += hv == "2-digit" ? hourChar + hourChar : hourChar
            appendHourEcho(&spec, hour12: hour12, hourCycle: hourCycle, loc: loc)
            spec.echo.append(("hour", hv))
        }
        put("minute", minute, ["numeric": "m", "2-digit": "mm"])
        put("second", second, ["numeric": "s", "2-digit": "ss"])
        if let n = fsd { template += String(repeating: "S", count: n); spec.echo.append(("fractionalSecondDigits", String(n))) }
        if let dp = dayPeriod { template += ["narrow": "BBBBB", "short": "B", "long": "BBBB"][dp]!; spec.echo.append(("dayPeriod", dp)) }

        if needDefaults {
            let wantDate = defaults == .date || defaults == .all
            let wantTime = defaults == .time || defaults == .all
            if wantDate {
                template += "yMd"
                spec.echo.append(("year", "numeric")); spec.echo.append(("month", "numeric")); spec.echo.append(("day", "numeric"))
            }
            if wantTime {
                template += hourChar + "ms"
                appendHourEcho(&spec, hour12: hour12, hourCycle: hourCycle, loc: loc)
                spec.echo.append(("hour", "numeric")); spec.echo.append(("minute", "2-digit")); spec.echo.append(("second", "2-digit"))
            }
        }
        put("timeZoneName", tzName,
            ["short": "z", "long": "zzzz", "shortOffset": "O", "longOffset": "OOOO",
             "shortGeneric": "v", "longGeneric": "vvvv"])

        spec.template = template
        spec.pattern = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: loc) ?? "M/d/y"
        if hour12 != nil || hourCycle != nil {
            spec.pattern = Self.applyHourCycle(spec.pattern, hour12: hour12, hourCycle: hourCycle,
                                               twelve: Self.twelveHourChar(spec.locale))
            spec.hourOverride = true
        }
        // The explicit-minute width rule holds only when the cycle family is the locale's own.
        let defaultTwelve = (DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: loc) ?? "h").contains(where: { $0 == "h" || $0 == "K" })
        let nowTwelve = Self.patternTokens(spec.pattern).contains { $0.field == "h" || $0.field == "K" }
        spec.pattern = Self.adjustFields(spec.pattern, hourWidth: hour == "2-digit" ? 2
                                         : (hour != nil && minute == "2-digit" && defaultTwelve == nowTwelve ? 1 : nil),
                                         dayPeriod: dayPeriod)
        return spec
    }

    /// JSC honours the requested hour width and dayPeriod style, which `dateFormat(fromTemplate:)` normalises away.
    static func adjustFields(_ pattern: String, hourWidth: Int?, dayPeriod: String?) -> String {
        if hourWidth == nil && dayPeriod == nil { return pattern }
        var out = ""
        for tok in patternTokens(pattern) {
            guard let f = tok.field else { out += quoteLiteral(tok.text); continue }
            if let w = hourWidth, "hHKk".contains(f) { out += String(repeating: String(f), count: w) }
            else if let dp = dayPeriod, f == "a" || f == "b" || f == "B" {
                if out.hasSuffix("\u{00A0}") { out.removeLast(); out += " " }
                out += ["narrow": "BBBBB", "short": "B", "long": "BBBB"][dp] ?? tok.text
            } else { out += tok.text }
        }
        return out
    }

    /// ECMA-402 §11.1.2: with an hour field resolvedOptions() reports hourCycle and hour12.
    private func appendHourEcho(_ spec: inout JustDateSpec, hour12: Bool?, hourCycle: String?, loc: Locale) {
        if spec.echo.contains(where: { $0.0 == "hourCycle" }) { return }
        let cyc: String
        if let h12 = hour12 { cyc = h12 ? (Self.twelveHourChar(spec.locale) == "K" ? "h11" : "h12") : "h23" }
        else if let hc = hourCycle { cyc = hc }
        else {
            let j = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: loc) ?? "h"
            cyc = j.contains("H") ? "h23" : j.contains("k") ? "h24" : j.contains("K") ? "h11" : "h12"
        }
        spec.echo.append(("hourCycle", cyc))
        spec.echo.append(("hour12", cyc == "h12" || cyc == "h11" ? "true" : "false"))
    }

    /// resolvedOptions() entries in ECMA-402 order; values are strings except the booleans
    /// ("hour12" is "true"/"false") which the binding layer converts.
    func resolvedDateOptions(_ spec: JustDateSpec) -> [(String, String)] {
        var r: [(String, String)] = [
            ("locale", spec.reportedLocale ?? spec.locale), ("calendar", spec.calendar),
            ("numberingSystem", JustIntlLocale.unicodeKeyword(spec.locale, "nu") ?? "latn"),
            ("timeZone", spec.timeZone),
        ]
        // hourCycle/hour12 precede the other components in the spec's order.
        for k in ["hourCycle", "hour12"] { if let e = spec.echo.first(where: { $0.0 == k }) { r.append(e) } }
        let order = ["weekday", "era", "year", "month", "day", "dayPeriod", "hour", "minute", "second",
                     "fractionalSecondDigits", "timeZoneName", "dateStyle", "timeStyle"]
        // hour / minute / second widths and the day period come from the final pattern, as ICU reports them.
        var width: [Character: Int] = [:]
        var hasPeriod = false
        for t in Self.patternTokens(spec.pattern) {
            guard let f = t.field else { continue }
            if "hHKk".contains(f) { width["h"] = t.text.count }
            if f == "m" || f == "s" { width[f] = t.text.count }
            if f == "a" || f == "b" || f == "B" { hasPeriod = true }
        }
        let component = spec.template != nil
        for k in order {
            guard var e = spec.echo.last(where: { $0.0 == k }) else {
                if k == "dayPeriod", component, hasPeriod, spec.echo.contains(where: { $0.0 == "hour" }) {
                    r.append(("dayPeriod", "short"))
                }
                continue
            }
            if component {
                if k == "hour", let w = width["h"] { e.1 = w == 2 ? "2-digit" : "numeric" }
                if k == "minute", let w = width["m"] { e.1 = w == 2 ? "2-digit" : "numeric" }
                if k == "second", let w = width["s"] { e.1 = w == 2 ? "2-digit" : "numeric" }
            }
            r.append(e)
        }
        return r
    }

    func dateFormatter(_ spec: JustDateSpec, pattern: String? = nil) -> DateFormatter {
        let pat = pattern ?? spec.pattern
        let key = spec.locale + "|" + spec.timeZone + "|" + pat
        if let f = dateFormatters[key] { return f }
        let f = DateFormatter()
        f.locale = locale(spec.locale)
        f.timeZone = foundationTimeZone(spec.timeZone)
        f.dateFormat = pat
        if dateFormatters.count > Self.cacheLimit { dateFormatters.removeAll() }
        dateFormatters[key] = f
        return f
    }

    /// `ms` is a finite time value; callers throw RangeError("Invalid time value") otherwise.
    func formatDate(_ spec: JustDateSpec, _ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000.0)
        return Self.webKitSpaces(dateFormatter(spec).string(from: date))
    }

    func dateParts(_ spec: JustDateSpec, _ ms: Double) -> [(String, String)] {
        let date = Date(timeIntervalSince1970: ms / 1000.0)
        var out: [(String, String)] = []
        for tok in Self.patternTokens(spec.pattern) {
            guard let f = tok.field else {
                if !tok.text.isEmpty { out.append(("literal", Self.webKitSpaces(tok.text))) }
                continue
            }
            let value = Self.webKitSpaces(dateFormatter(spec, pattern: tok.text).string(from: date))
            out.append((Self.partType(for: f), value))
        }
        return out
    }

    /// formatRange: ICU interval patterns through DateIntervalFormatter ("Sep 20 – 21"),
    /// the single date when both ends format identically.
    func formatDateRange(_ spec: JustDateSpec, _ a: Double, _ b: Double) -> String {
        let one = formatDate(spec, a)
        if one == formatDate(spec, b) { return one }
        if spec.hourOverride && spec.template == nil { return one + " – " + formatDate(spec, b) }
        let key = spec.key + "|" + (spec.template ?? "") + "|" + (spec.dateStyle ?? "-") + (spec.timeStyle ?? "-")
        let f: DateIntervalFormatter
        if let c = intervalFormatters[key] { f = c } else {
            f = DateIntervalFormatter()
            f.locale = locale(spec.locale)
            f.timeZone = foundationTimeZone(spec.timeZone)
            if let t = spec.template { f.dateTemplate = t }
            else {
                func iv(_ x: String?) -> DateIntervalFormatter.Style {
                    switch x { case "full": return .full; case "long": return .long
                    case "medium": return .medium; case "short": return .short; default: return .none }
                }
                f.dateStyle = iv(spec.dateStyle)
                f.timeStyle = iv(spec.timeStyle)
            }
            if intervalFormatters.count > Self.cacheLimit { intervalFormatters.removeAll() }
            intervalFormatters[key] = f
        }
        let s = f.string(from: Date(timeIntervalSince1970: a / 1000), to: Date(timeIntervalSince1970: b / 1000))
        return s.isEmpty ? one + " – " + formatDate(spec, b) : Self.webKitSpaces(s)
    }

    // MARK: toLocale{,Date,Time}String (D61)

    func dateToLocaleString(_ ms: Double, locales: [String], options: JustIntlOptions,
                            required: JustDateRequired, defaults: JustDateDefaults) throws -> String {
        formatDate(try resolveDateSpec(locales: locales, options: options, required: required, defaults: defaults), ms)
    }
}
