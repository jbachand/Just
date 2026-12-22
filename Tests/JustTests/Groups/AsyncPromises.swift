// AsyncPromises.swift: TEST-05. Port of JeffJSTestRunner.swift 2032-2460, 7663-7865 (JeffJS 3689656); expected values unchanged.
// Microtasks drain with `ctx.drainMicrotasks()` where JeffJS called `ctx.rt.executePendingJobs()`.
// Registration and the known-failures list: AsyncGroups.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    // MARK: - Promises

    mutating func testPromises() {
        let (rt, ctx) = makeCtx()
        // Shared context — don't free per-test

        // --- Safe synchronous tests (no async chains) ---

        // Promise.resolve returns a Promise
        evalCheckBool(ctx, "Promise.resolve(42) instanceof Promise", expect: true)

        // Promise.reject returns a Promise
        evalCheckBool(ctx, "Promise.reject('err') instanceof Promise", expect: true)

        // Promise constructor returns a Promise
        evalCheckBool(ctx, """
            new Promise((resolve, reject) => {
                resolve(42);
            }) instanceof Promise
            """, expect: true)

        // --- Tests that trigger async micro-task chains ---
        // These are separated so that any infinite-loop bug in the
        // thenable resolution path is easier to isolate.

        // Promise.all — basic (each element is already fulfilled)
        evalCheckBool(ctx, """
            Promise.all([
                Promise.resolve(1),
                Promise.resolve(2),
                Promise.resolve(3)
            ]) instanceof Promise
            """, expect: true)

        // Promise.race
        evalCheckBool(ctx, """
            Promise.race([
                Promise.resolve(1),
                Promise.resolve(2)
            ]) instanceof Promise
            """, expect: true)

        // Promise.allSettled
        evalCheckBool(ctx, """
            Promise.allSettled([
                Promise.resolve(1),
                Promise.reject('err')
            ]) instanceof Promise
            """, expect: true)

        // Promise.any
        evalCheckBool(ctx, """
            Promise.any([
                Promise.reject('a'),
                Promise.resolve(42)
            ]) instanceof Promise
            """, expect: true)

        // Promise then chain (synchronous resolution via microtask)
        evalCheck(ctx, """
            var result = 0;
            Promise.resolve(42).then(v => { result = v; });
            result
            """, expectInt: 0) // 0 because then is async

        // Chained promises
        evalCheckBool(ctx, """
            Promise.resolve(1)
                .then(v => v + 1)
                .then(v => v + 1) instanceof Promise
            """, expect: true)

        // Promise.finally
        evalCheckBool(ctx, """
            Promise.resolve(42).finally(() => {}) instanceof Promise
            """, expect: true)

        // Promise.catch
        evalCheckBool(ctx, """
            Promise.reject('err').catch(e => e) instanceof Promise
            """, expect: true)
    }

    // MARK: - Async/Await

    mutating func testAsyncAwait() {
        let (rt, ctx) = makeCtx()
        // Shared context — don't free per-test

        // --- Async function returns a Promise ---
        evalCheckBool(ctx, """
            async function af1() { return 42; }
            af1() instanceof Promise
            """, expect: true)

        // --- Await on a non-Promise value (identity) ---
        // Inside an async function, `await 42` should resolve to 42.
        // The async function wraps the result in Promise.resolve(),
        // but the function's internal return value should be 42.
        evalCheckBool(ctx, """
            var r1 = false;
            async function af2() { return await 42; }
            af2().then(v => { r1 = (v === 42); });
            r1
            """, expect: false) // then is async, r1 set after microtask

        // --- Await on Promise.resolve (synchronous unwrapping) ---
        evalCheckBool(ctx, """
            async function af3() { return await Promise.resolve(99); }
            var p3 = af3();
            p3 instanceof Promise
            """, expect: true)

        // --- Async function with multiple awaits ---
        evalCheckBool(ctx, """
            async function af4() {
                var a = await 10;
                var b = await 20;
                return a + b;
            }
            af4() instanceof Promise
            """, expect: true)

        // --- Async arrow function ---
        evalCheckBool(ctx, """
            var af5 = async () => 42;
            af5() instanceof Promise
            """, expect: true)

        // --- Async arrow function with await ---
        evalCheckBool(ctx, """
            var af6 = async () => await Promise.resolve(77);
            af6() instanceof Promise
            """, expect: true)

        // --- Async function exception handling ---
        evalCheckBool(ctx, """
            async function af7() { throw new Error('oops'); }
            af7() instanceof Promise
            """, expect: true)

        // --- Await on rejected Promise should throw ---
        evalCheckBool(ctx, """
            async function af8() {
                try {
                    await Promise.reject('bad');
                    return false;
                } catch(e) {
                    return e === 'bad';
                }
            }
            af8() instanceof Promise
            """, expect: true)

        // --- Verify the resolved value of a simple async function ---
        // Use a shared variable set by .then() callback.
        // Need to drain microtask queue for .then() to execute.
        evalCheckBool(ctx, """
            var resolved9 = false;
            async function af9() { return 42; }
            var p9 = af9();
            p9.then(v => { resolved9 = (v === 42); });
            resolved9
            """, expect: false) // 0 because .then is async

        // --- Async function with await Promise.resolve unwraps value ---
        // Verify that the internal await unwraps the Promise correctly
        // by checking the final return value through another await.
        evalCheckBool(ctx, """
            async function af10() {
                var x = await Promise.resolve(99);
                return x === 99;
            }
            af10() instanceof Promise
            """, expect: true)
    }


    // MARK: - Async Ownership (suspended-state lifetime)

    /// What a suspended `await` owns. The saved async state is the only thing
    /// that keeps the function object, its `this`, its arguments, its locals,
    /// its value stack and the awaited promise alive while the function is
    /// parked: the call expression's temporaries are gone by the time the
    /// continuation runs. Each case here resumed into freed memory before the
    /// state took its own references (QuickJS: async_func_init / async_func_free).
    mutating func testAsyncOwnership() {
        let (rt, ctx) = makeCtx()
        _ = rt

        // Fresh deferred: [promise, resolve, reject] with nothing else holding it.
        let defer_ = """
            function ao_defer() { var d = []; d[0] = new Promise(function(res, rej){ d[1] = res; d[2] = rej; }); return d; }
            """
        evalCheckBool(ctx, defer_ + "typeof ao_defer === 'function'", expect: true)

        // --- The async function object's ONLY reference is the call temporary ---
        evalCheck(ctx, """
            var ao_out = [];
            var ao_d1 = ao_defer();
            (async () => { ao_out.push("A" + (await ao_d1[0])); })();
            ao_d1[1](1);
            ao_out.length
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out.join()", expect: "A1")

        // --- ...and with allocation churn between the suspension and the resume ---
        evalCheck(ctx, """
            var ao_out2 = [];
            var ao_d2 = ao_defer();
            (async () => { ao_out2.push("B" + (await ao_d2[0])); })();
            var ao_junk = null;
            for (var i = 0; i < 20000; i++) { ao_junk = { i: i, a: [i], s: "x" + (i & 15) }; }
            ao_d2[1](2);
            ao_out2.length
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out2.join()", expect: "B2")

        // --- Temporaries live on the value stack across the await ---
        evalCheck(ctx, """
            var ao_out3 = [];
            var ao_d3 = ao_defer();
            var ao_join = function(a, b) { return a + ":" + b; };
            (async () => { ao_out3.push(ao_join("C", await ao_d3[0])); ao_out3.push(1 + (await 2)); })();
            ao_d3[1](3);
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out3.join()", expect: "C:3,3")

        // --- Arguments and `this` survive the suspension ---
        evalCheck(ctx, """
            var ao_out4 = [];
            var ao_d4 = ao_defer();
            var ao_obj = { tag: "T", async m(x, y) { var v = await ao_d4[0]; return this.tag + x + y + v; } };
            ao_obj.m("x", "y").then(function(s){ ao_out4.push(s); });
            ao_obj = null;
            ao_d4[1](4);
            ao_out4.length
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out4.join()", expect: "Txy4")

        // --- Locals and a closure over them survive the suspension ---
        evalCheck(ctx, """
            var ao_out5 = [];
            var ao_d5 = ao_defer();
            (async () => {
                var n = 5;
                var bump = function(){ n += 1; return n; };
                var v = await ao_d5[0];
                bump();
                ao_out5.push("n" + n + v);
            })();
            ao_d5[1]("!");
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out5.join()", expect: "n6!")

        // --- The rejection reason reaches the catch (not undefined) ---
        evalCheck(ctx, """
            var ao_out6 = [];
            var ao_d6 = ao_defer();
            (async () => {
                try { await ao_d6[0]; ao_out6.push("no-throw"); }
                catch (e) { ao_out6.push("caught:" + e); }
                ao_out6.push("after");
            })();
            ao_d6[2]("E6");
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out6.join()", expect: "caught:E6,after")

        // --- A throw after the resume rejects the function's own promise ---
        evalCheck(ctx, """
            var ao_out7 = [];
            var ao_d7 = ao_defer();
            (async () => { await ao_d7[0]; throw new Error("boom"); })()
                .catch(function(e){ ao_out7.push("rej:" + e.message); });
            ao_d7[1](7);
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out7.join()", expect: "rej:boom")

        // --- Nested: the inner function is resumed while the outer resumes ---
        evalCheck(ctx, """
            var ao_out8 = [];
            var ao_d8 = ao_defer();
            var ao_d8b = ao_defer();
            async function ao_inner() { return "in" + (await ao_d8b[0]); }
            async function ao_outer() { var pi = ao_inner(); await ao_d8[0]; return "out+" + (await pi); }
            ao_outer().then(function(s){ ao_out8.push(s); });
            ao_d8b[1]("B");
            ao_d8[1]("A");
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out8.join()", expect: "out+inB")

        // --- The same activation suspends again and again ---
        evalCheck(ctx, """
            var ao_out9 = [];
            (async () => {
                var t = 0;
                for (var i = 0; i < 50; i++) { t += await Promise.resolve(i); }
                ao_out9.push(t);
            })();
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "ao_out9[0]", expectInt: 1225)

        // --- Promise.all over IIFEs that each suspend ---
        evalCheck(ctx, """
            var ao_out10 = [];
            var ao_rs = [];
            var ao_ps = [];
            for (var i = 0; i < 100; i++) {
                (function(k){
                    var p = new Promise(function(r){ ao_rs.push(r); });
                    ao_ps.push((async () => { return (await p) + k; })());
                })(i);
            }
            for (var j = 0; j < ao_rs.length; j++) ao_rs[j](1);
            Promise.all(ao_ps).then(function(vs){ ao_out10.push(vs.reduce(function(a,b){ return a+b; }, 0)); });
            ao_rs.length = 0; ao_ps.length = 0;
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "ao_out10[0]", expectInt: 5050)

        // --- 2000 parked activations resumed from one drain (no native recursion) ---
        evalCheck(ctx, """
            var ao_sum = 0;
            var ao_rs2 = [];
            for (var i = 0; i < 2000; i++) {
                (function(){
                    var p = new Promise(function(r){ ao_rs2.push(r); });
                    (async () => { var v = await p; ao_sum += v; })();
                })();
            }
            for (var j = 0; j < ao_rs2.length; j++) ao_rs2[j](2);
            ao_rs2.length = 0;
            ao_sum
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "ao_sum", expectInt: 4000)

        // --- An async function parked forever is simply never resumed ---
        evalCheck(ctx, """
            var ao_out11 = [];
            var ao_d11 = ao_defer();
            (async () => { ao_out11.push(await ao_d11[0]); })();
            ao_d11 = null;
            var ao_junk2 = null;
            for (var i = 0; i < 20000; i++) { ao_junk2 = { i: i }; }
            ao_out11.length
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "ao_out11.length", expectInt: 0)

        // --- await on an already-settled promise still returns its value ---
        evalCheck(ctx, """
            var ao_out12 = [];
            (async () => { ao_out12.push(await Promise.resolve(12)); ao_out12.push(await 13); })();
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out12.join()", expect: "12,13")

        // --- The result promise can be chained after the resume ---
        evalCheck(ctx, """
            var ao_out13 = [];
            var ao_d13 = ao_defer();
            (async () => { return (await ao_d13[0]) * 2; })()
                .then(function(v){ return v + 1; })
                .then(function(v){ ao_out13.push(v); });
            ao_d13[1](20);
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "ao_out13[0]", expectInt: 41)

        // --- for await over a mix of promises and plain values ---
        evalCheck(ctx, """
            var ao_out14 = [];
            var ao_d14 = ao_defer();
            (async () => {
                var t = 0;
                for await (var v of [Promise.resolve(1), 2, ao_d14[0]]) t += v;
                ao_out14.push(t);
            })();
            ao_d14[1](3);
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "ao_out14[0]", expectInt: 6)

        // --- Async generators keep their own frame (never the caller's state) ---
        evalCheck(ctx, """
            var ao_out15 = [];
            async function* ao_gen() { yield 1; await Promise.resolve(); yield 2; }
            (async () => { var s = 0; for await (var v of ao_gen()) s += v; ao_out15.push(s); })();
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "ao_out15[0]", expectInt: 3)

        // --- A resumption that drains jobs re-entrantly keeps its own resolvers ---
        evalCheck(ctx, """
            var ao_out16 = [];
            var ao_d16a = ao_defer();
            var ao_d16b = ao_defer();
            async function ao_a() { await ao_d16a[0]; await Promise.resolve(); return "a"; }
            async function ao_b() { await ao_d16b[0]; return "b"; }
            Promise.all([ao_a(), ao_b()]).then(function(v){ ao_out16.push(v.join("+")); });
            ao_d16a[1](1);
            ao_d16b[1](2);
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "ao_out16.join()", expect: "a+b")
    }

    mutating func testAsyncPromises() {
        let (rt, ctx) = makeCtx()

        // Helper: eval setup (uses globalThis.X for variables), drain microtasks,
        // read check property from global object via native API.
        func evalAndDrain(_ ctx: JustContext, _ setup: String, check: String, expect: String) -> (Bool, String) {
            let r1 = ctx.eval(source: setup, filename: "<test>", kind: .global)
            if r1.isException {
                let exc = ctx.takeException()
                let msg = ctx.string(of: exc) ?? "?"
                ctx.release(exc)
                return (false, "setup threw: \(msg)")
            }
            ctx.release(r1)
            // Drain microtask queue — Promise .then() handlers fire here
            _ = ctx.drainMicrotasks()
            // Read the check value via native property access on the global
            let global = ctx.global
            let val = ctx.get(global, check)
            let got = ctx.string(of: val) ?? "undefined"
            ctx.release(val)
            if got == expect {
                return (true, "")
            } else {
                return (false, "expected \(expect), got \(got)")
            }
        }

        // All tests use globalThis.X to ensure variables persist across evals

        // 1. Basic .then() fires after drain
        var (ok, msg) = evalAndDrain(ctx, """
            globalThis.r1 = 'pending';
            Promise.resolve(42).then(function(v) { globalThis.r1 = 'got:' + v; });
            """, check: "r1", expect: "got:42")
        assert(ok, "Promise.resolve().then() fires after drain \(msg)")

        // 2. Chained .then()
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r2 = 'pending';
            Promise.resolve(1).then(function(v) { return v + 1; }).then(function(v) { globalThis.r2 = 'got:' + v; });
            """, check: "r2", expect: "got:2")
        assert(ok, "Chained .then() fires \(msg)")

        // 3. Promise.reject().catch()
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r3 = 'pending';
            Promise.reject('bad').catch(function(e) { globalThis.r3 = 'caught:' + e; });
            """, check: "r3", expect: "caught:bad")
        assert(ok, "Promise.reject().catch() fires \(msg)")

        // 4. new Promise with deferred resolve (simulates async callback)
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r4 = 'pending';
            globalThis.savedResolve4 = null;
            globalThis.p4 = new Promise(function(resolve, reject) { globalThis.savedResolve4 = resolve; });
            globalThis.p4.then(function(v) { globalThis.r4 = 'got:' + v; });
            """, check: "r4", expect: "pending")
        assert(ok, "Deferred Promise stays pending before resolve \(msg)")

        // Now resolve it and drain again
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.savedResolve4(99);
            """, check: "r4", expect: "got:99")
        assert(ok, "Deferred Promise resolves after savedResolve() \(msg)")

        // 5. Store resolve on a global object (like fetch pattern)
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r5 = 'pending';
            globalThis.store5 = {};
            globalThis.p5 = new Promise(function(resolve, reject) {
                globalThis.store5.resolve = resolve;
                globalThis.store5.reject = reject;
            });
            globalThis.p5.then(function(v) { globalThis.r5 = 'got:' + v; });
            """, check: "r5", expect: "pending")
        assert(ok, "Object-stored resolve: pending before call \(msg)")

        (ok, msg) = evalAndDrain(ctx, """
            globalThis.store5.resolve('hello');
            """, check: "r5", expect: "got:hello")
        assert(ok, "Object-stored resolve: fires after call \(msg)")

        // 6. .then() on already-resolved promise
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r7 = 'pending';
            globalThis.already7 = Promise.resolve(77);
            globalThis.already7.then(function(v) { globalThis.r7 = 'got:' + v; });
            """, check: "r7", expect: "got:77")
        assert(ok, "then() on already-resolved promise \(msg)")

        // 7. Fetch-like pattern: store resolve on globalThis, call later
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r8 = 'pending';
            globalThis.__testPending = {};
            globalThis.__testCallback = function(id, data) {
                var entry = globalThis.__testPending[id];
                if (entry) entry.resolve(data);
            };
            globalThis.p8 = new Promise(function(resolve, reject) {
                globalThis.__testPending[1] = { resolve: resolve, reject: reject };
            });
            globalThis.p8.then(function(v) { globalThis.r8 = 'got:' + v; });
            """, check: "r8", expect: "pending")
        assert(ok, "Fetch-like pattern: pending before callback \(msg)")

        (ok, msg) = evalAndDrain(ctx, """
            globalThis.__testCallback(1, 'response-data');
            """, check: "r8", expect: "got:response-data")
        assert(ok, "Fetch-like pattern: resolves after callback \(msg)")

        // 8b. Function declaration hoisting — function declared in eval must be
        //     accessible from Promise reaction jobs (async callbacks).
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r8b = 'pending';
            function hoistedFn(v) { globalThis.r8b = 'ok:' + v; }
            Promise.resolve('hoisted').then(function(v) { hoistedFn(v); });
            """, check: "r8b", expect: "ok:hoisted")
        assert(ok, "Function declaration hoisted to global \(msg)")

        // 8c. Nested .then() with function declaration + deferred resolve
        //     Uses globalThis.pass9 to avoid scope issues with the resolve call.
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r9 = 'pending';
            function pass9(v) { globalThis.r9 = 'ok:' + v; }
            globalThis.s9 = {};
            new Promise(function(res) { globalThis.s9.res = res; })
                .then(function(val) { pass9(val); })
                .catch(function(e) { globalThis.r9 = 'err:' + e.message; });
            """, check: "r9", expect: "pending")
        assert(ok, "Nested then + function decl: pending before resolve \(msg)")

        (ok, msg) = evalAndDrain(ctx, """
            globalThis.s9.res('deferred-value');
            """, check: "r9", expect: "ok:deferred-value")
        assert(ok, "Nested then + function decl: resolves with hoisted fn \(msg)")

        // 10. Async/await with deferred Promise (simulates fetch pattern)
        // The async function should SUSPEND at await, and resume when the
        // deferred Promise is resolved externally.
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r10 = 'pending';
            globalThis.s10 = {};
            globalThis.p10 = new Promise(function(resolve) { globalThis.s10.resolve = resolve; });
            async function af10() {
                var val = await globalThis.p10;
                return 'awaited:' + val;
            }
            af10().then(function(v) { globalThis.r10 = v; });
            """, check: "r10", expect: "pending")
        assert(ok, "Async/await deferred: pending before resolve \(msg)")

        (ok, msg) = evalAndDrain(ctx, """
            globalThis.s10.resolve(42);
            """, check: "r10", expect: "awaited:42")
        assert(ok, "Async/await deferred: resumes with resolved value \(msg)")

        // 11. Multiple sequential awaits with deferred Promises
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r11 = 'pending';
            globalThis.s11a = {}; globalThis.s11b = {};
            globalThis.pa = new Promise(function(r) { globalThis.s11a.resolve = r; });
            globalThis.pb = new Promise(function(r) { globalThis.s11b.resolve = r; });
            async function af11() {
                var a = await globalThis.pa;
                var b = await globalThis.pb;
                return a + ':' + b;
            }
            af11().then(function(v) { globalThis.r11 = v; });
            """, check: "r11", expect: "pending")
        assert(ok, "Multi-await deferred: pending \(msg)")

        (ok, msg) = evalAndDrain(ctx, """
            globalThis.s11a.resolve('first');
            """, check: "r11", expect: "pending")
        assert(ok, "Multi-await deferred: still pending after first resolve \(msg)")

        (ok, msg) = evalAndDrain(ctx, """
            globalThis.s11b.resolve('second');
            """, check: "r11", expect: "first:second")
        assert(ok, "Multi-await deferred: completes after second resolve \(msg)")

        // 12. Await on already-resolved Promise (should still work)
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r12 = 'pending';
            async function af12() { return await Promise.resolve(99); }
            af12().then(function(v) { globalThis.r12 = 'got:' + v; });
            """, check: "r12", expect: "got:99")
        assert(ok, "Async/await on already-resolved Promise \(msg)")

        // 13. Await on rejected Promise (try/catch)
        (ok, msg) = evalAndDrain(ctx, """
            globalThis.r13 = 'pending';
            async function af13() {
                try {
                    await Promise.reject('oops');
                    return 'no-catch';
                } catch(e) {
                    return 'caught:' + e;
                }
            }
            af13().then(function(v) { globalThis.r13 = v; });
            """, check: "r13", expect: "caught:oops")
        assert(ok, "Async/await rejected Promise with try/catch \(msg)")
    }
}
