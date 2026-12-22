// CharRange.swift — inclusive code point ranges and set operations (MISC-01).

// MARK: - CharRange
// ============================================================================

/// An inclusive range of Unicode code points [lo, hi].
nonisolated struct CharRange: Equatable {
    var lo: UInt32
    var hi: UInt32

    init(_ lo: UInt32, _ hi: UInt32) {
        self.lo = lo
        self.hi = hi
    }

    init(_ single: UInt32) {
        self.lo = single
        self.hi = single
    }
}

// ============================================================================
// MARK: - CharRange set operations
// ============================================================================

/// Normalise a range list: sort by lo then hi, merge overlapping/adjacent.
nonisolated func crNormalize(_ ranges: [CharRange]) -> [CharRange] {
    guard ranges.count > 1 else { return ranges }
    var sorted = ranges.sorted { $0.lo < $1.lo || ($0.lo == $1.lo && $0.hi < $1.hi) }
    var out = [CharRange]()
    out.reserveCapacity(sorted.count)
    out.append(sorted[0])
    for i in 1 ..< sorted.count {
        let cur = sorted[i]
        if cur.lo <= out[out.count - 1].hi &+ 1 {
            out[out.count - 1].hi = max(out[out.count - 1].hi, cur.hi)
        } else {
            out.append(cur)
        }
    }
    return out
}

/// Add a single code point to a range list.
nonisolated func crAddChar(_ ranges: inout [CharRange], _ c: UInt32) {
    ranges.append(CharRange(c))
}

/// Add an inclusive range [lo, hi] to a range list.
nonisolated func crAddRange(_ ranges: inout [CharRange], _ lo: UInt32, _ hi: UInt32) {
    if lo <= hi {
        ranges.append(CharRange(lo, hi))
    }
}

/// Complement the character class over [0, 0x10FFFF].
nonisolated func crComplement(_ ranges: [CharRange]) -> [CharRange] {
    let norm = crNormalize(ranges)
    var out = [CharRange]()
    var prev: UInt32 = 0
    for r in norm {
        if r.lo > prev {
            out.append(CharRange(prev, r.lo - 1))
        }
        prev = r.hi &+ 1
        if prev == 0 { return out } // wrapped past 0x10FFFF
    }
    if prev <= 0x10FFFF {
        out.append(CharRange(prev, 0x10FFFF))
    }
    return out
}

/// Union of two sorted, normalised range lists.
nonisolated func crUnion(_ a: [CharRange], _ b: [CharRange]) -> [CharRange] {
    var combined = a
    combined.append(contentsOf: b)
    return crNormalize(combined)
}

/// Intersection of two sorted, normalised range lists.
nonisolated func crIntersection(_ a: [CharRange], _ b: [CharRange]) -> [CharRange] {
    let na = crNormalize(a)
    let nb = crNormalize(b)
    var out = [CharRange]()
    var i = 0, j = 0
    while i < na.count && j < nb.count {
        let lo = max(na[i].lo, nb[j].lo)
        let hi = min(na[i].hi, nb[j].hi)
        if lo <= hi {
            out.append(CharRange(lo, hi))
        }
        if na[i].hi < nb[j].hi {
            i += 1
        } else {
            j += 1
        }
    }
    return out
}

/// Subtraction:  a \ b.
nonisolated func crSubtraction(_ a: [CharRange], _ b: [CharRange]) -> [CharRange] {
    return crIntersection(a, crComplement(b))
}

/// Test membership.
nonisolated func crContains(_ ranges: [CharRange], _ c: UInt32) -> Bool {
    // Binary search on a normalised list.
    let norm = ranges // Caller should pass normalised, but tolerate unsorted.
    var lo = 0, hi = norm.count - 1
    while lo <= hi {
        let mid = (lo + hi) / 2
        if c < norm[mid].lo {
            hi = mid - 1
        } else if c > norm[mid].hi {
            lo = mid + 1
        } else {
            return true
        }
    }
    return false
}

// ============================================================================
// MARK: - Character classification helpers
// ============================================================================

/// ECMAScript WhiteSpace + LineTerminator (\s).
nonisolated func lreIsSpace(_ c: UInt32) -> Bool {
    switch c {
    case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680,
         0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
        return true
    default:
        return false
    }
}

/// ECMAScript \w character (word character).
@inline(__always)
nonisolated func lreIsWordChar(_ c: UInt32) -> Bool {
    if c >= 0x61 && c <= 0x7A { return true }   // a-z
    if c >= 0x41 && c <= 0x5A { return true }   // A-Z
    if c >= 0x30 && c <= 0x39 { return true }   // 0-9
    return c == 0x5F                            // _
}

/// WordCharacters(rer) (ECMA-262 22.2.2.9.4): with both `u` (or `v`) and `i`
/// it also contains every character whose canonical value is a basic word
/// character, i.e. U+017F (folds to "s") and U+212A KELVIN SIGN (folds to "k").
@inline(__always)
nonisolated func lreIsWordChar(_ c: UInt32, _ flags: RegExpFlags) -> Bool {
    if lreIsWordChar(c) { return true }
    return (c == 0x017F || c == 0x212A) && flags.isUnicode && flags.contains(.ignoreCase)
}

/// ECMAScript \d character.
nonisolated func lreIsDigit(_ c: UInt32) -> Bool {
    return c >= 0x30 && c <= 0x39
}

/// ECMAScript LineTerminator.
nonisolated func lreIsLineTerminator(_ c: UInt32) -> Bool {
    return c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029
}

