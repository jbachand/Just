// UnicodeNormalize.swift
// Just: String.prototype.normalize over the generated tables (D72, MISC-05): NFC, NFD, NFKC, NFKD on UTF-16.
// Hangul syllables are algorithmic; everything else comes from the canonical / compatibility decomposition tables
// and the primary-composite pairs. Lone surrogates are starters that never decompose or compose.

nonisolated enum JustNormalizationForm: UInt8 { case nfc, nfd, nfkc, nfkd }

nonisolated extension JustUnicode {
    private static let sBase: UInt32 = 0xAC00, lBase: UInt32 = 0x1100, vBase: UInt32 = 0x1161, tBase: UInt32 = 0x11A7
    private static let lCount: UInt32 = 19, vCount: UInt32 = 21, tCount: UInt32 = 28
    private static let nCount: UInt32 = 21 * 28, sCount: UInt32 = 19 * 21 * 28

    /// Append the full (recursive) decomposition of `c`.
    private static func decompose(_ c: UInt32, compat: Bool, _ out: inout [UInt32]) {
        if c < 0xA0 { out.append(c); return }          // nothing below U+00A0 decomposes
        if c >= sBase && c < sBase + sCount {
            let s = c - sBase
            out.append(lBase + s / nCount)
            out.append(vBase + (s % nCount) / tCount)
            let t = s % tCount
            if t != 0 { out.append(tBase + t) }
            return
        }
        let t = justUCD
        if compat, let (off, len) = justFindMulti(t.compatIdx, t.compatCount, c) {
            for i in 0..<len { decompose(t.compatPool[off + i], compat: true, &out) }
            return
        }
        if let (off, len) = justFindMulti(t.canonIdx, t.canonCount, c) {
            for i in 0..<len { decompose(t.canonPool[off + i], compat: compat, &out) }
            return
        }
        out.append(c)
    }

    /// Primary composite of (a, b), or nil.
    private static func compose(_ a: UInt32, _ b: UInt32) -> UInt32? {
        if a >= lBase && a < lBase + lCount && b >= vBase && b < vBase + vCount {
            return sBase + ((a - lBase) * vCount + (b - vBase)) * tCount
        }
        if a >= sBase && a < sBase + sCount && (a - sBase) % tCount == 0 && b > tBase && b < tBase + tCount {
            return a + (b - tBase)
        }
        let t = justUCD
        var lo = 0, hi = t.pairCount - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let p = t.pairs + mid * 3
            if a < p[0] || (a == p[0] && b < p[1]) { hi = mid - 1 }
            else if a > p[0] || b > p[1] { lo = mid + 1 }
            else { return p[2] }
        }
        return nil
    }

    /// Normalize UTF-16 `src` to `form`, appending to `out`.
    static func normalize(_ src: UnsafeBufferPointer<UInt16>, form: JustNormalizationForm, into out: inout [UInt16]) {
        var ascii = true
        for u in src where u >= 0x80 { ascii = false; break }
        if ascii { out.append(contentsOf: src); return }
        let compat = form == .nfkc || form == .nfkd
        var cps: [UInt32] = []
        cps.reserveCapacity(src.count + 8)
        var i = 0
        while i < src.count {
            var c = UInt32(src[i]); i += 1
            if c >= 0xD800 && c < 0xDC00 && i < src.count && src[i] >= 0xDC00 && src[i] < 0xE000 {
                c = 0x10000 + ((c - 0xD800) << 10) + (UInt32(src[i]) - 0xDC00); i += 1
            }
            decompose(c, compat: compat, &cps)
        }
        // Canonical ordering: stable insertion sort of each run of non-starters.
        var k = 0
        while k < cps.count {
            if combiningClass(cps[k]) == 0 { k += 1; continue }
            var e = k
            while e < cps.count && combiningClass(cps[e]) != 0 { e += 1 }
            if e - k > 1 {
                var a = k + 1
                while a < e {
                    let v = cps[a]; let cv = combiningClass(v)
                    var b = a
                    while b > k && combiningClass(cps[b - 1]) > cv { cps[b] = cps[b - 1]; b -= 1 }
                    cps[b] = v
                    a += 1
                }
            }
            k = e
        }
        if form == .nfc || form == .nfkc, !cps.isEmpty {
            var res: [UInt32] = []
            res.reserveCapacity(cps.count)
            var starterPos = 0
            var starter = cps[0]
            var lastClass = Int(combiningClass(starter))
            if lastClass != 0 { lastClass = 256 }
            res.append(starter)
            for j in 1..<max(cps.count, 1) {
                let ch = cps[j]
                let cls = Int(combiningClass(ch))
                if let comp = compose(starter, ch), lastClass < cls || lastClass == 0 {
                    res[starterPos] = comp
                    starter = comp
                } else {
                    if cls == 0 { starterPos = res.count; starter = ch }
                    lastClass = cls
                    res.append(ch)
                }
            }
            cps = res
        }
        out.reserveCapacity(out.count + cps.count)
        for c in cps { appendCP(c, &out) }
    }
}
