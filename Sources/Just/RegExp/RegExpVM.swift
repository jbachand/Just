// RegExpVM.swift — the backtracking regex VM over Latin-1 / UTF-16 buffers (MISC-04).
//
// Algorithm: JeffJS RegExp.swift `REVirtualMachine` (a port of QuickJS lre_exec). Representation (D76):
//  - input is read in place as `UInt8` (Latin-1) or `UInt16` (UTF-16); the machine is generic over the unit
//    type and specialised twice, there is no `[UInt32]` widening and no per-string cache;
//  - all mutable state lives in `RegExpScratch`, a struct of raw malloc'd buffers owned by the caller (the
//    realm keeps one per compiled regexp and checks `inUse`, because a replace callback can re-enter the same
//    pattern);
//  - the matcher owns the start-position scan, including the first-opcode prefilter;
//  - the 10M step limit and allocation failure are reported as `.error` / `.outOfMemory`, never as no-match.
// No Swift Array, String, class or closure is touched inside `regExpExec`.

#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif

/// Result of one `regExpExec`.
nonisolated enum RegExpExecStatus: Int32 {
    case noMatch = 0
    case match = 1
    /// The step limit was exceeded (the builtin throws JSC's catchable error).
    case error = -1
    case outOfMemory = -2
}

/// Backtrack stack entry (20 bytes). `pc == -1`: capture restore (`captureIdx`, `captureVal`). Otherwise a state:
/// `captureVal`/`captureIdx` hold the offset/length of its counter-stack snapshot, `extra > 0` marks the
/// give-back state of a simple greedy quantifier.
nonisolated struct RegExpBacktrackEntry {
    var pc: Int32
    var pos: Int32
    var captureIdx: Int32
    var captureVal: Int32
    var extra: Int32
}

/// Reusable matcher state. Create with `RegExpScratch()`, release with `free()`. Not thread safe.
nonisolated struct RegExpScratch {
    var stack: UnsafeMutablePointer<RegExpBacktrackEntry>? = nil
    var stackCount = 0
    var stackCap = 0
    /// Counter stack for push_char_pos / push_i32 (QuickJS's `stack[]`), kept apart from the backtrack stack.
    var vstack: UnsafeMutablePointer<Int32>? = nil
    var vCount = 0
    var vCap = 0
    /// LIFO arena holding the counter-stack snapshot of every live split state.
    var snaps: UnsafeMutablePointer<Int32>? = nil
    var snapCount = 0
    var snapCap = 0
    /// LIFO arena of capture-array copies taken around lookarounds.
    var saved: UnsafeMutablePointer<Int32>? = nil
    var savedCount = 0
    var savedCap = 0
    /// Set while an exec runs on this scratch; callers use a fresh scratch when it is set.
    var inUse = false
    /// Steps allowed per start position before `.error` (JustOptions.regexStepLimit).
    var stepLimit = 10_000_000

    init() {}

    mutating func free() {
        justCFree(stack); justCFree(vstack); justCFree(snaps); justCFree(saved)
        stack = nil; vstack = nil; snaps = nil; saved = nil
        stackCount = 0; stackCap = 0; vCount = 0; vCap = 0; snapCount = 0; snapCap = 0; savedCount = 0; savedCap = 0
    }
}

/// Header accessors over a compiled blob (see `regExpHeaderSize`).
@inline(__always)
nonisolated func regExpCaptureCount(_ code: UnsafeBufferPointer<UInt8>) -> Int {
    return code.count >= regExpHeaderSize ? Int(code[2]) : 0
}

/// True when `pos` is the low half of a surrogate pair (u / v mode never starts a scan attempt there).
@inline(__always)
nonisolated func regExpIsInsideSurrogatePair<U: FixedWidthInteger & UnsignedInteger>(
    _ input: UnsafePointer<U>, _ length: Int, _ pos: Int) -> Bool {
    guard U.bitWidth > 8, pos > 0, pos < length else { return false }
    let lo = UInt32(truncatingIfNeeded: input[pos]), hi = UInt32(truncatingIfNeeded: input[pos - 1])
    return lo >= 0xDC00 && lo <= 0xDFFF && hi >= 0xD800 && hi <= 0xDBFF
}

// MARK: - First-opcode prefilter

/// The compiler normalizes character classes into ordered, disjoint inclusive ranges before
/// emitting either range opcode. Search large tables without visiting every preceding pair.
nonisolated private func regExpLargeRangeContains(_ code: UnsafePointer<UInt8>, _ offset: Int, _ count: Int,
    _ value: UInt32, wide: Bool) -> Bool {
    let raw = UnsafeRawPointer(code)
    let width = wide ? 4 : 2
    var lower = 0, upper = count
    while lower < upper {
        let middle = lower + (upper - lower) / 2
        let pair = offset + middle * 2 * width
        let low = wide ? raw.loadUnaligned(fromByteOffset: pair, as: UInt32.self).littleEndian
            : UInt32(raw.loadUnaligned(fromByteOffset: pair, as: UInt16.self).littleEndian)
        if value < low {
            upper = middle
        } else {
            let high = wide ? raw.loadUnaligned(fromByteOffset: pair + width, as: UInt32.self).littleEndian
                : UInt32(raw.loadUnaligned(fromByteOffset: pair + width, as: UInt16.self).littleEndian)
            if value <= high { return true }
            lower = middle + 1
        }
    }
    return false
}

/// Quickly skips start positions where the pattern's first consuming opcode cannot match. Plain data: ranges are
/// read straight from the bytecode; units below 256 are tested against a 256-bit map built once per prefilter (a
/// global loop builds one prefilter for all its matches). A single char is found with memchr on Latin-1 input.
nonisolated struct RegExpPrefilter {
    enum Kind { case none, char, char32, range, quantifiedPrefix }
    var kind: Kind = .none
    var ch: UInt32 = 0
    /// For `.range`: bytecode offset of the first pair and the pair count.
    var rangeOff = 0
    var pairCount = 0
    /// Membership of units 0..255 (bit c of word c >> 6) for ranges and compound prefixes.
    var map: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    /// The whole program is `save_start 0, char x litLen, save_end 0, match` (no surrogate units): `scan` finds the
    /// literal without running the machine. `litOff` = bytecode offset of the first `char` op (3 bytes each).
    var pureLiteral = false
    var wideStart = false
    var alternatives: UnsafePointer<UInt16>? = nil
    /// The program starts with `save_start 0` then this filtered `char` / `range` op: `scan` sets caps[0] itself
    /// and, when the op is known to consume exactly one unit (not u-mode UTF-16), starts the machine after it at
    /// `firstEnd` (the prefilter already tested that unit exactly). 0 = no.
    var firstEnd = 0
    var litOff = 0
    var litLen = 0

    private init() {}

    init(code: UnsafeBufferPointer<UInt8>, flags: RegExpFlags) {
        // Case-insensitive ranges are pre-folded; folding the input too would slow the fast path, so skip it.
        guard !flags.contains(.ignoreCase), code.count > regExpHeaderSize else { return }
        var pc = regExpHeaderSize
        if code[pc] == 11 /* saveStart */ { pc += 2 }
        guard pc < code.count else { return }
        switch code[pc] {
        case 1: // char
            guard pc + 3 <= code.count else { return }
            kind = .char
            ch = UInt32(code[pc + 1]) | (UInt32(code[pc + 2]) << 8)
            if pc == regExpHeaderSize + 2 && code[regExpHeaderSize + 1] == 0 && !(ch >= 0xD800 && ch <= 0xDFFF) { firstEnd = pc + 3 }
            // Pure literal? Only when the prefix walk started after save_start 0 and one capture exists.
            let bcEnd = min(code.count, regExpHeaderSize + (Int(code[3]) | (Int(code[4]) << 8)))
            if pc == regExpHeaderSize + 2 && code[regExpHeaderSize + 1] == 0 && code[2] <= 1 {
                var q = pc, n = 0
                while q + 3 <= bcEnd && code[q] == 1 {
                    let u = UInt32(code[q + 1]) | (UInt32(code[q + 2]) << 8)
                    if u >= 0xD800 && u <= 0xDFFF { n = 0; break }
                    q += 3; n += 1
                }
                if n > 0 && q + 3 == bcEnd && code[q] == 12 && code[q + 1] == 0 && code[q + 2] == 10 {
                    pureLiteral = true; litOff = pc; litLen = n
                }
            }
        case 2: // char32
            guard pc + 5 <= code.count else { return }
            kind = .char32
            ch = UInt32(code[pc + 1]) | (UInt32(code[pc + 2]) << 8) | (UInt32(code[pc + 3]) << 16) | (UInt32(code[pc + 4]) << 24)
        case 21: // range
            guard pc + 3 <= code.count else { return }
            let n = Int(UInt16(code[pc + 1]) | (UInt16(code[pc + 2]) << 8))
            guard n > 0, pc + 3 + n * 4 <= code.count else { return }
            kind = .range
            rangeOff = pc + 3
            pairCount = n
            if pc == regExpHeaderSize + 2 && code[regExpHeaderSize + 1] == 0 { firstEnd = pc + 3 + n * 4 }
            var off = rangeOff
            withUnsafeMutableBytes(of: &map) { raw in
                let w = raw.bindMemory(to: UInt64.self).baseAddress!
                for _ in 0 ..< n {
                    let lo = Int(code[off]) | (Int(code[off + 1]) << 8)
                    let hi = min(Int(code[off + 2]) | (Int(code[off + 3]) << 8), 255)
                    off += 4
                    if lo > hi { continue }
                    for k in (lo >> 6) ... (hi >> 6) {
                        let a = max(lo, k << 6) - (k << 6), b = min(hi, (k << 6) + 63) - (k << 6)
                        let bits = b - a == 63 ? UInt64.max : ((UInt64(1) << UInt64(b - a + 1)) - 1) << UInt64(a)
                        w[k] |= bits
                    }
                }
            }
        case 28: // simpleGreedyQuant
            let end = min(code.count, regExpHeaderSize + Int(code[3]) + (Int(code[4]) << 8))
            if readQuantifiedPrefix(code, pc, end) { kind = .quantifiedPrefix }
        default:
            return
        }
    }

    /// Optional single-atom quantifiers may either consume their atom or yield to the
    /// following instruction. Only install the union once it reaches a required atom.
    private mutating func readQuantifiedPrefix(_ code: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> Bool {
        var pc = start
        while pc < end {
            let quantified = code[pc] == 28
            let atom = quantified ? pc + 17 : pc
            guard atom < end else { return false }
            guard let after = readStartAtom(code, atom, end) else { return false }
            if !quantified { return true }
            let raw = UnsafeRawBufferPointer(code)
            let body = raw.loadUnaligned(fromByteOffset: pc + 13, as: UInt32.self).littleEndian
            guard Int(body) == after - atom else { return false }
            if raw.loadUnaligned(fromByteOffset: pc + 5, as: UInt32.self).littleEndian > 0 { return true }
            pc = after
        }
        return false
    }

    /// Add the first units of one mandatory char/range instruction to the bitmap.
    private mutating func readStartAtom(_ code: UnsafeBufferPointer<UInt8>, _ atom: Int, _ end: Int) -> Int? {
        func u16(_ p: Int) -> UInt32 {
            UInt32(code[p]) | UInt32(code[p + 1]) << 8
        }
        func u32(_ p: Int) -> UInt32 { u16(p) | u16(p + 2) << 16 }
        guard atom < end else { return nil }
        let after: Int
        switch code[atom] {
        case 1, 2: // char, char32
            after = atom + (code[atom] == 1 ? 3 : 5)
            guard after <= end else { return nil }
            let value = code[atom] == 1 ? u16(atom + 1) : u32(atom + 1)
            includeStarts(value, value)
        case 21, 22: // range, range32
            guard atom + 3 <= end else { return nil }
            let width = code[atom] == 21 ? 2 : 4
            after = atom + 3 + Int(u16(atom + 1)) * 2 * width
            guard after <= end else { return nil }
            var p = atom + 3
            while p < after {
                let low = width == 2 ? u16(p) : u32(p)
                let high = width == 2 ? u16(p + width) : u32(p + width)
                includeStarts(low, high)
                p += 2 * width
            }
        default: return nil
        }
        return after
    }

    /// An odd entry continues after a unique arm's first atom, consuming the byte. Where
    /// several arms accept it, an even entry continues at the earliest such split so ordinary backtracking
    /// resolves ties. Wide input and unsupported first instructions keep the original VM path.
    static func byteAlternatives(_ code: UnsafeBufferPointer<UInt8>, flags: RegExpFlags) -> [UInt16]? {
        let root = regExpHeaderSize
        guard !flags.contains(.ignoreCase), code.count > root + 7,
              code[root] == 11, code[root + 1] == 0, code[root + 2] == 9 else { return nil }
        let end = root + Int(code[3]) + (Int(code[4]) << 8)
        guard end <= code.count, end < 32768 else { return nil }
        var arms = [(split: Int, after: Int, starts: Self)]()
        var pc = root + 2
        while pc < end && arms.count < 64 {
            let split = code[pc] == 9
            let atom = split ? pc + 5 : pc
            var starts = Self()
            guard let after = starts.readStartAtom(code, atom, end) else { return nil }
            arms.append((pc, after, starts))
            if !split { break }
            let offset = Int(UnsafeRawBufferPointer(code).loadUnaligned(fromByteOffset: pc + 1, as: Int32.self).littleEndian)
            pc = atom + offset
            guard pc >= after && pc < end else { return nil }
        }
        guard arms.count >= 3, code[arms.last!.split] != 9 else { return nil }
        var table = [UInt16](repeating: 0, count: 256)
        for arm in arms.reversed() {
            for byte in table.indices where arm.starts.inMap(UInt32(byte)) {
                table[byte] = UInt16(table[byte] == 0 ? arm.after * 2 + 1 : arm.split * 2)
            }
        }
        return table
    }

    private mutating func includeStarts(_ low: UInt32, _ high: UInt32) {
        if high >= 256 { wideStart = true }
        guard low < 256 && low <= high else { return }
        let first = Int(low), last = min(Int(high), 255)
        withUnsafeMutableBytes(of: &map) { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for i in (first >> 6)...(last >> 6) {
                let left = max(first - 64 * i, 0), right = min(last - 64 * i, 63)
                words[i] |= (UInt64.max << left) & (UInt64.max >> (63 - right))
            }
        }
    }

    @inline(__always)
    func inMap(_ c: UInt32) -> Bool {
        let lo = c < 128 ? (c < 64 ? map.0 : map.1) : (c < 192 ? map.2 : map.3)
        return lo & (UInt64(1) << UInt64(c & 63)) != 0
    }

    /// First position >= `from` where the first opcode could match, or `length` when none can.
    @inline(__always)
    func nextCandidate<U: FixedWidthInteger & UnsignedInteger>(
        _ input: UnsafePointer<U>, _ length: Int, _ from: Int, _ code: UnsafePointer<UInt8>) -> Int {
        var pos = from
        switch kind {
        case .none:
            return pos
        case .char:
            if U.bitWidth == 8 {
                guard ch < 256, pos < length else { return length }
                let base = UnsafeRawPointer(input)
                guard let hit = memchr(base + pos, Int32(ch), length - pos) else { return length }
                return UnsafeRawPointer(hit) - base
            }
            while pos < length {
                if UInt32(truncatingIfNeeded: input[pos]) == ch { return pos }
                pos += 1
            }
        case .char32:
            // A supplementary character is a surrogate pair in a UTF-16 buffer: look for its lead unit.
            guard U.bitWidth > 8, ch >= 0x10000 else { return length }
            let lead = 0xD800 + ((ch - 0x10000) >> 10)
            while pos < length {
                if UInt32(truncatingIfNeeded: input[pos]) == lead { return pos }
                pos += 1
            }
        case .quantifiedPrefix:
            while pos < length {
                let c = UInt32(truncatingIfNeeded: input[pos])
                if c < 256 ? inMap(c) : wideStart { return pos }
                pos += 1
            }
        case .range:
            while pos < length {
                let c = UInt32(truncatingIfNeeded: input[pos])
                if c < 256 {
                    if inMap(c) { return pos }
                } else if pairCount >= 16 {
                    if regExpLargeRangeContains(code, rangeOff, pairCount, c, wide: false) { return pos }
                } else {
                    var off = rangeOff
                    for _ in 0 ..< pairCount {
                        let lo = UInt32(code[off]) | (UInt32(code[off + 1]) << 8)
                        let hi = UInt32(code[off + 2]) | (UInt32(code[off + 3]) << 8)
                        off += 4
                        if c < lo { break }
                        if c <= hi { return pos }
                    }
                }
                pos += 1
            }
        }
        return length
    }
}

// MARK: - Entry points

/// Match `code` against `input` starting the scan at `start`. Unless the pattern is sticky the matcher tries each
/// following start position (code point aligned under u/v) until one matches. On `.match`, `captures` holds
/// `2 * captureCount` Int32 (start,end) pairs, -1 for groups that did not participate.
nonisolated func regExpExec(code: UnsafeBufferPointer<UInt8>, input: UnsafeRawPointer, isLatin1: Bool, length: Int,
                            start: Int, prefilter: RegExpPrefilter? = nil, scratch: UnsafeMutablePointer<RegExpScratch>,
                            captures: UnsafeMutablePointer<Int32>) -> RegExpExecStatus {
    if isLatin1 {
        return regExpExecT(code, input.assumingMemoryBound(to: UInt8.self), length, start, prefilter, scratch, captures)
    }
    return regExpExecT(code, input.assumingMemoryBound(to: UInt16.self), length, start, prefilter, scratch, captures)
}

nonisolated private func regExpExecT<U: FixedWidthInteger & UnsignedInteger>(
    _ code: UnsafeBufferPointer<UInt8>, _ input: UnsafePointer<U>, _ length: Int, _ start: Int,
    _ prefilter: RegExpPrefilter?, _ scratch: UnsafeMutablePointer<RegExpScratch>, _ captures: UnsafeMutablePointer<Int32>) -> RegExpExecStatus {
    guard code.count > regExpHeaderSize, start >= 0, start <= length, length <= Int(Int32.max) else { return .noMatch }
    var m = RegExpMachine<U>(code: code, input: input, length: length, scratch: scratch)
    let pre = prefilter ?? RegExpPrefilter(code: code, flags: m.flags)
    scratch.pointee.inUse = true
    defer { scratch.pointee.inUse = false }
    return m.scan(start: start, prefilter: pre, captures: captures)
}

/// Repeated scans of one input with one machine and one prefilter (the global loops of @@match / @@replace /
/// matchAll-style callers): scans from `start`; on each match `body(captures)` returns the next start position, or
/// a negative value to stop. Returns `.noMatch` when a scan found nothing (or the next start is past the end),
/// `.match` when `body` stopped the loop, or the failure status; `at` = the start of the last scan tried.
nonisolated func regExpExecLoop(code: UnsafeBufferPointer<UInt8>, input: UnsafeRawPointer, isLatin1: Bool, length: Int,
                                start: Int, prefilter: RegExpPrefilter? = nil, scratch: UnsafeMutablePointer<RegExpScratch>,
                                captures: UnsafeMutablePointer<Int32>, at: inout Int, split: Bool = false,
                                body: (UnsafeMutablePointer<Int32>) -> Int) -> RegExpExecStatus {
    if isLatin1 {
        return regExpExecLoopT(code, input.assumingMemoryBound(to: UInt8.self), length, start, prefilter, scratch, captures, &at, split, body)
    }
    return regExpExecLoopT(code, input.assumingMemoryBound(to: UInt16.self), length, start, prefilter, scratch, captures, &at, split, body)
}

nonisolated private func regExpExecLoopT<U: FixedWidthInteger & UnsignedInteger>(
    _ code: UnsafeBufferPointer<UInt8>, _ input: UnsafePointer<U>, _ length: Int, _ start: Int,
    _ prefilter: RegExpPrefilter?, _ scratch: UnsafeMutablePointer<RegExpScratch>, _ captures: UnsafeMutablePointer<Int32>, _ at: inout Int, _ split: Bool,
    _ body: (UnsafeMutablePointer<Int32>) -> Int) -> RegExpExecStatus {
    at = start
    guard code.count > regExpHeaderSize, start >= 0, start <= length, length <= Int(Int32.max) else { return .noMatch }
    var m = RegExpMachine<U>(code: code, input: input, length: length, scratch: scratch)
    let pre = prefilter ?? RegExpPrefilter(code: code, flags: m.flags)
    scratch.pointee.inUse = true
    defer { scratch.pointee.inUse = false }
    var pos = start
    let limit = split ? length - 1 : length
    while true {
        at = pos
        if pos > limit { return .noMatch }
        let st = m.scan(start: pos, prefilter: pre, captures: captures)
        if st != .match {
            // A sticky splitter retries at the next character. Global loops stop on the first miss.
            if split && m.sticky && st == .noMatch {
                pos += m.charAt(pos).1
                continue
            }
            return st
        }
        let next = body(captures)
        if next < 0 { return .match }
        pos = next
    }
}

/// Every match of a global regexp, as flat (start, end) Int32 pairs appended to `out`. Zero-length matches advance
/// by one code point under u/v. A sticky pattern stops at the first position that does not match.
nonisolated func regExpExecAll(code: UnsafeBufferPointer<UInt8>, input: UnsafeRawPointer, isLatin1: Bool, length: Int,
                               scratch: UnsafeMutablePointer<RegExpScratch>, out: inout [Int32]) -> RegExpExecStatus {
    guard code.count > regExpHeaderSize else { return .noMatch }
    let nCap = max(1, regExpCaptureCount(code))
    let caps = UnsafeMutablePointer<Int32>.allocate(capacity: nCap * 2)
    defer { caps.deallocate() }
    let unicode = RegExpFlags(rawValue: Int(code[0]) | (Int(code[1]) << 8)).isUnicode
    var pos = 0
    while pos <= length {
        let st = regExpExec(code: code, input: input, isLatin1: isLatin1, length: length, start: pos,
                            scratch: scratch, captures: caps)
        if st == .noMatch { return .match }
        if st != .match { return st }
        let s = Int(caps[0]), e = Int(caps[1])
        out.append(caps[0]); out.append(caps[1])
        if e == s {
            pos = e + 1
            if unicode && !isLatin1 && e + 1 < length {
                let u = input.assumingMemoryBound(to: UInt16.self)
                if u[e] >= 0xD800 && u[e] <= 0xDBFF && u[e + 1] >= 0xDC00 && u[e + 1] <= 0xDFFF { pos = e + 2 }
            }
        } else {
            pos = e
        }
    }
    return .match
}

// MARK: - The machine

nonisolated struct RegExpMachine<U: FixedWidthInteger & UnsignedInteger> {
    let bc: UnsafePointer<UInt8>
    let bcStart: Int
    let bcEnd: Int
    let input: UnsafePointer<U>
    let inputLen: Int
    let flags: RegExpFlags
    let isUnicode: Bool
    let multiline: Bool
    let sticky: Bool
    let captureCount: Int
    let nSlots: Int
    let caseView: RegExpCaseView?
    let scratch: UnsafeMutablePointer<RegExpScratch>
    var caps: UnsafeMutablePointer<Int32>
    var stepCount = 0
    let stepLimit: Int
    /// Lowest backtrack-stack index the current (sub-)execution may pop.
    var stackFloor = 0
    /// Lowest counter-stack index the current (sub-)execution may pop.
    var valueFloor = 0
    /// False while both counter stacks are known to be empty (reset is then one field read).
    var valueDirty = false
    var failed: RegExpExecStatus = .noMatch

    init(code: UnsafeBufferPointer<UInt8>, input: UnsafePointer<U>, length: Int,
         scratch: UnsafeMutablePointer<RegExpScratch>) {
        bc = code.baseAddress!
        let bcLen = Int(code[3]) | (Int(code[4]) << 8)
        bcStart = regExpHeaderSize
        bcEnd = min(code.count, regExpHeaderSize + bcLen)
        self.input = input
        inputLen = length
        flags = RegExpFlags(rawValue: Int(code[0]) | (Int(code[1]) << 8))
        isUnicode = flags.isUnicode && U.bitWidth > 8
        multiline = flags.contains(.multiline)
        sticky = flags.contains(.sticky)
        captureCount = max(1, Int(code[2]))
        nSlots = captureCount * 2
        caseView = flags.contains(.ignoreCase) ? LRECaseTables.forFlags(flags).view : nil
        self.scratch = scratch
        stepLimit = scratch.pointee.stepLimit
        caps = UnsafeMutablePointer<Int32>(bitPattern: 8)!   // replaced by `scan`
    }

    // MARK: scan

    mutating func scan(start: Int, prefilter: RegExpPrefilter, captures out: UnsafeMutablePointer<Int32>) -> RegExpExecStatus {
        caps = out
        scratch.pointee.stackCount = 0; scratch.pointee.vCount = 0; scratch.pointee.snapCount = 0
        scratch.pointee.savedCount = 0
        var pos = start
        if prefilter.pureLiteral && !sticky {
            let n = prefilter.litLen
            while true {
                pos = prefilter.nextCandidate(input, inputLen, pos, bc)
                if pos + n > inputLen { return .noMatch }
                var k = 1, o = prefilter.litOff + 3
                while k < n && unit(pos + k) == (UInt32(bc[o + 1]) | (UInt32(bc[o + 2]) << 8)) { k += 1; o += 3 }
                if k == n {
                    caps[0] = Int32(truncatingIfNeeded: pos); caps[1] = Int32(truncatingIfNeeded: pos + n)
                    return .match
                }
                pos += 1
            }
        }
        while pos <= inputLen {
            if !sticky {
                pos = prefilter.nextCandidate(input, inputLen, pos, bc)
                if pos > inputLen { break }
            }
            if pos > start && isUnicode && regExpIsInsideSurrogatePair(input, inputLen, pos) {
                pos += 1
                continue
            }
            // reset
            if nSlots == 2 { caps[0] = -1; caps[1] = -1 } else { for i in 0 ..< nSlots { caps[i] = -1 } }
            stepCount = 0
            scratch.pointee.stackCount = 0
            if valueDirty {
                scratch.pointee.vCount = 0; scratch.pointee.snapCount = 0; valueDirty = false
            }
            scratch.pointee.savedCount = 0
            stackFloor = 0
            valueFloor = 0
            failed = .noMatch
            var pc = bcStart
            var p = pos
            if prefilter.firstEnd != 0 && !sticky && pos < inputLen && !(isUnicode && unit(pos) >= 0xD800 && unit(pos) <= 0xDFFF) {
                // save_start 0 + the prefiltered first op, done here (no restore entry: a failure resets caps).
                caps[0] = Int32(truncatingIfNeeded: pos)
                pc = prefilter.firstEnd
                p = pos + 1
            } else if let table = prefilter.alternatives, pos < inputLen, unit(pos) < 256 {
                let entry = Int(table[Int(unit(pos))])
                if entry == 0 {
                    if sticky { return .noMatch }
                    pos += 1
                    continue
                }
                caps[0] = Int32(truncatingIfNeeded: pos)
                pc = entry >> 1
                p += entry & 1
            }
            if runInner(&pc, &p) { return .match }
            if failed != .noMatch { return failed }
            if sticky { return .noMatch }
            pos += 1
        }
        return .noMatch
    }

    // MARK: buffers

    @inline(__always)
    mutating func pushEntry(_ e: RegExpBacktrackEntry) {
        if scratch.pointee.stackCount == scratch.pointee.stackCap { growStack() }
        scratch.pointee.stack![scratch.pointee.stackCount] = e
        scratch.pointee.stackCount += 1
    }

    @inline(never)
    mutating func growStack() {
        let cap = scratch.pointee.stackCap == 0 ? 32 : scratch.pointee.stackCap * 2
        if cap > (1 << 26) { failed = .outOfMemory; return }
        guard let p = realloc(scratch.pointee.stack, cap * MemoryLayout<RegExpBacktrackEntry>.stride) else {
            failed = .outOfMemory; return
        }
        scratch.pointee.stack = p.assumingMemoryBound(to: RegExpBacktrackEntry.self)
        scratch.pointee.stackCap = cap
    }

    @inline(__always)
    mutating func pushCapRestore(_ idx: Int, _ old: Int32, _ pos: Int) {
        pushEntry(RegExpBacktrackEntry(pc: -1, pos: Int32(truncatingIfNeeded: pos), captureIdx: Int32(idx), captureVal: old, extra: 0))
    }

    @inline(never)
    mutating func growInt32(_ buf: inout UnsafeMutablePointer<Int32>?, _ cap: inout Int, need: Int) {
        var c = cap == 0 ? 64 : cap
        while c < need { c *= 2 }
        if c > (1 << 28) { failed = .outOfMemory; return }
        guard let p = realloc(buf, c * 4) else { failed = .outOfMemory; return }
        buf = p.assumingMemoryBound(to: Int32.self)
        cap = c
    }

    @inline(__always)
    mutating func pushValue(_ v: Int32) {
        if scratch.pointee.vCount == scratch.pointee.vCap {
            growInt32(&scratch.pointee.vstack, &scratch.pointee.vCap, need: scratch.pointee.vCount + 1)
            if failed != .noMatch { return }
        }
        scratch.pointee.vstack![scratch.pointee.vCount] = v
        scratch.pointee.vCount += 1
        valueDirty = true
    }

    @inline(__always)
    mutating func popValue() -> Int32? {
        if scratch.pointee.vCount > valueFloor {
            scratch.pointee.vCount -= 1
            return scratch.pointee.vstack![scratch.pointee.vCount]
        }
        return nil
    }

    /// Snapshot the counter stack into the arena (QuickJS push_state memcpy's it); returns (offset, length).
    @inline(__always)
    mutating func snapshotValues() -> (Int32, Int32) {
        let off = scratch.pointee.snapCount
        let len = scratch.pointee.vCount
        if len > 0 {
            if off + len > scratch.pointee.snapCap {
                growInt32(&scratch.pointee.snaps, &scratch.pointee.snapCap, need: off + len)
                if failed != .noMatch { return (0, 0) }
            }
            scratch.pointee.snaps!.advanced(by: off).update(from: scratch.pointee.vstack!, count: len)
            scratch.pointee.snapCount = off + len
        }
        return (Int32(truncatingIfNeeded: off), Int32(truncatingIfNeeded: len))
    }

    @inline(__always)
    mutating func pushState(pc: Int, pos: Int, extra: Int32 = 0) {
        let (off, len) = snapshotValues()
        pushEntry(RegExpBacktrackEntry(pc: Int32(truncatingIfNeeded: pc), pos: Int32(truncatingIfNeeded: pos),
                                       captureIdx: len, captureVal: off, extra: extra))
    }

    /// Save the whole capture array (for lookarounds); returns the arena offset.
    mutating func saveCaptures() -> Int {
        let off = scratch.pointee.savedCount
        if off + nSlots > scratch.pointee.savedCap {
            growInt32(&scratch.pointee.saved, &scratch.pointee.savedCap, need: off + nSlots)
            if failed != .noMatch { return off }
        }
        scratch.pointee.saved!.advanced(by: off).update(from: caps, count: nSlots)
        scratch.pointee.savedCount = off + nSlots
        return off
    }

    // MARK: input

    @inline(__always)
    func unit(_ pos: Int) -> UInt32 { UInt32(truncatingIfNeeded: input[pos]) }

    /// Code point at `pos` and its width in units; (0xFFFFFFFF, 0) past the end.
    @inline(__always)
    func charAt(_ pos: Int) -> (UInt32, Int) {
        guard pos >= 0, pos < inputLen else { return (0xFFFF_FFFF, 0) }
        let c = unit(pos)
        if isUnicode && c >= 0xD800 && c <= 0xDBFF && pos + 1 < inputLen {
            let lo = unit(pos + 1)
            if lo >= 0xDC00 && lo <= 0xDFFF { return (0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00), 2) }
        }
        return (c, 1)
    }

    /// Code point just before `pos`.
    @inline(__always)
    func charBefore(_ pos: Int) -> (UInt32, Int) {
        guard pos > 0 else { return (0xFFFF_FFFF, 0) }
        let c = unit(pos - 1)
        if isUnicode && c >= 0xDC00 && c <= 0xDFFF && pos - 2 >= 0 {
            let hi = unit(pos - 2)
            if hi >= 0xD800 && hi <= 0xDBFF { return (0x10000 + ((hi - 0xD800) << 10) + (c - 0xDC00), 2) }
        }
        return (c, 1)
    }

    @inline(__always)
    func matchChar(_ actual: UInt32, _ expected: UInt32) -> Bool {
        if actual == expected { return true }
        guard let t = caseView else { return false }
        return t.canonicalize(actual) == t.canonicalize(expected)
    }

    @inline(__always)
    func classKey(_ ch: UInt32) -> UInt32 {
        guard let t = caseView else { return ch }
        return t.canonicalize(ch)
    }

    @inline(__always)
    func rd32(_ pc: Int) -> UInt32 {
        UInt32(bc[pc]) | (UInt32(bc[pc + 1]) << 8) | (UInt32(bc[pc + 2]) << 16) | (UInt32(bc[pc + 3]) << 24)
    }

    @inline(__always)
    func rd16(_ pc: Int) -> UInt32 { UInt32(bc[pc]) | (UInt32(bc[pc + 1]) << 8) }

    @inline(__always)
    func rdI32(_ pc: Int) -> Int { Int(Int32(bitPattern: rd32(pc))) }

    @inline(__always)
    func inRange16(_ off: Int, _ n: Int, _ ch: UInt32) -> Bool {
        let c = classKey(ch)
        if n >= 16 { return regExpLargeRangeContains(bc, off, n, c, wide: false) }
        var o = off
        for _ in 0 ..< n {
            if c < rd16(o) { return false }
            if c <= rd16(o + 2) { return true }
            o += 4
        }
        return false
    }

    @inline(__always)
    func inRange32(_ off: Int, _ n: Int, _ ch: UInt32) -> Bool {
        let c = classKey(ch)
        if n >= 16 { return regExpLargeRangeContains(bc, off, n, c, wide: true) }
        var o = off
        for _ in 0 ..< n {
            if c < rd32(o) { return false }
            if c <= rd32(o + 4) { return true }
            o += 8
        }
        return false
    }

    func isWordBoundary(_ pos: Int) -> Bool {
        let left = pos == 0 ? false : lreIsWordChar(charBefore(pos).0, flags)
        let right = pos >= inputLen ? false : lreIsWordChar(charAt(pos).0, flags)
        return left != right
    }

    func matchBackReference(_ groupId: Int, pos: inout Int, backward: Bool) -> Bool {
        guard groupId < captureCount else { return true }
        let start = Int(caps[groupId * 2]), end = Int(caps[groupId * 2 + 1])
        if start < 0 || end < 0 { return true }   // unmatched group matches empty
        let len = end - start
        if backward {
            if pos - len < 0 { return false }
            for i in 0 ..< len where !matchChar(unit(pos - len + i), unit(start + i)) { return false }
            pos -= len
            return true
        }
        if pos + len > inputLen { return false }
        for i in 0 ..< len where !matchChar(unit(pos + i), unit(start + i)) { return false }
        pos += len
        return true
    }

    /// QuickJS PREV_CHAR: a surrogate pair is one character only under u.
    @inline(__always)
    func prevCharPos(_ pos: Int) -> Int {
        guard pos > 0 else { return 0 }
        if isUnicode { return pos - max(charBefore(pos).1, 1) }
        return pos - 1
    }

    // MARK: backtracking

    mutating func backtrack(_ pc: inout Int, _ pos: inout Int) -> Bool {
        while scratch.pointee.stackCount > stackFloor {
            scratch.pointee.stackCount -= 1
            let e = scratch.pointee.stack![scratch.pointee.stackCount]
            if e.pc == -1 {
                let idx = Int(e.captureIdx)
                if idx >= 0 && idx < nSlots { caps[idx] = e.captureVal }
                continue
            }
            let off = Int(e.captureVal), len = Int(e.captureIdx)
            if len == 0 {
                scratch.pointee.vCount = 0
            } else {
                scratch.pointee.vstack!.update(from: scratch.pointee.snaps!.advanced(by: off), count: len)
                scratch.pointee.vCount = len
            }
            if scratch.pointee.snapCount > off { scratch.pointee.snapCount = off }
            if e.extra > 0 {
                // simple_greedy_quant: hand one character back, keep the state with one fewer give-back.
                let newPos = prevCharPos(Int(e.pos))
                if e.extra > 1 { pushState(pc: Int(e.pc), pos: newPos, extra: e.extra - 1) }
                pc = Int(e.pc)
                pos = newPos
                return true
            }
            pc = Int(e.pc)
            pos = Int(e.pos)
            return true
        }
        return false
    }

    /// Run a nested body (lookaround, greedy-quant fallback) with its own backtrack floor.
    mutating func runSub(_ startPC: Int, _ startPos: Int, endPos: inout Int) -> Bool {
        let savedStack = scratch.pointee.stackCount
        let savedValues = scratch.pointee.vCount
        let savedSnaps = scratch.pointee.snapCount
        let savedStackFloor = stackFloor
        let savedValueFloor = valueFloor
        stackFloor = savedStack
        valueFloor = savedValues
        var pc = startPC, pos = startPos
        let r = runInner(&pc, &pos)
        scratch.pointee.stackCount = savedStack
        if scratch.pointee.vCount > savedValues { scratch.pointee.vCount = savedValues }
        if scratch.pointee.snapCount > savedSnaps { scratch.pointee.snapCount = savedSnaps }
        stackFloor = savedStackFloor
        valueFloor = savedValueFloor
        endPos = pos
        return r
    }

    // MARK: main loop

    mutating func runInner(_ pcRef: inout Int, _ posRef: inout Int) -> Bool {
        var pc = pcRef
        var pos = posRef
        let inputLen = self.inputLen

        while true {
            stepCount += 1
            if stepCount & 0x3FF == 0 && stepCount > stepLimit { failed = .error; return false }
            if failed != .noMatch { return false }

            switch bc[pc] {
            case 10: // match
                pcRef = pc; posRef = pos
                return true

            case 1: // char
                let expected = rd16(pc + 1)
                let (ch, w) = charAt(pos)
                if matchChar(ch, expected) { pos += w; pc += 3 } else if !backtrack(&pc, &pos) { return false }

            case 2: // char32
                let expected = rd32(pc + 1)
                let (ch, w) = charAt(pos)
                if matchChar(ch, expected) { pos += w; pc += 5 } else if !backtrack(&pc, &pos) { return false }

            case 3: // dot
                let (ch, w) = charAt(pos)
                if ch != 0xFFFF_FFFF && !lreIsLineTerminator(ch) { pos += w; pc += 1 } else if !backtrack(&pc, &pos) { return false }

            case 4: // any
                if pos < inputLen { pos += charAt(pos).1; pc += 1 } else if !backtrack(&pc, &pos) { return false }

            case 5: // line_start
                if pos == 0 || (multiline && lreIsLineTerminator(unit(pos - 1))) { pc += 1 } else if !backtrack(&pc, &pos) { return false }

            case 6: // line_end
                if pos == inputLen || (multiline && lreIsLineTerminator(unit(pos))) { pc += 1 } else if !backtrack(&pc, &pos) { return false }

            case 7: // goto
                pc = pc + 5 + rdI32(pc + 1)

            case 8: // split_goto_first
                let off = rdI32(pc + 1)
                pushState(pc: pc + 5, pos: pos)
                pc = pc + 5 + off

            case 9: // split_next_first
                let off = rdI32(pc + 1)
                pushState(pc: pc + 5 + off, pos: pos)
                pc += 5

            case 11: // save_start
                let idx = Int(bc[pc + 1]) * 2
                if idx < nSlots {
                    let old = caps[idx]
                    caps[idx] = Int32(truncatingIfNeeded: pos)
                    pushCapRestore(idx, old, pos)
                }
                pc += 2

            case 12: // save_end
                if bc[pc + 1] == 0 && bc[pc + 2] == 10 {        // save_end 0; match: nothing can backtrack into it
                    caps[1] = Int32(truncatingIfNeeded: pos)
                    pcRef = pc + 2; posRef = pos
                    return true
                }
                let idx = Int(bc[pc + 1]) * 2 + 1
                if idx < nSlots {
                    let old = caps[idx]
                    caps[idx] = Int32(truncatingIfNeeded: pos)
                    pushCapRestore(idx, old, pos)
                }
                pc += 2

            case 13: // save_reset
                let start = Int(bc[pc + 1]), count = Int(bc[pc + 2])
                // QuickJS snapshots the whole capture array in push_state; here each clobbered slot gets its
                // own restore entry so backtracking past the reset undoes it.
                var g = start
                while g < start + count {
                    let si = g * 2, ei = g * 2 + 1
                    if si < nSlots, caps[si] != -1 { pushCapRestore(si, caps[si], pos); caps[si] = -1 }
                    if ei < nSlots, caps[ei] != -1 { pushCapRestore(ei, caps[ei], pos); caps[ei] = -1 }
                    g += 1
                }
                pc += 3

            case 14: // loop
                pc += 5

            case 15: // push_i32
                pushValue(Int32(bitPattern: rd32(pc + 1)))
                pc += 5

            case 16: // drop
                _ = popValue()
                pc += 1

            case 17: // word_boundary
                if isWordBoundary(pos) { pc += 1 } else if !backtrack(&pc, &pos) { return false }

            case 18: // not_word_boundary
                if !isWordBoundary(pos) { pc += 1 } else if !backtrack(&pc, &pos) { return false }

            case 19, 20: // back_reference, backward_back_reference
                if matchBackReference(Int(bc[pc + 1]), pos: &pos, backward: bc[pc] == 20) { pc += 2 } else if !backtrack(&pc, &pos) { return false }

            case 21: // range
                let n = Int(rd16(pc + 1))
                let (ch, w) = charAt(pos)
                if ch != 0xFFFF_FFFF && inRange16(pc + 3, n, ch) { pos += w; pc += 3 + n * 4 } else if !backtrack(&pc, &pos) { return false }

            case 22: // range32
                let n = Int(rd16(pc + 1))
                let (ch, w) = charAt(pos)
                if ch != 0xFFFF_FFFF && inRange32(pc + 3, n, ch) { pos += w; pc += 3 + n * 8 } else if !backtrack(&pc, &pos) { return false }

            case 23, 24: // lookahead, negative_lookahead
                let negative = bc[pc] == 24
                let off = rdI32(pc + 1)
                let savedPos = pos
                let savedMark = scratch.pointee.savedCount
                let savedAt = saveCaptures()
                if failed != .noMatch { return false }
                var endPos = 0
                let matched = runSub(pc + 6, pos, endPos: &endPos)
                if failed != .noMatch { return false }
                let sv = scratch.pointee.saved!.advanced(by: savedAt)
                if !negative && matched {
                    // Captures of a successful lookahead stay set; record the old values so that backtracking
                    // past this lookaround undoes them.
                    for i in 0 ..< nSlots where caps[i] != sv[i] { pushCapRestore(i, sv[i], savedPos) }
                    pos = savedPos
                    pc = pc + 6 + off - 1
                } else if negative && !matched {
                    for i in 0 ..< nSlots { caps[i] = sv[i] }
                    pos = savedPos
                    pc = pc + 6 + off - 1
                } else {
                    for i in 0 ..< nSlots { caps[i] = sv[i] }
                    scratch.pointee.savedCount = savedMark
                    if !backtrack(&pc, &pos) { return false }
                    continue
                }
                scratch.pointee.savedCount = savedMark

            case 25: // push_char_pos
                pushValue(Int32(truncatingIfNeeded: pos))
                pc += 1

            case 26: // check_advance
                if let saved = popValue(), pos == Int(saved) {
                    if !backtrack(&pc, &pos) { return false }
                } else {
                    pc += 1
                }

            case 27: // prev
                if pos > 0 { pos -= max(charBefore(pos).1, 1); pc += 1 } else if !backtrack(&pc, &pos) { return false }

            case 28: // simple_greedy_quant
                // 1 opcode + 4 offset + 4 min + 4 max + 4 body_len, then a single-opcode body.
                let qmin = rd32(pc + 5), qmax = rd32(pc + 9), bodyLen = Int(rd32(pc + 13))
                let bodyPC = pc + 17
                let afterPC = bodyPC + bodyLen
                var count: UInt32 = 0
                switch bc[bodyPC] {
                case 1:
                    let expected = rd16(bodyPC + 1)
                    while count < qmax && pos < inputLen {
                        let (ch, w) = charAt(pos)
                        if matchChar(ch, expected) { pos += w; count += 1 } else { break }
                    }
                case 2:
                    let expected = rd32(bodyPC + 1)
                    while count < qmax && pos < inputLen {
                        let (ch, w) = charAt(pos)
                        if matchChar(ch, expected) { pos += w; count += 1 } else { break }
                    }
                case 3:
                    while count < qmax && pos < inputLen {
                        let (ch, w) = charAt(pos)
                        if ch != 0xFFFF_FFFF && !lreIsLineTerminator(ch) { pos += w; count += 1 } else { break }
                    }
                case 4:
                    while count < qmax && pos < inputLen { pos += charAt(pos).1; count += 1 }
                case 21:
                    let n = Int(rd16(bodyPC + 1))
                    if n == 1 && caseView == nil && !isUnicode {
                        let lo = rd16(bodyPC + 3), hi = rd16(bodyPC + 5)
                        while count < qmax && pos < inputLen {
                            let ch = unit(pos)
                            if ch >= lo && ch <= hi { pos += 1; count += 1 } else { break }
                        }
                    } else {
                        while count < qmax && pos < inputLen {
                            let (ch, w) = charAt(pos)
                            if ch != 0xFFFF_FFFF && inRange16(bodyPC + 3, n, ch) { pos += w; count += 1 } else { break }
                        }
                    }
                case 22:
                    let n = Int(rd16(bodyPC + 1))
                    while count < qmax && pos < inputLen {
                        let (ch, w) = charAt(pos)
                        if ch != 0xFFFF_FFFF && inRange32(bodyPC + 3, n, ch) { pos += w; count += 1 } else { break }
                    }
                default:
                    while count < qmax {
                        let savedPos = pos
                        var endPos = 0
                        if runSub(bodyPC, pos, endPos: &endPos) && endPos > savedPos {
                            pos = endPos; count += 1
                        } else {
                            pos = savedPos
                            break
                        }
                    }
                    if failed != .noMatch { return false }
                }
                if count < qmin {
                    if !backtrack(&pc, &pos) { return false }
                } else {
                    // A terminal greedy atom cannot be asked to give a character back. An
                    // alternative may jump to the same save_end 0 + match epilogue.
                    let finish = bc[afterPC] == 7 ? afterPC + 5 + rdI32(afterPC + 1) : afterPC
                    if bc[finish] == 12 && bc[finish + 1] == 0 && bc[finish + 2] == 10 {
                        caps[1] = Int32(truncatingIfNeeded: pos)
                        pcRef = finish + 2; posRef = pos
                        return true
                    }
                    // Greedy: if what follows fails, give characters back one at a time down to qmin.
                    if count > qmin {
                        pushState(pc: afterPC, pos: pos, extra: Int32(truncatingIfNeeded: count - qmin))
                    }
                    pc = afterPC
                }

            default:
                return false
            }
        }
    }
}
