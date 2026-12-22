// ParsePatterns3.swift — PARSE-07: arrow-parameter covers as binding patterns (`toBindingPattern`, for PARSE-06's
// `parseArrowFunction`) and the binding-site texts: JSC re-parses arrow parameters as binding patterns, so every
// failure, at any depth, is the pattern parser's token error.

nonisolated extension JustParser {
    /// An arrow-parameter cover item (`a`, `a = 1`, `[a]`, `{a} = x`, `...[a]` as a `spread`) as a parameter
    /// pattern, in place. The current token is the `=>`; failures are JSC's binding-pattern texts. `grouped`: `id`
    /// is the sole expression of the arrow's `( … )` group, so its parenthesized flag is the group's own (an
    /// explicit `((a)) =>` is indistinguishable here: the caller rejects it).
    func toBindingPattern(_ id: NodeID, grouped: Bool = false) throws(JustParseError) -> NodeID {
        if grouped { ast.nodes.base[Int(id)].flags &= ~NF.parenthesized }
        let n = ast[id]
        if n.kind == .spread {
            let arg = NodeID(n.a)
            var r = n
            r.a = try toBindingPattern(arg)
            r.kind = .rest
            ast[id] = r
            return id
        }
        if n.flags & NF.parenthesized != 0 { throw parenError(id) }
        switch n.kind {
        case .identifier, .arrayLit, .objectLit, .assign:
            let r = try convertTarget(id, .element, .binding)
            if coverInitProperty != 0 && ast.kind(coverInitProperty) == .property { try reportPendingCover() }
            coverInitProperty = 0
            return r
        case .thisExpr, .nullLit, .boolLit:
            throw fail("Cannot use the keyword '\(text(id))' as a parameter name.", at: Int(n.start))
        case .numberLit, .stringLit, .bigintLit, .templateLit, .regexpLit:
            throw unexpected(tokenAt(Int(n.start)), "Expected a parameter pattern or a ')' in parameter list")
        default:
            throw unexpected()                                   // `(a.b) =>`, `(a + 1) =>`: JSC stops at the `=>`
        }
    }

    /// `(` where a binding name was expected (`([(a)]) =>`): the paren before `e`.
    func parenError(_ e: NodeID) -> JustParseError {
        var p = Int(ast[e].start) - 1
        while p > 0 && lx.src[p] != 0x28 { p -= 1 }
        return unexpected(tokenAt(p), "Expected a parameter pattern or a ')' in parameter list")
    }

    /// `e` cannot be a binding target. The offending token is the one after the leading identifier (`.` in
    /// `a.b`, `+` in `a + 1`, `(` in `a()`), or the first token of a literal / keyword.
    func bindingTargetError(_ e: NodeID, _ site: PatSite) -> JustParseError {
        if ast[e].flags & NF.parenthesized != 0 { return parenError(e) }
        var leaf = e
        var tail = false
        descend: while true {
            let m = ast[leaf]
            if leaf != e && m.flags & NF.parenthesized != 0 { break }
            switch m.kind {
            case .binary, .logical, .conditional, .assign, .member, .index, .call, .taggedTemplate:
                leaf = NodeID(m.a); tail = true
            case .update where m.op == UpdateOp.postInc.rawValue || m.op == UpdateOp.postDec.rawValue:
                leaf = NodeID(m.a); tail = true
            default: break descend
            }
        }
        let m = ast[leaf]
        switch m.kind {
        case .identifier where tail && m.flags & NF.parenthesized == 0:
            return unexpected(tokenAfter(leaf), suffix(site, .binding))
        case .thisExpr, .nullLit, .boolLit:
            return fail("Cannot use the keyword '\(text(leaf))' as a parameter name.", at: Int(m.start))
        default:
            return unexpected(tokenAt(Int(m.start)), "Expected a parameter pattern or a ')' in parameter list")
        }
    }

    /// A pattern already converted for assignment (`[b.c] = []` inside an arrow's parameters) must be a binding
    /// pattern: no member targets.
    func validateBinding(_ id: NodeID) throws(JustParseError) {
        let n = ast[id]
        switch n.kind {
        case .arrayPattern, .objectPattern:
            for x in Array(ast.items(ASTList(start: n.a, count: n.b))) where x != 0 { try validateBinding(x) }
        case .patternProp, .rest: try validateBinding(NodeID(n.kind == .rest ? n.a : n.b))
        case .assignPattern: try validateBinding(NodeID(n.a))
        case .member, .index: throw bindingTargetError(id, .element)
        default: break
        }
    }
}
