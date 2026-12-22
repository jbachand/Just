// ParseStatements.swift — PARSE-03: statement lists, the directive prologue, statement dispatch, blocks,
// variable declarations, binding identifiers. Control flow (if / loops / for heads): ParseStatements2.swift;
// switch / try / jumps / labels / with: ParseStatements3.swift.
//
// Logic from JeffJSParser parseSourceElement / parseStatement / parseVarDeclaration (2366–2500, 3714–3896),
// texts from JavaScriptCore (probed with the system jsc; see Tests/JustTests/ParserStatementTests.swift).

/// What a binding identifier names (JSC's "Cannot use the keyword 'x' as a <kind> name." texts).
nonisolated enum BindingKind: UInt8 {
    case variable = 0, lexical, parameter, function, catchParameter, `class`, label

    var noun: String {
        switch self {
        case .variable: return "variable"
        case .lexical: return "lexical variable"
        case .parameter: return "parameter"
        case .function: return "function"
        case .catchParameter: return "catch parameter"
        case .class: return "class"
        case .label: return "label"
        }
    }
}

/// Where a statement sits: function declarations are allowed directly in a statement list, and (sloppy, Annex B)
/// as the body of an `if` or a label in a statement list.
nonisolated enum StmtContext: UInt8 { case list = 0, ifBody, other }

nonisolated extension JustParser {

    // MARK: Statement lists

    /// A StatementList: stops (without consuming) at `}`, `case`, `default` or the end of input; the caller checks
    /// that the stop token is the one it expects (`end` is informational). `directives`: a directive prologue is
    /// recognised first ("use strict" sets `sawUseStrict` and makes the following code strict).
    func parseBody(end: Int, directives: Bool) throws(JustParseError) -> ASTList {
        let mark = ast.listMark()
        if directives { sawUseStrict = false }
        if directives && tok == JT.string { try parseDirectives() }
        while true {
            let t = tok
            if t == JT.rbrace || t == JT.eof || t == JT.kCase || t == JT.kDefault { break }
            ast.listPush(try parseStatementListItem())
        }
        return ast.listEnd(mark)
    }

    /// The directive prologue: string-literal expression statements at the start of a body. Each is pushed to the
    /// open list. "use strict" (exact source text, no escapes) makes the code strict and re-lexes the token after it;
    /// an earlier legacy-octal directive is then an error (`function f() { "\01"; "use strict" }`).
    func parseDirectives() throws(JustParseError) {
        var octalAt = -1
        while tok == JT.string {
            let st = token
            let id = try parseStatementListItem()
            ast.listPush(id)
            let n = ast[id]
            guard n.kind == .exprStmt, ast.kind(NodeID(n.a)) == .stringLit,
                  ast[NodeID(n.a)].flags & NF.parenthesized == 0,
                  ast[NodeID(n.a)].start == st.start, ast[NodeID(n.a)].end == st.end else { return }
            setFlag(id, NF.directive)
            if st.has(JTF.legacyOctal) && octalAt < 0 { octalAt = Int(st.start) }
            if !st.has(JTF.hasEscape) && st.end - st.start == 12 && isUseStrict(Int(st.start) + 1) {
                sawUseStrict = true
                if !strict {
                    setStrict(true)
                    if octalAt >= 0 { throw lx.error("The only valid numeric escape in strict mode is '\\0'", at: octalAt) }
                    relexCurrent()
                    try lx.next()
                }
            }
        }
    }

    @inline(never) private func isUseStrict(_ p: Int) -> Bool {
        let w: [UInt8] = Array("use strict".utf8)
        for i in 0..<10 where lx.src[p + i] != w[i] { return false }
        return true
    }

    /// Rewind the lexer to just before the current token (it was lexed with the old strictness); the caller
    /// calls `lx.next()`.
    func relexCurrent() {
        let e = lx.prevEnd
        lx.restore(JustLexState(pos: Int(e), token: JustToken(type: JT.semicolon, flags: 0, start: e, end: e),
                                prevEnd: e, arenaCount: lx.arena.units.count, tmplCount: lx.tmplCount))
    }

    // MARK: Dispatch

    /// One StatementListItem: declarations (function, class, let, const, async function, import/export at a
    /// module's top level) or a statement.
    func parseStatementListItem() throws(JustParseError) -> NodeID {
        let t = tok
        switch t {
        case JT.kFunction:
            return try parseFunction(start: start, syntax: .declaration, isAsync: false)
        case JT.kClass:
            return try parseClass(start: start, syntax: .declaration)
        case JT.kConst:
            return try parseVariableStatement(.const)
        case JT.kLet:
            if try letStartsDeclaration() { return try parseVariableStatement(.let) }
        case JT.ident:
            if isContextual(atoms.async_) {
                let p = try peek()
                if p.type == JT.kFunction && p.flags & JTF.newlineBefore == 0 {
                    let s = start
                    try next()
                    return try parseFunction(start: s, syntax: .declaration, isAsync: true)
                }
            }
        case JT.kImport, JT.kExport:
            if options.isModule && fn.funcIndex == 0 && stmtDepth == 0 {
                if t == JT.kExport { return try parseExportDeclaration() }
                let p = try peek()
                if p.type != JT.lparen && p.type != JT.dot { return try parseImportDeclaration() }
            }
        default:
            break
        }
        return try parseStatement(.list)
    }

    /// Is the current `let` the start of a LexicalDeclaration? (Strict: always. Sloppy: followed by an identifier,
    /// a keyword usable as a name, `[` or `{` — even across a line break.)
    func letStartsDeclaration() throws(JustParseError) -> Bool {
        if strict { return true }
        let p = try peek()
        let t = p.type
        if t == JT.ident || t == JT.lbracket || t == JT.lbrace { return true }
        return t >= JT.kImplements && t <= JT.kAwait
    }

    /// A Statement (no lexical / class declarations; `ctx` decides whether a function declaration is allowed).
    func parseStatement(_ ctx: StmtContext) throws(JustParseError) -> NodeID {
        try checkStack()
        stmtDepth += 1
        defer { stmtDepth -= 1 }
        let chain = labelChainStart
        labelChainStart = -1
        let s = start
        switch tok {
        case JT.lbrace: return try parseBlock()
        case JT.semicolon: try next(); return node(.empty, s)
        case JT.kVar: return try parseVariableStatement(.var)
        case JT.kIf: return try parseIf()
        case JT.kFor: return try parseFor(chain)
        case JT.kWhile: return try parseWhile(chain)
        case JT.kDo: return try parseDoWhile(chain)
        case JT.kContinue: return try parseContinue()
        case JT.kBreak: return try parseBreak()
        case JT.kReturn: return try parseReturn()
        case JT.kThrow: return try parseThrow()
        case JT.kTry: return try parseTry()
        case JT.kSwitch: return try parseSwitch(chain)
        case JT.kWith: return try parseWith()
        case JT.kDebugger:
            try next()
            try consumeSemicolon("Debugger keyword must be followed by a ';'")
            return node(.debugger, s)
        case JT.kFunction:
            return try parseFunctionInStatementPosition(ctx)
        case JT.kClass:
            throw unexpected("'class' declaration is not directly within a block statement")
        case JT.kConst:
            throw unexpected()
        case JT.kLet:
            if !strict {
                let p = try peek()
                if p.type == JT.lbracket {
                    throw unexpected(p, "Cannot use lexical declaration in single-statement context")
                }
                if p.type == JT.colon { return try parseLabeled(ctx, chain) }
            }
        case JT.ident:
            // `arguments:` is a legal label in a static block / field initializer (parsePrimary would reject the name).
            if token.atom == atoms.arguments && fn.flags & (PC.staticBlock | PC.classFieldInit) != 0,
               try peek().type == JT.colon { return try parseLabeled(ctx, chain) }
            // (In a statement list `async function` is a declaration, handled by parseStatementListItem: here
            // it is an if / loop / label body.)
            if isContextual(atoms.async_) {
                let p = try peek()
                if p.type == JT.kFunction && p.flags & JTF.newlineBefore == 0 {
                    try next()
                    throw unexpected("Cannot use async function declaration in single-statement context")
                }
            }
        case JT.kYield, JT.kAwait, JT.kStatic, JT.kImplements, JT.kInterface, JT.kPackage, JT.kPrivate,
             JT.kProtected, JT.kPublic:
            if tok == JT.kAwait && inContext(PC.staticBlock) && labels.count == fn.labelBase {
                throw unexpected("Cannot use 'await' within static block")
            }
            if try peek().type == JT.colon { return try parseLabeled(ctx, chain) }
        default:
            break
        }
        // ExpressionStatement, or a LabelledStatement (`ident :`).
        let e = try parseExpression()
        if tok == JT.colon && ast.kind(e) == .identifier && ast[e].flags & NF.parenthesized == 0 && ast[e].start == s {
            return try parseLabeledAfter(e, ctx, chain)
        }
        try consumeSemicolon()
        return node(.exprStmt, s, a: e)
    }

    /// `function` where only a Statement is allowed: Annex B allows it (sloppy) as the body of an `if` or a label
    /// in a statement list.
    func parseFunctionInStatementPosition(_ ctx: StmtContext) throws(JustParseError) -> NodeID {
        if strict { throw fail("Function declarations are only allowed inside blocks or switch statements in strict mode.") }
        if ctx == .other {
            throw unexpected("Function declarations are only allowed inside block statements or at the top level of a program")
        }
        let p = try peek()
        if p.type == JT.star { throw unexpected(p, "Cannot use generator function declaration in single-statement context") }
        return try parseFunction(start: start, syntax: .declaration, isAsync: false)
    }

    // MARK: Blocks

    /// `{ StatementList }`.
    func parseBlock() throws(JustParseError) -> NodeID {
        let s = start
        try expect(JT.lbrace)
        let body = try parseBody(end: JT.rbrace, directives: false)
        try expect(JT.rbrace, "Expected a closing '}' at the end of a block statement")
        return node(.block, s, a: body.start, b: body.count)
    }

    // MARK: Variable declarations

    /// `var` / `let` / `const` declarations followed by `;` (ASI).
    func parseVariableStatement(_ kind: VarKind) throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let list = try parseDeclarators(kind, inFor: false)
        try consumeSemicolon("Expected ';' after variable declaration")
        return node(.varDecl, s, op: kind.rawValue, a: list.start, b: list.count)
    }

    /// A declarator list (the keyword is consumed). `inFor`: a for-statement head (no `in` operator; initializers
    /// optional when the head turns out to be for-in/of — the caller checks).
    func parseDeclarators(_ kind: VarKind, inFor: Bool) throws(JustParseError) -> ASTList {
        let mark = ast.listMark()
        let bk: BindingKind = kind == .var ? .variable : .lexical
        while true {
            let s = start
            let isPattern = tok == JT.lbracket || tok == JT.lbrace
            let target = isPattern ? try parseBindingPattern(kind: bk) : try parseBindingIdentifier(bk)
            var initNode: NodeID = 0
            if tok == JT.assign {
                try next()
                initNode = try parseAssignment()
            } else if !(inFor && (tok == JT.kIn || isContextual(atoms.of))) {
                if isPattern && !inFor {
                    throw failToken("Expected an initializer in destructuring variable declaration.")
                }
                if kind == .const && !isPattern {                       // JSC accepts `for (const {a};;)`
                    if inFor { throw failToken("const variables in for loops must have initializers.") }
                    throw failToken("const declared variable '\(text(target))' must have an initializer.")
                }
            }
            ast.listPush(node(.declarator, s, a: target, b: initNode))
            if !(try eat(JT.comma)) { break }
        }
        return ast.listEnd(mark)
    }

    // MARK: Binding identifiers

    /// A BindingIdentifier (the current token, consumed) → `identifier` node. JSC's texts for keywords, reserved
    /// words, `let` / `yield` / `await` in their restricted contexts and strict-mode `eval` / `arguments`.
    /// `inPattern`: the name is inside a destructuring pattern (PARSE-07), which changes JSC's strict
    /// `eval` / `arguments` text.
    func parseBindingIdentifier(_ kind: BindingKind, inPattern: Bool = false) throws(JustParseError) -> NodeID {
        let t = token
        var ty = t.type
        if ty == JT.ident {
            if t.flags & JTF.escaped != 0 && t.aux != 0 {
                ty = Int(t.aux)
                if bindingKeywordError(ty, kind) != nil { throw lx.unexpected(t) }
            } else if t.atom == atoms.arguments && inContext(PC.staticBlock) {
                throw fail("Cannot use 'arguments' as an identifier in static block.")
            } else if strict && (t.atom == atoms.eval || t.atom == atoms.arguments) {
                throw strictEvalArgumentsBinding(t, kind, inPattern)
            }
            let id = identifierNode()
            try next()
            return id
        }
        if JT.isKeyword(ty) {
            if let m = bindingKeywordError(ty, kind) { throw m.hasPrefix("!") ? failToken(String(m.dropFirst())) : fail(m) }
            let id = identifierNode()
            try next()
            return id
        }
        if kind == .class || kind == .function { throw unexpected() }
        throw unexpected("Expected a parameter pattern or a ')' in parameter list")
    }

    /// The error text for keyword token `ty` used as a binding name, or nil if it is allowed here. A leading "!"
    /// means "prefix the Unexpected-token text".
    @inline(never)
    func bindingKeywordError(_ ty: Int, _ kind: BindingKind) -> String? {
        let w = JT.spelling(ty)
        let noun = kind.noun
        switch ty {
        case JT.kLet:
            if strict { return "Cannot use 'let' as a \(noun) name in strict mode." }
            return kind == .lexical ? "!Cannot use 'let' as an identifier name for a LexicalDeclaration." : nil
        case JT.kYield:
            if strict { return "Cannot use 'yield' as a \(noun) name in strict mode." }
            return inContext(PC.generator) ? "Cannot use 'yield' as a \(noun) name in a generator function." : nil
        case JT.kAwait:
            // Directly in a static block only: JSC allows it in an arrow there (the arrow has no PC.staticBlock).
            if inContext(PC.staticBlock) {
                switch kind {
                case .function: return "Cannot declare function named 'await' in a static block."
                case .catchParameter: return "Cannot use 'await' as identifier within static block."
                case .class: return "Cannot use 'await' as a class name within static block."
                default: return "Cannot use 'await' as a \(noun) name in a static block."
                }
            }
            if inContext(PC.async) && !inContext(PC.module) { return "Cannot use 'await' as a \(noun) name in an async function." }
            if inContext(PC.awaitReserved) { return "Cannot use 'await' as a \(noun) name in a module." }
            return nil
        case JT.kEnum:
            return "Cannot use the reserved word 'enum' as a \(noun) name."
        default:
            if JT.isStrictReserved(ty) { return strict ? "Cannot use the reserved word '\(w)' as a \(noun) name in strict mode." : nil }
            if JT.isReserved(ty) { return "Cannot use the keyword '\(w)' as a \(noun) name." }
            return nil
        }
    }

    @inline(never)
    func strictEvalArgumentsBinding(_ t: JustToken, _ kind: BindingKind, _ inPattern: Bool) -> JustParseError {
        let name = t.atom == atoms.eval ? "eval" : "arguments"
        if inPattern && kind != .parameter {
            if kind == .variable { return fail("Cannot declare a variable named '\(name)' in strict mode.") }
            return fail("Cannot destructure to a variable named '\(name)' in strict mode.")
        }
        switch kind {
        case .catchParameter: return fail("Cannot declare a catch variable named '\(name)' in strict mode.")
        case .function: return fail("'\(name)' is not a valid function name in strict mode.")
        case .parameter: return fail("Cannot destructure to a parameter name '\(name)' in strict mode.")
        case .class:
            do { try next() } catch { return error }
            return failToken("'\(name)' is not a valid class name.")
        default: return fail("Cannot declare a variable named \(name) in strict mode.")
        }
    }
}
