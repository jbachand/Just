// EmitSuspendCore.swift — PARSE-15 + PARSE-20: yield / await / yield* (CORE-20 park / resume) in generators, async
// functions, async generators and module code with top-level await. for-await is EmitSuspendForAwait.swift.
//
//   yield e        e; yield_; resumeGen L; <return path>; L:          (the received value on TOS at L)
//   await e        e; AWAIT                                           AWAIT = await_ p (async function / module) or
//                                                                     asyncOp agAwait (async generator); resumeGen L;
//                                                                     <return path>; L:
//   yield* e       e; yieldStarInit; undefined; yieldStar L; <return path>; L:
// resumeGen: next → L; throw → thrown at that word; return → the return path (drop operands, return through finallies).
//
// Async generators (ES 27.6; runtime VM/SuspendAsync.swift). No result promise: the prologue is `asyncOp agStart`
// (park at once, the object returned), a run of the body ends by `ret` / a throw and the runtime settles the head
// request. The body's suspensions:
//   yield e        e; AWAIT; asyncOp agYield; resumeGen L; [return path: AWAIT; return]; L:
//                  (AsyncGeneratorYield(? Await(e)); a `return` resumption awaits its value, then returns)
//   return e       e; AWAIT; return                (ReturnStatement: Await in an async generator)
//   yield* e       e; ysInit; undefined; m = next
//                  T: ysCall m; AWAIT; ysAfter m; m == 2 → Y; m == 1 → R; nip nip; goto D
//                  R: nip nip; <return path>      Y: agYield; ysMode m → T      D:

nonisolated extension JustEmitter {

    func suspendExpr(_ id: NodeID, _ n: ASTNode) throws {
        if n.kind == .awaitExpr {
            guard fn.isAsync || fn.isAsyncGenerator else { throw unsupported("await outside an async function") }
            try expr(NodeID(n.a), value: true)
            awaitTop()
            return
        }
        // yieldExpr
        guard fn.isGenerator else { throw unsupported("yield outside a generator") }
        let arg = NodeID(n.a)
        if fn.isAsyncGenerator {
            if n.flags & NF.delegate != 0 { try asyncYieldStar(arg); return }
            if arg != 0 { try expr(arg, value: true) } else { pushUndef() }
            awaitTop()
            asyncOp(JustAsyncSub.agYield, pops: 1, pushes: 1)
            guard fn.reachable else { return }
            let l = newLabel()
            jump(.resumeGen, JustLOps(0), to: l, operand: 0, pops: 0, uncond: false)
            awaitTop()                                             // AsyncGeneratorUnwrapYieldResumption
            genReturnPath()
            bind(l)
            return
        }
        if n.flags & NF.delegate != 0 {
            try expr(arg, value: true)                             // yield*
            op(.yieldStarInit, pops: 1, pushes: 2)
            pushUndef()
            let lDone = newLabel()
            guard fn.reachable else { return }
            var l = LInsn(op: .yieldStar, operands: JustLOps(0), pops: 3, pushes: 1)
            l.targetPC = lDone; l.targetOperand = 0
            fn.labelDepth[lDone] = fn.depth - 2
            emit(l)
            genReturnPath()
            bind(lDone)
            return
        }
        if arg != 0 { try expr(arg, value: true) } else { pushUndef() }  // `yield` with no argument yields undefined
        op(.yield_, pops: 1, pushes: 1)
        resumePoint()
    }

    /// Await(TOS): the awaited value replaces it (a rejection throws here).
    func awaitTop() {
        if fn.isAsyncGenerator { asyncOp(JustAsyncSub.agAwait, pops: 1, pushes: 1) }
        else { op(.await_, JustLOps(fn.promiseLoc), pops: 1, pushes: 1) }
        // An await is resumed with next or throw only (never `return`): no return path, the fallthrough is the label.
        // (Plain async functions keep CORE-20's dead return path: the prototype's shape, byte-identical in EmitTests;
        // under a for-await it would close the async iterator, i.e. await again: not emitted there.)
        if fn.isAsync && !fn.breakables.contains(where: { $0.asyncIter }) { resumePoint(); return }
        guard fn.reachable else { return }
        let l = newLabel()
        jump(.resumeGen, JustLOps(0), to: l, operand: 0, pops: 0, uncond: false)
        bind(l)
    }

    /// `return e` in an async generator: Await(e), then return (through finallies / iterator closes).
    func asyncGeneratorReturn(_ e: NodeID) throws {
        if e != 0 { try expr(e, value: true); awaitTop() } else { pushUndef() }
        returnTop()
    }

    // MARK: asyncOp emission

    /// One `asyncOp sub a 0` (no jump). `writes`: the local the runtime stores into (so the passes see the write).
    func asyncOp(_ sub: Int32, _ a: Int32 = 0, pops: Int = 0, pushes: Int = 0, writes: Int32 = -1) {
        var l = LInsn(op: .asyncOp, operands: JustLOps(sub, a, 0), pops: pops, pushes: pushes)
        if writes >= 0 { l.writeKind = 1; l.writeIndex = Int(writes) }
        emit(l)
    }
    /// An `asyncOp sub a target` that may jump to `label`, where the depth is `targetDepth`.
    func asyncJump(_ sub: Int32, _ a: Int32, to label: Int, pops: Int, pushes: Int, targetDepth: Int,
                   uncond: Bool = false, writes: Int32 = -1) {
        guard fn.reachable else { return }
        var l = LInsn(op: .asyncOp, operands: JustLOps(sub, a, 0), pops: pops, pushes: pushes)
        l.targetPC = label; l.targetOperand = 2; l.endsBlock = uncond
        if writes >= 0 { l.writeKind = 1; l.writeIndex = Int(writes) }
        fn.labelDepth[label] = targetDepth
        emit(l)
    }

    // MARK: yield* in an async generator

    private func asyncYieldStar(_ arg: NodeID) throws {
        try expr(arg, value: true)
        asyncOp(JustAsyncSub.ysInit, pops: 1, pushes: 2)
        pushUndef()
        let m = fn.newLocal()
        pushInt(Int32(JustResumeMode.next)); putLocal(m)
        guard fn.reachable else { return }
        let lTop = newLabel(), lYield = newLabel(), lRet = newLabel(), lDone = newLabel()
        bind(lTop)
        asyncOp(JustAsyncSub.ysCall, m, pops: 3, pushes: 3, writes: m)
        awaitTop()
        asyncOp(JustAsyncSub.ysAfter, m, pops: 3, pushes: 3, writes: m)
        branchOnLocal(m, 2, lYield)
        branchOnLocal(m, 1, lRet)
        op(.nip, pops: 2, pushes: 1); op(.nip, pops: 2, pushes: 1)
        goto_(lDone)
        bind(lRet)                                                 // a return completion with the inner value
        op(.nip, pops: 2, pushes: 1); op(.nip, pops: 2, pushes: 1)
        genReturnPath()
        bind(lYield)                                               // AsyncGeneratorYield(IteratorValue(innerResult))
        asyncOp(JustAsyncSub.agYield, pops: 1, pushes: 1)
        asyncJump(JustAsyncSub.ysMode, m, to: lTop, pops: 0, pushes: 0, targetDepth: fn.depth, uncond: true, writes: m)
        bind(lDone)
    }

    private func branchOnLocal(_ slot: Int32, _ k: Int32, _ label: Int) {
        loadRaw(slot); pushInt(k)
        jump(.cmpBr, JustLOps(6 | 8, 0), to: label, operand: 1, pops: 2, uncond: false)
    }

    // MARK: Resume points

    private func resumePoint() {
        guard fn.reachable else { return }                         // dead code: nothing to resume (and no label to revive)
        let l = newLabel()
        jump(.resumeGen, JustLOps(0), to: l, operand: 0, pops: 0, uncond: false)
        genReturnPath()
        bind(l)
    }
    /// A return completion at a resume point: the value on TOS, the enclosing expression's operands under it.
    func genReturnPath() {
        if fn.finallies.isEmpty {
            var d = fn.depth - 1
            while d > 0 { op(.nip, pops: 2, pushes: 1); d -= 1 }
        }
        returnTop()
    }
}
