// DocSamplesSDKTests.swift — the JustSDK code samples in README.md, GETTING_STARTED.md and API.md, compiled and run.
//
// Each test holds one sample between `// sample: <name>` and `// end sample` and asserts the output the document
// states. The samples use the public API only. `print` is shadowed by a recorder. Nothing leaves the machine: the
// one request a sample makes is answered by its own `requestHandler`.
//
// When a sample changes, change it here and in the document together.

import Foundation
import XCTest
import JustSDK
import Just

/// Stands in for Swift's `print` inside the samples (called from several threads).
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func callAsFunction(_ items: Any...) {
        let line = items.map { "\($0)" }.joined(separator: " ")
        lock.lock(); stored.append(line); lock.unlock()
    }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    func wait(for line: String, seconds: Double = 5) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !all.contains(line) { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
}

final class DocSamplesSDKTests: XCTestCase {

    func testSDKQuickstart() async throws {
        let print = Lines()
        // sample: sdk-quickstart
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
        // end sample
        await print.wait(for: "console: tracking checkout")
        host.closeAll()
        XCTAssertEqual(Set(print.all), [
            "console: tracking checkout",
            "POST https://collect.example.net/v1/track {\"event\":\"checkout\",\"props\":{\"total\":42}}",
            "204",
            "true true",
        ])
        for browser in ["Safari", "Chrome", "AppleWebKit", "Gecko", "Firefox"] {
            XCTAssertFalse(host.userAgent.contains(browser), host.userAgent)
        }
    }

    func testSDKPrecompiled() async throws {
        let print = Lines()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("justsdk-doc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceFile = directory.appendingPathComponent("sdk.js")
        let bytecodeFile = directory.appendingPathComponent("sdk.justbc")
        // sample: sdk-precompiled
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
        // end sample
        XCTAssertEqual(print.all, ["5 true"])
    }
}
