// BuiltinsDate.swift: TEST-04. Port of JeffJSTestRunner.swift groups (Date 4344 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsDateGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("Date", { $0.runBuiltinsGroup("Date") { $0.testDate() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testDate() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Date constructor
        evalCheckBool(ctx, "new Date() instanceof Date", expect: true)

        // Date.now returns a number
        evalCheckBool(ctx, "typeof Date.now() === 'number'", expect: true)
        evalCheckBool(ctx, "Date.now() > 0", expect: true)

        // Date from string
        evalCheckBool(ctx, "!isNaN(new Date('2024-01-15').getTime())", expect: true)

        // atob is HTML's forgiving-base64 decode: padding optional, ASCII
        // whitespace ignored, a length of 4n+1 or a non-alphabet char throws.
        // atob is web surface: the window realm (the shared test context has none).
        evalCheckStr(makeWebCtx(), """
            var r = [atob('YQ'), atob('YWI'), atob(' YW I= '), atob('YWJj'), atob('')];
            ['Y', 'YQ=', 'Y-8', 'YQ==='].forEach(function (s) { try { atob(s); r.push('ok'); } catch (e) { r.push('x'); } });
            r.join()
            """, expect: "a,ab,ab,abc,,x,x,x,x")

        // Constructor / Date.UTC arguments go through ToNumber / ToPrimitive
        // (QuickJS js_date_constructor, js_Date_UTC): a results page builds result
        // dates with `new Date(r[1], parseInt(r[2], 10) - 1, r[3])`.
        evalCheckStr(ctx, """
            [new Date("2026", 0, "22").getDate(), new Date(true).getTime(), new Date(new Date(5)).getTime(),
             new Date({ valueOf(){ return 7; } }).getTime(), Date.UTC("2020", "1"), isNaN(new Date(2020, undefined).getTime()),
             new Date(2020, null, 1).getMonth()].join()
            """, expect: "22,1,5,7,1580515200000,true,0")

        // Date from components
        evalCheck(ctx, "new Date(2024, 0, 15).getFullYear()", expectInt: 2024)
        evalCheck(ctx, "new Date(2024, 0, 15).getMonth()", expectInt: 0) // 0-indexed
        evalCheck(ctx, "new Date(2024, 0, 15).getDate()", expectInt: 15)

        // Date from epoch ms
        evalCheck(ctx, "new Date(0).getUTCFullYear()", expectInt: 1970)

        // Date methods
        evalCheckBool(ctx, "typeof new Date().getTime() === 'number'", expect: true)
        evalCheckBool(ctx, "typeof new Date().toISOString() === 'string'", expect: true)
        evalCheckBool(ctx, "typeof new Date().toJSON() === 'string'", expect: true)

        // Date.parse
        evalCheckBool(ctx, "typeof Date.parse('2024-01-15') === 'number'", expect: true)

        // Date getters consistency
        evalCheck(ctx, """
            var d = new Date(2024, 5, 15, 10, 30, 45);
            d.getHours()
            """, expectInt: 10)

        evalCheck(ctx, """
            var d = new Date(2024, 5, 15, 10, 30, 45);
            d.getMinutes()
            """, expectInt: 30)

        evalCheck(ctx, """
            var d = new Date(2024, 5, 15, 10, 30, 45);
            d.getSeconds()
            """, expectInt: 45)

        // Date.UTC
        evalCheckBool(ctx, "typeof Date.UTC(2024, 0) === 'number'", expect: true)

        // Invalid date
        evalCheckBool(ctx, "isNaN(new Date('not a date').getTime())", expect: true)
    }
}
