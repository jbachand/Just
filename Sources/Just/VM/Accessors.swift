// Accessors.swift — CORE-17: accessor properties in the VM and the IC accessor path.
//
// The VM arms publish the loop's `sp` / `fp + 1` in h.vmSP / h.vmFP before every IC miss (CORE-18's justGetFieldMiss
// & co., IC.swift), so a getter, setter or exotic op that re-enters JS through justCall (CORE-14) nests its frames
// above the running loop's (above the op's operands: they stay on the stack for justUnwind, CORE-15). The miss
// paths probe the accessor entries here and call justVMGetterHit / justVMSetterHit when their walk meets an
// accessor (which fill the real IC); Props' slow paths get a scratch IC.
//
// IC accessor entries. A JustIC entry whose `shape` is the receiver shape with bit 0 set is an ACCESSOR entry:
//   holder == nil  : own accessor of the receiver, cell in the receiver's slot `slot`;
//   holder != nil  : accessor one prototype up, valid while holder.shape == holderShape (as a proto data hit);
//                    PERF-ACCESSOR, read sites: with `newShape` = a chain record, two or more prototypes up, valid
//                    while the chain holds too (as a deep data entry; filled by IC.swift justICFillAccessorDeep).
// The tagged shape can never equal a real (8-aligned) shape, so the loop's inline data reads (justICRead, the
// quickened ops, the put fast paths) miss on it without any extra test, and the slow path here probes the tagged
// key before the full walk. Fill rules are the data rules: depth 0 or 1 (a getter at a read site: any depth up to
// justICMaxDepth), never a dictionary shape, never an exotic receiver (D18, D24). The getter/setter is read from the cell on every hit (a redefinition that keeps the shape
// still takes effect). Nothing ever dereferences a tagged `shape`.
//
// Ownership: receiver borrowed; get results owned; the put value consumed on every path (D52).

import Foundation

/// The tagged IC key for an accessor entry of receiver shape `s`.
@inline(__always) nonisolated func justICAccessorKey(_ s: UnsafeMutablePointer<JustShape>) -> UnsafeMutablePointer<JustShape> {
    UnsafeMutablePointer<JustShape>(bitPattern: UInt(bitPattern: s) | 1).unsafelyUnwrapped
}
/// Is this IC entry an accessor entry (tagged shape)?
@inline(__always) nonisolated func justICIsAccessor(_ e: UnsafePointer<JustIC>) -> Bool {
    UInt(bitPattern: e.pointee.shape) & 1 != 0
}

/// The accessor slot (holding the JustAccessor cell bits) an accessor entry of `ic` caches for receiver `o`, or nil.
/// Read sites: the primary entry, then the polymorphic entries; put sites have the primary entry only.
@inline(__always) nonisolated private func justICAccessorSlot(_ o: UnsafeMutablePointer<JustObject>, _ ic: UnsafeMutablePointer<JustIC>,
                                                              inlineChain: Bool = false) -> UnsafeMutablePointer<JustValue>? {
    let key = justICAccessorKey(o.pointee.shape)
    var e = ic
    if ic.pointee.shape != key {
        guard let p = ic.pointee.poly else { return nil }
        let n = Int(ic.pointee.polyCount)
        var k = 0
        while true {
            if k == n { return nil }
            if p[k].shape == key { break }
            k &+= 1
        }
        e = p + k
    }
    if let hold = e.pointee.holder {
        guard hold.pointee.shape == e.pointee.holderShape else { return nil }
        // PERF-ACCESSOR: two or more prototypes up (read sites only): the shapes between, as a deep data entry
        if let c = e.pointee.newShape {
            if inlineChain { if !justICChainHolds(o.pointee.shape, justICChainFromShapeField(c)) { return nil } }
            else if !justICChainHoldsColdS(o.pointee.shape, c) { return nil }
        }
        return justSlot(hold, Int(e.pointee.slot))
    }
    return justSlot(o, Int(e.pointee.slot))
}

/// Record an accessor hit of receiver `o` at `holder` (o itself at depth 0, its prototype at depth 1) slot `i`.
@inline(__always) nonisolated private func justICFillAccessor(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                              _ holder: UnsafeMutablePointer<JustObject>, _ i: Int32, _ depth: Int,
                                                              _ ic: UnsafeMutablePointer<JustIC>, put: Bool) {
    guard depth <= 1, !justShapeIsDict(o.pointee.shape), !justShapeIsDict(holder.pointee.shape),
          h.pointee.classes[Int(o.pointee.classID)].exotic == nil else { return }
    let e = JustIC(shape: justICAccessorKey(o.pointee.shape), holderShape: depth == 1 ? holder.pointee.shape : nil,
                   holder: depth == 1 ? holder : nil, newShape: nil, slot: i)
    if put {
        let poly = ic.pointee.poly, n = ic.pointee.polyCount
        ic.pointee = e
        ic.pointee.poly = poly; ic.pointee.polyCount = n
    } else {
        justICFill(ic, e)
    }
}

// MARK: Getter / setter calls

/// Call the getter of accessor cell `cellBits` (borrowed) with this = `receiver`. Owned result or .exception.
/// The getter is held across the call: it may redefine (and so release) the property that owns it.
@inline(__always) nonisolated private func justVMCallGetter(_ h: JustHeapPtr, _ cellBits: JustValue, _ receiver: JustValue) -> JustValue {
    // A pending exception short-circuits: a fused two-field read (arithFF) whose first getter threw must not run
    // the second (between ops nothing is pending: a catch takes the exception off the heap).
    if _slowPath(justHasException(h)) { return .exception }
    let g = justAccessorCell(cellBits).pointee.getter
    if g.isUndefined { return .undefined }
    justDup(g)
    let r = justCall(h, g, receiver, nil, 0)
    justFree(h, g)
    return r
}
/// Call the setter of accessor cell `cellBits` (borrowed) with this = `receiver` and `v` (consumed).
/// A setter-less accessor refuses: sloppy → 0, under JP.throwFlag → TypeError (JSC text), -1. 1 = done.
@inline(__always) nonisolated private func justVMCallSetter(_ h: JustHeapPtr, _ cellBits: JustValue, _ receiver: JustValue,
                                                            _ v: JustValue, _ flags: UInt32) -> Int32 {
    let s = justAccessorCell(cellBits).pointee.setter
    if s.isUndefined {
        justFree(h, v)
        if flags & JP.throwFlag != 0 { _ = justThrow(h, .typeError, .readOnlyProperty); return -1 }
        return 0
    }
    justDup(s)
    var arg = v
    let r = withUnsafePointer(to: &arg) { justCall(h, s, receiver, $0, 1) }
    justFree(h, s); justFree(h, v)
    if r.isException { return -1 }
    justFree(h, r)
    return 1
}

// MARK: Called from the slow walks (Props.swift) when they meet an accessor

/// justGetFieldSlow met an accessor of receiver `o` at `holder` slot `i`, `depth` levels up: fill and call.
nonisolated func justVMGetterHit(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ holder: UnsafeMutablePointer<JustObject>,
                                 _ i: Int32, _ depth: Int, _ ic: UnsafeMutablePointer<JustIC>) -> JustValue {
    justICFillAccessor(h, o, holder, i, depth, ic, put: false)
    return justVMCallGetter(h, justSlot(holder, Int(i)).pointee, .obj(o))
}
/// justPutFieldSlow met an accessor of receiver `o` at `holder` slot `i`, `depth` levels up: fill and call the
/// setter with `v` (consumed). 1 / 0 (sloppy refusal) / -1.
nonisolated func justVMSetterHit(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ holder: UnsafeMutablePointer<JustObject>,
                                 _ i: Int32, _ depth: Int, _ v: JustValue, _ ic: UnsafeMutablePointer<JustIC>, _ flags: UInt32) -> Int32 {
    let cell = justSlot(holder, Int(i)).pointee
    if !justAccessorCell(cell).pointee.setter.isUndefined { justICFillAccessor(h, o, holder, i, depth, ic, put: true) }
    return justVMCallSetter(h, cell, .obj(o), v, flags)
}

// MARK: IC probes (CORE-18's miss paths, IC.swift)

/// A read site's accessor entry for `o`: the getter's owned result (or .exception), nil when no entry holds.
@inline(__always) nonisolated func justICGetterProbe(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                     _ ic: UnsafeMutablePointer<JustIC>) -> JustValue? {
    guard let s = justICAccessorSlot(o, ic) else { return nil }
    return justVMCallGetter(h, s.pointee, .obj(o))
}
/// A write site's accessor entry (the primary only): the setter called with `v` (consumed), 1 / 0 / -1 as
/// justVMCallSetter; nil when the entry does not hold (`v` untouched).
@inline(__always) nonisolated func justICSetterProbe(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue,
                                                     _ ic: UnsafeMutablePointer<JustIC>, _ flags: UInt32) -> Int32? {
    guard ic.pointee.shape == justICAccessorKey(o.pointee.shape) else { return nil }
    let hold = ic.pointee.holder
    guard hold == nil || hold.unsafelyUnwrapped.pointee.shape == ic.pointee.holderShape else { return nil }
    return justVMCallSetter(h, justSlot(hold ?? o, Int(ic.pointee.slot)).pointee, .obj(o), v, flags)
}

// MARK: PERF-ACCESSOR: a getter / setter as a frame of the running loop
//
// A hit on an accessor entry at one of the loop's plain read arms (getField[B], getField2, getLocField, getArgField:
// justGetFieldMissVM) or at putField[B] (justPutFieldMissOp) does not nest a justCall when the getter / setter is a
// bytecode function of the current realm, the next frame is under h.frameLimit and its slots fit. The frame is laid
// out as a method call's, [this][function][argument?], from the op at `ip`:
//   getField   [.. o]      this = o's slot (the frame owns it), result pushed in its place
//   getFieldB  [.. o]      the same, slot borrowed
//   getField2 / getLocField / getArgField   this = o, borrowed, written above the top; result pushed
//   putField[B] [.. o v]   this = o's slot (owned / borrowed), v the argument, result dropped
// so `ret` and justUnwind treat it as any method frame; the caller's resumeIP is the next op. h.vmRedirect is set
// and the miss answers "exception": the arm's `break unwind` reaches the cold exit call forwarding uses
// (VM/ForwardCall.swift, justUnwind's first branch), which enters the frame. Everything else keeps the nested
// justCall: the first hit (it fills the entry), an entry that does not hold, a native / bound / foreign-realm /
// proxy accessor function, a lowered frame limit (pending interrupt, or the real depth limit: the nested path
// throws the RangeError), no stack room, the fused reads and writes, every [[Get]] / [[Set]] made by a native.

/// The frame for accessor function `f` (borrowed; retained here) with this = `o`, or false with nothing changed.
/// `v`: a setter's argument (owned, moved into the frame), nil for a getter.
@inline(__always) nonisolated private func justAccessorEnter(_ h: JustHeapPtr, _ f: JustValue, _ o: UnsafeMutablePointer<JustObject>,
                                                             _ ip: UnsafePointer<Int32>, _ v: JustValue?) -> Bool {
    guard f.isObj, justClassRealmWord(f.objPtr) == h.pointee.realmKeyBC, !justHasException(h),
          let entered = h.pointee.vmFP, let sp = h.pointee.vmSP, entered < h.pointee.frameLimit.unsafelyUnwrapped else { return false }
    let fn = f.objPtr, code = justFnCode(fn)
    let argc = v == nil ? 0 : 1
    let n = max(argc, Int(code.pointee.argCount))
    let nv = Int(code.pointee.varCount)
    guard 2 + n + nv + Int(code.pointee.stackSize) + 4 < h.pointee.stackCap - (sp - h.pointee.stack) else { return false }
    let op = UInt8(truncatingIfNeeded: ip.pointee)
    var base = sp, len = 3
    var flags = JustCallFlags.method | JustCallFlags.accessor | JustCallFlags.thisBorrowed | JustCallFlags.shortSite
    if let v {
        base = sp - 2
        (base + 2).pointee = v
        if op == JOp.putField.rawValue { flags &= ~JustCallFlags.thisBorrowed }
    } else if op == JOp.getField.rawValue || op == JOp.getFieldB.rawValue {
        base = sp - 1
        if op == JOp.getField.rawValue { flags &= ~JustCallFlags.thisBorrowed }
    } else {
        base.pointee = .obj(o)
        if op == JOp.getLocField.rawValue { len = 4; flags &= ~JustCallFlags.shortSite }
    }
    justDup(f)                                  // owned by the frame's function slot, base[1]: justUnwind writes it
    let argv = base + 2
    let locals = argv + n, top = locals + nv
    var p = argv + argc
    while p < top { p.pointee = .undefined; p += 1 }
    entered.pointee = JustFrame(code: code, fn: fn, thisV: .obj(o), openRefs: nil, callee: base, argv: argv, locs: locals,
                                resumeIP: nil, nArgs: Int32(truncatingIfNeeded: n), actualArgCount: Int32(truncatingIfNeeded: argc),
                                flags: flags, dest: v == nil ? -1 : -2)
    (entered - 1).pointee.resumeIP = ip + len
    h.pointee.vmRedirect = true
    return true
}

/// A plain read arm's accessor entry for `o` (primary or polymorphic) whose getter can run as a frame of the loop:
/// true = frame prepared (h.vmRedirect). `ip`: the read op.
@inline(__always) nonisolated func justICGetterEnter(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                     _ ic: UnsafeMutablePointer<JustIC>, _ ip: UnsafePointer<Int32>) -> Bool {
    guard let s = justICAccessorSlot(o, ic, inlineChain: true) else { return false }
    return justAccessorEnter(h, justAccessorCell(s.pointee).pointee.getter, o, ip, nil)
}
/// putField[B]'s accessor entry (the primary only, as justICSetterProbe; the receiver has nothing lazy pending, which
/// justPutFieldMiss would materialize first, and is no proxy): true = the setter's frame is prepared with `v` moved
/// in (the arm's operand slots: [o][v] become [this][setter], v one up). false: nothing changed.
@inline(__always) nonisolated func justICSetterEnter(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue,
                                                     _ ic: UnsafeMutablePointer<JustIC>, _ ip: UnsafePointer<Int32>) -> Bool {
    guard ic.pointee.shape == justICAccessorKey(o.pointee.shape), ic.pointee.newShape == nil, o.pointee.classID != JustClass.proxy.rawValue,
          o.pointee.flags & (JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength) == 0 else { return false }
    let hold = ic.pointee.holder
    guard hold == nil || hold.unsafelyUnwrapped.pointee.shape == ic.pointee.holderShape else { return false }
    return justAccessorEnter(h, justAccessorCell(justSlot(hold ?? o, Int(ic.pointee.slot)).pointee).pointee.setter, o, ip, v)
}

// MARK: Freeing objects whose shape has accessors

/// justFreeObject, for a shape with JustShapeFlags.hasAccessors (conservative: inherited down a chain): releases the
/// JustAccessor cell of every accessor-kind slot and leaves the slot undefined (the caller then frees the values).
/// Dictionary holes are kind 0.
@inline(never) nonisolated func justReleaseAccessorSlots(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                         _ shape: UnsafeMutablePointer<JustShape>) {
    let n = Int(shape.pointee.count)
    let pf = shape.pointee.propFlags.unsafelyUnwrapped
    var i = 0
    while i < n {
        if UInt32(pf[i]) & JP.kindMask == JP.kindAccessor {
            let p = justSlot(o, i)
            let cell = p.pointee
            p.pointee = .undefined
            justReleaseAccessorCell(h, cell)
        }
        i &+= 1
    }
}

/// (FIX-01: the fused arithmetic ops' non-number exit is `justFusedFieldArith` in VM/FusedSlow.swift.)
