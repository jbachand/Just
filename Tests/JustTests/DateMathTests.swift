// DateMathTests — BLT-25. Expected values are spec / JSC results (computed independently of the code).
import XCTest
import Foundation
@testable import Just

/// US-Eastern-like host: offset -5h, -4h between two fixed UTC instants (2000-04-02T07:00Z .. 2000-10-29T06:00Z).
private struct StepZone: JustDateHost {
    func localOffsetMs(atUTC t: Double) -> Double {
        (t >= 954658800000 && t < 972799200000) ? -4 * 3_600_000 : -5 * 3_600_000
    }
    func zoneName(atUTC t: Double, into out: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int {
        let isDst = localOffsetMs(atUTC: t) == -4 * 3_600_000
        let s = isDst ? "Eastern Daylight Time" : "Eastern Standard Time"
        var n = 0; for b in s.utf8 { out[n] = b; n += 1 }; return n
    }
}

final class DateMathTests: XCTestCase {
    typealias M = JustDateMath
    let nan = Double.nan

    private func parse<H: JustDateHost>(_ s: String, _ z: inout JustLocalZone<H>) -> Double {
        var a = Array(s.utf8)
        return a.withUnsafeMutableBufferPointer { M.parse(UnsafeBufferPointer($0), zone: &z) }
    }
    private func parseUTC(_ s: String) -> Double {
        var z = JustLocalZone(host: JustFixedZone())
        return parse(s, &z)
    }
    private func str(_ f: (UnsafeMutablePointer<UInt8>) -> Int) -> String {
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: M.maxTextBytes)
        defer { buf.deallocate() }
        let n = max(0, f(buf))
        return String(decoding: UnsafeBufferPointer(start: buf, count: n), as: UTF8.self)
    }
    private func iso(_ t: Double) -> String { str { M.formatToISOString(t, into: $0) } }
    private func utcStr(_ t: Double) -> String { str { M.formatToUTCString(t, into: $0) } }

    func testFieldsAndEpoch() {
        let f = M.fields(0)
        XCTAssertEqual([f.year, f.month, f.day, f.weekday, f.hour], [1970, 0, 1, 4, 0])
        let g = M.fields(-1)
        XCTAssertEqual([g.year, g.month, g.day, g.hour, g.minute, g.second, g.ms], [1969, 11, 31, 23, 59, 59, 999])
        let h = M.fields(951782400000 + 86_400_000 - 1)   // 2000-02-29T23:59:59.999Z (leap)
        XCTAssertEqual([h.year, h.month, h.day, h.weekday], [2000, 1, 29, 2])
        XCTAssertEqual(M.yearFromTime(8.64e15), 275760)
        XCTAssertEqual(M.yearFromTime(-8.64e15), -271821)
    }

    func testMakeDayTimeDate() {
        XCTAssertEqual(M.makeDate(M.makeDay(2000, 0, 1), 0), 946684800000)
        XCTAssertEqual(M.makeDay(2000, 12, 1), M.makeDay(2001, 0, 1))      // month overflow
        XCTAssertEqual(M.makeDay(2000, -1, 1), M.makeDay(1999, 11, 1))     // month underflow
        XCTAssertEqual(M.makeDay(2001, 1, 29), M.makeDay(2001, 2, 1))      // day overflow
        XCTAssertTrue(M.makeDay(nan, 0, 1).isNaN)
        XCTAssertTrue(M.makeDay(1e20, 0, 1).isNaN)
        XCTAssertTrue(M.makeTime(.infinity, 0, 0, 0).isNaN)
        XCTAssertEqual(M.makeTime(1.9, 2.9, 3.9, 4.9), 3_600_000 + 120_000 + 3000 + 4)
        XCTAssertEqual(M.makeTime(-1.9, 0, 0, 0), -3_600_000)
        XCTAssertTrue(M.makeDate(.infinity, 0).isNaN)
    }

    func testTimeClip() {
        XCTAssertEqual(M.timeClip(8.64e15), 8.64e15)
        XCTAssertTrue(M.timeClip(8.64e15 + 1).isNaN)
        XCTAssertTrue(M.timeClip(.nan).isNaN)
        XCTAssertEqual(M.timeClip(1.9), 1)
        XCTAssertEqual(M.timeClip(-1.9), -1)
        XCTAssertEqual(M.timeClip(-0.0).sign, .plus)
    }

    func testISOString() {
        XCTAssertEqual(iso(0), "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(iso(8.64e15), "+275760-09-13T00:00:00.000Z")
        XCTAssertEqual(iso(-8.64e15), "-271821-04-20T00:00:00.000Z")
        XCTAssertEqual(iso(-62198755200000), "-000001-01-01T00:00:00.000Z")
        XCTAssertEqual(iso(-62167219200000), "0000-01-01T00:00:00.000Z")
        XCTAssertEqual(iso(1e12 + 123), "2001-09-09T01:46:40.123Z")
        XCTAssertEqual(iso(nan), "")   // -1: caller throws RangeError "Invalid Date"
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: M.maxTextBytes); defer { buf.deallocate() }
        XCTAssertEqual(M.formatToISOString(nan, into: buf), -1)
    }

    func testUTCString() {
        XCTAssertEqual(utcStr(0), "Thu, 01 Jan 1970 00:00:00 GMT")
        XCTAssertEqual(utcStr(1e12), "Sun, 09 Sep 2001 01:46:40 GMT")
        XCTAssertEqual(utcStr(nan), "Invalid Date")
        XCTAssertEqual(utcStr(-62198755200000), "Fri, 01 Jan -0001 00:00:00 GMT")
    }

    func testToStringFamily() {
        var z = JustLocalZone(host: StepZone())
        // 2000-01-01T00:00Z is 1999-12-31 19:00 EST.
        XCTAssertEqual(str { M.formatToString(946684800000, zone: &z, into: $0) },
                       "Fri Dec 31 1999 19:00:00 GMT-0500 (Eastern Standard Time)")
        XCTAssertEqual(str { M.formatToDateString(946684800000, zone: &z, into: $0) }, "Fri Dec 31 1999")
        XCTAssertEqual(str { M.formatToTimeString(946684800000, zone: &z, into: $0) },
                       "19:00:00 GMT-0500 (Eastern Standard Time)")
        // 2000-07-01T12:00Z is 08:00 EDT.
        XCTAssertEqual(str { M.formatToString(962452800000, zone: &z, into: $0) },
                       "Sat Jul 01 2000 08:00:00 GMT-0400 (Eastern Daylight Time)")
        XCTAssertEqual(str { M.formatToString(nan, zone: &z, into: $0) }, "Invalid Date")
        var u = JustLocalZone(host: JustFixedZone(offsetMs: 5.5 * 3_600_000, name: "India Standard Time"))
        XCTAssertEqual(str { M.formatToString(0, zone: &u, into: $0) },
                       "Thu Jan 01 1970 05:30:00 GMT+0530 (India Standard Time)")
    }

    func testISOParse() {
        XCTAssertEqual(parseUTC("2000-01-01"), 946684800000)
        XCTAssertEqual(parseUTC("2000-01"), 946684800000)
        XCTAssertEqual(parseUTC("2000"), 946684800000)
        XCTAssertEqual(parseUTC("2000-01-01T00:00:00Z"), 946684800000)
        XCTAssertEqual(parseUTC("2000-01-01T00:00Z"), 946684800000)
        XCTAssertEqual(parseUTC("2000-01-01T00:00:00.5+01:00"), 946684800500 - 3_600_000)
        XCTAssertEqual(parseUTC("2000-01-01T00:00:00.123456Z"), 946684800123)
        XCTAssertEqual(parseUTC("2000-01-01T24:00:00Z"), 946684800000 + 86_400_000)
        XCTAssertEqual(parseUTC("+275760-09-13T00:00:00.000Z"), 8.64e15)
        XCTAssertTrue(parseUTC("+275760-09-13T00:00:00.001Z").isNaN)
        XCTAssertEqual(parseUTC("-000001-01-01T00:00:00Z"), -62198755200000)
        XCTAssertTrue(parseUTC("-000000-01-01T00:00:00Z").isNaN)
        XCTAssertTrue(parseUTC("2000-13-01").isNaN)
        XCTAssertTrue(parseUTC("2000-02-30").isNaN)
        XCTAssertTrue(parseUTC("2001-02-29").isNaN)
        XCTAssertEqual(parseUTC("2000-02-29"), 951782400000)
        XCTAssertTrue(parseUTC("2000-01-01T24:00:01Z").isNaN)
        XCTAssertTrue(parseUTC("2000-01-01T10:60Z").isNaN)
        XCTAssertTrue(parseUTC("2000-01-01T10Z").isNaN)
        XCTAssertTrue(parseUTC("").isNaN)
        XCTAssertTrue(parseUTC("foo").isNaN)
    }

    func testISOLocalVsUTC() {
        var z = JustLocalZone(host: JustFixedZone(offsetMs: -5 * 3_600_000))
        XCTAssertEqual(parse("2000-01-01", &z), 946684800000)                    // date-only: UTC
        XCTAssertEqual(parse("2000-01-01T00:00:00", &z), 946684800000 + 18_000_000)  // date-time: local
        XCTAssertEqual(parse("2000-01-01 00:00", &z), 946684800000 + 18_000_000)
        XCTAssertEqual(parse("2000-01-01T00:00:00Z", &z), 946684800000)
    }

    func testLegacyParse() {
        let jan1 = 946684800000.0
        XCTAssertEqual(parseUTC("Sat, 01 Jan 2000 00:00:00 GMT"), jan1)
        XCTAssertEqual(parseUTC("Sat Jan 01 2000 00:00:00 GMT+0000 (Coordinated Universal Time)"), jan1)
        XCTAssertEqual(parseUTC("Jan 1 2000 00:00:00 GMT+0100"), jan1 - 3_600_000)
        XCTAssertEqual(parseUTC("Jan 1, 2000 01:00 GMT+01:00"), jan1)
        XCTAssertEqual(parseUTC("1 January 2000"), jan1)
        XCTAssertEqual(parseUTC("January 1, 2000"), jan1)
        XCTAssertEqual(parseUTC("1/1/2000"), jan1)
        XCTAssertEqual(parseUTC("01/01/2000 UTC"), jan1)
        XCTAssertEqual(parseUTC("2000/01/01"), jan1)
        XCTAssertEqual(parseUTC("Dec 25, 1995 1:30 PM GMT"), 819898200000)   // 1995-12-25T13:30Z
        XCTAssertEqual(parseUTC("Dec 25, 1995 12:30 AM EST"), 819869400000)   // 00:30 EST = 05:30Z
        XCTAssertEqual(parseUTC("Mon, 25 Dec 1995 13:30:00 PST"), 819898200000 + 8 * 3_600_000)
        XCTAssertEqual(parseUTC("1 Jan 99 00:00:00 GMT"), 915148800000)       // 2-digit year -> 1999
        XCTAssertEqual(parseUTC("1 Jan 49 00:00:00 GMT"), 2493072000000)      // -> 2049
        XCTAssertTrue(parseUTC("Jan 1 2000 12:00:00.250 GMT").isNaN)   // JSC: no fraction in legacy form
        XCTAssertEqual(parseUTC("Jan 1"), jan1)   // JSC: year-less defaults to 2000 (local)
        XCTAssertTrue(parseUTC("Foo 1 2000").isNaN)
        XCTAssertTrue(parseUTC("Jan 1 2000 garbage").isNaN)
        XCTAssertTrue(parseUTC("Jan 1 2000 25:00").isNaN)
    }

    func testReorderedLegacyNamedMonthDates() {
        let may1999 = parseUTC("May 1, 1999")
        for source in ["1 99 May", "May 99 1", "99 May 1", "99 1 May", "May 1999 1", "1 1999 May"] {
            XCTAssertEqual(parseUTC(source), may1999, source)
        }
        XCTAssertEqual(parseUTC("1 0 May"), parseUTC("May 1, 2000"))
        XCTAssertEqual(parseUTC("May 49 1"), parseUTC("May 1, 2049"))
        XCTAssertEqual(parseUTC("May 50 1"), parseUTC("May 1, 1950"))
        XCTAssertEqual(parseUTC("Sat, 99 May 1 09:40:00 GMT+01:00"), parseUTC("May 1, 1999 08:40:00 GMT"))
        XCTAssertEqual(parseUTC("99/05/01"), may1999)
        for source in ["May 99 32", "May 0 0", "May 1999 1999", "May 99 1 garbage", "99/1/99", "1-0-May"] {
            XCTAssertTrue(parseUTC(source).isNaN, source)
        }
    }

    func testLegacyLocalAndUTF16() {
        var z = JustLocalZone(host: JustFixedZone(offsetMs: -5 * 3_600_000))
        XCTAssertEqual(parse("Dec 25, 1995 13:30:00", &z), 819898200000 + 5 * 3_600_000)
        let s16 = Array("Jan 1 2000 00:00:00 GMT".utf16)
        let v = s16.withUnsafeBufferPointer { M.parse($0, zone: &z) }
        XCTAssertEqual(v, 946684800000)
    }

    func testDSTResolution() {
        var z = JustLocalZone(host: StepZone())
        // Normal winter and summer local times.
        XCTAssertEqual(parse("2000-01-01T00:00:00", &z), 946684800000 + 5 * 3_600_000)
        XCTAssertEqual(parse("2000-07-01T08:00:00", &z), 962452800000)
        // Transition 2000-04-02T07:00Z: local 02:00 EST jumps to 03:00 EDT. 02:30 local is in the gap:
        // interpreted with the offset before the transition (-5) -> 07:30Z.
        XCTAssertEqual(parse("2000-04-02T02:30:00", &z), 954658800000 + 30 * 60_000)
        // Transition 2000-10-29T06:00Z: local 02:00 EDT falls back to 01:00 EST. 01:30 local occurs twice;
        // the offset before the transition (-4) picks the first: 05:30Z.
        XCTAssertEqual(parse("2000-10-29T01:30:00", &z), 972799200000 - 30 * 60_000)
        XCTAssertEqual(z.localTime(972799200000), 972799200000 - 5 * 3_600_000)
    }

    func testRoundTripFormatParse() {
        var z = JustLocalZone(host: StepZone())
        for t in stride(from: -2.0e12, through: 4.0e12, by: 7.3e9 + 12345) {
            let a = str { M.formatToUTCString(t.rounded(.down), into: $0) }
            let ms = M.msFromTime(t.rounded(.down))
            XCTAssertEqual(parseUTC(a), t.rounded(.down) - ms, "\(a)")
            let b = str { M.formatToString(t.rounded(.down), zone: &z, into: $0) }
            XCTAssertEqual(parse(b, &z), t.rounded(.down) - ms, "\(b)")
        }
    }

    func testSystemZoneSmoke() {
        var z = JustLocalZone(host: JustSystemZone())
        let s = str { M.formatToString(0, zone: &z, into: $0) }
        XCTAssertTrue(s.contains("GMT"), s)
        XCTAssertEqual(parse("2000-01-01T00:00:00Z", &z), 946684800000)
    }
}

/// Differential test against real JavaScriptCore (bench/just/date_diff.sh). Skipped unless
/// DATE_DIFF_CORPUS and DATE_DIFF_EXPECTED (jsc's output for the corpus) are set.
final class DateMathDiffTests: XCTestCase {
    typealias M = JustDateMath
    func testAgainstJSC() throws {
        let env = ProcessInfo.processInfo.environment
        guard let cp = env["DATE_DIFF_CORPUS"], let ep = env["DATE_DIFF_EXPECTED"] else {
            throw XCTSkip("run via bench/just/date_diff.sh")
        }
        let corpus = try String(contentsOfFile: cp, encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.isEmpty && ($0.first == "P" || $0.first == "T") }
        let expected = try String(contentsOfFile: ep, encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.isEmpty }
        XCTAssertEqual(corpus.count, expected.count, "line count")
        var zone = JustLocalZone(host: JustSystemZone())
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: M.maxTextBytes)
        defer { buf.deallocate() }
        func s(_ n: Int) -> String { String(decoding: UnsafeBufferPointer(start: buf, count: max(0, n)), as: UTF8.self) }
        var bad = 0
        for (l, e) in zip(corpus, expected) {
            let arg = String(l.dropFirst())
            var got: String
            if l.first == "P" {
                let u = Array(arg.utf16)
                let v = u.withUnsafeBufferPointer { M.parse($0, zone: &zone) }
                got = "P" + (v.isNaN ? "NaN" : String(Int(v)))
            } else {
                let t = M.timeClip(Double(arg) ?? .nan)
                let iso = M.formatToISOString(t, into: buf)
                let isoS = iso < 0 ? "RangeError:Invalid Date" : s(iso)
                let a = s(M.formatToString(t, zone: &zone, into: buf))
                let b = s(M.formatToDateString(t, zone: &zone, into: buf))
                let c = s(M.formatToTimeString(t, zone: &zone, into: buf))
                let d = s(M.formatToUTCString(t, into: buf))
                got = "T\(a)|\(b)|\(c)|\(d)|\(isoS)"
            }
            if got != e {
                bad += 1
                print("MISMATCH [\(l)]\n   jsc : \(e)\n   ours: \(got)")
            }
        }
        XCTAssertEqual(bad, 0, "\(bad) mismatches of \(corpus.count)")
    }
}
