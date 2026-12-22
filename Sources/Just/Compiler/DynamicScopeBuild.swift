// DynamicScopeBuild.swift — PARSE-12: the declaration walk of the dynamic-scope pass (see DynamicScope.swift).
// Builds the light scope table (names only), records direct eval sites, `with` scopes and the identifier references
// that may cross an object environment; `DynamicScopeResolve.swift` turns that into items, marks and captures.

nonisolated extension JustDynamicScopes {
    // MARK: Table helpers

    func newScope(_ kind: DynScopeKind, _ owner: NodeID, parent: Int32? = nil) -> Int32 {
        scopes.append(DynScope(kind: kind, owner: owner, fn: curFn, parent: parent ?? curScope))
        return Int32(scopes.count - 1)
    }

    /// Declare `name` in `scope` (first declaration wins). Returns the binding index.
    @discardableResult
    func declare(_ name: Int32, _ kind: DynBindKind, _ scope: Int32, flags: UInt8 = 0) -> Int32 {
        let k = Self.key(scope, name)
        if let b = nameIndex[k] { return b }
        var fl = flags
        if scopes[Int(scope)].kind == .program && programKind == .script { fl |= DBF.global }
        let b = Int32(bindings.count)
        bindings.append(DynBinding(name: name, kind: kind, flags: fl, scope: scope))
        nameIndex[k] = b
        link(b, scope)
        return b
    }

    func link(_ b: Int32, _ scope: Int32) {
        let s = Int(scope)
        if scopes[s].lastBinding >= 0 { bindings[Int(scopes[s].lastBinding)].next = b } else { scopes[s].firstBinding = b }
        scopes[s].lastBinding = b
    }

    /// A hidden object-environment binding (not in the name table, not in the scope's list).
    func hiddenObject(_ kind: DynBindKind, _ scope: Int32) -> Int32 {
        bindings.append(DynBinding(name: 0, kind: kind, flags: DBF.objectEnv, scope: scope))
        return Int32(bindings.count - 1)
    }

    func declareBound(_ id: NodeID, _ kind: DynBindKind, _ scope: Int32) {
        if id == 0 { return }
        let n = ast[id]
        switch n.kind {
        case .identifier: declare(n.a, kind, scope)
        case .arrayPattern, .objectPattern: for e in ast.items(ast.listAB(id)) { declareBound(e, kind, scope) }
        case .patternProp: declareBound(NodeID(n.b), kind, scope)
        case .assignPattern, .rest: declareBound(NodeID(n.a), kind, scope)
        default: break
        }
    }

    func atomOf(_ id: NodeID) -> Int32 { id == 0 ? 0 : ast[id].a }

    // MARK: Entry

    func build() {
        let root = ast.root
        programKind = ProgramKind(rawValue: ast[root].op) ?? .script
        let n = ast.funcs.count
        for i in 0..<n { funcs.append(DynFunc(astFunc: Int32(i), node: ast.funcs[i].node, parent: Int32(ast.funcs[i].parent), defScope: -1)) }
        let pf = ast.funcs[0]
        curFn = 0
        funcs[0].flags = (pf.flags & FF.strict != 0 ? DYF.strict : 0) | (programKind == .eval ? DYF.isEvalRoot : 0)
        let sc = newScope(.program, root, parent: -1)
        funcs[0].paramsScope = sc; funcs[0].bodyScope = sc
        curScope = sc
        let body = pf.body
        hoistVars(body, sc)
        declareStatements(body, sc, top: true)
        walkList(body)
        finishAnnexB(0)
    }

    // MARK: Declarations

    /// `var` declarations of a statement list, through nested statements but not functions.
    func hoistVars(_ l: ASTList, _ vs: Int32) { for s in ast.items(l) { hoistVar(s, vs) } }

    func hoistVar(_ id: NodeID, _ vs: Int32) {
        if id == 0 { return }
        let n = ast[id]
        switch n.kind {
        case .varDecl:
            if n.op == VarKind.var.rawValue {
                for d in ast.items(ast.listAB(id)) { declareVarName(NodeID(ast[d].a), vs) }
            }
        case .block: hoistVars(ast.listAB(id), vs)
        case .ifStmt: hoistVar(NodeID(n.b), vs); hoistVar(NodeID(n.c), vs)
        case .forStmt: hoistVar(NodeID(n.a), vs); hoistVar(NodeID(n.d), vs)
        case .forIn, .forOf: hoistVar(NodeID(n.a), vs); hoistVar(NodeID(n.c), vs)
        case .whileStmt: hoistVar(NodeID(n.b), vs)
        case .doWhile: hoistVar(NodeID(n.a), vs)
        case .labeled, .withStmt: hoistVar(NodeID(n.b), vs)
        case .switchStmt: for c in ast.items(ast.listBC(id)) { hoistVars(ast.listBC(c), vs) }
        case .tryStmt:
            hoistVar(NodeID(n.a), vs); hoistVar(NodeID(n.c), vs)
            if n.b != 0 { hoistVar(NodeID(ast[NodeID(n.b)].b), vs) }
        case .exportNamed: hoistVar(NodeID(n.a), vs)
        default: break
        }
    }

    /// A `var` / function name at the top of the variable scope. Sloppy eval code declares into its caller's
    /// variable environment at run time: only the names are recorded.
    func declareVarName(_ pattern: NodeID, _ vs: Int32) {
        if programKind == .eval && vs == funcs[0].bodyScope && curFn == 0 && funcs[0].flags & DYF.strict == 0 {
            collectNames(pattern, into: &evalVarNames)
        } else { declareBound(pattern, .varDecl, vs) }
    }

    func collectNames(_ id: NodeID, into out: inout [Int32]) {
        if id == 0 { return }
        let n = ast[id]
        switch n.kind {
        case .identifier: if !out.contains(n.a) { out.append(n.a) }
        case .arrayPattern, .objectPattern: for e in ast.items(ast.listAB(id)) { collectNames(e, into: &out) }
        case .patternProp: collectNames(NodeID(n.b), into: &out)
        case .assignPattern, .rest: collectNames(NodeID(n.a), into: &out)
        default: break
        }
    }

    func isLexicalDecl(_ id: NodeID) -> Bool {
        var id = id
        while ast.kind(id) == .labeled { id = NodeID(ast[id].b) }
        let n = ast[id]
        switch n.kind {
        case .varDecl: return n.op != VarKind.var.rawValue
        case .function: return n.op == FuncSyntax.declaration.rawValue
        case .classNode: return n.op == ClassSyntax.declaration.rawValue
        case .exportNamed: return n.a != 0 && isLexicalDecl(NodeID(n.a))
        case .exportDefault: return true
        case .importDecl: return true
        default: return false
        }
    }
    func hasLexical(_ l: ASTList) -> Bool { ast.items(l).contains { isLexicalDecl($0) } }

    /// Lexical declarations (and, at the top of a function, function declarations) of a statement list.
    func declareStatements(_ l: ASTList, _ scope: Int32, top: Bool) {
        for s in ast.items(l) { declareStatement(s, scope, top: top) }
    }

    func declareStatement(_ id: NodeID, _ scope: Int32, top: Bool) {
        var id = id
        while ast.kind(id) == .labeled { id = NodeID(ast[id].b) }
        let n = ast[id]
        switch n.kind {
        case .varDecl where n.op != VarKind.var.rawValue:
            let k: DynBindKind = n.op == VarKind.let.rawValue ? .letDecl : .constDecl
            for d in ast.items(ast.listAB(id)) { declareBound(NodeID(ast[d].a), k, scope) }
        case .function where n.op == FuncSyntax.declaration.rawValue: declareFunction(id, scope, top: top)
        case .classNode where n.op == ClassSyntax.declaration.rawValue: declareBound(NodeID(n.a), .classDecl, scope)
        case .exportNamed: if n.a != 0 { declareStatement(NodeID(n.a), scope, top: top) }
        case .exportDefault:
            let k = ast.kind(NodeID(n.a))
            if k == .function || k == .classNode, ast[NodeID(n.a)].op == 0, ast.funcNameNode(NodeID(n.a)) != 0 {
                declareStatement(NodeID(n.a), scope, top: top)
            }
        case .importDecl:
            for sp in ast.items(ast.listBC(id)) { declareBound(NodeID(ast[sp].b), .importBinding, scope) }
        default: break
        }
    }

    func declareFunction(_ id: NodeID, _ scope: Int32, top: Bool) {
        let f = ast.funcs[Int(ast[id].a)]
        let name = atomOf(f.name)
        if name == 0 { return }
        if top {
            if programKind == .eval && curFn == 0 && funcs[0].flags & DYF.strict == 0 {
                if !evalFuncNames.contains(name) { evalFuncNames.append(name) }
            } else { declare(name, .function, scope) }
            return
        }
        declare(name, .function, scope)
        if funcs[Int(curFn)].flags & DYF.strict == 0 && f.flags & (FF.async | FF.generator) == 0 {
            annexB.append((curFn, name, scope))
        }
    }

    /// Annex B.3.3: a block-level function of a sloppy function is also a `var` of the function, unless an enclosing
    /// block (below the function scope) declares the name lexically or the name is a parameter. At eval top level
    /// only the name is recorded (the run time checks the caller's environment).
    func finishAnnexB(_ fn: Int32) {
        let vs = funcs[Int(fn)].bodyScope
        for c in annexB where c.fn == fn {
            var blocked = false
            var sc = scopes[Int(c.scope)].parent
            while sc >= 0 && sc != vs {
                if let b = nameIndex[Self.key(sc, c.name)], bindings[Int(b)].kind != .catchParam { blocked = true; break }
                sc = scopes[Int(sc)].parent
            }
            if blocked { continue }
            if let pb = nameIndex[Self.key(funcs[Int(fn)].paramsScope, c.name)], bindings[Int(pb)].kind == .param { continue }
            if let lb = nameIndex[Self.key(vs, c.name)],
               [.letDecl, .constDecl, .classDecl].contains(bindings[Int(lb)].kind) { continue }
            if programKind == .eval && fn == 0 && funcs[0].flags & DYF.strict == 0 {
                if !evalAnnexBNames.contains(c.name) { evalAnnexBNames.append(c.name) }
            } else if nameIndex[Self.key(vs, c.name)] == nil {
                declare(c.name, .annexBFunction, vs)
            }
        }
        annexB.removeAll { $0.fn == fn }
    }
}

nonisolated extension JustAST {
    /// The binding identifier of a function / class node (0 if anonymous).
    func funcNameNode(_ id: NodeID) -> NodeID {
        let n = self[id]
        if n.kind == .function { return funcs[Int(n.a)].name }
        if n.kind == .classNode { return NodeID(n.a) }
        return 0
    }
}
