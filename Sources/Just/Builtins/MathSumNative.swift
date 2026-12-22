// MathSumNative.swift — BLT-22: Math.sumPrecise(iterable) over JustExactSum.
// Iteration is spec-shaped (JSC texts): arrays/strings under their protectors are read as a list; everything else
// runs GetIterator / next by hand so a non-number element can close the iterator (the throw wins over `return`).
// Not-iterable and a non-callable `next` are JSC's "Type error"; a non-object step result is
// "Iterator result interface is not an object.".

import Foundation

@inline(never) nonisolated private func justSumTypeError(_ h: JustHeapPtr) -> UInt64 {
    justThrow(h, .typeError, .cannotConvertToObject).bits
}

nonisolated let justMathSumPrecise: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let iterable = justArg(argv, argc, 0)
    if iterable.isUndefinedOrNull { return justThrow(h, .typeError, .sumPreciseNullish).bits }
    var sum = JustExactSum()
    defer { sum.destroy() }

    // Fast: dense arrays / strings under their protectors.
    if (iterable.isObj && justArrayIterFast(h, iterable.objPtr)) || (iterable.isString && justStringIterFast(h)) {
        var list = JustValueList(ptr: nil, count: 0, cap: 0)
        defer { justListFree(h, &list) }
        guard justIterableToListImpl(h, iterable, &list) else { return JustValue.exception.bits }
        for i in 0..<list.count {
            let v = list.ptr.unsafelyUnwrapped[i]
            guard v.isNumber else { return justThrow(h, .typeError, .sumPreciseNonNumber).bits }
            sum.add(v.number)
        }
        return justNumber(sum.result()).bits
    }

    // Generic: GetIterator by hand.
    guard iterable.isObj || iterable.isString || iterable.isSymbol || iterable.isNumber || iterable.isBool else {
        return justSumTypeError(h)
    }
    let m = justGetV(h, iterable, JA.symIterator)
    if m.isException { return m.bits }
    defer { justFree(h, m) }
    guard justIsCallable(h, m) else { return justSumTypeError(h) }
    let it = justCall(h, m, iterable, nil, 0)
    if it.isException { return it.bits }
    guard it.isObj else { justFree(h, it); return justSumTypeError(h) }
    let next = justGetV(h, it, JA.next)
    if next.isException { justFree(h, it); return next.bits }
    var rec: (JustValue, JustValue) = (it, next)                 // owned; closed or freed below
    return withUnsafeMutableBytes(of: &rec) { raw -> UInt64 in
        let p = raw.baseAddress!.assumingMemoryBound(to: JustValue.self)
        // Every exit frees both slots (justIteratorCloseOnThrow does it itself).
        func bail(_ r: UInt64, close: Bool) -> UInt64 {
            if close { justIteratorCloseOnThrow(h, p) } else { justFree(h, p.pointee); justFree(h, (p + 1).pointee) }
            p.pointee = .undefined; (p + 1).pointee = .undefined
            return r
        }
        let nextFn = (p + 1).pointee
        while true {
            if !justIsCallable(h, nextFn) { return bail(justSumTypeError(h), close: false) }
            let r = justCall(h, nextFn, p.pointee, nil, 0)
            if r.isException { return bail(r.bits, close: false) }
            guard r.isObj else {
                justFree(h, r)
                return bail(justThrow(h, .typeError, .iteratorResultNotObject).bits, close: false)
            }
            let done = justGetV(h, r, JA.done)
            if done.isException { justFree(h, r); return bail(done.bits, close: false) }
            let isDone = justToBoolean(done)
            justFree(h, done)
            if isDone { justFree(h, r); return bail(justNumber(sum.result()).bits, close: false) }
            let v = justGetV(h, r, JA.value)
            justFree(h, r)
            if v.isException { return bail(v.bits, close: false) }
            if !v.isNumber {
                justFree(h, v)
                _ = justThrow(h, .typeError, .sumPreciseNonNumber)
                return bail(JustValue.exception.bits, close: true)
            }
            sum.add(v.number)
        }
    }
}
