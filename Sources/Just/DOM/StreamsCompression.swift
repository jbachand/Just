// Compression Streams (CompressionStream / DecompressionStream): "deflate" (RFC 1950), "deflate-raw" (RFC 1951) and
// "gzip" (RFC 1952) over the default TransformStream controllers (StreamsText.swift `JustStreamsCodec`).
//
// Foundation only: NSData's `.zlib` algorithm is raw DEFLATE; the zlib and gzip wrappers (headers, Adler-32 / CRC-32
// trailers) are written and checked here. NSData works on whole buffers, so the chunks are collected and the output is
// one chunk at close (the bytes match a streaming encoder's concatenated output for compression; decompression
// yields the same bytes, later). A chunk that is not a BufferSource, corrupt or truncated input, a bad checksum or
// trailing bytes error the stream with a TypeError. `JUST_COMPRESSION_STREAMS_LEGACY=1` hides both interfaces.

import Foundation

#if canImport(Darwin)
nonisolated let justCompressionStreamsLegacy = ProcessInfo.processInfo.environment["JUST_COMPRESSION_STREAMS_LEGACY"] == "1"
#else
/// Foundation's compression is Apple only: both interfaces are hidden elsewhere.
nonisolated let justCompressionStreamsLegacy = true
#endif

nonisolated enum JustCompressionFormat: Int { case deflate = 0, deflateRaw = 1, gzip = 2 }

nonisolated final class JustCompressionCodec: JustStreamsCodec {
    let format: JustCompressionFormat
    let decompress: Bool
    private var input: [UInt8] = []

    init(format: JustCompressionFormat, decompress: Bool) { self.format = format; self.decompress = decompress }

    func transform(_ h: JustHeapPtr, _ chunk: JustValue) -> JustValue {
        guard justIDLIsBuffer(chunk, .bufferSource, shared: true, resizable: true), let bytes = justIDLBufferBytes(chunk) else {
            return justThrow(h, .typeError, "Chunk must be an ArrayBuffer or ArrayBufferView")
        }
        input.append(contentsOf: UnsafeRawBufferPointer(bytes))
        return .undefined
    }

    func flush(_ h: JustHeapPtr) -> JustValue {
        let data = input
        input = []
        let out: [UInt8]?
        if decompress { out = justInflate(data, format) } else { out = justDeflate(data, format) }
        guard let out else { return justThrow(h, .typeError, "Failed to decompress data") }
        if out.isEmpty { return .undefined }
        let a = justNewTypedArray(h, kind: JustTAKind.uint8, length: out.count)
        if a.isException { return a }
        if let dst = justIDLBufferBytes(a) { out.withUnsafeBytes { dst.copyMemory(from: $0) } }
        return a
    }
}

// MARK: - Checksums

nonisolated private let justCRC32Table: [UInt32] = (0..<256).map { n -> UInt32 in
    var c = UInt32(n)
    for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    return c
}

nonisolated func justCRC32<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
    var c: UInt32 = 0xFFFF_FFFF
    for b in bytes { c = justCRC32Table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    return c ^ 0xFFFF_FFFF
}

nonisolated func justAdler32<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
    var a: UInt32 = 1, b: UInt32 = 0
    var n = 0
    for x in bytes {
        a += UInt32(x); b += a; n += 1
        if n == 5552 { a %= 65521; b %= 65521; n = 0 }
    }
    return ((b % 65521) << 16) | (a % 65521)
}

// MARK: - Raw DEFLATE through Foundation

nonisolated private func justRawDeflate(_ bytes: [UInt8]) -> [UInt8]? {
    if bytes.isEmpty { return [0x03, 0x00] }   // one empty fixed-Huffman final block
    #if canImport(Darwin)
    guard let d = try? (Data(bytes) as NSData).compressed(using: .zlib) else { return nil }
    return [UInt8](d as Data)
    #else
    return nil
    #endif
}

nonisolated private func justRawInflate(_ bytes: ArraySlice<UInt8>) -> [UInt8]? {
    if bytes.isEmpty { return nil }
    if Array(bytes) == [0x03, 0x00] { return [] }
    #if canImport(Darwin)
    guard let d = try? (Data(bytes) as NSData).decompressed(using: .zlib) else { return nil }
    return [UInt8](d as Data)
    #else
    return nil
    #endif
}

nonisolated private func justAppendLE32(_ out: inout [UInt8], _ v: UInt32) {
    out += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]
}

nonisolated func justDeflate(_ bytes: [UInt8], _ format: JustCompressionFormat) -> [UInt8]? {
    guard let raw = justRawDeflate(bytes) else { return nil }
    switch format {
    case .deflateRaw:
        return raw
    case .deflate:
        let a = justAdler32(bytes)
        return [0x78, 0x9C] + raw + [UInt8(a >> 24), UInt8((a >> 16) & 0xFF), UInt8((a >> 8) & 0xFF), UInt8(a & 0xFF)]
    case .gzip:
        // ID1 ID2 CM FLG MTIME(4) XFL OS: the header zlib writes on Apple platforms (no name, mtime 0, OS 3).
        var out: [UInt8] = [0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03]
        out += raw
        justAppendLE32(&out, justCRC32(bytes))
        justAppendLE32(&out, UInt32(truncatingIfNeeded: bytes.count))
        return out
    }
}

nonisolated func justInflate(_ bytes: [UInt8], _ format: JustCompressionFormat) -> [UInt8]? {
    switch format {
    case .deflateRaw:
        return justRawInflate(bytes[...])
    case .deflate:
        guard bytes.count >= 6 else { return nil }
        let cmf = bytes[0], flg = bytes[1]
        guard cmf & 0x0F == 8, cmf >> 4 <= 7, (UInt16(cmf) << 8 | UInt16(flg)) % 31 == 0, flg & 0x20 == 0 else { return nil }
        guard let out = justRawInflate(bytes[2 ..< bytes.count - 4]) else { return nil }
        let n = bytes.count
        let want = UInt32(bytes[n - 4]) << 24 | UInt32(bytes[n - 3]) << 16 | UInt32(bytes[n - 2]) << 8 | UInt32(bytes[n - 1])
        return justAdler32(out) == want ? out : nil
    case .gzip:
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        guard flags & 0xE0 == 0 else { return nil }
        var p = 10
        if flags & 0x04 != 0 {   // FEXTRA
            guard p + 2 <= bytes.count else { return nil }
            p += 2 + Int(bytes[p]) | Int(bytes[p + 1]) << 8
        }
        for bit: UInt8 in [0x08, 0x10] where flags & bit != 0 {   // FNAME, FCOMMENT: zero-terminated
            while p < bytes.count && bytes[p] != 0 { p += 1 }
            p += 1
        }
        if flags & 0x02 != 0 { p += 2 }   // FHCRC
        let n = bytes.count
        guard p <= n - 8 else { return nil }
        guard let out = justRawInflate(bytes[p ..< n - 8]) else { return nil }
        let le = { (i: Int) -> UInt32 in
            UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
        }
        guard justCRC32(out) == le(n - 8), UInt32(truncatingIfNeeded: out.count) == le(n - 4) else { return nil }
        return out
    }
}

// MARK: - Bindings

nonisolated func justImpl_CompressionStream_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ format: Int) -> JustValue {
    justNewCodecStream(h, "CompressionStream", newTarget,
                       JustCompressionCodec(format: JustCompressionFormat(rawValue: format) ?? .gzip, decompress: false))
}
nonisolated func justImpl_CompressionStream_get_readable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_readable(h, o)
}
nonisolated func justImpl_CompressionStream_get_writable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_writable(h, o)
}
nonisolated func justImpl_DecompressionStream_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ format: Int) -> JustValue {
    justNewCodecStream(h, "DecompressionStream", newTarget,
                       JustCompressionCodec(format: JustCompressionFormat(rawValue: format) ?? .gzip, decompress: true))
}
nonisolated func justImpl_DecompressionStream_get_readable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_readable(h, o)
}
nonisolated func justImpl_DecompressionStream_get_writable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImpl_TransformStream_get_writable(h, o)
}
