// StringBuilder.swift — JUST_PORT.md §2.7 (Core v2 contract; owner: CORE-03).
// Builds a string cell in place (no Swift String / [UInt16] on the value path). Starts Latin-1, widens to UTF-16 on the
// first wide unit. `finish()` leaves spare capacity flagged `builder`, so a later `s += x` on the unshared result appends in place.

import Foundation

nonisolated struct JustStringBuilder {
    var heap: JustHeapPtr
    var cell: JustStrPtr?
    var count: Int = 0
    var cap: Int
    var wide = false
    var overflow = false

    init(_ h: JustHeapPtr, capacity: Int = 16) { heap = h; cell = nil; cap = max(capacity, 1) }

    @inline(__always) private var d8: UnsafeMutablePointer<UInt8> { justStringData(cell.unsafelyUnwrapped).assumingMemoryBound(to: UInt8.self) }
    @inline(__always) private var d16: UnsafeMutablePointer<UInt16> { justStringData(cell.unsafelyUnwrapped).assumingMemoryBound(to: UInt16.self) }

    /// Room for `extra` more units; widens first when `needWide`.
    @inline(__always) private mutating func reserve(_ extra: Int, wide w: Bool) {
        if cell == nil || count + extra > cap || (w && !wide) { grow(extra, wide: w) }
    }
    @inline(never) private mutating func grow(_ extra: Int, wide w: Bool) {
        let need = count + extra
        if need > justStringMaxLength { overflow = true; return }
        let nw = wide || w
        var ncap = cap
        if cell != nil && need > cap { ncap = min(max(need, cap * 2), justStringMaxLength) } else if cell == nil { ncap = max(cap, need) }
        let c = justAllocFlat(kind: nw ? JustStringKind.utf16 : JustStringKind.latin1, count, capacity: ncap)
        if let old = cell {
            if nw == wide { memcpy(justStringData(c), justStringData(old), count * (wide ? 2 : 1)) }
            else { let s = justStringData(old).assumingMemoryBound(to: UInt8.self), d = justStringData(c).assumingMemoryBound(to: UInt16.self); for i in 0..<count { d[i] = UInt16(s[i]) } }
            free(old)
        }
        cell = c; cap = ncap; wide = nw
    }

    mutating func append(unit: UInt16) {
        if overflow { return }
        reserve(1, wide: unit > 255)
        if overflow { return }
        if wide { d16[count] = unit } else { d8[count] = UInt8(truncatingIfNeeded: unit) }
        count += 1
    }
    mutating func append(ascii: StaticString) {
        ascii.withUTF8Buffer { append(latin1: $0.baseAddress ?? UnsafePointer(bitPattern: 1)!, $0.count) }
    }
    mutating func append(latin1 p: UnsafePointer<UInt8>, _ n: Int) {
        if overflow || n == 0 { return }
        reserve(n, wide: false)
        if overflow { return }
        if wide { let d = d16 + count; for i in 0..<n { d[i] = UInt16(p[i]) } } else { memcpy(d8 + count, p, n) }
        count += n
    }
    mutating func append(utf16 p: UnsafePointer<UInt16>, _ n: Int) {
        if overflow || n == 0 { return }
        var w = wide
        if !w { for i in 0..<n where p[i] > 255 { w = true; break } }
        reserve(n, wide: w)
        if overflow { return }
        if wide { memcpy(d16 + count, p, n * 2) } else { let d = d8 + count; for i in 0..<n { d[i] = UInt8(truncatingIfNeeded: p[i]) } }
        count += n
    }
    mutating func append(_ units: JustCodeUnits) {
        if let l = units.latin1 { append(latin1: l, units.count) } else if let w = units.utf16 { append(utf16: w, units.count) }
    }
    /// borrowed
    mutating func append(string v: JustValue) { append(justStringCellUnits(v.strPtr)) }
    /// A code point as one unit or a surrogate pair.
    mutating func append(codePoint cp: UInt32) {
        if cp < 0x10000 { append(unit: UInt16(cp)) } else {
            let v = cp - 0x10000
            append(unit: UInt16(0xD800 + (v >> 10))); append(unit: UInt16(0xDC00 + (v & 0x3FF)))
        }
    }
    mutating func append(int i: Int32) {
        var b: (UInt64, UInt64) = (0, 0)
        withUnsafeMutableBytes(of: &b) { raw in let p = raw.bindMemory(to: UInt8.self).baseAddress!; append(latin1: p, justWriteInt32(i, p)) }
    }
    /// ES Number::toString(10).
    mutating func append(number d: Double) {
        var b: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &b) { raw in let p = raw.bindMemory(to: UInt8.self).baseAddress!; append(latin1: p, JustDtoa.numberToString(d, into: p)) }
    }
    /// `n` copies of unit `u`.
    mutating func append(unit u: UInt16, repeating n: Int) {
        if overflow || n <= 0 { return }
        reserve(n, wide: u > 255)
        if overflow { return }
        if wide { let d = d16 + count; for i in 0..<n { d[i] = u } } else { memset(d8 + count, Int32(u), n) }
        count += n
    }
    /// WTF-8 / UTF-8 bytes (lone surrogates survive as units, bad bytes become U+FFFD).
    mutating func append(utf8 p: UnsafePointer<UInt8>, _ n: Int) {
        var i = 0, cp: UInt32 = 0
        while i < n {
            if p[i] < 0x80 { var j = i; while j < n && p[j] < 0x80 { j += 1 }; append(latin1: p + i, j - i); i = j; continue }
            i += justUTF8Decode(p, i, n, &cp)
            append(codePoint: cp)
        }
    }

    /// JSON.stringify: appends `"` + `p[0..<n]` + `"` when the builder is Latin-1 and no unit needs an escape
    /// (< 0x20, '"', '\\'); false (nothing appended) otherwise. Copies while it checks, one word at a time.
    /// `comma` / `colon`: also write "," before and ":" after (an object member's key).
    @inline(__always) mutating func appendJSONQuotedLatin1(_ p: UnsafePointer<UInt8>, _ n: Int,
                                                         comma: Bool = false, colon: Bool = false) -> Bool {
        if overflow || wide { return false }
        if cell == nil || count &+ n &+ 4 > cap {
            grow(n &+ 4, wide: false)
            if overflow { return false }
        }
        let d = d8 + count + (comma ? 1 : 0)
        let src = UnsafeRawPointer(p), dst = UnsafeMutableRawPointer(d + 1)
        var i = 0
        while i &+ 8 <= n {
            let w = src.loadUnaligned(fromByteOffset: i, as: UInt64.self)
            if justJSONWordNeedsEscape(w) { return false }
            dst.storeBytes(of: w, toByteOffset: i, as: UInt64.self)
            i &+= 8
        }
        while i < n {
            let c = p[i]
            if c < 0x20 || c == 0x22 || c == 0x5C { return false }
            d[1 &+ i] = c
            i &+= 1
        }
        if comma { d8[count] = 0x2C }
        d[0] = 0x22; d[n &+ 1] = 0x22
        if colon { d[n &+ 2] = 0x3A }
        count &+= n &+ 2 &+ (comma ? 1 : 0) &+ (colon ? 1 : 0)
        return true
    }
    /// Lets `write` put at most `maxUnits` Latin-1 units straight into the cell; it returns how many it wrote.
    /// False (nothing written, `write` not called) when the builder is wide or over the limit.
    @inline(__always) mutating func appendLatin1Direct(max maxUnits: Int, _ write: (UnsafeMutablePointer<UInt8>) -> Int) -> Bool {
        if overflow || wide { return false }
        if cell == nil || count &+ maxUnits > cap {
            grow(maxUnits, wide: false)
            if overflow { return false }
        }
        count &+= write(d8 + count)
        return true
    }
    /// Appends ("," when `comma`, then) `n` <= 24 Latin-1 units copied in whole words: `p` must be readable up to the
    /// next multiple of 8 (a padded buffer). False (nothing appended) when wide or over the limit.
    @inline(__always) mutating func appendPaddedLatin1(_ p: UnsafePointer<UInt8>, _ n: Int, comma: Bool) -> Bool {
        if overflow || wide { return false }
        if cell == nil || count &+ 33 > cap {
            grow(33, wide: false)
            if overflow { return false }
        }
        let d = UnsafeMutableRawPointer(d8 + count + (comma ? 1 : 0)), src = UnsafeRawPointer(p)
        if comma { d8[count] = 0x2C }
        d.storeBytes(of: src.loadUnaligned(as: UInt64.self), as: UInt64.self)
        if n > 8 { d.storeBytes(of: src.loadUnaligned(fromByteOffset: 8, as: UInt64.self), toByteOffset: 8, as: UInt64.self) }
        if n > 16 { d.storeBytes(of: src.loadUnaligned(fromByteOffset: 16, as: UInt64.self), toByteOffset: 16, as: UInt64.self) }
        count &+= n &+ (comma ? 1 : 0)
        return true
    }
    /// append(unit:) for an ASCII unit, inline when it fits.
    @inline(__always) mutating func appendASCIIByte(_ b: UInt8) {
        if !wide && cell != nil && count < cap { d8[count] = b; count &+= 1 } else { append(unit: UInt16(b)) }
    }
    /// append(latin1:) for a few units: a byte loop instead of memcpy when it fits.
    @inline(__always) mutating func appendShortLatin1(_ p: UnsafePointer<UInt8>, _ n: Int) {
        if !wide && cell != nil && count &+ n <= cap {
            let d = d8 + count
            var i = 0
            while i < n { d[i] = p[i]; i &+= 1 }
            count &+= n
        } else { append(latin1: p, n) }
    }

    var length: Int { count }

    /// owned; the builder is consumed. RangeError "Out of memory" (.exception) if the length passed 2^31 - 1.
    mutating func finish() -> JustValue {
        defer { cell = nil; count = 0 }
        if overflow {
            if let c = cell { free(c) }
            return justThrow(heap, .rangeError, "Out of memory")
        }
        guard let c = cell, count > 0 else {
            if let c = cell { free(c) }
            return justEmptyString(heap)
        }
        if count == 1 && !wide { let u = UInt16(d8[0]); free(c); return justCharString(heap, u) }
        c.pointee.length = UInt32(count)
        c.pointee.flags = cap > count ? JustStringFlag.builder : 0
        justChargeString(heap, c)
        return .string(c)
    }
    mutating func discard() { if let c = cell { free(c); cell = nil }; count = 0 }
}
