// Disposable.swift — T262-DISP: explicit resource management, library half (ES2026 "Explicit Resource Management"):
// SuppressedError, DisposableStack, AsyncDisposableStack, Symbol.dispose / Symbol.asyncDispose (SymbolBuiltin.swift),
// %IteratorPrototype%[@@dispose] and %AsyncIteratorPrototype%[@@asyncDispose] (rows in Generator.swift).
// `using` / `await using` are NOT compiled: the system jsc (the reference) has no syntax for them even with
// JSC_useExplicitResourceManagement=true, so there is nothing to probe against.
//
// Layout (golden snapshot, captured with JSC_useExplicitResourceManagement=true): DisposableStack.prototype = adopt,
// defer, dispose, get disposed, use, move, constructor, @@dispose (= dispose), @@toStringTag; AsyncDisposableStack.
// prototype = adopt, defer, disposeAsync, get disposed, move, use, constructor, @@asyncDispose (= disposeAsync), tag.
//
// A stack is class .disposableStack / .asyncDisposableStack: word `a` = its [[DisposeCapability]] (an internal Array,
// owned; never reachable from JS) holding (value, method, hint) triples in add order; u32 = 1 once disposed.
// DisposeResources walks the triples last to first. The async version is a native state machine over BLT-28's promise
// core (the same Await as ArrayFromAsync.swift: PromiseResolve + PerformPromiseThen with a native continuation).
// Behaviour follows the spec (jsc deviates: its AsyncDisposableStack.use does not fall back to @@dispose);
// texts are jsc's (probes rt.disp.* / tmpl.disp.*, JustDisposableText).

import Foundation

nonisolated enum JustDisposableText {
    static let notObject: StaticString = "Disposable value must be an object"          // rt.disp.notObject
    static let disposeNotCallable: StaticString = "@@dispose must be callable"           // rt.disp.notCallable
    static let asyncDisposeNotCallable: StaticString = "@@asyncDispose must be callable" // rt.disp.notCallableAsync
    /// "<C>.prototype.<m> requires that |this| be a <C> object" (tmpl.disp.this / thisAsync / disposeAsyncThis)
    static func this(_ c: String, _ m: String) -> String { "\(c).prototype.\(m) requires that |this| be a \(c) object" }
    /// jsc says "DisposableStack" for both classes here (tmpl.disp.getter / getterAsync).
    static func getter(_ c: String) -> String { "\(c).prototype.disposed getter requires that |this| be a DisposableStack object" }
    /// ReferenceError (tmpl.disp.pending / pendingAsync)
    static func pending(_ c: String, _ m: String) -> String { "\(c).prototype.\(m) requires that |this| be a pending \(c) object" }
    /// tmpl.disp.onDispose / onAsyncDispose
    static func callback(_ c: String, _ m: String, async: Bool) -> String {
        "\(c).prototype.\(m) requires that \(async ? "onAsyncDispose" : "onDispose") argument be a callable"
    }
}

/// Resource hints (the third element of a triple).
nonisolated enum JustDisposeHint { static let sync: Int32 = 0, async: Int32 = 1 }

// MARK: - Stack records

@inline(__always) nonisolated private func justDispName(_ async: Bool) -> String { async ? "AsyncDisposableStack" : "DisposableStack" }

/// `this` as a stack of the class (borrowed), or nil with jsc's TypeError set.
@inline(__always) nonisolated private func justDispThis(_ h: JustHeapPtr, _ this: UInt64, async: Bool, _ m: StaticString)
    -> UnsafeMutablePointer<JustObject>? {
    let v = JustValue(bits: this)
    let cls = async ? JustClass.asyncDisposableStack : JustClass.disposableStack
    if v.isObj && v.objPtr.pointee.classID == cls.rawValue { return v.objPtr }
    _ = justThrow(h, .typeError, JustDisposableText.this(justDispName(async), m.description))
    return nil
}

/// `this` as a pending stack, or nil with the TypeError / ReferenceError set.
@inline(__always) nonisolated private func justDispPending(_ h: JustHeapPtr, _ this: UInt64, async: Bool, _ m: StaticString)
    -> UnsafeMutablePointer<JustObject>? {
    guard let o = justDispThis(h, this, async: async, m) else { return nil }
    if o.pointee.u32 != 0 {
        _ = justThrow(h, .referenceError, JustDisposableText.pending(justDispName(async), m.description))
        return nil
    }
    return o
}

/// A new pending stack with an empty capability. `proto` borrowed.
nonisolated private func justNewDisposableStack(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?, async: Bool) -> JustValue {
    let cls = async ? JustClass.asyncDisposableStack : JustClass.disposableStack
    return justNewWithPayload(h, proto: proto, class: cls.rawValue, a: justNewArray(h, capacity: 0).bits, b: 0)
}

/// Appends a (value, method, hint) triple (value / method borrowed). false = exception (cannot happen in practice:
/// the internal array is fast and extensible).
nonisolated private func justDispAppend(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue,
                                         _ method: JustValue, _ hint: Int32) -> Bool {
    let arr = JustValue(bits: o.pointee.a).objPtr
    if justArrayPush(h, arr, justDupped(value)) < 0 { return false }
    if justArrayPush(h, arr, justDupped(method)) < 0 { return false }
    return justArrayPush(h, arr, .int(hint)) >= 0
}

/// Takes the capability out of the stack (owned array) and marks it disposed.
nonisolated private func justDispTake(_ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let a = JustValue(bits: o.pointee.a)
    o.pointee.a = JustValue.undefined.bits
    o.pointee.u32 = 1
    return a
}

/// Triple `i` of a capability array (borrowed values).
@inline(__always) nonisolated private func justDispTriple(_ arr: JustValue, _ i: Int) -> (value: JustValue, method: JustValue, hint: Int32) {
    let p = justElemPtr(arr.objPtr).unsafelyUnwrapped + i * 3
    return (p[0], p[1], p[2].int32)
}
@inline(__always) nonisolated private func justDispCount(_ arr: JustValue) -> Int { Int(justElemCount(arr.objPtr)) / 3 }

// MARK: - GetDisposeMethod / CreateDisposableResource / AddDisposableResource

/// GetMethod(V, key) with jsc's text for a non-callable result. Owned result (undefined when absent).
nonisolated private func justDispGetMethod(_ h: JustHeapPtr, _ v: JustValue, _ key: JustAtom, _ text: StaticString) -> JustValue {
    let f = justGetV(h, v, key)
    if f.isException { return f }
    if f.isUndefinedOrNull { return .undefined }
    if !justIsCallable(h, f) { justFree(h, f); return justThrow(h, .typeError, text.description) }
    return f
}

/// The async-from-sync wrapper GetDisposeMethod makes for an async-dispose resource with only @@dispose: calls the
/// method on `this`, returns a promise resolved with undefined (rejected with what the call throws). Data 0 = method.
nonisolated let justDispAsyncFromSyncFn: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let p = justNewPromiseValue(h)
    let r = justCall0(h, justData(callee, 0).pointee, JustValue(bits: this))
    if r.isException {
        guard let e = justTakeCatchableException(h) else { justFree(h, p); return JustValue.exception.bits }
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e)
    } else {
        justFree(h, r)
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: .undefined)
    }
    return p.bits
}

/// GetDisposeMethod(V, hint) (V an object, borrowed). Owned result; undefined when there is none.
nonisolated private func justGetDisposeMethod(_ h: JustHeapPtr, _ v: JustValue, _ hint: Int32) -> JustValue {
    if hint == JustDisposeHint.async {
        let m = justDispGetMethod(h, v, JA.symAsyncDispose, JustDisposableText.asyncDisposeNotCallable)
        if !m.isUndefined { return m }
        let s = justDispGetMethod(h, v, JA.symDispose, JustDisposableText.disposeNotCallable)
        if s.isUndefined || s.isException { return s }
        var d = s
        return justNewNative(h, justDispAsyncFromSyncFn, name: JA.emptyString, length: 0, data: &d, nData: 1)
    }
    return justDispGetMethod(h, v, JA.symDispose, JustDisposableText.disposeNotCallable)
}

/// AddDisposableResource(cap, V, hint) without a method (`use`). false = exception.
nonisolated private func justDispAddValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue, _ hint: Int32) -> Bool {
    if v.isUndefinedOrNull {
        if hint == JustDisposeHint.sync { return true }
        return justDispAppend(h, o, .undefined, .undefined, hint)
    }
    guard v.isObj else { _ = justThrow(h, .typeError, JustDisposableText.notObject.description); return false }
    let m = justGetDisposeMethod(h, v, hint)
    if m.isException { return false }
    if m.isUndefined {
        let t = hint == JustDisposeHint.async ? JustDisposableText.asyncDisposeNotCallable : JustDisposableText.disposeNotCallable
        _ = justThrow(h, .typeError, t.description)
        return false
    }
    defer { justFree(h, m) }
    return justDispAppend(h, o, v, m, hint)
}

/// The adopt closure: Call(onDispose, undefined, «value»). Data 0 = value, 1 = onDispose.
nonisolated let justDispAdoptFn: JustNativeFn = { hp, _, _, _, callee in
    let h = justHeap(hp)
    return justCall1(h, justData(callee, 1).pointee, .undefined, justData(callee, 0).pointee).bits
}

/// SuppressedError created by DisposeResources: own error, suppressed (W|C), no message. Both borrowed.
nonisolated private func justNewSuppressedError(_ h: JustHeapPtr, error: JustValue, suppressed: JustValue) -> JustValue {
    let e = justNewError(h, .suppressedError, message: .undefined)
    justSetOwn(h, e.objPtr, JA.error, justDupped(error), flags: UInt8(JP.wc))
    justSetOwn(h, e.objPtr, justAtom(h, "suppressed"), justDupped(suppressed), flags: UInt8(JP.wc))
    justErrorAttachStack(h, e.objPtr)
    return e
}

// MARK: - SuppressedError (error, suppressed, message)

nonisolated let justSuppressedErrorCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let nt = justIsConstruct(argc) ? JustValue(bits: this) : JustValue.obj(justCallee(callee))
    let proto = justWeakCtorProto(h, nt, callee, .suppressedErrorProto)
    if proto.isException { return proto.bits }
    let o = justNewObject(h, proto: proto.isObj ? proto.objPtr : nil, class: .error)
    justFree(h, proto)
    o.pointee.u32 = UInt32(JustErrorType.suppressedError.rawValue)
    let msg = justArg(argv, argc, 2)
    if !msg.isUndefined {
        let s = justToString(h, msg)
        if s.isException { justFree(h, .obj(o)); return JustValue.exception.bits }
        justSetOwn(h, o, JA.message, s, flags: UInt8(JP.wc))
    }
    justSetOwn(h, o, JA.error, justDupped(justArg(argv, argc, 0)), flags: UInt8(JP.wc))
    justSetOwn(h, o, justAtom(h, "suppressed"), justDupped(justArg(argv, argc, 1)), flags: UInt8(JP.wc))
    justErrorAttachStack(h, o)
    return JustValue.obj(o).bits
}

// MARK: - DisposableStack / AsyncDisposableStack (shared bodies; magic 1 = async)

/// The constructors' magic is not in the family tuple: one wrapper each.
nonisolated let justDisposableStackCtorSync: JustNativeFn = { hp, t, a, c, f in justDispCtorBody(hp, t, a, c, f, async: false) }
nonisolated let justDisposableStackCtorAsync: JustNativeFn = { hp, t, a, c, f in justDispCtorBody(hp, t, a, c, f, async: true) }
@inline(__always) nonisolated private func justDispCtorBody(_ hp: UnsafeMutableRawPointer, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                                           _ argc: Int32, _ callee: UnsafeMutableRawPointer, async: Bool) -> UInt64 {
    let h = justHeap(hp)
    if !justIsConstruct(argc) {
        return justThrow(h, .typeError, "calling " + justDispName(async) + " constructor without new is invalid").bits
    }
    let proto = justWeakCtorProto(h, JustValue(bits: this), callee, async ? .asyncDisposableStackProto : .disposableStackProto)
    if proto.isException { return proto.bits }
    defer { justFree(h, proto) }
    return justNewDisposableStack(h, proto: proto.isObj ? proto.objPtr : nil, async: async).bits
}

/// get disposed
nonisolated let justDisposableDisposed: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let async = justMagic(callee) != 0
    let v = JustValue(bits: this)
    let cls = async ? JustClass.asyncDisposableStack : JustClass.disposableStack
    guard v.isObj && v.objPtr.pointee.classID == cls.rawValue else {
        return justThrow(h, .typeError, JustDisposableText.getter(justDispName(async))).bits
    }
    return JustValue.bool(v.objPtr.pointee.u32 != 0).bits
}

/// use(value)
nonisolated let justDisposableUse: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let async = justMagic(callee) != 0
    guard let o = justDispPending(h, this, async: async, "use") else { return JustValue.exception.bits }
    let v = justArg(argv, argc, 0)
    if !justDispAddValue(h, o, v, async ? JustDisposeHint.async : JustDisposeHint.sync) { return JustValue.exception.bits }
    return justDupped(v).bits
}

/// adopt(value, onDispose)
nonisolated let justDisposableAdopt: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let async = justMagic(callee) != 0
    guard let o = justDispPending(h, this, async: async, "adopt") else { return JustValue.exception.bits }
    let v = justArg(argv, argc, 0), cb = justArg(argv, argc, 1)
    guard justIsCallable(h, cb) else {
        return justThrow(h, .typeError, JustDisposableText.callback(justDispName(async), "adopt", async: async)).bits
    }
    var d = (justDupped(v), justDupped(cb))
    let f = withUnsafeBytes(of: &d) {
        justNewNative(h, justDispAdoptFn, name: JA.emptyString, length: 0,
                      data: $0.baseAddress!.assumingMemoryBound(to: JustValue.self), nData: 2)
    }
    defer { justFree(h, f) }
    if !justDispAppend(h, o, .undefined, f, async ? JustDisposeHint.async : JustDisposeHint.sync) { return JustValue.exception.bits }
    return justDupped(v).bits
}

/// defer(onDispose)
nonisolated let justDisposableDefer: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let async = justMagic(callee) != 0
    guard let o = justDispPending(h, this, async: async, "defer") else { return JustValue.exception.bits }
    let cb = justArg(argv, argc, 0)
    guard justIsCallable(h, cb) else {
        return justThrow(h, .typeError, JustDisposableText.callback(justDispName(async), "defer", async: async)).bits
    }
    if !justDispAppend(h, o, .undefined, cb, async ? JustDisposeHint.async : JustDisposeHint.sync) { return JustValue.exception.bits }
    return JustValue.undefined.bits
}

/// move(): a new stack of %(Async)DisposableStack.prototype% (the current realm's) takes the resources.
nonisolated let justDisposableMove: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let async = justMagic(callee) != 0
    guard let o = justDispPending(h, this, async: async, "move") else { return JustValue.exception.bits }
    let proto = justIntrinsicObject(h, async ? .asyncDisposableStackProto : .disposableStackProto)
    let n = justNewWithPayload(h, proto: proto, class: o.pointee.classID, a: justDispTake(o).bits, b: 0)
    o.pointee.a = justNewArray(h, capacity: 0).bits     // NewDisposeCapability(); the state stays disposed
    return n.bits
}

/// DisposableStack.prototype.dispose(): DisposeResources (all hints are sync-dispose).
nonisolated let justDisposableDispose: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justDispThis(h, this, async: false, "dispose") else { return JustValue.exception.bits }
    if o.pointee.u32 != 0 { return JustValue.undefined.bits }
    let arr = justDispTake(o)
    defer { justFree(h, arr) }
    var err: JustValue? = nil                 // the throw completion so far (owned)
    var i = justDispCount(arr)
    while i > 0 {
        i -= 1
        let t = justDispTriple(arr, i)
        if t.method.isUndefined { continue }
        let r = justCall0(h, t.method, t.value)
        if !r.isException { justFree(h, r); continue }
        guard let e = justTakeCatchableException(h) else {
            if let x = err { justFree(h, x) }
            return JustValue.exception.bits
        }
        if let prev = err {
            err = justNewSuppressedError(h, error: e, suppressed: prev)
            justFree(h, e); justFree(h, prev)
        } else {
            err = e
        }
    }
    if let e = err { return justThrowValue(h, e).bits }
    return JustValue.undefined.bits
}

// MARK: - AsyncDisposableStack.prototype.disposeAsync: the async DisposeResources machine

/// Data slots of the machine record.
nonisolated enum JustDAS {
    static let promise = 0, list = 1, index = 2, error = 3, flags = 4
    static let count = 5
}
/// flags bits (an int in slot `flags`): 1 = error holds a throw completion, 2 = needsAwait, 4 = hasAwaited.
nonisolated enum JustDASFlag { static let hasError: Int32 = 1, needsAwait: Int32 = 2, hasAwaited: Int32 = 4 }
/// What the pending Await is waiting for (record word u32).
nonisolated enum JustDASStage { static let beforeSync: UInt32 = 0, result: UInt32 = 1, final: UInt32 = 2 }

nonisolated let justDisposeAsyncStateFn: JustNativeFn = { _, _, _, _, _ in JustValue.undefined.bits }

@inline(__always) nonisolated private func justDASSlot(_ st: UnsafeMutablePointer<JustObject>, _ i: Int) -> JustValue {
    justDataSlot(st, i).pointee
}
@inline(__always) nonisolated private func justDASSet(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ i: Int, _ v: JustValue) {
    let old = justDataSlot(st, i).pointee
    justDataSlot(st, i).pointee = v
    justFree(h, old)
}
@inline(__always) nonisolated private func justDASFlags(_ st: UnsafeMutablePointer<JustObject>) -> Int32 { justDASSlot(st, JustDAS.flags).int32 }
@inline(__always) nonisolated private func justDASSetFlags(_ st: UnsafeMutablePointer<JustObject>, _ f: Int32) {
    justDataSlot(st, JustDAS.flags).pointee = .int(f)
}

/// Records a throw completion `e` (consumed): the first one as is, later ones wrap the previous in a SuppressedError.
nonisolated private func justDASThrow(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ e: JustValue) {
    let f = justDASFlags(st)
    if f & JustDASFlag.hasError != 0 {
        let s = justNewSuppressedError(h, error: e, suppressed: justDASSlot(st, JustDAS.error))
        justFree(h, e)
        justDASSet(h, st, JustDAS.error, s)
    } else {
        justDASSet(h, st, JustDAS.error, e)
        justDASSetFlags(st, f | JustDASFlag.hasError)
    }
}

/// Settles the promise and clears the slots.
nonisolated private func justDASFinish(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>) {
    let p = justDupped(justDASSlot(st, JustDAS.promise))
    let rejected = justDASFlags(st) & JustDASFlag.hasError != 0
    let e = justDupped(justDASSlot(st, JustDAS.error))
    for i in 0..<JustDAS.count { justDASSet(h, st, i, .undefined) }
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: rejected, value: rejected ? e : .undefined)
    if !rejected { justFree(h, e) }
    justFree(h, p)
}

/// Await(v) (borrowed) in `stage`. PromiseResolve cannot throw for %Promise% except through a `constructor` getter on
/// a promise `v`; that error resumes the machine at once as a rejection.
nonisolated private func justDASAwait(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ v: JustValue, _ stage: UInt32) {
    st.pointee.u32 = stage
    let p = justPromiseResolve(h, v)
    if p.isException {
        guard let e = justTakeCatchableException(h) else { return }
        justDASResume(h, st, e, rejected: true)
        justFree(h, e)
        return
    }
    justPerformPromiseThen(h, p.objPtr, .undefined, .undefined, result: .undefined, cont: justDisposeAsyncCont, contData: .obj(st))
    justFree(h, p)
}

nonisolated let justDisposeAsyncCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let st = JustValue(bits: data).objPtr
    guard justIsPromise(justDASSlot(st, JustDAS.promise)) else { return }
    justDASResume(h, st, JustValue(bits: value), rejected: rejected)
}

/// Continues after an Await (`v` borrowed).
nonisolated private func justDASResume(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ v: JustValue, rejected: Bool) {
    switch st.pointee.u32 {
    case JustDASStage.beforeSync:
        justDASCall(h, st)                  // the sync-dispose resource the Await(undefined) preceded
    case JustDASStage.result:
        if rejected { justDASThrow(h, st, justDupped(v)) }
        justDASRun(h, st)
    default:
        justDASFinish(h, st)
    }
}

/// Calls the method of resource index-1 and moves on (Awaiting an async-dispose result).
nonisolated private func justDASCall(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>) {
    let list = justDASSlot(st, JustDAS.list)
    let i = Int(justDASSlot(st, JustDAS.index).int32) - 1
    justDataSlot(st, JustDAS.index).pointee = .int(Int32(i))
    let t = justDispTriple(list, i)
    if t.method.isUndefined {
        justDASSetFlags(st, justDASFlags(st) | JustDASFlag.needsAwait)
        justDASRun(h, st)
        return
    }
    let r = justCall0(h, t.method, t.value)
    if r.isException {
        guard let e = justTakeCatchableException(h) else { return }
        justDASThrow(h, st, e)
        justDASRun(h, st)
        return
    }
    if t.hint == JustDisposeHint.async {
        justDASSetFlags(st, justDASFlags(st) | JustDASFlag.hasAwaited)
        justDASAwait(h, st, r, JustDASStage.result)
        justFree(h, r)
        return
    }
    justFree(h, r)
    justDASRun(h, st)
}

/// The loop over the remaining resources (last to first), then the final Await(undefined) when needed.
/// Sync steps recurse through justDASCall -> justDASRun: bounded by an explicit loop for the common sync case.
nonisolated private func justDASRun(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>) {
    let list = justDASSlot(st, JustDAS.list)
    while true {
        let i = Int(justDASSlot(st, JustDAS.index).int32)
        let f = justDASFlags(st)
        if i == 0 {
            if f & JustDASFlag.needsAwait != 0 && f & JustDASFlag.hasAwaited == 0 {
                justDASAwait(h, st, .undefined, JustDASStage.final)
            } else {
                justDASFinish(h, st)
            }
            return
        }
        let t = justDispTriple(list, i - 1)
        if t.hint == JustDisposeHint.sync && f & JustDASFlag.needsAwait != 0 && f & JustDASFlag.hasAwaited == 0 {
            justDASSetFlags(st, f & ~JustDASFlag.needsAwait)
            justDASAwait(h, st, .undefined, JustDASStage.beforeSync)
            return
        }
        // Fast path: a sync resource (or an empty async one) needs no Await; stay in this loop.
        if t.method.isUndefined {
            justDataSlot(st, JustDAS.index).pointee = .int(Int32(i - 1))
            justDASSetFlags(st, f | JustDASFlag.needsAwait)
            continue
        }
        if t.hint == JustDisposeHint.sync {
            justDataSlot(st, JustDAS.index).pointee = .int(Int32(i - 1))
            let r = justCall0(h, t.method, t.value)
            if r.isException {
                guard let e = justTakeCatchableException(h) else { return }
                justDASThrow(h, st, e)
            } else {
                justFree(h, r)
            }
            continue
        }
        justDASCall(h, st)
        return
    }
}

/// disposeAsync(): always a promise (a wrong `this` rejects it).
nonisolated let justAsyncDisposableDisposeAsync: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let p = justNewPromiseValue(h)
    let v = JustValue(bits: this)
    guard v.isObj && v.objPtr.pointee.classID == JustClass.asyncDisposableStack.rawValue else {
        _ = justThrow(h, .typeError, JustDisposableText.this("AsyncDisposableStack", "disposeAsync"))
        guard let e = justTakeCatchableException(h) else { justFree(h, p); return JustValue.exception.bits }
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e)
        return p.bits
    }
    let o = v.objPtr
    if o.pointee.u32 != 0 {
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: .undefined)
        return p.bits
    }
    let list = justDispTake(o)
    var d: (JustValue, JustValue, JustValue, JustValue, JustValue) =
        (justDupped(p), list, .int(Int32(justDispCount(list))), .undefined, .int(0))
    let st = withUnsafeBytes(of: &d) {
        justNewNative(h, justDisposeAsyncStateFn, name: JA.emptyString, length: 0,
                      data: $0.baseAddress!.assumingMemoryBound(to: JustValue.self), nData: JustDAS.count)
    }
    justDASRun(h, st.objPtr)
    justFree(h, st)
    return p.bits
}

// MARK: - %IteratorPrototype%[@@dispose], %AsyncIteratorPrototype%[@@asyncDispose]

/// Iterator.prototype[@@dispose](): GetMethod(this, "return"), called when present; undefined.
nonisolated let justIteratorProtoDispose: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    let m = justGetV(h, t, JA.return_)
    if m.isException { return m.bits }
    if m.isUndefinedOrNull { return JustValue.undefined.bits }
    defer { justFree(h, m) }
    if !justIsCallable(h, m) { return justThrow(h, .typeError, justJscNotAFunctionBase(h, m)).bits }
    let r = justCall0(h, m, t)
    if r.isException { return r.bits }
    justFree(h, r)
    return JustValue.undefined.bits
}

/// Settles the result promise (contData) of %AsyncIteratorPrototype%[@@asyncDispose] with undefined / the reason.
nonisolated let justAsyncDisposeUnwrapCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let p = JustValue(bits: data)
    guard justIsPromise(p) else { return }
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: rejected, value: rejected ? justDupped(JustValue(bits: value)) : .undefined)
}

/// %AsyncIteratorPrototype%[@@asyncDispose](): Call(this.return, this) and a promise of undefined.
nonisolated let justAsyncIteratorProtoAsyncDispose: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let p = justNewPromiseValue(h)
    let t = JustValue(bits: this)
    func reject() -> UInt64 {
        guard let e = justTakeCatchableException(h) else { justFree(h, p); return JustValue.exception.bits }
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e)
        return p.bits
    }
    let m = justGetV(h, t, JA.return_)
    if m.isException { return reject() }
    if m.isUndefinedOrNull {
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: .undefined)
        return p.bits
    }
    defer { justFree(h, m) }
    if !justIsCallable(h, m) { _ = justThrow(h, .typeError, justJscNotAFunctionBase(h, m)); return reject() }
    let r = justCall0(h, m, t)                        // no arguments (test262 invokes-return.js; jsc agrees)
    if r.isException { return reject() }
    let w = justPromiseResolve(h, r)
    justFree(h, r)
    if w.isException { return reject() }
    justPerformPromiseThen(h, w.objPtr, .undefined, .undefined, result: .undefined, cont: justAsyncDisposeUnwrapCont, contData: p)
    justFree(h, w)
    return p.bits
}

// MARK: - Families

nonisolated let justDisposableFamilies: [JustFamily] = [
    JustFamily(protoSlot: .suppressedErrorProto, ctorSlot: .suppressedErrorCtor, protoProto: .errorProto, ctorProto: .errorCtor,
               instanceClass: nil, ctor: ("SuppressedError", 3, justSuppressedErrorCtor, [.constructor, .ctorOrFunc]),
               globalName: .name("SuppressedError"), statics: [],
               protoMembers: [.constant(.name("name"), .string("SuppressedError"), attrs: [.w, .c]),
                              .constant(.name("message"), .string(""), attrs: [.w, .c]),
                              .link(.name("constructor"), .suppressedErrorCtor, attrs: [.w, .c])],
               species: false),
    JustFamily(protoSlot: .disposableStackProto, ctorSlot: .disposableStackCtor, protoProto: nil, ctorProto: .functionProto,
               instanceClass: .disposableStack, ctor: ("DisposableStack", 0, justDisposableStackCtorSync, [.constructor]),
               globalName: .name("DisposableStack"), statics: [],
               protoMembers: [.method(.name("adopt"), len: 2, justDisposableAdopt),
                              .method(.name("defer"), len: 1, justDisposableDefer),
                              .method(.name("dispose"), len: 0, justDisposableDispose),
                              .getter(.atom(JA.disposed), justDisposableDisposed),
                              .method(.atom(JA.use), len: 1, justDisposableUse),
                              .method(.atom(JA.move), len: 0, justDisposableMove),
                              .link(.atom(JA.constructor), .disposableStackCtor, attrs: [.w, .c]),
                              .alias(.atom(JA.symDispose), of: .name("dispose")),
                              .tag("DisposableStack")],
               species: false),
    JustFamily(protoSlot: .asyncDisposableStackProto, ctorSlot: .asyncDisposableStackCtor, protoProto: nil, ctorProto: .functionProto,
               instanceClass: .asyncDisposableStack, ctor: ("AsyncDisposableStack", 0, justDisposableStackCtorAsync, [.constructor]),
               globalName: .name("AsyncDisposableStack"), statics: [],
               protoMembers: [.method(.name("adopt"), len: 2, justDisposableAdopt, magic: 1),
                              .method(.name("defer"), len: 1, justDisposableDefer, magic: 1),
                              .method(.name("disposeAsync"), len: 0, justAsyncDisposableDisposeAsync),
                              .getter(.atom(JA.disposed), justDisposableDisposed, magic: 1),
                              .method(.atom(JA.move), len: 0, justDisposableMove, magic: 1),
                              .method(.atom(JA.use), len: 1, justDisposableUse, magic: 1),
                              .link(.atom(JA.constructor), .asyncDisposableStackCtor, attrs: [.w, .c]),
                              .alias(.atom(JA.symAsyncDispose), of: .name("disposeAsync")),
                              .tag("AsyncDisposableStack")],
               species: false),
]
