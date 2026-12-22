// StrChainReentryTests — a string chain / template step whose piece runs JavaScript (a user toString / valueOf /
// Symbol.toPrimitive, a getter-backed toString) must publish the VM stack top first, so the re-entrant call nests
// above the chain's operands instead of writing over them. Before the fix the interpreter loop's direct
// `binSlow` chain arm called `justStrChainStep` with a stale `h.vmSP`: the callee's frame overwrote the caller's
// operands and locals (wrong strings, a silently ended script, or a crash). Expected values are JavaScriptCore's.

import XCTest
@testable import Just

final class JustStrChainReentryTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    func testTemplatePieceCallingToStringKeepsCallerFrame() {
        eval("""
        var o = { toString(){ return "T" } };
        function f(){ let h = "x"; let y = `<li>${o}</li>`; h += y; return h }
        f() + "|" + f() + "|" + f()
        """, "x<li>T</li>|x<li>T</li>|x<li>T</li>")
    }

    func testAppendIntoLocalWithReentrantPieceInLoop() {
        eval("""
        var o = { toString(){ let q = ""; for (let i = 0; i < 50; i++) q += `a${i}b`; return "T" } };
        function f(n){ let html = ""; for (let i = 0; i < n; i++) { html += `<li>${o}</li>`; } return html.length; }
        let t = 0; for (let k = 0; k < 30; k++) t += f(200); t
        """, "60000")
    }

    func testArrowToStringAndToPrimitive() {
        eval("""
        function f(){ let h = "x"; h += `<li>${{ toString: () => "T" }}</li>`; return h }
        var p = { [Symbol.toPrimitive](hint){ let s = ""; for (let i = 0; i < 9; i++) s += i; return hint + s.length } };
        function g(){ let a = "a", b = "b"; let r = a + p + b + `${p}`; return r + a + b }
        [f(), f(), g(), g()].join(",")
        """, "x<li>T</li>,x<li>T</li>,adefault9bstring9ab,adefault9bstring9ab")
    }

    func testNestedChainsInsideToString() {
        eval("""
        var inner = { toString(){ return `[${this.n}]` }, n: 1 };
        var outer = { toString(){ let s = ""; for (let i = 0; i < 5; i++) { inner.n = i; s += `<${inner}>`; } return s } };
        function f(){ let acc = "-"; for (let i = 0; i < 3; i++) acc += `(${outer})` + i; return acc }
        f() === f() ? f() : "mismatch"
        """, "-(<[0]><[1]><[2]><[3]><[4]>)0(<[0]><[1]><[2]><[3]><[4]>)1(<[0]><[1]><[2]><[3]><[4]>)2")
    }
}
