// FusedSlow.swift — FIX-01: the generic exit of the fused / quickened arith and compare ops.
//
// The passes (Lower/JustPasses.swift, JustCompiler.peephole) fuse `getLoc a; getLoc b; op`, `x op K`, `++i < K`,
// `a.f op b.g`, `this.f op= b`, register-form `rbin` / `rcmpBr` … into single ops whose arms only take numbers.
// Any other operand (string, object, BigInt, symbol, undefined …) used to abort with the uncatchable "unsupported".
// Now every such arm ends in the SAME cold block
//     let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue
// (identical text, so LLVM may merge the blocks: the loop's register allocation stays as it was — per-arm helpers
// with their own arguments cost +2-6 % on propgetset / fib / methodcall). `justFusedSlow` re-reads the op's operands
// from the frame and computes exactly what the unfused sequence computes, through the PARSE-16 slow paths
// (`justBinarySlow`, `justUnarySlow`, `justEqSlow`, `justCmpSlow`, VM/Ops16.swift), so ToPrimitive / valueOf /
// getters may run: it publishes `h.vmSP` / `h.vmFP` first (above every live operand) and dups the values it reads
// from locals (a closure the callee runs may overwrite the local and free the value). The field ops (arithFF,
// arithLF2L, thisFieldArith) bail BEFORE any IC miss, so their reads are redone here (an IC hit is a pure read),
// and the arm never has to track which operand a miss handed it owned.
// Result: (sp, ip advance); advance 0 = a throw (the op's operands are left as the arm found them).
//
// Operator codes: fused `ar` 0 add, 1 sub, 2 mul, 3 band, 4 bor, 5 bxor, 6 shl, 7 sar, 8 shr (justBinarySlow uses
// 8/9/10 for the shifts); compare `sub & 7` 0 lt, 1 lte, 2 gt, 3 gte, 4 eq, 5 neq, 6 seq, 7 sneq, bit 8 = branch
// polarity (branch when the comparison equals it).

import Foundation

/// `a ar b` (fused code) for operands the arm's number paths did not take; `t` != 0 applies the `| 0` tail.
/// `a` / `b` borrowed; an owned result or `.exception`. vmSP / vmFP must be published by the caller.
@inline(never) nonisolated func justFusedArith(_ h: JustHeapPtr, _ ar: Int32, _ a: JustValue, _ b: JustValue, _ t: Int32) -> JustValue {
    // PERF-OBJ: two Numbers (an operand the arm could not read inline, e.g. `s += a.length`): what justBinarySlow's
    // justNumericBinary computes for + - * & | ^, without the ToPrimitive / ToNumeric round trip.
    if a.isNumber && b.isNumber && ar < 6 {
        let x = a.number, y = b.number
        var r: JustValue
        switch ar {
        case 0: r = .arith(x + y)
        case 1: r = .arith(x - y)
        case 2: r = .arith(x * y)
        case 3: r = .int(justDoubleToInt32(x) & justDoubleToInt32(y))
        case 4: r = .int(justDoubleToInt32(x) | justDoubleToInt32(y))
        default: r = .int(justDoubleToInt32(x) ^ justDoubleToInt32(y))
        }
        if t != 0 && !r.isInt { r = .int(justDoubleToInt32(r.number)) }
        return r
    }
    justDup(a); justDup(b)
    var r = justBinarySlow(h, ar < 6 ? ar : ar &+ 2, a, b)
    justFree(h, a); justFree(h, b)
    if t != 0 && !r.isException && !r.isInt {
        let n = justUnarySlow(h, 5, r); justFree(h, r); r = n
    }
    return r
}

/// The compare `sub` (low 3 bits). `a` / `b` borrowed. 1 true, 0 false, -1 exception.
@inline(never) nonisolated func justFusedCompare(_ h: JustHeapPtr, _ sub: Int32, _ a: JustValue, _ b: JustValue) -> Int32 {
    if a.isNumber && b.isNumber {                                  // PERF-OBJ: the arms' justCompare on Numbers
        let x = a.number, y = b.number
        let c: Bool
        switch sub & 7 { case 0: c = x < y; case 1: c = x <= y; case 2: c = x > y; case 3: c = x >= y; case 4, 6: c = x == y; default: c = x != y }
        return c ? 1 : 0
    }
    justDup(a); justDup(b)
    defer { justFree(h, a); justFree(h, b) }
    let k = sub & 7
    if k >= 4 {
        let eq = justEqSlow(h, k >= 6, a, b)
        if eq < 0 { return -1 }
        return ((k == 4 || k == 6) == (eq == 1)) ? 1 : 0
    }
    return justCmpSlow(h, k, a, b)
}

/// One field read for the fused field ops: an IC hit is borrowed (own = false), a miss owned (own = true).
@inline(__always) nonisolated private func justFusedReadField(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: Int32,
                                                              _ ic: UnsafeMutablePointer<JustIC>) -> (v: JustValue, own: Bool) {
    if let v = justICRead(o, ic) { return (v, false) }
    return (justGetFieldMiss(h, o, UInt32(bitPattern: atom), ic), true)
}

@inline(__always) nonisolated private func justFusedStore(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ v: JustValue) {
    let old = p.pointee; p.pointee = v; justFree(h, old)
}

/// PERF-STRCAT: `L = L + b` with both strings (the fused `+` whose destination is its left local): the local's
/// reference moves into justConcat, so a uniquely held accumulator is appended in place. `b` borrowed. false = not
/// this case (nothing changed). `| 0` forms never reach here.
@inline(never) nonisolated func justFusedAppendLocal(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ b: JustValue) -> Bool {
    let a = p.pointee
    guard a.isString && b.isString else { return false }
    let pa = a.strPtr                                              // PERF-APPEND-VALUE: room in a string only L holds
    if pa.pointee.rc == 1 && pa.pointee.flags & JustStringFlag.interned == 0 && pa != b.strPtr
        && justAppendLatin1InRoom(pa, b.strPtr) { return true }
    let n = Int(a.strPtr.pointee.length) + Int(b.strPtr.pointee.length)
    guard n <= justStringMaxLength && justMemoryFits(h, n) else { return false }   // the generic path throws
    justDup(b)
    p.pointee = .undefined
    p.pointee = justConcat(h, a, b)                                // consumes a (the local's reference) and b
    return true
}

/// The fused ops' generic exit (see the header). Every arm calls it with the frame state it was entered with.
@inline(never) nonisolated func justFusedSlow(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                              _ locs: UnsafeMutablePointer<JustValue>,
                                              _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
    let argv = fp.pointee.argv
    let code = fp.pointee.code
    let ics = code.pointee.ics
    let fail = (sp: sp, d: 0)
    /// a register-form operand: 0 local, 1 argument, 2 28-bit int
    func rd(_ r: Int32) -> JustValue {
        switch r >> 28 {
        case 0: return locs[Int(r)]
        case 1: return argv[Int(r & 0x0FFF_FFFF)]
        default: return .int((r << 4) >> 4)
        }
    }
    func branch(_ r: Int32, _ sub: Int32, _ off: Int32) -> Int { (r == 1) == (sub & 8 != 0) ? Int(off) : 5 }
    /// the result to `dst` (< 0 = push)
    func deliver(_ r: JustValue, _ dst: Int32, _ d: Int) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
        if dst < 0 { sp.pointee = r; return (sp + 1, d) }
        justFusedStore(h, locs + Int(dst), r); return (sp, d)
    }
    /// ++x / --x on a local (ToNumeric, then ± 1, BigInt-aware)
    func incLoc(_ p: UnsafeMutablePointer<JustValue>, _ dec: Bool) -> Bool {
        let v = p.pointee; justDup(v)
        let r = justUnarySlow(h, dec ? 4 : 3, v)
        justFree(h, v)
        if r.isException { return false }
        justFusedStore(h, p, r); return true
    }
    func double(_ lo: Int32, _ hi: Int32) -> Double {
        Double(bitPattern: UInt64(UInt32(bitPattern: lo)) | UInt64(UInt32(bitPattern: hi)) << 32)
    }

    switch unsafeBitCast(UInt8(truncatingIfNeeded: ip[0]), to: JOp.self) {
    case .incLoc, .decLoc:
        return incLoc(locs + Int(ip[1]), ip[0] & 0xFF == Int32(JOp.decLoc.rawValue)) ? (sp, 2) : fail
    case .addLoc:
        let p = locs + Int(ip[1])
        let r = justFusedArith(h, 0, p.pointee, .int(ip[2]), 0); if r.isException { return fail }
        justFusedStore(h, p, r); return (sp, 3)
    case .arithLocLoc, .arithLocImm, .arithArgImm:
        let a = ip[0] & 0xFF == Int32(JOp.arithArgImm.rawValue) ? argv[Int(ip[2])] : locs[Int(ip[2])]
        let b = ip[0] & 0xFF == Int32(JOp.arithLocLoc.rawValue) ? locs[Int(ip[3])] : JustValue.int(ip[3])
        let r = justFusedArith(h, ip[1], a, b, 0); if r.isException { return fail }
        sp.pointee = r; return (sp + 1, 4)
    case .arithConst:
        let r = justFusedArith(h, ip[1], (sp - 1).pointee, .arith(double(ip[2], ip[3])), 0); if r.isException { return fail }
        justFreeOperand(h, fp, ip, sp - 1); (sp - 1).pointee = r; return (sp, 4)
    case .cmpLocLoc, .cmpLocImm:
        let b = ip[0] & 0xFF == Int32(JOp.cmpLocLoc.rawValue) ? locs[Int(ip[3])] : JustValue.int(ip[3])
        let c = justFusedCompare(h, ip[1], locs[Int(ip[2])], b); if c < 0 { return fail }
        sp.pointee = .bool(c == 1); return (sp + 1, 4)
    case .rbin:
        if ip[1] == 0, ip[5] == 0, ip[2] >= 0, ip[3] == ip[2], justFusedAppendLocal(h, locs + Int(ip[2]), rd(ip[4])) { return (sp, 6) }
        let r = justFusedArith(h, ip[1], rd(ip[3]), rd(ip[4]), ip[5]); if r.isException { return fail }
        return deliver(r, ip[2], 6)
    case .rbinLL, .rbinLK, .rbinAK:
        let op = ip[0] & 0xFF
        let a = op == Int32(JOp.rbinAK.rawValue) ? argv[Int(ip[3])] : locs[Int(ip[3])]
        let b = op == Int32(JOp.rbinLL.rawValue) ? locs[Int(ip[4])] : JustValue.int(ip[4])
        if op == Int32(JOp.rbinLL.rawValue), ip[1] == 0, ip[5] == 0, ip[2] >= 0, ip[3] == ip[2],
           justFusedAppendLocal(h, locs + Int(ip[2]), b) { return (sp, 6) }
        let r = justFusedArith(h, ip[1], a, b, ip[5]); if r.isException { return fail }
        return deliver(r, ip[2], 6)
    case .rcmpBr:
        let c = justFusedCompare(h, ip[1], rd(ip[2]), rd(ip[3])); if c < 0 { return fail }
        return (sp, branch(c, ip[1], ip[4]))
    case .arithLL2L, .arithLI2L:
        let b = ip[0] & 0xFF == Int32(JOp.arithLL2L.rawValue) ? locs[Int(ip[3])] : JustValue.int(ip[3])
        if ip[1] == 0, ip[5] == 0, ip[4] == ip[2], justFusedAppendLocal(h, locs + Int(ip[2]), b) { return (sp, 6) }
        let r = justFusedArith(h, ip[1], locs[Int(ip[2])], b, ip[5]); if r.isException { return fail }
        return deliver(r, ip[4], 6)
    case .incCmpBr:
        let p = locs + Int(ip[1])
        guard incLoc(p, false) else { return fail }
        let c = justFusedCompare(h, ip[3], p.pointee, .int(ip[2])); if c < 0 { return (sp, 0) }
        return (sp, branch(c, ip[3], ip[4]))
    case .cmpLocImmBr, .cmpArgImmBr:
        let v = ip[0] & 0xFF == Int32(JOp.cmpLocImmBr.rawValue) ? locs[Int(ip[1])] : argv[Int(ip[1])]
        let c = justFusedCompare(h, ip[3], v, .int(ip[2])); if c < 0 { return fail }
        return (sp, branch(c, ip[3], ip[4]))
    case .arithLC2L:
        var v = locs[Int(ip[1])]; justDup(v)
        var c = 0
        while c < Int(ip[3]) {
            let o = 4 + 3 * c
            let r = justFusedArith(h, ip[o], v, .arith(double(ip[o + 1], ip[o + 2])), 0)
            justFree(h, v)
            if r.isException { return fail }
            v = r; c &+= 1
        }
        justFusedStore(h, locs + Int(ip[2]), v); return (sp, 10)
    case .arithFF, .arithLF2L:
        // FIX-FUSEDPRIM: a primitive base (string, number, boolean, symbol, BigInt) reads through GetV (receiver =
        // the primitive), as the unfused getLocField does; null / undefined throw the unfused text.
        let isFF = ip[0] & 0xFF == Int32(JOp.arithFF.rawValue)
        func readAny(_ base: JustValue, _ atom: Int32, _ ic: Int32, second: Bool) -> (v: JustValue, own: Bool) {
            if base.isObj { return justFusedReadField(h, base.objPtr, atom, ics + Int(ic)) }
            if base.isUndefinedOrNull {
                return (justThrowAppended(h, .typeError, justJscNotAnObjectBase(h, base),
                                          second ? JustAppender.evaluatingAlt : JustAppender.evaluating, base), true)
            }
            return (justGetV(h, base, UInt32(bitPattern: atom)), true)
        }
        var a: (v: JustValue, own: Bool)
        let b: (v: JustValue, own: Bool)
        if isFF {
            a = readAny(locs[Int(ip[2])], ip[3], ip[4], second: false)
            if a.v.isException { return fail }
            b = readAny(locs[Int(ip[5])], ip[6], ip[7], second: true)
        } else {
            a = (locs[Int(ip[2])], true); justDup(a.v)   // a getter the read runs may overwrite the local
            b = readAny(locs[Int(ip[3])], ip[4], ip[5], second: false)
        }
        defer { if a.own { justFree(h, a.v) } }
        if b.v.isException { return fail }
        let r = justFusedArith(h, ip[1], a.v, b.v, isFF ? 0 : ip[7])
        if b.own { justFree(h, b.v) }
        if r.isException { return fail }
        return isFF ? deliver(r, -1, 8) : deliver(r, ip[6], 8)
    case .thisFieldArith:
        var tv = fp.pointee.thisV
        if !tv.isObj {
            if tv.isUndefinedOrNull && !code.pointee.isStrict { tv = .obj(h.pointee.realmGlobal.unsafelyUnwrapped) }
            else if tv.isUndefinedOrNull { _ = justRaise(h, JustError.notAnObject, ip[0] & 0xFF, tv.bits); return fail }
            else if code.pointee.isStrict {
                // FIX-02: strict code keeps the primitive: GetV, the operator, PutValue (a strict write to a
                // primitive base fails with a TypeError)
                let a = justGetV(h, tv, UInt32(bitPattern: ip[2]))
                if a.isException { return fail }
                let r = justFusedArith(h, ip[1], a, rd(ip[5]), 0)
                justFree(h, a)
                if r.isException { return fail }
                return justSetV(h, tv, UInt32(bitPattern: ip[2]), r, flags: JP.throwFlag) < 0 ? fail : (sp, 6)
            }
            else { tv = justBindSloppyThis(h, fp); if tv.isException { return fail } }   // FIX-02
        }
        let o = tv.objPtr
        let a = justFusedReadField(h, o, ip[2], ics + Int(ip[3]))
        if a.v.isException { return fail }
        let r = justFusedArith(h, ip[1], a.v, rd(ip[5]), 0)
        if a.own { justFree(h, a.v) }
        if r.isException { return fail }
        return justPutFieldMissC(h, o, ip, r, ics + Int(ip[4]), code) ? (sp, 6) : fail
    default:
        _ = justRaise(h, JustError.unsupported, ip[0] & 0xFF, 0); return fail
    }
}

/// The call accumulator's `| 0` destination (`x = f() | 0`) for a non-number result: ToInt32 (BigInt throws, an
/// object's valueOf may run). Consumes `v`; an int or `.exception`.
@inline(never) nonisolated func justFusedToInt32(_ h: JustHeapPtr, _ v: JustValue,
                                                 _ sp: UnsafeMutablePointer<JustValue>, _ fp: UnsafeMutablePointer<JustFrame>) -> JustValue {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
    let r = justUnarySlow(h, 5, v)
    justFree(h, v)
    return r
}
