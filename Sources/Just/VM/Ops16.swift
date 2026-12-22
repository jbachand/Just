// Ops16.swift — PARSE-16: the runtime half of the operator / assignment / literal / template ops the new-AST
// emitter (Compiler/EmitOps*.swift, EmitLiterals*.swift) emits. One cold out-of-line entry, `justOp16`, reached from
// a single arm in VM/JustVM.swift (the hot kernel arms are untouched), plus the slow paths the existing arith /
// compare arms fall into for non-numeric operands (`justBinarySlow`, `justEqSlow`, `justCmpSlow`).
//
// Stack / throw contract (as VM/Iteration.swift): a throwing step returns `(sp, 0)` with the op's operands left on
// the stack exactly as it found them (the unwinder frees them by the handler's depth); otherwise `(sp, advance)`
// with `advance` = 1 + operand words. Ops that may run JS (property keys, getters, ToPrimitive, @@hasInstance)
// publish `h.vmSP` / `h.vmFP` first so a re-entrant `justCall` nests above this activation.

import Foundation

// MARK: - The arith / compare slow paths (called from VM/JustVM.swift's existing arms)

/// A generic binary numeric / string / bigint operation for the non-fast-path operands of `+ - * / % & | ^ << >> >>>`
/// and `**`. `ar`: 0 add, 1 sub, 2 mul, 3 band, 4 bor, 5 bxor, 6 div, 7 mod, 8 shl, 9 sar, 10 shr, 11 pow.
/// `a` / `b` borrowed; returns an owned value or `.exception`.
@inline(never) nonisolated func justBinarySlow(_ h: JustHeapPtr, _ ar: Int32, _ a: JustValue, _ b: JustValue) -> JustValue {
    if ar == 0 {                                                   // `+`: ToPrimitive(default) both, then string or numeric
        if a.isString && b.isString { return justConcat(h, justDupped(a), justDupped(b)) }   // ToPrimitive/ToString = identity
        let pa = justToPrimitive(h, a, .default); if pa.isException { return pa }
        let pb = justToPrimitive(h, b, .default); if pb.isException { justFree(h, pa); return pb }
        if pa.isString || pb.isString {
            let sa = justToString(h, pa); justFree(h, pa)
            if sa.isException { justFree(h, pb); return sa }
            let sb = justToString(h, pb); justFree(h, pb)
            if sb.isException { justFree(h, sa); return sb }
            return justConcat(h, sa, sb)
        }
        defer { justFree(h, pa); justFree(h, pb) }
        let na = justToNumeric(h, pa); if na.isException { return na }   // symbol / undefined / bool / null
        let nb = justToNumeric(h, pb); if nb.isException { justFree(h, na); return nb }
        defer { justFree(h, na); justFree(h, nb) }
        return justNumericBinary(h, 0, na, nb, "addition")
    }
    let na = justToNumeric(h, a); if na.isException { return na }
    let nb = justToNumeric(h, b); if nb.isException { justFree(h, na); return nb }
    defer { justFree(h, na); justFree(h, nb) }
    return justNumericBinary(h, ar, na, nb, justBinOpName(ar))
}

/// Apply `ar` to two primitive numerics (Number or BigInt), already ToNumeric'd. `a`/`b` borrowed.
@inline(never) nonisolated private func justNumericBinary(_ h: JustHeapPtr, _ ar: Int32, _ a: JustValue, _ b: JustValue,
                                                          _ opName: String) -> JustValue {
    if a.isNumber && b.isNumber {
        let x = a.number, y = b.number
        switch ar {
        case 0: return .arith(x + y)
        case 1: return .arith(x - y)
        case 2: return .arith(x * y)
        case 3: return .int(justDoubleToInt32(x) & justDoubleToInt32(y))
        case 4: return .int(justDoubleToInt32(x) | justDoubleToInt32(y))
        case 5: return .int(justDoubleToInt32(x) ^ justDoubleToInt32(y))
        case 6: return .arith(x / y)
        case 7: return .arith(fmod(x, y))
        case 8: return .int(justDoubleToInt32(x) << (UInt32(bitPattern: justDoubleToInt32(y)) & 31))
        case 9: return .int(justDoubleToInt32(x) >> (UInt32(bitPattern: justDoubleToInt32(y)) & 31))
        case 10:
            let u = UInt32(bitPattern: justDoubleToInt32(x)) >> (UInt32(bitPattern: justDoubleToInt32(y)) & 31)
            return u <= UInt32(Int32.max) ? .int(Int32(u)) : .arith(Double(u))
        default: return .arith(JustMathCore.pow(x, y))          // JSC pow (spec: 1 ** NaN = NaN; TEST-14)
        }
    }
    if a.isBigInt && b.isBigInt {
        switch ar {
        case 0: return justBigIntAdd(h, a, b)
        case 1: return justBigIntSub(h, a, b)
        case 2: return justBigIntMul(h, a, b)
        case 3: return justBigIntBitwise(h, .and, a, b)
        case 4: return justBigIntBitwise(h, .or, a, b)
        case 5: return justBigIntBitwise(h, .xor, a, b)
        case 6: return justBigIntDiv(h, a, b)
        case 7: return justBigIntMod(h, a, b)
        case 8: return justBigIntShl(h, a, b)
        case 9: return justBigIntSar(h, a, b)
        case 10: return justThrow(h, .typeError, .bigintUnsignedShift)
        default: return justBigIntPow(h, a, b)
        }
    }
    // One is BigInt, the other a Number (both primitives here). jsc's wording per op (captured):
    if ar == 2 { return justThrow(h, .typeError, .bigintUnaryPlus) }     // `*`: "Conversion from 'BigInt' to 'number'…"
    if ar == 10 && (a.isBigInt || b.isBigInt) { return justThrow(h, .typeError, .bigintUnsignedShift) }
    return justThrow(h, .typeError, "Invalid mix of BigInt and other type in \(opName).")
}

nonisolated private func justBinOpName(_ ar: Int32) -> String {
    switch ar {
    case 1: return "subtraction"
    case 2: return "multiplication"
    case 3: return "bitwise 'and' operation"
    case 4: return "bitwise 'or' operation"
    case 5: return "bitwise 'xor' operation"
    case 6: return "division"
    case 7: return "remainder"
    case 8: return "left shift operation"
    case 9: return "signed right shift operation"        // jsc (TEST-14 fuzz)
    case 10: return "unsigned right shift operation"
    default: return "exponentiation"
    }
}

/// The non-numeric slow path of the unary arms. `kind`: 0 neg, 1 plus (ToNumber), 2 bitnot (`~`), 3 inc, 4 dec,
/// 5 toInt32 (`x | 0`). `v` borrowed; owned result or `.exception`.
@inline(never) nonisolated func justUnarySlow(_ h: JustHeapPtr, _ kind: Int32, _ v: JustValue) -> JustValue {
    if kind == 1 {                                                  // unary `+`: ToNumber (BigInt forbidden)
        if v.isBigInt { return justThrow(h, .typeError, .bigintUnaryPlus) }
        guard let d = justToNumber(h, v) else { return .exception }
        return .arith(d)
    }
    if kind == 5 {                                                  // `x | 0`
        if v.isBigInt { return justThrow(h, .typeError, "Invalid mix of BigInt and other type in bitwise 'or' operation.") }
        guard let d = justToNumber(h, v) else { return .exception }
        return .int(justDoubleToInt32(d))
    }
    let n = justToNumeric(h, v); if n.isException { return n }
    defer { justFree(h, n) }
    if n.isBigInt {
        switch kind {
        case 0: return justBigIntNeg(h, n)
        case 2: return justBigIntNot(h, n)
        case 3: return justBigIntAddInt(h, n, 1)
        default: return justBigIntAddInt(h, n, -1)
        }
    }
    let x = n.number
    switch kind {
    case 0: return .arith(-x)
    case 2: return .int(~justDoubleToInt32(x))
    case 3: return .arith(x + 1)
    default: return .arith(x - 1)
    }
}

/// `==` / `!=` (loose, `strict: false`) and `===` / `!==` (strict) for operands the eq arm could not settle by
/// identity. 1 equal, 0 not, -1 exception. `a`/`b` borrowed.
@inline(never) nonisolated func justEqSlow(_ h: JustHeapPtr, _ strict: Bool, _ a: JustValue, _ b: JustValue) -> Int32 {
    strict ? (justStrictEquals(a, b) ? 1 : 0) : justLooseEquals(h, a, b)
}

/// `< <= > >=` for non-number operands. `sub`: 0 lt, 1 lte, 2 gt, 3 gte. 1 true, 0 false, -1 exception.
/// `a`/`b` borrowed.
@inline(never) nonisolated func justCmpSlow(_ h: JustHeapPtr, _ sub: Int32, _ a: JustValue, _ b: JustValue) -> Int32 {
    switch sub & 3 {
    case 0: let r = justLessThan(h, a, b, leftFirst: true);  return r < 0 ? -1 : (r == 1 ? 1 : 0)
    case 1: let r = justLessThan(h, b, a, leftFirst: false); return r < 0 ? -1 : (r == 0 ? 1 : 0)
    case 2: let r = justLessThan(h, b, a, leftFirst: false); return r < 0 ? -1 : (r == 1 ? 1 : 0)
    default: let r = justLessThan(h, a, b, leftFirst: true);  return r < 0 ? -1 : (r == 0 ? 1 : 0)
    }
}

// MARK: - getByVal (PERF-FORIN)

/// The VM's `getByVal` arm past its inline dense-Array read. `o[key]` with a string key on ordinary levels holding
/// data properties (the for-in body's `o[k]`), or a typed array's int key, is answered here without justOp16's
/// frame: nothing on that path runs JS or throws. Everything else is justGetByValGeneric.
@inline(never)
nonisolated func justGetByValOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                _ locs: UnsafeMutablePointer<JustValue>,
                                _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let key = (sp - 1).pointee, obj = (sp - 2).pointee
    if obj.isObj {
        if key.isString {
            if let v = justGetByStringKeyFast(h, obj.objPtr, key) {
                justFree(h, obj); justFree(h, key); (sp - 2).pointee = v
                return (sp - 1, 1)
            }
        } else if let v = justGetByValFast(h, obj.objPtr, key) {   // PERF-SPREAD / PERF-OBJ (typed arrays)
            justFree(h, obj); justFree(h, key); (sp - 2).pointee = v
            return (sp - 1, 1)
        }
    } else if key.isInt, obj.isString, key.int32 >= 0, UInt32(bitPattern: key.int32) < obj.strPtr.pointee.length {
        // PERF-STRING-METHODS: `s[i]` inside a primitive string is its own code unit (no key atom, no walk)
        let v = justCharString(h, justStringUnitAt(obj.strPtr, Int(key.int32)))
        justFree(h, obj); (sp - 2).pointee = v
        return (sp - 1, 1)
    }
    return justGetByValGeneric(h, fp, sp)
}

/// `getByVal` by the generic algorithm: ToPropertyKey, then [[Get]] (GetV for a primitive base). Operands stay on
/// the stack on a throw (d == 0).
@inline(never)
nonisolated private func justGetByValGeneric(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                             _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
    let key = (sp - 1).pointee, obj = (sp - 2).pointee
    let a: JustAtom
    if key.isInt, key.int32 >= 0 { a = justAtomIntTag | UInt32(key.int32) } else {
        // PARSE-24 (jsc order): a null / undefined base throws before an object key's ToPropertyKey runs.
        if key.isObj, obj.isUndefinedOrNull { _ = justThrowNotAnObject(h, obj); return (sp, 0) }
        a = justToPropertyKey(h, key); if justHasException(h) { return (sp, 0) }
    }
    let v = justGetV(h, obj, a); if v.isException { return (sp, 0) }
    justFree(h, obj); justFree(h, key); (sp - 2).pointee = v
    return (sp - 1, 1)
}

// MARK: - putByVal and the element ops on locals (PERF-TYPED-LOOP)

/// `putByVal`: [obj key val] -> [val?] (`keep`): obj[key] = val. d = 2, or 0 = a throw (operands left on the stack).
/// The caller published vmSP / vmFP.
@inline(__always)
nonisolated private func justPutByValStack(_ h: JustHeapPtr, _ sp0: UnsafeMutablePointer<JustValue>, keep: Bool,
                                           strict: Bool) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    var sp = sp0
    let val = (sp - 1).pointee, key = (sp - 2).pointee, obj = (sp - 3).pointee
    justDup(val)
    if obj.isObj, justPutByValFast(h, obj.objPtr, key, val) {    // PERF-SPREAD (val's copy consumed)
        justFree(h, obj); justFree(h, key)
        if keep { (sp - 3).pointee = val; sp -= 2 } else { justFree(h, val); sp -= 3 }
        return (sp, 2)
    }
    justFree(h, val)
    let a = justToPropertyKey(h, key); if justHasException(h) { return (sp, 0) }   // jsc: the key first
    justDup(val)                                                // the store consumes its copy; the stack keeps val
    let r = justSetV(h, obj, a, val, flags: strict ? JP.throwFlag : 0)
    if r < 0 { return (sp, 0) }
    justFree(h, obj); justFree(h, key)
    if keep { (sp - 3).pointee = val; sp -= 2 } else { justFree(h, val); sp -= 3 }
    return (sp, 2)
}

/// The element ops on locals (evalOp subs `elGet`, `elPut`, `elPutS`: VM/Eval.swift) past justEvalOp's leaf
/// entry: the unfused sequence, replayed. The operands are pushed as `getLoc` pushes them (owned copies: the generic
/// access may run JS that overwrites the local), then the stack op's own code runs. d = 4, or 0 = a throw, with the
/// stack as the op found it.
@inline(never)
nonisolated func justElOpSlow(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                              _ locs: UnsafeMutablePointer<JustValue>,
                              _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let sub = ip[1], b = ip[3]
    let obj = locs[Int(ip[2] & 0xFFFF)], key = locs[Int(ip[2] >> 16)]
    if sub == JustEvalSub.elGet, b >= 0, key.isInt, obj.isObj, obj.objPtr.pointee.classID == JustClass.array.rawValue {
        // The leaf's dense Array read, when the store drops the last reference of the local's old value.
        let f = justElemFastGet(obj.objPtr, UInt32(bitPattern: key.int32))
        if !f.isUninitialized {
            justDup(f)
            let p = locs + Int(b); let old = p.pointee; p.pointee = f; justFree(h, old)
            return (sp, 4)
        }
    }
    justDup(obj); justDup(key)
    switch sub {
    case JustEvalSub.elGet:
        sp[0] = obj; sp[1] = key
        let r = justGetByValOp(h, fp, ip, locs, sp + 2)
        if r.d == 0 { justFree(h, obj); justFree(h, key); return (sp, 0) }
        if b < 0 { return (sp + 1, 4) }
        let p = locs + Int(b); let old = p.pointee; p.pointee = sp[0]; justFree(h, old)
        return (sp, 4)
    case JustEvalSub.elPut:
        let val = locs[Int(b & 0xFFFF)]
        justDup(val)
        sp[0] = obj; sp[1] = key; sp[2] = val
        h.pointee.vmSP = sp + 3; h.pointee.vmFP = fp + 1
        let r = justPutByValStack(h, sp + 3, keep: b >> 16 != 0, strict: fp.pointee.code.pointee.isStrict)
        if r.d == 0 { justFree(h, obj); justFree(h, key); justFree(h, val); return (sp, 0) }
        return (r.sp, 4)
    default:                                                        // elPutS: [v] -> [obj key v]
        let val = (sp - 1).pointee
        (sp - 1).pointee = obj; sp[0] = key; sp[1] = val
        h.pointee.vmSP = sp + 2; h.pointee.vmFP = fp + 1
        let r = justPutByValStack(h, sp + 2, keep: b != 0, strict: fp.pointee.code.pointee.isStrict)
        if r.d == 0 { justFree(h, obj); justFree(h, key); (sp - 1).pointee = val; return (sp, 0) }
        return (r.sp, 4)
    }
}

// MARK: - The one out-of-line op arm

/// PERF-TYPED-LOOP: the entry is a leaf for the stack `putByVal` of a Number at an in-bounds typed array index
/// (`f[i] = Math.sin(x)`): no frame, no call, nothing that runs JS. Everything else tail-calls the body.
@inline(never)
nonisolated func justOp16(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                          _ locs: UnsafeMutablePointer<JustValue>,
                          _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    if UInt8(truncatingIfNeeded: ip[0]) == JOp.putByVal.rawValue {  // [obj key val] -> [val?]
        let val = (sp - 1).pointee, key = (sp - 2).pointee, obj = (sp - 3).pointee
        if key.isInt, obj.isObj, justIsTypedArrayClass(obj.objPtr.pointee.classID) {
            let rc = obj.cellRC
            if rc.pointee != 1, justTAQuickPut(obj.objPtr, key.int32, val) {
                rc.pointee &-= 1                                    // the stack's reference (not the last one)
                if ip[1] != 0 { (sp - 3).pointee = val; return (sp - 2, 2) }
                return (sp - 3, 2)
            }
        }
    }
    return justOp16Body(h, fp, ip, locs, sp)
}

@inline(never)
nonisolated private func justOp16Body(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                      _ locs: UnsafeMutablePointer<JustValue>,
                                      _ sp0: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    var sp = sp0
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
    let strict = fp.pointee.code.pointee.isStrict
    switch unsafeBitCast(UInt8(truncatingIfNeeded: ip[0]), to: JOp.self) {

    case .pushStr:
        sp.pointee = justAtomToValue(h, UInt32(bitPattern: ip[1])); sp += 1; return (sp, 2)

    case .templateObject:
        let result = justTemplateObject(h, fp.pointee.code, Int(ip[1]))
        if result.isException { return (sp, 0) }
        sp.pointee = result; sp += 1; return (sp, 2)

    case .bigintNew:
        let v = justBigIntFromDigitsAtom(h, UInt32(bitPattern: ip[1]))
        if v.isException { return (sp, 0) }
        sp.pointee = v; sp += 1; return (sp, 2)

    case .regexpNew:
        let v = justRegExpLiteral(h, UInt32(bitPattern: ip[1]), UInt32(bitPattern: ip[2]))
        if v.isException { return (sp, 0) }
        sp.pointee = v; sp += 1; return (sp, 3)

    case .toStr:
        let v = (sp - 1).pointee
        let s = justToString(h, v); if s.isException { return (sp, 0) }
        justFree(h, v); (sp - 1).pointee = s; return (sp, 1)

    case .concatStr:
        let b = (sp - 1).pointee, a = (sp - 2).pointee
        let r = justConcat(h, a, b)                                 // consumes a, b (OOM is uncatchable)
        if r.isException { sp -= 2; return (sp, 0) }
        sp -= 1; (sp - 1).pointee = r; return (sp, 1)

    case .powOp:
        let b = (sp - 1).pointee, a = (sp - 2).pointee
        let r = (a.isNumber && b.isNumber) ? JustValue.arith(JustMathCore.pow(a.number, b.number)) : justBinarySlow(h, 11, a, b)
        if r.isException { return (sp, 0) }
        justFreeOperand(h, fp, ip, sp - 2); justFreeOperand(h, fp, ip, sp - 1); sp -= 1; (sp - 1).pointee = r; return (sp, 1)

    case .binSlow:
        if ip[1] >= JustStrChainSub.base {                         // PERF-STRINGS: a string chain / template step
            guard let nsp = justStrChainStep(h, sp, locs, ip[1]) else { return (sp, 0) }
            return (nsp, 2)
        }                                                          // (justLoop calls justStrChainStep directly)
        let b = (sp - 1).pointee, a = (sp - 2).pointee
        let r = justBinarySlow(h, ip[1], a, b)
        if r.isException { return (sp, 0) }
        justFreeOperand(h, fp, ip, sp - 2); justFreeOperand(h, fp, ip, sp - 1); sp -= 1; (sp - 1).pointee = r; return (sp, 2)

    case .inOp:
        let obj = (sp - 1).pointee, key = (sp - 2).pointee          // `key in obj`
        guard obj.isObj else {
            _ = justThrowAppended(h, .typeError, justJscValueDescription(h, obj) + " is not an Object.", JustAppender.inOperator, obj)
            return (sp, 0)
        }
        let f = justHasByValFast(h, obj.objPtr, key)                // PERF-SPREAD
        if f >= 0 { justFree(h, obj); justFree(h, key); sp -= 1; (sp - 1).pointee = .bool(f == 1); return (sp, 1) }
        let a = justToPropertyKey(h, key); if justHasException(h) { return (sp, 0) }
        let r = justHas(h, obj.objPtr, a); if r < 0 { return (sp, 0) }
        justFree(h, obj); justFree(h, key); sp -= 1; (sp - 1).pointee = .bool(r == 1); return (sp, 1)

    case .instOf:
        let target = (sp - 1).pointee, val = (sp - 2).pointee       // `val instanceof target`
        // PERF-INSTANCEOF: a function target whose @@hasInstance is still Function.prototype's and whose `prototype`
        // is a plain data property is answered from the site's two caches; -2 = anything else, the full operator.
        var r = justICInstanceOf(h, val, target, fp.pointee.code.pointee.ics + Int(ip[1]))
        if r == -2 { r = justInstanceOf(h, val, target, appended: true); if r < 0 { return (sp, 0) } }
        justFree(h, val); justFree(h, target); sp -= 1; (sp - 1).pointee = .bool(r == 1); return (sp, 2)

    case .typeofOp:
        let v = (sp - 1).pointee
        let s = justTypeofString(h, v); justFree(h, v); (sp - 1).pointee = s; return (sp, 1)

    case .typeofVar:                                                // only unresolvable names suppress the error
        let name = UInt32(bitPattern: ip[1])
        let lex = h.pointee.realm.pointee.globalLex
        let index = justShapeFind(lex.pointee.shape, name)
        let v: JustValue
        if index >= 0 {
            let value = justSlot(lex, Int(index)).pointee
            if value.isUninitialized {
                _ = justRaise(h, JustError.tdz, 0, UInt64(name))
                return (sp, 0)
            }
            v = justDupped(value)
        } else {
            v = justGet(h, h.pointee.realmGlobal.unsafelyUnwrapped, name)
        }
        if v.isException { return (sp, 0) }
        sp.pointee = justTypeofString(h, v); justFree(h, v); sp += 1; return (sp, 3)

    case .getByVal:                                                 // (justLoop calls justGetByValOp directly)
        return justGetByValOp(h, fp, ip, locs, sp)

    case .getByVal2:                                                // [obj key] -> [obj val]: keep the receiver
        let key = (sp - 1).pointee, obj = (sp - 2).pointee
        if obj.isObj, let v = justGetByValFast(h, obj.objPtr, key) {   // PERF-SPREAD
            justFree(h, key); (sp - 1).pointee = v; return (sp, 1)
        }
        let a: JustAtom
        if key.isInt, key.int32 >= 0 { a = justAtomIntTag | UInt32(key.int32) } else {
            // PARSE-24 (jsc order): a null / undefined base throws before an object key's ToPropertyKey runs.
            if key.isObj, obj.isUndefinedOrNull { _ = justThrowNotAnObject(h, obj); return (sp, 0) }
            a = justToPropertyKey(h, key); if justHasException(h) { return (sp, 0) }
        }
        let v = justGetV(h, obj, a); if v.isException { return (sp, 0) }
        justFree(h, key); (sp - 1).pointee = v; return (sp, 1)

    case .putByVal:
        return justPutByValStack(h, sp, keep: ip[1] != 0, strict: strict)

    case .defineByVal:                                              // [obj key val] -> [obj]: CreateDataProperty
        let val = (sp - 1).pointee, key = (sp - 2).pointee, obj = (sp - 3).pointee
        let a = justToPropertyKey(h, key); if justHasException(h) { return (sp, 0) }
        _ = justDefineValue(h, obj.objPtr, a, val, flags: JP.cwe)   // consumes val
        justFree(h, key); sp -= 2; return (sp, 1)

    case .delField:
        let obj = (sp - 1).pointee
        let r = justDeleteOn(h, obj, UInt32(bitPattern: ip[1]), strict: strict); if r < 0 { return (sp, 0) }
        justFree(h, obj); (sp - 1).pointee = .bool(r == 1); return (sp, 2)

    case .delByVal:
        let key = (sp - 1).pointee, obj = (sp - 2).pointee
        let a = justToPropertyKey(h, key); if justHasException(h) { return (sp, 0) }
        let r = justDeleteOn(h, obj, a, strict: strict); if r < 0 { return (sp, 0) }
        justFree(h, obj); justFree(h, key); sp -= 1; (sp - 1).pointee = .bool(r == 1); return (sp, 1)

    case .delVar:
        let realm = h.pointee.realm
        let name = UInt32(bitPattern: ip[1])
        let r: Int32
        if justShapeFind(realm.pointee.globalLex.pointee.shape, name) >= 0 {
            r = 0
        } else {
            r = justDelete(h, realm.pointee.global, name, flags: 0)
        }
        if r < 0 { return (sp, 0) }
        sp.pointee = .bool(r == 1); sp += 1; return (sp, 2)

    case .arrayLit:
        let n = Int(ip[1])
        let arr = justNewArrayFrom(h, sp - n, n, consume: true)
        sp -= n; sp.pointee = arr; sp += 1; return (sp, 2)

    case .newTargetOp:
        if fp.pointee.flags & JustCallFlags.ctor != 0, let f = fp.pointee.fn {
            sp.pointee = justDupped(.obj(f))
        } else { sp.pointee = .undefined }
        sp += 1; return (sp, 1)

    case .setProtoLit:                                             // [obj proto] -> [obj]: `{ __proto__: proto }`
        let proto = (sp - 1).pointee, obj = (sp - 2).pointee
        if proto.isObj || proto.isNull { _ = justSetPrototypeOf(h, obj.objPtr, proto, throwOnFail: false) }
        justFree(h, proto); sp -= 1; return (sp, 1)

    default:
        return (sp, 0)
    }
}

// MARK: PERF-STRINGS: string chains and templates (`binSlow sub`, sub >= JustStrChainSub.base)

/// `binSlow` operand values >= `base` are string-chain steps, not binary operators. The emitter uses them for a
/// left-nested `+` chain whose accumulator is known to be a string (it starts with a string or template literal)
/// and for every template-literal substitution / quasi: [acc b] -> [acc ⊕ S(b)], where S = ToString(ToPrimitive(b,
/// default)) (`prim`, the `+` operator) or ToString(b) (`str`, a template). `last` marks the chain's final step.
/// Both operands are owned (the op is not borrow-tolerant): the accumulator is a temporary nobody else holds, so it
/// is appended in place with geometric room (its spare capacity is kept only while more steps follow).
/// `lit | atom << 1 | last` appends a string literal's atom straight from the atom table: [acc] -> [acc ⊕ atom]
/// (pops 1, pushes 1; the emitter fuses `pushStr atom; binSlow` into it for non-index atoms below 2^29).
nonisolated enum JustStrChainSub {
    static let base: Int32 = 64
    static let prim: Int32 = 64, str: Int32 = 66   // + 1 = the chain's last step
    static let last: Int32 = 1
    static let lit: Int32 = 0x4000_0000
    static let maxLitAtom: UInt32 = 1 << 29
    /// A dynamic append followed immediately by a literal. Bits 0 and 1 carry last and ToString mode.
    static let withSuffix: Int32 = 0x1000_0000
    static let suffixAtomLimit: Int32 = 1 << 26
    /// `appendLoc | slot`: `L += <string chain / template>` for a plain local L, followed by `putLoc` / `setLoc L`:
    /// [a b] -> [a + b] with b a string. When `a` is L's current string (rc 2: the local's reference and this dup),
    /// the local's reference is taken over (L = undefined until the store that follows), so the accumulator is
    /// appended in place instead of becoming a rope node per append.
    static let appendLoc: Int32 = 0x2000_0000
    static let maxSlot: Int32 = 0x03FF_FFFF
    /// PERF-STRAPPEND-DIRECT. `appendLoc | appendLocBegin | slot`, right after `getLoc L`: [a] -> [marker acc]. The
    /// chain steps that follow append to acc and the closing `appendLoc | slot` sees the marker (the uninitialized
    /// value, which no load can produce) and keeps acc. With `appendLocDirect` (the emitter proved nothing can
    /// observe L before the store: JustEmitter.strAppendDirect) acc is L's own string, taken over as appendLoc does,
    /// or a private copy of a short shared one; the pieces are then written once, into their final place. Otherwise
    /// (a non-string, a rope or a long shared string in L, a memory limit, or no `appendLocDirect`) the result is
    /// [a ""]: the chain builds a fresh string and the closing appendLoc joins the two as before.
    static let appendLocBegin: Int32 = 0x0800_0000
    static let appendLocDirect: Int32 = 0x0400_0000
    static let maxBeginSlot: Int32 = 0x03FF_FFFF
    static let directCopyMax = 256
}

/// One chain step at the top of the stack; nil = a pending throw (the operands left on the stack, owned).
@inline(never) nonisolated func justStrChainStep(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>,
                                                 _ locs: UnsafeMutablePointer<JustValue>,
                                                 _ sub: Int32) -> UnsafeMutablePointer<JustValue>? {
    if sub & JustStrChainSub.lit == 0 && sub & JustStrChainSub.appendLoc != 0 {
        if sub & JustStrChainSub.appendLocBegin != 0 { return justStrChainBegin(h, sp, locs, sub) }
        let a = (sp - 2).pointee, b = (sp - 1).pointee           // both owned; b is a string (the emitter's chain)
        if a.isUninitialized {                                   // PERF-STRAPPEND-DIRECT: b is the whole value
            if b.strPtr.pointee.length == 0 { justFree(h, b); (sp - 2).pointee = justEmptyString(h) }
            else { (sp - 2).pointee = b }
            (sp - 1).pointee = .undefined
            return sp - 1
        }
        let r: JustValue
        if a.isString {
            let pa = a.strPtr, l = locs + Int(sub & JustStrChainSub.maxSlot)
            if pa.pointee.rc == 2 && l.pointee.bits == a.bits && pa.pointee.flags & JustStringFlag.interned == 0
                && Int(pa.pointee.length) + Int(b.strPtr.pointee.length) <= justStringMaxLength {
                l.pointee = .undefined; pa.pointee.rc = 1          // the store right after this op refills L
            }
            r = justConcat(h, a, b)                                // consumes both
            if r.isException { (sp - 2).pointee = .undefined; (sp - 1).pointee = .undefined; return nil }
        } else {
            r = justBinarySlow(h, 0, a, b)
            if r.isException { return nil }
            justFree(h, a); justFree(h, b)
        }
        (sp - 2).pointee = r
        return sp - 1
    }
    let last = sub & JustStrChainSub.last != 0
    if sub & JustStrChainSub.lit != 0 {
        let c = justAtomStringCell(h, UInt32((sub & ~JustStrChainSub.lit) >> 1)).unsafelyUnwrapped   // emitter: string atom
        let pa = (sp - 1).pointee.strPtr
        if pa.pointee.rc == 1 && pa.pointee.kind == JustStringKind.latin1 && pa.pointee.flags & JustStringFlag.interned == 0
            && c.pointee.kind == JustStringKind.latin1 && h.pointee.memoryLimit == 0 {
            // PERF-STRAPPEND-DIRECT: a uniquely held Latin-1 accumulator with room takes the literal in place.
            let la = Int(pa.pointee.length), lc = Int(c.pointee.length)
            if la + lc <= Int(pa.pointee.capacity) {
                if lc != 0 {
                    justCopyLatin1Short(justStringData(pa).assumingMemoryBound(to: UInt8.self) + la,
                                        UnsafePointer(justStringData(c).assumingMemoryBound(to: UInt8.self)), lc)
                    pa.pointee.length = UInt32(la + lc)
                    pa.pointee.flags &= ~(JustStringFlag.hashValid | JustStringFlag.indexChecked)
                    pa.pointee.atom = 0
                }
                return sp
            }
        }
        let r = justStrChainAppend(h, (sp - 1).pointee, justStringCellUnits(c), .string(c), last)
        if r.isException { (sp - 1).pointee = .undefined; return nil }
        (sp - 1).pointee = r
        return sp
    }
    if sub & JustStrChainSub.withSuffix != 0 { return justStrChainWithSuffix(h, sp, locs, sub) }
    let b = (sp - 1).pointee, a = (sp - 2).pointee
    var r: JustValue
    if b.isInt {
        var buf: (UInt64, UInt64) = (0, 0)
        r = withUnsafeMutableBytes(of: &buf) { raw -> JustValue in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            let n = justWriteInt32(b.int32, p)
            return justStrChainAppend(h, a, JustCodeUnits(latin1: UnsafePointer(p), utf16: nil, count: n), nil, last)
        }
    } else {
        var s = b
        if !b.isString {
            if sub & ~JustStrChainSub.last == JustStrChainSub.prim && b.isObj {
                let p = justToPrimitive(h, b, .default); if p.isException { return nil }
                s = justToString(h, p); justFree(h, p)
            } else {
                s = justToString(h, b)
            }
            if s.isException { return nil }
            justFree(h, b)
            (sp - 1).pointee = s                                    // owned from here on, whatever happens next
        }
        r = justStrChainAppend(h, a, justStringCellUnits(s.strPtr), s, last)
        justFree(h, s)
    }
    if r.isException { (sp - 2).pointee = .undefined; (sp - 1).pointee = .undefined; return nil }   // both consumed
    (sp - 2).pointee = r
    return sp - 1
}

/// PERF-STRAPPEND-DIRECT: `appendLoc | appendLocBegin [| appendLocDirect] | slot` (see JustStrChainSub).
nonisolated private func justStrChainBegin(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>,
                                           _ locs: UnsafeMutablePointer<JustValue>, _ sub: Int32) -> UnsafeMutablePointer<JustValue>? {
    let a = (sp - 1).pointee                                     // owned (the `getLoc L` before this op)
    if sub & JustStrChainSub.appendLocDirect != 0 && a.isString {
        let pa = a.strPtr
        if pa.pointee.kind != JustStringKind.rope {
            let l = locs + Int(sub & JustStrChainSub.maxBeginSlot)
            if pa.pointee.rc == 2 && l.pointee.bits == a.bits && pa.pointee.flags & JustStringFlag.interned == 0 {
                l.pointee = .undefined; pa.pointee.rc = 1          // the store after the chain refills L
                (sp - 1).pointee = .uninitialized
                sp.pointee = a
                return sp + 1
            }
            let n = Int(pa.pointee.length)
            if n <= JustStrChainSub.directCopyMax && h.pointee.memoryLimit == 0 {
                // A short shared / interned string (the usual `var s = ""` start): a private copy with room.
                let c = justAllocString(h, kind: pa.pointee.kind, n, capacity: max(64, n * 2))
                justCopyUnits(into: c, at: 0, from: pa, n)
                justFree(h, a)
                (sp - 1).pointee = .uninitialized
                sp.pointee = .string(c)
                return sp + 1
            }
        }
    }
    sp.pointee = justEmptyString(h)
    return sp + 1
}

/// `acc + value + literal`. The common string/int cases can copy both tails into the same storage.
nonisolated private func justStrChainWithSuffix(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>,
                                                _ locs: UnsafeMutablePointer<JustValue>, _ sub: Int32) -> UnsafeMutablePointer<JustValue>? {
    let a = (sp - 2).pointee, b = (sp - 1).pointee
    let atom = (sub & ~JustStrChainSub.withSuffix) >> 2
    let pa = a.strPtr
    if pa.pointee.rc == 1 && pa.pointee.kind == JustStringKind.latin1 && pa.pointee.flags & JustStringFlag.interned == 0
        && h.pointee.memoryLimit == 0 {
        // PERF-STRAPPEND-DIRECT: a uniquely held Latin-1 accumulator with room for an int or a flat Latin-1 string and
        // a Latin-1 literal takes both in place (the int's digits are written where they belong).
        let suffix = justAtomStringCell(h, UInt32(atom)).unsafelyUnwrapped
        if suffix.pointee.kind == JustStringKind.latin1 {
            let la = Int(pa.pointee.length), ls = Int(suffix.pointee.length), cap = Int(pa.pointee.capacity)
            let d = justStringData(pa).assumingMemoryBound(to: UInt8.self) + la
            var lb = -1
            if b.isInt {
                if la + 11 + ls <= cap { lb = justWriteInt32(b.int32, d) }
            } else if b.isString {
                let pb = b.strPtr
                if pb.pointee.kind == JustStringKind.latin1 {
                    let m = Int(pb.pointee.length)
                    if la + m + ls <= cap {
                        justCopyLatin1Short(d, UnsafePointer(justStringData(pb).assumingMemoryBound(to: UInt8.self)), m)
                        lb = m
                        justFree(h, b)
                    }
                }
            }
            if lb >= 0 {
                justCopyLatin1Short(d + lb, UnsafePointer(justStringData(suffix).assumingMemoryBound(to: UInt8.self)), ls)
                if lb + ls != 0 {
                    pa.pointee.length = UInt32(la + lb + ls)
                    pa.pointee.flags &= ~(JustStringFlag.hashValid | JustStringFlag.indexChecked)
                    pa.pointee.atom = 0
                }
                return sp - 1
            }
        }
    }
    if pa.pointee.kind == JustStringKind.latin1 && h.pointee.memoryLimit == 0
        && (b.isInt || (b.isString && b.strPtr.pointee.kind == JustStringKind.latin1)) {
        // The same three Latin-1 pieces without room (or with a shared / literal prefix, as in `"<li>" + x + "</li>"`):
        // one new cell, each piece copied once. A long shared prefix is left to the rope rules below.
        let la = Int(pa.pointee.length)
        let suffix = justAtomStringCell(h, UInt32(atom)).unsafelyUnwrapped
        if suffix.pointee.kind == JustStringKind.latin1
            && ((pa.pointee.rc == 1 && pa.pointee.flags & JustStringFlag.interned == 0) || la <= 1024) {
            let ls = Int(suffix.pointee.length)
            let lbMax = b.isInt ? 11 : Int(b.strPtr.pointee.length)
            let upper = la + lbMax + ls
            if upper > la && upper <= justStringMaxLength {
                let capacity = sub & JustStrChainSub.last != 0 ? upper : max(64, upper + min(upper, justStringMaxLength - upper))
                let dst = justAllocString(h, kind: JustStringKind.latin1, upper, capacity: capacity)
                let d = justStringData(dst).assumingMemoryBound(to: UInt8.self)
                justCopyLatin1Short(d, UnsafePointer(justStringData(pa).assumingMemoryBound(to: UInt8.self)), la)
                var lb = lbMax
                if b.isInt {
                    lb = justWriteInt32(b.int32, d + la)
                } else {
                    justCopyLatin1Short(d + la, UnsafePointer(justStringData(b.strPtr).assumingMemoryBound(to: UInt8.self)), lb)
                    justFree(h, b)
                }
                justCopyLatin1Short(d + la + lb, UnsafePointer(justStringData(suffix).assumingMemoryBound(to: UInt8.self)), ls)
                dst.pointee.length = UInt32(la + lb + ls)
                justFree(h, a)
                (sp - 2).pointee = .string(dst)
                return sp - 1
            }
        }
    }
    let unique = pa.pointee.rc == 1 && pa.pointee.kind != JustStringKind.rope && pa.pointee.flags & JustStringFlag.interned == 0
    if h.pointee.memoryLimit == 0 && (b.isInt || b.isString) && (unique || pa.pointee.length <= 1024) {
        let suffix = justAtomStringCell(h, UInt32(atom)).unsafelyUnwrapped
        let room = justStringMaxLength - Int(pa.pointee.length) - Int(suffix.pointee.length)
        if (b.isInt ? 11 : Int(b.strPtr.pointee.length)) <= room {
            let last = sub & JustStrChainSub.last != 0
            let tail = justStringCellUnits(suffix)
            let r: JustValue
            if b.isInt {
                var buf: (UInt64, UInt64) = (0, 0)
                r = withUnsafeMutableBytes(of: &buf) { bytes in
                    let p = bytes.bindMemory(to: UInt8.self).baseAddress!
                    let n = justWriteInt32(b.int32, p)
                    return justStrChainCopyPair(h, pa, JustCodeUnits(latin1: UnsafePointer(p), utf16: nil, count: n), tail, unique, last)
                }
            } else {
                r = justStrChainCopyPair(h, pa, justStringCellUnits(b.strPtr), tail, unique, last)
                justFree(h, b)
            }
            (sp - 2).pointee = r
            return sp - 1
        }
    }
    // Preserve the original sequence of conversions, rope decisions and memory-limit checks.
    let mode = sub & 2 == 0 ? JustStrChainSub.prim : JustStrChainSub.str
    guard let mid = justStrChainStep(h, sp, locs, mode) else { return nil }
    mid.pointee = .undefined    // unwinding still sees the original stack height if the literal append throws
    return justStrChainStep(h, mid, locs, JustStrChainSub.lit | atom << 1 | (sub & JustStrChainSub.last))
}

/// The caller has checked the combined length and kept a reference to each source until both copies finish.
nonisolated private func justStrChainCopyPair(_ h: JustHeapPtr, _ prefix: JustStrPtr, _ value: JustCodeUnits,
                                              _ tail: JustCodeUnits, _ unique: Bool, _ last: Bool) -> JustValue {
    let start = Int(prefix.pointee.length)
    let middle = start + value.count, end = middle + tail.count
    if end == start { return .string(prefix) }
    let first = justStringFlatCell(prefix)
    let wide = first.pointee.kind == JustStringKind.utf16 || value.latin1 == nil || tail.latin1 == nil
    let dst: JustStrPtr
    if unique && end <= Int(prefix.pointee.capacity) && (!wide || prefix.pointee.kind == JustStringKind.utf16) {
        dst = prefix
        dst.pointee.length = UInt32(end)
        dst.pointee.flags &= ~(JustStringFlag.hashValid | JustStringFlag.indexChecked)
        dst.pointee.atom = 0
    } else {
        let capacity = last ? end : max(64, end + min(end, justStringMaxLength - end))
        dst = justAllocString(h, kind: wide ? JustStringKind.utf16 : JustStringKind.latin1, end, capacity: capacity)
        if !wide {
            justCopyLatin1Short(justStringData(dst).assumingMemoryBound(to: UInt8.self),
                                UnsafePointer(justStringData(first).assumingMemoryBound(to: UInt8.self)), start)
        } else {
            justCopyUnits(into: dst, at: 0, from: first, start)
        }
    }
    justStrChainCopy(dst, start, value)
    justStrChainCopy(dst, middle, tail)
    if dst != prefix { justFree(h, .string(prefix)) }
    return .string(dst)
}

/// Consumes the string `a`; appends `u` (borrowed; `bv` its string value when it has one, for the rope fallback).
nonisolated func justStrChainAppend(_ h: JustHeapPtr, _ a: JustValue, _ u: JustCodeUnits, _ bv: JustValue?,
                                    _ last: Bool) -> JustValue {
    let pa = a.strPtr
    let la = Int(pa.pointee.length), lb = u.count
    if lb == 0 { return a }
    let n = la + lb
    if n > justStringMaxLength { justFree(h, a); return justThrow(h, .rangeError, "Out of memory") }
    if h.pointee.memoryLimit != 0 && !justMemoryFits(h, n) { justFree(h, a); return justThrowOutOfMemory(h) }
    let bWide = u.latin1 == nil
    if pa.pointee.kind != JustStringKind.rope && pa.pointee.rc == 1 && pa.pointee.flags & JustStringFlag.interned == 0 {
        if n <= Int(pa.pointee.capacity) && !(bWide && pa.pointee.kind == JustStringKind.latin1) {
            justStrChainCopy(pa, la, u)
            pa.pointee.length = UInt32(n)
            pa.pointee.flags &= ~(JustStringFlag.hashValid | JustStringFlag.indexChecked)
            pa.pointee.atom = 0
            return a
        }
        let kind = (bWide || pa.pointee.kind == JustStringKind.utf16) ? JustStringKind.utf16 : JustStringKind.latin1
        let c = justAllocString(h, kind: kind, n, capacity: last ? n : min(max(n * 2, 64), justStringMaxLength))
        justCopyUnits(into: c, at: 0, from: pa, la)
        justStrChainCopy(c, la, u)
        justReleaseFlat(h, pa)
        return .string(c)
    }
    // A shared / interned / rope accumulator: a fresh flat cell, unless it is big (then a rope keeps it O(1)).
    if la > 1024, let bv = bv {
        return justConcat(h, a, justDupped(bv))
    }
    let fa = justStringFlatCell(pa)
    let kind = (bWide || fa.pointee.kind == JustStringKind.utf16) ? JustStringKind.utf16 : JustStringKind.latin1
    let c = justAllocString(h, kind: kind, n, capacity: last ? n : min(max(n * 2, 64), justStringMaxLength))
    justCopyUnits(into: c, at: 0, from: fa, la)
    justStrChainCopy(c, la, u)
    justFree(h, a)
    return .string(c)
}

/// PERF-APPEND-VALUE: flat Latin-1 `b` onto flat Latin-1 `a` when `a` has the room. The caller has checked that
/// nothing but the accumulating local (and its copy on the stack) holds `a` and that it is not interned. No
/// allocation, so no accounting and no limit to check. false = nothing changed.
@inline(__always) nonisolated func justAppendLatin1InRoom(_ pa: JustStrPtr, _ pb: JustStrPtr) -> Bool {
    guard pa.pointee.kind == JustStringKind.latin1, pb.pointee.kind == JustStringKind.latin1 else { return false }
    let la = Int(pa.pointee.length), lb = Int(pb.pointee.length)
    guard la + lb <= Int(pa.pointee.capacity) else { return false }
    justCopyLatin1Short(justStringData(pa).assumingMemoryBound(to: UInt8.self) + la,
                        UnsafePointer(justStringData(pb).assumingMemoryBound(to: UInt8.self)), lb)
    pa.pointee.length = UInt32(la + lb)
    pa.pointee.flags &= ~(JustStringFlag.hashValid | JustStringFlag.indexChecked)
    pa.pointee.atom = 0
    return true
}

/// `n` Latin-1 units from `src` to `dst` (not overlapping). The pieces of a chain are mostly a few bytes long: up to
/// 16 they are moved as two overlapping words, both inside [0, n), instead of a call to memcpy or a byte loop.
@inline(__always) nonisolated func justCopyLatin1Short(_ dst: UnsafeMutablePointer<UInt8>, _ src: UnsafePointer<UInt8>, _ n: Int) {
    let s = UnsafeRawPointer(src), d = UnsafeMutableRawPointer(dst)
    if n > 16 { memcpy(d, s, n) }
    else if n >= 8 {
        let lo = s.loadUnaligned(as: UInt64.self), hi = s.loadUnaligned(fromByteOffset: n - 8, as: UInt64.self)
        d.storeBytes(of: lo, as: UInt64.self)
        d.storeBytes(of: hi, toByteOffset: n - 8, as: UInt64.self)
    } else if n >= 4 {
        let lo = s.loadUnaligned(as: UInt32.self), hi = s.loadUnaligned(fromByteOffset: n - 4, as: UInt32.self)
        d.storeBytes(of: lo, as: UInt32.self)
        d.storeBytes(of: hi, toByteOffset: n - 4, as: UInt32.self)
    } else {
        var i = 0
        while i < n { dst[i] = src[i]; i += 1 }
    }
}

/// Writes `u` into flat `dst` at unit offset `at` (dst is at least as wide as u).
@inline(__always) nonisolated private func justStrChainCopy(_ dst: JustStrPtr, _ at: Int, _ u: JustCodeUnits) {
    let d = justStringData(dst)
    if let l = u.latin1 {
        if dst.pointee.kind == JustStringKind.latin1 {
            let d8 = d.assumingMemoryBound(to: UInt8.self) + at
            justCopyLatin1Short(d8, l, u.count)
        } else {
            let d16 = d.assumingMemoryBound(to: UInt16.self) + at
            for i in 0..<u.count { d16[i] = UInt16(l[i]) }
        }
    } else {
        memcpy(d.assumingMemoryBound(to: UInt16.self) + at, u.utf16!, u.count * 2)
    }
}

// MARK: PERF-STRCAT: `L = L + "lit"` (classOp strAppend)

/// `classOp strAppend L atom` (Lower/JustPasses.swift fuses `getLoc L; pushStr atom; add; putLoc L`, which also covers
/// `L += "lit"`). The local's reference MOVES into justConcat, so a uniquely held accumulator (rc == 1) is appended in
/// place (CORE-03) instead of growing a rope node per iteration; the generic path (`+` through the borrowed local)
/// dup'd it to rc 2 first. A non-string local, or a result past the length / memory limit, takes the generic `+`
/// (ToPrimitive may run JS; the throw leaves the local as it was). No stack operands. vmSP/vmFP published by the caller.
/// The no-allocation case: a uniquely held flat accumulator with room for the literal's units (what
/// justAppendInPlace does first). false = take `justStrAppendLocal`. Runs no JS, frees nothing.
@inline(__always) nonisolated func justStrAppendFast(_ h: JustHeapPtr, _ locs: UnsafeMutablePointer<JustValue>,
                                                     _ l: Int32, _ atom: Int32) -> Bool {
    let a = locs[Int(l)]
    guard a.isString, let bc = justAtomStringCell(h, JustAtom(bitPattern: atom)) else { return false }
    let pa = a.strPtr
    let la = Int(pa.pointee.length), lb = Int(bc.pointee.length), n = la + lb
    guard pa.pointee.kind != JustStringKind.rope && pa.pointee.rc == 1 && pa.pointee.flags & JustStringFlag.interned == 0
        && n <= Int(pa.pointee.capacity) && !(bc.pointee.kind == JustStringKind.utf16 && pa.pointee.kind == JustStringKind.latin1)
    else { return false }
    if pa.pointee.kind == JustStringKind.latin1 && lb <= 8 {     // short literal: no memcpy call
        let d = justStringData(pa).assumingMemoryBound(to: UInt8.self) + la
        let s = justStringData(bc).assumingMemoryBound(to: UInt8.self)
        for i in 0..<lb { d[i] = s[i] }
    } else { justCopyUnits(into: pa, at: la, from: bc, lb) }
    pa.pointee.length = UInt32(n)
    pa.pointee.flags &= ~(JustStringFlag.hashValid | JustStringFlag.indexChecked)
    pa.pointee.atom = 0
    return true
}

@inline(never) nonisolated func justStrAppendLocal(_ h: JustHeapPtr, _ locs: UnsafeMutablePointer<JustValue>,
                                                   _ l: Int32, _ atom: Int32) -> Bool {
    let p = locs + Int(l)
    let a = p.pointee
    let b = justAtomToValue(h, UInt32(bitPattern: atom))          // owned (an immortal atom cell, rc + 1)
    if a.isString && b.isString {
        let n = Int(a.strPtr.pointee.length) + Int(b.strPtr.pointee.length)
        if n <= justStringMaxLength && justMemoryFits(h, n) {     // justConcat cannot throw past these checks
            p.pointee = .undefined
            // A shared short prefix cannot grow in place. Seed a private flat accumulator
            // on this local append before it turns into a long chain of ropes.
            let left = a.strPtr
            if n >= justRopeMinLength && n <= 256 && left.pointee.length != 0 && b.strPtr.pointee.length != 0
                && left.pointee.kind != JustStringKind.rope
                && (left.pointee.rc != 1 || left.pointee.flags & JustStringFlag.interned != 0) {
                p.pointee = .string(justFlatCopyConcat(h, left, b.strPtr, n))
                justFree(h, a)
                justFree(h, b)
            } else {
                p.pointee = justConcat(h, a, b)
            }
            return true
        }
    }
    let r = justFusedArith(h, 0, a, b, 0)
    justFree(h, b)
    if r.isException { return false }
    let old = p.pointee; p.pointee = r; justFree(h, old)
    return true
}

// MARK: Cold slow-path arms for the numeric fast-path ops (strings / BigInt / objects)
//
// These are @inline(never) so the hot arms in `justLoop` keep the register allocation they had before PARSE-16 (the
// PERF-1 lesson: inline cold code in an arm spills the loop's registers). Each takes the live `sp`, operates in place,
// and returns the new `sp` (nil = a pending throw, operands left on the stack for `justUnwind`).

/// Frees operand `p` unless the borrow pass left it borrowed at this op (the op's EH borrow mark; depths counted from
/// the frame's operand base). The slow arms below consume operands the fast arms never had to free.
@inline(__always) nonisolated func justFreeOperand(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                                   _ ip: UnsafePointer<Int32>, _ p: UnsafeMutablePointer<JustValue>) {
    let v = p.pointee
    guard v.isCell else { return }
    if v.cellRC.pointee >= 0x2000_0000 { return }                   // PERF-SPREAD: immortal (atom / table cell)
    let code = fp.pointee.code
    let mask = justBorrowMask(code.pointee.eh, Int32(ip - UnsafePointer(code.pointee.ops)))
    if mask != 0 {
        let d = p - (fp.pointee.locs + Int(code.pointee.varCount))
        if d >= 0 && d < justBorrowMaskDepth && mask & (1 << UInt32(d)) != 0 { return }
    }
    justFree(h, v)
}

@inline(never) nonisolated func justSlowBin(_ h: JustHeapPtr, _ ar: Int32, _ sp: UnsafeMutablePointer<JustValue>, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>) -> UnsafeMutablePointer<JustValue>? {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1            // ToPrimitive / valueOf may re-enter: nest above
    let b = (sp - 1).pointee, a = (sp - 2).pointee
    if ar == 0 && a.isString && b.isString, let ns = justAddIntoLocal(h, sp, fp, ip) { return ns }
    let r = justBinarySlow(h, ar, a, b)
    if r.isException { return nil }
    justFreeOperand(h, fp, ip, sp - 2); justFreeOperand(h, fp, ip, sp - 1); (sp - 2).pointee = r; return sp - 1
}

/// PERF-APPEND-VALUE: `add` of two strings whose result the very next op stores into local L (`putLoc L` /
/// `setLoc L`: `L += x`, `L = L + x`) while the left operand is L's own string and nothing else holds it. The
/// local's reference is taken over (L = undefined for the one op until the store refills it, as `appendLoc` does),
/// so `justConcat` appends in place instead of copying the accumulator (below 32 units) or adding a rope node per
/// append. Everything is decided here, after the right operand has been evaluated: a callee that kept L's string
/// (a closure, an argument stored somewhere) left a third reference and the ordinary concat answers; a right side
/// that assigned L changed the slot. The left operand is either owned (rc 2: the slot and the stack) or borrowed
/// from the slot (rc 1; the op's borrow mark says which). nil = not this shape, nothing touched.
nonisolated private func justAddIntoLocal(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>,
                                          _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>) -> UnsafeMutablePointer<JustValue>? {
    guard ip[0] == Int32(JOp.add.rawValue), ip[1] == Int32(JOp.putLoc.rawValue) || ip[1] == Int32(JOp.setLoc.rawValue) else { return nil }
    let a = (sp - 2).pointee, b = (sp - 1).pointee
    let pa = a.strPtr, pb = b.strPtr
    let code = fp.pointee.code
    let l = fp.pointee.locs + Int(ip[2])
    guard l.pointee.bits == a.bits, pa != pb, pa.pointee.kind != JustStringKind.rope,
          pa.pointee.flags & JustStringFlag.interned == 0, pa.pointee.length != 0, pb.pointee.length != 0,
          Int(pa.pointee.length) + Int(pb.pointee.length) <= justStringMaxLength, h.pointee.memoryLimit == 0 else { return nil }
    let rc = pa.pointee.rc
    guard rc == 1 || rc == 2 else { return nil }
    let mask = justBorrowMask(code.pointee.eh, Int32(ip - UnsafePointer(code.pointee.ops)))
    let d = (sp - 2) - (fp.pointee.locs + Int(code.pointee.varCount))
    let borrowed = mask != 0 && d >= 0 && d < justBorrowMaskDepth && mask & (1 << UInt32(d)) != 0
    guard rc == (borrowed ? 1 : 2) else { return nil }
    if justAppendLatin1InRoom(pa, pb) {                          // room: the bytes go in, every reference stays
        if borrowed { pa.pointee.rc = 2 }                        // the result on the stack is owned
        justFreeOperand(h, fp, ip, sp - 1)
        return sp - 1
    }
    l.pointee = .undefined; pa.pointee.rc = 1                    // the store right after this op refills L
    justDup(b)
    let r = justConcat(h, a, b)                                  // consumes both; cannot throw (length and limit checked)
    justFreeOperand(h, fp, ip, sp - 1)
    (sp - 2).pointee = r
    return sp - 1
}

@inline(never) nonisolated func justSlowCmp(_ h: JustHeapPtr, _ sub: Int32, _ sp: UnsafeMutablePointer<JustValue>, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>) -> UnsafeMutablePointer<JustValue>? {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1            // ToPrimitive / valueOf may re-enter: nest above
    let b = (sp - 1).pointee, a = (sp - 2).pointee
    let r = justCmpSlow(h, sub, a, b)
    if r < 0 { return nil }
    justFreeOperand(h, fp, ip, sp - 2); justFreeOperand(h, fp, ip, sp - 1); (sp - 2).pointee = .bool(r == 1); return sp - 1
}

/// The eq/neq/seq/sneq slow arm: `w` is the opcode's raw word (JOp.eq … .sneq).
@inline(never) nonisolated func justSlowEq(_ h: JustHeapPtr, _ w: Int32, _ sp: UnsafeMutablePointer<JustValue>, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>) -> UnsafeMutablePointer<JustValue>? {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1            // ToPrimitive / valueOf may re-enter: nest above
    let b = (sp - 1).pointee, a = (sp - 2).pointee
    let strict = w == Int32(JOp.seq.rawValue) || w == Int32(JOp.sneq.rawValue)
    let r = justEqSlow(h, strict, a, b)
    if r < 0 { return nil }
    let negate = w == Int32(JOp.neq.rawValue) || w == Int32(JOp.sneq.rawValue)
    justFreeOperand(h, fp, ip, sp - 2); justFreeOperand(h, fp, ip, sp - 1); (sp - 2).pointee = .bool((r == 1) != negate); return sp - 1
}

/// The cmpBr slow arm: returns 1/0 (take/don't) or -1 (throw); frees the two operands on success.
@inline(never) nonisolated func justSlowCmpBr(_ h: JustHeapPtr, _ sub: Int32, _ sp: UnsafeMutablePointer<JustValue>, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>) -> Int32 {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1            // ToPrimitive / valueOf may re-enter: nest above
    let b = (sp - 1).pointee, a = (sp - 2).pointee
    let k = sub & 7
    let c: Int32
    if k >= 4 {
        let eq = justEqSlow(h, k >= 6, a, b); if eq < 0 { return -1 }
        c = ((k == 4 || k == 6) ? (eq == 1) : (eq == 0)) ? 1 : 0
    } else {
        let r = justCmpSlow(h, sub, a, b); if r < 0 { return -1 }
        c = r
    }
    justFreeOperand(h, fp, ip, sp - 2); justFreeOperand(h, fp, ip, sp - 1); return c
}

/// Unary neg/plus/bitnot/inc/dec/toInt32 on a non-number (BigInt, or a value needing ToNumeric). Writes in place;
/// false = a pending throw. `kind`: 0 neg, 1 plus (ToNumber), 2 bitnot, 3 inc, 4 dec, 5 toInt32.
@inline(never) nonisolated func justSlowUnaryArm(_ h: JustHeapPtr, _ kind: Int32, _ sp: UnsafeMutablePointer<JustValue>, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>) -> Bool {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1            // ToPrimitive / valueOf may re-enter: nest above
    let a = (sp - 1).pointee
    let r = justUnarySlow(h, kind, a)
    if r.isException { return false }
    justFreeOperand(h, fp, ip, sp - 1); (sp - 1).pointee = r; return true
}

/// Postfix `x++` / `x--` on a non-number (BigInt, or a value needing ToNumeric). Leaves `[ToNumeric(old), new]`:
/// `d` is +1 (postInc) or -1 (postDec). false = a pending throw. The caller then does `sp += 1`.
@inline(never) nonisolated func justSlowPost(_ h: JustHeapPtr, _ d: Int32, _ sp: UnsafeMutablePointer<JustValue>, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>) -> Bool {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1            // ToPrimitive / valueOf may re-enter: nest above
    let a = (sp - 1).pointee
    let n = justToNumeric(h, a)
    if n.isException { return false }
    let nw = justUnarySlow(h, d > 0 ? 3 : 4, n)                     // ToNumeric(n) ± 1 (BigInt-aware); borrows n
    if nw.isException { justFree(h, n); return false }
    justFreeOperand(h, fp, ip, sp - 1)
    (sp - 1).pointee = n                                            // result = ToNumeric(old)
    sp.pointee = nw                                                 // the stored new value
    return true
}

/// `delete base.a` / `delete base[a]`: base may be a primitive (then it is ToObject-less — delete on a primitive is
/// a no-op returning true for a missing key, per the reference being discarded). 1 true, 0 false, -1 exception.
@inline(never) nonisolated private func justDeleteOn(_ h: JustHeapPtr, _ base: JustValue, _ a: JustAtom, strict: Bool) -> Int32 {
    if base.isObj { return justDelete(h, base.objPtr, a, flags: strict ? JP.throwFlag : 0) }
    if base.isUndefinedOrNull { _ = justThrowNotAnObject(h, base); return -1 }
    return 1                                                        // delete on a primitive reference: true
}

/// A BigInt literal's digits atom (the source minus the trailing `n`, prefix and `_` included) parsed to a value.
@inline(never) nonisolated private func justBigIntFromDigitsAtom(_ h: JustHeapPtr, _ atom: JustAtom) -> JustValue {
    let sv = justAtomToValue(h, atom); defer { justFree(h, sv) }
    let u = justStringUnits(h, sv)
    var bytes = [UInt8](); bytes.reserveCapacity(u.count)
    for i in 0..<u.count { let c = u[i]; if c != 0x5F { bytes.append(UInt8(truncatingIfNeeded: c)) } }   // drop `_`
    var radix = 10, start = 0
    if bytes.count >= 2, bytes[0] == 0x30 {
        switch bytes[1] | 0x20 { case 0x78: radix = 16; start = 2; case 0x6F: radix = 8; start = 2; case 0x62: radix = 2; start = 2; default: break }
    }
    return bytes.withUnsafeBufferPointer { b in
        justBigIntParseDigits(h, b.baseAddress! + start, b.count - start, radix: radix, negative: false)
    }
}

/// A RegExp literal `/source/flags`: RegExpCreate per evaluation (BLT-19's `justRegExpNewLiteral`: RegExpAlloc
/// defines the own `lastIndex` = 0 {W} the spec and RegExpExec's fast path expect). `bits` are `RegExpFlagBits`
/// (AST), equal to `JustRegExpFlag`.
@inline(never) nonisolated private func justRegExpLiteral(_ h: JustHeapPtr, _ srcAtom: JustAtom, _ bits: UInt32) -> JustValue {
    let src = justAtomToValue(h, srcAtom)
    defer { justFree(h, src) }
    return justRegExpNewLiteral(h, source: src, flagBits: bits)
}

