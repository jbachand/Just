# First port: one real result from the developer's own code

This is the procedure a coding agent follows to give a developer a first working result with Just, JustSDK or
HydraDOM, on something from their own app, in one session. [AGENTS.md](../AGENTS.md) explains why and what has to be true for an
integration to work; read it first.

The point is real feedback on a real problem: not a hello world, but one thing the developer ships today, running
on this stack next to the code it would replace, with the difference shown to them.

## Ground rules

- **Ask before touching their code.** Steps 1 to 3 only read. Nothing in their repository changes until the
  developer has said yes to a specific proposal.
- **Nothing leaves the device by surprise.** Run third-party scripts with `--offline` (or a `requestHandler` that
  answers locally) until the developer says real traffic is fine. Never use their production keys in a test
  without asking.
- **Work on a branch, behind a switch.** The existing path stays the default until they decide otherwise.
- **Report honestly.** If the port hits a limit, say which one. A port that fails with a clear reason is still a
  useful result.

## 1. Find their code

If you were opened in a clone of Just, ask the developer for the path to their app (or the repository URL) and
read it there. If you were opened in their app, you are already in the right place.

Read, without changing anything:

- Dependencies: `Package.resolved`, `Package.swift`, `Podfile.lock`, `Cartfile.resolved`; on Android
  `build.gradle(.kts)`, `libs.versions.toml`; on the web `package.json`. A vendor SDK that appears in both the iOS
  and the Android app is the strongest candidate: one script and one compiled file can replace both.
- Web views that show pages: `WKWebView` and `SFSafariViewController` with a `load(`, `loadHTMLString(` or
  `loadFileURL(` call, and bundled `*.html` files. Note which pages the team controls (their own domain, a bundled
  file, HTML from their API) and which are third-party sites.
- JavaScript already in the app: search for `WKWebView`, `WKUserScript`, `evaluateJavaScript`, `JSContext`,
  `JSVirtualMachine`, and bundled `*.js` files; on Android `WebView`, `evaluateJavascript`, `addJavascriptInterface`
  and embedded JavaScript engines.
- Logic kept twice: a web repository or folder next to the app, and Swift files whose names match web modules
  (validation, pricing, formatting, rules, feature flags).

## 2. Pick one candidate

Rank what you found and keep the best one. Good first ports, best first:

| Candidate | Why it is a good first port | What the developer sees |
|---|---|---|
| A `WKWebView` showing a page the team controls (help, terms, onboarding, a promo, an article, HTML email, a settings or account page from their web app) | Removes the web view and its separate process; the page draws natively in the app's own views; HTML they already ship | The same page in HydraDOM and in the `WKWebView`, side by side, with every difference listed |
| A third-party native SDK (analytics, error reporting, product events, feature flags, consent, attribution) whose vendor also publishes a browser build | Removes a native binary dependency; every request becomes visible and controllable from Swift; each SDK is isolated in its own page | Every request the SDK would send, printed and answerable locally; the native SDK's size and launch cost next to the script's |
| Logic maintained twice, in the web code and in Swift | One source of truth; the web team's code runs unchanged | The same inputs through the Swift version and the JavaScript version, with any differences listed |
| A hidden `WKWebView` or a `JSContext` used only to run scripts | No web process, no WebKit memory, precompiled loading | Memory and time to first result before and after |
| An analytics or tag snippet the web site already uses | The app reports the same events as the site, from the same code | The events, side by side with the site's |

Not a first port, and say why if it is the only thing found:

- A page that depends on something in [HydraDOM's list of what does not work yet](https://github.com/jbachand/HydraDOM#what-does-not-work-yet), a page that must render on Android, the watch or macOS, or a third-party site the team does
  not control (a sign-in or payment page: keep those in the system's own web view).
- A page or script built to run only in a real browser (bot checks, browser fingerprinting): HydraDOM and JustSDK
  say what they are and do not pretend to be Safari or Chrome.
- A script that needs real layout sizes is not a JustSDK port (it reports zeros); if the developer wants it, port
  the page that hosts it to HydraDOM instead.
- Code that needs a feature listed under "Limits" in AGENTS.md.

## 3. Propose it and wait

Write one short proposal and stop until the developer answers:

- **What**: the file, dependency or feature you would port, in their words.
- **Why it fits**: one or two reasons from the table above, about their code.
- **How you will prove it**: the offline run in step 4, then the branch in step 5.
- **What they will see**: the comparison you will show.
- **What could stop it**: the limits that apply, and the "wrong tool" cases if any are close.
- **What you will not touch**: their code stays as it is until they say yes; no traffic to the vendor until they
  say yes.

If they say no or pick something else, go with their choice.

## 4. Prove it outside their app

**A page (HydraDOM).** HydraDOM's repository has the comparison ready. It needs Xcode with an iOS 26.2 or later simulator,
and [xcodegen](https://github.com/yonaskolb/XcodeGen):

```sh
git clone https://github.com/jbachand/HydraDOM && cd HydraDOM
Demo/compare.sh https://app.example.com/help
```

That saves two pictures of the page, one drawn by HydraDOM and one by `WKWebView`. Use the developer's real page or a local
server with their bundled file, not a sample. Look at both pictures and list every difference (layout, fonts, colors,
missing content), then run the demo app by hand to scroll and tap. HydraDOM's
[first port](https://github.com/jbachand/HydraDOM/blob/main/docs/FIRST_PORT.md) covers pages in more detail.

**Tools for scripts.** Build the tools once in the Just clone (or in a scratch checkout of it):

```sh
swift build -c release --product just-sdk
swift build -c release --product just
```

**A web SDK or snippet.** Find the vendor's documented browser snippet (the developer's web site may already have
it with their settings). Run it offline and let it flush:

```sh
.build/release/just-sdk --page https://app.example.com/ --offline --hide --wait 10 \
  --script https://cdn.vendor.example/sdk.js \
  --inline 'sdk.init("TEST_KEY")' \
  --eval 'sdk.track("first_port", {from: "just"})'
```

Use the page URL the developer's web app uses, so the script sees the origin it expects. Add `--json` to get one
event per line for a diff. Show the developer the `request` events: that is exactly what the SDK would send.

**Plain logic.** Put the module in a file, call it from a small driver, and compare with the Swift version on the
same inputs:

```sh
.build/release/just --result driver.js
```

**Precompile it** to see the load cost they would ship with:

```sh
.build/release/just --compile sdk.js && .build/release/just --bc-info sdk.justbc
```

If something fails here, find out why before going further: a missing web API (check JustSDK's limits), a
feature in AGENTS.md "Limits", or a bug in Just. For a bug, reduce it to the smallest script that shows it.

## 5. Integrate it on a branch

Create a branch in the developer's repository and add Just (and HydraDOM, for a page) by branch or revision (see
AGENTS.md, rule 1).

For a page, swap the web view for HydraDOM behind the switch, and route links through the app:

```swift
import HydraDOM
import SwiftUI

struct HelpScreen: View {
    let url: URL
    @AppStorage("useHydraDOM") private var useHydraDOM = false     // the switch; the web view stays the default
    var body: some View {
        if useHydraDOM {
            HydraStreamURLView(url: url)
        } else {
            ExistingWebView(url: url)
        }
    }
}
```

`HydraStreamURLView` follows links itself. When links must open other screens of the app, use `HydraStreamBrowser` with
`decidePolicy`; [HydraDOM's guide](https://github.com/jbachand/HydraDOM/blob/main/GETTING_STARTED.md#decide-about-every-link) has the code.

For a web SDK, the integration is usually this shape:

```swift
import JustSDK

var configuration = WebSDKHost.Configuration()
configuration.appName = "MyApp"
configuration.appVersion = "1.0"
configuration.storageDirectory = appSupport.appendingPathComponent("JustSDK")   // keeps the SDK's visitor id
let host = WebSDKHost(configuration: configuration)

let sdk = try await host.load([.url(sdkURL), .text("sdk.init('\(key)')")],
                              page: "https://app.example.com/") { sdk in
    sdk.onEvent = { event in /* log, or forward to your own pipeline */ }
    sdk.requestHandler = { request in
        // .proceed, .rewrite(changed), .block, or .respond(...) to answer locally
        return .proceed
    }
}

try await sdk.call("sdk.track", ["checkout", ["total": 42]])
```

Keep it behind a switch next to the existing native SDK or Swift code, with the old path the default. Bundle a
precompiled copy (`WebSDKScript.precompiled(url, source:)`) when the script ships with the app; compile it in the
app's build, never download it.

On Android (experimental, see AGENTS.md rule 12 and `ANDROID.md`), the same script goes through the Kotlin API,
off the main thread:

```kotlin
val host = WebSDKHost(WebSDKHost.Configuration(appName = "MyApp", appVersion = "1.0",
                                               storageDirectory = filesDir.resolve("just").path))
val sdk = host.load(listOf(WebSDKScript.precompiled(bytecodePath, source = sourcePath)),
                    page = "https://app.example.com/",
                    onRequest = { r -> WebSDKDecision.proceed },
                    onEvent = { e -> Log.i("just", e.json.toString()) })
sdk.call("sdk.track", "checkout", JSONObject().put("total", 42))
```

Compile the `.justbc` once and ship that one file in both apps: iOS and Android run the same instruction set. Say
plainly that Android is checked on the emulator only so far, and try it on the developer's own phone if they have
one.

For logic on the raw `Just` API, follow the ownership rules (AGENTS.md, rule 3) and check
`runtime.stats.liveObjects` before and after in a test.

## 6. Compare and report

Show the developer, in plain words:

- Whether it worked, and on which inputs or events.
- The comparison you promised: screenshots old and new with the differences listed, requests old and new,
  results old and new, or memory and time old and new. Say how
  you measured and on what machine or device.
- What the switch would remove if they kept it (the native dependency, the web view, the duplicated code), and
  what it would add (the Just or HydraDOM package, the script file).
- Anything that failed, and which limit or bug caused it.
- What you would do next, as one suggestion.

If the port found a gap, offer to open an issue with the smallest script or HTML that shows it: in this repository
for Just and JustSDK, in HydraDOM's for rendering. Describe it by the shape of the code and what went wrong, not by
the vendor, the site or the developer's product.
