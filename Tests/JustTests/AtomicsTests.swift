// AtomicsTests.swift — BLT-15: the Atomics namespace.
//
// * JS table: Golden/atomics.cases.txt run under the system jsc by Tools/blt15/capture.sh (-> atomics.jsc.txt):
//   shape, brand / kind / detached / index checks in jsc's order, conversion logs, every op on every integer kind
//   (wrap-around, sign, BigInt truncation), resizable / growable buffers and resizes inside conversions, wait /
//   waitAsync / notify results that settle synchronously, notify counts against pending async waiters (aliases by
//   byte address across views and kinds), isLockFree, pause.
// * [[CanBlock]] false: Golden/atomics.noblock.{cases,jsc}.txt from `jsc --can-block-is-false` (a window agent).
// * Error texts: every `rt.atomics.*` probe of Scripts/just_jsc_probes.js is evaluated and compared with the capture.
// * waitAsync on the event loop (notify -> "ok" as a task, timeout -> "timed-out", the timeout timer cancelled by a
//   notify), the process-wide waiter list, teardown with pending waiters, leaks.
// * Two runtimes on two threads over ONE shared block (external SharedArrayBuffer bytes in each heap): blocking
//   wait / notify, waitAsync woken from the other thread, and concurrent Atomics.add totals (real atomics).

import Foundation
import XCTest
@testable import Just

final class AtomicsTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { ctx.h }

    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    static func run(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }
    func run(_ src: String) -> String { Self.run(ctx, src) }

    func table(_ casesName: String, _ goldName: String, _ ctx: JustContext) -> (ran: Int, bad: [String]) {
        let cases = ArrayBufferTests.read(casesName).split(separator: "\n").map(String.init)
        let gold = ArrayBufferTests.read(goldName).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bad: [String] = [], ran = 0, skipped: [String] = []
        for (i, src) in cases.enumerated() {
            let want = gold[i]
            let got = Self.run(ctx, src)
            if ArrayBufferTests.frontEndGap(got, want) { skipped.append("[\(i + 1)] \(got.prefix(90))"); continue }
            ran += 1
            if got != want { bad.append("[\(i + 1)] \(src)\n    want: \(want)\n    just: \(got)") }
        }
        print("AtomicsTests \(casesName): \(ran) ran, \(skipped.count) skipped, \(bad.count) mismatches")
        if ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1" { skipped.forEach { print("SKIP " + $0) } }
        return (ran, bad)
    }

    func testJscTable() {
        let (ran, bad) = table("atomics.cases.txt", "atomics.jsc.txt", ctx)
        XCTAssertEqual(bad, [])
        XCTAssertGreaterThan(ran, 255)
    }

    func testCannotBlockTable() {
        rt.agentCanBlock = false
        let (ran, bad) = table("atomics.noblock.cases.txt", "atomics.noblock.jsc.txt", ctx)
        XCTAssertEqual(bad, [])
        XCTAssertEqual(ran, 10)
        rt.agentCanBlock = true
        XCTAssertEqual(run("Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 0)"), "timed-out")
    }

    func testWindowAgentCannotBlock() {
        var o = JustOptions(); o.globalScope = .window
        let wrt = JustRuntime(options: o)
        defer { wrt.teardown() }
        XCTAssertFalse(wrt.agentCanBlock)
        let c = wrt.newContext()
        XCTAssertEqual(Self.run(c, "Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 0)"),
                       "THROW TypeError: " + JustAtomicsText.cannotWait.description)
        XCTAssertEqual(Self.run(c, "JSON.stringify(Atomics.waitAsync(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 0))"),
                       "{\"async\":false,\"value\":\"timed-out\"}")
        var w = JustOptions(); w.globalScope = .worker
        let wk = JustRuntime(options: w); defer { wk.teardown() }
        XCTAssertTrue(wk.agentCanBlock)
        XCTAssertTrue(rt.agentCanBlock)                    // .none = jsc's shell: can block
    }

    func testProbeTextsFromJS() {
        var bad: [String] = [], ran = 0
        for row in jscCapturedTexts where row.id.hasPrefix("rt.atomics") {
            let want = "THROW \(row.name): \(row.text)"
            let got = run(row.src)
            ran += 1
            if got != want { bad.append("\(row.id): \(row.src)\n    jsc : \(want)\n    just: \(got)") }
        }
        XCTAssertEqual(bad, [])
        XCTAssertEqual(ran, 13)
    }

    /// Every JustAtomicsText literal is a jsc capture.
    func testTextsMatchJsc() {
        func cap(_ id: String) -> String { jscCapturedTexts.first { $0.id == id }?.text ?? "<no probe \(id)>" }
        typealias A = JustAtomicsText
        let fixed: [(StaticString, String)] = [
            (A.notTypedArray, "rt.atomics.notTA"), (A.integerKind, "rt.atomics.kind"), (A.integerKind, "rt.atomics.kindClamped"),
            (A.waitableKind, "rt.atomics.waitKind"), (A.waitableKind, "rt.atomics.waitKindWait"),
            (A.notShared, "rt.atomicsNotShared"), (A.notShared, "rt.atomics.waitAsyncNotShared"),
            (A.bounds, "rt.atomics.bounds"), (A.indexNegative, "rt.atomics.indexNeg"), (A.indexTooLarge, "rt.atomics.indexLarge"),
            (JustTAText.detached, "rt.atomics.detached"), (JustTAText.detached, "rt.atomics.detachedConv"),
            (A.pause, "rt.atomics.pause"),
        ]
        for (t, id) in fixed { XCTAssertEqual(t.description, cap(id), id) }
        let noblock = ArrayBufferTests.read("atomics.noblock.jsc.txt").split(separator: "\n").map(String.init)
        XCTAssertEqual(noblock[0], "THROW TypeError: " + A.cannotWait.description)
    }

    // MARK: waitAsync on the event loop

    func testWaitAsyncNotifyAndTimeout() {
        let src = """
        var log = [];
        var a = new Int32Array(new SharedArrayBuffer(16));
        var r1 = Atomics.waitAsync(a, 0, 0);
        var r2 = Atomics.waitAsync(a, 0, 0, 100000);
        var r3 = Atomics.waitAsync(a, 1, 0, 5);
        r1.value.then(function (v) { log.push('r1:' + v) });
        r2.value.then(function (v) { log.push('r2:' + v) });
        r3.value.then(function (v) { log.push('r3:' + v) });
        Promise.resolve().then(function () { log.push('micro') });
        log.push('notify=' + Atomics.notify(a, 0, 1));
        r1.async + ',' + r2.async + ',' + r3.async
        """
        XCTAssertEqual(run(src), "true,true,true")
        XCTAssertEqual(justAtomicsWaiters.count(), 2)      // r2 (index 0) and r3 (index 1); r1 left with the notify
        XCTAssertEqual(rt.pendingTimerCount, 2)
        let t0 = Date()
        _ = rt.runLoop(until: .condition({ [unowned self] in self.run("log.length") == "4" }))
        XCTAssertEqual(run("log.join()"), "notify=1,micro,r1:ok,r3:timed-out")
        XCTAssertEqual(run("Atomics.notify(a, 0)"), "1")
        _ = rt.runLoop(until: .idle)                       // r2's 100 s timer was cancelled by the notify's task
        XCTAssertLessThan(Date().timeIntervalSince(t0), 5)
        XCTAssertEqual(run("log.join()"), "notify=1,micro,r1:ok,r3:timed-out,r2:ok")
        XCTAssertEqual(rt.pendingTimerCount, 0)
        XCTAssertEqual(justAtomicsWaiters.count(), 0)
        XCTAssertEqual(justAtomicsWaiters.async.count, 0)
    }

    func testTeardownWithPendingWaiters() {
        let other = JustRuntime()
        let c = other.newContext()
        XCTAssertEqual(Self.run(c, "var a = new Int32Array(new SharedArrayBuffer(8)); Atomics.waitAsync(a, 0, 0); Atomics.waitAsync(a, 1, 0, 50000); var b = Atomics.waitAsync(a, 1, 0); Atomics.notify(a, 1, 1)"), "1")
        XCTAssertEqual(justAtomicsWaiters.count(), 2)
        other.teardown()                                   // drops both pending waiters and the posted "ok" task
        XCTAssertEqual(justAtomicsWaiters.count(), 0)
        XCTAssertEqual(justAtomicsWaiters.async.count, 0)
    }

    func testNoLeaks() {
        // Each case runs once first: a first compile of a new script text allocates immortal records.
        for src in [
            "var a=new BigInt64Array(new SharedArrayBuffer(16)); Atomics.add(a, 0, 5n); Atomics.compareExchange(a, 0, 5n, -1n); Atomics.store(a, 1, 2n**70n)",
            "var b=new ArrayBuffer(8); var v=new Int32Array(b); try { Atomics.add(v, 0, {valueOf(){ b.transfer(); return 1 }}) } catch (e) { e.message }",
            "var s=new Int32Array(new SharedArrayBuffer(8)); var p=Atomics.waitAsync(s, 0, 0, 1); var q=Atomics.waitAsync(s, 1, 0); Atomics.notify(s, 1); JSON.stringify(Atomics.waitAsync(s, 0, 1))",
            "var s=new Int32Array(new SharedArrayBuffer(8)); var p=Atomics.waitAsync(s, 1, 0, 1000); p.value.then(function(){}); Atomics.notify(s, 1)",
            "try { Atomics.store(new BigInt64Array(1), 0, 1.5) } catch (e) { e.message }",
        ] {
            var before = 0
            for pass in 0..<2 {
                if pass == 1 { before = justPayloadLive }
                _ = run(src)
                _ = rt.runLoop(until: .idle)
                _ = run("a=b=v=s=p=q=undefined; 0")
                _ = rt.collectGarbage()
            }
            XCTAssertEqual(justPayloadLive, before, src)
        }
        XCTAssertEqual(justAtomicsWaiters.count(), 0)
        XCTAssertEqual(rt.pendingTimerCount, 0)
    }

    // MARK: Real atomics across threads (two heaps over one shared block)

    /// A runtime on its own thread with `sab` = an external SharedArrayBuffer over `block`; `body` runs there.
    final class Agent: @unchecked Sendable {
        let thread: Thread
        let done = DispatchSemaphore(value: 0)
        var results: [String] = []
        init(block: UnsafeMutableRawPointer, bytes: Int, _ body: @escaping (JustRuntime, JustContext) -> [String]) {
            var me: Agent!
            thread = Thread { [block] in
                let rt = JustRuntime()
                let c = rt.newContext()
                let sab = justNewExternalArrayBuffer(c.h, data: block, byteLength: bytes, release: nil, opaque: nil, shared: true)
                _ = justDefineValue(c.h, c.h.pointee.realm.pointee.global, justAtom(c.h, "sab"), sab, flags: 7)
                me.results = body(rt, c)
                rt.teardown()
                me.done.signal()
            }
            thread.stackSize = 8 << 20
            me = self
        }
        func start() { thread.start() }
        func join() -> [String] { done.wait(); return results }
    }

    func withBlock(_ bytes: Int, _ f: (UnsafeMutableRawPointer) -> Void) {
        let block = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
        block.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
        f(block)
        block.deallocate()
    }

    func waitUntil(_ what: String, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(10)
        while !cond() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            usleep(200)
        }
    }

    func testCrossThreadWaitNotify() {
        withBlock(16) { block in
            let waiter = Agent(block: block, bytes: 16) { _, c in
                [Self.run(c, "var i = new Int32Array(sab); Atomics.wait(i, 0, 0, 10000)"),
                 Self.run(c, "Atomics.load(i, 0)"),
                 Self.run(c, "Atomics.wait(i, 1, 0, 20)")]          // nobody notifies: times out
            }
            waiter.start()
            waitUntil("the waiter") { justAtomicsWaiters.count(UInt(bitPattern: block)) == 1 }
            let notifier = Agent(block: block, bytes: 16) { _, c in
                [Self.run(c, "var i = new Int32Array(sab); Atomics.store(i, 0, 7); Atomics.notify(i, 0)"),
                 Self.run(c, "Atomics.notify(new BigInt64Array(sab), 1)")]  // nobody at byte 8
            }
            notifier.start()
            XCTAssertEqual(notifier.join(), ["1", "0"])
            XCTAssertEqual(waiter.join(), ["ok", "7", "timed-out"])
            XCTAssertEqual(justAtomicsWaiters.count(), 0)
        }
    }

    func testCrossThreadWaitAsync() {
        withBlock(16) { block in
            let address = UInt(bitPattern: block) + 4
            let waiter = Agent(block: block, bytes: 16) { rt, c in
                var out = [Self.run(c, "var log = []; var i = new Int32Array(sab); var r = Atomics.waitAsync(i, 1, 0, 30000); r.value.then(function (v) { log.push(v) }); r.async")]
                let end = Date().addingTimeInterval(10)
                _ = rt.runLoop(until: .condition({ Self.run(c, "log.length") == "1" || Date() > end }))
                out.append(Self.run(c, "log.join() + ',' + Atomics.load(i, 1)"))
                out.append(String(rt.pendingTimerCount))
                return out
            }
            waiter.start()
            waitUntil("the async waiter") { justAtomicsWaiters.count(address) == 1 }
            let notifier = Agent(block: block, bytes: 16) { _, c in
                [Self.run(c, "var i = new Int32Array(sab); Atomics.store(i, 1, 3); Atomics.notify(i, 1)")]
            }
            notifier.start()
            XCTAssertEqual(notifier.join(), ["1"])
            XCTAssertEqual(waiter.join(), ["true", "ok,3", "0"])
        }
    }

    func testConcurrentAddIsAtomic() {
        withBlock(32) { block in
            let n = JustTestEnv.scale(full: 200_000, fast: 20_000)
            let src = "var i = new Int32Array(sab); var b = new BigInt64Array(sab, 8); var u = new Uint8Array(sab, 24); " +
                      "for (var k = 0; k < \(n); k++) { Atomics.add(i, 0, 1); Atomics.sub(b, 0, 2n); Atomics.add(u, 0, 1); Atomics.or(i, 1, 1 << (k & 31)) } 0"
            let agents = (0..<4).map { _ in Agent(block: block, bytes: 32) { _, c in [Self.run(c, src)] } }
            agents.forEach { $0.start() }
            for a in agents { XCTAssertEqual(a.join(), ["0"]) }
            XCTAssertEqual(block.load(as: Int32.self), Int32(4 * n))
            XCTAssertEqual(block.load(fromByteOffset: 4, as: UInt32.self), 0xFFFF_FFFF)
            XCTAssertEqual(block.load(fromByteOffset: 8, as: Int64.self), -Int64(8 * n))
            XCTAssertEqual(Int(block.load(fromByteOffset: 24, as: UInt8.self)), (4 * n) & 0xFF)
        }
    }

    // MARK: Memory operations directly

    func testAtomicRMWWidths() {
        withBlock(16) { p in
            XCTAssertEqual(justAtomicRMW(JustTAKind.uint8, p, JustAtomicsOp.add, 255, 0), 0)
            XCTAssertEqual(justAtomicRMW(JustTAKind.uint8, p, JustAtomicsOp.add, 2, 0), 255)
            XCTAssertEqual(justAtomicRMW(JustTAKind.uint8, p, JustAtomicsOp.load, 0, 0), 1)
            XCTAssertEqual(justAtomicRMW(JustTAKind.int16, p + 2, JustAtomicsOp.sub, 1, 0), 0)
            XCTAssertEqual(justAtomicRMW(JustTAKind.int16, p + 2, JustAtomicsOp.load, 0, 0), 0xFFFF)
            XCTAssertEqual(justAtomicRMW(JustTAKind.uint32, p + 4, JustAtomicsOp.compareExchange, 0, 9), 0)
            XCTAssertEqual(justAtomicRMW(JustTAKind.uint32, p + 4, JustAtomicsOp.compareExchange, 1, 5), 9)
            XCTAssertEqual(justAtomicRMW(JustTAKind.bigInt64, p + 8, JustAtomicsOp.xor, ~0, 0), 0)
            XCTAssertEqual(justAtomicRMW(JustTAKind.bigInt64, p + 8, JustAtomicsOp.exchange, 1, 0), ~0)
            // Misaligned element (host bytes only): the plain fallback gives the same results.
            XCTAssertEqual(justAtomicRMW(JustTAKind.int32, p + 1, JustAtomicsOp.store, 0x01020304, 0), 0x01020304)
            XCTAssertEqual(justAtomicRMW(JustTAKind.int32, p + 1, JustAtomicsOp.add, 1, 0), 0x01020304)
            XCTAssertEqual(justAtomicRMW(JustTAKind.int32, p + 1, JustAtomicsOp.compareExchange, 0x01020305, 7), 0x01020305)
            XCTAssertEqual(justAtomicRMW(JustTAKind.int32, p + 1, JustAtomicsOp.load, 0, 0), 7)
        }
    }
}
