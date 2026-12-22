// Suspend.swift — CORE-20: generators and async functions on frame park / resume.
//
// Logic ported from JeffJS's tier (`Just/JustTier.swift` §3g `justTierPark` / `justTierUnpark`, docs/JUST.md 3g) and
// the interpreter's generator resume preamble; none of its data structures. A suspension (initialYield, yield,
// yield*, await) PARKS the running frame:
//
//   * the frame's live slots `[argv, sp)` — arguments, locals (incl. the compiler's ct/cv finally locals and
//     register-form temps) and the operands live at the suspension point — are MOVED (memcpy, no dup) into the
//     record's buffer, which is reused by later suspensions. Nothing else of the frame is kept: code, fn and `this`
//     are three words in the record; the frame itself (and its stackSize headroom) is gone.
//   * the frame's open var refs are re-pointed into the buffer and the list moves to the record;
//   * the activation then leaves exactly as `ret` does (the VM arm points ip at `justSuspendRetWord`, a one-word
//     `ret`, with the result in argv[0]): an in-place call returns the generator object / the async function's
//     promise to its caller, a resumed run returns to the native that resumed it.
//
// RESUME (gen.next/throw/return, an await's promise job) moves the slots back above the running stack (h.vmSP),
// re-points the refs, pushes the received value and re-enters the loop at the saved word through
// `justResumeActivation` (VM/JustVM.swift) as a new activation group whose base frame's callee slot holds the
// generator / async state object (borrowed; that is how the suspension ops find their record). The ordinary call
// path is untouched: generator and async functions are called like any function (their prologue op parks).
//
// The resume completion is applied by the op after every yield/await (`resumeGen`): next → the received value;
// throw → thrown at that word, so the frame's own try regions (VM/Exceptions.swift) catch it and finally runs;
// return → the compiler's return path from that point (drops the operands, `returnTop` through every finally).
//
// A parked frame that is never resumed is released by the record's finalize: refs detached, owned slots freed
// (borrowed operands, CORE-15's marks at the suspension word, are not).
//
// `await` uses the promise core of Builtins/Promise.swift (BLT-28: PromiseResolve, PerformPromiseThen with a native
// continuation) and Runtime/Jobs.swift's ring.

import Foundation

// MARK: - The record

nonisolated enum JustGenState { static let suspendedStart: UInt8 = 0, suspendedYield: UInt8 = 1, executing: UInt8 = 2, completed: UInt8 = 3 }
nonisolated enum JustResumeMode { static let next: UInt8 = 0, throwing: UInt8 = 1, returning: UInt8 = 2 }

/// Payload (word `a`) of a generator object and of an async function's state object.
nonisolated struct JustSuspendRecord {
    var code: UnsafeMutablePointer<JustCode>?
    var fn: JustValue                              // owned
    var thisV: JustValue                           // owned
    var openRefs: UnsafeMutablePointer<JustVarRef>?   // var refs over buffer slots while parked
    var buf: UnsafeMutablePointer<JustValue>?      // the parked slots [args][locals][operands]
    var cap: Int32
    var count: Int32                               // parked values (0 while running / done)
    var nArgs: Int32
    var resumeWord: Int32                          // where the loop continues
    var parkWord: Int32                            // the suspending op (its borrow mask applies to parked operands)
    var state: UInt8                               // JustGenState
    var mode: UInt8                                // JustResumeMode of the pending resume
    var rawYield: Bool                             // yield*: the value handed out is the inner result object itself
}

@inline(__always) nonisolated func justSuspendRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustSuspendRecord> {
    justPayload(o, JustSuspendRecord.self)
}
/// The record of a resumed frame (its callee slot holds the generator / async state object).
@inline(__always) nonisolated func justSuspendRecordOf(_ fp: UnsafeMutablePointer<JustFrame>) -> UnsafeMutablePointer<JustSuspendRecord> {
    justSuspendRecord(fp.pointee.callee.pointee.objPtr)
}

/// One `ret` word: a parked activation leaves through it (result in argv[0]).
nonisolated(unsafe) let justSuspendRetWord: UnsafePointer<Int32> = {
    let p = UnsafeMutablePointer<Int32>.allocate(capacity: 2)
    p[0] = Int32(JOp.ret.rawValue); p[1] = Int32(JOp.nop.rawValue)
    return UnsafePointer(p)
}()

nonisolated private func justNewSuspendRecord(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>) -> UnsafeMutablePointer<JustSuspendRecord> {
    justBindSloppyThisIfNeeded(h, fp)                 // FIX-02: the record keeps the boxed `this`
    let rec = justPayloadNew(h, JustSuspendRecord.self)
    rec.pointee.fn = justDupped(.obj(fp.pointee.fn.unsafelyUnwrapped))
    rec.pointee.thisV = justDupped(fp.pointee.thisV)
    rec.pointee.code = fp.pointee.code
    return rec
}

// MARK: - Park / unpark (justTierPark / justTierUnpark, as logic)

/// Moves the frame's slots [argv, sp) into the record and its open var refs with them. `resume` is the word the
/// loop continues at, `at` the suspending op's word. The caller then leaves the activation through the ret word.
@inline(never) nonisolated func justSuspendPark(_ h: JustHeapPtr, _ rec: UnsafeMutablePointer<JustSuspendRecord>,
                                                _ fp: UnsafeMutablePointer<JustFrame>, _ sp: UnsafeMutablePointer<JustValue>,
                                                resume: UnsafePointer<Int32>, at: UnsafePointer<Int32>) {
    let argv = fp.pointee.argv
    let n = sp - argv
    if Int(rec.pointee.cap) < n {
        if let b = rec.pointee.buf { justDealloc(h, UnsafeMutableRawPointer(b), bytes: Int(rec.pointee.cap) * 8) }
        let nc = max(n, 4)
        rec.pointee.buf = justAlloc(h, bytes: nc * 8).bindMemory(to: JustValue.self, capacity: nc)
        rec.pointee.cap = Int32(nc)
    }
    if n > 0 {
        let buf = rec.pointee.buf.unsafelyUnwrapped
        memcpy(buf, argv, n * 8)                         // moved: the stack copies are dead now
        var r = fp.pointee.openRefs
        while let rr = r { rr.pointee.pvalue = buf + (rr.pointee.pvalue - argv); r = rr.pointee.nextOpen }
    }
    rec.pointee.openRefs = fp.pointee.openRefs
    fp.pointee.openRefs = nil
    let ops = UnsafePointer(fp.pointee.code.pointee.ops)
    rec.pointee.code = fp.pointee.code
    rec.pointee.count = Int32(n)
    rec.pointee.nArgs = fp.pointee.nArgs
    rec.pointee.resumeWord = Int32(resume - ops)
    rec.pointee.parkWord = Int32(at - ops)
}

/// Releases a parked frame that will never run again (QuickJS async_func_free): refs detached (they keep their
/// value), owned slots freed, borrowed operands left alone.
nonisolated func justSuspendDropParked(_ h: JustHeapPtr, _ rec: UnsafeMutablePointer<JustSuspendRecord>) {
    var r = rec.pointee.openRefs
    rec.pointee.openRefs = nil
    while let rr = r { r = rr.pointee.nextOpen; justDetach(h, rr) }
    let n = Int(rec.pointee.count)
    rec.pointee.count = 0
    guard n > 0, let buf = rec.pointee.buf, let code = rec.pointee.code else { return }
    let opBase = Int(rec.pointee.nArgs) + Int(code.pointee.varCount)
    let mask = justBorrowMask(code.pointee.eh, rec.pointee.parkWord)
    var i = 0
    while i < n {
        let d = i - opBase
        if d < 0 || d >= justBorrowMaskDepth || mask & (1 << UInt32(d)) == 0 { justFree(h, buf[i]) }
        i += 1
    }
}

/// Resume: the parked slots move back onto the VM stack above the running code, the refs follow, `received`
/// (owned) is pushed (not for a generator's first run), and the loop continues at the saved word. Returns what the
/// activation returned (owned; the yielded value when it parked again) or `.exception`.
@inline(never) nonisolated func justSuspendResume(_ h: JustHeapPtr, _ obj: UnsafeMutablePointer<JustObject>,
                                                  _ rec: UnsafeMutablePointer<JustSuspendRecord>, _ received: JustValue,
                                                  _ mode: UInt8) -> JustValue {
    let code = rec.pointee.code.unsafelyUnwrapped
    let base = h.pointee.vmSP ?? h.pointee.stack
    let n = Int(rec.pointee.count)
    let need: Int = 3 + n + Int(code.pointee.stackSize) + 4               // split for older type checkers (CI)
    let stackEnd: UnsafeMutablePointer<JustValue> = h.pointee.stack + h.pointee.stackCap
    let frameTop: UnsafeMutablePointer<JustFrame> = h.pointee.vmFP ?? h.pointee.frames
    let frameEnd: UnsafeMutablePointer<JustFrame> = h.pointee.frames + h.pointee.frameCap
    guard base + need < stackEnd, frameTop < frameEnd, !justNativeStackExhausted(h) else {   // FIX-DEEPNEST
        justFree(h, received)
        return justThrow(h, .rangeError, .stackOverflow)
    }
    base.initialize(to: .obj(obj))                       // borrowed: the caller holds the object
    (base + 1).initialize(to: rec.pointee.thisV)         // borrowed from the record
    let argv = base + 2
    let buf = rec.pointee.buf
    if n > 0 {
        memcpy(argv, buf.unsafelyUnwrapped, n * 8)
        var r = rec.pointee.openRefs
        while let rr = r { rr.pointee.pvalue = argv + (rr.pointee.pvalue - buf.unsafelyUnwrapped); r = rr.pointee.nextOpen }
    }
    var sp = argv + n
    if rec.pointee.state == JustGenState.suspendedStart { justFree(h, received) } else { sp.initialize(to: received); sp += 1 }
    let refs = rec.pointee.openRefs
    rec.pointee.openRefs = nil
    rec.pointee.count = 0
    rec.pointee.state = JustGenState.executing
    rec.pointee.mode = mode
    return justResumeActivation(h, code, fn: rec.pointee.fn.objPtr, this: rec.pointee.thisV, callee: base, argv: argv,
                                locs: argv + Int(rec.pointee.nArgs), sp: sp, nArgs: rec.pointee.nArgs,
                                ip: UnsafePointer(code.pointee.ops) + Int(rec.pointee.resumeWord), openRefs: refs)
}

// MARK: - The suspension ops (called from their VM arms)

/// initialYield: the generator object (prototype from the function's `prototype`, else %GeneratorPrototype%),
/// the frame parked into it (suspendedStart), the object in argv[0] for the ret word.
@inline(never) nonisolated func justSuspendInitialYield(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                                        _ sp: UnsafeMutablePointer<JustValue>, _ ip: UnsafePointer<Int32>) {
    let fn = fp.pointee.fn.unsafelyUnwrapped
    justMaterializePrototype(h, fn)
    var proto: UnsafeMutablePointer<JustObject>? = nil
    let i = justShapeFind(fn.pointee.shape, JA.prototype)
    if i >= 0, justShapePropFlags(fn.pointee.shape, i) & UInt8(JP.kindMask) == 0 {
        let pv = justSlot(fn, Int(i)).pointee
        if pv.isObj { proto = pv.objPtr }
    }
    let rec = justNewSuspendRecord(h, fp)
    rec.pointee.state = JustGenState.suspendedStart
    let g = justNewWithPayload(h, proto: proto ?? justGeneratorProtoObject(h), class: JustClass.generator.rawValue,
                               a: UInt64(UInt(bitPattern: rec)), b: 0)
    justSuspendPark(h, rec, fp, sp, resume: ip + 1, at: ip)
    fp.pointee.argv.pointee = g
}

/// yield: `v` (owned, popped) is handed out; resume at the next word (resumeGen).
@inline(never) nonisolated func justSuspendYield(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                                 _ sp: UnsafeMutablePointer<JustValue>, _ ip: UnsafePointer<Int32>, _ v: JustValue) {
    let rec = justSuspendRecordOf(fp)
    justSuspendPark(h, rec, fp, sp, resume: ip + 1, at: ip)
    rec.pointee.state = JustGenState.suspendedYield
    fp.pointee.argv.pointee = v
}

/// resumeGen: the pending completion's mode (consumed: the next resume starts from `next`).
@inline(__always) nonisolated func justSuspendTakeMode(_ fp: UnsafeMutablePointer<JustFrame>) -> UInt8 {
    let rec = justSuspendRecordOf(fp)
    let m = rec.pointee.mode
    rec.pointee.mode = JustResumeMode.next
    return m
}

/// IteratorClose(iter, normal completion). false = exception pending.
nonisolated func justSuspendIteratorClose(_ h: JustHeapPtr, _ iter: JustValue) -> Bool {
    let m = justGetMethod(h, iter, JA.return_)
    if m.isException { return false }
    if m.isUndefined { return true }
    let r = justCall0(h, m, iter)
    justFree(h, m)
    if r.isException { return false }
    let ok = r.isObj
    justFree(h, r)
    if !ok { _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
    return true
}

/// yieldStarInit: [v] → [iterator, next] (GetIterator(v, sync)). false = exception (operand still on the stack).
@inline(never) nonisolated func justSuspendGetIterator(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>) -> Bool {
    let v = (sp - 1).pointee
    let m = justGetV(h, v, JA.symIterator)
    if m.isException { return false }
    guard justIsCallable(h, m) else {   // PARSE-24: "undefined is not a function (near '...yield* 5...')"
        _ = justThrowAppended(h, .typeError, justJscNotAFunctionBase(h, m), JustAppender.iteratorNext, m)
        justFree(h, m); return false
    }
    let it = justCall0(h, m, v)
    justFree(h, m)
    if it.isException { return false }
    let nx = justGetV(h, it, JA.next)
    if nx.isException { justFree(h, it); return false }
    // PARSE-24: the first step calls `next` at once (nothing observable between): "5 is not a function (near '...yield* o...')".
    guard justIsCallable(h, nx) else {
        _ = justThrowAppended(h, .typeError, justJscNotAFunctionBase(h, nx), JustAppender.iteratorNext, nx)
        justFree(h, nx); justFree(h, it); return false
    }
    justFree(h, v)
    (sp - 1).pointee = it
    sp.pointee = nx
    return true
}

/// yieldStar: one step of yield* over [iter, next, received] with the pending resume mode (ES 15.5.5 YieldExpression:
/// `yield* AssignmentExpression`, sync generators). Returns 0 done (value replaces the three operands), 1 done with a
/// return completion (value likewise; the compiler's return path follows), 2 parked (the inner result handed out
/// as is), -1 exception (operands still on the stack).
@inline(never) nonisolated func justSuspendYieldStar(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                                     _ sp: UnsafeMutablePointer<JustValue>, _ ip: UnsafePointer<Int32>) -> Int32 {
    let rec = justSuspendRecordOf(fp)
    let mode = rec.pointee.mode
    rec.pointee.mode = JustResumeMode.next
    let iter = (sp - 3).pointee, nx = (sp - 2).pointee, recv = (sp - 1).pointee
    var r: JustValue
    switch mode {
    case JustResumeMode.next:
        r = justCall1(h, nx, iter, recv)
    case JustResumeMode.throwing:
        let m = justGetMethod(h, iter, JA.throw_)
        if m.isException { return -1 }
        if m.isUndefined {
            // No `throw`: close the iterator, then a TypeError (the close's own error wins).
            if !justSuspendIteratorClose(h, iter) { return -1 }
            _ = justThrow(h, .typeError, .yieldStarNoThrow)
            return -1
        }
        r = justCall1(h, m, iter, recv)
        justFree(h, m)
    default:
        let m = justGetMethod(h, iter, JA.return_)
        if m.isException { return -1 }
        if m.isUndefined {
            justFree(h, iter); justFree(h, nx)
            (sp - 3).pointee = recv
            return 1
        }
        r = justCall1(h, m, iter, recv)
        justFree(h, m)
    }
    if r.isException { return -1 }
    guard r.isObj else { justFree(h, r); _ = justThrow(h, .typeError, .iteratorResultNotObject); return -1 }
    let d = justGet(h, r.objPtr, JA.done)
    if d.isException { justFree(h, r); return -1 }
    let done = justToBoolean(d)
    justFree(h, d)
    if done {
        let val = justGet(h, r.objPtr, JA.value)
        justFree(h, r)
        if val.isException { return -1 }
        justFree(h, iter); justFree(h, nx); justFree(h, recv)
        (sp - 3).pointee = val
        return mode == JustResumeMode.returning ? 1 : 0
    }
    justFree(h, recv)
    justSuspendPark(h, rec, fp, sp - 1, resume: ip, at: ip)   // resumed at this op again with the next received value
    rec.pointee.state = JustGenState.suspendedYield
    rec.pointee.rawYield = true
    fp.pointee.argv.pointee = r
    return 2
}

/// await (ES 27.7.5.3 Await): PromiseResolve(%Promise%, v), PerformPromiseThen with a native continuation that
/// resumes this activation, park. In the first (in-place) run the state object is made here and the caller gets the
/// result promise (locs[ip[1]]); in a resumed run the job that resumed it gets undefined. false = exception
/// (v still on the stack).
@inline(never) nonisolated func justSuspendAwait(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                                 _ sp: UnsafeMutablePointer<JustValue>, _ ip: UnsafePointer<Int32>) -> Bool {
    let v = (sp - 1).pointee
    let pr = justPromiseResolve(h, v)
    if pr.isException { return false }
    justFree(h, v)
    let cv = fp.pointee.callee.pointee
    let resumed = cv.isObj && cv.objPtr.pointee.classID == JustClass.asyncFunctionState.rawValue
    let so: UnsafeMutablePointer<JustObject>
    var result = JustValue.undefined
    if resumed {
        so = cv.objPtr
    } else {
        let rec = justNewSuspendRecord(h, fp)
        so = justNewWithPayload(h, proto: nil, class: JustClass.asyncFunctionState.rawValue, a: UInt64(UInt(bitPattern: rec)), b: 0).objPtr
        result = justDupped(fp.pointee.locs[Int(ip[1])])
    }
    let rec = justSuspendRecord(so)
    justPerformPromiseThen(h, pr.objPtr, .undefined, .undefined, result: .undefined, cont: justAsyncResumeCont, contData: .obj(so))
    justFree(h, pr)
    justSuspendPark(h, rec, fp, sp - 1, resume: ip + 2, at: ip)
    rec.pointee.state = JustGenState.suspendedYield
    if !resumed { justFree(h, .obj(so)) }    // the promise's reactions hold it now
    fp.pointee.argv.pointee = result
    return true
}

/// The await continuation (a promise reaction job): resume with the settlement value, normal or throw completion.
nonisolated let justAsyncResumeCont: JustReactionFn = { hp, value, rejected, data in
    let h = justHeapOf(hp)
    let so = JustValue(bits: data).objPtr
    let rec = justSuspendRecord(so)
    guard rec.pointee.state == JustGenState.suspendedYield else { return }
    let r = justSuspendResume(h, so, rec, justDupped(JustValue(bits: value)),
                              rejected ? JustResumeMode.throwing : JustResumeMode.next)
    if rec.pointee.state == JustGenState.executing { rec.pointee.state = JustGenState.completed }
    if !r.isException { justFree(h, r) }   // the promise; an exception (termination) stays pending for the drain
}

/// asyncResolve / asyncReject: [v promise] → [promise].
@inline(never) nonisolated func justSuspendSettle(_ h: JustHeapPtr, _ sp: UnsafeMutablePointer<JustValue>, reject: Bool) {
    let p = (sp - 1).pointee, v = (sp - 2).pointee
    if reject { justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: v) }
    else { justPromiseResolveWith(h, p.objPtr, v); justFree(h, v) }
    (sp - 2).pointee = p
}

// MARK: - Generator objects: next / return / throw (ES 27.5.3, GeneratorResume / GeneratorResumeAbrupt)

nonisolated func justIterResult(_ h: JustHeapPtr, _ value: JustValue /*consumed*/, done: Bool) -> JustValue {
    let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    justSetOwn(h, o, JA.value, value)
    justSetOwn(h, o, JA.done, .bool(done))
    return .obj(o)
}

/// justMaterializePrototype's generator case: `prototype` = a fresh object inheriting %GeneratorPrototype% (async
/// generators: %AsyncGeneratorPrototype%; no
/// `constructor`), writable, not enumerable, not configurable. true = handled.
nonisolated func justSuspendMaterializePrototype(_ h: JustHeapPtr, _ fn: UnsafeMutablePointer<JustObject>) -> Bool {
    if justAsyncGenMaterializePrototype(h, fn) { return true }   // PARSE-20 (VM/SuspendAsync.swift)
    let kind = justFnCode(fn).pointee.info.kind
    guard kind == JustFnKind.generator || kind == JustFnKind.asyncGenerator else { return false }
    let parent = kind == JustFnKind.generator ? justGeneratorProtoObject(h) : justAsyncGeneratorProtoObject(h)   // BLT-07
    let proto = justNewObject(h, proto: parent)
    justSetOwn(h, fn, JA.prototype, .obj(proto), flags: UInt8(JP.writable))
    return true
}

// MARK: - Class rows

nonisolated let justFinalizeSuspend: JustFinalizeFn = { hp, op in
    let h = justHeapOf(hp)
    let o = justObjOf(op)
    guard o.pointee.a != 0 else { return }
    let rec = justSuspendRecord(o)
    justSuspendDropParked(h, rec)
    justFree(h, rec.pointee.fn); justFree(h, rec.pointee.thisV)
    if let b = rec.pointee.buf { justDealloc(h, UnsafeMutableRawPointer(b), bytes: Int(rec.pointee.cap) * 8) }
    justPayloadDelete(h, rec)
}
nonisolated let justTraceSuspend: JustTraceFn = { _, op, visit, ctx in
    let o = justObjOf(op)
    guard o.pointee.a != 0 else { return }
    let rec = justSuspendRecord(o)
    justVisitValue(visit, ctx, rec.pointee.fn)
    justVisitValue(visit, ctx, rec.pointee.thisV)
    let n = Int(rec.pointee.count)
    guard n > 0, let buf = rec.pointee.buf, let code = rec.pointee.code else { return }
    let opBase = Int(rec.pointee.nArgs) + Int(code.pointee.varCount)
    let mask = justBorrowMask(code.pointee.eh, rec.pointee.parkWord)
    for i in 0..<n {
        let d = i - opBase
        if d < 0 || d >= justBorrowMaskDepth || mask & (1 << UInt32(d)) == 0 { justVisitValue(visit, ctx, buf[i]) }
    }
}
/// Rows for generator / asyncFunctionState (called by justInitBuiltinClasses).
nonisolated func justInitSuspendClasses(_ t: UnsafeMutablePointer<JustClassInfo>) {
    for c in [JustClass.generator, .asyncFunctionState] {
        let p = t + Int(c.rawValue)
        p.pointee.flags.formUnion([.hasPayload])
        p.pointee.finalize = justFinalizeSuspend
        p.pointee.trace = justTraceSuspend
    }
}
