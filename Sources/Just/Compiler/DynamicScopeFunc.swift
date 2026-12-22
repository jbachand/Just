// DynamicScopeFunc.swift — PARSE-12: functions and classes of the dynamic-scope walk.

nonisolated extension JustDynamicScopes {
    /// A `function` node (declaration, expression, arrow, method, accessor, constructor, static block).
    func walkFunction(_ node: NodeID) {
        let idx = Int32(ast[node].a)
        let af = ast.funcs[Int(idx)]
        let saved = (curScope, curFn, inParams)
        funcs[Int(idx)].defScope = curScope
        funcs[Int(idx)].parent = curFn
        var fl: UInt32 = 0
        if af.flags & FF.strict != 0 { fl |= DYF.strict }
        if af.flags & FF.arrow != 0 { fl |= DYF.arrow }
        let separate = af.flags & FF.hasParamExpressions != 0
        if separate { fl |= DYF.separateParams }
        funcs[Int(idx)].flags |= fl
        curFn = idx
        // A named function expression's own name sits in an environment outside the parameters.
        if af.flags & FF.named != 0 && af.name != 0 {
            let ns = newScope(.funcName, node)
            declare(atomOf(af.name), .funcName, ns)
            funcs[Int(idx)].nameScope = ns
            curScope = ns
        }
        let ps = newScope(separate ? .params : .body, node)
        funcs[Int(idx)].paramsScope = ps
        curScope = ps
        var bs = ps
        if separate { bs = newScope(.body, node); }
        funcs[Int(idx)].bodyScope = bs
        // Parameters, the implicit `arguments`, then the default / computed-key expressions in the parameter scope.
        for p in ast.items(af.params) { declareBound(p, .param, ps) }
        if af.flags & (FF.arrow | FF.fieldInit | FF.staticBlock) == 0 { declare(atomsArguments, .arguments, ps) }
        inParams = true
        for p in ast.items(af.params) { walkTarget(p, ref: false) }
        inParams = false
        curScope = bs
        if af.flags & FF.expressionBody != 0 {
            for e in ast.items(af.body) { walkExpr(e) }
        } else {
            hoistVars(af.body, bs)
            declareStatements(af.body, bs, top: true)
            walkList(af.body)
        }
        finishAnnexB(idx)
        (curScope, curFn, inParams) = saved
    }

    var atomsArguments: Int32 { Int32(bitPattern: atoms.arguments) }

    // MARK: Classes

    func walkClass(_ node: NodeID) {
        let n = ast[node]
        let saved = curScope
        let cs = newScope(.classBody, node)
        curScope = cs
        if n.a != 0 { declare(atomOf(NodeID(n.a)), .classInner, cs) }
        walkExpr(NodeID(n.b))
        let members = Array(ast.items(ast.listCD(node)))
        scopes[Int(cs)].privStart = Int32(privNames.count)
        for m in members {
            let k = NodeID(ast[m].a)
            if k != 0 && ast.kind(k) == .privateName && !privNames[Int(scopes[Int(cs)].privStart)...].contains(ast[k].a) {
                privNames.append(ast[k].a)
            }
        }
        scopes[Int(cs)].privCount = Int32(privNames.count) - scopes[Int(cs)].privStart
        for m in members {
            let mn = ast[m]
            if mn.flags & NF.computed != 0 { walkExpr(NodeID(mn.a)) }
            switch MemberKind(rawValue: mn.op) ?? .method {
            case .field, .accessor: if mn.b != 0 { walkFieldInit(NodeID(mn.b)) }
            default: walkExpr(NodeID(mn.b))      // method / accessor / constructor / static block: a function node
            }
        }
        curScope = saved
    }

    /// A field initializer runs as a method of the class (its own `this`, strict, no `arguments`): a synthetic
    /// function record after the real ones.
    func walkFieldInit(_ expr: NodeID) {
        var f = DynFunc(astFunc: -1, node: expr, parent: curFn, defScope: curScope)
        f.flags = DYF.synthetic | DYF.strict
        funcs.append(f)
        let idx = Int32(funcs.count - 1)
        let saved = (curScope, curFn, inParams)
        curFn = idx
        let bs = newScope(.body, expr)
        funcs[Int(idx)].paramsScope = bs
        funcs[Int(idx)].bodyScope = bs
        curScope = bs
        inParams = false
        walkExpr(expr)
        (curScope, curFn, inParams) = saved
    }
}
