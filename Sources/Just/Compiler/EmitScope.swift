// EmitScope.swift — PARSE-15: slots, declarations, block scopes and identifier resolution over PARSE-11's records.
//
// PARSE-11 (Compiler/Scope*.swift) says WHAT a name is: the node's `res` word (local binding / closure variable /
// global + TDZ), the binding's kind and flags (captured, needsTDZ), the scope kind (switch), the closure-variable
// chains. The emitter decides WHERE it lives: a slot, given when the binding is declared in emission order, which is
// the prototype's order (params = argument slots, then the hidden `this`, vars, functions, lexicals at a function's
// entry; a block's lexicals then functions at the block's entry). PARSE-12's marks (`RW.dynamic`, eval-visible
// bindings) mean a name may be reached by name at run time: that needs CORE-21's runtime half, so such a reference is
// refused (`unsupported`) rather than compiled statically.

nonisolated extension JustEmitter {

    // MARK: Binding facts

    @inline(__always) func bkind(_ b: Int32) -> UInt8 { sc.bindings[Int(b)].kind }
    @inline(__always) func bflags(_ b: Int32) -> UInt16 { sc.bindings[Int(b)].flags }
    /// The prototype's "lexical" (TDZ-checked through closures, closed at scope exit): let / const / catch parameter.
    func isLexical(_ b: Int32) -> Bool {
        let k = bkind(b)
        return k == BK.let || k == BK.const || k == BK.catchParam || k == BK.class || k == BK.classInner
    }
    @inline(__always) func isArgBinding(_ b: Int32) -> Bool { bkind(b) == BK.param && !localParams.contains(b) }
    @inline(__always) func captured(_ b: Int32) -> Bool { bflags(b) & BF.captured != 0 }
    func inSwitch(_ b: Int32) -> Bool { sc.scopes[Int(sc.bindings[Int(b)].scope)].kind == SK.switch }

    /// A binding's slot, declaring it (next local) on first use. Arguments sit at their parameter position.
    @discardableResult
    func declare(_ b: Int32, in s: EScope?) -> Int32 {
        if slotOf[Int(b)] >= 0 { return slotOf[Int(b)] }
        let slot = isArgBinding(b) ? max(sc.bindings[Int(b)].link, 0) : fn.newLocal()
        slotOf[Int(b)] = slot
        fn.bindings.append(b)
        s?.list.append(b)
        return slot
    }
    /// The local binding a declaring identifier names (its `res` word), or -1.
    func declared(_ ident: NodeID) -> Int32 { sc.localBinding(ident) }

    // MARK: Scopes

    func enterScope(isSwitch: Bool = false) -> EScope {
        let s = EScope(parent: fn.scope, isSwitch: isSwitch)
        fn.scope = s
        return s
    }
    /// TDZ initialization for a scope's lexical bindings that need it (captured, read where a check is needed, switch).
    func initTDZ(_ s: EScope) {
        for b in s.list.reversed() where (bkind(b) == BK.let || bkind(b) == BK.const || bkind(b) == BK.class)
            && (captured(b) || bflags(b) & BF.needsTDZ != 0 || s.isSwitch) {
            writeLoc(.setLocUninit, slotOf[Int(b)], pops: 0, pushes: 0)
        }
    }
    /// Close the captured lexicals of `s` (their cells keep this iteration's value: QuickJS close_loc).
    func closeScope(_ s: EScope) {
        for b in s.list where captured(b) && !isArgBinding(b) { op(.closeLoc, JustLOps(slotOf[Int(b)])) }
    }
    func leaveScope(_ s: EScope) {
        closeScope(s)
        fn.scope = s.parent
    }
    /// Close every scope from the current one up to (not including) `outer`.
    func closeScopes(above outer: EScope?) {
        var s = fn.scope
        while let c = s, c !== outer { closeScope(c); s = c.parent }
    }

    // MARK: Declarations of a statement list

    /// The identifier nodes of the `let` / `const` declarations directly in `l`, in order (the prototype's subset:
    /// identifier targets; patterns are PARSE-18's and refused where they are emitted).
    func lexicalIdents(_ l: ASTList) -> [NodeID] {
        var out: [NodeID] = []
        for s in ast.items(l) {
            let n = node(s)
            if n.kind == .classNode, n.a != 0, n.op == ClassSyntax.declaration.rawValue { out.append(NodeID(n.a)); continue }   // PARSE-19
            guard n.kind == .varDecl, n.op == VarKind.let.rawValue || n.op == VarKind.const.rawValue else { continue }
            for d in ast.items(ast.listAB(s)) { patternLeaves(NodeID(node(d).a), into: &out) }
        }
        return out
    }
    /// The function declarations directly in `l`.
    func functionDecls(_ l: ASTList) -> [NodeID] {
        ast.items(l).compactMap { let f = sc.unlabel($0); return kind(f) == .function ? f : nil }   // `l: function f(){}`
    }
    /// `var` identifiers declared anywhere in `l` outside nested functions, in source order (the prototype's walk).
    func varIdents(_ l: ASTList, into out: inout [NodeID]) {
        for s in ast.items(l) { varIdents(s, into: &out) }
    }
    func varIdents(_ id: NodeID, into out: inout [NodeID]) {
        if id == 0 { return }
        let n = node(id)
        switch n.kind {
        case .varDecl where n.op == VarKind.var.rawValue:
            for d in ast.items(ast.listAB(id)) { patternLeaves(NodeID(node(d).a), into: &out) }
        case .block: varIdents(ast.listAB(id), into: &out)
        case .ifStmt: varIdents(NodeID(n.b), into: &out); varIdents(NodeID(n.c), into: &out)
        case .forStmt: varIdents(NodeID(n.a), into: &out); varIdents(NodeID(n.d), into: &out)
        case .forIn, .forOf: varIdents(NodeID(n.a), into: &out); varIdents(NodeID(n.c), into: &out)
        case .whileStmt, .withStmt: varIdents(NodeID(n.b), into: &out)
        case .doWhile: varIdents(NodeID(n.a), into: &out)
        case .labeled: varIdents(NodeID(n.b), into: &out)
        case .tryStmt:
            varIdents(NodeID(n.a), into: &out)
            if n.b != 0 { varIdents(NodeID(node(NodeID(n.b)).b), into: &out) }
            varIdents(NodeID(n.c), into: &out)
        case .switchStmt:
            for c in ast.items(ast.listBC(id)) { varIdents(ast.listBC(c), into: &out) }
        default: break
        }
    }

    /// Declare a block's lexical bindings and functions, initialize what needs it and hoist the functions.
    func enterBlock(_ lists: [ASTList], isSwitch: Bool = false) throws -> EScope {
        let s = enterScope(isSwitch: isSwitch)
        var fns: [NodeID] = []
        for l in lists { for t in lexicalIdents(l) { let b = declared(t); if b >= 0 { declare(b, in: s) } } }
        for l in lists { fns += functionDecls(l) }
        for f in fns {
            let nm = ast.funcs[Int(node(f).a)].name
            let b = declared(nm)
            if b >= 0 { declare(b, in: s) }
        }
        initTDZ(s)
        for f in fns { try hoistLocal(f) }
        return s
    }
    /// A hoisted function declaration into its own (local) binding.
    func hoistLocal(_ f: NodeID) throws {
        let nm = ast.funcs[Int(node(f).a)].name
        let b = declared(nm)
        guard b >= 0, slotOf[Int(b)] >= 0 else { throw unsupported("function declaration binding") }
        let k = try compileChild(f)
        op(.fclosure, JustLOps(Int32(k)), pushes: 1)
        emitInit(b)
    }

    // MARK: Resolution

    /// What identifier node `id` resolves to here.
    func resolve(_ id: NodeID, callee: Bool = false) throws -> ERef {
        try wrapDynamic(id, try resolveStatic(id), callee: callee)
    }
    /// The static half of `resolve` (CORE-21 wraps it when object environments may hold the name).
    func resolveStatic(_ id: NodeID) throws -> ERef {
        let w = sc.word(id)
        let i = Int32(w & RW.indexMask) - 1
        if w & RW.global != 0 { return .global(sc.atomOf(id), i) }
        if w & RW.closure != 0 {
            let b = sc.cvs[Int(sc.fns[Int(fn.rec)].cvStart + i)].binding
            try checkSupported(b)
            return .closure(i, b)
        }
        if i < 0 { throw unsupported("unresolved identifier") }
        if let e = moduleEnv[i], fn === moduleFn { return .closure(e, i) }    // PARSE-20: a module-environment cell
        if let e = evalEnvMap[i], fn === evalFn { return .closure(e, i) }     // CORE-21: the caller's binding
        try checkSupported(i)
        if slotOf[Int(i)] < 0 { throw unsupported("a binding before its declaration is emitted (Annex B)") }
        if !fn.strWatch.isEmpty {                                  // PERF-STRAPPEND-DIRECT: the chain names its own target
            for k in fn.strWatch.indices where fn.strWatch[k].binding == i { fn.strWatch[k].hit = true }
        }
        return isArgBinding(i) ? .arg(i) : .local(i)
    }
    private func checkSupported(_ b: Int32) throws {
        switch bkind(b) {
        case BK.import, BK.importNamespace: if moduleFn == nil { throw unsupported("module binding") }   // PARSE-20
        case BK.homeObject, BK.newTarget, BK.activeFunction: throw unsupported("super / new.target")
        default: break
        }
    }
    /// Does a local access through `id` need the TDZ check (the prototype's `needsCheck`)?
    func needsCheck(_ id: NodeID, _ b: Int32) -> Bool {
        let k = bkind(b)
        return (k == BK.let || k == BK.const || k == BK.class || k == BK.classInner || ((k == BK.param || k == BK.catchParam) && !isArgBinding(b))) && sc.word(id) & RW.tdz != 0
    }

    func needsClosureCheck(_ id: NodeID, _ b: Int32) -> Bool {
        let k = bkind(b)
        return isLexical(b) || k == BK.import || (k == BK.param && sc.word(id) & RW.tdz != 0)
    }

    func emitLoad(_ r: ERef, _ id: NodeID) {
        switch r {
        case .local(let b):
            if needsCheck(id, b) { op(.getLocCheck, JustLOps(slotOf[Int(b)]), pushes: 1) }
            else { loadLocSlot(slotOf[Int(b)], borrowable: !captured(b)) }
        case .arg(let b): loadArgSlot(slotOf[Int(b)], borrowable: !captured(b))
        case .closure(let i, let b):
            op(needsClosureCheck(id, b) ? .getVarRefCheck : .getVarRef, JustLOps(i), pushes: 1)
        case .global(let a, _): op(.getVar, JustLOps(Int32(bitPattern: a), ic()), pushes: 1)
        case .dynamic(let a, let tmp, _, let fb):                       // CORE-21 (EmitEval.swift)
            let ls = dynamicBranch(tmp)
            loadLocSlot(tmp, borrowable: false)
            evalOp(JustEvalSub.get, Int32(bitPattern: a), pops: 1, pushes: 1)
            let le = newLabel(); goto_(le)
            bind(ls)
            emitLoad(fb, id)
            bind(le)
        }
    }
    /// Store TOS into `r`; with `keep`, the value stays on the stack.
    func emitStore(_ r: ERef, _ id: NodeID, keep: Bool) throws {
        switch r {
        case .local(let b):
            if bkind(b) == BK.fnSelf { fnSelfStore(keep: keep); return }
            // PutValue checks initialization after the RHS has been evaluated. A checked
            // read preserves its value on the stack until the store or readonly error.
            if needsCheck(id, b) || (isLexical(b) && inSwitch(b)) {
                op(.getLocCheck, JustLOps(slotOf[Int(b)]), pushes: 1)
                drop()
            }
            if bkind(b) == BK.const || bkind(b) == BK.classInner { throwReadOnlyStore(keep: keep); return }
            writeLoc(keep ? .setLoc : .putLoc, slotOf[Int(b)], pops: 1, pushes: keep ? 1 : 0)
        case .arg(let b):
            writeArg(keep ? .setArg : .putArg, slotOf[Int(b)], pops: 1, pushes: keep ? 1 : 0)
        case .closure(let i, let b):
            if moduleEnv[b] != nil {                         // PARSE-20: a module cell (EmitModule.swift)
                try moduleCellStore(i, b, id, keep: keep); return
            }
            if bkind(b) == BK.fnSelf { fnSelfStore(keep: keep); return }
            if bkind(b) == BK.const || bkind(b) == BK.classInner {
                op(.getVarRefCheck, JustLOps(i), pushes: 1)
                drop()
                throwReadOnlyStore(keep: keep)
                return
            }
            if keep { dup() }
            let checked = isLexical(b) || (bkind(b) == BK.param && sc.word(id) & RW.tdz != 0)
            op(checked ? .putVarRefCheck : .putVarRef, JustLOps(i), pops: 1)
        case .global(let a, _):
            if keep { dup() }
            op(.putVar, JustLOps(Int32(bitPattern: a), ic()), pops: 1)
        case .dynamic(let a, let tmp, _, let fb):                       // CORE-21 (EmitEval.swift)
            let ls = dynamicBranch(tmp)
            loadLocSlot(tmp, borrowable: false)
            evalOp(JustEvalSub.put, Int32(bitPattern: a), keep ? 1 : 0, pops: 2, pushes: keep ? 1 : 0)
            let le = newLabel(); goto_(le)
            bind(ls)
            try emitStore(fb, id, keep: keep)
            bind(le)
        }
    }
    /// Initialize a declared binding (let / const / var initializer, hoisted function, catch parameter).
    func emitInit(_ b: Int32) {
        if let e = moduleEnv[b], fn === moduleFn { op(.putVarRef, JustLOps(e), pops: 1); return }   // PARSE-20
        if isArgBinding(b) { writeArg(.putArg, slotOf[Int(b)], pops: 1, pushes: 0) }
        else { writeLoc(.putLoc, slotOf[Int(b)], pops: 1, pushes: 0) }
    }
    /// Does a store to `r` qualify for the in-place `incLoc` / `decLoc` (a plain initialized local)?
    func isPlainLocal(_ r: ERef, _ id: NodeID) -> Int32? {
        guard case .local(let b) = r, bkind(b) != BK.const, bkind(b) != BK.fnSelf, bkind(b) != BK.classInner,
              !needsCheck(id, b), !(isLexical(b) && inSwitch(b)) else { return nil }
        return slotOf[Int(b)]
    }
    /// PERF-STRAPPEND-DIRECT: may `L += <string chain>` append its pieces straight into L's string? Only when nothing
    /// can observe L between the first piece and the store: L is an uncaptured `var` / `let` of this function (no
    /// closure, eval or arguments object reaches it) and the statement is outside every source `try` (a throw from a
    /// substitution then leaves the function, so the half-built value dies with the frame). References to L inside
    /// the chain itself are found while it is emitted (`fn.strWatch`).
    func strAppendDirect(_ b: Int32) -> Bool {
        let k = bkind(b)
        return (k == BK.var || k == BK.let) && !captured(b) && !isArgBinding(b) && fn.userTry == 0
    }
}
