// ParseClass.swift — PARSE-08: classes (docs/JUST_PARSER.md §8 `parseClass`). Declaration / expression, heritage,
// the member loop (members: ParseClassMember.swift; method bodies: ParseClassFunc.swift), private-name declaration
// rules and the undeclared-private-name check at the end of the outermost class. JSC's texts throughout.
//
// The whole class (name, heritage, body) is strict code. A private name is a `privateName` node; a declaration is a
// member key, anything else a reference. References resolve when their class ends by scanning the arena range the
// class body created (node ids ascend in source order): declared names flag their reference nodes, the rest stay
// unflagged for the enclosing class, and the outermost class reports the first one left (JSC reports at the end of
// the outermost class too). Heritage nodes are outside the class's own private environment, as in the spec.

/// Flag on a `privateName` node: it is a declaration or was resolved by an enclosing class's names.
nonisolated enum PNF { static let resolved: UInt16 = 1 << 4 }

/// What a class body build keeps between members.
nonisolated struct ClassBuild {
    var classStart: UInt32 = 0
    var derived = false
    var memberCount: Int32 = 0
    var ctorIndex: Int32 = -1
    var ctorFunc: Int32 = -1
    /// Private names declared so far: atom -> `PrivKind` bits.
    var privates: [UInt32: UInt8] = [:]
}

/// Kinds a private name has been declared as (`ClassBuild.privates`).
nonisolated enum PrivKind {
    static let field: UInt8 = 1, method: UInt8 = 2, getter: UInt8 = 4, setter: UInt8 = 8, staticFlag: UInt8 = 16
}

nonisolated extension JustParser {
    /// Token `class`: a class declaration or expression (`classNode`). The heritage and body are strict code.
    func parseClass(start: UInt32, syntax: ClassSyntax) throws(JustParseError) -> NodeID {
        try checkStack()
        let savedStrict = strict
        setStrict(true)                                  // before the name token is lexed
        try next()                                       // `class`
        var cb = ClassBuild()
        cb.classStart = start
        var name: NodeID = 0
        if syntax == .declaration && tok == JT.lbrace { throw fail("Class statements must have a name.") }
        if !(syntax == .expression && tok == JT.kExtends) && !(tok == JT.lbrace && syntax == .expression) {
            name = try parseBindingIdentifier(.class)
        }
        var heritage: NodeID = 0
        if tok == JT.kExtends {
            try next()
            heritage = try parseLeftHandSide()
            cb.derived = true
        }
        if tok != JT.lbrace { throw unexpected("Expected opening '{' at the start of a class body") }
        classDepth += 1
        let bodyFirst = ast.nodes.count                  // private names below here belong to this class's environment
        try next()
        let mark = ast.listMark()
        while tok != JT.rbrace {
            if tok == JT.semicolon { try next(); continue }
            if tok == JT.eof { throw unexpected() }
            ast.listPush(try parseClassMember(&cb))
            cb.memberCount += 1
        }
        let members = ast.listEnd(mark)
        try resolvePrivateNames(from: bodyFirst, cb.privates)
        classDepth -= 1
        setStrict(savedStrict)                           // the token after `}` is lexed with the outer strictness
        try next()
        if cb.ctorFunc >= 0 {                            // a constructor's source text is the whole class
            ast.funcs[Int(cb.ctorFunc)].srcStart = start
            ast.funcs[Int(cb.ctorFunc)].srcEnd = prevEnd
        }
        return node(.classNode, start, op: syntax.rawValue, a: Int32(name), b: Int32(heritage),
                    c: members.start, d: members.count, e: cb.ctorIndex)
    }

    // MARK: Private names

    /// Record the declaration of private name `atom` (kind bits from `PrivKind`; `isStatic`) with JSC's duplicate rules:
    /// a getter + setter pair of the same staticness may share a name, nothing else may (JSC's own texts, including
    /// "Declared private setter" for a repeated getter, and silently accepting more accessors after a complete pair).
    func declarePrivateName(_ cb: inout ClassBuild, atom: UInt32, kind: UInt8, isStatic: Bool, at offset: Int) throws(JustParseError) {
        let flag = isStatic ? PrivKind.staticFlag : 0
        guard let old = cb.privates[atom] else { cb.privates[atom] = kind | flag; return }
        if kind == PrivKind.field { throw fail("Cannot declare private field twice.", at: offset) }
        if kind == PrivKind.method { throw fail("Cannot declare private method twice.", at: offset) }
        let have = old & (PrivKind.getter | PrivKind.setter)
        if old & (PrivKind.field | PrivKind.method) != 0 || have == kind || have == 0 {
            throw fail("Declared private setter with an already used name.", at: offset)
        }
        if have == PrivKind.getter | PrivKind.setter { return }
        if (old & PrivKind.staticFlag) != flag {
            let what = kind == PrivKind.getter ? "getter" : "setter", other = kind == PrivKind.getter ? "setter" : "getter"
            throw fail(isStatic
                ? "Cannot declare a private static \(what) if there is a non-static private \(other) with used name."
                : "Cannot declare a private non-static \(what) if there is a static private \(other) with used name.", at: offset)
        }
        cb.privates[atom] = old | kind
    }

    /// End of a class: references in [from, count) to names this class declares are resolved; at the outermost class
    /// the first one left over is JSC's `Cannot reference undeclared private names: "#x"` (direct-eval names allowed).
    func resolvePrivateNames(from: Int, _ declared: [UInt32: UInt8]) throws(JustParseError) {
        let outermost = classDepth == 1
        if declared.isEmpty && !outermost { return }
        let base = ast.nodes.base
        for i in from..<ast.nodes.count where base[i].kind == .privateName && base[i].flags & PNF.resolved == 0 {
            let atom = UInt32(bitPattern: base[i].a)
            if declared[atom] != nil { base[i].flags |= PNF.resolved; continue }
            if outermost && !options.evalPrivateNames.contains(atom) { throw undeclaredPrivateName(NodeID(i)) }
        }
    }

    /// The first `privateName` reference in the whole AST that no class declares (nil if none). For a script or
    /// module whose top level (outside any class) uses `this.#x`; direct-eval names are allowed.
    func firstUndeclaredPrivateName() -> NodeID? {
        let base = ast.nodes.base
        for i in 1..<max(1, ast.nodes.count) where base[i].kind == .privateName && base[i].flags & PNF.resolved == 0 {
            if !options.evalPrivateNames.contains(UInt32(bitPattern: base[i].a)) { return NodeID(i) }
        }
        return nil
    }

    @inline(never)
    func undeclaredPrivateName(_ id: NodeID) -> JustParseError {
        fail("Cannot reference undeclared private names: \"\(text(id))\"", at: Int(ast[id].start))
    }
}
