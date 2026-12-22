import XCTest
@testable import Just

final class PageLifecycleTests: XCTestCase {
    func testVisibilityIsPerDocumentAndChangesBeforeTheEvent() {
        let (runtime, context) = makeWindow()
        defer { runtime.teardown() }
        let hidden = FakeNode.document()
        let child = context.newRealm()
        child.attachDocument(hidden, visibility: .hidden)
        XCTAssertEqual(run(context, "document.visibilityState + '/' + document.hidden"), "visible/false")
        XCTAssertEqual(run(child, "document.visibilityState + '/' + document.hidden"), "hidden/true")
        XCTAssertEqual(run(child, """
            globalThis.visibilityLog = [];
            document.addEventListener('visibilitychange', event => visibilityLog.push([
                event.target === document, event.isTrusted, event.bubbles, event.cancelable, document.visibilityState
            ].join(':')));
            document.implementation.createHTMLDocument().visibilityState
            """), "hidden")
        XCTAssertTrue(child.setDocumentVisibility(.visible))
        XCTAssertFalse(child.setDocumentVisibility(.visible))
        XCTAssertTrue(child.setDocumentVisibility(.hidden, notify: false))
        XCTAssertEqual(run(child, "visibilityLog.join(',')"), "true:true:true:false:visible")
        XCTAssertEqual(run(child, "String(document.hidden)"), "true")
        XCTAssertEqual(run(context, "String(document.hidden)"), "false")
    }

    func testPageTransitionAndBeforeUnloadUseNativeTypesAndTargets() {
        let (runtime, context) = makeWindow()
        defer { runtime.teardown() }
        XCTAssertEqual(run(context, """
            globalThis.eventLog = [];
            window.addEventListener('pageshow', event => eventLog.push([
                event.target === document, event.currentTarget === window, event.isTrusted,
                event.persisted, event.bubbles, event.cancelable, event.constructor.name
            ].join(':')));
            window.onbeforeunload = event => {
                eventLog.push([event.constructor.name, event.target === document, event.returnValue].join(':'));
                return 'leave';
            };
            window.addEventListener('beforeunload', event => eventLog.push([event.defaultPrevented, event.returnValue].join(':')));
            const restored = new PageTransitionEvent('pageshow', {persisted: true, bubbles: true});
            [restored instanceof Event, restored.persisted, restored.bubbles, restored.isTrusted,
             new PageTransitionEvent('pagehide').persisted].join(':')
            """), "true:true:true:false:false")
        let shown = JustHostEvent(.pageTransition, "pageshow", bubbles: true, cancelable: true)
        XCTAssertEqual(context.dispatchHostEvent(shown, legacyTargetOverride: true), true)
        let unloading = JustHostEvent(.beforeUnload, "beforeunload", cancelable: true)
        XCTAssertEqual(context.dispatchHostEvent(unloading, legacyTargetOverride: true), false)
        XCTAssertEqual(run(context, "eventLog.join(',')"),
                       "true:true:true:false:true:true:PageTransitionEvent,BeforeUnloadEvent:true:,true:leave")
    }

    func testInterruptedBeforeUnloadCanBeClearedBeforeTheNextEvent() {
        let (runtime, context) = makeWindow()
        defer { runtime.teardown() }
        _ = run(context, """
            let stopped = false;
            let hidden = false;
            addEventListener('beforeunload', () => {
                try { while (true) {} } catch (_) { stopped = true; }
            });
            addEventListener('pagehide', () => { hidden = true; });
            """)
        let deadline = runtime.clock.now + 25
        let clock = runtime.clock
        runtime.interruptHook = { clock.now >= deadline }
        _ = context.dispatchHostEvent(JustHostEvent(.beforeUnload, "beforeunload", cancelable: true),
                                      legacyTargetOverride: true)
        XCTAssertTrue(context.hasException)
        context.release(context.takeException())
        runtime.interruptHook = nil
        XCTAssertLessThan(clock.now - deadline, 1000)
        XCTAssertEqual(context.dispatchHostEvent(JustHostEvent(.pageTransition, "pagehide"), legacyTargetOverride: true), true)
        XCTAssertEqual(run(context, "[stopped, hidden].join(',')"), "false,true")
    }

    private func makeWindow() -> (JustRuntime, JustContext) {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        return (runtime, context)
    }

    private func run(_ context: JustContext, _ source: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let result = context.eval(source: source, filename: "page-lifecycle.test")
        defer { context.release(result) }
        if result.isException || context.hasException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "JavaScript exception", file: file, line: line)
            return ""
        }
        return context.string(of: result) ?? ""
    }
}
