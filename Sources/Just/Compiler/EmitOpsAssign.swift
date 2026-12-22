// EmitOpsAssign.swift — PARSE-16: the assignment forms the PARSE-15 core left out — logical assignment
// (`&&= ||= ??=`), `**=`, and computed-index targets (`o[k] = v`, `o[k] op= v`, `o[k]++`). EmitExprCore.swift's
// `assignExpr` / `updateExpr` route these sub-cases here.
//
// A member / computed-index reference is evaluated ONCE into temp locals (`evalRef16`); `refGet16` reads it and
// `refStore16` writes it back. Plain `o[k] = v` needs no temp (obj, key, value pushed straight for `putByVal`).

nonisolated extension JustEmitter {

    /// A write target's parts, held in temp locals so the base (and computed key) are evaluated once.
    struct Ref16 { var base: Int32; var key: Int32; var atom: JustAtom; var computed: Bool }

    func evalRef16(_ target: NodeID) throws -> Ref16 {
        let tn = node(target)
        let base = fn.newLocal()
        try expr(NodeID(tn.a), value: true); putLocal(base)
        if tn.kind == .member || (tn.kind == .index && kind(NodeID(tn.b)) == .stringLit) {
            return Ref16(base: base, key: -1, atom: try propertyKey(target), computed: false)
        }
        let key = fn.newLocal()
        try expr(NodeID(tn.b), value: true); putLocal(key)
        return Ref16(base: base, key: key, atom: 0, computed: true)
    }

    func refGet16(_ r: Ref16) {
        loadLocSlot(r.base, borrowable: false)
        if r.computed { loadLocSlot(r.key, borrowable: false); op(.getByVal, pops: 2, pushes: 1) }
        else { getField(r.atom) }
    }

    /// Store TOS into the reference; with `keep`, the stored value stays on the stack.
    func refStore16(_ r: Ref16, keep: Bool) {
        if r.computed {
            let tV = fn.newLocal(); putLocal(tV)                        // save the value under the obj/key loads
            loadLocSlot(r.base, borrowable: false); loadLocSlot(r.key, borrowable: false); loadLocSlot(tV, borrowable: false)
            op(.putByVal, JustLOps(keep ? 1 : 0), pops: 3, pushes: keep ? 1 : 0)
        } else {
            loadLocSlot(r.base, borrowable: false)                   // [val obj]
            op(.swap, pops: 2, pushes: 2)                            // [obj val]
            if keep { op(.insert2, pops: 2, pushes: 3) }             // [val obj val]
            putField(r.atom)
        }
    }

    /// Combine TOS with the right-hand side `v` under binary operator `bo` (compound-assignment RHS).
    func emitArithRHS(_ bo: BinOp, _ v: NodeID) throws {
        if let a = JustEmitter.arCode(bo) {
            if a == .bor, isIntZero(v) { unop(.toInt32); return }
            if let d = doubleLiteralValue(v), let c = JustEmitter.constAr(a) {
                let b = d.bitPattern
                op(.arithConst, JustLOps(c, Int32(bitPattern: UInt32(truncatingIfNeeded: b)), Int32(bitPattern: UInt32(truncatingIfNeeded: b >> 32))), pops: 1, pushes: 1)
                return
            }
            try expr(v, value: true); binop(a)
        } else if bo == .pow {
            try expr(v, value: true); op(.powOp, pops: 2, pushes: 1)
        } else {
            throw unsupported("compound operator \(bo)")
        }
    }

    // MARK: Logical assignment (`&&= ||= ??=`)

    func logicalAssign16(_ n: ASTNode, value: Bool) throws {
        let target = NodeID(n.a), v = NodeID(n.b)
        let lg = (AssignOp(rawValue: n.op) ?? .assign).compoundLogicalOp!
        let keep = newLabel(), end = newLabel()
        switch node(target).kind {
        case .identifier:
            let r = try resolve(target)
            emitLoad(r, target)                                      // [cur]
            logicalKeep16(lg, to: keep)                              // keep: [cur]; fall through: []
            try expr(v, value: true, name: sc.atomOf(target))
            try emitStore(r, target, keep: true)                     // [new]
            goto_(end); bind(keep); bind(end)
        case .member where node(target).flags & NF.optional == 0,
             .index where node(target).flags & NF.optional == 0:
            let r = try evalRef16(target)
            refGet16(r)                                              // [cur]
            logicalKeep16(lg, to: keep)
            try expr(v, value: true)
            refStore16(r, keep: true)                                // [new]
            goto_(end); bind(keep); bind(end)
        default:
            throw unsupported("logical assignment target")
        }
        if !value { drop() }
    }

    /// With `[cur]` on top: jump to `keep` (leaving `[cur]`) when the operator short-circuits, else drop `cur` and
    /// continue (to evaluate and store the right-hand side).
    func logicalKeep16(_ lg: LogicalOp, to keep: Int) {
        switch lg {
        case .and: dup(); jump(.ifFalse, JustLOps(0), to: keep, operand: 0, pops: 1, uncond: false)
        case .or:  dup(); jump(.ifTrue,  JustLOps(0), to: keep, operand: 0, pops: 1, uncond: false)
        case .nullish:                                               // keep `cur` only when it is NOT nullish
            let assign = newLabel()
            dup(); pushUndef(); jump(.cmpBr, JustLOps(6 | 8, 0), to: assign, operand: 1, pops: 2, uncond: false)
            dup(); op(.pushNull, pushes: 1); jump(.cmpBr, JustLOps(6 | 8, 0), to: assign, operand: 1, pops: 2, uncond: false)
            goto_(keep)
            bind(assign)
        }
        drop()
    }

    // MARK: `**=`

    func powAssign16(_ n: ASTNode, value: Bool) throws {
        let target = NodeID(n.a), v = NodeID(n.b)
        switch node(target).kind {
        case .identifier:
            let r = try resolve(target)
            emitLoad(r, target); try expr(v, value: true); op(.powOp, pops: 2, pushes: 1)
            try emitStore(r, target, keep: value)
        case .member where node(target).flags & NF.optional == 0,
             .index where node(target).flags & NF.optional == 0:
            let r = try evalRef16(target)
            refGet16(r); try expr(v, value: true); op(.powOp, pops: 2, pushes: 1)
            refStore16(r, keep: value)
        default:
            throw unsupported("**= target")
        }
    }

    // MARK: Computed-index assignment / update

    func computedAssign16(_ n: ASTNode, value: Bool) throws {
        let target = NodeID(n.a), v = NodeID(n.b)
        let aop = AssignOp(rawValue: n.op) ?? .assign
        if aop == .assign {
            try expr(NodeID(node(target).a), value: true)            // [obj]
            try expr(NodeID(node(target).b), value: true)            // [obj key]
            try expr(v, value: true)                                 // [obj key val]
            op(.putByVal, JustLOps(value ? 1 : 0), pops: 3, pushes: value ? 1 : 0)
            return
        }
        let r = try evalRef16(target)
        refGet16(r)                                                  // [cur]
        try emitArithRHS(aop.compoundBinOp!, v)                      // [cur op v]
        refStore16(r, keep: value)
    }

    func computedUpdate16(_ n: ASTNode, value: Bool) throws {
        let uop = UpdateOp(rawValue: n.op) ?? .preInc
        let inc = uop == .preInc || uop == .postInc
        let prefix = uop == .preInc || uop == .preDec
        let r = try evalRef16(NodeID(n.a))
        refGet16(r)                                                  // [old]
        if value && !prefix {
            op(inc ? .postInc : .postDec, pops: 1, pushes: 2)         // [ToNumeric(old) new]
            refStore16(r, keep: false)                               // store n±1, leaves [n]
        } else {
            unop(inc ? .inc : .dec)                                  // [new]
            if value { dup() }
            refStore16(r, keep: false)                               // store top; leaves [new] if value
        }
    }
}
