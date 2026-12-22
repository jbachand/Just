// Iterator.swift — BLT-06: the Iterator constructor, Iterator.from / Iterator.concat, %Iterator.prototype% (the
// helper methods, the `constructor` / @@toStringTag accessors), %IteratorHelperPrototype% and
// %WrapForValidIteratorPrototype%. Behaviour, call order and texts follow the system jsc
// (Tools/blt06/capture.sh -> Tests/JustTests/Golden/iterator.jsc.txt, 311 cases with call logs).
//
// State: helpers and wrappers are CORE-05 JustIterRecord objects (class iteratorHelper / wrapForValidIterator, word a).
// A helper is a hand-written state machine in place of the spec's abstract closure + generator:
//   suspendedStart -> (next) executing -> suspendedYield | completed; re-entry while executing is jsc's
//   "Generator is executing". A completed helper drops every reference (justIterRecordRelease).
//   map / filter / take / drop: iterator + nextMethod = [[UnderlyingIterator]], fn = callback, counter, remaining.
//   flatMap: as map, plus inner + innerNext (innerAlive) = the flattened iterator being drained.
//   concat: items = [method0, iterable0, method1, iterable1, ...], itemIndex = the next pair, inner = the open one.
//
// jsc details the capture pins down (and the spec leaves open or words differently):
//   * flatMap closes its outer iterator with one argument (`return(undefined)`) everywhere except the generic
//     suspended-start return(); every other close passes none.
//   * toArray / forEach check that `next` is callable up front and throw a bare "Type error"; the other consumers
//     fail at the first call ("x is not a function").
//   * take / drop: ToNumber, then NaN, then ToIntegerOrInfinity < 0 (so -0.5 is take(0)); every argument error closes
//     the receiver first. A callback that is not callable closes the receiver too (before `next` is read).
//   * Iterator.concat throws "expects all arguments to be iterable" also when an @@iterator call returns a primitive.
//   * The helpers' results are fresh {value, done} objects (never the underlying result); the wrapper's next/return
//     hand back what the underlying calls returned.

import Foundation

// MARK: - The iterator protocol on (iterator, next) pairs

/// IteratorStepValue: 1 with `out` = the value (owned), 0 done, -1 exception (the iterator is not closed).
@inline(never) nonisolated private func justItStepValue(_ h: JustHeapPtr, _ it: JustValue, _ next: JustValue,
                                                        _ out: UnsafeMutablePointer<JustValue>, readValue: Bool = true) -> Int32 {
    let r = justCall(h, next, it, nil, 0)
    if r.isException { return -1 }
    guard r.isObj else { justFree(h, r); _ = justThrow(h, .typeError, .iteratorResultNotObject); return -1 }
    defer { justFree(h, r) }
    let d = justGet(h, r.objPtr, JA.done)
    if d.isException { return -1 }
    let done = justToBoolean(d)
    justFree(h, d)
    if done { return 0 }
    if !readValue { out.pointee = .undefined; return 1 }
    let v = justGet(h, r.objPtr, JA.value)
    if v.isException { return -1 }
    out.pointee = v
    return 1
}

/// IteratorClose(iterator, throw completion): the pending exception survives whatever `return` does (a termination
/// wins). `oneArg`: call `return(undefined)` (jsc's flatMap outer close).
@inline(never) nonisolated private func justItCloseOnThrow(_ h: JustHeapPtr, _ it: JustValue, oneArg: Bool = false) {
    guard it.isObj, let exc = justTakeCatchableException(h) else { return }
    let m = justGetV(h, it, JA.return_)
    if !m.isException && !m.isUndefinedOrNull && justIsCallable(h, m) {
        let r = oneArg ? justCall1(h, m, it, .undefined) : justCall(h, m, it, nil, 0)
        if !r.isException { justFree(h, r) }
    }
    if !m.isException { justFree(h, m) }
    if h.pointee.exceptionUncatchable { justFree(h, exc); return }
    justFree(h, justTakeException(h))
    h.pointee.exception = exc
}

/// IteratorClose(iterator, normal / return completion). false = exception (from `return`, or its result not an object).
@inline(never) nonisolated private func justItCloseNormal(_ h: JustHeapPtr, _ it: JustValue, oneArg: Bool = false) -> Bool {
    guard it.isObj else { return true }
    let m = justGetV(h, it, JA.return_)
    if m.isException { return false }
    if m.isUndefinedOrNull { return true }
    guard justIsCallable(h, m) else { _ = justThrowNotCallable(h, m); justFree(h, m); return false }
    let r = oneArg ? justCall1(h, m, it, .undefined) : justCall(h, m, it, nil, 0)
    justFree(h, m)
    if r.isException { return false }
    defer { justFree(h, r) }
    guard r.isObj else { _ = justThrow(h, .typeError, .iteratorResultNotObject); return false }
    return true
}

/// GetIteratorFlattenable(obj, iterate-strings when `strings`) -> (iterator, next) owned; nil = exception.
nonisolated private func justItFlattenable(_ h: JustHeapPtr, _ obj: JustValue, strings: Bool) -> (JustValue, JustValue)? {
    if !obj.isObj && !(strings && obj.isString) {
        _ = justThrow(h, .typeError, strings ? .iteratorFlattenableNotObjectOrString : .iteratorFlattenableNotObject)
        return nil
    }
    let m = justGetV(h, obj, JA.symIterator)
    if m.isException { return nil }
    var it: JustValue
    if m.isUndefinedOrNull {
        it = justDupped(obj)
    } else {
        guard justIsCallable(h, m) else { _ = justThrowNotCallable(h, m); justFree(h, m); return nil }
        it = justCall(h, m, obj, nil, 0)
        justFree(h, m)
        if it.isException { return nil }
    }
    guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .iteratorNotObject); return nil }
    let next = justGet(h, it.objPtr, JA.next)
    if next.isException { justFree(h, it); return nil }
    return (it, next)
}

/// The helper / wrapper record behind `this`, nil (TypeError set) when `this` is not of class `cls`.
@inline(__always) nonisolated private func justItRecordThis(_ h: JustHeapPtr, _ this: UInt64, _ cls: JustClass,
                                                            _ msg: JustMsg) -> UnsafeMutablePointer<JustIterRecord>? {
    guard let o = justThisOfClass(this, cls) else { _ = justThrow(h, .typeError, msg); return nil }
    return justIterRecord(o)
}

// MARK: - Iterator constructor and statics

/// new Iterator(): abstract (NewTarget must be a subclass); OrdinaryCreateFromConstructor(NewTarget, %Iterator.prototype%).
nonisolated let justIteratorConstruct: JustNativeFn = { hp, this, _, argc, callee in
    let h = justHeap(hp)
    if !justIsConstruct(argc) { return justThrowRequiresNew(h, "Iterator").bits }
    let nt = JustValue(bits: this)
    guard nt.isObj, nt.objPtr != justCallee(callee) else { return justThrow(h, .typeError, .iteratorAbstract).bits }
    let pv = justGet(h, nt.objPtr, JA.prototype)
    if pv.isException { return pv.bits }
    let o = justNewObject(h, proto: pv.isObj ? pv.objPtr : justIntrinsicObject(h, .iteratorProto))
    justFree(h, pv)
    return JustValue.obj(o).bits
}

/// OrdinaryHasInstance(%Iterator%, o): %Iterator.prototype% on o's [[GetPrototypeOf]] chain (Proxy traps run).
/// 1 yes, 0 no, -1 exception.
nonisolated private func justItInheritsIteratorProto(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    guard let ip = justIntrinsicObject(h, .iteratorProto) else { return 0 }
    var cur = justGetPrototypeOf(h, o)
    while true {
        if cur.isException { return -1 }
        guard cur.isObj else { return 0 }
        if cur.objPtr == ip { justFree(h, cur); return 1 }
        let n = justGetPrototypeOf(h, cur.objPtr)
        justFree(h, cur)
        cur = n
    }
}

/// Iterator.from(O).
nonisolated let justIteratorFrom: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let (it, next) = justItFlattenable(h, justArg(argv, argc, 0), strings: true) else { return JustValue.exception.bits }
    let has = justItInheritsIteratorProto(h, it.objPtr)
    if has < 0 { justFree(h, it); justFree(h, next); return JustValue.exception.bits }
    if has > 0 { justFree(h, next); return it.bits }
    let w = justNewIterRecordObject(h, proto: justIntrinsicObject(h, .wrapForValidIteratorProto), class: .wrapForValidIterator,
                                    kind: JustIterHelperKind.wrap)
    let r = justIterRecord(w.objPtr)
    r.pointee.iterator = it
    r.pointee.nextMethod = next
    return w.bits
}

/// Iterator.concat(...items).
nonisolated let justIteratorConcat: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let n = justArgc(argc)
    var items = JustValueList(ptr: nil, count: 0, cap: 0)
    for i in 0..<n {
        let item = justArg(argv, argc, i)
        guard item.isObj else { justListFree(h, &items); return justThrow(h, .typeError, .iteratorConcatNotObject).bits }
        let m = justGet(h, item.objPtr, JA.symIterator)
        if m.isException { justListFree(h, &items); return m.bits }
        guard justIsCallable(h, m) else {
            justFree(h, m); justListFree(h, &items)
            return justThrow(h, .typeError, .iteratorConcatNotIterable).bits
        }
        justListAppend(h, &items, m)
        justListAppend(h, &items, justDupped(item))
    }
    let o = justNewIterRecordObject(h, proto: justIntrinsicObject(h, .iteratorHelperProto), class: .iteratorHelper,
                                    kind: JustIterHelperKind.concat)
    if let p = items.ptr {
        justIterRecordSetItems(h, justIterRecord(o.objPtr), p, items.count)   // values moved
        p.deallocate()
    }
    return o.bits
}

// MARK: - %Iterator.prototype% accessors

/// get constructor: %Iterator%.
nonisolated let justIteratorProtoCtorGet: JustNativeFn = { hp, _, _, _, _ in
    let h = justHeap(hp)
    return justDupped(justIntrinsic(h, .iteratorCtor)).bits
}

/// get [Symbol.toStringTag]: "Iterator".
nonisolated let justIteratorProtoTagGet: JustNativeFn = { hp, _, _, _, _ in
    justNewStringASCII(justHeap(hp), "Iterator").bits
}

/// set constructor / set [Symbol.toStringTag] (magic 0 / 1): SetterThatIgnoresPrototypeProperties(this,
/// %Iterator.prototype%, key, v).
nonisolated let justIteratorProtoSetter: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let o = JustValue(bits: this)
    guard o.isObj else { return justThrow(h, .typeError, .setterIgnoresThisNotObject).bits }
    if o.objPtr == justIntrinsicObject(h, .iteratorProto) { return justThrow(h, .typeError, .setterIgnoresHomeObject).bits }
    let a = justMagic(callee) == 0 ? JA.constructor : JA.symToStringTag
    let v = justArg(argv, argc, 0)
    var d = JustPropDesc()
    let g = justGetOwn(h, o.objPtr, a, &d)
    if g < 0 { return JustValue.exception.bits }
    justFreePropDesc(h, &d)
    let r = g == 0 ? justDefineValue(h, o.objPtr, a, justDupped(v), flags: JP.cwe | JP.throwFlag)
                   : justSet(h, o.objPtr, a, justDupped(v), flags: JP.throwFlag)
    if r != 1 {
        if !justHasException(h) { _ = justThrow(h, .typeError, g == 0 ? .notExtensible : .readOnlyProperty) }
        return JustValue.exception.bits
    }
    return JustValue.undefined.bits
}

// MARK: - Helper creation (map / filter / take / drop / flatMap)

/// The this-check + callback check shared by the helpers and consumers: `this` as an object or nil (TypeError set;
/// a non-callable callback closes `this` first).
@inline(__always) nonisolated private func justItCheckThisAndFn(_ h: JustHeapPtr, _ this: UInt64, _ fn: JustValue?,
                                                                thisMsg: JustMsg, fnMsg: JustMsg) -> JustValue? {
    let o = JustValue(bits: this)
    guard o.isObj else { _ = justThrow(h, .typeError, thisMsg); return nil }
    if let f = fn, !justIsCallable(h, f) {
        _ = justThrow(h, .typeError, fnMsg)
        justItCloseOnThrow(h, o)
        return nil
    }
    return o
}

/// GetIteratorDirect + a new helper of `kind` over `o`; `fn` dupped in. Exception value on a throwing `next` getter.
nonisolated private func justItNewHelper(_ h: JustHeapPtr, _ o: JustValue, kind: UInt8, fn: JustValue,
                                         remaining: Double = 0) -> JustValue {
    let next = justGet(h, o.objPtr, JA.next)
    if next.isException { return next }
    let w = justNewIterRecordObject(h, proto: justIntrinsicObject(h, .iteratorHelperProto), class: .iteratorHelper, kind: kind)
    let r = justIterRecord(w.objPtr)
    r.pointee.iterator = justDupped(o)
    r.pointee.nextMethod = next
    r.pointee.fn = justDupped(fn)
    r.pointee.remaining = remaining
    return w
}

/// Iterator.prototype.map / filter / flatMap (magic = JustIterHelperKind).
nonisolated let justIteratorProtoMapLike: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let kind = UInt8(truncatingIfNeeded: justMagic(callee))
    let fn = justArg(argv, argc, 0)
    let (tm, fm): (JustMsg, JustMsg) = kind == JustIterHelperKind.map ? (.iterThisMap, .iterCallbackMap)
        : kind == JustIterHelperKind.filter ? (.iterThisFilter, .iterCallbackFilter) : (.iterThisFlatMap, .iterCallbackFlatMap)
    guard let o = justItCheckThisAndFn(h, this, fn, thisMsg: tm, fnMsg: fm) else { return JustValue.exception.bits }
    return justItNewHelper(h, o, kind: kind, fn: fn).bits
}

/// Iterator.prototype.take / drop (magic = JustIterHelperKind).
nonisolated let justIteratorProtoTakeDrop: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let take = UInt8(truncatingIfNeeded: justMagic(callee)) == JustIterHelperKind.take
    guard let o = justItCheckThisAndFn(h, this, nil, thisMsg: take ? .iterThisTake : .iterThisDrop, fnMsg: .iterThisTake) else {
        return JustValue.exception.bits
    }
    guard let num = justToNumber(h, justArg(argv, argc, 0)) else { justItCloseOnThrow(h, o); return JustValue.exception.bits }
    if num.isNaN {
        _ = justThrow(h, .rangeError, take ? .iterTakeNaN : .iterDropNaN)
        justItCloseOnThrow(h, o); return JustValue.exception.bits
    }
    let lim = num.isInfinite ? num : num.rounded(.towardZero)
    if lim < 0 {
        _ = justThrow(h, .rangeError, take ? .iterTakeNegative : .iterDropNegative)
        justItCloseOnThrow(h, o); return JustValue.exception.bits
    }
    return justItNewHelper(h, o, kind: take ? JustIterHelperKind.take : JustIterHelperKind.drop, fn: .undefined, remaining: lim).bits
}

// MARK: - %IteratorHelperPrototype%.next / return

/// One step of the helper's closure from its current suspension point: 1 yielded (`out` owned), 0 finished, -1 threw.
nonisolated private func justItHelperStep(_ h: JustHeapPtr, _ r: UnsafeMutablePointer<JustIterRecord>,
                                          _ out: UnsafeMutablePointer<JustValue>) -> Int32 {
    var v = JustValue.undefined
    switch r.pointee.kind {
    case JustIterHelperKind.map:
        let s = justItStepValue(h, r.pointee.iterator, r.pointee.nextMethod, &v)
        if s <= 0 { return s }
        let m = justCall2(h, r.pointee.fn, .undefined, v, justNumber(r.pointee.counter))
        justFree(h, v)
        if m.isException { justItCloseOnThrow(h, r.pointee.iterator); return -1 }
        r.pointee.counter += 1
        out.pointee = m
        return 1
    case JustIterHelperKind.filter:
        while true {
            let s = justItStepValue(h, r.pointee.iterator, r.pointee.nextMethod, &v)
            if s <= 0 { return s }
            let p = justCall2(h, r.pointee.fn, .undefined, v, justNumber(r.pointee.counter))
            if p.isException { justFree(h, v); justItCloseOnThrow(h, r.pointee.iterator); return -1 }
            let keep = justToBoolean(p)
            justFree(h, p)
            r.pointee.counter += 1
            if keep { out.pointee = v; return 1 }
            justFree(h, v)
        }
    case JustIterHelperKind.take:
        if r.pointee.remaining == 0 { return justItCloseNormal(h, r.pointee.iterator) ? 0 : -1 }
        if r.pointee.remaining.isFinite { r.pointee.remaining -= 1 }
        return justItStepValue(h, r.pointee.iterator, r.pointee.nextMethod, out)
    case JustIterHelperKind.drop:
        while r.pointee.remaining > 0 {
            if r.pointee.remaining.isFinite { r.pointee.remaining -= 1 }
            let s = justItStepValue(h, r.pointee.iterator, r.pointee.nextMethod, &v, readValue: false)
            if s <= 0 { return s }
        }
        return justItStepValue(h, r.pointee.iterator, r.pointee.nextMethod, out)
    case JustIterHelperKind.flatMap:
        while true {
            if r.pointee.innerAlive {
                let s = justItStepValue(h, r.pointee.inner, r.pointee.innerNext, out)
                if s < 0 { justItCloseOnThrow(h, r.pointee.iterator, oneArg: true); return -1 }
                if s > 0 { return 1 }
                justIterRecordClearInner(h, r)
                r.pointee.counter += 1
            }
            let s = justItStepValue(h, r.pointee.iterator, r.pointee.nextMethod, &v)
            if s <= 0 { return s }
            let m = justCall2(h, r.pointee.fn, .undefined, v, justNumber(r.pointee.counter))
            justFree(h, v)
            if m.isException { justItCloseOnThrow(h, r.pointee.iterator, oneArg: true); return -1 }
            let pair = justItFlattenable(h, m, strings: false)
            justFree(h, m)
            guard let (it, next) = pair else { justItCloseOnThrow(h, r.pointee.iterator, oneArg: true); return -1 }
            justStore(&r.pointee.inner, it, h)
            justStore(&r.pointee.innerNext, next, h)
            r.pointee.innerAlive = true
        }
    case JustIterHelperKind.concat:
        while true {
            if r.pointee.innerAlive {
                let s = justItStepValue(h, r.pointee.inner, r.pointee.innerNext, out)
                if s != 0 { return s }
                justIterRecordClearInner(h, r)
            }
            let k = Int(r.pointee.itemIndex)
            guard let items = r.pointee.items, k * 2 + 1 < Int(r.pointee.itemCount) else { return 0 }
            r.pointee.itemIndex += 1
            let it = justCall(h, items[k * 2], items[k * 2 + 1], nil, 0)
            if it.isException { return -1 }
            guard it.isObj else { justFree(h, it); _ = justThrow(h, .typeError, .iteratorConcatNotIterable); return -1 }
            let next = justGet(h, it.objPtr, JA.next)
            if next.isException { justFree(h, it); return -1 }
            justStore(&r.pointee.inner, it, h)
            justStore(&r.pointee.innerNext, next, h)
            r.pointee.innerAlive = true
        }
    default:
        return 0
    }
}

/// %IteratorHelperPrototype%.next.
nonisolated let justIteratorHelperNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let r = justItRecordThis(h, this, .iteratorHelper, .iteratorHelperThis) else { return JustValue.exception.bits }
    switch r.pointee.state {
    case JustIterHelperState.executing: return justThrow(h, .typeError, .generatorExecuting).bits
    case JustIterHelperState.completed: return justIterResult(h, .undefined, done: true).bits
    default: break
    }
    r.pointee.state = JustIterHelperState.executing
    var out = JustValue.undefined
    let s = justItHelperStep(h, r, &out)
    if s > 0 {
        r.pointee.state = JustIterHelperState.suspendedYield
        return justIterResult(h, out, done: false).bits
    }
    r.pointee.state = JustIterHelperState.completed
    justIterRecordRelease(h, r)
    return s == 0 ? justIterResult(h, .undefined, done: true).bits : JustValue.exception.bits
}

/// %IteratorHelperPrototype%.return.
nonisolated let justIteratorHelperReturn: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let r = justItRecordThis(h, this, .iteratorHelper, .iteratorHelperThis) else { return JustValue.exception.bits }
    let ok: Bool
    switch r.pointee.state {
    case JustIterHelperState.executing: return justThrow(h, .typeError, .generatorExecuting).bits
    case JustIterHelperState.completed: return justIterResult(h, .undefined, done: true).bits
    case JustIterHelperState.suspendedStart:
        r.pointee.state = JustIterHelperState.completed
        ok = r.pointee.kind == JustIterHelperKind.concat || justItCloseNormal(h, r.pointee.iterator)
    default:
        r.pointee.state = JustIterHelperState.executing
        switch r.pointee.kind {
        case JustIterHelperKind.flatMap:
            if justItCloseNormal(h, r.pointee.inner) { ok = justItCloseNormal(h, r.pointee.iterator, oneArg: true) }
            else { justItCloseOnThrow(h, r.pointee.iterator, oneArg: true); ok = false }
        case JustIterHelperKind.concat:
            ok = justItCloseNormal(h, r.pointee.inner)
        default:
            ok = justItCloseNormal(h, r.pointee.iterator)
        }
        r.pointee.state = JustIterHelperState.completed
    }
    justIterRecordRelease(h, r)
    return ok ? justIterResult(h, .undefined, done: true).bits : JustValue.exception.bits
}

// MARK: - %WrapForValidIteratorPrototype%.next / return

nonisolated let justWrapForValidNext: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let r = justItRecordThis(h, this, .wrapForValidIterator, .wrapForValidThis) else { return JustValue.exception.bits }
    return justCall(h, r.pointee.nextMethod, r.pointee.iterator, nil, 0).bits
}

nonisolated let justWrapForValidReturn: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let r = justItRecordThis(h, this, .wrapForValidIterator, .wrapForValidThis) else { return JustValue.exception.bits }
    let it = r.pointee.iterator
    let m = justGetV(h, it, JA.return_)
    if m.isException { return m.bits }
    if m.isUndefinedOrNull { return justIterResult(h, .undefined, done: true).bits }
    guard justIsCallable(h, m) else { let e = justThrowNotCallable(h, m); justFree(h, m); return e.bits }
    let res = justCall(h, m, it, nil, 0)
    justFree(h, m)
    return res.bits
}

// MARK: - Consumers (reduce, toArray, forEach, some, every, find)

/// Iterator.prototype.reduce.
nonisolated let justIteratorProtoReduce: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let fn = justArg(argv, argc, 0)
    guard let o = justItCheckThisAndFn(h, this, fn, thisMsg: .iterThisReduce, fnMsg: .iteratorReduceNotCallable) else {
        return JustValue.exception.bits
    }
    let next = justGet(h, o.objPtr, JA.next)
    if next.isException { return next.bits }
    defer { justFree(h, next) }
    var acc = JustValue.undefined
    var counter = 0.0
    if justArgc(argc) < 2 {
        let s = justItStepValue(h, o, next, &acc)
        if s < 0 { return JustValue.exception.bits }
        if s == 0 { return justThrow(h, .typeError, .iteratorReduceEmpty).bits }
        counter = 1
    } else {
        acc = justDupped(justArg(argv, argc, 1))
    }
    var v = JustValue.undefined
    while true {
        let s = justItStepValue(h, o, next, &v)
        if s < 0 { justFree(h, acc); return JustValue.exception.bits }
        if s == 0 { return acc.bits }
        let res = justCall3(h, fn, .undefined, acc, v, justNumber(counter))
        justFree(h, acc); justFree(h, v)
        if res.isException { justItCloseOnThrow(h, o); return JustValue.exception.bits }
        acc = res
        counter += 1
    }
}

/// Iterator.prototype.toArray.
nonisolated let justIteratorProtoToArray: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justItCheckThisAndFn(h, this, nil, thisMsg: .iterThisToArray, fnMsg: .iterThisToArray) else {
        return JustValue.exception.bits
    }
    let next = justGet(h, o.objPtr, JA.next)
    if next.isException { return next.bits }
    defer { justFree(h, next) }
    guard justIsCallable(h, next) else { return justThrow(h, .typeError, .genericTypeError).bits }
    var items = JustValueList(ptr: nil, count: 0, cap: 0)
    var v = JustValue.undefined
    while true {
        let s = justItStepValue(h, o, next, &v)
        if s < 0 { justListFree(h, &items); return JustValue.exception.bits }
        if s == 0 { break }
        justListAppend(h, &items, v)
    }
    guard let p = items.ptr else { return justNewArray(h, capacity: 0).bits }
    let a = justNewArrayFrom(h, p, items.count, consume: true)
    p.deallocate()
    return a.bits
}

/// Iterator.prototype.forEach / some / every / find (magic 0..3).
nonisolated let justIteratorProtoVisit: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let mode = justMagic(callee)
    let fn = justArg(argv, argc, 0)
    let msgs: [(JustMsg, JustMsg)] = [(.iterThisForEach, .iteratorForEachNotCallable), (.iterThisSome, .iterCallbackSome),
                                      (.iterThisEvery, .iterCallbackEvery), (.iterThisFind, .iterCallbackFind)]
    guard let o = justItCheckThisAndFn(h, this, fn, thisMsg: msgs[Int(mode)].0, fnMsg: msgs[Int(mode)].1) else {
        return JustValue.exception.bits
    }
    let next = justGet(h, o.objPtr, JA.next)
    if next.isException { return next.bits }
    defer { justFree(h, next) }
    if mode == 0, !justIsCallable(h, next) { return justThrow(h, .typeError, .genericTypeError).bits }
    var counter = 0.0
    var v = JustValue.undefined
    while true {
        let s = justItStepValue(h, o, next, &v)
        if s < 0 { return JustValue.exception.bits }
        if s == 0 {
            switch mode {
            case 1: return JustValue.falseValue.bits
            case 2: return JustValue.trueValue.bits
            default: return JustValue.undefined.bits
            }
        }
        let res = justCall2(h, fn, .undefined, v, justNumber(counter))
        if res.isException { justFree(h, v); justItCloseOnThrow(h, o); return JustValue.exception.bits }
        let t = justToBoolean(res)
        justFree(h, res)
        counter += 1
        switch mode {
        case 1 where t, 2 where !t:
            justFree(h, v)
            return justItCloseNormal(h, o) ? JustValue.bool(mode == 1).bits : JustValue.exception.bits
        case 3 where t:
            if justItCloseNormal(h, o) { return v.bits }
            justFree(h, v); return JustValue.exception.bits
        default:
            justFree(h, v)
        }
    }
}

// MARK: - Families

/// Iterator + %Iterator.prototype% (installed first: every iterator prototype inherits it).
nonisolated let justIteratorFamily = JustFamily(
    protoSlot: .iteratorProto, ctorSlot: .iteratorCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "Iterator", len: 0, fn: justIteratorConstruct, flags: [.constructor]), globalName: .name("Iterator"),
    statics: [.method(.name("from"), len: 1, justIteratorFrom),
              .method(.name("concat"), len: 0, justIteratorConcat)],
    protoMembers: [
        .accessor(.atom(JA.constructor), get: justIteratorProtoCtorGet, set: justIteratorProtoSetter, magic: 0),
        .method(.name("toArray"), len: 0, justIteratorProtoToArray),
        .method(.name("forEach"), len: 1, justIteratorProtoVisit, magic: 0),
        .method(.name("some"), len: 1, justIteratorProtoVisit, magic: 1),
        .method(.name("every"), len: 1, justIteratorProtoVisit, magic: 2),
        .method(.name("find"), len: 1, justIteratorProtoVisit, magic: 3),
        .method(.name("reduce"), len: 1, justIteratorProtoReduce),
        .method(.name("map"), len: 1, justIteratorProtoMapLike, magic: Int16(JustIterHelperKind.map)),
        .method(.name("filter"), len: 1, justIteratorProtoMapLike, magic: Int16(JustIterHelperKind.filter)),
        .method(.name("take"), len: 1, justIteratorProtoTakeDrop, magic: Int16(JustIterHelperKind.take)),
        .method(.name("drop"), len: 1, justIteratorProtoTakeDrop, magic: Int16(JustIterHelperKind.drop)),
        .method(.name("flatMap"), len: 1, justIteratorProtoMapLike, magic: Int16(JustIterHelperKind.flatMap)),
    ] + [justIteratorProtoSelfRows[0],   // @@iterator, then @@toStringTag, then @@dispose (golden order)
        .accessorNamed(.atom(JA.symToStringTag), name: "", get: justIteratorProtoTagGet, set: justIteratorProtoSetter, magic: 1),
        justIteratorProtoSelfRows[1],
    ], species: false)

nonisolated let justIteratorHelperFamily = JustFamily(
    protoSlot: .iteratorHelperProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto,
    instanceClass: .iteratorHelper, ctor: nil, globalName: nil, statics: [],
    protoMembers: [.method(.atom(JA.next), len: 0, justIteratorHelperNext),
                   .method(.atom(JA.return_), len: 0, justIteratorHelperReturn),
                   .constant(.atom(JA.symToStringTag), .string("Iterator Helper"), attrs: [.c])], species: false)

nonisolated let justWrapForValidIteratorFamily = JustFamily(
    protoSlot: .wrapForValidIteratorProto, ctorSlot: nil, protoProto: .iteratorProto, ctorProto: .functionProto,
    instanceClass: .wrapForValidIterator, ctor: nil, globalName: nil, statics: [],
    protoMembers: [.method(.atom(JA.next), len: 0, justWrapForValidNext),
                   .method(.atom(JA.return_), len: 0, justWrapForValidReturn),
                   .constant(.atom(JA.symToStringTag), .string("Iterator"), attrs: [.c])], species: false)

/// Every BLT-06 family, in order (one entry in justBuiltinFamilies).
nonisolated let justIteratorPackageFamilies: [JustFamily] = [justIteratorFamily, justIteratorHelperFamily, justWrapForValidIteratorFamily]
