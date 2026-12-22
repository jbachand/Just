// ParseFunctions.swift — PARSE-06: function declarations / expressions (plain, generator, async, async generator),
// methods (the entry PARSE-05 / PARSE-08 call for object-literal and class members), the function name rules and
// the shared body parse. Formal parameters: ParseParams.swift; arrows and the cover grammar: ParseArrows.swift.
// Logic from JeffJSParser parseFunctionDef / parseFormalParameters / parseFunctionBody (3896–4700), none of its
// token replay; every text from JavaScriptCore (system jsc, see Tests/JustTests/ParserFunctionTests.swift).

nonisolated extension JustParser {

    /// Token `function` (`start` = the `async` token's start for async functions): a function declaration
    /// (`syntax` .declaration; the statement position was already checked by PARSE-03) or expression. Returns the
    /// `function` node.
    func parseFunction(start: UInt32, syntax: FuncSyntax, isAsync: Bool) throws(JustParseError) -> NodeID {
        try next()                                                  // function
        var isGen = false
        if tok == JT.star { isGen = true; try next() }
        let name = try parseFunctionName(syntax == .declaration, isAsync: isAsync, isGen: isGen)
        if tok != JT.lparen {
            if syntax == .declaration && name == 0 { throw unexpected() }
            throw failToken("Expected an opening '(' before a \(justFunctionMode(isAsync, isGen))'s parameter list.")
        }
        var ff: UInt32 = name != 0 && syntax == .expression ? FF.named : 0
        if isAsync { ff |= FF.async }
        if isGen { ff |= FF.generator }
        let kind = isGen ? (isAsync ? JustFnKind.asyncGenerator : JustFnKind.generator)
                         : (isAsync ? JustFnKind.async : JustFnKind.normal)
        return try parseFunctionTail(start, syntax: syntax, name: name, kind: kind, ff: ff,
                                     pc: PC.function | PC.newTarget)
    }

    /// Token `(` of a method's parameter list: object-literal methods / accessors (PARSE-05) and class methods /
    /// accessors / constructors (PARSE-08). `start` = the member's first token (the `Function.prototype.toString`
    /// span), `syntax` .method / .getter / .setter / .constructor. `extraPC`: context bits beyond
    /// `PC.function | PC.newTarget | PC.superProperty` (`PC.superCall` for a derived constructor); `extraFF`:
    /// record bits (`FF.classConstructor`, `FF.derived`, `FF.static`). Getter / setter arity texts are JSC's.
    func parseMethod(start: UInt32, syntax: FuncSyntax, isAsync: Bool = false, isGenerator: Bool = false,
                     extraPC: UInt32 = 0, extraFF: UInt32 = 0) throws(JustParseError) -> NodeID {
        var ff = FF.method | extraFF
        if isAsync { ff |= FF.async }
        if isGenerator { ff |= FF.generator }
        let kind: UInt8
        switch syntax {
        case .getter: kind = JustFnKind.getter; ff |= FF.getter
        case .setter: kind = JustFnKind.setter; ff |= FF.setter
        case .constructor: kind = extraFF & FF.derived != 0 ? JustFnKind.derivedCtor : JustFnKind.classCtor; ff |= FF.classConstructor
        default:
            kind = isGenerator ? (isAsync ? JustFnKind.asyncGenerator : JustFnKind.generator)
                               : (isAsync ? JustFnKind.async : JustFnKind.method)
        }
        return try parseFunctionTail(start, syntax: syntax, name: 0, kind: kind, ff: ff,
                                     pc: PC.function | PC.newTarget | PC.superProperty | extraPC)
    }

    /// From the `(` of the parameter list through the `}` of the body: the record, its context, parameters, body
    /// (strict-mode re-checks of names and parameters are PARSE-10's). `pc` = the body's context bits (async / generator added from `ff`).
    func parseFunctionTail(_ s: UInt32, syntax: FuncSyntax, name: NodeID, kind: UInt8, ff: UInt32,
                           pc: UInt32) throws(JustParseError) -> NodeID {
        var rec = ASTFunc()
        rec.parent = fn.funcIndex
        rec.name = name
        rec.syntax = syntax.rawValue
        rec.kind = kind
        rec.srcStart = s
        let idx = ast.addFunc(rec)
        let paramsStart = start
        let lazyMark = pre == nil ? nil : lazyBegin(idx, syntax, paramsStart: paramsStart)    // PARSE-13
        var flags = pc
        if ff & FF.async != 0 { flags |= PC.async }
        if ff & FF.generator != 0 { flags |= PC.generator }
        let outerCover = coverInitProperty, outerSawUseStrict = sawUseStrict
        coverInitProperty = 0
        coverDefer = false
        let saved = enterFunction(flags: flags | PC.params, funcIndex: idx)
        var pi = JustParamInfo()
        let params = try parseFormalParameters(&pi, syntax: syntax, ff: ff)
        fn.flags &= ~PC.params
        if tok != JT.lbrace {
            throw unexpected(token, "Expected an opening '{' at the start of a \(justBodyNoun(syntax, ff)) body")
        }
        let bodyStart = start
        try next()
        let body = try parseBody(end: JT.rbrace, directives: true)
        if tok != JT.rbrace { throw unexpected(token, "Expected a closing '}' after a function body") }
        let useStrict = sawUseStrict
        let isStrict = strict
        var r = ast.funcs[Int(idx)]
        r.params = params
        r.body = body
        r.flags = ff | pi.ff
        if isStrict { r.flags |= FF.strict }
        if useStrict { r.flags |= FF.useStrictDirective }
        r.length = UInt16(truncatingIfNeeded: pi.length)
        let endOff = lx.token.end                                   // the `}`
        r.srcEnd = endOff
        r.bodyStart = bodyStart
        r.bodyEnd = endOff
        var n = ast.add(.function, start: s, end: endOff, op: syntax.rawValue, a: idx)
        r.node = n
        ast.funcs[Int(idx)] = r
        if let lm = lazyMark {                                      // PARSE-13: validate, record, drop the body
            n = lazyEnd(lm, idx: idx, node: n, start: s, syntax: syntax, outerStrict: saved.strict, pc: pc, ff: ff)
        }
        try next()                                                  // }
        leaveFunction(saved)
        sawUseStrict = outerSawUseStrict
        coverInitProperty = outerCover
        return n
    }

    // MARK: Names

    /// The BindingIdentifier after `function` / `function*` (0 for an anonymous expression). JSC checks a
    /// declaration's name in the enclosing context and an expression's name in its own function's context.
    func parseFunctionName(_ isDecl: Bool, isAsync: Bool, isGen: Bool) throws(JustParseError) -> NodeID {
        let t = token
        if t.type == JT.lparen {
            if isDecl {                                         // JSC: a nameless generator statement is a plain `(` error
                if isGen { throw unexpected() }
                throw fail(isAsync ? "Async function statements must have a name." : "Function statements must have a name.")
            }
            return 0
        }
        var ty = t.type
        let escaped = ty == JT.ident && t.flags & JTF.escaped != 0 && t.aux != 0
        if escaped { ty = Int(t.aux) }
        if ty == JT.ident {
            if strict && (t.atom == atoms.eval || t.atom == atoms.arguments) {
                let w = t.atom == atoms.eval ? "eval" : "arguments"
                throw fail("'\(w)' is not a valid \(isDecl ? "function" : justFunctionMode(isAsync, isGen)) name in strict mode.")
            }
        } else if JT.isKeyword(ty) {
            if let m = functionNameError(ty, isDecl, isAsync: isAsync, isGen: isGen) {
                if !escaped { throw m.isEmpty ? unexpected() : fail(m) }
                if m.hasPrefix("Cannot declare function named") { throw fail(m) }
                if !m.hasPrefix("Cannot declare ") { throw lx.unexpected(t) }
            }
        } else {
            if isDecl { throw unexpected() }
            return 0                                                // caller: "Expected an opening '(' …"
        }
        let id = identifierNode()
        try next()
        return id
    }

    /// JSC's text for keyword `ty` as a function name ("" = plain "Unexpected keyword"), or nil when allowed.
    @inline(never)
    func functionNameError(_ ty: Int, _ isDecl: Bool, isAsync: Bool, isGen: Bool) -> String? {
        let mode = justFunctionMode(isAsync, isGen)
        switch ty {
        case JT.kYield:
            if strict { return "Cannot use 'yield' as a \(mode) name in strict mode." }
            if inContext(PC.generator) {
                if isGen { return "Cannot use 'yield' as a \(mode) name in a generator function." }
                return isDecl ? "" : nil
            }
            return !isDecl && isGen ? "Cannot declare \(mode) named 'yield'." : nil
        case JT.kAwait:
            if isDecl || isAsync {
                if inContext(PC.staticBlock) { return "Cannot declare function named 'await' in a static block." }
                if inContext(PC.module) { return "Cannot declare function named 'await' in a module." }
                if inContext(PC.async) { return "Cannot declare function named 'await' in an async function." }
            }
            return !isDecl && isAsync ? "Cannot declare \(mode) named 'await'." : nil
        case JT.kLet:
            return strict ? "Cannot use 'let' as a \(mode) name in strict mode." : nil
        case JT.kEnum:
            return "Cannot use the reserved word 'enum' as a \(mode) name."
        default:
            if JT.isStrictReserved(ty) {
                return strict ? "Cannot use the reserved word '\(JT.spelling(ty))' as a \(mode) name in strict mode." : nil
            }
            if JT.isReserved(ty) { return "Cannot use the keyword '\(JT.spelling(ty))' as a \(mode) name." }
            return nil
        }
    }
}

/// JSC's name for a function's parse mode in messages ("generator function", "async function", …).
nonisolated func justFunctionMode(_ isAsync: Bool, _ isGen: Bool) -> String {
    isGen ? (isAsync ? "async generator function" : "generator function") : (isAsync ? "async function" : "function")
}

/// JSC's body noun in "Expected an opening '{' at the start of a … body".
nonisolated func justBodyNoun(_ syntax: FuncSyntax, _ ff: UInt32) -> String {
    let isAsync = ff & FF.async != 0, isGen = ff & FF.generator != 0
    switch syntax {
    case .getter: return "getter"
    case .setter: return "setter"
    case .method, .constructor:
        return isGen ? (isAsync ? "async generator method" : "generator method") : (isAsync ? "async method" : "method")
    default: return justFunctionMode(isAsync, isGen)
    }
}
