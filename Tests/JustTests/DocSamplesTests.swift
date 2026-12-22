// DocSamplesTests.swift — every code sample in README.md, GETTING_STARTED.md and API.md, compiled and run.
//
// Each test holds one sample between `// sample: <name>` and `// end sample` and asserts the output the document
// states. The samples use the public API only (plain `import Just`, not `@testable`), so a sample that compiles here
// compiles for an embedder. `print` is shadowed by a method that records the lines.
//
// When a sample changes, change it here and in the document together.

import Foundation
import XCTest
import Just

final class DocSamplesTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var output: [String] = []

    override func setUp() {
        runtime = JustRuntime()
        context = runtime.newContext()
        output = []
    }
    override func tearDown() {
        context = nil
        runtime.teardown()
        runtime = nil
    }

    /// Stands in for Swift's `print` inside the samples.
    private func print(_ items: Any...) {
        output.append(items.map { "\($0)" }.joined(separator: " "))
    }

    // MARK: README

    func testQuickstart() {
        // sample: quickstart
        let runtime = JustRuntime()
        let context = runtime.newContext()

        // A Swift function that JavaScript can call. Arguments are borrowed, the result is owned by the caller.
        context.registerNativeFunction("greet", length: 1) { ctx, _, args in
            let name = args.count > 0 ? ctx.string(of: args[0]) ?? "?" : "?"
            return ctx.string("Hello, \(name)!")
        }

        let value = context.eval(source: "greet('world') + ' ' + (6 * 7)", filename: "hello.js")
        if value.isException {
            let error = context.takeException()
            print(context.errorText(error) ?? "unknown error")
            context.release(error)
        } else {
            print(context.string(of: value) ?? "")      // Hello, world! 42
        }
        context.release(value)                          // every result is owned: release it
        runtime.teardown()
        // end sample
        XCTAssertEqual(output, ["Hello, world! 42"])
    }

    // MARK: GETTING_STARTED

    func testEvaluateAndRead() {
        // sample: evaluate
        let runtime = JustRuntime()
        let context = runtime.newContext()

        let sum = context.eval(source: "1 + 2", filename: "sum.js")
        print(sum.kind, sum.asInt32 ?? -1)              // number 3
        context.release(sum)

        let text = context.eval(source: "['a', 'b'].join('-').toUpperCase()", filename: "text.js")
        print(text.kind, context.string(of: text) ?? "")   // string A-B
        context.release(text)

        // Globals stay between evaluations on the same context.
        context.release(context.eval(source: "var counter = 10", filename: "state.js"))
        let next = context.eval(source: "++counter", filename: "state.js")
        print(next.asInt32 ?? -1)                       // 11
        context.release(next)

        runtime.teardown()
        // end sample
        XCTAssertEqual(output, ["number 3", "string A-B", "11"])
    }

    func testReadingValues() {
        // sample: reading
        context.withScope { scope in                    // everything given to scope.own is released at the closing brace
            let value = scope.own(context.eval(source: "({ name: 'Ada', tags: ['x', 'y'], ratio: 0.5, ok: true })",
                                               filename: "v.js"))

            let name = scope.own(context.get(value, "name"))
            print(context.string(of: name) ?? "")       // Ada
            let ratio = scope.own(context.get(value, "ratio"))
            print(ratio.asDouble ?? .nan)               // 0.5
            let ok = scope.own(context.get(value, "ok"))
            print(ok.asBool ?? false)                   // true

            let tags = scope.own(context.get(value, "tags"))
            var items: [String] = []
            for i in 0..<(context.arrayLength(tags) ?? 0) {
                let item = scope.own(context.get(tags, index: UInt32(i)))
                items.append(context.string(of: item) ?? "")
            }
            print(context.isArray(tags), items)         // true ["x", "y"]

            // string(of:) never runs script, so it does not call toString(). toString(_:) is JavaScript's String(x).
            print(context.string(of: tags) ?? "")       // [object Object]
            print(context.toString(tags) ?? "")         // x,y

            let json = scope.own(context.get(context.global, "JSON"))
            let stringify = scope.own(context.get(json, "stringify"))
            let encoded = scope.own(context.call(stringify, this: json, args: [value]))
            print(context.string(of: encoded) ?? "")    // {"name":"Ada","tags":["x","y"],"ratio":0.5,"ok":true}
        }
        // end sample
        XCTAssertEqual(output, ["Ada", "0.5", "true", "true [\"x\", \"y\"]", "[object Object]", "x,y",
                                "{\"name\":\"Ada\",\"tags\":[\"x\",\"y\"],\"ratio\":0.5,\"ok\":true}"])
    }

    func testPassingValuesIn() {
        // sample: passing
        // set consumes the value it is given, so a fresh value needs no release.
        context.set(context.global, "limit", context.number(3))
        context.set(context.global, "title", context.string("report"))

        let point = context.makeObject()
        context.set(point, "x", context.number(1.5))
        context.set(point, "y", context.number(2.5))
        // To keep using `point` after handing it over, give `set` its own reference.
        context.set(context.global, "point", context.retain(point))

        let list = context.makeArray([context.number(1), context.number(2), context.string("three")])
        context.set(context.global, "list", list)       // consumed: do not release `list`

        let result = context.eval(source: "title + ':' + limit + ':' + (point.x + point.y) + ':' + list.length",
                                  filename: "in.js")
        print(context.string(of: result) ?? "")         // report:3:4:3
        context.release(result)
        context.release(point)                          // our own reference

        // set reports nothing. setChecked returns false when the assignment did not happen.
        let sized = context.eval(source: "({ set size(v) { if (v < 0) throw new RangeError('negative size') } })",
                                 filename: "in.js")
        print(context.setChecked(sized, "size", context.number(4)))     // true
        if !context.setChecked(sized, "size", context.number(-1)) {     // the setter threw: the exception is pending
            context.withValue(context.takeException()) { print(context.errorText($0) ?? "") }   // RangeError: negative size
        }
        context.release(sized)
        // end sample
        XCTAssertEqual(output, ["report:3:4:3", "true", "RangeError: negative size"])
    }

    func testCallingJavaScript() {
        // sample: calling
        context.release(context.eval(source: """
            function add(a, b) { return a + b }
            class Counter { constructor(start) { this.n = start } bump() { return ++this.n } }
            """, filename: "lib.js"))

        // Call a global function. Arguments are borrowed: the caller still owns them.
        let add = context.get(context.global, "add")
        let a = context.number(40), b = context.number(2)
        let sum = context.call(add, this: context.undefined, args: [a, b])
        print(sum.asInt32 ?? -1)                        // 42
        context.release(sum)
        context.release(add)

        // `class` declarations are not properties of the global object, so read the binding with eval.
        let counterClass = context.eval(source: "Counter", filename: "lib.js")
        let counter = context.construct(counterClass, args: [context.number(9)])
        let bump = context.get(counter, "bump")
        let bumped = context.call(bump, this: counter, args: [])
        print(bumped.asInt32 ?? -1)                     // 10
        context.release(bumped)
        context.release(bump)
        context.release(counter)
        context.release(counterClass)
        // end sample
        XCTAssertEqual(output, ["42", "10"])
    }

    func testNativeFunctions() {
        // sample: native
        // A global function. `args` is an UnsafeBufferPointer<JustValue>, valid only during the call.
        context.registerNativeFunction("clamp", length: 3) { ctx, _, args in
            guard args.count == 3,
                  let value = ctx.toDouble(args[0]), let low = ctx.toDouble(args[1]), let high = ctx.toDouble(args[2])
            else { return ctx.throwTypeError("clamp(value, low, high) needs three numbers") }
            return ctx.number(min(max(value, low), high))
        }

        // Methods on an object of your own. JustArgs gives `undefined` for a missing argument.
        let store = context.makeObject()
        var saved: [String: String] = [:]
        context.defineMethod(on: store, name: "put", length: 2) { ctx, _, args in
            guard let key = ctx.string(of: args[0]), let value = ctx.string(of: args[1]) else { return ctx.undefined }
            saved[key] = value
            return ctx.bool(true)
        }
        context.defineMethod(on: store, name: "get", length: 1) { ctx, _, args in
            guard let key = ctx.string(of: args[0]), let value = saved[key] else { return ctx.null }
            return ctx.string(value)                    // a new value: the caller receives the only reference
        }
        // To return an argument itself, return a retained copy.
        context.defineMethod(on: store, name: "echo", length: 1) { ctx, _, args in ctx.retain(args[0]) }
        context.set(context.global, "store", store)     // consumed

        let result = context.eval(source: """
            store.put('colour', 'green');
            var caught;
            try { clamp(1) } catch (e) { caught = e.name + ': ' + e.message }
            [clamp(15, 0, 10), store.get('colour'), store.get('missing'), store.echo('same'), caught].join(' | ')
            """, filename: "native.js")
        print(context.string(of: result) ?? "")
        // 10 | green |  | same | TypeError: clamp(value, low, high) needs three numbers
        context.release(result)
        print(saved)                                    // ["colour": "green"]
        // end sample
        XCTAssertEqual(output, ["10 | green |  | same | TypeError: clamp(value, low, high) needs three numbers",
                                "[\"colour\": \"green\"]"])
    }

    func testExceptions() {
        // sample: exceptions
        func run(_ source: String) -> String {
            let value = context.eval(source: source, filename: "try.js")
            defer { context.release(value) }
            guard value.isException else { return context.string(of: value) ?? "" }
            let error = context.takeException()         // owned; clears the pending exception
            defer { context.release(error) }
            return "threw " + (context.errorText(error) ?? "?")
        }
        print(run("2 + 2"))                             // 4
        print(run("null.length"))                       // threw TypeError: ...
        print(run("throw new RangeError('too big')"))   // threw RangeError: too big
        print(run("throw 'plain string'"))              // threw plain string
        print(run("let x = ;").hasPrefix("threw SyntaxError"))   // true

        // The thrown value is an ordinary value: read its properties.
        let value = context.eval(source: "function f() { throw new Error('inside f') }; f()", filename: "stack.js")
        if value.isException {
            let error = context.takeException()
            let message = context.get(error, "message")
            let stack = context.get(error, "stack")
            print(context.isError(error), context.string(of: message) ?? "")   // true inside f
            print((context.string(of: stack) ?? "").contains("stack.js"))      // true
            context.release(stack)
            context.release(message)
            context.release(error)
        }
        context.release(value)
        print(context.hasException)                     // false
        // end sample
        XCTAssertEqual(output.count, 8)
        XCTAssertEqual(output[0], "4")
        XCTAssertTrue(output[1].hasPrefix("threw TypeError: "), output[1])
        XCTAssertEqual(Array(output[2...]), ["threw RangeError: too big", "threw plain string", "true",
                                             "true inside f", "true", "false"])
    }

    func testPromises() {
        // sample: promises
        let promise = context.eval(source: """
            async function load() { const n = await Promise.resolve(20); return n + 22 }
            load()
            """, filename: "async.js")
        print(context.promiseStatus(promise))           // pending
        context.drainMicrotasks()                       // run the queued promise jobs
        print(context.promiseStatus(promise))           // fulfilled
        if let result = context.promiseResult(promise) {
            print(result.asInt32 ?? -1)                 // 42
            context.release(result)
        }
        context.release(promise)

        // settle(_:) runs jobs (and timers, if installed) until the promise is settled, and returns its status.
        let failing = context.eval(source: "Promise.reject(new Error('no network'))", filename: "async.js")
        if context.settle(failing) == .rejected, let reason = context.promiseResult(failing) {
            print(context.errorText(reason) ?? "")      // Error: no network
            context.release(reason)
        }
        context.release(failing)
        // end sample
        XCTAssertEqual(output, ["pending", "fulfilled", "42", "Error: no network"])
    }

    func testPromiseFromSwift() {
        // sample: promise-from-swift
        // A native function that returns a promise and settles it later.
        var waiting: [JustPromiseCapability] = []
        context.registerNativeFunction("fetchAnswer", length: 0) { ctx, _, _ in
            let capability = ctx.makePromise()          // the promise, its resolve and its reject: all owned
            waiting.append(capability)
            return ctx.retain(capability.promise)       // JavaScript receives its own reference
        }
        let promise = context.eval(source: "fetchAnswer().then(n => 'answer ' + n)", filename: "swift-promise.js")
        print(context.settle(promise))                  // pending: Swift has not answered yet

        // Later, on the runtime's thread (for example in a task posted with taskPort):
        for capability in waiting {
            context.resolvePromise(capability, with: context.number(42))   // or rejectPromise(capability, message: "...")
            context.releaseCapability(capability)
        }
        waiting.removeAll()
        print(context.settle(promise))                  // fulfilled
        context.withValue(context.promiseResult(promise) ?? .undefined) { print(context.string(of: $0) ?? "") }   // answer 42
        context.release(promise)
        // end sample
        XCTAssertEqual(output, ["pending", "fulfilled", "answer 42"])
    }

    func testTimersAndEventLoop() {
        // sample: timers
        context.installTimers()                         // setTimeout, setInterval, queueMicrotask, ...
        context.release(context.eval(source: """
            var log = [];
            setTimeout(() => log.push('timer'), 5);
            Promise.resolve().then(() => log.push('microtask'));
            log.push('script');
            """, filename: "loop.js"))
        runtime.runLoop()                               // returns when no timer or task is left
        let log = context.eval(source: "log.join(' ')", filename: "loop.js")
        print(context.string(of: log) ?? "")            // script microtask timer
        context.release(log)
        // end sample
        XCTAssertEqual(output, ["script microtask timer"])
    }

    func testManualClock() {
        // sample: manual-clock
        let clock = JustManualClock(now: 0)
        runtime.clock = clock                           // set the clock before any timer is scheduled
        context.installTimers()
        context.release(context.eval(source: "var fired = 0; setTimeout(() => { fired = 1 }, 60000)", filename: "t.js"))
        runtime.tick()                                  // nothing is due yet
        clock.advance(by: 60000)
        runtime.tick()                                  // the timer runs now
        let fired = context.eval(source: "fired", filename: "t.js")
        print(fired.asInt32 ?? -1, runtime.pendingTimerCount)   // 1 0
        context.release(fired)
        // end sample
        XCTAssertEqual(output, ["1 0"])
    }

    func testUncaughtErrorsAndRejections() {
        let runtime: JustRuntime = self.runtime, context: JustContext = self.context
        // sample: uncaught
        var reports: [String] = []
        context.installTimers()
        // The runtime stores these closures: use their `ctx` parameter, and do not capture the runtime or a context.

        // An exception that a timer callback, a posted task or a microtask did not catch. Borrowed for the call.
        runtime.onUncaughtError = { ctx, error in
            reports.append("uncaught " + (ctx.errorText(error) ?? "?"))
        }
        // A promise rejected with no handler (handled == false), or one that got a handler later (true).
        runtime.onUnhandledRejection = { ctx, _, reason, handled in
            reports.append((handled ? "handled " : "unhandled ") + (ctx.errorText(reason) ?? "?"))
        }
        context.release(context.eval(source: """
            setTimeout(() => { throw new Error('in timer') }, 0);
            Promise.reject(new Error('nobody listens'));
            """, filename: "bad.js"))
        runtime.runLoop()
        print(reports.sorted())     // ["uncaught Error: in timer", "unhandled Error: nobody listens"]
        // end sample
        XCTAssertEqual(output, ["[\"uncaught Error: in timer\", \"unhandled Error: nobody listens\"]"])
    }

    func testInterrupt() {
        // sample: interrupt
        let deadline = Date().addingTimeInterval(0.2)
        runtime.interruptHook = { Date() > deadline }   // true stops the running script
        let value = context.eval(source: "for (;;) {}", filename: "spin.js")
        if value.isException {
            let error = context.takeException()
            print(context.errorText(error) ?? "")       // Error: JavaScript execution terminated.
            context.release(error)
        }
        context.release(value)
        runtime.interruptHook = nil

        // The context is usable again once the exception has been taken.
        let after = context.eval(source: "'still alive'", filename: "spin.js")
        print(context.string(of: after) ?? "")          // still alive
        context.release(after)
        // end sample
        XCTAssertEqual(output, ["Error: JavaScript execution terminated.", "still alive"])
    }

    func testMemoryLimit() {
        // sample: memory-limit
        var options = JustOptions()
        options.memoryLimit = 16 << 20                  // bytes of JavaScript heap; 0 = no limit
        let runtime = JustRuntime(options: options)
        let context = runtime.newContext()

        let value = context.eval(source: """
            var parts = [];
            for (var i = 0; i < 400; i++) parts.push(String(i % 10).repeat(1 << 20));
            parts.length
            """, filename: "big.js")
        if value.isException {
            let error = context.takeException()
            print(context.errorText(error) ?? "")       // RangeError: Out of memory
            context.release(error)
        }
        context.release(value)
        print(runtime.stats.bytes < 64 << 20)           // true
        runtime.teardown()
        // end sample
        XCTAssertEqual(output, ["RangeError: Out of memory", "true"])
    }

    func testConsole() {
        // sample: console
        var options = JustOptions()
        options.globalScope = .window                   // adds console, URL, TextEncoder, ... to the global
        let runtime = JustRuntime(options: options)
        let context = runtime.newContext()

        var lines: [String] = []
        runtime.consoleSink = { message in lines.append("[\(message.level.rawValue)] \(message.text)") }
        context.release(context.eval(source: "console.log('sum', 1 + 2); console.warn('careful')", filename: "log.js"))
        print(lines)                                    // ["[log] sum 3", "[warning] careful"]
        runtime.teardown()
        // end sample
        XCTAssertEqual(output, ["[\"[log] sum 3\", \"[warning] careful\"]"])
    }

    func testModules() {
        // sample: modules
        let files = ["math.mjs": "export function square(x) { return x * x }"]
        // The loader is synchronous. `url` is the key of the module map: one module record per URL.
        context.setModuleLoader { specifier, referrer in
            guard let text = files[specifier] else { return .failure(message: "Cannot find module '\(specifier)'") }
            return .source(url: "app:///" + specifier, text: text)
        }
        let promise = context.evaluateModule(
            source: "import { square } from 'math.mjs'; export const answer = square(7) - 7",
            url: "app:///main.mjs")
        if context.settle(promise) == .fulfilled, let namespace = context.moduleNamespace(url: "app:///main.mjs") {
            let answer = context.get(namespace, "answer")
            print(answer.asInt32 ?? -1)                 // 42
            context.release(answer)
            context.release(namespace)
        }
        context.release(promise)

        let missing = context.evaluateModule(source: "import 'nowhere.mjs'", url: "app:///other.mjs")
        if context.settle(missing) == .rejected, let reason = context.promiseResult(missing) {
            print(context.errorText(reason) ?? "")      // TypeError: Cannot find module 'nowhere.mjs'
            context.release(reason)
        }
        context.release(missing)
        // end sample
        XCTAssertEqual(output, ["42", "TypeError: Cannot find module 'nowhere.mjs'"])
    }

    func testBytecode() throws {
        // sample: bytecode
        // Build time (any thread, no runtime needed): compile a classic script to a .justbc file.
        let source = "function area(w, h) { return w * h }\narea(6, 7)"
        let file: Data = try JustBytecode.compile(source: source, options: .init(filename: "area.js"))

        let info = try JustBytecode.info(of: file)
        print(info.filename, info.isCompatible, info.hasSource)     // area.js true true
        print(JustBytecode.isBytecode(file), JustBytecode.sourceHash(source) == info.sourceHash)   // true true

        // Run time: no parsing or compiling. Throws before anything runs when the file cannot be loaded.
        do {
            let value = try context.eval(bytecode: file)
            print(value.asInt32 ?? -1)                  // 42
            context.release(value)
        } catch {
            // A file from another engine build, or a damaged one: fall back to the source.
            context.release(context.eval(source: source, filename: "area.js"))
        }

        // A damaged file is refused.
        do {
            _ = try context.eval(bytecode: file.prefix(40))
        } catch {
            print(error)                                // Just bytecode: truncated file
        }
        // end sample
        XCTAssertEqual(output, ["area.js true true", "true true", "42", "Just bytecode: truncated file"])
    }

    func testModuleBytecode() throws {
        // sample: module-bytecode
        // The host's code cache: it hands back a file compiled from exactly this module text, or nil.
        final class Cache: JustScriptCodeCache {
            var files: [String: Data] = [:]             // keyed by the full source text
            var served: [String] = []
            func bytecode(forModule source: String, url: String) -> Data? {
                if files[source] != nil { served.append(url) }
                return files[source]
            }
            // Classic <script> elements of a hosted page; not used here.
            func bytecode(forScript source: String, filename: String) -> Data? { nil }
            func scriptRanFromSource(_ source: String, filename: String, passes: JustPassSwitches) {}
            func bytecodeRefused(_ error: JustBytecodeError, forScript source: String, filename: String) {}
        }

        // Build time: compile the module's text with `module` set.
        let math = "export function square(x) { return x * x }"
        var options = JustBytecode.CompileOptions(filename: "app:///math.mjs")
        options.module = true
        let file = try JustBytecode.compile(source: math, options: options)
        print(try JustBytecode.info(of: file).module)   // true

        // Run time: the module loader still supplies the text; the cache supplies the compiled file for it.
        let cache = Cache()
        cache.files[math] = file
        runtime.scriptCodeCache = cache
        context.setModuleLoader { specifier, _ in .source(url: "app:///" + specifier, text: math) }
        let promise = context.evaluateModule(
            source: "import { square } from 'math.mjs'; globalThis.answer = square(7) - 7",
            url: "app:///main.mjs")
        context.drainMicrotasks()
        let answer = context.get(context.global, "answer")
        print(answer.asInt32 ?? -1, cache.served)       // 42 ["app:///math.mjs"]
        context.release(answer)
        context.release(promise)

        // A module file is not a script: eval(bytecode:) refuses it before anything runs.
        do {
            _ = try context.eval(bytecode: file)
        } catch {
            print("refused")                            // refused
        }
        // end sample
        XCTAssertEqual(output, ["true", "42 [\"app:///math.mjs\"]", "refused"])
    }

    func testPostingFromAnotherThread() {
        // sample: task-port
        let port = runtime.taskPort                     // Sendable: the one part of a runtime other threads may use
        var received: [String] = []
        context.registerNativeFunction("deliver", length: 1) { ctx, _, args in
            received.append(ctx.string(of: args[0]) ?? "")
            return ctx.undefined
        }
        let contextID = context.id                      // a plain number: safe to send to another thread

        DispatchQueue.global().async {
            let payload = "downloaded on a background thread"
            // The closure runs later, on the runtime's thread, inside tick() or runLoop().
            port.post { runtime in
                guard let ctx = runtime.context(for: contextID) else { return }
                let deliver = ctx.get(ctx.global, "deliver")
                let text = ctx.string(payload)
                ctx.release(ctx.call(deliver, this: ctx.undefined, args: [text]))
                ctx.release(text)
                ctx.release(deliver)
            }
        }
        runtime.runLoop(until: .condition({ !received.isEmpty }))   // waits for the post
        print(received)                                 // ["downloaded on a background thread"]
        // end sample
        XCTAssertEqual(output, ["[\"downloaded on a background thread\"]"])
    }

    func testOwnership() {
        // sample: ownership
        let before = runtime.stats.liveObjects

        let object = context.makeObject()               // owned: +1
        let again = context.retain(object)              // +1, same object
        context.set(context.global, "kept", again)      // consumed by set: the global now holds that reference
        context.release(object)                         // -1: the global's reference keeps it alive
        print(runtime.stats.liveObjects - before)       // 1

        context.delete(context.global, "kept")          // the last owner lets go: freed at once
        print(runtime.stats.liveObjects - before)       // 0

        // A reference cycle is freed by the cycle collector, not by the last release.
        context.release(context.eval(source: "(function () { var a = {}, b = { a }; a.b = b })()", filename: "cycle.js"))
        print(runtime.stats.liveObjects - before)       // 2
        runtime.collectGarbage()
        print(runtime.stats.liveObjects - before)       // 0
        // end sample
        XCTAssertEqual(output, ["1", "0", "2", "0"])
    }

    func testScopes() {
        // sample: scopes
        let before = runtime.stats.liveObjects
        let summary: String = context.withScope { scope in
            let user = scope.own(context.eval(source: "({ name: 'Ada', langs: ['Swift', 'JS'] })", filename: "u.js"))
            let name = scope.own(context.get(user, "name"))
            let langs = scope.own(context.get(user, "langs"))
            return (context.string(of: name) ?? "") + " knows " + (context.toString(langs) ?? "")
        }
        print(summary)                                  // Ada knows Swift,JS

        let answer = context.withValue(context.eval(source: "6 * 7", filename: "u.js")) { $0.asInt32 ?? -1 }
        print(answer, runtime.stats.liveObjects - before)   // 42 0
        // end sample
        XCTAssertEqual(output, ["Ada knows Swift,JS", "42 0"])
    }

    // MARK: API

    func testInspection() {
        // sample: inspection
        let object = context.eval(source: "({ a: 1, get b() { return 2 } })", filename: "inspect.js")
        context.define(object, "hidden", context.number(3), attributes: [.writable])

        for property in context.properties(of: object) {
            print(property.name, property.attributes.contains(.enumerable), property.attributes.contains(.writable))
        }
        // a true true
        // b true false
        // hidden false true

        if let descriptor = context.descriptor(of: object, "b") {
            print(descriptor.isAccessor, descriptor.getter != nil)      // true true
            context.releaseDescriptor(descriptor)
        }
        context.release(object)
        // end sample
        XCTAssertEqual(output, ["a true true", "b true false", "hidden false true", "true true"])
    }

    func testBufferBytes() {
        // sample: buffers
        let bytes = context.eval(source: "new Uint8Array([1, 2, 3, 4])", filename: "bytes.js")
        // The pointer is valid only inside the closure, and the closure must not call back into JavaScript.
        let copy = context.withBufferSourceBytes(bytes) { buffer, _ in Array(buffer) }
        print(copy ?? [])                               // [1, 2, 3, 4]
        _ = context.withMutableBufferViewBytes(bytes) { buffer, _ in buffer[0] = 9 }
        let first = context.get(bytes, index: 0)
        print(first.asInt32 ?? -1)                      // 9
        context.release(first)
        context.release(bytes)
        // end sample
        XCTAssertEqual(output, ["[1, 2, 3, 4]", "9"])
    }

    func testRealms() {
        // sample: realms
        let other = context.newRealm()                  // its own global object and built-ins, same runtime and heap
        context.release(context.eval(source: "var who = 'first'", filename: "a.js"))
        let seen = other.eval(source: "typeof who", filename: "b.js")
        print(other.string(of: seen) ?? "")             // undefined
        other.release(seen)

        // Values can cross: both contexts belong to one runtime.
        let array = context.eval(source: "[1, 2, 3]", filename: "a.js")
        other.set(other.global, "borrowed", other.retain(array))
        let check = other.eval(source: "borrowed.length + ':' + (borrowed instanceof Array)", filename: "b.js")
        print(other.string(of: check) ?? "")            // 3:false
        other.release(check)
        context.release(array)
        // end sample
        XCTAssertEqual(output, ["undefined", "3:false"])
    }
}
