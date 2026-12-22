// DynamicScope.swift — PARSE-12: dynamic scopes, compiler half (docs/JUST_PARSER.md §10).
//
// Direct eval sites, `with` statements and the var objects of sloppy direct eval, over the AST. The pass answers, for
// a whole compile (script / module / eval code / Function body):
//   * which functions contain a direct eval or a `with` (own and in their subtree) and what each needs: a var object
//     for the eval code's `var`/function declarations (`*var*` in the body, `*argvar*` for a call in the formal
//     parameters), `this` / `arguments` / `new.target` / super kept alive for the eval code;
//   * for every direct eval site the bindings it can name (`DynItem`, innermost first, shadowed names dropped, with the
//     EvalDeclarationInstantiation region of each) and the private names of the enclosing classes;
//   * which bindings must be reachable BY NAME at run time (`DynBinding.flags`: `marked` = visible from an eval site,
//     `withFallback` = the static fallback of a name that a `with` body may capture) and, for every function, the
//     bindings it must capture on the way (`captures`, the closure chain from the site's function out to the owner);
//   * for every identifier reference whose lookup crosses an object environment (a `with` object or the var object
//     of a sloppy function with a direct eval) the list of objects to try first and the static fallback (`DynRef`).
//
// The pass keeps its own light scope table (names per scope; no slots, no TDZ, no captures other than the forced
// ones above): PARSE-11 (Compiler/Scope.swift) owns slot assignment and ordinary captures and consumes this table
// through the hook in §10 (scopes are keyed by the NodeID that introduces them). Code without eval/with costs one
// linear scan of the node arena (`isEmpty`), nothing else.
//
// Logic from JeffJSCompiler 1399–1700 (visibleBindings, buildEvalSite, varObjectsOutside, evalItemClosureVar) and
// JeffJSParser 942–980, 1001–1146, 1234–1337 (noteDirectEvalCall, emitScope*Var with the with chain, delete);
// none of its bytecode splicing. Compile-time host code: Swift arrays are fine here (D66/§14).

nonisolated enum DynScopeKind: UInt8 {
    case program, funcName, params, body, block, forHead, switchBlock, catchClause, classBody, with
}

nonisolated enum DynBindKind: UInt8 {
    case varDecl, function, annexBFunction, param, arguments, letDecl, constDecl, classDecl, catchParam, classInner,
         funcName, importBinding
    /// Hidden object-environment bindings (name atom 0): the object of a `with`, `*var*`, `*argvar*`.
    case withObject, varObject, argVarObject
}

/// `DynBinding.flags`.
nonisolated enum DBF {
    static let marked: UInt8 = 1          // visible from a direct eval site: reachable by name at run time
    static let withFallback: UInt8 = 2    // static fallback of a name a `with` body (or a var object) may capture
    static let global: UInt8 = 4          // sloppy-script top level: lives on the global object / global lexical env
    static let objectEnv: UInt8 = 8       // withObject / varObject / argVarObject
    static let captured: UInt8 = 16       // forced into a closure variable by the chain (owner side)
    static let annexBConflict: UInt8 = 32 // annexBFunction: hoisting blocked, no var binding is created
}

nonisolated struct DynScope {
    var kind: DynScopeKind
    var owner: NodeID                 // the node that introduces it (function node, block, with, class, program, …)
    var fn: Int32                     // DynFunc index
    var parent: Int32                 // enclosing scope, across function boundaries (-1 at the root)
    var firstBinding: Int32 = -1      // declaration-order list (`DynBinding.next`)
    var lastBinding: Int32 = -1
    /// The object environment between this scope's own bindings and its parent: the `with` object, the var object
    /// of a body scope, the `*argvar*` of a parameter scope. -1 = none.
    var dynBinding: Int32 = -1
    var privStart: Int32 = 0          // private names declared by this class body (`JustDynamicScopes.privNames`)
    var privCount: Int32 = 0
}

nonisolated struct DynBinding {
    var name: Int32                   // atom (0 for hidden objects)
    var kind: DynBindKind
    var flags: UInt8 = 0
    var scope: Int32
    var next: Int32 = -1              // next binding of the same scope
}

nonisolated enum DYF {
    static let hasDirectEval: UInt32 = 1 << 0     // a direct eval call in this function itself (not a nested function)
    static let subtreeHasEval: UInt32 = 1 << 1    // … in this function or any function nested in it
    static let hasWith: UInt32 = 1 << 2
    static let subtreeHasWith: UInt32 = 1 << 3
    static let strict: UInt32 = 1 << 4
    static let needsVarObject: UInt32 = 1 << 5    // sloppy, eval in the body: `varObject` binding exists
    static let needsArgVarObject: UInt32 = 1 << 6 // sloppy, eval in the formal parameters: `argVarObject` exists
    static let evalNeedsThis: UInt32 = 1 << 7     // set on the non-arrow function an eval (or arrow chain) sees
    static let evalNeedsArguments: UInt32 = 1 << 8
    static let evalNeedsNewTarget: UInt32 = 1 << 9
    static let evalNeedsSuper: UInt32 = 1 << 10   // method / constructor whose eval code may use `super.x`
    static let arrow: UInt32 = 1 << 11
    static let synthetic: UInt32 = 1 << 12        // class-field initializer (no ASTFunc): `astFunc` is -1
    static let separateParams: UInt32 = 1 << 13   // parameter expressions: parameters get their own scope
    static let isEvalRoot: UInt32 = 1 << 14       // the program record of eval code
}

nonisolated struct DynFunc {
    var astFunc: Int32                // index in `ast.funcs` (-1 for a synthetic field initializer)
    var node: NodeID
    var parent: Int32                 // enclosing DynFunc (-1 for the program)
    var defScope: Int32               // the scope the function is defined in (-1 for the program)
    var nameScope: Int32 = -1         // named function expression: the scope holding its own name
    var paramsScope: Int32 = -1       // == bodyScope when there are no parameter expressions
    var bodyScope: Int32 = -1
    var flags: UInt32 = 0
    var varObject: Int32 = -1         // binding indices of the hidden objects (-1 = none)
    var argVarObject: Int32 = -1
    var captureStart: Int32 = 0       // forced captures: `captures[captureStart ..< captureStart + captureCount]`
    var captureCount: Int32 = 0
}

/// Where the var/function declarations of a sloppy direct eval's code go.
nonisolated enum DynVarEnv: UInt8 {
    case global             // sloppy script code: the global variable environment
    case functionBody       // sloppy function, call in the body: the `varObject` of `DynSite.fn`
    case parameters         // sloppy function, call in the formal parameters: its `argVarObject`
    case inherited          // sloppy eval code (direct eval inside eval code): its caller's variable environment
    case own                // strict (or module) code: the eval code has its own variable environment
}

nonisolated enum DynSiteFlag {
    static let strict: UInt16 = 1 << 0            // the eval code is strict (caller strict)
    static let inParams: UInt16 = 1 << 1          // the call is in the formal parameters
    static let inWith: UInt16 = 1 << 2            // a `with` object sits between the call and the function
    static let inheritsCaller: UInt16 = 1 << 3    // inside eval code: names not found locally continue in the root's site
    static let inFieldInit: UInt16 = 1 << 4       // inside a class field initializer / static block
    static let spreadArgs: UInt16 = 1 << 5        // a spread argument: the eval operand is not statically the first
}

nonisolated struct DynSite {
    var node: NodeID                  // the call node
    var fn: Int32                     // DynFunc the call is in
    var scope: Int32                  // innermost scope at the call
    var flags: UInt16 = 0
    var varEnv: DynVarEnv = .global
    var itemStart: Int32 = 0          // `JustDynamicScopes.items`, innermost first
    var itemCount: Int32 = 0
    var privStart: Int32 = 0          // private names of the enclosing classes (atoms), innermost class first
    var privCount: Int32 = 0
}

nonisolated enum DynItemFlag {
    static let objectEnv: UInt8 = 1   // a `with` object / var object: look the name up on the object first
    static let outside: UInt8 = 2     // owned by an enclosing function: reached through the closure chain
}

nonisolated struct DynItem {
    var name: Int32                   // atom (0 for object environments)
    var binding: Int32                // DynBinding index
    var region: UInt8                 // EvalDeclarationInstantiation: 0 between call and var env, 1 var env, 2 outside
    var flags: UInt8
}

nonisolated enum DynRefFlag {
    static let read: UInt8 = 1, write: UInt8 = 2, callee: UInt8 = 4, typeofOperand: UInt8 = 8, deleteOperand: UInt8 = 16
}

/// An identifier reference whose lookup passes object environments before it reaches its static binding.
nonisolated struct DynRef {
    var node: NodeID                  // the identifier node
    var scope: Int32
    var binding: Int32                // static fallback (-1: global / unresolvable)
    var hopStart: Int32               // `JustDynamicScopes.hops`: object bindings to try, innermost first
    var hopCount: Int32
    var flags: UInt8
}

nonisolated final class JustDynamicScopes {
    let ast: JustAST
    let atoms: JustParserAtoms
    var scopes: [DynScope] = []
    var bindings: [DynBinding] = []
    var funcs: [DynFunc] = []
    var sites: [DynSite] = []
    var items: [DynItem] = []
    var refs: [DynRef] = []
    var hops: [Int32] = []
    var captures: [Int32] = []
    var privNames: [Int32] = []
    /// Eval code only: its own top-level `var` names, function declarations and Annex B block functions, for the run
    /// time's EvalDeclarationInstantiation checks (sloppy: they go to the caller's variable environment).
    var evalVarNames: [Int32] = []
    var evalFuncNames: [Int32] = []
    var evalAnnexBNames: [Int32] = []
    /// No direct eval and no `with` anywhere: nothing else is filled.
    private(set) var isEmpty = true
    var programKind: ProgramKind = .script

    // Builder state (DynamicScopeBuild.swift).
    var nameIndex: [UInt64: Int32] = [:]
    var curScope: Int32 = -1
    var curFn: Int32 = 0
    var inParams = false
    var pendingRefs: [(node: NodeID, scope: Int32, flags: UInt8)] = []
    var annexB: [(fn: Int32, name: Int32, scope: Int32)] = []
    var siteIndex: [NodeID: Int32] = [:]
    var refIndex: [NodeID: Int32] = [:]

    init(ast: JustAST, atoms: JustParserAtoms) { self.ast = ast; self.atoms = atoms }

    /// Analyze `ast` (writes `FF.hasDirectEval` / `FF.hasWith` and the eval `usesThis` / `usesArguments` /
    /// `usesSuperProperty` propagation into `ast.funcs`).
    static func analyze(ast: JustAST, atoms: JustParserAtoms) -> JustDynamicScopes {
        let d = JustDynamicScopes(ast: ast, atoms: atoms)
        if d.containsDynamicScope() { d.isEmpty = false; d.build(); d.resolve() }
        return d
    }

    /// One linear scan of the node arena: a `with` statement or a direct eval call exists.
    func containsDynamicScope() -> Bool {
        let n = ast.nodes.count
        for i in 1..<max(n, 1) {
            let nd = ast.nodes[i]
            if nd.kind == .withStmt { return true }
            if nd.kind == .call && isDirectEval(nd) { return true }
        }
        return false
    }

    /// `eval(...)`, `(eval)(...)`; not `eval?.()`, `a.eval()`, `(0, eval)()`, tagged templates.
    @inline(__always) func isDirectEval(_ call: ASTNode) -> Bool {
        if call.flags & NF.optional != 0 { return false }
        let c = ast[NodeID(call.a)]
        return c.kind == .identifier && UInt32(bitPattern: c.a) == atoms.eval
    }

    // MARK: Queries

    func site(forCall node: NodeID) -> DynSite? { siteIndex[node].map { sites[Int($0)] } }
    func ref(forNode node: NodeID) -> DynRef? { refIndex[node].map { refs[Int($0)] } }
    func forcedCaptures(_ fn: Int) -> ArraySlice<Int32> {
        let f = funcs[fn]; return captures[Int(f.captureStart) ..< Int(f.captureStart + f.captureCount)]
    }
    func siteItems(_ s: DynSite) -> ArraySlice<DynItem> { items[Int(s.itemStart) ..< Int(s.itemStart + s.itemCount)] }
    func bindingNames(in scope: Int32) -> [Int32] {
        var out: [Int32] = [], b = scopes[Int(scope)].firstBinding
        while b >= 0 { if bindings[Int(b)].name != 0 { out.append(bindings[Int(b)].name) }; b = bindings[Int(b)].next }
        return out
    }
    func lookup(_ name: Int32, in scope: Int32) -> Int32? { nameIndex[Self.key(scope, name)] }
    @inline(__always) static func key(_ scope: Int32, _ name: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: scope)) << 32 | UInt64(UInt32(bitPattern: name))
    }
}
