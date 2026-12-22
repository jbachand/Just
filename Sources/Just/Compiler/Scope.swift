// Scope.swift — PARSE-11: scope analysis over the new AST (docs/JUST_PARSER.md §10). The pass between the parser and
// the new-AST compiler (PARSE-15+): one walk per compile that produces
//   * scope records (block / for head / switch / catch / class / with / function / parameter / body / program),
//   * binding records per scope (var / let / const / class / function / param / catch / import / private name, the
//     implicit `arguments`, the hidden `this` / `new.target` / home object / active function), Annex B function twins,
//   * exact captures: closure-variable chains per function (QuickJS `closure_var`: the parent's binding, or the
//     parent's own closure variable), the `captured` bit on every binding a nested function really reads or writes,
//   * TDZ elimination: an access in the binding's own function that the walk reaches after the binding's single
//     initialization (and not in a switch scope) needs no check,
//   * `this` / `arguments` / `new.target` / `super` needs, propagated through arrows to the function that owns them,
//   * class field initializers as their own function regions (one per class for instance fields, one for static
//     fields; PARSE-08 keeps the initializer as an expression in `classMember.b`, with no `ASTFunc`),
//   * one resolution word per node (`res`): what an identifier resolves to, which scope a block-like node opened.
//
// The model is the prototype compiler's (Compiler/JustScope.swift + JustCompiler pass 1) and QuickJS's / JeffJS's
// (JeffJSCompiler resolveVariables 758–1217, closure vars 1883–2370, JeffJSParser 753–980, 1706–2030), computed up
// front over the AST instead of by a second compile pass. Output is plain records in raw buffers (`JustPodVec`), no
// Swift class per scope, no per-node allocation; one `JustScopes` object per compile.
//
// Walk order = the prototype compiler's emission order, so closure-variable lists come out in the same order:
// hoisted function declarations are visited at the entry of their scope, `for` is init / body / update / test,
// `while` / `do` are body / test, `switch` is discriminant / all tests / all bodies.

/// Scope kinds (`JustScopeRec.kind`).
nonisolated enum SK {
    static let program: UInt8 = 0      // script / eval top level (script declarations are global: BF.global)
    static let module: UInt8 = 1       // module top level (imports, every declaration a module-environment local)
    static let function: UInt8 = 2     // parameters + vars + top-level functions and lexicals (simple case)
    static let params: UInt8 = 3       // parameters only (FF.hasParamExpressions: the body has its own scope)
    static let body: UInt8 = 4         // the body's vars / functions / lexicals under a `params` scope
    static let funcName: UInt8 = 5     // a named function expression's own name (outside its parameters)
    static let block: UInt8 = 6        // `{ … }` with declarations (a block without any opens no scope)
    static let forHead: UInt8 = 7      // `for (let/const …)` / `for (let/const … in/of …)`: per-iteration bindings
    static let `switch`: UInt8 = 8     // the case block: every lexical access is checked (a case may skip the init)
    static let `catch`: UInt8 = 9      // the catch parameter(s)
    static let `class`: UInt8 = 10     // a class's inner name and private names
    static let with: UInt8 = 11        // a `with` body: dynamic (SF.dynamic), holds no bindings
    static let region: UInt8 = 12      // a class field-initializer region's own scope (hidden bindings only)
    static let evalEnv: UInt8 = 13     // CORE-21: eval code's caller environment (the seeds), above the program scope
}

/// Scope flags (`JustScopeRec.flags`).
nonisolated enum SF {
    static let dynamic: UInt8 = 1 << 0      // a `with` body: names may resolve to its object at run time
    static let evalVisible: UInt8 = 1 << 1  // PARSE-12 marked a binding here as reachable by name (eval / with)
    static let hasCaptured: UInt8 = 1 << 3  // some binding of this scope is captured (close it on exit)
}

/// Binding kinds (`JustBindingRec.kind`).
nonisolated enum BK {
    static let `var`: UInt8 = 0, `let`: UInt8 = 1, const: UInt8 = 2, `class`: UInt8 = 3, function: UInt8 = 4
    static let param: UInt8 = 5, catchParam: UInt8 = 6, `import`: UInt8 = 7, importNamespace: UInt8 = 8
    static let fnSelf: UInt8 = 9          // a named function expression's name (immutable; the callee)
    static let classInner: UInt8 = 10     // a class's own name inside its body (const-like, TDZ until defined)
    static let privateName: UInt8 = 11    // `#x` declared by a class (QuickJS: a const in the class scope)
    static let arguments: UInt8 = 12      // the implicit arguments object (FunctionDeclarationInstantiation 15–22)
    static let this: UInt8 = 13           // hidden: the function's `this`, captured by arrows / eval
    static let newTarget: UInt8 = 14      // hidden: `new.target`, captured by arrows / eval
    static let homeObject: UInt8 = 15     // hidden: the method's home object (`super.x` in an arrow / eval)
    static let activeFunction: UInt8 = 16 // hidden: the active constructor (`super()` in an arrow / eval)
    /// CORE-21 hidden: an object environment's object (name 0; `spare` = JustEvalItemKind: with / var / argvar object)
    static let objectEnv: UInt8 = 17
    /// Kinds whose accesses may observe the TDZ.
    @inline(__always) static func tdzable(_ k: UInt8) -> Bool {
        k == `let` || k == const || k == `class` || k == classInner || k == `import` || k == param || k == catchParam
    }
}

/// Binding flags (`JustBindingRec.flags`).
nonisolated enum BF {
    static let captured: UInt16 = 1 << 0     // a nested function (or eval) accesses it: it lives in a cell
    static let needsTDZ: UInt16 = 1 << 1     // some access in its own function needs the check (init it "uninit")
    static let initialized: UInt16 = 1 << 2  // walk state: the initialization has been passed (true after analysis)
    static let global: UInt16 = 1 << 3       // script top level: a global-object var/function or a global lexical
    static let exported: UInt16 = 1 << 4     // module export (importers reach it: a cell, like a captured binding)
    static let annexB: UInt16 = 1 << 5       // block function with a var twin (`link`), copied when evaluated
    static let annexBVar: UInt16 = 1 << 6    // the var twin an Annex B block function created
    static let paramCopy: UInt16 = 1 << 7    // body var named like a parameter (separate parameter scope): starts
                                             // with the parameter's value (`link` = the parameter binding)
    static let argumentsObject: UInt16 = 1 << 8 // initialized with the arguments object (implicit, or `var arguments`)
    static let assigned: UInt16 = 1 << 9     // written somewhere besides its initialization
    static let evalVisible: UInt16 = 1 << 10 // a direct eval may read / write it by name
    static let fromPattern: UInt16 = 1 << 11 // param / catch leaf of a pattern, default or rest (not an argument alias)
    static let referenced: UInt16 = 1 << 12  // read or written somewhere (besides its declaration)
}

/// The resolution word of a node (`JustScopes.res`). Low 24 bits: an index + 1 (0 = none). On an `identifier`
/// (reference or binding identifier), `privateName`, `thisExpr` / `newTarget` / `superExpr` / `superCall` in an
/// arrow: a local binding (no RW.closure / RW.global), a closure variable of the referencing function (RW.closure),
/// or a global (RW.global: a script-level binding, or 0 = an undeclared name looked up by name). On a block-like node
/// (block, for/for-in/for-of, switch, catchClause, classNode, withStmt, an if branch holding a function declaration):
/// RW.scope + the scope it opened. On a field `classMember`: RW.region + the function record of its region.
nonisolated enum RW {
    static let indexMask: UInt32 = 0x00FF_FFFF
    static let decl: UInt32 = 1 << 24      // the binding's declaration (an initialization, never a TDZ read)
    static let dynamic: UInt32 = 1 << 25   // a `with` / sloppy-eval scope lies between the access and its binding
    static let tdz: UInt32 = 1 << 26       // the access needs a TDZ check
    static let closure: UInt32 = 1 << 27   // index = closure variable of the referencing function
    static let global: UInt32 = 1 << 28    // index = script-level binding, or 0 (undeclared: by name)
    static let scope: UInt32 = 1 << 29     // block-like node: index = scope
    static let region: UInt32 = 1 << 30    // field classMember: index = region function record
}

/// Function-record flags (`JustFnScope.flags`).
nonisolated enum SFF {
    static let arrow: UInt32 = 1 << 0
    static let usesThis: UInt32 = 1 << 1          // `this` here or in a nested arrow (set on every function between)
    static let usesArguments: UInt32 = 1 << 2     // `arguments` resolves to this function's object (or a nested arrow's)
    static let needsArguments: UInt32 = 1 << 3    // the function uses its implicit arguments object
    static let mappedArguments: UInt32 = 1 << 4   // sloppy + simple parameters: indices alias the parameters
    static let usesNewTarget: UInt32 = 1 << 5
    static let usesSuperProperty: UInt32 = 1 << 6
    static let usesSuperCall: UInt32 = 1 << 7
    static let hasDirectEval: UInt32 = 1 << 8     // a direct eval in this function's own code
    static let hasWith: UInt32 = 1 << 9
    static let fieldInit: UInt32 = 1 << 10        // a class field-initializer region (funcIndex -1)
    static let staticFields: UInt32 = 1 << 11     // … of the static fields
    static let strict: UInt32 = 1 << 12
    static let paramScope: UInt32 = 1 << 13       // separate parameter scope (FF.hasParamExpressions)
    static let program: UInt32 = 1 << 14         // funcs[0]
    static let argumentsEscape: UInt32 = 1 << 24  // PERF-ARGUMENTS: an own `arguments` use outside argsSafe
}

nonisolated struct JustScopeRec {
    var parent: Int32 = -1     // enclosing scope; a function's outermost scope points into its creator (-1: program)
    var fn: Int32 = 0          // owning function record
    var node: NodeID = 0       // the node that opened it (function / program / classNode / block / … )
    var first: Int32 = -1      // first binding (chained by JustBindingRec.next)
    var count: Int32 = 0
    var depth: Int32 = 0       // nesting depth from the program scope
    var kind: UInt8 = 0        // SK
    var flags: UInt8 = 0       // SF
}

nonisolated struct JustBindingRec {
    var name: JustAtom = 0     // 0 for the hidden kinds
    var kind: UInt8 = 0        // BK
    var spare: UInt8 = 0
    var flags: UInt16 = 0      // BF
    var scope: Int32 = 0
    var next: Int32 = -1       // next binding of the same scope
    var decl: NodeID = 0       // declaring identifier (function / class node for anonymous defaults; 0 implicit)
    var link: Int32 = -1       // param / catch: position; BF.annexB(Var): the twin; BF.paramCopy: the parameter
    var prev: Int32 = -1       // analysis-internal: the binding of the same name it shadows
}

/// A closure variable (QuickJS closure_var): `isLocal` = `outer` is a binding of the parent function, else `outer`
/// is the parent's own closure-variable index. `binding` is always the captured binding itself.
nonisolated struct JustCVRec {
    var binding: Int32 = 0
    var outer: Int32 = 0
    var fn: Int32 = 0
    var isLocal: Bool = false
}

/// One function: index = `ast.funcs` index (`ASTFunc.scope`), then the field-initializer regions.
nonisolated struct JustFnScope {
    var funcIndex: Int32 = -1     // -1 for a region
    var parent: Int32 = -1        // the function record it is created in
    var node: NodeID = 0          // function / program node (classNode for a region)
    var scope: Int32 = -1         // its outermost own scope (funcName, else paramScope)
    var paramScope: Int32 = -1    // parameters (== varScope unless SFF.paramScope)
    var varScope: Int32 = -1      // vars, top-level functions and lexicals
    var cvStart: Int32 = 0        // closure variables: cvs[cvStart ..< cvStart + cvCount]
    var cvCount: Int32 = 0
    var thisFn: Int32 = 0         // the function whose this / arguments / new.target / super it uses (arrows: up)
    var depth: Int32 = 0
    var order: Int32 = -1         // visit order = the prototype's compile order (hoisted declarations first)
    var flags: UInt32 = 0         // SFF
    var thisB: Int32 = -1, argumentsB: Int32 = -1, newTargetB: Int32 = -1, homeB: Int32 = -1, activeB: Int32 = -1
}

/// The analysis of one AST. Records stay valid as long as this object; `res` is indexed by NodeID.
nonisolated final class JustScopes {
    let ast: JustAST
    var scopes = JustPodVec<JustScopeRec>(capacity: 64)
    var bindings = JustPodVec<JustBindingRec>(capacity: 256)
    var fns = JustPodVec<JustFnScope>(capacity: 32)
    var cvs = JustPodVec<JustCVRec>(capacity: 64)
    /// One word per node (RW), zero-initialized. `var` for PARSE-13: the preparse sub-analyzer grows it with the AST.
    var res: UnsafeMutablePointer<UInt32>
    var nodeCount: Int
    /// PARSE-13 (Lazy.swift): while a preparsed function body is analyzed on its own, every name that resolves to no
    /// binding is appended here as `atom | write << 32` (first occurrence order, deduplicated by `lazyFreeKeys`).
    var recordFree = false
    var lazySeeds: [JustLazySeed] = []     // PARSE-13: closure variables of a lazily compiled function
    var lazyFree = JustPodVec<UInt64>(capacity: 16)
    var lazyFreeKeys: UnsafeMutablePointer<UInt32>? = nil
    var lazyFreeMask = 0

    // Analysis state (ScopeTable.swift / ScopeWalk.swift); freed by `finishAnalysis`.
    var cf: Int32 = 0                       // current function record
    var cs: Int32 = -1                      // current scope
    var order: Int32 = 0
    var argumentsAtom: JustAtom = 0
    var programIsFunction = false            // ProgramKind.functionBody: the program is a function (own arguments)
    var ntKeys: UnsafeMutablePointer<UInt32>, ntVals: UnsafeMutablePointer<Int32>
    var ntMask = 0, ntUsed = 0
    var cvKeys: UnsafeMutablePointer<UInt64>, cvVals: UnsafeMutablePointer<Int32>
    var cvMask = 0, cvUsed = 0
    var cvLocal = JustPodVec<Int32>(capacity: 64)      // closure variable -> its index in its function
    var capLast = JustPodVec<UInt64>(capacity: 256)    // per binding: (fn + 1) << 32 | local of its latest capture
    var scratch = JustPodVec<UInt32>(capacity: 64)     // prescan: lexical names of enclosing blocks
    var spine = JustPodVec<NodeID>(capacity: 64)       // iterative walk of left-nested chains
    /// PERF-ARGUMENTS: `arguments` identifier nodes that are the object of a plain read `arguments.length` /
    /// `arguments[k]`. A call receiver, write, delete, or optional chain is an escaping use.
    var argsSafe = Set<NodeID>()
    var lengthAtom: JustAtom = 0
    var classStack = JustPodVec<Int32>(capacity: 8)    // class scopes being walked (private names)
    /// PARSE-12's analysis of the same AST (eval sites, `with`, names that must stay reachable by name).
    let dyn: JustDynamicScopes
    /// (owner node << 8 | DynScopeKind) -> PARSE-12 scope; filled only when `dyn` is not empty.
    var dynScopeIndex: [UInt64: Int32] = [:]
    /// PARSE-12 synthetic function (field initializer expression) by node.
    var dynRegion: [NodeID: Int32] = [:]
    /// Per node, from PARSE-12 (empty when it found nothing dynamic): 1 = a `DynRef` identifier, 2 = a direct-eval call.
    var dynMark: [UInt8] = []
    // CORE-21 (ScopeEval.swift): PARSE-12 object binding -> its hidden PARSE-11 binding (-1 none); astFunc -> DynFunc;
    // per direct-eval call node the PARSE-11 binding of each site item (-1: reached by name, e.g. a global).
    var dynObjB: [Int32] = []
    var dynFnOf: [Int32: Int32] = [:]
    var siteBindings: [NodeID: [Int32]] = [:]
    var sitePrivateBindings: [NodeID: [Int32]] = [:]
    /// Eval code: the caller environment (`evalSeedB[i]` = the binding of item i, declared in `evalSeedScope`).
    var evalEnv: JustEvalEnv? = nil
    var evalSeedB: [Int32] = []
    var evalSeedIndex: [Int32: Int32] = [:]
    var evalSeedScope: Int32 = -1
    var evalSloppy = false
    var evalTopFunctions = false
    var evalRegion1: [JustAtom: Int32] = [:]

    init(ast: JustAST, dyn: JustDynamicScopes) {
        self.ast = ast
        self.dyn = dyn
        nodeCount = ast.nodes.count
        res = .allocate(capacity: max(nodeCount, 1))
        res.initialize(repeating: 0, count: max(nodeCount, 1))
        ntMask = 255
        ntKeys = .allocate(capacity: ntMask + 1); ntKeys.initialize(repeating: 0, count: ntMask + 1)
        ntVals = .allocate(capacity: ntMask + 1)
        cvMask = 63
        cvKeys = .allocate(capacity: cvMask + 1); cvKeys.initialize(repeating: 0, count: cvMask + 1)
        cvVals = .allocate(capacity: cvMask + 1)
    }
    deinit {
        scopes.free(); bindings.free(); fns.free(); cvs.free(); res.deallocate(); lazyFree.free()
        lazyFreeKeys?.deallocate()
        releaseAnalysisState()
    }
    private var stateFreed = false
    func releaseAnalysisState() {
        if stateFreed { return }
        stateFreed = true
        ntKeys.deallocate(); ntVals.deallocate(); cvKeys.deallocate(); cvVals.deallocate()
        cvLocal.free(); capLast.free(); scratch.free(); spine.free(); classStack.free()
        dynMark = []; dynRegion = [:]
    }

    /// Bytes held by the results (records + the node table).
    var bytes: Int { scopes.bytes + bindings.bytes + fns.bytes + cvs.bytes + nodeCount * 4 }

    // MARK: Reading the results (the compiler's API)

    @inline(__always) func word(_ id: NodeID) -> UInt32 { res[Int(id)] }
    /// The local binding an access resolves to, or -1 (closure / global / not a reference).
    @inline(__always) func localBinding(_ id: NodeID) -> Int32 {
        let w = res[Int(id)]
        return w & (RW.closure | RW.global | RW.scope | RW.region) == 0 ? Int32(w & RW.indexMask) - 1 : -1
    }
    /// The closure-variable index (in the referencing function) an access resolves to, or -1.
    @inline(__always) func closureIndex(_ id: NodeID) -> Int32 {
        let w = res[Int(id)]
        return w & RW.closure != 0 ? Int32(w & RW.indexMask) - 1 : -1
    }
    /// The binding an access finally reaches (local, captured or script-level), or -1 for an undeclared global.
    func target(_ id: NodeID, in fn: Int32) -> Int32 {
        let w = res[Int(id)]
        if w & (RW.scope | RW.region) != 0 { return -1 }
        let i = Int32(w & RW.indexMask) - 1
        if i < 0 { return -1 }
        return w & RW.closure != 0 ? cvs[Int(fns[Int(fn)].cvStart + i)].binding : i
    }
    /// The scope a block-like node opened, or -1.
    @inline(__always) func scopeOf(_ id: NodeID) -> Int32 {
        let w = res[Int(id)]
        return w & RW.scope != 0 ? Int32(w & RW.indexMask) - 1 : -1
    }
    /// The region (function record) of a field `classMember`, or -1.
    @inline(__always) func regionOf(_ member: NodeID) -> Int32 {
        let w = res[Int(member)]
        return w & RW.region != 0 ? Int32(w & RW.indexMask) - 1 : -1
    }
    /// The closure-variable index of `binding` in function `fn`, or -1 (hidden bindings of `super()` in arrows).
    func closureIndex(of binding: Int32, in fn: Int32) -> Int32 {
        let f = fns[Int(fn)]
        var i: Int32 = 0
        while i < f.cvCount { if cvs[Int(f.cvStart + i)].binding == binding { return i }; i += 1 }
        return -1
    }
    /// The function a binding belongs to.
    @inline(__always) func fnOf(binding b: Int32) -> Int32 { scopes[Int(bindings[Int(b)].scope)].fn }

    // MARK: PARSE-12 (docs/JUST_PARSER.md §10)

    /// The PARSE-12 scope (`JustDynamicScopes.scopes`) that corresponds to scope `s`, or -1 (no eval / with anywhere).
    func dynScope(_ s: Int32) -> Int32 {
        if dyn.isEmpty { return -1 }
        let r = scopes[Int(s)]
        let k: DynScopeKind
        switch r.kind {
        case SK.program, SK.module: k = .program
        case SK.funcName: k = .funcName
        case SK.params: k = .params
        case SK.function, SK.body, SK.region: k = .body
        case SK.forHead: k = .forHead
        case SK.switch: k = .switchBlock
        case SK.catch: k = .catchClause
        case SK.class: k = .classBody
        case SK.with: k = .with
        default: k = .block
        }
        return dynScopeIndex[UInt64(UInt32(bitPattern: r.node)) << 8 | UInt64(k.rawValue)] ?? -1
    }
    /// The PARSE-12 binding of binding `b` (same scope, same name), or -1.
    func dynBinding(_ b: Int32) -> Int32 {
        let s = dynScope(bindings[Int(b)].scope)
        if s < 0 || bindings[Int(b)].name == 0 { return -1 }
        return dyn.lookup(Int32(bitPattern: bindings[Int(b)].name), in: s) ?? -1
    }
}
