// GlobalURI.swift — BLT-01: encodeURI / encodeURIComponent / decodeURI / decodeURIComponent (ES 19.2.6) and the
// Annex B escape / unescape (B.2.1). Generic raw-pointer scans over Latin-1 / UTF-16 units. Encoding is a counting
// pass then a fill pass straight into a Latin-1 cell; decoding goes through JustStringBuilder. Strings that need no
// change come back as the same cell. Error texts verified against jsc: encode of a lone surrogate throws
// URIError "String contained an illegal UTF-16 sequence."; every decode failure throws URIError "URI error".

import Foundation

@inline(__always) nonisolated private func justUpperHex(_ v: UInt32) -> UInt8 { UInt8(v < 10 ? 0x30 + v : 0x37 + v) }

@inline(__always) nonisolated private func justHexVal(_ c: UInt32) -> Int32 {
    if c >= 0x30 && c <= 0x39 { return Int32(c - 0x30) }
    let l = c | 0x20
    if l >= 0x61 && l <= 0x66 { return Int32(l - 0x57) }
    return -1
}

/// uriUnescaped (alnum + "-_.!~*'()") and, for encodeURI, the uriReserved set plus '#'.
@inline(__always) nonisolated private func justURIKeep(_ c: UInt32, component: Bool) -> Bool {
    if c >= 0x61 && c <= 0x7A || c >= 0x41 && c <= 0x5A || c >= 0x30 && c <= 0x39 { return true }
    switch c {
    case 0x2D, 0x5F, 0x2E, 0x21, 0x7E, 0x2A, 0x27, 0x28, 0x29: return true
    case 0x3B, 0x2F, 0x3F, 0x3A, 0x40, 0x26, 0x3D, 0x2B, 0x24, 0x2C, 0x23: return !component
    default: return false
    }
}

/// uriReserved + '#': decodeURI leaves these escaped.
@inline(__always) nonisolated private func justURIReservedOrHash(_ c: UInt32) -> Bool {
    switch c {
    case 0x3B, 0x2F, 0x3F, 0x3A, 0x40, 0x26, 0x3D, 0x2B, 0x24, 0x2C, 0x23: return true
    default: return false
    }
}

/// Bytes of the encoding (written to `out` when non-nil); -1 for a lone surrogate.
nonisolated private func justURIEncode<C: FixedWidthInteger & UnsignedInteger>(
    _ p: UnsafePointer<C>, _ n: Int, component: Bool, out: UnsafeMutablePointer<UInt8>?
) -> Int {
    var i = 0, o = 0
    while i < n {
        let c = UInt32(truncatingIfNeeded: p[i])
        i += 1
        if c < 0x80 && justURIKeep(c, component: component) {
            if let out = out { out[o] = UInt8(truncatingIfNeeded: c) }
            o += 1
            continue
        }
        var cp = c
        if c >= 0xD800 && c < 0xE000 {
            if c >= 0xDC00 || i >= n { return -1 }
            let d = UInt32(truncatingIfNeeded: p[i])
            if d < 0xDC00 || d >= 0xE000 { return -1 }
            cp = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00)
            i += 1
        }
        var bytes: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
        var k = 1
        if cp < 0x80 { bytes.0 = UInt8(cp) }
        else if cp < 0x800 { bytes.0 = UInt8(0xC0 | (cp >> 6)); bytes.1 = UInt8(0x80 | (cp & 0x3F)); k = 2 }
        else if cp < 0x10000 {
            bytes.0 = UInt8(0xE0 | (cp >> 12)); bytes.1 = UInt8(0x80 | ((cp >> 6) & 0x3F)); bytes.2 = UInt8(0x80 | (cp & 0x3F)); k = 3
        } else {
            bytes.0 = UInt8(0xF0 | (cp >> 18)); bytes.1 = UInt8(0x80 | ((cp >> 12) & 0x3F))
            bytes.2 = UInt8(0x80 | ((cp >> 6) & 0x3F)); bytes.3 = UInt8(0x80 | (cp & 0x3F)); k = 4
        }
        if let out = out {
            withUnsafeBytes(of: &bytes) { b in
                for j in 0..<k {
                    let v = UInt32(b[j])
                    out[o] = 0x25; out[o + 1] = justUpperHex(v >> 4); out[o + 2] = justUpperHex(v & 15)
                    o += 3
                }
            }
        } else { o += 3 * k }
    }
    return o
}

nonisolated private func justURIEncodeValue<C: FixedWidthInteger & UnsignedInteger>(
    _ h: JustHeapPtr, _ str: JustValue, _ p: UnsafePointer<C>, _ n: Int, component: Bool
) -> JustValue {
    let cnt = justURIEncode(p, n, component: component, out: nil)
    if cnt < 0 { return justThrow(h, .uriError, "String contained an illegal UTF-16 sequence.") }
    if cnt == n { return justDupped(str) }                       // nothing escaped: same cell
    if cnt > justStringMaxLength { return justThrowOutOfMemory(h) }
    let cell = justAllocString(h, kind: JustStringKind.latin1, cnt)
    _ = justURIEncode(p, n, component: component, out: justStringData(cell).assumingMemoryBound(to: UInt8.self))
    return .string(cell)
}

@inline(__always) nonisolated private func justAppendRun<C: FixedWidthInteger & UnsignedInteger>(
    _ b: inout JustStringBuilder, _ p: UnsafePointer<C>, _ n: Int
) {
    if n == 0 { return }
    if MemoryLayout<C>.size == 1 { b.append(latin1: UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self), n) }
    else { b.append(utf16: UnsafeRawPointer(p).assumingMemoryBound(to: UInt16.self), n) }
}

/// nil: malformed (URIError "URI error").
nonisolated private func justURIDecode<C: FixedWidthInteger & UnsignedInteger>(
    _ h: JustHeapPtr, _ str: JustValue, _ p: UnsafePointer<C>, _ n: Int, component: Bool
) -> JustValue? {
    var first = 0
    while first < n, p[first] != 0x25 { first += 1 }
    if first == n { return justDupped(str) }
    var b = JustStringBuilder(h, capacity: n)
    justAppendRun(&b, p, first)
    var i = first
    @inline(__always) func byteAt(_ k: Int) -> UInt32? {     // "%XX" at k (k < n guaranteed by the caller's bound check)
        if k + 2 >= n || p[k] != 0x25 { return nil }
        let a = UInt32(truncatingIfNeeded: p[k + 1]), c = UInt32(truncatingIfNeeded: p[k + 2])
        if a >= 0x80 || c >= 0x80 { return nil }
        let x = justHexVal(a), y = justHexVal(c)
        return x < 0 || y < 0 ? nil : UInt32(x << 4 | y)
    }
    while i < n {
        if p[i] != 0x25 {
            var j = i + 1
            while j < n, p[j] != 0x25 { j += 1 }
            justAppendRun(&b, p + i, j - i)
            i = j
            continue
        }
        guard let b0 = byteAt(i) else { b.discard(); return nil }
        if b0 < 0x80 {
            if !component && justURIReservedOrHash(b0) { justAppendRun(&b, p + i, 3) } else { b.append(unit: UInt16(b0)) }
            i += 3
            continue
        }
        var extra = 0
        var cp: UInt32 = 0
        var minCp: UInt32 = 0
        if b0 & 0xE0 == 0xC0 { extra = 1; cp = b0 & 0x1F; minCp = 0x80 }
        else if b0 & 0xF0 == 0xE0 { extra = 2; cp = b0 & 0x0F; minCp = 0x800 }
        else if b0 & 0xF8 == 0xF0 { extra = 3; cp = b0 & 0x07; minCp = 0x10000 }
        else { b.discard(); return nil }
        var k = i + 3
        for _ in 0..<extra {
            guard let bx = byteAt(k), bx & 0xC0 == 0x80 else { b.discard(); return nil }
            cp = cp << 6 | (bx & 0x3F)
            k += 3
        }
        if cp < minCp || cp > 0x10FFFF || (cp >= 0xD800 && cp < 0xE000) { b.discard(); return nil }
        b.append(codePoint: cp)
        i = k
    }
    return b.finish()
}

/// magic: 0 decodeURI, 1 decodeURIComponent, 2 encodeURI, 3 encodeURIComponent.
nonisolated let justGlobalURI: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let magic = justMagic(callee)
    let str = justToString(h, justArg(argv, argc, 0))
    if str.isException { return str.bits }
    defer { justFree(h, str) }
    let u = justStringCellUnits(str.strPtr)
    if u.count == 0 { return justDupped(str).bits }
    if magic >= 2 {
        let comp = magic == 3
        if let l = u.latin1 { return justURIEncodeValue(h, str, l, u.count, component: comp).bits }
        return justURIEncodeValue(h, str, u.utf16.unsafelyUnwrapped, u.count, component: comp).bits
    }
    let comp = magic == 1
    let r: JustValue?
    if let l = u.latin1 { r = justURIDecode(h, str, l, u.count, component: comp) }
    else { r = justURIDecode(h, str, u.utf16.unsafelyUnwrapped, u.count, component: comp) }
    guard let v = r else { return justThrow(h, .uriError, .uriError).bits }
    return v.bits
}

// MARK: - escape / unescape (Annex B)

@inline(__always) nonisolated private func justEscapeKeep(_ c: UInt32) -> Bool {
    if c >= 0x61 && c <= 0x7A || c >= 0x41 && c <= 0x5A || c >= 0x30 && c <= 0x39 { return true }
    switch c { case 0x40, 0x2A, 0x5F, 0x2B, 0x2D, 0x2E, 0x2F: return true; default: return false }
}

nonisolated private func justEscapeUnits<C: FixedWidthInteger & UnsignedInteger>(
    _ p: UnsafePointer<C>, _ n: Int, out: UnsafeMutablePointer<UInt8>?
) -> Int {
    var o = 0
    for i in 0..<n {
        let c = UInt32(truncatingIfNeeded: p[i])
        if justEscapeKeep(c) { if let out = out { out[o] = UInt8(c) }; o += 1 }
        else if c < 256 {
            if let out = out { out[o] = 0x25; out[o + 1] = justUpperHex(c >> 4); out[o + 2] = justUpperHex(c & 15) }
            o += 3
        } else {
            if let out = out {
                out[o] = 0x25; out[o + 1] = 0x75
                out[o + 2] = justUpperHex(c >> 12); out[o + 3] = justUpperHex((c >> 8) & 15)
                out[o + 4] = justUpperHex((c >> 4) & 15); out[o + 5] = justUpperHex(c & 15)
            }
            o += 6
        }
    }
    return o
}

nonisolated private func justEscapeValue<C: FixedWidthInteger & UnsignedInteger>(
    _ h: JustHeapPtr, _ str: JustValue, _ p: UnsafePointer<C>, _ n: Int
) -> JustValue {
    let cnt = justEscapeUnits(p, n, out: nil)
    if cnt == n { return justDupped(str) }
    if cnt > justStringMaxLength { return justThrowOutOfMemory(h) }
    let cell = justAllocString(h, kind: JustStringKind.latin1, cnt)
    _ = justEscapeUnits(p, n, out: justStringData(cell).assumingMemoryBound(to: UInt8.self))
    return .string(cell)
}

nonisolated let justGlobalEscape: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let str = justToString(h, justArg(argv, argc, 0))
    if str.isException { return str.bits }
    defer { justFree(h, str) }
    let u = justStringCellUnits(str.strPtr)
    if u.count == 0 { return justDupped(str).bits }
    if let l = u.latin1 { return justEscapeValue(h, str, l, u.count).bits }
    return justEscapeValue(h, str, u.utf16.unsafelyUnwrapped, u.count).bits
}

nonisolated private func justUnescapeValue<C: FixedWidthInteger & UnsignedInteger>(
    _ h: JustHeapPtr, _ str: JustValue, _ p: UnsafePointer<C>, _ n: Int
) -> JustValue {
    var first = 0
    while first < n, p[first] != 0x25 { first += 1 }
    if first == n { return justDupped(str) }
    var b = JustStringBuilder(h, capacity: n)
    justAppendRun(&b, p, first)
    var i = first
    @inline(__always) func hex(_ k: Int, _ count: Int) -> UInt32? {
        var v: UInt32 = 0
        for j in 0..<count {
            let c = UInt32(truncatingIfNeeded: p[k + j])
            if c >= 0x80 { return nil }
            let d = justHexVal(c)
            if d < 0 { return nil }
            v = v << 4 | UInt32(d)
        }
        return v
    }
    while i < n {
        if p[i] != 0x25 {
            var j = i + 1
            while j < n, p[j] != 0x25 { j += 1 }
            justAppendRun(&b, p + i, j - i)
            i = j
            continue
        }
        if i + 5 < n, p[i + 1] == 0x75, let v = hex(i + 2, 4) { b.append(unit: UInt16(v)); i += 6 }
        else if i + 2 < n, let v = hex(i + 1, 2) { b.append(unit: UInt16(v)); i += 3 }
        else { b.append(unit: 0x25); i += 1 }
    }
    return b.finish()
}

nonisolated let justGlobalUnescape: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let str = justToString(h, justArg(argv, argc, 0))
    if str.isException { return str.bits }
    defer { justFree(h, str) }
    let u = justStringCellUnits(str.strPtr)
    if u.count == 0 { return justDupped(str).bits }
    if let l = u.latin1 { return justUnescapeValue(h, str, l, u.count).bits }
    return justUnescapeValue(h, str, u.utf16.unsafelyUnwrapped, u.count).bits
}
