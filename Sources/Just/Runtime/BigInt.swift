// BigInt.swift — JUST_PORT.md §2.8 (Core v2 contract; owner after CORE-00: CORE-13).

import Foundation

/// BigInt cell (tag 0xFFFE): sign + 32-bit limbs inline after the header, little-endian, normalised (no leading zeros).
nonisolated struct JustBigInt { var rc: Int32; var sign: UInt8; var pad: UInt8; var pad2: UInt16; var count: UInt32; var pad3: UInt32 }

/// JeffJS's BigInt value type, for arithmetic inside a native only (D4); converted at the boundary.
/// CORE-13 ports JeffJSBigIntValue's arithmetic onto it.
nonisolated struct JBigInt {
    var negative: Bool = false
    var limbs: [UInt32] = []      // little-endian magnitude
}

@inline(__always) nonisolated func justBigIntLimbs(_ b: UnsafeMutablePointer<JustBigInt>) -> UnsafeMutablePointer<UInt32> {
    (UnsafeMutableRawPointer(b) + MemoryLayout<JustBigInt>.stride).assumingMemoryBound(to: UInt32.self)
}

// MARK: - Cell layer (CORE-13)
//
// Invariants: a cell is normalised (count = significant limbs, no high zero limb), zero has count 0 and sign 0,
// and its bit length never exceeds `justBigIntMaxBits` (JSC's limit, probed: 2^20 bits; anything larger throws
// RangeError "Out of memory: BigInt generated from this operation is too big").
// Contract for the value-level functions below: arguments are BORROWED, results are OWNED (rc 1); on a thrown
// error the result is `.exception` with `h.exception` set.

nonisolated let justBigIntMaxBits = 1 << 20

nonisolated enum JustBigIntOp: UInt8 { case add, sub, mul, div, mod, pow, and, or, xor, shl, sar }

@inline(__always) nonisolated func jbOf(_ v: JustValue) -> (neg: Bool, p: JCLimbs, n: Int) {
    let b = v.bigPtr
    return (b.pointee.sign != 0, JCLimbs(justBigIntLimbs(b)), Int(b.pointee.count))
}
@inline(__always) nonisolated func jbNewCell(_ cap: Int) -> UnsafeMutablePointer<JustBigInt> {
    let raw = malloc(MemoryLayout<JustBigInt>.stride + max(cap, 1) * 4)!
    let c = raw.bindMemory(to: JustBigInt.self, capacity: 1)
    c.initialize(to: JustBigInt(rc: 1, sign: 0, pad: 0, pad2: 0, count: 0, pad3: 0))
    return c
}
/// Seals a freshly built cell (limbs already written, count n NORMALISED by the caller).
@inline(__always) nonisolated func jbSeal(_ c: UnsafeMutablePointer<JustBigInt>, _ n: Int, _ neg: Bool) -> JustValue {
    c.pointee.count = UInt32(truncatingIfNeeded: n)
    c.pointee.sign = (n != 0 && neg) ? 1 : 0
    return .bigint(c)
}
nonisolated func jbThrowTooBig(_ h: JustHeapPtr) -> JustValue {
    justThrow(h, .rangeError, "Out of memory: BigInt generated from this operation is too big")
}
/// Seal with the size limit check (frees the cell and throws when too big).
nonisolated func jbSealChecked(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustBigInt>, _ n: Int, _ neg: Bool) -> JustValue {
    if n > justBigIntMaxBits / 32 + 1 || jbmBitLength(JCLimbs(justBigIntLimbs(c)), n) > justBigIntMaxBits {
        free(c); return jbThrowTooBig(h)
    }
    return jbSeal(c, n, neg)
}
nonisolated func jbZero() -> JustValue { jbSeal(jbNewCell(1), 0, false) }

nonisolated func justNewBigInt(_ h: JustHeapPtr, _ x: Int64) -> JustValue {
    justNewBigIntU64(h, x.magnitude, negative: x < 0)
}
nonisolated func justNewBigIntU64(_ h: JustHeapPtr, _ m: UInt64, negative: Bool = false) -> JustValue {
    let c = jbNewCell(2)
    let l = justBigIntLimbs(c)
    l[0] = UInt32(truncatingIfNeeded: m); l[1] = UInt32(truncatingIfNeeded: m >> 32)
    return jbSeal(c, m == 0 ? 0 : (m >> 32 == 0 ? 1 : 2), negative)
}
nonisolated func justNewBigInt(_ h: JustHeapPtr, from j: JBigInt) -> JustValue {
    var n = j.limbs.count
    while n > 0 && j.limbs[n - 1] == 0 { n -= 1 }
    let c = jbNewCell(n)
    j.limbs.withUnsafeBufferPointer { jbmCopy(justBigIntLimbs(c), $0.baseAddress ?? UnsafePointer(bitPattern: 4)!, n) }
    return jbSealChecked(h, c, n, j.negative)
}
nonisolated func justBigIntValue(_ v: JustValue) -> JBigInt {
    let b = v.bigPtr
    let n = Int(b.pointee.count)
    return JBigInt(negative: b.pointee.sign != 0, limbs: Array(UnsafeBufferPointer(start: justBigIntLimbs(b), count: n)))
}

nonisolated func justBigIntIsZero(_ v: JustValue) -> Bool { v.bigPtr.pointee.count == 0 }
nonisolated func justBigIntHash(_ v: JustValue) -> UInt64 {
    let (neg, p, n) = jbOf(v)
    var x: UInt64 = neg ? 0x9E37_79B9_7F4A_7C15 : 0xCBF2_9CE4_8422_2325
    for i in 0..<n { x = (x ^ UInt64(p[i])) &* 0x100_0000_01B3 }
    return x
}

/// Wrapping low 64 bits of the two's complement value (BigInt64Array / BigInt.asUintN(64, x)).
nonisolated func justBigIntToUInt64(_ v: JustValue) -> UInt64 {
    let (neg, p, n) = jbOf(v)
    var u: UInt64 = 0
    if n > 0 { u = UInt64(p[0]) }
    if n > 1 { u |= UInt64(p[1]) << 32 }
    return neg ? (0 &- u) : u
}
nonisolated func justBigIntToInt64(_ v: JustValue) -> Int64 { Int64(bitPattern: justBigIntToUInt64(v)) }

// MARK: add / sub / neg

nonisolated func jbAddSigned(_ h: JustHeapPtr, _ aNeg: Bool, _ ap: JCLimbs, _ an: Int, _ bNeg: Bool, _ bp: JCLimbs, _ bn: Int) -> JustValue {
    if aNeg == bNeg {
        let (lp, ln, sp, sn) = an >= bn ? (ap, an, bp, bn) : (bp, bn, ap, an)
        let c = jbNewCell(ln + 1)
        let n = jbmAdd(justBigIntLimbs(c), lp, ln, sp, sn)
        return jbSealChecked(h, c, n, aNeg)
    }
    let cmp = jbmCmp(ap, an, bp, bn)
    if cmp == 0 { return jbZero() }
    let c = jbNewCell(max(an, bn))
    if cmp > 0 {
        let n = jbmSub(justBigIntLimbs(c), ap, an, bp, bn)
        return jbSeal(c, n, aNeg)
    }
    let n = jbmSub(justBigIntLimbs(c), bp, bn, ap, an)
    return jbSeal(c, n, bNeg)
}
nonisolated func justBigIntAdd(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue {
    let x = jbOf(a), y = jbOf(b)
    return jbAddSigned(h, x.neg, x.p, x.n, y.neg, y.p, y.n)
}
nonisolated func justBigIntSub(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue {
    let x = jbOf(a), y = jbOf(b)
    return jbAddSigned(h, x.neg, x.p, x.n, !y.neg, y.p, y.n)
}
nonisolated func justBigIntNeg(_ h: JustHeapPtr, _ a: JustValue) -> JustValue {
    let x = jbOf(a)
    let c = jbNewCell(x.n)
    jbmCopy(justBigIntLimbs(c), x.p, x.n)
    return jbSeal(c, x.n, !x.neg)       // sealing keeps the size limit (same magnitude)
}
/// ++ / -- (d = +1 / -1).
nonisolated func justBigIntAddInt(_ h: JustHeapPtr, _ a: JustValue, _ d: Int) -> JustValue {
    var one: UInt32 = 1
    let x = jbOf(a)
    return withUnsafePointer(to: &one) { jbAddSigned(h, x.neg, x.p, x.n, d < 0, $0, 1) }
}
/// ~a = -a - 1
nonisolated func justBigIntNot(_ h: JustHeapPtr, _ a: JustValue) -> JustValue {
    var one: UInt32 = 1
    let x = jbOf(a)
    return withUnsafePointer(to: &one) { jbAddSigned(h, !x.neg, x.p, x.n, true, $0, 1) }
}

// MARK: mul / div / mod / pow

nonisolated func justBigIntMul(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue {
    let x = jbOf(a), y = jbOf(b)
    if x.n == 0 || y.n == 0 { return jbZero() }
    if x.n == 1 && y.n == 1 {
        return justNewBigIntU64(h, UInt64(x.p[0]) &* UInt64(y.p[0]), negative: x.neg != y.neg)
    }
    if jbmBitLength(x.p, x.n) + jbmBitLength(y.p, y.n) - 1 > justBigIntMaxBits { return jbThrowTooBig(h) }
    let c = jbNewCell(x.n + y.n)
    let n = jbmMul(justBigIntLimbs(c), x.p, x.n, y.p, y.n)
    return jbSealChecked(h, c, n, x.neg != y.neg)
}

/// Truncating division (JS `/`) or remainder (JS `%`, sign of the dividend).
nonisolated func jbDivMod(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue, wantQuotient: Bool) -> JustValue {
    let x = jbOf(a), y = jbOf(b)
    if y.n == 0 { return justThrow(h, .rangeError, .bigintDivByZero) }
    if x.n == 0 { return jbZero() }
    if x.n <= 2 && y.n <= 2 {
        let u = UInt64(x.p[0]) | (x.n > 1 ? UInt64(x.p[1]) << 32 : 0)
        let v = UInt64(y.p[0]) | (y.n > 1 ? UInt64(y.p[1]) << 32 : 0)
        return wantQuotient ? justNewBigIntU64(h, u / v, negative: x.neg != y.neg)
                            : justNewBigIntU64(h, u % v, negative: x.neg)
    }
    let ql = x.n >= y.n ? x.n - y.n + 1 : 1
    if wantQuotient {
        let c = jbNewCell(ql)
        let r = jbmAlloc(y.n)
        let (qn, _) = jbmDivMod(justBigIntLimbs(c), r, x.p, x.n, y.p, y.n)
        free(r)
        return jbSeal(c, qn, x.neg != y.neg)
    }
    let q = jbmAlloc(ql)
    let c = jbNewCell(y.n)
    let (_, rn) = jbmDivMod(q, justBigIntLimbs(c), x.p, x.n, y.p, y.n)
    free(q)
    return jbSeal(c, rn, x.neg)
}
nonisolated func justBigIntDiv(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue { jbDivMod(h, a, b, wantQuotient: true) }
nonisolated func justBigIntMod(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue { jbDivMod(h, a, b, wantQuotient: false) }

nonisolated func justBigIntPow(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue {
    let x = jbOf(a), y = jbOf(b)
    if y.neg { return justThrow(h, .rangeError, .bigintNegativeExponent) }
    if y.n == 0 { return justNewBigInt(h, 1) }
    if x.n == 0 { return jbZero() }
    let odd = y.p[0] & 1 == 1
    if x.n == 1 && x.p[0] == 1 { return justNewBigInt(h, x.neg && odd ? -1 : 1) }
    if y.n > 1 { return jbThrowTooBig(h) }
    let e = Int(y.p[0])
    let xb = jbmBitLength(x.p, x.n)
    if (xb - 1) * e + 1 > justBigIntMaxBits { return jbThrowTooBig(h) }
    // square-and-multiply on malloc'd magnitudes
    var res: JLimbs = jbmAlloc(1); res[0] = 1; var rn = 1
    var base = jbmAlloc(x.n); jbmCopy(base, x.p, x.n); var bn = x.n
    var k = e
    var failed = false
    while k > 0 {
        if k & 1 == 1 {
            let t = jbmAlloc(rn + bn)
            let n = jbmMul(t, res, rn, base, bn)
            free(res); res = t; rn = n
            if jbmBitLength(res, rn) > justBigIntMaxBits { failed = true; break }
        }
        k >>= 1
        if k > 0 {
            let t = jbmAlloc(2 * bn)
            let n = jbmMul(t, base, bn, base, bn)
            free(base); base = t; bn = n
            if jbmBitLength(base, bn) > justBigIntMaxBits { failed = true; break }
        }
    }
    free(base)
    if failed { free(res); return jbThrowTooBig(h) }
    let c = jbNewCell(rn)
    jbmCopy(justBigIntLimbs(c), res, rn)
    free(res)
    return jbSeal(c, rn, x.neg && odd)
}

// MARK: shifts

/// Decodes the shift count BigInt: (negative, huge (>= 2^31), magnitude when not huge).
@inline(__always) nonisolated func jbShiftAmount(_ b: JustValue) -> (neg: Bool, huge: Bool, n: Int) {
    let y = jbOf(b)
    if y.n == 0 { return (false, false, 0) }
    if y.n > 1 || y.p[0] >= 0x8000_0000 { return (y.neg, true, 0) }
    return (y.neg, false, Int(y.p[0]))
}
nonisolated func jbShl(_ h: JustHeapPtr, _ a: JustValue, _ n: Int) -> JustValue {
    let x = jbOf(a)
    if x.n == 0 { return jbZero() }
    if n == 0 { return justDupped(a) }
    if jbmBitLength(x.p, x.n) + n > justBigIntMaxBits { return jbThrowTooBig(h) }
    let c = jbNewCell(x.n + (n >> 5) + 1)
    let r = jbmShl(justBigIntLimbs(c), x.p, x.n, n)
    return jbSeal(c, r, x.neg)
}
nonisolated func jbSar(_ h: JustHeapPtr, _ a: JustValue, _ n: Int, huge: Bool) -> JustValue {
    let x = jbOf(a)
    if x.n == 0 { return jbZero() }
    if huge { return x.neg ? justNewBigInt(h, -1) : jbZero() }
    if n == 0 { return justDupped(a) }
    let c = jbNewCell(x.n + 1)
    var lost = false
    var r = jbmShr(justBigIntLimbs(c), x.p, x.n, n, lost: &lost)
    if x.neg && lost { r = jbmIncr(justBigIntLimbs(c), r) }       // floor: -(m + 1)
    return jbSeal(c, r, x.neg)
}
/// a << b (b may be negative or huge)
nonisolated func justBigIntShl(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue {
    let s = jbShiftAmount(b)
    if s.neg { return jbSar(h, a, s.n, huge: s.huge) }
    if s.huge { return justBigIntIsZero(a) ? jbZero() : jbThrowTooBig(h) }
    return jbShl(h, a, s.n)
}
/// a >> b
nonisolated func justBigIntSar(_ h: JustHeapPtr, _ a: JustValue, _ b: JustValue) -> JustValue {
    let s = jbShiftAmount(b)
    if s.neg {
        if s.huge { return justBigIntIsZero(a) ? jbZero() : jbThrowTooBig(h) }
        return jbShl(h, a, s.n)
    }
    return jbSar(h, a, s.n, huge: s.huge)
}

// MARK: bitwise (two's complement)

nonisolated func justBigIntBitwise(_ h: JustHeapPtr, _ op: JustBigIntOp, _ a: JustValue, _ b: JustValue) -> JustValue {
    let x = jbOf(a), y = jbOf(b)
    let n = max(x.n, y.n) + 1
    let c = jbNewCell(n)
    let r = justBigIntLimbs(c)
    var ca: UInt64 = 1, cb: UInt64 = 1
    for i in 0..<n {
        var u: UInt32 = i < x.n ? x.p[i] : 0
        if x.neg { let t = UInt64(~u) &+ ca; u = UInt32(truncatingIfNeeded: t); ca = t >> 32 }
        var w: UInt32 = i < y.n ? y.p[i] : 0
        if y.neg { let t = UInt64(~w) &+ cb; w = UInt32(truncatingIfNeeded: t); cb = t >> 32 }
        switch op {
        case .and: r[i] = u & w
        case .or: r[i] = u | w
        default: r[i] = u ^ w
        }
    }
    let neg = r[n - 1] & 0x8000_0000 != 0
    if neg {
        var carry: UInt64 = 1
        for i in 0..<n { let t = UInt64(~r[i]) &+ carry; r[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32 }
    }
    return jbSealChecked(h, c, jbmNorm(r, n), neg)
}

// MARK: compare

/// -1 / 0 / 1
nonisolated func justBigIntCompare(_ a: JustValue, _ b: JustValue) -> Int {
    let x = jbOf(a), y = jbOf(b)
    if x.neg != y.neg { return x.neg ? -1 : 1 }
    let c = jbmCmp(x.p, x.n, y.p, y.n)
    return x.neg ? -c : c
}

/// Dispatcher for the VM / builtin natives.
nonisolated func justBigIntBinary(_ h: JustHeapPtr, _ op: JustBigIntOp, _ a: JustValue, _ b: JustValue) -> JustValue {
    switch op {
    case .add: return justBigIntAdd(h, a, b)
    case .sub: return justBigIntSub(h, a, b)
    case .mul: return justBigIntMul(h, a, b)
    case .div: return justBigIntDiv(h, a, b)
    case .mod: return justBigIntMod(h, a, b)
    case .pow: return justBigIntPow(h, a, b)
    case .and, .or, .xor: return justBigIntBitwise(h, op, a, b)
    case .shl: return justBigIntShl(h, a, b)
    case .sar: return justBigIntSar(h, a, b)
    }
}

// MARK: asIntN / asUintN

/// BigInt.asUintN(bits, x). `bits` already validated as an integer in [0, 2^53-1].
nonisolated func justBigIntAsUintN(_ h: JustHeapPtr, _ bits: UInt64, _ a: JustValue) -> JustValue {
    let x = jbOf(a)
    if bits == 0 || x.n == 0 { return jbZero() }
    if !x.neg {
        if bits >= UInt64(jbmBitLength(x.p, x.n)) { return justDupped(a) }
    } else if bits > UInt64(justBigIntMaxBits) { return jbThrowTooBig(h) }
    let nb = Int(min(bits, UInt64(justBigIntMaxBits + 64)))
    let n = (nb + 31) / 32
    let c = jbNewCell(n)
    let r = justBigIntLimbs(c)
    for i in 0..<n { r[i] = i < x.n ? x.p[i] : 0 }
    if x.neg {
        var carry: UInt64 = 1
        for i in 0..<n { let t = UInt64(~r[i]) &+ carry; r[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32 }
    }
    let top = nb & 31
    if top != 0 { r[n - 1] &= (UInt32(1) << UInt32(top)) &- 1 }
    return jbSealChecked(h, c, jbmNorm(r, n), false)
}
nonisolated func justBigIntAsIntN(_ h: JustHeapPtr, _ bits: UInt64, _ a: JustValue) -> JustValue {
    let x = jbOf(a)
    if bits == 0 || x.n == 0 { return jbZero() }
    let xb = UInt64(jbmBitLength(x.p, x.n))
    if bits > xb { return justDupped(a) }                         // fits with room for the sign
    if bits == xb && x.neg {                                      // -2^(bits-1) fits exactly when |x| is that power of two
        var pow2 = x.p[x.n - 1] == (UInt32(1) << UInt32((bits - 1) & 31))
        if pow2 { for i in 0..<(x.n - 1) where x.p[i] != 0 { pow2 = false; break } }
        if pow2 { return justDupped(a) }
    }
    let nb = Int(bits)                                            // bits <= xb <= 2^20 here
    let n = (nb + 31) / 32
    let c = jbNewCell(n)
    let r = justBigIntLimbs(c)
    for i in 0..<n { r[i] = i < x.n ? x.p[i] : 0 }
    if x.neg {
        var carry: UInt64 = 1
        for i in 0..<n { let t = UInt64(~r[i]) &+ carry; r[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32 }
    }
    let top = nb & 31
    if top != 0 { r[n - 1] &= (UInt32(1) << UInt32(top)) &- 1 }
    let signBit = (r[(nb - 1) >> 5] >> UInt32((nb - 1) & 31)) & 1 != 0
    if signBit {                                                  // value - 2^bits: magnitude = 2^bits - u
        var carry: UInt64 = 1
        for i in 0..<n { let t = UInt64(~r[i]) &+ carry; r[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32 }
        if top != 0 { r[n - 1] &= (UInt32(1) << UInt32(top)) &- 1 }
        return jbSeal(c, jbmNorm(r, n), true)
    }
    return jbSeal(c, jbmNorm(r, n), false)
}

// MARK: Number interop

/// Correctly rounded (round-half-even) conversion, like JSC.
nonisolated func justBigIntToDouble(_ v: JustValue) -> Double {
    let (neg, p, n) = jbOf(v)
    if n == 0 { return 0 }
    let bits = jbmBitLength(p, n)
    var d: Double
    if bits <= 64 {
        var m = UInt64(p[0])
        if n > 1 { m |= UInt64(p[1]) << 32 }
        d = Double(m)
    } else {
        let shift = bits - 64
        var m = jbGetBits64(p, n, shift)
        var sticky = false
        let w = shift >> 5
        for i in 0..<w where p[i] != 0 { sticky = true; break }
        if !sticky && shift & 31 != 0 && p[w] & ((UInt32(1) << UInt32(shift & 31)) - 1) != 0 { sticky = true }
        if sticky { m |= 1 }
        d = scalbn(Double(m), shift)
    }
    return neg ? -d : d
}
/// 64 bits starting at bit `pos` (bits past the top read as 0).
nonisolated func jbGetBits64(_ p: JCLimbs, _ n: Int, _ pos: Int) -> UInt64 {
    let w = pos >> 5, o = UInt64(pos & 31)
    func limb(_ i: Int) -> UInt64 { i < n ? UInt64(p[i]) : 0 }
    var r = limb(w) >> o
    if o == 0 { r |= limb(w + 1) << 32 } else { r |= limb(w + 1) << (32 - o); r |= limb(w + 2) << (64 - o) }
    return r
}
/// BigInt from an integral finite double; nil for NaN/Infinity/fractions (caller throws).
nonisolated func justBigIntFromDouble(_ h: JustHeapPtr, _ d: Double) -> JustValue? {
    if !d.isFinite || d != d.rounded(.towardZero) { return nil }
    if d == 0 { return jbZero() }
    let a = abs(d)
    if a < 9.223372036854775808e18 { return justNewBigIntU64(h, UInt64(a), negative: d < 0) }
    let sig = a.significandBitPattern | (1 << 52)
    let e = Int(a.exponent) - 52
    let c = jbNewCell(34)
    var s: (UInt32, UInt32) = (UInt32(truncatingIfNeeded: sig), UInt32(truncatingIfNeeded: sig >> 32))
    let n = withUnsafePointer(to: &s) { $0.withMemoryRebound(to: UInt32.self, capacity: 2) { jbmShl(justBigIntLimbs(c), $0, 2, e) } }
    return jbSeal(c, n, d < 0)
}
/// Exact comparison of a BigInt with a Number: -1/0/1, nil when d is NaN.
nonisolated func justBigIntCompareDouble(_ a: JustValue, _ d: Double) -> Int? {
    if d.isNaN { return nil }
    let (neg, p, n) = jbOf(a)
    if d.isInfinite { return d > 0 ? -1 : 1 }
    if n == 0 { return d > 0 ? -1 : (d < 0 ? 1 : 0) }
    if d == 0 { return neg ? -1 : 1 }
    if neg != (d < 0) { return neg ? -1 : 1 }
    // same sign: compare magnitudes, flip for negatives
    let ad = abs(d)
    var c: Int
    let bits = jbmBitLength(p, n)
    if ad < 1 { c = 1 } else {
        let e = Int(ad.exponent)
        if bits - 1 != e { c = (bits - 1) < e ? -1 : 1 }
        else if e <= 63 {
            var m = UInt64(p[0]); if n > 1 { m |= UInt64(p[1]) << 32 }
            let fl = ad.rounded(.down)
            let f = UInt64(fl)
            if m != f { c = m < f ? -1 : 1 } else { c = ad > fl ? -1 : 0 }
        } else {
            let sig = ad.significandBitPattern | (1 << 52)
            let top = jbGetBits64(p, n, bits - 53) & ((1 << 53) - 1)
            if top != sig { c = top < sig ? -1 : 1 }
            else {
                var low = false
                let k = bits - 53
                for i in 0..<(k >> 5) where p[i] != 0 { low = true; break }
                if !low && k & 31 != 0 && p[k >> 5] & ((UInt32(1) << UInt32(k & 31)) - 1) != 0 { low = true }
                c = low ? 1 : 0
            }
        }
    }
    return neg ? -c : c
}

// MARK: radix conversion

private nonisolated let jbDigitChars: StaticString = "0123456789abcdefghijklmnopqrstuvwxyz"
@inline(__always) nonisolated func jbDigitChar(_ d: UInt32) -> UInt8 { jbDigitChars.utf8Start[Int(d)] }
@inline(__always) nonisolated func jbDigitVal(_ c: UInt8) -> Int {
    switch c {
    case 0x30...0x39: return Int(c) - 0x30
    case 0x61...0x7A: return Int(c) - 0x61 + 10
    case 0x41...0x5A: return Int(c) - 0x41 + 10
    default: return 99
    }
}
/// Limb count at which radix conversion switches from the quadratic loops to divide and conquer (tuned).
nonisolated(unsafe) var jbRadixDCThreshold = 40

/// Largest chunk of digits whose value fits a limb: (digits, radix^digits).
nonisolated func jbChunk(_ radix: Int) -> (Int, UInt32) {
    var c = 1
    var v = UInt64(radix)
    while v * UInt64(radix) <= 0xFFFF_FFFF { v *= UInt64(radix); c += 1 }
    return (c, UInt32(v))
}

/// x (xn limbs) as exactly `chunks` * c digits, written from the end of out[0..chunks*c). Consumes a scratch copy.
nonisolated func jbDigitsNaive(_ x: JCLimbs, _ xn: Int, _ radix: Int, _ c: Int, _ rc: UInt32, chunks: Int, _ out: UnsafeMutablePointer<UInt8>) {
    let t = jbmAlloc(xn); jbmCopy(t, x, xn)
    var n = xn
    var pos = chunks * c
    var k = 0
    while k < chunks {
        var v: UInt32 = 0
        if n > 0 { v = jbmDivSmall(t, t, n, rc); n = jbmNorm(t, n) }
        if radix == 10 {
            for _ in 0..<c { pos -= 1; out[pos] = 0x30 &+ UInt8(truncatingIfNeeded: v % 10); v /= 10 }
        } else {
            let r = UInt32(radix)
            for _ in 0..<c { pos -= 1; out[pos] = jbDigitChar(v % r); v /= r }
        }
        k += 1
    }
    free(t)
}

nonisolated struct JBPowers {
    var p: UnsafeMutablePointer<(JLimbs, Int)>          // p[i] = rc^(2^i)
    var count: Int
}
nonisolated func jbPowersInit(_ rc: UInt32) -> JBPowers {
    let p = UnsafeMutablePointer<(JLimbs, Int)>.allocate(capacity: 48)
    let l = jbmAlloc(1); l[0] = rc
    p[0] = (l, 1)
    return JBPowers(p: p, count: 1)
}
nonisolated func jbPowersEnsure(_ pw: inout JBPowers, _ i: Int) {
    while pw.count <= i {
        let (a, an) = pw.p[pw.count - 1]
        let t = jbmAlloc(2 * an)
        let n = jbmMul(t, a, an, a, an)
        pw.p[pw.count] = (t, n); pw.count += 1
    }
}
nonisolated func jbPowersFree(_ pw: JBPowers) {
    for i in 0..<pw.count { free(pw.p[i].0) }
    pw.p.deallocate()
}

nonisolated func jbDigitsDC(_ x: JCLimbs, _ xn: Int, _ level: Int, _ radix: Int, _ c: Int, _ rc: UInt32,
                            _ pw: inout JBPowers, _ out: UnsafeMutablePointer<UInt8>) {
    if level == 0 || xn <= jbRadixDCThreshold {
        jbDigitsNaive(x, xn, radix, c, rc, chunks: 1 << level, out); return
    }
    let (d, dn) = pw.p[level - 1]
    if xn < dn || (xn == dn && jbmCmp(x, xn, d, dn) < 0) {
        // high half is zero
        memset(out, 0x30, c << (level - 1))
        jbDigitsDC(x, xn, level - 1, radix, c, rc, &pw, out + (c << (level - 1)))
        return
    }
    let ql = xn - dn + 1
    let q = jbmAlloc(ql), r = jbmAlloc(dn)
    let (qn, rn) = jbmDivMod(q, r, x, xn, d, dn)
    jbDigitsDC(q, qn, level - 1, radix, c, rc, &pw, out)
    jbDigitsDC(r, rn, level - 1, radix, c, rc, &pw, out + (c << (level - 1)))
    free(q); free(r)
}

/// Magnitude digits in `radix` (2...36): returns a malloc'd buffer whose byte 0 is reserved (for '-') and the
/// digit count D (digits at buffer+1 ..< buffer+1+D, no leading zeros, x != 0).
nonisolated func jbMagToDigits(_ x: JCLimbs, _ xn: Int, _ radix: Int) -> (UnsafeMutablePointer<UInt8>, Int) {
    let bits = jbmBitLength(x, xn)
    if radix & (radix - 1) == 0 {
        let bpd = radix.trailingZeroBitCount
        let d = (bits + bpd - 1) / bpd
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: d + 1)
        for i in 0..<d {
            let v = UInt32(truncatingIfNeeded: jbGetBits64(x, xn, i * bpd)) & UInt32((1 << bpd) - 1)
            out[d - i] = jbDigitChar(v)
        }
        return (out, d)
    }
    let (c, rc) = jbChunk(radix)
    let dmax = Int(Double(bits) / log2(Double(radix))) + 2
    var chunks = (dmax + c - 1) / c + 1
    var level = 0
    var pw = jbPowersInit(rc)
    defer { jbPowersFree(pw) }
    if xn > jbRadixDCThreshold {
        // smallest level L with x < rc^(2^L)
        level = 0
        while true {
            jbPowersEnsure(&pw, level)
            let (pp, pn) = pw.p[level]
            if jbmCmp(x, xn, pp, pn) < 0 { break }
            level += 1
        }
        chunks = 1 << level
    }
    let total = chunks * c
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: total + 1)
    let body = buf + 1
    if xn > jbRadixDCThreshold {
        jbDigitsDC(x, xn, level, radix, c, rc, &pw, body)
    } else {
        jbDigitsNaive(x, xn, radix, c, rc, chunks: chunks, body)
    }
    var lead = 0
    while lead < total - 1 && body[lead] == 0x30 { lead += 1 }
    // shift so digits start at buf+1
    if lead > 0 { memmove(body, body + lead, total - lead) }
    return (buf, total - lead)
}

nonisolated func justBigIntToString(_ h: JustHeapPtr, _ v: JustValue, radix: Int) -> JustValue {
    let (neg, p, n) = jbOf(v)
    if n == 0 { return justCharString(h, 0x30) }
    if n == 1 && radix == 10 {
        // fast path: a single limb
        var tmp: (UInt64, UInt64, UInt64) = (0, 0, 0)
        return withUnsafeMutableBytes(of: &tmp) { raw in
            let b = raw.bindMemory(to: UInt8.self).baseAddress!
            var pos = 24
            var x = p[0]
            repeat { pos -= 1; b[pos] = 0x30 &+ UInt8(truncatingIfNeeded: x % 10); x /= 10 } while x != 0
            if neg { pos -= 1; b[pos] = 0x2D }
            return justNewStringLatin1(h, b + pos, 24 - pos)
        }
    }
    let (buf, d) = jbMagToDigits(p, n, radix)
    defer { buf.deallocate() }
    if neg { buf[0] = 0x2D; return justNewStringLatin1(h, buf, d + 1) }
    return justNewStringLatin1(h, buf + 1, d)
}

/// Digits (validated by the caller as < radix) to limbs. Returns malloc'd limbs + normalised count.
nonisolated func jbDigitsToMag(_ s: UnsafePointer<UInt8>, _ nd: Int, _ radix: Int) -> (JLimbs, Int) {
    if radix & (radix - 1) == 0 {
        let bpd = radix.trailingZeroBitCount
        let nl = (nd * bpd + 31) / 32 + 1
        let r = jbmAllocZero(nl)
        var pos = 0
        var i = nd - 1
        while i >= 0 {
            let d = UInt64(jbDigitVal(s[i]))
            let w = pos >> 5, o = UInt64(pos & 31)
            let v = d << o
            r[w] |= UInt32(truncatingIfNeeded: v)
            if v >> 32 != 0 { r[w + 1] |= UInt32(truncatingIfNeeded: v >> 32) }
            pos += bpd; i -= 1
        }
        return (r, jbmNorm(r, nl))
    }
    let (c, rc) = jbChunk(radix)
    if nd <= c * jbRadixDCThreshold {
        let nl = nd / c + 2
        let r = jbmAllocZero(nl)
        var n = 0
        var i = 0
        let first = nd % c == 0 ? c : nd % c
        var take = first
        while i < nd {
            var chunk: UInt32 = 0
            var scale: UInt64 = 1
            for k in 0..<take { chunk = chunk &* UInt32(radix) &+ UInt32(jbDigitVal(s[i + k])); scale *= UInt64(radix) }
            n = jbmMulSmall(r, r, n, UInt32(truncatingIfNeeded: scale), add: chunk)
            i += take; take = c
        }
        return (r, n)
    }
    var pw = jbPowersInit(rc)
    defer { jbPowersFree(pw) }
    return jbParseDC(s, nd, radix, c, &pw)
}
nonisolated func jbParseDC(_ s: UnsafePointer<UInt8>, _ nd: Int, _ radix: Int, _ c: Int, _ pw: inout JBPowers) -> (JLimbs, Int) {
    if nd <= c * jbRadixDCThreshold {
        return jbDigitsToMag(s, nd, radix)
    }
    var level = 0
    while c << (level + 1) < nd { level += 1 }
    let lowLen = c << level
    let (hi, hn) = jbParseDC(s, nd - lowLen, radix, c, &pw)
    let (lo, ln) = jbParseDC(s + (nd - lowLen), lowLen, radix, c, &pw)
    jbPowersEnsure(&pw, level)
    let (pp, pn) = pw.p[level]
    let r = jbmAllocZero(hn + pn + 1)
    var n = 0
    if hn > 0 { n = jbmMul(r, hi, hn, pp, pn) }
    if ln > 0 {
        if n < ln { jbmZero(r + n, ln - n); n = ln }
        let carry = jbmAddIn(r, n, lo, ln)
        if carry != 0 { r[n] = 1; n += 1 }
    }
    free(hi); free(lo)
    return (r, jbmNorm(r, hn + pn + 1))
}

/// Digits-only parse used by the lexer for BigInt literals (no sign/prefix/separators) and by StringToBigInt.
/// Returns the BigInt, `.undefined` when a digit is invalid / the text is empty, `.exception` when too big.
nonisolated func justBigIntParseDigits(_ h: JustHeapPtr, _ s: UnsafePointer<UInt8>, _ n: Int, radix: Int, negative: Bool = false) -> JustValue {
    if n == 0 { return .undefined }
    for i in 0..<n where jbDigitVal(s[i]) >= radix { return .undefined }
    // quick size bound before the work
    if Double(n) * log2(Double(radix)) > Double(justBigIntMaxBits) + 64 {
        var i = 0
        while i < n - 1 && s[i] == 0x30 { i += 1 }                    // leading zeros do not count
        if Double(n - i) * log2(Double(radix)) > Double(justBigIntMaxBits) + 64 { return jbThrowTooBig(h) }
        return justBigIntParseDigits(h, s + i, n - i, radix: radix, negative: negative)
    }
    let (r, rn) = jbDigitsToMag(s, n, radix)
    if rn > justBigIntMaxBits / 32 + 1 || jbmBitLength(r, rn) > justBigIntMaxBits { free(r); return jbThrowTooBig(h) }
    let c = jbNewCell(rn)
    jbmCopy(justBigIntLimbs(c), r, rn)
    free(r)
    return jbSeal(c, rn, negative)
}

@inline(__always) nonisolated func jbIsJSSpace(_ u: UInt16) -> Bool {
    switch u {
    case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
    case 0x2000...0x200A: return true
    default: return false
    }
}

/// StringToBigInt (ES 7.1.14 / StringIntegerLiteral). `s` is a string value. `.undefined` = not a valid literal
/// (caller throws SyntaxError / yields false / NaN-equivalent), `.exception` = too big (RangeError thrown).
nonisolated func justStringToBigInt(_ h: JustHeapPtr, _ s: JustValue) -> JustValue {
    let u = justStringUnits(h, s)
    var lo = 0, hi = u.count
    while lo < hi && jbIsJSSpace(u[lo]) { lo += 1 }
    while hi > lo && jbIsJSSpace(u[hi - 1]) { hi -= 1 }
    if lo == hi { return jbZero() }
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: hi - lo)
    defer { buf.deallocate() }
    for i in lo..<hi {
        let x = u[i]
        if x >= 0x80 { return .undefined }
        buf[i - lo] = UInt8(x)
    }
    var p = buf, n = hi - lo
    var neg = false, radix = 10
    if p[0] == 0x2B || p[0] == 0x2D {
        neg = p[0] == 0x2D; p += 1; n -= 1
        if n == 0 { return jbZero() }                  // JSC: a lone sign is 0n (BigInt("-"), 0n == "+"; BLT-21 probe)
    } else if n > 2 && p[0] == 0x30 {
        switch p[1] {
        case 0x78, 0x58: radix = 16; p += 2; n -= 2
        case 0x6F, 0x4F: radix = 8; p += 2; n -= 2
        case 0x62, 0x42: radix = 2; p += 2; n -= 2
        default: break
        }
    } else if n == 2 && p[0] == 0x30 && (p[1] | 0x20 == 0x78 || p[1] | 0x20 == 0x6F || p[1] | 0x20 == 0x62) {
        return .undefined
    }
    return justBigIntParseDigits(h, p, n, radix: radix, negative: neg)
}
/// Same value: sign and limbs (cells are normalised).
nonisolated func justBigIntEqualsCells(_ a: UnsafeMutablePointer<JustBigInt>, _ b: UnsafeMutablePointer<JustBigInt>) -> Bool {
    if a == b { return true }
    guard a.pointee.sign == b.pointee.sign, a.pointee.count == b.pointee.count else { return false }
    return memcmp(justBigIntLimbs(a), justBigIntLimbs(b), Int(a.pointee.count) * 4) == 0
}

/// justFreeCell's bigint arm.
nonisolated func justFreeBigInt(_ h: JustHeapPtr, _ b: UnsafeMutablePointer<JustBigInt>) {
    free(b)
}
