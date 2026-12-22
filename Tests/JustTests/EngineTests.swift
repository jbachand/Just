// EngineTests.swift: TEST-01. XCTest entry points for the conformance runner (port of JeffJS EngineTests).
//
//   swift test --filter JustTests.EngineTests                       # harness smoke + registered groups
//   JUST_GROUPS=Closures,Math swift test --filter JustTests.EngineTests/testSuspectGroups
//   JUST_QUICKVERIFY_STRICT=1 swift test --filter JustTests.EngineTests/testQuickVerify

import XCTest
@testable import Just

final class EngineTests: XCTestCase {

    /// Lowest acceptable QuickVerify pass count, raised as the engine gains builtins (the snippet list has
    /// the JavaScriptCore answers; STRICT=1 demands all of them).
    static let quickVerifyFloor = 22

    func testQuickVerify() {
        let o = JustQuickVerify.run()
        print("Quick verify: \(o.pass) pass, \(o.fail) fail")
        XCTAssertEqual(o.pass + o.fail, JustQuickVerify.snippets.count)
        XCTAssertGreaterThanOrEqual(o.pass, Self.quickVerifyFloor)
        if JustTestEnv.flag("JUST_QUICKVERIFY_STRICT") { XCTAssertEqual(o.fail, 0, o.failures.joined(separator: "\n")) }
    }

    /// Every registered group, each on a fresh runtime that is really torn down afterwards, on a 32 MB thread.
    func testConformance() {
        setvbuf(stdout, nil, _IONBF, 0)
        var totalPass = 0, totalFail = 0
        var failures: [String] = []
        let done = expectation(description: "conformance")
        let wanted = JustTestRunner.selectedGroupNames
        let thread = Thread {
            for (name, fn) in JustTestRunner.allTests where wanted == nil || wanted!.contains(name) {
                var runner = JustTestRunner()
                let t0 = Date()
                JustTestRunner.currentLabel = name
                fn(&runner)
                JustTestRunner.cleanupSharedContext()
                totalPass += runner.passCount
                totalFail += runner.failCount
                failures.append(contentsOf: runner.errors)
                print(String(format: "[group] %@ done in %.2fs (pass=%d fail=%d)",
                             name, Date().timeIntervalSince(t0), runner.passCount, runner.failCount))
            }
            done.fulfill()
        }
        thread.stackSize = 32 << 20
        thread.start()
        wait(for: [done], timeout: 1800)
        print("Just Conformance: \(totalPass) passed, \(totalFail) failed")
        for f in failures.prefix(60) { print("  \(f)") }
        XCTAssertEqual(totalFail, 0, failures.prefix(10).joined(separator: "\n"))
    }

    /// JUST_GROUPS=A,B: the named groups on one shared runner, errors listed (attribution runs).
    func testSuspectGroups() throws {
        guard let wanted = JustTestRunner.selectedGroupNames else { throw XCTSkip("Set JUST_GROUPS=A,B to run named groups") }
        setvbuf(stdout, nil, _IONBF, 0)
        let done = expectation(description: "suspect")
        let thread = Thread {
            var runner = JustTestRunner()
            for (name, fn) in JustTestRunner.allTests where wanted.contains(name) {
                let p0 = runner.passCount, f0 = runner.failCount
                fn(&runner)
                print("[suspect] \(name): +\(runner.passCount - p0) pass, +\(runner.failCount - f0) fail")
            }
            for e in runner.errors.prefix(60) { print("  \(e)") }
            done.fulfill()
        }
        thread.stackSize = 32 << 20
        thread.start()
        wait(for: [done], timeout: 480)
    }

    /// Each line of $JUST_REALM_PROBE is evaluated in a main context where `w` is a second realm's global.
    func testRealmProbe() throws {
        guard let probe = ProcessInfo.processInfo.environment["JUST_REALM_PROBE"] else { throw XCTSkip("Set JUST_REALM_PROBE") }
        let rt = JustRuntime()
        let ctx = rt.newContext()
        let realm = ctx.newRealm()
        ctx.set(ctx.global, "w", justDupped(realm.global))
        for line in probe.split(separator: "\n") {
            let r = ctx.eval(source: String(line), filename: "<probe>", kind: .global)
            if r.isException { let e = ctx.takeException(); print("PROBE \(line) => THROW \(ctx.string(of: e) ?? "?")"); ctx.release(e) }
            else { print("PROBE \(line) => \(ctx.string(of: r) ?? "?")") }
            ctx.release(r)
        }
        rt.teardown()
    }

    /// Runtime create, eval, teardown cycles (exercises teardown on every round).
    func testTeardownStress() {
        for _ in 0..<(JustTestEnv.slow ? 300 : 20) {
            let rt = JustRuntime()
            let ctx = rt.newContext()
            ctx.release(ctx.eval(source: "var a=[1,2,3]; var s=''; for (var i=0;i<3;i++) s+=a[i]; s", filename: "<td>"))
            let r = ctx.eval(source: "try { null.x } catch(e) { String(e); }", filename: "<td>")
            if r.isException { ctx.release(ctx.takeException()) }
            ctx.release(r)
            rt.teardown()
        }
    }

    /// The runner helpers agree with a runner failure count of zero on the self-check group, and a failing
    /// check is recorded (not swallowed).
    func testHarnessSelfCheck() {
        var runner = JustTestRunner()
        runner.testHarnessSelfCheck()
        JustTestRunner.cleanupSharedContext()
        XCTAssertEqual(runner.failCount, 0, runner.errors.joined(separator: "\n"))
        XCTAssertGreaterThan(runner.passCount, 7)

        var bad = JustTestRunner()
        let (_, ctx) = bad.makeCtx()
        bad.evalCheck(ctx, "1 + 1", expectInt: 3)
        bad.evalCheckException(ctx, "1 + 1")
        bad.evalTest262(ctx, "assert.sameValue(1, 2)", name: "harness/fail")
        JustTestRunner.cleanupSharedContext()
        XCTAssertEqual(bad.failCount, 3, bad.errors.joined(separator: "\n"))
    }

    func testRegistrationFindsHarnessGroup() {
        XCTAssertTrue(JustTestRunner.allTests.contains { $0.0 == "HarnessSelfCheck" })
    }

    func testRunAsyncStreams() {
        let done = expectation(description: "async")
        nonisolated(unsafe) var names: [String] = []
        // The streaming path on the harness group only: the TEST-07 conformance groups need the 32 MB stack and more
        // than the 3 s per-group deadline of runAsync (testConformance runs them).
        JustTestRunner.runAsync(groups: JustTestRunner.allTests.filter { $0.0 == "HarnessSelfCheck" },
                                onTestComplete: { n, _, _, _ in names.append(n) },
                                onAllComplete: { _, f in XCTAssertEqual(f, 0); done.fulfill() })
        wait(for: [done], timeout: 120)
        XCTAssertTrue(names.contains("HarnessSelfCheck"))
    }
}
