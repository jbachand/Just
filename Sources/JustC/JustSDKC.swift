// JustSDK over the C ABI: headless pages for web SDKs (Sources/JustSDK/README.md), for hosts that are not Swift
// (the Kotlin classes dev.just.sdk.* through Sources/JustJNI). Values and events cross as JSON text.
//
// Threading: unlike a JustRuntime, these calls may come from any thread. Calls that wait for the page (load, evaluate,
// call, cookies) block the calling thread until the page answers; do not make them on Android's main thread.
// Callbacks (events, exposed functions, message handlers, DOM listeners, the request handler) arrive on background
// threads (a serial callback queue per host, or the page's thread for exposed functions and the request handler).
import Foundation
import Just
import JustSDK

public typealias JustSDKEventCallback = @convention(c) (_ userData: UnsafeMutableRawPointer?, _ json: UnsafePointer<CChar>?) -> Void
/// For exposed functions and the request handler: gets JSON, returns malloc'ed JSON (NULL = null / proceed).
public typealias JustSDKJSONCallback = @convention(c) (_ userData: UnsafeMutableRawPointer?, _ json: UnsafePointer<CChar>?)
    -> UnsafeMutablePointer<CChar>?
/// Called once, on any thread, when Just no longer holds `userData` (the page and every closure that captured it are
/// gone): the host frees what `userData` points to there, never at close time, because a closing page still delivers
/// its last events and requests (pagehide, final beacons).
public typealias JustSDKReleaseCallback = @convention(c) (_ userData: UnsafeMutableRawPointer?) -> Void

/// Owns a callback's user data for as long as Just may call it; runs the host's release when the last capture goes.
nonisolated private final class JustCUserData: @unchecked Sendable {
    let ud: UnsafeMutableRawPointer?
    let release: JustSDKReleaseCallback?
    init(_ ud: UnsafeMutableRawPointer?, _ release: JustSDKReleaseCallback?) { self.ud = ud; self.release = release }
    deinit { release?(ud) }
}

nonisolated private final class JustCBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }
nonisolated private func justCRetain(_ o: AnyObject) -> OpaquePointer { OpaquePointer(Unmanaged.passRetained(o).toOpaque()) }
nonisolated private func justCGet<T: AnyObject>(_ p: OpaquePointer?, _: T.Type) -> T? {
    p.map { Unmanaged<T>.fromOpaque(UnsafeRawPointer($0)).takeUnretainedValue() }
}
nonisolated private func justCOut(_ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ s: String?) {
    out?.pointee = s.flatMap { strdup($0) }
}
/// A C callback + user data pair that may be called from any thread; holding it keeps the user data alive.
nonisolated private struct JustCCallback<F>: @unchecked Sendable {
    let fn: F; let owner: JustCUserData
    var ud: UnsafeMutableRawPointer? { owner.ud }
}

/// Runs an async SDK call to completion on a background task and waits for it.
nonisolated private func justCWait<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
    let box = JustCBox<NSLock>(NSLock())
    nonisolated(unsafe) var result: Result<T, Error>!
    let sem = DispatchSemaphore(value: 0)
    Task.detached {
        let r: Result<T, Error>
        do { r = .success(try await body()) } catch { r = .failure(error) }
        box.value.lock(); result = r; box.value.unlock()
        sem.signal()
    }
    sem.wait()
    box.value.lock(); defer { box.value.unlock() }
    return result
}

// MARK: Host

/// config: JSON {"appName", "appVersion", "userAgent", "languages": [..], "storageDirectory", "enforcesCORS",
/// "memoryLimit"} (every field optional; NULL = defaults). Events and handlers are called on a background queue.
@_cdecl("just_sdk_host_new")
public func just_sdk_host_new(_ configJSON: UnsafePointer<CChar>?) -> OpaquePointer {
    var c = WebSDKHost.Configuration()
    c.callbackQueue = DispatchQueue(label: "just.sdk.callbacks")
    c.followsAppLifecycle = false
    if let configJSON, let v = WebSDKValue(json: String(cString: configJSON)) {
        if let s = v["appName"]?.stringValue { c.appName = s }
        if let s = v["appVersion"]?.stringValue { c.appVersion = s }
        if let s = v["userAgent"]?.stringValue { c.userAgent = s }
        if case .array(let a)? = v["languages"] { c.languages = a.compactMap { $0.stringValue } }
        if let s = v["storageDirectory"]?.stringValue { c.storageDirectory = URL(fileURLWithPath: s, isDirectory: true) }
        if let b = v["enforcesCORS"]?.boolValue { c.enforcesCORS = b }
        if let n = v["memoryLimit"]?.intValue { c.memoryLimit = n }
    }
    return justCRetain(WebSDKHost(configuration: c))
}

@_cdecl("just_sdk_host_set_visible")
public func just_sdk_host_set_visible(_ host: OpaquePointer?, _ visible: Int32) { justCGet(host, WebSDKHost.self)?.setVisible(visible != 0) }

@_cdecl("just_sdk_host_set_online")
public func just_sdk_host_set_online(_ host: OpaquePointer?, _ online: Int32) { justCGet(host, WebSDKHost.self)?.setOnline(online != 0) }

/// Closes every page and releases the host.
@_cdecl("just_sdk_host_free")
public func just_sdk_host_free(_ host: OpaquePointer?) {
    guard let host else { return }
    let u = Unmanaged<WebSDKHost>.fromOpaque(UnsafeRawPointer(host))
    u.takeUnretainedValue().closeAll()
    u.release()
}

// MARK: Pages

/// Opens a page at `page` and runs `scriptsJSON`, an array of {"url"} | {"file"} | {"text"} | {"bytecode", "source"?},
/// each with optional "attributes" {..} and "module" (bool). `onEvent` gets every event as JSON (see eventJSON) and is
/// set before the first script runs; `onRequest` (may be NULL) decides each request before it is sent (gets the
/// request JSON, returns {"action": "proceed" | "block" | "respond" | "rewrite", ...}). Blocks until the page has
/// loaded. Returns the page, or NULL with *error set. `release` (may be NULL) gets `userData` once nothing can call
/// `onEvent` / `onRequest` any more (also after a failed load).
@_cdecl("just_sdk_load")
public func just_sdk_load(_ host: OpaquePointer?, _ scriptsJSON: UnsafePointer<CChar>?, _ page: UnsafePointer<CChar>?,
                          _ name: UnsafePointer<CChar>?, _ onEvent: JustSDKEventCallback?, _ onRequest: JustSDKJSONCallback?,
                          _ userData: UnsafeMutableRawPointer?, _ release: JustSDKReleaseCallback?,
                          _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> OpaquePointer? {
    let owner = JustCUserData(userData, release)
    guard let h = justCGet(host, WebSDKHost.self), let scriptsJSON, let page else { justCOut(error, "bad arguments"); return nil }
    guard case .array(let list)? = WebSDKValue(json: String(cString: scriptsJSON)) else { justCOut(error, "scripts must be a JSON array"); return nil }
    var scripts: [WebSDKScript] = []
    for s in list {
        var attrs: [String: String] = [:]
        if case .object(let o)? = s["attributes"] { for (k, v) in o { attrs[k] = v.stringValue ?? v.json } }
        let module = s["module"]?.boolValue ?? false
        if let u = s["url"]?.stringValue { scripts.append(WebSDKScript(.url(u), attributes: attrs, isModule: module)) }
        else if let f = s["file"]?.stringValue { scripts.append(WebSDKScript(.file(URL(fileURLWithPath: f)), attributes: attrs, isModule: module)) }
        else if let t = s["text"]?.stringValue { scripts.append(WebSDKScript(.text(t), attributes: attrs, isModule: module)) }
        else if let b = s["bytecode"]?.stringValue {
            scripts.append(.precompiled(URL(fileURLWithPath: b), source: s["source"]?.stringValue.map { URL(fileURLWithPath: $0) }))
        } else { justCOut(error, "a script needs url, file, text or bytecode: \(s.json)"); return nil }
    }
    let pageURL = String(cString: page), pageName = name.map { String(cString: $0) }
    let ev = onEvent.map { JustCCallback(fn: $0, owner: owner) }
    let rq = onRequest.map { JustCCallback(fn: $0, owner: owner) }
    let r = justCWait { () async throws -> JustCBox<WebSDK> in
        let sdk = try await h.load(scripts, page: pageURL, name: pageName) { sdk in
            if let ev { sdk.onEvent = { e in justSDKEventJSON(e).json.withCString { ev.fn(ev.ud, $0) } } }
            if let rq { sdk.requestHandler = { req in justSDKDecision(rq, req) } }
        }
        return JustCBox(sdk)
    }
    switch r {
    case .success(let b): return justCRetain(b.value)
    case .failure(let e): justCOut(error, "\(e)"); return nil
    }
}

/// Runs `source` in the page (promises awaited). Returns the result as JSON, or NULL with *error = the script error.
@_cdecl("just_sdk_evaluate")
public func just_sdk_evaluate(_ sdk: OpaquePointer?, _ source: UnsafePointer<CChar>?,
                              _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> UnsafeMutablePointer<CChar>? {
    just_sdk_evaluate_n(sdk, source, -1, error)
}

/// just_sdk_evaluate with the source's byte count (-1 = NUL-terminated). JSON results never hold a raw NUL.
@_cdecl("just_sdk_evaluate_n")
public func just_sdk_evaluate_n(_ sdk: OpaquePointer?, _ source: UnsafePointer<CChar>?, _ sourceLen: Int,
                                _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> UnsafeMutablePointer<CChar>? {
    guard let s = justCGet(sdk, WebSDK.self), let source else { justCOut(error, "bad arguments"); return nil }
    let src = justCString(source, sourceLen)
    switch justCWait({ try await s.evaluate(src) }) {
    case .success(let v): return strdup(v.json)
    case .failure(let e): justCOut(error, "\(e)"); return nil
    }
}

/// Calls the page's function at `path` ("analytics.track") with a JSON array of arguments.
@_cdecl("just_sdk_call")
public func just_sdk_call(_ sdk: OpaquePointer?, _ path: UnsafePointer<CChar>?, _ argsJSON: UnsafePointer<CChar>?,
                          _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> UnsafeMutablePointer<CChar>? {
    guard let s = justCGet(sdk, WebSDK.self), let path else { justCOut(error, "bad arguments"); return nil }
    var args: [WebSDKValue] = []
    if let argsJSON {
        guard case .array(let a)? = WebSDKValue(json: String(cString: argsJSON)) else { justCOut(error, "arguments must be a JSON array"); return nil }
        args = a
    }
    let p = String(cString: path)
    switch justCWait({ try await s.call(p, args) }) {
    case .success(let v): return strdup(v.json)
    case .failure(let e): justCOut(error, "\(e)"); return nil
    }
}

/// Makes `fn` callable from the page at `path` ("app.device.token"): gets the arguments as a JSON array, returns JSON.
@_cdecl("just_sdk_expose")
public func just_sdk_expose(_ sdk: OpaquePointer?, _ path: UnsafePointer<CChar>?, _ fn: JustSDKJSONCallback?,
                            _ userData: UnsafeMutableRawPointer?, _ release: JustSDKReleaseCallback?) {
    let owner = JustCUserData(userData, release)
    guard let s = justCGet(sdk, WebSDK.self), let path, let fn else { return }
    let cb = JustCCallback(fn: fn, owner: owner)
    s.expose(String(cString: path)) { args in
        guard let r = WebSDKValue.array(args).json.withCString({ cb.fn(cb.ud, $0) }) else { return .null }
        defer { free(r) }
        return WebSDKValue(json: String(cString: r)) ?? .string(String(cString: r))
    }
}

/// `JustBridge.postMessage(name, body)` / `webkit.messageHandlers[name].postMessage(body)` reach `fn` (body as JSON).
@_cdecl("just_sdk_add_message_handler")
public func just_sdk_add_message_handler(_ sdk: OpaquePointer?, _ name: UnsafePointer<CChar>?, _ fn: JustSDKEventCallback?,
                                         _ userData: UnsafeMutableRawPointer?, _ release: JustSDKReleaseCallback?) {
    let owner = JustCUserData(userData, release)
    guard let s = justCGet(sdk, WebSDK.self), let name, let fn else { return }
    let cb = JustCCallback(fn: fn, owner: owner)
    s.addMessageHandler(String(cString: name)) { body in body.json.withCString { cb.fn(cb.ud, $0) } }
}

/// Subscribes to DOM event `type` on `target` ("window", "document", "body" or a selector); `fn` gets its data as JSON.
@_cdecl("just_sdk_add_event_listener")
public func just_sdk_add_event_listener(_ sdk: OpaquePointer?, _ type: UnsafePointer<CChar>?, _ target: UnsafePointer<CChar>?,
                                        _ fn: JustSDKEventCallback?, _ userData: UnsafeMutableRawPointer?,
                                        _ release: JustSDKReleaseCallback?) {
    let owner = JustCUserData(userData, release)
    guard let s = justCGet(sdk, WebSDK.self), let type, let fn else { return }
    let cb = JustCCallback(fn: fn, owner: owner)
    s.addEventListener(String(cString: type), on: target.map { String(cString: $0) } ?? "window") { d in d.json.withCString { cb.fn(cb.ud, $0) } }
}

/// Dispatches a CustomEvent `type` on `target` with `detailJSON` as its detail.
@_cdecl("just_sdk_dispatch_event")
public func just_sdk_dispatch_event(_ sdk: OpaquePointer?, _ type: UnsafePointer<CChar>?, _ target: UnsafePointer<CChar>?,
                                    _ detailJSON: UnsafePointer<CChar>?) {
    guard let s = justCGet(sdk, WebSDK.self), let type else { return }
    let detail = detailJSON.flatMap { WebSDKValue(json: String(cString: $0)) } ?? .null
    s.dispatchEvent(String(cString: type), on: target.map { String(cString: $0) } ?? "window", detail: detail)
}

@_cdecl("just_sdk_set_visible")
public func just_sdk_set_visible(_ sdk: OpaquePointer?, _ visible: Int32) { justCGet(sdk, WebSDK.self)?.setVisible(visible != 0) }

@_cdecl("just_sdk_set_online")
public func just_sdk_set_online(_ sdk: OpaquePointer?, _ online: Int32) { justCGet(sdk, WebSDK.self)?.setOnline(online != 0) }

/// The page's `document.cookie`.
@_cdecl("just_sdk_cookies")
public func just_sdk_cookies(_ sdk: OpaquePointer?) -> UnsafeMutablePointer<CChar>? {
    guard let s = justCGet(sdk, WebSDK.self) else { return nil }
    if case .success(let c) = justCWait({ try await s.cookies() }) { return strdup(c) }
    return nil
}

/// Errors scripts threw while `just_sdk_load` ran them, as a JSON array of error events (`WebSDK.loadErrors`).
@_cdecl("just_sdk_load_errors")
public func just_sdk_load_errors(_ sdk: OpaquePointer?) -> UnsafeMutablePointer<CChar>? {
    guard let s = justCGet(sdk, WebSDK.self) else { return nil }
    return strdup(WebSDKValue.array(s.loadErrors.map { justSDKEventJSON(.error($0)) }).json)
}

/// Ends the page (fires pagehide, waits briefly for final beacons) and releases it.
/// Starts closing the page like just_sdk_close but keeps the handle valid (calls on it then fail or do nothing) until
/// just_sdk_close frees it: for a host that must close a page while another thread is still inside a call on it.
@_cdecl("just_sdk_end")
public func just_sdk_end(_ sdk: OpaquePointer?) {
    justCGet(sdk, WebSDK.self)?.close()
}

@_cdecl("just_sdk_close")
public func just_sdk_close(_ sdk: OpaquePointer?) {
    guard let sdk else { return }
    let u = Unmanaged<WebSDK>.fromOpaque(UnsafeRawPointer(sdk))
    u.takeUnretainedValue().close()
    u.release()
}

// MARK: JSON forms

nonisolated private func justSDKHeaders(_ h: [(name: String, value: String)]) -> WebSDKValue {
    .array(h.map { .array([.string($0.name), .string($0.value)]) })
}
nonisolated private func justSDKHeaders(_ v: WebSDKValue?) -> [(name: String, value: String)] {
    guard case .array(let a)? = v else { return [] }
    return a.compactMap { p in
        guard let n = p[0]?.stringValue, let v = p[1]?.stringValue else { return nil }
        return (n, v)
    }
}
nonisolated private func justSDKBody(_ d: Data?) -> WebSDKValue {
    guard let d else { return .null }
    if let s = String(data: d, encoding: .utf8) { return .string(s) }
    return .object(["base64": .string(d.base64EncodedString())])
}

nonisolated func justSDKRequestJSON(_ r: WebSDKRequest) -> WebSDKValue {
    .object(["id": .number(Double(r.id)), "kind": .string(r.kind.rawValue), "url": .string(r.url), "method": .string(r.method),
             "headers": justSDKHeaders(r.headers), "body": justSDKBody(r.body), "isPreflight": .bool(r.isPreflight)])
}

/// {"type": "request" | "response" | "requestFailed" | "webSocketSent" | "console" | "error" | "storage" | "cookies" |
/// "message" | "domEvent" | "elementInserted" | "navigation" | "dialog", ...fields of the Swift case}
nonisolated func justSDKEventJSON(_ e: WebSDKEvent) -> WebSDKValue {
    func o(_ type: String, _ f: [String: WebSDKValue]) -> WebSDKValue { var f = f; f["type"] = .string(type); return .object(f) }
    switch e {
    case .request(let r): return o("request", ["request": justSDKRequestJSON(r)])
    case .response(let r):
        return o("response", ["requestID": .number(Double(r.requestID)), "url": .string(r.url), "status": .number(Double(r.status)),
                              "headers": justSDKHeaders(r.headers), "body": justSDKBody(r.body)])
    case .requestFailed(let id, let url, let reason):
        return o("requestFailed", ["requestID": .number(Double(id)), "url": .string(url), "reason": .string(reason)])
    case .webSocketSent(let id, let text, let data):
        return o("webSocketSent", ["requestID": .number(Double(id)), "text": text.map { .string($0) } ?? .null, "data": justSDKBody(data)])
    case .console(let m):
        return o("console", ["level": .string(m.level.rawValue), "text": .string(m.text), "url": .string(m.url),
                             "line": .number(Double(m.line)), "column": .number(Double(m.column))])
    case .error(let x):
        return o("error", ["name": .string(x.name), "message": .string(x.message), "stack": .string(x.stack), "url": .string(x.url),
                           "line": .number(Double(x.line)), "column": .number(Double(x.column)),
                           "isUnhandledRejection": .bool(x.isUnhandledRejection)])
    case .storage(let c):
        return o("storage", ["area": .string(c.area.rawValue), "key": c.key.map { .string($0) } ?? .null,
                             "oldValue": c.oldValue.map { .string($0) } ?? .null, "newValue": c.newValue.map { .string($0) } ?? .null])
    case .cookies(let s): return o("cookies", ["cookies": .string(s)])
    case .message(let name, let body): return o("message", ["name": .string(name), "body": body])
    case .domEvent(let target, let type, let detail):
        return o("domEvent", ["target": .string(target), "eventType": .string(type), "detail": detail])
    case .elementInserted(let el):
        return o("elementInserted", ["tagName": .string(el.tagName), "attributes": .object(el.attributes.mapValues { .string($0) }),
                                     "outerHTML": .string(el.outerHTML)])
    case .navigation(let kind, let url): return o("navigation", ["kind": .string(kind.rawValue), "url": .string(url)])
    case .dialog(let kind, let message): return o("dialog", ["kind": .string(kind.rawValue), "message": .string(message)])
    }
}

nonisolated private func justSDKDecision(_ cb: JustCCallback<JustSDKJSONCallback>, _ req: WebSDKRequest) -> WebSDKRequestDecision {
    guard let r = justSDKRequestJSON(req).json.withCString({ cb.fn(cb.ud, $0) }) else { return .proceed }
    defer { free(r) }
    guard let d = WebSDKValue(json: String(cString: r)) else { return .proceed }
    func body(_ v: WebSDKValue?) -> Data? {
        if let s = v?.stringValue { return Data(s.utf8) }
        if let b = v?["base64"]?.stringValue { return Data(base64Encoded: b) }
        return nil
    }
    switch d["action"]?.stringValue {
    case "block": return .block
    case "respond":
        return .respond(WebSDKResponse(requestID: req.id, url: req.url, status: d["status"]?.intValue ?? 200,
                                       headers: justSDKHeaders(d["headers"]), body: body(d["body"]) ?? Data()))
    case "rewrite":
        var n = req
        if let u = d["url"]?.stringValue { n.url = u }
        if let m = d["method"]?.stringValue { n.method = m }
        if d["headers"] != nil { n.headers = justSDKHeaders(d["headers"]) }
        if d["body"] != nil { n.body = body(d["body"]) }
        return .rewrite(n)
    default: return .proceed
    }
}
