// StringRegexTests.swift — BLT-20 / BLT-31: String.prototype regex methods, String iterator, RegExp Symbol methods.
// `Golden/stringregex.jsc.txt` = "src<TAB>result" captured from the system jsc (the J() helper below is defined the
// same way in the capture script); error texts are checked through JustMsg rows (ErrorTextTests vs the capture).
// `Golden/stringregex.corpus.jsc.txt` (BLT-20b) = the generated corpus (Tools/blt20/corpus.js, one seed): patterns x
// flags x subjects x methods x receiver variants (subclass, own / prototype exec, flags getters, proxies, species, odd
// exec results, lastIndex edge values) with the observable call log; one fresh realm per case after
// `Golden/stringregex.corpus.prelude.js`. Deliberate differences: `Golden/stringregex.corpus.known.txt` (reason per line).

import Foundation

import XCTest
@testable import Just

final class StringRegexTests: XCTestCase {
    static let prelude = "function J(a) { if (a === null) return \"null\"; var r = \"\"; for (var i = 0; i < a.length; i++) r += (i ? \",\" : \"\") + a[i]; return r; }"

    func run(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "sr.js")
        if v.isException {
            let e = ctx.takeException()
            defer { ctx.release(e) }
            if e.isObj {
                let n = justGet(ctx.h, e.objPtr, JA.name), m = justGet(ctx.h, e.objPtr, JA.message)
                defer { ctx.release(n); ctx.release(m) }
                return "THROW " + (ctx.string(of: n) ?? "?") + ": " + (ctx.string(of: m) ?? "?")
            }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }

    func testGoldenReplay() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/stringregex.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        _ = run(ctx, Self.prelude)
        var bad: [String] = [], ran = 0
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 2, !cols[0].hasPrefix("function J") else { continue }
            let got = run(ctx, cols[0])
            ran += 1
            if got != cols[1] { bad.append("\(cols[0])\n   want \(cols[1])\n   got  \(got)") }
        }
        print("StringRegexTests golden: \(ran) ran, \(bad.count) mismatches")
        XCTAssertGreaterThan(ran, 15)
        XCTAssertEqual(bad, [])
    }

    func testDynamicallyCompiledRegExpPreservesSurrogateCodeUnits() {
        let options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        let rt = JustRuntime(options: options); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(run(ctx, #"""
            const replacement = String.fromCharCode(0xfffd);
            const inputs = [String.fromCharCode(0xd800), String.fromCharCode(0xdfff),
                            String.fromCharCode(0xd83d, 0xde00)];
            let ok = true;
            for (const input of inputs) {
                const literal = '/' + input + '/';
                for (const regex of [new RegExp(input), eval(literal), (0, eval)(literal),
                                     Function('return ' + literal)()]) {
                    ok = ok && regex.source === input && regex.test(input) && !regex.test(replacement);
                }
                const escaped = 'a\\' + input;
                ok = ok && eval('/' + escaped + '/').source === escaped;
            }
            ok;
            """#), "true")
    }

    func testDynamicStringsAndFunctionSourcePreserveSurrogateCodeUnits() {
        let options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        let rt = JustRuntime(options: options); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(run(ctx, #"""
            const inputs = [String.fromCharCode(0xd800), String.fromCharCode(0xdfff),
                            String.fromCharCode(0xd83d, 0xde00)];
            let ok = true;
            for (const input of inputs) {
                const literal = "'" + input + "'";
                const template = "`" + input + "`";
                const comment = "/*" + input + "*/";
                const parameter = "arg = " + literal;
                const func = Function(parameter, "return arg");
                const withCR = "String.raw`" + input + "\r\n" + input + "`";
                const keyed = eval("({" + literal + ": 7})");
                ok = ok && eval(literal) === input && eval(template) === input &&
                    eval("String.raw" + template) === input && eval(withCR) === input + "\n" + input &&
                    keyed[input] === 7 && func() === input && func.toString().includes(parameter) &&
                    eval("(function () {" + comment + "})").toString().includes(comment);
            }
            ok;
            """#), "true")
    }

    func testNoLeaks() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        _ = run(ctx, Self.prelude)
        let src = "var n = 0; for (var i = 0; i < 50; i++) { n += 'a-b-c'.split(/-/).length + 'xyz'.replace(/(y)/g, '[$1]').length; " +
                  "for (var m of 'aXa'.matchAll(/a/g)) n += m.index; for (var ch of 'h\\ud83d\\ude00') n++; } n"
        _ = run(ctx, src)
        let live = rt.stats.liveObjects, pay = justPayloadLive
        XCTAssertEqual(run(ctx, src), run(ctx, src))
        XCTAssertEqual(rt.stats.liveObjects, live)
        XCTAssertEqual(justPayloadLive, pay)
    }

    /// jsc's String.prototype.replace ignores a sticky non-global regexp's lastIndex; the spec (and Just) do not.
    func testStickyReplaceFollowsSpec() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(run(ctx, "var r=/a/y; r.lastIndex=1; 'aaaa'.replace(r,'X')+'|'+r.lastIndex"), "aXaa|2")
    }

    // MARK: BLT-20b generated corpus

    static let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
    static func goldenLines(_ name: String) -> [String] {
        let t = try! String(contentsOf: golden.appendingPathComponent(name), encoding: .utf8)
        return t.split(separator: "\n").map(String.init)
    }

    /// The cases that patch RegExp.prototype (kinds protox / protoflags / protosym) run in a fresh realm each, the others
    /// share one realm per runtime (`log` reset per case; nothing else they touch outlives the case), a fresh runtime per
    /// 200 cases. The fast gate runs every fourth case plus every known difference, JUST_SLOW=1 all of them. A known difference must still differ from jsc AND give its listed
    /// (spec) result.
    func testGeneratedCorpus() throws {
        let prelude = try String(contentsOf: Self.golden.appendingPathComponent("stringregex.corpus.prelude.js"), encoding: .utf8)
        var known: [String: (reason: String, just: String)] = [:]
        for l in Self.goldenLines("stringregex.corpus.known.txt") where !l.hasPrefix("#") {
            let c = l.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            XCTAssertEqual(c.count, 3, l)
            if c.count == 3 { known[c[0]] = (c[1], c[2]) }
        }
        let cases = Self.goldenLines("stringregex.corpus.jsc.txt")
        XCTAssertGreaterThan(cases.count, 4000)
        let options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        var rt: JustRuntime? = nil, base: JustContext? = nil, shared: JustContext? = nil
        var bad: [String] = [], ran = 0, same = 0, diff = 0, used = 0
        for (i, line) in cases.enumerated() {
            let cols = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard cols.count == 2 else { XCTFail("bad golden line \(i + 1)"); continue }
            let k = known[cols[0]]
            if !JustTestEnv.slow && i % 4 != 0 && k == nil { continue }
            if used % 200 == 0 {
                shared = nil; base = nil; rt?.teardown()
                rt = JustRuntime(options: options); base = rt!.newContext()
            }
            used += 1
            var got: String
            if cols[0].hasPrefix("C(\"proto") {
                let ctx = base!.newRealm()
                let pre = run(ctx, prelude)
                got = pre.hasPrefix("THROW") ? "prelude " + pre : run(ctx, cols[0])
            } else {
                if shared == nil {
                    shared = base!.newRealm()
                    let pre = run(shared!, prelude)
                    if pre.hasPrefix("THROW") { XCTFail("prelude " + pre); return }
                }
                _ = run(shared!, "log = [];")
                got = run(shared!, cols[0])
            }
            ran += 1
            if let k {
                if got == cols[1] { bad.append("[\(i + 1)] STALE known diff (\(k.reason)): now matches jsc\n   \(cols[0])") }
                else if got != k.just { bad.append("[\(i + 1)] \(cols[0]) (\(k.reason))\n   want \(k.just)\n   got  \(got)") }
                else { diff += 1 }
            } else if got != cols[1] {
                bad.append("[\(i + 1)] \(cols[0])\n   jsc  \(cols[1])\n   just \(got)")
            } else { same += 1 }
        }
        shared = nil; base = nil; rt?.teardown()
        print("StringRegexTests corpus: \(ran) of \(cases.count) cases ran, \(same) match jsc, \(diff) known diffs, \(bad.count) failures")
        XCTAssertEqual(diff, known.count, "every known diff ran")
        XCTAssertTrue(bad.isEmpty, "\(bad.count) failures:\n" + bad.prefix(40).joined(separator: "\n"))
    }
}
