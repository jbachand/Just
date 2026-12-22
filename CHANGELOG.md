# Changelog

Notable changes to Just. Versions will follow semantic versioning once the first one is tagged.

## Unreleased / 0.1.0

First public version. No tag yet; the API can still change.

### Engine

- A JavaScript interpreter in Swift, with Foundation as its only dependency. No JIT.
- Its own lexer, parser and compiler. Code is compiled to a register-form instruction set with inline caches.
- Memory management by reference counting with a cycle collector. Objects are freed when their last owner lets go.
  Compiler passes remove reference-count work where a value is provably kept alive, and replace objects that do
  not escape a function with plain locals.
- Language: scripts and ES modules (static and dynamic import, `import.meta`, top-level await), classes with
  private members, generators, async functions and async generators, destructuring, Proxy and Reflect, Symbol,
  BigInt, typed arrays, ArrayBuffer, SharedArrayBuffer and Atomics, Map, Set, WeakMap, WeakSet, WeakRef and
  FinalizationRegistry, Promise, RegExp, Date, JSON, and Intl built on Foundation.
- WebAssembly: core features. Not supported: shared memory, memory64, multi-memory, SIMD, exception tags.
- Not supported: Temporal, `Intl.DurationFormat`, `using` declarations, decorators, proper tail calls,
  `import source`, `import defer`.
- test262: the checked-in baseline of 2026-12-10 passes 42,432 of 53,117 tests run (79.9%); not measured again
  since that date.

### Embedding API

- `JustRuntime` and `JustContext`: evaluate scripts and modules, create and read values, get and set properties,
  call functions and constructors, and register Swift closures as JavaScript functions.
- Manual ownership of values: results are owned, arguments are borrowed, `set` and `define` consume.
- Scoped ownership on top of the manual calls: `withScope` and `withValue` release for you.
- Promise jobs under the embedder's control (`drainMicrotasks`), promise inspection, promises made and settled
  from Swift (`makePromise`), a bounded wait (`settle`), and hooks for uncaught errors and unhandled rejections.
- `JustVersion`, type tests and constants on `JustValue`, `toString` with JavaScript's semantics, `setChecked`,
  and property descriptors with typed attributes.
- An event loop with timers (`installTimers`, `tick`, `runLoop`), replaceable clocks, and a thread-safe port for
  posting work to the runtime's thread.
- Limits: memory limit, call-depth limit, regular-expression step limit, and an interrupt hook.
- A synchronous module loader hook.
- Separate realms on one heap (`newRealm`).
- An optional web-style global (`JustOptions.globalScope`): `console`, `URL`, `TextEncoder`, `fetch`, events,
  storage and more, installed lazily, with a console sink for the embedder. The host types behind the network,
  storage and DOM parts are public but not documented and not stable.

### Bytecode files

- Ahead-of-time compilation: `JustBytecode.compile` and `just --compile` write a `.justbc` file for a classic
  script; `JustContext.eval(bytecode:)` runs it without parsing. Every compiled file is verified against a direct
  compile.
- ES modules can be stored too (`CompileOptions.module`). A module file is used through the runtime's code cache
  (`JustRuntime.scriptCodeCache`, protocol `JustScriptCodeCache`), which the module loader asks for a file
  compiled from the text it was given; `eval(bytecode:)` refuses a module file.
- A file loads only in the exact build of Just that wrote it, and is trusted input: load only files your own
  build produced.

### JustSDK

- A new library product, `JustSDK`: run a script written for a web page (an analytics tag, an error reporter)
  headless inside a native app. Each page has its own thread, heap, cookies and storage.
- What the script does reaches the app as native events: requests and responses, console output, errors, storage
  and cookie changes, messages, inserted elements, attempted navigations and dialogs. `requestHandler` lets,
  changes, blocks or answers each request before it is sent.
- `evaluate`, `call`, `expose`, message handlers and DOM event listeners connect the app and the script.
- Precompiled scripts (`WebSDKScript.precompiled`) with a source fallback.
- Honest identity: the user agent names Just, the operating system and the app, and never a browser.
- Not included: layout, rendering, canvas output, media, `iframe` contents, service workers, IndexedDB.
- New engine helpers used by JustSDK: `JustHostHTML` (HTML parsed into host nodes) and `JustHostSelectors`
  (selector queries over host nodes). Both belong to the undocumented host surface.

### Web-style surface

- `ReadableStream` bodies for `Response` and `Request`; `document.domain`, `document.referrer` and `reportError`.

### Command-line tool

- `just`: run scripts and bytecode files with an event loop, check syntax, compile to bytecode, pretty-print
  minified scripts, and print a heap report.
- `just-sdk`: run scripts on a JustSDK headless page and print every event, optionally with all requests answered
  locally (`--offline`).

### Platforms

- iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2. Linux is not supported.

### Known limitations

- No automatic release of values and no wrapper type for them.
- No public way to create or settle a promise from Swift, to make a native constructor, or to attach Swift data
  to a JavaScript object.
- The package cannot yet be used as a dependency pinned to a version, because the library target is built with an
  unsafe compiler flag in release builds.
- See the "Limitations" section of [GETTING_STARTED.md](GETTING_STARTED.md#limitations) and the last section of
  [API.md](API.md).
