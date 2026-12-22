// Bindings/Converters.swift — BRG-01: the WebIDL value converters DOM-14's runtime (RuntimeConvert*.swift) lacked:
// buffer source types with [AllowShared] / [AllowResizable] (WebIDL §3.2.26-3.2.28), bigint (§3.2.9), Promise<T>
// (§3.2.23 + the "operation returning a promise" rule of §3.7.6), callback interfaces ("call a user object's
// operation", §3.11) and callback functions ("invoke", §3.12). Generated code (Tools/just-idl/Emitter, EmitConv.swift)
// calls these; host code may too.
//
// Texts are WebKit's, from a WKWebView (Tools/just-idl/Emitter/webkit_probe; rows in
// Tests/JustTests/Golden/bindings.webkit.txt): a non-matching typed array / view argument is
// "<ctx> must be an instance of Uint8Array" / "... of ArrayBufferView" (`crypto.getRandomValues(1)`,
// `new TextEncoder().encodeInto('a', new Uint16Array(1))`), a resizable-backed view without [AllowResizable] fails the
// same way (`crypto.getRandomValues(new Uint8Array(new ArrayBuffer(4,{maxByteLength:8})))`), a BufferSource
// (a union in WebKit) fails with "Type error" (`new TextDecoder().decode({})`), and a callback interface without its
// operation is "'acceptNode' property of callback interface should be callable" (`createNodeIterator(.., {})`).
// Detached buffers convert (WebKit: `decode(detached)` is "" ) — the operation decides.

import Foundation

// MARK: - Buffer source types

/// The buffer type an IDL argument names (EmitConv.bufferKind).
nonisolated enum JustIDLBufferKind: Equatable {
    case arrayBuffer, sharedArrayBuffer
    case view                        // ArrayBufferView: any typed array or DataView
    case bufferSource                // BufferSource / AllowSharedBufferSource: an ArrayBuffer or a view
    case dataView
    case typed(Int)                  // one typed array class, JustTAKind order (Uint8Clamped, Int8, Uint8, ...)
}

/// The buffer object behind `o` (itself for an ArrayBuffer / SharedArrayBuffer).
@inline(__always) nonisolated private func justIDLBackingBuffer(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustObject> {
    let c = o.pointee.classID
    if c == JustClass.arrayBuffer.rawValue || c == JustClass.sharedArrayBuffer.rawValue { return o }
    return justViewRecord(o).pointee.buffer
}

/// Does `v` convert to the buffer type? Brand by class, then the [AllowShared] / [AllowResizable] checks on the backing
/// buffer (WebIDL: IsSharedArrayBuffer / IsFixedLengthArrayBuffer). Never runs script.
nonisolated func justIDLIsBuffer(_ v: JustValue, _ kind: JustIDLBufferKind, shared: Bool, resizable: Bool) -> Bool {
    guard v.isObj else { return false }
    let o = v.objPtr, c = o.pointee.classID
    let isAB = c == JustClass.arrayBuffer.rawValue, isSAB = c == JustClass.sharedArrayBuffer.rawValue
    let isView = justIsBufferView(v)
    switch kind {
    case .arrayBuffer: if !isAB { return false }
    case .sharedArrayBuffer: if !isSAB { return false }
    case .view: if !isView { return false }
    case .bufferSource: if !(isAB || isView || (shared && isSAB)) { return false }
    case .dataView: if c != JustClass.dataView.rawValue { return false }
    case .typed(let k): if !justIsTypedArrayClass(c) || justTAKind(o) != k { return false }
    }
    let b = justIDLBackingBuffer(o)
    if kind != .sharedArrayBuffer && !shared && justBufferIsShared(b) { return false }
    if !resizable && justBufferIsResizable(b) { return false }
    return true
}

/// A buffer-typed argument (borrowed), or nil with WebKit's TypeError pending.
nonisolated func justIDLToBuffer(_ h: JustHeapPtr, _ v: JustValue, _ kind: JustIDLBufferKind, shared: Bool, resizable: Bool,
                                 _ ctx: StaticString, _ type: StaticString) -> JustValue? {
    if justIDLIsBuffer(v, kind, shared: shared, resizable: resizable) { return v }
    if kind == .bufferSource { _ = justIDLThrowTypeError(h); return nil }
    _ = justIDLThrowInstanceOf(h, ctx, type)
    return nil
}

/// The bytes a converted buffer source designates (WebIDL "get a copy of the bytes held by the buffer source", without
/// the copy): nil when detached or out of bounds. Borrowed; valid only until script can run.
nonisolated func justIDLBufferBytes(_ v: JustValue) -> UnsafeMutableRawBufferPointer? {
    guard v.isObj else { return nil }
    let o = v.objPtr, c = o.pointee.classID
    if c == JustClass.arrayBuffer.rawValue || c == JustClass.sharedArrayBuffer.rawValue { return justBufferBytes(o) }
    guard justIsBufferView(v) else { return nil }
    let r = justViewRecord(o)
    guard let all = justBufferBytes(r.pointee.buffer) else { return nil }
    let off = r.pointee.byteOffset
    var n: Int
    if justIsTypedArrayClass(c) {
        let len = justTALen(o)
        if len < 0 { return nil }
        n = len << JustTAKind.shift(justTAKind(o))
    } else {
        n = r.pointee.flags & 1 != 0 ? all.count - off : r.pointee.length
    }
    if off < 0 || n < 0 || off + n > all.count { return nil }
    return UnsafeMutableRawBufferPointer(rebasing: all[off ..< off + n])
}

// MARK: - bigint, Promise<T>

/// `bigint`: ToBigInt (owned; .exception with JSC's TypeError / SyntaxError pending).
@inline(__always) nonisolated func justIDLToBigInt(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isBigInt { justDup(v); return v }
    return justToBigInt(h, v)
}

/// `Promise<T>`: PromiseResolve(%Promise%, V) of the current realm (owned; .exception when V's `then` / `constructor`
/// getter threw).
@inline(__always) nonisolated func justIDLToPromise(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    justPromiseResolve(h, v)
}

/// A promise rejected with `reason` (consumed), owned.
nonisolated func justIDLRejectedPromise(_ h: JustHeapPtr, _ reason: JustValue) -> JustValue {
    let p = justNewPromiseValue(h)
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: reason)
    return p
}

/// The result of an operation whose return type is a promise (generated wrapper `justIDL_<I>_<op>`): an exception
/// (brand check, argument conversion or the impl) becomes a promise rejected with it (WebIDL §3.7.6). An uncatchable
/// termination stays an exception.
nonisolated func justIDLPromiseResult(_ h: JustHeapPtr, _ bits: UInt64) -> UInt64 {
    if bits != JustValue.exception.bits || h.pointee.exceptionUncatchable { return bits }
    return justIDLRejectedPromise(h, justTakeException(h)).bits
}

// MARK: - Callback functions and callback interfaces

/// "Invoke" a callback function value (WebIDL §3.12): `callable` was converted by `justIDLToCallback`; a
/// [LegacyTreatNonObjectAsNull] value that is not callable returns undefined. Arguments borrowed, result owned or
/// .exception.
nonisolated func justIDLInvokeCallback(_ h: JustHeapPtr, _ callable: JustValue, this: JustValue = .undefined,
                                       _ args: UnsafeBufferPointer<JustValue> = UnsafeBufferPointer(start: nil, count: 0)) -> JustValue {
    if !justIsCallable(h, callable) { return .undefined }
    return justCall(h, callable, this, args.baseAddress, args.count)
}

/// "Call a user object's operation" (WebIDL §3.11): a callable object is called itself with `this` undefined (single-
/// operation callback interfaces); otherwise its `op` property is read (getters run) and must be callable, and is
/// called with the object as `this`. Arguments borrowed, result owned or .exception.
nonisolated func justIDLCallUserObjectOperation(_ h: JustHeapPtr, _ object: JustValue, _ op: StaticString,
                                                _ args: UnsafeBufferPointer<JustValue> = UnsafeBufferPointer(start: nil, count: 0),
                                                singleOperation: Bool = true) -> JustValue {
    guard object.isObj else { return JustValue(bits: justIDLThrowMust(h, "Callback", "an object")) }
    if singleOperation && justIsCallable(h, object) {
        return justCall(h, object, .undefined, args.baseAddress, args.count)
    }
    let f = justGet(h, object.objPtr, justStaticAtom(h, op))
    if f.isException { return f }
    defer { justFree(h, f) }
    if !justIsCallable(h, f) {
        return justThrow(h, .typeError, "'\(op)' property of callback interface should be callable")
    }
    return justCall(h, f, object, args.baseAddress, args.count)
}
