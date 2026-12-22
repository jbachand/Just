// BuiltinsSupport.swift: TEST-04 helpers shared by the Builtins*.swift groups.
//
// The group bodies are JeffJS's (JeffJSTestRunner.swift), expected values unchanged. Every group runs through
// `runBuiltinsGroup`: a failure whose exact message is listed for that group in `JustBuiltinsKnownFailures.list`
// (BuiltinsKnownFailures.swift; the message carries Just's actual output) is moved out of the fail count and printed
// as "[known]". A listed entry that no longer fails is printed as "[fixed]": delete it from the list. A failure that
// is not listed stays a failure.

import Foundation
@testable import Just

/// The result of a raw eval (JeffJS's `ctx.eval(input:)` call sites): the value is released and any exception cleared.
struct JustRawEval {
    let isException: Bool
    let int32: Int32?
}

extension JustTestRunner {
    /// Runs one ported group, then moves its listed known failures out of the fail count.
    mutating func runBuiltinsGroup(_ name: String, _ body: (inout JustTestRunner) -> Void) {
        let e0 = errors.count
        body(&self)
        JustBuiltinsWeb.teardown()
        let known = Set(JustBuiltinsKnownFailures.list[name] ?? [])
        var seen = Set<String>()
        var kept: [String] = []
        for e in errors[e0...] {
            let msg = e.hasPrefix("FAIL: ") ? String(e.dropFirst(6)) : e
            if known.contains(msg) {
                seen.insert(msg)
                failCount -= 1
                JustBuiltinsKnownFailures.hits += 1
                print("[known] \(name): \(msg)")
            } else {
                kept.append(e)
            }
        }
        errors.removeSubrange(e0...)
        errors.append(contentsOf: kept)
        for msg in known.subtracting(seen).sorted() { print("[fixed] \(name): \(msg) (delete it from the known list)") }
    }

    /// `ctx.eval(input:)` of the JeffJS groups: one snippet on its own page, value released, exception cleared.
    func evalRaw(_ ctx: JustContext, _ code: String) -> JustRawEval {
        ctx.resetGlobalLexicals()
        let v = ctx.eval(source: code, filename: "<test>", kind: .global)
        defer { ctx.release(v) }
        if v.isException {
            ctx.release(ctx.takeException())
            return JustRawEval(isException: true, int32: nil)
        }
        let n = justToInt32(ctx.h, v)
        if justHasException(ctx.h) { ctx.release(ctx.takeException()) }
        return JustRawEval(isException: false, int32: n)
    }

    /// A window realm (web surface installed) for the groups that need URL/atob; JeffJS added them to its shared
    /// context with JeffJSStdLib.addURL/addBase64. Torn down at the end of the group.
    func makeWebCtx() -> JustContext { JustBuiltinsWeb.context() }
}

nonisolated enum JustBuiltinsWeb {
    nonisolated(unsafe) private static var rt: JustRuntime?
    nonisolated(unsafe) private static var ctx: JustContext?

    static func context() -> JustContext {
        if let c = ctx { return c }
        var o = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)   // JUST_POISON=1
        o.globalScope = .window
        let r = JustRuntime(options: o)
        let c = r.newContext()
        rt = r
        ctx = c
        return c
    }

    static func teardown() {
        let r = rt
        ctx = nil
        rt = nil
        r?.teardown()
    }
}
