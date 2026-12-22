// ScopeEval.swift — CORE-21: the PARSE-11 half of direct eval and `with` (docs/JUST_PARSER.md §10, VM/Eval.swift).
//
//   * Object environments get hidden bindings (BK.objectEnv, name 0, `spare` = JustEvalItemKind): the object of a
//     `with` (declared in the with scope), the var object of a sloppy function whose body has a direct eval (its var
//     scope) and the one of a direct eval in its formal parameters (its parameter scope). `dynObjB` maps PARSE-12's
//     object bindings to them; a reference whose lookup crosses them (RW.dynamic) captures them like any binding.
//   * A direct-eval site records the PARSE-11 binding of each PARSE-12 item (`siteBindings`), captured into the
//     calling function: the emitter hands them to the eval code as the closure variables of an environment stub.
//   * Eval code is analyzed against its caller's environment (`evalEnv`): the items are declared as "seed" bindings
//     in a scope above the program scope, so the eval code's references to them are ordinary closure accesses. A
//     sloppy eval's top-level vars and functions are BF.global (the caller's variable environment: the global
//     object or the var object, both reached by name), except names of the caller's declarative var bindings.

nonisolated extension JustScopes {

    /// Eval code: declare the caller environment's items in a scope above the program scope. Returns that scope.
    func declareEvalSeeds(_ root: NodeID, strict: Bool) -> Int32 {
        let env = evalEnv ?? JustEvalEnv()
        evalSloppy = !strict && !env.strict
        let s0 = openScope(SK.evalEnv, node: root)
        evalSeedScope = s0
        for it in env.items {
            let b: Int32
            if JustEvalItemKind.isObject(it.kind) {
                b = declare(0, BK.objectEnv, in: s0, decl: 0, flags: BF.initialized)
                bindings[Int(b)].spare = it.kind
            } else {
                let k: UInt8
                switch it.kind {
                case JustEvalItemKind.letDecl: k = BK.let
                case JustEvalItemKind.constDecl: k = BK.const
                case JustEvalItemKind.classDecl: k = BK.class
                case JustEvalItemKind.fnSelf: k = BK.fnSelf
                case JustEvalItemKind.classInner: k = BK.classInner
                case JustEvalItemKind.privateField, JustEvalItemKind.privateMethod: k = BK.privateName
                case JustEvalItemKind.homeObject: k = BK.homeObject
                case JustEvalItemKind.derivedThis: k = BK.this
                case JustEvalItemKind.derivedCallee: k = BK.activeFunction
                default: k = BK.var
                }
                b = declare(it.name, k, in: s0, decl: 0, flags: BF.initialized)
                if it.kind == JustEvalItemKind.derivedThis { fns[0].thisB = b }
                if it.kind == JustEvalItemKind.derivedCallee { fns[0].activeB = b }
                // A sloppy var declaration retains a variable-environment binding, but its initializer and
                // subsequent references resolve to the intervening simple catch parameter (Annex B).
                if it.region == 1 || (it.region == 0 && it.kind == JustEvalItemKind.simpleCatch) {
                    evalRegion1[it.name] = b
                }
            }
            if evalSeedIndex[b] == nil { evalSeedIndex[b] = Int32(evalSeedB.count) }
            evalSeedB.append(b)
        }
        return s0
    }

    /// The hidden var object(s) PARSE-12 made for function `fi` (sloppy, direct eval in its body / parameters).
    func declareVarObject(_ fi: Int32, in s: Int32, params: Bool) {
        guard let df = dynFnOf[fi] else { return }
        let d = dyn.funcs[Int(df)]
        let db = params ? d.argVarObject : d.varObject
        if db < 0 || dynObjB[Int(db)] >= 0 { return }
        let b = declare(0, BK.objectEnv, in: s, decl: 0, flags: BF.initialized)
        bindings[Int(b)].spare = params ? JustEvalItemKind.argVarObject : JustEvalItemKind.varObject
        dynObjB[Int(db)] = b
    }

    /// The hidden binding of a `with` statement's object (scope `s` = the with scope).
    func declareWithObject(_ s: Int32) {
        let ds = dynScope(s)
        if ds < 0 { return }
        let db = dyn.scopes[Int(ds)].dynBinding
        if db < 0 { return }
        let b = declare(0, BK.objectEnv, in: s, decl: 0, flags: BF.initialized)
        bindings[Int(b)].spare = JustEvalItemKind.withObject
        dynObjB[Int(db)] = b
    }

    /// The binding of a `with` statement (its hidden object), or -1.
    func withObjectBinding(_ withNode: NodeID) -> Int32 {
        let s = scopeOf(withNode)
        if s < 0 { return -1 }
        var b = scopes[Int(s)].first
        while b >= 0 { if bindings[Int(b)].kind == BK.objectEnv { return b }; b = bindings[Int(b)].next }
        return -1
    }
    /// The hidden var object binding of function record `r` (`params`: the parameter one), or -1.
    func varObjectBinding(_ r: Int32, params: Bool) -> Int32 {
        let f = fns[Int(r)]
        let s = params ? f.paramScope : f.varScope
        if s < 0 { return -1 }
        let want = params ? JustEvalItemKind.argVarObject : JustEvalItemKind.varObject
        var b = scopes[Int(s)].first
        while b >= 0 {
            if bindings[Int(b)].kind == BK.objectEnv && bindings[Int(b)].spare == want { return b }
            b = bindings[Int(b)].next
        }
        return -1
    }

    /// A direct eval in the current function: the PARSE-11 binding of each item of its site, captured here.
    func evalSiteItems(_ call: NodeID) {
        guard let site = dyn.site(forCall: call) else { return }
        var out: [Int32] = []
        for it in dyn.siteItems(site) {
            var b: Int32 = -1
            if it.flags & DynItemFlag.objectEnv != 0 {
                b = dynObjB[Int(it.binding)]
            } else {
                b = visible(UInt32(bitPattern: it.name))
                while b >= 0 && dynBinding(b) != it.binding { b = bindings[Int(b)].prev }
            }
            if b >= 0 && bindings[Int(b)].flags & BF.global != 0 { b = -1 }
            if b >= 0 && scopes[Int(bindings[Int(b)].scope)].fn != cf { _ = capture(b, into: cf) }
            out.append(b)
        }
        siteBindings[call] = out
        if site.privCount > 0 {
            let names = dyn.privNames[Int(site.privStart)..<Int(site.privStart + site.privCount)]
            sitePrivateBindings[call] = names.compactMap { name in
                let b = visible(JustAtom(bitPattern: name))
                guard b >= 0, bindings[Int(b)].kind == BK.privateName else { return nil }
                if scopes[Int(bindings[Int(b)].scope)].fn != cf { _ = capture(b, into: cf) }
                return b
            }
        }
        // Inside eval code: the caller environment is passed on too.
        if evalSeedScope >= 0 && cf != 0 { for b in evalSeedB { _ = capture(b, into: cf) } }
    }

    /// A reference that may be resolved by name at run time: the object environments it passes must be reachable
    /// from the current function (PARSE-12 hops; in eval code, the caller's object environments inside the target).
    func dynamicCaptures(_ id: NodeID, _ b: Int32) {
        for hb in hopBindings(id) where scopes[Int(bindings[Int(hb)].scope)].fn != cf { _ = capture(hb, into: cf) }
        if cf != 0 { for hb in evalHopBindings(b) { _ = capture(hb, into: cf) } }
    }

    /// PARSE-12's object hops of reference `id` as PARSE-11 bindings, innermost first.
    func hopBindings(_ id: NodeID) -> [Int32] {
        guard !dynObjB.isEmpty, let r = dyn.ref(forNode: id) else { return [] }
        var out: [Int32] = []
        for h in dyn.hops[Int(r.hopStart) ..< Int(r.hopStart + r.hopCount)] {
            let b = dynObjB[Int(h)]
            if b >= 0 { out.append(b) }
        }
        return out
    }
    /// Eval code: the caller's object environments a reference resolving to binding `b` crosses (all of them for a
    /// name with no binding / a global one, the ones inside a seed's for a seed), innermost first.
    func evalHopBindings(_ b: Int32) -> [Int32] {
        if evalSeedScope < 0 { return [] }
        var k = evalSeedB.count
        if b >= 0 && bindings[Int(b)].flags & BF.global == 0 {
            guard bindings[Int(b)].scope == evalSeedScope, let i = evalSeedIndex[b] else { return [] }
            k = Int(i)
        }
        var out: [Int32] = []
        for j in 0..<k where bindings[Int(evalSeedB[j])].kind == BK.objectEnv { out.append(evalSeedB[j]) }
        return out
    }
}
