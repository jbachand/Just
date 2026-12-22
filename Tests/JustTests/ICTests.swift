// ICTests — CORE-18: the VM's inline caches (VM/IC.swift) against host-built prototype chains.
//
// Ports InterfaceShadowICConformance (a cached site must find the NEAREST definition; the deep-prototype fill must
// not skip a shadowing property) with data properties: the getter forms need VM accessors (CORE-17) and
// Object.create/defineProperty, which the Just front end does not compile yet, so the chains are built through
// the embedding API. Error texts are the system jsc's (probed: see the strict-mode cases).

import XCTest
@testable import Just

final class ICTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    private func fn(_ src: String, _ name: String) -> JustValue {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException { XCTFail("eval: \(ctx.errorText(ctx.takeException()) ?? "?")") }
        ctx.release(v)
        return ctx.get(ctx.global, name)
    }
    private func ics(_ f: JustValue) -> UnsafeMutablePointer<JustIC> { justFnCode(f.objPtr).pointee.ics }
    private func call(_ f: JustValue, _ args: [JustValue]) -> JustValue { ctx.call(f, this: .undefined, args: args) }
    private func int(_ f: JustValue, _ args: [JustValue]) -> Int32? {
        let r = call(f, args)
        if r.isException { XCTFail("threw \(ctx.errorText(ctx.takeException()) ?? "?")"); return nil }
        defer { ctx.release(r) }
        return r.isInt ? r.int32 : nil
    }
    private func thrown(_ f: JustValue, _ args: [JustValue]) -> String {
        let r = call(f, args)
        guard r.isException else { ctx.release(r); return "no exception" }
        let e = ctx.takeException(); defer { ctx.release(e) }
        return ctx.errorText(e) ?? "?"
    }
    private func obj(_ proto: JustValue? = nil) -> JustValue { proto.map { ctx.makeObject(proto: $0) } ?? ctx.makeObject() }

    // MARK: proto-chain reads (InterfaceShadowIC)

    /// A data property three levels up is cached deep; a nearer definition added later (or a deletion, or a new
    /// [[Prototype]] in between) is seen at the warm site.
    func testDeepReadValidity() {
        let site = fn("function site(e){ return e.kind; }", "site"); defer { ctx.release(site) }
        let C = obj(); ctx.set(C, "kind", .int(1))
        let B = obj(C), A = obj(B)
        let x = obj(A), y = obj(A)
        defer { for v in [C, B, A, x, y] { ctx.release(v) } }
        for _ in 0..<3 { XCTAssertEqual(int(site, [x]), 1); XCTAssertEqual(int(site, [y]), 1) }
        let ic = ics(site)
        XCTAssertEqual(ic.pointee.holder, C.objPtr, "depth-3 entry")
        XCTAssertNotNil(ic.pointee.newShape, "chain record for the levels in between")
        ctx.set(A, "kind", .int(2))                         // nearer definition
        XCTAssertEqual(int(site, [x]), 2); XCTAssertEqual(int(site, [y]), 2)
        XCTAssertTrue(ctx.delete(A, "kind"))
        XCTAssertEqual(int(site, [x]), 1)
        ctx.set(B, "kind", .int(3))
        XCTAssertEqual(int(site, [x]), 3)
        XCTAssertTrue(ctx.delete(B, "kind"))
        ctx.set(C, "kind", .int(4))                         // the holder's value: no shape change
        XCTAssertEqual(int(site, [y]), 4)
        let D = obj(); ctx.set(D, "kind", .int(9)); defer { ctx.release(D) }
        XCTAssertEqual(justSetPrototypeOf(ctx.h, B.objPtr, D, throwOnFail: true), 1)
        XCTAssertEqual(int(site, [x]), 9)
    }

    /// The nearest definition wins from the first read on (a deep fill never skips a shadowing level).
    func testNearestDefinitionAtACachedSite() {
        let site = fn("function site(e){ return e.kind; }", "site"); defer { ctx.release(site) }
        let C = obj(); ctx.set(C, "kind", .int(1))
        let B = obj(C), A = obj(B); ctx.set(A, "kind", .int(2))
        let x = obj(A), y = obj(A)
        defer { for v in [C, B, A, x, y] { ctx.release(v) } }
        XCTAssertEqual([int(site, [x]), int(site, [y]), int(site, [x]), int(site, [y])], [2, 2, 2, 2])
    }

    /// getField2 (a method read) through a depth-2 entry never quickens into the depth-1 op.
    func testMethodReadDeep() {
        let f = fn("function f(o){ return o.m(); } function g(){ return 5; } function h2(){ return 6; }", "f"); defer { ctx.release(f) }
        let g = ctx.get(ctx.global, "g"), h2 = ctx.get(ctx.global, "h2")
        let C = obj(); ctx.set(C, "m", g)
        let B = obj(C), x = obj(B)
        defer { for v in [C, B, x] { ctx.release(v) } }
        for _ in 0..<4 { XCTAssertEqual(int(f, [x]), 5) }
        ctx.set(B, "m", h2)
        XCTAssertEqual(int(f, [x]), 6)
    }

    // MARK: add transitions with proto-chain validity

    /// `o.r = 5` cached as an add; a read-only `r` appearing later anywhere on the chain refuses the add.
    func testAddICRespectsChain() {
        let w = fn("function w(o){ o.r = 5; return o.r; }", "w"); defer { ctx.release(w) }
        let P2 = obj(), P = obj(P2)
        defer { ctx.release(P); ctx.release(P2) }
        for _ in 0..<3 { let o = obj(P); XCTAssertEqual(int(w, [o]), 5); ctx.release(o) }
        XCTAssertNotNil(ics(w).pointee.newShape, "add entry")
        XCTAssertNotNil(ics(w).pointee.holderShape, "chain validity recorded")
        ctx.define(P2, "r", .int(1), attributes: [])        // two levels up: read-only
        let o = obj(P); defer { ctx.release(o) }
        XCTAssertEqual(int(w, [o]), 1)
        XCTAssertFalse(justHasOwn(ctx.h, o.objPtr, justAtom(ctx.h, "r")) == 1)
        let s = fn("function ws(o){ 'use strict'; o.r = 5; }", "ws"); defer { ctx.release(s) }
        XCTAssertEqual(thrown(s, [o]), "TypeError: Attempted to assign to readonly property.")
    }

    /// An object literal defines (CreateDataProperty): an inherited read-only key does not stop it.
    func testLiteralDefineIgnoresChain() {
        let op = justIntrinsicObject(ctx.h, .objectProto)!
        XCTAssertEqual(justDefineValue(ctx.h, op, justAtom(ctx.h, "lq"), .int(1), flags: 0), 1)
        let m = fn("function m(k){ var o = {lq: k}; return o.lq; }", "m"); defer { ctx.release(m) }
        for k in 0..<3 { XCTAssertEqual(int(m, [.int(Int32(k))]), Int32(k)) }
    }

    // MARK: strict-mode [[Set]]

    func testStrictRefusals() {
        let s = fn("""
            'use strict';
            function wr(o){ o.r = 2; } function wn(o){ o.z = 1; } function wu(){ undeclaredQ = 1; }
            function wg(){ RO = 2; } function wl(a){ a.length = 0; }
            """, "wr"); defer { ctx.release(s) }
        let wn = ctx.get(ctx.global, "wn"), wu = ctx.get(ctx.global, "wu"), wg = ctx.get(ctx.global, "wg"), wl = ctx.get(ctx.global, "wl")
        defer { for v in [wn, wu, wg, wl] { ctx.release(v) } }
        let o = obj(); defer { ctx.release(o) }
        ctx.define(o, "r", .int(1), attributes: [])
        XCTAssertEqual(thrown(s, [o]), "TypeError: Attempted to assign to readonly property.")
        let n = obj(); defer { ctx.release(n) }
        justObjectIntegrity(ctx.h, n.objPtr, .preventExtensions)
        XCTAssertEqual(thrown(wn, [n]), "TypeError: Attempting to define property on object that is not extensible.")
        XCTAssertEqual(thrown(wu, []), "ReferenceError: Can't find variable: undeclaredQ")
        ctx.define(ctx.global, "RO", .int(1), attributes: [])
        XCTAssertEqual(thrown(wg, []), "TypeError: Attempted to assign to readonly property.")
        let arr = ctx.makeArray([.int(1)]); defer { ctx.release(arr) }
        XCTAssertEqual(justSetIntegrity(ctx.h, arr.objPtr, .frozen), 1)
        XCTAssertEqual(thrown(wl, [arr]), "TypeError: Array length is not writable")
        // sloppy: the same writes are silent; an undeclared name becomes a global
        let q = fn("function q(o){ o.r = 2; RO = 3; undeclaredS = 4; return o.r + RO + undeclaredS; }", "q"); defer { ctx.release(q) }
        XCTAssertEqual(int(q, [o]), 1 + 1 + 4)
        // warm strict site that succeeds, then fails on a new shape
        let w2 = fn("function w2(o){ 'use strict'; o.k = 1; return o.k; }", "w2"); defer { ctx.release(w2) }
        for _ in 0..<2 { let p = obj(); XCTAssertEqual(int(w2, [p]), 1); ctx.release(p) }
        XCTAssertEqual(thrown(w2, [n]), "TypeError: Attempting to define property on object that is not extensible.")
    }

    /// A strict refusal inside try/catch (CORE-15): caught with JSC's text, the frame keeps running, warm and cold
    /// sites alike (putField own read-only, putField inherited read-only add, putVar global read-only, thisFieldArith).
    func testStrictRefusalCaught() {
        let t = fn("""
            'use strict';
            function t(o){ try { o.r = 2; return 0; } catch (e) { return e; } }
            function loop(o, p){ var n = 0; for (var i = 0; i < 5; i++) { try { o.r = i; } catch (e) { n += 1; } try { p.r = i; } catch (e) { n += 10; } } return n; }
            function tg(){ try { RO2 = 1; return 0; } catch (e) { return e; } }
            function M(){ this.r = 0; } M.prototype.bump = function(){ this.r += 1; };
            function tm(o){ try { o.bump(); return 0; } catch (e) { return e; } }
            """, "t"); defer { ctx.release(t) }
        let loop = ctx.get(ctx.global, "loop"), tg = ctx.get(ctx.global, "tg"), tm = ctx.get(ctx.global, "tm")
        defer { for v in [loop, tg, tm] { ctx.release(v) } }
        func text(_ v: JustValue) -> String { defer { ctx.release(v) }; return v.isException ? "threw" : (ctx.errorText(v) ?? "?") }
        let o = obj(); defer { ctx.release(o) }
        ctx.define(o, "r", .int(1), attributes: [])
        for _ in 0..<3 { XCTAssertEqual(text(call(t, [o])), "TypeError: Attempted to assign to readonly property.") }
        let P = obj(); ctx.define(P, "r", .int(1), attributes: []); defer { ctx.release(P) }
        let c = obj(P); defer { ctx.release(c) }
        XCTAssertEqual(text(call(t, [c])), "TypeError: Attempted to assign to readonly property.")
        let ok = obj(); defer { ctx.release(ok) }
        XCTAssertEqual(int(loop, [ok, c]), 50)                   // ok writes succeed, c refuses 5 times
        XCTAssertEqual(int(loop, [o, ok]), 5)
        ctx.define(ctx.global, "RO2", .int(1), attributes: [])
        XCTAssertEqual(text(call(tg, [])), "TypeError: Attempted to assign to readonly property.")
        let M = ctx.get(ctx.global, "M"); defer { ctx.release(M) }
        let m = ctx.construct(M, args: []); defer { ctx.release(m) }
        XCTAssertEqual(int(tm, [m]), 0)
        XCTAssertTrue(justSetIntegrity(ctx.h, m.objPtr, .frozen) == 1)
        XCTAssertEqual(text(call(tm, [m])), "TypeError: Attempted to assign to readonly property.")
    }

    // MARK: polymorphic / megamorphic

    func testPolyAndMegamorphicReads() {
        let site = fn("function site(e){ return e.a; }", "site"); defer { ctx.release(site) }
        var objs: [JustValue] = []
        let P = obj(); ctx.set(P, "a", .int(100)); defer { ctx.release(P) }
        for k in 0..<10 {
            let o = k % 3 == 2 ? obj(P) : obj()
            for j in 0..<k { ctx.set(o, "p\(j)", .int(0)) }         // a distinct shape each
            if k % 3 != 2 { ctx.set(o, "a", .int(Int32(k))) }
            objs.append(o)
        }
        defer { for o in objs { ctx.release(o) } }
        func expect(_ k: Int) -> Int32 { k % 3 == 2 ? 100 : Int32(k) }
        for _ in 0..<4 { for (k, o) in objs.enumerated() { XCTAssertEqual(int(site, [o]), expect(k)) } }
        XCTAssertEqual(ics(site).pointee.polyCount, justPolyEntries)
        XCTAssertNotNil(ctx.h.pointee.icState?.assumingMemoryBound(to: JustICState.self).pointee.stubs, "stub cache in use")
        ctx.set(P, "a", .int(7))
        ctx.set(P, "b", .int(0))                                     // the holder's shape changes
        for (k, o) in objs.enumerated() { XCTAssertEqual(int(site, [o]), k % 3 == 2 ? 7 : Int32(k)) }
        ctx.set(objs[8], "a", .int(-8))                              // shadow on a megamorphic receiver
        XCTAssertEqual(int(site, [objs[8]]), -8)
    }

    func testPolymorphicWrites() {
        let w = fn("function w(o, v){ o.a = v; return o.a; }", "w"); defer { ctx.release(w) }
        var objs: [JustValue] = []
        for k in 0..<4 { let o = obj(); for j in 0..<k { ctx.set(o, "p\(j)", .int(0)) }; if k % 2 == 0 { ctx.set(o, "a", .int(0)) }; objs.append(o) }
        defer { for o in objs { ctx.release(o) } }
        for r in 0..<3 { for (k, o) in objs.enumerated() { XCTAssertEqual(int(w, [o, .int(Int32(r * 10 + k))]), Int32(r * 10 + k)) } }
        XCTAssertGreaterThan(ics(w).pointee.polyCount, 0)
    }

    // MARK: global property cells

    func testGlobalCells() {
        let r = fn("var g1 = 1; function r(){ return g1; } function wv(x){ g1 = x; } function rp(){ return zq; } function rn(){ return nopeQ; }", "r")
        defer { ctx.release(r) }
        let wv = ctx.get(ctx.global, "wv"), rp = ctx.get(ctx.global, "rp"), rn = ctx.get(ctx.global, "rn")
        defer { for v in [wv, rp, rn] { ctx.release(v) } }
        XCTAssertEqual(int(r, []), 1)
        ctx.set(ctx.global, "early", .int(0))
        for i in 0..<40 { ctx.set(ctx.global, "n\(i)", .int(Int32(i))) }   // the global's shape moves on
        XCTAssertEqual(int(r, []), 1)
        XCTAssertEqual(ics(r).pointee.shape, ctx.global.objPtr.pointee.shape, "cell revalidated, shape brought up to date")
        _ = int(wv, [.int(5)])
        XCTAssertEqual(int(r, []), 5)
        XCTAssertTrue(ctx.delete(ctx.global, "early"))                       // slots after it shift
        ctx.set(ctx.global, "n39", .int(39))
        XCTAssertEqual(int(r, []), 5)
        _ = int(wv, [.int(6)])
        XCTAssertEqual(int(r, []), 6)
        let n0 = ctx.get(ctx.global, "n0"); XCTAssertEqual(n0.int32, 0)
        // the global's prototype chain, then a ReferenceError
        ctx.set(.obj(justIntrinsicObject(ctx.h, .objectProto)!), "zq", .int(4))
        XCTAssertEqual(int(rp, []), 4)
        XCTAssertEqual(thrown(rn, []), "ReferenceError: Can't find variable: nopeQ")
    }

    // MARK: exotic refusal

    private static let hasHook: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, JustAtom) -> Int32 = { _, _, _ in 1 }
    private static let reifyHook: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32 = { _, _ in 1 }

    func testExoticRefusal() {
        let h = ctx.h
        let ops = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1); ops.initialize(to: JustExoticOps(has: Self.hasHook))
        let rops = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1); rops.initialize(to: JustExoticOps(reify: Self.reifyHook))
        defer { ops.deallocate(); rops.deallocate() }
        let ex = justRegisterHostClass(h, JustClassInfo(exotic: UnsafePointer(ops)))
        let lazy = justRegisterHostClass(h, JustClassInfo(exotic: UnsafePointer(rops)))
        let site = fn("function site(e){ return e.v; }", "site"); defer { ctx.release(site) }
        let op = justIntrinsicObject(h, .objectProto)!
        let a = justNewObjectOnShape(h, justRootShape(h, proto: op, classKey: ex), classID: ex)
        let b = justNewObjectOnShape(h, justRootShape(h, proto: op, classKey: lazy), classID: lazy)
        justSetOwn(h, a, justAtom(h, "v"), .int(1)); justSetOwn(h, b, justAtom(h, "v"), .int(2))
        defer { justFree(h, .obj(a)); justFree(h, .obj(b)) }
        XCTAssertEqual(int(site, [.obj(a)]), 1)
        XCTAssertNil(ics(site).pointee.shape, "a class with lookup hooks is never cached")
        XCTAssertEqual(int(site, [.obj(b)]), 2)
        XCTAssertEqual(ics(site).pointee.shape, b.pointee.shape, "a reify-only class is")
    }
}
