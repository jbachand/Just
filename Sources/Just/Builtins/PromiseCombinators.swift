// PromiseCombinators.swift — BLT-29: Promise.all / allSettled / any / race (ES 27.2.4.1–27.2.4.5). One native per
// family row (magic = JustCombinator), the element functions, and the shared PerformPromiseX loop. The promise core
// (capabilities, PerformPromiseThen, PromiseResolve) is Runtime/Jobs.swift; iteration is CORE-19's two-slot record
// (`justColGetIterator` / `justForOfStep` / `justIteratorCloseOnThrow`). Logic from JeffJS's JeffJSBuiltinPromise,
// corrected to the spec where jsc follows it (measured): GetPromiseResolve once before GetIterator, Invoke(`then`)
// on every element, IteratorClose when C.resolve or `then` throws (not when the iterator itself throws).
//
// Order (jsc, captured in PromiseCombinatorTests): Construct(C) → Get(C, "resolve") → @@iterator → per element
// next → C.resolve(x) → Get(then) → then(onFulfilled, onRejected). Texts: a non-object `this` throws "|this| is not
// an object" synchronously; everything after NewPromiseCapability rejects (IfAbruptRejectPromise): non-callable
// C.resolve "Promise resolve is not a function", non-iterable "Type error" (jsc's generic, like the collections),
// non-callable `then` "then is not a function".
//
// Capability. The combinators need real resolve / reject functions (`then` may be user code that sees them), so the
// current realm's %Promise% gets CreateResolvingFunctions; another C gets the executor's pair. When C is %Promise%
// and an element's `then` is the intrinsic one, its steps are inlined (species read exactly as `then` does) and the
// derived promise is skipped when the species is %Promise% (it is unobservable: the handlers cannot throw).
//
// State. The values list is a fresh Array that only the element functions see until the count reaches zero (then
// every element function is spent, so the Array itself is the CreateArrayFromList result). Element functions are
// natives with data slots: 0 = the values / errors array, 1 = the remaining-elements counter (a proto-less plain
// object, word u32 — like the resolving functions' alreadyResolved flag), 2 = the capability function called at
// zero (resolve; any: reject), 3 = .int(index) (all / any: cleared to undefined when called = [[AlreadyCalled]]),
// 4 = allSettled's [[AlreadyCalled]] shared by the fulfilled / rejected pair (plain object, u32).
// Promise.any's AggregateError: own `cause` (undefined) then `errors` (W C), no own message — jsc's shape.

import Foundation

nonisolated enum JustCombinator {
    static let all: Int16 = 0, allSettled: Int16 = 1, any: Int16 = 2, race: Int16 = 3
}

/// A capability with callable resolve / reject (all owned).
nonisolated private struct JustCombinatorCap {
    var promise: JustValue; var resolve: JustValue; var reject: JustValue; var intrinsic: Bool
}

nonisolated private func justCombinatorCap(_ h: JustHeapPtr, _ c: JustValue) -> JustCombinatorCap? {
    let (p, holder) = justPromiseCapability(h, c)
    if p.isException { return nil }
    if holder.isObj {
        let r = justDupped(justDataSlot(holder.objPtr, 0).pointee), j = justDupped(justDataSlot(holder.objPtr, 1).pointee)
        justFree(h, holder)
        return JustCombinatorCap(promise: p, resolve: r, reject: j, intrinsic: false)
    }
    let (r, j) = justCreateResolvingFunctions(h, p.objPtr)
    return JustCombinatorCap(promise: p, resolve: r, reject: j, intrinsic: true)
}

/// IfAbruptRejectPromise with the pending exception; then the capability's promise (consumes `cap`). An
/// uncatchable exception, or a throwing reject, comes back as .exception.
nonisolated private func justCombinatorFinish(_ h: JustHeapPtr, _ cap: JustCombinatorCap, abrupt: Bool) -> JustValue {
    defer { justFree(h, cap.resolve); justFree(h, cap.reject) }
    if !abrupt { return cap.promise }
    guard let e = justTakeCatchableException(h) else { justFree(h, cap.promise); return .exception }
    let r = justCall1(h, cap.reject, .undefined, e)
    justFree(h, e)
    if r.isException { justFree(h, cap.promise); return .exception }
    justFree(h, r)
    return cap.promise
}

/// Promise.any's rejection: an AggregateError with own `cause` (undefined) and `errors` (consumed), jsc's key order.
nonisolated private func justCombinatorAggregate(_ h: JustHeapPtr, _ errors: JustValue) -> JustValue {
    let e = justNewError(h, .aggregateError, message: .undefined)
    justInstallErrorCause(h, e, cause: .undefined)
    justSetOwn(h, e.objPtr, JA.errors, errors, flags: UInt8(JP.wc))
    justErrorAttachStack(h, e.objPtr)
    return e
}

/// A native with `n` data slots (consumed), name "", length 1.
nonisolated private func justCombinatorElement(_ h: JustHeapPtr, magic: Int16, _ d0: JustValue, _ d1: JustValue,
                                               _ d2: JustValue, _ d3: JustValue, _ d4: JustValue = .undefined) -> JustValue {
    var d: (JustValue, JustValue, JustValue, JustValue, JustValue) = (d0, d1, d2, d3, d4)
    let n = d4.isUndefined ? 4 : 5
    let f = withUnsafePointer(to: &d) {
        $0.withMemoryRebound(to: JustValue.self, capacity: 5) {
            justNewNative(h, justCombinatorElementFn, name: JA.emptyString, length: 1, magic: magic, data: $0, nData: n)
        }
    }
    f.objPtr.pointee.flags |= JustObjFlags.lazyNameLength
    return f
}

/// Element-function magics.
nonisolated private enum JustElementKind {
    static let allResolve: Int16 = 0, settledFulfilled: Int16 = 1, settledRejected: Int16 = 2, anyReject: Int16 = 3
}

/// Promise.all Resolve Element, Promise.allSettled Resolve / Reject Element, Promise.any Reject Element.
nonisolated private let justCombinatorElementFn: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    let settled = m == JustElementKind.settledFulfilled || m == JustElementKind.settledRejected
    let idx = justData(callee, 3).pointee
    if settled {
        let flag = justData(callee, 4).pointee.objPtr
        if flag.pointee.u32 != 0 { return JustValue.undefined.bits }
        flag.pointee.u32 = 1
    } else {
        if !idx.isInt { return JustValue.undefined.bits }
        justData(callee, 3).pointee = .undefined
    }
    let x = justArg(argv, argc, 0)
    var v: JustValue
    if settled {
        let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
        let ful = m == JustElementKind.settledFulfilled
        justSetOwn(h, o, JA.status, justAtomToValue(h, ful ? JA.fulfilled : JA.rejected))
        justSetOwn(h, o, ful ? JA.value : JA.reason, justDupped(x))
        v = .obj(o)
    } else {
        v = justDupped(x)
    }
    let arr = justData(callee, 0).pointee.objPtr
    let i = UInt32(bitPattern: idx.int32)
    if !justElemFastSet(h, arr, i, v) { justSetIndex(h, arr, i, v) }          // never taken: the array is private
    let state = justData(callee, 1).pointee.objPtr
    state.pointee.u32 &-= 1
    if state.pointee.u32 != 0 { return JustValue.undefined.bits }
    var arg = justDupped(.obj(arr))
    if m == JustElementKind.anyReject { arg = justCombinatorAggregate(h, arg) }
    let r = justCall1(h, justData(callee, 2).pointee, .undefined, arg)
    justFree(h, arg)
    return r.bits
}

/// Invoke(np, "then", f, j). `then` = the intrinsic one on a promise: its steps inline (one species read), with no
/// derived promise when both C and the species are the current realm's %Promise%. false = exception.
nonisolated private func justCombinatorThen(_ h: JustHeapPtr, _ np: JustValue, _ f: JustValue, _ j: JustValue,
                                            intrinsicC: Bool) -> Bool {
    let t = justGetV(h, np, JA.then)
    if t.isException { return false }
    defer { justFree(h, t) }
    if justIsPromise(np) && justIsNativeFn(t, justPromiseThenFn) {
        let s = justPromiseSpecies(h, np.objPtr)
        if s.isException { return false }
        if intrinsicC && s.bits == justIntrinsic(h, .promiseCtor).bits {
            justFree(h, s)
            justPerformPromiseThen(h, np.objPtr, f, j, result: .undefined)
            return true
        }
        let (rp, holder) = justPromiseCapability(h, s)
        justFree(h, s)
        if rp.isException { return false }
        justPerformPromiseThen(h, np.objPtr, f, j, result: rp, contData: holder)
        justFree(h, rp); justFree(h, holder)
        return true
    }
    if !justIsCallable(h, t) { _ = justThrow(h, .typeError, .promiseCombinatorThenNotFunction); return false }
    let r = justCall2(h, t, np, f, j)
    if r.isException { return false }
    justFree(h, r)
    return true
}

/// PerformPromiseAll / AllSettled / Any / Race over the open record `p`. false = an exception is pending (the record
/// already closed by IteratorClose, or dropped when the iterator itself threw).
nonisolated private func justPerformCombinator(_ h: JustHeapPtr, _ kind: Int16, _ c: JustValue, _ cap: JustCombinatorCap,
                                               _ promiseResolve: JustValue, _ p: UnsafeMutablePointer<JustValue>) -> Bool {
    let race = kind == JustCombinator.race
    let values: JustValue = race ? .undefined : justNewArray(h, capacity: 0)
    var state: UnsafeMutablePointer<JustObject>? = nil
    if !race { state = justNewObject(h, proto: nil); state.unsafelyUnwrapped.pointee.u32 = 1 }
    defer { justFree(h, values); if let s = state { justFree(h, .obj(s)) } }
    var index: Int32 = 0
    var v = JustValue.undefined
    while true {
        let r = justForOfStep(h, p, &v)
        if r < 0 { justColDropRecord(h, p); return false }
        if r == 0 {
            guard let s = state else { return true }
            s.pointee.u32 &-= 1
            if s.pointee.u32 != 0 { return true }
            var arg = justDupped(values)
            if kind == JustCombinator.any { arg = justCombinatorAggregate(h, arg) }
            let x = justCall1(h, kind == JustCombinator.any ? cap.reject : cap.resolve, .undefined, arg)
            justFree(h, arg)
            if x.isException { return false }
            justFree(h, x)
            return true
        }
        if !race { _ = justArrayPush(h, values.objPtr, .undefined) }
        let np = justCall1(h, promiseResolve, c, v)
        justFree(h, v)
        if np.isException { justIteratorCloseOnThrow(h, p); return false }
        var f: JustValue, j: JustValue
        switch kind {
        case JustCombinator.all:
            f = justCombinatorElement(h, magic: JustElementKind.allResolve, justDupped(values), justDupped(.obj(state!)),
                                      justDupped(cap.resolve), .int(index))
            j = justDupped(cap.reject)
        case JustCombinator.allSettled:
            let flag = justNewObject(h, proto: nil)
            flag.pointee.u32 = 0
            f = justCombinatorElement(h, magic: JustElementKind.settledFulfilled, justDupped(values), justDupped(.obj(state!)),
                                      justDupped(cap.resolve), .int(index), justDupped(.obj(flag)))
            j = justCombinatorElement(h, magic: JustElementKind.settledRejected, justDupped(values), justDupped(.obj(state!)),
                                      justDupped(cap.resolve), .int(index), .obj(flag))
        case JustCombinator.any:
            f = justDupped(cap.resolve)
            j = justCombinatorElement(h, magic: JustElementKind.anyReject, justDupped(values), justDupped(.obj(state!)),
                                      justDupped(cap.reject), .int(index))
        default:
            f = justDupped(cap.resolve); j = justDupped(cap.reject)
        }
        if let s = state { s.pointee.u32 &+= 1 }
        let ok = justCombinatorThen(h, np, f, j, intrinsicC: cap.intrinsic)
        justFree(h, np); justFree(h, f); justFree(h, j)
        if !ok { justIteratorCloseOnThrow(h, p); return false }
        index &+= 1
    }
}

/// Promise.all / allSettled / any / race (magic = JustCombinator).
nonisolated let justPromiseCombinatorFn: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    if !c.isObj { return justThrow(h, .typeError, .promiseThisNotObject).bits }
    guard let cap = justCombinatorCap(h, c) else { return JustValue.exception.bits }
    // GetPromiseResolve(C)
    let pr = justGet(h, c.objPtr, JA.resolve)
    if pr.isException { return justCombinatorFinish(h, cap, abrupt: true).bits }
    defer { justFree(h, pr) }
    if !justIsCallable(h, pr) {
        _ = justThrow(h, .typeError, .promiseResolveNotFunction)
        return justCombinatorFinish(h, cap, abrupt: true).bits
    }
    let kind = justMagic(callee)
    let ok = justColWithRecord(h) { p -> Bool in
        guard justColGetIterator(h, justArg(argv, argc, 0), p) else { return false }
        return justPerformCombinator(h, kind, c, cap, pr, p)
    }
    return justCombinatorFinish(h, cap, abrupt: !ok).bits
}
