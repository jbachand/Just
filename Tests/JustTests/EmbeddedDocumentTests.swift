import XCTest
@testable import Just

/// Frames of another origin, Path2D / patterns / drawing state, and script-made font faces.
final class EmbeddedDocumentTests: XCTestCase {
    private final class Frames: JustFrameHost {
        var same: [ObjectIdentifier: JustContext] = [:]
        var cross: [ObjectIdentifier: JustContext] = [:]
        var unscripted: Set<ObjectIdentifier> = []
        var navigations: [String] = []
        func sameOriginContext(for element: any JustHostNode) -> JustContext? { same[ObjectIdentifier(element)] }
        func crossOriginContext(for element: any JustHostNode) -> JustContext? { cross[ObjectIdentifier(element)] }
        func isCrossOriginFrame(_ element: any JustHostNode) -> Bool {
            cross[ObjectIdentifier(element)] != nil || unscripted.contains(ObjectIdentifier(element))
        }
        func navigateCrossOriginWindow(_ element: (any JustHostNode)?, to url: String, kind: JustNavigationKind,
                                       from context: JustContext?) {
            navigations.append("\(element == nil ? "top" : "frame") \(kind.rawValue) \(url)")
        }
    }

    private final class Canvas: JustCanvasHost {
        var commands: [JustCanvasCommand] = []
        func canvasColor(_ value: String) -> String? { value == "red" ? "#ff0000" : nil }
        func canvasDraw(_ canvas: JustHostNode, _ command: JustCanvasCommand) { commands.append(command) }
        func canvasPixels(_ canvas: JustHostNode, x: Int, y: Int, width: Int, height: Int) -> [UInt8]? { nil }
        func canvasDataURL(_ canvas: JustHostNode, type: String, quality: Double?) -> String? { nil }
        func canvasCreatePattern(source: JustHostNode, repetition: String) -> JustCanvasPatternSource? {
            JustCanvasPatternSource(id: repetition == "repeat" ? 7 : 8, originClean: true)
        }
    }

    private func withPage(_ body: (JustContext, FakeNode) throws -> Void) rethrows {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let document = FakeNode.document()
        context.window.url = document.documentURL
        context.attachDocument(document)
        try body(context, document)
    }

    private func run(_ context: JustContext, _ source: String, line: UInt = #line) -> String {
        let value = context.eval(source: "(function(){ try { return String((function(){ \(source) })()) } catch (e) { return e.name + ': ' + e.message } })()",
                                 filename: "embedded.js")
        defer { context.release(value) }
        if value.isException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "threw", line: line)
            return ""
        }
        return context.string(of: value) ?? ""
    }

    private func pump(_ context: JustContext) {
        for _ in 0..<4 { _ = context.runtime.drainTasks(); context.drainMicrotasks() }
    }

    private func frame(_ page: JustContext, _ document: FakeNode, id: String) -> FakeNode {
        let element = document.el("iframe")
        document.kids[0].kids.last!.justInsertChild(element, before: nil)
        element.justSetAttribute(JustHostAttribute("id", id))
        return element
    }

    // MARK: Cross-origin windows

    func testCrossOriginFrameExchangesMessagesThroughViews() throws {
        try withPage { page, document in
            let host = Frames()
            page.frameHost = host
            let element = frame(page, document, id: "viewer")
            let child = try XCTUnwrap(page.tryNewRealm())
            let childDocument = FakeNode.document()
            childDocument.documentURL = "https://viewer.test/view?id=1"
            child.configureCrossOriginFrame(parent: page, element: element, url: childDocument.documentURL,
                                            baseURL: childDocument.documentURL)
            child.attachDocument(childDocument)
            host.cross[ObjectIdentifier(element)] = child

            XCTAssertEqual(run(page, """
                window.log = [];
                window.view = document.getElementById('viewer').contentWindow;
                addEventListener('message', e => {
                    log.push(e.origin + ' ' + JSON.stringify(e.data) + ' ' + (e.source === view));
                    e.source.postMessage({ack: e.data.n}, e.origin);
                });
                return view !== null && view !== window && view === document.getElementById('viewer').contentWindow &&
                    document.getElementById('viewer').contentDocument === null;
                """), "true")
            XCTAssertEqual(run(child, """
                window.got = [];
                addEventListener('message', e => got.push(e.origin + ' ' + e.data.ack + ' ' + (e.source === parent)));
                parent.postMessage({n: 1}, 'https://example.test');
                parent.postMessage({n: 2}, 'https://other.test');
                parent.postMessage({n: 3}, '/');
                parent.postMessage({n: 4}, '*');
                return [parent === top, parent !== window, window.frameElement === null, origin, document.URL].join(' ');
                """), "true true true https://viewer.test https://viewer.test/view?id=1")
            pump(page)
            XCTAssertEqual(run(page, "return log.join('|')"),
                           "https://viewer.test {\"n\":1} true|https://viewer.test {\"n\":4} true")
            XCTAssertEqual(run(child, "return got.join('|')"), "https://example.test 1 true|https://example.test 4 true")

            child.retireFrameDocument()
            host.cross.removeAll()
            host.unscripted = [ObjectIdentifier(element)]
            XCTAssertEqual(run(page, "view.postMessage(1, '*'); return document.getElementById('viewer').contentWindow === view"), "true")
            XCTAssertEqual(run(page, "const f = document.getElementById('viewer'); f.remove(); return view.closed + ' ' + f.contentWindow"), "true null")
        }
    }

    func testCrossOriginWindowExposesOnlyTheAllowedMembers() throws {
        try withPage { page, document in
            let host = Frames()
            page.frameHost = host
            let element = frame(page, document, id: "viewer")
            let child = try XCTUnwrap(page.tryNewRealm())
            child.configureCrossOriginFrame(parent: page, element: element, url: "https://viewer.test/", baseURL: "https://viewer.test/")
            child.attachDocument(FakeNode.document())
            host.cross[ObjectIdentifier(element)] = child
            let refused = "SecurityError: Blocked a frame with origin \"https://viewer.test\" from accessing a cross-origin frame. "
                + "Protocols, domains, and ports must match."
            for source in ["return parent.document", "return parent.eval", "return parent.localStorage", "return parent[1]",
                           "parent.x = 1", "delete parent.name", "Object.defineProperty(parent, 'x', {value: 1})",
                           "return 'document' in parent", "return parent.location.href.length", "return parent.location.host",
                           "return parent[Symbol.iterator]"] {
                let expected = source.contains("href") ? "TypeError" : refused
                XCTAssertTrue(run(child, source).hasPrefix(expected), "\(source): \(run(child, source))")
            }
            XCTAssertEqual(run(child, """
                const p = parent;
                return [p.window === p, p.self === p, p.frames === p, p.parent === p, p.closed, p.length, p.opener, p.then,
                    Object.getPrototypeOf(p), Object.prototype.toString.call(p), p.postMessage === p.postMessage,
                    p.postMessage instanceof Function, p.location === p.location, Reflect.ownKeys(p).length,
                    Object.keys(p).length, typeof p.focus()].join();
                """), "true,true,true,true,false,1,,,,[object Object],true,true,true,18,0,undefined")
            // The page's one child window is this frame's own (HTML: indexed cross-origin access is allowed).
            XCTAssertEqual(run(child, "return parent[0] === window"), "true")
            XCTAssertEqual(run(child, "parent.location = '/next'; parent.location.replace('https://third.test/'); parent.location.href = 'x'"), "undefined")
            XCTAssertEqual(host.navigations, ["top assign https://viewer.test/next", "top replace https://third.test/", "top assign https://viewer.test/x"])
            XCTAssertTrue(run(page, "document.getElementById('viewer').contentWindow.location = 'javascript:1'").hasPrefix("SecurityError"))
        }
    }

    func testNestedFramesCompareOriginsNotDepth() throws {
        try withPage { page, document in
            let host = Frames()
            page.frameHost = host
            let element = frame(page, document, id: "outer")
            let outer = try XCTUnwrap(page.tryNewRealm())
            let outerDocument = FakeNode.document()
            outerDocument.documentURL = "https://viewer.test/"
            outer.configureCrossOriginFrame(parent: page, element: element, url: "https://viewer.test/", baseURL: "https://viewer.test/")
            outer.attachDocument(outerDocument)
            host.cross[ObjectIdentifier(element)] = outer

            // The page's own origin again, below the other one; and an about:blank that inherits the other one.
            let back = frame(outer, outerDocument, id: "back"), blank = frame(outer, outerDocument, id: "blank")
            let inner = try XCTUnwrap(outer.tryNewRealm()), empty = try XCTUnwrap(outer.tryNewRealm())
            inner.configureCrossOriginFrame(parent: outer, element: back, url: "https://example.test/inner", baseURL: "https://example.test/inner")
            inner.attachDocument(FakeNode.document())
            host.cross[ObjectIdentifier(back)] = inner
            empty.configureSameOriginFrame(parent: outer, element: blank, url: "about:blank", baseURL: "https://viewer.test/", inheritsOrigin: true)
            empty.attachDocument(FakeNode.document())
            host.same[ObjectIdentifier(blank)] = empty

            _ = run(page, "window.secret = 'shared'")
            XCTAssertEqual(run(inner, "return top.secret + ' ' + (parent !== top)"), "shared true")
            XCTAssertTrue(run(inner, "return parent.document").hasPrefix("SecurityError"))
            XCTAssertEqual(run(empty, "return parent.document.URL + ' ' + (frameElement.id)"), "https://viewer.test/ blank")
            XCTAssertTrue(run(empty, "return top.document").hasPrefix("SecurityError"))
        }
    }

    func testSandboxedFrameHasAnOpaqueOrigin() throws {
        try withPage { page, document in
            let host = Frames()
            page.frameHost = host
            page.configureWebStorage(url: URL(string: "https://example.test/page")!)
            let element = frame(page, document, id: "box")
            let child = try XCTUnwrap(page.tryNewRealm())
            let childDocument = FakeNode.document()
            childDocument.documentURL = "https://example.test/boxed"
            child.configureCrossOriginFrame(parent: page, element: element, url: childDocument.documentURL,
                                            baseURL: childDocument.documentURL, opaqueOrigin: true)
            child.attachDocument(childDocument)
            host.cross[ObjectIdentifier(element)] = child

            // Same URL origin as the page, but an opaque origin: every other window is cross-origin to it.
            XCTAssertEqual(run(child, """
                window.got = [];
                addEventListener('message', e => got.push(e.origin + ' ' + e.data));
                parent.postMessage('hi', '*');
                let ls; try { localStorage.length; ls = 'ok' } catch (e) { ls = e.name }
                let pd; try { parent.document; pd = 'ok' } catch (e) { pd = e.name }
                return [origin, location.origin, ls, pd].join(' ');
                """), "null https://example.test SecurityError SecurityError")
            XCTAssertEqual(run(page, """
                window.log = [];
                addEventListener('message', e => log.push(e.origin + ' ' + e.data + ' ' + (e.source === box.contentWindow)));
                const box = document.getElementById('box');
                window.box = box;
                let d; try { box.contentWindow.document; d = 'ok' } catch (e) { d = e.name }
                box.contentWindow.postMessage('mine', 'https://example.test');
                box.contentWindow.postMessage('any', '*');
                return d;
                """), "SecurityError")
            pump(page)
            XCTAssertEqual(run(page, "return log.join('|')"), "null hi true")
            XCTAssertEqual(run(child, "return got.join('|')"), "https://example.test any")
        }
    }

    func testWindowIndexesItsChildFrames() throws {
        try withPage { page, document in
            let host = Frames()
            page.frameHost = host
            let sameElement = frame(page, document, id: "same")
            let crossElement = frame(page, document, id: "viewer")
            let same = try XCTUnwrap(page.tryNewRealm()), cross = try XCTUnwrap(page.tryNewRealm())
            same.configureSameOriginFrame(parent: page, element: sameElement, url: "about:blank",
                                          baseURL: "https://example.test/page", inheritsOrigin: true)
            same.attachDocument(FakeNode.document())
            host.same[ObjectIdentifier(sameElement)] = same
            cross.configureCrossOriginFrame(parent: page, element: crossElement, url: "https://viewer.test/", baseURL: "https://viewer.test/")
            cross.attachDocument(FakeNode.document())
            host.cross[ObjectIdentifier(crossElement)] = cross

            XCTAssertEqual(run(page, """
                const s = document.getElementById('same'), v = document.getElementById('viewer');
                return [length, frames.length, window[0] === s.contentWindow, frames[1] === v.contentWindow,
                    window[2], 0 in window, 2 in window].join();
                """), "2,2,true,true,,true,false")
            XCTAssertEqual(run(cross, """
                const p = parent;
                let far; try { p[5]; far = 'ok' } catch (e) { far = e.name }
                return [p.length, p[1] === window, p[0] !== null && p[0] !== window, typeof p[0].postMessage, far,
                    Reflect.ownKeys(p).slice(0, 3).join(' ')].join();
                """), "2,true,true,function,SecurityError,0 1 window")
            XCTAssertTrue(run(cross, "return parent[0].document").hasPrefix("SecurityError"))
        }
    }

    /// A same-origin frame's `top.location = …` reaches the top window's navigation host in the top realm; the host
    /// can still tell the frame's realm called it (`incumbentContext`), to apply the frame's sandbox.
    func testNavigationHostSeesTheIncumbentFrame() throws {
        final class Recorder: JustNavigationHost {
            weak var page: JustContext?
            var seen: [String] = []
            func navigate(to url: String, kind: JustNavigationKind) {
                let who = page?.incumbentContext
                seen.append("\(url) \(who == nil ? "nil" : who === page ? "page" : "frame")")
            }
            func openWindow(url: String, target: String, features: String) {}
        }
        try withPage { page, document in
            let host = Frames()
            page.frameHost = host
            let element = frame(page, document, id: "same")
            let same = try XCTUnwrap(page.tryNewRealm())
            same.configureSameOriginFrame(parent: page, element: element, url: "https://example.test/frame",
                                          baseURL: "https://example.test/frame", inheritsOrigin: false)
            same.attachDocument(FakeNode.document())
            host.same[ObjectIdentifier(element)] = same
            let recorder = Recorder()
            recorder.page = page
            page.window.navigation = recorder
            _ = run(same, "top.location.href = 'https://example.test/next'; return 1")
            _ = run(page, "location.assign('https://example.test/own'); return 1")
            XCTAssertEqual(recorder.seen, ["https://example.test/next frame", "https://example.test/own page"])
            XCTAssertNil(page.incumbentContext)
        }
    }

    // MARK: Canvas

    func testPath2DIsReplayedWithoutTheContextPath() {
        withPage { page, _ in
            let canvas = Canvas()
            page.canvasHost = canvas
            XCTAssertEqual(run(page, """
                const c = document.createElement('canvas').getContext('2d');
                const a = new Path2D(); a.moveTo(1, 2); a.lineTo(3, NaN); a.arc(0, 0, 5, 0, 1);
                const b = new Path2D('M0 0L1 1'); b.addPath(a, {a: 2, d: 2}); b.addPath(new Path2D(a));
                c.fill(b, 'evenodd'); c.stroke(a); c.clip(a);
                let error = '';
                try { a.arc(0, 0, -1, 0, 1) } catch (e) { error = e.name }
                try { c.fill({}) } catch (e) { error += e.name }
                try { Path2D() } catch (e) { error += e.name }
                return error;
                """), "IndexSizeErrorTypeErrorTypeError")
            var seen: [String] = []
            for case .pathObject(let segments, let command) in canvas.commands {
                let text = segments.map { segment -> String in
                    switch segment {
                    case .command(let c, let v): "\(c)\(v.count)"
                    case .svg(let d): d
                    case .pushTransform(let m): "push\(m.a)"
                    case .popTransform: "pop"
                    }
                }
                seen.append("\(command): " + text.joined(separator: " "))
            }
            let a = "moveTo2 arc6"
            XCTAssertEqual(seen, ["fillEvenOdd: M0 0L1 1 push2.0 \(a) pop \(a)",
                                  "stroke: \(a)", "clip: \(a)"])
        }
    }

    func testDrawingStateAndPatterns() {
        withPage { page, _ in
            let canvas = Canvas()
            page.canvasHost = canvas
            XCTAssertEqual(run(page, """
                const c = document.createElement('canvas').getContext('2d');
                const read = () => [c.lineCap, c.lineJoin, c.miterLimit, c.globalCompositeOperation, c.imageSmoothingEnabled,
                    c.shadowBlur, c.shadowColor].join();
                const start = read();
                c.save();
                c.lineCap = 'round'; c.lineCap = 'nope'; c.lineJoin = 'bevel'; c.miterLimit = 4; c.miterLimit = 0;
                c.globalCompositeOperation = 'multiply'; c.imageSmoothingEnabled = false;
                c.shadowBlur = 3; c.shadowBlur = -1; c.shadowColor = 'red'; c.shadowColor = 'nope';
                const set = read();
                c.restore();
                return [start, set, read() === start].join(' | ');
                """), "butt,miter,10,source-over,true,0,rgba(0, 0, 0, 0) | round,bevel,4,multiply,false,3,#ff0000 | true")
            canvas.commands = []
            XCTAssertEqual(run(page, """
                const source = document.createElement('canvas'), c = document.createElement('canvas').getContext('2d');
                const p = c.createPattern(source, '');
                c.fillStyle = p; c.fillRect(0, 0, 1, 1);
                p.setTransform({a: 2, e: 5}); c.fillRect(0, 0, 1, 1); c.fillRect(0, 0, 1, 1);
                let error = '';
                try { c.createPattern(source, 'tile') } catch (e) { error = e.name }
                return [p instanceof CanvasPattern, c.fillStyle === p, error].join();
                """), "true,true,SyntaxError")
            let fills = canvas.commands.compactMap { command -> String? in
                if case .fillStylePattern(let id, let m) = command { return "\(id) \(m.a) \(m.e)" }
                return nil
            }
            XCTAssertEqual(fills, ["7 1.0 0.0", "7 2.0 5.0"])
        }
    }

    // MARK: Fonts

    func testScriptMadeFontFaces() {
        withPage { page, _ in
            var requests: [(JustScriptFontFace, (Bool) -> Void)] = []
            var active: [String] = []
            page.scriptFontHost = JustScriptFontHost(load: { requests.append(($0, $1)) },
                                                     setActive: { active.append("\($0 == requests[0].0.id ? "a" : "b")\($1)") }, discard: { _ in })
            XCTAssertEqual(run(page, """
                window.a = new FontFace('Embedded', new Uint8Array([1, 2, 3]), {weight: '700'});
                window.b = new FontFace('"Remote Sans"', 'url(x.woff2)');
                window.log = [];
                a.loaded.then(f => log.push(f === a));
                document.fonts.add(a).add(a);
                return [a.family, a.weight, a.style, a.status, b.family, b.status, document.fonts.size, document.fonts.has(a),
                    document.fonts.status, document.fonts.check('12px Embedded'), a instanceof FontFace].join();
                """), "Embedded,700,normal,loading,Remote Sans,unloaded,1,true,loading,false,true")
            XCTAssertEqual(requests.count, 1)
            if case .data(let bytes) = requests[0].0.source { XCTAssertEqual(bytes, [1, 2, 3]) } else { XCTFail("no data") }
            requests[0].1(true)
            page.drainMicrotasks()
            XCTAssertEqual(active, ["atrue"])
            XCTAssertEqual(run(page, """
                b.load().catch(e => log.push(e.name));
                return [log, a.status, document.fonts.check('12px Embedded'), [...document.fonts][0] === a].join();
                """), "true,loaded,true,true")
            requests[1].1(false)
            page.drainMicrotasks()
            XCTAssertEqual(run(page, "return [log, b.status, document.fonts.delete(a), document.fonts.delete(a), document.fonts.size].join()"),
                           "true,NetworkError,error,true,false,0")
            XCTAssertEqual(active, ["atrue", "afalse"])
        }
    }
}
