import XCTest
@testable import Just

/// PERF-1: the back-edge interrupt poll by bytecode patching (VM/Poll.swift). A request rewrites every registered
/// backward-branch op word to `pollBackEdge`; the arm restores the word, polls, and runs the original op.
final class PollTests: XCTestCase {
    func run(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v) ?? "?"
    }

    /// Back-edges of every branch form are registered (and nothing forward is).
    func testBackEdgesRegistered() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let t = rt.heap.pointee.backEdges!.assumingMemoryBound(to: JustBackEdgeTable.self)
        let before = t.pointee.count
        XCTAssertEqual(run(ctx, "function a(){ if (1 < 2) return 1; return 0 } a()"), "1")
        XCTAssertEqual(t.pointee.count, before, "no loop, no back-edge")
        XCTAssertEqual(run(ctx, """
            function b(n){ let s = 0; for (let i = 0; i < n; i++) s = (s + i) | 0; return s }
            function c(n){ let s = 0, i = 0; while (i != n) { s += i; i++ } return s }
            function d(o){ let k = 0; do { k++ } while (o.x > k && k < 100); return k }
            b(10) + c(10) + d({x: 5})
            """), "95")
        XCTAssertGreaterThanOrEqual(t.pointee.count - before, 3)
        for i in 0..<t.pointee.count {
            let p = t.pointee.sites![i]
            let op = JOp(rawValue: UInt8(truncatingIfNeeded: p.pointee))!
            XCTAssertNotEqual(op, .pollBackEdge)
        }
    }

    /// Patched words run the original op after the poll: results are unchanged by any number of polls, for the
    /// register forms, the quickened forms, and the stack forms (cmpBr / ifTrue with operands on the stack).
    func testPatchedLoopsKeepTheirResults() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var polls = 0
        rt.interruptHook = { polls += 1; return false }
        let src = """
            function b(n){ let s = 0; for (let i = 0; i < n; i++) s = (s + i) | 0; return s }
            function c(n){ let s = 0, i = 0; while (i != n) { s += i; i++ } return s }
            function d(o, n){ let k = 0; do { k++ } while (o.x > k && k < n); return k }
            function e(n){ let s = 0.5; for (let i = 0; i < n; i++) s = s * 1.0000001 + 0.25; return s > 0 ? 1 : 0 }
            var r = 0; for (var j = 0; j < 40; j++) r = (r + b(20000) + c(20000) + d({x: 1e9}, 20000)) | 0;
            r * 2 + e(200000)
            """
        let want = run(ctx, src)
        XCTAssertFalse(want.hasPrefix("!"), want)
        // Patch by hand between runs too (the owner-thread path of the cycle trigger).
        justRequestInterrupt(rt.heap)
        XCTAssertEqual(run(ctx, src), want)
        XCTAssertGreaterThan(polls, 0, "the watch's requests reached a back-edge")
        rt.interruptHook = nil
        XCTAssertEqual(run(ctx, src), want)
    }

    func testInterruptRoundTripsAllBackEdgeFlags() throws {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        _ = run(ctx, "function spin(n){ while (--n > 0) {} }")
        let table = rt.heap.pointee.backEdges!.assumingMemoryBound(to: JustBackEdgeTable.self)
        let site = try XCTUnwrap(table.pointee.sites?[0])
        let opcode = site.pointee & 0xFF
        for flags: Int32 in [0, 0x100, Int32.min, 0x7FFF_FF00, -256] {
            let original = flags | opcode
            site.pointee = original
            justRequestInterrupt(rt.heap)
            justRequestInterrupt(rt.heap)
            XCTAssertEqual(site.pointee & 0xFF, Int32(JOp.pollBackEdge.rawValue))
            XCTAssertEqual(justServicePoll(rt.heap, site), UnsafePointer(site))
            XCTAssertEqual(site.pointee, original)
        }
        XCTAssertTrue(table.pointee.extendedWords.isEmpty)
        site.pointee = opcode
        XCTAssertEqual(run(ctx, "spin(20); 42"), "42")
    }

    /// A pending patch with no hook is harmless: the arm restores the word and the loop goes on.
    func testStalePatchRestores() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(run(ctx, "function f(n){ let s = 0; for (let i = 0; i < n; i++) s += i; return s } f(10)"), "45")
        justRequestInterrupt(rt.heap)
        let t = rt.heap.pointee.backEdges!.assumingMemoryBound(to: JustBackEdgeTable.self)
        var patched = 0
        for i in 0..<t.pointee.count where t.pointee.sites![i].pointee & 0xFF == Int32(JOp.pollBackEdge.rawValue) { patched += 1 }
        XCTAssertEqual(patched, t.pointee.count)
        XCTAssertEqual(run(ctx, "f(100)"), "4950")
        XCTAssertEqual(run(ctx, "f(1000)"), "499500")
    }
}
