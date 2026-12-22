// ParseModules.swift — PARSE-09 owns this file (docs/JUST_PARSER.md §8). Module goal: `import` / `export`
// declarations at a module's top level. Error texts are JavaScriptCore's (jsc `checkModuleSyntax`).
// The early errors that need the whole module (duplicate exports, undeclared local exports, duplicate import
// bindings) are in `ModuleEarlyErrors.swift`, run once at the end of `parseProgram`.
//
// AST shapes (AST.swift comments are normative; additions made here):
//  - `importSpecifier`: default / namespace: a = 0, b = local binding; named: a = imported name (identifier or
//    stringLit), b = local binding (the same node as `a` for `{x}`).
//  - `exportNamed` carries its `with {…}` attributes (re-exports only) as a list in slots (e, op): e = list start,
//    op = count (at most 255). `exportAll` uses L(c,d) as documented.
//  - `exportDefault`: op 0 = AssignmentExpression, 1 = hoisted function declaration (named or anonymous: the
//    anonymous one is parsed with FuncSyntax.expression), 2 = class declaration (anonymous: ClassSyntax.expression).
//  - Attribute keys are not restricted to `type` (the host rejects unknown keys at load time); JSC rejects them
//    while parsing.

nonisolated extension JustParser {
    /// Token `import` at a module's top level, not followed by `(` or `.`: an `importDecl`.
    func parseImportDeclaration() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        let m = ast.listMark()
        var source: NodeID
        if tok == JT.string {
            source = parseStringLiteralNode()
            try next()
        } else {
            if tok == JT.star {
                ast.listPush(try parseNamespaceImport())
            } else if tok == JT.lbrace {
                try parseNamedImports()
            } else {
                let ds = start
                let local = try parseImportBinding("Expected namespace import or import list")
                ast.listPush(node(.importSpecifier, ds, op: ImportKind.default.rawValue, b: local))
                if try eat(JT.comma) {
                    if tok == JT.star { ast.listPush(try parseNamespaceImport()) }
                    else if tok == JT.lbrace { try parseNamedImports() }
                    else { throw expected("Expected namespace import or import list") }
                }
            }
            source = try parseFromClause("Expected 'from' before imported module name")
        }
        let specs = ast.listEnd(m)
        let attrs = try parseImportAttributes()
        try consumeSemicolon("Expected a ';' following a targeted import declaration")
        return node(.importDecl, s, a: source, b: specs.start, c: specs.count, d: attrs.start, e: attrs.count)
    }

    /// Token `export` at a module's top level: `exportNamed` / `exportDefault` / `exportAll`.
    func parseExportDeclaration() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        switch tok {
        case JT.star:
            return try parseExportAll(s)
        case JT.kDefault:
            return try parseExportDefault(s)
        case JT.lbrace:
            return try parseExportList(s)
        case JT.kVar:
            return node(.exportNamed, s, a: try parseVariableStatement(.var))
        case JT.kLet:
            return node(.exportNamed, s, a: try parseVariableStatement(.let))
        case JT.kConst:
            return node(.exportNamed, s, a: try parseVariableStatement(.const))
        case JT.kFunction:
            return node(.exportNamed, s, a: try parseFunction(start: start, syntax: .declaration, isAsync: false))
        case JT.kClass:
            return node(.exportNamed, s, a: try parseClass(start: start, syntax: .declaration))
        case JT.ident where isContextual(atoms.async_):
            let fs = start
            let p = try peek()
            if p.type != JT.kFunction || p.flags & JTF.newlineBefore != 0 {
                throw fail("Expected 'function' keyword following 'async' keyword with no preceding line terminator.")
            }
            try next()
            return node(.exportNamed, s, a: try parseFunction(start: fs, syntax: .declaration, isAsync: true))
        default:
            throw expected("Expected either a declaration or a variable statement")
        }
    }

    // MARK: export forms

    private func parseExportDefault(_ s: UInt32) throws(JustParseError) -> NodeID {
        try next()
        var kind: UInt8 = 0
        let decl: NodeID
        if tok == JT.kFunction {
            kind = 1
            decl = try parseDefaultFunction(start: start, isAsync: false)
        } else if tok == JT.kClass {
            kind = 2
            let anonymous = try nextIsNotName()
            decl = try parseClass(start: start, syntax: anonymous ? .expression : .declaration)
        } else if isContextual(atoms.async_), try asyncFunctionFollows() {
            kind = 1
            let fs = start
            try next()
            decl = try parseDefaultFunction(start: fs, isAsync: true)
        } else {
            decl = try parseAssignment()
            try consumeSemicolon("Expected a ';' following a targeted export declaration")
        }
        return node(.exportDefault, s, op: kind, a: decl)
    }

    /// `function` (current token) with no name (`function (` / `function* (`): an expression-syntax function that the
    /// `exportDefault` node marks as a declaration; named: an ordinary declaration binding its name.
    private func parseDefaultFunction(start fs: UInt32, isAsync: Bool) throws(JustParseError) -> NodeID {
        let st = lx.save()
        try next()
        if tok == JT.star { try next() }
        let anonymous = tok == JT.lparen
        lx.restore(st)
        return try parseFunction(start: fs, syntax: anonymous ? .expression : .declaration, isAsync: isAsync)
    }

    /// Current token `class`: is the token after it not a binding name (`class {` / `class extends`)?
    private func nextIsNotName() throws(JustParseError) -> Bool {
        let p = try peek()
        return p.type == JT.lbrace || p.type == JT.kExtends
    }

    private func asyncFunctionFollows() throws(JustParseError) -> Bool {
        let p = try peek()
        return p.type == JT.kFunction && p.flags & JTF.newlineBefore == 0
    }

    private func parseExportAll(_ s: UInt32) throws(JustParseError) -> NodeID {
        try next()
        var name: NodeID = 0
        if isContextual(atoms.as_) {
            try next()
            name = try parseModuleExportName("Expected an exported name or a module export name string for the export declaration")
        }
        let source = try parseFromClause("Expected 'from' before exported module name")
        let attrs = try parseImportAttributes()
        try consumeSemicolon("Expected a ';' following a targeted export declaration")
        return node(.exportAll, s, a: source, b: name, c: attrs.start, d: attrs.count)
    }

    private func parseExportList(_ s: UInt32) throws(JustParseError) -> NodeID {
        try next()
        let m = ast.listMark()
        var badLocal = -1               // offset of the first keyword / string local (illegal without `from`)
        var badIsString = false
        while tok != JT.rbrace {
            let t0 = token
            let local = try parseModuleExportName("Expected a variable name or a module export name string for the export declaration")
            if badLocal < 0 && (t0.type != JT.ident || (t0.flags & JTF.escaped != 0 && t0.aux != 0)) {
                badLocal = Int(t0.start); badIsString = t0.type == JT.string
            }
            var exported = local
            if isContextual(atoms.as_) {
                try next()
                exported = try parseModuleExportName("Expected an exported name or a module export name string for the export declaration")
            }
            ast.listPush(ast.add(.exportSpecifier, start: t0.start, end: prevEnd, a: local, b: exported))
            if !(try eat(JT.comma)) { break }
        }
        try expectOrFail(JT.rbrace, "Expected '}' to end an export list")
        let specs = ast.listEnd(m)
        var source: NodeID = 0
        var attrs = ASTList()
        if isContextual(atoms.from) {
            try next()
            source = try parseModuleSpecifier()
            attrs = try parseImportAttributes()
            if attrs.count > 255 { throw limitError() }
        } else if badLocal >= 0 {
            throw fail(badIsString ? "Cannot use module export names if they reference variable names in the current module."
                                   : "Cannot use keyword as exported variable name.", at: badLocal)
        }
        try consumeSemicolon("Expected a ';' following a targeted export declaration")
        return node(.exportNamed, s, op: UInt8(attrs.count), a: 0, b: specs.start, c: specs.count, d: source, e: attrs.start)
    }

    // MARK: errors

    /// JSC's "Unexpected <token>. <message>." for the module forms: a template token is named "token '`'"; the
    /// reserved-word specials (`enum`, strict-reserved words) get the message from `unexpected` (Parser.swift).
    private func expected(_ message: StaticString) -> JustParseError {
        var e = unexpected(message)
        if tok == JT.eof { return e }
        if tok == JT.template { e.message = "Unexpected token '`'. \(message)." }
        return e
    }

    private func expectOrFail(_ t: Int, _ message: StaticString) throws(JustParseError) {
        if tok != t { throw expected(message) }
        try next()
    }

    // MARK: import pieces

    /// `* as local` (current token `*`).
    private func parseNamespaceImport() throws(JustParseError) -> NodeID {
        let s = start
        try next()
        if !isContextual(atoms.as_) { throw expected("Expected 'as' before imported binding name") }
        try next()
        let local = try parseImportBinding("Expected a variable name for the import declaration")
        return node(.importSpecifier, s, op: ImportKind.namespace.rawValue, b: local)
    }

    /// `{ a, b as c, 'd' as e }` (current token `{`); pushes the specifiers on the open list.
    private func parseNamedImports() throws(JustParseError) {
        try next()
        while tok != JT.rbrace {
            let t0 = token
            let imported = try parseModuleExportName("Expected an imported name or a module export name string for the import declaration")
            let local: NodeID
            if isContextual(atoms.as_) {
                try next()
                local = try parseImportBinding("Expected a variable name for the import declaration")
            } else {
                if t0.type == JT.string { throw expected("Expected 'as' after the module export name string") }
                try checkImportedBindingName(t0)
                local = imported
            }
            ast.listPush(ast.add(.importSpecifier, start: t0.start, end: prevEnd, op: ImportKind.named.rawValue, a: imported, b: local))
            if !(try eat(JT.comma)) { break }
        }
        try expectOrFail(JT.rbrace, "Expected '}' to end an import list")
    }

    /// An imported binding name: an identifier (not `eval` / `arguments`: modules are strict) or `await` (error).
    /// Anything else is "Unexpected …. <message>".
    private func parseImportBinding(_ message: StaticString) throws(JustParseError) -> NodeID {
        let t = token
        if t.type != JT.ident && t.type != JT.kAwait { throw expected(message) }
        if t.type == JT.ident && t.flags & JTF.escaped != 0 && t.aux != 0 { throw lx.unexpected(t) }
        try checkImportedBindingName(t)
        let id = identifierNode()
        try next()
        return id
    }

    /// `import {x}` / `import x` where the name is also the binding: it must be a legal BindingIdentifier.
    private func checkImportedBindingName(_ t: JustToken) throws(JustParseError) {
        if t.type == JT.kAwait { throw fail("Cannot use 'await' as an imported binding name.", at: Int(t.start)) }
        if t.type != JT.ident || (t.flags & JTF.escaped != 0 && t.aux != 0) {
            throw fail("Cannot use keyword as imported binding name.", at: Int(t.start))
        }
        if t.atom == atoms.eval || t.atom == atoms.arguments {
            throw fail("Cannot declare an imported binding named \(t.atom == atoms.eval ? "eval" : "arguments") in strict mode.",
                       at: Int(t.start))
        }
    }

    /// `from 'module'` (the current token must be `from`).
    private func parseFromClause(_ message: StaticString) throws(JustParseError) -> NodeID {
        if !isContextual(atoms.from) { throw expected(message) }
        try next()
        return try parseModuleSpecifier()
    }

    private func parseModuleSpecifier() throws(JustParseError) -> NodeID {
        if tok != JT.string { throw expected("Imported modules names must be string literals") }
        let id = parseStringLiteralNode()
        try next()
        return id
    }

    /// An IdentifierName (keywords included) or a string literal that is well-formed Unicode.
    private func parseModuleExportName(_ message: StaticString) throws(JustParseError) -> NodeID {
        if tok == JT.string {
            if lx.token.lit.kind == .units16 && hasLoneSurrogate(lx.token.lit) {
                throw expected("Expected a well-formed-unicode string for the module export name")
            }
            let id = parseStringLiteralNode()
            try next()
            return id
        }
        if !JT.isIdentifierName(tok) { throw expected(message) }
        let id = identifierNode()
        try next()
        return id
    }

    private func hasLoneSurrogate(_ l: JustLit) -> Bool {
        let u = ast.arena.units.base + Int(l.start)
        var i = 0
        let n = Int(l.count)
        while i < n {
            let c = u[i]
            if c >= 0xD800 && c <= 0xDBFF {
                if i + 1 < n && u[i + 1] >= 0xDC00 && u[i + 1] <= 0xDFFF { i += 2; continue }
                return true
            }
            if c >= 0xDC00 && c <= 0xDFFF { return true }
            i += 1
        }
        return false
    }

    /// A `stringLit` node for the current string token (not consumed).
    private func parseStringLiteralNode() -> NodeID {
        let t = lx.token
        var f: UInt16 = 0
        if t.flags & JTF.hasEscape != 0 { f |= NF.hasEscape }
        if t.flags & JTF.legacyOctal != 0 { f |= NF.legacyOctal }
        return ast.add(.stringLit, start: t.start, end: t.end, flags: f, a: ast.addLit(t.lit))
    }

    /// `with { key: 'value', … }` after a module specifier (a line break before `with` is allowed, as in the
    /// spec and test262; JSC treats it as a `with` statement).
    private func parseImportAttributes() throws(JustParseError) -> ASTList {
        if tok != JT.kWith { return ASTList() }
        try next()
        try expectOrFail(JT.lbrace, "Expected '{' to start import attributes")
        let m = ast.listMark()
        var seen: [JustAtom] = []
        while tok != JT.rbrace {
            let ks = start
            let isString = tok == JT.string
            if !isString && !JT.isIdentifierName(tok) { throw expected("Expected an attribute key") }
            let key = isString ? parseStringLiteralNode() : identifierNode()
            let atom = isString ? stringAtom(lx.token.lit) : lx.token.atom
            if seen.contains(atom) {
                throw unexpected(lx.token, "A duplicate key for import attributes '\(justAtomToSwiftString(atoms.sink.heap, atom))'")
            }
            seen.append(atom)
            try next()
            try expectOrFail(JT.colon, "Expected ':' after attribute key")
            if tok != JT.string { throw expected("Expected an attribute value") }
            let value = parseStringLiteralNode()
            try next()
            ast.listPush(ast.add(.importAttribute, start: ks, end: prevEnd, a: key, b: value))
            if !(try eat(JT.comma)) { break }
        }
        try expectOrFail(JT.rbrace, "Expected '}' to end an import attribute")
        return ast.listEnd(m)
    }
}
