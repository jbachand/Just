// AST.swift — PARSE-00: the AST arena contract (docs/JUST_PARSER.md §3). FROZEN for PARSE-02..13: new node kinds,
// operators and flag bits are APPENDED (never renumber, never change a kind's slot layout).
//
// D66: an arena of fixed-size 32-byte nodes addressed by `NodeID` (Int32 index). Every node has the byte span
// [start, end) of its source text. Operators are UInt8 enums, payloads are atoms, literal indices, list refs or
// child IDs in five Int32 slots `a b c d e`. A list (statements, arguments, elements, …) is a contiguous run of
// NodeIDs in `lists`, referenced by two slots (start, count). Functions have a side record (`ASTFunc`).
// Node 0 is the reserved "none" node: `NodeID` 0 means absent everywhere (zero-initialized slots are absent).
// The arena is a compile-time structure (a final class with raw buffers, no Swift Array, no per-node object).

/// Index of a node in `JustAST.nodes`. 0 = none.
typealias NodeID = Int32
nonisolated let astNone: NodeID = 0

/// Node kinds. The slot layout of each kind is in its comment ("L(a,b)" = list in slots a (start) b (count)).
/// `op` is the kind's operator / sub-kind enum, `flags` per-kind bits (bit 15 = NF.parenthesized for every kind).
nonisolated enum NK: UInt8 {
    case none = 0              // node 0 only

    // ── Program ──
    case program               // op ProgramKind; a = func index of the top-level ASTFunc (always 0)

    // ── Primary / literals ──
    case identifier            // a = atom; flags NF.escaped (span is the source text, escapes included)
    case privateName           // a = atom of "#name"
    case numberLit             // a,b = Double bit pattern lo,hi (ast.number(id)); flags NF.legacyOctal, NF.int32
    case bigintLit             // digits = span minus the trailing `n` (prefix and `_` included); compiler builds it
    case stringLit             // a = lit index (ast.lit(Int(a))); flags NF.hasEscape, NF.legacyOctal
    case templateLit           // untagged/tagged body: L(a,b) quasis (templateElement), L(c,d) expressions
    case templateElement       // a = cooked lit index, or -1 when the cooked value is undefined (invalid escape,
                               //   tagged only); raw text = span (between delimiters; CR/CRLF → LF at codegen);
                               //   flags NF.tail
    case regexpLit             // body = [start+1, a), flags = [a+1, end) (byte offsets); b = flag bits (RegExpFlags)
    case nullLit
    case boolLit               // op 0 false, 1 true
    case thisExpr
    case superExpr             // only as member object / call callee
    case newTarget             // new.target
    case importMeta            // import.meta

    // ── Compound expressions ──
    case arrayLit              // L(a,b) elements; element 0 = hole, `spread` nodes for ...x; flags NF.trailingComma
    case objectLit             // L(a,b) properties (`property` / `spread`)
    case property              // op PropKind; a = key (identifier / stringLit / numberLit / bigintLit / computed
                               //   expr / privateName in classes), b = value (expr, or `function` node for methods
                               //   and accessors; for .shorthand the identifier itself), c = CoverInitializedName
                               //   initializer (`{a = 1}`, valid only once reinterpreted as a pattern);
                               //   flags NF.computed
    case function              // a = func index (ast.funcs); op FuncSyntax
    case classNode             // op ClassSyntax; a = name identifier (0), b = heritage (0), L(c,d) members,
                               //   e = constructor member index in the list (-1 = none: default constructor)
    case classMember           // op MemberKind; a = key (identifier / stringLit / numberLit / privateName / computed),
                               //   b = value (`function` node for methods/accessors/constructor/static block; the
                               //   initializer expression for a field, 0 if none); flags NF.static, NF.computed
    case member                // a = object, b = property identifier or privateName node; flags NF.optional (`?.`)
    case index                 // a = object, b = key expression; flags NF.optional (`?.[`)
    case call                  // a = callee, L(b,c) arguments (`spread` for ...x); flags NF.optional (`?.(`)
    case newExpr               // a = callee, L(b,c) arguments; flags NF.hasArgs (`new X()` vs `new X`)
    case superCall             // L(b,c) arguments
    case importCall            // a = specifier, b = options (0); op 0 = import(), 1 = import.source(), 2 = defer
    case optionalChain         // a = the chain (the short-circuit boundary of `a?.b.c`: ESTree ChainExpression)
    case taggedTemplate        // a = tag, b = templateLit
    case unary                 // op UnOp; a = operand
    case update                // op UpdateOp; a = operand (target)
    case binary                // op BinOp; a = lhs, b = rhs  (`#x in o`: a = privateName)
    case logical               // op LogicalOp; a, b
    case conditional           // a = test, b = consequent, c = alternate
    case assign                // op AssignOp; a = target (expression, or a pattern after reinterpretation), b = value
    case sequence              // L(a,b) expressions
    case spread                // a = argument (arrays, calls, object literals)
    case yieldExpr             // a = argument (0); flags NF.delegate (`yield*`)
    case awaitExpr             // a = argument

    // ── Patterns (PARSE-07 reinterprets expressions into these; binding sites build them directly) ──
    case arrayPattern          // L(a,b) elements (0 = hole), last may be `rest`
    case objectPattern         // L(a,b) `patternProp` / `rest`
    case patternProp           // a = key (as property), b = target (pattern / identifier / member in assignment);
                               //   flags NF.computed, NF.shorthand
    case assignPattern         // a = target, b = default value  (`x = 1` in a pattern or parameter)
    case rest                  // a = target  (`...x` in a pattern or parameter list)

    // ── Statements ──
    case exprStmt              // a = expression; flags NF.directive (a directive-prologue string statement)
    case varDecl               // op VarKind; L(a,b) declarators
    case declarator            // a = target (identifier / pattern), b = initializer (0)
    case block                 // L(a,b) statements
    case empty
    case debugger
    case ifStmt                // a = test, b = consequent, c = alternate (0)
    case forStmt               // a = init (0 / varDecl / expression), b = test (0), c = update (0), d = body
    case forIn                 // a = left (varDecl with one declarator / pattern / target), b = right, c = body
    case forOf                 // as forIn; flags NF.await (`for await`)
    case whileStmt             // a = test, b = body
    case doWhile               // a = body, b = test
    case returnStmt            // a = argument (0)
    case throwStmt             // a = argument
    case breakStmt             // a = label atom (0 = none)
    case continueStmt          // a = label atom (0 = none)
    case labeled               // a = label atom, b = body
    case switchStmt            // a = discriminant, L(b,c) switchCase
    case switchCase            // a = test (0 = default), L(b,c) statements
    case tryStmt               // a = block, b = catchClause (0), c = finalizer block (0)
    case catchClause           // a = parameter (identifier / pattern, 0 = `catch {`), b = body block
    case withStmt              // a = object, b = body

    // ── Modules (PARSE-09) ──
    case importDecl            // a = source stringLit, L(b,c) importSpecifier, L(d,e) importAttribute;
                               //   op 0 normal, 1 `import source`, 2 `import defer`
    case importSpecifier       // op ImportKind; a = imported name (identifier / stringLit; 0 for default/namespace),
                               //   b = local binding identifier
    case exportNamed           // a = declaration (0), L(b,c) exportSpecifier, d = source stringLit (0)
    case exportSpecifier       // a = local (identifier, or stringLit when re-exporting), b = exported (identifier /
                               //   stringLit)
    case exportDefault         // a = expression / function / classNode
    case exportAll             // a = source stringLit, b = exported name (0 for `export *`), L(c,d) importAttribute
    case importAttribute       // a = key (identifier / stringLit), b = value stringLit

    static let count = 74      // number of kinds (raw values 0 ..< count); raise it when appending a kind
}

/// Per-kind flag bits (`ASTNode.flags`). Meanings depend on the kind; bit 15 is global.
nonisolated enum NF {
    static let parenthesized: UInt16 = 1 << 15   // any expression written inside ( ) (cover grammar, `(a) = 1`,
                                                 // `(a, b) =>` is not this: arrows are parsed directly)
    static let escaped: UInt16 = 1 << 0          // identifier
    static let legacyOctal: UInt16 = 1 << 1      // numberLit, stringLit (JTF.legacyOctal)
    static let int32: UInt16 = 1 << 2            // numberLit: value is an Int32
    static let hasEscape: UInt16 = 1 << 3        // stringLit (JTF.hasEscape)
    static let tail: UInt16 = 1 << 0             // templateElement
    static let trailingComma: UInt16 = 1 << 4    // arrayLit (`[a, ]`: length), call args, sequence (own bit: optional is bit 0)
    static let asyncArrowCover: UInt16 = 1 << 5   // call of bare async with no line terminator before (
    static let computed: UInt16 = 1 << 1         // property, classMember, patternProp
    static let shorthand: UInt16 = 1 << 2        // patternProp
    static let `static`: UInt16 = 1 << 3         // classMember
    static let optional: UInt16 = 1 << 0         // member, index, call (`?.`)
    static let hasArgs: UInt16 = 1 << 1          // new
    static let delegate: UInt16 = 1 << 0         // yield*
    static let `await`: UInt16 = 1 << 0          // forOf
    static let directive: UInt16 = 1 << 0        // exprStmt
}

nonisolated enum ProgramKind: UInt8 { case script = 0, module, eval, functionBody }
nonisolated enum PropKind: UInt8 { case initField = 0, shorthand, method, getter, setter }
nonisolated enum FuncSyntax: UInt8 { case declaration = 0, expression, arrow, method, getter, setter, constructor,
                                     fieldInit, staticBlock }
nonisolated enum ClassSyntax: UInt8 { case declaration = 0, expression }
nonisolated enum MemberKind: UInt8 { case method = 0, getter, setter, field, constructor, staticBlock, accessor }
nonisolated enum VarKind: UInt8 { case `var` = 0, `let`, const, using, awaitUsing }
nonisolated enum ImportKind: UInt8 { case named = 0, `default`, namespace }
nonisolated enum UnOp: UInt8 { case neg = 0, plus, not, bitNot, typeof, void, delete }
nonisolated enum UpdateOp: UInt8 { case preInc = 0, preDec, postInc, postDec }
nonisolated enum LogicalOp: UInt8 { case and = 0, or, nullish }
nonisolated enum BinOp: UInt8 {
    case add = 0, sub, mul, div, mod, pow, shl, sar, shr, bitAnd, bitOr, bitXor
    case eq, neq, strictEq, strictNeq, lt, gt, le, ge, instanceof, `in`
    /// The binary operator of a token, or nil (`&&`, `||`, `??` are LogicalOp).
    static func of(token t: Int) -> BinOp? {
        switch t {
        case JT.plus: return .add
        case JT.minus: return .sub
        case JT.star: return .mul
        case JT.slash: return .div
        case JT.percent: return .mod
        case JT.pow: return .pow
        case JT.shl: return .shl
        case JT.sar: return .sar
        case JT.shr: return .shr
        case JT.amp: return .bitAnd
        case JT.pipe: return .bitOr
        case JT.caret: return .bitXor
        case JT.eq: return .eq
        case JT.neq: return .neq
        case JT.strictEq: return .strictEq
        case JT.strictNeq: return .strictNeq
        case JT.lt: return .lt
        case JT.gt: return .gt
        case JT.le: return .le
        case JT.ge: return .ge
        case JT.kInstanceof: return .instanceof
        case JT.kIn: return .in
        default: return nil
        }
    }
}
/// `assign` is plain `=`; the compound forms map 1:1 onto BinOp / LogicalOp (`compoundBinOp`, `compoundLogicalOp`).
nonisolated enum AssignOp: UInt8 {
    case assign = 0, add, sub, mul, div, mod, pow, shl, sar, shr, bitAnd, bitOr, bitXor, and, or, nullish
    static func of(token t: Int) -> AssignOp? {
        switch t {
        case JT.assign: return .assign
        case JT.addAssign: return .add
        case JT.subAssign: return .sub
        case JT.mulAssign: return .mul
        case JT.divAssign: return .div
        case JT.modAssign: return .mod
        case JT.powAssign: return .pow
        case JT.shlAssign: return .shl
        case JT.sarAssign: return .sar
        case JT.shrAssign: return .shr
        case JT.andAssign: return .bitAnd
        case JT.orAssign: return .bitOr
        case JT.xorAssign: return .bitXor
        case JT.landAssign: return .and
        case JT.lorAssign: return .or
        case JT.nullishAssign: return .nullish
        default: return nil
        }
    }
    var compoundBinOp: BinOp? { rawValue >= 1 && rawValue <= 12 ? BinOp(rawValue: rawValue - 1) : nil }
    var compoundLogicalOp: LogicalOp? { rawValue >= 13 ? LogicalOp(rawValue: rawValue - 13) : nil }
}
/// regexpLit slot b: one bit per flag letter.
nonisolated enum RegExpFlagBits {
    static let d: Int32 = 1, g: Int32 = 2, i: Int32 = 4, m: Int32 = 8, s: Int32 = 16, u: Int32 = 32, v: Int32 = 64, y: Int32 = 128
}

/// One node: 32 bytes.
nonisolated struct ASTNode {
    var kind: NK = .none
    var op: UInt8 = 0
    var flags: UInt16 = 0
    var start: UInt32 = 0
    var end: UInt32 = 0
    var a: Int32 = 0, b: Int32 = 0, c: Int32 = 0, d: Int32 = 0, e: Int32 = 0
}

/// A list's location in `JustAST.lists`.
nonisolated struct ASTList: Equatable { var start: Int32 = 0; var count: Int32 = 0 }

/// Function record flag bits (`ASTFunc.flags`).
nonisolated enum FF {
    static let arrow: UInt32 = 1 << 0
    static let async: UInt32 = 1 << 1
    static let generator: UInt32 = 1 << 2
    static let method: UInt32 = 1 << 3            // object/class method, accessor or constructor (HomeObject)
    static let getter: UInt32 = 1 << 4
    static let setter: UInt32 = 1 << 5
    static let classConstructor: UInt32 = 1 << 6
    static let derived: UInt32 = 1 << 7            // constructor of a class with `extends`
    static let `static`: UInt32 = 1 << 8           // static class member
    static let expressionBody: UInt32 = 1 << 9     // concise arrow: body list is one expression node
    static let strict: UInt32 = 1 << 10            // body is strict (inherited, class body, or directive)
    static let useStrictDirective: UInt32 = 1 << 11 // own "use strict" directive
    static let simpleParams: UInt32 = 1 << 12      // no defaults, rest or patterns
    static let hasParamExpressions: UInt32 = 1 << 13 // a default or computed key in the parameters
    static let usesArguments: UInt32 = 1 << 14     // `arguments` referenced (directly, or in a nested arrow)
    static let usesThis: UInt32 = 1 << 15          // `this` (directly, or in a nested arrow / direct eval)
    static let hasDirectEval: UInt32 = 1 << 16
    static let usesSuperProperty: UInt32 = 1 << 17
    static let usesSuperCall: UInt32 = 1 << 18
    static let isPIFE: UInt32 = 1 << 19            // parenthesized function expression (eager-compile hint)
    static let lazy: UInt32 = 1 << 20              // body preparsed only (PARSE-13): body list empty, bodyStart/End
    static let fieldInit: UInt32 = 1 << 21         // synthetic class-field initializer function
    static let staticBlock: UInt32 = 1 << 22
    static let named: UInt32 = 1 << 23             // function expression with its own name binding
    static let hasWith: UInt32 = 1 << 24
    static let duplicateParams: UInt32 = 1 << 25   // sloppy duplicate parameter names (`function f(a, a)`)
}

/// Side record of a function / arrow / method / accessor / class constructor / field initializer, and (index 0)
/// of the program itself.
nonisolated struct ASTFunc {
    var node: NodeID = 0                 // the `function` node (0 for the program record)
    var name: NodeID = 0                 // binding identifier (declarations, named expressions), else 0
    var params: ASTList = ASTList()      // identifier / assignPattern / arrayPattern / objectPattern / rest
    var body: ASTList = ASTList()        // statements (or one expression with FF.expressionBody)
    var flags: UInt32 = 0                // FF
    var kind: UInt8 = JustFnKind.normal  // JustFnKind (Runtime/Code.swift), set by the parser
    var syntax: UInt8 = 0                // FuncSyntax
    var length: UInt16 = 0               // ExpectedArgumentCount (params before the first default / rest)
    var srcStart: UInt32 = 0             // Function.prototype.toString span [srcStart, srcEnd)
    var srcEnd: UInt32 = 0
    var bodyStart: UInt32 = 0            // the body's `{` (or the expression start) ... end: lazy re-lex span
    var bodyEnd: UInt32 = 0
    var parent: Int32 = -1               // enclosing function record (-1 for the program)
    var scope: Int32 = -1                // PARSE-11: scope-analysis record
    var lazy: Int32 = -1                 // PARSE-13: preparse record
}

/// Growable POD buffer (raw memory, freed by its owner's deinit).
nonisolated struct JustPodVec<T> {
    private(set) var base: UnsafeMutablePointer<T>
    private(set) var count: Int = 0
    private(set) var capacity: Int

    init(capacity: Int) {
        self.capacity = max(capacity, 4)
        base = .allocate(capacity: self.capacity)
    }
    func free() { base.deallocate() }

    @inline(__always) mutating func append(_ v: T) {
        if count == capacity { grow(count + 1) }
        (base + count).initialize(to: v)
        count += 1
    }
    mutating func append(contentsOf p: UnsafePointer<T>, _ n: Int) {
        if count + n > capacity { grow(count + n) }
        (base + count).initialize(from: p, count: n)
        count += n
    }
    @inline(__always) mutating func removeLast(_ n: Int) { count -= n }
    @inline(__always) mutating func truncate(to n: Int) { if n < count { count = n } }
    @inline(__always) subscript(i: Int) -> T {
        get { base[i] }
        nonmutating set { base[i] = newValue }
    }
    mutating func grow(_ need: Int) {
        var c = capacity * 2
        while c < need { c *= 2 }
        let nb = UnsafeMutablePointer<T>.allocate(capacity: c)
        nb.moveInitialize(from: base, count: count)
        base.deallocate()
        base = nb
        capacity = c
    }
    var bytes: Int { capacity * MemoryLayout<T>.stride }
}

/// Cooked string storage shared by the lexer (writer) and the AST (owner): UTF-16 code units of every literal whose
/// value is not its own source text.
nonisolated final class JustLitArena {
    var units = JustPodVec<UInt16>(capacity: 256)
    init() {}
    deinit { units.free() }
}

/// The arena. One per compile (script, module, eval, Function body, lazy function body).
nonisolated final class JustAST {
    /// The source bytes (borrowed; the caller keeps them alive as long as the AST: `JustSource` in an engine compile).
    let source: UnsafeBufferPointer<UInt8>
    var nodes = JustPodVec<ASTNode>(capacity: 1024)
    var lists = JustPodVec<NodeID>(capacity: 1024)
    var funcs = JustPodVec<ASTFunc>(capacity: 32)
    var lits = JustPodVec<JustLit>(capacity: 128)
    let arena: JustLitArena
    /// Scratch stack for building lists (`listMark` / `listPush` / `listEnd`).
    private var scratch = JustPodVec<NodeID>(capacity: 256)
    var root: NodeID = 0
    /// PARSE-13: the records of function bodies the preparser dropped (nil: none / eager compile).
    var lazy: JustLazyTable? = nil

    init(source: UnsafeBufferPointer<UInt8>, arena: JustLitArena = JustLitArena()) {
        self.source = source
        self.arena = arena
        nodes.append(ASTNode())                     // node 0 = none
    }
    deinit { nodes.free(); lists.free(); funcs.free(); lits.free(); scratch.free() }

    var nodeCount: Int { nodes.count - 1 }
    /// Arena bytes in use (capacity), for `--stats` and the memory budget.
    var bytes: Int { nodes.bytes + lists.bytes + funcs.bytes + lits.bytes + arena.units.bytes }

    // MARK: Building

    @inline(__always)
    func add(_ kind: NK, start: UInt32, end: UInt32, op: UInt8 = 0, flags: UInt16 = 0,
             a: Int32 = 0, b: Int32 = 0, c: Int32 = 0, d: Int32 = 0, e: Int32 = 0) -> NodeID {
        let id = NodeID(nodes.count)
        nodes.append(ASTNode(kind: kind, op: op, flags: flags, start: start, end: end, a: a, b: b, c: c, d: d, e: e))
        return id
    }
    @inline(__always) subscript(id: NodeID) -> ASTNode {
        get { nodes[Int(id)] }
        set { nodes[Int(id)] = newValue }
    }
    @inline(__always) func kind(_ id: NodeID) -> NK { nodes.base[Int(id)].kind }

    /// Begin a list: returns the mark to pass to `listEnd`. Lists nest (a stack).
    @inline(__always) func listMark() -> Int { scratch.count }
    @inline(__always) func listPush(_ id: NodeID) { scratch.append(id) }
    /// Close the list opened at `mark`: copies its items to `lists` and pops them.
    func listEnd(_ mark: Int) -> ASTList {
        let n = scratch.count - mark
        let start = Int32(lists.count)
        if n > 0 { lists.append(contentsOf: scratch.base + mark, n); scratch.removeLast(n) }
        return ASTList(start: start, count: Int32(n))
    }
    /// A list as a buffer of NodeIDs (valid until the next list is added).
    @inline(__always) func items(_ l: ASTList) -> UnsafeBufferPointer<NodeID> {
        UnsafeBufferPointer(start: lists.base + Int(l.start), count: Int(l.count))
    }
    /// The list in slots (a, b) / (b, c) / (c, d) of a node.
    @inline(__always) func listAB(_ id: NodeID) -> ASTList { let n = nodes[Int(id)]; return ASTList(start: n.a, count: n.b) }
    @inline(__always) func listBC(_ id: NodeID) -> ASTList { let n = nodes[Int(id)]; return ASTList(start: n.b, count: n.c) }
    @inline(__always) func listCD(_ id: NodeID) -> ASTList { let n = nodes[Int(id)]; return ASTList(start: n.c, count: n.d) }
    @inline(__always) func listDE(_ id: NodeID) -> ASTList { let n = nodes[Int(id)]; return ASTList(start: n.d, count: n.e) }

    func addFunc(_ f: ASTFunc) -> Int32 { let i = Int32(funcs.count); funcs.append(f); return i }
    func addLit(_ l: JustLit) -> Int32 { let i = Int32(lits.count); lits.append(l); return i }
    @inline(__always) func lit(_ i: Int) -> JustLit { lits[i] }

    /// numberLit helpers: the value lives in slots a (low 32 bits) and b (high 32 bits).
    func addNumber(_ v: Double, start: UInt32, end: UInt32, flags: UInt16 = 0) -> NodeID {
        let bits = v.bitPattern
        return add(.numberLit, start: start, end: end, flags: flags,
                   a: Int32(bitPattern: UInt32(truncatingIfNeeded: bits)), b: Int32(bitPattern: UInt32(truncatingIfNeeded: bits >> 32)))
    }
    func number(_ id: NodeID) -> Double {
        let n = nodes[Int(id)]
        return Double(bitPattern: UInt64(UInt32(bitPattern: n.a)) | (UInt64(UInt32(bitPattern: n.b)) << 32))
    }

    // MARK: Reading

    /// The source text of a node (diagnostics, tests).
    func text(_ id: NodeID) -> String {
        let n = nodes[Int(id)]
        return justSourceText(source, Int(n.start), Int(n.end))
    }

    /// A literal's code units (copied out only by callers that need them: the compiler's constant builder).
    func litUnits(_ l: JustLit) -> [UInt16] {
        switch l.kind {
        case .none: return []
        case .sourceASCII: return (0..<Int(l.count)).map { UInt16(source[Int(l.start) + $0]) }
        case .sourceUTF8:
            let bytes = source.baseAddress! + Int(l.start)
            let count = Int(l.count)
            if count == 0 { return [] }
            return Array(unsafeUninitializedCapacity: count) { units, initialized in
                initialized = JustAtomTable.decodeUTF8(bytes, count, units.baseAddress!)
            }
        case .units16: return Array(UnsafeBufferPointer(start: arena.units.base + Int(l.start), count: Int(l.count)))
        }
    }
    /// A literal as a Swift String (cold: tests, diagnostics, `just --parse --dump`). Lone surrogates become U+FFFD.
    func litString(_ l: JustLit) -> String { String(decoding: litUnits(l), as: UTF16.self) }
}

/// Source bytes [s, e) as a String (cold path).
nonisolated func justSourceText(_ src: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> String {
    let s = max(0, min(s, src.count)), e = max(s, min(e, src.count))
    return String(decoding: UnsafeBufferPointer(rebasing: src[s..<e]), as: UTF8.self)
}
