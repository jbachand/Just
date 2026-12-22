import XCTest
@testable import Just

final class FontLoadingTests: XCTestCase {
    func testCSSFontSetFollowsDocumentAndHostState() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document(), readyState: .loading)
        var state: JustFontFaceStatus = .unloaded
        func info() -> JustFontFaceInfo { .init(id: "1", family: "Fixture", weight: "100 900", status: state) }
        var requested: [Set<String>?] = []
        var completions: [([JustFontFaceInfo]) -> Void] = []
        context.fontFaceHost = JustFontHost(faces: { font, _ in
            if font == nil || font == "16px Fixture" { return [info()] }
            return font == "?" ? nil : []
        }, load: { ids, complete in
            requested.append(ids)
            completions.append(complete)
        })

        check(context, """
            const fonts = document.fonts;
            const face = [...fonts][0];
            let readyDone, loadedFace, faceDone;
            fonts.ready.then(result => { readyDone = result; });
            face.loaded.then(result => { faceDone = result; });
            const unloaded = !fonts.check('16px Fixture', 'abc');
            fonts.load('16px Fixture','abc').then(result => { loadedFace = result[0]; });
            let syntax = false;
            try { fonts.check('?'); } catch (e) { syntax = e.name === 'SyntaxError'; }
            const seen = [];
            fonts.forEach((value, key, all) => { if (key === value && all === fonts) seen.push(key); });
            fonts === document.fonts && fonts instanceof FontFaceSet && fonts instanceof EventTarget &&
                face instanceof FontFace && face.family === 'Fixture' && face.weight === '100 900' &&
                fonts.size === 1 && fonts.has(face) && fonts.values().next().value === face &&
                fonts.entries().next().value.every(v => v === face) && seen[0] === face &&
                unloaded && syntax && fonts.status === 'loading' &&
                document.implementation.createHTMLDocument('').fonts.size === 0
            """)
        XCTAssertEqual(requested, [Set(["1"])])
        state = .loaded
        completions.removeFirst()([info()])
        context.drainMicrotasks()
        check(context, """
            readyDone === undefined && loadedFace === face && faceDone === face &&
                fonts.status === 'loaded' && face.status === 'loaded' &&
                fonts.check('16px Fixture', 'abc') && fonts.check('16px sans-serif')
            """)
        context.setDocumentReadyState(.complete)
        XCTAssertEqual(requested, [Set(["1"]), nil])
        completions.removeFirst()([info()])
        context.drainMicrotasks()
        check(context, "readyDone === fonts")
    }

    func testFontNetworkFailuresRejectLoadAndResolveReady() {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        var state: JustFontFaceStatus = .unloaded
        func info() -> JustFontFaceInfo { .init(id: "bad", family: "BadFace", status: state) }
        context.fontFaceHost = JustFontHost(faces: { _, _ in [info()] }, load: { _, complete in
            state = .error
            complete([info()])
        })
        check(context, """
            const fonts = document.fonts, face = fonts.keys().next().value;
            let error, readyDone;
            face.load().catch(e => { error = e.name; });
            fonts.ready.then(result => { readyDone = result; });
            true
            """)
        context.drainMicrotasks()
        check(context, "error === 'NetworkError' && readyDone === fonts && fonts.status === 'loaded' && !fonts.check('16px BadFace')")
    }

    private func check(_ context: JustContext, _ source: String, line: UInt = #line) {
        let value = context.eval(source: source, filename: "fonts.js")
        defer { context.release(value) }
        if value.isException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "Font loading script threw", line: line)
        } else {
            XCTAssertTrue(context.toBool(value), line: line)
        }
    }
}
