// EarlyErrors.swift — PARSE-10: the early-error validator incl. Annex B (D70), one pass over the finished AST
// (docs/JUST_PARSER.md §8 hook `validateEarlyErrors`). Rules done here (the rest are inline in the parser):
//   redeclarations (let/const/class/import vs anything in the same scope; var through blocks; function
//   declarations: var-like at a function/script top level, lexical in blocks and modules, B.3.3 duplicate plain
//   sloppy block functions; B.3.4 `var e` in `catch (e)`), duplicate bound names in lexical patterns, duplicate
//   parameters (strict / non-simple / arrow / method / setter), retroactive "use strict" (non-simple parameter list,
//   `eval`/`arguments` parameters, duplicate parameters, function named eval/arguments/yield), duplicate `__proto__`
//   in object literals (not in patterns), RegExp literal bodies (the RegExp compiler, JSC texts).
// JSC deviations copied on purpose: labelled function declarations bind nothing; `if (x) function f(){}` binds
// nothing; `catch (e) { for (var e of …) }` is allowed; duplicate `__proto__` in a destructuring pattern is allowed
// (spec; JSC rejects it).
//
// The walk is iterative (an explicit work stack of 64-bit items: node | op << 32 | arg << 40) so long left-nested
// chains (`a + b + …`, `a.b.c…`) cannot overflow the native stack; children are pushed in reverse so they are
// visited in source order and the first error in the source is the one reported, as in JSC.

nonisolated extension JustParser {
    /// Runs once at the end of `parseProgram` over the finished AST. Throws the first early error.
    func validateEarlyErrors(_ root: NodeID) throws(JustParseError) {
        let v = JustEarlyValidator(self)
        try v.run(root)
    }
}

/// Work item ops.
nonisolated enum EEOp {
    static let visit: UInt64 = 1, item: UInt64 = 2, pattern: UInt64 = 3, popScope: UInt64 = 4, popFunc: UInt64 = 5
    static let afterParams: UInt64 = 6
    // pattern arg bits: bind kind (0-2), inPattern (3), shorthand (4)
    static let inPattern: UInt64 = 8, shorthand: UInt64 = 16
}

nonisolated extension JustEarlyValidator {
    @inline(__always) func push(_ id: Int32, _ op: UInt64, _ arg: UInt64 = 0) {
        if id == 0 { return }
        if op == EEOp.visit {
            // Leaves (identifiers, literals other than regexp / template, this, super, new.target, import.meta)
            // have no early errors and no children: skip the work-stack round trip.
            let k = nodes[Int(id)].kind
            if k.rawValue >= NK.identifier.rawValue && k.rawValue <= NK.importMeta.rawValue
                && k != .regexpLit && k != .templateLit { return }
        }
        work.append(UInt64(UInt32(bitPattern: id)) | op << 32 | arg << 40)
    }
    @inline(__always) func pushOp(_ op: UInt64) { work.append(op << 32) }
    @inline(__always) func pushList(_ s: Int32, _ c: Int32, _ op: UInt64, _ arg: UInt64 = 0) {
        var i = Int(s) + Int(c) - 1
        while i >= Int(s) { push(lists[i], op, arg); i -= 1 }
    }
    /// A binding target: an identifier is a plain binding, anything else a pattern (inPattern).
    @inline(__always) func pushTarget(_ id: Int32, _ bind: UInt8) {
        if id == 0 { return }
        push(id, EEOp.pattern, UInt64(bind) | (nodes[Int(id)].kind == .identifier ? 0 : EEOp.inPattern))
    }

    func run(_ root: NodeID) throws(JustParseError) {
        let prog = ast.funcs[0]
        var flags = EES.function
        // The prologue itself, not FF.strict: `sawUseStrict` is parser-wide, so a nested function's directive can
        // leave the program record marked strict.
        if p.options.startsStrict || hasUseStrict(prog.body) { flags |= EES.strict }
        if p.options.isModule { flags |= EES.moduleTop | EES.strict }
        pushScope(flags)
        funcs.append(EEFunc(flags: 0, name: 0, scope: 0))
        pushList(prog.body.start, prog.body.count, EEOp.item)
        try drain()
    }

    func drain() throws(JustParseError) {
        while work.count > 0 {
            let w = work[work.count - 1]
            work.removeLast(1)
            let id = NodeID(bitPattern: UInt32(truncatingIfNeeded: w))
            switch (w >> 32) & 0xFF {
            case EEOp.visit: try visit(id, item: false)
            case EEOp.item: try visit(id, item: true)
            case EEOp.pattern: try pattern(id, w >> 40)
            case EEOp.popScope: popScope()
            case EEOp.popFunc: popScope(); funcs.removeLast(1)
            case EEOp.afterParams: try afterParams()
            default: break
            }
        }
    }

    /// PARSE-13: validate one function node on its own (a body about to be dropped). `outerStrict` = the enclosing code is
    /// strict. The validator is reused across functions: the arena may have moved since the last run.
    func runFunction(_ fnNode: NodeID, outerStrict: Bool) throws(JustParseError) {
        nodes = ast.nodes.base; lists = ast.lists.base
        scopes.truncate(to: 0); funcs.truncate(to: 0); work.truncate(to: 0)
        defer { scopes.truncate(to: 0); funcs.truncate(to: 0); work.truncate(to: 0) }
        pushScope(EES.function | (outerStrict ? EES.strict : 0))
        funcs.append(EEFunc(flags: 0, name: 0, scope: 0))
        push(fnNode, EEOp.visit)
        try drain()
    }

    func visit(_ id: NodeID, item: Bool) throws(JustParseError) {
        let n = nodes[Int(id)]
        switch n.kind {
        case .regexpLit: try checkRegExp(n)
        case .templateLit: pushList(n.c, n.d, EEOp.visit)
        case .arrayLit, .sequence: pushList(n.a, n.b, EEOp.visit)
        case .objectLit:
            if n.b >= 2 { try checkProto(n) }
            pushList(n.a, n.b, EEOp.visit)
        case .property:
            push(n.c, EEOp.visit)
            if n.op != PropKind.shorthand.rawValue { push(n.b, EEOp.visit) }
            if n.flags & NF.computed != 0 { push(n.a, EEOp.visit) }
        case .function: try enterFunction(id, n, item: item)
        case .classNode:
            if item && n.a != 0 && n.op == ClassSyntax.declaration.rawValue {
                try declareLexical(n.a, EEK.classB, inPattern: false, shorthand: false)
            }
            pushScope(EES.strict)
            pushOp(EEOp.popScope)
            pushList(n.c, n.d, EEOp.visit)
            push(n.b, EEOp.visit)
        case .classMember:
            push(n.b, EEOp.visit)
            if n.flags & NF.computed != 0 { push(n.a, EEOp.visit) }
        case .member, .optionalChain, .spread, .unary, .update, .awaitExpr, .yieldExpr, .exprStmt, .returnStmt,
             .throwStmt:
            push(n.a, EEOp.visit)
        case .index, .taggedTemplate, .binary, .logical, .whileStmt, .doWhile, .withStmt, .importCall:
            push(n.b, EEOp.visit); push(n.a, EEOp.visit)
        case .call, .newExpr:
            pushList(n.b, n.c, EEOp.visit); push(n.a, EEOp.visit)
        case .superCall: pushList(n.b, n.c, EEOp.visit)
        case .conditional, .ifStmt, .tryStmt:
            push(n.c, EEOp.visit); push(n.b, EEOp.visit); push(n.a, EEOp.visit)
        case .assign:
            push(n.b, EEOp.visit)
            push(n.a, EEOp.pattern, UInt64(EEBind.none))
        case .arrayPattern, .objectPattern, .assignPattern, .rest, .patternProp:
            try pattern(id, UInt64(EEBind.none))
        case .varDecl:
            let bind = n.op == VarKind.var.rawValue ? EEBind.varB : n.op == VarKind.const.rawValue ? EEBind.constB : EEBind.letB
            var i = Int(n.a) + Int(n.b) - 1
            while i >= Int(n.a) {
                let d = nodes[Int(lists[i])]
                push(d.b, EEOp.visit)
                pushTarget(d.a, bind)
                i -= 1
            }
        case .block:
            pushScope(topStrict ? EES.strict : 0)
            pushOp(EEOp.popScope)
            pushList(n.a, n.b, EEOp.item)
        case .forStmt:
            if isLexicalDecl(n.a) { pushScope(topStrict ? EES.strict : 0); pushOp(EEOp.popScope) }
            push(n.d, EEOp.visit); push(n.c, EEOp.visit); push(n.b, EEOp.visit); push(n.a, EEOp.visit)
        case .forIn, .forOf:
            if isLexicalDecl(n.a) { pushScope(topStrict ? EES.strict : 0); pushOp(EEOp.popScope) }
            push(n.c, EEOp.visit); push(n.b, EEOp.visit)
            push(n.a, nodes[Int(n.a)].kind == .varDecl ? EEOp.visit : EEOp.pattern, 0)
        case .labeled: push(n.b, EEOp.visit)
        case .switchStmt:
            pushScope(topStrict ? EES.strict : 0)
            pushOp(EEOp.popScope)
            pushList(n.b, n.c, EEOp.visit)
            push(n.a, EEOp.visit)
        case .switchCase:
            pushList(n.b, n.c, EEOp.item); push(n.a, EEOp.visit)
        case .catchClause:
            pushScope(topStrict ? EES.strict : 0)
            pushOp(EEOp.popScope)
            if n.b != 0 { let b = nodes[Int(n.b)]; pushList(b.a, b.b, EEOp.item) }
            if n.a != 0 {
                if nodes[Int(n.a)].kind == .identifier { add(UInt32(bitPattern: nodes[Int(n.a)].a), EEK.catchSimple, top) }
                else { push(n.a, EEOp.pattern, UInt64(EEBind.catchPattern) | EEOp.inPattern) }
            }
        case .importDecl:
            var i = Int(n.b)
            while i < Int(n.b) + Int(n.c) {
                let s = nodes[Int(lists[i])]
                if s.b != 0 { try declareLexical(s.b, EEK.importB, inPattern: false, shorthand: false) }
                i += 1
            }
        case .exportNamed: push(n.a, EEOp.item)
        case .exportDefault:
            // `export default function a(){}` / `class a {}` bind `a` whether the parser marked the node a
            // declaration or an expression (then it is bound here and visited as an expression).
            let d = nodes[Int(n.a)]
            if d.kind == .function {
                let f = ast.funcs[Int(d.a)]
                if f.syntax == FuncSyntax.declaration.rawValue { push(n.a, EEOp.item); break }
                if f.name != 0 { try declareFunction(f.name, plain: f.flags & (FF.async | FF.generator) == 0, async: f.flags & FF.async != 0) }
            } else if d.kind == .classNode {
                if d.op == ClassSyntax.declaration.rawValue { push(n.a, EEOp.item); break }
                if d.a != 0 { try declareLexical(d.a, EEK.classB, inPattern: false, shorthand: false) }
            }
            push(n.a, EEOp.visit)
        default: break
        }
    }

    @inline(__always) func isLexicalDecl(_ id: NodeID) -> Bool {
        id != 0 && nodes[Int(id)].kind == .varDecl && nodes[Int(id)].op != VarKind.var.rawValue
    }

    /// A binding / assignment pattern item. `arg` = bind kind | inPattern | shorthand.
    func pattern(_ id: NodeID, _ arg: UInt64) throws(JustParseError) {
        let n = nodes[Int(id)]
        let bind = UInt8(arg & 7)
        let sub = (arg & 7) | (bind == EEBind.none ? 0 : EEOp.inPattern)
        switch n.kind {
        case .identifier:
            switch bind {
            case EEBind.varB: try declareVar(id)
            case EEBind.letB, EEBind.constB:
                try declareLexical(id, bind == EEBind.constB ? EEK.constB : EEK.letB, inPattern: arg & EEOp.inPattern != 0,
                                   shorthand: arg & EEOp.shorthand != 0)
            case EEBind.param: try declareParam(id)
            case EEBind.catchPattern: try declareLexical(id, EEK.catchPattern, inPattern: true, shorthand: arg & EEOp.shorthand != 0)
            default: break
            }
        case .arrayPattern, .objectPattern: pushList(n.a, n.b, EEOp.pattern, sub)
        case .patternProp:
            var t = n.b
            if nodes[Int(t)].kind == .assignPattern { t = nodes[Int(t)].a }
            let short = n.flags & NF.shorthand != 0 || t == n.a
                || (nodes[Int(n.a)].kind == .identifier && nodes[Int(t)].kind == .identifier && nodes[Int(t)].start == nodes[Int(n.a)].start)
            push(n.b, EEOp.pattern, sub | (short ? EEOp.shorthand : 0))
            if n.flags & NF.computed != 0 { push(n.a, EEOp.visit) }
        case .assignPattern:
            push(n.b, EEOp.visit)
            push(n.a, EEOp.pattern, sub | (arg & EEOp.shorthand))
        case .rest: push(n.a, EEOp.pattern, sub)
        default: try visit(id, item: false)          // member / index targets, or any expression
        }
    }
}
