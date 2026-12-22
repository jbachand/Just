// RegExpProperties.swift — regex Unicode data over Just's own pinned tables (MISC-03, D72).
//
// Implements the `RegExpUnicodeHooks` seam (RegExpUnicodeHooks.swift) on `JustUnicode` / `JustCaseMapping`: property
// escapes `\p{...}` / `\P{...}` (ECMA-262 22.2.2.9 UnicodeMatchProperty / UnicodeMatchPropertyValue, tables 67-69),
// simple case folding for /iu and /iv, the legacy /i Canonicalize, and ID_Start/ID_Continue for group names.
// No Foundation, no `Unicode.Scalar.Properties`: the answers are the checked-in UCD version, on every OS.
//
// Properties of strings (`\p{RGI_Emoji}`, `Basic_Emoji`, ...) are a separate hook, `regExpPropertyOfStrings`: only the
// `v`-mode compiler asks for them, so `/\p{RGI_Emoji}/u` stays a SyntaxError (unknown property).

/// Convert a flat [lo0, hi0, lo1, hi1, ...] list from `JustUnicode` to normalised `CharRange`s.
nonisolated private func regExpRangesFromFlat(_ flat: [UInt32]) -> [CharRange] {
    var out = [CharRange]()
    out.reserveCapacity(flat.count / 2)
    var i = 0
    while i + 1 < flat.count { out.append(CharRange(flat[i], flat[i + 1])); i += 2 }
    return out
}

/// The set a property escape denotes, as a flat range list over 0...0x10FFFF, or nil if `text` is not a valid
/// property expression. `text` is exactly what is written between the braces: `Name` or `Name=Value`.
/// Names and values are matched exactly (case-sensitive, no loose matching), as the spec requires.
nonisolated func regExpPropertyFlat(_ text: String) -> [UInt32]? {
    let u = Array(text.utf8)
    if let eq = u.firstIndex(of: 0x3D) {
        let name = String(decoding: u[..<eq], as: UTF8.self)
        let value = String(decoding: u[(eq + 1)...], as: UTF8.self)
        if name.isEmpty || value.isEmpty { return nil }
        switch name {
        case "General_Category", "gc":
            guard let mask = JustUnicode.generalCategoryMask(named: value) else { return nil }
            return JustUnicode.ranges(forGeneralCategoryMask: mask)
        case "Script", "sc":
            guard let s = JustUnicode.scriptID(named: value) else { return nil }
            return JustUnicode.ranges(forScript: s, extensions: false)
        case "Script_Extensions", "scx":
            guard let s = JustUnicode.scriptID(named: value) else { return nil }
            return JustUnicode.ranges(forScript: s, extensions: true)
        default:
            return nil
        }
    }
    // Lone name: a General_Category value, or a binary property (table 68), or the synthetic Any/ASCII/Assigned.
    switch text {
    case "Any": return [0, 0x10FFFF]
    case "ASCII": return [0, 0x7F]
    case "Assigned": return JustUnicode.complementRanges(JustUnicode.ranges(forGeneralCategoryMask: 1 << UInt32(JustGC.Cn.rawValue)))
    default: break
    }
    if let mask = JustUnicode.generalCategoryMask(named: text) {
        return JustUnicode.ranges(forGeneralCategoryMask: mask)
    }
    if let p = JustUnicode.binaryProperty(named: text) {
        return JustUnicode.ranges(forBinary: p)
    }
    return nil
}

/// `RegExpUnicodeHooks.propertyRanges`: normalised ranges for `\p{text}` (or `\P{text}` when `negate`).
nonisolated func regExpPropertyRanges(_ text: String, negate: Bool) -> [CharRange]? {
    guard var flat = regExpPropertyFlat(text) else { return nil }
    if negate { flat = JustUnicode.complementRanges(flat) }
    return regExpRangesFromFlat(flat)
}

/// Simple case folding scf(c) (CaseFolding.txt C + S): Canonicalize for /iu and /iv.
nonisolated func regExpSimpleCaseFold(_ c: UInt32) -> UInt32 { JustUnicode.simpleFold(c) }

/// Legacy Canonicalize (ES 22.2.2.7.3 without u/v): toUppercase kept only when one code unit and not non-ASCII -> ASCII.
nonisolated func regExpLegacyCanonicalize(_ c: UInt32) -> UInt32 {
    c > 0xFFFF ? c : UInt32(JustUnicode.canonicalizeLegacy(UInt16(truncatingIfNeeded: c)))
}

nonisolated func regExpIsIDStart(_ c: UInt32) -> Bool { JustUnicode.isIDStart(c) }
nonisolated func regExpIsIDContinue(_ c: UInt32) -> Bool { JustUnicode.isIDContinue(c) }

/// `RegExpUnicodeHooks.propertyOfStrings`: the members of a binary property of strings (`Basic_Emoji`,
/// `Emoji_Keycap_Sequence`, `RGI_Emoji_Modifier_Sequence`, `RGI_Emoji_Flag_Sequence`, `RGI_Emoji_Tag_Sequence`,
/// `RGI_Emoji_ZWJ_Sequence`, `RGI_Emoji`), or nil. Lone name only, exact match; no `Name=Value` form exists.
nonisolated func regExpPropertyOfStrings(_ text: String) -> (ranges: [CharRange], strings: [[UInt32]])? {
    guard let i = JustUnicode.stringProperty(named: text) else { return nil }
    let p = JustUnicode.stringPropertyContents(i)
    return (regExpRangesFromFlat(p.ranges), p.strings)
}
