// EmitEval.swift — CORE-21: the emitter half of direct / indirect eval and `with` (runtime: VM/Eval.swift; analysis:
// Compiler/ScopeEval.swift).
//
// Dynamic references. A name PARSE-12 found crossing object environments (`RW.dynamic`), or a name in eval code that
// crosses the caller's object environments, resolves to `ERef.dynamic`: at the reference the hop objects are loaded
// innermost first and `evalOp find` leaves the first one that has the name (HasBinding, @@unscopables for a with
// object) in a temp local, undefined when none does. A load / store / typeof / delete then branches: the object
// path (`get` / `put` / `del` on the base) or the static path (the PARSE-11 binding). A callee also keeps the
// receiver (the with object, else undefined) in a second temp. Functions without eval / with emit none of it.
//
// Direct eval sites. `eval(args)` with a PARSE-12 site compiles to
//     fclosure <stub>   this   new.target   receiver   callee   args...   evalOp direct argc
// The stub is an empty child whose closure variables are the site's items (the caller bindings the eval code can
// name, innermost first; JustEvalEnv in its `info.consts`). The eval code is compiled against that list
// (`compileEval`): items are closure variables of the eval function, new.target the one after them.

nonisolated extension JustEmitter {

    func evalOp(_ sub: Int32, _ a: Int32 = 0, _ b: Int32 = 0, pops: Int = 0, pushes: Int = 0) {
        op(.evalOp, JustLOps(sub, a, b), pops: pops, pushes: pushes)
    }

    /// `[] -> []`: jump to the returned label when the base in `tmp` is not an object (the static path).
    func dynamicBranch(_ tmp: Int32) -> Int {
        loadLocSlot(tmp, borrowable: false)
        evalOp(JustEvalSub.isObject, pops: 1, pushes: 1)
        let ls = newLabel()
        jump(.ifFalse, JustLOps(0), to: ls, operand: 0, pops: 1, uncond: false)
        return ls
    }

    /// Could an identifier callee be found on an object environment?
    func mayBeDynamic(_ id: NodeID) -> Bool { sc.word(id) & RW.dynamic != 0 || evalFn != nil }

    /// Is binding `b` assignable by eval code (a const there throws at run time instead of refusing the compile)?
    func evalReached(_ b: Int32) -> Bool {
        bflags(b) & BF.evalVisible != 0 || (sc.evalSeedScope >= 0 && sc.bindings[Int(b)].scope == sc.evalSeedScope)
    }

    /// The source text of `id` as an atom (the jsc "(evaluating '…')" span).
    func spanAtom(_ id: NodeID) -> JustAtom {
        let n = node(id)
        let src = ast.source
        let lo = Int(n.start), hi = min(Int(n.end), src.count)
        guard lo < hi else { return atoms.atom("") }
        return justAtomFromUTF8(heap, UnsafeBufferPointer(rebasing: src[lo..<hi]))
    }

    /// Push the object of hidden binding `b` (a with / var object, local, captured or a caller's).
    func loadObjectBinding(_ b: Int32) throws {
        if fn === evalFn, let e = evalEnvMap[b] { op(.getVarRef, JustLOps(e), pushes: 1); return }
        if sc.fnOf(binding: b) == fn.rec && slotOf[Int(b)] >= 0 { loadLocSlot(slotOf[Int(b)], borrowable: false); return }
        let ci = fn.rec >= 0 ? sc.closureIndex(of: b, in: fn.rec) : -1
        guard ci >= 0 else { throw unsupported("an object environment out of reach (CORE-21)") }
        op(.getVarRef, JustLOps(ci), pushes: 1)
    }

    /// Wrap static reference `r` of identifier `id` when object environments may hold the name first.
    func wrapDynamic(_ id: NodeID, _ r: ERef, callee: Bool) throws -> ERef {
        var hops: [Int32] = []
        if sc.word(id) & RW.dynamic != 0 { hops = sc.hopBindings(id) }
        if evalFn != nil {
            var target: Int32 = -1
            switch r {
            case .global(_, let b): target = b
            case .closure(_, let b), .local(let b): target = b
            case .arg: target = -2
            case .dynamic: break
            }
            if target != -2 {
                if target >= 0 && sc.bindings[Int(target)].scope != sc.evalSeedScope && bflags(target) & BF.global == 0 {
                    // an eval-local binding: no caller environment in between
                } else {
                    for h in sc.evalHopBindings(target) where !hops.contains(h) { hops.append(h) }
                }
            }
        }
        if hops.isEmpty { return r }
        if hops.count > 255 { throw unsupported("too many object environments (CORE-21)") }
        var mask: Int32 = 0
        for (i, h) in hops.enumerated() {
            try loadObjectBinding(h)
            if sc.bindings[Int(h)].spare == JustEvalItemKind.withObject && i < 23 { mask |= 1 << Int32(i) }
        }
        let atom = sc.atomOf(id)
        let k = Int32(hops.count)
        let tmp = fn.newLocal()
        var thisTmp: Int32 = -1
        if callee {
            thisTmp = fn.newLocal()
            evalOp(JustEvalSub.findCall, Int32(bitPattern: atom), k | mask << 8, pops: Int(k), pushes: 2)
            putLocal(thisTmp)
        } else {
            evalOp(JustEvalSub.find, Int32(bitPattern: atom), k | mask << 8, pops: Int(k), pushes: 1)
        }
        putLocal(tmp)
        return .dynamic(atom, tmp, thisTmp, r)
    }

    /// Function entry: the var objects of a sloppy function with a direct eval (ScopeEval.swift).
    func createVarObjects(_ rec: Int32, in s: EScope) {
        if rec < 0 || sc.dynObjB.isEmpty { return }
        for params in [true, false] {
            let vb = sc.varObjectBinding(rec, params: params)
            if vb >= 0 && slotOf[Int(vb)] < 0 {
                declare(vb, in: s)
                evalOp(JustEvalSub.varObject, pushes: 1)
                emitInit(vb)
            }
        }
    }

    /// Sloppy eval code: an Annex B twin (global = the caller's variable environment, or a caller binding). TOS is
    /// the function. Returns false when `twin` is an ordinary local (the caller stores it).
    func storeEvalTwin(_ twin: Int32) throws -> Bool {
        if fn === evalFn, let e = evalEnvMap[twin] { op(.putVarRef, JustLOps(e), pops: 1); return true }
        guard bflags(twin) & BF.global != 0 else { return false }
        let a = sc.bindings[Int(twin)].name
        let r = try wrapGlobalName(a, twin)
        try emitStore(r, 0, keep: false)
        return true
    }
    /// A global name of eval code as a reference (through the caller's object environments).
    func wrapGlobalName(_ a: JustAtom, _ b: Int32) throws -> ERef {
        let hops = sc.evalHopBindings(b)
        if hops.isEmpty { return .global(a, b) }
        var mask: Int32 = 0
        for (i, h) in hops.enumerated() {
            try loadObjectBinding(h)
            if sc.bindings[Int(h)].spare == JustEvalItemKind.withObject && i < 23 { mask |= 1 << Int32(i) }
        }
        let tmp = fn.newLocal()
        evalOp(JustEvalSub.find, Int32(bitPattern: a), Int32(hops.count) | mask << 8, pops: hops.count, pushes: 1)
        putLocal(tmp)
        return .dynamic(a, tmp, -1, .global(a, b))
    }

    // MARK: Direct eval sites

    /// The closure variable that hands binding `b` to an environment stub created in the current function.
    private func stubCV(_ b: Int32) throws -> JustClosureVar {
        if fn === evalFn, let e = evalEnvMap[b] { return JustClosureVar(isLocal: false, isArg: false, index: e) }
        if fn.rec >= 0 && sc.fnOf(binding: b) == fn.rec && slotOf[Int(b)] >= 0 {
            return JustClosureVar(isLocal: true, isArg: isArgBinding(b), index: slotOf[Int(b)])
        }
        let ci = fn.rec >= 0 ? sc.closureIndex(of: b, in: fn.rec) : -1
        guard ci >= 0 else { throw unsupported("an eval-visible binding out of reach (CORE-21)") }
        return JustClosureVar(isLocal: false, isArg: false, index: ci)
    }

    private func itemKind(_ b: Int32) -> UInt8 {
        switch bkind(b) {
        case BK.objectEnv: return sc.bindings[Int(b)].spare
        case BK.let: return JustEvalItemKind.letDecl
        case BK.const: return JustEvalItemKind.constDecl
        case BK.class: return JustEvalItemKind.classDecl
        case BK.fnSelf: return JustEvalItemKind.fnSelf
        case BK.classInner: return JustEvalItemKind.classInner
        case BK.catchParam where sc.bindings[Int(b)].flags & BF.fromPattern == 0:
            return JustEvalItemKind.simpleCatch
        default: return JustEvalItemKind.binding
        }
    }

    /// `eval(args)` at a PARSE-12 site.
    func directEvalCall(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        guard let site = sc.dyn.site(forCall: id), let binds = sc.siteBindings[id] else { throw unsupported("eval site") }
        JustEmitter.dynamicCompiled += 1
        var env = JustEvalEnv()
        var cvs: [JustClosureVar] = []
        var names = Set<JustAtom>()
        for (it, b) in zip(sc.dyn.siteItems(site), binds) where b >= 0 {
            let k = itemKind(b)
            let name = JustEvalItemKind.isObject(k) ? 0 : sc.bindings[Int(b)].name
            if name != 0 { if names.contains(name) { continue }; names.insert(name) }
            env.items.append(JustEvalItem(name: name, kind: k, region: it.region))
            cvs.append(try stubCV(b))
        }
        for b in sc.sitePrivateBindings[id] ?? [] {
            let name = sc.bindings[Int(b)].name
            let kind = privateMethodBindings.contains(b) ? JustEvalItemKind.privateMethod : JustEvalItemKind.privateField
            names.insert(name)
            env.items.append(JustEvalItem(name: name, kind: kind, region: 2))
            cvs.append(try stubCV(b))
        }
        let inheritsVarEnv = site.varEnv == .inherited
        if evalFn != nil {                                                   // eval code: the caller's caller too
            for (i, oit) in evalOuter.items.enumerated()
                where oit.kind != JustEvalItemKind.homeObject && !JustEvalItemKind.isDerivedBinding(oit.kind) {
                if oit.name != 0 { if names.contains(oit.name) { continue }; names.insert(oit.name) }
                env.items.append(JustEvalItem(name: oit.name, kind: oit.kind, region: inheritsVarEnv ? oit.region : 2))
                cvs.append(try stubCV(sc.evalSeedB[i]))
            }
        }
        env.varEnv = inheritsVarEnv ? evalOuter.varEnv : site.varEnv
        env.strict = site.flags & DynSiteFlag.strict != 0
        let g = fn.rec >= 0 ? sc.fns[Int(fn.rec)].thisFn : 0
        let owner = sc.fns[Int(g)]
        let ownerIsFunction = owner.flags & SFF.program == 0
        env.inFunction = ownerIsFunction || evalOuter.inFunction
        env.inFieldInit = owner.flags & SFF.fieldInit != 0 || (!ownerIsFunction && evalOuter.inFieldInit)
        env.inDerivedCtor = sc.isDerivedThisOwner(g)
        if env.inDerivedCtor {
            // Reading this or running super() in eval must use the live constructor cell.
            env.items.append(JustEvalItem(name: 0, kind: JustEvalItemKind.derivedThis, region: 2))
            cvs.append(try stubCV(owner.thisB))
            env.items.append(JustEvalItem(name: 0, kind: JustEvalItemKind.derivedCallee, region: 2))
            cvs.append(try stubCV(owner.activeB))
        }
        if owner.homeB >= 0 {
            env.inMethod = true
            env.items.append(JustEvalItem(name: 0, kind: JustEvalItemKind.homeObject, region: 2))
            cvs.append(try stubCV(owner.homeB))
        }
        // The environment stub.
        let parent = fn!
        let stub = EFn(funcIndex: -1, rec: -1, parent: parent, isArrow: true, isGlobal: false, isStrict: true, name: "eval")
        stub.noPrototype = true
        stub.extraCVs = cvs
        var info = JustFunctionInfo(kind: JustFnKind.arrow, flags: JustFnFlags.strict)
        let (consts, count) = env.encode()
        info.consts = consts; info.constCount = count
        let code = try finish(stub, info: info)
        fn = parent
        let k = parent.children.count
        parent.children.append(code)
        op(.fclosure, JustLOps(Int32(k)), pushes: 1)
        // this, new.target
        if env.inDerivedCtor { pushUndef() } else { try evalSiteThis() }
        try evalSiteNewTarget()
        // receiver + callee
        let callee = NodeID(n.a)
        if kind(callee) == .identifier {
            let r = try resolve(callee, callee: true)
            if case .dynamic(_, _, let tt, _) = r { loadLocSlot(tt, borrowable: false) } else { pushUndef() }
            emitLoad(r, callee)
        } else {
            pushUndef()
            try expr(callee, value: true)
        }
        let args = ast.listBC(id)
        if site.flags & DynSiteFlag.spreadArgs != 0 {
            try emitSpreadList(args)
            pat(JustPatSub.apply, JustPatSub.applyDirectEval, pops: 6, pushes: 1)
        } else {
            for a in ast.items(args) { try expr(a, value: true) }
            evalOp(JustEvalSub.direct, Int32(args.count), pops: Int(args.count) + 5, pushes: 1)
        }
        if !value { drop() }
    }

    private func evalSiteThis() throws {
        if fn.isArrow && fn.rec >= 0 {
            let g = sc.fns[Int(fn.rec)].thisFn
            let tb = sc.fns[Int(g)].thisB
            if fn === evalFn || g == fn.rec { pushThis(); return }
            if tb >= 0, let e = evalEnvMap[tb], fn === evalFn { op(.getVarRef, JustLOps(e), pushes: 1); return }
            let ci = tb >= 0 ? sc.closureIndex(of: tb, in: fn.rec) : -1
            guard ci >= 0 else { throw unsupported("this of an arrow's direct eval") }
            op(.getVarRef, JustLOps(ci), pushes: 1)
            return
        }
        pushThis()
    }

    private func evalSiteNewTarget() throws {
        if fn === evalFn { op(.getVarRef, JustLOps(evalNTIndex), pushes: 1); return }
        if fn.isGlobal || fn.rec < 0 { pushUndef(); return }
        if !fn.isArrow { clsOp(JustClassSub.newTarget, pushes: 1); return }
        let g = sc.fns[Int(fn.rec)].thisFn
        let nb = sc.fns[Int(g)].newTargetB
        let ci = nb >= 0 ? sc.closureIndex(of: nb, in: fn.rec) : -1
        if ci >= 0 { op(.getVarRef, JustLOps(ci), pushes: 1) } else { pushUndef() }
    }

    // MARK: Eval code

    /// Compile eval code (`ast.funcs[0]`, ProgramKind.eval) against its caller environment `env`.
    func compileEval(env: JustEvalEnv) throws -> UnsafeMutablePointer<JustCode> {
        let pf = ast.funcs[0]
        let strict = pf.flags & FF.strict != 0 || env.strict
        let g = EFn(funcIndex: 0, rec: 0, parent: nil, isArrow: false, isGlobal: true, isStrict: strict, name: "eval")
        fn = g
        evalFn = g
        evalOuter = env
        for (i, b) in sc.evalSeedB.enumerated() where evalEnvMap[b] == nil { evalEnvMap[b] = Int32(i) }
        for (i, item) in env.items.enumerated() {
            if item.kind == JustEvalItemKind.privateMethod { privateMethodBindings.insert(sc.evalSeedB[i]) }
            if item.kind == JustEvalItemKind.homeObject { g.homeCV = Int32(i) }
        }
        evalNTIndex = Int32(env.items.count)
        g.extraCVs = env.items.indices.map { JustClosureVar(isLocal: false, isArg: false, index: Int32($0)) }
            + [JustClosureVar(isLocal: false, isArg: false, index: -1)]
        let top = enterScope()
        g.completion = g.newLocal()
        let rec = sc.fns[0]
        if rec.thisB >= 0 && evalEnvMap[rec.thisB] == nil {
            declare(rec.thisB, in: top); pushThis(); emitInit(rec.thisB)
        }
        if rec.homeB >= 0 {
            declare(rec.homeB, in: top)
            op(.getVarRef, JustLOps(g.homeCV), pushes: 1)
            emitInit(rec.homeB)
        }
        if rec.newTargetB >= 0 && slotOf[Int(rec.newTargetB)] < 0 {
            declare(rec.newTargetB, in: top); op(.getVarRef, JustLOps(evalNTIndex), pushes: 1); emitInit(rec.newTargetB)
        }
        let fnDecls = functionDecls(pf.body)
        if strict {
            var vars: [NodeID] = []
            varIdents(pf.body, into: &vars)
            for v in vars { let b = declared(v); if b >= 0 { declare(b, in: top) } }
            for d in fnDecls { let b = declared(ast.funcs[Int(node(d).a)].name); if b >= 0 { declare(b, in: top) } }
            for t in lexicalIdents(pf.body) { let b = declared(t); if b >= 0 { declare(b, in: top) } }
            initTDZ(top)
            for d in fnDecls { try hoistLocal(d) }
        } else {
            var vars: [NodeID] = []
            varIdents(pf.body, into: &vars)
            for v in vars { let a = sc.atomOf(v); if !evalVarNames.contains(a) { evalVarNames.append(a) } }
            for d in fnDecls {
                let a = sc.atomOf(ast.funcs[Int(node(d).a)].name)
                if !evalFuncNames.contains(a) { evalFuncNames.append(a) }
            }
            for t in annexBTwins(pf.body) { let a = sc.bindings[Int(t)].name; if !evalAnnexBNames.contains(a) { evalAnnexBNames.append(a) } }
            for t in lexicalIdents(pf.body) { let b = declared(t); if b >= 0 { declare(b, in: top) } }
            initTDZ(top)
            // Function declarations: into the caller's variable environment (EvalDeclarationInstantiation made them).
            for d in fnDecls {
                let nm = ast.funcs[Int(node(d).a)].name
                let k = try compileChild(d)
                op(.fclosure, JustLOps(Int32(k)), pushes: 1)
                try emitStore(try declTarget(nm), nm, keep: false)
            }
        }
        try stmtList(pf.body, completion: true)
        loadLocSlot(g.completion, borrowable: false)
        ret()
        var info = JustFunctionInfo(kind: JustFnKind.script, flags: strict ? JustFnFlags.strict : 0)
        fillInfo(&info, pf)
        return try finish(g, info: info)
    }
}
