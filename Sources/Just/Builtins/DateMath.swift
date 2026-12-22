// DateMath.swift — BLT-25: Date arithmetic, ISO + legacy parse, and text formatting.
//
// Pure logic, no engine dependency (ECMA-262 §21.4.1 + Annex B, text and accepted
// forms as JavaScriptCore's WTF date parser/formatter). Port of the pure parts of
// JeffJS `JeffJSBuiltinDate.swift` (arithmetic, parse, formatting) with these changes:
//   * no Foundation on any path here except the optional `JustSystemZone` host;
//   * byte-buffer in, byte-buffer out (no String, Array, String(format:));
//   * the local-offset cache is a plain per-runtime struct (no lock);
//   * the legacy parser follows WTF's `parseDateFromNullTerminatedCharacters`
//     (JSC accepted forms), not QuickJS's.
//
// Contract gaps (no engine yet): strings arrive as `UnsafeBufferPointer<UInt8|UInt16>`
// (Latin-1/UTF-16 code units); output goes to a caller-provided `UnsafeMutablePointer<UInt8>`
// of at least `JustDateMath.maxTextBytes`. Time zone data comes through `JustDateHost`
// (D64: `localOffsetMs(atUTC:)` and the zone's long name for `toString`).

// MARK: - Host protocol (D64)

/// Time-zone data supplied by the host. Single-threaded use; no locking is implied.
nonisolated protocol JustDateHost {
    /// Offset of local time from UTC, in ms, in effect at the UTC instant `t` (finite).
    func localOffsetMs(atUTC t: Double) -> Double
    /// Writes the zone's long name at `t` (e.g. "Eastern Daylight Time", no parentheses)
    /// into `out` (ASCII/Latin-1), returns the byte count (0 = no name). `capacity` >= 64.
    func zoneName(atUTC t: Double, into out: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int
    /// The first UTC instant after `t` at which the offset may change (+infinity: never), or nil when the host
    /// cannot tell (then only the per-minute memo is used).
    func nextTransitionMs(afterUTC t: Double) -> Double?
}

nonisolated extension JustDateHost {
    func nextTransitionMs(afterUTC t: Double) -> Double? { nil }
}

/// A fixed-offset host (UTC when `offsetMs == 0`). Used by tests and as the default.
nonisolated struct JustFixedZone: JustDateHost {
    var offsetMs: Double
    var name: StaticString
    init(offsetMs: Double = 0, name: StaticString = "Coordinated Universal Time") {
        self.offsetMs = offsetMs; self.name = name
    }
    func localOffsetMs(atUTC t: Double) -> Double { offsetMs }
    func zoneName(atUTC t: Double, into out: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int {
        let n = min(name.utf8CodeUnitCount, capacity)
        name.withUTF8Buffer { b in for i in 0..<n { out[i] = b[i] } }
        return n
    }
}

// MARK: - Per-runtime local-time state

/// Local-time conversions with a tiny per-runtime memo (4 entries keyed by UTC minute;
/// zone transitions fall on minute boundaries). Not thread-safe by design: one per runtime.
nonisolated struct JustLocalZone<H: JustDateHost> {
    var host: H
    private var k0 = Int64.min, k1 = Int64.min, k2 = Int64.min, k3 = Int64.min  // Int64: minutes exceed a 32-bit Int
    private var v0 = 0.0, v1 = 0.0, v2 = 0.0, v3 = 0.0
    private var next = 0
    // One run of constant offset [rLo, rHi) from the host's transition data: a sequence of nearby times (a loop
    // over dates) answers without the minute division or a host call.
    private var rLo = 0.0, rHi = 0.0, rOff = 0.0

    init(host: H) { self.host = host }

    /// Offset (ms) of local time from UTC at UTC instant `t`; 0 for non-finite `t`.
    @inline(__always) mutating func offsetMs(atUTC t: Double) -> Double {
        if t >= rLo && t < rHi { return rOff }
        return offsetMsSlow(atUTC: t)
    }

    @inline(never) private mutating func offsetMsSlow(atUTC t: Double) -> Double {
        if !t.isFinite { return 0 }
        let minute = Int64((t / 60_000.0).rounded(.down))
        if k0 == minute { return v0 }
        if k1 == minute { return v1 }
        if k2 == minute { return v2 }
        if k3 == minute { return v3 }
        let v = host.localOffsetMs(atUTC: t)
        if let nx = host.nextTransitionMs(afterUTC: t), nx > t { rLo = t; rHi = nx; rOff = v }
        switch next {
        case 0: k0 = minute; v0 = v
        case 1: k1 = minute; v1 = v
        case 2: k2 = minute; v2 = v
        default: k3 = minute; v3 = v
        }
        next = (next + 1) & 3
        return v
    }

    /// LocalTime(t): UTC time value -> local time value.
    mutating func localTime(_ t: Double) -> Double {
        if t.isNaN { return t }
        return t + offsetMs(atUTC: t)
    }

    /// UTC(t): local time value -> UTC time value. Skipped (gap) and repeated (overlap)
    /// local times use the offset in effect *before* the transition (ES2023 §21.4.1.26).
    mutating func utc(_ t: Double) -> Double {
        if !t.isFinite { return Double.nan }
        let day = 86_400_000.0
        let before = offsetMs(atUTC: t - day - offsetGuess(t))
        let after = offsetMs(atUTC: t + day - offsetGuess(t))
        if before == after { return t - before }
        // A transition is within a day of t: pick the candidate that round-trips.
        let ub = t - before
        if offsetMs(atUTC: ub) == before { return ub }
        let ua = t - after
        if offsetMs(atUTC: ua) == after { return ua }
        return ub   // gap: offset before the transition
    }
    private mutating func offsetGuess(_ t: Double) -> Double { offsetMs(atUTC: t) }
}

// MARK: - Fields

nonisolated struct JustDateFields {
    var year: Int, month: Int /* 0-11 */, day: Int /* 1-31 */, weekday: Int /* 0=Sun */
    var hour: Int, minute: Int, second: Int, ms: Int
}

nonisolated struct JustParsedDate {
    /// Time value as if the fields were UTC, already shifted by any explicit offset.
    /// NaN when the string is not a date. When `isLocal`, `value` must go through `utc(_:)`.
    var value: Double
    var isLocal: Bool
}

// MARK: - Pure arithmetic (ECMA-262 §21.4.1)

nonisolated enum JustDateMath {
    static let msPerDay = 86_400_000.0
    static let msPerHour = 3_600_000.0
    static let msPerMinute = 60_000.0
    static let msPerSecond = 1000.0
    static let maxTimeValue = 8.64e15
    /// Output buffer size sufficient for every formatter here (zone name capped at 100 bytes).
    static let maxTextBytes = 192

    // MARK: Spec functions on Double

    @inline(__always) static func day(_ t: Double) -> Double { (t / msPerDay).rounded(.down) }

    @inline(__always) static func timeWithinDay(_ t: Double) -> Double {
        let r = t.truncatingRemainder(dividingBy: msPerDay)
        return r < 0 ? r + msPerDay : r
    }

    static func daysInYear(_ y: Double) -> Double {
        if y.truncatingRemainder(dividingBy: 4) != 0 { return 365 }
        if y.truncatingRemainder(dividingBy: 100) != 0 { return 366 }
        if y.truncatingRemainder(dividingBy: 400) != 0 { return 365 }
        return 366
    }

    @inline(__always) static func dayFromYear(_ y: Double) -> Double {
        365.0 * (y - 1970.0) + ((y - 1969.0) / 4.0).rounded(.down)
            - ((y - 1901.0) / 100.0).rounded(.down) + ((y - 1601.0) / 400.0).rounded(.down)
    }

    @inline(__always) static func timeFromYear(_ y: Double) -> Double { msPerDay * dayFromYear(y) }

    /// Fields of a finite time value with |t| <= 8.64e15 (every clipped value), integer arithmetic.
    static func fields(_ t: Double) -> JustDateFields {
        // Int64 throughout (arm64_32 has a 32-bit Int; time values reach 8.64e15); the fields fit an Int.
        let ti = Int64(t)
        var days = ti / 86_400_000
        var rem = ti % 86_400_000
        if rem < 0 { rem += 86_400_000; days -= 1 }
        var wd = (days + 4) % 7
        if wd < 0 { wd += 7 }
        // Howard Hinnant's civil_from_days.
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return JustDateFields(year: Int(y), month: Int(m - 1), day: Int(d), weekday: Int(wd),
                              hour: Int(rem / 3_600_000), minute: Int((rem / 60_000) % 60),
                              second: Int((rem / 1000) % 60), ms: Int(rem % 1000))
    }

    static func yearFromTime(_ t: Double) -> Double { Double(fields(t).year) }
    static func monthFromTime(_ t: Double) -> Double { Double(fields(t).month) }
    static func dateFromTime(_ t: Double) -> Double { Double(fields(t).day) }
    static func weekDay(_ t: Double) -> Double {
        let r = (day(t) + 4).truncatingRemainder(dividingBy: 7)
        return r < 0 ? r + 7 : r
    }
    static func hourFromTime(_ t: Double) -> Double {
        let r = (t / msPerHour).rounded(.down).truncatingRemainder(dividingBy: 24)
        return r < 0 ? r + 24 : r
    }
    static func minFromTime(_ t: Double) -> Double {
        let r = (t / msPerMinute).rounded(.down).truncatingRemainder(dividingBy: 60)
        return r < 0 ? r + 60 : r
    }
    static func secFromTime(_ t: Double) -> Double {
        let r = (t / msPerSecond).rounded(.down).truncatingRemainder(dividingBy: 60)
        return r < 0 ? r + 60 : r
    }
    static func msFromTime(_ t: Double) -> Double {
        let r = t.truncatingRemainder(dividingBy: msPerSecond)
        return r < 0 ? r + msPerSecond : r
    }

    static func makeTime(_ hour: Double, _ min: Double, _ sec: Double, _ ms: Double) -> Double {
        if !(hour.isFinite && min.isFinite && sec.isFinite && ms.isFinite) { return Double.nan }
        return hour.rounded(.towardZero) * msPerHour + min.rounded(.towardZero) * msPerMinute
            + sec.rounded(.towardZero) * msPerSecond + ms.rounded(.towardZero)
    }

    static func makeDay(_ year: Double, _ month: Double, _ date: Double) -> Double {
        if !(year.isFinite && month.isFinite && date.isFinite) { return Double.nan }
        let y = year.rounded(.towardZero), m = month.rounded(.towardZero), dt = date.rounded(.towardZero)
        let ym = y + (m / 12.0).rounded(.down)
        if abs(ym) > 1_000_000 { return Double.nan }   // far beyond ±275,760 years; keeps Int math safe
        var mn = m.truncatingRemainder(dividingBy: 12)
        if mn < 0 { mn += 12 }
        let leap: Double = daysInYear(ym) == 366 ? 1 : 0
        let mi = Int(mn)
        let off: Double
        switch mi {
        case 0: off = 0
        case 1: off = 31
        case 2: off = 59 + leap
        case 3: off = 90 + leap
        case 4: off = 120 + leap
        case 5: off = 151 + leap
        case 6: off = 181 + leap
        case 7: off = 212 + leap
        case 8: off = 243 + leap
        case 9: off = 273 + leap
        case 10: off = 304 + leap
        default: off = 334 + leap
        }
        return dayFromYear(ym) + off + dt - 1
    }

    @inline(__always) static func makeDate(_ day: Double, _ time: Double) -> Double {
        if !(day.isFinite && time.isFinite) { return Double.nan }
        let tv = day * msPerDay + time
        return tv.isFinite ? tv : Double.nan
    }

    /// TimeClip: NaN outside ±8.64e15, else ToIntegerOrInfinity with -0 -> +0.
    @inline(__always) static func timeClip(_ t: Double) -> Double {
        if !t.isFinite || abs(t) > maxTimeValue { return Double.nan }
        return t.rounded(.towardZero) + 0
    }

    static func isLeapYear(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }
    static func daysInMonth(_ y: Int, _ m1: Int /* 1-12 */) -> Int {
        switch m1 {
        case 2: return isLeapYear(y) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    // MARK: - Parsing

    /// Date.parse over a Latin-1 string. NaN when unrecognised.
    static func parse<H: JustDateHost>(_ s: UnsafeBufferPointer<UInt8>, zone: inout JustLocalZone<H>) -> Double {
        finish(parseFields(s), &zone)
    }
    /// Date.parse over UTF-16 code units.
    static func parse<H: JustDateHost>(_ s: UnsafeBufferPointer<UInt16>, zone: inout JustLocalZone<H>) -> Double {
        finish(parseFields(s), &zone)
    }
    private static func finish<H: JustDateHost>(_ p: JustParsedDate, _ zone: inout JustLocalZone<H>) -> Double {
        if p.value.isNaN { return p.value }
        return timeClip(p.isLocal ? zone.utc(p.value) : p.value)
    }

    static func parseFields(_ s: UnsafeBufferPointer<UInt8>) -> JustParsedDate { parseGeneric(s) }
    static func parseFields(_ s: UnsafeBufferPointer<UInt16>) -> JustParsedDate { parseGeneric(s) }

    private static let nanDate = JustParsedDate(value: Double.nan, isLocal: false)

    /// JSC order: strict ES5/ISO first, then the legacy (RFC-2822/US) parser.
    private static func parseGeneric<C: FixedWidthInteger & UnsignedInteger>(_ s: UnsafeBufferPointer<C>) -> JustParsedDate {
        var n = s.count
        // Null-terminated semantics: a NUL ends the string; trim is done by the grammars.
        for i in 0..<n where s[i] == 0 { n = i; break }
        var sc = Scan<C>(p: s.baseAddress, n: n)
        if let iso = parseISO(&sc) { return iso }
        var scl = Scan<C>(p: s.baseAddress, n: n)
        if let iso = parseISO(&scl, lenient: true) { return iso }
        var sc2 = Scan<C>(p: s.baseAddress, n: n)
        let legacy = parseLegacy(&sc2)
        if !legacy.value.isNaN { return legacy }
        var sc3 = Scan<C>(p: s.baseAddress, n: n)
        return parseReorderedLegacyMonth(&sc3)
    }

    private struct Scan<C: FixedWidthInteger & UnsignedInteger> {
        let p: UnsafePointer<C>?
        let n: Int
        var i = 0
        init(p: UnsafePointer<C>?, n: Int) { self.p = p; self.n = n }
        @inline(__always) var cur: Int { i < n ? Int(truncatingIfNeeded: p![i]) : 0 }
        @inline(__always) func at(_ k: Int) -> Int { i + k < n ? Int(truncatingIfNeeded: p![i + k]) : 0 }
        @inline(__always) var atEnd: Bool { i >= n }
        @inline(__always) mutating func adv() { i += 1 }
    }

    @inline(__always) private static func isDigit(_ c: Int) -> Bool { c >= 0x30 && c <= 0x39 }
    @inline(__always) private static func isSpace(_ c: Int) -> Bool {
        c == 0x20 || (c >= 0x09 && c <= 0x0D) || c == 0xA0 || c == 0xFEFF || c == 0x2028 || c == 0x2029
    }
    @inline(__always) private static func lower(_ c: Int) -> Int { (c >= 0x41 && c <= 0x5A) ? c | 0x20 : c }

    /// Fixed-width digit run (exactly `count` digits).
    private static func fixed<C>(_ s: inout Scan<C>, _ count: Int) -> Int? {
        var v = 0
        for _ in 0..<count {
            let c = s.cur
            if !isDigit(c) { return nil }
            v = v * 10 + (c - 0x30); s.adv()
        }
        return v
    }

    /// Run of 1+ digits (strtol-like), nil when none or absurdly long.
    private static func digits<C>(_ s: inout Scan<C>, max maxCount: Int = 12, min minCount: Int = 1) -> Int? {
        var v = 0, n = 0
        while isDigit(s.cur) {
            if n >= maxCount { break }
            v = v * 10 + (s.cur - 0x30); n += 1; s.adv()
        }
        return n >= minCount ? v : nil
    }

    /// ISO 8601 / ES5 form as JSC accepts it, nil when not ISO. `lenient` is JSC's second pass:
    /// "Y-M[-D][ HH:MM[:SS]]" with 1-2 digit month/day, local time, and no zone designator.
    private static func parseISO<C>(_ s: inout Scan<C>, lenient: Bool = false) -> JustParsedDate? {
        while isSpace(s.cur) { s.adv() }   // JSC skips leading whitespace
        var year: Int
        if s.cur == 0x2B || s.cur == 0x2D {
            let neg = s.cur == 0x2D; s.adv()
            guard let y = digits(&s) else { return nil }
            if neg && y == 0 { return nil }   // "-000000" is invalid
            year = neg ? -y : y
        } else {
            guard let y = digits(&s) else { return nil }
            year = y
        }
        var month = 1, dayN = 1
        var sawMonth = false
        if s.cur == 0x2D {
            s.adv()
            guard let m = digits(&s, max: lenient ? 2 : 2, min: lenient ? 1 : 2) else { return nil }
            month = m; sawMonth = true
            if s.cur == 0x2D {
                s.adv()
                guard let d = digits(&s, max: 2, min: lenient ? 1 : 2) else { return nil }
                dayN = d
            }
        }
        _ = sawMonth
        if month < 1 || month > 12 || dayN < 1 || dayN > daysInMonth(year, month) { return nil }
        var hour = 0, minute = 0, second = 0, ms = 0
        var local = lenient
        var offsetMin = 0
        if !s.atEnd {
            // 'T' (WebKit also takes a space between date and time).
            let sep = s.cur
            if sep != (lenient ? 0x20 : 0x54) && !(sep == 0x20 && !lenient) { return nil }
            s.adv()
            guard let h = digits(&s, max: 2, min: lenient ? 1 : 2), s.cur == 0x3A else { return nil }
            s.adv()
            guard let mi = digits(&s, max: 2, min: 2) else { return nil }
            hour = h; minute = mi
            if s.cur == 0x3A {
                s.adv()
                guard let se = digits(&s, max: 2, min: 2) else { return nil }
                second = se
                if s.cur == 0x2E && !lenient {
                    s.adv()
                    if !isDigit(s.cur) { return nil }
                    var scale = 100
                    while isDigit(s.cur) {
                        if scale > 0 { ms += (s.cur - 0x30) * scale; scale /= 10 }   // truncate to ms
                        s.adv()
                    }
                }
            }
            if lenient {
                // no zone designator allowed
            } else if s.cur == 0x5A {
                s.adv()
            } else if s.cur == 0x2B || s.cur == 0x2D {
                let sg = s.cur == 0x2D ? -1 : 1
                s.adv()
                guard let th = digits(&s, max: 2, min: 2) else { return nil }
                var tm = 0
                if s.cur == 0x3A {
                    s.adv()
                    guard let m2 = digits(&s, max: 2, min: 2) else { return nil }
                    tm = m2
                } else {
                    guard let m2 = digits(&s, max: 2, min: 2) else { return nil }   // "+0530"
                    tm = m2
                }
                if th > 23 || tm > 59 { return nil }
                offsetMin = sg * (th * 60 + tm)
            } else {
                local = true
            }
            if !s.atEnd { return nil }
            if hour > 24 || minute > 59 || second > 60 { return nil }
            if hour == 24 && (minute != 0 || second != 0 || ms != 0) { return nil }
        } else if lenient && !sawMonth {
            return nil
        }
        let dv = makeDay(Double(year), Double(month - 1), Double(dayN))
        let tv = makeTime(Double(hour), Double(minute), Double(second), Double(ms))
        let t = makeDate(dv, tv) - Double(offsetMin) * msPerMinute
        return JustParsedDate(value: t, isLocal: local)
    }

    // ---- Legacy (JSC `parseDateFromNullTerminatedCharacters`) ----

    private static func skipSpacesAndComments<C>(_ s: inout Scan<C>) {
        var nesting = 0
        while !s.atEnd {
            let c = s.cur
            if c == 0x28 { nesting += 1 }
            else if c == 0x29 && nesting > 0 { nesting -= 1 }
            else if nesting == 0 && !isSpace(c) { break }
            s.adv()
        }
    }

    /// strtol-like: optional leading spaces and sign, decimal digits. nil when no digits or > 1e9.
    private static func parseLong<C>(_ s: inout Scan<C>) -> Int? {
        var j = s.i
        while j < s.n && isSpace(Int(truncatingIfNeeded: s.p![j])) { j += 1 }
        var neg = false
        if j < s.n {
            let c = Int(truncatingIfNeeded: s.p![j])
            if c == 0x2B || c == 0x2D { neg = c == 0x2D; j += 1 }
        }
        let start = j
        var v: Int64 = 0  // Int64: arm64_32 has a 32-bit Int
        while j < s.n {
            let c = Int(truncatingIfNeeded: s.p![j])
            if !isDigit(c) { break }
            v = v * 10 + Int64(c - 0x30)
            if v > 1_000_000_000_000 { return nil }
            j += 1
        }
        if j == start { return nil }
        guard let r = Int(exactly: neg ? -v : v) else { return nil }  // beyond Int (32-bit): no valid date
        s.i = j
        return r
    }

    /// Month index of the word at the cursor (first three letters, case-insensitive), or -1.
    private static func findMonth<C>(_ s: Scan<C>) -> Int {
        let a = lower(s.at(0)), b = lower(s.at(1)), c = lower(s.at(2))
        if a == 0 || b == 0 || c == 0 { return -1 }
        switch (a, b, c) {
        case (0x6A, 0x61, 0x6E): return 0    // jan
        case (0x66, 0x65, 0x62): return 1    // feb
        case (0x6D, 0x61, 0x72): return 2    // mar
        case (0x61, 0x70, 0x72): return 3    // apr
        case (0x6D, 0x61, 0x79): return 4    // may
        case (0x6A, 0x75, 0x6E): return 5    // jun
        case (0x6A, 0x75, 0x6C): return 6    // jul
        case (0x61, 0x75, 0x67): return 7    // aug
        case (0x73, 0x65, 0x70): return 8    // sep
        case (0x6F, 0x63, 0x74): return 9    // oct
        case (0x6E, 0x6F, 0x76): return 10   // nov
        case (0x64, 0x65, 0x63): return 11   // dec
        default: return -1
        }
    }

    /// Case-insensitive prefix match of ASCII `word` at the cursor; advances on success.
    private static func eat<C>(_ s: inout Scan<C>, _ word: StaticString) -> Bool {
        let n = word.utf8CodeUnitCount
        var ok = true
        word.withUTF8Buffer { w in
            for k in 0..<n where lower(s.at(k)) != Int(w[k]) { ok = false; break }
        }
        if ok { s.i += n }
        return ok
    }

    /// Named zone offsets JSC knows, in minutes (cursor advanced past the name), else nil.
    private static func namedZone<C>(_ s: inout Scan<C>) -> Int? {
        if eat(&s, "utc") || eat(&s, "gmt") { return 0 }
        if eat(&s, "ut") { return 0 }
        if eat(&s, "est") { return -300 }
        if eat(&s, "edt") { return -240 }
        if eat(&s, "cst") { return -360 }
        if eat(&s, "cdt") { return -300 }
        if eat(&s, "mst") { return -420 }
        if eat(&s, "mdt") { return -360 }
        if eat(&s, "pst") { return -480 }
        if eat(&s, "pdt") { return -420 }
        return nil
    }

    private static func parseLegacy<C>(_ s: inout Scan<C>) -> JustParsedDate {
        skipSpacesAndComments(&s)
        var month = -1
        var wordStart = s
        // Words before the first number (weekday, month name).
        while !s.atEnd && !isDigit(s.cur) {
            if isSpace(s.cur) || s.cur == 0x28 {
                if s.i - wordStart.i >= 3 { month = findMonth(wordStart) }
                skipSpacesAndComments(&s)
                wordStart = s
            } else {
                s.adv()
            }
        }
        // Missing delimiter between month and day ("January29").
        if month == -1 && wordStart.i != s.i { month = findMonth(wordStart) }
        skipSpacesAndComments(&s)
        if s.atEnd { return nanDate }

        guard var dayN = parseLong(&s) else { return nanDate }
        if dayN < 0 { return nanDate }
        var year: Int? = nil
        if s.atEnd {
            // "Jan 1": a month name and a day with no year defaults to 2000 (JSC).
            if month < 0 || dayN > 31 { return nanDate }
            year = 2000
        } else
        if dayN > 31 {
            // YYYY/MM/DD
            if s.cur != 0x2F { return nanDate }
            s.adv()
            if s.atEnd { return nanDate }
            year = dayN
            guard let m = parseLong(&s) else { return nanDate }
            month = m - 1
            if s.cur != 0x2F { return nanDate }
            s.adv()
            if s.atEnd { return nanDate }
            guard let d = parseLong(&s) else { return nanDate }
            dayN = d
        } else if s.cur == 0x2F && month == -1 {
            // MM/DD/YYYY
            s.adv()
            month = dayN - 1
            guard let d = parseLong(&s) else { return nanDate }
            dayN = d
            if dayN < 1 || dayN > 31 { return nanDate }
            if s.cur == 0x2F {
                s.adv()
                if s.atEnd { return nanDate }
                guard let y = parseLong(&s) else { return nanDate }
                year = y
            } else {
                return nanDate   // "9/20" has no year: JSC rejects
            }
        } else {
            if s.cur == 0x2D { s.adv() }
            skipSpacesAndComments(&s)
            if s.cur == 0x2C { s.adv() }
            if month == -1 {
                // "12 Jan 2000": the month name follows the day.
                month = findMonth(s)
                if month == -1 { return nanDate }
                while !s.atEnd && s.cur != 0x2D && s.cur != 0x2C && !isSpace(s.cur) { s.adv() }
                if s.atEnd { return nanDate }
                if s.cur != 0x2D && s.cur != 0x2F && s.cur != 0x2C && !isSpace(s.cur) { return nanDate }
                s.adv()
            }
        }
        if month < 0 || month > 11 { return nanDate }

        var yearIsHour = false
        if year == nil {
            let save = s
            guard let y = parseLong(&s) else { return nanDate }
            if s.cur == 0x3A { s = save; yearIsHour = true; year = 2000 } else { year = y }
        }

        guard let year else { return nanDate }
        return finishLegacyDate(&s, month: month, day: dayN, year: year, yearIsHour: yearIsHour)
    }

    private static func skipLegacyFieldSeparator<C>(_ s: inout Scan<C>) -> Bool {
        let start = s.i
        skipSpacesAndComments(&s)
        if s.cur == 0x2C {
            s.adv()
            skipSpacesAndComments(&s)
        }
        return s.i != start
    }

    @inline(__always) private static func isLegacyLetter(_ c: Int) -> Bool {
        lower(c) >= 0x61 && lower(c) <= 0x7A
    }

    /// Optional compatibility forms with an explicit month name and two unsigned numbers. The existing
    /// legacy parse gets priority, including its numeric-slash dates and missing-year default.
    private static func parseReorderedLegacyMonth<C>(_ s: inout Scan<C>) -> JustParsedDate {
        skipSpacesAndComments(&s)
        let weekdays: [StaticString] = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        if weekdays.contains(where: { eat(&s, $0) }) {
            while isLegacyLetter(s.cur) { s.adv() }
            guard skipLegacyFieldSeparator(&s) else { return nanDate }
        }
        var month = -1
        var first: Int?, second: Int?
        for field in 0..<3 {
            if isDigit(s.cur), let number = parseLong(&s) {
                if first == nil { first = number }
                else if second == nil { second = number }
                else { return nanDate }
            } else {
                guard month < 0 else { return nanDate }
                month = findMonth(s)
                guard month >= 0 else { return nanDate }
                while isLegacyLetter(s.cur) { s.adv() }
            }
            if field < 2 && !skipLegacyFieldSeparator(&s) { return nanDate }
        }
        guard let first, let second, month >= 0 else { return nanDate }
        let (day, year) = first > 31 ? (second, first) : (first, second)
        return finishLegacyDate(&s, month: month, day: day, year: year, yearIsHour: false)
    }

    private static func finishLegacyDate<C>(_ s: inout Scan<C>, month: Int, day dayN: Int,
                                             year: Int, yearIsHour: Bool) -> JustParsedDate {
        var year = year
        var yearIsHour = yearIsHour
        var hour = 0, minute = 0, second = 0
        var hadTime = false
        if !s.atEnd {
            if !yearIsHour {
                let c = s.cur
                if !(isSpace(c) || c == 0x2C) { return nanDate }
                s.adv()
            }
            skipSpacesAndComments(&s)
            if isDigit(s.cur) {
                guard let h = parseLong(&s) else { return nanDate }
                if s.cur != 0x3A { return nanDate }
                s.adv()
                guard let mi = parseLong(&s) else { return nanDate }
                hour = h; minute = mi; hadTime = true
                if s.cur == 0x3A {
                    s.adv()
                    guard let se = parseLong(&s) else { return nanDate }
                    second = se
                }
                if !s.atEnd && !isSpace(s.cur) { return nanDate }
                skipSpacesAndComments(&s)
                var ampm = false
                if lower(s.cur) == 0x61 && lower(s.at(1)) == 0x6D {          // AM
                    if hour > 12 { return nanDate }
                    if hour == 12 { hour = 0 }
                    s.i += 2; ampm = true
                } else if lower(s.cur) == 0x70 && lower(s.at(1)) == 0x6D {   // PM
                    if hour > 12 { return nanDate }
                    if hour != 12 { hour += 12 }
                    s.i += 2; ampm = true
                }
                if ampm && !s.atEnd && !isSpace(s.cur) { return nanDate }
            }
        }
        skipSpacesAndComments(&s)
        if yearIsHour && isDigit(s.cur) {   // "Jan 1 10:00 2001": the year follows the time
            guard let y = parseLong(&s) else { return nanDate }
            year = y; yearIsHour = false
        }

        var local = true
        var offsetMin = 0
        if !s.atEnd {
            var sawGMT = false
            if eat(&s, "gmt") || eat(&s, "utc") { local = false; sawGMT = true }
            if s.cur == 0x2B || s.cur == 0x2D {
                if !sawGMT && !hadTime { return nanDate }
                guard let o = parseLong(&s) else { return nanDate }
                if o < -9959 || o > 9959 { return nanDate }
                let sg = o < 0 ? -1 : 1
                let ao = abs(o)
                if s.cur == 0x3A {
                    s.adv()
                    guard let o2 = parseLong(&s) else { return nanDate }
                    offsetMin = (ao * 60 + o2) * sg
                } else if ao < 24 {
                    offsetMin = ao * 60 * sg
                } else {
                    offsetMin = ((ao / 100) * 60 + (ao % 100)) * sg
                }
                local = false
            } else if let z = namedZone(&s) {
                local = false; offsetMin = z
            }
            skipSpacesAndComments(&s)
            if yearIsHour && isDigit(s.cur) {
                guard let y = parseLong(&s) else { return nanDate }
                year = y; yearIsHour = false
                skipSpacesAndComments(&s)
            }
            if !s.atEnd { return nanDate }   // trailing garbage
        }

        var y = year
        if y >= 0 && y < 100 { y += y < 50 ? 2000 : 1900 }
        if dayN < 1 || dayN > 31 || hour < 0 || hour > 23 || minute < 0 || minute > 59
            || second < 0 || second > 59 { return nanDate }
        let dv = makeDay(Double(y), Double(month), Double(dayN))
        let tv = makeTime(Double(hour), Double(minute), Double(second), 0)
        let t = makeDate(dv, tv) - Double(offsetMin) * msPerMinute
        return JustParsedDate(value: t, isLocal: local)
    }

    // MARK: - Formatting (byte buffers)

    private static let dayNames: StaticString = "SunMonTueWedThuFriSat"
    private static let monthNames: StaticString = "JanFebMarAprMayJunJulAugSepOctNovDec"

    @inline(__always) private static func put(_ out: UnsafeMutablePointer<UInt8>, _ n: inout Int, _ c: UInt8) {
        out[n] = c; n += 1
    }
    private static func putLit(_ out: UnsafeMutablePointer<UInt8>, _ n: inout Int, _ s: StaticString) {
        s.withUTF8Buffer { b in for c in b { out[n] = c; n += 1 } }
    }
    private static func putName(_ out: UnsafeMutablePointer<UInt8>, _ n: inout Int, _ table: StaticString, _ idx: Int) {
        table.withUTF8Buffer { b in for k in 0..<3 { out[n] = b[idx * 3 + k]; n += 1 } }
    }
    /// Zero-padded decimal, at least `width` digits.
    private static func putNum(_ out: UnsafeMutablePointer<UInt8>, _ n: inout Int, _ v: Int, _ width: Int) {
        var digits = 1, t = v
        while t >= 10 { t /= 10; digits += 1 }
        let total = max(width, digits)
        var k = total - 1, x = v
        while k >= 0 { out[n + k] = UInt8(0x30 + x % 10); x /= 10; k -= 1 }
        n += total
    }
    /// Spec year form for toString/toUTCString: "-" for negatives, then >= 4 digits.
    private static func putYear(_ out: UnsafeMutablePointer<UInt8>, _ n: inout Int, _ y: Int) {
        if y < 0 { put(out, &n, 0x2D) }
        putNum(out, &n, abs(y), 4)
    }
    private static let invalid: StaticString = "Invalid Date"

    private static func putDatePart(_ out: UnsafeMutablePointer<UInt8>, _ n: inout Int, _ f: JustDateFields) {
        putName(out, &n, dayNames, f.weekday); put(out, &n, 0x20)
        putName(out, &n, monthNames, f.month); put(out, &n, 0x20)
        putNum(out, &n, f.day, 2); put(out, &n, 0x20)
        putYear(out, &n, f.year)
    }
    private static func putTimePart<H: JustDateHost>(_ out: UnsafeMutablePointer<UInt8>, _ n: inout Int,
                                                     _ f: JustDateFields, offsetMs: Double, t: Double,
                                                     _ zone: inout JustLocalZone<H>) {
        putNum(out, &n, f.hour, 2); put(out, &n, 0x3A)
        putNum(out, &n, f.minute, 2); put(out, &n, 0x3A)
        putNum(out, &n, f.second, 2)
        putLit(out, &n, " GMT")
        let om = Int((offsetMs / msPerMinute).rounded(.towardZero))
        put(out, &n, om < 0 ? 0x2D : 0x2B)
        putNum(out, &n, abs(om) / 60, 2); putNum(out, &n, abs(om) % 60, 2)
        let nameCap = 100
        let name = out + n + 2
        let len = zone.host.zoneName(atUTC: t, into: name, capacity: nameCap)
        if len > 0 {
            put(out, &n, 0x20); put(out, &n, 0x28)
            n += min(len, nameCap)
            put(out, &n, 0x29)
        }
    }

    /// Date.prototype.toString: "Tue Dec 09 2026 13:30:00 GMT-0500 (Eastern Standard Time)".
    static func formatToString<H: JustDateHost>(_ t: Double, zone: inout JustLocalZone<H>,
                                                into out: UnsafeMutablePointer<UInt8>) -> Int {
        var n = 0
        if t.isNaN { putLit(out, &n, invalid); return n }
        let off = zone.offsetMs(atUTC: t)
        let f = fields(t + off)
        putDatePart(out, &n, f); put(out, &n, 0x20)
        putTimePart(out, &n, f, offsetMs: off, t: t, &zone)
        return n
    }

    /// Date.prototype.toDateString: "Tue Dec 09 2026".
    static func formatToDateString<H: JustDateHost>(_ t: Double, zone: inout JustLocalZone<H>,
                                                    into out: UnsafeMutablePointer<UInt8>) -> Int {
        var n = 0
        if t.isNaN { putLit(out, &n, invalid); return n }
        putDatePart(out, &n, fields(t + zone.offsetMs(atUTC: t)))
        return n
    }

    /// Date.prototype.toTimeString: "13:30:00 GMT-0500 (Eastern Standard Time)".
    static func formatToTimeString<H: JustDateHost>(_ t: Double, zone: inout JustLocalZone<H>,
                                                    into out: UnsafeMutablePointer<UInt8>) -> Int {
        var n = 0
        if t.isNaN { putLit(out, &n, invalid); return n }
        let off = zone.offsetMs(atUTC: t)
        putTimePart(out, &n, fields(t + off), offsetMs: off, t: t, &zone)
        return n
    }

    /// Date.prototype.toUTCString / toGMTString: "Tue, 09 Dec 2026 18:30:00 GMT".
    static func formatToUTCString(_ t: Double, into out: UnsafeMutablePointer<UInt8>) -> Int {
        var n = 0
        if t.isNaN { putLit(out, &n, invalid); return n }
        let f = fields(t)
        putName(out, &n, dayNames, f.weekday); putLit(out, &n, ", ")
        putNum(out, &n, f.day, 2); put(out, &n, 0x20)
        putName(out, &n, monthNames, f.month); put(out, &n, 0x20)
        putYear(out, &n, f.year); put(out, &n, 0x20)
        putNum(out, &n, f.hour, 2); put(out, &n, 0x3A)
        putNum(out, &n, f.minute, 2); put(out, &n, 0x3A)
        putNum(out, &n, f.second, 2)
        putLit(out, &n, " GMT")
        return n
    }

    /// Date.prototype.toISOString. Returns -1 for NaN (caller throws RangeError "Invalid Date").
    static func formatToISOString(_ t: Double, into out: UnsafeMutablePointer<UInt8>) -> Int {
        if t.isNaN { return -1 }
        let f = fields(t)
        var n = 0
        if f.year >= 0 && f.year <= 9999 {
            putNum(out, &n, f.year, 4)
        } else {
            put(out, &n, f.year < 0 ? 0x2D : 0x2B)
            putNum(out, &n, abs(f.year), 6)
        }
        put(out, &n, 0x2D); putNum(out, &n, f.month + 1, 2)
        put(out, &n, 0x2D); putNum(out, &n, f.day, 2)
        put(out, &n, 0x54); putNum(out, &n, f.hour, 2)
        put(out, &n, 0x3A); putNum(out, &n, f.minute, 2)
        put(out, &n, 0x3A); putNum(out, &n, f.second, 2)
        put(out, &n, 0x2E); putNum(out, &n, f.ms, 3)
        put(out, &n, 0x5A)
        return n
    }
}

// MARK: - System zone host (Foundation; the only Foundation use in this file)

#if canImport(Foundation)
import Foundation

/// Host backed by `TimeZone.current`. Name lookups are cached per (zone id, dst) by the caller's
/// runtime (this struct holds two small slots).
nonisolated struct JustSystemZone: JustDateHost {
    private let tz: TimeZone
    init(_ tz: TimeZone = justSystemTimeZone) { self.tz = tz }

    func localOffsetMs(atUTC t: Double) -> Double {
        Double(tz.secondsFromGMT(for: Date(timeIntervalSince1970: t / 1000.0))) * 1000.0
    }

    func nextTransitionMs(afterUTC t: Double) -> Double? {
        guard let d = tz.nextDaylightSavingTimeTransition(after: Date(timeIntervalSince1970: t / 1000.0)) else {
            return Double.infinity
        }
        return d.timeIntervalSince1970 * 1000.0
    }

    func zoneName(atUTC t: Double, into out: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int {
        let date = Date(timeIntervalSince1970: t / 1000.0)
        let dst = tz.isDaylightSavingTime(for: date)
        guard var name = tz.localizedName(for: dst ? .daylightSaving : .standard, locale: Locale.current)
        else { return 0 }
        // JSC (ICU) quirks seen against the real jsc: UTC is "Coordinated Universal Time", and the
        // London/Dublin family has no long standard name (prints "GMT+00:00", every year).
        switch tz.identifier {
        case "GMT":
            // Foundation reports TZ=UTC as "GMT" too; JSC tells them apart. Only an explicit TZ=GMT keeps
            // "Greenwich Mean Time".
            let e = ProcessInfo.processInfo.environment["TZ"]
            if e != "GMT" && e != "Etc/GMT" { name = "Coordinated Universal Time" }
        case "UTC", "Etc/UTC", "Etc/UCT", "UCT", "Etc/Universal", "Universal", "Etc/Zulu", "Zulu":
            name = "Coordinated Universal Time"
        case "Europe/London", "Europe/Dublin", "Europe/Belfast", "Europe/Jersey", "Europe/Guernsey",
             "Europe/Isle_of_Man", "GB", "GB-Eire", "Eire":
            if !dst { name = "GMT+00:00" }
        default: break
        }
        var n = 0
        for b in name.utf8 where n < capacity { out[n] = b; n += 1 }
        return n
    }
}
#endif
