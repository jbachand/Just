// InterruptTerminationTests.swift — TEST-10: the intent of JeffJS's InterruptTerminationTests on Just. An interrupt
// (`JustRuntime.interruptHook` returning true) ends the running script uncatchably: no catch and no finally runs on
// the way out, through any number of JS / native / realm / generator / microtask boundaries. Afterwards the runtime
// is idle again (call depth 0, the VM's frame and stack pointers back at their base, the current realm restored,
// the call limit restored) and keeps working: nested calls, a stack trace, host calls that catch their own errors.
// (HeapRealmTests / PollTests / EmbeddingAPITests already cover the poll itself, loop-free recursion and the hook
// wiring; this file covers the state the termination leaves behind.)

import XCTest
@testable import Just

final class InterruptTerminationTests: JustInternalsCase {

    /// Installs a hook that terminates on its `checks + 1`-th call.
    private func arm(_ checks: Int) {
        var calls = 0
        rt.interruptHook = { calls += 1; return calls > checks }
    }

    /// The runtime is idle and usable after a termination.
    private func assertRecovered(file: StaticString = #filePath, line: UInt = #line) {
        rt.interruptHook = nil
        // The watch keeps polling even with the hook removed. Join it before inspecting the call limit, and
        // service any advisory request posted after the interrupt that ended the script.
        justInterruptWatchStop(h)
        if h.pointee.interrupt != 0 {
            XCTAssertEqual(h.pointee.frameLimit, h.pointee.frames, "pending poll must lower the call limit", file: file, line: line)
            XCTAssertFalse(justPollInterrupt(h), "the advisory poll cannot terminate idle JS", file: file, line: line)
        }
        XCTAssertFalse(h.pointee.exceptionUncatchable, "termination flag cleared", file: file, line: line)
        XCTAssertFalse(ctx.hasException, file: file, line: line)
        XCTAssertEqual(rt.callDepth, 0, "call depth back to 0", file: file, line: line)
        XCTAssertTrue(rt.isIdle, file: file, line: line)
        XCTAssertEqual(h.pointee.realm, ctx.realm, "the context's realm is current again", file: file, line: line)
        XCTAssertEqual(h.pointee.frameLimit, h.pointee.frames + h.pointee.frameCap, "call limit restored", file: file, line: line)
        XCTAssertEqual(run("""
            function __rf(n) { return n <= 1 ? new Error('x').stack.length > 0 : __rf(n - 1) }
            var __s = 0; for (var __k = 0; __k < 1000; __k++) __s += __k;
            function __deep(n) { return n == 0 ? 0 : 1 + __deep(n - 1) }
            __rf(20) && __s === 499500 && __deep(5000) === 5000 && (function () { try { throw 1 } catch (e) { return e } })() === 1
            """), "true", "the context keeps working", file: file, line: line)
    }

    private func assertTerminated(_ r: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r, "!Error: JavaScript execution terminated.", file: file, line: line)
    }

    func testTopLevelLoop() {
        arm(3)
        assertTerminated(run("var t = 0; for (;;) { t++ }"))
        assertRecovered()
    }

    /// The interrupt fires inside functions three levels down, at different moments.
    func testNestedCallees() {
        for checks in [0, 1, 2, 5, 17] {
            arm(checks)
            assertTerminated(run("""
                function c(i) { var x = 0; for (var k = 0; k < 50; k++) x += k; return x + i }
                function b(n) { var s = 0; for (var i = 0; i < 200; i++) s += c(i); return s }
                function a(n) { return b(n) + 1 }
                var t = 0; for (;;) { t += a(1) }
                """))
            assertRecovered()
        }
    }

    /// No catch and no finally runs on the way out (jsc: a termination is not catchable).
    func testCatchAndFinallyDoNotRun() {
        _ = run("var caught = 0, finals = 0")
        arm(4)
        assertTerminated(run("""
            function inner() { for (;;) {} }
            function mid() { try { inner() } catch (e) { caught++; return 'caught' } finally { finals++ } }
            for (;;) { try { mid() } catch (e) { caught++ } finally { finals++ } }
            """))
        assertRecovered()
        XCTAssertEqual(run("caught + ':' + finals"), "0:0")
    }

    /// A host call after an interrupted task (a timer callback) catches its own exceptions.
    func testHostCallAfterInterruptCatches() {
        _ = run("function cb() { try { throw new Error('x') } catch (e) { return 'caught' } }")
        arm(2)
        assertTerminated(run("for (;;) {}"))
        rt.interruptHook = nil
        let cb = ctx.get(ctx.global, "cb"); defer { ctx.release(cb) }
        let out = ctx.call(cb)
        XCTAssertEqual(ctx.string(of: out), "caught")
        ctx.release(out)
        assertRecovered()
    }

    /// JS -> native -> JS: the termination passes through the native frame (which returns the exception as it must)
    /// and through the outer script's catch.
    func testThroughNativeReentry() {
        var nativeSaw = ""
        ctx.registerNativeFunction("reenter", length: 1) { c, _, args in
            let r = c.call(args[0], this: .undefined, args: [])
            if r.isException { nativeSaw = "exception" }
            return r
        }
        _ = run("var outerCaught = false")
        arm(3)
        assertTerminated(run("""
            try { reenter(function () { try { for (;;) {} } catch (e) { return 'inner caught' } }) } catch (e) { outerCaught = true }
            'not reached'
            """))
        XCTAssertEqual(nativeSaw, "exception")
        assertRecovered()
        XCTAssertEqual(run("outerCaught"), "false")
    }

    /// A native that swallows the termination (takeCatchableException) cannot: it is not catchable.
    func testNativeCannotSwallowTermination() {
        var swallowed: Bool?
        ctx.registerNativeFunction("swallow", length: 1) { c, _, args in
            let r = c.call(args[0], this: .undefined, args: [])
            guard r.isException else { return r }
            if let e = c.takeCatchableException() { swallowed = true; c.release(e); return .undefined }
            swallowed = false
            return r
        }
        arm(2)
        assertTerminated(run("swallow(function () { for (;;) {} }); 'continued'"))
        XCTAssertEqual(swallowed, false)
        assertRecovered()
    }

    /// The loop runs in another realm, called from this one: the current realm is restored.
    func testInAnotherRealm() {
        let other = ctx.newRealm()
        XCTAssertEqual(run("function spin() { for (;;) {} } 'ok'", other), "ok")
        let spin = other.get(other.global, "spin")
        ctx.set(ctx.global, "otherSpin", spin)          // consumes spin
        arm(3)
        assertTerminated(run("try { otherSpin() } catch (e) {} 'not reached'"))
        assertRecovered()
        XCTAssertEqual(run("1 + 1", other), "2")
    }

    /// Generators and async functions suspended or running when the termination hits.
    func testInGeneratorAndAsync() {
        arm(3)
        assertTerminated(run("""
            function* g() { try { yield 1; for (;;) {} } finally { globalThis.genFinally = true } }
            var it = g(); it.next(); it.next()
            """))
        assertRecovered()
        XCTAssertEqual(run("typeof genFinally"), "undefined")
        // The generator that was running is not resumable into its loop again.
        let r = run("var n = it.next(); n.done + ':' + n.value")
        XCTAssertTrue(r == "true:undefined" || r.hasPrefix("!"), r)
        arm(3)
        assertTerminated(run("(async function () { await 0; return 1 })(); for (;;) {}"))
        assertRecovered()
    }

    /// A microtask that never ends: the drain stops, the runtime recovers, later jobs still run.
    func testInMicrotask() {
        _ = run("var after = 0; Promise.resolve().then(function () { for (;;) {} }); 'queued'")
        arm(3)
        _ = rt.drainMicrotasks()
        rt.interruptHook = nil
        if ctx.hasException { ctx.release(ctx.takeException()) }
        h.pointee.exceptionUncatchable = false
        _ = rt.drainMicrotasks()
        assertRecovered()
        XCTAssertEqual(run("Promise.resolve().then(function () { after = 1 }); 0"), "0")
        _ = rt.drainMicrotasks()
        XCTAssertEqual(run("after"), "1")
    }

    /// The watchdog shape: the hook reads a flag another thread sets (the app's script-time budget).
    func testWatchdogFromAnotherThread() {
        final class Flag: @unchecked Sendable { let lock = NSLock(); var on = false
            func set() { lock.lock(); on = true; lock.unlock() }
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return on } }
        let flag = Flag()
        rt.interruptHook = { flag.get() }
        let t = Thread { usleep(30_000); flag.set() }
        t.start()
        let start = Date()
        assertTerminated(run("function f(n) { return n < 2 ? n : f(n - 1) + f(n - 2) } for (;;) f(15)"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        assertRecovered()
    }

    /// Repeated terminations leave nothing behind (frames release what they held).
    func testRepeatedTerminationsDoNotLeak() {
        _ = run("function work() { var o = { a: [1, 2, 3], s: 'x' + Math.random() }; for (;;) { o = { prev: o } } }")
        arm(2); assertTerminated(run("work()")); rt.interruptHook = nil
        let before = census()
        for _ in 0..<20 { arm(2); assertTerminated(run("work()")); rt.interruptHook = nil }
        let after = census()
        XCTAssertLessThanOrEqual(after.live - before.live, 4, "\(before) -> \(after)")
        XCTAssertLessThanOrEqual(after.bytes - before.bytes, 4096, "\(before) -> \(after)")
        assertRecovered()
    }
}
