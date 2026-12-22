// EmitParams.swift — PARSE-18: the parameter prologue (FunctionDeclarationInstantiation steps 15–28), the `arguments`
// object and a named function expression's own binding.
//
// Two forms:
//   simple    identifier parameters, no `arguments`: the prototype's form, unchanged (argument slots, argCount = n,
//             the call pads missing arguments with undefined).
//   general   patterns, defaults, rest, or `arguments`: the code has argCount 0, so the frame's nArgs is the call's
//             real argument count; every parameter binding is a LOCAL (`localParams`), filled in order by
//             `argOr i` / `restArgs i` + the pattern code. With parameter expressions (PARSE-11's separate parameter
//             scope) the bindings start uninitialized (TDZ: `f(a = b, b)` throws), and body `var`s named like a
//             parameter start with its value (BF.paramCopy).
//   arguments `pattern arguments` before the parameters: unmapped (strict or non-simple), or mapped (sloppy +
//             simple): the parameters then sit in consecutive locals slot0 + i (a duplicate name's earlier position
//             keeps a dead local of its own, which is what an unmapped index would behave like), and the object's
//             indices alias them through the frame's var refs (the same refs a closure capture would make).
//   fnSelf    `(function f() { … f … })`: a local initialized with the callee (`pattern callee`); assignment to it is
//             ignored (sloppy) or a TypeError (strict) — `fnSelfStore`.
// Order (compileChild): parameters declared → `this` → vars / functions / lexicals declared → TDZ → parameter
// initialization (`emitParamInit`) → hoisted functions → initialYield; async: after asyncStart, inside the region
// (a throwing default rejects the promise).

nonisolated struct EParamPlan {
    var general = false
    var argCount: Int32 = 0
    var mappedSlot: Int32 = -1     // mapped arguments: first of the consecutive parameter locals
    var argsBindings: [Int32] = [] // bindings initialized with the arguments object
}

nonisolated extension JustEmitter {

    /// Declare the parameters of the function being compiled (`fn`, its top scope `s`); emits the fnSelf init.
    func paramPrologue(_ fnNode: NodeID, _ s: EScope) throws -> EParamPlan {
        let f = ast.funcs[Int(node(fnNode).a)]
        let rec = sc.fns[Int(f.scope)]
        var plan = EParamPlan()
        // A named function expression's own name.
        if rec.scope >= 0, sc.scopes[Int(rec.scope)].kind == SK.funcName {
            var b = sc.scopes[Int(rec.scope)].first
            while b >= 0 {
                if bkind(b) == BK.fnSelf && bflags(b) & (BF.referenced | BF.captured) != 0 {
                    declare(b, in: s)
                    pat(JustPatSub.callee, pushes: 1)
                    emitInit(b)
                }
                b = sc.bindings[Int(b)].next
            }
        }
        let params = Array(ast.items(f.params))
        let needsArgs = f.flags & FF.arrow == 0 && rec.flags & SFF.needsArguments != 0
        if !needsArgs && params.allSatisfy({ kind($0) == .identifier }) {
            for p in params {
                let b = declared(p)
                guard b >= 0 else { throw unsupported("parameter binding") }
                declare(b, in: s)
            }
            plan.argCount = Int32(params.count)
            return plan
        }
        let elide = needsArgs && canElideArguments(rec, params)
        plan.general = true
        if needsArgs && rec.flags & SFF.mappedArguments != 0 {
            let slot0 = fn.nLocals
            fn.nLocals += Int32(params.count)
            plan.mappedSlot = slot0
            for (k, p) in params.enumerated() {
                let b = declared(p)
                guard b >= 0, kind(p) == .identifier else { throw unsupported("mapped arguments parameter") }
                if sc.bindings[Int(b)].link == Int32(k) && slotOf[Int(b)] < 0 {
                    localParams.insert(b)
                    slotOf[Int(b)] = slot0 + Int32(k)
                    fn.bindings.append(b)
                    s.list.append(b)
                    sc.bindings[Int(b)].flags |= BF.captured     // aliased through var refs: never borrowed
                }
            }
        } else {
            var leaves: [NodeID] = []
            for p in params { patternLeaves(p, into: &leaves) }
            for t in leaves {
                let b = declared(t)
                guard b >= 0 else { throw unsupported("parameter binding") }
                localParams.insert(b)
                declare(b, in: s)
            }
        }
        if needsArgs {
            if rec.argumentsB >= 0 { plan.argsBindings.append(rec.argumentsB) }
            for scope in Set([rec.paramScope, rec.varScope]) where scope >= 0 {
                var b = sc.scopes[Int(scope)].first
                while b >= 0 {
                    if bflags(b) & BF.argumentsObject != 0 && !plan.argsBindings.contains(b) { plan.argsBindings.append(b) }
                    b = sc.bindings[Int(b)].next
                }
            }
            for b in plan.argsBindings { declare(b, in: s) }
            if elide, plan.argsBindings.count == 1 {
                let binding = plan.argsBindings[0]
                let slot = slotOf[Int(binding)]
                let mapping = plan.mappedSlot >= 0 ? Int32(params.count) + 1 : 0
                // For a mapped object its consecutive parameter locals precede its cache slot.
                assert(mapping == 0 || slot == plan.mappedSlot + Int32(params.count))
                fn.lazyArguments = (binding, slot, mapping)
                plan.argsBindings.removeAll()
            }
        }
        return plan
    }

    /// Initialize the parameters (general form only): arguments object, then each parameter in order.
    func emitParamInit(_ plan: EParamPlan, _ fnNode: NodeID) throws {
        guard plan.general else { return }
        let f = ast.funcs[Int(node(fnNode).a)]
        let rec = sc.fns[Int(f.scope)]
        let params = Array(ast.items(f.params))
        if f.flags & FF.hasParamExpressions != 0 {
            var leaves: [NodeID] = []
            for p in params { patternLeaves(p, into: &leaves) }
            for t in leaves {
                let b = declared(t)
                if b >= 0 && bflags(b) & (BF.needsTDZ | BF.captured) != 0 { writeLoc(.setLocUninit, slotOf[Int(b)], pops: 0, pushes: 0) }
            }
        }
        if !plan.argsBindings.isEmpty {
            if plan.mappedSlot >= 0 {
                pat(JustPatSub.arguments, Int32(params.count) + 1, plan.mappedSlot, pushes: 1)
            } else {
                pat(JustPatSub.arguments, pushes: 1)
            }
            for (i, b) in plan.argsBindings.enumerated() {
                if i < plan.argsBindings.count - 1 { dup() }
                emitInit(b)
            }
        }
        for (k, p) in params.enumerated() {
            let i = Int32(k)
            switch kind(p) {
            case .identifier:
                pat(JustPatSub.argOr, i, pushes: 1)
                if plan.mappedSlot >= 0 { putLocal(plan.mappedSlot + i) } else { try bindTarget(p, .initLocal) }
            case .rest:
                pat(JustPatSub.restArgs, i, pushes: 1)
                try bindTarget(NodeID(node(p).a), .initLocal)
            case .assignPattern:
                let target = NodeID(node(p).a)
                pat(JustPatSub.argOr, i, pushes: 1)
                try applyDefault(NodeID(node(p).b), name: kind(target) == .identifier ? sc.atomOf(target) : 0)
                try bindTarget(target, .initLocal)
            default:
                pat(JustPatSub.argOr, i, pushes: 1)
                try bindTarget(p, .initLocal)
            }
        }
        // Body vars named like a parameter (separate parameter scope) start with its value.
        if rec.flags & SFF.paramScope != 0 && rec.varScope >= 0 {
            var b = sc.scopes[Int(rec.varScope)].first
            while b >= 0 {
                let r = sc.bindings[Int(b)]
                if r.flags & BF.paramCopy != 0 && r.link >= 0 && slotOf[Int(b)] >= 0 && slotOf[Int(r.link)] >= 0 {
                    loadLocSlot(slotOf[Int(r.link)], borrowable: false)
                    emitInit(b)
                }
                b = r.next
            }
        }
    }

    /// An assignment to a named function expression's own name (TOS = the value; `keep` leaves it).
    func fnSelfStore(keep: Bool) {
        if fn.isStrict { pat(JustPatSub.throwConst, pops: 1); if keep { pushUndef() }; return }
        if !keep { drop() }
    }
}
