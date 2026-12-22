// EmitLiterals.swift — PARSE-16: string / template / tagged-template / RegExp / BigInt literals, array literals
// (no spread — PARSE-18), object-literal keys (string / number / computed) and `__proto__`, and the meta expressions
// `new.target` / `import.meta`. The emitter resolves everything to the PARSE-16 VM ops in VM/Ops16.swift.
//
// A string / template-quasi value is addressed by its atom (`pushStr atom`, the atom's immortal cell, no per-function
// constant table): `justAtomToValue` hands the VM an owned string. BigInt / RegExp literals are built at run time
// from the digit / source atom (a RegExp literal is a fresh object per evaluation, per spec).

nonisolated extension JustEmitter {

    // MARK: Dispatch (EmitDispatch.swift routes the literal node kinds here)

    func literalExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        switch n.kind {
        case .stringLit:
            if value { op(.pushStr, JustLOps(Int32(bitPattern: try stringLiteralAtom(id))), pushes: 1) }
        case .bigintLit:
            if value { op(.bigintNew, JustLOps(Int32(bitPattern: bigintDigitsAtom(id))), pushes: 1) }
        case .regexpLit:
            try regexpLiteral(id, n, value: value)
        case .templateLit:
            try templateLiteral(id, value: value)
        case .taggedTemplate:
            try taggedTemplate(id, n, value: value)
        default:
            throw unsupported("literal \(n.kind)")
        }
    }

    // MARK: String / template atoms

    private static let dummyUnits = UnsafePointer<UInt16>(bitPattern: 2)!

    /// The atom of a `templateElement`'s cooked value (never -1 in an untagged template).
    func templateCookedAtom(_ te: NodeID) -> JustAtom {
        let units = ast.litUnits(ast.lit(Int(node(te).a)))
        return units.withUnsafeBufferPointer { atoms.internUTF16($0.baseAddress ?? Self.dummyUnits, $0.count) }
    }
    /// The atom of a `templateElement`'s raw text (source span; CRLF / CR normalised to LF, per TRV).
    func templateRawAtom(_ te: NodeID) -> JustAtom {
        let n = node(te)
        let raw = UnsafeBufferPointer(rebasing: ast.source[Int(n.start)..<Int(n.end)])
        guard raw.contains(0x0D) else { return justAtomFromUTF8(heap, raw) }
        var normalized: [UInt8] = []
        normalized.reserveCapacity(raw.count)
        var i = 0
        while i < raw.count {
            let c = raw[i]
            if c == 0x0D {
                normalized.append(0x0A)
                if i + 1 < raw.count && raw[i + 1] == 0x0A { i += 1 }
            } else {
                normalized.append(c)
            }
            i += 1
        }
        return normalized.withUnsafeBufferPointer { justAtomFromUTF8(heap, $0) }
    }
    /// A BigInt literal's digit atom (the source minus the trailing `n`; the VM parses it, prefix / `_` included).
    func bigintDigitsAtom(_ id: NodeID) -> JustAtom {
        let n = node(id)
        return atoms.atom(ast.text(id).hasSuffix("n") ? String(ast.text(id).dropLast()) : ast.text(id))
    }

    // MARK: Templates

    /// `` `q0${e0}q1…` ``: q0 ⊕ ToString(e0) ⊕ q1 ⊕ … built left to right with `concatStr`.
    func templateLiteral(_ id: NodeID, value: Bool) throws {
        let quasis = ast.items(ast.listAB(id))
        let exprs = ast.items(ast.listCD(id))
        let onto = strOnto                                           // PERF-STRAPPEND-DIRECT (binaryExpr has the rule)
        strOnto = false
        guard value else {                                           // statement position: still evaluate the substitutions
            // and ToString each one (observable: toString / valueOf calls, a Symbol throws; TEST-14 fuzz)
            for e in exprs { try expr(e, value: true); op(.toStr, pops: 1, pushes: 1); drop() }
            return
        }
        // PERF-STRINGS: one string accumulator; each substitution / non-empty quasi is a `binSlow strChain` step
        // (ToString, appended in place; the chain's last step sizes the result exactly). Empty quasis are skipped.
        if !onto { op(.pushStr, JustLOps(Int32(bitPattern: templateCookedAtom(quasis[0]))), pushes: 1) }
        else if !templateQuasiEmpty(quasis[0]) { strChainLiteral(templateCookedAtom(quasis[0]), last: false, template: true) }
        var lastStep = -1                                            // index (2i = substitution i, 2i+1 = quasi i+1)
        for i in exprs.indices where !onto {
            lastStep = 2 * i
            if !templateQuasiEmpty(quasis[i + 1]) { lastStep = 2 * i + 1 }
        }
        for i in exprs.indices {
            try expr(exprs[i], value: true)
            op(.binSlow, JustLOps(JustStrChainSub.str | (lastStep == 2 * i ? JustStrChainSub.last : 0)), pops: 2, pushes: 1)
            if !templateQuasiEmpty(quasis[i + 1]) {
                strChainLiteral(templateCookedAtom(quasis[i + 1]), last: lastStep == 2 * i + 1, template: true)
            }
        }
    }
    private func templateQuasiEmpty(_ te: NodeID) -> Bool {
        node(te).a >= 0 && ast.litUnits(ast.lit(Int(node(te).a))).isEmpty
    }

    /// `tag`…``: get the template object for this call site, then call `tag(strings, …subs)`.
    func taggedTemplate(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        let tmpl = NodeID(n.b)
        let quasis = ast.items(ast.listAB(tmpl))
        let exprs = ast.items(ast.listCD(tmpl))
        let tag = NodeID(n.a)
        let tn = node(tag)
        // Evaluate the tag callee (member form keeps the receiver for `this`).
        var method = false
        switch tn.kind {
        case .member where tn.flags & NF.optional == 0 && kind(NodeID(tn.a)) != .superExpr && kind(NodeID(tn.b)) != .privateName,
             .index where tn.flags & NF.optional == 0 && kind(NodeID(tn.b)) == .stringLit && kind(NodeID(tn.a)) != .superExpr:
            let key = try propertyKey(tag)
            try expr(NodeID(tn.a), value: true)
            getField2(key)
            method = true
        case .member where isClassRef(tag) && kind(NodeID(tn.a)) == .superExpr,
             .index where isClassRef(tag):                           // PARSE-23: super.f`x` / super[k]`x`
            try superMethodPush(tag)
            method = true
        case .member where isClassRef(tag):                          // PARSE-23: this.#f`x`
            try expr(NodeID(tn.a), value: true)
            dup(); try loadPrivateName(NodeID(tn.b))
            clsOp(JustClassSub.privGet, privateIsMethodFlag(NodeID(tn.b)), pops: 2, pushes: 1)
            method = true
        case .index where tn.flags & NF.optional == 0:               // PARSE-23: o[k]`x` keeps `this`
            try expr(NodeID(tn.a), value: true)
            dup(); try expr(NodeID(tn.b), value: true); op(.getByVal, pops: 2, pushes: 1)
            method = true
        default:
            try expr(tag, value: true)
        }
        let slot: Int32
        if let previous = fn.templateSlots[id] {
            slot = previous
        } else {
            slot = Int32(fn.templateSites.count)
            fn.templateSlots[id] = slot
            fn.templateSites.append(quasis.map {
                JustTemplateElement(cooked: node($0).a < 0 ? JA.null : templateCookedAtom($0), raw: templateRawAtom($0))
            })
        }
        op(.templateObject, JustLOps(slot), pushes: 1)
        for e in exprs { try expr(e, value: true) }
        callOp(method ? .callMethod : .call, exprs.count + 1, extra: method ? 2 : 1)
        if !value { drop() }
    }

    // MARK: RegExp

    func regexpLiteral(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        guard value else { return }
        // regexpLit: body = [start+1, a) (byte offsets), b = flag bits (RegExpFlagBits).
        let bodyStart = Int(n.start) + 1
        let bodyEnd = Int(n.a)
        let source = UnsafeBufferPointer(rebasing: ast.source[bodyStart..<bodyEnd])
        let srcAtom = justAtomFromUTF8(heap, source)
        op(.regexpNew, JustLOps(Int32(bitPattern: srcAtom), n.b), pushes: 1)
    }

    // MARK: Array literals (no spread — PARSE-18)

    func arrayLiteral(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        if n.kind == .spread { throw unsupported("spread element (PARSE-18)") }
        let elements = ast.items(ast.listAB(id))
        if elements.contains(where: { kind($0) == .spread }) { throw unsupported("array spread (PARSE-18)") }
        for e in elements {
            if e == 0 { op(.pushHole, pushes: 1) }                    // elision: a `.uninitialized` hole
            else { try expr(e, value: true) }
        }
        op(.arrayLit, JustLOps(Int32(elements.count)), pops: elements.count, pushes: 1)
        if !value { drop() }
    }

    // MARK: Object-literal members (string / number / computed keys, __proto__)

    /// Emit one object-literal data member. Returns false for a member PARSE-16 does not own (method / accessor:
    /// PARSE-19; spread: PARSE-18) so the caller can refuse it.
    func objectMember(_ p: NodeID) throws -> Bool {
        let pn = node(p)
        if pn.kind == .spread { return false }
        guard pn.kind == .property else { return false }
        let pk = PropKind(rawValue: pn.op) ?? .method
        guard pk == .initField || pk == .shorthand else { return false }   // method/getter/setter -> PARSE-19
        let keyNode = NodeID(pn.a)
        if pn.flags & NF.computed != 0 || kind(keyNode) == .bigintLit {   // `{ [e]: v }`, `{ 1n: v }`
            try expr(keyNode, value: true)
            pat(JustPatSub.toKey, pops: 1, pushes: 1)
            let value = NodeID(pn.b)
            let anonymous = isAnonymousFunctionDefinition(value)
            if anonymous && kind(value) == .classNode {
                let key = fn.newLocal()
                dup(); putLocal(key)
                try classValue(value, nameAtom: 0, nameKey: key)
                pushUndef(); putLocal(key)
                op(.defineByVal, pops: 3, pushes: 1)
            } else if anonymous {
                try expr(value, value: true)
                clsOp(JustClassSub.defineNamed, pops: 3, pushes: 1)
            } else {
                try expr(value, value: true)
                op(.defineByVal, pops: 3, pushes: 1)                 // [obj key val] -> [obj]
            }
            return true
        }
        // Non-computed key: identifier / string / number literal. `__proto__: v` sets the prototype (colon form only).
        switch kind(keyNode) {
        case .identifier, .stringLit:
            let isProto = kind(keyNode) == .identifier ? (sc.atomOf(keyNode) == protoAtom)
                                                       : (try stringLiteralAtom(keyNode) == protoAtom)
            if isProto && pk == .initField {
                try expr(NodeID(pn.b), value: true)
                op(.setProtoLit, pops: 2, pushes: 1)                 // [obj proto] -> [obj]
                return true
            }
            let key = kind(keyNode) == .identifier ? sc.atomOf(keyNode) : (try stringLiteralAtom(keyNode))
            try expr(NodeID(pn.b), value: true, name: key)
            defineField(key)
        case .numberLit:
            let key = numberKeyAtom(keyNode)
            try expr(NodeID(pn.b), value: true, name: key)
            defineField(key)
        default:
            throw unsupported("object literal key")
        }
        return true
    }

    private var protoAtom: JustAtom { atoms.atom("__proto__") }

    /// A numeric object-literal key, interned as its canonical property-key string.
    /// IsAnonymousFunctionDefinition: a function / arrow / class expression without its own name.
    func isAnonymousFunctionDefinition(_ e: NodeID) -> Bool {
        let n = node(e)
        if n.kind == .function { return ast.funcs[Int(n.a)].name == 0 }
        if n.kind == .classNode { return n.a == 0 }
        return false
    }

    func numberKeyAtom(_ id: NodeID) -> JustAtom {
        let d = ast.number(id)
        if let i = Int32(exactly: d), i >= 0 { return atoms.atom(String(i)) }
        return atoms.atom(justNumberToString(d))
    }

    // MARK: new.target / import.meta

    func metaExpr(_ id: NodeID, _ n: ASTNode, value: Bool) throws {
        switch n.kind {
        case .newTarget:
            guard value else { return }
            let w = sc.word(id)
            if w & RW.closure != 0 { op(.getVarRef, JustLOps(Int32(w & RW.indexMask) - 1), pushes: 1) }  // captured by an arrow
            else if fn === evalFn { op(.getVarRef, JustLOps(evalNTIndex), pushes: 1) }   // CORE-21: the caller's
            else { op(.newTargetOp, pushes: 1) }
        case .importMeta:                                       // CORE-22: the running module's import.meta object
            op(.classOp, JustLOps(JustModuleSub.meta, 0, 0), pushes: 1)
            if !value { drop() }
        case .importCall:                                       // CORE-22: import(specifier [, options])
            guard n.op == 0 else { throw unsupported("import.source() / import.defer()") }
            try expr(NodeID(n.a), value: true)
            if n.b != 0 { try expr(NodeID(n.b), value: true) } else { pushUndef() }
            op(.classOp, JustLOps(JustModuleSub.dynamicImport, 0, 0), pops: 2, pushes: 1)
            if !value { drop() }
        default:
            throw unsupported("meta expression \(n.kind)")
        }
    }
}
