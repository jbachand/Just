// EmitSuspendForAwait.swift — PARSE-20: `for await (x of e)` (ES 14.7.5.6 ForIn/OfHeadEvaluation + ForIn/OfBodyEvaluation
// with iteratorKind async) and AsyncIteratorClose, in async functions, async generators and module code.
//
//   e; asyncOp iterStart s                          s, s+1 = hidden locals: the iterator and its `next`
//   T: asyncOp iterNext s; AWAIT; asyncOp iterStep s D     (result not an object: TypeError; done: goto D)
//      tryBegin → H (depth without the value)
//      <bind the value to the target>; body
//   C: tryEnd; goto T
//   H: [exc] close captures; AsyncIteratorClose(throw): closeQuiet s K; AWAIT (errors ignored); K: throw exc
//   D: drop
// break / return / continue to an outer loop: `closeIterators` → `asyncIteratorClose` = closeCall s K; AWAIT;
// closeCheck; K: (the runtime takes the iterator out of its local first, so a close that throws is not retried by H).
// Errors of next(), of the await and of the result's done/value getters do not close the iterator (outside H).

nonisolated extension JustEmitter {

    func forAwaitStmt(_ id: NodeID, _ n: ASTNode, labels: [Int32], completion: Bool) throws {
        guard fn.isAsync || fn.isAsyncGenerator else { throw unsupported("for await outside an async function") }
        let outer = fn.scope
        let left = NodeID(n.a), right = NodeID(n.b), body = NodeID(n.c)
        var declIdent: NodeID = 0, lexical = false
        if kind(left) == .varDecl {
            let decls = ast.items(ast.listAB(left))
            guard decls.count == 1, node(decls[0]).b == 0 else { throw unsupported("for-await declaration") }
            guard node(left).op <= VarKind.const.rawValue else { throw unsupported("await using declaration") }
            declIdent = NodeID(node(decls[0]).a)
            lexical = node(left).op != VarKind.var.rawValue
        } else {
            switch kind(left) {
            case .identifier: break
            case .member where node(left).flags & NF.optional == 0 && kind(NodeID(node(left).b)) == .identifier: break
            case .index where node(left).flags & NF.optional == 0 && kind(NodeID(node(left).b)) == .stringLit: break
            case .arrayPattern, .objectPattern: break
            default: throw unsupported("for-await target")
            }
        }
        let n0 = fn.bindings.count
        var loopScope: EScope? = nil
        var binding: Int32 = -1
        if lexical {
            let s = enterScope()
            loopScope = s
            if isPatternNode(declIdent) {
                var leaves: [NodeID] = []
                patternLeaves(declIdent, into: &leaves)
                for t in leaves { let b = declared(t); if b >= 0 { declare(b, in: s) } }
            } else {
                binding = declared(declIdent)
                guard binding >= 0 else { throw unsupported("for-await binding") }
                declare(binding, in: s)
            }
            initTDZ(s)
        }
        loopCompletion(completion)
        try expr(right, value: true)
        let s = fn.newLocal()
        _ = fn.newLocal()                                          // s + 1
        asyncOp(JustAsyncSub.iterStart, s, pops: 1, writes: s)
        if let loopScope { closeScope(loopScope) }
        let lTop = newLabel(), lDone = newLabel(), lCont = newLabel(), lBreak = newLabel(), lThrow = newLabel()
        bind(lTop)
        asyncOp(JustAsyncSub.iterNext, s, pushes: 1)
        awaitTop()
        asyncJump(JustAsyncSub.iterStep, s, to: lDone, pops: 1, pushes: 1, targetDepth: fn.depth, writes: s)
        // The region covers the binding and the body; its depth leaves the value out (a throw frees it).
        let region = fn.regionSeq; fn.regionSeq += 1
        let rd = fn.reachable ? fn.depth - 1 : 0
        fn.labelDepth[lThrow] = rd + 1
        pseudo(.tryBegin, JustLOps(region, Int32(rd)), target: lThrow)
        if binding >= 0 {
            emitInit(binding)
        } else if isPatternNode(declIdent) {
            try bindTarget(declIdent, lexical ? .lexDecl : .varDecl)
        } else if isPatternNode(left) {
            try bindTarget(left, .assign)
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
            putField(key)
        }
        fn.breakables.append(EBreakable(labels: labels, breakLabel: lBreak, continueLabel: lCont, outerScope: outer,
                                        loopScope: loopScope, isLoop: true, iterSlot: s, asyncIter: true))
        try branchStmt(body, completion: completion)
        fn.breakables.removeLast()
        bind(lCont)
        if let loopScope { closeScope(loopScope) }
        tryEnd(region)
        goto_(lTop)
        // A throw out of the binding or the body: AsyncIteratorClose(iterator, throw completion), then rethrow.
        bind(lThrow)
        closeCaptured(since: n0)
        asyncIteratorCloseQuiet(s)
        throwTop()
        bind(lDone)
        drop()
        if let loopScope { leaveScope(loopScope) }
        bind(lBreak)
    }

    /// AsyncIteratorClose(iterator, normal completion) for the for-await loop with state locals `s` (break / return /
    /// continue out of it): `return()` awaited, its result must be an object.
    func asyncIteratorClose(_ s: Int32) {
        guard fn.reachable else { return }
        let lSkip = newLabel()
        asyncJump(JustAsyncSub.closeCall, s, to: lSkip, pops: 0, pushes: 1, targetDepth: fn.depth, writes: s)
        awaitTop()
        asyncOp(JustAsyncSub.closeCheck, s, pops: 1)
        bind(lSkip)
    }

    /// AsyncIteratorClose(iterator, throw completion), the exception on TOS stays: `return()` called and awaited, every
    /// error of it ignored.
    private func asyncIteratorCloseQuiet(_ s: Int32) {
        guard fn.reachable else { return }
        let lSkip = newLabel(), lIgnore = newLabel(), lEnd = newLabel()
        let r = tryBegin(handler: lIgnore)                         // a rejected await of return()'s result
        asyncJump(JustAsyncSub.closeQuiet, s, to: lSkip, pops: 0, pushes: 1, targetDepth: fn.depth, writes: s)
        awaitTop()
        drop()
        bind(lSkip)
        tryEnd(r)
        goto_(lEnd)
        bind(lIgnore)
        drop()
        bind(lEnd)
    }
}
