// JustCompiler.swift
// Just compiler (docs/JUST_ENGINE.md §7, §13 W1-02): Just's AST (Parser/) straight
// to the register-form code the VM runs. It emits the stack instruction stream
// (`LInsn`) that the passes in Lower/JustPasses.swift take — the borrow pass,
// fusion, templates, escape analysis, register form — so a construct compiles to
// the same Just code the prototype produced from JeffJS bytecode.
//
// The shapes the passes look for are emitted directly:
//   * loops are inverted (`goto test; body; update; test: cond → body`), which is
//     what `incCmpBr` / `cmpLocImmBr` fuse;
//   * a condition in a branch is a compare-and-branch (`cmpBr`), never a pushed bool;
//   * `x | 0` is `toInt32`, `x op <double literal>` is `arithConst`;
//   * statement forms never leave a value (`x = e;` is `e; putLoc x`).
// `peephole` then forms the local/immediate superinstructions (`arithLocLoc`,
// `arithLocImm`, `cmpLocImm`, `getArgField`, `setLoc`) the fusion pass builds on.
//
// Scope resolution (JustScope.swift) is QuickJS's model ported as logic; the walk
// runs twice so captures and TDZ checks are exact (pass 1 records, pass 2 emits).
// Anything outside the engine's subset throws `unsupported` at compile time:
// never a wrong answer.

import Foundation

nonisolated final class JustCompiler {
    let heap: JustHeapPtr
    let atoms: JustAtomTable
    let flags: JustLowerFlags
    var stats = JustLowerStats()
    var dump = false
    var dumpText = ""

    // Pass state
    private var pass = 1
    private var scopeSeq = 0
    private var fnSeq = 0
    private var capturedKeys = Set<Int>()
    private var tdzKeys = Set<Int>()
    private var needsThis = Set<Int>()
    private var fn: JFn!
    /// PARSE-11 gate (Tests/JustTests/ScopeAnalysisTests.swift): pass-2 scope facts, one line each
    /// (`fn`, `cv`, `cap`, `tdz`, `this`); nil = off.
    var scopeLog: ((String) -> Void)? = nil

    init(heap: JustHeapPtr, atoms: JustAtomTable, flags: JustLowerFlags) {
        self.heap = heap; self.atoms = atoms; self.flags = flags
    }

    /// Compile a script. Returns its code (the global code's).
    func compileScript(_ program: Node) throws -> UnsafeMutablePointer<JustCode> {
        guard case .program(let stmts) = program else { throw JustCompileError.unsupported("program") }
        pass = 1
        _ = try compileGlobal(stmts)
        pass = 2
        return try compileGlobal(stmts)!
    }

    private func atom(_ s: String) -> Int32 { Int32(bitPattern: atoms.atom(s)) }

    // MARK: - Emission primitives

    private func emit(_ l: LInsn) {
        guard fn.reachable else { return }
        var l = l
        l.pc = fn.insns.count
        fn.depth += l.pushes - l.pops
        if fn.depth > fn.maxDepth { fn.maxDepth = fn.depth }
        if l.endsBlock { fn.reachable = false }
        fn.insns.append(l)
    }
    private func op(_ o: JOp, _ ops: JustLOps = JustLOps(), pops: Int = 0, pushes: Int = 0) {
        emit(LInsn(op: o, operands: ops, pops: pops, pushes: pushes))
    }
    private func newLabel() -> Int { fn.labelPC.append(-1); fn.labelDepth.append(nil); return fn.labelPC.count - 1 }
    private func bind(_ l: Int) {
        if !fn.reachable { fn.depth = fn.labelDepth[l] ?? 0; fn.reachable = true }
        fn.labelPC[l] = fn.insns.count
    }
    private func jump(_ o: JOp, _ ops: JustLOps, to label: Int, operand: Int, pops: Int, uncond: Bool, tolerant: UInt32 = 0) {
        guard fn.reachable else { return }
        var l = LInsn(op: o, operands: ops, pops: pops)
        l.targetPC = label; l.targetOperand = operand; l.endsBlock = uncond; l.tolerant = tolerant
        let d = fn.depth - pops
        fn.labelDepth[label] = d
        emit(l)
    }
    private func goto_(_ label: Int) { jump(.goto_, JustLOps(0), to: label, operand: 0, pops: 0, uncond: true) }
    private func ic() -> Int32 { defer { fn.icCount += 1 }; return fn.icCount }

    private func loadLoc(_ b: JBinding) {
        var l = LInsn(op: .getLoc, operands: JustLOps(b.slot), pushes: 1)
        if !b.captured { l.originKind = 1; l.originIndex = Int(b.slot) }
        emit(l)
    }
    private func loadArg(_ b: JBinding) {
        var l = LInsn(op: .getArg, operands: JustLOps(b.slot), pushes: 1)
        if !b.captured { l.originKind = 2; l.originIndex = Int(b.slot) }
        emit(l)
    }
    private func writeLoc(_ o: JOp, _ slot: Int32, pops: Int, pushes: Int) {
        var l = LInsn(op: o, operands: JustLOps(slot), pops: pops, pushes: pushes); l.writeKind = 1; l.writeIndex = Int(slot); emit(l)
    }
    private func writeArg(_ o: JOp, _ slot: Int32, pops: Int, pushes: Int) {
        var l = LInsn(op: o, operands: JustLOps(slot), pops: pops, pushes: pushes); l.writeKind = 2; l.writeIndex = Int(slot); emit(l)
    }
    private func binop(_ o: JOp) { var l = LInsn(op: o, pops: 2, pushes: 1); l.tolerant = 3; emit(l) }
    private func unop(_ o: JOp) { op(o, pops: 1, pushes: 1) }
    private func drop() { var l = LInsn(op: .drop, pops: 1); l.tolerant = 1; emit(l) }
    private func dup() { op(.dup, pops: 1, pushes: 2) }
    private func pushThis() { var l = LInsn(op: .pushThis, pushes: 1); l.originKind = 3; emit(l) }
    private func pushInt(_ v: Int32) { op(.pushInt, JustLOps(v), pushes: 1) }
    private func pushNumber(_ d: Double) {
        if let i = Int32(exactly: d), !(d == 0 && d.sign == .minus) { pushInt(i); return }
        let b = d.bitPattern
        op(.pushDouble, JustLOps(Int32(bitPattern: UInt32(truncatingIfNeeded: b)), Int32(bitPattern: UInt32(truncatingIfNeeded: b >> 32))), pushes: 1)
    }
    private func getField(_ name: String) { var l = LInsn(op: .getField, operands: JustLOps(atom(name), ic()), pops: 1, pushes: 1); l.tolerant = 1; emit(l) }
    private func getField2(_ name: String) { var l = LInsn(op: .getField2, operands: JustLOps(atom(name), ic()), pops: 1, pushes: 2); l.passThrough = true; emit(l) }
    private func putField(_ name: String) { var l = LInsn(op: .putField, operands: JustLOps(atom(name), ic()), pops: 2); l.tolerant = 1; emit(l) }
    private func defineField(_ name: String) { var l = LInsn(op: .defineField, operands: JustLOps(atom(name), ic()), pops: 2, pushes: 1); l.passThrough = true; emit(l) }
    private func setName(_ name: String) { var l = LInsn(op: .setName, operands: JustLOps(atom(name)), pops: 1, pushes: 1); l.passThrough = true; emit(l) }
    private func call(_ o: JOp, _ argc: Int, extra: Int) {
        var l = LInsn(op: o, operands: JustLOps(Int32(argc), 0, -1), pops: argc + extra, pushes: 1)
        l.tolerant = extra == 2 ? 3 : 1
        emit(l)
    }
    /// CORE-20: in an async function a return resolves the result promise and returns it.
    private func ret() {
        if fn.isAsync { loadRaw(fn.promiseLoc); op(.asyncResolve, pops: 2, pushes: 1) }
        rawRet()
    }
    private func retUndef() {
        if fn.isAsync { op(.pushUndef, pushes: 1); ret(); return }
        var l = LInsn(op: .retUndef); l.endsBlock = true; emit(l)
    }
    private func rawRet() { var l = LInsn(op: .ret, pops: 1); l.endsBlock = true; emit(l) }

    // MARK: - Scopes

    private func enterScope(isSwitch: Bool = false, functionScope: Bool = false) -> JScope {
        let s = JScope(ordinal: scopeSeq, parent: functionScope ? nil : fn.scope, fn: fn, isSwitch: isSwitch)
        scopeSeq += 1
        fn.scope = s
        return s
    }
    @discardableResult
    private func declare(_ name: String, _ kind: JBinding.Kind, in s: JScope, isArg: Bool = false, slot: Int32? = nil) -> JBinding {
        if let b = s.map[name] { return b }
        let b = JBinding(name: name, kind: kind, isArg: isArg, slot: slot ?? fn.newLocal(), fn: fn, key: s.ordinal << 16 | s.list.count)
        if pass == 2 {
            b.captured = capturedKeys.contains(b.key)
            b.needsTDZ = tdzKeys.contains(b.key)
        }
        b.inSwitch = s.isSwitch
        fn.bindings.append(b)
        s.map[name] = b
        s.list.append(b)
        return b
    }
    /// TDZ initialization for a scope's lexical bindings that need it (captured, or read where a check is needed).
    private func initTDZ(_ s: JScope) {
        for b in s.list.reversed() where b.isLexical && (b.captured || b.needsTDZ || b.inSwitch) {
            writeLoc(.setLocUninit, b.slot, pops: 0, pushes: 0)
        }
    }
    /// Close the captured lexicals of `s` (their cells keep this iteration's value: QuickJS close_loc).
    private func closeScope(_ s: JScope) {
        for b in s.list where b.captured && !b.isArg && b.fn === fn {
            op(.closeLoc, JustLOps(b.slot))
        }
    }
    private func leaveScope(_ s: JScope) {
        closeScope(s)
        fn.scope = s.parent
    }

    // MARK: - Resolution

    private func resolve(_ name: String) throws -> JRef {
        try resolve(name, in: fn, from: fn.scope)
    }
    private func resolve(_ name: String, in f: JFn, from scope: JScope?) throws -> JRef {
        var s = scope
        while let sc = s {
            if let b = sc.map[name] { return b.isArg ? .arg(b) : .local(b) }
            s = sc.parent
        }
        if f.isGlobal { return .global(name) }
        if let sn = f.selfName, sn == name { throw JustCompileError.unsupported("a named function expression's own name") }
        if name == "arguments" && !f.isArrow { throw JustCompileError.unsupported("arguments") }
        guard let p = f.parent else { return .global(name) }
        switch try resolve(name, in: p, from: f.parentScope) {
        case .local(let b), .arg(let b): return .closure(capture(b, into: f), b)
        case .closure(_, let b): return .closure(capture(b, into: f), b)
        case .global(let n): return .global(n)
        }
    }
    /// The closure-variable index of `b` in `f` (QuickJS closure_var: the parent's local / argument, or the parent's own closure variable).
    private func capture(_ b: JBinding, into f: JFn) -> Int32 {
        let key = ObjectIdentifier(b)
        if let i = f.cvIndex[key] { return i }
        let cv: JustClosureVar
        if b.fn === f.parent {
            if pass == 2 { scopeLog?("cap \(b.fn.ordinal) \(b.name) \(b.key)") }
            b.captured = true
            capturedKeys.insert(b.key)
            cv = JustClosureVar(isLocal: true, isArg: b.isArg, index: b.slot)
        } else {
            cv = JustClosureVar(isLocal: false, isArg: false, index: capture(b, into: f.parent!))
        }
        let i = Int32(f.closureVars.count)
        if pass == 2 { scopeLog?("cv \(f.ordinal) \(b.fn.ordinal) \(b.name) \(cv.isLocal)") }
        f.closureVars.append(cv)
        f.cvIndex[key] = i
        return i
    }
    /// A read of `b` in its own function needs the TDZ check when it may run before the declaration.
    private func needsCheck(_ b: JBinding) -> Bool {
        guard b.isLexical else { return false }
        if !b.initialized || b.inSwitch {
            b.needsTDZ = true; tdzKeys.insert(b.key)
            return true
        }
        return false
    }

    private func emitLoad(_ r: JRef) {
        switch r {
        case .local(let b):
            if needsCheck(b) {
                if pass == 2 { scopeLog?("tdz \(fn.ordinal) \(b.name)") }
                op(.getLocCheck, JustLOps(b.slot), pushes: 1)
            } else { loadLoc(b) }
        case .arg(let b): loadArg(b)
        case .closure(let i, let b): op(b.isLexical ? .getVarRefCheck : .getVarRef, JustLOps(i), pushes: 1)
        case .global(let n): op(.getVar, JustLOps(atom(n), ic()), pushes: 1)
        }
    }
    /// Store TOS into `r`; with `keep`, the value stays on the stack.
    private func emitStore(_ r: JRef, keep: Bool) throws {
        switch r {
        case .local(let b):
            if b.kind == .const { throw JustCompileError.unsupported("assignment to a constant") }
            if b.isLexical && (!b.initialized || b.inSwitch) { throw JustCompileError.unsupported("assignment before a lexical declaration") }
            writeLoc(keep ? .setLoc : .putLoc, b.slot, pops: 1, pushes: keep ? 1 : 0)
        case .arg(let b):
            writeArg(keep ? .setArg : .putArg, b.slot, pops: 1, pushes: keep ? 1 : 0)
        case .closure(let i, let b):
            if b.kind == .const { throw JustCompileError.unsupported("assignment to a constant") }
            if keep { dup() }
            op(b.isLexical ? .putVarRefCheck : .putVarRef, JustLOps(i), pops: 1)
        case .global(let n):
            if keep { dup() }
            op(.putVar, JustLOps(atom(n), ic()), pops: 1)
        }
    }
    /// Initialize a declared binding (let/const/var initializer, hoisted function).
    private func emitInit(_ b: JBinding) {
        if b.isArg { writeArg(.putArg, b.slot, pops: 1, pushes: 0) } else { writeLoc(.putLoc, b.slot, pops: 1, pushes: 0) }
        b.initialized = true
    }

    // MARK: - Declarations (hoisting)

    /// `var` names declared anywhere in `stmts` outside nested functions, in source order.
    private func varNames(_ stmts: [Node], into out: inout [String]) {
        for s in stmts { varNames(s, into: &out) }
    }
    private func varNames(_ s: Node, into out: inout [String]) {
        switch s {
        case .varDecl(let kind, let decls) where kind == "var":
            for d in decls { if case .identifier(let n) = d.target, !out.contains(n) { out.append(n) } }
        case .blockStmt(let b): varNames(b, into: &out)
        case .ifStmt(_, let c, let a): varNames(c, into: &out); if let a { varNames(a, into: &out) }
        case .forStmt(let i, _, _, let body): if let i { varNames(i, into: &out) }; varNames(body, into: &out)
        case .forInStmt(let l, _, let body), .forOfStmt(let l, _, let body): varNames(l, into: &out); varNames(body, into: &out)
        case .whileStmt(_, let body), .doWhileStmt(let body, _): varNames(body, into: &out)
        case .labeledStmt(_, let body): varNames(body, into: &out)
        case .tryStmt(let b, _, let c, let f): varNames(b, into: &out); if let c { varNames(c, into: &out) }; if let f { varNames(f, into: &out) }
        case .switchStmt(_, let cases): for c in cases { varNames(c.body, into: &out) }
        default: break
        }
    }
    /// The lexical declarations directly in a statement list: (name, kind) in order.
    private func lexicals(_ stmts: [Node]) -> [(String, JBinding.Kind)] {
        var out: [(String, JBinding.Kind)] = []
        for s in stmts {
            if case .varDecl(let kind, let decls) = s, kind != "var" {
                for d in decls { if case .identifier(let n) = d.target { out.append((n, kind == "const" ? .const : .let)) } }
            }
        }
        return out
    }
    private func functionDecls(_ stmts: [Node]) -> [Func] {
        stmts.compactMap { if case .functionDecl(let f) = $0 { return f }; return nil }
    }
    private func isStrictDirective(_ stmts: [Node]) -> Bool {
        for s in stmts {
            guard case .exprStmt(.stringLit(let v)) = s else { return false }
            if v == "use strict" { return true }
        }
        return false
    }

    /// Declare a block's lexical bindings and functions, initialize what needs it and hoist the functions.
    private func enterBlock(_ stmts: [Node], isSwitch: Bool = false) throws -> JScope {
        let s = enterScope(isSwitch: isSwitch)
        for (n, k) in lexicals(stmts) { declare(n, k, in: s) }
        let fns = functionDecls(stmts)
        for f in fns { declare(f.name!, .function, in: s) }
        initTDZ(s)
        for f in fns { try hoist(f, into: try resolve(f.name!)) }
        return s
    }
    private func hoist(_ f: Func, into r: JRef) throws {
        let k = try compileChild(f, isExpression: false)
        op(.fclosure, JustLOps(Int32(k)), pushes: 1)
        switch r {
        case .local(let b), .arg(let b): emitInit(b)
        case .global(let n): op(.defineFunc, JustLOps(atom(n)), pops: 1)
        case .closure: try emitStore(r, keep: false)
        }
    }

    // MARK: - Functions

    private func newFn(parent: JFn?, isArrow: Bool, isGlobal: Bool, isStrict: Bool, selfName: String?, name: String) -> JFn {
        let f = JFn(ordinal: fnSeq, parent: parent, parentScope: parent?.scope, isArrow: isArrow, isGlobal: isGlobal,
                    isStrict: isStrict, selfName: selfName, name: name)
        fnSeq += 1
        if pass == 2 { scopeLog?("fn \(f.ordinal) \(parent?.ordinal ?? -1)") }
        return f
    }

    private func compileGlobal(_ stmts: [Node]) throws -> UnsafeMutablePointer<JustCode>? {
        scopeSeq = 0; fnSeq = 0
        let g = newFn(parent: nil, isArrow: false, isGlobal: true, isStrict: isStrictDirective(stmts), selfName: nil, name: "?")
        fn = g
        _ = enterScope(functionScope: true)        // block-level bindings of global code live under it; top-level names are globals
        g.completion = g.newLocal()
        if needsThis.contains(g.ordinal) {
            let b = declare("<this>", .hidden, in: g.scope!); if pass == 2 { scopeLog?("this \(g.ordinal)") }
            pushThis(); emitInit(b); g.thisBinding = b
        }
        var bindings = JustScriptBindings()
        for f in functionDecls(stmts) {
            let name = UInt32(bitPattern: atom(f.name!))
            if !bindings.functions.contains(name) { bindings.functions.append(name) }
            try hoist(f, into: .global(f.name!))
        }
        var names: [String] = []
        varNames(stmts, into: &names)
        bindings.vars = names.map { UInt32(bitPattern: atom($0)) }
        bindings.lexicals = lexicals(stmts).map { .init(name: UInt32(bitPattern: atom($0.0)), writable: $0.1 != .const) }
        for name in bindings.vars { op(.defineVar, JustLOps(Int32(bitPattern: name))) }
        for s in stmts { try statement(s, completion: true) }
        writeLocGet(g.completion)
        ret()
        let code = try finish(g, nameAtom: 0, info: JustFunctionInfo(kind: JustFnKind.script, flags: g.isStrict ? JustFnFlags.strict : 0))
        if let code { bindings.install(on: code) }
        return code
    }
    private func writeLocGet(_ slot: Int32) { op(.getLoc, JustLOps(slot), pushes: 1) }

    /// Compile a nested function; returns its child index in the current function.
    private func compileChild(_ f: Func, isExpression: Bool = true) throws -> Int {
        if f.isGenerator && f.isAsync { throw JustCompileError.unsupported("async generator") }
        let parent = fn!
        let bodyStmts: [Node]
        if case .blockStmt(let b) = f.body { bodyStmts = b } else { bodyStmts = [f.body] }
        let strict = parent.isStrict || (!f.isExpressionBody && isStrictDirective(bodyStmts))
        let c = newFn(parent: parent, isArrow: f.isArrow, isGlobal: false, isStrict: strict,
                      selfName: f.isArrow || !isExpression ? nil : f.name, name: f.name ?? "?")
        fn = c
        defer { fn = parent }
        c.isGenerator = f.isGenerator; c.isAsync = f.isAsync
        let s = enterScope(functionScope: true)
        // Parameters.
        for (i, p) in f.params.enumerated() {
            guard case .identifier(let n) = p else { throw JustCompileError.unsupported("parameter pattern, default or rest") }
            if let old = s.map[n] { s.map[n] = nil; s.list.removeAll { $0 === old } }   // a duplicate name: the last one wins
            declare(n, .param, in: s, isArg: true, slot: Int32(i))
        }
        c.argCount = Int32(f.params.count)
        // `this` for the arrows inside (QuickJS: the arrow's `this` is a closure variable of the enclosing function's).
        if !f.isArrow, needsThis.contains(c.ordinal) {
            let b = declare("<this>", .hidden, in: s); if pass == 2 { scopeLog?("this \(c.ordinal)") }
            pushThis(); emitInit(b); c.thisBinding = b
        }
        // Hoisted names in source order: vars, top-level functions, top-level lexicals.
        var vars: [String] = []
        varNames(bodyStmts, into: &vars)
        for n in vars { declare(n, .var, in: s) }
        let fns = functionDecls(bodyStmts)
        for fd in fns where s.map[fd.name!] == nil { declare(fd.name!, .function, in: s) }
        for (n, k) in lexicals(bodyStmts) where s.map[n] == nil { declare(n, k, in: s) }
        initTDZ(s)
        for fd in fns { try hoist(fd, into: try resolve(fd.name!)) }
        // CORE-20: a generator parks after FunctionDeclarationInstantiation (the first next() runs the body); an
        // async function makes its promise, and one region over the body rejects it on a throw.
        if f.isGenerator { op(.initialYield) }
        var asyncRegion: Int32 = -1
        let lReject = newLabel()
        if f.isAsync {
            c.promiseLoc = c.newLocal()
            op(.asyncStart, JustLOps(c.promiseLoc))
            asyncRegion = tryBegin(handler: lReject)
        }
        // Body.
        for st in bodyStmts { try statement(st, completion: false) }
        if fn.reachable { retUndef() }
        if f.isAsync {
            tryEnd(asyncRegion)
            bind(lReject)                                      // [exception] -> reject the promise, return it
            loadRaw(c.promiseLoc); op(.asyncReject, pops: 2, pushes: 1); rawRet()
        }
        let k = parent.children.count
        let kind = f.isGenerator ? JustFnKind.generator
            : f.isAsync ? (f.isArrow ? JustFnKind.asyncArrow : JustFnKind.async)
            : f.isArrow ? JustFnKind.arrow : JustFnKind.normal
        let proto = !f.isArrow && !f.isGenerator && !f.isAsync
        let code = try finish(c, nameAtom: f.name.map { UInt32(bitPattern: atom($0)) } ?? 0,
                              info: JustFunctionInfo(kind: kind,
                                                     flags: (strict ? JustFnFlags.strict : 0) | (proto ? JustFnFlags.hasPrototype : 0),
                                                     length: UInt16(clamping: f.params.count),
                                                     nameAtom: f.name.map { UInt32(bitPattern: atom($0)) } ?? 0))
        parent.children.append(code)
        return k
    }

    /// Resolve labels, run the peephole and the passes (pass 2), and make the code.
    private func finish(_ f: JFn, nameAtom: UInt32, info: JustFunctionInfo) throws -> UnsafeMutablePointer<JustCode>? {
        // A label bound after the last instruction (dead end): give it an instruction to land on.
        if f.labelPC.contains(f.insns.count) || f.insns.isEmpty { f.reachable = true; let saved = fn; fn = f; retUndef(); fn = saved }
        for i in f.insns.indices where f.insns[i].targetPC >= 0 {
            let p = f.labelPC[f.insns[i].targetPC]
            precondition(p >= 0, "unbound label")
            f.insns[i].targetPC = p
        }
        guard pass == 2 else { return nil }
        // Targets are instruction indices by now (labels resolved above, peephole kept them so): empty label table.
        let insns = JustCompiler.peephole(f.insns)
        let children: [UnsafeMutablePointer<JustCode>?] = f.children
        var info = info
        info.nameAtom = nameAtom
        if f.isStrict { info.flags |= JustFnFlags.strict }
        if !f.isArrow && !f.isGlobal && !f.isGenerator && !f.isAsync { info.flags |= JustFnFlags.hasPrototype }   // CORE-20: not generators / async
        let code: UnsafeMutablePointer<JustCode> = try insns.withUnsafeBufferPointer { ib in
            try children.withUnsafeBufferPointer { cb in
                try f.closureVars.withUnsafeBufferPointer { vb in
                    var meta = JustLowerMeta()
                    meta.argCount = f.argCount
                    meta.varCount = f.nLocals
                    meta.stackSize = Int32(f.maxDepth + 1)
                    meta.icCount = f.icCount
                    meta.children = cb.baseAddress; meta.childCount = Int32(cb.count)
                    meta.closureVars = vb.baseAddress; meta.closureVarCount = Int32(vb.count)
                    return try JustLowerCore.finish(heap, insns: ib, labels: UnsafeBufferPointer(start: nil, count: 0),
                                                    info: info, meta: meta, flags: flags, stats: &stats)
                }
            }
        }
        if dump { dumpText += justDisassemble(code, name: f.name) + "\n" }
        return code
    }

    // MARK: - Statements

    private func statement(_ s: Node, completion: Bool) throws {
        switch s {
        case .emptyStmt, .debuggerStmt, .functionDecl:
            break   // functions were hoisted
        case .exprStmt(let e):
            if case .stringLit = e { break }   // a directive (or a dead string): no code
            if completion && fn.isGlobal {
                try expr(e, value: true)
                writeLoc(.putLoc, fn.completion, pops: 1, pushes: 0)
            } else {
                try expr(e, value: false)
            }
        case .varDecl(let kind, let decls):
            for d in decls {
                guard case .identifier(let n) = d.target else { throw JustCompileError.unsupported("destructuring") }
                let r = try resolve(n)
                if let i = d.initializer {
                    try expr(i, value: true, name: n)
                    switch r {
                    case .local(let b), .arg(let b): emitInit(b)
                    case .global(let g) where kind != "var": op(.evalOp, JustLOps(JustEvalSub.initGlobalLex, atom(g), 0), pops: 1)
                    default: try emitStore(r, keep: false)
                    }
                } else if kind != "var" {
                    op(.pushUndef, pushes: 1)
                    switch r {
                    case .local(let b), .arg(let b): emitInit(b)
                    case .global(let g): op(.evalOp, JustLOps(JustEvalSub.initGlobalLex, atom(g), 0), pops: 1)
                    default: try emitStore(r, keep: false)
                    }
                }
            }
        case .blockStmt(let stmts):
            let sc = try enterBlock(stmts)
            for st in stmts { try statement(st, completion: completion) }
            leaveScope(sc)
        case .ifStmt(let test, let cons, let alt):
            let lElse = newLabel()
            try branch(test, ifTrue: false, to: lElse)
            try statement(cons, completion: completion)
            if let alt {
                let lEnd = newLabel()
                goto_(lEnd)
                bind(lElse)
                try statement(alt, completion: completion)
                bind(lEnd)
            } else {
                bind(lElse)
            }
        case .forStmt(let initializer, let test, let update, let body):
            try forStmt(initializer, test, update, body, labels: [], completion: completion)
        case .whileStmt(let test, let body):
            try whileStmt(test, body, labels: [], completion: completion)
        case .doWhileStmt(let body, let test):
            try doWhileStmt(body, test, labels: [], completion: completion)
        case .labeledStmt:
            var labels: [String] = []
            var cur = s
            while case .labeledStmt(let l, let b) = cur { labels.append(l); cur = b }
            switch cur {
            case .forStmt(let i, let t, let u, let b): try forStmt(i, t, u, b, labels: labels, completion: completion)
            case .whileStmt(let t, let b): try whileStmt(t, b, labels: labels, completion: completion)
            case .doWhileStmt(let b, let t): try doWhileStmt(b, t, labels: labels, completion: completion)
            case .forInStmt(let l, let r, let b): try forInOfStmt(l, r, b, isOf: false, labels: labels, completion: completion)
            case .forOfStmt(let l, let r, let b): try forInOfStmt(l, r, b, isOf: true, labels: labels, completion: completion)
            default:
                let lBreak = newLabel()
                fn.breakables.append(JBreakable(labels: labels, breakLabel: lBreak, continueLabel: nil, outerScope: fn.scope, loopScope: nil, isLoop: false))
                try statement(cur, completion: completion)
                fn.breakables.removeLast()
                bind(lBreak)
            }
        case .returnStmt(let e):
            if fn.isGlobal { throw JustCompileError.syntax("Return statements are only valid inside functions.") }
            if !fn.finallies.isEmpty || fn.breakables.contains(where: { $0.iterSlot != nil }) {
                if let e { try expr(e, value: true) } else { op(.pushUndef, pushes: 1) }
                returnTop()
            } else if let e {
                if case .undefinedLit = e { retUndef() } else { try expr(e, value: true); ret() }
            } else { retUndef() }
        case .breakStmt(let label):
            guard let t = fn.breakables.lastIndex(where: { label == nil ? ($0.isLoop || $0.continueLabel == nil && $0.labels.isEmpty) : $0.labels.contains(label!) }) else {
                throw JustCompileError.syntax(label == nil ? "Invalid break statement" : "Cannot use the undeclared label '\(label!)'.")
            }
            let b = fn.breakables[t]
            jumpOut(b.breakLabel, breakable: t, closeAbove: b.outerScope)
        case .continueStmt(let label):
            guard let t = fn.breakables.lastIndex(where: { $0.isLoop && (label == nil || $0.labels.contains(label!)) }) else {
                throw JustCompileError.syntax(label == nil ? "Invalid continue statement" : "Cannot use the undeclared label '\(label!)'.")
            }
            let b = fn.breakables[t]
            jumpOut(b.continueLabel!, breakable: t, closeAbove: b.loopScope ?? b.outerScope)
        case .switchStmt(let disc, let cases):
            try switchStmt(disc, cases, completion: completion)
        case .throwStmt(let e):
            try expr(e, value: true)
            var l = LInsn(op: .throw_, pops: 1); l.endsBlock = true; emit(l)
        case .tryStmt(let block, let param, let catchBody, let finallyBody):
            try tryStmt(block, param, catchBody, finallyBody, completion: completion)
        case .forInStmt(let l, let r, let body):
            try forInOfStmt(l, r, body, isOf: false, labels: [], completion: completion)
        case .forOfStmt(let l, let r, let body):
            try forInOfStmt(l, r, body, isOf: true, labels: [], completion: completion)
        case .withStmt: throw JustCompileError.unsupported("with")
        case .classDecl: throw JustCompileError.unsupported("class")
        case .importDecl, .exportNamed, .exportDefault: throw JustCompileError.unsupported("module code")
        default: throw JustCompileError.unsupported("statement")
        }
    }

    // MARK: - Exceptions (CORE-15)
    //
    // Zero-cost try: a region is two IR-only markers (`tryBegin` naming its handler label and the operand depth,
    // `tryEnd`) that the passes turn into the code's handler table (VM/Exceptions.swift); nothing is emitted at the
    // try's entry or exit. The handler starts with the exception pushed at that depth.
    //
    //   try B catch (e) C          tryBegin r1→H1; B; tryEnd r1; goto End; H1: close B's captures; e = exc; C; End:
    //   try B [catch (e) C] finally F
    //                              tryBegin r2→H2; [r1 as above, with `ct = 0; goto F` instead of `goto End`]
    //                              tryEnd r2; ct = 0; goto F; H2: close captures; cv = exc; ct = 1;
    //                              F: F; dispatch on ct (0 End, 1 rethrow cv, 2 return cv, 3+ break/continue target)
    // break / continue / return crossing a finally set ct (and cv) and go to F; the dispatch re-emits the jump from
    // outside, so it crosses the next finally out in turn. Global code: a finally that completes normally keeps the
    // try/catch's completion value (it is saved around F), an abrupt one keeps F's (ES UpdateEmpty).

    private func pseudo(_ o: JOp, _ ops: JustLOps, target: Int = -1) {
        var l = LInsn(op: o, operands: ops)
        l.pc = fn.insns.count; l.targetPC = target
        fn.insns.append(l)                                 // even when unreachable: the region's bounds
    }
    private func tryBegin(handler: Int) -> Int32 {
        let id = fn.regionSeq; fn.regionSeq += 1
        let d = fn.reachable ? fn.depth : 0
        fn.labelDepth[handler] = d + 1
        pseudo(.tryBegin, JustLOps(id, Int32(d)), target: handler)
        return id
    }
    private func tryEnd(_ id: Int32) { pseudo(.tryEnd, JustLOps(id)) }
    private func loadRaw(_ slot: Int32) {
        var l = LInsn(op: .getLoc, operands: JustLOps(slot), pushes: 1); l.originKind = 1; l.originIndex = Int(slot); emit(l)
    }
    private func setCt(_ f: JFinally, _ k: Int32) { pushInt(k); writeLoc(.putLoc, f.ct, pops: 1, pushes: 0) }
    private func branchCt(_ f: JFinally, _ k: Int32, _ label: Int) {
        loadRaw(f.ct); pushInt(k)
        jump(.cmpBr, JustLOps(6 | 8, 0), to: label, operand: 1, pops: 2, uncond: false)
    }
    /// Push cv's value (owned) and clear cv.
    private func takeCv(_ f: JFinally) { loadRaw(f.cv); op(.pushUndef, pushes: 1); writeLoc(.putLoc, f.cv, pops: 1, pushes: 0) }
    /// Return TOS, through the innermost finally if there is one.
    private func returnTop() {
        closeIterators(from: fn.finallies.last?.breakableDepth ?? 0)
        if let f = fn.finallies.last {
            // CORE-20: from inside an expression (a generator's return() at a yield) the finally runs at the try's
            // depth: the operands under the value go first (`nip`: owned, so the borrow pass keeps them owned).
            var d = fn.depth - 1
            while d > f.depth { op(.nip, pops: 2, pushes: 1); d -= 1 }
            writeLoc(.putLoc, f.cv, pops: 1, pushes: 0)
            f.hasReturn = true
            setCt(f, 2); goto_(f.entry)
        } else {
            ret()
        }
    }
    /// A break / continue to `label` (the target of breakable `t`): through the innermost finally it crosses, if any.
    private func jumpOut(_ label: Int, breakable t: Int, closeAbove: JScope?) {
        if let f = fn.finallies.last, f.breakableDepth > t {
            closeIterators(from: f.breakableDepth)
            closeScopes(above: f.scope)
            let code: Int32
            if let j = f.jumps.first(where: { $0.label == label }) { code = j.code }
            else { code = Int32(3 + f.jumps.count); f.jumps.append((code, label, t, closeAbove)) }
            setCt(f, code); goto_(f.entry)
        } else {
            // CORE-19: the for-of loops the jump leaves (a break leaves its own target too) close their iterators.
            closeIterators(from: label == fn.breakables[t].breakLabel ? t : t + 1)
            closeScopes(above: closeAbove)
            goto_(label)
        }
    }
    /// IteratorClose (normal completion) for the for-of loops among fn.breakables[from...], innermost first.
    private func closeIterators(from: Int) {
        var k = fn.breakables.count - 1
        while k >= from {
            if let s = fn.breakables[k].iterSlot { op(.forOfClose, JustLOps(s)) }
            k -= 1
        }
    }
    /// A handler entered by a throw out of code that declared bindings fn.bindings[n0...]: their scopes were left
    /// without their `closeLoc`, so the captured ones are closed here (a re-entered block gets fresh cells).
    private func closeCaptured(since n0: Int) {
        for b in fn.bindings[n0...] where b.captured && !b.isArg && b.fn === fn { op(.closeLoc, JustLOps(b.slot)) }
    }

    private func tryStmt(_ block: Node, _ param: Node?, _ catchBody: Node?, _ finallyBody: Node?, completion: Bool) throws {
        let global = completion && fn.isGlobal
        if global { op(.pushUndef, pushes: 1); writeLoc(.putLoc, fn.completion, pops: 1, pushes: 0) }
        let lEnd = newLabel()
        let n0 = fn.bindings.count
        var fin: JFinally? = nil
        var finRegion: Int32 = -1
        let lFinThrow = newLabel()
        if finallyBody != nil {
            let f = JFinally(ct: fn.newLocal(), cv: fn.newLocal(), entry: newLabel(), scope: fn.scope, breakableDepth: fn.breakables.count,
                             depth: fn.depth)
            fin = f
            finRegion = tryBegin(handler: lFinThrow)
            fn.finallies.append(f)
        }
        if let catchBody {
            let lCatch = newLabel()
            let r = tryBegin(handler: lCatch)
            try statement(block, completion: completion)
            tryEnd(r)
            if let f = fin { setCt(f, 0); goto_(f.entry) } else { goto_(lEnd) }
            bind(lCatch)
            closeCaptured(since: n0)
            if global { op(.pushUndef, pushes: 1); writeLoc(.putLoc, fn.completion, pops: 1, pushes: 0) }
            let sc = enterScope()
            if let param {
                guard case .identifier(let n) = param else { throw JustCompileError.unsupported("catch parameter pattern") }
                emitInit(declare(n, .let, in: sc))
            } else {
                drop()
            }
            try statement(catchBody, completion: completion)
            leaveScope(sc)
        } else {
            try statement(block, completion: completion)
        }
        guard let f = fin, let finallyBody else { bind(lEnd); return }
        fn.finallies.removeLast()
        tryEnd(finRegion)
        setCt(f, 0); goto_(f.entry)
        bind(lFinThrow)
        closeCaptured(since: n0)
        writeLoc(.putLoc, f.cv, pops: 1, pushes: 0)
        setCt(f, 1)
        bind(f.entry)
        var saved: Int32 = -1
        if global {
            saved = fn.newLocal()
            loadRaw(fn.completion); writeLoc(.putLoc, saved, pops: 1, pushes: 0)
            op(.pushUndef, pushes: 1); writeLoc(.putLoc, fn.completion, pops: 1, pushes: 0)
        }
        try statement(finallyBody, completion: completion)
        if global { loadRaw(saved); writeLoc(.putLoc, fn.completion, pops: 1, pushes: 0) }
        // Dispatch on the completion type.
        branchCt(f, 0, lEnd)
        let lRet = f.hasReturn ? newLabel() : -1
        if f.hasReturn { branchCt(f, 2, lRet) }
        let jl = f.jumps.map { _ in newLabel() }
        for (i, j) in f.jumps.enumerated() { branchCt(f, j.code, jl[i]) }
        takeCv(f)                                         // ct == 1: rethrow
        var l = LInsn(op: .throw_, pops: 1); l.endsBlock = true; emit(l)
        if f.hasReturn { bind(lRet); takeCv(f); returnTop() }
        for (i, j) in f.jumps.enumerated() { bind(jl[i]); jumpOut(j.label, breakable: j.breakable, closeAbove: j.closeAbove) }
        bind(lEnd)
    }

    /// Close every scope from the current one up to (not including) `outer`.
    private func closeScopes(above outer: JScope?) {
        var s = fn.scope
        while let sc = s, sc !== outer { closeScope(sc); s = sc.parent }
    }

    private func loopCompletion(_ completion: Bool) {
        if completion && fn.isGlobal { op(.pushUndef, pushes: 1); writeLoc(.putLoc, fn.completion, pops: 1, pushes: 0) }
    }

    // for (init; test; update) body — inverted: init; goto test; body: …; cont: [close]; update; test: cond → body
    private func forStmt(_ initializer: Node?, _ test: Node?, _ update: Node?, _ body: Node, labels: [String], completion: Bool) throws {
        let outer = fn.scope
        var loopScope: JScope? = nil
        if let initializer, case .varDecl(let kind, _) = initializer, kind != "var" {
            loopScope = try enterBlock([initializer])
        }
        loopCompletion(completion)
        if let initializer { try statement(initializer, completion: false) }
        let lBody = newLabel(), lCont = newLabel(), lTest = newLabel(), lBreak = newLabel()
        if test != nil { goto_(lTest) }
        bind(lBody)
        fn.breakables.append(JBreakable(labels: labels, breakLabel: lBreak, continueLabel: lCont, outerScope: outer, loopScope: loopScope, isLoop: true))
        try statement(body, completion: completion)
        fn.breakables.removeLast()
        bind(lCont)
        if let loopScope { closeScope(loopScope) }   // per-iteration bindings: this iteration's closures keep their copy
        if let update { try expr(update, value: false) }
        bind(lTest)
        if let test { try branch(test, ifTrue: true, to: lBody) } else { goto_(lBody) }
        if let loopScope { leaveScope(loopScope) }
        bind(lBreak)
    }

    // CORE-19: for (left in/of right) body. Two hidden locals s, s+1 hold the loop state (VM/Iteration.swift).
    //   [TDZ scope for let/const names] right; forXStart s; [close the head's captures]
    //   Top: forXNext s → Done (pushes the value, or undefined when done)
    //        [for-of: region iteratorClose s] assign the value to left; body; Cont: [close captures] [/region]
    //        goto Top
    //   Done: drop; Break:
    // A throw out of the body closes the iterator through the region (no code); break / return / an outer continue
    // emit forOfClose (jumpOut, returnTop). Errors of next() itself are outside the region (no close, per spec).
    private func forInOfStmt(_ left: Node, _ right: Node, _ body: Node, isOf: Bool, labels: [String], completion: Bool) throws {
        let outer = fn.scope
        var declKind: String? = nil, declName: String? = nil
        if case .varDecl(let kind, let decls) = left {
            guard decls.count == 1, case .identifier(let n) = decls[0].target else { throw JustCompileError.unsupported("destructuring") }
            if decls[0].initializer != nil { throw JustCompileError.unsupported("for-in initializer") }
            declKind = kind; declName = n
        } else {
            switch left {
            case .identifier, .member(_, _, false), .index(_, .stringLit, false): break
            default: throw JustCompileError.unsupported("for-in/of target")
            }
        }
        var loopScope: JScope? = nil
        var binding: JBinding? = nil
        if let k = declKind, k != "var", let n = declName {
            let sc = enterScope()
            loopScope = sc
            binding = declare(n, k == "const" ? .const : .let, in: sc)
            initTDZ(sc)
        }
        loopCompletion(completion)
        try expr(right, value: true)
        let s = fn.newLocal()
        _ = fn.newLocal()                                  // s + 1
        op(isOf ? .forOfStart : .forInStart, JustLOps(s), pops: 1)
        if let loopScope { closeScope(loopScope) }         // a closure in the head keeps the TDZ cell
        let lTop = newLabel(), lDone = newLabel(), lCont = newLabel(), lBreak = newLabel()
        bind(lTop)
        var nx = LInsn(op: isOf ? .forOfNext : .forInNext, operands: JustLOps(s, 0), pushes: 1)
        nx.targetPC = lDone; nx.targetOperand = 1
        if fn.reachable { fn.labelDepth[lDone] = fn.depth + 1 }
        emit(nx)
        var region: Int32 = -1
        if isOf {
            region = fn.regionSeq; fn.regionSeq += 1
            pseudo(.tryBegin, JustLOps(region, Int32(fn.depth), JustRegionKind.iteratorClose, s))
        }
        // The value into the target.
        if let b = binding {
            emitInit(b)
        } else if let n = declName {
            let r = try resolve(n)
            switch r {
            case .local(let b), .arg(let b): if b.isArg { writeArg(.putArg, b.slot, pops: 1, pushes: 0) } else { writeLoc(.putLoc, b.slot, pops: 1, pushes: 0) }
            default: try emitStore(r, keep: false)
            }
        } else {
            switch left {
            case .identifier(let n): try emitStore(try resolve(n), keep: false)
            case .member(let o, let p, _), .index(let o, .stringLit(let p), _):
                try expr(o, value: true)
                op(.swap, pops: 2, pushes: 2)
                putField(p)
            default: throw JustCompileError.unsupported("for-in/of target")
            }
        }
        fn.breakables.append(JBreakable(labels: labels, breakLabel: lBreak, continueLabel: lCont, outerScope: outer,
                                        loopScope: loopScope, isLoop: true, iterSlot: isOf ? s : nil))
        try statement(body, completion: completion)
        fn.breakables.removeLast()
        bind(lCont)
        if let loopScope { closeScope(loopScope) }         // per-iteration bindings: this iteration's closures keep their copy
        if isOf { tryEnd(region) }
        goto_(lTop)
        bind(lDone)
        drop()
        if let loopScope { leaveScope(loopScope) }
        bind(lBreak)
    }

    private func whileStmt(_ test: Node, _ body: Node, labels: [String], completion: Bool) throws {
        loopCompletion(completion)
        let lBody = newLabel(), lTest = newLabel(), lBreak = newLabel()
        goto_(lTest)
        bind(lBody)
        fn.breakables.append(JBreakable(labels: labels, breakLabel: lBreak, continueLabel: lTest, outerScope: fn.scope, loopScope: nil, isLoop: true))
        try statement(body, completion: completion)
        fn.breakables.removeLast()
        bind(lTest)
        try branch(test, ifTrue: true, to: lBody)
        bind(lBreak)
    }

    private func doWhileStmt(_ body: Node, _ test: Node, labels: [String], completion: Bool) throws {
        loopCompletion(completion)
        let lBody = newLabel(), lTest = newLabel(), lBreak = newLabel()
        bind(lBody)
        fn.breakables.append(JBreakable(labels: labels, breakLabel: lBreak, continueLabel: lTest, outerScope: fn.scope, loopScope: nil, isLoop: true))
        try statement(body, completion: completion)
        fn.breakables.removeLast()
        bind(lTest)
        try branch(test, ifTrue: true, to: lBody)
        bind(lBreak)
    }

    // switch: the discriminant in a hidden local; each case test is a strict compare-and-branch on it.
    private func switchStmt(_ disc: Node, _ cases: [SwitchCase], completion: Bool) throws {
        let outer = fn.scope
        try expr(disc, value: true)
        let tmp = fn.newLocal()
        writeLoc(.putLoc, tmp, pops: 1, pushes: 0)
        let all = cases.flatMap { $0.body }
        let sc = try enterBlock(all, isSwitch: true)
        let lBreak = newLabel()
        let caseLabels = cases.map { _ in newLabel() }
        for (i, c) in cases.enumerated() {
            guard let t = c.test else { continue }
            var l = LInsn(op: .getLoc, operands: JustLOps(tmp), pushes: 1); l.originKind = 1; l.originIndex = Int(tmp)
            emit(l)
            try expr(t, value: true)
            jump(.cmpBr, JustLOps(6 | 8, 0), to: caseLabels[i], operand: 1, pops: 2, uncond: false, tolerant: 0)
        }
        if let d = cases.firstIndex(where: { $0.test == nil }) { goto_(caseLabels[d]) } else { goto_(lBreak) }
        fn.breakables.append(JBreakable(labels: [], breakLabel: lBreak, continueLabel: nil, outerScope: outer, loopScope: nil, isLoop: false))
        for (i, c) in cases.enumerated() {
            bind(caseLabels[i])
            for st in c.body { try statement(st, completion: completion) }
        }
        fn.breakables.removeLast()
        leaveScope(sc)
        bind(lBreak)
    }

    // MARK: - Conditions

    private static func cmpSub(_ op: String) -> Int32? {
        switch op { case "<": return 0; case "<=": return 1; case ">": return 2; case ">=": return 3
        case "==": return 4; case "!=": return 5; case "===": return 6; case "!==": return 7; default: return nil }
    }

    /// Jump to `label` when `e` is truthy (`ifTrue`) or falsy; fall through otherwise.
    private func branch(_ e: Node, ifTrue: Bool, to label: Int) throws {
        switch e {
        case .binary(let o, let l, let r) where JustCompiler.cmpSub(o) != nil:
            let sub = JustCompiler.cmpSub(o)!
            try expr(l, value: true); try expr(r, value: true)
            jump(.cmpBr, JustLOps(sub | (ifTrue ? 8 : 0), 0), to: label, operand: 1, pops: 2, uncond: false, tolerant: sub >= 4 ? 0 : 3)
        case .unary("!", let x, _):
            try branch(x, ifTrue: !ifTrue, to: label)
        case .logical("&&", let a, let b):
            if ifTrue {
                let skip = newLabel()
                try branch(a, ifTrue: false, to: skip); try branch(b, ifTrue: true, to: label); bind(skip)
            } else {
                try branch(a, ifTrue: false, to: label); try branch(b, ifTrue: false, to: label)
            }
        case .logical("||", let a, let b):
            if ifTrue {
                try branch(a, ifTrue: true, to: label); try branch(b, ifTrue: true, to: label)
            } else {
                let skip = newLabel()
                try branch(a, ifTrue: true, to: skip); try branch(b, ifTrue: false, to: label); bind(skip)
            }
        case .boolLit(let v):
            if v == ifTrue { goto_(label) }
        default:
            try expr(e, value: true)
            jump(ifTrue ? .ifTrue : .ifFalse, JustLOps(0), to: label, operand: 0, pops: 1, uncond: false)
        }
    }

    // MARK: - Expressions

    private static func arCode(_ op: String) -> JOp? {
        switch op {
        case "+": return .add; case "-": return .sub; case "*": return .mul; case "/": return .div; case "%": return .mod
        case "&": return .band; case "|": return .bor; case "^": return .bxor
        case "<<": return .shl; case ">>": return .sar; case ">>>": return .shr
        default: return nil
        }
    }
    private static func cmpOp(_ op: String) -> JOp? {
        switch op { case "<": return .lt; case "<=": return .lte; case ">": return .gt; case ">=": return .gte
        case "==": return .eq; case "!=": return .neq; case "===": return .seq; case "!==": return .sneq; default: return nil }
    }
    /// `arith_const8`'s operator codes: + - * & | ^.
    private static func constAr(_ o: JOp) -> Int32? {
        switch o { case .add: return 0; case .sub: return 1; case .mul: return 2; case .band: return 3; case .bor: return 4; case .bxor: return 5; default: return nil }
    }

    private func isAnonymousFunction(_ e: Node) -> Bool {
        switch e {
        case .functionExpr(let f): return f.name == nil
        case .arrowFunction: return true
        default: return false
        }
    }

    /// Emit `e`. With `value`, it leaves one value on the stack; without, none.
    /// `name`: the binding an anonymous function is assigned to (ES NamedEvaluation: `set_name`).
    private func expr(_ e: Node, value: Bool, name: String? = nil) throws {
        switch e {
        case .intLit(let v):
            if value { pushInt(v) }
        case .numberLit(let d):
            if value { pushNumber(d) }
        case .boolLit(let b):
            if value { op(b ? .pushTrue : .pushFalse, pushes: 1) }
        case .nullLit:
            if value { op(.pushNull, pushes: 1) }
        case .undefinedLit:
            if value { op(.pushUndef, pushes: 1) }
        case .thisExpr:
            if value { try emitThis() }
        case .identifier(let n):
            let r = try resolve(n)
            if case .global = r {
                emitLoad(r)          // an unresolvable global throws ReferenceError even when unused
                if !value { drop() }
            } else if value {
                emitLoad(r)
            } else if case .local(let b) = r, needsCheck(b) {
                emitLoad(r); drop()
            }
        case .stringLit, .templateLit, .taggedTemplate, .regexpLit, .bigintLit:
            throw JustCompileError.unsupported("strings")
        case .arrayLit:
            throw JustCompileError.unsupported("array literal")
        case .member(let o, let p, let optional):
            if optional { throw JustCompileError.unsupported("optional chaining") }
            try expr(o, value: true)
            getField(p)
            if !value { drop() }
        case .index(let o, let k, let optional):
            guard !optional, case .stringLit(let p) = k else { throw JustCompileError.unsupported("element access") }
            try expr(o, value: true)
            getField(p)
            if !value { drop() }
        case .unary(let o, let x, _):
            switch o {
            case "yield", "yield*", "await":
                try suspend(o, x)
                if !value { drop() }
                return
            case "-":
                switch x {
                case .intLit(let v): if value { pushNumber(-Double(v)) }; return
                case .numberLit(let d): if value { pushNumber(-d) }; return
                default: try expr(x, value: true); unop(.neg)
                }
            case "+": try expr(x, value: true); unop(.plus)
            case "!": try expr(x, value: true); unop(.lnot)
            case "~": try expr(x, value: true); unop(.not)
            case "void":
                try expr(x, value: false)
                if value { op(.pushUndef, pushes: 1) }
                return
            default: throw JustCompileError.unsupported("operator \(o)")
            }
            if !value { drop() }
        case .binary(let o, let l, let r):
            if let a = JustCompiler.arCode(o) {
                try expr(l, value: true)
                if a == .bor, case .intLit(0) = r { unop(.toInt32) }
                else if case .numberLit(let d) = r, Int32(exactly: d) == nil || (d == 0 && d.sign == .minus), let ar = JustCompiler.constAr(a) {
                    let b = d.bitPattern
                    op(.arithConst, JustLOps(ar, Int32(bitPattern: UInt32(truncatingIfNeeded: b)), Int32(bitPattern: UInt32(truncatingIfNeeded: b >> 32))), pops: 1, pushes: 1)
                } else {
                    try expr(r, value: true)
                    binop(a)
                }
            } else if let c = JustCompiler.cmpOp(o) {
                try expr(l, value: true); try expr(r, value: true)
                if c == .eq || c == .neq || c == .seq || c == .sneq { op(c, pops: 2, pushes: 1) } else { binop(c) }   // equality frees object operands: owned
            } else {
                throw JustCompileError.unsupported("operator \(o)")
            }
            if !value { drop() }
        case .logical(let o, let a, let b):
            let lEnd = newLabel()
            try expr(a, value: true)
            switch o {
            case "&&", "||":
                dup()
                jump(o == "&&" ? .ifFalse : .ifTrue, JustLOps(0), to: lEnd, operand: 0, pops: 1, uncond: false)
                drop()
                try expr(b, value: true)
                bind(lEnd)
            default: // ??
                let lRhs = newLabel()
                dup(); op(.pushUndef, pushes: 1)
                jump(.cmpBr, JustLOps(6 | 8, 0), to: lRhs, operand: 1, pops: 2, uncond: false)
                dup(); op(.pushNull, pushes: 1)
                jump(.cmpBr, JustLOps(6 | 8, 0), to: lRhs, operand: 1, pops: 2, uncond: false)
                goto_(lEnd)
                bind(lRhs)
                drop()
                try expr(b, value: true)
                bind(lEnd)
            }
            if !value { drop() }
        case .conditional(let t, let c, let a):
            let lElse = newLabel(), lEnd = newLabel()
            try branch(t, ifTrue: false, to: lElse)
            try expr(c, value: value)
            goto_(lEnd)
            bind(lElse)
            try expr(a, value: value)
            bind(lEnd)
        case .sequence(let es):
            for (i, x) in es.enumerated() { try expr(x, value: value && i == es.count - 1) }
        case .assign(let o, let target, let v):
            try assign(o, target, v, value: value)
        case .update(let o, let target, let prefix):
            try update(o == "++", target, prefix: prefix, value: value)
        case .call(let callee, let args, let optional):
            if optional { throw JustCompileError.unsupported("optional call") }
            if args.contains(where: { if case .spread = $0 { return true }; return false }) { throw JustCompileError.unsupported("spread") }
            switch callee {
            case .member(let o, let p, false):
                try expr(o, value: true)
                getField2(p)
                for a in args { try expr(a, value: true) }
                call(.callMethod, args.count, extra: 2)
            case .index(let o, .stringLit(let p), false):
                try expr(o, value: true)
                getField2(p)
                for a in args { try expr(a, value: true) }
                call(.callMethod, args.count, extra: 2)
            case .superExpr: throw JustCompileError.unsupported("super")
            default:
                try expr(callee, value: true)
                for a in args { try expr(a, value: true) }
                call(.call, args.count, extra: 1)
            }
            if !value { drop() }
        case .newExpr(let callee, let args):
            if args.contains(where: { if case .spread = $0 { return true }; return false }) { throw JustCompileError.unsupported("spread") }
            try expr(callee, value: true)
            dup()                     // new.target
            for a in args { try expr(a, value: true) }
            call(.callCtor, args.count, extra: 2)
            if !value { drop() }
        case .objectLit(let props):
            op(.object, pushes: 1)
            for p in props {
                guard !p.computed, p.kind == .initField || p.kind == .shorthand else { throw JustCompileError.unsupported("object literal member") }
                let key: String
                switch p.key {
                case .identifier(let n), .stringLit(let n): key = n
                default: throw JustCompileError.unsupported("object literal key")
                }
                if key == "__proto__" { throw JustCompileError.unsupported("__proto__ in a literal") }
                try expr(p.value, value: true, name: key)
                defineField(key)
            }
            if !value { drop() }
        case .functionExpr(let f), .arrowFunction(let f):
            let k = try compileChild(f)
            if value {
                op(.fclosure, JustLOps(Int32(k)), pushes: 1)
                if f.name == nil, let name { setName(name) }
            }
        case .spread: throw JustCompileError.unsupported("spread")
        case .classExpr: throw JustCompileError.unsupported("class")
        case .superExpr: throw JustCompileError.unsupported("super")
        case .newTarget: throw JustCompileError.unsupported("new.target")
        default: throw JustCompileError.unsupported("expression")
        }
    }

    // MARK: - Suspension (CORE-20)
    //
    //   yield e        e; yield_; resumeGen L; <return path>; L:          (the received value on TOS at L)
    //   await e        e; await_ p; resumeGen L; <return path>; L:
    //   yield* e       e; yieldStarInit; undefined; yieldStar L; <return path>; L:   ([iter next recv] -> [value])
    // resumeGen: next → L; throw → thrown at that word (the frame's regions catch it); return → falls through to the
    // return path, which drops the operands under the value and returns through every finally. L is a block start,
    // so the borrow pass keeps nothing borrowed across the suspension.

    private func suspend(_ o: String, _ x: Node) throws {
        switch o {
        case "await":
            guard fn.isAsync else { throw JustCompileError.unsupported("await outside an async function") }
            try expr(x, value: true)
            op(.await_, JustLOps(fn.promiseLoc), pops: 1, pushes: 1)
            resumePoint()
        case "yield":
            guard fn.isGenerator else { throw JustCompileError.unsupported("yield outside a generator") }
            try expr(x, value: true)
            op(.yield_, pops: 1, pushes: 1)
            resumePoint()
        default:
            guard fn.isGenerator else { throw JustCompileError.unsupported("yield outside a generator") }
            try expr(x, value: true)
            op(.yieldStarInit, pops: 1, pushes: 2)
            op(.pushUndef, pushes: 1)
            let lDone = newLabel()
            guard fn.reachable else { bind(lDone); return }
            var l = LInsn(op: .yieldStar, operands: JustLOps(0), pops: 3, pushes: 1)
            l.targetPC = lDone; l.targetOperand = 0
            fn.labelDepth[lDone] = fn.depth - 2
            emit(l)
            genReturnPath()
            bind(lDone)
        }
    }
    private func resumePoint() {
        let l = newLabel()
        jump(.resumeGen, JustLOps(0), to: l, operand: 0, pops: 0, uncond: false)
        genReturnPath()
        bind(l)
    }
    /// A return completion at a resume point: the value on TOS, operands of the enclosing expression under it.
    private func genReturnPath() {
        if fn.finallies.isEmpty {
            var d = fn.depth - 1
            while d > 0 { op(.nip, pops: 2, pushes: 1); d -= 1 }
        }
        returnTop()
    }

    private func emitThis() throws {
        if !fn.isArrow { pushThis(); return }
        // Arrow: the nearest non-arrow function's `this`, captured through the chain.
        var f = fn!
        while f.isArrow, let p = f.parent { f = p }
        if pass == 1 && f.thisBinding == nil {
            needsThis.insert(f.ordinal)
            op(.pushUndef, pushes: 1)      // pass 1 only measures
            return
        }
        guard let b = f.thisBinding else { throw JustCompileError.unsupported("this") }
        op(.getVarRef, JustLOps(capture(b, into: fn)), pushes: 1)
    }

    private func assign(_ o: String, _ target: Node, _ v: Node, value: Bool) throws {
        let ar: JOp?
        if o == "=" { ar = nil }
        else if let a = JustCompiler.arCode(String(o.dropLast())) { ar = a }
        else { throw JustCompileError.unsupported("operator \(o)") }
        switch target {
        case .identifier(let n):
            let r = try resolve(n)
            if let ar {
                emitLoad(r)
                try rhs(ar, v)
            } else {
                try expr(v, value: true, name: n)
            }
            try emitStore(r, keep: value)
        case .member(let obj, let p, false), .index(let obj, .stringLit(let p), false):
            try expr(obj, value: true)
            if let ar {
                dup(); getField(p)
                try rhs(ar, v)
            } else {
                try expr(v, value: true)
            }
            if value { op(.insert2, pops: 2, pushes: 3) }
            putField(p)
        default:
            throw JustCompileError.unsupported("assignment target")
        }
    }
    /// The right side of a compound assignment and its operator (TOS = TOS ar v).
    private func rhs(_ ar: JOp, _ v: Node) throws {
        if ar == .bor, case .intLit(0) = v { unop(.toInt32); return }
        if case .numberLit(let d) = v, Int32(exactly: d) == nil || (d == 0 && d.sign == .minus), let c = JustCompiler.constAr(ar) {
            let b = d.bitPattern
            op(.arithConst, JustLOps(c, Int32(bitPattern: UInt32(truncatingIfNeeded: b)), Int32(bitPattern: UInt32(truncatingIfNeeded: b >> 32))), pops: 1, pushes: 1)
            return
        }
        try expr(v, value: true)
        binop(ar)
    }

    private func update(_ inc: Bool, _ target: Node, prefix: Bool, value: Bool) throws {
        switch target {
        case .identifier(let n):
            let r = try resolve(n)
            if case .local(let b) = r, !value, !(b.isLexical && (!b.initialized || b.inSwitch)), b.kind != .const {
                writeLoc(inc ? .incLoc : .decLoc, b.slot, pops: 0, pushes: 0)
                return
            }
            emitLoad(r)
            if value && !prefix {
                op(inc ? .postInc : .postDec, pops: 1, pushes: 2)
                try emitStore(r, keep: false)
            } else {
                unop(inc ? .inc : .dec)
                try emitStore(r, keep: value)
            }
        case .member(let obj, let p, false), .index(let obj, .stringLit(let p), false):
            try expr(obj, value: true)
            dup(); getField(p)
            if value && !prefix {
                op(inc ? .postInc : .postDec, pops: 1, pushes: 2)
                op(.swap, pops: 2, pushes: 2)
                op(.perm3, pops: 3, pushes: 3)        // [old object new]
            } else {
                unop(inc ? .inc : .dec)
                if value { op(.insert2, pops: 2, pushes: 3) }
            }
            putField(p)
        default:
            throw JustCompileError.unsupported("update target")
        }
    }

    // MARK: - Peephole (the local / immediate superinstructions the fusion pass builds on)

    /// `getLoc a; pushInt k; op` → `arithLocImm` / `cmpLocImm` (k an int8); `getLoc a; getLoc b; op` →
    /// `arithLocLoc` / `cmpLocLoc`; `pushInt 0; bor` → `toInt32`; `getArg 0; getField` → `getArgField`;
    /// `putLoc n; getLoc n` → `setLoc n`; a pure push followed by `drop` → nothing. Never across a jump target.
    static func peephole(_ insns: [LInsn]) -> [LInsn] {
        var leader = Set<Int>()
        for l in insns where l.targetPC >= 0 { leader.insert(l.targetPC) }
        func arith(_ o: JOp) -> Int32? {
            switch o { case .add: return 0; case .sub: return 1; case .mul: return 2; case .band: return 3; case .bor: return 4; case .bxor: return 5; default: return nil }
        }
        func cmp(_ o: JOp) -> Int32? {
            switch o { case .lt: return 0; case .lte: return 1; case .gt: return 2; case .gte: return 3; case .eq: return 4; case .neq: return 5; case .seq: return 6; case .sneq: return 7; default: return nil }
        }
        var out: [LInsn] = []
        out.reserveCapacity(insns.count)
        var i = 0
        while i < insns.count {
            let a = insns[i]
            func at(_ k: Int) -> LInsn? { i + k < insns.count && !leader.contains(insns[i + k].pc) ? insns[i + k] : nil }
            if a.op == .getLoc, let b = at(1), let c = at(2) {
                var fusedOp: JOp? = nil, sub: Int32 = 0
                if let ar = arith(c.op) { fusedOp = b.op == .pushInt ? .arithLocImm : (b.op == .getLoc ? .arithLocLoc : nil); sub = ar }
                else if let cm = cmp(c.op) { fusedOp = b.op == .pushInt ? .cmpLocImm : (b.op == .getLoc ? .cmpLocLoc : nil); sub = cm }
                if let f = fusedOp, b.op == .getLoc || (b.operands[0] >= -128 && b.operands[0] <= 127) {
                    var l = LInsn(op: f, operands: JustLOps(sub, a.operands[0], b.operands[0]), pushes: 1)
                    l.pc = a.pc; l.site = max(a.site, b.site, c.site)
                    out.append(l); i += 3; continue
                }
            }
            if a.op == .pushInt, a.operands[0] == 0, let b = at(1), b.op == .bor {
                var l = LInsn(op: .toInt32, pops: 1, pushes: 1); l.pc = a.pc; l.site = max(a.site, b.site); out.append(l); i += 2; continue
            }
            if a.op == .getArg, a.operands[0] == 0, let b = at(1), b.op == .getField {
                var l = LInsn(op: .getArgField, operands: b.operands, pushes: 1); l.pc = a.pc; l.site = max(a.site, b.site); out.append(l); i += 2; continue
            }
            if (a.op == .putLoc || a.op == .putArg), let b = at(1), b.op == (a.op == .putLoc ? JOp.getLoc : .getArg), b.operands[0] == a.operands[0] {
                var l = a; l.op = a.op == .putLoc ? .setLoc : .setArg; l.pushes = 1; out.append(l); i += 2; continue
            }
            switch a.op {
            case .pushInt, .pushDouble, .pushUndef, .pushNull, .pushTrue, .pushFalse, .getLoc, .getArg:
                if !leader.contains(a.pc), let b = at(1), b.op == .drop { i += 2; continue }
            default: break
            }
            out.append(a); i += 1
        }
        return out
    }
}
