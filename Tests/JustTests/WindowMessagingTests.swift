import XCTest
@testable import Just

private final class MessageFrameHost: JustFrameHost {
    weak var active: JustContext?
    let element: FakeNode

    init(element: FakeNode) { self.element = element }

    func sameOriginContext(for element: any JustHostNode) -> JustContext? {
        self.element === element ? active : nil
    }
}

final class WindowMessagingTests: XCTestCase {
    private var runtime: JustRuntime!
    private var parent: JustContext!
    private var document: FakeNode!
    private var frame: FakeNode!
    private var host: MessageFrameHost!

    override func setUp() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        parent = runtime.newContext()
        document = FakeNode.document()
        parent.attachDocument(document)
        parent.window.url = document.documentURL
        frame = document.el("iframe")
        document.kids[0].kids[1].justInsertChild(frame, before: nil)
        host = MessageFrameHost(element: frame)
        parent.frameHost = host
    }

    override func tearDown() {
        parent = nil
        runtime.teardown()
        runtime = nil
    }

    private func frameContext(url: String = "about:srcdoc", inheritsOrigin: Bool = true) -> JustContext {
        let context = parent.newRealm()
        let childDocument = FakeNode.document()
        childDocument.documentURL = url
        context.configureSameOriginFrame(parent: parent, element: frame, url: url,
                                         baseURL: document.documentURL, inheritsOrigin: inheritsOrigin)
        context.attachDocument(childDocument)
        host.active = context
        return context
    }

    @discardableResult private func run(_ source: String, in context: JustContext? = nil,
                                        file: StaticString = #filePath, line: UInt = #line) -> String {
        let context = context ?? parent!
        let value = context.eval(source: source, filename: "window-messaging.js")
        if value.isException {
            XCTFail("JavaScript threw: \(justExceptionText(runtime.heap))", file: file, line: line)
            return "<exception>"
        }
        defer { context.release(value) }
        return context.string(of: value) ?? ""
    }

    func testAsyncSelfPostWithCloneAndTargetOrigin() {
        XCTAssertEqual(run("""
            window.seen = [];
            onmessage = e => seen.push([e.data.label, e.origin, e.source === window,
                e.target === window, e.isTrusted, e instanceof MessageEvent, e.data === e.data.self].join('|'));
            const graph = {label: 'original'};
            graph.self = graph;
            window.postMessage(graph);
            graph.label = 'changed';
            window.postMessage({label: 'positional'}, 'https://example.test:443/unused');
            window.postMessage({label: 'options'}, {targetOrigin: 'https://example.test'});
            window.postMessage({label: 'wildcard'}, '*');
            window.postMessage({label: 'foreign'}, 'https://other.test');
            window.postMessage({label: 'opaque'}, 'data:text/plain,opaque');
            String(seen.length)
            """), "0")
        runtime.runLoop()
        XCTAssertEqual(run("seen.join(',')"), [
            "original|https://example.test|true|true|true|true|true",
            "positional|https://example.test|true|true|true|true|false",
            "options|https://example.test|true|true|true|true|false",
            "wildcard|https://example.test|true|true|true|true|false",
        ].joined(separator: ","))
        XCTAssertEqual(run("""
            (() => {
                const tests = [
                    () => window.postMessage('message', 'invalid'),
                    () => window.postMessage(() => {}, '*'),
                    () => window.postMessage('message', {targetOrigin: '/relative'}),
                ];
                return tests.map(test => { try { test(); return 'none' } catch (e) { return e.name } }).join(',');
            })()
            """), "SyntaxError,DataCloneError,SyntaxError")
    }

    func testTransfer() {
        XCTAssertEqual(run("""
            const channel = new MessageChannel();
            const payload = new Uint8Array([47, 91]);
            const discarded = new ArrayBuffer(4);
            window.report = [];
            window.onmessage = e => {
                report.push(e.data[1], e.ports.length, e.ports[0] instanceof MessagePort);
                e.ports[0].postMessage('across');
            };
            channel.port1.onmessage = e => report.push(e.data);
            window.postMessage(payload, {transfer: [payload.buffer, channel.port2]});
            window.postMessage(discarded, 'https://other.test', [discarded]);
            String(payload.byteLength) + '|' + String(discarded.byteLength)
            """), "0|0")
        runtime.runLoop()
        XCTAssertEqual(run("report.join('|')"), "91|1|true|across")
    }

    func testSameOriginFrameUsesActualSenderAndInheritsOrigin() {
        let child = frameContext()
        run("""
            const frameWindow = document.querySelector('iframe').contentWindow;
            let result = 'waiting';
            onmessage = event => {
                result = [event.data, event.source === frameWindow, event.origin, event.isTrusted].join('|');
            };
            """)
        run("""
            onmessage = function(event) {
                const proof = [event.data, event.source === parent, event.origin, event.target === window].join('/');
                event.source.postMessage(proof, {targetOrigin: event.origin});
            };
            """, in: child)
        XCTAssertEqual(run("frameWindow.postMessage('parent', '/'); result"), "waiting")
        runtime.runLoop()
        XCTAssertEqual(run("result"), "parent/true/https://example.test/true|true|https://example.test|true")
    }

    func testTargetOriginAcrossOriginsAndStaleRecipientsAndSenders() {
        let foreign = frameContext(url: "https://other.test/frame", inheritsOrigin: false)
        run("window.seen = []; onmessage = event => seen.push(event.data)", in: foreign)
        run("""
            let stale = document.querySelector('iframe').contentWindow;
            window.seen = [];
            onmessage = event => seen.push(event.data);
            stale.postMessage('any origin', '*');
            stale.postMessage('its origin', 'https://other.test');
            stale.postMessage('another origin', 'https://example.test');
            """)
        // HTML 9.3.3: only the target origin decides; a mismatch is dropped without an error.
        run("parent.postMessage('any origin', '*'); parent.postMessage('another origin', 'https://other.test')", in: foreign)
        runtime.runLoop()
        XCTAssertEqual(run("seen.join()", in: foreign), "any origin,its origin")
        XCTAssertEqual(run("seen.join()"), "any origin")
        run("seen = []")
        foreign.retireFrameDocument()

        let same = frameContext()
        run("window.seen = []; onmessage = event => seen.push(event.data)", in: same)
        run("stale = document.querySelector('iframe').contentWindow; stale.postMessage('queued before removal', '*')")
        run("parent.postMessage('queued before retirement', '*')", in: same)
        host.active = nil
        runtime.runLoop()
        XCTAssertEqual(run("String(seen.length)", in: same), "0")
        XCTAssertEqual(run("String(seen.length)"), "0")

        host.active = same
        run("stale.postMessage('queued before retirement', '*')")
        same.retireFrameDocument()
        runtime.runLoop()
        XCTAssertEqual(run("String(seen.length)", in: same), "0")
    }
}
