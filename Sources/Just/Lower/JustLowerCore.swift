// JustLowerCore.swift
// PARSE-14: the backend contract. Every front end (the AST compiler, the AOT tier, the differential harness)
// hands the prototype's passes (JustPasses: borrow, fuse, escape, register form, emit) one function as an
// `LInsn` stream plus a label table plus the cold facts, and gets the finished `JustCode` back.
//
// Stream conventions (what a producer must guarantee):
//   - Instructions are in program order; with a label table, instruction i gets `pc == i` (finish sets it).
//   - A jump's `targetPC` is a LABEL ID, and `labels[id]` is the index of the instruction the label is bound to
//     (`insns.count` is allowed: finish appends the implicit `retUndef` it lands on, as the compiler always did).
//     An empty `labels` buffer means the stream is pre-resolved: each `pc` is kept as the producer set it
//     (increasing, possibly sparse after a peephole) and `targetPC` names the `pc` of its target.
//   - `pops`/`pushes`, `originKind/originIndex`, `writeKind/writeIndex`, `tolerant`, `passThrough`, `endsBlock`
//     and the operand layout are exactly what the prototype's decode switch produced for the same op.
//   - Which locals/arguments a closure captures is NOT passed separately: it is the set of the children's
//     closure vars that are `isLocal` (arg or local of this function), plus every argument when the function has
//     a mapped `arguments` object, and everything when it has direct `eval` or `with`.
//   - strict / hasPrototype / name come from `info` (flags `strict`, `hasPrototype`, `nameAtom`).

import Foundation

nonisolated enum JustLowerCore {
    /// Resolve labels, derive captures, run the passes, make the code. Throws only for streams the emit stage
    /// cannot encode (a jump into the middle of a fused instruction).
    static func finish(_ h: JustHeapPtr, insns: UnsafeBufferPointer<LInsn>, labels: UnsafeBufferPointer<Int32>,
                       info: JustFunctionInfo, meta: JustLowerMeta, flags: JustLowerFlags,
                       stats: inout JustLowerStats, sites: [JustSite] = []) throws -> UnsafeMutablePointer<JustCode> {
        var ir = JustFnIR()
        ir.insns.reserveCapacity(insns.count + 1)
        for i in 0..<insns.count {
            var l = insns[i]
            if labels.count > 0 { l.pc = i }
            if l.targetPC >= 0, labels.count > 0 {
                precondition(l.targetPC < labels.count && labels[l.targetPC] >= 0, "unbound label")
                l.targetPC = Int(labels[l.targetPC])
            }
            ir.insns.append(l)
        }
        // A label bound after the last instruction (or an empty body): the code needs an instruction to land on.
        var lands = insns.isEmpty
        for i in 0..<labels.count where Int(labels[i]) == insns.count { lands = true; break }
        if lands { var l = LInsn(op: .retUndef); l.pc = (ir.insns.last?.pc ?? -1) + 1; l.endsBlock = true; ir.insns.append(l) }

        ir.argCount = meta.argCount
        ir.varCount = meta.varCount
        ir.stackSize = meta.stackSize
        ir.icCount = meta.icCount
        ir.capturedLoc = [Bool](repeating: false, count: Int(meta.varCount))
        ir.capturedArg = [Bool](repeating: false, count: Int(meta.argCount))
        if let ch = meta.children {
            for c in 0..<Int(meta.childCount) {
                ir.children.append(ch[c]!)
                let code = ch[c]!.pointee
                for k in 0..<Int(code.closureVarCount) {
                    let cv = code.closureVars[k]
                    guard cv.isLocal else { continue }
                    if cv.isArg { if Int(cv.index) < ir.capturedArg.count { ir.capturedArg[Int(cv.index)] = true } }
                    else if Int(cv.index) < ir.capturedLoc.count { ir.capturedLoc[Int(cv.index)] = true }
                }
            }
        }
        if info.flags & JustFnFlags.mappedArguments != 0 || info.flags & (JustFnFlags.hasEval | JustFnFlags.hasWith) != 0 {
            for i in ir.capturedArg.indices { ir.capturedArg[i] = true }
        }
        if info.flags & (JustFnFlags.hasEval | JustFnFlags.hasWith) != 0 {
            for i in ir.capturedLoc.indices { ir.capturedLoc[i] = true }
        }
        if let cv = meta.closureVars { for i in 0..<Int(meta.closureVarCount) { ir.closureVars.append(cv[i]) } }
        ir.isStrict = info.flags & JustFnFlags.strict != 0
        ir.hasPrototype = info.flags & JustFnFlags.hasPrototype != 0
        ir.nameAtom = info.nameAtom
        ir.info = info
        ir.sites = sites     // PARSE-21: positions the LInsns' `site` indices name
        return try JustPasses.lower(ir, heap: h, flags: flags, stats: &stats)
    }
}
