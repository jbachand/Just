// MathSum.swift — BLT-22: exact summation for Math.sumPrecise (TC39 proposal; JSC ships it).
// An exact fixed-point accumulator: every finite double is m * 2^(e - 1074) with m < 2^53, so the sum of any number
// of them is an integer N in units of 2^-1074, held in 72 base-2^32 limbs (2304 bits: 2131 for the value range plus
// carry headroom). Limbs are Int64 and carries are propagated lazily (every 2^24 additions), so an add is three
// limb additions. The result is N correctly rounded to binary64 (half-even, overflow -> infinity), which is what
// the spec asks for: the exact mathematical sum rounded once.

import Foundation

nonisolated struct JustExactSum {
    static let limbCount = 72
    private var limbs: UnsafeMutablePointer<Int64>
    private var pending = 0                       // adds since the last carry propagation
    /// Specials and the sign of zero.
    private(set) var sawNaN = false, sawPosInf = false, sawNegInf = false
    private var allNegZero = true                 // every input so far was -0 (true for the empty sum)

    init() {
        limbs = .allocate(capacity: JustExactSum.limbCount)
        limbs.initialize(repeating: 0, count: JustExactSum.limbCount)
    }
    /// Must be called exactly once.
    func destroy() { limbs.deallocate() }

    mutating func add(_ d: Double) {
        let bits = d.bitPattern
        let ef = Int((bits >> 52) & 0x7FF)
        let frac = bits & 0x000F_FFFF_FFFF_FFFF
        if ef == 0x7FF {
            if frac != 0 { sawNaN = true } else if bits >> 63 != 0 { sawNegInf = true } else { sawPosInf = true }
            return
        }
        if d == 0 { if bits >> 63 == 0 { allNegZero = false }; return }
        allNegZero = false
        let m: UInt64 = ef == 0 ? frac : frac | (1 << 52)
        let off = ef == 0 ? 0 : ef - 1                        // bit offset in units of 2^-1074
        let li = off >> 5, sh = UInt64(off & 31)
        let low = (m & (0xFFFF_FFFF >> sh)) << sh             // bits that stay in limb li
        let rest = m >> (32 - sh)                             // sh == 0: m >> 32
        let p0 = Int64(low), p1 = Int64(rest & 0xFFFF_FFFF), p2 = Int64(rest >> 32)
        if bits >> 63 == 0 {
            limbs[li] += p0; limbs[li + 1] += p1; limbs[li + 2] += p2
        } else {
            limbs[li] -= p0; limbs[li + 1] -= p1; limbs[li + 2] -= p2
        }
        pending += 1
        if pending >= 1 << 24 { normalize() }
    }

    /// Carry propagation: limbs 0..<71 end in [0, 2^32); the top limb keeps the sign.
    private mutating func normalize() {
        var carry: Int64 = 0
        for i in 0..<(JustExactSum.limbCount - 1) {
            let v = limbs[i] + carry
            limbs[i] = v & 0xFFFF_FFFF
            carry = v >> 32
        }
        limbs[JustExactSum.limbCount - 1] += carry
        pending = 0
    }

    /// The correctly rounded sum.
    mutating func result() -> Double {
        if sawNaN || (sawPosInf && sawNegInf) { return .nan }
        if sawPosInf { return .infinity }
        if sawNegInf { return -.infinity }
        normalize()
        let top = JustExactSum.limbCount - 1
        let negative = limbs[top] < 0
        if negative {                                          // negate the two's complement number
            for i in 0...top { limbs[i] = -limbs[i] }
            normalize()
        }
        var hi = top
        while hi >= 0 && limbs[hi] == 0 { hi -= 1 }
        if hi < 0 { return allNegZero ? -0.0 : 0.0 }
        let t = hi * 32 + (63 - (UInt64(limbs[hi]).leadingZeroBitCount))   // index of the highest set bit
        let len = t + 1
        var bits: UInt64
        if len <= 53 {
            bits = extract(from: 0, count: len)               // N itself is the encoding (subnormal and e = 1)
        } else {
            var shift = len - 53
            var mant = extract(from: shift, count: 53)
            let roundBit = bit(shift - 1)
            if roundBit && (mant & 1 != 0 || anyBitBelow(shift - 1)) {
                mant += 1
                if mant == 1 << 53 { mant >>= 1; shift += 1 }
            }
            let ef = shift + 1
            if ef >= 0x7FF { bits = 0x7FF << 52 } else { bits = (UInt64(ef) << 52) | (mant & ((1 << 52) - 1)) }
        }
        if negative { bits |= 1 << 63 }
        return Double(bitPattern: bits)
    }

    private func bit(_ i: Int) -> Bool { (UInt64(limbs[i >> 5]) >> UInt64(i & 31)) & 1 != 0 }
    private func anyBitBelow(_ n: Int) -> Bool {            // any set bit with index < n
        let full = n >> 5
        for i in 0..<full where limbs[i] != 0 { return true }
        let r = n & 31
        return r != 0 && UInt64(limbs[full]) & ((1 << UInt64(r)) - 1) != 0
    }
    private func extract(from: Int, count: Int) -> UInt64 {   // count <= 64
        var r: UInt64 = 0
        var i = 0
        while i < count {
            let p = from + i
            let take = min(count - i, 32 - (p & 31))
            let chunk = (UInt64(limbs[p >> 5]) >> UInt64(p & 31)) & ((1 << UInt64(take)) - 1)
            r |= chunk << UInt64(i)
            i += take
        }
        return r
    }
}
