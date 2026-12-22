// JustTestEnv.swift: environment switches for the JustTests gate (TEST-01).
//
// The fast gate (`swift test --filter JustTests`) must stay quick. Convention:
//   - a test that takes more than ~2 s in a debug build calls `try JustTestEnv.requireSlow("why")` first;
//   - it then runs only when JUST_SLOW=1 is set, and is reported as skipped (never deleted) otherwise;
//   - when a slow test has a cheap slice (a sample of the same cases), the slice stays in the fast gate and
//     the full sweep checks `JustTestEnv.slow`.
// Other switches: JUST_GROUPS=A,B (run only these runner groups), JUST_QUICKVERIFY_STRICT=1 (every
// QuickVerify snippet must pass), JUST_REALM_PROBE (newline-separated snippets), TEST262_DIR.

import XCTest
import Foundation

enum JustTestEnv {
    static let env = ProcessInfo.processInfo.environment
    /// JUST_SLOW=1: run the exhaustive / long-running variants too.
    static let slow: Bool = env["JUST_SLOW"] == "1"
    static func flag(_ name: String) -> Bool { env[name] == "1" }

    /// Iteration counts: `full` under JUST_SLOW=1, else the (fast, deterministic) `fast` slice.
    static func scale(full: Int, fast: Int) -> Int { slow ? full : fast }

    /// Skips the calling test unless JUST_SLOW=1.
    static func requireSlow(_ why: String = "slow test") throws {
        if !slow { throw XCTSkip("\(why): set JUST_SLOW=1 to run") }
    }
}
