// EarlyErrorsFunctions.swift — PARSE-10: the validator's function, directive, RegExp and `__proto__` rules.
// Function entry (name binding per syntax, parameter classification, scope + EEFunc push, queued params / body),
// the retroactive "use strict" checks after the parameters, the directive prologue scan, RegExp literal bodies
// through the RegExp compiler, duplicate `__proto__` in object literals. JSC texts.

nonisolated extension JustEarlyValidator {
    /// A `function` node: binds a declaration's name, opens the function scope, queues params and body.
    func enterFunction(_ id: NodeID, _ n: ASTNode, item: Bool) throws(JustParseError) {
        let f = ast.funcs[Int(n.a)]
        // Only a declaration in statement-list position binds (labelled / if-body declarations bind nothing, JSC).
        if item && f.syntax == FuncSyntax.declaration.rawValue && f.name != 0 {
            try declareFunction(f.name, plain: f.flags & (FF.async | FF.generator) == 0, async: f.flags & FF.async != 0)
        }

        // PARSE-13: a dropped body was validated when it ended; its first error (if any) is reported here, in walk order.
        if f.flags & FF.lazy != 0 {
            if let t = ast.lazy, f.lazy >= 0 {
                let e = t.records[Int(f.lazy)].errorIndex
                if e >= 0 {
                    let err = t.errors[Int(e)]
                    throw err.offset < 0 ? p.fail(err.message) : err
                }
            }
            return
        }

        // Classify the parameter list.
        var flags: UInt32 = 0
        if f.flags & FF.arrow != 0 { flags |= EEF.arrow }
        let syn = f.syntax
        if f.flags & FF.setter != 0 || syn == FuncSyntax.setter.rawValue { flags |= EEF.setter }
        else if f.flags & FF.method != 0 || syn == FuncSyntax.method.rawValue || syn == FuncSyntax.getter.rawValue
                    || syn == FuncSyntax.constructor.rawValue { flags |= EEF.method }
        var i = Int(f.params.start)
        let pe = i + Int(f.params.count)
        while i < pe {
            var k = nodes[Int(lists[i])].kind
            if k == .rest { flags |= EEF.hasRest; k = nodes[Int(nodes[Int(lists[i])].a)].kind }
            if k == .assignPattern { flags |= EEF.hasDefault; k = nodes[Int(nodes[Int(lists[i])].a)].kind }
            if k == .arrayPattern || k == .objectPattern { flags |= EEF.hasPattern }
            i += 1
        }
        let inherited = topStrict
        if inherited { flags |= EEF.inheritedStrict }
        let expressionBody = f.flags & FF.expressionBody != 0
        if !expressionBody && hasUseStrict(f.body) { flags |= EEF.ownDirective }
        let strict = inherited || flags & EEF.ownDirective != 0

        pushScope(EES.function | (strict ? EES.strict : 0))
        funcs.append(EEFunc(flags: flags, name: f.name, scope: top))

        // Queue (LIFO, so reversed): params, afterParams, body, popFunc.
        pushOp(EEOp.popFunc)
        if expressionBody {
            if f.body.count > 0 { push(lists[Int(f.body.start)], EEOp.visit) }
        } else {
            pushList(f.body.start, f.body.count, EEOp.item)
        }
        pushOp(EEOp.afterParams)
        var j = pe - 1
        while j >= Int(f.params.start) { pushTarget(lists[j], EEBind.param); j -= 1 }
    }

    /// After the parameters: the "use strict" rules that depend on the whole parameter list and the name.
    func afterParams() throws(JustParseError) {
        let f = funcs[funcs.count - 1]
        if f.flags & EEF.ownDirective == 0 { return }
        let at = f.name != 0 ? Int(nodes[Int(f.name)].start) : -1
        if f.flags & EEF.nonSimple != 0 {
            throw p.fail("'use strict' directive not allowed inside a function with a non-simple parameter list.", at: at)
        }
        if f.flags & EEF.inheritedStrict == 0 && f.name != 0 {
            let atom = UInt32(bitPattern: nodes[Int(f.name)].a)
            if atom == atomEval || atom == atomArguments || atom == atomYield {
                throw p.fail("'\(ast.text(f.name))' is not a valid function name in strict mode.", at: at)
            }
        }
    }

    /// True when the leading directive prologue of `body` holds an exact, unescaped `"use strict"` / `'use strict'`.
    func hasUseStrict(_ body: ASTList) -> Bool {
        let src = ast.source
        var i = Int(body.start)
        let e = i + Int(body.count)
        while i < e {
            let s = nodes[Int(lists[i])]
            if s.kind != .exprStmt || s.a == 0 { return false }
            let l = nodes[Int(s.a)]
            // A directive is the whole statement's expression: `("use strict")` or `"use strict" + x` are not.
            if l.kind != .stringLit || l.start != s.start { return false }
            if l.end - l.start == 12 {
                let q = src[Int(l.start)]
                if (q == 0x22 || q == 0x27) && src[Int(l.start) + 11] == q {
                    var k = 1
                    let w: StaticString = "use strict"
                    let wp = w.utf8Start
                    while k <= 10 && src[Int(l.start) + k] == wp[k - 1] { k += 1 }
                    if k == 11 { return true }
                }
            }
            i += 1
        }
        return false
    }

    /// A RegExp literal: its body must compile under its flags.
    func checkRegExp(_ n: ASTNode) throws(JustParseError) {
        var flags: RegExpFlags = []
        let b = n.b
        if b & RegExpFlagBits.d != 0 { flags.insert(.hasIndices) }
        if b & RegExpFlagBits.g != 0 { flags.insert(.global) }
        if b & RegExpFlagBits.i != 0 { flags.insert(.ignoreCase) }
        if b & RegExpFlagBits.m != 0 { flags.insert(.multiline) }
        if b & RegExpFlagBits.s != 0 { flags.insert(.dotAll) }
        if b & RegExpFlagBits.u != 0 { flags.insert(.unicode) }
        if b & RegExpFlagBits.v != 0 { flags.insert(.unicodeSets) }
        if b & RegExpFlagBits.y != 0 { flags.insert(.sticky) }
        let src = ast.source
        let s = Int(n.start) + 1, e = Int(n.a)
        var ascii = true
        var i = s
        while i < e { if src[i] >= 0x80 { ascii = false; break }; i += 1 }
        let r: RegExpCompileResult
        if ascii {
            r = regExpCompile(latin1: UnsafeBufferPointer(start: src.baseAddress! + s, count: e - s), flags: flags)
        } else {
            // Well-formed UTF-8 (the lexer checked it) to UTF-16 code units.
            units.truncate(to: 0)
            i = s
            while i < e {
                let c0 = UInt32(src[i])
                var cp: UInt32
                if c0 < 0x80 { cp = c0; i += 1 }
                else if c0 < 0xE0 { cp = (c0 & 0x1F) << 6 | UInt32(src[i + 1] & 0x3F); i += 2 }
                else if c0 < 0xF0 {
                    cp = (c0 & 0x0F) << 12 | UInt32(src[i + 1] & 0x3F) << 6 | UInt32(src[i + 2] & 0x3F); i += 3
                } else {
                    cp = (c0 & 0x07) << 18 | UInt32(src[i + 1] & 0x3F) << 12 | UInt32(src[i + 2] & 0x3F) << 6
                        | UInt32(src[i + 3] & 0x3F)
                    i += 4
                }
                if cp >= 0x10000 {
                    cp -= 0x10000
                    units.append(UInt16(0xD800 | (cp >> 10)))
                    units.append(UInt16(0xDC00 | (cp & 0x3FF)))
                } else {
                    units.append(UInt16(cp))
                }
            }
            r = regExpCompile(units16: UnsafeBufferPointer(start: units.base, count: units.count), flags: flags)
        }
        // "regular expression too large" is the compiler's size limit (64 KB of bytecode / 255 captures), not a
        // syntax error: jsc accepts such literals (threes 010_main has a highlight.js keyword regex past it).
        if let err = r.error, err != "regular expression too large",
           let text = justRegExpJSCMessage(err, unicode: flags.isUnicode) {
            throw p.fail(text, at: Int(n.start))
        }
    }

    /// An object literal: at most one non-computed, non-shorthand, non-method `__proto__: v` property.
    func checkProto(_ n: ASTNode) throws(JustParseError) {
        var seen = false
        var i = Int(n.a)
        let e = i + Int(n.b)
        while i < e {
            let pr = nodes[Int(lists[i])]
            i += 1
            if pr.kind != .property || pr.op != PropKind.initField.rawValue || pr.flags & NF.computed != 0 { continue }
            if !isProtoKey(pr.a) { continue }
            if seen { throw p.fail("Attempted to redefine __proto__ property.", at: Int(pr.start)) }
            seen = true
        }
    }

    /// `__proto__` as an identifier or string-literal property key (compared by atom).
    @inline(__always) func isProtoKey(_ key: NodeID) -> Bool {
        let k = nodes[Int(key)]
        if k.kind == .identifier {
            if k.end - k.start < 9 { return false }
            return UInt32(bitPattern: k.a) == protoAtom()
        }
        if k.kind != .stringLit { return false }
        let l = ast.lit(Int(k.a))
        if l.count != 9 { return false }
        switch l.kind {
        case .sourceASCII:
            let src = ast.source.baseAddress!
            var h = JustParserAtoms.hashSeed
            var j = Int(l.start)
            while j < Int(l.start) + 9 { h = JustParserAtoms.hashStep(h, src[j]); j += 1 }
            return UInt32(p.atoms.atom(src, Int(l.start), 9, hash: h)) == protoAtom()
        case .units16:
            var b = (UInt64(0), UInt8(0))
            var ok = true
            withUnsafeMutableBytes(of: &b) { raw in
                for j in 0..<9 {
                    let u = ast.arena.units[Int(l.start) + j]
                    if u >= 0x80 { ok = false; return }
                    raw[j] = UInt8(u)
                }
            }
            if !ok { return false }
            let a = withUnsafeBytes(of: &b) { raw in
                p.atoms.intern(bytes: UnsafeBufferPointer(start: raw.baseAddress!.assumingMemoryBound(to: UInt8.self), count: 9))
            }
            return UInt32(a) == protoAtom()
        default: return false
        }
    }

    @inline(__always) func protoAtom() -> UInt32 {
        if atomProto == 0 { atomProto = UInt32(p.atoms.intern("__proto__")) }
        return atomProto
    }
}
