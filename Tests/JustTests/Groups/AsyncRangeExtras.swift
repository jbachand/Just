// AsyncRangeExtras.swift: TEST-05. Port of JeffJSTestRunner.swift 8211-8447 (JeffJS 3689656); expected values unchanged.
// Microtasks drain with `ctx.drainMicrotasks()` where JeffJS called `ctx.rt.executePendingJobs()`.
// Registration and the known-failures list: AsyncGroups.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    // MARK: - Proxy has trap (style property detection)

    /// A numeric property key must denote the same property whether it is
    /// written as a number or as its canonical decimal string: `o[1]` and
    /// `o["1"]` are one property. Non-canonical spellings ("01", "1.0", " 1")
    /// and values at or above 2^31 stay ordinary string keys.
    mutating func testNumericPropertyKeys() {
        let (rt, ctx) = makeCtx()

        evalCheckBool(ctx, """
            var a = {}; a[1] = 'v';
            var b = {}; b['1'] = 'v';
            var c = {1: 'v'};
            a['1'] === 'v' && a[1] === 'v' &&
            b['1'] === 'v' && b[1] === 'v' &&
            c['1'] === 'v' && c[1] === 'v'
            """, expect: true)

        // One property, not two: last write wins and the key appears once.
        evalCheckBool(ctx, """
            var d = {}; d[1] = 'x'; d['1'] = 'y';
            d[1] === 'y' && d['1'] === 'y' &&
            Object.keys(d).length === 1 && Object.keys(d)[0] === '1' &&
            JSON.stringify(d) === '{"1":"y"}'
            """, expect: true)

        // `in`, delete and for-in agree with both spellings.
        evalCheckBool(ctx, """
            var e = {}; e[7] = 1;
            var seen = []; for (var k in e) seen.push(k);
            var ok = (7 in e) && ('7' in e) && seen.length === 1 && seen[0] === '7';
            delete e['7'];
            ok && !(7 in e) && !('7' in e)
            """, expect: true)

        // Non-canonical numeric spellings are distinct string keys.
        evalCheckBool(ctx, """
            var f = {};
            f['01'] = 'a'; f['1.0'] = 'b'; f[' 1'] = 'c'; f['-1'] = 'd'; f[1] = 'e';
            f['01'] === 'a' && f['1.0'] === 'b' && f[' 1'] === 'c' &&
            f['-1'] === 'd' && f[1] === 'e' && Object.keys(f).length === 5
            """, expect: true)

        // Above the tagged-int range the key stays a string atom, and both
        // spellings must still agree.
        evalCheckBool(ctx, """
            var g = {}; g[2147483648] = 'big'; g[4294967294] = 'max';
            g['2147483648'] === 'big' && g['4294967294'] === 'max' &&
            g[0] === undefined
            """, expect: true)

        // Property order: integer keys ascending before string keys.
        evalCheckBool(ctx, """
            var h = {}; h.z = 1; h[2] = 1; h.a = 1; h['1'] = 1; h[10] = 1;
            Object.keys(h).join(',') === '1,2,10,z,a'
            """, expect: true)

        _ = rt
    }

    mutating func testProxyHasTrap() {
        let (rt, ctx) = makeCtx()

        // Basic Proxy has trap — all in one eval
        evalCheckBool(ctx, """
            var obj = { a: 1 };
            var p = new Proxy(obj, {
                has: function(target, prop) {
                    if (prop === 'b') return true;
                    return prop in target;
                }
            });
            ('a' in p) && ('b' in p) && !('c' in p)
            """, expect: true)

        // Style-like Proxy with CSS property has trap — all in one eval
        evalCheckBool(ctx, """
            var styleTarget = { setProperty: function(){}, getPropertyValue: function(){ return ''; } };
            var cssSet = { animationIterationCount: 1, backgroundColor: 1, fontSize: 1 };
            var styleProxy = new Proxy(styleTarget, {
                has: function(target, prop) {
                    if (prop in target) return true;
                    if (typeof prop === 'string' && cssSet[prop]) return true;
                    return false;
                },
                get: function(target, prop) {
                    if (prop === 'setProperty' || prop === 'getPropertyValue') return target[prop];
                    return '';
                }
            });
            ('animationIterationCount' in styleProxy)
            """, expect: true)

        evalCheckBool(ctx, """
            var styleTarget2 = { setProperty: function(){}, getPropertyValue: function(){ return ''; } };
            var cssSet2 = { animationIterationCount: 1, backgroundColor: 1, fontSize: 1 };
            var sp2 = new Proxy(styleTarget2, {
                has: function(target, prop) {
                    if (prop in target) return true;
                    if (typeof prop === 'string' && cssSet2[prop]) return true;
                    return false;
                },
                get: function(target, prop) {
                    if (prop === 'setProperty' || prop === 'getPropertyValue') return target[prop];
                    return '';
                }
            });
            ('backgroundColor' in sp2) && ('fontSize' in sp2) && ('setProperty' in sp2) && !('nonexistent' in sp2)
            """, expect: true)

        // get returns empty string for CSS props (like browser behavior)
        evalCheckStr(ctx, """
            var st3 = { getPropertyValue: function(){ return ''; } };
            var sp3 = new Proxy(st3, {
                get: function(target, prop) {
                    if (prop === 'getPropertyValue') return target[prop];
                    return '';
                }
            });
            sp3.animationIterationCount
            """, expect: "")

        evalCheckStr(ctx, """
            var st4 = { getPropertyValue: function(){ return ''; } };
            var sp4 = new Proxy(st4, {
                get: function(target, prop) {
                    if (prop === 'getPropertyValue') return target[prop];
                    return '';
                }
            });
            sp4.backgroundColor
            """, expect: "")

        // React-DOM bootstrap path: guard against document/documentElement/style
        // becoming undefined while probing CSS properties.
        evalCheckStr(ctx, """
            var d = {
                documentElement: {
                    style: {
                        animationIterationCount: ''
                    }
                }
            };
            d.documentElement.style.animationIterationCount
            """, expect: "")

        evalCheckBool(ctx, """
            var d = {
                documentElement: {
                    style: {
                        animationIterationCount: ''
                    }
                }
            };
            d && d.documentElement && d.documentElement.style &&
            ('animationIterationCount' in d.documentElement.style)
            """, expect: true)
    }

    // MARK: - Trace Blocks (hot loop correctness)

    mutating func testTraceBlocks() {
        let (rt, ctx) = makeCtx()

        // Simple arithmetic accumulation loop
        evalCheck(ctx, "var sum = 0; for (var i = 0; i < 100; i++) { sum += i; } sum", expectInt: 4950)

        // Nested arithmetic loop
        evalCheck(ctx, """
            var sum = 0;
            for (var i = 0; i < 10; i++) {
                for (var j = 0; j < 10; j++) { sum += i * j; }
            }
            sum
            """, expectInt: 2025)

        // Countdown loop (decrement)
        evalCheck(ctx, "var n = 100; var count = 0; while (n > 0) { n--; count++; } count", expectInt: 100)

        // Loop with bitwise operations (all bits set = -1 as signed int32)
        evalCheck(ctx, "var x = 0; for (var i = 0; i < 32; i++) { x = x | (1 << i); } x", expectInt: -1)

        // Loop with comparison chain
        evalCheck(ctx, """
            var count = 0;
            for (var i = 0; i < 50; i++) { if (i >= 10 && i < 40) count++; }
            count
            """, expectInt: 30)

        // Loop with modulo
        evalCheck(ctx, """
            var sum = 0;
            for (var i = 0; i < 100; i++) { if (i % 3 === 0) sum += i; }
            sum
            """, expectInt: 1683)

        // While loop with multiple variables (fibonacci)
        evalCheck(ctx, """
            var a = 0, b = 1, n = 20, count = 0;
            while (count < n) { var t = a + b; a = b; b = t; count++; }
            a
            """, expectInt: 6765)

        // Loop with break
        evalCheck(ctx, """
            var sum = 0;
            for (var i = 0; i < 1000; i++) { if (i >= 50) break; sum += i; }
            sum
            """, expectInt: 1225)

        // Loop with continue
        evalCheck(ctx, """
            var sum = 0;
            for (var i = 0; i < 100; i++) { if (i % 2 !== 0) continue; sum += i; }
            sum
            """, expectInt: 2450)

        // Large iteration count (ensures hot threshold is exceeded)
        evalCheck(ctx, "var sum = 0; for (var i = 0; i < 10000; i++) { sum += i; } sum", expectInt: 49995000)

        // Loop with post-increment in expression
        evalCheck(ctx, "var arr = 0; var i = 0; while (i < 10) { arr += i++; } arr", expectInt: 45)

        // Negative numbers in loop
        evalCheck(ctx, "var sum = 0; for (var i = -50; i <= 50; i++) { sum += i; } sum", expectInt: 0)

        // Loop with multiplication (2^30 fits in int32)
        evalCheck(ctx, "var x = 1; for (var i = 0; i < 30; i++) { x = x * 2; } x", expectInt: 1073741824)

        // Let scoping in for loop
        evalCheck(ctx, """
            var sum = 0;
            for (let i = 0; i < 20; i++) { let x = i * 2; sum += x; }
            sum
            """, expectInt: 380)
    }
}
