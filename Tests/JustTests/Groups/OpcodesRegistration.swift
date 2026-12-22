// OpcodesRegistration.swift: TEST-03. Registers the opcode groups (OpcodesA/B/C.swift, ported from JeffJS
// JeffJSTestRunner.swift 4636-7490) and holds their explicit known-failures list.
//
// A known failure is one exact runner error line (it carries the actual output). The group wrapper takes
// matching lines out of the failure count, so the conformance run stays green, and OpcodesTests demands the
// list stays exact: a new failure fails, and a known failure that starts passing fails too (delete its line).
// JeffJS's value/string/public API tests in that range (testValueAPI/StringAPI/PublicAPI) test JeffJS data
// structures and were not registered groups there; they are not ported.

import Foundation
@testable import Just

final class JustOpcodeGroups: JustGroupRegistration {
    /// Same names and order as JeffJS's allTests.
    static let opcodeGroups: [JustTestGroup] = [
        ("Op:Arithmetic", { $0.testOpcodeArithmetic() }),
        ("Op:Comparison", { $0.testOpcodeComparison() }),
        ("Op:Bitwise", { $0.testOpcodeBitwise() }),
        ("Op:Variables", { $0.testOpcodeVariables() }),
        ("Op:ControlFlow", { $0.testOpcodeControlFlow() }),
        ("Op:Functions", { $0.testOpcodeFunctions() }),
        ("Op:Closures", { $0.testOpcodeClosures() }),
        ("Op:Objects", { $0.testOpcodeObjects() }),
        ("Op:Arrays", { $0.testOpcodeArrays() }),
        ("Op:Strings", { $0.testOpcodeStrings() }),
        ("Op:Typeof", { $0.testOpcodeTypeof() }),
        ("Op:Logical", { $0.testOpcodeLogical() }),
        ("Op:Ternary", { $0.testOpcodeTernary() }),
        ("Op:Switch", { $0.testOpcodeSwitch() }),
        ("Op:TryCatch", { $0.testOpcodeTryCatch() }),
        ("Op:TemplateLiterals", { $0.testOpcodeTemplateLiterals() }),
        ("Op:Destructuring", { $0.testOpcodeDestructuring() }),
        ("Op:Spread", { $0.testOpcodeSpread() }),
        ("Op:ArrowFunctions", { $0.testOpcodeArrowFunctions() }),
        ("Op:Classes", { $0.testOpcodeClasses() }),
        ("Op:ForIn", { $0.testOpcodeForIn() }),
        ("Op:ForOf", { $0.testOpcodeForOf() }),
        ("Op:Comma", { $0.testOpcodeComma() }),
        ("Op:Void", { $0.testOpcodeVoid() }),
        ("Op:Delete", { $0.testOpcodeDelete() }),
        ("Op:In", { $0.testOpcodeIn() }),
        ("InOperator", { $0.testInOperator() }),
        ("Op:Instanceof", { $0.testOpcodeInstanceof() }),
        ("Op:ConditionalAssignment", { $0.testOpcodeConditionalAssignment() }),
        ("Op:PropertyAccess", { $0.testOpcodePropertyAccessPatterns() }),
        ("Op:ChainedExpressions", { $0.testOpcodeChainedExpressions() }),
        ("Op:NestedLoops", { $0.testOpcodeNestedLoops() }),
        ("Op:Recursion", { $0.testOpcodeRecursion() }),
        ("Op:HigherOrderFunctions", { $0.testOpcodeHigherOrderFunctions() }),
        ("Op:GetterSetter", { $0.testOpcodeGetterSetter() }),
        ("Op:WithStatement", { $0.testOpcodeWithStatement() }),
        ("Op:Labels", { $0.testOpcodeLabels() }),
        ("Op:IIFE", { $0.testOpcodeIIFE() }),
    ]

    /// Known failures: group name -> exact runner error lines (expected value and Just's actual output).
    static let knownFailures: [String: [String]] = [:]

    /// Known failures seen in this process (group -> lines), for OpcodesTests.
    nonisolated(unsafe) static var knownHit: [String: [String]] = [:]

    override class func groups() -> [JustTestGroup] {
        opcodeGroups.map { entry in
            let (name, fn) = entry
            return (name, { (r: inout JustTestRunner) in r.runOpcodeGroup(name, fn) })
        }
    }
}

extension JustTestRunner {
    /// Runs one opcode group and moves its listed known failures out of the failure count.
    mutating func runOpcodeGroup(_ name: String, _ fn: (inout JustTestRunner) -> Void) {
        let e0 = errors.count
        fn(&self)
        let known = Set(JustOpcodeGroups.knownFailures[name] ?? [])
        guard !known.isEmpty else { return }
        var kept: [String] = []
        var hit: [String] = []
        for e in errors[e0...] {
            if known.contains(e) { hit.append(e) } else { kept.append(e) }
        }
        errors.removeSubrange(e0...)
        errors.append(contentsOf: kept)
        failCount -= hit.count
        JustOpcodeGroups.knownHit[name, default: []].append(contentsOf: hit)
    }

    /// The shared group context has `globalScope = .none`; install the window web surface (URL, ...) on its realm.
    func opInstallWebSurface(_ ctx: JustContext) {
        justEnterRealm(ctx.h, ctx.realm)
        justInstallWebSurface(ctx.h, scope: .window, sink: nil)
    }

    /// The JeffJS groups read a few results with raw `ctx.eval` + `ctx.toInt32(r) ?? -1`; same here.
    func opEval(_ ctx: JustContext, _ code: String) -> Int32 {
        ctx.resetGlobalLexicals()
        let r = ctx.eval(source: code, filename: "<test>", kind: .global)
        defer { ctx.release(r) }
        if r.isException { ctx.release(ctx.takeException()); return -1 }
        let v = justToInt32(ctx.h, r)
        if justHasException(ctx.h) { ctx.release(ctx.takeException()) }
        return v ?? -1
    }
}
