// LanguageGroups.swift: TEST-02. Registration of the core language groups (Language*.swift), the explicit
// known-failures list, and the XCTest entry point that reports pass/fail per group.
//
// Known failures: a check Just fails today is listed in `JustLanguageKnownFailures.entries` under its group,
// keyed by the EXACT runner error line (it carries the snippet prefix and Just's actual output). A listed
// line is counted as "known", not as a failure, so `EngineTests.testConformance` stays green. If Just's output
// changes the line no longer matches and the check fails again; if the check starts passing the entry is
// stale and `LanguageGroupsTests.testLanguageGroups` fails until it is removed. Expected values are never
// edited to match Just.
//
//   swift test --filter JustTests.LanguageGroupsTests
//   JUST_GROUPS=Closures swift test --filter JustTests.EngineTests/testSuspectGroups

import Foundation
import XCTest
@testable import Just

final class JustLanguageGroups: JustGroupRegistration {
    /// The language groups of JeffJSTestRunner.swift 819-1933 and 3411-4033 (the builtin and async parts of
    /// that range belong to TEST-04 / TEST-05).
    static let table: [JustTestGroup] = [
        ("ValueTypes", { $0.testValueTypes() }),
        ("Arithmetic", { $0.testArithmetic() }),
        ("Strings", { $0.testStrings() }),
        ("Arrays", { $0.testArrays() }),
        ("Objects", { $0.testObjects() }),
        ("Functions", { $0.testFunctions() }),
        ("ControlFlow", { $0.testControlFlow() }),
        ("Scoping", { $0.testScoping() }),
        ("Closures", { $0.testClosures() }),
        ("NamedFunctionExpressions", { $0.testNamedFunctionExpressions() }),
        ("Classes", { $0.testClasses() }),
        ("Iterators", { $0.testIterators() }),
        ("ExceptionUnwind", { $0.testExceptionUnwind() }),
        ("ErrorHandling", { $0.testErrorHandling() }),
        ("TypeConversion", { $0.testTypeConversion() }),
        ("Destructuring", { $0.testDestructuring() }),
        ("Spread", { $0.testSpread() }),
        ("TemplateLiterals", { $0.testTemplateLiterals() }),
        ("OptionalChaining", { $0.testOptionalChaining() }),
        ("NullishCoalescing", { $0.testNullishCoalescing() }),
    ]

    override class func groups() -> [JustTestGroup] {
        table.map { entry in
            let (name, body) = entry
            return (name, { (r: inout JustTestRunner) in r.runLanguageGroup(name, body) })
        }
    }
}

/// Per-group outcome of the last run (read by the XCTest report).
nonisolated struct JustLanguageGroupOutcome {
    var pass = 0, fail = 0, known = 0
    var failures: [String] = []
    var staleKnown: [String] = []
}

nonisolated enum JustLanguageKnownFailures {
    /// group -> exact runner error lines Just produces today (actual output inside the line).
    static let entries: [String: [String]] = [:]

    nonisolated(unsafe) static var outcomes: [String: JustLanguageGroupOutcome] = [:]
}

extension JustTestRunner {
    /// Runs one language group, moving the listed known failures out of the failure count.
    mutating func runLanguageGroup(_ name: String, _ body: (inout JustTestRunner) -> Void) {
        var sub = JustTestRunner()
        body(&sub)
        let known = Set(JustLanguageKnownFailures.entries[name] ?? [])
        var out = JustLanguageGroupOutcome()
        out.pass = sub.passCount
        var hit = Set<String>()
        for e in sub.errors {
            if known.contains(e) { out.known += 1; hit.insert(e) } else { out.failures.append(e) }
        }
        // a failure recorded without an error line (none today) still counts
        out.fail = sub.failCount - out.known
        out.staleKnown = (JustLanguageKnownFailures.entries[name] ?? []).filter { !hit.contains($0) }
        JustLanguageKnownFailures.outcomes[name] = out
        passCount += out.pass
        failCount += out.fail
        errors.append(contentsOf: out.failures)
    }
}

final class LanguageGroupsTests: XCTestCase {
    /// Every language group on a fresh shared context (torn down between groups), on a 32 MB thread.
    func testLanguageGroups() {
        setvbuf(stdout, nil, _IONBF, 0)
        let done = expectation(description: "language")
        let thread = Thread {
            for (name, fn) in JustLanguageGroups.groups() {
                var runner = JustTestRunner()
                JustTestRunner.currentLabel = name
                fn(&runner)
                JustTestRunner.cleanupSharedContext()
            }
            done.fulfill()
        }
        thread.stackSize = 32 << 20
        thread.start()
        wait(for: [done], timeout: 900)

        var tp = 0, tf = 0, tk = 0
        var failures: [String] = [], stale: [String] = []
        for (name, _) in JustLanguageGroups.table {
            let o = JustLanguageKnownFailures.outcomes[name] ?? JustLanguageGroupOutcome()
            print("[language] \(name): pass=\(o.pass) fail=\(o.fail) known=\(o.known)")
            tp += o.pass; tf += o.fail; tk += o.known
            failures += o.failures.map { "[\(name)] \($0)" }
            stale += o.staleKnown.map { "[\(name)] STALE (now passes or output changed): \($0)" }
        }
        print("Just language groups: \(tp) passed, \(tf) failed, \(tk) known failures")
        for f in failures { print("  \(f)") }
        for s in stale { print("  \(s)") }
        XCTAssertEqual(tf, 0, failures.prefix(10).joined(separator: "\n"))
        XCTAssertTrue(stale.isEmpty, stale.prefix(10).joined(separator: "\n"))
    }
}
