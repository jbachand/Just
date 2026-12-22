// ScopeTable.swift — PARSE-11: the name table, scopes and bindings, resolution, closure-variable chains and the
// hidden `this` / `arguments` / `new.target` / super bindings (see Scope.swift).
//
// Resolution is O(1): the name table maps an atom to the innermost VISIBLE binding of that name (a scope's bindings
// are pushed when the walk enters it and popped when it leaves; `JustBindingRec.prev` is the binding it shadows).
// Hoisting is what makes this exact: every binding of a scope (vars of a function, lexicals of a block) is declared
// at the scope's entry, before any access in it is resolved.

nonisolated extension JustScopes {

    // MARK: Name table (open addressing on atoms; atom 0 is never a name)

    @inline(__always) func ntSlot(_ a: JustAtom) -> Int {
        var i = Int(truncatingIfNeeded: a &* 0x9E37_79B1) & ntMask
        while true {
            let k = ntKeys[i]
            if k == a || k == 0 { return i }
            i = (i &+ 1) & ntMask
        }
    }
    @inline(__always) func visible(_ a: JustAtom) -> Int32 {
        let i = ntSlot(a)
        return ntKeys[i] == a ? ntVals[i] : -1
    }
    /// Make binding `b` the visible one for its name.
    @inline(__always) func push(_ b: Int32) {
        let a = bindings[Int(b)].name
        var i = ntSlot(a)
        if ntKeys[i] == 0 {
            if (ntUsed + 1) * 2 > ntMask { ntGrow(); i = ntSlot(a) }
            ntKeys[i] = a; ntVals[i] = -1; ntUsed += 1
        }
        bindings[Int(b)].prev = ntVals[i]
        ntVals[i] = b
    }
    private func ntGrow() {
        let ok = ntKeys, ov = ntVals, n = ntMask + 1
        ntMask = ntMask * 2 + 1
        ntKeys = .allocate(capacity: ntMask + 1); ntKeys.initialize(repeating: 0, count: ntMask + 1)
        ntVals = .allocate(capacity: ntMask + 1)
        for j in 0..<n where ok[j] != 0 { let i = ntSlot(ok[j]); ntKeys[i] = ok[j]; ntVals[i] = ov[j] }
        ok.deallocate(); ov.deallocate()
    }

    // MARK: Scopes and bindings

    /// Open a scope (current function, parent = the current scope) and make it current.
    func openScope(_ kind: UInt8, node: NodeID) -> Int32 {
        var r = JustScopeRec()
        r.parent = cs; r.fn = cf; r.node = node; r.kind = kind
        r.depth = cs >= 0 ? scopes[Int(cs)].depth + 1 : 0
        let s = Int32(scopes.count)
        scopes.append(r)
        cs = s
        return s
    }
    /// Leave the current scope: its names stop being visible.
    func closeScope(_ s: Int32) {
        var b = scopes[Int(s)].first
        while b >= 0 {
            let r = bindings[Int(b)]
            if r.name != 0 { let i = ntSlot(r.name); ntVals[i] = r.prev }
            b = r.next
        }
        cs = scopes[Int(s)].parent
    }
    /// Declare `name` in scope `s` (visible at once). A second declaration of a name in the same scope returns the
    /// first binding (var / function merging, sloppy duplicate parameters, invalid redeclarations PARSE-10 rejects).
    @discardableResult
    func declare(_ name: JustAtom, _ kind: UInt8, in s: Int32, decl: NodeID, flags: UInt16 = 0) -> Int32 {
        let b = declareBinding(name, kind, in: s, decl: decl, flags: flags)
        if decl != 0 && ast.nodes.base[Int(decl)].kind == .identifier {
            res[Int(decl)] = RW.decl | (bindings[Int(b)].flags & BF.global != 0 ? RW.global : 0) | UInt32(b + 1)
        }
        return b
    }
    private func declareBinding(_ name: JustAtom, _ kind: UInt8, in s: Int32, decl: NodeID, flags: UInt16) -> Int32 {
        if name != 0 {
            // A sloppy eval initializes the caller's existing variable binding or a simple catch parameter
            // whose name shadows its var. EvalDeclarationInstantiation takes care of the outer var binding.
            if flags & BF.global != 0 && evalSloppy, let sb = evalRegion1[name] { return sb }
            let v = visible(name)
            if v >= 0 && bindings[Int(v)].scope == s { return v }
        }
        var r = JustBindingRec()
        r.name = name; r.kind = kind; r.flags = flags; r.scope = s; r.decl = decl
        r.next = scopes[Int(s)].first
        let b = Int32(bindings.count)
        bindings.append(r)
        capLast.append(0)
        scopes[Int(s)].first = b
        scopes[Int(s)].count += 1
        if name != 0 { push(b) }
        return b
    }
    @inline(__always) func atomOf(_ id: NodeID) -> JustAtom { UInt32(bitPattern: ast.nodes.base[Int(id)].a) }

    // MARK: Functions

    /// A new function record (the caller fills funcIndex / node / scopes).
    func newFn(funcIndex: Int32, node: NodeID, arrow: Bool) -> Int32 {
        var f = JustFnScope()
        f.funcIndex = funcIndex; f.node = node; f.parent = cf
        f.depth = cf >= 0 && fns.count > 0 ? fns[Int(cf)].depth + 1 : 0
        f.order = order; order += 1
        if arrow { f.flags |= SFF.arrow }
        let i: Int32
        if funcIndex >= 0 {
            i = funcIndex
            f.thisFn = arrow ? fns[Int(cf)].thisFn : i
            fns[Int(i)] = f
        } else {
            i = Int32(fns.count)
            f.thisFn = i
            fns.append(f)
        }
        return i
    }

    // MARK: Resolution

    /// Resolve identifier `id` (atom `a`) in the current function / scope and write its word. `write`: an
    /// assignment target (not its declaration); `decl`: the binding's own declaration / initialization.
    @discardableResult
    func resolve(_ id: NodeID, _ a: JustAtom, write: Bool = false, decl: Bool = false) -> Int32 {
        var b = visible(a)
        if a == argumentsAtom {
            b = argumentsTarget(b)
            // PERF-ARGUMENTS: an own-function plain read keeps the object elidable; anything else needs it.
            if b >= 0 && bindings[Int(b)].flags & BF.argumentsObject != 0 {
                let owner = scopes[Int(bindings[Int(b)].scope)].fn
                let dynamic = !dynMark.isEmpty && dynMark[Int(id)] & 1 != 0
                if write || decl || dynamic || owner != cf || bindings[Int(b)].kind != BK.arguments || !argsSafe.contains(id) {
                    fns[Int(owner)].flags |= SFF.argumentsEscape
                }
            }
        }
        var w: UInt32 = 0
        if !dynMark.isEmpty && dynMark[Int(id)] & 1 != 0 { w |= RW.dynamic }
        if b < 0 {
            if recordFree { noteFree(a, write: write) }       // PARSE-13: a free name of the preparsed body
            res[Int(id)] = w | RW.global
            if w & RW.dynamic != 0 || evalSeedScope >= 0 { dynamicCaptures(id, -1) }     // CORE-21
            return -1
        }
        let r = bindings[Int(b)]
        let owner = scopes[Int(r.scope)].fn
        var fl = r.flags
        if decl { w |= RW.decl } else { fl |= BF.referenced; if write { fl |= BF.assigned } }
        if r.flags & BF.global != 0 {
            w |= RW.global | UInt32(b + 1)
            if BK.tdzable(r.kind) && !decl && (owner != cf || r.flags & BF.initialized == 0) { w |= RW.tdz }
        } else if owner == cf {
            w |= UInt32(b + 1)
            if !decl && BK.tdzable(r.kind)
                && (r.flags & BF.initialized == 0 || scopes[Int(r.scope)].kind == SK.switch || r.kind == BK.import) {
                w |= RW.tdz; fl |= BF.needsTDZ
            }
        } else {
            w |= RW.closure | UInt32(capture(b, into: cf) + 1)
            if closureNeedsTDZ(r, owner) { w |= RW.tdz }
        }
        bindings[Int(b)].flags = fl | (bindings[Int(b)].flags & BF.captured)
        res[Int(id)] = w
        if w & RW.dynamic != 0 || evalSeedScope >= 0 { dynamicCaptures(id, b) }          // CORE-21
        return b
    }

    /// A closure access to `r` (owned by function `owner`) checks the TDZ when the binding can still be
    /// uninitialized while the closure runs: lexicals and imports always, parameters only with parameter
    /// expressions, catch parameters only in a pattern.
    private func closureNeedsTDZ(_ r: JustBindingRec, _ owner: Int32) -> Bool {
        switch r.kind {
        case BK.let, BK.const, BK.class, BK.classInner, BK.import: return true
        case BK.param: return fns[Int(owner)].flags & SFF.paramScope != 0
        case BK.catchParam: return r.flags & BF.fromPattern != 0
        default: return false
        }
    }

    /// `arguments`: the visible binding if it belongs to the nearest non-arrow function (or a function inside it),
    /// else that function's implicit arguments object (created here), else whatever is outside (a global name).
    private func argumentsTarget(_ found: Int32) -> Int32 {
        let g = fns[Int(cf)].thisFn
        if found >= 0 && fns[Int(scopes[Int(bindings[Int(found)].scope)].fn)].depth >= fns[Int(g)].depth {
            let r = bindings[Int(found)]
            if r.kind == BK.var && scopes[Int(r.scope)].fn == g && r.scope == fns[Int(g)].varScope {
                bindings[Int(found)].flags |= BF.argumentsObject     // `var arguments` is the object's binding
                if fns[Int(g)].argumentsB < 0 { fns[Int(g)].argumentsB = found }
                useArguments(g)
            }
            return found
        }
        if !argumentsAllowed(g) { return found }
        return implicitArguments(g)
    }
    func argumentsAllowed(_ g: Int32) -> Bool {
        let f = fns[Int(g)]
        if f.flags & (SFF.fieldInit | SFF.program) != 0 { return f.flags & SFF.program != 0 && programIsFunction }
        return f.funcIndex >= 0 && ast.funcs[Int(f.funcIndex)].flags & FF.staticBlock == 0
    }
    /// The implicit arguments binding of `g` (in its parameter scope), created on first use.
    func implicitArguments(_ g: Int32) -> Int32 {
        if fns[Int(g)].argumentsB >= 0 && bindings[Int(fns[Int(g)].argumentsB)].kind == BK.arguments { return fns[Int(g)].argumentsB }
        let b = declare(argumentsAtom, BK.arguments, in: fns[Int(g)].paramScope, decl: 0,
                        flags: BF.initialized | BF.argumentsObject)
        if bindings[Int(b)].kind == BK.arguments { fns[Int(g)].argumentsB = b }
        useArguments(g)
        return b
    }
    private func useArguments(_ g: Int32) {
        var f = cf
        while true {
            fns[Int(f)].flags |= SFF.usesArguments
            if f == g || fns[Int(f)].parent < 0 { break }
            f = fns[Int(f)].parent
        }
        fns[Int(g)].flags |= SFF.needsArguments
    }

    /// The closure-variable index of binding `b` in function `f` (QuickJS get_closure_var: the parent's own
    /// closure variable first, so every function between owner and `f` carries it, appended in walk order).
    func capture(_ b: Int32, into f: Int32) -> Int32 {
        let last = capLast[Int(b)]
        if last >> 32 == UInt64(UInt32(bitPattern: f)) &+ 1 { return Int32(truncatingIfNeeded: last) }
        let local = captureSlow(b, into: f)
        capLast[Int(b)] = (UInt64(UInt32(bitPattern: f)) &+ 1) << 32 | UInt64(UInt32(bitPattern: local))
        return local
    }
    private func captureSlow(_ b: Int32, into f: Int32) -> Int32 {
        let key = UInt64(UInt32(bitPattern: f)) << 32 | UInt64(UInt32(bitPattern: b))
        var i = Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> 40) & cvMask
        while cvKeys[i] != 0 {
            if cvKeys[i] == key &+ 1 { return cvLocal[Int(cvVals[i])] }
            i = (i &+ 1) & cvMask
        }
        let p = fns[Int(f)].parent
        var rec = JustCVRec()
        rec.binding = b; rec.fn = f
        if scopes[Int(bindings[Int(b)].scope)].fn == p {
            bindings[Int(b)].flags |= BF.captured
            scopes[Int(bindings[Int(b)].scope)].flags |= SF.hasCaptured
            rec.isLocal = true; rec.outer = b
        } else {
            rec.outer = capture(b, into: p)
        }
        let local = fns[Int(f)].cvCount
        fns[Int(f)].cvCount += 1
        let ci = Int32(cvs.count)
        cvs.append(rec)
        cvLocal.append(local)
        // Insert (the slot may have moved if `capture(into: p)` grew the table).
        if (cvUsed + 1) * 2 > cvMask { cvGrow() }
        i = Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> 40) & cvMask
        while cvKeys[i] != 0 { i = (i &+ 1) & cvMask }
        cvKeys[i] = key &+ 1; cvVals[i] = ci; cvUsed += 1
        return local
    }
    private func cvGrow() {
        let ok = cvKeys, ov = cvVals, n = cvMask + 1
        cvMask = cvMask * 2 + 1
        cvKeys = .allocate(capacity: cvMask + 1); cvKeys.initialize(repeating: 0, count: cvMask + 1)
        cvVals = .allocate(capacity: cvMask + 1)
        for j in 0..<n where ok[j] != 0 {
            let key = ok[j] &- 1
            var i = Int(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) >> 40) & cvMask
            while cvKeys[i] != 0 { i = (i &+ 1) & cvMask }
            cvKeys[i] = ok[j]; cvVals[i] = ov[j]
        }
        ok.deallocate(); ov.deallocate()
    }

    // MARK: this / new.target / super

    /// Does this lexical-this owner use a derived constructor's mutable this binding?
    func isDerivedThisOwner(_ g: Int32) -> Bool {
        guard g >= 0 else { return false }
        if g == 0 { return evalEnv?.inDerivedCtor == true }
        let fi = fns[Int(g)].funcIndex
        guard fi >= 0 else { return false }
        let flags = ast.funcs[Int(fi)].flags
        return flags & (FF.classConstructor | FF.derived) == (FF.classConstructor | FF.derived)
    }

    /// Set `flag` on every function from the current one up to `g` (the arrow chain and its owner).
    func markChain(_ flag: UInt32, to g: Int32) {
        var f = cf
        while true { fns[Int(f)].flags |= flag; if f == g || fns[Int(f)].parent < 0 { break }; f = fns[Int(f)].parent }
    }
    /// The hidden binding of `kind` in function `g` (created on first use, in its parameter scope).
    func hidden(_ kind: UInt8, of g: Int32) -> Int32 {
        let cur: Int32
        switch kind {
        case BK.this: cur = fns[Int(g)].thisB
        case BK.newTarget: cur = fns[Int(g)].newTargetB
        case BK.homeObject: cur = fns[Int(g)].homeB
        default: cur = fns[Int(g)].activeB
        }
        if cur >= 0 { return cur }
        let b = declare(0, kind, in: fns[Int(g)].paramScope, decl: 0, flags: BF.initialized)
        switch kind {
        case BK.this: fns[Int(g)].thisB = b
        case BK.newTarget: fns[Int(g)].newTargetB = b
        case BK.homeObject: fns[Int(g)].homeB = b
        default: fns[Int(g)].activeB = b
        }
        return b
    }
    /// An access to the hidden `kind` of the function that owns this / new.target / super for the current one.
    /// Direct (the current function is that owner): word 0. From an arrow: its closure variable.
    func useHidden(_ id: NodeID, _ kind: UInt8) {
        let g = fns[Int(cf)].thisFn
        if g == cf { return }
        let ci = capture(hidden(kind, of: g), into: cf)
        if id != 0 && res[Int(id)] == 0 { res[Int(id)] = RW.closure | UInt32(ci + 1) }
    }
    func useThis(_ id: NodeID) { markChain(SFF.usesThis, to: fns[Int(cf)].thisFn); useHidden(id, BK.this) }
}
