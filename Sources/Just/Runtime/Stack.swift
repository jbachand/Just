// Stack.swift — CORE-09: stack capture, the lazy JSC-format `Error.stack`, Error.captureStackTrace (D36, D38).
//
// CAPTURE is cheap: one malloc'd record of (code, word, name atom) per frame, no strings, hung off the error's `a`
// word (JustObject per-class table: `.error a = captured frames`). Two capture points:
//   * a THROW: `justStackOnThrow`, called by the VM's throw path (VM/Exceptions.swift justUnwind) before any frame is
//     unwound, for an Error object (class .error) not captured yet (a == 0). The throwing frame and word are exact
//     (the op's first word); outer frames are suspended at a call (`resumeIP - 1`). An error raised by a native at a
//     call op gets that native's `name@[native code]` line first (found in the call's operands, still on the stack).
//   * CONSTRUCTION: `justErrorCaptureStack(h, err)` (BLT-04's Error constructors, AggregateError, ...): the frames
//     below the native that is running (h.vmFP, published by the VM before every native call; the calling frame's
//     resumeIP is set AT the call op by the native call arm). The constructor itself is not listed (JSC).
// Native activations sit between frames: a frame with JustCallFlags.base above frame 0 was entered from a native
// (justCall / justRun / generator resume); the native is found in its caller's call operands (JSC hides a resumed
// generator's `next` and the job that resumes an async function). Strict-mode tail calls (`return f()` outside any
// try / for-of region, not in a generator / async / constructor) have no frame of their own, as in JSC.
//
// MATERIALIZATION is lazy: the capture adds own `line`, `column`, `sourceURL` (when the innermost script frame has a
// URL) and `stack` as kind-lazy shape entries (JP.kindLazy, W|C) and sets JustObjFlags.membersPending, the bit every
// property path tests before looking at own keys (Props/IC/ObjectOps -> LazyGlobal.swift, which dispatches an error to
// `justErrorMaterialize`). The first touch of any own key of the error formats the stack and moves every lazy entry to
// a data entry by a reconfigure transition (lazy shapes are never cached by ICs, so pending errors never hit one).
// Key order is JSC's: message, [cause,] line, column, sourceURL, stack.
//
// Error.stackTraceLimit (on the realm's %Error%): frames captured, natives included; absent / not a number / <= 0:
// no frames and no line/column/sourceURL/stack (JSC). No %Error% yet (before BLT-04): 100.

import Foundation

/// One captured frame: a script frame (code, word) or a native (code nil, name = its name atom).
nonisolated struct JustStackEntry {
    var code: UnsafeMutablePointer<JustCode>?
    var word: Int32
    var name: JustAtom          // script: the function's name atom (0 anonymous; justStackTopLevel: script/eval code)
}
/// The record behind an error's `a`: count, then the entries (one malloc block).
nonisolated struct JustStackRecord { var count: Int32; var pad: Int32 }

nonisolated let justStackTopLevel: JustAtom = 0xFFFF_FFFF
/// `a` of an error that was captured (or must never be): nothing pending.
nonisolated let justStackDone: UInt64 = 1
nonisolated let justStackDefaultLimit = 100

@inline(__always) nonisolated func justStackEntries(_ r: UnsafeMutablePointer<JustStackRecord>) -> UnsafeMutablePointer<JustStackEntry> {
    (UnsafeMutableRawPointer(r) + MemoryLayout<JustStackRecord>.stride).assumingMemoryBound(to: JustStackEntry.self)
}

// MARK: Frame walk

/// The op at word `w` of `code` (quickening bit dropped), nil past the end.
@inline(__always) nonisolated private func justOpAt(_ code: UnsafeMutablePointer<JustCode>, _ w: Int) -> JOp? {
    guard w >= 0, w < Int(code.pointee.opCount) else { return nil }
    return JOp(rawValue: UInt8(truncatingIfNeeded: code.pointee.ops[w]))
}

/// Where frame `f` is suspended: the word of its call op and the word to look positions up with; nil when it has
/// made no call. A JS call leaves resumeIP past the call (ip + 4); the VM's native call arm leaves it AT the call op
/// (`resumeIP = ip`: the cheapest store for the loop's register allocation), so `native` (the frame above `f` was
/// entered from a native, or a native is running on top of `f`) reads a call op at resumeIP as that call.
/// PERF-ACCESSOR `accessor`: the frame above `f` is a getter / setter the loop entered from a property read / write:
/// resumeIP is past that op, which is no call (cw -1: never a tail call).
nonisolated private func justStackCallSite(_ f: UnsafeMutablePointer<JustFrame>, native: Bool, accessor: Bool = false) -> (cw: Int, word: Int)? {
    guard let rip = f.pointee.resumeIP else { return nil }
    let code = f.pointee.code
    let rw = rip - UnsafePointer(code.pointee.ops)
    if accessor { return (-1, rw - 1) }
    if native, let op = justOpAt(code, rw) {
        if op == .call || op == .callMethod || op == .callCtor || op == .callMethodN { return (rw, rw) }
        if op == .pattern {
            let sub = code.pointee.ops[rw + 1]
            if sub == JustPatSub.apply || sub == JustPatSub.singleSpreadSource { return (rw, rw + 3) }
        }
    }
    return (rw - 4, rw - 1)
}

/// Frame `f` (not the innermost) is suspended in a strict-mode tail call (call op at `cw`): JSC gives it no frame.
nonisolated private func justStackIsTailCall(_ f: UnsafeMutablePointer<JustFrame>, _ cw: Int) -> Bool {
    let code = f.pointee.code
    guard code.pointee.isStrict, f.pointee.flags & JustCallFlags.ctor == 0 else { return false }
    let k = code.pointee.info.kind
    if k == JustFnKind.generator || k == JustFnKind.async || k == JustFnKind.asyncArrow || k == JustFnKind.asyncGenerator { return false }
    guard let op = justOpAt(code, cw), justOpAt(code, cw + 4) == .ret else { return false }
    switch op {
    case .call, .callJ, .callMethod, .callMethodJ, .callMethodN, .forwardCallMethod, .forwardApplyMethod, .forwardBoundCall, .forwardBoundMethod:
        guard code.pointee.ops[cw + 3] == -1 else { return false }
    case .pattern:
        let words = code.pointee.ops + cw
        guard words[1] == JustPatSub.apply,
              words[2] == JustPatSub.applyCall || words[2] == JustPatSub.applyMethod else { return false }
    default:
        return false
    }
    if let eh = code.pointee.eh {
        for i in 0..<Int(eh.pointee.handlerCount) {
            let x = eh.pointee.handlers[i]
            if cw >= Int(x.start) && cw < Int(x.end) { return false }   // inside try / for-of: not a tail call
        }
    }
    return true
}

/// The name a native frame prints, or 0 (none / hidden: Function.prototype.call and apply never show in JSC).
nonisolated private func justStackNativeName(_ h: JustHeapPtr, _ v: JustValue) -> JustAtom {
    guard v.isObj, v.objPtr.pointee.classID == JustClass.nativeFunction.rawValue else { return 0 }
    let a = v.objPtr.pointee.u32
    if a == JA.call || a == JA.apply { return 0 }
    return a == 0 ? JA.emptyString : a
}

/// The native called by the call op at word `cw` of `code`, whose operands end at `top` (exclusive) and start no lower
/// than `floor`. 0: not a native call.
nonisolated private func justStackNativeAt(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>, _ cw: Int,
                                           _ top: UnsafeMutablePointer<JustValue>, _ floor: UnsafeMutablePointer<JustValue>,
                                           atThrow: Bool) -> JustAtom {
    guard let op = justOpAt(code, cw), op == .call || op == .callMethod || op == .callCtor || op == .callMethodN else { return 0 }
    let argc = Int(code.pointee.ops[cw + 1])
    let slot = top - argc - (op == .callCtor ? 2 : 1)
    guard argc >= 0, slot >= floor, slot < top else { return 0 }
    let v = slot.pointee
    // `new f()` of a native that is not a constructor is the VM's own TypeError, raised before any call.
    if atThrow, op == .callCtor, v.isObj, v.objPtr.pointee.classID == JustClass.nativeFunction.rawValue,
       JustNativeFlags(rawValue: justNativeMetaOf(v.objPtr).flags).isDisjoint(with: [.constructor, .ctorOrFunc]) { return 0 }
    return justStackNativeName(h, v)
}

/// Appends to a growing entry buffer.
/// Starts in caller-provided scratch (`owned` false: stack memory, never freed here); grows onto the heap.
nonisolated private struct JustStackBuf {
    var p: UnsafeMutablePointer<JustStackEntry>? = nil
    var n = 0, cap = 0
    var owned = false
    init(scratch: UnsafeMutablePointer<JustStackEntry>?, cap: Int) { p = scratch; self.cap = scratch == nil ? 0 : cap }
    mutating func add(_ e: JustStackEntry) {
        if n == cap {
            let nc = cap == 0 ? 16 : cap * 2
            let q = UnsafeMutablePointer<JustStackEntry>.allocate(capacity: nc)
            if let p { q.moveInitialize(from: p, count: n); if owned { p.deallocate() } }
            p = q; cap = nc; owned = true
        }
        (p.unsafelyUnwrapped + n).initialize(to: e); n += 1
    }
    mutating func discard() { if owned { p?.deallocate() }; p = nil; cap = 0; owned = false }
    /// The record (nil when empty); the buffer is consumed.
    mutating func record() -> UnsafeMutablePointer<JustStackRecord>? {
        defer { discard() }
        guard n > 0, let p else { return nil }
        let raw = malloc(MemoryLayout<JustStackRecord>.stride + n * MemoryLayout<JustStackEntry>.stride)!
        let r = raw.assumingMemoryBound(to: JustStackRecord.self)
        r.initialize(to: JustStackRecord(count: Int32(n), pad: 0))
        justStackEntries(r).initialize(from: p, count: n)
        return r
    }
}

/// Walks the frames from `inner` (at `word`) down to frame 0, innermost first, at most `limit` entries.
/// `innerCW`: the call op `inner` is suspended at (-1: it is not, it threw at `word`).
/// `native`: a native frame above `inner` (0 none). `skipUntil`: drop every frame up to and including the innermost
/// one running that function (Error.captureStackTrace's second argument; not found: nothing is captured).
nonisolated private func justStackWalk(_ h: JustHeapPtr, _ inner: UnsafeMutablePointer<JustFrame>, _ word: Int,
                                       innerCW: Int = -1, native: JustAtom, limit: Int, skipUntil: UnsafeMutablePointer<JustObject>? = nil)
    -> UnsafeMutablePointer<JustStackRecord>? {
    withUnsafeTemporaryAllocation(of: JustStackEntry.self, capacity: 32) { scratch in
        justStackWalkInto(h, inner, word, innerCW: innerCW, native: native, limit: limit, skipUntil: skipUntil,
                          JustStackBuf(scratch: scratch.baseAddress, cap: scratch.count))
    }
}

nonisolated private func justStackWalkInto(_ h: JustHeapPtr, _ inner: UnsafeMutablePointer<JustFrame>, _ word: Int,
                                           innerCW: Int, native: JustAtom, limit: Int,
                                           skipUntil: UnsafeMutablePointer<JustObject>?, _ buf0: JustStackBuf)
    -> UnsafeMutablePointer<JustStackRecord>? {
    var buf = buf0
    var skipping = skipUntil != nil
    if native != 0 && !skipping && limit > 0 { buf.add(JustStackEntry(code: nil, word: 0, name: native)) }
    var f = inner, w = word, cw = innerCW, first = true
    while buf.n < limit {
        if skipping {
            if f.pointee.fn == skipUntil { skipping = false }
        } else if first || cw < 0 || !justStackIsTailCall(f, cw) {
            var name = justStackTopLevel
            if let fn = f.pointee.fn {
                name = fn.pointee.classID == JustClass.bytecodeFunction.rawValue ? fn.pointee.u32 : 0
                if name == 0 { name = f.pointee.code.pointee.nameAtom }
            }
            buf.add(JustStackEntry(code: f.pointee.code, word: Int32(truncatingIfNeeded: w), name: name))
        }
        first = false
        if f <= h.pointee.frames { break }
        let c = f - 1
        if f.pointee.flags & JustCallFlags.base != 0, !skipping, buf.n < limit {
            // Entered from a native: its name from the caller's call operands (a resumed generator / async activation
            // is entered by `next` / a job: JSC lists no native there).
            let cv = f.pointee.callee.pointee
            let resumed = cv.isObj && (cv.objPtr.pointee.classID == JustClass.generator.rawValue
                                       || cv.objPtr.pointee.classID == JustClass.asyncFunctionState.rawValue)
            if !resumed, let site = justStackCallSite(c, native: true) {
                let cc = c.pointee.code
                let a = justStackNativeAt(h, cc, site.cw, f.pointee.callee, c.pointee.locs + Int(cc.pointee.varCount), atThrow: false)
                if a != 0 { buf.add(JustStackEntry(code: nil, word: 0, name: a)) }
            }
        }
        let site = justStackCallSite(c, native: f.pointee.flags & JustCallFlags.base != 0,
                                     accessor: f.pointee.flags & (JustCallFlags.base | JustCallFlags.accessor) == JustCallFlags.accessor)
        f = c
        w = site?.word ?? 0; cw = site?.cw ?? -1
    }
    if skipping { buf.discard(); return nil }
    return buf.record()
}

/// Error.stackTraceLimit of the current realm's %Error% (an own data property read without running JS).
nonisolated func justStackTraceLimit(_ h: JustHeapPtr) -> Int {
    guard let ctor = justIntrinsicObject(h, .errorCtor) else { return justStackDefaultLimit }
    let i = justShapeFind(ctor.pointee.shape, JA.stackTraceLimit)
    guard i >= 0, UInt32(justShapePropFlags(ctor.pointee.shape, i)) & JP.kindMask == JP.kindData else { return 0 }
    let v = justSlot(ctor, Int(i)).pointee
    if v.isInt { return max(0, Int(v.int32)) }
    guard v.isDouble else { return 0 }
    let d = v.dbl
    if !(d > 0) { return 0 }
    return d >= 1e9 ? Int(Int32.max) : Int(d)
}

// MARK: Attaching a capture to an error

/// Hangs `rec` on error `o` and adds the lazy own keys (nothing when `rec` is nil: limit 0, no frames).
nonisolated private func justStackAttach(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                         _ rec: UnsafeMutablePointer<JustStackRecord>?) {
    o.pointee.a = justStackDone
    guard let rec else { return }
    let s = o.pointee.shape
    if s.pointee.flags & JustShapeFlags.nonExtensible != 0 || justShapeFind(s, JA.stack) >= 0 { free(rec); return }
    o.pointee.a = UInt64(UInt(bitPattern: rec))
    let e = justStackEntries(rec)
    var js = -1
    for k in 0..<Int(rec.pointee.count) where e[k].code != nil { js = k; break }
    let lazy = UInt8(JP.wc | JP.kindLazy)
    func add(_ a: JustAtom) { if justShapeFind(o.pointee.shape, a) < 0 { justShapeAddOwn(h, o, a, lazy, .int(0)) } }
    if js >= 0 {
        add(JA.line); add(JA.column)
        if justStackHasURL(h, e[js].code.unsafelyUnwrapped) { add(JA.sourceURL) }
    }
    add(JA.stack)
    o.pointee.flags |= JustObjFlags.membersPending
}

/// BLT-04's hook: capture the stack of error `err` (borrowed) being constructed by a native. Frames below the running
/// native (h.vmFP, published by the VM's call paths); none when no script is running.
nonisolated func justErrorCaptureStack(_ h: JustHeapPtr, _ err: JustValue) {
    guard err.isObj, err.objPtr.pointee.classID == JustClass.error.rawValue else { return }
    let o = err.objPtr
    if o.pointee.a > justStackDone { justErrorFinalizeRecord(o) }
    guard let top = h.pointee.vmFP, top > h.pointee.frames else { o.pointee.a = justStackDone; return }
    let f = top - 1
    let limit = justStackTraceLimit(h)
    guard limit > 0 else { o.pointee.a = justStackDone; return }
    let site = justStackCallSite(f, native: true)
    justStackAttach(h, o, justStackWalk(h, f, site?.word ?? 0, native: 0, limit: limit))
}

/// The throw path's hook (VM/Exceptions.swift justUnwind, before any frame leaves): the pending exception, when it is
/// an Error not captured yet, gets the frames from `fp` at `ip` (operands up to `sp` still on the stack).
@inline(never) nonisolated func justStackOnThrow(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                                 _ sp: UnsafeMutablePointer<JustValue>, _ ip: UnsafePointer<Int32>) {
    let e = h.pointee.exception
    guard !h.pointee.exceptionUncatchable, e.isObj, e.objPtr.pointee.classID == JustClass.error.rawValue,
          e.objPtr.pointee.a == 0 else { return }
    let limit = justStackTraceLimit(h)
    guard limit > 0 else { e.objPtr.pointee.a = justStackDone; return }
    let code = fp.pointee.code
    let word = ip - UnsafePointer(code.pointee.ops)
    let native = justStackNativeAt(h, code, word, sp, fp.pointee.locs + Int(code.pointee.varCount), atThrow: true)
    justStackAttach(h, e.objPtr, justStackWalk(h, fp, word, native: native, limit: limit))
}

// MARK: Materialization

/// The URL a frame prints (JSC StackFrame::sourceURLStripped): no query / fragment on a URL with a scheme; "" for
/// code without one (and for placeholder names such as "<input>").
nonisolated func justStackURL(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>) -> String {
    let a = justCodeSourceURL(code)
    if a == JA.null { return "" }
    var u = justAtomToSwiftString(h, a)
    if u.isEmpty || (u.hasPrefix("<") && u.hasSuffix(">")) { return "" }
    if u.contains("://") {
        if let q = u.firstIndex(where: { $0 == "?" || $0 == "#" }) { u = String(u[..<q]) }
    }
    return u
}

/// `!justStackURL(h, code).isEmpty` without making the Swift string (every capture asks; raw atom units).
nonisolated func justStackHasURL(_ h: JustHeapPtr, _ code: UnsafeMutablePointer<JustCode>) -> Bool {
    let a = justCodeSourceURL(code)
    if a == JA.null || justAtomIsIndex(a) { return a != JA.null }
    guard let e = justAtomTable(h).entry(a), e.pointee.kind == 0 else { return !justStackURL(h, code).isEmpty }
    let n = Int(e.pointee.len)
    guard n > 0, let c = e.pointee.chars else { return false }
    let first: UInt32, last: UInt32
    if e.pointee.flags & JustAtomFlags.wide != 0 {
        let u = c.assumingMemoryBound(to: UInt16.self); first = UInt32(u[0]); last = UInt32(u[n - 1])
    } else {
        let u = c.assumingMemoryBound(to: UInt8.self); first = UInt32(u[0]); last = UInt32(u[n - 1])
    }
    // "<…>" placeholder names print no URL ("<" alone is both prefix and suffix too, as in justStackURL).
    return !(first == 0x3C && last == 0x3E)
}

/// The function name a frame prints: no "bound " / "get " / "set " prefix, "" for symbol-keyed functions.
nonisolated private func justStackFrameName(_ h: JustHeapPtr, _ e: JustStackEntry) -> String {
    if e.name == justStackTopLevel {
        switch e.code?.pointee.info.kind {
        case JustFnKind.eval: return "eval code"
        case JustFnKind.module: return "module code"
        default: return "global code"
        }
    }
    if e.name == 0 || justAtomKind(h, e.name) != .string { return "" }
    var s = Substring(justAtomToSwiftString(h, e.name))
    while s.hasPrefix("bound ") { s = s.dropFirst(6) }
    if s.hasPrefix("get ") || s.hasPrefix("set ") { s = s.dropFirst(4) }
    if s.hasPrefix("[") && s.hasSuffix("]") { return "" }
    return String(s)
}

/// The `stack` text of a capture: one `name@url:line:column` line per frame, innermost first (JSC's format:
/// `name@` without a URL, `name@[native code]` for a native, `global code` / `eval code` / `module code` at top level).
nonisolated func justStackFormat(_ h: JustHeapPtr, _ rec: UnsafeMutablePointer<JustStackRecord>) -> String {
    let e = justStackEntries(rec)
    var out = ""
    for k in 0..<Int(rec.pointee.count) {
        if k > 0 { out += "\n" }
        let x = e[k]
        guard let code = x.code else { out += justAtomToSwiftString(h, x.name) + "@[native code]"; continue }
        out += justStackFrameName(h, x) + "@"
        let url = justStackURL(h, code)
        if url.isEmpty { continue }
        out += url
        let (l, c) = justCodePosition(code, Int(x.word))
        if l > 0 { out += ":\(l):\(c)" }
    }
    return out
}

/// Frees a pending record (the error keeps its lazy keys only if they are materialized first).
nonisolated private func justErrorFinalizeRecord(_ o: UnsafeMutablePointer<JustObject>) {
    if o.pointee.a > justStackDone, let p = UnsafeMutableRawPointer(bitPattern: UInt(o.pointee.a)) { free(p) }
    o.pointee.a = justStackDone
}

/// LazyGlobal.swift's dispatch for class .error: make every lazy own key of `o` a data property (W|C).
@inline(never) nonisolated func justErrorMaterialize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let raw = o.pointee.a
    o.pointee.a = justStackDone
    var vals: [(JustAtom, JustValue)] = []
    if raw > justStackDone, let rec = UnsafeMutablePointer<JustStackRecord>(bitPattern: UInt(raw)) {
        let e = justStackEntries(rec)
        if let x = (0..<Int(rec.pointee.count)).lazy.map({ e[$0] }).first(where: { $0.code != nil }) {
            let (l, c) = justCodePosition(x.code.unsafelyUnwrapped, Int(x.word))
            vals.append((JA.line, .int(Int32(clamping: l))))
            vals.append((JA.column, .int(Int32(clamping: c))))
            let url = justStackURL(h, x.code.unsafelyUnwrapped)
            if !url.isEmpty { vals.append((JA.sourceURL, justNewString(h, url))) }
        }
        vals.append((JA.stack, justNewString(h, justStackFormat(h, rec))))
        free(rec)
    }
    for (a, v) in vals {
        let i = justShapeFind(o.pointee.shape, a)
        guard i >= 0, UInt32(justShapePropFlags(o.pointee.shape, i)) & JP.kindMask == JP.kindLazy else { justFree(h, v); continue }
        justObjectReconfigure(h, o, index: i, justShapePropFlags(o.pointee.shape, i) & ~UInt8(JP.kindMask))
        justSlot(o, Int(i)).pointee = v                 // the lazy slot held an int: nothing to free
    }
    // Lazy keys no capture explains (a record freed early): plain undefined data.
    let s = o.pointee.shape
    if s.pointee.flags & JustShapeFlags.hasLazy != 0 {
        var i: Int32 = 0
        while i < o.pointee.shape.pointee.count {
            let f = justShapePropFlags(o.pointee.shape, i)
            if justShapeKeyAt(o.pointee.shape, i) != 0 && UInt32(f) & JP.kindMask == JP.kindLazy {
                justObjectReconfigure(h, o, index: i, f & ~UInt8(JP.kindMask))
                justSlot(o, Int(i)).pointee = .undefined
            }
            i += 1
        }
    }
    if o.pointee.shape.pointee.flags & JustShapeFlags.hasLazy == 0 { o.pointee.flags &= ~JustObjFlags.membersPending }
}

/// The `stack` text an error would show (materializing it), nil when it has no own data `stack` string. Tests, hosts.
nonisolated func justErrorStackText(_ h: JustHeapPtr, _ err: JustValue) -> String? {
    guard err.isObj else { return nil }
    let o = err.objPtr
    justPrepareOwn(h, o, JA.stack)
    let i = justShapeFind(o.pointee.shape, JA.stack)
    guard i >= 0, UInt32(justShapePropFlags(o.pointee.shape, i)) & JP.kindMask == JP.kindData else { return nil }
    let v = justSlot(o, Int(i)).pointee
    return v.isString ? justStringCellToSwift(v.strPtr) : nil
}

// MARK: Class row

/// .error finalize: a capture never materialized.
nonisolated let justFinalizeError: JustFinalizeFn = { _, op in
    justErrorFinalizeRecord(op.assumingMemoryBound(to: JustObject.self))
}
nonisolated func justInitStackClasses(_ t: UnsafeMutablePointer<JustClassInfo>) {
    t[Int(JustClass.error.rawValue)].finalize = justFinalizeError
}

// MARK: Error.captureStackTrace (installed on %Error% by BLT-04)

/// Error.captureStackTrace(object [, fn]): own `stack` (W|C) on `object` with the frames below the call (below the
/// innermost frame running `fn` when it is a function on the stack; "" when it is not). Overwrites an existing data
/// `stack` whatever its attributes (JSC's direct put). Returns undefined.
nonisolated let justErrorCaptureStackTraceFn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let target = justArg(argv, argc, 0)
    guard target.isObj else { return justThrow(h, .typeError, .captureStackTraceNotObject).bits }
    let fnArg = justArg(argv, argc, 1)
    let skip = fnArg.isObj && justIsCallable(h, fnArg) ? fnArg.objPtr : nil
    var text = ""
    let limit = justStackTraceLimit(h)
    if let top = h.pointee.vmFP, top > h.pointee.frames, limit > 0 {
        let f = top - 1
        let site = justStackCallSite(f, native: true)
        if let rec = justStackWalk(h, f, site?.word ?? 0, native: 0, limit: limit, skipUntil: skip) { text = justStackFormat(h, rec); free(rec) }
    }
    let o = target.objPtr
    justPrepareOwn(h, o, JA.stack)                      // a pending error materializes first (its keys keep their order)
    let v = justNewString(h, text)
    let i = justShapeFind(o.pointee.shape, JA.stack)
    if i >= 0, UInt32(justShapePropFlags(o.pointee.shape, i)) & JP.kindMask == JP.kindData {
        let p = justSlot(o, Int(i)); let old = p.pointee; p.pointee = v; justFree(h, old)
    } else {
        _ = justDefineValue(h, o, JA.stack, v, flags: JP.wc)
        if justHasException(h) { return JustValue.exception.bits }
    }
    return JustValue.undefined.bits
}

// MARK: Host-made exceptions (BRG-01)

/// What a WebKit host exception (a DOMException thrown by a binding) carries: `line` / `column` / `sourceURL` of the
/// innermost script frame and `stack` = the running native's `name@[native code]` line, then the script frames (WKWebView
/// probe: `document.createElement('1')` -> "createElement@[native code]\n@https://example.com/:1:63\n..."). Frames below
/// the native that is running (h.vmFP / h.vmSP, published by the VM's native call arm). nil when no script is running
/// or Error.stackTraceLimit is 0; `line` is 0 when no script frame has a position.
nonisolated func justStackCaptureForHost(_ h: JustHeapPtr) -> (line: Int, column: Int, url: String, stack: String)? {
    guard let top = h.pointee.vmFP, top > h.pointee.frames else { return nil }
    let limit = justStackTraceLimit(h)
    guard limit > 0 else { return nil }
    let f = top - 1
    let site = justStackCallSite(f, native: true)
    var native: JustAtom = 0
    if let site, let sp = h.pointee.vmSP {
        let code = f.pointee.code
        native = justStackNativeAt(h, code, site.cw, sp, f.pointee.locs + Int(code.pointee.varCount), atThrow: false)
    }
    guard let rec = justStackWalk(h, f, site?.word ?? 0, native: native, limit: limit) else { return nil }
    defer { free(rec) }
    let e = justStackEntries(rec)
    var line = 0, column = 0, url = ""
    for k in 0..<Int(rec.pointee.count) {
        guard let code = e[k].code else { continue }
        (line, column) = justCodePosition(code, Int(e[k].word))
        url = justStackURL(h, code)
        break
    }
    return (line, column, url, justStackFormat(h, rec))
}
