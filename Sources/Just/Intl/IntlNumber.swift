// IntlNumber.swift — BLT-32: Intl.NumberFormat core over NumberFormatter.

import Foundation

nonisolated struct JustNumberSpec {
    var locale: String = "en-US"
    var style: String = "decimal"
    var currency: String? = nil
    var currencyDisplay: String = "symbol"
    var currencySign: String = "standard"
    var unit: String? = nil
    var unitDisplay: String = "short"
    var minInt: Int = 1
    var minFrac: Int = 0
    var maxFrac: Int = 3
    var minSig: Int? = nil
    var maxSig: Int? = nil
    /// Any minimum/maximum Fraction/Significant digits option was given.
    var digitsExplicit = false
    /// "auto" | "always" | "min2" | "false"
    var useGrouping: String = "auto"
    var notation: String = "standard"
    var compactDisplay: String = "short"
    var signDisplay: String = "auto"
    var roundingMode: String = "halfExpand"

    var key: String {
        [locale, style, currency ?? "-", currencyDisplay, currencySign, unit ?? "-", unitDisplay,
         String(minInt), String(minFrac), String(maxFrac),
         minSig.map(String.init) ?? "-", maxSig.map(String.init) ?? "-",
         useGrouping, notation, compactDisplay, signDisplay, roundingMode,
         digitsExplicit ? "x" : "-"].joined(separator: "|")
    }

    var groupingOn: Bool { useGrouping != "false" }
}

nonisolated extension JustIntlHost {

    /// Currencies whose minor-unit count is not 2 (ISO 4217).
    static let currencyDigits: [String: Int] = [
        "BIF": 0, "CLP": 0, "DJF": 0, "GNF": 0, "ISK": 0, "JPY": 0, "KMF": 0,
        "KRW": 0, "PYG": 0, "RWF": 0, "UGX": 0, "UYI": 0, "VND": 0, "VUV": 0,
        "XAF": 0, "XOF": 0, "XPF": 0,
        "BHD": 3, "IQD": 3, "JOD": 3, "KWD": 3, "LYD": 3, "OMR": 3, "TND": 3,
    ]

    /// ECMA-402 sanctioned simple units (Table 2).
    static let sanctionedUnits: Set<String> = [
        "acre", "bit", "byte", "celsius", "centimeter", "day", "degree", "fahrenheit", "fluid-ounce", "foot",
        "gallon", "gigabit", "gigabyte", "gram", "hectare", "hour", "inch", "kilobit", "kilobyte", "kilogram",
        "kilometer", "liter", "megabit", "megabyte", "meter", "microsecond", "mile", "mile-scandinavian",
        "milliliter", "millimeter", "millisecond", "minute", "month", "nanosecond", "ounce", "percent",
        "petabyte", "pound", "second", "stone", "terabit", "terabyte", "week", "yard", "year",
    ]

    static func isSanctionedUnit(_ u: String) -> Bool {
        if sanctionedUnits.contains(u) { return true }
        let parts = u.components(separatedBy: "-per-")
        return parts.count == 2 && sanctionedUnits.contains(parts[0]) && sanctionedUnits.contains(parts[1])
    }

    /// The NumberFormat constructor's option resolution (ECMA-402 §16.1.2).
    /// `locales` is the already-listed `locales` argument.
    func resolveNumberSpec(locales: [String], options o: JustIntlOptions) throws -> JustNumberSpec {
        var spec = JustNumberSpec()
        spec.locale = try resolveLocale(locales)

        let style = try Self.choice(o, "style", ["decimal", "percent", "currency", "unit"]) ?? "decimal"
        spec.style = style

        if let cur = o.string("currency") {
            guard cur.count == 3, cur.allSatisfy({ $0.isASCII && $0.isLetter }) else {
                throw JustIntlError.range(JustIntlMsg.badCurrency)
            }
            spec.currency = cur.uppercased()
        }
        if style == "currency" && spec.currency == nil { throw JustIntlError.type(JustIntlMsg.currencyRequired) }
        spec.currencyDisplay = try Self.choice(o, "currencyDisplay", ["code", "symbol", "narrowSymbol", "name"], shown: ["code", "symbol", "name"]) ?? "symbol"
        spec.currencySign = try Self.choice(o, "currencySign", ["standard", "accounting"]) ?? "standard"

        if let u = o.string("unit") {
            guard Self.isSanctionedUnit(u) else { throw JustIntlError.range(JustIntlMsg.badUnit) }
            spec.unit = u
        }
        if style == "unit" && spec.unit == nil { throw JustIntlError.type(JustIntlMsg.unitRequired) }
        spec.unitDisplay = try Self.choice(o, "unitDisplay", ["short", "narrow", "long"]) ?? "short"

        spec.notation = try Self.choice(o, "notation", ["standard", "scientific", "engineering", "compact"]) ?? "standard"

        var mnfdDefault = 0, mxfdDefault = 3
        switch style {
        case "percent": mxfdDefault = 0
        case "currency":
            let d = Self.currencyDigits[spec.currency ?? ""] ?? 2
            mnfdDefault = d; mxfdDefault = d
        default: break
        }
        if spec.notation == "compact" { mnfdDefault = 0; mxfdDefault = 0 }

        func digits(_ name: String, _ lo: Int, _ hi: Int) throws -> Int? {
            guard let d = o.double(name) else { return nil }
            guard d.isFinite, d >= Double(lo), d <= Double(hi) else {
                throw JustIntlError.range(JustIntlMsg.outOfRange(name))
            }
            return Int(d.rounded(.down))
        }
        if let mi = try digits("minimumIntegerDigits", 1, 21) { spec.minInt = mi }
        let mnfd = try digits("minimumFractionDigits", 0, 100)
        let mxfd = try digits("maximumFractionDigits", 0, 100)
        let mnsd = try digits("minimumSignificantDigits", 1, 21)
        let mxsd = try digits("maximumSignificantDigits", 1, 21)

        if mnsd != nil || mxsd != nil {
            let lo = mnsd ?? 1, hi = mxsd ?? 21
            guard lo <= hi else { throw JustIntlError.range(JustIntlMsg.outOfRange("maximumSignificantDigits")) }
            spec.minSig = lo; spec.maxSig = hi
            spec.digitsExplicit = true
            spec.minFrac = 0; spec.maxFrac = 0
        } else if mnfd != nil || mxfd != nil {
            var a = mnfd, b = mxfd
            if a == nil { a = min(mnfdDefault, b!) }
            else if b == nil { b = max(mxfdDefault, a!) }
            else if a! > b! { throw JustIntlError.range(JustIntlMsg.fracOrder) }
            spec.minFrac = a!; spec.maxFrac = b!
            spec.digitsExplicit = true
        } else {
            spec.minFrac = mnfdDefault; spec.maxFrac = mxfdDefault
        }

        spec.compactDisplay = try Self.choice(o, "compactDisplay", ["short", "long"]) ?? "short"
        spec.signDisplay = try Self.choice(o, "signDisplay",
                                           ["auto", "never", "always", "exceptZero", "negative"]) ?? "auto"
        spec.roundingMode = try Self.choice(o, "roundingMode",
            ["ceil", "floor", "expand", "trunc", "halfCeil", "halfFloor", "halfExpand", "halfTrunc", "halfEven"])
            ?? "halfExpand"

        // useGrouping: false | true | "auto" | "always" | "min2" (+ legacy "true"/"false" strings)
        switch o["useGrouping"] {
        case .bool(let b)?: spec.useGrouping = b ? "always" : "false"
        case .string(let s)?:
            switch s {
            case "min2", "auto", "always": spec.useGrouping = s
            case "true", "false": spec.useGrouping = s == "true" ? "always" : "false"
            default: throw JustIntlError.range(JustIntlMsg.badOption("useGrouping", ["true", "false", "min2", "auto", "always"]))
            }
        case .number(let d)?: spec.useGrouping = d != 0 ? "always" : "false"
        case nil: spec.useGrouping = "auto"
        }
        return spec
    }

    /// resolvedOptions() entries in ECMA-402 order (the binding layer defines them in this order).
    func resolvedNumberOptions(_ s: JustNumberSpec) -> [(String, JustIntlOption)] {
        var r: [(String, JustIntlOption)] = [
            ("locale", .string(s.locale)),
            ("numberingSystem", .string(JustIntlLocale.unicodeKeyword(s.locale, "nu") ?? "latn")),
            ("style", .string(s.style)),
        ]
        if s.style == "currency" {
            r.append(("currency", .string(s.currency ?? "")))
            r.append(("currencyDisplay", .string(s.currencyDisplay)))
            r.append(("currencySign", .string(s.currencySign)))
        }
        if s.style == "unit" {
            r.append(("unit", .string(s.unit ?? "")))
            r.append(("unitDisplay", .string(s.unitDisplay)))
        }
        r.append(("minimumIntegerDigits", .number(Double(s.minInt))))
        if let mn = s.minSig, let mx = s.maxSig {
            r.append(("minimumSignificantDigits", .number(Double(mn))))
            r.append(("maximumSignificantDigits", .number(Double(mx))))
        } else {
            r.append(("minimumFractionDigits", .number(Double(s.minFrac))))
            r.append(("maximumFractionDigits", .number(Double(s.maxFrac))))
        }
        if s.notation == "compact", !s.digitsExplicit {
            r.append(("minimumSignificantDigits", .number(1)))
            r.append(("maximumSignificantDigits", .number(2)))
        }
        let grouping = s.notation == "compact" && s.useGrouping == "auto" ? "min2" : s.useGrouping
        r.append(("useGrouping", grouping == "false" ? .bool(false) : .string(grouping)))
        r.append(("notation", .string(s.notation)))
        if s.notation == "compact" { r.append(("compactDisplay", .string(s.compactDisplay))) }
        r.append(("signDisplay", .string(s.signDisplay)))
        r.append(("roundingIncrement", .number(1)))
        r.append(("roundingMode", .string(s.roundingMode)))
        r.append(("roundingPriority", .string(s.notation == "compact" && !s.digitsExplicit ? "morePrecision" : "auto")))
        r.append(("trailingZeroDisplay", .string("auto")))
        return r
    }

    // MARK: formatter construction (cached)

    static func roundingMode(_ m: String) -> NumberFormatter.RoundingMode {
        switch m {
        case "ceil", "halfCeil": return m == "ceil" ? .ceiling : .halfUp
        case "floor", "halfFloor": return m == "floor" ? .floor : .halfDown
        case "expand": return .up
        case "trunc": return .down
        case "halfTrunc": return .halfDown
        case "halfEven": return .halfEven
        default: return .halfUp      // halfExpand (ECMA-402 default); Foundation defaults to banker's
        }
    }

    func numberFormatter(_ spec: JustNumberSpec, fracOverride: Int? = nil, grouping: Bool? = nil) -> NumberFormatter {
        let key = spec.key + "|of:" + (fracOverride.map(String.init) ?? "-") + "|g:" + (grouping.map { $0 ? "1" : "0" } ?? "-")
        if let f = numberFormatters[key] { return f }
        let f = NumberFormatter()
        f.locale = locale(spec.locale)
        switch spec.style {
        case "percent": f.numberStyle = .percent
        case "currency":
            switch spec.currencyDisplay {
            case "code": f.numberStyle = .currencyISOCode
            case "name": f.numberStyle = .decimal      // number here, the name is appended (currencyName)
            default: f.numberStyle = spec.currencySign == "accounting" ? .currencyAccounting : .currency
            }
            if let c = spec.currency { f.currencyCode = c }
            if spec.currencyDisplay == "narrowSymbol", !["ar", "fa", "ur", "he"].contains(JustIntlLocale.language(spec.locale)),
               let sym = f.currencySymbol {
                // CLDR narrow symbols drop the disambiguating letters ("CA$" -> "$", "$CA" -> "$");
                // a bare code ("CAD") in a dollar currency narrows to "$".
                var t = Substring(sym)
                while let c = t.first, c.isASCII, c.isLetter { t = t.dropFirst() }
                while let c = t.last, c.isASCII, c.isLetter { t = t.dropLast() }
                if t.isEmpty, let c = spec.currency, Self.dollarCurrencies.contains(c) { t = "$" }
                if !t.isEmpty { f.currencySymbol = String(t) }
            }
        default: f.numberStyle = .decimal
        }
        if spec.notation == "scientific" || spec.notation == "engineering" {
            if spec.style == "decimal" || spec.style == "unit" { f.numberStyle = .scientific }
        }
        let group = grouping ?? spec.groupingOn
        f.usesGroupingSeparator = group && spec.notation != "scientific"
        f.minimumIntegerDigits = spec.minInt
        if let mn = spec.minSig, let mx = spec.maxSig, fracOverride == nil {
            f.usesSignificantDigits = true
            f.minimumSignificantDigits = mn
            f.maximumSignificantDigits = mx
        } else {
            f.usesSignificantDigits = false
            f.minimumFractionDigits = fracOverride != nil ? 0 : spec.minFrac
            f.maximumFractionDigits = fracOverride ?? spec.maxFrac
        }
        f.roundingMode = Self.roundingMode(spec.roundingMode)
        if numberFormatters.count > Self.cacheLimit { numberFormatters.removeAll() }
        numberFormatters[key] = f
        return f
    }

    static let dollarCurrencies: Set<String> = ["USD", "CAD", "AUD", "NZD", "HKD", "SGD", "MXN", "ARS", "CLP", "COP", "TWD"]

    /// The plural currency name ("US dollars"), taken from Foundation's currencyPlural style.
    private func currencyName(_ spec: JustNumberSpec, _ value: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: JustIntlLocale.baseName(spec.locale).replacingOccurrences(of: "-", with: "_")
                          + "@currency=" + (spec.currency ?? "USD"))
        f.numberStyle = .currencyPlural
        f.minimumFractionDigits = spec.minFrac; f.maximumFractionDigits = spec.maxFrac
        let full = f.string(from: NSNumber(value: abs(value))) ?? ""
        var end = full.endIndex
        while end > full.startIndex {
            let c = full[full.index(before: end)]
            if c.unicodeScalars.first?.properties.numericType == .decimal { break }
            end = full.index(before: end)
        }
        var tail = String(full[end...])
        while let l = tail.last, l.isWhitespace { tail.removeLast() }
        // CJK currency-name patterns have no gap ("100.00米ドル").
        if ["ja", "zh", "ko"].contains(JustIntlLocale.language(spec.locale)) { tail = tail.trimmingCharacters(in: .whitespaces) }
        return tail
    }

    // MARK: compact

    static let compactUnits: [(Double, String, String)] = [
        (1e12, "T", " trillion"), (1e9, "B", " billion"), (1e6, "M", " million"), (1e3, "K", " thousand"),
    ]

    /// Compact notation: scaled value, suffix index into `compactUnits` (-1: none), fraction digits.
    static func compactScale(_ a: Double) -> (value: Double, unit: Int, maxFrac: Int) {
        var idx = -1
        for (i, u) in compactUnits.enumerated() where a >= u.0 { idx = i; break }
        func round(_ v: Double) -> (Double, Int) {
            let frac = v < 10 ? 1 : 0
            let p = pow(10.0, Double(frac))
            return (((v * p).rounded()) / p, frac)
        }
        if idx < 0 { let (r, f) = round(a); return (r, -1, f) }
        var (rounded, frac) = round(a / compactUnits[idx].0)
        if rounded >= 1000 && idx > 0 {
            idx -= 1
            (rounded, frac) = round(a / compactUnits[idx].0)
        }
        return (rounded, idx, frac)
    }

    // MARK: format

    /// Number.prototype.toLocaleString / Intl.NumberFormat.prototype.format for a Double.
    func formatNumber(_ spec: JustNumberSpec, _ value: Double) -> String {
        var body: String
        if !value.isFinite {
            body = nonFinite(spec, value)
        } else if spec.notation == "engineering" && value != 0 {
            let sign = value < 0 ? numberFormatter(spec).minusSign ?? "-" : ""
            let exponent = Int((log10(abs(value)) / 3).rounded(.down)) * 3
            let mantissa = abs(value) / pow(10, Double(exponent))
            var m = spec; m.notation = "standard"; m.useGrouping = "false"; m.style = "decimal"
            var sci = spec; sci.notation = "scientific"
            let sf = numberFormatter(sci)
            var e = m; e.minFrac = 0; e.maxFrac = 0; e.minSig = nil; e.maxSig = nil; e.minInt = 1
            let es = numberFormatter(e).string(from: NSNumber(value: abs(exponent))) ?? "\(abs(exponent))"
            let expText = (exponent < 0 ? (sf.minusSign ?? "-") : "") + es
            body = sign + (numberFormatter(m).string(from: Self.decimal(mantissa)) ?? "\(mantissa)") + (sf.exponentSymbol ?? "E") + expText
        } else if spec.notation == "compact" {
            body = formatCompact(spec, value)
        } else {
            var grouping: Bool? = nil
            if spec.useGrouping == "min2" { grouping = abs(value) >= 10000 }
            let f = numberFormatter(spec, grouping: grouping)
            body = f.string(from: Self.decimal(value)) ?? "\(value)"
        }
        body = applySign(spec, body, value)
        if spec.style == "currency", spec.currencyDisplay == "name" { body += currencyName(spec, value.isFinite ? value : 2) }
        if spec.style == "unit", let unit = spec.unit { return formatUnit(spec, unit, body, value) }
        return body
    }

    /// The double as ICU sees it: its shortest round-trip decimal (1.005 stays 1.005, so
    /// percent/rounding match JSC instead of the binary expansion 1.00499999...).
    static func decimal(_ v: Double) -> NSNumber {
        if v.isFinite, v != 0, abs(v) < 1e30, abs(v) > 1e-30 {
            let d = NSDecimalNumber(string: "\(v)")
            if d != NSDecimalNumber.notANumber { return d }
        }
        return NSNumber(value: v)
    }

    private func nonFinite(_ spec: JustNumberSpec, _ value: Double) -> String {
        // The style's own text for 1 / -1 with the number run replaced by the NaN / infinity symbol
        // ("$NaN", "NaN%", "-∞"), through a plain standard-notation formatter.
        var t = spec; t.notation = "standard"; t.minSig = nil; t.maxSig = nil
        t.minFrac = 0; t.maxFrac = 0; t.minInt = 1; t.useGrouping = "false"
        if t.style == "currency", t.currencyDisplay == "name" { t.style = "decimal" }
        let f = numberFormatter(t)
        let symbol = value.isNaN ? (f.notANumberSymbol ?? "NaN") : "∞"
        let one = f.string(from: NSNumber(value: value < 0 ? -1 : 1)) ?? "1"
        var out = "", inRun = false
        for ch in one {
            let isNum = ch.unicodeScalars.first?.properties.numericType == .decimal
            if isNum { if !inRun { out += symbol; inRun = true } } else { inRun = false; out.append(ch) }
        }
        if spec.style == "currency", spec.currencyDisplay == "code" {
            // ICU puts no currency-spacing gap before a non-digit.
            if JustIntlLocale.language(spec.locale) == "en" {
                out = out.replacingOccurrences(of: "\u{00A0}", with: "").replacingOccurrences(of: "\u{202F}", with: "")
            }
        }
        return out
    }

    /// BigInt.prototype.toLocaleString: an integer decimal string (no Double rounding), up to 38 digits.
    func formatDecimalString(_ spec: JustNumberSpec, _ digits: String) -> String {
        let n = NSDecimalNumber(string: digits)
        if n == NSDecimalNumber.notANumber { return digits }
        var grouping: Bool? = nil
        if spec.useGrouping == "min2" { grouping = digits.filter { $0.isNumber }.count > 4 }
        var s = spec; if s.notation != "standard" { s.notation = "standard" }
        let body = numberFormatter(s, grouping: grouping).string(from: n) ?? digits
        return applySign(spec, body, digits.hasPrefix("-") ? -1 : (n == 0 ? 0 : 1))
    }

    private func formatCompact(_ spec: JustNumberSpec, _ value: Double) -> String {
        let lang = JustIntlLocale.language(spec.locale)
        let sign = value.sign == .minus ? (numberFormatter(spec).minusSign ?? "-") : ""
        let a = abs(value)
        if lang != "en" {
            // CLDR compact patterns for other locales through the Foundation format style
            // (short names only; ICU rounds to an integer from 100 up).
            let v = a >= 100 ? a.rounded(.toNearestOrAwayFromZero) : a
            let style = FloatingPointFormatStyle<Double>.number.notation(.compactName).locale(locale(spec.locale))
            return sign + (a == 0 ? "0" : v.formatted(style))
        }
        var std = spec; std.notation = "standard"
        func suffix(_ i: Int) -> String {
            i < 0 ? "" : (spec.compactDisplay == "long" ? Self.compactUnits[i].2 : Self.compactUnits[i].1)
        }
        if spec.digitsExplicit {
            var idx = -1
            for (i, u) in Self.compactUnits.enumerated() where a >= u.0 { idx = i; break }
            let scaled = idx >= 0 ? a / Self.compactUnits[idx].0 : a
            let t = numberFormatter(std, grouping: false).string(from: Self.decimal(scaled)) ?? "\(scaled)"
            return sign + t + suffix(idx)
        }
        // Default compact rounding: two significant digits below 100, integers from 100 up.
        func rounded(_ v: Double) -> Double {
            if v >= 100 || v == 0 { return v.rounded(.toNearestOrAwayFromZero) }
            let p = pow(10.0, 1 - floor(log10(v)))
            return (v * p).rounded(.toNearestOrAwayFromZero) / p
        }
        var idx = -1
        for (i, u) in Self.compactUnits.enumerated() where a >= u.0 { idx = i; break }
        var scaled = idx >= 0 ? a / Self.compactUnits[idx].0 : a
        if rounded(scaled) >= 1000 {
            if idx < 0 { idx = Self.compactUnits.count - 1 } else if idx > 0 { idx -= 1 }
            scaled = a / Self.compactUnits[idx].0
        }
        var cs = std
        let grouped = spec.useGrouping == "always" || (spec.useGrouping != "false" && scaled >= 10000)
        if scaled >= 99.5 { cs.minSig = nil; cs.maxSig = nil; cs.minFrac = 0; cs.maxFrac = 0 }
        else { cs.minSig = 1; cs.maxSig = 2 }
        let t = numberFormatter(cs, grouping: grouped).string(from: Self.decimal(scaled)) ?? "\(scaled)"
        return sign + t + suffix(idx)
    }

    private static func isZeroText(_ s: String) -> Bool {
        var sawDigit = false
        for u in s.unicodeScalars where u.properties.numericType == .decimal {
            sawDigit = true
            if (u.properties.numericValue ?? 0) != 0 { return false }
        }
        return sawDigit
    }

    private func applySign(_ spec: JustNumberSpec, _ text: String, _ value: Double) -> String {
        var body = text
        let f = numberFormatter(spec)
        let minus = f.minusSign ?? "-"
        let hasMinus = body.hasPrefix(minus) || body.hasPrefix("-")
        func dropMinus() {
            if body.hasPrefix(minus) { body.removeFirst(minus.count) } else if body.hasPrefix("-") { body.removeFirst() }
        }
        let zero = Self.isZeroText(body)
        switch spec.signDisplay {
        case "never":
            if hasMinus { dropMinus() }
        case "negative":
            if hasMinus && zero { dropMinus() }
        case "exceptZero":
            if zero { if hasMinus { dropMinus() } }
            else if !hasMinus && !value.isNaN { body = (f.plusSign ?? "+") + body }
        case "always":
            if !hasMinus { body = (f.plusSign ?? "+") + body }
        default: break
        }
        return body
    }

    // MARK: units

    private static let englishTimeUnits: [String: (short: (String, String), long: (String, String), narrow: String)] = [
        "day": (("day", "days"), ("day", "days"), "d"),
        "week": (("wk", "wks"), ("week", "weeks"), "w"),
        "month": (("mth", "mths"), ("month", "months"), "m"),
        "year": (("yr", "yrs"), ("year", "years"), "y"),
    ]

    private func formatUnit(_ spec: JustNumberSpec, _ unit: String, _ body: String, _ value: Double) -> String {
        // ECMA-402 §16.5.9 through CLDR (MeasurementFormatter: long = "10,000 bits",
        // short = "16 hr", narrow = "16h"), the number part from this spec's formatter.
        #if canImport(Darwin)
        if spec.notation != "compact", spec.notation != "engineering", spec.signDisplay == "auto",
           let dim = Self.foundationUnit(unit) {
            let m = MeasurementFormatter()
            let base = JustIntlLocale.baseName(spec.locale)
            m.locale = Locale(identifier: base.replacingOccurrences(of: "-", with: "_"))
            m.unitOptions = .providedUnit
            m.unitStyle = spec.unitDisplay == "long" ? .long : (spec.unitDisplay == "narrow" ? .short : .medium)
            m.numberFormatter = numberFormatter(spec)
            return m.string(from: Measurement(value: value, unit: dim))
        }
        #endif
        let one = abs(value) == 1
        if JustIntlLocale.language(spec.locale) != "en", unit == "day" || unit == "week", true {
            let w: Duration.UnitsFormatStyle.UnitWidth = spec.unitDisplay == "long" ? .wide : (spec.unitDisplay == "narrow" ? .narrow : .abbreviated)
            let units: Set<Duration.UnitsFormatStyle.Unit> = [unit == "day" ? .days : .weeks]
            let whole = !value.isFinite || abs(value) >= 1e9 || abs(value) == abs(value).rounded()
            let style = (whole ? Duration.UnitsFormatStyle(allowedUnits: units, width: w)
                               : Duration.UnitsFormatStyle(allowedUnits: units, width: w, fractionalPart: .show(length: max(1, min(spec.maxFrac, 6)))))
                .locale(locale(spec.locale))
            let sample = !value.isFinite ? 5 : (abs(value) < 1e9 ? abs(value) : 5)      // unit word for non-finite / huge
            let text = style.format(.seconds(sample * (unit == "day" ? 86400 : 604800)))
            // swap the duration's own number for this spec's formatted number
            var out = "", inRun = false, done = false
            for ch in text {
                let isNum = ch.unicodeScalars.first?.properties.numericType == .decimal
                    || (inRun && !ch.isLetter && !ch.isWhitespace)
                if isNum { if !inRun && !done { out += body; inRun = true; done = true } }
                else { inRun = false; out.append(ch) }
            }
            if done { return out }
        }
        if unit == "percent" {
            if spec.unitDisplay == "long", JustIntlLocale.language(spec.locale) == "en" { return body + " percent" }
            var ps = spec; ps.style = "percent"
            let pf = numberFormatter(ps)
            return (pf.positivePrefix ?? "") + body + (pf.positiveSuffix ?? "%")
        }
        if let t = Self.englishTimeUnits[unit], JustIntlLocale.language(spec.locale) == "en" {
            switch spec.unitDisplay {
            case "long": return body + " " + (one ? t.long.0 : t.long.1)
            case "narrow": return body + t.narrow
            default: return body + " " + (one ? t.short.0 : t.short.1)
            }
        }
        if unit.contains("-per-") {
            let p = unit.components(separatedBy: "-per-")
            return body + " " + p[0] + "/" + p[1]
        }
        return body + " " + unit
    }

    /// ECMA-402 sanctioned units Foundation knows (nil: not representable).
    static func foundationUnit(_ id: String) -> Dimension? {
        switch id {
        case "acre": return UnitArea.acres
        case "hectare": return UnitArea.hectares
        case "bit": return UnitInformationStorage.bits
        case "byte": return UnitInformationStorage.bytes
        case "kilobit": return UnitInformationStorage.kilobits
        case "kilobyte": return UnitInformationStorage.kilobytes
        case "megabit": return UnitInformationStorage.megabits
        case "megabyte": return UnitInformationStorage.megabytes
        case "gigabit": return UnitInformationStorage.gigabits
        case "gigabyte": return UnitInformationStorage.gigabytes
        case "terabit": return UnitInformationStorage.terabits
        case "terabyte": return UnitInformationStorage.terabytes
        case "petabyte": return UnitInformationStorage.petabytes
        case "celsius": return UnitTemperature.celsius
        case "fahrenheit": return UnitTemperature.fahrenheit
        case "degree": return UnitAngle.degrees
        case "millimeter": return UnitLength.millimeters
        case "centimeter": return UnitLength.centimeters
        case "meter": return UnitLength.meters
        case "kilometer": return UnitLength.kilometers
        case "inch": return UnitLength.inches
        case "foot": return UnitLength.feet
        case "yard": return UnitLength.yards
        case "mile": return UnitLength.miles
        case "mile-scandinavian": return UnitLength.scandinavianMiles
        case "milliliter": return UnitVolume.milliliters
        case "liter": return UnitVolume.liters
        case "fluid-ounce": return UnitVolume.fluidOunces
        case "gallon": return UnitVolume.gallons
        case "gram": return UnitMass.grams
        case "kilogram": return UnitMass.kilograms
        case "ounce": return UnitMass.ounces
        case "pound": return UnitMass.pounds
        case "stone": return UnitMass.stones
        case "nanosecond": return UnitDuration.nanoseconds
        case "microsecond": return UnitDuration.microseconds
        case "millisecond": return UnitDuration.milliseconds
        case "second": return UnitDuration.seconds
        case "minute": return UnitDuration.minutes
        case "hour": return UnitDuration.hours
        case "kilometer-per-hour": return UnitSpeed.kilometersPerHour
        case "mile-per-hour": return UnitSpeed.milesPerHour
        case "meter-per-second": return UnitSpeed.metersPerSecond
        case "mile-per-gallon": return UnitFuelEfficiency.milesPerGallon
        default: return nil
        }
    }

    // MARK: formatToParts

    /// formatToParts: classifies the formatted string with the formatter's own symbols.
    func numberParts(_ spec: JustNumberSpec, _ value: Double) -> [(String, String)] {
        let text = formatNumber(spec, value)
        if value.isNaN { return [("nan", text)] }
        let f = numberFormatter(spec)
        var tokens: [(String, String)] = []
        func add(_ s: String?, _ type: String) {
            guard let s, !s.isEmpty else { return }
            tokens.append((s, type))
        }
        if spec.style == "currency" {
            add(f.currencySymbol, "currency")
            add(spec.currency, "currency")
        }
        if spec.style == "percent" { add(f.percentSymbol, "percentSign") }
        if value.isInfinite { add("∞", "infinity") }
        add(f.minusSign, "minusSign"); add("-", "minusSign")
        add(f.plusSign, "plusSign"); add("+", "plusSign")
        add(f.groupingSeparator, "group")
        add(f.decimalSeparator, "decimal")
        if spec.style == "currency" {
            add(f.currencyGroupingSeparator, "group")
            add(f.currencyDecimalSeparator, "decimal")
        }
        let sci = spec.notation == "scientific" || spec.notation == "engineering"
        if sci { var ss = spec; ss.notation = "scientific"; add(numberFormatter(ss).exponentSymbol ?? "E", "exponentSeparator") }
        if spec.notation == "compact", JustIntlLocale.language(spec.locale) == "en" {
            for (_, s, long) in Self.compactUnits {
                add(long, "compact"); add(s, "compact")
            }
        }
        tokens.sort { $0.0.count > $1.0.count }

        var parts: [(String, String)] = []
        var digits = ""
        var seenDecimal = false, inExp = false
        func flushDigits() {
            guard !digits.isEmpty else { return }
            parts.append((inExp ? "exponentInteger" : (seenDecimal ? "fraction" : "integer"), digits))
            digits = ""
        }
        var literal = ""
        func flushLiteral() {
            guard !literal.isEmpty else { return }
            parts.append(("literal", literal)); literal = ""
        }
        var lastDigit = text.startIndex
        for i in text.indices where text[i].unicodeScalars.first?.properties.numericType == .decimal { lastDigit = i }
        let numeric: Set<String> = ["minusSign", "plusSign", "group", "decimal"]
        var idx = text.startIndex
        outer: while idx < text.endIndex {
            let ch = text[idx]
            if ch.unicodeScalars.first?.properties.numericType == .decimal {
                flushLiteral(); digits.append(ch)
                idx = text.index(after: idx); continue
            }
            for (lit, type) in tokens where text[idx...].hasPrefix(lit) {
                if numeric.contains(type), idx > lastDigit, lastDigit != text.startIndex || digits.isEmpty && parts.contains(where: { $0.0 == "integer" }) { continue }
                flushDigits()
                var t = type, l = lit
                if type == "compact" && l.hasPrefix(" ") { flushLiteral(); parts.append(("literal", " ")); l.removeFirst() }
                else if type == "currency" && l.hasPrefix(" ") { flushLiteral(); parts.append(("literal", " ")); l.removeFirst() }
                else { flushLiteral() }
                if type == "decimal" { seenDecimal = true }
                if type == "exponentSeparator" { inExp = true }
                if type == "minusSign" && inExp { t = "exponentMinusSign" }
                parts.append((t, l))
                idx = text.index(idx, offsetBy: lit.count)
                continue outer
            }
            flushDigits()
            literal.append(ch)
            idx = text.index(after: idx)
        }
        flushDigits()
        // Trailing text after the number of a unit / currency-name format is the unit / currency part.
        let compactTail = spec.notation == "compact" && JustIntlLocale.language(spec.locale) != "en"
        if (spec.style == "unit" || compactTail || (spec.style == "currency" && spec.currencyDisplay == "name")), !literal.isEmpty {
            let lead = literal.prefix(while: { $0 == " " })
            if !lead.isEmpty { parts.append(("literal", String(lead))) }
            let rest = String(literal.dropFirst(lead.count))
            if !rest.isEmpty { parts.append((compactTail ? "compact" : (spec.style == "unit" ? "unit" : "currency"), rest)) }
            literal = ""
        }
        flushLiteral()
        return parts
    }

    // MARK: convenience for the locale-sensitive natives (D61)

    /// Number.prototype.toLocaleString(locales, options).
    func numberToLocaleString(_ value: Double, locales: [String], options: JustIntlOptions) throws -> String {
        formatNumber(try resolveNumberSpec(locales: locales, options: options), value)
    }
}
