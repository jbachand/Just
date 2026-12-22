// Positions.swift — PARSE-21: source positions for the new-AST compiler (docs/JUST_POSITIONS.md).
//
// The compiler records WHERE in the source an instruction that can throw (call, property access, operator, `throw`,
// identifier reference) or a statement begins. It records it on the `LInsn` (`site`, an index into the function's
// `JustSite` list), the passes (Lower/JustPasses.swift) carry it through borrow / fusion / escape / register form with
// the item it belongs to, and the emit stage turns (word, site) pairs into the sparse table `JustFunctionInfo.positions`
// (layout below, decoded in Runtime/Positions.swift). No instruction of the stream and no op word of the code changes:
// the table is cold data.
//
// What a site stores, per JavaScriptCore (every rule below was checked against `jsc` stack columns):
//   call / new X(..)        the end of the callee (`o.f()` -> just past `f`; a parenthesized callee includes `)`);
//                           `o?.f?.()` the `(`; `new X` (no arguments) and unary / binary operators: the start of
//                           the expression; `in` / `instanceof`: the start of the right operand
//   tagged template         the start of the template
//   member read / write     the `.` (the `?` of `?.`, the `[` of `[` / `?.[`) after the object
//   identifier reference    the END of the identifier (ReferenceError, TDZ, strict assignment to an undeclared name)
//   statement               the start of the statement (its first instruction, when that one is not a site itself)
// Member accesses, calls and `new` also store their expression span [start, end): the text error messages quote
// ("(evaluating 'w.C[b]')", "o.f is not a function. (In 'o.f()', ...)").
//
// Table layout (`JustPosEntry` is 8 bytes, the contract's record, unchanged):
//   [0 ..< nPos)             positions: { op: word, offset: source byte offset }, sorted by word (adjacent entries
//                            with the same offset are dropped)
//   [nPos ..< nPos + 2 * nSpan)  spans, sorted by word: { word, start } then { word, end }
//   last entry, only when nSpan > 0:  { op: nSpan, offset: justPosTrailerMagic }
// Cost per KB of source: see docs/JUST_POSITIONS.md (measured on bench/realworld.js).

import Foundation

nonisolated let justPosTrailerMagic: UInt32 = 0xFFFF_5053     // never a source offset (offsets < 2^31)
nonisolated let justNoSite: Int32 = -1

/// One recorded source position. `kind` 0 = statement start, 1 = a throwing site (wins when fused with a statement
/// start). `spanEnd == 0`: no expression span.
nonisolated struct JustSite: Equatable {
    var pos: UInt32
    var spanStart: UInt32 = 0
    var spanEnd: UInt32 = 0
    var kind: UInt8 = 1
    /// PARSE-24: a second span for the same instruction (an iterator open: JSC quotes the iterable for a
    /// null / undefined value but the for-of head / pattern for a bad `next`, VM/SourceAppender.swift).
    var altStart: UInt32 = 0
    var altEnd: UInt32 = 0
}

/// The better of two sites (a fused instruction keeps one): a throwing site beats a statement start; else the first.
nonisolated func justBetterSite(_ a: Int32, _ b: Int32, _ sites: [JustSite]) -> Int32 {
    if a < 0 { return b }
    if b < 0 { return a }
    return sites[Int(b)].kind > sites[Int(a)].kind ? b : a
}

/// Build `JustFunctionInfo.positions` from (word, site) pairs in word order. nil when nothing was recorded.
nonisolated func justBuildPositionTable(_ at: [(word: Int32, site: Int32)], _ sites: [JustSite])
    -> (table: UnsafeMutablePointer<JustPosEntry>?, count: Int32) {
    var pos: [JustPosEntry] = [], spans: [JustPosEntry] = []
    for (w, s) in at where s >= 0 {
        let site = sites[Int(s)]
        if pos.last?.offset != site.pos { pos.append(JustPosEntry(op: UInt32(w), offset: site.pos)) }
        if site.spanEnd > site.spanStart {
            spans.append(JustPosEntry(op: UInt32(w), offset: site.spanStart))
            spans.append(JustPosEntry(op: UInt32(w), offset: site.spanEnd))
            if site.altEnd > site.altStart {                       // same word again: the alternate span
                spans.append(JustPosEntry(op: UInt32(w), offset: site.altStart))
                spans.append(JustPosEntry(op: UInt32(w), offset: site.altEnd))
            }
        }
    }
    if !spans.isEmpty { spans.append(JustPosEntry(op: UInt32(spans.count / 2), offset: justPosTrailerMagic)) }
    let n = pos.count + spans.count
    guard n > 0 else { return (nil, 0) }
    let p = UnsafeMutablePointer<JustPosEntry>.allocate(capacity: n)
    for (i, e) in (pos + spans).enumerated() { (p + i).initialize(to: e) }
    return (p, Int32(n))
}

/// Per-function recording state (one `EFn.pos`).
nonisolated struct EPos {
    var sites: [JustSite] = []
    var siteNode: NodeID = 0      // the expression whose own operation is being emitted
    var stmtPending: NodeID = 0   // a statement entered whose first instruction has not been emitted
    var curStmt: NodeID = 0       // the innermost statement entered (a `throw` takes its site from it)
    var last: Int32 = -1
    /// PARSE-24: the site the next throwing instruction takes instead of its node's (iterator opens).
    var forced: JustSite? = nil
    /// PARSE-24 pattern context: the initializer whose value the next array pattern destructures (0 = none), the
    /// outermost array pattern of the current nesting (0 = none), the for-of head range (end 0 = none).
    var patInit: NodeID = 0
    var patOuter: NodeID = 0
    var forHeadStart: UInt32 = 0
    var forHeadEnd: UInt32 = 0
    /// The member / tagged-template chain of the `new` callee being emitted and that `new`'s start.
    var newChain: [NodeID] = []
    /// The innermost array pattern being bound (a member target in it quotes it).
    var patCur: NodeID = 0
    var newStart: UInt32 = 0
}

nonisolated extension JustEmitter {
    /// Hook for `expr` / `branch`: make `id` the node whose operation is emitted; returns the previous one.
    @inline(__always) func siteEnter(_ id: NodeID) -> NodeID { let s = fn.pos.siteNode; fn.pos.siteNode = id; return s }
    /// Hook for `stmt`.
    @inline(__always) func siteStatement(_ id: NodeID) { fn.pos.stmtPending = id; fn.pos.curStmt = id }

    /// Hook for `emit`: give `l` its site.
    func attachSite(_ l: inout LInsn) {
        if l.site >= 0 { return }
        if let f = fn.pos.forced, !justOpCannotThrow(l.op) {
            l.site = addSite(f); fn.pos.forced = nil; fn.pos.stmtPending = 0; return
        }
        if !justOpCannotThrow(l.op) {
            if l.op == .throw_, fn.pos.curStmt != 0 { l.site = addSite(statementSite(fn.pos.curStmt, kind: 1)); fn.pos.stmtPending = 0; return }
            if fn.pos.siteNode != 0, let s = throwingSite(fn.pos.siteNode, l.op) { l.site = addSite(s); fn.pos.stmtPending = 0; return }
        }
        if fn.pos.stmtPending != 0 { l.site = addSite(statementSite(fn.pos.stmtPending, kind: 0)); fn.pos.stmtPending = 0 }
    }

    private func addSite(_ s: JustSite) -> Int32 {
        if fn.pos.last >= 0, fn.pos.sites[Int(fn.pos.last)] == s { return fn.pos.last }
        fn.pos.sites.append(s); fn.pos.last = Int32(fn.pos.sites.count - 1)
        return fn.pos.last
    }
    private func statementSite(_ id: NodeID, kind: UInt8) -> JustSite { JustSite(pos: node(id).start, kind: kind) }
    func span(_ id: NodeID) -> (UInt32, UInt32) { let n = node(id); return (n.start, n.end) }

    /// JSC emits expression info for these when it evaluates them: the last info before an iterator open is theirs.
    func justEmitsExprInfo(_ id: NodeID) -> Bool {
        switch kind(id) {
        case .identifier, .member, .index, .call, .newExpr, .taggedTemplate, .superCall: return true
        default: return false
        }
    }

    /// The site of an iterator open over the value of `source` (0 = none) for pattern / head `fallback` span:
    /// primary = the source's span when JSC records one, else the fallback; alternate = the fallback.
    func iteratorOpenSite(source: NodeID, fallback: (UInt32, UInt32)) -> JustSite {
        let p = source != 0 && justEmitsExprInfo(source) ? span(source) : fallback
        return JustSite(pos: p.0, spanStart: p.0, spanEnd: p.1, altStart: fallback.0, altEnd: fallback.1)
    }

    /// The site of operation `op` emitted while `id` is the node being emitted (nil: no site for this combination).
    func throwingSite(_ id: NodeID, _ op: JOp) -> JustSite? {
        let n = node(id)
        switch n.kind {
        case .call, .newExpr, .taggedTemplate, .superCall:
            let isCall = op == .call || op == .callMethod || op == .callCtor || op == .callMethodJ
            let (s, e) = span(id)
            if n.kind == .call, op == .getField2 || op == .getByVal2 || op == .getField || op == .getByVal {   // the method fetch of `o.f()`
                let callee = NodeID(n.a)
                if node(callee).kind == .member || node(callee).kind == .index {
                    let (cs, ce) = span(callee)
                    return JustSite(pos: memberDivot(callee), spanStart: cs, spanEnd: ce)
                }
            }
            switch n.kind {
            case .call: return JustSite(pos: callDivot(NodeID(n.a), optional: n.flags & NF.optional != 0), spanStart: s, spanEnd: e)
            case .newExpr:
                return JustSite(pos: n.flags & NF.hasArgs != 0 ? calleeEnd(NodeID(n.a)) : s, spanStart: s, spanEnd: e)
            case .taggedTemplate:
                let s2 = fn.pos.newChain.contains(id) ? fn.pos.newStart : s      // PARSE-24: `new x`t``
                return JustSite(pos: node(NodeID(n.b)).start, spanStart: s2, spanEnd: e)
            default: return JustSite(pos: s, spanStart: s, spanEnd: e)
            }
        case .member, .index:
            let (s, e) = span(id)
            let s2 = fn.pos.newChain.contains(id) ? fn.pos.newStart : s      // PARSE-24: `new o.a.b`
            return JustSite(pos: memberDivot(id), spanStart: s2, spanEnd: e)
        case .identifier:
            return JustSite(pos: n.end)
        case .yieldExpr where op == .yieldStarInit:   // PARSE-24: the operand if it records one, else 'yield* null'
            return iteratorOpenSite(source: NodeID(n.a), fallback: span(id))
        case .assign, .update:
            let t = NodeID(n.a), tn = node(t)
            switch tn.kind {
            case .identifier: return JustSite(pos: tn.end)
            case .member, .index:
                // PARSE-24: a plain `=` store quotes the whole assignment ("(evaluating 'o.x = 1')"), reads the target.
                let isPut = op == .putField || op == .putFieldB || op == .putByVal
                if n.kind == .assign, isPut, AssignOp(rawValue: n.op) == .assign {
                    let (s, e) = span(id)
                    return JustSite(pos: memberDivot(t), spanStart: s, spanEnd: e)
                }
                if isPut || op == .getField || op == .getField2 || op == .getFieldB || op == .getByVal || op == .getByVal2 {
                    let (s, e) = span(t)
                    return JustSite(pos: memberDivot(t), spanStart: s, spanEnd: e)
                }
                return JustSite(pos: tn.start)
            default: return JustSite(pos: n.start)
            }
        case .binary:
            if BinOp(rawValue: n.op) == .instanceof || BinOp(rawValue: n.op) == .in {
                let (s, e) = span(id)                                   // PARSE-24: the appender quotes the operation
                return JustSite(pos: node(NodeID(n.b)).start, spanStart: s, spanEnd: e)
            }
            return JustSite(pos: n.start)
        case .unary:
            if UnOp(rawValue: n.op) == .typeof, node(NodeID(n.a)).kind == .identifier {   // PARSE-24: a TDZ read
                return JustSite(pos: node(NodeID(n.a)).end)
            }
            if UnOp(rawValue: n.op) == .delete, node(NodeID(n.a)).kind == .member || node(NodeID(n.a)).kind == .index {
                let (s, e) = span(id)
                return JustSite(pos: memberDivot(NodeID(n.a)), spanStart: s, spanEnd: e)
            }
            return JustSite(pos: n.start)
        default:
            return JustSite(pos: n.start)
        }
    }

    // MARK: Source scanning (cold: at most a few bytes past a node's end)

    private var src: UnsafeBufferPointer<UInt8> { ast.source }

    /// Skip whitespace, comments and any of `also` from `i`.
    private func skipTrivia(_ from: Int, also: UInt8 = 0) -> Int {
        var i = from
        let n = src.count
        while i < n {
            let c = src[i]
            if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C || (also != 0 && c == also) { i += 1 }
            else if c == 0x2F, i + 1 < n, src[i + 1] == 0x2A {            // /* ... */
                i += 2
                while i + 1 < n, !(src[i] == 0x2A && src[i + 1] == 0x2F) { i += 1 }
                i = min(i + 2, n)
            } else if c == 0x2F, i + 1 < n, src[i + 1] == 0x2F {           // // ... end of line
                while i < n, src[i] != 0x0A, src[i] != 0x0D { i += 1 }
            } else if c == 0xC2, i + 1 < n, src[i + 1] == 0xA0 { i += 2 }   // NBSP
            else { break }
        }
        return i
    }

    /// End of a callee as JSC measures it: a parenthesized callee includes its `)`.
    func calleeEnd(_ callee: NodeID) -> UInt32 {
        let cn = node(callee)
        guard cn.flags & NF.parenthesized != 0 else { return cn.end }
        var end = Int(cn.end)
        var i = skipTrivia(end)
        while i < src.count, src[i] == 0x29 { end = i + 1; i = skipTrivia(end) }
        return UInt32(end)
    }

    /// PARSE-24: the end of `id` with its own closing parentheses (one per `(` right before its start).
    func parenthesizedEnd(_ id: NodeID) -> UInt32 {
        let n = node(id)
        guard n.flags & NF.parenthesized != 0 else { return n.end }
        var opens = 0, i = Int(n.start) - 1
        while i >= 0 {
            let c = src[i]
            if c == 0x28 { opens += 1 } else if !(c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) { break }
            i -= 1
        }
        var end = Int(n.end)
        while opens > 0 {
            let j = skipTrivia(end)
            guard j < src.count, src[j] == 0x29 else { break }
            end = j + 1; opens -= 1
        }
        return UInt32(end)
    }

    /// The call's position: the end of the callee, or the `(` of an optional call.
    func callDivot(_ callee: NodeID, optional: Bool) -> UInt32 {
        let end = calleeEnd(callee)
        guard optional else { return end }
        var i = Int(end)
        while i < src.count, src[i] != 0x28 { i += 1 }
        return UInt32(i)
    }

    /// The `.` / `?.` / `[` of a member access (after the object and its closing parentheses).
    func memberDivot(_ m: NodeID) -> UInt32 {
        let mn = node(m)
        let obj = node(NodeID(mn.a))
        var i = skipTrivia(Int(obj.end), also: obj.flags & NF.parenthesized != 0 ? 0x29 : 0)
        guard i < src.count else { return mn.start }
        let c = src[i]
        if c == 0x2E || c == 0x5B { return UInt32(i) }                    // `.` `[`
        if c == 0x3F, i + 2 < src.count, src[i + 1] == 0x2E {            // `?.`: the `?`, but `?.[` is the `[`
            i += 2
            let j = skipTrivia(i)
            return j < src.count && src[j] == 0x5B ? UInt32(j) : UInt32(i - 2)
        }
        return mn.start
    }
}
