// Dtoa.swift — Number <-> string for the Just engine (MISC-06).
//
//   shortest round-trip digits   Burger–Dybvig free-format on an exact bignum (round-to-even boundaries,
//                                closest-digit with tie-to-even), plus an exact integer fast path.
//   toFixed/toPrecision/toExp.   exact decimal expansion of the double, then ES "pick the larger n" (round half up
//                                on the exact value) at the requested position.
//   Number::toString(radix)      JSC's algorithm: exact integer part, fraction written until it is within half the
//                                gap to the neighbouring doubles (exact fixed-point arithmetic), round half to even.
//   strtod / StringToNumber      Clinger fast path, otherwise an exact bignum quotient with correct rounding to
//                                nearest-even (subnormals, overflow, 800-digit truncation with sticky bit).
//
// Pure functions over raw buffers; no engine types. `JustDtoa.numberToString(_:)` is a drop-in for
// `justNumberToString` (Runtime/JustAtoms.swift); the buffer form `numberToString(_:into:)` allocates nothing.

import Foundation

// MARK: - Fixed-capacity bignum over caller-provided storage

/// Little-endian base-2^32 natural number living in caller-provided words (no allocation, no ARC).
nonisolated struct JustBig {
    var w: UnsafeMutablePointer<UInt32>
    var n: Int = 0                       // used words; no leading zero word; 0 means zero

    init(_ p: UnsafeMutablePointer<UInt32>) { w = p }

    var isZero: Bool { n == 0 }

    mutating func set(_ v: UInt64) {
        w[0] = UInt32(truncatingIfNeeded: v); w[1] = UInt32(truncatingIfNeeded: v >> 32)
        n = 2; trim()
    }
    mutating func setPow2(_ k: Int) {
        let wi = k >> 5
        for i in 0..<wi { w[i] = 0 }
        w[wi] = UInt32(1) << UInt32(k & 31)
        n = wi + 1
    }
    mutating func trim() { while n > 0 && w[n - 1] == 0 { n -= 1 } }
    mutating func copy(_ o: JustBig) {
        for i in 0..<o.n { w[i] = o.w[i] }
        n = o.n
    }
    mutating func mulSmall(_ m: UInt32) {
        if n == 0 { return }
        var carry: UInt64 = 0
        let mm = UInt64(m)
        for i in 0..<n {
            let v = UInt64(w[i]) &* mm &+ carry
            w[i] = UInt32(truncatingIfNeeded: v); carry = v >> 32
        }
        if carry != 0 { w[n] = UInt32(truncatingIfNeeded: carry); n += 1 }
    }
    mutating func addSmall(_ a: UInt32) {
        if n == 0 { if a != 0 { w[0] = a; n = 1 }; return }
        var carry = UInt64(a)
        var i = 0
        while carry != 0 && i < n {
            let v = UInt64(w[i]) &+ carry
            w[i] = UInt32(truncatingIfNeeded: v); carry = v >> 32; i += 1
        }
        if carry != 0 { w[n] = UInt32(truncatingIfNeeded: carry); n += 1 }
    }
    /// Divides in place, returns the remainder.
    mutating func divSmall(_ d: UInt32) -> UInt32 {
        var rem: UInt64 = 0
        var i = n - 1
        while i >= 0 {
            let cur = (rem << 32) | UInt64(w[i])
            w[i] = UInt32(truncatingIfNeeded: cur / UInt64(d)); rem = cur % UInt64(d)
            i -= 1
        }
        trim()
        return UInt32(truncatingIfNeeded: rem)
    }
    mutating func mulPow10(_ k: Int) {
        var k = k
        while k >= 9 { mulSmall(1_000_000_000); k -= 9 }
        if k > 0 { mulSmall(JustDtoa.pow10u32[k]) }
    }
    mutating func shl(_ bits: Int) {
        if n == 0 || bits == 0 { return }
        let words = bits >> 5, off = UInt32(bits & 31)
        let newN = n + words + 1
        var i = newN - 1
        while i >= 0 {
            let j = i - words
            var v: UInt32 = 0
            if j >= 0 && j < n { v = off == 0 ? w[j] : w[j] << off }
            if off != 0 && j - 1 >= 0 && j - 1 < n { v |= w[j - 1] >> (32 - off) }
            w[i] = v
            i -= 1
        }
        n = newN; trim()
    }
    var bitLength: Int {
        if n == 0 { return 0 }
        return n * 32 - w[n - 1].leadingZeroBitCount
    }
    func bit(_ i: Int) -> UInt32 {
        let wi = i >> 5
        if wi >= n { return 0 }
        return (w[wi] >> UInt32(i & 31)) & 1
    }
    func word(_ i: Int) -> UInt64 { i < n ? UInt64(w[i]) : 0 }
    mutating func add(_ o: JustBig) {
        let m = max(n, o.n)
        var carry: UInt64 = 0
        for i in 0..<m {
            let v = word(i) &+ o.word(i) &+ carry
            w[i] = UInt32(truncatingIfNeeded: v); carry = v >> 32
        }
        n = m
        if carry != 0 { w[n] = UInt32(truncatingIfNeeded: carry); n += 1 }
    }
    /// self -= o, requires self >= o.
    mutating func sub(_ o: JustBig) {
        var borrow: Int64 = 0
        for i in 0..<n {
            var v = Int64(w[i]) - Int64(o.word(i)) - borrow
            if v < 0 { v += 1 << 32; borrow = 1 } else { borrow = 0 }
            w[i] = UInt32(truncatingIfNeeded: v)
        }
        trim()
    }
    static func compare(_ a: JustBig, _ b: JustBig) -> Int {
        if a.n != b.n { return a.n < b.n ? -1 : 1 }
        var i = a.n - 1
        while i >= 0 {
            if a.w[i] != b.w[i] { return a.w[i] < b.w[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }
}

// MARK: - API

nonisolated enum JustDtoa {
    static let pow10u32: [UInt32] = [1, 10, 100, 1000, 10000, 100_000, 1_000_000, 10_000_000, 100_000_000, 1_000_000_000]
    static let pow10d: [Double] = [1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
                                   1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22]
    static let digits2: [UInt8] = [48,48,48,49,48,50,48,51,48,52,48,53,48,54,48,55,48,56,48,57,49,48,49,49,49,50,49,51,49,52,49,53,49,54,49,55,49,56,49,57,50,48,50,49,50,50,50,51,50,52,50,53,50,54,50,55,50,56,50,57,51,48,51,49,51,50,51,51,51,52,51,53,51,54,51,55,51,56,51,57,52,48,52,49,52,50,52,51,52,52,52,53,52,54,52,55,52,56,52,57,53,48,53,49,53,50,53,51,53,52,53,53,53,54,53,55,53,56,53,57,54,48,54,49,54,50,54,51,54,52,54,53,54,54,54,55,54,56,54,57,55,48,55,49,55,50,55,51,55,52,55,53,55,54,55,55,55,56,55,57,56,48,56,49,56,50,56,51,56,52,56,53,56,54,56,55,56,56,56,57,57,48,57,49,57,50,57,51,57,52,57,53,57,54,57,55,57,56,57,57]
    static let pow10u64: [UInt64] = [1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000,
        10000000000, 100000000000, 1000000000000, 10000000000000, 100000000000000, 1000000000000000,
        10000000000000000, 100000000000000000, 1000000000000000000, 10000000000000000000]

    /// Exactly eight digits of v (< 10^8), zero padded.
    @inline(__always)
    static func put8(_ v: UInt32, _ d: UnsafeMutablePointer<UInt8>) {
        let a = v / 10000, b = v % 10000
        let a1 = Int(a / 100), a2 = Int(a % 100), b1 = Int(b / 100), b2 = Int(b % 100)
        d[0] = digits2[2 * a1]; d[1] = digits2[2 * a1 + 1]; d[2] = digits2[2 * a2]; d[3] = digits2[2 * a2 + 1]
        d[4] = digits2[2 * b1]; d[5] = digits2[2 * b1 + 1]; d[6] = digits2[2 * b2]; d[7] = digits2[2 * b2 + 1]
    }
    /// The `len` digits of v (v < 10^8, v >= 10^(len-1)), no padding.
    @inline(__always)
    static func putVar(_ v: UInt32, _ len: Int, _ d: UnsafeMutablePointer<UInt8>) {
        var x = v, i = len
        while x >= 100 {
            let r = Int(x % 100); x /= 100; i -= 2
            d[i] = digits2[2 * r]; d[i + 1] = digits2[2 * r + 1]
        }
        if x >= 10 { d[0] = digits2[2 * Int(x)]; d[1] = digits2[2 * Int(x) + 1] } else { d[0] = 0x30 &+ UInt8(truncatingIfNeeded: x) }
    }

    /// Writes the decimal digits of u (u > 0) to out[0..<len]; returns len.
    @inline(__always)
    static func writeDigits(_ u: UInt64, _ out: UnsafeMutablePointer<UInt8>) -> Int {
        let t = ((64 - u.leadingZeroBitCount) * 1233) >> 12
        let len = t + (u >= pow10u64[t] ? 1 : 0)
        if len <= 8 { putVar(UInt32(truncatingIfNeeded: u), len, out); return len }
        put8(UInt32(truncatingIfNeeded: u % 100_000_000), out + (len - 8))
        let lead = u / 100_000_000
        if len <= 16 { putVar(UInt32(truncatingIfNeeded: lead), len - 8, out); return len }
        put8(UInt32(truncatingIfNeeded: lead % 100_000_000), out + (len - 16))
        putVar(UInt32(truncatingIfNeeded: lead / 100_000_000), len - 16, out)
        return len
    }

    static let capacityWords = 80        // shortest()/exact expansion
    static let strtodWords = 170         // strtod needs 10^1130 plus slack

    // MARK: Shortest round-trip digits

    /// Shortest digits that round-trip, closest to `v` among the shortest, ties to even.
    /// `v` must be finite and > 0. Writes ASCII digits (no leading/trailing zero except a lone "0" never occurs)
    /// into `out` (capacity >= 24) and returns (count, n) with v = 0.d1d2...dk × 10^n (ES Number::toString's k, n).
    static func shortest(_ v: Double, _ out: UnsafeMutablePointer<UInt8>) -> (count: Int, n: Int) {
        // Integers below 2^53 are their own shortest digits.
        if v < 9007199254740992.0 && v == v.rounded(.towardZero) {
            let len = writeDigits(UInt64(v), out)
            var count = len
            while count > 1 && out[count - 1] == 0x30 { count -= 1 }
            return (count, len)
        }
        // Short decimals (N / 10^5 with N < 2^50, so any j <= 5): one multiply, round, divide and compare. Clinger's
        // exactness makes N a round-tripping digit string, and the shortest is N without its trailing zeros (a
        // shorter form N' / 10^j' would give N = N' x 10^(5-j')).
        let sc = v * 100000.0
        if sc < 1.1e15 && sc >= 0.5 {
            let r = sc.rounded()
            if r / 100000.0 == v {
                let len = writeDigits(UInt64(r), out)
                var count = len
                while count > 1 && out[count - 1] == 0x30 { count -= 1 }
                return (count, len - 5)
            }
        }
        return schubfach(v.bitPattern, out)
    }

    /// Reference implementation of `shortest` (Burger–Dybvig on an exact bignum). Slow; kept as the oracle the
    /// tests cross-check Schubfach against.
    static func shortestBignum(_ v: Double, _ out: UnsafeMutablePointer<UInt8>) -> (count: Int, n: Int) {
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: capacityWords * 5) { buf in
            let base = buf.baseAddress!
            var r = JustBig(base), s = JustBig(base + capacityWords)
            var mp = JustBig(base + 2 * capacityWords), mm = JustBig(base + 3 * capacityWords)
            var t = JustBig(base + 4 * capacityWords)

            let bits = v.bitPattern
            let be = Int((bits >> 52) & 0x7FF)
            var f = bits & 0xF_FFFF_FFFF_FFFF
            let e: Int
            if be == 0 { e = -1074 } else { f |= 1 << 52; e = be - 1075 }
            let isEven = (f & 1) == 0
            let lowerClose = f == (1 << 52) && be > 1

            if e >= 0 {
                r.set(f)
                if !lowerClose {
                    r.shl(e + 1); s.set(2); mp.setPow2(e); mm.setPow2(e)
                } else {
                    r.shl(e + 2); s.set(4); mp.setPow2(e + 1); mm.setPow2(e)
                }
            } else {
                r.set(f)
                if !lowerClose {
                    r.shl(1); s.setPow2(1 - e); mp.set(1); mm.set(1)
                } else {
                    r.shl(2); s.setPow2(2 - e); mp.set(2); mm.set(1)
                }
            }
            // k = ceil(log10(v)) estimate (never too large); fix up below.
            let bl = (64 - f.leadingZeroBitCount) + e
            var k = Int((Double(bl - 1) * 0.30102999566398114 - 1e-10).rounded(.up))
            if k >= 0 { s.mulPow10(k) } else { r.mulPow10(-k); mp.mulPow10(-k); mm.mulPow10(-k) }
            while true {
                t.copy(r); t.add(mp)
                let c = JustBig.compare(t, s)
                if isEven ? c >= 0 : c > 0 { s.mulSmall(10); k += 1 } else { break }
            }
            var count = 0
            while true {
                r.mulSmall(10); mp.mulSmall(10); mm.mulSmall(10)
                var d: UInt8 = 0
                while JustBig.compare(r, s) >= 0 { r.sub(s); d += 1 }
                let cLow = JustBig.compare(r, mm)
                let tc1 = isEven ? cLow <= 0 : cLow < 0
                t.copy(r); t.add(mp)
                let cHigh = JustBig.compare(t, s)
                let tc2 = isEven ? cHigh >= 0 : cHigh > 0
                if !tc1 && !tc2 { out[count] = 0x30 &+ d; count += 1; continue }
                var digit = d
                if tc1 && !tc2 { /* keep d */ }
                else if !tc1 && tc2 { digit = d + 1 }
                else {
                    t.copy(r); t.mulSmall(2)
                    let c = JustBig.compare(t, s)
                    if c > 0 || (c == 0 && (d & 1) == 1) { digit = d + 1 }
                }
                out[count] = 0x30 &+ digit; count += 1
                break
            }
            return (count, k)
        }
    }


    /// Schubfach (R. Giulietti, "The Schubfach way to render doubles"): shortest digits that round-trip, closest
    /// to v, ties to even; exact for every double, no bignum. v = bits as a finite positive double.
    /// Table: g = floor(10^-k * 2^(125 - floor(log2 10^-k))) + 1, derived from the 128-bit floor table.
    static func schubfach(_ bits: UInt64, _ out: UnsafeMutablePointer<UInt8>) -> (count: Int, n: Int) {
        let be = Int((bits >> 52) & 0x7FF)
        var c = bits & 0xF_FFFF_FFFF_FFFF
        let q: Int
        if be != 0 { c |= 1 << 52; q = be - 1075 } else { q = -1074 }
        let outb = c & 1
        let cb = c << 2, cbr = cb + 2
        let cbl: UInt64
        let k: Int
        if c != (1 << 52) || be <= 1 { cbl = cb - 2; k = (q * 78913) >> 18 }
        else { cbl = cb - 1; k = Int((Int64(q) * 661971961083 - 274743187321) >> 41) }
        let h = UInt64(q + (((-k) * 1741647) >> 19) + 2)
        let idx = ((-k) - justDtoaPow10Min) << 1
        let fh = justDtoaPow10Table[idx], fl = justDtoaPow10Table[idx + 1]
        // g = floor(10^-k * 2^(125 - floor(log2 10^-k))) + 1 (an overshoot of less than one unit of g)
        var gh = fh >> 2
        var gl = (fh << 62) | (fl >> 2)
        gl &+= 1
        if gl == 0 { gh &+= 1 }
        // round-to-odd of g * cp / 2^127. The sticky bit looks only at product bits 64...126: g overshoots the exact
        // power by under one unit, which moves the product by less than cp < 2^64, so an exactly integral
        // product (a boundary or tie that sits on the decimal grid) is still seen as exact.
        @inline(__always) func rop(_ cp: UInt64) -> UInt64 {
            let (a1, _) = gl.multipliedFullWidth(by: cp)
            let (b1, b0) = gh.multipliedFullWidth(by: cp)
            let (p1, carry) = a1.addingReportingOverflow(b0)
            let p2 = b1 &+ (carry ? 1 : 0)
            let v = (p2 << 1) | (p1 >> 63)
            return v | ((p1 & 0x7FFF_FFFF_FFFF_FFFF) != 0 ? 1 : 0)
        }
        let vb = rop(cb << h), vbl = rop(cbl << h), vbr = rop(cbr << h)
        let s = vb >> 2
        var digits: UInt64
        var decided = false
        digits = 0
        if s >= 10 {
            let sp10 = (s / 10) * 10, tp10 = sp10 + 10
            let upin = vbl + outb <= sp10 << 2
            let wpin = (tp10 << 2) + outb <= vbr
            if upin != wpin { digits = upin ? sp10 : tp10; decided = true }
        }
        if !decided {
            let t = s + 1
            let uin = vbl + outb <= s << 2
            let win = (t << 2) + outb <= vbr
            if uin != win { digits = uin ? s : t }
            else {
                let cmp = Int64(bitPattern: vb) - Int64(bitPattern: (s + t) << 1)
                digits = (cmp < 0 || (cmp == 0 && (s & 1) == 0)) ? s : t
            }
        }
        // digits x 10^k -> ASCII, trailing zeros stripped
        let len = writeDigits(digits, out)
        var count = len
        while count > 1 && out[count - 1] == 0x30 { count -= 1 }
        return (count, len + k)
    }

    // MARK: Number::toString(10)

    /// Writes ES Number::toString(10) of `d` (any double, incl. NaN/±Inf/-0) into `buf` (capacity >= 32);
    /// returns the byte count (ASCII).
    static func numberToString(_ d: Double, into buf: UnsafeMutablePointer<UInt8>) -> Int {
        if d.isNaN { buf[0] = 0x4E; buf[1] = 0x61; buf[2] = 0x4E; return 3 }
        if d == 0 { buf[0] = 0x30; return 1 }
        var o = 0
        if d < 0 { buf[0] = 0x2D; o = 1 }
        let a = d < 0 ? -d : d
        if a.isInfinite {
            for c in "Infinity".utf8 { buf[o] = c; o += 1 }
            return o
        }
        var digs: (UInt64, UInt64, UInt64) = (0, 0, 0)
        return withUnsafeMutableBytes(of: &digs) { raw -> Int in
            let ds = raw.bindMemory(to: UInt8.self).baseAddress!
            let (k, n) = shortest(a, ds)
            return o + layout(ds, k, n, buf + o)
        }
    }

    /// Copies `c` <= 17 digit bytes in whole 8-byte words (straight-line: a loop becomes a memmove call). Reads and
    /// writes up to the next multiple of 8: `src` is the 24-byte digit buffer, `dst` has room (callers' buffers are
    /// >= 32 bytes and a number's text is at most 25).
    @inline(__always) static func copy17(_ src: UnsafePointer<UInt8>, _ dst: UnsafeMutablePointer<UInt8>, _ c: Int) {
        let s = UnsafeRawPointer(src), d = UnsafeMutableRawPointer(dst)
        d.storeBytes(of: s.loadUnaligned(as: UInt64.self), as: UInt64.self)
        if c > 8 { d.storeBytes(of: s.loadUnaligned(fromByteOffset: 8, as: UInt64.self), toByteOffset: 8, as: UInt64.self) }
        if c > 16 { d.storeBytes(of: s.loadUnaligned(fromByteOffset: 16, as: UInt64.self), toByteOffset: 16, as: UInt64.self) }
    }

    /// ES layout of digits d1..dk with decimal exponent n (value = 0.d1..dk × 10^n), spec 6.1.6.1.20 step 5+.
    @inline(__always)
    static func layout(_ ds: UnsafePointer<UInt8>, _ k: Int, _ n: Int, _ out: UnsafeMutablePointer<UInt8>) -> Int {
        var o = 0
        if k <= n && n <= 21 {
            copy17(ds, out, k); o = k
            while o < n { out[o] = 0x30; o += 1 }
        } else if 0 < n && n <= 21 {
            copy17(ds, out, n)
            out[n] = 0x2E
            copy17(ds + n, out + n + 1, k - n)
            o = k + 1
        } else if -6 < n && n <= 0 {
            out[o] = 0x30; out[o + 1] = 0x2E; o += 2
            for _ in 0..<(-n) { out[o] = 0x30; o += 1 }
            for i in 0..<k { out[o] = ds[i]; o += 1 }
        } else {
            out[o] = ds[0]; o += 1
            if k > 1 {
                out[o] = 0x2E; o += 1
                for i in 1..<k { out[o] = ds[i]; o += 1 }
            }
            out[o] = 0x65; o += 1
            var e = n - 1
            out[o] = e >= 0 ? 0x2B : 0x2D; o += 1
            if e < 0 { e = -e }
            if e >= 100 { out[o] = UInt8(0x30 + e / 100); o += 1 }
            if e >= 10 { out[o] = UInt8(0x30 + (e / 10) % 10); o += 1 }
            out[o] = UInt8(0x30 + e % 10); o += 1
        }
        return o
    }

    /// Drop-in for `justNumberToString`.
    static func numberToString(_ d: Double) -> String {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { b in
            let n = numberToString(d, into: b.baseAddress!)
            return String(decoding: UnsafeBufferPointer(start: b.baseAddress!, count: n), as: UTF8.self)
        }
    }

    // MARK: Exact decimal expansion (toFixed / toPrecision / toExponential)

    /// Exact decimal digits (values 0...9) of a finite v > 0: integer part (no leading zeros, empty if < 1) and
    /// fraction (trailing zeros trimmed, empty if integral).
    static func exactDecimal(_ v: Double) -> (int: [UInt8], frac: [UInt8]) {
        let bits = v.bitPattern
        let be = Int((bits >> 52) & 0x7FF)
        var f = bits & 0xF_FFFF_FFFF_FFFF
        let e: Int
        if be == 0 { e = -1074 } else { f |= 1 << 52; e = be - 1075 }
        var intDigits: [UInt8] = []
        var fracDigits: [UInt8] = []
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: capacityWords) { buf in
            var N = JustBig(buf.baseAddress!)
            var fracN: UInt64 = 0
            var k = 0
            if e >= 0 {
                N.set(f); N.shl(e)
            } else {
                k = -e
                if k < 64 { N.set(f >> UInt64(k)); fracN = f & ((1 << UInt64(k)) - 1) }
                else { N.set(0); fracN = f }
            }
            // integer digits
            if !N.isZero {
                var rev: [UInt8] = []
                while !N.isZero {
                    var chunk = N.divSmall(1_000_000_000)
                    if N.isZero {
                        while chunk != 0 { rev.append(UInt8(chunk % 10)); chunk /= 10 }
                    } else {
                        for _ in 0..<9 { rev.append(UInt8(chunk % 10)); chunk /= 10 }
                    }
                }
                intDigits = rev.reversed()
            }
            if fracN != 0 {
                N.set(fracN)
                while !N.isZero {
                    N.mulSmall(5); k -= 1
                    let wi = k >> 5, off = UInt64(k & 31)
                    let lo = N.word(wi), hi = N.word(wi + 1)
                    let digit = UInt8(truncatingIfNeeded: (((hi << 32) | lo) >> off) & 0xF)
                    fracDigits.append(digit)
                    // clear bits >= k
                    if wi < N.n { N.w[wi] &= (UInt32(1) << UInt32(off)) &- 1; N.n = wi + 1; N.trim() }
                }
            }
        }
        while let l = fracDigits.last, l == 0 { fracDigits.removeLast() }
        return (intDigits, fracDigits)
    }

    /// Significant digits of v > 0 (no leading zero) and the position of the point: v = 0.S × 10^pointPos.
    static func exactSignificant(_ v: Double) -> (sig: [UInt8], pointPos: Int) {
        let (i, f) = exactDecimal(v)
        if !i.isEmpty { return (i + f, i.count) }
        var z = 0
        while z < f.count && f[z] == 0 { z += 1 }
        return (Array(f[z...]), -z)
    }

    /// Rounds S (digits) to `p` digits, half up. Returns the p digits and whether a carry added a digit
    /// (S became 10^p, represented as 1 followed by zeros of length p).
    static func roundDigits(_ s: [UInt8], _ p: Int) -> (digits: [UInt8], carried: Bool) {
        if s.count <= p { return (s + [UInt8](repeating: 0, count: p - s.count), false) }
        var d = Array(s[0..<p])
        if s[p] >= 5 {
            var i = p - 1
            while i >= 0 {
                if d[i] == 9 { d[i] = 0; i -= 1 } else { d[i] += 1; break }
            }
            if i < 0 { d = [1] + [UInt8](repeating: 0, count: p - 1); return (d, true) }
        }
        return (d, false)
    }

    @inline(__always) static func ascii(_ ds: [UInt8]) -> [UInt8] { ds.map { $0 &+ 0x30 } }

    /// Number.prototype.toFixed core. `fractionDigits` is ToIntegerOrInfinity of the argument. nil = RangeError
    /// (JSC text: "toFixed() argument must be between 0 and 100"). NaN/Infinity/|x|>=1e21 return Number::toString.
    /// toFixed for the common case, written into `buf` (>= 48 bytes): finite |x| < 1e21, 0 <= f <= 19, and the scaled
    /// result n = round-half-up(|x| x 10^f) below 2^64. Exact: |x| = m x 2^e, so n comes from the 128-bit product
    /// m x 10^f shifted right by -e, rounded up when the first dropped bit is set (remainder >= half; ties pick the
    /// larger n, ES 21.1.3.3 step 10.a). Returns the length, or nil to take the exact bignum path.
    static func toFixedFast(_ x: Double, _ f: Int, into buf: UnsafeMutablePointer<UInt8>) -> Int? {
        if f > 19 || !x.isFinite { return nil }
        var o = 0
        var v = x
        if v < 0 { buf[0] = 0x2D; o = 1; v = -v }
        if v >= 1e21 { return nil }
        var q: UInt64
        if v == 0 { q = 0 } else {
            let bits = v.bitPattern
            let be = Int((bits >> 52) & 0x7FF)
            var m = bits & 0xF_FFFF_FFFF_FFFF
            let e: Int
            if be == 0 { e = -1074 } else { m |= 1 << 52; e = be - 1075 }
            let (hi, lo) = m.multipliedFullWidth(by: pow10u64[f])
            if e >= 0 {
                if hi != 0 || e >= 64 || lo.leadingZeroBitCount < e { return nil }
                q = lo << UInt64(e)
            } else {
                let k = -e
                if k >= 128 { q = 0 }
                else if k > 64 {
                    q = hi >> UInt64(k - 64)
                    if (hi >> UInt64(k - 65)) & 1 != 0 { q &+= 1 }
                } else if k == 64 {
                    q = hi
                    if lo >> 63 != 0 { q &+= 1 }
                } else {
                    if hi >> UInt64(k) != 0 { return nil }
                    q = (hi << UInt64(64 - k)) | (lo >> UInt64(k))
                    if (lo >> UInt64(k - 1)) & 1 != 0 {
                        if q == UInt64.max { return nil }
                        q &+= 1
                    }
                }
            }
        }
        // q's digits, at least f + 1 of them, with '.' before the last f.
        var digs: (UInt64, UInt64, UInt64) = (0, 0, 0)
        let len = withUnsafeMutableBytes(of: &digs) { raw -> Int in
            let d = raw.bindMemory(to: UInt8.self).baseAddress!
            var n = q == 0 ? 0 : writeDigits(q, d)
            if n < f + 1 {
                let pad = f + 1 - n
                if n > 0 { memmove(d + pad, d, n) }
                memset(d, 0x30, pad); n = f + 1
            }
            let ilen = n - f
            (buf + o).update(from: d, count: ilen)
            if f > 0 { buf[o + ilen] = 0x2E; (buf + o + ilen + 1).update(from: d + ilen, count: f) }
            return n + (f > 0 ? 1 : 0)
        }
        return o + len
    }

    static func toFixed(_ x: Double, _ fractionDigits: Double) -> String? {
        if !(fractionDigits >= 0 && fractionDigits <= 100) { return nil }
        let f = Int(fractionDigits)
        if !x.isFinite || abs(x) >= 1e21 { return numberToString(x) }
        var out: [UInt8] = []
        var v = x
        if v < 0 { out.append(0x2D); v = -v }
        var intPart: [UInt8], fracPart: [UInt8]
        if v == 0 { intPart = [0]; fracPart = [UInt8](repeating: 0, count: f) }
        else {
            let (i, fr) = exactDecimal(v)
            var all = i + fr
            let cut = i.count + f
            if all.count > cut {
                let up = all[cut] >= 5
                all.removeSubrange(cut...)
                if up {
                    var j = cut - 1
                    while j >= 0 { if all[j] == 9 { all[j] = 0; j -= 1 } else { all[j] += 1; break } }
                    if j < 0 { all.insert(1, at: 0) }
                }
            } else if all.count < cut { all += [UInt8](repeating: 0, count: cut - all.count) }
            let ilen = all.count - f
            intPart = ilen > 0 ? Array(all[0..<ilen]) : [0]
            fracPart = Array(all[ilen...])
        }
        // "-0.00" is spec-correct for x < 0 that rounds to zero ((-0.0001).toFixed(2)).
        out += ascii(intPart)
        if f > 0 { out.append(0x2E); out += ascii(fracPart) }
        return String(decoding: out, as: UTF8.self)
    }

    /// Number.prototype.toExponential core. `fractionDigits` nil = undefined (as many digits as needed).
    /// Non-finite x returns Number::toString before the range check; nil = RangeError
    /// (JSC text: "toExponential() argument must be between 0 and 100").
    static func toExponential(_ x: Double, _ fractionDigits: Double?) -> String? {
        if !x.isFinite { return numberToString(x) }
        if let fd = fractionDigits, !(fd >= 0 && fd <= 100) { return nil }
        var out: [UInt8] = []
        var v = x
        if v < 0 { out.append(0x2D); v = -v }
        var digits: [UInt8]       // digit values
        var e: Int
        if v == 0 {
            digits = [UInt8](repeating: 0, count: (fractionDigits.map { Int($0) } ?? 0) + 1); e = 0
        } else if let fd = fractionDigits {
            let (sig, pp) = exactSignificant(v)
            let (d, carried) = roundDigits(sig, Int(fd) + 1)
            digits = d; e = pp - 1 + (carried ? 1 : 0)
        } else {
            var tmp: (UInt64, UInt64, UInt64) = (0, 0, 0)
            (digits, e) = withUnsafeMutableBytes(of: &tmp) { raw in
                let ds = raw.bindMemory(to: UInt8.self).baseAddress!
                let (k, n) = shortest(v, ds)
                return ((0..<k).map { ds[$0] &- 0x30 }, n - 1)
            }
        }
        out.append(digits[0] &+ 0x30)
        if digits.count > 1 { out.append(0x2E); out += ascii(Array(digits[1...])) }
        out.append(0x65); out.append(e >= 0 ? 0x2B : 0x2D)
        out += Array(String(abs(e)).utf8)
        return String(decoding: out, as: UTF8.self)
    }

    /// Number.prototype.toPrecision core (precision undefined is handled by the caller: ToString(x)).
    /// nil = RangeError (JSC text: "toPrecision() argument must be between 1 and 100").
    static func toPrecision(_ x: Double, _ precision: Double) -> String? {
        if !x.isFinite { return numberToString(x) }
        if !(precision >= 1 && precision <= 100) { return nil }
        let p = Int(precision)
        var out: [UInt8] = []
        var v = x
        if v < 0 { out.append(0x2D); v = -v }
        var digits: [UInt8]
        var e: Int
        if v == 0 { digits = [UInt8](repeating: 0, count: p); e = 0 }
        else {
            let (sig, pp) = exactSignificant(v)
            let (d, carried) = roundDigits(sig, p)
            digits = d; e = pp - 1 + (carried ? 1 : 0)
        }
        if e < -6 || e >= p {
            out.append(digits[0] &+ 0x30)
            if p > 1 { out.append(0x2E); out += ascii(Array(digits[1...])) }
            out.append(0x65); out.append(e >= 0 ? 0x2B : 0x2D)
            out += Array(String(abs(e)).utf8)
        } else if e == p - 1 {
            out += ascii(digits)
        } else if e >= 0 {
            out += ascii(Array(digits[0...e])); out.append(0x2E); out += ascii(Array(digits[(e + 1)...]))
        } else {
            out.append(0x30); out.append(0x2E)
            out += [UInt8](repeating: 0x30, count: -(e + 1))
            out += ascii(digits)
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: Number::toString(radix)

    /// ES Number::toString(radix), 2...36 (callers range-check). Matches JavaScriptCore: exact integer digits;
    /// fraction digits written until the remainder is within half the gap to the neighbouring doubles (exact
    /// fixed-point), round half to even.
    static func toRadixString(_ d: Double, _ radix: Int) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }
        if d == 0 { return "0" }
        if radix == 10 { return numberToString(d) }
        let digitChars: [UInt8] = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf8)
        let negative = d < 0
        let number = negative ? -d : d
        var integerPart = number.rounded(.down)
        let fractionPart = number - integerPart
        var fracDigits: [UInt8] = []
        if fractionPart != 0 {
            let integerPartIsOdd = (UInt64(integerPart) & 1) == 1     // a double with a fraction is < 2^52
            var isOddInOddRadix = integerPartIsOdd
            var digit = integerPartIsOdd ? 1 : 0
            let r = UInt32(radix)
            var fraction = RadixFixed(fractionPart, halve: false)
            var halfNext = RadixFixed(number.nextUp - number, halve: true)
            var halfLast = RadixFixed(number - number.nextDown, halve: true)
            var roundUp = false
            while true {
                let c = fraction.compareHalf()
                if c > 0 || (c == 0 && ((radix & 1) == 1 ? isOddInOddRadix : (digit & 1) == 1)) {
                    if fraction.sumGreaterThanOne(halfNext) { roundUp = true; break }
                } else if fraction.isLess(halfLast) {
                    break
                }
                fraction.multiply(r)
                digit = fraction.floorAndClear()
                if (digit & 1) == 1 { isOddInOddRadix.toggle() }
                fracDigits.append(digitChars[digit])
                halfNext.multiply(r); halfLast.multiply(r)
                if fracDigits.count > 1100 { break }       // unreachable; bounds the loop
            }
            if roundUp {
                while let last = fracDigits.last, last == digitChars[radix - 1] { fracDigits.removeLast() }
                if let last = fracDigits.last {
                    fracDigits[fracDigits.count - 1] = (last == 0x39) ? 0x61 : last + 1
                } else { integerPart += 1 }
            } else {
                while let last = fracDigits.last, last == 0x30 { fracDigits.removeLast() }
            }
        }
        var limbs = RadixFixed.integerLimbs(integerPart)
        var intDigits: [UInt8] = []
        repeat {
            var rem: UInt64 = 0
            var i = limbs.count - 1
            while i >= 0 {
                let cur = (rem << 32) | UInt64(limbs[i])
                limbs[i] = UInt32(truncatingIfNeeded: cur / UInt64(radix)); rem = cur % UInt64(radix)
                i -= 1
            }
            intDigits.append(digitChars[Int(rem)])
            while limbs.count > 1, limbs.last == 0 { limbs.removeLast() }
        } while !(limbs.count == 1 && limbs[0] == 0)
        var out: [UInt8] = []
        out.reserveCapacity(intDigits.count + fracDigits.count + 2)
        if negative { out.append(0x2D) }
        out.append(contentsOf: intDigits.reversed())
        if !fracDigits.isEmpty { out.append(0x2E); out.append(contentsOf: fracDigits) }
        return String(decoding: out, as: UTF8.self)
    }

    /// Exact non-negative binary fixed point: value = N / 2^1088, little-endian 32-bit limbs (36 limbs, 2 integer).
    struct RadixFixed {
        static let scaleBits = 1088
        static let limbCount = 36
        var limbs: [UInt32]
        init(_ value: Double, halve: Bool) {
            limbs = [UInt32](repeating: 0, count: RadixFixed.limbCount)
            if value == 0 { return }
            let bits = value.bitPattern
            let expField = Int((bits >> 52) & 0x7FF)
            var mantissa = bits & 0xF_FFFF_FFFF_FFFF
            var exp: Int
            if expField == 0 { exp = -1074 } else { mantissa |= 1 << 52; exp = expField - 1075 }
            if halve { exp -= 1 }
            var bit = RadixFixed.scaleBits + exp
            var m = mantissa
            while m != 0 {
                let limb = bit / 32, off = bit % 32
                let wide = (m & 0xFFFF_FFFF) << UInt64(off)
                if limb < limbs.count { limbs[limb] |= UInt32(truncatingIfNeeded: wide) }
                if limb + 1 < limbs.count { limbs[limb + 1] |= UInt32(truncatingIfNeeded: wide >> 32) }
                m >>= 32; bit += 32
            }
        }
        static func integerLimbs(_ value: Double) -> [UInt32] {
            if value < 1 { return [0] }
            let bits = value.bitPattern
            let expField = Int((bits >> 52) & 0x7FF)
            let mantissa = (bits & 0xF_FFFF_FFFF_FFFF) | (1 << 52)
            let exp = expField - 1075
            if exp <= 0 { let v = mantissa >> UInt64(-exp); return [UInt32(v & 0xFFFF_FFFF), UInt32(v >> 32)] }
            var out = [UInt32](repeating: 0, count: (exp + 53) / 32 + 2)
            let limb = exp / 32, off = UInt64(exp % 32)
            let lo = (mantissa & 0xFFFF_FFFF) << off, hi = (mantissa >> 32) << off
            out[limb] |= UInt32(truncatingIfNeeded: lo)
            out[limb + 1] |= UInt32(truncatingIfNeeded: lo >> 32) | UInt32(truncatingIfNeeded: hi)
            out[limb + 2] |= UInt32(truncatingIfNeeded: hi >> 32)
            while out.count > 1, out.last == 0 { out.removeLast() }
            return out
        }
        mutating func multiply(_ r: UInt32) {
            var carry: UInt64 = 0
            for i in 0..<limbs.count {
                let v = UInt64(limbs[i]) * UInt64(r) + carry
                limbs[i] = UInt32(v & 0xFFFF_FFFF); carry = v >> 32
            }
        }
        mutating func floorAndClear() -> Int {
            let base = RadixFixed.scaleBits / 32
            var v = 0
            for i in stride(from: limbs.count - 1, through: base, by: -1) { v = v << 32 | Int(limbs[i]); limbs[i] = 0 }
            return v
        }
        func compareHalf() -> Int {
            let base = RadixFixed.scaleBits / 32
            for i in base..<limbs.count where limbs[i] != 0 { return 1 }
            let top = limbs[base - 1]
            if top > 0x8000_0000 { return 1 }
            if top < 0x8000_0000 { return -1 }
            for i in 0..<(base - 1) where limbs[i] != 0 { return 1 }
            return 0
        }
        func isLess(_ o: RadixFixed) -> Bool {
            for i in stride(from: limbs.count - 1, through: 0, by: -1) where limbs[i] != o.limbs[i] { return limbs[i] < o.limbs[i] }
            return false
        }
        func sumGreaterThanOne(_ o: RadixFixed) -> Bool {
            var sum = [UInt32](repeating: 0, count: limbs.count)
            var carry: UInt64 = 0
            for i in 0..<limbs.count {
                let v = UInt64(limbs[i]) + UInt64(o.limbs[i]) + carry
                sum[i] = UInt32(v & 0xFFFF_FFFF); carry = v >> 32
            }
            let base = RadixFixed.scaleBits / 32
            var intPart: UInt64 = carry
            for i in stride(from: limbs.count - 1, through: base, by: -1) { intPart = intPart << 32 | UInt64(sum[i]) }
            if intPart > 1 { return true }
            if intPart < 1 { return false }
            for i in 0..<base where sum[i] != 0 { return true }
            return false
        }
    }

    // MARK: strtod

    /// Correctly rounded (nearest-even) value of q × 2^binExp (+ a sticky fraction below q's last bit when
    /// `sticky`), q > 0. Handles subnormals and overflow (-> +Infinity).
    static func roundToDouble(_ q: UInt64, sticky: Bool, binExp: Int) -> Double {
        if q == 0 { return 0 }
        let bl = 64 - q.leadingZeroBitCount
        let lead = bl - 1 + binExp
        if lead > 1100 { return .infinity }
        let mbits = lead >= -1022 ? 53 : 53 - (-1022 - lead)
        if bl <= mbits && !sticky { return scalbn(Double(q), binExp) }
        if mbits < 0 { return 0 }
        let drop = bl - mbits
        if mbits == 0 {
            // value in [2^-1075, 2^-1074): above the half of the smallest subnormal rounds up, tie -> even (0)
            let half = UInt64(1) << UInt64(bl - 1)
            let up = q > half || sticky
            return up ? scalbn(1, -1074) : 0
        }
        if drop <= 0 { return scalbn(Double(q), binExp) }     // sticky below an exactly-fitting q: below half ulp
        var keep = q >> UInt64(drop)
        let rem = q & ((UInt64(1) << UInt64(drop)) - 1)
        let half = UInt64(1) << UInt64(drop - 1)
        if rem > half || (rem == half && (sticky || (keep & 1) == 1)) { keep += 1 }
        return scalbn(Double(keep), binExp + drop)
    }

    /// Scans a StrDecimalLiteral prefix of `p[0..<n]` at `start`: [+-] (digits [. digits] | . digits) [eE [+-] digits]
    /// or [+-]Infinity. Returns the value and the index after the prefix, or nil if none.
    static func parseDecimalPrefix<C: FixedWidthInteger & UnsignedInteger>(
        _ p: UnsafePointer<C>, _ n: Int, from start: Int = 0
    ) -> (value: Double, end: Int)? {
        var i = start
        var neg = false
        if i < n, p[i] == 0x2B || p[i] == 0x2D { neg = p[i] == 0x2D; i += 1 }
        // Infinity
        if i < n, p[i] == 0x49 {
            let w: [UInt8] = [0x49, 0x6E, 0x66, 0x69, 0x6E, 0x69, 0x74, 0x79]
            if i + 8 <= n {
                var ok = true
                for j in 0..<8 where p[i + j] != C(w[j]) { ok = false; break }
                if ok { return (neg ? -Double.infinity : Double.infinity, i + 8) }
            }
            return nil
        }
        // Significant digits (up to 19) accumulate straight into a UInt64.
        var w: UInt64 = 0
        var sig = 0
        var overflow = false
        let intStart = i
        var intEnd = i, fracStart = i, fracEnd = i
        var windowed = false
        if C.self == UInt8.self && n >= 8 {
            if let r = scanWindow(UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self), i, n) {
                w = r.w; sig = r.sig
                intEnd = i + r.intLen
                if r.fracLen > 0 || (intEnd < n && p[intEnd] == 0x2E) { fracStart = intEnd + 1; fracEnd = fracStart + r.fracLen; i = fracEnd }
                else { i = intEnd; fracStart = i; fracEnd = i }
                windowed = true
            }
        }
        if !windowed {
            scanDigits(p, &i, n, &w, &sig, &overflow)
            intEnd = i
            fracStart = i; fracEnd = i
            if i < n, p[i] == 0x2E {
                fracStart = i + 1
                var j = fracStart
                scanDigits(p, &j, n, &w, &sig, &overflow)
                if (intEnd - intStart) + (j - fracStart) == 0 { return nil }
                fracEnd = j; i = j
            } else if intEnd == intStart { return nil }
        }
        var exp = 0
        if i < n, p[i] == 0x65 || p[i] == 0x45 {
            var j = i + 1
            var eneg = false
            if j < n, p[j] == 0x2B || p[j] == 0x2D { eneg = p[j] == 0x2D; j += 1 }
            var ev = -1
            if C.self == UInt8.self && n >= 8 {
                // up to five exponent digits in one SWAR conversion
                let pp = UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self)
                let val = load8(pp, j, n)
                let c = (nonDigitBits(val) | (1 << 8)).trailingZeroBitCount
                if c == 0 { ev = -1 }
                else if c <= 5 { ev = Int(parse8(val << UInt64(64 - 8 * c))); j += c }
                else { ev = -2 }
            } else { ev = -2 }
            if ev == -2, j < n, p[j] >= 0x30 && p[j] <= 0x39 {
                ev = 0
                while j < n, p[j] >= 0x30 && p[j] <= 0x39 {
                    if ev < 100_000 { ev = ev * 10 + Int(p[j] - 0x30) }
                    j += 1
                }
            } else if ev == -2 { ev = -1 }
            if ev >= 0 {
                exp = eneg ? -ev : ev
                i = j
            }
        }
        let v: Double
        if !overflow {
            v = finishDecimal(w, sig, exp - (fracEnd - fracStart))
            if v.isNaN { // fast path declined: exact bignum route
                let r = decimalToDoubleSlow(p, intStart, intEnd, fracStart, fracEnd, exp, tryFast: false)
                return (neg ? -r : r, i)
            }
        } else {
            v = decimalToDoubleSlow(p, intStart, intEnd, fracStart, fracEnd, exp, tryFast: true)
        }
        return (neg ? -v : v, i)
    }

    @inline(__always)
    static func parse8(_ v: UInt64) -> UInt64 {
        var x = ((v & 0x0F0F_0F0F_0F0F_0F0F) &* 2561) >> 8
        x = ((x & 0x00FF_00FF_00FF_00FF) &* 6553601) >> 16
        return ((x & 0x0000_FFFF_0000_FFFF) &* 42949672960001) >> 32
    }

    /// Eight bytes at p[q...], zero-filled past `n` (never reads outside p[0..<n]); requires n >= 8.
    @inline(__always)
    static func load8(_ p: UnsafePointer<UInt8>, _ q: Int, _ n: Int) -> UInt64 {
        if q + 8 <= n { return UnsafeRawPointer(p + q).loadUnaligned(as: UInt64.self) }
        if q >= n { return 0 }
        return UnsafeRawPointer(p + (n - 8)).loadUnaligned(as: UInt64.self) >> UInt64(8 * (q - (n - 8)))
    }

    /// Non-digit flags of eight bytes, one bit per byte (bit k = byte k is not '0'...'9').
    @inline(__always)
    static func nonDigitBits(_ v: UInt64) -> UInt64 {
        let t = v ^ 0x3030_3030_3030_3030
        let nd = ((t &+ 0x7676_7676_7676_7676) | t) & 0x8080_8080_8080_8080
        return ((nd >> 7) &* 0x0102_0408_1020_4080) >> 56
    }

    /// Value of the `len` (1...19) digit bytes at p[q...].
    @inline(__always)
    static func digitsValue(_ p: UnsafePointer<UInt8>, _ q: Int, _ len: Int, _ n: Int) -> UInt64 {
        if len <= 8 { return parse8(load8(p, q, n) << UInt64(64 - 8 * len)) }
        let low = parse8(load8(p, q + len - 8, n))
        let hd = len - 8
        if hd <= 8 { return parse8(load8(p, q, n) << UInt64(64 - 8 * hd)) &* 100_000_000 &+ low }
        let r = hd - 8
        let high = parse8(load8(p, q, n)) &* pow10u64[r] &+ parse8(load8(p, q + 8, n) << UInt64(64 - 8 * r))
        return high &* 100_000_000 &+ low
    }

    /// 24-byte window scan of `digits [. digits]` at p[i...] (UInt8 input, n >= 8): the structure comes from three
    /// bit masks, the digits from independent 8-digit SWAR conversions of the integer and fraction runs. Returns
    /// nil when the number does not fit (more than 19 digits, a run reaching the window's end, no digits) so the
    /// generic scanner decides.
    @inline(__always)
    static func scanWindow(_ p: UnsafePointer<UInt8>, _ i: Int, _ n: Int)
        -> (w: UInt64, sig: Int, intLen: Int, fracLen: Int)? {
        let m = nonDigitBits(load8(p, i, n)) | (nonDigitBits(load8(p, i + 8, n)) << 8) | (nonDigitBits(load8(p, i + 16, n)) << 16)
        let a = (m | (1 << 24)).trailingZeroBitCount
        if a >= 24 { return nil }
        var fracLen = 0
        if i + a < n && p[i + a] == 0x2E {
            let b = ((m & (m &- 1)) | (1 << 24)).trailingZeroBitCount
            if b >= 24 { return nil }
            fracLen = b - a - 1
        }
        let d = a + fracLen
        if d == 0 || d > 19 { return nil }
        let w: UInt64
        if fracLen == 0 { w = digitsValue(p, i, a, n) }
        else if a == 0 { w = digitsValue(p, i + 1, fracLen, n) }
        else { w = digitsValue(p, i, a, n) &* pow10u64[fracLen] &+ digitsValue(p, i + a + 1, fracLen, n) }
        var sig = 0
        if w != 0 { sig = ((64 - w.leadingZeroBitCount) * 1233) >> 12; sig += w >= pow10u64[sig] ? 1 : 0 }
        return (w, sig, a, fracLen)
    }

    /// Accumulates decimal digits at p[i...] into (w, sig) (<= 19 significant digits, then `overflow`).
    @inline(__always)
    static func scanDigits<C: FixedWidthInteger & UnsignedInteger>(
        _ p: UnsafePointer<C>, _ i: inout Int, _ n: Int, _ w: inout UInt64, _ sig: inout Int, _ overflow: inout Bool
    ) {
        if C.self == UInt8.self && n >= 8 {
            // Up to eight digits per step: find the first non-digit byte of a little-endian 8-byte load, shift the
            // digits to the top bytes (zero bytes act as leading zeros) and convert them with three multiplies.
            // Near the end the load is taken at n-8 and shifted down, so it never reads past the buffer; the
            // zero-filled bytes count as non-digits.
            while i < n {
                let base = i < n - 8 ? i : n - 8
                let val = UnsafeRawPointer(p + base).loadUnaligned(as: UInt64.self) >> UInt64(8 * (i - base))
                let t = val ^ 0x3030_3030_3030_3030
                let nd = ((t &+ 0x7676_7676_7676_7676) | t) & 0x8080_8080_8080_8080
                let c = nd == 0 ? 8 : nd.trailingZeroBitCount >> 3
                if c == 0 { return }
                if sig + c > 19 { break }
                var v = (c == 8 ? val : val << UInt64(64 - 8 * c)) & 0x0F0F_0F0F_0F0F_0F0F
                v = (v &* 2561) >> 8
                v = ((v & 0x00FF_00FF_00FF_00FF) &* 6553601) >> 16
                v = ((v & 0x0000_FFFF_0000_FFFF) &* 42949672960001) >> 32
                if sig == 0 {
                    if v != 0 { var l = ((64 - v.leadingZeroBitCount) * 1233) >> 12; l += v >= pow10u64[l] ? 1 : 0; sig = l; w = v }
                } else { w = w &* pow10u64[c] &+ v; sig += c }
                i += c
                if c < 8 { return }
            }
        }
        while i < n {
            let dg = UInt32(truncatingIfNeeded: p[i]) &- 0x30
            if dg > 9 { break }
            if sig == 0 && dg == 0 {} else if sig < 19 { w = w &* 10 &+ UInt64(dg); sig += 1 } else { overflow = true }
            i += 1
        }
    }

    /// W × 10^e (W has `sig` significant digits, no overflow): the value, or NaN when the fast paths decline.
    @inline(__always)
    static func finishDecimal(_ w: UInt64, _ sig: Int, _ e: Int) -> Double {
        if sig == 0 { return 0 }
        let mag = sig + e
        if mag > 309 { return .infinity }
        if mag < -324 { return 0 }
        return fastDouble(w, e) ?? .nan
    }

    /// Value of the digit runs p[a..<b] . p[c..<d] × 10^exp, correctly rounded.
    @inline(__always)
    static func decimalToDouble<C: FixedWidthInteger & UnsignedInteger>(
        _ p: UnsafePointer<C>, _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ exp: Int
    ) -> Double {
        // up to 19 significant digits straight into a UInt64
        var w: UInt64 = 0
        var sig = 0
        var overflow = false
        var i = a
        while i < b {
            let dgt = UInt64(truncatingIfNeeded: p[i] &- 0x30)
            i += 1
            if sig == 0 && dgt == 0 { continue }
            if sig == 19 { overflow = true; break }
            w = w &* 10 &+ dgt; sig += 1
        }
        if !overflow {
            i = c
            while i < d {
                let dgt = UInt64(truncatingIfNeeded: p[i] &- 0x30)
                i += 1
                if sig == 0 && dgt == 0 { continue }
                if sig == 19 { overflow = true; break }
                w = w &* 10 &+ dgt; sig += 1
            }
        }
        if !overflow {
            let r = finishDecimal(w, sig, exp - (d - c))
            return r.isNaN ? decimalToDoubleSlow(p, a, b, c, d, exp, tryFast: false) : r
        }
        return decimalToDoubleSlow(p, a, b, c, d, exp, tryFast: true)
    }

    /// Clinger exact path, then Eisel–Lemire; nil when neither can decide (caller falls back to bignum).
    @inline(__always)
    static func fastDouble(_ w: UInt64, _ e: Int) -> Double? {
        if w < (1 << 53) && e >= -22 && e <= 22 {
            return e < 0 ? Double(w) / pow10d[-e] : Double(w) * pow10d[e]
        }
        return eiselLemire(w, e)
    }

    /// Eisel–Lemire with the 128-bit floor table. T(e) is a floor of the exact normalized 10^e, so the exact product
    /// P = w_norm * 10^e(normalized) lies in [L, L + w_norm) where L = w_norm * T. The rounded result is read off L;
    /// it is certain unless L is exactly halfway, or adding w_norm could carry L's remainder across the halfway
    /// point (or change its leading bit) -- those return nil and the caller falls back to the bignum path.
    static func eiselLemire(_ w: UInt64, _ e: Int) -> Double? {
        if e < justDtoaPow10Min || e > 308 { return nil }
        let lz = w.leadingZeroBitCount
        let wn = w << UInt64(lz)
        let idx = (e - justDtoaPow10Min) << 1
        let hi = justDtoaPow10Table[idx], lo = justDtoaPow10Table[idx + 1]
        let (h0, l0) = wn.multipliedFullWidth(by: lo)
        let (h1, l1) = wn.multipliedFullWidth(by: hi)
        let (m1, c1) = l1.addingReportingOverflow(h0)
        let p2 = h1 &+ (c1 ? 1 : 0)
        if p2 == 0x7FFF_FFFF_FFFF_FFFF { return nil }            // L + w_norm might change the leading bit
        let mTop = (p2 >> 63) != 0 ? 191 : 190
        let bexp = mTop + ((e * 1741647) >> 19) - 127 - lz       // exponent of v's leading bit
        if bexp > 1023 { return .infinity }
        let mbits = bexp >= -1022 ? 53 : bexp + 1075
        if mbits < 1 { return mbits < 0 ? 0 : nil }
        let sh = UInt64(mTop + 1 - mbits - 128)                  // bits of p2 dropped by rounding
        let half: UInt64 = 1 << (sh - 1)
        let rem = p2 & ((1 << sh) &- 1)
        var r = p2 >> sh
        // the rounding direction is data dependent (50/50), so it is a select, not a branch
        r &+= rem > half ? 1 : 0
        if rem == half {
            if (m1 | l0) == 0 { return nil }                     // exactly halfway
            r &+= 1
        } else if rem == half &- 1 {
            let (_, c0) = l0.addingReportingOverflow(wn)
            if c0 && m1 == UInt64.max { return nil }             // U reaches the halfway point
        }
        let bitsOut: UInt64
        if mbits == 53 {
            bitsOut = (UInt64(bexp + 1023) << 52) &+ (r &- (1 << 52))
            if bitsOut >= 0x7FF0_0000_0000_0000 { return .infinity }
        } else { bitsOut = r }
        return Double(bitPattern: bitsOut)
    }

    static func decimalToDoubleSlow<C: FixedWidthInteger & UnsignedInteger>(
        _ p: UnsafePointer<C>, _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ exp: Int, tryFast: Bool
    ) -> Double {
        let maxDigits = 800
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maxDigits + 2) { dbuf in
            let dg = dbuf.baseAddress!
            var nd = 0, dropped = 0
            var droppedNonzero = false
            @inline(__always) func take(_ ch: UInt8) {
                if nd == 0 && ch == 0 { return }               // leading zeros
                if nd < maxDigits { dg[nd] = ch; nd += 1 }
                else { dropped += 1; if ch != 0 { droppedNonzero = true } }
            }
            var fracCount = 0
            for i in a..<b { take(UInt8(truncatingIfNeeded: p[i] &- 0x30)) }
            for i in c..<d { take(UInt8(truncatingIfNeeded: p[i] &- 0x30)); fracCount += 1 }
            // fracCount counts all fraction digits including leading-zero skipped ones: exponent is relative to them
            var E = exp - fracCount + dropped
            if droppedNonzero { dg[nd] = 1; nd += 1; E -= 1 }
            while nd > 0 && dg[nd - 1] == 0 { nd -= 1; E += 1 }
            if nd == 0 { return 0 }
            let mag = nd + E
            if mag > 309 { return .infinity }
            if mag < -324 { return 0 }
            if tryFast {
                if nd <= 19 {
                    var w: UInt64 = 0
                    for i in 0..<nd { w = w * 10 + UInt64(dg[i]) }
                    if let r = fastDouble(w, E) { return r }
                } else {
                    // value lies in (W, W+1) x 10^E19: rounding is monotone, so equal ends decide it
                    var w: UInt64 = 0
                    for i in 0..<19 { w = w * 10 + UInt64(dg[i]) }
                    let e19 = E + (nd - 19)
                    if let r1 = fastDouble(w, e19), let r2 = fastDouble(w + 1, e19), r1 == r2 { return r1 }
                }
            }
            return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: strtodWords * 3) { wbuf in
                let base = wbuf.baseAddress!
                var D = JustBig(base)
                var i = 0
                while i < nd {
                    var chunk: UInt32 = 0, cnt = 0
                    while cnt < 9 && i < nd { chunk = chunk * 10 + UInt32(dg[i]); i += 1; cnt += 1 }
                    D.mulSmall(pow10u32[cnt]); D.addSmall(chunk)
                }
                if E >= 0 {
                    D.mulPow10(E)
                    let bl = D.bitLength
                    if bl <= 64 {
                        return roundToDouble(D.word(0) | (D.word(1) << 32), sticky: false, binExp: 0)
                    }
                    let shift = bl - 64
                    let wi = shift >> 5, off = UInt64(shift & 31)
                    var q = D.word(wi) >> off | D.word(wi + 1) << (32 - off) | D.word(wi + 2) << (64 - off)
                    if off == 0 { q = D.word(wi) | D.word(wi + 1) << 32 }
                    var sticky = false
                    for j in 0..<wi where D.w[j] != 0 { sticky = true; break }
                    if off != 0 && (D.word(wi) & ((1 << off) - 1)) != 0 { sticky = true }
                    return roundToDouble(q, sticky: sticky, binExp: shift)
                }
                var B = JustBig(base + strtodWords)
                B.set(1); B.mulPow10(-E)
                let s = 56 + B.bitLength - D.bitLength
                if s >= 0 { D.shl(s) } else { B.shl(-s) }
                // q = floor(D / B) by shift-subtract (about 56 quotient bits): the first bitLength(B)-1 bits of D
                // cannot subtract, so they seed the remainder directly.
                var R = JustBig(base + 2 * strtodWords)
                R.n = 0
                var q: UInt64 = 0
                var bi = D.bitLength - 1
                let seed = B.bitLength - 1
                var k = 0
                while k < seed { R.mulSmall(2); if D.bit(bi) != 0 { R.addSmall(1) }; bi -= 1; k += 1 }
                while bi >= 0 {
                    R.mulSmall(2)
                    if D.bit(bi) != 0 { R.addSmall(1) }
                    q <<= 1
                    if JustBig.compare(R, B) >= 0 { R.sub(B); q |= 1 }
                    bi -= 1
                }
                return roundToDouble(q, sticky: !R.isZero, binExp: -s)
            }
        }
    }


    // MARK: StringToNumber / parseFloat / radix integers

    /// ECMAScript WhiteSpace + LineTerminator.
    @inline(__always)
    static func isJSSpace(_ c: UInt32) -> Bool {
        if c < 0x80 { return c == 0x20 || (c >= 0x09 && c <= 0x0D) }
        switch c {
        case 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return c >= 0x2000 && c <= 0x200A
        }
    }

    @inline(__always)
    static func digitValue(_ c: UInt32) -> Int {
        if c >= 0x30 && c <= 0x39 { return Int(c - 0x30) }
        if c >= 0x61 && c <= 0x7A { return Int(c - 0x61) + 10 }
        if c >= 0x41 && c <= 0x5A { return Int(c - 0x41) + 10 }
        return 99
    }

    /// ES StringToNumber (7.1.4.1.1) over Latin-1 (UInt8) or UTF-16 (UInt16) code units. NaN when invalid.
    static func stringToNumber<C: FixedWidthInteger & UnsignedInteger>(_ p: UnsafePointer<C>, _ n: Int) -> Double {
        var s = 0, e = n
        while s < e, isJSSpace(UInt32(truncatingIfNeeded: p[s])) { s += 1 }
        while e > s, isJSSpace(UInt32(truncatingIfNeeded: p[e - 1])) { e -= 1 }
        if s == e { return 0 }
        if e - s > 2, p[s] == 0x30 {
            let r: Int
            switch p[s + 1] {
            case 0x78, 0x58: r = 16
            case 0x6F, 0x4F: r = 8
            case 0x62, 0x42: r = 2
            default: r = 0
            }
            if r != 0 {
                guard let (v, end) = parseRadixDigits(p + s + 2, e - s - 2, r), end == e - s - 2 else { return .nan }
                return v
            }
        }
        guard let (v, end) = parseDecimalPrefix(UnsafePointer(p + s), e - s), end == e - s else { return .nan }
        return v
    }

    /// parseFloat (19.2.4): skips leading whitespace, longest StrDecimalLiteral prefix, NaN if none.
    static func parseFloat<C: FixedWidthInteger & UnsignedInteger>(_ p: UnsafePointer<C>, _ n: Int) -> Double {
        var s = 0
        while s < n, isJSSpace(UInt32(truncatingIfNeeded: p[s])) { s += 1 }
        guard let (v, _) = parseDecimalPrefix(p + s, n - s) else { return .nan }
        return v
    }

    /// Digits of `radix` (2...36) at the start of p[0..<n]. Returns (value, count consumed) or nil when no digit.
    /// Power-of-two radices are exact (correct rounding); radix 10 uses the exact decimal path; others accumulate
    /// in double as JSC does.
    static func parseRadixDigits<C: FixedWidthInteger & UnsignedInteger>(
        _ p: UnsafePointer<C>, _ n: Int, _ radix: Int
    ) -> (value: Double, end: Int)? {
        var i = 0
        while i < n, digitValue(UInt32(truncatingIfNeeded: p[i])) < radix, UInt32(truncatingIfNeeded: p[i]) < 0x80 { i += 1 }
        if i == 0 { return nil }
        let end = i
        if radix == 10 { return (decimalToDouble(p, 0, end, end, end, 0), end) }
        if radix & (radix - 1) == 0 {
            let b = radix.trailingZeroBitCount
            var q: UInt64 = 0, binExp = 0
            var sticky = false
            for j in 0..<end {
                let dv = UInt64(digitValue(UInt32(truncatingIfNeeded: p[j])))
                if q >> UInt64(64 - b) == 0 { q = q << UInt64(b) | dv }
                else { binExp += b; if dv != 0 { sticky = true } }
            }
            return (roundToDouble(q, sticky: sticky, binExp: binExp), end)
        }
        var v = 0.0
        for j in 0..<end { v = v * Double(radix) + Double(digitValue(UInt32(truncatingIfNeeded: p[j]))) }
        return (v, end)
    }

    // MARK: Swift String conveniences (host boundary / tests only)

    static func stringToNumber(_ s: String) -> Double {
        var u = Array(s.utf16)
        return u.withUnsafeMutableBufferPointer { b in
            b.count == 0 ? 0 : stringToNumber(UnsafePointer(b.baseAddress!), b.count)
        }
    }
    static func parseFloat(_ s: String) -> Double {
        let u = Array(s.utf16)
        return u.withUnsafeBufferPointer { b in b.count == 0 ? .nan : parseFloat(b.baseAddress!, b.count) }
    }
}
