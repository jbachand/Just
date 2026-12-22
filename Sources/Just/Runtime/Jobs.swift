// Jobs.swift — JUST_PORT.md §2.11 (Core v2 contract; owner: BLT-28). The microtask ring (D44), its job bodies, and
// the promise core the jobs and `await` run on (ES 27.2: settle + trigger, the resolve function's steps,
// PerformPromiseThen, resolving functions, NewPromiseCapability, PromiseResolve). The Promise family's natives are
// Builtins/Promise.swift.
//
// FIFO ring of 40-byte `JustJob` records (no closures). head/tail are monotonic counters, the slot is
// `counter & (cap - 1)` (cap a power of two); a job's values are owned by the ring until it has run, then freed.
// Kinds (word use):
//   promiseReaction      NewPromiseReactionJob. w0 handler (undefined = empty: pass the argument through), w1 the
//                        argument, w2 the derived promise (or undefined), w3 the capability holder (undefined when
//                        w2 is an intrinsic promise; else the GetCapabilitiesExecutor function whose data slots 0/1
//                        are the capability's resolve/reject, Builtins/Promise.swift). flags bit 0 = reject reaction.
//   resolveThenable      NewPromiseResolveThenableJob. w0 promise, w1 thenable, w2 its `then`; flags bit 1: w0 / w3
//                        are the resolve / reject functions to pass (Promise.prototype.finally's jsc fast path).
//   asyncResume          a native reaction (`await`): w0 contData, w1 the settlement value, w3 the JustReactionFn as
//                        raw bits (a NaN-box double: freeing it is a no-op). flags bit 0 = rejected.
//   callback             queueMicrotask: w0 the callback (called with no arguments, this undefined).
//   finalizationCleanup  w0 the cleanup callback, w1 the held value (one call per cell; BLT-09 enqueues them).
//   host                 w0 a JustHostJobFn as raw bits, w1..w3 values it owns until the ring frees them.
//
// Each job runs in its realm (`realm` byte = the handler's realm, GetFunctionRealm one level). An exception out of
// a job goes to h.errorHook (or is dropped) and does not stop the drain; an uncatchable termination stops the drain
// and stays pending (the ring keeps the jobs not yet run). The outermost drain runs to exhaustion; a nested drain
// (a checkpoint inside a job) runs at most `justMaxJobsPerNestedDrain` jobs (D44).

import Foundation

nonisolated enum JustJobKind: UInt8 { case promiseReaction = 0, resolveThenable, asyncResume, finalizationCleanup, callback, host }
/// 40 bytes, no closures. Values are owned by the job and freed after it runs (or at teardown).
nonisolated struct JustJob {
    var kind: JustJobKind; var flags: UInt8; var realm: UInt8; var rejectionScript: UInt8; var pad2: UInt32
    var w0: JustValue; var w1: JustValue; var w2: JustValue; var w3: JustValue
}
nonisolated struct JustJobRing { var buf: UnsafeMutablePointer<JustJob>?; var head: Int; var tail: Int; var cap: Int; var drainDepth: Int32 }
/// A host job body: (heap, w1, w2, w3) borrowed; the ring frees them after the call.
typealias JustHostJobFn = @convention(c) (UnsafeMutableRawPointer, UInt64, UInt64, UInt64) -> Void
/// D44: the budget of a drain nested inside a running job.
nonisolated let justMaxJobsPerNestedDrain = 1000

/// consumes the job's values
nonisolated func justEnqueueJob(_ h: JustHeapPtr, _ j: JustJob) {
    var r = h.pointee.jobs
    if r.tail - r.head == r.cap {
        let ncap = r.cap == 0 ? 16 : r.cap * 2
        let nb = UnsafeMutablePointer<JustJob>.allocate(capacity: ncap)
        var i = r.head, k = 0
        while i < r.tail { (nb + k).initialize(to: r.buf.unsafelyUnwrapped[i & (r.cap - 1)]); i += 1; k += 1 }
        r.buf?.deallocate()
        r.buf = nb; r.cap = ncap; r.head = 0; r.tail = k
    }
    (r.buf.unsafelyUnwrapped + (r.tail & (r.cap - 1))).initialize(to: j)
    r.tail += 1
    h.pointee.jobs = r
}

/// A job of `kind` in the realm of `fn` (when it is an object) or the current realm. Values consumed.
@inline(__always) nonisolated func justEnqueue(_ h: JustHeapPtr, _ kind: JustJobKind, flags: UInt8 = 0,
                                              rejectionScript: UInt8 = 0, realmOf fn: JustValue,
                                              _ w0: JustValue, _ w1: JustValue = .undefined, _ w2: JustValue = .undefined,
                                              _ w3: JustValue = .undefined) {
    let realm = fn.isObj ? fn.objPtr.pointee.realm : h.pointee.realmIndex
    justEnqueueJob(h, JustJob(kind: kind, flags: flags, realm: realm, rejectionScript: rejectionScript, pad2: 0, w0: w0, w1: w1, w2: w2, w3: w3))
}

/// Enqueues a host job: `fn(heap, w1, w2, w3)` at the next checkpoint (values consumed, freed after the call).
nonisolated func justEnqueueHostJob(_ h: JustHeapPtr, _ fn: JustHostJobFn, _ w1: JustValue = .undefined,
                                    _ w2: JustValue = .undefined, _ w3: JustValue = .undefined) {
    let bits = UInt64(UInt(bitPattern: unsafeBitCast(fn, to: UnsafeRawPointer.self)))
    justEnqueue(h, .host, realmOf: .undefined, JustValue(bits: bits), w1, w2, w3)
}

/// microtask checkpoint; returns jobs run
///
/// BLT-09: when the outermost drain has emptied the ring, the checkpoint ends: ClearKeptObjects (WeakRef targets
/// kept since the last checkpoint may die now), then every FinalizationRegistry queued by a target's death gets its
/// cleanup job (HostEnqueueFinalizationRegistryCleanupJob, Builtins/WeakRef.swift), and the loop goes on until both
/// are quiet. Cleanup callbacks therefore run after the microtasks, like jsc's separate cleanup task, and never inside
/// a free (a death only queues the registry).
nonisolated func justRunJobs(_ h: JustHeapPtr) -> Int {
    defer {
        if let notify = h.pointee.rejectionCheckpoint, h.pointee.jobs.drainDepth == 0,
           h.pointee.vmFP == nil, !h.pointee.exceptionUncatchable, !justHasPendingJobs(h) {
            notify(UnsafeMutableRawPointer(h), h.pointee.rejectionOpaque)
        }
    }
    if !justHasPendingJobs(h) && (h.pointee.jobs.drainDepth != 0 || !justWeakHasCheckpointWork(h)) { return 0 }
    var n = 0
    h.pointee.jobs.drainDepth += 1
    let nested = h.pointee.jobs.drainDepth > 1
    defer { h.pointee.jobs.drainDepth -= 1 }
    let saved = h.pointee.realm
    drain: while true {
        while h.pointee.jobs.head != h.pointee.jobs.tail {
            if nested && n >= justMaxJobsPerNestedDrain { break drain }
            let j = h.pointee.jobs.buf.unsafelyUnwrapped[h.pointee.jobs.head & (h.pointee.jobs.cap - 1)]
            h.pointee.jobs.head += 1
            if j.realm != h.pointee.realmIndex, let r = h.pointee.realms[Int(j.realm)] { justEnterRealm(h, r) }
            justRunJob(h, j)
            justFree(h, j.w0); justFree(h, j.w1); justFree(h, j.w2); justFree(h, j.w3)
            n += 1
            if justHasException(h) {
                guard let e = justTakeCatchableException(h) else { break drain }   // termination: stays pending, drain stops
                if let hook = h.pointee.errorHook { hook(UnsafeMutableRawPointer(h), e.bits, nil) }
                justFree(h, e)
            }
        }
        if nested || !justWeakHasCheckpointWork(h) { break }
        justWeakClearKeptObjects(h)
        justFinRegScheduleCleanups(h)
        if !justHasPendingJobs(h) { break }
    }
    if h.pointee.realm != saved { justEnterRealm(h, saved) }
    return n
}
nonisolated func justHasPendingJobs(_ h: JustHeapPtr) -> Bool { h.pointee.jobs.head != h.pointee.jobs.tail }

/// Teardown: the ring's block (the values of unrun jobs go with the heap's objects).
nonisolated func justJobsDestroy(_ h: JustHeapPtr) {
    h.pointee.jobs.buf?.deallocate()
    h.pointee.jobs.buf = nil; h.pointee.jobs.head = 0; h.pointee.jobs.tail = 0; h.pointee.jobs.cap = 0
}

/// Frees the values of every job not yet run and empties the ring (a host that discards a context's pending
/// microtasks; teardown should call it while the heap is whole, before the weak table goes).
nonisolated func justJobsDiscard(_ h: JustHeapPtr) {
    while h.pointee.jobs.head != h.pointee.jobs.tail {
        let j = h.pointee.jobs.buf.unsafelyUnwrapped[h.pointee.jobs.head & (h.pointee.jobs.cap - 1)]
        h.pointee.jobs.head += 1
        justFree(h, j.w1); justFree(h, j.w2); justFree(h, j.w3)
        if j.kind != .host { justFree(h, j.w0) }
    }
}

// MARK: - Job bodies

/// Runs one job of the ring. The job's values are borrowed (the ring frees them after).
nonisolated func justRunJob(_ h: JustHeapPtr, _ j: JustJob) {
    switch j.kind {
    case .promiseReaction:
        justPromiseReactionJob(h, j)
    case .asyncResume:
        let c = unsafeBitCast(UnsafeRawPointer(bitPattern: UInt(j.w3.bits)).unsafelyUnwrapped, to: JustReactionFn.self)
        c(UnsafeMutableRawPointer(h), j.w1.bits, j.flags & 1 != 0, j.w0.bits)
    case .resolveThenable:
        justPromiseResolveThenableJob(h, j)
    case .callback:
        let r = justCall0(h, j.w0, .undefined)
        if !r.isException { justFree(h, r) }
    case .finalizationCleanup:
        let r = justCall1(h, j.w0, .undefined, j.w1)
        if !r.isException { justFree(h, r) }
    case .host:
        let f = unsafeBitCast(UnsafeRawPointer(bitPattern: UInt(j.w0.bits)).unsafelyUnwrapped, to: JustHostJobFn.self)
        f(UnsafeMutableRawPointer(h), j.w1.bits, j.w2.bits, j.w3.bits)
    }
}

/// NewPromiseReactionJob (ES 27.2.2.1): handler (empty = pass through), then the derived capability.
nonisolated func justPromiseReactionJob(_ h: JustHeapPtr, _ j: JustJob) {
    var isReject = j.flags & 1 != 0
    var res: JustValue
    if j.w0.isUndefined {
        res = justDupped(j.w1)
    } else {
        res = justCall1(h, j.w0, .undefined, j.w1)
        isReject = false                         // a handler's normal completion resolves, even for a reject reaction
        if res.isException {
            guard let e = justTakeCatchableException(h) else { return }
            res = e; isReject = true
        }
    }
    if j.w3.isObj {
        // A capability of another constructor: Call(capability.[[Resolve]] / [[Reject]], undefined, «res»).
        let fn = justDataSlot(j.w3.objPtr, isReject ? 1 : 0).pointee
        let r = justCall1(h, fn, .undefined, res)
        justFree(h, res)
        if !r.isException { justFree(h, r) }
    } else if justIsPromise(j.w2) {
        if isReject {
            var script = JustRejectionScriptStatus.unattributed
            if h.pointee.rejectionCheckpoint != nil {
                script = j.w0.isUndefined ? JustRejectionScriptStatus(rawValue: j.rejectionScript) ?? .unattributed
                                          : justRejectionCallbackStatus(j.w0)
            }
            justPromiseSettleAndTrigger(h, j.w2.objPtr, rejected: true, value: res, script: script)
        } else {
            justPromiseResolveWith(h, j.w2.objPtr, res)
            justFree(h, res)
        }
    } else {
        justFree(h, res)
    }
}

/// NewPromiseResolveThenableJob (ES 27.2.2.2): then.call(thenable, resolve, reject); a throw rejects (unless resolved).
/// flags bit 1: w0 / w3 are ready-made (resolve, reject) functions instead of a promise (`finally`'s fast path).
nonisolated func justPromiseResolveThenableJob(_ h: JustHeapPtr, _ j: JustJob) {
    let (res, rej) = j.flags & 2 != 0 ? (justDupped(j.w0), justDupped(j.w3)) : justCreateResolvingFunctions(h, j.w0.objPtr)
    let r = justCall2(h, j.w2, j.w1, res, rej)
    if r.isException {
        if let e = justTakeCatchableException(h) {
            let x = justCall1(h, rej, .undefined, e)
            if !x.isException { justFree(h, x) }
            justFree(h, e)
        }
    } else {
        justFree(h, r)
    }
    justFree(h, res); justFree(h, rej)
}

// MARK: - Promise core (ES 27.2; the Promise family is Builtins/Promise.swift)

@inline(__always) nonisolated func justIsPromise(_ v: JustValue) -> Bool {
    v.isObj && v.objPtr.pointee.classID == JustClass.promise.rawValue
}
/// A new pending promise (owned) of the current realm.
/// PERF-PROMISE: the realm's root shape for %Promise.prototype% is cached (no rootShapes lookup per promise).
nonisolated func justNewPromiseValue(_ h: JustHeapPtr) -> JustValue {
    let realm = h.pointee.realm
    if let s = realm.pointee.promiseShape { return .obj(justNewPromiseOnShape(h, s)) }
    let v = justNewPromiseObject(h, proto: justIntrinsicObject(h, .promiseProto) ?? justIntrinsicObject(h, .objectProto))
    if justIntrinsicObject(h, .promiseProto) != nil { realm.pointee.promiseShape = v.objPtr.pointee.shape }
    return v
}

/// NewPromiseReactionJob for one reaction (consumed: the handler of the other kind is freed) with argument `arg`
/// (borrowed).
@inline(__always) nonisolated private func justEnqueueReaction(_ h: JustHeapPtr, _ r: JustReaction, _ arg: JustValue, rejected: Bool,
                                                               rejectionScript: UInt8 = 0) {
    let flags: UInt8 = rejected ? 1 : 0
    if let c = r.cont {
        justFree(h, r.onFulfilled); justFree(h, r.onRejected); justFree(h, r.resultPromise)
        let fnBits = UInt64(UInt(bitPattern: unsafeBitCast(c, to: UnsafeRawPointer.self)))   // not a cell: free is a no-op
        justEnqueue(h, .asyncResume, flags: flags, realmOf: .undefined, r.contData, justDupped(arg), .undefined, JustValue(bits: fnBits))
    } else {
        let handler = rejected ? r.onRejected : r.onFulfilled
        justFree(h, rejected ? r.onFulfilled : r.onRejected)
        justEnqueue(h, .promiseReaction, flags: flags, rejectionScript: rejectionScript, realmOf: handler,
                    handler, justDupped(arg), r.resultPromise, r.contData)
    }
}

/// FulfillPromise / RejectPromise + TriggerPromiseReactions. `value` consumed.
nonisolated func justPromiseSettleAndTrigger(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>, rejected: Bool,
                                              value: JustValue, script: JustRejectionScriptStatus = .unattributed) {
    let rec = justPromiseRecord(p)
    guard justPromiseSettle(h, rec, rejected: rejected, result: value) else { return }
    let res = rec.pointee.result
    if rejected, h.pointee.rejectionCheckpoint != nil {
        // A reaction may settle after its handler's frames have unwound.
        let active = justPromiseRejectionScriptStatus(h)
        let provenance = script == .muted || active == .unattributed ? script : active
        rec.pointee.rejectionScript = provenance.rawValue
    }
    if rejected, !rec.pointee.isHandled, let hook = h.pointee.rejectionHook {
        hook(UnsafeMutableRawPointer(h), JustValue.obj(p).bits, res.bits, false, h.pointee.rejectionOpaque)
    }
    let (first, rest) = justPromiseTakeReactions(rec)
    if let f = first { justEnqueueReaction(h, f, res, rejected: rejected, rejectionScript: rec.pointee.rejectionScript) }
    var n = rest
    while let c = n {
        n = c.pointee.next
        justEnqueueReaction(h, c.pointee.r, res, rejected: rejected, rejectionScript: rec.pointee.rejectionScript)
        justReactionNodeDelete(h, c)
    }
}

/// The promise resolve function's steps (ES 27.2.1.3.2 without the alreadyResolved guard): self → TypeError,
/// non-object → fulfill, `then` getter throws → reject, callable `then` → NewPromiseResolveThenableJob.
nonisolated func justPromiseResolveWith(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>, _ resolution: JustValue) {
    if resolution.isObj && resolution.objPtr == p {
        _ = justThrow(h, .typeError, .promiseSelfResolve)
        justPromiseSettleAndTrigger(h, p, rejected: true, value: justTakeException(h))
        return
    }
    guard resolution.isObj else { justPromiseSettleAndTrigger(h, p, rejected: false, value: justDupped(resolution)); return }
    let then = justGet(h, resolution.objPtr, JA.then)
    if then.isException {
        guard let e = justTakeCatchableException(h) else { return }
        justPromiseSettleAndTrigger(h, p, rejected: true, value: e)
        return
    }
    guard justIsCallable(h, then) else {
        justFree(h, then)
        justPromiseSettleAndTrigger(h, p, rejected: false, value: justDupped(resolution))
        return
    }
    justEnqueue(h, .resolveThenable, realmOf: then, justDupped(.obj(p)), justDupped(resolution), then)
}

/// PerformPromiseThen (ES 27.2.5.4.1). All values borrowed; a non-callable handler is "empty". `result` = the derived
/// promise (or undefined); `contData` = the native continuation's data when `cont` is set, else the capability
/// holder of a non-intrinsic derived promise (or undefined).
nonisolated func justPerformPromiseThen(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>, _ onFulfilled: JustValue,
                                        _ onRejected: JustValue, result: JustValue, cont: JustReactionFn? = nil,
                                        contData: JustValue = .undefined) {
    let rec = justPromiseRecord(p)
    @inline(__always) func handler(_ v: JustValue) -> JustValue {
        guard v.isObj else { return .undefined }
        return v.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue || justIsCallable(h, v) ? justDupped(v) : .undefined
    }
    let f = handler(onFulfilled), r = handler(onRejected)
    let reaction = JustReaction(onFulfilled: f, onRejected: r, resultPromise: justDupped(result), contData: justDupped(contData), cont: cont)
    switch rec.pointee.state {
    case JustPromiseState.pending:
        justPromiseAddReaction(h, rec, reaction)
    case JustPromiseState.fulfilled:
        justEnqueueReaction(h, reaction, rec.pointee.result, rejected: false)
    default:
        if !rec.pointee.isHandled, let hook = h.pointee.rejectionHook {
            hook(UnsafeMutableRawPointer(h), JustValue.obj(p).bits, rec.pointee.result.bits, true, h.pointee.rejectionOpaque)
        }
        justEnqueueReaction(h, reaction, rec.pointee.result, rejected: true, rejectionScript: rec.pointee.rejectionScript)
    }
    rec.pointee.isHandled = true
}

/// The resolving functions' native (magic 0 resolve, 1 reject): data 0 = the promise, 1 = the shared
/// alreadyResolved flag (a plain object whose word `u32` is the flag).
nonisolated let justPromiseResolvingFn: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let flag = justData(callee, 1).pointee.objPtr
    if flag.pointee.u32 != 0 { return JustValue.undefined.bits }
    flag.pointee.u32 = 1
    let p = justData(callee, 0).pointee.objPtr
    let v = justArg(argv, argc, 0)
    if justMagic(callee) == 0 { justPromiseResolveWith(h, p, v) }
    else { justPromiseSettleAndTrigger(h, p, rejected: true, value: justDupped(v)) }
    return JustValue.undefined.bits
}

/// A native with two data slots (consumed), name "".
nonisolated func justNative2(_ h: JustHeapPtr, _ fn: JustNativeFn, length: Int, magic: Int16 = 0,
                                     _ d0: JustValue, _ d1: JustValue) -> JustValue {
    var d: (JustValue, JustValue) = (d0, d1)
    let f = withUnsafePointer(to: &d) {
        $0.withMemoryRebound(to: JustValue.self, capacity: 2) {
            justNewNative(h, fn, name: JA.emptyString, length: length, magic: magic, data: $0, nData: 2)
        }
    }
    f.objPtr.pointee.flags |= JustObjFlags.lazyNameLength      // `length` / `name` ("") on first observation (D29)
    return f
}

/// CreateResolvingFunctions(promise): (resolve, reject), owned.
nonisolated func justCreateResolvingFunctions(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustObject>) -> (JustValue, JustValue) {
    let flag = justNewObject(h, proto: nil)          // alreadyResolved: word u32
    flag.pointee.u32 = 0
    let res = justNative2(h, justPromiseResolvingFn, length: 1, magic: 0, justDupped(.obj(p)), .obj(flag))
    let rej = justNative2(h, justPromiseResolvingFn, length: 1, magic: 1, justDupped(.obj(p)), justDupped(.obj(flag)))
    return (res, rej)
}

// MARK: Capabilities

/// GetCapabilitiesExecutor: stores resolve / reject in its data slots 0 / 1 (each at most once).
nonisolated let justCapabilityExecutorFn: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    if !justData(callee, 0).pointee.isUndefined { return justThrow(h, .typeError, .promiseResolveAlreadySet).bits }
    if !justData(callee, 1).pointee.isUndefined { return justThrow(h, .typeError, .promiseRejectAlreadySet).bits }
    justData(callee, 0).pointee = justDupped(justArg(argv, argc, 0))
    justData(callee, 1).pointee = justDupped(justArg(argv, argc, 1))
    return JustValue.undefined.bits
}

/// NewPromiseCapability(C) (ES 27.2.1.5): (promise, holder), both owned; holder undefined for the current realm's
/// %Promise% (resolve internally), else the executor holding resolve/reject. (.exception, .undefined) on failure.
nonisolated func justPromiseCapability(_ h: JustHeapPtr, _ c: JustValue) -> (JustValue, JustValue) {
    if c.bits == justIntrinsic(h, .promiseCtor).bits { return (justNewPromiseValue(h), .undefined) }
    if !justIsConstructor(h, c) { return (justThrow(h, .typeError, .promiseArgNotConstructor), .undefined) }
    var ex = justNative2(h, justCapabilityExecutorFn, length: 2, .undefined, .undefined)
    let p = withUnsafePointer(to: &ex) { justConstruct(h, c, newTarget: c, $0, 1) }
    if p.isException { justFree(h, ex); return (p, .undefined) }
    var msg: JustMsg? = nil
    if !justIsCallable(h, justDataSlot(ex.objPtr, 0).pointee) { msg = .promiseNoResolveFunction }
    else if !justIsCallable(h, justDataSlot(ex.objPtr, 1).pointee) { msg = .promiseNoRejectFunction }
    if let m = msg { justFree(h, p); justFree(h, ex); return (justThrow(h, .typeError, m), .undefined) }
    return (p, ex)
}

/// Resolves (or rejects) a capability from `justPromiseCapability` with `v` (borrowed). false = exception.
nonisolated func justCapabilitySettle(_ h: JustHeapPtr, _ p: JustValue, _ holder: JustValue, _ v: JustValue, reject: Bool) -> Bool {
    if holder.isObj {
        let r = justCall1(h, justDataSlot(holder.objPtr, reject ? 1 : 0).pointee, .undefined, v)
        if r.isException { return false }
        justFree(h, r)
    } else if reject {
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(v))
    } else {
        justPromiseResolveWith(h, p.objPtr, v)
    }
    return true
}

/// PromiseResolve(C, x) (ES 27.2.4.7.1): x itself when it is a promise whose `constructor` is C, else a new promise
/// of C resolved with x. Owned, or .exception.
nonisolated func justPromiseResolveC(_ h: JustHeapPtr, _ c: JustValue, _ x: JustValue) -> JustValue {
    if justIsPromise(x) {
        // PERF-PROMISE: no own properties over this realm's %Promise.prototype% with the original `constructor`
        // (protector): the Get answers %Promise%, unobservably.
        if x.objPtr.pointee.shape == h.pointee.realm.pointee.promiseShape && justProtectorIntact(h, JustProtector.promiseSpecies) {
            return justDupped(x)
        }
        let xc = justGet(h, x.objPtr, JA.constructor)
        if xc.isException { return xc }
        // jsc also returns x when its constructor is the realm's %Promise%, whatever C is (probed:
        // Promise.resolve.call(function(){}, Promise.resolve(1)) === that promise, the function never called)
        let same = xc.bits == c.bits || xc.bits == justIntrinsic(h, .promiseCtor).bits
        justFree(h, xc)
        if same { return justDupped(x) }
    }
    let (p, holder) = justPromiseCapability(h, c)
    if p.isException { return p }
    defer { justFree(h, holder) }
    if !justCapabilitySettle(h, p, holder, x, reject: false) { justFree(h, p); return .exception }
    return p
}
/// PromiseResolve(%Promise%, x) of the current realm (await).
nonisolated func justPromiseResolve(_ h: JustHeapPtr, _ x: JustValue) -> JustValue {
    justPromiseResolveC(h, justIntrinsic(h, .promiseCtor), x)
}

