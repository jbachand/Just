// ParseArrows.swift — PARSE-06: arrow functions. PARSE-04 parses the parameter cover as an expression (an
// identifier, a parenthesized expression / `sequence`, or the `call` of `async (…)`); here each cover item becomes
// a parameter in place through PARSE-07's `toBindingPattern` (identifiers, `a = 1`, array / object patterns,
// `...x`; its failures are JSC's binding-pattern texts, `(a.b) =>` included). This file adds what the item alone
// cannot tell: a doubly parenthesized group (`((a)) =>`), the rest element's own errors, `(yield) =>`, strict
// `eval` / `arguments`, `await` in an async head, and the yield / await expressions of ArrowFormalParameters.
// A rest that is not last in `async (…)` is found by re-parsing the list's source as formal parameters (cold).

nonisolated extension JustParser {

    /// Token `=>` (not yet consumed; no line break before it was checked by PARSE-04). `cover` is the parameter
    /// cover: 0 for `()`, an `identifier` (`x =>`, `async x =>`), any parenthesized expression or a `sequence`
    /// (`(a, b)`; a trailing `...x` is a `spread` element, NF.parenthesized set on the outer node), or for
    /// `async (…) =>` the `call` node whose arguments are the parameters. `start` = the arrow's first token.
    func parseArrowFunction(start s: UInt32, cover: NodeID, isAsync: Bool) throws(JustParseError) -> NodeID {
        let outerCover = coverInitProperty, outerSawUseStrict = sawUseStrict
        coverInitProperty = 0
        coverDefer = false
        var pi = JustParamInfo()
        let params = try arrowParameters(s, cover, isAsync, &pi)
        try next()                                                  // =>
        var rec = ASTFunc()
        rec.parent = fn.funcIndex
        rec.syntax = FuncSyntax.arrow.rawValue
        rec.kind = isAsync ? JustFnKind.asyncArrow : JustFnKind.arrow
        rec.srcStart = s
        let idx = ast.addFunc(rec)
        var flags = PC.function | PC.arrow | (fn.flags & (PC.newTarget | PC.superProperty | PC.superCall | PC.classFieldInit))
        if isAsync { flags |= PC.async }
        var ff = FF.arrow | pi.ff
        if isAsync { ff |= FF.async }
        let outerIn = allowIn
        let saved = enterFunction(flags: flags, funcIndex: idx)
        let bodyStart = start
        var body: ASTList
        var useStrict = false
        if tok == JT.lbrace {
            try next()
            body = try parseBody(end: JT.rbrace, directives: true)
            if tok != JT.rbrace {
                throw unexpected(token, "Expected a closing '}' after a \(isAsync ? "async " : "")arrow function body")
            }
            useStrict = sawUseStrict
            try next()
        } else {
            allowIn = outerIn
            let m = ast.listMark()
            ast.listPush(try parseAssignment())
            body = ast.listEnd(m)
            ff |= FF.expressionBody
        }
        if strict { ff |= FF.strict }
        if useStrict { ff |= FF.useStrictDirective }
        leaveFunction(saved)
        sawUseStrict = outerSawUseStrict
        coverInitProperty = outerCover
        var r = ast.funcs[Int(idx)]
        r.params = params
        r.body = body
        r.flags = ff
        r.length = UInt16(truncatingIfNeeded: pi.length)
        r.srcEnd = prevEnd
        r.bodyStart = bodyStart
        r.bodyEnd = prevEnd
        let n = node(.function, s, op: FuncSyntax.arrow.rawValue, a: idx)
        r.node = n
        ast.funcs[Int(idx)] = r
        return n
    }

    /// The parameter list of an arrow from its cover (token = `=>`, not consumed).
    func arrowParameters(_ s: UInt32, _ cover: NodeID, _ isAsync: Bool,
                         _ pi: inout JustParamInfo) throws(JustParseError) -> ASTList {
        let m = ast.listMark()
        if cover == 0 { return ast.listEnd(m) }
        let c = ast[cover]
        if c.kind == .identifier && c.flags & NF.parenthesized == 0 {
            try checkArrowName(cover, isAsync)
            ast.listPush(cover)
            pi.length = 1
            return ast.listEnd(m)
        }
        // The items: the call's arguments, the sequence's expressions, or the one parenthesized expression.
        var list = ASTList()
        var single: NodeID = 0
        if c.kind == .call {
            list = ASTList(start: c.b, count: c.c)
            // `async (...a,) =>` (NF.trailingComma on calls: PARSE-05's own bit).
            if c.flags & NF.trailingComma != 0 && NF.trailingComma != NF.optional && c.c > 0
                && ast.kind(ast.lists[Int(c.b + c.c - 1)]) == .spread { throw arrowParamsError(s, cover, isAsync) }
        } else {
            if !isSingleParen(s, c.start) { throw arrowParamsError(s, cover, isAsync) }
            if c.kind == .sequence {
                list = ASTList(start: c.a, count: c.b)
            } else {
                setFlags(cover, ast[cover].flags & ~NF.parenthesized)
                single = cover
            }
        }
        let count = single != 0 ? 1 : Int(list.count)
        for i in 0..<count {
            let item = single != 0 ? single : ast.lists[Int(list.start) + i]
            let n = ast[item]
            if n.kind == .spread {
                if i != count - 1 { throw arrowParamsError(s, cover, isAsync) }    // async (...a, b) =>
                if let e = restError(item) { throw e }
            } else if n.kind == .yieldExpr && n.a == 0 && n.flags & (NF.delegate | NF.parenthesized) == 0 {
                throw fail("Cannot use 'yield' as a parameter name in a generator function.", at: Int(n.start))
            }
            let p = try toBindingPattern(item, grouped: single != 0)
            switch ast.kind(p) {
            case .identifier:
                if pi.counting { pi.length += 1 }
            case .arrayPattern, .objectPattern:
                pi.nonSimple()
                if pi.counting { pi.length += 1 }
            case .assignPattern:
                pi.nonSimple()
                pi.counting = false
                pi.ff |= FF.hasParamExpressions
            default:                                                // rest
                pi.nonSimple()
                pi.counting = false
            }
            ast.listPush(p)
        }
        let l = ast.listEnd(m)
        // Leaves: binding identifiers only; names valid for a parameter here.
        var w = JustBoundWalk()
        defer { w.free() }
        for p in ast.items(l) where !walkBound(p, &w) {
            // A target converted for assignment before the `=>` was seen (`((a) = 1) =>`, `([(a)] = 1) =>`).
            if w.bad != 0 && ast[w.bad].flags & NF.parenthesized != 0 { throw parenError(w.bad) }
        }
        if strict && w.evalAt >= 0 {
            throw fail("Cannot destructure to a parameter name '\(w.evalAtom == atoms.eval ? "eval" : "arguments")' in strict mode.", at: w.evalAt)
        }
        if isAsync {
            for i in 0..<w.names.count where w.names[i] == atoms.await_ {
                throw fail("Cannot use 'await' as a parameter name in an async function.", at: Int(s))
            }
        }
        if w.expressions { pi.ff |= FF.hasParamExpressions }
        if w.dup != 0 { pi.ff |= FF.duplicateParams }
        if isAsync || inContext(PC.generator | PC.async) { try checkArrowYieldAwait(s, cover, isAsync) }
        return l
    }

    /// `x =>` / `async x =>`.
    func checkArrowName(_ id: NodeID, _ isAsync: Bool) throws(JustParseError) {
        let a = JustAtom(bitPattern: ast[id].a)
        if isAsync && a == atoms.await_ {
            throw fail("Cannot use 'await' as a parameter name in an async function.", at: Int(ast[id].start))
        }
        if strict && (a == atoms.eval || a == atoms.arguments) {
            throw fail("Cannot destructure to a parameter name '\(a == atoms.eval ? "eval" : "arguments")' in strict mode.",
                       at: Int(ast[id].start))
        }
    }

    /// The `(` at `s` is the only parenthesis before the cover's first item at `item` (`((a)) =>` is not a list).
    func isSingleParen(_ s: UInt32, _ item: UInt32) -> Bool {
        var p = Int(s) + 1
        while p < Int(item) {
            let b = lx.src[p]
            if b == 0x28 { return false }
            if b != 0x20 && b != 0x09 && b != 0x0A && b != 0x0D { break }
            p += 1
        }
        if p == Int(item) { return true }
        // Comments or other trivia: ask the lexer for the token after the `(`.
        let st = lx.save()
        defer { lx.restore(st) }
        relexAt(Int(s))
        do { try lx.next(); try lx.next() } catch { return false }
        return token.start == item
    }

    /// Rewind the lexer so that the next `lx.next()` lexes the token starting at byte `p`.
    func relexAt(_ p: Int) {
        let e = UInt32(p)
        lx.restore(JustLexState(pos: p, token: JustToken(type: JT.semicolon, flags: 0, start: e, end: e),
                                prevEnd: e, arenaCount: lx.arena.units.count, tmplCount: lx.tmplCount))
    }

    @inline(__always) func setFlags(_ id: NodeID, _ f: UInt16) { ast.nodes.base[Int(id)].flags = f }

    // MARK: yield / await in arrow parameters

    /// ArrowFormalParameters may not contain a YieldExpression / AwaitExpression (nested functions aside), and in
    /// an async arrow `await` is not an identifier. The cover's nodes are the arena's tail from the first node
    /// starting at or after `s`.
    func checkArrowYieldAwait(_ s: UInt32, _ cover: NodeID, _ isAsync: Bool) throws(JustParseError) {
        let nodes = ast.nodes.base
        let end = ast.nodes.count
        var first = end - 1
        while first > 0 && nodes[first].start >= s { first -= 1 }
        first += 1
        var k = first
        var sawAwaitName = false
        while k < end {
            let n = nodes[k]
            let isYA = n.kind == .yieldExpr || n.kind == .awaitExpr
            let isAwaitName = isAsync && n.kind == .identifier && JustAtom(bitPattern: n.a) == atoms.await_
            if (isYA || isAwaitName) && !insideNestedFunction(k, end, arrowParams: isAwaitName) {
                if isAwaitName { sawAwaitName = true }
                else if n.kind == .yieldExpr && (n.a == 0 || n.flags & NF.delegate != 0) {
                    throw fail("Unexpected keyword 'yield'. Cannot use yield expression out of generator.", at: Int(n.start))
                } else {
                    throw unexpected(token, nil)                     // JSC: "Unexpected token '=>'"
                }
            }
            k += 1
        }
        if sawAwaitName, let e = reparseArrowParams(s, cover, isAsync) { throw e }
    }

    /// Node `k` lies inside a function node created after it (a nested function of the cover). `arrowParams`:
    /// the parameters of a nested arrow do not count as inside (an async arrow head is [+Await] through them).
    func insideNestedFunction(_ k: Int, _ end: Int, arrowParams: Bool) -> Bool {
        let nodes = ast.nodes.base
        let nk = nodes[k]
        var f = k + 1
        while f < end {
            let x = nodes[f]
            if x.kind == .function && x.start <= nk.start && nk.end <= x.end {
                if !(arrowParams && x.op == FuncSyntax.arrow.rawValue && nk.start < ast.funcs[Int(x.a)].bodyStart) { return true }
            }
            f += 1
        }
        return false
    }

    // MARK: Errors (cold)

    /// `(...x.y) =>` / `(...(x)) =>`: JSC rejects the rest element itself ("Unexpected token '...'").
    @inline(never)
    func restError(_ spread: NodeID) -> JustParseError? {
        let t = ast[NodeID(ast[spread].a)]
        if t.flags & NF.parenthesized == 0 && (t.kind == .identifier || t.kind == .arrayLit || t.kind == .objectLit
                                                 || t.kind == .arrayPattern || t.kind == .objectPattern) { return nil }
        return fail("Unexpected token '...'", at: Int(ast[spread].start))
    }

    /// The cover is not a parameter list: JSC's text from parsing the list's source as formal parameters, else
    /// "Unexpected token '=>'" (JSC: the list ended early, so the parenthesized expression was not parameters).
    @inline(never)
    func arrowParamsError(_ s: UInt32, _ cover: NodeID, _ isAsync: Bool) -> JustParseError {
        let arrow = token
        if let e = reparseArrowParams(s, cover, isAsync) { return e }
        return unexpected(arrow, nil)
    }

    /// Re-parse the parameter list of the arrow at `s` from its `(` as formal parameters in the arrow's
    /// parameter context; the parser and lexer state are restored. Returns the first error, except a list that
    /// stops at a non-separator (nil: JSC reports the `=>`).
    @inline(never)
    func reparseArrowParams(_ s: UInt32, _ cover: NodeID, _ isAsync: Bool) -> JustParseError? {
        var p = Int(s)
        if cover != 0 && ast.kind(cover) == .call { p = Int(ast[NodeID(ast[cover].a)].end) }
        let savedLex = lx.save(), savedFn = fn, savedCover = coverInitProperty, savedDefer = coverDefer
        defer { lx.restore(savedLex); fn = savedFn; coverInitProperty = savedCover; coverDefer = savedDefer }
        relexAt(p)
        fn.flags |= PC.params
        if isAsync { fn.flags |= PC.async | PC.awaitReserved }
        var pi = JustParamInfo()
        do {
            try lx.next()
            if tok != JT.lparen { return nil }
            _ = try parseFormalParameters(&pi, syntax: .arrow, ff: 0)
        } catch {
            if error.message.hasSuffix("Expected a ')' or a ',' after a parameter declaration.") { return nil }
            return error
        }
        return nil
    }
}
