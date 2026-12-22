// SuspendAsync.swift — PARSE-20: async generators (ES 27.6) on CORE-20's frame park / resume, plus the one VM op
// (`asyncOp sub a b`, one arm in VM/JustVM.swift) that carries every async-iteration step the compiler emits
// (Compiler/EmitSuspend*.swift): the async-generator prologue / await / yield, for-await steps and AsyncIteratorClose
// (normal and throw completions), and `yield*` in an async generator. The iteration helpers (GetIterator async,
// %AsyncFromSyncIteratorPrototype%, the yield* steps) are in VM/SuspendAsyncIter.swift.
//
// An async generator object (class asyncGenerator): word a = the JustSuspendRecord (park / resume exactly as a sync
// generator), word b = its request queue (`JustAGQueue`: AsyncGeneratorRequest records {completion, promise}).
// The body never runs in place: the prologue (`agStart`) parks at once (suspendedStart), so every run of the body is
// a resumed activation whose callee slot is the generator object. Spec states map onto the record as:
//   suspendedStart / suspendedYield / executing / completed = record.state; awaiting-return = completed +
//   queue.awaitingReturn; a body parked at an `await` stays `executing` (queue.parkedAwait).
// After each run of the body (`justAGAfterRun`): parked at an await or a yield → nothing; returned → complete the head
// request {value, done: true} and drain the queue; threw → reject the head request and drain.

import Foundation

/// `asyncOp` sub-operations (operand words: sub a b; `b` is a jump offset where a sub jumps).
nonisolated enum JustAsyncSub {
    static let agStart: Int32 = 0      // async generator prologue: object + park (suspendedStart); returns the object
    static let agAwait: Int32 = 1      // pop v; Await(v) in an async generator: park until the promise settles
    static let agYield: Int32 = 2      // pop v; AsyncGeneratorYield: settle the head request; next request or park
    static let iterStart: Int32 = 3    // a       pop v; locs[a], locs[a+1] = GetIterator(v, async) and its next
    static let iterNext: Int32 = 4     // a       push Call(locs[a+1], locs[a])
    static let iterStep: Int32 = 5     // a b     pop r (awaited); not an object: TypeError; done: clear, push undefined, goto b; else push r.value
    static let closeCall: Int32 = 6    // a b     AsyncIteratorClose (normal), part 1: no iterator / no return → goto b; else push Call(return)
    static let closeCheck: Int32 = 7   //         pop r (awaited): TypeError unless an object
    static let closeQuiet: Int32 = 8   // a b     AsyncIteratorClose (throw), part 1: as closeCall, every error swallowed (→ goto b)
    static let ysInit: Int32 = 9       //         pop v; push GetIterator(v, async), next   (yield* in an async generator)
    static let ysCall: Int32 = 10      // a       [iter next recv], locs[a] = mode → [iter next x], locs[a] = step code
    static let ysAfter: Int32 = 11     // a       [iter next awaited x] → [iter next v], locs[a] = outcome (0 done, 1 return, 2 yield)
    static let ysMode: Int32 = 12      // a b     locs[a] = the pending resume mode (consumed); goto b
}

// MARK: - The request queue

nonisolated struct JustAGRequest { var value: JustValue; var promise: JustValue; var mode: UInt8 }
nonisolated struct JustAGQueue {
    var items: UnsafeMutablePointer<JustAGRequest>?
    var head: Int32
    var count: Int32
    var cap: Int32
    var awaitingReturn: Bool
    var parkedAwait: Bool
}

@inline(__always) nonisolated func justAGQueueOf(_ g: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustAGQueue> {
    UnsafeMutablePointer<JustAGQueue>(bitPattern: UInt(g.pointee.b)).unsafelyUnwrapped
}

/// AsyncGeneratorEnqueue (value and promise borrowed).
nonisolated private func justAGEnqueue(_ h: JustHeapPtr, _ q: UnsafeMutablePointer<JustAGQueue>, _ mode: UInt8,
                                       _ value: JustValue, _ promise: JustValue) {
    if q.pointee.head + q.pointee.count == q.pointee.cap {
        let n = Int(q.pointee.count), ncap = max(4, n * 2)
        let sz = MemoryLayout<JustAGRequest>.stride
        let p = justAlloc(h, bytes: ncap * sz).bindMemory(to: JustAGRequest.self, capacity: ncap)
        if let old = q.pointee.items {
            if n > 0 { p.update(from: old + Int(q.pointee.head), count: n) }
            justDealloc(h, UnsafeMutableRawPointer(old), bytes: Int(q.pointee.cap) * sz)
        }
        q.pointee.items = p; q.pointee.head = 0; q.pointee.cap = Int32(ncap)
    }
    q.pointee.items.unsafelyUnwrapped[Int(q.pointee.head + q.pointee.count)] =
        JustAGRequest(value: justDupped(value), promise: justDupped(promise), mode: mode)
    q.pointee.count += 1
}

/// AsyncGeneratorCompleteStep: remove the head request and settle its promise (`value` consumed): rejected, or
/// resolved with CreateIterResultObject(value, done).
nonisolated func justAGCompleteStep(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, rejected: Bool,
                                    _ value: JustValue, done: Bool) {
    let q = justAGQueueOf(g)
    guard q.pointee.count > 0, let items = q.pointee.items else { justFree(h, value); return }
    let r = items[Int(q.pointee.head)]
    q.pointee.head += 1; q.pointee.count -= 1
    if q.pointee.count == 0 { q.pointee.head = 0 }
    justFree(h, r.value)
    if rejected {
        justPromiseSettleAndTrigger(h, r.promise.objPtr, rejected: true, value: value)
    } else {
        let res = justIterResult(h, value, done: done)
        justPromiseResolveWith(h, r.promise.objPtr, res)
        justFree(h, res)
    }
    justFree(h, r.promise)
}

/// AsyncGeneratorDrainQueue (the generator is completed): settle the waiting requests; a `return` request awaits its
/// value first (AsyncGeneratorAwaitReturn) and the drain continues from its reaction.
nonisolated func justAGDrain(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>) {
    let q = justAGQueueOf(g)
    while q.pointee.count > 0 {
        let r = q.pointee.items.unsafelyUnwrapped[Int(q.pointee.head)]
        switch r.mode {
        case JustResumeMode.returning:
            q.pointee.awaitingReturn = true
            let pr = justPromiseResolve(h, r.value)
            if pr.isException {
                guard let e = justTakeCatchableException(h) else { return }
                q.pointee.awaitingReturn = false
                justAGCompleteStep(h, g, rejected: true, e, done: true)
                continue
            }
            justPerformPromiseThen(h, pr.objPtr, .undefined, .undefined, result: .undefined, cont: justAGReturnCont, contData: .obj(g))
            justFree(h, pr)
            return
        case JustResumeMode.throwing:
            justAGCompleteStep(h, g, rejected: true, justDupped(r.value), done: true)
        default:
            justAGCompleteStep(h, g, rejected: false, .undefined, done: true)
        }
    }
}

/// AsyncGeneratorAwaitReturn's reactions: complete the `return` request with the settled value, keep draining.
nonisolated let justAGReturnCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let g = JustValue(bits: data).objPtr
    justAGQueueOf(g).pointee.awaitingReturn = false
    justAGCompleteStep(h, g, rejected: rejected, justDupped(JustValue(bits: value)), done: !rejected)
    justAGDrain(h, g)
}

/// After a run of the body returned control (`r` owned, or .exception). false = an uncatchable termination is pending.
@discardableResult
nonisolated func justAGAfterRun(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ r: JustValue) -> Bool {
    let rec = justSuspendRecord(g)
    let q = justAGQueueOf(g)
    if r.isException {
        guard let e = justTakeCatchableException(h) else { rec.pointee.state = JustGenState.completed; return false }
        rec.pointee.state = JustGenState.completed
        justAGCompleteStep(h, g, rejected: true, e, done: true)
        justAGDrain(h, g)
        return true
    }
    if q.pointee.parkedAwait || rec.pointee.state == JustGenState.suspendedYield { justFree(h, r); return true }
    rec.pointee.state = JustGenState.completed                // returned: {value, done: true}
    justAGCompleteStep(h, g, rejected: false, r, done: true)
    justAGDrain(h, g)
    return true
}

/// AsyncGeneratorResume: run the body with a completion (value borrowed).
nonisolated private func justAGResume(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, _ value: JustValue, _ mode: UInt8) -> Bool {
    let r = justSuspendResume(h, g, justSuspendRecord(g), justDupped(value), mode)
    return justAGAfterRun(h, g, r)
}

/// An `await` in the body settled: resume it (normal or throw completion).
nonisolated let justAGAwaitCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let g = JustValue(bits: data).objPtr
    let q = justAGQueueOf(g)
    guard q.pointee.parkedAwait else { return }
    q.pointee.parkedAwait = false
    _ = justAGResume(h, g, JustValue(bits: value), rejected ? JustResumeMode.throwing : JustResumeMode.next)
}

// MARK: - %AsyncGeneratorPrototype%.next / return / throw (ES 27.6.1.2-4)

nonisolated let justAsyncGenResumeNative: JustNativeFn = { hp, thisBits, argv, argc, callee in
    let h = justHeap(hp)
    let mode = UInt8(truncatingIfNeeded: justMagic(callee))
    let p = justNewPromiseValue(h)
    let this = JustValue(bits: thisBits)
    guard this.isObj, this.objPtr.pointee.classID == JustClass.asyncGenerator.rawValue else {
        _ = justThrow(h, .typeError, .notAnAsyncGenerator)
        guard let e = justTakeCatchableException(h) else { justFree(h, p); return JustValue.exception.bits }
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: e)
        return p.bits
    }
    let g = this.objPtr
    let rec = justSuspendRecord(g), q = justAGQueueOf(g)
    let v = justArg(argv, argc, 0)
    var state = rec.pointee.state
    let completed = state == JustGenState.completed && !q.pointee.awaitingReturn
    switch mode {
    case JustResumeMode.next:
        if completed {
            let r = justIterResult(h, .undefined, done: true)
            justPromiseResolveWith(h, p.objPtr, r); justFree(h, r)
            return p.bits
        }
    case JustResumeMode.throwing:
        if state == JustGenState.suspendedStart {
            justSuspendDropParked(h, rec)
            rec.pointee.state = JustGenState.completed
            state = JustGenState.completed
        }
        if state == JustGenState.completed && !q.pointee.awaitingReturn {
            justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(v))
            return p.bits
        }
    default:
        break
    }
    justAGEnqueue(h, q, mode, v, p)
    if mode == JustResumeMode.returning && (state == JustGenState.suspendedStart || completed) {
        if state == JustGenState.suspendedStart { justSuspendDropParked(h, rec); rec.pointee.state = JustGenState.completed }
        justAGDrain(h, g)                                    // the request is the head: AsyncGeneratorAwaitReturn
    } else if (state == JustGenState.suspendedStart || state == JustGenState.suspendedYield) && !q.pointee.parkedAwait {
        if !justAGResume(h, g, v, mode) { justFree(h, p); return JustValue.exception.bits }
    }
    return p.bits
}

// MARK: - Intrinsics (made on first use, as CORE-20's %GeneratorPrototype%; the BLT iterator family supersedes)

/// %AsyncIteratorPrototype% / %AsyncGeneratorPrototype%: BLT-07's families (Builtins/Generator.swift) own them; a realm
/// built without the families installs them on first use there. Their next/return/throw rows are `justAsyncGenResumeNative`.
nonisolated func justAsyncIteratorProtoObject(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
    if let p = justIntrinsicObject(h, .asyncIteratorProto) { return p }
    justInstallFamily(h, justAsyncIteratorProtoFamily, defs: nil)
    return justIntrinsicObject(h, .asyncIteratorProto)!
}
nonisolated func justAsyncGenProtoObject(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> { justAsyncGeneratorProtoObject(h) }

/// justMaterializePrototype's async-generator case: `prototype` = a fresh object inheriting %AsyncGeneratorPrototype%.
nonisolated func justAsyncGenMaterializePrototype(_ h: JustHeapPtr, _ fn: UnsafeMutablePointer<JustObject>) -> Bool {
    guard justFnCode(fn).pointee.info.kind == JustFnKind.asyncGenerator else { return false }
    let proto = justNewObject(h, proto: justAsyncGenProtoObject(h))
    justSetOwn(h, fn, JA.prototype, .obj(proto), flags: UInt8(JP.writable))
    return true
}

// MARK: - Class row

nonisolated let justFinalizeAsyncGen: JustFinalizeFn = { hp, op in
    let h = justHeapOf(hp)
    let o = justObjOf(op)
    justFinalizeSuspend(hp, op)
    guard let q = UnsafeMutablePointer<JustAGQueue>(bitPattern: UInt(o.pointee.b)) else { return }
    if let items = q.pointee.items {
        var i = Int(q.pointee.head)
        while i < Int(q.pointee.head + q.pointee.count) { justFree(h, items[i].value); justFree(h, items[i].promise); i += 1 }
        justDealloc(h, UnsafeMutableRawPointer(items), bytes: Int(q.pointee.cap) * MemoryLayout<JustAGRequest>.stride)
    }
    justDealloc(h, UnsafeMutableRawPointer(q), bytes: MemoryLayout<JustAGQueue>.stride)
}
nonisolated let justTraceAsyncGen: JustTraceFn = { hp, op, visit, ctx in
    justTraceSuspend(hp, op, visit, ctx)
    let o = justObjOf(op)
    guard let q = UnsafeMutablePointer<JustAGQueue>(bitPattern: UInt(o.pointee.b)), let items = q.pointee.items else { return }
    var i = Int(q.pointee.head)
    while i < Int(q.pointee.head + q.pointee.count) {
        justVisitValue(visit, ctx, items[i].value); justVisitValue(visit, ctx, items[i].promise); i += 1
    }
}
/// The asyncGenerator class row (called by justInitBuiltinClasses).
nonisolated func justInitAsyncGenClass(_ t: UnsafeMutablePointer<JustClassInfo>) {
    let p = t + Int(JustClass.asyncGenerator.rawValue)
    p.pointee.flags.formUnion([.hasPayload])
    p.pointee.finalize = justFinalizeAsyncGen
    p.pointee.trace = justTraceAsyncGen
}

// MARK: - The op

/// One `asyncOp` (sub a b). Returns the new sp and the next ip; ip nil = exception (operands still on the stack).
/// A park returns (argv + 1, the ret word) with the activation's result already in argv[0].
nonisolated func justAsyncOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                             _ locs: UnsafeMutablePointer<JustValue>,
                             _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, ip: UnsafePointer<Int32>?) {
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1                 // re-entry (iterator methods, getters, then) runs above us
    let sub = ip[1]
    switch sub {
    case JustAsyncSub.agStart:
        justAGStart(h, fp, sp, ip)
        return (fp.pointee.argv + 1, justSuspendRetWord)
    case JustAsyncSub.agAwait:
        let v = (sp - 1).pointee
        let pr = justPromiseResolve(h, v)
        if pr.isException { return (sp, nil) }
        justFree(h, v)
        let g = fp.pointee.callee.pointee.objPtr
        justPerformPromiseThen(h, pr.objPtr, .undefined, .undefined, result: .undefined, cont: justAGAwaitCont, contData: .obj(g))
        justFree(h, pr)
        justSuspendPark(h, justSuspendRecord(g), fp, sp - 1, resume: ip + 4, at: ip)
        justAGQueueOf(g).pointee.parkedAwait = true
        fp.pointee.argv.pointee = .undefined
        return (fp.pointee.argv + 1, justSuspendRetWord)
    case JustAsyncSub.agYield:
        let g = fp.pointee.callee.pointee.objPtr
        let rec = justSuspendRecord(g), q = justAGQueueOf(g)
        justAGCompleteStep(h, g, rejected: false, (sp - 1).pointee, done: false)
        if q.pointee.count > 0 {                              // continue without suspending: the next request's completion
            let r = q.pointee.items.unsafelyUnwrapped[Int(q.pointee.head)]
            rec.pointee.mode = r.mode
            (sp - 1).pointee = justDupped(r.value)
            return (sp, ip + 4)
        }
        justSuspendPark(h, rec, fp, sp - 1, resume: ip + 4, at: ip)
        rec.pointee.state = JustGenState.suspendedYield
        fp.pointee.argv.pointee = .undefined
        return (fp.pointee.argv + 1, justSuspendRetWord)
    case JustAsyncSub.ysMode:
        let rec = justSuspendRecordOf(fp)
        let p = locs + Int(ip[2])
        justFree(h, p.pointee)
        p.pointee = .int(Int32(rec.pointee.mode))
        rec.pointee.mode = JustResumeMode.next
        return (sp, ip + Int(ip[3]))
    default:
        return justAsyncIterOp(h, fp, ip, locs, sp)
    }
}

/// agStart: the generator object (prototype from the function's `prototype`, else %AsyncGeneratorPrototype%), the
/// frame parked into it (suspendedStart), the object in argv[0].
nonisolated private func justAGStart(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                     _ sp: UnsafeMutablePointer<JustValue>, _ ip: UnsafePointer<Int32>) {
    let fn = fp.pointee.fn.unsafelyUnwrapped
    justMaterializePrototype(h, fn)
    var proto: UnsafeMutablePointer<JustObject>? = nil
    let i = justShapeFind(fn.pointee.shape, JA.prototype)
    if i >= 0, justShapePropFlags(fn.pointee.shape, i) & UInt8(JP.kindMask) == 0 {
        let pv = justSlot(fn, Int(i)).pointee
        if pv.isObj { proto = pv.objPtr }
    }
    justBindSloppyThisIfNeeded(h, fp)                 // FIX-02: the record keeps the boxed `this`
    let rec = justPayloadNew(h, JustSuspendRecord.self)
    rec.pointee.fn = justDupped(.obj(fn))
    rec.pointee.thisV = justDupped(fp.pointee.thisV)
    rec.pointee.code = fp.pointee.code
    rec.pointee.state = JustGenState.suspendedStart
    let q = justAlloc(h, bytes: MemoryLayout<JustAGQueue>.stride).bindMemory(to: JustAGQueue.self, capacity: 1)
    q.initialize(to: JustAGQueue(items: nil, head: 0, count: 0, cap: 0, awaitingReturn: false, parkedAwait: false))
    let g = justNewWithPayload(h, proto: proto ?? justAsyncGenProtoObject(h), class: JustClass.asyncGenerator.rawValue,
                               a: UInt64(UInt(bitPattern: rec)), b: UInt64(UInt(bitPattern: q)))
    justSuspendPark(h, rec, fp, sp, resume: ip + 4, at: ip)
    fp.pointee.argv.pointee = g
}
