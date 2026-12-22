// ParseParams.swift — PARSE-06: FormalParameters (defaults, rest, binding patterns through PARSE-07's
// `parseBindingPattern`), getter / setter arity and the bound-name walk shared with arrows (ParseArrows.swift).
// Duplicate parameters, "use strict" with non-simple parameters and the retroactive strict-mode name rules are
// PARSE-10's early errors (EarlyErrors.swift); this file only records `FF.duplicateParams` /
// `FF.useStrictDirective` / `FF.simpleParams` for it.

/// What the parameter list looked like (filled by `parseFormalParameters` / the arrow cover conversion).
nonisolated struct JustParamInfo {
    var simple = true
    /// ExpectedArgumentCount: parameters before the first default or rest.
    var length = 0
    var counting = true
    /// FF bits for the record: `simpleParams`, `hasParamExpressions`, `duplicateParams`.
    var ff: UInt32 = FF.simpleParams
    mutating func nonSimple() { simple = false; ff &= ~FF.simpleParams }
}

/// Who owns a parameter list (duplicate texts differ).
nonisolated enum JustParamOwner: UInt8 { case function = 0, arrow, method, setter }

/// State of one bound-name walk over parameters.
nonisolated struct JustBoundWalk {
    var names = JustPodVec<JustAtom>(capacity: 8)
    var dup: JustAtom = 0               // first duplicated name
    var dupAt: UInt32 = 0
    var evalAt: Int = -1                // first `eval` / `arguments` leaf
    var evalAtom: JustAtom = 0
    var expressions = false             // a default or a computed key somewhere
    var bad: NodeID = 0                 // first leaf that is not a binding identifier (arrow covers)
    var yieldLeaf: NodeID = 0           // a bare `yield` expression used as a parameter name (arrow covers)
    func free() { names.free() }
}

nonisolated extension JustParser {

    /// Token `(`: the parameter list through `)`. Context bits (PC.params, generator / async) are set by the
    /// caller. Leaves: `parseBindingIdentifier(.parameter)`; patterns: `parseBindingPattern()` (inside
    /// formal parameters PC.params is set, which tells PARSE-07 the leaves are parameters).
    func parseFormalParameters(_ pi: inout JustParamInfo, syntax: FuncSyntax, ff: UInt32) throws(JustParseError) -> ASTList {
        try next()                                                  // (
        let m = ast.listMark()
        if syntax == .getter {
            if tok != JT.rparen { throw unexpected("getter functions must have no parameters") }
            try next()
            return ast.listEnd(m)
        }
        var count = 0
        while tok != JT.rparen {
            let ps = start
            if tok == JT.ellipsis {
                if syntax == .setter { throw unexpected("Expected a parameter pattern or a ')' in parameter list") }
                try next()
                let target = try parseParamTarget(&pi)
                pi.nonSimple()
                pi.counting = false
                ast.listPush(node(.rest, ps, a: target))
                count += 1
                if tok != JT.rparen {
                    if tok == JT.comma { throw unexpected("Rest parameter should be the last parameter in a function declaration") }
                    throw unexpected("Expected a ')' or a ',' after a parameter declaration")
                }
                break
            }
            var target = try parseParamTarget(&pi)
            if tok == JT.assign {
                try next()
                let v = try parseAssignment()
                target = node(.assignPattern, ps, a: target, b: v)
                pi.nonSimple()
                pi.ff |= FF.hasParamExpressions
                pi.counting = false
            } else if pi.counting {
                pi.length += 1
            }
            ast.listPush(target)
            count += 1
            if syntax == .setter {
                if tok != JT.rparen { throw unexpected("setter functions must have one parameter") }
                break
            }
            if tok == JT.rparen { break }
            if tok != JT.comma { throw unexpected("Expected a ')' or a ',' after a parameter declaration") }
            try next()
        }
        if syntax == .setter && count == 0 { throw unexpected("setter functions must have one parameter") }
        try next()                                                  // )
        let l = ast.listEnd(m)
        let owner: JustParamOwner = syntax == .setter ? .setter
            : (syntax == .method || syntax == .constructor || syntax == .getter) ? .method : .function
        if l.count > 0 { checkParamNames(l, &pi, owner: owner) }
        return l
    }

    @inline(__always)
    func parseParamTarget(_ pi: inout JustParamInfo) throws(JustParseError) -> NodeID {
        if tok == JT.lbracket || tok == JT.lbrace {
            pi.nonSimple()
            return try parseBindingPattern()
        }
        return try parseBindingIdentifier(.parameter)
    }

    // MARK: Bound names

    /// Visit the bound names of parameter `id` in source order (identifier / assignPattern / rest / array and
    /// object patterns). Returns false at a leaf that cannot be bound (recorded in `w.bad`).
    func walkBound(_ id: NodeID, _ w: inout JustBoundWalk) -> Bool {
        if id == 0 { return true }
        let n = ast[id]
        switch n.kind {
        case .identifier:
            if n.flags & NF.parenthesized != 0 { if w.bad == 0 { w.bad = id }; return false }
            let a = JustAtom(bitPattern: n.a)
            if w.dup == 0 {
                for i in 0..<w.names.count where w.names[i] == a { w.dup = a; w.dupAt = n.start; break }
            }
            w.names.append(a)
            if w.evalAt < 0 && (a == atoms.eval || a == atoms.arguments) { w.evalAt = Int(n.start); w.evalAtom = a }
            return true
        case .assignPattern:
            w.expressions = true
            return walkBound(NodeID(n.a), &w)
        case .rest:
            return walkBound(NodeID(n.a), &w)
        case .arrayPattern:
            for item in ast.items(ASTList(start: n.a, count: n.b)) where !walkBound(item, &w) { return false }
            return true
        case .objectPattern:
            for item in ast.items(ASTList(start: n.a, count: n.b)) where !walkBound(item, &w) { return false }
            return true
        case .patternProp:
            if n.flags & NF.computed != 0 { w.expressions = true }
            return walkBound(NodeID(n.b), &w)
        case .yieldExpr:
            if n.a == 0 && n.flags & NF.delegate == 0 && n.flags & NF.parenthesized == 0 && w.yieldLeaf == 0 { w.yieldLeaf = id }
            if w.bad == 0 { w.bad = id }
            return false
        default:
            if w.bad == 0 { w.bad = id }
            return false
        }
    }

    /// Flags of a finished parameter list: `FF.duplicateParams` (any duplicated bound name; the duplicate-parameter
    /// early errors and their JSC texts are PARSE-10's, which reads this flag and the list) and
    /// `FF.hasParamExpressions` (a default or computed key inside a pattern).
    func checkParamNames(_ l: ASTList, _ pi: inout JustParamInfo, owner: JustParamOwner) {
        if pi.simple {
            let items = ast.items(l)
            if items.count < 2 { return }
            for i in 1..<items.count {
                let a = ast[items[i]].a
                for j in 0..<i where ast[items[j]].a == a { pi.ff |= FF.duplicateParams; return }
            }
            return
        }
        var w = JustBoundWalk()
        defer { w.free() }
        for p in ast.items(l) { _ = walkBound(p, &w) }
        if w.expressions { pi.ff |= FF.hasParamExpressions }
        if w.dup != 0 { pi.ff |= FF.duplicateParams }
    }
}
