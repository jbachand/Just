# JustSDK: run web SDKs natively

This page describes the `JustSDK` library product of the Just package. The [README](README.md#justsdk-web-sdks-in-a-native-app)
has a complete sample that the test suite compiles and runs; the samples below are fragments and are not compiled by
the tests. Reference: [API.md](API.md#justsdk). Guide: [GETTING_STARTED.md](GETTING_STARTED.md#justsdk).

JustSDK runs any JavaScript file or web SDK headless inside a native app, on the Just engine, and hands the app
everything the script does as native events. A script written for a web page (an analytics tag, an
error reporter, your own business logic from your site) runs unchanged: no web view, no native
SDK to integrate, and as many of them at once as the app wants.

```swift
import JustSDK

let host = WebSDKHost()

// One headless page per SDK. `page` is the URL the script believes it runs on (its origin for storage and cookies).
let analytics = try await host.load(.url("https://cdn.example.com/analytics.js"),
                                    page: "https://app.example.com/") { sdk in
    sdk.onEvent = { event in
        switch event {
        case .request(let request):  print("sends", request.method, request.url, request.bodyText ?? "")
        case .message(let name, let body): print("says", name, body)
        case .error(let error):      print("threw", error)
        default: break
        }
    }
}

// Call into it like the page would.
try await analytics.call("analytics.track", ["checkout", ["total": 42]])
let id = try await analytics.evaluate("analytics.user().anonymousId()")
```

## What the script gets

A real page environment without a screen: `window`, `document` with `head` and `body`, `location`, `navigator`,
timers, promises, `fetch`, `XMLHttpRequest`, `navigator.sendBeacon`, `WebSocket`, `EventSource`, `localStorage`,
`sessionStorage`, `document.cookie`, `crypto`, `performance`, ES modules, `document.currentScript`, and script tags
it injects itself (chunk loading, with Subresource Integrity checked). The page goes through the normal load
sequence (`DOMContentLoaded`, `load`, `pageshow`) and follows the app's foreground and background state as
`visibilitychange`, which is when most SDKs flush.

There is no layout or rendering: element sizes are zero, and anything an SDK would draw is reported as an
`.elementInserted` event instead.

## What the app gets

| Event | When |
|---|---|
| `.request`, `.response`, `.requestFailed` | every fetch, XHR, beacon, pixel, script load, WebSocket and EventSource |
| `.webSocketSent` | a frame the script sent |
| `.console` | `console.log` and friends |
| `.error` | an uncaught exception or unhandled promise rejection |
| `.storage`, `.cookies` | the script changed `localStorage`, `sessionStorage` or cookies |
| `.message` | the script called `JustBridge.postMessage(name, body)` |
| `.domEvent` | a DOM event the app subscribed to with `addEventListener` |
| `.elementInserted` | the script added an element (iframe, pixel, script, UI) |
| `.navigation`, `.dialog` | the script tried to navigate or show an alert (nothing happens, the app is told) |

Events arrive on `Configuration.callbackQueue` (main by default), through `onEvent` or the `events()` async stream.

## Deciding about requests

`requestHandler` sees each request before it leaves the device and can let it go, change it (the changed request is sent without
asking again), block it, or answer it locally. This is how an app routes an SDK's traffic through its own networking, strips fields, or keeps an SDK
entirely offline while still reading what it would have sent.

```swift
sdk.requestHandler = { request in
    if request.url.contains("collector.example.net") {
        MyPipeline.record(request.bodyJSON)          // take the data natively
        return .respond(.noContent)                  // and never send it
    }
    return .proceed
}
```

The handler runs on a background thread while the script waits; keep it quick.

## Talking both ways

- `evaluate(_:)` and `call(_:_:)` run script and return JSON-shaped `WebSDKValue`s; promises are awaited.
- `expose("app.device.token") { args in ... }` makes a native function callable from the script.
- `addMessageHandler("bridge")` receives `JustBridge.postMessage` and also provides
  `webkit.messageHandlers.bridge.postMessage` for scripts written against an iOS web view host.
- `addEventListener("purchase", on: "window")` subscribes to DOM events; `dispatchEvent` sends one in.
- `setVisible(_:)`, `setOnline(_:)` drive the page state by hand (the host does this for app lifecycle by default).

## Many SDKs

Each `load` creates its own page with its own JS thread, heap, globals, cookies and storage, so SDKs cannot see or
break each other and an error is always attributed to the SDK that threw it. `host.loaded` lists them,
`sdk.close()` ends one (it fires `pagehide` and waits briefly for final beacons), `host.closeAll()` ends all.
Scripts that must share a page (a snippet plus the library it configures) go in one `load([...])` call.

## Identity

The page says what it is. The default user agent is `Mozilla/5.0 (<OS> <version>) Just/<v> <App>/<version>` and
`navigator.vendor` is empty; JustSDK never presents itself as a browser. An SDK that refuses to run outside a
known browser will say so in its own way; set `Configuration.userAgent` only to something that is true of your app.

## Storage

With `Configuration.storageDirectory` set, `localStorage` and persistent cookies are kept on disk per origin and
survive app launches (so an SDK keeps its visitor id). Without it everything is in memory.

## Precompiled scripts

Compile an SDK at build time (`just --compile sdk.js`) and bundle the `.justbc` file: nothing is parsed or compiled
on the device. A bytecode file runs on every Just release of its instruction set; on another one the source stored
in the file runs instead. If you strip the source from the file (`--strip-source`), ship the `.js` next to it and it
runs instead.

```swift
let sdk = try await host.load(.precompiled(bundle.url(forResource: "sdk", withExtension: "justbc")!,
                                           source: bundle.url(forResource: "sdk", withExtension: "js")),
                              page: "https://app.example.com/")
```

Bytecode is trusted input: load only files your own build produced, never one that was downloaded. Classic scripts
only, and a precompiled script runs as plain global code (no `document.currentScript`).

## Limits today

- No layout, rendering, canvas output or media: SDKs that measure the screen (heatmaps, session replay) get zeros.
- Selectors run by mirroring the headless document per query, which suits the small documents SDKs build.
- `iframe` contents do not load; the insertion is reported.
- Service workers and IndexedDB are not wired to a host here.

## Command line

`just-sdk` runs the same thing from a terminal and prints every event, which is the quickest way to see what an SDK
does before shipping it:

```bash
swift run -c release just-sdk --page https://app.example.com/ --offline --hide --wait 10 \
  --script https://cdn.example.com/analytics.js \
  --eval 'analytics.track("checkout", {total: 42})'
```

`--offline` fetches the scripts but answers every other request locally, so nothing is sent to the vendor.

The full option list is in the [README](README.md#the-just-sdk-tool).
