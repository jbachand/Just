// ParseClassFunc.swift — PARSE-08: the function side of a class method / accessor / constructor: the parameter
// list and the body, entered through `enterFunction`. docs/JUST_PARSER.md §8 gives PARSE-06 only `parseFunction`
// (token `function`) and `parseArrowFunction`; class members start at `(`, so this is the class's own entry. It
// builds exactly what `ParseFunctions.swift` builds for a function expression (an `ASTFunc` record + a `function`
// node), so PARSE-06 can replace the body with a call to its own method-body routine without touching callers.

nonisolated extension JustParser {

    /// Token `(` of a method's parameter list: the whole function (parameters + `{ body }`). `syntax` .getter /
    /// .setter restrict the parameters; `ff` / `pc` are the record's `FF` bits and the body's `PC` context bits.
    /// `start` is the `srcStart` (the `async` / `get` / `*` / key of the method definition, not `static`).
    func parseClassMethodBody(start s: UInt32, syntax: FuncSyntax, kind: UInt8, ff: UInt32, pc: UInt32) throws(JustParseError) -> NodeID {
        var rec = ASTFunc()
        rec.parent = fn.funcIndex
        rec.syntax = syntax.rawValue
        rec.kind = kind
        rec.flags = ff
        rec.srcStart = s
        let idx = ast.addFunc(rec)
        let saved = enterFunction(flags: pc | PC.params, funcIndex: idx)
        var length: UInt16 = 0
        var simple = true, sawDefault = false, hasExpr = false
        try expect(JT.lparen)
        let mark = ast.listMark()
        if syntax == .getter {
            if tok != JT.rparen { throw unexpected("getter functions must have no parameters") }
        } else if syntax == .setter {
            if tok == JT.rparen { throw unexpected("setter functions must have one parameter") }
            try parseParameter(&simple, &sawDefault, &hasExpr, &length)
            if tok != JT.rparen { throw unexpected("setter functions must have one parameter") }
        } else {
            while tok != JT.rparen {
                if tok == JT.ellipsis {
                    let rs = start
                    try next()
                    let target = try parseParameterTarget(&simple)
                    ast.listPush(node(.rest, rs, a: target))
                    simple = false
                    if tok == JT.comma { throw unexpected("Rest parameter should be the last parameter in a function declaration") }
                    break
                }
                try parseParameter(&simple, &sawDefault, &hasExpr, &length)
                if tok == JT.comma { try next() } else { break }
            }
        }
        let params = ast.listEnd(mark)
        try checkDuplicateParameters(params)
        if tok != JT.rparen { throw unexpected("Expected a ')' or a ',' after a parameter declaration") }
        try next()
        fn.flags &= ~PC.params
        if tok != JT.lbrace { throw unexpected("Expected an opening '{' at the start of a method body") }
        let bs = start
        try next()
        let body = try parseBody(end: JT.rbrace, directives: true)
        if tok != JT.rbrace { throw unexpected() }
        let end = token.end
        var flags = ff
        if let d = useStrictDirective(body) {
            flags |= FF.useStrictDirective
            if !simple { throw fail("'use strict' directive not allowed inside a function with a non-simple parameter list.", at: Int(d)) }
        }
        if simple { flags |= FF.simpleParams }
        if hasExpr { flags |= FF.hasParamExpressions }
        leaveFunction(saved)
        try next()
        var r = ast.funcs[Int(idx)]
        r.params = params; r.body = body; r.flags = flags; r.length = length
        r.bodyStart = bs; r.bodyEnd = end; r.srcEnd = end
        let n = ast.add(.function, start: s, end: end, op: syntax.rawValue, a: idx)
        r.node = n
        ast.funcs[Int(idx)] = r
        return n
    }

    /// One parameter: BindingElement (`x`, `x = d`, `[..]` / `{..}` with an optional default); pushed to the open list.
    private func parseParameter(_ simple: inout Bool, _ sawDefault: inout Bool, _ hasExpr: inout Bool,
                                _ length: inout UInt16) throws(JustParseError) {
        let ps = start
        var target = try parseParameterTarget(&simple)
        if tok == JT.assign {
            try next()
            let d = try parseAssignment()
            target = node(.assignPattern, ps, a: target, b: d)
            simple = false; sawDefault = true; hasExpr = true
        }
        if !sawDefault { length += 1 }
        ast.listPush(target)
    }

    private func parseParameterTarget(_ simple: inout Bool) throws(JustParseError) -> NodeID {
        if tok == JT.lbracket || tok == JT.lbrace { simple = false; return try parseBindingPattern() }
        return try parseBindingIdentifier(.parameter)
    }

    /// Class code is strict: `(a, a)` / `(a, a = 1)` is an error. Only plain names (with an optional default) are compared.
    private func checkDuplicateParameters(_ params: ASTList) throws(JustParseError) {
        let items = ast.items(params)
        if items.count < 2 { return }
        func nameOf(_ id: NodeID) -> NodeID {
            let n = ast[id]
            let t = n.kind == .assignPattern ? NodeID(n.a) : id
            return ast.kind(t) == .identifier ? t : 0
        }
        for i in 1..<items.count {
            let x = nameOf(items[i])
            if x == 0 { continue }
            for j in 0..<i where nameOf(items[j]) != 0 && ast[nameOf(items[j])].a == ast[x].a {
                throw fail("Cannot declare a parameter named '\(text(x))' in strict mode as it has already been declared.",
                           at: Int(ast[x].start))
            }
        }
    }

    /// Offset of an own `"use strict"` directive in the directive prologue of `body`, if any.
    private func useStrictDirective(_ body: ASTList) -> UInt32? {
        for id in ast.items(body) {
            let n = ast[id]
            guard n.kind == .exprStmt, n.flags & NF.directive != 0 else { return nil }
            let e = ast[NodeID(n.a)]
            if e.end - e.start == 12 && e.flags & NF.hasEscape == 0
                && justSourceText(ast.source, Int(e.start) + 1, Int(e.end) - 1) == "use strict" { return e.start }
        }
        return nil
    }
}
