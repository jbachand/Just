// Generator.swift — BLT-07: %GeneratorPrototype%, %AsyncGeneratorPrototype%, %AsyncIteratorPrototype%,
// %IteratorPrototype%[@@iterator], and the GeneratorFunction / AsyncGeneratorFunction / AsyncFunction constructor +
// prototype objects, as BLT-00 families (supersedes CORE-20's first-use %GeneratorPrototype% in VM/Suspend.swift; the
// resume logic below is CORE-20's, unchanged). Shapes follow the jsc golden (Tests/JustTests/Golden/intrinsics.jsc.txt).
//
// The prototype objects reference each other (Generator.prototype.constructor = GeneratorFunction.prototype,
// GeneratorFunction.prototype.prototype = Generator.prototype), so each pair is three families in order:
//   1. the instance prototype with next/return/throw,
//   2. the function constructor + its prototype (constructor, prototype, @@toStringTag),
//   3. a tail on the instance prototype (constructor, @@toStringTag), reusing the slot family 1 filled.
//
// Gaps (listed in the package report):
//   * The constructors (`GeneratorFunction("yield 1")`) are CreateDynamicFunction, BLT-03's: they call
//     `justCreateDynamicFunctionHook` and abort as unsupported (op -18) until BLT-03 sets it.
//   * Until BLT-03 installs %Function%, the constructors' [[Prototype]] is Function.prototype instead of %Function%
//     (installer fallback in Tables.swift; IntrinsicSnapshotTests tolerates exactly that).
//   * AsyncGenerator.prototype.next/return/throw: the brand check rejects with jsc's TypeError on CORE-20's promise
//     core; AsyncGeneratorEnqueue/Resume need async-generator objects, which the compiler refuses today, so a real
//     async generator `this` aborts as unsupported (op -18).
//   * Closures of generator / async / async-generator code still get Function.prototype as [[Prototype]]
//     (justClosure in VM/JustVM.swift uses functionRoot for every kind).

import Foundation

// MARK: - %GeneratorPrototype% next / return / throw (ES 27.5.3, GeneratorResume / GeneratorResumeAbrupt; CORE-20 logic)

/// %GeneratorPrototype%.next / return / throw (magic = JustResumeMode).
nonisolated let justGeneratorResumeNative: JustNativeFn = { hp, thisBits, argv, argc, callee in
    let h = justHeap(hp)
    let this = JustValue(bits: thisBits)
    let mode = UInt8(truncatingIfNeeded: justMagic(callee))
    guard this.isObj, this.objPtr.pointee.classID == JustClass.generator.rawValue else {
        return justThrow(h, .typeError, .notAGenerator).bits
    }
    let g = this.objPtr
    let rec = justSuspendRecord(g)
    let v = justArg(argv, argc, 0)
    if rec.pointee.state == JustGenState.executing { return justThrow(h, .typeError, .generatorExecuting).bits }
    if rec.pointee.state == JustGenState.suspendedStart && mode != JustResumeMode.next {
        justSuspendDropParked(h, rec)                 // never started: completes without running
        rec.pointee.state = JustGenState.completed
    }
    if rec.pointee.state == JustGenState.completed {
        switch mode {
        case JustResumeMode.next: return justIterResult(h, .undefined, done: true).bits
        case JustResumeMode.returning: return justIterResult(h, justDupped(v), done: true).bits
        default: return justThrowValue(h, justDupped(v)).bits
        }
    }
    let r = justSuspendResume(h, g, rec, justDupped(v), mode)
    if r.isException {
        if rec.pointee.state == JustGenState.executing { rec.pointee.state = JustGenState.completed }
        return r.bits
    }
    if rec.pointee.state == JustGenState.suspendedYield {
        if rec.pointee.rawYield { rec.pointee.rawYield = false; return r.bits }
        return justIterResult(h, r, done: false).bits
    }
    rec.pointee.state = JustGenState.completed
    return justIterResult(h, r, done: true).bits
}

/// %IteratorPrototype%[@@iterator] and %AsyncIteratorPrototype%[@@asyncIterator]: return this.
nonisolated let justIteratorSelf: JustNativeFn = { _, thisBits, _, _, _ in
    let v = JustValue(bits: thisBits); justDup(v); return v.bits
}

// MARK: - %AsyncGeneratorPrototype% next / return / throw (ES 27.6.1)

// %AsyncGeneratorPrototype% next / return / throw = PARSE-20's `justAsyncGenResumeNative` (VM/SuspendAsync.swift).

// MARK: - GeneratorFunction / AsyncGeneratorFunction / AsyncFunction constructors

// The constructors are BLT-03's CreateDynamicFunction natives (Builtins/FunctionDynamic.swift).
nonisolated private let justGeneratorFunctionCtor = justDynGeneratorFunctionCtor
nonisolated private let justAsyncGeneratorFunctionCtor = justDynAsyncGeneratorFunctionCtor
nonisolated private let justAsyncFunctionCtor = justDynAsyncFunctionCtor

// MARK: - Families

nonisolated private func justProtoOnlyFamily(_ slot: JustIntrinsic, parent: JustIntrinsic?, cls: JustClass?,
                                             _ rows: [JustMember]) -> JustFamily {
    JustFamily(protoSlot: slot, ctorSlot: nil, protoProto: parent, ctorProto: .objectProto, instanceClass: cls,
               ctor: nil, globalName: nil, statics: [], protoMembers: rows, species: false)
}

/// A function constructor (not a global) and its prototype: constructor, [prototype], @@toStringTag (all --C).
nonisolated private func justFunctionCtorFamily(_ protoSlot: JustIntrinsic, _ ctorSlot: JustIntrinsic, name: StaticString,
                                                _ fn: JustNativeFn, instances: JustIntrinsic?) -> JustFamily {
    var rows: [JustMember] = [.link(.atom(JA.constructor), ctorSlot, attrs: [.c])]
    if let i = instances { rows.append(.link(.atom(JA.prototype), i, attrs: [.c])) }
    rows.append(.tag(name))
    return JustFamily(protoSlot: protoSlot, ctorSlot: ctorSlot, protoProto: .functionProto, ctorProto: .functionCtor,
                      instanceClass: nil, ctor: (name: name, len: 1, fn: fn, flags: [.ctorOrFunc]), globalName: nil,
                      statics: [], protoMembers: rows, species: false)
}

nonisolated private func justResumeRows(_ fn: JustNativeFn) -> [JustMember] {
    [.method(.atom(JA.next), len: 1, fn, magic: Int16(JustResumeMode.next)),
     .method(.atom(JA.return_), len: 1, fn, magic: Int16(JustResumeMode.returning)),
     .method(.atom(JA.throw_), len: 1, fn, magic: Int16(JustResumeMode.throwing))]
}

/// %AsyncIteratorPrototype%: [Symbol.asyncIterator]() { return this }.
nonisolated let justAsyncIteratorProtoFamily = justProtoOnlyFamily(.asyncIteratorProto, parent: nil, cls: nil, [
    .method(.atom(JA.symAsyncIterator), len: 0, justIteratorSelf),
    .method(.atom(JA.symAsyncDispose), len: 0, justAsyncIteratorProtoAsyncDispose)])    // T262-DISP

/// Generator: %GeneratorPrototype% (inherits %IteratorPrototype%), %GeneratorFunction%, %GeneratorFunction.prototype%.
nonisolated let justGeneratorFamilies: [JustFamily] = [
    justProtoOnlyFamily(.generatorProto, parent: .iteratorProto, cls: .generator, justResumeRows(justGeneratorResumeNative)),
    justFunctionCtorFamily(.generatorFunctionProto, .generatorFunctionCtor, name: "GeneratorFunction",
                           justGeneratorFunctionCtor, instances: .generatorProto),
    justProtoOnlyFamily(.generatorProto, parent: .iteratorProto, cls: nil, [
        .link(.atom(JA.constructor), .generatorFunctionProto, attrs: [.c]), .tag("Generator")]),
]

/// AsyncGenerator: %AsyncGeneratorPrototype% (inherits %AsyncIteratorPrototype%) and its function constructor.
nonisolated let justAsyncGeneratorFamilies: [JustFamily] = [
    justProtoOnlyFamily(.asyncGeneratorProto, parent: .asyncIteratorProto, cls: .asyncGenerator,
                        justResumeRows(justAsyncGenResumeNative)),
    justFunctionCtorFamily(.asyncGeneratorFunctionProto, .asyncGeneratorFunctionCtor, name: "AsyncGeneratorFunction",
                           justAsyncGeneratorFunctionCtor, instances: .asyncGeneratorProto),
    justProtoOnlyFamily(.asyncGeneratorProto, parent: .asyncIteratorProto, cls: nil, [
        .link(.atom(JA.constructor), .asyncGeneratorFunctionProto, attrs: [.c]), .tag("AsyncGenerator")]),
]

/// %AsyncFunction% and %AsyncFunction.prototype% (no instance prototype).
nonisolated let justAsyncFunctionFamily = justFunctionCtorFamily(.asyncFunctionProto, .asyncFunctionCtor, name: "AsyncFunction",
                                                                 justAsyncFunctionCtor, instances: nil)

/// Every BLT-07 family in dependency order (one entry in justBuiltinFamilies).
nonisolated let justGeneratorPackageFamilies: [JustFamily] =
    [justAsyncIteratorProtoFamily] + justGeneratorFamilies + justAsyncGeneratorFamilies + [justAsyncFunctionFamily]

// MARK: - Intrinsic getters (realms built without the registered families install on first use)

/// %IteratorPrototype%[@@iterator] row; BLT-06's Iterator family takes this row over in its own JSC order.
nonisolated let justIteratorProtoSelfRows: [JustMember] = [.method(.atom(JA.symIterator), len: 0, justIteratorSelf),
                                                             .method(.atom(JA.symDispose), len: 0, justIteratorProtoDispose)]   // T262-DISP

/// %IteratorPrototype% (made here, with @@iterator, if no package installed it yet; BLT-06 supersedes this).
nonisolated func justIteratorProtoObject(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
    if let p = justIntrinsicObject(h, .iteratorProto) { return p }
    let p = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    justDefineMembers(h, p, justIteratorProtoSelfRows)
    h.pointee.realm.pointee.intrinsics[Int(JustIntrinsic.iteratorProto.rawValue)] = .obj(p)   // owned by the realm
    return p
}

/// %GeneratorPrototype% (justBuiltinFamilies installs it; a pristine realm gets the generator families now).
nonisolated func justGeneratorProtoObject(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
    if let p = justIntrinsicObject(h, .generatorProto) { return p }
    for f in justGeneratorFamilies { justInstallFamily(h, f, defs: nil) }
    return justIntrinsicObject(h, .generatorProto)!
}

/// %AsyncGeneratorPrototype% (as above, with %AsyncIteratorPrototype% first when missing).
nonisolated func justAsyncGeneratorProtoObject(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> {
    if let p = justIntrinsicObject(h, .asyncGeneratorProto) { return p }
    if justIntrinsicObject(h, .asyncIteratorProto) == nil { justInstallFamily(h, justAsyncIteratorProtoFamily, defs: nil) }
    for f in justAsyncGeneratorFamilies { justInstallFamily(h, f, defs: nil) }
    return justIntrinsicObject(h, .asyncGeneratorProto)!
}
