// EmitOps.swift — PARSE-16: the operators the PARSE-15 core left to this package — `**`, `in`, `instanceof`,
// `typeof`, `delete` — computed element access `o[k]`, and optional chains `a?.b`, `a?.[k]`, `a?.()`. The
// assignment forms (logical assignment, compound / computed targets) are in EmitOpsAssign.swift.
//
// The PARSE-15 files (EmitExprCore.swift `binaryExpr` / `unaryExpr`, EmitCalls.swift `memberRead` / `callExpr`)
// route their formerly-`unsupported` sub-cases here; the literal / array / object / meta families are in
// EmitLiterals.swift. Everything resolves to the PARSE-16 VM ops in VM/Ops16.swift.

nonisolated extension JustEmitter {

    // MARK: `**` / `in` / `instanceof` (binaryExpr's `else`)

    func binaryOp16(_ n: ASTNode, _ o: BinOp, value: Bool, left: Bool = true) throws {
        if left, o == .pow || o == .in || o == .instanceof { try expr(NodeID(n.a), value: true) }
        switch o {
        case .pow:
            try expr(NodeID(n.b), value: true)
            op(.powOp, pops: 2, pushes: 1)
        case .in:
            try expr(NodeID(n.b), value: true)   // [key obj]
            op(.inOp, pops: 2, pushes: 1)
        case .instanceof:
            try expr(NodeID(n.b), value: true)   // [val target]
            let site = ic()                      // PERF-INSTANCEOF: two caches, @@hasInstance and `prototype`
            _ = ic()
            op(.instOf, JustLOps(site), pops: 2, pushes: 1)
        default:
            throw unsupported("operator \(o)")
        }
        if !value { drop() }
    }

    // MARK: typeof / delete (unaryExpr)

    func typeofExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        let x = NodeID(n.a)
        // `typeof <global>` (declared or not) must not throw ReferenceError: a non-throwing global read + typeof.
        if kind(x) == .identifier {
            let r = try resolve(x)
            if case .dynamic(let a, let tmp, _, let fb) = r {                // CORE-21: object environment first
                let ls = dynamicBranch(tmp)
                loadLocSlot(tmp, borrowable: false)
                evalOp(JustEvalSub.get, Int32(bitPattern: a), pops: 1, pushes: 1)
                op(.typeofOp, pops: 1, pushes: 1)
                let le = newLabel(); goto_(le)
                bind(ls)
                if case .global(let ga, _) = fb { op(.typeofVar, JustLOps(Int32(bitPattern: ga), ic()), pushes: 1) }
                else { emitLoad(fb, x); op(.typeofOp, pops: 1, pushes: 1) }
                bind(le)
                if !value { drop() }
                return
            }
            if case .global(let a, _) = r {
                if value { op(.typeofVar, JustLOps(Int32(bitPattern: a), ic()), pushes: 1) }
                return
            }
            emitLoad(r, x)                                           // a local / arg / closure (TDZ check applies)
            op(.typeofOp, pops: 1, pushes: 1)
            if !value { drop() }
            return
        }
        try expr(x, value: true)
        op(.typeofOp, pops: 1, pushes: 1)
        if !value { drop() }
    }

    func deleteExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        let x = NodeID(n.a)
        if isSuperRef(x) { try deleteSuperRef(x, value: value); return }
        let xn = node(x)
        switch xn.kind {
        case .member where xn.flags & NF.optional == 0:
            if kind(NodeID(xn.b)) != .identifier { throw unsupported("delete of a private member (PARSE-19)") }
            try expr(NodeID(xn.a), value: true)
            op(.delField, JustLOps(Int32(bitPattern: sc.atomOf(NodeID(xn.b)))), pops: 1, pushes: 1)
        case .index where xn.flags & NF.optional == 0:
            if kind(NodeID(xn.b)) == .stringLit {
                try expr(NodeID(xn.a), value: true)
                op(.delField, JustLOps(Int32(bitPattern: try stringLiteralAtom(NodeID(xn.b)))), pops: 1, pushes: 1)
            } else {
                try expr(NodeID(xn.a), value: true); try expr(NodeID(xn.b), value: true)
                op(.delByVal, pops: 2, pushes: 1)
            }
        case .identifier:
            // `delete x`: a binding is not deletable (false); a global property delegates to the VM.
            let r = try resolve(x)
            if case .dynamic(let a, let tmp, _, let fb) = r {                // CORE-21: DeleteBinding on the object
                let ls = dynamicBranch(tmp)
                loadLocSlot(tmp, borrowable: false)
                evalOp(JustEvalSub.del, Int32(bitPattern: a), pops: 1, pushes: 1)
                let le = newLabel(); goto_(le)
                bind(ls)
                if case .global(let ga, _) = fb { op(.delVar, JustLOps(Int32(bitPattern: ga)), pushes: 1) }
                else { op(.pushFalse, pushes: 1) }
                bind(le)
            } else if case .global(let a, _) = r { op(.delVar, JustLOps(Int32(bitPattern: a)), pushes: 1) }
            else { op(.pushFalse, pushes: 1) }
        case .optionalChain:                                        // PARSE-23: `delete a?.b` (true when it short-circuits)
            let last = NodeID(node(x).a), ln = node(last)
            guard ln.kind == .member || ln.kind == .index, kind(NodeID(ln.a)) != .superExpr,
                  !(ln.kind == .member && kind(NodeID(ln.b)) == .privateName) else {
                try expr(x, value: false)
                if value { op(.pushTrue, pushes: 1) }
                return
            }
            let shortL = newLabel(), endL = newLabel()
            try chainLink(NodeID(ln.a), shortTo: shortL)
            if ln.flags & NF.optional != 0 { shortIfNullish(to: shortL) }
            if ln.kind == .member || kind(NodeID(ln.b)) == .stringLit {
                op(.delField, JustLOps(Int32(bitPattern: try propertyKey(last))), pops: 1, pushes: 1)
            } else {
                try expr(NodeID(ln.b), value: true)
                op(.delByVal, pops: 2, pushes: 1)
            }
            goto_(endL)
            bind(shortL)
            drop(); op(.pushTrue, pushes: 1)
            bind(endL)
        default:
            try expr(x, value: false)
            if value { op(.pushTrue, pushes: 1) }
            return
        }
        if !value { drop() }
    }

    // MARK: Computed element read `o[k]` (memberRead's computed case)

    func elementRead(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        try expr(NodeID(n.a), value: true)
        try expr(NodeID(n.b), value: true)
        op(.getByVal, pops: 2, pushes: 1)
        if !value { drop() }
    }

    // MARK: Optional chains

    /// `a?.b.c` etc. (ESTree ChainExpression): one short-circuit boundary. The chain flows a single value; at each
    /// optional link, if the current base is null/undefined the whole chain short-circuits to `undefined`.
    func optionalChainExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        let shortL = newLabel(), endL = newLabel()
        try chainLink(NodeID(n.a), shortTo: shortL)                 // leaves the value
        goto_(endL)
        bind(shortL)                                                // reached with the nullish base on the stack
        drop()
        pushUndef()
        bind(endL)
        if !value { drop() }
    }

    /// Emit one link of an optional chain, leaving its value on the stack. `shortTo` is the chain's short-circuit
    /// label (reached with the current base — a single value — on top).
    private func chainLink(_ e: NodeID, shortTo s: Int) throws {
        try checkStack()                                           // FIX-DEEPNEST
        let n = node(e)
        switch n.kind {
        case .member where kind(NodeID(n.a)) == .superExpr, .index where kind(NodeID(n.a)) == .superExpr:
            try expr(e, value: true)                                // PARSE-23: `super.x?.y` (a chain root)
        case .member, .index:
            try chainLink(NodeID(n.a), shortTo: s)                  // [base]
            let prevSite = siteEnter(e)                             // PARSE-24: this link's ops carry its span
            defer { fn.pos.siteNode = prevSite }
            if n.flags & NF.optional != 0 { shortIfNullish(to: s) }
            if n.kind == .member {
                if kind(NodeID(n.b)) == .privateName {              // PARSE-23: `o?.#x`, `o?.a.#x`
                    try loadPrivateName(NodeID(n.b))
                    clsOp(JustClassSub.privGet, privateIsMethodFlag(NodeID(n.b)), pops: 2, pushes: 1)
                } else {
                    getField(sc.atomOf(NodeID(n.b)))
                }
            } else if kind(NodeID(n.b)) == .stringLit {
                getField(try stringLiteralAtom(NodeID(n.b)))
            } else {
                try expr(NodeID(n.b), value: true); op(.getByVal, pops: 2, pushes: 1)
            }
        case .call:
            try chainCall(e, n, shortTo: s)
        default:
            try expr(e, value: true)                                // the chain root (a non-optional base)
        }
    }

    private func chainCall(_ e: NodeID, _ n: ASTNode, shortTo s: Int) throws {
        try checkStack()                                           // FIX-DEEPNEST
        let callee = NodeID(n.a)
        let args = ast.listBC(e)
        let cn = node(callee)
        var method = false
        switch cn.kind {
        case .member where kind(NodeID(cn.a)) == .superExpr, .index where kind(NodeID(cn.a)) == .superExpr:
            try superMethodPush(callee)                             // PARSE-23: `super.m?.()` -> [this func]
            method = true
        case .member, .index:
            try chainLink(NodeID(cn.a), shortTo: s)                 // [recv]
            if cn.flags & NF.optional != 0 { shortIfNullish(to: s) }
            let prevSite = siteEnter(e)                             // PARSE-24: the fetch carries the callee's span
            if cn.kind == .member && kind(NodeID(cn.b)) == .privateName {      // PARSE-23: `o.#m?.()`, `o?.#m()`
                dup(); try loadPrivateName(NodeID(cn.b))
                clsOp(JustClassSub.privGet, privateIsMethodFlag(NodeID(cn.b)), pops: 2, pushes: 1)
            } else if cn.kind == .member || kind(NodeID(cn.b)) == .stringLit {
                getField2(try propertyKey(callee))                  // [recv func]
            } else {                                                // PARSE-23: `o[k]?.()`, `o?.[k]()` keep `this`
                dup(); try expr(NodeID(cn.b), value: true); op(.getByVal, pops: 2, pushes: 1)
            }
            fn.pos.siteNode = prevSite
            method = true
        default:
            try chainLink(callee, shortTo: s)                       // [func]
        }
        let prevSite = siteEnter(e)
        defer { fn.pos.siteNode = prevSite }
        if n.flags & NF.optional != 0 {                             // `f?.()`
            if method { shortMethodIfNullish(to: s) } else { shortIfNullish(to: s) }
        }
        if hasSpreadArgs(args) {                                    // PARSE-23
            try emitSpreadArguments(args, method: method)
            return
        }
        for a in ast.items(args) { try expr(a, value: true) }
        callOp(method ? .callMethod : .call, Int(args.count), extra: method ? 2 : 1)
    }

    /// With `[recv func]` on top: when func is null or undefined drop recv and jump to `s` with `[func]` (the chain's
    /// short-circuit path takes one value); else continue with `[recv func]`.
    private func shortMethodIfNullish(to s: Int) {
        let isNullish = newLabel(), cont = newLabel()
        dup(); pushUndef()
        jump(.cmpBr, JustLOps(6 | 8, 0), to: isNullish, operand: 1, pops: 2, uncond: false)
        dup(); op(.pushNull, pushes: 1)
        jump(.cmpBr, JustLOps(6 | 8, 0), to: isNullish, operand: 1, pops: 2, uncond: false)
        goto_(cont)
        bind(isNullish)
        op(.nip, pops: 2, pushes: 1)
        goto_(s)
        bind(cont)
    }

    /// With `[base]` on top: jump to `s` (leaving `[base]`) when base is null or undefined, else continue with `[base]`.
    private func shortIfNullish(to s: Int) {
        dup(); pushUndef()
        jump(.cmpBr, JustLOps(6 | 8, 0), to: s, operand: 1, pops: 2, uncond: false)
        dup(); op(.pushNull, pushes: 1)
        jump(.cmpBr, JustLOps(6 | 8, 0), to: s, operand: 1, pops: 2, uncond: false)
    }

    func hasSpreadArgs(_ args: ASTList) -> Bool {
        for a in ast.items(args) where kind(a) == .spread { return true }
        return false
    }
}
