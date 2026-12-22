// EmitExprCore.swift — PARSE-15: the expression forms the prototype compiled (identifiers, arithmetic / bitwise /
// compare / logical operators, conditions, `?:`, assignment and compound assignment, `++`/`--`, object literals with
// identifier / shorthand members). PARSE-16 (EmitExpr.swift) takes operators / assignment / literals over and extends
// them. Conditions become compare-and-branch (`cmpBr`), `x | <int 0>` folds to `toInt32`, `x op <double literal>` to
// `arithConst`; statement forms leave no value.

nonisolated extension JustEmitter {

    // MARK: Literals and identifiers

    /// `undefined` is a global identifier in the new front end (no undefinedLit node).
    func isUndefinedLiteral(_ id: NodeID) -> Bool { false }
    /// The prototype's `.intLit(0)`: a numberLit that is an Int32 equal to 0.
    func isIntZero(_ id: NodeID) -> Bool { kind(id) == .numberLit && node(id).flags & NF.int32 != 0 && ast.number(id) == 0 }
    /// The prototype's `.numberLit(d)` case (a genuine double, not an Int32): the value, else nil.
    func doubleLiteralValue(_ id: NodeID) -> Double? {
        guard kind(id) == .numberLit, node(id).flags & NF.int32 == 0 else { return nil }
        return ast.number(id)
    }

    func identifierExpr(_ id: NodeID, value: Bool) throws {
        let r = try resolve(id)
        // The prototype parser makes `undefined` a literal (`pushUndef`); match it for the unshadowed global so the
        // bytecode is the prototype's. Shadowed (`let undefined = …`, a parameter) it is a normal binding.
        if case .global(let a, let b) = r, a == undefinedAtom, b < 0 {
            if value { pushUndef() }
            return
        }
        if !value {
            switch r {
            case .dynamic, .global: break  // A getter may run or resolving the name may throw.
            case .local(let b) where needsCheck(id, b): break
            case .closure(_, let b) where needsClosureCheck(id, b): break
            default: return
            }
        }
        emitLoad(r, id)
        if !value { drop() }
    }

    // MARK: Operators

    static func arCode(_ o: BinOp) -> JOp? {
        switch o {
        case .add: return .add; case .sub: return .sub; case .mul: return .mul; case .div: return .div; case .mod: return .mod
        case .bitAnd: return .band; case .bitOr: return .bor; case .bitXor: return .bxor
        case .shl: return .shl; case .sar: return .sar; case .shr: return .shr
        default: return nil
        }
    }
    static func cmpOp(_ o: BinOp) -> JOp? {
        switch o {
        case .lt: return .lt; case .le: return .lte; case .gt: return .gt; case .ge: return .gte
        case .eq: return .eq; case .neq: return .neq; case .strictEq: return .seq; case .strictNeq: return .sneq
        default: return nil
        }
    }
    static func constAr(_ o: JOp) -> Int32? {
        switch o { case .add: return 0; case .sub: return 1; case .mul: return 2; case .band: return 3; case .bor: return 4; case .bxor: return 5; default: return nil }
    }

    func unaryExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        let x = NodeID(n.a)
        switch UnOp(rawValue: n.op) ?? .void {
        case .neg:
            if let d = asNumericLiteral(x) { if value { pushNumber(-d) }; return }
            try expr(x, value: true); unop(.neg)
        case .plus: try expr(x, value: true); unop(.plus)
        case .not: try expr(x, value: true); unop(.lnot)              // logical `!`
        case .bitNot: try expr(x, value: true); unop(.not)           // bitwise `~`
        case .void:
            try expr(x, value: false)
            if value { pushUndef() }
            return
        case .typeof: try typeofExpr(id, n, value: value); return
        case .delete: try deleteExpr(id, n, value: value); return
        }
        if !value { drop() }
    }
    /// A numeric literal's value (int or double), for `-literal` folding.
    private func asNumericLiteral(_ id: NodeID) -> Double? { kind(id) == .numberLit ? ast.number(id) : nil }

    /// FIX-DEEPNEST: a left-nested chain (`1+1+…`, `"a"+"b"+…`: the parser builds it in a loop, so its depth is not
    /// bounded by the parser's stack budget) is emitted along an explicit spine: the leftmost operand once, then each
    /// node's right operand and operator, innermost first. Same code as the recursive form.
    func binaryExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        var spine: [NodeID] = []                                   // inner nodes, outermost first
        var l = NodeID(n.a)
        while kind(l) == .binary, binarySpineOp(node(l)) { spine.append(l); l = NodeID(node(l).a) }
        // PERF-STRINGS: a chain whose leftmost operand is a string / template literal keeps a string accumulator
        // through its leading `+` nodes: each is one `binSlow strChain` step (appended in place, ints written direct).
        var chain = 0                                              // number of leading `+` nodes in the string chain
        if kind(l) == .stringLit || kind(l) == .templateLit {
            let total = spine.count + 1
            while chain < total {
                let nd = chain < spine.count ? node(spine[spine.count - 1 - chain]) : n
                guard BinOp(rawValue: nd.op) == .add, kind(NodeID(nd.a)) != .privateName else { break }
                chain += 1
            }
        }
        // PERF-STRAPPEND-DIRECT: `L += <this chain>` put the accumulator on the stack already (assignExpr; every
        // node is a chain step then): the leftmost literal is appended too, and no step is the last one (the
        // accumulator keeps its spare room for the next `+=`).
        let onto = strOnto
        strOnto = false
        if onto {
            if kind(l) == .stringLit {
                if !ast.litUnits(ast.lit(Int(node(l).a))).isEmpty { strChainLiteral(try stringLiteralAtom(l), last: false) }
            } else {
                strOnto = true
                try expr(l, value: true)
            }
        }
        if spine.isEmpty {
            if chain == 1 { if !onto { try expr(l, value: true) }; try strChainStep(n, last: !onto, value: value) }
            else { try binaryNode(n, left: true, value: value) }
            return
        }
        if !onto { try expr(l, value: true) }
        for k in stride(from: spine.count - 1, through: 0, by: -1) {
            let sid = spine[k]
            let saved = siteEnter(sid)
            let i = spine.count - 1 - k
            if i < chain { try strChainStep(node(sid), last: i == chain - 1 && !onto, value: true) }
            else { try binaryNode(node(sid), left: false, value: true) }
            fn.pos.siteNode = saved
        }
        if spine.count < chain { try strChainStep(n, last: !onto, value: value) }
        else { try binaryNode(n, left: false, value: value) }
    }

    /// PERF-STRINGS: `v` is a template literal or a `+` chain that `binaryExpr` emits entirely as string-chain steps
    /// (so its value is a string).
    func isStringChain(_ v: NodeID) -> Bool {
        if kind(v) == .templateLit { return true }
        guard kind(v) == .binary else { return false }
        var l = v
        while kind(l) == .binary {
            let nd = node(l)
            guard BinOp(rawValue: nd.op) == .add, kind(NodeID(nd.a)) != .privateName else { return false }
            l = NodeID(nd.a)
        }
        return kind(l) == .stringLit || kind(l) == .templateLit
    }

    /// PERF-STRINGS: `acc + right` with a string accumulator already on the stack (see `binaryExpr`).
    private func strChainStep(_ n: ASTNode, last: Bool, value: Bool) throws {
        let r = NodeID(n.b)
        if kind(r) == .stringLit {
            strChainLiteral(try stringLiteralAtom(r), last: last)
        } else {
            try expr(r, value: true)
            op(.binSlow, JustLOps(JustStrChainSub.prim | (last ? JustStrChainSub.last : 0)), pops: 2, pushes: 1)
        }
        if !value { drop() }
    }

    /// PERF-STRINGS: append a literal's atom to the string accumulator (`pushStr a; binSlow` for an index atom / a
    /// huge atom id, which the fused form cannot encode).
    func strChainLiteral(_ a: JustAtom, last: Bool, template: Bool = false) {
        let l = last ? JustStrChainSub.last : 0
        if !justAtomIsIndex(a) && a < JustStrChainSub.maxLitAtom {
            op(.binSlow, JustLOps(JustStrChainSub.lit | Int32(a) << 1 | l), pops: 1, pushes: 1)
        } else {
            op(.pushStr, JustLOps(Int32(bitPattern: a)), pushes: 1)
            op(.binSlow, JustLOps((template ? JustStrChainSub.str : JustStrChainSub.prim) | l), pops: 2, pushes: 1)
        }
    }

    /// The operators `binaryNode` emits as `left; right; op` (the spine of `binaryExpr`).
    private func binarySpineOp(_ n: ASTNode) -> Bool {
        if kind(NodeID(n.a)) == .privateName { return false }
        guard let o = BinOp(rawValue: n.op) else { return false }
        return JustEmitter.arCode(o) != nil || JustEmitter.cmpOp(o) != nil || o == .pow || o == .in || o == .instanceof
    }

    /// One binary node; `left` = emit its left operand too (false: it is already on the stack).
    private func binaryNode(_ n: ASTNode, left: Bool, value: Bool) throws {
        let l = NodeID(n.a), r = NodeID(n.b)
        let o = BinOp(rawValue: n.op) ?? .add
        if let a = JustEmitter.arCode(o) {
            if left { try expr(l, value: true) }
            if a == .bor, isIntZero(r) { unop(.toInt32) }
            else if let d = doubleLiteralValue(r), let ar = JustEmitter.constAr(a) {
                let b = d.bitPattern
                op(.arithConst, JustLOps(ar, Int32(bitPattern: UInt32(truncatingIfNeeded: b)), Int32(bitPattern: UInt32(truncatingIfNeeded: b >> 32))), pops: 1, pushes: 1)
            } else {
                try expr(r, value: true)
                binop(a)
            }
        } else if let c = JustEmitter.cmpOp(o) {
            if left { try expr(l, value: true) }
            try expr(r, value: true)
            if c == .eq || c == .neq || c == .seq || c == .sneq { op(c, pops: 2, pushes: 1) } else { binop(c) }
        } else {
            try binaryOp16(n, o, value: value, left: left)           // PARSE-16: ** / in / instanceof
            return
        }
        if !value { drop() }
    }

    /// FIX-DEEPNEST: a left-nested chain (`a || b || …`, mixed `&&` / `??` too) along an explicit spine, as
    /// `binaryExpr`: the leftmost operand once, then each node's test and right operand, innermost first.
    func logicalExpr(_ n: ASTNode, value: Bool) throws {
        var spine: [NodeID] = []                                   // inner nodes, outermost first
        var l = NodeID(n.a)
        while kind(l) == .logical { spine.append(l); l = NodeID(node(l).a) }
        try expr(l, value: true)
        for k in stride(from: spine.count - 1, through: 0, by: -1) {
            let sid = spine[k]
            let saved = siteEnter(sid)
            try logicalRest(node(sid))
            fn.pos.siteNode = saved
        }
        try logicalRest(n)
        if !value { drop() }
    }

    /// One logical node whose left operand is on the stack: leaves its value.
    private func logicalRest(_ n: ASTNode) throws {
        let b = NodeID(n.b)
        let lEnd = newLabel()
        switch LogicalOp(rawValue: n.op) ?? .and {
        case .and, .or:
            dup()
            jump(n.op == LogicalOp.and.rawValue ? .ifFalse : .ifTrue, JustLOps(0), to: lEnd, operand: 0, pops: 1, uncond: false)
            drop()
            try expr(b, value: true)
            bind(lEnd)
        case .nullish:
            let lRhs = newLabel()
            dup(); pushUndef()
            jump(.cmpBr, JustLOps(6 | 8, 0), to: lRhs, operand: 1, pops: 2, uncond: false)
            dup(); op(.pushNull, pushes: 1)
            jump(.cmpBr, JustLOps(6 | 8, 0), to: lRhs, operand: 1, pops: 2, uncond: false)
            goto_(lEnd)
            bind(lRhs)
            drop()
            try expr(b, value: true)
            bind(lEnd)
        }
    }

    func conditionalExpr(_ n: ASTNode, value: Bool) throws {
        let lElse = newLabel(), lEnd = newLabel()
        try branch(NodeID(n.a), ifTrue: false, to: lElse)
        try expr(NodeID(n.b), value: value)
        goto_(lEnd)
        bind(lElse)
        try expr(NodeID(n.c), value: value)
        bind(lEnd)
    }

    // MARK: Conditions (compare-and-branch; `!`, `&&`, `||` folded into the branch)

    private static func cmpSub(_ o: BinOp) -> Int32? {
        switch o {
        case .lt: return 0; case .le: return 1; case .gt: return 2; case .ge: return 3
        case .eq: return 4; case .neq: return 5; case .strictEq: return 6; case .strictNeq: return 7
        default: return nil
        }
    }
    /// Jump to `label` when `e` is truthy (`ifTrue`) or falsy; fall through otherwise.
    func branch(_ e: NodeID, ifTrue: Bool, to label: Int) throws {
        try checkStack()                                           // FIX-DEEPNEST
        let n = node(e)
        let savedSite = siteEnter(e); defer { fn.pos.siteNode = savedSite }   // PARSE-21
        switch n.kind {
        case .binary where JustEmitter.cmpSub(BinOp(rawValue: n.op) ?? .add) != nil:
            let sub = JustEmitter.cmpSub(BinOp(rawValue: n.op)!)!
            try expr(NodeID(n.a), value: true); try expr(NodeID(n.b), value: true)
            jump(.cmpBr, JustLOps(sub | (ifTrue ? 8 : 0), 0), to: label, operand: 1, pops: 2, uncond: false, tolerant: sub >= 4 ? 0 : 3)
        case .unary where UnOp(rawValue: n.op) == UnOp.not:
            try branch(NodeID(n.a), ifTrue: !ifTrue, to: label)
        case .logical where LogicalOp(rawValue: n.op) != .nullish && kind(NodeID(n.a)) == .logical
                            && node(NodeID(n.a)).op == n.op:
            try branchChain(e, n, ifTrue: ifTrue, to: label)        // FIX-DEEPNEST
        case .logical where LogicalOp(rawValue: n.op) == .and:
            if ifTrue {
                let skip = newLabel()
                try branch(NodeID(n.a), ifTrue: false, to: skip); try branch(NodeID(n.b), ifTrue: true, to: label); bind(skip)
            } else {
                try branch(NodeID(n.a), ifTrue: false, to: label); try branch(NodeID(n.b), ifTrue: false, to: label)
            }
        case .logical where LogicalOp(rawValue: n.op) == .or:
            if ifTrue {
                try branch(NodeID(n.a), ifTrue: true, to: label); try branch(NodeID(n.b), ifTrue: true, to: label)
            } else {
                let skip = newLabel()
                try branch(NodeID(n.a), ifTrue: true, to: skip); try branch(NodeID(n.b), ifTrue: false, to: label); bind(skip)
            }
        case .boolLit:
            if (n.op != 0) == ifTrue { goto_(label) }
            else if fn.reachable && fn.labelDepth[label] == nil {
                // Never taken, but the label may be bound after an unconditional jump (`true ? a : b`): give it the
                // depth a real branch would record, or `bind` resets the depth to 0 and a later tryBegin gets a
                // negative operand depth (TEST-14 fuzz: compile-time trap in the borrow pass).
                fn.labelDepth[label] = fn.depth
            }
        default:
            try expr(e, value: true)
            jump(ifTrue ? .ifTrue : .ifFalse, JustLOps(0), to: label, operand: 0, pops: 1, uncond: false)
        }
    }

    /// FIX-DEEPNEST: `branch` over a left-nested chain of one operator (`a && b && …`, `a || b || …`), in a loop. The
    /// operands branch in order: `&&` to `label` when falsy / `||` when truthy (all of them, if that is the jump
    /// asked for), otherwise every operand but the last to a shared skip label and the last one to `label`.
    private func branchChain(_ e: NodeID, _ n: ASTNode, ifTrue: Bool, to label: Int) throws {
        var ops: [NodeID] = [NodeID(n.b)]                           // right operands, outermost first, then the leftmost
        var l = NodeID(n.a)
        while kind(l) == .logical && node(l).op == n.op { ops.append(NodeID(node(l).b)); l = NodeID(node(l).a) }
        ops.append(l)
        let isAnd = LogicalOp(rawValue: n.op) == .and
        if isAnd != ifTrue {                                        // && falsy / || truthy: every operand jumps
            for k in stride(from: ops.count - 1, through: 0, by: -1) { try branch(ops[k], ifTrue: ifTrue, to: label) }
            return
        }
        let skip = newLabel()
        for k in stride(from: ops.count - 1, through: 1, by: -1) { try branch(ops[k], ifTrue: !ifTrue, to: skip) }
        try branch(ops[0], ifTrue: ifTrue, to: label)
        bind(skip)
    }

    // MARK: Assignment and update

    func assignExpr(_ n: ASTNode, value: Bool) throws {
        let target = NodeID(n.a), v = NodeID(n.b)
        let aop = AssignOp(rawValue: n.op) ?? .assign
        if aop.compoundLogicalOp != nil { try logicalAssign16(n, value: value); return }   // PARSE-16: &&= ||= ??=
        if aop != .assign, aop.compoundBinOp == .pow { try powAssign16(n, value: value); return }  // PARSE-16: **=
        let ar: JOp? = aop == .assign ? nil : JustEmitter.arCode(aop.compoundBinOp ?? .pow)
        if aop != .assign && ar == nil { throw unsupported("compound assignment \(aop)") }
        switch node(target).kind {
        case .identifier:
            let r = try resolve(target)
            if ar == .add, let slot = isPlainLocal(r, target), slot <= JustStrChainSub.maxSlot, isStringChain(v) {
                emitLoad(r, target)                                // PERF-STRINGS: `L += <string chain>`
                if case .local(let b) = r, strAppendDirect(b), slot <= JustStrChainSub.maxBeginSlot {
                    // PERF-STRAPPEND-DIRECT: [a] -> [marker acc]; the chain's pieces are appended to acc, which is
                    // L's own string when the VM could take it over (else a fresh string, joined by appendLoc).
                    let at = fn.insns.count, live = fn.reachable
                    var l = LInsn(op: .binSlow, operands: JustLOps(JustStrChainSub.appendLoc | JustStrChainSub.appendLocBegin | JustStrChainSub.appendLocDirect | slot), pops: 1, pushes: 2)
                    l.writeKind = 1; l.writeIndex = Int(slot)
                    emit(l)
                    fn.strWatch.append((b, false))
                    strOnto = true
                    defer { strOnto = false }
                    do { try expr(v, value: true) } catch { fn.strWatch.removeLast(); throw error }
                    let hit = fn.strWatch.removeLast().hit
                    if hit, live, at < fn.insns.count, fn.insns[at].op == .binSlow {
                        fn.insns[at].operands[0] &= ~JustStrChainSub.appendLocDirect   // the chain reads or writes L
                    }
                } else {
                    try expr(v, value: true)
                }
                op(.binSlow, JustLOps(JustStrChainSub.appendLoc | slot), pops: 2, pushes: 1)
            } else if let ar {
                emitLoad(r, target)
                try rhs(ar, v)
            } else {
                try expr(v, value: true, name: sc.atomOf(target))
            }
            try emitStore(r, target, keep: value)
        case .member where node(target).flags & NF.optional == 0,
             .index where node(target).flags & NF.optional == 0 && kind(NodeID(node(target).b)) == .stringLit:
            let key = try propertyKey(target)
            try expr(NodeID(node(target).a), value: true)
            if let ar {
                dup(); getField(key)
                try rhs(ar, v)
            } else {
                try expr(v, value: true)
            }
            if value { op(.insert2, pops: 2, pushes: 3) }
            putField(key)
        case .index where node(target).flags & NF.optional == 0:     // PARSE-16: computed `o[k] = v` / `o[k] op= v`
            try computedAssign16(n, value: value)
        default:
            throw unsupported("assignment target")
        }
    }
    /// The right side of a compound assignment and its operator (TOS = TOS ar v).
    private func rhs(_ ar: JOp, _ v: NodeID) throws {
        if ar == .bor, isIntZero(v) { unop(.toInt32); return }
        if let d = doubleLiteralValue(v), let c = JustEmitter.constAr(ar) {
            let b = d.bitPattern
            op(.arithConst, JustLOps(c, Int32(bitPattern: UInt32(truncatingIfNeeded: b)), Int32(bitPattern: UInt32(truncatingIfNeeded: b >> 32))), pops: 1, pushes: 1)
            return
        }
        try expr(v, value: true)
        binop(ar)
    }

    func updateExpr(_ n: ASTNode, value: Bool) throws {
        let uop = UpdateOp(rawValue: n.op) ?? .preInc
        let inc = uop == .preInc || uop == .postInc
        let prefix = uop == .preInc || uop == .preDec
        let target = NodeID(n.a)
        switch node(target).kind {
        case .identifier:
            let r = try resolve(target)
            if let slot = isPlainLocal(r, target), !value {
                writeLoc(inc ? .incLoc : .decLoc, slot, pops: 0, pushes: 0)
                return
            }
            emitLoad(r, target)
            if value && !prefix {
                op(inc ? .postInc : .postDec, pops: 1, pushes: 2)
                try emitStore(r, target, keep: false)
            } else {
                unop(inc ? .inc : .dec)
                try emitStore(r, target, keep: value)
            }
        case .member where node(target).flags & NF.optional == 0,
             .index where node(target).flags & NF.optional == 0 && kind(NodeID(node(target).b)) == .stringLit:
            let key = try propertyKey(target)
            try expr(NodeID(node(target).a), value: true)
            dup(); getField(key)
            if value && !prefix {
                op(inc ? .postInc : .postDec, pops: 1, pushes: 2)
                op(.swap, pops: 2, pushes: 2)
                op(.perm3, pops: 3, pushes: 3)                       // [old obj new]
            } else {
                unop(inc ? .inc : .dec)
                if value { op(.insert2, pops: 2, pushes: 3) }
            }
            putField(key)
        case .index where node(target).flags & NF.optional == 0:     // PARSE-16: computed `o[k]++`
            try computedUpdate16(n, value: value)
        default:
            throw unsupported("update target")
        }
    }

    // Object literals: EmitObjectLit.swift (PARSE-23).

    // MARK: Member keys

    /// The property atom of a `member` (`.x`) or an `index` with a string-literal key (`['x']`).
    func propertyKey(_ target: NodeID) throws -> JustAtom {
        let n = node(target)
        if n.kind == .member {
            let p = NodeID(n.b)
            guard kind(p) == .identifier else { throw unsupported("private member (PARSE-19)") }
            return sc.atomOf(p)
        }
        // index with a string-literal key.
        let k = NodeID(n.b)
        guard kind(k) == .stringLit else { throw unsupported("computed element access (PARSE-16)") }
        return try stringLiteralAtom(k)
    }
    /// The atom of a string-literal node (cold: decodes the lexer's cooked units through the atom table).
    func stringLiteralAtom(_ id: NodeID) throws -> JustAtom {
        let l = ast.lit(Int(node(id).a))
        let units = ast.litUnits(l)
        return units.withUnsafeBufferPointer { atoms.internUTF16($0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
    }
}
