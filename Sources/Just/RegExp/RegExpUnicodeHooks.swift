// RegExpUnicodeHooks.swift — the seam between the regex engine and Unicode data (MISC-02/MISC-03).
//
// The compiler and VM never touch Unicode tables directly. The hooks are backed by `RegExpProperties.swift` over
// the pinned MISC-05 tables (D72); the case canonicalisation tables below are built lazily from the hooks on first
// use and live for the process.

/// Non-capturing function pointers; plain data, no existentials.
nonisolated struct RegExpUnicodeHooks {
    /// Simple case folding scf(c) (CaseFolding.txt, status C + S). Used by u/v + i.
    var simpleCaseFold: (UInt32) -> UInt32
    /// Legacy Canonicalize (toUppercase when it is a single UTF-16 unit and does not map non-ASCII to ASCII).
    var legacyCanonicalize: (UInt32) -> UInt32
    /// `\p{name}` / `\P{name}` / `\p{Name=Value}`: the normalised range list, or nil for an unknown property.
    /// The string is the text between the braces exactly as written (`Name` or `Name=Value`); `negate` is true for `\P`.
    /// ID_Start / ID_Continue for non-ASCII characters (capture group names).
    var isIDStart: (UInt32) -> Bool
    var isIDContinue: (UInt32) -> Bool
    var propertyRanges: (String, Bool) -> [CharRange]?
    /// `v` mode only: `\p{name}` for a binary property of strings (lone code points + sequences), or nil.
    var propertyOfStrings: (String) -> (ranges: [CharRange], strings: [[UInt32]])?
}

nonisolated(unsafe) var regExpUnicodeHooks = RegExpUnicodeHooks(
    simpleCaseFold: { regExpSimpleCaseFold($0) },
    legacyCanonicalize: { regExpLegacyCanonicalize($0) },
    isIDStart: { regExpIsIDStart($0) },
    isIDContinue: { regExpIsIDContinue($0) },
    propertyRanges: { regExpPropertyRanges($0, negate: $1) },
    propertyOfStrings: { regExpPropertyOfStrings($0) })

/// Canonicalisation tables for one mode (ECMA-262 22.2.2.7.3). Built lazily on first use of a
/// case-insensitive regexp and kept for the life of the process. The VM reads them through `RegExpCaseView`
/// (plain pointers, no ARC).
nonisolated final class LRECaseTables {
    /// Canonical value of every BMP code point (legacy mode: of every code unit).
    let bmp: UnsafeMutablePointer<UInt16>
    /// Supplementary-plane entries whose canonical value differs (unicode mode only), sorted by key.
    let suppKeys: UnsafeMutablePointer<UInt32>
    let suppVals: UnsafeMutablePointer<UInt32>
    let suppCount: Int
    /// Every code point whose canonical value differs from itself, sorted, paired with that canonical value.
    let changed: [(UInt32, UInt32)]
    /// `changed` as a normalised range list.
    let changedRanges: [CharRange]

    nonisolated(unsafe) static let unicode = LRECaseTables(unicode: true)
    nonisolated(unsafe) static let legacy = LRECaseTables(unicode: false)

    static func forFlags(_ flags: RegExpFlags) -> LRECaseTables {
        return flags.isUnicode ? unicode : legacy
    }

    var view: RegExpCaseView {
        RegExpCaseView(bmp: UnsafePointer(bmp), suppKeys: UnsafePointer(suppKeys),
                       suppVals: UnsafePointer(suppVals), suppCount: suppCount)
    }

    private init(unicode: Bool) {
        let h = regExpUnicodeHooks
        bmp = UnsafeMutablePointer<UInt16>.allocate(capacity: 0x10000)
        var changed = [(UInt32, UInt32)]()
        var supp = [(UInt32, UInt32)]()
        for c in UInt32(0) ..< 0x10000 {
            let k = unicode ? h.simpleCaseFold(c) : h.legacyCanonicalize(c)
            bmp[Int(c)] = UInt16(truncatingIfNeeded: k)
            if k != c { changed.append((c, k)) }
        }
        if unicode {
            // Every cased supplementary character is in plane 1 (Deseret, Osage, Vithkuqi, Old Hungarian, Garay,
            // Warang Citi, Medefaidrin, Adlam).
            for c in UInt32(0x10000) ..< 0x20000 {
                let k = h.simpleCaseFold(c)
                if k != c { changed.append((c, k)); supp.append((c, k)) }
            }
        }
        var ranges = [CharRange]()
        for (c, _) in changed {
            if let last = ranges.last, last.hi &+ 1 == c {
                ranges[ranges.count - 1].hi = c
            } else {
                ranges.append(CharRange(c))
            }
        }
        self.changed = changed
        self.changedRanges = ranges
        suppCount = supp.count
        suppKeys = UnsafeMutablePointer<UInt32>.allocate(capacity: max(1, supp.count))
        suppVals = UnsafeMutablePointer<UInt32>.allocate(capacity: max(1, supp.count))
        for (i, e) in supp.enumerated() { suppKeys[i] = e.0; suppVals[i] = e.1 }
    }

    func canonicalize(_ c: UInt32) -> UInt32 { view.canonicalize(c) }

    /// The set { Canonicalize(c) : c in ranges } for a normalised range list.
    func canonicalizeSet(_ ranges: [CharRange]) -> [CharRange] {
        guard !ranges.isEmpty else { return ranges }
        var mapped = [CharRange]()
        var ri = 0
        for (c, k) in changed {
            while ri < ranges.count && ranges[ri].hi < c { ri += 1 }
            if ri == ranges.count { break }
            if ranges[ri].lo <= c { mapped.append(CharRange(k)) }
        }
        if mapped.isEmpty { return ranges }
        return crUnion(crSubtraction(ranges, changedRanges), crNormalize(mapped))
    }
}

/// Borrowed pointers into a `LRECaseTables` (which is immortal). Copyable, no ARC.
nonisolated struct RegExpCaseView {
    let bmp: UnsafePointer<UInt16>
    let suppKeys: UnsafePointer<UInt32>
    let suppVals: UnsafePointer<UInt32>
    let suppCount: Int

    @inline(__always)
    func canonicalize(_ c: UInt32) -> UInt32 {
        if c < 0x10000 { return UInt32(bmp[Int(c)]) }
        var lo = 0, hi = suppCount - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let k = suppKeys[mid]
            if k == c { return suppVals[mid] }
            if k < c { lo = mid + 1 } else { hi = mid - 1 }
        }
        return c
    }
}

/// Canonicalize(rer, ch) for the given flags.
nonisolated func lreCanonicalizeChar(_ c: UInt32, _ flags: RegExpFlags) -> UInt32 {
    return LRECaseTables.forFlags(flags).canonicalize(c)
}
