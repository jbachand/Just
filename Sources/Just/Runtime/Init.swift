// Init.swift — JUST_PORT.md §2.9 (Core v2 contract; owner: CORE-11).
// justRealmInit: builds one realm's core objects, then runs the table-driven builtin installer (BLT-00).

import Foundation

/// Fills `r` (allocated, uninitialised) as realm `index` and registers it. CORE-00 creates the objects
/// the engine itself needs (Object/Function/Error/Array prototypes, the global, the lexical record);
/// CORE-11 + BLT-00 grow this into justRealmInit (all builtin families, table-driven).
nonisolated func justRealmInit(_ h: JustHeapPtr, _ r: JustRealmPtr, index: UInt8) {
    let saved = h.pointee.realmIndex
    justSetRealmIndex(h, index)
    let n = Int(JustIntrinsic.count.rawValue)
    let intr = UnsafeMutablePointer<JustValue>.allocate(capacity: n)
    intr.initialize(repeating: .undefined, count: n)
    let nullRoot = justRootShape(h, proto: nil)
    let op = justNewObjectOnShape(h, nullRoot, classID: JustClass.object.rawValue, flags: JustObjFlags.immutableProto)
    let objectRoot = justRootShape(h, proto: op)
    let fp = justNewObjectOnShape(h, objectRoot, classID: JustClass.object.rawValue)
    let functionRoot = justRootShape(h, proto: fp)
    intr[Int(JustIntrinsic.objectProto.rawValue)] = .obj(op)
    intr[Int(JustIntrinsic.functionProto.rawValue)] = .obj(fp)
    let ep = justNewObjectOnShape(h, objectRoot, classID: JustClass.object.rawValue)
    intr[Int(JustIntrinsic.errorProto.rawValue)] = .obj(ep)
    let errorRoot = justRootShape(h, proto: ep)
    for k in [JustIntrinsic.evalErrorProto, .rangeErrorProto, .referenceErrorProto, .syntaxErrorProto, .typeErrorProto,
              .uriErrorProto, .aggregateErrorProto] {
        intr[Int(k.rawValue)] = .obj(justNewObjectOnShape(h, errorRoot, classID: JustClass.object.rawValue))
    }
    let ap = justNewObjectOnShape(h, objectRoot, classID: JustClass.array.rawValue)    // BLT-10: an Array exotic object (length 0)
    intr[Int(JustIntrinsic.arrayProto.rawValue)] = .obj(ap)
    let global = justNewObjectOnShape(h, objectRoot, classID: JustClass.global.rawValue)
    let globalLex = justNewObjectOnShape(h, nullRoot, classID: JustClass.object.rawValue)
    r.initialize(to: JustRealm(heap: h, index: index, intrinsics: intr, global: global, globalLex: globalLex,
                               objectRoot: objectRoot, functionRoot: functionRoot, nullRoot: nullRoot,
                               arrayShape: justRootShape(h, proto: ap),
                               // Arguments objects share Object.prototype, but their common transitions
                               // are independent of arbitrary keys added to ordinary objects.
                               argumentsShape: justRootShape(h, proto: op, classKey: JustClass.arguments.rawValue),
                               mappedArgumentsShape: justRootShape(h, proto: op, classKey: JustClass.mappedArguments.rawValue),
                               iterResultShape: objectRoot, regexpMatchShape: objectRoot, promiseShape: nil,
                               protectors: ~0, random: (0x9E37_79B9_7F4A_7C15, 0xBF58_476D_1CE4_E5B9),
                               templateCache: nil, regexpCache: nil, idl: nil, host: nil))
    h.pointee.realms[Int(index)] = r
    justSetRealmIndex(h, saved)
    justInstallBuiltins(h, r)    // BLT-00: the table-driven families (a no-op until a package appends one)
}

