// RegExpBuiltinTests — BLT-30: the RegExp object through the runtime API (natives called with justCall /
// justConstruct; the compilers take no string or regex literals before PARSE-16).
//
// Golden/regexp.jsc.txt comes from the system JavaScriptCore via Tools/blt30/capture.sh (never by hand): constructor
// results (source, flags, toString, the eight flag getters) or the thrown error, exec results (elements, index,
// input, groups, indices + groups for /d, lastIndex after, the legacy statics), test results and RegExp.escape.
// Each line is replayed here and must agree exactly. Further cases below check error texts against the probe
// capture (JscCapturedTexts.swift), ordering/brand rules, and that records are released (justPayloadLive).

import XCTest
@testable import Just

final class RegExpBuiltinTests: XCTestCase {
    private var h: JustHeapPtr!
    override func setUp() { var o = JustOptions(); h = withUnsafePointer(to: &o) { justHeapCreate($0) } }
    override func tearDown() { justHeapDestroy(h); h = nil }

    // MARK: helpers

    private func units(_ t: Substring) -> [UInt16] {
        var r: [UInt16] = []; var i = t.index(after: t.startIndex)
        while i < t.endIndex { let j = t.index(i, offsetBy: 4); r.append(UInt16(t[i..<j], radix: 16)!); i = j }
        return r
    }
    private func str(_ u: [UInt16]) -> JustValue {
        u.withUnsafeBufferPointer { justNewStringUTF16(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
    }
    private func str(_ s: String) -> JustValue { str(Array(s.utf16)) }
    private func tok(_ v: JustValue) -> String {
        if v.isUndefined { return "u" }
        if v.isString {
            let u = justStringCellUnits(v.strPtr)
            return "s" + (0..<u.count).map { String(format: "%04x", u[$0]) }.joined()
        }
        if v.isNumber { let d = v.number; return d == d.rounded() ? String(Int(d)) : String(d) }
        return "?"
    }
    private func swift(_ v: JustValue) -> String {
        let u = justStringCellUnits(v.strPtr); return String(decoding: (0..<u.count).map { u[$0] }, as: UTF16.self)
    }
    private var ctor: JustValue { justIntrinsic(h, .regexpCtor) }
    private func get(_ o: JustValue, _ k: String) -> JustValue { justGetV(h, o, justAtom(h, k)) }
    private func excText() -> String {
        let t = justExceptionText(h)
        if let c = t.range(of: ": ") { return "E" + t[..<c.lowerBound] + ":" + t[c.upperBound...] }
        return "E" + t
    }
    private func construct(_ args: [JustValue]) -> JustValue {
        args.withUnsafeBufferPointer { justConstruct(h, ctor, newTarget: ctor, $0.baseAddress, $0.count) }
    }
    private func call(_ f: JustValue, _ this: JustValue, _ args: [JustValue]) -> JustValue {
        args.withUnsafeBufferPointer { justCall(h, f, this, $0.baseAddress, $0.count) }
    }
    private func method(_ holder: JustIntrinsic, _ name: String) -> JustValue { get(justIntrinsic(h, holder), name) }
    private func getterOf(_ holder: JustIntrinsic, _ name: String) -> JustValue {
        var d = JustPropDesc(value: .undefined, getter: .undefined, setter: .undefined, flags: 0)
        _ = justGetOwn(h, justIntrinsicObject(h, holder)!, justAtom(h, name), &d)
        let g = d.getter; justDup(g); justFreePropDesc(h, &d)
        return g
    }
    private func legacy() -> String {
        ["lastMatch", "leftContext", "rightContext", "lastParen", "$1", "$2", "$9", "input"].map { k in
            let v = get(ctor, k); defer { justFree(h, v) }; return tok(v)
        }.joined(separator: ",")
    }
    private func pairs(_ a: JustValue) -> String {
        let n = Int(a.objPtr.pointee.u32)
        return (0..<n).map { i -> String in
            let p = justGetIndex(h, a.objPtr, UInt32(i)); defer { justFree(h, p) }
            if p.isUndefined { return "u" }
            let s = justGetIndex(h, p.objPtr, 0), e = justGetIndex(h, p.objPtr, 1)
            return tok(s) + "-" + tok(e)
        }.joined(separator: ",")
    }
    private func groupsText(_ g: JustValue, _ f: (JustValue) -> String) -> String {
        if g.isUndefined { return "u" }
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        XCTAssertTrue(justOwnKeys(h, g.objPtr, .strings, &keys))
        defer { justListFree(h, &keys) }
        XCTAssertTrue(justGetPrototypeOf(h, g.objPtr).isNull)
        return (0..<keys.count).map { i -> String in
            let k = keys.ptr![i]; let v = justGetV(h, g, justAtom(h, swift(k))); defer { justFree(h, v) }
            return tok(k) + ":" + f(v)
        }.joined(separator: ";")
    }
    private func ser(_ m: JustValue) -> String {
        if m.isNull { return "null" }
        let o = m.objPtr
        let n = Int(o.pointee.u32)
        var r = "M:" + (0..<n).map { i -> String in let v = justGetIndex(h, o, UInt32(i)); defer { justFree(h, v) }; return tok(v) }.joined(separator: ",")
        let idx = get(m, "index"), inp = get(m, "input"), g = get(m, "groups")
        r += "|i=" + tok(idx) + "|in=" + tok(inp) + "|g=" + groupsText(g, tok)
        justFree(h, idx); justFree(h, inp); justFree(h, g)
        if justHas(h, o, justAtom(h, "indices")) == 1 {
            let d = get(m, "indices"), dg = get(d, "groups")
            r += "|d=" + pairs(d) + "|dg=" + groupsText(dg) { p in p.isUndefined ? "u" : {
                let s = justGetIndex(h, p.objPtr, 0), e = justGetIndex(h, p.objPtr, 1); return tok(s) + "-" + tok(e) }() }
            justFree(h, dg); justFree(h, d)
        }
        return r
    }

    // MARK: the jsc corpus

    func testCorpusMatchesJSC() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/regexp.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        let live0 = justPayloadLive
        var bad: [String] = [], n = 0
        let exec = method(.regexpProto, "exec"), test = method(.regexpProto, "test"), esc = get(ctor, "escape")
        defer { justFree(h, exec); justFree(h, test); justFree(h, esc) }
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0 }
            var got = ""
            switch f[0] {
            case "C":
                let p = str(units(f[1])), fl = str(units(f[2]))
                let re = construct([p, fl])
                if re.isException { got = excText(); _ = justTakeException(h) }
                else {
                    let parts = ["source", "flags"].map { k -> String in let v = get(re, k); defer { justFree(h, v) }; return tok(v) }
                    let ts = method(.regexpProto, "toString"); let s = call(ts, re, []); justFree(h, ts)
                    let bits = ["hasIndices", "global", "ignoreCase", "multiline", "dotAll", "unicode", "unicodeSets", "sticky"]
                        .map { k -> String in let v = get(re, k); defer { justFree(h, v) }; return v.boolValue ? "1" : "0" }.joined()
                    got = (parts + [tok(s), bits]).joined(separator: "|")
                    justFree(h, s); justFree(h, re)
                }
                justFree(h, p); justFree(h, fl)
            case "X", "T":
                let p = str(units(f[1])), fl = str(units(f[2])), inp = str(units(f[3]))
                let re = construct([p, fl]); XCTAssertFalse(re.isException)
                XCTAssertEqual(justSetV(h, re, JA.lastIndex, .int(Int32(f[4])!)), 1)
                let r = call(f[0] == "X" ? exec : test, re, [inp])
                if r.isException { got = excText(); _ = justTakeException(h) }
                else {
                    let li = get(re, "lastIndex")
                    got = (f[0] == "X" ? ser(r) : (r.boolValue ? "T" : "F")) + "|li=" + tok(li)
                    if f[0] == "X" { got += "|L=" + legacy() }
                    justFree(h, li); justFree(h, r)
                }
                justFree(h, re); justFree(h, p); justFree(h, fl); justFree(h, inp)
            case "Q":
                let s = str(units(f[1])); let r = call(esc, ctor, [s])
                got = r.isException ? excText() : tok(r); justFree(h, r); justFree(h, s)
            default: XCTFail("line kind \(f[0])"); continue
            }
            let want = String(f[f[0] == "C" ? 3 : (f[0] == "Q" ? 2 : 5)])
            if got != want { bad.append("\(line)\n    got \(got)") }
            n += 1
        }
        XCTAssertEqual(justPayloadLive, live0, "RegExp records leaked")
        XCTAssertGreaterThan(n, 5000)
        if !bad.isEmpty { XCTFail("\(bad.count)/\(n) mismatches:\n" + bad.prefix(40).joined(separator: "\n")) }
    }

    // MARK: texts, brand checks, order

    private func cap(_ id: String) -> String { jscCapturedTexts.first { $0.id == id }!.text }
    private func throwsText(_ r: JustValue) -> String {
        XCTAssertTrue(r.isException); let t = justExceptionText(h); _ = justTakeException(h)
        return String(t[t.range(of: ": ")!.upperBound...])
    }

    func testErrorTexts() {
        let obj = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto)); defer { justFree(h, obj) }
        let one = JustValue.int(1)
        let exec = method(.regexpProto, "exec"), test = method(.regexpProto, "test"), ts = method(.regexpProto, "toString")
        let comp = method(.regexpProto, "compile"), esc = get(ctor, "escape")
        defer { [exec, test, ts, comp, esc].forEach { justFree(h, $0) } }
        XCTAssertEqual(throwsText(call(exec, obj, [])), cap("rt.regexpExecThis"))
        XCTAssertEqual(throwsText(call(test, one, [])), cap("rt.re.testThis"))
        XCTAssertEqual(throwsText(call(ts, one, [])), cap("rt.re.toStringThis"))
        XCTAssertEqual(throwsText(call(comp, obj, [])), cap("rt.re.compileThis"))
        XCTAssertEqual(throwsText(call(esc, ctor, [one])), cap("rt.re.escapeNotString"))
        let flags = getterOf(.regexpProto, "flags"); defer { justFree(h, flags) }
        XCTAssertEqual(throwsText(call(flags, one, [])), cap("rt.re.flagsThis"))
        for n in ["global", "ignoreCase", "multiline", "dotAll", "unicode", "unicodeSets", "sticky", "hasIndices", "source"] {
            let g = getterOf(.regexpProto, n)
            XCTAssertEqual(throwsText(call(g, obj, [])), cap("tmpl.reProtoGetter." + n))
            XCTAssertEqual(justJscRegExpProtoGetterText(n), cap("tmpl.reProtoGetter." + n))
            let onProto = call(g, justIntrinsic(h, .regexpProto), [])
            XCTAssertEqual(tok(onProto), n == "source" ? "s0028003f003a0029" : "u")
            justFree(h, onProto); justFree(h, g)
        }
        for n in ["lastMatch", "lastParen", "leftContext", "rightContext", "multiline"] {
            let g = getterOf(.regexpCtor, n)
            XCTAssertEqual(throwsText(call(g, obj, [])), cap("tmpl.reLegacyGetter." + n)); justFree(h, g)
        }
        let d1 = getterOf(.regexpCtor, "$1"), inp = getterOf(.regexpCtor, "input")
        XCTAssertEqual(throwsText(call(d1, obj, [])), cap("rt.re.staticNThis"))
        XCTAssertEqual(throwsText(call(inp, obj, [])), cap("rt.re.inputGetThis"))
        justFree(h, d1); justFree(h, inp)
        // compile: flags with a RegExp pattern; legacy features off for a subclass-made instance
        let re = construct([str("a")]), re2 = construct([str("b")])
        XCTAssertEqual(throwsText(call(comp, re, [re2, str("g")])), cap("rt.re.compileFlags"))
        re.objPtr.pointee.b |= JustRegExpWord.legacyDisabled
        XCTAssertEqual(throwsText(call(comp, re, [str("c")])), cap("rt.re.legacyDisabled"))
        // frozen global regexp: the lastIndex write throws
        let g = construct([str("a"), str("g")])
        XCTAssertEqual(justSetIntegrity(h, g.objPtr, .frozen), 1)
        XCTAssertEqual(throwsText(call(exec, g, [str("b")])), cap("rt.re.frozenLastIndex"))
        // exec result of a user `exec` must be an object or null
        let fake = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
        _ = justDefineValue(h, fake.objPtr, JA.exec, justDupped(ts), flags: JP.cwe)      // returns a string
        XCTAssertEqual(throwsText(call(test, fake, [str("x")])), cap("rt.re.execResult"))
        [re, re2, g, fake].forEach { justFree(h, $0) }
    }

    func testCallWithoutNewReturnsSameRegExpAndLastIndexShape() {
        let re = construct([str("a"), str("g")])
        let same = call(ctor, .undefined, [re])
        XCTAssertEqual(same.bits, re.bits)                 // IsRegExp + constructor === RegExp
        let copy = call(ctor, .undefined, [re, str("i")])
        XCTAssertNotEqual(copy.bits, re.bits)
        let fl = get(copy, "flags"); XCTAssertEqual(swift(fl), "i"); justFree(h, fl)
        // lastIndex: own, {W}, value 0
        var d = JustPropDesc(value: .undefined, getter: .undefined, setter: .undefined, flags: 0)
        XCTAssertEqual(justGetOwn(h, re.objPtr, JA.lastIndex, &d), 1)
        XCTAssertEqual(d.flags & JP.cwe, JP.writable)
        XCTAssertEqual(d.value.bits, JustValue.int(0).bits)
        justFreePropDesc(h, &d)
        [re, same, copy].forEach { justFree(h, $0) }
    }

    func testExecDisjunctionPreservesOrderAndRecompilation() {
        let re = construct([]), exec = method(.regexpProto, "exec"), compile = method(.regexpProto, "compile")
        defer { justFree(h, re); justFree(h, exec); justFree(h, compile) }
        for (pattern, flags, input, expected) in [
            ("abc|a|x", "", "ab", "a"), ("a|abc|x", "", "abc", "a"),
            ("a(q)|b+|a(c)", "d", "ac", "ac"), ("a$|c|d", "", "xad", "d"),
            ("foo|/[^/]+/|[+q/]+", "y", "/++", "/++"), ("c|d|x", "y", "zc", nil),
            ("[😀]+|🙂|a", "u", "z🙂", "🙂"), ("[A-C]|x|q", "i", "cz", "c"),
            ("a|b|", "", "z", ""), ("(?:a|b|c)+z", "", "xbcbz", "bcbz")
        ] as [(String, String, String, String?)] {
            let p = str(pattern), f = str(flags), s = str(input)
            let compiled = call(compile, re, [p, f])
            let match = call(exec, re, [s])
            defer { for v in [p, f, s, compiled, match] { justFree(h, v) } }
            XCTAssertFalse(compiled.isException)
            if let expected {
                guard match.isObj else { XCTFail(pattern); continue }
                let part = justGetIndex(h, match.objPtr, 0)
                defer { justFree(h, part) }
                XCTAssertEqual(swift(part), expected, pattern)
            } else {
                XCTAssertTrue(match.isNull, pattern)
            }
        }
    }

    func testLiteralHookAndLeaks() {
        let live0 = justPayloadLive
        let src = str("(?<y>\\d{4})-(?<m>\\d\\d)")
        let re = justRegExpNewLiteral(h, source: src, flagBits: JustRegExpFlag.global | JustRegExpFlag.hasIndices)
        XCTAssertTrue(re.isObj)
        let exec = method(.regexpProto, "exec")
        let m = call(exec, re, [str("on 2024-05-01")])
        XCTAssertEqual(ser(m), "M:s0032003000320034002d00300035,s0032003000320034,s00300035|i=3|in=s006f006e00200032003000320034002d00300035002d00300031|g=s0079:s0032003000320034;s006d:s00300035|d=3-10,3-7,8-10|dg=s0079:3-7;s006d:8-10")
        let li = get(re, "lastIndex"); XCTAssertEqual(tok(li), "10")
        [m, li, exec, re, src].forEach { justFree(h, $0) }
        XCTAssertEqual(justPayloadLive, live0)
    }
}
