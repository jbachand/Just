// EmitClass.swift — PARSE-19: class declarations and expressions (ClassDefinitionEvaluation, ES 15.7.14).
//
// Emitted shape (runtime half: VM/Classes.swift, one `classOp sub a b` op):
//   class scope: the inner name (TDZ) and one fresh Private Name per `#x` (`newPrivate`)
//   hidden locals of the enclosing function: ctor, proto (home objects, captured by methods that use `super`),
//     elems (the instance element list, captured by the constructor as its LAST closure variable), statics
//   [heritage] fclosure ctor; defineClass                                   -> [F proto] -> proto, ctor locals
//   per member, in order: methods / accessors defined on proto or F (`method`), private methods into a list
//     (`privMethod`), fields and static blocks into a list (`field`, the initializer = a PARSE-11 region compiled as
//     its own function), computed keys evaluated (ToPropertyKey) in order
//   inner name := F; static list run on F (`initElems`: static private methods, then static fields / blocks)
// The constructor (explicit, or synthesized with the class text span, PARSE-21) runs `initElems` on `this` (base) or
// lets `super()` do it (derived). Methods get the home object as an extra closure variable (EmitClassFunc.swift).

nonisolated extension JustEmitter {

    func classDeclaration(_ id: NodeID, _ n: ASTNode) throws {
        try classValue(id, nameAtom: 0)
        let nm = NodeID(n.a)
        let b = declared(nm)
        if b >= 0, slotOf[Int(b)] >= 0 { emitInit(b) }
        else if case .global(let a, _) = try resolve(nm) {
            evalOp(JustEvalSub.initGlobalLex, Int32(bitPattern: a), pops: 1)
        } else { try emitStore(try resolve(nm), nm, keep: false) }
    }

    func classExpression(_ id: NodeID, value: Bool, name: JustAtom) throws {
        try classValue(id, nameAtom: name)
        if !value { drop() }
    }

    @inline(__always) func clsOp(_ sub: Int32, _ a: Int32 = 0, _ b: Int32 = 0, pops: Int = 0, pushes: Int = 0) {
        op(.classOp, JustLOps(sub, a, b), pops: pops, pushes: pushes)
    }

    /// Leaves [F].
    func classValue(_ id: NodeID, nameAtom: JustAtom, nameKey: Int32? = nil) throws {
        let n = node(id)
        let members = Array(ast.items(ast.listCD(id)))
        let derived = n.b != 0
        let nameIdent = NodeID(n.a)
        let ownName: JustAtom = nameIdent != 0 ? sc.atomOf(nameIdent) : 0
        let fnName = ownName != 0 ? ownName : nameAtom
        // The class scope: inner name + private names.
        var es: EScope? = nil
        var inner: Int32 = -1
        let si = sc.scopeOf(id)
        if si >= 0 {
            let s = enterScope()
            es = s
            var bs: [Int32] = []
            var b = sc.scopes[Int(si)].first
            while b >= 0 { bs.append(b); b = sc.bindings[Int(b)].next }
            for b in bs {
                let slot = declare(b, in: s)
                if bkind(b) == BK.classInner { inner = b; writeLoc(.setLocUninit, slot, pops: 0, pushes: 0) }
                else if bkind(b) == BK.privateName {
                    clsOp(JustClassSub.newPrivate, Int32(bitPattern: sc.bindings[Int(b)].name), pushes: 1)
                    emitInit(b)
                }
            }
        }
        for m in members {
            let mn = node(m), k = NodeID(mn.a)
            if k != 0, kind(k) == .privateName, mn.op != MemberKind.field.rawValue, sc.word(k) & RW.decl != 0 {
                privateMethodBindings.insert(Int32(sc.word(k) & RW.indexMask) - 1)
            }
        }
        var needStatic = false, hasInstance = false
        for (i, m) in members.enumerated() where i != Int(n.e) {
            let mn = node(m)
            let mk = MemberKind(rawValue: mn.op) ?? .method
            let isStatic = mn.flags & NF.static != 0
            let priv = mn.a != 0 && kind(NodeID(mn.a)) == .privateName
            if mk == .accessor { throw unsupported("class auto-accessor") }
            if isStatic && (mk == .field || mk == .staticBlock || priv) { needStatic = true }
            if !isStatic && (mk == .field || priv) { hasInstance = true }
        }
        let ctorLoc = fn.newLocal(), protoLoc = fn.newLocal(), elemsLoc = fn.newLocal()
        let staticLoc: Int32 = needStatic ? fn.newLocal() : -1
        pat(JustPatSub.newArray, pushes: 1); putLocal(elemsLoc)
        if needStatic { pat(JustPatSub.newArray, pushes: 1); putLocal(staticLoc) }
        if derived { try expr(NodeID(n.b), value: true) }
        // The constructor.
        let ctx = EClassFn(kind: derived ? .derivedCtor : .baseCtor)
        ctx.className = ownName; ctx.fnName = fnName; ctx.homeLoc = protoLoc; ctx.elemsLoc = elemsLoc
        ctx.hasInstanceElems = hasInstance; ctx.srcStart = n.start; ctx.srcEnd = n.end
        let k: Int
        if n.e >= 0 {
            classPending = ctx
            k = try compileChild(NodeID(node(members[Int(n.e)]).b))
        } else {
            k = try compileDefaultCtor(ctx)
        }
        op(.fclosure, JustLOps(Int32(k)), pushes: 1)
        if fnName != 0 { setName(fnName) }
        if let nameKey {
            loadRaw(nameKey)
            clsOp(JustClassSub.nameFromKey, pops: 2, pushes: 1)
        }
        clsOp(JustClassSub.defineClass, derived ? 1 : 0, pops: derived ? 2 : 1, pushes: 2)
        putLocal(protoLoc)
        dup(); putLocal(ctorLoc)                                   // [F]
        // The elements, in order.
        for (i, m) in members.enumerated() where i != Int(n.e) {
            let mn = node(m)
            let mk = MemberKind(rawValue: mn.op) ?? .method
            let isStatic = mn.flags & NF.static != 0
            let keyNode = NodeID(mn.a)
            let priv = keyNode != 0 && kind(keyNode) == .privateName
            switch mk {
            case .method, .getter, .setter:
                let kc: Int32 = mk == .method ? 0 : mk == .getter ? 1 : 2
                let home = isStatic ? ctorLoc : protoLoc
                if priv {
                    loadRaw(isStatic ? staticLoc : elemsLoc)
                    try loadPrivateName(keyNode)
                    let fk = try compileClassMember(NodeID(mn.b), .method, home: home)
                    op(.fclosure, JustLOps(Int32(fk)), pushes: 1)
                    clsOp(JustClassSub.privMethod, kc, Int32(bitPattern: sc.atomOf(keyNode)), pops: 3)
                } else {
                    loadRaw(home)
                    let (atom, computed) = try memberKey(keyNode, computed: mn.flags & NF.computed != 0)
                    let fk = try compileClassMember(NodeID(mn.b), .method, home: home)
                    op(.fclosure, JustLOps(Int32(fk)), pushes: 1)
                    clsOp(JustClassSub.method, kc | (computed ? JustClassSub.mComputed : 0), Int32(bitPattern: atom),
                          pops: computed ? 3 : 2)
                }
            case .field:
                loadRaw(isStatic ? staticLoc : elemsLoc)
                var flags: Int32 = 0
                var atom: JustAtom = 0
                if priv {
                    try loadPrivateName(keyNode)
                    flags = JustClassSub.fPrivate; atom = sc.atomOf(keyNode)
                } else {
                    let (a, computed) = try memberKey(keyNode, computed: mn.flags & NF.computed != 0)
                    atom = a
                    if computed { flags = JustClassSub.fComputed }
                }
                if mn.b != 0 {
                    let r = sc.regionOf(m)
                    guard r >= 0 else { throw unsupported("field initializer without a region") }
                    let value = NodeID(mn.b)
                    let namedByKey = flags & JustClassSub.fComputed != 0 && isAnonymousFunctionDefinition(value)
                    if namedByKey { flags |= JustClassSub.fNameKey }
                    let fk = try compileRegion(value, r, home: isStatic ? ctorLoc : protoLoc,
                                               name: atom, namedByKey: namedByKey)
                    op(.fclosure, JustLOps(Int32(fk)), pushes: 1)
                } else {
                    pushUndef()
                }
                clsOp(JustClassSub.field, flags, Int32(bitPattern: atom), pops: flags != 0 ? 3 : 2)
            case .staticBlock:
                loadRaw(staticLoc)
                let fk = try compileClassMember(NodeID(mn.b), .staticBlock, home: ctorLoc)
                op(.fclosure, JustLOps(Int32(fk)), pushes: 1)
                clsOp(JustClassSub.field, JustClassSub.fBlock, pops: 2)
            case .constructor, .accessor:
                throw unsupported("class member")
            }
        }
        if inner >= 0 { dup(); emitInit(inner) }
        if needStatic {
            dup(); loadRaw(staticLoc)
            clsOp(JustClassSub.initElems, pops: 2, pushes: 1)
            drop()
        }
        for l in [ctorLoc, protoLoc, elemsLoc, staticLoc] where l >= 0 { op(.closeLoc, JustLOps(l)) }
        if let es { leaveScope(es) }
    }

    /// A member's key: (atom, false) for a static name, or (0, true) after pushing ToPropertyKey(key).
    func memberKey(_ k: NodeID, computed: Bool) throws -> (JustAtom, Bool) {
        if !computed && kind(k) != .bigintLit {
            switch kind(k) {
            case .identifier: return (sc.atomOf(k), false)
            case .stringLit: return (try stringLiteralAtom(k), false)
            case .numberLit: return (numberKeyAtom(k), false)
            default: throw unsupported("class member key \(kind(k))")
            }
        }
        try expr(k, value: true)
        pat(JustPatSub.toKey, pops: 1, pushes: 1)
        return (0, true)
    }

    /// Push the Private Name a `#x` node resolves to.
    func loadPrivateName(_ p: NodeID) throws {
        emitLoad(try resolveStatic(p), p)
    }
}
