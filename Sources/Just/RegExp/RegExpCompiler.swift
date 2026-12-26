// RegExpCompiler.swift — pattern to bytecode (MISC-02).

// MARK: - Bytecode builder
// ============================================================================

/// Accumulates regex bytecode during compilation.
private nonisolated final class REBytecodeBuilder {
    var code: [UInt8] = []

    var count: Int { code.count }

    func emit(_ byte: UInt8) {
        code.append(byte)
    }

    func emitOp(_ op: RegExpOpcode) {
        code.append(op.rawValue)
    }

    func emitU16(_ v: UInt16) {
        code.append(UInt8(v & 0xFF))
        code.append(UInt8((v >> 8) & 0xFF))
    }

    func emitU32(_ v: UInt32) {
        code.append(UInt8(v & 0xFF))
        code.append(UInt8((v >> 8) & 0xFF))
        code.append(UInt8((v >> 16) & 0xFF))
        code.append(UInt8((v >> 24) & 0xFF))
    }

    func emitI32(_ v: Int32) {
        emitU32(UInt32(bitPattern: v))
    }

    /// Patch a 32-bit value at a given offset.
    func patchU32(_ offset: Int, _ v: UInt32) {
        code[offset]     = UInt8(v & 0xFF)
        code[offset + 1] = UInt8((v >> 8) & 0xFF)
        code[offset + 2] = UInt8((v >> 16) & 0xFF)
        code[offset + 3] = UInt8((v >> 24) & 0xFF)
    }

    func patchI32(_ offset: Int, _ v: Int32) {
        patchU32(offset, UInt32(bitPattern: v))
    }

    /// Emit a char opcode (char or char32 depending on value).
    func emitChar(_ c: UInt32) {
        if c <= 0xFFFF {
            emitOp(.char_)
            emitU16(UInt16(c))
        } else {
            emitOp(.char32)
            emitU32(c)
        }
    }

    /// Emit a goto with a placeholder offset, return the position of the offset field.
    func emitGoto() -> Int {
        emitOp(.goto_)
        let pos = count
        emitI32(0)
        return pos
    }

    /// Emit a split (try-first variant) with placeholder, return offset position.
    func emitSplitGotoFirst() -> Int {
        emitOp(.splitGotoFirst)
        let pos = count
        emitI32(0)
        return pos
    }

    func emitSplitNextFirst() -> Int {
        emitOp(.splitNextFirst)
        let pos = count
        emitI32(0)
        return pos
    }

    /// Set the jump target for a split/goto at patchPos to the current end.
    func patchJump(_ patchPos: Int) {
        let target = Int32(count) - Int32(patchPos) - 4
        patchI32(patchPos, target)
    }

    /// Read a u16 at an offset.
    func readU16(_ offset: Int) -> UInt16 {
        return UInt16(code[offset]) | (UInt16(code[offset + 1]) << 8)
    }

    /// Read a u32 at an offset.
    func readU32(_ offset: Int) -> UInt32 {
        return UInt32(code[offset])
            | (UInt32(code[offset + 1]) << 8)
            | (UInt32(code[offset + 2]) << 16)
            | (UInt32(code[offset + 3]) << 24)
    }

    func readI32(_ offset: Int) -> Int32 {
        return Int32(bitPattern: readU32(offset))
    }
}

// MARK: - Compiler
// ============================================================================

/// Result of compilation.
nonisolated struct RegExpCompileResult {
    var bytecode: [UInt8]
    var error: String?
}

/// Decode pattern code units to the compiler's input: with u / v a sequence of code points (surrogate pairs
/// combined, lone surrogates kept as themselves), otherwise the UTF-16 code units.
nonisolated private func regExpPatternChars<U: FixedWidthInteger & UnsignedInteger>(
    _ units: UnsafeBufferPointer<U>, unicode: Bool) -> [UInt32] {
    var out = [UInt32]()
    out.reserveCapacity(units.count)
    var i = 0
    let n = units.count
    while i < n {
        let c = UInt32(truncatingIfNeeded: units[i])
        if unicode && c >= 0xD800 && c <= 0xDBFF && i + 1 < n {
            let d = UInt32(truncatingIfNeeded: units[i + 1])
            if d >= 0xDC00 && d <= 0xDFFF {
                out.append(0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00))
                i += 2
                continue
            }
        }
        out.append(c)
        i += 1
    }
    return out
}

/// Compile a pattern held as UTF-16 code units (a JS string's buffer).
nonisolated func regExpCompile(units16: UnsafeBufferPointer<UInt16>, flags: RegExpFlags) -> RegExpCompileResult {
    return RECompiler(chars: regExpPatternChars(units16, unicode: flags.isUnicode), flags: flags).compile()
}

/// Compile a pattern held as Latin-1 bytes.
nonisolated func regExpCompile(latin1: UnsafeBufferPointer<UInt8>, flags: RegExpFlags) -> RegExpCompileResult {
    return RECompiler(chars: regExpPatternChars(latin1, unicode: flags.isUnicode), flags: flags).compile()
}

/// Compile a pattern given as a Swift string (tests, tools).
nonisolated func lreCompile(pattern: String, flags: RegExpFlags) -> RegExpCompileResult {
    let u = Array(pattern.utf16)
    return u.withUnsafeBufferPointer { regExpCompile(units16: $0, flags: flags) }
}

/// The compiler object.  Lives only for the duration of one compile call.
private nonisolated final class RECompiler {
    let pattern: [UInt32]          // code points of the pattern
    var pos: Int = 0               // current position in `pattern`
    let flags: RegExpFlags
    let bc = REBytecodeBuilder()
    var captureCount: Int = 1      // group 0 always exists
    var groupNames: [String?] = [nil]  // group 0 has no name
    var error: String? = nil
    var hasNamedGroups = false

    /// Number of capturing groups in the whole pattern (group 0 included),
    /// and their names in order.  Back references are resolved against these,
    /// not against the groups parsed so far.
    var totalCaptureCount: Int = 1
    var allGroupNames: [String?] = [nil]
    /// True while compiling a lookbehind body, which QuickJS compiles to match
    /// right to left: terms in reverse order, every character atom wrapped in
    /// `prev` ... `prev`, captures closed before they are opened, and back
    /// references compared backwards.
    var isBackward = false
    /// Bytecode offset where the most recently completed lookaround starts (quantifier legality check).
    var lastLookStart = -1
    /// ... and where it ends: an atom is the lookaround itself only when it spans exactly [start, end) (a group
    /// that merely starts with one, `(?:(?<=a)x)`, also starts at that offset).
    var lastLookEnd = -1
    var lastLookIsBehind = false
    /// ES2025 duplicate named groups: the (disjunction id, alternative index) path from the root to the point being
    /// parsed, and the path of every named group seen. Two groups may share a name only when their paths first differ
    /// in the alternative of one disjunction (they can never both participate).
    var altPath: [(disj: Int, alt: Int)] = []
    var disjCount = 0
    var namedGroupPaths: [String: [[(disj: Int, alt: Int)]]] = [:]

    init(chars: [UInt32], flags: RegExpFlags) {
        self.pattern = chars
        self.flags = flags
        prescanGroups()
    }

    /// Decode pattern characters (code points, or UTF-16 units without u) to a String.
    func patternString(_ chars: [UInt32]) -> String {
        if flags.isUnicode {
            var s = ""
            for c in chars { if let sc = Unicode.Scalar(c) { s.unicodeScalars.append(sc) } }
            return s
        }
        return String(decoding: chars.map { UInt16(truncatingIfNeeded: $0) }, as: UTF16.self)
    }

    /// RegExpIdentifierName: decode `\uXXXX`, `\u{X}` and surrogate-pair escapes, check IdentifierStart /
    /// IdentifierPart (`$`, `_`, ZWNJ, ZWJ allowed). Returns nil when the name is not a valid identifier.
    func decodeGroupName(_ chars: [UInt32]) -> String? {
        var cps = [UInt32]()
        var i = 0
        let n = chars.count
        func hexVal(_ c: UInt32) -> UInt32? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x41...0x46: return c - 0x41 + 10
            case 0x61...0x66: return c - 0x61 + 10
            default: return nil
            }
        }
        func hex4(_ at: Int) -> UInt32? {
            guard at + 4 <= n else { return nil }
            var v: UInt32 = 0
            for k in 0 ..< 4 { guard let h = hexVal(chars[at + k]) else { return nil }; v = v << 4 | h }
            return v
        }
        while i < n {
            var c = chars[i]
            if c == 0x5C {
                guard i + 1 < n, chars[i + 1] == 0x75 else { return nil }
                i += 2
                if i < n, chars[i] == 0x7B {
                    i += 1
                    var v: UInt32 = 0
                    var digits = 0
                    while i < n, chars[i] != 0x7D {
                        guard let h = hexVal(chars[i]), v <= 0x10FFFF else { return nil }
                        v = v << 4 | h; digits += 1; i += 1
                    }
                    guard i < n, digits > 0, v <= 0x10FFFF else { return nil }
                    i += 1
                    c = v
                } else {
                    guard let v = hex4(i) else { return nil }
                    i += 4
                    c = v
                    // A \uD83D\uDE00 pair forms one code point.
                    if c >= 0xD800 && c <= 0xDBFF, i + 5 < n, chars[i] == 0x5C, chars[i + 1] == 0x75, let lo = hex4(i + 2),
                       lo >= 0xDC00 && lo <= 0xDFFF {
                        c = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00)
                        i += 6
                    }
                }
            } else {
                i += 1
                // Without u, a literal surrogate pair in the source is two units: combine them.
                if c >= 0xD800 && c <= 0xDBFF, i < n, chars[i] >= 0xDC00 && chars[i] <= 0xDFFF {
                    c = 0x10000 + ((c - 0xD800) << 10) + (chars[i] - 0xDC00)
                    i += 1
                }
            }
            let ok: Bool
            if cps.isEmpty {
                ok = c == 0x24 || c == 0x5F || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                    || (c >= 0x80 && regExpUnicodeHooks.isIDStart(c))
            } else {
                ok = c == 0x24 || c == 0x5F || c == 0x200C || c == 0x200D || (c >= 0x30 && c <= 0x39)
                    || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                    || (c >= 0x80 && regExpUnicodeHooks.isIDContinue(c))
            }
            if !ok { return nil }
            cps.append(c)
        }
        var str = ""
        for c in cps { if let sc = Unicode.Scalar(c) { str.unicodeScalars.append(sc) } }
        return str
    }

    /// Count the capturing groups of the whole pattern (QuickJS re_count_captures).
    private func prescanGroups() {
        let p = pattern
        let n = p.count
        var i = 0
        var inClass = false
        var depth = 0          // v-mode classes nest
        let nests = flags.contains(.unicodeSets)
        while i < n {
            let c = p[i]
            if c == 0x5C { i += 2; continue }                  // \x
            if inClass {
                if nests && c == 0x5B { depth += 1 }
                else if c == 0x5D { if depth > 0 { depth -= 1 } else { inClass = false } }   // ]
                i += 1
                continue
            }
            if c == 0x5B { inClass = true; depth = 0; i += 1; continue }  // [
            if c == 0x28 {                                     // (
                if i + 1 < n && p[i + 1] == 0x3F {             // (?
                    if i + 3 < n && p[i + 2] == 0x3C && p[i + 3] != 0x3D && p[i + 3] != 0x21 {
                        var j = i + 3
                        var nameChars = [UInt32]()
                        while j < n && p[j] != 0x3E {
                            nameChars.append(p[j])
                            j += 1
                        }
                        totalCaptureCount += 1
                        allGroupNames.append(decodeGroupName(nameChars) ?? patternString(nameChars))
                    }
                } else {
                    totalCaptureCount += 1
                    allGroupNames.append(nil)
                }
            }
            i += 1
        }
    }

    // MARK: Compile entry point

    func compile() -> RegExpCompileResult {
        // Reserve header space.
        for _ in 0 ..< regExpHeaderSize {
            bc.emit(0)
        }

        // Emit save_start 0, <disjunction>, save_end 0, match.
        bc.emitOp(.saveStart)
        bc.emit(0)

        parseDisjunction()

        if error == nil && pos < pattern.count {
            setError("unexpected character in pattern")
        }

        bc.emitOp(.saveEnd)
        bc.emit(0)
        bc.emitOp(.match)

        if let err = error {
            return RegExpCompileResult(bytecode: [], error: err)
        }

        // Write header (7 bytes: 2-byte flags, 1-byte capture count, 4-byte bc length).
        var headerFlags = flags
        if hasNamedGroups { headerFlags.insert(.named) }
        let flagsRaw = UInt16(headerFlags.rawValue & 0xFFFF)
        bc.code[0] = UInt8(flagsRaw & 0xFF)
        bc.code[1] = UInt8((flagsRaw >> 8) & 0xFF)
        bc.code[2] = UInt8(captureCount & 0xFF)
        let bcLen = bc.count - regExpHeaderSize
        if bcLen > regExpMaxBytecodeLength || captureCount > 255 {
            return RegExpCompileResult(bytecode: [], error: "regular expression too large")
        }
        bc.code[3] = UInt8(bcLen & 0xFF)
        bc.code[4] = UInt8((bcLen >> 8) & 0xFF)
        bc.code[5] = UInt8((bcLen >> 16) & 0xFF)
        bc.code[6] = UInt8((bcLen >> 24) & 0xFF)

        // Append group names if named groups exist.
        if hasNamedGroups {
            for i in 0 ..< groupNames.count {
                if let name = groupNames[i] {
                    for ch in name.utf8 {
                        bc.emit(ch)
                    }
                }
                bc.emit(0) // NUL terminator
            }
        }

        return RegExpCompileResult(bytecode: bc.code, error: nil)
    }

    // MARK: Error

    func setError(_ msg: String) {
        if error == nil {
            error = msg
        }
    }

    // MARK: Pattern access

    func peek() -> UInt32? {
        guard pos < pattern.count else { return nil }
        return pattern[pos]
    }

    func peekIs(_ c: UInt32) -> Bool {
        return peek() == c
    }

    func advance() -> UInt32? {
        guard pos < pattern.count else { return nil }
        let c = pattern[pos]
        pos += 1
        return c
    }

    func expect(_ c: UInt32) -> Bool {
        if peek() == c {
            pos += 1
            return true
        }
        return false
    }

    // MARK: Disjunction  (alternative | alternative | ...)

    func parseDisjunction() {
        // Standard approach: compile the first alternative, then for each '|'
        // wrap the preceding code with a split and add a goto at the end.
        //
        //   split_next_first L1    (try this alt first, on fail go to L1)
        //   <alt body>
        //   goto L_end
        // L1:
        //   split_next_first L2    (if another alt follows)
        //   <alt body>
        //   goto L_end
        // L2:
        //   <last alt body>
        // L_end:

        let start = bc.count
        altPath.append((disjCount, 0))
        disjCount += 1
        defer { altPath.removeLast() }
        parseAlternative()
        guard error == nil else { return }

        if !peekIs(0x7C) { return }  // no alternatives, we're done

        // We have at least one '|'.
        // Step 1: save the first alternative's code and remove it.
        let firstAltCode = Array(bc.code[start...])
        bc.code.removeSubrange(start...)

        // Collect all alternatives (the first is already parsed).
        var altCodes: [[UInt8]] = [firstAltCode]

        while expect(0x7C) {
            altPath[altPath.count - 1].alt += 1
            let altStart = bc.count
            parseAlternative()
            guard error == nil else { return }
            let altCode = Array(bc.code[altStart...])
            bc.code.removeSubrange(altStart...)
            altCodes.append(altCode)
        }

        // Emit: for N alternatives we need (N-1) split instructions.
        var gotoPatches = [Int]()

        for i in 0 ..< altCodes.count {
            if i < altCodes.count - 1 {
                // Not the last alternative: emit a split.
                let splitPos = bc.emitSplitNextFirst()
                bc.code.append(contentsOf: altCodes[i])
                let gotoPos = bc.emitGoto()
                gotoPatches.append(gotoPos)
                bc.patchJump(splitPos)
            } else {
                // Last alternative: no split needed.
                bc.code.append(contentsOf: altCodes[i])
            }
        }

        // Patch all goto offsets to point here (after the last alternative).
        for g in gotoPatches {
            bc.patchJump(g)
        }
    }

    // MARK: Alternative (term term term ...)

    func parseAlternative() {
        let altStart = bc.count
        while let c = peek(), c != 0x7C /* | */, c != 0x29 /* ) */ {
            let termStart = bc.count
            parseTerm()
            if error != nil { return }
            if isBackward && termStart > altStart {
                // Right-to-left: this term runs before the ones already emitted.
                // Every jump is relative and stays inside its term, so moving
                // whole terms is safe (QuickJS re_parse_alternative).
                let term = Array(bc.code[termStart...])
                bc.code.removeSubrange(termStart...)
                bc.code.insert(contentsOf: term, at: altStart)
            }
        }
    }

    // MARK: Term (atom quantifier?)

    func parseTerm() {
        let atomStart = bc.count
        let atomCaptureCount = captureCount

        guard parseAtom() else { return }
        if error != nil { return }
        if isBackward { wrapBackwardCharAtom(atomStart) }
        // A lookbehind is never quantifiable; a lookahead only under Annex B (no u / v).
        let unquantifiable = lastLookStart == atomStart && lastLookEnd == bc.count && (lastLookIsBehind || flags.isUnicode)

        // Quantifier?
        if let c = peek() {
            if unquantifiable && (c == 0x2A || c == 0x2B || c == 0x3F || (c == 0x7B && tryParseQuantifierBraces() != nil)) {
                setError("nothing to repeat")
                return
            }
            switch c {
            case 0x2A: // *
                pos += 1
                let lazy = expect(0x3F)
                emitQuantifier(atomStart: atomStart, atomCaptures: atomCaptureCount,
                               min: 0, max: Int32.max, lazy: lazy)
            case 0x2B: // +
                pos += 1
                let lazy = expect(0x3F)
                emitQuantifier(atomStart: atomStart, atomCaptures: atomCaptureCount,
                               min: 1, max: Int32.max, lazy: lazy)
            case 0x3F: // ?
                pos += 1
                let lazy = expect(0x3F)
                emitQuantifier(atomStart: atomStart, atomCaptures: atomCaptureCount,
                               min: 0, max: 1, lazy: lazy)
            case 0x7B: // {
                if let (min, max, consumed) = tryParseQuantifierBraces() {
                    pos += consumed
                    let lazy = expect(0x3F)
                    if min > max {
                        setError("numbers out of order in quantifier")
                        return
                    }
                    emitQuantifier(atomStart: atomStart, atomCaptures: atomCaptureCount,
                                   min: min, max: max, lazy: lazy)
                }
                // If tryParseQuantifierBraces returns nil, '{' is treated as literal
                // (non-unicode mode).
            default:
                break
            }
        }
    }

    /// In a lookbehind body a character atom matches the character BEFORE
    /// the current position: `prev; <atom>; prev` (QuickJS emits the same).
    func wrapBackwardCharAtom(_ atomStart: Int) {
        let size = bc.count - atomStart
        guard size > 0, let op = RegExpOpcode(rawValue: bc.code[atomStart]) else { return }
        let opSize: Int
        switch op {
        case .char_: opSize = 3
        case .char32: opSize = 5
        case .dot, .any: opSize = 1
        case .range, .range32:
            guard size >= 3 else { return }
            let pairCount = Int(UInt16(bc.code[atomStart + 1]) | (UInt16(bc.code[atomStart + 2]) << 8))
            opSize = 3 + pairCount * (op == .range ? 4 : 8)
        default:
            return
        }
        guard opSize == size else { return }
        bc.code.insert(RegExpOpcode.prev.rawValue, at: atomStart)
        bc.emitOp(.prev)
    }

    /// Try to parse {n}, {n,}, {n,m}. Returns (min, max, charsConsumed) or nil.
    func tryParseQuantifierBraces() -> (Int32, Int32, Int)? {
        guard peekIs(0x7B) else { return nil }
        var i = pos + 1

        // Parse min
        guard i < pattern.count, isDigit(pattern[i]) else {
            if flags.isUnicode { setError("incomplete quantifier") }
            return nil
        }
        var min: Int64 = 0
        while i < pattern.count && isDigit(pattern[i]) {
            min = min * 10 + Int64(pattern[i] - 0x30)
            if min > Int64(Int32.max) { setError("quantifier too large"); return nil }
            i += 1
        }

        var max: Int64 = min

        if i < pattern.count && pattern[i] == 0x2C /* , */ {
            i += 1
            if i < pattern.count && isDigit(pattern[i]) {
                max = 0
                while i < pattern.count && isDigit(pattern[i]) {
                    max = max * 10 + Int64(pattern[i] - 0x30)
                    if max > Int64(Int32.max) { setError("quantifier too large"); return nil }
                    i += 1
                }
            } else {
                max = Int64(Int32.max) // unbounded
            }
        }

        guard i < pattern.count && pattern[i] == 0x7D /* } */ else {
            if flags.isUnicode { setError("incomplete quantifier") }
            return nil
        }

        let consumed = i - pos + 1
        return (Int32(min), Int32(max), consumed)
    }

    private func isDigit(_ c: UInt32) -> Bool {
        return c >= 0x30 && c <= 0x39
    }

    // MARK: Quantifier emission

    /// Check if an atom body is a single character-matching opcode suitable for
    /// simpleGreedyQuant. Returns true for: char_, char32, range, range32, dot, any.
    private func isSimpleGreedyBody(_ body: [UInt8]) -> Bool {
        guard !body.isEmpty else { return false }
        guard let op = RegExpOpcode(rawValue: body[0]) else { return false }
        switch op {
        case .char_:   return body.count == 3   // 1 opcode + 2 char
        case .char32:  return body.count == 5   // 1 opcode + 4 char
        case .dot:     return body.count == 1
        case .any:     return body.count == 1
        case .range:
            // 1 opcode + 2 pair count + pairCount*4 bytes
            guard body.count >= 3 else { return false }
            let pairCount = Int(UInt16(body[1]) | (UInt16(body[2]) << 8))
            return body.count == 3 + pairCount * 4
        case .range32:
            guard body.count >= 3 else { return false }
            let pairCount = Int(UInt16(body[1]) | (UInt16(body[2]) << 8))
            return body.count == 3 + pairCount * 8
        default:
            return false
        }
    }

    /// Port of QuickJS `re_check_advance()`.  Returns 1 when the compiled atom
    /// always consumes at least one character, 0 when it may match the empty
    /// string (or when the body contains control flow we cannot reason about).
    ///
    /// Only bodies that may match empty need the push_char_pos / check_advance
    /// pair, and ECMAScript's RepeatMatcher applies that check only once the
    /// quantifier's `min` is exhausted -- so `x+` must run its first,
    /// mandatory iteration without it (`/(?:b*|c)+/` matches "" in qjs).
    private func reCheckAdvance(_ buf: [UInt8]) -> Int {
        var sawChar = false
        var pos = 0
        var hasBackRef = false
        var captureBitmap = [UInt8](repeating: 0, count: 256)
        while pos < buf.count {
            guard let op = RegExpOpcode(rawValue: buf[pos]) else { return 0 }
            var len = lreOpcodeSize(op)
            switch op {
            case .range:
                guard pos + 2 < buf.count else { return 0 }
                len += Int(UInt16(buf[pos + 1]) | (UInt16(buf[pos + 2]) << 8)) * 4
                sawChar = true
            case .range32:
                guard pos + 2 < buf.count else { return 0 }
                len += Int(UInt16(buf[pos + 1]) | (UInt16(buf[pos + 2]) << 8)) * 8
                sawChar = true
            case .char_, .char32, .dot, .any:
                sawChar = true
            case .lineStart, .lineEnd, .pushI32, .pushCharPos, .drop,
                 .wordBoundary, .notWordBoundary, .prev:
                break
            case .saveStart, .saveEnd:
                guard pos + 1 < buf.count else { return 0 }
                captureBitmap[Int(buf[pos + 1])] |= 1
            case .saveReset:
                guard pos + 2 < buf.count else { return 0 }
                let start = Int(buf[pos + 1])
                let cnt = Int(buf[pos + 2])
                var g = start
                while g < start + cnt && g < 256 { captureBitmap[g] |= 1; g += 1 }
            case .backReference, .backwardBackReference:
                guard pos + 1 < buf.count else { return 0 }
                captureBitmap[Int(buf[pos + 1])] |= 2
                hasBackRef = true
            default:
                // split / goto / loop / lookahead: cannot predict the outcome.
                return 0
            }
            pos += len
        }
        if hasBackRef {
            // A back reference to a group captured by this same body may be empty.
            for b in captureBitmap where b == 3 { return 0 }
        }
        return sawChar ? 1 : 0
    }

    /// Emit `save_reset` for the groups the atom body owns, if it has any.
    private func emitAtomCaptureReset(_ atomCaptures: Int, _ hasCaptures: Bool) {
        guard hasCaptures else { return }
        bc.emitOp(.saveReset)
        bc.emit(UInt8(atomCaptures & 0xFF))
        bc.emit(UInt8((captureCount - atomCaptures) & 0xFF))
    }

    func emitQuantifier(atomStart: Int, atomCaptures: Int, min: Int32, max: Int32, lazy: Bool) {
        if min == 1 && max == 1 { return } // {1} is a no-op

        // Extract the atom body.
        let atomBody = Array(bc.code[atomStart...])
        bc.code.removeSubrange(atomStart...)

        let hasCaptures = captureCount > atomCaptures

        // Phase 2: Emit simpleGreedyQuant for simple single-opcode greedy quantifiers
        // with no captures. This avoids the generic pushCharPos/split/checkAdvance loop
        // and lets the VM handle it with a tight inline loop.
        if !lazy && !hasCaptures && isSimpleGreedyBody(atomBody) {
            // Emit min required copies first (unrolled).
            for _ in 0 ..< min {
                bc.code.append(contentsOf: atomBody)
            }
            // Emit simpleGreedyQuant for the remaining (min..max) range.
            let remainMin: Int32 = 0
            let remainMax: Int32 = (max == Int32.max) ? Int32.max : max - min
            if remainMax > 0 || max == Int32.max {
                // Layout: opcode(1) + offset(4) + min(4) + max(4) + body_len(4) + body
                bc.emitOp(.simpleGreedyQuant)
                let offsetPos = bc.count
                bc.emitI32(0)  // offset placeholder (points past the whole instruction)
                bc.emitU32(UInt32(bitPattern: remainMin))
                bc.emitU32(UInt32(bitPattern: remainMax))
                bc.emitU32(UInt32(atomBody.count))
                bc.code.append(contentsOf: atomBody)
                // Patch offset to point past the instruction (from offset field to end)
                let afterPC = bc.count
                bc.patchI32(offsetPos, Int32(afterPC - offsetPos - 4))
            }
            return
        }

        if min == 0 && max == Int32.max {
            // * (or *?)
            let splitPos: Int
            if lazy {
                splitPos = bc.emitSplitGotoFirst()
            } else {
                splitPos = bc.emitSplitNextFirst()
            }

            // Push char pos for the empty-check -- only bodies that can match
            // the empty string need one.
            let needsEmptyCheck = reCheckAdvance(atomBody) != 1
            if needsEmptyCheck { bc.emitOp(.pushCharPos) }
            emitAtomCaptureReset(atomCaptures, hasCaptures)
            bc.code.append(contentsOf: atomBody)
            if needsEmptyCheck { bc.emitOp(.checkAdvance) }

            // Loop back.
            let loopPos = bc.emitGoto()
            bc.patchI32(loopPos, Int32(splitPos - loopPos - 4 - 1))

            bc.patchJump(splitPos)
        } else if min == 1 && max == Int32.max {
            // + (or +?)
            if reCheckAdvance(atomBody) == 1 {
                // The body always consumes, so no iteration can be empty and the
                // loop can stay compact: body, then a split back to the top.
                //
                // The split's jump target is `loopTop`, an opcode position, and
                // the VM computes target = splitPos + 4 + offset (splitPos is the
                // offset field, one byte past the opcode).  This used to subtract
                // one byte too many and landed *before* the loop head.
                //
                // Greedy means "prefer another iteration": jump back first and
                // keep "fall through / exit" as the backtrack alternative, i.e.
                // split_goto_first.  Lazy is the mirror image.  These two were
                // swapped, which made every greedy `x+` behave lazily.
                let loopTop = bc.count
                emitAtomCaptureReset(atomCaptures, hasCaptures)
                bc.code.append(contentsOf: atomBody)
                let splitPos = lazy ? bc.emitSplitNextFirst() : bc.emitSplitGotoFirst()
                bc.patchI32(splitPos, Int32(loopTop - splitPos - 4))
            } else {
                // The body may match empty.  The first iteration is mandatory and
                // must run *without* the zero-advance check, so emit it unrolled
                // and follow it with a plain `*` loop.
                emitAtomCaptureReset(atomCaptures, hasCaptures)
                bc.code.append(contentsOf: atomBody)

                let splitPos = lazy ? bc.emitSplitGotoFirst() : bc.emitSplitNextFirst()
                bc.emitOp(.pushCharPos)
                emitAtomCaptureReset(atomCaptures, hasCaptures)
                bc.code.append(contentsOf: atomBody)
                bc.emitOp(.checkAdvance)
                let loopPos = bc.emitGoto()
                bc.patchI32(loopPos, Int32(splitPos - loopPos - 4 - 1))
                bc.patchJump(splitPos)
            }
        } else if min == 0 && max == 1 {
            // ? (or ??).  RepeatMatcher's min is 0, so an iteration that
            // matches empty fails (ECMA-262 22.2.2.3.1 step 2.b) and the body
            // backtracks into a non-empty match: /(?:a*?)?/ matches "a".
            let needsEmptyCheck = reCheckAdvance(atomBody) != 1
            let splitPos: Int
            if lazy {
                splitPos = bc.emitSplitGotoFirst()
            } else {
                splitPos = bc.emitSplitNextFirst()
            }
            if needsEmptyCheck { bc.emitOp(.pushCharPos) }
            emitAtomCaptureReset(atomCaptures, hasCaptures)
            bc.code.append(contentsOf: atomBody)
            if needsEmptyCheck { bc.emitOp(.checkAdvance) }
            bc.patchJump(splitPos)
        } else {
            // General {n,m}.  The mandatory copies never get the zero-advance
            // check; only the optional ones (where RepeatMatcher's `min` is
            // already 0) do, and only when the body can match empty at all.
            let needsEmptyCheck = reCheckAdvance(atomBody) != 1

            // Emit min required copies.
            for _ in 0 ..< min {
                emitAtomCaptureReset(atomCaptures, hasCaptures)
                bc.code.append(contentsOf: atomBody)
            }

            if max == Int32.max {
                // {n,} — emit a * loop for the remaining
                let splitPos: Int
                if lazy {
                    splitPos = bc.emitSplitGotoFirst()
                } else {
                    splitPos = bc.emitSplitNextFirst()
                }
                if needsEmptyCheck { bc.emitOp(.pushCharPos) }
                emitAtomCaptureReset(atomCaptures, hasCaptures)
                bc.code.append(contentsOf: atomBody)
                if needsEmptyCheck { bc.emitOp(.checkAdvance) }
                let loopPos = bc.emitGoto()
                bc.patchI32(loopPos, Int32(splitPos - loopPos - 4 - 1))
                bc.patchJump(splitPos)
            } else {
                // {n,m} where m is finite — emit (m-n) optional copies,
                // nested like (?:x(?:x(?:x)?)?)?: declining one iteration
                // leaves the loop.  Each split used to skip only its own copy
                // and fall into the next one, so a lazy loop, on backtracking,
                // ran a LATER copy before retrying the inner quantifiers of
                // the earlier ones (/^(a+?){1,3}?$/ captured "aa", not "a").
                let extra = max - min
                var splitPositions = [Int]()
                splitPositions.reserveCapacity(Int(extra))
                for _ in 0 ..< extra {
                    splitPositions.append(lazy ? bc.emitSplitGotoFirst() : bc.emitSplitNextFirst())
                    if needsEmptyCheck { bc.emitOp(.pushCharPos) }
                    emitAtomCaptureReset(atomCaptures, hasCaptures)
                    bc.code.append(contentsOf: atomBody)
                    if needsEmptyCheck { bc.emitOp(.checkAdvance) }
                }
                for sp in splitPositions { bc.patchJump(sp) }
            }
        }
    }

    // MARK: Atom

    /// Parse an atom.  Returns true if something was emitted (or an error set).
    func parseAtom() -> Bool {
        guard let c = advance() else { return false }

        switch c {
        case 0x5C: // backslash
            return parseEscapedAtom()

        case 0x2E: // .
            if flags.contains(.dotAll) {
                bc.emitOp(.any)
            } else {
                bc.emitOp(.dot)
            }
            return true

        case 0x5E: // ^
            bc.emitOp(.lineStart)
            return true

        case 0x24: // $
            bc.emitOp(.lineEnd)
            return true

        case 0x28: // (
            return parseGroup()

        case 0x29: // )
            pos -= 1
            return false

        case 0x5B: // [
            return parseCharClass()

        case 0x5D: // ]
            if flags.isUnicode {
                setError("unmatched ']'")
                return false
            }
            bc.emitChar(c)
            return true

        case 0x7B: // {
            if flags.isUnicode {
                setError("nothing to repeat")
                return false
            }
            // Annex B: a lone `{` is literal, but a well-formed braced
            // quantifier with nothing before it (`/a{2}{3}/`, `/{1}/`) is
            // still a SyntaxError (InvalidBracedQuantifier).
            pos -= 1
            if tryParseQuantifierBraces() != nil {
                setError("nothing to repeat")
                return false
            }
            pos += 1
            bc.emitChar(c)
            return true

        case 0x7D: // }
            if flags.isUnicode {
                setError("unmatched '}'")
                return false
            }
            bc.emitChar(c)
            return true

        case 0x2A, 0x2B, 0x3F: // *, +, ?
            setError("nothing to repeat")
            return false

        case 0x7C: // |  — should not reach here
            pos -= 1
            return false

        default:
            emitCharWithCase(c)
            return true
        }
    }

    /// Emit a character match.  Under `i` the VM compares Canonicalize() of
    /// both sides (see REVirtualMachine.matchCharCaseInsensitive), so the
    /// literal itself is emitted unchanged.
    func emitCharWithCase(_ c: UInt32) {
        bc.emitChar(c)
    }

    /// WordCharacters(rer) as a range list (adds U+017F / U+212A under `ui`).
    func wordCharSet() -> [CharRange] {
        var r = lreWordCharRanges()
        if flags.isUnicode && flags.contains(.ignoreCase) {
            r.append(CharRange(0x017F))
            r.append(CharRange(0x212A))
            r = crNormalize(r)
        }
        return r
    }

    /// Emit a CharacterSetMatcher for `ranges` (ECMA-262 22.2.2.7.1).  Under
    /// `i` the set is canonicalised first and only then negated; the VM
    /// canonicalises the input character before the membership test.
    func emitCharSet(_ ranges: [CharRange], invert: Bool = false) {
        var set = crNormalize(ranges)
        if flags.contains(.ignoreCase) {
            set = LRECaseTables.forFlags(flags).canonicalizeSet(set)
        }
        if invert {
            set = crComplement(set)
            // Non-unicode input is UTF-16 code units: keep the class 16-bit.
            if !flags.isUnicode {
                set = crIntersection(set, [CharRange(0, 0xFFFF)])
            }
        }
        emitCharClassRanges(set)
    }

    // MARK: Escaped atom (\...)

    /// Annex B keeps an invalid control prefix as a literal backslash followed by a separate c atom.
    private func parseControlEscape(inClass: Bool) -> UInt32? {
        if let next = peek() {
            let letter = (0x41...0x5A).contains(next) || (0x61...0x7A).contains(next)
            if letter || (inClass && !flags.isUnicode && (isDigit(next) || next == 0x5F)) {
                pos += 1
                return next % 32
            }
        }
        if flags.isUnicode {
            setError(peek() == nil ? "pattern ends after \\c" : "invalid control escape")
            return nil
        }
        pos -= 1
        return 0x5C
    }

    func parseEscapedAtom() -> Bool {
        guard let c = advance() else {
            setError("pattern ends with backslash")
            return false
        }

        switch c {
        case 0x64: // d
            emitCharSet([CharRange(0x30, 0x39)])
            return true
        case 0x44: // D
            if flags.contains(.unicodeSets) { emitCharSet(vComplement(vFold([CharRange(0x30, 0x39)]))); return true }
            emitCharSet([CharRange(0x30, 0x39)], invert: true)
            return true
        case 0x77: // w
            emitCharSet(wordCharSet())
            return true
        case 0x57: // W
            if flags.contains(.unicodeSets) { emitCharSet(vComplement(vFold(wordCharSet()))); return true }
            emitCharSet(crComplement(wordCharSet()))
            return true
        case 0x73: // s
            emitCharSet(lreSpaceCharRanges())
            return true
        case 0x53: // S
            if flags.contains(.unicodeSets) { emitCharSet(vComplement(vFold(lreSpaceCharRanges()))); return true }
            emitCharSet(lreSpaceCharRanges(), invert: true)
            return true
        case 0x62: // b
            bc.emitOp(.wordBoundary)
            return true
        case 0x42: // B
            bc.emitOp(.notWordBoundary)
            return true
        case 0x70, 0x50: // p, P  — Unicode property escape
            if !flags.isUnicode {
                // Annex B identity escape: /\p{L}/ matches "p{L}".
                emitCharWithCase(c)
                return true
            }
            let negate = (c == 0x50)
            guard expect(0x7B) else {
                setError("invalid Unicode property escape")
                return false
            }
            var propChars = [UInt32]()
            while let ch = peek(), ch != 0x7D {
                propChars.append(ch)
                pos += 1
            }
            let propName = patternString(propChars)
            guard expect(0x7D) else {
                setError("unterminated Unicode property escape")
                return false
            }
            if flags.contains(.unicodeSets) {
                // v: \p is MaybeSimpleCaseFolding(A); \P is the complement of that over the canonical characters.
                if let ps = vPropertyOfStrings(propName) {
                    // MayContainStrings: \P{} of a property of strings is an early SyntaxError.
                    if negate { setError("negated character class may contain strings"); return false }
                    emitVSet(ps)
                    return true
                }
                guard let a = regExpUnicodeHooks.propertyRanges(propName, false) else {
                    setError("invalid Unicode property name: \(propName)")
                    return false
                }
                emitCharSet(negate ? vComplement(vFold(a)) : vFold(a))
                return true
            }
            guard let ranges = regExpUnicodeHooks.propertyRanges(propName, negate) else {
                setError("invalid Unicode property name: \(propName)")
                return false
            }
            emitCharSet(ranges)
            return true

        case 0x30: // \0  — NUL
            if pos < pattern.count && isDigit(pattern[pos]) && !flags.isUnicode {
                // Octal escape (legacy).
                return parseOctalEscape(firstDigit: 0)
            }
            emitCharWithCase(0)
            return true

        case 0x31...0x39: // 1-9 — backreference
            // DecimalEscape takes every digit.  It is a back reference when
            // the number is <= the number of capturing groups in the WHOLE
            // pattern (forward references included: `\1(a)` refers to the
            // group that follows and matches empty).
            let afterFirstDigit = pos
            var num = Int(c - 0x30)
            while let nc = peek(), nc >= 0x30 && nc <= 0x39 {
                num = min(num * 10 + Int(nc - 0x30), 1_000_000)
                pos += 1
            }
            if num >= totalCaptureCount {
                if flags.isUnicode {
                    setError("invalid backreference \\\(num)")
                    return false
                }
                // Annex B.1.2: otherwise it is a legacy octal escape (\1 is
                // U+0001, \12 is U+000A), or an identity escape for 8 and 9.
                pos = afterFirstDigit
                if c <= 0x37 { return parseOctalEscape(firstDigit: c - 0x30) }
                emitCharWithCase(c)
                return true
            }
            bc.emitOp(isBackward ? .backwardBackReference : .backReference)
            bc.emit(UInt8(num & 0xFF))
            return true

        case 0x6B: // k — named backreference
            // Annex B: without u and without any named group in the pattern,
            // `\k` is an identity escape.
            if !flags.isUnicode && !allGroupNames.contains(where: { $0 != nil }) {
                emitCharWithCase(c)
                return true
            }
            guard expect(0x3C) else {
                setError("expected '<' after \\k")
                return false
            }
            var nameChars = [UInt32]()
            while let ch = peek(), ch != 0x3E {
                nameChars.append(ch)
                pos += 1
            }
            let name = decodeGroupName(nameChars) ?? patternString(nameChars)
            guard expect(0x3E) else {
                setError("unterminated named backreference")
                return false
            }
            // Find group index (the group may follow the reference). A duplicated name refers to every group of
            // that name in turn: at most one of them participates and the others (undefined) match empty.
            if allGroupNames.contains(where: { $0 == name }) {
                for idx in allGroupNames.indices where allGroupNames[idx] == name {
                    bc.emitOp(isBackward ? .backwardBackReference : .backReference)
                    bc.emit(UInt8(idx & 0xFF))
                }
            } else {
                setError("undefined named backreference: \(name)")
                return false
            }
            return true

        case 0x74: emitCharWithCase(0x09); return true // \t
        case 0x6E: emitCharWithCase(0x0A); return true // \n
        case 0x76: emitCharWithCase(0x0B); return true // \v
        case 0x66: emitCharWithCase(0x0C); return true // \f
        case 0x72: emitCharWithCase(0x0D); return true // \r

        case 0x63: // \cX
            guard let control = parseControlEscape(inClass: false) else { return false }
            emitCharWithCase(control)
            return true

        case 0x78: // \xHH
            let hexStart = pos
            guard let h1 = parseHexDigit(), let h2 = parseHexDigit() else {
                if flags.isUnicode {
                    setError("invalid hex escape")
                    return false
                }
                pos = hexStart           // Annex B: `\x1g` is "x1g"
                emitCharWithCase(0x78) // literal 'x'
                return true
            }
            emitCharWithCase((h1 << 4) | h2)
            return true

        case 0x75: // \uHHHH or \u{HHHH}
            let hexStart = pos
            if flags.isUnicode && expect(0x7B) {
                // \u{HHHH+} (u / v only; otherwise `\u{2}` is "u" repeated twice)
                var val: UInt32 = 0
                var count = 0
                while let d = parseHexDigit() {
                    val = (val << 4) | d
                    count += 1
                    if val > 0x10FFFF { setError("Unicode escape out of range"); return false }
                }
                guard count > 0, expect(0x7D) else {
                    setError("invalid Unicode escape")
                    return false
                }
                emitCharWithCase(val)
            } else {
                guard let h1 = parseHexDigit(), let h2 = parseHexDigit(),
                      let h3 = parseHexDigit(), let h4 = parseHexDigit() else {
                    if flags.isUnicode {
                        setError("invalid Unicode escape")
                        return false
                    }
                    pos = hexStart
                    emitCharWithCase(0x75) // literal 'u'
                    return true
                }
                var val = (h1 << 12) | (h2 << 8) | (h3 << 4) | h4
                // Check for surrogate pair \uD800\uDC00.
                if val >= 0xD800 && val <= 0xDBFF && flags.isUnicode {
                    let saved = pos
                    if expect(0x5C) && expect(0x75) {
                        if let l1 = parseHexDigit(), let l2 = parseHexDigit(),
                           let l3 = parseHexDigit(), let l4 = parseHexDigit() {
                            let lo = (l1 << 12) | (l2 << 8) | (l3 << 4) | l4
                            if lo >= 0xDC00 && lo <= 0xDFFF {
                                val = 0x10000 + ((val - 0xD800) << 10) + (lo - 0xDC00)
                            } else {
                                pos = saved
                            }
                        } else {
                            pos = saved
                        }
                    } else {
                        pos = saved
                    }
                }
                emitCharWithCase(val)
            }
            return true

        default:
            // Identity escape (in unicode mode, only syntax characters are allowed).
            if flags.isUnicode {
                if isSyntaxChar(c) {
                    emitCharWithCase(c)
                    return true
                }
                setError("invalid escape sequence")
                return false
            }
            emitCharWithCase(c)
            return true
        }
    }

    func parseOctalEscape(firstDigit: UInt32) -> Bool {
        emitCharWithCase(scanLegacyOctal(firstDigit: firstDigit))
        return true
    }

    /// LegacyOctalEscapeSequence after its first digit: at most three digits
    /// in all, value <= 0o377.
    func scanLegacyOctal(firstDigit: UInt32) -> UInt32 {
        var val = firstDigit
        for _ in 0 ..< 2 {
            guard let c = peek(), c >= 0x30 && c <= 0x37 else { break }
            let newVal = val * 8 + (c - 0x30)
            if newVal > 0xFF { break }
            val = newVal
            pos += 1
        }
        return val
    }

    func parseHexDigit() -> UInt32? {
        guard let c = peek() else { return nil }
        var val: UInt32
        if c >= 0x30 && c <= 0x39 {
            val = c - 0x30
        } else if c >= 0x41 && c <= 0x46 {
            val = c - 0x41 + 10
        } else if c >= 0x61 && c <= 0x66 {
            val = c - 0x61 + 10
        } else {
            return nil
        }
        pos += 1
        return val
    }

    func isSyntaxChar(_ c: UInt32) -> Bool {
        switch c {
        case 0x24, 0x28, 0x29, 0x2A, 0x2B, 0x2E, 0x2F, 0x3F,
             0x5B, 0x5C, 0x5D, 0x5E, 0x7B, 0x7C, 0x7D:
            return true
        default:
            return false
        }
    }

    // MARK: Groups

    func parseGroup() -> Bool {
        // We consumed '(' already.
        if expect(0x3F) {
            // Non-capturing or special group.
            if expect(0x3A) {
                // (?:...)
                parseDisjunction()
                guard expect(0x29) else {
                    setError("unterminated group")
                    return false
                }
                return true
            } else if expect(0x3D) {
                // (?=...)  lookahead
                return parseLookahead(negative: false)
            } else if expect(0x21) {
                // (?!...)  negative lookahead
                return parseLookahead(negative: true)
            } else if expect(0x3C) {
                // (?<  — could be named group, lookbehind (?<=...) or (?<!...)
                if expect(0x3D) {
                    return parseLookbehind(negative: false)
                } else if expect(0x21) {
                    return parseLookbehind(negative: true)
                } else {
                    // Named group (?<name>...)
                    return parseNamedGroup()
                }
            } else {
                setError("invalid group specifier")
                return false
            }
        } else {
            // Capturing group.
            let groupId = captureCount
            captureCount += 1
            groupNames.append(nil)

            bc.emitOp(isBackward ? .saveEnd : .saveStart)
            bc.emit(UInt8(groupId & 0xFF))

            parseDisjunction()

            bc.emitOp(isBackward ? .saveStart : .saveEnd)
            bc.emit(UInt8(groupId & 0xFF))

            guard expect(0x29) else {
                setError("unterminated group")
                return false
            }
            return true
        }
    }

    func parseNamedGroup() -> Bool {
        var nameChars = [UInt32]()
        while let ch = peek(), ch != 0x3E /* > */ {
            nameChars.append(ch)
            pos += 1
        }
        guard expect(0x3E) else {
            setError("unterminated group name")
            return false
        }
        if nameChars.isEmpty {
            setError("empty group name")
            return false
        }
        guard let name = decodeGroupName(nameChars) else {
            setError("invalid capture group name")
            return false
        }
        // Duplicate names are allowed only in different alternatives of one disjunction.
        for p in namedGroupPaths[name] ?? [] {
            var i = 0
            while i < p.count && i < altPath.count && p[i].disj == altPath[i].disj && p[i].alt == altPath[i].alt { i += 1 }
            if !(i < p.count && i < altPath.count && p[i].disj == altPath[i].disj) {
                setError("duplicate group name: \(name)")
                return false
            }
        }
        namedGroupPaths[name, default: []].append(altPath)

        let groupId = captureCount
        captureCount += 1
        groupNames.append(name)
        hasNamedGroups = true

        bc.emitOp(isBackward ? .saveEnd : .saveStart)
        bc.emit(UInt8(groupId & 0xFF))

        parseDisjunction()

        bc.emitOp(isBackward ? .saveStart : .saveEnd)
        bc.emit(UInt8(groupId & 0xFF))

        guard expect(0x29) else {
            setError("unterminated group")
            return false
        }
        return true
    }

    func parseLookahead(negative: Bool) -> Bool {
        let op: RegExpOpcode = negative ? .negativeLookahead : .lookahead
        let opStart = bc.count
        defer { lastLookStart = opStart; lastLookEnd = bc.count; lastLookIsBehind = false }
        bc.emitOp(op)
        let patchPos = bc.count
        bc.emitI32(0)  // offset placeholder
        let captureStart = captureCount
        bc.emit(UInt8(captureStart & 0xFF))

        let savedDir = isBackward
        isBackward = false
        parseDisjunction()
        isBackward = savedDir

        bc.emitOp(.match)
        bc.patchJump(patchPos)
        // Patch the capture count.
        bc.code[patchPos + 4] = UInt8(captureCount & 0xFF)

        guard expect(0x29) else {
            setError("unterminated lookahead")
            return false
        }
        return true
    }

    func parseLookbehind(negative: Bool) -> Bool {
        // Lookbehind is compiled similarly to lookahead but with
        // prev instructions to scan backward.
        let op: RegExpOpcode = negative ? .negativeLookahead : .lookahead
        let opStart = bc.count
        defer { lastLookStart = opStart; lastLookEnd = bc.count; lastLookIsBehind = true }
        bc.emitOp(op)
        let patchPos = bc.count
        bc.emitI32(0)
        let captureStart = captureCount
        bc.emit(UInt8(captureStart & 0xFF))

        // The body is compiled right to left (see isBackward) and runs from
        // the current position towards the start of the input.
        let savedDir = isBackward
        isBackward = true
        parseDisjunction()
        isBackward = savedDir

        bc.emitOp(.match)
        bc.patchJump(patchPos)
        bc.code[patchPos + 4] = UInt8(captureCount & 0xFF)

        guard expect(0x29) else {
            setError("unterminated lookbehind")
            return false
        }
        return true
    }

    // MARK: Character class [...]

    func parseCharClass() -> Bool {
        if flags.contains(.unicodeSets) { return parseClassV() }
        var negate = false
        if expect(0x5E) { // ^
            negate = true
        }

        var ranges = [CharRange]()

        while let c = peek(), c != 0x5D /* ] */ {
            _classPropertyStash = nil
            let (lo, ok) = parseClassAtom()
            if !ok { return false }

            // Check if this was a shorthand class or property escape.
            if let propRanges = _classPropertyStash {
                // \p{}, \P{} inside class — add the ranges directly.
                ranges.append(contentsOf: propRanges)
                _classPropertyStash = nil
                if flags.isUnicode && peekIs(0x2D) && pos + 1 < pattern.count && pattern[pos + 1] != 0x5D {
                    setError("character class range with shorthand class")
                    return false
                }
                continue
            }
            if let shorthand = expandClassAtomSentinel(lo) {
                ranges.append(contentsOf: shorthand)
                if flags.isUnicode && peekIs(0x2D) && pos + 1 < pattern.count && pattern[pos + 1] != 0x5D {
                    setError("character class range with shorthand class")
                    return false
                }
                continue
            }

            if expect(0x2D) { // -
                if peekIs(0x5D) {
                    // trailing '-' — treat both lo and '-' as literals.
                    crAddChar(&ranges, lo)
                    crAddChar(&ranges, 0x2D)
                    continue
                }
                _classPropertyStash = nil
                let (hi, ok2) = parseClassAtom()
                if !ok2 { return false }
                // If either side was a shorthand, ranges are not valid.
                if _classPropertyStash != nil || expandClassAtomSentinel(hi) != nil {
                    if flags.isUnicode {
                        setError("character class range with shorthand class")
                        return false
                    }
                    crAddChar(&ranges, lo)
                    crAddChar(&ranges, 0x2D)
                    if let propR = _classPropertyStash {
                        ranges.append(contentsOf: propR)
                    } else if let sh = expandClassAtomSentinel(hi) {
                        ranges.append(contentsOf: sh)
                    } else {
                        crAddChar(&ranges, hi)
                    }
                    continue
                }
                if lo > hi {
                    // A SyntaxError with or without u (Annex B only relaxes
                    // ranges that have a class escape such as \w at one end).
                    setError("range out of order in character class")
                    return false
                } else {
                    crAddRange(&ranges, lo, hi)
                }
            } else {
                crAddChar(&ranges, lo)
            }
        }

        guard expect(0x5D) else {
            setError("unterminated character class")
            return false
        }

        // Canonicalise under `i`, THEN negate (CharacterSetMatcher).
        emitCharSet(ranges, invert: negate)
        return true
    }

    /// Expand sentinel values returned by parseClassAtom for shorthand classes.
    /// Returns nil if the value is not a sentinel.
    private func expandClassAtomSentinel(_ val: UInt32) -> [CharRange]? {
        switch val {
        case 0xFFFF_FFFF: return [CharRange(0x30, 0x39)]                              // \d
        case 0xFFFF_FFFE: return crComplement([CharRange(0x30, 0x39)])                 // \D
        case 0xFFFF_FFFD: return wordCharSet()                                          // \w
        case 0xFFFF_FFFC: return crComplement(wordCharSet())                            // \W
        case 0xFFFF_FFFB: return lreSpaceCharRanges()                                   // \s
        case 0xFFFF_FFFA: return crComplement(lreSpaceCharRanges())                     // \S
        case 0xFFFF_FFF0: return _classPropertyStash                                    // \p{}/\P{}
        default:          return nil
        }
    }

    /// Parse one atom inside a character class. Returns (codePoint, success).
    func parseClassAtom() -> (UInt32, Bool) {
        guard let c = advance() else {
            setError("unterminated character class")
            return (0, false)
        }

        if c == 0x5C { // backslash
            guard let esc = advance() else {
                setError("pattern ends with backslash in class")
                return (0, false)
            }
            switch esc {
            case 0x64: // \d
                return (0xFFFF_FFFF, true) // sentinel; handled below
            case 0x44:
                return (0xFFFF_FFFE, true)
            case 0x77:
                return (0xFFFF_FFFD, true)
            case 0x57:
                return (0xFFFF_FFFC, true)
            case 0x73:
                return (0xFFFF_FFFB, true)
            case 0x53:
                return (0xFFFF_FFFA, true)
            case 0x74: return (0x09, true)
            case 0x6E: return (0x0A, true)
            case 0x76: return (0x0B, true)
            case 0x66: return (0x0C, true)
            case 0x72: return (0x0D, true)
            case 0x62: return (0x08, true) // \b in char class = backspace
            case 0x30:
                if pos < pattern.count && isDigit(pattern[pos]) && !flags.isUnicode {
                    return (scanLegacyOctal(firstDigit: 0), true)
                }
                return (0, true) // NUL
            case 0x31...0x39:
                // Annex B ClassEscape: legacy octal escape, or 8 / 9 literally.
                if flags.isUnicode {
                    setError("invalid class escape")
                    return (0, false)
                }
                if esc <= 0x37 { return (scanLegacyOctal(firstDigit: esc - 0x30), true) }
                return (esc, true)
            case 0x63: // \cX
                guard let control = parseControlEscape(inClass: true) else { return (0, false) }
                return (control, true)
            case 0x78: // \xHH
                let hexStart = pos
                guard let h1 = parseHexDigit(), let h2 = parseHexDigit() else {
                    if flags.isUnicode { setError("invalid hex escape in class"); return (0, false) }
                    pos = hexStart
                    return (0x78, true)
                }
                return ((h1 << 4) | h2, true)
            case 0x75: // \uHHHH or \u{HHHH}
                let hexStart = pos
                if flags.isUnicode && expect(0x7B) {
                    var val: UInt32 = 0; var cnt = 0
                    while let d = parseHexDigit() {
                        val = (val << 4) | d; cnt += 1
                        if val > 0x10FFFF { setError("Unicode escape out of range"); return (0, false) }
                    }
                    guard cnt > 0, expect(0x7D) else { setError("invalid \\u{} escape"); return (0, false) }
                    return (val, true)
                }
                guard let h1 = parseHexDigit(), let h2 = parseHexDigit(),
                      let h3 = parseHexDigit(), let h4 = parseHexDigit() else {
                    if flags.isUnicode { setError("invalid \\u in class"); return (0, false) }
                    pos = hexStart
                    return (0x75, true)
                }
                let val = (h1 << 12) | (h2 << 8) | (h3 << 4) | h4
                // With u, `\uD83D\uDE00` is ONE class atom (RegExpUnicodeEscapeSequence[+UnicodeMode]), as outside a class.
                if flags.isUnicode && val >= 0xD800 && val <= 0xDBFF {
                    let saved = pos
                    if expect(0x5C) && expect(0x75), let l1 = parseHexDigit(), let l2 = parseHexDigit(),
                       let l3 = parseHexDigit(), let l4 = parseHexDigit() {
                        let lo = (l1 << 12) | (l2 << 8) | (l3 << 4) | l4
                        if lo >= 0xDC00 && lo <= 0xDFFF { return (0x10000 + ((val - 0xD800) << 10) + (lo - 0xDC00), true) }
                    }
                    pos = saved
                }
                return (val, true)
            case 0x70 where flags.isUnicode, 0x50 where flags.isUnicode: // \p{} / \P{} inside class
                let neg = (esc == 0x50)
                guard expect(0x7B) else { setError("expected '{' after \\p/\\P"); return (0, false) }
                var propChars = [UInt32]()
                while let ch = peek(), ch != 0x7D { propChars.append(ch); pos += 1 }
                let propName = patternString(propChars)
                guard expect(0x7D) else { setError("unterminated \\p{}"); return (0, false) }
                guard let pr = regExpUnicodeHooks.propertyRanges(propName, neg) else {
                    setError("invalid Unicode property: \(propName)"); return (0, false)
                }
                // Sentinel that tells the caller to add these ranges directly.
                // We encode the index into a global stash.
                _classPropertyStash = pr
                return (0xFFFF_FFF0, true) // property sentinel

            default:
                if flags.isUnicode && !isSyntaxChar(esc) && esc != 0x2D {
                    setError("invalid escape in character class")
                    return (0, false)
                }
                return (esc, true)
            }
        }

        return (c, true)
    }

    // Stash for property ranges parsed inside a class atom.
    var _classPropertyStash: [CharRange]? = nil

    /// Emit a character class (range/range32 opcode) from normalised ranges.
    func emitCharClassRanges(_ ranges: [CharRange]) {
        // Decide 16-bit vs 32-bit.
        let need32 = ranges.contains { $0.hi > 0xFFFF }

        if need32 {
            bc.emitOp(.range32)
            let pairCount = ranges.count
            bc.emitU16(UInt16(pairCount > 0xFFFF ? 0xFFFF : pairCount))
            for r in ranges {
                bc.emitU32(r.lo)
                bc.emitU32(r.hi)
            }
        } else {
            bc.emitOp(.range)
            let pairCount = ranges.count
            bc.emitU16(UInt16(pairCount > 0xFFFF ? 0xFFFF : pairCount))
            for r in ranges {
                bc.emitU16(UInt16(r.lo))
                bc.emitU16(UInt16(r.hi))
            }
        }
    }
}

// ============================================================================
// MARK: - Predefined character class ranges
// ============================================================================

/// \w character ranges.
nonisolated func lreWordCharRanges() -> [CharRange] {
    return [
        CharRange(0x30, 0x39),    // 0-9
        CharRange(0x41, 0x5A),    // A-Z
        CharRange(0x5F, 0x5F),    // _
        CharRange(0x61, 0x7A),    // a-z
    ]
}

/// \s character ranges (ECMAScript WhiteSpace + LineTerminator).
nonisolated func lreSpaceCharRanges() -> [CharRange] {
    return [
        CharRange(0x09, 0x0D),    // TAB, LF, VT, FF, CR
        CharRange(0x20, 0x20),    // SPACE
        CharRange(0xA0, 0xA0),    // NBSP
        CharRange(0x1680, 0x1680),
        CharRange(0x2000, 0x200A),
        CharRange(0x2028, 0x2029),
        CharRange(0x202F, 0x202F),
        CharRange(0x205F, 0x205F),
        CharRange(0x3000, 0x3000),
        CharRange(0xFEFF, 0xFEFF),
    ]
}

/// Line terminator ranges (for . without s flag).
nonisolated private func lreLineTerminatorRanges() -> [CharRange] {
    return [
        CharRange(0x0A, 0x0A),
        CharRange(0x0D, 0x0D),
        CharRange(0x2028, 0x2029),
    ]
}


// MARK: - v-mode character classes (ECMA-262 22.2.1 ClassSetExpression, 22.2.2.9 CompileToCharSet)
// ============================================================================
// With the `v` flag a class is a set of strings (single code points live in `ranges`, every other string, the empty
// one included, in `strings`). Operands are case-folded (MaybeSimpleCaseFolding) when `i` is set, and complements are
// taken over the canonical characters only (AllCharacters), so `/\P{Lu}/iv` does not match "a".
// Properties of strings (`\p{RGI_Emoji}` ...) are sets of strings like `\q{}` (MayContainStrings, so `\P{}` and `[^...]`
// of one are SyntaxErrors); their strings are emitted longest first.

private nonisolated struct VSet {
    var ranges: [CharRange] = []
    var strings: Set<[UInt32]> = []
    var mayContainStrings = false
}

private nonisolated func vIsDoublePunctuatorChar(_ c: UInt32) -> Bool {
    switch c {
    case 0x26, 0x21, 0x23, 0x24, 0x25, 0x2A, 0x2B, 0x2C, 0x2E, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x5E, 0x60, 0x7E:
        return true   // & ! # $ % * + , . : ; < = > ? @ ^ ` ~
    default:
        return false
    }
}

private nonisolated func vIsReservedPunctuator(_ c: UInt32) -> Bool {
    switch c {
    case 0x26, 0x2D, 0x21, 0x23, 0x25, 0x2C, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x40, 0x60, 0x7E:
        return true   // & - ! # % , : ; < = > @ ` ~
    default:
        return false
    }
}

private nonisolated func vIsSetSyntaxChar(_ c: UInt32) -> Bool {
    switch c {
    case 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x2D, 0x5C, 0x7C: return true   // ( ) [ ] { } / - \ |
    default: return false
    }
}

nonisolated extension RECompiler {
    /// MaybeSimpleCaseFolding for a set of characters.
    func vFold(_ r: [CharRange]) -> [CharRange] {
        let n = crNormalize(r)
        return flags.contains(.ignoreCase) ? LRECaseTables.unicode.canonicalizeSet(n) : n
    }

    /// CharacterComplement(rer, S): complement over AllCharacters (canonical characters only under `i`).
    func vComplement(_ r: [CharRange]) -> [CharRange] {
        let c = crComplement(r)
        return flags.contains(.ignoreCase) ? crSubtraction(c, LRECaseTables.unicode.changedRanges) : c
    }

    private func vFoldChar(_ c: UInt32) -> UInt32 {
        flags.contains(.ignoreCase) ? LRECaseTables.unicode.canonicalize(c) : c
    }

    /// `\p{name}` for a property of strings as a v-mode set (MaybeSimpleCaseFolding on every string), or nil when
    /// `name` is not one. Sequences fold to themselves today (no cased characters), but `i` is applied anyway.
    private func vPropertyOfStrings(_ name: String) -> VSet? {
        guard let p = regExpUnicodeHooks.propertyOfStrings(name) else { return nil }
        let strs = flags.contains(.ignoreCase) ? p.strings.map { $0.map(vFoldChar) } : p.strings
        return VSet(ranges: vFold(p.ranges), strings: Set(strs), mayContainStrings: true)
    }

    func parseClassV() -> Bool {
        let negate = expect(0x5E)
        guard let set = parseClassContentsV() else { return false }
        guard expect(0x5D) else { setError("unterminated character class"); return false }
        if negate {
            if set.mayContainStrings { setError("negated character class may contain strings"); return false }
            emitVSet(VSet(ranges: vComplement(set.ranges)))
        } else {
            emitVSet(set)
        }
        return true
    }

    private func peekIsPair(_ c: UInt32) -> Bool {
        pos + 1 < pattern.count && pattern[pos] == c && pattern[pos + 1] == c
    }

    /// ClassContents in v mode, up to (not including) the closing `]`. nil with `error` set on a syntax error.
    private func parseClassContentsV() -> VSet? {
        guard let c0 = peek() else { setError("unterminated character class"); return nil }
        if c0 == 0x5D { return VSet() }
        guard let first = parseClassSetItemV() else { return nil }
        let isIntersection = peekIsPair(0x26), isSubtraction = peekIsPair(0x2D)
        if isIntersection || isSubtraction {
            guard !first.isRange else { setError("invalid set operation on a range"); return nil }
            let opc: UInt32 = isIntersection ? 0x26 : 0x2D
            var acc = first.set
            while peekIsPair(opc) {
                pos += 2
                if isIntersection && peekIs(0x26) { setError("invalid set operation"); return nil }
                guard let rhs = parseClassSetOperandV() else { return nil }
                if isIntersection {
                    acc = VSet(ranges: crIntersection(acc.ranges, rhs.set.ranges),
                               strings: acc.strings.intersection(rhs.set.strings),
                               mayContainStrings: acc.mayContainStrings && rhs.set.mayContainStrings)
                } else {
                    acc = VSet(ranges: crSubtraction(acc.ranges, rhs.set.ranges),
                               strings: acc.strings.subtracting(rhs.set.strings),
                               mayContainStrings: acc.mayContainStrings)
                }
            }
            guard peekIs(0x5D) else { setError("invalid character in class set operation"); return nil }
            return acc
        }
        var acc = first.set
        while let c = peek(), c != 0x5D {
            if peekIsPair(0x26) || peekIsPair(0x2D) { setError("invalid set operation in class union"); return nil }
            guard let item = parseClassSetItemV() else { return nil }
            acc.ranges = crUnion(acc.ranges, item.set.ranges)
            acc.strings.formUnion(item.set.strings)
            acc.mayContainStrings = acc.mayContainStrings || item.set.mayContainStrings
        }
        return acc
    }

    /// ClassSetRange | ClassSetOperand.
    private func parseClassSetItemV() -> (set: VSet, isRange: Bool)? {
        guard let op = parseClassSetOperandV() else { return nil }
        if let lo = op.ch, peekIs(0x2D), !peekIsPair(0x2D) {
            pos += 1
            guard let hi = parseClassSetCharacterV() else { return nil }
            if lo > hi { setError("range out of order in character class"); return nil }
            return (VSet(ranges: vFold([CharRange(lo, hi)])), true)
        }
        return (op.set, false)
    }

    /// ClassSetOperand: NestedClass | ClassStringDisjunction | ClassSetCharacter. `ch` is set for a lone character.
    private func parseClassSetOperandV() -> (set: VSet, ch: UInt32?)? {
        guard let c = peek() else { setError("unterminated character class"); return nil }
        if c == 0x5B {
            pos += 1
            let neg = expect(0x5E)
            guard let inner = parseClassContentsV() else { return nil }
            guard expect(0x5D) else { setError("unterminated character class"); return nil }
            if neg {
                if inner.mayContainStrings { setError("negated character class may contain strings"); return nil }
                return (VSet(ranges: vComplement(inner.ranges)), nil)
            }
            return (inner, nil)
        }
        if c == 0x5C, pos + 1 < pattern.count {
            let e = pattern[pos + 1]
            switch e {
            case 0x71: // \q{...}
                pos += 2
                return parseClassStringDisjunctionV().map { ($0, nil) }
            case 0x64: pos += 2; return (VSet(ranges: vFold([CharRange(0x30, 0x39)])), nil)
            case 0x44: pos += 2; return (VSet(ranges: vComplement(vFold([CharRange(0x30, 0x39)]))), nil)
            case 0x77: pos += 2; return (VSet(ranges: vFold(wordCharSet())), nil)
            case 0x57: pos += 2; return (VSet(ranges: vComplement(vFold(wordCharSet()))), nil)
            case 0x73: pos += 2; return (VSet(ranges: vFold(lreSpaceCharRanges())), nil)
            case 0x53: pos += 2; return (VSet(ranges: vComplement(vFold(lreSpaceCharRanges()))), nil)
            case 0x70, 0x50:
                pos += 2
                guard expect(0x7B) else { setError("expected '{' after \\p/\\P"); return nil }
                var chars = [UInt32]()
                while let ch = peek(), ch != 0x7D { chars.append(ch); pos += 1 }
                let name = patternString(chars)
                guard expect(0x7D) else { setError("unterminated \\p{}"); return nil }
                if let ps = vPropertyOfStrings(name) {
                    if e == 0x50 { setError("negated character class may contain strings"); return nil }
                    return (ps, nil)
                }
                guard let a = regExpUnicodeHooks.propertyRanges(name, false) else {
                    setError("invalid Unicode property: \(name)"); return nil
                }
                return (VSet(ranges: e == 0x50 ? vComplement(vFold(a)) : vFold(a)), nil)
            default: break
            }
        }
        guard let ch = parseClassSetCharacterV() else { return nil }
        return (VSet(ranges: vFold([CharRange(ch)])), ch)
    }

    /// `\q{` has been consumed up to the `q`: parse `{ ClassString | ClassString ... }`.
    private func parseClassStringDisjunctionV() -> VSet? {
        guard expect(0x7B) else { setError("expected '{' after \\q"); return nil }
        var out = VSet()
        var cur = [UInt32]()
        func finish() {
            if cur.count == 1 { out.ranges = crUnion(out.ranges, [CharRange(cur[0])]) }
            else { out.strings.insert(cur); out.mayContainStrings = true }
            cur.removeAll()
        }
        while true {
            guard let c = peek() else { setError("unterminated \\q{}"); return nil }
            if c == 0x7D { pos += 1; finish(); return out }
            if c == 0x7C { pos += 1; finish(); continue }
            guard let ch = parseClassSetCharacterV() else { return nil }
            cur.append(vFoldChar(ch))
        }
    }

    /// ClassSetCharacter (also the characters of a \q string).
    private func parseClassSetCharacterV() -> UInt32? {
        guard let c = advance() else { setError("unterminated character class"); return nil }
        if c != 0x5C {
            if vIsSetSyntaxChar(c) { setError("invalid character in class: must be escaped"); return nil }
            if vIsDoublePunctuatorChar(c) && peekIs(c) { setError("invalid double punctuator in class"); return nil }
            return c
        }
        guard let e = advance() else { setError("pattern ends with backslash"); return nil }
        switch e {
        case 0x62: return 0x08
        case 0x74: return 0x09
        case 0x6E: return 0x0A
        case 0x76: return 0x0B
        case 0x66: return 0x0C
        case 0x72: return 0x0D
        case 0x30:
            if let d = peek(), d >= 0x30 && d <= 0x39 { setError("invalid class escape"); return nil }
            return 0
        case 0x63:
            return parseControlEscape(inClass: true)
        case 0x78:
            guard let h1 = parseHexDigit(), let h2 = parseHexDigit() else { setError("invalid hex escape"); return nil }
            return (h1 << 4) | h2
        case 0x75:
            if expect(0x7B) {
                var val: UInt32 = 0, n = 0
                while let d = parseHexDigit() {
                    val = (val << 4) | d; n += 1
                    if val > 0x10FFFF { setError("Unicode escape out of range"); return nil }
                }
                guard n > 0, expect(0x7D) else { setError("invalid Unicode escape"); return nil }
                return val
            }
            func hex4() -> UInt32? {
                guard let a = parseHexDigit(), let b = parseHexDigit(), let c = parseHexDigit(), let d = parseHexDigit() else { return nil }
                return (a << 12) | (b << 8) | (c << 4) | d
            }
            guard var val = hex4() else { setError("invalid Unicode escape"); return nil }
            if val >= 0xD800 && val <= 0xDBFF {
                let saved = pos
                if expect(0x5C) && expect(0x75), let lo = hex4(), lo >= 0xDC00 && lo <= 0xDFFF {
                    val = 0x10000 + ((val - 0xD800) << 10) + (lo - 0xDC00)
                } else { pos = saved }
            }
            return val
        default:
            if isSyntaxChar(e) || vIsReservedPunctuator(e) { return e }
            setError("invalid escape in character class")
            return nil
        }
    }

    /// Emit the set: longest strings first, then the single characters, then the empty string.
    ///
    /// The strings are emitted as a trie (reversed strings in lookbehind) with identical subtrees shared, so the
    /// ~2,800 sequences of `\p{RGI_Emoji}` stay ~14 KB of bytecode instead of ~74 KB (over the 64 KB limit). Order is the
    /// spec's: the children of a node start with different characters, so at most one can match and the matching
    /// strings at a position form one chain; trying a node's children before its own end therefore tries the longest
    /// match first and backtracks to the next shorter one, exactly like the longest-first alternation. At the root the
    /// single characters (`ranges`) and then the empty string come after every longer string.
    private func emitVSet(_ s: VSet) {
        if s.strings.isEmpty { emitCharSet(s.ranges); return }
        // Trie over the strings in matching order.
        var kids: [[(UInt32, Int)]] = [[]]
        var term: [Bool] = [false]
        for str in s.strings {
            var n = 0
            for c in (isBackward ? Array(str.reversed()) : str) {
                if let k = kids[n].first(where: { $0.0 == c }) { n = k.1; continue }
                kids.append([]); term.append(false)
                kids[n].append((c, kids.count - 1))
                n = kids.count - 1
            }
            term[n] = true
        }
        // Canonical id per node (bottom-up: children have larger indices than their parent).
        struct Sig: Hashable { var term: Bool; var kids: [UInt32] }
        var canon = [Int](repeating: 0, count: kids.count)
        var ids: [Sig: Int] = [:]
        for n in stride(from: kids.count - 1, through: 0, by: -1) {
            kids[n].sort { $0.0 < $1.0 }
            var sig = Sig(term: term[n], kids: [])
            for (c, k) in kids[n] { sig.kids.append(c); sig.kids.append(UInt32(canon[k])) }
            if let id = ids[sig] { canon[n] = id } else { canon[n] = ids.count; ids[sig] = ids.count }
        }
        var emitted = [Int: Int]()          // canonical id -> code offset
        var toEnd = [Int]()                 // goto offsets to patch to the end of the set
        func gotoEnd() { toEnd.append(bc.emitGoto()) }
        func step(_ c: UInt32) {
            if isBackward { bc.emitOp(.prev) }
            bc.emitChar(c)
            if isBackward { bc.emitOp(.prev) }
        }
        func charSet(_ r: [CharRange]) {
            let st = bc.count
            emitCharSet(r)
            if isBackward { wrapBackwardCharAtom(st) }
        }
        func alternatives(_ alts: [() -> Void]) {
            for (i, a) in alts.enumerated() {
                if i < alts.count - 1 { let sp = bc.emitSplitNextFirst(); a(); bc.patchJump(sp) } else { a() }
            }
        }
        func isLeaf(_ k: Int) -> Bool { term[k] && kids[k].isEmpty }
        /// The alternatives below node `n`: children that continue, then children that end (one class), then the end.
        func childAlts(_ n: Int) -> [() -> Void] {
            var alts = [() -> Void]()
            for (c, k) in kids[n] where !isLeaf(k) { alts.append { step(c); emitNode(k) } }
            let leaves = kids[n].filter { isLeaf($0.1) }.map { $0.0 }
            if leaves.count == 1 { alts.append { step(leaves[0]); gotoEnd() } }
            else if !leaves.isEmpty { alts.append { charSet(leaves.map { CharRange($0) }); gotoEnd() } }
            return alts
        }
        func emitNode(_ n: Int) {
            if let off = emitted[canon[n]] {
                bc.emitOp(.goto_)
                bc.emitI32(Int32(off - bc.count - 4))
                return
            }
            emitted[canon[n]] = bc.count
            var alts = childAlts(n)
            if term[n] { alts.append { gotoEnd() } }
            alternatives(alts)
        }
        var rootAlts = childAlts(0)
        if !s.ranges.isEmpty { rootAlts.append { charSet(s.ranges); gotoEnd() } }
        if term[0] { rootAlts.append { gotoEnd() } }
        alternatives(rootAlts)
        for g in toEnd { bc.patchJump(g) }
    }
}
