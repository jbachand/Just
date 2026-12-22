// EmitPattern.swift — PARSE-18: destructuring (array / object patterns, defaults, rest elements and properties) in
// declarations, assignments, catch parameters, for-in/of heads and parameters. The runtime half is ONE op,
// `pattern sub a b` (VM/Patterns.swift); iteration reuses CORE-19's record layout and ops.
//
//   [a, , b = d, ...r] = v     v; forOfStart s; [region iteratorClose s] (prep a) iterStep s → a; iterStep s; drop;
//                              (prep b) iterStep s, default → b; (prep r) iterRest s → r [/region]; forOfClose s
//   {a, b: t = d, [k]: c, ...r} = v
//                              v; objCoerce 'a'; then either on the stack (`dup; getField a` per property, `drop` at
//                              the end) or, with a rest property or a member target, from a hidden local (keys of
//                              a rest exclusion kept in hidden locals); objRest n over [o k1..kn]
//
// IteratorClose: the throw completion is the region (zero cost on the normal path); `iterStep`/`iterRest` mark the
// record done when `next` / `done` / `value` throw, so the region then closes nothing (spec IteratorStep). The order
// is the spec's: an assignment target's reference (`o.x`, `o[k]`) is evaluated before the value is read; a default is
// evaluated only for undefined and gets NamedEvaluation for an identifier target.

nonisolated enum EPatMode {
    case assign        // AssignmentPattern: targets are references
    case varDecl       // `var` declarations: initialize, globals by name
    case lexDecl       // `let` / `const`: initialize the binding
    case initLocal     // parameters and catch parameters: a local binding of this function
}

nonisolated extension JustEmitter {

    // MARK: Helpers

    func pat(_ sub: Int32, _ a: Int32 = 0, _ b: Int32 = 0, pops: Int = 0, pushes: Int = 0) {
        op(.pattern, JustLOps(sub, a, b), pops: pops, pushes: pushes)
    }
    func isPatternNode(_ t: NodeID) -> Bool { t != 0 && (kind(t) == .arrayPattern || kind(t) == .objectPattern) }

    /// The identifier leaves a binding target declares, in source order.
    func patternLeaves(_ t: NodeID, into out: inout [NodeID]) {
        if t == 0 { return }
        let n = node(t)
        switch n.kind {
        case .identifier: out.append(t)
        case .arrayPattern, .objectPattern: for e in ast.items(ast.listAB(t)) { patternLeaves(e, into: &out) }
        case .patternProp: patternLeaves(NodeID(n.b), into: &out)
        case .assignPattern, .rest: patternLeaves(NodeID(n.a), into: &out)
        default: break
        }
    }

    /// Default: TOS === undefined → replace it with `d` (NamedEvaluation `name` for an anonymous function).
    func applyDefault(_ d: NodeID, name: JustAtom) throws {
        let have = newLabel()
        dup(); pushUndef()
        jump(.cmpBr, JustLOps(7 | 8, 0), to: have, operand: 1, pops: 2, uncond: false)   // !== undefined: keep it
        drop()
        try expr(d, value: true, name: name)
        bind(have)
    }

    // MARK: Targets

    /// Evaluate the reference part of an assignment target (before its value): pushes 0 (identifier / pattern),
    /// 1 (`o.x`, `o['x']`: the object) or 2 (`o[k]`: object and key).
    func prepTarget(_ t: NodeID, _ mode: EPatMode) throws -> Int {
        let n = node(t)
        switch n.kind {
        case .identifier, .arrayPattern, .objectPattern: return 0
        case .member where mode == .assign && isClassRef(t), .index where mode == .assign && isClassRef(t):
            return -(try classRefPrep(t))                     // PARSE-23: `super.x` / `super[k]` / `o.#x` targets
        case .member where mode == .assign:
            if n.flags & NF.optional != 0 || kind(NodeID(n.a)) == .superExpr { throw unsupported("destructuring target") }
            try expr(NodeID(n.a), value: true)
            return 1
        case .index where mode == .assign:
            if n.flags & NF.optional != 0 || kind(NodeID(n.a)) == .superExpr { throw unsupported("destructuring target") }
            try expr(NodeID(n.a), value: true)
            if kind(NodeID(n.b)) == .stringLit { return 1 }
            try expr(NodeID(n.b), value: true)
            return 2
        default: throw unsupported("destructuring target \(n.kind)")
        }
    }
    /// Store TOS into target `t` (its reference part, if any, below it).
    func finishTarget(_ t: NodeID, _ prep: Int, _ mode: EPatMode) throws {
        if prep != 0 {   // PARSE-24: a store to null / undefined quotes the array pattern, or the target itself
            let (s, e) = span(fn.pos.patCur != 0 ? fn.pos.patCur : t)
            fn.pos.forced = JustSite(pos: memberDivot(t), spanStart: s, spanEnd: e)
        }
        switch prep {
        case ..<0: classRefFinish(t, -prep)
        case 0: try bindTarget(t, mode)
        case 1: putField(try propertyKey(t))
        default: pat(JustPatSub.putElem, 0, fn.isStrict ? 1 : 0, pops: 3)
        }
    }

    /// Consume TOS into binding target `t` (identifier or pattern).
    func bindTarget(_ t: NodeID, _ mode: EPatMode) throws {
        switch kind(t) {
        case .identifier: try storeLeaf(t, mode)
        case .arrayPattern: try arrayPatternBind(t, mode)
        case .objectPattern: try objectPatternBind(t, mode)
        case .member where isClassRef(t), .index where isClassRef(t):
            let tmp = fn.newLocal()                           // PARSE-23: park the value under the class reference
            putLocal(tmp)
            let k = try prepTarget(t, mode)
            loadRaw(tmp); pushUndef(); putLocal(tmp)
            try finishTarget(t, k, mode)
        case .member, .index:
            let k = try prepTarget(t, mode)                   // value is below the reference: bring it up
            if k == 1 { op(.swap, pops: 2, pushes: 2) } else { op(.perm3, pops: 3, pushes: 3); op(.perm3, pops: 3, pushes: 3) }
            try finishTarget(t, k, mode)
        default: throw unsupported("binding target \(kind(t))")
        }
    }

    func storeLeaf(_ t: NodeID, _ mode: EPatMode) throws {
        switch mode {
        case .assign:
            try emitStore(try resolve(t), t, keep: false)
        case .initLocal:
            let b = declared(t)
            guard b >= 0, slotOf[Int(b)] >= 0 else { throw unsupported("pattern binding") }
            emitInit(b)
        case .varDecl, .lexDecl:
            let r = try declTarget(t)
            switch r {
            case .local(let b), .arg(let b): emitInit(b)
            case .global(let a, _) where mode == .lexDecl: evalOp(JustEvalSub.initGlobalLex, Int32(bitPattern: a), pops: 1)
            default: try emitStore(r, t, keep: false)
            }
        }
    }

    /// One element / property: reference, value (`produce` pushes it), default, store.
    func patternElement(_ el: NodeID, _ mode: EPatMode, _ produce: () throws -> Void) throws {
        var target = el, def: NodeID = 0
        if kind(el) == .assignPattern { target = NodeID(node(el).a); def = NodeID(node(el).b) }
        let k = try prepTarget(target, mode)
        try produce()
        if def != 0 { try applyDefault(def, name: kind(target) == .identifier ? sc.atomOf(target) : 0) }
        try finishTarget(target, k, mode)
    }

    // MARK: Array patterns

    func arrayPatternBind(_ t: NodeID, _ mode: EPatMode) throws {
        let s = fn.newLocal()
        _ = fn.newLocal()                                    // s + 1
        // PARSE-24: JSC quotes the initializer when it records one, else the outermost array pattern of the nesting
        // (an object pattern starts a new one) or the for-of head.
        let fallback = fn.pos.forHeadEnd != 0 ? (fn.pos.forHeadStart, fn.pos.forHeadEnd)
                                              : span(fn.pos.patOuter != 0 ? fn.pos.patOuter : t)
        fn.pos.forced = iteratorOpenSite(source: fn.pos.patInit, fallback: fallback)
        fn.pos.patInit = 0
        let savedOuter = fn.pos.patOuter, savedCur = fn.pos.patCur
        if savedOuter == 0 { fn.pos.patOuter = t }
        fn.pos.patCur = t
        defer { fn.pos.patOuter = savedOuter; fn.pos.patCur = savedCur }
        op(.forOfStart, JustLOps(s), pops: 1)
        let region = fn.regionSeq; fn.regionSeq += 1
        pseudo(.tryBegin, JustLOps(region, Int32(fn.reachable ? fn.depth : 0), JustRegionKind.iteratorClose, s))
        for el in ast.items(ast.listAB(t)) {
            if el == 0 { pat(JustPatSub.iterStep, s, pushes: 1); drop(); continue }
            if kind(el) == .rest {
                let tg = NodeID(node(el).a)
                let k = try prepTarget(tg, mode)
                pat(JustPatSub.iterRest, s, pushes: 1)
                try finishTarget(tg, k, mode)
                continue
            }
            try patternElement(el, mode) { pat(JustPatSub.iterStep, s, pushes: 1) }
        }
        tryEnd(region)
        let (cs, ce) = span(fn.pos.patOuter != 0 ? fn.pos.patOuter : t)   // PARSE-24: "(near '...[a]...')"
        fn.pos.forced = JustSite(pos: cs, spanStart: cs, spanEnd: ce)
        op(.forOfClose, JustLOps(s))
    }

    // MARK: Object patterns

    /// A property key known at compile time: its atom, and whether it names an index (read through `getElem`).
    func staticKey(_ k: NodeID) throws -> (JustAtom, Bool) {
        switch kind(k) {
        case .identifier: return (sc.atomOf(k), false)
        case .stringLit:
            let a = try stringLiteralAtom(k)
            return (a, justAtomIsIndex(a) || isIndexName(atomName(a)))
        case .numberLit:
            let a = atoms.atom(justNumberToString(ast.number(k)))
            return (a, justAtomIsIndex(a) || isIndexName(atomName(a)))
        default: throw unsupported("property key \(kind(k))")
        }
    }
    private func isIndexName(_ s: String) -> Bool {
        guard let f = s.utf8.first, s.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return false }
        return (f != 48 || s.utf8.count == 1) && (UInt64(s) ?? UInt64.max) < 0xFFFF_FFFF
    }

    func objectPatternBind(_ t: NodeID, _ mode: EPatMode) throws {
        let savedOuter = fn.pos.patOuter, savedCur = fn.pos.patCur   // PARSE-24: nested array patterns quote themselves
        fn.pos.patOuter = 0; fn.pos.patCur = 0; fn.pos.patInit = 0
        defer { fn.pos.patOuter = savedOuter; fn.pos.patCur = savedCur }
        let props = Array(ast.items(ast.listAB(t)))
        var firstAtom: JustAtom = 0
        if let p0 = props.first, kind(p0) == .patternProp, node(p0).flags & NF.computed == 0 {
            firstAtom = try staticKey(NodeID(node(p0).a)).0
        }
        pat(JustPatSub.objCoerce, Int32(bitPattern: firstAtom), pops: 1, pushes: 1)
        let hasRest = props.last.map { kind($0) == .rest } ?? false
        let memberTarget = props.contains { p in
            var tg = kind(p) == .rest ? NodeID(node(p).a) : NodeID(node(p).b)
            if kind(tg) == .assignPattern { tg = NodeID(node(tg).a) }
            return kind(tg) == .member || kind(tg) == .index
        }
        if !hasRest && !memberTarget {
            // On the stack: [o] dup; read; bind … drop.
            for p in props {
                let pn = node(p)
                try patternElement(NodeID(pn.b), mode) {
                    dup()
                    if pn.flags & NF.computed != 0 {
                        try expr(NodeID(pn.a), value: true)
                        pat(JustPatSub.getElem, pops: 2, pushes: 1)
                    } else {
                        let (a, isIndex) = try staticKey(NodeID(pn.a))
                        if isIndex { pat(JustPatSub.pushAtom, Int32(bitPattern: a), pushes: 1); pat(JustPatSub.getElem, pops: 2, pushes: 1) }
                        else { getField(a) }
                    }
                }
            }
            drop()
            return
        }
        // From a hidden local (member targets need the object under their reference; a rest needs the keys).
        let src = fn.newLocal()
        putLocal(src)
        var excluded: [(atom: JustAtom, local: Int32)] = []
        for p in props {
            let pn = node(p)
            if pn.kind == .rest {
                let tg = NodeID(pn.a)
                let k = try prepTarget(tg, mode)
                loadRaw(src)
                for e in excluded {
                    if e.local >= 0 { loadRaw(e.local) } else { pat(JustPatSub.pushAtom, Int32(bitPattern: e.atom), pushes: 1) }
                }
                pat(JustPatSub.objRest, Int32(excluded.count), pops: 1 + excluded.count, pushes: 1)
                try finishTarget(tg, k, mode)
                continue
            }
            if pn.flags & NF.computed != 0 {
                try expr(NodeID(pn.a), value: true)           // the key is evaluated (and converted) before the target
                pat(JustPatSub.toKey, pops: 1, pushes: 1)
                let kl = fn.newLocal()
                putLocal(kl)
                excluded.append((0, kl))
                try patternElement(NodeID(pn.b), mode) {
                    loadRaw(src); loadRaw(kl)
                    pat(JustPatSub.getElem, pops: 2, pushes: 1)
                }
            } else {
                let (a, isIndex) = try staticKey(NodeID(pn.a))
                excluded.append((a, -1))
                try patternElement(NodeID(pn.b), mode) {
                    loadRaw(src)
                    if isIndex { pat(JustPatSub.pushAtom, Int32(bitPattern: a), pushes: 1); pat(JustPatSub.getElem, pops: 2, pushes: 1) }
                    else { getField(a) }
                }
            }
        }
        pushUndef(); putLocal(src)                             // the hidden local does not keep the object alive
        for e in excluded where e.local >= 0 { pushUndef(); putLocal(e.local) }
    }

    // MARK: Expressions

    /// `[…] = v` / `{…} = v` (plain `=` only: PARSE-07 rejects patterns with compound operators).
    func destructuringAssign(_ n: ASTNode, value: Bool) throws {
        try expr(NodeID(n.b), value: true)
        if value { dup() }
        fn.pos.patInit = NodeID(n.b)                              // PARSE-24: the iterator open quotes it
        try bindTarget(NodeID(n.a), .assign)
        fn.pos.patInit = 0
    }

    /// The expression dispatch's arm for pattern kinds reached as expressions (only through cover grammar errors).
    func patternExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws { throw unsupported("pattern \(n.kind) as an expression") }

    /// Does an argument / element list contain a spread?
    func hasSpreadItem(_ l: ASTList) -> Bool {
        for a in ast.items(l) where a != 0 && kind(a) == .spread { return true }
        return false
    }

    /// Push a fresh array holding the items of `l` (spreads expanded, holes as holes).
    func emitSpreadList(_ l: ASTList) throws {
        pat(JustPatSub.newArray, pushes: 1)
        for el in ast.items(l) {
            if el == 0 { pat(JustPatSub.arrHole, pops: 1, pushes: 1); continue }
            if kind(el) == .spread {
                try expr(NodeID(node(el).a), value: true)
                pat(JustPatSub.arrSpread, pops: 2, pushes: 1)
            } else {
                try expr(el, value: true)
                pat(JustPatSub.arrPush, pops: 2, pushes: 1)
            }
        }
    }

    /// An array literal with a spread element (PARSE-16 owns the other array literals).
    func arraySpreadLiteral(_ id: NodeID, value: Bool) throws {
        try emitSpreadList(ast.listAB(id))
        if !value { drop() }
    }

    /// A lone spread can pass a packed source straight to a bytecode frame. The separate
    /// collection step observes author iterators before entering the call or checking callability.
    func emitSpreadArguments(_ list: ASTList, method: Bool) throws {
        let single = list.count == 1
        if single, let item = ast.items(list).first, kind(item) == .spread {
            try expr(NodeID(node(item).a), value: true)
            fn.pos.forced = JustSite(pos: node(item).end)
            pat(JustPatSub.singleSpreadSource, pops: 1, pushes: 1)
        } else {
            try emitSpreadList(list)
        }
        pat(JustPatSub.apply, method ? JustPatSub.applyMethod : JustPatSub.applyCall,
            single ? 1 : 0, pops: method ? 3 : 2, pushes: 1)
    }

    /// `f(...a)`, `o.m(...a)`: the arguments become one array, called through `apply`.
    func spreadCall(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        if n.flags & NF.optional != 0 { throw unsupported("optional call (PARSE-16)") }
        if sc.siteBindings[id] != nil { try directEvalCall(id, n, value: value); return }
        let callee = NodeID(n.a)
        let cn = node(callee)
        let method: Bool
        if cn.kind == .identifier && mayBeDynamic(callee) {
            let binding = try resolve(callee, callee: true)
            if case .dynamic(_, _, let receiver, _) = binding {
                loadLocSlot(receiver, borrowable: false)
                method = true
            } else { method = false }
            emitLoad(binding, callee)
        } else {
            switch cn.kind {
            case .member where cn.flags & NF.optional == 0 && kind(NodeID(cn.a)) != .superExpr,
                 .index where cn.flags & NF.optional == 0 && kind(NodeID(cn.b)) == .stringLit && kind(NodeID(cn.a)) != .superExpr:
                let key = try propertyKey(callee)
                try expr(NodeID(cn.a), value: true)
                getField2(key)
                method = true
            case .index where cn.flags & NF.optional == 0 && kind(NodeID(cn.a)) != .superExpr:
                try expr(NodeID(cn.a), value: true)
                try expr(NodeID(cn.b), value: true)
                op(.getByVal2, pops: 2, pushes: 2)
                method = true
            case .superExpr:
                throw unsupported("super call (PARSE-19)")
            default:
                try expr(callee, value: true)
                method = false
            }
        }
        try emitSpreadArguments(ast.listBC(id), method: method)
        if !value { drop() }
    }

    /// `new C(...a)`.
    func spreadNew(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        try newCallee(id, NodeID(n.a))
        dup()                                                      // new.target
        try emitSpreadList(ast.listBC(id))
        pat(JustPatSub.apply, JustPatSub.applyConstruct, pops: 3, pushes: 1)
        if !value { drop() }
    }
}
