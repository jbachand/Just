// BytecodeFormat.swift — AOT: the Just bytecode file (`.justbc`). Format + rules: docs/JUST_BYTECODE.md.
//
// A bytecode file is one classic script or one ES module compiled ahead of time by this engine build: the finished `JustCode` of
// every function (the register-form words the VM runs, after the borrow / fusion / escape / register passes), the
// cold records (positions, exception tables, template sites, script declarations), the names the code uses and,
// unless stripped, the source text (Function.prototype.toString, error excerpts, line and column numbers).
//
// What makes a compiled word heap-specific is the atom ids inside it (property and variable names are 32-bit ids
// of the heap that compiled them). The file carries a relocation for every such word; loading interns the file's
// names in the loading heap and patches the words. Everything else in a `JustCode` is position-independent.
//
// Little-endian. The header, the names and the source are fixed-width and padded to 4 bytes; the function records
// are LEB128 numbers (most instruction words are an opcode or a small operand). The file is tied to the engine build that wrote it
// (`justBytecodeIdentity`): the instruction set and the lowering are not a stable ABI, so a file from another
// build is refused, never run. A bytecode file is trusted input, exactly like native code: the VM does not verify
// instruction streams. Only load files your own build produced.

import Foundation

/// "JUSTBC\r\n"
nonisolated let justBCMagic: [UInt8] = [0x4A, 0x55, 0x53, 0x54, 0x42, 0x43, 0x0D, 0x0A]
/// Layout version of the container (header + sections). Bump when the layout below changes.
nonisolated let justBCFormatVersion: UInt32 = 2
nonisolated let justBCHeaderSize = 64

nonisolated enum JustBCFlag {
    static let strict: UInt32 = 1 << 0        // compiled as a strict script (JustContext.Kind.strict)
    static let hasSource: UInt32 = 1 << 1     // the source text section is present
    static let isModule: UInt32 = 1 << 2      // an ES module: the module record follows the functions
}

/// Per-code flag bits (`JustCode` booleans and which optional records follow).
nonisolated enum JustBCCodeFlag {
    static let isStrict: UInt32 = 1 << 0
    static let hasPrototype: UInt32 = 1 << 1
    static let hasSource: UInt32 = 1 << 2     // info.source is the file's source
    static let hasBindings: UInt32 = 1 << 3   // info.scriptBindings
    static let hasEH: UInt32 = 1 << 4         // eh
}

/// Why a bytecode file could not be produced or loaded. Loading never runs anything before it throws, so a host can
/// fall back to the source text.
nonisolated public enum JustBytecodeError: Error, CustomStringConvertible, Equatable {
    /// The source does not compile (the text is "SyntaxError: ..." as `just` prints it).
    case syntax(message: String, line: Int, column: Int)
    /// The front end cannot compile the construct, or the ahead-of-time compiler cannot store it.
    case unsupported(String)
    /// The compiled words depend on atom ids in a way the file cannot relocate (an engine bug: report it).
    case notRelocatable(String)
    /// The written file did not load back to the code a direct compile produces (an engine bug: report it).
    case verificationFailed(String)
    /// Not a Just bytecode file.
    case badMagic
    /// Shorter than its header says, or a section runs past the end.
    case truncated
    case checksumMismatch
    /// A container layout this build does not read.
    case formatVersion(found: UInt32, expected: UInt32)
    /// Written by another engine build: recompile the source with this build.
    case engineMismatch(file: UInt64, engine: UInt64)
    case malformed(String)

    public var description: String {
        switch self {
        case .syntax(let m, _, _): return m
        case .unsupported(let w): return "Just bytecode: unsupported \(w)"
        case .notRelocatable(let w): return "Just bytecode: not relocatable (\(w))"
        case .verificationFailed(let w): return "Just bytecode: verification failed (\(w))"
        case .badMagic: return "Just bytecode: not a bytecode file"
        case .truncated: return "Just bytecode: truncated file"
        case .checksumMismatch: return "Just bytecode: checksum mismatch"
        case .formatVersion(let f, let e): return "Just bytecode: format version \(f), this build reads \(e)"
        case .engineMismatch(let f, let e):
            return "Just bytecode: compiled by engine build \(String(f, radix: 16)), this build is \(String(e, radix: 16)); recompile the source"
        case .malformed(let w): return "Just bytecode: malformed file (\(w))"
        }
    }
}

/// The engine build a bytecode file is valid for: the generated source hash of everything that decides what the
/// compiler emits and what the VM does with it (Scripts/update_just_bytecode_identity.sh), mixed with the facts a
/// file depends on directly. `BytecodeTests.testIdentityIsCurrent` fails when the hash is stale.
nonisolated let justBytecodeIdentity: UInt64 = {
    var h = justBytecodeSourceHash
    func mix(_ v: UInt64) { h = (h ^ v) &* 0x9E37_79B9_7F4A_7C15; h ^= h >> 32 }
    mix(UInt64(justBCFormatVersion))
    mix(UInt64(justPredefinedAtomCount))
    mix(UInt64(MemoryLayout<JustValue>.size))
    return h
}()

/// Checksum of a byte range: 8 bytes a step (the file is megabytes and this runs on every load).
nonisolated func justBCChecksum(_ p: UnsafeRawBufferPointer) -> UInt64 {
    var h: UInt64 = 0x6A09_E667_F3BC_C908 ^ UInt64(p.count)
    guard let base = p.baseAddress else { return h }
    var i = 0
    let n = p.count
    while i + 8 <= n {
        let w = base.loadUnaligned(fromByteOffset: i, as: UInt64.self)
        h = (h ^ w) &* 0x9E37_79B9_7F4A_7C15
        h ^= h >> 29
        i += 8
    }
    var tail: UInt64 = 0
    var s: UInt64 = 0
    while i < n { tail |= UInt64(base.load(fromByteOffset: i, as: UInt8.self)) << s; s += 8; i += 1 }
    h = (h ^ tail) &* 0x9E37_79B9_7F4A_7C15
    return h ^ (h >> 32)
}

/// FNV-1a 64 (the source hash in the header: lets a build system tell whether a file is stale).
nonisolated func justBCSourceHash(_ p: UnsafeBufferPointer<UInt8>) -> UInt64 {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for b in p { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
    return h
}

// MARK: Writer

nonisolated struct JustBCWriter {
    var bytes: [UInt8] = []
    init(capacity: Int = 0) { bytes.reserveCapacity(capacity) }

    mutating func u32(_ v: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: v)); bytes.append(UInt8(truncatingIfNeeded: v >> 8))
        bytes.append(UInt8(truncatingIfNeeded: v >> 16)); bytes.append(UInt8(truncatingIfNeeded: v >> 24))
    }
    mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    mutating func u64(_ v: UInt64) { u32(UInt32(truncatingIfNeeded: v)); u32(UInt32(truncatingIfNeeded: v >> 32)) }
    /// LEB128: 7 bits a byte, low bits first. The function records are written with these (most words are small).
    mutating func v(_ x: UInt32) {
        var x = x
        while x >= 0x80 { bytes.append(UInt8(truncatingIfNeeded: x) | 0x80); x >>= 7 }
        bytes.append(UInt8(truncatingIfNeeded: x))
    }
    /// Zigzag + LEB128 for a signed word (a small negative number stays small).
    mutating func sv(_ x: Int32) { v(UInt32(bitPattern: (x << 1) ^ (x >> 31))) }
    mutating func raw(_ p: UnsafeRawBufferPointer) { bytes.append(contentsOf: p) }
    mutating func raw(_ a: [UInt8]) { bytes.append(contentsOf: a) }
    mutating func pad4() { while bytes.count & 3 != 0 { bytes.append(0) } }
    mutating func patchU32(at o: Int, _ v: UInt32) {
        bytes[o] = UInt8(truncatingIfNeeded: v); bytes[o + 1] = UInt8(truncatingIfNeeded: v >> 8)
        bytes[o + 2] = UInt8(truncatingIfNeeded: v >> 16); bytes[o + 3] = UInt8(truncatingIfNeeded: v >> 24)
    }
    mutating func patchU64(at o: Int, _ v: UInt64) {
        patchU32(at: o, UInt32(truncatingIfNeeded: v)); patchU32(at: o + 4, UInt32(truncatingIfNeeded: v >> 32))
    }
}

// MARK: Reader

/// Bounds-checked little-endian reads over a borrowed buffer (no alignment assumed).
nonisolated struct JustBCReader {
    let base: UnsafeRawPointer
    let count: Int
    var pos = 0

    init?(_ p: UnsafeRawBufferPointer) {
        guard let b = p.baseAddress else { return nil }
        base = b; count = p.count
    }

    @inline(__always) mutating func u32() throws(JustBytecodeError) -> UInt32 {
        guard pos + 4 <= count else { throw .truncated }
        let v = base.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
        pos += 4
        return UInt32(littleEndian: v)
    }
    @inline(__always) mutating func i32() throws(JustBytecodeError) -> Int32 { Int32(bitPattern: try u32()) }
    @inline(__always) mutating func u64() throws(JustBytecodeError) -> UInt64 {
        guard pos + 8 <= count else { throw .truncated }
        let v = base.loadUnaligned(fromByteOffset: pos, as: UInt64.self)
        pos += 8
        return UInt64(littleEndian: v)
    }
    /// A count the caller is about to allocate or loop for: it cannot exceed what the rest of the file could hold.
    @inline(__always) mutating func count(unit: Int) throws(JustBytecodeError) -> Int {
        let n = Int(try u32())
        guard n <= (count - pos) / max(unit, 1) else { throw .truncated }
        return n
    }
    @inline(__always) mutating func v() throws(JustBytecodeError) -> UInt32 {
        var x: UInt32 = 0, shift: UInt32 = 0
        while true {
            guard pos < count else { throw .truncated }
            let b = base.load(fromByteOffset: pos, as: UInt8.self)
            pos += 1
            x |= UInt32(b & 0x7F) << shift
            if b < 0x80 { return x }
            shift += 7
            guard shift < 35 else { throw .malformed("number") }
        }
    }
    @inline(__always) mutating func sv() throws(JustBytecodeError) -> Int32 {
        let z = try v()
        return Int32(bitPattern: z >> 1) ^ -Int32(bitPattern: z & 1)
    }
    /// A varint count of things that each take at least one byte.
    @inline(__always) mutating func vcount() throws(JustBytecodeError) -> Int {
        let n = Int(try v())
        guard n <= count - pos else { throw .truncated }
        return n
    }
    /// `n` bytes at the cursor (borrowed), cursor moved past them.
    mutating func take(_ n: Int) throws(JustBytecodeError) -> UnsafeRawBufferPointer {
        guard n >= 0, pos + n <= count else { throw .truncated }
        let r = UnsafeRawBufferPointer(start: base + pos, count: n)
        pos += n
        return r
    }
    mutating func pad4() throws(JustBytecodeError) {
        let p = (pos + 3) & ~3
        guard p <= count else { throw .truncated }
        pos = p
    }
}

// MARK: Header

/// The fixed 64-byte header.
///
///      0  8   magic "JUSTBC\r\n"
///      8  4   format version
///     12  4   flags (JustBCFlag)
///     16  8   engine identity
///     24  4   passes (bit 0 borrow, 1 fuse, 2 escape, 3 register)
///     28  4   predefined atom count of the writing build
///     32  8   FNV-1a 64 of the source text
///     40  4   source byte length
///     44  4   number of functions (codes); the entry script is the last
///     48  4   number of names (atoms)
///     52  4   total file length
///     56  8   checksum of bytes [64, total)
nonisolated struct JustBCHeader {
    var formatVersion: UInt32 = justBCFormatVersion
    var flags: UInt32 = 0
    var identity: UInt64 = 0
    var passes: UInt32 = 0
    var predefinedAtoms: UInt32 = 0
    var sourceHash: UInt64 = 0
    var sourceLength: UInt32 = 0
    var codeCount: UInt32 = 0
    var atomCount: UInt32 = 0
    var totalLength: UInt32 = 0
    var checksum: UInt64 = 0

    func write(to w: inout JustBCWriter) {
        w.raw(justBCMagic)
        w.u32(formatVersion); w.u32(flags); w.u64(identity); w.u32(passes); w.u32(predefinedAtoms)
        w.u64(sourceHash); w.u32(sourceLength); w.u32(codeCount); w.u32(atomCount); w.u32(totalLength); w.u64(checksum)
    }

    /// Reads and checks the container: magic, layout version, length. Engine identity and checksum are the caller's.
    static func read(_ p: UnsafeRawBufferPointer) throws(JustBytecodeError) -> JustBCHeader {
        guard p.count >= justBCMagic.count, var r = JustBCReader(p) else { throw .badMagic }
        for (i, m) in justBCMagic.enumerated() where p[i] != m { throw .badMagic }
        guard p.count >= justBCHeaderSize else { throw .truncated }
        r.pos = justBCMagic.count
        var h = JustBCHeader()
        h.formatVersion = try r.u32()
        guard h.formatVersion == justBCFormatVersion else { throw .formatVersion(found: h.formatVersion, expected: justBCFormatVersion) }
        h.flags = try r.u32(); h.identity = try r.u64(); h.passes = try r.u32(); h.predefinedAtoms = try r.u32()
        h.sourceHash = try r.u64(); h.sourceLength = try r.u32(); h.codeCount = try r.u32(); h.atomCount = try r.u32()
        h.totalLength = try r.u32(); h.checksum = try r.u64()
        guard Int(h.totalLength) >= justBCHeaderSize, Int(h.totalLength) <= p.count else { throw .truncated }
        return h
    }
}

nonisolated func justBCPassBits(_ f: JustLowerFlags) -> UInt32 {
    (f.borrow ? 1 : 0) | (f.fuse ? 2 : 0) | (f.escape ? 4 : 0) | (f.register ? 8 : 0)
}

/// Runs `body` over the bytes of `data` and passes its typed error through. `Data.withUnsafeBytes` rethrows an
/// untyped error, so the result is carried out of the closure instead of being recovered from that rethrow.
nonisolated func justBCWithBytes<T>(_ data: Data, _ body: (UnsafeRawBufferPointer) throws(JustBytecodeError) -> T) throws(JustBytecodeError) -> T {
    var result: Result<T, JustBytecodeError>? = nil
    data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
        do throws(JustBytecodeError) { result = .success(try body(p)) } catch { result = .failure(error) }
    }
    switch result.unsafelyUnwrapped {
    case .success(let v): return v
    case .failure(let e): throw e
    }
}
