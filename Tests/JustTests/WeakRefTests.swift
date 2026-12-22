// WeakRefTests.swift — BLT-09: WeakRef, FinalizationRegistry, WeakMap, WeakSet (Builtins/WeakRef.swift,
// WeakCollections.swift) over CORE-12's weak table and BLT-28's checkpoint.
// Deterministic behaviour (API surface, JSC error texts, constructor order) = Golden/weakref.jsc.txt, captured from
// the system jsc by Tools/blt09/capture.sh. Collection behaviour (refcount deaths, cycle-collector deaths,
// KeepDuringJob, when cleanup callbacks run) differs from jsc's GC timing by design and is tested here through the
// runtime API: deaths are immediate under refcounting, callbacks run at the end of the next microtask checkpoint
// (after the microtasks), never inside a free.

import XCTest
@testable import Just

final class WeakRefTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { rt.heap }
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// "R <String(result)>" or "E <name>: <message>", the capture's format.
    private func outcome(_ c: JustContext, _ src: String) -> String {
        let v = c.eval(source: src, filename: "w.js")
        if v.isException {
            let e = c.takeException(); defer { c.release(e) }
            let n = c.get(e, "name"), m = c.get(e, "message")
            defer { c.release(n); c.release(m) }
            return "E " + (c.string(of: n) ?? "?") + ": " + (c.string(of: m) ?? "?")
        }
        let s = c.get(c.global, "String")
        let r = c.call(s, this: .undefined, args: [v])
        defer { c.release(v); c.release(s); c.release(r) }
        return "R " + (c.string(of: r) ?? "?")
    }
    @discardableResult
    private func run(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let r = outcome(ctx, src)
        if r.hasPrefix("E ") { XCTFail("threw: \(r)", file: file, line: line) }
        return String(r.dropFirst(2))
    }
    private func drain() { _ = ctx.drainMicrotasks() }

    // MARK: jsc table

    func testCaseTableMatchesJSC() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/weakref.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        func unesc(_ s: Substring) -> String {
            var out = ""; var it = s.makeIterator()
            while let c = it.next() {
                if c == "\\", let n = it.next() { out.append(n == "n" ? "\n" : n == "t" ? "\t" : n) } else { out.append(c) }
            }
            return out
        }
        var n = 0
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let src = unesc(parts[0]), want = unesc(parts[1])
            let c = rt.newContext()                                     // `var` names repeat across cases
            XCTAssertEqual(outcome(c, src), want, src)
            n += 1
        }
        XCTAssertEqual(n, 106)
    }

    // MARK: WeakRef + KeepDuringJob

    func testWeakRefTargetKeptUntilCheckpointThenDiesByRefcount() {
        run("var w = (function(){ return new WeakRef({a: 1}) })();")
        XCTAssertEqual(run("typeof w.deref()"), "object")               // kept by the constructor (AddToKeptObjects)
        drain()                                                          // ClearKeptObjects: the last reference goes
        XCTAssertEqual(run("String(w.deref())"), "undefined")
        // deref keeps a live target again until the next checkpoint
        run("var t = {b: 2}; var w2 = new WeakRef(t);")
        drain()
        run("w2.deref(); t = null;")
        XCTAssertEqual(run("w2.deref().b"), "2")
        drain()
        XCTAssertEqual(run("String(w2.deref())"), "undefined")
    }

    func testWeakRefCycleTargetNeedsTheCollector() {
        run("var w = (function(){ var o = {}; o.self = o; return new WeakRef(o) })();")
        drain()
        XCTAssertEqual(run("typeof w.deref()"), "object")               // only its own cycle holds it now
        drain()                                                          // (that deref kept it for one more checkpoint)
        rt.collectGarbage()
        XCTAssertEqual(run("String(w.deref())"), "undefined")
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    func testDerefLoopKeepsOnce() {
        run("var t = {}; var w = new WeakRef(t); for (var i = 0; i < 10000; i++) w.deref();")
        let t = h.pointee.weak!.assumingMemoryBound(to: JustWeakTable.self)
        XCTAssertLessThanOrEqual(t.pointee.keptCount, 2)
        drain()
        XCTAssertEqual(t.pointee.keptCount, 0)
    }

    func testSymbolTargets() {
        run("var w = (function(){ return new WeakRef(Symbol('s')) })(); var wk = new WeakRef(Symbol.iterator);")
        XCTAssertEqual(run("w.deref().description"), "s")
        drain()
        XCTAssertEqual(run("String(w.deref())"), "undefined")           // a symbol dies by refcount too
        XCTAssertEqual(run("wk.deref() === Symbol.iterator"), "true")   // well-known: immortal
    }

    // MARK: FinalizationRegistry

    func testCallbackRunsAtCheckpointAfterMicrotasksNotDuringFree() {
        run("""
            var log = [];
            var fr = new FinalizationRegistry(function(h){ log.push('cb:' + h) });
            (function(){ fr.register({}, 'a'); fr.register({}, 'b') })();
            var during = log.length;
            Promise.resolve().then(function(){ log.push('micro') });
            """)
        XCTAssertEqual(run("during + ':' + log.length"), "0:0")         // the targets died, nothing ran
        XCTAssertTrue(justWeakHasPendingCleanup(h))
        drain()
        XCTAssertEqual(run("log.join()"), "micro,cb:a,cb:b")
        drain()
        XCTAssertEqual(run("log.length"), "3")                           // once
    }

    func testUnregisterBeforeCleanupCancels() {
        run("""
            var log = []; var tok = {};
            var fr = new FinalizationRegistry(function(h){ log.push(h) });
            (function(){ fr.register({}, 'x', tok); fr.register({}, 'y') })();
            var u1 = fr.unregister(tok), u2 = fr.unregister(tok);
            """)
        XCTAssertEqual(run("u1 + ',' + u2"), "true,false")               // an emptied cell can still be unregistered
        drain()
        XCTAssertEqual(run("log.join()"), "y")
    }

    func testUnregisterWithLiveTargetAndTokenDeath() {
        run("""
            var log = []; var t = {}; var k = {};
            var fr = new FinalizationRegistry(function(h){ log.push(h) });
            fr.register(t, 'live', k);
            var r1 = fr.unregister(k);
            t = null;
            """)
        drain()
        XCTAssertEqual(run("r1 + ':' + log.length"), "true:0")
        // A token that dies first only forgets itself: the cell still fires.
        run("t = {}; (function(){ fr.register(t, 'tokdead', {}) })(); t = null;")
        drain()
        XCTAssertEqual(run("log.join()"), "tokdead")
        XCTAssertEqual(justWeakTargetCount(h), 0)
    }

    func testCycleCollectorDeathQueuesCallback() {
        run("""
            var log = [];
            var fr = new FinalizationRegistry(function(h){ log.push(h) });
            (function(){ var o = {}; o.self = o; fr.register(o, 'cyc') })();
            """)
        drain()
        XCTAssertEqual(run("log.length"), "0")
        rt.collectGarbage()
        XCTAssertEqual(run("log.length"), "0")                           // queued, not run
        drain()
        XCTAssertEqual(run("log.join()"), "cyc")
        XCTAssertEqual(h.pointee.cycleZombies, 0)
    }

    func testRegistryAndTargetGarbageTogetherNoCallback() {
        run("var log = [];")
        let b = base()
        run("""
            (function(){
                var fr = new FinalizationRegistry(function(h){ log.push(h) });
                var o = {fr: fr}; fr.self = fr; o.self = o; fr.register(o, 'never');
            })();
            """)
        drain(); rt.collectGarbage(); drain()
        XCTAssertEqual(run("log.length"), "0")
        assertBack(b, "registry dies with its target")
    }

    func testSymbolTargetAndTokenCallbacks() {
        run("""
            var log = []; var fr = new FinalizationRegistry(function(h){ log.push(h) });
            (function(){ var s = Symbol(); fr.register(s, 'sym', s) })();
            """)
        drain()
        XCTAssertEqual(run("log.join()"), "sym")
    }

    func testCallbackThrowsReportsAndOthersStillRun() {
        let hook: @convention(c) (UnsafeMutableRawPointer, UInt64, UnsafeMutableRawPointer?) -> Void = { _, _, _ in
            weakRefTestErrors += 1
        }
        weakRefTestErrors = 0
        h.pointee.errorHook = hook
        run("""
            var log = [];
            var fr = new FinalizationRegistry(function(h){ log.push(h); if (h === 'b') throw new Error('boom') });
            (function(){ fr.register({}, 'a'); fr.register({}, 'b'); fr.register({}, 'c') })();
            """)
        drain()
        XCTAssertEqual(run("log.join()"), "a,b,c")
        XCTAssertEqual(weakRefTestErrors, 1)
        h.pointee.errorHook = nil
    }

    func testCallbackMayRegisterAndUnregister() {
        run("""
            var log = []; var k = {};
            var fr = new FinalizationRegistry(function(h){
                log.push(h);
                if (h === 'a') { fr.unregister(k); (function(){ fr.register({}, 'late') })() }
            });
            (function(){ fr.register({}, 'a'); fr.register({}, 'b', k); fr.register({}, 'c') })();
            """)
        drain()
        XCTAssertEqual(run("log.join()"), "a,c,late")
    }

    func testCallbackRunsInItsRealm() {
        let c2 = ctx.newRealm()
        let r2 = c2.realm
        c2.defineFunction(on: c2.global, name: "inMyRealm", length: 0) { c, _, _ in .bool(c.owner.heap.pointee.realm == r2) }
        let fr = c2.eval(source: "var seen; new FinalizationRegistry(function(h){ seen = h + ':' + inMyRealm() })", filename: "r2.js")
        XCTAssertFalse(fr.isException)
        ctx.set(ctx.global, "fr2", fr)
        run("(function(){ fr2.register({}, 'held') })();")
        drain()
        let s = c2.eval(source: "seen", filename: "r2.js")
        XCTAssertEqual(c2.string(of: s), "held:true")
        c2.release(s)
        // GetPrototypeFromConstructor falls back to newTarget's realm.
        let nt = c2.eval(source: "var nt = function(){}; nt.prototype = 1; nt", filename: "r2.js")
        ctx.set(ctx.global, "nt2", nt)
        let wrp = c2.eval(source: "WeakRef.prototype", filename: "r2.js")
        ctx.set(ctx.global, "wrp2", wrp)
        XCTAssertEqual(run("var r = Reflect.construct(WeakRef, [{}], nt2); (Object.getPrototypeOf(r) === wrp2) + ',' + (Object.getPrototypeOf(r) === WeakRef.prototype)"), "true,false")
    }

    // MARK: WeakMap / WeakSet

    func testWeakMapEntryDiesWithKey() {
        run("var m = new WeakMap(); var s = new WeakSet(); var k = {}; m.set(k, {big: 1}); s.add(k); (function(){ m.set({}, 1); s.add({}); m.set(Symbol(), 2) })();")
        let m = ctx.get(ctx.global, "m"), s = ctx.get(ctx.global, "s")
        defer { ctx.release(m); ctx.release(s) }
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 1)
        XCTAssertEqual(justMapTable(s.objPtr).pointee.live, 1)
        run("k = null")
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 0)
        XCTAssertEqual(justMapTable(s.objPtr).pointee.live, 0)
        XCTAssertEqual(justWeakTargetCount(h), 0)
    }

    func testWeakMapEphemeronCycleCollected() {
        let b = base()
        run("var m = new WeakMap(); (function(){ for (var i = 0; i < 100; i++) { var k = {}; m.set(k, {k: k}) } })();")
        let m = ctx.get(ctx.global, "m")
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 100)        // value -> key keeps each key alive by count
        rt.collectGarbage()
        XCTAssertEqual(justMapTable(m.objPtr).pointee.live, 0)
        ctx.release(m)
        run("m = null")
        assertBack(b, "ephemeron map")
    }

    func testDeleteDeregisters() {
        run("var m = new WeakMap(); var k = {}; m.set(k, 1); m.delete(k); var s = new WeakSet(); s.add(k); s.delete(k);")
        XCTAssertEqual(justWeakTargetCount(h), 0)
    }

    // MARK: Leaks

    struct Base { var live: Int; var payloads: Int }
    func base() -> Base { drain(); rt.collectGarbage(); return Base(live: h.pointee.liveObjects, payloads: justPayloadLive) }
    func assertBack(_ b: Base, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        drain(); rt.collectGarbage(); drain(); rt.collectGarbage()
        XCTAssertEqual(h.pointee.liveObjects, b.live, "\(what): live objects", file: file, line: line)
        XCTAssertEqual(justPayloadLive, b.payloads, "\(what): payload records", file: file, line: line)
        XCTAssertEqual(h.pointee.cycleZombies, 0, "\(what): zombies", file: file, line: line)
    }

    func testNoLeaks() {
        run("var keep = {};")
        let bodies = [
            "(function(){ var w = new WeakRef({}); w.deref() })()",
            "(function(){ var o = {}; o.o = o; var w = new WeakRef(o); o.w = w })()",
            "(function(){ var fr = new FinalizationRegistry(function(){}); fr.register({}, {held: 1}, {}) })()",
            "(function(){ var fr = new FinalizationRegistry(function(h){ h.x = 1 }); var t = {}; fr.register(t, {}); fr.register(t, {}, t); fr.unregister(t) })()",
            "(function(){ var fr = new FinalizationRegistry(function(){}); fr.register(keep, {fr: fr}); fr.self = fr })()",
            "(function(){ var m = new WeakMap(); var k = {}; m.set(k, {m: m, k: k}); m.set(keep, {m: m}); var s = new WeakSet([k, keep]); s.add(s) })()",
            "(function(){ var m = new WeakMap([[keep, 1]]); m.getOrInsertComputed({}, function(){ return {} }); m.delete(keep) })()",
            "(function(){ var fr = new FinalizationRegistry(function(){ throw 1 }); fr.register(Symbol(), 1) })()",
        ]
        for body in bodies {
            let b = base()
            for _ in 0..<20 { run(body); drain() }
            assertBack(b, body)
        }
        XCTAssertEqual(justWeakTargetCount(h), 0)                         // every holder deregistered on its death
    }
}

nonisolated(unsafe) var weakRefTestErrors = 0
