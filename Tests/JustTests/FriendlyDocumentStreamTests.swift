import XCTest
@testable import Just

final class FriendlyDocumentStreamTests: XCTestCase {
    private final class Host: JustFrameHost {
        let frame: FakeNode
        var active: JustContext?
        var opened = false
        var written = ""
        var sourceURL: String?
        var closes = 0
        init(frame: FakeNode) { self.frame = frame }
        func sameOriginContext(for element: any JustHostNode) -> JustContext? { element === frame ? active : nil }
        func beginDocumentStream(_ document: any JustHostNode, in context: JustContext, entryURL: String) -> Bool {
            guard active === context else { return false }
            opened = true
            sourceURL = entryURL
            return true
        }
        func writeDocumentStream(_ text: String, document: any JustHostNode, in context: JustContext,
                                 atInsertionPoint: Bool) -> Bool {
            guard active === context, opened else { return false }
            written += text
            return true
        }
        func endDocumentStream(_ document: any JustHostNode, in context: JustContext) -> Bool {
            guard active === context else { return false }
            if opened { closes += 1; opened = false }
            return true
        }
    }

    func testReopensSameActiveDocumentCancellingOldHandlersAndScripts() {
        var config = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        config.globalScope = .window
        let runtime = JustRuntime(options: config)
        defer { runtime.teardown() }
        let top = runtime.newContext()
        let child = top.newRealm()
        let page = FakeNode.document()
        let childPage = FakeNode.document()
        childPage.documentURL = "https://example.test/frame"
        let iframe = page.el("iframe")
        page.kids[0].kids[1].justInsertChild(iframe, before: nil)
        top.attachDocument(page)
        let host = Host(frame: iframe)
        top.frameHost = host
        host.active = child
        child.configureSameOriginFrame(parent: top, element: iframe, url: "https://example.test/frame",
                                       baseURL: "https://example.test/frame", inheritsOrigin: false)
        child.attachDocument(childPage)
        child.scriptingEnabled = true
        var oldScript: ((JustScriptFetchResult) -> Void)?
        child.scriptLoader = { _, completion in oldScript = completion }

        XCTAssertEqual(evaluate(top, """
            let errors = [];
            const frame = document.querySelector('iframe');
            const d = frame.contentDocument, w = frame.contentWindow, old = d.body;
            old.addEventListener('test', () => errors.push('node'));
            old.onclick = () => errors.push('handler');
            w.addEventListener('test', () => errors.push('window'));
            d.addEventListener('test', () => errors.push('document'));
            const oldScript = d.createElement('script');
            oldScript.src = 'https://example.test/old.js';
            old.appendChild(oldScript);
            const opened = d.open();
            old.dispatchEvent(new w.Event('test'));
            old.dispatchEvent(new w.Event('click'));
            d.dispatchEvent(new w.Event('test'));
            w.dispatchEvent(new w.Event('test'));
            d.write('a', 'b');
            d.writeln('c');
            d.close();
            [opened === d, frame.contentDocument === d, d.readyState, d.childNodes.length, errors.join(',')].join('|')
            """), "true|true|loading|0|")
        XCTAssertEqual(host.written, "abc\n")
        XCTAssertEqual(host.closes, 1)
        XCTAssertEqual(host.sourceURL, page.documentURL)
        XCTAssertNotNil(oldScript)
        oldScript?(.success(source: "window.oldScriptRan = true"))
        runtime.drainTasks()
        XCTAssertEqual(evaluate(child, "typeof window.oldScriptRan"), "undefined")
    }

    func testUnsupportedSurfaceAndXMLReportRatherThanPretendToOpen() {
        var config = JustOptions()
        config.globalScope = .window
        let runtime = JustRuntime(options: config)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let page = FakeNode.document()
        context.attachDocument(page)
        XCTAssertEqual(evaluate(context, "try { document.open(); } catch (e) { e.name; }"), "NotSupportedError")
        XCTAssertEqual(evaluate(context, "try { document.close(); } catch (e) { e.name; }"), "NotSupportedError")
        XCTAssertEqual(evaluate(context, "try { document.open('/other', '_blank', ''); } catch (e) { e.name; }"), "NotSupportedError")
        page.contentType = "text/xml"
        XCTAssertEqual(evaluate(context, "try { document.open(); } catch (e) { e.name; }"), "InvalidStateError")
        XCTAssertEqual(evaluate(context, "try { document.close(); } catch (e) { e.name; }"), "InvalidStateError")
    }

    private func evaluate(_ context: JustContext, _ source: String) -> String {
        let result = context.eval(source: source, filename: "stream.test")
        defer { context.release(result) }
        if context.hasException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "exception")
            return ""
        }
        return context.string(of: result) ?? ""
    }
}
