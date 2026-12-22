// DateText.swift — BLT-26: Date text methods. toString / toDateString / toTimeString / toUTCString (toGMTString)
// format into a stack buffer through BLT-25's byte formatters (zone suffix from JustSystemZone: JSC/ICU names,
// "(Eastern Standard Time)"), toISOString throws RangeError "Invalid Date". toLocale{,Date,Time}String read
// `locales` / `options` the way ECMA-402 CreateDateTimeFormat does (locale list validated first, then the option
// names in spec order: hour12 ToBoolean, fractionalSecondDigits ToNumber, the rest ToString) and format through the
// BLT-32 Intl host (D61); host errors become RangeError / TypeError with the host's (JSC-worded) text.

import Foundation

/// The text of time value `t` in form `magic` (0 toString, 1 toDateString, 2 toTimeString, 3 toUTCString). Owned.
nonisolated func justDateString(_ h: JustHeapPtr, _ t: Double, magic: Int16) -> JustValue {
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: JustDateMath.maxTextBytes) { buf in
        let out = buf.baseAddress!
        let z = justDateState()
        let n: Int
        switch magic {
        case 0: n = JustDateMath.formatToString(t, zone: &z.pointee.zone, into: out)
        case 1: n = JustDateMath.formatToDateString(t, zone: &z.pointee.zone, into: out)
        case 2: n = JustDateMath.formatToTimeString(t, zone: &z.pointee.zone, into: out)
        default: n = JustDateMath.formatToUTCString(t, into: out)
        }
        return justNewStringLatin1(h, out, n)
    }
}

nonisolated let justDateToStringFn: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    return justDateString(h, justDateTime(o), magic: justMagic(callee)).bits
}

nonisolated let justDateToISOString: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: JustDateMath.maxTextBytes) { buf -> UInt64 in
        let n = JustDateMath.formatToISOString(justDateTime(o), into: buf.baseAddress!)
        if n < 0 { return justThrow(h, .rangeError, .invalidDate).bits }
        return justNewStringLatin1(h, buf.baseAddress!, n).bits
    }
}

// MARK: - toLocale*String (ECMA-402 §20.4)

/// ToString(v) as a Swift string, nil = exception.
nonisolated private func justDateSwiftString(_ h: JustHeapPtr, _ v: JustValue) -> String? {
    let s = justToString(h, v)
    if s.isException { return nil }
    defer { justFree(h, s) }
    return justToSwiftString(h, s) ?? ""
}

/// The DateTimeFormat option names in the order CreateDateTimeFormat reads them (jsc-observed).
nonisolated let justDateOptionNames: [StaticString] = [
    "localeMatcher", "calendar", "numberingSystem", "hour12", "hourCycle", "timeZone", "weekday", "era", "year",
    "month", "day", "dayPeriod", "hour", "minute", "second", "fractionalSecondDigits", "timeZoneName",
    "formatMatcher", "dateStyle", "timeStyle",
]

/// Reads the options bag. nil = exception.
nonisolated func justDateOptions(_ h: JustHeapPtr, _ v: JustValue) -> JustIntlOptions? {
    var opts = JustIntlOptions()
    if v.isUndefined { return opts }
    if v.isNull { _ = justThrowNotAnObject(h, v); return nil }
    let ov = justToObject(h, v)
    if ov.isException { return nil }
    defer { justFree(h, ov) }
    for name in justDateOptionNames {
        let x = justGet(h, ov.objPtr, justStaticAtom(h, name))
        if x.isException { return nil }
        defer { justFree(h, x) }
        if x.isUndefined { continue }
        let key = name.description
        switch key {
        case "hour12": opts[key] = .bool(justToBoolean(x))
        case "fractionalSecondDigits":
            guard let d = justToNumber(h, x) else { return nil }
            opts[key] = .number(d)
        default:
            guard let s = justDateSwiftString(h, x) else { return nil }
            opts[key] = .string(s)
        }
    }
    return opts
}

/// magic 0 toLocaleString (any/all), 1 toLocaleDateString (date/date), 2 toLocaleTimeString (time/time).
nonisolated let justDateToLocale: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    let t = justDateTime(o)
    if t.isNaN { return justNewStringASCII(h, "Invalid Date").bits }
    let required: JustDateRequired, defaults: JustDateDefaults
    switch justMagic(callee) {
    case 1: required = .date; defaults = .date
    case 2: required = .time; defaults = .time
    default: required = .any; defaults = .all
    }
    do {
        let spec = try justIntlDateSpec(h, locales: justArg(argv, argc, 0), options: justArg(argv, argc, 1),
                                       required: required, defaults: defaults)
        return justNewString(h, justIntlHost().formatDate(spec, t)).bits
    } catch { return justIntlFail(h, error) }
}
