// Realm.swift — JUST_PORT.md §2.9 (Core v2 contract; owner after CORE-00: CORE-11).
// Realm records: intrinsics, global, cached root shapes (D42, D43).

import Foundation

typealias JustRealmPtr = UnsafeMutablePointer<JustRealm>

/// Append-only intrinsic slots (replaces classProto[], ctx.xxx handles and by-name global lookups).
/// Packages append before `count`.
nonisolated enum JustIntrinsic: Int32 {
    case objectProto = 0, functionProto, objectCtor, functionCtor, arrayProto, arrayCtor, errorProto, errorCtor,
         evalErrorProto, rangeErrorProto, referenceErrorProto, syntaxErrorProto, typeErrorProto, uriErrorProto, aggregateErrorProto,
         iteratorProto, asyncIteratorProto, arrayIteratorProto, generatorProto, generatorFunctionProto,
         asyncFunctionProto, asyncGeneratorProto, asyncGeneratorFunctionProto, promiseProto, promiseCtor,
         regexpProto, regexpCtor, throwTypeError, arrayProtoValues /* … appended by packages … */
    // BLT-00: one slot per intrinsic the golden snapshot (Tests/JustTests/Golden/intrinsics.jsc.txt) names.
    // Namespace objects (Math, JSON, Reflect, Atomics) have no prototype: the object itself is the `*Object` slot.
    case evalErrorCtor, rangeErrorCtor, referenceErrorCtor, syntaxErrorCtor, typeErrorCtor, uriErrorCtor, aggregateErrorCtor,
         stringProto, stringCtor, numberProto, numberCtor, booleanProto, booleanCtor, symbolProto, symbolCtor,
         bigintProto, bigintCtor, dateProto, dateCtor, mapProto, mapCtor, setProto, setCtor,
         weakMapProto, weakMapCtor, weakSetProto, weakSetCtor, weakRefProto, weakRefCtor,
         finalizationRegistryProto, finalizationRegistryCtor,
         arrayBufferProto, arrayBufferCtor, sharedArrayBufferProto, sharedArrayBufferCtor, dataViewProto, dataViewCtor,
         typedArrayProto, typedArrayCtor,
         int8ArrayProto, int8ArrayCtor, uint8ArrayProto, uint8ArrayCtor, uint8ClampedArrayProto, uint8ClampedArrayCtor,
         int16ArrayProto, int16ArrayCtor, uint16ArrayProto, uint16ArrayCtor, int32ArrayProto, int32ArrayCtor,
         uint32ArrayProto, uint32ArrayCtor, float16ArrayProto, float16ArrayCtor, float32ArrayProto, float32ArrayCtor,
         float64ArrayProto, float64ArrayCtor, bigInt64ArrayProto, bigInt64ArrayCtor, bigUint64ArrayProto, bigUint64ArrayCtor,
         proxyCtor, reflectObject, jsonObject, mathObject, atomicsObject, iteratorCtor, evalFunction,
         mapIteratorProto, setIteratorProto, stringIteratorProto, regexpStringIteratorProto,
         iteratorHelperProto, wrapForValidIteratorProto, asyncFromSyncIteratorProto,
         generatorFunctionCtor, asyncFunctionCtor, asyncGeneratorFunctionCtor, arrayProtoUnscopables
    // BLT-33: Intl (installed on first touch of the global `Intl`, Builtins/Intl.swift). Keep contiguous: intlObject first,
    // intlSegmentIteratorProto last (justFamilyIsLazyIntl tests the range).
    case intlObject, intlCollatorProto, intlCollatorCtor, intlDateTimeFormatProto, intlDateTimeFormatCtor,
         intlDisplayNamesProto, intlDisplayNamesCtor, intlListFormatProto, intlListFormatCtor, intlLocaleProto, intlLocaleCtor,
         intlNumberFormatProto, intlNumberFormatCtor, intlPluralRulesProto, intlPluralRulesCtor,
         intlRelativeTimeFormatProto, intlRelativeTimeFormatCtor, intlSegmenterProto, intlSegmenterCtor,
         intlSegmentsProto, intlSegmentIteratorProto
    // T262-DISP: explicit resource management (Builtins/Disposable.swift)
    case suppressedErrorProto, suppressedErrorCtor, disposableStackProto, disposableStackCtor,
         asyncDisposableStackProto, asyncDisposableStackCtor
    case count
}

nonisolated struct JustRealm {
    var heap: JustHeapPtr
    var index: UInt8
    var intrinsics: UnsafeMutablePointer<JustValue>          // [JustIntrinsic.count], owned
    var global: UnsafeMutablePointer<JustObject>
    var globalLex: UnsafeMutablePointer<JustObject>          // script-scope let/const/class records
    var objectRoot, functionRoot, nullRoot, arrayShape, argumentsShape, mappedArgumentsShape,
        iterResultShape, regexpMatchShape: UnsafeMutablePointer<JustShape>    // immortal, no rc held
    var promiseShape: UnsafeMutablePointer<JustShape>?       // PERF-PROMISE: root of %Promise.prototype% (first use)
    var protectors: UInt32                                   // D57 bits; 1 = intact
    var random: (UInt64, UInt64)
    var templateCache: UnsafeMutableRawPointer?
    var regexpCache: UnsafeMutableRawPointer?
    var idl: UnsafeMutableRawPointer?                        // DOM-15 proto cache per interface
    var host: UnsafeMutableRawPointer?                       // JustHostState (DOM/SDK services), D106
}

/// runs justRealmInit (all builtin families)
nonisolated func justRealmCreate(_ h: JustHeapPtr) -> JustRealmPtr {
    var i = 0
    while i < 256, h.pointee.realms[i] != nil { i += 1 }
    precondition(i < 256, "JustRealm: more than 256 realms in one heap")
    let r = JustRealmPtr.allocate(capacity: 1)
    justRealmInit(h, r, index: UInt8(i))
    return r
}

nonisolated func justRealmDestroy(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    precondition(r != h.pointee.realm, "justRealmDestroy: the current realm")
    justTimersReleaseRealm(h, r.pointee.index)   // BRG-02: the global's timers (handlers + arguments)
    justWindowReleaseRealm(h, r)                 // BRG-19: animation-frame / idle callbacks, history states
    justFetchReleaseRealm(h, r)                  // BRG-10b: in-flight fetches (promises dropped, hops cancelled)
    justWorkersReleaseRealm(h, r)                // DOM-23: terminate the realm's workers, scope listeners
    justDOMPageRelease(h, r)                  // DOM-19: node wrappers the page map holds (before the IDL cache)
    if let state = justHostStateIfAny(r), let wasm = state.wasm { state.wasm = nil; wasm.release() }
    justIDLDetach(h, r)                       // DOM-15: the IDL cache's interface objects / prototypes / lazy state
    justRegExpRealmFree(h, r)                 // BLT-30: matcher scratch + legacy RegExp statics
    justTemplateRealmFree(h, r)
    for i in 0..<Int(JustIntrinsic.count.rawValue) { justFree(h, r.pointee.intrinsics[i]) }
    justFree(h, .obj(r.pointee.global))
    justFree(h, .obj(r.pointee.globalLex))
    h.pointee.realms[Int(r.pointee.index)] = nil
    r.pointee.intrinsics.deallocate()
    r.deallocate()
}

/// borrowed, current realm
@inline(__always) nonisolated func justIntrinsic(_ h: JustHeapPtr, _ i: JustIntrinsic) -> JustValue {
    h.pointee.realm.pointee.intrinsics[Int(i.rawValue)]
}

/// The intrinsic as an object pointer (nil while its package has not created it).
@inline(__always) nonisolated func justIntrinsicObject(_ h: JustHeapPtr, _ i: JustIntrinsic) -> UnsafeMutablePointer<JustObject>? {
    let v = justIntrinsic(h, i)
    return v.isObj ? v.objPtr : nil
}

/// borrowed
nonisolated func justGlobal(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustObject> { h.pointee.realm.pointee.global }

/// Make `r` the current realm (the call path does this when a callee's realm differs).
@inline(__always) nonisolated func justEnterRealm(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    h.pointee.realm = r
    justSetRealmIndex(h, r.pointee.index)
    h.pointee.realmGlobal = r.pointee.global      // PERF-1 mirror (the VM loop's global)
}

/// `h.realmIndex` and the VM's call-guard keys derived from it.
@inline(__always) nonisolated func justSetRealmIndex(_ h: JustHeapPtr, _ i: UInt8) {
    h.pointee.realmIndex = i
    h.pointee.realmKeyBC = UInt32(i) << 24 | UInt32(JustClass.bytecodeFunction.rawValue)
    h.pointee.realmKeyNative = UInt32(i) << 24 | UInt32(JustClass.nativeFunction.rawValue)
}

/// `justClassRealmWord(o) ^ h.realmKeyNative` of a bytecode function of the current realm.
nonisolated let justRealmBC = UInt32(JustClass.bytecodeFunction.rawValue ^ JustClass.nativeFunction.rawValue)

/// FIX-REALMCALL: an object's class + realm as one word (flags masked out), to compare with
/// `h.realmKeyBC` / `h.realmKeyNative`: equal = that class AND the current realm.
@inline(__always) nonisolated func justClassRealmWord(_ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UnsafeRawPointer(o).load(fromByteOffset: 4, as: UInt32.self) & 0xFF00_FFFF
}
