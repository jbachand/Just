// Unminifier.swift — MISC-11: a JavaScript pretty-printer ("unminifier") on Just's own lexer.
//
// Ported from JeffJS (`Utils/JeffJSUnminifier.swift`): the public API, pass 1's structure rules and pass 2 (layout +
// emit) are JeffJS's logic; only the tokenizer underneath changed. Pass 1 drives `JustLexer` (Parser/Lexer.swift) in
// parser mode (not `standalone`): the formatter, not the lexer, decides regex vs division (`rescanAsRegExp` when the
// previous significant token does not end an expression) and where a template substitution ends
// (`rescanTemplateContinuation` on the `}` that closes a `${` frame), exactly the decisions JeffJS fed its tokenizer.
// Token type codes are `JT`'s, which are JeffJS's `JSTokenType` numbers (D66), so the `UMT` table is unchanged.
// Deviation from JeffJS: comments after the last token are emitted once (JeffJS scanned the trailing gap twice and
// printed them twice).
//
// The parser compiles from an AST, but the formatter stays a token-stream printer (no AST needed; literals are copied
// byte for byte):
//
//   1. lex + structure: a bracket stack decides regex-vs-division and where a
//      template substitution ends, and gives every token a role: block / object literal /
//      class body / switch body brace, call / control / for-header / parameter
//      paren, index / array bracket, ternary / property / case / label colon,
//      unary / binary / postfix operator, generator star, property-key position.
//   2. emit: every token's source bytes are copied verbatim (so literals never
//      change), only the whitespace between tokens is rewritten: blocks and
//      long object / array / argument lists break onto indented lines, long
//      `.then().catch()` chains break before the `.`, long expressions break
//      after `&&` / `||` / `,` and around `?` / `:`.
//
// Semantics are preserved by construction: only inter-token whitespace
// changes, and a newline is never inserted where it changes meaning (after
// `return` / `throw` / `break` / `continue` / `yield` / `async`, before a
// postfix `++` / `--` or `=>`, before a call / index / tagged-template
// continuation, inside a `for (;;)` header), and a newline of the original
// that automatic semicolon insertion may depend on is always kept. The tests
// check that the output tokenizes to the same token sequence.
//
// The result carries a position map both ways (original byte offset <->
// formatted byte offset; line:column helpers: 1-based lines split at \n, \r, \r\n, 1-based UTF-8 byte columns —
// JeffJS's convention; Just's `Error.stack` columns are UTF-16 units, identical for ASCII lines), and the formatted
// extent of every braced function body (for "copy the enclosing function").
//
// Copyright (c) 2026 Jeff Bachand. MIT License; see the LICENSE file.

import Foundation

// MARK: - Public API

/// Formatting options.
nonisolated public struct JustUnminifyOptions: Sendable {
    /// Spaces per indentation level.
    public var indentWidth: Int
    /// Soft line length: object / array / argument lists longer than this
    /// break one element per line, call chains break before `.`, long
    /// expressions break after `&&` / `||` / `,` and around `? :`.
    public var maxLineLength: Int
    /// Every N formatted lines, end the line with `// <orig line:col>` (the
    /// original position of the line's first token). 0 = off (default).
    public var positionCommentEvery: Int
    /// Keep the source's comments (license headers, `/*#__PURE__*/`, ...).
    public var keepComments: Bool

    public init(indentWidth: Int = 2, maxLineLength: Int = 100,
                positionCommentEvery: Int = 0, keepComments: Bool = true) {
        self.indentWidth = max(0, min(indentWidth, 16))
        self.maxLineLength = max(20, maxLineLength)
        self.positionCommentEvery = max(0, positionCommentEvery)
        self.keepComments = keepComments
    }
}

/// A formatted excerpt around one position.
nonisolated public struct JustUnminifiedExcerpt: Sendable {
    /// Formatted line number (1-based) of `lines[0]`.
    public let firstLine: Int
    public let lines: [String]
    /// Formatted line (1-based) and UTF-8 column (1-based) of the position.
    public let targetLine: Int
    public let targetColumn: Int
    /// The original position asked for.
    public let originalLine: Int
    public let originalColumn: Int
}

/// Output of `JustUnminifier.format`.
nonisolated public struct JustUnminified: Sendable {
    /// The formatted source.
    public let text: String
    /// False when the source did not tokenize: `text` is then the source
    /// unchanged and the map is the identity.
    public let ok: Bool
    public let error: String?
    /// Significant (non-comment) tokens.
    public let tokenCount: Int
    public let originalByteCount: Int

    // Position map: runs of tokens whose (formatted - original) offset delta
    // is constant. `runOrig` / `runOut` are both increasing.
    let runOrig: [UInt32]
    let runOut: [UInt32]
    let origLineStarts: [UInt32]
    let outLineStarts: [UInt32]
    // Braced function bodies: formatted [start, end) byte ranges (start = the
    // function's head: `function` / `async` / the arrow's parameters / the
    // method key), parent index (-1 = top level), sorted by start.
    let fnStart: [UInt32]
    let fnEnd: [UInt32]
    let fnParent: [Int32]
    // MISC-11 (Just): the original's non-ASCII characters (lead byte offset; byte length | UTF-16 units << 4), for
    // UTF-16 columns (Just's `Error.stack` convention) next to JeffJS's UTF-8 byte columns.
    var origWide: [UInt32] = []
    var origWideLen: [UInt8] = []

    /// Bytes held by the result (text + map + line tables + function table).
    public var memoryFootprint: Int {
        text.utf8.count + 4 * (runOrig.count + runOut.count + origLineStarts.count
                               + outLineStarts.count + fnStart.count + fnEnd.count + fnParent.count) + 5 * origWide.count
    }

    public var formattedLineCount: Int { outLineStarts.count }
    public var originalLineCount: Int { origLineStarts.count }
    public var functionCount: Int { fnStart.count }

    // MARK: offsets

    /// Formatted byte offset of an original byte offset. A position inside a
    /// token maps to the same byte of that token; one in whitespace the
    /// formatter rewrote maps to the next token.
    public func formattedOffset(originalOffset o: Int) -> Int {
        guard !runOrig.isEmpty else { return o }
        let k = Self.lastIndex(runOrig, notAbove: o)
        if k < 0 { return Int(runOut[0]) }
        var f = max(0, Int(runOut[k]) + (o - Int(runOrig[k])))
        // A position in whitespace (engines report some throws at the gap
        // before the expression) moves to the next token.
        if let moved = text.utf8.withContiguousStorageIfAvailable({ u -> Int in
            var p = min(f, u.count)
            while p < u.count, u[p] == 0x20 || u[p] == 0x0A || u[p] == 0x0D || u[p] == 0x09 { p += 1 }
            return p < u.count ? p : f
        }) { f = moved }
        return f
    }

    /// Original byte offset of a formatted byte offset (inverse of
    /// `formattedOffset` on token bytes; inserted whitespace maps forward).
    public func originalOffset(formattedOffset f: Int) -> Int {
        guard !runOut.isEmpty else { return f }
        let k = Self.lastIndex(runOut, notAbove: f)
        if k < 0 { return Int(runOrig[0]) }
        var o = Int(runOrig[k]) + (f - Int(runOut[k]))
        if k + 1 < runOrig.count { o = min(o, Int(runOrig[k + 1])) }
        return max(0, min(o, originalByteCount))
    }

    // MARK: line:column (1-based lines, 1-based UTF-8 byte columns)

    /// Formatted line:column of an original line:column.
    public func formattedPosition(line: Int, column: Int) -> (line: Int, column: Int)? {
        guard let o = Self.offset(line: line, column: column, starts: origLineStarts, limit: originalByteCount) else { return nil }
        return Self.lineColumn(formattedOffset(originalOffset: o), starts: outLineStarts)
    }

    /// Original line:column of a formatted line:column.
    public func originalPosition(line: Int, column: Int) -> (line: Int, column: Int)? {
        guard let f = Self.offset(line: line, column: column, starts: outLineStarts, limit: text.utf8.count) else { return nil }
        return Self.lineColumn(originalOffset(formattedOffset: f), starts: origLineStarts)
    }

    /// One formatted line (1-based), without its terminator.
    public func formattedLine(_ n: Int) -> String? {
        guard n >= 1, n <= outLineStarts.count else { return nil }
        let a = Int(outLineStarts[n - 1])
        var b = n < outLineStarts.count ? Int(outLineStarts[n]) : text.utf8.count
        return text.utf8.withContiguousStorageIfAvailable { u -> String in
            while b > a, u[b - 1] == 0x0A || u[b - 1] == 0x0D { b -= 1 }
            return String(decoding: UnsafeBufferPointer(rebasing: u[a ..< b]), as: UTF8.self)
        } ?? ""
    }

    /// The formatted lines around an original position: `context` lines
    /// before and after the line the position lands on.
    public func excerpt(originalLine: Int, column: Int, context: Int = 6) -> JustUnminifiedExcerpt? {
        guard let (l, c) = formattedPosition(line: originalLine, column: column) else { return nil }
        let first = max(1, l - max(0, context))
        let last = min(outLineStarts.count, l + max(0, context))
        var lines: [String] = []
        lines.reserveCapacity(last - first + 1)
        for n in first ... last { lines.append(formattedLine(n) ?? "") }
        return JustUnminifiedExcerpt(firstLine: first, lines: lines, targetLine: l, targetColumn: c,
                                       originalLine: originalLine, originalColumn: column)
    }

    /// The formatted text of the innermost braced function (declaration,
    /// expression, method, or arrow with a block body) enclosing an original
    /// position, dedented, with its first formatted line. nil at top level.
    /// (An arrow with an expression body has no braces: its enclosing braced
    /// function is returned.)
    public func enclosingFunction(originalLine: Int, column: Int) -> (text: String, firstLine: Int)? {
        guard let o = Self.offset(line: originalLine, column: column, starts: origLineStarts, limit: originalByteCount) else { return nil }
        let f = formattedOffset(originalOffset: o)
        var k = Self.lastIndex(fnStart, notAbove: f)
        while k >= 0, Int(fnEnd[k]) <= f { k = Int(fnParent[k]) }
        guard k >= 0 else { return nil }
        let a = Int(fnStart[k]), b = Int(fnEnd[k])
        guard let (line, _) = Self.lineColumn(a, starts: outLineStarts) else { return nil }
        let lineStart = Int(outLineStarts[line - 1])
        return text.utf8.withContiguousStorageIfAvailable { u -> (String, Int) in
            // Dedent the body by the head line's indentation (template
            // literal lines that start further left are kept as they are).
            var indent = 0
            while lineStart + indent < a, u[lineStart + indent] == 0x20 { indent += 1 }
            let body = String(decoding: UnsafeBufferPointer(rebasing: u[a ..< b]), as: UTF8.self)
            guard indent > 0 else { return (body, line) }
            let pad = String(repeating: " ", count: indent)
            var lines = body.components(separatedBy: "\n")
            for i in 1 ..< max(1, lines.count) where lines[i].hasPrefix(pad) { lines[i].removeFirst(indent) }
            return (lines.joined(separator: "\n"), line)
        }
    }

    /// `Error.stack` text with every `url:line:col` whose URL `isThisScript`
    /// accepts rewritten to the formatted position (`url:line:col` stays the
    /// frame's text, ` -> formatted line:col` is appended, and with
    /// `showLine` the formatted line follows, indented). `utf16Columns`
    /// (default: Just's stacks) reads and prints UTF-16 columns; false = UTF-8
    /// byte columns (JeffJS's stacks).
    public func rewriteStack(_ stack: String, showLine: Bool = true, utf16Columns: Bool = true,
                             isThisScript: (String) -> Bool) -> String {
        var out: [String] = []
        for frameLine in stack.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(frameLine)
            guard let loc = JustStackLocation.parse(s), isThisScript(loc.url),
                  let (l, c) = utf16Columns ? formattedPosition(line: loc.line, utf16Column: loc.column)
                                            : formattedPosition(line: loc.line, column: loc.column) else {
                out.append(s); continue
            }
            out.append(s + "  -> unminified \(l):\(c)")
            if showLine, let text = formattedLine(l) {
                out.append("      " + text.trimmingCharacters(in: .whitespaces))
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: UTF-16 columns (MISC-11)

    /// Formatted line:UTF-16 column of an original line:UTF-16 column (the columns Just's `Error.stack` reports).
    public func formattedPosition(line: Int, utf16Column: Int) -> (line: Int, column: Int)? {
        guard let b = originalByteColumn(line: line, utf16Column: utf16Column),
              let (fl, fc) = formattedPosition(line: line, column: b) else { return nil }
        return (fl, formattedUTF16Column(line: fl, byteColumn: fc))
    }

    /// The UTF-8 byte column of an original line's UTF-16 column (a column inside a character maps to its start).
    public func originalByteColumn(line: Int, utf16Column: Int) -> Int? {
        guard line >= 1, line <= origLineStarts.count else { return nil }
        let start = Int(origLineStarts[line - 1])
        var target = max(0, utf16Column - 1)
        var p = start
        var k = Self.lastIndex(origWide, notAbove: start - 1) + 1
        while k < origWide.count {
            let w = Int(origWide[k])
            if p + target <= w { break }
            target -= w - p
            let units = Int(origWideLen[k] >> 4)
            if target < units { return w - start + 1 }
            target -= units
            p = w + Int(origWideLen[k] & 15)
            k += 1
        }
        return p + target - start + 1
    }

    /// The UTF-16 column of a formatted line's UTF-8 byte column.
    public func formattedUTF16Column(line: Int, byteColumn: Int) -> Int {
        guard line >= 1, line <= outLineStarts.count else { return byteColumn }
        let a = Int(outLineStarts[line - 1])
        return text.utf8.withContiguousStorageIfAvailable { u -> Int in
            let end = min(u.count, a + max(0, byteColumn - 1))
            var i = a, units = 0
            while i < end {
                let c = u[i]
                let n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4
                units += n == 4 ? 2 : 1
                i += n
            }
            return units + 1
        } ?? byteColumn
    }

    /// The map's runs as (original offset, formatted offset) pairs: from
    /// each pair on, bytes map with a constant delta up to the next pair.
    public func mapRuns() -> [(original: Int, formatted: Int)] {
        (0 ..< runOrig.count).map { (Int(runOrig[$0]), Int(runOut[$0])) }
    }

    /// Line:column of a byte offset in the original / formatted text.
    public func originalLineColumn(offset: Int) -> (line: Int, column: Int)? {
        Self.lineColumn(offset, starts: origLineStarts)
    }
    public func formattedLineColumn(offset: Int) -> (line: Int, column: Int)? {
        Self.lineColumn(offset, starts: outLineStarts)
    }

    // MARK: helpers

    /// Index of the last element <= v (-1 if none). `a` is increasing.
    static func lastIndex(_ a: [UInt32], notAbove v: Int) -> Int {
        var lo = 0, hi = a.count - 1, best = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if Int(a[mid]) <= v { best = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return best
    }

    static func offset(line: Int, column: Int, starts: [UInt32], limit: Int) -> Int? {
        guard line >= 1, line <= starts.count else { return nil }
        let o = Int(starts[line - 1]) + max(0, column - 1)
        return min(o, limit)
    }

    static func lineColumn(_ offset: Int, starts: [UInt32]) -> (line: Int, column: Int)? {
        let k = lastIndex(starts, notAbove: offset)
        guard k >= 0 else { return nil }
        return (k + 1, offset - Int(starts[k]) + 1)
    }
}

/// A `url:line:col` location as `Error.stack` frames (`fn@url:line:col`),
/// JSC's console prefix (`[url:line:col]`) and V8 frames (`at f (url:l:c)`)
/// print it.
nonisolated public struct JustStackLocation: Sendable, Equatable {
    public let url: String
    public let line: Int
    public let column: Int

    public init(url: String, line: Int, column: Int) {
        self.url = url; self.line = line; self.column = column
    }

    /// The first `url:line:col` in `text` (URL = a scheme://… or an absolute
    /// path), or nil.
    public static func parse(_ text: String) -> JustStackLocation? {
        return all(in: text, limit: 1).first
    }

    /// Every `url:line:col` in `text`, in order (at most `limit`).
    public static func all(in text: String, limit: Int = .max) -> [JustStackLocation] {
        var found: [JustStackLocation] = []
        let u = Array(text.utf8)
        let n = u.count
        var i = 0
        @inline(__always) func isStop(_ c: UInt8) -> Bool {
            c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x5B || c == 0x5D
                || c == 0x28 || c == 0x29 || c == 0x22 || c == 0x27 || c == 0x40 || c == 0x3C || c == 0x3E
        }
        while i < n, found.count < limit {
            // A URL start: "xyz://" or "/" at a token start.
            var start = -1
            if u[i] == 0x3A, i + 2 < n, u[i + 1] == 0x2F, u[i + 2] == 0x2F {
                var s = i
                while s > 0, (u[s - 1] >= 0x61 && u[s - 1] <= 0x7A) || (u[s - 1] >= 0x41 && u[s - 1] <= 0x5A)
                        || (u[s - 1] >= 0x30 && u[s - 1] <= 0x39) || u[s - 1] == 0x2B || u[s - 1] == 0x2D || u[s - 1] == 0x2E { s -= 1 }
                if s < i { start = s }
            } else if u[i] == 0x2F, i == 0 || isStop(u[i - 1]), i + 1 < n, u[i + 1] != 0x2F {
                start = i
            }
            if start < 0 { i += 1; continue }
            var e = i
            while e < n, !isStop(u[e]) { e += 1 }
            // Trailing ":line:col" (allow a trailing ':' / ',' / '.' after it).
            var end = e
            while end > start, u[end - 1] == 0x3A || u[end - 1] == 0x2C || u[end - 1] == 0x2E { end -= 1 }
            func trailingNumber(_ to: Int) -> (value: Int, from: Int)? {
                var k = to, v = 0, mul = 1
                while k > start, u[k - 1] >= 0x30, u[k - 1] <= 0x39, mul <= 1_000_000_000 {
                    v += Int(u[k - 1] - 0x30) * mul; mul *= 10; k -= 1
                }
                guard k < to, k > start, u[k - 1] == 0x3A else { return nil }
                return (v, k - 1)
            }
            if let col = trailingNumber(end), let line = trailingNumber(col.from), line.from > start {
                let url = String(decoding: u[start ..< line.from], as: UTF8.self)
                found.append(JustStackLocation(url: url, line: line.value, column: col.value))
            }
            i = max(e, i + 1)
        }
        return found
    }
}

nonisolated public enum JustUnminifier {

    /// Format `source`. Never fails: a source that does not tokenize comes
    /// back unchanged (`ok == false`, identity map).
    public static func format(_ source: String, options: JustUnminifyOptions = JustUnminifyOptions()) -> JustUnminified {
        var s = source
        return s.withUTF8 { format(bytes: $0, options: options) }
    }

    /// Format UTF-8 bytes (a script text from `JustScriptSources`, a cache file).
    public static func format(bytes: [UInt8], options: JustUnminifyOptions = JustUnminifyOptions()) -> JustUnminified {
        bytes.withUnsafeBufferPointer { format(bytes: $0, options: options) }
    }

    /// Format UTF-8 bytes (borrowed for the call only).
    public static func format(bytes src: UnsafeBufferPointer<UInt8>, options: JustUnminifyOptions = JustUnminifyOptions()) -> JustUnminified {
        let lexed = lex(src)
        let origStarts = lineStarts(src)
        let (wide, wideLen) = wideCharacters(src)
        guard lexed.error == nil else {
            let text = String(decoding: src, as: UTF8.self)
            return JustUnminified(text: text, ok: false, error: lexed.error, tokenCount: 0,
                                  originalByteCount: src.count, runOrig: [0], runOut: [0],
                                  origLineStarts: origStarts, outLineStarts: origStarts,
                                  fnStart: [], fnEnd: [], fnParent: [], origWide: wide, origWideLen: wideLen)
        }
        var printer = UMPrinter(src: src, lexed: lexed, options: options, origLineStarts: origStarts)
        printer.run()
        let outBytes = printer.out
        let text = String(decoding: outBytes, as: UTF8.self)
        let outStarts = outBytes.withUnsafeBufferPointer { lineStarts($0) }
        return JustUnminified(text: text, ok: true, error: nil, tokenCount: lexed.significantCount,
                              originalByteCount: src.count,
                              runOrig: printer.runOrig, runOut: printer.runOut,
                              origLineStarts: origStarts, outLineStarts: outStarts,
                              fnStart: printer.fnStart, fnEnd: printer.fnEnd, fnParent: printer.fnParent,
                              origWide: wide, origWideLen: wideLen)
    }

    /// The significant tokens of `source` as (type, text) pairs, lexed with
    /// the formatter's own regex / template rules — the round-trip check:
    /// `tokens(format(s).text) == tokens(s)`. Comments are not tokens.
    public static func tokenSignature(_ source: String) -> (types: [Int], texts: [Substring], error: String?) {
        let utf8 = Array(source.utf8)
        let lexed = utf8.withUnsafeBufferPointer { lex($0) }
        var types: [Int] = [], texts: [Substring] = []
        types.reserveCapacity(lexed.significantCount)
        texts.reserveCapacity(lexed.significantCount)
        for t in lexed.toks where t.type != UMT.commentLine && t.type != UMT.commentBlock {
            types.append(Int(t.type))
            texts.append(Substring(String(decoding: utf8[Int(t.start) ..< Int(t.start + t.len)], as: UTF8.self)))
        }
        return (types, texts, lexed.error)
    }

    /// Offsets of non-ASCII characters (lead bytes) and their byte length | UTF-16 units << 4.
    static func wideCharacters(_ b: UnsafeBufferPointer<UInt8>) -> ([UInt32], [UInt8]) {
        var off: [UInt32] = [], len: [UInt8] = []
        let n = b.count
        var i = 0
        while i < n {
            let c = b[i]
            if c < 0x80 { i += 1; continue }
            let k = c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4
            off.append(UInt32(i)); len.append(UInt8(k | (k == 4 ? 2 : 1) << 4))
            i += k
        }
        return (off, len)
    }

    /// Line starts by JeffJS's rule (`JeffJSParseState.getLineCol`): \n, \r, \r\n.
    static func lineStarts(_ b: UnsafeBufferPointer<UInt8>) -> [UInt32] {
        var starts: [UInt32] = [0]
        let n = b.count
        var i = 0
        while i < n {
            let c = b[i]
            if c == 0x0A { starts.append(UInt32(i + 1)) }
            else if c == 0x0D {
                if i + 1 < n, b[i + 1] == 0x0A { i += 1 }
                starts.append(UInt32(i + 1))
            }
            i += 1
        }
        return starts
    }
}

// MARK: - Token model

/// Token type codes: the tokenizer's (`JSTokenType` raw values, ASCII for
/// one-character punctuators) plus two comment codes.
nonisolated enum UMT {
    static let number: UInt8 = 128, string: UInt8 = 129, template: UInt8 = 130, ident: UInt8 = 131
    static let regexp: UInt8 = 132, divAssign: UInt8 = 133, privateName: UInt8 = 135, eof: UInt8 = 136
    static let shlAssign: UInt8 = 137, dqmAssign: UInt8 = 150
    static let shl: UInt8 = 151, sar: UInt8 = 152, shr: UInt8 = 153, pow: UInt8 = 154
    static let land: UInt8 = 155, lor: UInt8 = 156, inc: UInt8 = 157, dec: UInt8 = 158
    static let eq: UInt8 = 159, neq: UInt8 = 160, strictEq: UInt8 = 161, strictNeq: UInt8 = 162
    static let le: UInt8 = 163, ge: UInt8 = 164, arrow: UInt8 = 165, ellipsis: UInt8 = 166
    static let dqm: UInt8 = 167, optChain: UInt8 = 168
    static let null: UInt8 = 169, false_: UInt8 = 170, true_: UInt8 = 171, if_: UInt8 = 172, else_: UInt8 = 173
    static let return_: UInt8 = 174, var_: UInt8 = 175, this_: UInt8 = 176, delete_: UInt8 = 177, void_: UInt8 = 178
    static let typeof_: UInt8 = 179, new_: UInt8 = 180, in_: UInt8 = 181, instanceof_: UInt8 = 182, do_: UInt8 = 183
    static let while_: UInt8 = 184, for_: UInt8 = 185, break_: UInt8 = 186, continue_: UInt8 = 187, switch_: UInt8 = 188
    static let case_: UInt8 = 189, default_: UInt8 = 190, throw_: UInt8 = 191, try_: UInt8 = 192, catch_: UInt8 = 193
    static let finally_: UInt8 = 194, function_: UInt8 = 195, debugger_: UInt8 = 196, with_: UInt8 = 197
    static let class_: UInt8 = 198, const_: UInt8 = 199, enum_: UInt8 = 200, export_: UInt8 = 201
    static let extends_: UInt8 = 202, import_: UInt8 = 203, super_: UInt8 = 204, let_: UInt8 = 207
    static let static_: UInt8 = 212, yield_: UInt8 = 213, await_: UInt8 = 214
    static let firstKeyword: UInt8 = 169, lastKeyword: UInt8 = 216
    static let commentLine: UInt8 = 250, commentBlock: UInt8 = 251

    static let lparen: UInt8 = 0x28, rparen: UInt8 = 0x29, lbrack: UInt8 = 0x5B, rbrack: UInt8 = 0x5D
    static let lbrace: UInt8 = 0x7B, rbrace: UInt8 = 0x7D, semi: UInt8 = 0x3B, comma: UInt8 = 0x2C
    static let colon: UInt8 = 0x3A, question: UInt8 = 0x3F, dot: UInt8 = 0x2E, star: UInt8 = 0x2A
    static let plus: UInt8 = 0x2B, minus: UInt8 = 0x2D, bang: UInt8 = 0x21, tilde: UInt8 = 0x7E
    static let assign: UInt8 = 0x3D, slash: UInt8 = 0x2F, at: UInt8 = 0x40

    @inline(__always) static func isKeyword(_ t: UInt8) -> Bool { t >= firstKeyword && t <= lastKeyword }
    /// Keywords that are values (end an expression).
    @inline(__always) static func isValueKeyword(_ t: UInt8) -> Bool {
        t == null || t == false_ || t == true_ || t == this_ || t == super_
    }
    @inline(__always) static func isAssignOp(_ t: UInt8) -> Bool {
        t == assign || t == divAssign || (t >= shlAssign && t <= dqmAssign)
    }
}

/// Token roles (pass 1).
nonisolated enum UMR {
    static let none: UInt8 = 0
    // braces
    static let block: UInt8 = 1, object: UInt8 = 2, classBody: UInt8 = 3, switchBody: UInt8 = 4
    static let funcBody: UInt8 = 5, arrowBody: UInt8 = 6
    // parens
    static let call: UInt8 = 10, control: UInt8 = 11, forHeader: UInt8 = 12, params: UInt8 = 13, switchParen: UInt8 = 14
    // brackets
    static let index: UInt8 = 15, array: UInt8 = 16
    // template substitution (frames only)
    static let tmpl: UInt8 = 17
    // colons / question
    static let ternaryColon: UInt8 = 20, propColon: UInt8 = 21, caseColon: UInt8 = 22, labelColon: UInt8 = 23
    static let ternaryQ: UInt8 = 24
    // operators
    static let unary: UInt8 = 25, binary: UInt8 = 26, postfix: UInt8 = 27, genStar: UInt8 = 28
    static let caseKeyword: UInt8 = 29

    @inline(__always) static func isBlockish(_ r: UInt8) -> Bool {
        r == block || r == funcBody || r == arrowBody || r == switchBody || r == classBody
    }
}

/// Token flags.
nonisolated enum UMF {
    static let nl: UInt16 = 1            // a line terminator in the gap before the token (ASI)
    static let nlDirect: UInt16 = 2      // a line terminator right before the token (after any comment)
    static let containsBlock: UInt16 = 4 // opener: a block brace somewhere inside
    static let exprEnd: UInt16 = 8       // the token ends an expression
    static let key: UInt16 = 16          // at a property-key position (object / class member)
    static let tmplStart: UInt16 = 32    // template token starts with a backtick
    static let tmplOpen: UInt16 = 64     // template token ends with `${`
    static let aux: UInt16 = 128         // params / func body / class: expression; block: `do` body
    static let head: UInt16 = 256        // head token of a braced function
}

nonisolated struct UMTok {
    var start: UInt32
    var len: UInt32
    var match: Int32 = -1
    var type: UInt8
    var role: UInt8 = 0
    var flags: UInt16 = 0
}

nonisolated struct UMLexed {
    var toks: ContiguousArray<UMTok> = []
    /// widthPrefix[i] = sum over tokens < i of (len + 1): a token span's
    /// one-line width estimate in O(1).
    var widthPrefix: ContiguousArray<UInt32> = [0]
    var significantCount = 0
    var error: String? = nil
}

// MARK: - Pass 1: lex + structure

nonisolated private struct UMP1Frame {
    var role: UInt8
    var open: Int32
    var ternary: Int32 = 0
    var casePending = false
    var aux = false
    var head: Int32 = -1
    var isKey = false
}

nonisolated extension JustUnminifier {

    static func lex(_ b: UnsafeBufferPointer<UInt8>) -> UMLexed {
        var L = UMLexed()
        let n = b.count
        L.toks.reserveCapacity(n / 3 + 16)
        L.widthPrefix.reserveCapacity(n / 3 + 17)
        // The lexer interns names into an atom table: a throwaway heap (as `JustParser.parse` does).
        var heapOptions = JustOptions()
        let heap = withUnsafePointer(to: &heapOptions) { justHeapCreate($0) }
        defer { justHeapDestroy(heap) }
        let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
        var co = JustCompileOptions()
        co.allowHTMLComments = true                     // a script (JeffJS: `allowHTMLComments = true`)
        let lx = JustLexer(source: b, atoms: atoms, arena: JustLitArena(), options: co)

        do {
            var stack: [UMP1Frame] = [UMP1Frame(role: UMR.block, open: -1)]
            stack.reserveCapacity(64)
            var prevSig = -1, prevSig2 = -1
            var keyPosNext = false
            var memberStart: Int32 = -1
            var pendingClass: [(depth: Int, expr: Bool)] = []
            var funcKw: (index: Int32, head: Int32, expr: Bool, depth: Int)? = nil
            var arrowHead: Int32 = -1
            var lastParamsHead: Int32 = -1
            var lastParamsExpr = false
            var lastEnd = 0

            @inline(__always) func tokIs(_ i: Int, _ word: StaticString) -> Bool {
                guard i >= 0 else { return false }
                let t = L.toks[i]
                guard t.type == UMT.ident, Int(t.len) == word.utf8CodeUnitCount else { return false }
                let w = word.utf8Start
                for k in 0 ..< Int(t.len) where b[Int(t.start) + k] != w[k] { return false }
                return true
            }
            @inline(__always) func exprEnd(_ i: Int) -> Bool {
                i >= 0 && L.toks[i].flags & UMF.exprEnd != 0
            }
            /// Whether a token after `prevSig` (with a newline before it or
            /// not) starts a statement — `function` / `class` there is a
            /// declaration.
            func statementStart(_ p: Int, _ p2: Int, nl: Bool) -> Bool {
                var p = p, p2 = p2
                if p >= 0, tokIs(p, "async") { p = p2; p2 = -1 }   // `async function`
                guard p >= 0 else { return true }
                let t = L.toks[p]
                switch t.type {
                case UMT.semi: return true
                case UMT.lbrace: return t.role != UMR.object
                case UMT.rbrace: return t.flags & UMF.exprEnd == 0 || nl
                case UMT.rparen: return t.role == UMR.control || t.role == UMR.forHeader
                case UMT.else_, UMT.do_, UMT.export_: return true
                case UMT.colon: return t.role == UMR.caseColon || t.role == UMR.labelColon
                case UMT.default_: return p2 >= 0 && L.toks[p2].type == UMT.export_
                default: return nl && t.flags & UMF.exprEnd != 0
                }
            }
            func addComment(_ s: Int, _ e: Int, line: Bool, nlBefore: Bool) {
                var c = UMTok(start: UInt32(s), len: UInt32(e - s), type: line ? UMT.commentLine : UMT.commentBlock)
                if nlBefore { c.flags |= UMF.nlDirect | UMF.nl }
                L.toks.append(c)
                L.widthPrefix.append(L.widthPrefix[L.widthPrefix.count - 1] &+ UInt32(e - s + 1))
            }
            /// Comments in the whitespace gap [s, e); returns whether a line
            /// terminator follows the last comment (or the gap has one and no comment).
            func scanGap(_ s: Int, _ e: Int) -> Bool {
                var p = s
                var sawNL = false
                while p < e {
                    let c = b[p]
                    if c == 0x0A || c == 0x0D { sawNL = true; p += 1; continue }
                    if c >= 0x80 {
                        // U+2028 / U+2029 (E2 80 A8 / A9) are line terminators.
                        if c == 0xE2, p + 2 < e, b[p + 1] == 0x80, b[p + 2] == 0xA8 || b[p + 2] == 0xA9 { sawNL = true; p += 3; continue }
                        p += 1; continue
                    }
                    if c == 0x2F, p + 1 < e, b[p + 1] == 0x2F {
                        var q = p + 2
                        while q < e, b[q] != 0x0A, b[q] != 0x0D, !(b[q] == 0xE2 && q + 2 < e && b[q + 1] == 0x80 && (b[q + 2] == 0xA8 || b[q + 2] == 0xA9)) { q += 1 }
                        addComment(p, q, line: true, nlBefore: sawNL); sawNL = false; p = q; continue
                    }
                    if c == 0x2F, p + 1 < e, b[p + 1] == 0x2A {
                        var q = p + 2
                        while q + 1 < e, !(b[q] == 0x2A && b[q + 1] == 0x2F) { q += 1 }
                        q = min(e, q + 2)
                        addComment(p, q, line: false, nlBefore: sawNL); sawNL = false; p = q; continue
                    }
                    if (c == 0x3C && p + 3 < e && b[p + 1] == 0x21 && b[p + 2] == 0x2D && b[p + 3] == 0x2D)
                        || (c == 0x2D && p + 2 < e && b[p + 1] == 0x2D && b[p + 2] == 0x3E)
                        || (c == 0x23 && p == 0 && p + 1 < e && b[p + 1] == 0x21) {
                        var q = p
                        while q < e, b[q] != 0x0A, b[q] != 0x0D { q += 1 }
                        addComment(p, q, line: true, nlBefore: sawNL || c == 0x2D); sawNL = false; p = q; continue
                    }
                    p += 1
                }
                return sawNL
            }

            while true {
                let topRole = stack[stack.count - 1].role
                // Regex vs division and template continuations are decided here (the lexer runs in parser
                // mode): a `/` or `/=` where no expression ended starts a regular expression; the `}` closing a
                // `${` frame continues the template.
                do throws(JustParseError) {
                    try lx.next()
                    let ty = lx.token.type
                    if (ty == JT.slash || ty == JT.divAssign) && !exprEnd(prevSig) {
                        try lx.rescanAsRegExp()
                    } else if ty == JT.rbrace && topRole == UMR.tmpl {
                        try lx.rescanTemplateContinuation()
                    }
                } catch {
                    L.error = error.message + " at \(error.line):\(error.column)"
                    return L
                }
                let rawType = lx.token.type
                let start = Int(lx.token.start)
                let end = Int(lx.token.end)
                let gotLF = lx.token.newlineBefore
                var nlDirect = gotLF
                if start > lastEnd {
                    let before = L.toks.count
                    let nlAfterLastComment = scanGap(lastEnd, start)
                    if L.toks.count != before { nlDirect = nlAfterLastComment }
                }
                if rawType == JT.eof || start >= n { lastEnd = max(lastEnd, start); break }
                lastEnd = end
                let i = L.toks.count
                var tok = UMTok(start: UInt32(start), len: UInt32(end - start), type: UInt8(truncatingIfNeeded: rawType))
                if gotLF { tok.flags |= UMF.nl }
                if nlDirect { tok.flags |= UMF.nlDirect }
                let pType: UInt8 = prevSig >= 0 ? L.toks[prevSig].type : 0
                let pRole: UInt8 = prevSig >= 0 ? L.toks[prevSig].role : 0
                let top = stack.count - 1

                // Property-key position (object literal / class member).
                var atKey = false
                if topRole == UMR.object {
                    atKey = keyPosNext || prevSig == Int(stack[top].open) || (pType == UMT.comma && prevSig > Int(stack[top].open))
                } else if topRole == UMR.classBody {
                    atKey = keyPosNext || prevSig == Int(stack[top].open) || pType == UMT.semi
                        || (pType == UMT.rbrace && prevSig > Int(stack[top].open))
                        || (gotLF && exprEnd(prevSig))
                }
                // Keywords used as names: after `.` / `?.`, and as keys.
                if UMT.isKeyword(tok.type) {
                    if pType == UMT.dot || pType == UMT.optChain {
                        tok.type = UMT.ident
                    } else if atKey && tok.type != UMT.static_ {
                        tok.type = UMT.ident
                    }
                }
                if atKey {
                    tok.flags |= UMF.key
                    if !keyPosNext { memberStart = Int32(i) }
                }
                keyPosNext = atKey && (tok.type == UMT.static_ || tok.type == UMT.star
                                       || (tok.type == UMT.ident && (Self.textIs(b, tok, "get") || Self.textIs(b, tok, "set")
                                                                   || Self.textIs(b, tok, "async") || Self.textIs(b, tok, "accessor"))))

                switch tok.type {
                case UMT.lparen:
                    var f = UMP1Frame(role: UMR.call, open: Int32(i))
                    if pType == UMT.if_ || pType == UMT.while_ || pType == UMT.with_ || pType == UMT.catch_ {
                        f.role = UMR.control
                    } else if pType == UMT.switch_ {
                        f.role = UMR.switchParen
                    } else if pType == UMT.for_ || (pType == UMT.await_ && prevSig2 >= 0 && L.toks[prevSig2].type == UMT.for_) {
                        f.role = UMR.forHeader
                    } else if let fk = funcKw, fk.depth == stack.count {
                        f.role = UMR.params; f.aux = fk.expr; f.head = fk.head
                        funcKw = nil
                    } else if prevSig >= 0, L.toks[prevSig].flags & UMF.key != 0 {
                        f.role = UMR.params; f.aux = false; f.head = memberStart
                    }
                    tok.role = f.role
                    stack.append(f)
                case UMT.rparen, UMT.rbrack:
                    if stack.count > 1, stack[top].open >= 0,
                       L.toks[Int(stack[top].open)].type == (tok.type == UMT.rparen ? UMT.lparen : UMT.lbrack) {
                        let f = stack.removeLast()
                        tok.role = f.role
                        tok.match = f.open
                        L.toks[Int(f.open)].match = Int32(i)
                        if f.role == UMR.params {
                            lastParamsHead = f.head; lastParamsExpr = f.aux
                            if f.aux { tok.flags |= UMF.aux }
                        }
                        if f.isKey { tok.flags |= UMF.key }
                        propagateContainsBlock(&L, closed: Int(f.open), parent: stack[stack.count - 1])
                    }
                case UMT.lbrack:
                    var f = UMP1Frame(role: exprEnd(prevSig) ? UMR.index : UMR.array, open: Int32(i))
                    f.isKey = atKey
                    tok.role = f.role
                    stack.append(f)
                case UMT.lbrace:
                    var role = UMR.object
                    var aux = false
                    var head: Int32 = -1
                    if let pc = pendingClass.last, pc.depth == stack.count {
                        role = UMR.classBody; aux = pc.expr
                        pendingClass.removeLast()
                    } else if pType == UMT.arrow {
                        role = UMR.arrowBody; aux = true; head = arrowHead
                    } else if pType == UMT.rparen {
                        if pRole == UMR.params { role = UMR.funcBody; aux = lastParamsExpr; head = lastParamsHead }
                        else if pRole == UMR.switchParen { role = UMR.switchBody }
                        else { role = UMR.block }
                    } else if prevSig < 0 || pType == UMT.semi || pType == UMT.rbrace || pType == UMT.else_
                                || pType == UMT.try_ || pType == UMT.finally_ || pType == UMT.catch_ {
                        role = UMR.block
                    } else if pType == UMT.lbrace {
                        role = pRole == UMR.object ? UMR.object : UMR.block
                    } else if pType == UMT.do_ {
                        role = UMR.block; aux = true
                    } else if pType == UMT.colon {
                        role = (pRole == UMR.caseColon || pRole == UMR.labelColon) ? UMR.block : UMR.object
                    } else if pType == UMT.static_ && topRole == UMR.classBody {
                        role = UMR.block
                    } else if exprEnd(prevSig) {
                        role = UMR.block      // only valid after ASI
                    }
                    tok.role = role
                    if aux { tok.flags |= UMF.aux }
                    if role == UMR.funcBody || role == UMR.arrowBody {
                        let h = head >= 0 ? Int(head) : i
                        if h < i { L.toks[h].flags |= UMF.head } else { tok.flags |= UMF.head }
                    }
                    if UMR.isBlockish(role) && role != UMR.classBody {
                        // The enclosing expression frame holds a block.
                        if !UMR.isBlockish(stack[top].role), stack[top].open >= 0 {
                            L.toks[Int(stack[top].open)].flags |= UMF.containsBlock
                        }
                    }
                    var f = UMP1Frame(role: role, open: Int32(i))
                    f.aux = aux
                    stack.append(f)
                case UMT.rbrace:
                    if stack.count > 1, stack[top].open >= 0, L.toks[Int(stack[top].open)].type == UMT.lbrace {
                        let f = stack.removeLast()
                        tok.role = f.role
                        tok.match = f.open
                        if f.aux { tok.flags |= UMF.aux }
                        L.toks[Int(f.open)].match = Int32(i)
                        propagateContainsBlock(&L, closed: Int(f.open), parent: stack[stack.count - 1])
                    }
                case UMT.template:
                    if start < n, b[start] == 0x60 { tok.flags |= UMF.tmplStart }
                    if end >= 2, b[end - 1] == 0x7B, b[end - 2] == 0x24, end - 2 >= start + 1 { tok.flags |= UMF.tmplOpen }
                    if tok.flags & UMF.tmplStart == 0, stack.count > 1, stack[top].role == UMR.tmpl {
                        let f = stack.removeLast()
                        tok.match = f.open
                        if !UMR.isBlockish(stack[stack.count - 1].role), stack[stack.count - 1].open >= 0,
                           L.toks[Int(f.open)].flags & UMF.containsBlock != 0 {
                            L.toks[Int(stack[stack.count - 1].open)].flags |= UMF.containsBlock
                        }
                    }
                    if tok.flags & UMF.tmplOpen != 0 {
                        stack.append(UMP1Frame(role: UMR.tmpl, open: Int32(i)))
                    }
                case UMT.question:
                    stack[top].ternary += 1
                    tok.role = UMR.ternaryQ
                case UMT.colon:
                    if stack[top].ternary > 0 {
                        stack[top].ternary -= 1; tok.role = UMR.ternaryColon
                    } else if topRole == UMR.object {
                        tok.role = UMR.propColon
                    } else if stack[top].casePending {
                        stack[top].casePending = false; tok.role = UMR.caseColon
                    } else if UMR.isBlockish(topRole) && pType == UMT.ident {
                        tok.role = UMR.labelColon
                    } else {
                        tok.role = UMR.propColon
                    }
                case UMT.semi:
                    if UMR.isBlockish(topRole) { stack[top].ternary = 0 }
                case UMT.case_:
                    if topRole == UMR.switchBody { stack[top].casePending = true; tok.role = UMR.caseKeyword }
                case UMT.default_:
                    if topRole == UMR.switchBody && pType != UMT.export_ { stack[top].casePending = true; tok.role = UMR.caseKeyword }
                case UMT.function_:
                    let expr = !statementStart(prevSig, prevSig2, nl: gotLF)
                    var head = Int32(i)
                    if prevSig >= 0, tokIs(prevSig, "async"), !gotLF { head = Int32(prevSig) }
                    funcKw = (Int32(i), head, expr, stack.count)
                case UMT.class_:
                    pendingClass.append((stack.count, !statementStart(prevSig, prevSig2, nl: gotLF)))
                case UMT.arrow:
                    var h = prevSig
                    if pType == UMT.rparen, prevSig >= 0, L.toks[prevSig].match >= 0 { h = Int(L.toks[prevSig].match) }
                    // `async (x) =>` / `async x =>`
                    var k = h - 1
                    while k >= 0, L.toks[k].type >= UMT.commentLine { k -= 1 }
                    if k >= 0, tokIs(k, "async") { h = k }
                    arrowHead = Int32(max(0, h))
                case UMT.plus, UMT.minus:
                    tok.role = exprEnd(prevSig) ? UMR.binary : UMR.unary
                case UMT.inc, UMT.dec:
                    tok.role = (exprEnd(prevSig) && !gotLF) ? UMR.postfix : UMR.unary
                case UMT.star:
                    tok.role = (pType == UMT.function_ || pType == UMT.yield_ || atKey) ? UMR.genStar : UMR.binary
                default:
                    break
                }

                // Expression end?
                var ee = false
                switch tok.type {
                case UMT.ident, UMT.number, UMT.string, UMT.regexp, UMT.privateName,
                     UMT.this_, UMT.super_, UMT.true_, UMT.false_, UMT.null:
                    ee = true
                case UMT.template: ee = tok.flags & UMF.tmplOpen == 0
                case UMT.rparen: ee = tok.role == UMR.call
                case UMT.rbrack: ee = true
                case UMT.rbrace:
                    ee = tok.role == UMR.object || tok.role == UMR.arrowBody
                        || ((tok.role == UMR.funcBody || tok.role == UMR.classBody) && tok.flags & UMF.aux != 0)
                case UMT.inc, UMT.dec: ee = tok.role == UMR.postfix
                default: ee = false
                }
                if ee { tok.flags |= UMF.exprEnd }

                L.toks.append(tok)
                L.widthPrefix.append(L.widthPrefix[L.widthPrefix.count - 1] &+ UInt32(end - start + 1))
                L.significantCount += 1
                prevSig2 = prevSig
                prevSig = i
            }
            // Trailing comments.
            if lastEnd < n { _ = scanGap(lastEnd, n) }
        }
        return L
    }

    /// A closed frame that held a block makes its expression parent hold one.
    @inline(__always)
    private static func propagateContainsBlock(_ L: inout UMLexed, closed: Int, parent: UMP1Frame) {
        guard L.toks[closed].flags & UMF.containsBlock != 0 || UMR.isBlockish(L.toks[closed].role) && L.toks[closed].role != UMR.classBody else { return }
        if !UMR.isBlockish(parent.role), parent.open >= 0 {
            L.toks[Int(parent.open)].flags |= UMF.containsBlock
        }
    }

    @inline(__always)
    static func textIs(_ b: UnsafeBufferPointer<UInt8>, _ t: UMTok, _ word: StaticString) -> Bool {
        guard Int(t.len) == word.utf8CodeUnitCount else { return false }
        let w = word.utf8Start
        for k in 0 ..< Int(t.len) where b[Int(t.start) + k] != w[k] { return false }
        return true
    }
}

// MARK: - Pass 2: layout + emit

nonisolated private struct UMLFrame {
    var role: UInt8
    var open: Int32
    var multiline = false
    var fill = false
    var inlineObj = false
    var empty = false
    var inner: Int = 0
    var close: Int = 0
    var stmt: Int = 0
    var cont = false
    var chain = false
    var fnIndex: Int32 = -1
    /// Blockish frames: first token of the current statement.
    var stmtHead: Int32 = -1
}

nonisolated private enum UMSep { case none, space, newline(Int) }

nonisolated private struct UMPrinter {
    let src: UnsafeBufferPointer<UInt8>
    let toks: ContiguousArray<UMTok>
    let widthPrefix: ContiguousArray<UInt32>
    let w: Int
    let maxLen: Int
    let posEvery: Int
    let keepComments: Bool
    let origLineStarts: [UInt32]

    var out: [UInt8] = []
    var col = 0
    var lineIndent = 0
    var atLineStart = true
    var lineBegin = 0          // out offset where the current line starts
    var outLine = 1
    var lineFirstOrig = -1     // original offset of the current line's first token
    var nlSinceSig = true
    var mustNL = false
    var lastWasComment = false
    var frames: [UMLFrame] = []
    var runOrig: [UInt32] = []
    var runOut: [UInt32] = []
    var lastDelta = Int.min
    var fnStart: [UInt32] = []
    var fnEnd: [UInt32] = []
    var fnParent: [Int32] = []
    var openFns: [Int32] = []
    var heads: [UInt32] = []   // formatted offsets of pending function heads

    init(src: UnsafeBufferPointer<UInt8>, lexed: UMLexed, options: JustUnminifyOptions, origLineStarts: [UInt32]) {
        self.src = src
        self.toks = lexed.toks
        self.widthPrefix = lexed.widthPrefix
        self.w = options.indentWidth
        self.maxLen = options.maxLineLength
        self.posEvery = options.positionCommentEvery
        self.keepComments = options.keepComments
        self.origLineStarts = origLineStarts
        out.reserveCapacity(src.count + src.count / 2 + 64)
        runOrig.reserveCapacity(lexed.significantCount / 2 + 4)
        runOut.reserveCapacity(lexed.significantCount / 2 + 4)
        var root = UMLFrame(role: UMR.block, open: -1)
        root.multiline = true
        frames.append(root)
    }

    @inline(__always) func width(_ a: Int, _ b: Int) -> Int {
        Int(widthPrefix[b + 1] &- widthPrefix[a])
    }

    @inline(__always) func isText(_ t: UMTok, _ word: StaticString) -> Bool {
        JustUnminifier.textIs(src, t, word)
    }

    // MARK: output primitives

    mutating func newline(_ indent: Int) {
        if atLineStart {
            out.removeSubrange(lineBegin ..< out.count)
        } else {
            while let l = out.last, l == 0x20 { out.removeLast() }
            if posEvery > 0, outLine % posEvery == 0, lineFirstOrig >= 0 {
                let k = JustUnminified.lastIndex(origLineStarts, notAbove: lineFirstOrig)
                let tag = " // <\(k + 1):\(lineFirstOrig - Int(origLineStarts[max(0, k)]) + 1)>"
                out.append(contentsOf: tag.utf8)
            }
            out.append(0x0A)
            outLine += 1
            lineBegin = out.count
        }
        let ind = max(0, indent)
        if ind > 0 { out.append(contentsOf: repeatElement(0x20, count: ind)) }
        col = ind
        lineIndent = ind
        atLineStart = true
        lineFirstOrig = -1
        nlSinceSig = true
    }

    mutating func space() {
        if atLineStart { return }
        if let l = out.last, l == 0x20 { return }
        out.append(0x20); col += 1
    }

    mutating func emit(_ t: UMTok) {
        let s = Int(t.start), n = Int(t.len)
        let delta = out.count - s
        if delta != lastDelta {
            runOrig.append(UInt32(s)); runOut.append(UInt32(out.count)); lastDelta = delta
        }
        if atLineStart { lineFirstOrig = s }
        out.append(contentsOf: UnsafeBufferPointer(rebasing: src[s ..< s + n]))
        atLineStart = false
        if t.type == UMT.template || t.type == UMT.string || t.type == UMT.commentBlock {
            var k = n - 1
            var lines = 0
            var lastNL = -1
            while k >= 0 {
                let c = src[s + k]
                if c == 0x0A || c == 0x0D {
                    if lastNL < 0 { lastNL = k }
                    if !(c == 0x0A && k > 0 && src[s + k - 1] == 0x0D) { lines += 1 }
                }
                k -= 1
            }
            if lastNL >= 0 {
                col = n - lastNL - 1
                outLine += lines
                lineBegin = out.count - col
                return
            }
        }
        col += n
    }

    // MARK: frame helpers

    func defaultIndent() -> Int {
        let f = frames[frames.count - 1]
        if UMR.isBlockish(f.role) { return f.stmt + (f.cont ? w : 0) }
        return f.inner
    }

    mutating func softIndent() -> Int {
        let k = frames.count - 1
        if UMR.isBlockish(frames[k].role) {
            frames[k].cont = true
            return frames[k].stmt + w
        }
        return frames[k].multiline ? frames[k].inner + w : frames[k].inner
    }

    func tokIsExprEnd(_ i: Int) -> Bool { i >= 0 && toks[i].flags & UMF.exprEnd != 0 }

    // MARK: spacing

    func isSpacedOperator(_ t: UMTok) -> Bool {
        switch t.type {
        case UMT.star: return t.role != UMR.genStar
        case UMT.plus, UMT.minus: return t.role == UMR.binary
        case 0x3C, 0x3E, 0x25, 0x26, 0x7C, 0x5E, UMT.slash: return true   // < > % & | ^ /
        case UMT.le, UMT.ge, UMT.eq, UMT.neq, UMT.strictEq, UMT.strictNeq, UMT.land, UMT.lor, UMT.dqm,
             UMT.shl, UMT.sar, UMT.shr, UMT.pow, UMT.arrow:
            return true
        default: return UMT.isAssignOp(t.type)
        }
    }

    func wantSpace(_ pi: Int, _ i: Int) -> Bool {
        let p = toks[pi], t = toks[i]
        let P = p.type, TT = t.type
        if TT == UMT.comma || TT == UMT.semi || TT == UMT.rparen || TT == UMT.rbrack { return false }
        if TT == UMT.dot || TT == UMT.optChain { return false }
        if P == UMT.dot || P == UMT.optChain || P == UMT.lparen || P == UMT.lbrack || P == UMT.ellipsis
            || P == UMT.bang || P == UMT.tilde || P == UMT.at || P == UMT.privateName && TT == UMT.lparen { return false }
        if (P == UMT.plus || P == UMT.minus || P == UMT.inc || P == UMT.dec) && p.role == UMR.unary { return false }
        if (TT == UMT.inc || TT == UMT.dec) && t.role == UMR.postfix { return false }
        if TT == UMT.template && t.flags & UMF.tmplStart == 0 { return false }   // `}` of `${…}`
        if P == UMT.template && p.flags & UMF.tmplOpen != 0 { return false }      // after `${`
        if TT == UMT.colon { return t.role == UMR.ternaryColon }
        if P == UMT.colon { return true }
        if isSpacedOperator(t) || isSpacedOperator(p) { return true }
        if TT == UMT.question || P == UMT.question { return true }
        if P == UMT.comma { return true }
        if P == UMT.star && p.role == UMR.genStar {
            var k = pi - 1
            while k >= 0, toks[k].type >= UMT.commentLine { k -= 1 }
            return k >= 0 && (toks[k].type == UMT.function_ || toks[k].type == UMT.yield_)
        }
        if TT == UMT.star && t.role == UMR.genStar { return !(P == UMT.function_ || P == UMT.yield_) }
        if TT == UMT.lparen {
            if UMT.isKeyword(P) && !UMT.isValueKeyword(P) && P != UMT.import_ { return true }
            if P == UMT.ident && isText(p, "async"), t.match >= 0, Int(t.match) + 1 < toks.count {
                var k = Int(t.match) + 1
                while k < toks.count, toks[k].type >= UMT.commentLine { k += 1 }
                return k < toks.count && toks[k].type == UMT.arrow
            }
            return false
        }
        if TT == UMT.lbrack {
            if tokIsExprEnd(pi) { return false }
            return UMT.isKeyword(P) && !UMT.isValueKeyword(P) || (P == UMT.ident && p.flags & UMF.key != 0)
        }
        if TT == UMT.template {   // a template head
            if tokIsExprEnd(pi) { return false }
            return UMT.isKeyword(P) && !UMT.isValueKeyword(P)
        }
        if TT == UMT.lbrace { return true }
        if UMT.isKeyword(P) && !UMT.isValueKeyword(P) { return true }
        if P == UMT.rparen || P == UMT.rbrace || P == UMT.rbrack || tokIsExprEnd(pi) {
            switch TT {
            case UMT.ident, UMT.number, UMT.string, UMT.regexp, UMT.privateName, UMT.bang, UMT.tilde, UMT.ellipsis,
                 UMT.plus, UMT.minus, UMT.inc, UMT.dec, UMT.at:
                return true
            default:
                return UMT.isKeyword(TT)
            }
        }
        return false
    }

    /// Bytes that would fuse with the next token without a separator.
    func needsGlueSpace(_ t: UMTok) -> Bool {
        guard let last = out.last, last != 0x20, last != 0x0A else { return false }
        let first = src[Int(t.start)]
        @inline(__always) func identish(_ c: UInt8) -> Bool {
            (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39)
                || c == 0x24 || c == 0x5F || c == 0x5C || c >= 0x80
        }
        if identish(last) && (identish(first) || first == 0x23) { return true }
        if (last == 0x2B && first == 0x2B) || (last == 0x2D && first == 0x2D) { return true }
        if last == 0x2F && (first == 0x2F || first == 0x2A) { return true }
        if last == 0x3C && first == 0x21 { return true }                      // <!--
        if first == 0x3E && out.count >= 2 && last == 0x2D && out[out.count - 2] == 0x2D { return true }  // -->
        if last == 0x3F && first == 0x2E && t.len > 1 && src[Int(t.start) + 1] >= 0x30 && src[Int(t.start) + 1] <= 0x39 { return true }
        if first == 0x2E && t.type != UMT.number {
            // `1 .toString()`: a digits-only number followed by `.`
            var k = out.count - 1, digitsOnly = true, sawDigit = false
            while k >= 0 {
                let c = out[k]
                if c >= 0x30 && c <= 0x39 { sawDigit = true; k -= 1; continue }
                if c == 0x5F { k -= 1; continue }
                if identish(c) || c == 0x2E { digitsOnly = false }
                break
            }
            if sawDigit && digitsOnly { return true }
        }
        if t.type == UMT.number && first == 0x2E && last == 0x2E { return true }
        return false
    }

    // MARK: ASI

    func canEndStatement(_ pi: Int) -> Bool {
        if tokIsExprEnd(pi) { return true }
        let P = toks[pi].type
        return P == UMT.return_ || P == UMT.break_ || P == UMT.continue_ || P == UMT.yield_
            || P == UMT.debugger_ || P == UMT.throw_ || P == UMT.let_
    }

    func startsStatement(_ pi: Int, _ i: Int) -> Bool {
        let t = toks[i]
        switch t.type {
        case UMT.ident, UMT.number, UMT.string, UMT.regexp, UMT.privateName, UMT.lbrace, UMT.bang, UMT.tilde, UMT.at:
            return true
        case UMT.lparen, UMT.lbrack: return !tokIsExprEnd(pi)
        case UMT.template: return t.flags & UMF.tmplStart != 0 && !tokIsExprEnd(pi)
        case UMT.plus, UMT.minus, UMT.inc, UMT.dec: return t.role == UMR.unary
        default:
            return UMT.isKeyword(t.type) && t.type != UMT.in_ && t.type != UMT.instanceof_
        }
    }

    /// A newline the original did not have may not go between these tokens.
    func newlineForbidden(_ pi: Int, _ i: Int) -> Bool {
        let p = toks[pi], t = toks[i]
        if t.flags & UMF.nl != 0 { return false }
        if frames[frames.count - 1].role == UMR.forHeader { return true }
        switch p.type {
        case UMT.return_, UMT.throw_, UMT.break_, UMT.continue_, UMT.yield_:
            return !(t.type == UMT.semi || t.type == UMT.rbrace)
        case UMT.ident:
            if isText(p, "async") && (t.type == UMT.function_ || t.type == UMT.ident || t.type == UMT.lparen) { return true }
            if p.flags & UMF.key != 0 && t.flags & UMF.key != 0 { return true }   // `get x`, `static async *x`
        case UMT.static_:
            if t.flags & UMF.key != 0 { return true }
        default: break
        }
        if t.type == UMT.arrow { return true }
        if (t.type == UMT.inc || t.type == UMT.dec) && t.role == UMR.postfix { return true }
        if (t.type == UMT.lparen || t.type == UMT.lbrack || (t.type == UMT.template && t.flags & UMF.tmplStart != 0)) && tokIsExprEnd(pi) { return true }
        return false
    }

    // MARK: layout

    mutating func layout(_ pi: Int, _ i: Int) -> UMSep {
        let t = toks[i]
        let TT = t.type
        let k = frames.count - 1
        let f = frames[k]
        let isCloser = TT == UMT.rbrace || TT == UMT.rparen || TT == UMT.rbrack
        if isCloser && Int(t.match) == Int(f.open) && f.open >= 0 {
            if f.empty { return .none }
            if f.multiline { return .newline(f.close) }
            if f.inlineObj { return .space }
            return .none
        }
        guard pi >= 0 else { return .none }
        let p = toks[pi]
        let P = p.type
        if pi == Int(f.open) && (P == UMT.lbrace || P == UMT.lparen || P == UMT.lbrack) {
            if f.multiline { return .newline(UMR.isBlockish(f.role) ? f.stmt : f.inner) }
            if f.inlineObj { return .space }
            return .none
        }
        if t.role == UMR.caseKeyword && f.role == UMR.switchBody {
            frames[k].stmt = f.inner; frames[k].cont = false
            return .newline(f.inner)
        }
        if P == UMT.colon && p.role == UMR.caseColon {
            frames[k].stmt = f.inner + w; frames[k].cont = false
            return .newline(f.inner + w)
        }
        if P == UMT.semi {
            if f.role == UMR.forHeader { return (TT == UMT.semi || TT == UMT.rparen) ? .none : .space }
            if UMR.isBlockish(f.role) {
                frames[k].cont = false; frames[k].chain = false
                return .newline(f.stmt)
            }
            return .space
        }
        if P == UMT.rbrace && p.flags & UMF.exprEnd == 0 && UMR.isBlockish(p.role) {
            if TT == UMT.else_ || TT == UMT.catch_ || TT == UMT.finally_ { return .space }
            if TT == UMT.while_ && p.role == UMR.block && p.flags & UMF.aux != 0 { return .space }
            if !(TT == UMT.semi || TT == UMT.comma || TT == UMT.rparen || TT == UMT.rbrack || TT == UMT.dot || TT == UMT.optChain) {
                if UMR.isBlockish(f.role) {
                    frames[k].cont = false; frames[k].chain = false
                    return .newline(f.stmt)
                }
                return .newline(defaultIndent())
            }
        }
        if P == UMT.comma {
            frames[k].chain = false
            if f.multiline && !f.fill && !UMR.isBlockish(f.role) { return .newline(f.inner) }
            if UMR.isBlockish(f.role) {
                // Declarations: one declarator per line. Sequence
                // expressions: only when the rest of the statement is long
                // (then every comma of it breaks).
                let h = Int(f.stmtHead)
                let decl = h >= 0 && (toks[h].type == UMT.var_ || toks[h].type == UMT.const_ || toks[h].type == UMT.let_)
                if decl || f.cont || restOfStatementExceeds(i, maxLen - col) {
                    frames[k].cont = true
                    return .newline(f.stmt + w)
                }
                return .space
            }
            if f.fill { return col > maxLen ? .newline(f.inner) : .space }
            if col > maxLen && f.role != UMR.forHeader && f.role != UMR.tmpl { return .newline(softIndent()) }
            return .space
        }
        if (TT == UMT.dot || TT == UMT.optChain) && P == UMT.rparen && f.role != UMR.forHeader && f.role != UMR.tmpl {
            var seg = 1
            if i + 1 < toks.count {
                var e = i + 1
                if e + 1 < toks.count, toks[e + 1].type == UMT.lparen, toks[e + 1].match > 0 {
                    // Arguments that hold a function body break inside it:
                    // only `.name(` counts.
                    e = toks[e + 1].flags & UMF.containsBlock != 0 ? e + 1 : Int(toks[e + 1].match)
                }
                seg = width(i, e)
            }
            if f.chain || col + seg > maxLen {
                frames[k].chain = true
                if UMR.isBlockish(f.role) { frames[k].cont = true; return .newline(f.stmt + w) }
                return .newline(f.multiline ? f.inner + w : f.inner)
            }
        }
        if col > maxLen && f.role != UMR.forHeader && f.role != UMR.tmpl {
            if (p.role == UMR.binary || P == UMT.land || P == UMT.lor || P == UMT.dqm) && !(TT == UMT.lparen) {
                return .newline(softIndent())
            }
            if (TT == UMT.question && t.role == UMR.ternaryQ) || (TT == UMT.colon && t.role == UMR.ternaryColon) {
                return .newline(softIndent())
            }
        }
        if P == UMT.colon && p.role == UMR.labelColon { return .space }
        return wantSpace(pi, i) ? .space : .none
    }

    /// Whether the statement from token `i` to its end (`;` or the frame's
    /// closer at this level) is wider than `room`. Bracketed groups are
    /// skipped through their match; the scan stops as soon as it knows.
    func restOfStatementExceeds(_ i: Int, _ room: Int) -> Bool {
        if room <= 0 { return true }
        var k = i
        let n = toks.count
        while k < n {
            let t = toks[k]
            if t.type == UMT.semi || t.type == UMT.rbrace || t.type == UMT.rparen || t.type == UMT.rbrack { return false }
            if width(i, k) > room { return true }
            if (t.type == UMT.lbrace || t.type == UMT.lparen || t.type == UMT.lbrack) && t.match > Int32(k) {
                if t.flags & UMF.containsBlock != 0 { return false }   // a function body breaks the line anyway
                k = Int(t.match) + 1
                continue
            }
            k += 1
        }
        return false
    }

    // MARK: frames on emit

    mutating func pushFrame(_ i: Int) {
        let t = toks[i]
        var f = UMLFrame(role: t.role, open: Int32(i))
        let base = lineIndent
        f.inner = base + w
        f.close = base
        f.stmt = f.inner
        let m = Int(t.match)
        f.empty = m == i + 1
        switch t.role {
        case UMR.block, UMR.funcBody, UMR.arrowBody, UMR.classBody, UMR.switchBody:
            f.multiline = !f.empty && m > i
        case UMR.object:
            if !f.empty && m > i {
                let wd = width(i, m)
                f.multiline = t.flags & UMF.containsBlock != 0 || col + wd > maxLen
                f.inlineObj = !f.multiline
            }
        case UMR.array:
            if !f.empty && m > i {
                let wd = width(i, m)
                if t.flags & UMF.containsBlock != 0 { f.multiline = true }
                else if col + wd > maxLen { f.multiline = true; f.fill = true }
            }
        case UMR.call:
            // Short argument lists stay on the line even past the limit.
            if !f.empty && m > i && t.flags & UMF.containsBlock == 0 {
                let wd = width(i, m)
                f.multiline = col + wd > maxLen && wd > maxLen / 4
            }
        case UMR.params:
            if !f.empty && m > i && t.flags & UMF.containsBlock == 0 {
                f.multiline = width(i, m) > maxLen
            }
        default:
            break
        }
        if t.type == UMT.template { f.role = UMR.tmpl; f.empty = false; f.multiline = false }
        if (t.role == UMR.funcBody || t.role == UMR.arrowBody) && t.type == UMT.lbrace {
            let start: UInt32 = t.flags & UMF.head != 0 ? UInt32(out.count - Int(t.len)) : (heads.popLast() ?? UInt32(out.count - Int(t.len)))
            f.fnIndex = Int32(fnStart.count)
            fnStart.append(start)
            fnEnd.append(UInt32(out.count))
            fnParent.append(openFns.last ?? -1)
            openFns.append(f.fnIndex)
        }
        frames.append(f)
    }

    mutating func run() {
        var prevSig = -1
        let count = toks.count
        var i = 0
        while i < count {
            let t = toks[i]
            if t.type >= UMT.commentLine {
                if keepComments { emitComment(t) }
                i += 1
                continue
            }
            var sep = layout(prevSig, i)
            let forcedNL = mustNL      // a line comment ends the line: always honoured
            if forcedNL {
                if case .newline = sep {} else { sep = .newline(defaultIndent()) }
                mustNL = false
            } else if prevSig >= 0, case .newline = sep, newlineForbidden(prevSig, i), !nlSinceSig {
                sep = .space
            }
            if prevSig >= 0, !nlSinceSig, t.flags & UMF.nl != 0, canEndStatement(prevSig), startsStatement(prevSig, i) {
                if case .newline = sep {} else {
                    let k = frames.count - 1
                    if UMR.isBlockish(frames[k].role) {
                        frames[k].cont = false
                        sep = .newline(frames[k].stmt)
                    } else {
                        sep = .newline(defaultIndent())
                    }
                }
            }
            if case .newline = sep, UMR.isBlockish(frames[frames.count - 1].role), !frames[frames.count - 1].cont {
                frames[frames.count - 1].stmtHead = Int32(i)
            } else if prevSig >= 0, Int(frames[frames.count - 1].open) == prevSig {
                frames[frames.count - 1].stmtHead = Int32(i)
            }
            switch sep {
            case .newline(let ind): newline(ind)
            case .space: space()
            case .none:
                if lastWasComment || needsGlueSpace(t) { space() }
            }

            // Closers pop before emitting (indent was decided above).
            let isCloser = (t.type == UMT.rbrace || t.type == UMT.rparen || t.type == UMT.rbrack) && t.match >= 0
            if t.flags & UMF.head != 0 && !(t.type == UMT.lbrace) {
                heads.append(UInt32(out.count))
            }
            emit(t)
            lastWasComment = false
            if isCloser, frames.count > 1, Int(frames[frames.count - 1].open) == Int(t.match) {
                let f = frames.removeLast()
                if f.fnIndex >= 0 {
                    fnEnd[Int(f.fnIndex)] = UInt32(out.count)
                    openFns.removeLast()
                }
            } else if t.type == UMT.template {
                if t.flags & UMF.tmplStart == 0, frames.count > 1, frames[frames.count - 1].role == UMR.tmpl {
                    frames.removeLast()
                }
                if t.flags & UMF.tmplOpen != 0 { pushFrame(i) }
            } else if (t.type == UMT.lbrace || t.type == UMT.lparen || t.type == UMT.lbrack) && t.match > Int32(i) {
                pushFrame(i)
            }
            nlSinceSig = false
            prevSig = i
            i += 1
        }
        if !atLineStart { out.append(0x0A) } else { out.removeSubrange(lineBegin ..< out.count) }
    }

    mutating func emitComment(_ c: UMTok) {
        let isHTMLClose = c.type == UMT.commentLine && src[Int(c.start)] == 0x2D
        if c.flags & UMF.nlDirect != 0 || mustNL || isHTMLClose {
            if !atLineStart { newline(defaultIndent()) }
        } else if !atLineStart {
            space()
        }
        mustNL = false
        emit(c)
        lastWasComment = true
        if c.type == UMT.commentLine { mustNL = true }
    }
}
