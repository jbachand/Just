# Just API reference

The public API an embedder should use, grouped by task. Signatures are copied from the sources (`Sources/Just/API`
unless noted) without the `public` keyword. Runnable examples are in [GETTING_STARTED.md](GETTING_STARTED.md).

Conventions used by every call (the full table is in [Ownership](GETTING_STARTED.md#ownership)):

- **owned**: the caller must `release` the returned value.
- **borrowed**: valid only while its owner lives or the call lasts; `retain` to keep it.
- **consumes**: the call takes over the value passed; do not release it afterwards.
- All calls on a runtime, its contexts and its values must come from the thread that created the runtime, except
  where a type is marked Sendable below.

## Version

```swift signature
enum JustVersion
static let major = 0
static let minor = 1
static let patch = 0
static let string = "\(major).\(minor).\(patch)"
```

`JustVersion.string` is `"0.4.0"`. `just --version` prints it.

## Runtime

```swift signature
final class JustRuntime
init(options: JustOptions = .init())
var options: JustOptions
func newContext() -> JustContext
func context(for id: UInt32) -> JustContext?
func teardown()
var isTornDown: Bool
```

| Symbol | Notes |
|---|---|
| `init(options:)` | Creates the heap on the calling thread, which becomes the runtime's thread. |
| `newContext()` | A context on the runtime's first realm. Every call returns a handle to the same global object. |
| `context(for:)` | Finds a live context by its `id`; nil once it is gone. Use this in stored closures instead of capturing a context. |
| `teardown()` | Frees the heap. Safe to call twice. Must not be called while script is running. Contexts become unusable. |

### Options

```swift signature
struct JustOptions: Sendable, Equatable
var maxCallDepth = 100_000
var memoryLimit = 0
var cycleThreshold = 4 << 20
var maxJobsPerDrain = 1000
var regexStepLimit = 10_000_000
var locale: String? = nil
var timeZone: String? = nil
var globalScope: JustGlobalScope = .none
var features: JustWebFeatures = .all
var disabledFeatures: Set<String> = []
var userAgent: String? = nil
```

| Field | Meaning |
|---|---|
| `maxCallDepth` | JavaScript call depth before `RangeError: Maximum call stack size exceeded.` |
| `memoryLimit` | Heap byte limit; 0 means none. Going over ends the script with an uncatchable `RangeError: Out of memory`. |
| `cycleThreshold` | Bytes allocated between automatic cycle-collector runs. |
| `maxJobsPerDrain` | Most host tasks run by one `drainTasks()` call. |
| `regexStepLimit` | Backtracking step budget for one regular expression match. |
| `locale`, `timeZone` | Defaults for Intl and Date (BCP 47 tag, IANA zone name); nil uses the system's. |
| `globalScope` | `.none` (ECMAScript global only), `.window` or `.worker` (adds the web-style surface). |
| `features`, `disabledFeatures` | Which families of the web-style surface are installed. |
| `userAgent` | `navigator.userAgent` when the web-style surface is installed; nil uses the engine's default. |

Other fields (`allowsSyncXHR`, `prewarm`, `storageQuota`) apply only to hosts that render web pages.

## Evaluate

```swift signature
final class JustContext
enum Kind { case global, module, strict }
func eval(source: String, filename: String, kind: Kind = .global) -> JustValue
func eval(bytecode: Data, filename: String? = nil) throws(JustBytecodeError) -> JustValue
func eval(bytecode p: UnsafeRawBufferPointer, filename: String? = nil) throws(JustBytecodeError) -> JustValue
```

All three return an owned completion value, or `.exception` (test with `isException`) when the script threw.
`kind: .module` returns the module's evaluation promise. The bytecode forms (declared in
`Sources/Just/Bytecode/BytecodeCompile.swift`) throw before anything runs when the file cannot be loaded, which
includes a file from any other build of Just and a file that holds a module.

## Exceptions

```swift signature
var hasException: Bool
func takeException() -> JustValue
func takeCatchableException() -> JustValue?
func errorText(_ exception: JustValue) -> String?
func throwError(_ message: String) -> JustValue
func throwTypeError(_ message: String) -> JustValue
func throwRangeError(_ message: String) -> JustValue
func throwSyntaxError(_ message: String) -> JustValue
func `throw`(_ value: JustValue) -> JustValue
```

| Symbol | Notes |
|---|---|
| `takeException()` | Owned. Clears the pending exception (and ends a termination). Returns `undefined` when nothing is pending. |
| `takeCatchableException()` | For a native function that wants to handle an error from a nested call: nil when the pending exception is a termination, which the function must pass on by returning the `.exception` value it received. |
| `errorText(_:)` | `"Name: message"` for an Error object, otherwise the value's string form. |
| `throwError(_:)` and the others | Set the pending exception and return the `.exception` value; return that from a native function. `throw(_:)` consumes its argument. |

## Values

```swift signature
struct JustValue: Equatable
enum JustValueKind: Sendable { case undefined, null, bool, number, string, bigint, symbol, object, exception }
var kind: JustValueKind
var isUndefined: Bool
var isNull: Bool
var isNullish: Bool
var isBool: Bool
var isNumber: Bool
var isString: Bool
var isSymbol: Bool
var isBigInt: Bool
var isObject: Bool
var isException: Bool
var asInt32: Int32?
var asDouble: Double?
var asBool: Bool?
static let undefined: JustValue
static let null: JustValue
static let exception: JustValue
static func bool(_ b: Bool) -> JustValue
```

`JustValue` (`Sources/Just/Runtime/Value.swift`) has no public initialiser; other values come from a context.
`isNullish` is true for `undefined` and `null`. `.exception` is what a call returns when script threw: it is a
marker, not the thrown value (`takeException()` gives that). `asInt32` is nil for a number held as a double; `asDouble` works for every number. `==` compares the raw
8 bytes: equal numbers and the same object compare equal, two separate strings with the same text do not.

Make values:

```swift signature
var undefined: JustValue
var null: JustValue
func bool(_ b: Bool) -> JustValue
func number(_ d: Double) -> JustValue
func number(_ i: Int) -> JustValue
func string(_ s: String) -> JustValue
func makeObject() -> JustValue
func makeObject(proto: JustValue) -> JustValue
func makeArray(capacity: Int = 0) -> JustValue
func makeArray(_ values: [JustValue]) -> JustValue
```

`string`, `makeObject` and `makeArray` return owned values. `makeArray(_:)` consumes its elements.
`makeObject(proto:)` borrows `proto`; `null` gives an object with no prototype.

Convert values:

```swift signature
func string(of v: JustValue) -> String?
func toString(_ v: JustValue) -> String?
func toDouble(_ v: JustValue) -> Double?
func toInt32(_ v: JustValue) -> Int32?
func toBool(_ v: JustValue) -> Bool
```

`string(of:)` applies ToString to a primitive and does not run script for an object (see
[Read results](GETTING_STARTED.md#read-results)). `toString(_:)` is ToString for every value: it runs an object's
`toString` / `valueOf` / `Symbol.toPrimitive`, and returns nil with the exception pending when that threw or the
value is a symbol. `toDouble` and `toInt32` apply ToNumber and ToInt32, can run script, and return nil when that
threw (the exception is pending).

Reference counts:

```swift signature
func retain(_ v: JustValue) -> JustValue
func release(_ v: JustValue)
func withScope<R>(_ body: (JustScope) throws -> R) rethrows -> R
func withValue<R>(_ value: JustValue, _ body: (JustValue) throws -> R) rethrows -> R
final class JustScope
let context: JustContext
func own(_ value: JustValue) -> JustValue
func own(_ capability: JustPromiseCapability) -> JustPromiseCapability
var count: Int
```

| Symbol | Notes |
|---|---|
| `withScope` | Releases everything passed to `scope.own` when the closure returns or throws, last owned first. Return a `JustValue` out of it as `retain(value)`. |
| `withValue` | Consumes one owned value: runs the closure with it, then releases it. |
| `JustScope.own` | Takes ownership of an owned value and returns it for use inside the scope. Numbers, booleans, `undefined`, `null` and `.exception` are accepted and ignored. Traps when called after the scope ended. |
| `JustScope.count` | Reference-counted values held. |

If the runtime is torn down inside the closure, the scope releases nothing (the values went with the heap).

## Objects and properties

```swift signature
var global: JustValue
func get(_ o: JustValue, _ name: String) -> JustValue
func get(_ o: JustValue, index: UInt32) -> JustValue
func set(_ o: JustValue, _ name: String, _ v: JustValue)
func set(_ o: JustValue, index: UInt32, _ v: JustValue)
func setChecked(_ o: JustValue, _ name: String, _ v: JustValue, strict: Bool = false) -> Bool
func setChecked(_ o: JustValue, index: UInt32, _ v: JustValue, strict: Bool = false) -> Bool
func define(_ o: JustValue, _ name: String, _ v: JustValue, attributes: JustPropertyAttributes = .all) -> Bool
func defineAccessor(_ o: JustValue, _ name: String, getter: JustValue, setter: JustValue, attributes: JustPropertyAttributes = [.configurable]) -> Bool
func delete(_ o: JustValue, _ name: String) -> Bool
func has(_ o: JustValue, _ name: String) -> Bool
func getPrototype(_ o: JustValue) -> JustValue
func setPrototype(_ o: JustValue, _ proto: JustValue) -> Bool
func isArray(_ v: JustValue) -> Bool
func arrayLength(_ v: JustValue) -> Int?
```

| Symbol | Notes |
|---|---|
| `global` | Borrowed. The context's global object. |
| `get` | Owned. Runs getters; returns `.exception` if one threw. |
| `set` | Consumes the value. Ordinary assignment semantics (setters run, non-strict). Does nothing but release the value when `o` is not an object. |
| `setChecked` | `set` that reports the outcome. Consumes the value. True when the assignment happened. False when a setter threw (the exception is pending), when the property is read-only or the object not extensible (nothing pending; with `strict: true` a TypeError is pending), or when `o` is not an object. |
| `define` | Consumes the value. Creates or redefines an own data property; false on failure. |
| `defineAccessor` | Consumes getter and setter (pass `undefined` for none). |
| `has` | The `in` operator: own and inherited properties. |
| `getPrototype` | Owned; `null` for none. |
| `arrayLength` | The `length` of an array-like as an integer; nil for a non-object. |

```swift signature
struct JustPropertyAttributes: OptionSet, Sendable
static let configurable = JustPropertyAttributes(rawValue: 1)
static let writable = JustPropertyAttributes(rawValue: 2)
static let enumerable = JustPropertyAttributes(rawValue: 4)
static let all: JustPropertyAttributes = [.configurable, .writable, .enumerable]
static let method: JustPropertyAttributes = [.configurable, .writable]
```

## Call JavaScript

```swift signature
func call(_ f: JustValue, this: JustValue, args: [JustValue]) -> JustValue
func call(_ f: JustValue) -> JustValue
func construct(_ f: JustValue, args: [JustValue]) -> JustValue
func construct(_ f: JustValue, args: [JustValue], newTarget: JustValue?) -> JustValue
func isCallable(_ v: JustValue) -> Bool
func isConstructor(_ v: JustValue) -> Bool
```

Arguments are borrowed, the result is owned, and `.exception` means the callee threw.

## Native functions

```swift signature
func registerNativeFunction(_ name: String, length: Int, _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue)
func defineFunction(on object: JustValue, name: String, length: Int, _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue)
func defineMethod(on object: JustValue, name: String, length: Int, _ body: @escaping (JustContext, JustValue, JustArgs) -> JustValue)
func makeFunction(name: String, length: Int, _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue) -> JustValue
struct JustArgs: RandomAccessCollection
subscript(i: Int) -> JustValue
```

The closure receives `(context, this, arguments)`, all borrowed, and returns an owned value. `length` is the
function's JavaScript `length` property. Functions are installed writable, configurable and not enumerable, like
built-ins. `registerNativeFunction` installs on the global object. `makeFunction` returns an owned, unattached
function. `JustArgs` returns `undefined` for an index past the end. A native function cannot be used with `new`.

## Promises and jobs

```swift signature
func drainMicrotasks() -> Int
var hasPendingJobs: Bool
enum JustPromiseStatus { case pending, fulfilled, rejected, notAPromise }
func isPromise(_ v: JustValue) -> Bool
func promiseStatus(_ p: JustValue) -> JustPromiseStatus
func promiseResult(_ p: JustValue) -> JustValue?
func settle(_ promise: JustValue, maxTurns: Int = 10_000) -> JustPromiseStatus
struct JustPromiseCapability
let promise: JustValue
let resolve: JustValue
let reject: JustValue
func makePromise() -> JustPromiseCapability
func resolvePromise(_ capability: JustPromiseCapability, with value: JustValue)
func rejectPromise(_ capability: JustPromiseCapability, with reason: JustValue)
func rejectPromise(_ capability: JustPromiseCapability, message: String)
func releaseCapability(_ capability: JustPromiseCapability)
var onPromiseRejection: ((_ promise: JustValue, _ reason: JustValue, _ handled: Bool) -> Void)?
var onUnhandledRejection: ((_ context: JustContext, _ promise: JustValue, _ reason: JustValue, _ handled: Bool) -> Void)?
```

| Symbol | Notes |
|---|---|
| `settle` | Runs jobs and event-loop turns until the promise is settled or `maxTurns` turns have run, and returns the status then. One turn is one `tick()`; waiting on the clock for the next timer counts as a turn. Returns `.pending` at once when no job, task or timer is left. Never waits for a post from another thread. Returns early, with the exception pending, when an interrupt or the memory limit ended a job. With script on the stack (inside a native function) it only runs the queued jobs. |
| `makePromise` | A pending promise of the context's realm and its two settling functions. All three values are owned; `releaseCapability` releases them. |
| `resolvePromise`, `rejectPromise` | Call `resolve` / `reject`. The value is borrowed. Only the first call has an effect. `rejectPromise(_:message:)` rejects with a new `Error`. Reactions run at the next job checkpoint. |
| `onUnhandledRejection` | On `JustRuntime`. `onPromiseRejection` with a context for the promise's realm: one the host still holds, else a temporary handle. Arguments are borrowed. Independent of `onPromiseRejection`; when both are set, that one is called first. |

`drainMicrotasks()` and `hasPendingJobs` exist on both `JustContext` and `JustRuntime` and act on the whole
runtime. `promiseResult` returns the owned value or reason of a settled promise, nil while pending.
`onPromiseRejection` (on `JustRuntime`) is called with `handled == false` when a promise is rejected with no
handler and `true` when one is attached later; its arguments are borrowed.

## Event loop and timers

```swift signature
func installTimers(lazy: Bool = true)
func tick() -> Bool
func runLoop(until stop: JustLoopStop = .idle) -> Int
enum JustLoopStop
case idle
case deadline(Double)
case condition(() -> Bool)
var nextTimerDeadline: Double?
var pendingTimerCount: Int
var pendingTaskCount: Int
var onError: ((JustValue) -> Void)?
var onUncaughtError: ((_ context: JustContext, _ error: JustValue) -> Void)?
var taskPort: JustTaskPort
final class JustTaskPort: @unchecked Sendable
func post(_ body: @escaping (JustRuntime) -> Void) -> Bool
```

| Symbol | Notes |
|---|---|
| `installTimers` | On `JustContext`. Adds `setTimeout`, `clearTimeout`, `setInterval`, `clearInterval`, `queueMicrotask` to the global. |
| `tick()` | One turn: at most one posted task or due timer, then all jobs. Never waits. True when anything ran. |
| `runLoop(until:)` | Runs turns, waiting for the next timer or post, until the stop condition. Returns the number of turns that ran something. Returns early, with the exception pending, when an interrupt or the memory limit ended a task. |
| `JustLoopStop` | `.idle`: nothing queued and no timer pending. `.deadline(ms)`: the clock reached `ms`. `.condition`: the closure returned true (checked before each turn). |
| `onError` | An exception that a timer callback, task or job did not catch. The value is borrowed. The loop continues. |
| `onUncaughtError` | `onError` with a context for the realm the error object was created in (for a thrown primitive, the realm that was running). Independent of `onError`; when both are set, `onError` is called first. The closure must not capture the runtime or a context. |
| `taskPort`, `post` | The only thread-safe entry. The closure runs on the runtime's thread in a later turn. False after teardown. |

Clocks:

```swift signature
protocol JustClock: AnyObject
var now: Double { get }
func idle(until deadline: Double?, wait: (_ seconds: Double?) -> Void)
var clock: JustClock
final class JustSystemClock: JustClock, @unchecked Sendable
static let shared = JustSystemClock()
final class JustManualClock: JustClock
init(now: Double = 0)
func advance(by ms: Double)
```

Times are monotonic milliseconds. Set `runtime.clock` before any timer is scheduled.

## Limits, interrupts and memory

```swift signature
var interruptHook: (() -> Bool)?
func collectGarbage() -> Int
func idleTick() -> Bool
var stats: JustRuntimeStats
struct JustRuntimeStats: Sendable, Equatable
var liveObjects: Int
var bytes: Int
var bytesSinceCollection: Int
var collections: Int
var isIdle: Bool
```

| Symbol | Notes |
|---|---|
| `interruptHook` | Called on the runtime's thread while script runs; true ends the script with the uncatchable error `JavaScript execution terminated.` |
| `collectGarbage()` | Runs the cycle collector now; returns the number of objects freed. |
| `idleTick()` | Collects only when enough has been allocated since the last run; for idle moments. |
| `stats` | `bytes` is the figure `memoryLimit` is compared with (strings, buffers and other counted blocks). |
| `isIdle` | No script on the stack. |

## Modules

```swift signature
func setModuleLoader(_ loader: ((_ specifier: String, _ referrer: String?) -> JustModuleLoadResult)?)
enum JustModuleLoadResult
case source(url: String, text: String)
case failure(message: String)
case error(kind: JustModuleErrorKind, message: String)
enum JustModuleErrorKind { case error, typeError, syntaxError, rangeError, referenceError }
func setImportMetaHook(_ hook: ((_ url: String, _ meta: JustValue) -> Void)?)
func evaluateModule(source: String, url: String) -> JustValue
func moduleNamespace(url: String) -> JustValue?
func discardModules()
```

| Symbol | Notes |
|---|---|
| `setModuleLoader` | Synchronous. `referrer` is the importing module's URL, or the script's filename for `import()` in a script. `.source(url:text:)` gives the resolved URL (the module map key and `import.meta.url`) and the text. `.failure` rejects with a TypeError. |
| `setImportMetaHook` | Fills a module's `import.meta` object (borrowed) the first time the module reads it. |
| `evaluateModule` | Owned promise: fulfilled with `undefined`, or rejected with the parse, load, link or evaluation error. |
| `moduleNamespace` | Owned namespace object of a linked module; nil when no module has that URL. |
| `discardModules` | Empties the module map. |

## Realms and the current runtime

```swift signature
let id: UInt32
var owner: JustRuntime
func newRealm() -> JustContext
static var current: JustRuntime?
func enter()
func leave()
func withEntered<T>(_ body: () throws -> T) rethrows -> T
```

`newRealm()` makes a context with its own global object and built-ins on the same heap. Values can be shared
between realms of one runtime. `enter` / `leave` / `withEntered` set `JustRuntime.current` for the calling thread,
for host code that has no runtime at hand; the engine does not set it for you.

```swift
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
```

## Console and the web-style global

```swift signature
enum JustGlobalScope: String, Sendable, Equatable
var consoleSink: JustConsoleSink?
typealias JustConsoleSink = (JustConsoleMessage) -> Void
struct JustConsoleMessage: Sendable
var level: JustConsoleLevel
var type: JustConsoleType
var text: String
var groupDepth: Int
var url: String
var line: Int
var column: Int
var stack: String?
enum JustConsoleLevel: String, Sendable { case log, info, warning, error, debug }
struct JustWebFeatures: OptionSet, Sendable, Hashable
enum JustWebProfile: String, Sendable, CaseIterable
```

Declared in `Sources/Just/DOM/Console.swift` and `Sources/Just/API/Profiles.swift`. `consoleSink` exists on
`JustRuntime` (all contexts) and `JustContext` (one realm). The sink is called on the runtime's thread.
`JustWebFeatures` has the families `core`, `fetch`, `storage`, `net`, `domLite`, `dom`, `idb`, `modules` and `all`;
`JustWebProfile.<step>.features` gives each family plus the ones before it.

## Inspection and bytes

```swift signature
func properties(of o: JustValue) -> [JustOwnProperty]
struct JustOwnProperty: Sendable, Equatable
var name: String
var attributes: JustPropertyAttributes
func descriptor(of o: JustValue, _ name: String) -> JustPropertyDescriptor?
struct JustPropertyDescriptor
var value: JustValue?
var getter: JustValue?
var setter: JustValue?
var attributes: JustPropertyAttributes
var isAccessor: Bool
func releaseDescriptor(_ d: JustPropertyDescriptor)
func ownProperties(_ o: JustValue) -> [(name: String, flags: UInt8)]
func getOwnDescriptor(_ o: JustValue, _ name: String) -> (value: JustValue?, getter: JustValue?, setter: JustValue?, flags: UInt8)?
func readOwnData(_ o: JustValue, _ name: String) -> JustValue?
func isError(_ v: JustValue) -> Bool
func isTypedArray(_ v: JustValue) -> Bool
func withBufferSourceBytes<R>(_ value: JustValue, _ body: (UnsafeRawBufferPointer, JustBufferSourceKind) -> R) -> R?
func withMutableBufferViewBytes<R>(_ value: JustValue, _ body: (UnsafeMutableRawBufferPointer, JustBufferSourceKind) -> R) -> R?
enum JustBufferSourceKind
```

None of these run script. `properties(of:)` lists own string-keyed properties in creation order, without array
elements. `descriptor(of:_:)` reads one own property: `value` for a data property, `getter` / `setter` for an
accessor. Values in a descriptor and from `readOwnData` are owned; `releaseDescriptor` releases a descriptor's.
`ownProperties` and `getOwnDescriptor` are the older forms of the same two calls, with the attributes as raw
bits (`flags`).

```swift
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
```

The buffer calls give direct access to the bytes of an ArrayBuffer, DataView or typed array, and return nil for a
detached or shared buffer or any other value. `withMutableBufferViewBytes` does not accept a bare ArrayBuffer.

```swift
let bytes = context.eval(source: "new Uint8Array([1, 2, 3, 4])", filename: "bytes.js")
// The pointer is valid only inside the closure, and the closure must not call back into JavaScript.
let copy = context.withBufferSourceBytes(bytes) { buffer, _ in Array(buffer) }
print(copy ?? [])                               // [1, 2, 3, 4]
_ = context.withMutableBufferViewBytes(bytes) { buffer, _ in buffer[0] = 9 }
let first = context.get(bytes, index: 0)
print(first.asInt32 ?? -1)                      // 9
context.release(first)
context.release(bytes)
```

## Bytecode files

Ahead-of-time compilation. Declared in `Sources/Just/Bytecode` and `Sources/Just/API/ScriptCodeCache.swift`.
Guide: [docs/JUST_BYTECODE.md](docs/JUST_BYTECODE.md); samples in
[GETTING_STARTED.md](GETTING_STARTED.md#precompiled-bytecode-files). Two rules apply to every call here: a file
loads only in the exact build of Just that wrote it, and a file is trusted input (load only files your own build
produced).

```swift signature
enum JustBytecode
static let fileExtension = "justbc"
static func compile(source: String, options: CompileOptions = CompileOptions()) throws(JustBytecodeError) -> Data
struct CompileOptions: Sendable
var filename = "<input>"
var strict = false
var module = false
var includeSource = true
var verify = true
init(filename: String, strict: Bool = false)
static func isBytecode(_ data: Data) -> Bool
static func validate(_ data: Data) throws(JustBytecodeError)
static func info(of data: Data) throws(JustBytecodeError) -> Info
struct Info: Sendable, Equatable
static func sourceHash(_ source: String) -> UInt64
enum JustBytecodeError: Error, CustomStringConvertible, Equatable

// JustRuntime
var scriptCodeCache: JustScriptCodeCache?
protocol JustScriptCodeCache: AnyObject
func bytecode(forScript source: String, filename: String) -> Data?
func scriptRanFromSource(_ source: String, filename: String, passes: JustPassSwitches)
func bytecodeRefused(_ error: JustBytecodeError, forScript source: String, filename: String)
func bytecode(forModule source: String, url: String) -> Data?
func moduleCompiledFromSource(_ source: String, url: String, passes: JustPassSwitches)
func bytecodeRefused(_ error: JustBytecodeError, forModule source: String, url: String)
```

| Symbol | Notes |
|---|---|
| `compile` | Any thread; needs no runtime. Compiles one classic script or, with `CompileOptions.module`, one ES module, with every function body. The command-line form is `just --compile` (scripts only). |
| `CompileOptions` | `filename` names the script in stack traces. `targetISA` ("1.0") fails the compile when the script needs a newer instruction set, for a file shared by apps on different Just releases. `module = true` compiles the text as an ES module; a module file always keeps its source. `includeSource = false` leaves the source text out. `verify` (default on) loads the result back and compares it with a direct compile. |
| `validate` | Checks that this build can load the file (container, instruction set, checksum). |
| `info(of:)` | Reads the header: `filename`, `isa` (the instruction set the file needs), `compilerVersion`, `isCompatible` and `incompatibility`, `strict`, `module`, `hasSource`, `sourceLength`, `sourceHash`, `functionCount`, `nameCount`, `byteCount`. |
| `sourceHash` | Compare with `Info.sourceHash` to skip recompiling an unchanged script. |
| `scriptCodeCache` | The host's store of compiled files. Module files are used only through it: for each module text the loader supplies, the runtime calls `bytecode(forModule:url:)` and builds the module from the file it returns. The module methods have default implementations that cache nothing. The `forScript` methods are asked for the classic `<script>` elements of a hosted page (part of the host surface below), never for `eval(source:)`. |
| `JustScriptCodeCache` | Called on the runtime's thread; keep the lookups cheap and compile elsewhere. Return only a file compiled by this build from exactly `source` (compare the full text or a cryptographic hash). `scriptRanFromSource` / `moduleCompiledFromSource` tell the host a text had no file; `bytecodeRefused` that a file was refused and the text was used. |
| `JustBytecodeError` | `.syntax`, `.unsupported`, `.badMagic`, `.truncated`, `.checksumMismatch`, `.formatVersion`, `.isaMismatch` (another instruction set), `.compilerRecalled`, `.unknownBuild` (a 0.2-era file of an unreleased build), `.malformed`, and two that indicate an engine bug (`.notRelocatable`, `.verificationFailed`). |

## JustSDK

A separate library product (`import JustSDK`, sources in `Sources/JustSDK`) that runs scripts written for a web
page on a headless page and reports what they do. Guide and samples: [GETTING_STARTED.md](GETTING_STARTED.md#justsdk).
All of these types are Sendable and may be used from any thread; the engine runs on a thread the page owns.

```swift signature
final class WebSDKHost
static let version = "0.4"
struct Configuration: Sendable
var appName: String
var appVersion: String
var userAgent: String?
var languages: [String]
var storageDirectory: URL?
var callbackQueue: DispatchQueue
var enforcesCORS: Bool
var memoryLimit: Int
var followsAppLifecycle: Bool
init(configuration: Configuration = Configuration())
var userAgent: String
var loaded: [WebSDK]
func load(_ scripts: [WebSDKScript], page: String, name: String? = nil, title: String? = nil, prepare: ((WebSDK) -> Void)? = nil) async throws -> WebSDK
func load(_ script: WebSDKScript, page: String, name: String? = nil, prepare: ((WebSDK) -> Void)? = nil) async throws -> WebSDK
func closeAll()
func setVisible(_ visible: Bool)
func setOnline(_ online: Bool)

struct WebSDKScript: Sendable
static func url(_ url: String, attributes: [String: String] = [:]) -> WebSDKScript
static func file(_ url: URL, attributes: [String: String] = [:]) -> WebSDKScript
static func text(_ source: String, attributes: [String: String] = [:]) -> WebSDKScript
static func precompiled(_ bytecode: URL, source: URL? = nil) -> WebSDKScript
var attributes: [String: String]
var isModule: Bool

final class WebSDK
let name: String
let pageURL: String
let userAgent: String
var onEvent: (@Sendable (WebSDKEvent) -> Void)?
var requestHandler: (@Sendable (WebSDKRequest) -> WebSDKRequestDecision)?
func events() -> AsyncStream<WebSDKEvent>
var loadErrors: [WebSDKScriptError]
func load(_ script: WebSDKScript) async throws
func evaluate(_ source: String) async throws -> WebSDKValue
func call(_ function: String, _ arguments: [WebSDKValue] = []) async throws -> WebSDKValue
func expose(_ path: String, function: @escaping @Sendable ([WebSDKValue]) -> WebSDKValue)
func addMessageHandler(_ name: String, handler: @escaping @Sendable (WebSDKValue) -> Void)
func addEventListener(_ type: String, on target: String = "window", handler: @escaping @Sendable (WebSDKValue) -> Void) -> WebSDKListener
func dispatchEvent(_ type: String, on target: String = "window", detail: WebSDKValue = .null)
func setVisible(_ visible: Bool)
func setOnline(_ online: Bool)
func cookies() async throws -> String
func close()

enum WebSDKEvent: Sendable
enum WebSDKRequestDecision: Sendable
struct WebSDKRequest: Sendable
struct WebSDKResponse: Sendable
enum WebSDKValue: Sendable, Equatable
enum WebSDKError: Error, CustomStringConvertible
```

| Symbol | Notes |
|---|---|
| `Configuration.userAgent` | nil gives the honest default `Mozilla/5.0 (<OS> <version>) Just/<version> <App>/<version>`. The page is not a browser and does not claim to be one; set this only to something true of your app. |
| `Configuration.callbackQueue` | Where `onEvent`, message handlers and event listeners are called. Main by default. |
| `Configuration.enforcesCORS` | Off by default: the scripts are ones the app chose to run. Requests still carry an honest `Origin`. |
| `Configuration.followsAppLifecycle` | Pages become `hidden` in the background and `visible` in the foreground. UIKit platforms only. |
| `load(_:page:...)` | Opens a headless page at `page` and runs the scripts in order as `<script>` elements. Returns after the page's `load` event. Throws when a script cannot be fetched or read; a script that throws while running is an `.error` event and an entry in `loadErrors`. `prepare` runs before the first script: set `onEvent` and `requestHandler` there. |
| `WebSDKScript.precompiled` | A `.justbc` file from your own build, run without parsing. `source` runs instead when this build cannot load the file; without it the load throws. Classic scripts only; no `document.currentScript`. |
| `requestHandler` | Called on a background thread for each request before it is sent, while the script waits. Decides whether it proceeds, is changed, is blocked, or is answered locally. |
| `evaluate`, `call` | Results are JSON-shaped; a promise is awaited. A thrown script error is `WebSDKError.script`. |
| `addMessageHandler` | Receives `JustBridge.postMessage(name, body)`, and also provides `webkit.messageHandlers.<name>.postMessage`. |
| `close` | Fires `pagehide`, waits briefly for final beacons, and ends the page's thread. |

Limits: no layout, rendering, canvas output or media; `iframe` contents do not load; service workers and
IndexedDB are not connected. The command-line tool `just-sdk` (`Sources/just-sdk`) is described in the
[README](README.md#the-just-sdk-tool).

## Tools

```swift signature
static func parse(source: String, name: String = "<input>", module: Bool = false) throws -> Program
static func format(_ source: String, options: JustUnminifyOptions = JustUnminifyOptions()) -> JustUnminified
```

`JustParser.parse` (`Sources/Just/API/JustParser.swift`) checks syntax without running anything and throws
`JustParser.Failure` with `message`, `line` and `column`. `JustUnminifier.format`
(`Sources/Just/Tooling/Unminifier.swift`) pretty-prints a script and maps positions between the original and the
formatted text.

## Public today but not meant as stable API

These symbols are `public` in the sources, but they exist for the command-line tool, the tests or one particular
host application. Do not build on them. Each line gives a recommended action for the maintainers; nothing has been
changed in the code.

Engine internals and debug switches:

| Symbol | Why it is not stable | Recommended action |
|---|---|---|
| `JustEngine.baseOptions`, `JustEngine.consoleSink` | Unsynchronised global variables (`nonisolated(unsafe) static var`) that configure `JustEngine.run`. | Make internal; pass options to `run` as parameters. |
| `JustEngine.run(source:filename:)`, `run(source:filename:shell:loop:)`, `run(bytecode:filename:shell:loop:)` | Return an untyped tuple `(result: String?, error: String?, stats: String)`; `shell` installs test-only globals; errors are also written to stderr. | Make internal (or SPI for the CLI); embedders use `JustRuntime` and `JustContext`. |
| `JustEngine.dump(source:)` | Prints the compiler's internal instruction listing. | Make internal (CLI only). |
| `JustOptions.passes`, `JustPassSwitches`, `JustBytecode.CompileOptions.passes`, `JustBytecode.Info.passes` | Switch optimiser passes off; meant for A/B runs and tests. | Make internal, or document as "testing only" and exclude from compatibility promises. |
| `JustOptions.poisonFreed` | Debug-build memory poisoning. | Make internal; keep the `JUST_POISON` environment switch for the CLI. |
| `JustOptions.applyingEnvironment(_:)` | Documented in the source as for the CLI and tests only. | Make internal or SPI. |
| `JustDiagnostics.heapReport(source:filename:json:options:)` | Runs a script on a private heap and returns an unstructured report. | Make internal (CLI only), or return a typed report. |
| `JustClass` (`UInt16` enum), `JustContext.classOf(_:)` | Exposes the engine's internal class ids; the list is append-only by an internal rule, not a public contract. | Make internal; add public predicates (`isDate`, `isPromise`, `isFunction`, ...) as needed. |
| `ownProperties` / `getOwnDescriptor` returning `flags: UInt8` | Raw attribute bits instead of `JustPropertyAttributes`. Kept for the existing host; `properties(of:)` / `descriptor(of:_:)` are the typed forms. | Deprecate, then remove before 1.0. |
| `JustParser.nodeCount(_:)`, `JustParser.Program` | `nodeCount` returns the number of top-level statements (used by `just --parse`); `Program` has no public members. | Make `nodeCount` internal or rename it `topLevelStatementCount`; document `Program` as opaque. |
| `JustBytecode.formatVersion` | The container layout version; diagnostic. | Keep; `Info.isCompatible` is the supported check. |
| `JustContext.resetGlobalLexicals()` | A helper for test runners that reuse a context. | Make internal or SPI. |
| `JustRuntime.callDepth`, `JustContext.callDepth` | Counts host-to-script entries, not JavaScript frames; the name suggests otherwise. | Make internal, or rename `hostEntryDepth`. |
| `JustWebFeatures.names` | A table of tuples used to parse an environment variable. | Make internal. |
| `justConsoleStdoutSink` | A lower-case global constant, used by the CLI. | Rename to a static member (for example `JustConsoleMessage.stdoutSink`) or make internal. |
| `JustTaskPort`, `JustSystemClock`, `JustRuntimePool` marked `@unchecked Sendable` | Thread safety is by convention, not checked by the compiler. | Document the guarantee of each type. |

Duplicates and naming:

| Symbol | Issue | Recommended action |
|---|---|---|
| `JustRuntime.runCycleCollector()` | Same as `collectGarbage()` without the result. | Remove one. |
| `onError` / `onUncaughtError`, `onPromiseRejection` / `onUnhandledRejection` | Two hooks for each event; the newer one receives a context. | Deprecate the forms without a context. |
| `set` / `setChecked` | `set` cannot report a failure. | Deprecate `set`, or give it the `Bool` result (`@discardableResult`) at the next source-breaking release. |
| `drainMicrotasks`, `hasPendingJobs`, `isIdle`, `callDepth` on both runtime and context | The context versions forward to the runtime. | Keep the runtime versions; deprecate the others. |
| `JustRuntime.drainTasks()` | Runs posted host tasks only; overlaps with `tick()` and `runLoop()`. | Document, or make internal. |
| `JustContext.errorText(_:)` | Identical to `string(of:)`. | Document as an alias or remove. |
| `string(of:)` / `toString(_:)` | `string(of:)` is a display text that never runs script; the name suggests ToString. | Rename `string(of:)` (for example `displayText(of:)`) before 1.0. |
| `JustValue: Equatable` | Raw-bits equality; surprising for strings. | Document, or replace with an explicit `isSameValue`-style method on the context. |
| `justFetchModuleScript(...)`, `justRunModuleScript(...)`, `justMediaCanPlayType(_:)` | Public free functions with a lower-case prefix. | Move to methods on `JustContext` or make internal. |
| Modifier order (`nonisolated public` and `public nonisolated`) | Mixed across files. | Pick one. |

Host surface for a web-page embedder (undocumented, shaped by one application):

| Symbols | Recommended action |
|---|---|
| Protocols and types in `Sources/Just/DOM`, `Net` and `Page`: `JustHostNode`, `JustHostWindow`, `JustFetchHost`, `JustURLSessionFetchHost`, `JustWebSocketHost`, `JustEventSourceHost`, `JustCookieJar`, `JustWebStorageStore`, `JustIndexedDBBackend`, `JustCanvasHost`, `JustMediaHost`, `JustWorkerHost` and about 60 supporting types | Move to a separate product or mark `package` / SPI until they are documented and reviewed. |
| `JustLiveTree`, `JustLiveHostNode`, `JustLiveDocumentWriter` and their supporting types (`JustLiveID`, `JustLiveMutation`, ...) | A DOM tree a renderer reads in place while scripts change it, and an HTML parser that fills it as text arrives. Made for one renderer; the declarations change with it. Pin a commit if you use them. |
| Process-wide settings: `JustNetworkHosts.webSocket`, `JustNetworkHosts.eventSource`, `JustFetchSettings.defaultHost` (unsynchronised static variables) and the shared `JustWebStorageHost.default` | Replace with per-runtime options. |
| `JustContext.blobURLHost`, `installModuleLoader(host:onWarning:)`, `registerImportMap(_:baseURL:)`, `resolveModuleSpecifier(_:referrer:)`, `JustModuleFetchHost`, `JustModuleScript` | The HTML module loader; separate from `setModuleLoader`. Document how the two relate, or move with the host surface. |
| `JustRuntime.prewarmRealms(_:)`, `prewarmedRealmCount`, `JustRuntimePool`, `JustOptions.prewarm`, `allowsSyncXHR`, `storageQuota` | Start-up tuning for a browser host. Document or move with the host surface. |
| `JustContext.markUserGlobalBaseline()`, `snapshotUserGlobals()`, `restoreUserGlobals(from:)`, `clearUserGlobals()`, `JustSnapshotResult` | Snapshot of global data for one host's page cache; `skipped` is an array of tuples. Document or move with the host surface. |
| `JustScriptSources`, `JustStackLocation`, most members of `JustUnminified` | Debugging tools for a host's developer UI. Keep `JustUnminifier.format`; review the rest. |
| The default user agent | The web-style surface reports a desktop Safari user agent unless `JustOptions.userAgent` is set. Decide on a neutral default before release. |
