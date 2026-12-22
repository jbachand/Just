// AsyncFetchBridge.swift: TEST-05. Port of JeffJSTestRunner.swift 7866-8210 (JeffJS 3689656); expected values unchanged.
// Microtasks drain with `ctx.drainMicrotasks()` where JeffJS called `ctx.rt.executePendingJobs()`.
// Registration and the known-failures list: AsyncGroups.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    // MARK: - FetchTest.html simulation (Response + nested .then + ctx.call)

    /// Simulates the exact FetchTest.html page flow:
    /// 1. Load Response/Headers polyfills
    /// 2. Set up __fetchPending / __fetchCallback / window.fetch (same polyfill)
    /// 3. Call fetch().then(r => r.text().then(body => ...))
    /// 4. Simulate native bridge callback via ctx.call() from Swift
    /// 5. Drain microtasks
    /// 6. Verify the .then() handlers fired
    mutating func testFetchBridgeCallPattern() {
        let (rt, ctx) = makeCtx()

        // ---- Polyfill setup (minimal Headers + Response + fetch callback) ----
        // Each polyfill block is a separate eval at global scope (not an IIFE)
        // so that `var` declarations hoist onto the global object.
        let polyfillSetup = ctx.eval(source: """
        // -- Minimal Headers --
        function Headers(init) {
            this._map = {};
            if (init && typeof init === 'object') {
              for (var key in init) {
                if (Object.prototype.hasOwnProperty.call(init, key))
                  this._map[String(key).toLowerCase()] = String(init[key]);
              }
            }
        }
        Headers.prototype.get = function(n) { var v = this._map[String(n).toLowerCase()]; return v !== undefined ? v : null; };
        Headers.prototype.set = function(n,v) { this._map[String(n).toLowerCase()] = String(v); };

        // -- Minimal Response (matches webAPIsPolyfill) --
        function Response(body, init) {
            var opts = init || {};
            if (body == null) { this._body = ''; this._bodyNull = true; }
            else if (typeof body === 'string') { this._body = body; this._bodyNull = false; }
            else { this._body = String(body); this._bodyNull = false; }
            this.status = opts.status !== undefined ? Number(opts.status) : 200;
            this.statusText = opts.statusText !== undefined ? String(opts.statusText) : '';
            this.ok = this.status >= 200 && this.status < 300;
            this.headers = new Headers(opts.headers);
            this.type = 'basic';
            this.url = opts.url || '';
            this.redirected = !!opts.redirected;
            this.bodyUsed = false;
        }
        Response.prototype._getBodyText = function() {
            if (this._body != null) return Promise.resolve(this._body);
            return Promise.resolve('');
        };
        Response.prototype.text = function() {
            if (this.bodyUsed) return Promise.reject(new TypeError('Body already consumed'));
            this.bodyUsed = true;
            return this._getBodyText();
        };
        Response.prototype.json = function() {
            return this.text().then(function(t) { return JSON.parse(t); });
        };

        // -- __fetchPending / __fetchCallback (same as fetchAndXHRPolyfill) --
        var __fetchPending = {};
        function __fetchCallback(requestID, resultJSON, errorText) {
            var entry = __fetchPending[requestID];
            if (!entry || entry.settled) return;
            entry.settled = true;
            delete __fetchPending[requestID];
            if (errorText) { entry.reject(new Error(String(errorText))); return; }
            var payload = {};
            try { payload = JSON.parse(String(resultJSON || '{}')); } catch(e) { entry.reject(e); return; }
            try {
              var headersMap = payload.headers || {};
              var bodyText = String(payload.body || '');
              var resp = new Response(bodyText, {
                status: Number(payload.status || 0),
                statusText: String(payload.statusText || ''),
                headers: headersMap
              });
              resp.url = String(payload.url || '');
              resp.redirected = !!payload.redirected;
              entry.resolve(resp);
            } catch(e2) { entry.reject(e2); }
        }

        // -- Mock __nativeFetch.startFetch (returns incrementing IDs) --
        var __nextReqID = 0;
        var __nativeFetch = {
            startFetch: function(requestPayload, callback) {
              __nextReqID++;
              return __nextReqID;
            },
            cancelFetch: function(id) {}
        };

        // -- fetch polyfill --
        function fetch(input, init) {
            return new Promise(function(resolve, reject) {
              var url = String(input || '');
              var options = init || {};
              var requestPayload = JSON.stringify({ url: url, options: options });
              var entry = { resolve: resolve, reject: reject, settled: false };
              var requestID = __nativeFetch.startFetch(requestPayload, __fetchCallback);
              entry.requestID = requestID;
              __fetchPending[requestID] = entry;
            });
        }
        """, filename: "<polyfill>", kind: .global)
        if polyfillSetup.isException {
            let exc = ctx.takeException()
            let msg = ctx.string(of: exc) ?? "?"
            ctx.release(exc)
            assert(false, "Polyfill setup threw: \(msg)")
            return
        }
        ctx.release(polyfillSetup)

        // Helper: simulate native bridge callback for a given requestID
        func simulateCallback(_ ctx: JustContext, requestID: Int, jsonPayload: String) {
            let global = ctx.global
            let cb = ctx.get(global, "__fetchCallback")
            let payload = ctx.string(jsonPayload)
            let result = ctx.call(cb, this: .undefined, args: [
                ctx.number(Double(requestID)),
                payload,
                .null
            ])
            ctx.release(payload); ctx.release(cb)
            if result.isException { let e = ctx.takeException(); ctx.release(e) }
            ctx.release(result)
            _ = ctx.drainMicrotasks()
        }

        let okPayload = #"{"ok":true,"status":200,"statusText":"OK","url":"https://httpbin.org/get","headers":{"content-type":"application/json"},"body":"{\"origin\":\"1.2.3.4\"}"}"#
        let postPayload = #"{"ok":true,"status":200,"statusText":"OK","url":"https://httpbin.org/post","headers":{},"body":"{\"data\":\"{\\\"hello\\\":\\\"world\\\"}\"}"}"#
        let jsonPayload = #"{"ok":true,"status":200,"statusText":"OK","url":"https://jsonplaceholder.typicode.com/todos/1","headers":{},"body":"{\"userId\":1,\"id\":1,\"title\":\"delectus aut autem\",\"completed\":false}"}"#

        // ========= Test 1: GET + r.text() — matches FetchTest.html test 1 =========
        do {
            let setup = ctx.eval(source: """
                globalThis.t1 = 'waiting';
                fetch('https://httpbin.org/get')
                    .then(function(r) {
                        return r.text().then(function(body) {
                            globalThis.t1 = 'GET ' + r.status + ':' + body.substring(0, 30);
                        });
                    })
                    .catch(function(e) { globalThis.t1 = 'FAIL:' + e.message; });
                """, filename: "<test1>", kind: .global)
            ctx.release(setup)
            _ = ctx.drainMicrotasks()

            let pre = globalString(ctx, "t1") ?? ""
            assert(pre == "waiting", "FetchTest1: pending before callback, got \(pre)")

            simulateCallback(ctx, requestID: 1, jsonPayload: okPayload)

            let got = globalString(ctx, "t1") ?? ""
            assert(got.hasPrefix("GET 200:"), "FetchTest1 GET+text: got \(got)")
        }

        // ========= Test 2: POST + r.text() — matches FetchTest.html test 2 =========
        do {
            let setup = ctx.eval(source: """
                globalThis.t2 = 'waiting';
                fetch('https://httpbin.org/post', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ hello: 'world' })
                })
                    .then(function(r) {
                        return r.text().then(function(body) {
                            globalThis.t2 = 'POST ' + r.status + ':' + body.substring(0, 30);
                        });
                    })
                    .catch(function(e) { globalThis.t2 = 'FAIL:' + e.message; });
                """, filename: "<test2>", kind: .global)
            ctx.release(setup)
            _ = ctx.drainMicrotasks()

            simulateCallback(ctx, requestID: 2, jsonPayload: postPayload)

            let got = globalString(ctx, "t2") ?? ""
            assert(got.hasPrefix("POST 200:"), "FetchTest2 POST+text: got \(got)")
        }

        // ========= Test 3: GET JSON + r.json() — matches FetchTest.html test 3 =========
        do {
            let setup = ctx.eval(source: """
                globalThis.t3 = 'waiting';
                fetch('https://jsonplaceholder.typicode.com/todos/1')
                    .then(function(r) {
                        return r.json().then(function(data) {
                            globalThis.t3 = 'JSON ' + r.status + ':' + JSON.stringify(data).substring(0, 30);
                        });
                    })
                    .catch(function(e) { globalThis.t3 = 'FAIL:' + e.message; });
                """, filename: "<test3>", kind: .global)
            ctx.release(setup)
            _ = ctx.drainMicrotasks()

            simulateCallback(ctx, requestID: 3, jsonPayload: jsonPayload)

            let got = globalString(ctx, "t3") ?? ""
            assert(got.hasPrefix("JSON 200:"), "FetchTest3 GET+json: got \(got)")
        }

        // ========= Test 4: Response constructor + property access =========
        do {
            let r = ctx.eval(source: """
                globalThis.t4 = 'pending';
                try {
                    var resp4 = new Response('hello world', { status: 200 });
                    var hasText = typeof resp4.text;
                    var body = resp4._body;
                    globalThis.t4 = hasText + ':' + body;
                } catch(e) { globalThis.t4 = 'ERR:' + e.message; }
                """, filename: "<test4>", kind: .global)
            ctx.release(r)
            let got = globalString(ctx, "t4") ?? ""
            assert(got == "function:hello world", "Response ctor + proto access: got \(got)")
        }

        // ========= Test 5: Promise.resolve from prototype method =========
        // Minimal repro: does calling Promise.resolve() inside a prototype method work?
        do {
            let r = ctx.eval(source: """
                globalThis.t5 = 'pending';
                globalThis.t5a = 'pending';
                globalThis.t5b = 'pending';

                // 5a: Direct Promise.resolve — known to work
                Promise.resolve('direct').then(function(v) { globalThis.t5a = v; });

                // 5b: isolated - return Promise from function
                globalThis.t5b = 'pending';

                // 5: Promise.resolve from a prototype method
                globalThis.t5 = 'still_pending';
                """, filename: "<test5>", kind: .global)
            ctx.release(r)
            _ = ctx.drainMicrotasks()
            let g5a = globalString(ctx, "t5a") ?? ""
            let g5b = globalString(ctx, "t5b") ?? ""
            let g5  = globalString(ctx, "t5") ?? ""
            assert(g5a == "direct", "Promise.resolve direct: got \(g5a)")
            // Step-by-step return value diagnostics
            let r5b1 = ctx.eval(source: "globalThis.t5b = 'step1'", filename: "<t>", kind: .global)
            ctx.release(r5b1)
            let r5b2 = ctx.eval(source: "function retNum() { return 42; }; globalThis.t5b = 'retNum=' + retNum();", filename: "<t>", kind: .global)
            if r5b2.isException { let e = ctx.takeException(); let m = ctx.string(of: e) ?? "?"; ctx.release(e); assert(false, "retNum threw: \(m)") }
            ctx.release(r5b2)
            let g5b_step1 = globalString(ctx, "t5b") ?? ""
            // Return a promise from a function
            // Now test Promise.resolve inside a function
            let r5b3 = ctx.eval(source: "function retProm() { return Promise.resolve('hello'); }; var rp = retProm(); globalThis.t5b = 'retProm=' + typeof rp;", filename: "<t>", kind: .global)
            let r5b3Exc = r5b3.isException
            var r5b3Msg = ""
            if r5b3Exc { let e = ctx.takeException(); r5b3Msg = ctx.string(of: e) ?? "?"; ctx.release(e) }
            ctx.release(r5b3)
            let g5b_step2 = globalString(ctx, "t5b") ?? ""
            // Also test: does Promise.resolve at top level work?
            let r5b4 = ctx.eval(source: "var rp2 = Promise.resolve('top'); globalThis.t5b = 'topProm=' + typeof rp2;", filename: "<t>", kind: .global)
            let r5b4Exc = r5b4.isException
            var r5b4Msg = ""
            if r5b4Exc { let e = ctx.takeException(); r5b4Msg = ctx.string(of: e) ?? "?"; ctx.release(e) }
            ctx.release(r5b4)
            let g5b_step3 = globalString(ctx, "t5b") ?? ""
            assert(g5b_step3.hasPrefix("topProm=object"), "Promise return: step1=\(g5b_step1) step2=\(g5b_step2)(exc=\(r5b3Exc):\(r5b3Msg)) step3=\(g5b_step3)(exc=\(r5b4Exc):\(r5b4Msg))")
            // Fresh context test: Promise.resolve from method — no polyfill loaded
            let freshRt = JustRuntime()
            let freshCtx = freshRt.newContext()
            let rFresh = freshCtx.eval(source: """
                globalThis.r = 'init';
                function helper() { return 42; }
                var o1 = { go: function() { return helper(); } };
                globalThis.r = 'fn=' + o1.go();
                var o2 = { go: function() { return Promise.resolve('hi'); } };
                var pp = o2.go();
                globalThis.r += ',prom=' + typeof pp;
                """, filename: "<fresh>", kind: .global)
            let freshExc = rFresh.isException
            var freshMsg = ""
            if freshExc { let e = freshCtx.takeException(); freshMsg = freshCtx.string(of: e) ?? "?"; freshCtx.release(e) }
            freshCtx.release(rFresh)
            let g5p = globalString(freshCtx, "r") ?? ""
            freshRt.teardown()
            assert(g5p == "fn=42,prom=object", "Promise.resolve from method (fresh): got \(g5p) exc=\(freshExc) msg=\(freshMsg)")
        }

        // ========= Test 6: Response.json() parses body =========
        do {
            let r = ctx.eval(source: """
                globalThis.t6 = 'pending';
                try {
                    var resp6 = new Response('{"a":1}', { status: 200 });
                    resp6.json().then(function(d) { globalThis.t6 = 'ok:' + d.a; })
                               .catch(function(e) { globalThis.t6 = 'catch:' + e; });
                } catch(e) { globalThis.t6 = 'ERR:' + e.message; }
                """, filename: "<test6>", kind: .global)
            ctx.release(r)
            _ = ctx.drainMicrotasks()
            let got = globalString(ctx, "t6") ?? ""
            assert(got == "ok:1", "Response.json() parse: got \(got)")
        }

        // ========= Test 7: Nested .then with closure capture of `r` =========
        do {
            let r = ctx.eval(source: """
                globalThis.t7 = 'pending';
                Promise.resolve(new Response('body7', { status: 201 }))
                    .then(function(r) {
                        return r.text().then(function(body) {
                            globalThis.t7 = r.status + ':' + body;
                        });
                    })
                    .catch(function(e) { globalThis.t7 = 'catch:' + e.message; });
                """, filename: "<test7>", kind: .global)
            ctx.release(r)
            _ = ctx.drainMicrotasks()
            let got = globalString(ctx, "t7") ?? ""
            assert(got == "201:body7", "Nested .then closure: got \(got)")
        }

        // ========= Test 8: Returned promise from .then() resolves outer chain =========
        do {
            let r = ctx.eval(source: """
                globalThis.t8 = 'pending';
                Promise.resolve('start')
                    .then(function(v) {
                        return Promise.resolve(v + '-inner');
                    })
                    .then(function(v) {
                        globalThis.t8 = v;
                    });
                """, filename: "<test8>", kind: .global)
            ctx.release(r)
            _ = ctx.drainMicrotasks()
            let got = globalString(ctx, "t8") ?? ""
            assert(got == "start-inner", "Returned promise resolves outer chain: got \(got)")
        }
    }
}
