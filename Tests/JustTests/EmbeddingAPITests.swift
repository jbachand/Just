import XCTest
@testable import Just

/// tests_and_host §2.3 G1–G7: every embedding-API row exercised once. Rows that depend on a package that
/// has not landed (promise jobs BLT-28, array elements CORE-16, accessors CORE-07/17, collector CORE-12,
/// bytecode re-entry CORE-14) are asserted at the facade boundary only and listed in the report.
final class EmbeddingAPITests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext() }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    func evalString(_ src: String) -> String? {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
        return ctx.string(of: v)
    }

    // MARK: G1 eval, exceptions, microtasks
    func testG1EvalAndExceptions() {
        XCTAssertEqual(evalString("1 + 2"), "3")
        XCTAssertEqual(evalString("2 * 21"), "42")
        XCTAssertTrue(evalString("(")!.hasPrefix("!SyntaxError"))
        // CORE-15: `throw` compiles now; `Error` is not installed yet (BLT-03), so the throw surfaces as the ReferenceError.
        XCTAssertTrue(evalString("throw new Error()")!.hasPrefix("!"))
        XCTAssertEqual(evalString("throw 7"), "!7")
        XCTAssertFalse(ctx.hasException)                      // takeException cleared it
        XCTAssertTrue(ctx.takeException().isUndefined)        // nothing pending
    }
    func testG1IdleAndDepth() {
        XCTAssertTrue(ctx.isIdle)
        var seen = (-1, false)
        ctx.registerNativeFunction("probe", length: 0) { c, _, _ in seen = (c.callDepth, c.isIdle); return .undefined }
        _ = evalString("probe()")
        XCTAssertEqual(seen.0, 1); XCTAssertFalse(seen.1)
        XCTAssertTrue(ctx.isIdle && rt.callDepth == 0)
    }
    func testG1MicrotasksIdle() {
        XCTAssertFalse(ctx.hasPendingJobs)
        XCTAssertEqual(ctx.drainMicrotasks(), 0)
        XCTAssertEqual(rt.drainMicrotasks(), 0)
    }
    func testG1InterruptHook() {
        var polls = 0
        rt.interruptHook = { polls += 1; return true }
        XCTAssertNotNil(rt.heap.pointee.interruptHook)
        XCTAssertTrue(justCheckInterrupt(rt.heap))
        XCTAssertEqual(polls, 1)
        let e = ctx.takeException(); XCTAssertEqual(ctx.string(of: e)?.contains("terminated"), true)
        rt.heap.pointee.exceptionUncatchable = false
        rt.interruptHook = nil
        XCTAssertNil(rt.heap.pointee.interruptHook)
        XCTAssertFalse(justCheckInterrupt(rt.heap))
    }
    func testG1RejectionHookWiring() {
        var got: [Bool] = []
        rt.onPromiseRejection = { _, _, handled in got.append(handled) }
        let hook = rt.heap.pointee.rejectionHook!
        hook(UnsafeMutableRawPointer(rt.heap), JustValue.undefined.bits, JustValue.int(7).bits, false, rt.heap.pointee.rejectionOpaque)
        hook(UnsafeMutableRawPointer(rt.heap), JustValue.undefined.bits, JustValue.int(7).bits, true, rt.heap.pointee.rejectionOpaque)
        XCTAssertEqual(got, [false, true])
        rt.onPromiseRejection = nil
        XCTAssertNil(rt.heap.pointee.rejectionHook)
    }

    // MARK: G2 values and conversions
    func testG2Values() {
        XCTAssertEqual(ctx.undefined.kind, .undefined); XCTAssertEqual(ctx.null.kind, .null)
        XCTAssertEqual(ctx.bool(true).asBool, true)
        XCTAssertEqual(ctx.number(3.0).asInt32, 3)
        XCTAssertEqual(ctx.number(0.5).asDouble, 0.5)
        XCTAssertNil(ctx.number(-0.0).asInt32)               // -0 stays a double
        XCTAssertEqual(ctx.number(40).asInt32, 40)
        let s = ctx.string("héllo")
        XCTAssertEqual(s.kind, .string); XCTAssertEqual(ctx.string(of: s), "héllo"); ctx.release(s)
        XCTAssertEqual(ctx.toDouble(.int(4)), 4)
        XCTAssertEqual(ctx.toInt32(.double(7.9)), 7)
        XCTAssertTrue(ctx.toBool(.int(1)) && !ctx.toBool(.int(0)) && !ctx.toBool(.null) && ctx.toBool(.double(0.1)))
        let o = ctx.makeObject(); XCTAssertEqual(o.kind, .object)
        XCTAssertFalse(ctx.isArray(o)); XCTAssertFalse(ctx.isCallable(o))
        XCTAssertNil(ctx.arrayLength(.int(1)))
        ctx.release(o)
    }
    func testG2RetainRelease() {
        let o = ctx.makeObject()
        XCTAssertEqual(o.cellRC.pointee, 1)
        let o2 = ctx.retain(o)
        XCTAssertEqual(o.cellRC.pointee, 2)
        ctx.release(o2); XCTAssertEqual(o.cellRC.pointee, 1)
        ctx.release(.int(5))                                 // immediates are no-ops
        let before = rt.stats.liveObjects
        ctx.release(o)
        XCTAssertEqual(rt.stats.liveObjects, before - 1)
    }

    // MARK: G3 properties and function registration
    func testG3PropertiesRoundTrip() {
        let o = ctx.makeObject()
        ctx.set(o, "a", .int(1))
        ctx.set(o, "s", ctx.string("v"))
        let a = ctx.get(o, "a"); XCTAssertEqual(a.asInt32, 1)
        let s = ctx.get(o, "s"); XCTAssertEqual(ctx.string(of: s), "v"); ctx.release(s)
        XCTAssertTrue(ctx.get(o, "missing").isUndefined)
        XCTAssertTrue(ctx.has(o, "a")); XCTAssertFalse(ctx.has(o, "b"))
        XCTAssertTrue(ctx.define(o, "d", .int(9), attributes: .method))
        XCTAssertEqual(ctx.ownProperties(o).first { $0.name == "d" }?.flags, JustPropertyAttributes.method.rawValue)
        ctx.set(ctx.global, "o", ctx.retain(o))
        XCTAssertEqual(evalString("o.a + o.d"), "10")
        ctx.set(.int(1), "x", .int(2))                       // not an object: ignored
        ctx.release(o)
    }
    func testG3RegisterNativeFunction() {
        ctx.registerNativeFunction("hostAdd", length: 2) { c, _, args in
            guard args.count == 2, let a = c.toDouble(args[0]), let b = c.toDouble(args[1]) else { return c.throwTypeError("hostAdd wants two numbers") }
            return c.number(a + b)
        }
        XCTAssertEqual(evalString("hostAdd(40, 2)"), "42")
        XCTAssertEqual(evalString("hostAdd(1)"), "!TypeError: hostAdd wants two numbers")
        let f = ctx.get(ctx.global, "hostAdd")
        XCTAssertTrue(ctx.isCallable(f))
        let r = ctx.call(f, this: .undefined, args: [.int(1), .int(2)])   // host -> native, no VM re-entry needed
        XCTAssertEqual(r.asInt32, 3)
        // registered like a builtin: writable, configurable, not enumerable
        XCTAssertEqual(ctx.ownProperties(ctx.global).first { $0.name == "hostAdd" }?.flags, JustPropertyAttributes.method.rawValue)
        ctx.release(f)
    }
    func testG3FunctionArgsOwnership() {
        // args borrowed, results owned: hand an argument back with retain, build a string result.
        ctx.registerNativeFunction("id", length: 1) { c, _, a in a.count > 0 ? c.retain(a[0]) : .undefined }
        ctx.registerNativeFunction("greet", length: 1) { c, _, a in
            guard let n = a.count > 0 ? c.string(of: a[0]) : nil else { return .undefined }
            return c.string("hi " + n)
        }
        XCTAssertEqual(evalString("greet(1)"), "hi 1")
        XCTAssertEqual(evalString("id(41) + 1"), "42")
        let live = rt.stats.liveObjects
        for _ in 0..<200 { _ = evalString("id({}); greet(2)") }
        XCTAssertEqual(rt.stats.liveObjects, live)           // no leak per call
    }
    func testG3DefineMethodAndThis() {
        let o = ctx.makeObject()
        var seenThis: JustValue = .undefined
        ctx.defineMethod(on: o, name: "m", length: 1) { _, this, args in
            seenThis = this
            return .int(Int32(args.count) * 10 + (args[5].isUndefined ? 1 : 0))
        }
        ctx.set(ctx.global, "o", ctx.retain(o))
        XCTAssertEqual(evalString("o.m(1, 2)"), "21")
        XCTAssertEqual(seenThis, o)
        ctx.release(o)
    }
    func testG3FunctionAfterContextGone() {
        var n = 0
        do {
            let c2 = rt.newContext()
            c2.registerNativeFunction("late", length: 0) { _, _, _ in n += 1; return .undefined }
            XCTAssertNotNil(evalString("late()")); XCTAssertEqual(n, 1)
        }
        XCTAssertTrue(evalString("late()")!.hasPrefix("!Error: host function is no longer available"))
        XCTAssertEqual(n, 1)
    }
    func testG3ThrowKinds() {
        ctx.registerNativeFunction("t1", length: 0) { c, _, _ in c.throwRangeError("r") }
        ctx.registerNativeFunction("t2", length: 0) { c, _, _ in c.throw(c.string("plain")) }
        XCTAssertEqual(evalString("t1()"), "!RangeError: r")
        XCTAssertEqual(evalString("t2()"), "!plain")
    }

    // MARK: G4 atoms (by name; atom ids stay internal)
    func testG4KeysAreNames() {
        let o = ctx.makeObject()
        ctx.set(o, "0x", .int(1)); ctx.set(o, "b", .int(2))
        XCTAssertEqual(ctx.ownProperties(o).map(\.name), ["0x", "b"])
        ctx.release(o)
    }

    // MARK: G5 realms
    func testG5Realms() {
        let r2 = ctx.newRealm()
        XCTAssertNotEqual(r2.id, ctx.id)
        XCTAssertNotEqual(r2.global, ctx.global)
        ctx.set(ctx.global, "only1", .int(1))
        let seen = r2.get(r2.global, "only1"); XCTAssertTrue(seen.isUndefined)
        let v = r2.eval(source: "6 * 7", filename: "r2.js")
        XCTAssertEqual(v.asInt32, 42)
        XCTAssertEqual(evalString("only1"), "1")
        XCTAssertTrue(rt.context(for: r2.id) === r2)
    }
    func testG5HostFunctionPerRealm() {
        let r2 = ctx.newRealm()
        r2.registerNativeFunction("who", length: 0) { c, _, _ in c.number(Int(c.id)) }
        let v = r2.eval(source: "who()", filename: "r2.js")
        XCTAssertEqual(v.asInt32, Int32(r2.id))
        XCTAssertTrue(ctx.get(ctx.global, "who").isUndefined)
    }
    func testRemoteConstructorsAndLazyFunctionPrototypes() {
        let other = rt.newContext()
        ctx.set(ctx.global, "remote", other.retain(other.global))
        let result = ctx.eval(source: """
            (function () {
                let checks = [];
                for (let source of ['function* g(){}', 'async function* g(){}']) {
                    let generator = remote.eval('(' + source + ')');
                    let expected = Object.getPrototypeOf(generator.prototype);
                    generator.prototype = null;
                    checks.push(Object.getPrototypeOf(generator()) === expected);
                }
                let fn = remote.eval('(function F(){})');
                checks.push(Object.getPrototypeOf(fn.prototype) === remote.Object.prototype);
                for (let [body, kind] of [['return null', TypeError], ['', ReferenceError],
                                         ['throw new TypeError()', remote.TypeError]]) {
                    let C = remote.eval('(class extends Object { constructor(){' + body + '} })');
                    try { new C(); checks.push(false) } catch (e) { checks.push(e.constructor === kind) }
                }
                return checks.join(',');
            })()
            """, filename: "remote-construct.js")
        defer { ctx.release(result) }
        XCTAssertEqual(ctx.string(of: result), "true,true,true,true,true,true")
    }

    func testNestedHostEntryRestoresCallerRealm() {
        let child = ctx.newRealm()
        child.registerNativeFunction("identity", length: 1) { c, _, args in c.retain(args[0]) }
        ctx.registerNativeFunction("enterChild", length: 0) { caller, _, _ in
            let restored = { XCTAssertEqual(caller.h.pointee.realm, caller.realm) }
            child.release(child.makeObject())
            restored()
            let values = child.makeArray([.int(7)])
            defer { child.release(values) }
            restored()
            let fn = child.get(child.global, "identity")
            defer { child.release(fn) }
            child.release(child.call(fn, this: .undefined, args: [values]))
            restored()
            let ctor = child.get(child.global, "Array")
            defer { child.release(ctor) }
            child.release(child.construct(ctor, args: []))
            restored()
            let promise = child.evaluateModule(source: "export const answer = 42", url: "child.mjs")
            XCTAssertEqual(child.promiseStatus(promise), .fulfilled)
            child.release(promise)
            restored()
            XCTAssertTrue(child.eval(source: "(", filename: "invalid.js").isException)
            let error = child.takeException()
            defer { child.release(error) }
            XCTAssertEqual(error.objPtr.pointee.realm, child.realm.pointee.index)
            restored()
            return child.eval(source: "['child']", filename: "child.js")
        }
        XCTAssertEqual(evalString("var primary = Array; var other = enterChild(); Array === primary && !(other instanceof Array) && [] instanceof primary"), "true")
    }

    func testContextAccessorsUseTheirRealmWithoutChangingTheCaller() {
        let child = ctx.newRealm()
        child.release(child.eval(source: "Number.prototype.fromRealm = 42", filename: "child.js"))
        let numberProperty = child.get(.int(0), "fromRealm")
        XCTAssertEqual(numberProperty.asInt32, 42)
        XCTAssertTrue(ctx.get(.int(0), "fromRealm").isUndefined)
        let snapshot = child.snapshotUserGlobals()
        XCTAssertEqual(rt.heap.pointee.realm, ctx.realm)
        _ = child.restoreUserGlobals(from: snapshot.json)
        XCTAssertEqual(rt.heap.pointee.realm, ctx.realm)
        _ = child.clearUserGlobals()
        XCTAssertEqual(rt.heap.pointee.realm, ctx.realm)
    }

    func testG5ContextRegistry() {
        let id: UInt32
        do { let c = rt.newContext(); id = c.id; XCTAssertTrue(rt.context(for: id) === c) }
        XCTAssertNil(rt.context(for: id))
    }

    // MARK: G6 memory, stats, teardown, current runtime
    func testG6Stats() {
        let a = rt.stats
        let o = ctx.makeObject()
        XCTAssertEqual(rt.stats.liveObjects, a.liveObjects + 1)
        XCTAssertGreaterThanOrEqual(rt.stats.bytes, a.bytes)
        ctx.release(o)
        XCTAssertEqual(rt.stats.liveObjects, a.liveObjects)
        XCTAssertFalse(rt.idleTick())                         // nothing allocated since the last run
    }
    func testG6CurrentRuntime() {
        XCTAssertNil(JustRuntime.current)
        let rt2 = JustRuntime()
        rt.enter(); XCTAssertTrue(JustRuntime.current === rt)
        rt2.enter(); XCTAssertTrue(JustRuntime.current === rt2)
        rt2.leave(); XCTAssertTrue(JustRuntime.current === rt)
        rt.leave(); XCTAssertNil(JustRuntime.current)
        rt.withEntered { XCTAssertTrue(JustRuntime.current === rt) }
        XCTAssertNil(JustRuntime.current)
    }
    func testG6CurrentRuntimeIsPerThread() {
        rt.enter(); defer { rt.leave() }
        var other: JustRuntime?? = .none
        let t = Thread { other = .some(JustRuntime.current) }
        t.start(); while !t.isFinished { usleep(1000) }
        XCTAssertNil(other!)
    }
    func testG6TeardownIsIdempotentAndFreesHostFunctions() {
        let rt2 = JustRuntime()
        let c = rt2.newContext()
        var freed = false
        final class Probe { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f }; deinit { f() } }
        do {
            let p = Probe { freed = true }
            c.registerNativeFunction("f", length: 0) { _, _, _ in _ = p; return .undefined }
        }
        XCTAssertFalse(freed)
        rt2.teardown(); rt2.teardown()
        XCTAssertTrue(rt2.isTornDown)
        XCTAssertTrue(freed)                                  // no Swift closure outlives the heap
    }
    func testG6OptionsReachHeap() {
        var o = JustOptions(); o.maxCallDepth = 5000; o.memoryLimit = 123_456
        let r = JustRuntime(options: o)
        XCTAssertEqual(r.heap.pointee.maxCallDepth, 5000)
        XCTAssertEqual(r.heap.pointee.memoryLimit, 123_456)
        XCTAssertEqual(r.options, o)
    }

    // MARK: G7 inspection (D109)
    func testG7OwnPropertiesOrderAndFlags() {
        let o = ctx.makeObject()
        ctx.define(o, "z", .int(1), attributes: .all)
        ctx.define(o, "a", .int(2), attributes: [.configurable])
        ctx.define(o, "m", .int(3), attributes: [.writable, .enumerable])
        let ps = ctx.ownProperties(o)
        XCTAssertEqual(ps.map(\.name), ["z", "a", "m"])             // creation order, not sorted
        XCTAssertEqual(ps.map(\.flags), [7, 1, 6])
        XCTAssertTrue(ctx.ownProperties(.int(1)).isEmpty)
        ctx.release(o)
    }
    func testG7Descriptors() {
        let o = ctx.makeObject()
        ctx.set(o, "x", ctx.string("v"))
        let d = ctx.getOwnDescriptor(o, "x")
        XCTAssertEqual(ctx.string(of: d!.value!), "v"); XCTAssertEqual(d!.flags, 7)
        XCTAssertNil(d!.getter); ctx.release(d!.value!)
        XCTAssertNil(ctx.getOwnDescriptor(o, "nope"))
        XCTAssertNil(ctx.getOwnDescriptor(.int(1), "x"))
        let r = ctx.readOwnData(o, "x"); XCTAssertEqual(ctx.string(of: r!), "v"); ctx.release(r!)
        XCTAssertNil(ctx.readOwnData(o, "nope"))
        ctx.release(o)
    }
    func testG7ClassOf() {
        let o = ctx.makeObject()
        XCTAssertEqual(ctx.classOf(o), .object)
        XCTAssertNil(ctx.classOf(.int(1)))
        let e = ctx.eval(source: "throw new Error('q')", filename: "e.js"); XCTAssertTrue(e.isException)
        let ex = ctx.takeException(); XCTAssertTrue(ctx.isError(ex)); XCTAssertFalse(ctx.isTypedArray(ex)); ctx.release(ex)
        ctx.release(o)
    }
}
