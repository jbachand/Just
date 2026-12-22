import XCTest
@testable import Just

final class DocumentHitTestTests: XCTestCase {
    func testWrapsHitsInPaintOrderAndRetargetsShadowTree() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let document = FakeNode.document()
        let html = document.kids[0]
        let body = html.kids[1]
        let under = document.el("div")
        let host = document.el("article")
        body.justInsertChild(under, before: nil)
        body.justInsertChild(host, before: nil)
        let shadow = FakeNode(.documentFragment)
        defer { withExtendedLifetime(shadow) {} }
        shadow.shadowHost = host
        let button = document.el("button")
        shadow.justInsertChild(button, before: nil)
        let detached = document.el("aside")
        let foreign = FakeNode.document()
        let text = document.justCreateText("text")!
        body.justInsertChild(text, before: nil)
        context.attachDocument(document)
        var requests: [(Double, Double)] = []
        context.documentHitTest = { x, y in
            requests.append((x, y))
            return [text, foreign.kids[0], button, host, detached, under, body]
        }
        check(context, """
            const topHit = document.querySelector('article');
            const under = document.querySelector('div');
            const hits = document.elementsFromPoint(15.25, 4.5);
            Array.isArray(hits) && hits.length === 4 && hits[0] === topHit && hits[1] === under &&
                hits[2] === document.body && hits[3] === document.documentElement &&
                document.elementFromPoint('15.25', 4.5) === topHit
            """)
        XCTAssertEqual(requests.map(\.0), [15.25, 15.25])
        XCTAssertEqual(requests.map(\.1), [4.5, 4.5])
    }

    func testViewportAvailabilityFallbackAndWebIDLArguments() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let document = FakeNode.document()
        context.attachDocument(document)
        let detachedDocument = FakeNode.document()
        let value = context.wrap(detachedDocument)
        context.set(context.global, "detachedDocument", value)
        check(context, "document.elementFromPoint(0, 0) === null && document.elementsFromPoint(0, 0).length === 0")
        var requests = 0
        context.documentHitTest = { x, _ in
            requests += 1
            return x > 240 ? nil : []
        }
        check(context, """
            const invalidArguments = [NaN, Infinity, -Infinity].every(x => {
                try { document.elementsFromPoint(x, 0); return false; }
                catch (error) { return error instanceof TypeError; }
            });
            invalidArguments &&
                document.elementFromPoint(-0.01, 0) === null &&
                document.elementsFromPoint(0, -1).length === 0 &&
                detachedDocument.elementFromPoint(0, 0) === null &&
                detachedDocument.elementsFromPoint(0, 0).length === 0 &&
                document.elementFromPoint(241, 0) === null &&
                document.elementsFromPoint(241, 0).length === 0 &&
                document.elementFromPoint(240, 0) === document.documentElement &&
                document.elementsFromPoint(240, 0)[0] === document.documentElement
            """)
        XCTAssertEqual(requests, 4)
    }

    private func check(_ context: JustContext, _ source: String, line: UInt = #line) {
        let value = context.eval(source: source, filename: "document-hit-test.js")
        defer { context.release(value) }
        if value.isException {
            let exception = context.takeException()
            defer { context.release(exception) }
            XCTFail(context.errorText(exception) ?? "Hit-test script threw", line: line)
            return
        }
        XCTAssertTrue(context.toBool(value), line: line)
    }
}
