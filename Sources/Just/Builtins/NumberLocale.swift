// NumberLocale.swift — BLT-21: Number.prototype.toLocaleString and BigInt.prototype.toLocaleString over the BLT-32
// Intl host (ECMA-402 §16.4.1 / §20.1.3.x: `new Intl.NumberFormat(locales, options).format(x)`). The heap has no
// Intl host slot (frozen contract), so the natives use one JustIntlHost per thread (one JS thread per runtime; the
// host only caches Locale/NumberFormatter objects). BLT-33 (Intl bindings) should give the runtime its own host and
// share CanonicalizeLocaleList / the option reads below with Intl.NumberFormat.
//
// Errors: a JustIntlError is thrown with its (JSC-worded) message; a locale list element that is neither a string
// nor an object throws JSC's "locale value must be a string or object"; null locales/options are ToObject failures.

import Foundation

/// The calling thread's Intl host (lazily made).
nonisolated func justThreadIntlHost() -> JustIntlHost {
    let d = Thread.current.threadDictionary
    if let host = d["JustIntlHost.BLT21"] as? JustIntlHost { return host }
    let host = JustIntlHost()
    d["JustIntlHost.BLT21"] = host
    return host
}

/// Swift text of a string value (borrowed).
@inline(__always) nonisolated private func justSwiftText(_ v: JustValue) -> String { justStringCellToSwift(v.strPtr) }

/// CanonicalizeLocaleList's input reading (ECMA-402 9.2.1, canonicalization is the host's): nil = exception.
nonisolated func justReadLocaleList(_ h: JustHeapPtr, _ locales: JustValue) -> [String]? {
    if locales.isUndefined { return [] }
    if locales.isString { return [justSwiftText(locales)] }
    if !locales.isObj {
        if locales.isNull { _ = justThrowNotAnObject(h, locales); return nil }
        let o = justToObject(h, locales)
        if o.isException { return nil }
        justFree(h, o)
        return []                                  // a primitive wrapper has no length: an empty list
    }
    if let r = justIntlRecordIf(locales, .locale) { return [r.localeID.tag] }     // BLT-33: an Intl.Locale = its tag
    let o = locales.objPtr
    let lv = justGet(h, o, JA.length)
    if lv.isException { return nil }
    defer { justFree(h, lv) }
    guard let len = justToLength(h, lv) else { return nil }
    var out: [String] = []
    var k: Int64 = 0
    while k < len {
        let a = justIndexAtom(h, UInt32(truncatingIfNeeded: k))
        let has = justHas(h, o, a)
        if has < 0 { return nil }
        if has == 1 {
            let v = justGet(h, o, a)
            if v.isException { return nil }
            defer { justFree(h, v) }
            if v.isString { out.append(justSwiftText(v)) }
            else if let r = justIntlRecordIf(v, .locale) { out.append(r.localeID.tag) }
            else if v.isObj {
                let s = justToString(h, v)
                if s.isException { return nil }
                out.append(justSwiftText(s)); justFree(h, s)
            } else { _ = justThrow(h, .typeError, .localeValueType); return nil }
        }
        k += 1
    }
    return out
}

/// The NumberFormat options in the order InitializeNumberFormat reads them. `kind`: 0 string, 1 number, 2 useGrouping.
nonisolated let justNumberFormatOptionKeys: [(String, UInt8)] = [
    ("localeMatcher", 0), ("numberingSystem", 0), ("style", 0), ("currency", 0), ("currencyDisplay", 0),
    ("currencySign", 0), ("unit", 0), ("unitDisplay", 0), ("notation", 0), ("minimumIntegerDigits", 1),
    ("minimumFractionDigits", 1), ("maximumFractionDigits", 1), ("minimumSignificantDigits", 1),
    ("maximumSignificantDigits", 1), ("roundingIncrement", 1), ("roundingMode", 0), ("roundingPriority", 0),
    ("trailingZeroDisplay", 0), ("compactDisplay", 0), ("useGrouping", 2), ("signDisplay", 0),
]

/// Reads a NumberFormat options bag (undefined = empty; anything else ToObject). nil = exception.
nonisolated func justReadNumberFormatOptions(_ h: JustHeapPtr, _ options: JustValue) -> JustIntlOptions? {
    var opts = JustIntlOptions()
    if options.isUndefined { return opts }
    if options.isNull { _ = justThrowNotAnObject(h, options); return nil }
    let ov = justToObject(h, options)
    if ov.isException { return nil }
    defer { justFree(h, ov) }
    for (key, kind) in justNumberFormatOptionKeys {
        let v = justGet(h, ov.objPtr, justAtom(h, key))
        if v.isException { return nil }
        defer { justFree(h, v) }
        if v.isUndefined { continue }
        switch kind {
        case 1:
            guard let d = justToNumber(h, v) else { return nil }
            opts[key] = .number(d)
        case 2:
            if v.isBool { opts[key] = .bool(v.bits == JustValue.trueValue.bits) }
            else if !justToBoolean(v) { opts[key] = .bool(false) }
            else {
                let s = justToString(h, v)
                if s.isException { return nil }
                opts[key] = .string(justSwiftText(s)); justFree(h, s)
            }
        default:
            let s = justToString(h, v)
            if s.isException { return nil }
            opts[key] = .string(justSwiftText(s)); justFree(h, s)
        }
    }
    return opts
}

@inline(never) nonisolated func justThrowIntlError(_ h: JustHeapPtr, _ e: Error) -> UInt64 {
    if let ie = e as? JustIntlError { return justThrow(h, ie.kind == .range ? .rangeError : .typeError, ie.message).bits }
    return justThrow(h, .rangeError, "\(e)").bits
}

/// Number.prototype.toLocaleString([locales [, options]]).
nonisolated let justNumberToLocaleString: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let x = justThisNumber(this) else { return justThrowThisNotNumber(h, this) }
    guard let locales = justReadLocaleList(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    guard let opts = justReadNumberFormatOptions(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    do {
        let s = try justThreadIntlHost().numberToLocaleString(x.number, locales: locales, options: opts)
        return justNewString(h, s).bits
    } catch { return justThrowIntlError(h, error) }
}

/// BigInt.prototype.toLocaleString([locales [, options]]): the exact decimal digits through the formatter
/// (NSDecimalNumber holds 38 digits; longer values in a standard decimal spec are grouped by hand with the
/// locale's separator).
nonisolated let justBigIntToLocaleString: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let x = justThisBigInt(this) else { return justThrow(h, .typeError, .bigintThisValue).bits }
    guard let locales = justReadLocaleList(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    guard let opts = justReadNumberFormatOptions(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    let dv = justBigIntToString(h, x, radix: 10)
    if dv.isException { return dv.bits }
    let digits = justSwiftText(dv)
    justFree(h, dv)
    let host = justThreadIntlHost()
    do {
        let spec = try host.resolveNumberSpec(locales: locales, options: opts)
        let count = digits.utf8.count - (digits.hasPrefix("-") ? 1 : 0)
        if count > 38 && spec.style == "decimal" && spec.notation == "standard" && spec.useGrouping != "false" {
            let sep = host.numberFormatter(spec).groupingSeparator ?? ","
            let neg = digits.hasPrefix("-")
            let body = Array(neg ? digits.dropFirst() : Substring(digits))
            var out = neg ? (host.numberFormatter(spec).minusSign ?? "-") : ""
            for (i, c) in body.enumerated() {
                if i > 0 && (body.count - i) % 3 == 0 { out += sep }
                out.append(c)
            }
            return justNewString(h, out).bits
        }
        if spec.notation != "standard" {                       // scientific / engineering / compact: rounded anyway
            return justNewString(h, host.formatNumber(spec, Double(digits) ?? .nan)).bits
        }
        return justNewString(h, host.formatDecimalString(spec, digits)).bits
    } catch { return justThrowIntlError(h, error) }
}
