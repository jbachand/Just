// EarlyErrorsScope.swift — PARSE-10: the validator's state and the declaration rules (redeclaration, var hoisting
// through blocks, Annex B.3.3 block functions, B.3.4 catch parameters, parameters, imports). JSC texts.
//
// Bindings live in one hash table keyed by atom whose value is the newest live entry; entries of the same atom are
// chained (newest first) and every scope also links its own entries, so a scope exit unlinks exactly what it added.
// A `var` is recorded ("var mark") in every scope from its block up to the function scope, so a later lexical
// declaration in any of them sees it; the climb stops at the first scope already marked (all above are marked too),
// which keeps a run of `var x` linear. Raw buffers only, allocated once per compile; no per-node allocation.

/// Entry kinds (`EEEntry.kind`).
nonisolated enum EEK {
    static let letB: UInt8 = 1, constB: UInt8 = 2, classB: UInt8 = 3
    static let funcLex: UInt8 = 4        // function declaration in a block / module top: lexical
    static let funcLexPlain: UInt8 = 5   // ... a plain sloppy `function` (Annex B.3.3: may be declared twice)
    static let funcVar: UInt8 = 6        // function declaration at a function / script top level: var-like
    static let varB: UInt8 = 7           // var mark
    static let param: UInt8 = 8
    static let catchSimple: UInt8 = 9    // `catch (e)`: a `var e` in the body is allowed (B.3.4)
    static let catchPattern: UInt8 = 10
    static let importB: UInt8 = 11
}

/// Binding kinds carried by a pattern work item.
nonisolated enum EEBind {
    static let none: UInt8 = 0, varB: UInt8 = 1, letB: UInt8 = 2, constB: UInt8 = 3, param: UInt8 = 4, catchPattern: UInt8 = 5
}

nonisolated struct EEEntry { var atom: UInt32; var kind: UInt8; var scope: Int32; var nextChain: Int32; var nextScope: Int32 }
nonisolated struct EEScope { var head: Int32; var flags: UInt8 }
/// A function being validated: `flags` (EEF), its name node, its scope index.
nonisolated struct EEFunc { var flags: UInt32; var name: NodeID; var scope: Int32 }

nonisolated enum EES { static let function: UInt8 = 1, strict: UInt8 = 2, moduleTop: UInt8 = 4 }
nonisolated enum EEF {
    static let arrow: UInt32 = 1, method: UInt32 = 2, setter: UInt32 = 4, hasDefault: UInt32 = 8
    static let hasPattern: UInt32 = 16, hasRest: UInt32 = 32, inheritedStrict: UInt32 = 64, ownDirective: UInt32 = 128
    static var nonSimple: UInt32 { hasDefault | hasPattern | hasRest }
}

nonisolated final class JustEarlyValidator {
    unowned let p: JustParser
    let ast: JustAST
    var nodes: UnsafeMutablePointer<ASTNode>
    var lists: UnsafeMutablePointer<NodeID>
    var work = JustPodVec<UInt64>(capacity: 256)
    var scopes = JustPodVec<EEScope>(capacity: 32)
    var funcs = JustPodVec<EEFunc>(capacity: 16)
    var entries = JustPodVec<EEEntry>(capacity: 256)
    var freeEntry: Int32 = -1
    var keys: UnsafeMutablePointer<UInt32>
    var heads: UnsafeMutablePointer<Int32>
    var mask = 255
    var used = 0
    let atomEval: UInt32, atomArguments: UInt32, atomYield: UInt32
    var atomProto: UInt32 = 0
    var units = JustPodVec<UInt16>(capacity: 64)   // regex UTF-16 scratch (non-ASCII bodies only)

    init(_ p: JustParser) {
        self.p = p
        ast = p.ast
        nodes = p.ast.nodes.base
        lists = p.ast.lists.base
        keys = .allocate(capacity: mask + 1)
        keys.initialize(repeating: 0, count: mask + 1)
        heads = .allocate(capacity: mask + 1)
        atomEval = p.atoms.eval; atomArguments = p.atoms.arguments; atomYield = p.atoms.yield_
    }
    deinit { work.free(); scopes.free(); funcs.free(); entries.free(); keys.deallocate(); heads.deallocate(); units.free() }

    // MARK: Hash table (atom → newest entry)

    @inline(__always) func slot(_ atom: UInt32) -> Int {
        var s = Int((atom &* 0x9E37_79B1) >> 7) & mask
        while true {
            let k = keys[s]
            if k == atom { return s }
            if k == 0 {
                keys[s] = atom; heads[s] = -1; used += 1
                if used * 2 > mask { grow(); return slot(atom) }
                return s
            }
            s = (s &+ 1) & mask
        }
    }
    func grow() {
        let ok = keys, oh = heads, n = mask + 1
        mask = mask * 2 + 1
        keys = .allocate(capacity: mask + 1); keys.initialize(repeating: 0, count: mask + 1)
        heads = .allocate(capacity: mask + 1)
        for i in 0..<n where ok[i] != 0 {
            var s = Int((ok[i] &* 0x9E37_79B1) >> 7) & mask
            while keys[s] != 0 { s = (s &+ 1) & mask }
            keys[s] = ok[i]; heads[s] = oh[i]
        }
        ok.deallocate(); oh.deallocate()
    }

    // MARK: Scopes and entries

    @inline(__always) var top: Int32 { Int32(scopes.count - 1) }
    @inline(__always) var topStrict: Bool { scopes[scopes.count - 1].flags & EES.strict != 0 }

    @inline(__always) func pushScope(_ flags: UInt8) { scopes.append(EEScope(head: -1, flags: flags)) }

    func popScope() {
        let s = scopes.count - 1
        var e = scopes[s].head
        while e >= 0 {
            let en = entries[Int(e)]
            let sl = slot(en.atom)
            if heads[sl] == e { heads[sl] = en.nextChain }
            else {
                var q = heads[sl]
                while q >= 0 {
                    let nx = entries[Int(q)].nextChain
                    if nx == e { entries.base[Int(q)].nextChain = en.nextChain; break }
                    q = nx
                }
            }
            entries.base[Int(e)].nextChain = freeEntry
            freeEntry = e
            e = en.nextScope
        }
        scopes.removeLast(1)
    }

    @inline(__always) func add(_ atom: UInt32, _ kind: UInt8, _ scope: Int32) {
        let sl = slot(atom)
        let en = EEEntry(atom: atom, kind: kind, scope: scope, nextChain: heads[sl], nextScope: scopes[Int(scope)].head)
        let i: Int32
        if freeEntry >= 0 { i = freeEntry; freeEntry = entries[Int(i)].nextChain; entries[Int(i)] = en }
        else { i = Int32(entries.count); entries.append(en) }
        heads[sl] = i
        scopes.base[Int(scope)].head = i
    }

    /// The kinds `atom` has in `scope`, as a bit set (1 << kind); 0 = not declared there.
    @inline(__always) func kinds(_ atom: UInt32, in scope: Int32) -> UInt32 {
        let sl = slot(atom)                 // first: slot() may grow the table and free the old `heads`
        var e = heads[sl]
        var r: UInt32 = 0
        while e >= 0 {
            let en = entries[Int(e)]
            if en.scope == scope { r |= 1 << UInt32(en.kind) }
            e = en.nextChain
        }
        return r
    }

    // MARK: Declarations (JSC texts)

    /// let / const / class / import / catch-pattern name `id` in the current scope.
    func declareLexical(_ id: NodeID, _ kind: UInt8, inPattern: Bool, shorthand: Bool) throws(JustParseError) {
        let atom = UInt32(bitPattern: nodes[Int(id)].a)
        if kinds(atom, in: top) != 0 {
            let name = ast.text(id)
            if kind == EEK.importB { throw p.fail("Cannot declare an imported binding name twice: '\(name)'.", at: Int(nodes[Int(id)].start)) }
            if inPattern { throw patternTwice(id, shorthand: shorthand) }
            let what = kind == EEK.constB ? "a const variable" : kind == EEK.classB ? "a class" : "a let variable"
            throw p.fail("Cannot declare \(what) twice: '\(name)'.", at: Int(nodes[Int(id)].start))
        }
        add(atom, kind, top)
    }

    /// `var` name: marks every scope up to the function scope, failing on a lexical binding on the way.
    func declareVar(_ id: NodeID) throws(JustParseError) {
        let atom = UInt32(bitPattern: nodes[Int(id)].a)
        let lexical: UInt32 = 1 << UInt32(EEK.letB) | 1 << UInt32(EEK.constB) | 1 << UInt32(EEK.classB) | 1 << UInt32(EEK.funcLex)
            | 1 << UInt32(EEK.funcLexPlain) | 1 << UInt32(EEK.catchPattern) | 1 << UInt32(EEK.importB)
        var s = top
        while s >= 0 {
            let k = kinds(atom, in: s)
            if k & lexical != 0 {
                throw p.fail("Cannot declare a var variable that shadows a let/const/class variable: '\(ast.text(id))'.",
                             at: Int(nodes[Int(id)].start))
            }
            if k & (1 << UInt32(EEK.varB)) != 0 { return }
            add(atom, EEK.varB, s)
            if scopes[Int(s)].flags & EES.function != 0 { return }
            s -= 1
        }
    }

    /// A function declaration's name: var-like at a function / script top level, lexical in blocks and modules.
    func declareFunction(_ id: NodeID, plain: Bool, async isAsync: Bool = false) throws(JustParseError) {
        let atom = UInt32(bitPattern: nodes[Int(id)].a)
        let sf = scopes[scopes.count - 1].flags
        let k = kinds(atom, in: top)
        if sf & EES.function != 0 && sf & EES.moduleTop == 0 {
            let lexical: UInt32 = 1 << UInt32(EEK.letB) | 1 << UInt32(EEK.constB) | 1 << UInt32(EEK.classB)
            if k & lexical != 0 { throw functionShadows(id, async: isAsync) }
            if k & (1 << UInt32(EEK.funcVar)) == 0 { add(atom, EEK.funcVar, top) }
            return
        }
        let annexB = plain && sf & EES.strict == 0
        if k != 0 && !(annexB && k == 1 << UInt32(EEK.funcLexPlain)) { throw functionShadows(id, async: isAsync) }
        if k == 0 { add(atom, annexB ? EEK.funcLexPlain : EEK.funcLex, top) }
    }

    /// A formal parameter name of the innermost function (duplicates and the retroactive "use strict" rules).
    func declareParam(_ id: NodeID) throws(JustParseError) {
        let f = funcs[funcs.count - 1]
        let n = nodes[Int(id)]
        let atom = UInt32(bitPattern: n.a)
        let own = f.flags & EEF.ownDirective != 0 && f.flags & EEF.inheritedStrict == 0
        if own && f.flags & EEF.nonSimple == 0 && (atom == atomEval || atom == atomArguments) {
            throw p.fail("Invalid parameters or function name in strict mode.", at: Int(n.start))
        }
        if kinds(atom, in: f.scope) & (1 << UInt32(EEK.param)) == 0 { add(atom, EEK.param, f.scope); return }
        let name = ast.text(id)
        let msg: String
        if f.flags & EEF.inheritedStrict != 0 { msg = "Cannot declare a parameter named '\(name)' in strict mode as it has already been declared." }
        else if f.flags & EEF.setter != 0 { msg = "Duplicate parameter '\(name)' not allowed in function with non-simple parameter list." }
        else if f.flags & EEF.hasDefault != 0 { msg = "Duplicate parameter '\(name)' not allowed in function with default parameter values." }
        else if f.flags & EEF.hasPattern != 0 { msg = "Duplicate parameter '\(name)' not allowed in function with destructuring parameters." }
        else if f.flags & EEF.hasRest != 0 { msg = "Duplicate parameter '\(name)' not allowed in function with a rest parameter." }
        else if f.flags & EEF.arrow != 0 { msg = "Duplicate parameter '\(name)' not allowed in an arrow function." }
        else if f.flags & EEF.method != 0 { msg = "Duplicate parameter '\(name)' not allowed in a method." }
        else if own { msg = "Invalid parameters or function name in strict mode." }
        else { return }                                   // sloppy simple list: allowed
        throw p.fail(msg, at: Int(n.start))
    }

    // MARK: Cold error builders

    @inline(never) func functionShadows(_ id: NodeID, async isAsync: Bool) -> JustParseError {
        p.fail("Cannot declare \(isAsync ? "an async function" : "a function") that shadows a let/const/class/function variable '\(ast.text(id))'.",
               at: Int(nodes[Int(id)].start))
    }

    /// JSC reports a duplicate name inside a lexical pattern at the token it was looking at: the identifier itself,
    /// or for a shorthand property (`{a, a}`) the token after it.
    @inline(never) func patternTwice(_ id: NodeID, shorthand: Bool) -> JustParseError {
        let n = nodes[Int(id)]
        let at = Int(shorthand ? n.end : n.start)
        let lx = p.lx
        let e = UInt32(at)
        let saved = lx.save()
        defer { lx.restore(saved) }               // PARSE-13: a body is validated while the parser is still lexing
        lx.restore(JustLexState(pos: at, token: JustToken(type: JT.semicolon, flags: 0, start: e, end: e), prevEnd: e,
                                arenaCount: lx.arena.units.count, tmplCount: lx.tmplCount))
        var what = "identifier '\(ast.text(id))'"
        do throws(JustParseError) { try lx.next(); what = lx.describe(lx.token) } catch {}
        return p.fail("Unexpected \(what). Cannot declare a lexical variable twice: '\(ast.text(id))'.", at: at)
    }
}
