// DOM/Encoding.swift — BRG-04 (WD-09): the impl side of `interface TextDecoder` / `interface TextEncoder`
// (Tools/just-idl/Overlay/brg04.idl -> Bindings/Web.generated.swift), per the Encoding Standard (§4 decoders, §7 API).
//
// Error texts are JeffJS's (the app's WebPlatformGlue TextDecoder / TextEncoder, which JeffJS pages ran on):
//   * an unknown or "replacement" label: RangeError
//     "Failed to construct 'TextDecoder': The encoding label provided ('<label>') is invalid.";
//   * a fatal decode error: TypeError "The encoded data was not valid.";
//   * a `decode` argument that is not a buffer source: TypeError
//     "Argument 1 ('input') to TextDecoder.decode must be an instance of ArrayBuffer or ArrayBufferView";
//   * labels: the WHATWG label table (DOM/EncodingTables.generated.swift from Tools/brg04/gen.py; ASCII whitespace
//     trimmed, ASCII-lowercased);
//   * a detached buffer decodes as empty, `encodeInto(.., detached view)` is {read: 0, written: 0}.
// Decoders (§4, exact): UTF-8 (bytes needed / seen / lower / upper boundary, the error byte is re-read), UTF-16LE/BE
// (lead byte, lead surrogate), the single-byte encodings (generated tables, 0 = unmapped), x-user-defined. The decode
// steps of §7.2: reset unless the previous call streamed, the BOM is skipped once per stream when `ignoreBOM` is false
// (UTF-8 / UTF-16 only; "BOM seen" set by the first non-empty output), end-of-queue flushes unless `stream`.
// Multi-byte legacy encodings (gbk, gb18030, big5, euc-jp, iso-2022-jp, shift_jis, euc-kr) go through CoreFoundation's
// converters (public API): exact for valid input; a stream keeps up to 3 trailing undecodable bytes for the next call;
// invalid input in replacement mode goes through NSString's lossy detection with U+FFFD as the substitute (the count
// of U+FFFDs can differ from the WHATWG decoders'); iso-2022-jp's mode does not survive a stream boundary.

import Foundation

// MARK: - Labels

/// "get an encoding" (§4.2): the encoding id of `label`, nil = failure. Never runs script.
nonisolated func justEncodingForLabel(_ label: JustCodeUnits) -> Int? {
    var s = 0, e = label.count
    @inline(__always) func ws(_ c: UInt16) -> Bool { c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D || c == 0x20 }
    while s < e && ws(label[s]) { s += 1 }
    while e > s && ws(label[e - 1]) { e -= 1 }
    let n = e - s
    if n == 0 || n > 32 { return nil }
    var key = [UInt8](repeating: 0, count: n)
    for i in 0..<n {
        let c = label[s + i]
        if c >= 0x80 { return nil }
        key[i] = c >= 0x41 && c <= 0x5A ? UInt8(c + 0x20) : UInt8(c)
    }
    // Binary search over the sorted label table.
    var lo = 0, hi = justEncodingLabels.count
    while lo < hi {
        let mid = (lo + hi) / 2
        let (l, id) = justEncodingLabels[mid]
        let c = key.withUnsafeBufferPointer { k -> Int32 in
            let m = min(k.count, l.utf8CodeUnitCount)
            let r = memcmp(k.baseAddress!, l.utf8Start, m)
            if r != 0 { return r }
            return Int32(k.count) - Int32(l.utf8CodeUnitCount)
        }
        if c == 0 { return Int(id) }
        if c < 0 { hi = mid } else { lo = mid + 1 }
    }
    return nil
}

// MARK: - Decoder record

/// The payload of a TextDecoder wrapper.
nonisolated struct JustTextDecoderRecord {
    var encoding: Int
    var fatal: Bool
    var ignoreBOM: Bool
    var bomSeen = false
    var doNotFlush = false
    // UTF-8 decoder
    var u8CodePoint: UInt32 = 0
    var u8Needed: UInt8 = 0
    var u8Seen: UInt8 = 0
    var u8Lower: UInt8 = 0x80
    var u8Upper: UInt8 = 0xBF
    // UTF-16 decoder
    var u16LeadByte: Int16 = -1
    var u16LeadSurrogate: UInt16 = 0
    // Multi-byte (CoreFoundation) decoders: bytes held back by a stream
    var pending: [UInt8] = []

    init(encoding: Int, fatal: Bool, ignoreBOM: Bool) {
        self.encoding = encoding; self.fatal = fatal; self.ignoreBOM = ignoreBOM
    }

    mutating func resetDecoder() {
        u8CodePoint = 0; u8Needed = 0; u8Seen = 0; u8Lower = 0x80; u8Upper = 0xBF
        u16LeadByte = -1; u16LeadSurrogate = 0
        pending.removeAll()
    }
}

nonisolated let justTextDecoderFinalize: JustFinalizeFn = { _, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = p.assumingMemoryBound(to: JustTextDecoderRecord.self)
    r.deinitialize(count: 1); r.deallocate()
    o.pointee.a = 0
}

@inline(__always) nonisolated private func justTextDecoderRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustTextDecoderRecord> {
    justIDLPayload(o).unsafelyUnwrapped.assumingMemoryBound(to: JustTextDecoderRecord.self)
}

// MARK: - Output buffer

/// UTF-16 output of one decode call.
nonisolated struct JustDecodeOut {
    var units: [UInt16] = []
    @inline(__always) mutating func push(_ cp: UInt32) {
        if cp < 0x10000 { units.append(UInt16(cp)) } else {
            let v = cp - 0x10000
            units.append(UInt16(0xD800 + (v >> 10))); units.append(UInt16(0xDC00 + (v & 0x3FF)))
        }
    }
}

// MARK: - Decoders (§4: one call = run the handler over `bytes`, then end-of-queue unless streaming)

/// UTF-8 decoder (Encoding §8.1.1). false = a fatal error.
nonisolated private func justDecodeUTF8(_ r: inout JustTextDecoderRecord, _ b: UnsafeRawBufferPointer, _ flush: Bool,
                                        _ out: inout JustDecodeOut) -> Bool {
    var i = 0
    let n = b.count
    while i < n {
        let byte = b[i]
        if r.u8Needed == 0 {
            i += 1
            switch byte {
            case 0x00...0x7F: out.units.append(UInt16(byte))
            case 0xC2...0xDF: r.u8Needed = 1; r.u8CodePoint = UInt32(byte & 0x1F)
            case 0xE0...0xEF:
                if byte == 0xE0 { r.u8Lower = 0xA0 }
                if byte == 0xED { r.u8Upper = 0x9F }
                r.u8Needed = 2; r.u8CodePoint = UInt32(byte & 0x0F)
            case 0xF0...0xF4:
                if byte == 0xF0 { r.u8Lower = 0x90 }
                if byte == 0xF4 { r.u8Upper = 0x8F }
                r.u8Needed = 3; r.u8CodePoint = UInt32(byte & 0x07)
            default:
                if r.fatal { return false }
                out.units.append(0xFFFD)
            }
            continue
        }
        if byte < r.u8Lower || byte > r.u8Upper {
            // Reset, and the byte is processed again (restored to the queue).
            r.u8CodePoint = 0; r.u8Needed = 0; r.u8Seen = 0; r.u8Lower = 0x80; r.u8Upper = 0xBF
            if r.fatal { return false }
            out.units.append(0xFFFD)
            continue
        }
        i += 1
        r.u8Lower = 0x80; r.u8Upper = 0xBF
        r.u8CodePoint = r.u8CodePoint << 6 | UInt32(byte & 0x3F)
        r.u8Seen += 1
        if r.u8Seen == r.u8Needed {
            out.push(r.u8CodePoint)
            r.u8CodePoint = 0; r.u8Needed = 0; r.u8Seen = 0
        }
    }
    if flush && r.u8Needed != 0 {
        r.u8CodePoint = 0; r.u8Needed = 0; r.u8Seen = 0; r.u8Lower = 0x80; r.u8Upper = 0xBF
        if r.fatal { return false }
        out.units.append(0xFFFD)
    }
    return true
}

/// Shared UTF-16 decoder (Encoding §14.2.1).
nonisolated private func justDecodeUTF16(_ r: inout JustTextDecoderRecord, _ b: UnsafeRawBufferPointer, be: Bool, _ flush: Bool,
                                         _ out: inout JustDecodeOut) -> Bool {
    var i = 0
    let n = b.count
    while i < n {
        let byte = b[i]
        i += 1
        if r.u16LeadByte < 0 { r.u16LeadByte = Int16(byte); continue }
        let lead = UInt16(r.u16LeadByte)
        r.u16LeadByte = -1
        let cu: UInt16 = be ? lead << 8 | UInt16(byte) : UInt16(byte) << 8 | lead
        if r.u16LeadSurrogate != 0 {
            let ls = r.u16LeadSurrogate
            r.u16LeadSurrogate = 0
            if cu >= 0xDC00 && cu <= 0xDFFF { out.units.append(ls); out.units.append(cu); continue }
            // Restore the two bytes: emit an error, then handle `cu` as a fresh unit.
            if r.fatal { return false }
            out.units.append(0xFFFD)
        }
        if cu >= 0xD800 && cu <= 0xDBFF { r.u16LeadSurrogate = cu; continue }
        if cu >= 0xDC00 && cu <= 0xDFFF {
            if r.fatal { return false }
            out.units.append(0xFFFD); continue
        }
        out.units.append(cu)
    }
    if flush && (r.u16LeadByte >= 0 || r.u16LeadSurrogate != 0) {
        r.u16LeadByte = -1; r.u16LeadSurrogate = 0
        if r.fatal { return false }
        out.units.append(0xFFFD)
    }
    return true
}

/// Single-byte decoder (Encoding §9.1) over the generated table `t` (128 entries, 0 = unmapped).
nonisolated private func justDecodeSingleByte(_ r: inout JustTextDecoderRecord, _ b: UnsafeRawBufferPointer, table: Int,
                                              _ out: inout JustDecodeOut) -> Bool {
    let base = table * 128
    return justEncodingSingleByteTables.withUnsafeBufferPointer { t -> Bool in
        out.units.reserveCapacity(out.units.count + b.count)
        for byte in b {
            if byte < 0x80 { out.units.append(UInt16(byte)); continue }
            let cp = t[base + Int(byte - 0x80)]
            if cp == 0 {
                if r.fatal { return false }
                out.units.append(0xFFFD)
            } else { out.units.append(cp) }
        }
        return true
    }
}

/// x-user-defined decoder (Encoding §14.5.1).
nonisolated private func justDecodeXUserDefined(_ b: UnsafeRawBufferPointer, _ out: inout JustDecodeOut) {
    out.units.reserveCapacity(out.units.count + b.count)
    for byte in b { out.units.append(byte < 0x80 ? UInt16(byte) : 0xF780 + UInt16(byte - 0x80)) }
}

#if canImport(CoreFoundation) && canImport(Darwin)
/// The CoreFoundation encoding of a multi-byte kind. GBK decodes as gb18030 (Encoding §10.1.1: one decoder).
nonisolated private func justCFEncoding(_ k: JustEncodingKind) -> CFStringEncoding {
    let e: CFStringEncodings
    switch k {
    case .gbk, .gb18030: e = .GB_18030_2000
    case .big5: e = .big5_HKSCS_1999
    case .eucJP: e = .EUC_JP
    case .iso2022JP: e = .ISO_2022_JP
    case .shiftJIS: e = .dosJapanese          // windows-31j, the WHATWG Shift_JIS repertoire
    default: e = .dosKorean                    // euc-kr = windows-949 (UHC)
    }
    return CFStringEncoding(e.rawValue)
}

nonisolated private func justCFDecode(_ bytes: UnsafeBufferPointer<UInt8>, _ enc: CFStringEncoding) -> String? {
    if bytes.isEmpty { return "" }
    guard let s = CFStringCreateWithBytes(nil, bytes.baseAddress, bytes.count, enc, false) else { return nil }
    return s as String
}

#else
/// Android / Linux: corelibs Foundation has no public CoreFoundation, so the multi-byte legacy decoders go through
/// `String(bytes:encoding:)` for the Japanese encodings it knows and are unsupported (nil, then U+FFFD) for the rest.
private typealias CFStringEncoding = String.Encoding?
nonisolated private func justCFEncoding(_ k: JustEncodingKind) -> CFStringEncoding {
    switch k {
    case .eucJP: return .japaneseEUC
    case .iso2022JP: return .iso2022JP
    case .shiftJIS: return .shiftJIS
    default: return nil
    }
}
nonisolated private func justCFDecode(_ bytes: UnsafeBufferPointer<UInt8>, _ enc: CFStringEncoding) -> String? {
    if bytes.isEmpty { return "" }
    guard let enc else { return nil }
    return String(bytes: bytes, encoding: enc)
}
#endif

/// Multi-byte legacy decoders through CoreFoundation (see the file header for what differs from the WHATWG ones).
nonisolated private func justDecodeMultiByte(_ r: inout JustTextDecoderRecord, _ b: UnsafeRawBufferPointer, kind: JustEncodingKind,
                                             _ flush: Bool, _ out: inout JustDecodeOut) -> Bool {
    var all = r.pending
    all.append(contentsOf: b)
    r.pending.removeAll()
    if (kind == .gbk || kind == .gb18030) && all.contains(0x80) {
        // Encoding §10.2.1: a lone 0x80 (at a character boundary) is U+20AC; CF rejects it, so the runs around it are
        // decoded separately.
        var run: [UInt8] = []
        var i = 0
        while i < all.count {
            let c = all[i]
            if c == 0x80 {
                if !justDecodeMultiByteRun(&r, run, kind: kind, true, &out) { return false }
                out.units.append(0x20AC); run.removeAll(); i += 1; continue
            }
            // Copy one whole character (1, 2 or 4 bytes) so a 0x80 trail byte is never taken as lone.
            var w = 1
            if c > 0x80 && i + 1 < all.count { w = all[i + 1] >= 0x30 && all[i + 1] <= 0x39 ? 4 : 2 }
            w = min(w, all.count - i)
            run.append(contentsOf: all[i ..< i + w]); i += w
        }
        return justDecodeMultiByteRun(&r, run, kind: kind, flush, &out)
    }
    return justDecodeMultiByteRun(&r, all, kind: kind, flush, &out)
}

nonisolated private func justDecodeMultiByteRun(_ r: inout JustTextDecoderRecord, _ all: [UInt8], kind: JustEncodingKind,
                                                _ flush: Bool, _ out: inout JustDecodeOut) -> Bool {
    let enc = justCFEncoding(kind)
    let decoded: String? = all.withUnsafeBufferPointer { p -> String? in
        if let s = justCFDecode(p, enc) { return s }
        if !flush {
            // Streaming: hold back an incomplete trailing sequence (at most 3 bytes) for the next call.
            for keep in 1...min(3, p.count) {
                if let s = justCFDecode(UnsafeBufferPointer(rebasing: p[0 ..< p.count - keep]), enc) {
                    r.pending = Array(p[(p.count - keep)...])
                    return s
                }
            }
        }
        return nil
    }
    if let s = decoded { out.units.append(contentsOf: s.utf16); return true }
    if r.fatal { return false }
#if canImport(CoreFoundation) && canImport(Darwin)
    var lossy: NSString?
    var usedLossy: ObjCBool = false
    let ns = CFStringConvertEncodingToNSStringEncoding(enc)
    _ = NSString.stringEncoding(for: Data(all), encodingOptions: [
        .suggestedEncodingsKey: [ns], .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true,
        .lossySubstitutionKey: "\u{FFFD}",
    ], convertedString: &lossy, usedLossyConversion: &usedLossy)
    if let l = lossy { out.units.append(contentsOf: (l as String).utf16) } else { out.units.append(0xFFFD) }
    return true
    #else
    out.units.append(0xFFFD)
    return true
    #endif
}

// MARK: - Generated impl contract (Bindings/Web.generated.swift)

nonisolated func justTextDecoderState(_ h: JustHeapPtr, _ label: JustValue, _ options: JustIDLDict_TextDecoderOptions,
                                      interface: String) -> JustTextDecoderRecord? {
    guard let encoding = justEncodingForLabel(justStringUnits(h, label)) else {
        _ = justThrow(h, .rangeError, "Failed to construct '\(interface)': The encoding label provided ('\(justToSwiftString(h, label) ?? "")') is invalid.")
        return nil
    }
    return JustTextDecoderRecord(encoding: encoding, fatal: options.fatal, ignoreBOM: options.ignoreBOM)
}

nonisolated func justTextDecoderEncodingName(_ h: JustHeapPtr, _ decoder: JustTextDecoderRecord) -> JustValue {
    justNewStringASCII(h, justEncodingNames[decoder.encoding])
}

nonisolated func justImpl_TextDecoder_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ label: JustValue,
                                                  _ options: JustIDLDict_TextDecoderOptions) -> JustValue {
    guard let decoder = justTextDecoderState(h, label, options, interface: "TextDecoder") else { return .exception }
    guard let id = justIDLInterfaceId(h, "TextDecoder") else { return justThrow(h, .typeError, "Illegal constructor") }
    let cls = justIDLWrapperClass(h, id, finalize: justTextDecoderFinalize)
    let r = UnsafeMutablePointer<JustTextDecoderRecord>.allocate(capacity: 1)
    r.initialize(to: decoder)
    let v = justIDLNewWrapper(h, id, payload: UnsafeMutableRawPointer(r), cls: cls, newTarget: newTarget)
    if v.isException { r.deinitialize(count: 1); r.deallocate() }
    return v
}

nonisolated func justImpl_TextDecoder_get_encoding(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justTextDecoderEncodingName(h, justTextDecoderRecord(o).pointee)
}
nonisolated func justImpl_TextDecoder_get_fatal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justTextDecoderRecord(o).pointee.fatal
}
nonisolated func justImpl_TextDecoder_get_ignoreBOM(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justTextDecoderRecord(o).pointee.ignoreBOM
}

/// decode(input, options) (Encoding §7.2). `input` (borrowed, `any`) must be undefined or a buffer source.
nonisolated func justImpl_TextDecoder_decode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ input: JustValue,
                                             _ options: JustIDLDict_TextDecodeOptions) -> JustValue {
    justDecodeText(h, &justTextDecoderRecord(o).pointee, input, stream: options.stream)
}

nonisolated func justDecodeText(_ h: JustHeapPtr, _ decoder: inout JustTextDecoderRecord,
                                _ input: JustValue, stream: Bool) -> JustValue {
    if !input.isUndefined && !justIDLIsBuffer(input, .bufferSource, shared: true, resizable: false) {
        return justThrow(h, .typeError, "Argument 1 ('input') to TextDecoder.decode must be an instance of ArrayBuffer or ArrayBufferView")
    }
    if !decoder.doNotFlush { decoder.resetDecoder(); decoder.bomSeen = false }
    decoder.doNotFlush = stream
    let flush = !stream
    let bytes: UnsafeRawBufferPointer = input.isUndefined ? UnsafeRawBufferPointer(start: nil, count: 0)
        : justIDLBufferBytes(input).map { UnsafeRawBufferPointer($0) } ?? UnsafeRawBufferPointer(start: nil, count: 0)
    let kind = justEncodingKinds[decoder.encoding]
    let stripsBOM = (kind == .utf8 || kind == .utf16le || kind == .utf16be) && !decoder.ignoreBOM

    // Fast path: UTF-8, decoder idle, all ASCII (no BOM possible): the bytes are the string.
    if kind == .utf8 && decoder.u8Needed == 0 {
        var i = 0
        let n = bytes.count
        while i < n && bytes[i] < 0x80 { i += 1 }
        if i == n {
            if n > 0 { decoder.bomSeen = true }
            return n == 0 ? justEmptyString(h) : justNewStringLatin1(h, bytes.baseAddress!.assumingMemoryBound(to: UInt8.self), n)
        }
    }

    var out = JustDecodeOut()
    let ok: Bool
    switch kind {
    case .utf8: ok = justDecodeUTF8(&decoder, bytes, flush, &out)
    case .utf16le: ok = justDecodeUTF16(&decoder, bytes, be: false, flush, &out)
    case .utf16be: ok = justDecodeUTF16(&decoder, bytes, be: true, flush, &out)
    case .singleByte: ok = justDecodeSingleByte(&decoder, bytes, table: decoder.encoding - justEncodingSingleByteFirst, &out)
    case .xUserDefined: justDecodeXUserDefined(bytes, &out); ok = true
    default: ok = justDecodeMultiByte(&decoder, bytes, kind: kind, flush, &out)
    }
    if !ok {
        // A fatal error: the decoder starts over on the next call (WebKit; `decode()` after the throw is clean).
        decoder.resetDecoder(); decoder.doNotFlush = false
        return justThrow(h, .typeError, "The encoded data was not valid.")
    }
    // Serialize I/O queue (§7.1): skip a leading BOM once per stream.
    var start = 0
    if stripsBOM && !decoder.bomSeen && !out.units.isEmpty {
        if out.units[0] == 0xFEFF { start = 1 }
        decoder.bomSeen = true
    }
    let n = out.units.count - start
    if n <= 0 { return justEmptyString(h) }
    return out.units.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress! + start, n) }
}

nonisolated func justImpl_TextEncoder_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    guard let id = justIDLInterfaceId(h, "TextEncoder") else { return justThrow(h, .typeError, "Illegal constructor") }
    return justIDLNewWrapper(h, id, payload: nil, newTarget: newTarget)
}
nonisolated func justImpl_TextEncoder_get_encoding(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewStringASCII(h, "utf-8")
}

/// The next scalar of `u` at `i` and how many units it takes (a lone surrogate = U+FFFD, 1 unit).
@inline(__always) nonisolated private func justNextScalar(_ u: JustCodeUnits, _ i: Int) -> (UInt32, Int) {
    let c = u[i]
    if c < 0xD800 || c > 0xDFFF { return (UInt32(c), 1) }
    if c <= 0xDBFF && i + 1 < u.count {
        let d = u[i + 1]
        if d >= 0xDC00 && d <= 0xDFFF { return (0x10000 + (UInt32(c - 0xD800) << 10) + UInt32(d - 0xDC00), 2) }
    }
    return (0xFFFD, 1)
}
@inline(__always) nonisolated private func justEncUTF8Length(_ cp: UInt32) -> Int {
    cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4
}
@inline(__always) nonisolated private func justEncUTF8Put(_ cp: UInt32, _ d: UnsafeMutablePointer<UInt8>) {
    switch justEncUTF8Length(cp) {
    case 1: d[0] = UInt8(cp)
    case 2: d[0] = UInt8(0xC0 | cp >> 6); d[1] = UInt8(0x80 | cp & 0x3F)
    case 3: d[0] = UInt8(0xE0 | cp >> 12); d[1] = UInt8(0x80 | cp >> 6 & 0x3F); d[2] = UInt8(0x80 | cp & 0x3F)
    default:
        d[0] = UInt8(0xF0 | cp >> 18); d[1] = UInt8(0x80 | cp >> 12 & 0x3F)
        d[2] = UInt8(0x80 | cp >> 6 & 0x3F); d[3] = UInt8(0x80 | cp & 0x3F)
    }
}

/// encode(input): a new Uint8Array of the UTF-8 bytes (`input` is a USVString).
nonisolated func justImpl_TextEncoder_encode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ input: JustValue) -> JustValue {
    justEncodeUTF8(h, input)
}

nonisolated func justEncodeUTF8(_ h: JustHeapPtr, _ input: JustValue) -> JustValue {
    let u = justStringUnits(h, input)
    var len = 0, i = 0
    if let l = u.latin1 {
        for k in 0..<u.count { len += l[k] < 0x80 ? 1 : 2 }
    } else {
        while i < u.count { let (cp, w) = justNextScalar(u, i); len += justEncUTF8Length(cp); i += w }
    }
    let a = justNewTypedArray(h, kind: JustTAKind.uint8, length: len)
    if a.isException || len == 0 { return a }
    guard let dst = justIDLBufferBytes(a)?.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return a }
    // `u` is still valid: allocating the array runs no script and does not move string cells.
    let u2 = justStringUnits(h, input)
    var o = 0
    i = 0
    if let l = u2.latin1 {
        for k in 0..<u2.count {
            let c = l[k]
            if c < 0x80 { dst[o] = c; o += 1 } else { dst[o] = 0xC0 | c >> 6; dst[o + 1] = 0x80 | c & 0x3F; o += 2 }
        }
    } else {
        while i < u2.count { let (cp, w) = justNextScalar(u2, i); justEncUTF8Put(cp, dst + o); o += justEncUTF8Length(cp); i += w }
    }
    return a
}

/// encodeInto(source, destination) -> { read, written } (Encoding §7.4): stops before the first scalar that does not
/// fit; `read` counts UTF-16 code units.
nonisolated func justImpl_TextEncoder_encodeInto(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ source: JustValue,
                                                 _ destination: JustValue) -> JustValue {
    var read = 0, written = 0
    if let buf = justIDLBufferBytes(destination), buf.count > 0 {
        let d = buf.baseAddress!.assumingMemoryBound(to: UInt8.self), cap = buf.count
        let u = justStringUnits(h, source)
        var i = 0
        while i < u.count {
            let (cp, w) = justNextScalar(u, i)
            let n = justEncUTF8Length(cp)
            if written + n > cap { break }
            justEncUTF8Put(cp, d + written)
            written += n; read += w; i += w
        }
    }
    let res = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    _ = justDefineValue(h, res, justStaticAtom(h, "read"), justNumberFromInt64(Int64(read)), flags: JP.cwe)
    _ = justDefineValue(h, res, justStaticAtom(h, "written"), justNumberFromInt64(Int64(written)), flags: JP.cwe)
    return JustValue.obj(res)
}

// MARK: - Whole-buffer decode for other packages (BRG-11 XMLHttpRequest)

/// Encoding "decode" (§6) of a whole byte buffer: BOM sniffing first, else the encoding named `label` (nil or an
/// unknown label = UTF-8); malformed input becomes U+FFFD. Owned string.
nonisolated func justDecodeBytes(_ h: JustHeapPtr, _ bytes: [UInt8], label: String?) -> JustValue {
    var enc = 0
    if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF { enc = 0 }
    else if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF { enc = justEncodingKinds.firstIndex(of: .utf16be) ?? 0 }
    else if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE { enc = justEncodingKinds.firstIndex(of: .utf16le) ?? 0 }
    else if let label, !label.isEmpty {
        let s = justNewString(h, label)
        if let id = justEncodingForLabel(justStringUnits(h, s)) { enc = id }
        justFree(h, s)
    }
    var r = JustTextDecoderRecord(encoding: enc, fatal: false, ignoreBOM: false)
    var out = JustDecodeOut()
    let kind = justEncodingKinds[enc]
    bytes.withUnsafeBytes { b in
        switch kind {
        case .utf8: _ = justDecodeUTF8(&r, b, true, &out)
        case .utf16le: _ = justDecodeUTF16(&r, b, be: false, true, &out)
        case .utf16be: _ = justDecodeUTF16(&r, b, be: true, true, &out)
        case .singleByte: _ = justDecodeSingleByte(&r, b, table: enc - justEncodingSingleByteFirst, &out)
        case .xUserDefined: justDecodeXUserDefined(b, &out)
        default: _ = justDecodeMultiByte(&r, b, kind: kind, true, &out)
        }
    }
    let start = (kind == .utf8 || kind == .utf16le || kind == .utf16be) && out.units.first == 0xFEFF ? 1 : 0
    let n = out.units.count - start
    if n <= 0 { return justEmptyString(h) }
    return out.units.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress! + start, n) }
}
