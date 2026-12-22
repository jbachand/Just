// Class.swift — JUST_PORT.md §2.4 (Core v2 contract; owner after CORE-00: CORE-05).
// The class id enum and the per-class table every generic path (free, collector, property
// paths, call op) dispatches through (D13).

import Foundation

/// Built-in classes. APPEND-ONLY (never renumber). Typed-array kinds are contiguous.
public nonisolated enum JustClass: UInt16 {
    case object = 0, array, arguments, mappedArguments, error,
         bytecodeFunction, nativeFunction, boundFunction,
         number, string, boolean, symbol, bigint, date, regexp,
         map, set, weakMap, weakSet, weakRef, finalizationRegistry,
         arrayBuffer, sharedArrayBuffer, dataView,
         uint8ClampedArray, int8Array, uint8Array, int16Array, uint16Array, int32Array, uint32Array,
         float16Array, float32Array, float64Array, bigInt64Array, bigUint64Array,
         promise, proxy, generator, asyncGenerator, asyncFunctionState,
         arrayIterator, mapIterator, setIterator, stringIterator, regexpStringIterator,
         iteratorHelper, wrapForValidIterator, asyncFromSyncIterator, forInIterator,
         module, moduleNamespace, global, intlObject /* BLT-33 sub-kind in b */, wasmObject /* MISC-10 sub-kind in b */,
         rawJSON /* BLT-24: frozen null-proto {rawJSON: string}; slot 0 is the text */,
         disposableStack, asyncDisposableStack /* T262-DISP: a = internal resource array (owned), u32 = 1 once disposed */
    static let firstHost: UInt16 = 0x100          // justRegisterHostClass ids start here
}

nonisolated struct JustClassFlags: OptionSet {
    let rawValue: UInt16
    static let callable = JustClassFlags(rawValue: 1 << 0)
    static let constructor = JustClassFlags(rawValue: 1 << 1)
    static let exotic = JustClassFlags(rawValue: 1 << 2)
    static let host = JustClassFlags(rawValue: 1 << 3)
    static let hasPayload = JustClassFlags(rawValue: 1 << 4)
    static let keepsWrapperAlive = JustClassFlags(rawValue: 1 << 5)
    /// CORE-24: instances are IsHTMLDDA (typeof "undefined", ToBoolean false, `== null`); set per instance by justNewHostObject.
    static let isHTMLDDA = JustClassFlags(rawValue: 1 << 6)
}

// @convention(c) cannot name a pointer to a Swift struct: record parameters are raw pointers
// (`assumingMemoryBound(to: JustObject.self)` inside), the only deviation from JUST_PORT.md §2.4's spelling.
typealias JustFinalizeFn = @convention(c) (UnsafeMutableRawPointer /*heap*/, UnsafeMutableRawPointer /*JustObject*/) -> Void
/// Visit one owned JustValue (by bits). `ctx` is the collector's opaque state.
typealias JustVisitFn = @convention(c) (UnsafeMutableRawPointer /*ctx*/, UInt64) -> Void
typealias JustTraceFn = @convention(c) (UnsafeMutableRawPointer /*heap*/, UnsafeMutableRawPointer /*JustObject*/,
                                        JustVisitFn, UnsafeMutableRawPointer /*ctx*/) -> Void

/// One row per class. Generic code (free, collector, property paths, call op) dispatches only through this.
nonisolated struct JustClassInfo {
    var name: JustAtom = JA.null                   // @@toStringTag-independent class name (diagnostics)
    var flags: JustClassFlags = []
    var protoSlot: Int32 = -1                      // JustIntrinsic raw value of the default prototype, -1 none
    var finalize: JustFinalizeFn? = nil            // frees a/b payload only (slots/shape are generic)
    var trace: JustTraceFn? = nil                  // visits payload-owned values (slots are generic)
    var call: JustNativeFn? = nil                  // [[Call]] for callable non-function classes (bound, proxy, host)
    var construct: JustNativeFn? = nil             // [[Construct]]
    var exotic: UnsafePointer<JustExoticOps>? = nil  // nil = ordinary
}

nonisolated func justClassInfo(_ h: JustHeapPtr, _ id: UInt16) -> UnsafeMutablePointer<JustClassInfo> {
    h.pointee.classes + Int(id)
}

/// Exotic class (its objects get root shapes keyed by (proto, classID); ICs refuse them, D18).
@inline(__always) nonisolated func justClassIsExotic(_ h: JustHeapPtr, _ id: UInt16) -> Bool {
    h.pointee.classes[Int(id)].exotic != nil
}

nonisolated func justRegisterHostClass(_ h: JustHeapPtr, _ info: JustClassInfo) -> UInt16 {
    if h.pointee.classCount == h.pointee.classCap {
        let ncap = Int(h.pointee.classCap) * 2
        let n = UnsafeMutablePointer<JustClassInfo>.allocate(capacity: ncap)
        n.initialize(repeating: JustClassInfo(), count: ncap)
        n.update(from: h.pointee.classes, count: Int(h.pointee.classCount))
        h.pointee.classes.deallocate()
        h.pointee.classes = n
        h.pointee.classCap = Int32(ncap)
    }
    let id = UInt16(h.pointee.classCount)
    var row = info
    row.flags.insert(.host)
    if row.exotic != nil { row.flags.insert(.exotic) }
    h.pointee.classes[Int(id)] = row
    h.pointee.classCount &+= 1
    return id
}

/// Exotic internal methods. Return conventions: Int32 1 = true/found, 0 = false/absent, -1 = exception.
nonisolated struct JustExoticOps {
    var getOwnProperty: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom, UnsafeMutableRawPointer? /*JustPropDesc*/) -> Int32)? = nil
    var defineOwnProperty: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom, UnsafeRawPointer /*JustPropDesc*/, UInt32) -> Int32)? = nil
    var has: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom) -> Int32)? = nil
    var get: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom, UInt64 /*receiver*/) -> UInt64)? = nil
    var set: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom, UInt64 /*v, consumed*/, UInt64 /*receiver*/, UInt32 /*flags*/) -> Int32)? = nil
    var delete: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, JustAtom) -> Int32)? = nil
    var ownKeys: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, UnsafeMutableRawPointer /*JustValueList*/) -> Int32)? = nil
    var getPrototypeOf: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/) -> UInt64)? = nil
    var setPrototypeOf: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/, UInt64) -> Int32)? = nil
    var isExtensible: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/) -> Int32)? = nil
    var preventExtensions: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/) -> Int32)? = nil
    /// Lazy-member prototypes (§9c rule 2): materialise all members; called before any own-key observation.
    var reify: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer /*JustObject*/) -> Int32)? = nil
}

// MARK: Built-in rows (CORE-00 fills the classes that exist; packages fill theirs)

/// nativeFunction finalize: release the data slots (after the 4 inline slots) and, for a host-registered
/// function (`.hostIndex`), release its owner entry in the realm's host-function table (HOST-01 follow-up:
/// the closure and its captures no longer live until teardown).
nonisolated let justFinalizeNativeFunction: JustFinalizeFn = { hp, op in
    let p = op.assumingMemoryBound(to: JustObject.self)
    let meta = justNativeMetaOf(p)
    let h = hp.assumingMemoryBound(to: JustHeap.self)
    if JustNativeFlags(rawValue: meta.flags).contains(.hostIndex), meta.nData > 0 {
        justReleaseHostFunction(h, p)
    }
    let n = Int(meta.nData)
    var i = 0
    while i < n { justFree(h, justDataSlot(p, i).pointee); i &+= 1 }
}

/// nativeFunction trace (CORE-12): the data slots are owned values (promise resolving functions, revoke, ...).
nonisolated let justTraceNativeFunction: JustTraceFn = { _, op, visit, ctx in
    let p = op.assumingMemoryBound(to: JustObject.self)
    let n = Int(justNativeMetaOf(p).nData)
    var i = 0
    while i < n { justVisitValue(visit, ctx, justDataSlot(p, i).pointee); i &+= 1 }
}

/// Fills the static rows of a fresh class table.
nonisolated func justInitBuiltinClasses(_ t: UnsafeMutablePointer<JustClassInfo>) {
    t[Int(JustClass.object.rawValue)].protoSlot = JustIntrinsic.objectProto.rawValue
    t[Int(JustClass.error.rawValue)].protoSlot = JustIntrinsic.errorProto.rawValue
    t[Int(JustClass.array.rawValue)].protoSlot = JustIntrinsic.arrayProto.rawValue
    var f = t + Int(JustClass.bytecodeFunction.rawValue)
    f.pointee.flags = [.callable, .constructor, .hasPayload]
    f.pointee.protoSlot = JustIntrinsic.functionProto.rawValue
    // finalize nil: justFreeObject releases a bytecode function's var refs inline (hot path, measured).
    f = t + Int(JustClass.nativeFunction.rawValue)
    f.pointee.flags = [.callable]
    f.pointee.protoSlot = JustIntrinsic.functionProto.rawValue
    f.pointee.finalize = justFinalizeNativeFunction
    f.pointee.trace = justTraceNativeFunction
    f = t + Int(JustClass.boundFunction.rawValue)
    f.pointee.flags = [.callable, .hasPayload]
    f.pointee.protoSlot = JustIntrinsic.functionProto.rawValue
    f.pointee.finalize = justFinalizeBound
    f.pointee.trace = justTraceBound
    f.pointee.call = justBoundCall       // [[Call]] and [[Construct]] (the trampoline reads argc's construct bit)
    f.pointee.construct = justBoundCall
    t[Int(JustClass.proxy.rawValue)].flags = [.exotic, .hasPayload]
    justInitProxyClass(t)       // BLT-08: exotic ops + [[Call]]/[[Construct]] rows (Builtins/ProxyTrapsMore.swift)
    justInitPayloadClasses(t)   // CORE-05: payload classes' flags, finalize, trace
    justInitElementClasses(t)   // CORE-16: array / arguments / mappedArguments finalize + trace
    justInitSuspendClasses(t)   // CORE-20: generator / asyncFunctionState (VM/Suspend.swift)
    justInitAsyncGenClass(t)    // PARSE-20: asyncGenerator (VM/SuspendAsync.swift)
    justInitStackClasses(t)     // CORE-09: .error finalize (a captured stack never materialized, Runtime/Stack.swift)
    justInitModuleClasses(t)    // CORE-22: .moduleNamespace exotic + payload (Runtime/ModuleNamespace.swift)
}
