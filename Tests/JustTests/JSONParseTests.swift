// JSONParseTests — BLT-23 (JSON.parse + reviver + source-text context, JSON.rawJSON). Every error text is compared with
// the jsc capture (Scripts/just_jsc_probes.js rows tmpl.jsonP.*: the table below replays each probe's argument);
// values expected from the system jsc (probe scripts quoted in comments). Inputs go through the runtime API (the front
// end does not compile strings yet); every text is parsed from Latin-1 AND from UTF-16 storage. The JS table at the end
// runs where the front end compiles it.

import XCTest
@testable import Just

final class JSONParseTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var parse: JustValue = .undefined, stringify: JustValue = .undefined, raw: JustValue = .undefined
    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        let json = ctx.get(ctx.global, "JSON")
        parse = ctx.get(json, "parse"); stringify = ctx.get(json, "stringify"); raw = ctx.get(json, "rawJSON")
        ctx.release(json)
    }
    override func tearDown() {
        ctx.release(parse); ctx.release(stringify); ctx.release(raw)
        ctx = nil; rt.teardown(); rt = nil
    }

    // MARK: helpers
    func wide(_ s: String) -> JustValue { let u = Array(s.utf16); return u.withUnsafeBufferPointer { justNewStringUTF16(ctx.h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) } }
    func caught(_ r: JustValue) -> String? {
        guard r.isException else { return nil }
        let e = ctx.takeException(); defer { ctx.release(e) }
        return "!" + (ctx.string(of: e) ?? "?")
    }
    /// JSON.stringify of a value (borrowed); "undefined" for undefined.
    func show(_ v: JustValue) -> String {
        let r = ctx.call(stringify, this: .undefined, args: [v])
        defer { ctx.release(r) }
        if let e = caught(r) { return e }
        if r.isUndefined { return "undefined" }
        return ctx.string(of: r) ?? "?"
    }
    /// JSON.parse(arg [, reviver]) shown through JSON.stringify, or "!Name: message". `arg` consumed.
    func P(_ arg: JustValue, _ reviver: JustValue = .undefined) -> String {
        let r = ctx.call(parse, this: .undefined, args: [arg, reviver])
        defer { ctx.release(r); ctx.release(arg) }
        if let e = caught(r) { return e }
        return show(r)
    }
    /// Both storages of `s` give `want`.
    func both(_ s: String, _ want: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(P(ctx.string(s)), want, "latin1/auto: \(s.debugDescription)", file: file, line: line)
        XCTAssertEqual(P(wide(s)), want, "utf16: \(s.debugDescription)", file: file, line: line)
    }
    func R(_ arg: JustValue) -> String {
        let r = ctx.call(raw, this: .undefined, args: [arg])
        defer { ctx.release(r); ctx.release(arg) }
        if let e = caught(r) { return e }
        return show(r)
    }
    func cap(_ id: String) -> String {
        guard let r = jscCapturedTexts.first(where: { $0.id == id }) else { XCTFail("no probe \(id)"); return "" }
        return "!\(r.name): \(r.text)"
    }
    func native(_ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue) -> JustValue {
        ctx.makeFunction(name: "r", length: 2, body)
    }

    // MARK: error texts (each row = a probe in Scripts/just_jsc_probes.js)
    static let parseErrors: [(String, String)] = [
        ("tmpl.jsonParseEnd", ""), ("rt.jsonParse", "{"), ("tmpl.jsonParseTok", "{\"a\":x}"),
        ("tmpl.jsonP.eofWs", " \t"), ("tmpl.jsonP.eofArr", "["), ("tmpl.jsonP.eofValue", "{\"a\":"),
        ("tmpl.jsonP.expBrace", "{\"a\":1"), ("tmpl.jsonP.expBraceKey", "{1:2}"), ("tmpl.jsonP.expBraceId", "{a:1}"),
        ("tmpl.jsonP.expBraceTok", "{\"a\":1:"), ("tmpl.jsonP.expBracket", "[1 2]"), ("tmpl.jsonP.expBracketEof", "[1"),
        ("tmpl.jsonP.expColon", "{\"a\" 1}"), ("tmpl.jsonP.expColon2", "{\"a\":1,\"b\""), ("tmpl.jsonP.propName", "{\"a\":1,}"),
        ("tmpl.jsonP.propNameEof", "{\"a\":1,"), ("tmpl.jsonP.trailComma", "[1,2,]"), ("tmpl.jsonP.unexpRBrace", "}"),
        ("tmpl.jsonP.unexpRBrack", "[}"), ("tmpl.jsonP.unexpComma", "[,1]"), ("tmpl.jsonP.unexpDot", ".5"),
        ("tmpl.jsonP.unexpColon", ":"), ("tmpl.jsonP.unexpLParen", "("), ("tmpl.jsonP.unexpRParen", ")"),
        ("tmpl.jsonP.unexpAssign", "="), ("tmpl.jsonP.unexpSemi", ";"), ("tmpl.jsonP.unexpRBr2", "]"),
        ("tmpl.jsonP.ident", "a1$_b"), ("tmpl.jsonP.identTru", "tru"), ("tmpl.jsonP.identUndef", "undefined"),
        ("tmpl.jsonP.trailing", "1 2"), ("tmpl.jsonP.trailTrue", "truex"), ("tmpl.jsonP.leadZero", "01"),
        ("tmpl.jsonP.trailClose", "[1]]"), ("tmpl.jsonP.single", "{'a':1}"), ("tmpl.jsonP.singleLate", "[1 'x']"),
        ("tmpl.jsonP.unterm", "\"abc"), ("tmpl.jsonP.untermCtl", "\"a\u{1}\""), ("tmpl.jsonP.untermBs", "\"\\"),
        ("tmpl.jsonP.untermEsc", "\"\\u0041"), ("tmpl.jsonP.badEscape", "\"\\x\""), ("tmpl.jsonP.badEscapeQ", "\"\\'\""),
        ("tmpl.jsonP.badUnicode", "\"\\u12g4\""), ("tmpl.jsonP.badUnicode2", "\"\\u00\"x"), ("tmpl.jsonP.shortUnicode", "\"\\u12"),
        ("tmpl.jsonP.unrecog", "/"), ("tmpl.jsonP.unrecogPlus", "+1"), ("tmpl.jsonP.unrecogLate", "[1 /]"),
        ("tmpl.jsonP.unrecogLatin", "\u{e9}"), ("tmpl.jsonP.unrecogWide", "\u{100}"), ("tmpl.jsonP.unrecogNbsp", "\u{a0}1"),
        ("tmpl.jsonP.badNumber", "-"), ("tmpl.jsonP.badNumber2", "-a"), ("tmpl.jsonP.badFrac", "1."),
        ("tmpl.jsonP.badFrac2", "1.e3"), ("tmpl.jsonP.badExp", "1e"), ("tmpl.jsonP.badExp2", "1e+"),
    ]
    func testErrorTexts() {
        for (id, text) in Self.parseErrors { both(text, cap(id)) }
        XCTAssertEqual(P(.undefined), cap("tmpl.jsonP.identUndef"))
        // long strings: the SWAR run then the failure
        both("\"" + String(repeating: "abcdefgh", count: 5) + "\u{1}\"", cap("tmpl.jsonP.untermCtl"))
        both("[\"" + String(repeating: "z", count: 37) + "\\x\"]", cap("tmpl.jsonP.badEscape"))
    }
    static let rawErrors: [(String, String)] = [
        ("tmpl.jsonP.rawEmpty", ""), ("tmpl.jsonP.rawStartSp", " 1"), ("tmpl.jsonP.rawStartTab", "\t1"),
        ("tmpl.jsonP.rawEndNl", "1\n"), ("tmpl.jsonP.rawObject", "{}"), ("tmpl.jsonP.rawArray", "[1]"),
        ("tmpl.jsonP.rawTrailing", "1 x"), ("tmpl.jsonP.rawLeadZero", "01"), ("tmpl.jsonP.rawLexErr", "1 /"),
        ("tmpl.jsonP.rawIdent", "abc"), ("tmpl.jsonP.rawRBrack", "]"),
    ]
    func testRawJSON() {
        for (id, text) in Self.rawErrors {
            XCTAssertEqual(R(ctx.string(text)), cap(id), id)
            XCTAssertEqual(R(wide(text)), cap(id), id)
        }
        // raw "a" => OK "a"; 1, true, null, -0, 1e3, "\u0041" serialize verbatim (jsc)
        for t in ["\"a\"", "1", "true", "null", "-0", "1e3", "\"\\u0041\""] { XCTAssertEqual(R(ctx.string(t)), t) }
        XCTAssertEqual(R(.int(5)), "5")
        XCTAssertEqual(R(.null), "null")
        let r = ctx.call(raw, this: .undefined, args: [ctx.string("1")])
        XCTAssertEqual(ctx.call(ctx.get(ctx.get(ctx.global, "JSON"), "isRawJSON"), this: .undefined, args: [r]).bits, JustValue.trueValue.bits)
        XCTAssertEqual(r.objPtr.pointee.shape.pointee.proto, nil)
        ctx.release(r)
    }

    // MARK: values
    func testValues() {
        both("true", "true"); both(" \t\n\r[ ] ", "[]"); both("{}", "{}"); both("null", "null")
        both("1e400", "null"); both("123456789012345678901", "123456789012345680000"); both("1E2", "100"); both("1e-2", "0.01")
        both("1.0e+01", "10"); both("9007199254740993", "9007199254740992"); both("0.30000000000000004", "0.30000000000000004")
        both("1.7976931348623157e308", "1.7976931348623157e+308"); both("5e-324", "5e-324"); both("[1e1000]", "[null]")
        both("-123456789", "-123456789"); both("999999999", "999999999"); both("1234567890", "1234567890"); both("-2147483648", "-2147483648")
        both("\"\\u00e9\\uD83D\\uDE00\"", "\"\u{e9}\u{1F600}\"")
        both("\"\\/\\b\\f\\n\\r\\t\"", "\"/\\b\\f\\n\\r\\t\"")
        both("\"\\u0000\"", "\"\\u0000\""); both("\"\\uD800\"", "\"\\ud800\"")
        both("\"\u{2028}\u{e9}\"", "\"\u{2028}\u{e9}\"")
        both("{\"__proto__\":1}", "{\"__proto__\":1}")
        both("{\"b\":1,\"a\":2,\"b\":3}", "{\"b\":3,\"a\":2}")
        both("{\"1\":1,\"a\":2,\"0\":3}", "{\"0\":3,\"1\":1,\"a\":2}")
        both("{\"\\u0061\":1,\"a\":2}", "{\"a\":2}")
        both("[1,\"x\",[true,false,null],{\"k\":[{}]}]", "[1,\"x\",[true,false,null],{\"k\":[{}]}]")
        for p in 0..<20 {   // an escape in every SWAR word position
            var s = String(repeating: "y", count: 20); s.insert(contentsOf: "\\n", at: s.index(s.startIndex, offsetBy: p))
            both("\"" + s + "\"", "\"" + s + "\"")
        }
        for (t, neg) in [("-0", true), ("-0.0", true), ("-1e-400", true), ("0e0", false)] {
            let r = ctx.call(parse, this: .undefined, args: [ctx.string(t)])
            XCTAssertTrue(r.isDouble || r.isInt, t)
            XCTAssertEqual(r.isDouble && r.dbl == 0 && r.dbl.sign == .minus, neg, t)
            ctx.release(r)
        }
        // {"__proto__":1}: own data property, prototype stays Object.prototype
        let o = ctx.call(parse, this: .undefined, args: [ctx.string("{\"__proto__\":[1]}")])
        XCTAssertEqual(o.objPtr.pointee.shape.pointee.proto, justIntrinsicObject(ctx.h, .objectProto))
        ctx.release(o)
        // ToString of the argument
        XCTAssertEqual(P(.int(1)), "1"); XCTAssertEqual(P(.null), "null"); XCTAssertEqual(P(.trueValue), "true")
    }
    func testShapesShared() {
        let a = ctx.call(parse, this: .undefined, args: [ctx.string("[{\"x\":1,\"y\":2},{\"x\":3,\"y\":4}]")])
        let e0 = ctx.get(a, index: 0), e1 = ctx.get(a, index: 1)
        XCTAssertEqual(e0.objPtr.pointee.shape, e1.objPtr.pointee.shape)
        ctx.release(e0); ctx.release(e1); ctx.release(a)
    }
    func testDeepNestingAndLeaks() {
        let before = rt.stats.liveObjects
        let d = 200_000
        XCTAssertEqual(P(ctx.string(String(repeating: "[", count: d) + String(repeating: "]", count: d))).count, 2 * d)
        let o = String(repeating: "{\"a\":", count: 50_000) + "1" + String(repeating: "}", count: 50_000)
        XCTAssertEqual(P(ctx.string(o)).count, o.count)
        // failures free everything they built
        XCTAssertTrue(P(ctx.string(String(repeating: "[{\"a\":[1,\"s\",", count: 1000) + "x")).hasPrefix("!SyntaxError"))
        XCTAssertTrue(P(ctx.string("{\"a\":{\"b\":[1,2,{\"c\":3}],\"d\":1,")).hasPrefix("!SyntaxError"))
        XCTAssertEqual(rt.stats.liveObjects, before)
    }

    // MARK: reviver
    /// Runs JSON.parse(text, logging reviver); log entries "key:value:context" joined by " ; ", then " => result".
    func revive(_ text: String, _ act: @escaping (JustContext, JustValue, String, JustValue) -> JustValue? = { _, _, _, _ in nil }) -> String {
        var log: [String] = []
        let f = native { [unowned self] c, this, a in
            let k = c.string(of: a[0]) ?? "?"
            log.append(k + ":" + self.show(a[1]) + ":" + self.show(a[2]))
            XCTAssertEqual(a.count, 3)
            return act(c, this, k, a[1]) ?? c.retain(a[1])
        }
        let r = P(ctx.string(text), f)
        ctx.release(f)
        return log.joined(separator: " ; ") + " => " + r
    }
    func testReviverSourceContext() {
        // probe p3.js (jsc): the source is given only while the value is unchanged (SameValue)
        XCTAssertEqual(revive("[1,2]") { c, this, k, _ in if k == "0" { c.set(this, index: 1, .int(2)) }; return nil },
                       "0:1:{\"source\":\"1\"} ; 1:2:{\"source\":\"2\"} ; :[1,2]:{} => [1,2]")
        XCTAssertEqual(revive("[1,2]") { c, this, k, _ in if k == "0" { c.set(this, index: 1, .int(5)) }; return nil },
                       "0:1:{\"source\":\"1\"} ; 1:5:{} ; :[1,5]:{} => [1,5]")
        XCTAssertEqual(revive("{\"a\":1,\"b\":[3]}") { c, this, k, _ in if k == "a" { c.set(this, "b", .int(4)) }; return nil },
                       "a:1:{\"source\":\"1\"} ; b:4:{} ; :{\"a\":1,\"b\":4}:{} => {\"a\":1,\"b\":4}")
        XCTAssertEqual(revive("{\"a\":1,\"b\":[3]}") { c, this, k, _ in if k == "a" { c.set(this, "b", c.makeArray([.int(3)])) }; return nil },
                       "a:1:{\"source\":\"1\"} ; 0:3:{} ; b:[3]:{} ; :{\"a\":1,\"b\":[3]}:{} => {\"a\":1,\"b\":[3]}")
        XCTAssertEqual(revive("{\"a\":\"x\\u0041\",\"b\":-0.5e1,\"c\":true,\"d\":null}"),
                       "a:\"xA\":{\"source\":\"\\\"x\\\\u0041\\\"\"} ; b:-5:{\"source\":\"-0.5e1\"} ; c:true:{\"source\":\"true\"} ; d:null:{\"source\":\"null\"} ; :{\"a\":\"xA\",\"b\":-5,\"c\":true,\"d\":null}:{} => {\"a\":\"xA\",\"b\":-5,\"c\":true,\"d\":null}")
        XCTAssertEqual(revive("[ 1 , \"a\" ]"), "0:1:{\"source\":\"1\"} ; 1:\"a\":{\"source\":\"\\\"a\\\"\"} ; :[1,\"a\"]:{} => [1,\"a\"]")
        XCTAssertEqual(revive("[[1],[2]]"), "0:1:{\"source\":\"1\"} ; 0:[1]:{} ; 0:2:{\"source\":\"2\"} ; 1:[2]:{} ; :[[1],[2]]:{} => [[1],[2]]")
        XCTAssertEqual(revive("{\"a\":1,\"a\":2}"), "a:2:{\"source\":\"2\"} ; :{\"a\":2}:{} => {\"a\":2}")
        XCTAssertEqual(revive("{\"1\":1,\"a\":2,\"0\":3}"),
                       "0:3:{\"source\":\"3\"} ; 1:1:{\"source\":\"1\"} ; a:2:{\"source\":\"2\"} ; :{\"0\":3,\"1\":1,\"a\":2}:{} => {\"0\":3,\"1\":1,\"a\":2}")
        XCTAssertEqual(revive("[1,2,3]") { c, this, k, _ in if k == "0" { _ = justArraySetLength(c.h, this.objPtr, 1) }; return nil },
                       "0:1:{\"source\":\"1\"} ; 1:undefined:{} ; 2:undefined:{} ; :[1]:{} => [1]")
        // UTF-16 text: the source slice comes from the wide units
        var log = ""
        let f = native { [unowned self] c, _, a in log += self.show(a[2]) + ";"; return c.retain(a[1]) }
        XCTAssertEqual(P(wide("[\"\u{100}\",7]"), f), "[\"\u{100}\",7]")
        XCTAssertEqual(log, "{\"source\":\"\\\"\u{100}\\\"\"};{\"source\":\"7\"};{};")
        ctx.release(f)
    }
    func testReviverResults() {
        // probe p2.js (jsc)
        XCTAssertTrue(revive("[1,2,3]") { _, _, k, _ in k == "1" ? .undefined : nil }.hasSuffix(" => [1,null,3]"))
        XCTAssertTrue(revive("{\"a\":1,\"b\":2}") { c, this, k, _ in if k == "a" { _ = c.delete(this, "b") }; return nil }.hasSuffix(" => {\"a\":1}"))
        XCTAssertTrue(revive("{\"a\":1}") { c, _, k, v in k == "" ? nil : c.makeArray([c.string(k), c.retain(v)]) }.hasSuffix(" => {\"a\":[\"a\",1]}"))
        XCTAssertTrue(revive("[1,2]") { _, _, k, _ in k == "0" ? .int(9) : nil }.hasSuffix(" => [9,2]"))
        // holder of the root: {"": value}, Object.prototype
        let f = native { c, this, a in
            XCTAssertEqual(this.objPtr.pointee.shape.pointee.proto, justIntrinsicObject(c.h, .objectProto))
            return c.retain(a[1])
        }
        XCTAssertEqual(P(ctx.string("5"), f), "5"); ctx.release(f)
        // a throwing reviver propagates; non-callable reviver is ignored
        let t = native { c, _, _ in c.throwError("boom") }
        XCTAssertEqual(P(ctx.string("[1]"), t), "!Error: boom"); ctx.release(t)
        let o = ctx.makeObject()
        XCTAssertEqual(P(ctx.string("[1]"), o), "[1]"); ctx.release(o)
    }
    func testReviverDeepAndLeaks() {
        let before = rt.stats.liveObjects
        var n = 0
        let f = native { c, _, a in n += 1; return c.retain(a[1]) }
        let d = 100_000
        XCTAssertEqual(P(ctx.string(String(repeating: "[", count: d) + String(repeating: "]", count: d)), f).count, 2 * d)
        XCTAssertEqual(n, d)
        let t = native { c, _, a in c.string(of: a[0]) == "b" ? c.throwError("x") : c.retain(a[1]) }
        XCTAssertEqual(P(ctx.string("{\"a\":[1,{\"q\":2}],\"z\":{\"b\":1}}"), t), "!Error: x")
        ctx.release(f); ctx.release(t)
        XCTAssertEqual(rt.stats.liveObjects, before)
    }
    func testNameLength() {
        XCTAssertEqual(ctx.string(of: ctx.get(parse, "name")), "parse"); XCTAssertEqual(ctx.get(parse, "length").int32, 2)
        XCTAssertEqual(ctx.string(of: ctx.get(raw, "name")), "rawJSON"); XCTAssertEqual(ctx.get(raw, "length").int32, 1)
    }

    // MARK: JS-level table (runs where the front end compiles it; expected from jsc)
    func testJSTable() {
        let cases: [(String, String)] = [
            ("JSON.stringify(JSON.parse('{\"a\":[1,2,{\"b\":null}]}'))", "{\"a\":[1,2,{\"b\":null}]}"),
            ("JSON.stringify(JSON.parse('[1,2,3]', function(k,v){ return k==='1'?undefined:v; }))", "[1,null,3]"),
            ("var s=[]; JSON.parse('{\"a\":1.50}', function(k,v,c){ s.push(c.source); return v; }); JSON.stringify(s)", "[\"1.50\",null]"),   // jsc
            ("JSON.stringify(JSON.rawJSON('1e3'))", "1e3"),
            ("try { JSON.parse('{') } catch (e) { e.name + ': ' + e.message }", "SyntaxError: JSON Parse error: Expected '}'"),
        ]
        var ran = 0
        for (src, want) in cases {
            let v = ctx.eval(source: src, filename: "t.js")
            defer { ctx.release(v) }
            if v.isException { ctx.release(ctx.takeException()); continue }
            ran += 1
            XCTAssertEqual(ctx.string(of: v), want, src)
        }
        print("JSONParse JS table: ran \(ran)/\(cases.count)")
    }
}
