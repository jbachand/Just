// ScopeDeclare.swift — PARSE-11: declaration instantiation (see Scope.swift): the var / Annex B prescan of a
// function body, the lexical / function declarations of a statement list, parameters, and the function / program
// entry. Logic: FunctionDeclarationInstantiation / BlockDeclarationInstantiation / GlobalDeclarationInstantiation
// (ES §10.2.11, §14.2.3, §16.1.7) with Annex B.3.2 (JeffJSParser 753–980, 1706–2030 as semantics).

nonisolated extension JustScopes {

    // MARK: var prescan + Annex B

    /// Declare every `var` of a function body (not entering nested functions or classes) in `vs`, and the var twin
    /// of every Annex B block function (sloppy code; no enclosing lexical declaration of the name, not a parameter).
    /// `scratch` holds the names an Annex B function may not cross (parameters, top-level lexicals, enclosing blocks).
    func prescan(_ l: ASTList, _ vs: Int32, annexB: Bool, global: Bool) {
        for s in ast.items(l) { prescanStmt(s, vs, annexB, global, inBlock: false) }
    }

    private func prescanStmt(_ id: NodeID, _ vs: Int32, _ ab: Bool, _ global: Bool, inBlock: Bool) {
        if id == 0 { return }
        let n = ast.nodes.base[Int(id)]
        switch n.kind {
        case .varDecl:
            if n.op == VarKind.var.rawValue {
                for d in ast.items(ast.listAB(id)) {
                    declarePattern(NodeID(ast.nodes.base[Int(d)].a), BK.var, vs, flags: BF.initialized | (global ? BF.global : 0))
                }
            }
        case .block: prescanBlock(ast.listAB(id), vs, ab, global)
        case .ifStmt:
            prescanBranch(NodeID(n.b), vs, ab, global); prescanBranch(NodeID(n.c), vs, ab, global)
        case .forStmt: prescanStmt(NodeID(n.a), vs, ab, global, inBlock: true); prescanBranch(NodeID(n.d), vs, ab, global)
        case .forIn, .forOf: prescanStmt(NodeID(n.a), vs, ab, global, inBlock: true); prescanBranch(NodeID(n.c), vs, ab, global)
        case .whileStmt, .withStmt: prescanBranch(NodeID(n.b), vs, ab, global)
        case .doWhile: prescanBranch(NodeID(n.a), vs, ab, global)
        case .labeled: prescanStmt(NodeID(n.b), vs, ab, global, inBlock: inBlock)
        case .switchStmt:
            let mark = scratch.count
            if ab {
                for c in ast.items(ast.listBC(id)) {
                    for s in ast.items(ast.listBC(c)) { let f = unlabel(s); if ast.kind(f) == .function { annexBCandidate(f, vs, global) } }
                }
                for c in ast.items(ast.listBC(id)) { pushLexicalNames(ast.listBC(c)) }
            }
            for c in ast.items(ast.listBC(id)) {
                for s in ast.items(ast.listBC(c)) where ast.kind(unlabel(s)) != .function { prescanStmt(s, vs, ab, global, inBlock: true) }
            }
            scratch.truncate(to: mark)
        case .tryStmt:
            prescanStmt(NodeID(n.a), vs, ab, global, inBlock: false)
            if n.b != 0 {
                let c = ast.nodes.base[Int(n.b)]
                let mark = scratch.count
                if ab && c.a != 0 && ast.kind(NodeID(c.a)) != .identifier { pushBoundNames(NodeID(c.a)) }
                prescanStmt(NodeID(c.b), vs, ab, global, inBlock: false)
                scratch.truncate(to: mark)
            }
            prescanStmt(NodeID(n.c), vs, ab, global, inBlock: false)
        case .exportNamed: prescanStmt(NodeID(n.a), vs, ab, global, inBlock: false)
        case .function:
            if inBlock && ab { annexBCandidate(id, vs, global) }
        default: break
        }
    }
    private func prescanBranch(_ id: NodeID, _ vs: Int32, _ ab: Bool, _ global: Bool) {
        prescanStmt(id, vs, ab, global, inBlock: true)
    }
    private func prescanBlock(_ l: ASTList, _ vs: Int32, _ ab: Bool, _ global: Bool) {
        let mark = scratch.count
        // The block's functions are checked against the ENCLOSING names, then the block's names are pushed for the
        // blocks inside it.
        if ab {
            for s in ast.items(l) { let f = unlabel(s); if ast.kind(f) == .function { annexBCandidate(f, vs, global) } }
            pushLexicalNames(l)
        }
        for s in ast.items(l) where ast.kind(unlabel(s)) != .function { prescanStmt(s, vs, ab, global, inBlock: true) }
        scratch.truncate(to: mark)
    }
    /// `l: m: function f(){}` -> the function node (any other statement: itself).
    @inline(__always) func unlabel(_ id: NodeID) -> NodeID {
        var s = id
        while s != 0 && ast.nodes.base[Int(s)].kind == .labeled { s = NodeID(ast.nodes.base[Int(s)].b) }
        return s
    }
    private func annexBCandidate(_ fnNode: NodeID, _ vs: Int32, _ global: Bool) {
        let f = ast.funcs[Int(ast.nodes.base[Int(fnNode)].a)]
        if f.syntax != FuncSyntax.declaration.rawValue || f.name == 0 { return }
        if f.flags & (FF.async | FF.generator) != 0 { return }
        let name = atomOf(f.name)
        if name == argumentsAtom { return }
        var i = 0
        while i < scratch.count { if scratch[i] == name { return }; i += 1 }
        let v = visible(name)
        let twin: Int32
        if v >= 0 && bindings[Int(v)].scope == vs { twin = v }
        else { twin = declare(name, BK.var, in: vs, decl: 0, flags: BF.initialized | BF.annexBVar | (global ? BF.global : 0)) }
        res[Int(fnNode)] = UInt32(twin + 1)
    }
    /// Push the lexically declared names of a statement list (let / const / class / function declarations).
    func pushLexicalNames(_ l: ASTList) {
        for s0 in ast.items(l) {
            let s = unlabel(s0)
            let n = ast.nodes.base[Int(s)]
            switch n.kind {
            case .varDecl where n.op != VarKind.var.rawValue:
                for d in ast.items(ast.listAB(s)) { pushBoundNames(NodeID(ast.nodes.base[Int(d)].a)) }
            case .classNode where n.a != 0: scratch.append(atomOf(NodeID(n.a)))
            case .function:
                let nm = ast.funcs[Int(n.a)].name
                if nm != 0 { scratch.append(atomOf(nm)) }
            default: break
            }
        }
    }
    func pushBoundNames(_ id: NodeID) {
        forEachBound(id) { _, leaf in self.scratch.append(self.atomOf(leaf)) }
    }
    /// Every identifier leaf of a binding target, with the index of its top-level element path.
    func forEachBound(_ id: NodeID, _ body: (NodeID, NodeID) -> Void) {
        if id == 0 { return }
        let n = ast.nodes.base[Int(id)]
        switch n.kind {
        case .identifier: body(id, id)
        case .arrayPattern, .objectPattern:
            for e in ast.items(ast.listAB(id)) { forEachBound(e, body) }
        case .patternProp: forEachBound(NodeID(n.b), body)
        case .assignPattern, .rest: forEachBound(NodeID(n.a), body)
        default: break
        }
    }
    /// Declare every leaf of a binding target.
    func declarePattern(_ id: NodeID, _ kind: UInt8, _ s: Int32, flags: UInt16 = 0, link: Int32 = -1) {
        forEachBound(id) { _, leaf in
            let b = self.declare(self.atomOf(leaf), kind, in: s, decl: leaf, flags: flags)
            if link >= 0 { self.bindings[Int(b)].link = link }
        }
    }

    // MARK: Statement lists

    /// Declare the lexical declarations and function declarations of a statement list in scope `s` (`top`: the
    /// function / program body: functions are var-scoped there). Returns whether anything was declared.
    func declareList(_ l: ASTList, _ s: Int32, top: Bool, global: Bool) {
        let g: UInt16 = global ? BF.global : 0
        for s0 in ast.items(l) {
            var id = unlabel(s0)
            var n = ast.nodes.base[Int(id)]
            if n.kind == .exportNamed || n.kind == .exportDefault {
                if n.a == 0 { continue }
                id = NodeID(n.a); n = ast.nodes.base[Int(id)]
            }
            switch n.kind {
            case .varDecl where n.op != VarKind.var.rawValue:
                let k = n.op == VarKind.let.rawValue ? BK.let : BK.const
                for d in ast.items(ast.listAB(id)) { declarePattern(NodeID(ast.nodes.base[Int(d)].a), k, s, flags: g) }
            case .classNode where n.a != 0 && n.op == ClassSyntax.declaration.rawValue:
                declare(atomOf(NodeID(n.a)), BK.class, in: s, decl: NodeID(n.a), flags: g)
            case .function:
                let f = ast.funcs[Int(n.a)]
                if f.name == 0 { continue }
                let fg: UInt16 = top && evalTopFunctions ? BF.global : g        // CORE-21: sloppy eval functions
                let b = declare(atomOf(f.name), BK.function, in: s, decl: f.name, flags: fg | BF.initialized)
                if bindings[Int(b)].kind == BK.param { bindings[Int(b)].flags |= BF.assigned }
                if !top && res[Int(id)] != 0 {
                    bindings[Int(b)].flags |= BF.annexB
                    bindings[Int(b)].link = Int32(res[Int(id)]) - 1
                    bindings[Int(bindings[Int(b)].link)].link = b
                }
            case .importDecl:
                for sp in ast.items(ast.listBC(id)) {
                    let spn = ast.nodes.base[Int(sp)]
                    let ns = spn.op == ImportKind.namespace.rawValue
                    declare(atomOf(NodeID(spn.b)), ns ? BK.importNamespace : BK.import, in: s, decl: NodeID(spn.b),
                            flags: ns ? BF.initialized : 0)
                }
            default: break
            }
        }
    }
    /// Does a statement list declare anything lexically (a block opens a scope only then)?
    func hasDeclarations(_ l: ASTList) -> Bool {
        for s0 in ast.items(l) {
            let n = ast.nodes.base[Int(unlabel(s0))]
            switch n.kind {
            case .varDecl where n.op != VarKind.var.rawValue: return true
            case .classNode where n.op == ClassSyntax.declaration.rawValue: return true
            case .function: return true
            default: break
            }
        }
        return false
    }
    /// Visit the hoisted function declarations of a list (created at the scope's entry, before its statements).
    func hoistFunctions(_ l: ASTList) {
        for s0 in ast.items(l) {
            var id = unlabel(s0)
            let n = ast.nodes.base[Int(id)]
            if n.kind == .exportNamed || (n.kind == .exportDefault && n.op == 1) { id = NodeID(n.a) }
            if id != 0 && ast.nodes.base[Int(id)].kind == .function { analyzeFunction(id) }
        }
    }
    /// Open a block scope for a statement list if it declares anything, declare and hoist. Returns the scope or -1.
    func enterList(_ l: ASTList, kind: UInt8, node: NodeID) -> Int32 {
        if !hasDeclarations(l) { return -1 }
        let s = openScope(kind, node: node)
        res[Int(node)] = RW.scope | UInt32(s + 1)
        declareList(l, s, top: false, global: false)
        hoistFunctions(l)
        return s
    }
}
