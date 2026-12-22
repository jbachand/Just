// DeepNestConformance.swift: FIX-DEEPNEST. Nesting the parser does not bound (left-nested chains it builds in a
// loop), huge literal / argument lists, and recursion through natives: each one either works (as jsc) or throws
// jsc's RangeError, never crashes the process or goes quadratic. Expected values checked against the system jsc
// (where jsc itself gives up with "Out of memory" on a 100,000-link chain, Just may work or throw RangeError).

import Foundation
@testable import Just

extension JustTestRunner {
    static let deepNestCases: [(String, String)] = [
        ("100,000-operand + and * chains, a 10,000-operand comparison chain",
         "eval(Array(100000).fill('1').join('+')) === 100000 && eval(Array(100000).fill('1').join('*')) === 1 && eval(Array(10000).fill('1').join('<')) === false"),
        ("20,000-operand || / && / ?? chains (values and conditions)",
         "(function(){ var ok = 0; try { ok += eval(Array(19999).fill('0').join('||') + '||7') === 7; ok += eval(Array(20000).fill('1').join('&&')) === 1; ok += eval(Array(19999).fill('null').join('??') + '??5') === 5; ok += eval('(function(){ if (' + Array(20000).fill('1').join('&&') + ') return 1; return 2; })()') === 1; ok += eval('(function(){ if (' + Array(20000).fill('0').join('||') + ') return 1; return 2; })()') === 2; } catch (e) { return e instanceof RangeError; } return ok === 5; })()"),
        ("+ chains in a function with a direct eval (dynamic scope walk): 10,000 work, 100,000 work or throw RangeError",
         "(function(){ function run(n){ return (0, eval)('(function(){ var x = 1; eval(\"x\"); return ' + Array(n).fill('x').join('+') + '; })()'); } if (run(10000) !== 10000) return false; try { return run(100000) === 100000; } catch (e) { return e instanceof RangeError; } })()"),
        ("100,000-link member / index / call / optional / tagged chains work or throw RangeError",
         "(function(){ var o = {}; o.b = o; o[0] = o; function f(){ return f; } var srcs = ['o' + '.b'.repeat(100000) + ' === o', 'o' + '[0]'.repeat(100000) + ' === o', 'f' + '()'.repeat(100000) + ' === f', 'o' + '?.b'.repeat(100000) + ' === o', 'f' + '?.()'.repeat(100000) + ' === f', 'f' + '``'.repeat(100000) + ' === f']; for (var i = 0; i < srcs.length; i++) { try { if (eval(srcs[i]) !== true) return false; } catch (e) { if (!(e instanceof RangeError)) return false; } } return true; })()"),
        ("100,000 nested `new` throws RangeError",
         "(function(){ try { eval('new '.repeat(100000) + 'Object'); return false; } catch (e) { return e instanceof RangeError; } })()"),
        ("50,000-element array literal of conditionals stays linear",
         "(function(){ var x = 1; var a = eval('[' + Array(50000).fill('x ? 1 : 2').join(',') + ']'); return a.length === 50000 && a[49999] === 1; })()"),
        ("recursion through a getter, Reflect.apply, sort and a generator throws RangeError, then calls work",
         "(function(){ var n = 0; var o = { get x(){ return this.x; } }; try { o.x; } catch (e) { n += e instanceof RangeError; } function r(k){ return Reflect.apply(r, null, [k + 1]); } try { r(0); } catch (e) { n += e instanceof RangeError; } function s(){ [2, 1].sort(function(a, b){ return s() || a - b; }); } try { s(); } catch (e) { n += e instanceof RangeError; } function* g(){ yield* g(); } try { g().next(); } catch (e) { n += e instanceof RangeError; } return n === 4 && [3, 1, 2].sort(function(a, b){ return a - b; }).join() === '1,2,3' && Reflect.apply(Math.max, null, [1, 5]) === 5; })()"),
        ("the depth a native re-entry reaches is the same after an overflow",
         "(function(){ function depth(){ var d = 0; function f(){ d++; f.call(null); } try { f(); } catch (e) {} return d; } var a = depth(), b = depth(); return a > 20 && a === b; })()"),
    ]

    mutating func testDeepNest() {
        runTrueCases("DeepNest", JustTestRunner.deepNestCases)
    }
}

final class JustConfDeepNest: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("DeepNest", { $0.runKnown("DeepNest", []) { $0.testDeepNest() } }),
        ]
    }
}
