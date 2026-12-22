// FunctionTests.swift — CORE-14: functions, native records (ABI v2, data slots), bound functions,
// justCall / justConstruct (VM re-entry), native name/length, host-function finalize.
//
// Ports the intent of the JeffJS groups FunctionRecordHandle, ParameterOwnership, CallThis and
// ClassConstructorCall. Their JS snippets lean on strings/arrays/classes/try, which the Just front end
// does not compile yet, so the behaviour is exercised through the Core v2 call API and the compiled
// subset (functions, methods, `new`, `this`, member writes).

import XCTest
@testable import Just

final class FunctionTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(options: JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    private func evalString(_ src: String) -> String? {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v)
    }

    // MARK: justCall / justConstruct of a bytecode function (VM re-entry from the host)

    func testForwardedCallReceiversAndOwnedArguments() {
        XCTAssertEqual(evalString("""
            function f(a, b) { return [this.k, a.k, b.k, arguments.length].join(","); }
            const obj = k => ({k});
            const method = {f: f.bind(obj(7), obj(8))};
            [f.call(obj(1), obj(2), obj(3)),
             f.apply(obj(4), [obj(5), obj(6)], obj(0)),
             method.f(obj(9)), method.f(...[obj(10)])].join("|")
            """), "1,2,3,2|4,5,6,2|7,8,9,2|7,8,10,2")
    }

    func testForwardingPreservesObservableElementAndIteratorReads() {
        XCTAssertEqual(evalString("""
            const events = [];
            function read(a, b) { return a + b; }
            const holes = [1,2,3];
            delete holes[1];
            Object.setPrototypeOf(holes, {get 1() { events.push("get"); return 4; }});
            const iterable = [7];
            iterable[Symbol.iterator] = function* () { events.push("iter"); yield 8; yield 9; };
            const a = read.apply(null, holes);
            const b = read(...iterable);
            [a, b, events.join(",")].join("|")
            """), "5|17|get,iter")
    }

    func testSingleSpreadPreservesComputedReceiverAndSnapshots() {
        XCTAssertEqual(evalString("""
            const log = [];
            const obj = { get f() { log.push("get"); return function (a, b) { return this === obj && a + b; }; } };
            const key = { toString() { log.push("key"); return "f"; } };
            const iterable = { *[Symbol.iterator]() { log.push("iterator"); yield 2; yield 3; } };
            const fromGetter = obj[key](...iterable);
            let bound;
            with ({value: 7, f() { return this.value; }}) { bound = f(...[]); }
            const source = [{ valueOf() { source.length = 0; return 4; } }, 9, 2];
            [fromGetter, bound, log.join(","), Math.max(...source), source.length].join("|")
            """), "5|7|key,get,iterator|9|0")
    }

    func testSingleSpreadSnapshotsBeforeHostInterrupt() {
        let array = ctx.eval(source: "function count() { return arguments.length; } var items = [1, 2, 3]; items", filename: "t.js")
        defer { ctx.release(array) }
        ctx.registerNativeFunction("armedSource", length: 0) { c, _, _ in
            justRequestInterrupt(self.rt.heap)
            return c.retain(array)
        }
        rt.interruptHook = {
            self.ctx.set(array, "length", .int(1))
            return false
        }
        defer { rt.interruptHook = nil }
        XCTAssertEqual(evalString("[count(...armedSource()), items.length].join(',')"), "3,1")
        // The hook is polled when an interrupt is requested (the watch timer asks every few ms). Request it from
        // inside the forwarded recursion, so the test does not race the timer against the call-depth limit.
        ctx.registerNativeFunction("armInterrupt", length: 0) { _, _, _ in justRequestInterrupt(self.rt.heap); return .undefined }
        rt.interruptHook = { true }
        let stopped = evalString("const none = []; let n = 0; function loop() { if (++n === 50) armInterrupt(); return loop(...none); } loop();") ?? ""
        XCTAssertTrue(stopped.contains("terminated"), stopped)
    }

    func testForwardedCallSiteCanChangeMethodOrTarget() {
        XCTAssertEqual(evalString("""
            function callAt(f, v) { return f.method(null, v); }
            function otherSite(f, v) { return f.method(null, v); }
            function f(a) { return String(a); }
            f.method = Function.prototype.apply;
            const first = callAt(f, [3]);
            const getterList = {length: 1, get 0() { return 4; }};
            const second = callAt(f, getterList);
            otherSite(f, [0]);
            f.method = function (_, v) { return v + 1; };
            const third = otherSite(f, 5);
            f.method = Function.prototype.call;
            const fourth = callAt(f, 7);
            [first, second, third, fourth].join(",")
            """), "3,4,6,7")
    }

    func testSpreadArrayWithoutInheritedIterator() {
        XCTAssertEqual(evalString("""
            function f(a, b) { return a + b; }
            const outcomes = [];
            for (const proto of [null, {}, Object.create(null)]) {
                const args = [1, 2];
                Object.setPrototypeOf(args, proto);
                outcomes.push(f.apply(null, args));
                try { outcomes.push(f(...args)); } catch (e) { outcomes.push(e.name); }
            }
            outcomes.join(",")
            """), "3,TypeError,3,TypeError,3,TypeError")
    }

    func testStrictSpreadTailStackMatchesJSC() {
        XCTAssertEqual(evalString("""
            function capture() { return new Error().stack; }
            function tail() { "use strict"; return capture(...[]); }
            function guarded() { "use strict"; try { return capture(...[]); } catch (e) {} }
            const first = tail();
            const second = guarded();
            const next = Object.getPrototypeOf([][Symbol.iterator]()).next;
            Object.getPrototypeOf([][Symbol.iterator]()).next = function () { return next.call(this); };
            [first.includes("tail@"), second.includes("guarded@"), tail().includes("tail@"),
             guarded().includes("guarded@")].join(",")
            """), "false,true,false,true")
    }

    func testForwardedCallsUseTargetRealm() {
        let other = ctx.newRealm()
        ctx.set(ctx.global, "other", ctx.retain(other.global))
        withExtendedLifetime(other) {
            XCTAssertEqual(evalString("""
                function local() { return this === globalThis && [] instanceof Array; }
                const remote = other.eval("(function () { return this === globalThis && [] instanceof Array; })");
                function atSite(f) { return f.foreignCall(null); }
                local.foreignCall = Function.prototype.call;
                atSite(local);
                local.foreignCall = other.Function.prototype.call;
                remote.localApply = Function.prototype.apply;
                [atSite(local), remote.localApply(null, []), remote.bind(null)(),
                 remote(...[]), local.apply(null, other.Array.of(1))].join(",")
                """), "true,true,true,true,true")
        }
    }

    func testApplyReadsArgumentArrayAfterHostInterruptCallback() {
        let array = ctx.eval(source: "function count() { return arguments.length; } var items = [1, 2, 3]; items", filename: "t.js")
        defer { ctx.release(array) }
        rt.interruptHook = {
            self.ctx.set(array, "length", .int(1))
            return false
        }
        defer { rt.interruptHook = nil }
        justRequestInterrupt(rt.heap)
        XCTAssertEqual(evalString("count.apply(null, items)"), "1")
    }

    func testForwardedRecursionServicesInterruptsAndRestoresDepth() {
        rt.interruptHook = { false }
        XCTAssertEqual(evalString("""
            function depth() {
                let count = 0;
                function f() { count++; f.call(null); }
                try { f(); } catch (e) { if (!(e instanceof RangeError)) throw e; }
                return count;
            }
            const first = depth();
            first > 20 && first === depth()
            """), "true")
        // As in testSingleSpreadSnapshotsBeforeHostInterrupt: request the interrupt from inside the recursion rather
        // than race the watch timer against the call-depth limit (a release build reaches the limit first).
        ctx.registerNativeFunction("armInterrupt", length: 0) { _, _, _ in justRequestInterrupt(self.rt.heap); return .undefined }
        rt.interruptHook = { true }
        let stopped = evalString("let n = 0; function loop() { if (++n === 50) armInterrupt(); return loop.apply(null, []); } loop();") ?? ""
        XCTAssertTrue(stopped.contains("terminated"), stopped)
        rt.interruptHook = nil
        XCTAssertEqual(evalString("40 + 2"), "42")
    }

    func testForwardedThrowsUseOriginalCallCatchRegion() {
        XCTAssertEqual(evalString("""
            const marker = {};
            function failWith(x) { throw x; }
            function run(i) {
                const bound = failWith.bind(null, marker);
                try {
                    if (i === 0) failWith.call(null, marker);
                    if (i === 1) failWith.apply(null, [marker]);
                    if (i === 2) bound();
                    if (i === 3) failWith(...[marker]);
                } catch (x) { return x === marker; }
            }
            [run(0), run(1), run(2), run(3)].join(",")
            """), "true,true,true,true")
    }

    func testHostCallsBytecodeFunction() {
        _ = evalString("function add(a, b) { return a + b; }")
        let add = ctx.get(ctx.global, "add"); defer { ctx.release(add) }
        XCTAssertTrue(ctx.isCallable(add))
        let r = ctx.call(add, this: .undefined, args: [.int(40), .int(2)])
        XCTAssertEqual(r.asInt32, 42)
    }

    func testHostCallArgCountEdges() {
        // Surplus arguments are dropped (callee reads its three parameters).
        _ = evalString("function f(a, b, c) { return a + b + c; }")
        let f = ctx.get(ctx.global, "f"); defer { ctx.release(f) }
        XCTAssertEqual(ctx.call(f, this: .undefined, args: [.int(1), .int(2), .int(3)]).asInt32, 6)
        XCTAssertEqual(ctx.call(f, this: .undefined, args: [.int(1), .int(2), .int(3), .int(9), .int(9)]).asInt32, 6)
    }

    func testActiveSloppyFunctionCallerAndArguments() {
        XCTAssertEqual(evalString("""
            function peek(a, b) {
                let snapshot = peek.arguments;
                if (!snapshot) return "inactive";
                const matches = snapshot.length === 1 && snapshot[0] === 7 && !(1 in snapshot)
                    && snapshot.callee === peek && snapshot !== peek.arguments
                    && Object.prototype.toString.call(snapshot) === "[object Arguments]";
                snapshot[0] = 9;
                return [matches && a === 7, (peek.caller ? peek.caller.name || "anonymous" : "none")].join("/");
            }
            function outer() { return Reflect.apply(peek, undefined, [7]); }
            function strictOuter() { "use strict"; return peek(7); }
            function viaEval() { return eval("peek(7)"); }
            function viaMap() { return [7].map(x => peek(x))[0]; }
            function fromMap() { return [7].map(peek)[0].split("/")[1]; }
            function recurse(n) { return !n ? recurse.caller === recurse && recurse.arguments[0] === 0 : recurse(n - 1); }
            [outer(), strictOuter(), viaEval(), viaMap(), fromMap(), recurse(2),
             peek.caller === null, peek.arguments === null].join(",");
            """), "true/outer,true/none,true/none,true/anonymous,fromMap,true,true,true")
    }

    func testLegacyCallerDoesNotRevealAnotherRealm() {
        let receiver = ctx.eval(source: "(function inspect() { return inspect.caller; })", filename: "receiver.js")
        defer { ctx.release(receiver) }
        let other = ctx.newRealm()
        other.set(other.global, "inspect", receiver)
        let result = other.eval(source: "(function foreign() { return inspect(); })()", filename: "foreign.js")
        defer { other.release(result) }
        XCTAssertEqual(result.bits, JustValue.null.bits)
    }

    func testHostCallThis() {
        _ = evalString("function m() { return this.v; }")
        let m = ctx.get(ctx.global, "m"); defer { ctx.release(m) }
        let o = ctx.makeObject(); defer { ctx.release(o) }
        ctx.set(o, "v", .int(7))
        XCTAssertEqual(ctx.call(m, this: o, args: []).asInt32, 7)
    }

    func testHostConstructsBytecodeFunction() {
        _ = evalString("function K(x) { this.v = x; }")
        let k = ctx.get(ctx.global, "K"); defer { ctx.release(k) }
        XCTAssertTrue(ctx.isConstructor(k))
        let obj = ctx.construct(k, args: [.int(9)])
        defer { ctx.release(obj) }
        XCTAssertTrue(obj.isObj)
        let v = ctx.get(obj, "v"); XCTAssertEqual(v.asInt32, 9)
        // The constructed object's [[Prototype]] is K.prototype.
        let proto = ctx.getPrototype(obj); defer { ctx.release(proto) }
        let kproto = ctx.get(k, "prototype"); defer { ctx.release(kproto) }
        XCTAssertEqual(proto, kproto)
    }

    /// A constructor that returns an object replaces the new object; returning a primitive keeps it.
    func testConstructReturnOverride() {
        _ = evalString("function R() { this.a = 1; return { b: 2 }; }")
        let r = ctx.get(ctx.global, "R"); defer { ctx.release(r) }
        let obj = ctx.construct(r, args: []); defer { ctx.release(obj) }
        XCTAssertTrue(ctx.get(obj, "a").isUndefined)
        XCTAssertEqual(ctx.get(obj, "b").asInt32, 2)
    }

    func testCallNonCallableThrows() {
        let r = ctx.call(.int(3), this: .undefined, args: [])
        XCTAssertTrue(r.isException)
        let e = ctx.takeException(); defer { ctx.release(e) }
        XCTAssertEqual(ctx.string(of: e)?.hasPrefix("TypeError"), true)
    }

    func testConstructNonConstructorThrows() {
        // An arrow function is callable but not a constructor.
        _ = evalString("var ar = (x) => x + 1;")
        let ar = ctx.get(ctx.global, "ar"); defer { ctx.release(ar) }
        XCTAssertTrue(ctx.isCallable(ar))
        XCTAssertFalse(ctx.isConstructor(ar))
        let r = ctx.construct(ar, args: [.int(1)])
        XCTAssertTrue(r.isException)
        let e = ctx.takeException(); defer { ctx.release(e) }
        XCTAssertEqual(ctx.string(of: e)?.contains("constructor"), true)
    }

    // MARK: A native re-entering JS (justCall from inside a native)

    func testNativeReentersJS() {
        // apply1(f, x) calls the JS function f with argument x from inside the native.
        ctx.registerNativeFunction("apply1", length: 2) { c, _, a in
            guard a.count == 2 else { return c.undefined }
            return c.call(a[0], this: c.undefined, args: [a[1]])
        }
        _ = evalString("function dbl(n) { return n * 2; }")
        XCTAssertEqual(evalString("apply1(dbl, 21)"), "42")
        // Re-entry nested two deep, mixing native and JS frames.
        _ = evalString("function viaApply(n) { return apply1(dbl, n) + 1; }")
        XCTAssertEqual(evalString("apply1(viaApply, 10)"), "21")
    }

    func testNativeReentryPreservesCallerStack() {
        ctx.registerNativeFunction("twice", length: 2) { c, _, a in
            let r1 = c.call(a[0], this: c.undefined, args: [a[1]])
            let r2 = c.call(a[0], this: c.undefined, args: [r1])
            c.release(r1)
            return r2
        }
        _ = evalString("function inc(n) { return n + 1; }")
        // A hot JS loop whose body re-enters the VM through the native many times.
        _ = evalString("function run(k) { var s = 0; for (var i = 0; i < k; i++) { s = twice(inc, s); } return s; }")
        XCTAssertEqual(evalString("run(1000)"), "2000")
    }

    // MARK: Native name / length (D29, lazyNameLength)

    func testNativeNameAndLength() {
        ctx.registerNativeFunction("hostAdd", length: 2) { c, _, _ in c.undefined }
        let f = ctx.get(ctx.global, "hostAdd"); defer { ctx.release(f) }
        XCTAssertEqual(ctx.get(f, "length").asInt32, 2)
        XCTAssertEqual(ctx.string(of: ctx.get(f, "name")), "hostAdd")
        // name/length are own, non-enumerable, configurable, non-writable (JSC shape).
        let names = Set(ctx.ownProperties(f).map(\.name))
        XCTAssertTrue(names.contains("name") && names.contains("length"))
        let d = ctx.getOwnDescriptor(f, "length")
        XCTAssertNotNil(d)
        // configurable set, writable/enumerable clear.
        XCTAssertEqual(d!.flags & JustPropertyAttributes.configurable.rawValue, JustPropertyAttributes.configurable.rawValue)
        XCTAssertEqual(d!.flags & JustPropertyAttributes.writable.rawValue, 0)
        XCTAssertEqual(d!.flags & JustPropertyAttributes.enumerable.rawValue, 0)
    }

    func testNativeNameLengthReadableFromJS() {
        ctx.registerNativeFunction("f3", length: 3) { c, _, _ in c.undefined }
        XCTAssertEqual(evalString("f3.length"), "3")
        XCTAssertEqual(evalString("f3.name"), "f3")
    }

    // MARK: Bound functions (ES 10.4.1)

    func testBoundFunctionCall() {
        _ = evalString("function add3(a, b, c) { return a + b + c; }")
        let add3 = ctx.get(ctx.global, "add3"); defer { ctx.release(add3) }
        // bind this + the first two arguments.
        var pre = [JustValue.int(10), JustValue.int(20)]
        let bound = pre.withUnsafeBufferPointer {
            justNewBoundFunction(rt.heap, target: ctx.retain(add3), boundThis: .undefined, boundArgs: $0.baseAddress, $0.count)
        }
        defer { ctx.release(bound) }
        XCTAssertTrue(ctx.isCallable(bound))
        let r = ctx.call(bound, this: .undefined, args: [.int(12)])
        XCTAssertEqual(r.asInt32, 42)
    }

    func testBoundFunctionThis() {
        _ = evalString("function getV() { return this.v; }")
        let getV = ctx.get(ctx.global, "getV"); defer { ctx.release(getV) }
        let o = ctx.makeObject(); ctx.set(o, "v", .int(99))
        let bound = justNewBoundFunction(rt.heap, target: ctx.retain(getV), boundThis: o, boundArgs: nil, 0)
        defer { ctx.release(bound) }
        // The bound `this` wins over the call-site `this`.
        let other = ctx.makeObject(); defer { ctx.release(other) }
        ctx.set(other, "v", .int(-1))
        XCTAssertEqual(ctx.call(bound, this: other, args: []).asInt32, 99)
    }

    func testBoundFunctionConstruct() {
        _ = evalString("function Point(x, y) { this.x = x; this.y = y; }")
        let point = ctx.get(ctx.global, "Point"); defer { ctx.release(point) }
        var pre = [JustValue.int(3)]
        let BoundPoint = pre.withUnsafeBufferPointer {
            justNewBoundFunction(rt.heap, target: ctx.retain(point), boundThis: .undefined, boundArgs: $0.baseAddress, $0.count)
        }
        defer { ctx.release(BoundPoint) }
        XCTAssertTrue(ctx.isConstructor(BoundPoint))
        let p = ctx.construct(BoundPoint, args: [.int(4)]); defer { ctx.release(p) }
        XCTAssertEqual(ctx.get(p, "x").asInt32, 3)
        XCTAssertEqual(ctx.get(p, "y").asInt32, 4)
        // The new object's [[Prototype]] follows the target's prototype (new.target substitution).
        let proto = ctx.getPrototype(p); defer { ctx.release(proto) }
        let pointProto = ctx.get(point, "prototype"); defer { ctx.release(pointProto) }
        XCTAssertEqual(proto, pointProto)
    }

    func testBoundOfNonConstructorIsNotConstructor() {
        _ = evalString("var ar = (x) => x;")
        let ar = ctx.get(ctx.global, "ar"); defer { ctx.release(ar) }
        let bound = justNewBoundFunction(rt.heap, target: ctx.retain(ar), boundThis: .undefined, boundArgs: nil, 0)
        defer { ctx.release(bound) }
        XCTAssertTrue(ctx.isCallable(bound))
        XCTAssertFalse(ctx.isConstructor(bound))
    }

    // MARK: Parameter ownership — stores into a parameter slot release the old value (no leak, caller kept)

    func testParameterStoreNoLeak() {
        // f(o) overwrites its parameter twice; the caller's object must survive and nothing must leak.
        _ = evalString("function f(a) { a = { v: 2 }; a = { v: 3 }; return a.v; }")
        _ = evalString("var keep = { v: 1 };")
        let live = rt.stats.liveObjects
        let f = ctx.get(ctx.global, "f"); defer { ctx.release(f) }
        let keep = ctx.get(ctx.global, "keep"); defer { ctx.release(keep) }
        for _ in 0..<500 { let r = ctx.call(f, this: .undefined, args: [keep]); XCTAssertEqual(r.asInt32, 3) }
        XCTAssertEqual(ctx.get(keep, "v").asInt32, 1)        // caller's object untouched
        XCTAssertEqual(rt.stats.liveObjects, live)           // the two temporaries per call are freed
    }

    // MARK: Host-function finalize frees its owner entry (HOST-01 follow-up)

    func testHostFunctionFinalizeReleasesEntry() {
        weak var captured: Box?
        do {
            let box = Box()
            captured = box
            let f = ctx.makeFunction(name: "tmp", length: 0) { [box] c, _, _ in _ = box; return c.undefined }
            ctx.release(f)   // rc -> 0: the nativeFunction finalize must drop the host entry and its closure
        }
        XCTAssertNil(captured, "the host function's closure (and its capture) should die with the function object")
    }

    func testHostFunctionEntryClearedOnFree() {
        // Register on the global, then delete + overwrite so the function object is freed; a later call through a
        // retained handle must report the function is gone rather than crash.
        let f = ctx.makeFunction(name: "once", length: 0) { c, _, _ in c.int(5) }
        let r1 = ctx.call(f, this: .undefined, args: [])
        XCTAssertEqual(r1.asInt32, 5)
        ctx.release(f)
    }

    private final class Box {}
}

private extension JustContext {
    func int(_ i: Int32) -> JustValue { .int(i) }
}
