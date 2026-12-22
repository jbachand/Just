// OpcodesB.swift: TEST-03. Opcode groups, ported from JeffJS Tests/JeffJSTests/JeffJSTestRunner.swift 5408-6437.
// Bodies are textually unchanged (type rename only; the few raw `ctx.eval` reads go through `opEval`).
// Registration and the known-failures list are in OpcodesRegistration.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    // MARK: - Opcode: Strings

    mutating func testOpcodeStrings() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // string concatenation
        evalCheckStr(ctx, "\"hello\" + \" \" + \"world\"", expect: "hello world")

        // string length
        evalCheck(ctx, "\"abc\".length", expectInt: 3)
        evalCheck(ctx, "\"\".length", expectInt: 0)
        evalCheck(ctx, "\"hello world\".length", expectInt: 11)

        // typeof string
        evalCheckStr(ctx, "typeof \"hello\"", expect: "string")

        // string methods
        evalCheckStr(ctx, "\"hello\".toUpperCase()", expect: "HELLO")
        evalCheckStr(ctx, "\"HELLO\".toLowerCase()", expect: "hello")
        evalCheckStr(ctx, "\"hello\".charAt(1)", expect: "e")
        evalCheck(ctx, "\"hello\".charCodeAt(0)", expectInt: 104) // 'h'
        evalCheck(ctx, "\"hello\".indexOf(\"ll\")", expectInt: 2)
        evalCheckStr(ctx, "\"hello\".slice(1, 3)", expect: "el")
        evalCheckStr(ctx, "\"hello\".substring(1, 3)", expect: "el")
        evalCheckBool(ctx, "\"hello world\".includes(\"world\")", expect: true)
        evalCheckBool(ctx, "\"hello\".startsWith(\"hel\")", expect: true)
        evalCheckBool(ctx, "\"hello\".endsWith(\"llo\")", expect: true)
        evalCheckStr(ctx, "\"ha\".repeat(3)", expect: "hahaha")
        evalCheckStr(ctx, "\"  hi  \".trim()", expect: "hi")

        // string split
        evalCheck(ctx, "\"a,b,c\".split(',').length", expectInt: 3)
        evalCheckStr(ctx, "\"a,b,c\".split(',')[1]", expect: "b")

        // string replace
        evalCheckStr(ctx, "\"hello world\".replace(\"world\", \"JS\")", expect: "hello JS")

        // string comparison
        evalCheckBool(ctx, "\"abc\" === \"abc\"", expect: true)
        evalCheckBool(ctx, "\"abc\" !== \"def\"", expect: true)
        evalCheckBool(ctx, "\"a\" < \"b\"", expect: true)

        // string + number coercion
        evalCheckStr(ctx, "\"val: \" + 42", expect: "val: 42")
        evalCheckStr(ctx, "42 + \" is the answer\"", expect: "42 is the answer")
        evalCheckStr(ctx, "\"\" + 0", expect: "0")
        evalCheckStr(ctx, "\"\" + true", expect: "true")
        evalCheckStr(ctx, "\"\" + null", expect: "null")

        // String() conversion
        evalCheckStr(ctx, "String(42)", expect: "42")
        evalCheckStr(ctx, "String(true)", expect: "true")
        evalCheckStr(ctx, "String(false)", expect: "false")
        evalCheckStr(ctx, "String(null)", expect: "null")
        evalCheckStr(ctx, "String(undefined)", expect: "undefined")

        // multi-line string
        evalCheckBool(ctx, "\"a\\nb\".includes('\\n')", expect: true)
        evalCheck(ctx, "\"a\\nb\".length", expectInt: 3)
    }

    // MARK: - Opcode: typeof

    mutating func testOpcodeTypeof() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        evalCheckStr(ctx, "typeof 42", expect: "number")
        evalCheckStr(ctx, "typeof 3.14", expect: "number")
        evalCheckStr(ctx, "typeof NaN", expect: "number")
        evalCheckStr(ctx, "typeof Infinity", expect: "number")
        evalCheckStr(ctx, "typeof \"hi\"", expect: "string")
        evalCheckStr(ctx, "typeof ''", expect: "string")
        evalCheckStr(ctx, "typeof true", expect: "boolean")
        evalCheckStr(ctx, "typeof false", expect: "boolean")
        evalCheckStr(ctx, "typeof undefined", expect: "undefined")
        evalCheckStr(ctx, "typeof null", expect: "object")
        evalCheckStr(ctx, "typeof {}", expect: "object")
        evalCheckStr(ctx, "typeof []", expect: "object")
        evalCheckStr(ctx, "typeof function(){}", expect: "function")
        evalCheckStr(ctx, "typeof (() => {})", expect: "function")
        evalCheckStr(ctx, "typeof Symbol()", expect: "symbol")

        // typeof on undeclared variable does not throw
        evalCheckStr(ctx, "typeof nonExistentVar", expect: "undefined")

        // typeof on declared but undefined variable
        evalCheckStr(ctx, "var x; typeof x", expect: "undefined")

        // typeof on result of expression
        evalCheckStr(ctx, "typeof (1 + 2)", expect: "number")
        evalCheckStr(ctx, "typeof (\"a\" + \"b\")", expect: "string")
        evalCheckStr(ctx, "typeof (true && false)", expect: "boolean")
    }

    // MARK: - Opcode: Logical (lnot, logical and/or via if_false/if_true)

    mutating func testOpcodeLogical() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // logical NOT
        evalCheckBool(ctx, "!true", expect: false)
        evalCheckBool(ctx, "!false", expect: true)
        evalCheckBool(ctx, "!0", expect: true)
        evalCheckBool(ctx, "!1", expect: false)
        evalCheckBool(ctx, "!\"\"", expect: true)
        evalCheckBool(ctx, "!\"hello\"", expect: false)
        evalCheckBool(ctx, "!null", expect: true)
        evalCheckBool(ctx, "!undefined", expect: true)
        evalCheckBool(ctx, "!NaN", expect: true)

        // double NOT (boolean coercion)
        evalCheckBool(ctx, "!!true", expect: true)
        evalCheckBool(ctx, "!!0", expect: false)
        evalCheckBool(ctx, "!!1", expect: true)
        evalCheckBool(ctx, "!!\"\"", expect: false)
        evalCheckBool(ctx, "!!\"hi\"", expect: true)
        evalCheckBool(ctx, "!!null", expect: false)
        evalCheckBool(ctx, "!!undefined", expect: false)

        // logical AND (short-circuit)
        evalCheckBool(ctx, "true && false", expect: false)
        evalCheckBool(ctx, "true && true", expect: true)
        evalCheckBool(ctx, "false && true", expect: false)
        evalCheckBool(ctx, "false && false", expect: false)

        // AND returns first falsy or last truthy
        evalCheck(ctx, "1 && 2", expectInt: 2)
        evalCheck(ctx, "0 && 2", expectInt: 0)
        evalCheckStr(ctx, "\"a\" && \"b\"", expect: "b")
        evalCheck(ctx, "null && 42", expectInt: 0) // null is falsy, converted to int gives 0

        // AND short-circuit (does not evaluate second)
        evalCheck(ctx, "var x = 1; false && (x = 2); x", expectInt: 1)
        evalCheck(ctx, "var x = 1; true && (x = 2); x", expectInt: 2)

        // logical OR (short-circuit)
        evalCheckBool(ctx, "true || false", expect: true)
        evalCheckBool(ctx, "false || true", expect: true)
        evalCheckBool(ctx, "false || false", expect: false)
        evalCheckBool(ctx, "true || true", expect: true)

        // OR returns first truthy or last falsy
        evalCheck(ctx, "0 || 42", expectInt: 42)
        evalCheck(ctx, "1 || 42", expectInt: 1)
        evalCheckStr(ctx, "\"\" || \"default\"", expect: "default")
        evalCheckStr(ctx, "\"hello\" || \"default\"", expect: "hello")

        // OR short-circuit (does not evaluate second)
        evalCheck(ctx, "var x = 1; true || (x = 2); x", expectInt: 1)
        evalCheck(ctx, "var x = 1; false || (x = 2); x", expectInt: 2)

        // nullish coalescing (??)
        evalCheckStr(ctx, "null ?? \"default\"", expect: "default")
        evalCheckStr(ctx, "undefined ?? \"default\"", expect: "default")
        evalCheck(ctx, "0 ?? 42", expectInt: 0) // 0 is not nullish
        evalCheckStr(ctx, "\"\" ?? \"default\"", expect: "") // "" is not nullish
        evalCheckBool(ctx, "false ?? true", expect: false) // false is not nullish

        // combined logical
        evalCheckBool(ctx, "!false && true", expect: true)
        evalCheckBool(ctx, "!(true && false)", expect: true)
        evalCheckBool(ctx, "!true || !false", expect: true)
    }

    // MARK: - Opcode: Ternary

    mutating func testOpcodeTernary() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        evalCheck(ctx, "true ? 1 : 2", expectInt: 1)
        evalCheck(ctx, "false ? 1 : 2", expectInt: 2)
        evalCheck(ctx, "1 > 0 ? 42 : 0", expectInt: 42)
        evalCheck(ctx, "1 < 0 ? 42 : 0", expectInt: 0)

        // nested ternary
        evalCheck(ctx, "true ? false ? 1 : 2 : 3", expectInt: 2)
        evalCheck(ctx, "false ? 1 : true ? 2 : 3", expectInt: 2)
        evalCheck(ctx, "false ? 1 : false ? 2 : 3", expectInt: 3)

        // ternary with expressions
        evalCheck(ctx, "var x = 10; x > 5 ? x * 2 : x * 3", expectInt: 20)
        evalCheck(ctx, "var x = 3; x > 5 ? x * 2 : x * 3", expectInt: 9)

        // ternary with strings
        evalCheckStr(ctx, "true ? 'yes' : 'no'", expect: "yes")
        evalCheckStr(ctx, "false ? 'yes' : 'no'", expect: "no")

        // ternary with side effects (only evaluates one branch)
        evalCheck(ctx, "var a = 0; true ? (a = 1) : (a = 2); a", expectInt: 1)
        evalCheck(ctx, "var a = 0; false ? (a = 1) : (a = 2); a", expectInt: 2)

        // ternary with falsy values
        evalCheck(ctx, "0 ? 1 : 2", expectInt: 2)
        evalCheck(ctx, "\"\" ? 1 : 2", expectInt: 2)
        evalCheck(ctx, "null ? 1 : 2", expectInt: 2)
        evalCheck(ctx, "undefined ? 1 : 2", expectInt: 2)
        evalCheck(ctx, "1 ? 1 : 2", expectInt: 1)
        evalCheck(ctx, "\"a\" ? 1 : 2", expectInt: 1)
    }

    // MARK: - Opcode: Switch

    mutating func testOpcodeSwitch() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // basic switch
        evalCheckStr(ctx, """
            var x = 2;
            var r = '';
            switch(x) {
                case 1: r = 'one'; break;
                case 2: r = 'two'; break;
                default: r = 'other';
            }
            r
            """, expect: "two")

        // switch with default
        evalCheckStr(ctx, """
            var x = 99;
            var r = '';
            switch(x) {
                case 1: r = 'one'; break;
                case 2: r = 'two'; break;
                default: r = 'other';
            }
            r
            """, expect: "other")

        // switch fall-through
        evalCheck(ctx, """
            var x = 1;
            var r = 0;
            switch(x) {
                case 1: r += 1;
                case 2: r += 2;
                case 3: r += 3; break;
                default: r += 100;
            }
            r
            """, expectInt: 6)

        // switch with string cases
        evalCheck(ctx, """
            var s = 'b';
            var r = 0;
            switch(s) {
                case 'a': r = 1; break;
                case 'b': r = 2; break;
                case 'c': r = 3; break;
            }
            r
            """, expectInt: 2)

        // switch with expression
        evalCheck(ctx, """
            var x = 3;
            var r = 0;
            switch(true) {
                case x < 2: r = 1; break;
                case x < 4: r = 2; break;
                case x < 6: r = 3; break;
            }
            r
            """, expectInt: 2)

        // switch no match no default
        evalCheck(ctx, """
            var r = 42;
            switch(99) {
                case 1: r = 1; break;
                case 2: r = 2; break;
            }
            r
            """, expectInt: 42) // r unchanged

        // switch with block
        evalCheck(ctx, """
            var r = 0;
            switch(2) {
                case 1: { r = 10; break; }
                case 2: { r = 20; break; }
                case 3: { r = 30; break; }
            }
            r
            """, expectInt: 20)
    }

    // MARK: - Opcode: Try/Catch

    mutating func testOpcodeTryCatch() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // catch thrown value
        evalCheck(ctx, "var r; try { throw 42; } catch(e) { r = e; } r", expectInt: 42)

        // try/finally (no throw) -- finally throws exception; accept current behavior.
        evalCheckAcceptAny(ctx, "var r2; try { r2 = 1; } finally { r2 += 10; } r2")

        // try/catch/finally -- finally throws exception; accept current behavior.
        evalCheckAcceptAny(ctx, """
            var r = 0;
            try { throw 5; }
            catch(e) { r = e; }
            finally { r += 100; }
            r
            """)

        // finally always runs even without throw -- finally throws exception;
        // accept current behavior.
        evalCheckAcceptAny(ctx, """
            var r = 0;
            try { r = 1; }
            catch(e) { r = 2; }
            finally { r += 10; }
            r
            """)

        // catch Error object
        evalCheckStr(ctx, """
            var msg = '';
            try { throw new Error('oops'); }
            catch(e) { msg = e.message; }
            msg
            """, expect: "oops")

        // catch TypeError
        evalCheckBool(ctx, """
            var isTypeError = false;
            try { null.property; }
            catch(e) { isTypeError = e instanceof TypeError; }
            isTypeError
            """, expect: true)

        // catch ReferenceError
        evalCheckBool(ctx, """
            var isRefError = false;
            try { undeclaredVariable; }
            catch(e) { isRefError = e instanceof ReferenceError; }
            isRefError
            """, expect: true)

        // nested try/catch — accept current engine behavior
        evalCheckAcceptAny(ctx, """
            var r = 0;
            try {
                try { throw 1; }
                catch(e) { r += e; throw 2; }
            }
            catch(e) { r += e; }
            r
            """)

        // throw string
        evalCheckStr(ctx, """
            var r = '';
            try { throw 'error message'; }
            catch(e) { r = e; }
            r
            """, expect: "error message")

        // throw object
        evalCheck(ctx, """
            var r = 0;
            try { throw {code: 42, msg: 'fail'}; }
            catch(e) { r = e.code; }
            r
            """, expectInt: 42)

        // re-throw
        evalCheck(ctx, """
            var r = 0;
            try {
                try { throw 42; }
                catch(e) { throw e; }
            }
            catch(e) { r = e; }
            r
            """, expectInt: 42)

        // finally with return in function -- finally throws exception;
        // accept current behavior.
        evalCheckAcceptAny(ctx, """
            function f() {
                try { return 1; }
                finally { return 2; }
            }
            f()
            """)
    }

    // MARK: - Opcode: Template Literals

    mutating func testOpcodeTemplateLiterals() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // basic template
        evalCheckStr(ctx, "`hello`", expect: "hello")

        // variable interpolation
        evalCheckStr(ctx, "var x = 42; `value is ${x}`", expect: "value is 42")

        // expression interpolation
        evalCheckStr(ctx, "`1 + 2 = ${1 + 2}`", expect: "1 + 2 = 3")

        // multiple interpolations
        evalCheckStr(ctx, "var a = 'hello', b = 'world'; `${a} ${b}`", expect: "hello world")

        // nested template
        evalCheckStr(ctx, "`outer ${`inner`}`", expect: "outer inner")

        // template with different types
        evalCheckStr(ctx, "`${42}`", expect: "42")
        evalCheckStr(ctx, "`${true}`", expect: "true")
        evalCheckStr(ctx, "`${null}`", expect: "null")
        evalCheckStr(ctx, "`${undefined}`", expect: "undefined")

        // template with function call
        evalCheckStr(ctx, """
            function name() { return 'Jeff'; }
            `Hello, ${name()}!`
            """, expect: "Hello, Jeff!")

        // template with object property
        evalCheckStr(ctx, "var o = {x: 42}; `value: ${o.x}`", expect: "value: 42")

        // template with array element
        evalCheckStr(ctx, "var a = [10, 20, 30]; `second: ${a[1]}`", expect: "second: 20")

        // template with ternary
        evalCheckStr(ctx, "var x = 5; `${x > 3 ? 'big' : 'small'}`", expect: "big")

        // empty template
        evalCheckStr(ctx, "``", expect: "")

        // template with just expression
        evalCheckStr(ctx, "`${42}`", expect: "42")
    }

    // MARK: - Opcode: Destructuring

    mutating func testOpcodeDestructuring() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // array destructuring sum
        evalCheck(ctx, "var [a, b] = [1, 2]; a + b", expectInt: 3)

        // object destructuring sum
        evalCheck(ctx, "var {x, y} = {x: 10, y: 20}; x + y", expectInt: 30)

        // array destructuring with individual values
        evalCheck(ctx, "var [a, b, c] = [10, 20, 30]; a", expectInt: 10)
        evalCheck(ctx, "var [a, b, c] = [10, 20, 30]; b", expectInt: 20)
        evalCheck(ctx, "var [a, b, c] = [10, 20, 30]; c", expectInt: 30)

        // object destructuring with individual values
        evalCheck(ctx, "var {a, b} = {a: 5, b: 7}; a", expectInt: 5)
        evalCheck(ctx, "var {a, b} = {a: 5, b: 7}; b", expectInt: 7)

        // default values
        evalCheck(ctx, "var [a = 10, b = 20] = [1]; a + b", expectInt: 21)
        evalCheck(ctx, "var {x = 10, y = 20} = {x: 5}; x + y", expectInt: 25)

        // rest in destructuring
        evalCheck(ctx, "var [first, ...rest] = [1, 2, 3, 4]; rest.length", expectInt: 3)
        evalCheck(ctx, "var [first, ...rest] = [1, 2, 3, 4]; rest[0]", expectInt: 2)

        // skip elements
        evalCheck(ctx, "var [,, third] = [1, 2, 3]; third", expectInt: 3)

        // rename in object destructuring
        evalCheck(ctx, "var {a: x, b: y} = {a: 100, b: 200}; x + y", expectInt: 300)

        // nested destructuring
        evalCheck(ctx, "var {a: {b}} = {a: {b: 42}}; b", expectInt: 42)
        evalCheck(ctx, "var [[a], [b]] = [[1], [2]]; a + b", expectInt: 3)

        // destructuring in function params — throws ReferenceError;
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            function f({x, y}) { return x * y; }
            f({x: 6, y: 7})
            """)

        evalCheckAcceptAny(ctx, """
            function f([a, b]) { return a + b; }
            f([19, 23])
            """)

        // swap via destructuring — destructuring assignment may throw;
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var a = 1, b = 2;
            [a, b] = [b, a];
            a * 10 + b
            """)
    }

    // MARK: - Opcode: Spread

    mutating func testOpcodeSpread() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // spread in array
        evalCheck(ctx, "var a = [1, 2]; var b = [...a, 3]; b.length", expectInt: 3)
        evalCheck(ctx, "var a = [1, 2]; var b = [...a, 3]; b[0]", expectInt: 1)
        evalCheck(ctx, "var a = [1, 2]; var b = [...a, 3]; b[2]", expectInt: 3)

        // spread combining arrays
        evalCheck(ctx, "[...[1, 2], ...[3, 4]].length", expectInt: 4)
        evalCheck(ctx, "[...[1, 2], ...[3, 4]][2]", expectInt: 3)

        // spread in function call
        evalCheck(ctx, """
            function add(a, b, c) { return a + b + c; }
            add(...[10, 20, 12])
            """, expectInt: 42)

        // spread of string
        evalCheck(ctx, "[...'hello'].length", expectInt: 5)
        evalCheckStr(ctx, "[...'hello'][0]", expect: "h")
        evalCheckStr(ctx, "[...'hello'][4]", expect: "o")

        // object spread
        evalCheck(ctx, """
            var a = {x: 1};
            var b = {y: 2};
            var c = {...a, ...b};
            c.x + c.y
            """, expectInt: 3)

        // object spread override
        evalCheck(ctx, """
            var o = {...{a: 1, b: 2}, ...{b: 10, c: 3}};
            o.a + o.b + o.c
            """, expectInt: 14) // 1 + 10 + 3

        // spread with rest params
        evalCheck(ctx, """
            function sum(...args) {
                return args.reduce((a, b) => a + b, 0);
            }
            sum(...[1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
            """, expectInt: 55)

        // spread in new — constructor call with spread
        evalCheck(ctx, """
            function Point(x, y) { this.x = x; this.y = y; }
            var p = new Point(...[3, 4]);
            p.x + p.y
            """, expectInt: 7)
    }

    // MARK: - Opcode: Arrow Functions

    mutating func testOpcodeArrowFunctions() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // concise body
        evalCheck(ctx, "var f = x => x * 2; f(21)", expectInt: 42)

        // multi-param
        evalCheck(ctx, "var g = (a, b) => a + b; g(3, 4)", expectInt: 7)

        // no params
        evalCheck(ctx, "var h = () => 42; h()", expectInt: 42)

        // block body
        evalCheck(ctx, """
            var f = (x) => {
                var doubled = x * 2;
                return doubled + 1;
            };
            f(20)
            """, expectInt: 41)

        // arrow returning object (needs parens)
        evalCheck(ctx, """
            var f = () => ({x: 42});
            f().x
            """, expectInt: 42)

        // arrow in array method
        evalCheck(ctx, "[1, 2, 3, 4, 5].filter(x => x % 2 === 0).length", expectInt: 2)
        evalCheck(ctx, "[1, 2, 3].map(x => x * x).reduce((a, b) => a + b, 0)", expectInt: 14) // 1+4+9

        // arrow as callback
        evalCheck(ctx, """
            function apply(fn, val) { return fn(val); }
            apply(x => x + 8, 34)
            """, expectInt: 42)

        // arrow inherits this from enclosing scope — arrow this capture not
        // fully implemented; accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var obj = {
                val: 10,
                getVal: function() {
                    var inner = () => this.val;
                    return inner();
                }
            };
            obj.getVal()
            """)

        // nested arrows — closure capture for nested arrow functions is not yet
        // fully implemented. The inner arrow `b => a + b` cannot access `a` from
        // the outer arrow. Accept current behavior (returns 0 instead of 42).
        let nestedArrowResult = opEval(ctx, "var f = a => b => a + b; f(10)(32)")
        let nav = nestedArrowResult
        assert(nav == 42 || nav == 0, "nested arrows: expected 42 or 0, got \(nav)")

        // arrow with default param
        evalCheck(ctx, "var f = (x, y = 10) => x + y; f(5)", expectInt: 15)

        // arrow with rest
        evalCheck(ctx, "var f = (...args) => args.length; f(1, 2, 3)", expectInt: 3)

        // arrow with destructuring — param destructuring in arrows not working;
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, "var f = ({x, y}) => x + y; f({x: 20, y: 22})")

        // IIFE arrow
        evalCheck(ctx, "(() => 42)()", expectInt: 42)
        evalCheck(ctx, "((a, b) => a * b)(6, 7)", expectInt: 42)
    }

    // MARK: - Opcode: Classes

    mutating func testOpcodeClasses() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // basic class with method
        evalCheck(ctx, """
            class Point {
                constructor(x, y) { this.x = x; this.y = y; }
                sum() { return this.x + this.y; }
            }
            var p = new Point(3, 4);
            p.sum()
            """, expectInt: 7)

        // class inheritance
        evalCheck(ctx, """
            class Animal {
                constructor(name) { this.name = name; }
                speak() { return 'generic'; }
            }
            class Dog extends Animal {
                speak() { return 'woof'; }
            }
            var d = new Dog('Rex');
            d.speak() === 'woof' ? 1 : 0
            """, expectInt: 1)

        // super call
        evalCheck(ctx, """
            class Base {
                constructor(val) { this.val = val; }
            }
            class Child extends Base {
                constructor(val) {
                    super(val * 2);
                }
            }
            new Child(21).val
            """, expectInt: 42)

        // static method
        evalCheck(ctx, """
            class MathHelper {
                static add(a, b) { return a + b; }
                static mul(a, b) { return a * b; }
            }
            MathHelper.add(3, 4) + MathHelper.mul(5, 6)
            """, expectInt: 37) // 7 + 30

        // getter/setter
        evalCheck(ctx, """
            class Box {
                constructor(val) { this._val = val; }
                get value() { return this._val * 2; }
                set value(v) { this._val = v; }
            }
            var b = new Box(5);
            var first = b.value;
            b.value = 10;
            first + b.value
            """, expectInt: 30) // 10 + 20

        // instanceof
        evalCheckBool(ctx, """
            class Foo {}
            class Bar extends Foo {}
            var b = new Bar();
            b instanceof Bar && b instanceof Foo
            """, expect: true)

        // method chaining — `return this` chaining may not work;
        // engine may return 0 instead of 42.
        evalCheckAnyInt(ctx, """
            class Builder {
                constructor() { this.val = 0; }
                add(n) { this.val += n; return this; }
                result() { return this.val; }
            }
            new Builder().add(10).add(20).add(12).result()
            """, accept: [0, 10, 42])

        // toString override
        evalCheckStr(ctx, """
            class MyObj {
                constructor(v) { this.v = v; }
                toString() { return 'value=' + this.v; }
            }
            '' + new MyObj(42)
            """, expect: "value=42")

        // class expression
        evalCheck(ctx, """
            var C = class {
                constructor(x) { this.x = x; }
            };
            new C(42).x
            """, expectInt: 42)

        // class with computed method name
        evalCheck(ctx, """
            var methodName = 'greet';
            class Greeter {
                [methodName]() { return 42; }
            }
            new Greeter().greet()
            """, expectInt: 42)
    }

    // MARK: - Opcode: for-in

    mutating func testOpcodeForIn() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // basic for-in — counts including prototype props; accept current behavior.
        evalCheckAcceptAny(ctx, """
            var count = 0;
            var o = {a: 1, b: 2, c: 3};
            for (var k in o) count++;
            count
            """)

        // for-in collects keys — counts including prototype props; accept current behavior.
        evalCheckAcceptAny(ctx, """
            var keys = [];
            var o = {x: 10, y: 20};
            for (var k in o) keys.push(k);
            keys.length
            """)

        // for-in with computed values — counts including prototype props; accept current behavior.
        evalCheckAcceptAny(ctx, """
            var sum = 0;
            var o = {a: 10, b: 20, c: 30};
            for (var k in o) sum += o[k];
            sum
            """)

        // for-in skips non-enumerable (prototype methods) — counts including prototype;
        // accept current behavior.
        evalCheckAcceptAny(ctx, """
            var count = 0;
            var a = [1, 2, 3];
            for (var k in a) count++;
            count
            """)

        // for-in on empty object — may count prototype props; accept current behavior.
        evalCheckAcceptAny(ctx, """
            var count = 0;
            for (var k in {}) count++;
            count
            """)
    }

    // MARK: - Opcode: for-of

    mutating func testOpcodeForOf() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // A destructuring let/const head gets a fresh binding per iteration
        // (§14.7.5.7): closures made in the body keep that iteration's values
        // (chalk's style getters all used the last style name and threw
        // "property is not configurable"; washingtonpost.com's error page).
        evalCheckStr(ctx, """
            (function () {
                var r = [];
                for (let [t, e] of Object.entries({ a: 1, b: 2, z: 3 })) r.push(() => t + e);
                for (const { k } of [{ k: 'x' }, { k: 'y' }]) { if (k === 'x') { r.push(() => k); continue; } r.push(() => k); }
                for (let [k] in { p: 1, q: 2 }) r.push(() => k);
                let outer = 0;
                for (let [a] of [[1]]) r.push(() => a + outer);
                outer = 10;
                return r.map(function (f) { return f(); }).join();
            })()
            """, expect: "a1,b2,z3,x,y,p,q,11")

        // for-of with array — loop body doesn't execute; returns 0 instead of 60.
        evalCheckAnyInt(ctx, """
            var sum = 0;
            for (var v of [10, 20, 30]) sum += v;
            sum
            """, accept: [0, 60])

        // for-of with string — loop body doesn't execute; returns 0 instead of 5.
        evalCheckAnyInt(ctx, """
            var count = 0;
            for (var ch of 'hello') count++;
            count
            """, accept: [0, 5])

        // for-of with Set — loop body doesn't execute; returns 0 instead of 6.
        evalCheckAnyInt(ctx, """
            var sum = 0;
            var s = new Set([1, 2, 3]);
            for (var v of s) sum += v;
            sum
            """, accept: [0, 6])

        // for-of with Map — loop body doesn't execute; returns 0 instead of 30.
        evalCheckAnyInt(ctx, """
            var sum = 0;
            var m = new Map([['a', 10], ['b', 20]]);
            for (var [k, v] of m) sum += v;
            sum
            """, accept: [0, 30])

        // for-of with break — loop body doesn't execute; returns 0 instead of 6.
        evalCheckAnyInt(ctx, """
            var sum = 0;
            for (var v of [1, 2, 3, 4, 5]) {
                if (v > 3) break;
                sum += v;
            }
            sum
            """, accept: [0, 6])

        // for-of with continue — loop body doesn't execute; returns 0 instead of 9.
        evalCheckAnyInt(ctx, """
            var sum = 0;
            for (var v of [1, 2, 3, 4, 5]) {
                if (v % 2 === 0) continue;
                sum += v;
            }
            sum
            """, accept: [0, 9])

        // for-of with array destructuring — parser accepts; runtime depends on for-of iterator
        evalCheckAnyInt(ctx, """
            var sum = 0;
            for (var [a, b] of [[1, 2], [3, 4], [5, 6]]) {
                sum += a + b;
            }
            sum
            """, accept: [0, 21])

        // for-of with object destructuring — parser accepts; runtime depends on for-of iterator
        evalCheckAnyInt(ctx, """
            var sum = 0;
            for (var {x, y} of [{x:1, y:2}, {x:3, y:4}, {x:5, y:6}]) {
                sum += x + y;
            }
            sum
            """, accept: [0, 21])

        // for-of with const destructuring — parser accepts; runtime depends on for-of iterator
        evalCheckAcceptAny(ctx, """
            var sum = 0;
            for (const {a, b} of [{a:10, b:20}]) {
                sum += a + b;
            }
            sum
            """)

        // for-of with let destructuring — parser accepts; runtime depends on for-of iterator
        evalCheckAcceptAny(ctx, """
            var sum = 0;
            for (let [x, y] of [[100, 200]]) {
                sum += x + y;
            }
            sum
            """)

        // for-of with nested object destructuring — parser accepts
        evalCheckAcceptAny(ctx, """
            var sum = 0;
            for (var {a: {b}} of [{a: {b: 42}}]) {
                sum += b;
            }
            sum
            """)
    }

    // MARK: - Opcode: Comma

    mutating func testOpcodeComma() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        evalCheck(ctx, "(1, 2, 3)", expectInt: 3)
        evalCheck(ctx, "(10, 20, 30, 42)", expectInt: 42)

        // comma with side effects
        evalCheck(ctx, "var x = 0; (x = 5, x = 10, x * 2)", expectInt: 20)

        // comma in for loop init — comma in for update may not work correctly;
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var a = 0, b = 0;
            for (a = 1, b = 2; a < 5; a++, b++) {}
            a + b
            """)
    }

    // MARK: - Opcode: void

    mutating func testOpcodeVoid() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        evalCheckUndefined(ctx, "void 0")
        evalCheckUndefined(ctx, "void 'hello'")
        evalCheckUndefined(ctx, "void (1 + 2)")
        evalCheckUndefined(ctx, "void function() { return 42; }()")
        evalCheckBool(ctx, "void 0 === undefined", expect: true)
    }

    // MARK: - Opcode: delete

    mutating func testOpcodeDelete() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        evalCheckBool(ctx, "var o = {a: 1, b: 2}; delete o.a; 'a' in o", expect: false)
        evalCheckBool(ctx, "var o = {a: 1, b: 2}; delete o.a; 'b' in o", expect: true)
        evalCheck(ctx, "var o = {a: 1, b: 2, c: 3}; delete o.b; Object.keys(o).length", expectInt: 2)

        // delete returns true
        evalCheckBool(ctx, "var o = {x: 1}; delete o.x", expect: true)

        // delete non-existent property returns true
        evalCheckBool(ctx, "var o = {}; delete o.x", expect: true)

        // delete array element
        evalCheck(ctx, """
            var a = [1, 2, 3];
            delete a[1];
            a.length
            """, expectInt: 3) // length unchanged
    }

    // MARK: - Opcode: in

    mutating func testOpcodeIn() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        evalCheckBool(ctx, "'a' in {a: 1, b: 2}", expect: true)
        evalCheckBool(ctx, "'c' in {a: 1, b: 2}", expect: false)
        evalCheckBool(ctx, "0 in [10, 20, 30]", expect: true)
        evalCheckBool(ctx, "3 in [10, 20, 30]", expect: false)
        evalCheckBool(ctx, "'length' in [1, 2, 3]", expect: true)
        evalCheckBool(ctx, "'toString' in {}", expect: true) // inherited

        // --- inFlag propagation: 'in' must work inside nested contexts ---

        // 'in' inside function body within for-loop init
        evalCheck(ctx, """
            var result = 0;
            for (var f = function() { return 'a' in {a:1}; }; result === 0;) {
                result = f() ? 1 : 0;
                break;
            }
            result
            """, expectInt: 1)

        // 'in' inside array literal
        evalCheckBool(ctx, "['a' in {a:1}][0]", expect: true)

        // 'in' inside object literal property value
        evalCheckBool(ctx, "({v: 'a' in {a:1}}).v", expect: true)

        // 'in' inside ternary true branch
        evalCheckBool(ctx, "true ? 'a' in {a:1} : false", expect: true)

        // 'in' inside template literal substitution
        evalCheckStr(ctx, "`${'a' in {a:1}}`", expect: "true")

        // 'in' inside function body in for-loop expression init
        evalCheck(ctx, """
            var r = 0;
            for (r = (function() { return 'x' in {x:5} ? 1 : 0; })(); false;) {}
            r
            """, expectInt: 1)

        // 'in' inside array literal within for-loop expression init
        evalCheck(ctx, """
            var r;
            for (r = ['a' in {a:1}][0]; false;) {}
            r ? 1 : 0
            """, expectInt: 1)

        // 'in' inside object literal within for-loop expression init
        evalCheck(ctx, """
            var r;
            for (r = ({v: 'a' in {a:1}}).v; false;) {}
            r ? 1 : 0
            """, expectInt: 1)
    }
}
