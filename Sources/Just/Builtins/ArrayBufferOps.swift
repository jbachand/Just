// ArrayBufferOps.swift — BLT-12: ArrayBuffer.prototype.{slice,resize,transfer,transferToFixedLength} and
// SharedArrayBuffer.prototype.{slice,grow}. Texts: JustABText (ArrayBuffer.swift). JSC orders the resize/grow checks
// as: brand -> not resizable/growable -> ToIntegerOrInfinity (non-finite or negative = "new length is out of range")
// -> detached -> bound (the reported length saturates to UInt64.max like JSC's conversion).

import Foundation

// MARK: - slice (ES 25.1.6.7, 25.2.5.6)

/// SpeciesConstructor(O, %ArrayBuffer%/%SharedArrayBuffer%) with JSC's texts. Owned constructor, or nil = the
/// realm's intrinsic (no Construct needed), `.exception` in `err`.
nonisolated func justABSpecies(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, shared: Bool, err: inout Bool) -> JustValue? {
    err = false
    let c = justGet(h, o, JA.constructor)
    if c.isException { err = true; return nil }
    if c.isUndefined { return nil }
    guard c.isObj else {
        justFree(h, c)
        err = true; _ = justABThrow(h, .typeError, JustABText.ctorNotObject); return nil
    }
    let s = justGet(h, c.objPtr, JA.symSpecies)
    justFree(h, c)
    if s.isException { err = true; return nil }
    if s.isUndefinedOrNull { return nil }
    if !justIsConstructor(h, s) {
        justFree(h, s)
        err = true; _ = justABThrow(h, .typeError, JustABText.speciesNotCtor); return nil
    }
    if s.objPtr == justIntrinsicObject(h, shared ? .sharedArrayBufferCtor : .arrayBufferCtor) { justFree(h, s); return nil }
    return s
}

/// magic 0 = ArrayBuffer, 1 = SharedArrayBuffer.
nonisolated let justABSlice: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let shared = justMagic(callee) != 0
    guard let o = justABThis(h, this, shared: shared) else { return JustValue.exception.bits }
    if justBufferIsDetached(o) { return justABThrow(h, .typeError, JustABText.detached) }
    let len = Int64(justBufferByteLength(o))
    guard let first = justRelativeIndex(h, justArg(argv, argc, 0), length: len, default: 0),
          let final = justRelativeIndex(h, justArg(argv, argc, 1), length: len, default: len) else { return JustValue.exception.bits }
    let newLen = Int(max(final - first, 0))
    var err = false
    let ctor = justABSpecies(h, o, shared: shared, err: &err)
    if err { return JustValue.exception.bits }
    let res: JustValue
    if let ctor = ctor {
        var n = justABNumber(newLen)
        res = withUnsafePointer(to: &n) { justConstruct(h, ctor, newTarget: ctor, $0, 1) }
        justFree(h, ctor)
        if res.isException { return res.bits }
        var bad: StaticString? = nil
        if !justIsAnyArrayBuffer(res) { bad = JustABText.speciesNotAB }
        else if justBufferIsShared(res.objPtr) != shared { bad = shared ? JustABText.speciesNotShared : JustABText.speciesShared }
        else if justBufferIsDetached(res.objPtr) { bad = JustABText.speciesDetached }
        else if res.objPtr == o { bad = JustABText.speciesSame }
        else if justBufferByteLength(res.objPtr) < newLen { bad = JustABText.speciesShort }
        else if justBufferIsDetached(o) { bad = JustABText.detached }
        if let bad = bad { justFree(h, res); return justABThrow(h, .typeError, bad) }
    } else {
        res = justNewArrayBuffer(h, byteLength: newLen, shared: shared)
        if res.isException { return res.bits }
    }
    // The receiver may have shrunk (a resizable buffer resized by the species constructor): copy what is left.
    let cur = justBufferByteLength(o)
    let start = Int(first)
    if start < cur {
        let count = min(newLen, cur - start)
        if count > 0, let src = justBufferRecord(o).pointee.data, let dst = justBufferRecord(res.objPtr).pointee.data {
            memmove(dst, src + start, count)
        }
    }
    return res.bits
}

// MARK: - resize / grow

/// The requested length of resize/grow: nil = exception set ("new length is out of range" or the conversion's own).
@inline(__always) nonisolated func justABNewLength(_ h: JustHeapPtr, _ v: JustValue) -> UInt64? {
    guard let d = justToIntegerOrInfinity(h, v) else { return nil }
    if !d.isFinite || d < 0 { _ = justABThrow(h, .rangeError, JustABText.newLengthRange); return nil }
    return d >= 18446744073709551615.0 ? UInt64.max : UInt64(d)
}

nonisolated let justABResize: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justABThis(h, this, shared: false) else { return JustValue.exception.bits }
    if !justBufferIsResizable(o) { return justABThrow(h, .typeError, JustABText.notResizable) }
    guard let n = justABNewLength(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    if justBufferIsDetached(o) { return justABThrow(h, .typeError, JustABText.detached) }
    if n > UInt64(justBufferRecord(o).pointee.maxByteLength) { return justABThrow(h, .rangeError, JustABText.resizeFailed, n) }
    return justBufferSetLength(h, o, Int(n)) ? JustValue.undefined.bits : JustValue.exception.bits
}

nonisolated let justSABGrow: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justABThis(h, this, shared: true) else { return JustValue.exception.bits }
    if !justBufferIsResizable(o) { return justABThrow(h, .typeError, JustABText.notGrowable) }
    guard let n = justABNewLength(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    let r = justBufferRecord(o)
    if n < UInt64(r.pointee.byteLength) || n > UInt64(r.pointee.maxByteLength) {
        return justABThrow(h, .rangeError, JustABText.growFailed, n)
    }
    return justBufferSetLength(h, o, Int(n)) ? JustValue.undefined.bits : JustValue.exception.bits
}

// MARK: - transfer / transferToFixedLength (ES 25.1.6.8-9, ArrayBufferCopyAndDetach)

/// magic 0 = transfer (keeps resizability), 1 = transferToFixedLength.
nonisolated let justABTransfer: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let o = justABThis(h, this, shared: false) else { return JustValue.exception.bits }
    let a = justArg(argv, argc, 0)
    var newLen: Int
    if a.isUndefined {
        newLen = justBufferByteLength(o)
    } else {
        guard let d = justToIntegerOrInfinity(h, a) else { return JustValue.exception.bits }
        if d < 0 { return justABThrow(h, .rangeError, JustABText.newLengthNegative) }
        if d > justABMaxIndex { return justABThrow(h, .rangeError, JustABText.newLengthTooLarge) }
        newLen = Int(d)
    }
    let r = justBufferRecord(o)
    if r.pointee.flags & JustBufferFlag.detached != 0 { return justABThrow(h, .typeError, JustABText.detached) }
    if r.pointee.flags & JustBufferFlagX.notDetachable != 0 { return justABThrow(h, .typeError, JustABText.notDetachable) }
    var maxLen: Int? = nil
    if justMagic(callee) == 0 && r.pointee.flags & JustBufferFlag.resizable != 0 {
        maxLen = r.pointee.maxByteLength
        if newLen > maxLen! { return justABThrow(h, .rangeError, JustABText.transferFailed, UInt64(newLen)) }
    }
    return justBufferTransfer(h, o, newLength: newLen, maxByteLength: maxLen).bits
}
