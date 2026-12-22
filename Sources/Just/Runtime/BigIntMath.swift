// BigIntMath.swift — CORE-13: magnitude arithmetic on raw 32-bit limb buffers (little-endian, no Swift Array/ARC).
//
// Everything here works on `UnsafeMutablePointer<UInt32>` + a limb count. Results are written to caller-provided
// buffers; scratch is malloc'd and freed inside the call. Lengths of INPUT magnitudes must be normalised (no
// high zero limb) unless a function says otherwise; every function that returns a length returns it normalised.
//
// Algorithms: schoolbook below `jbmKaratsubaThreshold`, Karatsuba above (unbalanced operands are chunked),
// Knuth algorithm D division, Burnikel-Ziegler recursive division above `jbmBZThreshold` (its multiplies are
// Karatsuba, so division is sub-quadratic), divide-and-conquer radix conversion in BigInt.swift.

import Foundation

typealias JLimbs = UnsafeMutablePointer<UInt32>
typealias JCLimbs = UnsafePointer<UInt32>

/// Limbs at which Karatsuba beats schoolbook (tuned in the BigIntTests benchmark).
nonisolated(unsafe) var jbmKaratsubaThreshold = 32
/// Divisor limbs at which Burnikel-Ziegler beats Knuth D.
nonisolated(unsafe) var jbmBZThreshold = 80

// MARK: Small helpers

@inline(__always) nonisolated func jbmNorm(_ a: JCLimbs, _ n: Int) -> Int {
    var n = n
    while n > 0 && a[n - 1] == 0 { n -= 1 }
    return n
}
@inline(__always) nonisolated func jbmAlloc(_ n: Int) -> JLimbs {
    malloc(max(n, 1) * 4)!.assumingMemoryBound(to: UInt32.self)
}
@inline(__always) nonisolated func jbmAllocZero(_ n: Int) -> JLimbs {
    calloc(max(n, 1), 4)!.assumingMemoryBound(to: UInt32.self)
}
@inline(__always) nonisolated func jbmZero(_ r: JLimbs, _ n: Int) {
    if n > 0 { memset(r, 0, n * 4) }
}
@inline(__always) nonisolated func jbmCopy(_ r: JLimbs, _ a: JCLimbs, _ n: Int) {
    if n > 0 { memmove(r, a, n * 4) }
}

/// Number of significant bits (0 for zero). `a` normalised.
@inline(__always) nonisolated func jbmBitLength(_ a: JCLimbs, _ n: Int) -> Int {
    n == 0 ? 0 : (n - 1) * 32 + (32 - a[n - 1].leadingZeroBitCount)
}

/// Magnitude compare of normalised a, b: -1/0/1.
nonisolated func jbmCmp(_ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) -> Int {
    if an != bn { return an < bn ? -1 : 1 }
    var i = an - 1
    while i >= 0 {
        let x = a[i], y = b[i]
        if x != y { return x < y ? -1 : 1 }
        i -= 1
    }
    return 0
}

/// Compare equal-length (not necessarily normalised) blocks.
nonisolated func jbmCmpN(_ a: JCLimbs, _ b: JCLimbs, _ n: Int) -> Int {
    var i = n - 1
    while i >= 0 {
        let x = a[i], y = b[i]
        if x != y { return x < y ? -1 : 1 }
        i -= 1
    }
    return 0
}

// MARK: Add / sub

/// r = a + b. an >= bn required. r has room for an+1 limbs; may alias a. Returns normalised length.
nonisolated func jbmAdd(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) -> Int {
    var carry: UInt64 = 0
    var i = 0
    while i < bn {
        let t = UInt64(a[i]) &+ UInt64(b[i]) &+ carry
        r[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32
        i += 1
    }
    while i < an {
        let t = UInt64(a[i]) &+ carry
        r[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32
        i += 1
    }
    if carry != 0 { r[an] = UInt32(truncatingIfNeeded: carry); return an + 1 }
    return an
}

/// r = a - b, a >= b (an >= bn). May alias a. Returns normalised length.
nonisolated func jbmSub(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) -> Int {
    var borrow: UInt64 = 0
    var i = 0
    while i < bn {
        let t = UInt64(a[i]) &- UInt64(b[i]) &- borrow
        r[i] = UInt32(truncatingIfNeeded: t); borrow = (t >> 32) & 1
        i += 1
    }
    while i < an {
        let t = UInt64(a[i]) &- borrow
        r[i] = UInt32(truncatingIfNeeded: t); borrow = (t >> 32) & 1
        i += 1
    }
    return jbmNorm(r, an)
}

/// a[0..an) += b[0..bn) (bn <= an), unnormalised lengths allowed. Returns the carry out of limb an-1.
@discardableResult
nonisolated func jbmAddIn(_ a: JLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) -> UInt32 {
    var carry: UInt64 = 0
    var i = 0
    while i < bn {
        let t = UInt64(a[i]) &+ UInt64(b[i]) &+ carry
        a[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32
        i += 1
    }
    while carry != 0 && i < an {
        let t = UInt64(a[i]) &+ carry
        a[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32
        i += 1
    }
    return UInt32(truncatingIfNeeded: carry)
}

/// a[0..an) -= b[0..bn) (bn <= an). Returns the borrow out of limb an-1.
@discardableResult
nonisolated func jbmSubIn(_ a: JLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) -> UInt32 {
    var borrow: UInt64 = 0
    var i = 0
    while i < bn {
        let t = UInt64(a[i]) &- UInt64(b[i]) &- borrow
        a[i] = UInt32(truncatingIfNeeded: t); borrow = (t >> 32) & 1
        i += 1
    }
    while borrow != 0 && i < an {
        let t = UInt64(a[i]) &- borrow
        a[i] = UInt32(truncatingIfNeeded: t); borrow = (t >> 32) & 1
        i += 1
    }
    return UInt32(truncatingIfNeeded: borrow)
}

/// a += 1 (in place, an limbs, room for one more). Returns new normalised length.
nonisolated func jbmIncr(_ a: JLimbs, _ an: Int) -> Int {
    var i = 0
    while i < an {
        a[i] = a[i] &+ 1
        if a[i] != 0 { return an }
        i += 1
    }
    a[an] = 1
    return an + 1
}

// MARK: Multiply

/// r[0..an+bn) = a * b, schoolbook. No alias. Inputs may be unnormalised.
nonisolated func jbmMulSchool(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) {
    jbmZero(r, an + bn)
    var i = 0
    while i < an {
        let ai = UInt64(a[i])
        if ai != 0 {
            var carry: UInt64 = 0
            let o = r + i
            var j = 0
            while j < bn {
                let t = ai &* UInt64(b[j]) &+ UInt64(o[j]) &+ carry
                o[j] = UInt32(truncatingIfNeeded: t); carry = t >> 32
                j += 1
            }
            o[bn] = UInt32(truncatingIfNeeded: carry)
        }
        i += 1
    }
}

/// r[0..an+bn) = a * b with an >= bn >= 1 (unnormalised OK). No alias.
nonisolated func jbmMulRec(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) {
    if bn < jbmKaratsubaThreshold { jbmMulSchool(r, a, an, b, bn); return }
    if an >= 2 * bn {
        // Unbalanced: bn-sized chunks of a times b, accumulated.
        jbmZero(r, an + bn)
        let tmp = jbmAlloc(2 * bn)
        var off = 0
        while off < an {
            let len = min(bn, an - off)
            jbmMulRec(tmp, b, bn, a + off, len)
            jbmAddIn(r + off, an + bn - off, tmp, bn + len)
            off += len
        }
        free(tmp)
        return
    }
    let h = (an + 1) / 2
    if bn <= h {
        // b fits under the split point of a: two products.
        let tmp = jbmAlloc(an - h + bn)
        jbmMulRec(r, a, h, b, bn)                         // a0 * b
        jbmZero(r + h + bn, an + bn - h - bn)
        jbmMulRec(tmp, b, bn, a + h, an - h)              // a1 * b  (an-h <= bn)
        jbmAddIn(r + h, an + bn - h, tmp, an - h + bn)
        free(tmp)
        return
    }
    // Karatsuba: a = a0 + a1 x^h, b = b0 + b1 x^h.
    let n1 = an - h, m1 = bn - h                          // n1 >= m1 >= 1
    jbmMulRec(r, a, h, b, h)                               // z0 = a0*b0 -> r[0..2h)
    jbmMulRec(r + 2 * h, a + h, n1, b + h, m1)             // z2 = a1*b1 -> r[2h..an+bn)
    let sa = jbmAlloc(h + 1), sb = jbmAlloc(h + 1)
    let z1 = jbmAlloc(2 * h + 2)
    // sa = a0 + a1 ; sb = b0 + b1
    jbmCopy(sa, a, h); sa[h] = 0
    jbmAddIn(sa, h + 1, a + h, n1)
    jbmCopy(sb, b, h); sb[h] = 0
    jbmAddIn(sb, h + 1, b + h, m1)
    var san = h + 1, sbn = h + 1
    if sa[h] == 0 { san = h }
    if sb[h] == 0 { sbn = h }
    if san >= sbn { jbmMulRec(z1, sa, san, sb, sbn) } else { jbmMulRec(z1, sb, sbn, sa, san) }
    var z1n = san + sbn
    // z1 -= z0 ; z1 -= z2
    let z0n = jbmNorm(r, 2 * h), z2n = jbmNorm(r + 2 * h, n1 + m1)
    jbmSubIn(z1, z1n, r, z0n)
    jbmSubIn(z1, z1n, r + 2 * h, z2n)
    z1n = jbmNorm(z1, z1n)
    // r += z1 << h
    jbmAddIn(r + h, an + bn - h, z1, z1n)
    free(sa); free(sb); free(z1)
}

/// r[0..an+bn) = a * b. a, b normalised and non-empty-or-empty. r must not alias a or b. Returns normalised length.
nonisolated func jbmMul(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) -> Int {
    if an == 0 || bn == 0 { return 0 }
    if an >= bn { jbmMulRec(r, a, an, b, bn) } else { jbmMulRec(r, b, bn, a, an) }
    return jbmNorm(r, an + bn)
}

/// r[0..an+1) = a * m + add (single limb). May alias a. Returns normalised length.
nonisolated func jbmMulSmall(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ m: UInt32, add: UInt32 = 0) -> Int {
    var carry = UInt64(add)
    let mm = UInt64(m)
    var i = 0
    while i < an {
        let t = UInt64(a[i]) &* mm &+ carry
        r[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32
        i += 1
    }
    r[an] = UInt32(truncatingIfNeeded: carry)
    return jbmNorm(r, an + 1)
}

// MARK: Shifts

/// r = a << bits. r has room for an + bits/32 + 1 limbs; no alias unless bits < 32 handled forward (don't alias).
nonisolated func jbmShl(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ bits: Int) -> Int {
    if an == 0 { return 0 }
    let words = bits >> 5, sh = UInt32(bits & 31)
    jbmZero(r, words)
    if sh == 0 {
        jbmCopy(r + words, a, an)
        return an + words
    }
    var carry: UInt32 = 0
    var i = 0
    while i < an {
        let x = a[i]
        r[i + words] = (x << sh) | carry
        carry = x >> (32 - sh)
        i += 1
    }
    r[an + words] = carry
    return jbmNorm(r, an + words + 1)
}

/// r = a >> bits (logical on the magnitude). `lost` set when any 1 bit was shifted out. r room: an limbs. No alias.
nonisolated func jbmShr(_ r: JLimbs, _ a: JCLimbs, _ an: Int, _ bits: Int, lost: inout Bool) -> Int {
    let words = bits >> 5
    lost = false
    if words >= an { lost = an != 0; return 0 }
    let sh = UInt32(bits & 31)
    var i = 0
    while i < words { if a[i] != 0 { lost = true; break }; i += 1 }
    let n = an - words
    if sh == 0 {
        jbmCopy(r, a + words, n)
    } else {
        if a[words] & ((UInt32(1) << sh) - 1) != 0 { lost = true }
        var k = 0
        while k < n {
            var v = a[k + words] >> sh
            if k + words + 1 < an { v |= a[k + words + 1] << (32 - sh) }
            r[k] = v
            k += 1
        }
    }
    return jbmNorm(r, n)
}

// MARK: Division

/// q = a / d (single limb), returns remainder. q may alias a. q has an limbs (not normalised on return).
nonisolated func jbmDivSmall(_ q: JLimbs, _ a: JCLimbs, _ an: Int, _ d: UInt32) -> UInt32 {
    var rem: UInt64 = 0
    let dd = UInt64(d)
    var i = an - 1
    while i >= 0 {
        let cur = (rem << 32) | UInt64(a[i])
        let qq = cur / dd
        q[i] = UInt32(truncatingIfNeeded: qq)
        rem = cur &- qq &* dd
        i -= 1
    }
    return UInt32(truncatingIfNeeded: rem)
}

/// Knuth algorithm D. a (an limbs) / b (bn >= 2 limbs, normalised), an >= bn. q: an-bn+1 limbs, r: bn limbs.
/// Neither q nor r may alias a or b. Inputs normalised; q, r are written in full (not normalised).
nonisolated func jbmDivKnuth(_ q: JLimbs, _ r: JLimbs, _ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) {
    let shift = UInt32(b[bn - 1].leadingZeroBitCount)
    let un = jbmAlloc(an + 1), vn = jbmAlloc(bn)
    if shift == 0 {
        jbmCopy(vn, b, bn); jbmCopy(un, a, an); un[an] = 0
    } else {
        var carry: UInt32 = 0
        for i in 0..<bn { let x = b[i]; vn[i] = (x << shift) | carry; carry = x >> (32 - shift) }
        carry = 0
        for i in 0..<an { let x = a[i]; un[i] = (x << shift) | carry; carry = x >> (32 - shift) }
        un[an] = carry
    }
    let vHigh = UInt64(vn[bn - 1]), vNext = UInt64(vn[bn - 2])
    var j = an - bn
    while j >= 0 {
        let num = (UInt64(un[j + bn]) << 32) | UInt64(un[j + bn - 1])
        var qhat = num / vHigh
        var rhat = num &- qhat &* vHigh
        if qhat > 0xFFFF_FFFF { qhat = 0xFFFF_FFFF; rhat = num &- qhat &* vHigh }
        while rhat <= 0xFFFF_FFFF && qhat &* vNext > ((rhat << 32) | UInt64(un[j + bn - 2])) {
            qhat -= 1; rhat &+= vHigh
        }
        // multiply and subtract
        var borrow: UInt64 = 0
        var carry: UInt64 = 0
        let u = un + j
        var i = 0
        while i < bn {
            let p = qhat &* UInt64(vn[i]) &+ carry
            carry = p >> 32
            let t = UInt64(u[i]) &- (p & 0xFFFF_FFFF) &- borrow
            u[i] = UInt32(truncatingIfNeeded: t); borrow = (t >> 32) & 1
            i += 1
        }
        let t = UInt64(u[bn]) &- carry &- borrow
        u[bn] = UInt32(truncatingIfNeeded: t)
        if (t >> 32) & 1 != 0 {
            qhat -= 1
            var c: UInt64 = 0
            i = 0
            while i < bn {
                let s = UInt64(u[i]) &+ UInt64(vn[i]) &+ c
                u[i] = UInt32(truncatingIfNeeded: s); c = s >> 32
                i += 1
            }
            u[bn] = UInt32(truncatingIfNeeded: UInt64(u[bn]) &+ c)
        }
        q[j] = UInt32(truncatingIfNeeded: qhat)
        j -= 1
    }
    // remainder = un[0..bn) >> shift
    if shift == 0 { jbmCopy(r, un, bn) } else {
        for i in 0..<bn {
            r[i] = (un[i] >> shift) | (i + 1 < bn + 1 ? (un[i + 1] << (32 - shift)) : 0)
        }
    }
    free(un); free(vn)
}

// Burnikel-Ziegler. All blocks are unnormalised fixed-length limb runs.

/// Divides a[0..2n) by b[0..n) (top bit of b set, a[n..2n) < b), writing q[0..n), r[0..n).
nonisolated func jbmBZ2n1n(_ q: JLimbs, _ r: JLimbs, _ a: JCLimbs, _ b: JCLimbs, _ n: Int) {
    if n & 1 == 1 || n < jbmBZThreshold {
        // Base case: Knuth D (b normalised, so no shift).
        // qq zeroed: Knuth writes only an-n+1 quotient limbs and the copy below takes n (uninitialized limbs
        // were a wrong quotient whenever a's top limbs are zero; found with MallocScribble / ASan)
        let qq = jbmAllocZero(n + 1), rr = jbmAlloc(n)
        let an = jbmNorm(a, 2 * n)
        if an < n || (an == n && jbmCmp(a, an, b, n) < 0) {
            jbmCopy(r, a, n); jbmZero(q, n); free(qq); free(rr); return
        }
        jbmDivKnuth(qq, rr, a, an, b, n)
        jbmCopy(q, qq, n)
        jbmCopy(r, rr, n)
        free(qq); free(rr)
        return
    }
    let h = n / 2
    // [a0 a1 a2 a3]; first divide the top three blocks.
    let r1 = jbmAlloc(2 * h)
    jbmBZ3n2n(q + h, r1, a + h, b, h)
    // then [a0, r1] (3 blocks, a0 lowest)
    let low = jbmAlloc(3 * h)
    jbmCopy(low, a, h); jbmCopy(low + h, r1, 2 * h)
    jbmBZ3n2n(q, r, low, b, h)
    free(r1); free(low)
}

/// Divides a[0..3h) by b[0..2h) (top bit set; a's top 2h limbs < b), q[0..h), r[0..2h).
nonisolated func jbmBZ3n2n(_ q: JLimbs, _ r: JLimbs, _ a: JCLimbs, _ b: JCLimbs, _ h: Int) {
    let b0 = b, b1 = b + h
    let a2 = a + 2 * h, a1 = a + h, a0 = a
    // Remainder buffer: [a0 | rr (h+1 limbs)] = 2h+2 limbs.
    let rb = jbmAllocZero(2 * h + 2)
    jbmCopy(rb, a0, h)
    if jbmCmpN(a2, b1, h) < 0 {
        let rr = jbmAlloc(h)
        jbmBZ2n1n(q, rr, a1, b1, h)
        jbmCopy(rb + h, rr, h)
        free(rr)
    } else {
        // quotient = x^h - 1 ; rr = [a1 a2] - q*b1 = a1 + b1 (when a2 == b1)
        for i in 0..<h { q[i] = 0xFFFF_FFFF }
        jbmCopy(rb + h, a1, h)
        let c = jbmAddIn(rb + h, h + 1, b1, h)
        _ = c
    }
    // rb -= q * b0
    let d = jbmAlloc(2 * h)
    let qn = jbmNorm(q, h), b0n = jbmNorm(b0, h)
    jbmZero(d, 2 * h)
    if qn > 0 && b0n > 0 {
        if qn >= b0n { jbmMulRec(d, q, qn, b0, b0n) } else { jbmMulRec(d, b0, b0n, q, qn) }
    }
    var borrow = jbmSubIn(rb, 2 * h + 2, d, 2 * h)
    while borrow != 0 {
        // q -= 1 ; rb += b
        var i = 0
        while i < h { q[i] = q[i] &- 1; if q[i] != 0xFFFF_FFFF { break }; i += 1 }
        let c = jbmAddIn(rb, 2 * h + 2, b, 2 * h)
        if c != 0 { borrow = 0 }
    }
    jbmCopy(r, rb, 2 * h)
    free(rb); free(d)
}

/// General division. a (an), b (bn >= 1), both normalised, b != 0.
/// q: an-bn+1 limbs (when an >= bn), r: bn limbs; no aliasing. Returns (qn, rn) normalised.
nonisolated func jbmDivMod(_ q: JLimbs, _ r: JLimbs, _ a: JCLimbs, _ an: Int, _ b: JCLimbs, _ bn: Int) -> (Int, Int) {
    if an < bn || (an == bn && jbmCmp(a, an, b, bn) < 0) {
        jbmCopy(r, a, an); return (0, an)
    }
    if bn == 1 {
        let rem = jbmDivSmall(q, a, an, b[0])
        r[0] = rem
        return (jbmNorm(q, an), rem == 0 ? 0 : 1)
    }
    let qlen = an - bn + 1
    if bn < jbmBZThreshold || qlen < jbmBZThreshold {
        jbmDivKnuth(q, r, a, an, b, bn)
        return (jbmNorm(q, qlen), jbmNorm(r, bn))
    }
    // Block size n = m * 2^k >= bn with m < threshold.
    var m = bn, k = 0
    while m >= jbmBZThreshold { m = (m + 1) / 2; k += 1 }
    let n = m << k
    let pad = n - bn                                        // limbs of left padding for b
    let s = Int(b[bn - 1].leadingZeroBitCount)             // bit shift to normalise the top block
    let bb = jbmAllocZero(n + 1)
    _ = jbmShl(bb + pad, b, bn, s)                         // (fits: top limb has s leading zeros)
    // a shifted by the same amount
    let totalA = an + pad + 1
    var t = (totalA + n - 1) / n
    var aa = jbmAllocZero((t + 1) * n)
    _ = jbmShl(aa + pad, a, an, s)
    // top block must be < bb; else add a zero block
    if jbmCmpN(aa + (t - 1) * n, bb, n) >= 0 { t += 1 }
    _ = aa; aa = aa + 0
    let qb = jbmAllocZero(t * n)
    var rem = jbmAlloc(n)
    jbmCopy(rem, aa + (t - 1) * n, n)
    let twoN = jbmAlloc(2 * n)
    let rem2 = jbmAlloc(n)
    var i = t - 2
    while i >= 0 {
        jbmCopy(twoN, aa + i * n, n)
        jbmCopy(twoN + n, rem, n)
        jbmBZ2n1n(qb + i * n, rem2, twoN, bb, n)
        jbmCopy(rem, rem2, n)
        i -= 1
    }
    // quotient = qb[0..(t-1)*n)
    let ql = jbmNorm(qb, (t - 1) * n)
    jbmCopy(q, qb, min(ql, qlen))
    if ql < qlen { jbmZero(q + ql, qlen - ql) }
    // remainder = rem >> (pad*32 + s)
    var lost = false
    let rn = jbmShr(r, rem, jbmNorm(rem, n), pad * 32 + s, lost: &lost)
    free(bb); free(aa); free(qb); free(rem); free(twoN); free(rem2)
    return (min(ql, qlen), rn)
}
