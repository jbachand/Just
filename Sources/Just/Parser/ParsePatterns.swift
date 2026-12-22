// ParsePatterns.swift — PARSE-07: binding patterns (`var [a, {b = 1}, ...c] = x`, catch / parameter patterns).
// The assignment-pattern side (cover expression -> pattern, `toAssignmentPattern`) is in ParsePatterns2.swift.
// JSC's texts, probed with the system jsc (see Tests/JustTests/ParsePatternTests.swift).

nonisolated extension JustParser {
    /// Token `[` or `{` at a binding site (var/let/const declarator, catch parameter, for head, parameter):
    /// an `arrayPattern` / `objectPattern`. Leaf names go through `parseBindingIdentifier(kind, inPattern: true)`.
    /// `kind` picks JSC's wording for reserved words and strict `eval` / `arguments` (`.parameter` by default).
    func parseBindingPattern(kind: BindingKind = .parameter) throws(JustParseError) -> NodeID {
        try checkStack()
        let savedIn = allowIn
        allowIn = true                                   // `for (var [a = b in c];;)`: [In] resets inside brackets
        defer { allowIn = savedIn }
        return tok == JT.lbracket ? try parseArrayBindingPattern(kind) : try parseObjectBindingPattern(kind)
    }

    /// One element / property value target: a nested pattern or a binding identifier.
    @inline(__always)
    func parseBindingTarget(_ kind: BindingKind) throws(JustParseError) -> NodeID {
        if tok == JT.lbracket || tok == JT.lbrace { return try parseBindingPattern(kind: kind) }
        return try parseBindingIdentifier(kind, inPattern: true)
    }

    /// `target` optionally followed by `= default`.
    @inline(__always)
    func parseBindingElement(_ kind: BindingKind) throws(JustParseError) -> NodeID {
        let s = start
        let target = try parseBindingTarget(kind)
        if tok != JT.assign { return target }
        try next()
        let value = try parseAssignment()
        return node(.assignPattern, s, a: target, b: value)
    }

    func parseArrayBindingPattern(_ kind: BindingKind) throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let mark = ast.listMark()
        while tok != JT.rbracket {
            if tok == JT.comma { ast.listPush(0); try next(); continue }          // hole
            if tok == JT.ellipsis {
                let rs = start
                try next()
                let target = try parseBindingTarget(kind)
                ast.listPush(node(.rest, rs, a: target))
                if tok != JT.rbracket { throw unexpected("Expected a closing ']' following a rest element destructuring pattern") }
                break
            }
            ast.listPush(try parseBindingElement(kind))
            if tok == JT.comma { try next() }
            else if tok != JT.rbracket {
                throw unexpected("Expected either a closing ']' or a ',' following an element destructuring pattern")
            }
        }
        try next()
        let l = ast.listEnd(mark)
        return node(.arrayPattern, s, a: l.start, b: l.count)
    }

    func parseObjectBindingPattern(_ kind: BindingKind) throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let mark = ast.listMark()
        while tok != JT.rbrace {
            let ps = start
            if tok == JT.ellipsis {
                try next()
                if tok != JT.ident && !JT.isKeyword(tok) { throw unexpected("Expected a binding element") }
                let target = try parseBindingIdentifier(kind, inPattern: true)
                ast.listPush(node(.rest, ps, a: target))
                if tok != JT.rbrace { throw unexpected("Expected a closing '}' following a rest element destructuring pattern") }
                break
            }
            let kt = token
            var flags: UInt16 = 0
            var key: NodeID
            switch kt.type {
            case JT.string, JT.number:
                key = literalKeyNode(kt)
                try next()
            case JT.lbracket:
                try next()
                key = try parseAssignment()
                if tok != JT.rbracket { throw unexpected("Expected ']' to end end a computed property name") }
                try next()
                flags = NF.computed
            default:
                if !JT.isIdentifierName(kt.type) { throw unexpected("Expected a property name") }
                key = identifierNode()
                try next()
            }
            var target: NodeID
            if tok == JT.colon {
                try next()
                target = try parseBindingTarget(kind)
            } else {
                if kt.type == JT.string || kt.type == JT.number || flags != 0 {
                    throw unexpected("Expected a ':' prior to a named destructuring property")
                }
                try checkShorthandBinding(kt, kind)
                target = key
                flags = NF.shorthand
            }
            if tok == JT.assign {
                try next()
                let value = try parseAssignment()
                target = node(.assignPattern, ps, a: target, b: value)
            }
            ast.listPush(node(.patternProp, ps, flags: flags, a: key, b: target))
            if tok == JT.comma { try next() }
            else if tok != JT.rbrace {
                throw unexpected("Expected either a closing '}' or an ',' after a property destructuring pattern")
            }
        }
        try next()
        let l = ast.listEnd(mark)
        return node(.objectPattern, s, a: l.start, b: l.count)
    }

    /// A string / number / bigint property key (token already scanned, not yet consumed).
    func literalKeyNode(_ t: JustToken) -> NodeID {
        if t.type == JT.string {
            var f: UInt16 = 0
            if t.flags & JTF.hasEscape != 0 { f |= NF.hasEscape }
            if t.flags & JTF.legacyOctal != 0 { f |= NF.legacyOctal }
            return ast.add(.stringLit, start: t.start, end: t.end, flags: f, a: ast.addLit(t.lit))
        }
        if t.flags & JTF.bigint != 0 { return ast.add(.bigintLit, start: t.start, end: t.end) }
        var f: UInt16 = 0
        if t.flags & JTF.legacyOctal != 0 { f |= NF.legacyOctal }
        if t.flags & JTF.int32 != 0 { f |= NF.int32 }
        return ast.addNumber(t.num, start: t.start, end: t.end, flags: f)
    }

    /// `{ name }` / `{ name = 1 }` in a binding pattern: the key is also the bound name. JSC words the keyword
    /// and reserved-word failures "Cannot use abbreviated destructuring syntax for …".
    func checkShorthandBinding(_ t: JustToken, _ kind: BindingKind) throws(JustParseError) {
        let ty = t.type
        let at = Int(t.start)
        if ty == JT.ident {
            if t.flags & JTF.escaped != 0 && t.aux != 0 {
                if bindingKeywordError(Int(t.aux), kind) != nil { throw lx.unexpected(t) }
            } else if strict && (t.atom == atoms.eval || t.atom == atoms.arguments) {
                throw strictEvalArgumentsBinding(t, kind, true)
            }
            return
        }
        let w = JT.spelling(ty)
        switch ty {
        case JT.kLet:
            if strict { throw fail("Cannot use abbreviated destructuring syntax for keyword 'let'.", at: at) }
            if kind == .lexical { throw fail("Cannot use the keyword 'let' as a lexical variable name.", at: at) }
        case JT.kYield:
            if strict || inContext(PC.generator) {
                throw fail("Cannot use abbreviated destructuring syntax for keyword 'yield'.", at: at)
            }
        case JT.kAwait:
            if let m = bindingKeywordError(ty, kind) { throw fail(m, at: at) }
        case JT.kEnum:
            throw fail("Cannot use abbreviated destructuring syntax for reserved name 'enum'.", at: at)
        default:
            if JT.isReserved(ty) { throw fail("Cannot use abbreviated destructuring syntax for keyword '\(w)'.", at: at) }
            if strict && JT.isStrictReserved(ty) {
                throw fail("Cannot use abbreviated destructuring syntax for reserved name '\(w)' in strict mode.", at: at)
            }
        }
    }
}
