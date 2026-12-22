// Fix01Tests.swift — FIX-01 engine gaps: (1) the VM slow arith / compare / unary arms publish `h.vmSP` / `h.vmFP`
// before ToPrimitive may call JS (a stale vmSP made the nested frame overwrite the caller's frame record and live
// operands: refcounts drifted, a function record was reused while still referenced, the live list broke and the
// cycle collector then retired live root shapes); (2) the fused compare / arith ops take every value type;
// (3) `globalThis`; (4) the TDZ ReferenceError names the binding; (5) script `var` / function declarations are
// non-configurable globals. Expected values are the system jsc's. JUST_POISON=1 runs every case on a poisoning heap.

import XCTest
@testable import Just

final class Fix01Tests: XCTestCase {

    private func heap() -> JustHeapPtr {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment); o.maxCallDepth = 1 << 16
        return withUnsafePointer(to: &o) { justHeapCreate($0) }
    }

    /// Compile + run `src` on a fresh heap: the displayed result or the exception text.
    private func run(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let h = heap()
        defer { justHeapDestroy(h) }
        var dump = ""
        guard let entry = try? JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code else {
            XCTFail("compile: \(src)", file: file, line: line); return "compile"
        }
        justInstallMath(h)
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return "throws " + justExceptionText(h) }
        let t = justDisplay(v); justFree(h, v); return t
    }

    // MARK: 1 — re-entrant ToPrimitive from the slow arms

    /// The reported repro: the same entry re-run on one heap with cycle collection in between.
    func testToPrimitiveRerunAfterCollect() {
        let srcs = [
            "var o = {}; o.valueOf = function(){ return 1 }; o * 1",
            "var o = { [Symbol.toPrimitive](){ return 2 } }; o * 1",
            "var o = { valueOf(){ return 3 } }; o * 1",
            "var o = { toString(){ return 'x' } }; '' + o + o",
            "var o = { valueOf(){ return 4 } }; [o < 5, o == 4, -o, +o, ~o, o + 1, o - 1, o / 2, o % 3, o << 1].join()",
            "var o = { valueOf(){ return 5 } }; var r = 0; if (o > 1) r = 1; r",
        ]
        for src in srcs {
            let h = heap()
            defer { justHeapDestroy(h) }
            var dump = ""
            guard let entry = try? JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code else {
                XCTFail("compile: \(src)"); continue
            }
            justInstallMath(h)
            var results: [String] = [], lives: [Int] = []
            for _ in 0..<4 {
                let v = justRun(h, entry)
                if v.bits == JustValue.exception.bits { results.append("throws " + justExceptionText(h)); justFree(h, justTakeException(h)) }
                else { results.append(justDisplay(v)); justFree(h, v) }
                _ = justCollectCycles(h)
                lives.append(h.pointee.liveObjects)
            }
            XCTAssertEqual(Set(results).count, 1, "\(src): \(results)")
            XCTAssertEqual(Set(lives).count, 1, "\(src): live objects drift \(lives)")
            XCTAssertEqual(h.pointee.cycleZombies, 0, src)
            // the live list is intact: its length is the live count
            var n = 0; var o = h.pointee.gcHead
            while let p = o, n <= h.pointee.liveObjects { n += 1; o = p.pointee.gcNext }
            XCTAssertEqual(n, h.pointee.liveObjects, src)
        }
    }

    /// A valueOf called from a slow arm must not overwrite live operands below it (stale vmSP from an earlier
    /// native call in the same frame).
    func testSlowArmDoesNotClobberOperands() {
        XCTAssertEqual(run("""
            var o = { valueOf(){ var z = [1, 2, 3]; return 3 } }; Math.abs(1); [10, 20, o * 2, 30, o < 9, -o, o == 3].join()
            """), "10,20,6,30,true,-3,true")
        XCTAssertEqual(run("""
            var o = { toString(){ return 'T' }, valueOf(){ return 7 } }; var a = 'a', b = 'b'; Math.max(1, 2); a + (o + 1) + b
            """), "a8b")
    }

    // MARK: 2 — fused / quickened compare and arith ops on every value type

    func testNullAndUndefinedCompareInBranches() {
        XCTAssertEqual(run("""
            function ref(props) {
                if (null != props) return props.ref;
                return 'empty';
            }
            var a = null, b, result = [];
            if (a == b) result.push('loose');
            if (b != a) result.push('wrong');
            if (a === b) result.push('wrong');
            if (b !== a) result.push('strict');
            [ref(), ref(null), ref({ref:'actual'}), result.join('-')].join(',')
            """), "empty,empty,actual,loose-strict")
    }

    /// (source, jsc result): each case reaches a fused op (cmpLocLoc / cmpLocImm, arithLocLoc / LocImm / ArgImm,
    /// arithConst, rbin*, rcmpBr, incLoc / decLoc, incCmpBr, cmpLocImmBr / cmpArgImmBr, arithLL2L, arithLC2L,
    /// arithFF / arithLF2L, thisFieldArith, the call accumulator's `| 0`) with operands its number path does not take.
    static let fusedCases: [(String, String)] = [
        ("function f(o,q){ return o === q } [f({}, {}), (function(){ var a = {}; return f(a, a) })()].join()", "false,true"),
        ("var a = {}, b = a; a === b", "true"),
        ("function g(){ var a = {}, b = {}, c = a; return [a === b, a == b, a !== b, a != b, a === c, a == c].join() }; g()", "false,false,true,true,true,true"),
        ("function g(){ var a = 'b', b = 'a'; return [a < b, a > b, a <= b, a >= b, a == b, a === 'b'].join() }; g()", "false,true,false,true,false,true"),
        ("function g(){ var a = '10'; return [a < 5, a > 5, a == 10, a === 10, a != 10, a !== 10].join() }; g()", "false,true,true,false,false,true"),
        ("function g(){ var a = null, b; return [a == b, a === b, a == 0, b == 0].join() }; g()", "true,false,false,false"),
        ("function g(){ var a = 1n, b = 2; return [a < b, a == 1, a === 1, b > a].join() }; g()", "true,true,false,true"),
        ("function g(){ var a = Symbol(), b = a; return [a === b, a == b].join() }; g()", "true,true"),
        ("function k(){ var a = 'x', b = 1; return a + b }; k()", "x1"),
        ("function k(){ var a = 'x'; return [a + 1, a - 1, a * 2, a | 1, a & 1, a ^ 1, a << 1, a >> 1, a >>> 1].join() }; k()", "x1,NaN,NaN,1,0,1,0,0,0"),
        ("function k(){ var a = { valueOf(){ return 4 } }; return [a * 2, a + 2, a - 2, a | 2].join() }; k()", "8,6,2,6"),
        ("function k(a){ return a + 1 }; k('s')", "s1"),
        ("function k(a){ return a * 3 }; k({ valueOf(){ return 5 } })", "15"),
        ("function k(a, b){ var c = a + b; return c }; k('p', 'q')", "pq"),
        ("function k(){ var s = 'a'; for (var i = 0; i < 3; i++) s = s + i; return s }; k()", "a012"),
        ("function k(a){ var x = (a + 1) | 0; return x }; k('41')", "411"),
        ("function k(a, b){ var c = (a - b) | 0; return c }; k('9', '2')", "7"),
        ("function k(a, b){ var x = a << b; return x }; k('3', '2')", "12"),
        ("function k(a, b){ var x = a * b; return x }; k(3n, 4n) + ''", "12"),
        ("function k(a, b){ if (a < b) return 'lt'; return 'ge' }; k('a', 'b')", "lt"),
        ("function k(a, b){ if (a === b) return 1; return 0 }; [k({}, {}), k('ab', 'a' + 'b')].join()", "0,1"),
        ("function k(a, b){ return a < b }; k(1n, 2)", "true"),
        ("function k(){ var x = '5'; x++; return x }; k()", "6"),
        ("function k(){ var x = '5'; x--; return x }; k()", "4"),
        ("function k(){ var x = 5n; x++; ++x; return '' + x }; k()", "7"),
        ("function k(){ var x = { valueOf(){ return 1 } }; x++; return x }; k()", "2"),
        ("function k(){ var n = 0; for (var i = '0'; i < 3; i++) n++; return n }; k()", "3"),
        ("function k(){ var s = 'a'; if (s < 5) return 1; return 2 }; k()", "2"),
        ("function k(){ var u; if (u == 0) return 1; return 2 }; k()", "2"),
        ("function k(a){ if (a < 5) return 1; return 2 }; k('3')", "1"),
        ("function k(){ var s = 'x'; return s + 1.5 }; k()", "x1.5"),
        ("function k(){ return ({ valueOf(){ return 2 } }) * 1.5 }; k()", "3"),
        ("function k(){ var s = 'a'; var d = s * 1.5 + 0.25; return d }; k()", "NaN"),
        ("function k(){ var s = '2'; var d = s * 1.5 + 0.25; return d }; k()", "3.25"),
        ("function k(){ var s = 'x'; var d = s + 0.5; return d }; k()", "x0.5"),
        ("function k(o, p){ return o.a + p.b }; k({ a: 'x' }, { b: 'y' })", "xy"),
        ("function k(o, p){ return o.a + p.b }; k({ get a(){ return 's' } }, { b: 1 })", "s1"),
        ("function k(o, p){ return o.a * p.b }; k({ a: '3' }, { get b(){ return '4' } })", "12"),
        ("function k(o, p){ try { return o.a + p.b } catch (e) { return 'caught ' + e.message } }; k({ get a(){ throw new Error('g') } }, { b: 1 })", "caught g"),
        ("function k(o){ var a = 'p'; var d = a + o.f; return d }; k({ f: 'q' })", "pq"),
        ("function k(o){ var a = 2; var d = (a + o.f) | 0; return d }; k({ f: '40' })", "240"),
        ("function C(){ this.s = 'a' }; C.prototype.m = function(n){ this.s = this.s + n; return this.s }; var c = new C(); c.m(1); c.m('b')", "a1b"),
        ("function C(){ this.s = 1 }; C.prototype.m = function(n){ this.s = this.s + n; return this.s }; var c = new C(); c.m('x')", "1x"),
        ("function f(){ return '12' }; function k(){ var x = f() | 0; return x }; k()", "12"),
        ("function k(){ var x = String(7) | 0; return x }; k()", "7"),
        ("function f(){ return { valueOf(){ return 9 } } }; function k(){ var x = f() | 0; return x }; k()", "9"),
        ("function f(){ return 1n }; function k(){ var x; try { x = f() | 0; return x } catch (e) { return e.constructor.name } }; k()", "TypeError"),
        ("function k(a){ try { return a < 1 } catch (e) { return 'caught ' + e.message } }; k({ valueOf(){ throw new Error('v') } })", "caught v"),
        ("function k(a){ try { return a + 1 } catch (e) { return 'caught ' + e.message } }; k({ valueOf(){ throw new Error('w') } })", "caught w"),
        ("function k(){ var s = 1n, t = 1; try { return s + t } catch (e) { return e.constructor.name + ': ' + e.message } }; k()", "TypeError: Invalid mix of BigInt and other type in addition."),
        ("function k(){ var s = Symbol(); try { return s + 1 } catch (e) { return e.constructor.name } }; k()", "TypeError"),
        ("function k(){ var x = 5n; for (var i = 0; i < 3; i++) x = x * 2n; return '' + x }; k()", "40"),
        ("function k(){ var s = ''; for (var i = 0; i < 4; i++) { s += i } return s }; k()", "0123"),
        ("function k(o){ var t = 0; for (var i = 0; i < 3; i++) t = t + o; return t }; k('z')", "0zzz"),
        ("function k(x, y){ var o = x, p = y; var r = o.a + p.b; return r }; k({ a: 'x' }, { b: 'y' })", "xy"),
        ("function k(x, y){ var o = x, p = y; var r = o.a - p.b; return r }; k({ get a(){ return '7' } }, { b: { valueOf(){ return 2 } } })", "5"),
        ("function k(x){ var o = x, a = 'p', d; for (var i = 0; i < 1; i++) { d = a + o.f } return d }; k({ f: 'q' })", "pq"),
        ("function k(x){ var o = x, a = 2, d; for (var i = 0; i < 1; i++) { d = (a + o.f) | 0 } return d }; k({ get f(){ return '40' } })", "240"),
        ("function k(x){ var o = x, a = 1, d; try { for (var i = 0; i < 1; i++) { d = a + o.f } } catch (e) { return 'caught ' + e.message } return d }; k({ get f(){ throw new Error('lf') } })", "caught lf"),
        ("function k(){ var s = 'a', d; for (var i = 0; i < 1; i++) { d = s * 1.5 + 0.25 } return d }; k()", "NaN"),
        ("function k(){ var s = '2', d; for (var i = 0; i < 1; i++) { d = s * 1.5 + 0.25 } return d }; k()", "3.25"),
        ("function k(){ var s = 'x', d; for (var i = 0; i < 1; i++) { d = s + 1.5 } return d }; k()", "x1.5"),
        ("function C(){ this.s = 'a' }; C.prototype.m = function(n){ this.s += n; return this.s }; var c = new C(); c.m(1); c.m('b')", "a1b"),
        ("function C(){ this.s = 3n }; C.prototype.m = function(n){ try { this.s += n } catch (e) { return e.constructor.name } return '' + this.s }; var c = new C(); c.m(1)", "TypeError"),
    ]

    func testFusedOpsTakeEveryValueType() {
        for (src, want) in Self.fusedCases { XCTAssertEqual(run(src), want, src) }
    }

    /// The same cases on one heap, run twice with collection: no leak, no zombie.
    func testFusedOpsNoLeaks() {
        for (src, _) in Self.fusedCases {
            let h = heap()
            defer { justHeapDestroy(h) }
            var dump = ""
            guard let entry = try? JustNewFront.compileScript(src, heap: h, dump: false, dumpOut: &dump).code else { XCTFail(src); continue }
            justInstallMath(h)
            var lives: [Int] = []
            for _ in 0..<3 {
                let v = justRun(h, entry)
                if v.bits == JustValue.exception.bits { justFree(h, justTakeException(h)) } else { justFree(h, v) }
                _ = justCollectCycles(h)
                lives.append(h.pointee.liveObjects)
            }
            XCTAssertLessThanOrEqual(lives[2], max(lives[0], lives[1]), src)
            XCTAssertEqual(h.pointee.cycleZombies, 0, src)
        }
    }

    // MARK: 3 + 5 — `globalThis`; script var / function declarations are non-configurable globals

    /// (script source, jsc result of the last expression run as a SCRIPT: indirect eval would make the bindings
    /// configurable).
    static let globalCases: [(String, String)] = [
        ("var G = this; var gv = 1; delete G.gv", "false"),
        ("var G = this; var gv = 1; var d = Object.getOwnPropertyDescriptor(G, 'gv'); [d.writable, d.enumerable, d.configurable, d.value].join()", "true,true,false,1"),
        ("var G = this; function gf(){}; var d = Object.getOwnPropertyDescriptor(G, 'gf'); [d.writable, d.enumerable, d.configurable, typeof d.value, delete G.gf].join()", "true,true,false,function,false"),
        ("var G = this; G.pre = 1; var pre; var d = Object.getOwnPropertyDescriptor(G, 'pre'); [d.configurable, d.value].join()", "false,1"),
        ("var G = this; G.pf = 1; function pf(){ return 2 }; var d = Object.getOwnPropertyDescriptor(G, 'pf'); [d.writable, d.enumerable, d.configurable, typeof d.value].join()", "true,true,false,number"),
        ("var G = this; var u; [delete G.u, 'u' in G].join()", "false,true"),
        ("var G = this; { function bf(){} } var d = Object.getOwnPropertyDescriptor(G, 'bf'); [d.configurable, d.enumerable, typeof d.value].join()", "false,true,function"),
        ("var G = this; G.x9 = 1; [delete G.x9, 'x9' in G].join()", "true,false"),
        ("var G = this; [globalThis === G, typeof globalThis].join()", "true,object"),
        ("var d = Object.getOwnPropertyDescriptor(this, 'globalThis'); [d.writable, d.enumerable, d.configurable, d.value === this].join()", "true,false,true,true"),
        ("var k = Object.getOwnPropertyNames(this); k.slice(k.indexOf('eval'), k.indexOf('eval') + 3).join()", "eval,globalThis,parseInt"),
        ("globalThis.globalThis.globalThis === this", "true"),
    ]

    func testGlobalThisAndScriptBindings() {
        for (src, want) in Self.globalCases { XCTAssertEqual(run(src), want, src) }
    }
}
