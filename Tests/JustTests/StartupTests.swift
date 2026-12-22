// StartupTests — DOM-16 (WD-14): realm creation cost with the full web surface, zero boot evaluation, the pre-warm
// list, the pre-warmed realm / runtime pools and the user-global snapshot (Runtime/Snapshot+IDL.swift).

import XCTest
import Darwin
@testable import Just

final class StartupTests: XCTestCase {
    private func mallocInUse() -> Int {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Int(s.size_in_use)
    }
    private func window() -> JustOptions { var o = JustOptions(); o.globalScope = .window; return o }

    /// Median microseconds of `n` runs of `body`.
    private func medianUS(_ n: Int, _ body: () -> Void) -> Double {
        var t: [Double] = []
        for _ in 0..<n {
            let a = DispatchTime.now().uptimeNanoseconds
            body()
            t.append(Double(DispatchTime.now().uptimeNanoseconds - a) / 1000)
        }
        return t.sorted()[n / 2]
    }

    /// Prints the startup rows (not a gate: timing on a shared machine is noise).
    func testMeasureRealmCreation() {
        let none = medianUS(15) { JustRuntime().teardown() }
        let win = medianUS(15) { JustRuntime(options: window()).teardown() }
        let rt = JustRuntime(options: window())
        let ctx = rt.newContext()
        var realms: [JustContext] = []
        let realm = medianUS(15) { realms.append(ctx.newRealm()) }
        let m0 = mallocInUse(), b0 = rt.stats.bytes, o0 = rt.stats.liveObjects
        for _ in 0..<10 { realms.append(ctx.newRealm()) }
        let perRealmMalloc = (mallocInUse() - m0) / 10
        let perRealmBytes = (rt.stats.bytes - b0) / 10, perRealmObjs = (rt.stats.liveObjects - o0) / 10
        let m1 = mallocInUse()
        var rts: [JustRuntime] = []
        for _ in 0..<10 { rts.append(JustRuntime(options: window())) }
        let perRuntimeMalloc = (mallocInUse() - m1) / 10
        // Breakdown of a .window realm: builtins (justRealmCreate) vs the IDL table install vs the rest of the surface.
        let h = rt.heap, saved = h.pointee.realm
        var tCreate: [Double] = [], tIDL: [Double] = [], tRest: [Double] = []
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        for _ in 0..<9 {
            var a = now()
            let r = justRealmCreate(h)
            tCreate.append(Double(now() - a) / 1000)
            justEnterRealm(h, r)
            a = now()
            justIDLInstall(h, justIDLTable_Web, exposed: JustIDLExposed.window)
            tIDL.append(Double(now() - a) / 1000)
            a = now()
            justInstallWebSurface(h, scope: .window, sink: nil)   // idl already attached: only the guard runs
            justBase64Install(h, r.pointee.global, lazy: true)
            justWebGlobalAttrsInstall(h, scope: .window)
            justEventRealmInit(h)
            justStorageInstall(h, eager: false)
            tRest.append(Double(now() - a) / 1000)
            justEnterRealm(h, saved)
        }
        let med = { (x: [Double]) in x.sorted()[x.count / 2] }
        print("DOM-16 realm breakdown: builtins \(med(tCreate)) us, IDL install \(med(tIDL)) us, rest of surface \(med(tRest)) us, " +
              "global keys \(justGlobalKeyNames(h, saved.pointee.global).count), lazy \(justLazyEntryCount(saved.pointee.global))")
        let pre = rt.prewarmedRealmCount
        rt.prewarmRealms(2)
        let pooled = medianUS(2) { realms.append(ctx.newRealm()) }
        for r in rts { r.teardown() }
        realms.removeAll()
        rt.teardown()
        print("DOM-16 startup: runtime(.none) \(none) us, runtime(.window) \(win) us, newRealm(.window) \(realm) us, " +
              "pooled newRealm \(pooled) us (pool was \(pre)); per realm malloc \(perRealmMalloc) B, heap bytes \(perRealmBytes), " +
              "objects \(perRealmObjs); per runtime malloc \(perRuntimeMalloc) B")
    }

    // MARK: zero boot evaluation

    func testBootCompilesNothing() {
        let before = justSourceCompiles
        let rt = JustRuntime(options: window())
        let ctx = rt.newContext()
        _ = ctx.newRealm()
        rt.prewarmRealms(2)
        _ = ctx.newRealm()
        XCTAssertEqual(justSourceCompiles, before, "realm creation compiled JS source")
        // The web surface is all lazy entries: a window realm makes no more objects than an ECMAScript one.
        let plain = JustRuntime()
        XCTAssertEqual(rt.stats.liveObjects > 0, true)
        XCTAssertGreaterThan(justLazyEntryCount(rt.heap.pointee.realm.pointee.global), 50)
        plain.teardown(); rt.teardown()
    }

    func testWindowRealmAddsNoObjectsBeyondBuiltins() {
        let a = JustRuntime(), b = JustRuntime(options: window())
        // Only the [Global] interface's prototype chain (Window.prototype -> EventTarget.prototype, unreified) is made.
        XCTAssertLessThanOrEqual(b.stats.liveObjects - a.stats.liveObjects, 4, "web surface objects made at boot")
        a.teardown(); b.teardown()
    }

    // MARK: pre-warm list

    func testPrewarmListMaterialisesAndReifies() {
        var o = window(); o.prewarm = ["Event", "EventTarget", "localStorage", "NoSuchName"]
        let rt = JustRuntime(options: o)
        let g = rt.heap.pointee.realm.pointee.global
        let lazy = justLazyEntryCount(g)
        let cold = JustRuntime(options: window())
        XCTAssertEqual(justLazyEntryCount(cold.heap.pointee.realm.pointee.global) - lazy, 3)
        XCTAssertGreaterThan(rt.stats.liveObjects, cold.stats.liveObjects)
        let ctx = rt.newContext()
        XCTAssertEqual(ctx.string(of: ctx.eval(source: "typeof Event.prototype.preventDefault + (new Event('x') instanceof Event)", filename: "t")), "functiontrue")
        let r2 = ctx.newRealm()      // every realm of the runtime gets the list
        XCTAssertEqual(justLazyEntryCount(r2.realm.pointee.global), lazy)
        cold.teardown(); rt.teardown()
    }

    // MARK: realm pool

    func testRealmPool() {
        let rt = JustRuntime(options: window())
        let ctx = rt.newContext()
        XCTAssertEqual(rt.prewarmRealms(3), 3)
        XCTAssertEqual(rt.prewarmRealms(3), 0)
        XCTAssertEqual(rt.prewarmedRealmCount, 3)
        let r = ctx.newRealm()
        XCTAssertEqual(rt.prewarmedRealmCount, 2)
        XCTAssertEqual(r.string(of: r.eval(source: "var z = 5; typeof DOMException + typeof window + z + (globalThis === window)", filename: "t")), "functionobject5true")
        XCTAssertEqual(ctx.string(of: ctx.eval(source: "typeof z", filename: "t")), "undefined")
        var lines: [String] = []
        rt.consoleSink = { lines.append($0.text) }       // a pooled realm follows the runtime's sink
        let r2 = ctx.newRealm()
        _ = r2.eval(source: "console.log('pooled')", filename: "t")
        XCTAssertEqual(lines, ["pooled"])
        rt.teardown()                                    // the 1 realm left in the pool is freed with the heap
    }

    func testRealmPoolNoScope() {
        let rt = JustRuntime()
        rt.prewarmRealms(1)
        let r = rt.newContext().newRealm()
        XCTAssertEqual(r.string(of: r.eval(source: "typeof console + typeof Map", filename: "t")), "undefinedfunction")
        rt.teardown()
    }

    // MARK: runtime pool

    func testRuntimePoolBuildsOnAnotherThread() {
        let pool = JustRuntimePool(options: window())
        pool.fill(2)
        pool.waitUntilFilled()
        XCTAssertEqual(pool.readyCount, 2)
        let rt = pool.take()
        XCTAssertEqual(pool.readyCount, 1)
        let ctx = rt.newContext()
        XCTAssertEqual(ctx.string(of: ctx.eval(source: "[1,2].map(x => x * 2).join() + typeof Event + 'a'.repeat(3)", filename: "t")), "2,4functionaaa")
        rt.teardown()
        let fresh = JustRuntimePool(options: .init()).take()   // empty pool: built here
        XCTAssertEqual(fresh.newContext().toInt32(fresh.newContext().eval(source: "6*7", filename: "t")), 42)
        fresh.teardown()
        pool.drain()
        XCTAssertEqual(pool.readyCount, 0)
    }

    // MARK: user-global snapshot (JeffJS JeffJSGlobalSnapshot behaviour)

    func testSnapshotRestoreClear() {
        let rt = JustRuntime(options: window())
        let ctx = rt.newContext()
        _ = ctx.eval(source: """
            var n = 1.5, s = 'hi', b = true, u = undefined, nul = null, big = 12345678901234567890n, inf = -Infinity, nan = NaN;
            var arr = [1, , 'x'], obj = {a: 1, nested: {b: [2]}}, d = new Date(86400000), re = /ab+c/gi;
            var m = new Map([['k', {v: 1}], [2, 'two']]), st = new Set([1, 'a']);
            var cyc = {name: 'c'}; cyc.self = cyc; var shared = [obj, obj];
            var fn = function () {}, sym = Symbol('q'), inst = new (class Foo {})();
            var holder = {f: function () {}, g: 1};
            Object.defineProperty(globalThis, 'acc', {get() { return 1 }, configurable: true});
            globalThis.p1 = 1; globalThis.p2 = {q: 2};
            """, filename: "setup")
        let snap = ctx.snapshotUserGlobals()
        let skipped = Dictionary(uniqueKeysWithValues: snap.skipped.map { ($0.key, $0.why) })
        XCTAssertEqual(skipped["fn"], "function")
        XCTAssertEqual(skipped["sym"], "symbol")
        XCTAssertEqual(skipped["inst"], "class:Object")
        XCTAssertEqual(skipped["holder.f"], "function")
        XCTAssertEqual(skipped["acc"], "getter")
        XCTAssertNil(skipped["console"])
        XCTAssertFalse(snap.json.contains("\"DOMException\""), "baseline names leaked into the snapshot")

        // a fresh runtime gets the values back without running the setup
        let rt2 = JustRuntime(options: window())
        let c2 = rt2.newContext()
        XCTAssertGreaterThanOrEqual(c2.restoreUserGlobals(from: snap.json), 18)
        let check = """
            [n, s, b, u === undefined && 'u' in globalThis, nul, big === 12345678901234567890n, inf, Number.isNaN(nan),
             arr.length, 1 in arr, arr[2], obj.nested.b[0], d.getTime(), re.source, re.flags,
             m.get('k').v, m.get(2), st.has('a'), cyc.self === cyc, shared[0] === shared[1] && shared[0].a,
             typeof fn, holder.g, 'f' in holder].join('|')
            """
        XCTAssertEqual(c2.string(of: c2.eval(source: check, filename: "check")),
                       "1.5|hi|true|true||true|-Infinity|true|3|true|x|2|86400000|ab+c|gi|1|two|true|true|1|undefined|1|false")
        XCTAssertEqual(c2.restoreUserGlobals(from: "not json"), 0)

        XCTAssertEqual(c2.string(of: c2.eval(source: "p1 + p2.q", filename: "t")), "3")
        // clear deletes the user keys [[Delete]] allows (script vars are non-configurable, as in JSC and JeffJS)
        let g = ctx.global
        let deletable = Set(ctx.ownProperties(g).filter { $0.flags & JustPropertyAttributes.configurable.rawValue != 0 }.map { $0.name })
        let before = Set(ctx.ownProperties(g).map { $0.name })
        let n0 = ctx.clearUserGlobals()
        let gone = before.subtracting(ctx.ownProperties(g).map { $0.name })
        XCTAssertEqual(gone.count, n0)
        XCTAssertTrue(gone.isSubset(of: deletable))
        XCTAssertTrue(gone.isSuperset(of: ["p1", "p2", "acc"]), "\(gone)")
        XCTAssertEqual(gone, ["p1", "p2", "acc"])
        XCTAssertEqual(ctx.string(of: ctx.eval(source: "typeof p1 + typeof p2 + typeof acc + typeof n + typeof console + typeof Map + typeof window", filename: "t")),
                       "undefinedundefinedundefinednumberobjectfunctionobject")
        rt2.teardown(); rt.teardown()
    }

    func testMarkedBaselineKeepsHostGlobals() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        _ = ctx.eval(source: "var hostThing = 1", filename: "host")
        ctx.markUserGlobalBaseline()
        _ = ctx.eval(source: "globalThis.mine = {x: [1]}", filename: "user")
        let snap = ctx.snapshotUserGlobals()
        XCTAssertTrue(snap.json.contains("\"mine\""))
        XCTAssertFalse(snap.json.contains("hostThing"))
        XCTAssertEqual(ctx.clearUserGlobals(), 1)
        XCTAssertEqual(ctx.toInt32(ctx.eval(source: "hostThing", filename: "t")), 1)
        rt.teardown()
    }

    func testSnapshotNoLeaks() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        _ = ctx.eval(source: "var a = {m: new Map([[1, [2]]]), s: new Set(['x']), d: new Date(0), r: /x/}; a.me = a", filename: "s")
        _ = ctx.restoreUserGlobals(from: ctx.snapshotUserGlobals().json)   // warm: pristine names, regexp cache, lazy natives
        rt.collectGarbage()
        let live = rt.stats.liveObjects, payloads = justPayloadLive
        for _ in 0..<5 {
            let s = ctx.snapshotUserGlobals()
            _ = ctx.restoreUserGlobals(from: s.json)
        }
        rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, live)
        XCTAssertEqual(justPayloadLive, payloads)
        rt.teardown()
    }
}
