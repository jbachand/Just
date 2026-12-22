// ParseExpressions.swift — PARSE-04: comma, assignment (incl. arrow / yield entry and the CoverInitializedName
// protocol), conditional, binary operators (precedence climbing: one recursion per precedence step, not per
// operand), unary / await / update and assignment-target validity. Calls, members, optional chains, new, super,
// import, primary: ParseExpressions2.swift. Logic from JeffJSParser 4902–6062 (none of its byte rewinding), texts
// from JavaScriptCore.

nonisolated extension JustParser {

    /// Expression (comma list → `sequence`).
    func parseExpression() throws(JustParseError) -> NodeID {
        let s = start
        let first = try parseAssignment()
        if tok != JT.comma { return first }
        let mark = ast.listMark()
        ast.listPush(first)
        while try eat(JT.comma) { ast.listPush(try parseAssignment()) }
        let l = ast.listEnd(mark)
        return node(.sequence, s, a: l.start, b: l.count)
    }

    /// AssignmentExpression: yield, arrow functions, conditional, assignment.
    func parseAssignment() throws(JustParseError) -> NodeID {
        let mayDefer = coverDefer
        coverDefer = false
        let outerCover = coverInitProperty
        coverInitProperty = 0
        let s = start
        let t = tok
        if t == JT.kYield && inContext(PC.generator) { coverInitProperty = outerCover; return try parseYield() }
        if t == JT.ident && isContextual(atoms.async_) {
            let p = try peek()
            if p.flags & JTF.newlineBefore == 0 && (p.type == JT.ident || (p.type >= JT.kImplements && p.type <= JT.kAwait)) {
                // `async x => …`
                try next()
                let pt = token
                let param = try parseBindingIdentifier(.parameter)
                if tok != JT.arrow { throw unexpected(pt, nil) }
                if newlineBefore { throw unexpected() }             // JSC: "Unexpected token '=>'"
                coverInitProperty = outerCover
                return try parseArrowFunction(start: s, cover: param, isAsync: true)
            }
        }
        let lhs = try parseConditional()
        let ty = tok
        if ty == JT.arrow {
            if let (cover, isAsync) = arrowCover(lhs, s) {
                if newlineBefore { throw unexpected() }
                coverInitProperty = outerCover
                return try parseArrowFunction(start: s, cover: cover, isAsync: isAsync)
            }
        } else if JT.isAssignOp(ty) {
            let op = AssignOp.of(token: ty)!
            let n = ast[lhs]
            var target = lhs
            if op == .assign && (n.kind == .arrayLit || n.kind == .objectLit) && n.flags & NF.parenthesized == 0 {
                target = try toAssignmentPattern(lhs)
                coverInitProperty = 0
            } else {
                try reportCover(mayDefer: false)        // `[{a = 1}] += 1`: JSC reports the CoverInitializedName first
                try checkAssignTarget(lhs, ty)
            }
            try reportCover(mayDefer: false)
            try next()
            let rhs = try parseAssignment()
            coverInitProperty = outerCover
            return node(.assign, s, op: op.rawValue, a: target, b: rhs)
        }
        if coverInitProperty != 0 {
            if !mayDefer { try reportCover(mayDefer: false) }
            if outerCover != 0 { coverInitProperty = outerCover }
        } else {
            coverInitProperty = outerCover
        }
        return lhs
    }

    /// The arrow-parameter cover of `lhs` (which started at `s`), if `lhs` can be one: an unparenthesized
    /// identifier, a parenthesized group (`()` → cover 0), or `async (…)` with no line break before the `(`.
    @inline(__always)
    func arrowCover(_ lhs: NodeID, _ s: UInt32) -> (NodeID, Bool)? {
        let n = ast[lhs]
        if n.flags & NF.parenthesized != 0 {
            return n.kind == .sequence && n.b == 0 ? (0, false) : (lhs, false)
        }
        if n.kind == .identifier { return n.start == s ? (lhs, false) : nil }
        if n.kind == .call && n.flags & NF.asyncArrowCover != 0 && n.start == s { return (lhs, true) }
        return nil
    }

    /// Throw the pending CoverInitializedName error (`({a = 1})` that never became a pattern).
    func reportCover(mayDefer: Bool) throws(JustParseError) {
        let prop = coverInitProperty
        if prop == 0 || mayDefer { return }
        if ast[prop].c == 0 {   // a duplicate `__proto__: v` (PARSE-05 records the second property the same way)
            throw lx.error("Attempted to redefine __proto__ property.", at: Int(ast[NodeID(ast[prop].a)].start))
        }
        let key = NodeID(ast[prop].a)
        var p = Int(ast[key].end)
        while p < lx.count && lx.src[p] != 0x3D { p += 1 }
        throw lx.error("Unexpected token '='. Expected a ':' following the property name '\(text(key))'.", at: p)
    }

    /// `yield`, `yield expr`, `yield* expr` (the current token is `yield` in a generator).
    func parseYield() throws(JustParseError) -> NodeID {
        let s = start
        if inContext(PC.params) { throw unexpected("Cannot use yield expression within parameters") }
        try next()
        if tok == JT.star && !newlineBefore {
            try next()
            let arg = try parseAssignment()
            return node(.yieldExpr, s, flags: NF.delegate, a: arg)
        }
        var arg: NodeID = 0
        if !newlineBefore {
            switch tok {
            case JT.rparen, JT.rbracket, JT.rbrace, JT.comma, JT.semicolon, JT.colon, JT.eof, JT.kIn, JT.question,
                 JT.arrow:
                break
            default:
                if tok == JT.template && token.has(JTF.templateContinuation) { break }
                if isExpressionStart { arg = try parseAssignment() }
            }
        }
        return node(.yieldExpr, s, a: arg)
    }

    // MARK: Conditional and binary

    func parseConditional() throws(JustParseError) -> NodeID {
        let s = start
        let test = try parseBinary(0)
        if tok != JT.question { return test }
        try next()
        let savedIn = allowIn
        allowIn = true
        let cons = try parseAssignment()
        allowIn = savedIn
        try expect(JT.colon, "Expected ':' in ternary operator")
        let alt = try parseAssignment()
        return node(.conditional, s, a: test, b: cons, c: alt)
    }

    /// Binding power of a binary operator token (0 = not a binary operator here).
    @inline(__always)
    func binaryPrecedence(_ t: Int) -> Int {
        switch t {
        case JT.nullish: return 1
        case JT.lor: return 2
        case JT.land: return 3
        case JT.pipe: return 4
        case JT.caret: return 5
        case JT.amp: return 6
        case JT.eq, JT.neq, JT.strictEq, JT.strictNeq: return 7
        case JT.lt, JT.gt, JT.le, JT.ge, JT.kInstanceof: return 8
        case JT.kIn: return allowIn ? 8 : 0
        case JT.shl, JT.sar, JT.shr: return 9
        case JT.plus, JT.minus: return 10
        case JT.star, JT.slash, JT.percent: return 11
        case JT.pow: return 12
        default: return 0
        }
    }

    /// Operators binding tighter than `minPrec` (left-associative; `**` right-associative).
    func parseBinary(_ minPrec: Int) throws(JustParseError) -> NodeID {
        let s = start
        var left: NodeID
        if tok == JT.privateName {
            // `#x in o` (ergonomic brand check): only as the left operand of a relational `in`.
            left = ast.add(.privateName, start: token.start, end: token.end, a: Int32(bitPattern: token.atom))
            try next()
            if tok != JT.kIn || !allowIn || minPrec >= 8 { throw bareprivateName(left) }
        } else {
            left = try parseUnary()
        }
        while true {
            let t = tok
            let p = binaryPrecedence(t)
            if p <= minPrec { break }
            if t == JT.pow {
                let l = ast[left]
                if l.kind == .unary && l.flags & NF.parenthesized == 0 {
                    throw unexpected("Ambiguous unary expression in the left hand side of the exponentiation expression; parentheses must be used to disambiguate the expression")
                }
            }
            if t == JT.nullish || ((t == JT.lor || t == JT.land) && minPrec == 1) {
                if t != JT.nullish || isUnparenthesizedAndOr(left) {
                    throw unexpected("Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate")
                }
            } else if (t == JT.lor || t == JT.land) && isUnparenthesizedNullish(left) {
                throw unexpected("Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate")
            }
            try next()
            let right = try parseBinary(t == JT.pow ? p - 1 : p)
            switch t {
            case JT.land: left = node(.logical, s, op: LogicalOp.and.rawValue, a: left, b: right)
            case JT.lor: left = node(.logical, s, op: LogicalOp.or.rawValue, a: left, b: right)
            case JT.nullish: left = node(.logical, s, op: LogicalOp.nullish.rawValue, a: left, b: right)
            default: left = node(.binary, s, op: BinOp.of(token: t)!.rawValue, a: left, b: right)
            }
        }
        return left
    }

    @inline(__always) func isUnparenthesizedAndOr(_ id: NodeID) -> Bool {
        let n = ast[id]
        return n.kind == .logical && n.flags & NF.parenthesized == 0 && n.op != LogicalOp.nullish.rawValue
    }
    @inline(__always) func isUnparenthesizedNullish(_ id: NodeID) -> Bool {
        let n = ast[id]
        return n.kind == .logical && n.flags & NF.parenthesized == 0 && n.op == LogicalOp.nullish.rawValue
    }

    @inline(never) func bareprivateName(_ id: NodeID) -> JustParseError {
        fail("Bare private name can only be used as the left-hand side of an `in` expression.", at: Int(ast[id].start))
    }

    // MARK: Unary and update

    func parseUnary() throws(JustParseError) -> NodeID {
        try checkStack()
        let s = start
        let t = tok
        var op: UnOp
        switch t {
        case JT.bang: op = .not
        case JT.tilde: op = .bitNot
        case JT.plus: op = .plus
        case JT.minus: op = .neg
        case JT.kTypeof: op = .typeof
        case JT.kVoid: op = .void
        case JT.kDelete: op = .delete
        case JT.inc, JT.dec:
            try next()
            switch tok {
            case JT.bang, JT.tilde, JT.plus, JT.minus, JT.kTypeof, JT.kVoid, JT.kDelete, JT.inc, JT.dec, JT.kAwait:
                if tok != JT.kAwait || inContext(PC.async) {
                    throw fail("The prefix-\(t == JT.inc ? "increment" : "decrement") operator requires a reference expression.")
                }
            default: break
            }
            let operand = try parseLeftHandSide()
            try checkUpdateTarget(operand, prefix: true, t)
            if (tok == JT.inc || tok == JT.dec) && !newlineBefore {
                throw fail("The \(t == JT.inc ? "increment" : "decrement") operator requires a reference expression.")
            }
            return node(.update, s, op: (t == JT.inc ? UpdateOp.preInc : .preDec).rawValue, a: operand)
        case JT.kAwait:
            if inContext(PC.async) && !inContext(PC.staticBlock) {
                if inContext(PC.params) { throw fail("Cannot use 'await' within a parameter default expression.") }
                try next()
                if tok == JT.arrow {                                // `await => …` (PARSE-06 arrow parameter rule)
                    throw fail(inContext(PC.module) && !inContext(PC.function) ? "Cannot use 'await' as a parameter name in a module."
                               : "Cannot use 'await' as a parameter name in an async function.", at: Int(s))
                }
                let operand = try parseUnary()
                return node(.awaitExpr, s, a: operand)
            }
            return try parsePostfix()
        default:
            return try parsePostfix()
        }
        try next()
        let operand = try parseUnary()
        if op == .delete { try checkDelete(operand) }
        return node(.unary, s, op: op.rawValue, a: operand)
    }

    /// Strict `delete identifier` and `delete x.#p` are early errors.
    func checkDelete(_ operand: NodeID) throws(JustParseError) {
        let n = ast[operand]
        if n.kind == .identifier && strict {
            throw fail("Cannot delete unqualified property '\(text(operand))' in strict mode.", at: Int(n.start))
        }
        var m = n
        if m.kind == .optionalChain { m = ast[NodeID(m.a)] }
        if m.kind == .member && ast.kind(NodeID(m.b)) == .privateName {
            throw fail("Cannot delete private field \(text(NodeID(m.b))).", at: Int(n.start))
        }
    }

    /// LeftHandSideExpression, then a postfix `++` / `--` on the same line.
    func parsePostfix() throws(JustParseError) -> NodeID {
        let s = start
        let e = try parseLeftHandSide()
        let t = tok
        if (t == JT.inc || t == JT.dec) && !newlineBefore {
            try checkUpdateTarget(e, prefix: false, t)
            try next()
            return node(.update, s, op: (t == JT.inc ? UpdateOp.postInc : .postDec).rawValue, a: e)
        }
        return e
    }

    // MARK: Assignment targets

    /// `++x` / `x--` operand: an identifier (not strict `eval` / `arguments`), a member access, or (sloppy) a call.
    func checkUpdateTarget(_ e: NodeID, prefix: Bool, _ t: Int) throws(JustParseError) {
        let n = ast[e]
        switch n.kind {
        case .identifier: try checkStrictModifiable(e)
        case .member, .index: return
        case .newTarget, .importMeta:
            throw fail("\(n.kind == .newTarget ? "new.target" : "import.meta") can't \(prefix ? "come after a prefix" : "come before a postfix") operator.",
                       at: Int(n.start))
        case .call: if !strict { return }
            fallthrough
        default:
            throw fail("\(prefix ? "Prefix" : "Postfix") \(t == JT.inc ? "++" : "--") operator applied to value that is not a reference.",
                       at: Int(n.start))
        }
    }

    /// The target of `=` (not a literal pattern) or a compound assignment.
    func checkAssignTarget(_ e: NodeID, _ opToken: Int) throws(JustParseError) {
        let n = ast[e]
        switch n.kind {
        case .identifier: try checkStrictModifiable(e); return
        case .member, .index: return
        case .call: if !strict && !(opToken >= JT.landAssign && opToken <= JT.nullishAssign) { return }   // Annex B; never for `&&= ||= ??=`
        case .newTarget, .importMeta:
            throw fail("\(n.kind == .newTarget ? "new.target" : "import.meta") can't be the left hand side of an assignment expression.",
                       at: Int(n.start))
        case .binary, .logical, .unary, .update, .awaitExpr:
            if n.flags & NF.parenthesized == 0 {
                throw fail("Left hand side of operator '\(JT.spelling(opToken))' must be a reference.", at: Int(n.start))
            }
        default: break
        }
        throw fail("Left side of assignment is not a reference.", at: Int(n.start))
    }

    /// Strict code may not assign `eval` / `arguments`.
    @inline(__always)
    func checkStrictModifiable(_ id: NodeID) throws(JustParseError) {
        if !strict { return }
        let a = JustAtom(bitPattern: ast[id].a)
        if a == atoms.eval || a == atoms.arguments {
            throw fail("Cannot modify '\(a == atoms.eval ? "eval" : "arguments")' in strict mode.", at: Int(ast[id].start))
        }
    }

    /// A simple assignment target (identifier or member access): for PARSE-07's pattern leaves.
    func checkSimpleTarget(_ e: NodeID) throws(JustParseError) { try checkAssignTarget(e, JT.assign) }
}
