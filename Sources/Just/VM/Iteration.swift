// Iteration.swift — CORE-19: for-in (the shape's enumerable-key cache, D26), for-of (the iterator protocol,
// IteratorClose on break / return / throw) and IterableToList.
//
// A loop's state lives in two hidden locals of the frame (s, s+1), never in a per-iteration allocation:
//
//   for-of   generic:      s = the iterator object, s+1 = its `next` method (an object)
//            fast array:   s = the array,            s+1 = .int(next index)   (array-iterator protector intact)
//            fast string:  s = the string,           s+1 = .int(next index)   (string-iterator protector intact)
//            closed/done:  both undefined
//   for-in                 s = a forInIterator object (shared key list + index), s+1 = the enumerated object
//
// `forOfNext` / `forInNext` always push one value and jump to their target when done (pushing undefined), so the
// stack depth is the same on both paths. IteratorClose on throw costs nothing on the normal path: the loop body
// is a region of kind `iteratorClose` in the code's exception record (VM/Exceptions.swift), and justUnwind calls
// `justIteratorCloseOnThrow` when a throw crosses it. Break / return / continue-to-an-outer-loop emit `forOfClose`.
//
// Fast for-of over an array reads elements in place (holes and dictionary elements through [[Get]]), re-reading
// `length` every step, which is exactly %ArrayIteratorPrototype%.next; it is taken only while the realm's
// array-iterator protector is intact and the array has no own @@iterator. Once the loop has started, the spec's
// iterator record holds the original `next`, so later writes to %ArrayIteratorPrototype%.next do not matter.
//
// Error texts are JavaScriptCore's (probes rt.iterResultNotObject, rt.iterNotObject, rt.iterCloseNotObject,
// tmpl.notIterable*, tmpl.iterNextNotFn, tmpl.iterReturnNotFn, tmpl.forOfUndefined). JSC's " (near '...')" /
// " (evaluating '...')" tails need the source span (CORE-09): the base texts are thrown here.

import Foundation

// MARK: - Protectors (D57)

/// Bits of `JustRealm.protectors` (1 = intact). D57's list, in its order. A fast path tests its bit; the slow path
/// that writes a guarded property (the `guarded` shape flag) clears it with `justProtectorInvalidate`.
nonisolated enum JustProtector {
    static let arraySpecies: UInt32 = 1 << 0
    /// Array.prototype[@@iterator] is %Array.prototype.values%, %ArrayIteratorPrototype%.next is the original, and
    /// neither %ArrayIteratorPrototype% nor %IteratorPrototype% has a `return` method.
    static let arrayIterator: UInt32 = 1 << 1
    static let concatSpreadable: UInt32 = 1 << 2
    /// %Promise.prototype%.constructor is %Promise% (as installed) and %Promise%[@@species] is the original getter
    /// (PERF-PROMISE: `then` skips SpeciesConstructor's Gets).
    static let promiseSpecies: UInt32 = 1 << 3
    static let regexpExec: UInt32 = 1 << 4
    /// String.prototype[@@iterator] and %StringIteratorPrototype%.next are the originals (no `return` either).
    static let stringIterator: UInt32 = 1 << 5
}

@inline(__always) nonisolated func justProtectorIntact(_ h: JustHeapPtr, _ bit: UInt32) -> Bool {
    h.pointee.realm.pointee.protectors & bit != 0
}

/// Clears a protector of the current realm for good (fast paths stop taking it).
nonisolated func justProtectorInvalidate(_ h: JustHeapPtr, _ bit: UInt32) {
    h.pointee.realm.pointee.protectors &= ~bit
}

/// The guarded-write hook for the iteration protectors: a write, define or delete of `atom` on `o`, in whichever realm
/// `o` is an intrinsic of. Reached through `justGuardedWrite` from the property paths (Props `justGuardCheck`, the
/// VM's put miss) when `o`'s shape has the `guarded` flag, which `justGuardIterationHolders` sets on the holders.
nonisolated func justIterationProtectorWrite(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) {
    if atom == JA.constructor || atom == JA.symSpecies { justPromiseProtectorWrite(h, o); return }
    let sym = atom == JA.symIterator
    guard sym || atom == JA.next || atom == JA.return_ else { return }
    for k in 0..<256 {
        guard let r = h.pointee.realms[k] else { continue }
        @inline(__always) func isIntrinsic(_ i: JustIntrinsic) -> Bool {
            let v = r.pointee.intrinsics[Int(i.rawValue)]
            return v.isObj && v.objPtr == o
        }
        var clear: UInt32 = 0
        if sym {
            if isIntrinsic(.arrayProto) { clear |= JustProtector.arrayIterator }
            if isIntrinsic(.stringProto) { clear |= JustProtector.stringIterator }
        } else {
            if isIntrinsic(.arrayIteratorProto) { clear |= JustProtector.arrayIterator }
            if isIntrinsic(.stringIteratorProto) { clear |= JustProtector.stringIterator }
            if atom == JA.return_ && isIntrinsic(.iteratorProto) { clear |= JustProtector.arrayIterator | JustProtector.stringIterator }
        }
        r.pointee.protectors &= ~clear
    }
}

/// PERF-PROMISE: `constructor` / @@species written on a guarded holder: clears `promiseSpecies` in every realm
/// whose %Promise.prototype% or %Promise% `o` is.
nonisolated private func justPromiseProtectorWrite(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    for k in 0..<256 {
        guard let r = h.pointee.realms[k] else { continue }
        let pp = r.pointee.intrinsics[Int(JustIntrinsic.promiseProto.rawValue)]
        let pc = r.pointee.intrinsics[Int(JustIntrinsic.promiseCtor.rawValue)]
        if (pp.isObj && pp.objPtr == o) || (pc.isObj && pc.objPtr == o) { r.pointee.protectors &= ~JustProtector.promiseSpecies }
    }
}

/// The out-of-line half of `justGuardCheck`: `o` is a protector holder and `atom` is about to change on it
/// (`justObjectSetProto` passes `return` for a new [[Prototype]]: it may answer `next` / `return`).
@inline(never) nonisolated func justGuardedWrite(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) {
    justIterationProtectorWrite(h, o, atom)
}

/// Puts the iteration protectors' holders of the current realm on guarded shapes (end of `justInstallBuiltins`):
/// Array.prototype, String.prototype, %ArrayIteratorPrototype%, %StringIteratorPrototype%, %IteratorPrototype%.
nonisolated func justGuardIterationHolders(_ h: JustHeapPtr) {
    for i in [JustIntrinsic.arrayProto, .stringProto, .arrayIteratorProto, .stringIteratorProto, .iteratorProto,
              .promiseProto, .promiseCtor] {   // PERF-PROMISE: promiseSpecies holders
        if let o = justIntrinsicObject(h, i) { justObjectGuard(h, o) }
    }
}

/// `proto` answers @@iterator with `original` (a data property), or — until the family that installs it lands —
/// nothing on the chain answers @@iterator at all (the engine's built-in iteration is the only one).
nonisolated private func justIteratorMethodIsOriginal(_ h: JustHeapPtr, _ proto: UnsafeMutablePointer<JustObject>?,
                                                      _ original: JustIntrinsic) -> Bool {
    justIteratorMethodIs(h, proto, missingIntrinsic: original) { v in let o = justIntrinsic(h, original); return o.isObj && v.bits == o.bits }
}

/// Walk the prototype chain for @@iterator. Bare realms can use built-in array iteration until the intrinsic is installed.
nonisolated private func justIteratorMethodIs(_ h: JustHeapPtr, _ proto: UnsafeMutablePointer<JustObject>?,
                                              missingIntrinsic: JustIntrinsic? = nil, _ isOriginal: (JustValue) -> Bool) -> Bool {
    var p = proto
    while let q = p {
        let s = q.pointee.shape
        if s.pointee.flags & JustShapeFlags.hasLazy != 0 || q.pointee.flags & JustObjFlags.membersPending != 0 { return false }
        // The String exotic class (BLT-18) answers only index keys and `length` itself: symbol keys are ordinary.
        if justClassIsExotic(h, q.pointee.classID) && q.pointee.classID != JustClass.string.rawValue { return false }
        let i = justShapeFind(s, JA.symIterator)
        if i >= 0 {
            if UInt32(justShapePropFlags(s, i)) & JP.kindMask != JP.kindData { return false }
            return isOriginal(justSlot(q, Int(i)).pointee)
        }
        p = s.pointee.proto
    }
    if let missingIntrinsic { return justIntrinsic(h, missingIntrinsic).isUndefined }
    return true
}

/// The array-iterator fast path applies to `o`: an Array whose @@iterator is the original values().
@inline(__always) nonisolated func justArrayIterFast(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    guard o.pointee.classID == JustClass.array.rawValue, justProtectorIntact(h, JustProtector.arrayIterator) else { return false }
    return justArrayIterFastSlow(h, o)
}
@inline(never) nonisolated private func justArrayIterFastSlow(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let s = o.pointee.shape
    if s != h.pointee.realm.pointee.arrayShape && justShapeFind(s, JA.symIterator) >= 0 { return false }
    return justIteratorMethodIsOriginal(h, s.pointee.proto, .arrayProtoValues)
}

/// The string-iterator fast path applies to the primitive string `v`: String.prototype[@@iterator] is BLT-20's
/// native (identified by its function, it has no intrinsic slot) or, in a realm without the family, absent.
@inline(__always) nonisolated func justStringIterFast(_ h: JustHeapPtr) -> Bool {
    guard justProtectorIntact(h, JustProtector.stringIterator) else { return false }
    guard let sp = justIntrinsicObject(h, .stringProto) else { return true }
    return justIteratorMethodIs(h, sp) { justIsNativeFn($0, justStringIteratorFn) }
}

// MARK: - Error texts

/// JSC's "<v> is not iterable": an object (callable or not) is "{}", a number "number", a boolean its value,
/// anything else "value" (captured: tmpl.notIterable*).
nonisolated func justJscNotIterableText(_ v: JustValue) -> String {
    let d: String
    if v.isObj { d = "{}" }
    else if v.isNumber { d = "number" }
    else if v.isBool { d = v.bits == JustValue.trueValue.bits ? "true" : "false" }
    else { d = "value" }
    return d + " is not iterable"
}

// MARK: - The iterator protocol (generic)

/// GetIterator(v, sync) into the record slots p[0] (iterator), p[1] (next). `v` borrowed. false = exception.
@inline(never) nonisolated private func justGetIteratorGeneric(_ h: JustHeapPtr, _ v: JustValue, _ p: UnsafeMutablePointer<JustValue>,
                                                               appended: Bool = false) -> Bool {
    let m = justGetV(h, v, JA.symIterator)              // undefined / null: "undefined is not an object"
    if m.isException { return false }
    guard justIsCallable(h, m) else {
        justFree(h, m)
        _ = justThrow(h, .typeError, justJscNotIterableText(v))
        return false
    }
    let it = justCall(h, m, v, nil, 0)
    justFree(h, m)
    if it.isException { return false }
    guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
    let next = justGet(h, it.objPtr, JA.next)
    if next.isException { justFree(h, it); return false }
    // IteratorStep calls `next` before anything else can observe the record: a non-callable one fails here.
    guard justIsCallable(h, next) else {
        justFree(h, it)
        // PARSE-24: completed from the for-of head / pattern (the open's alternate span): "(near '...x of o...')".
        if appended { _ = justThrowAppended(h, .typeError, justJscNotAFunctionBase(h, next), JustAppender.iteratorNext, next) }
        else { _ = justThrowNotCallable(h, next) }   // natives (Array.from, Promise.all, …): the base text
        justFree(h, next)
        return false
    }
    p.pointee = it
    (p + 1).pointee = next
    return true
}

/// IteratorStep + IteratorValue on a generic record. 1: `out` = the value (owned); 0: done; -1: exception.
@inline(never) nonisolated private func justIteratorStepGeneric(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>,
                                                                _ out: UnsafeMutablePointer<JustValue>) -> Int32 {
    let it = p.pointee, nf = (p + 1).pointee
    // PERF-OBJ: a generator whose `next` is the intrinsic %GeneratorPrototype%.next (same realm) resumes directly:
    // the {value, done} object the native would make is never seen by anyone, so it is not made.
    if it.isObj, it.objPtr.pointee.classID == JustClass.generator.rawValue, nf.isObj,
       nf.objPtr.pointee.realm == h.pointee.realmIndex, justIsNativeFn(nf, justGeneratorResumeNative),
       UInt8(truncatingIfNeeded: justMagic(UnsafeMutableRawPointer(nf.objPtr))) == JustResumeMode.next {
        let g = it.objPtr
        let rec = justSuspendRecord(g)
        let st = rec.pointee.state
        if st == JustGenState.suspendedStart || st == JustGenState.suspendedYield {
            let v = justSuspendResume(h, g, rec, .undefined, JustResumeMode.next)
            if v.isException {
                if rec.pointee.state == JustGenState.executing { rec.pointee.state = JustGenState.completed }
                return -1
            }
            if rec.pointee.state == JustGenState.suspendedYield {
                if rec.pointee.rawYield { rec.pointee.rawYield = false; return justIteratorStepResult(h, v, out) }
                out.pointee = v
                return 1
            }
            rec.pointee.state = JustGenState.completed
            justFree(h, v)
            return 0
        }
    }
    // PERF-MAPSET: a Map / Set iterator whose `next` is the intrinsic one (same realm) steps its table directly: the
    // {value, done} object is never seen by anyone, so it is not made. The value is what justColIterNext would give.
    if it.isObj, nf.isObj, nf.objPtr.pointee.realm == h.pointee.realmIndex {
        let cid = it.objPtr.pointee.classID
        if cid == JustClass.mapIterator.rawValue || cid == JustClass.setIterator.rawValue,
           justIsNativeFn(nf, justColIterNext),
           (justMagic(UnsafeMutableRawPointer(nf.objPtr)) != 0) == (cid == JustClass.setIterator.rawValue) {
            guard let e = justMapIteratorNext(h, it.objPtr) else { return 0 }
            out.pointee = justColIterValue(h, it.objPtr, e, isSet: cid == JustClass.setIterator.rawValue)
            return 1
        }
    }
    return justIteratorStepResult(h, justCall(h, nf, it, nil, 0), out)
}

/// IteratorStep's tail: `r` (owned) is the `next` result: done / value read off it.
@inline(__always) nonisolated private func justIteratorStepResult(_ h: JustHeapPtr, _ r: JustValue,
                                                                 _ out: UnsafeMutablePointer<JustValue>) -> Int32 {
    if r.isException { return -1 }
    guard r.isObj else { justFree(h, r); _ = justThrow(h, .typeError, .iteratorResultNotObject); return -1 }
    defer { justFree(h, r) }
    let d = justIterResultGet(h, r.objPtr, JA.done)
    if d.isException { return -1 }
    let done = justToBoolean(d)
    justFree(h, d)
    if done { return 0 }
    let v = justIterResultGet(h, r.objPtr, JA.value)
    if v.isException { return -1 }
    out.pointee = v
    return 1
}

/// PERF-OBJ: [[Get]] of `done` / `value` on an iterator result: an own data property of a plain object is read off
/// its slot (what the ordinary [[Get]] answers, no JS); anything else goes through justGet.
@inline(__always) nonisolated private func justIterResultGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                             _ a: JustAtom) -> JustValue {
    let lazy = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending
    let s = o.pointee.shape
    if o.pointee.classID == JustClass.object.rawValue, o.pointee.flags & lazy == 0,
       s.pointee.flags & JustShapeFlags.hasLazy == 0 {
        let i = justShapeFind(s, a)
        if i >= 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData { return justDupped(justSlot(o, Int(i)).pointee) }
    }
    return justGet(h, o, a)
}

/// The string's code point at `i` (owned, 1 or 2 units) and the index after it.
@inline(never) nonisolated private func justStringCodePointAt(_ h: JustHeapPtr, _ s: JustValue, _ i: Int) -> (JustValue, Int) {
    let u = justStringUnits(h, s)
    let c = u[i]
    if c >= 0xD800 && c <= 0xDBFF && i + 1 < u.count {
        let d = u[i + 1]
        if d >= 0xDC00 && d <= 0xDFFF { return (justSubstring(h, s, i, i + 2), i + 2) }
    }
    return (justCharString(h, c), i + 1)
}

/// The array iterator's step at index `i`: 1 with `out` = element i (owned), 0 past `length`, -1 exception.
@inline(__always) nonisolated private func justArrayStep(_ h: JustHeapPtr, _ a: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                                         _ out: UnsafeMutablePointer<JustValue>) -> Int32 {
    if i >= a.pointee.u32 { return 0 }
    let f = justElemFastGet(a, i)
    if !f.isUninitialized { justDup(f); out.pointee = f; return 1 }
    let v = justGetIndex(h, a, i)                       // a hole or dictionary element: [[Get]] (proto, getters)
    if v.isException { return -1 }
    out.pointee = v
    return 1
}

// MARK: - for-of (the VM ops)

/// `forOfStart`: GetIterator(v) into the slots p[0], p[1] (their old contents released). `v` consumed.
@inline(never) nonisolated func justForOfStart(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ v: JustValue,
                                               appended: Bool = false) -> Bool {
    let o0 = p.pointee, o1 = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    justFree(h, o0); justFree(h, o1)
    if v.isObj, justArrayIterFast(h, v.objPtr) { p.pointee = v; (p + 1).pointee = .int(0); return true }
    if v.isString, justStringIterFast(h) { p.pointee = v; (p + 1).pointee = .int(0); return true }
    let ok = justGetIteratorGeneric(h, v, p, appended: appended)
    justFree(h, v)
    return ok
}

/// `forOfNext`'s slow half (everything but a dense array element): 1 value in `out`, 0 done (slots cleared), -1 exception.
@inline(never) nonisolated func justForOfStep(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ out: UnsafeMutablePointer<JustValue>) -> Int32 {
    let it = p.pointee, st = (p + 1).pointee
    var r: Int32
    if st.isInt {
        let i = UInt32(bitPattern: st.int32)
        if it.isObj {
            r = justArrayStep(h, it.objPtr, i, out)
            if r == 1 { (p + 1).pointee = .int(Int32(bitPattern: i &+ 1)) }
        } else {
            if Int(i) >= justStringLength(it) { r = 0 }
            else {
                let (v, n) = justStringCodePointAt(h, it, Int(i))
                out.pointee = v
                (p + 1).pointee = .int(Int32(n))
                r = 1
            }
        }
    } else if it.isObj {
        r = justIteratorStepGeneric(h, p, out)
    } else {
        r = 0                                            // already done / closed
    }
    if r == 0 {
        p.pointee = .undefined; (p + 1).pointee = .undefined
        justFree(h, it); justFree(h, st)
    }
    return r
}

/// `forOfClose`: IteratorClose(record, normal completion). The slots are cleared first (a throw from `return`
/// must not close the iterator again when it crosses the loop's own region). false = exception.
@inline(never) nonisolated func justForOfClose(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, appended: Bool = false) -> Bool {
    let it = p.pointee, st = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    defer { justFree(h, it); justFree(h, st) }
    guard it.isObj, !st.isInt else { return true }      // fast arrays / strings: no `return` (the protector)
    let m = justGetV(h, it, JA.return_)
    if m.isException { return false }
    if m.isUndefinedOrNull { return true }
    guard justIsCallable(h, m) else {   // PARSE-24: the op's error is completed from the for-of head / array pattern
        if appended { _ = justThrowAppended(h, .typeError, justJscNotAFunctionBase(h, m), JustAppender.iteratorNext, m) }
        else { _ = justThrowNotCallable(h, m) }
        justFree(h, m); return false
    }
    let r = justCall(h, m, it, nil, 0)
    justFree(h, m)
    if r.isException { return false }
    defer { justFree(h, r) }
    guard r.isObj else { _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
    return true
}

/// IteratorClose(record, throw completion), from justUnwind: the pending (catchable) exception stays the one that
/// propagates; whatever `return` lookup or call throws is dropped — unless it is a termination, which wins.
@inline(never) nonisolated func justIteratorCloseOnThrow(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>) {
    let it = p.pointee, st = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    defer { justFree(h, it); justFree(h, st) }
    guard it.isObj, !st.isInt else { return }
    guard let exc = justTakeCatchableException(h) else { return }
    let m = justGetV(h, it, JA.return_)
    if !m.isException && !m.isUndefinedOrNull && justIsCallable(h, m) {
        let r = justCall(h, m, it, nil, 0)
        if !r.isException { justFree(h, r) }
    }
    if !m.isException { justFree(h, m) }
    if h.pointee.exceptionUncatchable { justFree(h, exc); return }
    justFree(h, justTakeException(h))
    h.pointee.exception = exc
}

// MARK: - for-in

/// b of a forInIterator: the next index (low 32 bits) and flags for cached or proxy key lists.
nonisolated private let justForInCachedBit: UInt64 = 1 << 63
nonisolated private let justForInProxyBit: UInt64 = 1 << 62

/// Small open-addressing set of atoms (the keys already seen while walking the prototype chain).
nonisolated private struct JustAtomSet {
    var slots: UnsafeMutablePointer<JustAtom>
    var mask: Int
    var count = 0
    init(_ n: Int) {
        var c = 16; while c < n * 2 { c <<= 1 }
        slots = .allocate(capacity: c); slots.initialize(repeating: JA.null, count: c); mask = c - 1
    }
    /// Adds `a`; false when it was there already.
    mutating func insert(_ a: JustAtom) -> Bool {
        if (count + 1) * 2 > mask + 1 { grow() }
        let i = slot(a)
        if slots[i] == a { return false }
        slots[i] = a; count += 1
        return true
    }
    func contains(_ a: JustAtom) -> Bool { slots[slot(a)] == a }
    private func slot(_ a: JustAtom) -> Int {
        var i = Int(truncatingIfNeeded: a &* 0x9E37_79B1) & mask
        while slots[i] != JA.null && slots[i] != a { i = (i + 1) & mask }
        return i
    }
    mutating func grow() {
        let old = slots, oc = mask + 1
        let nc = oc * 2
        slots = .allocate(capacity: nc); slots.initialize(repeating: JA.null, count: nc); mask = nc - 1; count = 0
        for k in 0..<oc where old[k] != JA.null { _ = insert(old[k]) }
        old.deallocate()
    }
    func free() { slots.deallocate() }
}

/// EnumerateObjectProperties(o) for objects the cache does not cover: own enumerable string keys in
/// [[OwnPropertyKeys]] order, then each prototype's, a key visited once (a non-enumerable own key still shadows
/// the prototypes' one). The list is built once, at the start. An ordinary chain also checks for deletion at each step.
@inline(never) nonisolated private func justForInKeysGeneric(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                            hasProxy: inout Bool) -> UnsafeMutablePointer<JustKeyList>? {
    var out = JustValueList(ptr: nil, count: 0, cap: 0)
    var seen = JustAtomSet(16)
    defer { seen.free() }
    // Keep the order given by a proxy for names that are actually enumerable on its prototype.
    // Trap keys with neither an own nor an inherited enumerable descriptor are dropped below.
    var inheritedCandidates: [JustAtom: Int] = [:]
    var unconfirmedPositions: Set<Int> = []
    var cur: JustValue = justDupped(.obj(o))
    var depth = 0
    while cur.isObj {
        let q = cur.objPtr
        let isProxy = q.pointee.classID == JustClass.proxy.rawValue
        hasProxy = hasProxy || isProxy
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        if !justOwnKeys(h, q, .strings, &keys) { justListFree(h, &keys); justListFree(h, &out); justFree(h, cur); return nil }
        for k in 0..<keys.count {
            let kv = keys.ptr.unsafelyUnwrapped[k]
            let a = justToPropertyKey(h, kv)
            guard !seen.contains(a) else { continue }
            var d = JustPropDesc()
            let g = justGetOwn(h, q, a, &d)
            if g < 0 { justListFree(h, &keys); justListFree(h, &out); justFree(h, cur); return nil }
            let en = d.flags & JP.enumerable != 0
            justFreePropDesc(h, &d)
            if g > 0 {
                _ = seen.insert(a)
                if let position = inheritedCandidates.removeValue(forKey: a) {
                    if en { unconfirmedPositions.remove(position) }
                } else if en {
                    justListAppend(h, &out, justDupped(kv))
                }
            } else if isProxy && inheritedCandidates[a] == nil {
                inheritedCandidates[a] = out.count
                unconfirmedPositions.insert(out.count)
                justListAppend(h, &out, justDupped(kv))
            }
        }
        justListFree(h, &keys)
        let next = justGetPrototypeOf(h, q)
        justFree(h, cur)
        if next.isException { justListFree(h, &out); return nil }
        cur = next
        depth += 1
        if depth > 100_000 { break }                      // a proxy chain that never ends
    }
    justFree(h, cur)
    if !unconfirmedPositions.isEmpty, let keys = out.ptr {
        var count = 0
        for i in 0..<out.count {
            if unconfirmedPositions.contains(i) {
                justFree(h, keys[i])
            } else {
                keys[count] = keys[i]
                count += 1
            }
        }
        out.count = count
    }
    let l = justNewKeyList(h, out.ptr.map { UnsafePointer($0) }, out.count, consume: true)
    out.ptr?.deallocate()
    return l
}

/// `forInStart`: p[0] = the key iterator (undefined: nothing to visit), p[1] = ToObject(v). `v` consumed.
@inline(never) nonisolated func justForInStart(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ v: JustValue) -> Bool {
    let o0 = p.pointee, o1 = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    justFree(h, o0); justFree(h, o1)
    if v.isUndefinedOrNull { return true }
    let ov = justToObject(h, v)
    justFree(h, v)
    if ov.isException { return false }
    let o = ov.objPtr
    if o.pointee.classID != JustClass.string.rawValue, let c = justEnumCache(h, o), justEnumCacheValidForIn(h, c, o) {
        // PERF-FORIN: the iterator on the null-prototype root directly (justNewForInIterator's shape, which it
        // finds through the rootShapes dictionary on every loop).
        let l = justEnumCacheKeys(c)
        justKeyListRetain(l)
        let it = justNewObjectOnShape(h, h.pointee.realm.pointee.nullRoot, classID: JustClass.forInIterator.rawValue)
        it.pointee.a = UInt64(UInt(bitPattern: l)); it.pointee.b = justForInCachedBit
        p.pointee = .obj(it); (p + 1).pointee = ov
        return true
    }
    var hasProxy = false
    guard let l = justForInKeysGeneric(h, o, hasProxy: &hasProxy) else { justFree(h, ov); return false }
    let it = justNewForInIterator(h, proto: nil, list: l)
    if hasProxy { it.objPtr.pointee.b = justForInProxyBit }
    justKeyListRelease(h, l)                             // the iterator holds it
    p.pointee = it; (p + 1).pointee = ov
    return true
}

/// The next key still present, from index `i` of `l`: 1 with `out` (owned), 0 done, -1 exception.
@inline(never) nonisolated private func justForInStepChecked(_ h: JustHeapPtr, _ it: UnsafeMutablePointer<JustObject>,
                                                             _ o: UnsafeMutablePointer<JustObject>, _ out: UnsafeMutablePointer<JustValue>) -> Int32 {
    let l = justPayload(it, JustKeyList.self)
    let keys = justKeyListKeys(l)
    var i = Int(UInt32(truncatingIfNeeded: it.pointee.b))
    if it.pointee.b & justForInProxyBit != 0, i < Int(l.pointee.count) {
        // Own-key and descriptor traps supplied these names. [[HasProperty]] is a separate operation.
        out.pointee = justDupped(keys[i])
        it.pointee.b &+= 1
        return 1
    }
    let flag = it.pointee.b & justForInCachedBit
    while i < Int(l.pointee.count) {
        let k = keys[i]
        i += 1
        it.pointee.b = UInt64(i) | flag
        let a = justToPropertyKey(h, k)
        // A String wrapper's indices are its own, read-only (the String exotic object, until BLT-18 makes it one).
        if o.pointee.classID == JustClass.string.rawValue, justAtomIsIndex(a), justBoxedValue(o).isString,
           Int(justAtomIndex(a)) < justStringLength(justBoxedValue(o)) { justDup(k); out.pointee = k; return 1 }
        // A key deleted before its turn is not visited, nor one that is no longer enumerable (jsc).
        let r = justForInStillEnumerable(h, o, a)
        if r < 0 { return -1 }
        if r > 0 { justDup(k); out.pointee = k; return 1 }
    }
    return 0
}

/// JSC's hasEnumerableProperty for a key listed at the loop's start: the first [[GetOwnProperty]] hit along the
/// prototype chain decides, and the key is visited only while that property is enumerable (so a key deleted from
/// the object but still inherited is visited; one made non-enumerable, or newly shadowed by a non-enumerable
/// property, is not). 1 visit, 0 skip, -1 exception.
@inline(never) nonisolated private func justForInStillEnumerable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> Int32 {
    var cur: JustValue = justDupped(.obj(o))
    var depth = 0
    while cur.isObj {
        let q = cur.objPtr
        var d = JustPropDesc()
        let g = justGetOwn(h, q, a, &d)
        if g < 0 { justFree(h, cur); return -1 }
        let en = d.flags & JP.enumerable != 0
        justFreePropDesc(h, &d)
        if g > 0 { justFree(h, cur); return en ? 1 : 0 }
        let next = justGetPrototypeOf(h, q)
        justFree(h, cur)
        if next.isException { return -1 }
        cur = next
        depth += 1
        if depth > 100_000 { break }                      // a proxy chain that never ends
    }
    justFree(h, cur)
    return 0
}

/// `forInNext`: 1 key in `out`, 0 done (slots cleared), -1 exception.
@inline(__always) nonisolated func justForInStep(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>, _ out: UnsafeMutablePointer<JustValue>) -> Int32 {
    let itv = p.pointee
    if itv.isObj {
        let it = itv.objPtr
        let l = justPayload(it, JustKeyList.self)
        let b = it.pointee.b
        let i = Int(UInt32(truncatingIfNeeded: b))
        if i < Int(l.pointee.count) {
            let o = (p + 1).pointee.objPtr
            // The object still has the shape whose cached list this is: every key is still there.
            if b & justForInCachedBit != 0, let c = o.pointee.shape.pointee.enumCache, justEnumCacheKeys(c) == l {
                let k = justKeyListKeys(l)[i]
                justDup(k); out.pointee = k
                it.pointee.b = b &+ 1
                return 1
            }
            let r = justForInStepChecked(h, it, o, out)
            if r != 0 { return r }
        }
    }
    justForInDone(h, p)
    return 0
}
@inline(never) nonisolated private func justForInDone(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>) {
    let a = p.pointee, b = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    justFree(h, a); justFree(h, b)
}

// MARK: - IterableToList (builtins: spread, Array.from, Set/Map constructors, Promise combinators, …)

/// IteratorToList(GetIterator(iterable, sync)): appends the values (owned) to `out`. On an exception, `out` is left
/// as it was on entry and false is returned. Fast for arrays / strings under their protectors.
nonisolated func justIterableToListImpl(_ h: JustHeapPtr, _ iterable: JustValue, _ out: inout JustValueList) -> Bool {
    let n0 = out.count
    func fail() -> Bool {
        while out.count > n0 { out.count -= 1; justFree(h, out.ptr.unsafelyUnwrapped[out.count]) }
        return false
    }
    var v = JustValue.undefined
    if iterable.isObj, justArrayIterFast(h, iterable.objPtr) {
        let a = iterable.objPtr
        var i: UInt32 = 0
        while true {
            let r = justArrayStep(h, a, i, &v)
            if r < 0 { return fail() }
            if r == 0 { return true }
            justListAppend(h, &out, v)
            i &+= 1
        }
    }
    if iterable.isString, justStringIterFast(h) {
        var i = 0
        let n = justStringLength(iterable)
        while i < n {
            let (cp, j) = justStringCodePointAt(h, iterable, i)
            justListAppend(h, &out, cp); i = j
        }
        return true
    }
    var rec: (JustValue, JustValue) = (.undefined, .undefined)
    return withUnsafeMutableBytes(of: &rec) { raw -> Bool in
        let p = raw.baseAddress!.assumingMemoryBound(to: JustValue.self)
        guard justGetIteratorGeneric(h, iterable, p) else { return fail() }
        defer { justFree(h, p.pointee); justFree(h, (p + 1).pointee) }
        while true {
            let r = justIteratorStepGeneric(h, p, &v)
            if r < 0 { return fail() }
            if r == 0 { return true }
            justListAppend(h, &out, v)
        }
    }
}

// MARK: - The VM arm (CORE-19)

/// Runs one iteration op at `ip` with the operand stack top `sp`; publishes h.vmSP/h.vmFP for re-entry.
/// Returns the new stack top and the ip advance (0 = unwind: ip stays at the op, operands as the op found them).
///   forInStart / forOfStart s     pop v; start (on a throw the slot is re-pushed as undefined for the unwinder)
///   forInNext / forOfNext s T     push the next key/value; done: push undefined, advance by T
///   forOfClose s                  IteratorClose, normal completion
@inline(never)
nonisolated func justIterationOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                 _ locs: UnsafeMutablePointer<JustValue>,
                                 _ sp: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    // The two per-iteration fast paths, kept a leaf (no calls, no frame): everything else tail-calls the slow half.
    let p = locs + Int(ip[1])
    let op = ip[0]
    if op == Int32(JOp.forOfNext.rawValue) {
        let st = (p + 1).pointee
        if st.isInt, p.pointee.isObj {
            // A fast array: the element in place (holes / dictionary elements / past length: the slow half).
            let a = p.pointee.objPtr
            let i = UInt32(bitPattern: st.int32)
            if i < a.pointee.u32 {
                let v = justElemFastGet(a, i)
                if !v.isUninitialized {
                    justDup(v); sp.pointee = v
                    (p + 1).pointee = .int(Int32(bitPattern: i &+ 1))
                    return (sp + 1, 3)
                }
            }
        }
    } else if op == Int32(JOp.forInNext.rawValue), p.pointee.isObj {
        // The object still has the shape whose cached key list this is: every key is still there.
        let it = p.pointee.objPtr
        let b = it.pointee.b
        let l = justPayload(it, JustKeyList.self)
        let i = Int(UInt32(truncatingIfNeeded: b))
        if b & justForInCachedBit != 0, i < Int(l.pointee.count),
           let c = (p + 1).pointee.objPtr.pointee.shape.pointee.enumCache, justEnumCacheKeys(c) == l {
            let k = justKeyListKeys(l)[i]
            justDup(k); sp.pointee = k
            it.pointee.b = b &+ 1
            return (sp + 1, 3)
        }
    }
    return justIterationOpSlow(h, fp, ip, locs, sp)
}

@inline(never)
nonisolated private func justIterationOpSlow(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                                             _ locs: UnsafeMutablePointer<JustValue>,
                                             _ sp0: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    var sp = sp0
    let p = locs + Int(ip[1])
    let op = ip[0]
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1
    switch unsafeBitCast(UInt8(truncatingIfNeeded: op), to: JOp.self) {
    case .forInStart, .forOfStart:
        sp -= 1
        h.pointee.vmSP = sp
        let ok = op == Int32(JOp.forOfStart.rawValue) ? justForOfStart(h, p, sp.pointee, appended: true) : justForInStart(h, p, sp.pointee)
        if !ok { sp.pointee = .undefined; return (sp + 1, 0) }   // the operand was consumed
        return (sp, 2)
    case .forOfNext, .forInNext:
        let r = op == Int32(JOp.forOfNext.rawValue) ? justForOfStep(h, p, sp) : justForInStep(h, p, sp)
        if r < 0 { return (sp, 0) }
        if r == 0 { sp.pointee = .undefined; return (sp + 1, Int(ip[2])) }
        return (sp + 1, 3)
    case .forOfClose:
        return (sp, justForOfClose(h, p, appended: true) ? 2 : 0)
    default:
        return (sp, 0)
    }
}
