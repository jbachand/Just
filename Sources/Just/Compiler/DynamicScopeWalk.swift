// DynamicScopeWalk.swift — PARSE-12: statements, expressions and eval sites of the dynamic-scope walk.
// Functions and classes: DynamicScopeFunc.swift.

nonisolated extension JustDynamicScopes {
    func walkList(_ l: ASTList) { for s in ast.items(l) { walkStmt(s) } }

    // MARK: Statements

    @discardableResult
    func withScope(_ kind: DynScopeKind, _ owner: NodeID, _ body: () -> Void) -> Int32 {
        let saved = curScope
        let s = newScope(kind, owner)
        curScope = s
        body()
        curScope = saved
        return s
    }

    /// A statement list in its own block scope when it declares anything lexically.
    func walkBlockList(_ l: ASTList, _ owner: NodeID) {
        if hasLexical(l) {
            withScope(.block, owner) { declareStatements(l, curScope, top: false); walkList(l) }
        } else { walkList(l) }
    }

    /// The body of an `if` / loop: a lone function declaration there (Annex B) gets a block scope.
    func walkBody(_ id: NodeID) {
        if id == 0 { return }
        if ast.kind(id) == .function && ast[id].op == FuncSyntax.declaration.rawValue {
            withScope(.block, id) { declareFunction(id, curScope, top: false); walkExpr(id) }
        } else { walkStmt(id) }
    }

    func isLexicalVarDecl(_ id: NodeID) -> Bool { ast.kind(id) == .varDecl && ast[id].op != VarKind.var.rawValue }

    func walkStmt(_ id: NodeID) {
        if id == 0 { return }
        let n = ast[id]
        switch n.kind {
        case .exprStmt: walkExpr(NodeID(n.a))
        case .varDecl:
            let isVar = n.op == VarKind.var.rawValue
            for d in ast.items(ast.listAB(id)) {
                let dn = ast[d]
                walkTarget(NodeID(dn.a), ref: isVar && dn.b != 0)
                walkExpr(NodeID(dn.b))
            }
        case .block: walkBlockList(ast.listAB(id), id)
        case .ifStmt: walkExpr(NodeID(n.a)); walkBody(NodeID(n.b)); walkBody(NodeID(n.c))
        case .forStmt:
            let go = {
                self.walkStmtOrExpr(NodeID(n.a)); self.walkExpr(NodeID(n.b)); self.walkExpr(NodeID(n.c)); self.walkBody(NodeID(n.d))
            }
            if isLexicalVarDecl(NodeID(n.a)) {
                withScope(.forHead, id) { declareStatement(NodeID(n.a), curScope, top: false); go() }
            } else { go() }
        case .forIn, .forOf:
            let left = NodeID(n.a)
            let go = {
                if self.ast.kind(left) == .varDecl { self.walkStmt(left) } else { self.walkTarget(left, ref: true) }
                self.walkExpr(NodeID(n.b)); self.walkBody(NodeID(n.c))
            }
            if isLexicalVarDecl(left) { withScope(.forHead, id) { declareStatement(left, curScope, top: false); go() } } else { go() }
        case .whileStmt: walkExpr(NodeID(n.a)); walkBody(NodeID(n.b))
        case .doWhile: walkBody(NodeID(n.a)); walkExpr(NodeID(n.b))
        case .returnStmt, .throwStmt: walkExpr(NodeID(n.a))
        case .labeled: walkStmt(NodeID(n.b))
        case .switchStmt:
            walkExpr(NodeID(n.a))
            let cases = Array(ast.items(ast.listBC(id)))
            let go = {
                for c in cases { self.walkExpr(NodeID(self.ast[c].a)); self.walkList(self.ast.listBC(c)) }
            }
            if cases.contains(where: { hasLexical(ast.listBC($0)) }) {
                withScope(.switchBlock, id) { for c in cases { declareStatements(ast.listBC(c), curScope, top: false) }; go() }
            } else { go() }
        case .tryStmt:
            walkStmt(NodeID(n.a))
            if n.b != 0 {
                let cc = ast[NodeID(n.b)]
                withScope(.catchClause, NodeID(n.b)) {
                    declareBound(NodeID(cc.a), .catchParam, curScope)
                    walkTarget(NodeID(cc.a), ref: false)
                    walkStmt(NodeID(cc.b))
                }
            }
            walkStmt(NodeID(n.c))
        case .withStmt:
            walkExpr(NodeID(n.a))
            let saved = curScope
            let s = newScope(.with, id)
            scopes[Int(s)].dynBinding = hiddenObject(.withObject, s)
            funcs[Int(curFn)].flags |= DYF.hasWith
            var f = curFn
            while f >= 0 { funcs[Int(f)].flags |= DYF.subtreeHasWith; f = funcs[Int(f)].parent }
            curScope = s
            walkBody(NodeID(n.b))
            curScope = saved
        case .exportNamed: walkStmt(NodeID(n.a))
        case .exportDefault: walkExpr(NodeID(n.a))
        default: walkExpr(id)
        }
    }

    func walkStmtOrExpr(_ id: NodeID) {
        if id == 0 { return }
        if ast.kind(id) == .varDecl { walkStmt(id) } else { walkExpr(id) }
    }

    // MARK: Targets and references

    func addRef(_ id: NodeID, _ flags: UInt8) { pendingRefs.append((id, curScope, flags)) }

    /// A binding pattern / assignment target. `ref`: identifiers are references (assignment, `var` initialisation,
    /// for-in/of heads); otherwise they are declarations already made (let/const/param/catch).
    func walkTarget(_ id: NodeID, ref: Bool) {
        if id == 0 { return }
        let n = ast[id]
        switch n.kind {
        case .identifier: if ref { addRef(id, DynRefFlag.write) }
        case .arrayPattern, .objectPattern: for e in ast.items(ast.listAB(id)) { walkTarget(e, ref: ref) }
        case .patternProp:
            if n.flags & NF.computed != 0 { walkExpr(NodeID(n.a)) }
            walkTarget(NodeID(n.b), ref: ref)
        case .assignPattern: walkTarget(NodeID(n.a), ref: ref); walkExpr(NodeID(n.b))
        case .rest: walkTarget(NodeID(n.a), ref: ref)
        default: walkExpr(id)
        }
    }

    // MARK: Expressions

    func walkExprs(_ l: ASTList) { for e in ast.items(l) { walkExpr(e) } }

    /// FIX-DEEPNEST: left-nested chains (`a + b + …`, `a.b.c …`, `f()()…`: the parser builds them in a loop, so their
    /// depth is not bounded by its stack budget) are walked along an explicit spine, in the recursive order: the
    /// leftmost operand first, then each node's remaining parts, innermost first.
    func walkExpr(_ id0: NodeID) {
        if id0 == 0 { return }
        var spine: [NodeID] = []
        var id = id0
        while true {
            let n = ast[id]
            switch n.kind {
            case .member, .index, .binary, .logical, .taggedTemplate:
                if n.a == 0 { break }
                spine.append(id); id = NodeID(n.a); continue
            case .call where ast.kind(NodeID(n.a)) != .identifier:
                spine.append(id); id = NodeID(n.a); continue
            default: break
            }
            break
        }
        walkExprOne(id)
        for p in spine.reversed() {
            let n = ast[p]
            switch n.kind {
            case .member: break
            case .call:
                walkExprs(ast.listBC(p))
                if isDirectEval(n) { addSite(p) }
            default: walkExpr(NodeID(n.b))
            }
        }
    }

    private func walkExprOne(_ id: NodeID) {
        if id == 0 { return }
        let n = ast[id]
        switch n.kind {
        case .identifier: addRef(id, DynRefFlag.read)
        case .templateLit: walkExprs(ast.listCD(id))
        case .taggedTemplate: walkExpr(NodeID(n.a)); walkExpr(NodeID(n.b))
        case .arrayLit, .sequence, .objectLit: walkExprs(ast.listAB(id))
        case .property:
            if n.flags & NF.computed != 0 { walkExpr(NodeID(n.a)) }
            if n.op == PropKind.shorthand.rawValue { addRef(NodeID(n.b), DynRefFlag.read) } else { walkExpr(NodeID(n.b)) }
        case .function: walkFunction(id)
        case .classNode: walkClass(id)
        case .member: walkExpr(NodeID(n.a))
        case .index, .binary, .logical, .importCall: walkExpr(NodeID(n.a)); walkExpr(NodeID(n.b))
        case .call:
            let callee = NodeID(n.a)
            if ast.kind(callee) == .identifier { addRef(callee, DynRefFlag.read | DynRefFlag.callee) } else { walkExpr(callee) }
            walkExprs(ast.listBC(id))
            if isDirectEval(n) { addSite(id) }
        case .newExpr: walkExpr(NodeID(n.a)); walkExprs(ast.listBC(id))
        case .superCall: walkExprs(ast.listBC(id))
        case .optionalChain, .spread, .yieldExpr, .awaitExpr: walkExpr(NodeID(n.a))
        case .unary:
            let op = NodeID(n.a)
            if ast.kind(op) == .identifier && (n.op == UnOp.typeof.rawValue || n.op == UnOp.delete.rawValue) {
                addRef(op, n.op == UnOp.typeof.rawValue ? DynRefFlag.read | DynRefFlag.typeofOperand : DynRefFlag.deleteOperand)
            } else { walkExpr(op) }
        case .update:
            if ast.kind(NodeID(n.a)) == .identifier { addRef(NodeID(n.a), DynRefFlag.read | DynRefFlag.write) } else { walkExpr(NodeID(n.a)) }
        case .conditional: walkExpr(NodeID(n.a)); walkExpr(NodeID(n.b)); walkExpr(NodeID(n.c))
        case .assign:
            let t = NodeID(n.a)
            if ast.kind(t) == .identifier {
                addRef(t, n.op == AssignOp.assign.rawValue ? DynRefFlag.write : DynRefFlag.read | DynRefFlag.write)
            } else { walkTarget(t, ref: true) }
            walkExpr(NodeID(n.b))
        case .arrayPattern, .objectPattern, .patternProp, .rest, .assignPattern: walkTarget(id, ref: true)
        default: break
        }
    }

    // MARK: Sites

    func addSite(_ call: NodeID) {
        let cf = Int(curFn)
        var flags: UInt16 = 0
        let strict = funcs[cf].flags & DYF.strict != 0
        if strict { flags |= DynSiteFlag.strict }
        if inParams { flags |= DynSiteFlag.inParams }
        if ast.items(ast.listBC(call)).contains(where: { ast.kind($0) == .spread }) { flags |= DynSiteFlag.spreadArgs }
        var sc = curScope
        while sc >= 0 { if scopes[Int(sc)].kind == .with { flags |= DynSiteFlag.inWith }; sc = scopes[Int(sc)].parent }
        var f = Int32(cf)
        while f >= 0 { if funcs[Int(f)].flags & DYF.isEvalRoot != 0 { flags |= DynSiteFlag.inheritsCaller }; f = funcs[Int(f)].parent }
        let af = funcs[cf].astFunc
        if funcs[cf].flags & DYF.synthetic != 0 || (af >= 0 && ast.funcs[Int(af)].flags & FF.staticBlock != 0) {
            flags |= DynSiteFlag.inFieldInit
        }
        var env = DynVarEnv.own
        if !strict {
            if cf == 0 && programKind == .eval { env = .inherited }
            else if cf == 0 && programKind == .script { env = .global }
            else { env = inParams ? .parameters : .functionBody }
        }
        if env == .functionBody && funcs[cf].varObject < 0 {
            let s = funcs[cf].bodyScope
            funcs[cf].varObject = hiddenObject(.varObject, s)
            scopes[Int(s)].dynBinding = funcs[cf].varObject
            funcs[cf].flags |= DYF.needsVarObject
        } else if env == .parameters && funcs[cf].argVarObject < 0 {
            let s = funcs[cf].paramsScope
            funcs[cf].argVarObject = hiddenObject(.argVarObject, s)
            scopes[Int(s)].dynBinding = funcs[cf].argVarObject
            funcs[cf].flags |= DYF.needsArgVarObject
        }
        funcs[cf].flags |= DYF.hasDirectEval
        f = Int32(cf)
        while f >= 0 { funcs[Int(f)].flags |= DYF.subtreeHasEval; f = funcs[Int(f)].parent }
        // `this`, `arguments`, `new.target` and `super` are visible to the eval code: keep them alive on the
        // non-arrow function the call (or its arrow chain) belongs to.
        f = Int32(cf)
        while f >= 0 {
            let fi = Int(f), a = funcs[fi].astFunc
            funcs[fi].flags |= DYF.evalNeedsThis | DYF.evalNeedsArguments
            if funcs[fi].flags & DYF.arrow == 0 {
                funcs[fi].flags |= DYF.evalNeedsNewTarget
                if a >= 0 && ast.funcs[Int(a)].flags & FF.method != 0 { funcs[fi].flags |= DYF.evalNeedsSuper }
                break
            }
            f = funcs[fi].parent
        }
        siteIndex[call] = Int32(sites.count)
        sites.append(DynSite(node: call, fn: Int32(cf), scope: curScope, flags: flags, varEnv: env))
    }
}
