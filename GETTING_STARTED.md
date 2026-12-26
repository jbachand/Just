# Getting started with Just

This guide shows how to embed Just in a Swift program: create a runtime, run JavaScript, move values in and out,
expose Swift functions, and handle errors, promises and timers. Every sample is compiled and run by
`Tests/JustTests/DocSamplesTests.swift` (the JustSDK samples by `Tests/JustSDKTests/DocSamplesSDKTests.swift`); the
comments show the real output.

Install instructions are in the [README](README.md#install). The full list of calls is in the
[API reference](API.md).

Contents: [The two objects](#the-two-objects) · [Evaluate a script](#evaluate-a-script) ·
[Ownership](#ownership) ([Scopes](#scopes)) · [Read results](#read-results) · [Pass values in](#pass-values-in) ·
[Call JavaScript from Swift](#call-javascript-from-swift) · [Expose Swift functions](#expose-swift-functions) ·
[Exceptions](#exceptions) · [Promises and jobs](#promises-and-jobs) · [Timers and the event loop](#timers-and-the-event-loop) ·
[Threads](#threads) · [Limits and interrupts](#limits-and-interrupts) · [Console and the web-style global](#console-and-the-web-style-global) ·
[Modules](#modules) · [Precompiled bytecode files](#precompiled-bytecode-files) · [JustSDK](#justsdk) ·
[Limitations](#limitations)

## The two objects

- `JustRuntime` owns the heap, the job queue and the event loop. Create one per thread that runs JavaScript.
- `JustContext` is a realm seen from Swift: a global object and its built-ins. `runtime.newContext()` returns a
  context on the runtime's first realm. Calling it twice gives two handles to the same global;
  `context.newRealm()` gives a separate global on the same heap.
- `JustValue` is an 8-byte value (a number, a boolean, `undefined`, `null`, or a reference to a string, object,
  symbol or BigInt). It is a plain struct: copying it does not retain anything.

Call `runtime.teardown()` when you are done. It frees the heap; contexts of that runtime stop working (a later call
traps with a message). A runtime that is never torn down is torn down when it is deallocated, which happens only
after its contexts are gone, because each context keeps its runtime alive.

## Evaluate a script

```swift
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
```

`eval(source:filename:kind:)` runs a classic script. `filename` appears in stack traces. `kind: .strict` runs the
source as strict code; `kind: .module` evaluates it as a module and returns a promise (see [Modules](#modules)).

The result is the script's completion value. `eval` does not run promise jobs or timers; see
[Promises and jobs](#promises-and-jobs).

## Ownership

This is the part to get right first. Just does not use Swift's ARC for JavaScript values: a `JustValue` is not
released for you unless you hand it to a scope (see [Scopes](#scopes) below).

| Situation | Rule |
|---|---|
| A method returns a `JustValue` | You own it. Call `context.release(value)` when done. |
| You pass a value as an argument | It is borrowed. You still own it and still release it. |
| `set`, `define`, `defineAccessor`, `makeArray(_:)`, `throw(_:)` | They consume the value. Do not release it afterwards. Pass `context.retain(value)` if you want to keep using it. |
| `context.global`, hook arguments, native-function arguments | Borrowed. Valid only while their owner is alive or the call lasts. Use `context.retain` to keep one. |
| A native function's return value | The caller receives ownership. Return a new value, or `ctx.retain(argument)`. |
| Numbers, booleans, `undefined`, `null` | Not reference counted. `release` and `retain` accept them and do nothing, so you can release every result without checking its type. |

Releasing too often frees memory that is still in use; releasing too seldom leaks until `teardown()`. Neither is
detected in a release build. `runtime.stats.liveObjects` is a cheap way to check for leaks in a test:

```swift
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
```

Objects are freed at the moment their last reference goes away. Objects that reference each other in a cycle wait
for the cycle collector, which runs by itself after `JustOptions.cycleThreshold` bytes have been allocated, or when
you call `runtime.collectGarbage()`. `runtime.idleTick()` collects only if enough has been allocated to be worth
it; call it when your app is idle.

### Scopes

`context.withScope` releases, when its closure returns or throws, every value that was passed to `scope.own(_:)`.
`context.withValue` does the same for one value. Both are built on `release`, and can be mixed with it.

```swift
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
```

- A value owned by a scope must not also be released by hand, and must not be given to a call that consumes its
  argument (`set`, `define`, `makeArray(_:)`, `throw(_:)`) without `context.retain`.
- To return a `JustValue` out of a scope, return `context.retain(value)`; the caller then owns that reference.
- The scope object must not be used after the closure returns.

## Read results

```swift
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
```

- `value.kind` tells the type, and so do the tests `isUndefined`, `isNull`, `isNullish`, `isBool`, `isNumber`,
  `isString`, `isSymbol`, `isBigInt`, `isObject` and `isException`. `asInt32`, `asDouble` and `asBool` read a primitive without conversion and return
  nil for other types. `asInt32` is nil for a number stored as a double (for example `0.5`); `asDouble` works for
  every number.
- `context.toDouble`, `toInt32` and `toBool` apply JavaScript's conversions. `toDouble` and `toInt32` can run
  script (`valueOf`) and return nil if that threw.
- `context.string(of:)` converts a primitive with JavaScript's ToString. For an object it does not run
  `toString()`: it returns `"Name: message"` for an Error, `"function"` for a function and `"[object Object]"`
  for everything else, arrays included. It returns nil for a symbol.
- `context.toString(_:)` is JavaScript's ToString: it calls the object's `toString()` or `valueOf()`. It returns
  nil when that threw (or the value is a symbol), with the exception pending.

## Pass values in

```swift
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
```

Make values with `context.number(_:)`, `bool(_:)`, `string(_:)`, `makeObject()`, `makeArray(_:)`, and the
properties `context.undefined` and `context.null` (also `JustValue.undefined`, `.null` and `.bool(_:)`, which
need no context).

`set` consumes the value and returns nothing. `setChecked(_:_:_:strict:)` does the same and returns whether the
assignment happened: false when a setter threw (the exception is pending), when the property is read-only or the
object is frozen (nothing is pending, unless `strict: true` asks for the TypeError of strict code), and when the
target is not an object.

## Call JavaScript from Swift

```swift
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
```

`call` and `construct` return `.exception` (check `isException`) when the function threw.

## Expose Swift functions

```swift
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
```

- `registerNativeFunction(_:length:_:)` puts a function on the global object. `defineFunction(on:name:length:_:)`
  and `defineMethod(on:name:length:_:)` put one on any object. `makeFunction(name:length:_:)` returns a function
  value without attaching it.
- The closure receives the context, the `this` value and the arguments. All three are borrowed.
- To throw, return the result of `ctx.throwError(_:)`, `throwTypeError(_:)`, `throwRangeError(_:)`,
  `throwSyntaxError(_:)` or `ctx.throw(_:)`.
- If the closure calls back into JavaScript and gets `.exception`, it should return that value so the error keeps
  propagating. If it wants to handle the error, it must use `ctx.takeCatchableException()`, which returns nil for a
  termination (interrupt or out of memory) that has to be passed on.
- The closure is kept until the function object is freed or the context goes away. It must not keep a strong
  reference to the context or the runtime; use the `ctx` parameter.

## Exceptions

```swift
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
```

A thrown value stays pending in the runtime until `takeException()` removes it. Always take it before the next
evaluation. `errorText(_:)` gives `"Name: message"` for an Error object and the string form of other values.

## Promises and jobs

Promise reactions and `await` continuations are jobs (microtasks). Just queues them and runs them only when you
ask, so you decide where the checkpoints are.

```swift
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
```

`drainMicrotasks()` runs jobs until the queue is empty and returns how many ran.

`context.settle(promise, maxTurns:)` runs jobs and event-loop turns until the promise is settled, and returns its
status. It is bounded: it returns `.pending` after `maxTurns` turns (default 10,000), and at once when no job, task
or timer is left that could settle the promise. One turn is one `runtime.tick()`; when only a timer is pending,
waiting for it counts as a turn. It does not wait for a task that another thread has not posted yet: use
`runtime.runLoop(until: .condition { ... })` for that. Call it with no script running.

To finish a Swift operation with a promise, make the promise in Swift. `makePromise()` returns the promise with
its `resolve` and `reject` functions:

```swift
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
```

`resolvePromise` and `rejectPromise` borrow their value. Only the first of them has an effect. Resolving with
another promise adopts that promise's state.

Uncaught errors in jobs and timers, and promises rejected without a handler, are reported through two hooks:

```swift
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
```

The context a hook receives is one for the realm in which the error or the promise was created. `runtime.onError`
and `runtime.onPromiseRejection` are the same two hooks without the context parameter.

## Timers and the event loop

A new context has no `setTimeout`. `installTimers()` adds `setTimeout`, `clearTimeout`, `setInterval`,
`clearInterval` and `queueMicrotask`. `runtime.runLoop()` then runs timers, posted tasks and the jobs they queue.

```swift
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
```

- `runLoop()` (the same as `runLoop(until: .idle)`) blocks the calling thread until no timer and no task is left.
  A script that keeps a `setInterval` alive never becomes idle; use `.deadline(_:)` or `.condition(_:)` to bound it.
- `tick()` runs at most one task and then the jobs, and never waits. Use it to drive Just from your own run loop,
  with `nextTimerDeadline` to know when to call it again.

For tests, a manual clock makes timers deterministic:

```swift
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
```

## Threads

One thread per runtime. A `JustRuntime`, its contexts and every `JustValue` from it may be used only on the thread
that created the runtime. Debug builds trap on a call from another thread; release builds do not check.

- Different runtimes on different threads are independent and can run at the same time.
- Values cannot move between runtimes. Convert to Swift types (or JSON text) and rebuild on the other side.
- `JustBytecode.compile` and the other `JustBytecode` functions can run on any thread.
- The one thing other threads may touch is `runtime.taskPort`. It posts a closure that runs later on the
  runtime's thread:

```swift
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
```

`post` returns false once the runtime has been torn down. `JustRuntimePool` builds runtimes on a background
thread ahead of time and hands each one to the thread that calls `take()`.

## Limits and interrupts

Stop a script that runs too long with `interruptHook`. The engine calls it on the runtime's thread from time to
time while script runs; returning true ends the script with an error that JavaScript `catch` cannot intercept.

```swift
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
```

Limit memory with `JustOptions.memoryLimit`. A script that goes over it is ended the same way.

```swift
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
```

Other limits in `JustOptions`: `maxCallDepth` (default 100,000 frames; exceeding it throws a `RangeError`) and
`regexStepLimit` (backtracking steps for one regular expression match).

These limits bound a script's time and memory. They are not a security sandbox: see [SECURITY.md](SECURITY.md).

## Console and the web-style global

By default the global object holds only what ECMAScript defines: there is no `console`. Setting
`JustOptions.globalScope = .window` adds a browser-style surface (`console`, `URL`, `TextEncoder`, `fetch`,
`structuredClone`, events and more), created lazily on first use. `JustOptions.features` narrows which families
are installed.

```swift
var options = JustOptions()
options.globalScope = .window                   // adds console, URL, TextEncoder, ... to the global
let runtime = JustRuntime(options: options)
let context = runtime.newContext()

var lines: [String] = []
runtime.consoleSink = { message in lines.append("[\(message.level.rawValue)] \(message.text)") }
context.release(context.eval(source: "console.log('sum', 1 + 2); console.warn('careful')", filename: "log.js"))
print(lines)                                    // ["[log] sum 3", "[warning] careful"]
runtime.teardown()
```

`runtime.consoleSink` receives the messages of every context; `context.consoleSink` overrides it for one. With no
sink, console output is dropped. The network, storage and DOM parts of this surface need host objects that are
outside the scope of this guide.

## Modules

```swift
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
```

- The loader is synchronous: it must return the module's text before it returns. Fetch sources ahead of time if
  they come from the network.
- The loader receives the specifier exactly as written and the URL of the importing module. Resolving relative
  specifiers is the loader's job.
- `evaluateModule` returns a promise. Top-level `await` means it can still be pending after the call; `settle`
  runs the jobs and timers it waits for.
- `import()` in a classic script uses the same loader.

## Precompiled bytecode files

Ahead-of-time compilation: `JustBytecode.compile` turns a script into a `.justbc` file when the app is built, and
`JustContext.eval(bytecode:)` runs the file with no parsing or compiling. The command-line form is
`just --compile script.js` (it writes `script.justbc`; `just --bc-info` prints a file's header).

```swift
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
```

Rules, in short (details in [docs/JUST_BYTECODE.md](docs/JUST_BYTECODE.md)):

- A file is written for a version of Just's instruction set (`JustBytecode.isa`, "1.0"), not for one build. Later
  releases keep running it as long as the instruction set's major version stays the same. A file a build cannot run
  runs from the source stored in it (unless you stripped the source, which throws
  `JustBytecodeError.isaMismatch` before anything runs). `JustBytecode.info(of:).isCompatible` answers the question
  without a runtime.
- A bytecode file is trusted input, like native code. Load only files your own build produced. Never load one
  that was downloaded or supplied by a user.
- One classic script or one ES module per file. `eval(bytecode:)` runs script files only; module files are
  described below.
- The file is larger than minified source (about three times). `CompileOptions.includeSource = false` makes it
  smaller, at the cost of `Function.prototype.toString`, source excerpts in error messages, and line numbers.

### Modules in bytecode files

A module is compiled with `CompileOptions.module = true`. Modules run through the module loader, so a module file
is not passed to `eval(bytecode:)`. Instead the runtime asks its code cache, an object of yours that conforms to
`JustScriptCodeCache` and is set as `runtime.scriptCodeCache`. The loader supplies the module's text as before;
for each text the runtime asks the cache for a file compiled from exactly that text and, given one, builds the
module from the file without parsing. Linking and evaluation are unchanged, and each dependency comes from its own
file or from source.

```swift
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
```

- The cache owns keying and storage. It must return only a file its own build compiled from exactly that source
  text: compare the full text or a cryptographic hash. The loader checks the container, not that the file matches
  the text. The trusted-input rule above applies to every file the cache returns.
- A file the build cannot load is reported to `bytecodeRefused(_:forModule:url:)` and the module is compiled from
  its text, so a stale file costs time, not correctness.
- `just --compile` writes classic scripts only; module files are made with `JustBytecode.compile`.
- The three `forScript` methods serve the classic `<script>` elements of a hosted web page, which is part of the
  undocumented host surface; a plain embedder returns nil from the first and leaves the other two empty.

## JustSDK

JustSDK is a second library in this package (`import JustSDK`). It runs a script written for a web page inside a
native app, on a headless page, and reports what the script does as native events.

```swift
// A script written for a web page. `.url(...)` and `.file(...)` load one the same way.
let script = """
var analytics = {
  track: function (name, props) {
    console.log("tracking", name);
    return fetch("https://collect.example.net/v1/track", { method: "POST", body: JSON.stringify({ event: name, props: props }) })
      .then(function (response) { return response.status; });
  }
};
"""

var configuration = WebSDKHost.Configuration()
configuration.appName = "MyApp"
configuration.appVersion = "3.1"
configuration.callbackQueue = DispatchQueue(label: "sdk.events")    // where events arrive; main by default
let host = WebSDKHost(configuration: configuration)

// One headless page per load. `page` is the URL the script believes it runs on.
let sdk = try await host.load(.text(script), page: "https://app.example.com/") { sdk in
    // Set before the script runs, so no event is missed.
    sdk.onEvent = { event in
        if case .console(let message) = event { print("console:", message.text) }
    }
    // Every request passes here before it leaves the device. This one is read and answered locally.
    sdk.requestHandler = { request in
        print(request.method, request.url, request.bodyText ?? "")
        return .respond(.noContent)
    }
}

// Call into the script as the page would. A returned promise is awaited.
let status = try await sdk.call("analytics.track", ["checkout", ["total": 42]])
print(status)                                   // 204
let agent = try await sdk.evaluate("navigator.userAgent")
print(agent.stringValue == host.userAgent, host.userAgent.hasSuffix("Just/0.4 MyApp/3.1"))   // true true
```

What the script gets: `window`, `document` with `head` and `body`, `location`, `navigator`, timers, promises,
`fetch`, `XMLHttpRequest`, `navigator.sendBeacon`, `WebSocket`, `EventSource`, `localStorage`, `sessionStorage`,
`document.cookie`, `crypto`, `performance`, ES modules, `document.currentScript`, and script elements it inserts
itself (with Subresource Integrity checked). The page goes through `DOMContentLoaded`, `load` and `pageshow`. On
UIKit platforms it becomes `hidden` when the app goes to the background, which is when most such scripts flush;
`setVisible(_:)` does the same by hand.

What the app gets, through `onEvent` or the `events()` stream:

| Event | When |
|---|---|
| `.request`, `.response`, `.requestFailed` | Every fetch, XHR, beacon, image, script load, WebSocket and EventSource. |
| `.webSocketSent` | A frame the script sent. |
| `.console` | `console.log` and the other console methods. |
| `.error` | An uncaught exception or an unhandled promise rejection. |
| `.storage`, `.cookies` | The script changed `localStorage`, `sessionStorage` or its cookies. |
| `.message` | The script called `JustBridge.postMessage(name, body)`. |
| `.domEvent` | A DOM event the app subscribed to with `addEventListener`. |
| `.elementInserted` | The script added an element (an iframe, an image, a script, something it would have drawn). |
| `.navigation`, `.dialog` | The script tried to navigate or to show a dialog. Nothing happens; the app is told. |

Rules:

- One page per `load`, each with its own thread, heap, globals, cookies and storage. Scripts that must share
  globals go in one `load([...])` call. `sdk.close()` ends a page, `host.closeAll()` ends all of them.
- `requestHandler` runs on a background thread while the script waits. It returns `.proceed`,
  `.rewrite(request)`, `.block`, or a local answer such as `.respond(.noContent)` or `.respond(.json(...))`. Keep
  it quick.
- `evaluate(_:)` and `call(_:_:)` return JSON-shaped `WebSDKValue`s and await a returned promise. A script that
  throws gives `WebSDKError.script`. `expose(_:function:)` makes a Swift closure callable from the script.
- A script that throws while it loads does not fail the load, as in a browser: the error is an `.error` event and
  is listed in `sdk.loadErrors`. A script that cannot be fetched or read does throw.
- With `Configuration.storageDirectory` set, `localStorage` and persistent cookies are kept on disk per origin;
  without it they are in memory.
- The user agent is honest: `Mozilla/5.0 (<OS> <version>) Just/<version> <App>/<version>`, with an empty
  `navigator.vendor`. The page never claims to be a browser. Set `Configuration.userAgent` only to something that
  is true of your app.

A script compiled ahead of time loads with `WebSDKScript.precompiled`. The rules of
[precompiled bytecode files](#precompiled-bytecode-files) apply: the exact build that wrote the file, and files
from your own build only.

```swift
// Build time. `just --compile sdk.js` does the same from the command line.
let source = "var sdk = { version: '3.1', add: function (a, b) { return a + b } }"
try source.write(to: sourceFile, atomically: true, encoding: .utf8)
try JustBytecode.compile(source: source, options: .init(filename: "sdk.js")).write(to: bytecodeFile)

// Run time: nothing is parsed. `source` runs instead when this engine build cannot load the file.
let host = WebSDKHost()
let sdk = try await host.load(.precompiled(bytecodeFile, source: sourceFile), page: "https://app.example.com/")
let sum = try await sdk.call("sdk.add", [2, 3])
print(sum, sdk.loadErrors.isEmpty)              // 5 true
host.closeAll()
```

A precompiled script is a classic script and runs as plain global code, so it has no `document.currentScript`.
With no `source`, a file that cannot be loaded makes `load` throw.

Limits: no layout, rendering, canvas output or media (element sizes are zero); `iframe` contents do not load;
service workers and IndexedDB are not connected; selector queries copy the document on each call. The `just-sdk`
command-line tool runs the same page from a terminal and prints every event; see the
[README](README.md#the-just-sdk-tool).

## Limitations

Things the public API cannot do today, found while writing these samples:

- Release is automatic only inside `withScope` / `withValue`. Outside them every owned `JustValue` needs a
  matching `release`, and mistakes are not detected in a release build.
- `settle` does not wait for work that another thread has not posted yet, and nothing times out for you: a promise
  that depends on something that never happens stays `.pending`.
- A native function cannot be called with `new`, and there is no public way to attach a Swift object to a
  JavaScript object. Keep Swift state in the closure, or in a table keyed by a number stored on the object.
- No public way to make or read a symbol, a BigInt, an ArrayBuffer or a typed array directly. Create them with
  `eval` or by calling the JavaScript constructor; read bytes with `withBufferSourceBytes`.
- Property access is by string name or array index only (no symbol keys).
- The module loader is synchronous. A module's bytecode file is used only through `runtime.scriptCodeCache`.
- `JustValue` is `Equatable`, but `==` compares the raw value: two strings with equal text are usually not `==`.
  Compare through `string(of:)` or in JavaScript.
- Apple platforms only.
