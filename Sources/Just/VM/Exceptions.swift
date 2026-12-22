// Exceptions.swift — CORE-15: exceptions in the VM (throw, try/catch/finally, unwinding).
//
// Zero-cost try (JSC / V8 / HotSpot): nothing runs at a try's entry or exit and no op checks anything on the
// normal path. A function's try regions and its borrowed-operand marks live in one cold record (`JustEH`, hung
// off `JustCode.eh`), read only when something throws:
//
//   * a region is a word range [start, end) of the code with a handler word and the operand depth the try was
//     entered at. On a throw inside it the operand stack is cut back to that depth, the exception is pushed and
//     the loop resumes at the handler (a catch: `putLoc e`; a finally: `putLoc cv; ct = 1; F`).
//     The innermost region comes first (the compiler closes inner regions first).
//   * a mark says which operand slots hold *borrowed* values at an instruction (bit d = operand depth d). The
//     borrow pass (Lower/JustPasses.swift) pushes a local's value without a dup when the local keeps it alive to
//     its consumer; an unwind must not free those. Marks exist only for instructions that can throw (or call)
//     while a borrowed value is on the stack. Everything else above the cut is owned and is freed.
//
// Unwinding a frame with no handler is what `ret` does (open var refs detached while the slots are intact, every
// owned slot freed, a construct's `this`, the callee/`this` slots per the call's borrow flags), then the search
// continues in the caller at its call instruction (resumeIP - 4: every call op has 3 operand words). Past the
// activation group's base frame the exception returns to the native that entered the VM (justCall), which
// returns `.exception` to its own caller, whose loop unwinds in turn: nested native→JS boundaries need nothing
// else. An uncatchable termination (h.exceptionUncatchable: interrupt, OOM, engine abort) skips every handler.
//
// Invariants the VM keeps for this:
//   * a throwing op raises with its operands still on the stack (sp not yet moved), at its own first word;
//   * the operand stack at an instruction is a prefix of the borrow pass's abstract stack at the instruction's
//     last label (fusion and the register form only ever drop the topmost pending pushes), so a mark's bits above
//     the real top are ignored.

import Foundation

/// What a region does when a throw crosses it.
nonisolated enum JustRegionKind {
    /// try/catch/finally: the throw stops here (the operand stack is cut to `depth`, the loop resumes at `target`).
    static let handler: Int32 = 0
    /// CORE-19: the body of a for-of loop. The throw does not stop: the loop's iterator (hidden locals `slot`,
    /// `slot + 1`) gets IteratorClose with the throw completion (VM/Iteration.swift; `return`'s own errors are
    /// dropped, the original exception goes on), then the search continues outward. No code is emitted for it.
    static let iteratorClose: Int32 = 1
}

/// One try region of a function (words of its code).
nonisolated struct JustHandler {
    var start: Int32
    var end: Int32
    var target: Int32       // handler word (kind handler)
    var depth: Int32        // operand depth at the try's entry (operands above the frame's locals)
    var kind: Int32 = JustRegionKind.handler
    var slot: Int32 = 0     // kind iteratorClose: the first of the loop's two hidden locals
}

/// Borrowed operand slots at the instruction starting at `word` (bit d = operand depth d is borrowed).
nonisolated struct JustBorrowMark {
    var word: Int32
    var mask: UInt32
}

/// The cold exception record of one code (one malloc block: header, handlers, marks).
nonisolated struct JustEH {
    var handlerCount: Int32
    var markCount: Int32
    var handlers: UnsafeMutablePointer<JustHandler>
    var marks: UnsafeMutablePointer<JustBorrowMark>      // sorted by word
}

/// The operand depths a mask can name; a borrowed push deeper than this is made owned by the borrow pass.
nonisolated let justBorrowMaskDepth = 32

/// Builds the record (nil when there is nothing to record). Marks must be sorted by word.
nonisolated func justMakeEH(_ handlers: [JustHandler], _ marks: [JustBorrowMark]) -> UnsafeMutablePointer<JustEH>? {
    if handlers.isEmpty && marks.isEmpty { return nil }
    let hs = MemoryLayout<JustEH>.stride
    let ho = (hs + 7) & ~7
    let mo = ho + handlers.count * MemoryLayout<JustHandler>.stride
    let raw = malloc(mo + max(marks.count, 1) * MemoryLayout<JustBorrowMark>.stride)!
    let hp = (raw + ho).assumingMemoryBound(to: JustHandler.self)
    let mp = (raw + mo).assumingMemoryBound(to: JustBorrowMark.self)
    for (i, x) in handlers.enumerated() { (hp + i).initialize(to: x) }
    for (i, x) in marks.enumerated() { (mp + i).initialize(to: x) }
    let eh = raw.assumingMemoryBound(to: JustEH.self)
    eh.initialize(to: JustEH(handlerCount: Int32(handlers.count), markCount: Int32(marks.count), handlers: hp, marks: mp))
    return eh
}

/// The borrowed-slot mask at `word` (0 = every operand owned).
nonisolated func justBorrowMask(_ eh: UnsafeMutablePointer<JustEH>?, _ word: Int32) -> UInt32 {
    guard let eh else { return 0 }
    var lo = 0, hi = Int(eh.pointee.markCount)
    let m = eh.pointee.marks
    while lo < hi {
        let mid = (lo + hi) >> 1
        let w = m[mid].word
        if w == word { return m[mid].mask }
        if w < word { lo = mid + 1 } else { hi = mid }
    }
    return 0
}

/// The innermost handler region (kind handler) covering `word`, or nil.
nonisolated func justFindHandler(_ eh: UnsafeMutablePointer<JustEH>?, _ word: Int32) -> JustHandler? {
    guard let eh else { return nil }
    var k = 0
    while k < Int(eh.pointee.handlerCount) {
        let x = eh.pointee.handlers[k]
        if word >= x.start && word < x.end && x.kind == JustRegionKind.handler { return x }
        k += 1
    }
    return nil
}

/// CORE-19: walks the regions covering `word`, innermost first: every for-of region before the first handler
/// closes its iterator (a throw completion); returns that handler, or nil. A termination raised by a `return`
/// method stops the walk (the caller sees h.exceptionUncatchable and skips every handler).
nonisolated private func justUnwindRegions(_ h: JustHeapPtr, _ eh: UnsafeMutablePointer<JustEH>?, _ word: Int32,
                                           _ fp: UnsafeMutablePointer<JustFrame>, _ sp: UnsafeMutablePointer<JustValue>) -> JustHandler? {
    guard let eh else { return nil }
    var k = 0
    while k < Int(eh.pointee.handlerCount) {
        let x = eh.pointee.handlers[k]
        k += 1
        guard word >= x.start && word < x.end else { continue }
        if x.kind == JustRegionKind.handler { return x }
        // A `return` method runs above everything this frame still holds.
        h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
        justIteratorCloseOnThrow(h, fp.pointee.locs + Int(x.slot))
        if h.pointee.exceptionUncatchable { return nil }
    }
    return nil
}

/// Frees the operand slots [from, to) except the borrowed ones (`mask` over depths counted from `opBase`).
@inline(__always) nonisolated private func justReleaseOperands(_ h: JustHeapPtr, _ from: UnsafeMutablePointer<JustValue>,
                                                              _ to: UnsafeMutablePointer<JustValue>,
                                                              _ opBase: UnsafeMutablePointer<JustValue>, _ mask: UInt32) {
    var p = from
    while p < to {
        let d = p - opBase
        if d >= justBorrowMaskDepth || mask & (1 << UInt32(d)) == 0 { justFree(h, p.pointee) }
        p += 1
    }
}

/// Where the loop goes after a throw: a handler (ip, with its frame and operand top) or out (ip nil: the
/// activation group's base frame is gone, return `.exception`).
nonisolated struct JustCatchPoint {
    var ip: UnsafePointer<Int32>?
    var fp: UnsafeMutablePointer<JustFrame>
    var sp: UnsafeMutablePointer<JustValue>
}

/// This cold exit also enters a frame prepared by call forwarding. For a throw, `ipIn` is the first
/// word of the throwing instruction and the operands are still on the stack. Frames from `fpIn` down
/// to `base` are unwound until a region catches the exception.
@inline(never) nonisolated func justUnwind(_ h: JustHeapPtr, _ base: UnsafeMutablePointer<JustFrame>,
                                           _ fpIn: UnsafeMutablePointer<JustFrame>, _ spIn: UnsafeMutablePointer<JustValue>,
                                           _ ipIn: UnsafePointer<Int32>) -> JustCatchPoint {
    if h.pointee.vmRedirect {
        h.pointee.vmRedirect = false
        let entered = fpIn + 1, code = entered.pointee.code
        if entered.pointee.flags & JustCallFlags.accessor == 0 { fpIn.pointee.resumeIP = ipIn + 4 }
        else {
            // PERF-ACCESSOR: a getter / setter frame comes from a read / write op, whose length its maker knew. The
            // putField arm put undefined where its (moved) value was, which is now the frame's function slot.
            (entered.pointee.callee + 1).pointee = .obj(entered.pointee.fn.unsafelyUnwrapped)
        }
        return JustCatchPoint(ip: UnsafePointer(code.pointee.ops), fp: entered,
                              sp: entered.pointee.locs + Int(code.pointee.varCount))
    }
    var fp = fpIn
    var sp = spIn
    var word = Int32(ipIn - UnsafePointer(fp.pointee.code.pointee.ops))
    justStackOnThrow(h, fp, sp, ipIn)       // CORE-09: an Error not captured yet gets its frames (Runtime/Stack.swift)
    while true {
        let code = fp.pointee.code
        if h.pointee.appendKind != 0 { justApplyAppender(h, code, Int(word)) }   // PARSE-24 (VM/SourceAppender.swift)
        let eh = code.pointee.eh
        let opBase = fp.pointee.locs + Int(code.pointee.varCount)
        let mask = justBorrowMask(eh, word)
        if !h.pointee.exceptionUncatchable, let x = justUnwindRegions(h, eh, word, fp, sp), !h.pointee.exceptionUncatchable {
            let cut = opBase + Int(x.depth)
            justReleaseOperands(h, cut, sp, opBase, mask)
            cut.pointee = justTakeCatchableException(h).unsafelyUnwrapped   // catchable: checked above
            return JustCatchPoint(ip: UnsafePointer(code.pointee.ops) + Int(x.target), fp: fp, sp: cut + 1)
        }
        // No handler here: the frame leaves as `ret` would.
        var r = fp.pointee.openRefs
        while let rr = r { r = rr.pointee.nextOpen; justDetach(h, rr) }
        fp.pointee.openRefs = nil
        justReleaseOperands(h, opBase, sp, opBase, mask)
        var q = fp.pointee.argv
        while q < opBase { justFree(h, q.pointee); q += 1 }
        let flags = fp.pointee.flags
        if flags & JustCallFlags.ctor != 0 { justFree(h, fp.pointee.thisV) }   // the frame's own new object
        if fp == base { return JustCatchPoint(ip: nil, fp: fp, sp: fp.pointee.callee) }
        let calleeP = fp.pointee.callee
        if flags & JustCallFlags.method != 0 {
            if flags & JustCallFlags.thisBorrowed == 0 { justFree(h, calleeP.pointee) }
            if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }
        } else {
            if flags & JustCallFlags.funcBorrowed == 0 { justFree(h, calleeP.pointee) }
            if flags & JustCallFlags.ctor != 0, flags & JustCallFlags.thisBorrowed == 0 { justFree(h, (calleeP + 1).pointee) }
        }
        sp = calleeP
        fp -= 1
        // (PERF-ACCESSOR: a getter / setter frame entered from a three-word read / write left resumeIP three words on)
        word = Int32(fp.pointee.resumeIP.unsafelyUnwrapped - (flags & JustCallFlags.shortSite != 0 ? 3 : 4)
                     - UnsafePointer(fp.pointee.code.pointee.ops))
    }
}

/// Ops that can neither throw nor call: no borrowed-operand mark is recorded for them.
nonisolated func justOpCannotThrow(_ op: JOp) -> Bool {
    switch op {
    case .pushInt, .pushUndef, .pushNull, .pushTrue, .pushFalse, .pushDouble, .getLoc, .getLocB, .putLoc, .setLoc,
         .getArg, .getArgB, .putArg, .setArg, .setLocUninit, .getVarRef, .putVarRef, .closeLoc, .goto_, .drop, .dup,
         .perm3, .swap, .nip, .insert2, .insert3, .object, .newObjT, .initField, .fclosure, .setName, .defineFunc,
         .defineVar, .nop, .lnot, .ifTrue, .ifFalse, .tryBegin, .tryEnd, .switchJmp:
        return true
    default:
        return false
    }
}
