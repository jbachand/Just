// AsyncGroups.swift: TEST-05. Registration of the Promise/async/generator/module groups (Async*.swift) and their
// explicit known-failures list.
//
// Each group runs through `runKnown`: a failure whose message is listed below for that group is moved out of the
// fail count into the known list (the message carries the actual output, so a failure that changes shape fails
// again). A listed message that no longer occurs is printed as "now passes": delete it from the list.

import Foundation
@testable import Just

final class JustAsyncGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("Generators", { $0.runKnown("Generators") { $0.testGenerators() } }),
            ("Promises", { $0.runKnown("Promises") { $0.testPromises() } }),
            ("AsyncAwait", { $0.runKnown("AsyncAwait") { $0.testAsyncAwait() } }),
            ("AsyncOwnership", { $0.runKnown("AsyncOwnership") { $0.testAsyncOwnership() } }),
            ("Modules", { $0.runKnown("Modules") { $0.testModules() } }),
            ("AsyncPromises", { $0.runKnown("AsyncPromises") { $0.testAsyncPromises() } }),
            ("FetchBridgeCallPattern", { $0.runKnown("FetchBridgeCallPattern") { $0.testFetchBridgeCallPattern() } }),
            ("ProxyHasTrap", { $0.runKnown("ProxyHasTrap") { $0.testProxyHasTrap() } }),
            ("NumericPropertyKeys", { $0.runKnown("NumericPropertyKeys") { $0.testNumericPropertyKeys() } }),
            ("TraceBlocks", { $0.runKnown("TraceBlocks") { $0.testTraceBlocks() } }),
            ("ModulesAndImports", { $0.runKnown("ModulesAndImports") { $0.testModulesAndImportPatterns() } }),
        ]
    }

    /// Group name -> exact failure messages (as the runner records them, actual output included).
    static let knownFailures: [String: [String]] = [:]
}

/// Known failures hit by the last run (group, message), for reports.
nonisolated(unsafe) var justAsyncKnownHits: [(String, String)] = []

extension JustTestRunner {
    /// Runs `body`, then moves the listed known failures of `group` out of the fail count.
    mutating func runKnown(_ group: String, _ body: (inout JustTestRunner) -> Void) {
        let e0 = errors.count
        body(&self)
        var known = JustAsyncGroups.knownFailures[group] ?? []
        var kept: [String] = []
        for e in errors[e0...] {
            if let i = known.firstIndex(of: e) {
                known.remove(at: i)
                failCount -= 1
                justAsyncKnownHits.append((group, e))
            } else {
                kept.append(e)
            }
        }
        errors.removeSubrange(e0...)
        errors.append(contentsOf: kept)
        for stale in known { print("[known-failure now passes, remove it] \(group): \(stale)") }
    }

    /// The global property `name` as a string (JeffJS `toSwiftString(getPropertyStr(global, name))`).
    func globalString(_ ctx: JustContext, _ name: String) -> String? {
        let v = ctx.get(ctx.global, name)
        defer { ctx.release(v) }
        return ctx.string(of: v)
    }
}

import XCTest

final class AsyncGroupsKnownFailureTests: XCTestCase {
    /// A failure absent from the list stays a failure; every TEST-05 group is registered.
    func testRunKnownKeepsUnlistedFailures() {
        var r = JustTestRunner()
        r.runKnown("NoSuchGroup") { $0.assert(false, "unlisted") }
        XCTAssertEqual(r.failCount, 1)
        XCTAssertEqual(r.errors, ["FAIL: unlisted"])
        let names = Set(JustTestRunner.allTests.map { $0.0 })
        for g in ["Generators", "Promises", "AsyncAwait", "AsyncOwnership", "Modules", "AsyncPromises",
                  "FetchBridgeCallPattern", "ProxyHasTrap", "NumericPropertyKeys", "TraceBlocks", "ModulesAndImports"] {
            XCTAssertTrue(names.contains(g), g)
        }
    }
}
