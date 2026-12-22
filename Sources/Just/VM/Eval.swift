// Eval.swift — CORE-21: direct / indirect eval and `with`, the runtime half (docs/JUST_PARSER.md §10, ES §19.2.1
// PerformEval, §19.2.1.3 EvalDeclarationInstantiation, §9.1.1.2 object Environment Records, §14.11 `with`).
//
// ONE op (`JOp.evalOp sub a b`), ONE VM arm, this out-of-line helper (the PERF-1 rule: a function without eval / with
// never executes any of it; the hot arms are unchanged). The sub-op says what to do:
//
//   find atom k|mask<<8   [o1..ok] -> [base]    HasBinding on each object environment, innermost first (`mask` bit i:
//                                              o(i+1) is a `with` object, so @@unscopables is consulted); `base` is the
//                                              first object that has the name, else undefined (the static fallback)
//   get atom              [base] -> [v]        GetBindingValue of an object environment (gone + strict: ReferenceError)
//   put atom keep         [v base] -> [v?]     SetMutableBinding (gone + strict: ReferenceError; Set throws when strict)
//   del atom              [base] -> [bool]     DeleteBinding (delete base[atom])
//   isObject              [v] -> [bool]        v is an object (the reference's base was found)
//   findCall atom k|mask  [o1..ok] -> [base this]   find, plus the call receiver (base if a with object, else undefined)
//   withObject atom       [v] -> [o]           ToObject for `with (v)`: "<v> is not an object (evaluating '<atom>')"
//   varObject             [] -> [o]            a fresh var object (the variable environment a sloppy direct eval adds to)
//   direct argc           [env this nt recv f a0..] -> [r]   a call named `eval`: direct eval when f is the realm's
//                                              %eval%, else an ordinary call with `recv` as this
//
// How a direct eval sees its caller (the compiler half is PARSE-11/12 + the emitter, Compiler/EmitEval.swift): the call
// site creates an environment closure (`fclosure` of a stub child whose closure variables are the site's items, the
// bindings PARSE-12 lists innermost first, and whose `info.consts` encode each item's name / kind / region and the
// site's variable environment). The eval code is compiled against that list (`JustEvalEnv`): the items are bindings of
// a scope above the program, so its references to them are closure variables (TDZ / const rules intact), names
// crossing a `with` object or the var object go through `find`, and a nested direct eval passes the items on. The
// eval code's function object takes the environment closure's var refs (plus one detached ref for `new.target`) and
// is called with the caller's `this`. Code is compiled for every call (never cached): immortal, like any JustCode.

import Foundation

nonisolated enum JustEvalSub {
    static let find: Int32 = 0, get: Int32 = 1, put: Int32 = 2, del: Int32 = 3, isObject: Int32 = 4
    static let withObject: Int32 = 5, varObject: Int32 = 6, direct: Int32 = 7, findCall: Int32 = 8
    static let initGlobalLex: Int32 = 9, defineAnnexBGlobal: Int32 = 10, putAnnexBGlobal: Int32 = 11
    /// PERF-TYPED-LOOP: element access whose operands are plain locals (the element pass, Lower/JustPasses.swift).
    /// Nothing to do with eval: they ride this op because a new op word in justLoop's arm list moves the hot arms'
    /// register allocation (the classOp `strAppend` precedent; classOp's own entry has a frame, this one has none).
    /// Answered in justEvalOp's leaf entry. Local indexes are 15-bit.
    /// `elGet`: a = obj | key << 16, b = dst (-1 = push): dst = locals[obj][locals[key]]
    /// `elPut`: a = obj | key << 16, b = val | keep << 16: locals[obj][locals[key]] = locals[val]; keep: push it
    /// `elPutS`: a = obj | key << 16, b = keep: [v] -> [v?]: locals[obj][locals[key]] = v (the outer stores of a chain)
    static let elGet: Int32 = 12, elPut: Int32 = 13, elPutS: Int32 = 14
    /// PERF-FIELD-UPD: a sub word with the sign bit set is a field update prefix (`JustFieldUpd`), done in justEvalOp.
    /// It rides this op for the same reason; justEvalOp passes it on before anything else of the cold subs.
}

/// PERF-FIELD-UPD: `L.f = L.f ar x` for a local L, as the emitter writes `L.f ar= x`:
///     getLoc L; dup; getField f icR;  <x>;  putField f icW
/// The field pass (Lower/JustPasses.swift `fieldPrefix`) puts `evalOp sub n 0` in FRONT of the statement and leaves
/// the statement's instructions as they are. `sub` = `flag | kind | ar << 4 | ar2 << 8 | refKind << 12 | constInt`,
/// `n` = the word (from the prefix) of putField's cache operand: the statement ends after it. The kind names <x>:
///   constant   `arithConst ar lo hi`                               L.f ar= K
///   ref        `<load>; <ar>`                                       L.f ar= r     (r a local, an argument or an int)
///   field      `getLocField M g ic; <ar>`                           L.f ar= M.g
///   fieldConst `getLocField M g ic; arithConst ar2 lo hi; <ar>`     L.f ar= M.g ar2 K
///   fieldRef   `getLocField M g ic; <load>; <ar2>; <ar>`            L.f ar= M.g ar2 r
/// ar / ar2 are the fused codes 0 add, 1 sub, 2 mul, 3 band, 4 bor, 5 bxor. `refKind`: 0 local, 1 argument, 2 int.
/// `constInt`: the constant is an int32 (arithConst's own test, made once by the pass).
nonisolated enum JustFieldUpd {
    static let flag: Int32 = Int32.min
    static let constant: Int32 = 0, ref: Int32 = 1, field: Int32 = 2, fieldConst: Int32 = 3, fieldRef: Int32 = 4
    static let kindMask: Int32 = 7, arShift: Int32 = 4, ar2Shift: Int32 = 8, refShift: Int32 = 12, constInt: Int32 = 1 << 14
    /// `n` per kind: the prefix is 4 words, the head 6, then <x>, then `putField atom ic`.
    static func cacheWord(_ kind: Int32) -> Int32 {
        switch kind { case constant: return 16; case ref: return 15; case field: return 17; case fieldConst: return 21; default: return 20 }
    }
}

/// What an item of a direct-eval environment is (`JustEvalItem.kind`).
nonisolated enum JustEvalItemKind {
    static let binding: UInt8 = 0, letDecl: UInt8 = 1, constDecl: UInt8 = 2, classDecl: UInt8 = 3, fnSelf: UInt8 = 4
    static let classInner: UInt8 = 5
    static let privateField: UInt8 = 6, privateMethod: UInt8 = 7
    /// Object environments (name 0): a `with` object (@@unscopables applies), the var object of a sloppy function's
    /// direct eval in its body, the one of a direct eval in its formal parameters.
    static let withObject: UInt8 = 8, varObject: UInt8 = 9, argVarObject: UInt8 = 10
    static let homeObject: UInt8 = 11, simpleCatch: UInt8 = 12
    static let derivedThis: UInt8 = 13, derivedCallee: UInt8 = 14
    @inline(__always) static func isDerivedBinding(_ k: UInt8) -> Bool { k == derivedThis || k == derivedCallee }
    @inline(__always) static func isObject(_ k: UInt8) -> Bool { k >= withObject && k <= argVarObject }
    @inline(__always) static func isPrivate(_ k: UInt8) -> Bool { k == privateField || k == privateMethod }
}

/// One binding a direct eval's code can name: `region` is EvalDeclarationInstantiation's view (0 between the call and
/// the variable environment, 1 the variable environment itself, 2 outside).
nonisolated struct JustEvalItem: Equatable {
    var name: JustAtom
    var kind: UInt8
    var region: UInt8
}

/// The caller environment a direct eval's code is compiled against (an indirect eval: `JustEvalEnv()`, no items,
/// the global variable environment).
nonisolated struct JustEvalEnv {
    var items: [JustEvalItem] = []
    var varEnv: DynVarEnv = .global
    var strict = false
    var inFunction = false, inMethod = false, inDerivedCtor = false, inFieldInit = false
    init() {}

    /// The header word of the stub's `info.consts` (word 0); word 1 = item count; then (atom, kind | region << 8).
    var header: Int32 {
        Int32(varEnv.rawValue) | (strict ? 1 << 8 : 0) | (inFunction ? 1 << 9 : 0) | (inMethod ? 1 << 10 : 0)
            | (inDerivedCtor ? 1 << 11 : 0) | (inFieldInit ? 1 << 12 : 0)
    }
    /// Decode the record an environment stub carries.
    init(stub c: UnsafeMutablePointer<JustCode>) {
        guard let k = c.pointee.info.consts, c.pointee.info.constCount >= 2 else { return }
        let hd = k[0].int32
        varEnv = DynVarEnv(rawValue: UInt8(truncatingIfNeeded: hd & 0xFF)) ?? .global
        strict = hd & (1 << 8) != 0; inFunction = hd & (1 << 9) != 0; inMethod = hd & (1 << 10) != 0
        inDerivedCtor = hd & (1 << 11) != 0; inFieldInit = hd & (1 << 12) != 0
        let n = Int(k[1].int32)
        items.reserveCapacity(n)
        for i in 0..<n {
            let w = k[3 + 2 * i].int32
            items.append(JustEvalItem(name: JustAtom(bitPattern: k[2 + 2 * i].int32), kind: UInt8(truncatingIfNeeded: w & 0xFF),
                                      region: UInt8(truncatingIfNeeded: (w >> 8) & 0xFF)))
        }
    }
    /// The immortal constant block a stub keeps (`info.consts`, never freed: codes are immortal).
    func encode() -> (UnsafeMutablePointer<JustValue>, Int32) {
        let n = 2 + 2 * items.count
        let p = UnsafeMutablePointer<JustValue>.allocate(capacity: n)
        p[0] = .int(header); p[1] = .int(Int32(items.count))
        for (i, it) in items.enumerated() {
            p[2 + 2 * i] = .int(Int32(bitPattern: it.name))
            p[3 + 2 * i] = .int(Int32(it.kind) | Int32(it.region) << 8)
        }
        return (p, Int32(n))
    }
}

// MARK: - Error texts (jsc templates, Scripts/just_jsc_probes.js)

/// SyntaxError "Can't create duplicate variable in eval: 'x'"   (tmpl.evalDupVar)
nonisolated func justJscEvalDuplicateText(_ name: String) -> String { "Can't create duplicate variable in eval: '\(name)'" }
/// TypeError "Can't declare global variable 'x': global object must be extensible"   (tmpl.evalGlobalVar)
nonisolated func justJscGlobalVarText(_ name: String) -> String { "Can't declare global variable '\(name)': global object must be extensible" }
/// TypeError "Can't declare global function 'f': property must be either configurable or both writable and enumerable"
/// (tmpl.evalGlobalFunc, tmpl.evalGlobalFuncNotExt)
nonisolated func justJscGlobalFunctionText(_ name: String) -> String {
    "Can't declare global function '\(name)': property must be either configurable or both writable and enumerable"
}

// MARK: - The op

/// Runs one `evalOp` at `ip` with the operand stack top `sp`. Returns the new top and the ip advance (0 = unwind:
/// every slot below the returned top is owned, the operands left as the op found them).
@inline(never)
nonisolated func justEvalOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                            _ locs: UnsafeMutablePointer<JustValue>,
                            _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    // PERF-TYPED-LOOP: the element ops on locals. An in-bounds typed array element (read or Number store) and a
    // present dense Array element (read or overwrite) are answered here: no frame, no call, nothing that runs JS.
    // Operands are read where they live (nothing dupped). Everything else replays the unfused sequence (justElOpSlow).
    // The element codec is written out here (it is justTADecode / justTAPutRaw + justTAEncodeNumber for the kinds
    // that need no call): the helpers were not inlined into this function, and their call gave it a frame.
    let sub = ip[1]
    guard sub >= JustEvalSub.elGet else {
        // PERF-FIELD-UPD: its own function. Written out here it gave this entry six saved registers (+7 instructions
        // on every element op); `@inline(__always)` is not honoured here either.
        if sub < 0 { return justFieldUpdate(fp, ip, locs, sp) }
        return justEvalOpBody(h, fp, ip, locs, sp)
    }
    let obj = locs[Int(ip[2] & 0xFFFF)], key = locs[Int(ip[2] >> 16)]
    if key.isInt, obj.isObj {
        let o = obj.objPtr
        let cid = o.pointee.classID
        if cid == JustClass.array.rawValue {
            if sub == JustEvalSub.elGet {
                let f = justElemFastGet(o, UInt32(bitPattern: key.int32))
                if !f.isUninitialized {
                    if ip[3] < 0 { justDup(f); sp.pointee = f; return (sp + 1, 4) }
                    // The store frees the local's old value: here only when that cannot be its last reference.
                    let p = locs + Int(ip[3]); let old = p.pointee
                    var last = false
                    if old.isCell { let rc = old.cellRC; if rc.pointee == 1 { last = true } else { rc.pointee &-= 1 } }
                    if !last { justDup(f); p.pointee = f; return (sp, 4) }
                }
            } else {
                // justElemFastSet: overwrite a present dense element (never a hole, never past the block). The
                // old element is released here only when that cannot be its last reference.
                let val = sub == JustEvalSub.elPut ? locs[Int(ip[3] & 0xFFFF)] : (sp - 1).pointee
                let b = o.pointee.b
                let i = UInt32(bitPattern: key.int32)
                if i < UInt32(truncatingIfNeeded: b) {
                    let p = UnsafeMutablePointer<JustValue>(bitPattern: UInt(o.pointee.a)).unsafelyUnwrapped + Int(i)
                    let old = p.pointee
                    var ok = !old.isUninitialized
                    if ok, old.isCell { let rc = old.cellRC; if rc.pointee == 1 { ok = false } else { rc.pointee &-= 1 } }
                    if ok {
                        p.pointee = val
                        let kd = justElemKindFor(val)
                        if kd > b >> 62 { o.pointee.b = (b & ~(3 << 62)) | (kd << 62) }
                        if sub == JustEvalSub.elPut {
                            justDup(val)                            // the element's reference
                            if ip[3] >> 16 != 0 { justDup(val); sp.pointee = val; return (sp + 1, 4) }
                            return (sp, 4)
                        }
                        if ip[3] != 0 { justDup(val); return (sp, 4) }   // keep: the stack's copy stays
                        return (sp - 1, 4)                          // the stack's reference moves into the element
                    }
                }
            }
        } else if justIsTypedArrayClass(cid) {
            let i = Int(key.int32), k = justTAKind(o)
            if i >= 0 && i < justTALen(o) {                         // a valid integer index now (not detached)
                let d = justTAData(o)
                if sub == JustEvalSub.elGet {
                    var f = JustValue.uninitialized
                    switch k {
                    case JustTAKind.uint8C, JustTAKind.uint8: f = .int(Int32(d.load(fromByteOffset: i, as: UInt8.self)))
                    case JustTAKind.int8: f = .int(Int32(d.load(fromByteOffset: i, as: Int8.self)))
                    case JustTAKind.int16: f = .int(Int32(d.loadUnaligned(fromByteOffset: i << 1, as: Int16.self)))
                    case JustTAKind.uint16: f = .int(Int32(d.loadUnaligned(fromByteOffset: i << 1, as: UInt16.self)))
                    case JustTAKind.int32: f = .int(d.loadUnaligned(fromByteOffset: i << 2, as: Int32.self))
                    case JustTAKind.float32: f = justNumber(Double(d.loadUnaligned(fromByteOffset: i << 2, as: Float.self)))
                    case JustTAKind.float64: f = justNumber(d.loadUnaligned(fromByteOffset: i << 3, as: Double.self))
                    default: break                                  // Uint32, Float16, BigInt kinds: generic
                    }
                    if !f.isUninitialized {                         // a Number: nothing to dup
                        if ip[3] < 0 { sp.pointee = f; return (sp + 1, 4) }
                        let p = locs + Int(ip[3]); let old = p.pointee
                        var last = false
                        if old.isCell { let rc = old.cellRC; if rc.pointee == 1 { last = true } else { rc.pointee &-= 1 } }
                        if !last { p.pointee = f; return (sp, 4) }
                    }
                } else {
                    // An int32 into an integer kind (Uint8Clamped clamps, the others keep the low bits) or any
                    // Number into Float32 / Float64 (canonical NaN). Other values and kinds: generic.
                    let val = sub == JustEvalSub.elPut ? locs[Int(ip[3] & 0xFFFF)] : (sp - 1).pointee
                    var ok = true
                    if val.isInt {
                        let x = val.int32
                        switch k {
                        case JustTAKind.uint8C: d.storeBytes(of: UInt8(clamping: x), toByteOffset: i, as: UInt8.self)
                        case JustTAKind.int8, JustTAKind.uint8: d.storeBytes(of: UInt8(truncatingIfNeeded: x), toByteOffset: i, as: UInt8.self)
                        case JustTAKind.int16, JustTAKind.uint16: d.storeBytes(of: UInt16(truncatingIfNeeded: x), toByteOffset: i << 1, as: UInt16.self)
                        case JustTAKind.int32, JustTAKind.uint32: d.storeBytes(of: x, toByteOffset: i << 2, as: Int32.self)
                        case JustTAKind.float32: d.storeBytes(of: Float(x), toByteOffset: i << 2, as: Float.self)
                        case JustTAKind.float64: d.storeBytes(of: Double(x), toByteOffset: i << 3, as: Double.self)
                        default: ok = false
                        }
                    } else if val.isNumber {
                        let n = val.number
                        switch k {
                        case JustTAKind.float32: d.storeBytes(of: n.isNaN ? 0x7FC0_0000 : Float(n).bitPattern, toByteOffset: i << 2, as: UInt32.self)
                        case JustTAKind.float64: d.storeBytes(of: n.isNaN ? 0x7FF8_0000_0000_0000 : n.bitPattern, toByteOffset: i << 3, as: UInt64.self)
                        default: ok = false
                        }
                    } else { ok = false }
                    if ok {
                        if sub == JustEvalSub.elPut {
                            if ip[3] >> 16 != 0 { sp.pointee = val; return (sp + 1, 4) }   // keep (a Number: nothing to dup)
                            return (sp, 4)
                        }
                        return (ip[3] != 0 ? sp : sp - 1, 4)
                    }
                }
            }
        }
    }
    return justElOpSlow(h, fp, ip, locs, sp)
}

/// PERF-FIELD-UPD: the field update prefix (`JustFieldUpd` has the statement layouts; words from the prefix: 5 = L,
/// 9 = icR, then <x>). Does the whole statement when L (and M) hold objects, every read is a cache hit, every value
/// a number and the store a plain overwrite through putField's cache: all of that is pure reads, so nothing can
/// run in between and the order of the two field reads is not observable; the one store comes last. Anything else
/// (a miss, a string, an int overflow, a bitwise op on a double, an add transition, a non-object base, an old value
/// this store would free) returns the prefix's own length: the VM steps onto the statement's first instruction and
/// the ordinary ops do it all. A leaf: no frame, no call, never throws. Results are the arms' own (`justArithInt` /
/// `justArithNum` in VM/JustVM.swift, arithConst's int test): the same value in the same representation.
@inline(never)
nonisolated func justFieldUpdate(_ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                 _ locs: UnsafeMutablePointer<JustValue>,
                                 _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let sub = ip[1]
    let lv = locs[Int(ip[5])]
    guard lv.isObj else { return (sp, 4) }
    let o = lv.objPtr
    let ics = fp.pointee.code.pointee.ics
    guard let a = justICRead(o, ics + Int(ip[9])) else { return (sp, 4) }
    /// justArithNum for + - *; nil for a bitwise op on doubles (ToInt32 is a call)
    @inline(__always) func num(_ ar: Int32, _ x: Double, _ y: Double) -> Double? {
        switch ar {
        case 0: return x + y
        case 1: return x - y
        case 2: return x * y
        default: return nil
        }
    }
    let none = JustValue.uninitialized                   // "not done here": no number is this value
    /// `add` / `mul` … on two values as their arms compute it, or `none`
    @inline(__always) func arith(_ ar: Int32, _ x: JustValue, _ y: JustValue) -> JustValue {
        if x.isInt && y.isInt {
            let i = x.int32, j = y.int32
            switch ar {
            case 0: let (q, v) = i.addingReportingOverflow(j); return v ? none : .int(q)
            case 1: let (q, v) = i.subtractingReportingOverflow(j); return v ? none : .int(q)
            case 2:
                let q = Int64(i) * Int64(j)
                if q >= Int64(Int32.min) && q <= Int64(Int32.max) && !(q == 0 && (i < 0 || j < 0)) { return .int(Int32(q)) }
                return .arith(Double(i) * Double(j))
            case 3: return .int(i & j)
            case 4: return .int(i | j)
            default: return .int(i ^ j)
            }
        }
        if x.isNumber && y.isNumber, let d = num(ar, x.number, y.number) { return .arith(d) }
        return none
    }
    @inline(__always) func const_(_ w: Int) -> Double {
        Double(bitPattern: UInt64(UInt32(bitPattern: ip[w])) | UInt64(UInt32(bitPattern: ip[w + 1])) << 32)
    }
    @inline(__always) func ref(_ k: Int32) -> JustValue {
        switch (sub >> JustFieldUpd.refShift) & 3 {
        case 0: return locs[Int(k)]
        case 1: return fp.pointee.argv[Int(k)]
        default: return .int(k)
        }
    }
    let kind = sub & JustFieldUpd.kindMask
    let ar = (sub >> JustFieldUpd.arShift) & 15
    let ar2 = (sub >> JustFieldUpd.ar2Shift) & 15
    let r: JustValue
    if sub & (JustFieldUpd.constInt | JustFieldUpd.kindMask) == JustFieldUpd.constant {
        // `L.f ar= K`, K not an int32: arithConst computes in doubles whatever the field holds
        guard a.isNumber, let d = num(ar, a.number, const_(12)) else { return (sp, 4) }
        r = .arith(d)
    } else if sub & (JustFieldUpd.constInt | JustFieldUpd.kindMask) == JustFieldUpd.fieldConst {
        // `L.f ar= M.g ar2 K`, K not an int32: the product is a double, so the outer op is in doubles too
        let mv = locs[Int(ip[11])]
        guard mv.isObj, let g = justICRead(mv.objPtr, ics + Int(ip[13])), g.isNumber, a.isNumber,
              let t = num(ar2, g.number, const_(16)), let d = num(ar, a.number, t) else { return (sp, 4) }
        r = .arith(d)
    } else {
        let x: JustValue
        if kind >= JustFieldUpd.field {
            let mv = locs[Int(ip[11])]
            guard mv.isObj, let g = justICRead(mv.objPtr, ics + Int(ip[13])) else { return (sp, 4) }
            if kind == JustFieldUpd.field { x = g }
            else { x = arith(ar2, g, kind == JustFieldUpd.fieldConst ? .int(Int32(const_(16))) : ref(ip[15])) }
        } else if kind == JustFieldUpd.constant { x = .int(Int32(const_(12))) }
        else { x = ref(ip[11]) }
        r = arith(ar, a, x)                              // `none` in, `none` out (it is not a number)
        guard !r.isUninitialized else { return (sp, 4) }
    }
    let n = Int(ip[2])
    let icW = ics + Int(ip[n])
    if o.pointee.shape == icW.pointee.shape {
        // putField's own hit: a plain overwrite (not an add transition). The slot's old value is released here
        // only when that cannot be its last reference (no call).
        guard icW.pointee.newShape == nil else { return (sp, 4) }
        let p = justSlot(o, Int(icW.pointee.slot))
        let old = p.pointee
        if old.isCell { let rc = old.cellRC; if rc.pointee == 1 { return (sp, 4) }; rc.pointee &-= 1 }
        p.pointee = r
        return (sp, n + 1)
    }
    // a site with several receiver shapes: the miss path's own-slot store (PERF-CLASS), which is the whole [[Set]]
    return (sp, justICPolyOwnStore(o, r, icW) ? n + 1 : 4)
}

@inline(never)
nonisolated private func justEvalOpBody(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                        _ locs: UnsafeMutablePointer<JustValue>,
                                        _ sp0: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    var sp = sp0
    let a = ip[2], b = ip[3]
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1          // re-entry (getters, proxies, the eval code) runs above us
    let strict = fp.pointee.code.pointee.isStrict
    switch ip[1] {
    case JustEvalSub.initGlobalLex:
        let lex = h.pointee.realm.pointee.globalLex
        let name = JustAtom(bitPattern: a)
        let index = justShapeFind(lex.pointee.shape, name)
        if index < 0 {
            _ = justRaise(h, JustError.notDefined, 0, UInt64(name))
            return (sp, 0)
        }
        let cell = justSlot(lex, Int(index))
        let old = cell.pointee
        cell.pointee = (sp - 1).pointee
        justFree(h, old)
        return (sp - 1, 4)

    case JustEvalSub.defineAnnexBGlobal:
        justDefineAnnexBGlobal(h, JustAtom(bitPattern: a))
        return (sp, 4)

    case JustEvalSub.putAnnexBGlobal:
        if !justPutAnnexBGlobal(h, JustAtom(bitPattern: a), (sp - 1).pointee) {
            (sp - 1).pointee = .undefined
            return (sp, 0)
        }
        return (sp - 1, 4)

    case JustEvalSub.find, JustEvalSub.findCall:
        let atom = JustAtom(bitPattern: a)
        let k = Int(b & 0xFF), mask = b >> 8
        let objs = sp - k
        var found = JustValue.undefined, isWith = false
        for i in 0..<k {
            let o = objs[i]
            guard o.isObj else { continue }
            let w = i < 23 && mask & (1 << Int32(i)) != 0
            let r = justHasBinding(h, o.objPtr, atom, unscopables: w)
            if r < 0 { return (sp, 0) }
            if r > 0 { found = o; isWith = w; break }
        }
        justDup(found)
        if ip[1] == JustEvalSub.findCall && isWith { justDup(found) }
        for i in 0..<k { justFree(h, objs[i]) }
        sp = objs
        sp.pointee = found
        sp += 1
        if ip[1] == JustEvalSub.findCall { sp.pointee = isWith ? found : .undefined; sp += 1 }
        return (sp, 4)
    case JustEvalSub.get:
        let base = (sp - 1).pointee
        guard base.isObj else { return (sp, 4) }        // never: the emitter tested the base first
        let atom = JustAtom(bitPattern: a)
        // The re-check of GetBindingValue (HasProperty) only when it can matter: strict code (jsc does not repeat it
        // in sloppy code: one `has` trap per read, measured).
        let has = strict ? justHas(h, base.objPtr, atom) : 1
        if has < 0 { return (sp, 0) }
        var v = JustValue.undefined
        if has == 0 {
            if strict { _ = justThrowCantFindVariable(h, justAtomToSwiftString(h, atom)); return (sp, 0) }
        } else {
            v = justGet(h, base.objPtr, atom)
            if v.isException { return (sp, 0) }
        }
        justFree(h, base)
        (sp - 1).pointee = v
        return (sp, 4)
    case JustEvalSub.put:
        let v = (sp - 2).pointee, base = (sp - 1).pointee
        let atom = JustAtom(bitPattern: a)
        if base.isObj {
            let has = strict ? justHas(h, base.objPtr, atom) : 1
            if has < 0 { return (sp, 0) }
            if has == 0 && strict { _ = justThrowCantFindVariable(h, justAtomToSwiftString(h, atom)); return (sp, 0) }
            justDup(v)
            if justSet(h, base.objPtr, atom, v, flags: strict ? JP.throwFlag : 0) < 0 { return (sp, 0) }
        }
        justFree(h, base)
        sp -= 1
        if b == 0 { sp -= 1; justFree(h, v) }
        return (sp, 4)
    case JustEvalSub.del:
        let base = (sp - 1).pointee
        var r = true
        if base.isObj {
            let d = justDelete(h, base.objPtr, JustAtom(bitPattern: a), flags: 0)
            if d < 0 { return (sp, 0) }
            r = d == 1
        }
        justFree(h, base)
        (sp - 1).pointee = .bool(r)
        return (sp, 4)
    case JustEvalSub.isObject:
        let v = (sp - 1).pointee
        justFree(h, v)
        (sp - 1).pointee = .bool(v.isObj)
        return (sp, 4)
    case JustEvalSub.withObject:
        let v = (sp - 1).pointee
        if v.isObj { return (sp, 4) }
        if v.isUndefinedOrNull {
            let span = justAtomToSwiftString(h, JustAtom(bitPattern: a))
            _ = justThrow(h, .typeError, justJscSourceAppended(kind: .notAnObject, baseMessage: justJscNotAnObjectBase(h, v),
                                                               display: "", span: span))
            return (sp, 0)
        }
        let o = justToObject(h, v)
        if o.isException { return (sp, 0) }
        justFree(h, v)
        (sp - 1).pointee = o
        return (sp, 4)
    case JustEvalSub.varObject:
        sp.pointee = .obj(justNewObject(h, proto: nil))
        return (sp + 1, 4)
    case JustEvalSub.direct:
        let argc = Int(a)
        let base = sp - (argc + 5)
        let r = justDirectEvalCall(h, base, base + 5, argc)
        if r.isException { return (sp, 0) }
        for i in 0..<(argc + 5) { justFree(h, base[i]) }
        base.pointee = r
        return (base + 1, 4)
    default:
        return (sp, 0)
    }
}

/// HasBinding of an object Environment Record (ES 9.1.1.2.1): HasProperty, then for a `with` object the
/// @@unscopables check. 1 / 0, -1 on a throw.
nonisolated func justHasBinding(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom, unscopables: Bool) -> Int32 {
    let has = justHas(h, o, atom)
    if has <= 0 || !unscopables { return has }
    let u = justGet(h, o, JA.symUnscopables)
    if u.isException { return -1 }
    defer { justFree(h, u) }
    guard u.isObj else { return 1 }
    let blocked = justGet(h, u.objPtr, atom)
    if blocked.isException { return -1 }
    defer { justFree(h, blocked) }
    return justToBoolean(blocked) ? 0 : 1
}

// MARK: - Direct eval

/// `[env this nt recv f]` and arguments (all borrowed): PerformEval when `f` is the realm's %eval% (ES 13.3.6.1 step 6),
/// else Call(f, recv, args). Owned result or `.exception`.
nonisolated func justDirectEvalCall(_ h: JustHeapPtr, _ base: UnsafePointer<JustValue>,
                                  _ args: UnsafePointer<JustValue>, _ argc: Int) -> JustValue {
    let env = base[0], thisV = base[1], nt = base[2], recv = base[3], f = base[4]
    let e = justIntrinsic(h, .evalFunction)
    guard e.isObj, f.bits == e.bits else { return justCall(h, f, recv, args, argc) }
    if argc == 0 { return .undefined }
    let x = args[0]
    if !x.isString { justDup(x); return x }
    guard env.isObj, env.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue else { return .undefined }
    let stub = justFnCode(env.objPtr)
    return justPerformEval(h, x, env: JustEvalEnv(stub: stub), envRefs: stub.pointee.closureVarCount > 0 ? justFnVarRefs(env.objPtr) : nil,
                           this: thisV, newTarget: nt)
}

/// `eval(x)` called any other way (%eval% itself, ES 19.2.1): global code in the function's realm.
nonisolated let justGlobalEval: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let x = justArg(argv, argc, 0)
    if !x.isString { justDup(x); return x.bits }
    return justPerformEval(h, x, env: JustEvalEnv(), envRefs: nil, this: .obj(h.pointee.realm.pointee.global),
                           newTarget: .undefined).bits
}

/// The realm's %eval% intrinsic (installed after the global functions family).
nonisolated func justLinkEval(_ h: JustHeapPtr) {
    let r = h.pointee.realm
    let slot = Int(JustIntrinsic.evalFunction.rawValue)
    if r.pointee.intrinsics[slot].isObj { return }
    let v = justGet(h, r.pointee.global, JA.eval)
    if v.isObj { r.pointee.intrinsics[slot] = v } else { justFree(h, v) }
}

/// PerformEval (ES 19.2.1.1) steps 4..: parse `src` as eval code against `env`, EvalDeclarationInstantiation, run.
nonisolated func justPerformEval(_ h: JustHeapPtr, _ src: JustValue, env: JustEvalEnv,
                                 envRefs: UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>>?,
                                 this: JustValue, newTarget: JustValue) -> JustValue {
    let source = justStringSourceBytes(src.strPtr)
    var o = JustDriverOptions(goal: .eval, strict: env.strict, filename: "<eval>")
    o.evalEnv = env
    o.evalInFunction = env.inFunction; o.evalInMethod = env.inMethod
    o.evalInDerivedConstructor = env.inDerivedCtor; o.evalInClassFieldInit = env.inFieldInit
    o.evalPrivateNames = env.items.compactMap { JustEvalItemKind.isPrivate($0.kind) ? $0.name : nil }
    let out: JustDriver.Output
    do {
        out = try JustDriver.compile(source, heap: h, options: o)
    } catch let e as JustDriverError {
        if case .unsupported = e { return justThrow(h, .error, e.message) }
        return justThrow(h, e.errorType, e.message)
    } catch {
        return justThrow(h, .error, "Just: \(error)")
    }
    let code = out.code
    if !code.pointee.isStrict {
        guard justEvalDeclare(h, out, env, envRefs) else { return .exception }
    }
    let f = justEvalFunction(h, code, envRefs, newTarget)
    let r = justCallBytecode(h, f, this, nil, 0, construct: false)
    justFree(h, .obj(f))
    return r
}

/// The eval code's function object: closure variable k is the environment's var ref `index` (index -1: a detached
/// ref holding `new.target`).
nonisolated func justEvalFunction(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>,
                                  _ envRefs: UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>>?,
                                  _ newTarget: JustValue) -> UnsafeMutablePointer<JustObject> {
    let fn = justNewObjectOnShape(h, h.pointee.realm.pointee.functionRoot, classID: JustClass.bytecodeFunction.rawValue,
                                  flags: JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength)
    fn.pointee.a = UInt64(UInt(bitPattern: code))
    let n = Int(code.pointee.closureVarCount)
    if n > 0 {
        let refs = justAllocRefArray(h, n)
        for k in 0..<n {
            let i = Int(code.pointee.closureVars[k].index)
            if i >= 0, let er = envRefs {
                let r = er[i]
                r.pointee.rc &+= 1
                refs[k] = r
            } else {
                refs[k] = justDetachedVarRef(h, i >= 0 ? .undefined : newTarget)
            }
        }
        fn.pointee.b = UInt64(UInt(bitPattern: refs))
    }
    return fn
}

/// A closed var ref holding `v` (borrowed; dup'd in).
nonisolated func justDetachedVarRef(_ h: JustHeapPtr, _ v: JustValue) -> UnsafeMutablePointer<JustVarRef> {
    var scratch = JustValue.undefined
    let r = withUnsafeMutablePointer(to: &scratch) { justNewVarRef(h, -1, $0) }
    justDup(v)
    r.pointee.value = v
    r.pointee.detached = true
    r.pointee.pvalue = (UnsafeMutableRawPointer(r) + MemoryLayout<JustVarRef>.offset(of: \JustVarRef.value)!)
        .assumingMemoryBound(to: JustValue.self)
    return r
}

/// EvalDeclarationInstantiation (ES 19.2.1.3) for sloppy eval code: the var / function names (PARSE-12's
/// `evalVarNames` / `evalFuncNames` / `evalAnnexBNames`) go into the caller's variable environment, after the
/// conflict checks (a lexical binding between the call and that environment: SyntaxError; the global object:
/// CanDeclareGlobalFunction / CanDeclareGlobalVar). The names a declarative binding of the variable environment
/// already holds (region 1) were compiled onto that binding. False on a throw.
nonisolated func justEvalDeclare(_ h: JustHeapPtr, _ out: JustDriver.Output, _ env: JustEvalEnv,
                                 _ envRefs: UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>>?) -> Bool {
    let funcs = out.evalFuncNames, vars = out.evalVarNames
    if funcs.isEmpty && vars.isEmpty && out.evalAnnexBNames.isEmpty { return true }
    let global = env.varEnv == .global || env.varEnv == .inherited
    let realm = h.pointee.realm
    // Step 3: lexical bindings in between (object environments are skipped), the global lexical environment.
    for name in funcs + vars {
        for it in env.items where it.region == 0 && !JustEvalItemKind.isObject(it.kind) && it.name == name {
            if it.kind == JustEvalItemKind.simpleCatch && !funcs.contains(name) { continue }
            _ = justThrow(h, .syntaxError, justJscEvalDuplicateText(justAtomToSwiftString(h, name)))
            return false
        }
        if global && justHasOwn(h, realm.pointee.globalLex, name) == 1 {
            _ = justThrow(h, .syntaxError, justJscEvalDuplicateText(justAtomToSwiftString(h, name)))
            return false
        }
    }
    // JeffJS treats a same-name function in sloppy eval as a conflicting declaration, including block functions
    // that qualify for legacy hoisting. Check before running any code or creating any variable bindings.
    for name in out.evalAnnexBNames where env.items.contains(where: {
        $0.region == 0 && $0.kind == JustEvalItemKind.simpleCatch && $0.name == name
    }) {
        _ = justThrow(h, .syntaxError, justJscEvalDuplicateText(justAtomToSwiftString(h, name)))
        return false
    }
    // Annex B.3.2.3: a block function is hoisted only when no lexical binding in between has its name.
    var annexB: [JustAtom] = []
    for name in out.evalAnnexBNames where !funcs.contains(name) && !vars.contains(name) {
        if env.items.contains(where: { $0.region == 0 && !JustEvalItemKind.isObject($0.kind) && $0.name == name }) { continue }
        if global && justHasOwn(h, realm.pointee.globalLex, name) == 1 { continue }
        annexB.append(name)
    }
    if global {
        let g = realm.pointee.global
        for name in funcs {
            var d = JustPropDesc()
            let r = justGetOwn(h, g, name, &d)
            if r < 0 { return false }
            defer { justFree(h, d.value); justFree(h, d.getter); justFree(h, d.setter) }
            let ok: Bool
            if r == 0 { ok = justIsExtensible(h, g) == 1 }
            else { ok = d.flags & JP.configurable != 0 || (d.flags & JP.hasGet == 0 && d.flags & JP.hasSet == 0
                                                             && d.flags & (JP.writable | JP.enumerable) == JP.writable | JP.enumerable) }
            if !ok { _ = justThrow(h, .typeError, justJscGlobalFunctionText(justAtomToSwiftString(h, name))); return false }
        }
        for name in vars where !funcs.contains(name) {
            let r = justHasOwn(h, g, name)
            if r < 0 { return false }
            if r == 0 && justIsExtensible(h, g) != 1 {
                _ = justThrow(h, .typeError, justJscGlobalVarText(justAtomToSwiftString(h, name))); return false
            }
        }
        // CreateGlobalFunctionBinding / CreateGlobalVarBinding with D = true (the code stores the function values).
        for name in funcs {
            var d = JustPropDesc()
            let r = justGetOwn(h, g, name, &d)
            if r < 0 { return false }
            let configurable = r == 0 || d.flags & JP.configurable != 0
            justFree(h, d.value); justFree(h, d.getter); justFree(h, d.setter)
            // Absent or configurable: DefinePropertyOrThrow {W, E, C} now (FIX-GLOBALFN: an existing configurable
            // read-only / accessor property must be redefined, or the code's putVar store silently fails on it);
            // the code then stores the function value through putVar. Non-configurable (W+E data): value only.
            if configurable && justDefineValue(h, g, name, .undefined, flags: JP.cwe | JP.throwFlag) < 0 { return false }
        }
        for name in vars + annexB where !funcs.contains(name) {
            let r = justHasOwn(h, g, name)
            if r < 0 { return false }
            if r == 0 {
                if justIsExtensible(h, g) != 1 { continue }   // an Annex B name only (vars were checked above)
                if justDefineValue(h, g, name, .undefined, flags: JP.cwe | JP.throwFlag) < 0 { return false }
            }
        }
        return true
    }
    // A function's variable environment: its declarative bindings (region 1, compiled onto them) and its var object.
    var objIndex = -1
    for (i, it) in env.items.enumerated() where it.region == 1 && JustEvalItemKind.isObject(it.kind) { objIndex = i; break }
    guard objIndex >= 0, let er = envRefs else { return true }
    let ov = er[objIndex].pointee.pvalue.pointee
    guard ov.isObj else { return true }
    for name in funcs + vars + annexB {
        if env.items.contains(where: { $0.region == 1 && !JustEvalItemKind.isObject($0.kind) && $0.name == name }) { continue }
        let r = justHasOwn(h, ov.objPtr, name)
        if r < 0 { return false }
        if r == 0 && justDefineValue(h, ov.objPtr, name, .undefined, flags: JP.cwe) < 0 { return false }
    }
    return true
}
