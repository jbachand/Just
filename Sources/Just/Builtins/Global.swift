// Global.swift — BLT-01: the global functions parseInt / parseFloat / isNaN / isFinite and the family row that
// installs them with the URI functions and escape / unescape (GlobalURI.swift). One `JustFamily` with no
// constructor, no prototype, no global name: its statics are defined on the global object in
// `justGlobalOrderNames` order. Natives take ABI v2 (justArg / justArgc), generic raw-pointer scans over
// Latin-1 / UTF-16 units; no Swift String or Array on any path. Behaviour and error texts checked against jsc.
//
// NaN / undefined / Infinity / globalThis / eval are not here (justInstallMath supplies the value properties; eval is the VM's).

import Foundation

// MARK: - parseInt / parseFloat

/// ES 19.2.5 steps 3..: `p[0..<n]` are the units of ToString(string); `radix` is ToInt32(radix).
@inline(__always) nonisolated private func justParseIntUnits<C: FixedWidthInteger & UnsignedInteger>(
    _ p: UnsafePointer<C>, _ n: Int, _ radix: Int32
) -> Double {
    var i = 0
    while i < n, JustDtoa.isJSSpace(UInt32(truncatingIfNeeded: p[i])) { i += 1 }
    var neg = false
    if i < n {
        let c = UInt32(truncatingIfNeeded: p[i])
        if c == 0x2D { neg = true; i += 1 } else if c == 0x2B { i += 1 }
    }
    var r = Int(radix)
    var strip = true
    if r != 0 {
        if r < 2 || r > 36 { return .nan }
        if r != 16 { strip = false }
    } else { r = 10 }
    if strip, i + 1 < n, p[i] == 0x30, p[i + 1] | 0x20 == 0x78 { i += 2; r = 16 }
    guard let (v, _) = JustDtoa.parseRadixDigits(p + i, n - i, r) else { return .nan }
    return neg ? -v : v
}

nonisolated let justGlobalParseInt: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justArg(argv, argc, 0), rv = justArg(argv, argc, 1)
    // an int32 already is its own decimal parse
    if s.isInt && (rv.isUndefined || (rv.isInt && (rv.int32 == 10 || rv.int32 == 0))) { return s.bits }
    let str = justToString(h, s)
    if str.isException { return str.bits }
    defer { justFree(h, str) }
    var radix: Int32 = 0
    if !rv.isUndefined {
        guard let r = justToInt32(h, rv) else { return JustValue.exception.bits }
        radix = r
    }
    let u = justStringCellUnits(str.strPtr)
    let d: Double
    if let l = u.latin1 { d = justParseIntUnits(l, u.count, radix) }
    else if let w = u.utf16 { d = justParseIntUnits(w, u.count, radix) }
    else { d = .nan }
    return justNumber(d).bits
}

nonisolated let justGlobalParseFloat: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justArg(argv, argc, 0)
    if s.isInt { return s.bits }
    if s.isNumber { let d = s.number; return d == 0 ? JustValue.int(0).bits : s.bits }   // shortest round trip: ToString then parse is the identity (-0 -> +0)
    let str = justToString(h, s)
    if str.isException { return str.bits }
    defer { justFree(h, str) }
    let u = justStringCellUnits(str.strPtr)
    let d: Double
    if let l = u.latin1 { d = JustDtoa.parseFloat(l, u.count) }
    else if let w = u.utf16 { d = JustDtoa.parseFloat(w, u.count) }
    else { d = .nan }
    return justNumber(d).bits
}

// MARK: - isNaN / isFinite

nonisolated let justGlobalIsNaN: JustNativeFn = { hp, _, argv, argc, _ in
    let v = justArg(argv, argc, 0)
    if v.isInt { return JustValue.falseValue.bits }
    guard let d = justToNumber(justHeap(hp), v) else { return JustValue.exception.bits }
    return JustValue.bool(d.isNaN).bits
}

nonisolated let justGlobalIsFinite: JustNativeFn = { hp, _, argv, argc, _ in
    let v = justArg(argv, argc, 0)
    if v.isInt { return JustValue.trueValue.bits }
    guard let d = justToNumber(justHeap(hp), v) else { return JustValue.exception.bits }
    return JustValue.bool(d.isFinite).bits
}

// MARK: - the family

/// Global function properties in jsc's order (the installer reorders by `justGlobalOrderNames` regardless).
nonisolated let justGlobalFunctionsFamily = JustFamily(
    protoSlot: nil, ctorSlot: nil, protoProto: nil, ctorProto: .objectProto, instanceClass: nil, ctor: nil, globalName: nil,
    statics: [
        .method(.name("eval"), len: 1, justGlobalEval),                 // CORE-21 (VM/Eval.swift)
        .method(.name("isNaN"), len: 1, justGlobalIsNaN),
        .method(.name("isFinite"), len: 1, justGlobalIsFinite),
        .method(.name("escape"), len: 1, justGlobalEscape),
        .method(.name("unescape"), len: 1, justGlobalUnescape),
        .method(.name("decodeURI"), len: 1, justGlobalURI, magic: 0),
        .method(.name("decodeURIComponent"), len: 1, justGlobalURI, magic: 1),
        .method(.name("encodeURI"), len: 1, justGlobalURI, magic: 2),
        .method(.name("encodeURIComponent"), len: 1, justGlobalURI, magic: 3),
        .method(.name("parseInt"), len: 2, justGlobalParseInt),
        .method(.name("parseFloat"), len: 1, justGlobalParseFloat),
    ],
    protoMembers: [], species: false)

/// `Number.parseInt === parseInt` and `Number.parseFloat === parseFloat` (ES 21.1.2.12/13). The globals live in the
/// installer's deferred list until the end of install, so no table row can name them; call this once the realm's
/// globals and Number are both defined (contract gap, see the BLT-01 report). No-op if either is missing.
nonisolated func justLinkNumberParseFunctions(_ h: JustHeapPtr) {
    let g = h.pointee.realm.pointee.global
    guard let num = justIntrinsicObject(h, .numberCtor) else { return }
    for name in [JA.parseInt, JA.parseFloat] {
        let v = justGet(h, g, name)          // owned
        if justDefineValue(h, num, name, v, flags: UInt32(JustAttr([.w, .c]).rawValue)) != 1 { justFree(h, v) }
    }
}
