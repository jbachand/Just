// AsyncModules.swift: TEST-05. Port of JeffJSTestRunner.swift 3372-3400, 8510-9710 (JeffJS 3689656); expected values unchanged.
// Microtasks drain with `ctx.drainMicrotasks()` where JeffJS called `ctx.rt.executePendingJobs()`.
// Registration and the known-failures list: AsyncGroups.swift.

import Foundation
@testable import Just

extension JustTestRunner {

    // MARK: - Modules

    mutating func testModules() {
        let (rt, ctx) = makeCtx()
        // Shared context — don't free per-test

        // Module detection
        assert(JustHelper.detectModule("import x from 'y'") == true, "detectModule: import")
        assert(JustHelper.detectModule("export default 42") == true, "detectModule: export")
        assert(JustHelper.detectModule("var x = 1") == false, "detectModule: non-module")
        assert(JustHelper.detectModule("  import x from 'y'") == true, "detectModule: leading whitespace")
        assert(JustHelper.detectModule("#!/usr/bin/env node\nimport x from 'y'") == true, "detectModule: shebang")
        assert(JustHelper.detectModule("function foo() {}") == false, "detectModule: function")
        assert(JustHelper.detectModule("") == false, "detectModule: empty")
        assert(JustHelper.detectModule("// comment\nvar x = 1") == false, "detectModule: comment then var")

        // Module eval flag exists
        assert(JustContext.Kind.module != JustContext.Kind.global, "JS_EVAL_TYPE_MODULE == 1")
        assert(JustContext.Kind.global == JustContext.Kind.global, "JS_EVAL_TYPE_GLOBAL == 0")

        // Basic module eval (may throw if module loading is not fully wired)
        // We test that the flag is accepted without crashing
        let result = ctx.eval(source: "var x = 42; x", filename: "<test>", kind: .global)
        if !result.isException {
            let v = ctx.toInt32(result)
            assert(v == 42, "module eval basic: got \(String(describing: v))")
        }
    }

    // MARK: - Modules and Import Patterns

    mutating func testModulesAndImportPatterns() {
        let (_, ctx) = makeCtx()

        // =====================================================================
        // 1. Dynamic import() simulation
        //    JeffJS rewrites import('specifier') to __dynamicImport('specifier', callerURL).
        //    Test the patterns that frameworks use.
        // =====================================================================

        // Basic __dynamicImport bridge setup and resolution
        evalCheck(ctx, """
            var __nativeModules = {};
            __nativeModules['test-mod'] = { default: 42 };
            var __dynamicImport = function(spec) { return Promise.resolve(__nativeModules[spec]); };
            var result = 0;
            __dynamicImport('test-mod').then(function(mod) { result = mod.default; });
            result
            """, expectInt: 0)

        // After microtask drain, result should be 42
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "result", expectInt: 42)

        // Dynamic import with named exports
        evalCheck(ctx, """
            __nativeModules['math-mod'] = { add: function(a, b) { return a + b; }, PI: 3 };
            var mathResult = 0;
            __dynamicImport('math-mod').then(function(mod) { mathResult = mod.add(10, 20); });
            mathResult
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "mathResult", expectInt: 30)

        // Dynamic import with module not found (undefined)
        evalCheckBool(ctx, """
            var notFoundResult = 'pending';
            __dynamicImport('nonexistent').then(function(mod) {
                notFoundResult = mod === undefined;
            });
            notFoundResult === 'pending'
            """, expect: true)
        _ = ctx.drainMicrotasks()
        evalCheckBool(ctx, "notFoundResult", expect: true)

        // Dynamic import chain - import then use result
        evalCheck(ctx, """
            __nativeModules['chain-mod'] = { default: function(x) { return x * 3; } };
            var chainResult = 0;
            __dynamicImport('chain-mod').then(function(mod) {
                return mod.default(7);
            }).then(function(val) {
                chainResult = val;
            });
            chainResult
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "chainResult", expectInt: 21)

        // Dynamic import returning object with multiple properties
        evalCheck(ctx, """
            __nativeModules['multi-mod'] = { a: 1, b: 2, c: 3, default: 100 };
            var multiSum = 0;
            __dynamicImport('multi-mod').then(function(mod) {
                multiSum = mod.a + mod.b + mod.c + mod.default;
            });
            0
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "multiSum", expectInt: 106)

        // =====================================================================
        // 2. Module namespace objects
        // =====================================================================

        // Basic exports object with multiple properties
        evalCheck(ctx, """
            var exports2 = {};
            exports2.foo = 1;
            exports2.bar = function() { return 2; };
            exports2.default = 'hello';
            Object.keys(exports2).length
            """, expectInt: 3)

        // Verify individual exports
        evalCheck(ctx, "exports2.foo", expectInt: 1)
        evalCheck(ctx, "exports2.bar()", expectInt: 2)
        evalCheckStr(ctx, "exports2.default", expect: "hello")

        // Exports with nested objects
        evalCheck(ctx, """
            var ns2 = {};
            ns2.utils = { helper: function() { return 10; } };
            ns2.constants = { MAX: 100, MIN: 0 };
            Object.keys(ns2).length
            """, expectInt: 2)
        evalCheck(ctx, "ns2.utils.helper()", expectInt: 10)
        evalCheck(ctx, "ns2.constants.MAX", expectInt: 100)

        // Module namespace with Symbol.toStringTag check
        evalCheckBool(ctx, """
            var nsObj = {};
            nsObj.x = 1;
            nsObj.y = 2;
            typeof nsObj === 'object'
            """, expect: true)

        // Verify exports are enumerable
        evalCheckStr(ctx, """
            var exp3 = {};
            exp3.alpha = 'a';
            exp3.beta = 'b';
            Object.keys(exp3).sort().join(',')
            """, expect: "alpha,beta")

        // =====================================================================
        // 3. CommonJS patterns (used by UMD bundles)
        // =====================================================================

        // UMD factory pattern - critical for React/Preact
        evalCheckStr(ctx, """
            (function(global, factory) {
                factory(global.TestLib = {});
            }(typeof globalThis !== 'undefined' ? globalThis : {}, function(exports) {
                exports.version = '1.0';
                exports.greet = function(n) { return 'hi ' + n; };
            }));
            TestLib.version
            """, expect: "1.0")
        evalCheckStr(ctx, "TestLib.greet('world')", expect: "hi world")

        // CommonJS module.exports pattern
        evalCheck(ctx, """
            var cjsMod = { exports: {} };
            (function(module, exports) {
                exports.value = 42;
                exports.compute = function(x) { return x * 2; };
            })(cjsMod, cjsMod.exports);
            cjsMod.exports.value
            """, expectInt: 42)
        evalCheck(ctx, "cjsMod.exports.compute(5)", expectInt: 10)

        // CommonJS module.exports replacement
        evalCheck(ctx, """
            var cjsMod2 = { exports: {} };
            (function(module) {
                module.exports = function(x) { return x + 1; };
            })(cjsMod2);
            cjsMod2.exports(9)
            """, expectInt: 10)

        // CommonJS require simulation
        evalCheck(ctx, """
            var moduleCache = {};
            function fakeRequire(name) { return moduleCache[name]; }
            moduleCache['utils'] = { add: function(a, b) { return a + b; } };
            moduleCache['config'] = { debug: false, version: 2 };
            fakeRequire('utils').add(3, 4)
            """, expectInt: 7)
        evalCheck(ctx, "fakeRequire('config').version", expectInt: 2)

        // UMD with AMD/CommonJS/global detection
        evalCheckStr(ctx, """
            var umdResult = '';
            (function(root, factory) {
                if (typeof umdDefine === 'function' && umdDefine.amd) {
                    umdResult = 'amd';
                } else if (typeof umdExports === 'object') {
                    umdResult = 'commonjs';
                } else {
                    root.MyUMDLib = factory();
                    umdResult = 'global';
                }
            }(typeof globalThis !== 'undefined' ? globalThis : {}, function() {
                return { name: 'MyLib' };
            }));
            umdResult
            """, expect: "global")

        // Nested UMD factory with dependency injection
        evalCheckStr(ctx, """
            var DepA = { name: 'A' };
            var DepB = { name: 'B' };
            (function(global, factory) {
                factory(global.ComposedLib = {}, DepA, DepB);
            }(typeof globalThis !== 'undefined' ? globalThis : {}, function(exports, a, b) {
                exports.combined = a.name + '+' + b.name;
            }));
            ComposedLib.combined
            """, expect: "A+B")

        // =====================================================================
        // 4. Circular reference patterns
        // =====================================================================

        // Basic circular reference
        evalCheckBool(ctx, """
            var modA = {};
            var modB = {};
            modA.getB = function() { return modB; };
            modB.getA = function() { return modA; };
            modA.getB() === modB
            """, expect: true)
        evalCheckBool(ctx, "modB.getA() === modA", expect: true)

        // Circular reference with data
        evalCheck(ctx, """
            var circA = { name: 'A' };
            var circB = { name: 'B' };
            circA.partner = circB;
            circB.partner = circA;
            circA.partner.partner.partner.name === 'B' ? 1 : 0
            """, expectInt: 1)

        // Circular reference through arrays
        evalCheckBool(ctx, """
            var arrA = [];
            var arrB = [];
            arrA.push(arrB);
            arrB.push(arrA);
            arrA[0] === arrB
            """, expect: true)
        evalCheckBool(ctx, "arrB[0] === arrA", expect: true)

        // Circular reference with functions
        evalCheck(ctx, """
            var fModA = {};
            var fModB = {};
            fModA.getValue = function() { return fModB.value; };
            fModB.value = 55;
            fModB.getValue = function() { return fModA.result; };
            fModA.result = fModA.getValue();
            fModA.result
            """, expectInt: 55)

        // Three-way circular reference
        evalCheckBool(ctx, """
            var c1 = {}, c2 = {}, c3 = {};
            c1.next = c2;
            c2.next = c3;
            c3.next = c1;
            c1.next.next.next === c1
            """, expect: true)
        evalCheckBool(ctx, "c1.next.next.next.next.next.next === c1", expect: true)

        // =====================================================================
        // 5. Re-export patterns
        // =====================================================================

        // Basic re-export using Object.keys + forEach
        evalCheck(ctx, """
            var original = { foo: 1, bar: 2, baz: 3 };
            var reexported = {};
            Object.keys(original).forEach(function(k) { reexported[k] = original[k]; });
            reexported.foo + reexported.bar + reexported.baz
            """, expectInt: 6)

        // Re-export with filtering
        evalCheck(ctx, """
            var srcMod = { a: 1, b: 2, c: 3, _internal: 99 };
            var pubExports = {};
            Object.keys(srcMod).forEach(function(k) {
                if (k[0] !== '_') pubExports[k] = srcMod[k];
            });
            Object.keys(pubExports).length
            """, expectInt: 3)

        // Re-export with renaming
        evalCheck(ctx, """
            var origMod = { foo: 10 };
            var renamed = {};
            renamed.bar = origMod.foo;
            renamed.bar
            """, expectInt: 10)

        // Star re-export pattern (Object.assign)
        evalCheck(ctx, """
            var starSrc = { x: 1, y: 2 };
            var starDest = { z: 3 };
            Object.assign(starDest, starSrc);
            starDest.x + starDest.y + starDest.z
            """, expectInt: 6)

        // Re-export with Object.getOwnPropertyNames
        evalCheck(ctx, """
            var propSrc = {};
            Object.defineProperty(propSrc, 'visible', { value: 10, enumerable: true });
            Object.defineProperty(propSrc, 'hidden', { value: 20, enumerable: false });
            Object.getOwnPropertyNames(propSrc).length
            """, expectInt: 2)

        // =====================================================================
        // 6. Default export patterns
        // =====================================================================

        // Function as default export
        evalCheck(ctx, """
            var mod6 = { default: function() { return 42; }, __esModule: true };
            mod6.default()
            """, expectInt: 42)
        evalCheckBool(ctx, "mod6.__esModule", expect: true)

        // Class-like constructor as default export
        evalCheckBool(ctx, """
            var ClassMod = { default: function MyClass(x) { this.x = x; }, __esModule: true };
            var inst6 = new ClassMod.default(5);
            inst6.x === 5
            """, expect: true)

        // Default export with named exports alongside
        evalCheck(ctx, """
            var mixedMod = {
                default: function() { return 'default'; },
                helper: function(x) { return x * 2; },
                CONSTANT: 99,
                __esModule: true
            };
            mixedMod.helper(mixedMod.CONSTANT)
            """, expectInt: 198)

        // Default export that is an object
        evalCheck(ctx, """
            var objDefault = { default: { a: 1, b: 2, c: 3 }, __esModule: true };
            objDefault.default.a + objDefault.default.b + objDefault.default.c
            """, expectInt: 6)

        // Default export that is a primitive
        evalCheck(ctx, """
            var primDefault = { default: 42, __esModule: true };
            primDefault.default
            """, expectInt: 42)
        evalCheckStr(ctx, """
            var strDefault = { default: 'hello', __esModule: true };
            strDefault.default
            """, expect: "hello")

        // =====================================================================
        // 7. Named exports with Object.defineProperty
        // =====================================================================

        // __esModule marker
        evalCheckBool(ctx, """
            var exp7 = {};
            Object.defineProperty(exp7, '__esModule', { value: true });
            exp7.__esModule
            """, expect: true)

        // Getter-based export
        evalCheck(ctx, """
            var exp7b = {};
            Object.defineProperty(exp7b, '__esModule', { value: true });
            Object.defineProperty(exp7b, 'foo', { get: function() { return 1; }, enumerable: true });
            exp7b.foo
            """, expectInt: 1)

        // Multiple defineProperty exports
        evalCheck(ctx, """
            var exp7c = {};
            Object.defineProperty(exp7c, '__esModule', { value: true });
            Object.defineProperty(exp7c, 'a', { get: function() { return 10; }, enumerable: true });
            Object.defineProperty(exp7c, 'b', { get: function() { return 20; }, enumerable: true });
            Object.defineProperty(exp7c, 'c', { get: function() { return 30; }, enumerable: true });
            exp7c.a + exp7c.b + exp7c.c
            """, expectInt: 60)

        // Non-enumerable __esModule should not appear in Object.keys
        evalCheck(ctx, """
            var exp7d = {};
            Object.defineProperty(exp7d, '__esModule', { value: true, enumerable: false });
            exp7d.x = 1;
            exp7d.y = 2;
            Object.keys(exp7d).length
            """, expectInt: 2)

        // Configurable vs non-configurable exports
        evalCheckBool(ctx, """
            var exp7e = {};
            Object.defineProperty(exp7e, 'fixed', { value: 42, configurable: false, writable: false });
            exp7e.fixed === 42
            """, expect: true)

        // Writable: false should prevent assignment
        evalCheck(ctx, """
            var exp7f = {};
            Object.defineProperty(exp7f, 'readonly', { value: 100, writable: false });
            exp7f.readonly = 999;
            exp7f.readonly
            """, expectInt: 100)

        // =====================================================================
        // 8. Module interop helpers (babel/typescript output patterns)
        // =====================================================================

        // _interopRequireDefault with __esModule
        evalCheck(ctx, """
            function _interopRequireDefault(obj) {
                return obj && obj.__esModule ? obj : { default: obj };
            }
            var esMod8 = { __esModule: true, value: 42 };
            _interopRequireDefault(esMod8).value
            """, expectInt: 42)

        // _interopRequireDefault without __esModule wraps in {default: obj}
        evalCheck(ctx, """
            var plainMod8 = { value: 99 };
            _interopRequireDefault(plainMod8).default.value
            """, expectInt: 99)

        // _interopRequireDefault with function
        evalCheck(ctx, """
            var fnMod8 = function() { return 7; };
            _interopRequireDefault(fnMod8).default()
            """, expectInt: 7)

        // _interopRequireDefault with null/undefined
        evalCheckBool(ctx, """
            var nullResult8 = _interopRequireDefault(null);
            nullResult8.default === null
            """, expect: true)
        evalCheckBool(ctx, """
            var undefResult8 = _interopRequireDefault(undefined);
            undefResult8.default === undefined
            """, expect: true)

        // _interopRequireWildcard with __esModule
        evalCheck(ctx, """
            function _interopRequireWildcard(obj) {
                if (obj && obj.__esModule) return obj;
                var newObj = {};
                if (obj != null) {
                    for (var key in obj) {
                        if (Object.prototype.hasOwnProperty.call(obj, key)) newObj[key] = obj[key];
                    }
                }
                newObj.default = obj;
                return newObj;
            }
            var esMod8w = { __esModule: true, x: 10, y: 20 };
            _interopRequireWildcard(esMod8w).x + _interopRequireWildcard(esMod8w).y
            """, expectInt: 30)

        // _interopRequireWildcard without __esModule copies properties and sets default
        evalCheck(ctx, """
            var plainMod8w = { a: 5, b: 6 };
            var wild8 = _interopRequireWildcard(plainMod8w);
            wild8.a + wild8.b
            """, expectInt: 11)
        evalCheckBool(ctx, "wild8.default === plainMod8w", expect: true)

        // _interopRequireWildcard with null
        evalCheckBool(ctx, """
            var wildNull = _interopRequireWildcard(null);
            wildNull.default === null
            """, expect: true)

        // Babel _extends helper
        evalCheck(ctx, """
            var _extends = Object.assign || function(target) {
                for (var i = 1; i < arguments.length; i++) {
                    var source = arguments[i];
                    for (var key in source) {
                        if (Object.prototype.hasOwnProperty.call(source, key)) {
                            target[key] = source[key];
                        }
                    }
                }
                return target;
            };
            var extended = _extends({}, { a: 1 }, { b: 2 });
            extended.a + extended.b
            """, expectInt: 3)

        // TypeScript __exportStar pattern
        evalCheck(ctx, """
            var __exportStar = function(from, to) {
                for (var key in from) {
                    if (key !== 'default' && !Object.prototype.hasOwnProperty.call(to, key)) {
                        to[key] = from[key];
                    }
                }
                return to;
            };
            var src8 = { a: 1, b: 2, default: 99 };
            var dest8 = { c: 3 };
            __exportStar(src8, dest8);
            dest8.a + dest8.b + dest8.c
            """, expectInt: 6)
        // default should NOT be copied
        evalCheckBool(ctx, "dest8.default === undefined", expect: true)

        // =====================================================================
        // 9. Object.assign for module merging
        // =====================================================================

        // Basic merge
        evalCheck(ctx, """
            var target9 = {};
            var source9a = { a: 1, b: 2 };
            var source9b = { b: 3, c: 4 };
            Object.assign(target9, source9a, source9b);
            target9.a
            """, expectInt: 1)
        evalCheck(ctx, "target9.b", expectInt: 3)  // overwritten by source9b
        evalCheck(ctx, "target9.c", expectInt: 4)

        // Object.assign returns target
        evalCheckBool(ctx, """
            var t9 = {};
            var ret9 = Object.assign(t9, { x: 1 });
            ret9 === t9
            """, expect: true)

        // Object.assign with empty sources
        evalCheck(ctx, """
            var t9b = { a: 1 };
            Object.assign(t9b, {}, {}, { b: 2 });
            t9b.a + t9b.b
            """, expectInt: 3)

        // Object.assign only copies own enumerable properties
        evalCheck(ctx, """
            var src9 = {};
            Object.defineProperty(src9, 'visible', { value: 10, enumerable: true });
            Object.defineProperty(src9, 'hidden', { value: 20, enumerable: false });
            var dest9b = {};
            Object.assign(dest9b, src9);
            dest9b.visible
            """, expectInt: 10)
        evalCheckBool(ctx, "dest9b.hidden === undefined", expect: true)

        // Object.assign with string source
        evalCheck(ctx, """
            var t9c = {};
            Object.assign(t9c, 'hi');
            t9c['0'] === 'h' ? 1 : 0
            """, expectInt: 1)

        // Multiple source merge order
        evalCheck(ctx, """
            var t9d = Object.assign({}, { x: 1 }, { x: 2 }, { x: 3 });
            t9d.x
            """, expectInt: 3)

        // =====================================================================
        // 10. Symbol.toStringTag for module objects
        // =====================================================================

        // Symbol.toStringTag sets Object.prototype.toString output
        evalCheckBool(ctx, """
            var mod10 = {};
            Object.defineProperty(mod10, Symbol.toStringTag, { value: 'Module' });
            Object.prototype.toString.call(mod10) === '[object Module]'
            """, expect: true)

        // Without Symbol.toStringTag, toString gives [object Object]
        evalCheckStr(ctx, """
            var plain10 = {};
            Object.prototype.toString.call(plain10)
            """, expect: "[object Object]")

        // Custom toStringTag value
        evalCheckBool(ctx, """
            var custom10 = {};
            Object.defineProperty(custom10, Symbol.toStringTag, { value: 'CustomModule' });
            Object.prototype.toString.call(custom10) === '[object CustomModule]'
            """, expect: true)

        // Symbol.toStringTag on built-ins
        evalCheckBool(ctx, """
            typeof Symbol.toStringTag === 'symbol'
            """, expect: true)

        // =====================================================================
        // 11. Frozen/sealed module objects
        // =====================================================================

        // Object.freeze
        evalCheck(ctx, """
            var frozen11 = { x: 1, y: 2 };
            Object.freeze(frozen11);
            frozen11.x
            """, expectInt: 1)
        evalCheckBool(ctx, "Object.isFrozen(frozen11)", expect: true)

        // Assignment to frozen object silently fails (non-strict)
        evalCheck(ctx, """
            frozen11.z = 3;
            frozen11.z === undefined ? 1 : 0
            """, expectInt: 1)

        // Frozen object properties cannot be changed
        evalCheck(ctx, """
            frozen11.x = 999;
            frozen11.x
            """, expectInt: 1)

        // Object.seal
        evalCheck(ctx, """
            var sealed11 = { a: 10, b: 20 };
            Object.seal(sealed11);
            sealed11.a
            """, expectInt: 10)
        evalCheckBool(ctx, "Object.isSealed(sealed11)", expect: true)

        // Sealed objects allow value changes but not new properties
        evalCheck(ctx, """
            sealed11.a = 99;
            sealed11.a
            """, expectInt: 99)
        evalCheck(ctx, """
            sealed11.newProp = 1;
            sealed11.newProp === undefined ? 1 : 0
            """, expectInt: 1)

        // Object.preventExtensions
        evalCheckBool(ctx, """
            var noExt11 = { x: 1 };
            Object.preventExtensions(noExt11);
            Object.isExtensible(noExt11) === false
            """, expect: true)

        // Frozen empty object
        evalCheckBool(ctx, """
            var emptyFrozen = Object.freeze({});
            Object.isFrozen(emptyFrozen)
            """, expect: true)

        // Object.freeze returns the same object
        evalCheckBool(ctx, """
            var obj11 = { a: 1 };
            Object.freeze(obj11) === obj11
            """, expect: true)

        // =====================================================================
        // 12. Getter-based live bindings (ES module semantics)
        // =====================================================================

        // Basic live binding
        evalCheck(ctx, """
            var _value12 = 1;
            var mod12 = {};
            Object.defineProperty(mod12, 'value', {
                get: function() { return _value12; },
                enumerable: true,
                configurable: true
            });
            mod12.value
            """, expectInt: 1)

        // Mutating backing variable updates the getter result
        evalCheck(ctx, """
            _value12 = 2;
            mod12.value
            """, expectInt: 2)

        evalCheck(ctx, """
            _value12 = 100;
            mod12.value
            """, expectInt: 100)

        // Multiple live bindings
        evalCheck(ctx, """
            var _x12 = 10;
            var _y12 = 20;
            var liveMod = {};
            Object.defineProperty(liveMod, 'x', { get: function() { return _x12; }, enumerable: true });
            Object.defineProperty(liveMod, 'y', { get: function() { return _y12; }, enumerable: true });
            liveMod.x + liveMod.y
            """, expectInt: 30)
        evalCheck(ctx, """
            _x12 = 100;
            _y12 = 200;
            liveMod.x + liveMod.y
            """, expectInt: 300)

        // Live binding with function
        evalCheck(ctx, """
            var _counter12 = 0;
            var counterMod = {};
            Object.defineProperty(counterMod, 'count', {
                get: function() { return _counter12; },
                enumerable: true
            });
            _counter12 = 5;
            counterMod.count
            """, expectInt: 5)

        // Getter and setter live binding
        evalCheck(ctx, """
            var _gs12 = 0;
            var gsMod12 = {};
            Object.defineProperty(gsMod12, 'val', {
                get: function() { return _gs12; },
                set: function(v) { _gs12 = v; },
                enumerable: true
            });
            gsMod12.val = 77;
            _gs12
            """, expectInt: 77)

        // =====================================================================
        // 13. for...in / Object.keys on module objects
        // =====================================================================

        // Enumerable vs non-enumerable with Object.keys
        evalCheck(ctx, """
            var mod13 = {};
            Object.defineProperty(mod13, 'a', { value: 1, enumerable: true });
            Object.defineProperty(mod13, 'b', { value: 2, enumerable: true });
            Object.defineProperty(mod13, '_private', { value: 3, enumerable: false });
            Object.keys(mod13).length
            """, expectInt: 2)

        // for...in only iterates enumerable properties
        evalCheck(ctx, """
            var count13 = 0;
            for (var k in mod13) count13++;
            count13
            """, expectInt: 2)

        // Object.keys returns only own enumerable
        evalCheckStr(ctx, """
            Object.keys(mod13).sort().join(',')
            """, expect: "a,b")

        // for...in includes prototype chain
        evalCheck(ctx, """
            var proto13 = { inherited: true };
            var child13 = Object.create(proto13);
            child13.own = 1;
            var forInCount = 0;
            for (var k in child13) forInCount++;
            forInCount
            """, expectInt: 2)

        // Object.keys does NOT include prototype chain
        evalCheck(ctx, """
            Object.keys(child13).length
            """, expectInt: 1)

        // hasOwnProperty filter in for...in
        evalCheck(ctx, """
            var ownCount13 = 0;
            for (var k in child13) {
                if (child13.hasOwnProperty(k)) ownCount13++;
            }
            ownCount13
            """, expectInt: 1)

        // Object.getOwnPropertyNames includes non-enumerable
        evalCheck(ctx, """
            var full13 = {};
            Object.defineProperty(full13, 'vis', { value: 1, enumerable: true });
            Object.defineProperty(full13, 'hid', { value: 2, enumerable: false });
            Object.getOwnPropertyNames(full13).length
            """, expectInt: 2)

        // =====================================================================
        // 14. Prototype-free module objects
        // =====================================================================

        // Object.create(null) has no prototype
        evalCheck(ctx, """
            var mod14 = Object.create(null);
            mod14.foo = 1;
            mod14.bar = 2;
            Object.keys(mod14).length
            """, expectInt: 2)

        // for...in on prototype-free object (no Object.prototype pollution)
        evalCheck(ctx, """
            var keys14 = [];
            for (var k in mod14) keys14.push(k);
            keys14.length
            """, expectInt: 2)

        // No hasOwnProperty on null-prototype object
        evalCheckBool(ctx, """
            mod14.hasOwnProperty === undefined
            """, expect: true)

        // But Object.prototype.hasOwnProperty.call still works
        evalCheckBool(ctx, """
            Object.prototype.hasOwnProperty.call(mod14, 'foo')
            """, expect: true)
        evalCheckBool(ctx, """
            Object.prototype.hasOwnProperty.call(mod14, 'baz')
            """, expect: false)

        // Null-prototype object with many properties
        evalCheck(ctx, """
            var big14 = Object.create(null);
            for (var i = 0; i < 10; i++) big14['key' + i] = i;
            Object.keys(big14).length
            """, expectInt: 10)

        // No toString on null-prototype object
        evalCheckBool(ctx, """
            mod14.toString === undefined
            """, expect: true)

        // =====================================================================
        // 15. UMD detection patterns
        // =====================================================================

        // typeof checks that UMD wrappers use
        evalCheckBool(ctx, "typeof module === 'undefined'", expect: true)
        evalCheckBool(ctx, "typeof define === 'undefined'", expect: true)
        evalCheckBool(ctx, "typeof globalThis === 'object'", expect: true)

        // typeof on undeclared variable should not throw
        evalCheckStr(ctx, "typeof undeclaredVar123", expect: "undefined")
        evalCheckStr(ctx, "typeof undefined", expect: "undefined")
        evalCheckStr(ctx, "typeof null", expect: "object")
        evalCheckStr(ctx, "typeof 42", expect: "number")
        evalCheckStr(ctx, "typeof 'hello'", expect: "string")
        evalCheckStr(ctx, "typeof true", expect: "boolean")
        evalCheckStr(ctx, "typeof function(){}", expect: "function")
        evalCheckStr(ctx, "typeof {}", expect: "object")
        evalCheckStr(ctx, "typeof []", expect: "object")
        evalCheckStr(ctx, "typeof Symbol('s')", expect: "symbol")

        // UMD-style conditional assignment
        evalCheckBool(ctx, """
            var umdGlobal = typeof globalThis !== 'undefined' ? globalThis
                          : typeof window !== 'undefined' ? window
                          : typeof global !== 'undefined' ? global
                          : {};
            typeof umdGlobal === 'object'
            """, expect: true)

        // =====================================================================
        // 16. IIFE module patterns
        // =====================================================================

        // Basic IIFE with return value
        evalCheck(ctx, """
            var result16 = (function() { return 42; })();
            result16
            """, expectInt: 42)

        // IIFE with arguments
        evalCheck(ctx, """
            var result16b = (function(a, b) { return a + b; })(10, 20);
            result16b
            """, expectInt: 30)

        // IIFE modifying external state
        evalCheck(ctx, """
            var counter16 = { count: 0 };
            (function(c) { c.count = 42; })(counter16);
            counter16.count
            """, expectInt: 42)

        // Nested IIFE
        evalCheck(ctx, """
            var nested16 = (function() {
                return (function() {
                    return (function() { return 7; })();
                })();
            })();
            nested16
            """, expectInt: 7)

        // IIFE with closure
        evalCheck(ctx, """
            var inc16 = (function() {
                var count = 0;
                return function() { return ++count; };
            })();
            inc16() + inc16() + inc16()
            """, expectInt: 6)

        // IIFE creating a module namespace
        evalCheck(ctx, """
            var myMod16 = (function() {
                var private16 = 10;
                return {
                    getPrivate: function() { return private16; },
                    setPrivate: function(v) { private16 = v; }
                };
            })();
            myMod16.getPrivate()
            """, expectInt: 10)
        evalCheck(ctx, """
            myMod16.setPrivate(99);
            myMod16.getPrivate()
            """, expectInt: 99)

        // IIFE with this binding
        evalCheck(ctx, """
            var iife16this = (function() { return typeof this; }).call({});
            iife16this === 'object' ? 1 : 0
            """, expectInt: 1)

        // void IIFE
        evalCheckBool(ctx, """
            void function() { var x = 1; }();
            true
            """, expect: true)

        // =====================================================================
        // 17. new with member expressions (module-context patterns)
        // =====================================================================

        // React.Component pattern
        evalCheckBool(ctx, """
            var React17 = { Component: function() { this.isComponent = true; } };
            React17.Component.prototype.render = function() { return null; };
            var comp17 = new React17.Component();
            comp17.isComponent
            """, expect: true)
        evalCheckStr(ctx, "typeof comp17.render", expect: "function")
        evalCheckBool(ctx, "comp17 instanceof React17.Component", expect: true)

        // new with nested namespace
        evalCheck(ctx, """
            var lib17 = { sub: { Klass: function(v) { this.v = v; } } };
            var inst17 = new lib17.sub.Klass(33);
            inst17.v
            """, expectInt: 33)

        // new with computed property
        evalCheck(ctx, """
            var ctorName = 'MyClass';
            var ns17 = {};
            ns17[ctorName] = function(x) { this.x = x; };
            var inst17b = new ns17[ctorName](55);
            inst17b.x
            """, expectInt: 55)

        // new with prototype chain setup
        evalCheckBool(ctx, """
            var Animal = function(name) { this.name = name; };
            Animal.prototype.speak = function() { return this.name + ' speaks'; };
            var pet = new Animal('Rex');
            pet.speak() === 'Rex speaks'
            """, expect: true)

        // new with constructor returning object
        evalCheck(ctx, """
            var Factory17 = function() { return { custom: 77 }; };
            var made17 = new Factory17();
            made17.custom
            """, expectInt: 77)

        // Constructor inheritance pattern
        evalCheckBool(ctx, """
            var Base17 = function(x) { this.x = x; };
            var Derived17 = function(x, y) { Base17.call(this, x); this.y = y; };
            Derived17.prototype = Object.create(Base17.prototype);
            Derived17.prototype.constructor = Derived17;
            var d17 = new Derived17(1, 2);
            d17.x === 1 && d17.y === 2 && d17 instanceof Base17
            """, expect: true)

        // =====================================================================
        // 18. Promise-based module loading
        // =====================================================================

        // Basic promise resolution for module loading
        evalCheck(ctx, """
            var loaded18 = 0;
            Promise.resolve({ default: 42 }).then(function(mod) {
                loaded18 = mod.default;
            });
            loaded18
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "loaded18", expectInt: 42)

        // Promise.all for loading multiple modules
        evalCheck(ctx, """
            var allLoaded18 = 0;
            Promise.all([
                Promise.resolve({ value: 1 }),
                Promise.resolve({ value: 2 }),
                Promise.resolve({ value: 3 })
            ]).then(function(mods) {
                allLoaded18 = mods[0].value + mods[1].value + mods[2].value;
            });
            allLoaded18
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "allLoaded18", expectInt: 6)

        // Promise chain simulating async module init
        evalCheck(ctx, """
            var initResult18 = 0;
            Promise.resolve({ create: function() { return { ready: true, val: 88 }; } })
                .then(function(factory) { return factory.create(); })
                .then(function(instance) { initResult18 = instance.val; });
            initResult18
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "initResult18", expectInt: 88)

        // Promise.resolve with immediate value
        evalCheck(ctx, """
            var pVal18 = 0;
            Promise.resolve(55).then(function(v) { pVal18 = v; });
            pVal18
            """, expectInt: 0)
        _ = ctx.drainMicrotasks()
        evalCheck(ctx, "pVal18", expectInt: 55)

        // Promise rejection for module load failure
        evalCheck(ctx, """
            var errMsg18 = '';
            Promise.reject(new Error('module not found')).catch(function(e) {
                errMsg18 = e.message;
            });
            errMsg18 === '' ? 1 : 0
            """, expectInt: 1)
        _ = ctx.drainMicrotasks()
        evalCheckStr(ctx, "errMsg18", expect: "module not found")

        // =====================================================================
        // 19. WeakMap/Map for module caches
        // =====================================================================

        // Map as module cache
        evalCheck(ctx, """
            var cache19 = new Map();
            cache19.set('mod-a', { value: 1 });
            cache19.set('mod-b', { value: 2 });
            cache19.get('mod-a').value
            """, expectInt: 1)
        evalCheck(ctx, "cache19.size", expectInt: 2)
        evalCheckBool(ctx, "cache19.has('mod-b')", expect: true)
        evalCheckBool(ctx, "cache19.has('mod-c')", expect: false)

        // Map with delete
        evalCheckBool(ctx, """
            cache19.delete('mod-a');
            cache19.has('mod-a')
            """, expect: false)
        evalCheck(ctx, "cache19.size", expectInt: 1)

        // Map iteration
        evalCheck(ctx, """
            var iterMap19 = new Map();
            iterMap19.set('x', 10);
            iterMap19.set('y', 20);
            iterMap19.set('z', 30);
            var sum19 = 0;
            iterMap19.forEach(function(v) { sum19 += v; });
            sum19
            """, expectInt: 60)

        // Map with object keys (module instance as cache key)
        evalCheckBool(ctx, """
            var objKey19 = {};
            var objCache19 = new Map();
            objCache19.set(objKey19, 'cached');
            objCache19.get(objKey19) === 'cached'
            """, expect: true)

        // WeakMap for module caches (no size property)
        evalCheckBool(ctx, """
            var wm19 = new WeakMap();
            var key19a = {};
            var key19b = {};
            wm19.set(key19a, { loaded: true });
            wm19.set(key19b, { loaded: false });
            wm19.get(key19a).loaded
            """, expect: true)
        evalCheckBool(ctx, "wm19.has(key19a)", expect: true)
        evalCheckBool(ctx, "wm19.has({})", expect: false)

        // WeakMap delete
        evalCheckBool(ctx, """
            wm19.delete(key19a);
            wm19.has(key19a)
            """, expect: false)

        // =====================================================================
        // 20. Accessor property patterns used by bundlers
        // =====================================================================

        // Webpack-style module accessor
        evalCheck(ctx, """
            var __webpack_modules__ = {};
            __webpack_modules__['./foo'] = function(module, exports) {
                exports.bar = 42;
            };
            var wpModule = { exports: {} };
            __webpack_modules__['./foo'](wpModule, wpModule.exports);
            wpModule.exports.bar
            """, expectInt: 42)

        // Webpack-style require with cache
        evalCheck(ctx, """
            var __wp_cache__ = {};
            var __wp_mods__ = {};
            __wp_mods__['a'] = function(mod, exp) { exp.val = 100; };
            __wp_mods__['b'] = function(mod, exp) { exp.val = 200; };
            function __wp_require__(id) {
                if (__wp_cache__[id]) return __wp_cache__[id].exports;
                var mod = __wp_cache__[id] = { exports: {} };
                __wp_mods__[id](mod, mod.exports);
                return mod.exports;
            }
            __wp_require__('a').val + __wp_require__('b').val
            """, expectInt: 300)

        // Cached require returns same object
        evalCheckBool(ctx, "__wp_require__('a') === __wp_require__('a')", expect: true)

        // Webpack __esModule definition pattern
        evalCheckBool(ctx, """
            var wpExports = {};
            Object.defineProperty(wpExports, '__esModule', { value: true });
            wpExports.default = function() { return 'webpack default'; };
            wpExports.__esModule && wpExports.default() === 'webpack default'
            """, expect: true)

        // Webpack harmony export pattern
        evalCheck(ctx, """
            var __webpack_exports__ = {};
            function __webpack_require_d__(exports, definition) {
                for (var key in definition) {
                    if (!exports.hasOwnProperty(key)) {
                        Object.defineProperty(exports, key, { enumerable: true, get: definition[key] });
                    }
                }
            }
            var _counter20 = 0;
            __webpack_require_d__(__webpack_exports__, {
                'getCount': function() { return _counter20; }
            });
            _counter20 = 42;
            __webpack_exports__.getCount
            """, expectInt: 42)

        // Rollup-style namespace pattern
        evalCheck(ctx, """
            var rollupNs = /*#__PURE__*/Object.freeze({
                __proto__: null,
                foo: 1,
                bar: 2
            });
            rollupNs.foo + rollupNs.bar
            """, expectInt: 3)
        evalCheckBool(ctx, "Object.isFrozen(rollupNs)", expect: true)

        // Parcel-style module registry
        evalCheck(ctx, """
            var parcelRegistry = {};
            function parcelRegister(id, fn) {
                parcelRegistry[id] = { fn: fn, exports: {} };
            }
            function parcelRequire(id) {
                var cached = parcelRegistry[id];
                if (cached.loaded) return cached.exports;
                cached.loaded = true;
                cached.fn(cached.exports);
                return cached.exports;
            }
            parcelRegister('math', function(exports) {
                exports.double = function(x) { return x * 2; };
            });
            parcelRequire('math').double(21)
            """, expectInt: 42)

        // Module with getters that cache on first access
        evalCheck(ctx, """
            var lazyMod = {};
            var _lazyComputed = false;
            Object.defineProperty(lazyMod, 'expensive', {
                get: function() {
                    if (!_lazyComputed) {
                        _lazyComputed = true;
                        Object.defineProperty(lazyMod, 'expensive', { value: 999 });
                    }
                    return 999;
                },
                configurable: true,
                enumerable: true
            });
            lazyMod.expensive
            """, expectInt: 999)
        evalCheckBool(ctx, "_lazyComputed", expect: true)

        // SystemJS-style register pattern
        evalCheck(ctx, """
            var sysRegistry = {};
            function SystemRegister(deps, factory) {
                var _export = function(name, value) { sysRegistry[name] = value; };
                factory(_export);
            }
            SystemRegister([], function(_export) {
                _export('answer', 42);
                _export('greeting', 'hello');
            });
            sysRegistry.answer
            """, expectInt: 42)
        evalCheckStr(ctx, "sysRegistry.greeting", expect: "hello")
    }
}
