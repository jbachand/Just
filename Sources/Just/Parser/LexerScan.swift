// LexerScan.swift — PARSE-01: 8-bytes-at-a-time (SWAR) scans for the long runs of a source: identifier
// characters, string / template bodies, comments. Each `*Stops` returns a mask with the high bit of every byte
// that ends the run (exact per byte); the caller takes `trailingZeroBitCount >> 3`. Only used when 8 bytes are
// readable (`q + 8 <= count`); the byte loops after them handle the tail and the stop byte itself.

nonisolated enum JSWAR {
    static let ones: UInt64 = 0x0101_0101_0101_0101
    static let highs: UInt64 = 0x8080_8080_8080_8080
    static let lows: UInt64 = 0x7F7F_7F7F_7F7F_7F7F

    @inline(__always) static func load(_ p: UnsafePointer<UInt8>) -> UInt64 {
        UnsafeRawPointer(p).loadUnaligned(as: UInt64.self)
    }
    /// High bit set exactly in the bytes of `v` that are 0.
    @inline(__always) static func zeros(_ v: UInt64) -> UInt64 { ~(((v & lows) &+ lows) | v | lows) }
    /// High bit set exactly in the bytes of `w` equal to `b`.
    @inline(__always) static func eq(_ w: UInt64, _ b: UInt8) -> UInt64 { zeros(w ^ (ones &* UInt64(b))) }
    /// For `w7` with every byte < 0x80: high bit set in the bytes >= `lo` (no carries: byte + (0x80 - lo) <= 0xFF).
    @inline(__always) static func ge(_ w7: UInt64, _ lo: UInt8) -> UInt64 { (w7 &+ ones &* UInt64(0x80 - lo)) & highs }

    /// Bytes that are not ASCII IdentifierPart ([0-9A-Za-z$_]); non-ASCII bytes stop too (the slow path decides).
    @inline(__always) static func identStops(_ w: UInt64) -> UInt64 {
        let w7 = w & lows
        let digit = ge(w7, 0x30) & ~ge(w7, 0x3A)
        let l = w7 | (ones &* 0x20)                       // A-Z → a-z (no other byte lands in a-z)
        let letter = ge(l, 0x61) & ~ge(l, 0x7B)
        let part = (digit | letter | eq(w7, 0x24) | eq(w7, 0x5F)) & ~(w & highs)
        return ~part & highs
    }

    /// The first `k` (0...7) bytes of a word.
    @inline(__always) static func prefix(_ k: Int) -> UInt64 { (UInt64(1) << UInt64(k &* 8)) &- 1 }
}

nonisolated extension JustLexer {

    /// The end of the ASCII identifier characters starting at `p` (the byte there, if any, is not idPart).
    @inline(__always)
    func identRunEnd(_ p: Int) -> Int {
        let s = src, n = count
        var q = p
        while q &+ 8 <= n {
            let st = JSWAR.identStops(JSWAR.load(s + q))
            if st != 0 { return q &+ (st.trailingZeroBitCount >> 3) }
            q &+= 8
        }
        while q < n && cls[Int(s[q])] & JLC.idPart != 0 { q &+= 1 }
        return q
    }

    /// From `q`, the first byte that is `a`, `b`, `c` or `d` (or `count`); `nonASCII` collects whether a byte
    /// >= 0x80 was passed.
    @inline(__always)
    func runEnd(_ q0: Int, _ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8, _ nonASCII: inout Bool) -> Int {
        let s = src, n = count
        var q = q0
        var hi: UInt64 = 0
        while q &+ 8 <= n {
            let w = JSWAR.load(s + q)
            let m = JSWAR.eq(w, a) | JSWAR.eq(w, b) | JSWAR.eq(w, c) | JSWAR.eq(w, d)
            if m != 0 {
                let k = m.trailingZeroBitCount >> 3
                hi |= w & JSWAR.prefix(k)
                if hi & JSWAR.highs != 0 { nonASCII = true }
                return q &+ k
            }
            hi |= w
            q &+= 8
        }
        if hi & JSWAR.highs != 0 { nonASCII = true }
        while q < n {
            let x = s[q]
            if x == a || x == b || x == c || x == d { return q }
            if x >= 0x80 { nonASCII = true }
            q &+= 1
        }
        return n
    }
}
