import XCTest
@testable import Just

final class GlobalScriptBindingsTests: XCTestCase {
    private func evaluate(_ context: JustContext, _ source: String, kind: JustContext.Kind = .global) -> String {
        let value = context.eval(source: source, filename: "<script bindings>", kind: kind)
        defer { context.release(value) }
        guard !value.isException else {
            let error = context.takeException()
            let name = context.get(error, "name")
            defer { context.release(name); context.release(error) }
            return context.string(of: name) ?? "?"
        }
        return context.string(of: value) ?? "?"
    }

    func testDeclarationFailureIsAtomic() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(evaluate(ctx, "let bound = 7; globalThis.replaceable = 3; var replaceable;"), "3")
        XCTAssertEqual(evaluate(ctx, "function sideEffect() {}; let other; var bound;"), "SyntaxError")
        XCTAssertEqual(evaluate(ctx, "typeof sideEffect + ',' + typeof other + ',' + bound"), "undefined,undefined,7")
        XCTAssertEqual(evaluate(ctx, "let untouched; let replaceable = 1;"), "SyntaxError")
        XCTAssertEqual(evaluate(ctx, "typeof untouched + ',' + replaceable"), "undefined,3")
        XCTAssertEqual(evaluate(ctx, "{ function bound() { return 1; } bound(); } bound"), "7")
    }

    func testEvalAndModulesShareOnlyTheOuterScriptBindings() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(evaluate(ctx, "let outer = 11; let shared = 9;"), "undefined")
        XCTAssertEqual(evaluate(ctx, "eval('outer') + (0,eval)('shared')"), "20")
        XCTAssertEqual(evaluate(ctx, "eval('var outer = 12;')"), "SyntaxError")
        XCTAssertEqual(evaluate(ctx, "(0,eval)('var created = 12;'); let evalOnly;"), "undefined")
        XCTAssertEqual(evaluate(ctx, "let created = 8; created + globalThis.created"), "20")
        XCTAssertEqual(evaluate(ctx, "eval('let outer = 13; outer') + ',' + outer"), "13,11")

        let promise = ctx.eval(source: "let shared = outer + 1; globalThis.moduleResult = shared;",
                               filename: "file:///script-bindings.mjs", kind: .module)
        defer { ctx.release(promise) }
        _ = ctx.drainMicrotasks()
        XCTAssertEqual(ctx.promiseStatus(promise), .fulfilled)
        XCTAssertEqual(evaluate(ctx, "String(moduleResult) + ',' + shared"), "12,9")
    }

    func testPatternsAndResetPreserveTheShadowedObjectProperty() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        XCTAssertEqual(evaluate(ctx, "globalThis.item = 15; let [item, second = item] = [2]; const { fixed } = { fixed: 3 };"), "15")
        XCTAssertEqual(evaluate(ctx, "let third = 4; try { fixed++; } catch (error) { error.name + ',' + (item + second + third); }"), "TypeError,8")
        ctx.resetGlobalLexicals()
        XCTAssertEqual(evaluate(ctx, "item + ',' + typeof second + ',' + typeof fixed"), "15,undefined,undefined")
        XCTAssertEqual(evaluate(ctx, "const item = 3; String(item) + ',' + globalThis.item"), "3,15")
    }

    func testSharedCodeSeesDistinctRealmBindings() throws {
        let rt = JustRuntime(); defer { rt.teardown() }
        let first = rt.newContext(), second = first.newRealm()
        let code = try JustDriver.compile("cached", heap: rt.heap).code
        func read(_ context: JustContext) -> String? {
            context.withRealm {
                let value = justRun(rt.heap, code)
                defer { context.release(value) }
                return context.string(of: value)
            }
        }
        XCTAssertEqual(evaluate(first, "globalThis.cached = 1;"), "1")
        XCTAssertEqual(evaluate(second, "globalThis.cached = 2;"), "2")
        XCTAssertEqual(read(first), "1")
        XCTAssertEqual(read(second), "2")
        XCTAssertEqual(evaluate(first, "let cached = 3;"), "undefined")
        XCTAssertEqual(read(first), "3")
        XCTAssertEqual(read(second), "2")
        XCTAssertEqual(read(first), "3")
        first.resetGlobalLexicals()
        XCTAssertEqual(read(first), "1")
        XCTAssertEqual(read(second), "2")
    }
}
