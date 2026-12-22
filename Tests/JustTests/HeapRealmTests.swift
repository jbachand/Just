import XCTest
@testable import Just

/// CORE-11: heap limits and accounting, the interrupt poll, realms, resetGlobalLexicals.
final class HeapRealmTests: XCTestCase {
    func run(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }

    // MARK: interrupt polling

    func testInterruptHookStopsAnInfiniteLoop() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var polls = 0
        rt.interruptHook = { polls += 1; return polls >= 3 }
        let r = run(ctx, "var i = 0; while (true) { i++ }")
        XCTAssertTrue(r.contains("terminated"), r)
        XCTAssertGreaterThanOrEqual(polls, 3)
        XCTAssertFalse(rt.heap.pointee.exceptionUncatchable)   // takeException cleared it
        rt.interruptHook = nil
        XCTAssertEqual(run(ctx, "1 + 1"), "2")                  // the runtime is usable afterwards
    }

    func testInterruptHookStopsUnboundedRecursionOfCalls() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var polls = 0
        rt.interruptHook = { polls += 1; return polls >= 2 }
        let r = run(ctx, "function f(n) { return n < 3 ? n : f(n - 1) + f(n - 2) } function g() { for (;;) f(12) } g()")
        XCTAssertTrue(r.contains("terminated"), r)
    }

    func testInterruptReachesLoopFreeRecursion() {          // only the call guard can see this one
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var polls = 0
        rt.interruptHook = { polls += 1; return polls >= 2 }
        let r = run(ctx, "function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2) } fib(60)")
        XCTAssertTrue(r.contains("terminated"), r)
        XCTAssertEqual(run(ctx, "function g(n) { return n == 0 ? 0 : 1 + g(n - 1) } g(100)"), "100")   // limit restored
    }

    func testNoHookNoCost() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(run(ctx, "var s = 0; for (var i = 0; i < 200000; i++) s += i; s"), "19999900000")
    }

    // MARK: memory limit

    func testStringAccountingBalances() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let h = rt.heap
        let base = h.pointee.bytes
        var live: [JustValue] = []
        for n in [2, 40, 1000, 70_000] {
            var units = [UInt16](repeating: 0x41, count: n)
            live.append(units.withUnsafeMutableBufferPointer { justNewStringUTF16(h, $0.baseAddress!, n) })
            var l1 = [UInt8](repeating: 0x42, count: n)
            live.append(l1.withUnsafeMutableBufferPointer { justNewStringLatin1(h, $0.baseAddress!, n) })
        }
        XCTAssertGreaterThan(h.pointee.bytes, base + 70_000)
        // ropes: concat of long strings, flatten (drops the children), then free everything
        let a = justDupped(live[7]), b = justDupped(live[6])
        let rope = justConcat(h, a, b)
        XCTAssertGreaterThan(h.pointee.bytes, base + 140_000)
        _ = justStringUnits(h, rope)                       // flattens
        justFree(h, rope)
        for v in live { justFree(h, v) }
        XCTAssertEqual(h.pointee.bytes, base)
    }

    func testBuilderAccounting() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let h = rt.heap
        let base = h.pointee.bytes
        var b = JustStringBuilder(h)
        for _ in 0..<5000 { b.append(unit: 0x61) }
        let s = b.finish()
        XCTAssertGreaterThan(h.pointee.bytes, base + 5000)
        justFree(h, s)
        XCTAssertEqual(h.pointee.bytes, base)
    }

    func testMemoryLimitTerminatesStringGrowth() {
        var o = JustOptions(); o.memoryLimit = 4 << 20
        let rt = JustRuntime(options: o); defer { rt.teardown() }
        let h = rt.heap
        var s = justNewString(h, "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx")
        var r = JustValue.undefined
        for _ in 0..<40 {
            r = justConcat(h, justDupped(s), s)
            if r.isException { break }
            s = r
        }
        XCTAssertTrue(r.isException)
        XCTAssertTrue(h.pointee.exceptionUncatchable)
        let e = justTakeException(h)
        XCTAssertEqual(justToSwiftString(h, justGetV(h, e, JA.message)), "Out of memory")
        justFree(h, e)                                 // both operands were consumed by the failing concat
        XCTAssertFalse(h.pointee.exceptionUncatchable)
    }

    func testMemoryLimitTerminatesObjectGrowthAtPoll() {
        var o = JustOptions(); o.memoryLimit = 2 << 20
        let rt = JustRuntime(options: o); defer { rt.teardown() }
        let ctx = rt.newContext()
        let r = run(ctx, "var head = {n: null}; var cur = head; for (var i = 0; i < 10000000; i++) { var o = {n: null}; cur.n = o; cur = o } 1")
        XCTAssertEqual(r, "!RangeError: Out of memory")
    }

    // MARK: realms and teardown

    func testRealmsAreIndependent() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let a = rt.newContext()
        let b = a.newRealm()
        XCTAssertNotEqual(a.realm, b.realm)
        XCTAssertNotEqual(a.realm.pointee.global, b.realm.pointee.global)
        XCTAssertNotEqual(a.realm.pointee.intrinsics[Int(JustIntrinsic.objectProto.rawValue)].bits,
                          b.realm.pointee.intrinsics[Int(JustIntrinsic.objectProto.rawValue)].bits)
        _ = run(a, "var onlyInA = 1")
        XCTAssertTrue(run(b, "onlyInA").hasPrefix("!ReferenceError"))
        XCTAssertEqual(run(a, "onlyInA"), "1")
    }

    func testRealmDestroyReleasesItsGraph() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let h = rt.heap
        let before = h.pointee.liveObjects
        let r = justRealmCreate(h)
        let created = h.pointee.liveObjects
        let index = Int(r.pointee.index)
        XCTAssertGreaterThan(created, before)
        justEnterRealm(h, h.pointee.realms[0]!)
        justRealmDestroy(h, r)
        XCTAssertLessThan(h.pointee.liveObjects, created)      // what is left is cycles (constructor <-> prototype) for CORE-12
        XCTAssertNil(h.pointee.realms[index])
    }

    func testRuntimeCreateTeardownLoop() {
        for _ in 0..<20 {
            var o = JustOptions(); o.memoryLimit = 1 << 28
            let rt = JustRuntime(options: o)
            let c = rt.newContext()
            _ = run(c, "var a = 'x' + 'y'; var o = {k: a}; o.k")
            _ = c.newRealm()
            rt.teardown()
        }
    }

    // MARK: resetGlobalLexicals

    func testResetGlobalLexicalsDropsLetConstValues() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(run(ctx, "let a = {k: 1}; const b = {z: 2}; var v = 5; a.k + v + b.z"), "8")
        let live = rt.heap.pointee.liveObjects
        ctx.resetGlobalLexicals()
        XCTAssertEqual(run(ctx, "v"), "5")                                  // var survives
        XCTAssertEqual(run(ctx, "typeof a"), "undefined")
        XCTAssertLessThan(rt.heap.pointee.liveObjects, live)                // {k:1} and {z:2} released
        XCTAssertEqual(run(ctx, "let a = 2; a"), "2")                       // can be declared again
    }
}
