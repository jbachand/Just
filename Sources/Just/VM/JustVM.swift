// JustVM.swift
// Just (docs/JUST_ENGINE.md, docs/JUST.md): the interpreter. Moved from the prototype
// (Sources/JeffJS/Just/JustVM.swift, W1-01) with every hot path unchanged; the tier-only
// ops of the JeffJS lowering are not in Just's op set.
//
// One loop, no recursion per JS call, no Swift reference type anywhere: every
// pointer is raw, so the optimiser emits no retain/release. Activations are
// `JustFrame` records in one preallocated array, their slots on one value
// stack: a call does not copy its arguments (the caller pushed them where the
// callee's frame starts: they are moved), and a frame frees everything it
// owns at its single exit (`ret`). Semantic checks a real engine pays are kept:
// a type test on every operand, the TDZ, an interrupt-request test on loop back-edges
// and calls, the frame-depth and stack-room checks, refcounts on every owned
// value. Anything outside the engine's subset aborts with `unsupported`.

import Foundation

@inline(__always) nonisolated private func justTruthy(_ v: JustValue) -> Bool {
    switch v.tag {
    case JustValue.tagBool: return v.bits & 1 != 0
    case JustValue.tagInt: return v.int32 != 0
    case JustValue.tagMisc: return false
    case JustValue.tagObj: return !justIsHTMLDDA(v.objPtr)   // document.all is falsy (CORE-24 IsHTMLDDA)
    default:
        if v.tag > JustValue.tagObj { return justToBoolean(v) }   // string / bigint / symbol cells
        let d = v.dbl; return d == d && d != 0
    }
}

/// The int fast paths' overflow exit, out of line so the common path stays
/// `adds; b.vs` instead of computing the double result speculatively.
@inline(never) nonisolated private func justIntOverflow(_ ar: Int32, _ x: Int32, _ y: Int32) -> JustValue {
    ar == 0 ? .arith(Double(x) + Double(y)) : .arith(Double(x) - Double(y))
}

@inline(__always) nonisolated private func justArithInt(_ ar: Int32, _ x: Int32, _ y: Int32) -> JustValue {
    switch ar {
    case 0:
        let (r, o) = x.addingReportingOverflow(y)
        if _slowPath(o) { return justIntOverflow(ar, x, y) }
        return .int(r)
    case 1:
        let (r, o) = x.subtractingReportingOverflow(y)
        if _slowPath(o) { return justIntOverflow(ar, x, y) }
        return .int(r)
    case 2:
        let r = Int64(x) * Int64(y)
        if r >= Int64(Int32.min) && r <= Int64(Int32.max) && !(r == 0 && (x < 0 || y < 0)) { return .int(Int32(r)) }
        return .arith(Double(x) * Double(y))
    case 3: return .int(x & y)
    case 4: return .int(x | y)
    default: return .int(x ^ y)
    }
}

@inline(__always) nonisolated private func justArithNum(_ ar: Int32, _ x: Double, _ y: Double) -> JustValue {
    switch ar {
    case 0: return .arith(x + y)
    case 1: return .arith(x - y)
    case 2: return .arith(x * y)
    case 3: return .int(justDoubleToInt32(x) & justDoubleToInt32(y))
    case 4: return .int(justDoubleToInt32(x) | justDoubleToInt32(y))
    default: return .int(justDoubleToInt32(x) ^ justDoubleToInt32(y))
    }
}

@inline(__always) nonisolated private func justToInt32(_ v: JustValue) -> Int32 {
    v.isInt ? v.int32 : justDoubleToInt32(v.dbl)
}

/// Equality for the fused compare-and-branch subs 4–7 when an operand is not a
/// number: identity for same-type values (canonical bits), undefined == null
/// loosely, everything else false for strict and unsupported for loose.
@inline(never) nonisolated private func justEqualityBranch(_ sub: Int32, _ a: JustValue, _ b: JustValue) -> Bool? {
    let k = sub & 7
    guard k >= 4 else { return nil }
    let loose = k == 4 || k == 5
    var same: Bool
    if a.tag == b.tag {
        // Null and undefined share tagMisc but differ in their payloads.
        same = a.bits == b.bits || (loose && a.isUndefinedOrNull && b.isUndefinedOrNull)
        if !same && (a.isString || a.isBigInt) { return nil }   // PARSE-16: contents compare in justSlowCmpBr
    }
    else if loose { return nil }
    else { same = false }
    return (k == 4 || k == 6) ? same : !same
}

@inline(__always) nonisolated private func justCompare(_ sub: Int32, _ a: JustValue, _ b: JustValue) -> Bool? {
    if a.isInt && b.isInt {
        let x = a.int32, y = b.int32
        switch sub & 7 { case 0: return x < y; case 1: return x <= y; case 2: return x > y; case 3: return x >= y; case 4, 6: return x == y; default: return x != y }
    }
    if a.isNumber && b.isNumber {
        let x = a.number, y = b.number
        switch sub & 7 { case 0: return x < y; case 1: return x <= y; case 2: return x > y; case 3: return x >= y; case 4, 6: return x == y; default: return x != y }
    }
    return nil
}

/// The VM's failure kinds (`fail(kind, detail, atom:)` in justRun), turned into h.exception by justRaise.
nonisolated enum JustError {
    static let none: Int32 = 0
    static let unsupported: Int32 = 1        // detail = Just op: an engine abort, not a JS exception
    static let notAFunction: Int32 = 2
    static let notDefined: Int32 = 3         // atom
    static let stackOverflow: Int32 = 4
    static let tdz: Int32 = 5
    static let notAnObject: Int32 = 6        // atom
    static let notAConstructor: Int32 = 7
}

/// A VM failure as the h.exception channel (D36): a real Error object with JSC's text, or the
/// engine-abort record for a construct outside the compiled subset. Cold: never inlined into the loop.
/// `payload` = the atom (notDefined) or the offending value's bits (PARSE-24: notAFunction / notAConstructor /
/// notAnObject) — one argument register, as before.
@inline(never) nonisolated func justRaise(_ h: JustHeapPtr, _ kind: Int32, _ detail: Int32, _ payload: UInt64) -> JustValue {
    let atom = UInt32(truncatingIfNeeded: payload), v = JustValue(bits: payload)
    switch kind {
    case JustError.notDefined: return justThrow(h, .referenceError, "Can't find variable: \(justAtomToSwiftString(h, atom))")
    // PARSE-24: JSC's base texts with their source appenders (VM/SourceAppender.swift completes them at the unwind).
    case JustError.notAFunction: return justThrowAppended(h, .typeError, justJscNotAFunctionBase(h, v), JustAppender.notAFunction, v)
    case JustError.notAConstructor: return justThrowAppended(h, .typeError, justJscNotAConstructorBase(h, v), JustAppender.evaluating, v)
    case JustError.notAnObject: return justThrowAppended(h, .typeError, justJscNotAnObjectBase(h, v), JustAppender.evaluating, v)
    case JustError.stackOverflow: return justThrow(h, .rangeError, .stackOverflow)
    case JustError.tdz:   // PARSE-24: the unwind names the binding from the identifier site ("Cannot access 'x' before initialization.")
        return justThrowAppended(h, .referenceError, "Cannot access uninitialized variable.", JustAppender.tdzName)
    default: return justAbortUnsupported(h, op: detail)
    }
}

/// CreateGlobalFunctionBinding(N, V, D = false) (ES 9.1.1.4.18) for a script's function declaration: an absent or
/// configurable own property becomes {V, W, E, not C}; otherwise only the value is set. `v` is moved in. (FIX-01)
@inline(never) nonisolated func justDefineGlobalFunction(_ h: JustHeapPtr, _ atom: JustAtom, _ v: JustValue) {
    let g = h.pointee.realmGlobal.unsafelyUnwrapped
    var d = JustPropDesc()
    let found = justGetOwn(h, g, atom, &d)
    if found > 0 { justFree(h, d.value); justFree(h, d.getter); justFree(h, d.setter) }
    if found <= 0 || d.flags & JP.configurable != 0 {
        _ = justDefineValue(h, g, atom, v, flags: JP.writable | JP.enumerable)
    } else {
        justSetOwn(h, g, atom, v)
    }
}

nonisolated private let justVarRefValueOffset = MemoryLayout<JustVarRef>.offset(of: \JustVarRef.value)!

/// quickjs close_var_refs for one ref: the cell takes its own copy of the
/// slot's value and stops pointing into the frame; the frame list's count goes.
@inline(__always) nonisolated func justDetach(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustVarRef>) {
    let v = r.pointee.pvalue.pointee
    justDup(v)
    r.pointee.value = v
    r.pointee.detached = true
    r.pointee.pvalue = (UnsafeMutableRawPointer(r) + justVarRefValueOffset).assumingMemoryBound(to: JustValue.self)
    justReleaseVarRef(h, r)
}

/// A function object for `code`, its var refs taken from the running frame
/// (quickjs js_closure2).
nonisolated private func justClosure(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>,
                                     _ frame: UnsafeMutablePointer<JustFrame>,
                                     _ argv: UnsafeMutablePointer<JustValue>, _ locs: UnsafeMutablePointer<JustValue>,
                                     _ parent: UnsafeMutablePointer<JustObject>?) -> UnsafeMutablePointer<JustObject> {
    let fn = justNewObjectOnShape(h, h.pointee.realm.pointee.functionRoot, classID: JustClass.bytecodeFunction.rawValue,
                                  flags: JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength)   // both on first observation
    fn.pointee.a = UInt64(UInt(bitPattern: code))
    let n = Int(code.pointee.closureVarCount)
    if n > 0 {
        let refs = justAllocRefArray(h, n)
        for k in 0..<n {
            let cv = code.pointee.closureVars[k]
            if cv.isLocal {
                let pv = (cv.isArg ? argv : locs) + Int(cv.index)
                var r = frame.pointee.openRefs
                while let rr = r, rr.pointee.pvalue != pv { r = rr.pointee.nextOpen }
                let ref: UnsafeMutablePointer<JustVarRef>
                if let found = r {
                    ref = found
                } else {
                    ref = justNewVarRef(h, cv.index, pv)       // count 1: the frame's list
                    ref.pointee.nextOpen = frame.pointee.openRefs
                    frame.pointee.openRefs = ref
                }
                ref.pointee.rc &+= 1
                refs[k] = ref
            } else {
                let ref = justFnVarRefs(parent.unsafelyUnwrapped)[Int(cv.index)]
                ref.pointee.rc &+= 1
                refs[k] = ref
            }
        }
        fn.pointee.b = UInt64(UInt(bitPattern: refs))
    }
    return fn
}

/// The profiling marker's body: a breakpoint target for bench/step's libstep.
nonisolated(unsafe) var justMarkerHits = 0
@inline(never) nonisolated func justMarkerHit() { justMarkerHits &+= 1 }

@inline(__always) nonisolated private func justInlineSlot(_ o: UnsafeMutablePointer<JustObject>, _ i: Int32) -> UnsafeMutablePointer<JustValue> {
    (UnsafeMutableRawPointer(o) + MemoryLayout<JustObject>.stride).assumingMemoryBound(to: JustValue.self) + Int(i)
}

/// PERF-FIELD-QUICK off switch (A/B): `JUST_FIELD_QUICK_OFF=1` keeps getArgField, Array `length` reads, one-argument
/// push sites and plain JS calls on their generic ops. Read only where a site is about to be quickened.
nonisolated let justFieldQuickOff = getenv("JUST_FIELD_QUICK_OFF") != nil

/// PERF-NATIVE-CALL off switch (A/B): `JUST_NATIVE_QUICK_OFF=1` keeps the method reads `getField2Out` / `getField2Str`
/// cover on the generic getField2. Read only where a site is about to be quickened.
nonisolated let justNativeQuickOff = getenv("JUST_NATIVE_QUICK_OFF") != nil

/// PERF-FIELD-QUICK: Array.prototype.push, having appended one value to an Array, turns the `callMethod` that called
/// it into `callMethodPush`. Only when the VM's native-call arm called it directly: that arm leaves the caller frame's
/// resumeIP at the call op and h.vmSP at the operand top, so the callee slot of a one-argument method call
/// (`[this, func, arg]`) is vmSP - 2. Any other route to the native (justCall from a native or the host, call / apply /
/// bind, Reflect.apply, an iteration callback) has another function, or none, in that slot and is left alone.
@inline(never) nonisolated func justQuickenPushSite(_ h: JustHeapPtr, _ callee: UnsafeMutableRawPointer) {
    guard !justFieldQuickOff, let top = h.pointee.vmFP, top > h.pointee.frames, let sp = h.pointee.vmSP else { return }
    let f = top - 1
    guard let ip = f.pointee.resumeIP, ip.pointee == Int32(JOp.callMethod.rawValue) || ip.pointee == Int32(JOp.callMethodN.rawValue), ip[1] == 1,
          sp - 3 >= f.pointee.locs + Int(f.pointee.code.pointee.varCount),
          (sp - 2).pointee.bits == JustValue.obj(callee.assumingMemoryBound(to: JustObject.self)).bits else { return }
    UnsafeMutablePointer(mutating: ip).pointee = Int32(JOp.callMethodPush.rawValue)
}
/// The native behind `callMethodPush`'s guard.
@inline(__always) nonisolated func justIsArrayPushNative(_ o: UnsafeMutablePointer<JustObject>) -> Bool {
    o.pointee.a == UInt64(UInt(bitPattern: unsafeBitCast(justArrayPushFn, to: Int.self)))
}
/// `callMethodPush` at `ip` with operands [this, func, v] below `sp`: when func is this realm's Array.prototype.push
/// and `this` an Array that takes the value without throwing or running code (room in the block, or the block
/// grows), append it (the value moves from its operand slot into the array), release the operands as the call
/// would, deliver the new length to the op's dest and return the new operand top. nil: none of that happened.
@inline(never) nonisolated func justPushSiteOp(_ h: JustHeapPtr, _ ip: UnsafePointer<Int32>, _ sp: UnsafeMutablePointer<JustValue>,
                                               _ locs: UnsafeMutablePointer<JustValue>) -> UnsafeMutablePointer<JustValue>? {
    let calleeP = sp - 3
    let fv = (calleeP + 1).pointee, tv = calleeP.pointee
    guard ip[1] == 1, fv.isObj, justClassRealmWord(fv.objPtr) == h.pointee.realmKeyNative, justIsArrayPushNative(fv.objPtr),
          tv.isObj, tv.objPtr.pointee.classID == JustClass.array.rawValue else { return nil }
    var n = justArrayPushInPlace(tv.objPtr, (sp - 1).pointee)
    if _slowPath(n < 0) {
        n = justArrayPushGrow(h, tv.objPtr, (sp - 1).pointee)
        if n < 0 { return nil }
    }
    let flags = ip[2]
    if flags & JustCallFlags.thisBorrowed == 0 { justFree(h, tv) }
    if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, fv) }
    let dest = ip[3]
    if dest == -1 { calleeP.pointee = .int(n); return calleeP + 1 }
    if dest != -2 { let p = locs + Int(dest & 0xFFFF); let old = p.pointee; p.pointee = .int(n); justFree(h, old) }
    return calleeP
}

/// Quickening: rewrite this instruction's op word, unless it was de-specialized before.
@inline(__always) nonisolated func justQuicken(_ ip: UnsafePointer<Int32>, _ op: JOp) {
    if ip.pointee & 0x100 == 0 { UnsafeMutablePointer(mutating: ip).pointee = Int32(op.rawValue) }
}
/// The per-operator quickened form of rbinLL / rbinLK for operator `ar` (0 add … 7 sar).
@inline(__always) nonisolated private func justRbinPerOp(_ ar: Int32, _ isLK: Bool) -> JOp {
    let base = isLK ? JOp.raddLKi.rawValue : JOp.raddLLi.rawValue
    switch ar {
    case 0: return JOp(rawValue: base)!
    case 1: return JOp(rawValue: base + 1)!
    case 2: return isLK ? .rmulLKi : .rmulLLi
    case 3: return JOp(rawValue: base + 2)!
    case 4: return JOp(rawValue: base + 3)!
    case 5: return JOp(rawValue: base + 4)!
    case 6: return JOp(rawValue: base + 5)!
    default: return JOp(rawValue: base + 6)!
    }
}
/// A specialized op's guard failed: back to the generic op for good.
@inline(__always) nonisolated private func justDespecialize(_ ip: UnsafePointer<Int32>, _ op: JOp) {
    UnsafeMutablePointer(mutating: ip).pointee = Int32(op.rawValue) | 0x100
}

/// PERF-NATIVE-CALL: after justVMPrimGetPush answered a getField2 on `rv` through `ic`: is the site a string
/// primitive reading an own data slot of the current realm's %String.prototype% (the entry justICStringProtoFill
/// writes)? Then `getField2Str` reads the same slot under the same shape test.
@inline(never) nonisolated private func justStrMethodSite(_ h: JustHeapPtr, _ rv: JustValue, _ atom: JustAtom,
                                                           _ ic: UnsafeMutablePointer<JustIC>) -> Bool {
    guard !justNativeQuickOff, rv.isString, atom != JA.length, !justAtomIsIndex(atom),
          let p = justIntrinsicObject(h, .stringProto), !justShapeIsDict(p.pointee.shape) else { return false }
    return p.pointee.shape == ic.pointee.shape && ic.pointee.holder == nil
}

/// Runs `entry` as a global script; returns its completion value (owned)
/// or `.exception` with h.exception set (or h.unsupportedOp for an engine abort).
/// Re-entrant (CORE-14): a script run from a native (host eval) starts above the running VM's stack.
nonisolated func justRun(_ h: JustHeapPtr, _ entry: UnsafeMutablePointer<JustCode>) -> JustValue {
    let base = h.pointee.vmSP ?? h.pointee.stack
    guard base + Int(entry.pointee.varCount) + Int(entry.pointee.stackSize) + 4 < h.pointee.stack + h.pointee.stackCap,
          (h.pointee.vmFP ?? h.pointee.frames) < h.pointee.frames + h.pointee.frameCap,
          !justNativeStackExhausted(h)                                                       // FIX-DEEPNEST
    else { return justThrow(h, .rangeError, .stackOverflow) }
    if let bindings = entry.pointee.info.scriptBindings, !justScriptDeclare(h, bindings.pointee) {
        return .exception
    }
    let nv = Int(entry.pointee.varCount)
    for i in 0..<nv { (base + i).initialize(to: .undefined) }
    return justExecute(h, entry, fn: nil, this: .obj(h.pointee.realm.pointee.global), callee: base, argv: base, locs: base,
                       sp: base + nv, nArgs: 0, actualArgCount: 0, flags: JustCallFlags.funcBorrowed | JustCallFlags.thisBorrowed)
}

/// [[Call]] / [[Construct]] of a bytecode function from outside the loop (justCall/justConstruct, CORE-14): one Swift
/// frame per native→JS entry, none per JS→JS call. Args borrowed (dup'd into the new frame, which owns them);
/// `thisV` borrowed (for a construct: the new object, owned and returned unless the body returns an object).
/// PARSE-19: a construct puts `newTarget` (borrowed) in the slot after the callee, as the VM's callCtor does, so
/// `new.target` / `super()` read it from `fp.callee + 1` whichever way the frame was entered.
@inline(__always) nonisolated func justCallBytecode(_ h: JustHeapPtr, _ fn: UnsafeMutablePointer<JustObject>, _ thisV: JustValue,
                                  _ args: UnsafePointer<JustValue>?, _ argc: Int, construct: Bool,
                                  newTarget: JustValue = .undefined, realmFlags: Int32 = 0) -> JustValue {
    let code = justFnCode(fn)
    let base = h.pointee.vmSP ?? h.pointee.stack
    let ac = Int(code.pointee.argCount)
    let nArgs = argc < ac ? ac : argc
    let nv = Int(code.pointee.varCount)
    let need: Int = 2 + nArgs + nv + Int(code.pointee.stackSize) + 4      // split for older type checkers (CI)
    let stackEnd: UnsafeMutablePointer<JustValue> = h.pointee.stack + h.pointee.stackCap
    let frameTop: UnsafeMutablePointer<JustFrame> = h.pointee.vmFP ?? h.pointee.frames
    let frameEnd: UnsafeMutablePointer<JustFrame> = h.pointee.frames + h.pointee.frameCap
    guard base + need < stackEnd, frameTop < frameEnd, !justNativeStackExhausted(h) else {   // FIX-DEEPNEST
        if construct { justFree(h, thisV) }
        return justThrow(h, .rangeError, .stackOverflow)
    }
    // FIX-02 OrdinaryCallBindThis: a sloppy callee boxes a primitive `this` (ToObject) for the whole activation.
    var thisV = thisV
    var boxed = false
    if _slowPath(!thisV.isObj), !construct, !thisV.isUndefinedOrNull, !code.pointee.isStrict {
        thisV = justToObject(h, thisV); boxed = true
    }
    base.initialize(to: .obj(fn))
    (base + 1).initialize(to: construct ? newTarget : thisV)
    let argv = base + 2
    var i = 0
    while i < argc { let v = args.unsafelyUnwrapped[i]; justDup(v); (argv + i).initialize(to: v); i &+= 1 }
    while i < nArgs + nv { (argv + i).initialize(to: .undefined); i &+= 1 }
    var flags = JustCallFlags.funcBorrowed | JustCallFlags.thisBorrowed
    if construct { flags |= JustCallFlags.ctor | realmFlags }
    let r = justExecute(h, code, fn: fn, this: thisV, callee: base, argv: argv, locs: argv + nArgs, sp: argv + nArgs + nv,
                        nArgs: Int32(truncatingIfNeeded: nArgs), actualArgCount: Int32(argc), flags: flags)
    if boxed { justFree(h, thisV) }
    return r
}

/// One VM activation group: the base frame goes at h.vmFP (the running loop's first free frame, or frame 0), its
/// slots at h.vmSP. The loop publishes both before every native call so a native's justCall nests above it; they
/// are restored when this group returns.
nonisolated private func justExecute(_ h: JustHeapPtr, _ entry: UnsafeMutablePointer<JustCode>, fn: UnsafeMutablePointer<JustObject>?,
                                     this: JustValue, callee: UnsafeMutablePointer<JustValue>, argv: UnsafeMutablePointer<JustValue>,
                                     locs: UnsafeMutablePointer<JustValue>, sp: UnsafeMutablePointer<JustValue>,
                                     nArgs: Int32, actualArgCount: Int32, flags: Int32) -> JustValue {
    let savedSP = h.pointee.vmSP, savedFP = h.pointee.vmFP
    let base = savedFP ?? h.pointee.frames
    base.pointee = (JustFrame(code: entry, fn: fn, thisV: this, openRefs: nil, callee: callee, argv: argv,
                                  locs: locs, resumeIP: nil, nArgs: nArgs, actualArgCount: actualArgCount, flags: flags | JustCallFlags.base, dest: -1))
    let r = justLoop(h, base, sp)
    h.pointee.vmSP = savedSP; h.pointee.vmFP = savedFP
    return r
}

/// A synchronous native Array method returns to the same host stack and VM stack boundary after
/// each callback. Cache that boundary and its frame layout for the duration of the method. A
/// mismatched realm, stack boundary, guard or receiver takes the ordinary callback entry.
nonisolated struct JustArrayCallbackEntry {
    private let frame: JustFrame
    private let frameTop: UnsafeMutablePointer<JustFrame>
    private let initialSP: UnsafeMutablePointer<JustValue>
    private let end: UnsafeMutablePointer<JustValue>
    private let nativeFloor: UInt

    init?(_ h: JustHeapPtr, function: UnsafeMutablePointer<JustObject>, this: JustValue, count: Int) {
        let code = justFnCode(function)
        guard function.pointee.realm == h.pointee.realmIndex,
              this.isUndefinedOrNull || this.isObj || code.pointee.isStrict,
              let base = h.pointee.vmSP, let fp = h.pointee.vmFP else { return nil }
        let nArgs = max(count, Int(code.pointee.argCount)), argv = base + 2
        let locs = argv + nArgs, sp = locs + Int(code.pointee.varCount)
        frameTop = fp
        initialSP = sp
        end = sp + Int(code.pointee.stackSize) + 4
        frame = JustFrame(code: code, fn: function, thisV: this, openRefs: nil, callee: base,
                          argv: argv, locs: locs, resumeIP: nil, nArgs: Int32(nArgs), actualArgCount: Int32(count),
                          flags: JustCallFlags.base | JustCallFlags.funcBorrowed | JustCallFlags.thisBorrowed, dest: -1)
        #if canImport(Darwin)
        nativeFloor = UInt(bitPattern: pthread_self()) == h.pointee.nativeStackThread ? h.pointee.nativeStackFloor : justNativeStackFloorRefresh(h)
        #else
        nativeFloor = 0
        #endif
    }

    @inline(__always) func invoke(_ h: JustHeapPtr, _ args: UnsafePointer<JustValue>, count: Int, consuming: Int) -> JustValue? {
        let f = frame.fn.unsafelyUnwrapped
        var marker: UInt8 = 0
        guard f.pointee.realm == h.pointee.realmIndex, frame.callee == h.pointee.vmSP, frameTop == h.pointee.vmFP,
              end < h.pointee.stack + h.pointee.stackCap, frameTop < h.pointee.frames + h.pointee.frameCap,
              withUnsafePointer(to: &marker, { UInt(bitPattern: $0) }) >= nativeFloor else { return nil }
        frame.callee.pointee = .obj(f)
        (frame.callee + 1).pointee = frame.thisV
        for i in 0..<count {
            let v = args[i]
            if i >= consuming { justDup(v) }
            frame.argv[i] = v
        }
        var p = frame.argv + count
        while p < initialSP { p.pointee = .undefined; p += 1 }
        frameTop.pointee = frame
        let result = justLoop(h, frameTop, initialSP)
        h.pointee.vmFP = frameTop
        h.pointee.vmSP = frame.callee
        return result
    }

    /// PERF-ARRAY-INPLACE: the callback for `iteration`'s current element, then for each following index that is
    /// an own element of the dense Array, entered from this one loop. The boundary guards are those of `invoke`,
    /// taken once: between two callbacks only `justArrIterationApply` and an element read run, neither of which
    /// runs JS, so the VM stack, frame stack and native stack are where the first check found them. Returns the
    /// exception of the callback for the current element, or `.undefined` with the iteration's `state` set
    /// (finished, failed, or resume at `index` with the ordinary fetch). nil = a guard failed, nothing ran.
    @inline(__always) func iterate(_ h: JustHeapPtr, _ iteration: UnsafeMutablePointer<JustArrayIteration>) -> JustValue? {
        let f = frame.fn.unsafelyUnwrapped
        var marker: UInt8 = 0
        guard f.pointee.realm == h.pointee.realmIndex, frame.callee == h.pointee.vmSP, frameTop == h.pointee.vmFP,
              end < h.pointee.stack + h.pointee.stackCap, frameTop < h.pointee.frames + h.pointee.frameCap,
              withUnsafePointer(to: &marker, { UInt(bitPattern: $0) }) >= nativeFloor else { return nil }
        let o = iteration.pointee.object, array = JustValue.obj(o)
        let callee = frame.callee, argv = frame.argv
        var element = iteration.pointee.element
        var k = iteration.pointee.index
        // Every method but map (stores the result) and every (stops) only drops the element after a falsy result.
        let method = iteration.pointee.method
        let falsyDrops = method != JustArrCb.map && method != JustArrCb.every
        while true {
            callee.pointee = .obj(f)
            (callee + 1).pointee = frame.thisV
            justDup(element)
            argv[0] = element
            argv[1] = justNumberFromInt64(k)
            justDup(array)
            argv[2] = array
            var p = argv + 3
            while p < initialSP { p.pointee = .undefined; p += 1 }
            frameTop.pointee = frame
            let result = justLoop(h, frameTop, initialSP)
            h.pointee.vmFP = frameTop
            h.pointee.vmSP = callee
            if result.isException { return result }
            if falsyDrops && (result.bits == JustValue.falseValue.bits || result.bits == JustValue.undefined.bits) {
                justFree(h, element)
            } else {
                let applied = justArrIterationApply(h, iteration, result)
                if applied != 0 {
                    iteration.pointee.state = applied > 0 ? JustArrayIteration.finished : JustArrayIteration.failed
                    return .undefined
                }
            }
            k += iteration.pointee.step
            iteration.pointee.index = k
            guard iteration.pointee.inRange, f.pointee.realm == h.pointee.realmIndex,
                  justArrIsArrayClass(o), !justElemIsDict(o), k < Int64(justElemCount(o)) else { break }
            element = justElemPtr(o).unsafelyUnwrapped[Int(k)]
            if element.isUninitialized { break }
            justDup(element)
            iteration.pointee.element = element
        }
        iteration.pointee.state = JustArrayIteration.resume
        return .undefined
    }
}

/// CORE-20: a parked generator / async activation continues (VM/Suspend.swift justSuspendResume): justExecute with
/// the frame's open var refs and a start word; the base frame's callee slot holds the generator / async state object
/// (borrowed), `fn` and `this` are borrowed from its record.
nonisolated func justResumeActivation(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>, fn: UnsafeMutablePointer<JustObject>,
                                      this: JustValue, callee: UnsafeMutablePointer<JustValue>, argv: UnsafeMutablePointer<JustValue>,
                                      locs: UnsafeMutablePointer<JustValue>, sp: UnsafeMutablePointer<JustValue>, nArgs: Int32,
                                      ip: UnsafePointer<Int32>, openRefs: UnsafeMutablePointer<JustVarRef>?) -> JustValue {
    let savedSP = h.pointee.vmSP, savedFP = h.pointee.vmFP
    let base = savedFP ?? h.pointee.frames
    base.pointee = (JustFrame(code: code, fn: fn, thisV: this, openRefs: openRefs, callee: callee, argv: argv,
                                  locs: locs, resumeIP: ip, nArgs: nArgs, actualArgCount: 0,
                                  flags: JustCallFlags.funcBorrowed | JustCallFlags.thisBorrowed | JustCallFlags.base, dest: -1))
    let r = justLoop(h, base, sp)
    h.pointee.vmSP = savedSP; h.pointee.vmFP = savedFP
    return r
}

/// The interpreter loop, from the base frame `base` (already initialised) with operand top `sp0`.
nonisolated private func justLoop(_ h: JustHeapPtr, _ base: UnsafeMutablePointer<JustFrame>,
                                  _ sp0: UnsafeMutablePointer<JustValue>) -> JustValue {
    let frames = base


    // The hot state the compiler should keep in registers: ip, sp, argv,
    // locs, fp. Everything else is read through fp when an op needs it.
    var fp = frames
    var code = fp.pointee.code
    var ics = code.pointee.ics
    var ip = fp.pointee.resumeIP ?? UnsafePointer<Int32>(code.pointee.ops)   // CORE-20: a resumed activation's start word
    var argv = fp.pointee.argv
    var locs = fp.pointee.locs
    var sp = sp0
    // FIX-REALMCALL: the activation's realm (constant: a foreign-realm callee runs in a nested activation) as the call
    // guards' key: `justClassRealmWord(callee) ^ rk` is 0 for a native, `justRealmBC` for a bytecode function of it.
    let rk = h.pointee.realmKeyNative

    @inline(__always) func fail(_ kind: Int32, _ detail: Int32 = 0, atom: UInt32 = 0) -> JustValue {
        justRaise(h, kind, detail, UInt64(atom))
    }
    @inline(__always) func fail(_ kind: Int32, _ detail: Int32 = 0, value: JustValue) -> JustValue {
        justRaise(h, kind, detail, value.bits)
    }

    while true {
        let w = Int32(UnsafeRawPointer(ip).load(as: UInt8.self))   // the op byte; bit 0x100 of the word = do not specialize again
        // CORE-15: a throwing op leaves with `break unwind` (operands still on the stack, ip at its first word);
        // the normal path never reaches the code after this block.
        unwind: do {
        switch unsafeBitCast(UnsafeRawPointer(ip).load(as: UInt8.self), to: JOp.self) {
        case .nop:
            ip += 1
        case .pushInt:
            sp.pointee = .int(ip[1]); sp += 1; ip += 2
        case .pushUndef: sp.pointee = .undefined; sp += 1; ip += 1
        case .pushNull: sp.pointee = .null; sp += 1; ip += 1
        case .pushTrue: sp.pointee = .trueValue; sp += 1; ip += 1
        case .pushFalse: sp.pointee = .falseValue; sp += 1; ip += 1
        case .pushDouble:
            let lo = UInt64(UInt32(bitPattern: ip[1])), hi = UInt64(UInt32(bitPattern: ip[2]))
            sp.pointee = JustValue(bits: lo | hi << 32); sp += 1; ip += 3

        // ---- locals, arguments, closure cells -------------------------
        case .getLoc:
            let v = locs[Int(ip[1])]; justDup(v); sp.pointee = v; sp += 1; ip += 2
        case .getLocB:
            sp.pointee = locs[Int(ip[1])]; sp += 1; ip += 2
        case .putLoc:
            sp -= 1
            let p = locs + Int(ip[1]); let old = p.pointee; p.pointee = sp.pointee; justFree(h, old); ip += 2
        case .setLoc:
            let v = (sp - 1).pointee; justDup(v)
            let p = locs + Int(ip[1]); let old = p.pointee; p.pointee = v; justFree(h, old); ip += 2
        case .getArg:
            let v = argv[Int(ip[1])]; justDup(v); sp.pointee = v; sp += 1; ip += 2
        case .getArgB:
            sp.pointee = argv[Int(ip[1])]; sp += 1; ip += 2
        case .putArg:
            sp -= 1
            let p = argv + Int(ip[1]); let old = p.pointee; p.pointee = sp.pointee; justFree(h, old); ip += 2
        case .setArg:
            let v = (sp - 1).pointee; justDup(v)
            let p = argv + Int(ip[1]); let old = p.pointee; p.pointee = v; justFree(h, old); ip += 2
        case .getLocCheck:
            let v = locs[Int(ip[1])]
            if v.bits == JustValue.uninitialized.bits { _ = fail(JustError.tdz); break unwind }
            justDup(v); sp.pointee = v; sp += 1; ip += 2
        case .setLocUninit:
            let p = locs + Int(ip[1]); let old = p.pointee; p.pointee = .uninitialized; justFree(h, old); ip += 2
        case .getVarRef:
            let v = justFnVarRefs(fp.pointee.fn.unsafelyUnwrapped)[Int(ip[1])].pointee.pvalue.pointee
            justDup(v); sp.pointee = v; sp += 1; ip += 2
        case .getVarRefCheck:
            let v = justFnVarRefs(fp.pointee.fn.unsafelyUnwrapped)[Int(ip[1])].pointee.pvalue.pointee
            if v.bits == JustValue.uninitialized.bits { _ = fail(JustError.tdz); break unwind }
            justDup(v); sp.pointee = v; sp += 1; ip += 2
        case .putVarRef:
            sp -= 1
            let p = justFnVarRefs(fp.pointee.fn.unsafelyUnwrapped)[Int(ip[1])].pointee.pvalue
            let old = p.pointee; p.pointee = sp.pointee; justFree(h, old); ip += 2
        case .putVarRefCheck:
            sp -= 1
            let p = justFnVarRefs(fp.pointee.fn.unsafelyUnwrapped)[Int(ip[1])].pointee.pvalue
            let old = p.pointee
            if old.bits == JustValue.uninitialized.bits { sp += 1; _ = fail(JustError.tdz); break unwind }
            p.pointee = sp.pointee; justFree(h, old); ip += 2
        case .closeLoc:
            let pv = locs + Int(ip[1])
            let f = fp
            var prev: UnsafeMutablePointer<JustVarRef>? = nil
            var r = f.pointee.openRefs
            while let rr = r {
                let next = rr.pointee.nextOpen
                if rr.pointee.pvalue == pv {
                    if let pp = prev { pp.pointee.nextOpen = next } else { f.pointee.openRefs = next }
                    justDetach(h, rr)
                    break
                }
                prev = rr; r = next
            }
            ip += 2
        case .incLoc:
            let p = locs + Int(ip[1]); let v = p.pointee
            if v.isInt && v.int32 != Int32.max { p.pointee = .int(v.int32 &+ 1) }
            else if v.isNumber { p.pointee = .arith(v.number + 1) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            ip += 2
        case .decLoc:
            let p = locs + Int(ip[1]); let v = p.pointee
            if v.isInt && v.int32 != Int32.min { p.pointee = .int(v.int32 &- 1) }
            else if v.isNumber { p.pointee = .arith(v.number - 1) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            ip += 2
        case .arithLocLoc:
            let ar = ip[1]
            let a = locs[Int(ip[2])], b = locs[Int(ip[3])]
            if a.isInt && b.isInt { sp.pointee = justArithInt(ar, a.int32, b.int32) }
            else if a.isNumber && b.isNumber { sp.pointee = justArithNum(ar, a.number, b.number) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            sp += 1; ip += 4
        case .arithLocImm:
            let ar = ip[1]
            let a = locs[Int(ip[2])], k = ip[3]
            if a.isInt { sp.pointee = justArithInt(ar, a.int32, k) }
            else if a.isNumber { sp.pointee = justArithNum(ar, a.number, Double(k)) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            sp += 1; ip += 4

        case .arithConst:
            let ar = ip[1]
            let lo = UInt64(UInt32(bitPattern: ip[2])), hi = UInt64(UInt32(bitPattern: ip[3]))
            let a = (sp - 1).pointee
            guard a.isNumber else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            let k = Double(bitPattern: lo | hi << 32)
            if a.isInt, let ki = Int32(exactly: k) { (sp - 1).pointee = justArithInt(ar, a.int32, ki) }
            else { (sp - 1).pointee = justArithNum(ar, a.number, k) }
            ip += 4
        case .cmpLocLoc, .cmpLocImm:
            let a = locs[Int(ip[2])]
            let b = w == Int32(JOp.cmpLocLoc.rawValue) ? locs[Int(ip[3])] : JustValue.int(ip[3])
            guard let c = justCompare(ip[1], a, b) else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            sp.pointee = .bool(c); sp += 1; ip += 4
        case .addLoc:
            let p = locs + Int(ip[1]); let v = p.pointee
            if v.isInt { p.pointee = justArithInt(0, v.int32, ip[2]) }
            else if v.isNumber { p.pointee = .arith(v.number + Double(ip[2])) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            ip += 3

        // ---- register form ------------------------------------------------
        case .rbin, .rbini:
            @inline(__always) func rd(_ r: Int32) -> JustValue {
                switch r >> 28 {
                case 0: return locs[Int(r)]
                case 1: return argv[Int(r & 0x0FFF_FFFF)]
                default: return .int((r << 4) >> 4)
                }
            }
            let a = rd(ip[3]), b = rd(ip[4])
            let ar = ip[1]
            var r: JustValue
            if w == Int32(JOp.rbini.rawValue) {
                guard a.isInt && b.isInt else { justDespecialize(ip, .rbin); continue }
                let x = a.int32, y = b.int32
                switch ar {
                case 0: let (q, o) = x.addingReportingOverflow(y); if _slowPath(o) { justDespecialize(ip, .rbin); continue }; r = .int(q)
                case 1: let (q, o) = x.subtractingReportingOverflow(y); if _slowPath(o) { justDespecialize(ip, .rbin); continue }; r = .int(q)
                case 3: r = .int(x & y)
                case 4: r = .int(x | y)
                case 5: r = .int(x ^ y)
                case 6: r = .int(x << (UInt32(bitPattern: y) & 31))
                case 7: r = .int(x >> (UInt32(bitPattern: y) & 31))
                default: justDespecialize(ip, .rbin); continue
                }
            } else {
                guard a.isNumber && b.isNumber else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
                if ar >= 6 {
                    let x = justToInt32(a), sh = UInt32(bitPattern: justToInt32(b)) & 31
                    switch ar {
                    case 6: r = .int(x << sh)
                    case 7: r = .int(x >> sh)
                    default:
                        let u = UInt32(bitPattern: x) >> sh
                        r = u <= UInt32(Int32.max) ? .int(Int32(u)) : .arith(Double(u))
                    }
                } else if a.isInt && b.isInt { r = justArithInt(ar, a.int32, b.int32) }
                else { r = justArithNum(ar, a.number, b.number) }
                if ip[5] != 0, !r.isInt { r = .int(justDoubleToInt32(r.dbl)) }
                if a.isInt, b.isInt, r.isInt, ar != 2, ar != 8 { justQuicken(ip, .rbini) }
            }
            if ip[2] < 0 { sp.pointee = r; sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = r; if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rbinLL, .rbinLK, .rbinLLi, .rbinLKi, .rbinAK, .rbinAKi:
            let isAK = w == Int32(JOp.rbinAK.rawValue) || w == Int32(JOp.rbinAKi.rawValue)
            let a = isAK ? argv[Int(ip[3])] : locs[Int(ip[3])]
            let isLK = isAK || w == Int32(JOp.rbinLK.rawValue) || w == Int32(JOp.rbinLKi.rawValue)
            let b = isLK ? JustValue.int(ip[4]) : locs[Int(ip[4])]
            let generic: JOp = isAK ? .rbinAK : (isLK ? .rbinLK : .rbinLL)
            let ar = ip[1]
            var r: JustValue
            if w == Int32(JOp.rbinLLi.rawValue) || w == Int32(JOp.rbinLKi.rawValue) || w == Int32(JOp.rbinAKi.rawValue) {
                guard a.isInt && b.isInt else { justDespecialize(ip, generic); continue }
                let x = a.int32, y = b.int32
                switch ar {
                case 0: let (q, o) = x.addingReportingOverflow(y); if _slowPath(o) { justDespecialize(ip, generic); continue }; r = .int(q)
                case 1: let (q, o) = x.subtractingReportingOverflow(y); if _slowPath(o) { justDespecialize(ip, generic); continue }; r = .int(q)
                case 3: r = .int(x & y)
                case 4: r = .int(x | y)
                case 5: r = .int(x ^ y)
                case 6: r = .int(x << (UInt32(bitPattern: y) & 31))
                case 7: r = .int(x >> (UInt32(bitPattern: y) & 31))
                default: justDespecialize(ip, generic); continue
                }
            } else {
                guard a.isNumber && b.isNumber else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
                if ar >= 6 {
                    let x = justToInt32(a), sh = UInt32(bitPattern: justToInt32(b)) & 31
                    switch ar {
                    case 6: r = .int(x << sh)
                    case 7: r = .int(x >> sh)
                    default:
                        let u = UInt32(bitPattern: x) >> sh
                        r = u <= UInt32(Int32.max) ? .int(Int32(u)) : .arith(Double(u))
                    }
                } else if a.isInt && b.isInt { r = justArithInt(ar, a.int32, b.int32) }
                else { r = justArithNum(ar, a.number, b.number) }
                if ip[5] != 0, !r.isInt { r = .int(justDoubleToInt32(r.dbl)) }
                if a.isInt, b.isInt, r.isInt, ar != 8, !(isAK && ar == 2) { justQuicken(ip, isAK ? .rbinAKi : justRbinPerOp(ar, isLK)) }
            }
            if ip[2] < 0 { sp.pointee = r; sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = r; if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        // Per-operator quickened register ops (both operands ints; dst -1 = push). One handler per op.
        case .raddLLi:
            let a = locs[Int(ip[3])], b = locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLL); continue }
            let (q, o) = a.int32.addingReportingOverflow(b.int32)
            if _slowPath(o && ip[5] == 0) { justDespecialize(ip, .rbinLL); continue }   // t = 1: the wrapped value is ToInt32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rsubLLi:
            let a = locs[Int(ip[3])], b = locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLL); continue }
            let (q, o) = a.int32.subtractingReportingOverflow(b.int32)
            if _slowPath(o && ip[5] == 0) { justDespecialize(ip, .rbinLL); continue }   // t = 1: the wrapped value is ToInt32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .randLLi:
            let a = locs[Int(ip[3])], b = locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLL); continue }
            let q = a.int32 & b.int32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rorLLi:
            let a = locs[Int(ip[3])], b = locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLL); continue }
            let q = a.int32 | b.int32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rxorLLi:
            let a = locs[Int(ip[3])], b = locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLL); continue }
            let q = a.int32 ^ b.int32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rshlLLi:
            let a = locs[Int(ip[3])], b = locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLL); continue }
            let q = a.int32 << (UInt32(bitPattern: b.int32) & 31)
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rsarLLi:
            let a = locs[Int(ip[3])], b = locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLL); continue }
            let q = a.int32 >> (UInt32(bitPattern: b.int32) & 31)
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .raddLKi:
            let a = locs[Int(ip[3])], b = JustValue.int(ip[4])
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLK); continue }
            let (q, o) = a.int32.addingReportingOverflow(b.int32)
            if _slowPath(o && ip[5] == 0) { justDespecialize(ip, .rbinLK); continue }   // t = 1: the wrapped value is ToInt32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rsubLKi:
            let a = locs[Int(ip[3])], b = JustValue.int(ip[4])
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLK); continue }
            let (q, o) = a.int32.subtractingReportingOverflow(b.int32)
            if _slowPath(o && ip[5] == 0) { justDespecialize(ip, .rbinLK); continue }   // t = 1: the wrapped value is ToInt32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .randLKi:
            let a = locs[Int(ip[3])], b = JustValue.int(ip[4])
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLK); continue }
            let q = a.int32 & b.int32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rorLKi:
            let a = locs[Int(ip[3])], b = JustValue.int(ip[4])
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLK); continue }
            let q = a.int32 | b.int32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rxorLKi:
            let a = locs[Int(ip[3])], b = JustValue.int(ip[4])
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLK); continue }
            let q = a.int32 ^ b.int32
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rshlLKi:
            let a = locs[Int(ip[3])], b = JustValue.int(ip[4])
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLK); continue }
            let q = a.int32 << (UInt32(bitPattern: b.int32) & 31)
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rsarLKi:
            let a = locs[Int(ip[3])], b = JustValue.int(ip[4])
            guard a.isInt && b.isInt else { justDespecialize(ip, .rbinLK); continue }
            let q = a.int32 >> (UInt32(bitPattern: b.int32) & 31)
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rmulLLi, .rmulLKi:
            // CORE-23: `*` per operator. An overflow (or a -0 without the `|0` tail) goes back to the generic op.
            let a = locs[Int(ip[3])]
            let b = w == Int32(JOp.rmulLKi.rawValue) ? JustValue.int(ip[4]) : locs[Int(ip[4])]
            guard a.isInt && b.isInt else { justDespecialize(ip, w == Int32(JOp.rmulLKi.rawValue) ? .rbinLK : .rbinLL); continue }
            let (q, o) = a.int32.multipliedReportingOverflow(by: b.int32)
            if _slowPath(o || (q == 0 && (a.int32 | b.int32) < 0 && ip[5] == 0)) {
                justDespecialize(ip, w == Int32(JOp.rmulLKi.rawValue) ? .rbinLK : .rbinLL); continue
            }
            if ip[2] < 0 { sp.pointee = .int(q); sp += 1 }
            else { let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .int(q); if _slowPath(old.isObj) { justFree(h, old) } }
            ip += 6
        case .rcmpBr:
            @inline(__always) func rd(_ r: Int32) -> JustValue {
                switch r >> 28 {
                case 0: return locs[Int(r)]
                case 1: return argv[Int(r & 0x0FFF_FFFF)]
                default: return .int((r << 4) >> 4)
                }
            }
            let sub = ip[1]
            let ra = rd(ip[2]), rb = rd(ip[3])
            guard let c = justCompare(sub, ra, rb) ?? justEqualityBranch(sub, ra, rb) else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            if c == (sub & 8 != 0) {
                ip += Int(ip[4])
            } else { ip += 5 }

        // ---- specialized (quickened) ops ----------------------------------
        case .getFieldIn, .getFieldBIn:
            let rv = (sp - 1).pointee
            let ic = ics + Int(ip[2])
            guard rv.isObj, rv.objPtr.pointee.shape == ic.pointee.shape else {
                justDespecialize(ip, w == Int32(JOp.getFieldIn.rawValue) ? .getField : .getFieldB); continue
            }
            let v = justInlineSlot(rv.objPtr, ic.pointee.slot).pointee; justDup(v)
            (sp - 1).pointee = v
            if w == Int32(JOp.getFieldIn.rawValue) { justFree(h, rv) }
            ip += 3
        case .getLocFieldIn:
            let rv = locs[Int(ip[1])]
            let ic = ics + Int(ip[3])
            guard rv.isObj, rv.objPtr.pointee.shape == ic.pointee.shape else { justDespecialize(ip, .getLocField); continue }
            let v = justInlineSlot(rv.objPtr, ic.pointee.slot).pointee; justDup(v)
            sp.pointee = v; sp += 1; ip += 4
        case .getArgFieldIn:                                        // PERF-FIELD-QUICK
            let rv = argv[0]
            let ic = ics + Int(ip[2])
            guard rv.isObj, rv.objPtr.pointee.shape == ic.pointee.shape else { justDespecialize(ip, .getArgField); continue }
            let v = justInlineSlot(rv.objPtr, ic.pointee.slot).pointee; justDup(v)
            sp.pointee = v; sp += 1; ip += 3
        case .getFieldALen, .getFieldBALen:                         // PERF-FIELD-QUICK: an Array's `length` is its u32
            let rv = (sp - 1).pointee
            guard rv.isObj, rv.objPtr.pointee.classID == JustClass.array.rawValue, rv.objPtr.pointee.u32 <= UInt32(Int32.max) else {
                justDespecialize(ip, w == Int32(JOp.getFieldALen.rawValue) ? .getField : .getFieldB); continue
            }
            (sp - 1).pointee = .int(Int32(bitPattern: rv.objPtr.pointee.u32))
            if w == Int32(JOp.getFieldALen.rawValue) { justFree(h, rv) }
            ip += 3
        case .getLocFieldALen:
            let rv = locs[Int(ip[1])]
            guard rv.isObj, rv.objPtr.pointee.classID == JustClass.array.rawValue, rv.objPtr.pointee.u32 <= UInt32(Int32.max) else {
                justDespecialize(ip, .getLocField); continue
            }
            sp.pointee = .int(Int32(bitPattern: rv.objPtr.pointee.u32)); sp += 1; ip += 4
        case .getArgFieldALen:
            let rv = argv[0]
            guard rv.isObj, rv.objPtr.pointee.classID == JustClass.array.rawValue, rv.objPtr.pointee.u32 <= UInt32(Int32.max) else {
                justDespecialize(ip, .getArgField); continue
            }
            sp.pointee = .int(Int32(bitPattern: rv.objPtr.pointee.u32)); sp += 1; ip += 3
        case .getField2In:
            let rv = (sp - 1).pointee
            let ic = ics + Int(ip[2])
            guard rv.isObj, rv.objPtr.pointee.shape == ic.pointee.shape else { justDespecialize(ip, .getField2); continue }
            let v = justInlineSlot(rv.objPtr, ic.pointee.slot).pointee; justDup(v)
            sp.pointee = v; sp += 1; ip += 3
        case .getField2Proto:
            let rv = (sp - 1).pointee
            let ic = ics + Int(ip[2])
            guard rv.isObj, rv.objPtr.pointee.shape == ic.pointee.shape, let hold = ic.pointee.holder,
                  hold.pointee.shape == ic.pointee.holderShape else { justDespecialize(ip, .getField2); continue }
            let v = justSlot(hold, Int(ic.pointee.slot)).pointee; justDup(v)
            sp.pointee = v; sp += 1; ip += 3
        case .getField2Out:                                         // PERF-NATIVE-CALL: own slot past the in-object four
            let rv = (sp - 1).pointee
            let ic = ics + Int(ip[2])
            guard rv.isObj, rv.objPtr.pointee.shape == ic.pointee.shape else { justDespecialize(ip, .getField2); continue }
            let v = (rv.objPtr.pointee.slots.unsafelyUnwrapped + Int(ic.pointee.slot &- 4)).pointee; justDup(v)
            sp.pointee = v; sp += 1; ip += 3
        case .getField2Str:                                         // PERF-NATIVE-CALL: `s.method`, an own data slot of %String.prototype%
            let rv = (sp - 1).pointee
            let ic = ics + Int(ip[2])
            let pv = justIntrinsic(h, .stringProto)
            guard rv.isString, pv.isObj, pv.objPtr.pointee.shape == ic.pointee.shape else { justDespecialize(ip, .getField2); continue }
            let v = justSlot(pv.objPtr, Int(ic.pointee.slot)).pointee; justDup(v)
            sp.pointee = v; sp += 1; ip += 3
        case .putFieldIn, .putFieldBIn:
            let rv = (sp - 2).pointee
            let ic = ics + Int(ip[2])
            guard rv.isObj, rv.objPtr.pointee.shape == ic.pointee.shape else {
                justDespecialize(ip, w == Int32(JOp.putFieldIn.rawValue) ? .putField : .putFieldB); continue
            }
            let v = (sp - 1).pointee
            sp -= 2
            let p = justInlineSlot(rv.objPtr, ic.pointee.slot)
            let old = p.pointee; p.pointee = v; justFree(h, old)
            if w == Int32(JOp.putFieldIn.rawValue) { justFree(h, rv) }
            ip += 3
        case .arithLL2Li:
            let a = locs[Int(ip[2])], b = locs[Int(ip[3])]
            guard a.isInt && b.isInt else { justDespecialize(ip, .arithLL2L); continue }
            let ar = ip[1]
            let x = a.int32, y = b.int32
            let r: Int32
            switch ar {
            case 0: let (q, o) = x.addingReportingOverflow(y); if _slowPath(o) { justDespecialize(ip, .arithLL2L); continue }; r = q
            case 1: let (q, o) = x.subtractingReportingOverflow(y); if _slowPath(o) { justDespecialize(ip, .arithLL2L); continue }; r = q
            case 3: r = x & y
            case 4: r = x | y
            case 5: r = x ^ y
            default: justDespecialize(ip, .arithLL2L); continue
            }
            let p = locs + Int(ip[4]); let old = p.pointee; p.pointee = .int(r)
            if _slowPath(old.isObj) { justFree(h, old) }
            ip += 6
        case .incCmpBri:
            let p = locs + Int(ip[1]); let v = p.pointee
            guard v.isInt, v.int32 != Int32.max else { justDespecialize(ip, .incCmpBr); continue }
            let n = v.int32 &+ 1
            p.pointee = .int(n)
            let sub = ip[3], k = ip[2]
            let c: Bool
            switch sub & 7 { case 0: c = n < k; case 1: c = n <= k; case 2: c = n > k; case 3: c = n >= k; case 4, 6: c = n == k; default: c = n != k }
            if c == (sub & 8 != 0) {
                ip += Int(ip[4])
            } else { ip += 5 }
        case .incLtBri:
            // CORE-23: the counted loop's back-edge `if (++i < K) goto body`, no condition decode.
            let p = locs + Int(ip[1]); let v = p.pointee
            guard v.isInt, v.int32 != Int32.max else { justDespecialize(ip, .incCmpBr); continue }
            let n = v.int32 &+ 1
            p.pointee = .int(n)
            if n < ip[2] {
                ip += Int(ip[4])
            } else { ip += 5 }
        case .cmpLocImmBri, .cmpArgImmBri:
            let v = w == Int32(JOp.cmpLocImmBri.rawValue) ? locs[Int(ip[1])] : argv[Int(ip[1])]
            guard v.isInt else { justDespecialize(ip, w == Int32(JOp.cmpLocImmBri.rawValue) ? .cmpLocImmBr : .cmpArgImmBr); continue }
            let n = v.int32, sub = ip[3], k = ip[2]
            let c: Bool
            switch sub & 7 { case 0: c = n < k; case 1: c = n <= k; case 2: c = n > k; case 3: c = n >= k; case 4, 6: c = n == k; default: c = n != k }
            if c == (sub & 8 != 0) {
                ip += Int(ip[4])
            } else { ip += 5 }

        // ---- register-fused statement shapes ------------------------------
        case .arithLL2L, .arithLI2L:
            let ar = ip[1]
            let a = locs[Int(ip[2])]
            let b = w == Int32(JOp.arithLL2L.rawValue) ? locs[Int(ip[3])] : JustValue.int(ip[3])
            var r: JustValue
            if a.isInt && b.isInt { r = justArithInt(ar, a.int32, b.int32) }
            else if a.isNumber && b.isNumber { r = justArithNum(ar, a.number, b.number) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            if ip[5] != 0, !r.isInt { r = .int(justDoubleToInt32(r.dbl)) }
            if w == Int32(JOp.arithLL2L.rawValue), a.isInt, b.isInt, r.isInt { justQuicken(ip, .arithLL2Li) }
            let p = locs + Int(ip[4]); let old = p.pointee; p.pointee = r; justFree(h, old)
            ip += 6
        case .incCmpBr:
            let p = locs + Int(ip[1]); let v = p.pointee
            let nv: JustValue
            if v.isInt && v.int32 != Int32.max { nv = .int(v.int32 &+ 1) }
            else if v.isNumber { nv = .arith(v.number + 1) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            p.pointee = nv
            if nv.isInt { justQuicken(ip, ip[3] == 8 ? .incLtBri : .incCmpBri) }
            let sub = ip[3]
            guard let c = justCompare(sub, nv, .int(ip[2])) else { _ = fail(JustError.unsupported, w); break unwind }
            if c == (sub & 8 != 0) {
                ip += Int(ip[4])
            } else { ip += 5 }
        case .cmpLocImmBr, .cmpArgImmBr:
            let v = w == Int32(JOp.cmpLocImmBr.rawValue) ? locs[Int(ip[1])] : argv[Int(ip[1])]
            if v.isInt { justQuicken(ip, w == Int32(JOp.cmpLocImmBr.rawValue) ? .cmpLocImmBri : .cmpArgImmBri) }
            let sub = ip[3]
            guard let c = justCompare(sub, v, .int(ip[2])) else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            if c == (sub & 8 != 0) {
                ip += Int(ip[4])
            } else { ip += 5 }
        case .arithFF, .arithLF2L:
            // Fused property arithmetic: numbers only here, so the reads are borrowed and nothing is freed.
            // An IC miss or a non-number leaves for justFusedSlow, which redoes the op (FIX-01).
            let ar = ip[1]
            let isFF = w == Int32(JOp.arithFF.rawValue)
            let r1 = locs[Int(ip[2])]
            let ro = isFF ? r1 : locs[Int(ip[3])]
            let fo = isFF ? 2 : 3                       // operand index of (loc, atom, ic) for the field read
            guard ro.isObj else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-FUSEDPRIM: a primitive base reads through GetV there; null/undefined throw
            let ic1 = ics + Int(ip[fo + 2])
            var a: JustValue
            if isFF {
                if let v = justICRead(ro.objPtr, ic1) { a = v } else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01: a miss redoes the op there
            } else { a = r1 }
            var b: JustValue
            if isFF {
                let rb = locs[Int(ip[5])]
                guard rb.isObj else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-FUSEDPRIM
                let ic2 = ics + Int(ip[7])
                if let v = justICRead(rb.objPtr, ic2) { b = v } else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            } else {
                if let v = justICRead(ro.objPtr, ic1) { b = v } else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            }
            var r: JustValue
            if a.isInt && b.isInt { r = justArithInt(ar, a.int32, b.int32) }
            else if a.isNumber && b.isNumber { r = justArithNum(ar, a.number, b.number) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01: borrowed non-numbers
            if isFF {
                sp.pointee = r; sp += 1
            } else {
                if ip[7] != 0, !r.isInt { r = .int(justDoubleToInt32(r.dbl)) }
                let p = locs + Int(ip[6]); let old = p.pointee; p.pointee = r; justFree(h, old)
            }
            ip += 8
        case .arithLC2Ld:
            // CORE-23 floatloop: a double local through + - * constants, the value in an FP register throughout.
            let v = locs[Int(ip[1])]
            guard v.isDouble else { justDespecialize(ip, .arithLC2L); continue }
            @inline(__always) func step(_ ar: Int32, _ x: Double, _ lo: Int32, _ hi: Int32) -> Double {
                let k = Double(bitPattern: UInt64(UInt32(bitPattern: lo)) | UInt64(UInt32(bitPattern: hi)) << 32)
                switch ar { case 0: return x + k; case 1: return x - k; default: return x * k }
            }
            var x = step(ip[4], v.dbl, ip[5], ip[6])
            if ip[3] == 2 { x = step(ip[7], x, ip[8], ip[9]) }
            let p = locs + Int(ip[2]); let old = p.pointee; p.pointee = .arith(x)
            if _slowPath(old.isCell) { justFree(h, old) }
            ip += 10
        case .arithLC2L:
            var v = locs[Int(ip[1])]
            guard v.isNumber else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            if v.isDouble, ip[4] >= 0, ip[4] <= 2, ip[3] == 1 || (ip[7] >= 0 && ip[7] <= 2) { justQuicken(ip, .arithLC2Ld) }
            let p = locs + Int(ip[2])
            var c = 0
            let n = Int(ip[3])
            while c < n {
                let o = 4 + 3 * c
                let k = Double(bitPattern: UInt64(UInt32(bitPattern: ip[o + 1])) | UInt64(UInt32(bitPattern: ip[o + 2])) << 32)
                if v.isInt, let ki = Int32(exactly: k) { v = justArithInt(ip[o], v.int32, ki) }
                else { v = justArithNum(ip[o], v.number, k) }
                c &+= 1
            }
            let old = p.pointee; p.pointee = v; justFree(h, old)
            ip += 10
        case .arithArgImm:
            let ar = ip[1]
            let a = argv[Int(ip[2])], k = ip[3]
            if a.isInt { sp.pointee = justArithInt(ar, a.int32, k) }
            else if a.isNumber { sp.pointee = justArithNum(ar, a.number, Double(k)) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            sp += 1; ip += 4

        // ---- arithmetic (numbers only; operands may be borrowed) -------
        case .add, .sub, .mul, .band, .bor, .bxor:
            let b = (sp - 1).pointee, a = (sp - 2).pointee
            let ar: Int32
            switch unsafeBitCast(UInt8(truncatingIfNeeded: w), to: JOp.self) {
            case .add: ar = 0; case .sub: ar = 1; case .mul: ar = 2; case .band: ar = 3; case .bor: ar = 4; default: ar = 5
            }
            let r: JustValue
            if a.isInt && b.isInt { r = justArithInt(ar, a.int32, b.int32) }
            else if a.isNumber && b.isNumber { r = justArithNum(ar, a.number, b.number) }
            else { guard let ns = justSlowBin(h, ar, sp, fp, ip) else { break unwind }; sp = ns; ip += 1; continue }   // PARSE-16
            sp -= 1; (sp - 1).pointee = r; ip += 1
        case .div:
            let b = (sp - 1).pointee, a = (sp - 2).pointee
            guard a.isNumber && b.isNumber else { guard let ns = justSlowBin(h, 6, sp, fp, ip) else { break unwind }; sp = ns; ip += 1; continue }
            sp -= 1; (sp - 1).pointee = .arith(a.number / b.number); ip += 1
        case .mod:
            let b = (sp - 1).pointee, a = (sp - 2).pointee
            let r: JustValue
            if a.isInt && b.isInt && a.int32 >= 0 && b.int32 > 0 { r = .int(a.int32 % b.int32) }
            else if a.isNumber && b.isNumber { r = .double(fmod(a.number, b.number)) }
            else { guard let ns = justSlowBin(h, 7, sp, fp, ip) else { break unwind }; sp = ns; ip += 1; continue }
            sp -= 1; (sp - 1).pointee = r; ip += 1
        case .shl, .sar, .shr:
            let b = (sp - 1).pointee, a = (sp - 2).pointee
            guard a.isNumber && b.isNumber else { guard let ns = justSlowBin(h, w == Int32(JOp.shl.rawValue) ? 8 : w == Int32(JOp.sar.rawValue) ? 9 : 10, sp, fp, ip) else { break unwind }; sp = ns; ip += 1; continue }
            let x = justToInt32(a), s = UInt32(bitPattern: justToInt32(b)) & 31
            let r: JustValue
            switch unsafeBitCast(UInt8(truncatingIfNeeded: w), to: JOp.self) {
            case .shl: r = .int(x << s)
            case .sar: r = .int(x >> s)
            default:
                let u = UInt32(bitPattern: x) >> s
                r = u <= UInt32(Int32.max) ? .int(Int32(u)) : .arith(Double(u))
            }
            sp -= 1; (sp - 1).pointee = r; ip += 1
        case .lt, .lte, .gt, .gte:
            let b = (sp - 1).pointee, a = (sp - 2).pointee
            let sub: Int32 = w == Int32(JOp.lt.rawValue) ? 0 : w == Int32(JOp.lte.rawValue) ? 1 : w == Int32(JOp.gt.rawValue) ? 2 : 3
            if let c = justCompare(sub, a, b) { sp -= 1; (sp - 1).pointee = .bool(c); ip += 1 }
            else { guard let ns = justSlowCmp(h, sub, sp, fp, ip) else { break unwind }; sp = ns; ip += 1 }   // PARSE-16
        case .eq, .neq, .seq, .sneq:
            let b = (sp - 1).pointee, a = (sp - 2).pointee
            let same: Bool
            if a.isNumber && b.isNumber { same = a.number == b.number }
            else if a.bits == b.bits { same = true }                 // identical cells / canonical bits
            else { guard let ns = justSlowEq(h, w, sp, fp, ip) else { break unwind }; sp = ns; ip += 1; continue }   // PARSE-16
            sp -= 1
            justFree(h, a); justFree(h, b)
            (sp - 1).pointee = .bool(same != (w == Int32(JOp.neq.rawValue) || w == Int32(JOp.sneq.rawValue))); ip += 1
        case .neg:
            let a = (sp - 1).pointee
            if a.isInt && a.int32 != 0 && a.int32 != Int32.min { (sp - 1).pointee = .int(-a.int32) }
            else if a.isNumber { (sp - 1).pointee = .arith(-a.number) }
            else { guard justSlowUnaryArm(h, 0, sp, fp, ip) else { break unwind } }   // PARSE-16: bigint / string / object
            ip += 1
        case .plus:
            let a = (sp - 1).pointee
            if !a.isNumber { guard justSlowUnaryArm(h, 1, sp, fp, ip) else { break unwind } }
            ip += 1
        case .inc, .dec:
            let a = (sp - 1).pointee
            let d: Int32 = w == Int32(JOp.inc.rawValue) ? 1 : -1
            if a.isInt { (sp - 1).pointee = justArithInt(0, a.int32, d) }
            else if a.isNumber { (sp - 1).pointee = .arith(a.number + Double(d)) }
            else { guard justSlowUnaryArm(h, d > 0 ? 3 : 4, sp, fp, ip) else { break unwind } }   // PARSE-16: bigint ++ / --
            ip += 1
        case .postInc, .postDec:
            let a = (sp - 1).pointee
            let d: Int32 = w == Int32(JOp.postInc.rawValue) ? 1 : -1
            if a.isInt { sp.pointee = justArithInt(0, a.int32, d) }
            else if a.isNumber { sp.pointee = .arith(a.number + Double(d)) }
            else { guard justSlowPost(h, d, sp, fp, ip) else { break unwind } }   // PARSE-16: bigint x++ / x--
            sp += 1; ip += 1
        case .not:
            let a = (sp - 1).pointee
            if a.isNumber { (sp - 1).pointee = .int(~justToInt32(a)) }
            else { guard justSlowUnaryArm(h, 2, sp, fp, ip) else { break unwind } }   // PARSE-16: bigint / string / object
            ip += 1
        case .lnot:
            let a = (sp - 1).pointee
            (sp - 1).pointee = .bool(!justTruthy(a)); justFree(h, a); ip += 1
        case .toInt32:
            let a = (sp - 1).pointee
            if !a.isInt {
                if a.isNumber { (sp - 1).pointee = .int(justDoubleToInt32(a.dbl)) }
                else { guard justSlowUnaryArm(h, 5, sp, fp, ip) else { break unwind } }   // PARSE-16: `x | 0` on a non-number
            }
            ip += 1

        // ---- control flow ----------------------------------------------
        case .cmpBr:
            let b = (sp - 1).pointee, a = (sp - 2).pointee
            let sub = ip[1]
            var c: Bool
            if let q = justCompare(sub, a, b) { c = q }
            else if let q = justEqualityBranch(sub, a, b) { c = q; justFree(h, a); justFree(h, b) }
            else {                                                    // PARSE-16: strings / bigint / objects
                let r = justSlowCmpBr(h, sub, sp, fp, ip); if r < 0 { break unwind }; c = (r == 1)
            }
            sp -= 2
            if c == (sub & 8 != 0) {
                ip += Int(ip[2])
            } else { ip += 3 }
        case .goto_:
            ip += Int(ip[1])
        case .switchJmp:
            let v = locs[Int(ip[1])], n = Int(ip[3])
            var k = n
            if v.isInt {
                let d = Int(v.int32) &- Int(ip[2]); if UInt(bitPattern: d) < UInt(n) { k = d }
            } else if v.isDouble, let i = Int32(exactly: v.dbl) {
                let d = Int(i) &- Int(ip[2]); if UInt(bitPattern: d) < UInt(n) { k = d }
            }
            let g = ip + 4 + 2 &* k
            ip = g + Int(g[1])
        case .ifTrue, .ifFalse:
            sp -= 1
            let v = sp.pointee
            let c = justTruthy(v)
            justFree(h, v)
            if c == (w == Int32(JOp.ifTrue.rawValue)) {
                ip += Int(ip[1])
            } else { ip += 2 }

        // ---- stack -------------------------------------------------------
        case .drop:
            sp -= 1; justFree(h, sp.pointee); ip += 1
        case .dup:
            let v = (sp - 1).pointee; justDup(v); sp.pointee = v; sp += 1; ip += 1
        case .perm3:
            let c = (sp - 1).pointee, b = (sp - 2).pointee, a = (sp - 3).pointee
            (sp - 3).pointee = c; (sp - 2).pointee = a; (sp - 1).pointee = b; ip += 1
        case .swap:
            let b = (sp - 1).pointee; (sp - 1).pointee = (sp - 2).pointee; (sp - 2).pointee = b; ip += 1
        case .nip:
            let b = (sp - 1).pointee; sp -= 1; justFree(h, (sp - 1).pointee); (sp - 1).pointee = b; ip += 1
        case .insert2:
            let b = (sp - 1).pointee, a = (sp - 2).pointee; justDup(b)
            (sp - 2).pointee = b; (sp - 1).pointee = a; sp.pointee = b; sp += 1; ip += 1
        case .insert3:
            let c = (sp - 1).pointee, b = (sp - 2).pointee, a = (sp - 3).pointee; justDup(c)
            (sp - 3).pointee = c; (sp - 2).pointee = a; (sp - 1).pointee = b; sp.pointee = c; sp += 1; ip += 1

        // ---- objects -----------------------------------------------------
        case .object:
            sp.pointee = .obj(justNewObjectOnShape(h, h.pointee.realm.pointee.objectRoot, classID: 0)); sp += 1; ip += 1
        case .newObjT:
            let shape = ics[Int(ip[1])].shape.unsafelyUnwrapped
            let o = justNewObjectOnShape(h, shape, classID: 0)
            let n = Int(ip[2])
            var k = 0
            while k < n { justSlot(o, k).pointee = .undefined; k &+= 1 }
            sp.pointee = .obj(o); sp += 1; ip += 3
        case .initField:
            sp -= 1
            justSlot((sp - 1).pointee.objPtr, Int(ip[1])).pointee = sp.pointee
            ip += 2
        case .defineField:
            sp -= 1
            let v = sp.pointee
            let ov = (sp - 1).pointee
            guard ov.isObj else { sp += 1; _ = fail(JustError.unsupported, w); break unwind }
            let o = ov.objPtr
            let ic = ics + Int(ip[2])
            if o.pointee.shape == ic.pointee.shape, let ns = ic.pointee.newShape {
                justAppendSlot(h, o, ns, v)
            } else {
                justDefineFieldMiss(h, o, UInt32(bitPattern: ip[1]), v, ic)
            }
            ip += 3
        case .getField, .getFieldB:
            let rv = (sp - 1).pointee
            guard rv.isObj else {
                if rv.isUndefinedOrNull { _ = fail(JustError.notAnObject, w, value: rv); break unwind }
                h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
                if !justVMPrimGetField(h, sp, UInt32(bitPattern: ip[1]), owned: w == Int32(JOp.getField.rawValue)) { break unwind }
                ip += 3; break
            }
            let o = rv.objPtr
            let ic = ics + Int(ip[2])
            var v: JustValue
            if let b = justICRead(o, ic) {
                v = b; justDup(v)
                if justICMonoInline(o, ic) { justQuicken(ip, w == Int32(JOp.getField.rawValue) ? .getFieldIn : .getFieldBIn) }
            } else if ip[1] == Int32(JA.length), o.pointee.classID == JustClass.array.rawValue, o.pointee.u32 <= UInt32(Int32.max) {
                // PERF-FIELD-QUICK: an Array's `length` (never in the shape IC: justGetFieldMiss answers the same first)
                v = .int(Int32(bitPattern: o.pointee.u32))
                if !justFieldQuickOff { justQuicken(ip, w == Int32(JOp.getField.rawValue) ? .getFieldALen : .getFieldBALen) }
            } else { h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1; v = justGetFieldMissVM(h, o, UInt32(bitPattern: ip[1]), ic, ip); if v.bits == JustValue.exception.bits { break unwind } }
            (sp - 1).pointee = v
            if w == Int32(JOp.getField.rawValue) { justFree(h, rv) }
            ip += 3
        case .getField2, .getLocField, .getArgField:
            // get_field2 keeps the receiver (the coming call's `this`);
            // the fused forms read it from the slot (borrowed).
            let rv: JustValue
            var a = 1
            switch unsafeBitCast(UInt8(truncatingIfNeeded: w), to: JOp.self) {
            case .getField2: rv = (sp - 1).pointee
            case .getLocField: rv = locs[Int(ip[1])]; a = 2
            default: rv = argv[0]
            }
            guard rv.isObj else {
                if rv.isUndefinedOrNull { _ = fail(JustError.notAnObject, w, value: rv); break unwind }
                h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
                if !justVMPrimGetPush(h, sp, rv, UInt32(bitPattern: ip[a]), ics + Int(ip[a &+ 1])) { break unwind }
                if w == Int32(JOp.getField2.rawValue), justStrMethodSite(h, rv, UInt32(bitPattern: ip[1]), ics + Int(ip[2])) { justQuicken(ip, .getField2Str) }   // PERF-NATIVE-CALL
                sp += 1; ip += a &+ 2; break
            }
            let o = rv.objPtr
            let ic = ics + Int(ip[a &+ 1])
            var v: JustValue
            if let b = justICRead(o, ic) {
                v = b; justDup(v)
                if ic.pointee.polyCount == 0, o.pointee.shape == ic.pointee.shape {
                    if ic.pointee.holder != nil {
                        if w == Int32(JOp.getField2.rawValue) && justICDepth1(ic) { justQuicken(ip, .getField2Proto) }
                    } else if ic.pointee.slot < 4 {
                        if w == Int32(JOp.getField2.rawValue) { justQuicken(ip, .getField2In) }
                        else if w == Int32(JOp.getLocField.rawValue) { justQuicken(ip, .getLocFieldIn) }
                        else if !justFieldQuickOff { justQuicken(ip, .getArgFieldIn) }                          // PERF-FIELD-QUICK
                    } else if w == Int32(JOp.getField2.rawValue), !justNativeQuickOff { justQuicken(ip, .getField2Out) }   // PERF-NATIVE-CALL
                }
            } else if ip[a] == Int32(JA.length), o.pointee.classID == JustClass.array.rawValue, o.pointee.u32 <= UInt32(Int32.max) {
                v = .int(Int32(bitPattern: o.pointee.u32))                                                    // PERF-FIELD-QUICK
                if w != Int32(JOp.getField2.rawValue), !justFieldQuickOff {
                    justQuicken(ip, w == Int32(JOp.getLocField.rawValue) ? .getLocFieldALen : .getArgFieldALen)
                }
            } else { h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1; v = justGetFieldMissVM(h, o, UInt32(bitPattern: ip[a]), ic, ip); if v.bits == JustValue.exception.bits { break unwind } }
            sp.pointee = v; sp += 1
            ip += a &+ 2
        case .putField, .putFieldB:
            let v = (sp - 1).pointee, rv = (sp - 2).pointee
            sp -= 2
            guard rv.isObj else {
                sp += 2
                if rv.isUndefinedOrNull { _ = fail(JustError.notAnObject, w, value: rv); break unwind }
                h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
                if !justVMPrimPutField(h, sp, UInt32(bitPattern: ip[1]), strict: code.pointee.isStrict,
                                       owned: w == Int32(JOp.putField.rawValue)) { break unwind }
                sp -= 2; ip += 3; break
            }
            let o = rv.objPtr
            let ic = ics + Int(ip[2])
            var done = false
            if o.pointee.shape == ic.pointee.shape {
                if let ns = ic.pointee.newShape {
                    // add transition: valid while the prototype chain the fill walked is unchanged (CORE-18)
                    if o.pointee.flags & (JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength) == 0 && justICAddHolds(ic) {
                        justAppendSlot(h, o, ns, v); done = true
                    }
                } else {
                    let p = justSlot(o, Int(ic.pointee.slot))
                    let old = p.pointee; p.pointee = v; justFree(h, old)
                    if ic.pointee.slot < 4 { justQuicken(ip, w == Int32(JOp.putField.rawValue) ? .putFieldIn : .putFieldBIn) }
                    done = true
                }
            }
            if !done {
                h.pointee.vmSP = sp + 2; h.pointee.vmFP = fp + 1     // CORE-17: a setter may re-enter; v, rv stay below
                if !justPutFieldMissOp(h, o, ip, v, ic, code) {
                    // the miss consumed v: its slot holds undefined; the receiver stays for justUnwind (owned or marked)
                    (sp + 1).pointee = .undefined; sp += 2; break unwind
                }
            }
            if w == Int32(JOp.putField.rawValue) { justFree(h, rv) }
            ip += 3

        // ---- globals -------------------------------------------------------
        case .getVar:
            let ic = ics + Int(ip[2])
            let v: JustValue
            if h.pointee.realmGlobal.unsafelyUnwrapped.pointee.shape == ic.pointee.shape {
                v = justSlot(h.pointee.realmGlobal.unsafelyUnwrapped, Int(ic.pointee.slot)).pointee
                justDup(v)
            } else {
                h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
                v = justGetVarMiss(h, h.pointee.realmGlobal.unsafelyUnwrapped, UInt32(bitPattern: ip[1]), ic)
                if v.bits == JustValue.exception.bits { break unwind }
            }
            sp.pointee = v; sp += 1; ip += 3
        case .putVar:
            sp -= 1
            let v = sp.pointee
            let ic = ics + Int(ip[2])
            if h.pointee.realmGlobal.unsafelyUnwrapped.pointee.shape == ic.pointee.shape, ic.pointee.newShape == nil {
                let p = justSlot(h.pointee.realmGlobal.unsafelyUnwrapped, Int(ic.pointee.slot))
                let old = p.pointee; p.pointee = v; justFree(h, old)
            } else {
                h.pointee.vmSP = sp + 1; h.pointee.vmFP = fp + 1
                if !justPutVarMissOp(h, h.pointee.realmGlobal.unsafelyUnwrapped, ip, v, ic, code) {
                    sp.pointee = .undefined; sp += 1; break unwind      // v consumed by the miss
                }
            }
            ip += 3
        case .defineFunc:
            sp -= 1
            justDefineGlobalFunction(h, UInt32(bitPattern: ip[1]), sp.pointee); ip += 2
        case .defineVar:
            // CreateGlobalVarBinding(N, D = false): a new script var is {W, E}, not configurable (FIX-01)
            let atom = UInt32(bitPattern: ip[1])
            if justShapeFind(h.pointee.realmGlobal.unsafelyUnwrapped.pointee.shape, atom) < 0 {
                justSetOwn(h, h.pointee.realmGlobal.unsafelyUnwrapped, atom, .undefined, flags: UInt8(JP.writable | JP.enumerable))
            }
            ip += 2

        // ---- functions -----------------------------------------------------
        case .fclosure:
            let child = code.pointee.children[Int(ip[1])].unsafelyUnwrapped
            sp.pointee = .obj(justClosure(h, child, fp, argv, locs, fp.pointee.fn)); sp += 1; ip += 2
        case .setName:
            let v = (sp - 1).pointee
            if v.isObj, v.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue { v.objPtr.pointee.u32 = UInt32(bitPattern: ip[1]) }
            ip += 2
        case .pushThis, .pushThisB:
            var v = fp.pointee.thisV
            if !v.isObj {
                if v.isUndefinedOrNull && !code.pointee.isStrict { v = .obj(h.pointee.realmGlobal.unsafelyUnwrapped) }
                else if !code.pointee.isStrict { v = justBindSloppyThis(h, fp); if v.isException { break unwind } }   // FIX-02
            }
            if w == Int32(JOp.pushThis.rawValue) { justDup(v) }
            sp.pointee = v; sp += 1; ip += 1

        case .thisFieldArith:
            // CORE-23 methodcall: `this.f = this.f ar b` as one statement op. `this` is borrowed from the frame,
            // the read and the write go through their own ICs; numbers only (as `add` etc.), nothing is dup'd.
            var tv = fp.pointee.thisV
            if !tv.isObj {
                if tv.isUndefinedOrNull && !code.pointee.isStrict { tv = .obj(h.pointee.realmGlobal.unsafelyUnwrapped) }
                else if code.pointee.isStrict { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-02: GetV / PutValue on the primitive
                else { tv = justBindSloppyThis(h, fp); if tv.isException { break unwind } }   // FIX-02
            }
            let o = tv.objPtr
            let icR = ics + Int(ip[3])
            let a: JustValue
            if o.pointee.shape == icR.pointee.shape && icR.pointee.holder == nil { a = justSlot(o, Int(icR.pointee.slot)).pointee }
            else if let v = justICRead(o, icR) { a = v }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01: a miss redoes the statement there
            let rb = ip[5]
            let b: JustValue
            switch rb >> 28 {
            case 0: b = locs[Int(rb)]
            case 1: b = argv[Int(rb & 0x0FFF_FFFF)]
            default: b = .int((rb << 4) >> 4)
            }
            let r: JustValue
            if a.isInt && b.isInt { r = justArithInt(ip[1], a.int32, b.int32) }
            else if a.isNumber && b.isNumber { r = justArithNum(ip[1], a.number, b.number) }
            else { let r = justFusedSlow(h, fp, ip, locs, sp); sp = r.sp; if r.d == 0 { break unwind }; ip += r.d; continue }   // FIX-01
            let icW = ics + Int(ip[4])
            if o.pointee.shape == icW.pointee.shape && icW.pointee.newShape == nil {
                let p = justSlot(o, Int(icW.pointee.slot)); let old = p.pointee; p.pointee = r
                if _slowPath(old.isCell) { justFree(h, old) }
            } else {
                h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
                if !justPutFieldMissC(h, o, ip, r, icW, code) { break unwind }
            }
            ip += 6
        case .forwardCallMethod, .forwardApplyMethod, .forwardBoundCall, .forwardBoundMethod:
            if justForwardAtSite(h, fp, sp, ip) { break unwind }
            justDespecialize(ip, w == Int32(JOp.forwardBoundCall.rawValue) ? .call : .callMethod)
            continue
        case .callMethodPush:
            // PERF-FIELD-QUICK: [this, func, v], func was Array.prototype.push and `this` an Array: the append without
            // the native call (justPushSiteOp, out of line: the arm inline cost the native-call and putField arms
            // 6-7 instructions each through register allocation). nil: the generic call again, for good.
            guard let nsp = justPushSiteOp(h, ip, sp, locs) else { justDespecialize(ip, .callMethod); continue }
            sp = nsp; ip += 4
        case .callMethodN:
            // PERF-NATIVE-CALL: [this, func, args], func was a native function of this realm (checked again): the
            // native-call half of callMethod without the call / method / construct selection. Everything after the
            // call is read again from the instruction and the operand slots, so only the result is live across it.
            let fv = (sp - Int(ip[1]) - 1).pointee
            guard fv.isObj, justClassRealmWord(fv.objPtr) == rk else {
                // a bytecode function of this realm: the JS form (whose own guard ends at the generic op); else generic for good
                if fv.isObj, justClassRealmWord(fv.objPtr) ^ rk == justRealmBC { UnsafeMutablePointer(mutating: ip).pointee = Int32(JOp.callMethodJ.rawValue) }
                else { justDespecialize(ip, .callMethod) }
                continue
            }
            fp.pointee.resumeIP = ip                                 // CORE-09: AT the call op, as the generic arm
            h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
            var result = JustValue(bits: justNativeFnOf(fv.objPtr)(UnsafeMutableRawPointer(h), (sp - Int(ip[1]) - 2).pointee.bits,
                                            UnsafeMutableRawPointer(sp - Int(ip[1])), ip[1], UnsafeMutableRawPointer(fv.objPtr)))
            if result.bits == JustValue.exception.bits { break unwind }
            var n = ip[1]
            while n > 0 { sp -= 1; n &-= 1; justFree(h, sp.pointee) }
            sp -= 2
            if ip[2] & JustCallFlags.thisBorrowed == 0 { justFree(h, sp.pointee) }
            if ip[2] & JustCallFlags.funcBorrowed == 0 { justFree(h, (sp + 1).pointee) }
            let dest = ip[3]
            if dest == -1 {
                sp.pointee = result; sp += 1
            } else if dest == -2 {
                justFree(h, result)
            } else {
                if dest & 0x10000 != 0, !result.isInt {
                    if result.isNumber { result = .int(justDoubleToInt32(result.dbl)) }
                    else { result = justFusedToInt32(h, result, sp, fp); if result.isException { break unwind } }   // FIX-01
                }
                let p = locs + Int(dest & 0xFFFF); let old = p.pointee; p.pointee = result; justFree(h, old)
            }
            ip += 4
        case .callMethodJ:
            // [this, func, args]: the callee is a JS function (checked); the frame push of callMethod, nothing else.
            let argc = Int(ip[1])
            let calleeP = sp - argc - 2
            let fv = (calleeP + 1).pointee
            guard fv.isObj, justClassRealmWord(fv.objPtr) == h.pointee.realmKeyBC else { justDespecialize(ip, .callMethod); continue }
            let callee = fv.objPtr
            let cc = justFnCode(callee)
            if _slowPath(!(fp + 1 < h.pointee.frameLimit.unsafelyUnwrapped)) {
                // The stack guard: the interrupt watch lowers frameLimit so this check fails (no per-call poll).
                let g = justStackGuard(h, fp + 1, h.pointee.frames + h.pointee.frameCap)
                if g != 0 { if g == 1 { _ = fail(JustError.stackOverflow) }; break unwind }   // 2: terminated (uncatchable)
            }
            fp.pointee.resumeIP = ip + 4
            let ap = sp - argc
            let ac = Int(cc.pointee.argCount)
            let nArgs = argc < ac ? ac : argc
            let lb = ap + nArgs
            let top = lb + Int(cc.pointee.varCount)
            guard top + Int(cc.pointee.stackSize) + 4 < h.pointee.stack + h.pointee.stackCap else { _ = fail(JustError.stackOverflow); break unwind }
            while sp < top { sp.pointee = .undefined; sp += 1 }
            fp += 1
            fp.pointee = (JustFrame(code: cc, fn: callee, thisV: calleeP.pointee, openRefs: nil, callee: calleeP,
                                        argv: ap, locs: lb, resumeIP: nil, nArgs: Int32(truncatingIfNeeded: nArgs), actualArgCount: Int32(argc),
                                        flags: ip[2] | JustCallFlags.method, dest: ip[3]))
            code = cc; ics = cc.pointee.ics
            argv = ap; locs = lb
            ip = UnsafePointer<Int32>(cc.pointee.ops)
        case .callJ:
            // PERF-FIELD-QUICK: [func, args]: callMethodJ for a plain call (`this` undefined, no method flag).
            let argc = Int(ip[1])
            let calleeP = sp - argc - 1
            let fv = calleeP.pointee
            guard fv.isObj, justClassRealmWord(fv.objPtr) == h.pointee.realmKeyBC else { justDespecialize(ip, .call); continue }
            let callee = fv.objPtr
            let cc = justFnCode(callee)
            if _slowPath(!(fp + 1 < h.pointee.frameLimit.unsafelyUnwrapped)) {
                // The stack guard: the interrupt watch lowers frameLimit so this check fails (no per-call poll).
                let g = justStackGuard(h, fp + 1, h.pointee.frames + h.pointee.frameCap)
                if g != 0 { if g == 1 { _ = fail(JustError.stackOverflow) }; break unwind }   // 2: terminated (uncatchable)
            }
            fp.pointee.resumeIP = ip + 4
            let ap = sp - argc
            let ac = Int(cc.pointee.argCount)
            let nArgs = argc < ac ? ac : argc
            let lb = ap + nArgs
            let top = lb + Int(cc.pointee.varCount)
            guard top + Int(cc.pointee.stackSize) + 4 < h.pointee.stack + h.pointee.stackCap else { _ = fail(JustError.stackOverflow); break unwind }
            while sp < top { sp.pointee = .undefined; sp += 1 }
            fp += 1
            fp.pointee = (JustFrame(code: cc, fn: callee, thisV: .undefined, openRefs: nil, callee: calleeP,
                                        argv: ap, locs: lb, resumeIP: nil, nArgs: Int32(truncatingIfNeeded: nArgs), actualArgCount: Int32(argc),
                                        flags: ip[2], dest: ip[3]))
            code = cc; ics = cc.pointee.ics
            argv = ap; locs = lb
            ip = UnsafePointer<Int32>(cc.pointee.ops)
        case .call, .callMethod, .callCtor:
            let argc = Int(ip[1])
            var flags = ip[2]
            let isCall = w == Int32(JOp.call.rawValue)
            let isMethod = w == Int32(JOp.callMethod.rawValue)
            let calleeP = sp - argc - (isCall ? 1 : 2)
            // call: [func, args]; call_method: [this, func, args]; call_constructor: [func, new.target, args]
            let fv = (isMethod ? calleeP + 1 : calleeP).pointee
            // FIX-REALMCALL (D15): a callee of another realm (iframe-style `w.f()`) misses both fast paths (class + realm
            // in one compare) and goes through justCall/justConstruct, which run it in its realm.
            // A native function (ABI v2): called with a pointer to the arguments in place and the callee.
            let ck: UInt32 = fv.isObj ? justClassRealmWord(fv.objPtr) ^ rk : ~0
            if ck == 0 {
                let nfo = fv.objPtr
                let ap = sp - argc
                var thisv = isMethod ? calleeP.pointee : JustValue.undefined
                var acw = Int32(truncatingIfNeeded: argc)
                if !isCall && !isMethod {
                    // [[Construct]]: `this` = new.target, bit 30 of argc.
                    guard !JustNativeFlags(rawValue: justNativeMetaOf(nfo).flags).isDisjoint(with: [.constructor, .ctorOrFunc]) else {
                        _ = fail(JustError.notAConstructor, w, value: fv); break unwind
                    }
                    thisv = (calleeP + 1).pointee
                    acw |= JustCallBits.construct
                }
                // PERF-NATIVE-CALL: before the call (Array.prototype.push and Function.prototype.call / apply rewrite
                // the op themselves while they run, from either form).
                if isMethod, !justNativeQuickOff { justQuicken(ip, .callMethodN) }
                // CORE-09: the frame's position while the native runs (stacks): resumeIP AT the call op (Stack.swift
                // justStackCallSite). `ip + 4` here, or an out-of-line helper, cost +1-3 % on propgetset/mathmix/nativecall.
                fp.pointee.resumeIP = ip
                h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1     // a justCall from the native nests above this frame
                var result = JustValue(bits: justNativeFnOf(nfo)(UnsafeMutableRawPointer(h), thisv.bits, UnsafeMutableRawPointer(ap), acw,
                                                UnsafeMutableRawPointer(nfo)))
                if result.bits == JustValue.exception.bits { break unwind }
                while sp > ap { sp -= 1; justFree(h, sp.pointee) }
                if isMethod {
                    if flags & JustCallFlags.thisBorrowed == 0 { justFree(h, calleeP.pointee) }
                    if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }
                } else {
                    if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, calleeP.pointee) }
                    if !isCall, flags & JustCallFlags.thisBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }   // new.target
                }
                sp = calleeP
                let dest = ip[3]
                if dest == -1 {
                    sp.pointee = result; sp += 1
                } else if dest == -2 {
                    justFree(h, result)
                } else {
                    if dest & 0x10000 != 0, !result.isInt {
                        if result.isNumber { result = .int(justDoubleToInt32(result.dbl)) }
                        else { result = justFusedToInt32(h, result, sp, fp); if result.isException { break unwind } }   // FIX-01
                    }
                    let p = locs + Int(dest & 0xFFFF); let old = p.pointee; p.pointee = result; justFree(h, old)
                }
                ip += 4
                continue
            }
            guard ck == justRealmBC else {
                // A callable object that is neither bytecode nor native (bound function, callable host/proxy class):
                // dispatch through the class vtable (justCall/justConstruct). A non-callable callee keeps the
                // generic message (CORE-09 will make the VM site value-specific via justThrowNotCallable).
                let okToCall = !isCall && !isMethod ? justIsConstructor(h, fv) : justIsCallable(h, fv)
                guard okToCall else {
                    if justCallUndefinedDebug, isCall || isMethod { justDebugNotCallable(h, fv, receiver: isMethod ? calleeP.pointee : nil) }
                    _ = fail(!isCall && !isMethod ? JustError.notAConstructor : JustError.notAFunction, w, value: fv); break unwind
                }
                h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
                guard let result = justCallOtherCallable(h, fv, isCall: isCall, isMethod: isMethod, calleeP: calleeP, argc: argc, ip: ip)
                else { break unwind }
                while sp > calleeP + (isCall ? 1 : 2) { sp -= 1; justFree(h, sp.pointee) }
                if isMethod {
                    if flags & JustCallFlags.thisBorrowed == 0 { justFree(h, calleeP.pointee) }
                    if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }
                } else {
                    if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, calleeP.pointee) }
                    if !isCall, flags & JustCallFlags.thisBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }
                }
                sp = calleeP
                var res = result
                let dest = ip[3]
                if dest == -1 { sp.pointee = res; sp += 1 }
                else if dest == -2 { justFree(h, res) }
                else {
                    if dest & 0x10000 != 0, !res.isInt {
                        if res.isNumber { res = .int(justDoubleToInt32(res.dbl)) }
                        else { res = justFusedToInt32(h, res, sp, fp); if res.isException { break unwind } }   // FIX-01
                    }
                    let p = locs + Int(dest & 0xFFFF); let old = p.pointee; p.pointee = res; justFree(h, old)
                }
                ip += 4
                continue
            }
            let callee = fv.objPtr
            let cc = justFnCode(callee)
            if _slowPath(!(fp + 1 < h.pointee.frameLimit.unsafelyUnwrapped)) {
                // The stack guard: the interrupt watch lowers frameLimit so this check fails (no per-call poll).
                let g = justStackGuard(h, fp + 1, h.pointee.frames + h.pointee.frameCap)
                if g != 0 { if g == 1 { _ = fail(JustError.stackOverflow) }; break unwind }   // 2: terminated (uncatchable)
            }
            var newThis = JustValue.undefined
            if isCall {
                if !justFieldQuickOff { justQuicken(ip, .callJ) }                                         // PERF-FIELD-QUICK
            } else {
                if isMethod {
                    flags |= JustCallFlags.method
                    newThis = calleeP.pointee
                    justQuicken(ip, .callMethodJ)
                } else {
                    // OrdinaryCreateFromConstructor: the prototype from the callee.
                    guard cc.pointee.hasPrototype else { _ = fail(JustError.notAConstructor, w, value: fv); break unwind }   // arrows, methods
                    flags |= JustCallFlags.ctor
                    if callee.pointee.flags & JustObjFlags.lazyPrototype != 0 { justMaterializePrototype(h, callee) }
                    let pi = justShapeFind(callee.pointee.shape, JA.prototype)
                    var shape = h.pointee.realm.pointee.objectRoot
                    if pi >= 0 {
                        let pv = justSlot(callee, Int(pi)).pointee
                        if pv.isObj { shape = justRootShape(h, proto: pv.objPtr) }
                    }
                    newThis = .obj(justNewObjectOnShape(h, shape, classID: 0))
                }
            }
            fp.pointee.resumeIP = ip + 4
            let ap = sp - argc
            // Missing arguments and the locals are filled in one run: the
            // frame's slots are contiguous [args][locals].
            let ac = Int(cc.pointee.argCount)
            let nArgs = argc < ac ? ac : argc
            let nv = Int(cc.pointee.varCount)
            let lb = ap + nArgs
            let top = lb + nv
            guard top + Int(cc.pointee.stackSize) + 4 < h.pointee.stack + h.pointee.stackCap else { justFree(h, newThis); _ = fail(JustError.stackOverflow); break unwind }
            while sp < top { sp.pointee = .undefined; sp += 1 }
            fp += 1
            fp.pointee = (JustFrame(code: cc, fn: callee, thisV: newThis, openRefs: nil, callee: calleeP,
                                        argv: ap, locs: lb, resumeIP: nil, nArgs: Int32(truncatingIfNeeded: nArgs), actualArgCount: Int32(argc),
                                        flags: flags, dest: ip[3]))
            code = cc; ics = cc.pointee.ics
            argv = ap; locs = lb
            ip = UnsafePointer<Int32>(cc.pointee.ops)

        case .retThisField:
            // CORE-23 methodcall: `return this.f`: the read (dup'd, through the IC) pushed, then `ret`.
            var tv = fp.pointee.thisV
            if !tv.isObj {
                if tv.isUndefinedOrNull && !code.pointee.isStrict { tv = .obj(h.pointee.realmGlobal.unsafelyUnwrapped) }
                else if code.pointee.isStrict && tv.isUndefinedOrNull { _ = fail(JustError.notAnObject, w, value: tv); break unwind }
                else if code.pointee.isStrict {
                    // FIX-02: strict `return this.f` on a primitive = GetV; then the frame leaves through a `ret` word
                    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
                    let pv = justGetV(h, tv, UInt32(bitPattern: ip[1])); if pv.isException { break unwind }
                    sp.pointee = pv; sp += 1; ip = justSuspendRetWord; continue
                }
                else { tv = justBindSloppyThis(h, fp); if tv.isException { break unwind } }   // FIX-02
            }
            let o = tv.objPtr
            let ic = ics + Int(ip[2])
            var v: JustValue
            if o.pointee.shape == ic.pointee.shape && ic.pointee.holder == nil { v = justSlot(o, Int(ic.pointee.slot)).pointee; justDup(v) }
            else if let b = justICRead(o, ic) { v = b; justDup(v) }
            else { h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1; v = justGetFieldMiss(h, o, UInt32(bitPattern: ip[1]), ic); if v.bits == JustValue.exception.bits { break unwind } }
            sp.pointee = v; sp += 1
            fallthrough
        case .retUndef, .ret:
            if w == Int32(JOp.retUndef.rawValue) { sp.pointee = .undefined; sp += 1 }
            sp -= 1
            var result = sp.pointee
            var r = fp.pointee.openRefs
            while let rr = r { r = rr.pointee.nextOpen; justDetach(h, rr) }
            // Everything the frame owns is one run of slots: args, locals, leftover operands.
            var q = argv
            while q < sp { justFree(h, q.pointee); q += 1 }
            let flags = fp.pointee.flags
            if flags & JustCallFlags.base != 0 {
                // The base frame of this activation group: a construct entry (justConstruct) applies the
                // [[Construct]] result rule here; callee and this are borrowed from the entry.
                if _slowPath(flags & JustCallFlags.ctor != 0) {
                    let t = fp.pointee.thisV
                    if result.isObj { justFree(h, t) } else { justFree(h, result); result = t }
                }
                return result
            }
            let calleeP = fp.pointee.callee
            if flags & JustCallFlags.ctor != 0 {
                let t = fp.pointee.thisV
                if result.isObj { justFree(h, t) } else { justFree(h, result); result = t }
            }
            if flags & JustCallFlags.method != 0 {
                if flags & JustCallFlags.thisBorrowed == 0 { justFree(h, calleeP.pointee) }
                if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }
            } else {
                if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, calleeP.pointee) }
                // call_constructor's new.target (thisBorrowed = that slot borrowed)
                if flags & JustCallFlags.ctor != 0, flags & JustCallFlags.thisBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }
            }
            let dest = fp.pointee.dest
            sp = calleeP
            fp -= 1
            code = fp.pointee.code; ics = code.pointee.ics
            argv = fp.pointee.argv; locs = fp.pointee.locs
            ip = fp.pointee.resumeIP.unsafelyUnwrapped
            if dest == -1 {
                sp.pointee = result; sp += 1
            } else if dest == -2 {
                justFree(h, result)
            } else {
                if dest & 0x10000 != 0, !result.isInt {
                    if result.isNumber { result = .int(justDoubleToInt32(result.dbl)) }
                    else { result = justFusedToInt32(h, result, sp, fp); if result.isException { ip -= 4; break unwind } }   // FIX-01
                }
                let p = locs + Int(dest & 0xFFFF); let old = p.pointee; p.pointee = result; justFree(h, old)
            }
        case .throw_:
            sp -= 1
            _ = justThrowValue(h, sp.pointee)
            break unwind
        // CORE-20: generators and async functions (VM/Suspend.swift). A park leaves the activation as `ret` does:
        // the result in argv[0], sp = argv + 1, ip at the one-word `ret`.
        case .initialYield:
            justSuspendInitialYield(h, fp, sp, ip)
            sp = argv + 1; ip = justSuspendRetWord
        case .yield_:
            sp -= 1
            justSuspendYield(h, fp, sp, ip, sp.pointee)
            sp = argv + 1; ip = justSuspendRetWord
        case .resumeGen:
            let m = justSuspendTakeMode(fp)
            if m == JustResumeMode.next { ip += Int(ip[1]) }
            else if m == JustResumeMode.throwing { sp -= 1; _ = justThrowValue(h, sp.pointee); break unwind }
            else { ip += 2 }                                  // return: the compiler's return path follows
        case .yieldStarInit:
            h.pointee.vmSP = sp + 1; h.pointee.vmFP = fp + 1    // these arms run JS (iterator methods, getters, then)
            guard justSuspendGetIterator(h, sp) else { break unwind }
            sp += 1; ip += 1
        case .yieldStar:
            h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
            let r = justSuspendYieldStar(h, fp, sp, ip)
            if r == 0 { sp -= 2; ip += Int(ip[1]) }
            else if r == 1 { sp -= 2; ip += 2 }
            else if r == 2 { sp = argv + 1; ip = justSuspendRetWord }
            else { break unwind }
        case .asyncStart:
            let p = locs + Int(ip[1]); let old = p.pointee
            p.pointee = justNewPromiseValue(h); justFree(h, old)
            ip += 2
        case .await_:
            h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
            guard justSuspendAwait(h, fp, sp, ip) else { break unwind }
            sp = argv + 1; ip = justSuspendRetWord
        case .asyncResolve, .asyncReject:
            h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
            justSuspendSettle(h, sp, reject: w == Int32(JOp.asyncReject.rawValue))
            sp -= 1; ip += 1
        case .tryBegin, .tryEnd:
            ip += 1 + justOperandCount(unsafeBitCast(UInt8(truncatingIfNeeded: w), to: JOp.self))   // IR only: never emitted
        // ---- CORE-19 iteration: one arm, one out-of-line call (VM/Iteration.swift `justIterationOp`); five
        // inline arms cost fib/calls +1.7 % instructions through the loop's register allocation.
        case .forInStart, .forOfStart, .forOfNext, .forInNext, .forOfClose:
            let r = justIterationOp(h, fp, ip, locs, sp)
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        // ---- PARSE-18 patterns / spread / parameter prologue: one arm, one out-of-line call (VM/Patterns.swift).
        case .pattern:
            let r = justPatternOp(h, fp, ip, locs, sp)
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        case .classOp:
            let r = justClassOpEntry(h, fp, ip, locs, sp)
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        // ---- PARSE-20 async generators / async iteration: one arm, one out-of-line call (VM/SuspendAsync.swift).
        case .asyncOp:
            let r = justAsyncOp(h, fp, ip, locs, sp)
            sp = r.sp
            guard let nip = r.ip else { break unwind }
            ip = nip
        // ---- CORE-21 eval / with: one arm, one out-of-line call (VM/Eval.swift).
        case .evalOp:
            let r = justEvalOp(h, fp, ip, locs, sp)
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        case .pollBackEdge, .pollInterrupt:
            // PERF-1: an interrupt request patched this back-edge op (VM/Poll.swift): restore it, poll, run it.
            // (pollInterrupt: CORE-11's stub op, unused since PERF-1.) nil = terminated (uncatchable).
            guard let nip = justServicePoll(h, ip) else { break unwind }
            ip = nip
        // PARSE-16: operators / assignment / literals / templates. One cold arm, one out-of-line call
        // (VM/Ops16.swift). d == 0 = a throw (operands left as the op found them); else the ip advance.
        case .pushHole:
            sp.pointee = .uninitialized; sp += 1; ip += 1
        case .getByVal:
            // PERF-THROW: a present dense Array element inline; everything else in justOp16.
            let key = (sp - 1).pointee, obj = (sp - 2).pointee
            if key.isInt, obj.isObj, obj.objPtr.pointee.classID == JustClass.array.rawValue {
                let f = justElemFastGet(obj.objPtr, UInt32(bitPattern: key.int32))
                if !f.isUninitialized { justDup(f); justFree(h, obj); sp -= 1; (sp - 1).pointee = f; ip += 1; continue }
            }
            let r = justGetByValOp(h, fp, ip, locs, sp)             // PERF-FORIN: not justOp16's frame
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        case .binSlow where ip[1] >= JustStrChainSub.base:          // PERF-STRINGS: string chain / template step
            h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1            // ToPrimitive / toString may re-enter: nest above
            guard let nsp = justStrChainStep(h, sp, locs, ip[1]) else { break unwind }
            sp = nsp; ip += 2
        case .binSlow:
            let r = justOp16(h, fp, ip, locs, sp)
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        case .pushStr:
            // PERF-FIELD-QUICK: a string literal whose atom already has its (immortal) cell; justOp16 builds the rest.
            if let c = justAtomCachedCell(h, UInt32(bitPattern: ip[1])) {
                c.pointee.rc &+= 1
                sp.pointee = .string(c); sp += 1; ip += 2; continue
            }
            let r = justOp16(h, fp, ip, locs, sp)
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        case .arrayLit:
            // PERF-FIELD-QUICK: the array literal without justOp16's frame (justOp16's case does the same).
            let n = Int(ip[1])
            let arr = justNewArrayFrom(h, sp - n, n, consume: true)
            sp -= n; sp.pointee = arr; sp += 1; ip += 2
        case .regexpNew, .bigintNew, .toStr, .concatStr, .powOp, .inOp, .instOf, .typeofOp, .typeofVar,
             .getByVal2, .putByVal, .defineByVal, .delField, .delByVal, .delVar,
             .newTargetOp, .setProtoLit, .templateObject:
            let r = justOp16(h, fp, ip, locs, sp)
            sp = r.sp
            if r.d == 0 { break unwind }
            ip += r.d
        }
        continue
        }
        // Enter a forwarded call or unwind a throw to its handler or the outer activation.
        let cp = justUnwind(h, frames, fp, sp, ip)
        guard let hip = cp.ip else { return .exception }
        fp = cp.fp; sp = cp.sp; ip = hip
        code = fp.pointee.code; ics = code.pointee.ics
        argv = fp.pointee.argv; locs = fp.pointee.locs
    }
}
