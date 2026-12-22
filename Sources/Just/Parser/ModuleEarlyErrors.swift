// ModuleEarlyErrors.swift — PARSE-09: the module early errors that need the whole module, run once at the end of
// `parseProgram` for module code (the checks are over the top-level items, no re-parse):
//  - "Cannot export a duplicate name 'x'." / "Only one 'default' export is allowed."
//  - "Cannot declare an imported binding name twice: 'x'."
//  - "Exported binding 'x' needs to refer to a top-level declared variable." (an `export {x}` with no `from`
//    whose local is not an import, a top-level var / let / const / function / class, or a `var` anywhere in the
//    module body outside functions)
// Redeclaration conflicts (import vs let, var vs let, …) belong to the scope validator (PARSE-10 / PARSE-11).

nonisolated extension JustParser {
    func validateModuleEarlyErrors(_ root: NodeID) throws(JustParseError) {
        let body = ast.funcs[0].body
        var exported = Set<JustAtom>()
        var imported = Set<JustAtom>()
        var locals: [(atom: JustAtom, offset: UInt32)] = []
        let defaultAtom = atoms.keyword(JT.kDefault)
        var found = false

        func addExport(_ atom: JustAtom, _ offset: UInt32, isDefaultStmt: Bool = false) throws(JustParseError) {
            if !exported.insert(atom).inserted {
                if isDefaultStmt { throw fail("Only one 'default' export is allowed.", at: Int(offset)) }
                throw fail("Cannot export a duplicate name '\(name(of: atom))'.", at: Int(offset))
            }
        }

        for i in 0..<Int(body.count) {
            let id = ast.lists[Int(body.start) + i]
            let n = ast[id]
            switch n.kind {
            case .importDecl:
                found = true
                for sp in ast.items(ASTList(start: n.b, count: n.c)) {
                    let local = ast[NodeID(ast[sp].b)]
                    if !imported.insert(UInt32(bitPattern: local.a)).inserted {
                        throw fail("Cannot declare an imported binding name twice: '\(name(of: UInt32(bitPattern: local.a)))'.",
                                   at: Int(local.start))
                    }
                }
            case .exportDefault:
                found = true
                try addExport(defaultAtom, n.start, isDefaultStmt: true)
            case .exportAll:
                found = true
                if n.b != 0 { try addExport(exportName(NodeID(n.b)), n.start) }
            case .exportNamed:
                found = true
                if n.a != 0 {
                    var failure: (JustAtom, UInt32)?
                    boundNames(of: NodeID(n.a)) { a in
                        if failure == nil && !exported.insert(a).inserted { failure = (a, n.start) }
                    }
                    if let f = failure { throw fail("Cannot export a duplicate name '\(name(of: f.0))'.", at: Int(f.1)) }
                } else {
                    for sp in ast.items(ASTList(start: n.b, count: n.c)) {
                        let spn = ast[sp]
                        try addExport(exportName(NodeID(spn.b)), spn.start)
                        if n.d == 0 { locals.append((UInt32(bitPattern: ast[NodeID(spn.a)].a), ast[NodeID(spn.a)].start)) }
                    }
                }
            default:
                break
            }
        }
        if !found || locals.isEmpty { return }

        var pending = Set<JustAtom>()
        for l in locals where !imported.contains(l.atom) { pending.insert(l.atom) }
        if !pending.isEmpty { collectDeclared(body, &pending) }
        if !pending.isEmpty {
            for l in locals where pending.contains(l.atom) {
                throw fail("Exported binding '\(name(of: l.atom))' needs to refer to a top-level declared variable.", at: Int(l.offset))
            }
        }
    }

    private func name(of atom: JustAtom) -> String { justAtomToSwiftString(atoms.sink.heap, atom) }

    /// The atom of an export name: an identifier's atom, or a string literal's content.
    private func exportName(_ id: NodeID) -> JustAtom {
        let n = ast[id]
        return n.kind == .stringLit ? stringAtom(ast.lit(Int(n.a))) : UInt32(bitPattern: n.a)
    }

    func stringAtom(_ l: JustLit) -> JustAtom {
        let units = ast.litUnits(l)
        return units.withUnsafeBufferPointer { atoms.sink.intern(units16: $0) }
    }

    // MARK: declared names

    /// Remove from `pending` every name declared at the module's top level.
    private func collectDeclared(_ body: ASTList, _ pending: inout Set<JustAtom>) {
        for i in 0..<Int(body.count) {
            if pending.isEmpty { return }
            var id = ast.lists[Int(body.start) + i]
            var n = ast[id]
            if n.kind == .exportNamed && n.a != 0 { id = NodeID(n.a); n = ast[id] }
            else if n.kind == .exportDefault { id = NodeID(n.a); n = ast[id] }
            switch n.kind {
            case .varDecl:
                if n.op != VarKind.var.rawValue { boundNames(of: id) { pending.remove($0) } }
                else { collectVars(id, &pending) }
            case .function:
                let nm = ast.funcs[Int(n.a)].name
                if nm != 0 { pending.remove(UInt32(bitPattern: ast[nm].a)) }
            case .classNode:
                if n.a != 0 { pending.remove(UInt32(bitPattern: ast[NodeID(n.a)].a)) }
            default:
                collectVars(id, &pending)
            }
        }
    }

    /// `var` declarations in a statement (not entering functions).
    private func collectVars(_ id: NodeID, _ pending: inout Set<JustAtom>) {
        if id == 0 || pending.isEmpty { return }
        let n = ast[id]
        switch n.kind {
        case .varDecl:
            if n.op == VarKind.var.rawValue { boundNames(of: id) { pending.remove($0) } }
        case .block:
            for s in ast.items(ASTList(start: n.a, count: n.b)) { collectVars(s, &pending) }
        case .ifStmt: collectVars(NodeID(n.b), &pending); collectVars(NodeID(n.c), &pending)
        case .forStmt: collectVars(NodeID(n.a), &pending); collectVars(NodeID(n.d), &pending)
        case .forIn, .forOf: collectVars(NodeID(n.a), &pending); collectVars(NodeID(n.c), &pending)
        case .whileStmt, .labeled, .withStmt: collectVars(NodeID(n.b), &pending)
        case .doWhile: collectVars(NodeID(n.a), &pending)
        case .switchStmt:
            for c in ast.items(ASTList(start: n.b, count: n.c)) {
                let cn = ast[c]
                for s in ast.items(ASTList(start: cn.b, count: cn.c)) { collectVars(s, &pending) }
            }
        case .tryStmt:
            collectVars(NodeID(n.a), &pending)
            if n.b != 0 { collectVars(NodeID(ast[NodeID(n.b)].b), &pending) }
            collectVars(NodeID(n.c), &pending)
        default: break
        }
    }

    /// The names a declaration binds: a `varDecl` (all declarators, patterns included), a function or a class.
    private func boundNames(of decl: NodeID, _ f: (JustAtom) -> Void) {
        let n = ast[decl]
        switch n.kind {
        case .varDecl:
            for d in ast.items(ASTList(start: n.a, count: n.b)) { bindingNames(NodeID(ast[d].a), f) }
        case .function:
            let nm = ast.funcs[Int(n.a)].name
            if nm != 0 { f(UInt32(bitPattern: ast[nm].a)) }
        case .classNode:
            if n.a != 0 { f(UInt32(bitPattern: ast[NodeID(n.a)].a)) }
        default: break
        }
    }

    private func bindingNames(_ id: NodeID, _ f: (JustAtom) -> Void) {
        if id == 0 { return }
        let n = ast[id]
        switch n.kind {
        case .identifier: f(UInt32(bitPattern: n.a))
        case .arrayPattern, .objectPattern:
            for e in ast.items(ASTList(start: n.a, count: n.b)) { bindingNames(e, f) }
        case .patternProp: bindingNames(NodeID(n.b), f)
        case .assignPattern, .rest: bindingNames(NodeID(n.a), f)
        default: break
        }
    }
}
