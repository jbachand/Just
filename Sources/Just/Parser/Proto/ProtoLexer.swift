// Lexer.swift — a hand-written scanner over UTF-8 bytes.
//
// The lexer works directly on the source's UTF-8 bytes (not Swift Characters),
// so the common ASCII path is a byte compare with no grapheme segmentation.
// Non-ASCII is handled in identifiers and strings by decoding on demand. It is
// pull-based: the parser calls `next()`. Keyword recognition is a switch on the
// identifier's bytes (no hash map). This is the parse-cost attack from the
// JeffJS profile (docs/JUST_ENGINE.md §2): ~19% of real-page time was parse.

import Foundation

nonisolated enum Tok: Equatable {
    case eof
    case number(Double, isInt: Bool)
    case string(String)
    case templateString(String)     // wave 2 (cooked)
    case ident(String)
    case keyword(String)
    case punct(String)
    case regexp(String, String)      // wave 2
}

nonisolated struct Token {
    var tok: Tok
    var pos: SrcPos
    var newlineBefore: Bool          // for automatic semicolon insertion
}

nonisolated struct LexError: Error { var message: String; var pos: SrcPos }

nonisolated final class Lexer {
    private let bytes: [UInt8]
    private var i = 0
    private var line = 1
    private var lineStart = 0
    let source: String

    static let keywords: Set<String> = [
        "var", "let", "const", "function", "return", "if", "else", "for", "while",
        "do", "break", "continue", "true", "false", "null", "undefined", "new",
        "typeof", "instanceof", "in", "of", "this", "throw", "try", "catch",
        "finally", "switch", "case", "default", "delete", "void", "class",
        "extends", "super", "yield", "async", "await", "static", "get", "set",
        "import", "export", "from", "debugger", "with",
    ]

    init(_ source: String) {
        self.source = source
        self.bytes = Array(source.utf8)
    }

    // Save/restore for the parser's speculative arrow-parameter scan. The lexer
    // is pull-based with no buffered tokens of its own, so its whole state is
    // (i, line, lineStart).
    struct State { var i: Int; var line: Int; var lineStart: Int }
    func saveState() -> State { State(i: i, line: line, lineStart: lineStart) }
    func restoreState(_ s: State) { i = s.i; line = s.line; lineStart = s.lineStart }

    private func pos() -> SrcPos { SrcPos(line: line, col: i - lineStart, offset: i) }

    @inline(__always) private func peek(_ o: Int = 0) -> UInt8 { i + o < bytes.count ? bytes[i + o] : 0 }

    private func skipTrivia() -> Bool {
        var sawNewline = false
        while i < bytes.count {
            let c = bytes[i]
            if c == 0x0A { line += 1; i += 1; lineStart = i; sawNewline = true }
            else if c == 0x0D { line += 1; i += 1; if peek() == 0x0A { i += 1 }; lineStart = i; sawNewline = true }
            else if c == 0x20 || c == 0x09 || c == 0x0C || c == 0x0B { i += 1 }
            else if c == 0x2F && peek(1) == 0x2F {   // // line comment
                i += 2
                while i < bytes.count && bytes[i] != 0x0A && bytes[i] != 0x0D { i += 1 }
            } else if c == 0x2F && peek(1) == 0x2A { // /* block comment */
                i += 2
                while i < bytes.count && !(bytes[i] == 0x2A && peek(1) == 0x2F) {
                    if bytes[i] == 0x0A { line += 1; i += 1; lineStart = i; sawNewline = true } else { i += 1 }
                }
                i += 2
            } else { break }
        }
        return sawNewline
    }

    func next() throws -> Token {
        let nl = skipTrivia()
        let p = pos()
        if i >= bytes.count { return Token(tok: .eof, pos: p, newlineBefore: nl) }
        let c = bytes[i]

        if isIdentStart(c) { return Token(tok: scanIdent(), pos: p, newlineBefore: nl) }
        if c >= 0x30 && c <= 0x39 { return Token(tok: try scanNumber(), pos: p, newlineBefore: nl) }
        if c == 0x2E && peek(1) >= 0x30 && peek(1) <= 0x39 { return Token(tok: try scanNumber(), pos: p, newlineBefore: nl) }
        if c == 0x22 || c == 0x27 { return Token(tok: try scanString(c), pos: p, newlineBefore: nl) }
        return Token(tok: try scanPunct(), pos: p, newlineBefore: nl)
    }

    @inline(__always) private func isIdentStart(_ c: UInt8) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x24 || c >= 0x80
    }
    @inline(__always) private func isIdentPart(_ c: UInt8) -> Bool {
        isIdentStart(c) || (c >= 0x30 && c <= 0x39)
    }

    private func scanIdent() -> Tok {
        let start = i
        while i < bytes.count && isIdentPart(bytes[i]) { i += 1 }
        let s = String(decoding: bytes[start..<i], as: UTF8.self)
        return Lexer.keywords.contains(s) ? .keyword(s) : .ident(s)
    }

    private func scanNumber() throws -> Tok {
        let start = i
        var isInt = true
        if bytes[i] == 0x30 && (peek(1) == 0x78 || peek(1) == 0x58) {   // 0x
            i += 2
            while i < bytes.count && isHex(bytes[i]) { i += 1 }
            let s = String(decoding: bytes[(start+2)..<i], as: UTF8.self)
            let v = UInt64(s, radix: 16) ?? 0
            return .number(Double(v), isInt: v <= UInt64(Int32.max))
        }
        if bytes[i] == 0x30 && (peek(1) == 0x6F || peek(1) == 0x4F) {   // 0o
            i += 2; while i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x37 { i += 1 }
            let v = UInt64(String(decoding: bytes[(start+2)..<i], as: UTF8.self), radix: 8) ?? 0
            return .number(Double(v), isInt: v <= UInt64(Int32.max))
        }
        if bytes[i] == 0x30 && (peek(1) == 0x62 || peek(1) == 0x42) {   // 0b
            i += 2; while i < bytes.count && (bytes[i] == 0x30 || bytes[i] == 0x31) { i += 1 }
            let v = UInt64(String(decoding: bytes[(start+2)..<i], as: UTF8.self), radix: 2) ?? 0
            return .number(Double(v), isInt: v <= UInt64(Int32.max))
        }
        while i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
        if peek() == 0x2E { isInt = false; i += 1; while i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 } }
        if peek() == 0x65 || peek() == 0x45 {   // exponent
            isInt = false; i += 1
            if peek() == 0x2B || peek() == 0x2D { i += 1 }
            while i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
        }
        let s = String(decoding: bytes[start..<i], as: UTF8.self)
        guard let d = Double(s) else { throw LexError(message: "invalid number", pos: pos()) }
        return .number(d, isInt: isInt && Int32(exactly: d) != nil)
    }

    @inline(__always) private func isHex(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66)
    }

    private func scanString(_ quote: UInt8) throws -> Tok {
        i += 1
        var out = [UInt8]()
        while i < bytes.count && bytes[i] != quote {
            let c = bytes[i]
            if c == 0x5C {   // backslash
                i += 1
                let e = peek()
                switch e {
                case 0x6E: out.append(0x0A); i += 1
                case 0x74: out.append(0x09); i += 1
                case 0x72: out.append(0x0D); i += 1
                case 0x62: out.append(0x08); i += 1
                case 0x66: out.append(0x0C); i += 1
                case 0x30: out.append(0x00); i += 1
                case 0x5C, 0x27, 0x22: out.append(e); i += 1
                case 0x75:   // \uXXXX or \u{...}
                    i += 1
                    try appendUnicodeEscape(&out)
                case 0x78:   // \xXX
                    i += 1
                    let hi = hexVal(peek()); let lo = hexVal(peek(1)); i += 2
                    appendScalar(&out, UInt32(hi * 16 + lo))
                case 0x0A: line += 1; i += 1; lineStart = i   // line continuation
                default: out.append(e); i += 1
                }
            } else {
                out.append(c); i += 1
            }
        }
        if i >= bytes.count { throw LexError(message: "unterminated string", pos: pos()) }
        i += 1
        return .string(String(decoding: out, as: UTF8.self))
    }

    private func appendUnicodeEscape(_ out: inout [UInt8]) throws {
        if peek() == 0x7B {   // \u{...}
            i += 1
            var v: UInt32 = 0
            while i < bytes.count && bytes[i] != 0x7D { v = v * 16 + UInt32(hexVal(bytes[i])); i += 1 }
            i += 1
            appendScalar(&out, v)
        } else {
            var v: UInt32 = 0
            for _ in 0..<4 { v = v * 16 + UInt32(hexVal(peek())); i += 1 }
            appendScalar(&out, v)
        }
    }

    private func appendScalar(_ out: inout [UInt8], _ v: UInt32) {
        if let s = Unicode.Scalar(v) { out.append(contentsOf: Array(String(s).utf8)) }
    }
    @inline(__always) private func hexVal(_ c: UInt8) -> Int {
        if c >= 0x30 && c <= 0x39 { return Int(c - 0x30) }
        if c >= 0x41 && c <= 0x46 { return Int(c - 0x41 + 10) }
        if c >= 0x61 && c <= 0x66 { return Int(c - 0x61 + 10) }
        return 0
    }

    private func scanPunct() throws -> Tok {
        // Longest-match over the multi-char punctuators.
        let three = slice(3), four = slice(4)
        if four == ">>>=" { i += 4; return .punct(four) }
        for p in ["===", "!==", ">>>", "**=", "<<=", ">>=", "&&=", "||=", "??=", "..."] where three == p || slice(p.count) == p {
            if slice(p.count) == p { i += p.count; return .punct(p) }
        }
        let two = slice(2)
        for p in ["==", "!=", "<=", ">=", "&&", "||", "??", "?.", "=>", "++", "--",
                  "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "**", "<<", ">>"] where two == p {
            i += 2; return .punct(p)
        }
        let one = bytes[i]; i += 1
        return .punct(String(UnicodeScalar(one)))
    }

    private func slice(_ n: Int) -> String {
        guard i + n <= bytes.count else { return "" }
        return String(decoding: bytes[i..<(i+n)], as: UTF8.self)
    }
}
