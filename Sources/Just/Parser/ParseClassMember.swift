// ParseClassMember.swift — PARSE-08: one ClassElement (docs/JUST_PARSER.md §8): modifiers (`static`, `async`, `*`,
// `get` / `set`), keys (identifier name, string, number, `[computed]`, `#private`), methods, accessors, fields,
// `static { }` blocks, and the `constructor` / `prototype` / `#constructor` early errors. JSC's texts and its
// contextual-keyword decisions (verified against the system jsc).

nonisolated extension JustParser {

    /// The current token starts a property key (an IdentifierName, string, number, `[` or private name).
    @inline(__always)
    private func startsClassKey(_ t: Int) -> Bool {
        JT.isIdentifierName(t) || t == JT.string || t == JT.number || t == JT.lbracket || t == JT.privateName
    }

    /// A `classMember` node; the token is its first token, the token after it is current on return.
    func parseClassMember(_ cb: inout ClassBuild) throws(JustParseError) -> NodeID {
        let ms = start
        var isStatic = false
        var mstart = ms
        if tok == JT.kStatic {
            let p = try peek()                           // `static(){}`, `static = 1`, `static;` name a member `static`
            if p.type != JT.lparen && p.type != JT.assign && p.type != JT.semicolon {
                isStatic = true
                try next()
                mstart = start
                if tok == JT.lbrace { return try parseStaticBlock(&cb, ms) }
            }
        }
        var isAsync = false, isGen = false
        var accessor: UInt8 = 0                          // PrivKind.getter / .setter
        if tok == JT.ident && !token.has(JTF.escaped) {
            let a = token.atom
            if a == atoms.async_ {
                let p = try peek()
                if p.type != JT.lparen && p.type != JT.assign && p.type != JT.semicolon && p.flags & JTF.newlineBefore == 0 {
                    isAsync = true
                    try next()
                }
            } else if a == atoms.get || a == atoms.set {
                if startsClassKey(try peek().type) {
                    accessor = a == atoms.get ? PrivKind.getter : PrivKind.setter
                    try next()
                }
            }
        }
        if accessor == 0 && tok == JT.star { isGen = true; try next() }

        // The key.
        let kt = token
        var key: NodeID = 0
        var computed = false
        switch tok {
        case JT.privateName:
            key = ast.add(.privateName, start: kt.start, end: kt.end, flags: PNF.resolved, a: Int32(bitPattern: kt.atom))
            try next()
        case JT.lbracket:
            try next()
            let savedIn = allowIn
            allowIn = true
            key = try parseAssignment()
            allowIn = savedIn
            try expect(JT.rbracket, "Expected ']' to end a computed property name")
            computed = true
        case JT.string, JT.number:
            key = try parsePrimary()
        case JT.lbrace:
            throw unexpected("Cannot parse static block without 'static'")
        case JT.template:
            throw fail("Unexpected token '`'")
        default:
            if !JT.isIdentifierName(tok) { throw unexpected() }
            key = identifierNode()
            try next()
        }
        let isPrivate = kt.type == JT.privateName
        let named = computed || isPrivate ? 0 : classKeyName(key)    // 1 constructor, 2 prototype
        let flags: UInt16 = (isStatic ? NF.static : 0) | (computed ? NF.computed : 0)

        if tok != JT.lparen {
            // A field: `x`, `x = v`, then `;` / ASI / `}`.
            if accessor != 0 { throw unexpected(accessor == PrivKind.getter ? "Expected a parameter list for getter definition"
                                                                              : "Expected a parameter list for setter definition") }
            if isGen && isAsync { throw unexpected("Expected an opening '(' before a async generator method's parameter list") }
            if isGen { throw unexpected("Expected an opening '(' before a generator method's parameter list") }
            if isAsync { throw unexpected("Expected an opening '(' before a async method's parameter list") }
            if named == 1 { throw fail("Cannot declare class field named 'constructor'.", at: Int(kt.start)) }
            if named == 2 && isStatic { throw fail("Cannot declare a static field named 'prototype'.", at: Int(kt.start)) }
            if isPrivate {
                if isPrivateConstructor(kt) { throw fail("Cannot declare private class field named '#constructor'.", at: Int(kt.start)) }
                try declarePrivateName(&cb, atom: kt.atom, kind: PrivKind.field, isStatic: isStatic, at: Int(kt.start))
            }
            var value: NodeID = 0
            if tok == JT.assign {
                try next()
                let saved = enterFunction(flags: PC.newTarget | PC.superProperty | PC.classFieldInit | (fn.flags & PC.staticBlock), funcIndex: fn.funcIndex)
                do { value = try parseAssignment() } catch { leaveFunction(saved); throw error }
                leaveFunction(saved)
            }
            try consumeSemicolon("Expected a ';' following a class field")
            return node(.classMember, ms, op: MemberKind.field.rawValue, flags: flags, a: key, b: value)
        }

        // A method, accessor or constructor.
        var kind = MemberKind.method
        var syntax = FuncSyntax.method
        var ff = FF.method | FF.strict
        var jk = JustFnKind.method
        if accessor == PrivKind.getter { kind = .getter; syntax = .getter; ff |= FF.getter; jk = JustFnKind.getter }
        else if accessor == PrivKind.setter { kind = .setter; syntax = .setter; ff |= FF.setter; jk = JustFnKind.setter }
        else if isAsync && isGen { ff |= FF.async | FF.generator; jk = JustFnKind.asyncGenerator }
        else if isAsync { ff |= FF.async; jk = JustFnKind.async }
        else if isGen { ff |= FF.generator; jk = JustFnKind.generator }
        if isStatic { ff |= FF.static }
        var isCtor = false
        if named == 1 && !isStatic {
            if accessor != 0 { throw fail("Cannot declare a getter or setter named 'constructor'.", at: Int(kt.start)) }
            if isAsync || isGen {
                throw fail("Cannot declare \(isAsync && isGen ? "an async generator method" : isAsync ? "an async method" : "a generator method") named 'constructor'.", at: Int(kt.start))
            }
            if cb.ctorIndex >= 0 { throw fail("Cannot declare multiple constructors in a single class.", at: Int(kt.start)) }
            isCtor = true
            kind = .constructor
            syntax = .constructor
            ff = FF.method | FF.strict | FF.classConstructor | (cb.derived ? FF.derived : 0)
            jk = cb.derived ? JustFnKind.derivedCtor : JustFnKind.classCtor
        }
        if named == 2 && isStatic { throw fail("Cannot declare a static method named 'prototype'.", at: Int(kt.start)) }
        if isPrivate {
            if isPrivateConstructor(kt) {
                throw fail(accessor != 0 ? "Cannot declare a private accessor named '#constructor'." : "Cannot declare a private method named '#constructor'.", at: Int(kt.start))
            }
            try declarePrivateName(&cb, atom: kt.atom, kind: accessor != 0 ? accessor : PrivKind.method, isStatic: isStatic, at: Int(kt.start))
        }
        var pc = PC.function | PC.newTarget | PC.superProperty
        if isCtor && cb.derived { pc |= PC.superCall }
        if isAsync { pc |= PC.async }
        if isGen { pc |= PC.generator }
        let f = try parseClassMethodBody(start: mstart, syntax: syntax, kind: jk, ff: ff, pc: pc)
        if isCtor {
            cb.ctorIndex = cb.memberCount
            cb.ctorFunc = ast[f].a
        }
        return node(.classMember, ms, op: kind.rawValue, flags: flags, a: key, b: f)
    }

    /// `static { StatementList }`: the token is `{`. A `function` node (syntax `.staticBlock`) is the member's value.
    private func parseStaticBlock(_ cb: inout ClassBuild, _ ms: UInt32) throws(JustParseError) -> NodeID {
        var rec = ASTFunc()
        rec.parent = fn.funcIndex
        rec.syntax = FuncSyntax.staticBlock.rawValue
        rec.kind = JustFnKind.staticBlock
        rec.flags = FF.method | FF.static | FF.staticBlock | FF.strict | FF.simpleParams
        rec.srcStart = start
        rec.bodyStart = start
        let idx = ast.addFunc(rec)
        let saved = enterFunction(flags: PC.staticBlock | PC.newTarget | PC.superProperty, funcIndex: idx)
        let bs = start
        try next()
        let body: ASTList
        do { body = try parseBody(end: JT.rbrace, directives: false) } catch { leaveFunction(saved); throw error }
        if tok != JT.rbrace { leaveFunction(saved); throw unexpected() }
        let end = token.end
        leaveFunction(saved)
        try next()
        var r = ast.funcs[Int(idx)]
        r.body = body; r.srcStart = bs; r.srcEnd = end; r.bodyStart = bs; r.bodyEnd = end
        let fnode = ast.add(.function, start: bs, end: end, op: FuncSyntax.staticBlock.rawValue, a: idx)
        r.node = fnode
        ast.funcs[Int(idx)] = r
        return node(.classMember, ms, op: MemberKind.staticBlock.rawValue, flags: NF.static, a: 0, b: fnode)
    }

    /// 1 if the (non-computed, non-private) key is named `constructor`, 2 if `prototype`, else 0.
    private func classKeyName(_ key: NodeID) -> Int {
        let n = ast[key]
        if n.kind == .identifier {
            let a = UInt32(bitPattern: n.a)
            return a == atoms.constructor ? 1 : a == atoms.prototype ? 2 : 0
        }
        guard n.kind == .stringLit else { return 0 }
        let l = ast.lit(Int(n.a))
        if l.count != 11 && l.count != 9 { return 0 }
        let u = ast.litUnits(l)
        return u.elementsEqual("constructor".utf16) ? 1 : u.elementsEqual("prototype".utf16) ? 2 : 0
    }

    private func isPrivateConstructor(_ t: JustToken) -> Bool {
        t.end - t.start == 12 && justSourceText(ast.source, Int(t.start), Int(t.end)) == "#constructor"
    }
}
