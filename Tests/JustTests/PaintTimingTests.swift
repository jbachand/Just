import XCTest
@testable import Just

final class PaintTimingTests: XCTestCase {
    private func evaluate(_ source: String, in context: JustContext) -> String? {
        let value = context.eval(source: source, filename: "paint-timing.js")
        defer { context.release(value) }
        return context.string(of: value)
    }

    private func windowRuntime() -> JustRuntime {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        return JustRuntime(options: options)
    }

    func testFirstContentfulPaintEntry() {
        let runtime = windowRuntime()
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.timeOrigin = 1_790_000_000_000
        XCTAssertEqual(evaluate("""
            globalThis.seen = [];
            new PerformanceObserver(l => seen.push(l.getEntries().map(e => e.name + "@" + e.startTime).join())).observe({type: "paint"});
            [typeof PerformancePaintTiming, performance.getEntriesByType("paint").length].join("|")
            """, in: context), "function|0")
        context.recordPaintTiming(epochMilliseconds: 1_790_000_000_052.7)
        context.recordPaintTiming(epochMilliseconds: 1_790_000_000_090)   // recorded once per name
        runtime.runLoop()
        XCTAssertEqual(evaluate("""
            const p = performance.getEntriesByType("paint");
            const e = p[0];
            [p.length, e.name, e.entryType, e.startTime, e.duration, e instanceof PerformancePaintTiming,
             e instanceof PerformanceEntry, e === performance.getEntriesByName("first-contentful-paint", "paint")[0],
             performance.getEntries().map(x => x.entryType).includes("paint"), JSON.stringify(e.toJSON()), seen.join(";")].join("|")
            """, in: context),
            #"1|first-contentful-paint|paint|52|0|true|true|true|true|{"name":"first-contentful-paint","entryType":"paint","startTime":52,"duration":0}|first-contentful-paint@52"#)
    }

    func testBufferedObserverAndLazyPerformance() {
        let runtime = windowRuntime()
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.timeOrigin = 1_790_000_000_000
        context.recordPaintTiming(epochMilliseconds: 1_790_000_000_010)   // before `performance` was touched
        XCTAssertEqual(evaluate("""
            globalThis.got = [];
            new PerformanceObserver(l => got.push(l.getEntries()[0].name)).observe({type: "paint", buffered: true});
            performance.getEntriesByType("paint").map(e => e.startTime).join()
            """, in: context), "10")
        runtime.runLoop()
        XCTAssertEqual(evaluate("got.join()", in: context), "first-contentful-paint")
    }

    func testWorkerHasNoPaintTiming() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .worker
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.recordPaintTiming(epochMilliseconds: Date().timeIntervalSince1970 * 1000)
        XCTAssertEqual(evaluate("[typeof PerformancePaintTiming, performance.getEntriesByType('paint').length].join('|')", in: context),
                       "undefined|0")
    }
}
