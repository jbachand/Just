// DateBuiltinTests — BLT-26: the Date builtin (Builtins/Date*.swift) against the system jsc.
//   (1) Runtime-API tests: constructor, statics, getters/setters, text methods, @@toPrimitive, toJSON and brand errors
//       driven through justConstruct/justCall (independent of what the front end compiles). Expected values from jsc.
//   (2) `Golden/date.jsc.txt` (Tools/blt26/capture.sh): ~700 JS expressions with jsc's String(result) or thrown
//       "Name: message", captured under TZ=UTC and TZ=America/New_York; cases marked `L` depend on the local zone and
//       run only when this process's zone is America/New_York. Cases the front end cannot compile yet are skipped and
//       counted (`JUST_DATE_STRICT=1` fails on skips). JSC's " (evaluating '...')" tail is compared too (PARSE-24).
// Key order / lengths / names of Date and Date.prototype are IntrinsicSnapshotTests' job against the jsc golden.

import Foundation
import XCTest
@testable import Just

final class DateBuiltinTests: XCTestCase {
    var h: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        h = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(h); h = nil }

    static let newYork = TimeZone.current.identifier == "America/New_York"

    // MARK: helpers

    private var dateCtor: JustValue { justIntrinsic(h, .dateCtor) }          // borrowed
    private func construct(_ args: [JustValue]) -> JustValue {
        var a = args
        return a.withUnsafeMutableBufferPointer { justConstruct(h, dateCtor, newTarget: dateCtor, $0.baseAddress, $0.count) }
    }
    private func date(_ t: Double) -> JustValue { construct([justNumber(t)]) }
    private func callStatic(_ name: String, _ args: [JustValue]) -> JustValue {
        let f = justGet(h, dateCtor.objPtr, justAtom(h, name)); defer { justFree(h, f) }
        var a = args
        return a.withUnsafeMutableBufferPointer { justCall(h, f, .undefined, $0.baseAddress, $0.count) }
    }
    private func method(_ name: String, this: JustValue, _ args: [JustValue] = []) -> JustValue {
        let proto = justIntrinsicObject(h, .dateProto)!
        let key = name == "@@toPrimitive" ? JA.symToPrimitive : justAtom(h, name)
        let f = justGet(h, proto, key); defer { justFree(h, f) }
        var a = args
        return a.withUnsafeMutableBufferPointer { justCall(h, f, this, $0.baseAddress, $0.count) }
    }
    private func str(_ s: String) -> JustValue { justNewString(h, s) }
    /// String form of a result (consumed): number via ToString, strings as-is, "THROW Name: message".
    private func show(_ v: JustValue) -> String {
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            let n = justGet(h, e.objPtr, JA.name), m = justGet(h, e.objPtr, JA.message)
            defer { justFree(h, n); justFree(h, m) }
            return "THROW " + (justToSwiftString(h, n) ?? "?") + ": " + (justToSwiftString(h, m) ?? "?")
        }
        let s = justToString(h, v); justFree(h, v)
        defer { justFree(h, s) }
        return justToSwiftString(h, s) ?? "?"
    }
    private func call(_ name: String, _ t: Double, _ args: [Double] = []) -> String {
        let d = date(t); defer { justFree(h, d) }
        return show(method(name, this: d, args.map(justNumber)))
    }

    // MARK: constructor and statics

    func testConstructorForms() {
        XCTAssertEqual(call("getTime", 5), "5")
        XCTAssertEqual(call("getTime", 1.9), "1")
        XCTAssertEqual(call("getTime", -1.9), "-1")
        XCTAssertEqual(call("getTime", 8.64e15 + 1), "NaN")
        XCTAssertEqual(call("getTime", 8.64e15), "8640000000000000")
        // a Date argument copies its time value; a string is parsed
        let d5 = date(5); defer { justFree(h, d5) }
        let copy = construct([d5]); XCTAssertEqual(show(method("getTime", this: copy)), "5"); justFree(h, copy)
        let parsed = construct([str("2020-01-01")]); XCTAssertEqual(show(method("getTime", this: parsed)), "1577836800000"); justFree(h, parsed)
        let bad = construct([str("x")]); XCTAssertEqual(show(method("getTime", this: bad)), "NaN"); justFree(h, bad)
        // no arguments = now
        let now = construct([]); let t = method("getTime", this: now); justFree(h, now)
        XCTAssertTrue(t.isNumber && abs(t.number - justDateNowMs()) < 5000)
        // components (local time)
        let c = construct([2020, 0, 31, 25, 61, 61, 1001].map { justNumber($0) })
        XCTAssertEqual(show(method("getUTCDate", this: c)), "1"); justFree(h, c)
        let y = construct([justNumber(99), justNumber(1)])
        XCTAssertEqual(show(method("getFullYear", this: y)), "1999"); justFree(h, y)
        // errors from conversions
        XCTAssertEqual(show(construct([justNewSymbolValue()])), "THROW TypeError: Cannot convert a symbol to a number")
        // called as a function: a string, arguments ignored
        let s = justCall(h, dateCtor, .undefined, nil, 0)
        XCTAssertTrue(s.isString); justFree(h, s)
        // prototype
        let d = date(0); XCTAssertEqual(d.objPtr.pointee.shape.pointee.proto, justIntrinsicObject(h, .dateProto)); justFree(h, d)
    }

    private func justNewSymbolValue() -> JustValue {
        let symCtor = justGet(h, justGlobal(h), justAtom(h, "Symbol")); defer { justFree(h, symCtor) }
        return justCall(h, symCtor, .undefined, nil, 0)
    }

    func testStatics() {
        XCTAssertEqual(show(callStatic("UTC", [])), "NaN")
        XCTAssertEqual(show(callStatic("UTC", [justNumber(2020)])), "1577836800000")
        XCTAssertEqual(show(callStatic("UTC", [justNumber(99), justNumber(1)])), "917827200000")
        XCTAssertEqual(show(callStatic("UTC", [justNumber(-0.5)])), "-2208988800000")
        XCTAssertEqual(show(callStatic("UTC", [justNumber(275760), justNumber(8), justNumber(13)])), "8640000000000000")
        XCTAssertEqual(show(callStatic("UTC", [275760, 8, 13, 0, 0, 0, 1].map { justNumber($0) })), "NaN")
        XCTAssertEqual(show(callStatic("parse", [str("2000-01-01T00:00:00Z")])), "946684800000")
        XCTAssertEqual(show(callStatic("parse", [str("Thu, 01 Jan 1970 00:00:00 GMT+0100")])), "-3600000")
        XCTAssertEqual(show(callStatic("parse", [])), "NaN")
        let n = callStatic("now", [])
        XCTAssertTrue(n.isNumber && n.number == n.number.rounded(.down))
    }

    // MARK: getters / setters (UTC: zone independent)

    func testUTCGettersAndSetters() {
        let t = 951782400000.0      // 2000-02-29T00:00:00Z
        XCTAssertEqual(call("getUTCFullYear", t), "2000")
        XCTAssertEqual(call("getUTCMonth", t), "1")
        XCTAssertEqual(call("getUTCDate", t), "29")
        XCTAssertEqual(call("getUTCDay", t), "2")
        XCTAssertEqual(call("getUTCHours", -1), "23")
        XCTAssertEqual(call("getUTCMilliseconds", -1), "999")
        XCTAssertEqual(call("getUTCFullYear", .nan), "NaN")
        XCTAssertEqual(call("setUTCHours", 0, [25, 61, 61, 1001]), "93722001")
        XCTAssertEqual(call("setUTCSeconds", 0, [1, 2]), "1002")
        XCTAssertEqual(call("setUTCFullYear", 0, [2000, 1]), "949363200000")
        XCTAssertEqual(call("setUTCFullYear", .nan, [2000]), "946684800000")
        XCTAssertEqual(call("setUTCMonth", .nan, [1]), "NaN")
        XCTAssertEqual(call("setMilliseconds", 0, []), "NaN")
        XCTAssertEqual(call("setTime", 0, []), "NaN")
        XCTAssertEqual(call("setTime", 0, [5]), "5")
        XCTAssertEqual(call("setMilliseconds", 8.64e15, [1]), "NaN")
        // the record is updated
        let d = date(0); defer { justFree(h, d) }
        justFree(h, method("setUTCDate", this: d, [justNumber(400)]))
        XCTAssertEqual(show(method("toISOString", this: d)), "1971-02-04T00:00:00.000Z")
    }

    func testSetterConvertsArgumentsBeforeNaNCheck() {
        // ToNumber runs even when the time value is NaN (spec + jsc): a throwing valueOf propagates.
        let d = date(.nan); defer { justFree(h, d) }
        let f = justGet(h, justGlobal(h), justAtom(h, "Object")); justFree(h, f)
        XCTAssertEqual(show(method("setHours", this: d, [justNumberValueOfThrowing()])), "THROW RangeError: v")
    }
    private func justNumberValueOfThrowing() -> JustValue {
        let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
        let f = justNewNative(h, { hp, _, _, _, _ in justThrow(justHeap(hp), .rangeError, "v").bits }, name: JA.valueOf, length: 0)
        justSetOwn(h, o, JA.valueOf, f)
        return .obj(o)
    }

    // MARK: text

    func testTextMethods() {
        XCTAssertEqual(call("toISOString", 0), "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(call("toISOString", 8.64e15), "+275760-09-13T00:00:00.000Z")
        XCTAssertEqual(call("toISOString", -62198755200000), "-000001-01-01T00:00:00.000Z")
        XCTAssertEqual(call("toISOString", .nan), "THROW RangeError: Invalid Date")
        XCTAssertEqual(call("toUTCString", 0), "Thu, 01 Jan 1970 00:00:00 GMT")
        XCTAssertEqual(call("toGMTString", -62198755200000), "Fri, 01 Jan -0001 00:00:00 GMT")
        XCTAssertEqual(call("toString", .nan), "Invalid Date")
        XCTAssertEqual(call("toLocaleString", .nan), "Invalid Date")
        XCTAssertEqual(call("toJSON", 0), "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(call("toJSON", .nan), "null")
        if Self.newYork {
            XCTAssertEqual(call("toString", 0), "Wed Dec 31 1969 19:00:00 GMT-0500 (Eastern Standard Time)")
            XCTAssertEqual(call("toTimeString", 0), "19:00:00 GMT-0500 (Eastern Standard Time)")
            XCTAssertEqual(call("toDateString", 0), "Wed Dec 31 1969")
            XCTAssertEqual(call("getTimezoneOffset", -62198755200000), "296")
        }
        let d = date(0); defer { justFree(h, d) }
        XCTAssertEqual(show(method("toLocaleString", this: d, [str("de-DE"), utcOptions()])), "1.1.1970, 00:00:00")
        XCTAssertEqual(show(method("toLocaleString", this: d, [str("xx_")])), "THROW RangeError: invalid language tag: xx_")
    }
    private func utcOptions() -> JustValue {
        let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
        justSetOwn(h, o, justAtom(h, "timeZone"), str("UTC"))
        return .obj(o)
    }

    // MARK: @@toPrimitive, toJSON, brand

    func testToPrimitiveAndErrors() {
        let d = date(5); defer { justFree(h, d) }
        XCTAssertEqual(show(method("@@toPrimitive", this: d, [str("number")])), "5")
        XCTAssertEqual(show(method("@@toPrimitive", this: d, [str("x")])),
                       "THROW TypeError: Expected primitive hint to match one of 'default', 'number', 'string'.")
        XCTAssertEqual(show(method("@@toPrimitive", this: d, [])), "THROW TypeError: Date.prototype[Symbol.toPrimitive] expected a first argument.")
        XCTAssertEqual(show(method("@@toPrimitive", this: d, [.undefined])), "THROW TypeError: Primitive hint is not a string.")
        XCTAssertEqual(show(method("@@toPrimitive", this: justNumber(1), [str("number")])),
                       "THROW TypeError: Date.prototype[Symbol.toPrimitive] expected |this| to be an object.")
        let plain = JustValue.obj(justNewObject(h, proto: justIntrinsicObject(h, .objectProto))); defer { justFree(h, plain) }
        for m in ["getTime", "setTime", "toString", "toISOString", "getYear", "setYear", "toLocaleString", "valueOf"] {
            XCTAssertEqual(show(method(m, this: plain, [justNumber(1)])), "THROW TypeError: Type error", m)
        }
        XCTAssertEqual(show(method("toJSON", this: plain)), "THROW TypeError: toISOString is not a function")
        XCTAssertEqual(show(method("toJSON", this: .null)), "THROW TypeError: null is not an object")
        XCTAssertEqual(show(method("getTime", this: justNumber(1))), "THROW TypeError: Type error")
    }

    func testAnnexB() {
        XCTAssertEqual(call("setYear", 0, [.nan]), "NaN")
        if Self.newYork {
            XCTAssertEqual(call("getYear", 0), "69")
            XCTAssertEqual(call("setYear", .nan, [2000]), "946702800000")
        }
        let proto = justIntrinsicObject(h, .dateProto)!
        let a = justGet(h, proto, justAtom(h, "toGMTString")), b = justGet(h, proto, justAtom(h, "toUTCString"))
        XCTAssertEqual(a.bits, b.bits); justFree(h, a); justFree(h, b)
    }

    func testNoLeaks() {
        let before = h.pointee.liveObjects
        for i in 0..<100 {
            let d = date(Double(i) * 1e9)
            justFree(h, method("toString", this: d)); justFree(h, method("setHours", this: d, [justNumber(3)]))
            justFree(h, method("toLocaleString", this: d, [str("en-US")]))
            justFree(h, d)
        }
        XCTAssertEqual(h.pointee.liveObjects, before)
    }

    func testLocaleMethodsUseIntlLocaleAndFormatterOptions() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        for (method, options, expected) in [
            ("toLocaleDateString", "month:'long'", "Januar"),
            ("toLocaleDateString", "year:'numeric', calendar:'buddhist'", "2513 BE"),
            ("toLocaleString", "year:'numeric', numberingSystem:'arab'", "١٩٧٠"),
            ("toLocaleTimeString", "hour:'numeric', hourCycle:'h23'", "00 Uhr")
        ] {
            let result = ctx.eval(source: """
                (function () {
                    var locale = new Intl.Locale('de-DE'), o = {timeZone: 'UTC', \(options)};
                    var date = new Date(0), text = date.\(method)(locale, o);
                    return text + '|' + new Intl.DateTimeFormat(locale, o).format(date)
                })()
                """, filename: "date-locale.js")
            XCTAssertEqual(ctx.string(of: result), expected + "|" + expected, method)
            ctx.release(result)
        }
    }

    func testInvalidFormatMatcherUsesTheFormatterRangeError() {
        let runtime = JustRuntime()
        defer { runtime.teardown() }
        let ctx = runtime.newContext()
        let result = ctx.eval(source: """
            (function () {
                const options = {formatMatcher: 'invalid', dateStyle: 'other'};
                return [() => new Intl.DateTimeFormat('en', options),
                        () => new Date(0).toLocaleDateString('en', options)]
                    .map(f => { try { f() } catch(e) { return String(e) } }).join('|')
            })()
            """, filename: "date-format-matcher.js")
        defer { ctx.release(result) }
        let expected = #"RangeError: formatMatcher must be either "basic" or "best fit""#
        XCTAssertEqual(ctx.string(of: result), expected + "|" + expected)
    }

    // MARK: JS-level golden

    func testGoldenReplay() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/date.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var ran = 0, skipped = 0, zone = 0
        var bad: [String] = []
        let verbose = ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1"
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 2 else { continue }
            if cols.count > 2, cols[2] == "L", !Self.newYork { zone += 1; continue }
            let src = cols[0], want = cols[1]
            let v = ctx.eval(source: src, filename: "d.js")
            var got: String
            if v.isException {
                let e = ctx.takeException()
                if e.isObj {
                    let n = justGet(ctx.h, e.objPtr, JA.name), m = justGet(ctx.h, e.objPtr, JA.message)
                    got = "THROW " + (ctx.string(of: n) ?? "?") + ": " + (ctx.string(of: m) ?? "?")
                    ctx.release(n); ctx.release(m)
                } else { got = "THROW " + (ctx.string(of: e) ?? "?") }
                ctx.release(e)
            } else { got = ctx.string(of: v) ?? "?"; ctx.release(v) }
            if got == want { ran += 1; continue }
            // Not this package's: a construct the front end lacks, or a global/family not installed yet.
            if ["Just: unsupported", "unsupported", "Can't find variable", "is not a function", "is not a constructor"]
                .contains(where: { got.contains($0) && !want.contains($0) }) || (got.hasPrefix("THROW SyntaxError") && !want.contains("SyntaxError"))
                || (got == "THROW TypeError: undefined is not a function" && src.contains(".call("))     // Function.prototype.call: BLT-03
                || got.contains("not an object (reading") {                                               // property read on a primitive: VM

                skipped += 1; if verbose { print("SKIP \(src.prefix(80)) -> \(got.prefix(80))") }; continue
            }
            ran += 1
            bad.append("\(src)\n   want \(want)\n   got  \(got)")
        }
        print("DateBuiltinTests golden: \(ran) ran, \(skipped) skipped (front end), \(zone) zone-dependent not run, \(bad.count) mismatches")
        XCTAssertEqual(bad, [], "Date results differ from jsc")
        if ProcessInfo.processInfo.environment["JUST_DATE_STRICT"] == "1" { XCTAssertEqual(skipped, 0) }
    }
}
