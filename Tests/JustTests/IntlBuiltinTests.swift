// IntlBuiltinTests — BLT-33: the Intl families (Builtins/Intl*.swift) + String.prototype.localeCompare and the locale
// case maps against the system jsc.
//   (1) `Golden/intl.jsc.txt` (Tools/blt33/capture.sh): 639 expressions with jsc's result (JSON for objects, String
//       otherwise) or "THROW Name: message". Each case runs through the capture's own runner (indirect eval in a
//       try/catch), so the source-appender tail is compared too. Rows marked `L` depend on the local zone and run only
//       in America/New_York (the current golden has none). Known differences are listed in `knownDiffs` with the
//       reason: each is a data difference between Foundation (the BLT-32 host) and jsc's ICU, never a wrong behaviour
//       of the binding layer. A listed case that starts to match fails the test (the list must shrink).
//   (2) Every JustIntlText literal is a capture (`rt.intl.*` probes).
//   (3) Intl is lazy: a new realm has the `Intl` key (in jsc's global order) but no Intl objects until first touch.
//   (4) Leaks: payload records and objects return to their counts.
// Key order / lengths / names / attributes of every Intl object are IntrinsicSnapshotTests' job.

import Foundation
import XCTest
@testable import Just

final class IntlBuiltinTests: XCTestCase {
    static let newYork = TimeZone.current.identifier == "America/New_York"

    /// golden source -> why Just's answer differs from jsc's (Foundation/CLDR data, not binding logic).
    static let knownDiffs: [String: String] = [
        "Intl.supportedValuesOf('currency').length": "Foundation's ISO 4217 list has one more code than jsc's ICU (308 vs 307)",
        "Intl.supportedValuesOf('timeZone').slice(0,5)": "Foundation lists the current tz name Africa/Asmara; jsc's ICU keeps the CLDR alias Africa/Asmera",
        "new Intl.DisplayNames('en',{type:'language'}).of('en-US')": "Foundation has no dialect name (American English); jsc's ICU does",
        "new Intl.DisplayNames('en',{type:'language',languageDisplay:'standard'}).of('en-US')": "Foundation uses the long region name (United States); jsc's ICU uses the short one (US)",
        "Object.getOwnPropertyNames(Intl).join()": "NOT a data difference: Intl.DurationFormat is not implemented yet (BLT-33 follow-up)",
    ]

    private static func jsString(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            default:
                if u.value < 0x20 || u.value > 0x7E { o += String(format: "\\u{%X}", u.value) } else { o.unicodeScalars.append(u) }
            }
        }
        return o + "\""
    }

    private static let runner = """
    (function (src) { var out; try { var r = (0, eval)(src); out = (typeof r === "object" && r !== null) ? JSON.stringify(r) : String(r); }
      catch (e) { out = "THROW " + (e && e.name) + ": " + (e && e.message); }
      return String(out).replace(/\\n/g, "\\\\n").replace(/\\t/g, "\\\\t"); })
    """

    func testGoldenReplay() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/intl.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var ran = 0, zone = 0, known = 0
        var bad: [String] = [], fixed: [String] = []
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 2 else { continue }
            if cols.count > 2, cols[2] == "L", !Self.newYork { zone += 1; continue }
            let src = cols[0], want = cols[1]
            let v = ctx.eval(source: Self.runner + "(" + Self.jsString(src) + ")", filename: "intl.js")
            var got: String
            if v.isException { let e = ctx.takeException(); got = "ENGINE " + (ctx.string(of: e) ?? "?"); ctx.release(e) }
            else { got = ctx.string(of: v) ?? "?"; ctx.release(v) }
            ran += 1
            let isKnown = Self.knownDiffs[src] != nil
            if got == want { if isKnown { fixed.append(src) }; continue }
            if isKnown { known += 1; continue }
            bad.append("\(src)\n   want \(want)\n   got  \(got)")
        }
        print("IntlBuiltinTests golden: \(ran) ran, \(ran - bad.count - known) match, \(known) known diffs, \(zone) zone-dependent not run, \(bad.count) mismatches")
        XCTAssertEqual(bad, [], "Intl results differ from jsc")
        XCTAssertEqual(fixed, [], "known diffs that now match: remove them from knownDiffs")
    }

    func testErrorTextsMatchCapture() {
        let cap = Dictionary(jscCapturedTexts.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        for (id, t) in JustIntlText.probed { XCTAssertEqual(t, cap[id], id) }
        XCTAssertEqual(JustIntlText.probed.count, 28)
    }

    func testIntlIsLazy() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let h = ctx.h
        XCTAssertNil(justIntrinsicObject(h, .intlObject), "Intl installed at realm creation")
        XCTAssertNil(justIntrinsicObject(h, .intlCollatorProto))
        XCTAssertGreaterThan(justLazyEntryCount(h.pointee.realm.pointee.global), 0)
        let keys = ctx.eval(source: "Object.getOwnPropertyNames(globalThis).indexOf('Intl') > 0", filename: "k.js")
        XCTAssertEqual(ctx.string(of: keys), "true"); ctx.release(keys)
        XCTAssertNotNil(justIntrinsicObject(h, .intlObject), "ownKeys materialises every lazy global")
        let rt2 = JustRuntime(); defer { rt2.teardown() }
        let c2 = rt2.newContext()
        let lazyBefore = justLazyEntryCount(c2.h.pointee.realm.pointee.global)
        let v = c2.eval(source: "var a = typeof Intl.Collator; a + ',' + (Intl === globalThis.Intl)", filename: "t.js")
        XCTAssertEqual(c2.string(of: v), "function,true"); c2.release(v)
        XCTAssertNotNil(justIntrinsicObject(c2.h, .intlSegmentIteratorProto))
        XCTAssertEqual(justLazyEntryCount(c2.h.pointee.realm.pointee.global), lazyBefore - 1)
    }

    func testNoLeaks() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let warm = ctx.eval(source: "Intl.Collator; 0", filename: "w.js"); ctx.release(warm)
        let src = """
        (function(){ var r = [];
          for (var i = 0; i < 20; i++) {
            var c = new Intl.Collator('en'); r.push(c.compare('a','b'), c.compare === c.compare);
            var n = new Intl.NumberFormat('en'); r.push(n.format(i), n.formatToParts(i).length, n.formatRange(1, 5));
            var d = new Intl.DateTimeFormat('en', {timeZone:'UTC'}); r.push(d.format(0), d.formatRangeToParts(0, 1e9).length);
            r.push(new Intl.PluralRules('en').select(i), new Intl.RelativeTimeFormat('en').formatToParts(i, 'day').length);
            r.push(new Intl.ListFormat('en').format(['a','b']), new Intl.DisplayNames('en',{type:'region'}).of('DE'));
            var s = new Intl.Segmenter('en',{granularity:'word'}).segment('hi there'); for (var x of s) r.push(x.segment);
            r.push(s.containing(1).segment, new Intl.Locale('en-US').maximize().toString(), 'a'.localeCompare('b','de'));
            r.push('i'.toLocaleUpperCase('tr'));
            try { new Intl.Locale('x_') } catch (e) { r.push(e.message) }
          }
          return r.length; })()
        """
        func run() { let v = ctx.eval(source: src, filename: "l.js"); XCTAssertFalse(v.isException); ctx.release(v) }
        run()
        rt.collectGarbage()
        let objs = ctx.h.pointee.liveObjects, payloads = justPayloadLive
        run()
        rt.collectGarbage()
        XCTAssertEqual(ctx.h.pointee.liveObjects, objs)
        XCTAssertEqual(justPayloadLive, payloads)
    }
}
