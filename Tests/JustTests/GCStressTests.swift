// GCStressTests.swift — TEST-13: Tests/gcstress/*.js (the collector stress shapes, JeffJS's gcstress port) run on
// Just as the CLI runs them (shell globals incl. `__gc` / `__gcStats`, window global, event loop), once on the
// normal heap and once with `JustOptions.poisonFreed` (JUST_POISON=1: freed records poisoned and quarantined,
// debug builds). The scripts print counts and readbacks only, so the two console transcripts must be identical,
// end in DONE, and hold no "THREW" and no "= false" report. bench/just/gcstress.sh is the same check on the binary.

import XCTest
@testable import Just

final class GCStressTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("gcstress")

    /// Reports whose `false` is the spec answer on Just (and on JSC): cycles.js derefs a WeakRef in the same job that
    /// made it, and ECMA-262 keeps the target alive until that job ends (weakref_later.js checks it from a later task).
    static let specFalse: Set<String> = ["weakref.dead = false"]

    /// One run through `JustEngine.execute` (shell + loop, the just-cli path); the console lines and the error.
    static func run(_ source: String, name: String, poison: Bool) -> (lines: [String], error: String?) {
        let savedOptions = JustEngine.baseOptions, savedSink = JustEngine.consoleSink
        defer { JustEngine.baseOptions = savedOptions; JustEngine.consoleSink = savedSink }
        var o = JustOptions()
        o.globalScope = .window
        o.poisonFreed = poison
        JustEngine.baseOptions = o
        nonisolated(unsafe) var lines: [String] = []
        JustEngine.consoleSink = { m in if m.type != .endGroup { lines.append(m.text) } }
        let r = JustEngine.execute(source: source, dump: false, filename: name, shell: true, loop: true)
        return (lines, r.error)
    }

    func testShellGCNatives() {
        let src = """
            var a = {}; a.self = a; a = null;
            var before = JSON.parse(__gcStats());
            __gc();
            var s = JSON.parse(__gcStats());
            console.log(typeof __gc, typeof __gcStats, s.runs > before.runs, Object.keys(s).join(","), s.liveObjects > 0);
            """
        let r = Self.run(src, name: "natives.js", poison: false)
        XCTAssertNil(r.error)
        XCTAssertEqual(r.lines, ["function function true runs,cyclesFreed,liveObjects,heapBytes,threshold true"])
    }

    func testGCStressNormalVsPoison() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.dir.path)
            .filter { $0.hasSuffix(".js") }.sorted()
        XCTAssertFalse(files.isEmpty, "no Tests/gcstress/*.js")
        for f in files {
            let src = try String(contentsOf: Self.dir.appendingPathComponent(f), encoding: .utf8)
            let a = Self.run(src, name: f, poison: false)
            let b = Self.run(src, name: f, poison: true)
            XCTAssertNil(a.error, "\(f): \(a.error ?? "")")
            XCTAssertNil(b.error, "\(f) (poison): \(b.error ?? "")")
            XCTAssertEqual(a.lines, b.lines, "\(f): normal and JUST_POISON=1 transcripts differ")
            XCTAssertEqual(a.lines.last, "DONE", "\(f): did not finish")
            for l in a.lines where l.contains("THREW") || (l.hasSuffix("= false") && !Self.specFalse.contains(l)) { XCTFail("\(f): \(l)") }
        }
    }
}
