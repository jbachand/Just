// RegExpLegacy.swift — BLT-30: the legacy RegExp statics jsc ships (RegExp.input/$_, multiline/$*, lastMatch/$&,
// lastParen/$+, leftContext/$`, rightContext/$', $1..$9) over the realm state in RegExp.swift. Behaviour probed
// against jsc: every successful RegExpBuiltinExec records its subject and captures (subclass instances too);
// `input` is a separate settable string (setting it leaves lastMatch/leftContext/$N on the old subject); unmatched
// groups and "no match yet" read as ""; `multiline` is a stored boolean with no effect on matching; the getters
// and setters require `this` to be the realm's %RegExp% (texts rt.re.*This, tmpl.reLegacyGetter.*).

import Foundation

/// "RegExp.<name> getter require RegExp constructor as |this|" (jsc's wording, tmpl.reLegacyGetter.*).
nonisolated func justJscRegExpLegacyGetterText(_ name: String) -> String {
    "RegExp.\(name) getter require RegExp constructor as |this|"
}

/// Records a successful match: `s` borrowed subject, `caps` the capture pairs (n captures incl. group 0).
@inline(__always) nonisolated func justRegExpRecordLegacy(_ h: JustHeapPtr, _ st: UnsafeMutablePointer<JustRegExpRealmState>,
                                                         _ s: JustValue, _ caps: UnsafeMutablePointer<Int32>, _ n: Int) {
    if st.pointee.subject.bits != s.bits { justStore(&st.pointee.subject, justDupped(s), h) }
    if st.pointee.input.bits != s.bits { justStore(&st.pointee.input, justDupped(s), h) }
    withUnsafeMutableBytes(of: &st.pointee.caps) { raw in
        let c = raw.bindMemory(to: Int32.self).baseAddress!
        for i in 0..<10 {
            if i < n { c[2 * i] = caps[2 * i]; c[2 * i + 1] = caps[2 * i + 1] } else { c[2 * i] = -1; c[2 * i + 1] = -1 }
        }
        if n > 1 { c[20] = caps[2 * (n - 1)]; c[21] = caps[2 * (n - 1) + 1] } else { c[20] = -1; c[21] = -1 }
    }
}

/// Pair `k` of the recorded captures (0 = match, 1...9, 10 = last paren).
@inline(__always) nonisolated private func justRegExpLegacyPair(_ st: UnsafeMutablePointer<JustRegExpRealmState>, _ k: Int) -> (Int, Int) {
    withUnsafeBytes(of: &st.pointee.caps) { raw in
        let c = raw.bindMemory(to: Int32.self)
        return (Int(c[2 * k]), Int(c[2 * k + 1]))
    }
}

nonisolated enum JustRegExpLegacy {
    static let input: Int16 = 0, multiline: Int16 = 1, lastMatch: Int16 = 2, lastParen: Int16 = 3,
               leftContext: Int16 = 4, rightContext: Int16 = 5, dollar1: Int16 = 11     // $N = 10 + N
}

/// The getters. magic: JustRegExpLegacy.
nonisolated let justRegExpLegacyGet: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    let t = JustValue(bits: this)
    guard t.isObj, t.objPtr == justIntrinsicObject(h, .regexpCtor) else {
        switch m {
        case JustRegExpLegacy.input: return justThrow(h, .typeError, .regexpInputGetThis).bits
        case JustRegExpLegacy.multiline: return justThrow(h, .typeError, justJscRegExpLegacyGetterText("multiline")).bits
        case JustRegExpLegacy.lastMatch: return justThrow(h, .typeError, justJscRegExpLegacyGetterText("lastMatch")).bits
        case JustRegExpLegacy.lastParen: return justThrow(h, .typeError, justJscRegExpLegacyGetterText("lastParen")).bits
        case JustRegExpLegacy.leftContext: return justThrow(h, .typeError, justJscRegExpLegacyGetterText("leftContext")).bits
        case JustRegExpLegacy.rightContext: return justThrow(h, .typeError, justJscRegExpLegacyGetterText("rightContext")).bits
        default: return justThrow(h, .typeError, .regexpStaticNThis).bits
        }
    }
    let st = justRegExpRealmState(h)
    if m == JustRegExpLegacy.multiline { return JustValue.bool(st.pointee.multiline).bits }
    if m == JustRegExpLegacy.input {
        return (st.pointee.input.isString ? justDupped(st.pointee.input) : justEmptyString(h)).bits
    }
    let s = st.pointee.subject
    guard s.isString else { return justEmptyString(h).bits }
    let (ms, me) = justRegExpLegacyPair(st, 0)
    switch m {
    case JustRegExpLegacy.leftContext: return justSubstring(h, s, 0, ms).bits
    case JustRegExpLegacy.rightContext: return justSubstring(h, s, me, justStringLength(s)).bits
    default:
        let k = m == JustRegExpLegacy.lastMatch ? 0 : (m == JustRegExpLegacy.lastParen ? 10 : Int(m) - 10)
        let (a, b) = justRegExpLegacyPair(st, k)
        if a < 0 || b < 0 { return justEmptyString(h).bits }
        return justSubstring(h, s, a, b).bits
    }
}

/// The setters (input/$_, multiline/$*).
nonisolated let justRegExpLegacySet: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let m = justMagic(callee)
    let t = JustValue(bits: this)
    guard t.isObj, t.objPtr == justIntrinsicObject(h, .regexpCtor) else {
        return justThrow(h, .typeError, m == JustRegExpLegacy.input ? .regexpInputSetThis : .regexpMultilineSetThis).bits
    }
    let v = justArg(argv, argc, 0)
    let st = justRegExpRealmState(h)
    if m == JustRegExpLegacy.multiline { st.pointee.multiline = justToBoolean(v); return JustValue.undefined.bits }
    let s = justToString(h, v)
    if s.isException { return s.bits }
    justStore(&st.pointee.input, s, h)
    return JustValue.undefined.bits
}

/// The statics rows, in jsc's key order (golden snapshot); RegExp.swift appends length/name/prototype/escape.
nonisolated let justRegExpLegacyRows: [JustMember] = {
    typealias L = JustRegExpLegacy
    var r: [JustMember] = [
        .accessor(.name("input"), get: justRegExpLegacyGet, set: justRegExpLegacySet, magic: L.input),
        .accessor(.name("$_"), get: justRegExpLegacyGet, set: justRegExpLegacySet, magic: L.input),
        .accessor(.name("multiline"), get: justRegExpLegacyGet, set: justRegExpLegacySet, magic: L.multiline),
        .accessor(.name("$*"), get: justRegExpLegacyGet, set: justRegExpLegacySet, magic: L.multiline),
        .getter(.name("lastMatch"), justRegExpLegacyGet, magic: L.lastMatch),
        .getter(.name("$&"), justRegExpLegacyGet, magic: L.lastMatch),
        .getter(.name("lastParen"), justRegExpLegacyGet, magic: L.lastParen),
        .getter(.name("$+"), justRegExpLegacyGet, magic: L.lastParen),
        .getter(.name("leftContext"), justRegExpLegacyGet, magic: L.leftContext),
        .getter(.name("$`"), justRegExpLegacyGet, magic: L.leftContext),
        .getter(.name("rightContext"), justRegExpLegacyGet, magic: L.rightContext),
        .getter(.name("$'"), justRegExpLegacyGet, magic: L.rightContext),
    ]
    let names: [StaticString] = ["$1", "$2", "$3", "$4", "$5", "$6", "$7", "$8", "$9"]
    for (i, n) in names.enumerated() { r.append(.getter(.name(n), justRegExpLegacyGet, magic: L.dollar1 + Int16(i))) }
    return r
}()
