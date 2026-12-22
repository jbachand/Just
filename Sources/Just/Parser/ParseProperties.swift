// ParseProperties.swift — PARSE-05: object literals and property definitions (initializer, shorthand, computed,
// getter / setter, methods, spread, `__proto__`). JSC texts (verified with the system jsc). Method bodies are
// PARSE-06's `parseMethod` hook.

nonisolated extension JustParser {
    /// Token `{`: an ObjectLiteral (`objectLit` of `property` / `spread`). Consumes through `}`. A
    /// CoverInitializedName (`{a = 1}`) sets `coverInitProperty` (if 0) to its `property` node (its `c` is the
    /// initializer); a duplicate `__proto__: v` records the second property the same way with `c == 0`
    /// (`reportCover` tells them apart); both are dropped when the literal is reinterpreted as a pattern.
    /// Property values are parsed with `coverDefer = true`, everything inside with [+In].
    func parseObjectLiteral() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let savedIn = allowIn
        allowIn = true
        defer { allowIn = savedIn }
        let mark = ast.listMark()
        var protoSeen = false
        do throws(JustParseError) {
            while tok != JT.rbrace {
                ast.listPush(try parseProperty(&protoSeen))
                if tok == JT.rbrace { break }
                if tok != JT.comma { throw unexpected("Expected '}' to end an object literal") }
                try next()
            }
            try next()
        } catch {
            // JSC reports a pending CoverInitializedName (`{a = 1`) before any later syntax error in the literal.
            if error.kind == .syntax { try reportCover(mayDefer: false) }
            throw error
        }
        let l = ast.listEnd(mark)
        return node(.objectLit, s, a: l.start, b: l.count)
    }

    /// A property name: identifier name, string, number / bigint, or `[ AssignmentExpression ]` ([+In]; `computed`
    /// is set). Private names are errors here (classes parse them themselves).
    func parsePropertyKey(_ computed: inout Bool) throws(JustParseError) -> NodeID {
        let t = token
        if t.type == JT.string || t.type == JT.number { return try parsePrimary() }
        if t.type == JT.lbracket {
            try next()
            computed = true
            let savedIn = allowIn
            allowIn = true
            defer { allowIn = savedIn }
            let e = try parseAssignment()
            if tok != JT.rbracket { throw unexpected("Expected ']' to end a computed property name") }
            try next()
            return e
        }
        if JT.isIdentifierName(t.type) {
            let id = identifierNode()
            try next()
            return id
        }
        throw unexpected("Expected a property name")
    }

    @inline(__always)
    private func isPropertyKeyStart(_ t: Int) -> Bool {
        t == JT.string || t == JT.number || t == JT.lbracket || JT.isIdentifierName(t)
    }

    /// One property of an object literal: `...x`, `get/set/async/* name (…) {…}`, `name(…) {…}`, `name: v`,
    /// `name`, `name = v` (cover).
    private func parseProperty(_ protoSeen: inout Bool) throws(JustParseError) -> NodeID {
        let ps = start
        let t = token
        if t.type == JT.ellipsis {
            try next()
            let arg = try parseAssignment()
            return node(.spread, ps, a: arg)
        }
        var isAsync = false, isGen = false, modifier = false
        var kind = PropKind.initField
        if t.type == JT.star {
            isGen = true
            modifier = true
            try next()
        } else if t.type == JT.ident && t.flags & JTF.escaped == 0
                    && (t.atom == atoms.async_ || t.atom == atoms.get || t.atom == atoms.set) {
            let p = try peek()
            switch p.type {
            case JT.colon, JT.comma, JT.rbrace, JT.lparen, JT.assign: break      // the word is the name itself
            default:
                modifier = true
                if t.atom == atoms.async_ {
                    if p.flags & JTF.newlineBefore != 0 {
                        throw unexpected(p, "Expected a property name following keyword 'async'")
                    }
                    isAsync = true
                    try next()
                    if tok == JT.star { isGen = true; try next() }
                } else {
                    kind = t.atom == atoms.get ? .getter : .setter
                    try next()
                    if !isPropertyKeyStart(tok) { throw unexpected() }
                }
            }
        }
        let kt = token
        var computed = false
        let key = try parsePropertyKey(&computed)
        let cf: UInt16 = computed ? NF.computed : 0
        if modifier || tok == JT.lparen {
            if tok != JT.lparen {
                throw unexpected(kind == .getter ? "Expected a parameter list for getter definition"
                                 : kind == .setter ? "Expected a parameter list for setter definition"
                                 : "Expected a parenthesis for argument list")
            }
            let syntax: FuncSyntax = kind == .getter ? .getter : kind == .setter ? .setter : .method
            let f = try parseMethod(start: ps, syntax: syntax, isAsync: isAsync, isGenerator: isGen)
            return node(.property, ps, op: kind == .initField ? PropKind.method.rawValue : kind.rawValue,
                        flags: cf, a: key, b: f)
        }
        if tok == JT.colon {
            try next()
            coverDefer = true
            let v = try parseAssignment()
            let prop = node(.property, ps, flags: cf, a: key, b: v)
            if !computed && isProtoName(kt) {
                if !protoSeen { protoSeen = true } else if coverInitProperty == 0 { coverInitProperty = prop }
            }
            return prop
        }
        if computed || !JT.isIdentifierName(kt.type) {
            if kt.type == JT.string { throw unexpected("Expected an identifier as property name") }
            throw unexpected("Expected ':' after property name")
        }
        // IdentifierReference shorthand `{a}` or CoverInitializedName `{a = 1}`.
        if tok == JT.comma || tok == JT.rbrace {
            try checkShorthand(kt, withInit: false)
            return node(.property, ps, op: PropKind.shorthand.rawValue, a: key, b: key)
        }
        if tok != JT.assign { throw colonError(key) }
        try checkShorthand(kt, withInit: true)
        let eq = token
        try next()
        let initial: NodeID
        do throws(JustParseError) { initial = try parseAssignment() } catch {
            // JSC blames the `=` for any error in the initializer.
            if error.kind != .syntax { throw error }
            throw unexpected(eq, "Expected a ':' following the property name '\(nameText(ast[key].start, ast[key].end, ast[key].flags & NF.escaped != 0))'")
        }
        let prop = node(.property, ps, op: PropKind.shorthand.rawValue, a: key, b: key, c: initial)
        if coverInitProperty == 0 { coverInitProperty = prop }
        return prop
    }

    /// "Unexpected token '='. Expected a ':' following the property name 'a'." (the current token is the offender).
    @inline(never)
    private func colonError(_ key: NodeID) -> JustParseError {
        let n = ast[key]
        return unexpected(token, "Expected a ':' following the property name '\(nameText(n.start, n.end, n.flags & NF.escaped != 0))'")
    }

    @inline(never)
    private func colonError(_ t: JustToken) -> JustParseError {
        unexpected(token, "Expected a ':' following the property name '\(nameText(t.start, t.end, t.flags & JTF.escaped != 0))'")
    }

    /// The name an identifier node spells, with `\u` escapes decoded (JSC's messages show the decoded name).
    private func nameText(_ s: UInt32, _ e: UInt32, _ escaped: Bool) -> String {
        let src = justSourceText(ast.source, Int(s), Int(e))
        if !escaped { return src }
        var out = String.UnicodeScalarView()
        var it = Array(src.unicodeScalars)[...]
        while let c = it.popFirst() {
            guard c == "\\", it.first == "u" else { out.append(c); continue }
            it.removeFirst()
            var hex = ""
            if it.first == "{" { it.removeFirst(); while let h = it.popFirst(), h != "}" { hex.unicodeScalars.append(h) } }
            else { for _ in 0..<4 { if let h = it.popFirst() { hex.unicodeScalars.append(h) } } }
            if let v = UInt32(hex, radix: 16), let u = Unicode.Scalar(v) { out.append(u) }
        }
        return String(out)
    }

    /// Does the key token spell `__proto__` (identifier, escaped identifier, or string with that value)?
    @inline(never)
    private func isProtoName(_ t: JustToken) -> Bool {
        if t.type == JT.ident {
            return (t.end - t.start == 9 || t.flags & JTF.escaped != 0) && t.atom == atoms.intern("__proto__")
        }
        if t.type == JT.string && t.lit.count == 9 { return ast.litString(t.lit) == "__proto__" }
        return false
    }

    /// Can the name token `t` be an IdentifierReference shorthand here? (`withInit`: `{a = 1}`, then a name that
    /// cannot be assigned to gets JSC's "Expected a ':'" error instead of the shorthand texts.) Escaped
    /// keywords are accepted without an initializer, as JSC does.
    @inline(never)
    private func checkShorthand(_ t: JustToken, withInit: Bool) throws(JustParseError) {
        let ty = t.type
        if t.flags & JTF.escaped != 0 {
            if t.aux != 0 && withInit { throw colonError(t) }
            return
        }
        var msg: String? = nil
        if JT.isReserved(ty) {
            msg = "Cannot use the keyword '\(JT.spelling(ty))' as a shorthand property name."
        } else if strict && JT.isStrictReserved(ty) {
            let w = JT.spelling(ty)
            msg = ty == JT.kLet || ty == JT.kYield ? "Cannot use '\(w)' as a shorthand property name in strict mode."
                : "Cannot use the reserved word '\(w)' as a shorthand property name in strict mode."
        } else if ty == JT.kYield && inContext(PC.generator) {
            msg = "Cannot use 'yield' as a shorthand property name in a generator function."
        } else if ty == JT.kAwait && inContext(PC.awaitReserved) {
            msg = inContext(PC.staticBlock) ? "Cannot use 'await' as a shorthand property name in a static block."
                : inContext(PC.async) ? "Cannot use 'await' as a shorthand property name in an async function."
                : "Cannot use 'await' as a shorthand property name in a module."
        }
        if let m = msg {
            if withInit { throw colonError(t) }
            throw fail(m, at: Int(t.start))
        }
        if withInit {
            if strict && (t.atom == atoms.eval || t.atom == atoms.arguments) {
                throw colonError(t)
            }
        } else if t.atom == atoms.arguments && fn.flags & (PC.staticBlock | PC.classFieldInit) != 0 {
            if inContext(PC.staticBlock) { throw fail("Cannot use 'arguments' as an identifier in static block.", at: Int(t.start)) }
            throw fail("Cannot reference 'arguments' in class field initializer.", at: Int(t.start))
        }
    }
}
