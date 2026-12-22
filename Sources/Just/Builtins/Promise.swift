// Promise.swift — BLT-28: the Promise family: the constructor, Promise.resolve / reject / withResolvers / try,
// Promise.prototype.then / catch / finally, `get [Symbol.species]`, and queueMicrotask. The promise core (settle,
// resolve, PerformPromiseThen, capabilities) and the jobs are Runtime/Jobs.swift; `await` (VM/Suspend.swift) uses
// PerformPromiseThen with a native continuation. Logic from JeffJS's JeffJSBuiltinPromise (spec algorithms only:
// its "subscribe directly to a pending native promise" shortcut changes the tick count and is not ported).
// Microtask order is jsc's (captured tables, PromiseTests): the spec's, except `finally`'s fast path below.
//
// Capabilities. NewPromiseCapability(%Promise%) is not observable, so for the current realm's %Promise% the derived
// promise is made directly and resolved internally (holder = undefined). Any other constructor goes through the
// spec path: Construct(C, «executor») where the executor (GetCapabilitiesExecutor) is a native with two data slots
// that receive resolve/reject; that executor object is the capability "holder" kept by reactions (contData) and
// jobs (w3) — its data slots are owned, traced by the native-function class.
//
// Rejection tracking (D46): h.rejectionHook(promise, reason, handled: false) when a promise is rejected with no
// handler, (…, handled: true) when a handler is attached to such a promise later (await counts as a handler).
// Texts are jsc's (JustMsg promise* rows, probed); jsc computes `finally`'s species only for a callable onFinally.
// The combinators (all / allSettled / any / race) are BLT-29's natives (Builtins/PromiseCombinators.swift).

import Foundation

/// SpeciesConstructor(promise, %Promise%) with jsc's texts. Owned, or .exception.
nonisolated func justPromiseSpecies(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let c = justGet(h, o, JA.constructor)
    if c.isException { return c }
    if c.isUndefined { return justDupped(justIntrinsic(h, .promiseCtor)) }
    if !c.isObj { justFree(h, c); return justThrow(h, .typeError, .promiseConstructorNotObject) }
    let s = justGet(h, c.objPtr, JA.symSpecies)
    justFree(h, c)
    if s.isException { return s }
    if s.isUndefinedOrNull { return justDupped(justIntrinsic(h, .promiseCtor)) }
    if justIsConstructor(h, s) { return s }
    justFree(h, s)
    return justThrow(h, .typeError, .promiseSpeciesNotConstructor)
}

/// Invoke(v, "then", a, b): owned result or .exception ("|this|.then is not a function").
nonisolated private func justInvokeThen(_ h: JustHeapPtr, _ v: JustValue, _ a: JustValue, _ b: JustValue, argc: Int = 2) -> JustValue {
    let t = justGetV(h, v, JA.then)
    if t.isException { return t }
    defer { justFree(h, t) }
    if !justIsCallable(h, t) { return justThrow(h, .typeError, .promiseThenNotFunction) }
    var args = (a, b)
    return withUnsafeBytes(of: &args) { justCall(h, t, v, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), argc) }
}

// MARK: - Constructor and statics

nonisolated let justPromiseCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrow(h, .typeError, .promiseCtorNoNew).bits }
    let executor = justArg(argv, argc, 0)
    if !justIsCallable(h, executor) { return justThrow(h, .typeError, .promiseExecutorNotFunction).bits }
    // OrdinaryCreateFromConstructor(newTarget, "%Promise.prototype%")
    let nt = JustValue(bits: this)
    var pv = JustValue.undefined
    var proto = justIntrinsicObject(h, .promiseProto)
    if nt.isObj && nt.objPtr != justCallee(callee) {
        pv = justGet(h, nt.objPtr, JA.prototype)
        if pv.isException { return pv.bits }
        if pv.isObj { proto = pv.objPtr }
        else if let r = h.pointee.realms[Int(nt.objPtr.pointee.realm)], r.pointee.intrinsics[Int(JustIntrinsic.promiseProto.rawValue)].isObj {
            proto = r.pointee.intrinsics[Int(JustIntrinsic.promiseProto.rawValue)].objPtr
        }
    }
    let p = justNewPromiseObject(h, proto: proto)
    justFree(h, pv)
    let (res, rej) = justCreateResolvingFunctions(h, p.objPtr)
    defer { justFree(h, res); justFree(h, rej) }
    let r = justCall2(h, executor, .undefined, res, rej)
    if r.isException {
        guard let e = justTakeCatchableException(h) else { justFree(h, p); return JustValue.exception.bits }
        let x = justCall1(h, rej, .undefined, e)
        justFree(h, e)
        if x.isException { justFree(h, p); return x.bits }
    } else {
        justFree(h, r)
    }
    return p.bits
}

nonisolated private let justPromiseResolveFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    if !c.isObj { return justThrow(h, .typeError, .promiseThisNotObject).bits }
    return justPromiseResolveC(h, c, justArg(argv, argc, 0)).bits
}

nonisolated private let justPromiseRejectFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    if !c.isObj { return justThrow(h, .typeError, .promiseThisNotObject).bits }
    let (p, holder) = justPromiseCapability(h, c)
    if p.isException { return p.bits }
    defer { justFree(h, holder) }
    if !justCapabilitySettle(h, p, holder, justArg(argv, argc, 0), reject: true) { justFree(h, p); return JustValue.exception.bits }
    return p.bits
}

/// Promise.withResolvers(): { resolve, reject, promise } (jsc's key order).
nonisolated private let justPromiseWithResolversFn: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let (p, holder) = justPromiseCapability(h, JustValue(bits: this))
    if p.isException { return p.bits }
    var res: JustValue, rej: JustValue
    if holder.isObj {
        res = justDupped(justDataSlot(holder.objPtr, 0).pointee); rej = justDupped(justDataSlot(holder.objPtr, 1).pointee)
        justFree(h, holder)
    } else {
        (res, rej) = justCreateResolvingFunctions(h, p.objPtr)
    }
    let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    _ = justDefineValue(h, o, JA.resolve, res, flags: JP.cwe)
    _ = justDefineValue(h, o, JA.reject, rej, flags: JP.cwe)
    _ = justDefineValue(h, o, JA.promise, p, flags: JP.cwe)
    return JustValue.obj(o).bits
}

/// Promise.try(callback, ...args)
nonisolated private let justPromiseTryFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    if !c.isObj { return justThrow(h, .typeError, .promiseThisNotObject).bits }
    if !justIsConstructor(h, c) { return justThrowNotConstructor(h, c).bits }
    let (p, holder) = justPromiseCapability(h, c)
    if p.isException { return p.bits }
    defer { justFree(h, holder) }
    let n = justArgc(argc)
    let rest = n > 1 ? UnsafePointer(argv.assumingMemoryBound(to: JustValue.self) + 1) : nil
    let r = justCall(h, justArg(argv, argc, 0), .undefined, rest, max(0, n - 1))
    var ok: Bool
    if r.isException {
        guard let e = justTakeCatchableException(h) else { justFree(h, p); return JustValue.exception.bits }
        ok = justCapabilitySettle(h, p, holder, e, reject: true)
        justFree(h, e)
    } else {
        ok = justCapabilitySettle(h, p, holder, r, reject: false)
        justFree(h, r)
    }
    if !ok { justFree(h, p); return JustValue.exception.bits }
    return p.bits
}

// MARK: - Prototype

nonisolated let justPromiseThenFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let pv = JustValue(bits: this)
    if !justIsPromise(pv) { return justThrow(h, .typeError, .promiseThisNotPromise).bits }
    // PERF-PROMISE: a promise with no own properties over this realm's %Promise.prototype%, while that `constructor`
    // and %Promise%[@@species] are the originals (protector): SpeciesConstructor is %Promise% and both Gets are
    // unobservable, so the derived promise is made directly.
    if pv.objPtr.pointee.shape == h.pointee.realm.pointee.promiseShape && justProtectorIntact(h, JustProtector.promiseSpecies) {
        let rp = justNewPromiseValue(h)
        justPerformPromiseThen(h, pv.objPtr, justArg(argv, argc, 0), justArg(argv, argc, 1), result: rp)
        return rp.bits
    }
    let c = justPromiseSpecies(h, pv.objPtr)
    if c.isException { return c.bits }
    let (rp, holder) = justPromiseCapability(h, c)
    justFree(h, c)
    if rp.isException { return rp.bits }
    justPerformPromiseThen(h, pv.objPtr, justArg(argv, argc, 0), justArg(argv, argc, 1), result: rp, contData: holder)
    justFree(h, holder)
    return rp.bits
}

nonisolated private let justPromiseCatchFn: JustNativeFn = { hp, this, argv, argc, _ in
    justInvokeThen(justHeap(hp), JustValue(bits: this), .undefined, justArg(argv, argc, 0)).bits
}

/// thenFinally (magic 0) / catchFinally (magic 1): data 0 = onFinally, 1 = C.
nonisolated private let justFinallyReactionFn: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let r = justCall0(h, justData(callee, 0).pointee, .undefined)
    if r.isException { return r.bits }
    let p = justPromiseResolveC(h, justData(callee, 1).pointee, r)
    justFree(h, r)
    if p.isException { return p.bits }
    let thunk = justNative2(h, justFinallyThunkFn, length: 0, magic: justMagic(callee), justDupped(justArg(argv, argc, 0)), .undefined)
    let out = justInvokeThen(h, p, thunk, .undefined, argc: 1)
    justFree(h, thunk); justFree(h, p)
    return out.bits
}
/// valueThunk (magic 0: return data 0) / thrower (magic 1: throw data 0).
nonisolated private let justFinallyThunkFn: JustNativeFn = { hp, _, _, _, callee in
    let v = justDupped(justData(callee, 0).pointee)
    return justMagic(callee) == 0 ? v.bits : justThrowValue(justHeap(hp), v).bits
}

nonisolated private let justPromiseFinallyFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let pv = JustValue(bits: this)
    if !pv.isObj { return justThrow(h, .typeError, .promiseThisNotObject).bits }
    let onFinally = justArg(argv, argc, 0)
    if !justIsCallable(h, onFinally) { return justInvokeThen(h, pv, onFinally, onFinally).bits }
    let c = justPromiseSpecies(h, pv.objPtr)
    if c.isException { return c.bits }
    let t = justGetV(h, pv, JA.then)
    if t.isException { justFree(h, c); return t.bits }
    if justIsPromise(pv) && c.bits == justIntrinsic(h, .promiseCtor).bits && justIsNativeFn(t, justPromiseThenFn) {
        justFree(h, c); justFree(h, t)
        let d = justNewPromiseValue(h)
        let holder = justNative2(h, justFinallySettleFn, length: 0, justDupped(d), justDupped(onFinally))
        justPerformPromiseThen(h, pv.objPtr, .undefined, .undefined, result: .undefined, cont: justFinallyCont, contData: holder)
        justFree(h, holder)
        return d.bits
    }
    defer { justFree(h, t) }
    if !justIsCallable(h, t) { justFree(h, c); return justThrow(h, .typeError, .promiseThenNotFunction).bits }
    let tf = justNative2(h, justFinallyReactionFn, length: 1, magic: 0, justDupped(onFinally), justDupped(c))
    let cf = justNative2(h, justFinallyReactionFn, length: 1, magic: 1, justDupped(onFinally), c)
    let r = justCall2(h, t, pv, tf, cf)
    justFree(h, tf); justFree(h, cf)
    return r.bits
}

// jsc's fast path for `finally` (measured: C is %Promise% and `this` a promise whose `then` is the intrinsic one):
// one internal reaction on `this` runs onFinally, and its result settles the derived promise D directly
// (jsc's resolveWithoutPromise): a promise with the intrinsic `then` → a reaction on it; another thenable → a
// thenable job handed two settle functions; anything else → D settles at once with the original completion.
// 2 (non-thenable) / 1 (thenable) microtasks fewer than the spec's thenFinally path; the subclass path is the spec's.

/// Settle functions: data 0 = D; magic 0 fulfill D with data 1, 1 reject D with data 1, 2 reject D with the argument.
nonisolated private let justFinallySettleFn: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let d = justData(callee, 0).pointee.objPtr
    let m = justMagic(callee)
    let v = m == 2 ? justArg(argv, argc, 0) : justData(callee, 1).pointee
    justPromiseSettleAndTrigger(h, d, rejected: m != 0, value: justDupped(v))
    return JustValue.undefined.bits
}

/// The internal reaction on `this`: holder data 0 = D, 1 = onFinally; `value` = this's result (borrowed).
nonisolated private let justFinallyCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let holder = JustValue(bits: data).objPtr
    let d = justDataSlot(holder, 0).pointee
    let v = JustValue(bits: value)
    let r = justCall0(h, justDataSlot(holder, 1).pointee, .undefined)
    if r.isException {
        guard let e = justTakeCatchableException(h) else { return }
        justPromiseSettleAndTrigger(h, d.objPtr, rejected: true, value: e)
        return
    }
    defer { justFree(h, r) }
    if r.isObj {
        let t = justGet(h, r.objPtr, JA.then)
        if t.isException {
            guard let e = justTakeCatchableException(h) else { return }
            justPromiseSettleAndTrigger(h, d.objPtr, rejected: true, value: e)
            return
        }
        if justIsCallable(h, t) {
            let f = justNative2(h, justFinallySettleFn, length: 1, magic: rejected ? 1 : 0, justDupped(d), justDupped(v))
            let g = justNative2(h, justFinallySettleFn, length: 1, magic: 2, justDupped(d), .undefined)
            if justIsPromise(r) && justIsNativeFn(t, justPromiseThenFn) {
                justPerformPromiseThen(h, r.objPtr, f, g, result: .undefined)
                justFree(h, f); justFree(h, g); justFree(h, t)
            } else {
                justEnqueue(h, .resolveThenable, flags: 2, realmOf: t, f, justDupped(r), t, g)
            }
            return
        }
        justFree(h, t)
    }
    justPromiseSettleAndTrigger(h, d.objPtr, rejected: rejected, value: justDupped(v))
}

// MARK: - queueMicrotask (HTML; WebKit binding texts, Tools/just-idl/Emitter/webkit_probe)

nonisolated let justQueueMicrotaskFn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    if justArgc(argc) < 1 { return justIDLThrowNotEnoughArgs(h) }
    let f = justArg(argv, argc, 0)
    if !justIsCallable(h, f) { return justIDLThrowMust(h, "Argument 1 ('callback') to Window.queueMicrotask", "a function") }
    justEnqueue(h, .callback, realmOf: f, justDupped(f))
    return JustValue.undefined.bits
}
/// Defines `queueMicrotask` (W E C, length 1) on `target` (the window / worker global; jsc's shell has none).
nonisolated func justInstallQueueMicrotask(_ h: JustHeapPtr, _ target: UnsafeMutablePointer<JustObject>) {
    let a = justAtom(h, "queueMicrotask")
    _ = justDefineValue(h, target, a, justNewBuiltinFunction(h, justQueueMicrotaskFn, name: a, length: 1), flags: JP.cwe)
}

// MARK: - Family

nonisolated let justPromiseFamily = JustFamily(
    protoSlot: .promiseProto, ctorSlot: .promiseCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .promise,
    ctor: (name: "Promise", len: 1, fn: justPromiseCtor, flags: [.constructor]),
    globalName: .name("Promise"),
    statics: [
        .constant(.atom(JA.length), .int(1), attrs: [.c]),        // spelled out: prototype follows withResolvers
        .constant(.atom(JA.name), .string("Promise"), attrs: [.c]),
        .method(.atom(JA.resolve), len: 1, justPromiseResolveFn),
        .method(.atom(JA.reject), len: 1, justPromiseRejectFn),
        .method(.atom(JA.race), len: 1, justPromiseCombinatorFn, magic: JustCombinator.race),   // BLT-29
        .method(.atom(JA.all), len: 1, justPromiseCombinatorFn, magic: JustCombinator.all),   // BLT-29
        .method(.atom(JA.allSettled), len: 1, justPromiseCombinatorFn, magic: JustCombinator.allSettled),   // BLT-29
        .method(.atom(JA.any), len: 1, justPromiseCombinatorFn, magic: JustCombinator.any),   // BLT-29
        .method(.name("withResolvers"), len: 0, justPromiseWithResolversFn),
        .link(.atom(JA.prototype), .promiseProto, attrs: []),
        .method(.atom(JA.try_), len: 1, justPromiseTryFn),
    ],
    protoMembers: [
        .method(.atom(JA.finally), len: 1, justPromiseFinallyFn),
        .method(.atom(JA.then), len: 2, justPromiseThenFn),
        .method(.atom(JA.catch_), len: 1, justPromiseCatchFn),
        .link(.atom(JA.constructor), .promiseCtor, attrs: [.w, .c]),
        .tag("Promise"),
    ],
    species: true)
