// AppendValueTests — PERF-APPEND-VALUE.
// `L += <value>` / `L = L + <value>` whose `add` is followed by the store into L (`justAddIntoLocal`), and the fused
// `L += <local>` (`justFusedAppendLocal`): when L's string is held by nothing else the append goes into it (in place
// when it has room). The decision is made at run time, so every test is about results: the fast path, and each
// guard that sends the append back to the ordinary concat (another holder of the string, a right side that writes
// L, the same string on both sides, an interned / rope / UTF-16 / empty operand, a non-string, a memory limit).
// Expected values are JavaScriptCore's.

import XCTest
@testable import Just

final class JustAppendValueTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    /// The shapes this is for compile to `add` + `putLoc` / `setLoc` (or the fused local form), not a chain op.
    func testShapesReachTheAddArm() {
        let d = JustEngine.dump(source: "function f(s){ var o = ''; for (var i = 0; i < 3; i++) { o += String.fromCharCode(i); o += s[i]; } return o; }")
        XCTAssertTrue(d.contains("add"))
        XCTAssertFalse(d.contains("binSlow"))
    }

    func testAppendOfACallResult() {
        // crosses every growth step: 8, 24, 40 and the 1.5x steps after it
        eval("function f(n){ var o = ''; for (var i = 0; i < n; i++) { o += String.fromCharCode(97 + i % 26); } return o; } " +
             "[f(0), f(1), f(8), f(9), f(24), f(25), f(40), f(41)].join('|') + '|' + f(300).length + f(300).slice(-5)",
             "|a|abcdefgh|abcdefghi|abcdefghijklmnopqrstuvwx|abcdefghijklmnopqrstuvwxy|abcdefghijklmnopqrstuvwxyzabcdefghijklmn|abcdefghijklmnopqrstuvwxyzabcdefghijklmno|300jklmn")
        eval("function g(i){ return 'p' + i + ','; } function f(){ var o = ''; for (var i = 0; i < 12; i++) { o += g(i); } return o; } f()",
             "p0,p1,p2,p3,p4,p5,p6,p7,p8,p9,p10,p11,")
        // the charcode-encode loop itself
        eval("function f(){ var str = 'Hello, World! Unicode '; for (var i = 0; i < 20; i++) str += 'x'; var o = ''; " +
             "for (var i = 0; i < str.length; i++) { var c = str.charCodeAt(i); o += String.fromCharCode(c < 128 ? c ^ 1 : c); } return o; } f()",
             "Idmmn-!Vnsme !Tohbned!yyyyyyyyyyyyyyyyyyyy")
    }

    func testOtherSingleValueShapes() {
        eval("function f(s){ var o = ''; for (var i = 0; i < s.length; i++) { o += s[i]; } return o; } f('the quick brown fox jumps over the lazy dog, twice over')",
             "the quick brown fox jumps over the lazy dog, twice over")
        eval("function f(b){ var o = ''; for (var i = 0; i < 30; i++) { o = o + b.p; } return o; } f({ p: 'ab' })",
             "abababababababababababababababababababababababababababababab")
        eval("function f(s){ var o = ''; for (var i = 0; i < s.length; i++) { var ch = s[i]; o += ch; } return o; } f('0123456789012345678901234567890123456789012345')",
             "0123456789012345678901234567890123456789012345")
        // the value of the assignment is used (setLoc keeps it on the stack)
        eval("function f(s){ var o = '', n = 0; for (var i = 0; i < s.length; i++) { n += (o += s[i]).length; } return o + n; } f('abcdefghijklmnop')",
             "abcdefghijklmnop136")
        eval("function f(s){ var o = '', last; for (var i = 0; i < s.length; i++) { last = o += s[i]; } return last === o && last; } f('abcdefghijklmnopqrstuvwxyz0123')",
             "abcdefghijklmnopqrstuvwxyz0123")
        // two appends in one statement list, a `let` in a block, a top-level script local
        eval("function f(s){ var o = 'start: '; for (var i = 0; i < 5; i++) { o += s[i]; o += s[i].toUpperCase(); } return o; } f('abcde')", "start: aAbBcCdDeE")
        eval("{ let o = ''; for (let i = 0; i < 12; i++) { o += String(i); } o }", "01234567891011")
    }

    func testAnotherHolderKeepsItsValue() {
        eval("function g(){ return 'x'; } function f(){ var o = 'abcdefghij' + g(); var keep = o; o += g(); o += g(); return keep + '|' + o; } f()",
             "abcdefghijx|abcdefghijxxx")
        eval("function f(s){ var o = '', snaps = []; for (var i = 0; i < 6; i++) { o += s[i]; snaps.push(o); } return snaps.join(','); } f('abcdef')",
             "a,ab,abc,abcd,abcde,abcdef")
        eval("function f(s){ var o = '', box = {}; for (var i = 0; i < 4; i++) { o += s[i]; box.v = o; o += s[i]; } return box.v + '|' + o; } f('wxyz')",
             "wwxxyyz|wwxxyyzz")
        // the fused local form with another holder
        eval("function f(s){ var o = 'seed-' + s, keep = o, ch = '!'; o += ch; o += ch; return keep + '|' + o; } f('q')", "seed-q|seed-q!!")
        // a Map key and a property key made from the accumulator stay what they were
        eval("function f(s){ var o = 'k' + s, m = new Map(), ob = {}; m.set(o, 1); ob[o] = 2; o += s[0]; o += s[0]; " +
             "return [m.has('kab'), m.has(o), ob.kab, ob[o], Object.keys(ob)[0], o].join(','); } f('ab')", "true,false,2,,kab,kabaa")
        // the string is hashed, then appended to, then used as a key again
        eval("function f(s){ var o = 'k' + s, ob = { kab: 1, kaba: 2 }; var a = ob[o]; o += s[0]; return a + ',' + ob[o] + ',' + (o === 'kaba'); } f('ab')", "1,2,true")
    }

    func testTheCalleeCanReachTheAccumulator() {
        // a closure reads (and keeps) L while the right side runs
        eval("function f(){ var o = 'abcdefghi' + String(1), seen = []; function g(){ seen.push(o); return '+'; } " +
             "o += g(); o += g(); o += g(); return seen.join(',') + '|' + o; } f()",
             "abcdefghi1,abcdefghi1+,abcdefghi1++|abcdefghi1+++")
        // the callee writes L: the left operand was read first
        eval("function f(){ var o = 'abc' + String(1); function g(){ o = 'ZZ'; return '+'; } o += g(); return o; } f()", "abc1+")
        eval("function f(){ var o = 'abc' + String(1); function g(){ o += '?'; return '+'; } o += g(); return o; } f()", "abc1+")
        // the right side assigns L itself
        eval("function f(x){ var o = 'abc' + x; o += (o = 'zz' + x, 'y'); return o; } f(1)", "abc1y")
        eval("function f(x){ var o = 'abc' + x; o = o + (o += '!', o); return o; } f(1)", "abc1abc1!")
        // L is passed to the callee, which keeps it
        eval("var kept = []; function g(v){ kept.push(v); return '.'; } function f(x){ var o = 'abc' + x; o += g(o); o += g(o); return kept.join(',') + '|' + o; } f(1)",
             "abc1,abc1.|abc1..")
        // L goes to the callee, which does not keep it: the append may be in place, the value is the same
        eval("function g(v){ return String(v.length); } function f(x){ var o = 'abc' + x; for (var i = 0; i < 5; i++) { o += g(o); } return o; } f(1)", "abc145678")
    }

    func testSameStringOnBothSides() {
        eval("function f(x){ var o = 'ab' + x; o += o; o += o; return o; } f(1)", "ab1ab1ab1ab1")
        eval("function f(x){ var o = 'ab' + x; o = o + o; return o; } f(1)", "ab1ab1")
        eval("function f(x){ var o = 'ab' + x, p = o; o += p; return o + '|' + p; } f(1)", "ab1ab1|ab1")
        eval("function id(v){ return v; } function f(x){ var o = 'ab' + x; for (var i = 0; i < 3; i++) { o += id(o); } return o.length + o.slice(0, 6); } f(1)", "24ab1ab1")
    }

    func testInternedRopeWideAndEmptyOperands() {
        // a literal (interned) accumulator is never written to
        eval("function lit(){ return 'literal'; } function g(){ return '+'; } function f(){ var o = lit(); o += g(); o += g(); return o + '|' + lit(); } f() + f()",
             "literal++|literalliteral++|literal")
        eval("function g(){ return 'x'; } function f(){ var o = ''; o += g(); var a = o; o = ''; o += g(); o += g(); return a + '|' + o + '|' + ''.length; } f()", "x|xx|0")
        // single-character strings come from a table
        eval("function f(s){ var o = s[0]; o += s[1]; o += s[2]; return o + '|' + s[0] + 'a'[0]; } f('abc')", "abc|aa")
        // a rope on either side
        eval("function r(n){ var a = 'abcdefghijklmnopqrstuvwxyz0123456789'; var s = a; for (var i = 0; i < n; i++) s = s + a; return s; } " +
             "function f(){ var o = r(2); o += r(1); var k = o; o += 'q'[0]; o += r(0); return o.length + ',' + k.length + ',' + o.slice(100, 112) + o.slice(-3); } f()",
             "217,180,23456789abcd789")
        // UTF-16 pieces: onto Latin-1, then Latin-1 onto UTF-16
        eval("function f(){ var o = ''; for (var i = 0; i < 6; i++) { o += String.fromCharCode(i % 2 ? 0x3b1 + i : 97 + i); } return o + o.length; } f()", "a\u{3b2}c\u{3b4}e\u{3b6}6")
        eval("function f(){ var o = 'abcdefghijkl' + String(1); o += String.fromCharCode(0x4e2d); o += String(2); o += String.fromCharCode(0xd83d, 0xde00); return o + o.length; } f()",
             "abcdefghijkl1\u{4e2d}2\u{1f600}17")
        // empty right and left sides
        eval("function e(){ return ''; } function g(){ return 'gg'; } function f(){ var o = 'ab' + String(1); o += e(); var k = o; o += e(); o += g(); return k + '|' + o; } f()", "ab1|ab1gg")
        eval("function e(){ return ''; } function g(){ return 'gg'; } function f(){ var o = e(); o += g(); o += g(); return o + e(); } f()", "gggg")
    }

    func testNonStringsKeepTheirConversions() {
        eval("function f(){ var o = 'n' + String(0); o += 1; o += 2.5; o += null; o += undefined; o += true; o += 10n; return o; } f()", "n012.5nullundefinedtrue10")
        eval("function f(){ var n = 1; n += 2; n += '3'; n += 4; return n + typeof n; } f()", "334string")
        eval("var log = []; var ob = { valueOf(){ log.push('v'); return 7; }, toString(){ log.push('s'); return 'S'; } }; " +
             "function f(){ var o = 'a' + String(1); o += ob; o += [1, 2]; o += {}; return o + '|' + log.join(''); } f()", "a171,2[object Object]|v")
        eval("function f(){ var o = 'a' + String(1); try { o += Symbol('q'); } catch (e) { return e.constructor.name + ':' + e.message + '|' + o; } } f()",
             "TypeError:Cannot convert a symbol to a string|a1")
        eval("var ob = { toString(){ throw new Error('boom'); } }; function f(){ var o = 'a' + String(1); try { o += ob; } catch (e) { return e.message + '|' + o; } } f()", "boom|a1")
        // a String object on the left
        eval("function f(){ var o = new String('ab'); o += String(1); o += String(2); return o + typeof o; } f()", "ab12string")
    }

    func testThrowingRightSideLeavesTheLocal() {
        eval("function g(i){ if (i == 3) throw new Error('stop'); return 'p' + i; } " +
             "function f(){ var o = ''; try { for (var i = 0; i < 9; i++) { o += g(i); } } catch (e) { return e.message + '|' + o; } } f()", "stop|p0p1p2")
        eval("function g(i){ if (i == 3) throw new Error('stop'); return 'p' + i; } " +
             "function f(){ var o = ''; for (var i = 0; i < 9; i++) { try { o += g(i); } catch (e) { o += '!'; } finally { o += ';'; } } return o; } f()",
             "p0;p1;p2;!;p4;p5;p6;p7;p8;")
    }

    func testParametersCapturedLocalsAndGlobals() {
        eval("function g(){ return '+'; } function f(p){ for (var i = 0; i < 12; i++) { p += g(); } return p; } var s = 'arg' + 1; f(s) + '|' + s", "arg1++++++++++++|arg1")
        eval("function g(){ return '+'; } function f(){ var o = 'c' + String(1); var get = function(){ return o; }; var a = get(); o += g(); o += g(); return a + '|' + get(); } f()",
             "c1|c1++")
        eval("var G = 'g' + String(1); function g(){ return '+'; } for (var i = 0; i < 12; i++) { G += g(); } var H = G; G += g(); H + '|' + G",
             "g1++++++++++++|g1+++++++++++++")
        eval("function g(){ return '+'; } function f(){ var o = 'c' + String(1); arguments[0] = o; o += g(); o += g(); return arguments[0] + '|' + o; } f(0)", "c1|c1++")
    }

    func testGeneratorsAndAsync() {
        eval("function* gen(){ var o = 'g' + String(1); for (var i = 0; i < 4; i++) { o += yield o; } return o; } " +
             "var it = gen(), out = [], r = it.next(); while (!r.done) { out.push(r.value); r = it.next('<' + out.length + '>'); } out.join(',') + '|' + r.value",
             "g1,g1<1>,g1<1><2>,g1<1><2><3>|g1<1><2><3><4>")
        let rt = JustRuntime(options: JustOptions()); defer { rt.teardown() }
        let ctx = rt.newContext()
        func run(_ src: String) -> String {
            let v = ctx.eval(source: src, filename: "t.js")
            defer { ctx.release(v) }
            return ctx.string(of: v) ?? "?"
        }
        _ = run("var res = 'pending'; async function f(){ var o = 'a' + String(1); for (var i = 0; i < 4; i++) { o += await Promise.resolve(String(i)); } res = o; } f(); res")
        ctx.drainMicrotasks()
        XCTAssertEqual(run("res"), "a10123")
    }

    func testMemoryLimitUsesTheGeneralPath() {
        var o = JustOptions(); o.memoryLimit = 64 << 20
        let rt = JustRuntime(options: o); defer { rt.teardown() }
        let ctx = rt.newContext()
        func run(_ src: String) -> String {
            let v = ctx.eval(source: src, filename: "t.js")
            defer { ctx.release(v) }
            if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
            return ctx.string(of: v) ?? "?"
        }
        XCTAssertEqual(run("(function(s){ var o = ''; for (var i = 0; i < 60; i++) { o += s[i % 5]; } var k = o; o += s[0]; var ch = '!'; o += ch; return k.length + o; })('abcde')"),
                       "60abcdeabcdeabcdeabcdeabcdeabcdeabcdeabcdeabcdeabcdeabcdeabcdea!")
        XCTAssertEqual(run("(function(){ function g(){ return 'abcdefgh'; } var s = 'x' + g(); for (;;) { s += g(); s += s; } })()"), "!RangeError: Out of memory")
    }
}
