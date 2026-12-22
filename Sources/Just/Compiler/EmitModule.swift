// EmitModule.swift — PARSE-20: module code at the compiler level (ES 16.2): the module function, its environment cells,
// import / export codegen, top-level await, and the record CORE-22 (the module runtime: loading, linking, evaluation,
// namespace objects) consumes. The interface is documented in docs/JUST_ENGINE.md "PARSE-20" and below.
//
// The module body compiles to ONE bytecode function (JustFnKind.module, strict, no arguments; `this` = undefined).
// Its module environment = its CLOSURE VARIABLES ("cells"): detached var refs CORE-22 creates at link time and hands
// to the function object (word b), never made by a frame:
//   * every module-scope binding that is exported, captured by a nested function, or imported;
//   * a hidden `*default*` cell for `export default <expression>` / an anonymous default function or class.
// Inside the module function a cell is `.closure(k)`: getVarRef(Check) / putVarRef(Check); a nested function
// captures it as a NON-local closure variable (index k into the module function's var refs), so a hoisted function
// can be made at link time (InitializeEnvironment) from its code + the module function's refs, before the body runs.
// Module-scope bindings that are none of the above stay plain locals of the module function.
//
// Cells by kind (JustModuleCell.kind), what CORE-22 puts in them before the body runs:
//   .undefined       var bindings (and the hidden `this` if an arrow captures it)
//   .uninitialized   let / const / class bindings and `*default*` for an expression (TDZ until the body initializes)
//   .function        a hoisted function declaration: the closure of `children[child]` over the module's refs
//   .imported        an import binding: the SAME var ref as the exporter's cell (ResolveExport), live by construction
//   .namespace       `import * as ns`: a cell holding the module namespace object (GetModuleNamespace)
// Reads of imports always check the TDZ (cyclic graphs): getVarRefCheck. Assignment to an import compiles the value,
// then `moduleOp assignImport` (TypeError at run time, CORE-22).
// Top-level await (an `await` / `for await` outside every nested function): the module function is compiled as an
// async function (asyncStart + reject region): calling it returns the evaluation promise (AsyncModuleExecutionFulfilled
// / Rejected hooks hang off it). Without top-level await it returns undefined; a throw propagates.
// CORE-22: `import.meta` / `import()` compile to `moduleOp meta` / `moduleOp dynamicImport` and an assignment to an
// import binding to `moduleOp assignImport` (a TypeError at run time); VM/ModuleOps.swift finds the running module by
// the code's JustSource. Not compiled: `import source` / `import defer`. Static import attributes are recorded per
// request (`requestAttributes`, BRG-17); CORE-22's loading checks them (`type: "json"` = a JSON module).

nonisolated enum JustModuleCellKind: UInt8 { case undefined = 0, uninitialized, function, imported, namespace }

nonisolated struct JustModuleCell {
    var name: JustAtom                 // the binding's name (`*default*` for the hidden default cell)
    var kind: JustModuleCellKind
    var child: Int32 = -1              // .function: index into the module code's children
    var binding: Int32 = -1            // PARSE-11 binding (-1: `*default*`)
}
/// ImportEntry (ES Table 55): `importName` 0 = namespace import (`import * as`).
nonisolated struct JustModuleImport {
    var request: Int32                 // index into requests
    var importName: JustAtom
    var localName: JustAtom
    var cell: Int32
}
/// ExportEntry (ES Table 57). Local: request -1, cell >= 0. Indirect: request >= 0, cell -1, importName 0 =
/// `export * as name from`. Star (`export * from`): in `starExports` (request indices) instead.
nonisolated struct JustModuleExport {
    var exportName: JustAtom
    var localName: JustAtom = 0
    var cell: Int32 = -1
    var request: Int32 = -1
    var importName: JustAtom = 0
}

/// The compiled module: everything CORE-22's Source Text Module Record needs from the compiler.
nonisolated struct JustModuleCode {
    var code: UnsafeMutablePointer<JustCode>
    var requests: [JustAtom] = []      // [[RequestedModules]] specifiers, source order, deduplicated
    /// BRG-17: each request's `with { … }` attributes (key, value), parallel to `requests` (ModuleRequest
    /// equality = specifier + attributes, so one specifier with two `type`s is two requests).
    var requestAttributes: [[(key: JustAtom, value: JustAtom)]] = []
    var cells: [JustModuleCell] = []   // = the module function's closure variables, in order
    var imports: [JustModuleImport] = []
    var localExports: [JustModuleExport] = []
    var indirectExports: [JustModuleExport] = []
    var starExports: [Int32] = []
    var hasTopLevelAwait = false
}

nonisolated extension JustEmitter {

    /// Compile a module goal (ProgramKind.module) to its module function and records.
    func compileModule() throws -> JustModuleCode {
        let pf = ast.funcs[0]
        guard ProgramKind(rawValue: node(ast.root).op) == .module else { throw unsupported("not module code") }
        let m = EFn(funcIndex: 0, rec: 0, parent: nil, isArrow: false, isGlobal: false, isStrict: true, name: "?")
        fn = m
        moduleFn = m
        defer { moduleFn = nil; moduleEnv = [:] }
        var out = JustModuleCode(code: UnsafeMutablePointer(bitPattern: 8)!)
        let tla = hasTopLevelAwait()
        out.hasTopLevelAwait = tla
        m.isAsync = tla

        // 1. Cells: every module-scope binding that is exported, captured or imported.
        let top = enterScope()
        let rec = sc.fns[0]
        var seen = Set<Int32>()
        for s in [rec.scope, rec.paramScope, rec.varScope] where s >= 0 && seen.insert(s).inserted {
            var b = sc.scopes[Int(s)].first
            while b >= 0 {
                let r = sc.bindings[Int(b)]
                let isImport = r.kind == BK.import || r.kind == BK.importNamespace
                if isImport || r.flags & (BF.exported | BF.captured) != 0 {
                    let kind: JustModuleCellKind
                    switch r.kind {
                    case BK.import: kind = .imported
                    case BK.importNamespace: kind = .namespace
                    case BK.let, BK.const, BK.class: kind = .uninitialized
                    default: kind = .undefined                    // var, function (made .function below), this
                    }
                    moduleEnv[b] = Int32(out.cells.count)
                    out.cells.append(JustModuleCell(name: r.name, kind: kind, binding: b))
                } else {
                    declare(b, in: top)
                }
                b = r.next
            }
        }
        // 2. Records, and the hidden `*default*` cell.
        var defaultCell: Int32 = -1
        try moduleRecords(pf.body, &out, &defaultCell)
        m.closureVars = out.cells.indices.map { JustClosureVar(isLocal: false, isArg: false, index: Int32($0)) }

        // 3. Prologue: `this`, hoisted functions (cells: made by CORE-22 at link time; locals: here), TDZ.
        if rec.thisB >= 0 {
            pushUndef()
            if moduleEnv[rec.thisB] == nil { declare(rec.thisB, in: top) }
            emitInit(rec.thisB)
        }
        for d in moduleFunctionDecls(pf.body) {
            let k = try compileChild(d)
            let nm = ast.funcs[Int(node(d).a)].name
            let b = nm != 0 ? declared(nm) : -1
            if b < 0 {                                           // `export default function () {}`
                m.children[k]?.pointee.info.nameAtom = JA.default_
                m.children[k]?.pointee.nameAtom = JA.default_
                out.cells[Int(defaultCell)].kind = .function; out.cells[Int(defaultCell)].child = Int32(k)
            } else if let e = moduleEnv[b] {
                out.cells[Int(e)].kind = .function; out.cells[Int(e)].child = Int32(k)
            } else {
                op(.fclosure, JustLOps(Int32(k)), pushes: 1)
                emitInit(b)
            }
        }
        initTDZ(top)

        // 4. Body (async when it awaits at the top level).
        let lReject = newLabel()
        var region: Int32 = -1
        if tla {
            m.promiseLoc = m.newLocal()
            op(.asyncStart, JustLOps(m.promiseLoc))
            region = tryBegin(handler: lReject)
        }
        moduleDefaultCell = defaultCell
        try stmtList(pf.body, completion: false)
        if fn.reachable { retUndef() }
        if tla {
            tryEnd(region)
            bind(lReject)
            loadRaw(m.promiseLoc); op(.asyncReject, pops: 2, pushes: 1); rawRet()
        }
        var info = JustFunctionInfo(kind: JustFnKind.module, flags: JustFnFlags.strict)
        fillInfo(&info, pf)
        out.code = try finish(m, info: info)
        return out
    }

    /// The statement form of an import / export (stmt dispatch, EmitDispatch.swift).
    func moduleItem(_ id: NodeID, _ n: ASTNode) throws {
        guard moduleFn != nil, fn === moduleFn else { throw unsupported("import / export outside module code") }
        switch n.kind {
        case .exportNamed:
            if n.a != 0 { try stmt(NodeID(n.a), completion: false) }
        case .exportDefault:
            let a = NodeID(n.a)
            if n.op == 1 { return }                              // hoisted function (prologue / link time)
            if n.op == 2 && kind(a) == .classNode && node(a).a != 0 { try stmt(a, completion: false); return }
            try expr(a, value: true, name: JA.default_)          // NamedEvaluation "default" for anonymous functions
            op(.putVarRef, JustLOps(moduleDefaultCell), pops: 1)
        default: break                                           // import, export *: linking only
        }
    }

    /// A store to a module cell from the module function (`k` = cell) or a nested function (`k` = its closure var).
    func moduleCellStore(_ k: Int32, _ b: Int32, _ id: NodeID, keep: Bool) throws {
        let kd = bkind(b)
        if keep { dup() }
        if kd == BK.import || kd == BK.importNamespace {     // CORE-22: an immutable binding (TypeError at run time)
            op(.classOp, JustLOps(JustModuleSub.assignImport, k, 0), pops: 1)
            return
        }
        if sc.word(id) & RW.decl != 0 && fn === moduleFn {       // the declaration's own initialization
            op(.putVarRef, JustLOps(k), pops: 1)
            return
        }
        if kd == BK.const { throw unsupported("assignment to a constant") }
        op(isLexical(b) ? .putVarRefCheck : .putVarRef, JustLOps(k), pops: 1)
    }

    // MARK: Records

    private func moduleRecords(_ body: ASTList, _ out: inout JustModuleCode, _ defaultCell: inout Int32) throws {
        func name(_ id: NodeID) throws -> JustAtom { kind(id) == .stringLit ? try stringLiteralAtom(id) : sc.atomOf(id) }
        func request(_ s: NodeID, _ attrs: ASTList = ASTList()) throws -> Int32 {
            let a = try stringLiteralAtom(s)
            var at: [(key: JustAtom, value: JustAtom)] = []
            for x in ast.items(attrs) {
                let xn = node(x)
                at.append((try name(NodeID(xn.a)), try stringLiteralAtom(NodeID(xn.b))))
            }
            at.sort { $0.key < $1.key }
            for i in out.requests.indices where out.requests[i] == a {
                let o = out.requestAttributes[i]
                if o.count == at.count && zip(o, at).allSatisfy({ $0.key == $1.key && $0.value == $1.value }) { return Int32(i) }
            }
            out.requests.append(a)
            out.requestAttributes.append(at)
            return Int32(out.requests.count - 1)
        }
        func makeDefaultCell(_ k: JustModuleCellKind) -> Int32 {
            defaultCell = Int32(out.cells.count)
            out.cells.append(JustModuleCell(name: atoms.atom("*default*"), kind: k))
            return defaultCell
        }
        var localExports: [(exportName: JustAtom, local: NodeID)] = []
        for s in ast.items(body) {
            let n = node(s)
            switch n.kind {
            case .importDecl:
                guard n.op == 0 else { throw unsupported("import source / import defer") }
                let r = try request(NodeID(n.a), ASTList(start: n.d, count: n.e))
                for sp in ast.items(ast.listBC(s)) {
                    let spn = node(sp)
                    let local = NodeID(spn.b)
                    let b = declared(local)
                    guard b >= 0, let cell = moduleEnv[b] else { throw unsupported("import binding") }
                    let imp: JustAtom
                    switch ImportKind(rawValue: spn.op) ?? .named {
                    case .named: imp = try name(NodeID(spn.a))
                    case .default: imp = JA.default_
                    case .namespace: imp = 0
                    }
                    out.imports.append(JustModuleImport(request: r, importName: imp, localName: sc.atomOf(local), cell: cell))
                }
            case .exportAll:
                let r = try request(NodeID(n.a), ASTList(start: n.c, count: n.d))
                if n.b == 0 { out.starExports.append(r) }
                else { out.indirectExports.append(JustModuleExport(exportName: try name(NodeID(n.b)), request: r)) }
            case .exportNamed:
                if n.a != 0 {
                    var leaves: [NodeID] = []
                    let d = NodeID(n.a)
                    switch kind(d) {
                    case .varDecl: for x in ast.items(ast.listAB(d)) { patternLeaves(NodeID(node(x).a), into: &leaves) }
                    case .function: leaves.append(ast.funcs[Int(node(d).a)].name)
                    case .classNode: leaves.append(NodeID(node(d).a))
                    default: throw unsupported("export declaration")
                    }
                    for t in leaves { localExports.append((sc.atomOf(t), t)) }
                } else if n.d != 0 {                             // export { a as b } from 'm'
                    let r = try request(NodeID(n.d), ASTList(start: n.e, count: Int32(n.op)))
                    for sp in ast.items(ast.listBC(s)) {
                        let spn = node(sp)
                        out.indirectExports.append(JustModuleExport(exportName: try name(NodeID(spn.b)),
                                                                    request: r, importName: try name(NodeID(spn.a))))
                    }
                } else {
                    for sp in ast.items(ast.listBC(s)) {
                        let spn = node(sp)
                        localExports.append((try name(NodeID(spn.b)), NodeID(spn.a)))
                    }
                }
            case .exportDefault:
                let a = NodeID(n.a)
                let named: NodeID = n.op == 1 ? ast.funcs[Int(node(a).a)].name : n.op == 2 && kind(a) == .classNode ? NodeID(node(a).a) : 0
                if named != 0 {
                    localExports.append((JA.default_, named))
                } else {
                    let c = makeDefaultCell(n.op == 1 ? .function : .uninitialized)
                    out.localExports.append(JustModuleExport(exportName: JA.default_, localName: atoms.atom("*default*"), cell: c))
                }
            default: break
            }
        }
        // ParseModule step 10: an export of an imported name is an indirect export of the import (namespace imports
        // stay local exports of their cell).
        for (exportName, local) in localExports {
            let la = sc.atomOf(local)
            if let imp = out.imports.first(where: { $0.localName == la }), imp.importName != 0 {
                out.indirectExports.append(JustModuleExport(exportName: exportName, request: imp.request, importName: imp.importName))
                continue
            }
            let b = moduleBinding(la)
            guard b >= 0, let cell = moduleEnv[b] else { throw unsupported("export of an undeclared name") }
            out.localExports.append(JustModuleExport(exportName: exportName, localName: la, cell: cell))
        }
    }

    /// The module-scope binding named `a` (-1: none).
    private func moduleBinding(_ a: JustAtom) -> Int32 {
        let rec = sc.fns[0]
        for s in [rec.varScope, rec.paramScope, rec.scope] where s >= 0 {
            var b = sc.scopes[Int(s)].first
            while b >= 0 { if sc.bindings[Int(b)].name == a { return b }; b = sc.bindings[Int(b)].next }
        }
        return -1
    }

    /// Function declarations at the module top level (plain, exported, default).
    private func moduleFunctionDecls(_ body: ASTList) -> [NodeID] {
        var out: [NodeID] = []
        for s0 in ast.items(body) {
            let s = sc.unlabel(s0)
            let n = node(s)
            switch n.kind {
            case .function: out.append(s)
            case .exportNamed where n.a != 0 && kind(NodeID(n.a)) == .function: out.append(NodeID(n.a))
            case .exportDefault where n.op == 1: out.append(NodeID(n.a))
            default: break
            }
        }
        return out
    }

    /// An `await` or `for await` outside every nested function (ES: the module is [[HasTLA]]).
    private func hasTopLevelAwait() -> Bool {
        var spans: [(UInt32, UInt32)] = []
        for i in 1..<ast.funcs.count { spans.append((ast.funcs[i].srcStart, ast.funcs[i].srcEnd)) }
        for i in 1..<ast.nodes.count {
            let n = ast.nodes.base[i]
            guard n.kind == .awaitExpr || (n.kind == .forOf && n.flags & NF.await != 0) else { continue }
            if !spans.contains(where: { n.start >= $0.0 && n.start < $0.1 }) { return true }
        }
        return false
    }
}

nonisolated extension JustDriver {
    /// Compile `source` as a module (the module goal: strict, `await` reserved, import / export) to its module
    /// function and records (EmitModule.swift header). CORE-22's ParseModule calls this; `JustContext.eval(kind:
    /// .module)` stays CORE-22's.
    static func compileModule(_ source: String, heap: JustHeapPtr, options: JustDriverOptions = JustDriverOptions(),
                              flags: JustLowerFlags? = nil) throws -> JustModuleCode {
        justSourceCompiles &+= 1                                 // DOM-16: zero-boot-evaluation test
        let flags = flags ?? heap.pointee.lowerFlags            // FIX-03: the heap's (JustOptions.passes)
        let bytes = Array(source.utf8)
        // CORE-22: the module's URL names its code in stacks and keys import.meta / import() referrers (ModuleOps).
        let fn = options.filename
        let url: JustAtom = fn.isEmpty || (fn.hasPrefix("<") && fn.hasSuffix(">")) ? JA.null : justAtom(heap, fn)
        let src = bytes.withUnsafeBufferPointer { justSourceCreate($0, url: url) }
        defer { justSourceRelease(src) }
        if url != JA.null, options.registerSource { JustScriptSources.register(src, url: fn) }   // MISC-11
        var o = options
        o.goal = .module
        let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
        let ast = try parse(justSourceBuffer(src), atoms: atoms, options: o)
        let scopes = JustScopes.analyze(ast, atoms: atoms)
        let emitter = JustEmitter(heap: heap, ast: ast, scopes: scopes, flags: flags)
        emitter.dump = o.dump || justDumpCode
        emitter.source = src
        do {
            let m = try emitter.compileModule()
            if justDumpCode && !o.dump { print(emitter.dumpText, terminator: "") }
            return m
        } catch let e as JustCompileError {
            switch e {
            case .unsupported(let w): throw JustDriverError.unsupported(w)
            case .syntax(let m): throw JustDriverError.syntax(m)
            }
        }
    }
}
