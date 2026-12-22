// DOM/Workers.swift — DOM-23: dedicated workers (HTML §10.2), the creating side. Tools/just-idl/Overlay/dom23.idl.
//
// One worker = one Thread + one JustRuntime (globalScope .worker) on that thread (DOM/WorkersScope.swift runs it).
// Behaviour ported from the app's renderengine/JS/WebWorkers.swift + WebWorkersGlue.swift:
//   * `new Worker(url, {type, credentials, name})`: url parsed against the creating global's base URL (worker: its own
//     URL; window: the document URL; else `JustContext.baseURL`); a parse failure throws SyntaxError "The string did not
//     match the expected pattern." (app text); a cross-origin script (not data: / blob:) fails like the app's fetch in
//     mode "same-origin": no throw, an `error` Event at the Worker;
//   * the script is fetched on the worker thread through the host (`JustWorkerHost.loadWorkerScript`); a failure
//     fires a simple `error` Event at the Worker and ends the worker;
//   * postMessage both ways = one structured-clone record (`justWorkerClone`, DOM/WorkersClone.swift) + one host task
//     (kind `justWorkerTaskKind`) in the receiver's runtime; a record that cannot be deserialized fires `messageerror`;
//   * an exception the worker does not handle: ErrorEvent at the worker global (onerror gets (message, filename,
//     lineno, colno, error); true cancels), then, not canceled, an ErrorEvent (error null) at the Worker object, then,
//     not canceled, `JustWorkerHost.workerUncaughtError` (the app logs it with console.error);
//   * terminate(): no more messages either way, the running script is interrupted (interrupt hook), the thread ends;
//     self.close(): the worker's loop stops after the current task;
//   * a Worker object is kept alive while its worker runs and it has message / messageerror / error listeners; a
//     collected Worker terminates its worker. Realm destroy / runtime teardown terminate every worker the realm made.

import Foundation

// MARK: - Public host API

/// `WorkerOptions.type`.
nonisolated public enum JustWorkerType: String, Sendable { case classic, module }

/// Which load the host is asked for.
nonisolated public enum JustWorkerScriptKind: Sendable {
    /// The worker's main script.
    case worker
    /// `importScripts(url)` (classic script, synchronous).
    case importScripts
    /// A static or dynamic import of a module worker.
    case module
}

/// A fetched script: its text and its final URL (after redirects).
nonisolated public struct JustWorkerScript: Sendable {
    public var source: String
    public var url: String
    public init(source: String, url: String) { self.source = source; self.url = url }
}

/// One worker as the host sees it.
nonisolated public struct JustWorkerInfo: Sendable, Equatable {
    /// Process-unique id (from 1).
    public let id: Int
    /// The script URL (absolute).
    public let url: String
    public let name: String
    public let type: JustWorkerType
    /// `WorkerOptions.credentials` ("omit" / "same-origin" / "include").
    public let credentials: String
}

/// An error no handler canceled (HTML §10.2.5 "runtime script errors").
nonisolated public struct JustWorkerError: Sendable, Equatable {
    public var message: String
    public var filename: String
    public var lineno: Int
    public var colno: Int
}

/// The embedder's side of workers. Set it on the creating context (`JustContext.workerHost`); nested workers inherit
/// it. Called on several threads: `loadWorkerScript` / `workerStarted` / `workerEnding` on the worker's own thread,
/// `workerUncaughtError` on the creating runtime's thread.
nonisolated public protocol JustWorkerHost: AnyObject, Sendable {
    /// Fetch `url` synchronously (blob: / data: / file: / network). nil = a network error.
    func loadWorkerScript(url: String, kind: JustWorkerScriptKind, worker: JustWorkerInfo) -> JustWorkerScript?
    /// The worker's runtime and global exist; its script has not run (set console sinks, clocks, extra globals here).
    func workerStarted(_ worker: JustWorkerInfo, runtime: JustRuntime, context: JustContext)
    /// The worker is about to tear its runtime down (terminate, close, or the script failed to load).
    func workerEnding(_ worker: JustWorkerInfo, runtime: JustRuntime)
    /// A task was enqueued for the creating realm. Event-loop embeddings can schedule a turn from any thread.
    func workerQueuedCreatorTask(_ worker: JustWorkerInfo)
    /// A running worker was terminated. The host can cancel its in-flight script request.
    func workerTerminated(_ worker: JustWorkerInfo)
    /// An error reached the Worker object and was not canceled there.
    func workerUncaughtError(_ error: JustWorkerError, worker: JustWorkerInfo)
}
nonisolated public extension JustWorkerHost {
    func workerStarted(_ worker: JustWorkerInfo, runtime: JustRuntime, context: JustContext) {}
    func workerEnding(_ worker: JustWorkerInfo, runtime: JustRuntime) {}
    func workerQueuedCreatorTask(_ worker: JustWorkerInfo) {}
    func workerTerminated(_ worker: JustWorkerInfo) {}
    func workerUncaughtError(_ error: JustWorkerError, worker: JustWorkerInfo) {}
}

nonisolated extension JustContext {
    /// DOM-23: the host workers made in this realm load their scripts through (nil: only data: URLs load).
    public var workerHost: JustWorkerHost? {
        get { justHostStateIfAny(realm)?.workers?.host }
        set { live(); justWorkerRealmState(realm).host = newValue }
    }
    /// DOM-23: the workers this realm created that have not ended yet.
    public var liveWorkers: [JustWorkerInfo] {
        live()
        return (justHostStateIfAny(realm)?.workers?.agents ?? []).filter { !$0.hasEnded }.map(\.info)
    }
}

// MARK: - Cross-thread task port

/// Host task kind of worker deliveries (CORE-24 MPSC queue).
nonisolated let justWorkerTaskKind: UInt16 = 23

nonisolated final class JustWorkerTaskBox {
    let body: (JustHeapPtr) -> Void
    init(_ b: @escaping (JustHeapPtr) -> Void) { body = b }
}

nonisolated private let justWorkerTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let box = Unmanaged<JustWorkerTaskBox>.fromOpaque(payload).takeRetainedValue()
    if run { box.body(justHeap(hp)) }
}

/// Posts closures to one heap's thread from any thread; refused after `close()` (the realm / runtime went away).
nonisolated final class JustWorkerPort: @unchecked Sendable {
    private let lock = NSLock()
    private var heap: JustHeapPtr?
    /// Owner thread of `h` (sets the task handler).
    init(_ h: JustHeapPtr) {
        heap = h
        justSetTaskHandler(h, kind: justWorkerTaskKind, justWorkerTaskHandler)
    }
    @discardableResult
    func post(_ body: @escaping (JustHeapPtr) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let h = heap else { return false }
        justPostTask(h, kind: justWorkerTaskKind, payload: Unmanaged.passRetained(JustWorkerTaskBox(body)).toOpaque())
        return true
    }
    func close() { lock.lock(); heap = nil; lock.unlock() }
}

// MARK: - Agent (shared by both threads)

/// One worker's shared state. Thread-safe members are behind `lock`; `impl` is touched on the creating thread only,
/// `closing` / `scope` on the worker thread only.
nonisolated final class JustWorkerAgent: @unchecked Sendable {
    nonisolated(unsafe) private static var nextID = 0
    private static let idLock = NSLock()

    let info: JustWorkerInfo
    let host: JustWorkerHost?
    let options: JustOptions
    let navigator: JustNavigatorProfile
    /// Cross-origin script: the fetch fails without a request.
    let blocked: Bool
    /// The creating realm's port (worker -> Worker object).
    let outside: JustWorkerPort

    private let lock = NSLock()
    private var terminatedFlag = false
    private var endedFlag = false
    /// The worker's loop is over: its port is closed before its heap goes (no post may reach a destroyed heap).
    private var insideClosed = false
    private var inside: JustWorkerPort?
    private var pending: [(JustHeapPtr) -> Void] = []
    private let done = DispatchSemaphore(value: 0)

    /// Creating thread only.
    weak var impl: JustWorkerImpl?
    /// Worker thread only: self.close() was called.
    var closing = false

    init(url: String, name: String, type: JustWorkerType, credentials: String, host: JustWorkerHost?, options: JustOptions,
         navigator: JustNavigatorProfile, blocked: Bool, outside: JustWorkerPort) {
        JustWorkerAgent.idLock.lock()
        JustWorkerAgent.nextID += 1
        let id = JustWorkerAgent.nextID
        JustWorkerAgent.idLock.unlock()
        info = JustWorkerInfo(id: id, url: url, name: name, type: type, credentials: credentials)
        self.host = host; self.options = options; self.navigator = navigator; self.blocked = blocked; self.outside = outside
    }

    var isTerminated: Bool { lock.lock(); defer { lock.unlock() }; return terminatedFlag }
    var hasEnded: Bool { lock.lock(); defer { lock.unlock() }; return endedFlag }

    /// Any thread: queue `body` for the worker's thread (buffered until its runtime exists). Dropped once terminated.
    func toWorker(_ body: @escaping (JustHeapPtr) -> Void) {
        lock.lock(); defer { lock.unlock() }
        if terminatedFlag || endedFlag || insideClosed { return }
        if let p = inside { p.post(body) } else { pending.append(body) }
    }
    /// Worker thread: post to the creating realm (refused when it is gone).
    func toCreator(_ body: @escaping (JustHeapPtr) -> Void) {
        if isTerminated { return }
        if outside.post(body) { host?.workerQueuedCreatorTask(info) }
    }

    /// Worker thread: the runtime is ready; flush what was posted before.
    func openInside(_ p: JustWorkerPort) {
        lock.lock(); defer { lock.unlock() }
        inside = p
        for b in pending { p.post(b) }
        pending = []
    }

    /// Worker thread, before its runtime is torn down: refuse further posts to the worker's heap. A post that raced
    /// past this (under the port lock) is already in the task queue, which the heap's destroy discards.
    func closeInside() {
        lock.lock(); defer { lock.unlock() }
        insideClosed = true
        inside?.close()
        inside = nil
        pending = []
    }

    /// Any thread: HTML "terminate a worker". Wakes the worker's loop; the interrupt hook stops a running script.
    func terminate() {
        lock.lock()
        if terminatedFlag || endedFlag { lock.unlock(); return }
        terminatedFlag = true
        pending = []
        inside?.post { _ in }
        lock.unlock()
        host?.workerTerminated(info)
    }

    /// Worker thread, last step: refuse further posts, report the end to the creator.
    func finish() {
        lock.lock()
        endedFlag = true
        insideClosed = true
        inside?.close()
        inside = nil
        pending = []
        lock.unlock()
        if outside.post({ [weak self] h in self?.endedOnCreator(h) }) { host?.workerQueuedCreatorTask(info) }
        done.signal()
    }

    /// Creating thread: the worker has ended.
    func endedOnCreator(_ h: JustHeapPtr) {
        guard let w = impl, w.obj != nil else { return }
        w.ended = true
        w.updateRoot(h)
    }

    /// Blocks until the worker thread ended (tests, host shutdown). false = timed out.
    @discardableResult
    func waitUntilEnded(timeout: Double) -> Bool {
        if hasEnded { return true }
        let ok = done.wait(timeout: .now() + timeout) == .success
        if ok { done.signal() }
        return ok
    }
}

// MARK: - Per-realm state

nonisolated final class JustWorkerRealmState {
    var host: JustWorkerHost?
    /// Workers this realm created (pruned as they end).
    var agents: [JustWorkerAgent] = []
    /// This heap's port for the workers of this realm.
    var port: JustWorkerPort?
    /// Set when this realm is a worker's global scope (DOM/WorkersScope.swift).
    var scope: JustWorkerScope?
    /// The global's listener store in a worker-scope realm with no worker behind it.
    var detached: JustEventTargetImpl?
}

nonisolated func justWorkerRealmState(_ r: JustRealmPtr) -> JustWorkerRealmState {
    let s = justHostState(r)
    if let w = s.workers { return w }
    let w = JustWorkerRealmState()
    s.workers = w
    return w
}

/// Realm destroy / runtime teardown: terminate the realm's workers, close its port, drop the scope's listeners.
nonisolated func justWorkersReleaseRealm(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    guard let s = justHostStateIfAny(r)?.workers else { return }
    for a in s.agents { a.terminate() }
    s.agents = []
    s.port?.close()
    s.port = nil
    s.scope?.release(h)
    if let d = s.detached { d.removeAllListeners(h); d.obj = nil; s.detached = nil }
}
nonisolated func justWorkersTeardown(_ h: JustHeapPtr) {
    for i in 0..<256 { if let r = h.pointee.realms[i] { justWorkersReleaseRealm(h, r) } }
}

// MARK: - Helpers shared with WorkersScope.swift

/// Runs `body` with the realm of `o` entered (restored after).
nonisolated func justWorkerInRealm(_ h: JustHeapPtr, of o: UnsafeMutablePointer<JustObject>, _ body: () -> Void) {
    guard let realm = h.pointee.realms[Int(o.pointee.realm)] else { return }
    let saved = h.pointee.realm, savedIndex = saved.pointee.index
    if realm != saved { justEnterRealm(h, realm) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(savedIndex)] == saved { justEnterRealm(h, saved) } }
    body()
}

/// Deserializes `p` in the current realm and fires `message` (or `messageerror`) at `t` (HTML "message port post
/// message steps" for a worker's implicit port: origin "", lastEventId "", source null, ports []).
nonisolated func justWorkerFireMessage(_ h: JustHeapPtr, _ t: JustEventTargetImpl, _ p: JustWorkerPayload) {
    let data = justWorkerCloneRead(h, p)
    let failed = data.isException
    if failed {
        guard let x = justTakeCatchableException(h) else { return }
        justFree(h, x)
    }
    let e = JustMessageEventImpl()
    let type = justNewString(h, failed ? "messageerror" : "message")
    justEventInit(h, e, type: type, bubbles: false, cancelable: false, trusted: true)
    justFree(h, type)
    e.data = failed ? .null : data
    e.origin = justNewString(h, "")
    e.lastEventId = justNewString(h, "")
    let ev = justImplNewWrapper(h, "MessageEvent", e)
    if ev.isException { justLoopReport(h); return }
    _ = justDispatchEvent(h, t, ev, e)
    justFree(h, ev)
}

/// A trusted ErrorEvent "error" (owned wrapper + impl), current realm. `error` borrowed.
nonisolated func justNewErrorEvent(_ h: JustHeapPtr, _ r: JustWorkerError, error: JustValue, cancelable: Bool) -> (JustValue, JustErrorEventImpl)? {
    let e = JustErrorEventImpl()
    let type = justNewString(h, "error")
    justEventInit(h, e, type: type, bubbles: false, cancelable: cancelable, trusted: true)
    justFree(h, type)
    e.message = justNewString(h, r.message)
    e.filename = justNewString(h, r.filename)
    e.lineno = UInt32(clamping: r.lineno)
    e.colno = UInt32(clamping: r.colno)
    e.error = justDupped(error)
    let v = justImplNewWrapper(h, "ErrorEvent", e)
    if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return nil }
    return (v, e)
}

/// The base URL relative worker / importScripts URLs resolve against in the current realm.
nonisolated func justWorkerBaseURL(_ h: JustHeapPtr) -> String? {
    let r = h.pointee.realm
    if let s = justHostStateIfAny(r)?.workers?.scope { return s.url }
    if let w = justHostStateIfAny(r)?.window, w.url != "about:blank" { return w.url }
    return justHostStateIfAny(r)?.fetchBaseURL
}

/// "The string did not match the expected pattern." (the app's worker glue text for a bad script URL).
nonisolated let justWorkerBadURLText = "The string did not match the expected pattern."

// MARK: - Worker (creating side)

nonisolated final class JustWorkerImpl: JustEventTargetImpl {
    var agent: JustWorkerAgent?
    var ended = false

    override func listenersChanged(_ h: JustHeapPtr) { updateRoot(h) }
    func updateRoot(_ h: JustHeapPtr) {
        guard obj != nil else { return }
        let listening = hasListeners("message") || hasListeners("messageerror") || hasListeners("error")
        if !ended && agent != nil && listening { root(h) } else { unroot(h) }
    }
    override func finalized(_ h: JustHeapPtr) {
        agent?.terminate()
        agent = nil
    }
}

@inline(__always) nonisolated private func worker(_ o: UnsafeMutablePointer<JustObject>) -> JustWorkerImpl {
    justImplOf(o, JustWorkerImpl.self)
}

nonisolated func justImpl_Worker_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ scriptURL: JustValue,
                                             _ options: JustIDLDict_WorkerOptions) -> JustValue {
    let base = justWorkerBaseURL(h)
    guard let s = justToSwiftString(h, scriptURL), let url = WHATWGURL.parse(s, base: base) else {
        return justThrowDOMException(h, "SyntaxError", justWorkerBadURLText)
    }
    var blocked = false
    if url.scheme != "data" && url.scheme != "blob", let b = base, let bu = WHATWGURL.parse(b, base: nil as String?),
       bu.origin != url.origin { blocked = true }
    let name = options.name.isUndefined ? "" : (justToSwiftString(h, options.name) ?? "")
    let type: JustWorkerType = options.type == 1 ? .module : .classic
    let credentials = ["omit", "same-origin", "include"][max(0, min(2, options.credentials))]

    let realm = h.pointee.realm
    let rs = justWorkerRealmState(realm)
    rs.agents.removeAll { $0.hasEnded }
    if rs.port == nil { rs.port = JustWorkerPort(h) }
    var nav = JustNavigatorProfile()
    if let w = justHostStateIfAny(realm)?.window { nav = w.navigator }
    else if let sc = rs.scope { nav = sc.agent.navigator }
    var opts = JustWorkerOptionsBox.current(h)
    opts.globalScope = .worker
    let agent = JustWorkerAgent(url: url.href, name: name, type: type, credentials: credentials, host: rs.host,
                                options: opts, navigator: nav, blocked: blocked, outside: rs.port!)
    let impl = JustWorkerImpl()
    impl.agent = agent
    let v = justImplNewWrapper(h, "Worker", impl, newTarget: newTarget)
    if v.isException { return v }
    agent.impl = impl
    rs.agents.append(agent)
    justWorkerStartThread(agent)
    return v
}

/// The creating runtime's options (copied into the worker's).
nonisolated enum JustWorkerOptionsBox {
    static func current(_ h: JustHeapPtr) -> JustOptions {
        if let o = justLoopStateIfAny(h)?.pointee.owner {
            return Unmanaged<JustRuntime>.fromOpaque(o).takeUnretainedValue().options
        }
        if let rt = JustRuntime.current, rt.heap == h { return rt.options }
        var o = JustOptions()
        o.poisonFreed = h.pointee.poison
        return o
    }
}

nonisolated func justImpl_Worker_terminate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let w = worker(o)
    w.agent?.terminate()
    w.ended = true
    w.updateRoot(h)
}

nonisolated private func justWorkerPost(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue, _ transfer: JustValueList) {
    let w = worker(o)
    guard let p = justWorkerClone(h, message, transfer: UnsafeBufferPointer(start: transfer.ptr, count: Int(transfer.count))) else { return }
    guard let a = w.agent, !w.ended else { return }
    a.toWorker { wh in justWorkerDeliverToScope(wh, p) }
}
nonisolated func justImpl_Worker_postMessage_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue,
                                               _ transfer: JustValueList) {
    justWorkerPost(h, o, message, transfer)
}
nonisolated func justImpl_Worker_postMessage_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue,
                                               _ options: JustIDLDict_StructuredSerializeOptions) {
    justWorkerPost(h, o, message, options.transfer)
}
nonisolated func justImpl_Worker_get_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, worker(o), "message")
}
nonisolated func justImpl_Worker_set_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, worker(o), "message", v)
}
nonisolated func justImpl_Worker_get_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, worker(o), "messageerror")
}
nonisolated func justImpl_Worker_set_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, worker(o), "messageerror", v)
}
nonisolated func justImpl_Worker_get_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, worker(o), "error")
}
nonisolated func justImpl_Worker_set_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, worker(o), "error", v)
}

// MARK: Deliveries on the creating thread

/// A message from the worker, at its Worker object.
nonisolated func justWorkerDeliverToWorker(_ h: JustHeapPtr, _ agent: JustWorkerAgent, _ p: JustWorkerPayload) {
    guard !agent.isTerminated, let w = agent.impl, let o = w.obj, !w.ended else { return }
    let keep = w.value()
    justWorkerInRealm(h, of: o) { justWorkerFireMessage(h, w, p) }
    justFree(h, keep)
}

/// An error the worker global did not cancel: ErrorEvent at the Worker, then the host.
nonisolated func justWorkerDeliverError(_ h: JustHeapPtr, _ agent: JustWorkerAgent, _ r: JustWorkerError) {
    guard !agent.isTerminated, let w = agent.impl, let o = w.obj else { return }
    let keep = w.value()
    var canceled = false
    justWorkerInRealm(h, of: o) {
        guard let (ev, e) = justNewErrorEvent(h, r, error: .null, cancelable: true) else { return }
        canceled = justDispatchEvent(h, w, ev, e) == false
        justFree(h, ev)
    }
    justFree(h, keep)
    if !canceled { agent.host?.workerUncaughtError(r, worker: agent.info) }
}

/// The script could not be fetched (or is cross-origin): a simple `error` Event at the Worker.
nonisolated func justWorkerDeliverLoadError(_ h: JustHeapPtr, _ agent: JustWorkerAgent) {
    guard !agent.isTerminated, let w = agent.impl, let o = w.obj else { return }
    let keep = w.value()
    justWorkerInRealm(h, of: o) { justFireSimpleEvent(h, w, "error") }
    w.ended = true
    w.updateRoot(h)
    justFree(h, keep)
}

// MARK: - ErrorEvent

nonisolated final class JustErrorEventImpl: JustEventImpl {
    var message: JustValue = .undefined               // owned string
    var filename: JustValue = .undefined              // owned string
    var lineno: UInt32 = 0, colno: UInt32 = 0
    var error: JustValue = .undefined                 // owned
    override func release(_ h: JustHeapPtr) {
        super.release(h)
        let a = message, b = filename, c = error
        message = .undefined; filename = .undefined; error = .undefined
        justFree(h, a); justFree(h, b); justFree(h, c)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, message); justVisitValue(visit, ctx, filename); justVisitValue(visit, ctx, error)
    }
}

@inline(__always) nonisolated private func errev(_ o: UnsafeMutablePointer<JustObject>) -> JustErrorEventImpl {
    justImplOf(o, JustErrorEventImpl.self)
}

nonisolated func justImpl_ErrorEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                 _ d: JustIDLDict_ErrorEventInit) -> JustValue {
    let e = JustErrorEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.message = d.message.isString ? justDupped(d.message) : justNewString(h, "")
    e.filename = d.filename.isString ? justDupped(d.filename) : justNewString(h, "")
    e.lineno = d.lineno
    e.colno = d.colno
    e.error = justDupped(d.error)
    return justImplNewWrapper(h, "ErrorEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_ErrorEvent_get_message(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(errev(o).message) }
nonisolated func justImpl_ErrorEvent_get_filename(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(errev(o).filename) }
nonisolated func justImpl_ErrorEvent_get_lineno(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { errev(o).lineno }
nonisolated func justImpl_ErrorEvent_get_colno(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { errev(o).colno }
nonisolated func justImpl_ErrorEvent_get_error(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(errev(o).error) }
