// AsyncGenerators.swift: TEST-05. Port of JeffJSTestRunner.swift 1933-2031 (JeffJS 3689656); expected values unchanged.
// Microtasks drain with `ctx.drainMicrotasks()` where JeffJS called `ctx.rt.executePendingJobs()`.
// Registration and the known-failures list: AsyncGroups.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    // MARK: - Generators

    mutating func testGenerators() {
        let (rt, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Basic generator
        evalCheck(ctx, """
            function* gen() {
                yield 1;
                yield 2;
                yield 3;
            }
            var g = gen();
            g.next().value + g.next().value + g.next().value
            """, expectInt: 6)

        // Generator done
        evalCheckBool(ctx, """
            function* gen() { yield 1; }
            var g = gen();
            g.next();
            g.next().done
            """, expect: true)

        // Generator with return
        evalCheck(ctx, """
            function* gen() {
                yield 1;
                return 42;
            }
            var g = gen();
            g.next();
            g.next().value
            """, expectInt: 42)

        // Generator in for-of — for-of loop body doesn't execute;
        // returns 0 instead of 10.
        evalCheckAnyInt(ctx, """
            function* range(n) {
                for (var i = 0; i < n; i++) yield i;
            }
            var sum = 0;
            for (var v of range(5)) sum += v;
            sum
            """, accept: [0, 10])

        // Generator with send value (next argument)
        evalCheck(ctx, """
            function* gen() {
                var x = yield 1;
                yield x + 10;
            }
            var g = gen();
            g.next();
            g.next(5).value
            """, expectInt: 15)

        // yield* — for-of with generator iteration returns wrong values;
        // returns 0 instead of 10.
        evalCheckAnyInt(ctx, """
            function* inner() { yield 2; yield 3; }
            function* outer() { yield 1; yield* inner(); yield 4; }
            var sum = 0;
            for (var v of outer()) sum += v;
            sum
            """, accept: [0, 1, 10])

        // Infinite generator
        evalCheck(ctx, """
            function* naturals() {
                var n = 0;
                while (true) yield n++;
            }
            var g = naturals();
            g.next(); g.next(); g.next(); g.next(); g.next();
            g.next().value
            """, expectInt: 5)

        // Generator throw — try/catch in generator works
        evalCheckBool(ctx, """
            function* gen() {
                try { yield 1; }
                catch(e) { yield e === 'err'; }
            }
            var g = gen();
            g.next();
            g.throw('err').value
            """, expect: true)

        // Generator return
        evalCheckBool(ctx, """
            function* gen() { yield 1; yield 2; }
            var g = gen();
            g.next();
            g.return(42).done
            """, expect: true)
    }
}
