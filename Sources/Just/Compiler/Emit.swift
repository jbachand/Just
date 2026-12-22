// Emit.swift — PARSE-15: the codegen core of the new-AST compiler (docs/JUST_PORT.md §4.2, D67).
//
// `JustEmitter` walks the PARSE-00 AST (Parser/AST.swift) once and emits, per function, the `LInsn` stack stream
// that PARSE-14's backend contract (`JustLowerCore.finish`, Lower/JustPasses.swift) lowers. Names are resolved from
// PARSE-11's records (Compiler/Scope*.swift: the per-node `res` word, bindings, closure-variable chains), so there is
// no second compile pass: the prototype compiler (Compiler/JustCompiler.swift) ran its walk twice to learn captures
// and TDZ reads, PARSE-11 computes the same facts up front.
//
// The stream is the prototype's, shape for shape, so the passes and the kernels see the same code:
//   * loops are inverted (`goto test; body; update; test: cond → body`), conditions are `cmpBr`,
//   * `x | 0` is `toInt32`, `x op <non-int32 double literal>` is `arithConst`,
//   * statement forms leave no value, the peephole (JustCompiler.peephole) forms the local superinstructions,
//   * locals get slots in the prototype's order (completion, hidden `this`, vars, functions, lexicals at a
//     function's entry; a block's lexicals and functions at the block's entry; hidden temporaries where needed).
//
// Layout of the emitter (one class, one extension per family, each family in its own file):
//   Emit.swift            records, state, emission primitives (this file)
//   EmitDispatch.swift    the two dispatch switches (`stmt`, `expr`) and the stubs of the later packages' families
//   EmitScope.swift       slots, declarations, block scopes, identifier resolution, loads / stores
//   EmitFunc.swift        program and function compile, `JustFunctionInfo` fill, finish
//   EmitControl.swift     labels, break / continue / return, try / finally, dead code
//   EmitStmtCore.swift    the statement subset (if, loops, switch, for-in / for-of, var) until PARSE-17
//   EmitExprCore.swift    operators, conditions, assignment, update, object literals until PARSE-16
//   EmitCalls.swift       calls, `new`, member reads, `this`, function expressions
//   EmitSuspendCore.swift yield / await / yield* until PARSE-20
//   EmitDriver.swift      the entry point (`JUST_NEWFRONT=1` switches the engine to it)
// Anything outside the implemented subset throws `JustCompileError.unsupported` at compile time: never a wrong answer.

import Foundation

/// A block-like scope being emitted: the bindings it declared, in declaration order (their closes run in that order).
nonisolated final class EScope {
    let parent: EScope?
    let isSwitch: Bool
    var list: [Int32] = []
    init(parent: EScope?, isSwitch: Bool) { self.parent = parent; self.isSwitch = isSwitch }
}

/// A statement a `break` / `continue` can leave. Labels are atoms.
nonisolated struct EBreakable {
    var labels: [Int32]
    var breakLabel: Int
    var continueLabel: Int?          // loops only
    var outerScope: EScope?          // the scope current before the statement (break closes everything above it)
    var loopScope: EScope?           // continue closes everything above this one
    var isLoop: Bool
    var iterSlot: Int32? = nil       // a for-of loop's hidden record locals (closed when a jump leaves it)
    var asyncIter = false            // PARSE-20: a for-await loop (closed by AsyncIteratorClose, EmitSuspendForAwait.swift)
    var iterHead: (UInt32, UInt32)? = nil   // PARSE-24: the for-of head range ("5 is not a function (near '...x of o...')")
}

/// A `finally` being compiled (completion-type dispatch, CORE-15): see EmitControl.swift.
nonisolated final class EFinally {
    let ct: Int32
    let cv: Int32
    let entry: Int
    let scope: EScope?
    let breakableDepth: Int
    let depth: Int
    var jumps: [(code: Int32, label: Int, breakable: Int, closeAbove: EScope?)] = []
    var hasReturn = false
    init(ct: Int32, cv: Int32, entry: Int, scope: EScope?, breakableDepth: Int, depth: Int) {
        self.ct = ct; self.cv = cv; self.entry = entry; self.scope = scope; self.breakableDepth = breakableDepth
        self.depth = depth
    }
}

/// One function being emitted.
nonisolated final class EFn {
    let funcIndex: Int32             // ast.funcs index (0 = the program)
    let rec: Int32                   // PARSE-11 function record (JustScopes.fns)
    let parent: EFn?
    let isArrow: Bool
    let isGlobal: Bool
    let isStrict: Bool
    var isGenerator = false
    var isAsync = false
    var isAsyncGenerator = false     // PARSE-20: isGenerator too, isAsync false (no result promise; EmitSuspend.swift)
    var promiseLoc: Int32 = -1
    var name: String

    var insns: [LInsn] = []
    var lazyArguments: (binding: Int32, slot: Int32, mapping: Int32)?
    var argCount: Int32 = 0
    var nLocals: Int32 = 0
    var icCount: Int32 = 0
    var children: [UnsafeMutablePointer<JustCode>?] = []
    var closureVars: [JustClosureVar] = []
    var scope: EScope? = nil
    var labelPC: [Int] = []
    var labelDepth: [Int?] = []
    var depth = 0
    var maxDepth = 0
    var reachable = true
    var breakables: [EBreakable] = []
    var bindings: [Int32] = []       // every binding given a slot here, in order (closeCaptured)
    var completion: Int32 = -1       // global code: the completion-value local
    var finallies: [EFinally] = []
    var userTry = 0                  // PERF-STRAPPEND-DIRECT: nesting of source `try` statements being emitted
    var strWatch: [(binding: Int32, hit: Bool)] = []   // PERF-STRAPPEND-DIRECT: locals whose `+=` chain is being emitted
    var regionSeq: Int32 = 0
    var pos = EPos()                 // PARSE-21: source positions (Positions.swift)
    var templateSlots: [NodeID: Int32] = [:]
    var templateSites: [[JustTemplateElement]] = []
    // PARSE-19 (EmitClass*.swift): class constructors, methods, field-initializer regions.
    var cls: EClassFn? = nil         // the class function context (nil: an ordinary function)
    var noPrototype = false          // methods / accessors / regions / static blocks: not constructors
    var extraCVs: [JustClosureVar] = []   // closure variables after PARSE-11's (home object, element list)
    var homeCV: Int32 = -1           // closure-variable index of the home object
    var derivedThis: Int32 = -1      // a derived constructor's `this` local (TDZ until super())
    var derivedReturnLabel: Int = -1

    init(funcIndex: Int32, rec: Int32, parent: EFn?, isArrow: Bool, isGlobal: Bool, isStrict: Bool, name: String) {
        self.funcIndex = funcIndex; self.rec = rec; self.parent = parent; self.isArrow = isArrow
        self.isGlobal = isGlobal; self.isStrict = isStrict; self.name = name
    }
    func newLocal() -> Int32 { defer { nLocals += 1 }; return nLocals }
}

/// What an identifier resolves to in the function being emitted (bindings are PARSE-11 binding indices).
nonisolated enum ERef {
    case local(Int32)
    case arg(Int32)
    case closure(Int32, Int32)       // closure-variable index, the captured binding
    case global(JustAtom, Int32)     // name, script-level binding (-1: undeclared)
    /// CORE-21: a name that object environments (with / var objects) may hold: `tmp` = the local the `find` stored
    /// the first object having the name in (undefined: none), `thisTmp` = the call receiver (with object or
    /// undefined; -1 when not a callee), then the static reference.
    indirect case dynamic(JustAtom, Int32, Int32, ERef)
}

nonisolated final class JustEmitter {
    let heap: JustHeapPtr
    let atoms: JustAtomTable
    let flags: JustLowerFlags
    let ast: JustAST
    let sc: JustScopes
    var stats = JustLowerStats()
    var dump = false
    var dumpText = ""
    /// Script-level lexical names reported by JustDriver for callers that inspect the compile result.
    var lexicalNames: [String] = []
    /// Per PARSE-11 binding: its slot (local or argument index) once declared here, else -1.
    var slotOf: [Int32]
    /// PARSE-18: parameter bindings kept in locals (the general parameter prologue, EmitParams.swift).
    var localParams = Set<Int32>()
    var fn: EFn!
    /// PERF-STRAPPEND-DIRECT: the string chain / template about to be emitted appends to the accumulator already
    /// on the stack (set by assignExpr, taken by binaryExpr / templateLiteral on entry).
    var strOnto = false
    /// PARSE-21: the shared source text `JustFunctionInfo.source` points at (nil: toString has no text).
    var source: UnsafeMutablePointer<JustSource>? = nil
    let undefinedAtom: JustAtom
    /// PARSE-19: the class context the next `compileChild` takes (EmitClassFunc.swift).
    var classPending: EClassFn? = nil
    /// PARSE-19: private-name bindings that name a method or accessor (the error text of a failed brand check).
    var privateMethodBindings = Set<Int32>()
    /// PARSE-20: module code: binding -> module-environment cell (a closure variable of the module function), and
    /// that function (EmitModule.swift). Empty / nil for every other goal.
    var moduleEnv: [Int32: Int32] = [:]
    var moduleFn: EFn? = nil
    var moduleDefaultCell: Int32 = -1
    /// CORE-21: eval code (EmitEval.swift): the eval program's function, its caller environment, and seed binding ->
    /// closure-variable index of the eval function (the closure variable after the items holds new.target).
    var evalFn: EFn? = nil
    var evalOuter = JustEvalEnv()
    var evalEnvMap: [Int32: Int32] = [:]
    var evalNTIndex: Int32 = -1
    /// Sloppy eval code: its top-level var / function / Annex B names (EvalDeclarationInstantiation at run time).
    var evalVarNames: [JustAtom] = [], evalFuncNames: [JustAtom] = [], evalAnnexBNames: [JustAtom] = []

    init(heap: JustHeapPtr, ast: JustAST, scopes: JustScopes, flags: JustLowerFlags) {
        self.heap = heap; self.atoms = justAtomTable(heap); self.flags = flags; self.ast = ast; self.sc = scopes
        slotOf = [Int32](repeating: -1, count: scopes.bindings.count)
        undefinedAtom = atoms.atom("undefined")
        stackFloor = justThreadStackFloor(margin: 256 * 1024)
    }

    /// FIX-DEEPNEST: the lowest native stack address `expr` / `branch` / `stmt` may recurse to. Nesting the parser
    /// does not bound (left-nested member / call / tagged chains: it builds them in a loop) stops at JSC's RangeError
    /// instead of overflowing the thread's stack. (`binaryExpr` / `logicalExpr` walk their left spines in a loop.)
    let stackFloor: UInt
    @inline(__always) func checkStack() throws {
        if _slowPath(JustParser.stackAddress() < stackFloor) { throw emitStackOverflow() }
    }
    @inline(never) func emitStackOverflow() -> JustDriverError {
        .parse(JustParseError("Maximum call stack size exceeded.", offset: 0, kind: .range))
    }

    @inline(__always) func node(_ id: NodeID) -> ASTNode { ast.nodes.base[Int(id)] }
    @inline(__always) func kind(_ id: NodeID) -> NK { ast.nodes.base[Int(id)].kind }
    func atomName(_ a: JustAtom) -> String { atoms.name(a) ?? "?" }
    func unsupported(_ what: String) -> JustCompileError { .unsupported(what) }

    // MARK: - Emission primitives (the prototype's, unchanged)

    func emit(_ l: LInsn) {
        guard fn.reachable else { return }
        var l = l
        l.pc = fn.insns.count
        attachSite(&l)                   // PARSE-21
        fn.depth += l.pushes - l.pops
        if fn.depth > fn.maxDepth { fn.maxDepth = fn.depth }
        if l.endsBlock { fn.reachable = false }
        fn.insns.append(l)
    }
    func op(_ o: JOp, _ ops: JustLOps = JustLOps(), pops: Int = 0, pushes: Int = 0) {
        emit(LInsn(op: o, operands: ops, pops: pops, pushes: pushes))
        if o == .fclosure, !JustEmitter.prototypeCompletion, Int(ops.w.0) < fn.children.count,
           let c = fn.children[Int(ops.w.0)], c.pointee.info.kind &- JustFnKind.generator < 4 {
            // generator / async / async generator / async arrow: [[Prototype]] = its %…Function.prototype%
            emit(LInsn(op: .classOp, operands: JustLOps(JustClassSub.fnProto, Int32(c.pointee.info.kind), 0), pops: 1, pushes: 1))
        }
    }
    func newLabel() -> Int { fn.labelPC.append(-1); fn.labelDepth.append(nil); return fn.labelPC.count - 1 }
    /// Bind `l` here. Code after an unconditional transfer is dead until a label is bound: `emit` drops it.
    func bind(_ l: Int) {
        if !fn.reachable { fn.depth = fn.labelDepth[l] ?? 0; fn.reachable = true }
        fn.labelPC[l] = fn.insns.count
    }
    func jump(_ o: JOp, _ ops: JustLOps, to label: Int, operand: Int, pops: Int, uncond: Bool, tolerant: UInt32 = 0) {
        guard fn.reachable else { return }
        var l = LInsn(op: o, operands: ops, pops: pops)
        l.targetPC = label; l.targetOperand = operand; l.endsBlock = uncond; l.tolerant = tolerant
        fn.labelDepth[label] = fn.depth - pops
        emit(l)
    }
    func goto_(_ label: Int) { jump(.goto_, JustLOps(0), to: label, operand: 0, pops: 0, uncond: true) }
    func ic() -> Int32 { defer { fn.icCount += 1 }; return fn.icCount }

    func loadLocSlot(_ slot: Int32, borrowable: Bool) {
        var l = LInsn(op: .getLoc, operands: JustLOps(slot), pushes: 1)
        if borrowable { l.originKind = 1; l.originIndex = Int(slot) }
        emit(l)
    }
    func loadArgSlot(_ slot: Int32, borrowable: Bool) {
        var l = LInsn(op: .getArg, operands: JustLOps(slot), pushes: 1)
        if borrowable { l.originKind = 2; l.originIndex = Int(slot) }
        emit(l)
    }
    func loadRaw(_ slot: Int32) { loadLocSlot(slot, borrowable: true) }
    func writeLoc(_ o: JOp, _ slot: Int32, pops: Int, pushes: Int) {
        var l = LInsn(op: o, operands: JustLOps(slot), pops: pops, pushes: pushes); l.writeKind = 1; l.writeIndex = Int(slot); emit(l)
    }
    func writeArg(_ o: JOp, _ slot: Int32, pops: Int, pushes: Int) {
        var l = LInsn(op: o, operands: JustLOps(slot), pops: pops, pushes: pushes); l.writeKind = 2; l.writeIndex = Int(slot); emit(l)
    }
    func putLocal(_ slot: Int32) { writeLoc(.putLoc, slot, pops: 1, pushes: 0) }
    func binop(_ o: JOp) { var l = LInsn(op: o, pops: 2, pushes: 1); l.tolerant = 3; emit(l) }
    func unop(_ o: JOp) { op(o, pops: 1, pushes: 1) }
    func drop() { var l = LInsn(op: .drop, pops: 1); l.tolerant = 1; emit(l) }
    func dup() { op(.dup, pops: 1, pushes: 2) }
    func pushUndef() { op(.pushUndef, pushes: 1) }
    func pushThis() { var l = LInsn(op: .pushThis, pushes: 1); l.originKind = 3; emit(l) }
    func pushInt(_ v: Int32) { op(.pushInt, JustLOps(v), pushes: 1) }
    func pushNumber(_ d: Double) {
        if let i = Int32(exactly: d), !(d == 0 && d.sign == .minus) { pushInt(i); return }
        let b = d.bitPattern
        op(.pushDouble, JustLOps(Int32(bitPattern: UInt32(truncatingIfNeeded: b)), Int32(bitPattern: UInt32(truncatingIfNeeded: b >> 32))), pushes: 1)
    }
    func getField(_ a: JustAtom) { var l = LInsn(op: .getField, operands: JustLOps(Int32(bitPattern: a), ic()), pops: 1, pushes: 1); l.tolerant = 1; emit(l) }
    func getField2(_ a: JustAtom) { var l = LInsn(op: .getField2, operands: JustLOps(Int32(bitPattern: a), ic()), pops: 1, pushes: 2); l.passThrough = true; emit(l) }
    func putField(_ a: JustAtom) { var l = LInsn(op: .putField, operands: JustLOps(Int32(bitPattern: a), ic()), pops: 2); l.tolerant = 1; emit(l) }
    func defineField(_ a: JustAtom) { var l = LInsn(op: .defineField, operands: JustLOps(Int32(bitPattern: a), ic()), pops: 2, pushes: 1); l.passThrough = true; emit(l) }
    func setName(_ a: JustAtom) { var l = LInsn(op: .setName, operands: JustLOps(Int32(bitPattern: a)), pops: 1, pushes: 1); l.passThrough = true; emit(l) }
    func callOp(_ o: JOp, _ argc: Int, extra: Int) {
        var l = LInsn(op: o, operands: JustLOps(Int32(argc), 0, -1), pops: argc + extra, pushes: 1)
        l.tolerant = extra == 2 ? 3 : 1
        emit(l)
    }
    func throwTop() { var l = LInsn(op: .throw_, pops: 1); l.endsBlock = true; emit(l) }
    /// In an async function a return resolves the result promise and returns it (CORE-20).
    func ret() {
        if fn.derivedThis >= 0 {
            if fn.derivedReturnLabel < 0 { fn.derivedReturnLabel = newLabel() }
            while fn.depth > 1 { op(.nip, pops: 2, pushes: 1) }
            goto_(fn.derivedReturnLabel)
            return
        }
        if fn.isAsync { loadRaw(fn.promiseLoc); op(.asyncResolve, pops: 2, pushes: 1) }
        rawRet()
    }
    func retUndef() {
        if fn.isAsync || fn.derivedThis >= 0 { pushUndef(); ret(); return }
        var l = LInsn(op: .retUndef); l.endsBlock = true; emit(l)
    }
    func rawRet() { var l = LInsn(op: .ret, pops: 1); l.endsBlock = true; emit(l) }
    /// An IR-only marker (try regions): recorded even when unreachable (the region's bounds).
    func pseudo(_ o: JOp, _ ops: JustLOps, target: Int = -1) {
        var l = LInsn(op: o, operands: ops)
        l.pc = fn.insns.count; l.targetPC = target
        fn.insns.append(l)
    }
}
