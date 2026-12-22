// WeakRef.swift — BLT-09: WeakRef + FinalizationRegistry (ES 26.1, 26.2) with cleanup callbacks that fire.
// Storage is CORE-05's (WeakRef: word `a` = target bits; FinalizationRegistry: `JustFinRegRecord` cells), clearing is
// CORE-12's weak table (Runtime/Weak.swift): a target's death — by refcount (justFreeObjectBody / justFreeSymbol) or
// in the cycle collector's free phase — sets the WeakRef word to undefined / the cell's target to 0 and queues the
// registry (`justWeakQueueCleanup`). No JS runs inside a free: the microtask checkpoint (justRunJobs, outermost drain)
// ends with ClearKeptObjects and then `justFinRegScheduleCleanups`, which enqueues one host job per queued registry in
// the realm of its cleanup callback; the job runs CleanupFinalizationRegistry (`justFinRegCleanup`).
//
// Weak targets / tokens: CanBeHeldWeakly = an object or a symbol not made by Symbol.for (well-known symbols qualify,
// as in jsc). KeepDuringJob: the constructor and deref keep the target until the checkpoint ends (jsc keeps it until
// the end of the task; a host that drains after each task sees the same thing).
// jsc order (measured): the argument checks run before GetPrototypeFromConstructor reads newTarget.prototype.
// Texts are JSC's (Scripts/just_jsc_probes.js `rt.weak.*`, JustMsg BLT-09 rows).

import Foundation

// MARK: - Shared helpers (also WeakCollections.swift)

/// CanBeHeldWeakly (ES 9.13): an object, or a symbol that is not in the GlobalSymbolRegistry.
@inline(__always) nonisolated func justCanBeHeldWeakly(_ v: JustValue) -> Bool {
    if v.isObj { return true }
    if v.isSymbol { return v.symPtr.pointee.flags & JustSymbolFlags.registered == 0 }
    return false
}

/// `this` as an object of class `cls` (borrowed), or nil with JSC's brand TypeError set.
@inline(__always) nonisolated func justWeakThis(_ h: JustHeapPtr, _ this: UInt64, _ cls: JustClass,
                                               _ prim: JustMsg, _ wrong: JustMsg) -> UnsafeMutablePointer<JustObject>? {
    let v = JustValue(bits: this)
    if _fastPath(v.isObj && v.objPtr.pointee.classID == cls.rawValue) { return v.objPtr }
    _ = justThrow(h, .typeError, v.isObj ? wrong : prim)
    return nil
}

/// GetPrototypeFromConstructor(newTarget, slot) for a constructor called with `new` (owned; exception possible).
/// newTarget === the constructor itself skips the read (a built-in's `prototype` is fixed) and uses its realm.
nonisolated func justWeakCtorProto(_ h: JustHeapPtr, _ nt: JustValue, _ callee: UnsafeMutableRawPointer, _ slot: JustIntrinsic) -> JustValue {
    let c = justCallee(callee)
    if nt.isObj && nt.objPtr == c, let r = h.pointee.realms[Int(c.pointee.realm)] {
        let v = r.pointee.intrinsics[Int(slot.rawValue)]
        if v.isObj { justDup(v); return v }
    }
    return justProtoFromConstructor(h, nt, slot)
}

// MARK: - WeakRef (ES 26.1)

nonisolated let justWeakRefConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "WeakRef").bits }
    let target = justArg(argv, argc, 0)
    guard justCanBeHeldWeakly(target) else { return justThrow(h, .typeError, .weakRefTargetInvalid).bits }
    let proto = justWeakCtorProto(h, JustValue(bits: this), callee, .weakRefProto)
    if proto.isException { return proto.bits }
    let r = justNewWeakRef(h, proto: proto.isObj ? proto.objPtr : nil, target: target)
    justFree(h, proto)
    justWeakAddValue(h, target: target, holder: UnsafeMutableRawPointer(r.objPtr), kind: .weakRef)
    justWeakKeepDuringJob(h, target)                       // AddToKeptObjects
    return r.bits
}

/// WeakRef.prototype.deref: WeakRefDeref (the target, kept until the checkpoint) or undefined once it died.
nonisolated let justWeakRefDeref: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justWeakThis(h, this, .weakRef, .weakRefThisNotObject, .weakRefThisWrongClass) else { return JustValue.exception.bits }
    let t = justWeakRefTarget(o)
    if t.isUndefined { return JustValue.undefined.bits }
    justWeakKeepDuringJob(h, t)
    justDup(t)
    return t.bits
}

// MARK: - FinalizationRegistry (ES 26.2)

nonisolated let justFinRegConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "FinalizationRegistry").bits }
    let cb = justArg(argv, argc, 0)
    guard justIsCallable(h, cb) else { return justThrow(h, .typeError, .finRegCallbackNotFunction).bits }
    let proto = justWeakCtorProto(h, JustValue(bits: this), callee, .finalizationRegistryProto)
    if proto.isException { return proto.bits }
    let r = justNewFinRegObject(h, proto: proto.isObj ? proto.objPtr : nil, cleanup: justDupped(cb))
    justFree(h, proto)
    return r.bits
}

/// register(target, heldValue, unregisterToken)
nonisolated let justFinRegRegister: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakThis(h, this, .finalizationRegistry, .finRegThisNotObject, .finRegThisWrongClass) else {
        return JustValue.exception.bits
    }
    let target = justArg(argv, argc, 0), held = justArg(argv, argc, 1), token = justArg(argv, argc, 2)
    guard justCanBeHeldWeakly(target) else { return justThrow(h, .typeError, .finRegTargetInvalid).bits }
    if justSameValue(target, held) { return justThrow(h, .typeError, .finRegHeldIsTarget).bits }
    let hasToken = justCanBeHeldWeakly(token)
    if !hasToken && !token.isUndefined { return justThrow(h, .typeError, .finRegTokenInvalid).bits }
    justFinRegAdd(h, justFinRegRecord(o), target: target.bits, held: justDupped(held), token: hasToken ? token.bits : 0)
    let holder = UnsafeMutableRawPointer(o)
    justWeakAddValue(h, target: target, holder: holder, kind: .finalization)
    if hasToken { justWeakAddValue(h, target: token, holder: holder, kind: .finalization) }
    return JustValue.undefined.bits
}

/// Removes cell `i` keeping the order of the rest; drops its weak registrations (target if still alive, token) and
/// returns its held value (owned).
nonisolated func justFinRegTakeCell(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: Int) -> JustValue {
    let r = justFinRegRecord(o)
    let c = r.pointee.cells.unsafelyUnwrapped
    let cell = c[i]
    let holder = UnsafeMutableRawPointer(o)
    let tv = JustValue(bits: cell.target), kv = JustValue(bits: cell.token)
    if cell.target != 0 && justWeakIsRegistered(tv) { justWeakRemoveValue(h, target: tv, holder: holder) }
    if cell.token != 0 && justWeakIsRegistered(kv) { justWeakRemoveValue(h, target: kv, holder: holder) }
    let n = Int(r.pointee.count)
    if i + 1 < n { (c + i).update(from: c + i + 1, count: n - i - 1) }
    r.pointee.count &-= 1
    return cell.held
}

/// unregister(unregisterToken): removes every cell (live or emptied, not yet cleaned) registered with the token.
nonisolated let justFinRegUnregister: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justWeakThis(h, this, .finalizationRegistry, .finRegThisNotObject, .finRegThisWrongClass) else {
        return JustValue.exception.bits
    }
    let token = justArg(argv, argc, 0)
    guard justCanBeHeldWeakly(token) else { return justThrow(h, .typeError, .finRegUnregisterTokenInvalid).bits }
    let r = justFinRegRecord(o)
    var removed = false
    var i = 0
    while i < Int(r.pointee.count) {
        if r.pointee.cells.unsafelyUnwrapped[i].token == token.bits {
            justFree(h, justFinRegTakeCell(h, o, i))      // the held value's death runs no JS (finalizers only queue)
            removed = true
        } else {
            i += 1
        }
    }
    return JustValue.bool(removed).bits
}

// MARK: - Cleanup (HostEnqueueFinalizationRegistryCleanupJob, CleanupFinalizationRegistry)

/// CleanupFinalizationRegistry (ES 9.13): for each emptied cell (target 0), in registration order: remove it, then
/// Call(cleanupCallback, undefined, «heldValue»). Cells are looked up afresh after every call (the callback may
/// register / unregister). An abrupt completion stops the loop and is returned (the exception stays set); emptied
/// cells left over re-queue the registry for the next checkpoint. Returns false on exception.
@discardableResult
nonisolated func justFinRegCleanup(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let r = justFinRegRecord(o)
    r.pointee.cleanupPending = false
    let cb = justDupped(r.pointee.cleanup)
    defer { justFree(h, cb) }
    @inline(__always) func firstEmptied(from s: Int) -> Int {
        var k = s
        while k < Int(r.pointee.count) { if r.pointee.cells.unsafelyUnwrapped[k].target == 0 { return k }; k += 1 }
        return -1
    }
    var i = firstEmptied(from: 0)
    while i >= 0 {
        let held = justFinRegTakeCell(h, o, i)
        let res = justCall1(h, cb, .undefined, held)
        justFree(h, held)
        if res.isException {
            if firstEmptied(from: 0) >= 0 { justWeakQueueCleanup(h, o) }
            return false
        }
        justFree(h, res)
        // Usually the next emptied cell is at or after `i`; a callback that unregistered earlier cells shifted
        // them down, so a miss rescans once from the start.
        i = firstEmptied(from: i)
        if i < 0 { i = firstEmptied(from: 0) }
    }
    return true
}

/// The host job body: w1 = the registry (borrowed; the ring frees it after the call).
nonisolated let justFinRegCleanupJob: JustHostJobFn = { hp, w1, _, _ in
    let v = JustValue(bits: w1)
    guard v.isObj, v.objPtr.pointee.classID == JustClass.finalizationRegistry.rawValue else { return }
    justFinRegCleanup(justHeap(hp), v.objPtr)
}

/// The checkpoint's last step (Runtime/Jobs.swift): one cleanup job per queued registry, in the order the registries
/// were queued, each in the realm of its cleanup callback. The queue's references move into the jobs.
nonisolated func justFinRegScheduleCleanups(_ h: JustHeapPtr) {
    if !justWeakHasPendingCleanup(h) { return }
    var regs: [JustValue] = []
    while true {
        let v = justWeakTakePendingCleanup(h)
        if v.isUndefined { break }
        regs.append(v)
    }
    let fnBits = UInt64(UInt(bitPattern: unsafeBitCast(justFinRegCleanupJob, to: UnsafeRawPointer.self)))
    for v in regs.reversed() {
        let cb = justFinRegRecord(v.objPtr).pointee.cleanup
        justEnqueue(h, .host, realmOf: cb, JustValue(bits: fnBits), v)
    }
}

// MARK: - Families

nonisolated let justWeakRefFamily = JustFamily(
    protoSlot: .weakRefProto, ctorSlot: .weakRefCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .weakRef,
    ctor: (name: "WeakRef", len: 1, fn: justWeakRefConstruct, flags: [.constructor]), globalName: .name("WeakRef"),
    statics: [],
    protoMembers: [
        .method(.name("deref"), len: 0, justWeakRefDeref),
        .link(.name("constructor"), .weakRefCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("WeakRef"), attrs: [.c]),
    ], species: false)

nonisolated let justFinalizationRegistryFamily = JustFamily(
    protoSlot: .finalizationRegistryProto, ctorSlot: .finalizationRegistryCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .finalizationRegistry,
    ctor: (name: "FinalizationRegistry", len: 1, fn: justFinRegConstruct, flags: [.constructor]),
    globalName: .name("FinalizationRegistry"),
    statics: [],
    protoMembers: [
        .method(.name("register"), len: 2, justFinRegRegister),
        .method(.name("unregister"), len: 1, justFinRegUnregister),
        .link(.name("constructor"), .finalizationRegistryCtor, attrs: [.w, .c]),
        .constant(.atom(JA.symToStringTag), .string("FinalizationRegistry"), attrs: [.c]),
    ], species: false)
