// EmitFunc.swift — PARSE-15: the program and function compiles, `JustFunctionInfo` (D12, JUST_PORT.md §2.10) and
// the hand-off to PARSE-14's backend (`JustLowerCore.finish`).
//
// Function entry = FunctionDeclarationInstantiation in the prototype's order: parameters (argument slots), the hidden
// `this` an arrow inside captures, vars, top-level function declarations, top-level lexicals, TDZ init, hoisted
// closures; then `initialYield` (generators) or `asyncStart` + one region over the body (async). Global code: the
// completion local, the hidden `this`, `defineFunc` per top-level function and `defineVar` per var name.

nonisolated extension JustEmitter {

    /// Compile the program (`ast.funcs[0]`). Returns the script's code.
    func compileProgram() throws -> UnsafeMutablePointer<JustCode> {
        let pf = ast.funcs[0]
        guard ProgramKind(rawValue: node(ast.root).op) == .script else { throw unsupported("module / eval / Function body code") }
        let strict = pf.flags & FF.strict != 0
        let g = EFn(funcIndex: 0, rec: 0, parent: nil, isArrow: false, isGlobal: true, isStrict: strict, name: "?")
        fn = g
        let top = enterScope()                         // block bindings of global code live under it; top-level names are globals
        g.completion = g.newLocal()
        let thisB = sc.fns[0].thisB
        if thisB >= 0 { declare(thisB, in: top); pushThis(); emitInit(thisB) }
        // The declaration metadata is checked before the script's first instruction.
        let declarations = functionDecls(pf.body)
        var bindings = JustScriptBindings()
        for f in declarations {
            let name = sc.atomOf(ast.funcs[Int(node(f).a)].name)
            if !bindings.functions.contains(name) { bindings.functions.append(name) }
            let k = try compileChild(f)
            op(.fclosure, JustLOps(Int32(k)), pushes: 1)
            op(.defineFunc, JustLOps(Int32(bitPattern: name)), pops: 1)
        }
        var vars: [NodeID] = []
        varIdents(pf.body, into: &vars)
        for v in vars {
            let name = sc.atomOf(v)
            if !bindings.vars.contains(name) { bindings.vars.append(name) }
        }
        for t in lexicalIdents(pf.body) {
            let name = sc.atomOf(t)
            lexicalNames.append(atomName(name))
            bindings.lexicals.append(.init(name: name, writable: bkind(sc.target(t, in: 0)) != BK.const))
        }
        for name in bindings.vars { op(.defineVar, JustLOps(Int32(bitPattern: name))) }
        for name in annexBGlobalNames(pf.body) where !bindings.vars.contains(name) && !bindings.functions.contains(name) {
            evalOp(JustEvalSub.defineAnnexBGlobal, Int32(bitPattern: name))
        }
        try stmtList(pf.body, completion: true)
        loadLocSlot(g.completion, borrowable: false)
        ret()
        var info = JustFunctionInfo(kind: JustFnKind.script, flags: strict ? JustFnFlags.strict : 0)
        fillInfo(&info, pf)
        let code = try finish(g, info: info)
        bindings.install(on: code)
        return code
    }

    /// Compile a nested function (a `function` node); returns its child index in the current function.
    func compileChild(_ fnNode: NodeID) throws -> Int {
        let fi = node(fnNode).a
        let f = ast.funcs[Int(fi)]
        let syntax = FuncSyntax(rawValue: f.syntax) ?? .declaration
        let pendingClass = classPending; classPending = nil                    // PARSE-19
        guard syntax == .declaration || syntax == .expression || syntax == .arrow || pendingClass != nil else { throw unsupported("method / accessor / class function") }
        if f.flags & FF.lazy != 0 { throw unsupported("lazy function body (PARSE-13)") }
        let isArrow = f.flags & FF.arrow != 0, isGen = f.flags & FF.generator != 0, isAsync = f.flags & FF.async != 0
        let parent = fn!
        let strict = f.flags & FF.strict != 0
        let name = f.name != 0 ? sc.atomOf(f.name) : 0
        let c = EFn(funcIndex: fi, rec: f.scope, parent: parent, isArrow: isArrow, isGlobal: false, isStrict: strict,
                    name: name != 0 ? atomName(name) : "?")
        let isAsyncGen = isGen && isAsync                  // PARSE-20: a generator whose suspensions are asyncOp's
        c.isGenerator = isGen; c.isAsync = isAsync && !isGen; c.isAsyncGenerator = isAsyncGen
        c.cls = pendingClass
        fn = c
        defer { fn = parent }
        let s = enterScope()
        if c.cls != nil { try classPrologue(f, s) }                             // PARSE-19 (EmitClassFunc.swift)
        // Parameters: identifiers in argument slots; patterns, defaults, rest, `arguments` (PARSE-18, EmitParams.swift).
        let plan = try paramPrologue(fnNode, s)
        c.argCount = plan.argCount
        // The hidden `this` the arrows inside capture.
        let rec = sc.fns[Int(f.scope)]
        if !isArrow, rec.thisB >= 0, slotOf[Int(rec.thisB)] < 0 { declare(rec.thisB, in: s); pushThis(); emitInit(rec.thisB) }
        // The hidden `new.target` the arrows inside capture (PARSE-16; PARSE-19: a class may have declared it already).
        if !isArrow, rec.newTargetB >= 0, slotOf[Int(rec.newTargetB)] < 0 {
            declare(rec.newTargetB, in: s); op(.newTargetOp, pushes: 1); emitInit(rec.newTargetB)
        }
        createVarObjects(f.scope, in: s)                                        // CORE-21 (EmitEval.swift)
        let expressionBody = f.flags & FF.expressionBody != 0
        var fns: [NodeID] = []
        if !expressionBody {
            var vars: [NodeID] = []
            varIdents(f.body, into: &vars)
            for v in vars { let b = declared(v); if b >= 0 { declare(b, in: s) } }
            declareAnnexBTwins(f.body, in: s)                                          // PARSE-17
            fns = functionDecls(f.body)
            for d in fns { let b = declared(ast.funcs[Int(node(d).a)].name); if b >= 0 { declare(b, in: s) } }
            for t in lexicalIdents(f.body) { let b = declared(t); if b >= 0 { declare(b, in: s) } }
        }
        initTDZ(s)
        if !c.isAsync { try emitParamInit(plan, fnNode) }
        for d in fns { try hoistLocal(d) }
        if isAsyncGen { asyncOp(JustAsyncSub.agStart) } else if isGen { op(.initialYield) }
        var asyncRegion: Int32 = -1
        let lReject = newLabel()
        if c.isAsync {
            c.promiseLoc = c.newLocal()
            op(.asyncStart, JustLOps(c.promiseLoc))
            asyncRegion = tryBegin(handler: lReject)
            try emitParamInit(plan, fnNode)
        }
        if expressionBody {
            for e in ast.items(f.body) { try returnValue(e) }
        } else {
            try stmtList(f.body, completion: false)
        }
        if fn.reachable { retUndef() }
        if c.isAsync {
            tryEnd(asyncRegion)
            bind(lReject)                                  // [exception] -> reject the promise, return it
            loadRaw(c.promiseLoc); op(.asyncReject, pops: 2, pushes: 1); rawRet()
        }
        if c.derivedReturnLabel >= 0 {
            // [[Construct]] validates a completed return after all constructor body handlers and finally blocks.
            bind(c.derivedReturnLabel)
            derivedReturnCheck()
            rawRet()
        }
        let k = parent.children.count
        let jk = isAsyncGen ? JustFnKind.asyncGenerator : isGen ? JustFnKind.generator : isAsync ? (isArrow ? JustFnKind.asyncArrow : JustFnKind.async)
            : isArrow ? JustFnKind.arrow : JustFnKind.normal
        var info = JustFunctionInfo(kind: jk, flags: strict ? JustFnFlags.strict : 0)
        fillInfo(&info, f)
        info.nameAtom = name
        if c.cls != nil { classInfo(&info, c) }                                 // PARSE-19
        let code = try finish(c, info: info)
        parent.children.append(code)
        return k
    }

    /// The cold facts every function carries (D12). Only `strict`, `hasPrototype` and `nameAtom` reach the passes;
    /// the facts the emitter does not compile (eval, with, mapped arguments) are left clear so lowering is unchanged.
    func fillInfo(_ info: inout JustFunctionInfo, _ f: ASTFunc) {
        info.length = f.length
        info.srcStart = f.srcStart
        info.srcEnd = f.srcEnd
        if let source { info.source = justSourceRetain(source) }      // PARSE-21
        if f.flags & FF.usesThis != 0 { info.flags |= JustFnFlags.usesThis }
        if f.flags & FF.simpleParams != 0 || f.params.count == 0 { info.flags |= JustFnFlags.simpleParams }
        if f.flags & FF.isPIFE != 0 { info.flags |= JustFnFlags.isPIFE }
        if f.flags & FF.usesSuperProperty != 0 { info.flags |= JustFnFlags.needsHomeObject }
    }

    /// Resolve labels, run the peephole and the backend, make the code.
    func finish(_ f: EFn, info: JustFunctionInfo) throws -> UnsafeMutablePointer<JustCode> {
        // A label bound after the last instruction (dead end): give it an instruction to land on.
        if f.labelPC.contains(f.insns.count) || f.insns.isEmpty { f.reachable = true; let saved = fn; fn = f; retUndef(); fn = saved }
        for i in f.insns.indices where f.insns[i].targetPC >= 0 {
            let p = f.labelPC[f.insns[i].targetPC]
            precondition(p >= 0, "unbound label")
            f.insns[i].targetPC = p
        }
        let insns = JustCompiler.peephole(f.insns)
        var info = info
        if f.isStrict { info.flags |= JustFnFlags.strict }
        if !f.isArrow && !f.isGlobal && !f.isGenerator && !f.isAsync && !f.noPrototype { info.flags |= JustFnFlags.hasPrototype }
        // Closure variables from PARSE-11's chains: the parent's slot (local / argument) or its own closure variable.
        if f.parent != nil && f.rec >= 0 {
            let r = sc.fns[Int(f.rec)]
            for i in 0..<r.cvCount {
                let cv = sc.cvs[Int(r.cvStart + i)]
                if cv.isLocal, f.parent === moduleFn, let e = moduleEnv[cv.outer] {      // PARSE-20: a module cell
                    f.closureVars.append(JustClosureVar(isLocal: false, isArg: false, index: e))
                } else if cv.isLocal, f.parent === evalFn, let e = evalEnvMap[cv.outer] {  // CORE-21: a caller binding
                    f.closureVars.append(JustClosureVar(isLocal: false, isArg: false, index: e))
                } else if cv.isLocal {
                    let slot = slotOf[Int(cv.outer)]
                    guard slot >= 0 else { throw unsupported("a captured binding with no slot") }
                    f.closureVars.append(JustClosureVar(isLocal: true, isArg: isArgBinding(cv.outer), index: slot))
                } else {
                    f.closureVars.append(JustClosureVar(isLocal: false, isArg: false, index: cv.outer))
                }
            }
        }
        f.closureVars += f.extraCVs                                             // PARSE-19
        let children = f.children
        let code: UnsafeMutablePointer<JustCode> = try insns.withUnsafeBufferPointer { ib in
            try children.withUnsafeBufferPointer { cb in
                try f.closureVars.withUnsafeBufferPointer { vb in
                    var meta = JustLowerMeta()
                    meta.argCount = f.argCount
                    meta.varCount = f.nLocals
                    meta.stackSize = Int32(f.maxDepth + 1)
                    meta.icCount = f.icCount
                    meta.children = cb.baseAddress; meta.childCount = Int32(cb.count)
                    meta.closureVars = vb.baseAddress; meta.closureVarCount = Int32(vb.count)
                    return try JustLowerCore.finish(heap, insns: ib, labels: UnsafeBufferPointer(start: nil, count: 0),
                                                    info: info, meta: meta, flags: flags, stats: &stats, sites: f.pos.sites)
                }
            }
        }
        if !f.templateSites.isEmpty {
            let sites = UnsafeMutablePointer<JustTemplateSite>.allocate(capacity: f.templateSites.count)
            for (index, site) in f.templateSites.enumerated() {
                let elements = UnsafeMutablePointer<JustTemplateElement>.allocate(capacity: site.count)
                site.withUnsafeBufferPointer { elements.initialize(from: $0.baseAddress!, count: $0.count) }
                sites.advanced(by: index).initialize(to: JustTemplateSite(elements: UnsafePointer(elements), count: site.count))
            }
            code.pointee.info.templateSites = sites
            code.pointee.info.templateSiteCount = f.templateSites.count
        }
        if dump { dumpText += justDisassemble(code, name: f.name) + "\n" }
        return code
    }
}
