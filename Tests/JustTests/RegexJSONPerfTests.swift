// RegexJSONPerfTests.swift — PERF-REGEX: the one-matcher global loops of @@match / @@replace (RegExpGlobal.swift), the
// prefilter (memchr, 256-bit class map, pure-literal scan) and JSON.parse's edge-predicted keys / cached root shape.
// `Golden/regexjsonperf.jsc.txt` = JSON-encoded source <TAB> JSON-encoded String(result) from the system jsc (each
// case evaluated with an indirect eval after the J() helper; a throw prints "THROW Name: message").

import Foundation
import XCTest
@testable import Just

final class RegexJSONPerfTests: XCTestCase {
    static let prelude = "function J(a) { if (a === null) return \"null\"; var r = \"\"; for (var i = 0; i < a.length; i++) r += (i ? \",\" : \"\") + a[i]; return r; }"

    func run(_ ctx: JustContext, _ src: String) -> String {
        let wrapped = "(function(){ try { return String((0, eval)(\(Self.quote(src)))); } catch (e) { return 'THROW ' + e.name + ': ' + e.message; } })()"
        let v = ctx.eval(source: wrapped, filename: "rj.js")
        if v.isException { let e = ctx.takeException(); ctx.release(e); return "<exception>" }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }

    static func quote(_ s: String) -> String {
        let d = try! JSONSerialization.data(withJSONObject: [s], options: [.fragmentsAllowed])
        let t = String(data: d, encoding: .utf8)!
        return String(t.dropFirst().dropLast())
    }

    func cases() throws -> [(String, String)] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/regexjsonperf.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text.split(separator: "\n").map { line in
            let cols = line.split(separator: "\t", maxSplits: 1).map(String.init)
            let src = try JSONSerialization.jsonObject(with: Data(cols[0].utf8), options: [.fragmentsAllowed]) as! String
            let want = try JSONSerialization.jsonObject(with: Data(cols[1].utf8), options: [.fragmentsAllowed]) as! String
            return (src, want)
        }
    }

    func testGolden() throws {
        let cs = try cases()
        var bad: [String] = []
        for (src, want) in cs {
            let rt = JustRuntime(); defer { rt.teardown() }
            let ctx = rt.newContext()
            _ = run(ctx, Self.prelude)
            let got = run(ctx, src)
            if got != want { bad.append("\(src)\n   want \(want)\n   got  \(got)") }
        }
        XCTAssertGreaterThan(cs.count, 40)
        XCTAssertEqual(bad, [])
    }

    /// The fast loops agree with the generic per-match loop (a subclass is never pristine).
    func testFastMatchesGeneric() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        _ = run(ctx, Self.prelude)
        _ = ctx.eval(source: "class R extends RegExp {}; var subj = ''; for (var i = 0; i < 300; i++) subj += 'ab' + i + ' \\u0101x\\ud83d\\ude00 ';", filename: "s.js")
        for p in ["/\\d+/g", "/[a-z]+\\d+/g", "/ab/g", "/x/gu", "/(?:)/gu", "/./gu", "/\\u0101/g", "/(a)(b)?/g", "/b*/g"] {
            for op in ["J(subj.match(RX))", "subj.replace(RX, '<$&|$1>')", "subj.replace(RX, '-')"] {
                let fast = run(ctx, op.replacingOccurrences(of: "RX", with: p))
                let slow = run(ctx, op.replacingOccurrences(of: "RX", with: "new R(\(p).source, \(p).flags)"))
                XCTAssertEqual(fast, slow, "\(op) \(p)")
            }
        }
    }

    func testGlobalResultStringsAndLegacyState() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let value = run(ctx, #"""
            const states = [];
            function record(subject, rx) {
                const result = subject.match(rx);
                states.push([result, rx.lastIndex, RegExp.input, RegExp.lastMatch,
                             RegExp.$1, RegExp.leftContext, RegExp.rightContext]);
            }
            record('a1b2a1b2!', /[a-z]\d/g);
            record('x', /[0-9]+/g);
            record('ÁzÁz★Áz', /Áz|★/g);
            record('x😀y', /(?:)/gu);
            record('x1y2z?', /([a-z])(\d)/g);
            const rx = /[a-z]/g;
            states.push(['abc!'.replace(rx, '-'), RegExp.lastMatch, RegExp.leftContext,
                         RegExp.rightContext, rx.lastIndex]);
            JSON.stringify(states)
            """#)
        XCTAssertEqual(value, #"[[["a1","b2","a1","b2"],0,"a1b2a1b2!","b2","","a1b2a1","!"],[null,0,"a1b2a1b2!","b2","","a1b2a1","!"],[["Áz","Áz","★","Áz"],0,"ÁzÁz★Áz","Áz","","ÁzÁz★",""],[["","","",""],0,"x😀y","","","x😀y",""],[["x1","y2"],0,"x1y2z?","y2","y","x1","z?"],["---!","c","ab","!",0]]"#)
    }

    func testNoLeaks() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let src = "var n = 0; for (var i = 0; i < 20; i++) { n += 'a1b22'.match(/\\d+/g).length + 'foo foo'.match(/foo/g).length + " +
                  "'xyz'.replace(/(y)/g, '[$1]').length + JSON.parse('[{\"a\":1,\"b\":\"s\"},{\"a\":2,\"b\":\"t\"},{\"a\":3,\"a\":4}]').length; } n"
        _ = run(ctx, src)
        let live = rt.stats.liveObjects, pay = justPayloadLive
        XCTAssertEqual(run(ctx, src), run(ctx, src))
        XCTAssertEqual(rt.stats.liveObjects, live)
        XCTAssertEqual(justPayloadLive, pay)
    }
}
