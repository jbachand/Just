// JustEngine.swift
// Just: the public entry. Parses with Just's parser, compiles with Just's
// compiler (AST → register-form Just code) and runs it on a Just heap. No
// JeffJS anywhere on this path (docs/JUST_ENGINE.md §13 W1-01/W1-02).
//
// Switches (the prototype's): JUST_BORROW=0 (no borrow pass), JUST_FUSE=0 (no
// fusion / templates / escape analysis / register form), JUST_ESCAPE=0,
// JUST_REGISTER=0 (FIX-03: just-cli maps the four into `JustOptions.passes`; the heap keeps them),
// JUST_MALLOC=1 (malloc/free per record instead of the free lists).

import Foundation

public nonisolated enum JustEngine {
    /// Options `run` starts from (just-cli sets them from `JUST_*` via `JustOptions.applyingEnvironment`).
    nonisolated(unsafe) public static var baseOptions = JustOptions()
    /// BRG-03: the console sink of the realm `run` makes (just-cli: stdout). Used when `baseOptions.globalScope` != .none.
    nonisolated(unsafe) public static var consoleSink: JustConsoleSink? = nil

    /// The script's completion value as text, or an error; `stats` = the passes' counts.
    public static func run(source: String, filename: String) -> (result: String?, error: String?, stats: String) {
        let r = execute(source: source, dump: false, filename: filename)
        return (r.result, r.error, r.stats)
    }

    /// just-cli (BRG-02): `shell` puts jsc's `print` and the timer members (setTimeout, clearTimeout, setInterval,
    /// clearInterval, queueMicrotask; plain properties) on the global; `loop` then runs the event loop until idle after
    /// the script (system clock). An exception a timer callback / microtask leaves is written to stderr as
    /// "Name: message" and makes `error` non-nil ("" when the script itself succeeded) so the CLI exits 1.
    public static func run(source: String, filename: String, shell: Bool, loop: Bool) -> (result: String?, error: String?, stats: String) {
        let r = execute(source: source, dump: false, filename: filename, shell: shell, loop: loop)
        return (r.result, r.error, r.stats)
    }

    /// Uncaught exceptions the shell loop reported (just-cli).
    nonisolated(unsafe) static var shellLoopErrors = 0

    /// Before the script: the shell globals. Never on the kernels' hot paths (plain own properties of the global).
    static func installShell(_ h: JustHeapPtr) {
        let g = justGlobal(h)
        _ = justDefineValue(h, g, justAtom(h, "print"), justNewBuiltinFunction(h, justShellPrintFn, name: justAtom(h, "print"), length: 0), flags: JP.wc)
        justTimersInstall(h, g, lazy: false)
        justInstallShellGC(h, g)                             // TEST-13: __gc / __gcStats (Tests/gcstress)
        h.pointee.errorHook = { hp, e, _ in
            let h = hp.assumingMemoryBound(to: JustHeap.self)
            JustEngine.shellLoopErrors += 1
            fflush(stdout)                                   // keep print() output ordered before the error line
            FileHandle.standardError.write(Data((justErrorText(h, JustValue(bits: e)) + "\n").utf8))
        }
    }
    /// After a successful script: the loop until idle; returns the error for the CLI ("" = callbacks failed).
    static func runShellLoop(_ h: JustHeapPtr) -> String? {
        shellLoopErrors = 0
        _ = justRunJobs(h)
        justLoopRunUntilIdle(h)
        if justHasException(h) { return justExceptionText(h) }        // a termination stopped the loop
        return shellLoopErrors > 0 ? "" : nil
    }

    /// The compiled code of every function, one instruction per line (`just --dump`).
    public static func dump(source: String) -> String {
        execute(source: source, dump: true, run: false).dump
    }

    static func execute(source: String, dump: Bool, run: Bool = true, filename: String = "<input>", shell: Bool = false, loop: Bool = false) -> (result: String?, error: String?, stats: String, dump: String) {
        // PARSE-22: the new front end (new parser + scope analysis + emitter, via `JustDriver`) is the default; the
        // prototype below serves `JUST_NEWFRONT=0` and, until the emitter families land, what it cannot compile yet.
        if justNewFront, let r = executeNewFront(source: source, dump: dump, run: run, filename: filename, shell: shell, loop: loop) { return r }
        let program: Node
        do {
            program = try Parser(source).parseProgram()
        } catch let e as ParseError {
            // the new parser accepted it (it fell back as unsupported): the prototype's parse failure is not a SyntaxError
            if justNewFront { return (nil, "Just: unsupported construct (\(e.message))", "", "") }
            return (nil, "SyntaxError: \(e.message)", "", "")
        } catch {
            return (nil, "SyntaxError: \(error)", "", "")
        }
        var options = baseOptions
        if options.maxCallDepth == JustOptions().maxCallDepth { options.maxCallDepth = 1 << 16 }   // the prototype's frame array
        let h = withUnsafePointer(to: &options) { justHeapCreate($0) }
        defer { justHeapDestroy(h) }
        let atoms = justAtomTable(h)
        let compiler = JustCompiler(heap: h, atoms: atoms, flags: h.pointee.lowerFlags)
        compiler.dump = dump || justDumpCode
        let entry: UnsafeMutablePointer<JustCode>
        do {
            entry = try compiler.compileScript(program)
        } catch let e as JustCompileError {
            switch e {
            case .unsupported(let what): return (nil, "Just: unsupported \(what)", "", compiler.dumpText)
            case .syntax(let m): return (nil, "SyntaxError: \(m)", "", compiler.dumpText)
            }
        } catch {
            return (nil, "Just: \(error)", "", compiler.dumpText)
        }
        if justDumpCode && !dump { print(compiler.dumpText, terminator: "") }
        let st = compiler.stats
        let stats = "borrowed pushes \(st.borrowedPushes), owned \(st.ownedPushes), fused away \(st.fused), scalar-replaced objects \(st.scalarReplaced), register ops \(st.registerOps)"
        guard run else { return (nil, nil, stats, compiler.dumpText) }
        justInstallMath(h)                                   // Math, __mark (bench/just/step.sh), undefined/NaN/Infinity
        justInstallWebSurface(h, scope: options.globalScope, sink: consoleSink, features: options.effectiveWebFeatures)   // BRG-01/03
        if shell { installShell(h) }
        let v = justRun(h, entry)
        if v.bits == JustValue.exception.bits {
            return (nil, justExceptionText(h), stats, compiler.dumpText)
        }
        let text = justDisplay(v)
        justFree(h, v)
        let loopErr = loop ? runShellLoop(h) : nil
        return (text, loopErr, stats + ", live objects at exit \(h.pointee.liveObjects)", compiler.dumpText)
    }
}

/// jsc's shell `print(...args)`: ToString of each argument, joined by spaces, one line on stdout.
nonisolated let justShellPrintFn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    var parts: [String] = []
    for i in 0..<justArgc(argc) {
        guard let s = justToSwiftString(h, justArg(argv, argc, i)) else { return JustValue.exception.bits }
        parts.append(s)
    }
    print(parts.joined(separator: " "))
    return JustValue.undefined.bits
}

/// JUST_DUMP=1: print every function's code when it is compiled (read once).
nonisolated let justDumpCode = ProcessInfo.processInfo.environment["JUST_DUMP"] != nil

nonisolated func justDisplay(_ v: JustValue) -> String {
    if v.isInt { return String(v.int32) }
    if v.isNumber { return justNumberToString(v.dbl) }
    switch v.bits {
    case JustValue.undefined.bits: return "undefined"
    case JustValue.null.bits: return "null"
    case JustValue.trueValue.bits: return "true"
    case JustValue.falseValue.bits: return "false"
    default:
        if v.isString { return justStringCellToSwift(v.strPtr) }
        guard v.isObj else { return "?" }
        let c = v.objPtr.pointee.classID
        return c == JustClass.bytecodeFunction.rawValue || c == JustClass.nativeFunction.rawValue ? "function" : "[object Object]"
    }
}

/// The pending exception as text ("TypeError: not a function"), taken (h.exception cleared);
/// an engine abort reads "Just: unsupported at run time (<op>)".
nonisolated func justExceptionText(_ h: JustHeapPtr) -> String {
    if h.pointee.unsupportedOp != -1 {
        let op = h.pointee.unsupportedOp
        h.pointee.unsupportedOp = -1
        justFree(h, justTakeException(h))
        let detail = op >= 0 ? (JOp(rawValue: UInt8(truncatingIfNeeded: op)).map { "\($0)" } ?? "\(op)") : (op == -2 ? "native argument" : "\(op)")
        return "Just: unsupported at run time (\(detail))"
    }
    let e = justTakeException(h)
    defer { justFree(h, e) }
    return justErrorText(h, e)
}

/// "Name: message" for an Error object (what Error.prototype.toString gives), else the value's display.
nonisolated func justErrorText(_ h: JustHeapPtr, _ e: JustValue) -> String {
    guard e.isObj, e.objPtr.pointee.classID == JustClass.error.rawValue else { return justDisplay(e) }
    let name = justErrorTypeName(JustErrorType(rawValue: UInt8(truncatingIfNeeded: e.objPtr.pointee.u32)) ?? .error)
    let m = justGet(h, e.objPtr, JA.message)
    defer { justFree(h, m) }
    return m.isString ? "\(name): \(justStringCellToSwift(m.strPtr))" : name
}
