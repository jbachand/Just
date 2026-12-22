// DOM/Fetch.swift — BRG-10b: the global `fetch()` and `navigator.sendBeacon` over BRG-09's Request / Response records
// and BRG-10a's request-header / CORS rules (Net/RequestHeaders.swift, Net/CORS.swift).
//
// Shape (JeffJSFetchBridge's prepare -> run -> finish, without its JS glue): `fetch(input, init)` runs the realm's
// Request constructor steps (`justImpl_Request_constructor`, so argument conversion and every constructor error is
// BRG-09's), snapshots the request into a `JustFetchJob` and runs Fetch "main fetch" on the runtime thread:
//   * scheme fetch: about:blank, blob: (the realm's `JustBlobURLHost.resolveObjectURL`), data: (the data: URL
//     processor below); every local answer is posted as a host task too, so a fetch never settles synchronously;
//   * http(s): one `JustFetchHost` hop per request (Net/FetchHost.swift), answered on any thread and posted back as
//     host task kind 10 (`justFetchTaskKind`) through the realm's `JustFetchRealmState` (a closed state refuses);
//   * response tainting basic / cors / opaque (+ opaqueredirect for `redirect: "manual"`), CORS preflight (OPTIONS hop)
//     with the per-realm `JustPreflightCache`, CORS check, Access-Control-Expose-Headers filtering;
//   * redirects followed by the engine (JustCORS.redirect: 20 hops, method rewrite, header strip, tainted origin);
//   * credentials: a configured `JustCookieJar` gets every hop's Set-Cookie and supplies `Cookie` (Fetch "include
//     credentials": include, or same-origin while the tainting is basic); without a jar the host keeps cookies;
//   * Referer / Sec-Fetch-* (JustRequestHeaders), Origin (cors tainting or a non-GET/HEAD request), Accept;
//   * keepalive: 64 KiB of keepalive bodies in flight per realm (Fetch §4.6), not cancelled at realm teardown (the
//     answer is dropped then); navigator.sendBeacon = Beacon §3.2 on the same path, no promise.
//   * AbortSignal (BRG-07): an aborted signal rejects at once with its reason; a later abort cancels the hop and
//     rejects with the reason (the response is delivered whole, so an abort after resolution does nothing).
// The body is read whole and kept as bytes on the response record; Response.body is a stream over them (StreamsBody.swift).
//
// Texts (owner rule, 2026-12-10): JeffJS's. Network errors are TypeErrors carrying JeffJSFetchBridge's messages
// ("Failed to fetch: CORS check failed ...", "Failed to fetch: redirect was not followed (redirect: \"error\")",
// "Failed to fetch: keepalive request bodies in flight exceed 65536 bytes", the preflight texts, BRG-10a's
// JustCORS ones); where JeffJS had none the polyfill's plain "Failed to fetch" (no host, unsupported scheme, data: /
// blob: failures). sendBeacon's texts are the app's BeaconAPI.swift ("This URL is invalid", "Beacons can only be sent
// over HTTP(S)", "Beacons cannot send ReadableStream body").
// Not done: Cache API (`caches`), integrity metadata, ranges on blob:, upload/response streams (BRG-20), HTTP cache
// semantics beyond passing `cache` to the host, a keepalive request's redirects after its realm is gone (not followed).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Host task kind of a fetch hop's answer (payload = retained `JustFetchDelivery`).
nonisolated let justFetchTaskKind: UInt16 = 10
/// First host-op index of `fetch` (timers 0..<0x100, atob / btoa from 0x100).
nonisolated let justFetchOpBase = 0x280
/// Fetch §4.6 keepalive quota per fetch group (= per realm here).
nonisolated let justFetchKeepaliveQuota = 65_536

// MARK: - Public settings

/// Per-realm fetch configuration (`JustContext.fetchSettings`).
nonisolated public final class JustFetchSettings {
    /// The process-wide default transport (just-cli installs `JustURLSessionFetchHost`); nil = http(s) fails.
    nonisolated(unsafe) public static var defaultHost: JustFetchHost?
    /// This realm's transport; nil = `defaultHost`.
    public var host: JustFetchHost?
    /// The page's cookie jar: the engine attaches / stores cookies on every hop. nil = the host's own cookies.
    public var cookieJar: JustCookieJar?
    /// Enforce CORS for cross-origin requests (JeffJS `setEnforceCORS`).
    public var enforceCORS = true
    /// The document URL (Referer / Sec-Fetch-Site / origin); nil = `JustContext.baseURL`.
    public var documentURL: String?
    /// Explicit document origin ("scheme://host[:port]"); nil = the document URL's.
    public var origin: String?
    /// The document's referrer policy (`.empty` = strict-origin-when-cross-origin).
    public var referrerPolicy: JustReferrerPolicy = .empty
    /// Emit Referer / Sec-Fetch-* (false = JeffJS's legacy: none).
    public var sendsRequestMetadata = true
    /// User-Agent added to every hop when set (else the host's).
    public var userAgent: String?
    init() {}
}

nonisolated extension JustContext {
    /// BRG-10b: this realm's fetch configuration (made on first use).
    public var fetchSettings: JustFetchSettings {
        live()
        return justFetchState(h, realm).settings
    }
}

/// The blob URL store's lookup for fetch (default: none).
nonisolated public extension JustBlobURLHost {
    func resolveObjectURL(_ url: String) -> JustBlobContents? { nil }
}

// MARK: - Realm state

/// Per-realm fetch state; also the cross-thread port host answers go through.
nonisolated final class JustFetchRealmState: @unchecked Sendable {
    let settings = JustFetchSettings()
    private let lock = NSLock()
    private var heap: JustHeapPtr?            // nil = closed (posts refused)
    var realm: JustRealmPtr
    var jobs: [Int: JustFetchJob] = [:]
    var nextJobID = 1
    var keepaliveBytes = 0
    var preflight = JustPreflightCache()

    init(heap: JustHeapPtr, realm: JustRealmPtr) { self.heap = heap; self.realm = realm }

    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return heap != nil }

    /// Any thread: queue `d` for the runtime thread. False once the realm is gone.
    @discardableResult
    func post(_ d: JustFetchDelivery) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let h = heap else { return false }
        justPostTask(h, kind: justFetchTaskKind, payload: Unmanaged.passRetained(d).toOpaque())
        return true
    }
    func close() { lock.lock(); heap = nil; lock.unlock() }

    var effectiveHost: JustFetchHost? { settings.host ?? JustFetchSettings.defaultHost }
}

nonisolated func justFetchState(_ h: JustHeapPtr, _ r: JustRealmPtr) -> JustFetchRealmState {
    let hs = justHostState(r)
    if let s = hs.fetch { return s }
    let s = JustFetchRealmState(heap: h, realm: r)
    hs.fetch = s
    return s
}

nonisolated private let justFetchIDLock = NSLock()
nonisolated(unsafe) private var justFetchNextHostID = 1
nonisolated func justFetchNewHostID() -> Int {
    justFetchIDLock.lock(); defer { justFetchIDLock.unlock() }
    let i = justFetchNextHostID; justFetchNextHostID += 1
    return i
}

/// Counts in-flight fetches on the heap's loop so `runLoop(.idle)` / just-cli wait for their answers.
nonisolated private func justFetchExternal(_ h: JustHeapPtr, _ d: Int) {
    justLoopState(h).pointee.external += d
}

// MARK: - Job

nonisolated enum JustFetchTainting { case basic, cors, opaque }

nonisolated final class JustFetchJob {
    let id: Int
    var promise: JustValue = .undefined       // owned; undefined for a beacon
    var nativeRequest: JustValue = .undefined // owned receiver for a pending XMLHttpRequest
    var nativeCompletion: ((JustHeapPtr, JustFetchResponse?) -> Void)?
    weak var signal: JustAbortSignalImpl?
    // request
    var method: String
    var url: WHATWGURL
    var headers: [(name: String, value: String)]
    var body: [UInt8]?
    var mode: String
    var credentials: String
    var cache: String
    var redirect: String
    var referrer: String                       // "client", "no-referrer" or a URL
    var referrerPolicy: String
    var destination: String
    var keepalive: Bool
    var forcePreflight = false
    // state
    var urlList: [WHATWGURL]
    var tainting = JustFetchTainting.basic
    var redirectState = JustCORS.RedirectState()
    var hostID = 0
    var preflight: JustCORS.Preflight? = nil
    var reserved = 0                           // keepalive bytes held
    var done = false

    init(id: Int, method: String, url: WHATWGURL, headers: [(name: String, value: String)], body: [UInt8]?,
         mode: String, credentials: String, cache: String, redirect: String, referrer: String, referrerPolicy: String,
         destination: String, keepalive: Bool) {
        self.id = id; self.method = method; self.url = url; self.headers = headers; self.body = body
        self.mode = mode; self.credentials = credentials; self.cache = cache; self.redirect = redirect
        self.referrer = referrer; self.referrerPolicy = referrerPolicy; self.destination = destination
        self.keepalive = keepalive; self.urlList = [url]
    }
}

/// One hop's answer on its way to the runtime thread.
nonisolated final class JustFetchDelivery {
    let state: JustFetchRealmState
    let jobID: Int
    let hostID: Int
    let result: Result<JustFetchHTTPResponse, JustFetchFailure>
    init(state: JustFetchRealmState, jobID: Int, hostID: Int, result: Result<JustFetchHTTPResponse, JustFetchFailure>) {
        self.state = state; self.jobID = jobID; self.hostID = hostID; self.result = result
    }
}

// MARK: - Install (host op on the global)

nonisolated func justFetchOpValue(_ h: JustHeapPtr, _ index: Int) -> JustValue {
    guard index == 0 else { return .undefined }
    return justNewBuiltinFunction(h, justFetchFn, name: justStaticAtom(h, "fetch"), length: 1)
}

/// Puts `fetch` on the current realm's global `g` (lazy entry, or a plain property).
nonisolated func justFetchInstall(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>, lazy: Bool) {
    let a = justStaticAtom(h, "fetch")
    if lazy {
        justLazyGlobalReserve(h, g, a, UInt32(justFetchOpBase) | JustIDLLazyWhat.hostOp << 16, flags: JP.cwe)
    } else {
        _ = justDefineValue(h, g, a, justFetchOpValue(h, 0), flags: JP.cwe)
    }
}

/// A TypeError value (created, not thrown).
nonisolated func justFetchTypeError(_ h: JustHeapPtr, _ message: String) -> JustValue {
    _ = justThrow(h, .typeError, message)
    return justTakeException(h)
}

nonisolated let justFetchFn: JustNativeFn = { hp, this, argv, argc, _ in
    let h = justHeap(hp)
    let t = JustValue(bits: this)
    if !t.isUndefinedOrNull {
        guard t.isObj, let r = h.pointee.realms[Int(t.objPtr.pointee.realm)], r.pointee.global == t.objPtr else {
            return justIDLPromiseResult(h, justIDLThrowThis(h, "Window", "fetch"))
        }
    }
    if justArgc(argc) < 1 { return justIDLPromiseResult(h, justIDLThrowNotEnoughArgs(h)) }
    return justIDLPromiseResult(h, justFetchStartFromJS(h, justArg(argv, argc, 0), justArg(argv, argc, 1)).bits)
}

/// fetch(input, init) steps 1-12: the promise (owned) or .exception (the caller rejects with it).
nonisolated func justFetchStartFromJS(_ h: JustHeapPtr, _ v0: JustValue, _ v1: JustValue) -> JustValue {
    guard let reqID = justIDLInterfaceId(h, "Request") else { return justThrow(h, .typeError, "Type error") }
    var a0 = JustIDLUnion()
    defer { justIDLUnionFree(h, &a0) }
    if justIDLImplements(h, v0, reqID) {
        a0.tag = 0; a0.value = justDupped(v0)
    } else {
        let s = justIDLToUSVString(h, v0)
        if s.isException { return s }
        a0.tag = 1; a0.value = s
    }
    var a1 = JustIDLDict_RequestInit()
    if !justIDLConvert_RequestInit(h, v1, &a1) { return .exception }
    defer { justIDLFree_RequestInit(h, &a1) }
    let reqObj = justImpl_Request_constructor(h, .undefined, a0, a1)
    if reqObj.isException { return reqObj }
    defer { justFree(h, reqObj) }
    let r = justFetchRequestOf(reqObj.objPtr)

    let p = justNewPromiseValue(h)
    let sig = justFetchSignalImpl(h, r.signal)
    if let s = sig, s.aborted {
        justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justDupped(s.reason))
        return p
    }
    if r.streamBody {       // WebKit has no streaming upload
        justFree(h, p)
        return justThrowDOMException(h, "NotSupportedError", "ReadableStream uploading is not supported")
    }
    let state = justFetchState(h, h.pointee.realm)
    let job = justFetchMakeJob(state, r)
    job.promise = justDupped(p)
    job.signal = sig
    if let s = sig {
        s.algorithms.append({ [weak job, weak state] hh in
            guard let job, let state, !job.done else { return }
            let reason = job.signal.map { justDupped($0.reason) } ?? justFetchTypeError(hh, "Failed to fetch")
            if job.hostID != 0 { state.effectiveHost?.cancelFetch(id: job.hostID) }
            justFetchFinish(hh, state, job, rejectWith: reason)
        })
    }
    justFetchBegin(h, state, job)
    return p
}

nonisolated func justFetchSignalImpl(_ h: JustHeapPtr, _ v: JustValue) -> JustAbortSignalImpl? {
    guard v.isObj, let id = justIDLInterfaceId(h, "AbortSignal"), justIDLImplements(h, v, id) else { return nil }
    return justImplOf(v.objPtr, JustAbortSignalImpl.self)
}

nonisolated private func justFetchEnum(_ values: [StaticString], _ i: Int) -> String {
    i >= 0 && i < values.count ? values[i].description : ""
}

nonisolated func justFetchMakeJob(_ state: JustFetchRealmState, _ r: JustFetchRequest) -> JustFetchJob {
    let id = state.nextJobID; state.nextJobID += 1
    return JustFetchJob(id: id, method: justFetchLatin1String(r.method), url: r.url,
                        headers: r.headers.list.map { (justFetchLatin1String($0.name), justFetchLatin1String($0.value)) },
                        body: r.body,
                        mode: justFetchEnum(justIDLEnum_RequestMode, r.mode),
                        credentials: justFetchEnum(justIDLEnum_RequestCredentials, r.credentials),
                        cache: justFetchEnum(justIDLEnum_RequestCache, r.cache),
                        redirect: justFetchEnum(justIDLEnum_RequestRedirect, r.redirect),
                        referrer: r.referrer,
                        referrerPolicy: justFetchEnum(justIDLEnum_ReferrerPolicy, r.referrerPolicy),
                        destination: justFetchEnum(justIDLEnum_RequestDestination, r.destination),
                        keepalive: r.keepalive)
}

// MARK: - Main fetch

/// Registers the job and starts it (keepalive quota first). Runtime thread, the job's realm current.
nonisolated func justFetchBegin(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob) {
    justSetTaskHandler(h, kind: justFetchTaskKind, justFetchTask)
    state.jobs[job.id] = job
    justFetchExternal(h, 1)
    if job.keepalive, let b = job.body {
        if state.keepaliveBytes + b.count > justFetchKeepaliveQuota {
            justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch: keepalive request bodies in flight exceed 65536 bytes")))
            return
        }
        state.keepaliveBytes += b.count
        job.reserved = b.count
    }
    justFetchMain(h, state, job)
}

nonisolated func justFetchDocumentURL(_ h: JustHeapPtr, _ state: JustFetchRealmState) -> String? {
    state.settings.documentURL ?? justHostStateIfAny(state.realm)?.fetchBaseURL
}

/// The document origin used for CORS / Origin (nil = no client: nothing is cross-origin).
nonisolated func justFetchDocumentOrigin(_ h: JustHeapPtr, _ state: JustFetchRealmState) -> String? {
    if let o = state.settings.origin { return o }
    guard let d = justFetchDocumentURL(h, state), let u = WHATWGURL.parse(d) else { return nil }
    return u.scheme == "file" ? "file://" : u.origin
}

nonisolated func justFetchMain(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob) {
    let cur = job.url
    let docOrigin = justFetchDocumentOrigin(h, state)
    let corsOn = state.settings.enforceCORS && docOrigin != nil
    let isHTTP = cur.scheme == "http" || cur.scheme == "https"
    if !corsOn || (cur.origin == docOrigin && job.tainting == .basic) || cur.scheme == "data" || job.mode == "navigate" {
        justFetchScheme(h, state, job)
    } else if job.mode == "same-origin" {
        justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch: request mode is 'same-origin' but the URL is cross-origin")))
    } else if job.mode == "no-cors" {
        if job.redirect != "follow" {
            justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch")))
            return
        }
        job.tainting = .opaque
        justFetchScheme(h, state, job)
    } else if !isHTTP {
        justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch")))
    } else {
        if cur.includesCredentials {
            justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "A cross-origin request URL cannot contain credentials")))
            return
        }
        job.tainting = .cors
        justFetchHTTP(h, state, job, docOrigin: docOrigin)
    }
}

nonisolated func justFetchDeliverLocal(_ state: JustFetchRealmState, _ job: JustFetchJob,
                                       _ result: Result<JustFetchHTTPResponse, JustFetchFailure>) {
    job.hostID = 0
    state.post(JustFetchDelivery(state: state, jobID: job.id, hostID: 0, result: result))
}

/// Fetch "scheme fetch".
nonisolated func justFetchScheme(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob) {
    let u = job.url
    let href = u.serialize(excludeFragment: true)
    switch u.scheme {
    case "about":
        if href == "about:blank" {
            justFetchDeliverLocal(state, job, .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: href,
                headers: [("Content-Type", "text/html;charset=utf-8")])))
        } else {
            justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch")))
        }
    case "blob":
        guard job.method == "GET", let host = justHostStateIfAny(state.realm)?.blobURLHost,
              let blob = host.resolveObjectURL(href) else {
            justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch")))
            return
        }
        var hs: [(name: String, value: String)] = [("Content-Length", String(blob.bytes.count))]
        if !blob.type.isEmpty { hs.append(("Content-Type", blob.type)) }
        justFetchDeliverLocal(state, job, .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: href, headers: hs, body: blob.bytes)))
    case "data":
        guard let d = justFetchDataURL(u) else {
            justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch")))
            return
        }
        justFetchDeliverLocal(state, job, .success(JustFetchHTTPResponse(status: 200, statusText: "OK", url: href,
            headers: [("Content-Type", d.mime)], body: d.body)))
    case "http", "https":
        justFetchHTTP(h, state, job, docOrigin: justFetchDocumentOrigin(h, state))
    default:
        justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch")))
    }
}

/// Fetch "include credentials" for the current hop.
@inline(__always) nonisolated func justFetchIncludesCredentials(_ job: JustFetchJob) -> Bool {
    job.credentials == "include" || (job.credentials == "same-origin" && job.tainting == .basic)
}

/// Fetch "HTTP fetch": a preflight first when the cors request needs one and the cache has none.
nonisolated func justFetchHTTP(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob, docOrigin: String?) {
    guard let host = state.effectiveHost else {
        justFetchDeliverLocal(state, job, .failure(JustFetchFailure(message: "Failed to fetch")))
        return
    }
    let origin = job.redirectState.originTainted ? "null" : (docOrigin ?? "null")
    if job.tainting == .cors, job.forcePreflight || JustCORS.needsPreflight(method: job.method, headers: job.headers),
       let pf = JustCORS.makePreflight(url: job.url.serialize(excludeFragment: true), method: job.method, headers: job.headers,
                                      origin: origin, credentials: job.credentials == "include",
                                      cache: &state.preflight, now: justLoopNow(h) / 1000) {
        job.preflight = pf
        var hs = pf.requestHeaders
        hs.append(("Accept", "*/*"))
        if let ua = state.settings.userAgent { hs.append(("User-Agent", ua)) }
        justFetchSend(state, job, host, JustFetchHTTPRequest(
            id: justFetchNewHostID(), url: job.url.serialize(excludeFragment: true), method: "OPTIONS", headers: hs, body: nil,
            mode: "cors", credentials: "omit", cache: "no-store", keepalive: job.keepalive, isPreflight: true,
            destination: job.destination, engineHandlesCookies: state.settings.cookieJar != nil))
        return
    }
    justFetchNetworkHop(h, state, job, host, docOrigin: docOrigin)
}

nonisolated func justFetchSend(_ state: JustFetchRealmState, _ job: JustFetchJob, _ host: JustFetchHost, _ req: JustFetchHTTPRequest) {
    job.hostID = req.id
    let jobID = job.id, hostID = req.id
    host.startFetch(req) { [state] result in
        state.post(JustFetchDelivery(state: state, jobID: jobID, hostID: hostID, result: result))
    }
}

nonisolated func justFetchHas(_ hs: [(name: String, value: String)], _ lname: String) -> Bool {
    hs.contains { $0.name.lowercased() == lname }
}

/// One request on the network (after any preflight).
nonisolated func justFetchNetworkHop(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob, _ host: JustFetchHost,
                                     docOrigin: String?) {
    let s = state.settings
    let href = job.url.serialize(excludeFragment: true)
    var hs = job.headers
    if !justFetchHas(hs, "accept") { hs.append(("Accept", "*/*")) }
    if let ua = s.userAgent, !justFetchHas(hs, "user-agent") { hs.append(("User-Agent", ua)) }
    if let o = docOrigin, job.tainting == .cors || (job.method != "GET" && job.method != "HEAD") {
        hs.append(("Origin", job.redirectState.originTainted ? "null" : o))
    }
    if s.sendsRequestMetadata, let target = JustNetURL(href) {
        let doc = justFetchDocumentURL(h, state).flatMap { JustNetURL($0) }
        let ref: JustRequestReferrer = job.referrer == "client" ? .client
            : job.referrer == "no-referrer" ? .noReferrer : (JustNetURL(job.referrer).map { .url($0) } ?? .client)
        JustRequestHeaders.apply(to: &hs, documentURL: doc, target: target, mode: job.mode, destination: job.destination,
                                 referrer: ref, policy: JustReferrerPolicy(rawValue: job.referrerPolicy) ?? .empty,
                                 documentPolicy: s.referrerPolicy,
                                 previousURLs: job.urlList.dropLast().compactMap { JustNetURL($0.serialize(excludeFragment: true)) })
    }
    if let jar = s.cookieJar, justFetchIncludesCredentials(job), let u = URL(string: href) {
        let address = justFetchDocumentURL(h, state)
        let sameSite: Bool
        if let initiator = address.flatMap({ JustNetURL($0) }), docOrigin != "null" {
            sameSite = job.urlList.allSatisfy { url in
                JustNetURL(url.serialize(excludeFragment: true)).map { JustRequestHeaders.sameSite(initiator, $0) } ?? false
            }
        } else {
            sameSite = address == nil && docOrigin == nil
        }
        if let c = jar.cookieHeader(for: u, sameSite: sameSite) { hs.append(("Cookie", c)) }
    }
    job.preflight = nil
    let credentials = justFetchIncludesCredentials(job) ? job.credentials : "omit"
    justFetchSend(state, job, host, JustFetchHTTPRequest(
        id: justFetchNewHostID(), url: href, method: job.method, headers: hs, body: job.body,
        mode: job.mode, credentials: credentials, cache: job.cache, keepalive: job.keepalive, isPreflight: false,
        destination: job.destination, engineHandlesCookies: s.cookieJar != nil))
}

// MARK: - Answers (runtime thread)

nonisolated let justFetchTask: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let h = justHeap(hp)
    let d = Unmanaged<JustFetchDelivery>.fromOpaque(payload).takeRetainedValue()
    guard run, d.state.isOpen, let job = d.state.jobs[d.jobID], !job.done, job.hostID == d.hostID else { return }
    let saved = h.pointee.realm
    let r = d.state.realm
    if r != saved { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(saved.pointee.index)] == saved { justEnterRealm(h, saved) } }
    switch d.result {
    case .failure(let f):
        justFetchFinish(h, d.state, job, rejectWith: justFetchTypeError(h, f.message.isEmpty ? "Failed to fetch" : f.message))
    case .success(let resp):
        justFetchProcess(h, d.state, job, resp)
    }
}

nonisolated func justFetchLowerMap(_ hs: [(name: String, value: String)]) -> [String: String] {
    var m: [String: String] = [:]
    for (n, v) in hs {
        let l = n.lowercased()
        if let e = m[l] { m[l] = e + ", " + v } else { m[l] = v }
    }
    return m
}

nonisolated func justFetchProcess(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob, _ resp: JustFetchHTTPResponse) {
    let docOrigin = justFetchDocumentOrigin(h, state)
    let map = justFetchLowerMap(resp.headers)
    let origin = job.redirectState.originTainted ? "null" : (docOrigin ?? "null")
    if let pf = job.preflight {
        job.preflight = nil
        switch JustCORS.checkPreflight(pf, status: resp.status, headers: map) {
        case .failure(let f): justFetchFinish(h, state, job, rejectWith: justFetchTypeError(h, f.message))
        case .success(let age):
            state.preflight.store(pf.cacheKey, maxAge: age, now: justLoopNow(h) / 1000)
            guard let host = state.effectiveHost else {
                justFetchFinish(h, state, job, rejectWith: justFetchTypeError(h, "Failed to fetch")); return
            }
            justFetchNetworkHop(h, state, job, host, docOrigin: docOrigin)
        }
        return
    }
    let href = job.url.serialize(excludeFragment: true)
    let isHTTP = job.url.scheme == "http" || job.url.scheme == "https"
    if isHTTP, let jar = state.settings.cookieJar, justFetchIncludesCredentials(job), let u = URL(string: href) {
        let lines = resp.headers.filter { $0.name.lowercased() == "set-cookie" }.map { $0.value }
        if !lines.isEmpty { jar.store(setCookieLines: lines, for: u) }
    }
    if job.tainting == .cors && !JustCORS.allowOriginOK(map, origin: origin, credentials: job.credentials == "include") {
        justFetchFinish(h, state, job, rejectWith: justFetchTypeError(h, JustCORS.corsCheckFailure(url: href, headers: map, origin: origin).message))
        return
    }
    if isHTTP, let cur = JustNetURL(href) {
        let verdict = JustCORS.redirect(status: resp.status, location: map["location"], redirectMode: job.redirect,
                                        current: cur, method: job.method, requestMode: job.mode, documentOrigin: nil,
                                        credentialsInclude: job.credentials == "include", responseHeaders: map,
                                        state: job.redirectState)
        switch verdict {
        case .notRedirect: break
        case .manual:
            let r = JustFetchResponse(headers: JustFetchHeaders(guardKind: .immutable))
            r.type = 5; r.status = 0; r.urlList = job.urlList.map { $0.serialize(excludeFragment: true) }
            justFetchResolve(h, state, job, r)
            return
        case .failure(let f):
            justFetchFinish(h, state, job, rejectWith: justFetchTypeError(h, f.message))
            return
        case .follow(let next):
            guard let nu = WHATWGURL.parse(map["location"] ?? "", base: job.url) ?? WHATWGURL.parse(next.url.string) else {
                justFetchFinish(h, state, job, rejectWith: justFetchTypeError(h, "Failed to fetch: redirect to an invalid URL"))
                return
            }
            if job.tainting == .cors && nu.includesCredentials {
                justFetchFinish(h, state, job, rejectWith: justFetchTypeError(h, "Failed to fetch: redirect URL contains credentials"))
                return
            }
            job.method = next.method
            if next.dropBody { job.body = nil }
            if !next.removeHeaders.isEmpty {
                let rm = Set(next.removeHeaders)
                job.headers.removeAll { rm.contains($0.name.lowercased()) }
            }
            job.redirectState = next.state
            job.url = nu
            job.urlList.append(nu)
            justFetchMain(h, state, job)
            return
        }
    }
    // Final response, filtered by the tainting.
    let r = JustFetchResponse(headers: JustFetchHeaders(guardKind: .immutable))
    r.urlList = job.urlList.map { $0.serialize(excludeFragment: true) }
    switch job.tainting {
    case .opaque:
        r.type = 4; r.status = 0; r.urlList = []
        justFetchResolve(h, state, job, r)
        return
    case .basic:
        r.type = 0
        for (n, v) in resp.headers where !JustCORS.forbiddenResponseHeaders.contains(n.lowercased()) {
            r.headers.list.append((justFetchHeaderBytes(n), justFetchHeaderBytes(v)))
        }
    case .cors:
        r.type = 1
        var exposed = JustCORS.safelistedResponseHeaders
        var all = false
        if let list = map["access-control-expose-headers"] {
            let names = list.split(separator: ",").map { justNetTrim(String($0)).lowercased() }
            if names.contains("*") && job.credentials != "include" { all = true }
            exposed.formUnion(names)
        }
        for (n, v) in resp.headers {
            let l = n.lowercased()
            if JustCORS.forbiddenResponseHeaders.contains(l) || !(all || exposed.contains(l)) { continue }
            r.headers.list.append((justFetchHeaderBytes(n), justFetchHeaderBytes(v)))
        }
    }
    r.status = UInt16(clamping: max(0, resp.status))
    r.statusText = justFetchHeaderBytes(resp.statusText)
    r.body = justFetchIsNullBodyStatus(r.status) || job.method == "HEAD" ? nil : resp.body
    justFetchResolve(h, state, job, r)
}

/// A header string as bytes: Latin-1 when every scalar fits, else UTF-8.
nonisolated func justFetchHeaderBytes(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(s.utf8.count)
    for u in s.unicodeScalars {
        if u.value > 0xFF { return Array(s.utf8) }
        out.append(UInt8(u.value))
    }
    return out
}

nonisolated func justFetchResolve(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob, _ r: JustFetchResponse) {
    if job.nativeCompletion != nil {
        justFetchFinish(h, state, job, rejectWith: nil, response: r)
        return
    }
    guard job.promise.isObj else { justFetchFinish(h, state, job, rejectWith: nil); return }
    let v = justNewResponseValue(h, r)
    if v.isException { justFetchFinish(h, state, job, rejectWith: justTakeException(h)); return }
    let p = job.promise
    job.promise = .undefined
    justFetchFinish(h, state, job, rejectWith: nil)
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: v)
    justFree(h, p)
}

/// Ends a job: releases its quota / loop count and settles the promise with `rejectWith` (consumed) when given.
nonisolated func justFetchFinish(_ h: JustHeapPtr, _ state: JustFetchRealmState, _ job: JustFetchJob, rejectWith: JustValue?,
                                 response: JustFetchResponse? = nil) {
    guard !job.done else { if let v = rejectWith { justFree(h, v) }; return }
    job.done = true
    state.jobs.removeValue(forKey: job.id)
    state.keepaliveBytes = max(0, state.keepaliveBytes - job.reserved)
    job.reserved = 0
    justFetchExternal(h, -1)
    let p = job.promise
    job.promise = .undefined
    if let v = rejectWith {
        if p.isObj { justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: v) } else { justFree(h, v) }
    }
    justFree(h, p)
    let receiver = job.nativeRequest
    let completion = job.nativeCompletion
    job.nativeRequest = .undefined
    job.nativeCompletion = nil
    completion?(h, response)
    justFree(h, receiver)
}

// MARK: - Teardown

/// Realm destroy / runtime teardown: pending promises are dropped, non-keepalive hops cancelled, posts refused.
nonisolated func justFetchReleaseRealm(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    guard let st = justHostStateIfAny(r)?.fetch else { return }
    st.close()
    let jobs = st.jobs
    st.jobs = [:]
    for (_, job) in jobs where !job.done {
        job.done = true
        if !job.keepalive, job.hostID != 0 { st.effectiveHost?.cancelFetch(id: job.hostID) }
        if justLoopStateIfAny(h) != nil { justFetchExternal(h, -1) }
        let p = job.promise; job.promise = .undefined; justFree(h, p)
        job.nativeCompletion = nil
        let receiver = job.nativeRequest; job.nativeRequest = .undefined; justFree(h, receiver)
    }
}

nonisolated func justFetchTeardown(_ h: JustHeapPtr) {
    for i in 0..<256 { if let r = h.pointee.realms[i] { justFetchReleaseRealm(h, r) } }
}

// MARK: - navigator.sendBeacon (Beacon §3.2)

nonisolated func justImpl_Navigator_sendBeacon(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ url: JustValue,
                                               _ data: JustValue) -> Bool {
    let state = justFetchState(h, h.pointee.realm)
    let s = justFetchSwift(h, url)
    let base = justFetchDocumentURL(h, state)
    guard let u = WHATWGURL.parse(s, base: base) else { _ = justThrow(h, .typeError, "This URL is invalid"); return false }
    guard u.scheme == "http" || u.scheme == "https" else {
        _ = justThrow(h, .typeError, "Beacons can only be sent over HTTP(S)"); return false
    }
    var body: [UInt8]? = nil
    var contentType: String? = nil
    if !data.isUndefinedOrNull {
        if data.isObj, let id = justIDLInterfaceId(h, "ReadableStream"), justIDLImplements(h, data, id) {
            _ = justThrow(h, .typeError, "Beacons cannot send ReadableStream body"); return false
        }
        guard let (b, t) = justFetchExtractBody(h, data) else { return false }
        body = b; contentType = t
    }
    let size = body?.count ?? 0
    if state.keepaliveBytes + size > justFetchKeepaliveQuota { return false }
    var mode = "no-cors"
    var headers: [(name: String, value: String)] = []
    if let ct = contentType {
        headers.append(("Content-Type", ct))
        let essence = JustCORS.mimeType(fromContentType: ct)
        if !JustCORS.simpleContentTypes.contains(essence) || ct.utf8.count > 128 { mode = "cors" }
    }
    let id = state.nextJobID; state.nextJobID += 1
    let job = JustFetchJob(id: id, method: "POST", url: u, headers: headers, body: body, mode: mode, credentials: "include",
                           cache: "no-cache", redirect: "follow", referrer: "client", referrerPolicy: "",
                           destination: "", keepalive: true)
    justFetchBegin(h, state, job)
    return true
}

// MARK: - data: URL processor (Fetch §4.2)

nonisolated func justFetchDataURL(_ url: WHATWGURL) -> (mime: String, body: [UInt8])? {
    var input = Substring(url.serialize(excludeFragment: true))
    guard input.hasPrefix("data:") else { return nil }
    input = input.dropFirst(5)
    guard let comma = input.firstIndex(of: ",") else { return nil }
    var mime = justNetTrim(String(input[..<comma]))
    var body = WHATWGURL.percentDecode(Array(input[input.index(after: comma)...].utf8))
    // ";" + spaces + "base64" (ASCII case-insensitive) at the end.
    var m = Array(mime.unicodeScalars)
    if m.count >= 6, String(String.UnicodeScalarView(m[(m.count - 6)...])).lowercased() == "base64" {
        var k = m.count - 6
        while k > 0 && m[k - 1] == " " { k -= 1 }
        if k > 0 && m[k - 1] == ";" {
            guard let d = justFetchForgivingBase64(body) else { return nil }
            body = d
            m = Array(m[..<(k - 1)])
            mime = String(String.UnicodeScalarView(m))
        }
    }
    if mime.hasPrefix(";") { mime = "text/plain" + mime }
    return (justFetchParseMIME(mime) ?? "text/plain;charset=US-ASCII", body)
}

/// WHATWG forgiving-base64 decode over bytes.
nonisolated func justFetchForgivingBase64(_ input: [UInt8]) -> [UInt8]? {
    var s = input.filter { !($0 == 0x09 || $0 == 0x0A || $0 == 0x0C || $0 == 0x0D || $0 == 0x20) }
    if s.count % 4 == 0 {
        if s.last == 0x3D { s.removeLast(); if s.last == 0x3D { s.removeLast() } }
    }
    if s.count % 4 == 1 { return nil }
    var out: [UInt8] = []
    var buf: UInt32 = 0, bits = 0
    for c in s {
        let v: UInt32
        switch c {
        case 0x41...0x5A: v = UInt32(c - 0x41)
        case 0x61...0x7A: v = UInt32(c - 0x61 + 26)
        case 0x30...0x39: v = UInt32(c - 0x30 + 52)
        case 0x2B: v = 62
        case 0x2F: v = 63
        default: return nil
        }
        buf = buf << 6 | v; bits += 6
        if bits >= 8 { bits -= 8; out.append(UInt8((buf >> UInt32(bits)) & 0xFF)) }
    }
    return out
}

/// MIME type parse + serialize (MIME Sniffing §4.4, essentials): nil = failure.
nonisolated func justFetchParseMIME(_ s: String) -> String? {
    let parts = s.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
    let ess = justNetTrim(parts[0]).lowercased()
    let ts = ess.split(separator: "/", omittingEmptySubsequences: false)
    func token(_ x: Substring) -> Bool { !x.isEmpty && x.utf8.allSatisfy(justFetchIsTokenChar) }
    guard ts.count == 2, token(ts[0]), token(ts[1]) else { return nil }
    var out = ess
    var seen = Set<String>()
    for p in parts.dropFirst() {
        let t = justNetTrim(p)
        guard let eq = t.firstIndex(of: "=") else { continue }
        let name = t[..<eq].lowercased()
        var value = String(t[t.index(after: eq)...])
        if value.hasPrefix("\"") {
            value.removeFirst()
            if let q = value.firstIndex(of: "\"") { value = String(value[..<q]) }
        } else {
            value = justNetTrim(value)
        }
        guard token(Substring(name)), !value.isEmpty, !seen.contains(name) else { continue }
        seen.insert(name)
        let needsQuote = !value.utf8.allSatisfy(justFetchIsTokenChar)
        out += ";" + name + "=" + (needsQuote ? "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" : value)
    }
    return out
}
