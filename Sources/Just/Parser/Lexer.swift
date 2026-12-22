// Lexer.swift — PARSE-01: Just's scanner (docs/JUST_PARSER.md §4). Core state, `next()`, speculation, rescans,
// error texts. Trivia: LexerTrivia.swift; identifiers / keywords / private names: LexerIdent.swift; punctuators:
// LexerPunct.swift; literals (PARSE-02): LexLiterals.swift (numbers), LexStrings.swift (strings, templates, regexp).
//
// The logic is JeffJSTokenizer's (`nextToken`, `skipWhitespaceAndComments`, `lexIdentifier`, `keywordToken`) over
// raw UTF-8 bytes: tokens are ints (`JT`), a token is a span + payload (`JustToken`), identifiers are interned from
// the source bytes (`JustParserAtoms`), literal values are spans or UTF-16 units in the arena. No Swift String,
// Array or ARC traffic on the token path; Strings are built only for error messages (cold).
//
// Regex vs division and template continuations are the parser's call (D75): `next()` always lexes `/` as division
// and `}` as a brace; at a primary-expression position the parser calls `rescanAsRegExp()`, and at the `}` closing
// a substitution it calls `rescanTemplateContinuation()`. Tooling without a parser sets `standalone`: then `/` uses
// the `regexAllowed(after:)` heuristic and the lexer tracks `${ … }` nesting itself.
//
// Errors are JavaScriptCore's texts (verified with the system jsc, see Tests/JustTests/LexerTests.swift).

import Foundation

/// Everything `restore` needs to rewind the lexer (speculative parsing: `save()`, `do/catch`, `restore()`).
nonisolated struct JustLexState {
    var pos: Int
    var token: JustToken
    var prevEnd: UInt32
    var arenaCount: Int
    var tmplCount: Int
}

/// Character classes of bytes (`JustLexer.cls`), the token-dispatch codes (`JustLexer.disp`) and the keyword
/// length masks (`JustLexer.kwMask`).
nonisolated enum JLC {
    static let idStart: UInt8 = 1       // A-Z a-z $ _
    static let idPart: UInt8 = 2        // idStart + 0-9
    static let digit: UInt8 = 4         // 0-9
    static let hex: UInt8 = 16          // 0-9 A-F a-f

    // Dispatch codes (dense, one jump table in `next()`).
    static let dInvalid: UInt8 = 0, dSpace: UInt8 = 1, dLF: UInt8 = 2, dTrivia: UInt8 = 3, dPunct1: UInt8 = 4
    static let dLower: UInt8 = 5, dName: UInt8 = 6, dDigit: UInt8 = 7, dQuote: UInt8 = 8, dBacktick: UInt8 = 9
    static let dDot: UInt8 = 10, dSlash: UInt8 = 11, dLBrace: UInt8 = 12, dRBrace: UInt8 = 13, dHash: UInt8 = 14
    static let dBackslash: UInt8 = 15, dNonASCII: UInt8 = 16
    // One code per operator start byte (LexerPunct.swift).
    static let dQuestion: UInt8 = 17, dAssign: UInt8 = 18, dBang: UInt8 = 19, dLess: UInt8 = 20, dGreater: UInt8 = 21
    static let dPlus: UInt8 = 22, dMinus: UInt8 = 23, dStar: UInt8 = 24, dPercent: UInt8 = 25, dCaret: UInt8 = 26
    static let dAmp: UInt8 = 27, dPipe: UInt8 = 28
    /// End of input (`JustLexer.nextCode` only; no byte has it).
    static let dEOF: UInt8 = 29

    /// 256 class bytes, then 256 dispatch codes.
    static let table: UnsafeMutablePointer<UInt8> = {
        let t = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
        t.initialize(repeating: 0, count: 512)
        for c in 0..<256 {
            var b: UInt8 = 0
            let isLetter = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
            if isLetter || c == 0x24 || c == 0x5F { b |= idStart | idPart }
            if c >= 0x30 && c <= 0x39 { b |= digit | idPart | hex }
            if (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66) { b |= hex }
            t[c] = b
            var d = dInvalid
            switch c {
            case 0x20, 0x09: d = dSpace
            case 0x0A: d = dLF
            case 0x0B, 0x0C, 0x0D: d = dTrivia
            case 0x28, 0x29, 0x5B, 0x5D, 0x3B, 0x2C, 0x3A, 0x7E: d = dPunct1
            case 0x61...0x7A: d = dLower
            case 0x41...0x5A, 0x24, 0x5F: d = dName
            case 0x30...0x39: d = dDigit
            case 0x22, 0x27: d = dQuote
            case 0x60: d = dBacktick
            case 0x2E: d = dDot
            case 0x2F: d = dSlash
            case 0x7B: d = dLBrace
            case 0x7D: d = dRBrace
            case 0x23: d = dHash
            case 0x5C: d = dBackslash
            case 0x80...0xFF: d = dNonASCII
            case 0x3F: d = dQuestion
            case 0x3D: d = dAssign
            case 0x21: d = dBang
            case 0x3C: d = dLess
            case 0x3E: d = dGreater
            case 0x2B: d = dPlus
            case 0x2D: d = dMinus
            case 0x2A: d = dStar
            case 0x25: d = dPercent
            case 0x5E: d = dCaret
            case 0x26: d = dAmp
            case 0x7C: d = dPipe
            default: d = dInvalid
            }
            t[256 + c] = d
        }
        return t
    }()

    /// Bit `len` of entry `c - 'a'` is set when a keyword token of length `len` starts with `c`.
    static let kwMask: UnsafeMutablePointer<UInt16> = {
        let m = UnsafeMutablePointer<UInt16>.allocate(capacity: 26)
        m.initialize(repeating: 0, count: 26)
        for t in JT.kNull...JT.kAwait {
            let w = Array(JT.spelling(t).utf8)
            m[Int(w[0] - 0x61)] |= 1 << UInt16(w.count)
        }
        return m
    }()
}

nonisolated final class JustLexer {
    let src: UnsafePointer<UInt8>
    let count: Int
    let atoms: JustParserAtoms
    let arena: JustLitArena
    let options: JustCompileOptions
    let cls: UnsafePointer<UInt8>
    let disp: UnsafePointer<UInt8>
    let kwMask: UnsafePointer<UInt16>

    /// The current token.
    var token = JustToken()
    /// Strict mode, maintained by the parser ("use strict", class bodies, function entry/exit).
    var strict: Bool
    /// Tooling mode (D75): regex heuristic and template brace tracking inside the lexer.
    var standalone = false
    /// Byte offset just past the current token (where the next scan starts).
    var pos = 0
    /// End offset of the token before the current one (node spans end there).
    var prevEnd: UInt32 = 0
    /// No token produced yet (`-->` is an HTML close comment at the start of input): every token ends after 0.
    @inline(__always) var started: Bool { prevEnd != 0 }
    /// Annex B HTML-like comments are recognised (scripts only).
    let htmlComments: Bool

    /// Scratch bytes for decoded identifiers and digit runs with separators.
    var scratch: UnsafeMutablePointer<UInt8>
    var scratchCap = 256
    /// Dispatch code of the byte at `pos` (`syncNext`).
    var nextCode: UInt8 = 0
    /// Front cache of short names: `nameCacheSize` entries of (masked 8-byte word, type << 32 | atom), zeroed
    /// lazily by calloc.
    let nameCache: UnsafeMutablePointer<UInt64>
    /// Standalone template tracking: 1 = a `${`, 0 = a `{`, innermost last.
    var tmplStack: UnsafeMutablePointer<UInt8>
    var tmplCap = 64
    var tmplCount = 0

    init(source: UnsafeBufferPointer<UInt8>, atoms: JustParserAtoms, arena: JustLitArena, options: JustCompileOptions) {
        // A zero-length buffer may have a nil base: point at a static empty byte instead.
        src = source.baseAddress.map { UnsafePointer($0) } ?? UnsafePointer(JLC.table)
        count = source.count
        self.atoms = atoms
        atoms.bindSource(src, count)                          // the identifier cache is keyed by offsets into THIS text
        self.arena = arena
        self.options = options
        strict = options.startsStrict
        htmlComments = options.allowHTMLComments && !options.isModule
        cls = UnsafePointer(JLC.table)
        disp = UnsafePointer(JLC.table + 256)
        kwMask = UnsafePointer(JLC.kwMask)
        scratch = .allocate(capacity: scratchCap)
        tmplStack = .allocate(capacity: tmplCap)
        nameCache = calloc(JustLexer.nameCacheSize * 2, 8)!.assumingMemoryBound(to: UInt64.self)
        syncNext()
    }
    deinit { scratch.deallocate(); tmplStack.deallocate(); free(nameCache) }
    static let nameCacheBits = 14
    static let nameCacheSize = 1 << nameCacheBits

    // MARK: The token loop

    /// Advance `token` to the next token. One dispatch-table jump per character class: trivia loops back,
    /// single-character punctuators are finished inline, everything else goes to its scanner.
    func next() throws(JustParseError) {
        try scanToken()
        syncNext()
    }

    /// The dispatch code of the byte at `pos`, computed when a token ends: the next `next()` jumps on one load
    /// instead of a chain (pos → byte → class), which shortens every mispredicted dispatch.
    @inline(__always) func syncNext() { nextCode = codeAt(pos) }
    @inline(__always) func codeAt(_ p: Int) -> UInt8 { p < count ? disp[Int(src[p])] : JLC.dEOF }

    @inline(__always)
    func scanToken() throws(JustParseError) {
        prevEnd = token.end
        let s = src, n = count
        var p = pos
        var nl: UInt16 = 0
        var code = nextCode
        while true {
            switch code {
            case JLC.dEOF:
                token = JustToken(type: JT.eof, flags: nl, start: UInt32(n), end: UInt32(n))
                pos = n
                return
            case JLC.dSpace:
                p &+= 1; code = codeAt(p)
                continue
            case JLC.dLF:
                p &+= 1; nl = JTF.newlineBefore; code = codeAt(p)
                continue
            case JLC.dTrivia:
                p = try skipTrivia(p, &nl); code = codeAt(p)
                continue
            case JLC.dPunct1:
                token = JustToken(type: Int(s[p]), flags: nl, start: UInt32(p), end: UInt32(p &+ 1))
                pos = p &+ 1
                return
            case JLC.dLower:
                begin(p, nl); try scanASCIIName(p)
            case JLC.dName:
                begin(p, nl); try scanASCIIName(p)
            case JLC.dDigit:
                begin(p, nl); try scanNumber(p)
            case JLC.dQuote:
                begin(p, nl); try scanString(p, quote: s[p])
            case JLC.dBacktick:
                begin(p, nl); try scanTemplate(p + 1)
                if standalone && !token.has(JTF.templateTail) { tmplPush(1) }
            case JLC.dDot:                                          // . ... .5
                begin(p, nl)
                if p + 1 < n && cls[Int(s[p + 1])] & JLC.digit != 0 { try scanNumber(p) }
                else if p + 2 < n && s[p + 1] == 0x2E && s[p + 2] == 0x2E { punct(p, 3, JT.ellipsis) }
                else { punct(p, 1, JT.dot) }
            case JLC.dSlash:                                        // // /* / /=
                if p + 1 < n && (s[p + 1] == 0x2F || s[p + 1] == 0x2A) { p = try skipTrivia(p, &nl); code = codeAt(p); continue }
                let prevType = token.type, prevFlags = token.flags
                begin(p, nl)
                if standalone && JustLexer.slashStartsRegExp(prevType, prevFlags) { try scanRegExp(p) }
                else if p + 1 < n && s[p + 1] == 0x3D { punct(p, 2, JT.divAssign) }
                else { punct(p, 1, JT.slash) }
            case JLC.dLBrace:
                if standalone { tmplPush(0) }
                token = JustToken(type: JT.lbrace, flags: nl, start: UInt32(p), end: UInt32(p &+ 1))
                pos = p &+ 1
                return
            case JLC.dRBrace:
                begin(p, nl)
                if standalone && tmplCount > 0 {
                    tmplCount -= 1
                    if tmplStack[tmplCount] == 1 {
                        try scanTemplate(p + 1)
                        token.flags |= JTF.templateContinuation
                        if !token.has(JTF.templateTail) { tmplPush(1) }
                        return
                    }
                }
                punct(p, 1, JT.rbrace)
            case JLC.dAssign: begin(p, nl); opAssign(p)
            case JLC.dQuestion: begin(p, nl); opQuestion(p)
            case JLC.dBang: begin(p, nl); opBang(p)
            case JLC.dGreater: begin(p, nl); opGreater(p)
            case JLC.dPlus: begin(p, nl); opPlus(p)
            case JLC.dStar: begin(p, nl); opStar(p)
            case JLC.dPercent: begin(p, nl); opPercent(p)
            case JLC.dCaret: begin(p, nl); opCaret(p)
            case JLC.dAmp: begin(p, nl); opAmp(p)
            case JLC.dPipe: begin(p, nl); opPipe(p)
            case JLC.dLess, JLC.dMinus:                             // maybe <!-- / -->
                if htmlComments {
                    let q = try skipTrivia(p, &nl)
                    if q != p { p = q; code = codeAt(p); continue }
                }
                begin(p, nl)
                if s[p] == 0x3C { opLess(p) } else { opMinus(p) }
            case JLC.dHash:
                if p == 0 && n > 1 && s[1] == 0x21 { p = lineCommentEnd(2); code = codeAt(p); continue }   // #! hashbang
                begin(p, nl); try scanPrivateName(p)
            case JLC.dBackslash:
                begin(p, nl); try scanEscapedName(p)
            case JLC.dNonASCII:
                let q = try skipTrivia(p, &nl)
                if q != p { p = q; code = codeAt(p); continue }
                begin(p, nl); try scanUnicodeName(p)
            default:
                throw invalidCharacter(p)
            }
            return
        }
    }

    /// Start a token at `p`.
    @inline(__always) func begin(_ p: Int, _ nl: UInt16) {
        token = JustToken(type: 0, flags: nl, start: UInt32(p), end: UInt32(p))
    }

    /// A one-token result for punctuators.
    @inline(__always) func punct(_ p: Int, _ len: Int, _ t: Int) {
        token.type = t
        token.end = UInt32(p + len)
        pos = p + len
    }

    /// Standalone: does a `/` after a token of type `t` (flags `f`) start a regular expression?
    @inline(__always) static func slashStartsRegExp(_ t: Int, _ f: UInt16) -> Bool {
        if t == JT.template { return f & JTF.templateTail == 0 }
        return regexAllowed(after: t)
    }

    func tmplPush(_ v: UInt8) {
        if tmplCount == tmplCap {
            let nb = UnsafeMutablePointer<UInt8>.allocate(capacity: tmplCap * 2)
            nb.update(from: tmplStack, count: tmplCount)
            tmplStack.deallocate()
            tmplStack = nb; tmplCap *= 2
        }
        tmplStack[tmplCount] = v
        tmplCount += 1
    }

    /// Room for `need` scratch bytes (contents preserved).
    func reserveScratch(_ need: Int) {
        if need <= scratchCap { return }
        var c = scratchCap * 2
        while c < need { c *= 2 }
        let nb = UnsafeMutablePointer<UInt8>.allocate(capacity: c)
        nb.update(from: scratch, count: scratchCap)
        scratch.deallocate()
        scratch = nb; scratchCap = c
    }

    // MARK: Lookahead and speculation

    func save() -> JustLexState {
        JustLexState(pos: pos, token: token, prevEnd: prevEnd, arenaCount: arena.units.count, tmplCount: tmplCount)
    }

    /// Rewind to `s`. Cooked units added since `save` are dropped (`arena.units` is truncated).
    /// Standalone template tracking is exact across one `next()` (peek); deeper speculation in standalone mode
    /// may lose `${` entries popped and re-pushed in between.
    func restore(_ s: JustLexState) {
        pos = s.pos; token = s.token; prevEnd = s.prevEnd
        syncNext()
        arena.units.truncate(to: s.arenaCount)
        tmplCount = s.tmplCount
    }

    /// The token after `token`, without consuming it. Its `lit` (if it is a cooked literal in the arena) is not
    /// valid after the call; type, flags, span, atom and num are.
    func peek() throws(JustParseError) -> JustToken {
        let s = save()
        defer { restore(s) }
        try next()
        return token
    }

    // MARK: Rescans (parser-driven grammar context)

    /// `token` is `/` or `/=` at a primary-expression position: rescan it as a RegularExpressionLiteral.
    func rescanAsRegExp() throws(JustParseError) {
        let nl = token.flags & JTF.newlineBefore
        let p = Int(token.start)
        token = JustToken(type: 0, flags: nl, start: UInt32(p), end: UInt32(p))
        try scanRegExp(p)
        syncNext()
    }

    /// `token` is the `}` that closes a template substitution: rescan from it as a TemplateMiddle / TemplateTail.
    func rescanTemplateContinuation() throws(JustParseError) {
        let nl = token.flags & JTF.newlineBefore
        let p = Int(token.start)
        token = JustToken(type: 0, flags: nl | JTF.templateContinuation, start: UInt32(p), end: UInt32(p))
        try scanTemplate(p + 1)
        syncNext()
    }

    // MARK: Errors and descriptions (cold)

    /// A SyntaxError at `offset`, located (line / column via `JustLineMap`, the options' base position).
    @inline(never)
    func error(_ message: String, at offset: Int) -> JustParseError {
        var e = JustParseError(message, offset: offset)
        var map = JustLineMap(UnsafeBufferPointer(start: src, count: count))
        map.locate(&e, baseLine: options.baseLine, baseColumn: options.baseColumn)
        return e
    }

    /// Source text of `[a, b)` (cold).
    @inline(never)
    func slice(_ a: Int, _ b: Int) -> String {
        let lo = max(0, min(a, count)), hi = max(lo, min(b, count))
        return String(decoding: UnsafeBufferPointer(start: src + lo, count: hi - lo), as: UTF8.self)
    }

    /// The source text of a token.
    func text(_ t: JustToken) -> String { slice(Int(t.start), Int(t.end)) }

    /// JSC's name of a token in "Unexpected …" messages.
    func describe(_ t: JustToken) -> String {
        let ty = t.type
        switch ty {
        case JT.eof: return "end of script"
        case JT.ident: return "identifier '\(text(t))'"
        case JT.number: return t.has(JTF.bigint) ? "token '\(text(t))'" : "number '\(text(t))'"
        case JT.string: return "string literal \(text(t))"
        case JT.template: return "template string"
        case JT.privateName: return "private name \(text(t))"
        case JT.regexp: return "regular expression '\(text(t))'"
        default:
            if JT.isReserved(ty) || ty == JT.kLet || ty == JT.kYield { return "keyword '\(JT.spelling(ty))'" }
            if JT.isKeyword(ty) { return "identifier '\(JT.spelling(ty))'" }
            return "token '\(JT.spelling(ty))'"
        }
    }

    /// "Unexpected <token>" with JSC's special cases: escaped keywords, `enum`, strict-mode reserved words.
    @inline(never)
    func unexpected(_ t: JustToken) -> JustParseError {
        let ty = t.type
        let off = Int(t.start)
        if ty == JT.ident && t.escaped && t.aux != 0 {
            let k = Int(t.aux)
            if JT.isReserved(k) || k == JT.kLet || k == JT.kYield || k == JT.kAwait || (strict && JT.isStrictReserved(k)) {
                return error("Unexpected escaped characters in keyword token: '\(text(t))'", at: off)
            }
        }
        if ty == JT.kEnum { return error("Unexpected use of reserved word 'enum'", at: off) }
        if strict && JT.isStrictReserved(ty) && ty != JT.kLet && ty != JT.kYield {
            return error("Unexpected use of reserved word '\(JT.spelling(ty))' in strict mode", at: off)
        }
        return error("Unexpected " + describe(t), at: off)
    }

    /// The error for a template part with `JTF.invalidEscape` used untagged (cooked value required).
    @inline(never)
    func templateEscapeError(_ t: JustToken) -> JustParseError {
        let e = Int(t.aux)
        let c: UInt8 = e + 1 < count ? src[e + 1] : 0
        let m: String
        if c == 0x78 { m = "\\x can only be followed by a hex character sequence" }
        else if c == 0x75 { m = "\\u can only be followed by a Unicode character sequence" }
        else { m = "The only valid numeric escape in strict mode is '\\0'" }
        return error(m, at: e)
    }

    /// Tooling heuristic: after a token of type `prev`, does `/` start a regular expression? Division follows
    /// tokens that end an expression (`)` `]` `}` names, literals, `this` `super` `true` `false` `null`, `++` `--`).
    static func regexAllowed(after prev: Int) -> Bool {
        switch prev {
        case JT.rparen, JT.rbracket, JT.rbrace, JT.number, JT.string, JT.template, JT.ident, JT.regexp,
             JT.privateName, JT.kThis, JT.kSuper, JT.kTrue, JT.kFalse, JT.kNull, JT.inc, JT.dec:
            return false
        default:
            return true
        }
    }
}
