// ConformanceSupport.swift: TEST-07. Shared helpers for the pure-JS `*Conformance` groups ported from
// Tests/JeffJSTests (group bodies and expected values unchanged; only the engine API names follow R46).
//
// Known failures: each group registers with a list of the exact runner error texts it is known to produce on Just
// today (the text includes the actual output). `runKnown` turns a listed error into a "known" count instead of a
// failure, and turns a listed error that no longer happens into a failure ("known failure gone"), so the list
// must shrink as the engine is fixed.

import Foundation
@testable import Just

/// Known-failure counts per group, printed by `runKnown` (the XCTest gate prints pass/fail per group).
nonisolated(unsafe) var justConformanceKnownCounts: [String: Int] = [:]

/// Cases that crash the process on Just today ("<group>: <case name>" -> what happens). `runTrueCases` skips them and
/// counts them as known; each one is an engine bug to fix (then delete the entry).
let justConformanceCrashSkips: [String: String] = [:]   // FIX-DEEPNEST fixed the six TEST-07 found

/// JUST_CONF_SKIP_FILE=path: more labels to skip, one per line (for bisecting crashes without a rebuild).
let justConformanceExtraSkips: [String: String] = {
    guard let p = ProcessInfo.processInfo.environment["JUST_CONF_SKIP_FILE"],
          let text = try? String(contentsOfFile: p, encoding: .utf8) else { return [:] }
    var d: [String: String] = [:]
    for l in text.split(separator: "\n") where !l.isEmpty { d[String(l)] = "JUST_CONF_SKIP_FILE" }
    return d
}()

/// JUST_CONF_TRACE=1 prints each case label before it runs (to find a crashing case).
let justConformanceTrace = ProcessInfo.processInfo.environment["JUST_CONF_TRACE"] == "1"

/// Reference count of a cell value (-1 for non-cells): the port of JeffJS's `toObject()?.refCount`.
func justConfRC(_ v: JustValue) -> Int { v.isCell ? Int(v.cellRC.pointee) : -1 }

extension JustTestRunner {

    /// Runs `body`, then moves errors listed in `known` from failures to the known count.
    mutating func runKnown(_ group: String, _ known: [String], _ body: (inout JustTestRunner) -> Void) {
        let e0 = errors.count
        body(&self)
        var fresh = Array(errors[e0...])
        errors.removeSubrange(e0...)
        var remaining = known
        var hits = 0
        fresh.removeAll { err in
            let text = err.hasPrefix("FAIL: ") ? String(err.dropFirst(6)) : err
            if let i = remaining.firstIndex(of: text) { remaining.remove(at: i); hits += 1; return true }
            return false
        }
        failCount -= hits
        for err in fresh {   // machine-readable, for refreshing the lists
            let text = err.hasPrefix("FAIL: ") ? String(err.dropFirst(6)) : err
            if let d = try? JSONSerialization.data(withJSONObject: [group, text]), let j = String(data: d, encoding: .utf8) {
                print("[unlisted] " + j)
            }
        }
        errors.append(contentsOf: fresh)
        for gone in remaining { assert(false, "\(group): known failure gone (update the list): \(gone)") }
        justConformanceKnownCounts[group] = hits
        if hits > 0 { print("[known] \(group): \(hits) known failure(s)") }
    }

    /// Run `(name, expr)` cases on a plain engine context (no DOM, no polyfills), asserting each evaluates to
    /// `true` (JeffJS ParamPatternTypedArrayConformance.swift).
    mutating func runTrueCases(_ group: String, _ cases: [(String, String)]) {
        let (_, ctx) = makeCtx()
        for (name, js) in cases {
            JustTestRunner.currentLabel = "\(group): \(name)"
            if let why = justConformanceCrashSkips["\(group): \(name)"] ?? justConformanceExtraSkips["\(group): \(name)"] {
                print("[known-crash] \(group): \(name) skipped: \(why)")
                continue
            }
            if justConformanceTrace { print("[case] \(group): \(name)") }
            let t0 = Date()
            defer {
                let dt = Date().timeIntervalSince(t0)
                if dt > 2 { print(String(format: "[slow] %@: %@ %.1fs", group, name, dt)) }
            }
            ctx.resetGlobalLexicals()   // each case is its own page
            let result = ctx.eval(source: js, filename: "<\(group)>", kind: .global)
            if result.isException {
                let exc = ctx.takeException()
                assert(false, "\(group): \(name) threw \(ctx.string(of: exc) ?? "?")")
                ctx.release(exc)
            } else {
                let ok = result.isBool && ctx.toBool(result)
                assert(ok, "\(group): \(name) -> \(ctx.string(of: result) ?? "?")")
            }
            ctx.release(result)
        }
    }
}
