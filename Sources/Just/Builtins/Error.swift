// Error.swift — BLT-04: Error, the NativeErrors and AggregateError (ES 20.5, plus JSC's Error.isError /
// Error.captureStackTrace / Error.stackTraceLimit). One family per constructor, installed by BLT-00's tables; one
// native constructor body shared by all eight (the error type travels in the function's magic).
//
// Layout facts, all captured from the system jsc (Golden/intrinsics.jsc.txt):
//   Error:            length 1; statics stackTraceLimit {WEC} = 100, captureStackTrace (0), isError (1)
//   Error.prototype:  toString, name, message, constructor (ordinary object, no [[ErrorData]])
//   NativeError(...): length 1, [[Prototype]] = Error; AggregateError length 2; prototype: name, message, constructor
// Instances are class `.error` objects whose `u32` holds the JustErrorType. Own keys on construction follow JSC /
// the spec: message (if not undefined), cause (if options has it), errors (AggregateError). JSC evaluates
// ToString(message), then options.cause, then iterates `errors` (probed: "msg,cause,iter").
//
// Stacks are CORE-09's (Runtime/Stack.swift): each constructed error goes through `justErrorAttachStack` ->
// `justErrorCaptureStack`, and the `captureStackTrace` row is `justErrorCaptureStackTraceFn`.

import Foundation

// MARK: - CORE-09 hooks

/// Called with every error object a JS-level constructor builds, after its own properties exist (key order: message,
/// cause, then CORE-09's line/column/sourceURL/stack).
@inline(__always) nonisolated func justErrorAttachStack(_ h: JustHeapPtr, _ err: UnsafeMutablePointer<JustObject>) {
    justErrorCaptureStack(h, .obj(err))
}

// MARK: - Constructors

/// The [[Prototype]] a new error gets: newTarget.prototype when that is an object, else the intrinsic prototype of
/// the realm of newTarget (GetPrototypeFromConstructor). `newTarget === callee` skips the read: a built-in
/// constructor's `prototype` is neither writable nor configurable.
@inline(__always) nonisolated private func justErrorProto(_ h: JustHeapPtr, _ type: JustErrorType, _ nt: JustValue,
                                                          _ callee: UnsafeMutableRawPointer)
    -> UnsafeMutablePointer<JustObject>?? {
    let slot = justErrorProtoSlot(type)
    if nt.bits == JustValue.obj(justCallee(callee)).bits { return .some(justIntrinsicObject(h, slot)) }
    return justErrorProtoSlow(h, slot, nt)
}

@inline(never) nonisolated private func justErrorProtoSlow(_ h: JustHeapPtr, _ slot: JustIntrinsic, _ nt: JustValue)
    -> UnsafeMutablePointer<JustObject>?? {
    guard nt.isObj else { return .some(justIntrinsicObject(h, slot)) }
    let pv = justGet(h, nt.objPtr, JA.prototype)
    if pv.isException { return nil }
    defer { justFree(h, pv) }
    if pv.isObj { return .some(pv.objPtr) }
    // Not an object: the intrinsic of newTarget's realm.
    let ri = Int(nt.objPtr.pointee.realm)
    if let r = h.pointee.realms[ri] {
        let v = r.pointee.intrinsics[Int(slot.rawValue)]
        if v.isObj { return .some(v.objPtr) }
    }
    return .some(justIntrinsicObject(h, slot))
}

/// Error(message, options) / NativeError(message, options) / AggregateError(errors, message, options): callable
/// with or without `new` (no `new` = new.target is the function itself).
@inline(__always) nonisolated private func justErrorBuild(_ hp: UnsafeMutableRawPointer, _ this: UInt64, _ argv: UnsafeMutableRawPointer,
                                                         _ argc: Int32, _ callee: UnsafeMutableRawPointer, _ type: JustErrorType) -> UInt64 {
    let h = justHeap(hp)
    let nt = justIsConstruct(argc) ? JustValue(bits: this) : JustValue.obj(justCallee(callee))
    guard let protoOpt = justErrorProto(h, type, nt, callee) else { return JustValue.exception.bits }
    let o = justNewObject(h, proto: protoOpt, class: .error)
    o.pointee.u32 = UInt32(type.rawValue)
    let base = type == .aggregateError ? 1 : 0
    let msg = justArg(argv, argc, base)
    if !msg.isUndefined {
        let s = justToString(h, msg)
        if s.isException { justFree(h, .obj(o)); return JustValue.exception.bits }
        justSetOwn(h, o, JA.message, s, flags: UInt8(JP.wc))
    }
    let options = justArg(argv, argc, base + 1)
    if options.isObj {
        let has = justHas(h, options.objPtr, JA.cause)
        if has < 0 { justFree(h, .obj(o)); return JustValue.exception.bits }
        if has == 1 {
            let c = justGet(h, options.objPtr, JA.cause)
            if c.isException { justFree(h, .obj(o)); return JustValue.exception.bits }
            justInstallErrorCause(h, .obj(o), cause: c)
        }
    }
    if type == .aggregateError {
        var list = JustValueList(ptr: nil, count: 0, cap: 0)
        if !justIterableToList(h, justArg(argv, argc, 0), &list) {
            justListFree(h, &list)
            justFree(h, .obj(o))
            return JustValue.exception.bits
        }
        let arr: JustValue
        if let p = list.ptr {
            arr = justNewArrayFrom(h, p, list.count, consume: true)     // the elements move into the array
            p.deallocate()
        } else {
            arr = justNewArray(h, capacity: 0)
        }
        justSetOwn(h, o, JA.errors, arr, flags: UInt8(JP.wc))
    }
    justErrorAttachStack(h, o)
    return JustValue.obj(o).bits
}

// The table's constructor tuple carries no magic, so each of the eight is a thin non-capturing wrapper.
nonisolated let justErrorCtorError: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .error) }
nonisolated let justErrorCtorEval: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .evalError) }
nonisolated let justErrorCtorRange: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .rangeError) }
nonisolated let justErrorCtorReference: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .referenceError) }
nonisolated let justErrorCtorSyntax: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .syntaxError) }
nonisolated let justErrorCtorType: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .typeError) }
nonisolated let justErrorCtorURI: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .uriError) }
nonisolated let justErrorCtorAggregate: JustNativeFn = { hp, t, a, c, f in justErrorBuild(hp, t, a, c, f, .aggregateError) }

// MARK: - Error.prototype.toString, Error.isError, Error.captureStackTrace

/// ES 20.5.3.4: name defaults to "Error", message to ""; empty parts are dropped. Non-objects: JSC's generic
/// "Type error".
nonisolated let justErrorProtoToString: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    guard t.isObj else { return justThrow(h, .typeError, .genericTypeError).bits }
    let nv = justGet(h, t.objPtr, JA.name)
    if nv.isException { return JustValue.exception.bits }
    let name = nv.isUndefined ? justNewStringASCII(h, "Error") : justToString(h, nv)
    justFree(h, nv)
    if name.isException { return JustValue.exception.bits }
    let mv = justGet(h, t.objPtr, JA.message)
    if mv.isException { justFree(h, name); return JustValue.exception.bits }
    let msg = mv.isUndefined ? justNewStringASCII(h, "") : justToString(h, mv)
    justFree(h, mv)
    if msg.isException { justFree(h, name); return JustValue.exception.bits }
    if justStringLength(name) == 0 { justFree(h, name); return msg.bits }
    if justStringLength(msg) == 0 { justFree(h, msg); return name.bits }
    return justConcat(h, justConcat(h, name, justNewStringASCII(h, ": ")), msg).bits
}

/// Error.isError(v): true for any object with [[ErrorData]] (class .error: every Error/NativeError/AggregateError
/// instance), false for prototypes, look-alikes and primitives.
nonisolated let justErrorIsError: JustNativeFn = { hp, this, argv, argc, callee in
    justIsError(justArg(argv, argc, 0)) ? JustValue.trueValue.bits : JustValue.falseValue.bits
}

// MARK: - Families

nonisolated private let justErrorCtorFlags: JustNativeFlags = [.constructor, .ctorOrFunc]
nonisolated private func justNativeErrorMembers(_ name: StaticString, _ ctor: JustIntrinsic) -> [JustMember] {
    [.constant(.name("name"), .string(name), attrs: [.w, .c]),
     .constant(.name("message"), .string(""), attrs: [.w, .c]),
     .link(.name("constructor"), ctor, attrs: [.w, .c])]
}

/// One NativeError family (ctor [[Prototype]] = %Error%, prototype [[Prototype]] = %Error.prototype%).
nonisolated private func justNativeErrorFamily(_ name: StaticString, len: UInt8, _ fn: @escaping JustNativeFn, proto: JustIntrinsic, ctor: JustIntrinsic) -> JustFamily {
    JustFamily(protoSlot: proto, ctorSlot: ctor, protoProto: .errorProto, ctorProto: .errorCtor, instanceClass: nil,
               ctor: (name, len, fn, justErrorCtorFlags), globalName: .name(name),
               statics: [], protoMembers: justNativeErrorMembers(name, ctor), species: false)
}

/// Error first (the NativeErrors link to %Error%), then EvalError ... URIError, AggregateError (global order is
/// BLT-00's golden, not this order). 
nonisolated let justErrorFamilies: [JustFamily] = [
    JustFamily(protoSlot: .errorProto, ctorSlot: .errorCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
               ctor: ("Error", 1, justErrorCtorError, justErrorCtorFlags), globalName: .name("Error"),
               statics: [.constant(.name("stackTraceLimit"), .int(100), attrs: [.w, .e, .c]),
                         .method(.name("captureStackTrace"), len: 0, justErrorCaptureStackTraceFn),
                         .method(.name("isError"), len: 1, justErrorIsError)],
               protoMembers: [.method(.name("toString"), len: 0, justErrorProtoToString),
                              .constant(.name("name"), .string("Error"), attrs: [.w, .c]),
                              .constant(.name("message"), .string(""), attrs: [.w, .c]),
                              .link(.name("constructor"), .errorCtor, attrs: [.w, .c])],
               species: false),
    justNativeErrorFamily("EvalError", len: 1, justErrorCtorEval, proto: .evalErrorProto, ctor: .evalErrorCtor),
    justNativeErrorFamily("RangeError", len: 1, justErrorCtorRange, proto: .rangeErrorProto, ctor: .rangeErrorCtor),
    justNativeErrorFamily("ReferenceError", len: 1, justErrorCtorReference, proto: .referenceErrorProto, ctor: .referenceErrorCtor),
    justNativeErrorFamily("SyntaxError", len: 1, justErrorCtorSyntax, proto: .syntaxErrorProto, ctor: .syntaxErrorCtor),
    justNativeErrorFamily("TypeError", len: 1, justErrorCtorType, proto: .typeErrorProto, ctor: .typeErrorCtor),
    justNativeErrorFamily("URIError", len: 1, justErrorCtorURI, proto: .uriErrorProto, ctor: .uriErrorCtor),
    justNativeErrorFamily("AggregateError", len: 2, justErrorCtorAggregate, proto: .aggregateErrorProto, ctor: .aggregateErrorCtor),
]
