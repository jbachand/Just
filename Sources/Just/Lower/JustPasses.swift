// JustPasses.swift
// Just (docs/JUST.md §2–§3e): the passes that turn the compiler's stack
// instructions into the code the VM runs. Moved from the prototype's lowering
// (Sources/JeffJS/Just/JustLower.swift, everything after its JeffJS-bytecode
// decode, W1-01/W1-02), unchanged in what they decide:
//
//   1. the borrow pass (Rust's borrow checker, applied to pushes): a value pushed
//      from a local, an argument or `this` whose only consumer does not keep it
//      is pushed *borrowed* — no dup, no free — when the slot provably still holds
//      it at the consumer (no write in between, not captured, no block boundary);
//   2. fusion: a local's property read as one op; object-literal templates (V8
//      boilerplates); escape analysis + scalar replacement; statement shapes
//      (`d = a op b [|0]`, `i++; i < K`, compare-and-branch, accumulator call
//      destinations, …);
//   3. register form (Lua 5 / V8 Ignition): `rbin` / `rcmpBr` reading operands
//      where they live, temps as extra frame slots;
//   4. emit: absolute words, jump offsets, inline-cache index per site.
//
// Input: `JustFnIR`, the instruction stream Compiler/JustEmit.swift produced for
// one function. An instruction's `pc` is its position in the stream (a label
// is a pc); `targetPC` is the pc a jump goes to.

import Foundation

nonisolated enum JustCompileError: Error, CustomStringConvertible {
    case unsupported(String)
    case syntax(String)
    var description: String {
        switch self {
        case .unsupported(let s): return "unsupported \(s)"
        case .syntax(let s): return "SyntaxError: \(s)"
        }
    }
}

/// An instruction's operands, inline (no array per instruction). The most any op has is 9 (arithLC2L).
nonisolated struct JustLOps {
    var w: (Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var count: Int32 = 0
    @inline(__always) init() {}
    @inline(__always) init(_ a: Int32) { w.0 = a; count = 1 }
    @inline(__always) init(_ a: Int32, _ b: Int32) { w.0 = a; w.1 = b; count = 2 }
    @inline(__always) init(_ a: Int32, _ b: Int32, _ c: Int32) { w.0 = a; w.1 = b; w.2 = c; count = 3 }
    @inline(__always) init(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) { w.0 = a; w.1 = b; w.2 = c; w.3 = d; count = 4 }
    @inline(__always) init(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, _ e: Int32) { w.0 = a; w.1 = b; w.2 = c; w.3 = d; w.4 = e; count = 5 }
    @inline(__always) subscript(i: Int) -> Int32 {
        get { withUnsafeBytes(of: w) { $0.load(fromByteOffset: i &* 4, as: Int32.self) } }
        set { withUnsafeMutableBytes(of: &w) { $0.storeBytes(of: newValue, toByteOffset: i &* 4, as: Int32.self) } }
    }
    @inline(__always) mutating func append(_ x: Int32) {
        precondition(count < 10, "JustLOps: more than 10 operands")
        self[Int(count)] = x; count += 1
    }
    @inline(__always) mutating func append(_ o: JustLOps) { for k in 0..<Int(o.count) { append(o[k]) } }
}

/// One stack instruction as the compiler emits it, with what the borrow pass needs to know.
nonisolated struct LInsn {
    var op: JOp
    var operands = JustLOps()
    var targetPC: Int = -1          // pc of the jump target
    var targetOperand: Int = -1     // which operand holds it
    var pops: Int = 0
    var pushes: Int = 0
    var originKind: Int = 0         // 1 local, 2 argument, 3 this: a borrowable push
    var originIndex: Int = 0
    var writeKind: Int = 0          // 1 local, 2 argument
    var writeIndex: Int = 0
    var tolerant: UInt32 = 0        // popped operands (bit k = k-th from the bottom) the op can take borrowed
    var pc: Int = -1                // its position in the stream (a label); every instruction has one
    var passThrough: Bool = false   // the bottom popped operand is pushed back unchanged
    var endsBlock: Bool = false     // unconditional transfer
    var site: Int32 = -1            // PARSE-21: index into JustFnIR.sites (source position), -1 none
    init(op: JOp, operands: JustLOps = JustLOps(), pops: Int = 0, pushes: Int = 0) {
        self.op = op; self.operands = operands; self.pops = pops; self.pushes = pushes
    }
}

/// One function, ready for the passes.
nonisolated struct JustFnIR {
    var insns: [LInsn] = []
    var argCount: Int32 = 0
    var varCount: Int32 = 0                 // locals the compiler allocated (temps come on top)
    var stackSize: Int32 = 0
    var capturedLoc: [Bool] = []            // a closure captures the local
    var capturedArg: [Bool] = []
    var icCount: Int32 = 0
    var children: [UnsafeMutablePointer<JustCode>] = []
    var closureVars: [JustClosureVar] = []
    var isStrict = false
    var hasPrototype = true
    var nameAtom: UInt32 = 0
    var name = "?"
    var info = JustFunctionInfo()
    var sites: [JustSite] = []              // PARSE-21: source positions the LInsns' `site` index
}

nonisolated struct JustLowerStats {
    var borrowedPushes = 0, ownedPushes = 0, fused = 0, scalarReplaced = 0, registerOps = 0
}

/// The pass switches a compile lowers with. FIX-03: they come from the heap (`JustHeap.lowerFlags`, set from
/// `JustOptions.passes` at creation), never from the process environment: just-cli maps JUST_BORROW/FUSE/ESCAPE/
/// REGISTER into its options (`JustOptions.applyingEnvironment`), tests pass options.
nonisolated struct JustLowerFlags {
    var borrow = true, fuse = true, escape = true, register = true
    init() {}
    init(borrow: Bool, fuse: Bool, escape: Bool, register: Bool) {
        self.borrow = borrow; self.fuse = fuse; self.escape = escape; self.register = register
    }
    init(_ s: JustPassSwitches) { self.init(borrow: s.borrow, fuse: s.fuse, escape: s.escape, register: s.register) }
}

/// A range of the label buffer (labels: pcs of instructions).
nonisolated private struct LRange { var s: Int32; var e: Int32 }
/// An instruction after the borrow decisions: op, inline operands, labels, jump target.
nonisolated private struct FItem { var op: JOp; var ops: JustLOps; var labels: LRange; var targetPC: Int; var targetOperand: Int; var site: Int32 = -1 }
/// The register form's deferred value: a leaf (the op to replay, its operand ref) or a temp (its slot, the index
/// of its rbin in the output, and for an rbin made from one fused op, that op: `single`).
nonisolated private struct REnt { var ref: Int32; var at: Int; var item: FItem; var isTmp: Bool; var single: Bool }

nonisolated enum JustPasses {
    /// The passes over `fn`, then the code. `heap` makes the templates' shapes.
    static func lower(_ fn: JustFnIR, heap: JustHeapPtr, flags: JustLowerFlags, stats: inout JustLowerStats) throws -> UnsafeMutablePointer<JustCode> {
        let insns = fn.insns
        var posSites = fn.sites   // FIX-FUSEDPRIM: arithFF adds a site carrying its second read's span as the alternate
        let borrow = flags.borrow
        let pcCount = (insns.map { $0.pc }.max() ?? 0) + 1
        var icCount = fn.icCount
        func ic() -> Int32 { defer { icCount += 1 }; return icCount }
        func isCaptured(_ a: [Bool], _ i: Int) -> Bool { i >= 0 && i < a.count && a[i] }
        var templates: [(Int32, UnsafeMutablePointer<JustShape>)] = []
        var templateAtoms: [Int32: [UInt32]] = [:]
        var extraVars: Int32 = 0

        // ---- Borrow pass -------------------------------------------------
        var leaderAt = [Bool](repeating: false, count: pcCount + 1)
        for l in insns where l.targetPC >= 0 && l.targetPC < leaderAt.count { leaderAt[l.targetPC] = true }
        // CORE-15: a try region's boundaries are block starts too (no fusion, deferral or borrow spans them).
        for l in insns where (l.op == .tryBegin || l.op == .tryEnd) && l.pc >= 0 && l.pc < leaderAt.count { leaderAt[l.pc] = true }
        func isLeader(_ p: Int) -> Bool { p >= 0 && p < leaderAt.count && leaderAt[p] }
        var borrowed: [Bool] = [], mask: [UInt32] = []
        var borrowMaskAt = [UInt32](repeating: 0, count: borrow ? pcCount + 1 : 0)   // pc -> borrowed operand depths
        if borrow {
            borrowed = [Bool](repeating: false, count: insns.count)
            mask = [UInt32](repeating: 0, count: insns.count)
            var mustOwn = [Bool](repeating: false, count: insns.count)
            var consumed = [Bool](repeating: false, count: insns.count)
            var uses: [(consumer: Int, pos: Int, origin: Int)] = []
            var stack: [Int] = []
            // FIX-DEEPNEST: stack[..<floor] are all -1, so the scans below are over the entries pushed since the last
            // block boundary only (a 70,000-element array literal or argument list stays linear, not quadratic).
            var floor = 0
            var depthAt: [Int: Int] = [:]
            var reachable = true
            for (i, l) in insns.enumerated() {
                // CORE-15: a try region's entry/exit (IR only) is a block boundary: nothing stays borrowed across
                // it, and the handler starts with the exception pushed at the try's depth.
                if l.op == .tryBegin || l.op == .tryEnd {
                    for j in floor..<stack.count where stack[j] >= 0 { mustOwn[stack[j]] = true; stack[j] = -1 }
                    floor = stack.count
                    if l.op == .tryBegin, l.targetPC >= 0 { depthAt[l.targetPC] = Int(l.operands[1]) + 1 }
                    continue
                }
                if l.pc >= 0, isLeader(l.pc) || !reachable {
                    for j in floor..<stack.count where stack[j] >= 0 { mustOwn[stack[j]] = true; stack[j] = -1 }
                    let d = reachable ? stack.count : (depthAt[l.pc] ?? 0)
                    if d < stack.count { stack.removeLast(stack.count - d) }
                    else if d > stack.count { stack.append(contentsOf: repeatElement(-1, count: d - stack.count)) }
                    floor = d
                    reachable = true
                }
                if l.writeKind != 0 {
                    for j in floor..<stack.count {
                        let e = stack[j]
                        if e >= 0 && insns[e].originKind == l.writeKind && insns[e].originIndex == l.writeIndex { mustOwn[e] = true }
                    }
                }
                let n = min(l.pops, stack.count)
                let popped = Array(stack.suffix(n))
                stack.removeLast(n)
                if floor > stack.count { floor = stack.count }
                for (k, e) in popped.enumerated() where e >= 0 {
                    if k == 0 && l.passThrough { continue }
                    if l.tolerant & (1 << UInt32(k)) != 0 {
                        consumed[e] = true
                        uses.append((i, k, e))
                    } else {
                        mustOwn[e] = true
                    }
                }
                for k in 0..<l.pushes {
                    if k == 0 && l.passThrough { stack.append(popped.first ?? -1); continue }
                    // CORE-15: an unwind names borrowed operands by depth in a 32-bit mask; deeper ones stay owned.
                    if l.originKind != 0 && stack.count >= justBorrowMaskDepth { mustOwn[i] = true }
                    stack.append(l.originKind != 0 ? i : -1)
                }
                if l.targetPC >= 0 { depthAt[l.targetPC] = stack.count }
                if l.endsBlock { reachable = false }
            }
            for i in insns.indices where insns[i].originKind != 0 {
                borrowed[i] = consumed[i] && !mustOwn[i]
                if borrowed[i] { stats.borrowedPushes += 1 } else { stats.ownedPushes += 1 }
            }
            for u in uses where borrowed[u.origin] { mask[u.consumer] |= 1 << UInt32(u.pos) }
            // CORE-15: which operand depths hold a borrowed value at each instruction's entry (the same walk again,
            // with the decisions known). The unwinder must not free those slots (VM/Exceptions.swift).
            do {
                var st: [Int] = []
                var fl = 0                                     // FIX-DEEPNEST: st[..<fl] are all -1 (as `floor`)
                var reach = true
                var dAt: [Int: Int] = [:]
                for (i, l) in insns.enumerated() {
                    if l.op == .tryBegin || l.op == .tryEnd {
                        for j in fl..<st.count { st[j] = -1 }
                        fl = st.count
                        if l.op == .tryBegin, l.targetPC >= 0 { dAt[l.targetPC] = Int(l.operands[1]) + 1 }
                        continue
                    }
                    if l.pc >= 0, isLeader(l.pc) || !reach {
                        let d = reach ? st.count : (dAt[l.pc] ?? 0)
                        for j in fl..<st.count { st[j] = -1 }
                        if d < st.count { st.removeLast(st.count - d) }
                        else if d > st.count { st.append(contentsOf: repeatElement(-1, count: d - st.count)) }
                        fl = d
                        reach = true
                    }
                    var m: UInt32 = 0
                    var d = fl
                    while d < min(st.count, justBorrowMaskDepth) { if st[d] >= 0 { m |= 1 << UInt32(d) }; d += 1 }
                    if m != 0 && l.pc >= 0 && l.pc < borrowMaskAt.count { borrowMaskAt[l.pc] = m }
                    let n = min(l.pops, st.count)
                    let first = n > 0 ? st[st.count - n] : -1
                    st.removeLast(n)
                    if fl > st.count { fl = st.count }
                    for k in 0..<l.pushes {
                        if k == 0 && l.passThrough { st.append(first); continue }
                        st.append(l.originKind != 0 && borrowed[i] ? i : -1)
                    }
                    if l.targetPC >= 0 { dAt[l.targetPC] = st.count }
                    if l.endsBlock { reach = false }
                }
            }
        } else {
            for l in insns where l.originKind != 0 { stats.ownedPushes += 1 }
        }

        // ---- Final ops (borrow decisions applied) ---------------------------
        // Labels (the pcs of instructions) live in one buffer, in order; an item owns the range
        // labelBuf[labels.s..<labels.e]. The passes only join adjacent ranges or drop the labels of an
        // item fusion absorbs (set to -1, never a block start), so the ranges stay in order.
        let noLabels = LRange(s: 0, e: 0)
        func join(_ a: LRange, _ b: LRange) -> LRange {
            if a.s >= a.e { return b }
            if b.s >= b.e { return a }
            return LRange(s: a.s, e: b.e)
        }
        var labelBuf: [Int32] = []
        labelBuf.reserveCapacity(insns.count)
        func hasLeader(_ r: LRange) -> Bool {
            var k = Int(r.s)
            while k < Int(r.e) { if labelBuf[k] >= 0 && isLeader(Int(labelBuf[k])) { return true }; k += 1 }
            return false
        }
        func dropLabels(_ r: LRange) { var k = Int(r.s); while k < Int(r.e) { labelBuf[k] = -1; k += 1 } }
        var items: [FItem] = []
        items.reserveCapacity(insns.count + 1)
        var pendingStart: Int32 = 0
        // CORE-15: try regions by id (start pc, end pc, handler pc, depth), in the order they close (innermost first).
        // CORE-19: a tryBegin with 4 operands is a for-of region (kind, slot): no handler label.
        var regionOpen: [Int32: (start: Int, handler: Int, depth: Int32, kind: Int32, slot: Int32)] = [:]
        var regions: [(start: Int, end: Int, handler: Int, depth: Int32, kind: Int32, slot: Int32)] = []
        for i in 0..<insns.count {
            let l = insns[i]
            if l.pc >= 0 { labelBuf.append(Int32(l.pc)) }
            if l.op == .tryBegin {   // its label goes to the next item
                let four = l.operands.count >= 4
                regionOpen[l.operands[0]] = (l.pc, l.targetPC, l.operands[1], four ? l.operands[2] : JustRegionKind.handler, four ? l.operands[3] : 0)
                continue
            }
            if l.op == .tryEnd {
                if let r = regionOpen.removeValue(forKey: l.operands[0]) { regions.append((r.start, l.pc, r.handler, r.depth, r.kind, r.slot)) }
                continue
            }
            var op = l.op
            var ops = l.operands
            if borrow && borrowed[i] {
                switch op {
                case .getLoc: op = .getLocB
                case .getArg: op = .getArgB
                case .pushThis: op = .pushThisB
                default: break
                }
            }
            let m = borrow ? mask[i] : 0
            switch op {
            case .getField where m & 1 != 0: op = .getFieldB
            case .putField where m & 1 != 0: op = .putFieldB
            case .drop where m & 1 != 0: op = .nop
            case .call, .callCtor: ops[1] = Int32(m & 3)                       // bit0 callee, bit1 new.target
            case .callMethod: ops[1] = Int32((m & 1) << 1 | (m & 2) >> 1)      // [this, func, args...]
            default: break
            }
            if op == .nop { continue }
            items.append(FItem(op: op, ops: ops, labels: LRange(s: pendingStart, e: Int32(labelBuf.count)), targetPC: l.targetPC, targetOperand: l.targetOperand, site: l.site))
            pendingStart = Int32(labelBuf.count)
        }
        if Int(pendingStart) < labelBuf.count {
            items.append(FItem(op: .nop, ops: JustLOps(), labels: LRange(s: pendingStart, e: Int32(labelBuf.count)), targetPC: -1, targetOperand: -1))
        }

        // ---- Escape analysis + scalar replacement (V8/HotSpot) -------------
        // A local whose only value is an object literal built from a template, and which is only ever
        // read as `local.field` for the template's own fields, after the literal and in the same block,
        // never escapes: its fields become plain locals (no allocation, refcount, free or shape check).
        func touchedLocals(_ it: FItem) -> [Int32] {
            switch it.op {
            case .getLoc, .getLocB, .putLoc, .setLoc, .getLocCheck, .setLocUninit, .closeLoc, .incLoc, .decLoc, .addLoc, .getLocField:
                return [it.ops[0]]
            case .arithLocImm: return [it.ops[1]]
            case .arithLocLoc, .cmpLocLoc: return [it.ops[1], it.ops[2]]
            case .cmpLocImm: return [it.ops[1]]
            default: return []
            }
        }
        func scalarReplace(_ items: [FItem]) -> [FItem] {
            // Template sites: newObjT, (value, initField)*n, putLoc L.
            var sites: [Int32: (start: Int, end: Int, atoms: [UInt32])] = [:]
            var multi = Set<Int32>()
            var k = 0
            while k < items.count {
                if items[k].op == .newObjT, let atoms = templateAtoms[items[k].ops[0]] {
                    let end = k + 1 + 2 * atoms.count
                    if end < items.count, items[end].op == .putLoc {
                        let l = items[end].ops[0]
                        if sites[l] != nil { multi.insert(l) }
                        sites[l] = (k, end, atoms)
                    }
                }
                k += 1
            }
            var ok = Set<Int32>()
            for (l, site) in sites where !multi.contains(l) && !isCaptured(fn.capturedLoc, Int(l)) {
                var good = true
                var sameBlockAfter = false
                for (idx, it) in items.enumerated() {
                    if idx > site.end, hasLeader(it.labels) { sameBlockAfter = false }
                    if idx == site.end { sameBlockAfter = true; continue }
                    guard touchedLocals(it).contains(l) else { continue }
                    if it.op == .setLocUninit { continue }
                    if it.op == .getLocField, site.atoms.contains(UInt32(bitPattern: it.ops[1])), sameBlockAfter, idx > site.end { continue }
                    good = false; break
                }
                if good { ok.insert(l) }
            }
            if ok.isEmpty { return items }
            var fieldLocal: [Int32: [UInt32: Int32]] = [:]
            for l in ok.sorted() {
                var m: [UInt32: Int32] = [:]
                for at in sites[l]!.atoms { m[at] = fn.varCount + extraVars; extraVars += 1 }
                fieldLocal[l] = m
                stats.scalarReplaced += 1
            }
            var out: [FItem] = []
            var carry = noLabels
            var initTarget: [Int32] = []        // per pending template: its field locals in order
            var idx = 0
            while idx < items.count {
                var it = items[idx]
                it.labels = join(carry, it.labels); carry = noLabels
                if it.op == .newObjT, let site = sites.first(where: { ok.contains($0.key) && $0.value.start == idx }) {
                    let m = fieldLocal[site.key]!
                    initTarget = site.value.atoms.map { m[$0]! }
                    carry = it.labels; idx += 1; continue                  // the object is never made
                }
                if it.op == .initField, !initTarget.isEmpty {
                    out.append(FItem(op: .putLoc, ops: JustLOps(initTarget[Int(it.ops[0])]), labels: it.labels, targetPC: -1, targetOperand: -1, site: it.site))
                    if Int(it.ops[0]) == initTarget.count - 1 { initTarget = [] }
                    idx += 1; continue
                }
                if it.op == .putLoc, ok.contains(it.ops[0]), sites[it.ops[0]]!.end == idx {
                    carry = it.labels; idx += 1; continue                   // nothing to store
                }
                if it.op == .getLocField, let m = fieldLocal[it.ops[0]], let fl = m[UInt32(bitPattern: it.ops[1])] {
                    out.append(FItem(op: .getLoc, ops: JustLOps(fl), labels: it.labels, targetPC: -1, targetOperand: -1, site: it.site))
                    idx += 1; continue
                }
                out.append(it); idx += 1
            }
            if carry.s < carry.e { out.append(FItem(op: .nop, ops: JustLOps(), labels: carry, targetPC: -1, targetOperand: -1)) }
            return out
        }

        // ---- Register form (Lua 5 / V8 Ignition) ---------------------------
        // Within a block, pushes of locals, arguments and small constants are deferred; an arithmetic op
        // whose operands are all deferred becomes one `rbin` that reads them where they live and writes a
        // temp (or, when the next op stores it, the destination local directly); a compare-and-branch
        // becomes `rcmpBr`. Anything else first materializes the deferred values onto the stack in order,
        // so every non-register op sees exactly the stack it expects. Temps are extra frame locals.
        func registerForm(_ items: [FItem]) -> [FItem] {
            typealias Ent = REnt
            let tempBase = fn.varCount + extraVars
            var out: [FItem] = [], deferred: [Ent] = []
            var madeRegisterOps = false
            out.reserveCapacity(items.count + 8)
            var carry = noLabels
            var carrySite: Int32 = -1       // PARSE-21: the position of deferred (merged) instructions
            func leaf(_ it: FItem, _ r: Int32) -> Ent { Ent(ref: r, at: -1, item: it, isTmp: false, single: false) }
            func tmp(_ slot: Int32, _ at: Int, single orig: FItem? = nil) -> Ent {
                Ent(ref: slot, at: at, item: orig ?? FItem(op: .nop, ops: JustLOps(), labels: noLabels, targetPC: -1, targetOperand: -1),
                    isTmp: true, single: orig != nil)
            }
            func emit(_ it: FItem) { var x = it; x.labels = join(carry, x.labels); carry = noLabels; x.site = justBetterSite(x.site, carrySite, posSites); carrySite = -1; out.append(x) }
            func flush() {
                var n = 0
                while n < deferred.count {
                    let e = deferred[n]
                    if !e.isTmp { emit(FItem(op: e.item.op, ops: e.item.ops, labels: noLabels, targetPC: -1, targetOperand: -1)) }
                    else {
                        let at = e.at
                        // The value was just computed and nothing goes below it: the rbin
                        // pushes its result itself (dst -1) instead of writing a temp.
                        if n == 0, at == out.count - 1, carry.s >= carry.e {
                            // A lone fused op gains nothing as a register op: keep its stack form.
                            if e.single { out[at] = e.item } else { out[at].ops[1] = -1 }
                        }
                        else { emit(FItem(op: .getLoc, ops: JustLOps(e.ref), labels: noLabels, targetPC: -1, targetOperand: -1)) }
                    }
                    n += 1
                }
                deferred.removeAll(keepingCapacity: true)
            }
            func names(_ e: Ent, local l: Int32) -> Bool { e.isTmp ? e.ref == l : (e.ref >> 28 == 0 && e.ref == l) }
            func arCode(_ op: JOp) -> Int32? {
                switch op { case .add: return 0; case .sub: return 1; case .mul: return 2; case .band: return 3; case .bor: return 4; case .bxor: return 5
                case .shl: return 6; case .sar: return 7; case .shr: return 8; default: return nil }
            }
            for idx in 0..<items.count {
                switch items[idx].op {
                case .getLoc, .getLocB, .getArg, .getArgB, .pushInt, .arithLocLoc, .arithLocImm, .arithArgImm,
                     .add, .sub, .mul, .band, .bor, .bxor, .shl, .sar, .shr, .div, .mod, .toInt32, .putLoc, .cmpBr: break
                default:
                    if !deferred.isEmpty { flush() }
                    emit(items[idx]); continue
                }
                let it = items[idx]
                // A jump target: everything real before it; after it both paths
                // share one abstract state, so deferral may start again at once.
                if hasLeader(it.labels) { flush() }
                do {
                    switch it.op {
                    case let op where (op == .getLoc || op == .getLocB) && it.ops[0] < (1 << 28):
                        carry = join(carry, it.labels); carrySite = justBetterSite(carrySite, it.site, posSites); deferred.append(leaf(it, it.ops[0])); continue
                    case let op where (op == .getArg || op == .getArgB) && it.ops[0] < (1 << 28):
                        carry = join(carry, it.labels); carrySite = justBetterSite(carrySite, it.site, posSites); deferred.append(leaf(it, (1 << 28) | it.ops[0])); continue
                    case .pushInt where it.ops[0] >= -(1 << 27) && it.ops[0] < (1 << 27):
                        carry = join(carry, it.labels); carrySite = justBetterSite(carrySite, it.site, posSites); deferred.append(leaf(it, (2 << 28) | (it.ops[0] & 0x0FFF_FFFF))); continue
                    default: break
                    }
                    // An immediate operand must fit the 28-bit constant ref (it is sign-extended back).
                    if it.op == .arithLocLoc
                        || (it.op == .arithLocImm || it.op == .arithArgImm) && it.ops[2] >= -(1 << 27) && it.ops[2] < (1 << 27) {
                        let slot = tempBase + Int32(deferred.count)
                        let a: Int32 = it.op == .arithArgImm ? (1 << 28) | it.ops[1] : it.ops[1]
                        let b: Int32 = it.op == .arithLocLoc ? it.ops[2] : (2 << 28) | (it.ops[2] & 0x0FFF_FFFF)
                        madeRegisterOps = true; emit(FItem(op: .rbin, ops: JustLOps(it.ops[0], slot, a, b, 0), labels: it.labels, targetPC: -1, targetOperand: -1, site: it.site))
                        let orig = FItem(op: it.op, ops: it.ops, labels: out[out.count - 1].labels, targetPC: -1, targetOperand: -1, site: it.site)
                        deferred.append(tmp(slot, out.count - 1, single: orig)); continue
                    }
                    if let ar = arCode(it.op), deferred.count >= 2 {
                        let b = deferred.removeLast(), a = deferred.removeLast()
                        let slot = tempBase + Int32(deferred.count)
                        madeRegisterOps = true; emit(FItem(op: .rbin, ops: JustLOps(ar, slot, a.ref, b.ref, 0), labels: it.labels, targetPC: -1, targetOperand: -1, site: it.site))
                        deferred.append(tmp(slot, out.count - 1)); continue
                    }
                    if it.op == .toInt32, let last = deferred.last, last.isTmp, last.at == out.count - 1 {
                        out[last.at].ops[4] = 1; carry = join(carry, it.labels); carrySite = justBetterSite(carrySite, it.site, posSites); continue
                    }
                    if it.op == .putLoc, let last = deferred.last, last.isTmp, last.at == out.count - 1 {
                        let e = last.at
                        deferred.removeLast()
                        let d = it.ops[0]
                        if deferred.contains(where: { names($0, local: d) }) { flush() }
                        if e == out.count - 1 {
                            out[e].ops[1] = d; carry = join(carry, it.labels); carrySite = justBetterSite(carrySite, it.site, posSites); continue
                        }
                        // the flush emitted pushes after the rbin: store its temp now
                        emit(FItem(op: .getLoc, ops: JustLOps(out[e].ops[1]), labels: noLabels, targetPC: -1, targetOperand: -1))
                        emit(it); continue
                    }
                    if it.op == .cmpBr, deferred.count >= 2 {
                        let b = deferred.removeLast(), a = deferred.removeLast()
                        flush()
                        madeRegisterOps = true; emit(FItem(op: .rcmpBr, ops: JustLOps(it.ops[0], a.ref, b.ref, 0), labels: it.labels, targetPC: it.targetPC, targetOperand: 3, site: it.site))
                        continue
                    }
                }
                flush()
                emit(it)
            }
            flush()
            if carry.s < carry.e { out.append(FItem(op: .nop, ops: JustLOps(), labels: carry, targetPC: -1, targetOperand: -1)) }
            if !madeRegisterOps { return out }
            // Temps actually left in frame slots (a pushed result needs none).
            var usedTemps: Int32 = 0
            for it in out where it.op == .rbin || it.op == .rcmpBr || it.op == .getLoc {
                let q0 = it.op == .getLoc ? 0 : 1, q1 = it.op == .getLoc ? 1 : (it.op == .rbin ? 4 : 3)
                for q in q0..<q1 {
                    let r = it.ops[q]
                    if r >> 28 == 0 && r >= tempBase { usedTemps = max(usedTemps, r - tempBase + 1) }
                }
            }
            extraVars += usedTemps
            // Operand kinds known now: pick the variant that reads them without decoding.
            for k in out.indices where out[k].op == .rbin {
                let a = out[k].ops[2], b = out[k].ops[3]
                if a >> 28 == 0 && b >> 28 == 0 { out[k].op = .rbinLL }
                else if a >> 28 == 0 && b >> 28 == 2 { out[k].op = .rbinLK; out[k].ops[3] = (b << 4) >> 4 }
                else if a >> 28 == 1 && b >> 28 == 2 { out[k].op = .rbinAK; out[k].ops[2] = a & 0x0FFF_FFFF; out[k].ops[3] = (b << 4) >> 4 }
            }
            for it in out where it.op == .rbin || it.op == .rbinLL || it.op == .rbinLK || it.op == .rbinAK || it.op == .rcmpBr { stats.registerOps += 1 }
            return out
        }

        // ---- Element access on locals (PERF-TYPED-LOOP) ---------------------
        // The last pass, over the final items: `getLoc a; getLoc i; getByVal [; putLoc d]` is one `evalOp elGet`,
        // `getLoc o; getLoc k; getLoc v; putByVal keep` one `evalOp elPut` (the reads were adjacent: nothing runs
        // between them either way). Then the outer stores of a chain `o[k] = p[q] = v`:
        // `getLoc o; getLoc k; <fused inner stores, value kept>; putByVal keep` becomes the inner stores followed
        // by `evalOp elPutS`, which reads o and k AFTER them: only for locals no closure captures (the inner
        // stores may run JS, and only a closure could change such a local). Absorbed items are never block
        // starts (their labels are dropped, as in the other fusions). Operands: JustEvalSub (15-bit locals).
        func elementForm(_ src: [FItem]) -> [FItem] {
            guard src.contains(where: { $0.op == .getByVal || $0.op == .putByVal }) else { return src }
            func inner(_ a: [FItem], _ j: Int) -> FItem? { j < a.count && !hasLeader(a[j].labels) ? a[j] : nil }
            func small(_ it: FItem) -> Bool { it.ops[0] >= 0 && it.ops[0] < 0x7FFF }
            func isEl(_ it: FItem, _ sub: Int32) -> Bool { it.op == .evalOp && it.ops[0] == sub }
            var out: [FItem] = []
            out.reserveCapacity(src.count)
            var k = 0
            while k < src.count {
                let a = src[k]
                if a.op == .getLoc, small(a), let b = inner(src, k + 1), b.op == .getLoc, small(b), let c = inner(src, k + 2) {
                    var n = 0
                    var it = a
                    let ab = a.ops[0] | (b.ops[0] << 16)
                    if c.op == .getByVal {
                        n = 3
                        var dst: Int32 = -1
                        if let d = inner(src, k + 3), d.op == .putLoc, small(d) { dst = d.ops[0]; n = 4 }
                        it = FItem(op: .evalOp, ops: JustLOps(JustEvalSub.elGet, ab, dst), labels: a.labels, targetPC: -1, targetOperand: -1, site: a.site)
                    } else if c.op == .getLoc, small(c), let d = inner(src, k + 3), d.op == .putByVal {
                        n = 4
                        it = FItem(op: .evalOp, ops: JustLOps(JustEvalSub.elPut, ab, c.ops[0] | (d.ops[0] != 0 ? 1 << 16 : 0)), labels: a.labels, targetPC: -1, targetOperand: -1, site: a.site)
                    }
                    if n != 0 {
                        for j in 1..<n { it.site = justBetterSite(it.site, src[k + j].site, posSites); dropLabels(src[k + j].labels) }
                        out.append(it); stats.fused += n - 1
                        k += n; continue
                    }
                }
                out.append(a); k += 1
            }
            var changed = out.contains { isEl($0, JustEvalSub.elPut) }
            while changed {
                changed = false
                var res: [FItem] = []
                res.reserveCapacity(out.count)
                k = 0
                while k < out.count {
                    let a = out[k]
                    if a.op == .getLoc, small(a), let b = inner(out, k + 1), b.op == .getLoc, small(b),
                       let x = inner(out, k + 2), isEl(x, JustEvalSub.elPut), x.ops[2] >> 16 != 0,
                       !isCaptured(fn.capturedLoc, Int(a.ops[0])), !isCaptured(fn.capturedLoc, Int(b.ops[0])) {
                        var j = k + 3
                        while let y = inner(out, j), isEl(y, JustEvalSub.elPutS), y.ops[2] != 0 { j += 1 }
                        if let pb = inner(out, j), pb.op == .putByVal {
                            dropLabels(b.labels)
                            var first = x
                            first.labels = join(join(a.labels, b.labels), x.labels)
                            res.append(first)
                            res.append(contentsOf: out[(k + 3)..<j])
                            res.append(FItem(op: .evalOp, ops: JustLOps(JustEvalSub.elPutS, a.ops[0] | (b.ops[0] << 16), pb.ops[0] != 0 ? 1 : 0),
                                             labels: pb.labels, targetPC: -1, targetOperand: -1, site: pb.site))
                            stats.fused += 2
                            k = j + 1; changed = true; continue
                        }
                    }
                    res.append(a); k += 1
                }
                out = res
            }
            return out
        }

        // ---- Field update prefix (PERF-FIELD-UPD) ----------------------------
        // The very last pass. `L.f ar= x` is `getLoc L; dup; getField f; <x>; putField f`; for the five forms of
        // <x> in JustFieldUpd (VM/Eval.swift) an `evalOp` prefix goes in front and the statement's instructions
        // stay as they are: the prefix does the statement when it is all numbers and cache hits, else the VM
        // steps onto them. Only the statement's first instruction may be a block start; its labels move to the
        // prefix (jumps enter through it; it cannot throw, so it needs no mark of its own).
        func fieldPrefix(_ src: [FItem]) -> [FItem] {
            guard src.contains(where: { $0.op == .putField }) else { return src }
            func ar(_ op: JOp) -> Int32? {
                switch op { case .add: return 0; case .sub: return 1; case .mul: return 2; case .band: return 3; case .bor: return 4; case .bxor: return 5
                default: return nil }
            }
            func refKind(_ op: JOp) -> Int32? {
                switch op { case .getLoc, .getLocB: return 0; case .getArg, .getArgB: return 1; case .pushInt: return 2; default: return nil }
            }
            func constInt(_ it: FItem) -> Int32 {
                let k = Double(bitPattern: UInt64(UInt32(bitPattern: it.ops[1])) | UInt64(UInt32(bitPattern: it.ops[2])) << 32)
                return Int32(exactly: k) != nil ? JustFieldUpd.constInt : 0
            }
            var out: [FItem] = []
            out.reserveCapacity(src.count + 8)
            var k = 0
            while k < src.count {
                let a = src[k]
                out.append(a); k += 1
                guard a.op == .getLoc || a.op == .setLoc, k + 3 < src.count, src[k].op == .dup, src[k + 1].op == .getField else { continue }
                // the statement's items after the head, up to its putField (at most five)
                var m = k + 2
                while m < src.count, m < k + 7, src[m].op != .putField { m += 1 }
                guard m < src.count, src[m].op == .putField, !(k...m).contains(where: { hasLeader(src[$0].labels) }) else { continue }
                let x = Array(src[(k + 2)..<m])
                var sub: Int32 = -1
                switch x.count {
                case 1 where x[0].op == .arithConst && x[0].ops[0] >= 0 && x[0].ops[0] < 6:
                    sub = JustFieldUpd.constant | x[0].ops[0] << JustFieldUpd.arShift | constInt(x[0])
                case 2:
                    guard let o = ar(x[1].op) else { break }
                    if let r = refKind(x[0].op) { sub = JustFieldUpd.ref | o << JustFieldUpd.arShift | r << JustFieldUpd.refShift }
                    else if x[0].op == .getLocField { sub = JustFieldUpd.field | o << JustFieldUpd.arShift }
                case 3 where x[0].op == .getLocField && x[1].op == .arithConst && x[1].ops[0] >= 0 && x[1].ops[0] < 6:
                    guard let o = ar(x[2].op) else { break }
                    sub = JustFieldUpd.fieldConst | o << JustFieldUpd.arShift | x[1].ops[0] << JustFieldUpd.ar2Shift | constInt(x[1])
                case 4 where x[0].op == .getLocField:
                    guard let r = refKind(x[1].op), let o2 = ar(x[2].op), let o = ar(x[3].op) else { break }
                    sub = JustFieldUpd.fieldRef | o << JustFieldUpd.arShift | o2 << JustFieldUpd.ar2Shift | r << JustFieldUpd.refShift
                default: break
                }
                guard sub >= 0 else { continue }
                let none = LRange(s: a.labels.e, e: a.labels.e)
                let prefixOps = JustLOps(JustFieldUpd.flag | sub, JustFieldUpd.cacheWord(sub & JustFieldUpd.kindMask), 0)
                var first = a; first.labels = none
                if a.op == .setLoc {
                    // `var L = <v>; L.f ar= x`: the peephole joined the store and the reload into `setLoc L`. Apart
                    // again (`putLoc L`, then the statement with its `getLoc L`), and an element read in front
                    // stores to L itself (elementForm's `getByVal; putLoc`).
                    out.removeLast()
                    if let e = out.last, e.op == .evalOp, e.ops[0] == JustEvalSub.elGet, e.ops[2] == -1, a.ops[0] >= 0, a.ops[0] < 0x7FFF,
                       !hasLeader(a.labels) {
                        out[out.count - 1].ops[2] = a.ops[0]
                        out[out.count - 1].site = justBetterSite(e.site, a.site, posSites)
                        dropLabels(a.labels)
                    } else {
                        out.append(FItem(op: .putLoc, ops: a.ops, labels: a.labels, targetPC: -1, targetOperand: -1, site: a.site))
                    }
                    out.append(FItem(op: .evalOp, ops: prefixOps, labels: none, targetPC: -1, targetOperand: -1))
                    first = FItem(op: .getLoc, ops: a.ops, labels: none, targetPC: -1, targetOperand: -1)
                } else {
                    out[out.count - 1] = FItem(op: .evalOp, ops: prefixOps, labels: a.labels, targetPC: -1, targetOperand: -1)
                }
                out.append(first)
                out.append(contentsOf: src[k...m])
                stats.fused += 1
                k = m + 1
            }
            return out
        }

        if flags.fuse {
            // Pass A: a local's property read is one op (receiver borrowed from the slot).
            var k = 0
            var w = 0
            while k < items.count {
                let a = items[k]
                if (a.op == .getLoc || a.op == .getLocB), k + 1 < items.count,
                   items[k + 1].op == .getField || items[k + 1].op == .getFieldB,
                   !hasLeader(items[k + 1].labels) {
                    let g = items[k + 1]
                    items[w] = FItem(op: .getLocField, ops: JustLOps(a.ops[0], g.ops[0], g.ops[1]), labels: a.labels, targetPC: -1, targetOperand: -1,
                                     site: justBetterSite(a.site, g.site, posSites))
                    w += 1
                    dropLabels(g.labels)
                    k += 2; continue
                }
                items[w] = a; w += 1; k += 1
            }
            stats.fused += items.count - w
            items.removeLast(items.count - w)
            // Pass T: object-literal templates (V8 boilerplates). `{a: x, b: y}` is
            // `object, (push x, define_field a)+`; its final shape is known here, so the object is
            // born with it and each field is a plain slot store: no transition, no IC check per field.
            do {
                var pt: [FItem] = []
                k = 0
                func pusher(_ op: JOp) -> Bool {
                    switch op {
                    case .pushInt, .pushDouble, .pushUndef, .pushNull, .pushTrue, .pushFalse, .getLoc, .getLocB, .getArg, .getArgB,
                         .arithLocLoc, .arithLocImm, .arithArgImm, .getLocField, .arithFF: return true
                    default: return false
                    }
                }
                func clean(_ it: FItem) -> Bool { !hasLeader(it.labels) }
                while k < items.count {
                    let a = items[k]
                    if a.op == .object {
                        var atoms: [UInt32] = []
                        var j = k + 1
                        while j + 1 < items.count, pusher(items[j].op), items[j + 1].op == .defineField,
                              clean(items[j]), clean(items[j + 1]), atoms.count < justInlineSlots,
                              !atoms.contains(UInt32(bitPattern: items[j + 1].ops[0])) {
                            atoms.append(UInt32(bitPattern: items[j + 1].ops[0])); j += 2
                        }
                        if atoms.count >= 2 {
                            var shape = heap.pointee.realm.pointee.objectRoot
                            for at in atoms { shape = justShapeChild(heap, shape, at) }
                            let tic = ic()
                            templates.append((tic, shape))
                            templateAtoms[tic] = atoms
                            pt.append(FItem(op: .newObjT, ops: JustLOps(tic, Int32(atoms.count)), labels: a.labels, targetPC: -1, targetOperand: -1, site: a.site))
                            var f = 0
                            var m = k + 1
                            while m < j {
                                pt.append(items[m])
                                pt.append(FItem(op: .initField, ops: JustLOps(Int32(f)), labels: items[m + 1].labels, targetPC: -1, targetOperand: -1, site: items[m + 1].site))
                                f += 1; m += 2
                            }
                            k = j; continue
                        }
                    }
                    pt.append(a); k += 1
                }
                items = pt
            }
            if flags.escape { items = scalarReplace(items) }
            // Statement shapes. In place: every pattern writes one item for the one or more it reads.
            var i = 0
            w = 0
            var aSite: Int32 = -1     // PARSE-21: the site of the instruction a pattern starts at
            func put(_ x: FItem) { items[w] = x; if x.site < 0 { items[w].site = aSite }; w += 1 }
            func next(_ k: Int) -> FItem? {
                let j = i + k
                guard j < items.count, !hasLeader(items[j].labels) else { return nil }
                return items[j]
            }
            func isLoad(_ op: JOp) -> Bool { op == .getLoc || op == .getLocB }
            // Items i+1 ..< i+n are fused into item i's replacement: their labels go (never block starts).
            func absorb(_ i: Int, _ n: Int) -> Int {
                var k = i + 1
                while k < i + n { dropLabels(items[k].labels); items[w - 1].site = justBetterSite(items[w - 1].site, items[k].site, posSites); k += 1 }
                return i + n
            }
            func isArgLoad(_ op: JOp) -> Bool { op == .getArg || op == .getArgB }
            func arCode(_ op: JOp) -> Int32? {
                switch op { case .add: return 0; case .sub: return 1; case .mul: return 2; case .band: return 3; case .bor: return 4; case .bxor: return 5; default: return nil }
            }
            func isThis(_ op: JOp) -> Bool { op == .pushThis || op == .pushThisB }
            func isGetField(_ op: JOp) -> Bool { op == .getField || op == .getFieldB }
            // A value load as a register-form ref (0 local, 1 argument, 2 28-bit int), or nil.
            func regRef(_ it: FItem) -> Int32? {
                switch it.op {
                case .getLoc, .getLocB: return it.ops[0] < (1 << 28) ? it.ops[0] : nil
                case .getArg, .getArgB: return it.ops[0] < (1 << 28) ? (1 << 28) | it.ops[0] : nil
                case .pushInt: return it.ops[0] >= -(1 << 27) && it.ops[0] < (1 << 27) ? (2 << 28) | (it.ops[0] & 0x0FFF_FFFF) : nil
                default: return nil
                }
            }
            while i < items.count {
                let a = items[i]
                aSite = a.site
                if a.op == .binSlow, a.ops[0] == JustStrChainSub.prim || a.ops[0] == JustStrChainSub.str,
                   let b = next(1), b.op == .binSlow, b.ops[0] & JustStrChainSub.lit != 0 {
                    let packed = b.ops[0] & ~JustStrChainSub.lit
                    let atom = packed >> 1
                    if atom < JustStrChainSub.suffixAtomLimit {
                        let sub = JustStrChainSub.withSuffix | atom << 2 | (a.ops[0] - JustStrChainSub.prim) | (packed & 1)
                        put(FItem(op: .binSlow, ops: JustLOps(sub), labels: a.labels, targetPC: -1, targetOperand: -1))
                        i = absorb(i, 2); continue
                    }
                }
                // CORE-23: this.f = this.f op b   (`this.f += b` as a statement: this, dup, get f, b, op, put f)
                if isThis(a.op), let b = next(1), b.op == .dup, let c = next(2), isGetField(c.op),
                   let d = next(3), let ref = regRef(d), let e = next(4), let ar = arCode(e.op),
                   let f = next(5), f.op == .putField || f.op == .putFieldB, f.ops[0] == c.ops[0] {
                    put(FItem(op: .thisFieldArith, ops: JustLOps(ar, c.ops[0], c.ops[1], f.ops[1], ref), labels: a.labels, targetPC: -1, targetOperand: -1))
                    i = absorb(i, 6); continue
                }
                // CORE-23: return this.f
                if isThis(a.op), let b = next(1), isGetField(b.op), let c = next(2), c.op == .ret {
                    put(FItem(op: .retThisField, ops: JustLOps(b.ops[0], b.ops[1]), labels: a.labels, targetPC: -1, targetOperand: -1))
                    i = absorb(i, 3); continue
                }
                // PERF-STRCAT: L = L + "lit"   (the local's string moves into the concat: in-place append)
                if isLoad(a.op), let b = next(1), b.op == .pushStr, let c = next(2), c.op == .add,
                   let d = next(3), d.op == .putLoc, d.ops[0] == a.ops[0] {
                    put(FItem(op: .classOp, ops: JustLOps(JustClassSub.strAppend, a.ops[0], b.ops[0]), labels: a.labels, targetPC: -1, targetOperand: -1))
                    i = absorb(i, 4); continue
                }
                // ... and `L = L + "lit"; L += "lit2"` (the peephole made the first store a setLoc that keeps the value
                // for the next statement): append, then the kept value is an owned reload, which may fuse again.
                if isLoad(a.op), let b = next(1), b.op == .pushStr, let c = next(2), c.op == .add,
                   let d = next(3), d.op == .setLoc, d.ops[0] == a.ops[0] {
                    put(FItem(op: .classOp, ops: JustLOps(JustClassSub.strAppend, a.ops[0], b.ops[0]), labels: a.labels, targetPC: -1, targetOperand: -1))
                    i = absorb(i, 3)
                    items[i] = FItem(op: .getLoc, ops: JustLOps(d.ops[0]), labels: d.labels, targetPC: -1, targetOperand: -1, site: d.site)
                    continue
                }
                // d = a op b | d = a op k   [ |0 ]
                if a.op == .arithLocLoc || a.op == .arithLocImm {
                    var j = 1; var t: Int32 = 0
                    if let b = next(1), b.op == .toInt32 { t = 1; j = 2 }
                    if let c = next(j), c.op == .putLoc {
                        var o2 = a.ops; o2.append(c.ops[0]); o2.append(t)
                        put(FItem(op: a.op == .arithLocLoc ? .arithLL2L : .arithLI2L, ops: o2,
                                  labels: a.labels, targetPC: -1, targetOperand: -1))
                        i = absorb(i, j + 1); continue
                    }
                }
                // i++; if (i <cmp> K) goto T
                if a.op == .incLoc, let b = next(1), isLoad(b.op), b.ops[0] == a.ops[0],
                   let c = next(2), c.op == .pushInt, let d = next(3), d.op == .cmpBr {
                    put(FItem(op: .incCmpBr, ops: JustLOps(a.ops[0], c.ops[0], d.ops[0], 0), labels: a.labels, targetPC: d.targetPC, targetOperand: 3))
                    i = absorb(i, 4); continue
                }
                // i++ followed by the loop test at a jump target (`goto test; body; i++; test:`):
                // duplicate the test into the increment (loop inversion). The original test stays for
                // the entry jump; on exit it re-runs once and falls through.
                if a.op == .incLoc, i + 3 < items.count, isLoad(items[i + 1].op), items[i + 1].ops[0] == a.ops[0],
                   items[i + 2].op == .pushInt, items[i + 3].op == .cmpBr,
                   !hasLeader(items[i + 2].labels), !hasLeader(items[i + 3].labels) {
                    let c = items[i + 2], d = items[i + 3]
                    put(FItem(op: .incCmpBr, ops: JustLOps(a.ops[0], c.ops[0], d.ops[0], 0), labels: a.labels, targetPC: d.targetPC, targetOperand: 3))
                    i = absorb(i, 1); continue
                }
                // if (x <cmp> K) goto T   (x a local or an argument)
                if isLoad(a.op) || isArgLoad(a.op), let c = next(1), c.op == .pushInt, let d = next(2), d.op == .cmpBr {
                    put(FItem(op: isLoad(a.op) ? .cmpLocImmBr : .cmpArgImmBr, ops: JustLOps(a.ops[0], c.ops[0], d.ops[0], 0),
                              labels: a.labels, targetPC: d.targetPC, targetOperand: 3))
                    i = absorb(i, 3); continue
                }
                // push (a.f op b.g)
                if a.op == .getLocField, let b = next(1), b.op == .getLocField, let c = next(2), let ar = arCode(c.op) {
                    var o2 = JustLOps(ar); o2.append(a.ops); o2.append(b.ops)
                    put(FItem(op: .arithFF, ops: o2, labels: a.labels, targetPC: -1, targetOperand: -1))
                    i = absorb(i, 3)
                    // FIX-FUSEDPRIM: a null / undefined second base quotes `b.g` (JustAppender.evaluatingAlt)
                    if b.site >= 0, items[w - 1].site >= 0, posSites[Int(b.site)].spanEnd > posSites[Int(b.site)].spanStart {
                        var s = posSites[Int(items[w - 1].site)]
                        if s.spanEnd > s.spanStart, s.altEnd <= s.altStart {
                            s.altStart = posSites[Int(b.site)].spanStart; s.altEnd = posSites[Int(b.site)].spanEnd
                            posSites.append(s); items[w - 1].site = Int32(posSites.count - 1)
                        }
                    }
                    continue
                }
                // d = a op o.f   [ |0 ]
                if isLoad(a.op), let b = next(1), b.op == .getLocField, let c = next(2), let ar = arCode(c.op) {
                    var j = 3; var t: Int32 = 0
                    if let x = next(3), x.op == .toInt32 { t = 1; j = 4 }
                    if let d = next(j), d.op == .putLoc {
                        var o2 = JustLOps(ar, a.ops[0]); o2.append(b.ops); o2.append(d.ops[0]); o2.append(t)
                        put(FItem(op: .arithLF2L, ops: o2, labels: a.labels, targetPC: -1, targetOperand: -1))
                        i = absorb(i, j + 1); continue
                    }
                }
                // d = (a op1 K1) [op2 K2]   (double constants: `s = s * 1.0000001 + 0.25`)
                if isLoad(a.op), let c1 = next(1), c1.op == .arithConst {
                    var c2: FItem? = nil
                    if let x = next(2), x.op == .arithConst { c2 = x }
                    let nConsts = c2 == nil ? 1 : 2
                    if let d = next(1 + nConsts), d.op == .putLoc {
                        var o2 = JustLOps(a.ops[0], d.ops[0], Int32(nConsts)); o2.append(c1.ops)
                        if let c2 { o2.append(c2.ops) } else { o2.append(0); o2.append(0); o2.append(0) }
                        put(FItem(op: .arithLC2L, ops: o2, labels: a.labels, targetPC: -1, targetOperand: -1))
                        i = absorb(i, 2 + nConsts); continue
                    }
                }
                // Accumulator destination (V8 Ignition's `Call` + `Star r`): the callee's `ret` delivers
                // its result straight to where it goes — a local (optionally ToInt32), or nowhere.
                if a.op == .call || a.op == .callMethod || a.op == .callCtor {
                    if let b = next(1), b.op == .drop {
                        var c = a; c.ops[2] = -2; put(c); i = absorb(i, 2); continue
                    }
                    var j = 1; var t: Int32 = 0
                    if let b = next(1), b.op == .toInt32 { t = 1; j = 2 }
                    if let d = next(j), d.op == .putLoc, d.ops[0] < 0x10000 {
                        var c = a; c.ops[2] = d.ops[0] | (t << 16); put(c); i = absorb(i, j + 1); continue
                    }
                }
                // push (arg op K)
                if isArgLoad(a.op), let c = next(1), c.op == .pushInt, let d = next(2), let ar = arCode(d.op) {
                    put(FItem(op: .arithArgImm, ops: JustLOps(ar, a.ops[0], c.ops[0]), labels: a.labels, targetPC: -1, targetOperand: -1))
                    i = absorb(i, 3); continue
                }
                // push (local op K)
                if isLoad(a.op), let c = next(1), c.op == .pushInt, let d = next(2), let ar = arCode(d.op) {
                    put(FItem(op: .arithLocImm, ops: JustLOps(ar, a.ops[0], c.ops[0]), labels: a.labels, targetPC: -1, targetOperand: -1))
                    i = absorb(i, 3); continue
                }
                put(a); i += 1
            }
            stats.fused += items.count - w
            items.removeLast(items.count - w)
            if flags.register { items = registerForm(items) }
            items = elementForm(items)
            items = fieldPrefix(items)
        }

        // ---- Emit -----------------------------------------------------------
        var pcWord = [Int32](repeating: -1, count: pcCount + 1)   // pc -> word of its label, -1 none
        func wordAt(_ p: Int) -> Int? { p >= 0 && p < pcWord.count && pcWord[p] >= 0 ? Int(pcWord[p]) : nil }
        var nWords = 0
        for it in items where it.op != .nop { nWords += 1 + Int(it.ops.count) }
        let wordCount = nWords == 0 || items.last?.op == .nop ? nWords + 1 : nWords
        let opsPtr = UnsafeMutablePointer<Int32>.allocate(capacity: max(wordCount, 1))
        var wc = 0
        var siteAt: [(word: Int32, site: Int32)] = []   // PARSE-21
        for it in items {
            var k = Int(it.labels.s)
            while k < Int(it.labels.e) { let lb = labelBuf[k]; if lb >= 0 { pcWord[Int(lb)] = Int32(wc) }; k += 1 }
            if it.op == .nop { continue }
            if it.site >= 0 { siteAt.append((Int32(wc), it.site)) }
            opsPtr[wc] = Int32(it.op.rawValue); wc += 1
            for q in 0..<Int(it.ops.count) { opsPtr[wc] = it.ops[q]; wc += 1 }
        }
        if wc < wordCount { opsPtr[wc] = Int32(JOp.nop.rawValue) }
        // Jump offsets, relative to the op word (ip += offset).
        wc = 0
        for it in items where it.op != .nop {
            if it.targetOperand >= 0 {
                guard let w = wordAt(it.targetPC) else { opsPtr.deallocate(); throw JustCompileError.unsupported("jump into the middle of an instruction") }
                opsPtr[wc + 1 + it.targetOperand] = Int32(w - wc)
            }
            wc += 1 + Int(it.ops.count)
        }

        // CORE-15: the exception record. Regions in words; marks for the items that can throw while a borrowed
        // value is on the stack, keyed by the item's first word, its mask taken at its last label.
        var handlers: [JustHandler] = []
        for r in regions {
            let isHandler = r.kind == JustRegionKind.handler
            guard let s0 = wordAt(r.start), let e0 = wordAt(r.end), let t0 = isHandler ? wordAt(r.handler) : 0 else {
                opsPtr.deallocate(); throw JustCompileError.unsupported("try region boundary inside a fused instruction")
            }
            if !isHandler && s0 == e0 { continue }   // an empty for-of region (a body that never runs to its end) covers nothing
            handlers.append(JustHandler(start: Int32(s0), end: Int32(e0), target: Int32(t0), depth: r.depth, kind: r.kind, slot: r.slot))
        }
        var marks: [JustBorrowMark] = []
        if !borrowMaskAt.isEmpty {
            wc = 0
            for it in items where it.op != .nop {
                if !justOpCannotThrow(it.op) {
                    var pos = -1
                    var k = Int(it.labels.s)
                    while k < Int(it.labels.e) { let lb = Int(labelBuf[k]); if lb > pos { pos = lb }; k += 1 }
                    if pos >= 0, pos < borrowMaskAt.count, borrowMaskAt[pos] != 0 {
                        marks.append(JustBorrowMark(word: Int32(wc), mask: borrowMaskAt[pos]))
                    }
                }
                wc += 1 + Int(it.ops.count)
            }
        }

        let code = UnsafeMutablePointer<JustCode>.allocate(capacity: 1)
        let icPtr = UnsafeMutablePointer<JustIC>.allocate(capacity: max(Int(icCount), 1))
        icPtr.initialize(repeating: JustIC(), count: max(Int(icCount), 1))
        for (t, sh) in templates { icPtr[Int(t)].shape = sh }
        let chPtr = UnsafeMutablePointer<UnsafeMutablePointer<JustCode>?>.allocate(capacity: max(fn.children.count, 1))
        chPtr.initialize(repeating: nil, count: max(fn.children.count, 1))
        for (i, c) in fn.children.enumerated() { chPtr[i] = c }
        let cvPtr = UnsafeMutablePointer<JustClosureVar>.allocate(capacity: max(fn.closureVars.count, 1))
        for (i, cv) in fn.closureVars.enumerated() { (cvPtr + i).initialize(to: cv) }
        code.initialize(to: JustCode(ops: opsPtr, opCount: Int32(wordCount), argCount: fn.argCount,
                                     varCount: fn.varCount + extraVars, stackSize: fn.stackSize,
                                     ics: icPtr, icCount: icCount, isStrict: fn.isStrict, hasPrototype: fn.hasPrototype,
                                     children: chPtr, childCount: Int32(fn.children.count),
                                     closureVars: cvPtr, closureVarCount: Int32(fn.closureVars.count), nameAtom: fn.nameAtom))
        code.pointee.info = fn.info
        if !siteAt.isEmpty { (code.pointee.info.positions, code.pointee.info.posCount) = justBuildPositionTable(siteAt, posSites) }
        code.pointee.eh = justMakeEH(handlers, marks)
        heap.pointee.allCodes.append(code)
        justRegisterBackEdges(heap, code)                // PERF-1: the interrupt request patches these words
        return code
    }
}
