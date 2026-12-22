// ScopeWalk.swift — PARSE-11: the statement walk (see Scope.swift). Order = the prototype compiler's emission
// order: hoisted declarations at scope entry, `for` init / body / update / test, `while` / `do` body / test,
// `switch` discriminant / every test / every body. A binding is marked initialized where its initialization runs,
// which is what TDZ elimination reads.

nonisolated extension JustScopes {

    func walkList(_ l: ASTList) { for s in ast.items(l) { walkStmt(s) } }

    /// The body of an `if` / loop / label: a lone function declaration there (Annex B) gets its own block scope.
    private func walkBranch(_ id: NodeID) {
        if id == 0 { return }
        let s = unlabel(id)
        if ast.nodes.base[Int(s)].kind == .function {
            let sc = openScope(SK.block, node: s)
            let f = ast.funcs[Int(ast.nodes.base[Int(s)].a)]
            if f.name != 0 {
                let b = declare(atomOf(f.name), BK.function, in: sc, decl: f.name, flags: BF.initialized)
                if res[Int(s)] != 0 {
                    bindings[Int(b)].flags |= BF.annexB
                    bindings[Int(b)].link = Int32(res[Int(s)]) - 1
                }
            }
            analyzeFunction(s)
            closeScope(sc)
            return
        }
        walkStmt(id)
    }

    func walkStmt(_ id: NodeID) {
        if id == 0 { return }
        let n = ast.nodes.base[Int(id)]
        switch n.kind {
        case .exprStmt, .throwStmt, .returnStmt: walkExpr(NodeID(n.a))
        case .varDecl: walkVarDecl(id, n)
        case .block:
            let l = ast.listAB(id)
            let s = enterList(l, kind: SK.block, node: id)
            walkList(l)
            if s >= 0 { closeScope(s) }
        case .ifStmt: walkExpr(NodeID(n.a)); walkBranch(NodeID(n.b)); walkBranch(NodeID(n.c))
        case .forStmt:
            var s: Int32 = -1
            let ini = NodeID(n.a)
            if ini != 0 && ast.nodes.base[Int(ini)].kind == .varDecl && ast.nodes.base[Int(ini)].op != VarKind.var.rawValue {
                s = openScope(SK.forHead, node: id)
                res[Int(id)] = RW.scope | UInt32(s + 1)
                let k = ast.nodes.base[Int(ini)].op == VarKind.let.rawValue ? BK.let : BK.const
                for d in ast.items(ast.listAB(ini)) { declarePattern(NodeID(ast.nodes.base[Int(d)].a), k, s) }
            }
            if ini != 0 {
                if ast.nodes.base[Int(ini)].kind == .varDecl { walkStmt(ini) } else { walkExpr(ini) }
            }
            walkBranch(NodeID(n.d))
            walkExpr(NodeID(n.c))
            walkExpr(NodeID(n.b))
            if s >= 0 { closeScope(s) }
        case .forIn, .forOf: walkForInOf(id, n)
        case .whileStmt: walkBranch(NodeID(n.b)); walkExpr(NodeID(n.a))
        case .doWhile: walkBranch(NodeID(n.a)); walkExpr(NodeID(n.b))
        case .labeled:
            if ast.nodes.base[Int(unlabel(id))].kind != .function { walkStmt(NodeID(n.b)) }
        case .switchStmt:
            walkExpr(NodeID(n.a))
            let cases = ast.listBC(id)
            var any = false
            for c in ast.items(cases) where hasDeclarations(ast.listBC(c)) { any = true; break }
            var s: Int32 = -1
            if any {
                s = openScope(SK.switch, node: id)
                res[Int(id)] = RW.scope | UInt32(s + 1)
                for c in ast.items(cases) { declareList(ast.listBC(c), s, top: false, global: false) }
                for c in ast.items(cases) { hoistFunctions(ast.listBC(c)) }
            }
            for c in ast.items(cases) { walkExpr(NodeID(ast.nodes.base[Int(c)].a)) }
            for c in ast.items(cases) { walkList(ast.listBC(c)) }
            if s >= 0 { closeScope(s) }
        case .tryStmt:
            walkStmt(NodeID(n.a))
            if n.b != 0 {
                let c = ast.nodes.base[Int(n.b)]
                var s: Int32 = -1
                if c.a != 0 {
                    s = openScope(SK.catch, node: NodeID(n.b))
                    res[Int(n.b)] = RW.scope | UInt32(s + 1)
                    let simple = ast.nodes.base[Int(c.a)].kind == .identifier
                    declarePattern(NodeID(c.a), BK.catchParam, s, flags: simple ? 0 : BF.fromPattern)
                    walkBinding(NodeID(c.a))
                }
                walkStmt(NodeID(c.b))
                if s >= 0 { closeScope(s) }
            }
            walkStmt(NodeID(n.c))
        case .withStmt:
            walkExpr(NodeID(n.a))
            fns[Int(cf)].flags |= SFF.hasWith
            let s = openScope(SK.with, node: id)
            scopes[Int(s)].flags |= SF.dynamic
            res[Int(id)] = RW.scope | UInt32(s + 1)
            declareWithObject(s)                                     // CORE-21 (ScopeEval.swift)
            walkBranch(NodeID(n.b))
            closeScope(s)
        case .classNode: walkClass(id)
        case .exportNamed:
            if n.a != 0 { walkStmt(NodeID(n.a)); markExported(NodeID(n.a)); return }
            if n.d != 0 { return }                                   // re-export: no local names
            for sp in ast.items(ast.listBC(id)) {
                let local = NodeID(ast.nodes.base[Int(sp)].a)
                if ast.nodes.base[Int(local)].kind == .identifier {
                    let b = resolve(local, atomOf(local))
                    if b >= 0 { bindings[Int(b)].flags |= BF.exported }
                }
            }
        case .exportDefault:
            if n.op == 1 { markExported(NodeID(n.a)); return }        // hoisted function
            if n.op == 2 { walkClass(NodeID(n.a)); markExported(NodeID(n.a)); return }
            walkExpr(NodeID(n.a))
        default: break                                               // empty, debugger, break, continue, function, import
        }
    }

    private func walkVarDecl(_ id: NodeID, _ n: ASTNode) {
        let isVar = n.op == VarKind.var.rawValue
        for d in ast.items(ast.listAB(id)) {
            let dn = ast.nodes.base[Int(d)]
            if isVar {
                walkExpr(NodeID(dn.b))
                if dn.b != 0 { walkTarget(NodeID(dn.a), declInit: true) } else { walkBinding(NodeID(dn.a), markInit: false) }
            } else {
                walkExpr(NodeID(dn.b))
                walkBinding(NodeID(dn.a))
            }
        }
    }

    private func walkForInOf(_ id: NodeID, _ n: ASTNode) {
        let left = NodeID(n.a)
        let ln = ast.nodes.base[Int(left)]
        var s: Int32 = -1
        if ln.kind == .varDecl && ln.op != VarKind.var.rawValue {
            s = openScope(SK.forHead, node: id)
            res[Int(id)] = RW.scope | UInt32(s + 1)
            let k = ln.op == VarKind.let.rawValue ? BK.let : BK.const
            for d in ast.items(ast.listAB(left)) { declarePattern(NodeID(ast.nodes.base[Int(d)].a), k, s) }
        }
        if ln.kind == .varDecl {
            // `for (var x = init in o)` (Annex B): the initializer runs first.
            for d in ast.items(ast.listAB(left)) { walkExpr(NodeID(ast.nodes.base[Int(d)].b)) }
            walkExpr(NodeID(n.b))
            for d in ast.items(ast.listAB(left)) {
                let t = NodeID(ast.nodes.base[Int(d)].a)
                if ln.op == VarKind.var.rawValue { walkTarget(t, declInit: true) } else { walkBinding(t) }
            }
        } else {
            walkExpr(NodeID(n.b))
            walkTarget(left)
        }
        walkBranch(NodeID(n.c))
        if s >= 0 { closeScope(s) }
    }

    /// Exported declarations (module code): importers reach them through the module environment.
    private func markExported(_ decl: NodeID) {
        let n = ast.nodes.base[Int(decl)]
        switch n.kind {
        case .varDecl:
            for d in ast.items(ast.listAB(decl)) {
                forEachBound(NodeID(ast.nodes.base[Int(d)].a)) { _, leaf in
                    let b = self.localBinding(leaf)
                    if b >= 0 { self.bindings[Int(b)].flags |= BF.exported }
                }
            }
        case .function:
            let nm = ast.funcs[Int(n.a)].name
            if nm != 0 { let b = visible(atomOf(nm)); if b >= 0 { bindings[Int(b)].flags |= BF.exported } }
        case .classNode:
            if n.a != 0 { let b = visible(atomOf(NodeID(n.a))); if b >= 0 { bindings[Int(b)].flags |= BF.exported } }
        default: break
        }
    }
}
