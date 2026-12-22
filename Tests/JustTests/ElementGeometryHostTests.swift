import XCTest
@testable import Just

final class ElementGeometryHostTests: XCTestCase {
    private final class LayoutHost: JustElementGeometryHost {
        var position = (left: 12.5, top: 35.0)
        var behaviors: [JustScrollBehavior] = []
        var requests: [(left: Double?, top: Double?, relative: Bool)] = []
        var scrollTargets: [String] = []
        var scrollableBodyAxes: JustScrollableAxes = []

        func metric(_ metric: JustElementMetric, of node: any JustHostNode) -> Double {
            switch metric {
            case .offsetLeft: return 260.4
            case .offsetWidth: return 19.6
            case .clientWidth: return 100
            case .scrollWidth: return 500
            case .scrollLeft: return position.left
            case .scrollTop: return position.top
            default: return 0
            }
        }

        func offsetParent(of node: any JustHostNode) -> (any JustHostNode)? { node.justParent }

        func potentiallyScrollableBodyAxes(_ body: any JustHostNode) -> JustScrollableAxes { scrollableBodyAxes }

        func scroll(_ node: any JustHostNode, left: Double?, top: Double?, relative: Bool, behavior: JustScrollBehavior) {
            scrollTargets.append(node.justLocalName)
            behaviors.append(behavior)
            requests.append((left, top, relative))
            let x = relative ? position.left + (left ?? 0) : (left ?? position.left)
            let y = relative ? position.top + (top ?? 0) : (top ?? position.top)
            position = (x, y)
        }
    }

    func testCalendarCenteringThroughLayoutHost() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let document = FakeNode.document()
        context.attachDocument(document)
        let host = LayoutHost()
        context.elementGeometryHost = host

        let result = context.eval(source: """
            const calendar = document.createElement('div');
            const today = document.createElement('button');
            document.body.append(calendar);
            calendar.append(today);
            calendar.scrollTo({left: today.offsetLeft - (calendar.clientWidth - today.offsetWidth) / 2,
                               behavior: 'smooth'});
            const centered = [calendar.scrollLeft, calendar.scrollTop, calendar.scrollWidth];
            calendar.scrollBy({left: NaN, top: 5});
            const scrolled = [calendar.scrollLeft, calendar.scrollTop];
            calendar.scrollLeft = Infinity;
            const reset = [calendar.scrollLeft, calendar.scrollTop];
            calendar.scroll(7, 8);
            [centered, scrolled, reset, calendar.scrollLeft, calendar.scrollTop,
             today.offsetParent === calendar,
             !Object.hasOwn(Element.prototype, 'offsetWidth'),
             Object.hasOwn(Element.prototype, 'scrollTo')].join(',')
            """, filename: "calendar-scroll.js")
        defer { context.release(result) }
        XCTAssertEqual(context.string(of: result), "220,35,500,220,40,0,40,7,8,true,true,true")
        XCTAssertEqual(host.behaviors, [.smooth, .auto, .auto, .auto])
        XCTAssertEqual(host.requests.first?.left, 220)
        XCTAssertNil(host.requests.first?.top)
        XCTAssertEqual(host.requests.dropFirst().first?.relative, true)
    }

    func testDetachedElementUsesZeroGeometryAndDoesNotCallHost() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        let host = LayoutHost()
        context.elementGeometryHost = host

        let result = context.eval(source: """
            const detached = document.createElement('div');
            detached.scrollTo(100, 20);
            [detached.scrollLeft, detached.offsetWidth, detached.clientWidth, detached.offsetParent === null].join(',')
            """, filename: "detached-scroll.js")
        defer { context.release(result) }
        XCTAssertEqual(context.string(of: result), "0,0,0,true")
        XCTAssertTrue(host.requests.isEmpty)
    }

    func testScrollingElementTracksStandardsAndQuirksViewport() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let document = FakeNode.document()
        context.attachDocument(document)
        let host = LayoutHost()
        context.elementGeometryHost = host

        func check(_ source: String, _ expected: String, line: UInt = #line) {
            let result = context.eval(source: source, filename: "scrolling-element.js")
            defer { context.release(result) }
            XCTAssertEqual(context.string(of: result), expected, line: line)
        }
        check("document.scrollingElement.scrollTop = 75; [document.scrollingElement === document.documentElement, document.scrollingElement.scrollTop].join()", "true,75")
        XCTAssertEqual(host.scrollTargets, ["html"])

        document.justCompatMode = "BackCompat"
        check("document.scrollingElement.scrollTop = 125; document.documentElement.scrollTop = 200; [document.scrollingElement === document.body, document.scrollingElement.scrollTop, document.documentElement.scrollTop].join()", "true,125,0")
        XCTAssertEqual(host.scrollTargets, ["html", "html"])

        host.scrollableBodyAxes = .vertical
        check("String(document.scrollingElement === null)", "true")
        check("document.body.scrollTo(0, 25); String(document.body.scrollTop)", "25")
        XCTAssertEqual(host.scrollTargets.last, "body")
        check("document.body.remove(); String(document.scrollingElement === null)", "true")
    }
}
