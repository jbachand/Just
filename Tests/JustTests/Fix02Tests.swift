// Fix02Tests.swift — FIX-02 engine gaps: (1) a tree shape the cycle collector retires released nothing it owned:
// `function C(){} JSON.stringify(new C())` (or a for-in over `new C()`) left the enum cache of C's instance shape
// (a key-list payload record + the cache block), and retired shapes kept their key buffers and lookup tables, on
// every run of the script; (2) OrdinaryCallBindThis: a sloppy function called with a primitive `this` boxes it
// (ToObject) once per activation, null / undefined -> the realm's global; strict code keeps it. Expected values are
// the system jsc's (each case evaluated as global code in a fresh jsc). JUST_POISON=1 runs every case on a poisoning heap.

import XCTest
@testable import Just

final class Fix02Tests: XCTestCase {

    private static func eval(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }

    private static func withContext<T>(options: JustOptions = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment),
                                       _ body: (JustRuntime, JustContext) -> T) -> T {
        let rt = JustRuntime(options: options)
        defer { rt.teardown() }
        return body(rt, rt.newContext())
    }

    // MARK: 1 — retired shapes release what they own

    /// The reported snippets, run N times on one runtime with the collector between runs: the payload count, the
    /// census keys and the shapes' key capacity stay flat once warm, while shapes do get retired.
    func testRetiredShapeEnumCacheFreed() {
        let many = (0..<12).map { "this.p\($0) = \($0);" }.joined()
        let srcs = [
            "function C(){} JSON.stringify(new C())",
            "function C(){} var n = 0; for (var k in new C()) n++; n",
            "function C(){ this.a = 1; this.b = 2 } JSON.stringify(new C())",
            "function C(){ this.a = 1; this.b = 2 } var s = ''; for (var k in new C()) s += k; s",
            "function C(){ \(many) } JSON.stringify(new C()).length",                       // > 8 keys: lookup table
            "function C(){ \(many) } var n = 0; for (var k in new C()) n++; n",
            "function C(){ this.x = 1 } var o = new C(); Object.freeze(o); JSON.stringify(o)",  // sibling shape
            "(function(){ function C(){ this.a = 1 } return JSON.stringify(new C()) })()",
        ]
        for src in srcs {
            Self.withContext { rt, ctx in
                let h = rt.heap
                var results: [String] = []
                func round() { results.append(Self.eval(ctx, src)); _ = rt.collectGarbage() }
                for _ in 0..<3 { round() }
                let pay = justPayloadLive, keys = justCensusKeys(h), cap = justShapeStats(h).keyCapacity
                let retired = h.pointee.cycleShapesRetired
                for _ in 0..<20 { round() }
                XCTAssertEqual(justPayloadLive, pay, "payload records: \(src)")
                let g = JustHeapCensus.grew(from: keys, to: justCensusKeys(h))
                XCTAssertTrue(g.isEmpty, "\(src): \(g.prefix(4))")
                XCTAssertEqual(justShapeStats(h).keyCapacity, cap, "key capacity: \(src)")
                XCTAssertGreaterThan(h.pointee.cycleShapesRetired, retired, "no shape retired: \(src)")
                XCTAssertEqual(h.pointee.cycleZombies, 0, src)
                XCTAssertEqual(Set(results).count, 1, "\(src): \(Set(results))")
                XCTAssertFalse(results[0].hasPrefix("THROW"), "\(src): \(results[0])")
            }
        }
    }

    /// A retired shape keeps only its record: no enum cache, no keys, no table (census and teardown walk it safely).
    func testRetiredShapeIsEmptied() {
        Self.withContext { rt, ctx in
            let h = rt.heap
            let many = (0..<12).map { "this.p\($0) = \($0);" }.joined()
            _ = Self.eval(ctx, "var C = function(){ \(many) }; var o = new C(); JSON.stringify(o); for (var k in o) {}")
            let before = Set(h.pointee.allShapes.map { UInt(bitPattern: $0) })
            _ = Self.eval(ctx, "C = undefined; o = undefined; 0")
            _ = rt.collectGarbage()
            var retired = 0
            for s in h.pointee.allShapes where s.pointee.proto == nil && before.contains(UInt(bitPattern: s)) && s.pointee.classKey == 0 {
                if s.pointee.enumCache == nil && s.pointee.atoms == nil && s.pointee.hash == nil && s.pointee.count == 0 { retired += 1 }
            }
            XCTAssertGreaterThanOrEqual(retired, 13)                    // root + 12 adds over C.prototype
            XCTAssertGreaterThanOrEqual(h.pointee.cycleShapesRetired, 13)
            XCTAssertEqual(Self.eval(ctx, "function D(){ this.a = 1 } JSON.stringify(new D())"), "{\"a\":1}")
        }
    }

    // MARK: 2 — sloppy primitive `this`

    /// (source, jsc's result) — `Tools`-free capture: each line evaluated as global code in a fresh system jsc.
    static let thisCases: [(String, String)] = [
        ("function f(){return typeof this} f.call('ab')", "object"),
        ("function f(){return typeof this} f.call(1)", "object"),
        ("function f(){return typeof this} f.call(1.5)", "object"),
        ("function f(){return typeof this} f.call(true)", "object"),
        ("function f(){return typeof this} f.call(Symbol('s'))", "object"),
        ("function f(){return typeof this} f.call(10n)", "object"),
        ("function f(){return this === globalThis} f.call(undefined)", "true"),
        ("function f(){return this === globalThis} f.call(null)", "true"),
        ("function f(){return this === globalThis} f()", "true"),
        ("function f(){'use strict'; return typeof this} f.call('ab')", "string"),
        ("function f(){'use strict'; return this} f.call(undefined)", "undefined"),
        ("function f(){'use strict'; return this} f.call(null)", "null"),
        ("function f(){'use strict'; return this} f.call(5)", "5"),
        ("var o = {}; function f(){return this} f.call(o) === o", "true"),
        ("function f(){return this} var b = f.call('ab'); [b instanceof String, b.length, b + '', Object.prototype.toString.call(b)].join()", "true,2,ab,[object String]"),
        ("function f(){return this} var b = f.call(7); [b instanceof Number, b + 1, Object.prototype.toString.call(b)].join()", "true,8,[object Number]"),
        ("function f(){return this} var b = f.call(false); [b instanceof Boolean, Object.prototype.toString.call(b), b.valueOf()].join()", "true,[object Boolean],false"),
        ("function f(){return this} var b = f.call(Symbol.iterator); [typeof b, Object.prototype.toString.call(b), b.valueOf() === Symbol.iterator].join()", "object,[object Symbol],true"),
        ("function f(){return this} var b = f.call(3n); [typeof b, Object.prototype.toString.call(b), b.valueOf() === 3n].join()", "object,[object BigInt],true"),
        ("function f(){return this === this} f.call('ab')", "true"),
        ("function f(){var a = this; var b = this; return a === b} f.call('ab')", "true"),
        ("function f(){return [this, this]} var r = f.call('ab'); r[0] === r[1]", "true"),
        ("function f(){return this} f.call('ab') === f.call('ab')", "false"),
        ("String.prototype.m = function(){ return typeof this }; 'ab'.m()", "object"),
        ("String.prototype.m = function(){ 'use strict'; return typeof this }; 'ab'.m()", "string"),
        ("Number.prototype.m = function(){ return typeof this }; (5).m()", "object"),
        ("Boolean.prototype.m = function(){ return this instanceof Boolean }; true.m()", "true"),
        ("String.prototype.m = function(){ return this.length }; 'abc'.m()", "3"),
        ("String.prototype.m = function(){ return this.toUpperCase() }; 'abc'.m()", "ABC"),
        ("Object.defineProperty(String.prototype, 'g', {get(){ return typeof this }, configurable: true}); 'ab'.g", "object"),
        ("Object.defineProperty(String.prototype, 'g', {get(){ 'use strict'; return typeof this }, configurable: true}); 'ab'.g", "string"),
        ("Object.defineProperty(Number.prototype, 'g', {get(){ return typeof this }, configurable: true}); (1).g", "object"),
        ("Object.defineProperty(Number.prototype, 'g', {get(){ 'use strict'; return typeof this }, configurable: true}); (1).g", "number"),
        ("Object.defineProperty(String.prototype, 's', {set(v){ this.seen = typeof this }, configurable: true}); var x = 'ab'; x.s = 1; String.prototype.seen", "undefined"),
        ("function f(){ this.n = 1; return this.n } f.call('ab')", "1"),
        ("function f(){ this.n = (this.n | 0) + 2; return this.n } f.call('ab')", "2"),
        ("function f(){ this.n += 2; return this.n } f.call(5)", "NaN"),
        ("function f(){ return this.length } f.call('abcd')", "4"),
        ("function f(){ return this.x } f.call(1)", "undefined"),
        ("function f(){ return this.toFixed(1) } f.call(1.25)", "1.3"),
        ("function f(){ return (() => typeof this)() } f.call('ab')", "object"),
        ("function f(){ return (() => this)() === this } f.call('ab')", "true"),
        ("function f(){ return eval('typeof this') } f.call('ab')", "object"),
        ("function* g(){ yield typeof this; yield this.length } var it = g.call('abc'); [it.next().value, it.next().value].join()", "object,3"),
        ("var log = []; async function f(){ log.push(typeof this) } f.call('ab'); log.join()", "object"),
        ("function f(){ return typeof this } [1,2].map(f, 'ab').join()", "object,object"),
        ("function f(){ return typeof this } [1].map(f).join()", "object"),
        ("function f(){ return typeof this } Reflect.apply(f, 7, [])", "object"),
        ("function f(){ return typeof this } f.bind('x')()", "object"),
        ("function f(){ return typeof this } f.apply(true)", "object"),
        ("var o = { m(){ return typeof this } }; o.m.call('ab')", "object"),
        ("class A { m(){ return typeof this } } A.prototype.m.call('ab')", "string"),
        ("function f(){ return Object.getPrototypeOf(this) === String.prototype } f.call('ab')", "true"),
        ("function f(){ return this.constructor === Symbol } f.call(Symbol())", "true"),
        ("function f(){ var s = 0; for (var i = 0; i < 3; i++) s += this.length; return s } f.call('abcd')", "12"),
        ("function f(){ return typeof this } for (var i = 0, r = ''; i < 3; i++) r += f.call(i); r", "objectobjectobject"),
        ("String.prototype.g = function*(){ yield typeof this; yield this.length }; var it = 'abc'.g(); [it.next().value, it.next().value].join()", "object,3"),
        ("var log = []; String.prototype.am = async function(){ log.push(typeof this); await 0; log.push(this.length) }; 'abcd'.am(); log.join()", "object"),
        ("String.prototype.inc = function(){ this.n = 1; this.n = this.n + 1; return this.n }; 'ab'.inc()", "2"),
        ("Number.prototype.inc = function(){ this.k = 3; this.k = this.k * 2; return this.k }; var r = 0; for (var i = 0; i < 5; i++) r += (i).inc(); r", "30"),
        ("String.prototype.len = function(){ return this.length }; var r = 0; for (var i = 0; i < 5; i++) r += 'abc'.len(); r", "15"),
        ("String.prototype.self = function(){ return this }; var a = 'ab'.self(); [typeof a, a == 'ab', a === 'ab'].join()", "object,true,false"),
        ("function f(){ return typeof this } var o = { f: f }; [o.f(), f.call(1), f.call(o)].join()", "object,object,object"),
        ("function f(){ 'use strict'; return this.length } f.call('abc')", "3"),
    ]

    func testSloppyPrimitiveThis() {
        for (src, want) in Self.thisCases {
            XCTAssertEqual(Self.withContext { _, ctx in Self.eval(ctx, src) }, want, src)
        }
    }

    /// The same table with the compiler passes off (borrow / fusion / escape / register form): pushThis instead of
    /// pushThisB, no thisFieldArith / retThisField.
    func testSloppyPrimitiveThisPassesOff() {
        for (name, passes) in JustPassesOff.configs {
            let o = JustPassesOff.options(passes)
            let probe = Self.withContext(options: o) { rt, _ -> String in
                JustPassesOff.assertTookEffect(rt.heap, passes, name)
                var out = ""
                _ = try? JustNewFront.compileScript("function f(){ return this.x }", heap: rt.heap, dump: true, dumpOut: &out)
                return out
            }
            if !passes.fuse { XCTAssertFalse(probe.contains("retThisField"), "\(name): \(probe)") }
            for (src, want) in Self.thisCases {
                XCTAssertEqual(Self.withContext(options: o) { _, ctx in Self.eval(ctx, src) }, want, "\(name): \(src)")
            }
        }
    }

    /// The fused statement ops see a sloppy primitive `this` (FIX-01 left them unsupported): `this.f op= b` and
    /// `return this.f` from a method called on a primitive, warm (ICs filled) and cold.
    func testFusedThisOpsOnPrimitives() {
        let rows: [(String, String)] = [
            ("String.prototype.inc = function(){ this.n = 1; this.n += 1; return this.n }; var r = 0; for (var i = 0; i < 50; i++) r += 'ab'.inc(); r", "100"),
            ("Number.prototype.len = function(){ return this.x }; Number.prototype.x = 7; var r = 0; for (var i = 0; i < 50; i++) r += (i).len(); r", "350"),
            ("String.prototype.len = function(){ return this.length }; var r = 0; for (var i = 0; i < 50; i++) r += 'abc'.len(); r", "150"),
            ("function f(){ this.n = 3; this.n *= 2; return this.n } var r = 0; for (var i = 0; i < 50; i++) r += f.call(i); r", "300"),
            ("function f(){ return this.length } var r = 0; for (var i = 0; i < 50; i++) r += f.call('abcd'); r", "200"),
        ]
        for (src, want) in rows { XCTAssertEqual(Self.withContext { _, ctx in Self.eval(ctx, src) }, want, src) }
        // the fusions are present in the compiled code (otherwise this test would not reach those arms)
        let d = Self.withContext { rt, _ -> String in
            var out = ""
            _ = try? JustNewFront.compileScript(rows[0].0 + "; " + rows[2].0, heap: rt.heap, dump: true, dumpOut: &out)
            return out
        }
        XCTAssertTrue(d.contains("thisFieldArith"), d)
        XCTAssertTrue(d.contains("retThisField"), d)
    }

    /// Boxes are owned exactly once: every case again three times in ONE runtime, nothing outlives a round.
    func testSloppyPrimitiveThisNoLeaks() {
        Self.withContext { rt, ctx in
            func run(_ c: String) { _ = Self.eval(ctx, "(function(){ try { \(c)\n} catch (e) {} })()") }
            func round() { for (c, _) in Self.thisCases { run(c) }; _ = ctx.drainMicrotasks(); _ = rt.collectGarbage() }
            round()
            let live = rt.stats.liveObjects, pay = justPayloadLive
            round(); round()
            XCTAssertEqual(rt.stats.liveObjects, live)
            XCTAssertEqual(justPayloadLive, pay)
            XCTAssertEqual(rt.heap.pointee.cycleZombies, 0)
        }
    }

    /// Strict code keeps a primitive `this` (no box sneaks in): `this.f` is GetV on it, including through the fused
    /// `retThisField` / `thisFieldArith` (FIX-01 threw "not an object" there), and a write throws as in jsc.
    func testStrictPrimitiveThisUnchanged() {
        let rows: [(String, String)] = [
            ("function f(){ 'use strict'; return typeof this } [f.call(1), f.call('a'), f.call(true), f.call(1n), f.call(Symbol())].join()", "number,string,boolean,bigint,symbol"),
            ("function f(){ 'use strict'; return this === 'ab' } f.call('ab')", "true"),
            ("String.prototype.s = function(){ 'use strict'; return this }; 'ab'.s() === 'ab'", "true"),
            ("function f(){ 'use strict'; return this.length } f.call('abc')", "3"),
            ("function f(){ 'use strict'; return this.x } f.call(5)", "undefined"),
            ("function f(){ 'use strict'; this.x += 1; return 1 } f.call('abc')", "THROW TypeError: Attempted to assign to readonly property."),
            ("function f(){ 'use strict'; this.length += 1; return 1 } f.call('abc')", "THROW TypeError: Attempted to assign to readonly property."),
            // (strict `return this.x` / `this.x += 1` with undefined / null `this` throw jsc's base text, but the fused
            // retThisField / thisFieldArith words have no PARSE-21 span: the suffix names the caller's call,
            // "(evaluating 'f.call(undefined)')" where jsc says "(evaluating 'this.x')"; open, not FIX-02's)
            ("Number.prototype.k = 4; function f(){ 'use strict'; var r = 0; for (var i = 0; i < 20; i++) r += this.k; return r } f.call(2)", "80"),
        ]
        for (src, want) in rows { XCTAssertEqual(Self.withContext { _, ctx in Self.eval(ctx, src) }, want, src) }
    }
}
