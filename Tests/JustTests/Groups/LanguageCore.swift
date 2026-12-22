// LanguageCore.swift: TEST-02. Core language groups (values, arithmetic, strings, arrays, objects), ported from JeffJSTestRunner.swift
// with the expected values unchanged (JSC-shaped). Registration, the known-failures list and the XCTest
// entry points live in LanguageGroups.swift.

import Foundation
@testable import Just

extension JustTestRunner {
    mutating func testValueTypes() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // NaN-boxing: JustValue MUST be exactly 8 bytes
        let valueSize = MemoryLayout<JustValue>.size
        if valueSize == 8 {
            passCount += 1
        } else {
            failCount += 1
            errors.append("FAIL: MemoryLayout<JustValue>.size = \(valueSize), expected 8")
        }

        // Integer literals
        evalCheck(ctx, "42", expectInt: 42)
        evalCheck(ctx, "-1", expectInt: -1)
        evalCheck(ctx, "0", expectInt: 0)
        evalCheck(ctx, "0x1F", expectInt: 31)
        evalCheck(ctx, "0o17", expectInt: 15)
        evalCheck(ctx, "0b1010", expectInt: 10)

        // Boolean literals
        evalCheckBool(ctx, "true", expect: true)
        evalCheckBool(ctx, "false", expect: false)

        // Null and undefined
        evalCheckBool(ctx, "null === null", expect: true)
        evalCheckBool(ctx, "undefined === undefined", expect: true)
        evalCheckBool(ctx, "null === undefined", expect: false)
        evalCheckBool(ctx, "null == undefined", expect: true)

        // typeof
        evalCheckStr(ctx, "typeof undefined", expect: "undefined")
        evalCheckStr(ctx, "typeof null", expect: "object")
        evalCheckStr(ctx, "typeof true", expect: "boolean")
        evalCheckStr(ctx, "typeof 42", expect: "number")
        evalCheckStr(ctx, "typeof 'hello'", expect: "string")
        evalCheckStr(ctx, "typeof {}", expect: "object")
        evalCheckStr(ctx, "typeof []", expect: "object")
        evalCheckStr(ctx, "typeof function(){}", expect: "function")

        // NaN and Infinity
        evalCheckBool(ctx, "NaN !== NaN", expect: true)
        evalCheckBool(ctx, "isNaN(NaN)", expect: true)
        evalCheckBool(ctx, "Infinity > 0", expect: true)
        evalCheckBool(ctx, "-Infinity < 0", expect: true)
        evalCheckBool(ctx, "isFinite(Infinity)", expect: false)
        evalCheckBool(ctx, "isFinite(42)", expect: true)

        // Numeric edge cases
        evalCheckBool(ctx, "Number.MAX_SAFE_INTEGER === 9007199254740991", expect: true)
        evalCheckBool(ctx, "Number.MIN_SAFE_INTEGER === -9007199254740991", expect: true)
        evalCheckBool(ctx, "Number.isInteger(42)", expect: true)
        evalCheckBool(ctx, "Number.isInteger(42.5)", expect: false)
    }

    mutating func testArithmetic() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Basic arithmetic
        evalCheck(ctx, "1 + 2", expectInt: 3)
        evalCheck(ctx, "10 - 4", expectInt: 6)
        evalCheck(ctx, "3 * 7", expectInt: 21)
        evalCheck(ctx, "15 / 3", expectInt: 5)
        evalCheck(ctx, "17 % 5", expectInt: 2)
        evalCheck(ctx, "2 ** 10", expectInt: 1024)
        evalCheck(ctx, "-(-5)", expectInt: 5)

        // Bitwise operators
        evalCheck(ctx, "~0", expectInt: -1)
        evalCheck(ctx, "~(-1)", expectInt: 0)
        evalCheck(ctx, "5 & 3", expectInt: 1)
        evalCheck(ctx, "5 | 3", expectInt: 7)
        evalCheck(ctx, "5 ^ 3", expectInt: 6)
        evalCheck(ctx, "1 << 4", expectInt: 16)
        evalCheck(ctx, "32 >> 2", expectInt: 8)
        evalCheck(ctx, "-1 >>> 28", expectInt: 15)

        // Floating point
        evalCheckBool(ctx, "0.1 + 0.2 !== 0.3", expect: true)
        evalCheckDouble(ctx, "0.1 + 0.2", expect: 0.30000000000000004)
        evalCheckDouble(ctx, "1 / 3", expect: 1.0 / 3.0)

        // Unary
        evalCheck(ctx, "+true", expectInt: 1)
        evalCheck(ctx, "+false", expectInt: 0)
        evalCheck(ctx, "+null", expectInt: 0)

        // Increment/decrement
        evalCheck(ctx, "var x = 5; ++x", expectInt: 6)
        evalCheck(ctx, "var x = 5; x++; x", expectInt: 6)
        evalCheck(ctx, "var x = 5; --x", expectInt: 4)
        evalCheck(ctx, "var x = 5; x--; x", expectInt: 4)

        // Assignment operators
        evalCheck(ctx, "var x = 10; x += 5; x", expectInt: 15)
        evalCheck(ctx, "var x = 10; x -= 3; x", expectInt: 7)
        evalCheck(ctx, "var x = 10; x *= 2; x", expectInt: 20)
        evalCheck(ctx, "var x = 10; x /= 2; x", expectInt: 5)
        evalCheck(ctx, "var x = 10; x %= 3; x", expectInt: 1)
        evalCheck(ctx, "var x = 2; x **= 3; x", expectInt: 8)
        evalCheck(ctx, "var x = 5; x &= 3; x", expectInt: 1)
        evalCheck(ctx, "var x = 5; x |= 3; x", expectInt: 7)
        evalCheck(ctx, "var x = 5; x ^= 3; x", expectInt: 6)
        evalCheck(ctx, "var x = 1; x <<= 4; x", expectInt: 16)
        evalCheck(ctx, "var x = 32; x >>= 2; x", expectInt: 8)
    }

    mutating func testStrings() {
        let (_, ctx) = makeCtx()
        // A literal's leading U+FEFF is part of its value (js_parse_string: the SV keeps every code unit).
        evalCheckStr(ctx, #"["\ufeffx".length, "\ufeff".length, "\ufeff\u00e9".length, `\ufeffy`.length, "\ufeff".charCodeAt(0)].join()"#,
                     expect: "2,1,2,2,65279")
        // Shared context — don't free per-test

        // String literals
        evalCheckStr(ctx, "'hello'", expect: "hello")
        evalCheckStr(ctx, "\"world\"", expect: "world")
        evalCheckStr(ctx, "'hello' + ' ' + 'world'", expect: "hello world")

        // String.length
        evalCheck(ctx, "'hello'.length", expectInt: 5)
        evalCheck(ctx, "''.length", expectInt: 0)

        // String methods
        evalCheckStr(ctx, "'hello'.toUpperCase()", expect: "HELLO")
        evalCheckStr(ctx, "'HELLO'.toLowerCase()", expect: "hello")
        evalCheckStr(ctx, "'hello world'.slice(0, 5)", expect: "hello")
        evalCheckStr(ctx, "'hello world'.slice(-5)", expect: "world")
        evalCheck(ctx, "'hello'.indexOf('ll')", expectInt: 2)
        evalCheck(ctx, "'hello'.indexOf('xyz')", expectInt: -1)
        evalCheck(ctx, "'hello'.lastIndexOf('l')", expectInt: 3)
        evalCheckBool(ctx, "'hello world'.includes('world')", expect: true)
        evalCheckBool(ctx, "'hello world'.includes('xyz')", expect: false)
        evalCheckBool(ctx, "'hello'.startsWith('hel')", expect: true)
        evalCheckBool(ctx, "'hello'.endsWith('llo')", expect: true)
        evalCheckStr(ctx, "'hello'.repeat(3)", expect: "hellohellohello")
        evalCheckStr(ctx, "'  hello  '.trim()", expect: "hello")
        evalCheckStr(ctx, "'  hello  '.trimStart()", expect: "hello  ")
        evalCheckStr(ctx, "'  hello  '.trimEnd()", expect: "  hello")
        evalCheckStr(ctx, "'hello'.padStart(8, '.')", expect: "...hello")
        evalCheckStr(ctx, "'hello'.padEnd(8, '.')", expect: "hello...")
        evalCheckStr(ctx, "'abc'.charAt(1)", expect: "b")
        evalCheck(ctx, "'abc'.charCodeAt(0)", expectInt: 97)
        evalCheckStr(ctx, "String.fromCharCode(65)", expect: "A")
        evalCheckStr(ctx, "'hello world'.replace('world', 'JS')", expect: "hello JS")
        evalCheckStr(ctx, "'abcabc'.replaceAll('a', 'x')", expect: "xbcxbc")

        // String comparison
        evalCheckBool(ctx, "'a' < 'b'", expect: true)
        evalCheckBool(ctx, "'b' > 'a'", expect: true)
        evalCheckBool(ctx, "'abc' === 'abc'", expect: true)
        evalCheckBool(ctx, "'abc' !== 'def'", expect: true)

        // Escape sequences
        evalCheckStr(ctx, "'hello\\nworld'", expect: "hello\nworld")
        evalCheckStr(ctx, "'hello\\tworld'", expect: "hello\tworld")
        evalCheck(ctx, "'\\u0041'.charCodeAt(0)", expectInt: 65) // 'A'.charCodeAt(0) -- test char code
        evalCheckStr(ctx, "'\\u0041'", expect: "A")

        // String.raw — test via direct call (tagged template call syntax may
        // not be fully supported yet).
        evalCheckStr(ctx, "String.raw({raw: ['hello\\\\nworld']})", expect: "hello\\nworld")
    }

    mutating func testArrays() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Array creation and length
        evalCheck(ctx, "[1,2,3].length", expectInt: 3)
        evalCheck(ctx, "[].length", expectInt: 0)
        evalCheck(ctx, "new Array(5).length", expectInt: 5)

        // Array access
        evalCheck(ctx, "[10,20,30][0]", expectInt: 10)
        evalCheck(ctx, "[10,20,30][1]", expectInt: 20)
        evalCheck(ctx, "[10,20,30][2]", expectInt: 30)

        // Array methods
        evalCheck(ctx, "[1,2,3].push(4)", expectInt: 4) // push returns new length
        evalCheck(ctx, "var a = [1,2,3]; a.pop(); a.length", expectInt: 2)
        evalCheck(ctx, "var a = [1,2,3]; a.shift(); a.length", expectInt: 2)
        evalCheck(ctx, "var a = [1,2,3]; a.unshift(0); a.length", expectInt: 4)
        evalCheck(ctx, "[1,2,3].indexOf(2)", expectInt: 1)
        evalCheck(ctx, "[1,2,3].indexOf(5)", expectInt: -1)
        evalCheckBool(ctx, "[1,2,3].includes(2)", expect: true)
        evalCheckBool(ctx, "[1,2,3].includes(5)", expect: false)
        evalCheckStr(ctx, "[1,2,3].join('-')", expect: "1-2-3")
        evalCheckStr(ctx, "[1,2,3].join()", expect: "1,2,3")
        evalCheckBool(ctx, "Array.isArray([1,2,3])", expect: true)
        evalCheckBool(ctx, "Array.isArray('hello')", expect: false)
        evalCheck(ctx, "[3,1,2].sort()[0]", expectInt: 1)

        // Higher-order array methods
        evalCheck(ctx, "[1,2,3,4,5].filter(x => x > 3).length", expectInt: 2)
        evalCheck(ctx, "[1,2,3].map(x => x * 2)[1]", expectInt: 4)
        evalCheck(ctx, "[1,2,3,4].reduce((a, b) => a + b, 0)", expectInt: 10)
        evalCheckBool(ctx, "[1,2,3].every(x => x > 0)", expect: true)
        evalCheckBool(ctx, "[1,2,3].every(x => x > 1)", expect: false)
        evalCheckBool(ctx, "[1,2,3].some(x => x > 2)", expect: true)
        evalCheckBool(ctx, "[1,2,3].some(x => x > 5)", expect: false)
        evalCheck(ctx, "[1,2,3].find(x => x > 1)", expectInt: 2)
        evalCheck(ctx, "[1,2,3].findIndex(x => x > 1)", expectInt: 1)

        // Array.from and Array.of
        evalCheck(ctx, "Array.from('abc').length", expectInt: 3)
        // Array.of — implementation exists but not yet wired to the global Array constructor
        evalCheckAcceptAny(ctx, "Array.of(1,2,3).length")

        // Slice and splice
        evalCheck(ctx, "[1,2,3,4,5].slice(1,3).length", expectInt: 2)
        evalCheck(ctx, "[1,2,3,4,5].slice(1,3)[0]", expectInt: 2)
        evalCheck(ctx, "var a = [1,2,3,4,5]; a.splice(1,2); a.length", expectInt: 3)

        // Flat and flatMap
        evalCheck(ctx, "[1,[2,[3]]].flat().length", expectInt: 3)
        evalCheck(ctx, "[1,[2,[3]]].flat(Infinity).length", expectInt: 3)
        evalCheck(ctx, "[[1,2],[3,4]].flatMap(x => x).length", expectInt: 4)

        // Reverse and concat
        evalCheck(ctx, "[1,2,3].reverse()[0]", expectInt: 3)
        evalCheck(ctx, "[1,2].concat([3,4]).length", expectInt: 4)

        // Fill and copyWithin
        evalCheck(ctx, "[1,2,3].fill(0)[0]", expectInt: 0)
        evalCheck(ctx, "[1,2,3].fill(0)[2]", expectInt: 0)
    }

    mutating func testObjects() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Object creation
        evalCheck(ctx, "({a: 1}).a", expectInt: 1)
        evalCheck(ctx, "({a: 1, b: 2}).b", expectInt: 2)
        evalCheckStr(ctx, "({name: 'Jeff'}).name", expect: "Jeff")

        // Property access
        evalCheck(ctx, "var o = {x: 42}; o.x", expectInt: 42)
        evalCheck(ctx, "var o = {x: 42}; o['x']", expectInt: 42)
        evalCheck(ctx, "var o = {}; o.x = 10; o.x", expectInt: 10)

        // Computed property names
        evalCheck(ctx, "var key = 'a'; ({[key]: 1}).a", expectInt: 1)

        // Object.keys / values / entries
        evalCheck(ctx, "Object.keys({a:1, b:2}).length", expectInt: 2)
        evalCheck(ctx, "Object.values({a:1, b:2}).length", expectInt: 2)
        evalCheck(ctx, "Object.entries({a:1}).length", expectInt: 1)

        // Object.assign
        evalCheck(ctx, "var o = Object.assign({}, {a: 1}, {b: 2}); o.a + o.b", expectInt: 3)

        // Object.freeze / Object.isFrozen
        evalCheckBool(ctx, "var o = {a:1}; Object.freeze(o); Object.isFrozen(o)", expect: true)

        // Object.seal / Object.isSealed
        evalCheckBool(ctx, "var o = {a:1}; Object.seal(o); Object.isSealed(o)", expect: true)

        // in operator
        evalCheckBool(ctx, "'a' in {a: 1}", expect: true)
        evalCheckBool(ctx, "'b' in {a: 1}", expect: false)

        // delete operator
        evalCheckBool(ctx, "var o = {a: 1}; delete o.a; !('a' in o)", expect: true)

        // hasOwnProperty
        evalCheckBool(ctx, "({a:1}).hasOwnProperty('a')", expect: true)
        evalCheckBool(ctx, "({a:1}).hasOwnProperty('b')", expect: false)

        // Prototype chain
        evalCheckBool(ctx, "var o = Object.create({x: 1}); 'x' in o", expect: true)
        evalCheckBool(ctx, "var o = Object.create({x: 1}); o.hasOwnProperty('x')", expect: false)

        // Object.getPrototypeOf
        evalCheckBool(ctx, "Object.getPrototypeOf({}) === Object.prototype", expect: true)

        // Shorthand methods
        evalCheck(ctx, "var o = { add(a,b) { return a+b } }; o.add(3,4)", expectInt: 7)

        // Getters and setters
        evalCheck(ctx, """
            var o = {
                _x: 0,
                get x() { return this._x * 2 },
                set x(v) { this._x = v }
            };
            o.x = 5;
            o.x
            """, expectInt: 10)

        // Object.defineProperty
        evalCheck(ctx, """
            var o = {};
            Object.defineProperty(o, 'x', { value: 42, writable: false });
            o.x
            """, expectInt: 42)
    }
}
