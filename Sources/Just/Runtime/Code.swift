// Code.swift — JUST_PORT.md §2.10 (Core v2 contract; owner after CORE-00: PARSE-15; VM fields → CORE-14).
// Compiled functions, their cold function info, inline caches and frames (the prototype's records).

import Foundation

/// Inline cache, one per property site, addressed by index from the instruction stream
/// (no pc hash, no side table probe).
nonisolated struct JustIC {
    var shape: UnsafeMutablePointer<JustShape>? = nil
    var holderShape: UnsafeMutablePointer<JustShape>? = nil   // proto hit: the holder's shape
    var holder: UnsafeMutablePointer<JustObject>? = nil       // proto hit (kept alive by `shape.proto`)
    var newShape: UnsafeMutablePointer<JustShape>? = nil      // add transition
    var slot: Int32 = 0
    var polyCount: Int32 = 0
    /// Polymorphic reads (SpiderMonkey/JSC): up to 4 more (shape → slot) entries
    /// for a read site that sees several shapes; nil until a second shape shows up.
    var poly: UnsafeMutablePointer<JustIC>? = nil
}

nonisolated let justPolyEntries: Int32 = 4

/// Record a read-site fill: the first shape goes in the primary entry; a different shape later goes in
/// the polymorphic entries (up to 4); beyond that the site is megamorphic and keeps taking the slow path.
nonisolated func justICFill(_ ic: UnsafeMutablePointer<JustIC>, _ e: JustIC) {
    if ic.pointee.shape == nil || ic.pointee.shape == e.shape {
        let poly = ic.pointee.poly, n = ic.pointee.polyCount
        ic.pointee = e
        ic.pointee.poly = poly; ic.pointee.polyCount = n
        return
    }
    if ic.pointee.poly == nil {
        let p = UnsafeMutablePointer<JustIC>.allocate(capacity: Int(justPolyEntries))
        p.initialize(repeating: JustIC(), count: Int(justPolyEntries))
        ic.pointee.poly = p
    }
    let p = ic.pointee.poly.unsafelyUnwrapped
    var k: Int32 = 0
    while k < ic.pointee.polyCount {
        if p[Int(k)].shape == e.shape { p[Int(k)] = e; return }
        k &+= 1
    }
    if ic.pointee.polyCount < justPolyEntries { p[Int(ic.pointee.polyCount)] = e; ic.pointee.polyCount &+= 1 }
}

nonisolated struct JustClosureVar {
    var isLocal: Bool     // captured from the parent's frame (else the parent's own var refs)
    var isArg: Bool
    var index: Int32
}

/// JustFunctionInfo.kind values.
nonisolated enum JustFnKind {
    static let normal: UInt8 = 0, arrow: UInt8 = 1, method: UInt8 = 2, getter: UInt8 = 3, setter: UInt8 = 4,
        classCtor: UInt8 = 5, derivedCtor: UInt8 = 6, generator: UInt8 = 7, async: UInt8 = 8, asyncGenerator: UInt8 = 9,
        asyncArrow: UInt8 = 10, classFieldInit: UInt8 = 11, staticBlock: UInt8 = 12, script: UInt8 = 13, module: UInt8 = 14,
        eval: UInt8 = 15
}
/// JustFunctionInfo.flags bits.
nonisolated enum JustFnFlags {
    static let strict: UInt16 = 1 << 0, needsArguments: UInt16 = 1 << 1, mappedArguments: UInt16 = 1 << 2,
        usesThis: UInt16 = 1 << 3, hasEval: UInt16 = 1 << 4, hasWith: UInt16 = 1 << 5, needsHomeObject: UInt16 = 1 << 6,
        simpleParams: UInt16 = 1 << 7, isPIFE: UInt16 = 1 << 8, lazy: UInt16 = 1 << 9, hasPrototype: UInt16 = 1 << 10,
        tailCalls: UInt16 = 1 << 11, mutedErrors: UInt16 = 1 << 12
}

/// The cold per-function record (D12), embedded in JustCode; never read by the VM loop.
/// Declared by CORE-00, filled by PARSE-15.
nonisolated struct JustFunctionInfo {
    var kind: UInt8 = JustFnKind.normal    // JustFnKind
    var flags: UInt16 = 0                  // JustFnFlags
    var length: UInt16 = 0
    var nameAtom: JustAtom = JA.null
    var fileAtom: JustAtom = JA.null
    var source: UnsafeMutablePointer<JustSource>? = nil   // shared, refcounted text (D40)
    var srcStart: UInt32 = 0, srcEnd: UInt32 = 0          // Function.prototype.toString span
    var positions: UnsafeMutablePointer<JustPosEntry>? = nil; var posCount: Int32 = 0   // sparse (D39)
    var consts: UnsafeMutablePointer<JustValue>? = nil; var constCount: Int32 = 0       // immortal constants (D35)
    var templateSites: UnsafeMutablePointer<JustTemplateSite>? = nil
    var templateSiteCount = 0
    var scriptBindings: UnsafeMutablePointer<JustScriptBindings>? = nil  // global declaration instantiation
    var lazy: UnsafeMutableRawPointer? = nil              // PARSE-13 preparse record until compiled
}
nonisolated struct JustPosEntry { var op: UInt32; var offset: UInt32 }
nonisolated struct JustSource {
    var rc: Int32; var flags: UInt32; var bytes: UnsafePointer<UInt8>; var count: Int; var url: JustAtom
    var lineStarts: UnsafeMutablePointer<UInt32>? /* lazy */; var lineCount: Int32
}

/// A compiled function: immortal for the program (`JustHeap.allCodes`). The VM fields are the prototype's.
nonisolated struct JustCode {
    var ops: UnsafeMutablePointer<Int32>
    var opCount: Int32
    var argCount: Int32
    var varCount: Int32
    var stackSize: Int32
    var ics: UnsafeMutablePointer<JustIC>
    var icCount: Int32
    var isStrict: Bool
    var hasPrototype: Bool
    var children: UnsafeMutablePointer<UnsafeMutablePointer<JustCode>?>
    var childCount: Int32
    var closureVars: UnsafeMutablePointer<JustClosureVar>
    var closureVarCount: Int32
    var nameAtom: JustAtom
    /// The cold facts about the function; never read by the VM loop.
    var info = JustFunctionInfo()
    /// CORE-15 addition (appended; not in JUST_PORT.md §2.10, see docs/JUST_PORT.md deviations): the exception
    /// record (try regions + borrowed-operand marks, VM/Exceptions.swift). Read only on a throw; nil = nothing to do.
    var eh: UnsafeMutablePointer<JustEH>? = nil
}

/// PARSE-14's lowering metadata (arg/var counts, closure vars, children, flags) for justLowerFinish.
nonisolated struct JustLowerMeta {
    var argCount: Int32 = 0
    var varCount: Int32 = 0
    var stackSize: Int32 = 0
    var children: UnsafePointer<UnsafeMutablePointer<JustCode>?>? = nil; var childCount: Int32 = 0
    var closureVars: UnsafePointer<JustClosureVar>? = nil; var closureVarCount: Int32 = 0
    var icCount: Int32 = 0
}

/// PARSE-14 backend contract: the compiler hands an LInsn stream to the prototype's passes.
nonisolated func justLowerFinish(_ h: JustHeapPtr, insns: UnsafeBufferPointer<LInsn>, labels: UnsafeBufferPointer<Int32>,
                                 info: JustFunctionInfo, meta: UnsafePointer<JustLowerMeta>) -> UnsafeMutablePointer<JustCode> {
    var stats = JustLowerStats()
    do { return try JustLowerCore.finish(h, insns: insns, labels: labels, info: info, meta: meta.pointee,
                                         flags: h.pointee.lowerFlags, stats: &stats) }
    catch { fatalError("justLowerFinish: \(error)") }
}

/// One activation. Its slots live on the VM stack: [callee][this?][args...][locals...][operands...].
/// The frame owns its args and locals (moved in by the caller: no copy) and frees them all at its single
/// exit; the callee and `this` slots are borrowed when the call site's lowering proved the caller's local keeps them.
nonisolated struct JustFrame {
    var code: UnsafeMutablePointer<JustCode>
    var fn: UnsafeMutablePointer<JustObject>?
    var thisV: JustValue
    var openRefs: UnsafeMutablePointer<JustVarRef>?
    var callee: UnsafeMutablePointer<JustValue>    // the call's first slot (callee, or `this` for call_method)
    var argv: UnsafeMutablePointer<JustValue>      // args, then locals at argv + nArgs: one owned run
    var locs: UnsafeMutablePointer<JustValue>
    var resumeIP: UnsafePointer<Int32>?            // this frame's ip after the call it is making
    var nArgs: Int32          // slots including missing formals padded with undefined
    var actualArgCount: Int32 // count before padding
    var flags: Int32          // JustCallFlags
    var dest: Int32           // where `ret` delivers the result: -1 push, -2 drop, else caller local | 0x10000 ToInt32
}

nonisolated enum JustCallFlags {
    static let funcBorrowed: Int32 = 1
    static let thisBorrowed: Int32 = 2
    static let method: Int32 = 4
    static let ctor: Int32 = 8
    /// Cross-realm construction records the caller index + 1 in the high bits for return validation.
    static let constructRealmShift: Int32 = 16
    /// PERF-1: the base frame of an activation group (set by justExecute / justResumeActivation). `ret` tests this bit
    /// instead of comparing fp with the loop's base pointer, so the base pointer need not stay in a register.
    static let base: Int32 = 16
    /// PERF-ACCESSOR: the frame of a getter / setter entered by the loop from a property read or write (no call op).
    /// Stack capture gives the caller no call site (never a tail call). `shortSite`: that op is three words, so the
    /// caller's resumeIP is one word nearer its first word than after a call (justUnwind).
    static let accessor: Int32 = 32
    static let shortSite: Int32 = 64
}
