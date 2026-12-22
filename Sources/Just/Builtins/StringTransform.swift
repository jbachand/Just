// StringTransform.swift — BLT-18: String.prototype trim*, padStart/padEnd, repeat, isWellFormed/toWellFormed, case
// mapping, normalize and the Annex B HTML methods (JeffJSBuiltinString.swift 1501–1660, 1719–1773 as logic; case
// mapping / normalization through CORE-03's justStringCaseMap / justStringNormalize over Sources/Just/Unicode).

import Foundation

// MARK: - trim

/// WhiteSpace or LineTerminator (ES 12.2, 12.3).
@inline(__always) nonisolated func justIsTrimUnit(_ c: UInt16) -> Bool {
    if c < 0x80 { return c == 0x20 || (c >= 0x09 && c <= 0x0D) }
    if c == 0xA0 || c == 0xFEFF || c == 0x2028 || c == 0x2029 { return true }
    return c >= 0x1680 && JustUnicode.isWhiteSpace(UInt32(c))
}

/// trimStart (magic 1) / trimEnd (2) / trim (3).
nonisolated let justStringTrim: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    let m = justMagic(callee)
    let u = justStringCellUnits(s.strPtr)
    var a = 0, b = u.count
    if let l = u.latin1 {
        // PERF-STRING-METHODS: Latin-1 white space is U+0009..000D, U+0020 and U+00A0 (no per-unit storage test).
        @inline(__always) func ws(_ c: UInt8) -> Bool { c == 0x20 || (c >= 0x09 && c <= 0x0D) || c == 0xA0 }
        if m & 1 != 0 { while a < b && ws(l[a]) { a &+= 1 } }
        if m & 2 != 0 { while b > a && ws(l[b &- 1]) { b &-= 1 } }
    } else {
        if m & 1 != 0 { while a < b && justIsTrimUnit(u[a]) { a += 1 } }
        if m & 2 != 0 { while b > a && justIsTrimUnit(u[b - 1]) { b -= 1 } }
    }
    if a == 0 && b == u.count { return s.bits }
    let r = justUnitsSlice(h, s, u, a, b)
    justFree(h, s)
    return r.bits
}

// MARK: - repeat / pad

/// A fresh flat cell of `total` units holding `s` repeated (by doubling copies). `total` is a multiple of len(s).
nonisolated private func justRepeatFill(_ h: JustHeapPtr, _ s: JustValue, total: Int, into dst: JustStrPtr, at: Int) {
    let u = justStringCellUnits(s.strPtr)
    let n = u.count
    if total == 0 || n == 0 { return }
    if dst.pointee.kind == JustStringKind.latin1 {
        let d = justStringData(dst).assumingMemoryBound(to: UInt8.self) + at
        memcpy(d, u.latin1!, n)
        var done = n
        while done < total { let k = min(done, total - done); memcpy(d + done, d, k); done += k }
    } else {
        let d = justStringData(dst).assumingMemoryBound(to: UInt16.self) + at
        if let l = u.latin1 { for i in 0..<n { d[i] = UInt16(l[i]) } } else { memcpy(d, u.utf16!, n * 2) }
        var done = n
        while done < total { let k = min(done, total - done); memcpy(d + done, d, k * 2); done += k }
    }
}

@inline(__always) nonisolated private func justStrIsWide(_ s: JustValue) -> Bool {
    justStringCellUnits(s.strPtr).latin1 == nil
}

/// repeat(count)
nonisolated let justStringRepeat: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, "repeat")
    if s.isException { return s.bits }
    guard let n = justArgInteger(h, justArg(argv, argc, 0)) else { justFree(h, s); return JustValue.exception.bits }
    if n < 0 || n == .infinity { justFree(h, s); return justThrow(h, .rangeError, .repeatRange).bits }
    let len = justStringLength(s)
    if n == 0 || len == 0 { justFree(h, s); return justEmptyString(h).bits }
    if n == 1 { return s.bits }
    if Double(len) * n > Double(justStringMaxLength) { justFree(h, s); return justThrow(h, .rangeError, .outOfMemory).bits }
    let total = len * Int(n)
    let wide = justStrIsWide(s)
    if !justMemoryFits(h, total * (wide ? 2 : 1)) { justFree(h, s); return justThrowOutOfMemory(h).bits }
    let r = justAllocString(h, kind: wide ? JustStringKind.utf16 : JustStringKind.latin1, total)
    justRepeatFill(h, s, total: total, into: r, at: 0)
    justFree(h, s)
    return JustValue.string(r).bits
}

/// padStart (magic 0) / padEnd (1).
nonisolated let justStringPad: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let atEnd = justMagic(callee) == 1
    let s = justThisString(h, this, atEnd ? "padEnd" : "padStart")
    if s.isException { return s.bits }
    guard let maxLen = justToLength(h, justArg(argv, argc, 0)) else { justFree(h, s); return JustValue.exception.bits }
    let len = justStringLength(s)
    if maxLen <= Int64(len) { return s.bits }
    let fv = justArg(argv, argc, 1)
    let fill: JustValue = fv.isUndefined ? justCharString(h, 0x20) : justArgString(h, fv)
    if fill.isException { justFree(h, s); return fill.bits }
    let fl = justStringLength(fill)
    if fl == 0 { justFree(h, fill); return s.bits }
    if maxLen > Int64(justStringMaxLength) { justFree(h, fill); justFree(h, s); return justThrow(h, .rangeError, .outOfMemory).bits }
    let total = Int(maxLen), padLen = total - len
    let wide = justStrIsWide(s) || justStrIsWide(fill)
    if !justMemoryFits(h, total * (wide ? 2 : 1)) { justFree(h, fill); justFree(h, s); return justThrowOutOfMemory(h).bits }
    let r = justAllocString(h, kind: wide ? JustStringKind.utf16 : JustStringKind.latin1, total)
    let padAt = atEnd ? len : 0, strAt = atEnd ? 0 : padLen
    // the pad: whole copies of fill, then a truncated tail
    let whole = (padLen / fl) * fl
    justRepeatFill(h, fill, total: whole, into: r, at: padAt)
    let fu = justStringCellUnits(fill.strPtr), su = justStringCellUnits(s.strPtr)
    if wide {
        let d = justStringData(r).assumingMemoryBound(to: UInt16.self)
        for i in 0..<(padLen - whole) { d[padAt + whole + i] = fu[i] }
        for i in 0..<len { d[strAt + i] = su[i] }
    } else {
        let d = justStringData(r).assumingMemoryBound(to: UInt8.self)
        if padLen > whole { memcpy(d + padAt + whole, fu.latin1!, padLen - whole) }
        if len > 0 { memcpy(d + strAt, su.latin1!, len) }
    }
    justFree(h, fill); justFree(h, s)
    return JustValue.string(r).bits
}

// MARK: - Well-formedness

/// isWellFormed (magic 0) / toWellFormed (1): lone surrogates are ill-formed; toWellFormed maps them to U+FFFD.
nonisolated let justStringWellFormed: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    let u = justStringCellUnits(s.strPtr)
    let n = u.count
    var bad = -1
    if let w = u.utf16 {
        var i = 0
        while i < n {
            let c = w[i]
            if c >= 0xD800 && c <= 0xDFFF {
                if c <= 0xDBFF && i + 1 < n && w[i + 1] >= 0xDC00 && w[i + 1] <= 0xDFFF { i += 2; continue }
                bad = i; break
            }
            i += 1
        }
    }
    if justMagic(callee) == 0 { justFree(h, s); return JustValue.bool(bad < 0).bits }
    if bad < 0 { return s.bits }
    let w = u.utf16!
    let r = justAllocString(h, kind: JustStringKind.utf16, n)
    let d = justStringData(r).assumingMemoryBound(to: UInt16.self)
    memcpy(d, w, n * 2)
    var i = bad
    while i < n {
        let c = d[i]
        if c >= 0xD800 && c <= 0xDFFF {
            if c <= 0xDBFF && i + 1 < n && d[i + 1] >= 0xDC00 && d[i + 1] <= 0xDFFF { i += 2; continue }
            d[i] = 0xFFFD
        }
        i += 1
    }
    justFree(h, s)
    return JustValue.string(r).bits
}

// MARK: - Case mapping, normalize

/// toLowerCase (0) / toUpperCase (1) / toLocaleLowerCase (2) / toLocaleUpperCase (3). The locale forms with a
/// `locales` argument resolve the first requested locale (BLT-33: tr/az/lt/el special casing via the Intl host).
nonisolated let justStringCase: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    if m >= 2 && !justArg(argv, argc, 0).isUndefined {
        let r = justStringLocaleCase(h, s, justArg(argv, argc, 0), upper: m & 1 == 1)
        justFree(h, s)
        return r.bits
    }
    let r = justStringCaseMap(h, s, upper: m & 1 == 1)
    justFree(h, s)
    return r.bits
}

/// normalize(form)
nonisolated let justStringNormalizeFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let s = justThisString(h, this, nil)
    if s.isException { return s.bits }
    defer { justFree(h, s) }
    var form = JustNormalizationForm.nfc
    let fv = justArg(argv, argc, 0)
    if !fv.isUndefined {
        let f = justArgString(h, fv)
        if f.isException { return f.bits }
        defer { justFree(h, f) }
        if justStringEqualsASCII(f, "NFC") { form = .nfc }
        else if justStringEqualsASCII(f, "NFD") { form = .nfd }
        else if justStringEqualsASCII(f, "NFKC") { form = .nfkc }
        else if justStringEqualsASCII(f, "NFKD") { form = .nfkd }
        else { return justThrow(h, .rangeError, .normalizeForm).bits }
    }
    return justStringNormalize(h, s, form: form).bits
}

// MARK: - Annex B HTML methods (CreateHTML, B.2.2.2.1)

private nonisolated let justHTMLTags: [(name: StaticString, tag: StaticString, attr: StaticString)] = [
    ("anchor", "a", "name"), ("big", "big", ""), ("bold", "b", ""), ("blink", "blink", ""), ("fixed", "tt", ""),
    ("fontcolor", "font", "color"), ("fontsize", "font", "size"), ("italics", "i", ""), ("link", "a", "href"),
    ("small", "small", ""), ("strike", "strike", ""), ("sub", "sub", ""), ("sup", "sup", ""),
]

nonisolated let justStringHTML: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let row = justHTMLTags[Int(justMagic(callee))]
    let s = justThisString(h, this, row.name)
    if s.isException { return s.bits }
    var b = JustStringBuilder(h, capacity: justStringLength(s) + 16)
    b.append(unit: 0x3C)
    b.append(ascii: row.tag)
    if row.attr.utf8CodeUnitCount > 0 {
        let v = justArgString(h, justArg(argv, argc, 0))
        if v.isException { b.discard(); justFree(h, s); return v.bits }
        b.append(unit: 0x20); b.append(ascii: row.attr); b.append(ascii: "=\"")
        let u = justStringCellUnits(v.strPtr)
        for i in 0..<u.count { if u[i] == 0x22 { b.append(ascii: "&quot;") } else { b.append(unit: u[i]) } }
        b.append(unit: 0x22)
        justFree(h, v)
    }
    b.append(unit: 0x3E)
    b.append(string: s)
    b.append(ascii: "</"); b.append(ascii: row.tag); b.append(unit: 0x3E)
    justFree(h, s)
    return b.finish().bits
}
