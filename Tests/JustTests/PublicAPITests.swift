// PublicAPITests.swift — the embedding additions of Sources/Just/API/Embedding.swift, through the public API only
// (plain `import Just`): version, value tests and constants, ToString, checked set, typed descriptors, promises made
// and awaited from Swift, scoped ownership, hooks that receive a context. Every wait is bounded.

import Foundation
import XCTest
import Just

final class PublicAPITests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!

    override func setUp() {
        runtime = JustRuntime()
        context = runtime.newContext()
    }
    override func tearDown() {
        context = nil
        runtime.teardown()
        runtime = nil
    }

    private func eval(_ source: String) -> JustValue { context.eval(source: source, filename: "api.js") }

    // MARK: 1 Version

    func testVersion() {
        XCTAssertEqual(JustVersion.string, "0.1.0")
        XCTAssertEqual(JustVersion.string, "\(JustVersion.major).\(JustVersion.minor).\(JustVersion.patch)")
        XCTAssertEqual([JustVersion.major, JustVersion.minor, JustVersion.patch], [0, 1, 0])
    }

    // MARK: 2 Value tests and constants

    func testValueConstantsAndPredicates() {
        XCTAssertTrue(JustValue.undefined.isUndefined)
        XCTAssertTrue(JustValue.null.isNull)
        XCTAssertTrue(JustValue.exception.isException)
        XCTAssertEqual(JustValue.undefined, context.undefined)
        XCTAssertEqual(JustValue.null, context.null)
        XCTAssertEqual(JustValue.bool(true), context.bool(true))
        XCTAssertEqual(JustValue.bool(false).asBool, false)
        XCTAssertTrue(JustValue.undefined.isNullish && JustValue.null.isNullish)
        XCTAssertFalse(JustValue.exception.isNullish || JustValue.bool(false).isNullish)
        XCTAssertFalse(JustValue.undefined.isNull || JustValue.null.isUndefined || JustValue.undefined.isException)

        let cases: [(String, (JustValue) -> Bool)] = [
            ("undefined", { $0.isUndefined }), ("null", { $0.isNull }), ("true", { $0.isBool }),
            ("1", { $0.isNumber }), ("1.5", { $0.isNumber }), ("NaN", { $0.isNumber }), ("'s'", { $0.isString }),
            ("10n", { $0.isBigInt }), ("Symbol('x')", { $0.isSymbol }), ("({})", { $0.isObject }),
            ("(function () {})", { $0.isObject }),
        ]
        for (i, (source, test)) in cases.enumerated() {
            let v = eval(source)
            XCTAssertTrue(test(v), source)
            for (j, (other, otherTest)) in cases.enumerated() where j != i {
                let same = ["1", "1.5", "NaN"].contains(source) && ["1", "1.5", "NaN"].contains(other)
                    || ["({})", "(function () {})"].contains(source) && ["({})", "(function () {})"].contains(other)
                if !same { XCTAssertFalse(otherTest(v), "\(source) vs \(other)") }
            }
            XCTAssertFalse(v.isException, source)
            context.release(v)
        }

        let thrown = eval("throw 1")
        XCTAssertTrue(thrown.isException)
        XCTAssertEqual(thrown, .exception)
        context.release(context.takeException())
    }

    // MARK: 3 ToString

    func testToString() {
        let cases: [(String, String)] = [
            ("[1, 2, [3, 4]]", "1,2,3,4"), ("({})", "[object Object]"), ("({ toString() { return 'custom' } })", "custom"),
            ("new Date(0).getTime()", "0"), ("1.5", "1.5"), ("null", "null"), ("undefined", "undefined"), ("true", "true"),
            ("'text'", "text"), ("10n", "10"), ("new Error('boom')", "Error: boom"),
            ("({ [Symbol.toPrimitive]() { return 7 } })", "7"), ("-0", "0"),
        ]
        for (source, expected) in cases {
            let v = eval(source)
            XCTAssertEqual(context.toString(v), expected, source)
            XCTAssertFalse(context.hasException, source)
            context.release(v)
        }
        // The existing display conversion is unchanged.
        let array = eval("[1, 2]")
        XCTAssertEqual(context.string(of: array), "[object Object]")
        context.release(array)
    }

    func testToStringThrows() {
        let thrower = eval("({ toString() { throw new RangeError('no text') } })")
        XCTAssertNil(context.toString(thrower))
        XCTAssertTrue(context.hasException)
        let error = context.takeException()
        XCTAssertEqual(context.errorText(error), "RangeError: no text")
        context.release(error)
        context.release(thrower)

        let symbol = eval("Symbol('s')")
        XCTAssertNil(context.toString(symbol))
        let typeError = context.takeException()
        XCTAssertTrue((context.errorText(typeError) ?? "").hasPrefix("TypeError"), context.errorText(typeError) ?? "")
        context.release(typeError)
        context.release(symbol)
        XCTAssertFalse(context.hasException)
    }

    // MARK: 4 Checked set

    func testSetChecked() {
        let object = eval("""
            ({ plain: 1,
               set bad(v) { throw new Error('setter says no') },
               set good(v) { this.stored = v },
               get readonly() { return 1 } })
            """)
        XCTAssertTrue(context.setChecked(object, "plain", context.number(2)))
        XCTAssertTrue(context.setChecked(object, "fresh", context.string("new")))
        XCTAssertTrue(context.setChecked(object, "good", context.number(5)))
        let stored = context.get(object, "stored")
        XCTAssertEqual(stored.asInt32, 5)
        context.release(stored)

        XCTAssertFalse(context.setChecked(object, "bad", context.number(1)))
        XCTAssertTrue(context.hasException)
        let error = context.takeException()
        XCTAssertEqual(context.errorText(error), "Error: setter says no")
        context.release(error)

        // Refused without an exception, unless strict.
        XCTAssertFalse(context.setChecked(object, "readonly", context.number(1)))
        XCTAssertFalse(context.hasException)
        XCTAssertFalse(context.setChecked(object, "readonly", context.number(1), strict: true))
        XCTAssertTrue(context.hasException)
        let strictError = context.takeException()
        XCTAssertTrue((context.errorText(strictError) ?? "").hasPrefix("TypeError"))
        context.release(strictError)

        let frozen = eval("Object.freeze({ a: 1 })")
        XCTAssertFalse(context.setChecked(frozen, "a", context.number(2)))
        XCTAssertFalse(context.setChecked(frozen, "b", context.number(2)))
        XCTAssertFalse(context.hasException)
        context.release(frozen)

        // Not an object: false, the value is released, nothing pending.
        XCTAssertFalse(context.setChecked(context.number(1), "x", context.string("dropped")))
        XCTAssertFalse(context.setChecked(.undefined, "x", context.string("dropped")))
        XCTAssertFalse(context.hasException)
        context.release(object)
    }

    func testSetCheckedIndex() {
        let array = eval("[1, 2, 3]")
        XCTAssertTrue(context.setChecked(array, index: 1, context.string("two")))
        XCTAssertTrue(context.setChecked(array, index: 5, context.number(6)))
        XCTAssertEqual(context.arrayLength(array), 6)
        XCTAssertEqual(context.toString(array), "1,two,3,,,6")
        context.release(array)

        let frozen = eval("Object.freeze([1])")
        XCTAssertFalse(context.setChecked(frozen, index: 0, context.number(9)))
        XCTAssertFalse(context.hasException)
        XCTAssertFalse(context.setChecked(frozen, index: 0, context.number(9), strict: true))
        XCTAssertTrue(context.hasException)
        context.release(context.takeException())
        context.release(frozen)
    }

    /// The existing `set` is untouched: a throwing setter still leaves the exception pending and returns nothing.
    func testPlainSetUnchanged() {
        let object = eval("({ set bad(v) { throw new Error('quiet') } })")
        context.set(object, "bad", context.number(1))
        XCTAssertTrue(context.hasException)
        context.release(context.takeException())
        context.release(object)
    }

    // MARK: 5 Typed descriptors

    func testTypedProperties() {
        let object = eval("({ a: 1, get b() { return 2 }, set b(v) {} })")
        context.define(object, "hidden", context.number(3), attributes: [.writable])
        let listed = context.properties(of: object)
        XCTAssertEqual(listed, [
            JustOwnProperty(name: "a", attributes: .all),
            JustOwnProperty(name: "b", attributes: [.configurable, .enumerable]),
            JustOwnProperty(name: "hidden", attributes: [.writable]),
        ])
        // Same data as the raw call.
        XCTAssertEqual(listed.map(\.attributes.rawValue), context.ownProperties(object).map(\.flags))

        let a = context.descriptor(of: object, "a")
        XCTAssertEqual(a?.value?.asInt32, 1)
        XCTAssertEqual(a?.attributes, .all)
        XCTAssertEqual(a?.isAccessor, false)
        XCTAssertNil(a?.getter)
        if let a { context.releaseDescriptor(a) }

        let b = context.descriptor(of: object, "b")
        XCTAssertNil(b?.value)
        XCTAssertEqual(b?.isAccessor, true)
        XCTAssertEqual(b?.attributes, [.configurable, .enumerable])
        XCTAssertEqual(b?.getter.map(context.isCallable), true)
        XCTAssertEqual(b?.setter.map(context.isCallable), true)
        if let b { context.releaseDescriptor(b) }

        XCTAssertNil(context.descriptor(of: object, "missing"))
        XCTAssertNil(context.descriptor(of: .null, "a"))
        XCTAssertEqual(context.properties(of: context.number(1)), [])
        context.release(object)
    }

    func testDescriptorRelease() {
        let object = eval("({ inner: { deep: true }, get g() { return 1 } })")
        let before = runtime.stats.liveObjects
        for name in ["inner", "g"] {
            let d = context.descriptor(of: object, name)!
            context.releaseDescriptor(d)
        }
        XCTAssertEqual(runtime.stats.liveObjects, before)
        context.release(object)
    }

    // MARK: 6 Promises

    func testMakePromiseResolve() {
        let capability = context.makePromise()
        XCTAssertTrue(context.isPromise(capability.promise))
        XCTAssertTrue(context.isCallable(capability.resolve) && context.isCallable(capability.reject))
        XCTAssertEqual(context.promiseStatus(capability.promise), .pending)
        XCTAssertNil(context.promiseResult(capability.promise))

        context.set(context.global, "p", context.retain(capability.promise))
        context.release(eval("var seen = 'nothing'; p.then(v => { seen = 'got ' + v }); p instanceof Promise"))
        let text = context.string("value")
        context.resolvePromise(capability, with: text)
        context.release(text)
        XCTAssertEqual(context.promiseStatus(capability.promise), .fulfilled)
        // The second settlement is ignored.
        context.rejectPromise(capability, message: "too late")
        XCTAssertEqual(context.settle(capability.promise, maxTurns: 10), .fulfilled)
        let result = context.promiseResult(capability.promise)!
        XCTAssertEqual(context.string(of: result), "value")
        context.release(result)
        let seen = eval("seen")
        XCTAssertEqual(context.string(of: seen), "got value")
        context.release(seen)
        context.releaseCapability(capability)
        XCTAssertFalse(context.hasException)
    }

    func testMakePromiseReject() {
        var rejections: [String] = []
        runtime.onPromiseRejection = { _, _, handled in rejections.append(handled ? "handled" : "unhandled") }
        let capability = context.makePromise()
        context.set(context.global, "p", context.retain(capability.promise))
        context.release(eval("var why; p.catch(e => { why = e.message })"))
        context.rejectPromise(capability, message: "no network")
        XCTAssertEqual(context.settle(capability.promise, maxTurns: 10), .rejected)
        let reason = context.promiseResult(capability.promise)!
        XCTAssertTrue(context.isError(reason))
        XCTAssertEqual(context.errorText(reason), "Error: no network")
        context.release(reason)
        let why = eval("why")
        XCTAssertEqual(context.string(of: why), "no network")
        context.release(why)
        XCTAssertEqual(rejections, [])           // a handler was attached before the rejection
        context.releaseCapability(capability)
        runtime.onPromiseRejection = nil

        let second = context.makePromise()
        let number = context.number(404)
        context.rejectPromise(second, with: number)
        XCTAssertEqual(context.promiseStatus(second.promise), .rejected)
        XCTAssertEqual(context.promiseResult(second.promise)?.asInt32, 404)
        context.releaseCapability(second)
    }

    func testResolveWithPromiseAdopts() {
        let outer = context.makePromise(), inner = context.makePromise()
        context.resolvePromise(outer, with: inner.promise)
        XCTAssertEqual(context.settle(outer.promise, maxTurns: 10), .pending)      // nothing can settle it yet
        context.resolvePromise(inner, with: context.number(7))
        XCTAssertEqual(context.settle(outer.promise, maxTurns: 10), .fulfilled)
        XCTAssertEqual(context.promiseResult(outer.promise)?.asInt32, 7)
        context.releaseCapability(outer); context.releaseCapability(inner)
    }

    func testMakePromiseDoesNotLeak() {
        let before = runtime.stats.liveObjects
        let capability = context.makePromise()
        XCTAssertGreaterThan(runtime.stats.liveObjects, before)
        context.resolvePromise(capability, with: .undefined)
        context.releaseCapability(capability)
        runtime.drainMicrotasks()
        runtime.collectGarbage()
        XCTAssertEqual(runtime.stats.liveObjects, before)

        let dropped = context.makePromise()      // never settled
        context.releaseCapability(dropped)
        runtime.collectGarbage()
        XCTAssertEqual(runtime.stats.liveObjects, before)
    }

    func testSettleRunsJobs() {
        let promise = eval("(async function () { let n = 0; for (let i = 0; i < 50; i++) n += await i; return n })()")
        XCTAssertEqual(context.promiseStatus(promise), .pending)
        XCTAssertEqual(context.settle(promise), .fulfilled)
        XCTAssertEqual(context.promiseResult(promise)?.asInt32, 1225)
        context.release(promise)
    }

    func testSettleRunsTimers() {
        let clock = JustManualClock(now: 0)
        runtime.clock = clock
        context.installTimers()
        let promise = eval("new Promise(done => setTimeout(() => setTimeout(() => done('late'), 500), 1000))")
        XCTAssertEqual(context.settle(promise, maxTurns: 100), .fulfilled)
        XCTAssertEqual(clock.now, 1500)          // the manual clock jumped to each deadline
        let result = context.promiseResult(promise)!
        XCTAssertEqual(context.string(of: result), "late")
        context.release(result)
        context.release(promise)
    }

    func testSettleIsBounded() {
        // Never settles and nothing is queued: returns at once.
        let never = eval("new Promise(() => {})")
        XCTAssertEqual(context.settle(never), .pending)
        context.release(never)

        // An interval keeps the loop busy for ever: the bound stops it.
        let clock = JustManualClock(now: 0)
        runtime.clock = clock
        context.installTimers()
        let busy = eval("var ticks = 0; var id = setInterval(() => { ticks++ }, 10); new Promise(() => {})")
        XCTAssertEqual(context.settle(busy, maxTurns: 25), .pending)
        let ticks = eval("clearInterval(id); ticks")
        XCTAssertGreaterThan(ticks.asInt32 ?? 0, 0)
        XCTAssertLessThanOrEqual(ticks.asInt32 ?? 99, 25)
        XCTAssertEqual(context.settle(busy, maxTurns: 0), .pending)
        context.release(busy)

        XCTAssertEqual(context.settle(context.number(1)), .notAPromise)
        XCTAssertEqual(context.settle(.undefined), .notAPromise)
    }

    func testSettleRejectedAndPostedTask() {
        let failing = eval("(async function () { await null; throw new TypeError('bad') })()")
        XCTAssertEqual(context.settle(failing), .rejected)
        let reason = context.promiseResult(failing)!
        XCTAssertEqual(context.errorText(reason), "TypeError: bad")
        context.release(reason)
        context.release(failing)

        // A task already posted on this thread settles the promise inside the bound.
        let capability = context.makePromise()
        let id = context.id
        let resolve = context.retain(capability.resolve)
        runtime.taskPort.post { rt in
            guard let ctx = rt.context(for: id) else { return }
            ctx.release(ctx.call(resolve, this: .undefined, args: [ctx.number(3)]))
            ctx.release(resolve)
        }
        XCTAssertEqual(context.settle(capability.promise, maxTurns: 10), .fulfilled)
        XCTAssertEqual(context.promiseResult(capability.promise)?.asInt32, 3)
        context.releaseCapability(capability)
    }

    func testSettleStopsOnTermination() {
        context.installTimers()
        let promise = eval("new Promise(done => setTimeout(() => { for (;;) {} }, 0))")
        runtime.interruptHook = { true }
        XCTAssertEqual(context.settle(promise, maxTurns: 50), .pending)
        runtime.interruptHook = nil
        XCTAssertTrue(context.hasException)
        let error = context.takeException()
        XCTAssertEqual(context.errorText(error), "Error: JavaScript execution terminated.")
        context.release(error)
        context.release(promise)

        // An ordinary pending exception does not stop it.
        context.release(eval("throw new Error('left pending')"))
        let fine = eval("(async function () { await null; return 1 })()")
        XCTAssertEqual(context.settle(fine), .fulfilled)
        context.release(fine)
    }

    /// A native function returns a promise and finishes it later from a posted task.
    func testNativeAsyncFunction() {
        var pending: [JustPromiseCapability] = []
        context.registerNativeFunction("later", length: 0) { ctx, _, _ in
            let capability = ctx.makePromise()
            pending.append(capability)
            return ctx.retain(capability.promise)
        }
        let promise = eval("(async function () { return 'answer ' + await later() })()")
        XCTAssertEqual(context.settle(promise, maxTurns: 10), .pending)
        XCTAssertEqual(pending.count, 1)
        for capability in pending {
            context.resolvePromise(capability, with: context.number(42))
            context.releaseCapability(capability)
        }
        pending.removeAll()
        XCTAssertEqual(context.settle(promise, maxTurns: 10), .fulfilled)
        let result = context.promiseResult(promise)!
        XCTAssertEqual(context.string(of: result), "answer 42")
        context.release(result)
        context.release(promise)
    }

    // MARK: 7 Scoped ownership

    func testWithScopeReleases() {
        let before = runtime.stats.liveObjects
        let text: String = context.withScope { scope in
            let object = scope.own(context.eval(source: "({ list: [1, 2, 3], name: 'n' })", filename: "s.js"))
            let list = scope.own(context.get(object, "list"))
            let name = scope.own(context.get(object, "name"))
            scope.own(context.number(1))                     // immediates are accepted and not counted
            scope.own(.undefined)
            XCTAssertEqual(scope.count, 3)
            XCTAssertGreaterThan(runtime.stats.liveObjects, before)
            return (context.toString(list) ?? "") + ":" + (context.string(of: name) ?? "")
        }
        XCTAssertEqual(text, "1,2,3:n")
        XCTAssertEqual(runtime.stats.liveObjects, before)
    }

    func testWithScopeReturnValueAndThrow() {
        let before = runtime.stats.liveObjects
        let kept = context.withScope { scope -> JustValue in
            let object = scope.own(context.makeObject())
            context.set(object, "inner", context.makeObject())
            let inner = scope.own(context.get(object, "inner"))
            return context.retain(inner)                     // outlives the scope
        }
        XCTAssertEqual(runtime.stats.liveObjects, before + 1)
        XCTAssertTrue(kept.isObject)
        context.release(kept)
        XCTAssertEqual(runtime.stats.liveObjects, before)

        struct Stop: Error {}
        XCTAssertThrowsError(try context.withScope { scope in
            scope.own(context.makeArray(capacity: 4))
            scope.own(context.makePromise())
            throw Stop()
        })
        XCTAssertEqual(runtime.stats.liveObjects, before)

        // Nested scopes release in order.
        context.withScope { outer in
            let o = outer.own(context.makeObject())
            context.withScope { inner in
                inner.own(context.retain(o))
                XCTAssertEqual(inner.context.id, context.id)
            }
            XCTAssertTrue(context.setChecked(o, "alive", .bool(true)))
        }
        XCTAssertEqual(runtime.stats.liveObjects, before)
    }

    func testWithValue() {
        let before = runtime.stats.liveObjects
        let length = context.withValue(eval("[1, 2, 3, 4]")) { context.arrayLength($0) }
        XCTAssertEqual(length, 4)
        XCTAssertEqual(context.withValue(eval("6 * 7")) { $0.asInt32 }, 42)
        XCTAssertEqual(context.withValue(eval("'a' + 'b'")) { context.string(of: $0) }, "ab")
        XCTAssertEqual(runtime.stats.liveObjects, before)
    }

    func testScopeSurvivesTeardown() {
        let rt = JustRuntime()
        let ctx = rt.newContext()
        ctx.withScope { scope in
            scope.own(ctx.makeObject())
            rt.teardown()                                    // values died with the heap: the scope must not touch them
        }
        XCTAssertTrue(rt.isTornDown)
    }

    // MARK: 8 Hooks with a context

    func testOnUncaughtError() {
        var reports: [String] = []
        let id = context.id
        runtime.onUncaughtError = { ctx, error in
            reports.append("\(ctx.id == id) " + (ctx.errorText(error) ?? "?"))
        }
        context.installTimers()
        context.release(eval("setTimeout(() => { throw new Error('in timer') }, 0); setTimeout(() => { throw 'text' }, 0)"))
        runtime.runLoop(until: .condition({ reports.count >= 2 || self.runtime.pendingTimerCount == 0 }))
        XCTAssertEqual(reports, ["true Error: in timer", "true text"])

        // Independent of onError: both are called, onError first; clearing one keeps the other.
        var order: [String] = []
        runtime.onError = { _ in order.append("plain") }
        runtime.onUncaughtError = { _, _ in order.append("context") }
        context.release(eval("setTimeout(() => { throw 1 }, 0)"))
        runtime.runLoop(until: .condition({ self.runtime.pendingTimerCount == 0 }))
        XCTAssertEqual(order, ["plain", "context"])
        runtime.onUncaughtError = nil
        context.release(eval("setTimeout(() => { throw 2 }, 0)"))
        runtime.runLoop(until: .condition({ self.runtime.pendingTimerCount == 0 }))
        XCTAssertEqual(order, ["plain", "context", "plain"])
        runtime.onUncaughtError = { _, _ in order.append("context") }
        runtime.onError = nil
        context.release(eval("setTimeout(() => { throw 3 }, 0)"))
        runtime.runLoop(until: .condition({ self.runtime.pendingTimerCount == 0 }))
        XCTAssertEqual(order, ["plain", "context", "plain", "context"])
        runtime.onUncaughtError = nil
        XCTAssertNil(runtime.onUncaughtError)
    }

    func testOnUnhandledRejection() {
        var reports: [String] = []
        let id = context.id
        runtime.onUnhandledRejection = { ctx, promise, reason, handled in
            reports.append("\(ctx.id == id) \(ctx.isPromise(promise)) \(handled) " + (ctx.errorText(reason) ?? "?"))
        }
        context.release(eval("var lost = Promise.reject(new Error('nobody listens'))"))
        runtime.drainMicrotasks()
        XCTAssertEqual(reports, ["true true false Error: nobody listens"])
        context.release(eval("lost.catch(() => {})"))
        runtime.drainMicrotasks()
        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(reports.last, "true true true Error: nobody listens")

        // Both hooks run, the old one first.
        var order: [String] = []
        runtime.onPromiseRejection = { _, _, _ in order.append("plain") }
        runtime.onUnhandledRejection = { _, _, _, _ in order.append("context") }
        context.release(eval("Promise.reject(1)"))
        runtime.drainMicrotasks()
        XCTAssertEqual(order, ["plain", "context"])
        runtime.onPromiseRejection = nil
        context.release(eval("Promise.reject(2)"))
        runtime.drainMicrotasks()
        XCTAssertEqual(order, ["plain", "context", "context"])
        runtime.onUnhandledRejection = nil
        context.release(eval("Promise.reject(3)"))
        runtime.drainMicrotasks()
        XCTAssertEqual(order.count, 3)
    }

    /// The hook's context is the realm of the promise / error, also when the host holds no context for it.
    func testHookContextIsTheRealm() {
        var seen: [String] = []
        runtime.onUnhandledRejection = { ctx, _, _, _ in
            ctx.withValue(ctx.eval(source: "typeof marker === 'undefined' ? 'none' : marker", filename: "m.js")) {
                seen.append("\(ctx.id) " + (ctx.string(of: $0) ?? "?"))
            }
        }
        var other: JustContext? = context.newRealm()
        let otherID = other!.id
        other!.release(other!.eval(source: "var marker = 'second realm'", filename: "m.js"))
        context.release(eval("var marker = 'first realm'; Promise.reject(1)"))
        runtime.drainMicrotasks()
        other!.release(other!.eval(source: "Promise.reject(2)", filename: "m.js"))
        runtime.drainMicrotasks()
        XCTAssertEqual(seen, ["\(context.id) first realm", "\(otherID) second realm"])

        // The realm lives on (its global is reachable from the first realm); its context handle is gone.
        context.set(context.global, "otherGlobal", context.retain(other!.global))
        other = nil
        XCTAssertNil(runtime.context(for: otherID))
        context.release(eval("otherGlobal.Promise.reject(3)"))
        runtime.drainMicrotasks()
        XCTAssertEqual(seen.count, 3)
        XCTAssertTrue(seen[2].hasSuffix(" second realm"), seen[2])
        runtime.onUnhandledRejection = nil
    }
}
