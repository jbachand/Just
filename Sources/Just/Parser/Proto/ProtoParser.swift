// Parser.swift — recursive-descent + precedence-climbing parser -> AST.
//
// Produces the Node tree the compiler lowers. The skeleton parses the wave-1
// subset in full (declarations, control flow, functions/closures/arrows,
// objects, arrays, the operator grammar, try/catch, new/call/member). Nodes it
// does not yet build (classes, generators, template literals, destructuring,
// modules) are parsed by wave-2 agents; where unsupported it throws a
// SyntaxError-style ParseError, never a wrong tree.
//
// Error text matches JavaScriptCore wording where it is observable (spec §8):
// "Unexpected token …", "Unexpected end of script".

import Foundation

nonisolated struct ParseError: Error { var message: String; var pos: SrcPos }

nonisolated final class Parser {
    private let lexer: Lexer
    private var cur: Token
    private var ahead: Token?
    /// CORE-20: inside a generator body `yield` is an operator (YieldExpression), elsewhere an identifier.
    private var inGenerator = false

    init(_ source: String) throws {
        lexer = Lexer(source)
        cur = try lexer.next()
    }

    // MARK: Token helpers

    @discardableResult private func advance() throws -> Token {
        let t = cur
        if let a = ahead { cur = a; ahead = nil } else { cur = try lexer.next() }
        return t
    }
    private func peek() throws -> Token {
        if ahead == nil { ahead = try lexer.next() }
        return ahead!
    }
    private func isPunct(_ s: String) -> Bool { if case .punct(let p) = cur.tok { return p == s }; return false }
    private func isKeyword(_ s: String) -> Bool { if case .keyword(let k) = cur.tok { return k == s }; return false }
    private func eatPunct(_ s: String) throws -> Bool { if isPunct(s) { try advance(); return true }; return false }
    private func eatKeyword(_ s: String) throws -> Bool { if isKeyword(s) { try advance(); return true }; return false }
    private func expectPunct(_ s: String) throws {
        guard isPunct(s) else { throw err("Unexpected token, expected '\(s)'") }
        try advance()
    }
    private func err(_ m: String) -> ParseError { ParseError(message: m, pos: cur.pos) }

    private func identName() throws -> String {
        switch cur.tok {
        case .ident(let n): try advance(); return n
        case .keyword(let k): try advance(); return k   // contextual keywords as names
        default: throw err("Unexpected token, expected identifier")
        }
    }

    // Automatic semicolon insertion: consume a `;`, or accept `}`, EOF, or a
    // preceding newline.
    private func consumeSemicolon() throws {
        if try eatPunct(";") { return }
        if isPunct("}") || cur.tok == .eof || cur.newlineBefore { return }
        throw err("Unexpected token (expected ';')")
    }

    // MARK: Program

    func parseProgram() throws -> Node {
        var stmts: [Node] = []
        while cur.tok != .eof { stmts.append(try parseStatement()) }
        return .program(stmts)
    }

    // MARK: Statements

    private func parseStatement() throws -> Node {
        switch cur.tok {
        case .punct("{"): return try parseBlock()
        case .punct(";"): try advance(); return .emptyStmt
        case .keyword(let k):
            switch k {
            case "var", "let", "const": return try parseVarDecl()
            case "function": return try parseFunctionDecl()
            case "async":
                // CORE-20: `async function` (no line terminator between the two).
                let nx = try peek()
                if nx.tok == .keyword("function"), !nx.newlineBefore {
                    try advance()
                    return .functionDecl(try parseFunction(isDecl: true, isAsync: true))
                }
            case "if": return try parseIf()
            case "for": return try parseFor()
            case "while": return try parseWhile()
            case "do": return try parseDoWhile()
            case "return": return try parseReturn()
            case "break": try advance(); let l = try optionalLabel(); try consumeSemicolon(); return .breakStmt(label: l)
            case "continue": try advance(); let l = try optionalLabel(); try consumeSemicolon(); return .continueStmt(label: l)
            case "throw": return try parseThrow()
            case "try": return try parseTry()
            case "switch": return try parseSwitch()
            case "debugger": try advance(); try consumeSemicolon(); return .debuggerStmt
            default: break
            }
        default: break
        }
        // Labeled statement: ident ':'
        if case .ident(let name) = cur.tok, (try peek()).tok == .punct(":") {
            try advance(); try advance()
            return .labeledStmt(label: name, body: try parseStatement())
        }
        let e = try parseExpression()
        try consumeSemicolon()
        return .exprStmt(e)
    }

    private func optionalLabel() throws -> String? {
        if cur.newlineBefore { return nil }
        if case .ident(let n) = cur.tok { try advance(); return n }
        return nil
    }

    private func parseBlock() throws -> Node {
        try expectPunct("{")
        var stmts: [Node] = []
        while !isPunct("}") && cur.tok != .eof { stmts.append(try parseStatement()) }
        try expectPunct("}")
        return .blockStmt(stmts)
    }

    private func parseVarDecl() throws -> Node {
        guard case .keyword(let kind) = cur.tok else { throw err("expected declaration") }
        try advance()
        var decls: [(Node, Node?)] = []
        repeat {
            let target: Node = .identifier(try identName())
            var initializer: Node? = nil
            if try eatPunct("=") { initializer = try parseAssignment() }
            decls.append((target, initializer))
        } while try eatPunct(",")
        try consumeSemicolon()
        return .varDecl(kind: kind, decls: decls)
    }

    private func parseFunctionDecl() throws -> Node {
        let f = try parseFunction(isDecl: true)
        return .functionDecl(f)
    }

    private func parseFunction(isDecl: Bool, isAsync: Bool = false) throws -> Func {
        try expectKeyword("function")
        let isGen = try eatPunct("*")
        var name: String? = nil
        if case .ident(let n) = cur.tok { name = n; try advance() }
        else if isDecl { throw err("function declaration requires a name") }
        let savedGen = inGenerator
        inGenerator = isGen
        defer { inGenerator = savedGen }
        let params = try parseParams()
        let body = try parseBlock()
        return Func(name: name, params: params, body: body, isArrow: false,
                    isAsync: isAsync, isGenerator: isGen, isExpressionBody: false)
    }

    private func expectKeyword(_ k: String) throws {
        guard isKeyword(k) else { throw err("expected '\(k)'") }
        try advance()
    }

    private func parseParams() throws -> [Node] {
        try expectPunct("(")
        var params: [Node] = []
        while !isPunct(")") {
            if try eatPunct("...") {
                params.append(.spread(.identifier(try identName())))
            } else {
                let name: Node = .identifier(try identName())
                if try eatPunct("=") {
                    params.append(.assign(op: "=", target: name, value: try parseAssignment()))
                } else {
                    params.append(name)
                }
            }
            if !(try eatPunct(",")) { break }
        }
        try expectPunct(")")
        return params
    }

    private func parseIf() throws -> Node {
        try advance(); try expectPunct("(")
        let test = try parseExpression()
        try expectPunct(")")
        let cons = try parseStatement()
        var alt: Node? = nil
        if try eatKeyword("else") { alt = try parseStatement() }
        return .ifStmt(test: test, cons: cons, alt: alt)
    }

    private func parseFor() throws -> Node {
        try advance(); try expectPunct("(")
        var initializer: Node? = nil
        if isPunct(";") {
            // no init
        } else if isKeyword("var") || isKeyword("let") || isKeyword("const") {
            guard case .keyword(let kind) = cur.tok else { fatalError() }
            try advance()
            let target: Node = .identifier(try identName())
            if isKeyword("of") {
                try advance()
                let right = try parseAssignment(); try expectPunct(")")
                return .forOfStmt(left: .varDecl(kind: kind, decls: [(target, nil)]), right: right, body: try parseStatement())
            }
            if isKeyword("in") {
                try advance()
                let right = try parseExpression(); try expectPunct(")")
                return .forInStmt(left: .varDecl(kind: kind, decls: [(target, nil)]), right: right, body: try parseStatement())
            }
            var init0: Node? = nil
            if try eatPunct("=") { init0 = try parseAssignment() }
            var decls: [(Node, Node?)] = [(target, init0)]
            while try eatPunct(",") {
                let t: Node = .identifier(try identName())
                var iv: Node? = nil
                if try eatPunct("=") { iv = try parseAssignment() }
                decls.append((t, iv))
            }
            initializer = .varDecl(kind: kind, decls: decls)
        } else {
            let e = try parseExpression()
            if isKeyword("of") { try advance(); let r = try parseAssignment(); try expectPunct(")"); return .forOfStmt(left: e, right: r, body: try parseStatement()) }
            if isKeyword("in") { try advance(); let r = try parseExpression(); try expectPunct(")"); return .forInStmt(left: e, right: r, body: try parseStatement()) }
            initializer = .exprStmt(e)
        }
        try expectPunct(";")
        let test = isPunct(";") ? nil : try parseExpression()
        try expectPunct(";")
        let update = isPunct(")") ? nil : try parseExpression()
        try expectPunct(")")
        return .forStmt(initializer: initializer, test: test, update: update, body: try parseStatement())
    }

    private func parseWhile() throws -> Node {
        try advance(); try expectPunct("(")
        let test = try parseExpression(); try expectPunct(")")
        return .whileStmt(test: test, body: try parseStatement())
    }

    private func parseDoWhile() throws -> Node {
        try advance()
        let body = try parseStatement()
        try expectKeyword("while"); try expectPunct("(")
        let test = try parseExpression(); try expectPunct(")")
        _ = try eatPunct(";")
        return .doWhileStmt(body: body, test: test)
    }

    private func parseReturn() throws -> Node {
        try advance()
        if isPunct(";") || isPunct("}") || cur.tok == .eof || cur.newlineBefore {
            try consumeSemicolon(); return .returnStmt(nil)
        }
        let e = try parseExpression(); try consumeSemicolon()
        return .returnStmt(e)
    }

    private func parseThrow() throws -> Node {
        try advance()
        if cur.newlineBefore { throw err("Illegal newline after throw") }
        let e = try parseExpression(); try consumeSemicolon()
        return .throwStmt(e)
    }

    private func parseTry() throws -> Node {
        try advance()
        let block = try parseBlock()
        var catchParam: Node? = nil, catchBody: Node? = nil, finallyBody: Node? = nil
        if try eatKeyword("catch") {
            if try eatPunct("(") { catchParam = .identifier(try identName()); try expectPunct(")") }
            catchBody = try parseBlock()
        }
        if try eatKeyword("finally") { finallyBody = try parseBlock() }
        if catchBody == nil && finallyBody == nil { throw err("Missing catch or finally after try") }
        return .tryStmt(block: block, catchParam: catchParam, catchBody: catchBody, finallyBody: finallyBody)
    }

    private func parseSwitch() throws -> Node {
        try advance(); try expectPunct("(")
        let disc = try parseExpression(); try expectPunct(")"); try expectPunct("{")
        var cases: [SwitchCase] = []
        while !isPunct("}") && cur.tok != .eof {
            var test: Node? = nil
            if try eatKeyword("case") { test = try parseExpression() } else { try expectKeyword("default") }
            try expectPunct(":")
            var body: [Node] = []
            while !isPunct("}") && !isKeyword("case") && !isKeyword("default") && cur.tok != .eof {
                body.append(try parseStatement())
            }
            cases.append(SwitchCase(test: test, body: body))
        }
        try expectPunct("}")
        return .switchStmt(disc: disc, cases: cases)
    }

    // MARK: Expressions (precedence climbing)

    private func parseExpression() throws -> Node {
        var e = try parseAssignment()
        if isPunct(",") {
            var seq = [e]
            while try eatPunct(",") { seq.append(try parseAssignment()) }
            e = .sequence(seq)
        }
        return e
    }

    private func parseAssignment() throws -> Node {
        // CORE-20: YieldExpression (`yield`, `yield expr`, `yield* expr`) inside a generator body.
        if inGenerator, isKeyword("yield") {
            try advance()
            if try eatPunct("*") { return .unary(op: "yield*", operand: try parseAssignment(), prefix: true) }
            if cur.newlineBefore || cur.tok == .eof || isPunct(")") || isPunct("]") || isPunct("}") || isPunct(",")
                || isPunct(";") || isPunct(":") || isKeyword("in") {
                return .unary(op: "yield", operand: .undefinedLit, prefix: true)
            }
            return .unary(op: "yield", operand: try parseAssignment(), prefix: true)
        }
        // Arrow detection: `ident =>` or `( ... ) =>`.
        if let arrow = try tryParseArrow() { return arrow }
        let left = try parseConditional()
        if case .punct(let p) = cur.tok,
           ["=", "+=", "-=", "*=", "/=", "%=", "**=", "<<=", ">>=", ">>>=", "&=", "|=", "^=", "&&=", "||=", "??="].contains(p) {
            try advance()
            let right = try parseAssignment()
            return .assign(op: p, target: left, value: right)
        }
        return left
    }

    private func tryParseArrow() throws -> Node? {
        // `x => ...`
        if case .ident(let n) = cur.tok, (try peek()).tok == .punct("=>") {
            try advance(); try advance()
            return try finishArrow(params: [.identifier(n)])
        }
        // `async x =>` / `async (…) =>` (CORE-20)
        if isKeyword("async"), !((try peek()).newlineBefore) {
            let savedCur = cur, savedAhead = ahead
            let savedLexer = lexer.saveState()
            try advance()
            if case .ident(let n) = cur.tok, (try peek()).tok == .punct("=>") {
                try advance(); try advance()
                return try finishArrow(params: [.identifier(n)], isAsync: true)
            }
            if isPunct("("), let params = try speculativeArrowParams() {
                return try finishArrow(params: params, isAsync: true)
            }
            cur = savedCur; ahead = savedAhead; lexer.restoreState(savedLexer)
        }
        // `( … ) =>` — scan ahead speculatively.
        if isPunct("(") {
            if let params = try speculativeArrowParams() {
                return try finishArrow(params: params)
            }
        }
        return nil
    }

    private func speculativeArrowParams() throws -> [Node]? {
        // Save state, try to parse a param list followed by `=>`.
        let savedCur = cur, savedAhead = ahead
        let savedLexer = lexer.saveState()
        do {
            let params = try parseParams()
            if isPunct("=>") { try advance(); return params }
        } catch {}
        // rollback
        cur = savedCur; ahead = savedAhead; lexer.restoreState(savedLexer)
        return nil
    }

    private func finishArrow(params: [Node], isAsync: Bool = false) throws -> Node {
        let savedGen = inGenerator
        inGenerator = false
        defer { inGenerator = savedGen }
        if isPunct("{") {
            let body = try parseBlock()
            return .arrowFunction(Func(name: nil, params: params, body: body, isArrow: true, isAsync: isAsync, isGenerator: false, isExpressionBody: false))
        }
        let expr = try parseAssignment()
        return .arrowFunction(Func(name: nil, params: params, body: .returnStmt(expr), isArrow: true, isAsync: isAsync, isGenerator: false, isExpressionBody: true))
    }

    private func parseConditional() throws -> Node {
        let test = try parseBinary(0)
        if try eatPunct("?") {
            let cons = try parseAssignment()
            try expectPunct(":")
            let alt = try parseAssignment()
            return .conditional(test: test, cons: cons, alt: alt)
        }
        return test
    }

    // Binary operator precedence.
    private static let binPrec: [String: Int] = [
        "??": 1, "||": 2, "&&": 3, "|": 4, "^": 5, "&": 6,
        "==": 7, "!=": 7, "===": 7, "!==": 7,
        "<": 8, ">": 8, "<=": 8, ">=": 8, "instanceof": 8, "in": 8,
        "<<": 9, ">>": 9, ">>>": 9,
        "+": 10, "-": 10,
        "*": 11, "/": 11, "%": 11,
        "**": 12,
    ]

    private func parseBinary(_ minPrec: Int) throws -> Node {
        var left = try parseUnary()
        while true {
            let opName: String?
            if case .punct(let p) = cur.tok, Parser.binPrec[p] != nil { opName = p }
            else if isKeyword("instanceof") { opName = "instanceof" }
            else if isKeyword("in") { opName = "in" }
            else { opName = nil }
            guard let op = opName, let prec = Parser.binPrec[op], prec >= minPrec else { break }
            try advance()
            // ** is right-associative; others left.
            let nextMin = op == "**" ? prec : prec + 1
            let right = try parseBinary(nextMin)
            if op == "&&" || op == "||" || op == "??" {
                left = .logical(op: op, lhs: left, rhs: right)
            } else {
                left = .binary(op: op, lhs: left, rhs: right)
            }
        }
        return left
    }

    private func parseUnary() throws -> Node {
        if case .punct(let p) = cur.tok, ["!", "-", "+", "~"].contains(p) {
            try advance()
            return .unary(op: p, operand: try parseUnary(), prefix: true)
        }
        if case .punct(let p) = cur.tok, ["++", "--"].contains(p) {
            try advance()
            return .update(op: p, operand: try parseUnary(), prefix: true)
        }
        if isKeyword("typeof") { try advance(); return .unary(op: "typeof", operand: try parseUnary(), prefix: true) }
        if isKeyword("void") { try advance(); return .unary(op: "void", operand: try parseUnary(), prefix: true) }
        if isKeyword("delete") { try advance(); return .unary(op: "delete", operand: try parseUnary(), prefix: true) }
        if isKeyword("await") { try advance(); return .unary(op: "await", operand: try parseUnary(), prefix: true) }
        return try parsePostfix()
    }

    private func parsePostfix() throws -> Node {
        var e = try parseCallMember()
        if case .punct(let p) = cur.tok, ["++", "--"].contains(p), !cur.newlineBefore {
            try advance()
            e = .update(op: p, operand: e, prefix: false)
        }
        return e
    }

    private func parseCallMember() throws -> Node {
        var e: Node
        if isKeyword("new") {
            try advance()
            let callee = try parseCallMemberNoCall()
            var args: [Node] = []
            if isPunct("(") { args = try parseArgs() }
            e = .newExpr(callee: callee, args: args)
        } else {
            e = try parsePrimary()
        }
        return try parseCallTail(e)
    }

    private func parseCallMemberNoCall() throws -> Node {
        var e = try parsePrimary()
        while true {
            if try eatPunct(".") { e = .member(object: e, property: try identName(), optional: false) }
            else if isPunct("[") { try advance(); let k = try parseExpression(); try expectPunct("]"); e = .index(object: e, key: k, optional: false) }
            else { break }
        }
        return e
    }

    private func parseCallTail(_ start: Node) throws -> Node {
        var e = start
        while true {
            if try eatPunct(".") {
                e = .member(object: e, property: try identName(), optional: false)
            } else if try eatPunct("?.") {
                if isPunct("(") { e = .call(callee: e, args: try parseArgs(), optional: true) }
                else if isPunct("[") { try advance(); let k = try parseExpression(); try expectPunct("]"); e = .index(object: e, key: k, optional: true) }
                else { e = .member(object: e, property: try identName(), optional: true) }
            } else if isPunct("[") {
                try advance(); let k = try parseExpression(); try expectPunct("]")
                e = .index(object: e, key: k, optional: false)
            } else if isPunct("(") {
                e = .call(callee: e, args: try parseArgs(), optional: false)
            } else { break }
        }
        return e
    }

    private func parseArgs() throws -> [Node] {
        try expectPunct("(")
        var args: [Node] = []
        while !isPunct(")") {
            if try eatPunct("...") { args.append(.spread(try parseAssignment())) }
            else { args.append(try parseAssignment()) }
            if !(try eatPunct(",")) { break }
        }
        try expectPunct(")")
        return args
    }

    private func parsePrimary() throws -> Node {
        switch cur.tok {
        case .number(let d, let isInt):
            try advance()
            if isInt, let i = Int32(exactly: d) { return .intLit(i) }
            return .numberLit(d)
        case .string(let s): try advance(); return .stringLit(s)
        case .ident(let n): try advance(); return .identifier(n)
        case .keyword(let k):
            switch k {
            case "true": try advance(); return .boolLit(true)
            case "false": try advance(); return .boolLit(false)
            case "null": try advance(); return .nullLit
            case "undefined": try advance(); return .undefinedLit
            case "this": try advance(); return .thisExpr
            case "function": return .functionExpr(try parseFunction(isDecl: false))
            case "get", "set", "of", "from", "as", "async", "await", "yield", "static", "let":
                if k == "async" {   // CORE-20: `async function` expression
                    let nx = try peek()
                    if nx.tok == .keyword("function") && !nx.newlineBefore {
                        try advance()
                        return .functionExpr(try parseFunction(isDecl: false, isAsync: true))
                    }
                }
                try advance(); return .identifier(k)   // contextual keyword used as identifier
            default: throw err("Unexpected keyword '\(k)'")
            }
        case .punct("("):
            try advance()
            let e = try parseExpression()
            try expectPunct(")")
            return e
        case .punct("["):
            return try parseArrayLit()
        case .punct("{"):
            return try parseObjectLit()
        case .eof:
            throw err("Unexpected end of script")
        default:
            throw err("Unexpected token")
        }
    }

    private func parseArrayLit() throws -> Node {
        try expectPunct("[")
        var elems: [Node?] = []
        while !isPunct("]") {
            if isPunct(",") { try advance(); elems.append(nil); continue }
            if try eatPunct("...") { elems.append(.spread(try parseAssignment())) }
            else { elems.append(try parseAssignment()) }
            if !isPunct("]") { try expectPunct(",") }
        }
        try expectPunct("]")
        return .arrayLit(elems)
    }

    private func parseObjectLit() throws -> Node {
        try expectPunct("{")
        var props: [ObjectProp] = []
        while !isPunct("}") {
            if try eatPunct("...") {
                props.append(ObjectProp(kind: .spread, key: .undefinedLit, computed: false, value: try parseAssignment()))
            } else {
                props.append(try parseObjectMember())
            }
            if !isPunct("}") { try expectPunct(",") }
        }
        try expectPunct("}")
        return .objectLit(props)
    }

    private func parseObjectMember() throws -> ObjectProp {
        // getter/setter
        if (isKeyword("get") || isKeyword("set")), (try peek()).tok != .punct(":"), (try peek()).tok != .punct(","), (try peek()).tok != .punct("}"), (try peek()).tok != .punct("(") {
            let which = isKeyword("get") ? ObjectProp.Kind.getter : .setter
            try advance()
            let (key, computed) = try parsePropertyKey()
            let params = try parseParams()
            let body = try parseBlock()
            let f = Func(name: nil, params: params, body: body, isArrow: false, isAsync: false, isGenerator: false, isExpressionBody: false)
            return ObjectProp(kind: which, key: key, computed: computed, value: .functionExpr(f))
        }
        // CORE-20: `*name() {}`, `async name() {}`, `async *name() {}`.
        var isAsync = false, isGen = false
        if isKeyword("async") {
            let nx = try peek()
            if !nx.newlineBefore, nx.tok != .punct(":"), nx.tok != .punct(","), nx.tok != .punct("}"), nx.tok != .punct("(") {
                try advance(); isAsync = true
            }
        }
        if try eatPunct("*") { isGen = true }
        let (key, computed) = try parsePropertyKey()
        if isPunct("(") {   // method shorthand
            let savedGen = inGenerator
            inGenerator = isGen
            defer { inGenerator = savedGen }
            let params = try parseParams()
            let body = try parseBlock()
            let f = Func(name: nil, params: params, body: body, isArrow: false, isAsync: isAsync, isGenerator: isGen, isExpressionBody: false)
            return ObjectProp(kind: .method, key: key, computed: computed, value: .functionExpr(f))
        }
        if isAsync || isGen { throw err("Unexpected token in object literal") }
        if try eatPunct(":") {
            return ObjectProp(kind: .initField, key: key, computed: computed, value: try parseAssignment())
        }
        // shorthand { x }
        if case .identifier(let n) = key {
            return ObjectProp(kind: .shorthand, key: key, computed: false, value: .identifier(n))
        }
        throw err("Unexpected token in object literal")
    }

    private func parsePropertyKey() throws -> (Node, Bool) {
        if isPunct("[") {
            try advance(); let e = try parseAssignment(); try expectPunct("]"); return (e, true)
        }
        switch cur.tok {
        case .ident(let n): try advance(); return (.identifier(n), false)
        case .keyword(let k): try advance(); return (.identifier(k), false)
        case .string(let s): try advance(); return (.stringLit(s), false)
        case .number(let d, _): try advance(); return (.stringLit(numToKey(d)), false)
        default: throw err("Unexpected token as property key")
        }
    }

    private func numToKey(_ d: Double) -> String {
        if let i = Int64(exactly: d) { return String(i) }
        return String(d)
    }
}
