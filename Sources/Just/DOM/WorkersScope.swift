// DOM/WorkersScope.swift — DOM-23: the worker side. The worker thread (its own JustRuntime, globalScope .worker, BRG-02
// loop), WorkerGlobalScope / DedicatedWorkerGlobalScope members of the worker global ([Global] rows of dom23.idl),
// WorkerLocation, WorkerNavigator, importScripts, postMessage, close, and "report an exception" in a worker.
//
// The global is not an IDL wrapper: its listener list is `JustWorkerScope.target` (a JustEventTargetImpl whose `obj`
// is the global, never rooted), handed to dispatch / addEventListener by this realm's `JustEventPathProvider`.

import Foundation

// MARK: - Scope state (worker thread)

nonisolated final class JustWorkerScope {
    let agent: JustWorkerAgent
    let target = JustEventTargetImpl()
    /// The worker's URL after the main script's fetch (location, base URL for importScripts / nested workers).
    var url: String
    var parsedURL: WHATWGURL
    unowned(unsafe) let runtime: JustRuntime
    let contextID: UInt32
    var reporting = false
    var languagesArray: JustValue = .undefined        // owned frozen array

    init(agent: JustWorkerAgent, runtime: JustRuntime, contextID: UInt32, global: UnsafeMutablePointer<JustObject>) {
        self.agent = agent; self.runtime = runtime; self.contextID = contextID
        url = agent.info.url
        parsedURL = WHATWGURL.parse(agent.info.url, base: nil as String?) ?? WHATWGURL.parse("about:blank", base: nil as String?)!
        target.obj = global
    }
    func setURL(_ s: String) {
        url = s
        if let u = WHATWGURL.parse(s, base: nil as String?) { parsedURL = u }
    }
    func release(_ h: JustHeapPtr) {
        target.removeAllListeners(h)
        target.obj = nil
        let a = languagesArray; languagesArray = .undefined; justFree(h, a)
    }
}

/// The worker global's listener store (no tree).
nonisolated final class JustWorkerScopeProvider: JustEventPathProvider {
    let scope: JustWorkerScope
    init(_ s: JustWorkerScope) { scope = s }
    func listenerStore(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl? {
        o == scope.target.obj ? scope.target : nil
    }
}

nonisolated func justWorkerScopeOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustWorkerScope? {
    guard let r = h.pointee.realms[Int(o.pointee.realm)] else { return nil }
    return justHostStateIfAny(r)?.workers?.scope
}

// MARK: - The worker thread

nonisolated func justWorkerStartThread(_ agent: JustWorkerAgent) {
    let t = Thread { justWorkerMain(agent) }
    t.name = "just.worker.\(agent.info.id)"
    t.stackSize = 32 << 20
    t.qualityOfService = .userInitiated
    t.start()
}

nonisolated private func justWorkerMain(_ agent: JustWorkerAgent) {
    if agent.isTerminated { agent.finish(); return }
    let rt = JustRuntime(options: agent.options)
    let ctx = rt.newContext()
    let h = rt.heap
    ctx.installTimers()
    let realm = h.pointee.realm
    let rs = justWorkerRealmState(realm)
    rs.host = agent.host
    let scope = JustWorkerScope(agent: agent, runtime: rt, contextID: ctx.id, global: realm.pointee.global)
    rs.scope = scope
    justSetEventPathProvider(realm, JustWorkerScopeProvider(scope))
    rt.interruptHook = { agent.isTerminated }
    rt.onError = { e in justWorkerReportException(h, scope, e) }
    agent.openInside(JustWorkerPort(h))
    agent.host?.workerStarted(agent.info, runtime: rt, context: ctx)

    var script: JustWorkerScript? = nil
    if !agent.blocked && !agent.isTerminated { script = justWorkerLoad(agent, agent.info.url, .worker) }
    if let script, !agent.isTerminated {
        scope.setURL(script.url)
        if agent.info.type == .module {
            ctx.setModuleLoader { spec, ref in
                guard let u = WHATWGURL.parse(spec, base: ref ?? scope.url) else { return .failure(message: "Importing a module script failed.") }
                guard let s = justWorkerLoad(agent, u.href, .module) else { return .failure(message: "Importing a module script failed.") }
                return .source(url: s.url, text: s.source)
            }
            let p = ctx.evaluateModule(source: script.source, url: script.url)
            rt.drainMicrotasks()
            if p.isException { justWorkerReportPending(h, scope) }
            else {
                if ctx.promiseStatus(p) == .rejected, let reason = ctx.promiseResult(p) {
                    justWorkerReportException(h, scope, reason); ctx.release(reason)
                }
                ctx.release(p)
            }
        } else {
            let r = ctx.eval(source: script.source, filename: script.url)
            if r.isException { justWorkerReportPending(h, scope) } else { ctx.release(r) }
            rt.drainMicrotasks()
        }
        if !justLoopTerminated(h) {
            rt.runLoop(until: .condition({ agent.isTerminated || agent.closing }))
        }
    } else if !agent.isTerminated {
        agent.toCreator { ph in justWorkerDeliverLoadError(ph, agent) }
    }
    // The creator may still post (w.postMessage on its thread) while this heap is torn down: close the port first,
    // or a post lands in a destroyed task queue (the WorkersTests crash under JUST_POISON).
    agent.closeInside()
    agent.host?.workerEnding(agent.info, runtime: rt)
    if justHasException(h) { ctx.release(ctx.takeException()) }
    rt.interruptHook = nil
    rt.onError = nil
    rt.teardown()
    agent.finish()
}

/// data: URLs are decoded here; every other URL is fetched by the host (none: a network error).
nonisolated private func justWorkerLoad(_ agent: JustWorkerAgent, _ url: String, _ kind: JustWorkerScriptKind) -> JustWorkerScript? {
    // data: URLs need no fetch: the engine decodes them (Foundation's data: loader); everything else is the host's.
    if url.hasPrefix("data:") {
        guard let u = URL(string: url), let d = try? Data(contentsOf: u) else { return nil }
        return JustWorkerScript(source: String(decoding: d, as: UTF8.self), url: url)
    }
    return agent.host?.loadWorkerScript(url: url, kind: kind, worker: agent.info)
}

/// Worker thread: a message from the creator, at the global.
nonisolated func justWorkerDeliverToScope(_ h: JustHeapPtr, _ p: JustWorkerPayload) {
    guard let scope = justHostStateIfAny(h.pointee.realm)?.workers?.scope, let g = scope.target.obj,
          !scope.agent.closing, !scope.agent.isTerminated else { return }
    justWorkerInRealm(h, of: g) { justWorkerFireMessage(h, scope.target, p) }
}

// MARK: - Report an exception (HTML §8.1.4.6 for a worker global)

nonisolated private func justWorkerReportPending(_ h: JustHeapPtr, _ scope: JustWorkerScope) {
    guard let e = justTakeCatchableException(h) else { return }       // a termination stays pending
    justWorkerReportException(h, scope, e)
    justFree(h, e)
}

/// A string property of an error-like object ("" when absent / throwing).
nonisolated private func justWorkerProp(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: StaticString) -> JustValue {
    let v = justGet(h, o, justStaticAtom(h, n))
    if v.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return .undefined }
    return v
}
nonisolated private func justWorkerString(_ h: JustHeapPtr, _ v: JustValue) -> String {
    if let s = justToSwiftString(h, v) { return s }
    if let x = justTakeCatchableException(h) { justFree(h, x) }
    return ""
}

/// `e` borrowed. Fires ErrorEvent at the global; not canceled -> posted to the Worker object.
nonisolated func justWorkerReportException(_ h: JustHeapPtr, _ scope: JustWorkerScope, _ e: JustValue) {
    if scope.agent.isTerminated || justLoopTerminated(h) { return }
    var r = JustWorkerError(message: "", filename: scope.url, lineno: 0, colno: 0)
    if e.isObj {
        let o = e.objPtr
        let m = justWorkerProp(h, o, "message")
        let n = justWorkerProp(h, o, "name")
        if !m.isUndefined {
            let name = n.isUndefined ? "" : justWorkerString(h, n)
            r.message = (name.isEmpty ? "" : name + ": ") + justWorkerString(h, m)
        } else {
            r.message = justWorkerString(h, e)
        }
        justFree(h, m); justFree(h, n)
        let u = justWorkerProp(h, o, "sourceURL")
        if u.isString { r.filename = justWorkerString(h, u) }
        justFree(h, u)
        for (k, set) in [("line" as StaticString, { (x: Int) in r.lineno = x }), ("column", { r.colno = $0 })] {
            let v = justWorkerProp(h, o, k)
            if v.isNumber { let d = v.number; if d.isFinite && d >= 0 { set(Int(min(d, 4_294_967_295))) } }
            justFree(h, v)
        }
    } else {
        r.message = justWorkerString(h, e)
    }
    r.message = "Uncaught " + r.message
    var canceled = false
    if !scope.reporting, let g = scope.target.obj {
        scope.reporting = true
        justWorkerInRealm(h, of: g) {
            if let (ev, ei) = justNewErrorEvent(h, r, error: e, cancelable: true) {
                canceled = justDispatchEvent(h, scope.target, ev, ei) == false
                justFree(h, ev)
            }
        }
        scope.reporting = false
    }
    if !canceled {
        let agent = scope.agent
        agent.toCreator { ph in justWorkerDeliverError(ph, agent, r) }
    }
}

// MARK: - WorkerGlobalScope

nonisolated private func scopeOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustWorkerScope? {
    justWorkerScopeOf(h, o)
}

/// The listener store of the global, or a store that is never dispatched to (a worker-scope realm made without a
/// worker: `JustOptions.globalScope = .worker` with no Worker behind it).
nonisolated private func scopeTarget(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl {
    if let s = scopeOf(h, o) { return s.target }
    let r = h.pointee.realms[Int(o.pointee.realm)] ?? h.pointee.realm
    let rs = justWorkerRealmState(r)
    if let s = rs.detached { return s }
    let t = JustEventTargetImpl()
    t.obj = o
    rs.detached = t
    justSetEventPathProvider(r, JustDetachedScopeProvider(t))
    return t
}

nonisolated final class JustDetachedScopeProvider: JustEventPathProvider {
    let target: JustEventTargetImpl
    init(_ t: JustEventTargetImpl) { target = t }
    func listenerStore(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustEventTargetImpl? {
        o == target.obj ? target : nil
    }
}

nonisolated func justImpl_WorkerGlobalScope_get_self(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(.obj(o))
}

nonisolated final class JustWorkerLocationImpl: JustWrapperImpl {
    let url: WHATWGURL
    init(_ u: WHATWGURL) { url = u }
}
nonisolated final class JustWorkerNavigatorImpl: JustWrapperImpl {
    let profile: JustNavigatorProfile
    var languages: JustValue = .undefined             // owned frozen array
    init(_ p: JustNavigatorProfile) { profile = p }
    override func release(_ h: JustHeapPtr) { let a = languages; languages = .undefined; justFree(h, a) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, languages) }
}

nonisolated func justImpl_WorkerGlobalScope_get_location(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let u = scopeOf(h, o)?.parsedURL ?? WHATWGURL.parse("about:blank", base: nil as String?)!
    return justImplNewWrapper(h, "WorkerLocation", JustWorkerLocationImpl(u))
}
nonisolated func justImpl_WorkerGlobalScope_get_navigator(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "WorkerNavigator", JustWorkerNavigatorImpl(scopeOf(h, o)?.agent.navigator ?? JustNavigatorProfile()))
}

/// importScripts (HTML §10.2.6.4, classic scripts): every URL parsed first (SyntaxError), then each fetched and run
/// in order; a failed fetch = NetworkError (app glue text); a script's exception propagates.
nonisolated func justImpl_WorkerGlobalScope_importScripts(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ urls: JustValueList) {
    guard let scope = scopeOf(h, o) else { _ = justThrowDOMException(h, "NetworkError", "Importing a module script failed."); return }
    var list: [String] = []
    for i in 0..<Int(urls.count) {
        guard let s = justToSwiftString(h, urls.ptr.unsafelyUnwrapped[i]) else { return }
        guard let u = WHATWGURL.parse(s, base: scope.url) else { _ = justThrowDOMException(h, "SyntaxError", justWorkerBadURLText); return }
        list.append(u.href)
    }
    for u in list {
        guard let script = justWorkerLoad(scope.agent, u, .importScripts) else {
            _ = justThrowDOMException(h, "NetworkError", "Importing a module script failed.")
            return
        }
        guard let ctx = scope.runtime.context(for: scope.contextID) else { return }
        let r = ctx.eval(source: script.source, filename: script.url)
        if r.isException { return }
        justFree(h, r)
    }
}

nonisolated func justImpl_WorkerGlobalScope_get_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, scopeTarget(h, o), "error")
}
nonisolated func justImpl_WorkerGlobalScope_set_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, scopeTarget(h, o), "error", v, kind: .onError)
}
nonisolated func justImpl_WorkerGlobalScope_get_onlanguagechange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, scopeTarget(h, o), "languagechange") }
nonisolated func justImpl_WorkerGlobalScope_set_onlanguagechange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, scopeTarget(h, o), "languagechange", v) }
nonisolated func justImpl_WorkerGlobalScope_get_onoffline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, scopeTarget(h, o), "offline") }
nonisolated func justImpl_WorkerGlobalScope_set_onoffline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, scopeTarget(h, o), "offline", v) }
nonisolated func justImpl_WorkerGlobalScope_get_ononline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, scopeTarget(h, o), "online") }
nonisolated func justImpl_WorkerGlobalScope_set_ononline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, scopeTarget(h, o), "online", v) }
nonisolated func justImpl_WorkerGlobalScope_get_onrejectionhandled(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, scopeTarget(h, o), "rejectionhandled") }
nonisolated func justImpl_WorkerGlobalScope_set_onrejectionhandled(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, scopeTarget(h, o), "rejectionhandled", v) }
nonisolated func justImpl_WorkerGlobalScope_get_onunhandledrejection(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, scopeTarget(h, o), "unhandledrejection") }
nonisolated func justImpl_WorkerGlobalScope_set_onunhandledrejection(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, scopeTarget(h, o), "unhandledrejection", v) }

// MARK: - DedicatedWorkerGlobalScope

nonisolated func justImpl_DedicatedWorkerGlobalScope_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, scopeOf(h, o)?.agent.info.name ?? "")
}

nonisolated private func justScopePost(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue, _ transfer: JustValueList) {
    guard let p = justWorkerClone(h, message, transfer: UnsafeBufferPointer(start: transfer.ptr, count: Int(transfer.count))) else { return }
    guard let agent = scopeOf(h, o)?.agent else { return }   // after close(): still delivered (app behaviour)
    agent.toCreator { ph in justWorkerDeliverToWorker(ph, agent, p) }
}
nonisolated func justImpl_DedicatedWorkerGlobalScope_postMessage_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue,
                                                                   _ transfer: JustValueList) {
    justScopePost(h, o, message, transfer)
}
nonisolated func justImpl_DedicatedWorkerGlobalScope_postMessage_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ message: JustValue,
                                                                   _ options: JustIDLDict_StructuredSerializeOptions) {
    justScopePost(h, o, message, options.transfer)
}
/// close(): the closing flag; the loop ends after the running task (queued tasks are discarded).
nonisolated func justImpl_DedicatedWorkerGlobalScope_close(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    scopeOf(h, o)?.agent.closing = true
}
nonisolated func justImpl_DedicatedWorkerGlobalScope_get_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, scopeTarget(h, o), "message") }
nonisolated func justImpl_DedicatedWorkerGlobalScope_set_onmessage(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, scopeTarget(h, o), "message", v) }
nonisolated func justImpl_DedicatedWorkerGlobalScope_get_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, scopeTarget(h, o), "messageerror") }
nonisolated func justImpl_DedicatedWorkerGlobalScope_set_onmessageerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, scopeTarget(h, o), "messageerror", v) }

// MARK: - WorkerLocation

@inline(__always) nonisolated private func wloc(_ o: UnsafeMutablePointer<JustObject>) -> WHATWGURL { justImplOf(o, JustWorkerLocationImpl.self).url }
nonisolated func justImpl_WorkerLocation_get_href(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).href) }
nonisolated func justImpl_WorkerLocation_get_origin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).origin) }
nonisolated func justImpl_WorkerLocation_get_protocol(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).protocolGetter) }
nonisolated func justImpl_WorkerLocation_get_host(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).hostGetter) }
nonisolated func justImpl_WorkerLocation_get_hostname(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).hostnameGetter) }
nonisolated func justImpl_WorkerLocation_get_port(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).portGetter) }
nonisolated func justImpl_WorkerLocation_get_pathname(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).pathname) }
nonisolated func justImpl_WorkerLocation_get_search(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).search) }
nonisolated func justImpl_WorkerLocation_get_hash(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wloc(o).hash) }

// MARK: - WorkerNavigator

@inline(__always) nonisolated private func wnav(_ o: UnsafeMutablePointer<JustObject>) -> JustWorkerNavigatorImpl { justImplOf(o, JustWorkerNavigatorImpl.self) }
nonisolated func justImpl_WorkerNavigator_get_appCodeName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.appCodeName) }
nonisolated func justImpl_WorkerNavigator_get_appName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.appName) }
nonisolated func justImpl_WorkerNavigator_get_appVersion(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.appVersion) }
nonisolated func justImpl_WorkerNavigator_get_platform(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.platform) }
nonisolated func justImpl_WorkerNavigator_get_product(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.product) }
nonisolated func justImpl_WorkerNavigator_get_userAgent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.userAgent) }
nonisolated func justImpl_WorkerNavigator_get_vendor(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.vendor) }
nonisolated func justImpl_WorkerNavigator_get_language(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, wnav(o).profile.language) }
nonisolated func justImpl_WorkerNavigator_get_onLine(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { wnav(o).profile.onLine }
nonisolated func justImpl_WorkerNavigator_get_hardwareConcurrency(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 { wnav(o).profile.hardwareConcurrency }
/// FrozenArray<DOMString>: one frozen array per navigator object.
nonisolated func justImpl_WorkerNavigator_get_languages(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let n = wnav(o)
    if n.languages.isObj { return justDupped(n.languages) }
    var vals = n.profile.languages.map { justNewString(h, $0) }
    let a = vals.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress ?? UnsafePointer(bitPattern: 8)!, $0.count, consume: true) }
    vals = []
    if a.isException { return a }
    _ = justSetIntegrity(h, a.objPtr, .frozen)
    n.languages = justDupped(a)
    return a
}
