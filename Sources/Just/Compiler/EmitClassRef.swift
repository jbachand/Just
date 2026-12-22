// EmitClassRef.swift — PARSE-19: private names (`o.#x`, `#x in o`), super property references and calls,
// `super(...)`, `new.target`, and a derived constructor's checked `this` (own code and arrows).

nonisolated extension JustEmitter {

    /// `super.x` / `super[k]` or `o.#x` (not optional).
    func isClassRef(_ t: NodeID) -> Bool {
        guard t != 0 else { return false }
        let n = node(t)
        guard n.kind == .member || n.kind == .index, n.flags & NF.optional == 0 else { return false }
        if kind(NodeID(n.a)) == .superExpr { return true }
        return n.kind == .member && kind(NodeID(n.b)) == .privateName
    }
    func isSuperRef(_ t: NodeID) -> Bool {
        let n = node(t)
        return (n.kind == .member || n.kind == .index) && kind(NodeID(n.a)) == .superExpr
    }

    /// The function owning this / super / new.target for the current one, and whether that is the current one.
    private func thisOwner() -> (g: Int32, direct: Bool) {
        guard fn.rec >= 0 else { return (-1, true) }
        let g = sc.fns[Int(fn.rec)].thisFn
        return (g, g == fn.rec)
    }
    private func hiddenCV(_ b: Int32) throws -> Int32 {
        if fn === evalFn, let seed = evalEnvMap[b] { return seed }
        let ci = b >= 0 ? sc.closureIndex(of: b, in: fn.rec) : -1
        guard ci >= 0 else { throw unsupported("super / this through a closure without its binding") }
        return ci
    }

    /// `this` of a derived constructor (own code or an arrow inside it): checked. false = not that case.
    func derivedThisRead(_ id: NodeID) throws -> Bool {
        let (g, direct) = thisOwner()
        if direct && fn.derivedThis >= 0 {
            clsOp(JustClassSub.thisGet, fn.derivedThis, pushes: 1)
            return true
        }
        guard sc.isDerivedThisOwner(g) else { return false }
        let w = sc.word(id)
        let ci = w & RW.closure != 0 ? Int32(w & RW.indexMask) - 1 : try hiddenCV(sc.fns[Int(g)].thisB)
        clsOp(JustClassSub.thisGet, -ci - 1, pushes: 1)
        return true
    }

    /// Push `this` for a super reference.
    private func superThis() throws {
        let (g, direct) = thisOwner()
        if try derivedThisRead(0) { return }
        if direct {
            pushThis()
        } else {
            op(.getVarRef, JustLOps(try hiddenCV(sc.fns[Int(g)].thisB)), pushes: 1)
        }
    }

    /// [this (raw key) base] for `super.x` / `super[k]`; returns (atom, computed).
    private func superRef(_ t: NodeID) throws -> (JustAtom, Bool) {
        let n = node(t)
        try superThis()
        var atom: JustAtom = 0
        let computed = n.kind == .index
        if computed { try expr(NodeID(n.b), value: true) } else { atom = sc.atomOf(NodeID(n.b)) }
        let (g, direct) = thisOwner()
        if direct {
            guard fn.homeCV >= 0 else { throw unsupported("super outside a class method") }
            op(.getVarRef, JustLOps(fn.homeCV), pushes: 1)
        } else {
            op(.getVarRef, JustLOps(try hiddenCV(sc.fns[Int(g)].homeB)), pushes: 1)
        }
        // GetSuperBase follows evaluation of the key expression and precedes ToPropertyKey or the RHS.
        clsOp(JustClassSub.superBase, pops: 1, pushes: 1)
        return (atom, computed)
    }

    /// A super reference is formed normally, then delete rejects it without coercing its key.
    func deleteSuperRef(_ t: NodeID, value: Bool) throws {
        let (_, computed) = try superRef(t)
        clsOp(JustClassSub.superDelete, pops: computed ? 3 : 2, pushes: 1)
        if !value { drop() }
    }

    /// Is the private name `p` (a reference) a method or accessor of its class (for the error text)?
    private func privateIsMethod(_ p: NodeID) -> Int32 {
        guard let r = try? resolveStatic(p) else { return 0 }
        let b: Int32
        switch r { case .local(let x): b = x; case .closure(_, let x): b = x; default: return 0 }
        return privateMethodBindings.contains(b) ? 1 : 0
    }

    func privateIsMethodFlag(_ p: NodeID) -> Int32 { privateIsMethod(p) }

    /// `super.m` / `super[k]` as a callee: [this func].
    func superMethodPush(_ t: NodeID) throws {
        try superThis()
        let (atom, computed) = try superRef(t)
        clsOp(JustClassSub.superGet, Int32(bitPattern: atom), computed ? 1 : (ic() + 1) << 1, pops: computed ? 3 : 2, pushes: 1)
    }

    func classRefRead(_ id: NodeID, value: Bool) throws {
        let n = node(id)
        if isSuperRef(id) {
            let (atom, computed) = try superRef(id)
            clsOp(JustClassSub.superGet, Int32(bitPattern: atom), computed ? 1 : (ic() + 1) << 1, pops: computed ? 3 : 2, pushes: 1)
        } else {
            try expr(NodeID(n.a), value: true)
            try loadPrivateName(NodeID(n.b))
            clsOp(JustClassSub.privGet, privateIsMethod(NodeID(n.b)), pops: 2, pushes: 1)
        }
        if !value { drop() }
    }

    /// Push the reference's parts and, with `keep`, its current value on top. Returns the store's pops (without value).
    private func refParts(_ t: NodeID, keep: Bool) throws -> (store: () -> Void, parts: Int) {
        let n = node(t)
        if isSuperRef(t) {
            let (atom, computed) = try superRef(t)
            let parts = computed ? 3 : 2
            if keep { clsOp(JustClassSub.superGetKeep, Int32(bitPattern: atom), computed ? 1 : 0, pops: parts, pushes: parts + 1) }
            return ({ self.clsOp(JustClassSub.superSet, Int32(bitPattern: atom), computed ? 1 : 0, pops: parts + 1, pushes: 1) }, parts)
        }
        try expr(NodeID(n.a), value: true)
        try loadPrivateName(NodeID(n.b))
        let m = privateIsMethod(NodeID(n.b))
        if keep { clsOp(JustClassSub.privGetKeep, m, pops: 2, pushes: 3) }
        return ({ self.clsOp(JustClassSub.privSet, m, pops: 3, pushes: 1) }, 2)
    }

    /// PARSE-23: a class reference as a destructuring / for-in/of target: push its parts (returns how many); the
    /// value is pushed above them, then `classRefFinish` stores it.
    func classRefPrep(_ t: NodeID) throws -> Int {
        let n = node(t)
        if isSuperRef(t) { return try superRef(t).1 ? 3 : 2 }
        try expr(NodeID(n.a), value: true)
        try loadPrivateName(NodeID(n.b))
        return 2
    }
    /// [parts v] -> [].
    func classRefFinish(_ t: NodeID, _ parts: Int) {
        let n = node(t)
        if isSuperRef(t) {
            let computed = n.kind == .index
            let atom: JustAtom = computed ? 0 : sc.atomOf(NodeID(n.b))
            clsOp(JustClassSub.superSet, Int32(bitPattern: atom), computed ? 1 : 0, pops: parts + 1, pushes: 1)
        } else {
            clsOp(JustClassSub.privSet, privateIsMethod(NodeID(n.b)), pops: 3, pushes: 1)
        }
        drop()
    }

    func classRefAssign(_ n: ASTNode, value: Bool) throws {
        let aop = AssignOp(rawValue: n.op) ?? .assign
        if let lg = aop.compoundLogicalOp {                          // PARSE-23: `super.x ||= v`, `this.#x ??= v`
            let (store, parts) = try refParts(NodeID(n.a), keep: true)   // [parts cur]
            let keep = newLabel(), end = newLabel()
            logicalKeep16(lg, to: keep)                              // keep: [parts cur]; fall through: [parts]
            try expr(NodeID(n.b), value: true)
            store()                                                  // [v]
            goto_(end)
            bind(keep)
            for _ in 0..<parts { op(.nip, pops: 2, pushes: 1) }      // [cur]
            bind(end)
            if !value { drop() }
            return
        }
        var ar: JOp? = nil
        let pow = aop.compoundBinOp == .pow                         // PARSE-23: `super.x **= v`, `this.#x **= v`
        if aop != .assign && !pow {
            guard let a = JustEmitter.arCode(aop.compoundBinOp ?? .pow) else { throw unsupported("compound assignment \(aop)") }
            ar = a
        }
        let (store, _) = try refParts(NodeID(n.a), keep: ar != nil || pow)
        try expr(NodeID(n.b), value: true)
        if let ar { binop(ar) }
        if pow { op(.powOp, pops: 2, pushes: 1) }
        store()
        if !value { drop() }
    }

    func classRefUpdate(_ n: ASTNode, value: Bool) throws {
        let uop = UpdateOp(rawValue: n.op) ?? .preInc
        let inc = uop == .preInc || uop == .postInc
        let prefix = uop == .preInc || uop == .preDec
        let (store, _) = try refParts(NodeID(n.a), keep: true)
        if value && !prefix {
            let old = fn.newLocal()
            op(inc ? .postInc : .postDec, pops: 1, pushes: 2)
            op(.swap, pops: 2, pushes: 2)
            putLocal(old)
            store()
            drop()
            loadLocSlot(old, borrowable: false)
        } else {
            unop(inc ? .inc : .dec)
            store()
            if !value { drop() }
        }
    }

    /// `super.m(args)` / `o.#m(args)`: a method call with the reference's base as `this`.
    func classRefCall(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        if n.flags & NF.optional != 0 { throw unsupported("optional call (PARSE-16)") }
        let t = NodeID(n.a), tn = node(t)
        if isSuperRef(t) {
            try superThis()
            let (atom, computed) = try superRef(t)
            clsOp(JustClassSub.superGet, Int32(bitPattern: atom), computed ? 1 : (ic() + 1) << 1, pops: computed ? 3 : 2, pushes: 1)
        } else {
            try expr(NodeID(tn.a), value: true)
            dup()
            try loadPrivateName(NodeID(tn.b))
            clsOp(JustClassSub.privGet, privateIsMethod(NodeID(tn.b)), pops: 2, pushes: 1)
        }
        let args = ast.listBC(id)
        if hasSpreadItem(args) {
            try emitSpreadArguments(args, method: true)
        } else {
            for a in ast.items(args) { try expr(a, value: true) }
            callOp(.callMethod, Int(args.count), extra: 2)
        }
        if !value { drop() }
    }

    /// `#x in o`.
    func privateInExpr(_ n: ASTNode, value: Bool) throws {
        try expr(NodeID(n.b), value: true)
        try loadPrivateName(NodeID(n.a))
        clsOp(JustClassSub.privIn, pops: 2, pushes: 1)
        if !value { drop() }
    }

    func newTargetExpr(_ id: NodeID, value: Bool) throws {
        let w = sc.word(id)
        if w & RW.closure != 0 { op(.getVarRef, JustLOps(Int32(w & RW.indexMask) - 1), pushes: 1) }
        else if fn === evalFn { op(.getVarRef, JustLOps(evalNTIndex), pushes: 1) }   // CORE-21: the caller's
        else { clsOp(JustClassSub.newTarget, pushes: 1) }
        if !value { drop() }
    }

    /// `super(...)` (the only class family node left for this dispatch arm); bare `super` / `#x` never get here.
    func classExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        guard n.kind == .superCall else { throw unsupported("\(n.kind) outside a reference") }
        let (g, direct) = thisOwner()
        let ref: Int32
        if direct && fn.derivedThis >= 0 {
            pat(JustPatSub.callee, pushes: 1)
            clsOp(JustClassSub.newTarget, pushes: 1)
            ref = fn.derivedThis
        } else {
            guard sc.isDerivedThisOwner(g) else { throw unsupported("super() outside a derived constructor") }
            let owner = sc.fns[Int(g)]
            op(.getVarRef, JustLOps(try hiddenCV(owner.activeB)), pushes: 1)
            let target = fn === evalFn ? evalNTIndex : try hiddenCV(owner.newTargetB)
            op(.getVarRef, JustLOps(target), pushes: 1)
            ref = -(try hiddenCV(owner.thisB)) - 1
        }
        clsOp(JustClassSub.superConstructor, pushes: 1)
        let args = ast.listBC(id)
        if hasSpreadItem(args) {
            try emitSpreadList(args)
            clsOp(JustClassSub.superCallArr, ref, pops: 4, pushes: 1)
        } else {
            for a in ast.items(args) { try expr(a, value: true) }
            clsOp(JustClassSub.superCall, Int32(args.count), ref, pops: Int(args.count) + 3, pushes: 1)
        }
        if !value { drop() }
    }
}

nonisolated extension JustEmitter {
    /// Assignment to an immutable binding: TypeError "Attempted to assign to readonly property."
    func throwReadOnlyStore(keep: Bool) {
        pat(JustPatSub.throwConst, pops: 1)
        if keep { pushUndef() }
    }
}
