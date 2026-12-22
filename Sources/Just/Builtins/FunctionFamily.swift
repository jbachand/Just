// FunctionFamily.swift — BLT-03: the Function family (ES §20.2): Function.prototype (itself a callable native that
// returns undefined), call / apply / bind / @@hasInstance, the legacy `caller` / `arguments` accessors, and
// %ThrowTypeError%. toString is in FunctionToString.swift; the constructors (Function, GeneratorFunction,
// AsyncFunction, AsyncGeneratorFunction) and CreateDynamicFunction are in FunctionDynamic.swift.
//
// Behaviour and texts are JavaScriptCore's (probed with the system jsc; texts via Scripts/just_jsc_probes.js):
//   * `caller` / `arguments` live on Function.prototype as accessor pairs (four distinct natives, as in jsc). The getter
//     answers null for a sloppy ordinary function (jsc also reports the live caller / arguments of a function that is
//     on the stack: not done here, see the package report) and throws "'arguments', 'callee', and 'caller' cannot be
//     accessed in this context." for everything else (strict, arrow, method, class, generator, async, native, bound,
//     non-function); the setter is a no-op for the same sloppy functions and throws otherwise.
//   * %ThrowTypeError% (strict `arguments.callee`) is one frozen native: length 0 and name "" non-configurable, not
//     extensible, throwing the same text.
//   * bind: own `length` then `name` ("bound " + target name; a non-string name counts as ""), both configurable.
//
// Realm set-up (`justFunctionRealmPrepare`, called by the installer before the families): Function.prototype was made
// by justRealmInit as a plain object (it is the [[Prototype]] of `functionRoot`, so it cannot be replaced); it is
// turned into a native function in place (class nativeFunction, body `justFunctionProtoBody`, name ""), and
// %ThrowTypeError% is created into its intrinsic slot.

import Foundation

// MARK: Function.prototype itself and %ThrowTypeError%

/// Function.prototype(): accepts any arguments and returns undefined (not a constructor).
nonisolated let justFunctionProtoBody: JustNativeFn = { _, _, _, _, _ in JustValue.undefined.bits }

/// %ThrowTypeError% and every refused caller/arguments access.
@inline(never) nonisolated func justThrowRestrictedProperty(_ h: JustHeapPtr) -> UInt64 {
    justThrow(h, .typeError, .restrictedFunctionProperty).bits
}

nonisolated private let justThrowTypeErrorFn: JustNativeFn = { hp, _, _, _, _ in justThrowRestrictedProperty(justHeap(hp)) }

/// Called once per realm (current realm entered) before the families install: Function.prototype becomes callable and
/// %ThrowTypeError% exists.
nonisolated func justFunctionRealmPrepare(_ h: JustHeapPtr) {
    let intr = h.pointee.realm.pointee.intrinsics
    if let fp = justIntrinsicObject(h, .functionProto), fp.pointee.classID != JustClass.nativeFunction.rawValue {
        precondition(fp.pointee.shape.pointee.count == 0, "BLT-03: Function.prototype already has properties")
        fp.pointee.classID = JustClass.nativeFunction.rawValue
        fp.pointee.a = UInt64(UInt(bitPattern: unsafeBitCast(justFunctionProtoBody, to: UnsafeRawPointer.self)))
        fp.pointee.b = unsafeBitCast(JustNativeMeta(magic: 0, length: 0, flags: 0, nData: 0, pad: 0), to: UInt64.self)
        fp.pointee.u32 = justStaticAtom(h, "")
    }
    if justIntrinsicObject(h, .throwTypeError) == nil {
        let t = justNewNative(h, justThrowTypeErrorFn, name: justStaticAtom(h, ""), length: 0)
        let o = t.objPtr
        justSetOwn(h, o, JA.length, .int(0), flags: 0)
        justSetOwn(h, o, JA.name, justNewStringASCII(h, ""), flags: 0)
        _ = justPreventExtensions(h, o)
        intr[Int(JustIntrinsic.throwTypeError.rawValue)] = t          // owned by the realm
    }
}

// MARK: call / apply

/// Function.prototype.call(thisArg, ...args)
nonisolated let justFunctionCall: JustNativeFn = { hp, this, argv, argc, native in
    let h = justHeap(hp)
    let f = JustValue(bits: this)
    if justForwardFunctionNative(h, f, native, argv, justArgc(argc), apply: false) { return JustValue.exception.bits }
    if !justIsCallable(h, f) { return justThrowNotCallable(h, f).bits }
    let n = justArgc(argc)
    let rest = n > 1 ? UnsafePointer(argv.assumingMemoryBound(to: JustValue.self) + 1) : nil
    return justCall(h, f, justArg(argv, argc, 0), rest, n > 1 ? n - 1 : 0).bits
}

/// Function.prototype.apply(thisArg, argArray): CreateListFromArrayLike, then Call.
nonisolated let justFunctionApply: JustNativeFn = { hp, this, argv, argc, native in
    let h = justHeap(hp)
    let f = JustValue(bits: this)
    if justForwardFunctionNative(h, f, native, argv, justArgc(argc), apply: true) { return JustValue.exception.bits }
    if !justIsCallable(h, f) { return justThrowNotCallable(h, f).bits }
    let thisArg = justArg(argv, argc, 0)
    let arr = justArg(argv, argc, 1)
    if arr.isUndefinedOrNull { return justCall(h, f, thisArg, nil, 0).bits }
    guard arr.isObj else {   // PARSE-24: jsc completes this one from the call site ("(evaluating 'f.apply(null, 1)')")
        return justThrowAppended(h, .typeError, justMsgText(.applyNotArrayLike).description, JustAppender.evaluating).bits
    }
    return justApplyArrayLike(h, f, thisArg, arr.objPtr).bits
}

/// Call `f` with the elements of the array-like `o` (borrowed). jsc reports an argument list longer than the VM stack
/// can hold as a stack overflow, before reading any element.
@inline(never) nonisolated func justApplyArrayLike(_ h: JustHeapPtr, _ f: JustValue, _ thisArg: JustValue,
                                                    _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let lv = justGet(h, o, JA.length)
    if lv.isException { return lv }
    let lenOpt = justToLength(h, lv)
    justFree(h, lv)
    guard let len64 = lenOpt else { return .exception }
    let used = (h.pointee.vmSP ?? h.pointee.stack) - h.pointee.stack
    if len64 > Int64(max(0, h.pointee.stackCap - used - 64)) { return justThrow(h, .rangeError, .stackOverflow) }
    let n = Int(len64)
    if n == 0 { return justCall(h, f, thisArg, nil, 0) }
    let buf = UnsafeMutablePointer<JustValue>.allocate(capacity: n)
    var filled = 0
    defer { for i in 0..<filled { justFree(h, buf[i]) }; buf.deallocate() }
    while filled < n {
        let v = justGetIndex(h, o, UInt32(truncatingIfNeeded: filled))
        if v.isException { return v }
        buf[filled] = v
        filled += 1
    }
    return justCall(h, f, thisArg, buf, n)
}

// MARK: bind

/// Function.prototype.bind(thisArg, ...args) (ES §20.2.3.2).
nonisolated private let justFunctionBind: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let target = JustValue(bits: this)
    if !justIsCallable(h, target) { return justThrow(h, .typeError, .bindNotCallable).bits }
    let n = justArgc(argc)
    let extra = n > 1 ? n - 1 : 0
    let base = argv.assumingMemoryBound(to: JustValue.self)
    for i in 0..<extra { justDup(base[1 + i]) }
    justDup(target)
    let bt = justArg(argv, argc, 0)
    justDup(bt)
    let fv = justNewBoundFunction(h, target: target, boundThis: bt, boundArgs: extra > 0 ? UnsafePointer(base + 1) : nil, extra)
    let fo = fv.objPtr
    // length
    var len: JustValue = .int(0)
    let has = justHasOwn(h, target.objPtr, JA.length)
    if has < 0 { justFree(h, fv); return JustValue.exception.bits }
    if has == 1 {
        let tl = justGet(h, target.objPtr, JA.length)
        if tl.isException { justFree(h, fv); return tl.bits }
        if tl.isNumber {
            let remaining = tl.number.rounded(.towardZero) - Double(extra)
            if remaining > 0 { len = justNumber(remaining) }
        }
        justFree(h, tl)
    }
    justSetOwn(h, fo, JA.length, len, flags: UInt8(JP.configurable))
    // name
    let tn = justGet(h, target.objPtr, JA.name)
    if tn.isException { justFree(h, fv); return tn.bits }
    var b = JustStringBuilder(h, capacity: 16)
    b.append(ascii: "bound ")
    if tn.isString { b.append(string: tn) }
    justFree(h, tn)
    justSetOwn(h, fo, JA.name, b.finish(), flags: UInt8(JP.configurable))
    return fv.bits
}

// MARK: @@hasInstance

/// Function.prototype[@@hasInstance](V) = OrdinaryHasInstance(this, V).
nonisolated let justFunctionHasInstance: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let r = justOrdinaryHasInstance(h, JustValue(bits: this), justArg(argv, argc, 0))
    if r < 0 { return JustValue.exception.bits }
    return JustValue.bool(r == 1).bits
}

// MARK: caller / arguments

/// A sloppy ordinary bytecode function (the only kind whose legacy caller/arguments jsc exposes).
@inline(__always) nonisolated private func justHasLegacyCallerArguments(_ this: UInt64) -> Bool {
    let v = JustValue(bits: this)
    guard v.isObj, v.objPtr.pointee.classID == JustClass.bytecodeFunction.rawValue else { return false }
    let code = justFnCode(v.objPtr)
    return !code.pointee.isStrict && code.pointee.info.kind == JustFnKind.normal
}

nonisolated private let justFunctionLegacyGet: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    guard justHasLegacyCallerArguments(this) else { return justThrowRestrictedProperty(h) }
    let fn = JustValue(bits: this).objPtr
    guard fn.pointee.realm == h.pointee.realmIndex, var frame = h.pointee.vmFP else { return JustValue.null.bits }
    let first = h.pointee.frames
    while frame > first {
        frame -= 1
        if frame.pointee.fn != fn { continue }
        if justMagic(callee) == 0 {
            // The extension exposes a fresh snapshot with its own values, separate from any mapped arguments.
            let count = Int(frame.pointee.actualArgCount)
            let args = justNewArguments(h, UnsafePointer(frame.pointee.argv), count)
            justArgumentsProps(h, args.objPtr, count, callee: fn)
            return args.bits
        }
        guard frame > first else { break }
        let caller = (frame - 1).pointee
        guard let f = caller.fn, f.pointee.realm == fn.pointee.realm, !caller.code.pointee.isStrict else { break }
        switch caller.code.pointee.info.kind {
        case JustFnKind.normal, JustFnKind.arrow, JustFnKind.method, JustFnKind.getter, JustFnKind.setter:
            let result = JustValue.obj(f)
            justDup(result)
            return result.bits
        default:
            break
        }
        break
    }
    return JustValue.null.bits
}
nonisolated private let justFunctionLegacySet: JustNativeFn = { hp, this, _, _, _ in
    if justHasLegacyCallerArguments(this) { return JustValue.undefined.bits }
    return justThrowRestrictedProperty(justHeap(hp))
}

// MARK: Family

nonisolated let justFunctionFamily = JustFamily(
    protoSlot: .functionProto, ctorSlot: .functionCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: nil,
    ctor: (name: "Function", len: 1, fn: justFunctionCtor, flags: [.constructor]),
    globalName: .name("Function"),
    statics: [],
    protoMembers: [
        .constant(.atom(JA.length), .int(0), attrs: [.c]),
        .constant(.atom(JA.name), .string(""), attrs: [.c]),
        .method(.name("toString"), len: 0, justFunctionToString),
        .method(.atom(JA.apply), len: 2, justFunctionApply),
        .method(.atom(JA.call), len: 1, justFunctionCall),
        .method(.atom(JA.bind), len: 1, justFunctionBind),
        .accessor(.atom(JA.arguments), get: justFunctionLegacyGet, set: justFunctionLegacySet, attrs: [.c]),
        .accessor(.atom(JA.caller), get: justFunctionLegacyGet, set: justFunctionLegacySet, magic: 1, attrs: [.c]),
        .link(.atom(JA.constructor), .functionCtor, attrs: [.w, .c]),
        .method(.atom(JA.symHasInstance), len: 1, justFunctionHasInstance, attrs: []),
    ],
    species: false)
