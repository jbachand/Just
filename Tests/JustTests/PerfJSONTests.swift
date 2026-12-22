// PerfJSONTests.swift — PERF-JSON: JSON.stringify's no-toJSON chain cache, direct slot reads and in-place quoting,
// Number.prototype.toFixed's 128-bit fast path, the local-offset range cache (JustLocalZone over the zone's
// transitions). `Golden/perfjson.jsc.txt` = JSON-encoded TZ <TAB> JSON-encoded source <TAB> JSON-encoded
// String(result) from the system jsc (indirect eval). Date rows are compared only in the zone they were captured in.

import Foundation
import XCTest
@testable import Just

final class PerfJSONTests: XCTestCase {
    func run(_ ctx: JustContext, _ src: String) -> String {
        let wrapped = "(function(){ try { return String((0, eval)(\(RegexJSONPerfTests.quote(src)))); } catch (e) { return 'THROW ' + e.name + ': ' + e.message; } })()"
        let v = ctx.eval(source: wrapped, filename: "pj.js")
        if v.isException { let e = ctx.takeException(); ctx.release(e); return "<exception>" }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }

    func testGolden() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/perfjson.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        var rows: [(tz: String, src: String, want: String)] = []
        for line in text.split(separator: "\n") {
            let c = line.split(separator: "\t", maxSplits: 2).map { String($0) }
            func d(_ s: String) throws -> String { try JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]) as! String }
            rows.append((try d(c[0]), try d(c[1]), try d(c[2])))
        }
        let zone = TimeZone.current.identifier
        var seen = Set<String>(), bad: [String] = [], ran = 0
        for r in rows where !seen.contains(r.src) {
            let usesZone = r.src.contains("Date")
            if usesZone && r.tz != zone { continue }
            seen.insert(r.src)
            let rt = JustRuntime(); defer { rt.teardown() }
            let got = run(rt.newContext(), r.src)
            ran += 1
            if got != r.want { bad.append("\(r.src)\n   want \(r.want)\n   got  \(got)") }
        }
        XCTAssertGreaterThanOrEqual(ran, 12)
        XCTAssertEqual(bad, [])
    }

    /// The fast toFixed agrees with the exact bignum expansion.
    func testToFixedFastMatchesExact() {
        var seed: UInt64 = 0x1234_5678_9ABC_DEF1
        func next() -> UInt64 { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed }
        var buf = [UInt8](repeating: 0, count: 64)
        var checked = 0
        for i in 0..<40_000 {
            let x: Double
            switch i % 4 {
            case 0: x = Double(bitPattern: next() & 0x7FFF_FFFF_FFFF_FFFF)                // any finite / non-finite
            case 1: x = (Double(next() % 2_000_000) - 1_000_000) / Double([1, 3, 7, 100, 1000][Int(next() % 5)])
            case 2: x = Double(next() % 100_000) / 1000 + 0.0005                             // ties-ish
            default: x = Double(next() % (1 << 53)) * pow(10, Double(Int(next() % 40) - 25))
            }
            let f = Int(next() % 20)
            let n = buf.withUnsafeMutableBufferPointer { JustDtoa.toFixedFast(x, f, into: $0.baseAddress!) }
            guard let n else { continue }
            let fast = String(decoding: buf[0..<n], as: UTF8.self)
            XCTAssertEqual(fast, JustDtoa.toFixed(x, Double(f)), "\(x) \(f)")
            checked += 1
            if fast != JustDtoa.toFixed(x, Double(f)) { break }
        }
        XCTAssertGreaterThan(checked, 20_000)
    }

    /// The range cache answers exactly what the zone answers, for every known zone, both directions.
    func testLocalOffsetRangeCache() {
        for id in ["America/New_York", "Europe/London", "Australia/Lord_Howe", "Asia/Kolkata", "America/Sao_Paulo",
                   "Pacific/Apia", "Africa/Casablanca", "UTC", "America/St_Johns", "Asia/Kathmandu"] {
            guard let tz = TimeZone(identifier: id) else { continue }
            let host = JustSystemZone(tz)
            var z = JustLocalZone(host: host)
            var t = -4.0e12
            while t < 4.0e12 {
                XCTAssertEqual(z.offsetMs(atUTC: t), host.localOffsetMs(atUTC: t), "\(id) \(t)")
                t += 3_599_917
            }
            t = 2.0e12
            while t > 1.0e12 {
                XCTAssertEqual(z.offsetMs(atUTC: t), host.localOffsetMs(atUTC: t), "\(id) \(t)")
                t -= 1_800_013
            }
        }
    }
}
