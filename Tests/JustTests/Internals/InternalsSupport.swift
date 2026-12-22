// InternalsSupport.swift — TEST-10: shared helpers for the engine-internal reimplementations of JeffJS's
// leak / teardown / borrow / IC / string / threading / interrupt tests (Tests/JustTests/Internals/*).

import XCTest
@testable import Just

/// A runtime + context per test, plus "evaluate", "must be true" and "comes back to baseline" helpers.
class JustInternalsCase: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { rt.heap }
    override func setUp() { super.setUp(); rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil; super.tearDown() }

    /// The completion value as a string, or "!" + the exception's text.
    @discardableResult
    func run(_ src: String, _ c: JustContext? = nil) -> String {
        let c = c ?? ctx!
        let v = c.eval(source: src, filename: "internals.js")
        defer { c.release(v) }
        if v.isException { let e = c.takeException(); defer { c.release(e) }; return "!" + (c.string(of: e) ?? "?") }
        return c.string(of: v) ?? "?"
    }

    /// Every (name, expression) must evaluate to `true`.
    func expectTrue(_ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (name, src) in cases {
            let r = run(src)
            XCTAssertEqual(r, "true", name, file: file, line: line)
            _ = rt.drainMicrotasks()
        }
    }

    struct Census: CustomStringConvertible {
        var live: Int; var payloads: Int; var bytes: Int
        var description: String { "live \(live), payload records \(payloads), bytes \(bytes)" }
    }
    func census() -> Census {
        _ = rt.drainMicrotasks()
        rt.collectGarbage()
        return Census(live: h.pointee.liveObjects, payloads: justPayloadLive, bytes: h.pointee.bytes)
    }

    /// RefcountLeakTests' shape: `setup` defines a global function `step(i)`; it is warmed up (shapes, atoms, caches
    /// made once are not leaks), then called `n` times; after a collection the heap must be back within `slack`
    /// objects / records and `byteSlack` counted bytes of where it was: a constant, never a multiple of `n`.
    func assertFlat(_ name: String, setup: String, n: Int = 4000, warmup: Int = 200, slack: Int = 8, byteSlack: Int = 4096,
                    file: StaticString = #filePath, line: UInt = #line) {
        let s = run(setup + "\n;'ok'")
        guard s == "ok" else { return XCTFail("\(name): setup \(s)", file: file, line: line) }
        let warm = run("for (var __i = 0; __i < \(warmup); __i++) step(__i); 'ok'")
        guard warm == "ok" else { return XCTFail("\(name): warm-up \(warm)", file: file, line: line) }
        let before = census()
        let r = run("for (var __i = 0; __i < \(n); __i++) step(__i); 'ok'")
        XCTAssertEqual(r, "ok", "\(name): run", file: file, line: line)
        let after = census()
        XCTAssertLessThanOrEqual(after.live - before.live, slack, "\(name): live objects \(before) -> \(after)", file: file, line: line)
        XCTAssertLessThanOrEqual(after.payloads - before.payloads, slack, "\(name): payload records \(before) -> \(after)", file: file, line: line)
        XCTAssertLessThanOrEqual(after.bytes - before.bytes, byteSlack, "\(name): counted bytes \(before) -> \(after)", file: file, line: line)
        XCTAssertEqual(h.pointee.cycleZombies, 0, "\(name): zombies", file: file, line: line)
    }
}
