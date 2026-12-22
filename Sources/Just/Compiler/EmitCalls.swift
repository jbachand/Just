// EmitCalls.swift — PARSE-15: calls, `new`, member reads and `this`. Method calls keep the receiver on the stack
// (`getField2` leaves [recv func]); a plain call pushes callee then args; `new` dups the callee as new.target.
// Spread and optional calls are refused (PARSE-16/18). `this` in an arrow is the enclosing function's hidden binding,
// read through a closure variable (PARSE-11 wrote the word).

nonisolated extension JustEmitter {

    func emitThis(_ id: NodeID) throws {
        if try derivedThisRead(id) { return }                      // PARSE-19: a derived constructor's checked `this`
        let w = sc.word(id)
        if w & RW.closure != 0 {                                   // an arrow: the owner's hidden `this` captured
            op(.getVarRef, JustLOps(Int32(w & RW.indexMask) - 1), pushes: 1)
        } else {
            pushThis()
        }
    }

    func memberRead(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        if try emitElidedArgumentsRead(n, value: value) { return }
        if n.flags & NF.optional != 0 { throw unsupported("optional chaining (PARSE-16)") }
        if kind(NodeID(n.a)) == .superExpr { throw unsupported("super (PARSE-19)") }
        if n.kind == .index, kind(NodeID(n.b)) != .stringLit {       // PARSE-16: computed element read `o[k]`
            try elementRead(id, n, value: value); return
        }
        let key = try propertyKey(id)
        try expr(NodeID(n.a), value: true)
        getField(key)
        if !value { drop() }
    }

    private func hasSpread(_ args: ASTList) -> Bool {
        for a in ast.items(args) where kind(a) == .spread { return true }
        return false
    }

    func callExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        if n.flags & NF.optional != 0 { throw unsupported("optional call (PARSE-16)") }
        let callee = NodeID(n.a)
        let args = ast.listBC(id)
        if hasSpread(args) { throw unsupported("spread argument (PARSE-18)") }
        if sc.siteBindings[id] != nil { try directEvalCall(id, n, value: value); return }   // CORE-21
        let cn = node(callee)
        if cn.kind == .identifier && mayBeDynamic(callee) {                  // CORE-21: a with object is `this`
            let r = try resolve(callee, callee: true)
            if case .dynamic(_, _, let tt, _) = r {
                loadLocSlot(tt, borrowable: false)
                emitLoad(r, callee)
                for a in ast.items(args) { try expr(a, value: true) }
                callOp(.callMethod, Int(args.count), extra: 2)
                if !value { drop() }
                return
            }
            emitLoad(r, callee)
            for a in ast.items(args) { try expr(a, value: true) }
            callOp(.call, Int(args.count), extra: 1)
            if !value { drop() }
            return
        }
        switch cn.kind {
        case .member where cn.flags & NF.optional == 0 && kind(NodeID(cn.a)) != .superExpr,
             .index where cn.flags & NF.optional == 0 && kind(NodeID(cn.b)) == .stringLit && kind(NodeID(cn.a)) != .superExpr:
            let key = try propertyKey(callee)
            try expr(NodeID(cn.a), value: true)
            getField2(key)
            for a in ast.items(args) { try expr(a, value: true) }
            callOp(.callMethod, Int(args.count), extra: 2)
        case .index where cn.flags & NF.optional == 0 && kind(NodeID(cn.b)) != .stringLit && kind(NodeID(cn.a)) != .superExpr:
            try expr(NodeID(cn.a), value: true)                      // PARSE-16: computed method call `o[k](…)`
            try expr(NodeID(cn.b), value: true)
            op(.getByVal2, pops: 2, pushes: 2)                       // [obj func]
            for a in ast.items(args) { try expr(a, value: true) }
            callOp(.callMethod, Int(args.count), extra: 2)
        case .superExpr:
            throw unsupported("super call (PARSE-19)")
        default:
            try expr(callee, value: true)
            for a in ast.items(args) { try expr(a, value: true) }
            callOp(.call, Int(args.count), extra: 1)
        }
        if !value { drop() }
    }

    /// PARSE-24: the callee of `new`. JSC quotes a failing access of its unparenthesized member / tagged-template
    /// chain from the `new` ("(evaluating 'new o.a.b')"): the chain's nodes are marked while it is emitted.
    func newCallee(_ id: NodeID, _ callee: NodeID) throws {
        let saved = (fn.pos.newChain, fn.pos.newStart)
        var chain: [NodeID] = []
        var c = callee
        while c != 0, node(c).flags & NF.parenthesized == 0 {
            let k = kind(c)
            guard k == .member || k == .index || k == .taggedTemplate else { break }
            chain.append(c); c = NodeID(node(c).a)
        }
        fn.pos.newChain = chain; fn.pos.newStart = node(id).start
        defer { (fn.pos.newChain, fn.pos.newStart) = saved }
        try expr(callee, value: true)
    }

    func newExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        let args = ast.listBC(id)
        if hasSpread(args) { throw unsupported("spread argument (PARSE-18)") }
        try newCallee(id, NodeID(n.a))
        dup()                                                      // new.target
        for a in ast.items(args) { try expr(a, value: true) }
        callOp(.callCtor, Int(args.count), extra: 2)
        if !value { drop() }
    }
}
