// ScopeFunc.swift — PARSE-11: the analysis driver, function / program / field-region entry, PARSE-12 consumption
// and the final pass (closure variables grouped per function, flags written back to `ASTFunc`).

nonisolated extension JustScopes {

    /// Analyze `ast`. `dyn` is PARSE-12's analysis of the same AST (run here when nil; it writes `FF.hasDirectEval`
    /// / `FF.hasWith` / eval `this` / `arguments` needs into `ast.funcs` first).
    /// `seeds` (PARSE-13): the closure variables of a lazily compiled function, declared in the program scope.
    static func analyze(_ ast: JustAST, atoms: JustParserAtoms, dyn: JustDynamicScopes? = nil,
                        seeds: [JustLazySeed] = [], evalEnv: JustEvalEnv? = nil) -> JustScopes {
        let d = dyn ?? JustDynamicScopes.analyze(ast: ast, atoms: atoms)
        let s = JustScopes(ast: ast, dyn: d)
        s.lazySeeds = seeds
        s.evalEnv = evalEnv
        s.argumentsAtom = atoms.arguments
        s.lengthAtom = atoms.length
        s.run()
        return s
    }

    private func run() {
        if !dyn.isEmpty {
            for (i, sc) in dyn.scopes.enumerated() {
                dynScopeIndex[UInt64(UInt32(bitPattern: sc.owner)) << 8 | UInt64(sc.kind.rawValue)] = Int32(i)
            }
            for (i, f) in dyn.funcs.enumerated() where f.astFunc < 0 { dynRegion[f.node] = Int32(i) }
            for (i, f) in dyn.funcs.enumerated() where f.astFunc >= 0 { dynFnOf[f.astFunc] = Int32(i) }
            dynObjB = [Int32](repeating: -1, count: dyn.bindings.count)
            if !dyn.refs.isEmpty || !dyn.sites.isEmpty {
                dynMark = [UInt8](repeating: 0, count: ast.nodes.count)
                for r in dyn.refs { dynMark[Int(r.node)] |= 1 }
                for t in dyn.sites { dynMark[Int(t.node)] |= 2 }
            }
        }
        for _ in 0..<ast.funcs.count { fns.append(JustFnScope()) }
        cf = -1
        analyzeProgram()
        finish()
        releaseAnalysisState()
    }

    // MARK: Program

    private func analyzeProgram() {
        let root = ast.root
        let pf = ast.funcs[0]
        let kind = ProgramKind(rawValue: ast.nodes.base[Int(root)].op) ?? .script
        programIsFunction = kind == .functionBody
        let r = newFn(funcIndex: 0, node: root, arrow: false)
        cf = r
        fns[0].flags |= SFF.program | (pf.flags & FF.strict != 0 ? SFF.strict : 0)
        let seedScope = kind == .eval ? declareEvalSeeds(root, strict: pf.flags & FF.strict != 0) : -1
        let s = openScope(kind == .module ? SK.module : kind == .functionBody ? SK.function : SK.program, node: root)
        fns[0].scope = s; fns[0].paramScope = s; fns[0].varScope = s
        if !lazySeeds.isEmpty { declareLazySeeds(s) }
        let global = kind == .script || evalSloppy          // CORE-21: sloppy eval vars live in the caller's var env
        let sloppy = pf.flags & FF.strict == 0 && kind != .module
        let mark = scratch.count
        if sloppy { pushLexicalNames(pf.body) }
        prescan(pf.body, s, annexB: sloppy, global: global)
        scratch.truncate(to: mark)
        evalTopFunctions = evalSloppy
        declareList(pf.body, s, top: true, global: kind == .script)
        evalTopFunctions = false
        hoistFunctions(pf.body)
        walkList(pf.body)
        forcedCaptures(dynFn: 0)
        closeScope(s)
        if seedScope >= 0 { closeScope(seedScope) }
        ast.funcs[0].scope = 0
    }

    // MARK: Functions

    /// A `function` node (declaration, expression, arrow, method, accessor, constructor, static block).
    func analyzeFunction(_ node: NodeID) {
        let fi = ast.nodes.base[Int(node)].a
        if fns[Int(fi)].order >= 0 { return }                   // a hoisted declaration, already visited
        let f = ast.funcs[Int(fi)]
        if f.flags & FF.lazy != 0 { analyzeLazyFunction(node, fi, f); return }   // PARSE-13: a preparsed body (Lazy.swift)
        let savedF = cf, savedS = cs
        let r = newFn(funcIndex: fi, node: node, arrow: f.flags & FF.arrow != 0)
        cf = r
        let sep = f.flags & FF.hasParamExpressions != 0
        var fl: UInt32 = 0
        if f.flags & FF.strict != 0 { fl |= SFF.strict }
        if sep { fl |= SFF.paramScope }
        fns[Int(r)].flags |= fl
        if f.flags & FF.named != 0 && f.name != 0 {
            let ns = openScope(SK.funcName, node: node)
            fns[Int(r)].scope = ns
            declare(atomOf(f.name), BK.fnSelf, in: ns, decl: f.name, flags: BF.initialized)
        }
        let ps = openScope(sep ? SK.params : SK.function, node: node)
        if fns[Int(r)].scope < 0 { fns[Int(r)].scope = ps }
        fns[Int(r)].paramScope = ps
        fns[Int(r)].varScope = ps
        if !dynObjB.isEmpty { declareVarObject(fi, in: ps, params: true) }       // CORE-21
        var i: Int32 = 0
        for p in ast.items(f.params) {
            let simple = ast.nodes.base[Int(p)].kind == .identifier
            declarePattern(p, BK.param, ps, flags: (sep ? 0 : BF.initialized) | (simple ? 0 : BF.fromPattern), link: i)
            i += 1
        }
        for p in ast.items(f.params) { walkBinding(p) }        // defaults / computed keys, then each leaf initialized
        var vs = ps
        if sep {
            vs = openScope(SK.body, node: node)
            fns[Int(r)].varScope = vs
        }
        if !dynObjB.isEmpty { declareVarObject(fi, in: vs, params: false) }      // CORE-21
        if f.flags & FF.expressionBody != 0 {
            for e in ast.items(f.body) { walkExpr(e) }
        } else {
            let sloppy = f.flags & FF.strict == 0
            let mark = scratch.count
            if sloppy {
                for p in ast.items(f.params) { pushBoundNames(p) }
                pushLexicalNames(f.body)
            }
            prescan(f.body, vs, annexB: sloppy, global: false)
            scratch.truncate(to: mark)
            if sep { linkParamCopies(vs, ps) }
            declareList(f.body, vs, top: true, global: false)
            hoistFunctions(f.body)
            walkList(f.body)
        }
        forcedCaptures(dynFn: fi)
        if sep { closeScope(vs) }
        closeScope(ps)
        if fns[Int(r)].scope != ps { closeScope(fns[Int(r)].scope) }
        ast.funcs[Int(fi)].scope = r
        cf = savedF; cs = savedS
    }

    /// Body vars named like a parameter start with its value (ES §10.2.11 step 28.f.i.4).
    private func linkParamCopies(_ vs: Int32, _ ps: Int32) {
        var b = scopes[Int(vs)].first
        while b >= 0 {
            let p = bindings[Int(b)].prev
            if p >= 0 && bindings[Int(p)].scope == ps && bindings[Int(b)].kind == BK.var {
                bindings[Int(b)].flags |= BF.paramCopy
                bindings[Int(b)].link = p
            }
            b = bindings[Int(b)].next
        }
    }

    /// A class field initializer: its own function region (strict, method-like `this`, no `arguments`), the
    /// record PARSE-12 also makes (one per initializer, `JustDynamicScopes.funcs` with `astFunc == -1`).
    func walkFieldInit(_ member: NodeID, _ expr: NodeID, isStatic: Bool) {
        let savedF = cf, savedS = cs
        let r = newFn(funcIndex: -1, node: expr, arrow: false)
        cf = r
        fns[Int(r)].flags |= SFF.fieldInit | SFF.strict | (isStatic ? SFF.staticFields : 0)
        let s = openScope(SK.region, node: expr)
        fns[Int(r)].scope = s; fns[Int(r)].paramScope = s; fns[Int(r)].varScope = s
        res[Int(member)] = RW.region | UInt32(r + 1)
        walkExpr(expr)
        if let d = dynRegion[expr] { forcedCaptures(dynFn: d) }
        closeScope(s)
        cf = savedF; cs = savedS
    }

    // MARK: PARSE-12

    /// The closure variables PARSE-12 forces on the current function (eval sites / `with` crossings below it).
    private func forcedCaptures(dynFn: Int32) {
        if dyn.isEmpty || Int(dynFn) >= dyn.funcs.count { return }
        for db in dyn.forcedCaptures(Int(dynFn)) {
            let d = dyn.bindings[Int(db)]
            if d.name == 0 {                                         // CORE-21: an object environment's object
                let b = Int(db) < dynObjB.count ? dynObjB[Int(db)] : -1
                if b >= 0 && scopes[Int(bindings[Int(b)].scope)].fn != cf { _ = capture(b, into: cf) }
                continue
            }
            if d.flags & DBF.global != 0 { continue }
            var b = visible(UInt32(bitPattern: d.name))
            while b >= 0 && dynBinding(b) != db { b = bindings[Int(b)].prev }
            if b < 0 && d.kind == .arguments {
                let df = dyn.scopes[Int(d.scope)].fn
                let g = dyn.funcs[Int(df)].astFunc
                if g >= 0 && fns[Int(g)].paramScope >= 0 && argumentsAllowed(g) { b = implicitArguments(g) }
            }
            if b >= 0 && scopes[Int(bindings[Int(b)].scope)].fn != cf { _ = capture(b, into: cf) }
        }
    }

    /// A direct eval call in the current function: its `this` / `new.target` / home object / arguments must be
    /// reachable (PARSE-12's DYF.evalNeeds* facts; the eval code names them at run time).
    func evalSite(_ call: NodeID) {
        defer { evalSiteItems(call) }                                // CORE-21 (ScopeEval.swift)
        fns[Int(cf)].flags |= SFF.hasDirectEval
        let g = fns[Int(cf)].thisFn
        markChain(SFF.usesThis, to: g)
        if isDerivedThisOwner(g) {
            let receiver = hidden(BK.this, of: g)
            let constructor = hidden(BK.activeFunction, of: g)
            if g != cf {
                _ = capture(receiver, into: cf)
                _ = capture(constructor, into: cf)
            }
        }
        if g != cf {
            useHidden(0, BK.this)
            if fns[Int(g)].flags & SFF.program == 0 || evalEnv?.inFunction == true {
                useHidden(0, BK.newTarget)
            }
        }
        let owner = fns[Int(g)]
        let inField = owner.flags & SFF.fieldInit != 0
        let inMethod = owner.funcIndex >= 0 && ast.funcs[Int(owner.funcIndex)].flags & (FF.method | FF.staticBlock) != 0
        if inField || inMethod || (owner.flags & SFF.program != 0 && evalEnv?.inMethod == true) {
            let home = hidden(BK.homeObject, of: g)
            if g != cf { _ = capture(home, into: cf) }
        }
        if argumentsAllowed(g) {
            let a = implicitArguments(g)
            if scopes[Int(bindings[Int(a)].scope)].fn != cf { _ = capture(a, into: cf) }
        }
    }

    // MARK: Final pass

    private func finish() {
        // Closure variables grouped per function, in each function's own order.
        var start: Int32 = 0
        for i in 0..<fns.count { fns[i].cvStart = start; start += fns[i].cvCount }
        if cvs.count > 0 {
            let tmp = UnsafeMutablePointer<JustCVRec>.allocate(capacity: cvs.count)
            for i in 0..<cvs.count { let c = cvs[i]; tmp[Int(fns[Int(c.fn)].cvStart + cvLocal[i])] = c }
            for i in 0..<cvs.count { cvs[i] = tmp[i] }
            tmp.deallocate()
        }
        // Names PARSE-12 needs reachable by name (eval-visible, `with` fallbacks): cells.
        if !dyn.isEmpty {
            for b in 0..<Int32(bindings.count) where bindings[Int(b)].name != 0 {
                let d = dynBinding(b)
                if d >= 0 && dyn.bindings[Int(d)].flags & (DBF.marked | DBF.withFallback) != 0 {
                    bindings[Int(b)].flags |= BF.evalVisible | BF.captured
                    scopes[Int(bindings[Int(b)].scope)].flags |= SF.evalVisible | SF.hasCaptured
                }
            }
        }
        // Flags back into the AST records.
        for i in 0..<fns.count {
            var f = fns[i]
            if f.flags & SFF.needsArguments != 0 && f.flags & SFF.strict == 0 && f.funcIndex >= 0
                && ast.funcs[Int(f.funcIndex)].flags & FF.simpleParams != 0 && f.flags & SFF.program == 0 {
                f.flags |= SFF.mappedArguments
            }
            fns[i] = f
            guard f.funcIndex >= 0 else { continue }
            var ff: UInt32 = 0
            if f.flags & SFF.usesThis != 0 { ff |= FF.usesThis }
            if f.flags & SFF.usesArguments != 0 { ff |= FF.usesArguments }
            if f.flags & SFF.usesSuperProperty != 0 { ff |= FF.usesSuperProperty }
            if f.flags & SFF.usesSuperCall != 0 { ff |= FF.usesSuperCall }
            if f.flags & SFF.hasDirectEval != 0 { ff |= FF.hasDirectEval }
            if f.flags & SFF.hasWith != 0 { ff |= FF.hasWith }
            ast.funcs[Int(f.funcIndex)].flags |= ff
        }
    }
}
