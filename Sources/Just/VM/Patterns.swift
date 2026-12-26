// Patterns.swift — PARSE-18: the runtime half of destructuring, spread, rest and the parameter prologue.
//
// ONE op (`JOp.pattern sub a b`), ONE VM arm, this out-of-line helper (the PERF-1 rule: the loop's register
// allocation does not see any of it). The sub-op says what to do; `a` / `b` are its operands:
//
//   iterStep s        [] -> [v]            IteratorStep + IteratorValue on the record in locals s, s+1 (CORE-19's
//                                          layout); done (or a throw) clears the record, so later steps push
//                                          undefined and IteratorClose does nothing (iteratorRecord.[[Done]])
//   iterRest s        [] -> [array]        the remaining values (a rest element)
//   getElem           [o k] -> [v]         GetV(o, ToPropertyKey(k))
//   putElem strict    [o k v] -> []        PutValue(o[ToPropertyKey(k)], v)
//   toKey             [k] -> [key]         ToPropertyKey, as a string / symbol value (computed pattern keys)
//   objCoerce atom    [v] -> [o]           RequireObjectCoercible + ToObject (JSC's "Cannot destructure …" texts)
//   objRest n         [o k1..kn] -> [r]    CopyDataProperties(new object, o, excluded k1..kn)
//   newArray          [] -> [a]
//   arrPush           [a v] -> [a]         CreateDataProperty(a, length, v)
//   arrHole           [a] -> [a]           length + 1 (an elision next to a spread)
//   arrSpread         [a it] -> [a]        append IteratorToList(GetIterator(it)) (JSC's "Spread syntax …" texts)
//   apply mode        call: [f a] / method: [this f a] / construct: [f newTarget a] /
//                     direct eval: [env this nt recv f a] -> [r]
//   arguments n slot  [] -> [args]         n = 0 unmapped; else mapped over locals slot ..< slot + n - 1
//   argOr i           [] -> [v]            argument i, or undefined past the actual count
//   restArgs i        [] -> [array]        arguments i ..< actual count
//   callee            [] -> [f]            the running function (a named function expression's own binding)
//   throwConst        [v] -> (throws)      TypeError "Attempted to assign to readonly property."
//   pushAtom atom     [] -> [key]          an atom's string / symbol value (static keys a rest property excludes)
//   objSpread         [t v] -> [t]         `{...v}` (PARSE-23): CopyDataProperties(t, v, no exclusions); null /
//                                          undefined copy nothing, other primitives go through ToObject
//
// A function that uses these with arguments (`argOr`, `restArgs`, `arguments`) is compiled with argCount 0, so the
// frame's nArgs is the call's actual argument count (no padding).

import Foundation

nonisolated enum JustPatSub {
    static let iterStep: Int32 = 0, iterRest: Int32 = 1, getElem: Int32 = 2, putElem: Int32 = 3, toKey: Int32 = 4
    static let objCoerce: Int32 = 5, objRest: Int32 = 6, newArray: Int32 = 7, arrPush: Int32 = 8, arrHole: Int32 = 9
    static let arrSpread: Int32 = 10, apply: Int32 = 11, arguments: Int32 = 12, argOr: Int32 = 13, restArgs: Int32 = 14
    static let callee: Int32 = 15, throwConst: Int32 = 16, pushAtom: Int32 = 17, objSpread: Int32 = 18
    static let argLen: Int32 = 19, argAt: Int32 = 20, singleSpreadSource: Int32 = 21
    /// `apply` modes.
    static let applyCall: Int32 = 0, applyMethod: Int32 = 1, applyConstruct: Int32 = 2, applyDirectEval: Int32 = 3
}

/// Runs one `pattern` op at `ip` with the operand stack top `sp`. Returns the new top and the ip advance
/// (0 enters a forwarded call or unwinds an exception). On a throw, every slot below the returned top
/// is owned and consumed operands have been replaced by undefined.
@inline(never)
nonisolated func justPatternOp(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>, _ ip: UnsafePointer<Int32>,
                               _ locs: UnsafeMutablePointer<JustValue>,
                               _ sp0: UnsafeMutablePointer<JustValue>) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    var sp = sp0
    let a = ip[2], b = ip[3]
    h.pointee.vmSP = sp; h.pointee.vmFP = fp + 1          // re-entry (iterators, getters, calls) runs above us
    switch ip[1] {
    case JustPatSub.iterStep:
        let p = locs + Int(a)
        let r = justForOfStep(h, p, sp)
        if r < 0 { justPatternDone(h, p); return (sp, 0) }
        if r == 0 { sp.pointee = .undefined }
        return (sp + 1, 4)
    case JustPatSub.iterRest:
        let p = locs + Int(a)
        let arr = justNewArrayObject(h, capacity: 0)
        var v = JustValue.undefined
        while true {
            let r = justForOfStep(h, p, &v)
            if r < 0 { justPatternDone(h, p); justFree(h, .obj(arr)); return (sp, 0) }
            if r == 0 { break }
            _ = justArrayPush(h, arr, v)
        }
        sp.pointee = .obj(arr)
        return (sp + 1, 4)
    case JustPatSub.getElem:
        let o = (sp - 2).pointee, k = (sp - 1).pointee
        let key = justToPropertyKey(h, k)
        if key == JA.null && justHasException(h) { return (sp, 0) }
        let v = justGetV(h, o, key)
        if v.isException { return (sp, 0) }
        justFree(h, o); justFree(h, k)
        sp -= 1
        (sp - 1).pointee = v
        return (sp, 4)
    case JustPatSub.putElem:
        let o = (sp - 3).pointee, k = (sp - 2).pointee, v = (sp - 1).pointee
        let key = justToPropertyKey(h, k)
        if key == JA.null && justHasException(h) { return (sp, 0) }
        (sp - 1).pointee = .undefined                     // consumed by the set
        let r = justSetV(h, o, key, v, flags: b != 0 ? JP.throwFlag : 0)
        if r < 0 { return (sp, 0) }
        justFree(h, o); justFree(h, k)
        return (sp - 3, 4)
    case JustPatSub.toKey:
        let k = (sp - 1).pointee
        if k.isString || k.isSymbol { return (sp, 4) }
        let key = justToPropertyKey(h, k)
        if key == JA.null && justHasException(h) { return (sp, 0) }
        justFree(h, k)
        (sp - 1).pointee = justAtomToValue(h, key)
        return (sp, 4)
    case JustPatSub.objCoerce:
        let v = (sp - 1).pointee
        if v.isObj { return (sp, 4) }
        if v.isUndefinedOrNull {
            let text = a != 0 ? "Cannot destructure property '\(justAtomToSwiftString(h, UInt32(bitPattern: a)))' from null or undefined value"
                              : "Cannot destructure null or undefined value"
            _ = justThrow(h, .typeError, text)
            return (sp, 0)
        }
        let o = justToObject(h, v)
        if o.isException { return (sp, 0) }
        justFree(h, v)
        (sp - 1).pointee = o
        return (sp, 4)
    case JustPatSub.objRest:
        let n = Int(a)
        let src = (sp - 1 - n).pointee
        guard let r = justCopyRest(h, src, sp - n, n) else { return (sp, 0) }
        var q = sp - 1 - n
        while q < sp { justFree(h, q.pointee); q += 1 }
        sp -= n
        (sp - 1).pointee = .obj(r)
        return (sp, 4)
    case JustPatSub.objSpread:
        let v = (sp - 1).pointee
        if !v.isUndefinedOrNull {
            let o = justToObject(h, v)
            if o.isException { return (sp, 0) }
            let ok = justCopyDataProperties(h, (sp - 2).pointee.objPtr, o.objPtr, sp, 0)
            justFree(h, o)
            if !ok { return (sp, 0) }
        }
        justFree(h, v)
        return (sp - 1, 4)
    case JustPatSub.newArray:
        sp.pointee = justNewArray(h, capacity: 0)
        return (sp + 1, 4)
    case JustPatSub.arrPush:
        let arr = (sp - 2).pointee.objPtr
        sp -= 1
        if justArrayPush(h, arr, sp.pointee) < 0 { sp.pointee = .undefined; return (sp + 1, 0) }
        return (sp, 4)
    case JustPatSub.arrHole:
        let arr = (sp - 1).pointee.objPtr
        if justArraySetLength(h, arr, arr.pointee.u32 &+ 1, flags: JP.throwFlag) < 0 { return (sp, 0) }
        return (sp, 4)
    case JustPatSub.arrSpread:
        let arr = (sp - 2).pointee.objPtr
        let it = (sp - 1).pointee
        if !justSpreadInto(h, arr, it) { return (sp, 0) }
        justFree(h, it)
        return (sp - 1, 4)
    case JustPatSub.singleSpreadSource:
        let source = sp[-1]
        if source.isObj && justArrayIterFast(h, source.objPtr), justPackedArrayCount(source) != nil {
            return (sp, 4)
        }
        // The empty array being filled is private. A getter, custom iterator or omitted iterator
        // is observed at the original spread position, with the caller still visible in Error.stack.
        fp.pointee.resumeIP = ip
        let array = justNewArray(h, capacity: 0)
        if !justSpreadInto(h, array.objPtr, source) { justFree(h, array); return (sp, 0) }
        sp[-1] = array
        justFree(h, source)
        return (sp, 4)
    case JustPatSub.apply:
        // A generic spread call can enter a nested VM activation through a native.
        fp.pointee.resumeIP = ip
        return justPatternApply(h, a, sp, single: b != 0)
    case JustPatSub.arguments:
        sp.pointee = justMakeFrameArguments(h, fp, locs, mapping: a, firstParam: b)
        return (sp + 1, 4)
    case JustPatSub.argLen:
        let args = locs[Int(a)]
        let length = args.isUndefined ? JustValue.int(fp.pointee.nArgs) : justGetV(h, args, JA.length)
        if length.isException { return (sp, 0) }
        sp.pointee = length
        return (sp + 1, 4)
    case JustPatSub.argAt:
        let key = (sp - 1).pointee
        if locs[Int(a)].isUndefined, key.isInt, UInt32(bitPattern: key.int32) < UInt32(fp.pointee.nArgs) {
            let v = fp.pointee.argv[Int(key.int32)]
            justDup(v); (sp - 1).pointee = v
            return (sp, 4)
        }
        // An inherited getter can save its receiver or mutate the mapped parameters.
        // All later accesses in this activation must use that same arguments object.
        if locs[Int(a)].isUndefined {
            locs[Int(a)] = justMakeFrameArguments(h, fp, locs, mapping: b, firstParam: a - (b - 1))
        }
        let atom = justToPropertyKey(h, key)
        if atom == JA.null && justHasException(h) { return (sp, 0) }
        let result = justGetV(h, locs[Int(a)], atom)
        if result.isException { return (sp, 0) }
        justFree(h, key); (sp - 1).pointee = result
        return (sp, 4)
    case JustPatSub.argOr:
        if Int(a) < Int(fp.pointee.nArgs) { let v = fp.pointee.argv[Int(a)]; justDup(v); sp.pointee = v }
        else { sp.pointee = .undefined }
        return (sp + 1, 4)
    case JustPatSub.restArgs:
        let argc = Int(fp.pointee.nArgs), i = Int(a)
        sp.pointee = i < argc ? justNewArrayFrom(h, UnsafePointer(fp.pointee.argv + i), argc - i, consume: false)
                              : justNewArray(h, capacity: 0)
        return (sp + 1, 4)
    case JustPatSub.callee:
        if let f = fp.pointee.fn { let v = JustValue.obj(f); justDup(v); sp.pointee = v } else { sp.pointee = .undefined }
        return (sp + 1, 4)
    case JustPatSub.throwConst:
        _ = justThrow(h, .typeError, .readOnlyProperty)
        return (sp, 0)
    case JustPatSub.pushAtom:
        sp.pointee = justAtomToValue(h, UInt32(bitPattern: a))
        return (sp + 1, 4)
    default:
        return (sp, 0)
    }
}

/// Construct one activation's arguments object. For sloppy simple parameters, each live
/// alias refers to its parameter local even if allocation was delayed until a computed read.
private nonisolated func justMakeFrameArguments(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                                _ locs: UnsafeMutablePointer<JustValue>,
                                                mapping: Int32, firstParam: Int32) -> JustValue {
    let argv = UnsafePointer(fp.pointee.argv), argc = Int(fp.pointee.nArgs)
    if mapping == 0 {
        let o = justNewArguments(h, argv, argc)
        justArgumentsProps(h, o.objPtr, argc, callee: nil)
        return o
    }
    let n = min(Int(mapping) - 1, argc)
    let refs = UnsafeMutablePointer<UnsafeMutablePointer<JustVarRef>?>.allocate(capacity: max(n, 1))
    defer { refs.deallocate() }
    for k in 0..<n { refs[k] = justOpenRef(h, fp, locs, firstParam + Int32(k)) }
    let o = justNewMappedArguments(h, argv, argc, UnsafePointer(refs), nMapped: n)
    justArgumentsProps(h, o.objPtr, argc, callee: fp.pointee.fn)
    return o
}

/// The own properties of an arguments object (ES 10.4.4.6 / 10.4.4.7): `length`, @@iterator = %Array.prototype.values%
/// (when that family is installed), `callee` = the function (mapped) or the %ThrowTypeError% accessor (unmapped).
nonisolated func justArgumentsProps(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ argc: Int,
                                            callee: UnsafeMutablePointer<JustObject>?) {
    let wc = JP.writable | JP.configurable
    let values = justIntrinsic(h, .arrayProtoValues)
    let s0 = o.pointee.shape
    if s0.pointee.count == 0, s0.pointee.flags & (JustShapeFlags.isDict | JustShapeFlags.nonExtensible | JustShapeFlags.guarded) == 0 {
        // PERF-SPREAD: a fresh arguments object: the same cached add transitions the defines below take, slots
        // written directly (all inline: at most 3 properties).
        var s = justShapeAdd(h, s0, JA.length, UInt8(wc))
        justSlot(o, 0).pointee = .int(Int32(truncatingIfNeeded: argc))
        var n = 1
        if values.isObj { justDup(values); s = justShapeAdd(h, s, JA.symIterator, UInt8(wc)); justSlot(o, n).pointee = values; n += 1 }
        if let callee {
            let f = JustValue.obj(callee); justDup(f)
            s = justShapeAdd(h, s, JA.callee, UInt8(wc)); justSlot(o, n).pointee = f
        }
        justObjectSetShape(o, s)
        if callee != nil { return }
        let t = justIntrinsic(h, .throwTypeError)
        if t.isObj { justDup(t); justDup(t); _ = justDefineAccessor(h, o, JA.callee, getter: t, setter: t, flags: 0) }
        return
    }
    _ = justDefineValue(h, o, JA.length, .int(Int32(truncatingIfNeeded: argc)), flags: wc)
    if values.isObj { justDup(values); _ = justDefineValue(h, o, JA.symIterator, values, flags: wc) }
    if let callee {
        let f = JustValue.obj(callee); justDup(f)
        _ = justDefineValue(h, o, JA.callee, f, flags: wc)
    } else {
        let t = justIntrinsic(h, .throwTypeError)
        if t.isObj { justDup(t); justDup(t); _ = justDefineAccessor(h, o, JA.callee, getter: t, setter: t, flags: 0) }
    }
}

/// Mark an iterator record done (slots cleared): a throw from `next` / `done` / `value` ends the iteration.
@inline(never) nonisolated private func justPatternDone(_ h: JustHeapPtr, _ p: UnsafeMutablePointer<JustValue>) {
    let x = p.pointee, y = (p + 1).pointee
    p.pointee = .undefined; (p + 1).pointee = .undefined
    justFree(h, x); justFree(h, y)
}

/// The frame's open var ref for local `slot` (created on first use, as a closure capture would).
nonisolated private func justOpenRef(_ h: JustHeapPtr, _ fp: UnsafeMutablePointer<JustFrame>,
                                     _ locs: UnsafeMutablePointer<JustValue>, _ slot: Int32) -> UnsafeMutablePointer<JustVarRef> {
    let pv = locs + Int(slot)
    var r = fp.pointee.openRefs
    while let rr = r, rr.pointee.pvalue != pv { r = rr.pointee.nextOpen }
    if let found = r { return found }
    let ref = justNewVarRef(h, slot, pv)
    ref.pointee.nextOpen = fp.pointee.openRefs
    fp.pointee.openRefs = ref
    return ref
}

/// CopyDataProperties(new object, src, excluded) (ES 7.3.25) for a rest property. `src` is an object (objCoerce ran);
/// `excl` are the excluded keys (string / symbol values, borrowed). nil = exception.
nonisolated private func justCopyRest(_ h: JustHeapPtr, _ src: JustValue, _ excl: UnsafeMutablePointer<JustValue>,
                                      _ n: Int) -> UnsafeMutablePointer<JustObject>? {
    let t = justNewObjectOnShape(h, h.pointee.realm.pointee.objectRoot, classID: 0)
    guard src.isObj else { return t }
    if !justCopyDataProperties(h, t, src.objPtr, excl, n) { justFree(h, .obj(t)); return nil }
    return t
}

/// CopyDataProperties(t, o, excluded = the n string / symbol values at `excl`): o's own enumerable string and symbol
/// keys in [[OwnPropertyKeys]] order, each read with [[Get]] and created on t. false = exception (t keeps what it got).
nonisolated func justCopyDataProperties(_ h: JustHeapPtr, _ t: UnsafeMutablePointer<JustObject>,
                                        _ o: UnsafeMutablePointer<JustObject>,
                                        _ excl: UnsafeMutablePointer<JustValue>, _ n: Int) -> Bool {
    if let r = justCopyDataPropertiesFast(h, t, o, excl, n) { return r }      // PERF-SPREAD: cwe-data sources
    var keys = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &keys) }
    if !justOwnKeys(h, o, [.strings, .symbols], &keys) { return false }
    let ex = UnsafeMutablePointer<JustAtom>.allocate(capacity: max(n, 1))
    defer { ex.deallocate() }
    for k in 0..<n { ex[k] = justToPropertyKey(h, excl[k]) }       // string / symbol values: never throws
    for k in 0..<keys.count {
        let a = justToPropertyKey(h, keys.ptr.unsafelyUnwrapped[k])
        var skip = false
        for j in 0..<n where ex[j] == a { skip = true; break }
        if skip { continue }
        var d = JustPropDesc()
        let g = justGetOwn(h, o, a, &d)
        if g < 0 { return false }
        let en = g > 0 && d.flags & JP.enumerable != 0
        justFreePropDesc(h, &d)
        if !en { continue }
        let v = justGet(h, o, a)
        if v.isException { return false }
        if justDefineValue(h, t, a, v, flags: JP.cwe | JP.throwFlag) < 0 { return false }
    }
    return true
}

/// Appends the values of iterable `v` (borrowed) to `arr`. false = exception (arr keeps what it got).
nonisolated private func justSpreadInto(_ h: JustHeapPtr, _ arr: UnsafeMutablePointer<JustObject>, _ v: JustValue) -> Bool {
    if v.isUndefinedOrNull {
        _ = justThrow(h, .typeError, "Spread syntax requires ...iterable not be null or undefined")
        return false
    }
    let arrayIterator = v.isObj && justArrayIterFast(h, v.objPtr)
    if arrayIterator && justAppendPackedSpread(h, arr, v) { return true }
    var rec: (JustValue, JustValue) = (.undefined, .undefined)
    return withUnsafeMutableBytes(of: &rec) { raw -> Bool in
        let p = raw.baseAddress!.assumingMemoryBound(to: JustValue.self)
        if arrayIterator || (v.isString && justStringIterFast(h)) {
            p[0] = justDupped(v)
            p[1] = .int(0)
        } else {
            let m = justGetV(h, v, JA.symIterator)
            if m.isException { return false }
            guard justIsCallable(h, m) else {
                justFree(h, m)
                _ = justThrow(h, .typeError, "Spread syntax requires ...iterable[Symbol.iterator] to be a function")
                return false
            }
            let it = justCall(h, m, v, nil, 0)
            justFree(h, m)
            if it.isException { return false }
            guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
            let next = justGet(h, it.objPtr, JA.next)
            if next.isException { justFree(h, it); return false }
            guard justIsCallable(h, next) else {   // jsc: "5 is not a function" (no source suffix for spread)
                justFree(h, it); _ = justThrowNotCallable(h, next); justFree(h, next); return false
            }
            p.pointee = it; (p + 1).pointee = next
        }
        var x = JustValue.undefined
        while true {
            let r = justForOfStep(h, p, &x)
            if r < 0 { justPatternDone(h, p); return false }
            if r == 0 { return true }                        // the record was cleared
            if justArrayPush(h, arr, x) < 0 { justPatternDone(h, p); return false }
        }
    }
}

/// `apply`: a call / method call / construct whose arguments are the elements of an array built by the spread ops.
nonisolated private func justPatternApply(_ h: JustHeapPtr, _ mode: Int32,
                                          _ sp: UnsafeMutablePointer<JustValue>, single: Bool = false) -> (sp: UnsafeMutablePointer<JustValue>, d: Int) {
    let base: UnsafeMutablePointer<JustValue>
    let fv: JustValue
    switch mode {
    case JustPatSub.applyDirectEval: base = sp - 6; fv = base[4]
    case JustPatSub.applyMethod: base = sp - 3; fv = base[1]
    case JustPatSub.applyConstruct: base = sp - 3; fv = base[0]
    default: base = sp - 2; fv = base[0]
    }
    let arrV = (sp - 1).pointee
    let arr = arrV.objPtr
    let argc = Int(arr.pointee.u32)
    // An iterator can fill a private array past the dense-storage limit.
    let packedSource = single && !justElemIsDict(arr) && justElemCount(arr) == arr.pointee.u32
    if (mode == JustPatSub.applyCall || mode == JustPatSub.applyMethod),
       justForwardSpread(h, base, fv, arrV, method: mode == JustPatSub.applyMethod, packedCount: packedSource ? argc : nil) { return (sp, 0) }
    // PARSE-24: the VM's own call / construct failures, completed from the call's source span.
    if mode != JustPatSub.applyConstruct {
        guard justIsCallable(h, fv) else {
            if justCallUndefinedDebug { justDebugNotCallable(h, fv, receiver: mode == JustPatSub.applyMethod ? base[0] : nil) }
            _ = justThrowAppended(h, .typeError, justJscNotAFunctionBase(h, fv), JustAppender.notAFunction, fv); return (sp, 0)
        }
    } else if !justIsConstructor(h, fv) {
        _ = justThrowAppended(h, .typeError, justJscNotAConstructorBase(h, fv), JustAppender.evaluating, fv); return (sp, 0)
    }
    if packedSource {
        // A callback, Proxy or native may mutate this source or re-enter the interpreter. Snapshot
        // the values before invoking it. A pending bytecode frame guard can also run host code.
        if fv.isObj && justClassRealmWord(fv.objPtr) == h.pointee.realmKeyBC {
            let snapshot = justNewArrayFrom(h, UnsafePointer(justElemPtr(arr) ?? sp), argc, consume: false)
            sp[-1] = snapshot
            justFree(h, arrV)
            return justPatternApply(h, mode, sp)
        }
        return withUnsafeTemporaryAllocation(of: JustValue.self, capacity: max(1, argc)) { buffer in
            let argv = buffer.baseAddress!
            justCopyPackedElements(arrV, argv, argc)
            let r = justCall(h, fv, mode == JustPatSub.applyMethod ? base[0] : .undefined, UnsafePointer(argv), argc)
            for i in 0..<argc { justFree(h, argv[i]) }
            if r.isException { return (sp, 0) }
            var q = base
            while q < sp { justFree(h, q.pointee); q += 1 }
            base.pointee = r
            return (base + 1, 4)
        }
    }
    // Only the compiler can reference this temporary. Its packed elements remain owned and
    // stable throughout the borrowed-argv call, even when a native re-enters user code.
    let ap: UnsafePointer<JustValue>
    let copy: UnsafeMutablePointer<JustValue>?
    if justPackedArrayCount(arrV) != nil {
        ap = UnsafePointer(justElemPtr(arr) ?? sp); copy = nil
    } else {
        let args = UnsafeMutablePointer<JustValue>.allocate(capacity: max(argc, 1))
        for i in 0..<argc {
            let v = justElemFastGet(arr, UInt32(i))
            if !v.isUninitialized { args[i] = justDupped(v) }
            else if justElemIsDict(arr) { args[i] = justGetIndex(h, arr, UInt32(i)) }
            else { args[i] = .undefined }
        }
        ap = UnsafePointer(args); copy = args
    }
    defer {
        if let copy {
            for i in 0..<argc { justFree(h, copy[i]) }
            copy.deallocate()
        }
    }
    let r: JustValue
    switch mode {
    case JustPatSub.applyCall: r = justCall(h, base.pointee, .undefined, ap, argc)
    case JustPatSub.applyMethod: r = justCall(h, (base + 1).pointee, base.pointee, ap, argc)
    case JustPatSub.applyDirectEval: r = justDirectEvalCall(h, base, ap, argc)
    default: r = justConstruct(h, base.pointee, newTarget: (base + 1).pointee, ap, argc)
    }
    if r.isException { return (sp, 0) }
    var q = base
    while q < sp { justFree(h, q.pointee); q += 1 }
    base.pointee = r
    return (base + 1, 4)
}
