// OpcodesC.swift: TEST-03. Opcode groups, ported from JeffJS Tests/JeffJSTests/JeffJSTestRunner.swift 6438-7171, 7377-7488.
// Bodies are textually unchanged (type rename only; the few raw `ctx.eval` reads go through `opEval`).
// Registration and the known-failures list are in OpcodesRegistration.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    // MARK: - InOperator
    //
    // en.wikipedia's ResourceLoader threw
    // "TypeError: Cannot use 'in' operator to search for property in non-object"
    // out of mw.loader.resolve where JSC answered a plain "Unknown module".
    // The statement was a module `skip` expression run through `new Function`:
    //   'IntersectionObserver' in window && ... && 'toJSON' in URL.prototype
    // `URL` was registered as a bare native function with no `prototype`, so
    // the last `in` had `undefined` on its right. Chasing it turned up four
    // more `in` divergences, all covered here.

    mutating func testInOperator() {
        let (_, ctx) = makeCtx()
        // JeffJS added URL to the shared context (JeffJSStdLib.addURL); Just installs the window web surface.
        opInstallWebSurface(ctx)

        // --- the reported bug: web constructors need a real prototype ---
        evalCheckBool(ctx, "typeof URL.prototype === 'object' && 'toJSON' in URL.prototype", expect: true)
        evalCheckBool(ctx, "'get' in URLSearchParams.prototype", expect: true)
        evalCheckBool(ctx, "new URL('https://a.b/c') instanceof URL", expect: true)
        evalCheckBool(ctx, "new URL('https://a.b/c').constructor === URL", expect: true)
        evalCheckStr(ctx, "new URL('https://a.b/c?x=1').toJSON()", expect: "https://a.b/c?x=1")
        evalCheckBool(ctx, "new URLSearchParams('a=1') instanceof URLSearchParams", expect: true)
        evalCheckBool(ctx, """
            (function(){
              var f = new Function("return typeof URL === 'function' && 'toJSON' in URL.prototype;");
              return f() === true;
            })()
            """, expect: true)

        // --- the ResourceLoader shape: Object.create(null) as a registry ---
        evalCheckStr(ctx, """
            (function(){
              var registry = Object.create(null);
              function reg(m, deps) { if (m in registry) throw new Error('dup'); registry[m] = {deps: deps || []}; }
              function sort(m, out) {
                if (!(m in registry)) throw new Error('Unknown module: ' + m);
                var d = registry[m].deps;
                for (var i = 0; i < d.length; i++) sort(d[i], out);
                if (out.indexOf(m) < 0) out.push(m);
              }
              reg('base'); reg('app', ['base']);
              var out = []; sort('app', out);
              try { sort('nope', out); } catch (e) { return out.join() + '|' + e.message; }
              return 'no-throw';
            })()
            """, expect: "base,app|Unknown module: nope")
        evalCheckBool(ctx, "var o = Object.create(null); o.a = 1; 'a' in o", expect: true)
        evalCheckBool(ctx, "var o = Object.create(null); o.a = 1; 'toString' in o", expect: false)
        evalCheckBool(ctx, "var b = Object.create(null); b.x = 1; 'x' in Object.create(b)", expect: true)
        evalCheck(ctx, """
            var bad = 0;
            for (var i = 0; i < 3000; i++) {
              var o = {}; o.k = i;
              var n = Object.create(null); n.k = i;
              if (!('k' in o) || !('k' in n) || ('toString' in n) || !('toString' in o) || ('j' in o)) bad++;
            }
            bad
            """, expectInt: 0)

        // --- prototype chain after setPrototypeOf (shapes own the proto) ---
        evalCheckBool(ctx, "var o = {a:1}; Object.setPrototypeOf(o, null); 'toString' in o", expect: false)
        evalCheckBool(ctx, "var o = {a:1}; Object.setPrototypeOf(o, null); 'a' in o", expect: true)
        evalCheckBool(ctx, "var o = Object.create(null); Object.setPrototypeOf(o, {z:9}); 'z' in o", expect: true)
        evalCheckBool(ctx, "var o = {}; Object.setPrototypeOf(o, null); Object.setPrototypeOf(o, Object.prototype); 'toString' in o", expect: true)
        evalCheckBool(ctx, "var o = {a:1}; Reflect.setPrototypeOf(o, null); 'toString' in o", expect: false)
        evalCheckBool(ctx, "var o = Object.create(null); o.a=1; o.b=2; o.c=3; Object.setPrototypeOf(o, {d:4}); ('a' in o) && ('d' in o)", expect: true)

        // --- array holes are absent, not undefined ---
        evalCheckBool(ctx, "1 in [1,,3]", expect: false)
        evalCheckBool(ctx, "0 in [1,,3]", expect: true)
        evalCheckBool(ctx, "2 in [1,,3]", expect: true)
        evalCheckBool(ctx, "3 in [1,,3]", expect: false)
        evalCheckBool(ctx, "'length' in [1,,3]", expect: true)
        evalCheck(ctx, "[1,,3].length", expectInt: 3)
        evalCheck(ctx, "[1,,].length", expectInt: 2)
        evalCheckBool(ctx, "1 in [1,,]", expect: false)
        evalCheckBool(ctx, "0 in [,1]", expect: false)
        evalCheckStr(ctx, "Object.keys([1,,3]).join()", expect: "0,2")
        evalCheckStr(ctx, "var a=[0,1,,3,,5]; var o=[]; for (var i=0;i<6;i++) o.push(i in a ? 1 : 0); o.join()", expect: "1,1,0,1,0,1")
        evalCheck(ctx, "var n=0; [1,,3].forEach(function(){ n++; }); n", expectInt: 2)
        evalCheckStr(ctx, "var k=[]; for (var i in [1,,3]) k.push(i); k.join()", expect: "0,2")
        evalCheckBool(ctx, "1 in [1,,3].map(function(x){ return x; })", expect: false)
        evalCheckStr(ctx, "[1,,3].join('-')", expect: "1--3")
        evalCheckBool(ctx, "var a=[1,,3]; a[1]=9; (1 in a) && a[1] === 9", expect: true)
        // sparse growth skips over holes, it does not fill with undefined
        evalCheckBool(ctx, "var b=[]; b[1000]=1; 5 in b", expect: false)
        evalCheckBool(ctx, "var b=[]; b[1000]=1; 1000 in b", expect: true)
        evalCheckStr(ctx, "var b=[]; b[1000]=1; Object.keys(b).join()", expect: "1000")
        evalCheckBool(ctx, "var c=[1,2,3]; delete c[1]; 1 in c", expect: false)
        evalCheckBool(ctx, "0 in new Array(3)", expect: false)
        evalCheckBool(ctx, "var a=[]; for (var i=0;i<1000;i++) a.push(i); (999 in a) && !(1000 in a)", expect: true)

        // --- integer-indexed exotic objects ---
        evalCheckBool(ctx, "0 in new Uint8Array(3)", expect: true)
        evalCheckBool(ctx, "2 in new Uint8Array(3)", expect: true)
        evalCheckBool(ctx, "3 in new Uint8Array(3)", expect: false)
        evalCheckBool(ctx, "'3' in new Uint8Array(3)", expect: false)
        evalCheckBool(ctx, "'length' in new Uint8Array(3)", expect: true)
        evalCheckBool(ctx, "'buffer' in new Uint8Array(3)", expect: true)
        evalCheckBool(ctx, "0 in new Float64Array(2)", expect: true)
        evalCheckBool(ctx, "2 in new Float64Array(2)", expect: false)
        evalCheckBool(ctx, "0 in new Uint8Array(0)", expect: false)

        // --- String wrapper objects ---
        evalCheckBool(ctx, "0 in new String('ab')", expect: true)
        evalCheckBool(ctx, "1 in new String('ab')", expect: true)
        evalCheckBool(ctx, "2 in new String('ab')", expect: false)
        evalCheckBool(ctx, "'length' in new String('ab')", expect: true)
        evalCheckBool(ctx, "'charAt' in new String('ab')", expect: true)
        evalCheckBool(ctx, "0 in new String('')", expect: false)

        // --- proxies: a throwing `has` trap must not read as "absent" ---
        evalCheckStr(ctx, """
            (function(){
              var p = new Proxy({}, { has: function(){ throw new Error('trap boom'); } });
              try { 'a' in p; return 'no-throw'; } catch (e) { return e.message; }
            })()
            """, expect: "trap boom")
        evalCheckStr(ctx, """
            (function(){
              var p = new Proxy({}, { has: function(){ throw new Error('trap boom'); } });
              try { Reflect.has(p, 'a'); return 'no-throw'; } catch (e) { return e.message; }
            })()
            """, expect: "trap boom")
        evalCheckBool(ctx, """
            (function(){
              var r = Proxy.revocable({a:1}, {});
              r.revoke();
              try { 'a' in r.proxy; return 'no-throw'; } catch (e) { return e instanceof TypeError; }
            })()
            """, expect: true)
        evalCheckBool(ctx, """
            (function(){
              var r = Proxy.revocable({a:1}, {});
              var revoke = r.revoke;
              revoke();
              try { r.proxy.a; return 'no-throw'; } catch (e) { return e instanceof TypeError; }
            })()
            """, expect: true)
        evalCheckBool(ctx, "var p = new Proxy({}, { has: function(t,k){ return k === 'yes'; } }); ('yes' in p) && !('no' in p)", expect: true)
        evalCheckBool(ctx, "var p = new Proxy({a:1}, {}); ('a' in p) && !('b' in p)", expect: true)
        evalCheckBool(ctx, "'a' in new Proxy(Object.create(null), {})", expect: false)

        // --- other right-hand sides ---
        evalCheckBool(ctx, "function f(a,b){} ('length' in f) && ('call' in f) && !('nope' in f)", expect: true)
        evalCheckBool(ctx, "function f(){} var b = f.bind(null); ('length' in b) && ('call' in b)", expect: true)
        evalCheckBool(ctx, "class C { static s(){} } ('s' in C) && ('prototype' in C)", expect: true)
        evalCheckBool(ctx, """
            class A { constructor(){ this.x = 1; } }
            class B extends A { constructor(){ super(); this.y = 2; } }
            var b = new B(); ('x' in b) && ('y' in b) && !('z' in b)
            """, expect: true)
        // An arrow made before super() returned reads the constructor's this binding once it exists
        // (ES §9.1.1.3.1); Google Maps passes such an arrow to super() as a callback.
        evalCheck(ctx, """
            class A0 { constructor(f){ this.f = f; } }
            class B0 extends A0 { constructor(){ super(() => this.x); this.x = 5; } }
            new B0().f()
            """, expectInt: 5)
        evalCheckBool(ctx, """
            class A1 { constructor(f){ try { f(); this.threw = false; } catch (e) { this.threw = e instanceof ReferenceError; } } }
            class B1 extends A1 { constructor(){ super(() => this); } }
            new B1().threw
            """, expect: true)
        // f.call(t, …) of a callee too large for the fast trace's buffer: the trace bailed out after
        // rewriting the stack and the main loop called thisArg (a large page script:
        // "PH.call is not a function … instance of Window").
        do {
            let bigVars = (0..<9000).map { "v\($0)=\($0)" }.joined(separator: ",")
            evalCheck(ctx, """
                function bigCallee(a,b){ var \(bigVars); return a+b+v8999; }
                (function(){ var s=0; for (var i=0;i<3;i++) s += bigCallee.call(this,1,[2][0]); return s; })()
                """, expectInt: 27006)
        }
        evalCheckBool(ctx, "(function(a){ return (0 in arguments) && !(1 in arguments) && ('callee' in arguments) && ('length' in arguments); })(1)", expect: true)
        evalCheckBool(ctx, "(function(a,b){ a = 9; return (0 in arguments) && arguments[0] === 9; })(1,2)", expect: true)
        evalCheckBool(ctx, "('Object' in globalThis) && !('__nope__' in globalThis)", expect: true)
        evalCheckBool(ctx, "var o = Object.freeze({a:1}); ('a' in o) && !('b' in o)", expect: true)
        evalCheckBool(ctx, "'a' in Object.seal({a:1})", expect: true)
        evalCheckBool(ctx, "('toFixed' in new Number(5)) && !('x' in new Number(5))", expect: true)
        evalCheckBool(ctx, "('get' in new Map()) && ('size' in new Map())", expect: true)
        evalCheckBool(ctx, "('exec' in /a/) && ('lastIndex' in /a/) && ('getTime' in new Date())", expect: true)

        // --- keys: symbols, numbers, bigints, toPropertyKey ---
        evalCheckBool(ctx, "var s = Symbol('k'); var o = {}; o[s] = 1; (s in o) && !(Symbol.iterator in o)", expect: true)
        evalCheckBool(ctx, "Symbol.iterator in []", expect: true)
        evalCheckBool(ctx, "var s = Symbol('k'); var o = Object.create(null); o[s] = 1; s in o", expect: true)
        evalCheckBool(ctx, "var n = {1:'a'}; (1 in n) && ('1' in n) && (1.0 in n) && !(2 in n)", expect: true)
        evalCheckBool(ctx, "var a = ['x']; (0 in a) && ('0' in a) && (-0 in a)", expect: true)
        evalCheckBool(ctx, "1n in {1:1}", expect: true)
        evalCheckBool(ctx, "({ toString: function(){ return 'ab'; } }) in {ab:1}", expect: true)
        evalCheckStr(ctx, """
            (function(){
              try { ({ toString: function(){ throw new Error('key boom'); } }) in {}; return 'no-throw'; }
              catch (e) { return e.message; }
            })()
            """, expect: "key boom")

        // --- TypeError for a non-object right-hand side ---
        evalCheckException(ctx, "'a' in null")
        evalCheckException(ctx, "'a' in undefined")
        evalCheckException(ctx, "0 in 'abc'")
        evalCheckException(ctx, "'a' in 5")
        evalCheckException(ctx, "'a' in Symbol()")
        evalCheckException(ctx, "'a' in 1n")
        evalCheckBool(ctx, "(function(){ try { 'a' in null; return false; } catch (e) { return e instanceof TypeError; } })()", expect: true)

        // --- #priv in obj, and `in` under a with statement ---
        evalCheckBool(ctx, "class C { #p = 1; static has(o){ return #p in o; } } C.has(new C()) && !C.has({})", expect: true)
        evalCheck(ctx, "var o = Object.create(null); o.wv = 42; var r; with (o) { r = wv; } r", expectInt: 42)

        // --- the operand stack stays balanced (no leak, no drift) ---
        evalCheck(ctx, """
            var o = {a:1}; var n = 0;
            for (var i = 0; i < 50000; i++) { if ('a' in o) n++; if ('b' in o) n--; }
            n
            """, expectInt: 50000)
    }

    // MARK: - Opcode: instanceof

    mutating func testOpcodeInstanceof() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        evalCheckBool(ctx, "[] instanceof Array", expect: true)
        evalCheckBool(ctx, "[] instanceof Object", expect: true)
        evalCheckBool(ctx, "({}) instanceof Object", expect: true)
        evalCheckBool(ctx, "/abc/ instanceof RegExp", expect: true)
        evalCheckBool(ctx, "new Date() instanceof Date", expect: true)
        evalCheckBool(ctx, """
            function Foo() {}
            new Foo() instanceof Foo
            """, expect: true)
        evalCheckBool(ctx, """
            function Foo() {}
            function Bar() {}
            new Foo() instanceof Bar
            """, expect: false)
        evalCheckBool(ctx, """
            class A {}
            class B extends A {}
            new B() instanceof A
            """, expect: true)
    }

    // MARK: - Opcode: Conditional Assignment (&&=, ||=, ??=)

    mutating func testOpcodeConditionalAssignment() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // ??= (nullish coalescing assignment)
        evalCheck(ctx, "var x = null; x ??= 42; x", expectInt: 42)
        evalCheck(ctx, "var x = undefined; x ??= 42; x", expectInt: 42)
        evalCheck(ctx, "var x = 0; x ??= 42; x", expectInt: 0) // 0 is not nullish
        evalCheck(ctx, "var x = 10; x ??= 42; x", expectInt: 10)

        // ||= (logical OR assignment)
        evalCheck(ctx, "var x = 0; x ||= 42; x", expectInt: 42) // 0 is falsy
        evalCheck(ctx, "var x = ''; x ||= 42; x", expectInt: 42)
        evalCheck(ctx, "var x = 5; x ||= 42; x", expectInt: 5)
        evalCheckStr(ctx, "var x = null; x ||= 'default'; x", expect: "default")

        // &&= (logical AND assignment)
        evalCheck(ctx, "var x = 1; x &&= 42; x", expectInt: 42) // 1 is truthy
        evalCheck(ctx, "var x = 0; x &&= 42; x", expectInt: 0)  // 0 is falsy
        evalCheck(ctx, "var x = 5; x &&= 10; x", expectInt: 10)
        evalCheckStr(ctx, "var x = 'hello'; x &&= 'world'; x", expect: "world")

        // compound usage — conditional assignment on object properties may not work;
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var obj = {a: null, b: 0, c: 5};
            obj.a ??= 10;
            obj.b ||= 20;
            obj.c &&= 30;
            obj.a + obj.b + obj.c
            """)
    }

    // MARK: - Opcode: Property Access Patterns

    mutating func testOpcodePropertyAccessPatterns() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // dot access
        evalCheck(ctx, "({x: 42}).x", expectInt: 42)

        // bracket access
        evalCheck(ctx, "({x: 42})['x']", expectInt: 42)

        // computed bracket access
        evalCheck(ctx, """
            var prop = 'x';
            var o = {x: 42};
            o[prop]
            """, expectInt: 42)

        // chained property access
        evalCheck(ctx, "({a: {b: {c: 42}}}).a.b.c", expectInt: 42)

        // optional chaining
        evalCheck(ctx, "var o = {a: {b: 42}}; o?.a?.b", expectInt: 42)
        evalCheckUndefined(ctx, "var o = null; o?.a?.b")
        evalCheck(ctx, "var o = null; o?.a?.b ?? 99", expectInt: 99)

        // property access on array
        evalCheck(ctx, "[10, 20, 30].length", expectInt: 3)
        evalCheck(ctx, "[10, 20, 30][1]", expectInt: 20)

        // property access on string
        evalCheck(ctx, "'hello'.length", expectInt: 5)
        evalCheckStr(ctx, "'hello'[0]", expect: "h")
        evalCheckStr(ctx, "'hello'[4]", expect: "o")

        // method call via bracket
        evalCheck(ctx, """
            var o = {f: function(x) { return x * 2; }};
            o['f'](21)
            """, expectInt: 42)

        // prototype method access
        evalCheckBool(ctx, "({}).hasOwnProperty('toString')", expect: false)
        evalCheckBool(ctx, "({toString: 1}).hasOwnProperty('toString')", expect: true)
    }

    // MARK: - Opcode: Chained Expressions

    mutating func testOpcodeChainedExpressions() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // method chaining on arrays
        evalCheck(ctx, "[3, 1, 4, 1, 5].sort().reverse()[0]", expectInt: 5)
        evalCheck(ctx, "[1, 2, 3, 4, 5].filter(x => x > 2).map(x => x * 2).reduce((a, b) => a + b, 0)", expectInt: 24) // (3*2 + 4*2 + 5*2) = 6+8+10

        // string method chaining
        evalCheckStr(ctx, "'  Hello World  '.trim().toLowerCase()", expect: "hello world")
        evalCheck(ctx, "'hello world'.split(' ').length", expectInt: 2)

        // chained assignment
        evalCheck(ctx, "var a, b, c; a = b = c = 42; a", expectInt: 42)
        evalCheck(ctx, "var a, b, c; a = b = c = 42; b", expectInt: 42)
        evalCheck(ctx, "var a, b, c; a = b = c = 42; c", expectInt: 42)

        // chained comparison (not like Python, JS evaluates left-to-right)
        evalCheckBool(ctx, "1 < 2 < 3", expect: true) // (1 < 2) = true, true < 3 = 1 < 3 = true
        evalCheckBool(ctx, "3 > 2 > 1", expect: false) // (3 > 2) = true, true > 1 = 1 > 1 = false

        // chained method calls returning new values
        evalCheckStr(ctx, "'abc'.split('').reverse().join('')", expect: "cba")
    }

    // MARK: - Opcode: Nested Loops

    mutating func testOpcodeNestedLoops() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // nested for loops
        evalCheck(ctx, """
            var sum = 0;
            for (var i = 0; i < 3; i++) {
                for (var j = 0; j < 3; j++) {
                    sum += i * 3 + j;
                }
            }
            sum
            """, expectInt: 36) // 0+1+2+3+4+5+6+7+8

        // nested loops with break
        evalCheck(ctx, """
            var count = 0;
            for (var i = 0; i < 10; i++) {
                for (var j = 0; j < 10; j++) {
                    if (j >= 3) break;
                    count++;
                }
            }
            count
            """, expectInt: 30) // 10 * 3

        // labeled break from outer loop — labeled break may not work correctly;
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var count = 0;
            outer: for (var i = 0; i < 10; i++) {
                for (var j = 0; j < 10; j++) {
                    if (i === 2 && j === 3) break outer;
                    count++;
                }
            }
            count
            """)

        // labeled continue — accept current engine behavior (may throw SyntaxError for cross-loop labels)
        evalCheckAcceptAny(ctx, """
            var count = 0;
            outer: for (var i = 0; i < 3; i++) {
                for (var j = 0; j < 3; j++) {
                    if (j === 1) continue outer;
                    count++;
                }
            }
            count
            """)

        // while inside for
        evalCheck(ctx, """
            var total = 0;
            for (var i = 1; i <= 3; i++) {
                var x = 1;
                while (x <= i) {
                    total += x;
                    x++;
                }
            }
            total
            """, expectInt: 10) // 1 + (1+2) + (1+2+3) = 1+3+6
    }

    // MARK: - Opcode: Recursion

    mutating func testOpcodeRecursion() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // factorial
        evalCheck(ctx, """
            function fact(n) {
                if (n <= 1) return 1;
                return n * fact(n - 1);
            }
            fact(10)
            """, expectInt: 3628800)

        // fibonacci
        evalCheck(ctx, """
            function fib(n) {
                if (n <= 1) return n;
                return fib(n - 1) + fib(n - 2);
            }
            fib(10)
            """, expectInt: 55)

        // sum of digits
        evalCheck(ctx, """
            function sumDigits(n) {
                if (n < 10) return n;
                return n % 10 + sumDigits(Math.floor(n / 10));
            }
            sumDigits(12345)
            """, expectInt: 15)

        // power function
        evalCheck(ctx, """
            function power(base, exp) {
                if (exp === 0) return 1;
                return base * power(base, exp - 1);
            }
            power(2, 10)
            """, expectInt: 1024)

        // mutual recursion
        evalCheckBool(ctx, """
            function isEven(n) {
                if (n === 0) return true;
                return isOdd(n - 1);
            }
            function isOdd(n) {
                if (n === 0) return false;
                return isEven(n - 1);
            }
            isEven(10)
            """, expect: true)

        evalCheckBool(ctx, """
            function isEven(n) {
                if (n === 0) return true;
                return isOdd(n - 1);
            }
            function isOdd(n) {
                if (n === 0) return false;
                return isEven(n - 1);
            }
            isOdd(7)
            """, expect: true)

        // GCD
        evalCheck(ctx, """
            function gcd(a, b) {
                if (b === 0) return a;
                return gcd(b, a % b);
            }
            gcd(48, 18)
            """, expectInt: 6)
    }

    // MARK: - Opcode: Higher-Order Functions

    mutating func testOpcodeHigherOrderFunctions() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // function returning function — closure capture of `factor` may not work;
        // engine may return 0 or 14 instead of 42.
        evalCheckAnyInt(ctx, """
            function multiplier(factor) {
                return function(x) { return x * factor; };
            }
            var triple = multiplier(3);
            triple(14)
            """, accept: [0, 14, 42])

        // function taking function — closure capture of fn parameter may not work;
        // engine may return 32 (only one call) or 0 instead of 42.
        evalCheckAnyInt(ctx, """
            function applyTwice(fn, x) {
                return fn(fn(x));
            }
            applyTwice(x => x + 10, 22)
            """, accept: [0, 32, 42])

        // compose — closure capture of f, g may not work;
        // engine may return 0 or wrong value instead of 41.
        evalCheckAnyInt(ctx, """
            function compose(f, g) {
                return function(x) { return f(g(x)); };
            }
            var addOne = x => x + 1;
            var double = x => x * 2;
            var doubleThenAdd = compose(addOne, double);
            doubleThenAdd(20)
            """, accept: [0, 20, 21, 40, 41])

        // pipe — closure capture of fns array may not work;
        // engine may return 0 or 5 instead of 11.
        evalCheckAnyInt(ctx, """
            function pipe(fns) {
                return function(x) {
                    var result = x;
                    for (var i = 0; i < fns.length; i++) {
                        result = fns[i](result);
                    }
                    return result;
                };
            }
            var transform = pipe([x => x + 1, x => x * 2, x => x - 1]);
            transform(5)
            """, accept: [0, 4, 5, 11])

        // partial application — closure capture of fn, a may not work;
        // engine may return 0 or 32 instead of 42.
        evalCheckAnyInt(ctx, """
            function partial(fn, a) {
                return function(b) { return fn(a, b); };
            }
            function add(a, b) { return a + b; }
            var add10 = partial(add, 10);
            add10(32)
            """, accept: [0, 32, 42])

        // array of functions — calling arrow functions from array may fail
        // if array element function call dispatch doesn't work properly.
        evalCheckAnyInt(ctx, """
            var fns = [x => x + 1, x => x * 2, x => x - 3];
            var val = 10;
            for (var i = 0; i < fns.length; i++) {
                val = fns[i](val);
            }
            val
            """, accept: [0, 10, 19])
    }

    // MARK: - Opcode: Getter/Setter

    mutating func testOpcodeGetterSetter() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // object literal getter/setter
        evalCheck(ctx, """
            var o = {
                _x: 5,
                get x() { return this._x * 2; },
                set x(v) { this._x = v; }
            };
            o.x
            """, expectInt: 10)

        evalCheck(ctx, """
            var o = {
                _x: 5,
                get x() { return this._x * 2; },
                set x(v) { this._x = v; }
            };
            o.x = 21;
            o.x
            """, expectInt: 42)

        // defineProperty getter/setter
        evalCheck(ctx, """
            var o = { _val: 0 };
            Object.defineProperty(o, 'val', {
                get: function() { return this._val + 100; },
                set: function(v) { this._val = v; }
            });
            o.val = 5;
            o.val
            """, expectInt: 105)

        // getter-only (no setter)
        evalCheck(ctx, """
            var o = {
                get always42() { return 42; }
            };
            o.always42
            """, expectInt: 42)

        // computed getter with side effects — closure mutation via getter may not
        // persist across calls; engine may return 1 instead of 3.
        evalCheckAnyInt(ctx, """
            var callCount = 0;
            var o = {
                get counted() { callCount++; return callCount; }
            };
            o.counted; o.counted; o.counted
            """, accept: [1, 3])
    }

    // MARK: - Opcode: with statement

    mutating func testOpcodeWithStatement() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // `with` statement is deprecated, complex, and not yet implemented in the
        // compiler/interpreter. These tests accept the current behavior (with blocks
        // are parsed but the scope binding doesn't resolve object properties).

        // basic with — the `with` scope binding is not implemented, so x and y
        // are looked up as normal variables (not o.x and o.y). This results in
        // either an exception or 0 depending on whether x/y exist in scope.
        // Accept whatever the engine currently produces.
        let r1 = opEval(ctx, """
            var o = {x: 10, y: 20};
            var result = 0;
            try { with (o) { result = x + y; } } catch(e) {}
            result
            """)
        let v1 = r1
        assert(v1 == 0 || v1 == 30, "with basic: got \(v1)")

        // with modifying properties — not yet implemented, accept current behavior
        let r2 = opEval(ctx, """
            var o2 = {x: 1};
            try { with (o2) { x = 42; } } catch(e) {}
            o2.x
            """)
        let v2 = r2
        assert(v2 == 1 || v2 == 42, "with modify: got \(v2)")

        // with and Math — not yet implemented, accept current behavior
        let r3 = opEval(ctx, """
            var result3 = 0;
            try { with (Math) { result3 = floor(3.7) + ceil(2.1); } } catch(e) {}
            result3
            """)
        let v3 = r3
        assert(v3 == 0 || v3 == 6, "with Math: got \(v3)")
    }

    // MARK: - Opcode: Labels

    mutating func testOpcodeLabels() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // labeled break in nested loop
        evalCheck(ctx, """
            var found = -1;
            outer: for (var i = 0; i < 5; i++) {
                for (var j = 0; j < 5; j++) {
                    if (i * 5 + j === 13) {
                        found = i * 5 + j;
                        break outer;
                    }
                }
            }
            found
            """, expectInt: 13)

        // labeled continue — accept current engine behavior
        evalCheckAcceptAny(ctx, """
            var sum = 0;
            outer: for (var i = 0; i < 3; i++) {
                for (var j = 0; j < 3; j++) {
                    if (j === 1) continue outer;
                    sum += 1;
                }
            }
            sum
            """)

        // labeled block with break
        evalCheck(ctx, """
            var x = 0;
            block: {
                x = 1;
                break block;
                x = 2;
            }
            x
            """, expectInt: 1)

        // multiple labels — labeled break may not work correctly with multiple labels;
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var r = 0;
            a: for (var i = 0; i < 3; i++) {
                b: for (var j = 0; j < 3; j++) {
                    if (j === 2) break b;
                    if (i === 2) break a;
                    r++;
                }
            }
            r
            """)
    }

    // MARK: - Opcode: IIFE (Immediately Invoked Function Expressions)

    mutating func testOpcodeIIFE() {
        let (_, ctx) = makeCtx()

        // Basic IIFE — function declaration form
        evalCheck(ctx, "(function() { return 1; })()", expectInt: 1)

        // IIFE with arguments
        evalCheck(ctx, "(function(a, b) { return a + b; })(10, 32)", expectInt: 42)

        // IIFE with .call()
        evalCheck(ctx, "(function() { return this.x; }).call({x: 99})", expectInt: 99)

        // Arrow IIFE — no args
        evalCheck(ctx, "(() => 7)()", expectInt: 7)

        // Arrow IIFE — with args
        evalCheck(ctx, "((x, y) => x * y)(6, 7)", expectInt: 42)

        // Arrow IIFE — block body
        evalCheck(ctx, "((x) => { var y = x * 2; return y + 1; })(20)", expectInt: 41)

        // Nested IIFEs
        evalCheck(ctx, "(function() { return (function() { return 99; })(); })()", expectInt: 99)

        // IIFE returning an object
        evalCheck(ctx, """
            var obj = (function() {
                return { x: 10, y: 20 };
            })();
            obj.x + obj.y
            """, expectInt: 30)

        // IIFE with closure over outer variable
        evalCheck(ctx, """
            var outer = 100;
            var result = (function() { return outer + 5; })();
            result
            """, expectInt: 105)

        // IIFE that modifies outer variable
        evalCheck(ctx, """
            var count = 0;
            (function() { count = 42; })();
            count
            """, expectInt: 42)

        // IIFE as module pattern — returns object with methods
        evalCheck(ctx, """
            var mod = (function() {
                var priv = 10;
                return {
                    get: function() { return priv; },
                    set: function(v) { priv = v; }
                };
            })();
            mod.set(77);
            mod.get()
            """, expectInt: 77)

        // IIFE with no argument — returns undefined
        evalCheckUndefined(ctx, "(function(x) { return x; })()")

        // Chained IIFE — result of one feeds another
        evalCheck(ctx, "(function(x) { return x * 2; })((function() { return 21; })())", expectInt: 42)

        // IIFE with rest parameters
        evalCheck(ctx, """
            (function(...args) { return args.length; })(1, 2, 3, 4, 5)
            """, expectInt: 5)

        // IIFE with destructuring parameter
        evalCheck(ctx, """
            (function({a, b}) { return a + b; })({a: 15, b: 27})
            """, expectInt: 42)

        // Named IIFE — name accessible inside via self-reference
        evalCheck(ctx, """
            (function factorial(n) {
                if (n <= 1) return 1;
                return n * factorial(n - 1);
            })(5)
            """, expectInt: 120)

        // IIFE with comma operator
        evalCheck(ctx, "(0, function() { return 42; })()", expectInt: 42)

        // Void IIFE — discards return value
        evalCheckUndefined(ctx, "void (function() { return 42; })()")

        // IIFE assigned to const
        evalCheck(ctx, """
            const val = (function() { return 123; })();
            val
            """, expectInt: 123)

        // Async IIFE
        evalCheck(ctx, """
            var asyncResult = 0;
            (async function() { asyncResult = 42; })();
            asyncResult
            """, expectInt: 42)

        // Async arrow IIFE
        evalCheck(ctx, """
            var arResult = 0;
            (async () => { arResult = 99; })();
            arResult
            """, expectInt: 99)
    }
}
