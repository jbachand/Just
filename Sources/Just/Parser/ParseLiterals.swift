// ParseLiterals.swift — PARSE-05: array literals and template literals (cooked / raw parts, tagged and untagged).
// Object literals and property definitions are in ParseProperties.swift. JSC texts (verified with the system jsc);
// grammar and cover rules from docs/JUST_PARSER.md §8; logic from JeffJSParser 7559–7733 / 8025–8190 without its
// bytecode emission.

nonisolated extension JustParser {
    /// Token `[`: an ArrayLiteral (`arrayLit`; holes = 0, `spread` elements). Consumes through `]`.
    /// Each element is `parseAssignment()` with `coverDefer = true` set just before it (it may become a pattern).
    /// `NF.trailingComma` marks `[a, ]` / `[...a, ]` (a comma after the last element: not a hole; PARSE-07 needs it
    /// for `[...a,] = x`). Elements are parsed with [+In].
    func parseArrayLiteral() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let savedIn = allowIn
        allowIn = true
        defer { allowIn = savedIn }
        let mark = ast.listMark()
        var trailing = false
        do throws(JustParseError) {
            while tok != JT.rbracket {
                trailing = false
                if tok == JT.comma {                              // an elision: a hole
                    ast.listPush(0)
                    try next()
                    continue
                }
                if tok == JT.ellipsis {
                    let es = start
                    try next()
                    coverDefer = true
                    let arg = try parseAssignment()
                    ast.listPush(node(.spread, es, a: arg))
                } else {
                    coverDefer = true
                    ast.listPush(try parseAssignment())
                }
                if tok == JT.rbracket { break }
                if tok != JT.comma { throw unexpected("Expected either a closing ']' or a ',' following an array element") }
                try next()
                trailing = true
            }
            try next()
        } catch {
            // JSC reports a pending CoverInitializedName (`[{a = 1} 2]`) before a later syntax error.
            if error.kind == .syntax { try reportCover(mayDefer: false) }
            throw error
        }
        let l = ast.listEnd(mark)
        return node(.arrayLit, s, flags: trailing ? NF.trailingComma : 0, a: l.start, b: l.count)
    }

    /// Token `JT.template` (the first part): a `templateLit` (`L(a,b)` quasis, `L(c,d)` substitutions). Untagged: an
    /// invalid escape is an error (`lx.templateEscapeError`); tagged: cooked undefined (`templateElement.a = -1`).
    /// Substitutions are `parseExpression()` with `allowIn` true; at their `}` call `lx.rescanTemplateContinuation()`.
    /// Consumes through the tail. A `templateElement` spans the raw text between the delimiters.
    func parseTemplateLiteral(tagged: Bool) throws(JustParseError) -> NodeID {
        let s = start
        let first = token
        if !tagged && first.has(JTF.invalidEscape) { throw lx.templateEscapeError(first) }
        if first.has(JTF.templateTail) {                          // no substitutions: the common case
            let el = templateElement(first)
            try next()
            let mark = ast.listMark()
            ast.listPush(el)
            let q = ast.listEnd(mark)
            return ast.add(.templateLit, start: s, end: lx.prevEnd, a: q.start, b: q.count)
        }
        let savedIn = allowIn
        allowIn = true
        defer { allowIn = savedIn }
        var quasis = JustPodVec<NodeID>(capacity: 4)
        var exprs = JustPodVec<NodeID>(capacity: 4)
        defer { quasis.free(); exprs.free() }
        var t = first
        while true {
            quasis.append(templateElement(t))
            if t.has(JTF.templateTail) { break }
            try next()                                            // the part: now the substitution's first token
            if tok == JT.rbrace { throw unexpected("Template literal expression cannot be empty") }
            exprs.append(try parseExpression())
            if tok != JT.rbrace { throw unexpected("Expected a closing '}' following an expression in template literal") }
            try lx.rescanTemplateContinuation()
            t = token
            if !tagged && t.has(JTF.invalidEscape) { throw lx.templateEscapeError(t) }
        }
        try next()
        let qm = ast.listMark()
        for i in 0..<quasis.count { ast.listPush(quasis[i]) }
        let q = ast.listEnd(qm)
        let em = ast.listMark()
        for i in 0..<exprs.count { ast.listPush(exprs[i]) }
        let e = ast.listEnd(em)
        return ast.add(.templateLit, start: s, end: lx.prevEnd, a: q.start, b: q.count, c: e.start, d: e.count)
    }

    /// A `templateElement` for template part `t`: cooked literal index (-1 = undefined), raw span between the
    /// delimiters (`` ` `` or `}` before, `` ` `` or `${` after), `NF.tail` on the last part.
    @inline(__always)
    private func templateElement(_ t: JustToken) -> NodeID {
        let tail = t.has(JTF.templateTail)
        let cooked: Int32 = t.lit.kind == .none ? -1 : ast.addLit(t.lit)
        return ast.add(.templateElement, start: t.start + 1, end: t.end - (tail ? 1 : 2), flags: tail ? NF.tail : 0, a: cooked)
    }
}
