// EmitStmt.swift — PARSE-17: statement lists and completion values, Annex B function declarations in blocks, `with`.
//
// Completion values (ES UpdateEmpty). Only script code observes them (the program's result; eval code is CORE-21's),
// so only global code keeps the hidden completion local (`fn.completion`, slot 0). The scheme is V8's:
//   * an expression statement stores its value into the local;
//   * a statement whose result is `UpdateEmpty(C, undefined)` — if, switch, every loop, try, with — stores
//     `undefined` at its start, so an empty or abrupt-with-empty completion inside it yields undefined;
//   * every other statement (blocks, declarations, labels, break / continue) leaves the local alone (`empty`),
//     which is UpdateEmpty against the value of the statements before it.
// A break / continue carries the current value out (UpdateEmpty(break, V)); a finally that completes normally
// restores the try / catch value (EmitControl.swift).
//
// Elision (V8's Rewriter): in a statement list, statement i stores nothing when a later statement j in the same list
// always stores before control can leave the list normally: j is a "writer" (above) compiled with completion on, and
// neither statement i nor any statement between them contains a break / continue (which could leave the list with
// i's value). So `a(); b(); c;` stores once, and a loop followed by `result;` keeps its body free of stores.
//
// Annex B.3.3 (sloppy block functions): PARSE-11 gives a block function a var "twin" (`BF.annexB`, `link`);
// the function is hoisted into its block binding at block entry, and evaluating the declaration copies the block
// binding into the twin. `if (x) function f(){}` (B.3.4) is a block of its own; `l: function f(){}` is a function
// declaration of the enclosing list.

nonisolated extension JustEmitter {

    /// Test hook (EmitTests.testMatchesPrototypeBytecode): emit the prototype's completion stores — no
    /// `undefined` reset at if / switch and no elision — so the PARSE-15 identity gate still compares bytecode.
    nonisolated(unsafe) static var prototypeCompletion = false
    /// Test hook: Annex B block / labelled / `if` functions compiled (the prototype got those wrong; the identity gate
    /// skips them and EmitStmtTests checks them against jsc).
    nonisolated(unsafe) static var annexBCompiled = 0
    /// Test hook (CORE-21): a `with` statement or a direct eval site compiled (the prototype compiles neither the same
    /// way; the identity gates skip such snippets and EvalWithTests checks them against jsc).
    nonisolated(unsafe) static var dynamicCompiled = 0

    // MARK: Statement lists

    func emitStatementList(_ l: ASTList, completion: Bool) throws {
        guard completion && fn.isGlobal && !JustEmitter.prototypeCompletion else {
            for s in ast.items(l) { try stmt(s, completion: completion) }
            return
        }
        let items = Array(ast.items(l))
        var needed = [Bool](repeating: true, count: items.count)
        var covered = false                                    // a later writer stores before the list can be left
        var i = items.count - 1
        while i >= 0 {
            let s = items[i]
            let jumps = containsJump(s)
            needed[i] = !covered || jumps
            if needed[i] && isCompletionWriter(s) { covered = true } else if jumps { covered = false }
            i -= 1
        }
        for (k, s) in items.enumerated() { try stmt(s, completion: needed[k]) }
    }

    /// Does statement `id`, compiled with completion on, store the completion local before any way out of it?
    func isCompletionWriter(_ id: NodeID) -> Bool {
        let n = node(id)
        switch n.kind {
        case .exprStmt, .ifStmt, .switchStmt, .forStmt, .whileStmt, .doWhile, .forIn, .forOf, .tryStmt, .withStmt: return true
        case .labeled:
            var c = id
            while kind(c) == .labeled { c = NodeID(node(c).b) }
            return kind(c) != .block && kind(c) != .function && isCompletionWriter(c)
        default: return false
        }
    }

    /// Does statement `id` contain a `break` / `continue` (outside nested functions)? Expressions cannot hold one.
    func containsJump(_ id: NodeID) -> Bool {
        if id == 0 { return false }
        let n = node(id)
        switch n.kind {
        case .breakStmt, .continueStmt: return true
        case .block: return ast.items(ast.listAB(id)).contains { containsJump($0) }
        case .ifStmt: return containsJump(NodeID(n.b)) || containsJump(NodeID(n.c))
        case .forStmt: return containsJump(NodeID(n.d))
        case .forIn, .forOf: return containsJump(NodeID(n.c))
        case .whileStmt, .withStmt, .labeled: return containsJump(NodeID(n.b))
        case .doWhile: return containsJump(NodeID(n.a))
        case .switchStmt: return ast.items(ast.listBC(id)).contains { c in ast.items(ast.listBC(c)).contains { containsJump($0) } }
        case .tryStmt:
            return containsJump(NodeID(n.a)) || (n.b != 0 && containsJump(NodeID(node(NodeID(n.b)).b))) || containsJump(NodeID(n.c))
        default: return false
        }
    }

    /// The `undefined` store of a statement whose completion is UpdateEmpty(C, undefined).
    func resetCompletion(_ completion: Bool) {
        if completion && fn.isGlobal { pushUndef(); putLocal(fn.completion) }
    }

    // MARK: Function declarations as statements (Annex B)

    /// A function declaration reached in statement position: hoisted already; an Annex B block function copies its
    /// block binding into its var twin here (B.3.3.1 / B.3.3.2 step "when the FunctionDeclaration f is evaluated").
    func functionStmt(_ id: NodeID) throws {
        let nm = ast.funcs[Int(node(id).a)].name
        if nm == 0 { return }
        let b = declared(nm)
        guard b >= 0, bflags(b) & BF.annexB != 0 else { return }
        JustEmitter.annexBCompiled += 1
        let twin = sc.bindings[Int(b)].link
        guard twin >= 0, slotOf[Int(b)] >= 0 else { throw unsupported("Annex B function binding") }
        emitLoad(.local(b), nm)
        if evalFn != nil, try storeEvalTwin(twin) {                   // CORE-21: a sloppy eval's Annex B twin
        } else if bflags(twin) & BF.global != 0 {
            evalOp(JustEvalSub.putAnnexBGlobal, Int32(bitPattern: sc.bindings[Int(twin)].name), pops: 1)
        } else {
            guard slotOf[Int(twin)] >= 0 else { throw unsupported("Annex B var binding") }
            emitInit(twin)
        }
    }

    /// `l: m: function f(){}`: a function declaration of the enclosing list (hoisted there).
    func labeledFunction(_ id: NodeID) throws {
        JustEmitter.annexBCompiled += 1
        try functionStmt(id)
    }

    /// `if (x) function f(){}` (B.3.4): the declaration in a block of its own (PARSE-11 opened that scope).
    func branchFunction(_ id: NodeID) throws {
        JustEmitter.annexBCompiled += 1
        let s = enterScope()
        let nm = ast.funcs[Int(node(id).a)].name
        let b = nm != 0 ? declared(nm) : -1
        guard b >= 0 else { throw unsupported("function declaration binding") }
        declare(b, in: s)
        try hoistLocal(id)
        try functionStmt(id)
        leaveScope(s)
    }

    /// The var twins of the Annex B block functions of a function body (or the program), in source order: PARSE-11
    /// declared them in the var scope, so they get a slot (or a global `defineVar`) at function entry.
    func annexBTwins(_ l: ASTList) -> [Int32] {
        var out: [Int32] = []
        func visit(_ id: NodeID, nested: Bool) {
            if id == 0 { return }
            let n = node(id)
            switch n.kind {
            case .function:
                guard nested else { return }
                let nm = ast.funcs[Int(n.a)].name
                let b = nm != 0 ? declared(nm) : -1
                if b >= 0, bflags(b) & BF.annexB != 0 {
                    let t = sc.bindings[Int(b)].link
                    if t >= 0 && !out.contains(t) { out.append(t) }
                }
            case .block: for s in ast.items(ast.listAB(id)) { visit(s, nested: true) }
            case .ifStmt: visit(NodeID(n.b), nested: true); visit(NodeID(n.c), nested: true)
            case .forStmt: visit(NodeID(n.d), nested: true)
            case .forIn, .forOf: visit(NodeID(n.c), nested: true)
            case .whileStmt, .withStmt: visit(NodeID(n.b), nested: true)
            case .doWhile: visit(NodeID(n.a), nested: true)
            case .labeled: visit(NodeID(n.b), nested: nested)
            case .switchStmt: for c in ast.items(ast.listBC(id)) { for s in ast.items(ast.listBC(c)) { visit(s, nested: true) } }
            case .tryStmt:
                visit(NodeID(n.a), nested: true)
                if n.b != 0 { visit(NodeID(node(NodeID(n.b)).b), nested: true) }
                visit(NodeID(n.c), nested: true)
            default: break
            }
        }
        for s in ast.items(l) { visit(s, nested: false) }
        return out
    }
    /// Function entry: give the Annex B twins of `body` their slots (the ones not already declared as vars).
    func declareAnnexBTwins(_ body: ASTList, in s: EScope?) {
        for t in annexBTwins(body) where bflags(t) & BF.global == 0 { declare(t, in: s) }
    }
    /// Global code: the names of the Annex B twins (each gets a `defineVar` like a top-level var).
    func annexBGlobalNames(_ body: ASTList) -> [JustAtom] {
        annexBTwins(body).compactMap { bflags($0) & BF.global != 0 ? sc.bindings[Int($0)].name : nil }
    }

    // MARK: with

    /// `with (obj) body`: ToObject of the head into the with scope's hidden binding (PARSE-11, ScopeEval.swift);
    /// names in the body that PARSE-12 found crossing it are looked up on it first (`ERef.dynamic`, EmitEval.swift).
    /// Completion: UpdateEmpty(body, undefined).
    func withStmt(_ id: NodeID, _ n: ASTNode, completion: Bool) throws {
        JustEmitter.dynamicCompiled += 1
        resetCompletion(completion)
        let head = NodeID(n.a)
        try expr(head, value: true)
        evalOp(JustEvalSub.withObject, Int32(bitPattern: spanAtom(head)), pops: 1, pushes: 1)
        let s = enterScope()
        let wb = sc.withObjectBinding(id)
        if wb >= 0 { declare(wb, in: s); emitInit(wb) } else { drop() }
        try stmt(NodeID(n.b), completion: completion)
        leaveScope(s)
    }
}
