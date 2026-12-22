// Delay allocating an implicit arguments object until a lookup can expose its identity.
nonisolated extension JustEmitter {
    func canElideArguments(_ rec: JustFnScope, _ params: [NodeID]) -> Bool {
        guard rec.flags & (SFF.arrow | SFF.hasWith | SFF.hasDirectEval | SFF.argumentsEscape) == 0,
              rec.argumentsB >= 0, bkind(rec.argumentsB) == BK.arguments,
              bflags(rec.argumentsB) & (BF.captured | BF.evalVisible | BF.assigned) == 0 else { return false }
        if rec.flags & SFF.mappedArguments != 0 {
            for p in params {
                let b = declared(p)
                if b < 0 || bflags(b) & (BF.assigned | BF.evalVisible | BF.captured) != 0 { return false }
            }
        }
        return true
    }

    func emitElidedArgumentsRead(_ n: ASTNode, value: Bool) throws -> Bool {
        guard let args = fn.lazyArguments, kind(NodeID(n.a)) == .identifier,
              sc.localBinding(NodeID(n.a)) == args.binding else { return false }
        if n.kind == .member {
            assert(sc.atomOf(NodeID(n.b)) == sc.lengthAtom)
            pat(JustPatSub.argLen, args.slot, pushes: 1)
        } else {
            try expr(NodeID(n.b), value: true)
            pat(JustPatSub.argAt, args.slot, args.mapping, pops: 1, pushes: 1)
        }
        if !value { drop() }
        return true
    }
}
