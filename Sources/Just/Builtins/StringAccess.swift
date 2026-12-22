// StringAccess.swift — BLT-18: String.prototype character access, search and extraction (JeffJSBuiltinString.swift
// 737–980, 1332–1408, 1776–1805 as logic; 440–483 for the search loops). Raw unit loops over JustCodeUnits; the
// Latin-1 x Latin-1 search uses memchr for the first unit.

import Foundation

// MARK: - Unit search

/// First index >= from where `p` occurs in `s`, or -1.
nonisolated func justUnitsIndexOf(_ s: JustCodeUnits, _ p: JustCodeUnits, from: Int) -> Int {
    let n = s.count, m = p.count
    if m == 0 { return from <= n ? from : -1 }
    if m > n - from { return -1 }
    let last = n - m
    if let sl = s.latin1, let pl = p.latin1 {
        let first = Int32(pl[0])
        var i = from
        while i <= last {
            guard let hit = memchr(sl + i, first, last - i + 1) else { return -1 }
            let j = sl.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            if m == 1 || memcmp(sl + j + 1, pl + 1, m - 1) == 0 { return j }
            i = j + 1
        }
        return -1
    }
    let f = p[0]
    var i = from
    while i <= last {
        if s[i] == f {
            var k = 1
            while k < m && s[i + k] == p[k] { k += 1 }
            if k == m { return i }
        }
        i += 1
    }
    return -1
}

/// Last index <= from where `p` occurs in `s`, or -1.
nonisolated func justUnitsLastIndexOf(_ s: JustCodeUnits, _ p: JustCodeUnits, from: Int) -> Int {
    let n = s.count, m = p.count
    if m > n { return -1 }
    var i = min(from, n - m)
    while i >= 0 {
        var k = 0
        while k < m && s[i + k] == p[k] { k += 1 }
        if k == m { return i }
        i -= 1
    }
    return -1
}

@inline(__always) nonisolated func justUnitsMatch(_ s: JustCodeUnits, _ p: JustCodeUnits, at: Int) -> Bool {
    let m = p.count
    if let sl = s.latin1, let pl = p.latin1 { return memcmp(sl + at, pl, m) == 0 }
    var k = 0
    while k < m { if s[at + k] != p[k] { return false }; k += 1 }
    return true
}

// MARK: - Character access

/// charAt(pos)
nonisolated let justStringCharAt: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    // PERF-STRING-METHODS: a string receiver with an Int32 position needs no ToString / ToIntegerOrInfinity.
    let tv = JustValue(bits: this), pv = justArg(argv, argc, 0)
    if tv.isString, pv.isInt {
        let i = pv.int32
        if i < 0 || UInt32(bitPattern: i) >= tv.strPtr.pointee.length { return justEmptyString(h).bits }
        return justCharString(h, justStringUnitAt(tv.strPtr, Int(i))).bits
    }
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    guard let pos = justArgInteger(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    let n = justStringLength(s)
    if pos < 0 || pos >= Double(n) { return justEmptyString(h).bits }
    return justCharString(h, justStringCellUnits(s.strPtr)[Int(pos)]).bits
}

/// charCodeAt(pos)
nonisolated let justStringCharCodeAt: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    // PERF-STRING-METHODS: a string receiver with an Int32 position needs no ToString / ToIntegerOrInfinity.
    let tv = JustValue(bits: this), pv = justArg(argv, argc, 0)
    if tv.isString, pv.isInt {
        let i = pv.int32
        if i < 0 || UInt32(bitPattern: i) >= tv.strPtr.pointee.length { return JustValue.double(.nan).bits }
        return JustValue.int(Int32(justStringUnitAt(tv.strPtr, Int(i)))).bits
    }
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    guard let pos = justArgInteger(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    if pos < 0 || pos >= Double(justStringLength(s)) { return JustValue.double(.nan).bits }
    return JustValue.int(Int32(justStringCellUnits(s.strPtr)[Int(pos)])).bits
}

/// The code point at `i` (a surrogate pair combined, a lone surrogate as itself).
@inline(__always) nonisolated func justCodePointAt(_ u: JustCodeUnits, _ i: Int) -> UInt32 {
    let c = u[i]
    if c >= 0xD800 && c <= 0xDBFF && i + 1 < u.count {
        let d = u[i + 1]
        if d >= 0xDC00 && d <= 0xDFFF { return 0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(d) - 0xDC00) }
    }
    return UInt32(c)
}

/// codePointAt(pos)
nonisolated let justStringCodePointAt: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    guard let pos = justArgInteger(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    if pos < 0 || pos >= Double(justStringLength(s)) { return JustValue.undefined.bits }
    return JustValue.int(Int32(justCodePointAt(justStringCellUnits(s.strPtr), Int(pos)))).bits
}

/// at(index)
nonisolated let justStringAt: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    guard var k = justArgInteger(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    let n = Double(justStringLength(s))
    if k < 0 { k += n }
    if k < 0 || k >= n { return JustValue.undefined.bits }
    return justCharString(h, justStringCellUnits(s.strPtr)[Int(k)]).bits
}

// MARK: - Search

/// indexOf(searchString, position)
nonisolated let justStringIndexOf: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let p = justArgString(h, justArg(argv, argc, 0))
    if p.isException { return p.bits }
    defer { justFree(h, p) }
    guard let pos = justArgInteger(h, justArg(argv, argc, 1)) else { return JustValue.exception.bits }
    let su = justStringCellUnits(s.strPtr), pu = justStringCellUnits(p.strPtr)
    return JustValue.int(Int32(justUnitsIndexOf(su, pu, from: justClampIndex(pos, su.count)))).bits
}

/// lastIndexOf(searchString, position): NaN position = +Infinity.
nonisolated let justStringLastIndexOf: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let p = justArgString(h, justArg(argv, argc, 0))
    if p.isException { return p.bits }
    defer { justFree(h, p) }
    let pv = justArg(argv, argc, 1)
    var pos = Double.infinity
    if pv.isInt { pos = Double(pv.int32) }
    else if !pv.isUndefined {
        guard let d = justToNumber(h, pv) else { return JustValue.exception.bits }
        pos = d.isNaN ? .infinity : d.rounded(.towardZero)
    }
    let su = justStringCellUnits(s.strPtr), pu = justStringCellUnits(p.strPtr)
    return JustValue.int(Int32(justUnitsLastIndexOf(su, pu, from: justClampIndex(pos, su.count)))).bits
}

/// IsRegExp (ES 7.2.8): -1 exception, 0 no, 1 yes.
nonisolated func justIsRegExp(_ h: JustHeapPtr, _ v: JustValue) -> Int32 {
    guard v.isObj else { return 0 }
    let m = justGet(h, v.objPtr, JA.symMatch)
    if m.isException { return -1 }
    if !m.isUndefined { let b = justToBoolean(m); justFree(h, m); return b ? 1 : 0 }
    return v.objPtr.pointee.classID == JustClass.regexp.rawValue ? 1 : 0
}

private nonisolated let justSearchBoolNames: [StaticString] = ["startsWith", "endsWith", "includes"]

/// startsWith (magic 0) / endsWith (1) / includes (2).
nonisolated let justStringSearchBool: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let mode = justMagic(callee)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let a0 = justArg(argv, argc, 0)
    let isRe = justIsRegExp(h, a0)
    if isRe < 0 { return JustValue.exception.bits }
    if isRe > 0 {
        return justThrow(h, .typeError, "Argument to String.prototype." + justSearchBoolNames[Int(mode)].description
                         + " cannot be a RegExp").bits
    }
    let p = justArgString(h, a0)
    if p.isException { return p.bits }
    defer { justFree(h, p) }
    let su = justStringCellUnits(s.strPtr), pu = justStringCellUnits(p.strPtr)
    let n = su.count, m = pu.count
    let a1 = justArg(argv, argc, 1)
    switch mode {
    case 0:
        guard let pos = justArgInteger(h, a1) else { return JustValue.exception.bits }
        let start = justClampIndex(pos, n)
        if start + m > n { return JustValue.falseValue.bits }
        return JustValue.bool(justUnitsMatch(su, pu, at: start)).bits
    case 1:
        var end = n
        if !a1.isUndefined {
            guard let pos = justArgInteger(h, a1) else { return JustValue.exception.bits }
            end = justClampIndex(pos, n)
        }
        let start = end - m
        if start < 0 { return JustValue.falseValue.bits }
        return JustValue.bool(justUnitsMatch(su, pu, at: start)).bits
    default:
        guard let pos = justArgInteger(h, a1) else { return JustValue.exception.bits }
        return JustValue.bool(justUnitsIndexOf(su, pu, from: justClampIndex(pos, n)) >= 0).bits
    }
}

// MARK: - Extraction

/// slice(start, end)
nonisolated let justStringSlice: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let n = Int64(justStringLength(s))
    guard let from = justRelativeIndex(h, justArg(argv, argc, 0), length: n, default: 0),
          let to = justRelativeIndex(h, justArg(argv, argc, 1), length: n, default: n) else { return JustValue.exception.bits }
    if from >= to { return justEmptyString(h).bits }
    return justStrSlice(h, s, Int(from), Int(to)).bits
}

/// substring(start, end)
nonisolated let justStringSubstring: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let n = justStringLength(s)
    guard let a = justArgInteger(h, justArg(argv, argc, 0)) else { return JustValue.exception.bits }
    let ev = justArg(argv, argc, 1)
    var b = Double(n)
    if !ev.isUndefined { guard let d = justArgInteger(h, ev) else { return JustValue.exception.bits }; b = d }
    let x = justClampIndex(a, n), y = justClampIndex(b, n)
    return justStrSlice(h, s, min(x, y), max(x, y)).bits
}

/// substr(start, length) (Annex B.2.2.1)
nonisolated let justStringSubstr: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    let n = Int64(justStringLength(s))
    guard let start = justRelativeIndex(h, justArg(argv, argc, 0), length: n, default: 0) else { return JustValue.exception.bits }
    let lv = justArg(argv, argc, 1)
    var len = Double(n)
    if !lv.isUndefined { guard let d = justArgInteger(h, lv) else { return JustValue.exception.bits }; len = d }
    let l = len <= 0 ? 0 : (len >= Double(n) ? n : Int64(len))
    let end = min(start + l, n)
    if start >= end { return justEmptyString(h).bits }
    return justStrSlice(h, s, Int(start), Int(end)).bits
}

/// concat(...args)
nonisolated let justStringConcat: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    var acc = justThisString(h, this, "concat")
    if acc.isException { return acc.bits }
    for i in 0..<justArgc(argc) {
        let x = justArgString(h, justArg(argv, argc, i))
        if x.isException { justFree(h, acc); return x.bits }
        acc = justConcat(h, acc, x)
        if acc.isException { return acc.bits }
    }
    return acc.bits
}

/// toString / valueOf: thisStringValue (the generic "Type error" for anything but a string or a String wrapper).
nonisolated let justStringThisValue: JustNativeFn = { hp, this, _, _, _ in
    let v = JustValue(bits: this)
    if v.isString { justDup(v); return this }
    if v.isObj, v.objPtr.pointee.classID == JustClass.string.rawValue, let s = justStringWrapperValue(v.objPtr) {
        justDup(s); return s.bits
    }
    return justThrow(justHeap(hp), .typeError, .genericTypeError).bits
}
