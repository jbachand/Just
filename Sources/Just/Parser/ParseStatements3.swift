// ParseStatements3.swift — PARSE-03: switch, try/catch/finally, break/continue/return/throw (restricted
// productions), with, labelled statements (JeffJSParser 3168–3714). JSC texts.

nonisolated extension JustParser {

    // MARK: switch

    func parseSwitch(_ chain: Int) throws(JustParseError) -> NodeID {
        let s = start
        try next()
        try expect(JT.lparen, "Expected '(' to start a subject of a 'switch'")
        let disc = try parseExpression()
        try expect(JT.rparen, "Expected ')' to end a subject of a 'switch'")
        try expect(JT.lbrace, "Expected '{' to start a body of a 'switch'")
        fn.breakDepth += 1
        defer { fn.breakDepth -= 1 }
        let mark = ast.listMark()
        var sawDefault = false
        while true {
            let cs = start
            var test: NodeID = 0
            if tok == JT.kCase {
                try next()
                test = try parseExpression()
                try expect(JT.colon, "Expected a ':' after switch clause expression")
            } else if tok == JT.kDefault && !sawDefault {
                sawDefault = true
                try next()
                try expect(JT.colon, "Expected a ':' after switch default clause")
            } else {
                break
            }
            let body = try parseBody(end: JT.rbrace, directives: false)
            ast.listPush(node(.switchCase, cs, a: test, b: body.start, c: body.count))
        }
        let cases = ast.listEnd(mark)
        try expect(JT.rbrace, "Expected '}' to end a body of a 'switch'")
        _ = chain                                   // labels on a switch are plain (break-only) labels
        return node(.switchStmt, s, a: disc, b: cases.start, c: cases.count)
    }

    // MARK: try

    func parseTry() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        if tok != JT.lbrace { throw unexpected("Expected a block statement as body of a try statement") }
        let block = try parseBlock()
        var handler: NodeID = 0, finalizer: NodeID = 0
        if tok == JT.kCatch {
            let cs = start
            try next()
            var param: NodeID = 0
            if tok == JT.lparen {
                try next()
                param = tok == JT.lbracket || tok == JT.lbrace ? try parseBindingPattern(kind: .catchParameter)
                                                               : try parseBindingIdentifier(.catchParameter)
                try expect(JT.rparen, "Expected ')' to end a 'catch' target")
            } else if tok != JT.lbrace {
                throw unexpected("Expected '(' to start a 'catch' target")
            }
            if tok != JT.lbrace { throw unexpected("Expected exception handler to be a block statement") }
            let body = try parseBlock()
            handler = node(.catchClause, cs, a: param, b: body)
        }
        if tok == JT.kFinally {
            try next()
            if tok != JT.lbrace { throw unexpected("Expected block statement for finally body") }
            finalizer = try parseBlock()
        }
        if handler == 0 && finalizer == 0 { throw unexpected("Try statements must have at least a catch or finally block") }
        return node(.tryStmt, s, a: block, b: handler, c: finalizer)
    }

    // MARK: Jumps (restricted productions: no line break before the label / operand)

    func parseBreak() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        var label: Int32 = 0
        if !newlineBefore && isLabelToken {
            let atom = token.atom
            if findLabel(atom) < 0 { throw undeclaredLabel(atom, "break") }
            label = Int32(bitPattern: atom)
            try next()
            try consumeSemicolon("Expected a ';' following a targeted break statement")
        } else {
            if fn.breakDepth == 0 {
                throw fail(inContext(PC.staticBlock) ? "'break' cannot cross static block boundary."
                                                     : "'break' is only valid inside a switch or loop statement.", at: Int(s))
            }
            try consumeSemicolon("Expected an identifier as the target for a break statement")
        }
        return node(.breakStmt, s, a: label)
    }

    func parseContinue() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        var label: Int32 = 0
        if !newlineBefore && isLabelToken {
            let atom = token.atom
            let i = findLabel(atom)
            if i < 0 { throw undeclaredLabel(atom, "continue") }
            if labels[i] >> 32 == 0 {
                throw fail("Cannot continue to the label '\(lx.text(token))' as it is not targeting a loop.")
            }
            label = Int32(bitPattern: atom)
            try next()
            try consumeSemicolon("Expected a ';' following a targeted continue statement")
        } else {
            if fn.loopDepth == 0 {
                throw fail(inContext(PC.staticBlock) ? "'continue' cannot cross static block boundary."
                                                     : "'continue' is only valid inside a loop statement.", at: Int(s))
            }
            try consumeSemicolon("Expected an identifier as the target for a continue statement")
        }
        return node(.continueStmt, s, a: label)
    }

    /// The current token can be a label name (an identifier or a keyword allowed as an identifier).
    var isLabelToken: Bool {
        let t = tok
        return t == JT.ident || (t >= JT.kImplements && t <= JT.kAwait)
    }

    func parseReturn() throws(JustParseError) -> NodeID {
        let s = start
        if !inContext(PC.function) { throw fail("Return statements are only valid inside functions.") }
        try next()
        var arg: NodeID = 0
        if tok != JT.semicolon && tok != JT.rbrace && tok != JT.eof && !newlineBefore { arg = try parseExpression() }
        try consumeSemicolon("Expected a ';' following a return statement")
        return node(.returnStmt, s, a: arg)
    }

    func parseThrow() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        if newlineBefore || tok == JT.eof { throw fail("Cannot have a newline after 'throw'.", at: Int(s)) }
        let arg = try parseExpression()
        try consumeSemicolon("Expected a ';' after a throw statement")
        return node(.throwStmt, s, a: arg)
    }

    // MARK: with

    func parseWith() throws(JustParseError) -> NodeID {
        let s = start
        if strict { throw fail("'with' statements are not valid in strict mode.") }
        try next()
        try expect(JT.lparen, "Expected '(' to start a subject of a 'with' statement")
        let obj = try parseExpression()
        try expect(JT.rparen, "Expected ')' to start a subject of a 'with' statement")
        let body = try parseStatement(.other)
        return node(.withStmt, s, a: obj, b: body)
    }

    // MARK: Labels

    /// `break x` / `continue x` with no such label in this function: in a static block a label of the enclosing
    /// function is JSC's "cannot cross static block boundary".
    @inline(never)
    func undeclaredLabel(_ atom: JustAtom, _ what: String) -> JustParseError {
        if inContext(PC.staticBlock) {
            for i in 0..<fn.labelBase where JustAtom(truncatingIfNeeded: labels[i]) == atom {
                return fail("'\(what)' cannot cross static block boundary.")
            }
        }
        return fail("Cannot use the undeclared label '\(lx.text(token))'.")
    }

    /// `name :` where the current token is the name (a keyword usable as an identifier, found by `peek`).
    func parseLabeled(_ ctx: StmtContext, _ outer: Int) throws(JustParseError) -> NodeID {
        let t = token
        if t.type == JT.kYield && strict { throw fail("Cannot use 'yield' as a label in strict mode.") }
        if t.type == JT.kYield && inContext(PC.generator) { throw fail("Cannot use 'yield' as a label in a generator function.") }
        if t.type == JT.kAwait && inContext(PC.staticBlock) { throw fail("Cannot use 'await' as a label in a static block.") }
        if t.type == JT.kAwait && inContext(PC.awaitReserved) {
            throw fail(inContext(PC.module) ? "Cannot use 'await' as a label in a module." : "Cannot use 'await' as a label in an async function.")
        }
        if strict && JT.isStrictReserved(t.type) { throw lx.unexpected(t) }
        let id = identifierNode()
        try next()
        return try parseLabeledAfter(id, ctx, outer)
    }

    /// The label `id` was parsed; the current token is `:`. `outer` = the start of the label chain this label
    /// continues (-1: it starts one).
    func parseLabeledAfter(_ id: NodeID, _ ctx: StmtContext, _ outer: Int) throws(JustParseError) -> NodeID {
        let s = ast[id].start
        let atom = JustAtom(bitPattern: ast[id].a)
        try next()
        if findLabel(atom) >= 0 { throw failToken("Attempted to redeclare the label '\(text(id))'.") }
        let chain = labels.count
        labels.append(UInt64(atom))
        labelChainStart = outer >= 0 ? outer : chain
        let body = try parseStatement(ctx == .list ? .list : .other)
        labels.truncate(to: chain)
        labelChainStart = -1
        return node(.labeled, s, a: Int32(bitPattern: atom), b: body)
    }
}
