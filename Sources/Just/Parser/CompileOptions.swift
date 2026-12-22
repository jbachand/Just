// CompileOptions.swift — PARSE-00: what a compile is asked to do (`JustCompileOptions`), how it fails
// (`JustParseError`) and offset → line/column (`JustLineMap`). FROZEN for PARSE-02..13 (append fields only).
//
// Every front-end function throws `JustParseError` with Swift typed throws (`throws(JustParseError)`): no
// existential box, no allocation on the success path. The first error ends the parse (no error recovery, no
// "speculation depth" suppression: a speculative parse is `save()` + `do/catch` + `restore()`).

/// The kind of failure a compile reports. Messages are JavaScriptCore's text (D37), the location is separate.
nonisolated enum JustParseErrorKind: UInt8 {
    case syntax = 0          // SyntaxError
    case range               // RangeError "Maximum call stack size exceeded." (nesting beyond the native stack budget)
    case limit               // compile limits (`maxNodes`): reported as SyntaxError "Out of memory"-style by the driver
}

nonisolated struct JustParseError: Error, CustomStringConvertible {
    var kind: JustParseErrorKind = .syntax
    /// The bare message (JSC wording, no location): "Unexpected token '}'".
    var message: String
    /// Byte offset of the offending token / character in the source.
    var offset: Int
    /// 1-based line and column (column in UTF-16 units from the line start), filled by `JustLineMap`.
    var line: Int = 0
    var column: Int = 0

    init(_ message: String, offset: Int, kind: JustParseErrorKind = .syntax) {
        self.message = message; self.offset = offset; self.kind = kind
    }
    var description: String { line > 0 ? "\(line):\(column): \(message)" : message }
}

/// Byte offset → (line, column) over a source, built lazily on the first query (cold path: errors, positions,
/// Error.stack). Line terminators: LF, CR, CRLF, LS, PS (D39: positions are offsets; lines are derived).
nonisolated struct JustLineMap {
    private var starts: [Int] = []
    let source: UnsafeBufferPointer<UInt8>
    init(_ source: UnsafeBufferPointer<UInt8>) { self.source = source }

    private mutating func build() {
        starts = [0]
        var i = 0
        let n = source.count
        while i < n {
            let c = source[i]
            if c == 0x0A { starts.append(i + 1) }
            else if c == 0x0D { if i + 1 < n && source[i + 1] == 0x0A { i += 1 }; starts.append(i + 1) }
            else if c == 0xE2 && i + 2 < n && source[i + 1] == 0x80 && (source[i + 2] == 0xA8 || source[i + 2] == 0xA9) {
                i += 2; starts.append(i + 1)
            }
            i += 1
        }
    }

    /// 1-based line and UTF-16 column of `offset`, plus `base` line/column (inline `<script>` offsets).
    mutating func lineColumn(_ offset: Int, baseLine: Int = 1, baseColumn: Int = 1) -> (line: Int, column: Int) {
        if starts.isEmpty { build() }
        let off = max(0, min(offset, source.count))
        var lo = 0, hi = starts.count - 1
        while lo < hi { let mid = (lo + hi + 1) >> 1; if starts[mid] <= off { lo = mid } else { hi = mid - 1 } }
        var col = 0, i = starts[lo]
        while i < off {
            let c = source[i]
            let len = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4
            col += len == 4 ? 2 : 1
            i += len
        }
        return (lo + baseLine, (lo == 0 ? baseColumn : 1) + col)
    }

    mutating func locate(_ e: inout JustParseError, baseLine: Int = 1, baseColumn: Int = 1) {
        let (l, c) = lineColumn(e.offset, baseLine: baseLine, baseColumn: baseColumn)
        e.line = l; e.column = c
    }
}

/// What to compile and how. Plain value, passed by the driver (PARSE-22) to the lexer and parser.
nonisolated struct JustCompileOptions {
    var kind: ProgramKind = .script
    /// Start in strict mode (a strict caller's direct eval; `Function` bodies are sloppy unless they say so).
    var strict = false
    /// Annex B HTML-like comments (`<!--`, `-->`); always off for modules.
    var allowHTMLComments = true
    /// Source position of byte 0 (an inline `<script>` in an HTML page starts mid-file).
    var baseLine = 1
    var baseColumn = 1
    /// Lazy compile (PARSE-13, D69): functions whose body is at least `lazyMinBytes` are preparsed only.
    /// Wave 1 ships eager (false).
    var lazy = false
    var lazyMinBytes = 128
    /// Node cap (replaces JeffJS `maxBytecodeSize`); exceeding it is a `.limit` error.
    var maxNodes = 50_000_000
    /// Native stack bytes the recursive-descent parser and AST walkers may use before reporting `.range`.
    var maxStackBytes = 512 * 1024

    // Direct eval context (ProgramKind.eval): what the enclosing code allows (ES §19.2.1.1 PerformEval).
    var evalInFunction = false          // new.target allowed
    var evalInMethod = false            // super.x allowed
    var evalInDerivedConstructor = false // super() allowed
    var evalInClassFieldInit = false    // `arguments` is a SyntaxError
    /// Private names visible to a direct eval inside a class body (atoms of "#x").
    var evalPrivateNames: [JustAtom] = []

    /// `Function(p1, p2, body)`: the parameter text and body are parsed separately (CreateDynamicFunction).
    var functionAsync = false
    var functionGenerator = false

    var isModule: Bool { kind == .module }
    /// Strict from the start: modules, or `strict`.
    var startsStrict: Bool { strict || kind == .module }
}
