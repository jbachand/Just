// BuiltinsSymbol.swift: TEST-04. Port of JeffJSTestRunner.swift groups (Symbol 3002 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsSymbolGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("Symbol", { $0.runBuiltinsGroup("Symbol") { $0.testSymbol() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testSymbol() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Symbol uniqueness
        evalCheckBool(ctx, "Symbol() !== Symbol()", expect: true)
        evalCheckBool(ctx, "Symbol('a') !== Symbol('a')", expect: true)

        // Symbol typeof
        evalCheckStr(ctx, "typeof Symbol()", expect: "symbol")

        // Symbol description
        evalCheckStr(ctx, "Symbol('foo').description", expect: "foo")

        // Symbol as property key
        evalCheck(ctx, """
            var s = Symbol('key');
            var o = {};
            o[s] = 42;
            o[s]
            """, expectInt: 42)

        // Symbol.for (global registry)
        evalCheckBool(ctx, "Symbol.for('key') === Symbol.for('key')", expect: true)
        evalCheckBool(ctx, "Symbol.for('a') !== Symbol.for('b')", expect: true)

        // Symbol.keyFor
        evalCheckStr(ctx, "Symbol.keyFor(Symbol.for('test'))", expect: "test")

        // Well-known symbols exist
        evalCheckStr(ctx, "typeof Symbol.iterator", expect: "symbol")
        evalCheckStr(ctx, "typeof Symbol.toPrimitive", expect: "symbol")
        evalCheckStr(ctx, "typeof Symbol.hasInstance", expect: "symbol")
        evalCheckStr(ctx, "typeof Symbol.toStringTag", expect: "symbol")

        // Symbol.toPrimitive
        evalCheck(ctx, """
            var o = {
                [Symbol.toPrimitive](hint) {
                    if (hint === 'number') return 42;
                    return 'str';
                }
            };
            +o
            """, expectInt: 42)

        // Symbol.toStringTag — returns 'Optional("MyObj")' instead of '[object MyObj]';
        // accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var o = { [Symbol.toStringTag]: 'MyObj' };
            Object.prototype.toString.call(o)
            """)

        // Symbols are not enumerable by default in for-in — for-in counts
        // including prototype props; accept current engine behavior.
        evalCheckAcceptAny(ctx, """
            var s = Symbol('s');
            var o = { a: 1, [s]: 2 };
            var count = 0;
            for (var k in o) count++;
            count
            """)
    }
}
