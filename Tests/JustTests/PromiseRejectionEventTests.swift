import Foundation
import XCTest
@testable import Just

final class PromiseRejectionEventTests: XCTestCase {
    private func browser() -> (JustRuntime, JustContext) {
        var options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        options.globalScope = .window
        let runtime = JustRuntime(options: options)
        let context = runtime.newContext()
        context.attachDocument(FakeNode.document())
        context.installTimers()
        return (runtime, context)
    }

    @discardableResult
    private func evaluate(_ context: JustContext, _ source: String, muted: Bool = false,
                          file: StaticString = #filePath, line: UInt = #line) -> String? {
        let value = context.eval(source: source, filename: "https://owned.test/", mutedErrors: muted)
        if value.isException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "Unexpected JS exception", file: file, line: line)
            return nil
        }
        defer { context.release(value) }
        return context.errorText(value)
    }

    func testConstructorPreservesOpaqueObjectAndReason() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        XCTAssertEqual(evaluate(context, """
            const p = {}, reason = {};
            const e = new PromiseRejectionEvent('trial', {promise: p, reason, cancelable: true});
            [e instanceof Event, e instanceof PromiseRejectionEvent, e.promise === p, e.reason === reason,
             e.type === 'trial', e.cancelable, !e.isTrusted,
             new PromiseRejectionEvent('x', {promise: p}).reason === undefined].every(Boolean)
            """), "true")
        XCTAssertEqual(evaluate(context, """
            try { new PromiseRejectionEvent('missing', {}); false }
            catch (e) { e instanceof TypeError }
            """), "true")
        XCTAssertEqual(evaluate(context, """
            try { new PromiseRejectionEvent('primitive', {promise: 1}); false }
            catch (e) { e instanceof TypeError }
            """), "true")
    }

    func testCheckpointQueuesANewTaskAndTimelyCatchSuppressesIt() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        var reports: [String] = []
        runtime.installPromiseRejectionEvents { text, _ in reports.append(text) }
        evaluate(context, """
            const order = [], reason = {type: 'late'};
            const late = Promise.reject(reason);
            const early = Promise.reject('early');
            queueMicrotask(() => { order.push('microtask'); early.catch(() => {}); });
            addEventListener('unhandledrejection', event => {
                order.push(event instanceof PromiseRejectionEvent && event.isTrusted && event.cancelable &&
                    event.promise === late && event.reason === reason && event.target === window ? 'unhandled' : 'bad');
                event.preventDefault();
            });
            onunhandledrejection = () => order.push('property');
            addEventListener('rejectionhandled', event => {
                order.push(!event.cancelable && event.promise === late && event.reason === reason ? 'handled' : 'bad');
            });
            """)
        XCTAssertEqual(runtime.pendingTaskCount, 0)
        XCTAssertEqual(evaluate(context, "order.join(',')"), "")
        runtime.drainMicrotasks()
        XCTAssertEqual(evaluate(context, "order.join(',')"), "microtask")
        XCTAssertEqual(runtime.pendingTaskCount, 1)
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(evaluate(context, "order.join(',')"), "microtask,unhandled,property")
        XCTAssertEqual(reports, [])
        evaluate(context, "late.catch(()=>{}); late.catch(()=>{})")
        XCTAssertEqual(evaluate(context, "order.join(',')"), "microtask,unhandled,property")
        XCTAssertEqual(runtime.pendingTaskCount, 1)
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(evaluate(context, "order.join(',')"), "microtask,unhandled,property,handled")
    }

    func testBatchChecksHandlersAgainBeforeDispatchAndAllowsDefaultReporting() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        var reports: [String] = []
        runtime.installPromiseRejectionEvents { text, _ in reports.append(text) }
        evaluate(context, """
            let order = [];
            addEventListener('unhandledrejection', e => {
                order.push(e.reason);
                queueMicrotask(() => order.push('microtask ' + e.reason));
            });
            Promise.reject('first');
            Promise.reject('second');
            const laterHandled = Promise.reject('between-checkpoint-and-task');
            """)
        runtime.drainMicrotasks()
        evaluate(context, "laterHandled.catch(()=>{})")
        XCTAssertEqual(runtime.pendingTaskCount, 1)
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(reports, ["first", "second"])
        XCTAssertEqual(evaluate(context, "order.join(',')"), "first,second,microtask first,microtask second")
    }

    func testHandlerAddedInsideUnhandledEventDoesNotProduceHandledEvent() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        runtime.installPromiseRejectionEvents { _, _ in XCTFail("Canceled rejection reached the default reporter") }
        evaluate(context, """
            const events = [];
            addEventListener('unhandledrejection', event => {
                event.preventDefault();
                event.promise.catch(() => {});
                events.push(event.type);
            });
            addEventListener('rejectionhandled', event => events.push(event.type));
            Promise.reject('report-once');
            """)
        runtime.drainMicrotasks()
        XCTAssertTrue(runtime.tick())
        XCTAssertFalse(runtime.tick())
        XCTAssertEqual(evaluate(context, "events.join(',')"), "unhandledrejection")
    }

    func testAsyncThrowAndThenReactionsKeepTheirProvenance() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        var reports: [String] = []
        runtime.installPromiseRejectionEvents { text, _ in reports.append(text) }
        evaluate(context, """
            globalThis.opaqueThen = () => { throw 'opaque reaction'; };
            globalThis.opaqueAsync = async () => { await 1; throw 'opaque async'; };
            globalThis.opaquePass = () => Promise.reject('opaque pass');
            """, muted: true)
        evaluate(context, """
            let events = [];
            addEventListener('unhandledrejection', event => events.push(event.reason));
            (async () => { await 1; throw 'async'; })();
            Promise.resolve().then(() => { throw 'then'; });
            Promise.reject('pass').then();
            Promise.resolve().then(opaqueThen);
            opaqueAsync();
            opaquePass().then();
            """)
        runtime.drainMicrotasks()
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(Set(reports), ["async", "then", "pass", "opaque reaction", "opaque async", "opaque pass"])
        XCTAssertEqual(reports.count, 6)
        XCTAssertEqual(evaluate(context, "events.slice().sort().join(',')"), "async,pass,then")
    }

    func testMutedClassicFunctionsKeepTheirProvenance() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        var reports: [String] = []
        runtime.installPromiseRejectionEvents { text, _ in reports.append(text) }
        evaluate(context, """
            const observed = [];
            addEventListener('unhandledrejection', event => observed.push(event.reason));
            const exposedReceiver = () => Promise.reject('called by muted source');
            """)
        evaluate(context, """
            Promise.reject('muted top level');
            exposedReceiver();
            globalThis.opaqueFunction = () => Promise.reject('muted callback');
            globalThis.opaqueEval = eval("()=>Promise.reject('muted eval')");
            globalThis.opaqueConstructor = Function("Promise.reject('muted Function')");
            """, muted: true)
        evaluate(context, """
            opaqueFunction();
            opaqueEval();
            opaqueConstructor();
            Promise.reject('same-origin');
            """)
        runtime.drainMicrotasks()
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(Set(reports), [
            "same-origin", "muted top level", "called by muted source", "muted callback", "muted eval", "muted Function",
        ])
        XCTAssertEqual(reports.count, 6)
        XCTAssertEqual(evaluate(context, "observed.join(',')"), "same-origin")
    }

    func testBrowserLoaderSuppliesClassicScriptProvenance() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        var reports: [String] = []
        runtime.installPromiseRejectionEvents { text, _ in reports.append(text) }
        context.scriptingEnabled = true
        context.scriptLoader = { request, complete in
            if request.url.hasSuffix("/owned.js") {
                complete(.success(source: """
                    globalThis.externalReason = {label: 'owned'};
                    globalThis.externalPromise = Promise.reject(externalReason);
                    """, mutedErrors: false))
            } else {
                complete(.success(source: "Promise.reject('opaque external')"))
            }
        }
        evaluate(context, """
            globalThis.received = [];
            addEventListener('unhandledrejection', e => {
                received.push(e.promise === globalThis.externalPromise && e.reason === globalThis.externalReason);
            });
            for (const src of ['https://example.test/owned.js', 'https://unverified.test/opaque.js']) {
                const script = document.createElement('script');
                script.src = src;
                document.body.append(script);
            }
            """)
        _ = runtime.runLoop()
        XCTAssertEqual(evaluate(context, "received.join(',')"), "true")
        XCTAssertEqual(Set(reports), ["[object Object]", "opaque external"])
        XCTAssertEqual(reports.count, 2)
    }

    func testMutedDiagnosticDoesNotRunReasonGetters() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        var diagnostics: [(String, JustPromiseRejectionDiagnostic)] = []
        runtime.installPromiseRejectionEvents { diagnostics.append(($0, $1)) }
        evaluate(context, """
            let getterCalls = 0, rejectionEvents = 0;
            addEventListener('unhandledrejection', () => rejectionEvents++);
            """)
        evaluate(context, """
            const error = new TypeError('private value');
            Object.defineProperty(error, 'message', {get() { getterCalls++; return 'private'; }});
            Promise.reject(error);
            """, muted: true)
        runtime.drainMicrotasks()
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(evaluate(context, "[getterCalls, rejectionEvents].join(',')"), "0,0")
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertEqual(diagnostics.first?.0, "TypeError")
        XCTAssertEqual(diagnostics.first?.1, .mutedScript)
    }

    func testOutstandingRejectDoesNotKeepAWeakPromiseAlive() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        runtime.installPromiseRejectionEvents { _, _ in }
        evaluate(context, "const ref = new WeakRef(Promise.reject('collectible'))")
        runtime.drainMicrotasks()
        XCTAssertTrue(runtime.tick())
        runtime.collectGarbage()
        XCTAssertEqual(evaluate(context, "ref.deref() === undefined"), "true")
    }

    func testPendingTaskForRetiredRealmIsDiscarded() {
        let (runtime, context) = browser()
        defer { runtime.teardown() }
        runtime.installPromiseRejectionEvents { _, _ in XCTFail("Retired rejection reached the console") }
        let child = context.newRealm()
        child.attachDocument(FakeNode.document())
        evaluate(child, """
            var fired = false;
            addEventListener('unhandledrejection', () => { fired = true; });
            Promise.reject('retired');
            """)
        runtime.drainMicrotasks()
        XCTAssertEqual(runtime.pendingTaskCount, 1)
        justHostWindow(child.realm).retiredFrameDocument = true
        XCTAssertTrue(runtime.tick())
        XCTAssertEqual(evaluate(child, "fired"), "false")
        evaluate(context, "Promise.reject('drop at teardown')")
        runtime.drainMicrotasks()
        XCTAssertEqual(runtime.pendingTaskCount, 1)
    }
}
