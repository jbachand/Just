// MathCore.swift — BLT-22: the pure numeric kernels behind Math (no heap, no allocation on the hot ones).
// Everything here is a function of Doubles, verified against JavaScriptCore (Tests/JustTests/MathTests.swift):
//   * pow  = JSC's: non-negative int32 exponent -> square-and-multiply (NOT libm: 10 ** 308 differs in the last
//            bits), everything else libm; NaN exponent and |x| == 1 with an infinite exponent -> NaN.
//   * round, hypot (scaled, Kahan-compensated), f16round (exact, half-even), clz32/imul via the Int32 helpers.
//   * the PRNG: xorshift128+ (JSC's WeakRandom), per realm in `JustRealm.random`.

import Foundation

nonisolated enum JustMathCore {
    // MARK: pow

    @inline(__always) static func pow(_ x: Double, _ y: Double) -> Double {
        if let yi = Int32(exactly: y), yi >= 0 {
            // Matches JSC bit for bit (positive int exponent); y = -0 lands here too and gives 1.
            var b = x, n = UInt32(yi), r = 1.0
            while n != 0 { if n & 1 != 0 { r *= b }; b *= b; n >>= 1 }
            return r
        }
        return powSlow(x, y)
    }
    @inline(never) static func powSlow(_ x: Double, _ y: Double) -> Double {
        if y.isNaN { return .nan }
        if y == -0.5 && x > 0 && x.isFinite { return 1 / x.squareRoot() }      // JSC's special case (differs from libm)
        if y.isInfinite && (x == 1 || x == -1) { return .nan }
        return Foundation.pow(x, y)
    }

    // MARK: round / sign

    /// Math.round: floor(x + 0.5) without the double-rounding of the addition; -0 for x in [-0.5, -0].
    @inline(__always) static func round(_ x: Double) -> Double {
        let c = x.rounded(.up)
        return c - 0.5 > x ? c - 1 : c
    }

    // MARK: hypot

    /// JSC's algorithm as documented in its source: infinity wins over NaN, scale by the maximum, Kahan sum of squares.
    /// Not bit-exact with the system jsc on ~10 % of random 3+ argument inputs (last digit; see FOLLOWUPS in BLT-22).
    static func hypot(_ vals: UnsafeBufferPointer<Double>) -> Double {
        var mx = 0.0, sawNaN = false
        for v in vals {
            let a = Swift.abs(v)
            if a.isNaN { sawNaN = true } else if a > mx { mx = a }
        }
        if mx.isInfinite { return .infinity }
        if sawNaN { return .nan }
        if mx == 0 { return 0 }
        // Two arguments: the system jsc answers libm's hypot bit for bit (3004 / 3004 random pairs; TEST-14 fuzz).
        if vals.count == 2 { return Foundation.hypot(vals[0], vals[1]) }
        var sum = 0.0, comp = 0.0
        for v in vals {
            let s = Swift.abs(v) / mx
            let summand = s * s - comp
            let t = sum + summand
            comp = (t - sum) - summand
            sum = t
        }
        return sum.squareRoot() * mx
    }

    // MARK: f16round

    /// The nearest binary16 value (half-even), as a Double. Exact: scaling by powers of two never rounds.
    static func f16round(_ x: Double) -> Double {
        if x.isNaN || x.isInfinite || x == 0 { return x }
        let a = Swift.abs(x)
        let q: Double = a >= 0x1p-14 ? Double(sign: .plus, exponent: Int(a.exponent) - 10, significand: 1) : 0x1p-24
        var r = (a / q).rounded(.toNearestOrEven) * q
        if r > 65504 { r = .infinity }
        return x < 0 ? -r : r
    }

    // MARK: int helpers

    @inline(__always) static func clz32(_ u: UInt32) -> Int32 { Int32(u.leadingZeroBitCount) }
    @inline(__always) static func imul(_ a: Int32, _ b: Int32) -> Int32 { a &* b }

    // MARK: PRNG (xorshift128+, JSC WeakRandom)

    /// The realm's untouched initial state (Init.swift); a first `random()` then seeds from the system.
    static let initialState: (UInt64, UInt64) = (0x9E37_79B9_7F4A_7C15, 0xBF58_476D_1CE4_E5B9)

    /// Sets the state (an embedder wanting reproducible runs); an all-zero state is invalid and is repaired.
    static func seed(_ s: UnsafeMutablePointer<(UInt64, UInt64)>, _ a: UInt64, _ b: UInt64) {
        s.pointee = (a | b) == 0 ? (1, 0) : (a, b)
        if s.pointee == initialState { s.pointee.0 ^= 1 }       // never confuse an explicit seed with "unseeded"
    }

    /// The next value in [0, 1). The first call on a realm still in its initial state seeds it from the system.
    @inline(__always) static func random(_ s: UnsafeMutablePointer<(UInt64, UInt64)>) -> Double {
        if s.pointee == initialState { seedFromSystem(s) }
        var x = s.pointee.0
        let y = s.pointee.1
        s.pointee.0 = y
        x ^= x << 23
        x ^= x >> 17
        x ^= y ^ (y >> 26)
        s.pointee.1 = x
        return Double((x &+ y) & ((1 << 53) - 1)) * 0x1p-53
    }
    @inline(never) static func seedFromSystem(_ s: UnsafeMutablePointer<(UInt64, UInt64)>) {
        var g = SystemRandomNumberGenerator()
        seed(s, g.next(), g.next())
    }
}
