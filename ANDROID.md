# Just on Android (Kotlin API)

Status: **experimental.** Just builds for arm64 Android from the same Swift sources, and
Kotlin drives it through JNI: the plain runtime (`dev.just.JustRuntime`), ahead-of-time bytecode
(`dev.just.JustBytecode`, `evalBytecode`) and JustSDK (`dev.just.sdk.WebSDKHost` / `WebSDK` / `WebSDKScript`). Checked
on the Android 15 arm64 emulator (Pixel 9 Pro image), both from a signed APK and from `app_process`; not yet on a physical phone.

It is not a Swift-to-Kotlin source translation. The engine stays Swift, compiled for Android with the swift.org
toolchain and its Android SDK; Kotlin sees a small API over a shared library, the way JSC (jsc-android) and Hermes are
shipped to Android apps.

## One compiled file, both platforms

The point: compile a website's script once, ship the same `.justbc` in an iOS app and an Android app,
and run it through JustSDK on both without parsing on the device.

```bash
just --compile posthog-sdk.js        # on a Mac: writes posthog-sdk.justbc
just --bc-info posthog-sdk.justbc    # "instruction set 1.0 (this build runs 1.0)"
```

| | iOS / macOS (Swift) | Android (Kotlin) |
|---|---|---|
| Load | `host.load([.precompiled(url)], page: ...)` | `host.load(listOf(WebSDKScript.precompiled(path)), page = ...)` |
| Run code in the page | `try await sdk.evaluate(...)` | `sdk.evaluate(...)` (blocking, call off the main thread) |
| Errors at load | `sdk.loadErrors` | `sdk.loadErrors` |

Checked with lodash 4.17.21 and posthog-js, compiled once by the 0.2.0 CLI (the same files, byte for byte, on both
sides): a separate SwiftPM package that depends on this repository loads both files with no source fallback on the
iOS 27.1 simulator; a signed APK and the Kotlin demo (`build.sh run sdk DIR`) load the same two files on the
emulator. Both give the same lodash result, the same PostHog distinct id and the same two
intercepted capture requests. A file compiled on the device through `JustBytecode.compile` is byte-identical to the
Mac's.

**Why it works.** A `.justbc` file is tied to the Just instruction set version (`JustBytecode.isa`), not to one
engine build, and Android runs the same instruction set from the same sources. Two Darwin-only details in the VM
are handled outside it, and neither changes what any instruction means:

- `VM/JustVM.swift` and `VM/Poll.swift` `import os` (for `os_unfair_lock`). Instead of editing them, the Android
  build aliases the module: `-module-alias os=JustOSShim` (`Package.swift`, Android only), where `Sources/JustOSShim`
  is an empty C module and the lock lives in `Util/PortablePlatform.swift`.
- The VM fast entry's own stack floor is Darwin-only (inside `JustVM.swift`). On Android, `Runtime/Call.swift`
  (`JustArrayCallback.init`) drops to the ordinary entry when the native stack is low, whose guard throws
  `RangeError` (deep recursion through `forEach`, `sort`, `call`, `apply`, getters, `toJSON`, `join`, `bind`,
  `replace`, proxies: checked on the main thread and on a 512 KB Kotlin thread).

A later Just release keeps running the files as long as its instruction set has the same major version.
`just --bc-info file.justbc` says whether a build can run it (exit status 1 when not); a file it cannot run runs from
the source stored in it.

## Layers

| Layer | Where | What |
|---|---|---|
| Engine | `Sources/Just`, `Sources/JustSDK` | The same sources as iOS, plus the platform shims below. |
| C ABI | `Sources/JustC/JustC.swift` | `just_runtime_new`, `just_eval` (String or JSON result), `just_eval_bytecode`, `just_compile`, `just_bytecode_isa`, `just_run_loop`, `just_register_function`, `just_set_console`, `just_string_free`, `just_runtime_free`, `just_version`. Usable from C, C++, Rust. Strings are UTF-8; the `_n` forms (`just_eval_n`, `just_eval_bytecode_n`, `just_compile_n`, `just_register_function_n`, `just_set_console_n`, `just_sdk_evaluate_n`) take and return byte counts, so text holding U+0000 crosses whole. |
| C ABI, JustSDK | `Sources/JustC/JustSDKC.swift` | `just_sdk_host_new(configJSON)`, `just_sdk_load(host, scriptsJSON, page, ...)`, `just_sdk_evaluate`, `just_sdk_call`, `just_sdk_expose`, `just_sdk_add_message_handler`, `just_sdk_add_event_listener`, `just_sdk_dispatch_event`, `just_sdk_set_visible` / `_online`, `just_sdk_cookies`, `just_sdk_load_errors`, `just_sdk_end` (begin closing while another thread is still in a call), `just_sdk_close`. Values, events and request decisions cross as JSON. Every callback registration takes a release function that Just calls once nothing can call the callback any more. |
| JNI glue | `Sources/JustJNI/JustJNI.c` | `Java_dev_just_*` over the C ABI; compiles to nothing off Android. Converts Java's UTF-16 to standard UTF-8 itself (JNI's "modified UTF-8" cuts at U+0000 and garbles emoji); lone surrogates become U+FFFD. Finds the Kotlin classes and methods it calls once, in `JNI_OnLoad`. Just's callback threads are attached to the JVM as daemon threads on first use. |
| Kotlin | `android/kotlin/dev/just/JustRuntime.kt`, `android/kotlin/dev/just/sdk/WebSDK.kt` | the API below |
| Library | product `JustAndroid` | `libJustAndroid.so` (Swift runtime and Foundation linked statically) + the NDK's `libc++_shared.so`. |
| R8 rules | `android/consumer-rules.pro` | Keep rules for minified apps (below). |
| Demo | `android/demo/Main.kt` | `run` (smoke), `calls N`, `bench F`, `aot F.justbc`, `compile SRC OUT`, `sdk DIR`, `thread F`, `strings` (U+0000 and emoji every way), `race` (close during evaluate / load, close from a callback). |

## Using it from Kotlin

### Plain runtime

```kotlin
JustRuntime().use { js ->                                // Scope.WORKER by default; ECMASCRIPT, WINDOW
    js.register("add") { a -> (a[0]!!.toDouble() + a[1]!!.toDouble()).toString() }
    js.eval("add(2, 3) * 10")                 // "50"
    js.evalJson("({list: [1, 2, 3]})")         // {"list":[1,2,3]}
    js.setConsole { level, text -> Log.i("js", text) }
    js.eval("setTimeout(() => console.log('later'), 5)"); js.runLoop()
}
```

Rules: a runtime belongs to the thread that created it (the class checks and throws); values cross as strings / JSON;
a Kotlin exception inside a registered function becomes a JS `Error`; a JS throw becomes
`JustException("Name: message")`.

### Ahead-of-time bytecode

```kotlin
val bytes = assets.open("app.justbc").readBytes()        // made by `just --compile app.js` on the Mac
JustRuntime(JustRuntime.Scope.WINDOW).use { js ->
    js.evalBytecode(bytes, "app.js")                      // a file of another instruction set runs its stored source
    js.runLoop()
}
JustBytecode.isa                                          // "1.0"
JustBytecode.compile(source, "app.js")                    // on the device; same bytes as the Mac CLI
```

### JustSDK (web SDKs headless, same API as Swift's JustSDK)

```kotlin
val host = WebSDKHost(WebSDKHost.Configuration(appName = "Shop", appVersion = "2.1",
                                               storageDirectory = filesDir.resolve("just").path))
val sdk = host.load(
    listOf(WebSDKScript.precompiled(copyAsset("posthog-sdk.justbc"), source = copyAsset("posthog-sdk.js"))),
    page = "https://shop.example.com/",
    onRequest = { r -> if (r.url.startsWith("https://us.i.posthog.com")) WebSDKDecision.proceed else WebSDKDecision.block },
    onEvent = { e -> if (e.type == "error") Log.w("js", e.json.toString()) })
check(sdk.loadErrors.isEmpty())
sdk.evaluate("posthog.init('phc_...', {api_host: 'https://us.i.posthog.com'})")
sdk.call("posthog.capture", "checkout", JSONObject().put("total", 42))
sdk.expose("app.device.token") { args -> "tok-abc" }
sdk.addMessageHandler("native") { body -> Log.i("js", body) }   // JustBridge.postMessage / webkit.messageHandlers
sdk.setVisible(false)                                              // from your lifecycle observer: SDKs flush on hidden
```

- `WebSDKScript.url(...)`, `.file(path)`, `.text(source)`, `.precompiled(bytecodePath, source?)`: like the Swift
  cases. A precompiled file must be a path on the device (copy it out of `assets` first).
- `load`, `evaluate`, `call`, `cookies` wait for the page: call them off the main thread. `onEvent` / `onRequest` run
  on Just's background threads.
- `WebSDKDecision.proceed`, `.block`, `.respond(status, body, headers)`, `.rewrite(url)` answer `onRequest`.
- Android has no app-lifecycle hook here: call `setVisible` / `setOnline` yourself.
- Every `WebSDK` / `WebSDKHost` method may be called from any thread. A `close()` while another thread is inside
  `evaluate` or `load` (or from inside a callback) begins closing the page at once; that call then returns or throws
  `WebSDKException`, and the native object is freed when it does. Calls after `close()` throw `IllegalStateException`.
- `close()` returns at once, but the page still runs its `pagehide` handlers and gets up to 3 seconds for final
  beacons, so `onEvent`, `onRequest` and listeners can still be called after it. Their objects are released once
  the page has finished.

### In an Android app

Checked with a minimal signed APK (no Gradle) on the emulator.

1. Copy `libJustAndroid.so` and the NDK's `libc++_shared.so` (`$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/*/sysroot/usr/lib/aarch64-linux-android/`) into `app/src/main/jniLibs/arm64-v8a/`.
2. Add `android/kotlin/dev/just/**` to the app's sources (needs only `org.json`, which Android ships).
3. In the manifest's `<application>`: `android:allowNativeHeapPointerTagging="false"` (the engine also turns tagging
   off itself at the first heap; Just NaN-boxes pointers in 48 bits).
4. `minSdk` 28; arm64-v8a only for now.
5. Ship `.justbc` files (and their `.js` as fallback) in `assets/`.
6. Minified release builds (R8): add `android/consumer-rules.pro` to the app's `proguardFiles` (or, in an AAR that
   wraps Just, to `consumerProguardFiles`). The native library finds the `native` methods, `JustFunction.call`,
   `JustConsole.message`, `JsonCallback.invoke` and the two exception classes by name; without the rules R8 renames
   them and the first call fails with `UnsatisfiedLinkError`. Checked with an R8-minified APK, with and without them.
7. The libraries are built with 16 KB ELF alignment, as Android 15 devices with 16 KB pages need. Keep them
   uncompressed and page-aligned in the APK (`extractNativeLibs="false"`, `zipalign -p 16`), which the Android
   Gradle plugin does by default.

## Build and run

```bash
Scripts/android/build.sh                 # libJustAndroid.so, just CLI, just-android.dex; pushes to /data/local/tmp/just
Scripts/android/build.sh run             # Kotlin smoke test on the device (app_process, no APK needed)
Scripts/android/build.sh run sdk /data/local/tmp/pub   # JustSDK with lodash-sdk.justbc + posthog-sdk.justbc there
Scripts/android/build.sh run aot /data/local/tmp/pub/dayjs.justbc
Scripts/android/build.sh run calls 100000
```

Needs a macOS host with: the swift.org 6.4.1 toolchain (`SWIFT_TOOLCHAIN`, default
`~/Library/Developer/Toolchains/swift-6.4.1-RELEASE.xctoolchain`) with the `swift-6.4.1-RELEASE_android` Swift SDK
(`swift sdk install`), an Android NDK in `ANDROID_NDK_HOME` (checked with r30), the Android SDK (`ANDROID_HOME`) with
build-tools (d8) and platform android-35, and kotlinc (Android Studio's bundled one is used when none is on PATH).
`build.sh` pushes to `/data/local/tmp/just` on the connected device or emulator.

**Scratch paths.** The Android build uses `.build`, so `.build/release` then holds Android binaries ("exec format
error" on the Mac). Build and test on the Mac with `--scratch-path .build-mac`.

## What the port changed

- `Util/PortablePlatform.swift` (off Darwin only, except `justCFree` and `justSystemTimeZone`): `os_unfair_lock` as a
  pthread mutex, `mach_continuous_time` as `CLOCK_BOOTTIME`, `pthread_threadid_np` as `gettid`,
  `pthread_cond_timedwait_relative_np`, thread stack bounds through `pthread_getattr_np` **cached per thread** (bionic
  reads `/proc/self/maps` for the main thread: uncached, every eval from Kotlin cost 4.2 ms; cached, 23 us), English
  `RelativeDateTimeFormatter` and `ListFormatter` (missing from corelibs Foundation), `justPreparePlatformHeap` (heap
  pointer tagging off), and `justSystemTimeZone` (corelibs' `TimeZone.current` on Android is a fixed "EST"; this reads
  `TZ`, then `persist.sys.timezone`).
- `Util/PortableSHA.swift`: SHA-1/256/384/512 for `crypto.subtle.digest`, IndexedDB file names and JustSDK's
  Subresource Integrity (no CryptoKit); `getRandomValues` uses `arc4random_buf`. The other `crypto.subtle`
  methods (encrypt, sign, derive, keys) reject with `NotSupportedError`, and `CompressionStream` and
  `DecompressionStream` are not defined.
- `Util/PortableSIMD.swift`: the slice of `simd` that DOMMatrix uses.
- `Sources/JustOSShim` + the `os` module alias (see above); `Runtime/Call.swift` stack check on Android.
- `FoundationNetworking` imports for URLSession users; `RegExpVM` frees through `justCFree`.
- JustSDK: the user agent says `Android <ro.build.version.release>`; booleans in `WebSDKValue` are detected by
  `objCType` off Darwin.

Gaps off Darwin: legacy multi-byte `TextDecoder` covers EUC-JP / ISO-2022-JP / Shift_JIS only (GBK, gb18030, Big5,
EUC-KR give U+FFFD); `Intl.NumberFormat` unit style, `Intl.RelativeTimeFormat` and `Intl.ListFormat` are English;
`Intl.Segmenter` word / sentence use simple rules instead of ICU's. JustSDK on Android has no automatic app-lifecycle
hook (`followsAppLifecycle` is off). `TextDecoder('euc-jp')` gives U+FFFD on Android (Shift_JIS and ISO-2022-JP
work); not yet looked into.

## Size

`libJustAndroid.so` is 38 MB stripped (14.7 MB gzip -9); the 0.2.0 library was 66.6 MB (26.2 MB). Most of the
difference is ICU's data table: corelibs Foundation links ICU with every locale's data (`icudt76_dat`, 34 MB). The
build links a trimmed table instead (5.5 MB): `Scripts/android/icu_data.py` extracts the SDK's table from
`lib_FoundationICU.a` and keeps everything that is not per-locale (Unicode properties, normalization, time zone rules
and names, plural / numbering / day-period rules, supplemental data, the root collation, break rules), the Japanese
legacy converters, and root + English in every tree; `Sources/JustICUData` defines the same symbol, so the linker
does not pull ICU's own data object.

- `JUST_ICU_LOCALES=fr,de,ja Scripts/android/build.sh` adds languages (all their regional variants); with
  `en,fr,de,ja,zh,es` the table is 8.1 MB. `JUST_ICU_LOCALES=all` links the full table as before.
- **Every other language comes from the phone.** Android ships all of its locale data in the file `android.icu`
  reads (`/apex/com.android.i18n/etc/icu/icudtNNl.dat` on Android 11+, `com.android.runtime` on Android 10). When the
  library loads, `Sources/JustICUData` maps that file copy-on-write, renames its items to this ICU's version (same
  length, nothing copied) and adds it as ICU common data in front of the linked table. Taken from the phone: every
  locale bundle (English too, because each tree's `pool.res` must come from the same file as the bundles that use
  it), each tree's locale list, all of `coll/` (tailorings are built against their file's root collation) and the
  time zone data (updated with the phone). Kept from the linked table, matching the ICU code: Unicode properties,
  normalization, break rules, `supplementalData` (default calendars, so `th-TH` stays Buddhist as in Safari),
  likely subtags, plural / numbering / day-period rules. ICU also skips a phone item whose format it does not
  accept, so the linked table is the floor.
- Result on the Android 15 emulator (ICU 75 data, CLDR 45): 14 languages format and sort natively (dates, currency,
  compact numbers, plurals, display names, German / Swedish / pinyin collation). en-US prints the same as the full
  table in all 34 probes. Other locales differ from Safari where CLDR 45 and 46 differ (`ja` has no space before the
  weekday, `en-GB` no comma after it), which is also what `android.icu` and native apps on that phone print.
- Also checked on Android 13 (ICU 70 data, CLDR 40): the same 14 languages work; en-US is unchanged.
- **Android 9 (API 28, the minimum) gets English only**: it has no such file, so other locales are reported as
  supported but format in English. So does any phone where the file is missing or unusable. Before anything is
  written, the whole file is checked (ICU header, little-endian `CmnD`, table bounds, every name and offset inside the
  file); a file that fails, cannot be opened, or that ICU refuses is not used and the linked table alone answers.
  Checked with a garbage file, a truncated one, a bad magic, an out-of-range offset, a bad item count, a bad item
  name, an empty file and an unreadable one: each runs and prints exactly what `JUST_ICU_SYSTEM=0` prints.
- `JUST_ICU_SYSTEM=0` turns the phone's data off (linked table only); `JUST_ICU_DEBUG=1` logs what was mapped or why
  not; `JUST_ICU_SYSTEM_FILE=<path>` uses another file in its place (for tests). The CLI uses the phone's data too when it runs on a device. `.justbc` files are unaffected (ICU data is
  not part of the instruction set).
- Left in the library: Just + JustSDK 7.1 MB, Swift runtime 4.8 MB, corelibs Foundation 8.4 MB, ICU code 2.7 MB,
  networking (curl, OpenSSL, libxml2) 2.1 MB. The linker's `--gc-sections` removes nothing more.
- The test APK (library + `libc++_shared.so` stored uncompressed, as Android 15 requires, plus three `.justbc` files)
  is 49.2 MB, 18.7 MB gzip -9.

## Benchmark (2026-12-22)

Measured on 0.1.0 plus the Android port, before the one-line interpreter fix of 0.2.0. Android 15 arm64 emulator
(Pixel 9 Pro image, 6 cores, 8 GB) under the Hypervisor framework on an Apple-silicon Mac:
the cores are the Mac's, so absolute times are not a phone's, and the ratios may differ on a phone. The Mac was busy
with other work during the run (load 14 to 30), which the interleaved rounds share. Method as `bench/just/perf/readme/speed.py`: the 38 calibrated workloads of
`bench/realworld.js` (>= 250 ms each), 5 rotated rounds, best time per workload, answers must match.
Raw results: `bench/just/perf/android/results-2026-12-22.json`. Peak memory = VmHWM of one plain run,
median of 3.

| Engine on the emulator | Just time / its time (geomean) | Just faster on | Peak memory |
|---|---|---|---|
| Just CLI | 1 | | 53 MB |
| Just through Kotlin (app_process + JNI) | 1.00 | | 172 MB (includes ART) |
| V8, Node 24.24 (Termux build), `--jitless` | 0.74 (Just 1.34x faster) | 26 of 38 | 136 MB |
| V8, Node 24.24, JIT on | 2.55 (V8 2.5x faster) | 9 of 38 | 135 MB |
| JSC, jsc-android r294992 (2022, the newest published), `JSC_useJIT=0` | 0.18 (Just 5.4x faster) | 38 of 38 | 39 MB |
| JSC, jsc-android r294992, JIT on | 0.64 (Just 1.56x faster) | 25 of 38 | 150 MB |

Caveats: jsc-android is WebKit from 2022 and its JIT on Android is far weaker than Safari's (on the Mac, JSC with JIT
is 5.7x faster than Just); its no-JIT mode is much slower than the Mac's current LLInt. Worst workloads against V8
jitless: for-in-entries 1.51, vdom-build-diff 1.37, tree-walk 1.23, object-assign-create 1.21, arguments-object 1.19.
