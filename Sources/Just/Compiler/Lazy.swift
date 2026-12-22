// Lazy.swift — PARSE-13: lazy compile, the V8 model (D69; docs/JUST_PARSER.md §11). The compiler half of the preparser:
//   * the records `Parser/Preparse.swift` leaves in `JustAST.lazy` for a function whose body it dropped (free names in
//     first-reference order, the deferred early error, the context the body is re-parsed in),
//   * PARSE-11's use of a record in place of the body (`analyzeLazyFunction`: the same captures, flags and visit
//     order an eager walk would have produced) and the "analyze one body on its own" mode that makes the records,
//   * the first-call side: `JustLazy.payload` (what the emitter keeps with the function's stub) and
//     `JustLazy.compile` (re-lex and parse that one function, analyze it with its closure variables seeded).
//
// Logic from JeffJS `recordLazySeed` / `lazyStubOrEager` / `compileLazy` / `reparseLazyFunction` (Parser 4578–4665,
// Compiler 5307–6025), none of its bytecode scanning (`lazyScan`): the free names come from the same scope analysis the
// eager compile runs (PARSE-11), so a lazy function's closure variables equal the eager ones by construction.

import Foundation

/// A free name of a preparsed body: an identifier reference that resolves to no binding inside the function, packed
/// `atom | write << 32` (first occurrence order, one entry per name; `write` = some reference assigns it).
typealias JustLazyFree = UInt64

/// What the preparser keeps of one dropped body (`ASTFunc.lazy` indexes `JustLazyTable.records`).
nonisolated struct JustLazyRecord {
    var funcIndex: Int32 = 0       // the ASTFunc this record belongs to
    var paramsStart: UInt32 = 0    // offset of the `(` of the parameter list: where a re-parse starts
    var pc: UInt32 = 0             // PC context bits the function was parsed with (before async / generator are added)
    var ff: UInt32 = 0             // FF bits `parseFunctionTail` was given (async, generator, method, getter, named …)
    var outerStrict = false        // the enclosing code was strict (the body's own directive is in ASTFunc.flags)
    var freeStart: Int32 = 0       // `JustLazyTable.free[freeStart ..< freeStart + freeCount]`
    var freeCount: Int32 = 0
    var errorIndex: Int32 = -1     // deferred early error (`JustLazyTable.errors`), -1 = none
    var orderCount: Int32 = 0      // functions (and class-field regions) inside the body: scope `order` numbers consumed
    var nodeCount: Int32 = 0       // AST nodes the body had (statistics)
}

/// The records of one AST (`JustAST.lazy`). Truncated in step with the AST when an enclosing function is dropped.
nonisolated final class JustLazyTable {
    var records = JustPodVec<JustLazyRecord>(capacity: 16)
    var free = JustPodVec<JustLazyFree>(capacity: 64)
    /// Early errors found in dropped bodies, reported when the program-level validation walk reaches the function
    /// (so the first error in source order wins, and a later syntax error still wins over all of them, as eager).
    var errors: [JustParseError] = []
    init() {}
    deinit { records.free(); free.free() }
    var bytes: Int { records.bytes + free.bytes }
}

/// A closure variable of a lazily compiled function as the enclosing function's analysis resolved it: the name and the
/// binding kind that decides TDZ checks and assignment rules at the use site (`BK`; parameters and catch parameters
/// become `let` when a closure access must check them, else `var`).
nonisolated struct JustLazySeed {
    var name: JustAtom
    var kind: UInt8
    var flags: UInt16 = BF.initialized
}

/// What the emitter keeps with a lazy function's stub (`JustFunctionInfo.lazy` points at one, retained). Everything
/// the first call needs, copied out of the AST so the AST can be freed after the compile.
nonisolated final class JustLazyPayload {
    let source: UnsafeBufferPointer<UInt8>
    let options: JustCompileOptions
    let record: JustLazyRecord
    let kind: UInt8, syntax: UInt8
    let flags: UInt32                      // ASTFunc.flags of the stub (FF.lazy set)
    let length: UInt16
    let srcStart: UInt32, srcEnd: UInt32
    let nameAtom: JustAtom, nameStart: UInt32, nameEnd: UInt32     // atom 0 = anonymous
    /// The function's closure variables in closure-variable index order (`JustScopes.lazySeeds`).
    let seeds: [JustLazySeed]
    init(source: UnsafeBufferPointer<UInt8>, options: JustCompileOptions, record: JustLazyRecord, kind: UInt8,
         syntax: UInt8, flags: UInt32, length: UInt16, srcStart: UInt32, srcEnd: UInt32, nameAtom: JustAtom,
         nameStart: UInt32, nameEnd: UInt32, seeds: [JustLazySeed]) {
        self.source = source; self.options = options; self.record = record; self.kind = kind; self.syntax = syntax
        self.flags = flags; self.length = length; self.srcStart = srcStart; self.srcEnd = srcEnd
        self.nameAtom = nameAtom; self.nameStart = nameStart; self.nameEnd = nameEnd; self.seeds = seeds
    }
}

/// The result of compiling one lazy function: a one-statement AST (`funcs[1]` is the function) and its analysis. The
/// emitter compiles `funcs[1]` exactly like an eager nested function; closure variable `i` of it is closure variable
/// `i` of the stub (`JustScopes.cvs`, same order and names, which `LazyCompileTests` checks).
nonisolated struct JustLazyUnit {
    let ast: JustAST
    let scopes: JustScopes
    var funcIndex: Int32 { 1 }
}

nonisolated enum JustLazy {
    /// Called by the emitter for an `ASTFunc` with `FF.lazy` after the enclosing code was analyzed.
    static func payload(ast: JustAST, scopes: JustScopes, funcIndex fi: Int32, options: JustCompileOptions) -> JustLazyPayload {
        let f = ast.funcs[Int(fi)]
        let rec = ast.lazy!.records[Int(f.lazy)]
        var nameAtom: JustAtom = 0, ns: UInt32 = 0, ne: UInt32 = 0
        if f.name != 0 { let n = ast[f.name]; nameAtom = JustAtom(bitPattern: n.a); ns = n.start; ne = n.end }
        return JustLazyPayload(source: ast.source, options: options, record: rec, kind: f.kind, syntax: f.syntax,
                               flags: f.flags, length: f.length, srcStart: f.srcStart, srcEnd: f.srcEnd,
                               nameAtom: nameAtom, nameStart: ns, nameEnd: ne, seeds: scopes.lazySeeds(of: fi))
    }

    /// First call: re-lex and parse the function's text and analyze it. `atoms` must intern into the same heap as the
    /// compile that made the payload (a fresh `JustParserAtoms` over the same sink is fine). No early errors are
    /// reported here: the text was validated when its script loaded.
    static func compile(_ p: JustLazyPayload, atoms: JustParserAtoms) throws(JustParseError) -> JustLazyUnit {
        let ast = try JustParser.parseLazyFunction(p, atoms: atoms)
        let dyn = JustDynamicScopes(ast: ast, atoms: atoms)          // no eval / with anywhere in a lazy unit
        let scopes = JustScopes.analyze(ast, atoms: atoms, dyn: dyn, seeds: p.seeds)
        return JustLazyUnit(ast: ast, scopes: scopes)
    }
}

// MARK: - PARSE-11 side

nonisolated extension JustScopes {

    // MARK: Using a record (the outer analysis)

    /// A preparsed function: no body to walk. The names it captures from the enclosing code, in the order the body would
    /// have referenced them, produce the same closure variables, `captured` / `assigned` / `referenced` flags and
    /// `order` numbers the eager walk of the body produces.
    func analyzeLazyFunction(_ node: NodeID, _ fi: Int32, _ f: ASTFunc) {
        let t = ast.lazy!
        let rec = t.records[Int(f.lazy)]
        let savedF = cf, savedS = cs
        let r = newFn(funcIndex: fi, node: node, arrow: false)
        cf = r
        if f.flags & FF.strict != 0 { fns[Int(r)].flags |= SFF.strict }
        order += rec.orderCount
        var i = rec.freeStart
        let end = rec.freeStart + rec.freeCount
        while i < end {
            let e = t.free[Int(i)]
            applyFree(JustAtom(truncatingIfNeeded: e), write: e >> 32 != 0)
            i += 1
        }
        ast.funcs[Int(fi)].scope = r
        cf = savedF; cs = savedS
    }

    /// One free name of the current (preparsed) function: what `resolve` does to the binding for an access from a
    /// nested function. Inside an "analyze one body" run an unresolved name is itself free in the enclosing body.
    private func applyFree(_ a: JustAtom, write: Bool) {
        let b = visible(a)
        if b < 0 { if recordFree { noteFree(a, write: write) }; return }
        let r = bindings[Int(b)]
        var fl = r.flags | BF.referenced
        if write { fl |= BF.assigned }
        if r.flags & BF.global == 0 { _ = capture(b, into: cf) }
        bindings[Int(b)].flags = fl | (bindings[Int(b)].flags & BF.captured)
    }

    /// The closure variables of function `fi` as seeds, in closure-variable order (the emitter keeps them with the stub).
    func lazySeeds(of fi: Int32) -> [JustLazySeed] {
        let f = fns[Int(fi)]
        var out: [JustLazySeed] = []
        out.reserveCapacity(Int(f.cvCount))
        for i in 0..<f.cvCount {
            let cv = cvs[Int(f.cvStart + i)]
            let r = bindings[Int(cv.binding)]
            var kind = r.kind
            switch r.kind {
            case BK.param: kind = fns[Int(scopes[Int(r.scope)].fn)].flags & SFF.paramScope != 0 ? BK.let : BK.var
            case BK.catchParam: kind = r.flags & BF.fromPattern != 0 ? BK.let : BK.var
            default: break
            }
            out.append(JustLazySeed(name: r.name, kind: kind))
        }
        return out
    }

    /// Declare the seeds in the program scope (a lazy unit's root is a function-body program).
    func declareLazySeeds(_ s: Int32) {
        for sd in lazySeeds where sd.name != 0 { declare(sd.name, sd.kind, in: s, decl: 0, flags: sd.flags) }
    }

    // MARK: Analyzing one body on its own (the preparser's record maker)

    /// Record a name that resolved to nothing.
    func noteFree(_ a: JustAtom, write: Bool) {
        if lazyFreeKeys == nil {
            lazyFreeMask = 255
            lazyFreeKeys = .allocate(capacity: (lazyFreeMask + 1) * 2)
            lazyFreeKeys!.initialize(repeating: 0, count: (lazyFreeMask + 1) * 2)
        }
        let keys = lazyFreeKeys!
        var i = Int(truncatingIfNeeded: a &* 0x9E37_79B1) & lazyFreeMask
        // Slots hold atom (atoms are never 0 here) in `keys[i]`; the entry index lives in the parallel half.
        while true {
            let k = keys[i]
            if k == a {
                if write { lazyFree[Int(keys[lazyFreeMask + 1 + i])] |= 1 << 32 }
                return
            }
            if k == 0 { break }
            i = (i &+ 1) & lazyFreeMask
        }
        if (lazyFree.count + 1) * 2 > lazyFreeMask { growFreeKeys(); i = freeSlot(a) }
        keys[i] = a
        lazyFreeKeys![lazyFreeMask + 1 + i] = UInt32(lazyFree.count)
        lazyFree.append(UInt64(a) | (write ? 1 << 32 : 0))
    }
    private func freeSlot(_ a: JustAtom) -> Int {
        var i = Int(truncatingIfNeeded: a &* 0x9E37_79B1) & lazyFreeMask
        while lazyFreeKeys![i] != 0 { i = (i &+ 1) & lazyFreeMask }
        return i
    }
    private func growFreeKeys() {
        let old = lazyFreeKeys!, n = lazyFreeMask + 1
        lazyFreeMask = lazyFreeMask * 2 + 1
        let nk = UnsafeMutablePointer<UInt32>.allocate(capacity: (lazyFreeMask + 1) * 2)
        nk.initialize(repeating: 0, count: (lazyFreeMask + 1) * 2)
        lazyFreeKeys = nk
        for j in 0..<n where old[j] != 0 {
            let i = freeSlot(old[j])
            nk[i] = old[j]; nk[lazyFreeMask + 1 + i] = old[n + j]
        }
        old.deallocate()
    }

    /// Analyze function `node` (record index `fi`, whose body nodes start at `firstNode`) as if nothing enclosed it:
    /// afterwards `lazyFree` holds its free names and the return value is the number of `order` numbers its inner
    /// functions consumed. The analyzer is reused for every function of a parse: `res`, the function table and the
    /// scope / binding vectors are grown with the AST and emptied after each run.
    func analyzeStandalone(_ node: NodeID, funcIndex fi: Int32, firstNode: Int) -> Int32 {
        let nn = ast.nodes.count
        if nn > nodeCount {
            let cap = max(nn, nodeCount * 2)
            res.deallocate()
            res = .allocate(capacity: cap)
            res.initialize(repeating: 0, count: cap)
            nodeCount = cap
        }
        while fns.count < ast.funcs.count { fns.append(JustFnScope()) }
        lazyFree.truncate(to: 0)
        if let k = lazyFreeKeys { memset(k, 0, (lazyFreeMask + 1) * 8) }
        recordFree = true
        cf = -1; cs = -1; order = 0
        analyzeFunction(node)
        recordFree = false
        let consumed = order - 1
        // Empty the analyzer for the next function.
        memset(res + firstNode, 0, (nn - firstNode) * 4)
        scopes.truncate(to: 0); bindings.truncate(to: 0); cvs.truncate(to: 0)
        cvLocal.truncate(to: 0); capLast.truncate(to: 0)
        if cvUsed > 0 { memset(cvKeys, 0, (cvMask + 1) * 8); memset(cvVals, 0, (cvMask + 1) * 4); cvUsed = 0 }
        fns.truncate(to: ast.funcs.count)
        var i = Int(fi)
        while i < fns.count { fns[i] = JustFnScope(); i += 1 }
        order = 0
        if lazyFreeMask > 4095 { lazyFreeKeys?.deallocate(); lazyFreeKeys = nil }
        return consumed
    }
}
