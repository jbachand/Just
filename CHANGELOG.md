# Changelog

Notable changes to Just. Versions will follow semantic versioning once the first one is tagged.

## 0.4.0

No tag yet; the API can still change. The instruction set is unchanged (1.0): `.justbc` files written by 0.2.0 and
0.3.0 keep loading. No declaration of 0.3.0 was removed.

### A DOM tree a renderer can read in place

- `JustLiveTree`: a document kept in Just's own node storage and shared between the thread that runs scripts and the
  threads that draw. One lock guards it; `withReadBatch` holds the lock for a run of reads, and version counters tell
  a reader whether anything changed. `JustLiveHostNode` puts such a tree behind a page's `document`.
- `JustLiveDocumentWriter`: the HTML parser fed in pieces. It gives the same tree as parsing the whole text, for any
  split of the input, stops at scripts, and supports `document.write`.
- Both are for hosts that render, and not a stable API yet (see "Public today but not meant as stable API" in API.md).
- `JustHostHTML.parseDocument` can attach declarative shadow roots (`declarativeShadowRoots`).
- `JustContext.formSelectedOptions` gives a host the chosen options of a `<select>`.
- `JustContext.recordPaintTiming` adds a `PerformancePaintTiming` entry for a paint the host made, and
  `JustContext.incumbentContext` tells a host callback which frame's script called it.
- `JustContext.customElementDefinedHook` reports each `customElements.define`; custom elements the parser made are
  upgraded.

### For coding agents

- `AGENTS.md`, `CLAUDE.md`, `docs/FIRST_PORT.md` and a Claude Code skill: how to choose between Just, JustSDK and
  [HydraDOM](https://github.com/jbachand/HydraDOM), what does not work yet, and a first port from your own app.
- The README has the same overview of the three, and links to HydraDOM.

### New for scripts in a page

- Frames of another origin run in their own realm and exchange messages; `window.length` and `window[i]` answer the
  child frames; a sandboxed frame can have an opaque origin.
- `crypto.subtle`: AES-GCM, AES-CBC, AES-CTR, HMAC, PBKDF2 and HKDF with `CryptoKey`. Public-key algorithms are not there.
  Apple platforms only: on Android these methods reject, as before.
- `FileReader`, `XMLSerializer`, `CompressionStream`, `DecompressionStream`, `navigator.permissions`,
  `Element.checkVisibility`, `document.styleSheets` and the CSS rule classes, text tracks and cues. The two
  compression classes are on Apple platforms only.
- Canvas 2D: `Path2D`, patterns, `isPointInPath`, `isPointInStroke` and the `ImageData` constructor. Scripts can
  load a `FontFace`.
- The missing HTML and SVG element interfaces, `HTMLDocument`, more event classes, elements reachable by `id` or
  `name` on `window`, and `lookupPrefix`, `lookupNamespaceURI` and `isDefaultNamespace`.

### Fixes

- A string concatenation whose operand ran script (`toString`, `valueOf`) could overwrite the caller's local
  variables when that script called back into the engine.
- Regular expressions that compile to more than 64 KB run instead of failing.
- A leading U+FEFF in a string parsed as HTML stays in the text; only a byte stream has a byte order mark.
- `postMessage` reaches a window of another origin.
- `:checked`, `:placeholder-shown` and `:indeterminate` in script selectors follow the state of the control, not its
  attributes, on a `JustLiveTree` document.

### Faster

- `childNodes`, `children` and `getElementsBy…` collections are kept until the tree's child lists change, and the
  document's `<base>` is found with one query.

## 0.3.0

No tag yet; the API can still change.

### Bytecode files are tied to an instruction set version, not an engine build

- A `.justbc` file now records the version of Just's instruction set it needs (`major.minor`) and the release that
  wrote it, instead of a hash of the engine's source (container format 3). Any build with the same major and the
  same or a newer minor runs it, so engine fixes, speedups and new instructions no longer break existing files.
  Files written by 0.2.0 keep loading (read as instruction set 1.0); files of 0.1.0 do not.
- A file a build cannot run (another instruction set, or a compiler release recalled for writing wrong code) runs
  from the source stored in it. `JustRuntime.bytecodeSourceFallbacks` and `lastBytecodeFallback` report it. Only a
  file with its source stripped throws.
- New: `JustBytecode.isa`, `Info.isa`, `Info.compilerVersion`, `Info.incompatibility`, `CompileOptions.targetISA`
  and `just --compile --target-isa`. `JustBytecodeError.engineMismatch` is replaced by `.isaMismatch`,
  `.compilerRecalled` and `.unknownBuild`. Removed: `JustBytecode.engineIdentity` and `Info.engineIdentity`
  (Kotlin: `JustBytecode.isa` replaces `engineIdentity`; C: `just_bytecode_isa` replaces
  `just_bytecode_engine_identity`).

### Android: a smaller library, every language

- `libJustAndroid.so` is 38 MB instead of 66.6 MB (14.7 MB instead of 26.2 MB compressed). Foundation on Android
  links ICU with the data of every locale; the library now links a trimmed table instead (English, plus what is not
  per-locale: Unicode properties, normalization, time zone rules, plural and numbering rules, break rules). Build
  with `JUST_ICU_LOCALES=fr,de` to add languages, or `JUST_ICU_LOCALES=all` for the full table.
- Other languages come from the phone: at load the library maps the ICU data file Android already ships for its
  own `android.icu`, so `Intl` and `toLocaleString` format and sort every locale the phone has, with the phone's
  locale and time zone data. Nothing extra ships. A missing, unreadable or unrecognized file falls back to
  English; Android 9 has no such file and is English only. `JUST_ICU_SYSTEM=0` turns it off.

### Fixes (Kotlin and the C ABI)

- Minified apps: R8 renamed the methods the native library calls by name (`JustFunction.call`,
  `JustConsole.message`, `JsonCallback.invoke`), the `native` methods and the exception classes, so the first call
  into Just failed with `UnsatisfiedLinkError`. Add `android/consumer-rules.pro` to the app's ProGuard files. The
  library now looks these up once, when it loads.
- Strings: text crossed JNI as "modified UTF-8" without a length, so it stopped at the first U+0000 and characters
  outside the Basic Multilingual Plane (emoji) were encoded wrongly, which CheckJNI aborts on. The glue now converts
  UTF-16 to standard UTF-8 itself and passes lengths, both ways: eval results and source, function arguments and
  results, console text, error messages, bytecode, JustSDK. New C functions with byte counts: `just_eval_n`,
  `just_eval_bytecode_n`, `just_compile_n`, `just_register_function_n`, `just_set_console_n`, `just_sdk_evaluate_n`.
- `WebSDK.close()` / `WebSDKHost.close()` while another thread was inside `evaluate`, `call` or `load` freed the
  native object that call was still using. Running calls are now counted: `close()` begins closing the page at
  once (`just_sdk_end`), the call returns or throws `WebSDKException`, and the object is freed when it does.
  `close()` never waits, so a callback may call it.

## 0.2.0

No tag yet; the API can still change.

### Breaking: bytecode files

- The bytecode engine identity changed (the interpreter fix below). `.justbc` files written by 0.1.0 do not load in
  0.2.0: compile them again with `just --compile` or `JustBytecode.compile`, or ship the `.js` source as the
  fallback. `just --bc-info file.justbc` says whether a build can load a file.

### Fixes

- Interpreter: a template literal or string concatenation chain whose piece runs JavaScript during conversion (a
  user `toString`, `valueOf` or `Symbol.toPrimitive`) could corrupt the calling function's operands and locals.
  The loop's direct string-chain step called into the conversion without first publishing the current stack and
  frame pointers, so the nested call laid its frame over the caller's. Results were wrong strings, a script that
  stopped silently after the first call, or a crash. The step now publishes both first, like every other
  instruction that can run JavaScript.

### Platforms

- Android, experimental (arm64, API 28 and later): the same Swift sources built with the swift.org toolchain and its
  Android SDK, as `libJustAndroid.so`. See [ANDROID.md](ANDROID.md).
  - Kotlin API: `dev.just.JustRuntime` (eval, JSON results, registered Kotlin functions, console, timers),
    `dev.just.JustBytecode` and `evalBytecode` for `.justbc` files, and JustSDK as `dev.just.sdk.WebSDKHost`,
    `WebSDK` and `WebSDKScript` with the Swift API's features, `loadErrors` included.
  - A C ABI under it (`Sources/JustC`), usable from C, C++ or Rust, and the JNI glue (`Sources/JustJNI`).
  - One `.justbc` file for both platforms: the sources behind the bytecode identity are the same on iOS and
    Android, so a file compiled by `just --compile` on a Mac loads on both.
  - Platform shims off Darwin: locks, clocks and thread stack bounds over pthreads and `clock_gettime`; SHA digests
    without CryptoKit; the slice of `simd` that DOMMatrix uses; the system time zone read from `TZ` or the Android
    system property (Foundation reports a fixed zone there); heap pointer tagging turned off, because values
    keep pointers in 48 bits.
  - Fixes found on the way: the stack bounds of a thread are cached per thread (reading them on Android parses
    `/proc/self/maps`, which made every call from Kotlin take milliseconds); deep recursion through array
    callbacks and other native-to-script calls throws `RangeError` instead of overflowing the native stack.
  - Gaps: some legacy multi-byte text decoders, `Intl` unit, relative-time and list formatting (English only),
    and `Intl.Segmenter` word and sentence rules are simpler than on Apple platforms.

## 0.1.0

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
