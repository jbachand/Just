// DynamicScopeResolve.swift — PARSE-12: from the walked scope table to eval-site items, marks, forced captures and
// dynamic references (see DynamicScope.swift).

nonisolated extension JustDynamicScopes {
    func resolve() {
        finishAnnexB(0)
        var chain = Set<UInt64>()                       // (function << 32 | binding): forced captures
        for i in 0..<sites.count { buildItems(i, &chain) }
        resolveRefs(&chain)
        flattenCaptures(chain)
        writeFunctionFlags()
    }

    /// The function chain from `from` (inclusive) out to `owner` (exclusive) must carry `binding` as a closure
    /// variable: every function in between passes it on.
    func addCapture(from: Int32, owner: Int32, binding: Int32, _ chain: inout Set<UInt64>) {
        var f = from
        while f >= 0 && f != owner {
            chain.insert(UInt64(UInt32(bitPattern: f)) << 32 | UInt64(UInt32(bitPattern: binding)))
            f = funcs[Int(f)].parent
        }
        bindings[Int(binding)].flags |= DBF.captured
    }

    // MARK: Eval sites

    /// EvalDeclarationInstantiation region of binding `b` of scope `sc`, seen from `site`.
    func region(_ b: Int32, _ site: DynSite) -> UInt8 {
        let bd = bindings[Int(b)], sc = scopes[Int(bd.scope)]
        switch bd.kind {
        case .varObject, .argVarObject: return sc.fn == site.fn ? 1 : 2
        case .withObject: return sc.fn == site.fn ? 0 : 2
        default: break
        }
        if sc.fn != site.fn || bd.kind == .funcName { return 2 }
        switch sc.kind {
        case .params: return site.flags & DynSiteFlag.inParams != 0 ? 0 : 2
        case .body, .program:
            switch bd.kind {
            case .letDecl, .constDecl, .classDecl, .importBinding: return 0
            default: return 1
            }
        default: return 0
        }
    }

    func buildItems(_ si: Int, _ chain: inout Set<UInt64>) {
        let site = sites[si]
        var seen = Set<Int32>()
        let start = items.count
        func emit(_ b: Int32, object: Bool) {
            let bd = bindings[Int(b)]
            let owner = scopes[Int(bd.scope)].fn
            var fl: UInt8 = object ? DynItemFlag.objectEnv : 0
            if owner != site.fn {
                fl |= DynItemFlag.outside
                addCapture(from: site.fn, owner: owner, binding: b, &chain)
            }
            bindings[Int(b)].flags |= DBF.marked
            items.append(DynItem(name: bd.name, binding: b, region: region(b, site), flags: fl))
        }
        var sc = site.scope
        while sc >= 0 {
            var b = scopes[Int(sc)].firstBinding
            while b >= 0 {
                let bd = bindings[Int(b)]
                if bd.flags & DBF.global == 0 && seen.insert(bd.name).inserted { emit(b, object: false) }
                b = bd.next
            }
            let d = scopes[Int(sc)].dynBinding
            if d >= 0 { emit(d, object: true) }
            sc = scopes[Int(sc)].parent
        }
        sites[si].itemStart = Int32(start)
        sites[si].itemCount = Int32(items.count - start)
        // Private names of the enclosing class bodies, innermost first.
        let ps = privNames.count
        var seenPriv = Set<Int32>()
        var psc = site.scope
        var visible: [Int32] = []
        while psc >= 0 {
            let s = scopes[Int(psc)]
            if s.kind == .classBody {
                for p in privNames[Int(s.privStart) ..< Int(s.privStart + s.privCount)] where seenPriv.insert(p).inserted { visible.append(p) }
            }
            psc = s.parent
        }
        privNames.append(contentsOf: visible)
        sites[si].privStart = Int32(ps)
        sites[si].privCount = Int32(visible.count)
    }

    // MARK: References

    /// Identifier references whose lookup crosses an object environment before it finds a static binding. The
    /// objects are captured by every function between the reference and the object's owner.
    func resolveRefs(_ chain: inout Set<UInt64>) {
        for r in pendingRefs {
            let name = ast[r.node].a
            let hopStart = hops.count
            var sc = r.scope
            var found: Int32 = -1
            while sc >= 0 {
                if let b = nameIndex[Self.key(sc, name)] { found = b; break }
                let d = scopes[Int(sc)].dynBinding
                if d >= 0 { hops.append(d) }
                sc = scopes[Int(sc)].parent
            }
            if found >= 0 && bindings[Int(found)].flags & DBF.global != 0 { found = -1 }   // by name on the global object
            if hops.count == hopStart { continue }
            let fnOfRef = scopes[Int(r.scope)].fn
            for h in hops[hopStart...] {
                addCapture(from: fnOfRef, owner: scopes[Int(bindings[Int(h)].scope)].fn, binding: h, &chain)
            }
            if found >= 0 { bindings[Int(found)].flags |= DBF.withFallback }
            refIndex[r.node] = Int32(refs.count)
            refs.append(DynRef(node: r.node, scope: r.scope, binding: found, hopStart: Int32(hopStart),
                               hopCount: Int32(hops.count - hopStart), flags: r.flags))
        }
        pendingRefs.removeAll()
    }

    func flattenCaptures(_ chain: Set<UInt64>) {
        let sorted = chain.sorted()
        var i = 0
        while i < sorted.count {
            let f = Int32(truncatingIfNeeded: sorted[i] >> 32)
            funcs[Int(f)].captureStart = Int32(captures.count)
            while i < sorted.count && Int32(truncatingIfNeeded: sorted[i] >> 32) == f {
                captures.append(Int32(truncatingIfNeeded: sorted[i] & 0xFFFF_FFFF)); i += 1
            }
            funcs[Int(f)].captureCount = Int32(captures.count) - funcs[Int(f)].captureStart
        }
    }

    /// FF bits the parser leaves to this pass.
    func writeFunctionFlags() {
        for i in 0..<ast.funcs.count {
            let d = funcs[i].flags
            var f = ast.funcs[i]
            if d & DYF.hasDirectEval != 0 { f.flags |= FF.hasDirectEval }
            if d & DYF.hasWith != 0 { f.flags |= FF.hasWith }
            if d & DYF.evalNeedsThis != 0 { f.flags |= FF.usesThis }
            if d & DYF.evalNeedsArguments != 0 && f.flags & (FF.arrow | FF.fieldInit | FF.staticBlock) == 0 && i != 0 {
                f.flags |= FF.usesArguments
            }
            if d & DYF.evalNeedsSuper != 0 { f.flags |= FF.usesSuperProperty }
            ast.funcs[i] = f
        }
    }
}
