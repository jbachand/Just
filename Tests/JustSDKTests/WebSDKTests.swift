// WebSDKTests.swift — the JustSDK package through its public API only.
//
// Every test is offline: `requestHandler` answers each request, so nothing leaves the machine. The one test that
// loads a real third-party analytics SDK from its CDN runs only with JUSTSDK_NETWORK_TESTS=1 and a script URL in
// JUSTSDK_NETWORK_SCRIPT_URL, and even then every request the SDK makes to its collector is answered locally.

import XCTest
import Foundation
import JustSDK
import Just

/// Thread-safe event log with a polling wait.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [WebSDKEvent] = []

    func add(_ event: WebSDKEvent) { lock.lock(); log.append(event); lock.unlock() }
    var events: [WebSDKEvent] { lock.lock(); defer { lock.unlock() }; return log }

    var requests: [WebSDKRequest] {
        events.compactMap { if case .request(let r) = $0 { return r }; return nil }
    }
    var messages: [(name: String, body: WebSDKValue)] {
        events.compactMap { if case .message(let n, let b) = $0 { return (n, b) }; return nil }
    }
    var errors: [WebSDKScriptError] {
        events.compactMap { if case .error(let e) = $0 { return e }; return nil }
    }

    /// Waits until `condition` holds over the events seen so far.
    func wait(_ seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line,
              until condition: ([WebSDKEvent]) -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition(events) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out; events: \(events.map(\.description))", file: file, line: line)
    }
}

final class WebSDKTests: XCTestCase {

    private func makeHost(storage: URL? = nil) -> WebSDKHost {
        var configuration = WebSDKHost.Configuration()
        configuration.appName = "TestApp"
        configuration.appVersion = "1.2"
        configuration.callbackQueue = DispatchQueue(label: "test.callbacks")
        configuration.storageDirectory = storage
        configuration.followsAppLifecycle = false
        return WebSDKHost(configuration: configuration)
    }

    /// A page whose every request is answered locally with 204 unless `answer` says otherwise.
    private func load(_ host: WebSDKHost, _ scripts: [WebSDKScript], page: String = "https://app.example.com/home",
                      recorder: Recorder,
                      answer: @escaping @Sendable (WebSDKRequest) -> WebSDKRequestDecision? = { _ in nil }) async throws -> WebSDK {
        try await host.load(scripts, page: page) { sdk in
            sdk.onEvent = { recorder.add($0) }
            sdk.requestHandler = { answer($0) ?? .respond(.noContent) }
        }
    }

    // MARK: effects become native events

    func testScriptEffectsAreReportedNatively() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let script = """
        console.log("booted", 1);
        localStorage.setItem("visitor", "v-1");
        document.cookie = "sid=abc; path=/";
        fetch("https://collect.example.net/track?v=2", { method: "POST", body: JSON.stringify({ event: "open" }),
                                                          headers: { "Content-Type": "application/json" } })
          .then(r => r.json()).then(j => JustBridge.postMessage("tracked", { ok: j.ok, cookie: document.cookie }));
        """
        let sdk = try await load(host, [.text(script)], recorder: recorder) { request in
            request.url.contains("/track") ? .respond(.json(["ok": true])) : nil
        }
        await recorder.wait { _ in recorder.messages.contains { $0.name == "tracked" } }

        let message = try XCTUnwrap(recorder.messages.first { $0.name == "tracked" })
        XCTAssertEqual(message.body["ok"], true)
        XCTAssertEqual(message.body["cookie"], "sid=abc")

        let request = try XCTUnwrap(recorder.requests.first { $0.url.contains("/track") })
        XCTAssertEqual(request.kind, .http)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.bodyJSON?["event"], "open")
        XCTAssertEqual(request.queryItems.first { $0.name == "v" }?.value, "2")
        XCTAssertEqual(request.header("Content-Type"), "application/json")

        let events = recorder.events
        XCTAssertTrue(events.contains { if case .console(let m) = $0 { return m.level == .log && m.text == "booted 1" }; return false })
        XCTAssertTrue(events.contains {
            if case .storage(let c) = $0 { return c.area == .local && c.key == "visitor" && c.newValue == "v-1" }
            return false
        })
        XCTAssertTrue(events.contains { if case .cookies(let c) = $0 { return c == "sid=abc" }; return false })
        XCTAssertTrue(events.contains { if case .response(let r) = $0 { return r.status == 200 }; return false })
        let cookies = try await sdk.cookies()
        XCTAssertEqual(cookies, "sid=abc")
        XCTAssertTrue(sdk.loadErrors.isEmpty)
    }

    func testPixelsBeaconsAndInsertedElements() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let script = """
        new Image().src = "https://pixel.example.net/p.gif?e=view";
        var frame = document.createElement("iframe");
        frame.src = "https://sync.example.net/frame.html";
        document.body.appendChild(frame);
        document.addEventListener("visibilitychange", function () {
          if (document.visibilityState === "hidden") navigator.sendBeacon("https://collect.example.net/flush", "queued=3");
        });
        """
        let sdk = try await load(host, [.text(script)], recorder: recorder)
        await recorder.wait { _ in recorder.requests.contains { $0.kind == .image } }
        XCTAssertTrue(recorder.events.contains {
            if case .elementInserted(let e) = $0 { return e.tagName == "iframe" && e.attributes["src"] == "https://sync.example.net/frame.html" }
            return false
        })
        sdk.setVisible(false)
        await recorder.wait { _ in recorder.requests.contains { $0.url.hasSuffix("/flush") } }
        let beacon = try XCTUnwrap(recorder.requests.first { $0.url.hasSuffix("/flush") })
        XCTAssertEqual(beacon.method, "POST")
        XCTAssertEqual(beacon.bodyText, "queued=3")
    }

    // MARK: the app decides about requests

    func testRequestHandlerBlocksRewritesAndAnswers() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let script = """
        Promise.all([
          fetch("https://blocked.example.net/a").then(() => "sent", () => "failed"),
          fetch("https://old.example.net/b").then(() => "sent", () => "refused"),
          fetch("https://canned.example.net/c").then(r => r.status + ":" + r.headers.get("x-from"))
        ]).then(results => JustBridge.postMessage("results", results));
        """
        _ = try await load(host, [.text(script)], recorder: recorder) { request in
            if request.url.contains("blocked.") { return .block }
            if request.url.contains("old.") {
                var changed = request
                changed.url = "http://127.0.0.1:9/b"   // the discard port: refused locally, nothing leaves the machine
                return .rewrite(changed)
            }
            if request.url.contains("canned.") {
                return .respond(WebSDKResponse(status: 201, headers: [("X-From", "app")]))
            }
            return nil
        }
        await recorder.wait { _ in !recorder.messages.isEmpty }
        let results = try XCTUnwrap(recorder.messages.first?.body.arrayValue)
        XCTAssertEqual(results.first, "failed")
        XCTAssertEqual(results.last, "201:app")
        // A rewritten request is sent as rewritten, without asking again.
        XCTAssertTrue(recorder.requests.contains { $0.url == "http://127.0.0.1:9/b" })
        XCTAssertFalse(recorder.requests.contains { $0.url.contains("old.") })
        XCTAssertTrue(recorder.events.contains { if case .requestFailed(_, let url, _) = $0 { return url.contains("blocked.") }; return false })
    }

    func testScriptLoadedByURLRunsAsAScriptElement() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let body = """
        window.vendor = { key: document.currentScript.getAttribute("data-key"), src: document.currentScript.src,
                          scripts: document.querySelectorAll("script[data-key]").length };
        """
        let sdk = try await load(host, [.url("https://cdn.example.net/vendor.js", attributes: ["data-key": "K-9"])],
                                 recorder: recorder) { request in
            request.kind == .script
                ? .respond(WebSDKResponse(status: 200, headers: [("Content-Type", "text/javascript")], body: Data(body.utf8)))
                : nil
        }
        let vendor = try await sdk.evaluate("vendor")
        XCTAssertEqual(vendor["key"], "K-9")
        XCTAssertEqual(vendor["src"], "https://cdn.example.net/vendor.js")
        XCTAssertEqual(vendor["scripts"], 1)
        XCTAssertEqual(recorder.requests.first?.kind, .script)
    }

    func testScriptThatCannotBeFetchedThrows() async {
        let host = makeHost()
        defer { host.closeAll() }
        do {
            _ = try await host.load(.url("https://cdn.example.net/missing.js"), page: "https://app.example.com/") { sdk in
                sdk.requestHandler = { _ in .respond(WebSDKResponse(status: 404)) }
            }
            XCTFail("expected a load failure")
        } catch {}
        XCTAssertTrue(host.loaded.isEmpty)
    }

    // MARK: calling in, calling out

    func testEvaluateCallExposeAndListeners() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let script = """
        var analytics = {
          prefix: "evt:",
          track: function (name, props) { return this.prefix + name + ":" + props.total; },
          later: function (n) { return new Promise(function (resolve) { setTimeout(function () { resolve(n * 2); }, 5); }); },
          fail: function () { throw new TypeError("nope"); }
        };
        """
        let sdk = try await load(host, [.text(script)], recorder: recorder)

        let sum = try await sdk.evaluate("1 + 2")
        XCTAssertEqual(sum, 3)
        let awaited = try await sdk.evaluate("Promise.resolve({ a: [1, 'two', null] })")
        XCTAssertEqual(awaited, ["a": [1, "two", nil]])
        let tracked = try await sdk.call("analytics.track", ["checkout", ["total": 42]])
        XCTAssertEqual(tracked, "evt:checkout:42")
        let later = try await sdk.call("analytics.later", [21])
        XCTAssertEqual(later, 42)
        do {
            try await sdk.call("analytics.fail")
            XCTFail("expected a script error")
        } catch let WebSDKError.script(error) {
            XCTAssertEqual(error.name, "TypeError")
            XCTAssertEqual(error.message, "nope")
        }

        sdk.expose("app.device.token") { arguments in ["token": "tok-1", "echo": arguments.first ?? nil] }
        let fromNative = try await sdk.evaluate("app.device.token('x')")
        XCTAssertEqual(fromNative, ["token": "tok-1", "echo": "x"])

        let received = Recorder()
        sdk.addMessageHandler("bridge") { body in received.add(.message(name: "bridge", body: body)) }
        try await sdk.evaluate("webkit.messageHandlers.bridge.postMessage({ n: 7 })")
        await received.wait { !$0.isEmpty }
        XCTAssertEqual(received.messages.first?.body["n"], 7)

        let heard = Recorder()
        let listener = sdk.addEventListener("purchase") { detail in heard.add(.message(name: "purchase", body: detail)) }
        try await sdk.evaluate("window.dispatchEvent(new CustomEvent('purchase', { detail: { sku: 'A1' } })); 0")
        await heard.wait { !$0.isEmpty }
        XCTAssertEqual(heard.messages.first?.body["detail"]?["sku"], "A1")
        listener.cancel()

        try await sdk.evaluate("var got = new Promise(function (resolve) { addEventListener('from-native', function (e) { resolve(e.detail.n); }); }); 0")
        sdk.dispatchEvent("from-native", detail: ["n": 5])
        let seen = try await sdk.evaluate("got")
        XCTAssertEqual(seen, 5)
    }

    func testErrorsAreReported() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let sdk = try await load(host, [.text("var ok = 1; missingFunction();"), .text("var second = ok + 1;")],
                                 recorder: recorder)
        // A script that throws is reported and the next one still runs, as in a browser.
        XCTAssertEqual(sdk.loadErrors.first?.name, "ReferenceError")
        let second = try await sdk.evaluate("second")
        XCTAssertEqual(second, 2)
        try await sdk.evaluate("Promise.reject(new RangeError('later')); setTimeout(function () { nope.x }, 1); 0")
        await recorder.wait { _ in recorder.errors.count >= 3 }
        XCTAssertTrue(recorder.errors.contains { $0.isUnhandledRejection && $0.name == "RangeError" && $0.message == "later" })
        XCTAssertTrue(recorder.errors.contains { !$0.isUnhandledRejection && $0.name == "ReferenceError" })
    }

    // MARK: the page

    func testPageLooksLikeAPageAndSaysWhoItIs() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let script = """
        var seen = [];
        document.addEventListener("DOMContentLoaded", function () { seen.push("dcl:" + document.readyState); });
        addEventListener("load", function () { seen.push("load:" + document.readyState); });
        addEventListener("pageshow", function () { seen.push("pageshow"); });
        """
        let sdk = try await load(host, [.text(script)], page: "https://shop.example.com/cart?x=1", recorder: recorder)
        let page = try await sdk.evaluate("""
        ({ href: location.href, origin: location.origin, seen: seen, ua: navigator.userAgent, vendor: navigator.vendor,
           webdriver: navigator.webdriver, head: !!document.head, body: document.body.tagName,
           first: document.getElementsByTagName("script")[0].parentNode.tagName,
           matches: document.body.matches("html > body"), visible: document.visibilityState,
           nav: performance.timing.navigationStart > 0 && performance.timing.loadEventEnd >= performance.timing.navigationStart })
        """)
        XCTAssertEqual(page["href"], "https://shop.example.com/cart?x=1")
        XCTAssertEqual(page["origin"], "https://shop.example.com")
        XCTAssertEqual(page["seen"], ["dcl:interactive", "load:complete", "pageshow"])
        XCTAssertEqual(page["head"], true)
        XCTAssertEqual(page["body"], "BODY")
        XCTAssertEqual(page["first"], "HEAD")
        XCTAssertEqual(page["matches"], true)
        XCTAssertEqual(page["visible"], "visible")
        XCTAssertEqual(page["nav"], true)
        // Honest identity: the engine and the app, never a browser.
        let userAgent = try XCTUnwrap(page["ua"]?.stringValue)
        XCTAssertEqual(userAgent, host.userAgent)
        XCTAssertTrue(userAgent.contains("Just/") && userAgent.contains("TestApp/1.2"), userAgent)
        for browser in ["Safari", "Chrome", "AppleWebKit", "Gecko", "Firefox"] {
            XCTAssertFalse(userAgent.contains(browser), userAgent)
        }
        XCTAssertEqual(page["vendor"], "")

        let dom = try await sdk.evaluate("""
        document.body.innerHTML = '<ul id="l"><li class="a">1</li><li>2</li><li class="a b">3</li></ul>';
        ({ all: document.querySelectorAll("#l > li.a").length, nth: document.querySelector("li:nth-child(2)").textContent,
           closest: document.querySelector(".b").closest("ul").id, html: document.querySelector(".b").outerHTML,
           bad: (function () { try { document.querySelector("li::"); return "no error"; } catch (e) { return e.name; } })() })
        """)
        XCTAssertEqual(dom["all"], 2)
        XCTAssertEqual(dom["nth"], "2")
        XCTAssertEqual(dom["closest"], "l")
        XCTAssertEqual(dom["html"], "<li class=\"a b\">3</li>")
        XCTAssertEqual(dom["bad"], "SyntaxError")
    }

    func testNavigationAndDialogsAreReportedNotPerformed() async throws {
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        let sdk = try await load(host, [.text("")], recorder: recorder)
        let answer = try await sdk.evaluate("alert('hi'); var c = confirm('sure?'); location.href = 'https://elsewhere.example/'; c")
        XCTAssertEqual(answer, false)
        await recorder.wait { events in
            events.contains { if case .navigation = $0 { return true }; return false }
        }
        XCTAssertTrue(recorder.events.contains { if case .dialog(let kind, let message) = $0 { return kind == .alert && message == "hi" }; return false })
        let href = try await sdk.evaluate("location.href")
        XCTAssertEqual(href, "https://app.example.com/home")
    }

    // MARK: many SDKs at once

    func testManySDKsRunIsolatedAtOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("justsdk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = makeHost(storage: directory)
        let count = 6
        var pages: [WebSDK] = []
        try await withThrowingTaskGroup(of: WebSDK.self) { group in
            for i in 0..<count {
                group.addTask {
                    try await host.load(.text("var id = \(i); localStorage.setItem('who', 'sdk-\(i)'); var shared = 'mine-\(i)';"),
                                        page: "https://sdk\(i).example.com/", name: "sdk-\(i)") { sdk in
                        sdk.requestHandler = { _ in .respond(.noContent) }
                    }
                }
            }
            for try await sdk in group { pages.append(sdk) }
        }
        XCTAssertEqual(host.loaded.count, count)
        for sdk in pages {
            let i = try XCTUnwrap(Int(sdk.name.dropFirst(4)))
            let state = try await sdk.evaluate("({ id: id, shared: shared, who: localStorage.getItem('who'), host: location.host })")
            XCTAssertEqual(state, ["id": .number(Double(i)), "shared": .string("mine-\(i)"), "who": .string("sdk-\(i)"),
                                   "host": .string("sdk\(i).example.com")])
        }
        host.closeAll()
        XCTAssertTrue(host.loaded.isEmpty)

        // Storage survives on disk for the same origin, and only for it.
        let again = makeHost(storage: directory)
        defer { again.closeAll() }
        let back = try await again.load(.text(""), page: "https://sdk3.example.com/other")
        let who = try await back.evaluate("localStorage.getItem('who')")
        XCTAssertEqual(who, "sdk-3")
        let stranger = try await again.load(.text(""), page: "https://stranger.example.com/")
        let nothing = try await stranger.evaluate("localStorage.getItem('who')")
        XCTAssertEqual(nothing, nil)
    }

    // MARK: precompiled scripts

    func testPrecompiledScriptRunsAndFallsBackToSource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("justsdk-bc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = "var sdk = { version: '3.1', add: function (a, b) { return a + b; } }; console.log('ready');"
        let sourceFile = directory.appendingPathComponent("sdk.js")
        try source.write(to: sourceFile, atomically: true, encoding: .utf8)
        let good = directory.appendingPathComponent("sdk.justbc")
        try JustBytecode.compile(source: source).write(to: good)
        var damaged = try Data(contentsOf: good)
        damaged[damaged.count / 2] ^= 0xFF
        let bad = directory.appendingPathComponent("damaged.justbc")
        try damaged.write(to: bad)

        let host = makeHost()
        defer { host.closeAll() }
        for script in [WebSDKScript.precompiled(good), .precompiled(bad, source: sourceFile),
                       .precompiled(directory.appendingPathComponent("absent.justbc"), source: sourceFile)] {
            let recorder = Recorder()
            let sdk = try await load(host, [script], recorder: recorder)
            let sum = try await sdk.call("sdk.add", [2, 3])
            XCTAssertEqual(sum, 5)
            await recorder.wait { $0.contains { if case .console(let m) = $0 { return m.text == "ready" }; return false } }
            XCTAssertTrue(sdk.loadErrors.isEmpty)
        }
        // No source to fall back to: the load fails instead of running a damaged file.
        do {
            _ = try await host.load(.precompiled(bad), page: "https://app.example.com/")
            XCTFail("expected a load failure")
        } catch {}
    }

    func testInvalidPageURLIsRefused() async {
        let host = makeHost()
        do {
            _ = try await host.load(.text(""), page: "not a url")
            XCTFail("expected invalidPageURL")
        } catch {}
    }

    // MARK: a real third-party SDK (opt-in: fetches a script from the network)

    /// Runs an analytics SDK of your choice from its CDN. Set JUSTSDK_NETWORK_TESTS=1 and
    /// JUSTSDK_NETWORK_SCRIPT_URL to the script's URL. Optional: JUSTSDK_NETWORK_SETUP (JavaScript run before the
    /// script, for its settings object) and JUSTSDK_NETWORK_EVAL (an expression evaluated after the page loaded,
    /// for example a tracking call). Only script requests leave the machine; every other request the SDK makes is
    /// recorded and answered locally with 204.
    func testAnalyticsSDKFromNetworkReportsNatively() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["JUSTSDK_NETWORK_TESTS"] == "1" else {
            throw XCTSkip("set JUSTSDK_NETWORK_TESTS=1 and JUSTSDK_NETWORK_SCRIPT_URL to fetch an analytics SDK from its CDN")
        }
        guard let scriptURL = environment["JUSTSDK_NETWORK_SCRIPT_URL"], !scriptURL.isEmpty else {
            throw XCTSkip("set JUSTSDK_NETWORK_SCRIPT_URL to the URL of the analytics SDK to load")
        }
        let host = makeHost()
        defer { host.closeAll() }
        let recorder = Recorder()
        var scripts: [WebSDKScript] = []
        if let setup = environment["JUSTSDK_NETWORK_SETUP"], !setup.isEmpty { scripts.append(.text(setup)) }
        scripts.append(.url(scriptURL))
        let sdk = try await host.load(scripts, page: "https://app.example.com/home") { sdk in
            sdk.onEvent = { recorder.add($0) }
            sdk.requestHandler = { request in
                request.kind == .script ? .proceed : .respond(.noContent)
            }
        }
        await recorder.wait(30) { _ in recorder.requests.contains { $0.kind == .script && $0.url == scriptURL } }
        if let expression = environment["JUSTSDK_NETWORK_EVAL"], !expression.isEmpty {
            _ = try await sdk.evaluate(expression)
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)      // let the SDK send what it queued
        print("analytics SDK requests answered locally:", recorder.requests.filter { $0.kind != .script }.map(\.url))
        XCTAssertTrue(recorder.errors.isEmpty, "\(recorder.errors)")
    }
}
