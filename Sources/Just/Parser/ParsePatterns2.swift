// ParsePatterns2.swift — PARSE-07: assignment patterns. A cover-grammar `arrayLit` / `objectLit` that turned out to
// be an assignment target (`[a, b] = x`, `for ({a} of y)`) is rewritten in place (same NodeID, kind changed) into
// `arrayPattern` / `objectPattern` / `patternProp` / `assignPattern` / `rest`. JSC's texts differ by site:
// the outermost literal gets the pattern parser's token errors, nested literals just "Invalid destructuring
// assignment target.", and for-in/of heads always "Left side of assignment is not a reference.".

/// How a literal is being reinterpreted (picks the error text).
nonisolated enum PatMode: UInt8 { case top, nested, forHead, binding }
/// Where a target sits inside its literal (picks the "Expected …" suffix of a token error).
nonisolated enum PatSite: UInt8 { case element, restElement, property, restProperty }

nonisolated extension JustParser {
    /// Reinterpret an `arrayLit` / `objectLit` assignment target (`[a, b] = x`, `for ([a] of y)`) as an
    /// `arrayPattern` / `objectPattern` in place (same NodeID; nested literals too) and clear `coverInitProperty`.
    /// `forHead`: a for-in/of head (every failure is "Left side of assignment is not a reference.").
    func toAssignmentPattern(_ id: NodeID, forHead: Bool = false) throws(JustParseError) -> NodeID {
        do throws(JustParseError) {
            try convertLiteral(id, forHead ? .forHead : .top)
        } catch {
            // JSC reports a pending CoverInitializedName / duplicate `__proto__` before any pattern error.
            if coverInitProperty != 0 { try reportPendingCover() }
            throw error
        }
        // One that stayed in an ordinary sub-expression (`[{a = 1}.x] = y`) is still an error.
        if coverInitProperty != 0 && ast.kind(coverInitProperty) == .property { try reportPendingCover() }
        coverInitProperty = 0                    // converted ones (CoverInitializedName, `__proto__` record) are dropped
        return id
    }

    /// The pending cover record: `{a = 1}` (c != 0), or PARSE-05's duplicate `__proto__` (c == 0).
    func reportPendingCover() throws(JustParseError) {
        let prop = coverInitProperty
        if ast[prop].c == 0 { throw fail("Attempted to redefine __proto__ property.", at: Int(ast[NodeID(ast[prop].a)].start)) }
        try reportCover(mayDefer: false)
    }

    func convertLiteral(_ id: NodeID, _ mode: PatMode) throws(JustParseError) {
        try checkStack()
        var n = ast[id]
        let base = Int(n.a), count = Int(n.b)
        if n.kind == .arrayLit {
            for i in 0..<count {
                let x = ast.lists[base + i]
                if x == 0 { continue }
                var xn = ast[x]
                if xn.kind == .spread {
                    let arg = NodeID(xn.a)
                    if tokenAfter(arg).type == JT.comma {                     // not last, or a trailing comma
                        throw restNotLast(arg, mode, suffix(.restElement))
                    }
                    xn.a = try convertTarget(arg, .restElement, mode)
                    xn.kind = .rest
                    ast[x] = xn
                } else {
                    ast.lists[base + i] = try convertTarget(x, .element, mode)
                }
            }
            n.kind = .arrayPattern
        } else {
            for i in 0..<count {
                let x = ast.lists[base + i]
                var p = ast[x]
                if p.kind == .spread {
                    let arg = NodeID(p.a)
                    if tokenAfter(arg).type == JT.comma {
                        throw restNotLast(arg, mode, suffix(.restProperty, mode))
                    }
                    let ak = ast.kind(arg)
                    if ak == .arrayLit || ak == .objectLit {
                        if mode == .binding { throw unexpected(tokenAt(Int(ast[arg].start)), "Expected a binding element") }
                        throw invalid(Int(ast[arg].start), mode)
                    }
                    p.a = try convertTarget(arg, .restProperty, mode)
                    p.kind = .rest
                    ast[x] = p
                    continue
                }
                switch PropKind(rawValue: p.op) ?? .initField {
                case .initField:
                    p.b = try convertTarget(NodeID(p.b), .property, mode)
                case .shorthand:
                    let ident = NodeID(p.b)
                    try patternIdentifier(ident, mode)
                    if p.c != 0 { p.b = ast.add(.assignPattern, start: p.start, end: p.end, a: ident, b: p.c) }
                    p.flags |= NF.shorthand
                    p.c = 0
                default:
                    throw methodError(p, mode)
                }
                p.kind = .patternProp
                p.op = 0
                ast[x] = p
            }
            n.kind = .objectPattern
        }
        ast[id] = n
    }

    /// An element / property value / rest argument `e` as an assignment target. Returns the node to store.
    func convertTarget(_ e: NodeID, _ site: PatSite, _ mode: PatMode) throws(JustParseError) -> NodeID {
        var n = ast[e]
        if n.flags & NF.parenthesized != 0 {
            if mode == .binding { throw parenError(e) }
            if n.kind == .identifier { try patternIdentifier(e, mode); return e }
            if n.kind == .member || n.kind == .index { return e }
            throw invalid(Int(n.start), mode)
        }
        switch n.kind {
        case .identifier:
            try patternIdentifier(e, mode)
            return e
        case .member, .index:
            if mode == .binding { throw bindingTargetError(e, site) }
            return e
        case .arrayLit, .objectLit:
            try convertLiteral(e, mode == .top ? .nested : mode)
            return e
        case .assign where n.op == AssignOp.assign.rawValue && (site == .element || site == .property):
            // `[a = 1]`, `{a: b = 1}`: the target was checked (and a literal target converted) by parseAssignment;
            // a call target is Annex B for plain assignment but not for patterns.
            let target = NodeID(n.a)
            switch ast.kind(target) {
            case .identifier: break
            case .member, .index: if mode == .binding { throw bindingTargetError(target, site) }
            case .arrayPattern, .objectPattern: if mode == .binding { try validateBinding(target) }
            default: throw mode == .binding ? bindingTargetError(target, site) : invalid(Int(ast[target].start), mode)
            }
            n.kind = .assignPattern
            n.op = 0
            ast[e] = n
            return e
        default:
            throw targetError(e, site, mode)
        }
    }

    /// `e` is not a target. JSC parses a MemberExpression first, so a trailing operator is the unexpected token
    /// (`[a + 1]`, `{a: b ? c : d}`); an unassignable leading expression is just "Invalid destructuring assignment
    /// target."; a prefix operator or `yield` is an unexpected token on its own.
    func targetError(_ e: NodeID, _ site: PatSite, _ mode: PatMode) -> JustParseError {
        if mode == .binding { return bindingTargetError(e, site) }
        if mode != .top { return invalid(Int(ast[e].start), mode) }
        if ast[e].kind == .function && ast[e].op == FuncSyntax.arrow.rawValue { return arrowError(e, site) }
        var leaf = e
        var tail = false
        descend: while true {
            let m = ast[leaf]
            if leaf != e && m.flags & NF.parenthesized != 0 { break }
            switch m.kind {
            case .binary, .logical, .conditional, .assign:
                leaf = NodeID(m.a); tail = true
            case .update where m.op == UpdateOp.postInc.rawValue || m.op == UpdateOp.postDec.rawValue:
                leaf = NodeID(m.a); tail = true
            default: break descend
            }
        }
        let m = ast[leaf]
        switch m.kind {
        case .unary, .update, .yieldExpr: return lx.unexpected(tokenAt(Int(m.start)))
        case .identifier, .member, .index:
            if !tail { break }
            return unexpected(tokenAfter(leaf), suffix(site, mode))
        default: break
        }
        return invalid(Int(m.start), mode)
    }

    /// An arrow function in a target position: the pattern parser stops at its `=>` (at the `(` after `async`).
    func arrowError(_ e: NodeID, _ site: PatSite) -> JustParseError {
        let t1 = tokenAt(Int(ast[e].start))
        var arrow = t1
        var depth = 0
        while arrow.type != JT.eof && arrow.type != 0 {
            if arrow.type == JT.lparen || arrow.type == JT.lbracket || arrow.type == JT.lbrace { depth += 1 }
            else if arrow.type == JT.rparen || arrow.type == JT.rbracket || arrow.type == JT.rbrace { depth -= 1 }
            else if arrow.type == JT.arrow && depth <= 0 { break }
            arrow = tokenAt(Int(arrow.end))
        }
        let t2 = tokenAt(Int(t1.end))
        let isAsync = t1.type == JT.ident && t1.atom == atoms.async_ && t1.flags & JTF.escaped == 0 && t2.type != JT.arrow
        if site == .property || site == .restProperty {
            return unexpected(isAsync ? t2 : arrow, "Expected either a closing '}' or an ',' after a property destructuring pattern")
        }
        return unexpected(arrow, isAsync ? nil : "Cannot parse base expression")
    }

    @inline(never)
    func suffix(_ site: PatSite, _ mode: PatMode = .top) -> String {
        if mode == .binding && site == .property { return "Expected either a closing '}' or an ',' after a property destructuring pattern" }
        if mode == .binding && site == .restProperty { return "Expected a closing '}' following a rest element destructuring pattern" }
        switch site {
        case .element: return "Expected either a closing ']' or a ',' following an element destructuring pattern"
        case .restElement: return "Expected a closing ']' following a rest element destructuring pattern"
        default: return "Cannot parse assignment pattern"
        }
    }

    /// The rest element `arg` is followed by `,` (not last, or a trailing comma).
    func restNotLast(_ arg: NodeID, _ mode: PatMode, _ message: String) -> JustParseError {
        if mode == .nested || mode == .forHead { return invalid(Int(ast[arg].start), mode) }
        return unexpected(tokenAfter(arg), message)
    }

    /// A method / accessor / generator in an object literal that is an assignment target: JSC stops at the token
    /// after the property's first token (`get a`, `async a`), at `*`, or at the `(` after the key.
    func methodError(_ p: ASTNode, _ mode: PatMode) -> JustParseError {
        if mode == .nested || mode == .forHead { return invalid(Int(p.start), mode) }
        let t1 = tokenAt(Int(p.start))
        var t = t1
        if t1.type != JT.star {
            let t2 = tokenAt(Int(t1.end))
            let prefixed = p.op == PropKind.getter.rawValue || p.op == PropKind.setter.rawValue ||
                (t1.type == JT.ident && t1.atom == atoms.async_ && t2.type != JT.lparen)
            if prefixed || p.flags & NF.computed == 0 { t = t2 }
            else {
                t = tokenAt(Int(ast[NodeID(p.a)].end))
                while t.type == JT.rbracket || t.type == JT.rparen { t = tokenAt(Int(t.end)) }
            }
        }
        return unexpected(t, suffix(.property, mode))
    }

    /// A plain identifier target: strict code may not assign `eval` / `arguments`.
    func patternIdentifier(_ e: NodeID, _ mode: PatMode) throws(JustParseError) {
        if !strict { return }
        let a = JustAtom(bitPattern: ast[e].a)
        if a != atoms.eval && a != atoms.arguments { return }
        if mode == .forHead { throw invalid(Int(ast[e].start), mode) }
        if mode == .binding {
            throw fail("Cannot destructure to a parameter name '\(a == atoms.eval ? "eval" : "arguments")' in strict mode.",
                       at: Int(ast[e].start))
        }
        try checkStrictModifiable(e)
    }

    @inline(never)
    func invalid(_ at: Int, _ mode: PatMode) -> JustParseError {
        fail(mode == .forHead ? "Left side of assignment is not a reference." : "Invalid destructuring assignment target.", at: at)
    }

    // MARK: Token lookup at a source offset

    /// The token that starts at or after byte `off` (type 0 if the scan fails). The lexer state is untouched.
    func tokenAt(_ off: Int) -> JustToken {
        let s = lx.save()
        defer { lx.restore(s) }
        lx.pos = off
        lx.syncNext()
        do throws(JustParseError) { try lx.next() } catch { return JustToken() }
        return lx.token
    }

    /// The first token after expression `e` (past the `)` of a parenthesized one).
    func tokenAfter(_ e: NodeID) -> JustToken {
        var t = tokenAt(Int(ast[e].end))
        if ast[e].flags & NF.parenthesized != 0 { while t.type == JT.rparen { t = tokenAt(Int(t.end)) } }
        return t
    }
}
