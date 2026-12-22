// JustScope.swift
// Just compiler: the scope model (docs/JUST_ENGINE.md §5, §13 W1-02/W1-03).
//
// The logic is QuickJS's scope model as JeffJS's resolve passes implement it
// (args, locals, closure variables that are either a parent's local/argument or
// a parent's own closure variable, TDZ for lexical bindings, `close_loc` when a
// captured lexical's scope ends), re-expressed over the AST. Captures are exact:
// the compiler runs its walk twice (JustCompiler, pass 1 records which binding a
// nested function captures and which lexical read needs a TDZ check; pass 2
// emits with that knowledge), so no name-based over-approximation is needed.
//
// All of this is compile-time, host-side Swift (classes are allowed here, §14).

import Foundation

nonisolated final class JBinding {
    enum Kind { case `var`, `let`, `const`, function, param, hidden }
    let name: String
    let kind: Kind
    let isArg: Bool
    let slot: Int32
    unowned let fn: JFn
    let key: Int                  // (scope ordinal << 16) | index: the pass-1 / pass-2 identity
    var captured = false
    var needsTDZ = false
    var initialized: Bool
    var inSwitch = false
    var isLexical: Bool { kind == .let || kind == .const }

    init(name: String, kind: Kind, isArg: Bool, slot: Int32, fn: JFn, key: Int) {
        self.name = name; self.kind = kind; self.isArg = isArg; self.slot = slot; self.fn = fn; self.key = key
        initialized = !(kind == .let || kind == .const)
    }
}

nonisolated final class JScope {
    let ordinal: Int
    let parent: JScope?           // within the same function; nil at the function scope
    unowned let fn: JFn
    let isSwitch: Bool
    var map: [String: JBinding] = [:]
    var list: [JBinding] = []

    init(ordinal: Int, parent: JScope?, fn: JFn, isSwitch: Bool) {
        self.ordinal = ordinal; self.parent = parent; self.fn = fn; self.isSwitch = isSwitch
    }
}

/// What a name resolves to in the function being compiled.
nonisolated enum JRef {
    case local(JBinding)
    case arg(JBinding)
    case closure(Int32, JBinding)    // index into the function's closure variables
    case global(String)
}

/// A statement a `break` / `continue` can leave.
nonisolated struct JBreakable {
    var labels: [String]
    var breakLabel: Int
    var continueLabel: Int?          // loops only
    var outerScope: JScope?          // the scope current before the statement (break closes everything above it)
    var loopScope: JScope?           // continue closes everything above this one (the for-scope stays: its close is at the continue label)
    var isLoop: Bool
    var iterSlot: Int32? = nil       // CORE-19: a for-of loop's hidden record locals (closed when a jump leaves it)
}

/// CORE-15: a `finally` being compiled (V8/JSC's completion-type dispatch, no gosub): every way out of the
/// try/catch sets `ct` (0 normal, 1 throw, 2 return, 3+ a break/continue target in `jumps`) and, for a throw or
/// return, `cv`; the finally body is compiled once, then dispatches on `ct`.
nonisolated final class JFinally {
    let ct: Int32
    let cv: Int32
    let entry: Int                   // label of the finally body
    let scope: JScope?               // the scope current at the try statement
    let breakableDepth: Int          // fn.breakables.count at the try: break/continue to an index below it crosses this finally
    var jumps: [(code: Int32, label: Int, breakable: Int, closeAbove: JScope?)] = []
    var hasReturn = false
    let depth: Int                   // CORE-20: operand depth at the try (a return from deeper drops down to it first)
    init(ct: Int32, cv: Int32, entry: Int, scope: JScope?, breakableDepth: Int, depth: Int = 0) {
        self.ct = ct; self.cv = cv; self.entry = entry; self.scope = scope; self.breakableDepth = breakableDepth
        self.depth = depth
    }
}

/// One function being compiled.
nonisolated final class JFn {
    let ordinal: Int
    let parent: JFn?
    let parentScope: JScope?
    let isArrow: Bool
    let isGlobal: Bool
    var isStrict: Bool
    let selfName: String?
    var name: String

    var insns: [LInsn] = []
    var argCount: Int32 = 0
    var nLocals: Int32 = 0
    var icCount: Int32 = 0
    var children: [UnsafeMutablePointer<JustCode>?] = []
    var closureVars: [JustClosureVar] = []
    var cvIndex: [ObjectIdentifier: Int32] = [:]
    var scope: JScope? = nil
    var labelPC: [Int] = []
    var labelDepth: [Int?] = []
    var depth = 0
    var maxDepth = 0
    var reachable = true
    var breakables: [JBreakable] = []
    var thisBinding: JBinding? = nil
    var bindings: [JBinding] = []
    var completion: Int32 = -1       // global code: the completion-value local
    var finallies: [JFinally] = []   // CORE-15: the try/finally statements being compiled, innermost last
    var regionSeq: Int32 = 0         // CORE-15: try region ids
    var isGenerator = false          // CORE-20: `function*` (prologue `initialYield`; yield / yield*)
    var isAsync = false              // CORE-20: async function / arrow (prologue `asyncStart`; await)
    var promiseLoc: Int32 = -1       // CORE-20: async: the local holding the result promise

    init(ordinal: Int, parent: JFn?, parentScope: JScope?, isArrow: Bool, isGlobal: Bool, isStrict: Bool, selfName: String?, name: String) {
        self.ordinal = ordinal; self.parent = parent; self.parentScope = parentScope; self.isArrow = isArrow
        self.isGlobal = isGlobal; self.isStrict = isStrict; self.selfName = selfName; self.name = name
    }

    func newLocal() -> Int32 { defer { nLocals += 1 }; return nLocals }
}

// The cold per-function record is JustFunctionInfo (Runtime/Code.swift, JUST_PORT.md §2.10), embedded in JustCode.
