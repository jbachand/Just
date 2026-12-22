// Token.swift — PARSE-00: the token contract of Just's front end (docs/JUST_PARSER.md §2). FROZEN for PARSE-02..13:
// append only (new token types after `JT.kAccessor`, new flag bits in the unused high bits), never renumber.
//
// Token types are an Int namespace in JeffJS/QuickJS `JSTokenType` order (D66): a one-character punctuator is its
// ASCII code (< 128), everything else is >= 128. Range checks depend on the order (`isAssignOp`, `isKeyword`,
// `isStrictReserved`), and so does the ported JeffJS parser logic, so the numbers are JeffJS's exactly.
// A token is a plain value: its text is a byte span of the source, its payload an atom, a double or a `JustLit`
// (a source span or a span of the literal arena). No Swift String, Character or Array on a token.

/// Token types (JeffJS `JSTokenType` numbers).
nonisolated enum JT {
    // One-character punctuators: the ASCII code. (`#`, `@`, `\` are never produced: the lexer reports them.)
    static let bang = 0x21, percent = 0x25, amp = 0x26, lparen = 0x28, rparen = 0x29, star = 0x2A, plus = 0x2B
    static let comma = 0x2C, minus = 0x2D, dot = 0x2E, slash = 0x2F, colon = 0x3A, semicolon = 0x3B, lt = 0x3C
    static let assign = 0x3D, gt = 0x3E, question = 0x3F, lbracket = 0x5B, rbracket = 0x5D, caret = 0x5E
    static let lbrace = 0x7B, pipe = 0x7C, rbrace = 0x7D, tilde = 0x7E

    static let number = 128          // value: token.num; bigint: flag .bigint, digits = token span
    static let string = 129          // value: token.lit
    static let template = 130        // one template part: cooked token.lit (kind .none when invalid), raw = span
    static let ident = 131           // token.atom; flags .escaped, token.aux = keyword it spells (escaped only)
    static let regexp = 132          // body = [start+1, aux), flags = [aux+1, end)
    static let divAssign = 133       // /=
    static let lineNum = 134         // unused (JeffJS numbering kept)
    static let privateName = 135     // token.atom = atom of "#name" (the '#' is part of the name)
    static let eof = 136

    // Multi-character operators.
    static let shlAssign = 137, sarAssign = 138, shrAssign = 139, mulAssign = 140, modAssign = 141, powAssign = 142
    static let addAssign = 143, subAssign = 144, andAssign = 145, orAssign = 146, xorAssign = 147
    static let landAssign = 148, lorAssign = 149, nullishAssign = 150
    static let shl = 151, sar = 152, shr = 153, pow = 154, land = 155, lor = 156, inc = 157, dec = 158
    static let eq = 159, neq = 160, strictEq = 161, strictNeq = 162, le = 163, ge = 164
    static let arrow = 165, ellipsis = 166, nullish = 167, optionalChain = 168

    // Keywords (QuickJS keyword-atom order). kNull...kSuper are always reserved; kImplements...kYield are
    // reserved in strict code (kLet, kStatic, kYield as identifiers in sloppy code); kAwait is reserved in
    // modules and async functions. kOf and kAccessor are never produced (`of`, `accessor` lex as identifiers).
    static let kNull = 169, kFalse = 170, kTrue = 171, kIf = 172, kElse = 173, kReturn = 174, kVar = 175
    static let kThis = 176, kDelete = 177, kVoid = 178, kTypeof = 179, kNew = 180, kIn = 181, kInstanceof = 182
    static let kDo = 183, kWhile = 184, kFor = 185, kBreak = 186, kContinue = 187, kSwitch = 188, kCase = 189
    static let kDefault = 190, kThrow = 191, kTry = 192, kCatch = 193, kFinally = 194, kFunction = 195
    static let kDebugger = 196, kWith = 197, kClass = 198, kConst = 199, kEnum = 200, kExport = 201
    static let kExtends = 202, kImport = 203, kSuper = 204
    static let kImplements = 205, kInterface = 206, kLet = 207, kPackage = 208, kPrivate = 209, kProtected = 210
    static let kPublic = 211, kStatic = 212, kYield = 213, kAwait = 214, kOf = 215, kAccessor = 216

    static let count = 217
    static let firstKeyword = kNull, lastKeyword = kAccessor

    @inline(__always) static func isAssignOp(_ t: Int) -> Bool { t == assign || (t >= shlAssign && t <= nullishAssign) || t == divAssign }
    /// Any keyword token (an IdentifierName: valid as a property name, `o.class`, `{if: 1}`).
    @inline(__always) static func isKeyword(_ t: Int) -> Bool { t >= kNull && t <= kAccessor }
    /// An IdentifierName token: an identifier or any keyword.
    @inline(__always) static func isIdentifierName(_ t: Int) -> Bool { t == ident || (t >= kNull && t <= kAccessor) }
    /// Always-reserved words (`null` ... `super`): never a binding or reference.
    @inline(__always) static func isReserved(_ t: Int) -> Bool { t >= kNull && t <= kSuper }
    /// Reserved only in strict code: implements interface let package private protected public static yield.
    @inline(__always) static func isStrictReserved(_ t: Int) -> Bool { t >= kImplements && t <= kYield }

    /// The source spelling of a punctuator or keyword ("" for literal / name tokens).
    static func spelling(_ t: Int) -> String {
        if t > 0 && t < 128 { return String(UnicodeScalar(UInt8(t))) }
        guard t >= divAssign && t < count else { return "" }
        return justTokenSpellings[t - divAssign]
    }

    /// JeffJS `tokenTypeName`: "'+='", "identifier", "end of input" (engine diagnostics, not JSC messages).
    static func name(_ t: Int) -> String {
        switch t {
        case number: return "number"
        case string: return "string"
        case template: return "template"
        case ident: return "identifier"
        case regexp: return "regexp"
        case privateName: return "private name"
        case eof: return "end of input"
        case lineNum: return "line number"
        default:
            let s = spelling(t)
            return s.isEmpty ? "token(\(t))" : "'\(s)'"
        }
    }
}

/// Spellings of tokens `JT.divAssign` ..< `JT.count`, indexed by `t - JT.divAssign`.
nonisolated let justTokenSpellings: [String] = [
    "/=", "", "", "",                                                   // 133 divAssign, lineNum, privateName, eof
    "<<=", ">>=", ">>>=", "*=", "%=", "**=", "+=", "-=", "&=", "|=", "^=", "&&=", "||=", "??=",
    "<<", ">>", ">>>", "**", "&&", "||", "++", "--", "==", "!=", "===", "!==", "<=", ">=", "=>", "...", "??", "?.",
    "null", "false", "true", "if", "else", "return", "var", "this", "delete", "void", "typeof", "new", "in",
    "instanceof", "do", "while", "for", "break", "continue", "switch", "case", "default", "throw", "try", "catch",
    "finally", "function", "debugger", "with", "class", "const", "enum", "export", "extends", "import", "super",
    "implements", "interface", "let", "package", "private", "protected", "public", "static", "yield", "await",
    "of", "accessor",
]

/// JustToken.flags bits. Bits 12...15 are free (append only).
nonisolated enum JTF {
    /// A LineTerminator (or a multi-line comment containing one, or an HTML close comment) precedes the token (ASI,
    /// restricted productions: `return\n x`, `a\n++b`, `async\n function`, arrow `=>`).
    static let newlineBefore: UInt16 = 1 << 0
    /// Identifier / private name written with `\u` escapes (the atom is the decoded name). An escaped identifier
    /// is never a keyword token; `token.aux` holds the keyword token it spells (0 if none) for the parser's
    /// "Unexpected escaped characters in keyword token" checks, and contextual words (`async`, `of`, `get`, …)
    /// written with escapes are not contextual keywords.
    static let escaped: UInt16 = 1 << 1
    /// Number: BigInt literal (`10n`, `0x1fn`); the digits (with prefix and `_`) are the token span minus the `n`.
    static let bigint: UInt16 = 1 << 2
    /// Number: legacy octal (`017`) or leading-zero decimal (`08`, `09.5`) — errors in strict code (PARSE-10
    /// applies them retroactively when a "use strict" directive follows). String: contains a legacy octal escape
    /// or `\8` / `\9` (same retroactive rule: `function f(){ "\01"; "use strict" }`).
    static let legacyOctal: UInt16 = 1 << 3
    /// Template part ended with a backtick (NoSubstitutionTemplate or TemplateTail); else it ended with `${`.
    static let templateTail: UInt16 = 1 << 4
    /// Template part with an invalid escape: cooked is undefined (`lit.kind == .none`); `token.aux` is the escape's
    /// offset. An untagged template reports it (`JustLexer.templateEscapeError`), a tagged one does not.
    static let invalidEscape: UInt16 = 1 << 5
    /// String / template part whose cooked value differs from its source text (an escape or a line continuation,
    /// or CR normalisation in a template). A directive ("use strict") must have no escape: test this flag.
    static let hasEscape: UInt16 = 1 << 6
    /// Number written without '.', exponent or radix prefix (a DecimalIntegerLiteral).
    static let decimalInteger: UInt16 = 1 << 7
    /// Number whose value is an integer that fits Int32 (the compiler's `pushInt` fast path).
    static let int32: UInt16 = 1 << 8
    /// Token produced by `rescanTemplateContinuation` (a TemplateMiddle/TemplateTail, starts at the `}`).
    static let templateContinuation: UInt16 = 1 << 9
}

/// Where a string / template value lives. A literal without escapes is its own source text (no copy); a cooked
/// literal with escapes is UTF-16 code units in the literal arena (lone surrogates kept, D33).
nonisolated enum JustLitKind: UInt8 {
    /// No value: a template part with an invalid escape (cooked undefined).
    case none = 0
    /// `count` ASCII bytes of the source at `start` (Latin-1 fast path: `justNewStringLatin1`).
    case sourceASCII = 1
    /// `count` bytes of well-formed non-ASCII UTF-8 source at `start`.
    case sourceUTF8 = 2
    /// `count` UTF-16 code units of the literal arena at `start` (`JustLitArena.units`).
    case units16 = 3
}

/// A string value as spans, never copied until the compiler builds the constant (`JustLitArena.withUnits`).
nonisolated struct JustLit: Equatable {
    var start: UInt32 = 0
    var count: UInt32 = 0
    var kind: JustLitKind = .none
    static let none = JustLit()
}

/// One token. Plain value; the lexer overwrites `JustLexer.token` in place.
nonisolated struct JustToken {
    var type: Int = JT.eof
    var flags: UInt16 = 0
    /// Byte offsets of the token text in the source: [start, end).
    var start: UInt32 = 0
    var end: UInt32 = 0
    /// Identifier, private name or keyword: the interned atom (keywords too, so a keyword used as an
    /// IdentifierName needs no lookup).
    var atom: JustAtom = 0
    /// Escaped identifier: the keyword token it spells (or 0). RegExp: offset of the closing '/'.
    /// Template with JTF.invalidEscape: offset of the bad escape.
    var aux: UInt32 = 0
    /// Number value (a BigInt's value is built from its digits by the compiler).
    var num: Double = 0
    /// String / template cooked value.
    var lit: JustLit = .none

    @inline(__always) var newlineBefore: Bool { flags & JTF.newlineBefore != 0 }
    @inline(__always) var escaped: Bool { flags & JTF.escaped != 0 }
    @inline(__always) func has(_ f: UInt16) -> Bool { flags & f != 0 }
}
