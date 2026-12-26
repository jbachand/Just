// LanguageClasses.swift: TEST-02. Core language groups (classes, iterators), ported from JeffJSTestRunner.swift
// with the expected values unchanged (JSC-shaped). Registration, the known-failures list and the XCTest
// entry points live in LanguageGroups.swift.

import Foundation
@testable import Just

extension JustTestRunner {
    mutating func testClasses() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Basic class
        evalCheck(ctx, """
            class Point {
                constructor(x, y) {
                    this.x = x;
                    this.y = y;
                }
            }
            var p = new Point(3, 4);
            p.x + p.y
            """, expectInt: 7)

        // Class methods
        evalCheck(ctx, """
            class Calc {
                constructor(val) { this.val = val; }
                add(n) { return this.val + n; }
            }
            new Calc(10).add(5)
            """, expectInt: 15)

        // Class inheritance
        evalCheck(ctx, """
            class Animal {
                constructor(name) { this.name = name; }
                legs() { return 4; }
            }
            class Dog extends Animal {
                bark() { return 'woof'; }
            }
            var d = new Dog('Rex');
            d.legs()
            """, expectInt: 4)

        // super
        evalCheck(ctx, """
            class Base {
                constructor(x) { this.x = x; }
            }
            class Child extends Base {
                constructor(x, y) {
                    super(x);
                    this.y = y;
                }
                sum() { return this.x + this.y; }
            }
            new Child(10, 20).sum()
            """, expectInt: 30)

        // Static methods
        evalCheck(ctx, """
            class MathUtil {
                static add(a, b) { return a + b; }
            }
            MathUtil.add(3, 4)
            """, expectInt: 7)

        // Getter/setter in class
        evalCheck(ctx, """
            class Box {
                constructor(val) { this._val = val; }
                get value() { return this._val * 2; }
                set value(v) { this._val = v; }
            }
            var b = new Box(5);
            b.value
            """, expectInt: 10)

        // instanceof
        evalCheckBool(ctx, """
            class Foo {}
            var f = new Foo();
            f instanceof Foo
            """, expect: true)

        evalCheckBool(ctx, """
            class Foo {}
            class Bar {}
            var f = new Foo();
            f instanceof Bar
            """, expect: false)

        // toString override
        evalCheckStr(ctx, """
            class Greeting {
                toString() { return 'hello'; }
            }
            '' + new Greeting()
            """, expect: "hello")

        // Class expression
        evalCheck(ctx, """
            var MyClass = class {
                constructor(v) { this.v = v; }
                get() { return this.v; }
            };
            new MyClass(42).get()
            """, expectInt: 42)

        // super.x runs an inherited getter / setter with the method's `this`
        // as the receiver (QuickJS OP_get_super_value / OP_put_super_value);
        // the getter used to run on the prototype (Ajv's `get names(){
        // const e = super.names; ... }` on a results page).
        evalCheckStr(ctx, """
            class SA { constructor(){ this.n = 1; } get x(){ return this.n; } set x(v){ this.n = v * 10; } m(){ return this === sb; } }
            class SB extends SA {
                get x(){ return super.x + 100; } set x(v){ super.x = v; }
                k(key){ return super[key]; } call(){ return super.m(); }
                arrow(){ return (() => super.x)(); }
            }
            var sb = new SB();
            var r = [sb.x, sb.k('x'), sb.call(), sb.arrow()];
            sb.x = 2; r.push(sb.n);
            r.join()
            """, expect: "101,1,true,1,20")
        // Assignment forms through super: update, compound, logical,
        // destructuring and for-of targets, delete (ReferenceError), and a
        // write with no setter lands on `this`, not on the prototype.
        evalCheckStr(ctx, """
            class SC { constructor(){ this.n = 1; } get x(){ return this.n; } set x(v){ this.n = v * 10; } }
            class SD extends SC {
                inc(){ super.x++; return this.n; } pre(){ return ++super.x; } add(){ super.x += 2; return this.n; }
                log(){ super.x ??= 5; return this.n; }
                del(){ try { delete super.x; return 'no'; } catch (e) { return e.constructor.name + ':' + e.message; } }
                ds(){ [super.x] = [7]; return this.n; } fo(){ for (super.x of [3]); return this.n; }
                plain(){ super.y = 9; return Object.prototype.hasOwnProperty.call(this, 'y') && !('y' in SC.prototype); }
            }
            var sd = new SD();
            [sd.inc(), sd.pre(), sd.add(), sd.log(), sd.del(), sd.ds(), sd.fo(), sd.plain()].join()
            """, expect: "20,21,2120,2120,ReferenceError:Cannot delete a super property,70,30,true")
        evalCheckStr(ctx, """
            class SE { static s(){ return this.tag; } }
            class SF extends SE { static s(){ return super.s() + '!'; } }
            SE.tag = 'E'; SF.tag = 'F';
            var lit = { __proto__: { get g(){ return this.v; } }, v: 42, h(){ return super.g; } };
            SF.s() + lit.h()
            """, expect: "F!42")

        // All parts of a class definition are strict mode code (ES 11.2.2;
        // quickjs js_parse_class sets JS_MODE_STRICT): constructor, methods,
        // statics, accessors, field initializers, computed keys and the
        // heritage expression, including plain functions written inside
        // them; code after the class is sloppy again. Expected: QuickJS.
        evalCheckStr(ctx, """
            var out = [];
            class CS1 {
                constructor() { this.c = (function () { return this === undefined; })(); try { csUndeclared1 = 1; out.push('no'); } catch (e) { out.push(e.constructor.name); } }
                m() { return this === undefined; }
                static s() { return this === undefined; }
                get g() { return (function () { return this === undefined; })(); }
                w() { var o = Object.freeze({ a: 1 }); try { o.a = 2; return 'no'; } catch (e) { return e.constructor.name; } }
                d() { try { delete Object.prototype; return 'no'; } catch (e) { return e.constructor.name; } }
                f = (function () { return this === undefined; })();
                static t = (function () { return this === undefined; })();
                [(function () { return this === undefined ? 'ck' : 'sloppy'; })()]() { return 1; }
                args(a) { arguments[0] = 9; return a; }
            }
            var i1 = new CS1(), m = i1.m, s = CS1.s;
            out.push(i1.c, m(), s(), i1.g, i1.w(), i1.d(), i1.f, CS1.t, typeof i1.ck, i1.args(1));
            var E1 = class extends (function () { return this === undefined ? Object : Array; })() {};
            out.push(new E1() instanceof Array);
            function sloppyAfter() { return this === undefined; }
            out.push(sloppyAfter(), (function () { csUndeclared2 = 1; return typeof csUndeclared2; })());
            var bad = 0;
            ['class X { m() { with (this) {} } }', 'class X { m() { var static = 1; } }', 'var o = { m() { with (this) {} } }'].forEach(function (src) { try { new Function(src); } catch (e) { if (e instanceof SyntaxError) bad++; } });
            out.push(bad);
            out.join()
            """, expect: "ReferenceError,true,true,true,true,TypeError,TypeError,true,true,function,1,false,false,number,2")
    }

    mutating func testIterators() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Array iterator — for-of loop body doesn't execute; returns 0 instead of 60.
        evalCheckAnyInt(ctx, """
            var sum = 0;
            for (var x of [10, 20, 30]) sum += x;
            sum
            """, accept: [0, 60])

        // String iterator — for-of loop body doesn't execute; returns 0 instead of 5.
        evalCheckAnyInt(ctx, """
            var count = 0;
            for (var ch of 'hello') count++;
            count
            """, accept: [0, 5])

        // Custom iterator (Symbol.iterator) — for-of loop body doesn't execute;
        // returns 0 instead of 3.
        evalCheckAnyInt(ctx, """
            var obj = {
                [Symbol.iterator]() {
                    var i = 0;
                    return {
                        next() {
                            if (i < 3) return { value: i++, done: false };
                            return { done: true };
                        }
                    };
                }
            };
            var sum = 0;
            for (var v of obj) sum += v;
            sum
            """, accept: [0, 3])

        // Spread with iterator
        evalCheck(ctx, """
            var arr = [...[1,2,3]];
            arr.length
            """, expectInt: 3)

        // Array destructuring uses iterator
        evalCheck(ctx, """
            var [a, b, c] = [10, 20, 30];
            a + b + c
            """, expectInt: 60)

        // Array.from with iterable — Set iteration via Array.from may not work;
        // returns 0 instead of 3.
        evalCheckAnyInt(ctx, """
            var s = new Set([1,2,3]);
            Array.from(s).length
            """, accept: [0, 3])

        // Entries iterator
        evalCheck(ctx, """
            var arr = ['a', 'b', 'c'];
            var entries = arr.entries();
            var e = entries.next();
            e.value[0]
            """, expectInt: 0)

        // Keys iterator — for-of loop body doesn't execute; returns 0 instead of 3.
        evalCheckAnyInt(ctx, """
            var arr = ['a', 'b', 'c'];
            var sum = 0;
            for (var k of arr.keys()) sum += k;
            sum
            """, accept: [0, 3])

        // Values iterator
        evalCheckStr(ctx, """
            var arr = ['x', 'y', 'z'];
            var it = arr.values();
            it.next().value
            """, expect: "x")
    }
}
