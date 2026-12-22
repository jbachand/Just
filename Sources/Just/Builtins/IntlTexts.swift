// IntlTexts.swift — BLT-33: jsc's Intl error texts (every one a `rt.intl.*` probe in Scripts/just_jsc_probes.js,
// checked by IntlBuiltinTests.testErrorTextsMatchCapture) and the constructor statics rows.

import Foundation

nonisolated enum JustIntlText {
    /// "<method> called on value that's not a <type>" (rt.intl.notA, rt.intl.notASegments)
    static func notA(_ method: String, _ type: String) -> String { "\(method) called on value that's not a \(type)" }
    /// "<name> is not a well-formed <what> value" (rt.intl.illFormed*)
    static func illFormed(_ name: String, _ what: String) -> String { "\(name) is not a well-formed \(what) value" }
    static let optionsNotObject = "options argument is not an object or undefined"              // rt.intl.optionsNotObject
    static let unknownSupportedKey = "Unknown key for Intl.supportedValuesOf"                   // rt.intl.unknownKey
    static let startOrEndUndefined = "start or end is undefined"                                // rt.intl.startOrEnd
    static let numbersOutOfRange = "Passed numbers are out of range"                            // rt.intl.numbersRange
    static let dateNotFinite = "date value is not finite in DateTimeFormat format()"            // rt.intl.dateNotFinite
    static let startOrEndDateUndefined = "startDate or endDate is undefined"                    // rt.intl.startOrEndDate
    static let dateOutOfRange = "Passed date is out of range"                                   // rt.intl.dateRange
    static let numberNotFinite = "number argument must be finite"                               // rt.intl.numberNotFinite
    static let badUnit = "unit argument is not a recognized unit type"                          // rt.intl.badUnit
    static let listNonString = "Iterable passed to ListFormat includes non String"              // rt.intl.listNonString
    static let typeUndefined = "type must not be undefined"                                     // rt.intl.typeUndefined
    static let notRegion = "argument is not a region subtag"                                    // rt.intl.notRegion
    static let notScript = "argument is not a script subtag"                                    // rt.intl.notScript
    static let notCurrency = "argument is not a well-formed currency code"                      // rt.intl.notCurrency
    static let notCalendar = "argument is not a calendar code"                                  // rt.intl.notCalendar
    static let notDateTimeField = "argument is not a dateTimeField code"                        // rt.intl.notDateTimeField
    static let notLanguage = "argument is not a language id"                                    // rt.intl.notLanguage
    static let localeFirstArg = "First argument to Intl.Locale must be a string or an object"   // rt.intl.localeFirstArg
    static let localeInvalidTag = "invalid language tag"                                        // rt.intl.localeInvalidTag

    /// (probe id, text) for the capture test.
    static let probed: [(String, String)] = [
        ("rt.intl.notA", notA("Intl.Collator.prototype.resolvedOptions", "Collator")),
        ("rt.intl.notASegments", notA("%Segments.prototype%.containing", "Segments")),
        ("rt.intl.optionsNotObject", optionsNotObject), ("rt.intl.unknownKey", unknownSupportedKey),
        ("rt.intl.illFormedCollation", illFormed("collation", "collation")),
        ("rt.intl.illFormedNu", illFormed("numberingSystem", "numbering system")),
        ("rt.intl.illFormedCalendar", illFormed("calendar", "calendar")),
        ("rt.intl.illFormedRegion", illFormed("region", "region")),
        ("rt.intl.illFormedLanguage", illFormed("language", "language")),
        ("rt.intl.illFormedScript", illFormed("script", "script")),
        ("rt.intl.illFormedFw", illFormed("firstDayOfWeek", "firstDayOfWeek")),
        ("rt.intl.startOrEnd", startOrEndUndefined), ("rt.intl.numbersRange", numbersOutOfRange),
        ("rt.intl.dateNotFinite", dateNotFinite), ("rt.intl.startOrEndDate", startOrEndDateUndefined),
        ("rt.intl.dateRange", dateOutOfRange), ("rt.intl.numberNotFinite", numberNotFinite), ("rt.intl.badUnit", badUnit),
        ("rt.intl.listNonString", listNonString), ("rt.intl.typeUndefined", typeUndefined),
        ("rt.intl.notRegion", notRegion), ("rt.intl.notScript", notScript), ("rt.intl.notCurrency", notCurrency),
        ("rt.intl.notCalendar", notCalendar), ("rt.intl.notDateTimeField", notDateTimeField),
        ("rt.intl.notLanguage", notLanguage), ("rt.intl.localeFirstArg", localeFirstArg),
        ("rt.intl.localeInvalidTag", localeInvalidTag),
    ]
}

/// A constructor's statics in jsc order: supportedLocalesOf, then length / name / prototype.
nonisolated func justIntlStatics(_ name: StaticString, _ len: Int32, _ proto: JustIntrinsic, supported: Bool = true) -> [JustMember] {
    var m: [JustMember] = []
    if supported { m.append(.method(.name("supportedLocalesOf"), len: 1, justIntlSupportedLocalesOf)) }
    m.append(.constant(.name("length"), .int(len), attrs: [.c]))
    m.append(.constant(.name("name"), .string(name), attrs: [.c]))
    m.append(.link(.name("prototype"), proto, attrs: []))
    return m
}
