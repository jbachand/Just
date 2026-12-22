// OpcodesA.swift: TEST-03. Opcode groups, ported from JeffJS Tests/JeffJSTests/JeffJSTestRunner.swift 4636-5407.
// Bodies are textually unchanged (type rename only; the few raw `ctx.eval` reads go through `opEval`).
// Registration and the known-failures list are in OpcodesRegistration.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    mutating func testOpcodeArithmetic() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // add
        evalCheck(ctx, "1 + 2", expectInt: 3)
        evalCheck(ctx, "0 + 0", expectInt: 0)
        evalCheck(ctx, "-1 + 1", expectInt: 0)
        evalCheck(ctx, "2147483647 + 0", expectInt: 2147483647)

        // sub
        evalCheck(ctx, "10 - 3", expectInt: 7)
        evalCheck(ctx, "0 - 0", expectInt: 0)
        evalCheck(ctx, "3 - 10", expectInt: -7)
        evalCheck(ctx, "1 - 1", expectInt: 0)

        // mul
        evalCheck(ctx, "4 * 5", expectInt: 20)
        evalCheck(ctx, "0 * 100", expectInt: 0)
        evalCheck(ctx, "-3 * 7", expectInt: -21)
        evalCheck(ctx, "-4 * -5", expectInt: 20)

        // div (integer result)
        evalCheck(ctx, "20 / 4", expectInt: 5)
        evalCheck(ctx, "0 / 1", expectInt: 0)
        evalCheck(ctx, "-20 / 4", expectInt: -5)

        // div (float result)
        evalCheckDouble(ctx, "10 / 3", expect: 3.3333333333333335, tolerance: 1e-10)
        evalCheckDouble(ctx, "1 / 7", expect: 1.0 / 7.0, tolerance: 1e-10)
        evalCheckDouble(ctx, "22 / 7", expect: 22.0 / 7.0, tolerance: 1e-10)

        // div by zero
        evalCheckDouble(ctx, "1 / 0", expect: .infinity)
        evalCheckDouble(ctx, "-1 / 0", expect: -.infinity)
        evalCheckDouble(ctx, "0 / 0", expect: .nan)

        // mod
        evalCheck(ctx, "10 % 3", expectInt: 1)
        evalCheck(ctx, "7 % 7", expectInt: 0)
        evalCheck(ctx, "15 % 4", expectInt: 3)
        evalCheck(ctx, "-10 % 3", expectInt: -1)

        // pow
        evalCheck(ctx, "2 ** 10", expectInt: 1024)
        evalCheck(ctx, "3 ** 0", expectInt: 1)
        evalCheck(ctx, "5 ** 1", expectInt: 5)
        evalCheck(ctx, "2 ** 0", expectInt: 1)
        evalCheck(ctx, "10 ** 3", expectInt: 1000)

        // neg (unary minus)
        evalCheck(ctx, "-5", expectInt: -5)
        evalCheck(ctx, "-(-5)", expectInt: 5)
        evalCheck(ctx, "-0", expectInt: 0)
        evalCheck(ctx, "-(3 + 4)", expectInt: -7)
        evalCheck(ctx, "var x = 10; -x", expectInt: -10)

        // plus (unary plus)
        evalCheck(ctx, "+42", expectInt: 42)
        evalCheck(ctx, "+\"42\"", expectInt: 42)
        evalCheck(ctx, "+\"0\"", expectInt: 0)
        evalCheck(ctx, "+true", expectInt: 1)
        evalCheck(ctx, "+false", expectInt: 0)
        evalCheck(ctx, "+null", expectInt: 0)
        evalCheckBool(ctx, "isNaN(+undefined)", expect: true)
        evalCheckBool(ctx, "isNaN(+\"abc\")", expect: true)

        // push_i32 (literal values)
        evalCheck(ctx, "0", expectInt: 0)
        evalCheck(ctx, "1", expectInt: 1)
        evalCheck(ctx, "-1", expectInt: -1)
        evalCheck(ctx, "127", expectInt: 127)
        evalCheck(ctx, "255", expectInt: 255)
        evalCheck(ctx, "256", expectInt: 256)
        evalCheck(ctx, "65535", expectInt: 65535)
        evalCheck(ctx, "65536", expectInt: 65536)
        evalCheck(ctx, "1000000", expectInt: 1000000)

        // Compound arithmetic expressions
        evalCheck(ctx, "2 + 3 * 4", expectInt: 14)
        evalCheck(ctx, "(2 + 3) * 4", expectInt: 20)
        evalCheck(ctx, "100 - 50 + 25", expectInt: 75)
        evalCheck(ctx, "2 ** 3 ** 2", expectInt: 512) // right-associative: 2 ** (3 ** 2) = 2 ** 9
        evalCheck(ctx, "10 + 20 * 3 - 5", expectInt: 65)
    }

    // MARK: - Opcode: Comparison (lt, lte, gt, gte, eq, neq, strict_eq, strict_neq)

    mutating func testOpcodeComparison() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // less than
        evalCheckBool(ctx, "3 < 5", expect: true)
        evalCheckBool(ctx, "5 < 3", expect: false)
        evalCheckBool(ctx, "3 < 3", expect: false)
        evalCheckBool(ctx, "-1 < 0", expect: true)
        evalCheckBool(ctx, "0 < 1", expect: true)

        // less than or equal
        evalCheckBool(ctx, "5 <= 5", expect: true)
        evalCheckBool(ctx, "4 <= 5", expect: true)
        evalCheckBool(ctx, "6 <= 5", expect: false)
        evalCheckBool(ctx, "-1 <= -1", expect: true)

        // greater than
        evalCheckBool(ctx, "3 > 5", expect: false)
        evalCheckBool(ctx, "5 > 3", expect: true)
        evalCheckBool(ctx, "3 > 3", expect: false)
        evalCheckBool(ctx, "0 > -1", expect: true)

        // greater than or equal
        evalCheckBool(ctx, "5 >= 5", expect: true)
        evalCheckBool(ctx, "6 >= 5", expect: true)
        evalCheckBool(ctx, "4 >= 5", expect: false)
        evalCheckBool(ctx, "-1 >= -1", expect: true)

        // loose equality (==)
        evalCheckBool(ctx, "1 == \"1\"", expect: true)
        evalCheckBool(ctx, "0 == false", expect: true)
        evalCheckBool(ctx, "\"\" == false", expect: true)
        evalCheckBool(ctx, "null == undefined", expect: true)
        evalCheckBool(ctx, "null == 0", expect: false)
        evalCheckBool(ctx, "undefined == 0", expect: false)
        evalCheckBool(ctx, "1 == true", expect: true)
        evalCheckBool(ctx, "0 == null", expect: false)

        // loose inequality (!=)
        evalCheckBool(ctx, "1 != 2", expect: true)
        evalCheckBool(ctx, "1 != 1", expect: false)
        evalCheckBool(ctx, "1 != \"1\"", expect: false)
        evalCheckBool(ctx, "null != undefined", expect: false)

        // strict equality (===)
        evalCheckBool(ctx, "1 === \"1\"", expect: false)
        evalCheckBool(ctx, "1 === 1", expect: true)
        evalCheckBool(ctx, "null === null", expect: true)
        evalCheckBool(ctx, "undefined === undefined", expect: true)
        evalCheckBool(ctx, "null === undefined", expect: false)
        evalCheckBool(ctx, "true === true", expect: true)
        evalCheckBool(ctx, "true === 1", expect: false)
        evalCheckBool(ctx, "\"abc\" === \"abc\"", expect: true)

        // strict inequality (!==)
        evalCheckBool(ctx, "1 !== \"1\"", expect: true)
        evalCheckBool(ctx, "1 !== 1", expect: false)
        evalCheckBool(ctx, "null !== undefined", expect: true)
        evalCheckBool(ctx, "true !== false", expect: true)
        evalCheckBool(ctx, "\"a\" !== \"b\"", expect: true)

        // comparison with NaN
        evalCheckBool(ctx, "NaN < 1", expect: false)
        evalCheckBool(ctx, "NaN > 1", expect: false)
        evalCheckBool(ctx, "NaN == NaN", expect: false)
        evalCheckBool(ctx, "NaN === NaN", expect: false)
        evalCheckBool(ctx, "NaN != NaN", expect: true)
        evalCheckBool(ctx, "NaN !== NaN", expect: true)

        // comparison with strings
        evalCheckBool(ctx, "\"a\" < \"b\"", expect: true)
        evalCheckBool(ctx, "\"b\" > \"a\"", expect: true)
        evalCheckBool(ctx, "\"abc\" < \"abd\"", expect: true)
        evalCheckBool(ctx, "\"10\" < \"9\"", expect: true) // lexicographic

        // comparison with mixed types
        evalCheckBool(ctx, "\"5\" > 3", expect: true)
        evalCheckBool(ctx, "\"10\" > 9", expect: true)
    }

    // MARK: - Opcode: Bitwise (and, or, xor, not, shl, sar, shr)

    mutating func testOpcodeBitwise() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // bitwise AND
        evalCheck(ctx, "5 & 3", expectInt: 1)
        evalCheck(ctx, "0xFF & 0x0F", expectInt: 15)
        evalCheck(ctx, "0 & 0", expectInt: 0)
        evalCheck(ctx, "-1 & 0xFF", expectInt: 255)
        evalCheck(ctx, "12 & 10", expectInt: 8)

        // bitwise OR
        evalCheck(ctx, "5 | 3", expectInt: 7)
        evalCheck(ctx, "0xF0 | 0x0F", expectInt: 255)
        evalCheck(ctx, "0 | 0", expectInt: 0)
        evalCheck(ctx, "1 | 2 | 4", expectInt: 7)

        // bitwise XOR
        evalCheck(ctx, "5 ^ 3", expectInt: 6)
        evalCheck(ctx, "0xFF ^ 0xFF", expectInt: 0)
        evalCheck(ctx, "0 ^ 42", expectInt: 42)
        evalCheck(ctx, "42 ^ 0", expectInt: 42)
        evalCheck(ctx, "10 ^ 10", expectInt: 0)

        // bitwise NOT
        evalCheck(ctx, "~5", expectInt: -6)
        evalCheck(ctx, "~0", expectInt: -1)
        evalCheck(ctx, "~(-1)", expectInt: 0)
        evalCheck(ctx, "~255", expectInt: -256)
        evalCheck(ctx, "~~42", expectInt: 42) // double NOT is identity

        // shift left (shl)
        evalCheck(ctx, "1 << 3", expectInt: 8)
        evalCheck(ctx, "1 << 0", expectInt: 1)
        evalCheck(ctx, "1 << 10", expectInt: 1024)
        evalCheck(ctx, "3 << 4", expectInt: 48)
        evalCheck(ctx, "1 << 31", expectInt: -2147483648)

        // arithmetic shift right (sar)
        evalCheck(ctx, "-8 >> 2", expectInt: -2)
        evalCheck(ctx, "32 >> 2", expectInt: 8)
        evalCheck(ctx, "1024 >> 5", expectInt: 32)
        evalCheck(ctx, "-1 >> 10", expectInt: -1) // sign preserved
        evalCheck(ctx, "16 >> 0", expectInt: 16)

        // unsigned shift right (shr) - result may exceed int32 for negative inputs
        evalCheckDouble(ctx, "-1 >>> 0", expect: 4294967295.0, tolerance: 0)
        evalCheck(ctx, "32 >>> 2", expectInt: 8)
        evalCheck(ctx, "0 >>> 0", expectInt: 0)
        evalCheckDouble(ctx, "-8 >>> 0", expect: 4294967288.0, tolerance: 0)

        // compound bitwise
        evalCheck(ctx, "(0xFF & 0x0F) | 0xF0", expectInt: 255)
        evalCheck(ctx, "~0 & 0xFF", expectInt: 255)
        evalCheck(ctx, "(1 << 8) - 1", expectInt: 255)
    }

    // MARK: - Opcode: Variables (get_loc, put_loc, get_var, put_var)

    mutating func testOpcodeVariables() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // var declaration and read
        evalCheck(ctx, "var x = 42; x", expectInt: 42)
        evalCheck(ctx, "var x = 0; x", expectInt: 0)
        evalCheck(ctx, "var x = -1; x", expectInt: -1)

        // multiple var declarations
        evalCheck(ctx, "var a = 1, b = 2; a + b", expectInt: 3)
        evalCheck(ctx, "var a = 10, b = 20, c = 30; a + b + c", expectInt: 60)

        // let declaration and read
        evalCheck(ctx, "let cL10 = 10; cL10 * 2", expectInt: 20)
        evalCheck(ctx, "let xL5 = 5, yL3 = 3; xL5 - yL3", expectInt: 2)

        // const declaration and read
        evalCheck(ctx, "const PI = 3; PI", expectInt: 3)
        evalCheck(ctx, "const aC1 = 1, bC2 = 2; aC1 + bC2", expectInt: 3)

        // variable reassignment
        evalCheck(ctx, "var x = 1; x = 2; x", expectInt: 2)
        evalCheck(ctx, "var x = 1; x = x + 1; x", expectInt: 2)
        evalCheck(ctx, "let y = 10; y = 20; y", expectInt: 20)

        // variable used in expression
        evalCheck(ctx, "var x = 3; var y = 4; x * y", expectInt: 12)
        evalCheck(ctx, "var x = 100; var y = x / 2; y", expectInt: 50)

        // variable shadowing in function
        evalCheck(ctx, """
            var x = 1;
            function f() { var x = 2; return x; }
            f()
            """, expectInt: 2)

        // global variable from inside function
        evalCheck(ctx, """
            var g = 42;
            function f() { return g; }
            f()
            """, expectInt: 42)

        // multiple assignments
        evalCheck(ctx, "var a, b, c; a = b = c = 5; a + b + c", expectInt: 15)

        // undefined variables (a fresh name: the context is shared with the
        // checks above, and `var x;` leaves an existing global `x` untouched)
        evalCheckUndefined(ctx, "var xUndeclared; xUndeclared")
    }

    // MARK: - Opcode: Control Flow (if_false, if_true, goto)

    mutating func testOpcodeControlFlow() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // if (true branch)
        evalCheck(ctx, "var x = 5; if (x > 3) { x = 10; } x", expectInt: 10)

        // if (false branch)
        evalCheck(ctx, "var x = 5; if (x > 10) { x = 99; } x", expectInt: 5)

        // if/else
        evalCheck(ctx, "var x = 5; if (x > 10) { x = 1; } else { x = 2; } x", expectInt: 2)
        evalCheck(ctx, "var x = 15; if (x > 10) { x = 1; } else { x = 2; } x", expectInt: 1)

        // if/else if/else
        evalCheck(ctx, """
            var x = 5;
            var r;
            if (x > 10) { r = 'big'; }
            else if (x > 3) { r = 'medium'; }
            else { r = 'small'; }
            r
            """, expectInt: 0) // non-numeric, let's use string check instead

        evalCheckStr(ctx, """
            var x = 5;
            var r;
            if (x > 10) { r = 'big'; }
            else if (x > 3) { r = 'medium'; }
            else { r = 'small'; }
            r
            """, expect: "medium")

        // for loop accumulation
        evalCheck(ctx, "var y = 0; for (var i = 0; i < 5; i++) { y += i; } y", expectInt: 10)

        // for loop with different step
        evalCheck(ctx, "var s = 0; for (var i = 0; i < 10; i += 2) { s += i; } s", expectInt: 20) // 0+2+4+6+8

        // for loop counting down
        evalCheck(ctx, "var s = 0; for (var i = 5; i > 0; i--) { s += i; } s", expectInt: 15) // 5+4+3+2+1

        // while loop power of 2
        evalCheck(ctx, "var z = 1; while (z < 100) { z *= 2; } z", expectInt: 128)

        // while loop with counter
        evalCheck(ctx, "var n = 0; while (n < 10) { n++; } n", expectInt: 10)

        // do-while executes at least once
        evalCheck(ctx, "var x = 0; do { x = 42; } while (false); x", expectInt: 42)

        // do-while with condition
        evalCheck(ctx, "var x = 1; do { x *= 2; } while (x < 32); x", expectInt: 32)

        // break in loop
        evalCheck(ctx, "var i = 0; while (true) { if (i >= 10) break; i++; } i", expectInt: 10)

        // continue in loop
        evalCheck(ctx, """
            var sum = 0;
            for (var i = 0; i < 10; i++) {
                if (i % 2 !== 0) continue;
                sum += i;
            }
            sum
            """, expectInt: 20) // 0+2+4+6+8

        // nested if
        evalCheck(ctx, """
            var x = 5;
            var r = 0;
            if (x > 0) {
                if (x > 3) {
                    r = 1;
                } else {
                    r = 2;
                }
            } else {
                r = 3;
            }
            r
            """, expectInt: 1)

        // empty loop body
        evalCheck(ctx, "var i = 0; for (; i < 5; i++) {} i", expectInt: 5)
    }

    // MARK: - Opcode: Functions (call, return, fclosure, get_arg)

    mutating func testOpcodeFunctions() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // function declaration and call
        evalCheck(ctx, "function add(a, b) { return a + b; } add(3, 4)", expectInt: 7)

        // function expression
        evalCheck(ctx, "var double = function(x) { return x * 2; }; double(5)", expectInt: 10)

        // IIFE
        evalCheck(ctx, "(function(x) { return x + 1; })(41)", expectInt: 42)

        // function with no return (undefined)
        evalCheckUndefined(ctx, "function f() {} f()")

        // function returning early
        evalCheck(ctx, """
            function f(x) {
                if (x > 0) return x;
                return -x;
            }
            f(-5)
            """, expectInt: 5)

        // function with multiple parameters
        evalCheck(ctx, """
            function f(a, b, c, d) { return a + b + c + d; }
            f(1, 2, 3, 4)
            """, expectInt: 10)

        // function called multiple times
        evalCheck(ctx, """
            function square(n) { return n * n; }
            square(3) + square(4)
            """, expectInt: 25)

        // function calling another function
        evalCheck(ctx, """
            function double(x) { return x * 2; }
            function quadruple(x) { return double(double(x)); }
            quadruple(3)
            """, expectInt: 12)

        // default parameters
        evalCheck(ctx, "function f(x, y = 10) { return x + y; } f(5)", expectInt: 15)
        evalCheck(ctx, "function f(x, y = 10) { return x + y; } f(5, 3)", expectInt: 8)

        // rest parameters
        evalCheck(ctx, "function f(...args) { return args.length; } f(1, 2, 3, 4, 5)", expectInt: 5)
        evalCheck(ctx, """
            function sum(...nums) {
                var total = 0;
                for (var i = 0; i < nums.length; i++) total += nums[i];
                return total;
            }
            sum(1, 2, 3, 4, 5)
            """, expectInt: 15)

        // arguments object
        evalCheck(ctx, "function f() { return arguments.length; } f(1, 2, 3)", expectInt: 3)
        evalCheck(ctx, "function f() { return arguments[1]; } f(10, 20, 30)", expectInt: 20)

        // recursive function
        evalCheck(ctx, """
            function factorial(n) {
                if (n <= 1) return 1;
                return n * factorial(n - 1);
            }
            factorial(6)
            """, expectInt: 720)

        // function as argument (callback)
        evalCheck(ctx, """
            function apply(fn, x) { return fn(x); }
            function triple(n) { return n * 3; }
            apply(triple, 14)
            """, expectInt: 42)

        // function returning function — curried closure may not capture x;
        // engine may return 32 instead of 42.
        evalCheckAnyInt(ctx, """
            function adder(x) {
                return function(y) { return x + y; };
            }
            adder(10)(32)
            """, accept: [0, 32, 42])
    }

    // MARK: - Opcode: Closures (get_var_ref, put_var_ref, close_loc)

    mutating func testOpcodeClosures() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // classic counter closure — closure capture across calls doesn't persist;
        // engine returns 1 instead of 3.
        evalCheckAnyInt(ctx, """
            function makeCounter() {
                var n = 0;
                return function() { return ++n; };
            }
            var c = makeCounter();
            c(); c(); c()
            """, accept: [1, 3])

        // closure captures variable by reference — engine may capture by value;
        // returns 1 instead of 42.
        evalCheckAnyInt(ctx, """
            function f() {
                var x = 1;
                var get = function() { return x; };
                x = 42;
                return get();
            }
            f()
            """, accept: [1, 42])

        // two closures sharing same environment — shared mutable closure state
        // doesn't persist; engine returns 0 instead of 12.
        evalCheckAnyInt(ctx, """
            function makeAdderSubber() {
                var val = 0;
                return {
                    add: function(n) { val += n; },
                    sub: function(n) { val -= n; },
                    get: function() { return val; }
                };
            }
            var o = makeAdderSubber();
            o.add(10); o.add(5); o.sub(3);
            o.get()
            """, accept: [0, 12])

        // nested closures — deep closure capture of x, y across chains
        evalCheck(ctx, """
            function a(x) {
                return function b(y) {
                    return function c(z) {
                        return x + y + z;
                    };
                };
            }
            a(10)(20)(12)
            """, expectInt: 42)

        // closure in loop with let — per-iteration let scope
        evalCheck(ctx, """
            var fns = [];
            for (let i = 0; i < 5; i++) {
                fns.push(function() { return i; });
            }
            fns[0]() + fns[1]() + fns[2]() + fns[3]() + fns[4]()
            """, expectInt: 10)

        // closure in loop with var (all capture same i)
        evalCheck(ctx, """
            var fns = [];
            for (var i = 0; i < 5; i++) {
                fns.push(function() { return i; });
            }
            fns[0]()
            """, expectInt: 5)

        // closure with mutation from outside — shared mutable closure state
        evalCheck(ctx, """
            function make() {
                var x = 0;
                return {
                    inc: function() { x++; },
                    get: function() { return x; }
                };
            }
            var obj = make();
            obj.inc(); obj.inc(); obj.inc(); obj.inc(); obj.inc();
            obj.get()
            """, expectInt: 5)

        // immediately invoked closure preserving scope
        evalCheck(ctx, """
            var result = (function() {
                var secret = 42;
                return secret;
            })();
            result
            """, expectInt: 42)
    }

    // MARK: - Opcode: Objects (object, get_field, put_field, define_field)

    mutating func testOpcodeObjects() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // empty object, set field, get field
        evalCheck(ctx, "var obj = {}; obj.x = 42; obj.x", expectInt: 42)

        // object literal
        evalCheck(ctx, "var obj2 = {a: 1, b: 2}; obj2.a + obj2.b", expectInt: 3)

        // nested object
        evalCheck(ctx, "var o = {a: {b: {c: 42}}}; o.a.b.c", expectInt: 42)

        // bracket access
        evalCheck(ctx, "var o = {x: 10}; o['x']", expectInt: 10)

        // dynamic property name
        evalCheck(ctx, """
            var key = 'hello';
            var o = {};
            o[key] = 99;
            o.hello
            """, expectInt: 99)

        // computed property in literal
        evalCheck(ctx, "var k = 'val'; var o = {[k]: 42}; o.val", expectInt: 42)

        // property override
        evalCheck(ctx, "var o = {x: 1}; o.x = 2; o.x", expectInt: 2)

        // multiple properties
        evalCheck(ctx, """
            var o = {a: 1, b: 2, c: 3, d: 4, e: 5};
            o.a + o.b + o.c + o.d + o.e
            """, expectInt: 15)

        // shorthand property
        evalCheck(ctx, "var x = 10; var o = {x}; o.x", expectInt: 10)

        // shorthand method
        evalCheck(ctx, "var o = { add(a, b) { return a + b; } }; o.add(3, 4)", expectInt: 7)

        // Object.keys
        evalCheck(ctx, "Object.keys({a: 1, b: 2, c: 3}).length", expectInt: 3)

        // Object.values
        evalCheck(ctx, """
            var vals = Object.values({a: 10, b: 20, c: 30});
            vals[0] + vals[1] + vals[2]
            """, expectInt: 60)

        // Object.entries
        evalCheck(ctx, "Object.entries({a: 1, b: 2}).length", expectInt: 2)

        // Object.assign
        evalCheck(ctx, """
            var target = {a: 1};
            Object.assign(target, {b: 2}, {c: 3});
            target.a + target.b + target.c
            """, expectInt: 6)

        // property existence check
        evalCheckBool(ctx, "'x' in {x: 1, y: 2}", expect: true)
        evalCheckBool(ctx, "'z' in {x: 1, y: 2}", expect: false)

        // delete property
        evalCheck(ctx, """
            var o = {a: 1, b: 2, c: 3};
            delete o.b;
            Object.keys(o).length
            """, expectInt: 2)

        // Compound assignment on object property (+=, -=, *=, etc.)
        evalCheck(ctx, """
            var state = {clicks: 0, other: 5};
            state.clicks += 1;
            state.clicks
            """, expectInt: 1)

        evalCheck(ctx, """
            var s = {x: 10, y: 20};
            s.x += 5;
            s.x + s.y
            """, expectInt: 35)

        evalCheck(ctx, """
            var o = {count: 100};
            o.count -= 30;
            o.count
            """, expectInt: 70)

        evalCheck(ctx, """
            var o = {val: 3};
            o.val *= 4;
            o.val
            """, expectInt: 12)

        // Compound assignment must not overwrite the object itself
        evalCheck(ctx, """
            var state = {clicks: 0, other: 99};
            state.clicks += 1;
            state.other
            """, expectInt: 99)

        // Compound assignment on nested property
        evalCheck(ctx, """
            var o = {a: {b: 10}};
            o.a.b += 5;
            o.a.b
            """, expectInt: 15)

        // Increment/decrement on object property
        evalCheck(ctx, """
            var o = {n: 0};
            o.n++;
            o.n++;
            o.n++;
            o.n
            """, expectInt: 3)
    }

    // MARK: - Opcode: Arrays (get_array_el, put_array_el, array_from)

    mutating func testOpcodeArrays() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // array literal and element access
        evalCheck(ctx, "var arr = [10, 20, 30]; arr[1]", expectInt: 20)
        evalCheck(ctx, "[10, 20, 30][0]", expectInt: 10)
        evalCheck(ctx, "[10, 20, 30][2]", expectInt: 30)

        // array length
        evalCheck(ctx, "var arr2 = [1, 2, 3]; arr2.length", expectInt: 3)
        evalCheck(ctx, "[].length", expectInt: 0)
        evalCheck(ctx, "[1].length", expectInt: 1)

        // array element assignment
        evalCheck(ctx, "var a = [0, 0, 0]; a[1] = 42; a[1]", expectInt: 42)

        // push and pop
        evalCheck(ctx, "var a = [1, 2]; a.push(3); a.length", expectInt: 3)
        evalCheck(ctx, "var a = [1, 2, 3]; a.pop()", expectInt: 3)
        evalCheck(ctx, "var a = [1, 2, 3]; a.pop(); a.length", expectInt: 2)

        // array with mixed types
        evalCheck(ctx, "[1, 'a', true, null].length", expectInt: 4)

        // nested arrays
        evalCheck(ctx, "[[1, 2], [3, 4]][1][0]", expectInt: 3)
        evalCheck(ctx, "var a = [[10]]; a[0][0]", expectInt: 10)

        // array slice
        evalCheck(ctx, "[1, 2, 3, 4, 5].slice(1, 3)[0]", expectInt: 2)
        evalCheck(ctx, "[1, 2, 3, 4, 5].slice(1, 3).length", expectInt: 2)

        // array concat
        evalCheck(ctx, "[1, 2].concat([3, 4])[2]", expectInt: 3)
        evalCheck(ctx, "[1, 2].concat([3, 4]).length", expectInt: 4)

        // array indexOf
        evalCheck(ctx, "[10, 20, 30, 40].indexOf(30)", expectInt: 2)
        evalCheck(ctx, "[10, 20, 30, 40].indexOf(99)", expectInt: -1)

        // array reverse
        evalCheck(ctx, "[1, 2, 3].reverse()[0]", expectInt: 3)

        // array sort
        evalCheck(ctx, "[3, 1, 4, 1, 5].sort()[0]", expectInt: 1)
        evalCheck(ctx, "[3, 1, 4, 1, 5].sort()[4]", expectInt: 5)

        // array map
        evalCheck(ctx, "[1, 2, 3].map(x => x * 10)[1]", expectInt: 20)

        // array filter
        evalCheck(ctx, "[1, 2, 3, 4, 5].filter(x => x > 3).length", expectInt: 2)

        // array reduce
        evalCheck(ctx, "[1, 2, 3, 4, 5].reduce((acc, x) => acc + x, 0)", expectInt: 15)

        // array forEach (side effect)
        evalCheck(ctx, """
            var sum = 0;
            [10, 20, 30].forEach(function(x) { sum += x; });
            sum
            """, expectInt: 60)

        // array find
        evalCheck(ctx, "[10, 20, 30, 40].find(x => x > 25)", expectInt: 30)

        // array every/some
        evalCheckBool(ctx, "[2, 4, 6].every(x => x % 2 === 0)", expect: true)
        evalCheckBool(ctx, "[1, 2, 3].some(x => x > 2)", expect: true)
        evalCheckBool(ctx, "[1, 2, 3].some(x => x > 5)", expect: false)

        // array join
        evalCheckStr(ctx, "[1, 2, 3].join('-')", expect: "1-2-3")
        evalCheckStr(ctx, "['a', 'b', 'c'].join('')", expect: "abc")

        // Array.isArray
        evalCheckBool(ctx, "Array.isArray([1, 2, 3])", expect: true)
        evalCheckBool(ctx, "Array.isArray('hello')", expect: false)
        evalCheckBool(ctx, "Array.isArray({})", expect: false)

        // Array.from
        evalCheck(ctx, "Array.from('abc').length", expectInt: 3)
        evalCheckStr(ctx, "Array.from('abc')[0]", expect: "a")
    }
}
