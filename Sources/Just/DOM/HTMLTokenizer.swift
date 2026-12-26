#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif
// HTMLTokenizer.swift: the HTML Standard §13.2.5 tokenizer (DOM-01), pull driven, zero per-token allocation.
//
// Input is a UTF-8 (or UTF-16, transcoded once) buffer the caller keeps alive. `next()` produces one token into
// `token`; nothing is a Swift String or Array:
//   * tag / attribute / doctype names are lowercased bytes handed to the `JustHTMLAtomSink` hook, which returns
//     the engine atom (interning is the sink's business; names that are already lowercase ASCII are passed as a
//     slice of the input, so the common path copies nothing);
//   * text, comment data, attribute values and doctype ids are `JustHTMLSlice`s: a slice of the input when the
//     source bytes are the value, or of the per-token arena when an entity, NUL or CR replacement changed them.
//     Resolve with `bytes(_:)`; valid until the next `next()` call. All text is UTF-8.
// Behaviour is the JeffJS tokenizer's (same algorithms, same pull-driven contentState protocol: the tree builder
// may change `contentState` / `allowCDATA` between tokens), minus its quirks (script-data double-escape markers
// keep the source's case).

/// Engine hook: intern `bytes[0..<count]` (already ASCII-lowercased, NUL mapped to U+FFFD) and return its atom.
nonisolated protocol JustHTMLAtomSink {
    mutating func atom(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt32
}

nonisolated enum JustHTMLTokenKind: UInt8 { case eof, doctype, startTag, endTag, text, comment }

nonisolated enum JustHTMLContentState: UInt8 {
    case data
    case rcdata      // <title>, <textarea>: entities decoded, tags not
    case rawtext     // <style>, <xmp>, <iframe>, <noembed>, <noframes>, <noscript>
    case scriptData  // <script>: the <!-- ... --> escape ladder
    case plaintext   // <plaintext>: everything to EOF is text
}

/// A byte range, in the input buffer or in the per-token arena.
nonisolated struct JustHTMLSlice {
    var start: Int = 0
    var len: Int = 0
    var inArena: Bool = false
}

nonisolated struct JustHTMLAttr {
    var nameAtom: UInt32
    var value: JustHTMLSlice
}

/// The reused token record. Which fields are meaningful depends on `kind`.
nonisolated struct JustHTMLToken {
    var kind: JustHTMLTokenKind = .eof
    var nameAtom: UInt32 = 0          // startTag, endTag, doctype (when hasName)
    var selfClosing = false           // startTag
    var forceQuirks = false           // doctype
    var hasName = false               // doctype
    var hasPublicID = false           // doctype
    var hasSystemID = false           // doctype
    var data = JustHTMLSlice()        // text, comment
    var publicID = JustHTMLSlice()
    var systemID = JustHTMLSlice()
    var attrCount = 0                 // startTag
}

/// Growable raw byte buffer (manual memory, no ARC).
nonisolated struct JustHTMLByteBuf {
    var p: UnsafeMutablePointer<UInt8>
    var count = 0
    var cap: Int

    init(capacity: Int) {
        cap = capacity
        p = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
    }
    func free() { p.deallocate() }

    @inline(__always) mutating func ensure(_ extra: Int) {
        if count + extra > cap { grow(extra) }
    }
    @inline(never) mutating func grow(_ extra: Int) {
        var nc = cap * 2
        while nc < count + extra { nc *= 2 }
        let np = UnsafeMutablePointer<UInt8>.allocate(capacity: nc)
        np.update(from: p, count: count)
        p.deallocate()
        p = np
        cap = nc
    }
    @inline(__always) mutating func append(_ b: UInt8) {
        ensure(1)
        p[count] = b
        count += 1
    }
    @inline(__always) mutating func append(_ src: UnsafePointer<UInt8>, _ n: Int) {
        if n <= 0 { return }
        ensure(n)
        (p + count).update(from: src, count: n)
        count += n
    }
}

nonisolated struct JustHTMLTokenizer<Sink: JustHTMLAtomSink>: ~Copyable {

    var sink: Sink
    /// Settable by the tree builder between tokens.
    var contentState: JustHTMLContentState = .data
    /// True while the adjusted current node is foreign (SVG/MathML): only there is `<![CDATA[` a CDATA section.
    var allowCDATA = false
    /// The token produced by the last `next()`.
    private(set) var token = JustHTMLToken()

    private var inp: UnsafePointer<UInt8>
    private var n: Int
    private let owned: UnsafeMutablePointer<UInt8>?
    private var pos = 0

    private var arena = JustHTMLByteBuf(capacity: 512)
    private var nameBuf = JustHTMLByteBuf(capacity: 64)
    private var lastTag = JustHTMLByteBuf(capacity: 32)     // "appropriate end tag" name, lowercased
    private var attrs: UnsafeMutablePointer<JustHTMLAttr>
    private var attrCap = 16
    private var scratch: UnsafeMutablePointer<UInt8>        // 8 bytes: one encoded scalar
    private var pendingRawEnd = false
    private var lastIdentifierAbrupt = false

    // MARK: - Init

    /// `utf8` must stay alive and unchanged for the tokenizer's lifetime unless it needed CR/LF normalisation
    /// (then the tokenizer works on a private copy). A leading BOM is skipped when `skipBOM` (network bytes); string
    /// input (innerHTML, DOMParser) keeps it as a U+FEFF character, as WebKit does.
    init(utf8: UnsafeBufferPointer<UInt8>, sink: Sink, skipBOM: Bool = true) {
        let (p, count, own) = Self.prepare(utf8.baseAddress, utf8.count, skipBOM: skipBOM)
        self.inp = p; self.n = count; self.owned = own
        self.sink = sink
        attrs = UnsafeMutablePointer<JustHTMLAttr>.allocate(capacity: 16)
        scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 8)
    }

    /// UTF-16 input, transcoded once into a private UTF-8 buffer (lone surrogates become U+FFFD).
    init(utf16: UnsafeBufferPointer<UInt16>, sink: Sink, skipBOM: Bool = true) {
        let cap = max(utf16.count * 3, 1)
        let tmp = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        var o = 0
        var i = 0
        let cnt = utf16.count
        while i < cnt {
            var c = UInt32(utf16[i]); i += 1
            if c >= 0xD800 && c <= 0xDBFF {
                if i < cnt, utf16[i] >= 0xDC00, utf16[i] <= 0xDFFF {
                    c = 0x10000 + ((c - 0xD800) << 10) + (UInt32(utf16[i]) - 0xDC00); i += 1
                } else { c = 0xFFFD }
            } else if c >= 0xDC00 && c <= 0xDFFF { c = 0xFFFD }
            o += Self.encode(c, tmp + o)
        }
        let (p, count, own) = Self.prepare(UnsafePointer(tmp), o, skipBOM: skipBOM)
        if own != nil { tmp.deallocate(); self.owned = own } else { self.owned = tmp }
        self.inp = p; self.n = count
        self.sink = sink
        attrs = UnsafeMutablePointer<JustHTMLAttr>.allocate(capacity: 16)
        scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 8)
        // When no normalisation copy was made, `p` points into `tmp` (owned above); BOM skipping only advances it.
    }

    /// Streaming input (DOM/HTMLStreamParser.swift): no buffer yet; the stream parser points the tokenizer at its own
    /// (already BOM-stripped, CR/LF-normalised) bytes with `streamSetInput` before every `next()`.
    init(streamingSink sink: Sink) {
        self.inp = UnsafePointer(bitPattern: 1)!
        self.n = 0
        self.owned = nil
        self.sink = sink
        attrs = UnsafeMutablePointer<JustHTMLAttr>.allocate(capacity: 16)
        scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 8)
    }

    deinit {
        owned?.deallocate()
        arena.free(); nameBuf.free(); lastTag.free()
        attrs.deallocate(); scratch.deallocate()
    }

    /// BOM skip + CR/LF normalisation (§13.2.3.5). Returns the working pointer, count and an owned copy if made.
    private static func prepare(_ src: UnsafePointer<UInt8>?, _ count: Int, skipBOM: Bool)
        -> (UnsafePointer<UInt8>, Int, UnsafeMutablePointer<UInt8>?) {
        guard let src, count > 0 else {
            let z = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            return (UnsafePointer(z), 0, z)
        }
        var p = src
        var c = count
        if skipBOM, c >= 3, p[0] == 0xEF, p[1] == 0xBB, p[2] == 0xBF { p += 3; c -= 3 }
        if memchr(p, 0x0D, c) == nil { return (p, c, nil) }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: max(c, 1))
        var o = 0
        var i = 0
        while i < c {
            let b = p[i]
            if b == 0x0D {
                out[o] = 0x0A; o += 1
                if i + 1 < c, p[i + 1] == 0x0A { i += 1 }
            } else { out[o] = b; o += 1 }
            i += 1
        }
        return (UnsafePointer(out), o, out)
    }

    // MARK: - Public API

    /// Resolve a slice to bytes (valid until the next `next()`).
    @inline(__always) func bytes(_ s: JustHTMLSlice) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: (s.inArena ? UnsafePointer(arena.p) : inp) + s.start, count: s.len)
    }

    @inline(__always) func attr(_ i: Int) -> JustHTMLAttr { attrs[i] }

    /// The next token, or `.eof`. A single call never produces a token *after* a start tag, so the caller's
    /// `contentState` change always lands before the next byte is read.
    mutating func next() -> JustHTMLTokenKind {
        arena.count = 0
        token.attrCount = 0
        while true {
            if pendingRawEnd {
                pendingRawEnd = false
                if endTagFromRawText() { return .endTag }
                continue
            }
            if pos >= n { token.kind = .eof; return .eof }
            let k: JustHTMLTokenKind
            switch contentState {
            case .data: k = dataStep()
            case .rcdata: k = rawLikeStep(decode: true)
            case .rawtext: k = rawLikeStep(decode: false)
            case .scriptData: k = scriptStep()
            case .plaintext: k = plaintextStep()
            }
            if k != .eof { return k }
        }
    }

    // MARK: - Streaming (DOM/HTMLStreamParser.swift)

    /// What a token's attempt may change and a rollback restores (`lastTag` changes only with a returned start tag).
    struct StreamMark {
        var pos: Int
        var contentState: JustHTMLContentState
        var pendingRawEnd: Bool
    }

    /// The read position in the current input.
    var streamPos: Int { pos }
    /// The appropriate end tag's length (the `</name` a raw-text token waits for).
    var streamLastTagCount: Int { lastTag.count }
    func streamMark() -> StreamMark { StreamMark(pos: pos, contentState: contentState, pendingRawEnd: pendingRawEnd) }
    mutating func streamRestore(_ m: StreamMark) {
        pos = m.pos; contentState = m.contentState; pendingRawEnd = m.pendingRawEnd
    }
    /// Points the tokenizer at `count` bytes (the buffer may have moved or grown since the last call; `pos` keeps its
    /// offset). Call between tokens only.
    mutating func streamSetInput(_ p: UnsafePointer<UInt8>, count: Int) { inp = p; n = count }
    /// Moves the read position by `delta` (the stream parser dropped consumed input before `pos`).
    mutating func streamShift(_ delta: Int) { pos -= delta }

    // MARK: - Slice builder (input slice unless a replacement forces the arena)

    private struct SB {
        var start: Int
        var seg: Int
        var buffered = false
        var bufStart = 0
        init(_ p: Int) { start = p; seg = p }
    }

    /// Replace input[i..<j] with `r[0..<rn]`.
    @inline(__always)
    private mutating func sbReplace(_ sb: inout SB, _ i: Int, _ j: Int, _ r: UnsafePointer<UInt8>, _ rn: Int) {
        if !sb.buffered { sb.buffered = true; sb.bufStart = arena.count }
        arena.append(inp + sb.seg, i - sb.seg)
        arena.append(r, rn)
        sb.seg = j
    }

    @inline(__always)
    private mutating func sbReplaceNUL(_ sb: inout SB, _ i: Int) {
        if !sb.buffered { sb.buffered = true; sb.bufStart = arena.count }
        arena.append(inp + sb.seg, i - sb.seg)
        arena.append(0xEF); arena.append(0xBF); arena.append(0xBD)
        sb.seg = i + 1
    }

    @inline(__always)
    private mutating func sbFinish(_ sb: inout SB, _ end: Int) -> JustHTMLSlice {
        if sb.buffered {
            arena.append(inp + sb.seg, end - sb.seg)
            return JustHTMLSlice(start: sb.bufStart, len: arena.count - sb.bufStart, inArena: true)
        }
        return JustHTMLSlice(start: sb.start, len: end - sb.start, inArena: false)
    }

    @inline(__always)
    private mutating func emitText(_ s: JustHTMLSlice) -> JustHTMLTokenKind {
        token.kind = .text; token.data = s
        return .text
    }

    // MARK: - Data / PLAINTEXT / RCDATA / RAWTEXT

    private mutating func dataStep() -> JustHTMLTokenKind {
        if inp[pos] == 0x3C {
            pos += 1
            return tagOpen()
        }
        var sb = SB(pos)
        while pos < n {
            let b = inp[pos]
            if b == 0x3C { break }
            if b == 0x26 {
                if let r = charRef(pos, inAttribute: false) {
                    sbReplace(&sb, pos, r.end, r.ptr, r.len)
                    pos = r.end
                } else { pos += 1 }
                continue
            }
            pos += 1
        }
        return emitText(sbFinish(&sb, pos))
    }

    private mutating func plaintextStep() -> JustHTMLTokenKind {
        var sb = SB(pos)
        while pos < n {
            if inp[pos] == 0 { sbReplaceNUL(&sb, pos) }
            pos += 1
        }
        return emitText(sbFinish(&sb, pos))
    }

    private mutating func rawLikeStep(decode: Bool) -> JustHTMLTokenKind {
        var sb = SB(pos)
        while pos < n {
            let b = inp[pos]
            if b == 0x3C {
                if let consumed = matchAppropriateEndTag() {
                    let s = sbFinish(&sb, pos)
                    pos = consumed
                    contentState = .data
                    if s.len > 0 {
                        pendingRawEnd = true
                        return emitText(s)
                    }
                    return endTagFromRawText() ? .endTag : .eof
                }
                pos += 1
                continue
            }
            if b == 0x26, decode {
                if let r = charRef(pos, inAttribute: false) {
                    sbReplace(&sb, pos, r.end, r.ptr, r.len)
                    pos = r.end
                } else { pos += 1 }
                continue
            }
            if b == 0 { sbReplaceNUL(&sb, pos) }
            pos += 1
        }
        let s = sbFinish(&sb, pos)
        return s.len > 0 ? emitText(s) : .eof
    }

    /// If `pos` is at `</name` (name = the last start tag) followed by a tag-name terminator, the index past it.
    private func matchAppropriateEndTag() -> Int? {
        let ln = lastTag.count
        guard ln > 0, pos + 2 + ln <= n, inp[pos + 1] == 0x2F else { return nil }
        var i = 0
        while i < ln {
            if lower(inp[pos + 2 + i]) != lastTag.p[i] { return nil }
            i += 1
        }
        let after = pos + 2 + ln
        guard after < n else { return nil }
        let c = inp[after]
        guard isWS(c) || c == 0x2F || c == 0x3E else { return nil }
        return after
    }

    /// `pos` sits just after `</name`; parse (and discard) attributes, emit the end tag. False at EOF in tag.
    private mutating func endTagFromRawText() -> Bool {
        var sc = false
        guard parseAttributes(record: false, selfClosing: &sc) else { return false }
        token.kind = .endTag
        token.nameAtom = sink.atom(lastTag.p, lastTag.count)
        return true
    }

    // MARK: - Script data

    private enum ScriptMode { case normal, escaped, escapedDash, escapedDashDash, doubleEscaped, doubleEscapedDash, doubleEscapedDashDash }

    private mutating func scriptStep() -> JustHTMLTokenKind {
        var sb = SB(pos)
        var mode = ScriptMode.normal
        while pos < n {
            let b = inp[pos]
            if b == 0 {
                sbReplaceNUL(&sb, pos)
                pos += 1
                if mode == .escapedDash || mode == .escapedDashDash { mode = .escaped }
                if mode == .doubleEscapedDash || mode == .doubleEscapedDashDash { mode = .doubleEscaped }
                continue
            }
            if b == 0x3C {
                switch mode {
                case .normal, .escaped, .escapedDash, .escapedDashDash:
                    if let consumed = matchAppropriateEndTag() {
                        let s = sbFinish(&sb, pos)
                        pos = consumed
                        contentState = .data
                        if s.len > 0 {
                            pendingRawEnd = true
                            return emitText(s)
                        }
                        return endTagFromRawText() ? .endTag : .eof
                    }
                    if mode == .normal, pos + 3 < n, inp[pos + 1] == 0x21, inp[pos + 2] == 0x2D, inp[pos + 3] == 0x2D {
                        pos += 4
                        mode = .escapedDashDash
                        continue
                    }
                    if mode != .normal, matchesTagWord(script: false) {
                        pos += 7
                        mode = .doubleEscaped
                        continue
                    }
                    pos += 1
                    if mode == .escapedDash || mode == .escapedDashDash { mode = .escaped }
                    continue
                case .doubleEscaped, .doubleEscapedDash, .doubleEscapedDashDash:
                    if matchesTagWord(script: true) {
                        pos += 8
                        mode = .escaped
                        continue
                    }
                    pos += 1
                    mode = .doubleEscaped
                    continue
                }
            }
            if b == 0x2D {
                pos += 1
                switch mode {
                case .normal: break
                case .escaped: mode = .escapedDash
                case .escapedDash, .escapedDashDash: mode = .escapedDashDash
                case .doubleEscaped: mode = .doubleEscapedDash
                case .doubleEscapedDash, .doubleEscapedDashDash: mode = .doubleEscapedDashDash
                }
                continue
            }
            pos += 1
            if b == 0x3E {
                if mode == .escapedDashDash || mode == .doubleEscapedDashDash { mode = .normal }
                continue
            }
            switch mode {
            case .escapedDash, .escapedDashDash: mode = .escaped
            case .doubleEscapedDash, .doubleEscapedDashDash: mode = .doubleEscaped
            default: break
            }
        }
        let s = sbFinish(&sb, pos)
        return s.len > 0 ? emitText(s) : .eof
    }

    /// `<script` (or `</script` when `closing`) at `pos`, followed by a tag-name terminator.
    private func matchesTagWord(script closing: Bool) -> Bool {
        let w = closing ? 8 : 7
        guard pos + w <= n else { return false }
        var i = 0
        if closing {
            if inp[pos] != 0x3C || inp[pos + 1] != 0x2F { return false }
            i = 2
        } else {
            if inp[pos] != 0x3C { return false }
            i = 1
        }
        // "script"
        let s: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0x73, 0x63, 0x72, 0x69, 0x70, 0x74)
        if lower(inp[pos + i]) != s.0 || lower(inp[pos + i + 1]) != s.1 || lower(inp[pos + i + 2]) != s.2
            || lower(inp[pos + i + 3]) != s.3 || lower(inp[pos + i + 4]) != s.4 || lower(inp[pos + i + 5]) != s.5 {
            return false
        }
        guard pos + w < n else { return true }
        let c = inp[pos + w]
        return isWS(c) || c == 0x2F || c == 0x3E
    }

    // MARK: - Tag open

    private mutating func tagOpen() -> JustHTMLTokenKind {
        // `pos` is just past '<'.
        guard pos < n else { return emitText(JustHTMLSlice(start: pos - 1, len: 1)) }
        let b = inp[pos]
        if b == 0x21 { return markupDeclarationOpen() }
        if b == 0x2F {
            pos += 1
            guard pos < n else { return emitText(JustHTMLSlice(start: pos - 2, len: 2)) }
            let c = inp[pos]
            if isAlpha(c) { return parseTag(isEnd: true) }
            if c == 0x3E { pos += 1; return .eof }      // missing-end-tag-name: `</>` dropped
            return bogusComment()
        }
        if isAlpha(b) { return parseTag(isEnd: false) }
        if b == 0x3F { return bogusComment() }
        return emitText(JustHTMLSlice(start: pos - 1, len: 1))   // invalid-first-character-of-tag-name
    }

    private func matchAhead(_ at: Int, _ lit: StaticString, ci: Bool) -> Bool {
        let l = lit.utf8CodeUnitCount
        guard at + l <= n else { return false }
        let q = lit.utf8Start
        var i = 0
        while i < l {
            let c = ci ? lower(inp[at + i]) : inp[at + i]
            if c != q[i] { return false }
            i += 1
        }
        return true
    }

    private mutating func markupDeclarationOpen() -> JustHTMLTokenKind {
        // `pos` at '!'
        if matchAhead(pos + 1, "--", ci: false) {
            pos += 3
            return commentState()
        }
        if matchAhead(pos + 1, "doctype", ci: true) {
            pos += 8
            return doctypeState()
        }
        if matchAhead(pos + 1, "[CDATA[", ci: false) {
            if allowCDATA {
                pos += 8
                return cdataSection()
            }
            pos += 1
            return bogusComment()
        }
        pos += 1
        return bogusComment()
    }

    private mutating func bogusComment() -> JustHTMLTokenKind {
        var sb = SB(pos)
        while pos < n, inp[pos] != 0x3E {
            if inp[pos] == 0 { sbReplaceNUL(&sb, pos) }
            pos += 1
        }
        let s = sbFinish(&sb, pos)
        if pos < n { pos += 1 }
        token.kind = .comment; token.data = s
        return .comment
    }

    private mutating func commentState() -> JustHTMLTokenKind {
        func done(_ s: JustHTMLSlice) -> JustHTMLTokenKind { token.kind = .comment; token.data = s; return .comment }
        let empty = JustHTMLSlice(start: pos, len: 0)
        if pos < n, inp[pos] == 0x3E { pos += 1; return done(empty) }
        if pos + 1 < n, inp[pos] == 0x2D, inp[pos + 1] == 0x3E { pos += 2; return done(empty) }

        var sb = SB(pos)
        while pos < n {
            let b = inp[pos]
            if b == 0x2D {
                var dashes = 0
                var scan = pos
                while scan < n, inp[scan] == 0x2D { dashes += 1; scan += 1 }
                if dashes >= 2, scan < n, inp[scan] == 0x3E {
                    let s = sbFinish(&sb, scan - 2)
                    pos = scan + 1
                    return done(s)
                }
                if dashes >= 2, scan + 1 < n, inp[scan] == 0x21, inp[scan + 1] == 0x3E {
                    let s = sbFinish(&sb, scan - 2)
                    pos = scan + 2
                    return done(s)
                }
                if scan == n {
                    let s = sbFinish(&sb, scan - min(dashes, 2))
                    pos = n
                    return done(s)
                }
                if dashes >= 2, scan + 1 == n, inp[scan] == 0x21 {
                    let s = sbFinish(&sb, scan - 2)
                    pos = n
                    return done(s)
                }
                pos = scan
                continue
            }
            if b == 0 { sbReplaceNUL(&sb, pos) }
            pos += 1
        }
        return done(sbFinish(&sb, pos))
    }

    private mutating func cdataSection() -> JustHTMLTokenKind {
        let start = pos
        while pos < n {
            if inp[pos] == 0x5D, pos + 2 < n, inp[pos + 1] == 0x5D, inp[pos + 2] == 0x3E {
                let len = pos - start
                pos += 3
                return len > 0 ? emitText(JustHTMLSlice(start: start, len: len)) : .eof
            }
            pos += 1
        }
        let len = pos - start
        return len > 0 ? emitText(JustHTMLSlice(start: start, len: len)) : .eof
    }

    // MARK: - DOCTYPE

    private mutating func doctypeState() -> JustHTMLTokenKind {
        token.kind = .doctype
        token.hasName = false; token.hasPublicID = false; token.hasSystemID = false
        token.forceQuirks = false
        token.nameAtom = 0
        token.publicID = JustHTMLSlice(); token.systemID = JustHTMLSlice()
        skipWS()
        guard pos < n else { token.forceQuirks = true; return .doctype }
        if inp[pos] == 0x3E { pos += 1; token.forceQuirks = true; return .doctype }

        nameBuf.count = 0
        while pos < n {
            let b = inp[pos]
            if isWS(b) || b == 0x3E { break }
            if b == 0 { nameBuf.append(0xEF); nameBuf.append(0xBF); nameBuf.append(0xBD) } else { nameBuf.append(lower(b)) }
            pos += 1
        }
        token.hasName = true
        token.nameAtom = sink.atom(nameBuf.p, nameBuf.count)

        skipWS()
        if pos < n, inp[pos] == 0x3E { pos += 1; return .doctype }
        guard pos < n else { token.forceQuirks = true; return .doctype }

        if matchAhead(pos, "public", ci: true) {
            pos += 6
            skipWS()
            if let id = doctypeIdentifier() {
                token.publicID = id; token.hasPublicID = true
                if finishAbruptIdentifier() { return .doctype }
            } else { token.forceQuirks = true; skipToGT(); return .doctype }
            skipWS()
            if pos < n, inp[pos] == 0x3E { pos += 1; return .doctype }
            if let id = doctypeIdentifier() {
                token.systemID = id; token.hasSystemID = true
                if finishAbruptIdentifier() { return .doctype }
            } else { token.forceQuirks = true; skipToGT(); return .doctype }
        } else if matchAhead(pos, "system", ci: true) {
            pos += 6
            skipWS()
            if let id = doctypeIdentifier() {
                token.systemID = id; token.hasSystemID = true
                if finishAbruptIdentifier() { return .doctype }
            } else { token.forceQuirks = true; skipToGT(); return .doctype }
        } else {
            token.forceQuirks = true
            skipToGT()
            return .doctype
        }
        skipWS()
        if pos >= n { token.forceQuirks = true }
        skipToGT()
        return .doctype
    }

    private mutating func finishAbruptIdentifier() -> Bool {
        if pos >= n { token.forceQuirks = true; return true }
        if lastIdentifierAbrupt { pos += 1; token.forceQuirks = true; return true }
        return false
    }

    private mutating func doctypeIdentifier() -> JustHTMLSlice? {
        guard pos < n else { return nil }
        let quote = inp[pos]
        guard quote == 0x22 || quote == 0x27 else { return nil }
        pos += 1
        var sb = SB(pos)
        lastIdentifierAbrupt = false
        while pos < n, inp[pos] != quote {
            if inp[pos] == 0x3E { lastIdentifierAbrupt = true; break }
            if inp[pos] == 0 { sbReplaceNUL(&sb, pos) }
            pos += 1
        }
        let s = sbFinish(&sb, pos)
        if pos < n, inp[pos] == quote { pos += 1 }
        return s
    }

    private mutating func skipToGT() {
        while pos < n, inp[pos] != 0x3E { pos += 1 }
        if pos < n { pos += 1 }
    }

    // MARK: - Tags

    private mutating func parseTag(isEnd: Bool) -> JustHTMLTokenKind {
        let start = pos
        var needsLower = false
        while pos < n {
            let b = inp[pos]
            if isWS(b) || b == 0x2F || b == 0x3E { break }
            if (b >= 0x41 && b <= 0x5A) || b == 0 { needsLower = true }
            pos += 1
        }
        let nameLen = pos - start
        if needsLower {
            nameBuf.count = 0
            justHTMLLowerInto(&nameBuf, inp, start, pos)
        }
        let namePtr: UnsafePointer<UInt8> = needsLower ? UnsafePointer(nameBuf.p) : inp + start
        let len = needsLower ? nameBuf.count : nameLen
        let atom = sink.atom(namePtr, len)     // interned before the attributes: atoms in source order
        var sc = false
        guard parseAttributes(record: !isEnd, selfClosing: &sc) else { return .eof }
        if isEnd {
            token.kind = .endTag; token.nameAtom = atom
            return .endTag
        }
        lastTag.count = 0
        lastTag.append(namePtr, len)
        token.kind = .startTag
        token.nameAtom = atom
        token.selfClosing = sc
        return .startTag
    }

    @inline(__always)
    private mutating func pushAttr(_ a: JustHTMLAttr) {
        if token.attrCount == attrCap {
            let np = UnsafeMutablePointer<JustHTMLAttr>.allocate(capacity: attrCap * 2)
            np.moveInitialize(from: attrs, count: attrCap)
            attrs.deallocate()
            attrs = np
            attrCap *= 2
        }
        attrs[token.attrCount] = a
        token.attrCount += 1
    }

    /// Parses attributes up to and including the closing `>`. False when the input ends first (tag dropped).
    private mutating func parseAttributes(record: Bool, selfClosing: inout Bool) -> Bool {
        var attrNameBuf = JustHTMLByteBuf(capacity: 32)
        defer { attrNameBuf.free() }
        while pos < n {
            skipWS()
            guard pos < n else { return false }
            let b = inp[pos]
            if b == 0x3E { pos += 1; return true }
            if b == 0x2F {
                pos += 1
                skipWS()
                if pos < n, inp[pos] == 0x3E { selfClosing = true; pos += 1; return true }
                continue
            }
            let nameStart = pos
            var needsLower = false
            if b == 0x3D { pos += 1 }
            while pos < n {
                let c = inp[pos]
                if isWS(c) || c == 0x3D || c == 0x3E || c == 0x2F { break }
                if (c >= 0x41 && c <= 0x5A) || c == 0 { needsLower = true }
                pos += 1
            }
            let nameEnd = pos
            if nameEnd == nameStart { pos += 1; continue }

            skipWS()
            var value = JustHTMLSlice(start: pos, len: 0)
            if pos < n, inp[pos] == 0x3D {
                pos += 1
                skipWS()
                value = parseAttributeValue()
            }
            if !record { continue }

            let atom: UInt32
            if needsLower {
                attrNameBuf.count = 0
                justHTMLLowerInto(&attrNameBuf, inp, nameStart, nameEnd)
                atom = sink.atom(attrNameBuf.p, attrNameBuf.count)
            } else {
                atom = sink.atom(inp + nameStart, nameEnd - nameStart)
            }
            // duplicate-attribute: the first one wins.
            var dup = false
            var i = 0
            while i < token.attrCount {
                if attrs[i].nameAtom == atom { dup = true; break }
                i += 1
            }
            if !dup { pushAttr(JustHTMLAttr(nameAtom: atom, value: value)) }
        }
        return false
    }

    private mutating func parseAttributeValue() -> JustHTMLSlice {
        guard pos < n else { return JustHTMLSlice(start: pos, len: 0) }
        let b = inp[pos]
        if b == 0x22 || b == 0x27 {
            let quote = b
            pos += 1
            var sb = SB(pos)
            while pos < n {
                let c = inp[pos]
                if c == quote { break }
                if c == 0x26 {
                    if let r = charRef(pos, inAttribute: true) {
                        sbReplace(&sb, pos, r.end, r.ptr, r.len)
                        pos = r.end
                    } else { pos += 1 }
                    continue
                }
                if c == 0 { sbReplaceNUL(&sb, pos) }
                pos += 1
            }
            let s = sbFinish(&sb, pos)
            if pos < n { pos += 1 }
            return s
        }
        // Unquoted: only whitespace and `>` end it; `/` is ordinary.
        var sb = SB(pos)
        while pos < n {
            let c = inp[pos]
            if isWS(c) || c == 0x3E { break }
            if c == 0x26 {
                if let r = charRef(pos, inAttribute: true) {
                    sbReplace(&sb, pos, r.end, r.ptr, r.len)
                    pos = r.end
                } else { pos += 1 }
                continue
            }
            if c == 0 { sbReplaceNUL(&sb, pos) }
            pos += 1
        }
        return sbFinish(&sb, pos)
    }

    // MARK: - Character references (§13.2.5.72-80)

    private struct CharRef {
        var ptr: UnsafePointer<UInt8>
        var len: Int
        var end: Int
    }

    /// Reference starting at `start` (the `&`): the replacement bytes and the index past it, or nil to keep the
    /// source literally (the caller then advances by one).
    private func charRef(_ start: Int, inAttribute: Bool) -> CharRef? {
        var index = start + 1
        guard index < n else { return nil }
        if inp[index] == 0x23 { return numericRef(start) }
        guard isAlnum(inp[index]) else { return nil }

        let nameStart = index
        let limit = min(n, index + JustHTMLEntities.maxNameLength)
        while index < limit, isAlnum(inp[index]) { index += 1 }
        let scan = index
        if scan < n, inp[scan] == 0x3B {
            if let r = JustHTMLEntities.lookup(inp + nameStart, scan + 1 - nameStart) {
                return CharRef(ptr: r.ptr, len: r.len, end: scan + 1)
            }
        }
        // Legacy semicolon-less names; ambiguous ampersand rule inside attributes.
        var length = min(scan - nameStart, JustHTMLEntities.maxLegacyNameLength)
        while length > 0 {
            if let r = JustHTMLEntities.lookup(inp + nameStart, length) {
                let nx = nameStart + length
                if inAttribute, nx < n, inp[nx] == 0x3D || isAlnum(inp[nx]) { return nil }
                return CharRef(ptr: r.ptr, len: r.len, end: nx)
            }
            length -= 1
        }
        return nil
    }

    private func numericRef(_ start: Int) -> CharRef? {
        var scan = start + 2
        var value: UInt32 = 0
        var digits = 0
        var overflow = false
        if scan < n, inp[scan] == 0x78 || inp[scan] == 0x58 {
            scan += 1
            while scan < n, let d = hexDigit(inp[scan]) {
                if value <= 0x10FFFF { value = value &* 16 &+ UInt32(d) } else { overflow = true }
                digits += 1; scan += 1
            }
        } else {
            while scan < n, inp[scan] >= 0x30, inp[scan] <= 0x39 {
                if value <= 0x10FFFF { value = value &* 10 &+ UInt32(inp[scan] - 0x30) } else { overflow = true }
                digits += 1; scan += 1
            }
        }
        guard digits > 0 else { return nil }
        if scan < n, inp[scan] == 0x3B { scan += 1 }
        var code = overflow ? 0xFFFF_FFFF : value
        if code == 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF) {
            code = 0xFFFD
        } else if code >= 0x80, code <= 0x9F {
            let m = justHTMLC1[Int(code - 0x80)]
            if m != 0 { code = UInt32(m) }
        }
        let l = Self.encode(code, scratch)
        return CharRef(ptr: UnsafePointer(scratch), len: l, end: scan)
    }

    /// UTF-8 encode a valid scalar into `out`; returns the byte count.
    static func encode(_ c: UInt32, _ out: UnsafeMutablePointer<UInt8>) -> Int {
        if c < 0x80 { out[0] = UInt8(c); return 1 }
        if c < 0x800 { out[0] = UInt8(0xC0 | (c >> 6)); out[1] = UInt8(0x80 | (c & 0x3F)); return 2 }
        if c < 0x10000 {
            out[0] = UInt8(0xE0 | (c >> 12)); out[1] = UInt8(0x80 | ((c >> 6) & 0x3F)); out[2] = UInt8(0x80 | (c & 0x3F))
            return 3
        }
        out[0] = UInt8(0xF0 | (c >> 18)); out[1] = UInt8(0x80 | ((c >> 12) & 0x3F))
        out[2] = UInt8(0x80 | ((c >> 6) & 0x3F)); out[3] = UInt8(0x80 | (c & 0x3F))
        return 4
    }

    // MARK: - Byte helpers

    @inline(__always) private func isWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x0A || b == 0x09 || b == 0x0C || b == 0x0D
    }
    @inline(__always) private func lower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? b | 0x20 : b }
    @inline(__always) private func isAlpha(_ b: UInt8) -> Bool { (b | 0x20) >= 0x61 && (b | 0x20) <= 0x7A }
    @inline(__always) private func isAlnum(_ b: UInt8) -> Bool { isAlpha(b) || (b >= 0x30 && b <= 0x39) }
    @inline(__always) private func hexDigit(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x61...0x66: return b - 0x61 + 10
        case 0x41...0x46: return b - 0x41 + 10
        default: return nil
        }
    }
    @inline(__always) private mutating func skipWS() {
        while pos < n, isWS(inp[pos]) { pos += 1 }
    }
}

/// Windows-1252 replacements for C1 controls (§13.2.5.80); 0 = unassigned, stays the control.
nonisolated private let justHTMLC1: [UInt16] = [
    0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
    0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178,
]


/// Lowercased copy of src[a..<b] (NUL -> U+FFFD) appended to `buf`.
nonisolated private func justHTMLLowerInto(_ buf: inout JustHTMLByteBuf, _ src: UnsafePointer<UInt8>, _ a: Int, _ b: Int) {
    var i = a
    while i < b {
        let c = src[i]
        if c == 0 { buf.append(0xEF); buf.append(0xBF); buf.append(0xBD) }
        else { buf.append((c >= 0x41 && c <= 0x5A) ? c | 0x20 : c) }
        i += 1
    }
}
