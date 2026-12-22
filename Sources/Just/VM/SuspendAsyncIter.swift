// SuspendAsyncIter.swift — PARSE-20: async iteration for `for await` and `yield*` in async generators (the iteration
// sub-operations of `asyncOp`, VM/SuspendAsync.swift), GetIterator(obj, async) and CreateAsyncFromSyncIterator with
// %AsyncFromSyncIteratorPrototype% (ES 27.1.4). Every Await between the steps is compiled code (await_ / agAwait), so
// these helpers never suspend: they call, read and check.
//
// for await (x of e):   e; iterStart s; L: iterNext s; AWAIT; iterStep s D; <bind x, body> goto L; D: drop
//   break / return / continue out:  closeCall s K; AWAIT; closeCheck; K:
//   a throw out of the body:        closeQuiet s K; AWAIT (errors ignored); K: rethrow
// yield* e (async generator): see Compiler/EmitSuspend.swift.
//
// Texts are jsc's: a missing @@asyncIterator / @@iterator, or a non-object iterator, is "undefined is not a function"
// (jsc reports the call); a non-object result "Iterator result interface is not an object.".

import Foundation

/// GetIterator(v, async): (iterator, next) owned, or nil with an exception pending.
nonisolated func justGetAsyncIterator(_ h: JustHeapPtr, _ v: JustValue) -> (JustValue, JustValue)? {
    let m = justGetMethod(h, v, JA.symAsyncIterator)
    if m.isException { return nil }
    if m.isUndefined {
        let sm = justGetMethod(h, v, JA.symIterator)
        if sm.isException { return nil }
        if sm.isUndefined { _ = justThrow(h, .typeError, .notAFunction); return nil }
        let it = justCall0(h, sm, v)
        justFree(h, sm)
        if it.isException { return nil }
        guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .notAFunction); return nil }
        let nx = justGetV(h, it, JA.next)
        if nx.isException { justFree(h, it); return nil }
        // CreateAsyncFromSyncIterator: the wrapper and its `next`.
        let w = justNewIterRecordObject(h, proto: justAsyncFromSyncProtoObject(h), class: .asyncFromSyncIterator,
                                        kind: JustIterHelperKind.asyncFromSync)
        let r = justIterRecord(w.objPtr)
        r.pointee.iterator = it; r.pointee.nextMethod = nx
        let wn = justGetV(h, w, JA.next)
        if wn.isException { justFree(h, w); return nil }
        return (w, wn)
    }
    let it = justCall0(h, m, v)
    justFree(h, m)
    if it.isException { return nil }
    guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .notAFunction); return nil }
    let nx = justGetV(h, it, JA.next)
    if nx.isException { justFree(h, it); return nil }
    return (it, nx)
}

/// The iteration sub-operations of `asyncOp` (sub >= iterStart).
nonisolated func justAsyncIterOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                 _ locs: UnsafeMutablePointer<JustValue>,
                                 _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, ip: UnsafePointer<Int32>?) {
    let p = locs + Int(ip[2])
    let target = ip + Int(ip[3])
    switch ip[1] {
    case JustAsyncSub.iterStart:
        guard let (it, nx) = justGetAsyncIterator(h, (sp - 1).pointee) else { return (sp, nil) }
        justFree(h, (sp - 1).pointee)
        justStore(p, it, h); justStore(p + 1, nx, h)
        return (sp - 1, ip + 4)
    case JustAsyncSub.iterNext:
        let r = justCall0(h, (p + 1).pointee, p.pointee)
        if r.isException { return (sp, nil) }
        sp.initialize(to: r)
        return (sp + 1, ip + 4)
    case JustAsyncSub.iterStep:
        let r = (sp - 1).pointee
        guard r.isObj else { _ = justThrow(h, .typeError, .iteratorResultNotObject); return (sp, nil) }
        let d = justGet(h, r.objPtr, JA.done)
        if d.isException { return (sp, nil) }
        let done = justToBoolean(d)
        justFree(h, d)
        if done {
            justFree(h, r)
            (sp - 1).pointee = .undefined
            justStore(p, .undefined, h); justStore(p + 1, .undefined, h)
            return (sp, target)
        }
        let v = justGet(h, r.objPtr, JA.value)
        if v.isException { return (sp, nil) }
        justFree(h, r)
        (sp - 1).pointee = v
        return (sp, ip + 4)
    case JustAsyncSub.closeCall, JustAsyncSub.closeQuiet:
        let quiet = ip[1] == JustAsyncSub.closeQuiet
        let iter = p.pointee
        if iter.isUndefined { return (sp, target) }
        p.pointee = .undefined                                 // taken: a failing close is never retried
        justStore(p + 1, .undefined, h)
        let m = justGetMethod(h, iter, JA.return_)
        var r = JustValue.undefined
        if !m.isException && !m.isUndefined { r = justCall0(h, m, iter); justFree(h, m) }
        justFree(h, iter)
        if m.isException || r.isException {
            if !quiet { return (sp, nil) }
            guard let e = justTakeCatchableException(h) else { return (sp, nil) }
            justFree(h, e)
            return (sp, target)
        }
        if m.isUndefined { return (sp, target) }
        sp.initialize(to: r)
        return (sp + 1, ip + 4)
    case JustAsyncSub.closeCheck:
        let r = (sp - 1).pointee
        guard r.isObj else { _ = justThrow(h, .typeError, .iteratorResultNotObject); return (sp, nil) }
        justFree(h, r)
        return (sp - 1, ip + 4)
    case JustAsyncSub.ysInit:
        guard let (it, nx) = justGetAsyncIterator(h, (sp - 1).pointee) else { return (sp, nil) }
        justFree(h, (sp - 1).pointee)
        (sp - 1).pointee = it
        sp.initialize(to: nx)
        return (sp + 1, ip + 4)
    case JustAsyncSub.ysCall:
        return justYieldStarCall(h, p, sp, ip)
    case JustAsyncSub.ysAfter:
        return justYieldStarAfter(h, p, sp, ip)
    default:
        justUnimplemented("PARSE-20", "asyncOp sub")
    }
}

/// yield* (async), one step: [iter next recv] with the resume mode in locs[a] → [iter next x] and the step code in
/// locs[a]: 0 x = the inner result (next / throw), 1 x = the inner `return` result, 2 x = recv (return, no `return`
/// method: await it, then return), 3 x = the `return` result of the close before the no-`throw` TypeError.
nonisolated private func justYieldStarCall(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>,
                                           _ sp: UnsafeMutablePointer<JustValue>,
                                           _ ip: UnsafePointer<Int32>) -> (sp: UnsafeMutablePointer<JustValue>, ip: UnsafePointer<Int32>?) {
    let iter = (sp - 3).pointee, nx = (sp - 2).pointee, recv = (sp - 1).pointee
    let mode = UInt8(truncatingIfNeeded: p.pointee.int32)
    var r: JustValue
    var code: Int32 = 0
    switch mode {
    case JustResumeMode.next:
        r = justCall1(h, nx, iter, recv)
    case JustResumeMode.throwing:
        let m = justGetMethod(h, iter, JA.throw_)
        if m.isException { return (sp, nil) }
        if m.isUndefined {
            let rm = justGetMethod(h, iter, JA.return_)
            if rm.isException { return (sp, nil) }
            if rm.isUndefined { _ = justThrow(h, .typeError, .yieldStarNoThrow); return (sp, nil) }
            r = justCall0(h, rm, iter)
            justFree(h, rm)
            code = 3
        } else {
            r = justCall1(h, m, iter, recv)
            justFree(h, m)
        }
    default:
        let m = justGetMethod(h, iter, JA.return_)
        if m.isException { return (sp, nil) }
        if m.isUndefined { p.pointee = .int(2); return (sp, ip + 4) }
        r = justCall1(h, m, iter, recv)
        justFree(h, m)
        code = 1
    }
    if r.isException { return (sp, nil) }
    justFree(h, recv)
    (sp - 1).pointee = r
    p.pointee = .int(code)
    return (sp, ip + 4)
}

/// yield* (async), after the await: [iter next awaited] → [iter next v], locs[a] = 0 done (v = the result's value),
/// 1 return completion with v, 2 not done: yield v.
nonisolated private func justYieldStarAfter(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>,
                                            _ sp: UnsafeMutablePointer<JustValue>,
                                            _ ip: UnsafePointer<Int32>) -> (sp: UnsafeMutablePointer<JustValue>, ip: UnsafePointer<Int32>?) {
    let code = p.pointee.int32
    let x = (sp - 1).pointee
    if code == 2 { p.pointee = .int(1); return (sp, ip + 4) }
    guard x.isObj else { _ = justThrow(h, .typeError, .iteratorResultNotObject); return (sp, nil) }
    if code == 3 { _ = justThrow(h, .typeError, .yieldStarNoThrow); return (sp, nil) }
    let d = justGet(h, x.objPtr, JA.done)
    if d.isException { return (sp, nil) }
    let done = justToBoolean(d)
    justFree(h, d)
    let v = justGet(h, x.objPtr, JA.value)
    if v.isException { return (sp, nil) }
    justFree(h, x)
    (sp - 1).pointee = v
    p.pointee = .int(done ? (code == 1 ? 1 : 0) : 2)
    return (sp, ip + 4)
}

// MARK: - %AsyncFromSyncIteratorPrototype% (ES 27.1.4.2)

/// next / return / throw (magic = JustResumeMode) of a CreateAsyncFromSyncIterator wrapper.
nonisolated let justAsyncFromSyncNative: JustNativeFn = { hp, thisBits, argv, argc, callee in
    let h = justHeap(hp)
    let mode = UInt8(truncatingIfNeeded: justMagic(callee))
    let p = justNewPromiseValue(h)
    let this = JustValue(bits: thisBits)
    guard this.isObj, this.objPtr.pointee.classID == JustClass.asyncFromSyncIterator.rawValue else {
        _ = justThrow(h, .typeError, .notAFunction)
        return justAFSReject(h, p)
    }
    let rec = justIterRecord(this.objPtr)
    let iter = rec.pointee.iterator
    let hasArg = justArgc(argc) > 0
    let v = justArg(argv, argc, 0)
    var result: JustValue
    switch mode {
    case JustResumeMode.next:
        result = hasArg ? justCall1(h, rec.pointee.nextMethod, iter, v) : justCall0(h, rec.pointee.nextMethod, iter)
    case JustResumeMode.returning:
        let m = justGetMethod(h, iter, JA.return_)
        if m.isException { return justAFSReject(h, p) }
        if m.isUndefined {
            let r = justIterResult(h, justDupped(v), done: true)
            justPromiseResolveWith(h, p.objPtr, r); justFree(h, r)
            return p.bits
        }
        result = hasArg ? justCall1(h, m, iter, v) : justCall0(h, m, iter)
        justFree(h, m)
    default:
        let m = justGetMethod(h, iter, JA.throw_)
        if m.isException { return justAFSReject(h, p) }
        if m.isUndefined {
            if !justSuspendIteratorClose(h, iter) { return justAFSReject(h, p) }
            _ = justThrow(h, .typeError, .notAFunction)
            return justAFSReject(h, p)
        }
        result = hasArg ? justCall1(h, m, iter, v) : justCall0(h, m, iter)
        justFree(h, m)
    }
    if result.isException { return justAFSReject(h, p) }
    guard result.isObj else { justFree(h, result); _ = justThrow(h, .typeError, .iteratorResultNotObject); return justAFSReject(h, p) }
    justAFSContinuation(h, result, p, iter, closeOnRejection: mode != JustResumeMode.returning)
    justFree(h, result)
    return p.bits
}

/// Rejects `p` with the pending (catchable) exception and returns it; a termination stays pending.
nonisolated private func justAFSReject(_ h: JustHeapPtr, _ p: JustValue) -> UInt64 {
    guard let e = justTakeCatchableException(h) else { justFree(h, p); return JustValue.exception.bits }
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e)
    return p.bits
}

/// Rejects `p` (borrowed) with the pending catchable exception.
nonisolated private func justAFSRejectKeep(_ h: JustHeapPtr, _ p: JustValue) {
    guard let e = justTakeCatchableException(h) else { return }
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e)
}

/// AsyncFromSyncIteratorContinuation(result, promise, syncIterator, closeOnRejection). All borrowed.
nonisolated private func justAFSContinuation(_ h: JustHeapPtr, _ result: JustValue, _ p: JustValue, _ iter: JustValue,
                                             closeOnRejection: Bool) {
    let d = justGet(h, result.objPtr, JA.done)
    if d.isException { justAFSRejectKeep(h, p); return }
    let done = justToBoolean(d)
    justFree(h, d)
    let value = justGet(h, result.objPtr, JA.value)
    if value.isException { justAFSRejectKeep(h, p); return }
    let wrapper = justPromiseResolve(h, value)
    justFree(h, value)
    if wrapper.isException {
        if !done && closeOnRejection, let e = justTakeCatchableException(h) {
            justAFSCloseQuiet(h, iter)
            _ = justThrowValue(h, e)
        }
        justAFSRejectKeep(h, p)
        return
    }
    // The reaction's data: a plain record object (u32 = done | close << 1; value = the promise, return = the iterator).
    let data = justNewObject(h, proto: nil)
    data.pointee.u32 = (done ? 1 : 0) | (closeOnRejection ? 2 : 0)
    justSetOwn(h, data, JA.value, justDupped(p))
    justSetOwn(h, data, JA.return_, justDupped(iter))
    justPerformPromiseThen(h, wrapper.objPtr, .undefined, .undefined, result: .undefined, cont: justAFSUnwrapCont, contData: .obj(data))
    justFree(h, .obj(data))
    justFree(h, wrapper)
}

/// IteratorClose(iter, throw completion): call `return`, ignore what it does.
nonisolated private func justAFSCloseQuiet(_ h: JustHeapPtr, _ iter: JustValue) {
    let m = justGetMethod(h, iter, JA.return_)
    if m.isException { if let e = justTakeCatchableException(h) { justFree(h, e) }; return }
    if m.isUndefined { return }
    let r = justCall0(h, m, iter)
    justFree(h, m)
    if r.isException { if let e = justTakeCatchableException(h) { justFree(h, e) } } else { justFree(h, r) }
}

/// The value wrapper settled: resolve with {value, done}, or (closeOnRejection, not done) close the sync iterator
/// and reject.
nonisolated let justAFSUnwrapCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let d = JustValue(bits: data).objPtr
    let flags = d.pointee.u32
    let p = justGet(h, d, JA.value)
    guard justIsPromise(p) else { justFree(h, p); return }
    let v = JustValue(bits: value)
    if rejected {
        if flags & 1 == 0 && flags & 2 != 0 {
            let it = justGet(h, d, JA.return_)
            if !it.isException { justAFSCloseQuiet(h, it); justFree(h, it) }
        }
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(v))
    } else {
        let r = justIterResult(h, justDupped(v), done: flags & 1 != 0)
        justPromiseResolveWith(h, p.objPtr, r)
        justFree(h, r)
    }
    justFree(h, p)
}

nonisolated func justAsyncFromSyncProtoObject(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
    if let p = justIntrinsicObject(h, .asyncFromSyncIteratorProto) { return p }
    let p = justNewObject(h, proto: justAsyncIteratorProtoObject(h))
    justDefineMembers(h, p, [
        .method(.atom(JA.next), len: 1, justAsyncFromSyncNative, magic: Int16(JustResumeMode.next)),
        .method(.atom(JA.return_), len: 1, justAsyncFromSyncNative, magic: Int16(JustResumeMode.returning)),
        .method(.atom(JA.throw_), len: 1, justAsyncFromSyncNative, magic: Int16(JustResumeMode.throwing)),
    ])
    h.pointee.realm.pointee.intrinsics[Int(JustIntrinsic.asyncFromSyncIteratorProto.rawValue)] = .obj(p)
    return p
}
