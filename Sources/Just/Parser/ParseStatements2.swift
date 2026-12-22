// ParseStatements2.swift — PARSE-03: if, while, do-while and the four for forms (JeffJSParser parseIfStatement …
// parseForStatement 2507–3167: one head parser instead of its four replayed paths). JSC texts.

nonisolated extension JustParser {

    func parseIf() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        try expect(JT.lparen, "Expected '(' to start an 'if' condition")
        let test = try parseExpression()
        try expect(JT.rparen, "Expected ')' to end an 'if' condition")
        let cons = try parseStatement(.ifBody)
        var alt: NodeID = 0
        if try eat(JT.kElse) { alt = try parseStatement(.ifBody) }
        return node(.ifStmt, s, a: test, b: cons, c: alt)
    }

    func parseWhile(_ chain: Int) throws(JustParseError) -> NodeID {
        let s = start
        try next()
        try expect(JT.lparen, "Expected '(' to start a while loop condition")
        if tok == JT.rparen { throw fail("Must provide an expression as a while loop condition.") }
        let test = try parseExpression()
        try expect(JT.rparen, "Expected ')' to end a while loop condition")
        let body = try parseLoopBody(chain)
        return node(.whileStmt, s, a: test, b: body)
    }

    func parseDoWhile(_ chain: Int) throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let body = try parseLoopBody(chain)
        try expect(JT.kWhile, "Expected 'while' to end a do-while loop")
        try expect(JT.lparen, "Expected '(' to start a do-while loop condition")
        if tok == JT.rparen { throw fail("Must provide an expression as a do-while loop condition.") }
        let test = try parseExpression()
        try expect(JT.rparen, "Expected ')' to end a do-while loop condition")
        _ = try eat(JT.semicolon)            // ASI after `do … while (…)` needs no line break
        return node(.doWhile, s, a: body, b: test)
    }

    /// A loop body: one more breakable/loop level; the label chain in front of the loop targets it.
    @inline(__always)
    func parseLoopBody(_ chain: Int) throws(JustParseError) -> NodeID {
        if chain >= 0 { markLoopLabels(from: chain) }
        fn.breakDepth += 1; fn.loopDepth += 1
        defer { fn.breakDepth -= 1; fn.loopDepth -= 1 }
        return try parseStatement(.other)
    }

    // MARK: for

    /// `for (init; test; update)`, `for (x in o)`, `for (x of it)`, `for await (x of it)`.
    func parseFor(_ chain: Int) throws(JustParseError) -> NodeID {
        let s = start
        try next()
        var isAwait = false
        if tok == JT.kAwait {
            if !inContext(PC.async) || inContext(PC.params) {
                throw fail("for-await-of can only be used in an async function or async generator.")
            }
            isAwait = true
            try next()
        }
        try expect(JT.lparen, "Expected '(' to start a for-loop header")
        let savedIn = allowIn
        allowIn = false
        var initNode: NodeID = 0
        var headCover: NodeID = 0
        var declKind: VarKind? = nil
        var declCount: Int32 = 0
        let initStart = start
        let t = tok
        if t == JT.kVar || t == JT.kConst || t == JT.kLet {
            // JSC: `let` always starts a declaration in a for head (`for (let in x)` is an error).
            let kind: VarKind = t == JT.kVar ? .var : t == JT.kLet ? .let : .const
            declKind = kind
            try next()
            let list = try parseDeclarators(kind, inFor: true)
            declCount = list.count
            initNode = node(.varDecl, initStart, op: kind.rawValue, a: list.start, b: list.count)
        } else if t != JT.semicolon {
            coverInitProperty = 0
            coverDefer = true                         // `for ({a = 1} of …)`: the head may become a pattern
            initNode = try parseExpression()
            coverDefer = false
            headCover = coverInitProperty
            coverInitProperty = 0
        }
        allowIn = savedIn
        let isOf = isContextual(atoms.of)
        if tok == JT.kIn || isOf {
            if isAwait && !isOf { throw unexpected("Expected 'of' in for-await syntax") }
            if let kind = declKind {
                if declCount != 1 { throw failToken("can only declare a single variable in an enumeration.") }
                let decl = NodeID(ast.lists[Int(ast[initNode].a)])
                let d = ast[decl]
                if d.b != 0 {
                    let isPattern = ast.kind(NodeID(d.a)) != .identifier
                    if isOf || strict || kind != .var || isPattern {
                        throw fail("Cannot assign to the loop variable inside a for-\(isOf ? "of" : "in") loop header.")
                    }
                }
            } else {
                if isOf && !isAwait && ast.kind(initNode) == .identifier && ast[initNode].flags & NF.parenthesized == 0 &&
                    ast[initNode].a == Int32(bitPattern: atoms.async_) && ast[initNode].flags & NF.escaped == 0 {
                    throw unexpected()                        // `for (async of …`: ambiguous with an async arrow
                }
                let k = ast.kind(initNode)
                if headCover != 0 && !((k == .objectLit || k == .arrayLit) && ast[initNode].flags & NF.parenthesized == 0) {
                    coverInitProperty = headCover; try reportCover(mayDefer: false)
                }
                coverInitProperty = headCover
                initNode = try toForInOfTarget(initNode)
                coverInitProperty = 0
                headCover = 0
            }
            try next()
            let right = isOf ? try parseAssignment() : try parseExpression()
            try expect(JT.rparen, isOf ? "Expected ')' to end a for-of header" : "Expected ')' to end a for-in header")
            let body = try parseLoopBody(chain)
            return node(isOf ? .forOf : .forIn, s, flags: isAwait ? NF.await : 0, a: initNode, b: right, c: body)
        }
        if headCover != 0 { coverInitProperty = headCover; try reportCover(mayDefer: false) }
        if isAwait { throw unexpected("Unexpected a ';' in for-await-of header") }
        if tok != JT.semicolon { throw unexpected("Expected either 'in' or 'of' in enumeration syntax") }
        try next()
        var test: NodeID = 0, update: NodeID = 0
        if tok != JT.semicolon { test = try parseExpression() }
        try expect(JT.semicolon, "Expected a ';' after the for loop condition expression")
        if tok != JT.rparen { update = try parseExpression() }
        try expect(JT.rparen, "Expected ')' to end a for-loop header")
        let body = try parseLoopBody(chain)
        return node(.forStmt, s, a: initNode, b: test, c: update, d: body)
    }

    /// The expression head of a for-in/of (the current token is `in` / `of`): an assignment target. Array /
    /// object literals become patterns; identifiers and member expressions stay; a call is allowed in sloppy
    /// code (a runtime ReferenceError, Annex B).
    func toForInOfTarget(_ e: NodeID) throws(JustParseError) -> NodeID {
        let n = ast[e]
        let paren = n.flags & NF.parenthesized != 0
        switch n.kind {
        case .arrayLit, .objectLit:
            if paren { throw fail("Left side of assignment is not a reference.", at: Int(n.start)) }
            return try toAssignmentPattern(e, forHead: true)
        case .assign where ast.kind(NodeID(n.a)) == .arrayPattern || ast.kind(NodeID(n.a)) == .objectPattern:
            throw fail("Left side of assignment is not a reference.", at: Int(n.start))   // `for ([a] = 1 of x)`
        case .identifier, .member, .index:
            return e                                  // JSC: no strict `eval` / `arguments` check here
        case .call:
            if strict { throw fail("Left side of assignment is not a reference.", at: Int(n.start)) }
            return e
        case .numberLit, .stringLit, .bigintLit, .nullLit, .boolLit, .thisExpr, .regexpLit, .templateLit,
             .newExpr, .taggedTemplate, .function, .classNode, .superCall, .importCall, .newTarget, .importMeta,
             .optionalChain:
            throw fail("Left side of assignment is not a reference.", at: Int(n.start))
        default:
            if paren { throw fail("Left side of assignment is not a reference.", at: Int(n.start)) }
            throw failToken("Expected a reference on the left hand side of an enumeration statement.")
        }
    }

    // MARK: Labels

    /// Mark the labels `labels[from...]` as loop labels (they are the label chain directly in front of a loop).
    func markLoopLabels(from: Int) {
        var i = from
        while i < labels.count { labels[i] = labels[i] | (1 << 32); i += 1 }
    }

    /// The label entry index for `atom` visible in this function, or -1.
    func findLabel(_ atom: JustAtom) -> Int {
        var i = labels.count - 1
        while i >= fn.labelBase {
            if JustAtom(truncatingIfNeeded: labels[i]) == atom { return i }
            i -= 1
        }
        return -1
    }
}
