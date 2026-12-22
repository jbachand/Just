// Parser.swift — PARSE-03: the `JustParser` driver (docs/JUST_PARSER.md §8): state, token helpers, ASI, JSC error
// texts, the per-function context, the native-stack guard and `parseProgram`. Statements: ParseStatements*.swift
// (PARSE-03); expressions: ParseExpressions*.swift (PARSE-04). The other packages extend the class in their own
// files through the hooks listed in §8 (ParseLiterals / ParseFunctions / ParsePatterns / ParseClass / ParseModules /
// EarlyErrors.swift).
//
// Recursive descent over `JustLexer` tokens, building the `JustAST` arena (D66). Logic (grammar decisions, ASI,
// restricted productions, label rules, JSC texts) from JeffJSParser 2228–3896 / 4902–6495; none of its bytecode
// emission. Errors: typed throws of `JustParseError`, first error wins, no recovery. No Swift String / Array on the
// token path; Strings are built only for error messages (cold, `@inline(never)`).

/// Per-function parse-context bits (`JustFnContext.flags`).
nonisolated enum PC {
    static let function: UInt32 = 1 << 0        // inside a function body: `return` allowed
    static let async: UInt32 = 1 << 1           // `await` is an operator (async function / async arrow / module top)
    static let generator: UInt32 = 1 << 2       // `yield` is an operator
    static let newTarget: UInt32 = 1 << 3       // `new.target` allowed (non-arrow function, or inherited by arrows)
    static let superProperty: UInt32 = 1 << 4   // `super.x` / `super[x]` allowed (methods, accessors, fields)
    static let superCall: UInt32 = 1 << 5       // `super()` allowed (derived class constructors)
    static let classFieldInit: UInt32 = 1 << 6  // class field initializer: `arguments` is a SyntaxError
    static let staticBlock: UInt32 = 1 << 7     // class static block: `await` reserved, `arguments` forbidden
    static let params: UInt32 = 1 << 8          // formal parameters: yield/await expressions are errors (PARSE-06)
    static let arrow: UInt32 = 1 << 9           // arrow function body (inherits this/new.target/super)
    static let module: UInt32 = 1 << 10         // module code (await reserved everywhere, import/export at top)
    static let awaitReserved: UInt32 = 1 << 11  // `await` may not be an identifier (module, async, static block)
}

/// What a function entry saves and a function exit restores (`enterFunction` / `leaveFunction`).
nonisolated struct JustFnContext {
    var flags: UInt32 = 0
    /// Index of the current `ASTFunc` (0 = the program); new records get it as `parent`.
    var funcIndex: Int32 = 0
    /// First label of this function in `JustParser.labels` (labels never cross a function boundary).
    var labelBase: Int = 0
    /// Enclosing breakable statements (loops + switches) and loops, in this function.
    var breakDepth: Int32 = 0
    var loopDepth: Int32 = 0
    var strict = false
    var allowIn = true
}

public nonisolated final class JustParser {
    let lx: JustLexer
    let ast: JustAST
    let atoms: JustParserAtoms
    let options: JustCompileOptions

    /// The current function's context (`enterFunction` / `leaveFunction` save and restore it).
    var fn = JustFnContext()
    /// The [In] grammar parameter: false inside a `for (init;` head (`in` is not a binary operator there).
    var allowIn: Bool {
        get { fn.allowIn }
        set { fn.allowIn = newValue }
    }
    /// Labels in scope: atom | isLoop << 32. A label chain (`a: b: while …`) all target the loop.
    var labels = JustPodVec<UInt64>(capacity: 16)
    /// Set by `parseLabeled` just before parsing its body; the body statement consumes it (`takeLabelChain`).
    var labelChainStart = -1
    /// CoverInitializedName (`{a = 1}`) seen and not yet reinterpreted as a pattern: its `property` node (0 =
    /// none). PARSE-05 sets it, PARSE-07's `toAssignmentPattern` clears it; `parseAssignment` reports it (§8).
    var coverInitProperty: NodeID = 0
    /// The next `parseAssignment` may leave `coverInitProperty` pending (it is a parenthesized / array / object
    /// element that may still become a pattern). Read and cleared at the entry of `parseAssignment`.
    var coverDefer = false
    /// Statements being parsed (0 = at a StatementList item of the program: import/export allowed in modules).
    var stmtDepth = 0
    /// The statement list being parsed is a directive prologue that made the code strict (`parseBody`).
    var sawUseStrict = false
    /// Classes being parsed (PARSE-08: private-name resolution happens when the outermost one ends).
    var classDepth = 0
    /// PARSE-13: lazy-compile state (nil = eager).
    var pre: JustPreparse? = nil
    /// Lowest native stack address the recursion may reach (`checkStack`).
    let stackLimit: UInt

    /// A parser over `source` (UTF-8). The arena receives cooked literals; the AST borrows `source`.
    init(source: UnsafeBufferPointer<UInt8>, atoms: JustParserAtoms, options: JustCompileOptions,
         arena: JustLitArena = JustLitArena()) {
        self.atoms = atoms
        self.options = options
        lx = JustLexer(source: source, atoms: atoms, arena: arena, options: options)
        ast = JustAST(source: source, arena: arena)
        let sp = JustParser.stackAddress()
        stackLimit = max(sp > UInt(options.maxStackBytes) ? sp - UInt(options.maxStackBytes) : 0,
                         justThreadStackFloor(margin: 256 * 1024))   // FIX-DEEPNEST: never past the thread's stack
        fn.strict = options.startsStrict
        if options.isModule { fn.flags |= PC.module | PC.async | PC.awaitReserved }
        switch options.kind {
        case .functionBody:
            fn.flags |= PC.function | PC.newTarget
            if options.functionAsync { fn.flags |= PC.async | PC.awaitReserved }
            if options.functionGenerator { fn.flags |= PC.generator }
        case .eval:
            if options.evalInFunction { fn.flags |= PC.newTarget }
            if options.evalInMethod { fn.flags |= PC.superProperty }
            if options.evalInDerivedConstructor { fn.flags |= PC.superCall }
            if options.evalInClassFieldInit { fn.flags |= PC.classFieldInit }
        default: break
        }
        if options.lazy && (options.kind == .script || options.kind == .module) {
            let pre = JustPreparse()
            ast.lazy = pre.table
            self.pre = pre
        }
    }
    deinit { labels.free() }

    /// Parse a whole source into a new AST (the entry used by tests, `just --parse` and the compiler driver).
    static func parse(source: UnsafeBufferPointer<UInt8>, atoms: JustParserAtoms,
                      options: JustCompileOptions = JustCompileOptions()) throws(JustParseError) -> JustAST {
        let p = JustParser(source: source, atoms: atoms, options: options)
        _ = try p.parseProgram()
        if p.pre?.fallback == true {                             // PARSE-13: eval / with somewhere: parse it all eagerly
            var o = options; o.lazy = false
            return try parse(source: source, atoms: atoms, options: o)
        }
        return p.ast
    }

    // MARK: Program

    /// Script / module / eval / Function body: `funcs[0]` is the program record, the root an `NK.program` node.
    func parseProgram() throws(JustParseError) -> NodeID {
        var rec = ASTFunc()
        rec.parent = -1
        rec.syntax = 0
        rec.kind = options.isModule ? JustFnKind.module : options.kind == .eval ? JustFnKind.eval : JustFnKind.script
        _ = ast.addFunc(rec)
        fn.funcIndex = 0
        lx.strict = fn.strict
        try lx.next()
        let body = try parseBody(end: JT.eof, directives: true)
        if tok != JT.eof { throw fail("Parser error") }          // a stray `}` / `case` / `default` (JSC's text)
        if sawUseStrict { fn.strict = true }
        var f = ast.funcs[0]
        f.body = body
        if fn.strict { f.flags |= FF.strict }
        if sawUseStrict { f.flags |= FF.useStrictDirective }
        f.srcStart = 0
        f.srcEnd = UInt32(lx.count)
        f.bodyStart = 0
        f.bodyEnd = UInt32(lx.count)
        ast.funcs[0] = f
        let root = ast.add(.program, start: 0, end: UInt32(lx.count), op: options.kind.rawValue, a: 0)
        var fr = ast.funcs[0]; fr.node = root; ast.funcs[0] = fr
        ast.root = root
        if let pre, pre.made > 0 {                                // PARSE-13
            if !(try lazyProgramEnd()) { pre.fallback = true; return root }
        }
        let leftover = firstUndeclaredPrivateName()
        if let pp = pre?.pendingPrivate, leftover == nil || pp.offset < Int(ast[leftover!].start) { throw pp }
        if let id = leftover { throw undeclaredPrivateName(id) }   // PARSE-08
        try validateEarlyErrors(root)
        if options.isModule { try validateModuleEarlyErrors(root) }
        return root
    }

    // MARK: Function context (PARSE-06 / PARSE-08 call these around every function body)

    /// Enter a function: returns the context to pass to `leaveFunction`. Labels and break/continue targets do
    /// not cross the boundary; strictness is inherited (the body's directive may raise it).
    @inline(__always)
    func enterFunction(flags: UInt32, funcIndex: Int32) -> JustFnContext {
        let saved = fn
        fn.flags = flags | (saved.flags & PC.module)
        if flags & (PC.async | PC.staticBlock) != 0 || saved.flags & PC.module != 0 { fn.flags |= PC.awaitReserved }
        fn.funcIndex = funcIndex
        fn.labelBase = labels.count
        fn.breakDepth = 0
        fn.loopDepth = 0
        fn.allowIn = true
        return saved
    }

    @inline(__always)
    func leaveFunction(_ saved: JustFnContext) {
        labels.truncate(to: fn.labelBase)
        fn = saved
        lx.strict = saved.strict
    }

    /// Make the current code strict (a "use strict" directive, a class body). The lexer follows.
    @inline(__always) func setStrict(_ s: Bool) { fn.strict = s; lx.strict = s }
    @inline(__always) var strict: Bool { fn.strict }
    @inline(__always) func inContext(_ bits: UInt32) -> Bool { fn.flags & bits != 0 }

    // MARK: Token helpers

    @inline(__always) var tok: Int { lx.token.type }
    @inline(__always) var token: JustToken { lx.token }
    /// Start offset of the current token (a node about to be parsed starts here).
    @inline(__always) var start: UInt32 { lx.token.start }
    /// End of the last consumed token (a node just parsed ends here).
    @inline(__always) var prevEnd: UInt32 { lx.prevEnd }
    @inline(__always) var newlineBefore: Bool { lx.token.flags & JTF.newlineBefore != 0 }

    @inline(__always) func next() throws(JustParseError) { try lx.next() }
    func peek() throws(JustParseError) -> JustToken { try lx.peek() }

    /// Consume the current token if it is `t`.
    @inline(__always)
    func eat(_ t: Int) throws(JustParseError) -> Bool {
        if lx.token.type != t { return false }
        try lx.next()
        return true
    }

    /// Consume `t` or fail with JSC's "Unexpected X. <message>." (`message` nil: plain "Unexpected X").
    @inline(__always)
    func expect(_ t: Int, _ message: StaticString? = nil) throws(JustParseError) {
        if lx.token.type != t { throw unexpected(message) }
        try lx.next()
    }

    /// The current token is an unescaped identifier spelling the contextual word `atom` (`async`, `of`, `get` …).
    @inline(__always)
    func isContextual(_ atom: JustAtom) -> Bool {
        let t = lx.token
        return t.type == JT.ident && t.atom == atom && t.flags & JTF.escaped == 0
    }

    /// Automatic semicolon insertion: `;`, or a line break before the token, `}` or end of input.
    @inline(__always)
    func consumeSemicolon(_ message: StaticString? = nil) throws(JustParseError) {
        let t = lx.token.type
        if t == JT.semicolon { try lx.next(); return }
        if t == JT.rbrace || t == JT.eof || lx.token.flags & JTF.newlineBefore != 0 { return }
        throw unexpected(message)
    }

    /// Can the current token start an expression? (Statement-level decisions, `return` / `yield` operands.)
    var isExpressionStart: Bool {
        let t = tok
        switch t {
        case JT.number, JT.string, JT.template, JT.ident, JT.regexp, JT.privateName, JT.lparen, JT.lbracket,
             JT.lbrace, JT.slash, JT.divAssign, JT.bang, JT.tilde, JT.plus, JT.minus, JT.inc, JT.dec, JT.lt:
            return true
        default:
            if t >= JT.kImplements && t <= JT.kAwait { return true }
            switch t {
            case JT.kNull, JT.kFalse, JT.kTrue, JT.kThis, JT.kDelete, JT.kVoid, JT.kTypeof, JT.kNew, JT.kFunction,
                 JT.kClass, JT.kSuper, JT.kImport: return true
            default: return false
            }
        }
    }

    // MARK: Nodes

    /// A node spanning [start, prevEnd).
    @inline(__always)
    func node(_ kind: NK, _ s: UInt32, op: UInt8 = 0, flags: UInt16 = 0,
              a: Int32 = 0, b: Int32 = 0, c: Int32 = 0, d: Int32 = 0, e: Int32 = 0) -> NodeID {
        ast.add(kind, start: s, end: lx.prevEnd, op: op, flags: flags, a: a, b: b, c: c, d: d, e: e)
    }
    /// An identifier node for the current token (not consumed).
    @inline(__always)
    func identifierNode() -> NodeID {
        let t = lx.token
        return ast.add(.identifier, start: t.start, end: t.end, flags: t.flags & JTF.escaped != 0 ? NF.escaped : 0,
                       a: Int32(bitPattern: t.atom))
    }
    @inline(__always) func setFlag(_ id: NodeID, _ f: UInt16) { ast.nodes.base[Int(id)].flags |= f }
    @inline(__always) func setEnd(_ id: NodeID, _ e: UInt32) { ast.nodes.base[Int(id)].end = e }

    // MARK: Native stack guard

    @inline(__always) static func stackAddress() -> UInt {
        var x: UInt8 = 0
        return withUnsafeMutablePointer(to: &x) { UInt(bitPattern: $0) }
    }
    /// Recursion points (statement, unary, primary) call this: deep nesting is JSC's RangeError, not a crash.
    @inline(__always)
    func checkStack() throws(JustParseError) {
        if JustParser.stackAddress() < stackLimit { throw stackOverflow() }
        if ast.nodes.count > options.maxNodes { throw limitError() }
    }
    @inline(never) func stackOverflow() -> JustParseError {
        var e = lx.error("Maximum call stack size exceeded.", at: Int(lx.token.start)); e.kind = .range; return e
    }
    @inline(never) func limitError() -> JustParseError {
        var e = lx.error("Out of memory", at: Int(lx.token.start)); e.kind = .limit; return e
    }

    // MARK: Errors (cold; JavaScriptCore's texts)

    /// "Unexpected <current token>" or, with a message, "Unexpected <token>. <message>." At the end of input JSC
    /// says only "Unexpected end of script".
    @inline(never)
    func unexpected(_ message: StaticString? = nil) -> JustParseError {
        unexpected(lx.token, message.map { "\($0)" })
    }
    @inline(never)
    func unexpected(_ t: JustToken, _ message: String?) -> JustParseError {
        var e = lx.unexpected(t)
        if let m = message, t.type != JT.eof {
            if e.message.hasPrefix("Unexpected " + lx.describe(t)) { e.message = "Unexpected " + lx.describe(t) + ". " + m + "." }
            else if e.message.hasPrefix("Unexpected use of reserved word '") { e.message += ". " + m + "." }
        }
        return e
    }
    /// A SyntaxError with `message` at `offset` (default: the current token).
    @inline(never)
    func fail(_ message: String, at offset: Int = -1) -> JustParseError {
        // PARSE-13: a deferred early error without a position gets the token current when it is finally thrown.
        if offset < 0, pre?.validating == true { return JustParseError(message, offset: -1) }
        return lx.error(message, at: offset < 0 ? Int(lx.token.start) : offset)
    }
    /// A SyntaxError whose text names the current token: "Unexpected X. <message>" with no trailing period added.
    @inline(never)
    func failToken(_ message: String) -> JustParseError {
        if tok == JT.eof { return lx.error("Unexpected end of script", at: Int(lx.token.start)) }
        return lx.error("Unexpected " + lx.describe(lx.token) + ". " + message, at: Int(lx.token.start))
    }
    /// Source text of an atom-bearing token or node, for messages.
    @inline(never) func text(_ id: NodeID) -> String { ast.text(id) }
}
