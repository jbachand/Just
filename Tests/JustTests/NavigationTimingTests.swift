import XCTest
@testable import Just

final class NavigationTimingTests: XCTestCase {
    private func evaluate(_ source: String, in context: JustContext) -> String? {
        let value = context.eval(source: source, filename: "navigation-timing.js")
        defer { context.release(value) }
        return context.string(of: value)
    }

    func testLegacyTimingReadsMeasuredMilestonesLive() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        var marks: [JustNavigationTimingPhase: Double] = [.fetchStart: 1_790_000_000_010.9]
        context.configureNavigationTiming(start: 1_790_000_000_000.75) { marks[$0] }
        XCTAssertEqual(evaluate("""
            const timing = performance.timing;
            [timing === performance.timing, timing instanceof PerformanceTiming,
             performance.timeOrigin, timing.navigationStart, timing.fetchStart,
             timing.loadEventEnd].join(',')
            """, in: context), "true,true,1790000000000,1790000000000,1790000000010,0")
        marks[.loadEventEnd] = 1_790_000_000_750.2
        XCTAssertEqual(evaluate("""
            [timing === performance.timing, timing.loadEventEnd,
             timing.toJSON().loadEventEnd, timing.toJSON().responseStart].join(',')
            """, in: context), "true,1790000000750,1790000000750,0")
    }

    func testLegacyTimingIsWindowOnlyAndDoesNotInventMarks() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .worker
        let workerRuntime = JustRuntime(options: options)
        defer { workerRuntime.teardown() }
        let worker = workerRuntime.newContext()
        XCTAssertEqual(evaluate("""
            [typeof PerformanceTiming, 'timing' in performance,
             Object.hasOwn(XMLHttpRequest.prototype, 'responseXML'), typeof AbortSignal.timeout].join(',')
            """, in: worker), "undefined,false,false,function")

        options.globalScope = .window
        let windowRuntime = JustRuntime(options: options)
        defer { windowRuntime.teardown() }
        let window = windowRuntime.newContext()
        XCTAssertEqual(evaluate("""
            [performance.timing.navigationStart, performance.timing.fetchStart,
             Object.hasOwn(XMLHttpRequest.prototype, 'responseXML'), typeof AbortSignal.timeout].join(',')
            """, in: window), "0,0,true,function")
    }

    func testModernTypedEntryReadsTheSameLiveDocumentTimeline() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        var snapshot = JustNavigationTimingSnapshot(
            name: "https://example.test/live", type: .reload, nextHopProtocol: "h2",
            redirectCount: 1, transferSize: 1240, encodedBodySize: 1000, decodedBodySize: 3900,
            milestones: [.redirectStart: 2, .redirectEnd: 5, .fetchStart: 5, .connectStart: 10,
                         .secureConnectionStart: 12, .requestStart: 19, .responseStart: 27.5, .responseEnd: 35])
        context.configureNavigationTiming(start: 1_790_000_000_000.75, snapshot: { snapshot })
        XCTAssertEqual(evaluate("""
            const n = performance.getEntriesByType("navigation")[0];
            const mark = performance.mark("at-start", {startTime: 0, detail: 42});
            const ts = performance.getEntries().map(e => e.entryType).join("/");
            [n instanceof PerformanceNavigationTiming, n instanceof PerformanceResourceTiming, n instanceof PerformanceEntry,
             n === performance.getEntriesByName("https://example.test/live")[0],
             n === performance.getEntriesByName(n.name, "navigation")[0],
             performance.getEntriesByName(n.name, "resource").length, ts,
             n.startTime, n.duration, n.initiatorType, n.type, n.nextHopProtocol, n.redirectCount,
             n.redirectStart, n.redirectEnd, n.responseStart, n.responseEnd, n.transferSize,
             n.encodedBodySize, n.decodedBodySize, n.workerStart, Object.isFrozen(n.serverTiming),
             n.serverTiming.length, mark.detail].join("|")
            """, in: context),
            "true|true|true|true|true|0|navigation/mark|0|0|navigation|reload|h2|1|2|5|27.5|35|1240|1000|3900|0|true|0|42")
        snapshot.milestones[.domInteractive] = 65
        snapshot.milestones[.domContentLoadedEventStart] = 80
        snapshot.milestones[.domContentLoadedEventEnd] = 85
        snapshot.milestones[.domComplete] = 100
        snapshot.milestones[.loadEventStart] = 101
        snapshot.milestones[.loadEventEnd] = 106.25
        context.navigationTimingDidFinish()
        XCTAssertEqual(evaluate("""
            const json = n.toJSON();
            const resource = PerformanceResourceTiming.prototype.toJSON.call(n);
            const base = PerformanceEntry.prototype.toJSON.call(n);
            performance.clearResourceTimings();
            performance.measure("sample", {start: 65, end: 80});
            [n === performance.getEntries()[0], n.duration, n.domInteractive, n.domContentLoadedEventStart,
             n.domContentLoadedEventEnd, n.domComplete, n.loadEventStart, n.loadEventEnd, json.duration,
             json.type, json.connectStart, json.secureConnectionStart, json.nextHopProtocol,
             json.serverTiming.length, !("domComplete" in resource), resource.responseStart,
             Object.keys(base).join(","), performance.timing.loadEventEnd, performance.getEntriesByType("resource").length,
             performance.getEntriesByType("measure")[0].duration].join("|")
            """, in: context),
            "true|106.25|65|80|85|100|101|106.25|106.25|reload|10|12|h2|0|true|27.5|name,entryType,startTime,duration|1790000000107|0|15")
    }

    func testNavigationObserverBuffersAndDeliversLoadOnlyOnce() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        var snapshot = JustNavigationTimingSnapshot(name: "https://example.test/")
        context.configureNavigationTiming(start: 1_790_000_000_000, snapshot: { snapshot })
        XCTAssertEqual(evaluate("""
            const entry = performance.getEntriesByType("navigation")[0];
            const pre = [], single = [], multiple = [], late = [], future = [];
            function collect(target) {
                return new PerformanceObserver((list) => {
                    const nav = list.getEntriesByType("navigation")[0];
                    target.push([nav === entry, nav.duration].join(":"));
                });
            }
            const early = collect(pre);
            early.observe({type: "navigation", buffered: true});
            early.observe({type: "navigation", buffered: true});
            collect(single).observe({type: "navigation"});
            collect(multiple).observe({entryTypes: ["navigation"]});
            [pre.length, single.length, multiple.length].join("|")
            """, in: context), "0|0|0")
        context.navigationTimingDidFinish()   // no loadEventEnd yet
        runtime.runLoop()
        XCTAssertEqual(evaluate("[pre.join(), single.join(), multiple.join()].join('|')", in: context), "true:0||")

        snapshot.milestones[.loadEventEnd] = 41
        context.navigationTimingDidFinish()
        context.navigationTimingDidFinish()
        runtime.runLoop()
        XCTAssertEqual(evaluate("""
            const final = collect(late);
            final.observe({type: "navigation", buffered: true});
            final.observe({type: "navigation", buffered: true});
            collect(future).observe({type: "navigation"});
            [pre.join(), single.join(), multiple.join(), late.length, future.length].join("|")
            """, in: context), "true:0|true:41|true:41|0|0")
        runtime.runLoop()
        XCTAssertEqual(evaluate("[late.join(), future.join(), entry.duration].join('|')", in: context), "true:41||41")
    }

    func testNoDocumentEntryInWorkerOrUnconfiguredWindow() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .worker
        let workerRuntime = JustRuntime(options: options)
        defer { workerRuntime.teardown() }
        let worker = workerRuntime.newContext()
        worker.configureNavigationTiming(start: 1_790_000_000_000) {
            XCTFail("workers have no document timing reader")
            return JustNavigationTimingSnapshot(name: "https://example.test/")
        }
        worker.navigationTimingDidFinish()
        XCTAssertEqual(evaluate("""
            performance.mark("worker");
            [typeof PerformanceNavigationTiming, typeof PerformanceResourceTiming,
             PerformanceObserver.supportedEntryTypes.includes("navigation"),
             performance.getEntries().map(e => e.entryType).join("/")].join("|")
            """, in: worker), "undefined|function|false|mark")

        options.globalScope = .window
        let windowRuntime = JustRuntime(options: options)
        defer { windowRuntime.teardown() }
        let window = windowRuntime.newContext()
        window.navigationTimingDidFinish()
        XCTAssertEqual(evaluate("""
            const record = performance.mark("only-mark");
            [typeof PerformanceNavigationTiming, performance.getEntriesByType("navigation").length,
             performance.getEntries()[0] === record].join("|")
            """, in: window), "function|0|true")
    }

    func testHiddenOrInvalidTimingMilestonesAreZero() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.configureNavigationTiming(start: 1_790_000_000_000) {
            JustNavigationTimingSnapshot(name: "https://example.test/", redirectCount: 0,
                milestones: [.redirectStart: 5, .redirectEnd: 9, .responseEnd: .infinity, .connectEnd: -1])
        }
        XCTAssertEqual(evaluate("""
            const nav = performance.getEntriesByType("navigation")[0];
            [nav.redirectStart, nav.redirectEnd, nav.responseEnd, nav.connectEnd,
             nav.unloadEventStart, nav.unloadEventEnd, performance.timing.redirectEnd].join("|")
            """, in: context), "0|0|0|0|0|0|0")
    }


    func testCompletingAnUnobservedNavigationKeepsTheEntryLazy() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        var snapshotReads = 0
        context.configureNavigationTiming(start: 1_790_000_000_000) {
            snapshotReads += 1
            return JustNavigationTimingSnapshot(name: "https://example.test/", milestones: [.loadEventEnd: 35])
        }
        context.navigationTimingDidFinish()
        XCTAssertEqual(snapshotReads, 1)
        XCTAssertEqual(evaluate("""
            const observed = [];
            new PerformanceObserver(list => observed.push(list.getEntries().length)).observe({type: "navigation"});
            String(performance.getEntriesByType("navigation").length)
            """, in: context), "1")
        context.navigationTimingDidFinish()
        runtime.runLoop()
        XCTAssertEqual(evaluate("String(observed.length)", in: context), "0")
    }

    /// A window with a document but no host timeline still lists one navigation entry (WebKit always has it).
    func testDocumentWithoutHostTimelineHasFallbackEntry() {
        let page = PageHarness()
        let r = page.check("""
            const list = performance.getEntriesByType("navigation"), n = list[0];
            list.length === 1 && n instanceof PerformanceNavigationTiming && n.entryType === "navigation"
                && n.name === document.URL && n.type === "navigate" && n.startTime === 0 && n.responseStart === 0
                && performance.getEntries()[0] === n && performance.getEntriesByName(n.name)[0] === n
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
