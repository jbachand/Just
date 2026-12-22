// IntlFormatTests — BLT-32: the Intl host formatting core, ported from JeffJS's IntlTests and
// IntlFormatStylesConformance (expected values are JavaScriptCore/ICU output).

import XCTest
@testable import Just

final class IntlFormatTests: XCTestCase {

    private let host = JustIntlHost(defaultLocale: "en-US", defaultTimeZone: "America/New_York")

    private func nf(_ locale: String, _ opts: [String: JustIntlOption] = [:]) throws -> JustNumberSpec {
        try host.resolveNumberSpec(locales: [locale], options: JustIntlOptions(opts))
    }
    private func num(_ locale: String, _ opts: [String: JustIntlOption], _ v: Double,
                     file: StaticString = #filePath, line: UInt = #line) -> String {
        do { return host.formatNumber(try nf(locale, opts), v) } catch {
            XCTFail("threw \(error)", file: file, line: line); return ""
        }
    }
    private func dtf(_ locale: String, _ opts: [String: JustIntlOption] = [:],
                     required: JustDateRequired = .any, defaults: JustDateDefaults = .date) throws -> JustDateSpec {
        try host.resolveDateSpec(locales: [locale], options: JustIntlOptions(opts), required: required, defaults: defaults)
    }
    private func date(_ locale: String, _ opts: [String: JustIntlOption], _ ms: Double,
                      required: JustDateRequired = .any, defaults: JustDateDefaults = .date,
                      file: StaticString = #filePath, line: UInt = #line) -> String {
        do { return host.formatDate(try dtf(locale, opts, required: required, defaults: defaults), ms) } catch {
            XCTFail("threw \(error)", file: file, line: line); return ""
        }
    }
    /// Date.UTC(y, m(0-based), d, h, mi, s)
    private func utc(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Double {
        var c = DateComponents(); c.year = y; c.month = m + 1; c.day = d; c.hour = h; c.minute = mi; c.second = s
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .gmt
        return cal.date(from: c)!.timeIntervalSince1970 * 1000
    }
    private func plural(_ locale: String, _ opts: [String: JustIntlOption] = [:], _ v: Double) -> String {
        host.pluralSelect(try! host.resolvePluralSpec(locales: [locale], options: JustIntlOptions(opts)), v)
    }
    private func str(_ s: String) -> JustIntlOption { .string(s) }

    // MARK: NumberFormat (IntlTests)

    func testNumberFormatBasics() {
        XCTAssertEqual(num("en-US", [:], 1234.5), "1,234.5")
        XCTAssertEqual(num("en-US", [:], 1234567.891), "1,234,567.891")
        XCTAssertEqual(num("de-DE", [:], 1234567.891), "1.234.567,891")
        XCTAssertEqual(num("en-US", ["useGrouping": .bool(false)], 1234567.5), "1234567.5")
        XCTAssertEqual(num("en-US", ["minimumFractionDigits": .number(2)], 5), "5.00")
        XCTAssertEqual(num("en-US", ["maximumFractionDigits": .number(0)], 2.5), "3")
        XCTAssertEqual(num("en-US", ["style": str("percent")], 0.256), "26%")
        XCTAssertEqual(num("en-US", ["minimumSignificantDigits": .number(3), "maximumSignificantDigits": .number(5)], 1.23456), "1.2346")
        XCTAssertEqual(num("en", [:], .nan), "NaN")
        XCTAssertEqual(num("en", ["signDisplay": str("always")], 5), "+5")
        XCTAssertEqual(num("en", [:], -.infinity), "-∞")
    }

    func testNumberFormatSignDisplayAndRounding() {
        XCTAssertEqual(num("en", ["signDisplay": str("never")], -5), "5")
        XCTAssertEqual(num("en", ["signDisplay": str("exceptZero")], 0), "0")
        XCTAssertEqual(num("en", ["signDisplay": str("exceptZero")], 3), "+3")
        XCTAssertEqual(num("en", ["signDisplay": str("negative")], -0.0001), "0")
        XCTAssertEqual(num("en", ["maximumFractionDigits": .number(0), "roundingMode": str("floor")], 2.9), "2")
        XCTAssertEqual(num("en", ["maximumFractionDigits": .number(0), "roundingMode": str("halfEven")], 2.5), "2")
        XCTAssertEqual(num("en", ["minimumIntegerDigits": .number(3)], 5), "005")
        XCTAssertEqual(num("en", ["useGrouping": str("min2")], 1234), "1234")
        XCTAssertEqual(num("en", ["useGrouping": str("min2")], 12345), "12,345")
        // spec digit defaults: maximumFractionDigits below the style default is fine
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("USD"), "maximumFractionDigits": .number(0)], 9.6), "$10")
    }

    func testNumberFormatCurrency() throws {
        let usd: [String: JustIntlOption] = ["style": str("currency"), "currency": str("USD")]
        XCTAssertEqual(num("en-US", usd, 9.99), "$9.99")
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("usd")], 1), "$1.00")
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("JPY")], 1234.5), "¥1,235")
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("EUR")], 5), "€5.00")
        XCTAssertEqual(num("de-DE", ["style": str("currency"), "currency": str("EUR")], 1234.5), "1.234,50\u{00A0}€")
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("USD"), "currencyDisplay": str("code")], 5), "USD\u{00A0}5.00")
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("USD"), "currencyDisplay": str("name")], 5), "5.00 US dollars")
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("USD"), "currencySign": str("accounting")], -5), "($5.00)")
        XCTAssertEqual(num("en-US", ["style": str("currency"), "currency": str("CAD"), "currencyDisplay": str("narrowSymbol")], 5), "$5.00")
        XCTAssertThrowsError(try nf("en", ["style": str("currency"), "currency": str("US")])) {
            XCTAssertEqual(($0 as? JustIntlError)?.kind, .range)
        }
        XCTAssertThrowsError(try nf("en", ["style": str("currency")])) {
            XCTAssertEqual(($0 as? JustIntlError)?.kind, .type)
        }
    }

    func testNumberFormatOptionErrors() {
        func kind(_ o: [String: JustIntlOption]) -> JustIntlError.Kind? {
            do { _ = try nf("en", o); return nil } catch { return (error as? JustIntlError)?.kind }
        }
        XCTAssertEqual(kind(["style": str("bogus")]), .range)
        XCTAssertEqual(kind(["minimumIntegerDigits": .number(0)]), .range)
        XCTAssertEqual(kind(["minimumFractionDigits": .number(101)]), .range)
        XCTAssertEqual(kind(["minimumFractionDigits": .number(5), "maximumFractionDigits": .number(2)]), .range)
        XCTAssertEqual(kind(["maximumSignificantDigits": .number(22)]), .range)
        XCTAssertEqual(kind(["style": str("unit")]), .type)
        XCTAssertEqual(kind(["style": str("unit"), "unit": str("furlong")]), .range)
        XCTAssertEqual(kind(["notation": str("weird")]), .range)
        XCTAssertEqual(kind(["signDisplay": str("weird")]), .range)
        XCTAssertThrowsError(try host.resolveNumberSpec(locales: ["en_US"], options: JustIntlOptions())) {
            XCTAssertEqual(($0 as? JustIntlError)?.kind, .range)
        }
    }

    func testNumberFormatCompactNotation() {
        let c: [String: JustIntlOption] = ["notation": str("compact")]
        XCTAssertEqual(num("en", c, 12345), "12K")
        let got = [999, 1000, 1234, 123456, 999999, 1500000, 1234567, 1e9, 1.5e12, -12345, 0].map { num("en", c, $0) }
        XCTAssertEqual(got.joined(separator: ","), "999,1K,1.2K,123K,1M,1.5M,1.2M,1B,1.5T,-12K,0")
        XCTAssertEqual(num("en", ["notation": str("compact"), "compactDisplay": str("long")], 1234567), "1.2 million")
        XCTAssertEqual(num("en-US", c, 5015), "5K")
    }

    func testScientificEngineeringAndUnits() {
        // reddit's feature test: scientific + unit long
        XCTAssertEqual(num("en", ["style": str("unit"), "unit": str("bit"), "unitDisplay": str("long"), "notation": str("scientific")], 1e4), "1E4 bits")
        XCTAssertEqual(num("en", ["notation": str("scientific")], 12345), "1.235E4")
        XCTAssertEqual(num("en", ["notation": str("engineering")], 12345), "12.345E3")
        XCTAssertEqual(num("en", ["notation": str("scientific")], 1e4), "1E4")
        func unit(_ u: String, _ d: String, _ v: Double) -> String {
            num("en", ["style": str("unit"), "unit": str(u), "unitDisplay": str(d)], v)
        }
        XCTAssertEqual(unit("kilobyte", "long", 2), "2 kilobytes")
        XCTAssertEqual(unit("kilobyte", "long", 1), "1 kilobyte")
        XCTAssertEqual(unit("hour", "narrow", 16), "16h")
        XCTAssertEqual(unit("mile-per-hour", "long", 3), "3 miles per hour")
        XCTAssertEqual(unit("bit", "short", 10000), "10,000 bit")
        XCTAssertEqual(unit("celsius", "short", 21), "21°C")
        XCTAssertEqual(unit("percent", "short", 5), "5%")
        XCTAssertEqual(unit("day", "long", 3), "3 days")
        XCTAssertEqual(unit("day", "long", 1), "1 day")
    }

    func testNumberPartsAndResolvedOptions() throws {
        let spec = try nf("en-US", ["style": str("currency"), "currency": str("USD")])
        let parts = host.numberParts(spec, 1234.5).map { "\($0.0):\($0.1)" }
        XCTAssertEqual(parts, ["currency:$", "integer:1", "group:,", "integer:234", "decimal:.", "fraction:50"])
        // compact notation parts keep their compact literal
        let cp = host.numberParts(try nf("en-US", ["notation": str("compact")]), 5015)
        XCTAssertTrue(cp.contains { $0.0 == "compact" })
        XCTAssertEqual(host.numberParts(try nf("en", ["signDisplay": str("always")]), -5).map { $0.0 }, ["minusSign", "integer"])
        XCTAssertEqual(host.numberParts(try nf("en", [:]), .nan).first?.0, "nan")
        let sp = host.numberParts(try nf("en", ["notation": str("scientific")]), 12345).map { $0.0 }
        XCTAssertEqual(sp, ["integer", "decimal", "fraction", "exponentSeparator", "exponentInteger"])
        let up = host.numberParts(try nf("en", ["style": str("unit"), "unit": str("kilobyte"), "unitDisplay": str("long")]), 2).map { "\($0.0):\($0.1)" }
        XCTAssertEqual(up, ["integer:2", "literal: ", "unit:kilobytes"])

        let o = Dictionary(uniqueKeysWithValues: host.resolvedNumberOptions(try nf("en-US")).map { ($0.0, $0.1) })
        XCTAssertEqual(o["locale"], str("en-US"))
        XCTAssertEqual(o["style"], str("decimal"))
        XCTAssertEqual(o["numberingSystem"], str("latn"))
        XCTAssertEqual(o["minimumFractionDigits"], .number(0))
        XCTAssertEqual(o["maximumFractionDigits"], .number(3))
        XCTAssertEqual(o["notation"], str("standard"))
        XCTAssertEqual(o["useGrouping"], str("auto"))
        XCTAssertTrue(host.resolvedNumberOptions(try nf("en-US")).allSatisfy { !$0.0.hasPrefix("_") })
    }

    func testBigIntDecimalString() throws {
        XCTAssertEqual(host.formatDecimalString(try nf("en-US"), "123456789012345678901234567890"), "123,456,789,012,345,678,901,234,567,890")
        XCTAssertEqual(host.formatDecimalString(try nf("de-DE"), "-1234567"), "-1.234.567")
    }

    // MARK: DateTimeFormat (IntlTests)

    func testDateTimeFormatComponents() {
        let sep20 = utc(2026, 8, 20, 12)      // noon UTC: Sep 20 in New York as well
        XCTAssertEqual(date("en-US", ["month": str("short"), "day": str("numeric")], sep20), "Sep 20")
        XCTAssertEqual(date("en-US", [:], sep20), "9/20/2026")
        XCTAssertEqual(date("en-US", ["weekday": str("long"), "year": str("numeric"), "month": str("long"), "day": str("numeric")], sep20),
                       "Sunday, September 20, 2026")
        let t = utc(2026, 8, 20, 18, 5)
        XCTAssertEqual(date("en-US", ["hour": str("2-digit"), "minute": str("2-digit"), "hour12": .bool(false), "timeZone": str("UTC")], t), "18:05")
        XCTAssertEqual(date("en-GB", ["dateStyle": str("short"), "timeZone": str("UTC")], t), "20/09/2026")
        XCTAssertEqual(date("en-US", ["dateStyle": str("medium"), "timeZone": str("UTC")], t), "Sep 20, 2026")
        XCTAssertEqual(date("en-US", ["timeStyle": str("short"), "timeZone": str("UTC")], t), "6:05 PM")
        XCTAssertEqual(date("de-DE", ["dateStyle": str("long"), "timeZone": str("UTC")], t), "20. September 2026")
    }

    func testDateTimeFormatToLocaleStringDefaults() {
        let t = utc(2026, 8, 20, 18, 5, 9)
        // Date.prototype.toLocaleString / DateString / TimeString defaults, WebKit ASCII spaces
        XCTAssertEqual(date("en-US", ["timeZone": str("UTC")], t, required: .any, defaults: .all), "9/20/2026, 6:05:09 PM")
        XCTAssertEqual(date("en-US", ["timeZone": str("UTC")], t, required: .date, defaults: .date), "9/20/2026")
        XCTAssertEqual(date("en-GB", ["timeZone": str("UTC")], t, required: .date, defaults: .date), "20/09/2026")
        XCTAssertEqual(date("en-US", ["timeZone": str("UTC")], t, required: .time, defaults: .time), "6:05:09 PM")
        XCTAssertEqual(date("en-US", ["timeZone": str("UTC"), "hour12": .bool(false)], t, required: .time, defaults: .time), "18:05:09")
        XCTAssertEqual(date("en-US", ["month": str("long"), "day": str("numeric"), "year": str("numeric"), "timeZone": str("UTC")], t,
                            required: .date, defaults: .date), "September 20, 2026")
        // timeZoneName alone keeps the default date (JSC: "10/6/2026, EDT")
        XCTAssertEqual(date("en-US", ["timeZone": str("America/New_York"), "timeZoneName": str("short")], utc(2026, 9, 6, 12)), "10/6/2026, EDT")
        XCTAssertThrowsError(try dtf("en", ["dateStyle": str("short"), "year": str("numeric")]))
        XCTAssertEqual(date("en-US", ["timeZone": str("UTC"), "hour": str("numeric")], t), "6 PM")
        XCTAssertFalse(date("en-US", [:], t, required: .any, defaults: .all).unicodeScalars.contains { $0.value == 0x202F })
    }

    func testDateTimeFormatResolvedOptions() throws {
        func ro(_ o: [String: JustIntlOption]) throws -> [String: String] {
            Dictionary(uniqueKeysWithValues: host.resolvedDateOptions(try dtf("en-US", o)).map { ($0.0, $0.1) })
        }
        XCTAssertEqual(try ro([:])["timeZone"], "America/New_York")
        XCTAssertEqual(try ro(["timeZone": str("UTC")])["timeZone"], "UTC")
        let r = try ro(["timeZone": str("UTC"), "month": str("short")])
        XCTAssertEqual([r["locale"], r["calendar"], r["numberingSystem"], r["timeZone"], r["month"]].compactMap { $0 }.joined(separator: ","),
                       "en-US,gregory,latn,UTC,short")
        let h = try ro(["hour": str("numeric")])
        XCTAssertEqual(h["hourCycle"], "h12"); XCTAssertEqual(h["hour12"], "true")
        XCTAssertEqual(try ro(["hour": str("numeric"), "hour12": .bool(false)])["hourCycle"], "h23")
        XCTAssertThrowsError(try dtf("en", ["timeZone": str("Not/AZone")])) { XCTAssertEqual(($0 as? JustIntlError)?.kind, .range) }
        XCTAssertThrowsError(try dtf("en", ["timeZone": str("PST")]))
        XCTAssertEqual(try ro(["timeZone": str("america/new_york")])["timeZone"], "America/New_York")
        XCTAssertEqual(try ro(["timeZone": str("gmt")])["timeZone"], "UTC")
        XCTAssertEqual(try ro(["timeZone": str("+05:30")])["timeZone"], "+05:30")
        XCTAssertEqual(date("en-US", ["timeZone": str("+05:30"), "hour": str("numeric"), "minute": str("2-digit")], utc(2026, 0, 1, 0, 0)), "5:30 AM")
    }

    func testDateTimeFormatPartsAndRange() throws {
        let spec = try dtf("en-US", ["month": str("short"), "day": str("numeric")])
        let parts = host.dateParts(spec, utc(2026, 8, 20, 12)).map { "\($0.0):\($0.1)" }
        XCTAssertEqual(parts, ["month:Sep", "literal: ", "day:20"])
        XCTAssertEqual(host.formatDateRange(spec, utc(2026, 8, 20, 12), utc(2026, 8, 20, 13)), "Sep 20")
        let r = host.formatDateRange(spec, utc(2026, 8, 20, 12), utc(2026, 8, 21, 12))
        XCTAssertTrue(r.hasPrefix("Sep 20"), r)
        XCTAssertTrue(r.contains("–"), r)
    }

    // MARK: Collator

    func testCollator() throws {
        func cmp(_ a: String, _ b: String, _ o: [String: JustIntlOption] = [:], _ loc: String = "en") -> Int {
            try! host.localeCompare(a, b, locales: [loc], options: JustIntlOptions(o))
        }
        let sorted = ["b", "a", "B"].sorted { cmp($0, $1) < 0 }
        XCTAssertEqual(sorted.joined(separator: ","), "a,b,B")
        XCTAssertEqual([cmp("a", "b"), cmp("b", "a"), cmp("a", "a")], [-1, 1, 0])
        XCTAssertEqual(cmp("a", "A", ["sensitivity": str("base")]), 0)
        XCTAssertEqual(["10", "9", "1"].sorted { cmp($0, $1, ["numeric": .bool(true)]) < 0 }.joined(separator: ","), "1,9,10")
        XCTAssertEqual(cmp("a-b", "ab", ["ignorePunctuation": .bool(true)]), 0)
        XCTAssertEqual(cmp("résumé", "resume", ["sensitivity": str("base")]), 0)
        XCTAssertEqual(cmp("résumé", "resume", ["sensitivity": str("accent")]), 1)
        XCTAssertEqual(cmp("a", "A", ["caseFirst": str("upper")]), 1)
        XCTAssertEqual(try host.resolveCollatorSpec(locales: ["en"], options: JustIntlOptions()).sensitivity, "variant")
        XCTAssertEqual(cmp("ä", "z", [:], "de"), -1)
        XCTAssertThrowsError(try host.resolveCollatorSpec(locales: ["en"], options: JustIntlOptions(["usage": str("x")])))
    }

    // MARK: PluralRules

    func testPluralRules() {
        XCTAssertEqual(plural("en", [:], 1), "one")
        XCTAssertEqual([0, 1, 2, 1.5].map { plural("en", [:], $0) }.joined(separator: ","), "other,one,other,other")
        XCTAssertEqual([1, 2, 3, 4, 11, 21].map { plural("en", ["type": str("ordinal")], $0) }.joined(separator: ","),
                       "one,two,few,other,other,one")
        XCTAssertEqual([0, 1, 2, 5, 21, 22].map { plural("ru", [:], $0) }.joined(separator: ","), "many,one,few,many,one,few")
        XCTAssertEqual([0, 1, 2].map { plural("fr", [:], $0) }.joined(separator: ","), "one,one,other")
        XCTAssertEqual([0, 1, 2, 3, 11].map { plural("ar", [:], $0) }.joined(separator: ","), "zero,one,two,few,many")
        XCTAssertEqual(plural("ja", [:], 1), "other")
        // visible fraction digits count (1.0 with minimumFractionDigits 1 is "other" in English)
        XCTAssertEqual(plural("en", ["minimumFractionDigits": .number(1)], 1), "other")
        XCTAssertEqual(plural("pl", [:], 5), "many")
        XCTAssertEqual(plural("cs", [:], 3), "few")
        XCTAssertEqual(JustIntlHost.pluralCategories(locale: "en", type: "cardinal"), ["one", "other"])
    }

    // MARK: locales

    func testLocaleCanonicalisation() throws {
        XCTAssertEqual(try JustIntlLocale.canonicalizeList(["EN-us", "fr", "en-US"]), ["en-US", "fr"])
        XCTAssertEqual(JustIntlLocale.canonicalize("zh-hant-tw"), "zh-Hant-TW")
        XCTAssertEqual(JustIntlLocale.canonicalize("en-u-nu-arab"), "en-u-nu-arab")
        XCTAssertEqual(JustIntlLocale.canonicalize("iw"), "he")
        XCTAssertNil(JustIntlLocale.canonicalize("en_US"))
        XCTAssertNil(JustIntlLocale.canonicalize("e"))
        XCTAssertNil(JustIntlLocale.canonicalize("en-"))
        XCTAssertNil(JustIntlLocale.canonicalize("en-u"))
        XCTAssertNil(JustIntlLocale.canonicalize("en-a-bbb-a-ccc"))
        XCTAssertThrowsError(try JustIntlLocale.canonicalizeList(["en_US"])) { XCTAssertEqual(($0 as? JustIntlError)?.kind, .range) }
        XCTAssertEqual(try JustIntlLocale.supportedLocalesOf(["en-US", "xx"]), ["en-US"])
        XCTAssertEqual(JustIntlLocale.baseName("en-US-u-nu-latn"), "en-US")
        XCTAssertEqual(JustIntlLocale.unicodeKeyword("en-u-nu-arab-ca-gregory", "ca"), "gregory")
        XCTAssertEqual(try host.resolveLocale(["xx", "de-DE"]), "de-DE")
        XCTAssertEqual(try host.resolveLocale([]), "en-US")
        XCTAssertEqual(try host.resolveLocale(["xx"]), "en-US")
        XCTAssertGreaterThan(TimeZone.knownTimeZoneIdentifiers.count, 10)
    }

    // MARK: rewired natives (D61 entry points)

    func testLocaleAwareNativeEntryPoints() throws {
        XCTAssertEqual(try host.numberToLocaleString(1234.5, locales: ["en-US"], options: JustIntlOptions()), "1,234.5")
        XCTAssertEqual(try host.numberToLocaleString(1234.5, locales: ["de-DE"], options: JustIntlOptions()), "1.234,5")
        XCTAssertEqual(try host.numberToLocaleString(0.256, locales: ["en-US"], options: JustIntlOptions(["style": str("percent")])), "26%")
        XCTAssertEqual(try host.numberToLocaleString(9.99, locales: ["en-US"],
                                                     options: JustIntlOptions(["style": str("currency"), "currency": str("USD")])), "$9.99")
        XCTAssertEqual(try host.dateToLocaleString(utc(2026, 8, 20, 12), locales: ["en-US"], options: JustIntlOptions(),
                                                   required: .date, defaults: .date), "9/20/2026")
        // cache reuse + teardown does not break later calls
        host.teardown()
        XCTAssertEqual(try host.numberToLocaleString(1234.5, locales: ["en-US"], options: JustIntlOptions()), "1,234.5")
    }

    /// No private APIs: Sources/Just must not resolve symbols at runtime.
    func testNoDlopenOrDlsymInSources() throws {
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { dir.deleteLastPathComponent() }
        let root = dir.appendingPathComponent("Sources/Just")
        let en = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var hits: [String] = []
        for case let u as URL in en where u.pathExtension == "swift" {
            let text = try String(contentsOf: u, encoding: .utf8)
            for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains("dlopen") || line.contains("dlsym") { hits.append("\(u.lastPathComponent):\(n + 1)") }
        }
        XCTAssertEqual(hits, [], "private-symbol lookup is forbidden")
    }

    /// Error texts verified against `jsc` (bench/just/intl_diff covers the full set).
    func testErrorMessagesMatchJSC() {
        func msg(_ f: () throws -> Void) -> String? { do { try f(); return nil } catch { return (error as? JustIntlError)?.message } }
        func nfErr(_ o: [String: JustIntlOption]) -> String? { msg { _ = try nf("en", o) } }
        XCTAssertEqual(nfErr(["style": str("bogus")]), #"style must be either "decimal", "percent", "currency", or "unit""#)
        XCTAssertEqual(nfErr(["style": str("currency")]), "currency must be a string")
        XCTAssertEqual(nfErr(["style": str("unit")]), "unit must be a string")
        XCTAssertEqual(nfErr(["currency": str("US")]), "currency is not a well-formed currency code")
        XCTAssertEqual(nfErr(["minimumFractionDigits": .number(5), "maximumFractionDigits": .number(2)]),
                       "Computed minimumFractionDigits is larger than maximumFractionDigits")
        XCTAssertEqual(nfErr(["useGrouping": str("weird")]), #"useGrouping must be either true, false, "min2", "auto", or "always""#)
        XCTAssertEqual(msg { _ = try dtf("en", ["timeZone": str("PST")]) }, "invalid time zone: PST")
        XCTAssertEqual(msg { _ = try dtf("en", ["month": str("x")]) }, #"month must be "2-digit", "numeric", "narrow", "short", or "long""#)
        XCTAssertEqual(msg { _ = try dtf("en", ["dateStyle": str("short"), "year": str("numeric")]) },
                       "dateStyle and timeStyle may not be used with other DateTimeFormat options")
        XCTAssertEqual(msg { _ = try host.resolvePluralSpec(locales: ["en"], options: JustIntlOptions(["type": str("x")])) },
                       #"type must be "cardinal" or "ordinal""#)
        XCTAssertEqual(msg { _ = try host.resolveLocale(["en_US"]) }, "invalid language tag: en_US")
    }

    // MARK: differential against JavaScriptCore (bench/just/intl_diff.sh)

    func testDifferentialAgainstJSC() throws {
        guard let casesPath = ProcessInfo.processInfo.environment["INTL_DIFF_CASES"],
              let outPath = ProcessInfo.processInfo.environment["INTL_DIFF_OUT"] else {
            throw XCTSkip("set by bench/just/intl_diff.sh")
        }
        let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: casesPath))) as! [[String: Any]]
        let h = JustIntlHost(defaultLocale: "en-US")
        func opts(_ d: Any?) -> JustIntlOptions {
            var o = JustIntlOptions()
            for (k, v) in (d as? [String: Any]) ?? [:] {
                if let s = v as? String { o[k] = .string(s) }
                else if let n = v as? NSNumber {
                    o[k] = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
                }
            }
            return o
        }
        func num(_ v: Any?) -> Double {
            if let s = v as? String {
                switch s { case "#NaN": return .nan; case "#Infinity": return .infinity
                case "#-Infinity": return -.infinity; case "#-0": return -0.0; default: return .nan }
            }
            return (v as? NSNumber)?.doubleValue ?? .nan
        }
        func loc(_ c: [String: Any]) -> [String] { [c["loc"] as! String] }
        var bad: [String] = []
        for c in cases {
            let k = c["k"] as! String
            let expRaw = c["exp"]
            var want: String
            if let e = expRaw as? [String: Any], let m = e["err"] as? String { want = "ERR " + m }
            else if let n = expRaw as? NSNumber { want = String(n.intValue) }
            else { want = (expRaw as? String) ?? "?" }
            var got: String
            do {
                switch k {
                case "nf": got = h.formatNumber(try h.resolveNumberSpec(locales: loc(c), options: opts(c["o"])), num(c["v"]))
                case "nfp":
                    got = h.numberParts(try h.resolveNumberSpec(locales: loc(c), options: opts(c["o"])), num(c["v"]))
                        .map { "\($0.0):\($0.1)" }.joined(separator: "|")
                case "nfro":
                    got = h.resolvedNumberOptions(try h.resolveNumberSpec(locales: loc(c), options: opts(c["o"])))
                        .map { "\($0.0)=\(Self.show($0.1))" }.joined(separator: "|")
                case "dtf": got = h.formatDate(try h.resolveDateSpec(locales: loc(c), options: opts(c["o"])), num(c["v"]))
                case "dtfp":
                    got = h.dateParts(try h.resolveDateSpec(locales: loc(c), options: opts(c["o"])), num(c["v"]))
                        .map { "\($0.0):\($0.1)" }.joined(separator: "|")
                case "dtfro":
                    let s = try h.resolveDateSpec(locales: loc(c), options: opts(c["o"]))
                    let r = h.resolvedDateOptions(s)
                    got = want.contains("=") ? r.map { "\($0.0)=\($0.1)" }.joined(separator: "|") : s.timeZone
                case "dtfr": got = h.formatDateRange(try h.resolveDateSpec(locales: loc(c), options: opts(c["o"])), num(c["v"]), num(c["v2"]))
                case "dls":
                    let m = c["m"] as! String
                    got = try h.dateToLocaleString(num(c["v"]), locales: loc(c), options: opts(c["o"]),
                                                   required: m == "s" ? .any : (m == "d" ? .date : .time),
                                                   defaults: m == "s" ? .all : (m == "d" ? .date : .time))
                case "col":
                    got = String(try h.localeCompare(c["a"] as! String, c["b"] as! String, locales: loc(c), options: opts(c["o"])))
                case "pr": got = h.pluralSelect(try h.resolvePluralSpec(locales: loc(c), options: opts(c["o"])), num(c["v"]))
                case "prcat":
                    let p = try h.resolvePluralSpec(locales: loc(c), options: opts(c["o"]))
                    got = JustIntlHost.pluralCategories(locale: p.locale, type: p.type).joined(separator: ",")
                case "canon": got = try JustIntlLocale.canonicalizeList([c["t"] as! String]).joined(separator: ",")
                default: got = "?kind"
                }
            } catch let e as JustIntlError {
                got = "ERR " + (e.kind == .range ? "RangeError: " : "TypeError: ") + e.message
            } catch { got = "ERR \(error)" }
            // jsc's pluralCategories are sorted by CLDR order; compare as sets
            if k == "prcat" { got = got.split(separator: ",").sorted().joined(separator: ","); want = want.split(separator: ",").sorted().joined(separator: ",") }
            if k == "dtfro", want.contains("="), !want.hasPrefix("ERR") { /* full resolvedOptions: compare as-is */ }
            if got != want {
                let desc = (try? JSONSerialization.data(withJSONObject: c.filter { $0.key != "exp" }, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                bad.append("\(k) \(desc)\n   want: \(want)\n   got:  \(got)")
            }
        }
        try (bad.joined(separator: "\n") + "\ncases \(cases.count) mismatches \(bad.count)\n")
            .write(toFile: outPath, atomically: true, encoding: .utf8)
    }

    private static func show(_ o: JustIntlOption) -> String {
        switch o {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return d == d.rounded() ? String(Int64(d)) : String(d)
        }
    }
}
