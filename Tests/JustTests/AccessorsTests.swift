// AccessorsTests — CORE-17: getters/setters called from the VM's property ops, the accessor IC (own and one
// prototype up, polymorphic, invalidated by a holder shape change), exotic objects reached from the VM slow paths,
// re-entry (h.vmSP published), strict refusals, global accessors, object-literal define vs inherited setters, and
// the accessor-cell release in justFreeObject.
//
// The Just front end does not compile accessor literals, classes or strings yet, so accessors are made
// host-side (justDefineAccessor / ctx.defineAccessor) from JS functions compiled here or from natives. Expected
// values and texts are the system jsc's (probed with the equivalent literal forms).

import XCTest
@testable import Just

final class AccessorsTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { ctx.h }
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// Evaluates `src` and returns the global `name` (owned).
    private func fn(_ src: String, _ name: String) -> JustValue {
        let v = ctx.eval(source: src, filename: "t.js")
        XCTAssertFalse(v.isException, "eval failed: \(ctx.errorText(ctx.takeException()) ?? "?")")
        ctx.release(v)
        return ctx.get(ctx.global, name)
    }
    private func call(_ f: JustValue, _ args: [JustValue]) -> JustValue { ctx.call(f, this: .undefined, args: args) }
    private func exceptionText() -> String {
        let e = ctx.takeException(); defer { ctx.release(e) }
        guard e.isObj else { return "?" }
        let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
        let t = justErrorType(e).map { justErrorTypeName($0) } ?? "?"
        return t + ": " + (justToSwiftString(h, m) ?? "?")
    }
    private func icOf(_ f: JustValue, _ k: Int) -> UnsafeMutablePointer<JustIC> {
        justFnCode(f.objPtr).pointee.ics + k
    }
    private func accessorEntries(_ f: JustValue) -> Int {
        let c = justFnCode(f.objPtr)
        var n = 0
        for k in 0..<Int(c.pointee.icCount) {
            let ic = c.pointee.ics + k
            if justICIsAccessor(ic) { n += 1 }
            if let p = ic.pointee.poly { for j in 0..<Int(ic.pointee.polyCount) where justICIsAccessor(p + j) { n += 1 } }
        }
        return n
    }

    // MARK: getters

    /// An own getter read at a cold then warm site: called every time with the receiver as `this`; the IC caches it.
    func testOwnGetterIC() {
        let g = fn("function g(){ this.n = this.n + 1; return this.n * 10; }", "g")
        let r = fn("function r(o){ return o.v + o.v; }", "r"); defer { ctx.release(r) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.set(o, "n", .int(0))
        ctx.defineAccessor(o, "v", getter: g, setter: .undefined)
        XCTAssertEqual(call(r, [o]).asInt32, 10 + 20)
        XCTAssertEqual(call(r, [o]).asInt32, 30 + 40)
        XCTAssertEqual(ctx.get(o, "n").asInt32, 4)
        XCTAssertGreaterThan(accessorEntries(r), 0)
    }

    /// A getter one prototype up (the class-getter shape), several receivers of two shapes: polymorphic entries.
    func testProtoGetterPolymorphic() {
        let g = fn("function g(){ return this.x * 2; }", "g")
        let r = fn("function r(o){ return o.dbl; }", "r"); defer { ctx.release(r) }
        let P = ctx.makeObject(); defer { ctx.release(P) }
        ctx.defineAccessor(P, "dbl", getter: g, setter: .undefined)
        var sum: Int32 = 0
        for i in 0..<20 {
            let o = ctx.makeObject(proto: P)
            if i % 2 == 1 { ctx.set(o, "pad", .int(0)) }       // a second receiver shape
            ctx.set(o, "x", .int(Int32(i)))
            sum += call(r, [o]).asInt32 ?? -1000
            ctx.release(o)
        }
        XCTAssertEqual(sum, 2 * (0..<20).reduce(0, +))
        XCTAssertEqual(accessorEntries(r), 2)
    }

    /// The holder's shape changes (the getter replaced by a data property): the cached entry stops matching.
    func testHolderShapeChangeInvalidates() {
        let g = fn("function g(){ return 1; }", "g")
        let r = fn("function r(o){ return o.k; }", "r"); defer { ctx.release(r) }
        let P = ctx.makeObject(); defer { ctx.release(P) }
        ctx.defineAccessor(P, "k", getter: g, setter: .undefined)
        let o = ctx.makeObject(proto: P); defer { ctx.release(o) }
        XCTAssertEqual(call(r, [o]).asInt32, 1)
        XCTAssertEqual(call(r, [o]).asInt32, 1)
        XCTAssertTrue(ctx.delete(P, "k"))
        ctx.set(P, "k", .int(2))
        XCTAssertEqual(call(r, [o]).asInt32, 2)
        XCTAssertEqual(call(r, [o]).asInt32, 2)
        ctx.set(o, "k", .int(3))                                // own data shadows: a new receiver shape
        XCTAssertEqual(call(r, [o]).asInt32, 3)
    }

    /// A getter-only accessor with an undefined getter reads undefined; getField2 (method call) through a getter.
    func testUndefinedGetterAndMethodThroughGetter() {
        let m = fn("function m(){ return this.z + 1; } function mk(){ return m; } function r(o){ return o.meth(); }", "r")
        defer { ctx.release(m) }
        let mk = ctx.get(ctx.global, "mk")
        let P = ctx.makeObject(); defer { ctx.release(P) }
        ctx.defineAccessor(P, "meth", getter: mk, setter: .undefined)
        let o = ctx.makeObject(proto: P); defer { ctx.release(o) }
        ctx.set(o, "z", .int(41))
        for _ in 0..<3 { XCTAssertEqual(call(m, [o]).asInt32, 42) }
        let u = fn("function u(o){ return o.w; }", "u"); defer { ctx.release(u) }
        let set = fn("function s(v){ }", "s")
        ctx.defineAccessor(o, "w", getter: .undefined, setter: set)
        XCTAssertTrue(call(u, [o]).isUndefined)
    }

    /// Getters re-entering the VM several levels deep (each published sp keeps the outer operands intact).
    func testNestedGetters() {
        let g1 = fn("function g1(){ return this.inner.b + 100; }", "g1")
        let g2 = fn("function g2(){ return this.c * 3; }", "g2")
        let r = fn("function r(o, a){ return a + o.a + a; }", "r"); defer { ctx.release(r) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        let inner = ctx.makeObject()
        ctx.set(inner, "c", .int(5))
        ctx.defineAccessor(inner, "b", getter: g2, setter: .undefined)
        ctx.set(o, "inner", inner)
        ctx.defineAccessor(o, "a", getter: g1, setter: .undefined)
        for _ in 0..<3 { XCTAssertEqual(call(r, [o, .int(1)]).asInt32, 1 + 115 + 1) }
    }

    private static let throwingGetter: JustNativeFn = { hp, _, _, _, _ in
        justThrow(justHeap(hp), .error, "boom").bits
    }
    /// A getter that throws: the VM op returns the exception (no abort, no unsupported).
    func testThrowingGetter() {
        let r = fn("function r(o){ return o.t + 1; }", "r"); defer { ctx.release(r) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.defineAccessor(o, "t", getter: justNewNative(h, Self.throwingGetter, name: justAtom(h, "get"), length: 0), setter: .undefined)
        XCTAssertTrue(call(r, [o]).isException)
        XCTAssertEqual(exceptionText(), "Error: boom")
        XCTAssertTrue(call(r, [o]).isException)              // warm (IC) path too
        XCTAssertEqual(exceptionText(), "Error: boom")
    }

    private static let selfDeletingGetter: JustNativeFn = { hp, this, _, _, _ in
        let h = justHeap(hp)
        let t = JustValue(bits: this)
        _ = justDelete(h, t.objPtr, justAtom(h, "once"))       // releases the accessor cell while its getter runs
        return JustValue.int(9).bits
    }
    /// A getter that deletes its own property mid-call (the cell and getter are held across the call).
    func testGetterDeletesItself() {
        let r = fn("function r(o){ return o.once; }", "r"); defer { ctx.release(r) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.defineAccessor(o, "once", getter: justNewNative(h, Self.selfDeletingGetter, name: justAtom(h, "get"), length: 0),
                           setter: .undefined)
        XCTAssertEqual(call(r, [o]).asInt32, 9)
        XCTAssertTrue(call(r, [o]).isUndefined)
    }

    /// Fused two-field read `o.a + o.b` (arithFF) where both are getters returning numbers; and when the first
    /// getter throws, the second must not run.
    func testFusedFieldArithThroughGetters() {
        let r = fn("function ga(){ return this._a; } function gb(){ return this._b; } function r(o){ return o.a + o.b; }", "r")
        defer { ctx.release(r) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.set(o, "_a", .int(10)); ctx.set(o, "_b", .int(5))
        ctx.defineAccessor(o, "a", getter: ctx.get(ctx.global, "ga"), setter: .undefined)
        ctx.defineAccessor(o, "b", getter: ctx.get(ctx.global, "gb"), setter: .undefined)
        for _ in 0..<3 { XCTAssertEqual(call(r, [o]).asInt32, 15) }

        let o2 = ctx.makeObject(); defer { ctx.release(o2) }
        let gbRan = fn("var bRuns = 0; function gbRan(){ bRuns = bRuns + 1; return 0; }", "gbRan")
        ctx.defineAccessor(o2, "a", getter: justNewNative(h, Self.throwingGetter, name: justAtom(h, "g"), length: 0), setter: .undefined)
        ctx.defineAccessor(o2, "b", getter: gbRan, setter: .undefined)   // must NOT run: a threw first
        XCTAssertTrue(call(r, [o2]).isException)
        XCTAssertEqual(exceptionText(), "Error: boom")
        XCTAssertEqual(ctx.get(ctx.global, "bRuns").asInt32, 0)
    }

    // MARK: setters

    /// Own and inherited setters through putField: `this` is the receiver, no own data property is created.
    func testSetters() {
        let s = fn("function s(v){ this.q = v * 2; }", "s")
        let w = fn("function w(o, v){ o.p = v; return o.q; }", "w"); defer { ctx.release(w) }
        let P = ctx.makeObject(); defer { ctx.release(P) }
        ctx.defineAccessor(P, "p", getter: .undefined, setter: s)
        for i in 0..<4 {
            let o = ctx.makeObject(proto: P)
            XCTAssertEqual(call(w, [o, .int(Int32(i))]).asInt32, Int32(2 * i))
            XCTAssertEqual(justHasOwn(h, o.objPtr, justAtom(h, "p")), 0)
            ctx.release(o)
        }
        XCTAssertEqual(accessorEntries(w), 1)
        let s2 = fn("function s2(v){ this.q = v + 1; }", "s2")
        let own = ctx.makeObject(); defer { ctx.release(own) }
        ctx.defineAccessor(own, "p", getter: .undefined, setter: s2)
        XCTAssertEqual(call(w, [own, .int(5)]).asInt32, 6)
        XCTAssertEqual(call(w, [own, .int(6)]).asInt32, 7)
    }

    /// A getter-only accessor refuses a write: dropped in sloppy code, TypeError in strict code (jsc text).
    func testGetterOnlyWrite() {
        let g = fn("function g(){ return 1; }", "g")
        let sl = fn("function sl(o){ o.ro = 5; return o.ro; }", "sl"); defer { ctx.release(sl) }
        let st = fn("function st(o){ 'use strict'; o.ro = 5; return o.ro; }", "st"); defer { ctx.release(st) }
        let P = ctx.makeObject(); defer { ctx.release(P) }
        ctx.defineAccessor(P, "ro", getter: g, setter: .undefined)
        let o = ctx.makeObject(proto: P); defer { ctx.release(o) }
        XCTAssertEqual(call(sl, [o]).asInt32, 1)
        XCTAssertEqual(call(sl, [P]).asInt32, 1)
        XCTAssertTrue(call(st, [o]).isException)
        XCTAssertEqual(exceptionText(), "TypeError: Attempted to assign to readonly property.")
        XCTAssertTrue(call(st, [P]).isException)
        XCTAssertEqual(exceptionText(), "TypeError: Attempted to assign to readonly property.")
    }

    /// Strict data refusals through putField: read-only (own / inherited) and non-extensible (jsc texts).
    func testStrictDataRefusals() {
        let st = fn("function st(o){ 'use strict'; o.r = 5; return 0; }", "st"); defer { ctx.release(st) }
        let ro = ctx.makeObject(); defer { ctx.release(ro) }
        XCTAssertTrue(ctx.define(ro, "r", .int(1), attributes: []))
        XCTAssertTrue(call(st, [ro]).isException)
        XCTAssertEqual(exceptionText(), "TypeError: Attempted to assign to readonly property.")
        let kid = ctx.makeObject(proto: ro); defer { ctx.release(kid) }
        XCTAssertTrue(call(st, [kid]).isException)
        XCTAssertEqual(exceptionText(), "TypeError: Attempted to assign to readonly property.")
        let ne = ctx.makeObject(); defer { ctx.release(ne) }
        justObjectIntegrity(h, ne.objPtr, .preventExtensions)
        XCTAssertTrue(call(st, [ne]).isException)
        XCTAssertEqual(exceptionText(), "TypeError: Attempting to define property on object that is not extensible.")
    }

    private static let throwingSetter: JustNativeFn = { hp, _, _, _, _ in
        justThrow(justHeap(hp), .rangeError, "nope").bits
    }
    func testThrowingSetter() {
        let w = fn("function w(o){ o.bad = 1; return 0; }", "w"); defer { ctx.release(w) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.defineAccessor(o, "bad", getter: .undefined,
                           setter: justNewNative(h, Self.throwingSetter, name: justAtom(h, "set"), length: 1))
        XCTAssertTrue(call(w, [o]).isException)
        XCTAssertEqual(exceptionText(), "RangeError: nope")
        XCTAssertTrue(call(w, [o]).isException)
        XCTAssertEqual(exceptionText(), "RangeError: nope")
    }

    /// `this.f op= b` (thisFieldArith) through a getter/setter pair.
    func testThisFieldArithThroughAccessors() {
        let gs = fn("function g(){ return this._c; } function s(v){ this._c = v; } function inc(){ this.c = this.c + 3; return this._c; }", "g")
        let s = ctx.get(ctx.global, "s")
        let inc = ctx.get(ctx.global, "inc"); defer { ctx.release(inc) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.set(o, "_c", .int(0))
        ctx.defineAccessor(o, "c", getter: gs, setter: s)
        for k in 1...4 { XCTAssertEqual(ctx.call(inc, this: o, args: []).asInt32, Int32(3 * k)) }
    }

    // MARK: globals, literals, exotic objects

    func testGlobalAccessor() {
        let g = fn("var hits = 0; function g(){ hits = hits + 1; return 5; }", "g")
        let s = fn("function s(v){ hits = hits + v; }", "s")
        let r = fn("function r(){ gx = 10; return gx + gx; }", "r"); defer { ctx.release(r) }
        ctx.defineAccessor(ctx.global, "gx", getter: g, setter: s)
        XCTAssertEqual(call(r, []).asInt32, 10)
        XCTAssertEqual(call(r, []).asInt32, 10)
        XCTAssertEqual(ctx.get(ctx.global, "hits").asInt32, 2 * 12)
    }

    /// An object literal defines its keys: a setter of the same name on Object.prototype does not run.
    func testLiteralDoesNotCallInheritedSetter() {
        let s = fn("var called = 0; function s(v){ called = called + 1; }", "s")
        let objProto = JustValue.obj(justIntrinsicObject(h, .objectProto)!)
        ctx.defineAccessor(objProto, "lit", getter: .undefined, setter: s)
        let m = fn("function m(a){ var o = {lit: a, other: 2}; return o.lit; }", "m"); defer { ctx.release(m) }
        for _ in 0..<3 { XCTAssertEqual(call(m, [.int(7)]).asInt32, 7) }
        XCTAssertEqual(ctx.get(ctx.global, "called").asInt32, 0)
    }

    private static let sevenOps: JustExoticOps = {
        var ops = JustExoticOps()
        ops.get = { _, _, _, _ in JustValue.int(7).bits }
        ops.set = { hp, op, _, v, _, _ in
            let h = justHeap(hp)
            _ = justOrdinarySet(h, op.assumingMemoryBound(to: JustObject.self), justAtom(h, "last"), JustValue(bits: v),
                                receiver: .obj(op.assumingMemoryBound(to: JustObject.self)), flags: 0)
            return 1
        }
        return ops
    }()
    /// Exotic receivers and an exotic prototype, read and written from compiled code (was a CORE-17 trap).
    func testExoticFromVM() {
        let p = UnsafeMutablePointer<JustExoticOps>.allocate(capacity: 1)
        p.initialize(to: Self.sevenOps)
        defer { p.deallocate() }
        var info = JustClassInfo(); info.exotic = UnsafePointer(p)
        let id = justRegisterHostClass(h, info)
        let objProto = justIntrinsicObject(h, .objectProto)!
        let e = JustValue.obj(justNewObjectOnShape(h, justRootShape(h, proto: objProto, classKey: id), classID: id))
        defer { ctx.release(e) }
        let r = fn("function r(o){ o.anything = 3; return o.anything + o.other; }", "r"); defer { ctx.release(r) }
        XCTAssertEqual(call(r, [e]).asInt32, 14)
        XCTAssertEqual(call(r, [e]).asInt32, 14)
        let kid = ctx.makeObject(proto: e); defer { ctx.release(kid) }
        XCTAssertEqual(call(r, [kid]).asInt32, 14)             // the exotic [[Set]]/[[Get]] decide for the heir
        XCTAssertEqual(justHasOwn(h, kid.objPtr, justAtom(h, "anything")), 0)
    }

    // MARK: freeing

    /// An object with own accessors frees its accessor cells (and so the getter/setter functions).
    func testAccessorCellsReleasedOnFree() {
        let before = h.pointee.liveObjects
        let bytes = h.pointee.bytes
        for _ in 0..<50 {
            let o = ctx.makeObject()
            let gf = justNewNative(h, Self.throwingGetter, name: justAtom(h, "get"), length: 0)
            let sf = justNewNative(h, Self.throwingSetter, name: justAtom(h, "set"), length: 1)
            ctx.defineAccessor(o, "a", getter: gf, setter: sf)
            ctx.set(o, "d", .int(1))
            ctx.release(o)
        }
        XCTAssertEqual(h.pointee.liveObjects, before)
        XCTAssertEqual(h.pointee.bytes, bytes)
    }

    // MARK: with CORE-15 (try/catch) and CORE-12 (cycle collector)

    /// A JS getter that throws inside try{}catch{}: the op unwinds with its operands on the stack (the receiver of
    /// getField, a pending call's callee and args), the catch sees the thrown value, nothing leaks; a fused
    /// two-getter read does not run the second getter after the first threw. Cold and warm (IC) paths.
    func testGetterThrowsInsideTryCatch() {
        let g = fn("var runs = 0; function g(){ throw 7; }", "g")
        let u = fn("function u(){ runs = runs + 1; return 1; }", "u")
        let r = fn("""
            function add(a, b){ return a + b; }
            function r(o){
                var x = 0;
                try { x = o.t + 1; } catch (e) { x = e + 100; }
                try { x = x + add(1, o.t); } catch (e) { x = x + e; }
                try { x = x + (o.t + o.u); } catch (e) { x = x + e; }
                return x;
            }
            """, "r"); defer { ctx.release(r) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.defineAccessor(o, "t", getter: g, setter: .undefined)
        ctx.defineAccessor(o, "u", getter: u, setter: .undefined)
        XCTAssertEqual(call(r, [o]).asInt32, 121)               // jsc: 107, +7, +7
        let before = h.pointee.liveObjects
        for _ in 0..<20 { XCTAssertEqual(call(r, [o]).asInt32, 121) }
        XCTAssertFalse(justHasException(h))
        XCTAssertEqual(h.pointee.liveObjects, before)
        XCTAssertEqual(ctx.get(ctx.global, "runs").asInt32, 0)
        XCTAssertGreaterThan(accessorEntries(r), 0)
    }

    /// An object whose getter is a closure over the object itself: a cycle only through the accessor cell (an
    /// untagged slot). The collector traces the cell's getter/setter, so the garbage goes; a live one keeps working.
    func testCycleThroughGetterClosureIsCollected() {
        ctx.registerNativeFunction("defSelf", length: 2) { c, _, a in
            _ = c.defineAccessor(a[0], "me", getter: c.retain(a[1]), setter: c.retain(a[2])); return .undefined
        }
        let mk = fn("""
            function mk(n){ var o = {v: n}; defSelf(o, function(){ return o; }, function(x){ o.v = x; }); return o.me.v; }
            var keep = {v: 5}; defSelf(keep, function(){ return keep; }, function(x){ keep.v = x; });
            """, "mk"); defer { ctx.release(mk) }
        rt.collectGarbage()
        let base = h.pointee.liveObjects
        for i in 0..<300 { XCTAssertEqual(call(mk, [.int(Int32(i))]).asInt32, Int32(i)) }
        XCTAssertGreaterThan(h.pointee.liveObjects, base + 600)        // the cycles leak under refcount alone
        rt.collectGarbage()
        XCTAssertEqual(h.pointee.liveObjects, base)
        XCTAssertEqual(h.pointee.cycleZombies, 0)
        let keep = ctx.get(ctx.global, "keep"); defer { ctx.release(keep) }
        let me = ctx.get(keep, "me"); defer { ctx.release(me) }
        XCTAssertEqual(me.bits, keep.bits)
        XCTAssertEqual(ctx.get(keep, "v").asInt32, 5)
    }
}
