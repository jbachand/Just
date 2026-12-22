// StrAppendTests — PERF-STRCAT: `L = L + "lit"` / `L += "lit"` (classOp strAppend) and the fused `L = L + b`
// (arithLL2L / rbin / rbinLL through justFusedSlow) move the local's string into justConcat so a uniquely held
// accumulator is appended in place. These check that sharing, widening, non-string operands, a throwing
// ToPrimitive and the `| 0` forms still compute what the unfused `+` does. Expected values are JavaScriptCore's.

import XCTest
@testable import Just

final class JustStrAppendTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    func testFusesToStrAppend() {
        let dump = JustEngine.dump(source: "function f(){ let s=''; for(let i=0;i<9;i++){ s = s + 'x'; s += 'yz'; } return s; }")
        XCTAssertEqual(dump.components(separatedBy: "classOp \(JustClassSub.strAppend) ").count - 1, 2, dump)
    }

    func testLiteralAppend() {
        eval("function f(){ let s=''; for(let i=0;i<2000;i++){ s = s + 'x'; } return s.length; } f()+f()", "4000")
        eval("function f(){ let s='a'; for(let i=0;i<40;i++){ s += 'bc'; } return s.length + s.slice(0,5) + s.slice(-3); } f()", "81abcbccbc")
        // consecutive appends (the first store is a value-keeping setLoc) and an append used as a value
        eval("function f(){ let s='', t; for(let i=0;i<3;i++){ s += 'a'; s = s + 'b'; t = (s += 'c'); } return s + '|' + t; } f()", "abcabcabc|abcabcabc")
        // a shared accumulator is not mutated: the aliases keep their values
        eval("function f(){ let s='ab', t=s, a=[]; for(let i=0;i<40;i++){ s = s + 'c'; if (i%10==0) a.push(s); } return t + ',' + a.map(x=>x.length).join(',') + ',' + s.length; } f()",
             "ab,3,13,23,33,42")
        // widening: Latin-1 accumulator, UTF-16 literal, and the reverse
        eval("function f(){ let s='\\u00e9'; for(let i=0;i<40;i++){ s += '\\u4e00'; } let w='\\u4e00'; for(let i=0;i<40;i++){ w += 'q'; } return s.length + ',' + s.charCodeAt(0) + ',' + s.charCodeAt(40) + ',' + w.length + w.slice(-2); } f()",
             "41,233,19968,41qq")
        // the appended string is a fresh value each time it is observed (keys, equality, hashing)
        eval("function f(){ let s='k', o={}; for(let i=0;i<5;i++){ s += 'k'; o[s]=i; } return Object.keys(o).join(',') + (s === 'kkkkkk'); } f()",
             "kk,kkk,kkkk,kkkkk,kkkkkktrue")
    }

    func testLiteralAppendNonString() {
        eval("function f(){ let n=1; n = n + '2'; let u; u += 'x'; let b=true; b = b + 'y'; let o={toString(){return 'o'}, valueOf(){return 7}}; let p=o; p = p + 'z'; return n + ',' + u + ',' + b + ',' + p; } f()",
             "12,undefinedx,truey,7z")
        eval("function f(){ let e; let z={ [Symbol.toPrimitive](){ throw 7 } }; e=z; try { e = e + 'k'; } catch(x) { return x + typeof e + (e === z); } } f()",
             "7objecttrue")
        eval("function f(){ let s=Symbol('q'); try { s = s + 'k'; } catch(x) { return (x instanceof TypeError) + typeof s; } } f()", "truesymbol")
    }

    func testSharedFlatPrefixWhenAnAppendWidens() {
        eval("""
            function append(prefix) {
                let current = prefix, alias = current;
                for (let i = 0; i < 4; ++i) current += '漢字0123456789abcdef';
                return [alias, current.length, current.slice(-18)].join('|');
            }
            append('0123456789abcdef')
            """, "0123456789abcdef|88|漢字0123456789abcdef")
    }

    func testFusedLocalAppend() {
        eval("function g(){ let s='', t='ab'; for(let i=0;i<3000;i++){ s = s + t; } let u='q', v=u; u = u + t; let w=5; w = w + t; let q='a'; q = q + q; return s.length + ',' + u + v + w + q; } g()",
             "6000,qabq5abaa")
        eval("function h(x){ let s=''; for(let i=0;i<100;i++){ s = s + x; } return s.length + s.slice(0,3); } h('\\u00e9') + '|' + h(1) + '|' + h(null).length",
             "100\u{e9}\u{e9}\u{e9}|100111|6")
        eval("function k(){ let z=''; for (let i=0;i<5;i++) z = z + z + 'y'; let a='3', b=4; a = (a + b) | 0; return z.length + ',' + a; } k()", "31,34")
    }

    func testPassesOff() {
        for (name, passes) in JustPassesOff.configs {
            let rt = JustRuntime(options: JustPassesOff.options(passes))
            JustPassesOff.assertTookEffect(rt.heap, passes, name)
            let ctx = rt.newContext()
            let v = ctx.eval(source: "function f(){ let s=''; for(let i=0;i<50;i++){ s += 'ab'; s = s + 'c'; } let t='x'; for(let i=0;i<9;i++) t = t + t; return s.length + ',' + t.length; } f()",
                             filename: "t.js")
            XCTAssertFalse(v.isException, name)
            XCTAssertEqual(ctx.string(of: v), "150,512", name)
            ctx.release(v)
            rt.teardown()
        }
    }
}
