// RegExp.swift — BLT-30: the RegExp object over the Just regex compiler/VM (Sources/Just/RegExp): flags, the
// per-realm state (matcher scratch + legacy statics), RegExpAlloc / RegExpInitialize, the constructor, the regex
// literal hook, the family rows. Methods: RegExpExec.swift (exec, test, RegExpBuiltinExec, match arrays),
// RegExpProto.swift (flag getters, source, flags, toString, compile, RegExp.escape), RegExpLegacy.swift (RegExp.$1 …).
// The @@match/@@matchAll/@@replace/@@search/@@split methods and %RegExpStringIteratorPrototype%: RegExpSymbols.swift (BLT-31).
//
// Instances: class `.regexp`, word a = JustRegExpRecord* (CORE-05, Payloads.swift: source + canonical flags text,
// owned; malloc'd compiled program), word b bit 0 = [[LegacyFeaturesEnabled]] is FALSE (subclass instances, Annex B
// legacy proposal; 0 = enabled, so literals need nothing). Own `lastIndex` {W} is defined first, so it sits in
// slot 0 of every instance shape (fast read/write, RegExpExec.swift).
// Texts are JSC's (probes rt.re.*, tmpl.reLegacyGetter.*, tmpl.reProtoGetter.* in Scripts/just_jsc_probes.js).
// Order of observable steps follows the spec (RegExpAlloc's `prototype` read before ToString(pattern)); jsc reads
// `prototype` last.

import Foundation

// MARK: - Flags

/// Canonical flag letters in `flags` order (d g i m s u v y) and their JustRegExpFlag bits.
nonisolated let justRegExpFlagLetters: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
    (0x64, 0x67, 0x69, 0x6D, 0x73, 0x75, 0x76, 0x79)

@inline(__always) nonisolated func justRegExpFlagBit(_ c: UInt16) -> UInt32 {
    switch c {
    case 0x64: return JustRegExpFlag.hasIndices
    case 0x67: return JustRegExpFlag.global
    case 0x69: return JustRegExpFlag.ignoreCase
    case 0x6D: return JustRegExpFlag.multiline
    case 0x73: return JustRegExpFlag.dotAll
    case 0x75: return JustRegExpFlag.unicode
    case 0x76: return JustRegExpFlag.unicodeSets
    case 0x79: return JustRegExpFlag.sticky
    default: return 0
    }
}

/// The flag bits of a flags string (borrowed), nil when a letter is unknown or repeated, or u and v are both set.
nonisolated func justRegExpParseFlags(_ s: JustValue) -> UInt32? {
    let u = justStringCellUnits(s.strPtr)
    var bits: UInt32 = 0
    var i = 0
    while i < u.count {
        let b = justRegExpFlagBit(u[i])
        if b == 0 || bits & b != 0 { return nil }
        bits |= b
        i &+= 1
    }
    if bits & JustRegExpFlag.unicode != 0 && bits & JustRegExpFlag.unicodeSets != 0 { return nil }
    return bits
}

/// The canonical flags string of `bits` (owned).
nonisolated func justRegExpFlagsString(_ h: JustHeapPtr, _ bits: UInt32) -> JustValue {
    if bits == 0 { return justEmptyString(h) }
    var buf: (UInt64) = 0
    return withUnsafeMutableBytes(of: &buf) { raw -> JustValue in
        let p = raw.bindMemory(to: UInt8.self).baseAddress!
        var n = 0
        withUnsafeBytes(of: justRegExpFlagLetters) { l in
            for i in 0..<8 where bits & (1 << UInt32(i)) != 0 { p[n] = l[i]; n += 1 }
        }
        return justNewStringLatin1(h, p, n)
    }
}

/// The regex compiler's flag set for JustRegExpFlag bits.
nonisolated func justRegExpCompilerFlags(_ bits: UInt32) -> RegExpFlags {
    var f: RegExpFlags = []
    if bits & JustRegExpFlag.hasIndices != 0 { f.insert(.hasIndices) }
    if bits & JustRegExpFlag.global != 0 { f.insert(.global) }
    if bits & JustRegExpFlag.ignoreCase != 0 { f.insert(.ignoreCase) }
    if bits & JustRegExpFlag.multiline != 0 { f.insert(.multiline) }
    if bits & JustRegExpFlag.dotAll != 0 { f.insert(.dotAll) }
    if bits & JustRegExpFlag.unicode != 0 { f.insert(.unicode) }
    if bits & JustRegExpFlag.unicodeSets != 0 { f.insert(.unicodeSets) }
    if bits & JustRegExpFlag.sticky != 0 { f.insert(.sticky) }
    return f
}

/// `v` is a RegExp instance (has [[RegExpMatcher]]); borrowed pointer.
@inline(__always) nonisolated func justRegExpObject(_ v: JustValue) -> UnsafeMutablePointer<JustObject>? {
    v.isObj && v.objPtr.pointee.classID == JustClass.regexp.rawValue ? v.objPtr : nil
}

/// Object word b of a RegExp instance: bit 0 = legacy features disabled.
nonisolated enum JustRegExpWord { static let legacyDisabled: UInt64 = 1 }

// MARK: - Per-realm state (realm.regexpCache)

/// Matcher scratch shared by every exec in the realm, and the legacy RegExp statics (RegExpLegacy.swift).
/// Created on first use; freed by `justRegExpRealmFree` (realm destroy / heap destroy).
nonisolated struct JustRegExpRealmState {
    var scratch: RegExpScratch
    var matchShape: UnsafeMutablePointer<JustShape>? = nil
    /// RegExp.input / RegExp.$_ (owned string or .undefined = "").
    var input: JustValue
    /// The subject of the last successful match (owned string or .undefined = no match yet).
    var subject: JustValue
    /// (start, end) code-unit pairs: [0] the match, [1...9] $1..$9, [10] lastParen; -1 = did not participate.
    var caps: (Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32,
               Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32)
    var multiline: Bool
}

nonisolated func justRegExpRealmState(_ h: JustHeapPtr) -> UnsafeMutablePointer<JustRegExpRealmState> {
    let r = h.pointee.realm
    if let p = r.pointee.regexpCache { return p.assumingMemoryBound(to: JustRegExpRealmState.self) }
    let p = UnsafeMutablePointer<JustRegExpRealmState>.allocate(capacity: 1)
    p.initialize(to: JustRegExpRealmState(scratch: RegExpScratch(), input: .undefined, subject: .undefined,
                                          caps: (-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1),
                                          multiline: false))
    r.pointee.regexpCache = UnsafeMutableRawPointer(p)
    return p
}

/// Releases realm `r`'s RegExp state (called by justRealmDestroy and justHeapDestroy).
nonisolated func justRegExpRealmFree(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    guard let raw = r.pointee.regexpCache else { return }
    let p = raw.assumingMemoryBound(to: JustRegExpRealmState.self)
    p.pointee.scratch.free()
    justFree(h, p.pointee.input); justFree(h, p.pointee.subject)
    p.deinitialize(count: 1)
    p.deallocate()
    r.pointee.regexpCache = nil
}

// MARK: - RegExpInitialize core

/// Compiles `source` (borrowed string) under `bits`. Returns the owned program, bytecode size and its filter, or nil with a
/// SyntaxError pending (JSC wording, ErrorText.swift justRegExpJSCMessage).
nonisolated func justRegExpCompileSource(_ h: JustHeapPtr, _ source: JustValue, _ bits: UInt32) -> (UnsafeMutableRawPointer, Int, RegExpPrefilter)? {
    let u = justStringCellUnits(source.strPtr)
    let flags = justRegExpCompilerFlags(bits)
    let r: RegExpCompileResult
    if let l = u.latin1 { r = regExpCompile(latin1: UnsafeBufferPointer(start: l, count: u.count), flags: flags) }
    else { r = regExpCompile(units16: UnsafeBufferPointer(start: u.utf16, count: u.count), flags: flags) }
    if let err = r.error {
        // nil = jsc accepts the pattern (huge quantifier bounds) but the compiler cannot: reported as too large.
        let text = justRegExpJSCMessage(err, unicode: flags.isUnicode) ?? "Invalid regular expression: regular expression too large"
        _ = justThrow(h, .syntaxError, text)
        return nil
    }
    return r.bytecode.withUnsafeBufferPointer { bytes in
        var prefilter = RegExpPrefilter(code: bytes, flags: flags)
        let table = RegExpPrefilter.byteAlternatives(bytes, flags: flags)
        let n = bytes.count, tableOffset = (n + 1) & ~1
        let p = malloc(max(table == nil ? n : tableOffset + 512, 1))!
        if n > 0 { memcpy(p, bytes.baseAddress!, n) }
        if let table {
            let dest = p.advanced(by: tableOffset)
            table.withUnsafeBytes { _ = memcpy(dest, $0.baseAddress!, $0.count) }
            prefilter.alternatives = UnsafePointer(dest.assumingMemoryBound(to: UInt16.self))
        }
        return (p, n, prefilter)
    }
}

/// Installs a new program on `o` (a RegExp): `source` consumed (owned string), `bits` its flags. false = SyntaxError
/// (the record is unchanged and `source` released).
nonisolated func justRegExpReset(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, source: JustValue, bits: UInt32) -> Bool {
    guard let (code, n, prefilter) = justRegExpCompileSource(h, source, bits) else { justFree(h, source); return false }
    let rec = justRegExpRecord(o)
    let flagsText = justRegExpFlagsString(h, bits)
    justStore(&rec.pointee.source, source, h)
    justStore(&rec.pointee.flagsText, flagsText, h)
    if let old = rec.pointee.compiled { free(old) }
    rec.pointee.compiled = code
    rec.pointee.compiledBytes = Int32(n)
    rec.pointee.prefilter = prefilter
    rec.pointee.flagBits = bits
    return true
}

/// RegExpInitialize(obj, pattern, flags) without the final Set of lastIndex (borrowed P, F). false = exception.
nonisolated func justRegExpInitialize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ pattern: JustValue, _ flags: JustValue) -> Bool {
    let p = pattern.isUndefined ? justEmptyString(h) : justToString(h, pattern)
    if p.isException { return false }
    var bits: UInt32 = 0
    if !flags.isUndefined {
        let f = justToString(h, flags)
        if f.isException { justFree(h, p); return false }
        let b = justRegExpParseFlags(f)
        justFree(h, f)
        guard let b else { justFree(h, p); _ = justThrow(h, .syntaxError, .regexpInvalidFlags); return false }
        bits = b
    }
    return justRegExpReset(h, o, source: p, bits: bits)
}

/// RegExpAlloc: a RegExp instance with an empty program and own lastIndex = 0 {W}. Owned.
nonisolated func justRegExpAlloc(_ h: JustHeapPtr, proto: UnsafeMutablePointer<JustObject>?) -> UnsafeMutablePointer<JustObject> {
    let v = justNewRegExpObject(h, proto: proto, source: justEmptyString(h), flagsText: justEmptyString(h), flagBits: 0,
                                compiled: nil, compiledBytes: 0)
    _ = justDefineValue(h, v.objPtr, JA.lastIndex, .int(0), flags: JP.writable)
    return v.objPtr
}

// MARK: - Literal hook

/// The value of a RegExp literal `/source/flags` (RegExpCreate with %RegExp.prototype% of the current realm).
/// `source` borrowed string, `flagBits` the parser's RegExpFlagBits (== JustRegExpFlag bits). Owned result or
/// .exception (the early-error pass already compiled the body, so only the compiler's size limit can fail here).
nonisolated func justRegExpNewLiteral(_ h: JustHeapPtr, source: JustValue, flagBits: UInt32) -> JustValue {
    let o = justRegExpAlloc(h, proto: justIntrinsicObject(h, .regexpProto))
    if !justRegExpReset(h, o, source: justDupped(source), bits: flagBits) { justFree(h, .obj(o)); return .exception }
    return .obj(o)
}

// MARK: - Constructor (ES 22.2.4.1)

// IsRegExp: justIsRegExp (StringAccess.swift, BLT-18).

nonisolated let justRegExpConstruct: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let pattern = justArg(argv, argc, 0), flags = justArg(argv, argc, 1)
    let isRE = justIsRegExp(h, pattern)
    if isRE < 0 { return JustValue.exception.bits }
    let selfV = JustValue.obj(justCallee(callee))
    let nt = justIsConstruct(argc) ? JustValue(bits: this) : selfV
    if !justIsConstruct(argc) && isRE == 1 && flags.isUndefined {
        let pc = justGet(h, pattern.objPtr, JA.constructor)
        if pc.isException { return pc.bits }
        justFree(h, pc)
        if pc.bits == nt.bits { return justDupped(pattern).bits }
    }
    // P and F (owned)
    var p: JustValue, f: JustValue
    if let src = justRegExpObject(pattern) {
        let rec = justRegExpRecord(src)
        p = justDupped(rec.pointee.source)
        f = flags.isUndefined ? justDupped(rec.pointee.flagsText) : justDupped(flags)
    } else if isRE == 1 {
        p = justGet(h, pattern.objPtr, JA.source)
        if p.isException { return p.bits }
        if flags.isUndefined {
            f = justGet(h, pattern.objPtr, JA.flags)
            if f.isException { justFree(h, p); return f.bits }
        } else { f = justDupped(flags) }
    } else {
        p = justDupped(pattern); f = justDupped(flags)
    }
    defer { justFree(h, p); justFree(h, f) }
    // RegExpAlloc(newTarget): GetPrototypeFromConstructor (a built-in's own `prototype` is fixed: no read).
    var protoVal = JustValue.undefined
    var proto = justIntrinsicObject(h, .regexpProto)
    if nt.bits != selfV.bits, nt.isObj {
        protoVal = justGet(h, nt.objPtr, JA.prototype)
        if protoVal.isException { return protoVal.bits }
        if protoVal.isObj { proto = protoVal.objPtr }
        else if let r = h.pointee.realms[Int(nt.objPtr.pointee.realm)], r.pointee.intrinsics[Int(JustIntrinsic.regexpProto.rawValue)].isObj {
            proto = r.pointee.intrinsics[Int(JustIntrinsic.regexpProto.rawValue)].objPtr
        }
    }
    let o = justRegExpAlloc(h, proto: proto)
    justFree(h, protoVal)
    if nt.bits != selfV.bits { o.pointee.b |= JustRegExpWord.legacyDisabled }
    if !justRegExpInitialize(h, o, p, f) { justFree(h, .obj(o)); return JustValue.exception.bits }
    return JustValue.obj(o).bits
}

// MARK: - Family

nonisolated let justRegExpFamily = JustFamily(
    protoSlot: .regexpProto, ctorSlot: .regexpCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: .regexp,
    ctor: (name: "RegExp", len: 2, fn: justRegExpConstruct, flags: [.ctorOrFunc]), globalName: .name("RegExp"),
    statics: justRegExpLegacyRows + [
        .constant(.name("length"), .int(2), attrs: [.c]),
        .constant(.name("name"), .string("RegExp"), attrs: [.c]),
        .link(.name("prototype"), .regexpProto, attrs: []),
        .method(.name("escape"), len: 1, justRegExpEscape),
    ],
    protoMembers: [
        .method(.name("compile"), len: 2, justRegExpCompileMethod),
        .method(.name("exec"), len: 1, justRegExpExecFn),
        .method(.name("toString"), len: 0, justRegExpToString),
        .getter(.name("global"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.global)),
        .getter(.name("dotAll"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.dotAll)),
        .getter(.name("hasIndices"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.hasIndices)),
        .getter(.name("ignoreCase"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.ignoreCase)),
        .getter(.name("multiline"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.multiline)),
        .getter(.name("sticky"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.sticky)),
        .getter(.name("unicode"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.unicode)),
        .getter(.name("unicodeSets"), justRegExpFlagGetter, magic: Int16(JustRegExpFlag.unicodeSets)),
        .getter(.name("source"), justRegExpSourceGetter),
        .getter(.name("flags"), justRegExpFlagsGetter),
        .method(.name("test"), len: 1, justRegExpTest),
        .link(.name("constructor"), .regexpCtor, attrs: [.w, .c]),
        .method(.atom(JA.symMatch), len: 1, justRegExpSymbolMatch),          // BLT-31 (RegExpSymbols.swift)
        .method(.atom(JA.symMatchAll), len: 1, justRegExpSymbolMatchAll),
        .method(.atom(JA.symReplace), len: 2, justRegExpSymbolReplace),
        .method(.atom(JA.symSearch), len: 1, justRegExpSymbolSearch),
        .method(.atom(JA.symSplit), len: 2, justRegExpSymbolSplit),
    ], species: true)
