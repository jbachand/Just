// Forward an ordinary call to a bytecode target in the same interpreter activation.
// Every eligibility check precedes the first change to the caller's owned slots.
import Foundation

private nonisolated enum JustForwardTarget { case ready, fallback, terminated }

/// A lowered frame limit signals an interrupt as well as physical overflow. Service the
/// interrupt in this activation so a long chain of forwarded calls stays on the VM stack.
@inline(__always) private nonisolated func justForwardTarget(_ h: JustHeapPtr, _ f: JustValue, poll: Bool = true) -> JustForwardTarget {
    guard f.isObj, justClassRealmWord(f.objPtr) == h.pointee.realmKeyBC,
          let next = h.pointee.vmFP else { return .fallback }
    if _slowPath(next >= h.pointee.frameLimit.unsafelyUnwrapped) {
        // A user-visible spread source must be copied before a pending host callback can mutate it.
        if !poll { return .fallback }
        let disposition = justStackGuard(h, next, h.pointee.frames + h.pointee.frameCap)
        if disposition != 0 { return disposition == 2 ? .terminated : .fallback }
    }
    return .ready
}

@inline(__always) private nonisolated func justForwardFits(_ h: JustHeapPtr, _ f: JustValue,
    _ base: UnsafeMutablePointer<JustValue>, _ argc: Int) -> Bool {
    let code = justFnCode(f.objPtr)
    let need = 2 + max(argc, Int(code.pointee.argCount)) + Int(code.pointee.varCount) + Int(code.pointee.stackSize) + 4
    return need < h.pointee.stackCap - (base - h.pointee.stack)
}

/// The callee, receiver and actual arguments are now owned. The interpreter's cold dispatch
/// exit consumes the new frame and resumes the caller four words past the original call site.
@inline(__always) private nonisolated func justForwardFrame(_ h: JustHeapPtr, _ base: UnsafeMutablePointer<JustValue>,
    _ argc: Int, _ dest: Int32) {
    let fn = base[1].objPtr, code = justFnCode(fn)
    let argv = base + 2
    let n = max(argc, Int(code.pointee.argCount))
    let locals = argv + n, top = locals + Int(code.pointee.varCount)
    var p = argv + argc
    while p < top { p.pointee = .undefined; p += 1 }
    h.pointee.vmFP.unsafelyUnwrapped.pointee = JustFrame(code: code, fn: fn, thisV: base[0], openRefs: nil,
        callee: base, argv: argv, locs: locals, resumeIP: nil, nArgs: Int32(n), actualArgCount: Int32(argc),
        flags: JustCallFlags.method, dest: dest)
    h.pointee.vmRedirect = true
}

/// Only the native directly called by this interpreter site can consume its stack slots.
/// Reflect, Proxy and native-to-native calls use borrowed buffers and keep their ordinary ABI.
@inline(never) nonisolated func justForwardFunctionNative(_ h: JustHeapPtr, _ f: JustValue,
    _ native: UnsafeMutableRawPointer, _ rawArgs: UnsafeMutableRawPointer, _ argc: Int, apply: Bool) -> Bool {
    guard let top = h.pointee.vmSP, let next = h.pointee.vmFP, next > h.pointee.frames,
          argc + 2 <= top - h.pointee.stack else { return false }
    let ap = top - argc, caller = next - 1
    guard UnsafeRawPointer(ap) == UnsafeRawPointer(rawArgs),
          let ip = caller.pointee.resumeIP,
          UInt8(truncatingIfNeeded: ip[0]) == JOp.callMethod.rawValue || UInt8(truncatingIfNeeded: ip[0]) == JOp.callMethodN.rawValue,
          ip[1] == Int32(argc), ap[-1].bits == JustValue.obj(justCallee(native)).bits,
          ap[-2].bits == f.bits else { return false }
    // A call via another realm's native executes in a nested realm switch. It must not
    // transfer control to the current interpreter loop, whose cached realm key is unchanged.
    if let owner = caller.pointee.fn {
        guard owner.pointee.realm == h.pointee.realmIndex else { return false }
    } else {
        guard caller.pointee.thisV.bits == JustValue.obj(h.pointee.realmGlobal.unsafelyUnwrapped).bits else { return false }
    }
    guard justForwardMethodArguments(h, f, ap, argc, apply: apply, ip: ip) else { return false }
    justQuicken(ip, apply ? .forwardApplyMethod : .forwardCallMethod)
    return true
}

/// A previously observed built-in or bound function. Check every dynamic operand again
/// before using the interpreter's arguments. A failed guard retries the original instruction.
@inline(never) nonisolated func justForwardAtSite(_ h: JustHeapPtr, _ caller: UnsafeMutablePointer<JustFrame>,
    _ top: UnsafeMutablePointer<JustValue>, _ ip: UnsafePointer<Int32>) -> Bool {
    let argc = Int(ip[1]), ap = top - argc
    let op = ip.pointee
    h.pointee.vmSP = top; h.pointee.vmFP = caller + 1
    if op == Int32(JOp.forwardBoundCall.rawValue) || op == Int32(JOp.forwardBoundMethod.rawValue) {
        let method = op == Int32(JOp.forwardBoundMethod.rawValue)
        return justForwardBound(h, ap[-1], ap - (method ? 2 : 1), argc, method: method, ip: ip)
    }
    let native = ap[-1]
    let apply = ip.pointee == Int32(JOp.forwardApplyMethod.rawValue)
    guard native.isObj, justClassRealmWord(native.objPtr) == h.pointee.realmKeyNative,
          justIsNativeFn(native, apply ? justFunctionApply : justFunctionCall) else { return false }
    return justForwardMethodArguments(h, ap[-2], ap, argc, apply: apply, ip: ip)
}

@inline(__always) private nonisolated func justForwardMethodArguments(_ h: JustHeapPtr, _ f: JustValue,
    _ ap: UnsafeMutablePointer<JustValue>, _ argc: Int, apply: Bool, ip: UnsafePointer<Int32>) -> Bool {
    // The host's interrupt callback can re-enter JavaScript. Inspect the argument array after it returns.
    let state = justForwardTarget(h, f)
    guard state == .ready else { return state == .terminated }
    let base = ap - 2, thisArg: JustValue = argc > 0 ? ap[0] : .undefined
    let list: JustValue = apply && argc > 1 ? ap[1] : .undefined
    let n: Int
    if apply {
        if list.isUndefinedOrNull { n = 0 }
        else {
            guard let count = justPackedArrayCount(list),
                  count <= max(0, h.pointee.stackCap - (ap - h.pointee.stack) - argc - 64) else { return false }
            n = count
        }
    } else { n = max(0, argc - 1) }
    guard justForwardFits(h, f, base, n) else { return false }
    if ip[2] & JustCallFlags.thisBorrowed != 0 { justDup(f) }
    if ip[2] & JustCallFlags.funcBorrowed == 0 { justFree(h, ap[-1]) }
    base[0] = thisArg; base[1] = f
    if apply {
        if argc > 2 { for i in 2..<argc { justFree(h, ap[i]) } }
        justCopyPackedElements(list, ap, n)
        justFree(h, list)
    } else {
        for i in 0..<n { ap[i] = ap[i + 1] }
    }
    justForwardFrame(h, base, n, ip[3])
    return true
}

@inline(never) nonisolated func justForwardBound(_ h: JustHeapPtr, _ f: JustValue, _ base: UnsafeMutablePointer<JustValue>,
    _ argc: Int, method: Bool, ip: UnsafePointer<Int32>) -> Bool {
    guard f.isObj, f.objPtr.pointee.classID == JustClass.boundFunction.rawValue,
          f.objPtr.pointee.realm == h.pointee.realmIndex else { return false }
    let record = justBoundRecordOf(f.objPtr)
    let prefix = Int(record.pointee.boundCount), total = prefix + argc
    let target = record.pointee.target, thisArg = record.pointee.boundThis
    let state = justForwardTarget(h, target)
    guard state == .ready else { return state == .terminated }
    guard justForwardFits(h, target, base, total) else { return false }
    let args = base + (method ? 2 : 1)
    if prefix != 0 || !method {
        for i in (0..<argc).reversed() { base[2 + prefix + i] = args[i] }
    }
    justDup(target); justDup(thisArg)
    let boundArgs = justBoundArgs(record)
    for i in 0..<prefix { let v = boundArgs[i]; justDup(v); base[2 + i] = v }
    if method && ip[2] & JustCallFlags.thisBorrowed == 0 { justFree(h, base[0]) }
    if ip[2] & JustCallFlags.funcBorrowed == 0 { justFree(h, f) }
    base[0] = thisArg; base[1] = target
    justForwardFrame(h, base, total, ip[3])
    return true
}

@inline(never) nonisolated func justForwardSpread(_ h: JustHeapPtr, _ base: UnsafeMutablePointer<JustValue>,
    _ f: JustValue, _ array: JustValue, method: Bool, packedCount: Int? = nil) -> Bool {
    // arrSpread already observed the author's iterator. Only use this direct frame for
    // a packed temporary while the normal iterator and its next method are intact.
    let state = justForwardTarget(h, f, poll: packedCount == nil)
    guard state == .ready else { return state == .terminated }
    let n: Int
    if let packedCount {
        n = packedCount
    } else {
        guard justProtectorIntact(h, JustProtector.arrayIterator), let count = justPackedArrayCount(array) else { return false }
        n = count
    }
    guard justForwardFits(h, f, base, n) else { return false }
    if !method { base[1] = f; base[0] = .undefined }
    justCopyPackedElements(array, base + 2, n)
    justFree(h, array)
    justForwardFrame(h, base, n, -1)
    return true
}
