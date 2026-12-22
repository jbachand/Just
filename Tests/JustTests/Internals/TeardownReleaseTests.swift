// TeardownReleaseTests.swift — TEST-10: the intent of JeffJS's RuntimeTeardownReleaseTests on Just. Tearing a runtime
// down must give the whole JS heap back — objects, strings, payload records (Map tables, array elements, regexps,
// promises, generators), compiled code — including everything still reachable from the global object and from a
// second realm that cross-references the first (the app tears a page's engine down per navigation; the watch makes a
// runtime per page). Measured as the process's malloc bytes in use across many runtime lifetimes, plus the Swift
// facade objects (runtime, contexts, host-function closures) being deallocated.

import XCTest
#if canImport(Darwin)
import Darwin
#endif
@testable import Just

final class TeardownReleaseTests: XCTestCase {

    /// Closures, classes, tagged templates, regexps, generators, Map / Set, promises, typed arrays, strings, cycles, a
    /// few thousand objects, and a builtin prototype pointing back into the script's graph.
    static let pageScript = """
        var keep = { list: [], fns: [], tag: function (s) { return s } };
        function mk(i) { var o = { i: i, s: 'v' + i + 'xxxxxxxxxxxxxxxxxxxxxxxx', a: [i, i + 1], self: null }; o.self = o; return o }
        for (var i = 0; i < 3000; i++) keep.list.push(mk(i));
        class K { constructor(x) { this.x = x } get y() { return this.x * 2 } static z() { return 1 } }
        for (var i = 0; i < 200; i++) keep.list.push(new K(i));
        for (var i = 0; i < 50; i++) (function (j) { keep.fns.push(function () { return j + keep.list.length }) })(i);
        keep.tpl = keep.tag`a${1}b${2}c`;
        keep.re = /ab+c/g; keep.re.exec('xabbbc');
        keep.gen = (function* () { yield 1; yield 2 })(); keep.gen.next();
        keep.map = new Map(); for (var i = 0; i < 500; i++) keep.map.set('k' + i, keep.list[i]);
        keep.set = new Set(keep.list.slice(0, 300));
        keep.p = Promise.resolve(keep); keep.p.then(function (v) { v.resolved = true });
        keep.pending = new Promise(function () {});
        keep.bytes = new Uint8Array(4096); keep.f64 = new Float64Array(512);
        keep.big = 'y'.repeat(20000);
        keep.json = JSON.parse(JSON.stringify(keep.list.slice(0, 200).map(function (o) { return { i: o.i, s: o.s } })));
        keep.wm = new WeakMap([[keep.list[1], keep.list[2]]]);
        keep.err = new Error('kept', { cause: keep.list[3] }); keep.err.stack;
        Object.prototype.__mark = keep;
        Array.prototype.__fn = keep.fns[0];
        keep.list.length
        """

    #if canImport(Darwin)
    private func mallocInUse() -> Int {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Int(s.size_in_use)
    }
    #endif

    private func onePage(realms: Bool) {
        let rt = JustRuntime()
        let a = rt.newContext()
        let v = a.eval(source: Self.pageScript, filename: "page.js")
        XCTAssertFalse(v.isException, a.string(of: a.takeException()) ?? "?")
        a.release(v)
        if realms {
            let b = a.newRealm()
            let w = b.eval(source: Self.pageScript, filename: "frame.js")
            XCTAssertFalse(w.isException)
            b.release(w)
            // Cross-realm references both ways: the frame holds the page's graph and the page holds the frame's.
            let ka = a.get(a.global, "keep"), kb = b.get(b.global, "keep")
            b.set(b.global, "parentKeep", a.retain(ka))
            a.set(a.global, "frameKeep", b.retain(kb))
            a.set(ka, "frameGlobal", b.retain(b.global))
            a.release(ka); b.release(kb)
        }
        _ = rt.drainMicrotasks()
        rt.teardown()
    }

    /// The memory a page's runtime used comes back when it is torn down, whatever still references it.
    func testTeardownReturnsTheHeap() throws {
        #if canImport(Darwin)
        try XCTSkipIf(ProcessInfo.processInfo.environment["JUST_POISON"] == "1", "poisoning keeps freed blocks in quarantine")
        for realms in [false, true] {
            onePage(realms: realms); onePage(realms: realms)          // process-wide one-time state (tables, keys)
            let before = mallocInUse()
            let pages = 8
            for _ in 0..<pages { onePage(realms: realms) }
            let grown = mallocInUse() - before
            // One page holds well over 1 MB; a page's heap left behind shows as pages x that.
            XCTAssertLessThan(grown, 256 << 10, "realms \(realms): \(grown / pages) bytes per torn-down runtime left in malloc")
        }
        #else
        throw XCTSkip("malloc zone statistics are Darwin-only")
        #endif
    }

    /// The Swift side goes too: the runtime, its contexts, and the host closures they registered.
    func testFacadeObjectsAreReleased() {
        final class Probe { var dead = false }
        weak var wrt: JustRuntime?
        weak var wctx: JustContext?
        weak var wrealm: JustContext?
        let probe = Probe()
        final class Token { let p: Probe; init(_ p: Probe) { self.p = p }; deinit { p.dead = true } }
        do {
            let rt = JustRuntime()
            let ctx = rt.newContext()
            let other = ctx.newRealm()
            let tok = Token(probe)
            ctx.registerNativeFunction("hostCb", length: 0) { c, _, _ in _ = tok; return c.number(1) }
            let v = ctx.eval(source: Self.pageScript + "; globalThis.cb = hostCb; hostCb()", filename: "page.js")
            XCTAssertFalse(v.isException)
            ctx.release(v)
            wrt = rt; wctx = ctx; wrealm = other
            rt.teardown()
        }
        XCTAssertNil(wctx, "a context outlived its torn-down runtime")
        XCTAssertNil(wrealm, "a realm context outlived its torn-down runtime")
        XCTAssertNil(wrt, "the runtime outlived teardown and its last reference")
        XCTAssertTrue(probe.dead, "a host closure outlived the heap")
    }

    /// Teardown with work still queued: microtasks never drained, a generator suspended inside try/finally, a
    /// promise chain mid-way, an async function awaiting a promise that never settles.
    func testTeardownWithPendingWork() {
        for _ in 0..<5 {
            let rt = JustRuntime()
            let ctx = rt.newContext()
            let v = ctx.eval(source: Self.pageScript + """
                ;var g = (function* () { try { yield 1; yield 2 } finally { keep.closed = true } })(); g.next();
                Promise.resolve(1).then(function () { return keep }).then(function (k) { k.done = 1 });
                (async function () { await new Promise(function () {}); keep.never = 1 })();
                """, filename: "pending.js")
            XCTAssertFalse(v.isException, ctx.string(of: ctx.takeException()) ?? "?")
            ctx.release(v)
            XCTAssertTrue(ctx.hasPendingJobs, "the chain is still queued")
            rt.teardown()
            XCTAssertTrue(rt.isTornDown)
        }
    }
}
