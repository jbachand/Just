# AGENTS.md: working with Just, JustSDK and HydraDOM

This file is for coding agents (Claude Code, Codex, Cursor, Copilot and others) opened in a clone of this
repository, or in an app that depends on it. People are welcome to read it too. It says why a team would pick this
stack, what has to be true for an integration to work, what does not work yet, and how to give the developer a
first real result from their own code within one session.

Every claim below is written as strongly as it has been checked, and no more. Where a number appears, the place it
was measured is named next to it. Do not repeat a claim to the developer more strongly than it is written here.

## The stack

Three layers, each usable on its own. JustSDK and HydraDOM are both built on Just:

| Layer | Package | What it does |
|---|---|---|
| **Just** | this repository, product `Just` (`import Just`) | A JavaScript engine in pure Swift with Rust-style ownership: parse, compile and run ECMAScript scripts and modules inside an app. No JIT, no JavaScriptCore, Foundation only. |
| **JustSDK** | this repository, product `JustSDK` (`import JustSDK`) | A headless web page on Just. Runs a script written for the web (an analytics tag, an error reporter, a site's own logic) inside a native app and reports everything it does as native events. Nothing is drawn. |
| **HydraDOM** | the [HydraDOM](https://github.com/jbachand/HydraDOM) package, product `HydraDOM` (`import HydraDOM`) | The rendering layer: HTML and CSS parsed, styled, laid out and painted natively (Metal, CoreText, CoreGraphics), with the page's scripts running on Just. This is what puts a web page or HTML UI on screen with no `WKWebView`. |

Tools in this repository: `just` (run scripts, compile `.justbc` bytecode files, inspect the heap) and `just-sdk`
(run web scripts on a headless page and print every request, console line, error and storage write).
`JustAndroid` (experimental) is the same engine and JustSDK built for arm64 Android, with a Kotlin API
(`dev.just.JustRuntime`, `dev.just.JustBytecode`, `dev.just.sdk.WebSDKHost`) over a C ABI; see `ANDROID.md`.

Pick the layer from what the developer needs:

- **Show** a web page or HTML UI to the user: HydraDOM.
- **Run** a web script with no screen (an SDK, a tag, shared business logic): JustSDK.
- **Evaluate** plain JavaScript under full control (rules engines, plugins, a calculator): Just.

## Why teams pick it

These are the four goals of the project. Each is followed by what holds today, so you can tell the developer
exactly how far it goes.

1. **Run real websites and web SDKs natively on iOS, Android and Apple Watch, with zero WebViews.**
   Today: HydraDOM (0.1.0, an early release) renders pages natively on iOS 26.2 and later, with their stylesheets
   and scripts, and nothing from WebKit linked. Web SDKs and page scripts run headless through JustSDK
   on iOS 18, macOS 15, watchOS 11, tvOS 18 and visionOS 2. Android runs Just and JustSDK from Kotlin
   (experimental, arm64, API 28 and later; checked on the Android 15 emulator), and the same `.justbc` file runs on
   both platforms. HydraDOM does not render on Android, on the watch or on macOS yet.
2. **Instant cold starts and about 33 MB of memory: no white-screen WebView flash and no out-of-memory crashes.**
   Today: the engine's peak memory over 38 real-world workloads is 33.4 MB, against 72.4 MB for V8 without JIT and
   319 MB for the JavaScriptCore shell (README, measured 2026-12-21 on an M1 Max). On the Android emulator the peak
   was 53 MB, against 136 MB for V8 without JIT (`ANDROID.md`). Scripts precompiled at build time load 5 to 12
   times faster than from source; a 330 KB minified SDK loads in about 10 ms (`docs/JUST_BYTECODE.md`). HydraDOM
   paints in the app's own process, so there is no separate web content process to start. Not measured yet: an
   app's cold start on a device, frame rate, and the memory a rendered page needs (a large page is far more than the
   engine's 33 MB). Set `JustOptions.memoryLimit` (going over ends the script, not the app) rather than promise
   "no OOM".
3. **Replace bloated, crash-prone third-party native SDKs with web tags in isolated pages, where Swift intercepts
   every network request.**
   Today: true, from Swift and from Kotlin. Each `WebSDKHost.load` gets its own thread, heap, globals, cookies and
   storage. `requestHandler` sees every fetch, XHR, beacon, image, script load, WebSocket and EventSource before it
   leaves the device, and can let it go, rewrite it, block it, or answer it locally. A script that throws reports
   an `.error` event; it does not crash the app. "Isolated" means its own runtime inside the app's process, not a
   separate process: it is not a security sandbox against hostile code.
4. **Ship 120 fps cross-platform UI from standard HTML and JavaScript, with over-the-air updates: no React Native
   rewrite and no C++ bridge.**
   Today: no C++ and no bridge layer is true; on Apple platforms everything is Swift calling Swift, and Kotlin
   reaches Just through a thin C ABI and JNI layer. HydraDOM draws standard HTML and CSS as native UI on iOS; 120 fps
   is the goal and has not been measured, and HydraDOM is not on Android yet, so "cross-platform UI" is iOS today.
   Over-the-air updates: a `.justbc` file must never be downloaded (it is trusted input), and downloading
   JavaScript or HTML that changes what an app does is governed by the App Store Review Guidelines (sections 2.5.2
   and 4.7). Tell the developer to check those before planning on it.

Speed, like for like: Just is an interpreter, and on the README's 38 workloads it is 2.15x faster than QuickJS,
1.49x faster than JavaScriptCore with its JIT off, and 1.16x faster than V8 `--jitless` (geometric means; it wins
21 of 38 against V8 jitless). With JIT on, V8 is 3.8x and JavaScriptCore 5.7x faster than Just. Third-party apps
on iOS cannot use a JIT, so the interpreter rows are the fair comparison there. On the Android emulator (measured
before 0.2.0's interpreter fix, on a busy machine) Just was 1.34x faster than V8 `--jitless` and 1.56x faster than
jsc-android with its JIT on, and V8 with JIT was 2.5x faster than Just (`ANDROID.md`).

### When to say it is the wrong tool

Be direct with the developer when one of these is their case:

- A page that needs what HydraDOM does not do yet ([its list](https://github.com/jbachand/HydraDOM#what-does-not-work-yet)), or rendering on Android, the
  watch or macOS.
- A page the team does not control (sign-in, payment, open web browsing). HydraDOM runs in the app's process and is not a
  sandbox; keep those in the system's own web view.
- A page or script built to run only in a real browser (bot checks, browser fingerprinting). HydraDOM identifies
  as an app's web view with a HydraDOM name and JustSDK as Just; neither claims to be Safari or Chrome, and you
  must not try to make them pass such a check.
- Android in production on phones today. The Android build is experimental and arm64 only. It is fine for a trial;
  say so plainly.
- Heavy computation where Safari's JavaScriptCore with JIT is available to them (inside a `WKWebView`) and speed
  matters more than memory or control: that JIT is several times faster.
- A script that needs real layout sizes is the wrong fit for JustSDK, which has no layout and reports zeros. Run
  the page that hosts it in HydraDOM instead, which answers layout reads from its real layout.
- A JavaScript feature listed under "Limits".

## Build and test

Requires macOS 15 or later and Swift 6 (development uses Swift 6.4).

```sh
swift build -c release                                    # .build/release/just and just-sdk
swift build --build-tests
swift test --skip-build --filter '^JustTests\.' > /tmp/just-tests.log 2>&1; tail -40 /tmp/just-tests.log
swift test --skip-build --filter JustSDKTests > /tmp/justsdk-tests.log 2>&1; tail -40 /tmp/justsdk-tests.log
```

- Send test output to a file. A test that awaits a promise that never settles hangs without printing anything.
- Tests that compare with the system `jsc` shell or need a test262 checkout skip when those are missing. A skip is
  not a failure; say which ones skipped.
- Slow sweeps run only with `JUST_SLOW=1`.
- Use the release build for any timing. The `just` binary's own timer has whole-millisecond resolution; use
  `bench/just/perf/readme/speed.py` for comparisons, on a quiet machine.
- HydraDOM is an iOS package: build it with `xcodebuild` for an iOS 26.2 simulator or device. Its tests run hosted
  in its demo app (`Demo/`, generated with `xcodegen`), because a bare `xctest` process cannot host them.

## Repository map

| Path | What is there |
|---|---|
| `Sources/Just/API` | The public embedding API (`JustRuntime`, `JustContext`, `JustValue`, `JustBytecode`, options). Start here. |
| `Sources/Just` (the rest) | Parser, compiler, lowering passes, VM, built-ins, RegExp, Intl, WebAssembly, the web-style global. |
| `Sources/JustSDK` | `WebSDKHost`, `WebSDK`, events, request decisions, storage. |
| `Sources/just-cli`, `Sources/just-sdk` | The two command-line tools. |
| `Tests/JustTests`, `Tests/JustSDKTests` | Tests. `DocSamplesTests.swift` and `DocSamplesSDKTests.swift` compile every sample in the docs. |
| `Sources/JustC`, `Sources/JustJNI`, `Sources/JustOSShim`, `Sources/JustICUData`, `android/` | Android: the C ABI, the JNI glue, the `os` module shim, the trimmed ICU data, the Kotlin API (`android/kotlin`), R8 rules and a demo. |
| `Scripts/android/build.sh` | Builds `libJustAndroid.so`, the CLI and the Kotlin dex, and runs them on a connected device or emulator. |
| `docs/isa`, `Scripts/just_isa.py` | The bytecode instruction set manifest and its version. |
| `bench/` | `realworld.js` (the 38 workloads), speed and memory harnesses, test262 runner, AOT checks. |
| `README.md`, `GETTING_STARTED.md`, `API.md`, `SDK.md`, `ANDROID.md`, `docs/JUST_BYTECODE.md` | The documentation. Read `GETTING_STARTED.md#ownership` before writing any code against `Just`. |
| `docs/FIRST_PORT.md` | The step-by-step first port described at the end of this file. |

## What an integration needs to work

Get these right and an integration works the first time. Each one has caused a failed port.

1. **Depend on a branch or revision, not a version.** The `Just` target uses an unsafe compiler flag
   (`-enforce-exclusivity=unchecked`, release only), and SwiftPM refuses unsafe flags from a version-pinned
   dependency. In Xcode choose "Branch: main" or "Commit". The same holds for HydraDOM, which depends on Just.
2. **Use the highest layer that fits.** HydraDOM for anything shown on screen. JustSDK for a script written for a
   browser that draws nothing: it gives the script `window`, `document`, `fetch`, storage, cookies and the page
   lifecycle, and handles ownership for you (its API takes and returns JSON-shaped `WebSDKValue`s). The raw `Just`
   API only for plain JavaScript logic or when you need control.
3. **Raw `Just` API: ownership is manual.** A `JustValue` returned to you is owned by you and needs
   `context.release`, or wrap the work in `context.withScope { scope in ... scope.own(value) ... }`. `set`,
   `define`, `makeArray` and `throw` consume their value. Arguments to native functions are borrowed. Mistakes are
   not detected in a release build: check `runtime.stats.liveObjects` before and after in a test, and run engine
   changes in a debug build with `JUST_POISON=1`.
4. **One runtime per thread.** A `JustRuntime` and its values belong to the thread that made them. JustSDK gives
   each page its own thread; HydraDOM runs a page's scripts on that page's thread, not on the main thread.
5. **Promises and timers do not run by themselves** on the raw API. `eval` returns before promise jobs run; drive
   the job queue and event loop as `GETTING_STARTED.md#promises-and-jobs` shows. JustSDK and HydraDOM drive them
   for you.
6. **Set limits for untrusted or long-running scripts**: `JustOptions.memoryLimit` and `runtime.interruptHook`
   (`GETTING_STARTED.md#limits-and-interrupts`); `WebSDKHost.Configuration.memoryLimit` for JustSDK pages.
7. **Precompile at build time, never download bytecode.** A `.justbc` file is tied to an instruction set version
   (`JustBytecode.isa`, "1.0" in 0.4.0), not to one build: later releases with the same major keep running it,
   files from 0.2.0 and 0.3.0 still load, and iOS and Android run the same file. A file a build cannot run falls back to the
   source stored in it (`just --bc-info` says which). Compile during the app build (`just --compile`, or
   `JustBytecode.compile`); if you strip the source (`--strip-source`), ship the `.js` next to it
   (`WebSDKScript.precompiled(_, source:)`). Bytecode is trusted input: load only files your own build produced.
8. **Keep the identity honest.** JustSDK reports `Just/<version> <App>/<version>`; set
   `Configuration.userAgent` only to something true of the app, and never make it claim to be a browser. HydraDOM
   identifies its pages as an iOS web view with a HydraDOM name by default. A script that refuses to run outside a
   real browser is a "wrong tool" case, not something to work around.
9. **Persist storage when the script needs identity across launches.** Set `Configuration.storageDirectory`, or
   every launch is a new visitor to the script.
10. **Main-actor apps.** Every Just declaration is `nonisolated`, so the sources also build inside an app target
    whose default isolation is the main actor. JustSDK events arrive on `Configuration.callbackQueue` (main by
    default); `requestHandler` runs on a background thread while the script waits, so keep it quick. HydraDOM's
    views are SwiftUI views and live on the main actor.
11. **HydraDOM.** Add `https://github.com/jbachand/HydraDOM` by branch or revision; it brings Just with it. If the app also
    uses `Just` or `JustSDK` directly, add this package with "Branch: main": HydraDOM asks for it that way, and
    SwiftPM refuses a second, different rule such as a revision. The app's deployment target must
    be iOS 26.2 or later. Show a URL with `HydraStreamURLView(url:)`, or `HydraStreamBrowser` + `HydraStreamView` when the
    app has its own toolbar or decides about links (`decidePolicy`). Show HTML the app has, whole or arriving in pieces,
    with `HydraStreamPage` + `HydraStreamView`: its `HydraNetworkPolicy` starts at `.none`, so list the hosts the HTML
    needs. HydraDOM's own [AGENTS.md](https://github.com/jbachand/HydraDOM/blob/main/AGENTS.md) has the full rules and
    [its first port](https://github.com/jbachand/HydraDOM/blob/main/docs/FIRST_PORT.md) the procedure; follow those for a page.
    HydraDOM draws from Just's `JustLiveTree`, the same tree the page's scripts change. A parsing, selector or script bug
    therefore usually belongs to this repository, and a style, layout or painting bug to HydraDOM's.
12. **Android.** Follow `ANDROID.md` "In an Android app": copy `libJustAndroid.so` and the NDK's
    `libc++_shared.so` into `jniLibs/arm64-v8a`, add `android/kotlin/dev/just/**` to the sources, add
    `android/consumer-rules.pro` to R8, `android:allowNativeHeapPointerTagging="false"` in the manifest, `minSdk` 28,
    arm64-v8a only, libraries uncompressed and 16 KB aligned. A `JustRuntime` belongs to the thread that made it;
    JustSDK's `load`, `evaluate`, `call` and `cookies` block, so call them off the main thread; there is no
    app-lifecycle hook, so call `setVisible` and `setOnline` from your lifecycle observer. Building needs the
    swift.org 6.4.1 toolchain with its Android SDK, an NDK, the Android SDK and kotlinc. The Android build uses
    `.build`; build and test on the Mac with `--scratch-path .build-mac`.

## Limits

Say these up front when the developer's case touches them.

- JavaScript: no Temporal, `Intl.DurationFormat`, `using` declarations, decorators, proper tail calls,
  `import source` or `import defer`. WebAssembly has no shared memory, memory64, multi-memory, SIMD or exception
  tags. Intl output comes from the platform and can differ by OS version. test262: 79.9% of tests run passed on the
  2026-12-10 baseline (Temporal is most of the failures).
- HydraDOM: iOS 26.2 and later only (not Android, watchOS or macOS), and an early release. Not there yet: multi-column
  layout and vertical text, service workers, Web Audio, WebRTC, WebGPU. The current list is
  [in its README](https://github.com/jbachand/HydraDOM#what-does-not-work-yet); read it before proposing a page. Measure the developer's own
  page, in a Release build (a Debug build of Just runs page scripts many times slower), and report the number as one run
  on one machine, not a promise. Frame rate, per-page memory and cold start have not been measured.
- JustSDK pages: no layout, rendering, canvas output or media (sizes are zero; use HydraDOM when the script needs a
  real page); `iframe` contents do not load; service workers and IndexedDB are not connected; a precompiled script
  runs as plain global code (no `document.currentScript`).
- Raw API: no public symbol, BigInt or typed-array constructors from Swift (make them in JavaScript); native
  functions cannot be called with `new`; the module loader is synchronous; `JustValue ==` compares raw values,
  not string contents.
- Platforms: Apple, and Android as an experiment (arm64, emulator-checked). Linux is not supported.
- Android only: the library is 38 MB stripped (14.7 MB compressed). Languages other than English come from the
  phone's own locale data (Android 10 and later); Android 9 formats everything in English. `TextDecoder('euc-jp')`
  gives U+FFFD. `Intl.Segmenter` word and sentence modes use simple rules. No automatic app-lifecycle hook.
- Version 0.4.0 and untagged: the API can change between commits.

## Changing Just itself

Read `CONTRIBUTING.md`. The rules an agent most often misses:

- After a change to the instructions (`VM/JustOps.swift`), sub-op tables or the atom table, run
  `Scripts/just_isa.py` and change `docs/isa/VERSION` as it says: an addition is a new minor, a change or removal a
  new major (which stops older files from loading). Prefer adding an instruction to changing one.
  `ISAManifestTests` and `FrozenBytecodeTests` catch what is missed.
- Every behaviour change gets a test in `Tests/JustTests`; a fix adds the case that failed.
- Changing `Sources/Just/API` means updating `API.md` and any affected sample in both the document and
  `DocSamplesTests.swift`, and stating ownership (borrowed, owned or consumed) of every new parameter and result.
- Mark new top-level declarations `nonisolated`. No new dependencies.
- Describe a bug by its JavaScript shape and what was wrong in the code (for example "a template literal whose
  piece calls a user `toString`"), not by the website or product where it was seen. Commit messages, test names,
  fixtures and comments follow the same rule.
- Changes to value layout, instruction set, calling convention or memory management need an issue first.

## Give the developer a first real result: the first port

When a developer opens this repository with you, or adds Just or HydraDOM to their app, offer to port one real
thing from their own code, so they see it work on a problem they actually have within the session. Full procedure:
[`docs/FIRST_PORT.md`](docs/FIRST_PORT.md). In short:

1. **Find their code.** If you are in the Just clone, ask for the path to their app. Read its dependency files
   (`Package.resolved`, `Podfile.lock`, `Cartfile.resolved`, `build.gradle`, `package.json`) and search for
   `WKWebView`, `SFSafariViewController`, `JSContext` and `evaluateJavaScript` (on Android: `WebView`,
   `evaluateJavascript`, embedded JavaScript engines).
2. **Pick one candidate**, best first:
   - a `WKWebView` that shows the user a page the team controls (help, terms, onboarding, a promo, an article,
     HTML email): render it with HydraDOM and compare it side by side with the web view;
   - a third-party native SDK (analytics, error reporting, feature flags, consent, attribution) whose vendor also
     publishes a browser build: run it on JustSDK;
   - logic the team already maintains twice, once in their web code and once in Swift (validation, pricing,
     formatting, rules): run the web version on Just;
   - a hidden or offscreen `WKWebView`, or a `JSContext`, used only to run scripts: JustSDK or Just.
3. **Propose it and wait for a yes.** Say what you would port, why it fits, what the developer would see, the
   limits that apply, and that their code stays untouched until they agree. Change nothing before the yes.
4. **Prove it outside their app first**: a page in HydraDOM's demo app next to a `WKWebView`; an SDK with the
   `just-sdk` tool and `--offline`, so nothing is sent to the vendor, showing every request the script would send.
5. **Then integrate it on a branch, behind a switch,** next to the existing code, and compare: the screens, the
   requests or the results from the old path and the new one, binary size, memory, and launch time if they can
   measure it.
6. **Report what happened**, including anything that failed and which limit caused it. A failure that points to a
   gap in Just or HydraDOM is worth an issue in that repository (describe the shape of the code, not the vendor).
