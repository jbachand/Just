// Unicode.swift
// Just: the Unicode property API over the generated tables (D72, MISC-05): ID_Start/ID_Continue and the ECMAScript
// identifier / whitespace classes, General_Category, Script, Script_Extensions, the 50 stored binary properties,
// property-name lookup for \p{...}, and range lists for the regex compiler. Pure Swift, no Foundation, no
// Unicode.Scalar.Properties: the answers do not depend on the OS. Code points are UInt32; anything above
// U+10FFFF behaves as unassigned (Cn, Unknown script, no properties).

/// General_Category values. The raw value is ICU's UCharCategory order, the order of the generated table.
nonisolated enum JustGC: UInt8 {
    case Cn = 0, Lu, Ll, Lt, Lm, Lo, Mn, Me, Mc, Nd, Nl, No, Zs, Zl, Zp, Cc, Cf, Co, Cs, Pd, Ps, Pe, Pc, Po, Sm, Sc, Sk, So, Pi, Pf
    static let count = 30
}

nonisolated enum JustUnicode {
    static var unicodeVersion: String { JustUCDData.unicodeVersion }
    static let maxCodePoint: UInt32 = 0x10FFFF

    // MARK: Per-code-point lookups

    @inline(__always) static func flags(_ c: UInt32) -> UInt64 {
        c > maxCodePoint ? 0 : justUCD.recFlags[justUCD.record(c)]
    }

    @inline(__always) static func hasProperty(_ c: UInt32, _ p: JustBinaryProp) -> Bool {
        (flags(c) >> UInt64(p.rawValue)) & 1 != 0
    }

    @inline(__always) static func generalCategory(_ c: UInt32) -> JustGC {
        c > maxCodePoint ? .Cn : JustGC(rawValue: justUCD.recGC[justUCD.record(c)])!
    }

    /// Script id (index into `scriptName`).
    @inline(__always) static func script(_ c: UInt32) -> UInt8 {
        c > maxCodePoint ? UInt8(JustUCDData.unknownScript) : justUCD.recScript[justUCD.record(c)]
    }

    @inline(__always) static func combiningClass(_ c: UInt32) -> UInt8 {
        c > maxCodePoint ? 0 : justUCD.recCCC[justUCD.record(c)]
    }

    /// Script_Extensions membership: is `s` in scx(c)? (scx(c) = {Script(c)} when c has no explicit entry.)
    static func hasScriptExtension(_ c: UInt32, _ s: UInt8) -> Bool {
        guard c <= maxCodePoint else { return false }
        let t = justUCD
        var lo = 0, hi = t.scxCount - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let r = t.scxRanges + mid * 3
            if c < r[0] { hi = mid - 1 } else if c > r[1] { lo = mid + 1 } else {
                let p = t.scxPool + Int(r[2])
                for i in 0..<Int(p[0]) where p[1 + i] == s { return true }
                return false
            }
        }
        return t.recScript[t.record(c)] == s
    }

    static var scriptCount: Int { JustUCDData.scriptNames.count }

    /// Long name of a script id.
    static func scriptName(_ s: UInt8) -> String {
        let n = JustUCDData.scriptNames[Int(s)]
        return String(n.split(separator: "|")[0])
    }

    // MARK: Identifier and whitespace classes (ECMA-262 §12.7, §12.2, §12.3)

    /// UnicodeIDStart: ID_Start.
    @inline(__always) static func isIDStart(_ c: UInt32) -> Bool {
        if c < 128 { return (c | 0x20) &- 97 < 26 }
        return hasProperty(c, .idStart)
    }

    /// UnicodeIDContinue: ID_Continue.
    @inline(__always) static func isIDContinue(_ c: UInt32) -> Bool {
        if c < 128 { return (c | 0x20) &- 97 < 26 || c &- 48 < 10 || c == 95 }
        return hasProperty(c, .idContinue)
    }

    /// IdentifierStartChar: ID_Start | $ | _
    @inline(__always) static func isIdentifierStart(_ c: UInt32) -> Bool {
        if c < 128 { return (c | 0x20) &- 97 < 26 || c == 36 || c == 95 }
        return hasProperty(c, .idStart)
    }

    /// IdentifierPartChar: ID_Continue | $ | ZWNJ | ZWJ
    @inline(__always) static func isIdentifierPart(_ c: UInt32) -> Bool {
        if c < 128 { return (c | 0x20) &- 97 < 26 || c &- 48 < 10 || c == 36 || c == 95 }
        return c == 0x200C || c == 0x200D || hasProperty(c, .idContinue)
    }

    /// WhiteSpace: TAB VT FF SP NBSP ZWNBSP and Zs.
    static func isWhiteSpace(_ c: UInt32) -> Bool {
        if c < 128 { return c == 32 || c == 9 || c == 11 || c == 12 }
        return c == 0xA0 || c == 0xFEFF || generalCategory(c) == .Zs
    }

    @inline(__always) static func isLineTerminator(_ c: UInt32) -> Bool {
        c == 10 || c == 13 || c == 0x2028 || c == 0x2029
    }

    // MARK: Property names for \p{...} and \P{...}

    /// Name matching is exact (case-sensitive), as the spec requires.
    private static func matches(_ entry: String, _ name: String) -> Bool {
        for part in entry.split(separator: "|") where part == name { return true }
        return false
    }

    /// General_Category value or group: a mask with bit `gc.rawValue` set for each member.
    /// Accepts `gc=`-less names only (the caller strips `General_Category=`/`gc=`).
    static func generalCategoryMask(named name: String) -> UInt32? {
        func m(_ cs: JustGC...) -> UInt32 { cs.reduce(0) { $0 | (1 << UInt32($1.rawValue)) } }
        switch name {
        case "Cn", "Unassigned": return m(.Cn)
        case "Lu", "Uppercase_Letter": return m(.Lu)
        case "Ll", "Lowercase_Letter": return m(.Ll)
        case "Lt", "Titlecase_Letter": return m(.Lt)
        case "LC", "Cased_Letter": return m(.Lu, .Ll, .Lt)
        case "Lm", "Modifier_Letter": return m(.Lm)
        case "Lo", "Other_Letter": return m(.Lo)
        case "L", "Letter": return m(.Lu, .Ll, .Lt, .Lm, .Lo)
        case "Mn", "Nonspacing_Mark": return m(.Mn)
        case "Mc", "Spacing_Mark": return m(.Mc)
        case "Me", "Enclosing_Mark": return m(.Me)
        case "M", "Mark", "Combining_Mark": return m(.Mn, .Mc, .Me)
        case "Nd", "Decimal_Number", "digit": return m(.Nd)
        case "Nl", "Letter_Number": return m(.Nl)
        case "No", "Other_Number": return m(.No)
        case "N", "Number": return m(.Nd, .Nl, .No)
        case "Pc", "Connector_Punctuation": return m(.Pc)
        case "Pd", "Dash_Punctuation": return m(.Pd)
        case "Ps", "Open_Punctuation": return m(.Ps)
        case "Pe", "Close_Punctuation": return m(.Pe)
        case "Pi", "Initial_Punctuation": return m(.Pi)
        case "Pf", "Final_Punctuation": return m(.Pf)
        case "Po", "Other_Punctuation": return m(.Po)
        case "P", "Punctuation", "punct": return m(.Pc, .Pd, .Ps, .Pe, .Pi, .Pf, .Po)
        case "Sm", "Math_Symbol": return m(.Sm)
        case "Sc", "Currency_Symbol": return m(.Sc)
        case "Sk", "Modifier_Symbol": return m(.Sk)
        case "So", "Other_Symbol": return m(.So)
        case "S", "Symbol": return m(.Sm, .Sc, .Sk, .So)
        case "Zs", "Space_Separator": return m(.Zs)
        case "Zl", "Line_Separator": return m(.Zl)
        case "Zp", "Paragraph_Separator": return m(.Zp)
        case "Z", "Separator": return m(.Zs, .Zl, .Zp)
        case "Cc", "Control", "cntrl": return m(.Cc)
        case "Cf", "Format": return m(.Cf)
        case "Cs", "Surrogate": return m(.Cs)
        case "Co", "Private_Use": return m(.Co)
        case "C", "Other": return m(.Cc, .Cf, .Cs, .Co, .Cn)
        default: return nil
        }
    }

    /// Script id for a long, short or extra alias (Script= and Script_Extensions= values).
    static func scriptID(named name: String) -> UInt8? {
        for (i, e) in JustUCDData.scriptNames.enumerated() where matches(e, name) { return UInt8(i) }
        return nil
    }

    /// One of the 50 stored binary properties by long name or alias. (`Any`, `ASCII`, `Assigned` are synthetic:
    /// the regex layer builds them from `anyRanges`, `[0, 0x7F]`, and the complement of `Cn`.)
    static func binaryProperty(named name: String) -> JustBinaryProp? {
        for (i, e) in JustUCDData.binaryNames.enumerated() where matches(e, name) { return JustBinaryProp(rawValue: UInt8(i)) }
        return nil
    }

    // MARK: Properties of strings (ECMA-262 table "Binary Unicode properties of strings"; `v`-mode regexes only)

    /// Index of a property of strings by exact name: 0..<6 the stored ones, 6 = RGI_Emoji (their union). Each has
    /// one name only (UTS #51: the short name is the long name).
    static func stringProperty(named name: String) -> Int? {
        if name == "RGI_Emoji" { return JustUCDData.stringPropNames.count }
        return JustUCDData.stringPropNames.firstIndex(of: name)
    }

    /// The members of a property of strings: lone code points as a flat sorted merged range list, and every
    /// sequence of two or more code points.
    static func stringPropertyContents(_ i: Int) -> (ranges: [UInt32], strings: [[UInt32]]) {
        let n = JustUCDData.stringPropNames.count
        if i == n {
            var ranges: [UInt32] = [], strings: [[UInt32]] = []
            for k in 0..<n { let p = stringPropertyContents(k); ranges = unionRanges(ranges, p.ranges); strings += p.strings }
            return (ranges, strings)
        }
        let t = justUCD
        let e = t.strPropIndex + i * 4
        var ranges: [UInt32] = []
        ranges.reserveCapacity(Int(e[1]) * 2)
        for k in 0..<Int(e[1]) * 2 { ranges.append(t.strPropRanges[Int(e[0]) + k]) }
        var strings: [[UInt32]] = []
        strings.reserveCapacity(Int(e[3]))
        var p = t.strPropPool + Int(e[2])
        for _ in 0..<Int(e[3]) {
            let len = Int(p[0])
            strings.append(Array(UnsafeBufferPointer(start: p + 1, count: len)))
            p += 1 + len
        }
        return (ranges, strings)
    }

    // MARK: Range lists (flat [lo0, hi0, lo1, hi1, ...], sorted, merged, inclusive) for the regex compiler

    /// Ranges of code points whose record satisfies `pred` (one call per distinct record, cached).
    private static func scanRanges(_ pred: (Int) -> Bool) -> [UInt32] {
        let t = justUCD
        let nrec = JustUCDData.n_recFlags
        var ok = [Bool](repeating: false, count: nrec)
        for r in 0..<nrec { ok[r] = pred(r) }
        // Per block: 0 = all false, 1 = all true, 2 = mixed (decided once per distinct block id).
        var blockKind = [UInt8](repeating: 255, count: JustUCDData.n_stage2 / 128)
        var out: [UInt32] = []
        var start: UInt32? = nil
        func close(_ end: UInt32) { if let s = start { out.append(s); out.append(end); start = nil } }
        for b in 0..<(0x110000 >> 7) {
            let id = Int(t.stage1[b])
            if blockKind[id] == 255 {
                var any = false, all = true
                for i in 0..<128 { if ok[Int(t.stage2[id << 7 | i])] { any = true } else { all = false } }
                blockKind[id] = all ? 1 : (any ? 2 : 0)
            }
            let base = UInt32(b << 7)
            switch blockKind[id] {
            case 0: close(base &- 1)
            case 1: if start == nil { start = base }
            default:
                for i in 0..<128 {
                    if ok[Int(t.stage2[id << 7 | i])] { if start == nil { start = base + UInt32(i) } }
                    else { close(base + UInt32(i) &- 1) }
                }
            }
        }
        close(0x10FFFF)
        return out
    }

    static func ranges(forBinary p: JustBinaryProp) -> [UInt32] {
        let bit = UInt64(1) << UInt64(p.rawValue)
        return scanRanges { justUCD.recFlags[$0] & bit != 0 }
    }

    static func ranges(forGeneralCategoryMask mask: UInt32) -> [UInt32] {
        scanRanges { mask & (1 << UInt32(justUCD.recGC[$0])) != 0 }
    }

    /// `Script=s` (extensions false) or `Script_Extensions=s` (true).
    static func ranges(forScript s: UInt8, extensions: Bool) -> [UInt32] {
        let base = scanRanges { justUCD.recScript[$0] == s }
        if !extensions { return base }
        let t = justUCD
        // scx(c) = explicit set where one exists, else {Script(c)}: drop base cps covered by an explicit entry,
        // then add the explicit ranges whose set contains s.
        var covered: [UInt32] = []
        var add: [UInt32] = []
        for i in 0..<t.scxCount {
            let r = t.scxRanges + i * 3
            covered.append(r[0]); covered.append(r[1])
            let p = t.scxPool + Int(r[2])
            for k in 0..<Int(p[0]) where p[1 + k] == s { add.append(r[0]); add.append(r[1]) }
        }
        return unionRanges(subtractRanges(base, covered), add)
    }

    /// a - b for sorted merged flat range lists.
    static func subtractRanges(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var out: [UInt32] = []
        var j = 0
        var i = 0
        while i < a.count {
            var lo = a[i]
            let hi = a[i + 1]
            while j < b.count && b[j + 1] < lo { j += 2 }
            var k = j
            var consumed = false
            while k < b.count && b[k] <= hi {
                if b[k] > lo { out.append(lo); out.append(b[k] - 1) }
                if b[k + 1] >= hi { consumed = true; break }
                lo = b[k + 1] + 1
                k += 2
            }
            if !consumed { out.append(lo); out.append(hi) }
            i += 2
        }
        return out
    }

    /// a | b for sorted flat range lists; the result is sorted and merged.
    static func unionRanges(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var pairs: [(UInt32, UInt32)] = []
        var i = 0
        while i < a.count { pairs.append((a[i], a[i + 1])); i += 2 }
        i = 0
        while i < b.count { pairs.append((b[i], b[i + 1])); i += 2 }
        pairs.sort { $0.0 < $1.0 }
        var out: [UInt32] = []
        for (lo, hi) in pairs {
            if out.count >= 2 && lo <= out[out.count - 1] &+ 1 { if hi > out[out.count - 1] { out[out.count - 1] = hi } }
            else { out.append(lo); out.append(hi) }
        }
        return out
    }

    /// Complement of a sorted merged flat range list over 0...0x10FFFF.
    static func complementRanges(_ a: [UInt32]) -> [UInt32] {
        var out: [UInt32] = []
        var next: UInt32 = 0
        var i = 0
        while i < a.count {
            if a[i] > next { out.append(next); out.append(a[i] - 1) }
            next = a[i + 1] + 1
            i += 2
        }
        if next <= 0x10FFFF { out.append(next); out.append(0x10FFFF) }
        return out
    }
}
