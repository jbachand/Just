import XCTest
@testable import Just

/// CORE-12: the cycle collector (Runtime/Cycles.swift) and the weak table (Runtime/Weak.swift).
/// Leak tests: after dropping a graph and collecting, live objects (and payload records) are back to baseline and no
/// garbage record was left referenced (`cycleZombies` == 0). Ephemeron and WeakRef/FinalizationRegistry clearing.
/// Ports the shapes of JeffJS JustTierGCTests / ArclessVarRefTests ("cycles through captured bindings are collected
/// and the rest survive") that the compiled subset can express; arrays, maps, bound functions and mapped arguments
/// are built through the runtime API (the compiler has no literals for them yet).
final class CycleCollectorTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { rt.heap }
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    @discardableResult
    func run(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let v = ctx.eval(source: src, filename: "cc.js")
        defer { ctx.release(v) }
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            XCTFail("threw \(ctx.string(of: e) ?? "?")", file: file, line: line)
            return "!"
        }
        return ctx.string(of: v) ?? "?"
    }
    struct Base { var live: Int; var payloads: Int }
    func base() -> Base { rt.collectGarbage(); return Base(live: h.pointee.liveObjects, payloads: justPayloadLive) }
    func assertBack(_ b: Base, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        rt.collectGarbage()
        XCTAssertEqual(h.pointee.liveObjects, b.live, "\(what): live objects", file: file, line: line)
        XCTAssertEqual(justPayloadLive, b.payloads, "\(what): payload records", file: file, line: line)
        XCTAssertEqual(h.pointee.cycleZombies, 0, "\(what): zombies", file: file, line: line)
    }
    func obj() -> JustValue { ctx.makeObject() }
    func atom(_ s: String) -> JustAtom { justAtom(h, s) }

    // MARK: Cycles through objects

    func testObjectCyclesAreCollected() {
        run("function mk(n){ var a = {v: n}; var b = {a: a}; a.b = b; var c = {}; c.c = c; return n; }")
        let b = base()
        run("for (var i = 0; i < 2000; i++) mk(i); 0")
        XCTAssertGreaterThan(h.pointee.liveObjects, b.live + 3000)       // the cycles leak under refcount alone
        assertBack(b, "object cycles")
    }

    func testLiveDataSurvivesAndKeepsValues() {
        run("function mk(n){ var a = {v: n}; a.self = a; return a; } var keep = mk(41); keep.other = {back: keep};")
        run("for (var i = 0; i < 500; i++) mk(i); 0")
        rt.collectGarbage(); rt.collectGarbage()
        XCTAssertEqual(run("keep.self.self.v + keep.other.back.v"), "82")
        XCTAssertEqual(h.pointee.cycleZombies, 0)
        let b = base()
        run("keep = 0")
        rt.collectGarbage()
        XCTAssertEqual(h.pointee.liveObjects, b.live - 2)                 // keep and keep.other
    }

    func testDeepChainCycleNoRecursion() {
        // A 200k-long ring: the scan and the free both use explicit worklists.
        run("function ring(n){ var h = {}; var p = h; for (var i = 0; i < n; i++) { var q = {}; p.n = q; p = q; } p.n = h; return 0; }")
        let b = base()
        run("ring(200000)")
        assertBack(b, "ring")
    }

    // MARK: Closures and var refs

    func testClosureVarRefCycles() {
        run("function mk(){ var node = {}; node.cb = function(){ return node; }; return 0; }")
        run("function two(){ var n = 0; var o = {}; o.inc = function(){ n++; return o; }; o.get = function(){ return n; }; return 0; }")
        let b = base()
        run("for (var j = 0; j < 1000; j++) { mk(); two(); } 0")
        assertBack(b, "closure cycles")
    }

    func testClosureSurvivorsKeepBindings() {
        run("""
            var live = null;
            for (var j = 0; j < 300; j++) { (function(){ var node = {}; node.cb = function(){ return node; }; })();
              if (j === 150) live = (function(){ var node = {t: 7}; node.cb = function(){ return node; }; return node; })(); }
            0
            """)
        rt.collectGarbage()
        XCTAssertEqual(run("live.cb() === live ? live.cb().t : -1"), "7")
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    func testCollectionInsideFrames() {
        // A collection from a native the script calls, with cycles live in the calling frames and an open var ref.
        ctx.registerNativeFunction("gc", length: 0) { c, _, _ in c.runtime.collectGarbage(); return .undefined }
        run("""
            function g(o) { gc(); return o.v; }
            function f(n) {
                var a = {v: n}; a.self = a;
                var c = function () { return a.v; };
                var keep = {c: c}; keep.k = keep;
                gc();
                var r = c() + g(a);
                a = {v: n + 1};
                gc();
                return r + c();
            }
            0
            """)
        let b = base()
        XCTAssertEqual(run("var s = 0; for (var n = 0; n < 40; n++) s += f(n); s"), "\((0..<40).reduce(0) { $0 + 3 * $1 + 1 })")
        assertBack(b, "frames")
    }

    // MARK: Constructors, prototypes, shapes (D27 retirement)

    func testConstructorPrototypeCyclesAndInstances() {
        run("function mk(n){ function F(){ this.v = n; } var x = new F(); var y = new F(); x.peer = y; y.peer = x; F.prototype.k = x; return x.v; }")
        let b = base()
        let retired = h.pointee.cycleShapesRetired
        run("for (var i = 0; i < 300; i++) mk(i); 0")
        assertBack(b, "ctor/prototype")
        XCTAssertGreaterThanOrEqual(h.pointee.cycleShapesRetired - retired, 300)
        // Shapes keyed by a dead prototype left rootShapes: new prototypes (possibly at reused addresses) start fresh.
        XCTAssertEqual(run("function G(){ this.a = 1; } var g = new G(); g.a + (g.b === undefined ? 1 : 0)"), "2")
        XCTAssertEqual(run("mk(5)"), "5")
    }

    func testLivePrototypeKeepsItsShapes() {
        run("function F(){ this.v = 3; } var inst = new F(); function mk(){ var t = new F(); t.s = t; return 0; }")
        run("for (var i = 0; i < 200; i++) mk(); 0")
        rt.collectGarbage()
        XCTAssertEqual(run("inst.v + new F().v"), "6")
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    // MARK: Arrays, maps, bound functions, mapped arguments (runtime API)

    func testArrayCycles() {
        let b = base()
        for _ in 0..<200 {
            let arr = justNewArray(h, capacity: 0)
            let o = obj()
            ctx.set(o, "arr", ctx.retain(arr))
            _ = justArrayPush(h, arr.objPtr, ctx.retain(o))
            _ = justArrayPush(h, arr.objPtr, ctx.retain(arr))       // self element
            ctx.release(o); ctx.release(arr)
        }
        assertBack(b, "arrays")
    }

    func testMapCycles() {
        let b = base()
        for i in 0..<200 {
            let m = justNewMapObject(h, proto: nil, class: .map)
            let k = obj(), v = obj()
            ctx.set(v, "map", ctx.retain(m))
            ctx.set(k, "map", ctx.retain(m))
            justMapSet(h, justMapTable(m.objPtr), key: k, value: v)        // consumes both
            justMapSet(h, justMapTable(m.objPtr), key: .int(Int32(i)), value: ctx.retain(m))
            if i % 2 == 0 {   // an iterator over the map, stored in the map: dies in the same collection as the map
                let it = justNewMapIterator(h, proto: nil, class: .mapIterator, map: m.objPtr, kind: JustIterKind.entries)
                justMapSet(h, justMapTable(m.objPtr), key: .int(-1), value: it)
            }
            ctx.release(m)
        }
        assertBack(b, "maps")
    }

    func testBoundFunctionCycles() {
        run("function target(){ return this.v; }")
        let b = base()
        let t = ctx.get(ctx.global, "target")
        for _ in 0..<200 {
            let o = obj()
            ctx.set(o, "v", .int(5))
            let bound = justNewBoundFunction(h, target: ctx.retain(t), boundThis: ctx.retain(o), boundArgs: nil, 0)
            ctx.set(o, "f", bound)                                          // o -> bound -> o
            ctx.release(o)
        }
        ctx.release(t)
        assertBack(b, "bound")
    }

    func testMappedArgumentsVarRefCycle() {
        // arguments -> (mapped) var ref -> object -> arguments, the var ref detached as after the frame returned.
        let b = base()
        for _ in 0..<100 {
            let o = obj()
            let r = justNewVarRef(h, 0, UnsafeMutablePointer<JustValue>(bitPattern: 8)!)
            r.pointee.value = o
            r.pointee.detached = true
            r.pointee.pvalue = (UnsafeMutableRawPointer(r) + MemoryLayout<JustVarRef>.offset(of: \JustVarRef.value)!).assumingMemoryBound(to: JustValue.self)
            var argv = [JustValue.int(1)]
            var refs: [UnsafeMutablePointer<JustVarRef>?] = [r]
            let args = justNewMappedArguments(h, &argv, 1, &refs, nMapped: 1)
            justReleaseVarRef(h, r)                                         // the arguments object holds it now
            ctx.set(o, "args", args)
        }
        assertBack(b, "mapped arguments")
    }

    // MARK: Realms

    func testDestroyedRealmIsCollected() {
        let b = base()
        let retired = h.pointee.cycleShapesRetired
        for i in 0..<5 {
            let r = justRealmCreate(h)
            do {
                let c = rt.makeContext(realm: r)
                let v = c.eval(source: "function F(){ this.x = \(i); } var o = new F(); o.self = o; var g = {f: F}; F.g = g; o.x", filename: "r.js")
                XCTAssertEqual(v.asInt32, Int32(i))
                c.release(v)
            }
            justEnterRealm(h, h.pointee.realms[0]!)
            justRealmDestroy(h, r)
        }
        assertBack(b, "realms")
        XCTAssertGreaterThan(h.pointee.cycleShapesRetired, retired)
        XCTAssertEqual(run("var q = {a: 1}; q.a"), "1")                    // the primary realm is intact
    }

    // MARK: Ephemerons

    /// A WeakMap object with `key -> value` registered in the weak table (BLT-17's storage path).
    func weakSet(_ m: JustValue, _ key: JustValue, _ value: JustValue) {
        justMapSet(h, justMapTable(m.objPtr), key: key, value: value)
        justWeakAddValue(h, target: key, holder: UnsafeMutableRawPointer(m.objPtr), kind: .weakMapEntry)
    }

    func testEphemeronValueReferencingKeyDies() {
        let m = justNewMapObject(h, proto: nil, class: .weakMap)
        let b = base()
        for _ in 0..<100 {
            let k = obj(), v = obj()
            ctx.set(v, "k", ctx.retain(k))                                 // value -> key: dead under the ephemeron rule
            weakSet(m, k, v)
            ctx.release(k)
        }
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 100)
        assertBack(b, "ephemeron k<-v")
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 0)
        XCTAssertEqual(justWeakTargetCount(h), 0)
        ctx.release(m)
    }

    func testEphemeronLiveKeyKeepsValue() {
        let m = justNewMapObject(h, proto: nil, class: .weakMap)
        let k = obj(), v = obj()
        ctx.set(v, "k", ctx.retain(k)); ctx.set(v, "tag", .int(9))
        weakSet(m, k, v)
        rt.collectGarbage()
        let t = justMapTable(m.objPtr)
        let i = justMapFind(h, t, k)
        XCTAssertGreaterThanOrEqual(i, 0)
        XCTAssertEqual(ctx.get(t.pointee.entries![Int(i)].value, "tag").asInt32, 9)
        // Chain: k2 reachable only through v (k's value) stays alive while k does.
        let k2 = obj(), v2 = obj()
        ctx.set(v2, "tag", .int(10))
        weakSet(m, k2, v2)
        ctx.set(t.pointee.entries![Int(i)].value, "next", k2)              // v -> k2 (consumes our k2 ref)
        rt.collectGarbage()
        XCTAssertEqual(t.pointee.live, 2)
        XCTAssertEqual(h.pointee.cycleZombies, 0)
        // Drop the head key: the whole chain dies.
        ctx.release(k)
        rt.collectGarbage()
        XCTAssertEqual(t.pointee.live, 0)
        XCTAssertEqual(h.pointee.cycleZombies, 0)
        ctx.release(m)
    }

    func testEphemeronDeadMapReleasesValues() {
        let b = base()
        let k = obj()
        for _ in 0..<50 {
            let m = justNewMapObject(h, proto: nil, class: .weakMap)
            let v = obj()
            ctx.set(v, "m", ctx.retain(m))                                 // value -> map: a cycle only through the map
            weakSet(m, k, v)
            ctx.release(m)
        }
        rt.collectGarbage()
        XCTAssertEqual(justWeakTargetCount(h), 0)                           // every map deregistered on its death
        ctx.release(k)
        assertBack(b, "dead maps")
    }

    func testEphemeronMapKeyedByItselfAndSymbolKeys() {
        let b = base()
        let m = justNewMapObject(h, proto: nil, class: .weakMap)
        let v = obj()
        ctx.set(v, "m", ctx.retain(m))
        weakSet(m, m, v)                                                    // the map is its own key
        let s = justNewSymbol(h, description: .undefined)
        let sv = obj()
        weakSet(m, s, sv)
        ctx.release(m)
        rt.collectGarbage()
        XCTAssertEqual(h.pointee.cycleZombies, 0)
        // The symbol's death (refcount) removes its entry; the map cycle is gone already.
        ctx.release(s)
        assertBack(b, "self-keyed map, symbol key")
        XCTAssertEqual(justWeakTargetCount(h), 0)
    }

    func testSymbolWeakKeyDeathRemovesEntry() {
        let m = justNewMapObject(h, proto: nil, class: .weakMap)
        let s = justNewSymbol(h, description: .undefined)
        weakSet(m, s, obj())
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 1)
        ctx.release(s)
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 0)
        ctx.release(m)
    }

    // MARK: WeakRef / FinalizationRegistry clearing

    func testWeakRefClearedByRefcountAndByCollector() {
        let t1 = obj()
        let w1 = justNewWeakRef(h, proto: nil, target: t1)
        justWeakAddValue(h, target: t1, holder: UnsafeMutableRawPointer(w1.objPtr), kind: .weakRef)
        ctx.release(t1)                                                     // refcount death
        XCTAssertTrue(justWeakRefTarget(w1.objPtr).isUndefined)
        let t2 = obj()
        ctx.set(t2, "self", ctx.retain(t2))
        let w2 = justNewWeakRef(h, proto: nil, target: t2)
        justWeakAddValue(h, target: t2, holder: UnsafeMutableRawPointer(w2.objPtr), kind: .weakRef)
        ctx.release(t2)
        XCTAssertFalse(justWeakRefTarget(w2.objPtr).isUndefined)            // only a cycle holds it
        rt.collectGarbage()
        XCTAssertTrue(justWeakRefTarget(w2.objPtr).isUndefined)
        // KeepDuringJob holds a target until the checkpoint.
        let t3 = obj()
        ctx.set(t3, "self", ctx.retain(t3))
        let w3 = justNewWeakRef(h, proto: nil, target: t3)
        justWeakAddValue(h, target: t3, holder: UnsafeMutableRawPointer(w3.objPtr), kind: .weakRef)
        justWeakKeepDuringJob(h, t3)
        ctx.release(t3)
        rt.collectGarbage()
        XCTAssertFalse(justWeakRefTarget(w3.objPtr).isUndefined)
        justWeakClearKeptObjects(h)
        rt.collectGarbage()
        XCTAssertTrue(justWeakRefTarget(w3.objPtr).isUndefined)
        ctx.release(w1); ctx.release(w2); ctx.release(w3)
        XCTAssertEqual(justWeakTargetCount(h), 0)
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    func testWeakRefAndTargetDieTogether() {
        let b = base()
        for _ in 0..<50 {
            let t = obj()
            let w = justNewWeakRef(h, proto: nil, target: t)
            justWeakAddValue(h, target: t, holder: UnsafeMutableRawPointer(w.objPtr), kind: .weakRef)
            ctx.set(t, "w", w)                                              // target -> weakref (strong), weakref -> target (weak)
            ctx.set(t, "self", ctx.retain(t))
            ctx.release(t)
        }
        assertBack(b, "weakref with its target")
        XCTAssertEqual(justWeakTargetCount(h), 0)
    }

    func testFinalizationRegistryCellEmptiedAndQueued() {
        let cb = obj()
        let reg = justNewFinRegObject(h, proto: nil, cleanup: cb)
        let r = justFinRegRecord(reg.objPtr)
        let target = obj(), token = obj()
        ctx.set(target, "self", ctx.retain(target))
        justFinRegAdd(h, r, target: target.bits, held: .int(77), token: token.bits)
        justWeakAddValue(h, target: target, holder: UnsafeMutableRawPointer(reg.objPtr), kind: .finalization)
        justWeakAddValue(h, target: token, holder: UnsafeMutableRawPointer(reg.objPtr), kind: .finalization)
        ctx.release(target)
        XCTAssertFalse(justWeakHasPendingCleanup(h))
        rt.collectGarbage()
        XCTAssertEqual(r.pointee.cells![0].target, 0)
        XCTAssertEqual(r.pointee.cells![0].held.asInt32, 77)                // held stays for the callback
        XCTAssertTrue(r.pointee.cleanupPending)
        let p = justWeakTakePendingCleanup(h)
        XCTAssertEqual(p.bits, reg.bits)
        ctx.release(p)
        ctx.release(token)                                                  // token death: the cell forgets it
        XCTAssertEqual(r.pointee.cells![0].token, 0)
        ctx.release(reg)
        XCTAssertEqual(justWeakTargetCount(h), 0)
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    // MARK: Triggering

    func testGrowthTriggersCollectionAtSafePoint() {
        var o = JustOptions(); o.cycleThreshold = 256 << 10
        let rt2 = JustRuntime(options: o); defer { rt2.teardown() }
        let c = rt2.newContext()
        let v = c.eval(source: "function mk(){ var a = {}; a.s = a; var b = {x: a}; a.b = b; } for (var i = 0; i < 200000; i++) mk(); 1", filename: "t.js")
        XCTAssertEqual(v.asInt32, 1)
        XCTAssertGreaterThan(rt2.heap.pointee.cycleRuns, 0)
        XCTAssertLessThan(rt2.heap.pointee.liveObjects, 100_000)            // 400k leaked objects without the trigger
        XCTAssertEqual(rt2.heap.pointee.cycleZombies, 0)
    }

    /// PERF-PROMISE: a live set that keeps growing must not be traversed every `cycleThreshold` bytes (quadratic):
    /// the trigger adds half the live growth past boot (`cycleSlack`), so collections grow geometrically apart.
    func testGrowingLiveSetCollectsGeometrically() {
        var o = JustOptions(); o.cycleThreshold = 64 << 10
        let rt2 = JustRuntime(options: o); defer { rt2.teardown() }
        let c = rt2.newContext()
        let n = 200_000
        let v = c.eval(source: "var head = {}; var p = head; for (var i = 0; i < \(n); i++) { var q = {v: i}; p.n = q; p = q; } 1", filename: "t.js")
        XCTAssertEqual(v.asInt32, 1)
        let grown = n * justRecordBytes
        let runs = rt2.heap.pointee.cycleRuns
        // Without the slack: grown / 64 KB collections (hundreds), each walking the whole list.
        XCTAssertGreaterThan(runs, 0)
        print("PERF-PROMISE: \(runs) collections for \(grown) B of live growth")
        XCTAssertLessThan(runs, 30, "\(runs) collections for \(grown) B of live growth")
        XCTAssertGreaterThan(grown / (64 << 10), 4 * 30)
        XCTAssertGreaterThanOrEqual(rt2.heap.pointee.liveObjects, n)
        // Cyclic garbage on top of the big live set is still collected: net growth (free-list reuse included) past
        // `cycleThreshold + cycleSlack` (half the live growth) triggers, so garbage stays near half the live set.
        let w = c.eval(source: "function mk(){ var a = {}; a.s = a; var b = {x: a}; a.b = b; } for (var j = 0; j < 400000; j++) mk(); 1", filename: "t.js")
        XCTAssertEqual(w.asInt32, 1)
        XCTAssertGreaterThan(rt2.heap.pointee.cycleRuns, runs)
        XCTAssertLessThan(rt2.heap.pointee.liveObjects, n + n * 3 / 4)       // 800k garbage objects without collection
        XCTAssertEqual(rt2.heap.pointee.cycleZombies, 0)
    }

    /// FIX-COLLECTORTRIG: a collection requested before a script was compiled patched only the older codes; the
    /// growth trigger asks again, so it still runs inside that script's call-free loop.
    func testRequestBeforeCompileReachesNewLoop() {
        var o = JustOptions(); o.cycleThreshold = 64 << 10
        let rt2 = JustRuntime(options: o); defer { rt2.teardown() }
        let c = rt2.newContext()
        let h2 = rt2.heap
        h2.pointee.bytesSinceCycle = o.cycleThreshold; h2.pointee.cycleRequested = true; h2.pointee.cycleRequestedAt = o.cycleThreshold
        justRequestInterrupt(h2)                                            // patches only the codes that exist now
        let v = c.eval(source: "var head = {}; var p = head; for (var i = 0; i < 20000; i++) { var q = {v: i}; p.n = q; p = q; } 1", filename: "t.js")
        XCTAssertEqual(v.asInt32, 1)
        XCTAssertGreaterThan(h2.pointee.cycleRuns, 0)
        XCTAssertEqual(h2.pointee.cycleZombies, 0)
    }

    /// FIX-COLLECTORTRIG: the runtime's startup installs (web surface, pre-warm list) are boot, not growth.
    func testStartupInstallsAreBoot() {
        var o = JustOptions(); o.cycleThreshold = 1 << 10
        let rt2 = JustRuntime(options: o); defer { rt2.teardown() }
        XCTAssertEqual(rt2.heap.pointee.bytesSinceCycle, 0)
        XCTAssertFalse(rt2.heap.pointee.cycleRequested)
        XCTAssertEqual(rt2.heap.pointee.cycleBootLive, justMemoryUsed(rt2.heap))
    }

    func testIdleTickCollects() {
        var o = JustOptions(); o.cycleThreshold = 64 << 10
        let rt2 = JustRuntime(options: o); defer { rt2.teardown() }
        let c = rt2.newContext()
        XCTAssertFalse(rt2.idleTick())
        _ = c.eval(source: "function mk(){ var a = {}; a.s = a; } for (var i = 0; i < 3000; i++) mk(); 0", filename: "t.js")
        let before = rt2.heap.pointee.liveObjects
        if !rt2.idleTick() { rt2.collectGarbage() }
        XCTAssertLessThan(rt2.heap.pointee.liveObjects, before)
    }

    // MARK: Pause time

    func testPauseOnMillionObjectHeap() {
        let n = JustTestEnv.scale(full: 1_000_000, fast: 200_000)
        run("var head = {}; function build(n){ var p = head; for (var i = 0; i < n; i++) { var q = {v: i}; p.n = q; p = q; } return 0; }")
        run("build(\(n)); function junk(){ var a = {}; a.s = a; } for (var j = 0; j < 1000; j++) junk(); 0")
        let live = h.pointee.liveObjects
        XCTAssertGreaterThan(live, n)
        let freed = rt.collectGarbage()
        XCTAssertEqual(freed, 1000)
        let ms = Double(h.pointee.cycleLastNanos) / 1e6
        print("CORE-12 pause: \(h.pointee.liveObjects) live objects, \(freed) freed, \(String(format: "%.1f", ms)) ms")
        XCTAssertEqual(run("head.n.n.v"), "1")
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }
}
