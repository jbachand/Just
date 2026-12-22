import XCTest
@testable import Just

final class RegExpRealmTests: XCTestCase {
    func testCompileUsesTheCalleeRealmAndLeavesRejectedReceiversUnchanged() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .none
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext(), other = context.newRealm()
        context.set(context.global, "other", context.retain(other.global))
        let value = context.eval(source: """
            const local = /old/g;
            const foreign = new other.RegExp('foreign', 'g');
            const localCompile = RegExp.prototype.compile;
            const foreignCompile = other.RegExp.prototype.compile;
            // The object's creation realm is independent of its current prototype.
            Object.setPrototypeOf(foreign, RegExp.prototype);
            local.lastIndex = 2;
            foreign.lastIndex = 3;
            let conversions = 0;
            const pattern = { toString() { conversions++; return 'bad'; } };
            function rejected(compile, receiver, ErrorClass) {
                try { compile.call(receiver, pattern); return false; }
                catch (error) {
                    return error.constructor === ErrorClass &&
                        error.message === "RegExp.prototype.compile function's Realm must be the same to |this| RegExp object";
                }
            }
            const denied = rejected(localCompile, foreign, TypeError) &&
                rejected(foreignCompile, local, other.TypeError) && conversions === 0 &&
                local.source === 'old' && local.lastIndex === 2 && foreign.source === 'foreign' && foreign.lastIndex === 3;
            const copied = localCompile.call(local, foreign) === local && local.source === 'foreign' && local.lastIndex === 0;
            const accepted = foreignCompile.call(foreign, 'next', 'i') === foreign &&
                foreign.source === 'next' && foreign.flags === 'i' && foreign.lastIndex === 0;
            denied && copied && accepted
            """, filename: "regexp-realm.js")
        defer { context.release(value) }
        if context.hasException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "realm probe threw")
        } else {
            XCTAssertEqual(value, .bool(true))
        }
    }
}
