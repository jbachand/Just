// Fix03Tests.swift — FIX-03: the lowering pass switches travel in `JustOptions.passes` to the heap
// (`JustHeap.lowerFlags`) and from there to every compile; the engine never reads JUST_BORROW/FUSE/ESCAPE/REGISTER
// from the process environment (just-cli maps them through `applyingEnvironment`).
//
//   JustPassesOff          the shared helper of every "passes off" test: the configurations, a runtime made with
//                          them, and `assertTookEffect` (a probe compiled on that heap shows the passes really off)
//   testProbeCoversEveryPass   the probe exercises each pass when on, and each switch zeroes its own counter
//   testEnvironmentMapping     applyingEnvironment: 0 off, 1 on, anything else ignored
//   testEveryCompileEntryUsesTheHeap   script, Function body goal, module goal, prototype compiler

import XCTest
import Foundation
@testable import Just

/// The "passes off" configurations and the check that they took effect.
enum JustPassesOff {
    /// Each pass off alone, then all off.
    static let configs: [(name: String, passes: JustPassSwitches)] = {
        var b = JustPassSwitches(); b.borrow = false
        var f = JustPassSwitches(); f.fuse = false
        var e = JustPassSwitches(); e.escape = false
        var r = JustPassSwitches(); r.register = false
        return [("JUST_BORROW=0", b), ("JUST_FUSE=0", f), ("JUST_ESCAPE=0", e), ("JUST_REGISTER=0", r), ("all off", .none)]
    }()

    /// Options with `passes` (and JUST_POISON=1 etc. from the process environment, minus any pass switch).
    static func options(_ passes: JustPassSwitches) -> JustOptions {
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        o.passes = passes
        return o
    }

    /// Exercises every pass when it is on: borrowed argument pushes, a local's property read (fusion), a
    /// non-escaping object literal (scalar replacement), loop arithmetic (register form).
    static let probe = """
        function probe(o, n) {
            var p = { x: 1, y: 2 };
            var s = 0;
            for (var i = 0; i < n; i++) { s = s + o.a * i; s = s + p.x }
            return s + p.y
        }
        function add(a, b) { return a + b }
        function esc(n) { var q = { x: n, y: 2 }; var t = 0; t = q.x + q.y; return t }
        """

    static func stats(_ h: JustHeapPtr) -> JustLowerStats? {
        (try? JustDriver.compile(probe, heap: h))?.stats
    }

    /// The probe, compiled the way `h` compiles everything, shows each switched-off pass did not run.
    static func assertTookEffect(_ h: JustHeapPtr, _ s: JustPassSwitches, _ name: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let f = h.pointee.lowerFlags
        XCTAssertEqual([f.borrow, f.fuse, f.escape, f.register], [s.borrow, s.fuse, s.escape, s.register],
                       "\(name): heap flags", file: file, line: line)
        guard let st = stats(h) else { return XCTFail("\(name): probe did not compile", file: file, line: line) }
        if !s.borrow { XCTAssertEqual(st.borrowedPushes, 0, "\(name): borrowed pushes", file: file, line: line) }
        if !s.fuse {
            XCTAssertEqual(st.fused, 0, "\(name): fused", file: file, line: line)
            XCTAssertEqual(st.scalarReplaced, 0, "\(name): scalar-replaced", file: file, line: line)
            XCTAssertEqual(st.registerOps, 0, "\(name): register ops", file: file, line: line)
        }
        if !s.escape { XCTAssertEqual(st.scalarReplaced, 0, "\(name): scalar-replaced", file: file, line: line) }
        if !s.register { XCTAssertEqual(st.registerOps, 0, "\(name): register ops", file: file, line: line) }
    }
}

final class Fix03Tests: XCTestCase {

    private func withHeap<T>(_ passes: JustPassSwitches, _ body: (JustHeapPtr) -> T) -> T {
        var o = JustOptions(); o.passes = passes
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        return body(h)
    }

    func testProbeCoversEveryPass() {
        let on = withHeap(JustPassSwitches()) { JustPassesOff.stats($0) }
        guard let on else { return XCTFail("probe did not compile") }
        XCTAssertGreaterThan(on.borrowedPushes, 0)
        XCTAssertGreaterThan(on.fused, 0)
        XCTAssertGreaterThan(on.scalarReplaced, 0)
        XCTAssertGreaterThan(on.registerOps, 0)
        for (name, s) in JustPassesOff.configs {
            withHeap(s) { JustPassesOff.assertTookEffect($0, s, name) }
        }
        // a switch turns off only its own pass
        withHeap(JustPassesOff.configs[0].passes) { h in XCTAssertGreaterThan(JustPassesOff.stats(h)?.fused ?? 0, 0) }
        withHeap(JustPassesOff.configs[3].passes) { h in XCTAssertGreaterThan(JustPassesOff.stats(h)?.borrowedPushes ?? 0, 0) }
    }

    func testEnvironmentMapping() {
        let off = JustOptions().applyingEnvironment(["JUST_BORROW": "0", "JUST_FUSE": "0", "JUST_ESCAPE": "0", "JUST_REGISTER": "0"])
        XCTAssertEqual(off.passes, .none)
        XCTAssertEqual(JustOptions().applyingEnvironment([:]).passes, JustPassSwitches())
        var base = JustOptions(); base.passes = .none
        XCTAssertEqual(base.applyingEnvironment(["JUST_FUSE": "1"]).passes.fuse, true)
        XCTAssertEqual(base.applyingEnvironment(["JUST_FUSE": "maybe"]).passes, .none)      // ignored
        XCTAssertEqual(JustOptions().applyingEnvironment(["JUST_REGISTER": ""]).passes, JustPassSwitches())
        // a runtime made from the options lowers with them
        let rt = JustRuntime(options: JustOptions().applyingEnvironment(["JUST_FUSE": "0"]))
        defer { rt.teardown() }
        XCTAssertFalse(rt.heap.pointee.lowerFlags.fuse)
        XCTAssertTrue(rt.heap.pointee.lowerFlags.borrow)
    }

    /// Every compile entry that takes no explicit flags lowers with the heap's.
    func testEveryCompileEntryUsesTheHeap() {
        withHeap(.none) { h in
            var fo = JustDriverOptions(goal: .functionBody); fo.functionParams = "o, n"
            let body = "var p = { x: 1 }; var s = 0; for (var i = 0; i < n; i++) s = s + o.a + p.x; return s"
            let fn = try? JustDriver.compile(body, heap: h, options: fo)
            XCTAssertNotNil(fn)
            XCTAssertEqual(fn?.stats.fused, 0); XCTAssertEqual(fn?.stats.borrowedPushes, 0)
            var so = ""
            let sc = try? JustNewFront.compileScript(JustPassesOff.probe, heap: h, dump: true, dumpOut: &so)
            XCTAssertNotNil(sc)
            XCTAssertFalse(so.contains("rbin"), so)
            let m = try? JustDriver.compileModule("export function f(o){ var s = 0; for (var i = 0; i < 9; i++) s = s + o.a; return s }", heap: h)
            XCTAssertNotNil(m)
        }
        // explicit flags still win (PositionsTests' 16 combinations)
        withHeap(.none) { h in
            var out = ""
            _ = try? JustNewFront.compileScript(JustPassesOff.probe, heap: h, dump: true, flags: JustLowerFlags(), dumpOut: &out)
            XCTAssertTrue(out.contains("rbin") || out.contains("rcmpBr"), out)
        }
    }
}
