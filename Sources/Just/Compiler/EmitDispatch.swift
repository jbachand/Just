// EmitDispatch.swift — PARSE-15: the per-node-kind dispatch of the emitter. ONE switch for statements, ONE for
// expressions; each arm calls a family function. A family owned by a later package is a stub at the bottom of this
// file that throws `unsupported`: the owning package deletes the stub here and defines the function (same signature)
// in its own file (EmitExpr.swift, EmitStatements.swift, EmitPatterns.swift, EmitClass.swift, EmitSuspend.swift,
// EmitModule.swift). Arms for subset forms the prototype compiled live in the *Core files until their owner
// replaces them.
//
// Expression contract: `expr(e, value:)` leaves exactly one value when `value`, none otherwise. `name` is the
// binding name an anonymous function gets (ES NamedEvaluation: `setName`).

nonisolated extension JustEmitter {

    func stmtList(_ l: ASTList, completion: Bool) throws {
        try emitStatementList(l, completion: completion)       // PARSE-17: completion elision (EmitStmt.swift)
    }

    func stmt(_ id: NodeID, completion: Bool) throws {
        try checkStack()                                           // FIX-DEEPNEST
        let n = node(id)
        siteStatement(id)                                          // PARSE-21
        switch n.kind {
        case .empty, .debugger: break
        case .function: try functionStmt(id)                       // hoisted; Annex B copy (EmitStmt.swift)
        case .exprStmt: try exprStmt(id, n, completion: completion)
        case .varDecl: try varDecl(id, n)
        case .block:
            let sc = try enterBlock([ast.listAB(id)])
            try stmtList(ast.listAB(id), completion: completion)
            leaveScope(sc)
        case .ifStmt: try ifStmt(n, completion: completion)
        case .forStmt: try forStmt(id, n, labels: [], completion: completion)
        case .whileStmt: try whileStmt(n, labels: [], completion: completion)
        case .doWhile: try doWhileStmt(n, labels: [], completion: completion)
        case .forIn, .forOf: try forInOfStmt(id, n, labels: [], completion: completion)
        case .labeled: try labeledStmt(id, completion: completion)
        case .returnStmt: try returnStmt(n)
        case .breakStmt: try breakStmt(n)
        case .continueStmt: try continueStmt(n)
        case .throwStmt:
            try expr(NodeID(n.a), value: true)
            throwTop()
        case .tryStmt: try tryStmt(n, completion: completion)
        case .switchStmt: try switchStmt(id, n, completion: completion)
        case .withStmt: try withStmt(id, n, completion: completion)
        case .classNode: try classDeclaration(id, n)
        case .importDecl, .exportNamed, .exportDefault, .exportAll: try moduleItem(id, n)
        default: throw unsupported("statement \(n.kind)")
        }
    }

    func expr(_ id: NodeID, value: Bool, name: JustAtom = 0) throws {
        try checkStack()                                           // FIX-DEEPNEST
        let n = node(id)
        let savedSite = siteEnter(id); defer { fn.pos.siteNode = savedSite }   // PARSE-21
        switch n.kind {
        case .numberLit: if value { pushNumber(ast.number(id)) }
        case .boolLit: if value { op(n.op != 0 ? .pushTrue : .pushFalse, pushes: 1) }
        case .nullLit: if value { op(.pushNull, pushes: 1) }
        case .thisExpr:
            if value { try emitThis(id) }
            else if try derivedThisRead(id) { drop() }
        case .identifier: try identifierExpr(id, value: value)
        case .unary: try unaryExpr(id, n, value: value)
        case .binary where kind(NodeID(n.a)) == .privateName: try privateInExpr(n, value: value) // PARSE-19
        case .binary: try binaryExpr(id, n, value: value)
        case .logical: try logicalExpr(n, value: value)
        case .conditional: try conditionalExpr(n, value: value)
        case .sequence:
            let l = ast.items(ast.listAB(id))
            for (i, x) in l.enumerated() { try expr(x, value: value && i == l.count - 1) }
        case .assign where isClassRef(NodeID(n.a)): try classRefAssign(n, value: value)          // PARSE-19
        case .update where isClassRef(NodeID(n.a)): try classRefUpdate(n, value: value)          // PARSE-19
        case .member where isClassRef(id), .index where isClassRef(id): try classRefRead(id, value: value)   // PARSE-19
        case .call where isClassRef(NodeID(n.a)): try classRefCall(id, n, value: value)          // PARSE-19
        case .newTarget: try newTargetExpr(id, value: value)                                     // PARSE-19
        case .classNode: try classExpression(id, value: value, name: name)                      // PARSE-19
        case .assign where isPatternNode(NodeID(n.a)): try destructuringAssign(n, value: value)   // PARSE-18
        case .assign: try assignExpr(n, value: value)
        case .update: try updateExpr(n, value: value)
        case .member, .index: try memberRead(id, n, value: value)
        case .call where hasSpreadItem(ast.listBC(id)): try spreadCall(id, n, value: value)       // PARSE-18
        case .call: try callExpr(id, n, value: value)
        case .newExpr where hasSpreadItem(ast.listBC(id)): try spreadNew(id, n, value: value)     // PARSE-18
        case .newExpr: try newExpr(id, n, value: value)
        case .objectLit: try objectLiteral(id, value: value)
        case .function:
            let k = try compileChild(id)
            if value {
                op(.fclosure, JustLOps(Int32(k)), pushes: 1)
                if ast.funcs[Int(n.a)].name == 0 && name != 0 { setName(name) }
            }
        case .yieldExpr, .awaitExpr:
            try suspendExpr(id, n)
            if !value { drop() }
        // Families of later packages (stubs below until they land).
        case .stringLit, .templateLit, .taggedTemplate, .regexpLit, .bigintLit: try literalExpr(id, n, value: value)
        case .arrayLit where hasSpreadItem(ast.listAB(id)): try arraySpreadLiteral(id, value: value)   // PARSE-18
        case .arrayLit, .spread: try arrayLiteral(id, n, value: value)
        case .arrayPattern, .objectPattern, .assignPattern, .rest: try patternExpr(id, n, value: value)
        case .classNode, .superExpr, .superCall, .privateName: try classExpr(id, n, value: value)
        case .newTarget, .importMeta, .importCall: try metaExpr(id, n, value: value)
        case .optionalChain: try optionalChainExpr(id, n, value: value)
        default: throw unsupported("expression \(n.kind)")
        }
    }

    /// A concise arrow body: `return e`.
    func returnValue(_ e: NodeID) throws {
        if isUndefinedLiteral(e) { retUndef(); return }
        try expr(e, value: true)
        ret()
    }
}

// MARK: - Stubs of the families later packages own (delete the stub when defining the function in your file)

nonisolated extension JustEmitter {
    // PARSE-20: import / export = `moduleItem`, Compiler/EmitModule.swift.
}
