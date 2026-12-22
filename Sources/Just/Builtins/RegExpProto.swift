// RegExpProto.swift — BLT-30: RegExp.prototype accessors and methods other than exec/test: the flag getters
// (22.2.6.x), `source` with EscapeRegExpPattern as jsc writes it, `flags`, toString, Annex B compile, and the
// RegExp.escape static (ES2025). Texts: probes rt.re.*, tmpl.reProtoGetter.* (Scripts/just_jsc_probes.js).

import Foundation

// MARK: - Texts (templates captured by tmpl.reProtoGetter.*)

/// "The RegExp.prototype.<name> getter can only be called on a RegExp object"
nonisolated func justJscRegExpProtoGetterText(_ name: String) -> String {
    "The RegExp.prototype.\(name) getter can only be called on a RegExp object"
}

nonisolated func justRegExpFlagName(_ bit: UInt32) -> String {
    switch bit {
    case JustRegExpFlag.hasIndices: return "hasIndices"
    case JustRegExpFlag.global: return "global"
    case JustRegExpFlag.ignoreCase: return "ignoreCase"
    case JustRegExpFlag.multiline: return "multiline"
    case JustRegExpFlag.dotAll: return "dotAll"
    case JustRegExpFlag.unicode: return "unicode"
    case JustRegExpFlag.unicodeSets: return "unicodeSets"
    default: return "sticky"
    }
}

// MARK: - Flag getters / source / flags

/// get RegExp.prototype.<flag> (magic = JustRegExpFlag bit): RegExpHasFlag.
nonisolated let justRegExpFlagGetter: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    let bit = UInt32(UInt16(bitPattern: justMagic(callee)))
    if let o = justRegExpObject(t) { return JustValue.bool(justRegExpRecord(o).pointee.flagBits & bit != 0).bits }
    if t.isObj && t.objPtr == justIntrinsicObject(h, .regexpProto) { return JustValue.undefined.bits }
    return justThrow(h, .typeError, justJscRegExpProtoGetterText(justRegExpFlagName(bit))).bits
}

/// get RegExp.prototype.source.
nonisolated let justRegExpSourceGetter: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    if let o = justRegExpObject(t) { return justRegExpEscapePattern(h, justRegExpRecord(o).pointee.source).bits }
    if t.isObj && t.objPtr == justIntrinsicObject(h, .regexpProto) { return justNewStringASCII(h, "(?:)").bits }
    return justThrow(h, .typeError, justJscRegExpProtoGetterText("source")).bits
}

/// EscapeRegExpPattern as jsc writes it (probed): "(?:)" for an empty pattern; a "/" neither escaped nor in a class
/// becomes "\/"; line terminators become "\n" "\r" " " " " (an escaped one loses its backslash: the
/// escape is rewritten, not doubled). `p` borrowed; owned result (the same cell when nothing changes).
nonisolated func justRegExpEscapePattern(_ h: JustHeapPtr, _ p: JustValue) -> JustValue {
    let u = justStringCellUnits(p.strPtr)
    if u.count == 0 { return justNewStringASCII(h, "(?:)") }
    var need = false
    for i in 0..<u.count {
        let c = u[i]
        if c == 0x2F || c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029 { need = true; break }
    }
    if !need { return justDupped(p) }
    var b = JustStringBuilder(h, capacity: u.count + 8)
    var inClass = false, escaped = false
    for i in 0..<u.count {
        let c = u[i]
        switch c {
        case 0x0A, 0x0D, 0x2028, 0x2029:
            if !escaped { b.append(unit: 0x5C) }
            switch c {
            case 0x0A: b.append(unit: 0x6E)
            case 0x0D: b.append(unit: 0x72)
            case 0x2028: b.append(ascii: "u2028")
            default: b.append(ascii: "u2029")
            }
            escaped = false
            continue
        case 0x2F where !escaped && !inClass:
            b.append(unit: 0x5C); b.append(unit: 0x2F)
            continue
        default: break
        }
        b.append(unit: c)
        if escaped { escaped = false; continue }
        if c == 0x5C { escaped = true } else if c == 0x5B { inClass = true } else if c == 0x5D { inClass = false }
    }
    return b.finish()
}

/// get RegExp.prototype.flags (ES 22.2.6.4): one Get + ToBoolean per flag, in "dgimsuvy" order.
nonisolated let justRegExpFlagsGetter: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    guard t.isObj else { return justThrow(h, .typeError, .regexpFlagsThis).bits }
    let atoms: (JustAtom, JustAtom, JustAtom, JustAtom, JustAtom, JustAtom, JustAtom, JustAtom) =
        (JA.hasIndices, JA.global, JA.ignoreCase, JA.multiline, JA.dotAll, JA.unicode, JA.unicodeSets, JA.sticky)
    var bits: UInt32 = 0
    var ok = true
    withUnsafeBytes(of: atoms) { raw in
        let a = raw.bindMemory(to: JustAtom.self)
        for i in 0..<8 {
            let v = justGet(h, t.objPtr, a[i])
            if v.isException { ok = false; return }
            if justToBoolean(v) { bits |= 1 << UInt32(i) }
            justFree(h, v)
        }
    }
    if !ok { return JustValue.exception.bits }
    return justRegExpFlagsString(h, bits).bits     // bit i = i-th letter of "dgimsuvy" (JustRegExpFlag order)
}

/// RegExp.prototype.toString (ES 22.2.6.17): "/" + ToString(R.source) + "/" + ToString(R.flags).
nonisolated let justRegExpToString: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    guard t.isObj else { return justThrow(h, .typeError, .genericTypeError).bits }
    let sv = justGet(h, t.objPtr, JA.source)
    if sv.isException { return sv.bits }
    let s = justToString(h, sv); justFree(h, sv)
    if s.isException { return s.bits }
    let fv = justGet(h, t.objPtr, JA.flags)
    if fv.isException { justFree(h, s); return fv.bits }
    let f = justToString(h, fv); justFree(h, fv)
    if f.isException { justFree(h, s); return f.bits }
    var b = JustStringBuilder(h, capacity: justStringLength(s) + justStringLength(f) + 2)
    b.append(unit: 0x2F); b.append(string: s); b.append(unit: 0x2F); b.append(string: f)
    justFree(h, s); justFree(h, f)
    return b.finish().bits
}

// MARK: - compile (Annex B.2.4.1)

nonisolated let justRegExpCompileMethod: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justRegExpObject(JustValue(bits: this)) else { return justThrow(h, .typeError, .genericTypeError).bits }
    // Legacy RegExp features require the receiver's creation realm to match the builtin's current realm.
    guard o.pointee.realm == h.pointee.realmIndex else {
        return justThrow(h, .typeError, "RegExp.prototype.compile function's Realm must be the same to |this| RegExp object").bits
    }
    if o.pointee.b & JustRegExpWord.legacyDisabled != 0 { return justThrow(h, .typeError, .regexpLegacyDisabled).bits }
    let pattern = justArg(argv, argc, 0), flags = justArg(argv, argc, 1)
    let ok: Bool
    if let src = justRegExpObject(pattern) {
        if !flags.isUndefined { return justThrow(h, .typeError, .regexpCompileFlags).bits }
        let rec = justRegExpRecord(src)
        let p = justDupped(rec.pointee.source)          // `src` may be `o`: keep the inputs alive across the reset
        let bits = rec.pointee.flagBits
        ok = justRegExpReset(h, o, source: p, bits: bits)
    } else {
        ok = justRegExpInitialize(h, o, pattern, flags)
    }
    if !ok || !justRegExpSetLastIndex(h, o, 0) { return JustValue.exception.bits }
    return justDupped(JustValue(bits: this)).bits
}

// MARK: - RegExp.escape (ES2025 22.2.5.1)

@inline(__always) nonisolated private func justHexDigit(_ d: UInt32) -> UInt16 { UInt16(d < 10 ? 0x30 + d : 0x57 + d) }

nonisolated let justRegExpEscape: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justArg(argv, argc, 0)
    guard s.isString else { return justThrow(h, .typeError, .regexpEscapeNotString).bits }
    let u = justStringCellUnits(s.strPtr)
    var b = JustStringBuilder(h, capacity: u.count + 8)
    func hex2(_ c: UInt32) { b.append(unit: 0x5C); b.append(unit: 0x78); b.append(unit: justHexDigit(c >> 4)); b.append(unit: justHexDigit(c & 15)) }
    func hex4(_ c: UInt32) {
        b.append(unit: 0x5C); b.append(unit: 0x75)
        for sh in stride(from: 12, through: 0, by: -4) { b.append(unit: justHexDigit((c >> UInt32(sh)) & 15)) }
    }
    var i = 0
    while i < u.count {
        var c = UInt32(u[i]); var w = 1
        if c >= 0xD800 && c <= 0xDBFF && i + 1 < u.count, u[i + 1] >= 0xDC00 && u[i + 1] <= 0xDFFF {
            c = 0x10000 + ((c - 0xD800) << 10) + (UInt32(u[i + 1]) - 0xDC00); w = 2
        }
        defer { i += w }
        if i == 0 && ((c >= 0x30 && c <= 0x39) || ((c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A)) { hex2(c); continue }
        switch c {
        case 0x5E, 0x24, 0x5C, 0x2E, 0x2A, 0x2B, 0x3F, 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x7C, 0x2F:
            b.append(unit: 0x5C); b.append(unit: UInt16(c)); continue
        case 0x09: b.append(ascii: "\\t"); continue
        case 0x0A: b.append(ascii: "\\n"); continue
        case 0x0B: b.append(ascii: "\\v"); continue
        case 0x0C: b.append(ascii: "\\f"); continue
        case 0x0D: b.append(ascii: "\\r"); continue
        case 0x2C, 0x2D, 0x3D, 0x3C, 0x3E, 0x23, 0x26, 0x21, 0x25, 0x3A, 0x3B, 0x40, 0x7E, 0x27, 0x60, 0x22:
            hex2(c); continue
        default: break
        }
        if JustUnicode.isWhiteSpace(c) || JustUnicode.isLineTerminator(c) || (c >= 0xD800 && c <= 0xDFFF) {
            if c <= 0xFF { hex2(c) } else { hex4(c) }      // (a supplementary code point is never whitespace)
            continue
        }
        if w == 2 { b.append(codePoint: c) } else { b.append(unit: UInt16(c)) }
    }
    return b.finish().bits
}
