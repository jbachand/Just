// EmitDriver.swift — PARSE-15/22: the engine's entry onto the new front end (`JustDriver`, Compiler/Driver.swift,
// is the driver). This drives the new pipeline end to end:
//   new lexer + parser (Parser/) -> PARSE-12 dynamic scopes + PARSE-11 scope analysis (Compiler/Scope*.swift) ->
//   this emitter -> PARSE-14 backend (Lower/).

import Foundation

/// PARSE-22: the new front end is the default. `JUST_NEWFRONT=0` selects the prototype (`JustCompiler`) alone,
/// `JUST_NEWFRONT=1` the new front end alone (an unsupported construct is an error), unset = the new front end with
/// the prototype as a TRANSITIONAL fallback for constructs whose emitter family has not landed (PARSE-16..21): the
/// fallback goes away with the prototype (the deletion commit; gate `JUST_DIFF_STRICT=1`). Read once.
nonisolated let justFrontSwitch: String? = ProcessInfo.processInfo.environment["JUST_NEWFRONT"].flatMap { $0.isEmpty ? nil : $0 }
nonisolated let justNewFront = justFrontSwitch != "0"
nonisolated let justFrontFallback = justFrontSwitch == nil

nonisolated extension JustEngine {
    /// PARSE-15: the `JUST_NEWFRONT=1` path of `JustEngine.execute` (same shape, new front end).
    /// nil: the new front end does not compile this program yet and the transitional fallback is on.
    static func executeNewFront(source: String, dump: Bool, run: Bool, filename: String = "<input>", shell: Bool = false, loop: Bool = false) -> (result: String?, error: String?, stats: String, dump: String)? {
        var options = baseOptions
        if options.maxCallDepth == JustOptions().maxCallDepth { options.maxCallDepth = 1 << 16 }
        let h = withUnsafePointer(to: &options) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        var dumpOut = "", stats = ""
        let entry: UnsafeMutablePointer<JustCode>
        do {
            var o = JustDriverOptions(goal: .script, filename: filename)   // CORE-09: the URL stacks print
            o.dump = dump
            let out = try JustDriver.compile(source, heap: h, options: o)
            entry = out.code; dumpOut = out.dump
            let st = out.stats
            stats = "borrowed pushes \(st.borrowedPushes), owned \(st.ownedPushes), fused away \(st.fused), scalar-replaced objects \(st.scalarReplaced), register ops \(st.registerOps)"
        } catch let e as JustDriverError {
            if case .unsupported = e, justFrontFallback { return nil }
            return (nil, e.description, "", dumpOut)
        } catch {
            return (nil, "Just: \(error)", "", dumpOut)
        }
        guard run else { return (nil, nil, stats, dumpOut) }
        justInstallMath(h)
        justInstallWebSurface(h, scope: options.globalScope, sink: consoleSink, features: options.effectiveWebFeatures)   // BRG-01/03
        if shell { installShell(h) }
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits { return (nil, justExceptionText(h), stats, dumpOut) }
        let text = justDisplay(v)
        justFree(h, v)
        let loopErr = loop ? runShellLoop(h) : nil       // BRG-02
        return (text, loopErr, stats + ", live objects at exit \(h.pointee.liveObjects)", dumpOut)
    }
}

nonisolated enum JustNewFront {
    /// Compile `source` (a script) to its entry code through `JustDriver`. `strict`: start strict (a strict caller's
    /// eval). Returns the code plus top-level let/const names.
    static func compileScript(_ source: String, heap: JustHeapPtr, strict: Bool = false, dump: Bool,
                              flags: JustLowerFlags? = nil, filename: String = "<input>",
                              dumpOut: inout String) throws -> (code: UnsafeMutablePointer<JustCode>, lexicals: [String]) {
        var o = JustDriverOptions(goal: .script, strict: strict, filename: filename)
        o.dump = dump
        do {
            let out = try JustDriver.compile(source, heap: heap, options: o, flags: flags)
            dumpOut = out.dump
            return (out.code, out.lexicals)
        } catch let e as JustDriverError {
            switch e {
            case .unsupported(let w): throw JustCompileError.unsupported(w)
            case .syntax(let m): throw JustCompileError.syntax(m)
            case .parse: throw JustCompileError.syntax(e.message)
            }
        }
    }
}
