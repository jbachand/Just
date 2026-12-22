// DynamicFunction.swift — BLT-03: the `Function(...)` goal of the compile driver (ES §20.2.1.1.1 CreateDynamicFunction).
//
// JSC's model: the parameters and body are assembled into ONE source text
//     <prefix> anonymous(<params>\n) {\n<body>\n}
// (prefix "function", "function*", "async function", "async function*"), which is parsed on its own. Its errors are the errors of that text ("Unexpected token '}'" for a body ending in `+`). Then
// two checks keep the pieces from leaking into each other: the parameter list must close exactly where the given
// parameter text ends ("Parameters should match arguments offered as parameters in Function constructor.", e.g.
// `Function("/*", "*/){")`), and the whole text must be that one function ("Parser error", e.g. a body `}); (f(){`).
// The checked text is then parsed again inside parentheses (an expression, not a declaration) and emitted.
// The name `anonymous` is the function's name, not a binding in its scope (the record's name node is dropped before
// scope analysis), so `Function("return anonymous")()` is a ReferenceError as in jsc.
//
// The output is a script whose completion value is the new function: the caller runs it in the constructor's realm
// (global environment, D15) and gets an ordinary closure whose toString (PARSE-21) is the assembled text.

import Foundation

nonisolated extension JustDriver {
    /// The source text prefix of a dynamic function of this kind (also `Function.prototype.toString`'s first word).
    static func dynamicFunctionPrefix(async: Bool, generator: Bool) -> String {
        (async ? "async " : "") + (generator ? "function* " : "function ") + "anonymous("
    }

    /// Goal `.functionBody`: compile the parameter and body source as WTF-8 bytes.
    static func compileDynamicFunction(parameters: [UInt8], body: [UInt8], heap: JustHeapPtr,
                                       options: JustDriverOptions, flags: JustLowerFlags) throws -> Output {
        var plain = Array(dynamicFunctionPrefix(async: options.functionAsync, generator: options.functionGenerator).utf8)
        plain.append(contentsOf: parameters)
        let braceAt = plain.count + 3                          // after "\n) "
        plain.append(contentsOf: "\n) {\n".utf8)
        plain.append(contentsOf: body)
        plain.append(contentsOf: "\n}".utf8)
        let atoms = JustParserAtoms(sink: JustAtomSink(heap: heap))
        var o = options
        o.goal = .script
        o.strict = false                                      // CreateDynamicFunction: never inherits strictness
        o.lazy = false
        // 1. jsc's check: the text alone (a declaration) gives the errors and the parameter / body boundaries.
        try plain.withUnsafeBufferPointer { buf in
            let ast: JustAST
            do {
                ast = try parse(buf, atoms: atoms, options: o)
            } catch {
                // jsc stops at the parameter list's `)` (or at what follows the function's `}`) before any later error.
                switch boundaryScan(buf, atoms: atoms, options: o, braceAt: braceAt) {
                case .paramsMismatch: throw JustDriverError.syntax(justMsgText(.functionParamsMismatch).description)
                case .closesEarly: throw JustDriverError.syntax(justMsgText(.functionSourceInjection).description)
                case .fine: throw error
                }
            }
            var outer = -1
            for i in 1..<ast.funcs.count where ast.funcs[i].srcStart == 0 && ast.funcs[i].parent <= 0 { outer = i; break }
            guard outer > 0 else { throw JustDriverError.syntax(justMsgText(.functionSourceInjection).description) }
            let f = ast.funcs[outer]
            if Int(f.bodyStart) != braceAt { throw JustDriverError.syntax(justMsgText(.functionParamsMismatch).description) }
            let stmts = ast.items(ast.funcs[0].body)
            guard stmts.count == 1, Int(f.srcEnd) == plain.count else {
                throw JustDriverError.syntax(justMsgText(.functionSourceInjection).description)
            }
        }
        // 2. The same text as a parenthesized expression: the script's completion value is the function.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(plain.count + 2)
        bytes.append(UInt8(ascii: "("))
        bytes.append(contentsOf: plain)
        bytes.append(UInt8(ascii: ")"))
        let src = bytes.withUnsafeBufferPointer { justSourceCreate($0) }
        if heap.pointee.rejectionCheckpoint != nil, justPromiseRejectionScriptStatus(heap) == .muted {
            src.pointee.flags |= JustSourceFlags.mutedErrors
        }
        defer { justSourceRelease(src) }
        let ast = try parse(justSourceBuffer(src), atoms: atoms, options: o)
        var outer = -1
        for i in 1..<ast.funcs.count where ast.funcs[i].srcStart == 1 && ast.funcs[i].parent <= 0 { outer = i; break }
        guard outer > 0 else { throw JustDriverError.syntax(justMsgText(.functionSourceInjection).description) }
        // `anonymous` names the function; it is not bound inside it.
        var f = ast.funcs[outer]
        f.name = 0
        f.flags &= ~FF.named
        ast.funcs[outer] = f
        return try emit(ast, atoms: atoms, src: src, heap: heap, options: o, flags: flags)
    }

    private enum Boundary { case fine, paramsMismatch, closesEarly }

    /// Token scan (standalone lexer: regex heuristic, template tracking) of an assembled text that failed to parse:
    /// where its parameter list's `)` and its body's `}` really are.
    private static func boundaryScan(_ buf: UnsafeBufferPointer<UInt8>, atoms: JustParserAtoms, options: JustDriverOptions,
                                     braceAt: Int) -> Boundary {
        let lx = JustLexer(source: buf, atoms: atoms, arena: JustLitArena(), options: options.compileOptions)
        lx.standalone = true
        var depth = 0, phase = 0          // 0: before the parameter list, 1: in it, 2: before the body, 3: in the body
        do {
            while true {
                try lx.next()
                let t = lx.token
                if t.type == JT.eof { return .fine }
                switch phase {
                case 0:
                    if t.type == JT.lparen { phase = 1; depth = 1 }
                case 1:
                    if t.type == JT.lparen || t.type == JT.lbracket || t.type == JT.lbrace { depth += 1 }
                    else if t.type == JT.rparen || t.type == JT.rbracket || t.type == JT.rbrace {
                        depth -= 1
                        if depth == 0 {
                            if Int(t.start) != braceAt - 2 { return .paramsMismatch }
                            phase = 2
                        }
                    }
                case 2:
                    if t.type != JT.lbrace { return .fine }
                    phase = 3; depth = 1
                default:
                    if t.type == JT.lbrace { depth += 1 }
                    else if t.type == JT.rbrace {
                        depth -= 1
                        if depth == 0 { return Int(t.end) < buf.count ? .closesEarly : .fine }
                    }
                }
            }
        } catch {
            return .fine                  // a lexical error is reported as the parse found it (jsc)
        }
    }
}
