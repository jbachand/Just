// EmitStmtCore.swift — PARSE-15: the statement forms the prototype compiled (expression statements, declarations,
// if, the loops, for-in / for-of, switch), in the prototype's shapes. PARSE-17 was to take these
// over and extend them (completion values everywhere, patterns via PARSE-18, `with`, `for await`). PARSE-17 kept them
// here and added the UpdateEmpty resets, Annex B branch functions and the B.3.5 for-in initializer (EmitStmt.swift).
//
//   for (init; test; update) body   inverted: init; goto test; body: …; cont: [close]; update; test: cond → body
//   while (test) body               goto test; body: …; test: cond → body
//   for (left in/of right) body     right; forXStart s; Top: forXNext s → Done; [region] left = v; body; Cont:
//                                   [close captures] [/region]; goto Top; Done: drop
//   switch                          discriminant in a hidden local; each case test a strict cmpBr against it

nonisolated extension JustEmitter {

    func exprStmt(_ id: NodeID, _ n: ASTNode, completion: Bool) throws {
        let e = NodeID(n.a)
        // a directive's value is still the completion ('q' -> "q"); the prototype dropped it (diff-test hook)
        if kind(e) == .stringLit && JustEmitter.prototypeCompletion { return }
        if completion && fn.isGlobal {
            try expr(e, value: true)
            putLocal(fn.completion)
        } else {
            if kind(e) == .stringLit { return }                   // a directive (or a dead string): no code
            try expr(e, value: false)
        }
    }

    func varDecl(_ id: NodeID, _ n: ASTNode) throws {
        let isVar = n.op == VarKind.var.rawValue
        guard n.op <= VarKind.const.rawValue else { throw unsupported("using declaration") }
        for d in ast.items(ast.listAB(id)) {
            let dn = node(d)
            let t = NodeID(dn.a), initializer = NodeID(dn.b)
            if isPatternNode(t) {                                    // PARSE-18 (the parser requires an initializer)
                try expr(initializer, value: true)
                fn.pos.patInit = initializer                         // PARSE-24: the iterator open quotes it
                try bindTarget(t, isVar ? .varDecl : .lexDecl)
                fn.pos.patInit = 0
                continue
            }
            let r = try declTarget(t)
            if initializer != 0 {
                try expr(initializer, value: true, name: sc.atomOf(t))
            } else if isVar {
                continue
            } else {
                pushUndef()
            }
            switch r {
            case .local(let b), .arg(let b): emitInit(b)
            case .global(let a, _) where !isVar: evalOp(JustEvalSub.initGlobalLex, Int32(bitPattern: a), pops: 1)
            default: try emitStore(r, t, keep: false)
            }
        }
    }
    /// The binding a declaring identifier initializes (its `res` word is a declaration: never a TDZ access).
    func declTarget(_ t: NodeID) throws -> ERef {
        let w = sc.word(t)
        if w & RW.global != 0 { return try wrapDynamic(t, .global(sc.atomOf(t), Int32(w & RW.indexMask) - 1), callee: false) }
        return try resolve(t)
    }

    func ifStmt(_ n: ASTNode, completion: Bool) throws {
        let lElse = newLabel()
        try branch(NodeID(n.a), ifTrue: false, to: lElse)
        if !JustEmitter.prototypeCompletion { resetCompletion(completion) }   // UpdateEmpty(C, undefined)
        try branchStmt(NodeID(n.b), completion: completion)
        if n.c != 0 {
            let lEnd = newLabel()
            goto_(lEnd)
            bind(lElse)
            try branchStmt(NodeID(n.c), completion: completion)
            bind(lEnd)
        } else {
            bind(lElse)
        }
    }
    /// The body of an if / loop: a lone function declaration there is Annex B (its own block): not in the subset.
    func branchStmt(_ id: NodeID, completion: Bool) throws {
        if kind(id) == .function { try branchFunction(id); return }        // B.3.4 (only `if` parses it)
        try stmt(id, completion: completion)
    }

    func loopCompletion(_ completion: Bool) {
        if completion && fn.isGlobal { pushUndef(); putLocal(fn.completion) }
    }

    func forStmt(_ id: NodeID, _ n: ASTNode, labels: [Int32], completion: Bool) throws {
        let outer = fn.scope
        let ini = NodeID(n.a), test = NodeID(n.b), update = NodeID(n.c), body = NodeID(n.d)
        var loopScope: EScope? = nil
        if ini != 0, kind(ini) == .varDecl, node(ini).op != VarKind.var.rawValue {
            loopScope = enterScope()
            var leaves: [NodeID] = []
            for d in ast.items(ast.listAB(ini)) { patternLeaves(NodeID(node(d).a), into: &leaves) }
            for t in leaves { let b = declared(t); if b >= 0 { declare(b, in: loopScope) } }
            initTDZ(loopScope!)
        }
        loopCompletion(completion)
        if ini != 0 {
            if kind(ini) == .varDecl { try varDecl(ini, node(ini)) } else { try expr(ini, value: false) }
        }
        let lBody = newLabel(), lCont = newLabel(), lTest = newLabel(), lBreak = newLabel()
        if test != 0 { goto_(lTest) }
        bind(lBody)
        fn.breakables.append(EBreakable(labels: labels, breakLabel: lBreak, continueLabel: lCont, outerScope: outer,
                                        loopScope: loopScope, isLoop: true))
        try branchStmt(body, completion: completion)
        fn.breakables.removeLast()
        bind(lCont)
        if let loopScope { closeScope(loopScope) }          // per-iteration bindings: this iteration's closures keep their copy
        if update != 0 { try expr(update, value: false) }
        bind(lTest)
        if test != 0 { try branch(test, ifTrue: true, to: lBody) } else { goto_(lBody) }
        if let loopScope { leaveScope(loopScope) }
        bind(lBreak)
    }

    func whileStmt(_ n: ASTNode, labels: [Int32], completion: Bool) throws {
        loopCompletion(completion)
        let lBody = newLabel(), lTest = newLabel(), lBreak = newLabel()
        goto_(lTest)
        bind(lBody)
        fn.breakables.append(EBreakable(labels: labels, breakLabel: lBreak, continueLabel: lTest, outerScope: fn.scope,
                                        loopScope: nil, isLoop: true))
        try branchStmt(NodeID(n.b), completion: completion)
        fn.breakables.removeLast()
        bind(lTest)
        try branch(NodeID(n.a), ifTrue: true, to: lBody)
        bind(lBreak)
    }

    func doWhileStmt(_ n: ASTNode, labels: [Int32], completion: Bool) throws {
        loopCompletion(completion)
        let lBody = newLabel(), lTest = newLabel(), lBreak = newLabel()
        bind(lBody)
        fn.breakables.append(EBreakable(labels: labels, breakLabel: lBreak, continueLabel: lTest, outerScope: fn.scope,
                                        loopScope: nil, isLoop: true))
        try branchStmt(NodeID(n.a), completion: completion)
        fn.breakables.removeLast()
        bind(lTest)
        try branch(NodeID(n.b), ifTrue: true, to: lBody)
        bind(lBreak)
    }

    // CORE-19 shapes. Two hidden locals s, s+1 hold the loop state (VM/Iteration.swift).
    func forInOfStmt(_ id: NodeID, _ n: ASTNode, labels: [Int32], completion: Bool) throws {
        let isOf = n.kind == .forOf
        if isOf && n.flags & NF.await != 0 { try forAwaitStmt(id, n, labels: labels, completion: completion); return }   // PARSE-20
        let outer = fn.scope
        let left = NodeID(n.a), right = NodeID(n.b), body = NodeID(n.c)
        var declIdent: NodeID = 0, lexical = false
        if kind(left) == .varDecl {
            let decls = ast.items(ast.listAB(left))
            guard decls.count == 1 else { throw unsupported("for-in/of declaration") }
            if node(decls[0]).b != 0 {                      // B.3.5 `for (var x = init in o)`: x = init first
                guard !isOf, node(left).op == VarKind.var.rawValue,
                      kind(NodeID(node(decls[0]).a)) == .identifier else { throw unsupported("for-in/of initializer") }
                let t = NodeID(node(decls[0]).a)
                try expr(NodeID(node(decls[0]).b), value: true, name: sc.atomOf(t))
                let r = try declTarget(t)
                switch r {
                case .local(let b), .arg(let b): emitInit(b)
                default: try emitStore(r, t, keep: false)
                }
            }
            guard node(left).op <= VarKind.const.rawValue else { throw unsupported("using declaration") }
            declIdent = NodeID(node(decls[0]).a)
            lexical = node(left).op != VarKind.var.rawValue
        } else {
            switch kind(left) {
            case .identifier: break
            case .member where node(left).flags & NF.optional == 0 && kind(NodeID(node(left).b)) == .identifier
                                && kind(NodeID(node(left).a)) != .superExpr: break
            case .index where node(left).flags & NF.optional == 0 && kind(NodeID(node(left).b)) == .stringLit
                                && kind(NodeID(node(left).a)) != .superExpr: break
            case .member where node(left).flags & NF.optional == 0, .index where node(left).flags & NF.optional == 0:
                break                                               // PARSE-23: `o[k]`, `o.#x`, `super.x` (bindTarget)
            case .arrayPattern, .objectPattern: break               // PARSE-18
            default: throw unsupported("for-in/of target")
            }
        }
        var loopScope: EScope? = nil
        var binding: Int32 = -1
        if lexical {
            let s = enterScope()
            loopScope = s
            if isPatternNode(declIdent) {                           // PARSE-18: every leaf is a per-iteration binding
                var leaves: [NodeID] = []
                patternLeaves(declIdent, into: &leaves)
                for t in leaves { let b = declared(t); if b >= 0 { declare(b, in: s) } }
            } else {
                binding = declared(declIdent)
                guard binding >= 0 else { throw unsupported("for-in/of binding") }
                declare(binding, in: s)
            }
            initTDZ(s)
        }
        loopCompletion(completion)
        try expr(right, value: true)
        let s = fn.newLocal()
        _ = fn.newLocal()                                    // s + 1
        // PARSE-24: JSC's for-of range: from the binding (a pattern: from its declaration keyword) to the iterable.
        let headStart = declIdent != 0 && !isPatternNode(declIdent) ? node(declIdent).start : node(left).start
        let headRange = (headStart, parenthesizedEnd(right))
        if isOf { fn.pos.forced = iteratorOpenSite(source: right, fallback: headRange) }
        op(isOf ? .forOfStart : .forInStart, JustLOps(s), pops: 1)
        if let loopScope { closeScope(loopScope) }           // a closure in the head keeps the TDZ cell
        let lTop = newLabel(), lDone = newLabel(), lCont = newLabel(), lBreak = newLabel()
        bind(lTop)
        var nx = LInsn(op: isOf ? .forOfNext : .forInNext, operands: JustLOps(s, 0), pushes: 1)
        nx.targetPC = lDone; nx.targetOperand = 1
        if fn.reachable { fn.labelDepth[lDone] = fn.depth + 1 }
        emit(nx)
        var region: Int32 = -1
        if isOf {
            region = fn.regionSeq; fn.regionSeq += 1
            pseudo(.tryBegin, JustLOps(region, Int32(fn.depth), JustRegionKind.iteratorClose, s))
        }
        // The value into the target.
        if binding >= 0 {
            emitInit(binding)
        } else if isPatternNode(declIdent) {
            (fn.pos.forHeadStart, fn.pos.forHeadEnd) = headRange
            try bindTarget(declIdent, lexical ? .lexDecl : .varDecl)
            fn.pos.forHeadEnd = 0
        } else if isPatternNode(left) || isClassRef(left) || (kind(left) == .index && kind(NodeID(node(left).b)) != .stringLit) {
            (fn.pos.forHeadStart, fn.pos.forHeadEnd) = headRange
            try bindTarget(left, .assign)
            fn.pos.forHeadEnd = 0
        } else if declIdent != 0 {
            let r = try declTarget(declIdent)
            switch r {
            case .local(let b), .arg(let b): emitInit(b)
            default: try emitStore(r, declIdent, keep: false)
            }
        } else if kind(left) == .identifier {
            try emitStore(try resolve(left), left, keep: false)
        } else {
            let key = try propertyKey(left)
            try expr(NodeID(node(left).a), value: true)
            op(.swap, pops: 2, pushes: 2)
            let (ls, le) = span(left)                        // PARSE-24: "(evaluating 'o.a.x')"
            fn.pos.forced = JustSite(pos: memberDivot(left), spanStart: ls, spanEnd: le)
            putField(key)
        }
        fn.breakables.append(EBreakable(labels: labels, breakLabel: lBreak, continueLabel: lCont, outerScope: outer,
                                        loopScope: loopScope, isLoop: true, iterSlot: isOf ? s : nil,
                                        iterHead: isOf ? headRange : nil))
        try branchStmt(body, completion: completion)
        fn.breakables.removeLast()
        bind(lCont)
        if let loopScope { closeScope(loopScope) }
        if isOf { tryEnd(region) }
        goto_(lTop)
        bind(lDone)
        drop()
        if let loopScope { leaveScope(loopScope) }
        bind(lBreak)
    }

    /// The case tests as a dense int32 table (PERF-THROW): every test a number literal or `-literal` with an int32
    /// value (-0 is 0: `-0 === 0`), at least 4 of them, the value span at most 2 * count + 8 (and 1024). `index[v - min]`
    /// is the first case whose test is v (-1 none: the default). nil: keep the compare chain.
    func denseSwitchTable(_ cases: [NodeID]) -> (min: Int32, index: [Int])? {
        var vals: [(v: Int32, i: Int)] = []
        for (i, c) in cases.enumerated() {
            let t = NodeID(node(c).a)
            if t == 0 { continue }
            let d: Double
            if kind(t) == .numberLit { d = ast.number(t) }
            else if kind(t) == .unary, node(t).op == UnOp.neg.rawValue, kind(NodeID(node(t).a)) == .numberLit { d = -ast.number(NodeID(node(t).a)) }
            else { return nil }
            guard let v = Int32(exactly: d) else { return nil }
            vals.append((v, i))
        }
        guard vals.count >= 4, let lo = vals.map({ $0.v }).min(), let hi = vals.map({ $0.v }).max() else { return nil }
        let span = Int(hi) - Int(lo) + 1
        guard span <= 2 * vals.count + 8, span <= 1024 else { return nil }
        var index = [Int](repeating: -1, count: span)
        for x in vals where index[Int(x.v) - Int(lo)] < 0 { index[Int(x.v) - Int(lo)] = x.i }
        return (lo, index)
    }

    func switchStmt(_ id: NodeID, _ n: ASTNode, completion: Bool) throws {
        let outer = fn.scope
        try expr(NodeID(n.a), value: true)
        if !JustEmitter.prototypeCompletion { resetCompletion(completion) }   // CaseBlock: V = undefined
        let tmp = fn.newLocal()
        putLocal(tmp)
        let cases = Array(ast.items(ast.listBC(id)))
        let s = try enterBlock(cases.map { ast.listBC($0) }, isSwitch: true)
        let lBreak = newLabel()
        let caseLabels = cases.map { _ in newLabel() }
        let lDefault = cases.firstIndex(where: { node($0).a == 0 }).map { caseLabels[$0] } ?? lBreak
        if !JustEmitter.prototypeCompletion, let tab = denseSwitchTable(cases) {
            // PERF-THROW: one switchJmp + a goto per value (no case test has side effects or can throw).
            op(.switchJmp, JustLOps(tmp, tab.min, Int32(tab.index.count)))
            for k in tab.index { jump(.goto_, JustLOps(0), to: k >= 0 ? caseLabels[k] : lDefault, operand: 0, pops: 0, uncond: false) }
        } else {
            for (i, c) in cases.enumerated() {
                let t = NodeID(node(c).a)
                if t == 0 { continue }
                loadRaw(tmp)
                try expr(t, value: true)
                jump(.cmpBr, JustLOps(6 | 8, 0), to: caseLabels[i], operand: 1, pops: 2, uncond: false, tolerant: 0)
            }
        }
        goto_(lDefault)
        fn.breakables.append(EBreakable(labels: [], breakLabel: lBreak, continueLabel: nil, outerScope: outer,
                                        loopScope: nil, isLoop: false))
        for (i, c) in cases.enumerated() {
            bind(caseLabels[i])
            try stmtList(ast.listBC(c), completion: completion)
        }
        fn.breakables.removeLast()
        leaveScope(s)
        bind(lBreak)
    }
}
