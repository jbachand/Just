// FunctionDynamic.swift — BLT-03: the four function constructors (ES §20.2.1 Function, §27.3.1 GeneratorFunction,
// §27.4.1 AsyncGeneratorFunction, §27.7.1 AsyncFunction) over one CreateDynamicFunction (§20.2.1.1.1).
//
//   1. ToString every argument in order (parameters, then the body; jsc order), parameters joined with ",".
//   2. Compile through the driver's `.functionBody` goal (Compiler/DynamicFunction.swift): SyntaxErrors are jsc's.
//   3. GetPrototypeFromConstructor(newTarget, the kind's %X.prototype%) — a call without `new` uses the constructor.
//   4. Run the compiled one-expression script in the constructor's realm (the native already runs there): it yields an
//      ordinary closure over the global environment. Its [[Prototype]] is set when it differs from what the VM gave it
//      (Function.prototype); its name atom is "anonymous" (not a binding, see DynamicFunction.swift).
//
// The three non-Function families carry only their constructors and the `%X.prototype%` objects (constructor link,
// @@toStringTag). Their `prototype` links to %GeneratorPrototype% / %AsyncGeneratorPrototype% are BLT-07's
// (IntrinsicSnapshotTests lists them as pending).

import Foundation

nonisolated enum JustDynamicFunctionKind: UInt8 { case normal, generator, async, asyncGenerator }

nonisolated func justCreateDynamicFunction(_ h: JustHeapPtr, kind: JustDynamicFunctionKind, newTarget: JustValue,
                                           _ argv: UnsafeMutableRawPointer, _ argc: Int32) -> JustValue {
    let n = justArgc(argc)
    var params: [UInt8] = []
    var body: [UInt8] = []
    for i in 0..<n {
        let string = justToString(h, justArg(argv, argc, i))
        if string.isException { return .exception }
        let bytes = justStringSourceBytes(string.strPtr)
        justFree(h, string)
        if i == n - 1 {
            body = bytes
        } else {
            if i > 0 { params.append(UInt8(ascii: ",")) }
            params.append(contentsOf: bytes)
        }
    }
    var o = JustDriverOptions(goal: .functionBody)
    o.functionAsync = kind == .async || kind == .asyncGenerator
    o.functionGenerator = kind == .generator || kind == .asyncGenerator
    o.filename = "anonymous"
    let out: JustDriver.Output
    do {
        out = try JustDriver.compile(body, heap: h, options: o, functionParams: params)
    } catch let e as JustDriverError {
        if case .unsupported = e { return justThrow(h, .error, e.message) }
        return justThrow(h, e.errorType, e.message)
    } catch {
        return justThrow(h, .error, "Just: \(error)")
    }
    let slot: JustIntrinsic
    switch kind {
    case .normal: slot = .functionProto
    case .generator: slot = .generatorFunctionProto
    case .async: slot = .asyncFunctionProto
    case .asyncGenerator: slot = .asyncGeneratorFunctionProto
    }
    let proto = justProtoFromConstructor(h, newTarget, slot)          // owned object, .null, or .exception
    if proto.isException { return proto }
    defer { justFree(h, proto) }
    let fv = justRun(h, out.code)
    if fv.isException || !fv.isObj { return fv }
    let f = fv.objPtr
    f.pointee.u32 = justStaticAtom(h, "anonymous")
    if proto.isObj, f.pointee.shape.pointee.proto != proto.objPtr {
        if justSetPrototypeOf(h, f, proto, throwOnFail: true) < 0 { justFree(h, fv); return .exception }
    }
    return fv
}

/// GetPrototypeFromConstructor (§10.1.14): newTarget.prototype when it is an object, else the intrinsic `slot` of
/// newTarget's realm (the current realm when newTarget is not an object). Owned; `.null` only when the intrinsic is
/// not installed.
nonisolated func justProtoFromConstructor(_ h: JustHeapPtr, _ nt: JustValue, _ slot: JustIntrinsic) -> JustValue {
    if nt.isObj {
        let pv = justGet(h, nt.objPtr, JA.prototype)
        if pv.isException || pv.isObj { return pv }
        justFree(h, pv)
        if let r = h.pointee.realms[Int(nt.objPtr.pointee.realm)] {
            let v = r.pointee.intrinsics[Int(slot.rawValue)]
            if v.isObj { justDup(v); return v }
        }
    }
    let v = justIntrinsic(h, slot)
    if v.isObj { justDup(v); return v }
    return .null
}

@inline(__always) nonisolated private func justDynamicCtor(_ hp: UnsafeMutableRawPointer, _ this: UInt64,
                                                           _ argv: UnsafeMutableRawPointer, _ argc: Int32,
                                                           _ callee: UnsafeMutableRawPointer,
                                                           _ kind: JustDynamicFunctionKind) -> UInt64 {
    let nt = justIsConstruct(argc) ? JustValue(bits: this) : JustValue.obj(justCallee(callee))
    return justCreateDynamicFunction(justHeap(hp), kind: kind, newTarget: nt, argv, argc).bits
}

nonisolated let justFunctionCtor: JustNativeFn = { hp, this, argv, argc, callee in
    justDynamicCtor(hp, this, argv, argc, callee, .normal)
}
nonisolated let justDynGeneratorFunctionCtor: JustNativeFn = { hp, this, argv, argc, callee in
    justDynamicCtor(hp, this, argv, argc, callee, .generator)
}
nonisolated let justDynAsyncFunctionCtor: JustNativeFn = { hp, this, argv, argc, callee in
    justDynamicCtor(hp, this, argv, argc, callee, .async)
}
nonisolated let justDynAsyncGeneratorFunctionCtor: JustNativeFn = { hp, this, argv, argc, callee in
    justDynamicCtor(hp, this, argv, argc, callee, .asyncGenerator)
}

// MARK: Families
// %GeneratorFunction% / %AsyncFunction% / %AsyncGeneratorFunction% and their prototypes are BLT-07's families
// (Builtins/Generator.swift); their constructors are the natives above.

/// BLT-03's families in dependency order (appended to `justBuiltinFamilies`).
nonisolated let justFunctionFamilies: [JustFamily] = [
    justFunctionFamily,
]
