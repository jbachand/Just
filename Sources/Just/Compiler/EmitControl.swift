// EmitControl.swift — PARSE-15: labels, break / continue / return, dead code, try / catch / finally (CORE-15).
//
// Dead code: after an unconditional transfer (`goto`, `ret`, `throw`) `fn.reachable` is false and `emit` drops
// everything until a label is bound (`bind` restores the depth recorded by the jumps to it). A label nobody jumps to
// and that is bound in dead code keeps the code dead-but-bound; `finish` gives a label bound at the end an instruction.
//
// Zero-cost try: a region is two IR-only markers (`tryBegin` naming its handler label and the operand depth,
// `tryEnd`); the handler starts with the exception pushed at that depth.
//   try B catch (e) C          tryBegin r1→H1; B; tryEnd r1; goto End; H1: close B's captures; e = exc; C; End:
//   try B [catch (e) C] finally F
//                              tryBegin r2→H2; [r1 as above, `ct = 0; goto F` instead of `goto End`]
//                              tryEnd r2; ct = 0; goto F; H2: close captures; cv = exc; ct = 1;
//                              F: F; dispatch on ct (0 End, 1 rethrow cv, 2 return cv, 3+ break/continue target)
// Global code: a finally that completes normally keeps the try/catch's completion value (ES UpdateEmpty).

nonisolated extension JustEmitter {

    // MARK: Labels

    /// `l1: l2: stmt`: a loop takes the labels (its continue target); anything else gets a break target.
    func labeledStmt(_ id: NodeID, completion: Bool) throws {
        var labels: [Int32] = []
        var cur = id
        while kind(cur) == .labeled { labels.append(node(cur).a); cur = NodeID(node(cur).b) }
        let n = node(cur)
        switch n.kind {
        case .forStmt: try forStmt(cur, n, labels: labels, completion: completion)
        case .whileStmt: try whileStmt(n, labels: labels, completion: completion)
        case .doWhile: try doWhileStmt(n, labels: labels, completion: completion)
        case .forIn, .forOf: try forInOfStmt(cur, n, labels: labels, completion: completion)
        case .function: try labeledFunction(cur)                // hoisted with its list; Annex B copy
        default:
            let lBreak = newLabel()
            fn.breakables.append(EBreakable(labels: labels, breakLabel: lBreak, continueLabel: nil, outerScope: fn.scope,
                                            loopScope: nil, isLoop: false))
            try stmt(cur, completion: completion)
            fn.breakables.removeLast()
            bind(lBreak)
        }
    }

    func breakStmt(_ n: ASTNode) throws {
        let label = n.a
        guard let t = fn.breakables.lastIndex(where: { label == 0 ? ($0.isLoop || $0.continueLabel == nil && $0.labels.isEmpty) : $0.labels.contains(label) }) else {
            throw JustCompileError.syntax(label == 0 ? "Invalid break statement" : "Cannot use the undeclared label '\(atomName(JustAtom(bitPattern: label)))'.")
        }
        jumpOut(fn.breakables[t].breakLabel, breakable: t, closeAbove: fn.breakables[t].outerScope)
    }
    func continueStmt(_ n: ASTNode) throws {
        let label = n.a
        guard let t = fn.breakables.lastIndex(where: { $0.isLoop && (label == 0 || $0.labels.contains(label)) }) else {
            throw JustCompileError.syntax(label == 0 ? "Invalid continue statement" : "Cannot use the undeclared label '\(atomName(JustAtom(bitPattern: label)))'.")
        }
        let b = fn.breakables[t]
        jumpOut(b.continueLabel!, breakable: t, closeAbove: b.loopScope ?? b.outerScope)
    }

    func returnStmt(_ n: ASTNode) throws {
        if fn.isGlobal { throw JustCompileError.syntax("Return statements are only valid inside functions.") }
        let e = NodeID(n.a)
        if fn.isAsyncGenerator { try asyncGeneratorReturn(e); return }     // PARSE-20: `return e` awaits e
        if !fn.finallies.isEmpty || fn.breakables.contains(where: { $0.iterSlot != nil }) {
            if e != 0 { try expr(e, value: true) } else { pushUndef() }
            returnTop()
        } else if e != 0 {
            try returnValue(e)
        } else { retUndef() }
    }

    // MARK: Leaving through finallies and for-of loops

    func tryBegin(handler: Int) -> Int32 {
        let id = fn.regionSeq; fn.regionSeq += 1
        let d = fn.reachable ? fn.depth : 0
        fn.labelDepth[handler] = d + 1
        pseudo(.tryBegin, JustLOps(id, Int32(d)), target: handler)
        return id
    }
    func tryEnd(_ id: Int32) { pseudo(.tryEnd, JustLOps(id)) }
    func setCt(_ f: EFinally, _ k: Int32) { pushInt(k); putLocal(f.ct) }
    func branchCt(_ f: EFinally, _ k: Int32, _ label: Int) {
        loadRaw(f.ct); pushInt(k)
        jump(.cmpBr, JustLOps(6 | 8, 0), to: label, operand: 1, pops: 2, uncond: false)
    }
    /// Push cv's value (owned) and clear cv.
    func takeCv(_ f: EFinally) { loadRaw(f.cv); pushUndef(); putLocal(f.cv) }

    /// Return TOS, through the innermost finally if there is one.
    func returnTop() {
        closeIterators(from: fn.finallies.last?.breakableDepth ?? 0)
        if let f = fn.finallies.last {
            // From inside an expression (a generator's return() at a yield) the finally runs at the try's depth.
            var d = fn.depth - 1
            while d > f.depth { op(.nip, pops: 2, pushes: 1); d -= 1 }
            putLocal(f.cv)
            f.hasReturn = true
            setCt(f, 2); goto_(f.entry)
        } else {
            ret()
        }
    }
    /// A break / continue to `label` (the target of breakable `t`): through the innermost finally it crosses, if any.
    func jumpOut(_ label: Int, breakable t: Int, closeAbove: EScope?) {
        if let f = fn.finallies.last, f.breakableDepth > t {
            closeIterators(from: f.breakableDepth)
            closeScopes(above: f.scope)
            let code: Int32
            if let j = f.jumps.first(where: { $0.label == label }) { code = j.code }
            else { code = Int32(3 + f.jumps.count); f.jumps.append((code, label, t, closeAbove)) }
            setCt(f, code); goto_(f.entry)
        } else {
            closeIterators(from: label == fn.breakables[t].breakLabel ? t : t + 1)
            closeScopes(above: closeAbove)
            goto_(label)
        }
    }
    /// IteratorClose (normal completion) for the for-of loops among fn.breakables[from...], innermost first.
    func closeIterators(from: Int) {
        var k = fn.breakables.count - 1
        while k >= from {
            if let s = fn.breakables[k].iterSlot {
                if fn.breakables[k].asyncIter { asyncIteratorClose(s) } else {   // PARSE-20
                    if let hr = fn.breakables[k].iterHead { fn.pos.forced = JustSite(pos: hr.0, spanStart: hr.0, spanEnd: hr.1) }
                    op(.forOfClose, JustLOps(s))
                }
            }
            k -= 1
        }
    }
    /// A handler entered by a throw out of code that declared fn.bindings[n0...]: close the captured ones.
    func closeCaptured(since n0: Int) {
        for b in fn.bindings[n0...] where captured(b) && !isArgBinding(b) { op(.closeLoc, JustLOps(slotOf[Int(b)])) }
    }

    // MARK: try

    func tryStmt(_ n: ASTNode, completion: Bool) throws {
        fn.userTry += 1; defer { fn.userTry -= 1 }                 // PERF-STRAPPEND-DIRECT (strAppendDirect)
        let global = completion && fn.isGlobal
        if global { pushUndef(); putLocal(fn.completion) }
        let block = NodeID(n.a), clause = NodeID(n.b), finallyBody = NodeID(n.c)
        let lEnd = newLabel()
        let n0 = fn.bindings.count
        var fin: EFinally? = nil
        var finRegion: Int32 = -1
        let lFinThrow = newLabel()
        if finallyBody != 0 {
            let f = EFinally(ct: fn.newLocal(), cv: fn.newLocal(), entry: newLabel(), scope: fn.scope,
                             breakableDepth: fn.breakables.count, depth: fn.depth)
            fin = f
            finRegion = tryBegin(handler: lFinThrow)
            fn.finallies.append(f)
        }
        if clause != 0 {
            let lCatch = newLabel()
            let r = tryBegin(handler: lCatch)
            try stmt(block, completion: completion)
            tryEnd(r)
            if let f = fin { setCt(f, 0); goto_(f.entry) } else { goto_(lEnd) }
            bind(lCatch)
            closeCaptured(since: n0)
            if global { pushUndef(); putLocal(fn.completion) }
            let s = enterScope()
            let param = NodeID(node(clause).a)
            if param != 0 {
                var leaves: [NodeID] = []
                patternLeaves(param, into: &leaves)
                for t in leaves {
                    let b = declared(t)
                    guard b >= 0 else { throw unsupported("catch parameter binding") }
                    declare(b, in: s)
                }
                try bindTarget(param, .initLocal)              // PARSE-18: a pattern destructures the exception
            } else {
                drop()
            }
            try stmt(NodeID(node(clause).b), completion: completion)
            leaveScope(s)
        } else {
            try stmt(block, completion: completion)
        }
        guard let f = fin else { bind(lEnd); return }
        fn.finallies.removeLast()
        tryEnd(finRegion)
        setCt(f, 0); goto_(f.entry)
        bind(lFinThrow)
        closeCaptured(since: n0)
        putLocal(f.cv)
        setCt(f, 1)
        bind(f.entry)
        var saved: Int32 = -1
        if global {
            saved = fn.newLocal()
            loadRaw(fn.completion); putLocal(saved)
            pushUndef(); putLocal(fn.completion)
        }
        try stmt(finallyBody, completion: completion)
        if global { loadRaw(saved); putLocal(fn.completion) }
        // Dispatch on the completion type.
        branchCt(f, 0, lEnd)
        let lRet = f.hasReturn ? newLabel() : -1
        if f.hasReturn { branchCt(f, 2, lRet) }
        let jl = f.jumps.map { _ in newLabel() }
        for (i, j) in f.jumps.enumerated() { branchCt(f, j.code, jl[i]) }
        takeCv(f)                                          // ct == 1: rethrow
        throwTop()
        if f.hasReturn { bind(lRet); takeCv(f); returnTop() }
        for (i, j) in f.jumps.enumerated() { bind(jl[i]); jumpOut(j.label, breakable: j.breakable, closeAbove: j.closeAbove) }
        bind(lEnd)
    }
}
