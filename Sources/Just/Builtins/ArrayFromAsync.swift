// ArrayFromAsync.swift — MISC-02: Array.fromAsync (ES2026 "Array.fromAsync" proposal, as jsc runs it).
//
// The async closure of the spec is a native state machine over BLT-28's promise core: every Await is
// PromiseResolve(%Promise%, v) + PerformPromiseThen with the native continuation `justFromAsyncCont`, exactly what the
// VM's `await` does, so the microtask order is an async function's (captured against jsc, FromAsyncTests). The state
// is a never-called native function record whose data slots hold it (`JustFAS`).
//
// Order (measured on jsc):
//   * everything rejects the returned promise (never a synchronous throw); the promise is the current realm's;
//   * mapfn checked first ("… second argument, when provided, be a function"; null counts as provided);
//   * GetMethod(items, @@asyncIterator) (null/undefined items: "<v> is not an object"), then @@iterator; a present
//     non-callable method has its own text;
//   * async iterator: call the method, then construct C (no arguments), then read `next` ONCE (the iterator is not
//     checked to be an object: Get(5, "next") is undefined, called later: "undefined is not a function");
//   * sync iterator: call the method, CreateAsyncFromSyncIterator (non-object: "Only objects can be wrapped by
//     async-from-sync wrapper"; reads `next`), then construct C;
//   * array-like: ToObject, LengthOfArrayLike, construct C(len); per index `kValue = await Get(k)`, then (mapping)
//     `await mapfn(kValue, k)`; no iterator to close;
//   * iterator step: Call(next, iterator), Await, not an object → TypeError, `done`, `value`; mapping: Call(mapfn,
//     thisArg, «value, k») and Await, an abrupt completion closes the iterator (AsyncIteratorClose: `return` read and
//     called, its result awaited; the original error wins whatever `return` does); CreateDataPropertyOrThrow failing
//     closes too; done → Set(A, "length", k, true), resolve(A) (a thenable A is followed).

import Foundation

nonisolated enum JustFromAsyncText {
    static let mapFn: StaticString = "Array.fromAsync requires that the second argument, when provided, be a function" // rt.fromAsync.mapFn
    static let asyncMethod: StaticString = "Array.fromAsync requires that the property of the first argument, items[Symbol.asyncIterator], when exists, be a function" // rt.fromAsync.asyncMethod
    static let syncMethod: StaticString = "Array.fromAsync requires that the property of the first argument, items[Symbol.iterator], when exists, be a function" // rt.fromAsync.syncMethod
    static let wrapNonObject: StaticString = "Only objects can be wrapped by async-from-sync wrapper"                // rt.fromAsync.wrapNonObject
}

/// Data slots of the state record.
nonisolated enum JustFAS {
    static let promise = 0, array = 1, iterator = 2, next = 3, mapFn = 4, thisArg = 5, k = 6, len = 7, error = 8
    static let count = 9
}
/// What the pending Await is waiting for (record word u32).
nonisolated enum JustFAStage {
    static let next: UInt32 = 0, mapped: UInt32 = 1, close: UInt32 = 2, kValue: UInt32 = 3, alMapped: UInt32 = 4
}

/// The state record's native body: never called (the record is internal).
nonisolated let justFromAsyncStateFn: JustNativeFn = { _, _, _, _, _ in JustValue.undefined.bits }

@inline(__always) nonisolated private func justFASlot(_ st: UnsafeMutablePointer<JustObject>, _ i: Int) -> JustValue {
    justDataSlot(st, i).pointee
}
@inline(__always) nonisolated private func justFASet(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ i: Int, _ v: JustValue) {
    let old = justDataSlot(st, i).pointee
    justDataSlot(st, i).pointee = v
    justFree(h, old)
}
@inline(__always) nonisolated private func justFAK(_ st: UnsafeMutablePointer<JustObject>, _ i: Int) -> Int64 {
    let v = justDataSlot(st, i).pointee
    return v.isInt ? Int64(v.int32) : Int64(v.dbl)
}

/// Ends the machine: settles the promise and clears every slot (drops the cycle-free references at once).
nonisolated private func justFAFinish(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, rejected: Bool, _ v: JustValue /*consumed*/) {
    let p = justDupped(justFASlot(st, JustFAS.promise))
    for i in 0..<JustFAS.count { justFASet(h, st, i, .undefined) }
    if rejected { justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: v) }
    else { justPromiseResolveWith(h, p.objPtr, v); justFree(h, v) }
    justFree(h, p)
}
/// Rejects with the pending catchable exception (a termination stays pending; the machine stops).
nonisolated private func justFARejectPending(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>) {
    guard let e = justTakeCatchableException(h) else { return }
    justFAFinish(h, st, rejected: true, e)
}

/// Await(v) (borrowed) with the machine in `stage`. PromiseResolve throwing resumes at once with the error.
nonisolated private func justFAAwait(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ v: JustValue, _ stage: UInt32) {
    st.pointee.u32 = stage
    let p = justPromiseResolve(h, v)
    if p.isException {
        guard let e = justTakeCatchableException(h) else { return }
        justFAResume(h, st, e, rejected: true)
        justFree(h, e)
        return
    }
    justPerformPromiseThen(h, p.objPtr, .undefined, .undefined, result: .undefined, cont: justFromAsyncCont, contData: .obj(st))
    justFree(h, p)
}

/// The Await continuation.
nonisolated let justFromAsyncCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let st = JustValue(bits: data).objPtr
    guard justIsPromise(justFASlot(st, JustFAS.promise)) else { return }
    justFAResume(h, st, JustValue(bits: value), rejected: rejected)
}

/// IteratorNext + Await.
nonisolated private func justFAIterStep(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>) {
    let r = justCall0(h, justFASlot(st, JustFAS.next), justFASlot(st, JustFAS.iterator))
    if r.isException { justFARejectPending(h, st); return }
    justFAAwait(h, st, r, JustFAStage.next)
    justFree(h, r)
}

/// The array-like loop: Await(Get(arrayLike, k)), or the end.
nonisolated private func justFAArrayLikeStep(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>) {
    let k = justFAK(st, JustFAS.k), len = justFAK(st, JustFAS.len)
    let a = justFASlot(st, JustFAS.array).objPtr
    if k >= len {
        if !justFASetLength(h, a, len) { justFARejectPending(h, st); return }
        justFAFinish(h, st, rejected: false, justDupped(.obj(a)))
        return
    }
    let v = justArrGet(h, justFASlot(st, JustFAS.iterator).objPtr, k)
    if v.isException { justFARejectPending(h, st); return }
    justFAAwait(h, st, v, JustFAStage.kValue)
    justFree(h, v)
}

/// Set(A, "length", len, true). jsc's fromAsync is a JS builtin (`A.length = k` in strict code), so an Array with a
/// read-only length says "Array length is not writable" (C++ builtins: "Attempted to assign to readonly property.").
nonisolated private func justFASetLength(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<JustObject>, _ len: Int64) -> Bool {
    if justArrIsArrayClass(a) && justElemLengthReadOnly(a) { _ = justThrow(h, .typeError, .arrayLengthNotWritable); return false }
    return justArrSetLength(h, a, len)
}

/// AsyncIteratorClose(iterator, throw `e`) (borrowed): `return` called and awaited; then `e` rejects.
nonisolated private func justFAClose(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ e: JustValue) {
    justFASet(h, st, JustFAS.error, justDupped(e))
    let it = justFASlot(st, JustFAS.iterator)
    let m = justGetMethod(h, it, JA.return_)
    if m.isException || m.isUndefined {
        if m.isException { guard let x = justTakeCatchableException(h) else { return }; justFree(h, x) }
        justFAFinish(h, st, rejected: true, justDupped(e))
        return
    }
    let r = justCall0(h, m, it)
    justFree(h, m)
    if r.isException {
        guard let x = justTakeCatchableException(h) else { return }
        justFree(h, x)
        justFAFinish(h, st, rejected: true, justDupped(e))
        return
    }
    justFAAwait(h, st, r, JustFAStage.close)
    justFree(h, r)
}
/// The pending exception closes the iterator (a termination stays pending).
nonisolated private func justFAClosePending(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>) {
    guard let e = justTakeCatchableException(h) else { return }
    justFAClose(h, st, e)
    justFree(h, e)
}

/// CreateDataPropertyOrThrow(A, k, v) (v borrowed) and k + 1. false = exception pending.
nonisolated private func justFAAppend(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ v: JustValue) -> Bool {
    let k = justFAK(st, JustFAS.k)
    if !justArrDefine(h, justFASlot(st, JustFAS.array).objPtr, k, justDupped(v)) { return false }
    justFASet(h, st, JustFAS.k, justNumberFromInt64(k + 1))
    return true
}

/// One resumption of the machine with the awaited value `v` (borrowed).
nonisolated private func justFAResume(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustObject>, _ v: JustValue, rejected: Bool) {
    let mapping = !justFASlot(st, JustFAS.mapFn).isUndefined
    switch st.pointee.u32 {
    case JustFAStage.next:
        if rejected { justFAFinish(h, st, rejected: true, justDupped(v)); return }
        guard v.isObj else { _ = justThrow(h, .typeError, .iteratorResultNotObject); justFARejectPending(h, st); return }
        let d = justGet(h, v.objPtr, JA.done)
        if d.isException { justFARejectPending(h, st); return }
        let done = justToBoolean(d)
        justFree(h, d)
        if done {
            let a = justFASlot(st, JustFAS.array).objPtr
            if !justFASetLength(h, a, justFAK(st, JustFAS.k)) { justFARejectPending(h, st); return }
            justFAFinish(h, st, rejected: false, justDupped(.obj(a)))
            return
        }
        let value = justGet(h, v.objPtr, JA.value)
        if value.isException { justFARejectPending(h, st); return }
        if mapping {
            let mv = justCall2(h, justFASlot(st, JustFAS.mapFn), justFASlot(st, JustFAS.thisArg), value,
                               justNumberFromInt64(justFAK(st, JustFAS.k)))
            justFree(h, value)
            if mv.isException { justFAClosePending(h, st); return }
            justFAAwait(h, st, mv, JustFAStage.mapped)
            justFree(h, mv)
            return
        }
        let ok = justFAAppend(h, st, value)
        justFree(h, value)
        if !ok { justFAClosePending(h, st); return }
        justFAIterStep(h, st)
    case JustFAStage.mapped:
        if rejected { justFAClose(h, st, v); return }
        if !justFAAppend(h, st, v) { justFAClosePending(h, st); return }
        justFAIterStep(h, st)
    case JustFAStage.close:
        justFAFinish(h, st, rejected: true, justDupped(justFASlot(st, JustFAS.error)))
    case JustFAStage.kValue:
        if rejected { justFAFinish(h, st, rejected: true, justDupped(v)); return }
        if mapping {
            let mv = justCall2(h, justFASlot(st, JustFAS.mapFn), justFASlot(st, JustFAS.thisArg), v,
                               justNumberFromInt64(justFAK(st, JustFAS.k)))
            if mv.isException { justFARejectPending(h, st); return }
            justFAAwait(h, st, mv, JustFAStage.alMapped)
            justFree(h, mv)
            return
        }
        if !justFAAppend(h, st, v) { justFARejectPending(h, st); return }
        justFAArrayLikeStep(h, st)
    default:   // alMapped
        if rejected { justFAFinish(h, st, rejected: true, justDupped(v)); return }
        if !justFAAppend(h, st, v) { justFARejectPending(h, st); return }
        justFAArrayLikeStep(h, st)
    }
}

/// GetMethod with fromAsync's text for a present non-callable method. .undefined = absent, .exception = thrown.
nonisolated private func justFAGetMethod(_ h: JustHeapPtr, _ items: JustValue, _ a: JustAtom, _ text: StaticString) -> JustValue {
    let f = justGetV(h, items, a)
    if f.isException { return f }
    if f.isUndefinedOrNull { return .undefined }
    if !justIsCallable(h, f) { justFree(h, f); return justThrow(h, .typeError, text.description) }
    return f
}

/// Array.fromAsync(asyncItems [, mapfn [, thisArg]]).
nonisolated let justArrayFromAsync: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let c = JustValue(bits: this)
    let items = justArg(argv, argc, 0), mapFn = justArg(argv, argc, 1), thisArg = justArg(argv, argc, 2)
    let promise = justNewPromiseValue(h)
    var data: [JustValue] = Array(repeating: .undefined, count: JustFAS.count)
    data[JustFAS.promise] = justDupped(promise)
    data[JustFAS.mapFn] = justDupped(mapFn)
    data[JustFAS.thisArg] = justDupped(thisArg)
    data[JustFAS.k] = .int(0)
    let stv = data.withUnsafeBufferPointer {
        justNewNative(h, justFromAsyncStateFn, name: JA.emptyString, length: 0, data: $0.baseAddress, nData: JustFAS.count)
    }
    let st = stv.objPtr
    defer { justFree(h, stv) }
    run: do {
        if !mapFn.isUndefined && !justIsCallable(h, mapFn) {
            _ = justThrow(h, .typeError, JustFromAsyncText.mapFn.description)
            break run
        }
        let am = justFAGetMethod(h, items, JA.symAsyncIterator, JustFromAsyncText.asyncMethod)
        if am.isException { break run }
        var sm = JustValue.undefined
        if am.isUndefined {
            sm = justFAGetMethod(h, items, JA.symIterator, JustFromAsyncText.syncMethod)
            if sm.isException { break run }
        }
        if !am.isUndefined {
            let it = justCall0(h, am, items)
            justFree(h, am)
            if it.isException { break run }
            justFASet(h, st, JustFAS.iterator, it)
            let a = justArrConstructOrCreate(h, c, nil)
            if a.isException { break run }
            justFASet(h, st, JustFAS.array, a)
            let nx = justGetV(h, it, JA.next)
            if nx.isException { break run }
            justFASet(h, st, JustFAS.next, nx)
            justFAIterStep(h, st)
            return promise.bits
        }
        if !sm.isUndefined {
            let it = justCall0(h, sm, items)
            justFree(h, sm)
            if it.isException { break run }
            guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, JustFromAsyncText.wrapNonObject.description); break run }
            let snx = justGetV(h, it, JA.next)
            if snx.isException { justFree(h, it); break run }
            // CreateAsyncFromSyncIterator (as VM/SuspendAsyncIter.swift's justGetAsyncIterator makes it).
            let w = justNewIterRecordObject(h, proto: justAsyncFromSyncProtoObject(h), class: .asyncFromSyncIterator,
                                            kind: JustIterHelperKind.asyncFromSync)
            let r = justIterRecord(w.objPtr)
            r.pointee.iterator = it; r.pointee.nextMethod = snx
            justFASet(h, st, JustFAS.iterator, w)
            let wn = justGetV(h, w, JA.next)
            if wn.isException { break run }
            justFASet(h, st, JustFAS.next, wn)
            let a = justArrConstructOrCreate(h, c, nil)
            if a.isException { break run }
            justFASet(h, st, JustFAS.array, a)
            justFAIterStep(h, st)
            return promise.bits
        }
        // Array-like.
        let ov = justToObject(h, items)
        if ov.isException { break run }
        justFASet(h, st, JustFAS.iterator, ov)
        guard let len = justArrLength(h, ov.objPtr) else { break run }
        justFASet(h, st, JustFAS.len, justNumberFromInt64(len))
        let a = justArrConstructOrCreate(h, c, len)
        if a.isException { break run }
        justFASet(h, st, JustFAS.array, a)
        justFAArrayLikeStep(h, st)
        return promise.bits
    }
    guard let e = justTakeCatchableException(h) else {
        for i in 0..<JustFAS.count { justFASet(h, st, i, .undefined) }
        justFree(h, promise)
        return JustValue.exception.bits
    }
    justFAFinish(h, st, rejected: true, e)
    return promise.bits
}
