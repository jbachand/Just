// BuiltinsGaps.swift: TEST-04. Port of JeffJSTestRunner.swift groups (InterpreterGaps 12734, BuiltinGaps 12953 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsGapsGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("InterpreterGaps", { $0.runBuiltinsGroup("InterpreterGaps") { $0.testInterpreterGaps() } }),
            ("BuiltinGaps", { $0.runBuiltinsGroup("BuiltinGaps") { $0.testBuiltinGaps() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testInterpreterGaps() {
        let (_, ctx) = makeCtx()

        // --- 1. Fast-trace region bounds ---------------------------------
        // The lean trace's conditional-branch handlers only checked the jump
        // target against bcLen, never the fall-through, so a loop whose last
        // instruction is a backward branch ran past exitPC (DEBUG assert,
        // out-of-bounds bytecode read in release).
        evalCheck(ctx, "var n = 0; for (var i = 0; i < 3; i++) { n++; } n", expectInt: 3)
        evalCheck(ctx, "var i = 0; while (i < 5) i++; i", expectInt: 5)
        evalCheck(ctx, "var s = 0, j = 0; do { s += j; j++; } while (j < 4); s", expectInt: 6)
        evalCheck(ctx, """
            function add3(a, b, c) { return a + b + c; }
            var args = [1, 2, 3], t = 0;
            for (var k = 0; k < 4; k++) t += add3(...args);
            t
            """, expectInt: 24)

        // --- 2. Object rest --------------------------------------------
        evalCheckStr(ctx, "var { x, ...r } = { x: 1, y: 2, z: 3 }; x + '|' + JSON.stringify(r)",
                     expect: "1|{\"y\":2,\"z\":3}")
        evalCheckStr(ctx, """
            function f({ a, ...rest }) { return a + '|' + JSON.stringify(rest); }
            f({ a: 1, b: 2, c: 3 })
            """, expect: "1|{\"b\":2,\"c\":3}")
        evalCheckStr(ctx, """
            var { p: { q, ...inner }, ...outer } = { p: { q: 1, z: 2 }, w: 3 };
            q + '|' + JSON.stringify(inner) + '|' + JSON.stringify(outer)
            """, expect: "1|{\"z\":2}|{\"w\":3}")
        evalCheckStr(ctx, "var { ...all } = { a: 1 }; JSON.stringify(all)", expect: "{\"a\":1}")
        evalCheckStr(ctx, "var rr; ({ q1: rr, ...r2 } = { q1: 9, y: 8 }); rr + '|' + JSON.stringify(r2)",
                     expect: "9|{\"y\":8}")
        // Computed keys are excluded from the rest object (and read the right
        // property: the source used to be dropped before the key expression).
        evalCheckStr(ctx, "var kk = 'b'; var { [kk]: bv } = { a: 1, b: 2 }; String(bv)", expect: "2")
        evalCheckStr(ctx, """
            var n0 = 0; var { ['k' + n0]: v, ...r3 } = { k0: 1, k1: 2 };
            v + '|' + JSON.stringify(r3)
            """, expect: "1|{\"k1\":2}")
        evalCheckStr(ctx, "var { x1 = 5, ...r4 } = { y1: 2 }; x1 + '|' + JSON.stringify(r4)",
                     expect: "5|{\"y1\":2}")
        evalCheckStr(ctx, """
            (function () { try { throw { a: 1, b: 2 }; } catch ({ a, ...r }) { return a + '|' + JSON.stringify(r); } })()
            """, expect: "1|{\"b\":2}")
        evalCheckStr(ctx, "var g = ({ a, ...r }) => a + '|' + JSON.stringify(r); g({ a: 1, b: 2 })",
                     expect: "1|{\"b\":2}")
        evalCheckStr(ctx, "const { ca, ...cr } = { ca: 1, cb: 2 }; ca + '|' + JSON.stringify(cr)",
                     expect: "1|{\"cb\":2}")

        // --- 3. class X extends null ------------------------------------
        // The heritage used to be read with an unconditional get_field, so
        // `extends null` threw on null.prototype.
        evalCheckStr(ctx, "class N1 extends null {}; typeof N1", expect: "function")
        evalCheckBool(ctx, "class N2 extends null {}; Object.getPrototypeOf(N2.prototype) === null", expect: true)
        evalCheckBool(ctx, "class N3 extends null {}; Object.getPrototypeOf(N3) === Function.prototype", expect: true)
        evalCheckBool(ctx, """
            class N4 extends null { constructor() { return Object.create(N4.prototype); } }
            new N4() instanceof N4
            """, expect: true)
        evalCheckException(ctx, "class N5 extends null {}; new N5()")
        evalCheckBool(ctx, "var N6 = class extends null {}; Object.getPrototypeOf(N6.prototype) === null", expect: true)
        // Ordinary heritage is unaffected.
        evalCheckBool(ctx, """
            class B1 { m() { return 1; } } class D1 extends B1 {}
            new D1().m() === 1 && Object.getPrototypeOf(D1) === B1
            """, expect: true)

        // --- 7. with statement ------------------------------------------
        // `with` parsed but emitted nothing: the body resolved identifiers
        // as if the object were not there.
        evalCheck(ctx, "var wo = { q: 5 }; (function () { with (wo) { return q; } })()", expectInt: 5)
        evalCheckStr(ctx, """
            var wo2 = { q: 5 }; var wq = 1;
            (function () { with (wo2) { q = 7; } })(); wo2.q + '/' + wq
            """, expect: "7/1")
        evalCheckStr(ctx, """
            var wo3 = {}; var wq3 = 1;
            (function () { with (wo3) { wq3 = 7; } })(); (wo3.wq3 === undefined) + '/' + wq3
            """, expect: "true/7")
        evalCheck(ctx, "var wa = { a: 1 }; var wb = 2; (function () { with (wa) { return a + wb; } })()", expectInt: 3)
        evalCheck(ctx, """
            var w1 = { a: 1 }, w2 = { b: 2 };
            (function () { with (w1) { with (w2) { return a + b; } } })()
            """, expectInt: 3)
        evalCheck(ctx, "var wi = { a: 1 }; with (wi) { a++; } wi.a", expectInt: 2)
        evalCheck(ctx, "var wf = { f: function () { return 42; } }; (function () { with (wf) { return f(); } })()", expectInt: 42)
        // Prototype properties are in scope; `var` still declares in the function.
        evalCheck(ctx, "var wp = Object.create({ inh: 7 }); (function () { with (wp) { return inh; } })()", expectInt: 7)
        evalCheckStr(ctx, "var wv = {}; (function () { with (wv) { var z9 = 9; } return z9 + '/' + (wv.z9 === undefined); })()",
                     expect: "9/true")
        evalCheckStr(ctx, "var wt = { n: 1 }; (function () { with (wt) { return typeof n; } })()", expect: "number")
        evalCheckException(ctx, """
            (0, eval)('function wsf() { "use strict"; with ({}) {} }')
            """)

        // --- 6. arguments object ----------------------------------------
        // The arguments object was always the "mapped" flavour, never
        // actually mapped (values were copied), was a plain Object, and
        // `callee` was the function even in strict mode.
        evalCheck(ctx, "function am1(a) { arguments[0] = 2; return a; } am1(1)", expectInt: 2)
        evalCheck(ctx, "function am2(a) { a = 3; return arguments[0]; } am2(1)", expectInt: 3)
        evalCheckStr(ctx, "function am3(a) { return Object.prototype.toString.call(arguments); } am3(1)",
                     expect: "[object Arguments]")
        // Strict functions get an unmapped arguments object.
        evalCheck(ctx, "function as1(a) { 'use strict'; arguments[0] = 2; return a; } as1(1)", expectInt: 1)
        evalCheck(ctx, "function as2(a) { 'use strict'; return arguments[0]; } as2(5)", expectInt: 5)
        evalCheckException(ctx, "function as3(a) { 'use strict'; return arguments.callee; } as3(1)")
        evalCheckBool(ctx, "function am4(a) { return arguments.callee === am4; } am4(1)", expect: true)
        // A non-simple parameter list is unmapped too.
        evalCheck(ctx, "function an1(a = 1) { arguments[0] = 9; return a; } an1(5)", expectInt: 5)
        // The mapping survives the usual consumers.
        evalCheck(ctx, "function am5(a, b) { return arguments.length; } am5(1, 2, 3)", expectInt: 3)
        evalCheckStr(ctx, "function am6(a) { return Array.prototype.slice.call(arguments).join(); } am6(1, 2, 3)",
                     expect: "1,2,3")
        evalCheckStr(ctx, "function am7(a) { return [...arguments].join(); } am7(1, 2)", expect: "1,2")
        evalCheckStr(ctx, "function am8(a) { return JSON.stringify(arguments); } am8(1, 2)", expect: "{\"0\":1,\"1\":2}")
        evalCheckStr(ctx, "function am9(a) { return Object.keys(arguments).join(); } am9(1, 2)", expect: "0,1")
        evalCheck(ctx, "function amA(a) { return Object.getOwnPropertyDescriptor(arguments, '0').value; } amA(4)",
                  expectInt: 4)
        evalCheck(ctx, "function amB(a) { return ({ ...arguments })[0]; } amB(6)", expectInt: 6)
        evalCheckStr(ctx, "function amC(a) { delete arguments[0]; return a + '/' + arguments[0]; } amC(1)",
                     expect: "1/undefined")
        // The object outlives the frame: the slot detaches with its value.
        evalCheck(ctx, "function amD(a) { a = 7; return arguments; } amD(1)[0]", expectInt: 7)

        // --- 4. Bugs found bisecting adsbygoogle.js --------------------
        // a) Optional chaining short-circuited one link only, so the rest of
        //    the chain ran on undefined (`b.h()?.h()` called undefined).
        evalCheckStr(ctx, "var oc1 = { h: function () { return null; } }; String(!!oc1.h()?.h())", expect: "false")
        evalCheckStr(ctx, "var oc2 = { a: null }; String(oc2.a?.b.c)", expect: "undefined")
        evalCheckStr(ctx, "var oc3 = { a: null }; String(oc3.a?.b())", expect: "undefined")
        evalCheckStr(ctx, "var oc4 = { a: null }; String(oc4.a?.[0]())", expect: "undefined")
        evalCheckStr(ctx, "var oc5 = null; String(oc5?.a.b.c.d())", expect: "undefined")
        evalCheckStr(ctx, "function ocf() { return undefined; } String(ocf()?.x.y())", expect: "undefined")
        evalCheck(ctx, "var oc6 = { a: { b: { c: 3 } } }; oc6?.a.b.c", expectInt: 3)
        evalCheckStr(ctx, "var ocC = 0; function ocs() { ocC++; return 1; } var oc7 = null; oc7?.a[ocs()]; String(ocC)", expect: "0")
        // ... and an optional call keeps its receiver.
        evalCheck(ctx, "var oc8 = { v: 1, m: function () { return this.v; } }; oc8.m?.()", expectInt: 1)
        evalCheck(ctx, "var oc9 = { a: { v: 9, b: function () { return this.v; } } }; oc9.a?.b()", expectInt: 9)
        // b) A destructuring ASSIGNMENT is an expression whose value is the
        //    RHS; it used to leave nothing on the stack ("VM stack underflow:
        //    op=drop"), and its store landed next to the consumer's store,
        //    which the chained-assignment lookahead read as `a = b = v`.
        evalCheckStr(ctx, """
            var da1, db1; var dr1 = ({ a: da1, b: db1 } = { a: 1, b: 2 });
            JSON.stringify(dr1) + '|' + da1 + '|' + db1
            """, expect: "{\"a\":1,\"b\":2}|1|2")
        evalCheckStr(ctx, """
            var dc1, dd1; var dr2 = ([dc1, dd1] = [1, 2]); JSON.stringify(dr2)
            """, expect: "[1,2]")
        evalCheckBool(ctx, """
            (function () { var o = { a: 1, b: 2 }; var x, y; var r = ({ a: x, b: y } = o); return r === o; })()
            """, expect: true)
        // c) A program's completion value has to exist on every path: an `if`
        //    whose body produces one but is not taken reached `return` with an
        //    empty stack.
        evalCheckStr(ctx, "String((0, eval)('var ce = {}; if (false) { ce.x = 1; }'))", expect: "undefined")
        evalCheckStr(ctx, "String((0, eval)('if (true) { 7; }'))", expect: "7")
        evalCheckStr(ctx, "String((0, eval)('if (false) 1; else 2;'))", expect: "2")

        // --- 5. Iterator close / yield* / generator closures --------------
        // for..of has to call the iterator's return() when the body throws,
        // not only on break/return.
        evalCheckBool(ctx, """
            var closed = false;
            var it = { [Symbol.iterator]() { return this; }, next() { return { value: 1, done: false }; },
                       return() { closed = true; return { done: true }; } };
            try { for (var x of it) { throw new Error('boom'); } } catch (e) {}
            closed
            """, expect: true)
        evalCheckStr(ctx, """
            var it2 = { [Symbol.iterator]() { return this; }, next() { return { value: 1, done: false }; },
                        return() { return { done: true }; } };
            try { for (var x2 of it2) { throw new Error('boom'); } } catch (e) { e.message }
            """, expect: "boom")
        // ... and when a suspended generator is closed inside the loop.
        evalCheckBool(ctx, """
            var closed3 = false;
            var it3 = { [Symbol.iterator]() { return this; }, next() { return { value: 1, done: false }; },
                        return() { closed3 = true; return { done: true }; } };
            function* g3() { for (var v of it3) yield v; }
            var i3 = g3(); i3.next(); i3.return(0); closed3
            """, expect: true)
        // yield*: an inner return() reporting done:false re-yields instead of
        // ending the delegation.
        evalCheckStr(ctx, """
            var inner = { [Symbol.iterator]() { return this; }, next() { return { value: 1, done: false }; },
                          return(v) { return { value: 'r', done: false }; } };
            function* g4() { yield* inner; }
            var i4 = g4(); i4.next(); var r4 = i4.return('x'); r4.value + '/' + r4.done
            """, expect: "r/false")
        // Closures over generator locals stay attached across a yield.
        evalCheck(ctx, """
            function* g5() { var x = 1; var f = () => x; yield; x = 2; yield f(); }
            var i5 = g5(); i5.next(); i5.next().value
            """, expectInt: 2)
        evalCheck(ctx, """
            function* g6() { var x = 1; var f = () => { x = 5; }; yield; f(); yield x; }
            var i6 = g6(); i6.next(); i6.next().value
            """, expectInt: 5)
        // The ordinary paths still work.
        evalCheckStr(ctx, """
            var log7 = [];
            function* g7() { try { yield 1; yield 2; } finally { log7.push('f'); } }
            var i7 = g7(); i7.next(); i7.return(9); log7.join()
            """, expect: "f")
        evalCheckBool(ctx, """
            var closed8 = false;
            var it8 = { [Symbol.iterator]() { return this; }, next() { return { value: 1, done: false }; },
                        return() { closed8 = true; return { done: true }; } };
            for (var x8 of it8) break; closed8
            """, expect: true)
    }

    /// Builtin-semantics gaps that type-sniffing / polyfill-heavy libraries
    /// depend on. One section per gap.
    mutating func testBuiltinGaps() {
        let (_, ctx) = makeCtx()

        // --- 1. Symbol.toStringTag on builtin prototypes -------------------
        // Object.prototype.toString.call(x) is how every type-sniffing library
        // (Prism, lodash getTag, core-js) identifies builtins. Without the tags
        // every one of these answered "[object Object]".
        evalCheckStr(ctx, "Object.prototype.toString.call(new Map())", expect: "[object Map]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new Set())", expect: "[object Set]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new WeakMap())", expect: "[object WeakMap]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new WeakSet())", expect: "[object WeakSet]")
        evalCheckStr(ctx, "Object.prototype.toString.call(Promise.resolve())", expect: "[object Promise]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new ArrayBuffer(1))", expect: "[object ArrayBuffer]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new DataView(new ArrayBuffer(1)))", expect: "[object DataView]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new Uint8Array(1))", expect: "[object Uint8Array]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new Float64Array(1))", expect: "[object Float64Array]")
        evalCheckStr(ctx, "Object.prototype.toString.call(Symbol('s'))", expect: "[object Symbol]")
        evalCheckStr(ctx, "Object.prototype.toString.call(Math)", expect: "[object Math]")
        evalCheckStr(ctx, "Object.prototype.toString.call(JSON)", expect: "[object JSON]")
        evalCheckStr(ctx, "(function*(){})()[Symbol.toStringTag]", expect: "Generator")
        evalCheckStr(ctx, "Object.prototype.toString.call(function*(){})", expect: "[object GeneratorFunction]")
        evalCheckStr(ctx, "Object.prototype.toString.call(async function(){})", expect: "[object AsyncFunction]")
        evalCheckStr(ctx, "Object.prototype.toString.call([][Symbol.iterator]())", expect: "[object Array Iterator]")
        evalCheckStr(ctx, "Object.prototype.toString.call(new Map()[Symbol.iterator]())", expect: "[object Map Iterator]")
        // The tags are non-enumerable and configurable, never writable.
        evalCheckBool(ctx, """
            var d = Object.getOwnPropertyDescriptor(Map.prototype, Symbol.toStringTag);
            d.value === 'Map' && d.writable === false && d.enumerable === false && d.configurable === true
        """, expect: true)
        // A user @@toStringTag still wins over the builtin one.
        evalCheckStr(ctx, """
            class A { get [Symbol.toStringTag]() { return 'A'; } }
            Object.prototype.toString.call(new A())
        """, expect: "[object A]")

        // --- 5. Symbols get their own atom kind ---------------------------
        // `Symbol("s")` used to intern the *string* atom "s", so a symbol key
        // and the string key of the same spelling were one property.
        evalCheckBool(ctx, """
            var o = {}; o[Symbol('s')] = 1;
            o.s === undefined && o['s'] === undefined && Object.keys(o).length === 0
        """, expect: true)
        evalCheckBool(ctx, """
            var o = {}; var s = Symbol('q'); o[s] = 1; o.q = 2;
            o[s] === 1 && o.q === 2 &&
            Object.keys(o).join() === 'q' &&
            Object.getOwnPropertyNames(o).join() === 'q' &&
            Object.getOwnPropertySymbols(o).length === 1 &&
            Object.getOwnPropertySymbols(o)[0] === s &&
            Reflect.ownKeys(o).length === 2 &&
            JSON.stringify(o) === '{"q":2}'
        """, expect: true)
        evalCheckStr(ctx, """
            var o = {}; o[Symbol('x')] = 1; o.a = 1; o.b = 2;
            var r = ''; for (var k in o) r += k; r
        """, expect: "ab")
        // Well-known symbols keep their predefined atoms, so the engine's own
        // lookups still match, and a symbol key survives `delete`/`in`.
        evalCheckBool(ctx, """
            var s = Symbol('k'); var o = {}; o[s] = 1;
            var ok = (s in o) && o[s] === 1;
            delete o[s];
            ok && !(s in o) && Object.getOwnPropertySymbols(o).length === 0
        """, expect: true)
        evalCheckBool(ctx, """
            Symbol.for('reg') === Symbol.for('reg') &&
            Symbol.keyFor(Symbol.for('reg')) === 'reg' &&
            Symbol('d') !== Symbol('d')
        """, expect: true)
        // The string spelling of a well-known symbol is a different key.
        evalCheckBool(ctx, """
            var o = {}; o['Symbol.iterator'] = 7;
            o[Symbol.iterator] === undefined && o['Symbol.iterator'] === 7
        """, expect: true)

        // --- 4a. Own-property descriptors and array holes ------------------
        evalCheckBool(ctx, """
            var d = Object.getOwnPropertyDescriptor([1, 2], '0');
            d.value === 1 && d.writable && d.enumerable && d.configurable
        """, expect: true)
        evalCheckBool(ctx, """
            var s = Symbol('t'); var o = {}; o[s] = 5;
            var d = Object.getOwnPropertyDescriptor(o, s);
            d.value === 5 && d.writable && d.enumerable && d.configurable
        """, expect: true)
        // `delete a[1]` punches a hole: length unchanged, the index is gone.
        evalCheckBool(ctx, """
            var a = [1, 2, 3]; delete a[1];
            !(1 in a) && a.length === 3 && a[1] === undefined &&
            Object.keys(a).join() === '0,2' &&
            (function () { var r = ''; for (var k in a) r += k; return r; })() === '02'
        """, expect: true)
        // An explicit undefined element is still present.
        evalCheckBool(ctx, "var a = [1, undefined, 3]; (1 in a) && Object.keys(a).length === 3", expect: true)

        // --- 2. GetSubstitution named groups ($<name>) ---------------------
        // `$<name>` was parsed and then dropped, so every named-group
        // replacement template produced an empty expansion.
        evalCheckStr(ctx, "'2026-09'.replace(/(?<y>\\d+)-(?<m>\\d+)/, '$<m>/$<y>')", expect: "09/2026")
        // A name that does not exist expands to "".
        evalCheckStr(ctx, "'ab'.replace(/(?<a>a)/, '[$<zz>]')", expect: "[]b")
        // With no named groups at all, `$<` stays literal (spec).
        evalCheckStr(ctx, "'abc'.replace(/b/, '[$<x>]')", expect: "a[$<x>]c")
        evalCheckStr(ctx, "'a1 a2'.replaceAll(/a(?<d>\\d)/g, '<$<d>>')", expect: "<1> <2>")
        evalCheckStr(ctx, "'a1b2'.replace(/(?<d>\\d)/g, '$<d>$<d>')", expect: "a11b22")
        // $<name> mixes with the numeric and $& forms.
        evalCheckStr(ctx, "'2026-09'.replace(/(?<y>\\d+)-(?<m>\\d+)/, '$1|$2|$&|$<y>')",
                     expect: "2026|09|2026-09|2026")

        // --- 3. Legacy ("natural") Date parsing ----------------------------
        // Foundation's DateFormatter list rejected all of these.
        evalCheckStr(ctx, """
            var d = new Date('09/20/2026');
            [d.getFullYear(), d.getMonth(), d.getDate(), d.getHours()].join()
        """, expect: "2026,8,20,0")
        evalCheckStr(ctx, """
            var d = new Date('Sep 20 2026');
            [d.getFullYear(), d.getMonth(), d.getDate()].join()
        """, expect: "2026,8,20")
        evalCheckStr(ctx, """
            var d = new Date('September 20, 2026 10:00:00');
            [d.getFullYear(), d.getMonth(), d.getDate(), d.getHours(), d.getMinutes()].join()
        """, expect: "2026,8,20,10,0")
        evalCheckStr(ctx, """
            var d = new Date('2026-09-20 10:00');
            [d.getFullYear(), d.getMonth(), d.getDate(), d.getHours()].join()
        """, expect: "2026,8,20,10")
        // An explicit zone wins over local time.
        evalCheckBool(ctx, "new Date('Sat Sep 20 2026 10:00:00 GMT-0400').getTime() === 1789912800000",
                      expect: true)
        evalCheckBool(ctx, "new Date('Sat, 20 Sep 2026 00:00:00 GMT').getTime() === Date.UTC(2026, 8, 20)",
                      expect: true)
        // A slash date must not be mistaken for the ISO year "2020".
        evalCheckStr(ctx, "var d = new Date('2020/03/05'); [d.getFullYear(), d.getMonth(), d.getDate()].join()",
                     expect: "2020,2,5")
        evalCheckBool(ctx, "new Date('12/25/1995 1:30 PM').getHours() === 13", expect: true)
        evalCheckBool(ctx, "isNaN(new Date('not a date').getTime())", expect: true)
        // Local-time conversion uses the offset at that instant, not today's,
        // so dates on the other side of a DST boundary keep their wall clock.
        evalCheckBool(ctx, """
            var a = new Date('Dec 25, 1995 13:30:00'), b = new Date('Jul 4, 1996 13:30:00');
            a.getHours() === 13 && b.getHours() === 13
        """, expect: true)

        // --- 4b. matchAll, groups prototype, /u, for-in over strings -------
        // The matchAll iterator had a nil prototype: no next, not iterable.
        evalCheckBool(ctx, "[...'aa'.matchAll(/a/g)].length === 2", expect: true)
        evalCheckBool(ctx, """
            var ms = [...'a1b2'.matchAll(/(?<L>[a-z])(?<D>\\d)/g)];
            ms.length === 2 && ms[0].groups.L === 'a' && ms[1].groups.D === '2' &&
            ms[0].index === 0 && ms[1].index === 2
        """, expect: true)
        evalCheckBool(ctx, "typeof 'aa'.matchAll(/a/g).next === 'function'", expect: true)
        evalCheckStr(ctx, """
            var r = ''; for (var m of 'xyx'.matchAll(/x/g)) r += m.index; r
        """, expect: "02")
        // `groups` has a null prototype (ES2018), so a group named
        // "toString" cannot shadow Object.prototype.
        evalCheckBool(ctx, "Object.getPrototypeOf('a'.match(/(?<x>a)/).groups) === null", expect: true)
        // /u must consume a whole surrogate pair.
        evalCheckBool(ctx, "'\u{1F600}'.match(/./u)[0].length === 2 && '\u{1F600}'.match(/./)[0].length === 1",
                      expect: true)
        evalCheckStr(ctx, "'a\u{1F600}b'.match(/./gu).join('|')", expect: "a|\u{1F600}|b")
        evalCheckStr(ctx, "'\u{1F600}'.replace(/./u, 'X')", expect: "X")
        // for-in over a primitive string and a String wrapper.
        evalCheckStr(ctx, "var r = ''; for (var k in 'abc') r += k; r", expect: "012")
        evalCheckStr(ctx, "var r = ''; for (var k in new String('ab')) r += k; r", expect: "01")
        evalCheckStr(ctx, "var r = ''; for (var k in '') r += k; r", expect: "")
        evalCheckStr(ctx, "Object.getOwnPropertyNames(new String('ab')).join()", expect: "0,1,length")

        // --- 7. Builtin and class members are non-enumerable ---------------
        evalCheckBool(ctx, "Object.keys(class { m() {} }.prototype).length === 0", expect: true)
        evalCheckBool(ctx, """
            class K { m() {} get g() { return 1; } set g(v) {} static s() {} }
            Object.keys(K.prototype).length === 0 && Object.keys(K).length === 0 &&
            typeof K.prototype.m === 'function' && typeof K.s === 'function'
        """, expect: true)
        // Object-literal members stay enumerable.
        evalCheckStr(ctx, "Object.keys({ m() {}, get g() { return 1; }, p: 1 }).join()", expect: "m,g,p")
        // Class prototype/constructor attributes (ES §15.7.14).
        evalCheckBool(ctx, """
            class K2 {}
            var dp = Object.getOwnPropertyDescriptor(K2, 'prototype');
            var dc = Object.getOwnPropertyDescriptor(K2.prototype, 'constructor');
            dp.writable === false && dp.enumerable === false && dp.configurable === false &&
            dc.writable === true && dc.enumerable === false && dc.configurable === true
        """, expect: true)
        // Builtin methods and statics.
        evalCheckBool(ctx, """
            Object.keys(Function.prototype).length === 0 &&
            Object.keys(Object.prototype).length === 0 &&
            Object.keys(Array.prototype).length === 0 &&
            Object.keys(RegExp.prototype).length === 0 &&
            Object.keys(Error.prototype).length === 0 &&
            Object.keys(Map.prototype).length === 0 &&
            Object.keys(Promise.prototype).length === 0 &&
            Object.keys(Math).length === 0 && Object.keys(JSON).length === 0 &&
            typeof Function.prototype.call === 'function' && typeof Math.max === 'function'
        """, expect: true)
        // A plain function's lazy prototype pair keeps the right attributes.
        evalCheckBool(ctx, """
            function Fx() {}
            var d = Object.getOwnPropertyDescriptor(Fx.prototype, 'constructor');
            d.enumerable === false && d.writable === true && d.configurable === true &&
            Object.keys(Fx.prototype).length === 0
        """, expect: true)

        // --- 6. Lazy function name / length -------------------------------
        evalCheckStr(ctx, "function foo6(a, b) {} foo6.name + ',' + foo6.length", expect: "foo6,2")
        evalCheckStr(ctx, "const bar6 = (a) => a; bar6.name + ',' + bar6.length", expect: "bar6,1")
        evalCheckStr(ctx, "var fe6 = function (x) {}; fe6.name", expect: "fe6")
        evalCheckStr(ctx, "var named6 = function inner6(x) {}; named6.name", expect: "inner6")
        evalCheckStr(ctx, "class C6 { m6(a, b, c) {} } C6.name + ',' + C6.prototype.m6.name", expect: "C6,m6")
        evalCheckStr(ctx, "({ meth6(a) {} }).meth6.name", expect: "meth6")
        evalCheckStr(ctx, "(function () {}).name", expect: "")
        // `length` stops at the first default and excludes the rest parameter.
        evalCheckStr(ctx, """
            function d6(a, b = 1, c) {} function r6(a, ...rest) {} function* g6(a) {}
            [d6.length, r6.length, g6.length, (async function (a, b) {}).length].join()
        """, expect: "1,1,1,2")
        // Bound functions.
        evalCheckStr(ctx, """
            function bf6(a, b) {}
            var b1 = bf6.bind(null), b2 = bf6.bind(null, 1);
            [b1.name, b1.length, b2.name, b2.length].join()
        """, expect: "bound bf6,2,bound bf6,1")
        // Attributes and enumeration order.
        evalCheckBool(ctx, """
            function at6(a) {}
            var dn = Object.getOwnPropertyDescriptor(at6, 'name');
            var dl = Object.getOwnPropertyDescriptor(at6, 'length');
            dn.value === 'at6' && dn.writable === false && dn.enumerable === false &&
            dn.configurable === true &&
            dl.value === 1 && dl.writable === false && dl.enumerable === false &&
            dl.configurable === true &&
            Object.getOwnPropertyNames(at6).join() === 'length,name,prototype' &&
            Object.keys(at6).length === 0 && ('name' in at6) && ('length' in at6)
        """, expect: true)
        // The lazy properties can still be redefined, deleted and shadowed.
        evalCheckBool(ctx, """
            function rd6() {}
            Object.defineProperty(rd6, 'name', { value: 'renamed' });
            if (rd6.name !== 'renamed') return false;
            function del6() {}
            delete del6.name;
            return rd6.name === 'renamed' && del6.name === '' &&   // Function.prototype.name is "" (ES §20.2.3)
                   Object.getOwnPropertyNames(del6).indexOf('name') < 0;
        """, expect: true)
        // Assigning F.prototype keeps it non-enumerable and constructible.
        evalCheckBool(ctx, """
            var Base6 = function (x) { this.x = x; };
            var Der6 = function (x, y) { Base6.call(this, x); this.y = y; };
            Der6.prototype = Object.create(Base6.prototype);
            var d = new Der6(1, 2);
            d.x === 1 && d.y === 2 && d instanceof Base6 && Object.keys(Der6).length === 0
        """, expect: true)

        // --- 8. Error stacks and error messages (JavaScriptCore's format) ---
        // `stack` is JSC's: no "Name: message" header, one `name@url:line:col`
        // per frame (just `name@` for code without a URL — eval, the test
        // harness's `<...>` placeholder names), `global code` for top-level
        // code. Pages read this (some fold
        // `message + ":" + stack` into a token).
        evalCheckBool(ctx, """
            function inner8() { return new Error('boom').stack; }
            function outer8() { return inner8(); }
            var lines = outer8().split('\\n');
            function frameOK(line, name) {
                return line === name + '@' ||
                       (line.indexOf(name + '@') === 0 && /:[0-9]+:[0-9]+$/.test(line));
            }
            lines.length >= 3 && frameOK(lines[0], 'inner8') &&
            frameOK(lines[1], 'outer8') && frameOK(lines[2], 'global code')
        """, expect: true)
        // A thrown builtin error carries frames too.
        evalCheckBool(ctx, """
            function thrower8() { null.x; }
            var ok = false;
            try { thrower8(); } catch (e) {
                var l = e.stack.split('\\n')[0];
                ok = l === 'thrower8@' || l.indexOf('thrower8@') === 0;
            }
            ok
        """, expect: true)
        // An anonymous function literal is named by its binding in stacks
        // (JSC ecmaName), assignment and object-literal forms included.
        evalCheckStr(ctx, """
            var A8 = function() { throw new Error('a'); };
            var B8; B8 = function() { return A8(); };
            var o8n = { m: function() { return B8(); } };
            var r8 = '';
            try { o8n.m(); } catch (e) {
                r8 = e.stack.split('\\n').slice(0, 3).map(function(l) { return l.split('@')[0]; }).join(',');
            }
            r8 + '|' + A8.name + B8.name + o8n.m.name
        """, expect: "A8,B8,m|A8B8m")
        // Messages quote the source of the failing access, as JSC's do.
        evalCheckStr(ctx, "var u8; try { u8.x; } catch (e) { e.message }",
                     expect: "undefined is not an object (evaluating 'u8.x')")
        evalCheckStr(ctx, "try { null.y; } catch (e) { e.message }",
                     expect: "null is not an object (evaluating 'null.y')")
        evalCheckStr(ctx, "var o8 = {}; try { o8.a.b; } catch (e) { e.message }",
                     expect: "undefined is not an object (evaluating 'o8.a.b')")
        evalCheckStr(ctx, "var w8 = {}, b8 = 3; try { w8.C[b8]; } catch (e) { e.message }",
                     expect: "undefined is not an object (evaluating 'w8.C[b8]')")
        // Writing through a null/undefined base throws in sloppy mode too.
        evalCheckStr(ctx, "var o8b = {}; try { o8b.m.n = 1; } catch (e) { e.message }",
                     expect: "undefined is not an object (evaluating 'o8b.m.n = 1')")
        evalCheckStr(ctx, "var o8e = {}; try { o8e.a[1] = 2; } catch (e) { e.message }",
                     expect: "undefined is not an object (evaluating 'o8e.a[1] = 2')")
        evalCheckStr(ctx, "var o8c = {}; try { o8c.nope(); } catch (e) { e.message }",
                     expect: "o8c.nope is not a function. (In 'o8c.nope()', 'o8c.nope' is undefined)")
        evalCheckStr(ctx, "var n8 = 5; try { n8(1, 2); } catch (e) { e.message }",
                     expect: "n8 is not a function. (In 'n8(1, 2)', 'n8' is 5)")
        evalCheckStr(ctx, "var s8 = 'q'; try { s8(); } catch (e) { e.message }",
                     expect: "s8 is not a function. (In 's8()', 's8' is \"q\")")
        evalCheckStr(ctx, "var ob8 = {}; try { ob8(); } catch (e) { e.message }",
                     expect: "ob8 is not a function. (In 'ob8()', 'ob8' is an instance of Object)")
        evalCheckStr(ctx, "var u8c; try { new u8c(); } catch (e) { e.message }",
                     expect: "undefined is not a constructor (evaluating 'new u8c()')")
        evalCheckStr(ctx, "try { missing8; } catch (e) { e.name + ': ' + e.message }",
                     expect: "ReferenceError: Can't find variable: missing8")
        // `delete` through a nullish base throws (ES §13.5.1.2, ToObject).
        evalCheckStr(ctx, "var u8d; try { delete u8d.x; 'no throw' } catch (e) { e.message }",
                     expect: "undefined is not an object (evaluating 'delete u8d.x')")
        // Strict code: assigning an undeclared name is a ReferenceError.
        evalCheckStr(ctx, "try { (function(){ 'use strict'; undeclared8 = 1; })(); 'no throw' } catch (e) { e.name + ': ' + e.message }",
                     expect: "ReferenceError: Can't find variable: undeclared8")
        // Symbols: a fresh symbol + a string literal threw after releasing
        // the operand twice (crash); ToNumber(Symbol) is a TypeError.
        evalCheckStr(ctx, "try { Symbol('d') + ''; 'no throw' } catch (e) { e.message }",
                     expect: "Cannot convert a symbol to a string")
        evalCheckStr(ctx, "try { Symbol('d') + 1; 'no throw' } catch (e) { e.message }",
                     expect: "Cannot convert a symbol to a number")
        // A sloppy function sees ToObject(this) (ES §10.2.1.2): the same
        // wrapper for every read in one call.
        evalCheckStr(ctx, """
            function t8() { return typeof this + ':' + (this === this) + ':' + (this instanceof String); }
            t8.call('x') + '|' + (function(){ 'use strict'; return typeof this; }).call('x') + '|' +
            (function(){ return typeof this; }).call(5)
        """, expect: "object:true:true|string|object")
        // Promise reactions do not run inside an eval called from script.
        evalCheckStr(ctx, """
            var log8 = [];
            Promise.resolve().then(function(){ log8.push('job'); });
            (0, eval)('1');
            log8.push('after');
            log8.join(',')
        """, expect: "after")
    }
}
