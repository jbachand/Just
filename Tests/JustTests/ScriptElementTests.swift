import XCTest
@testable import Just

final class ScriptElementTests: XCTestCase {
    private var runtime: JustRuntime!
    private var context: JustContext!
    private var document: FakeNode!
    private var moduleHost: FakeModuleHost!
    private var requests: [JustScriptFetchRequest] = []
    private var replies: [String: (JustScriptFetchResult) -> Void] = [:]
    private var uncaught: [String] = []

    override func setUp() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        runtime = JustRuntime(options: options)
        context = runtime.newContext()
        document = FakeNode.document()
        context.attachDocument(document)
        context.scriptingEnabled = true
        context.scriptLoader = { [unowned self] request, completion in
            self.requests.append(request)
            self.replies[request.url] = completion
        }
        moduleHost = FakeModuleHost()
        context.installModuleLoader(host: moduleHost)
        runtime.onError = { [unowned self] exception in
            self.uncaught.append(self.context.errorText(exception) ?? "Unknown exception")
        }
        _ = run("globalThis.trace = []; ''")
    }

    override func tearDown() {
        replies = [:]
        requests = []
        uncaught = []
        runtime.teardown()
        context = nil
        runtime = nil
        moduleHost = nil
        document = nil
    }

    private func run(_ source: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let result = context.eval(source: source, filename: "https://example.test/test")
        if result.isException {
            let exception = context.takeException()
            XCTFail(context.errorText(exception) ?? "Unknown exception", file: file, line: line)
            context.release(exception)
            return ""
        }
        defer { context.release(result) }
        return context.string(of: result) ?? ""
    }

    private func assertTrace(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(run("trace.join(',')", file: file, line: line), expected, file: file, line: line)
    }

    private func parserNode(_ id: String, source: String? = nil, src: String? = nil,
                            attributes: [JustHostAttribute] = []) -> FakeNode {
        let node = document.el("script")
        node.justSetAttribute(JustHostAttribute("id", id))
        if let src { node.justSetAttribute(JustHostAttribute("src", src)) }
        for attribute in attributes { node.justSetAttribute(attribute) }
        if let source, let text = document.justCreateText(source) { node.justInsertChild(text, before: nil) }
        context.scriptCreatedByParser(node)
        document.kids[0].kids[1].justInsertChild(node, before: nil)
        return node
    }

    private func reply(_ path: String, _ result: JustScriptFetchResult,
                       file: StaticString = #filePath, line: UInt = #line) {
        let completion = replies.removeValue(forKey: "https://example.test/" + path)
        XCTAssertNotNil(completion, file: file, line: line)
        completion?(result)
    }

    func testConnectedClassicScriptsAndNestedCurrentScript() {
        _ = run("""
            const outer = document.createElement("script");
            outer.id = "outer";
            outer.text = "trace.push(document.currentScript.id); const nested = document.createElement('script');"
                + "nested.id = 'inner'; nested.text = 'trace.push(document.currentScript.id)';"
                + "document.body.appendChild(nested); trace.push(document.currentScript.id)";
            document.body.appendChild(outer);
            document.body.appendChild(outer.cloneNode(true));
            document.body.removeChild(outer);
            document.body.appendChild(outer);
            trace.push(document.currentScript === null ? "outside" : "wrong");
            """)
        assertTrace("outer,inner,outer,outside")
    }

    func testInertFragmentsAndScriptIDL() {
        let observed = run("""
            const box = document.createElement("div");
            box.innerHTML = "<script>trace.push('inert')</script>";
            document.body.appendChild(box.firstChild);
            const s = document.createElement("script");
            const wasAsync = s.async;
            s.async = false;
            s.src = "test.js";
            s.noModule = true;
            s.crossOrigin = "USE-CREDENTIALS";
            [trace.length, s instanceof HTMLScriptElement, s instanceof HTMLElement, wasAsync,
             s.async, s.src, s.hasAttribute("nomodule"), s.crossOrigin, s.fetchPriority,
             HTMLScriptElement.supports("module"), HTMLScriptElement.supports("Module")].join(",");
            """)
        XCTAssertEqual(observed, "0,true,true,true,false,https://example.test/test.js,true,use-credentials,auto,true,false")
    }

    func testParserBlockingDeferredAndAsyncOrdering() {
        let inline = parserNode("inline", source: "trace.push(document.currentScript.id)")
        let remote = parserNode("blocking", src: "blocking.js")
        let first = parserNode("first", src: "one.js", attributes: [JustHostAttribute("defer", "")])
        let second = parserNode("second", src: "two.js", attributes: [JustHostAttribute("defer", "")])
        let async = parserNode("async", src: "async.js", attributes: [JustHostAttribute("async", "")])
        XCTAssertFalse(context.parserPrepareScript(inline))
        XCTAssertTrue(context.parserPrepareScript(remote))
        XCTAssertEqual(requests.map(\.parserBlocking), [true])
        XCTAssertFalse(context.executePendingParsingBlockingScript(in: document))
        var ready = false
        context.onParsingBlockingScriptReady = { node in ready = node === remote }
        reply("blocking.js", .success(source: "trace.push(document.currentScript.id)"))
        assertTrace("inline")
        runtime.runLoop(until: .idle)
        XCTAssertTrue(ready)
        XCTAssertTrue(context.executePendingParsingBlockingScript(in: document))
        for node in [first, second, async] { XCTAssertFalse(context.parserPrepareScript(node)) }
        context.finishParsing(document) { [unowned self] in _ = self.run("trace.push('ready')") }
        reply("two.js", .success(source: "trace.push(document.currentScript.id)"))
        reply("async.js", .success(source: "trace.push(document.currentScript.id)"))
        runtime.runLoop(until: .idle)
        assertTrace("inline,blocking,async")
        XCTAssertEqual(context.pendingScriptCount(in: document), 2)
        reply("one.js", .success(source: "trace.push(document.currentScript.id)"))
        runtime.runLoop(until: .idle)
        assertTrace("inline,blocking,async,first,second,ready")
        XCTAssertEqual(context.pendingScriptCount(in: document), 0)
    }

    func testDocumentWriteKeepsParserPositionAndBlocksBeforeLaterScripts() {
        let outer = parserNode("outer", source: #"""
            trace.push('outer-start');
            document.write('<h2>first</h2>',
                '<script>trace.push("inner"); document.write("<p>nested</p>")</script>',
                '<script src="written.js"></script>',
                '<script>trace.push("after-fetch")</script>');
            document.writeln('<small>tail</small>');
            trace.push('outer-end');
            """#)
        let next = parserNode("next", source: "trace.push('next')")
        _ = run("document.write('<i>outside</i>')")
        XCTAssertTrue(context.parserPrepareScript(outer))
        assertTrace("outer-start,inner,outer-end")
        XCTAssertEqual(run("String(document.querySelector('small') === null && document.querySelector('i') === null)"), "true")
        XCTAssertEqual(requests.map(\.parserBlocking), [true])

        reply("written.js", .success(source: #"""
            trace.push('written');
            document.write('<script src="nested.js"></script><em>nested-tail</em>');
            """#))
        runtime.runLoop(until: .idle)
        XCTAssertFalse(context.executePendingParsingBlockingScript(in: document))
        assertTrace("outer-start,inner,outer-end,written")
        XCTAssertEqual(requests.map(\.parserBlocking), [true, true])

        reply("nested.js", .success(source: "trace.push('external-nested')"))
        runtime.runLoop(until: .idle)
        XCTAssertTrue(context.executePendingParsingBlockingScript(in: document))
        assertTrace("outer-start,inner,outer-end,written,external-nested,after-fetch")
        XCTAssertFalse(context.parserPrepareScript(next))
        context.finishParsing(document) {}
        _ = run("document.writeln('<i>outside</i>')")
        assertTrace("outer-start,inner,outer-end,written,external-nested,after-fetch,next")
        XCTAssertEqual(run("Array.from(document.body.children).map(e => e.tagName.toLowerCase()).join(',')"),
                       "script,h2,script,p,script,script,em,script,small,script")
        XCTAssertEqual(run(#"String(document.body.innerHTML.includes('</small>\n') && document.querySelector('i') === null)"#), "true")
        XCTAssertTrue(uncaught.isEmpty)
    }

    func testDocumentWriteRejectsXML() {
        document.contentType = "application/xml"
        XCTAssertEqual(run("(() => { try { document.write('xml') } catch (error) { return error.name } })()"), "InvalidStateError")
    }

    func testSrcAddedExternalEventsAndAsyncFalse() {
        _ = run("""
            const one = document.createElement("script");
            one.id = "one";
            one.async = false;
            one.onload = event => trace.push("load:" + event.isTrusted);
            document.body.appendChild(one);
            one.src = "one.js";
            const two = document.createElement("script");
            two.async = false;
            two.addEventListener("error", event => trace.push("error:" + event.isTrusted));
            two.src = "two.js";
            document.body.appendChild(two);
            document.body.removeChild(one);
            """)
        reply("two.js", .failure)
        runtime.runLoop(until: .idle)
        assertTrace("")
        reply("one.js", .success(source: "trace.push(document.currentScript.id)"))
        runtime.runLoop(until: .idle)
        assertTrace("one,load:true,error:true")
    }

    func testParserModulesAndImportMap() {
        moduleHost.files["https://example.test/lib.js"] = ("export default 7;", "text/javascript")
        let map = parserNode("map", source: #"{"imports":{"lib":"./lib.js"}}"#,
                             attributes: [JustHostAttribute("type", "importmap")])
        let module = parserNode("module", source: "import n from 'lib'; trace.push(n + ':' + (document.currentScript === null));",
                                attributes: [JustHostAttribute("type", "module")])
        XCTAssertFalse(context.parserPrepareScript(map))
        XCTAssertFalse(context.parserPrepareScript(module))
        runtime.runLoop(until: .idle)
        assertTrace("")
        context.finishParsing(document) { [unowned self] in _ = self.run("trace.push('ready')") }
        assertTrace("7:true,ready")
        XCTAssertEqual(moduleHost.requests.map(\.url), ["https://example.test/lib.js"])
        XCTAssertEqual(uncaught, [])
    }

    func testExternalFetchCompletionMayArriveOffThread() {
        let node = parserNode("slow", src: "slow.js")
        XCTAssertTrue(context.parserPrepareScript(node))
        guard let completion = replies.removeValue(forKey: "https://example.test/slow.js") else {
            return XCTFail("Missing classic script request")
        }
        let posted = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            completion(.success(source: "trace.push('slow')"))
            posted.signal()
        }
        XCTAssertEqual(posted.wait(timeout: .now() + 2), .success)
        runtime.runLoop(until: .idle)
        XCTAssertTrue(context.executePendingParsingBlockingScript(in: document))
        assertTrace("slow")
    }

    func testParserInsertionSinkReportsThroughTheCurrentScriptAndEOF() {
        let script = parserNode("first", source: "trace.push('script')")
        let body = document.kids[0].kids[1]
        body.justInsertChild(document.el("span"), before: nil)
        context.parserInsertionSink = { [unowned self] parent, node, _ in
            guard parent === body else { return }
            _ = self.run("trace.push('insert \(node.justLocalName)')")
        }
        XCTAssertFalse(context.parserPrepareScript(script))
        assertTrace("insert script,script")
        context.finishParsing(document) { [unowned self] in _ = self.run("trace.push('ready')") }
        assertTrace("insert script,script,insert span,ready")
    }
}
