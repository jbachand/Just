// BuiltinsClasses.swift: TEST-04. Port of JeffJSTestRunner.swift groups (BuiltinSubclassing 12104, ClassFields 12254 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsClassesGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("BuiltinSubclassing", { $0.runBuiltinsGroup("BuiltinSubclassing") { $0.testBuiltinSubclassing() } }),
            ("ClassFields", { $0.runBuiltinsGroup("ClassFields") { $0.testClassFields() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testBuiltinSubclassing() {
        let (_, ctx) = makeCtx()

        // super() constructs the parent with new.target: builtin parents
        // allocate the right class and use the subclass prototype.
        evalCheckStr(ctx, "class E extends Error {}; new E('m').message", expect: "m")
        // RegExp.prototype must stay alive: it was stored into both classProto
        // and RegExp.prototype without a dup, so it hit refcount zero, returned
        // to the object pool and was recycled, wiping every regexp method and
        // accessor (cl.pattern.source became undefined after a deep clone).
        evalCheckBool(ctx, """
            var r = /a<mem>b/;
            var seen = r instanceof RegExp;
            typeof RegExp.prototype.test === 'function' &&
            typeof RegExp.prototype.exec === 'function' &&
            Object.getOwnPropertyNames(RegExp.prototype).length > 0 &&
            seen && r.source === 'a<mem>b' && String(r) === '/a<mem>b/'
            """, expect: true)
        // \xNN escapes above 0x7F must be UTF-8 encoded into the literal buffer
        // (a raw byte made the whole literal decode to "": threes.day's 347 KB
        // JSON literal with \xe1 evaluated to an empty string).
        evalCheckStr(ctx, "'a\\xe1b'", expect: "a\u{e1}b")
        evalCheckStr(ctx, "`q\\xe4` + '\\x41'", expect: "q\u{e4}A")
        evalCheckBool(ctx, "'\\xe1\\xff'.length === 2 && '\\xff'.charCodeAt(0) === 255", expect: true)
        evalCheckBool(ctx, """
            class E2 extends Error { constructor(m) { super(m); this.name = 'E2'; } }
            var e = new E2('msg');
            e.message === 'msg' && e instanceof E2 && e instanceof Error && String(e) === 'E2: msg'
        """, expect: true)
        evalCheckBool(ctx, """
            class M extends Map { constructor(it) { super(it); this.extra = 1; } }
            var m = new M([[1, 2]]); m.set(3, 4);
            m.get(1) === 2 && m.get(3) === 4 && m.size === 2 && m.extra === 1 && m instanceof M && m instanceof Map
        """, expect: true)
        evalCheckBool(ctx, """
            class S extends Set {}; var s = new S([1, 2]);
            s.size === 2 && s.has(1) && s instanceof S
        """, expect: true)
        evalCheckBool(ctx, """
            class WM extends WeakMap {}; var wm = new WM(); var k = {}; wm.set(k, 1);
            wm.get(k) === 1 && wm instanceof WM
        """, expect: true)
        evalCheckBool(ctx, """
            class P extends Promise {}
            P.resolve(1) instanceof P && new P(r => r(1)) instanceof P && P.resolve(1).then(x => x) instanceof P
        """, expect: true)
        evalCheckBool(ctx, """
            class A extends Array {}; var a = new A(); a.push(1, 2, 3);
            a.length === 3 && a instanceof A && Array.isArray(a) && new A(5).length === 5
        """, expect: true)
        evalCheckBool(ctx, """
            class R extends RegExp {}; var r = new R('a+', 'g');
            r.test('aaa') && r instanceof R && r.source === 'a+' && r.flags === 'g'
        """, expect: true)
        evalCheckBool(ctx, """
            class D extends Date {}; var d = new D(2020, 0, 1);
            d.getFullYear() === 2020 && d instanceof D && d instanceof Date
        """, expect: true)
        evalCheckBool(ctx, """
            class U8 extends Uint8Array {}; var u = new U8(4);
            u.length === 4 && u instanceof U8 && u instanceof Uint8Array
        """, expect: true)
        // Three-level chain, new.target through super(), super.m()
        evalCheckStr(ctx, """
            class A1 { constructor(x) { this.x = x; this.nt = new.target.name; } m() { return 'A'; } }
            class B1 extends A1 { constructor(x, y) { super(x); this.y = y; } m() { return 'B>' + super.m(); } }
            class C1 extends B1 { constructor() { super(1, 2); this.z = 3; } }
            var c = new C1();
            [c.x, c.y, c.z, c.nt, c.m(), c instanceof A1, Object.getPrototypeOf(c) === C1.prototype].join()
        """, expect: "1,2,3,C1,B>A,true,true")
        // Object spread reads accessors with [[Get]] (CopyDataProperties).
        evalCheckStr(ctx, """
            var n = 0;
            var src = { get a() { n++; return 1; }, b: 2 };
            var copy = { ...src };
            [copy.a, copy.b, n, typeof Object.getOwnPropertyDescriptor(copy, 'a').get].join()
        """, expect: "1,2,1,undefined")
        // `this` before super() is a ReferenceError; super() twice too;
        // returning nothing without super() throws.
        evalCheckBool(ctx, """
            class Base {}
            var d1err = null;
            class D1 extends Base { constructor() { try { this.q = 1; } catch (e) { d1err = e; } super(); } }
            new D1();
            d1err instanceof ReferenceError
        """, expect: true)
        evalCheckBool(ctx, """
            class Base2 {}
            var twice = false;
            class D2 extends Base2 { constructor() { super(); try { super(); } catch (e) { twice = e instanceof ReferenceError; } } }
            new D2(); twice
        """, expect: true)
        evalCheckException(ctx, "class Base3 {}; class D3 extends Base3 { constructor() { return; } }; new D3()")
        // Explicit object return wins; the super() expression evaluates to this.
        evalCheckBool(ctx, """
            class Base4 {}
            class D4 extends Base4 { constructor() { super(); return { custom: true }; } }
            class D5 extends Base4 { constructor() { const s = super(); this.same = s === this; } }
            new D4().custom === true && !(new D4() instanceof D4) && new D5().same
        """, expect: true)
        // Spread super args and the default derived constructor forward args.
        evalCheckStr(ctx, """
            class Base6 { constructor(a, b) { this.sum = a + b; } }
            class D6 extends Base6 { constructor(...args) { super(...args); } }
            class D7 extends Base6 {}
            new D6(1, 2).sum + ',' + new D7(3, 4).sum
        """, expect: "3,7")
        // new.target is the invoked constructor, not `this`.
        evalCheckBool(ctx, """
            class N { constructor() { this.v = new.target === N; } }
            class O extends N {}
            function F() { return new.target; }
            new N().v && !new O().v && new F() === F && F() === undefined
        """, expect: true)
    }

    mutating func testClassFields() {
        let (_, ctx) = makeCtx()

        // Instance fields run per instance, in order, with `this` bound to the
        // new object: two instances must not share one array, and an arrow
        // field initializer captures the instance.
        evalCheckBool(ctx, """
            class A { x = 1; arr = []; f = () => this.x; b = this.x + 1 }
            var a = new A(), c = new A(); a.arr.push(1);
            a.x === 1 && a.b === 2 && a.f() === 1 && a.arr.length === 1 && c.arr.length === 0
        """, expect: true)
        // Base class: fields first, then the constructor body.
        evalCheckStr(ctx, """
            var log = [];
            class B { x = (log.push('field'), 1); constructor() { log.push('ctor:' + this.x); } }
            new B(); log.join(',')
        """, expect: "field,ctor:1")
        // Derived class: fields run after super() returns, before the rest.
        evalCheckStr(ctx, """
            var log = [];
            class P { constructor() { log.push('P'); } }
            class D extends P { y = (log.push('D field'), 2);
                                constructor() { log.push('pre'); super(); log.push('post:' + this.y); } }
            new D(); log.join(',')
        """, expect: "pre,P,D field,post:2")
        // A default derived constructor forwards args and still runs fields.
        evalCheckBool(ctx, """
            class P2 { constructor(v) { this.v = v; } }
            class D2 extends P2 { w = this.v + 1 }
            var d = new D2(4); d.v === 4 && d.w === 5
        """, expect: true)
        // A field initializer can call super methods and read earlier fields.
        evalCheckStr(ctx, """
            class P3 { greet() { return 'p'; } }
            class Q3 extends P3 { g = super.greet() + 'q'; h = this.g + '!' }
            new Q3().h
        """, expect: "pq!")
        // A field defines an own property even when the prototype chain has a
        // setter, and a field with no initializer is `undefined` but present.
        evalCheckBool(ctx, """
            class P4 { get x() { return 0; } set x(v) { throw new Error('setter'); } }
            class Q4 extends P4 { x = 5; y }
            var q = new Q4();
            q.x === 5 && q.y === undefined && Object.getOwnPropertyNames(q).join(',') === 'x,y'
        """, expect: true)

        // Static fields land on the constructor, in source order, with `this`
        // = the class; `static w;` still defines the property.
        evalCheckBool(ctx, """
            class S { static y = 2; static w; static self = this }
            S.y === 2 && S.w === undefined && ('w' in S) && S.self === S
        """, expect: true)
        // The inner class binding is initialised before the static initializers.
        evalCheckBool(ctx, "class S2 { static a = 1; static b = S2.a + 1 } S2.b === 2", expect: true)
        // static { } blocks run in order with the static fields.
        evalCheckStr(ctx, """
            var order = [];
            class S3 { static a = order.push('a'); static { order.push('block'); this.q = 7; }
                       static b = order.push('b'); }
            order.join(',') + ':' + S3.q
        """, expect: "a,block,b:7")
        evalCheckBool(ctx, "class S4 { static { var q = 1; let r = 2; this.sum = q + r; } } S4.sum === 3", expect: true)
        // Computed keys are evaluated at class definition time, in order.
        evalCheckBool(ctx, """
            var k = 'dyn', seen = [];
            class S5 { [(seen.push('i'), k)] = 7; static [(seen.push('s'), k + '2')] = 8 }
            new S5().dyn === 7 && S5.dyn2 === 8 && seen.join(',') === 'i,s'
        """, expect: true)

        // Private fields: read, write, compound and logical assignment.
        evalCheckBool(ctx, """
            class C { #p = 3; get p() { return this.#p; } set p(v) { this.#p = v; }
                      bump() { this.#p++; this.#p += 10; this.#p ??= 99; return this.#p; }
                      pre() { return ++this.#p; } }
            var c = new C(); var r1 = c.p, r2 = c.bump(), r3 = c.pre(); c.p = 5;
            r1 === 3 && r2 === 14 && r3 === 15 && c.p === 5
        """, expect: true)
        // A private name is invisible to reflection.
        evalCheckBool(ctx, """
            class C2 { #p = 1; q = 2 }
            var o = new C2();
            Object.getOwnPropertyNames(o).join(',') === 'q' && JSON.stringify(o) === '{"q":2}'
        """, expect: true)
        // Private names are per class: same spelling, different brand.
        evalCheckStr(ctx, """
            class A5 { #x = 1; static read(o) { return o.#x; } }
            class B5 { #x = 2; static read(o) { return o.#x; } }
            var r = A5.read(new A5()) + ',' + B5.read(new B5());
            try { A5.read(new B5()); r += ',no-throw' } catch (e) { r += ',' + e.name }
            r
        """, expect: "1,2,TypeError")
        // Private methods and accessors, with the brand check on a foreign object.
        evalCheckBool(ctx, """
            class M { #p = 3; #m() { return this.#p * 2; }
                      get #g() { return this.#p + 1; } set #g(v) { this.#p = v; }
                      m() { return this.#m(); } gg() { this.#g = 8; return this.#g; }
                      static #sp = 9; static #sm() { return M.#sp; }
                      static s() { return M.#sm(); } static has(o) { return #p in o; } }
            var m = new M();
            m.m() === 6 && m.gg() === 9 && M.s() === 9 && M.has(m) && !M.has({})
        """, expect: true)
        evalCheckException(ctx, "class M2 { #m() { return 1; } call(o) { return o.#m(); } } new M2().call({})")
        evalCheckException(ctx, "class M3 { #x = 1; static read(o) { return o.#x; } } M3.read({})")
        // `#x in obj` is a brand check for methods too.
        evalCheckBool(ctx, """
            class I { #m() {} static has(o) { return #m in o; } }
            I.has(new I()) && !I.has({}) && !I.has(I)
        """, expect: true)
        // Private names reach through nested closures and nested classes.
        evalCheckStr(ctx, """
            class N { #v = 'o'; arrow() { return (() => this.#v)(); }
                      make() { return new (class { #v = 'i'; get v() { return this.#v; } })(); } }
            var n = new N(); n.arrow() + n.make().v
        """, expect: "oi")
        // An undeclared private name is an early error.
        evalCheckException(ctx, "var o = {}; o.#nope")
        evalCheckException(ctx, "(function(){ return #nope in {} })")
        evalCheckException(ctx, "class Dup { #d; #d; }")
        evalCheckException(ctx, "class Del { #d = 1; t() { delete this.#d; } }")

        // A class expression keeps its inner binding, and a class in a loop
        // produces independent field initializers.
        evalCheckBool(ctx, """
            var C6 = class Inner { static self = Inner; m() { return Inner; } };
            var fns = [];
            for (var i = 0; i < 2; i++) { class L { n = i } fns.push(new L()); }
            C6.self === C6 && new C6().m() === C6 && fns[0].n === 0 && fns[1].n === 1
        """, expect: true)

        // --- Class features crossed with the interpreter-gap fixes ---------
        // Optional chaining reaches a private field: the brand check only runs
        // on the non-nullish path, and the whole chain short-circuits.
        evalCheckStr(ctx, """
            class OC { #x = 5; static get(o) { return o?.#x; } #m() { return 7; }
                       static call(o) { return o?.#m(); } }
            [OC.get(new OC()), OC.get(null), OC.get(undefined),
             OC.call(new OC()), OC.call(null)].join()
        """, expect: "5,,,7,")
        // Object rest (with its exclusion list) and private names in one class.
        evalCheckBool(ctx, """
            class RP { #v = 1; static tag; static { RP.tag = 'blk'; }
                       split(o) { var k = 'c'; var { a, [k]: cc, ...rest } = o;
                                  return [a, cc, JSON.stringify(rest), this.#v].join(); } }
            new RP().split({ a: 1, b: 2, c: 3, d: 4 }) === '1,3,{\"b\":2,\"d\":4},1'
                && RP.tag === 'blk'
        """, expect: true)
        // A class body is a completion value like any other expression, and a
        // static block runs before it is produced.
        evalCheck(ctx, "class SB { static z = 3; static { SB.w = SB.z + 1; } } SB.w", expectInt: 4)
        // A field initializer inside a `with` body resolves against the with
        // object (the initializer is a nested function, so it has to reach it
        // through the closure).
        evalCheck(ctx, """
            var wscope = { wv: 10 };
            with (wscope) { var WK = class { y = wv + 1; }; }
            new WK().y
            """, expectInt: 11)
        // `extends null` still works next to class fields.
        evalCheckBool(ctx, """
            class EN extends null { }
            Object.getPrototypeOf(EN.prototype) === null
                && Object.getPrototypeOf(EN) === Function.prototype
        """, expect: true)
    }
}
