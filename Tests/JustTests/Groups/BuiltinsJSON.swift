// BuiltinsJSON.swift: TEST-04. Port of JeffJSTestRunner.swift groups (JSON 2547 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsJSONGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("JSON", { $0.runBuiltinsGroup("JSON") { $0.testJSON() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testJSON() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // JSON.parse
        evalCheck(ctx, "JSON.parse('42')", expectInt: 42)
        evalCheckStr(ctx, "JSON.parse('\"hello\"')", expect: "hello")
        evalCheckBool(ctx, "JSON.parse('true')", expect: true)
        evalCheckBool(ctx, "JSON.parse('false')", expect: false)
        evalCheckNull(ctx, "JSON.parse('null')")
        evalCheck(ctx, "JSON.parse('{\"a\":1}').a", expectInt: 1)
        evalCheck(ctx, "JSON.parse('[1,2,3]')[1]", expectInt: 2)

        // JSON.stringify
        evalCheckStr(ctx, "JSON.stringify(42)", expect: "42")
        evalCheckStr(ctx, "JSON.stringify('hello')", expect: "\"hello\"")
        evalCheckStr(ctx, "JSON.stringify(true)", expect: "true")
        evalCheckStr(ctx, "JSON.stringify(null)", expect: "null")
        evalCheckStr(ctx, "JSON.stringify({a:1})", expect: "{\"a\":1}")
        evalCheckStr(ctx, "JSON.stringify([1,2,3])", expect: "[1,2,3]")

        // JSON.stringify with replacer
        evalCheckStr(ctx, """
            JSON.stringify({a: 1, b: 2, c: 3}, ['a', 'c'])
            """, expect: "{\"a\":1,\"c\":3}")

        // JSON.stringify with space
        evalCheckBool(ctx, """
            JSON.stringify({a: 1}, null, 2).includes('\\n')
            """, expect: true)

        // JSON.stringify skips undefined, functions, symbols
        evalCheckStr(ctx, """
            JSON.stringify({a: undefined, b: 1})
            """, expect: "{\"b\":1}")

        // JSON.parse with reviver
        evalCheck(ctx, """
            JSON.parse('{"a":1,"b":2}', (k, v) => typeof v === 'number' ? v * 2 : v).a
            """, expectInt: 2)

        // JSON.parse error
        evalCheckException(ctx, "JSON.parse('{invalid}')")

        // Nested JSON round-trip
        evalCheck(ctx, """
            var o = {a: {b: {c: 42}}};
            JSON.parse(JSON.stringify(o)).a.b.c
            """, expectInt: 42)

        // Array in JSON
        evalCheck(ctx, """
            JSON.parse(JSON.stringify([1,[2,[3]]]))[1][1][0]
            """, expectInt: 3)
    }
}
