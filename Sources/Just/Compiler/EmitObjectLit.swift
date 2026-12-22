// EmitObjectLit.swift — PARSE-23: object literals with every member kind (ES 13.2.5 PropertyDefinitionEvaluation).
//
// Emitted shape (no new VM arm: PARSE-19's `classOp method` and PARSE-18's `pattern objSpread` sub-ops):
//   object                                            -> [o]
//   [dup; putLoc H]                                   only when a method uses `super`: H = the home object local
//   data members: PARSE-16 (`objectMember`, EmitLiterals.swift: defineField / defineByVal / setProtoLit)
//   `...e`:              e; pattern objSpread         [o v] -> [o]       CopyDataProperties
//   methods / accessors: dup; (key; pattern toKey); fclosure k; classOp method kind|enumerable(|computed) atom
//                                                     [o o (key) f] -> [o] DefineMethodProperty (enumerable),
//                                                     SetFunctionName ("get x" / "set x" / "[desc]")
//   [closeLoc H; undefined -> H]                      each evaluation gets its own home cell
// Methods are compiled as PARSE-19 class members of kind `.method` (EmitClassFunc.swift): no `prototype`, not
// constructors (generator / async generator methods get theirs from the function kind), the home object captured as
// an extra closure variable when the method or an arrow inside it uses `super.x` / `super[k]` / `super.m()`.

nonisolated extension JustEmitter {

    func objectLiteral(_ id: NodeID, value: Bool) throws {
        op(.object, pushes: 1)
        let props = Array(ast.items(ast.listAB(id)))
        var home: Int32 = -1
        for p in props where isMethodMember(p) {
            let f = ast.funcs[Int(node(NodeID(node(p).b)).a)]
            if f.flags & FF.usesSuperProperty != 0 { home = fn.newLocal(); dup(); putLocal(home); break }
        }
        for p in props {
            let pn = node(p)
            if pn.kind == .spread {
                try expr(NodeID(pn.a), value: true)
                pat(JustPatSub.objSpread, pops: 2, pushes: 1)
                continue
            }
            if isMethodMember(p) { try objectMethod(p, home: home); continue }
            if try objectMember(p) { continue }                       // PARSE-16: data members
            throw unsupported("object literal member")
        }
        if home >= 0 { op(.closeLoc, JustLOps(home)); pushUndef(); putLocal(home) }   // the local does not keep o alive
        if !value { drop() }
    }

    private func isMethodMember(_ p: NodeID) -> Bool {
        let pn = node(p)
        guard pn.kind == .property else { return false }
        let pk = PropKind(rawValue: pn.op) ?? .method
        return pk == .method || pk == .getter || pk == .setter
    }

    /// `m(){}` / `get x(){}` / `set x(v){}` / `*g(){}` / `async m(){}` / `async *g(){}`, any key: [o] -> [o].
    private func objectMethod(_ p: NodeID, home: Int32) throws {
        let pn = node(p)
        let pk = PropKind(rawValue: pn.op) ?? .method
        let kc: Int32 = pk == .method ? 0 : pk == .getter ? 1 : 2
        dup()
        let (atom, computed) = try objectKey(NodeID(pn.a), computed: pn.flags & NF.computed != 0)
        let fk = try compileClassMember(NodeID(pn.b), .method, home: home)
        op(.fclosure, JustLOps(Int32(fk)), pushes: 1)
        clsOp(JustClassSub.method, kc | JustClassSub.mEnumerable | (computed ? JustClassSub.mComputed : 0),
              Int32(bitPattern: atom), pops: computed ? 3 : 2)
    }

    /// A member key: (atom, false) for a static name, or (0, true) after pushing ToPropertyKey(key).
    private func objectKey(_ k: NodeID, computed: Bool) throws -> (JustAtom, Bool) {
        if !computed {
            switch kind(k) {
            case .identifier: return (sc.atomOf(k), false)
            case .stringLit: return (try stringLiteralAtom(k), false)
            case .numberLit: return (numberKeyAtom(k), false)
            case .bigintLit: break
            default: throw unsupported("object literal key \(kind(k))")
            }
        }
        try expr(k, value: true)
        pat(JustPatSub.toKey, pops: 1, pushes: 1)
        return (0, true)
    }
}
