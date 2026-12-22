// DtoaTests — MISC-06 (Util/Dtoa.swift): shortest round trip, toFixed/toPrecision/toExponential, radix, strtod.
// The case table is JeffJS's NumberFormattingConformance, expressed against the Dtoa API (expected strings are
// QuickJS/V8/JSC's), plus differential and round-trip fuzz.

import XCTest
import Foundation
@testable import Just

final class DtoaTests: XCTestCase {
    private func P(_ x: Double, _ p: Double) -> String { JustDtoa.toPrecision(x, p) ?? "RangeError" }
    private func F(_ x: Double, _ f: Double) -> String { JustDtoa.toFixed(x, f) ?? "RangeError" }
    private func E(_ x: Double, _ f: Double?) -> String { JustDtoa.toExponential(x, f) ?? "RangeError" }
    private func S(_ x: Double) -> String { JustDtoa.numberToString(x) }

    struct RNG { var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }

    func testToPrecision() {
        let cases: [(Double, Double, String)] = [
            (0.8, 4, "0.8000"), (25, 4, "25.00"), (1000, 3, "1.00e+3"), (1e21, 4, "1.000e+21"),
            (0.000012, 2, "0.000012"), (0.00001234, 2, "0.000012"), (99.99, 3, "100"), (999.5, 3, "1.00e+3"),
            (9.5, 1, "1e+1"), (0.95, 1, "0.9"), (2.5, 1, "3"), (1.25, 2, "1.3"), (1.005, 3, "1.00"),
            (-0.0, 3, "0.00"), (0, 1, "0"), (-123.456, 5, "-123.46"), (1e-7, 3, "1.00e-7"),
            (1e-6, 3, "0.00000100"), (0.0000015, 1, "0.000002"), (123456, 2, "1.2e+5"),
            (5e-324, 3, "4.94e-324"), (1.7976931348623157e308, 5, "1.7977e+308"),
            (1.0 / 3, 100, "0.3333333333333333148296162562473909929394721984863281250000000000000000000000000000000000000000000000"),
            (0.1, 21, "0.100000000000000005551"), (100, 3, "100"), (10, 1, "1e+1"),
        ]
        for (x, p, want) in cases { XCTAssertEqual(P(x, p), want, "(\(x)).toPrecision(\(p))") }
        XCTAssertEqual(P(1, 0), "RangeError"); XCTAssertEqual(P(1, 101), "RangeError")
        XCTAssertEqual(P(.nan, 0), "NaN"); XCTAssertEqual(P(.infinity, 0), "Infinity")
        XCTAssertEqual(P(1.5, 5), "1.5000")
    }

    func testToFixed() {
        let cases: [(Double, Double, String)] = [
            (0.5, 0, "1"), (1.5, 0, "2"), (2.5, 0, "3"), (1.25, 1, "1.3"), (1.005, 2, "1.00"),
            (-0.0001, 2, "-0.00"), (-0.0, 2, "0.00"), (-1.5, 0, "-2"), (1e21, 2, "1e+21"),
            (999999999999999900000, 2, "999999999999999868928.00"), (0.000001, 7, "0.0000010"),
            (123.456, 10, "123.4560000000"), (0, 0, "0"), (0.1, 20, "0.10000000000000000555"),
            (1000000000000000128, 0, "1000000000000000128"), (99.995, 2, "100.00"), (0.9999, 3, "1.000"),
            (1.45, 1, "1.4"), (8.345, 2, "8.35"), (10.235, 2, "10.23"),
        ]
        for (x, f, want) in cases { XCTAssertEqual(F(x, f), want, "(\(x)).toFixed(\(f))") }
        XCTAssertEqual(F(1e-10, 100).count, 102)
        XCTAssertEqual(F(1, 101), "RangeError"); XCTAssertEqual(F(.nan, .infinity), "RangeError")
        XCTAssertEqual(F(.nan, 1), "NaN")
        XCTAssertEqual(F(1.5, 1), "1.5")
    }

    func testToExponential() {
        XCTAssertEqual(E(1.25, 1), "1.3e+0")
        XCTAssertEqual(E(123456789, nil), "1.23456789e+8")
        XCTAssertEqual(E(0, nil), "0e+0")
        XCTAssertEqual(E(-0.0, 2), "0.00e+0")
        XCTAssertEqual(E(1e21, 3), "1.000e+21")
        XCTAssertEqual(E(0.00015, 1), "1.5e-4")
        XCTAssertEqual(E(9.99, 1), "1.0e+1")
        XCTAssertEqual(E(5e-324, nil), "5e-324")
        XCTAssertEqual(E(1.5, 0), "2e+0")
        XCTAssertEqual(E(-1e-7, 2), "-1.00e-7")
        XCTAssertEqual(E(.infinity, -1), "Infinity")
        XCTAssertEqual(E(.nan, 1000), "NaN")
        XCTAssertEqual(E(1, -1), "RangeError"); XCTAssertEqual(E(1, 101), "RangeError")
        XCTAssertEqual(E(1.5, 2), "1.50e+0")
        XCTAssertEqual(E(12345, nil), "1.2345e+4")
    }

    func testPrecisionExponentialAgree() {
        let vs: [Double] = [0.8, 25, 1.0 / 3, 123.456, 0.000012, 1e21, 5e-324, 1.7976931348623157e308, 2.5, 0.1]
        for v in vs { for p in 1...100 {
            let s = P(v, Double(p)), x = E(v, Double(p - 1))
            XCTAssertEqual(JustDtoa.stringToNumber(s), JustDtoa.stringToNumber(x), "\(v) p=\(p)")
            XCTAssertTrue(x.contains("e"))
            let mant = s.split(separator: "e")[0].replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ".", with: "")
            let sig = mant.drop(while: { $0 == "0" })
            XCTAssertEqual(sig.count, p, "\(v) p=\(p) \(s)")
        } }
    }

    func testShortest() {
        let cases: [(Double, String)] = [
            (0.1, "0.1"), (1e21, "1e+21"), (1e-7, "1e-7"), (123456789012345680000, "123456789012345680000"),
            (5e-324, "5e-324"), (1.7976931348623157e308, "1.7976931348623157e+308"), (0.000001, "0.000001"),
            (0.0000015, "0.0000015"), (4.35, "4.35"), (0.3, "0.3"), (9007199254740992, "9007199254740992"),
            (1e23, "1e+23"), (-0.0, "0"), (0, "0"), (-1.5, "-1.5"), (1e20, "100000000000000000000"),
            (123.456, "123.456"), (2.2250738585072014e-308, "2.2250738585072014e-308"), (1.5e-10, "1.5e-10"),
            (100, "100"), (1e300, "1e+300"), (4.9406564584124654e-324, "5e-324"), (0.1 + 0.2, "0.30000000000000004"),
            (9007199254740993, "9007199254740992"), (1.2345e25, "1.2345e+25"), (2e-7, "2e-7"),
            (.nan, "NaN"), (.infinity, "Infinity"), (-.infinity, "-Infinity"), (1e21 - 1e5, "999999999999999900000"),
            (5.0e-324 * 3, "1.5e-323"), (2.5e-5, "0.000025"), (1e22, "1e+22"), (4294967296, "4294967296"),
            (0.5, "0.5"), (-123456.789e3, "-123456789"),
        ]
        for (x, want) in cases { XCTAssertEqual(S(x), want) }
    }

    func testRadix() {
        XCTAssertEqual(JustDtoa.toRadixString(255, 16), "ff")
        XCTAssertEqual(JustDtoa.toRadixString(123.456, 36), "3f.gez4w97ry")
        XCTAssertEqual(JustDtoa.toRadixString(Foundation.pow(2.0, 60.0), 36), "8rc4kbdvss1s")
        XCTAssertEqual(JustDtoa.toRadixString(0.5, 2), "0.1")
        XCTAssertEqual(JustDtoa.toRadixString(-255.5, 16), "-ff.8")
        XCTAssertEqual(JustDtoa.toRadixString(0.1, 2), "0.0001100110011001100110011001100110011001100110011001101")
        XCTAssertEqual(JustDtoa.toRadixString(-0.0, 2), "0")
        XCTAssertEqual(JustDtoa.toRadixString(.nan, 2), "NaN")
        XCTAssertEqual(JustDtoa.toRadixString(-.infinity, 8), "-Infinity")
        XCTAssertEqual(JustDtoa.toRadixString(1e21, 10), "1e+21")
        XCTAssertEqual(JustDtoa.toRadixString(35, 36), "z")
        XCTAssertEqual(JustDtoa.toRadixString(0.1, 3), "0.0022002200220022002200220022002201")
    }

    func testStringToNumber() {
        let n = JustDtoa.stringToNumber
        XCTAssertEqual(n(""), 0); XCTAssertEqual(n("  \n\t "), 0)
        XCTAssertEqual(n(" 12 "), 12); XCTAssertEqual(n("\u{FEFF}1.5\u{2028}"), 1.5)
        XCTAssertEqual(n("0x1F"), 31); XCTAssertEqual(n("0b101"), 5); XCTAssertEqual(n("0o17"), 15)
        XCTAssertTrue(n("-0x1F").isNaN); XCTAssertTrue(n("0x").isNaN); XCTAssertTrue(n("0xg").isNaN)
        XCTAssertEqual(n("Infinity"), .infinity); XCTAssertEqual(n("-Infinity"), -.infinity)
        XCTAssertTrue(n("infinity").isNaN); XCTAssertTrue(n("1e").isNaN); XCTAssertTrue(n("1_0").isNaN)
        XCTAssertEqual(n(".5"), 0.5); XCTAssertEqual(n("5."), 5); XCTAssertTrue(n(".").isNaN)
        XCTAssertEqual(n("1e3"), 1000); XCTAssertEqual(n("1E-2"), 0.01); XCTAssertEqual(n("+7"), 7)
        XCTAssertEqual(n("-0").sign, .minus)
        XCTAssertEqual(n("1e400"), .infinity); XCTAssertEqual(n("1e-400"), 0)
        XCTAssertEqual(n("2.2250738585072011e-308"), 2.2250738585072011e-308)
        XCTAssertEqual(n("5e-324"), 5e-324); XCTAssertEqual(n("2.4703282292062327e-324"), 0)
        XCTAssertEqual(n("2.4703282292062328e-324"), 5e-324)
        XCTAssertEqual(n("1.7976931348623158e308"), 1.7976931348623157e308)
        XCTAssertEqual(n("1.7976931348623159e308"), .infinity)
        XCTAssertEqual(n("9007199254740993"), 9007199254740992)         // tie to even
        XCTAssertEqual(n("9007199254740993.0000000000000000000001"), 9007199254740994)
        XCTAssertEqual(n("0x20000000000001"), 9007199254740992)         // 2^53 + 1 tie to even
        XCTAssertEqual(n("0x20000000000003"), 9007199254740996)
        XCTAssertEqual(n("0x1" + String(repeating: "0", count: 300)), .infinity)
        XCTAssertEqual(n("0." + String(repeating: "0", count: 400) + "1e401"), 1)
        let big = "1" + String(repeating: "0", count: 5000)
        XCTAssertEqual(n(big), .infinity)
        let long = "0." + String(repeating: "3", count: 3000)
        XCTAssertEqual(n(long), 1.0 / 3)
        XCTAssertEqual(JustDtoa.parseFloat("  3.14abc"), 3.14)
        XCTAssertEqual(JustDtoa.parseFloat("-.5e1x"), -5)
        XCTAssertTrue(JustDtoa.parseFloat("abc").isNaN); XCTAssertTrue(JustDtoa.parseFloat("").isNaN)
        XCTAssertEqual(JustDtoa.parseFloat("1e+"), 1); XCTAssertEqual(JustDtoa.parseFloat("Infinityx"), .infinity)
        XCTAssertEqual(JustDtoa.parseFloat("0x10"), 0)
        // Latin-1 code units
        let bytes: [UInt8] = Array("  42.5e1 ".utf8)
        bytes.withUnsafeBufferPointer { XCTAssertEqual(JustDtoa.stringToNumber($0.baseAddress!, $0.count), 425) }
        XCTAssertEqual(JustDtoa.stringToNumber("\u{A0}7"), 7)
    }

    func testRadixDigits() {
        func pd(_ s: String, _ r: Int) -> (Double, Int)? {
            let u = Array(s.utf16)
            return u.withUnsafeBufferPointer { JustDtoa.parseRadixDigits($0.baseAddress!, $0.count, r) }.map { ($0.value, $0.end) }
        }
        XCTAssertEqual(pd("ff", 16)?.0, 255); XCTAssertEqual(pd("12z", 10)?.1, 2)
        XCTAssertEqual(pd("zz", 36)?.0, 1295); XCTAssertNil(pd("g", 16))
        XCTAssertEqual(pd("111", 2)?.0, 7)
        XCTAssertEqual(pd("1" + String(repeating: "0", count: 64), 2)?.0, Foundation.pow(2.0, 64.0))
    }

    // MARK: fuzz (small by default so the debug gate stays fast; JUST_DTOA_FUZZ=1 for the full counts, best in release)

    private var fullFuzz: Bool { ProcessInfo.processInfo.environment["JUST_DTOA_FUZZ"] == "1" }

    private func checkShortest(_ x: Double, _ context: String) {
        guard x.isFinite else { return }
        let s = S(x)
        XCTAssertEqual(s, justNumberToString(x), "\(context) bits \(x.bitPattern)")
        if x > 0 {
            let a = UnsafeMutablePointer<UInt8>.allocate(capacity: 32), b = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
            defer { a.deallocate(); b.deallocate() }
            let r1 = JustDtoa.shortest(x, a), r2 = JustDtoa.shortestBignum(x, b)
            XCTAssertTrue(r1.count == r2.count && r1.n == r2.n && memcmp(a, b, r1.count) == 0, "schubfach vs bignum \(x.bitPattern)")
        }
        XCTAssertEqual(JustDtoa.stringToNumber(s).bitPattern, x == 0 ? 0 : x.bitPattern, "round trip \(s)")
    }

    func testRoundTripFuzz() {
        var rng = RNG(s: 0x9E3779B97F4A7C15)
        let count = fullFuzz ? 3_000_000 : 3_000
        for i in 0..<count {
            var x: Double
            switch i % 6 {
            case 0: x = Double(bitPattern: rng.next())
            case 1: x = Double(Int64(bitPattern: rng.next()) >> Int64(rng.next() % 64)) / Foundation.pow(10.0, Double(rng.next() % 24))
            case 2: x = Double(Int64(bitPattern: rng.next()) >> Int64(rng.next() % 64)) * Foundation.pow(10.0, Double(rng.next() % 24))
            case 3: x = Double(bitPattern: rng.next() & 0x000F_FFFF_FFFF_FFFF)
            case 4: x = Double(rng.next() % 100000) / 100.0
            default: x = Double(rng.next() >> 11) * Foundation.pow(2.0, Double(Int(rng.next() % 200) - 100))
            }
            checkShortest(x, "fuzz")
        }
    }

    func testStrtodFuzzAgainstFoundation() {
        var rng = RNG(s: 0x1234_5678_9ABC_DEF1)
        let count = fullFuzz ? 2_000_000 : 2_000
        for _ in 0..<count {
            let nd = Int(rng.next() % 40) + 1
            var s = ""
            for _ in 0..<nd { s.append(Character(UnicodeScalar(UInt8(48 + rng.next() % 10)))) }
            let dot = Int(rng.next() % UInt64(nd + 1))
            s.insert(".", at: s.index(s.startIndex, offsetBy: dot))
            if s == "." { continue }
            if rng.next() % 2 == 0 { s += "e\(Int(rng.next() % 700) - 350)" }
            guard let want = Double(s) else { continue }
            XCTAssertEqual(JustDtoa.stringToNumber(s).bitPattern, want.bitPattern, s)
        }
        for s in ["8.5664252265456503e298", "2.2250738585072012e-308", "4.9406564584124654417656879286822137236505980e-324",
                  "7.2057594037927933e16", "9007199254740993.00000000000000000000000000000000001",
                  "1.00000000000000011102230246251565404236316680908203125", "1.00000000000000011102230246251565404236316680908203126"] {
            XCTAssertEqual(JustDtoa.stringToNumber(s).bitPattern, Double(s)!.bitPattern, s)
        }
    }

    /// Every power of ten (and its neighbours), every binade boundary, and the subnormal range.
    func testHardShortestAndParse() {
        for e in stride(from: 0, to: 2047, by: fullFuzz ? 1 : 53) {
            for m: UInt64 in [0, 1, 0xF_FFFF_FFFF_FFFF, 0x8_0000_0000_0000] { checkShortest(Double(bitPattern: UInt64(e) << 52 | m), "binade") }
        }
        for k in stride(from: -323, through: 308, by: fullFuzz ? 1 : 13) {
            guard let x = Double("1e\(k)") else { continue }
            XCTAssertEqual(JustDtoa.stringToNumber("1e\(k)").bitPattern, x.bitPattern, "1e\(k)")
            for y in [x.nextDown, x, x.nextUp] { checkShortest(y, "pow10") }
            for m in ["2", "5", "9", "1.5", "9.999999999999999", "1.0000000000000001", "123456789012345678"] {
                let t = "\(m)e\(k)"
                if let w = Double(t) { XCTAssertEqual(JustDtoa.stringToNumber(t).bitPattern, w.bitPattern, t) }
            }
        }
        let subs = fullFuzz ? 300_000 : 300
        for c in 1...subs { checkShortest(Double(bitPattern: UInt64(c)), "subnormal") }
        // exact boundary cases from the 1e22 + 2^k lattice, where Rv's edge sits on a decimal grid point
        for x in [2.7e22, 4.6e22, 2.0728e22, 2.6081542e20, 9.007199254740993e15, 1e23, 8.41e21, 2.98023223876953125e-8] { checkShortest(x, "grid") }
    }

    /// Exact halfway points between neighbouring doubles, and just above / below them, against Foundation's strtod.
    func testHalfwayParse() {
        func exactStr(_ d: Double) -> ([UInt8], [UInt8]) { let r = JustDtoa.exactDecimal(d); return (r.int, r.frac) }
        func mid(_ d: Double) -> (mid: String, above: String, below: String) {
            let (i1, f1) = exactStr(d), (i2, f2) = exactStr(d.nextUp)
            let fl = max(f1.count, f2.count) + 1
            func fixed(_ i: [UInt8], _ f: [UInt8]) -> [UInt8] { (i.isEmpty ? [0] : i) + f + [UInt8](repeating: 0, count: fl - f.count) }
            let a = fixed(i1, f1), b = fixed(i2, f2)
            var sum = [UInt8](repeating: 0, count: max(a.count, b.count) + 1)
            var c = 0
            for k in 0..<sum.count {
                let x = k < a.count ? Int(a[a.count - 1 - k]) : 0, y = k < b.count ? Int(b[b.count - 1 - k]) : 0
                let t = x + y + c; sum[sum.count - 1 - k] = UInt8(t % 10); c = t / 10
            }
            var out = [UInt8](repeating: 0, count: sum.count); var rem = 0
            for k in 0..<sum.count { let cur = rem * 10 + Int(sum[k]); out[k] = UInt8(cur / 2); rem = cur % 2 }
            if rem != 0 { out.append(5) }
            let totalFrac = fl + (rem != 0 ? 1 : 0)
            var ip = String(out.prefix(out.count - totalFrac).map { Character(UnicodeScalar($0 + 48)) })
            while ip.hasPrefix("0") && ip.count > 1 { ip.removeFirst() }
            if ip.isEmpty { ip = "0" }
            var fs = Array(out.suffix(totalFrac)); while let l = fs.last, l == 0 { fs.removeLast() }
            let fstr = String(fs.map { Character(UnicodeScalar($0 + 48)) })
            let mid = fstr.isEmpty ? ip : ip + "." + fstr
            let above = (fstr.isEmpty ? ip + "." : mid) + "000000000000000000000000001"
            var digs = Array((ip + fstr).utf8).map { Int($0) - 48 }
            var j = digs.count - 1
            while j >= 0 && digs[j] == 0 { digs[j] = 9; j -= 1 }
            if j >= 0 { digs[j] -= 1 }
            let ds = String(digs.map { Character(UnicodeScalar(UInt8($0 + 48))) })
            let below = (fstr.isEmpty ? ds + "." : String(ds.prefix(ip.count)) + "." + String(ds.dropFirst(ip.count))) + String(repeating: "9", count: 30)
            return (mid, above, below)
        }
        func check(_ d: Double) {
            guard d.isFinite, d.nextUp.isFinite else { return }
            let (m, a, b) = mid(d)
            for str in [m, a, b] {
                guard let want = Double(str) else { continue }
                XCTAssertEqual(JustDtoa.stringToNumber(str).bitPattern, want.bitPattern, str)
            }
        }
        var rng = RNG(s: 77)
        let step = fullFuzz ? 1 : 241
        for e in stride(from: 0, to: 2046, by: step) {
            for m: UInt64 in [0, 1, 0xF_FFFF_FFFF_FFFF, 0x8_0000_0000_0000] { check(Double(bitPattern: UInt64(e) << 52 | m)) }
        }
        for _ in 0..<(fullFuzz ? 20_000 : 6) { check(Double(bitPattern: rng.next() & 0x7FEF_FFFF_FFFF_FFFF)) }
        for c in 0..<(fullFuzz ? 2_000 : 12) { check(Double(bitPattern: UInt64(c))) }
    }

    func testFixedPrecisionDifferential() {
        var rng = RNG(s: 0xDEADBEEFCAFEF00D)
        for i in 0..<(fullFuzz ? 20_000 : 600) {
            var x = Double(bitPattern: rng.next())
            if i % 2 == 0 { x = Double(Int64(bitPattern: rng.next()) >> 20) / Foundation.pow(10.0, Double(rng.next() % 9)) }
            if !x.isFinite || x == 0 { continue }
            let p = Int(rng.next() % 30)
            // printf rounds exact ties half-even, the spec half-up: skip values whose exact expansion ends in a
            // lone 5 at the cut (checked for both the exponential and the fixed cut).
            let (sig, _) = JustDtoa.exactSignificant(abs(x))
            let (ip, fp) = JustDtoa.exactDecimal(abs(x))
            let allD = ip + fp
            if (sig.count == p + 2 && sig[p + 1] == 5) || (allD.count == ip.count + p + 1 && allD.last == 5) { continue }
            let want = String(format: "%.\(p)e", x)               // d.ddde+XX
            let parts = want.split(separator: "e")
            let wantE = "\(parts[0])e\(parts[1].hasPrefix("-") ? "-" : "+")\(Int(parts[1].dropFirst())!)"
            XCTAssertEqual(E(x, Double(p)), wantE, "\(x) toExponential(\(p))")
            if abs(x) < 1e21 && p <= 20 {
                XCTAssertEqual(F(x, Double(p)), String(format: "%.\(p)f", x), "\(x) toFixed(\(p))")
            }
        }
    }

    func testNoCrashAtExtremes() {
        var total = 0
        for bits: UInt64 in [0, 1, 2, 0x000F_FFFF_FFFF_FFFF, 0x0010_0000_0000_0000, 0x3FF0_0000_0000_0000,
                             0x7FEF_FFFF_FFFF_FFFF, 0x7FE0_0000_0000_0000, 0x0010_0000_0000_0001] {
            let x = Double(bitPattern: bits)
            total += S(x).utf8.count + E(x, 100).utf8.count + P(x, 100).utf8.count + F(x, 100).utf8.count
            XCTAssertEqual(JustDtoa.stringToNumber(S(x)).bitPattern, x.bitPattern)
            XCTAssertEqual(JustDtoa.stringToNumber(E(x, 100)).bitPattern, x.bitPattern)
            _ = JustDtoa.toRadixString(x, 2); _ = JustDtoa.toRadixString(x, 36)
        }
        XCTAssertGreaterThan(total, 0)
    }
}
