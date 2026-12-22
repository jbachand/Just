// UnicodeTables.swift
// Just: runtime view of the generated Unicode tables (D72). `UnicodeData.generated.swift` carries one base64 blob
// (two-stage trie of per-code-point records, scx ranges, case-mapping runs, decomposition and composition tables,
// emoji properties of strings);
// it is decoded once, on first use, into a malloc'd buffer that lives for the process. No Foundation.

nonisolated struct JustUCDTables {
    let base: UnsafeMutableRawPointer
    let stage1: UnsafePointer<UInt16>
    let stage2: UnsafePointer<UInt16>
    let recFlags: UnsafePointer<UInt64>
    let recGC: UnsafePointer<UInt8>
    let recScript: UnsafePointer<UInt8>
    let recCCC: UnsafePointer<UInt8>
    let scxRanges: UnsafePointer<UInt32>; let scxCount: Int
    let scxPool: UnsafePointer<UInt8>
    let lowerRuns: UnsafePointer<UInt32>; let lowerCount: Int      // (start, last, delta, step) x n
    let upperRuns: UnsafePointer<UInt32>; let upperCount: Int
    let foldRuns: UnsafePointer<UInt32>; let foldCount: Int
    let fullLowerIdx: UnsafePointer<UInt32>; let fullLowerCount: Int; let fullLowerPool: UnsafePointer<UInt32>
    let fullUpperIdx: UnsafePointer<UInt32>; let fullUpperCount: Int; let fullUpperPool: UnsafePointer<UInt32>
    let fullFoldIdx: UnsafePointer<UInt32>; let fullFoldCount: Int; let fullFoldPool: UnsafePointer<UInt32>
    let canonIdx: UnsafePointer<UInt32>; let canonCount: Int; let canonPool: UnsafePointer<UInt32>
    let compatIdx: UnsafePointer<UInt32>; let compatCount: Int; let compatPool: UnsafePointer<UInt32>
    let pairs: UnsafePointer<UInt32>; let pairCount: Int           // (first, second, composite) x n, sorted
    let strPropIndex: UnsafePointer<UInt32>   // (rangeOff, rangeCount, poolOff, seqCount) per property of strings
    let strPropRanges: UnsafePointer<UInt32>  // flat [lo, hi] lone code points
    let strPropPool: UnsafePointer<UInt32>    // [len, cp...] sequences

    @inline(__always) func record(_ c: UInt32) -> Int {
        Int(stage2[(Int(stage1[Int(c >> 7)]) << 7) | Int(c & 127)])
    }

    private static func b64Value(_ ch: UInt8) -> UInt32 {
        switch ch {
        case 65...90: return UInt32(ch) - 65
        case 97...122: return UInt32(ch) - 71
        case 48...57: return UInt32(ch) + 4
        case 43: return 62
        default: return 63
        }
    }

    static func load() -> JustUCDTables {
        typealias D = JustUCDData
        let src = D.base64
        let n = src.utf8CodeUnitCount
        let p = src.utf8Start
        let buf = UnsafeMutableRawPointer.allocate(byteCount: D.byteCount + 16, alignment: 16)
        let out = buf.assumingMemoryBound(to: UInt8.self)
        var o = 0, i = 0
        while i + 3 < n {
            let a = b64Value(p[i]), b = b64Value(p[i + 1])
            let c = b64Value(p[i + 2]), d = b64Value(p[i + 3])
            let v = (a << 18) | (b << 12) | (c << 6) | d
            if o < D.byteCount { out[o] = UInt8(truncatingIfNeeded: v >> 16); o += 1 }
            if p[i + 2] != 61 && o < D.byteCount { out[o] = UInt8(truncatingIfNeeded: v >> 8); o += 1 }
            if p[i + 3] != 61 && o < D.byteCount { out[o] = UInt8(truncatingIfNeeded: v); o += 1 }
            i += 4
        }
        precondition(o == D.byteCount, "corrupt Unicode blob")
        func u16(_ off: Int) -> UnsafePointer<UInt16> { UnsafePointer((buf + off).assumingMemoryBound(to: UInt16.self)) }
        func u32(_ off: Int) -> UnsafePointer<UInt32> { UnsafePointer((buf + off).assumingMemoryBound(to: UInt32.self)) }
        func u8(_ off: Int) -> UnsafePointer<UInt8> { UnsafePointer((buf + off).assumingMemoryBound(to: UInt8.self)) }
        return JustUCDTables(
            base: buf,
            stage1: u16(D.off_stage1), stage2: u16(D.off_stage2),
            recFlags: UnsafePointer((buf + D.off_recFlags).assumingMemoryBound(to: UInt64.self)),
            recGC: u8(D.off_recGC), recScript: u8(D.off_recScript), recCCC: u8(D.off_recCCC),
            scxRanges: u32(D.off_scxRanges), scxCount: D.n_scxRanges / 3, scxPool: u8(D.off_scxPool),
            lowerRuns: u32(D.off_simpleLower), lowerCount: D.n_simpleLower / 4,
            upperRuns: u32(D.off_simpleUpper), upperCount: D.n_simpleUpper / 4,
            foldRuns: u32(D.off_simpleFold), foldCount: D.n_simpleFold / 4,
            fullLowerIdx: u32(D.off_fullLowerIdx), fullLowerCount: D.n_fullLowerIdx / 3, fullLowerPool: u32(D.off_fullLowerPool),
            fullUpperIdx: u32(D.off_fullUpperIdx), fullUpperCount: D.n_fullUpperIdx / 3, fullUpperPool: u32(D.off_fullUpperPool),
            fullFoldIdx: u32(D.off_fullFoldIdx), fullFoldCount: D.n_fullFoldIdx / 3, fullFoldPool: u32(D.off_fullFoldPool),
            canonIdx: u32(D.off_canonIdx), canonCount: D.n_canonIdx / 3, canonPool: u32(D.off_canonPool),
            compatIdx: u32(D.off_compatIdx), compatCount: D.n_compatIdx / 3, compatPool: u32(D.off_compatPool),
            pairs: u32(D.off_pairs), pairCount: D.n_pairs / 3,
            strPropIndex: u32(D.off_strPropIndex), strPropRanges: u32(D.off_strPropRanges),
            strPropPool: u32(D.off_strPropPool))
    }
}

/// Process-wide tables, decoded on first touch (Swift's global-initialiser once).
nonisolated(unsafe) let justUCD = JustUCDTables.load()

/// Apply a run table (start, last, delta, step) to `c`; identity when no run covers it.
@inline(__always) nonisolated func justApplyRuns(_ runs: UnsafePointer<UInt32>, _ n: Int, _ c: UInt32) -> UInt32 {
    var lo = 0, hi = n - 1
    while lo <= hi {
        let mid = (lo + hi) >> 1
        let r = runs + mid * 4
        if c < r[0] { hi = mid - 1 }
        else if c > r[1] { lo = mid + 1 }
        else { return (c &- r[0]) % r[3] == 0 ? c &+ r[2] : c }
    }
    return c
}

/// Find `c` in a sorted (cp, offset, len) index; returns the pool slice bounds or nil.
@inline(__always) nonisolated func justFindMulti(_ idx: UnsafePointer<UInt32>, _ n: Int, _ c: UInt32) -> (off: Int, len: Int)? {
    var lo = 0, hi = n - 1
    while lo <= hi {
        let mid = (lo + hi) >> 1
        let e = idx + mid * 3
        if c < e[0] { hi = mid - 1 } else if c > e[0] { lo = mid + 1 } else { return (Int(e[1]), Int(e[2])) }
    }
    return nil
}
