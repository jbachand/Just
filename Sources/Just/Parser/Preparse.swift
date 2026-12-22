// Preparse.swift — PARSE-13: the parser half of lazy compile (V8 model, D69; docs/JUST_PARSER.md §11).
//
// A function whose body is at least `options.lazyMinBytes` long is parsed normally, then at its closing `}`:
//   1. its subtree is validated on its own (early errors; the first one is kept and reported when the program-level
//      walk reaches the function, so source order and "a syntax error later in the file wins" are as eager),
//   2. it is analyzed on its own by PARSE-11 (`analyzeStandalone`): the names it takes from enclosing code, in
//      first-reference order, are the record,
//   3. the arena is rewound to the start of its parameters (nodes, lists, literals, cooked units, function records):
//      the `function` node stays, with `FF.lazy`, no params / body and `ASTFunc.lazy` = the record.
// So the arena holds one function body at a time, the outer analysis (PARSE-11 `analyzeLazyFunction`) never sees the
// body, and the first call re-lexes and parses only that text (`parseLazyFunction`). Bodies with a direct eval or `with`
// stay eager, and a unit that has either anywhere is re-parsed eagerly (`JustParser.parse` falls back): PARSE-12's
// facts (var objects, hops) need the whole unit.
//
// Not preparsed (kept eager): arrows, class members and anything inside a class body (private names resolve through
// the class), generators / async are fine. Script and module code only (not eval / `Function` bodies).

nonisolated struct JustLazyMark {
    var nodes: Int, lists: Int, lits: Int, units: Int
    var records: Int, free: Int, errors: Int
    var paramsStart: UInt32
}

/// Per-parse preparse state (`JustParser.pre`).
nonisolated final class JustPreparse {
    let table = JustLazyTable()
    var sub: JustScopes? = nil
    var validator: JustEarlyValidator? = nil
    /// Skip validation (re-parse of text that was validated at load).
    var trusted = false
    /// A direct eval / `with` was seen: no more bodies are dropped.
    var dynamicSeen = false
    var made = 0
    /// A first-call re-parse: the function being compiled is not dropped again (nested ones may be).
    var skipRoot = false
    /// A body is being validated ahead of the program walk (`fail` leaves position-less errors position-less).
    var validating = false
    /// The unit has eval / `with`: `JustParser.parse` re-parses it eagerly.
    var fallback = false
    /// Earliest unresolved private-name reference found in a dropped body (reported at program end like eager).
    var pendingPrivate: JustParseError? = nil
    // Statistics.
    var droppedNodes = 0, droppedBytes = 0, peakNodes = 0
}

nonisolated extension JustParser {

    /// At the `(` of a function's parameters (record already added): remember the arena position, or nil when the
    /// function cannot be dropped.
    @inline(__always)
    func lazyBegin(_ idx: Int32, _ syntax: FuncSyntax, paramsStart: UInt32) -> JustLazyMark? {
        guard let pre, classDepth == 0, !pre.dynamicSeen else { return nil }
        if pre.skipRoot { pre.skipRoot = false; return nil }
        switch syntax {
        case .declaration, .expression, .method, .getter, .setter: break
        default: return nil
        }
        return JustLazyMark(nodes: ast.nodes.count, lists: ast.lists.count, lits: ast.lits.count,
                            units: lx.arena.units.count, records: pre.table.records.count, free: pre.table.free.count,
                            errors: pre.table.errors.count, paramsStart: paramsStart)
    }

    /// At the closing `}` (current token), function record `idx` complete and node `n` made. Returns the node to use:
    /// `n`, or a fresh `function` node when the body was dropped.
    func lazyEnd(_ m: JustLazyMark, idx: Int32, node n: NodeID, start s: UInt32, syntax: FuncSyntax, outerStrict: Bool,
                 pc: UInt32, ff: UInt32) -> NodeID {
        let pre = self.pre!
        let f = ast.funcs[Int(idx)]
        let end = lx.token.end
        pre.peakNodes = max(pre.peakNodes, ast.nodes.count)
        if Int(f.bodyEnd - f.bodyStart) < options.lazyMinBytes { return n }
        // Direct eval / `with` in the body: keep it (and the unit goes eager at the end if anything was dropped).
        let nodes = ast.nodes.base
        var i = m.nodes
        let cnt = ast.nodes.count
        var pending: JustParseError? = nil
        while i < cnt {
            let nd = nodes[i]
            if nd.kind == .withStmt { pre.dynamicSeen = true; return n }
            if nd.kind == .call && nd.flags & NF.optional == 0 {
                let c = nodes[Int(nd.a)]
                if c.kind == .identifier && JustAtom(bitPattern: c.a) == atoms.eval { pre.dynamicSeen = true; return n }
            }
            if nd.kind == .privateName && nd.flags & PNF.resolved == 0 && pending == nil
                && !options.evalPrivateNames.contains(UInt32(bitPattern: nd.a)) {
                pending = undeclaredPrivateName(NodeID(i))
            }
            i += 1
        }
        // 1. early errors of the body, kept for the program-level walk.
        var errIndex: Int32 = -1
        if !pre.trusted {
            let v = pre.validator ?? JustEarlyValidator(self)
            pre.validator = v
            pre.validating = true
            defer { pre.validating = false }
            do throws(JustParseError) { try v.runFunction(n, outerStrict: outerStrict) }
            catch {
                pre.validator = nil                       // its tables are mid-walk: never reuse
                pre.table.errors.append(error)
                errIndex = Int32(pre.table.errors.count - 1)
            }
        }
        // 2. the free names (skipped when the body is invalid: the whole compile fails with that error).
        var freeStart = 0, freeCount = 0
        var order: Int32 = 0
        let sc: JustScopes
        if let x = pre.sub { sc = x } else {
            sc = JustScopes(ast: ast, dyn: JustDynamicScopes(ast: ast, atoms: atoms))
            sc.argumentsAtom = atoms.arguments
            pre.sub = sc
        }
        if errIndex < 0 {
            order = sc.analyzeStandalone(n, funcIndex: idx, firstNode: m.nodes)
        }
        // Keep this function's error ahead of the rewind: nested records' tables are dropped with their bodies.
        var myError: JustParseError? = nil
        if errIndex >= 0 { myError = pre.table.errors[Int(errIndex)] }
        if let p = pending, pre.pendingPrivate == nil || p.offset < pre.pendingPrivate!.offset { pre.pendingPrivate = p }
        let t = pre.table
        let freeTmp = errIndex < 0 ? Array(UnsafeBufferPointer(start: sc.lazyFree.base, count: sc.lazyFree.count)) : []
        // 3. rewind.
        pre.droppedNodes += cnt - m.nodes
        pre.droppedBytes += Int(f.bodyEnd - f.bodyStart)
        ast.nodes.truncate(to: m.nodes)
        ast.lists.truncate(to: m.lists)
        ast.lits.truncate(to: m.lits)
        lx.arena.units.truncate(to: m.units)
        ast.funcs.truncate(to: Int(idx) + 1)
        t.records.truncate(to: m.records)
        t.free.truncate(to: m.free)
        if t.errors.count > m.errors { t.errors.removeSubrange(m.errors...) }
        freeStart = t.free.count
        for e in freeTmp { t.free.append(e) }
        freeCount = freeTmp.count
        var errOut: Int32 = -1
        if let e = myError { t.errors.append(e); errOut = Int32(t.errors.count - 1) }
        var rec = JustLazyRecord()
        rec.funcIndex = idx; rec.paramsStart = m.paramsStart; rec.pc = pc; rec.ff = ff; rec.outerStrict = outerStrict
        rec.freeStart = Int32(freeStart); rec.freeCount = Int32(freeCount); rec.errorIndex = errOut
        rec.orderCount = order; rec.nodeCount = Int32(cnt - m.nodes)
        t.records.append(rec)
        var r = ast.funcs[Int(idx)]
        r.params = ASTList(); r.body = ASTList()
        r.flags |= FF.lazy
        r.lazy = Int32(t.records.count - 1)
        let nn = ast.add(.function, start: s, end: end, op: syntax.rawValue, a: idx)
        r.node = nn
        ast.funcs[Int(idx)] = r
        pre.made += 1
        return nn
    }

    /// End of the program, before validation: re-check what the dropped bodies could not (private names, dynamic scope).
    /// Returns false when the unit must be re-parsed eagerly.
    func lazyProgramEnd() throws(JustParseError) -> Bool {
        guard let pre, pre.made > 0 else { return true }
        if JustDynamicScopes(ast: ast, atoms: atoms).containsDynamicScope() { return false }
        return true
    }

    /// Entry of the first call (`JustLazy.compile`): re-parse one function's text. The result is a program (kind
    /// functionBody) with one expression statement holding the function (`funcs[1]`); no early errors are checked.
    static func parseLazyFunction(_ p: JustLazyPayload, atoms: JustParserAtoms) throws(JustParseError) -> JustAST {
        var o = p.options
        o.strict = p.record.outerStrict
        let ps = JustParser(source: p.source, atoms: atoms, options: o)
        ps.pre?.trusted = true
        ps.pre?.skipRoot = true
        var rec = ASTFunc()
        rec.parent = -1; rec.syntax = 0
        rec.kind = JustFnKind.script
        _ = ps.ast.addFunc(rec)
        ps.fn.funcIndex = 0
        ps.fn.strict = p.record.outerStrict
        ps.lx.strict = p.record.outerStrict
        let at = p.record.paramsStart
        ps.lx.restore(JustLexState(pos: Int(at), token: JustToken(type: JT.semicolon, flags: 0, start: at, end: at),
                                   prevEnd: at, arenaCount: ps.lx.arena.units.count, tmplCount: 0))
        try ps.lx.next()
        var name: NodeID = 0
        if p.nameAtom != 0 {
            name = ps.ast.add(.identifier, start: p.nameStart, end: p.nameEnd, a: Int32(bitPattern: p.nameAtom))
        }
        let syn = FuncSyntax(rawValue: p.syntax) ?? .expression
        let fnode = try ps.parseFunctionTail(p.srcStart, syntax: syn, name: name, kind: p.kind,
                                             ff: p.record.ff, pc: p.record.pc)
        let stmt = ps.ast.add(.exprStmt, start: p.srcStart, end: p.srcEnd, a: fnode)
        let m = ps.ast.listMark()
        ps.ast.listPush(stmt)
        let body = ps.ast.listEnd(m)
        var f0 = ps.ast.funcs[0]
        f0.body = body
        if p.record.outerStrict { f0.flags |= FF.strict }
        f0.srcEnd = UInt32(ps.lx.count); f0.bodyEnd = f0.srcEnd
        let root = ps.ast.add(.program, start: 0, end: UInt32(ps.lx.count), op: ProgramKind.functionBody.rawValue, a: 0)
        f0.node = root
        ps.ast.funcs[0] = f0
        ps.ast.root = root
        return ps.ast
    }
}
