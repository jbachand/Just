// ScopeExpr.swift — PARSE-11: the expression walk, binding / assignment targets and classes (see Scope.swift).
// Left-nested chains (`a + b + c …`, `a.b.c …`, `f()()…`) are walked with an explicit stack: the parser builds
// them in a loop, so their depth is not bounded by its native-stack budget.

nonisolated extension JustScopes {

    func walkExpr(_ id0: NodeID, asValue: Bool = true) {
        if id0 == 0 { return }
        if ast.nodes.base[Int(id0)].kind == .identifier { resolve(id0, atomOf(id0)); return }
        let base = spine.count
        var id = id0
        while true {
            let n = ast.nodes.base[Int(id)]
            switch n.kind {
            case .binary, .logical, .member, .index, .call, .taggedTemplate:
                if n.a == 0 { break }
                spine.append(id); id = NodeID(n.a); continue
            default: break
            }
            break
        }
        // PERF-ARGUMENTS: `arguments.length` / `arguments[k]` read as a value (its parent is not a call / tag).
        if asValue, spine.count > base, ast.nodes.base[Int(id)].kind == .identifier, atomOf(id) == argumentsAtom {
            let x = spine[spine.count - 1]
            let xn = ast.nodes.base[Int(x)]
            var ok = xn.flags & NF.optional == 0 && (xn.kind == .index || (xn.kind == .member
                && ast.nodes.base[Int(xn.b)].kind == .identifier && atomOf(NodeID(xn.b)) == lengthAtom))
            if spine.count - base >= 2 {
                let pk = ast.nodes.base[Int(spine[spine.count - 2])].kind
                if pk == .call || pk == .taggedTemplate { ok = false }
            }
            if ok { argsSafe.insert(id) }
        }
        walkOne(id)
        while spine.count > base {
            let p = spine[spine.count - 1]
            spine.removeLast(1)
            walkRest(p)
        }
    }

    /// The parts of a spine node after its first child.
    private func walkRest(_ id: NodeID) {
        let n = ast.nodes.base[Int(id)]
        switch n.kind {
        case .binary, .logical, .index, .taggedTemplate: walkExpr(NodeID(n.b))
        case .member:
            let p = NodeID(n.b)
            if p != 0 && ast.nodes.base[Int(p)].kind == .privateName { resolve(p, atomOf(p)) }
        case .call:
            for e in ast.items(ast.listBC(id)) { walkExpr(e) }
            if !dynMark.isEmpty && n.flags & NF.optional == 0 && dynMark[Int(id)] & 2 != 0 { evalSite(id) }
        default: break
        }
    }

    private func walkOne(_ id: NodeID) {
        let n = ast.nodes.base[Int(id)]
        switch n.kind {
        case .identifier, .privateName: resolve(id, atomOf(id))
        case .thisExpr: useThis(id)
        case .superExpr:
            let g = fns[Int(cf)].thisFn
            markChain(SFF.usesSuperProperty | SFF.usesThis, to: g)
            useHidden(id, BK.homeObject)
            useHidden(0, BK.this)
        case .superCall:
            for e in ast.items(ast.listBC(id)) { walkExpr(e) }
            let g = fns[Int(cf)].thisFn
            markChain(SFF.usesSuperCall | SFF.usesThis, to: g)
            useHidden(id, BK.this)
            useHidden(0, BK.newTarget)
            useHidden(0, BK.activeFunction)
        case .newTarget:
            markChain(SFF.usesNewTarget, to: fns[Int(cf)].thisFn)
            useHidden(id, BK.newTarget)
        case .templateLit: for e in ast.items(ast.listCD(id)) { walkExpr(e) }
        case .arrayLit, .sequence: for e in ast.items(ast.listAB(id)) { walkExpr(e) }
        case .objectLit:
            for p in ast.items(ast.listAB(id)) {
                let pn = ast.nodes.base[Int(p)]
                if pn.kind == .spread { walkExpr(NodeID(pn.a)); continue }
                if pn.flags & NF.computed != 0 { walkExpr(NodeID(pn.a)) }
                if pn.b != 0 {
                    if ast.nodes.base[Int(pn.b)].kind == .function { analyzeFunction(NodeID(pn.b)) } else { walkExpr(NodeID(pn.b)) }
                }
            }
        case .function: analyzeFunction(id)
        case .classNode: walkClass(id)
        case .newExpr:
            walkExpr(NodeID(n.a))
            for e in ast.items(ast.listBC(id)) { walkExpr(e) }
        case .importCall: walkExpr(NodeID(n.a)); walkExpr(NodeID(n.b))
        case .optionalChain, .unary, .spread, .yieldExpr, .awaitExpr:
            // PERF-ARGUMENTS: an optional-chain link or a `delete` operand is not a plain read of `arguments[k]`.
            let reference = n.kind == .optionalChain || (n.kind == .unary && UnOp(rawValue: n.op) == .delete)
            walkExpr(NodeID(n.a), asValue: !reference)
        case .update: walkTarget(NodeID(n.a))
        case .assign:
            let t = NodeID(n.a)
            let k = ast.nodes.base[Int(t)].kind
            if k == .arrayPattern || k == .objectPattern { walkExpr(NodeID(n.b)); walkTarget(t) }
            else { walkTarget(t); walkExpr(NodeID(n.b)) }
        case .conditional: walkExpr(NodeID(n.a)); walkExpr(NodeID(n.b)); walkExpr(NodeID(n.c))
        case .arrayPattern, .objectPattern, .assignPattern, .rest: walkTarget(id)
        default: break                       // literals, regexp, import.meta, holes
        }
    }

    // MARK: Targets

    /// A binding target of a declaration (var / let / const / parameter / catch): defaults and computed keys are
    /// walked in evaluation order, each leaf is initialized after its own value (`markInit` false: `var x;`).
    func walkBinding(_ id: NodeID, markInit: Bool = true) {
        if id == 0 { return }
        let n = ast.nodes.base[Int(id)]
        switch n.kind {
        case .identifier:
            let b = resolve(id, atomOf(id), decl: true)
            if markInit && b >= 0 { bindings[Int(b)].flags |= BF.initialized }
        case .arrayPattern, .objectPattern: for e in ast.items(ast.listAB(id)) { walkBinding(e, markInit: markInit) }
        case .patternProp:
            if n.flags & NF.computed != 0 { walkExpr(NodeID(n.a)) }
            walkBinding(NodeID(n.b), markInit: markInit)
        case .assignPattern: walkExpr(NodeID(n.b)); walkBinding(NodeID(n.a), markInit: markInit)
        case .rest: walkBinding(NodeID(n.a), markInit: markInit)
        default: walkExpr(id, asValue: false)
        }
    }

    /// An assignment target (`=`, compound, `++`, for-in/of head, destructuring assignment). `declInit`: the
    /// target of a `var` declarator with an initializer (an initialization, not a reassignment).
    func walkTarget(_ id: NodeID, declInit: Bool = false) {
        if id == 0 { return }
        let n = ast.nodes.base[Int(id)]
        switch n.kind {
        case .identifier:
            if declInit {
                let b = resolve(id, atomOf(id), decl: true)
                if b >= 0 {
                    bindings[Int(b)].flags |= BF.initialized
                    if bindings[Int(b)].kind == BK.param { bindings[Int(b)].flags |= BF.assigned }
                }
            } else { resolve(id, atomOf(id), write: true) }
        case .arrayPattern, .objectPattern: for e in ast.items(ast.listAB(id)) { walkTarget(e, declInit: declInit) }
        case .patternProp:
            if n.flags & NF.computed != 0 { walkExpr(NodeID(n.a)) }
            walkTarget(NodeID(n.b), declInit: declInit)
        case .assignPattern: walkTarget(NodeID(n.a), declInit: declInit); walkExpr(NodeID(n.b))
        case .rest: walkTarget(NodeID(n.a), declInit: declInit)
        default: walkExpr(id, asValue: false)   // member / index / call (runtime ReferenceError) targets
        }
    }

    // MARK: Classes

    /// A class: its scope holds the inner name (TDZ until the class is defined: heritage and computed keys see it
    /// uninitialized) and the private names; methods are functions, field initializers regions.
    func walkClass(_ id: NodeID) {
        let n = ast.nodes.base[Int(id)]
        let members = ast.listCD(id)
        var hasPrivate = false
        for m in ast.items(members) {
            let k = NodeID(ast.nodes.base[Int(m)].a)
            if k != 0 && ast.nodes.base[Int(k)].kind == .privateName { hasPrivate = true; break }
        }
        let name = NodeID(n.a)
        var s: Int32 = -1, inner: Int32 = -1
        if name != 0 || hasPrivate {
            s = openScope(SK.class, node: id)
            res[Int(id)] = RW.scope | UInt32(s + 1)
            if name != 0 { inner = declare(atomOf(name), BK.classInner, in: s, decl: name) }
        }
        // The class's inner name shadows outer bindings in the heritage. Its private names enter scope afterward.
        walkExpr(NodeID(n.b))
        if hasPrivate {
            for m in ast.items(members) {
                let k = NodeID(ast.nodes.base[Int(m)].a)
                if k != 0 && ast.nodes.base[Int(k)].kind == .privateName {
                    let b = declare(atomOf(k), BK.privateName, in: s, decl: k, flags: BF.initialized)
                    res[Int(k)] = RW.decl | UInt32(b + 1)
                }
            }
        }
        for m in ast.items(members) {
            let mn = ast.nodes.base[Int(m)]
            if mn.flags & NF.computed != 0 { walkExpr(NodeID(mn.a)) }
            if mn.b == 0 { continue }
            switch MemberKind(rawValue: mn.op) ?? .method {
            case .field, .accessor: walkFieldInit(m, NodeID(mn.b), isStatic: mn.flags & NF.static != 0)
            default: analyzeFunction(NodeID(mn.b))
            }
        }
        if inner >= 0 { bindings[Int(inner)].flags |= BF.initialized }
        if s >= 0 { closeScope(s) }
        if name != 0 {
            if n.op == ClassSyntax.declaration.rawValue {
                let b = resolve(name, atomOf(name), decl: true)
                if b >= 0 { bindings[Int(b)].flags |= BF.initialized }
            } else if inner >= 0 {
                res[Int(name)] = RW.decl | UInt32(inner + 1)
            }
        }
    }
}
