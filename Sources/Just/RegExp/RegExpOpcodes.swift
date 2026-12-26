// RegExpOpcodes.swift — regex opcodes, flags, header layout and readers (MISC-01).
// Wire format is QuickJS libregexp-opcode.h; do not renumber.

import Foundation

// MARK: - Opcode enum

/// All regex bytecode opcodes from libregexp-opcode.h.
/// Raw values are the single-byte opcode IDs emitted in compiled bytecode.
nonisolated enum RegExpOpcode: UInt8 {
    case invalid              = 0
    case char_                = 1   // match one 16-bit char (2-byte payload)
    case char32               = 2   // match one 32-bit char (4-byte payload)
    case dot                  = 3   // match any except line terminators (no s flag)
    case any                  = 4   // match any char (s flag)
    case lineStart            = 5   // ^
    case lineEnd              = 6   // $
    case goto_                = 7   // unconditional jump (4-byte signed offset)
    case splitGotoFirst       = 8   // ordered choice: try goto branch first
    case splitNextFirst       = 9   // ordered choice: try next instruction first
    case match                = 10  // successful match
    case saveStart            = 11  // save capture group start (1-byte group id)
    case saveEnd              = 12  // save capture group end   (1-byte group id)
    case saveReset            = 13  // reset captures in range  (2-byte: start, count)
    case loop                 = 14  // loop counter management  (4-byte)
    case pushI32              = 15  // push int32 on backtrack stack (4-byte)
    case drop                 = 16  // pop from backtrack stack
    case wordBoundary         = 17  // \b
    case notWordBoundary      = 18  // \B
    case backReference        = 19  // \1-\99 (1-byte group id)
    case backwardBackReference = 20 // lookbehind back reference (1-byte group id)
    case range                = 21  // character class [...]  (2-byte length + pairs)
    case range32              = 22  // 32-bit character class (2-byte length + pairs)
    case lookahead            = 23  // (?=...)  (4-byte offset + 1-byte group count)
    case negativeLookahead    = 24  // (?!...)  (4-byte offset + 1-byte group count)
    case pushCharPos          = 25  // push current char position
    case checkAdvance         = 26  // check that position advanced (prevents empty loops)
    case prev                 = 27  // move backward one char (for lookbehind)
    case simpleGreedyQuant    = 28  // optimised {n,m} quantifier
    // Total opcode count (not a real opcode):
    case opcodeCount          = 29
}

// MARK: - Opcode sizes

/// Returns the total size in bytes of an instruction, including the opcode byte.
/// Variable-length opcodes (range, range32, simpleGreedyQuant) return only their
/// fixed-header size here; the caller must add the variable part.
nonisolated func lreOpcodeSize(_ op: RegExpOpcode) -> Int {
    switch op {
    case .invalid:                return 1
    case .char_:                  return 3      // 1 opcode + 2 char
    case .char32:                 return 5      // 1 opcode + 4 char
    case .dot:                    return 1
    case .any:                    return 1
    case .lineStart:              return 1
    case .lineEnd:                return 1
    case .goto_:                  return 5      // 1 opcode + 4 offset
    case .splitGotoFirst:         return 5
    case .splitNextFirst:         return 5
    case .match:                  return 1
    case .saveStart:              return 2      // 1 opcode + 1 group id
    case .saveEnd:                return 2
    case .saveReset:              return 3      // 1 opcode + 1 start + 1 count
    case .loop:                   return 5      // 1 opcode + 4 (value)
    case .pushI32:                return 5      // 1 opcode + 4 (value)
    case .drop:                   return 1
    case .wordBoundary:           return 1
    case .notWordBoundary:        return 1
    case .backReference:          return 2      // 1 opcode + 1 group id
    case .backwardBackReference:  return 2
    case .range:                  return 3      // 1 opcode + 2 pair count (then pairs follow)
    case .range32:                return 3      // 1 opcode + 2 pair count (then pairs follow)
    case .lookahead:              return 6      // 1 opcode + 4 offset + 1 group count
    case .negativeLookahead:      return 6
    case .pushCharPos:            return 1
    case .checkAdvance:           return 1
    case .prev:                   return 1
    case .simpleGreedyQuant:      return 17     // 1 + 4 offset + 4 min + 4 max + 4 body_len
    case .opcodeCount:            return 1
    }
}

// MARK: - Opcode names (for debug dumps)

/// Human-readable name for each opcode.
nonisolated func lreOpcodeName(_ op: RegExpOpcode) -> String {
    switch op {
    case .invalid:                return "invalid"
    case .char_:                  return "char"
    case .char32:                 return "char32"
    case .dot:                    return "dot"
    case .any:                    return "any"
    case .lineStart:              return "line_start"
    case .lineEnd:                return "line_end"
    case .goto_:                  return "goto"
    case .splitGotoFirst:         return "split_goto_first"
    case .splitNextFirst:         return "split_next_first"
    case .match:                  return "match"
    case .saveStart:              return "save_start"
    case .saveEnd:                return "save_end"
    case .saveReset:              return "save_reset"
    case .loop:                   return "loop"
    case .pushI32:                return "push_i32"
    case .drop:                   return "drop"
    case .wordBoundary:           return "word_boundary"
    case .notWordBoundary:        return "not_word_boundary"
    case .backReference:          return "back_reference"
    case .backwardBackReference:  return "backward_back_reference"
    case .range:                  return "range"
    case .range32:                return "range32"
    case .lookahead:              return "lookahead"
    case .negativeLookahead:      return "negative_lookahead"
    case .pushCharPos:            return "push_char_pos"
    case .checkAdvance:           return "check_advance"
    case .prev:                   return "prev"
    case .simpleGreedyQuant:      return "simple_greedy_quant"
    case .opcodeCount:            return "opcode_count"
    }
}

// MARK: - Flags
// ============================================================================

nonisolated struct RegExpFlags: OptionSet, Sendable {
    let rawValue: Int

    // ECMAScript-visible flags
    static let global       = RegExpFlags(rawValue: 1 << 0)   // g
    static let ignoreCase   = RegExpFlags(rawValue: 1 << 1)   // i
    static let multiline    = RegExpFlags(rawValue: 1 << 2)   // m
    static let dotAll       = RegExpFlags(rawValue: 1 << 3)   // s
    static let unicode      = RegExpFlags(rawValue: 1 << 4)   // u
    static let sticky       = RegExpFlags(rawValue: 1 << 5)   // y
    static let hasIndices   = RegExpFlags(rawValue: 1 << 6)   // d
    static let unicodeSets  = RegExpFlags(rawValue: 1 << 7)   // v

    // Internal flags (not in the source pattern)
    static let named        = RegExpFlags(rawValue: 1 << 8)
    static let utf16        = RegExpFlags(rawValue: 1 << 9)

    /// Whether the pattern is in full-unicode mode (u or v flag).
    var isUnicode: Bool { contains(.unicode) || contains(.unicodeSets) }
}

// ============================================================================
// MARK: - Bytecode header layout
// ============================================================================

/// The compiled bytecode starts with a small header:
///   [0..1] flags (UInt16, little-endian)  includes .named flag at bit 8
///   [2]    capture count (UInt8)          number of groups including group 0
///   [3..6] bytecode length (UInt32, little-endian; as QuickJS's RE_HEADER_BYTECODE_LEN)
/// Then `bytecodeLength` bytes of opcodes follow.
/// After that, NUL-terminated UTF-8 group name strings (if .named flag set).
nonisolated let regExpHeaderSize = 7

/// Largest opcode body the compiler emits. Jumps are signed 32-bit, so this keeps every
/// offset in range; JavaScriptCore compiles patterns of many thousands of alternatives
/// (linkify tables, keyword lists), well past the old 64 KB cap.
/// `JUST_REGEXP_SIZE_LEGACY=1` restores the 64 KB cap.
nonisolated let regExpMaxBytecodeLength: Int =
    ProcessInfo.processInfo.environment["JUST_REGEXP_SIZE_LEGACY"] == "1" ? 0xFFFF : 0x3FFF_FFFF

/// The opcode body length from the header (lre_get_bytecode_len's field).
@inline(__always)
nonisolated func regExpBytecodeLength<C: RandomAccessCollection>(_ code: C) -> Int
    where C.Element == UInt8, C.Index == Int {
    let b = code.startIndex
    return Int(code[b + 3]) | (Int(code[b + 4]) << 8) | (Int(code[b + 5]) << 16) | (Int(code[b + 6]) << 24)
}

// MARK: - Bytecode query helpers

/// Extract the flags from compiled bytecode.
nonisolated func lreGetFlags(_ bytecode: [UInt8]) -> RegExpFlags {
    guard bytecode.count >= regExpHeaderSize else { return [] }
    let raw = Int(bytecode[0]) | (Int(bytecode[1]) << 8)
    return RegExpFlags(rawValue: raw)
}

/// Extract the capture count from compiled bytecode.
nonisolated func lreGetCaptureCount(_ bytecode: [UInt8]) -> Int {
    guard bytecode.count >= regExpHeaderSize else { return 0 }
    return Int(bytecode[2])
}

/// Extract group names from compiled bytecode.  Returns an array of length
/// `captureCount` where unnamed groups have `nil`.  Names are stored as UTF-8.
nonisolated func lreGetGroupNames(_ bytecode: [UInt8]) -> [String?] {
    let flags = lreGetFlags(bytecode)
    let captureCount = lreGetCaptureCount(bytecode)
    guard flags.contains(.named), bytecode.count > regExpHeaderSize else {
        return [String?](repeating: nil, count: captureCount)
    }
    let bcLen = regExpBytecodeLength(bytecode)
    var offset = regExpHeaderSize + bcLen
    var names = [String?]()
    for _ in 0 ..< captureCount {
        let begin = offset
        while offset < bytecode.count && bytecode[offset] != 0 { offset += 1 }
        let name = String(decoding: bytecode[begin ..< min(offset, bytecode.count)], as: UTF8.self)
        offset += 1 // skip NUL
        names.append(name.isEmpty ? nil : name)
    }
    while names.count < captureCount { names.append(nil) }
    return names
}

/// Parse regex flags from a flag string ("gimsuyvd"); nil on an unknown or repeated flag, or u with v.
nonisolated func lreParseFlags(_ flagStr: String) -> RegExpFlags? {
    var flags = RegExpFlags()
    for ch in flagStr.utf8 {
        let f: RegExpFlags
        switch ch {
        case 0x67: f = .global
        case 0x69: f = .ignoreCase
        case 0x6D: f = .multiline
        case 0x73: f = .dotAll
        case 0x75: f = .unicode
        case 0x79: f = .sticky
        case 0x64: f = .hasIndices
        case 0x76: f = .unicodeSets
        default: return nil
        }
        if flags.contains(f) { return nil }   // duplicate flag
        flags.insert(f)
    }
    if flags.contains(.unicode) && flags.contains(.unicodeSets) { return nil }
    return flags
}

// MARK: - Disassembler (debug)

/// Disassemble compiled regex bytecode into a human-readable string.
nonisolated func lreDisassemble(_ bytecode: [UInt8]) -> String {
    guard bytecode.count >= regExpHeaderSize else { return "<invalid bytecode>" }
    let flags = lreGetFlags(bytecode)
    let bcLen = regExpBytecodeLength(bytecode)
    var out = "Flags: \(flags.rawValue), Captures: \(lreGetCaptureCount(bytecode)), BytecodeLen: \(bcLen)\n"
    var pc = regExpHeaderSize
    let end = min(bytecode.count, regExpHeaderSize + bcLen)

    func u16(_ i: Int) -> UInt32 { UInt32(bytecode[i]) | (UInt32(bytecode[i + 1]) << 8) }
    func u32(_ i: Int) -> UInt32 { u16(i) | (u16(i + 2) << 16) }
    func hex(_ v: UInt32, _ w: Int) -> String {
        let h = String(v, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, w - h.count)) + h
    }

    while pc < end {
        let offset = pc - regExpHeaderSize
        guard let op = RegExpOpcode(rawValue: bytecode[pc]), op != .invalid, op != .opcodeCount else {
            out += "\(offset): <invalid opcode \(bytecode[pc])>\n"
            pc += 1
            continue
        }
        let size = lreOpcodeSize(op)
        guard pc + size <= bytecode.count else { out += "\(offset): <truncated>\n"; break }
        let name = lreOpcodeName(op)
        var next = pc + size
        switch op {
        case .char_:
            let ch = u16(pc + 1)
            out += (ch >= 0x20 && ch < 0x7F) ? "\(offset): char '\(Character(Unicode.Scalar(UInt8(ch))))'\n"
                                             : "\(offset): char U+\(hex(ch, 4))\n"
        case .char32:
            out += "\(offset): char32 U+\(hex(u32(pc + 1), 6))\n"
        case .goto_, .splitGotoFirst, .splitNextFirst:
            out += "\(offset): \(name) \(Int(Int32(bitPattern: u32(pc + 1))) + offset + 5)\n"
        case .saveStart, .saveEnd, .backReference, .backwardBackReference:
            out += "\(offset): \(name) \(bytecode[pc + 1])\n"
        case .saveReset:
            out += "\(offset): \(name) \(bytecode[pc + 1]) \(bytecode[pc + 2])\n"
        case .pushI32:
            out += "\(offset): \(name) \(Int32(bitPattern: u32(pc + 1)))\n"
        case .range, .range32:
            let n = Int(u16(pc + 1))
            out += "\(offset): \(name) (\(n) pairs)\n"
            next = pc + 3 + n * (op == .range ? 4 : 8)
        case .lookahead, .negativeLookahead:
            out += "\(offset): \(name) \(Int32(bitPattern: u32(pc + 1))) groups=\(bytecode[pc + 5])\n"
        case .simpleGreedyQuant:
            let mx = u32(pc + 9), bodyLen = u32(pc + 13)
            out += "\(offset): \(name) min=\(u32(pc + 5)) max=\(mx == UInt32.max ? "inf" : "\(mx)") body_len=\(bodyLen)\n"
            next = pc + 17 + Int(bodyLen)
        default:
            out += "\(offset): \(name)\n"
        }
        pc = next
    }
    return out
}
