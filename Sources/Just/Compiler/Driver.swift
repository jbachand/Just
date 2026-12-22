// Driver.swift — PARSE-22: the compile driver of the new front end.
//
//   source bytes -> JustParser (Parser/) -> JustScopes (PARSE-11/12) -> JustEmitter (PARSE-15..) -> JustLowerCore
//
// One entry for every goal the engine compiles: a script, a module, a direct/indirect eval, a `Function` body and a
// REPL line. `JustDriverOptions` is what a caller asks for (goal, strictness, filename, line/column offset of byte 0,
// the eval context); `JustDriver.compile` returns the entry code plus the top-level let/const names, or a
// `JustDriverError` that carries the located parse error. The emitter implements the goals family by family: a goal
// it has not got yet (module, eval) fails with `.unsupported`, never with a wrong program. The `Function` body goal
// (BLT-03, `compileDynamicFunction`) compiles the CreateDynamicFunction source text as a one-expression script.

import Foundation

/// What is being compiled (ES §16.1 Script / Module, §19.2.1 PerformEval, §20.2.1.1 CreateDynamicFunction, plus the REPL).
nonisolated enum JustGoal: UInt8 {
    case script, module, eval, functionBody
    /// A REPL line: a script whose completion value is the line's result and whose top-level let/const/class names are
    /// reported by `Output.lexicals`. A caller can reset the realm's lexical bindings between independent inputs.
    case repl
}

nonisolated struct JustDriverOptions {
    var goal: JustGoal = .script
    /// Start strict: a strict caller's eval, a host script run as strict. (Modules are always strict.)
    var strict = false
    /// Names the source in stacks and diagnostics.
    var filename = "<input>"
    /// Source position of byte 0 (an inline `<script>` starts mid-file).
    var baseLine = 1
    var baseColumn = 1
    /// Collect the per-function disassembly (`Output.dump`).
    var dump = false
    // Direct-eval context (what the enclosing code allows): `JustCompileOptions` documents each.
    var evalInFunction = false
    var evalInMethod = false
    var evalInDerivedConstructor = false
    var evalInClassFieldInit = false
    var evalPrivateNames: [JustAtom] = []
    // `Function(...)`: the body is parsed as the body of an (async) (generator) function.
    var functionAsync = false
    var functionGenerator = false
    /// `Function(p1, p2, body)` (goal `.functionBody`): the parameter text, the ToString'd parameters joined with ","
    /// (the source passed to `compile` is the body text).
    var functionParams = ""
    var allowHTMLComments = true
    var lazy = false
    /// Put the text in `JustScriptSources` under its URL. Off for the AOT compiler's scratch heaps, whose sources
    /// must not replace a live script's registration.
    var registerSource = true
    /// CORE-21: goal `.eval`: the caller environment (direct eval) or none (indirect eval: the global one).
    var evalEnv = JustEvalEnv()

    init() {}
    init(goal: JustGoal, strict: Bool = false, filename: String = "<input>") {
        self.goal = goal; self.strict = strict; self.filename = filename
    }

    /// The parser's options for this request.
    var compileOptions: JustCompileOptions {
        var o = JustCompileOptions()
        switch goal {
        case .script, .repl: o.kind = .script
        case .module: o.kind = .module
        case .eval: o.kind = .eval
        case .functionBody: o.kind = .functionBody
        }
        o.strict = strict
        o.allowHTMLComments = allowHTMLComments && goal != .module
        o.baseLine = baseLine; o.baseColumn = baseColumn
        o.lazy = lazy
        o.evalInFunction = evalInFunction; o.evalInMethod = evalInMethod
        o.evalInDerivedConstructor = evalInDerivedConstructor; o.evalInClassFieldInit = evalInClassFieldInit
        o.evalPrivateNames = evalPrivateNames
        o.functionAsync = functionAsync; o.functionGenerator = functionGenerator
        return o
    }
}

/// How a compile failed.
nonisolated enum JustDriverError: Error, CustomStringConvertible {
    /// A parse / early / scope error with its position (the options' base line and column already applied).
    case parse(JustParseError)
    /// The front end does not compile this construct or goal yet.
    case unsupported(String)
    /// A compile-time SyntaxError raised after parsing (the emitter's).
    case syntax(String)

    /// The error object's type for a host that throws it.
    var errorType: JustErrorType {
        if case .parse(let e) = self, e.kind == .range { return .rangeError }
        return .syntaxError
    }
    /// The bare message ("Unexpected token '}'").
    var message: String {
        switch self {
        case .parse(let e): return e.kind == .limit ? "Out of memory" : e.message
        case .unsupported(let w): return "Just: unsupported \(w)"
        case .syntax(let m): return m
        }
    }
    /// "SyntaxError: msg" as `just` prints it; an unsupported construct reads "Just: unsupported ...".
    var description: String {
        switch self {
        case .unsupported: return message
        default: return "\(errorType == .rangeError ? "RangeError" : "SyntaxError"): \(message)"
        }
    }
    var line: Int { if case .parse(let e) = self { return e.line }; return 0 }
    var column: Int { if case .parse(let e) = self { return e.column }; return 0 }
}

nonisolated enum JustDriver {
    struct Output {
        var code: UnsafeMutablePointer<JustCode>
        /// Top-level let/const/class names for callers inspecting a script or REPL compile.
        var lexicals: [String]
        var dump: String
        var filename: String
        var stats: JustLowerStats
        /// CORE-21 (sloppy eval code): the names EvalDeclarationInstantiation puts in the caller's var env.
        var evalVarNames: [JustAtom] = [], evalFuncNames: [JustAtom] = [], evalAnnexBNames: [JustAtom] = []
    }

    /// Copy `source` into a buffer the AST may borrow; the caller frees it after the compile.
    static func makeBuffer(_ source: String) -> UnsafeMutableBufferPointer<UInt8> {
        var s = source
        return s.withUTF8 { b in
            let buf = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(b.count, 1))
            if b.count > 0 { _ = buf.initialize(from: b) }
            return UnsafeMutableBufferPointer(start: buf.baseAddress, count: b.count)
        }
    }

    /// Parse only (`just --parse`): the AST over `source` (which it borrows), errors located.
    static func parse(_ source: UnsafeBufferPointer<UInt8>, atoms: JustParserAtoms,
                      options: JustDriverOptions) throws -> JustAST {
        let co = options.compileOptions
        do {
            return try JustParser.parse(source: source, atoms: atoms, options: co)
        } catch {
            var e = error
            var lm = JustLineMap(source)
            lm.locate(&e, baseLine: co.baseLine, baseColumn: co.baseColumn)
            throw JustDriverError.parse(e)
        }
    }

    /// Compile `source` to its entry code on `heap`. Goal `.functionBody`: `source` is the body and
    /// `options.functionParams` the parameters; the entry code evaluates to the new function (`compileDynamicFunction`).
    static func compile(_ source: String, heap: JustHeapPtr, options: JustDriverOptions = JustDriverOptions(),
                        flags: JustLowerFlags? = nil) throws -> Output {
        try compile(Array(source.utf8), heap: heap, options: options, flags: flags)
    }

    /// Parses internal source bytes, which can hold a lone surrogate encoded as WTF-8.
    static func compile(_ bytes: [UInt8], heap: JustHeapPtr, options: JustDriverOptions,
                        flags: JustLowerFlags? = nil, functionParams: [UInt8]? = nil) throws -> Output {
        justSourceCompiles &+= 1                                 // DOM-16: zero-boot-evaluation test
        let flags = flags ?? heap.pointee.lowerFlags            // FIX-03: the heap's (JustOptions.passes)
        if options.goal == .functionBody {
            let parameters = functionParams ?? Array(options.functionParams.utf8)
            return try compileDynamicFunction(parameters: parameters, body: bytes, heap: heap, options: options, flags: flags)
        }
        // PARSE-21: the text lives in a shared JustSource the compiled functions keep (toString, positions).
        // CORE-09: the filename is the URL stacks print (none for a placeholder such as "<input>" or "").
        let fn = options.filename
        let url: JustAtom = fn.isEmpty || (fn.hasPrefix("<") && fn.hasSuffix(">")) ? JA.null : justAtom(heap, fn)
        let src = bytes.withUnsafeBufferPointer { justSourceCreate($0, url: url) }
        if heap.pointee.rejectionCheckpoint != nil, justPromiseRejectionScriptStatus(heap) == .muted {
            src.pointee.flags |= JustSourceFlags.mutedErrors
        }
        defer { justSourceRelease(src) }
        if url != JA.null && options.goal != .eval && options.registerSource { JustScriptSources.register(src, url: fn) }   // MISC-11
        let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
        let ast = try parse(justSourceBuffer(src), atoms: atoms, options: options)
        return try emit(ast, atoms: atoms, src: src, heap: heap, options: options, flags: flags)
    }

    /// The emitter half of `compile`: scope analysis, code generation, lowering.
    static func emit(_ ast: JustAST, atoms: JustParserAtoms, src: UnsafeMutablePointer<JustSource>, heap: JustHeapPtr,
                             options: JustDriverOptions, flags: JustLowerFlags) throws -> Output {
        let isEval = options.goal == .eval
        let scopes = JustScopes.analyze(ast, atoms: atoms, evalEnv: isEval ? options.evalEnv : nil)
        let emitter = JustEmitter(heap: heap, ast: ast, scopes: scopes, flags: flags)
        emitter.dump = options.dump || justDumpCode
        emitter.source = src
        let code: UnsafeMutablePointer<JustCode>
        do {
            code = isEval ? try emitter.compileEval(env: options.evalEnv) : try emitter.compileProgram()
        } catch let e as JustCompileError {
            switch e {
            case .unsupported(let w): throw JustDriverError.unsupported(w)
            case .syntax(let m): throw JustDriverError.syntax(m)
            }
        }
        if justDumpCode && !options.dump { print(emitter.dumpText, terminator: "") }
        var out = Output(code: code, lexicals: emitter.lexicalNames, dump: emitter.dumpText, filename: options.filename, stats: emitter.stats)
        out.evalVarNames = emitter.evalVarNames; out.evalFuncNames = emitter.evalFuncNames
        out.evalAnnexBNames = emitter.evalAnnexBNames
        return out
    }
}
