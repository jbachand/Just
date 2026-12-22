// ParseExpressions3.swift — PARSE-04: primary expressions (identifier references with their reserved-word rules,
// literals, regular expressions, the parenthesized cover, and the dispatch to PARSE-05/06/08 for array / object
// / template literals, functions and classes). JSC texts.

nonisolated extension JustParser {

    func parsePrimary() throws(JustParseError) -> NodeID {
        let t = token
        let s = t.start
        switch t.type {
        case JT.ident:
            if t.flags & JTF.escaped != 0 && t.aux != 0 { try checkEscapedReference(t) }
            else if t.atom == atoms.arguments && fn.flags & (PC.staticBlock | PC.classFieldInit) != 0 {
                // Directly in a static block (not its arrows: JSC); in a field initializer and its arrows.
                if inContext(PC.staticBlock) { throw fail("Cannot use 'arguments' as an identifier in static block.") }
                throw failToken("Cannot reference 'arguments' in class field initializer.")
            } else if t.atom == atoms.async_ && t.flags & JTF.escaped == 0 {
                let p = try peek()
                if p.type == JT.kFunction && p.flags & JTF.newlineBefore == 0 {
                    try next()
                    return try parseFunction(start: s, syntax: .expression, isAsync: true)
                }
            }
            let id = identifierNode()
            try next()
            return id
        case JT.number:
            try next()
            if t.flags & JTF.bigint != 0 { return ast.add(.bigintLit, start: s, end: t.end) }
            var f: UInt16 = 0
            if t.flags & JTF.legacyOctal != 0 { f |= NF.legacyOctal }
            if t.flags & JTF.int32 != 0 { f |= NF.int32 }
            return ast.addNumber(t.num, start: s, end: t.end, flags: f)
        case JT.string:
            try next()
            var f: UInt16 = 0
            if t.flags & JTF.hasEscape != 0 { f |= NF.hasEscape }
            if t.flags & JTF.legacyOctal != 0 { f |= NF.legacyOctal }
            return ast.add(.stringLit, start: s, end: t.end, flags: f, a: ast.addLit(t.lit))
        case JT.template:
            return try parseTemplateLiteral(tagged: false)
        case JT.lparen:
            return try parseParenthesized()
        case JT.lbracket:
            return try parseArrayLiteral()
        case JT.lbrace:
            return try parseObjectLiteral()
        case JT.kFunction:
            return try parseFunction(start: s, syntax: .expression, isAsync: false)
        case JT.kClass:
            return try parseClass(start: s, syntax: .expression)
        case JT.kThis:
            try next()
            return ast.add(.thisExpr, start: s, end: t.end)
        case JT.kNull:
            try next()
            return ast.add(.nullLit, start: s, end: t.end)
        case JT.kTrue, JT.kFalse:
            try next()
            return ast.add(.boolLit, start: s, end: t.end, op: t.type == JT.kTrue ? 1 : 0)
        case JT.slash, JT.divAssign:
            try lx.rescanAsRegExp()
            return try parseRegExp()
        case JT.regexp:
            return try parseRegExp()
        case JT.kYield:
            if inContext(PC.staticBlock) { throw unexpected("Cannot use 'yield' within static block") }
            if strict || inContext(PC.generator) { throw unexpected("Cannot use yield expression out of generator") }
            return try keywordIdentifier()
        case JT.kAwait:
            if inContext(PC.staticBlock) { throw fail("The 'await' keyword is disallowed in the IdentifierReference position within static block.") }
            // JSC: a module reserves `await` as a reference only outside functions (PARSE-06 context rule).
            if inContext(PC.awaitReserved) && !(inContext(PC.module) && inContext(PC.function) && !inContext(PC.async)) {
                throw unexpected()
            }
            return try keywordIdentifier()
        case JT.kLet, JT.kStatic, JT.kImplements, JT.kInterface, JT.kPackage, JT.kPrivate, JT.kProtected, JT.kPublic:
            if strict { throw unexpected() }
            return try keywordIdentifier()
        case JT.privateName:
            throw fail("Bare private name can only be used as the left-hand side of an `in` expression.")
        default:
            throw unexpected()
        }
    }

    /// A keyword token used as an IdentifierReference (sloppy `let`, `yield`, `await`, `static`, …).
    @inline(__always)
    func keywordIdentifier() throws(JustParseError) -> NodeID {
        let id = identifierNode()
        try next()
        return id
    }

    /// An escaped identifier spelling a keyword, used as an IdentifierReference.
    @inline(never)
    func checkEscapedReference(_ t: JustToken) throws(JustParseError) {
        let k = Int(t.aux)
        var bad = JT.isReserved(k)
        if JT.isStrictReserved(k) && strict { bad = true }
        if k == JT.kYield && inContext(PC.generator) { bad = true }
        if k == JT.kAwait && inContext(PC.awaitReserved) { bad = true }
        if bad { throw lx.unexpected(t) }
    }

    /// The current token is a `JT.regexp`: a `regexpLit` (flags validated: JSC "invalid flags").
    func parseRegExp() throws(JustParseError) -> NodeID {
        let t = token
        var bits: Int32 = 0
        var p = Int(t.aux) + 1
        let e = Int(t.end)
        while p < e {
            let b: Int32
            switch lx.src[p] {
            case 0x64: b = RegExpFlagBits.d
            case 0x67: b = RegExpFlagBits.g
            case 0x69: b = RegExpFlagBits.i
            case 0x6D: b = RegExpFlagBits.m
            case 0x73: b = RegExpFlagBits.s
            case 0x75: b = RegExpFlagBits.u
            case 0x76: b = RegExpFlagBits.v
            case 0x79: b = RegExpFlagBits.y
            default: b = 0
            }
            if b == 0 || bits & b != 0 { throw fail("Invalid regular expression: invalid flags") }
            bits |= b
            p += 1
        }
        if bits & RegExpFlagBits.u != 0 && bits & RegExpFlagBits.v != 0 {
            throw fail("Invalid regular expression: invalid flags")
        }
        try next()
        return ast.add(.regexpLit, start: t.start, end: t.end, a: Int32(t.aux), b: bits)
    }

    // MARK: Parenthesized expression / arrow-parameter cover

    /// `( Expression )`, or an arrow-parameter cover: `()`, `(a, b,)`, `(a, ...rest)` are accepted only when `=>`
    /// follows. The result carries NF.parenthesized: the inner expression itself, a `sequence` for a list (an
    /// empty `sequence` for `()`), with a trailing `spread` for a rest element. Items are parsed with `coverDefer`.
    func parseParenthesized() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let savedIn = allowIn
        allowIn = true
        defer { allowIn = savedIn }
        if tok == JT.rparen {
            let rp = token
            try next()
            if tok != JT.arrow { throw unexpected(rp, nil) }
            return ast.add(.sequence, start: s, end: rp.end, flags: NF.parenthesized)
        }
        let mark = ast.listMark()
        var restTok: JustToken? = nil
        var trailingTok: JustToken? = nil
        let first = start
        while true {
            if tok == JT.ellipsis {
                let et = token
                let rs = start
                try next()
                coverDefer = true
                let arg = try parseAssignment()
                ast.listPush(node(.spread, rs, a: arg))
                if tok != JT.rparen { throw unexpected(et, nil) }
                restTok = et
                break
            }
            coverDefer = true
            ast.listPush(try parseAssignment())
            if tok != JT.comma { break }
            try next()
            if tok == JT.rparen { trailingTok = token; break }
        }
        try expect(JT.rparen, "Expected ')' to end a compound expression")
        let l = ast.listEnd(mark)
        let isArrow = tok == JT.arrow
        if !isArrow {
            if let r = restTok { throw unexpected(r, nil) }
            if let tt = trailingTok { throw unexpected(tt, nil) }
            try reportCover(mayDefer: false)
        }
        if l.count == 1 && restTok == nil && trailingTok == nil {
            let e = ast.lists[Int(l.start)]
            setFlag(e, NF.parenthesized)
            return e
        }
        return ast.add(.sequence, start: first, end: lastItemEnd(l),
                       flags: NF.parenthesized | (trailingTok != nil ? NF.trailingComma : 0), a: l.start, b: l.count)
    }

    @inline(__always) func lastItemEnd(_ l: ASTList) -> UInt32 { ast[ast.lists[Int(l.start + l.count - 1)]].end }
}
