// TypedBase64.swift — MISC-02: Uint8Array base64 / hex (ES2026 "Uint8Array to/from base64"):
// Uint8Array.fromBase64 / fromHex, Uint8Array.prototype.toBase64 / toHex / setFromBase64 / setFromHex.
//
// Written from the proposal's algorithms, then fitted to jsc's observed behaviour (216k-case black-box sweep of
// setFromBase64 / fromBase64 over every lastChunkHandling × alphabet × capacity 0..4; Tests/JustTests/Golden/
// base64.jsc.txt keeps a slice of it). jsc's FromBase64 differs from the spec text in three places, all reproduced:
//   * no `maxLength = 0` shortcut (an empty target still validates the input up to the first chunk);
//   * no early stop before a chunk that could not fit (`remaining = 1 ∧ chunkLength = 2` …);
//   * a decoded chunk (full, padded or the loose tail) that does not fit ends the decode successfully at the last
//     full chunk boundary (`read` = after the last written chunk), after the strict extra-bits check.
// FromHex is the spec's. Option order (measured): `this` brand, string, options object, `alphabet`, then
// `lastChunkHandling` / `omitPadding`, then the detached / out-of-bounds check; setFromHex checks the buffer before
// the string. setFromBase64 / setFromHex write the bytes decoded before an error, then throw.
// Texts: JSC's, one probe each (`rt.b64.*` in Scripts/just_jsc_probes.js; TypedBase64Tests compares).

import Foundation

nonisolated enum JustB64Text {
    static let fromB64String: StaticString = "Uint8Array.fromBase64 requires a string"                              // rt.b64.fromB64String
    static let fromB64Options: StaticString = "Uint8Array.fromBase64 requires that options be an object"             // rt.b64.fromB64Options
    static let fromB64Alphabet: StaticString = "Uint8Array.fromBase64 requires that alphabet be \"base64\" or \"base64url\"" // rt.b64.fromB64Alphabet
    static let fromB64LastChunk: StaticString = "Uint8Array.fromBase64 requires that lastChunkHandling be \"loose\", \"strict\", or \"stop-before-partial\"" // rt.b64.fromB64LastChunk
    static let fromB64Invalid: StaticString = "Uint8Array.fromBase64 requires a valid base64 string"                // rt.b64.fromB64Invalid
    static let fromHexString: StaticString = "Uint8Array.fromHex requires a string"                                  // rt.b64.fromHexString
    static let fromHexOdd: StaticString = "Uint8Array.fromHex requires a string of even length"                     // rt.b64.fromHexOdd
    static let fromHexChars: StaticString = "Uint8Array.prototype.fromHex requires a string containing only \"0123456789abcdefABCDEF\"" // rt.b64.fromHexChars (sic)
    static let toB64This: StaticString = "Uint8Array.prototype.toBase64 requires that |this| be a Uint8Array"       // rt.b64.toB64This
    static let toB64Options: StaticString = "Uint8Array.prototype.toBase64 requires that options be an object"      // rt.b64.toB64Options
    static let toB64Alphabet: StaticString = "Uint8Array.prototype.toBase64 requires that alphabet be \"base64\" or \"base64url\"" // rt.b64.toB64Alphabet
    static let toHexThis: StaticString = "Uint8Array.prototype.toHex requires that |this| be a Uint8Array"          // rt.b64.toHexThis
    static let setB64This: StaticString = "Uint8Array.prototype.setFromBase64 requires that |this| be a Uint8Array" // rt.b64.setB64This
    static let setB64String: StaticString = "Uint8Array.prototype.setFromBase64 requires a string"                  // rt.b64.setB64String
    static let setB64Options: StaticString = "Uint8Array.prototype.setFromBase64 requires that options be an object" // rt.b64.setB64Options
    static let setB64Alphabet: StaticString = "Uint8Array.prototype.setFromBase64 requires that alphabet be \"base64\" or \"base64url\"" // rt.b64.setB64Alphabet
    static let setB64LastChunk: StaticString = "Uint8Array.prototype.setFromBase64 requires that lastChunkHandling be \"loose\", \"strict\", or \"stop-before-partial\"" // rt.b64.setB64LastChunk
    static let setB64Invalid: StaticString = "Uint8Array.prototype.setFromBase64 requires a valid base64 string"    // rt.b64.setB64Invalid
    static let setHexThis: StaticString = "Uint8Array.prototype.setFromHex requires that |this| be a Uint8Array"    // rt.b64.setHexThis
    static let setHexString: StaticString = "Uint8Array.prototype.setFromHex requires a string"                     // rt.b64.setHexString
    static let setHexOdd: StaticString = "Uint8Array.prototype.setFromHex requires a string of even length"        // rt.b64.setHexOdd
    static let setHexChars: StaticString = "Uint8Array.prototype.setFromHex requires a string containing only \"0123456789abcdefABCDEF\"" // rt.b64.setHexChars
}

// MARK: - Codecs (no JS runs inside: callers may write straight into a typed array's data)

/// lastChunkHandling.
nonisolated enum JustB64Last: UInt8 { case loose, strict, stopBeforePartial }

/// The standard alphabet's value of an ASCII unit, 0xFF otherwise.
nonisolated let justB64Values: [UInt8] = {
    var t = [UInt8](repeating: 0xFF, count: 128)
    let a = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    for (i, c) in a.enumerated() { t[Int(c)] = UInt8(i) }
    return t
}()

/// FromBase64 as jsc runs it (see the header). Writes at most `max` bytes to `out`; returns read (code units),
/// written (bytes) and false for a SyntaxError (the bytes written so far stay written).
nonisolated func justBase64Decode(_ s: JustCodeUnits, url: Bool, last: JustB64Last, out: UnsafeMutablePointer<UInt8>,
                                  max: Int) -> (read: Int, written: Int, ok: Bool) {
    let n = s.count
    var i = 0, read = 0, w = 0, cl = 0
    var acc: UInt32 = 0
    @inline(__always) func skip() {
        while i < n { let c = s[i]; if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D { i += 1 } else { break } }
    }
    /// The chunk's `cl` characters as bytes (cl - 1 of them), or false when they do not fit.
    @inline(__always) func put() -> Bool {
        let nb = cl - 1
        if w + nb > max { return false }
        let v = acc << UInt32(6 * (4 - cl))
        out[w] = UInt8(truncatingIfNeeded: v >> 16)
        if nb > 1 { out[w + 1] = UInt8(truncatingIfNeeded: v >> 8) }
        if nb > 2 { out[w + 2] = UInt8(truncatingIfNeeded: v) }
        w += nb
        return true
    }
    while true {
        skip()
        if i == n {
            if cl > 0 {
                if last == .stopBeforePartial { return (read, w, true) }
                if last == .strict || cl == 1 { return (read, w, false) }
                if !put() { return (read, w, true) }
            }
            return (n, w, true)
        }
        var c = s[i]
        i += 1
        if c == 0x3D {                                   // '='
            if cl < 2 { return (read, w, false) }
            skip()
            if cl == 2 {
                if i == n { return (read, w, last == .stopBeforePartial) }
                if s[i] == 0x3D { i += 1; skip() }
            }
            if i < n { return (read, w, false) }
            if last == .strict {
                let v = acc << UInt32(6 * (4 - cl))
                if (cl == 2 ? (v >> 8) & 0xFF : v & 0xFF) != 0 { return (read, w, false) }
            }
            if !put() { return (read, w, true) }
            return (n, w, true)
        }
        if url {
            if c == 0x2B || c == 0x2F { return (read, w, false) }
            if c == 0x2D { c = 0x2B } else if c == 0x5F { c = 0x2F }
        }
        let v = c < 128 ? justB64Values[Int(c)] : 0xFF
        if v == 0xFF { return (read, w, false) }
        acc = acc << 6 | UInt32(v)
        cl += 1
        if cl == 4 {
            if !put() { return (read, w, true) }
            acc = 0; cl = 0
            read = i
        }
    }
}

/// FromHex: read / written, and 0 ok, 1 odd length, 2 a non-hex digit (bytes before it written).
nonisolated func justHexDecode(_ s: JustCodeUnits, out: UnsafeMutablePointer<UInt8>, max: Int) -> (read: Int, written: Int, err: Int) {
    let n = s.count
    if n & 1 != 0 { return (0, 0, 1) }
    @inline(__always) func nib(_ c: UInt16) -> UInt8? {
        switch c {
        case 0x30...0x39: return UInt8(c - 0x30)
        case 0x41...0x46: return UInt8(c - 0x37)
        case 0x61...0x66: return UInt8(c - 0x57)
        default: return nil
        }
    }
    var read = 0, w = 0
    while read < n && w < max {
        guard let a = nib(s[read]), let b = nib(s[read + 1]) else { return (read, w, 2) }
        out[w] = a << 4 | b
        w += 1; read += 2
    }
    return (read, w, 0)
}

/// Base64 of `n` bytes at `p` (Latin-1 string).
nonisolated func justBase64Encode(_ h: JustHeapPtr, _ p: UnsafePointer<UInt8>?, _ n: Int, url: Bool, pad: Bool) -> JustValue {
    let full = n / 3, rem = n % 3
    let len = full * 4 + (rem == 0 ? 0 : (pad ? 4 : rem + 1))
    if len == 0 { return justEmptyString(h) }
    let alpha: StaticString = url ? "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
                                  : "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    let tab = alpha.utf8Start
    let c = justAllocString(h, kind: JustStringKind.latin1, len)
    let d = justStringData(c).assumingMemoryBound(to: UInt8.self)
    let src = p.unsafelyUnwrapped
    var o = 0, k = 0
    while k + 3 <= n {
        let v = UInt32(src[k]) << 16 | UInt32(src[k + 1]) << 8 | UInt32(src[k + 2])
        d[o] = tab[Int(v >> 18)]; d[o + 1] = tab[Int(v >> 12 & 63)]; d[o + 2] = tab[Int(v >> 6 & 63)]; d[o + 3] = tab[Int(v & 63)]
        o += 4; k += 3
    }
    if rem > 0 {
        let v = UInt32(src[k]) << 16 | (rem == 2 ? UInt32(src[k + 1]) << 8 : 0)
        d[o] = tab[Int(v >> 18)]; d[o + 1] = tab[Int(v >> 12 & 63)]
        if rem == 2 { d[o + 2] = tab[Int(v >> 6 & 63)] } else if pad { d[o + 2] = 0x3D }
        if pad { d[o + 3] = 0x3D }
    }
    return .string(c)
}

// MARK: - Shared steps

/// ValidateUint8Array: the receiver as a Uint8Array (any realm, subclass instances included), nil with `text` thrown.
@inline(__always) nonisolated private func justU8This(_ h: JustHeapPtr, _ this: UInt64, _ text: StaticString) -> UnsafeMutablePointer<JustObject>? {
    let v = JustValue(bits: this)
    if v.isObj && v.objPtr.pointee.classID == JustTAKind.classID(JustTAKind.uint8) { return v.objPtr }
    _ = justTAThrow(h, .typeError, text)
    return nil
}

/// GetOptionsObject + Get(options, name): undefined when absent, nil with the exception pending. `opts` borrowed.
nonisolated private func justB64Option(_ h: JustHeapPtr, _ opts: JustValue, _ name: String) -> JustValue? {
    guard opts.isObj else { return .undefined }
    let v = justGet(h, opts.objPtr, justAtom(h, name))
    return v.isException ? nil : v
}

/// The `alphabet` option: false = base64, true = base64url; nil with the TypeError (or the getter's throw) pending.
nonisolated private func justB64Alphabet(_ h: JustHeapPtr, _ opts: JustValue, _ text: StaticString) -> Bool? {
    guard let v = justB64Option(h, opts, "alphabet") else { return nil }
    defer { justFree(h, v) }
    if v.isUndefined { return false }
    if v.isString {
        if justStringEqualsASCII(v, "base64") { return false }
        if justStringEqualsASCII(v, "base64url") { return true }
    }
    _ = justTAThrow(h, .typeError, text)
    return nil
}

nonisolated private func justB64LastChunk(_ h: JustHeapPtr, _ opts: JustValue, _ text: StaticString) -> JustB64Last? {
    guard let v = justB64Option(h, opts, "lastChunkHandling") else { return nil }
    defer { justFree(h, v) }
    if v.isUndefined { return .loose }
    if v.isString {
        if justStringEqualsASCII(v, "loose") { return .loose }
        if justStringEqualsASCII(v, "strict") { return .strict }
        if justStringEqualsASCII(v, "stop-before-partial") { return .stopBeforePartial }
    }
    _ = justTAThrow(h, .typeError, text)
    return nil
}

/// GetOptionsObject's refusal: anything but undefined or an object.
@inline(__always) nonisolated private func justB64OptionsOK(_ h: JustHeapPtr, _ opts: JustValue, _ text: StaticString) -> Bool {
    if opts.isUndefined || opts.isObj { return true }
    _ = justTAThrow(h, .typeError, text)
    return false
}

/// { read, written } (ordinary object, keys in that order).
nonisolated private func justB64Result(_ h: JustHeapPtr, read: Int, written: Int) -> JustValue {
    let o = justNewObjectOnShape(h, h.pointee.realm.pointee.objectRoot, classID: JustClass.object.rawValue)
    _ = justDefineValue(h, o, justAtom(h, "read"), justNumberFromInt64(Int64(read)), flags: JP.cwe)
    _ = justDefineValue(h, o, justAtom(h, "written"), justNumberFromInt64(Int64(written)), flags: JP.cwe)
    return .obj(o)
}

/// A new %Uint8Array% (current realm) holding `n` bytes from `p`.
nonisolated private func justU8From(_ h: JustHeapPtr, _ p: UnsafePointer<UInt8>, _ n: Int) -> JustValue {
    let a = justNewTypedArray(h, kind: JustTAKind.uint8, length: n)
    if a.isException || n == 0 { return a }
    justTAData(a.objPtr).copyMemory(from: p, byteCount: n)
    return a
}

// MARK: - Natives

nonisolated let justU8FromBase64: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justArg(argv, argc, 0), opts = justArg(argv, argc, 1)
    guard s.isString else { return justTAThrow(h, .typeError, JustB64Text.fromB64String) }
    guard justB64OptionsOK(h, opts, JustB64Text.fromB64Options),
          let url = justB64Alphabet(h, opts, JustB64Text.fromB64Alphabet),
          let last = justB64LastChunk(h, opts, JustB64Text.fromB64LastChunk) else { return JustValue.exception.bits }
    let u = justStringUnits(h, s)
    let cap = u.count / 4 * 3 + 3
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: cap) { buf -> UInt64 in
        let r = justBase64Decode(u, url: url, last: last, out: buf.baseAddress!, max: Int.max)
        if !r.ok { return justTAThrow(h, .syntaxError, JustB64Text.fromB64Invalid) }
        return justU8From(h, buf.baseAddress!, r.written).bits
    }
}

nonisolated let justU8FromHex: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justArg(argv, argc, 0)
    guard s.isString else { return justTAThrow(h, .typeError, JustB64Text.fromHexString) }
    let u = justStringUnits(h, s)
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: u.count / 2 + 1) { buf -> UInt64 in
        let r = justHexDecode(u, out: buf.baseAddress!, max: Int.max)
        if r.err == 1 { return justTAThrow(h, .syntaxError, JustB64Text.fromHexOdd) }
        if r.err == 2 { return justTAThrow(h, .syntaxError, JustB64Text.fromHexChars) }
        return justU8From(h, buf.baseAddress!, r.written).bits
    }
}

nonisolated let justU8ToBase64: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justU8This(h, this, JustB64Text.toB64This) else { return JustValue.exception.bits }
    let opts = justArg(argv, argc, 0)
    guard justB64OptionsOK(h, opts, JustB64Text.toB64Options),
          let url = justB64Alphabet(h, opts, JustB64Text.toB64Alphabet),
          let omit = justB64Option(h, opts, "omitPadding") else { return JustValue.exception.bits }
    let pad = !justToBoolean(omit)
    justFree(h, omit)
    let n = justTALen(o)
    if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    return justBase64Encode(h, n > 0 ? UnsafePointer(justTAData(o).assumingMemoryBound(to: UInt8.self)) : nil, n,
                            url: url, pad: pad).bits
}

nonisolated let justU8ToHex: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let o = justU8This(h, this, JustB64Text.toHexThis) else { return JustValue.exception.bits }
    let n = justTALen(o)
    if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    if n == 0 { return justEmptyString(h).bits }
    let c = justAllocString(h, kind: JustStringKind.latin1, n * 2)
    let d = justStringData(c).assumingMemoryBound(to: UInt8.self)
    let src = justTAData(o).assumingMemoryBound(to: UInt8.self)
    let digits: StaticString = "0123456789abcdef"
    let t = digits.utf8Start
    for k in 0..<n { d[2 * k] = t[Int(src[k] >> 4)]; d[2 * k + 1] = t[Int(src[k] & 15)] }
    return JustValue.string(c).bits
}

nonisolated let justU8SetFromBase64: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justU8This(h, this, JustB64Text.setB64This) else { return JustValue.exception.bits }
    let s = justArg(argv, argc, 0), opts = justArg(argv, argc, 1)
    guard s.isString else { return justTAThrow(h, .typeError, JustB64Text.setB64String) }
    guard justB64OptionsOK(h, opts, JustB64Text.setB64Options),
          let url = justB64Alphabet(h, opts, JustB64Text.setB64Alphabet),
          let last = justB64LastChunk(h, opts, JustB64Text.setB64LastChunk) else { return JustValue.exception.bits }
    let n = justTALen(o)                                 // after the option getters (they may detach / shrink)
    if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    let u = justStringUnits(h, s)
    var scratch: UInt8 = 0
    let out = n > 0 ? justTAData(o).assumingMemoryBound(to: UInt8.self) : withUnsafeMutablePointer(to: &scratch) { $0 }
    let r = justBase64Decode(u, url: url, last: last, out: out, max: n)
    if !r.ok { return justTAThrow(h, .syntaxError, JustB64Text.setB64Invalid) }
    return justB64Result(h, read: r.read, written: r.written).bits
}

nonisolated let justU8SetFromHex: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justU8This(h, this, JustB64Text.setHexThis) else { return JustValue.exception.bits }
    let n = justTALen(o)                                 // jsc: the buffer before the argument
    if n < 0 { return justTAThrow(h, .typeError, JustTAText.detached) }
    let s = justArg(argv, argc, 0)
    guard s.isString else { return justTAThrow(h, .typeError, JustB64Text.setHexString) }
    let u = justStringUnits(h, s)
    var scratch: UInt8 = 0
    let out = n > 0 ? justTAData(o).assumingMemoryBound(to: UInt8.self) : withUnsafeMutablePointer(to: &scratch) { $0 }
    let r = justHexDecode(u, out: out, max: n)
    if r.err == 1 { return justTAThrow(h, .syntaxError, JustB64Text.setHexOdd) }
    if r.err == 2 { return justTAThrow(h, .syntaxError, JustB64Text.setHexChars) }
    return justB64Result(h, read: r.read, written: r.written).bits
}
