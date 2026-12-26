// ProfileTests — HOST-03. Feature profiles (`JustOptions.features`, API/Profiles.swift): which web-surface families
// `justInstallWebSurface` puts on a realm's global, the profile ladder, env parsing, per-realm application, and the
// fresh-realm cost of each profile (HOST-05's bench/just/weight.sh measures the release numbers).

import XCTest
@testable import Just

final class ProfileTests: XCTestCase {
    private func withRuntime(_ f: JustWebFeatures, scope: JustGlobalScope = .window, disabled: Set<String> = [],
                             _ body: (JustRuntime, JustContext) -> Void) {
        var o = JustOptions(); o.globalScope = scope; o.features = f; o.disabledFeatures = disabled
        let rt = JustRuntime(options: o)
        let ctx = rt.newContext()
        body(rt, ctx)
        rt.teardown()
    }
    private func run(_ ctx: JustContext, _ rt: JustRuntime, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        defer { justFree(rt.heap, v) }
        if v.isException { let e = justTakeException(rt.heap); defer { justFree(rt.heap, e) }; return "throw " + justErrorText(rt.heap, e) }
        return ctx.string(of: v) ?? "?"
    }
    private func types(_ ctx: JustContext, _ rt: JustRuntime, _ names: [String]) -> String {
        run(ctx, rt, "[" + names.map { n in   // localStorage's getter throws SecurityError without an origin: test presence
            n == "localStorage" ? "(Object.getOwnPropertyDescriptor(globalThis, 'localStorage') ? 'object' : 'undefined')"
                                : "typeof globalThis.\(n)" }.joined(separator: ",") + "].join()")
    }

    private let probe = ["DOMException", "console", "EventTarget", "URL", "TextEncoder", "AbortController", "atob",
                         "Headers", "Response", "Blob", "Storage", "localStorage", "Location", "Navigator", "MouseEvent",
                         "Node", "Element"]

    /// Every interface of the merged table has a family on purpose (a new package adds its names to Profiles.swift).
    func testEveryInterfaceClassified() {
        let core: Set<String> = ["TextDecoder", "TextEncoder", "EventTarget", "Event", "CustomEvent", "AbortController",
                                 "AbortSignal", "MessageChannel", "MessagePort", "MessageEvent", "BroadcastChannel",
                                 "Performance", "PerformanceTiming", "PerformanceEntry", "PerformanceMark", "PerformanceMeasure",
                                 "PerformanceResourceTiming", "PerformanceNavigationTiming", "PerformancePaintTiming",
                                 "PerformanceObserver", "PerformanceObserverEntryList", "Crypto", "CryptoKey",
                                 "SubtleCrypto", "URL", "URLSearchParams", "DOMException", "console",
                                 "Worker", "WorkerGlobalScope", "DedicatedWorkerGlobalScope", "WorkerLocation",
                                 "WorkerNavigator", "ErrorEvent", "PromiseRejectionEvent"]
        for i in justIDLTable_Web.interfaces {
            let n = i.name.description
            if justWebFamily(of: n) == .core { XCTAssertTrue(core.contains(n), "\(n) falls to core by default: classify it in API/Profiles.swift") }
        }
        XCTAssertEqual(justWebFamily(of: "HTMLDivElement"), .dom)
        XCTAssertEqual(justWebFamily(of: "IDBDatabase"), .idb)
        XCTAssertEqual(justWebFamily(of: "WebSocket"), .net)
    }

    func testLadderAndParsing() {
        XCTAssertEqual(JustWebProfile.core.features, .core)
        XCTAssertEqual(JustWebProfile.storage.features, [.core, .fetch, .storage])
        XCTAssertEqual(JustWebProfile.modules.features, .all)
        XCTAssertEqual(JustWebFeatures(list: "core, fetch ,dom-lite"), [.core, .fetch, .domLite])
        XCTAssertEqual(JustWebFeatures(list: "all"), .all)
        XCTAssertNil(JustWebFeatures(list: "core,bogus"))
        XCTAssertEqual(JustOptions().applyingEnvironment(["JUST_PROFILE": "fetch"]).features, [.core, .fetch])
        XCTAssertEqual(JustOptions().applyingEnvironment(["JUST_PROFILE": "dom-lite"]).features, JustWebProfile.domLite.features)
        XCTAssertEqual(JustOptions().applyingEnvironment(["JUST_FEATURES": "storage"]).features, .storage)
        XCTAssertEqual(JustOptions().applyingEnvironment(["JUST_PROFILE": "nope"]).features, .all)
        var o = JustOptions(); o.features = .storage; o.disabledFeatures = ["fetch"]
        XCTAssertEqual(o.effectiveWebFeatures, [.core, .storage])      // core always
        o.features = .all; o.disabledFeatures = ["dom", "idb"]
        XCTAssertEqual(o.effectiveWebFeatures, JustWebFeatures.all.subtracting([.dom, .idb]))
    }

    func testDefaultIsEverything() {
        withRuntime(.all) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, probe), Array(repeating: "function", count: 17).enumerated()
                .map { [1, 11].contains($0.offset) ? "object" : $0.element }.joined(separator: ","))
        }
    }

    func testCoreOnly() {
        withRuntime(.core) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, probe),
                           "function,object,function,function,function,function,function,undefined,undefined,undefined,undefined,undefined,undefined,undefined,undefined,undefined,undefined")
            XCTAssertEqual(run(ctx, rt, "new URL('https://a.b/c').pathname"), "/c")
            XCTAssertEqual(run(ctx, rt, "Object.getPrototypeOf(globalThis) === Object.prototype"), "true")   // no Window
            XCTAssertEqual(run(ctx, rt, "'Headers' in globalThis || 'Node' in globalThis || 'localStorage' in globalThis"), "false")
        }
    }

    /// fetch() and sendBeacon follow the fetch family; structuredClone is core (HTML §2.7).
    func testFetchAndCloneGating() {
        withRuntime(.core) { rt, ctx in
            XCTAssertEqual(run(ctx, rt, "typeof fetch + ',' + typeof structuredClone"), "undefined,function")
            XCTAssertEqual(run(ctx, rt, "JSON.stringify(structuredClone({a:[1]}))"), "{\"a\":[1]}")
        }
        withRuntime(JustWebProfile.fetch.features) { rt, ctx in
            XCTAssertEqual(run(ctx, rt, "typeof fetch + ',' + typeof structuredClone"), "function,function")
        }
        withRuntime([.core, .domLite]) { rt, ctx in
            XCTAssertEqual(run(ctx, rt, "typeof fetch + ',' + typeof navigator + ',' + typeof navigator.sendBeacon"), "undefined,object,undefined")
        }
        withRuntime([.core, .fetch, .domLite]) { rt, ctx in
            XCTAssertEqual(run(ctx, rt, "typeof fetch + ',' + typeof navigator.sendBeacon"), "function,function")
        }
        withRuntime(.all) { rt, ctx in
            XCTAssertEqual(run(ctx, rt, "typeof fetch + ',' + typeof navigator.sendBeacon"), "function,function")
        }
    }

    func testStreamsFollowFetchProfile() {
        let streams = ["ReadableStream", "ReadableStreamBYOBReader", "WritableStream", "TransformStream",
                       "TextEncoderStream", "TextDecoderStream", "ByteLengthQueuingStrategy"]
        withRuntime(.core) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, streams), Array(repeating: "undefined", count: streams.count).joined(separator: ","))
            XCTAssertEqual(types(ctx, rt, ["TextEncoder", "TextDecoder"]), "function,function")
        }
        withRuntime(JustWebProfile.fetch.features) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, streams), Array(repeating: "function", count: streams.count).joined(separator: ","))
            XCTAssertEqual(run(ctx, rt, """
                const stream = new TextEncoderStream();
                (stream.readable instanceof ReadableStream) && (stream.writable instanceof WritableStream)
                """), "true")
        }
    }

    func testLadderSteps() {
        withRuntime(JustWebProfile.fetch.features) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["Headers", "Response", "Storage", "localStorage", "Location"]), "function,function,undefined,undefined,undefined")
            XCTAssertEqual(run(ctx, rt, "new Response('hi').status"), "200")
        }
        withRuntime(JustWebProfile.storage.features) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["Storage", "StorageEvent", "Location", "Node"]), "function,function,undefined,undefined")
        }
        withRuntime(JustWebProfile.domLite.features) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["Location", "Navigator", "MouseEvent", "Window", "Node", "Element"]),
                           "function,function,function,function,undefined,undefined")
            XCTAssertEqual(run(ctx, rt, "globalThis instanceof Window"), "true")
        }
        withRuntime(JustWebProfile.dom.features) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["Node", "Element", "Text"]), "function,function,function")
        }
    }

    /// Arbitrary sets: dom without dom-lite keeps the node interfaces, the global is not a Window.
    func testFreeCombination() {
        withRuntime([.core, .dom]) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["Node", "Window", "Headers"]), "function,undefined,undefined")
        }
        withRuntime(.all, disabled: ["storage"]) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["Storage", "localStorage", "Headers"]), "undefined,undefined,function")
        }
    }

    func testWorkerScopeAndNewRealm() {
        withRuntime(.core, scope: .worker) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["URL", "Headers"]), "function,undefined")
        }
        withRuntime(JustWebProfile.fetch.features) { rt, ctx in
            let r2 = ctx.newRealm()
            XCTAssertEqual(types(r2, rt, ["Headers", "Storage"]), "function,undefined")
        }
        withRuntime(.core, scope: .none) { rt, ctx in
            XCTAssertEqual(types(ctx, rt, ["URL", "console"]), "undefined,undefined")
        }
    }

    /// A smaller profile costs no more on a fresh realm (fewer lazy global entries); reported for §11b.
    func testFreshRealmCostShrinks() {
        var rows: [(String, Int, Int)] = []
        for p in JustWebProfile.allCases {
            withRuntime(p.features) { rt, _ in
                rows.append((p.rawValue, rt.stats.liveObjects, justMemoryUsed(rt.heap)))
            }
        }
        for k in 1..<rows.count { XCTAssertGreaterThanOrEqual(rows[k].2, rows[k - 1].2, "\(rows[k].0) < \(rows[k - 1].0)") }
        if ProcessInfo.processInfo.environment["JUST_PROFILE_REPORT"] == "1" {
            for r in rows { print("profile \(r.0): objects \(r.1) bytes \(r.2)") }
        }
    }
}
