// ParseExpressions2.swift — PARSE-04: LeftHandSideExpression (member / call / optional chain / tagged template
// suffixes, `new`, `new.target`, `super`, `import()` / `import.meta`), arguments, primary expressions and the
// parenthesized arrow-parameter cover. Logic from JeffJSParser parseCallExpr … parseNewExpr (6063–6600) and its
// primary expression parser; JSC texts.

nonisolated extension JustParser {

    /// LeftHandSideExpression: new / super / import / primary, then member, call, optional-chain and template
    /// suffixes. A chain containing `?.` is wrapped in one `optionalChain` node (the short-circuit boundary).
    func parseLeftHandSide() throws(JustParseError) -> NodeID {
        let s = start
        let e: NodeID
        switch tok {
        case JT.kNew: e = try parseNew()
        case JT.kSuper: e = try parseSuper()
        case JT.kImport: e = try parseImport()
        default: e = try parsePrimary()
        }
        return try parseSuffixes(e, s, allowCall: true)
    }

    /// Member / call / template suffixes of `e` (started at `s`). `allowCall` false: the callee of `new`.
    func parseSuffixes(_ base: NodeID, _ s: UInt32, allowCall: Bool) throws(JustParseError) -> NodeID {
        var e = base
        var optional = false
        while true {
            switch tok {
            case JT.dot:
                try next()
                e = try parseMemberName(e, s, flags: 0)
            case JT.lbracket:
                e = try parseIndex(e, s, flags: 0)
            case JT.template:
                if optional { throw fail("Cannot use tagged templates in an optional chain.") }
                let q = try parseTemplateLiteral(tagged: true)
                e = node(.taggedTemplate, s, a: e, b: q)
            case JT.lparen:
                if !allowCall { return e }
                e = try parseCall(e, s, flags: 0)
            case JT.optionalChain:
                if !allowCall { throw fail("Cannot call constructor in an optional chain.") }
                try next()
                optional = true
                switch tok {
                case JT.lparen: e = try parseCall(e, s, flags: NF.optional)
                case JT.lbracket: e = try parseIndex(e, s, flags: NF.optional)
                case JT.template: throw fail("Cannot use tagged templates in an optional chain.")
                default: e = try parseMemberName(e, s, flags: NF.optional)
                }
            default:
                return optional ? node(.optionalChain, s, a: e) : e
            }
        }
    }

    /// After `.` / `?.`: an IdentifierName or a private name.
    @inline(__always)
    func parseMemberName(_ obj: NodeID, _ s: UInt32, flags: UInt16) throws(JustParseError) -> NodeID {
        let t = token
        let name: NodeID
        if t.type == JT.ident || JT.isKeyword(t.type) {
            name = ast.add(.identifier, start: t.start, end: t.end, flags: t.flags & JTF.escaped != 0 ? NF.escaped : 0,
                           a: Int32(bitPattern: t.atom))
        } else if t.type == JT.privateName {
            if ast.kind(obj) == .superExpr { throw unexpected(t, "Cannot access private names from super") }
            name = ast.add(.privateName, start: t.start, end: t.end, a: Int32(bitPattern: t.atom))
        } else {
            throw unexpected()
        }
        try next()
        return node(.member, s, flags: flags, a: obj, b: name)
    }

    @inline(__always)
    func parseIndex(_ obj: NodeID, _ s: UInt32, flags: UInt16) throws(JustParseError) -> NodeID {
        try next()
        let savedIn = allowIn
        allowIn = true
        let key = try parseExpression()
        allowIn = savedIn
        try expect(JT.rbracket, "Expected ']' to end a subscript expression")
        return node(.index, s, flags: flags, a: obj, b: key)
    }

    @inline(__always)
    func parseCall(_ callee: NodeID, _ s: UInt32, flags: UInt16) throws(JustParseError) -> NodeID {
        let c = ast[callee]
        let cover = flags == 0 && !newlineBefore && c.kind == .identifier
            && c.flags & (NF.parenthesized | NF.escaped) == 0 && JustAtom(bitPattern: c.a) == atoms.async_
        let (l, trailing) = try parseArguments(cover: cover)
        let callFlags = flags | (trailing ? NF.trailingComma : 0) | (cover ? NF.asyncArrowCover : 0)
        return node(.call, s, flags: callFlags, a: callee, b: l.start, c: l.count)
    }

    /// `( args )` with spread and a trailing comma. `cover`: `async(…)` may become arrow parameters, so a pending
    /// CoverInitializedName is not reported here.
    func parseArguments(cover: Bool = false) throws(JustParseError) -> (ASTList, Bool) {
        try next()                                          // (
        let savedIn = allowIn
        allowIn = true
        defer { allowIn = savedIn }
        let mark = ast.listMark()
        var trailing = false
        while tok != JT.rparen {
            if tok == JT.ellipsis {
                let s = start
                try next()
                coverDefer = cover
                let arg = try parseAssignment()
                ast.listPush(node(.spread, s, a: arg))
            } else {
                coverDefer = cover
                ast.listPush(try parseAssignment())
            }
            if tok == JT.rparen { break }
            try expect(JT.comma, "Expected ')' to end an argument list")
            trailing = tok == JT.rparen
        }
        try next()
        return (ast.listEnd(mark), trailing)
    }

    // MARK: new, super, import

    /// `new X`, `new X(args)`, `new.target`.
    func parseNew() throws(JustParseError) -> NodeID {
        try checkStack()                                   // FIX-DEEPNEST: `new new new … X` recurses here
        let s = start
        try next()
        if tok == JT.dot {
            try next()
            if !isContextual(atoms.target) { throw unexpected("\"new.\" can only be followed with target") }
            if !inContext(PC.newTarget) { throw fail("new.target is only valid inside functions or static blocks.", at: Int(s)) }
            try next()
            return node(.newTarget, s)
        }
        let cs = start
        let callee: NodeID
        switch tok {
        case JT.kNew: callee = try parseNew()
        case JT.kSuper: callee = try parseSuper()
        case JT.kImport:
            if try peek().type == JT.lparen { throw fail("Cannot use new with import.") }
            callee = try parseImport()
        default: callee = try parsePrimary()
        }
        let target = try parseSuffixes(callee, cs, allowCall: false)
        if tok == JT.lparen {
            let (l, _) = try parseArguments()
            return node(.newExpr, s, flags: NF.hasArgs, a: target, b: l.start, c: l.count)
        }
        return node(.newExpr, s, a: target)
    }

    /// `super(…)` (derived constructors), `super.x` / `super[x]` (methods).
    func parseSuper() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        switch tok {
        case JT.lparen:
            if !inContext(PC.superCall) {
                if inContext(PC.classFieldInit) { throw unexpected("super call is not valid in class field initializer context") }
                throw fail("super is not valid in this context.", at: Int(s))
            }
            let (l, _) = try parseArguments()
            return node(.superCall, s, b: l.start, c: l.count)
        case JT.dot, JT.lbracket:
            if !inContext(PC.superProperty) { throw fail("super is not valid in this context.", at: Int(s)) }
            return node(.superExpr, s)
        default:
            throw fail("super is not valid in this context.", at: Int(s))
        }
    }

    /// `import(specifier [, options])`, `import.meta`.
    func parseImport() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        if tok == JT.dot {
            try next()
            if !isContextual(atoms.meta) { throw unexpected("\"import.\" can only be followed with meta") }
            if !options.isModule { throw fail("import.meta is only valid inside modules.", at: Int(s)) }
            try next()
            return node(.importMeta, s)
        }
        if tok != JT.lparen { throw unexpected("import call expects one or two arguments") }
        try next()
        let savedIn = allowIn
        allowIn = true
        defer { allowIn = savedIn }
        if tok == JT.rparen || tok == JT.ellipsis { throw unexpected() }
        let spec = try parseAssignment()
        var opts: NodeID = 0
        if try eat(JT.comma) {
            if tok != JT.rparen {
                opts = try parseAssignment()
                _ = try eat(JT.comma)
            }
        }
        if tok != JT.rparen {
            if tok == JT.eof { throw unexpected() }
            throw unexpected("import call expects one or two arguments")
        }
        try next()
        return node(.importCall, s, a: spec, b: opts)
    }
}
