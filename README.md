# Just

Just: a JavaScript interpreter in pure Swift with Rust-style ownership. Faster than V8's and JavaScriptCore's
interpreters, in less than half the memory.

## Why Just

- **Web SDKs and page scripts, native, with zero WebViews.** iOS, macOS and Apple Watch run them with no WebKit
  and no JavaScriptCore in the app; Android runs them from Kotlin (experimental), from the same compiled file.
- **Fast to start, small to keep.** Scripts precompiled at build time load 5 to 12 times faster than from source,
  and the engine peaks at 33 MB on 38 real-world workloads, where V8 without its JIT needs 72 MB.
- **Replace third-party native SDKs with their web tags.** Each runs in its own isolated page, and the app (Swift
  or Kotlin) sees and decides every network request before it leaves the device.
- **Standard JavaScript, no C++ bridge.** The engine is pure Swift with Foundation only; Kotlin reaches it through a
  thin C and JNI layer in the same package.
- **Show pages too.** [HydraDOM](https://github.com/jbachand/HydraDOM) draws web pages natively on iOS, with their scripts running on Just.

Using a coding agent? [AGENTS.md](AGENTS.md) tells it why and how to integrate Just, what does not work yet, and
how to port one real thing from your own app as a first test ([docs/FIRST_PORT.md](docs/FIRST_PORT.md)).

Just is a JavaScript interpreter written in Swift. It parses, compiles and runs JavaScript inside an app, with no
JavaScriptCore and no JIT. Values are reference counted and freed when their last owner lets go; a cycle collector
handles reference cycles. The only dependency is Foundation.

- Library products: `Just` (`import Just`), the engine, and `JustSDK` (`import JustSDK`), which runs web SDKs
  and other page scripts headless inside a native app
- Command-line tools: `just` and `just-sdk`
- To draw web pages on iOS: [HydraDOM](https://github.com/jbachand/HydraDOM), a separate package built on Just
- Guides: [Getting started](GETTING_STARTED.md), [API reference](API.md), [JustSDK](SDK.md),
  [bytecode files](docs/JUST_BYTECODE.md), [Android and Kotlin](ANDROID.md)
- For coding agents: [AGENTS.md](AGENTS.md), [first port](docs/FIRST_PORT.md)
- [Contributing](CONTRIBUTING.md), [Security](SECURITY.md), [Changelog](CHANGELOG.md)

## How Just, JustSDK and HydraDOM fit together

Just is the engine. JustSDK and HydraDOM are both built on it, and each layer can be used without the others above it.

| You want to | Use | It runs on |
|---|---|---|
| **Show** a web page or HTML to the user | [HydraDOM](https://github.com/jbachand/HydraDOM), its own repository | iOS 26.2 and later |
| **Run** a script written for a web page, with nothing on screen (an analytics tag, an error reporter, your site's own logic) | [`JustSDK`](SDK.md), in this repository | iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2 and later; Android from Kotlin (experimental) |
| **Evaluate** plain JavaScript under your app's control (rules, plugins, shared logic) | `Just`, in this repository | The same as JustSDK |

HydraDOM brings Just with it. An app that also uses `Just` or `JustSDK` directly adds this package too, with
"Branch: main". HydraDOM asks for Just that way, and SwiftPM refuses a second, different rule such as a revision.

## Status

Version 0.4.0, not tagged yet. The API can still change between commits.

What it is:

- An interpreter. There is no JIT, so it runs where writable executable memory is not allowed.
- Apple platforms: iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2.
- Android (experimental): arm64, Android 9 (API 28) and later, with a Kotlin API for the runtime, bytecode files and
  JustSDK. The same `.justbc` file runs on iOS and Android. See [ANDROID.md](ANDROID.md).
- Linux is not supported (not built or tested).
- Developed and tested with the Swift 6.4 toolchain. The lowest compiler that works has not been established; the
  sources use typed `throws`, so it is at least Swift 6.0.

What works:

- ECMAScript scripts and modules: classes, generators, async functions, destructuring, Proxy, typed arrays,
  BigInt, RegExp, Promise, WeakRef, Intl (built on Foundation's formatters), and WebAssembly (core features).
- An embedding API: evaluate scripts, pass values in and out, call JavaScript from Swift and Swift from JavaScript,
  promise jobs, timers and an event loop, a module loader, an interrupt hook and a memory limit.
- Ahead-of-time compilation: `just --compile` and `JustBytecode.compile` write bytecode files (`.justbc`) for
  classic scripts and ES modules that load without parsing. See
  [Ahead-of-time compilation](#ahead-of-time-compilation).
- JustSDK: a headless page for scripts written for the web, with everything the script does reported to the app
  as native events. See [JustSDK](#justsdk-web-sdks-in-a-native-app).
- An optional web-style global (`console`, `URL`, `TextEncoder`, `fetch`, timers and more), off by default.

What does not work or is missing:

- Temporal, `Intl.DurationFormat`, `using` declarations, decorators, proper tail calls, `import source` and
  `import defer`.
- WebAssembly shared memory, memory64, multi-memory, SIMD and exception tags.
- Intl results depend on the operating system, because they come from Foundation.
- Conformance: the checked-in test262 baseline, dated 2026-12-10, passes 42,432 of 53,117 tests run (79.9%);
  Temporal alone is 6,689 of the failures. The engine has changed since that date and the figure has not been
  measured again. To measure it, with a test262 checkout:
  `T262_DIR=/path/to/test262 bench/just/test262/run_just.sh full`, then
  `bench/just/test262/diff.sh baseline full` to compare with the baseline.
- The public API is wider than what is documented. Types for hosting a web page (DOM, network and storage hosts)
  are public because an app uses them; they are not documented here and should be treated as unstable. See the
  last section of the [API reference](API.md).
- Values returned by the API must be released by hand, or handed to a scope (`context.withScope`) that releases them. Read
  [the ownership rules](GETTING_STARTED.md#ownership) before writing any code.

## Speed and memory vs JavaScriptCore, V8 and QuickJS

Measured 2026-12-21 with a release build (`swift build -c release`) over the 38 real-world workloads in
[`bench/realworld.js`](bench/realworld.js) (JSON, regex, templates, classes, Promises, Proxies, typed arrays,
sorting…). Every engine returned the same answer on every workload.

### Speed (38 real-world workloads)

| Engine | Mode | Just time ÷ engine time | In words | Workloads Just wins |
|---|---|---:|---|---:|
| **QuickJS** 2026-06-04 | interpreter | **0.465x** | Just is **2.15x faster** | 37 / 38 |
| **JavaScriptCore** (macOS system) | JIT off (`JSC_useJIT=0`) | **0.670x** | Just is **1.49x faster** | 32 / 38 |
| **V8** (Node 22) | `--jitless` | **0.863x** | Just is **1.16x faster** | 21 / 38 |
| **V8** (Node 22) | JIT on | 3.80x | V8 is 3.8x faster | 4 / 38 |
| **JavaScriptCore** (macOS system) | JIT on | 5.71x | JSC is 5.7x faster | 3 / 38 |

Just is an interpreter, so the like-for-like rows are the top three. iOS does not allow third-party JITs, so the
JIT rows are what Apple's own engine gets and an app's engine cannot.

### Peak memory (same 38 workloads, one run)

| Engine | Mode | Peak memory footprint | Max RSS | vs Just |
|---|---|---:|---:|---:|
| **Just** | interpreter | **33.4 MB** | 45.0 MB | 1.0x |
| **QuickJS** | interpreter | 45.4 MB | 46.3 MB | 1.4x |
| **V8** (Node 22) | `--jitless` | 72.4 MB | 87.6 MB | 2.2x |
| **V8** (Node 22) | JIT on | 82.1 MB | 100.4 MB | 2.5x |
| **JavaScriptCore** | JIT off | 319.4 MB | 477.8 MB | 9.6x |
| **JavaScriptCore** | JIT on | 647.6 MB | 652.8 MB | 19.4x |

Just frees objects the moment their last owner lets go (refcounting plus a cycle collector), so its peak tracks the
live data. Caveat: the `jsc` command-line shell rarely runs its garbage collector on a short script, so the
JavaScriptCore rows overstate what JSC needs inside an app; V8 and QuickJS do collect during the run.

### Machine and method

- Apple M1 Max (10 cores), macOS 26.7.1, Swift 6.4. JavaScriptCore is the system framework's `jsc` shell (build
  21624.5.1.11.3); V8 is Node v22.22.1 (V8 12.4.254.21); QuickJS is Homebrew `qjs` 2026-06-04.
- **Speed:** [`bench/just/perf/readme/speed.py`](bench/just/perf/readme/speed.py). Each workload is warmed, then
  repeated for at least 250 ms; five rounds with the engine order rotated; best time per workload; geometric mean
  of Just time ÷ engine time. Below 1 means Just is faster.
- **Memory:** [`bench/just/perf/readme/memory.py`](bench/just/perf/readme/memory.py). One plain pass of
  `bench/realworld.js` per engine under `/usr/bin/time -l`; median of five runs. "Peak memory footprint" is macOS's
  physical footprint (what iOS's memory limit counts).
- Raw numbers: [`bench/just/perf/readme/results-2026-12-21.json`](bench/just/perf/readme/results-2026-12-21.json).
  Another app was using one core throughout; the rotated rounds spread that across engines.

## Install

Swift Package Manager. Versions are not tagged yet, so depend on a branch or a revision:

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/jbachand/Just", branch: "main"),
],
targets: [
    .target(name: "MyApp", dependencies: [.product(name: "Just", package: "Just")]),
]
```

Add `.product(name: "JustSDK", package: "Just")` to use JustSDK; it depends on `Just` and Foundation only.

Two things to know:

- The `Just` target is built with `-enforce-exclusivity=unchecked` in release builds, passed as an unsafe flag.
  SwiftPM accepts unsafe flags from a dependency pinned to a branch or revision, or from a local path, but refuses
  them from a dependency pinned to a version. This has to be settled before the first tagged release.
- In Xcode, add the package by URL and choose "Branch" or "Commit" as the dependency rule.

## Quickstart

```swift
import Just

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
```

Three rules cover most mistakes:

1. Every value a method returns is yours to release with `context.release(_:)`. Arguments you pass stay yours,
   except to `set`, `define` and `makeArray(_:)`, which take over the value.
2. A runtime and everything made from it belong to the thread that created the runtime.
3. An evaluation that threw returns `.exception` (test with `value.isException`); the error itself comes from
   `takeException()`.

The [getting started guide](GETTING_STARTED.md) covers these with runnable samples.

## Ahead-of-time compilation

A script can be compiled when the app is built and shipped as a bytecode file (`.justbc`). Loading the file does
no parsing and no compiling; on eleven common library builds the whole load was 5 to 12 times faster than from
source ([docs/JUST_BYTECODE.md](docs/JUST_BYTECODE.md) has the table and the file format).

```sh
just --compile sdk.js               # writes sdk.justbc next to it
just --bc-info sdk.justbc           # header; exit status 1 if this build cannot load the file
just sdk.justbc                     # run it
```

In Swift, `JustBytecode.compile(source:options:)` makes the file and `JustContext.eval(bytecode:)` runs it; the
[getting started guide](GETTING_STARTED.md#precompiled-bytecode-files) has a sample of each. Rules:

- **A file is tied to an instruction set version, not a build.** It runs on every Just release with the same
  instruction set major and at least its minor (`JustBytecode.isa`). Adding instructions does not break old files;
  changing one starts a new major. A file this build cannot run runs from the source stored in it; with the source
  stripped it is refused before anything runs (`JustBytecodeError.isaMismatch`). To share one file between apps on
  different releases, compile with `just --compile --target-isa <oldest>`.
- **Trusted input only.** The interpreter does not verify instructions. A bytecode file is as trusted as native
  code: load only files your own build produced, never one that was downloaded or supplied by a user or a page.
- A file holds one classic script or one ES module. `just --compile` writes scripts; a module file is made with
  `CompileOptions.module` and is used through the runtime's code cache, not through `eval(bytecode:)`.
- A file is about three times the size of minified source. `--strip-source` makes it smaller, at the cost of
  `Function.prototype.toString`, source excerpts in error messages, and line numbers.

## JustSDK: web SDKs in a native app

JustSDK runs a JavaScript file written for a web page (an analytics tag, an error reporter, your own site's
logic) inside a native app, with no web view. Each `load` opens a headless page: `window`, `document`, `location`,
`navigator`, timers, `fetch`, `XMLHttpRequest`, `sendBeacon`, `WebSocket`, storage and cookies, with the normal
load sequence. There is no layout and nothing is drawn. Everything the script does (requests, console output,
errors, storage and cookie writes, messages, inserted elements, attempts to navigate) reaches the app as a
`WebSDKEvent`, and `requestHandler` decides about every request before it leaves the device.

```swift
import JustSDK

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
print(agent.stringValue == host.userAgent, host.userAgent.hasSuffix("Just/0.1 MyApp/3.1"))   // true true
```

This sample is `testSDKQuickstart` in `Tests/JustSDKTests/DocSamplesSDKTests.swift`. More in [SDK.md](SDK.md),
the [getting started guide](GETTING_STARTED.md#justsdk) and the [API reference](API.md#justsdk).

**User agent rule.** A JustSDK page says what it is. The default user agent is
`Mozilla/5.0 (<OS> <version>) Just/<version> <App>/<version>`, `navigator.vendor` is empty, and the page never
presents itself as a browser. Set `Configuration.userAgent` only to something that is true of your app. A script
that refuses to run outside a known browser will not run here, and JustSDK does not work around that.

Limits:

- No layout, rendering, canvas output or media. Element sizes are zero, so scripts that measure the screen
  (heat maps, session replay) get zeros.
- `iframe` contents do not load; the insertion is reported as an event.
- Service workers and IndexedDB are not connected.
- Selector queries copy the headless document on each call, which suits the small documents such scripts build.
- A precompiled script (`WebSDKScript.precompiled`) is a classic script and runs as plain global code, without
  `document.currentScript`.
- The JustSDK API is new and can change between commits, like the rest of the package.

### The `just-sdk` tool

`swift build -c release --product just-sdk` builds `.build/release/just-sdk`. It runs scripts on a headless page
and prints every event, which is the quickest way to see what a script does before shipping it:

```sh
just-sdk --page https://app.example.com/ --script sdk.js --inline 'sdk.init("key")' \
         --eval 'sdk.track("checkout")' --offline --hide --wait 5
```

| Option | Meaning |
|---|---|
| `--page URL` | The page the scripts believe they run on (required). |
| `--script X` | A script URL or a local file, run in order as `<script>` elements. Repeatable. |
| `--inline JS` | An inline `<script>`, in order with `--script`. Repeatable. |
| `--eval JS` | Evaluated after the page's `load` event; the result is printed. Repeatable. |
| `--offline` | Fetch the scripts, but answer every other request locally (204, or a 1x1 GIF for an image), so what the script would send is printed and nothing is sent. |
| `--respond S=BODY` | Answer requests whose URL contains `S` with `BODY` (status 200, JSON). |
| `--hide` | After the wait, make the page hidden (scripts flush on `visibilitychange`) and wait one more second. |
| `--wait SECONDS` | How long to let the page run after loading (default 2). |
| `--json` | One JSON object per event instead of text. |

Without `--offline` the scripts' requests are really sent, with the honest user agent above.

## Command line

`swift build -c release` builds `.build/release/just`.

```sh
just script.js                      # run a script, then the event loop until no timer or task is left
just -e 'print(1 + 2)'              # run a snippet
just --result script.js             # also print the script's completion value
just --no-loop script.js            # do not run the event loop after the script
just --parse [--module] script.js   # parse only; a syntax error prints name:line:column and exits 1
just --compile script.js [-o out.justbc] [--name <url>] [--strict] [--strip-source] [--no-verify]
just --bc-info script.justbc        # print a bytecode file's header
just script.justbc                  # run a bytecode file
just --unminify script.js [--out path]   # pretty-print a minified script
just --heap-report [--json] script.js    # run, then print a census of the heap
just --dump script.js               # print the compiled code of every function (for engine work)
just --stats script.js              # print counts from the compiler passes (for engine work)
```

The shell's global has `print`, `console`, the timer functions, `fetch`, `localStorage` and the rest of the
window-style surface. Exit status is 0 on success, 1 when the script or a callback threw, 2 for a usage error.
`JUST_*` environment variables (for example `JUST_MEMORY_LIMIT`, `JUST_GLOBAL_SCOPE=none`) change the options of
the command-line tool only; the library never reads the environment.

Note that `just` is also the name of a widely used command runner. If both are installed, call this one by path.

## Tests

```sh
swift build --build-tests
swift test --skip-build --filter '^JustTests\.'
swift test --skip-build --filter JustSDKTests
```

Many tests compare against the system `jsc` shell or need a test262 checkout; they skip when those are missing.
The JustSDK tests are offline: every request is answered by the test. The code samples in this file,
GETTING_STARTED.md and API.md are compiled and run by `Tests/JustTests/DocSamplesTests.swift` or, for JustSDK,
`Tests/JustSDKTests/DocSamplesSDKTests.swift`.

## Licence and lineage

MIT; see `LICENSE`. Just grew out of JeffJS, a Swift port of QuickJS, and parts of the regular expression engine,
the number utilities and other internals derive from QuickJS by way of that port. The QuickJS licence notice is
kept in `LICENSE`. Unicode tables are generated from the Unicode Character Database.
