// StrAppendDirectTests — PERF-STRAPPEND-DIRECT and PERF-JOIN-FLAT.
// `L += <string chain / template>` on an uncaptured `var` / `let` outside every `try` appends the chain's pieces
// straight into L's string (`binSlow appendLoc | appendLocBegin | appendLocDirect`); the in-place Latin-1 chain steps;
// the two-digit integer writer; `Array.prototype.join` over present Latin-1 strings. Each fast path is checked
// together with every guard that sends it back to the general path (a non-string, shared, rope or UTF-16 value in L,
// a chain that names L, a captured L, a parameter, a `try`, a memory limit, holes / numbers / objects / getters in a
// joined array). Expected values are JavaScriptCore's.

import XCTest
@testable import Just

final class JustStrAppendDirectTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    /// The `appendLoc`-family operands (`binSlow`, not a literal step) of a dump.
    private func appendOps(_ source: String) -> [Int32] {
        let dump = JustEngine.dump(source: source)
        return dump.components(separatedBy: "binSlow ").dropFirst().compactMap { Int32($0.prefix(while: \.isNumber)) }
            .filter { $0 & JustStrChainSub.lit == 0 && $0 & JustStrChainSub.appendLoc != 0 }
    }
    private func begins(_ source: String) -> [Bool] {      // one entry per begin op: is it `appendLocDirect`?
        appendOps(source).filter { $0 & JustStrChainSub.appendLocBegin != 0 }.map { $0 & JustStrChainSub.appendLocDirect != 0 }
    }

    func testEmitsDirectBegin() {
        XCTAssertEqual(begins("function f(p){ var s = ''; for (var i = 0; i < 3; i++) { s += 'a' + p + 'b'; } return s; }"), [true])
        XCTAssertEqual(begins("function f(p){ let s = ''; s += `a${p}b`; s += `${p}`; s += 'x' + 1; return s; }"), [true, true, true])
        XCTAssertEqual(begins("function f(p){ var s = ''; for (var x of p) { s += 'a' + x; } return s; }"), [true])
        XCTAssertEqual(begins("{ let s = ''; s += 'a' + 1; s }"), [true])
        // every begin has its closing appendLoc
        XCTAssertEqual(appendOps("function f(p){ var s = ''; s += 'a' + p; return s; }").count, 2)
    }

    func testChainNamingItsTargetIsNotDirect() {
        XCTAssertEqual(begins("function f(){ var s = 'a'; s += 'x' + s; return s; }"), [false])
        XCTAssertEqual(begins("function f(){ var s = 'a'; s += `x${s.length}`; return s; }"), [false])
        XCTAssertEqual(begins("function f(){ var s = 'a'; s += 'x' + (s = 'q'); return s; }"), [false])
        // the outer chain names s (not direct, so s stays whole); the inner one appends to t and only reads s
        XCTAssertEqual(begins("function f(){ var s = 'a', t = 'b'; s += 'x' + (t += 'y' + s); return s; }"), [false, true])
        XCTAssertEqual(begins("function f(){ var s = 'a', t = 'b'; s += 'x' + (t += 'y' + t); return s; }"), [true, false])
        XCTAssertEqual(begins("function f(){ var s = 'a', t = 'b'; s += 'x' + (t += 'y' + 1); return s; }"), [true, true])
    }

    func testObservableTargetsKeepTheOldForm() {
        XCTAssertEqual(begins("function f(p){ var s = ''; try { s += 'a' + p; } catch (e) {} return s; }"), [])
        XCTAssertEqual(begins("function f(p){ var s = ''; try {} catch (e) { s += 'a' + p; } return s; }"), [])
        XCTAssertEqual(begins("function f(p){ var s = ''; try {} finally { s += 'a' + p; } return s; }"), [])
        XCTAssertEqual(begins("function f(p){ var s = ''; function g(){ return s; } s += 'a' + p; return g; }"), [])
        XCTAssertEqual(begins("function f(p){ var s = ''; s += 'a' + eval(p); return s; }"), [])
        XCTAssertEqual(begins("function f(s, p){ s += 'a' + p; return s; }"), [])
        XCTAssertEqual(begins("var s = ''; s += 'a' + 1; s"), [])
        // … and the try does not leak past its statement or into a nested function
        XCTAssertEqual(begins("function f(p){ var s = ''; try { p(); } catch (e) {} s += 'a' + p; return s; }"), [true])
        XCTAssertEqual(begins("function f(p){ try { return function(){ var s = ''; s += 'a' + p; return s; }; } catch (e) {} }"), [true])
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
        XCTAssertEqual(run("(function(){ var s = ''; for (var i = 0; i < 500; i++) { s += '<' + i + '>' + `${i % 2 ? 'o' : 'e'}|`; } return s.length + s.slice(-9); })()"),
                       "3390e|<499>o|")
        XCTAssertEqual(run("(function(){ var a = []; for (var i = 0; i < 50; i++) a.push('<li>' + i + '</li>'); return a.join('').length + a.join('-').slice(0, 21); })()"),
                       "540<li>0</li>-<li>1</li>")
        XCTAssertEqual(run("(function(){ var s = 'x'; for (;;) { s += 'a' + s + 'b'; } })()"), "!RangeError: Out of memory")
    }

    func testAppendFastBasicLoops() {
        eval(##"(function(){ var s = ""; for (var i = 0; i < 300; i++) { s += "<" + i + ">" + (i % 2 ? "o" : "e"); } return s.length + s.slice(0, 12) + s.slice(-8); })()"##, "1690<0>e<1>o<2>e>e<299>o")
        eval(##"(function(){ var s = ""; for (var i = 0; i < 300; i++) { s += `<${i}>${i % 2 ? "o" : "e"}`; } return s.length + s.slice(0, 12) + s.slice(-8); })()"##, "1690<0>e<1>o<2>e>e<299>o")
        eval(##"(function(){ let s = "start:"; for (let i = 0; i < 50; i++) { s += `${i},`; } return s; })()"##, "start:0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,")
        eval(##"(function(){ var s = "p"; s += "a"; s += "b" + 1; s += `c${2}` + "d"; s += `` + "e"; s += `x`; return s; })()"##, "pab1c2dex")
    }

    func testAppendInitialValuesNonString() {
        eval(##"(function(){ var s; s += "a" + 1; return s; })()"##, "undefineda1")
        eval(##"(function(){ var s = 5; s += "a" + 1; return s; })()"##, "5a1")
        eval(##"(function(){ var s = null; s += `a${1}`; return s; })()"##, "nulla1")
        eval(##"(function(){ var log = []; var s = { valueOf(){ log.push("v"); return "V"; }, toString(){ log.push("t"); return "T"; } }; function g(){ log.push("g"); return "G"; } s += "a" + g(); return s + "|" + log.join(","); })()"##, "VaG|g,v")
        eval(##"(function(){ var log = []; var s = { [Symbol.toPrimitive](h){ log.push(h); return "P"; } }; s += `a${(log.push("x"), 1)}`; return s + "|" + log.join(","); })()"##, "Pa1|x,default")
        eval(##"(function(){ var s = Symbol("q"); try { s += "a" + 1; } catch (e) { return e.constructor.name + ": " + e.message; } return "no"; })()"##, "TypeError: Cannot convert a symbol to a string")
        eval(##"(function(){ var s = 10n; s += "a" + 1; return s; })()"##, "10a1")
    }

    func testAppendSelfReferenceInChain() {
        eval(##"(function(){ var s = "ab"; s += "x" + s + s.length; return s; })()"##, "abxab2")
        eval(##"(function(){ var s = "ab"; s += `x${s}${s.length}`; return s; })()"##, "abxab2")
        eval(##"(function(){ var s = "ab"; s += "x" + (s = "Q") + s; return s; })()"##, "abxQQ")
        eval(##"(function(){ var s = "ab"; s += "x" + (s += "y" + 1) + s; return s; })()"##, "abxaby1aby1")
        eval(##"(function(){ var s = "ab", t = "cd"; s += "x" + (t += "y" + s + 1) + t; return s + "|" + t; })()"##, "abxcdyab1cdyab1|cdyab1")
        eval(##"(function(){ var s = "ab"; s += "1" + typeof s + (s++ , s); return s; })()"##, "ab1stringNaN")
    }

    func testAppendCaptured() {
        eval(##"(function(){ var s = "ab"; function r(){ return s; } s += "x" + r() + 1; return s; })()"##, "abxab1")
        eval(##"(function(){ var s = "ab"; function w(){ s = "W"; return "w"; } s += "x" + w() + 1; return s + r2(); function r2(){ return s.length; } })()"##, "abxw15")
        eval(##"(function(){ var s = "ab"; s += "x" + eval("s") + 1; return s; })()"##, "abxab1")
        eval(##"(function(){ var s = "ab"; s += "x" + eval("s = 'E'") + 1; return s; })()"##, "abxE1")
    }

    func testAppendThrowsOutsideTryInCalleeInsideTryInCaller() {
        eval(##"(function(){ function g(){ var s = "keep"; s += "a" + bad(); return s; } function bad(){ throw new Error("boom"); } try { g(); } catch (e) { return e.message; } })()"##, "boom")
        eval(##"(function(){ var s = "keep"; try { s += "a" + 1 + (function(){ throw 7; })(); } catch (e) { return s + e; } })()"##, "keep7")
        eval(##"(function(){ var s = "keep"; try { s += `a${1}${Symbol()}`; } catch (e) { return s + "|" + e.constructor.name; } })()"##, "keep|TypeError")
        eval(##"(function(){ var s = "keep"; try { try { s += "a" + ({ toString(){ throw 3; } }); } finally { s += "f" + 1; } } catch (e) { return s + e; } })()"##, "keepf13")
        eval(##"(function(){ var s = "keep"; try { throw 1; } catch (e) { try { s += "a" + e + ({ valueOf(){ throw 4; } }); } catch (e2) { return s + e2; } } })()"##, "keep4")
        eval(##"(function(){ var s = "keep"; for (var i = 0; i < 3; i++) { try { s += "a" + i + (i == 1 ? null.x : ""); } catch (e) { s += "!" + i; } } return s; })()"##, "keepa0!1a2")
    }

    func testAppendGeneratorsAsync() {
        eval(##"(function(){ function* g(){ var s = "g"; s += "a" + (yield 1) + "b" + (yield 2); return s; } var it = g(); it.next(); it.next("X"); return it.next("Y").value; })()"##, "gaXbY")
        eval(##"(function(){ function* g(){ var s = "g"; try { s += "a" + (yield 1) + "b"; } catch (e) { return s + e; } } var it = g(); it.next(); return it.throw("T").value; })()"##, "gT")
        eval(##"(function(){ function* g(){ var s = "g"; s += "a" + (yield 1) + "b"; return s; } var it = g(); it.next(); try { it.throw("T"); } catch (e) { return "out" + e + it.next().done; } })()"##, "outTtrue")
    }

    func testAppendSharing() {
        eval(##"(function(){ var s = "", keep = []; for (var i = 0; i < 5; i++) { s += "a" + i; keep.push(s); } return keep.join("|") + "#" + s; })()"##, "a0|a0a1|a0a1a2|a0a1a2a3|a0a1a2a3a4#a0a1a2a3a4")
        eval(##"(function(){ var s = "x".repeat(300), t = s; s += "a" + 1; return s.length + "," + t.length + s.slice(-3) + t.slice(-2); })()"##, "302,300xa1xx")
        eval(##"(function(){ var s = "x".repeat(100), t = s; s += "a" + 1; s += "b" + 2; return s.length + "," + t.length + s.slice(-5) + t.slice(-2); })()"##, "104,100xa1b2xx")
        eval(##"(function(){ var s = "ab"; var t = (s += "c" + 1); s += "d" + 2; return s + "|" + t; })()"##, "abc1d2|abc1")
        eval(##"(function(){ var s = "ab"; var o = {}; o[s += "c" + 1] = 1; s += "d" + 2; return Object.keys(o) + "|" + s; })()"##, "abc1|abc1d2")
        eval(##"(function(){ var a = "q"; for (var i = 0; i < 40; i++) a += a.length < 2000 ? "z" + a : "" + i; return a.length; })()"##, "2107")
    }

    func testAppendWidening() {
        eval(##"(function(){ var s = ""; for (var i = 0; i < 20; i++) { s += "a" + i + (i == 10 ? "\u4e2d" : "b"); } return s.length + s.slice(28, 40); })()"##, "709ba10中a11ba1")
        eval(##"(function(){ var s = "\u4e2d"; s += "a" + 1 + `é${2}`; return s + s.length; })()"##, "中a1é25")
        eval(##"(function(){ var s = "é"; s += `\u{1F600}${1}` + "z"; return s.length + s; })()"##, "5é😀1z")
    }

    func testAppendEmpties() {
        eval(##"(function(){ var s = ""; s += "" + ""; return "[" + s + "]" + s.length + (s === ""); })()"##, "[]0true")
        eval(##"(function(){ var s = ""; s += `${""}`; var o = {}; o[s] = 1; return "[" + s + "]" + Object.keys(o).length + ("" in o); })()"##, "[]1true")
        eval(##"(function(){ var s = "k"; s += "" + 1; var o = { k1: 5 }; return o[s] + (s in o); })()"##, "6")
    }

    func testAppendValueContexts() {
        eval(##"(function(){ var s = "a"; return (s += "b" + 1) + (s += `c${2}`) + s; })()"##, "ab1ab1c2ab1c2")
        eval(##"(function(){ var s = "a"; var r = [s += "b" + 1, s += "c" + 2, s]; return r.join("|"); })()"##, "ab1|ab1c2|ab1c2")
        eval(##"(function(){ var s = "a"; function f(x, y){ return x + "/" + y; } return f(s, s += "b" + 1) + f(s += "c" + 2, s); })()"##, "a/ab1ab1c2/ab1c2")
    }

    func testAppendLetConstParamsTdz() {
        eval(##"(function(){ function f(s){ s += "a" + arguments[0] + 1; return s + arguments[0]; } return f("p"); })()"##, "pap1pap1")
        eval(##"(function(){ "use strict"; function f(s){ s += "a" + arguments[0] + 1; return s + arguments[0]; } return f("p"); })()"##, "pap1p")
        eval(##"(function(){ try { s += "a" + 1; let s = ""; } catch (e) { return e.constructor.name; } })()"##, "ReferenceError")
        eval(##"(function(){ const s = "c"; try { s += "a" + 1; } catch (e) { return e.constructor.name + s; } })()"##, "TypeErrorc")
        eval(##"(function(){ var r = ""; for (let i = 0; i < 3; i++) { let s = "L"; s += "a" + i; r += s + ";"; } return r; })()"##, "La0;La1;La2;")
        eval(##"(function(){ var fs = []; for (let i = 0; i < 3; i++) { let s = "L"; s += "a" + i; fs.push(function(){ return s; }); s += "b" + i; } return fs.map(function(f){ return f(); }).join(); })()"##, "La0b0,La1b1,La2b2")
    }

    func testAppendBigStringsRopeFormationAndGrowth() {
        eval(##"(function(){ var s = "", n = 0; for (var i = 0; i < 20000; i++) { s += "<td>" + i + "</td>"; } return s.length + s.slice(-12) + s.charCodeAt(77777); })()"##, "268890d>19999</td>62")
        eval(##"(function(){ var base = "y".repeat(5000); var s = base; var parts = [base]; for (var i = 0; i < 50; i++) { s += "a" + i; } return s.length + "," + base.length + s.slice(4998, 5006); })()"##, "5140,5000yya0a1a2")
        eval(##"(function(){ var s = "y".repeat(40) + "z".repeat(40); for (var i = 0; i < 50; i++) { s += "a" + i; } return s.length + s.slice(76, 90); })()"##, "220zzzza0a1a2a3a4")
    }

    func testAppendNestedFunctionsInsideChain() {
        eval(##"(function(){ var s = "n"; s += "a" + [1,2,3].map(function(x){ return x * 2; }).join("") + (() => "arrow")(); return s; })()"##, "na246arrow")
        eval(##"(function(){ var s = "n"; s += `a${[1,2,3].map(x => `<${x}>`).join("")}b`; return s; })()"##, "na<1><2><3>b")
    }

    func testAppendWithLabelComma() {
        eval(##"(function(){ var s = "w", o = { s: "inner" }; with (o) { s += "a" + 1; } return s + "|" + o.s; })()"##, "w|innera1")
        eval(##"(function(){ var s = "c", t = "t"; s += ("a" + 1, "b" + 2); t += ("a" + 1); return s + t; })()"##, "cb2ta1")
    }

    func testAppendAsync() {
        eval(##"(function(){ var out = "pending"; (async function(){ var s = "A"; s += "a" + (await 1) + `b${await 2}`; out = s; })(); return out; })()"##, "pending")
    }


    func testPiecesIntDigits() {
        eval(##"(function(){ var v = [0, 1, 9, 10, 11, 99, 100, 101, 999, 1000, 9999, 10000, 99999, 100000, 999999, 1000000, 9999999, 10000000, 99999999, 100000000, 999999999, 1000000000, 2147483647, -1, -9, -10, -99, -100, -12345, -2147483647, -2147483648]; var s = ""; for (var i = 0; i < v.length; i++) { s += "[" + v[i] + "]"; } return s; })()"##, "[0][1][9][10][11][99][100][101][999][1000][9999][10000][99999][100000][999999][1000000][9999999][10000000][99999999][100000000][999999999][1000000000][2147483647][-1][-9][-10][-99][-100][-12345][-2147483647][-2147483648]")
        eval(##"(function(){ var v = [0, 7, 42, 123, 4567, 89012, 345678, 9012345, 67890123, 456789012, 2147483647, -2147483648, -5]; var s = "", t = ""; for (var i = 0; i < v.length; i++) { s += `${v[i]},`; t = t + String(v[i]) + ","; } return s + (s === t); })()"##, "0,7,42,123,4567,89012,345678,9012345,67890123,456789012,2147483647,-2147483648,-5,true")
        eval(##"(function(){ var a = []; for (var i = -1100; i < 1100; i += 37) a.push(i); var s = a.join("|"); var t = ""; for (var i = 0; i < a.length; i++) { t += (i ? "|" : "") + a[i]; } return (s === t) + t.slice(0, 40) + (-2147483648).toString() + (1e9 | 0) + JSON.stringify([-10, 100, 2147483647]); })()"##, "true-1100|-1063|-1026|-989|-952|-915|-878|-8-21474836481000000000[-10,100,2147483647]")
    }

    func testPiecesCapacityEdges() {
        eval(##"(function(){ var r = []; for (var n = 0; n < 80; n++) { var s = "x".repeat(n); s += "ab" + n + "cd"; s += "ef" + "y".repeat(n % 13) + "gh"; r.push(s.length + s.slice(-6)); } return r.join(); })()"##, "9cdefgh,11defygh,13efyygh,15fyyygh,17yyyygh,19yyyygh,21yyyygh,23yyyygh,25yyyygh,27yyyygh,30yyyygh,32yyyygh,34yyyygh,23cdefgh,25defygh,27efyygh,29fyyygh,31yyyygh,33yyyygh,35yyyygh,37yyyygh,39yyyygh,41yyyygh,43yyyygh,45yyyygh,47yyyygh,36cdefgh,38defygh,40efyygh,42fyyygh,44yyyygh,46yyyygh,48yyyygh,50yyyygh,52yyyygh,54yyyygh,56yyyygh,58yyyygh,60yyyygh,49cdefgh,51defygh,53efyygh,55fyyygh,57yyyygh,59yyyygh,61yyyygh,63yyyygh,65yyyygh,67yyyygh,69yyyygh,71yyyygh,73yyyygh,62cdefgh,64defygh,66efyygh,68fyyygh,70yyyygh,72yyyygh,74yyyygh,76yyyygh,78yyyygh,80yyyygh,82yyyygh,84yyyygh,86yyyygh,75cdefgh,77defygh,79efyygh,81fyyygh,83yyyygh,85yyyygh,87yyyygh,89yyyygh,91yyyygh,93yyyygh,95yyyygh,97yyyygh,99yyyygh,88cdefgh,90defygh")
        eval(##"(function(){ var s = ""; for (var i = 0; i < 200; i++) { s += "" + i; s += "k" + "" + ""; s += `${""}${i}`; } return s.length + s.slice(-10); })()"##, "1180198199k199")
        eval(##"(function(){ var s = "", t = ""; for (var i = 0; i < 70; i++) { var w = "w".repeat(i); s += "<" + w + ">"; t = t + "<" + w + ">"; } return (s === t) + "" + s.length; })()"##, "true2555")
    }

    func testPiecesWideMix() {
        eval(##"(function(){ var s = "a"; s += "b" + 1 + "\u4e2d"; s += "c" + 2 + "d"; s += "\u00e9" + 3 + "e"; return s + s.length; })()"##, "ab1中c2dé3e10")
        eval(##"(function(){ var s = "a"; var w = "\u4e2d\u6587"; s += "b" + w + "c"; s += "d" + 5 + "e"; return s + s.length; })()"##, "ab中文cd5e8")
        eval(##"(function(){ var s = "\u4e2d"; for (var i = 0; i < 30; i++) { s += "a" + i + "b"; } return s.length + s.slice(0, 8); })()"##, "111中a0ba1ba")
        eval(##"(function(){ var s = "a"; var rope = "q".repeat(40) + "r".repeat(40); s += "b" + rope + "c"; s += "d" + rope + "e"; return s.length + s.slice(78, 90); })()"##, "165rrrrcdqqqqqq")
    }

    func testPiecesJoin() {
        eval(##"(function(){ return [["a","b","c"].join(), ["ab","cd"].join(""), ["ab"].join(), ["a"].join(), [].join(), ["", ""].join(), ["", ""].join(""), ["x", undefined, null, "y"].join("-"), [undefined].join(), [null, null].join()].join("|"); })()"##, "a,b,c|abcd|ab|a||,||x---y||,")
        eval(##"(function(){ var a = []; for (var i = 0; i < 100; i++) a.push("<li>n" + i + "</li>"); var j = a.join(""); return j.length + j.slice(0, 30) + j.slice(-14) + a.join("\n").length + a.join(", ").slice(0, 40); })()"##, "1190<li>n0</li><li>n1</li><li>n2</i><li>n99</li>1289<li>n0</li>, <li>n1</li>, <li>n2</li>, <")
        eval(##"(function(){ return [["a", 1, "b"].join(""), ["a", 1.5, "b"].join("+"), ["a", {}, "b"].join(""), ["a", , "b"].join("."), ["a", "\u4e2d", "b"].join(""), ["a", "b"].join("\u4e2d"), ["a", ["b", "c"], "d"].join(";"), ["a", true, 10n].join()].join("|"); })()"##, "a1b|a+1.5+b|a[object Object]b|a..b|a中b|a中b|a;b,c;d|a,true,10")
        eval(##"(function(){ var a = ["a", "b", "c", "d"]; var sep = { toString(){ a.length = 2; a.push("Z"); return "-"; } }; return a.join(sep); })()"##, "a-b-Z-")
        eval(##"(function(){ var a = ["a", "b", "c", "d"]; var sep = { toString(){ a[1] = { toString(){ return "OBJ"; } }; return "-"; } }; return a.join(sep); })()"##, "a-OBJ-c-d")
        eval(##"(function(){ var a = ["a", "b"]; a.length = 4; Array.prototype[2] = "P"; try { return a.join("-"); } finally { delete Array.prototype[2]; } })()"##, "a-b-P-")
        eval(##"(function(){ var a = ["a", "b", "c"]; Object.defineProperty(a, 1, { get(){ return "G"; } }); return a.join("") + a.join("-"); })()"##, "aGca-G-c")
        eval(##"(function(){ var a = new Array(5); a[0] = "s"; a[4] = "e"; return a.join("") + a.join("-") + a.length; })()"##, "ses----e5")
        eval(##"(function(){ var r = "q".repeat(40) + "r".repeat(40); var a = [r, "m", r]; var j = a.join("--"); return j.length + j.slice(76, 90); })()"##, "165rrrr--m--qqqqq")
        eval(##"(function(){ var a = ["k", "1"]; var o = { k1: "hit" }; return o[a.join("")] + (a.join("") === "k1") + a.join("").length; })()"##, "hittrue2")
        eval(##"(function(){ var a = ["aa", "bb"]; var j = a.join(""); j += "cc" + 1; return j + a.join("") + a; })()"##, "aabbcc1aabbaa,bb")
        eval(##"(function(){ class A extends Array {} var a = A.from(["x", "y", "z"]); return a.join("") + a.join() + Array.prototype.join.call({ length: 2, 0: "p", 1: "q" }, "+") + Array.prototype.join.call("str", "_"); })()"##, "xyzx,y,zp+qs_t_r")
        eval(##"(function(){ var a = Object.freeze(["f", "g", "h"]); var b = ["s"]; b[2000] = "t"; return a.join("") + b.join("").length + b.join(",").length; })()"##, "fgh22002")
        eval(##"(function(){ var a = []; for (var i = 0; i < 3000; i++) a.push(i % 7 ? "ab" : ""); return a.join("").length + "," + a.join("xyz").length; })()"##, "5142,14139")
    }

    func testPiecesNewCell() {
        eval(##"(function(){ var big = "z".repeat(1500); var u = big + 5 + "q"; var v = big + "w" + "q"; var w = `${big}${7}!`; return u.length + u.slice(-3) + v.slice(-3) + w.slice(-3) + big.length; })()"##, "1502z5qzwqz7!1500")
        eval(##"(function(){ var r = []; [1023, 1024, 1025].forEach(function(n){ var p = "p".repeat(n); var k = p + n + "e"; var m = "" + p + "m" + "e"; r.push(k.length + k.slice(-6) + m.slice(-3) + p.length); }); return r.join(); })()"##, "1028p1023epme1023,1029p1024epme1024,1030p1025epme1025")
        eval(##"(function(){ var x = "ab"; var y = "ab" + x + "c"; var z = `ab${x}ab`; var q = "" + x + ""; return y + z + x + q + (q === x); })()"##, "ababcabababababtrue")
        eval(##"(function(){ var r = []; for (var i = 0; i < 40; i++) { var p = "<li>" + i + "</li>"; var q = `<b>${"n" + i}</b>`; r.push(p + q + p.length); } return r.join("").length + r[0] + r[39]; })()"##, "900<li>0</li><b>n0</b>10<li>39</li><b>n39</b>11")
        eval(##"(function(){ var a = "s" + -2147483648 + "e"; var b = `${2147483647}!`; var c = "" + 0 + ""; var d = "k" + 12 + ""; var o = { k12: 1, "0": 2 }; return a + b + c + d + o[d] + o[c] + a.length; })()"##, "s-2147483648e2147483647!0k121213")
    }
}
