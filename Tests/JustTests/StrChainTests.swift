// StrChainTests — PERF-STRINGS: a `+` chain whose leftmost operand is a string / template literal, and every
// untagged template literal, keep one string accumulator through `binSlow strChain` steps (appended in place, ints
// written directly, literals appended from the atom table). These check evaluation order, ToPrimitive hints, the
// throw paths, sharing, widening and the rope fallback. Expected values are JavaScriptCore's.

import XCTest
@testable import Just

final class JustStrChainTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    func testEmitsChainSteps() {
        let dump = JustEngine.dump(source: "function f(p){ return 'a' + p.x + 'b' + p.y + p.z + `c${p}d${p}${p}`; }")
        XCTAssertFalse(dump.contains("concatStr"), dump)
        XCTAssertFalse(dump.contains("toStr"), dump)
        XCTAssertTrue(dump.contains("binSlow 64"), dump)
        XCTAssertTrue(dump.contains("binSlow 66"), dump)
        let suffixes = dump.components(separatedBy: "binSlow ").dropFirst().compactMap { Int32($0.prefix(while: \.isNumber)) }
            .filter { $0 & 0x7000_0000 == JustStrChainSub.withSuffix }
        XCTAssertEqual(suffixes.map { $0 & 2 }, [0, 2], dump) // default-hint addition and string-hint substitution
    }

    func testOrderAndHints() {
        let pre = "var log=[]; var o={valueOf(){log.push('v');return 7}, toString(){log.push('s');return 'S'}}; function f(){log.push('f');return 'F'}"
        eval(pre + "; ('a'+o+f()) + '|' + log.join(',')", "a7F|v,f")
        eval(pre + "; `a${o}b${f()}` + '|' + log.join(',')", "aSbF|s,f")
        eval(pre + "; 'a'+o; `x${o}`; log.join(',')", "v,s")
        eval("var p={[Symbol.toPrimitive](h){return 'hint:'+h}}; ('a'+p) + `|a${p}`", "ahint:default|ahint:string")
    }

    func testValues() {
        eval("'x' + 1 + 2", "x12")
        eval("'x' + -5 + 2147483647 + (-2147483648)", "x-52147483647-2147483648")
        eval("'x' + 1.5 + NaN + null + undefined + true + -0", "x1.5NaNnullundefinedtrue0")
        eval("('x' + 1 - 1) + ',' + ('x' + 1 * 2) + ',' + ('s' + [1,2] + {})", "NaN,x2,s1,2[object Object]")
        eval("`${1}${2}` + `${''}` + '|' + `a${'\\u4e2d'}b` + ('\\u00e9' + '\\u4e2d' + 3) + `\\u00e9${'x'}\\u4e2d${1}`", "12|a中bé中3éx中1")
        eval("10n + 'x' + 2n + `${3n}`", "10x23")
        eval("var w = `w${'\\u{1F600}'}${42}`; w.length + ',' + w.charCodeAt(1)", "5,55357")
        eval("'a' + '0' + `${1}0` + '12' + `${''}7`", "a010127")   // index-atom literals and quasis
    }

    func testThrows() {
        eval("try { 'a' + Symbol('q') } catch (e) { e.constructor.name + ': ' + e.message }", "TypeError: Cannot convert a symbol to a string")
        eval("try { `a${Symbol('q')}` } catch (e) { e.constructor.name + ': ' + e.message }", "TypeError: Cannot convert a symbol to a string")
        eval("var n=0; function f(){n++;return 'F'} try { 'a' + {valueOf(){throw new Error('boom')}} + f() } catch (e) { e.message + n }", "boom0")
        eval("var n=0; function g(){ try { return `a${n}${{toString(){throw 3}}}b` } catch (e) { return 'c' + e } } var r=''; for (var i=0;i<50;i++) r = g(); r", "c3")
    }

    func testSharingAndGrowth() {
        eval("var t='ab'; var u = t + 'c' + 'd'; t + ',' + u", "ab,abcd")
        eval("var acc=''; for (var i=0;i<2000;i++) acc = acc + ('<' + i + '>'); acc.length + acc.slice(0,9) + acc.slice(-12)", "10890<0><1><2><1998><1999>")
        eval("var big='z'.repeat(3000); var s2 = big + 'q' + 7 + `${big}`; s2.length + ',' + big.length + s2.slice(2999, 3003)", "6002,3000zq7z")
        eval("var k = 'k' + 1; var m = {[k]: 1}; Object.keys(m).join('|') + (k === 'k1') + (('k' + 1) in m)", "k1truetrue")
        eval("var a=[]; for (var j=0;j<3;j++) a.push(`<tr id=\"${j}\" class=\"${j%2?'odd':'even'}\">${'c'+j}</tr>`); a.join('')",
             "<tr id=\"0\" class=\"even\">c0</tr><tr id=\"1\" class=\"odd\">c1</tr><tr id=\"2\" class=\"even\">c2</tr>")
        eval("var s = 'x'; var parts = []; for (var i=0;i<40;i++) { var v = s + i + 'y'; parts.push(v); } parts[0] + parts[39] + s", "x0yx39yx")
    }

    func testLocalAppend() {
        let dump = JustEngine.dump(source: "function f(a){ let h=''; for (const x of a) { h += `<i>${x}</i>`; h += '<' + x; } return h; }")
        XCTAssertEqual(dump.components(separatedBy: "binSlow 53687091").count - 1, 2, dump)   // appendLoc | slot
        eval("function f(){ let h=''; for (let i=0;i<3000;i++) h += `<td>${i}</td>`; return h.length + h.slice(0,12) + h.slice(-11); } f()",
             "37890<td>0</td><td>2999</td>")
        // aliases keep their values; the value of the assignment is the new string
        eval("function f(){ let h='a', t=h, v; for (let i=0;i<20;i++) { v = (h += '<' + i); if (i==5) t = h; } return t + '|' + v.length + '|' + (v === h); } f()",
             "a<0<1<2<3<4<5|51|true")
        // a non-string left side: ToPrimitive / numbers, then string concatenation
        eval("function f(){ let n=1; n += `x${2}`; let o={valueOf(){return 7}, toString(){return 'S'}}; o += 'k' + 1; let u; u += `${u}`; return n + ',' + o + ',' + u; } f()",
             "1x2,7k1,undefinedundefined")
        // the right side reassigns the local: the old value is the left operand
        eval("function f(){ let h='ab'; h += `${(h = 'zz', 'c')}`; let g='q'; g += 'r' + (g = g, 's'); return h + ',' + g; } f()", "abc,qrs")
        // a throwing right side leaves the local as it was
        eval("function f(){ let h='ab'; try { h += `${{toString(){throw 1}}}`; } catch (e) { return h + e; } } f()", "ab1")
        eval("function f(){ let h='ab'; try { h += 'x' + Symbol(); } catch (e) { return h + (e instanceof TypeError); } } f()", "abtrue")
        // captured locals and globals keep the generic path
        eval("function f(){ let h=''; const g=()=>h; for (let i=0;i<5;i++) h += `${i}`; return h + g(); } f()", "0123401234")
        eval("var gh=''; for (var i=0;i<5;i++) gh += `${i},`; gh", "0,1,2,3,4,")
    }

    func testStatementPosition() {
        eval("var log=[]; var o={toString(){log.push('s');return 'S'}, valueOf(){log.push('v');return 1}}; 'a' + o + 'b'; `${o}`; log.join(',')", "v,s")
    }
}
