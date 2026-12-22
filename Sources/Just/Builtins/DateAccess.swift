// DateAccess.swift — BLT-26: Date.prototype getters and setters (ES §21.4.4, Annex B getYear/setYear).
// One native per kind, driven by `magic`:
//   getters  `justDateGet`: low 3 bits = field (JustDateField), bit 3 = UTC.
//   setters  `justDateSet`: low 2 bits = first field of its group, bits 2-3 = max arguments, bit 4 = UTC,
//            bit 5 = date group (year/month/day) instead of time group (hour/min/sec/ms).
// Spec order (ES2024+): thisTimeValue (brand) -> ToNumber of every PRESENT argument in order -> NaN check -> compute.
// All paths are allocation-free (fields on the stack, numbers boxed by justNumber).

import Foundation

nonisolated enum JustDateField: Int16 { case year = 0, month, date, day, hours, minutes, seconds, ms }

@inline(__always) nonisolated private func justDateFieldValue(_ f: JustDateFields, _ k: Int16) -> Int {
    switch k {
    case 0: return f.year
    case 1: return f.month
    case 2: return f.day
    case 3: return f.weekday
    case 4: return f.hour
    case 5: return f.minute
    case 6: return f.second
    default: return f.ms
    }
}

nonisolated let justDateGet: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    let t = justDateTime(o)
    if t.isNaN { return justNumber(t).bits }
    let m = justMagic(callee)
    let lt = m & 8 != 0 ? t : justDateLocal(t)
    return JustValue.int(Int32(truncatingIfNeeded: justDateFieldValue(JustDateMath.fields(lt), m & 7))).bits
}

/// getTime / valueOf.
nonisolated let justDateGetTime: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    return justNumber(justDateTime(o)).bits
}

/// getTimezoneOffset: (t - LocalTime(t)) / msPerMinute, truncated to whole minutes like JSC (LMT offsets).
nonisolated let justDateGetTimezoneOffset: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    let t = justDateTime(o)
    if t.isNaN { return justNumber(t).bits }
    let off = ((t - justDateLocal(t)) / JustDateMath.msPerMinute).rounded(.towardZero)
    return justNumber(off == 0 ? 0 : off).bits
}

/// Annex B getYear: YearFromTime(LocalTime(t)) - 1900.
nonisolated let justDateGetYear: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    let t = justDateTime(o)
    if t.isNaN { return justNumber(t).bits }
    return JustValue.int(Int32(truncatingIfNeeded: JustDateMath.fields(justDateLocal(t)).year - 1900)).bits
}

/// setTime(time): TimeClip(ToNumber(time)).
nonisolated let justDateSetTime: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    let v = justArg(argv, argc, 0)
    let d: Double
    if v.isNumber { d = v.number } else { guard let x = justToNumber(h, v) else { return JustValue.exception.bits }; d = x }
    let t = JustDateMath.timeClip(d)
    justSetDateTime(o, t)
    return justNumber(t).bits
}

/// ToNumber of the present arguments (at least one; absent first argument = undefined = NaN). false = exception.
@inline(__always) nonisolated private func justDateSetterArgs(_ h: JustHeapPtr, _ argv: UnsafeMutableRawPointer, _ argc: Int32,
                                                              max: Int, _ out: UnsafeMutablePointer<Double>) -> Int? {
    let n = Swift.max(1, Swift.min(justArgc(argc), max))
    for i in 0..<n {
        let v = justArg(argv, argc, i)
        if v.isNumber { out[i] = v.number; continue }
        guard let d = justToNumber(h, v) else { return nil }
        out[i] = d
    }
    return n
}

nonisolated let justDateSet: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    let m = Int(justMagic(callee))
    let first = m & 3, maxArgs = (m >> 2) & 3 == 0 ? 4 : (m >> 2) & 3, utc = m & 16 != 0, dateGroup = m & 32 != 0
    var t = justDateTime(o)
    var a: (Double, Double, Double, Double) = (0, 0, 0, 0)
    let nOpt = withUnsafeMutableBytes(of: &a) { justDateSetterArgs(h, argv, argc, max: maxArgs, $0.baseAddress!.assumingMemoryBound(to: Double.self)) }
    guard let n = nOpt else { return JustValue.exception.bits }
    if t.isNaN {
        // setFullYear / setUTCFullYear start from +0 (no local conversion); every other setter stays NaN.
        if !(dateGroup && first == 0) { return justNumber(t).bits }
        t = 0
    } else if !utc {
        t = justDateLocal(t)
    }
    let f = JustDateMath.fields(t)
    let newDate: Double = withUnsafeMutableBytes(of: &a) { raw in
        let args = raw.baseAddress!.assumingMemoryBound(to: Double.self)
        if dateGroup {
            var c = (Double(f.year), Double(f.month), Double(f.day))
            withUnsafeMutableBytes(of: &c) { cr in
                let p = cr.baseAddress!.assumingMemoryBound(to: Double.self)
                for i in 0..<n { p[first + i] = args[i] }
            }
            return JustDateMath.makeDate(JustDateMath.makeDay(c.0, c.1, c.2), JustDateMath.timeWithinDay(t))
        }
        var c = (Double(f.hour), Double(f.minute), Double(f.second), Double(f.ms))
        withUnsafeMutableBytes(of: &c) { cr in
            let p = cr.baseAddress!.assumingMemoryBound(to: Double.self)
            for i in 0..<n { p[first + i] = args[i] }
        }
        return JustDateMath.makeDate(JustDateMath.day(t), JustDateMath.makeTime(c.0, c.1, c.2, c.3))
    }
    let u = JustDateMath.timeClip(utc ? newDate : justDateUTC(newDate))
    justSetDateTime(o, u)
    return justNumber(u).bits
}

/// Annex B setYear(year): MakeFullYear, month/date/time kept (from +0 when the date is invalid).
nonisolated let justDateSetYear: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justDateThis(h, this) else { return JustValue.exception.bits }
    var t = justDateTime(o)
    let v = justArg(argv, argc, 0)
    let y: Double
    if v.isNumber { y = v.number } else { guard let x = justToNumber(h, v) else { return JustValue.exception.bits }; y = x }
    t = t.isNaN ? 0 : justDateLocal(t)
    let f = JustDateMath.fields(t)
    let d = JustDateMath.makeDay(justDateFullYear(y), Double(f.month), Double(f.day))
    let u = JustDateMath.timeClip(justDateUTC(JustDateMath.makeDate(d, JustDateMath.timeWithinDay(t))))
    justSetDateTime(o, u)
    return justNumber(u).bits
}

/// Setter magic: first field, max args, UTC, date group.
@inline(__always) nonisolated private func sm(_ first: Int16, _ maxArgs: Int16, utc: Bool, date: Bool) -> Int16 {
    first | (maxArgs & 3) << 2 | (utc ? 16 : 0) | (date ? 32 : 0)
}

// MARK: - Date.prototype rows (JSC order: Tests/JustTests/Golden/intrinsics.jsc.txt)

nonisolated let justDateProtoMembers: [JustMember] = [
    .method(.name("toString"), len: 0, justDateToStringFn, magic: 0),
    .method(.name("toISOString"), len: 0, justDateToISOString),
    .method(.name("toDateString"), len: 0, justDateToStringFn, magic: 1),
    .method(.name("toTimeString"), len: 0, justDateToStringFn, magic: 2),
    .method(.name("toLocaleString"), len: 0, justDateToLocale, magic: 0),
    .method(.name("toLocaleDateString"), len: 0, justDateToLocale, magic: 1),
    .method(.name("toLocaleTimeString"), len: 0, justDateToLocale, magic: 2),
    .method(.name("valueOf"), len: 0, justDateGetTime),
    .method(.name("getTime"), len: 0, justDateGetTime),
    .method(.name("getFullYear"), len: 0, justDateGet, magic: 0),
    .method(.name("getUTCFullYear"), len: 0, justDateGet, magic: 8),
    .method(.name("getMonth"), len: 0, justDateGet, magic: 1),
    .method(.name("getUTCMonth"), len: 0, justDateGet, magic: 9),
    .method(.name("getDate"), len: 0, justDateGet, magic: 2),
    .method(.name("getUTCDate"), len: 0, justDateGet, magic: 10),
    .method(.name("getDay"), len: 0, justDateGet, magic: 3),
    .method(.name("getUTCDay"), len: 0, justDateGet, magic: 11),
    .method(.name("getHours"), len: 0, justDateGet, magic: 4),
    .method(.name("getUTCHours"), len: 0, justDateGet, magic: 12),
    .method(.name("getMinutes"), len: 0, justDateGet, magic: 5),
    .method(.name("getUTCMinutes"), len: 0, justDateGet, magic: 13),
    .method(.name("getSeconds"), len: 0, justDateGet, magic: 6),
    .method(.name("getUTCSeconds"), len: 0, justDateGet, magic: 14),
    .method(.name("getMilliseconds"), len: 0, justDateGet, magic: 7),
    .method(.name("getUTCMilliseconds"), len: 0, justDateGet, magic: 15),
    .method(.name("getTimezoneOffset"), len: 0, justDateGetTimezoneOffset),
    .method(.name("getYear"), len: 0, justDateGetYear),
    .method(.name("setTime"), len: 1, justDateSetTime),
    .method(.name("setMilliseconds"), len: 1, justDateSet, magic: sm(3, 1, utc: false, date: false)),
    .method(.name("setUTCMilliseconds"), len: 1, justDateSet, magic: sm(3, 1, utc: true, date: false)),
    .method(.name("setSeconds"), len: 2, justDateSet, magic: sm(2, 2, utc: false, date: false)),
    .method(.name("setUTCSeconds"), len: 2, justDateSet, magic: sm(2, 2, utc: true, date: false)),
    .method(.name("setMinutes"), len: 3, justDateSet, magic: sm(1, 3, utc: false, date: false)),
    .method(.name("setUTCMinutes"), len: 3, justDateSet, magic: sm(1, 3, utc: true, date: false)),
    .method(.name("setHours"), len: 4, justDateSet, magic: sm(0, 0, utc: false, date: false)),   // max 0 = 4
    .method(.name("setUTCHours"), len: 4, justDateSet, magic: sm(0, 0, utc: true, date: false)),
    .method(.name("setDate"), len: 1, justDateSet, magic: sm(2, 1, utc: false, date: true)),
    .method(.name("setUTCDate"), len: 1, justDateSet, magic: sm(2, 1, utc: true, date: true)),
    .method(.name("setMonth"), len: 2, justDateSet, magic: sm(1, 2, utc: false, date: true)),
    .method(.name("setUTCMonth"), len: 2, justDateSet, magic: sm(1, 2, utc: true, date: true)),
    .method(.name("setFullYear"), len: 3, justDateSet, magic: sm(0, 3, utc: false, date: true)),
    .method(.name("setUTCFullYear"), len: 3, justDateSet, magic: sm(0, 3, utc: true, date: true)),
    .method(.name("setYear"), len: 1, justDateSetYear),
    .method(.name("toJSON"), len: 1, justDateToJSON),
    .method(.name("toUTCString"), len: 0, justDateToStringFn, magic: 3),
    .alias(.name("toGMTString"), of: .name("toUTCString")),
    .link(.name("constructor"), .dateCtor, attrs: [.w, .c]),
    .method(.atom(JA.symToPrimitive), len: 1, justDateToPrimitive, attrs: [.c]),
]
