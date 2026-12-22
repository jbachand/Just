// Call.swift — JUST_PORT.md §2.11 (Core v2 contract; owner after CORE-00: CORE-14).
// Calls from natives into JS, callability tests, and the owned temporary value list.

import Foundation

/// Runs `body` with the callee's realm current (D15: the call path switches realms on a byte compare and
/// restores on return).
@inline(__always) nonisolated private func justInCalleeRealm(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                         _ body: () -> JustValue) -> JustValue {
    let ri = o.pointee.realm
    if _fastPath(ri == h.pointee.realmIndex) { return body() }
    let saved = h.pointee.realm
    if let r = h.pointee.realms[Int(ri)] { justEnterRealm(h, r) }
    let v = body()
    justEnterRealm(h, saved)
    return v
}

@inline(__always) nonisolated private func justArgsPtr(_ argv: UnsafePointer<JustValue>?) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(mutating: argv ?? UnsafePointer(bitPattern: 8)!)
}

/// [[Call]] from a native: args borrowed, result owned (or .exception). Re-enters the VM loop (no Swift recursion per JS frame).
nonisolated func justCall(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue, _ argv: UnsafePointer<JustValue>?, _ argc: Int) -> JustValue {
    guard f.isObj else { return justThrowNotCallable(h, f) }
    let o = f.objPtr
    let cid = o.pointee.classID
    if cid == JustClass.nativeFunction.rawValue {
        return justInCalleeRealm(h, o) {
            JustValue(bits: justNativeFnOf(o)(UnsafeMutableRawPointer(h), this.bits, justArgsPtr(argv), Int32(argc), UnsafeMutableRawPointer(o)))
        }
    }
    if cid == JustClass.bytecodeFunction.rawValue {
        return justInCalleeRealm(h, o) { justCallBytecode(h, o, this, argv, argc, construct: false) }
    }
    if let c = h.pointee.classes[Int(cid)].call {
        return JustValue(bits: c(UnsafeMutableRawPointer(h), this.bits, justArgsPtr(argv), Int32(argc), UnsafeMutableRawPointer(o)))
    }
    return justThrowNotCallable(h, f)
}
nonisolated func justCall0(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue) -> JustValue {
    justCall(h, f, this, nil, 0)
}
nonisolated func justCall1(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue, _ a0: JustValue) -> JustValue {
    var a = a0
    return withUnsafePointer(to: &a) { justCall(h, f, this, $0, 1) }
}
nonisolated func justCall2(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue, _ a0: JustValue, _ a1: JustValue) -> JustValue {
    var a = (a0, a1)
    return withUnsafeBytes(of: &a) { justCall(h, f, this, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), 2) }
}
nonisolated func justCall3(_ h: JustHeapPtr, _ f: JustValue, _ this: JustValue, _ a0: JustValue, _ a1: JustValue, _ a2: JustValue) -> JustValue {
    var a = (a0, a1, a2)
    return withUnsafeBytes(of: &a) { justCall(h, f, this, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), 3) }
}
/// A callback retained by the caller for a synchronous Array operation. Its object class is
/// immutable. Each ordinary call still checks the current realm and enters through the VM's
/// usual guarded callback frame. Fixed arities allow the argument copy to unroll.
nonisolated struct JustArrayCallback {
    private let value: JustValue
    private let bytecode: UnsafeMutablePointer<JustObject>?
    private let entry: JustArrayCallbackEntry?

    init(_ h: JustHeapPtr, _ fn: JustValue, this: JustValue, count: Int) {
        value = fn
        bytecode = fn.isObj && fn.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue ? fn.objPtr : nil
        #if os(Android)
        // The fast entry's own stack floor is Darwin-only (VM/JustVM.swift stays identical across platforms to keep
        // the bytecode engine identity): below the floor, take the ordinary entry, whose guard throws RangeError.
        if justNativeStackExhausted(h) { entry = nil; return }
        #endif
        entry = bytecode.flatMap { JustArrayCallbackEntry(h, function: $0, this: this, count: count) }
    }

    @inline(__always) private func call(_ h: JustHeapPtr, _ this: JustValue, _ args: UnsafeRawBufferPointer, _ count: Int, consuming: Int = 0) -> JustValue {
        let argv = args.baseAddress.unsafelyUnwrapped.assumingMemoryBound(to: JustValue.self)
        if let entry, let result = entry.invoke(h, argv, count: count, consuming: consuming) { return result }
        defer { for i in 0..<consuming { justFree(h, argv[i]) } }
        if let o = bytecode {
            return justInCalleeRealm(h, o) { justCallBytecode(h, o, this, argv, count, construct: false) }
        }
        return justCall(h, value, this, argv, count)
    }

    @inline(never) func compare(_ h: JustHeapPtr, _ lhs: JustValue, _ rhs: JustValue) -> JustValue {
        var args = (lhs, rhs)
        return withUnsafeBytes(of: &args) { call(h, .undefined, $0, 2) }
    }

    @inline(never) func visit(_ h: JustHeapPtr, _ this: JustValue, _ element: JustValue, _ index: JustValue, _ object: JustValue) -> JustValue {
        var args = (element, index, object)
        return withUnsafeBytes(of: &args) { call(h, this, $0, 3) }
    }

    /// PERF-ARRAY-INPLACE: runs the callback for the iteration's current element and then for the dense own
    /// elements that follow it, without returning to the method's loop in between. The caller reads the
    /// iteration's `state` unless the result is an exception. nil = not available (nothing ran): use `visit`.
    @inline(never) func iterate(_ h: JustHeapPtr, _ iteration: UnsafeMutablePointer<JustArrayIteration>) -> JustValue? {
        guard let entry else { return nil }
        return entry.iterate(h, iteration)
    }

    /// The caller transfers the accumulator and element. The VM owns them throughout the callback.
    @inline(never) func reduce(_ h: JustHeapPtr, _ accumulator: JustValue, _ element: JustValue,
                                _ index: JustValue, _ object: JustValue) -> JustValue {
        var args = (accumulator, element, index, object)
        return withUnsafeBytes(of: &args) { call(h, .undefined, $0, 4, consuming: 2) }
    }
}

/// [[Construct]] (ES 7.3.15 Construct): `newTarget` borrowed (pass `f` for `new f(...)`). Args borrowed, result owned.
nonisolated func justConstruct(_ h: JustHeapPtr, _ f: JustValue, newTarget: JustValue, _ argv: UnsafePointer<JustValue>?, _ argc: Int) -> JustValue {
    guard justIsConstructor(h, f) else { return justThrowNotConstructor(h, f) }
    let o = f.objPtr
    let cid = o.pointee.classID
    if cid == JustClass.nativeFunction.rawValue {
        return justInCalleeRealm(h, o) {
            JustValue(bits: justNativeFnOf(o)(UnsafeMutableRawPointer(h), newTarget.bits, justArgsPtr(argv),
                                              Int32(argc) | JustCallBits.construct, UnsafeMutableRawPointer(o)))
        }
    }
    if cid == JustClass.bytecodeFunction.rawValue {
        let caller = h.pointee.realmIndex
        let realmFlags = caller == o.pointee.realm ? 0 : (Int32(caller) + 1) << JustCallFlags.constructRealmShift
        return justInCalleeRealm(h, o) {
            // OrdinaryCreateFromConstructor(newTarget, "%Object.prototype%"): the prototype is read from new.target.
            let t = justNewFromConstructor(h, newTarget: newTarget, fallback: .objectProto, class: .object)
            if t.isException { return t }
            return justCallBytecode(h, o, t, argv, argc, construct: true, newTarget: newTarget, realmFlags: realmFlags)
        }
    }
    if let c = h.pointee.classes[Int(cid)].construct {
        return JustValue(bits: c(UnsafeMutableRawPointer(h), newTarget.bits, justArgsPtr(argv),
                                 Int32(argc) | JustCallBits.construct, UnsafeMutableRawPointer(o)))
    }
    return justThrowNotConstructor(h, f)
}
nonisolated func justIsCallable(_ h: JustHeapPtr, _ v: JustValue) -> Bool {
    guard v.isObj else { return false }
    let o = v.objPtr
    if h.pointee.classes[Int(o.pointee.classID)].flags.contains(.callable) { return true }
    // BLT-08: a proxy is callable per instance (target callable at ProxyCreate)
    return o.pointee.classID == JustClass.proxy.rawValue && o.pointee.b & JustProxyFlags.isFunc != 0
}
nonisolated func justIsConstructor(_ h: JustHeapPtr, _ v: JustValue) -> Bool {
    guard v.isObj else { return false }
    let o = v.objPtr
    switch o.pointee.classID {
    case JustClass.nativeFunction.rawValue:
        return !JustNativeFlags(rawValue: justNativeMetaOf(o).flags).isDisjoint(with: [.constructor, .ctorOrFunc])
    case JustClass.bytecodeFunction.rawValue:
        return justFnCode(o).pointee.hasPrototype
    case JustClass.boundFunction.rawValue:
        return justIsConstructor(h, justPayload(o, JustBoundRecord.self).pointee.target)   // ES 10.4.1.3 step 4
    case JustClass.proxy.rawValue:
        return o.pointee.b & JustProxyFlags.isConstructor != 0          // BLT-08: per instance
    default:
        return h.pointee.classes[Int(o.pointee.classID)].flags.contains(.constructor)
    }
}

/// The VM's call op on a callee that is neither a bytecode nor a native function (bound functions, callable
/// host/proxy classes) or not callable at all: cold, out of the loop. `calleeP` is the call's first slot
/// (call: [f, args], callMethod: [this, f, args], callCtor: [f, new.target, args]).
/// A forwarded bound call consumes its slots and returns nil with vmRedirect set. Other calls borrow
/// the operands and return their result, or nil with the exception set.
@inline(never) nonisolated func justCallOtherCallable(_ h: JustHeapPtr, _ f: JustValue, isCall: Bool, isMethod: Bool,
                                                      calleeP: UnsafeMutablePointer<JustValue>, argc: Int, ip: UnsafePointer<Int32>) -> JustValue? {
    if (isCall || isMethod), justForwardBound(h, f, calleeP, argc, method: isMethod, ip: ip) {
        justQuicken(ip, isMethod ? .forwardBoundMethod : .forwardBoundCall)
        return nil
    }
    let argp = UnsafePointer(calleeP + (isCall ? 1 : 2))
    let r: JustValue
    if !isCall && !isMethod {
        r = justConstruct(h, f, newTarget: (calleeP + 1).pointee, argp, argc)
    } else {
        r = justCall(h, f, isMethod ? calleeP.pointee : .undefined, argp, argc)
    }
    return r.isException ? nil : r
}

/// Owned temporary list of values (sort buffers, ownKeys results, iterableToList, bound args). Frees each element.
nonisolated struct JustValueList { var ptr: UnsafeMutablePointer<JustValue>?; var count: Int; var cap: Int }
nonisolated func justListAppend(_ h: JustHeapPtr, _ l: inout JustValueList, _ v: JustValue /*consumed*/) {
    if l.count == l.cap {
        let ncap = max(8, l.cap * 2)
        let n = UnsafeMutablePointer<JustValue>.allocate(capacity: ncap)
        if let p = l.ptr { n.moveInitialize(from: p, count: l.count); p.deallocate() }
        l.ptr = n; l.cap = ncap
    }
    (l.ptr.unsafelyUnwrapped + l.count).initialize(to: v)
    l.count += 1
}
nonisolated func justListFree(_ h: JustHeapPtr, _ l: inout JustValueList) {
    if let p = l.ptr {
        for i in 0..<l.count { justFree(h, p[i]) }
        p.deallocate()
    }
    l = JustValueList(ptr: nil, count: 0, cap: 0)
}
nonisolated func justIterableToList(_ h: JustHeapPtr, _ iterable: JustValue, _ out: inout JustValueList) -> Bool {
    justIterableToListImpl(h, iterable, &out)   // CORE-19: VM/Iteration.swift
}
