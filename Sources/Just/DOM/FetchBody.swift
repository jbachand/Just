// DOM/FetchBody.swift — BRG-09: the Body mixin, Request and Response (fetchtypes.idl). Header of FetchTypes.swift
// has the model.
//
// Bodies are byte arrays held by the record (`body == nil` = null body). Extraction (Fetch "extract a body") runs at
// construction: Blob, BufferSource (copied), FormData (multipart, WebKit boundary), URLSearchParams (when BRG-05b's
// interface is in the realm's table: its `toString`, form-urlencoded content type), else USVString (UTF-8,
// "text/plain;charset=UTF-8"). Consumers (text/json/arrayBuffer/bytes/blob/formData) mark the body disturbed and
// return an already-settled promise; a disturbed body rejects with "Body is disturbed or locked".
// Error texts (owner rule, 2026-12-10): web-API texts come from JeffJS / the app's polyfills where they have one
// ("Body already consumed", "Request body already used", "Response body already used", "Could not parse content as
// FormData", "Request with GET/HEAD method cannot have body.", "Invalid redirect status: N", "Status must be between 200
// and 599": JSScriptEngine.swift fetch polyfill + WebWorkersGlue.swift); conditions JeffJS never checked keep the
// spec-named texts listed in Sources/Just/CLAUDE.md (BRG-09 row).
// Not done (documented gaps):
//   * fetch() of a request with a script's ReadableStream body rejects (NotSupportedError), as WebKit does.
//   * `signal` returns the RequestInit signal object (or the input Request's), else null: AbortSignal is not built yet.
//   * fetch() itself is BRG-10b: it reads `JustFetchRequest` (method, url, headers, body, modes) from the wrapper.

import Foundation

// MARK: - Records

/// What the Body mixin needs from a Request or Response record.
nonisolated protocol JustFetchBodyOwner: AnyObject {
    var body: [UInt8]? { get set }
    var disturbed: Bool { get set }
    var bodyStream: JustValue { get set }
    /// `bodyStream` is the body itself (a script's ReadableStream; `body` is nil), not a view of `body`.
    var streamBody: Bool { get set }
    var headers: JustFetchHeaders { get }
}

/// A Request's state (Fetch "request" + the Request object's own fields).
nonisolated final class JustFetchRequest: JustFetchBodyOwner {
    var method: [UInt8] = Array("GET".utf8)
    var url: WHATWGURL
    var headers: JustFetchHeaders
    var body: [UInt8]? = nil
    var disturbed = false
    var bodyStream: JustValue = .undefined
    var streamBody = false
    var destination = 0                 // justIDLEnum_RequestDestination index ("")
    var referrer = "client"             // "client", "no-referrer" or a serialized URL
    var referrerPolicy = 0              // justIDLEnum_ReferrerPolicy index ("")
    var mode = 3                        // justIDLEnum_RequestMode index (cors)
    var credentials = 1                 // same-origin
    var cache = 0                       // default
    var redirect = 0                    // follow
    var integrity = ""
    var keepalive = false
    var priority = 2                    // auto
    var signal: JustValue = .null       // owned (traced)
    init(url: WHATWGURL, headers: JustFetchHeaders) { self.url = url; self.headers = headers }

    func copy(_ h: JustHeapPtr) -> JustFetchRequest {
        let r = JustFetchRequest(url: url, headers: headers.copy())
        r.method = method; r.body = body; r.destination = destination; r.referrer = referrer
        r.referrerPolicy = referrerPolicy; r.mode = mode; r.credentials = credentials; r.cache = cache
        r.redirect = redirect; r.integrity = integrity; r.keepalive = keepalive; r.priority = priority
        r.signal = justDupped(signal)
        return r
    }
}

/// A Response's state.
nonisolated final class JustFetchResponse: JustFetchBodyOwner {
    var type = 2                        // justIDLEnum_ResponseType index (default)
    var urlList: [String] = []
    var status: UInt16 = 200
    var statusText: [UInt8] = []
    var headers: JustFetchHeaders
    var body: [UInt8]? = nil
    var disturbed = false
    var bodyStream: JustValue = .undefined
    var streamBody = false
    init(headers: JustFetchHeaders) { self.headers = headers }

    func copy() -> JustFetchResponse {
        let r = JustFetchResponse(headers: headers.copy())
        r.type = type; r.urlList = urlList; r.status = status; r.statusText = statusText; r.body = body
        return r
    }
}

nonisolated let justFetchRequestFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = Unmanaged<JustFetchRequest>.fromOpaque(p).takeRetainedValue()
    o.pointee.a = 0
    let s = r.signal; r.signal = .null
    let stream = r.bodyStream; r.bodyStream = .undefined
    let h = justHeap(hp)
    justFree(h, s)
    justFree(h, stream)
}
nonisolated let justFetchRequestTrace: JustTraceFn = { _, op, visit, ctx in
    guard let p = justHostPayload(op.assumingMemoryBound(to: JustObject.self)) else { return }
    let request = Unmanaged<JustFetchRequest>.fromOpaque(p).takeUnretainedValue()
    justVisitValue(visit, ctx, request.signal)
    justVisitValue(visit, ctx, request.bodyStream)
}

nonisolated let justFetchResponseFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let response = Unmanaged<JustFetchResponse>.fromOpaque(p).takeRetainedValue()
    o.pointee.a = 0
    let stream = response.bodyStream; response.bodyStream = .undefined
    justFree(justHeap(hp), stream)
}

nonisolated let justFetchResponseTrace: JustTraceFn = { _, op, visit, ctx in
    guard let p = justHostPayload(op.assumingMemoryBound(to: JustObject.self)) else { return }
    justVisitValue(visit, ctx, Unmanaged<JustFetchResponse>.fromOpaque(p).takeUnretainedValue().bodyStream)
}

@inline(__always) nonisolated func justFetchRequestOf(_ o: UnsafeMutablePointer<JustObject>) -> JustFetchRequest {
    justFetchPayload(o, JustFetchRequest.self)
}
@inline(__always) nonisolated func justFetchResponseOf(_ o: UnsafeMutablePointer<JustObject>) -> JustFetchResponse {
    justFetchPayload(o, JustFetchResponse.self)
}
/// The request record of `v` when it is a Request wrapper (BRG-10b's fetch reads it).
nonisolated func justFetchRequestIfRequest(_ h: JustHeapPtr, _ v: JustValue) -> JustFetchRequest? {
    guard v.isObj, let id = justIDLInterfaceId(h, "Request"), justIDLImplements(h, v, id) else { return nil }
    return justFetchRequestOf(v.objPtr)
}

nonisolated func justNewRequestValue(_ h: JustHeapPtr, _ r: JustFetchRequest, newTarget: JustValue = .undefined) -> JustValue {
    let v = justFetchNewWrapper(h, "Request", r, newTarget: newTarget, finalize: justFetchRequestFinalize, trace: justFetchRequestTrace)
    if v.isException {
        let s = r.signal, b = r.bodyStream
        r.signal = .null; r.bodyStream = .undefined
        justFree(h, s); justFree(h, b)
    }
    return v
}
/// A new Response wrapper over `r` (BRG-10b makes network responses with it). Owned.
nonisolated func justNewResponseValue(_ h: JustHeapPtr, _ r: JustFetchResponse, newTarget: JustValue = .undefined) -> JustValue {
    justFetchNewWrapper(h, "Response", r, newTarget: newTarget, finalize: justFetchResponseFinalize, trace: justFetchResponseTrace)
}

@inline(__always) nonisolated func justFetchEnumString(_ h: JustHeapPtr, _ values: [StaticString], _ i: Int) -> JustValue {
    justFetchNewString(h, values[i].description)
}

// MARK: - Extract a body

/// Fetch "extract a body" of a non-null BodyInit value: bytes + the content type it implies. nil = threw.
/// Request and Response take a ReadableStream first (`justFetchStreamBody`); XMLHttpRequest.send has no stream
/// member in its union, so there it is stringified.
nonisolated func justFetchExtractBody(_ h: JustHeapPtr, _ v: JustValue) -> (bytes: [UInt8], type: String?)? {
    if let d = justBlobDataIfBlob(h, v) { return (d.bytes, d.type.isEmpty ? nil : d.type) }
    if v.isObj, justIDLIsBuffer(v, .bufferSource, shared: false, resizable: true) {
        guard let raw = justIDLBufferBytes(v) else { return ([], nil) }
        return (Array(UnsafeRawBufferPointer(raw)), nil)
    }
    if let fd = justFormDataIfFormData(h, v) {
        let b = justFetchNewBoundary()
        return (justFetchMultipartEncode(h, fd, boundary: b), "multipart/form-data; boundary=\(b)")
    }
    if v.isObj, let id = justIDLInterfaceId(h, "URLSearchParams"), justIDLImplements(h, v, id) {
        // BRG-05b's interface: its serializer is `toString` (application/x-www-form-urlencoded).
        let s = justToString(h, v)
        if s.isException { return nil }
        defer { justFree(h, s) }
        return (Array(justFetchSwift(h, s).utf8), "application/x-www-form-urlencoded;charset=UTF-8")
    }
    let s = justIDLToUSVString(h, v)
    if s.isException { return nil }
    defer { justFree(h, s) }
    return (Array(justFetchSwift(h, s).utf8), "text/plain;charset=UTF-8")
}

// MARK: - Body mixin

nonisolated enum JustFetchConsume { case text, json, arrayBuffer, bytes, blob, formData }

/// "Consume body": the value (owned) or .exception (the generated thunk rejects the promise with it).
nonisolated func justFetchConsumeValue(_ h: JustHeapPtr, _ r: JustFetchBodyOwner, _ kind: JustFetchConsume) -> JustValue {
    if justFetchBodyUnavailable(r) { return justThrow(h, .typeError, "Body already consumed") }
    var bytes: [UInt8] = []
    if let b = r.body { bytes = b; justFetchMarkBodyConsumed(h, r) }
    return justFetchPackage(h, r.headers, bytes, kind)
}

/// Fetch "package data": the bytes of a whole body as the value a consumer resolves with. Owned or .exception.
nonisolated func justFetchPackage(_ h: JustHeapPtr, _ headers: JustFetchHeaders, _ bytes: [UInt8], _ kind: JustFetchConsume) -> JustValue {
    switch kind {
    case .text:
        return justFetchNewString(h, justFetchUTF8Decode(bytes))
    case .arrayBuffer:
        return justFetchNewArrayBuffer(h, bytes)
    case .bytes:
        return justFetchNewUint8Array(h, bytes)
    case .blob:
        let type = headers.getString("content-type").map(justFetchBlobType) ?? ""
        return justNewBlobValue(h, JustBlobData(bytes: bytes, type: type))
    case .json:
        let s = justFetchNewString(h, justFetchUTF8Decode(bytes))
        defer { justFree(h, s) }
        let v = justJSONParseUnits(h, justStringUnits(h, s), raw: false, nil)
        if v.isException {
            if h.pointee.exceptionUncatchable { return v }
            justFree(h, justTakeException(h))
            return justThrowDOMException(h, "SyntaxError", "The string did not match the expected pattern.")
        }
        return v
    case .formData:
        let ct = headers.getString("content-type") ?? ""
        let essence = JustCORS.mimeType(fromContentType: ct)
        if essence == "multipart/form-data", let b = justFetchHeaderParam(ct, "boundary"), !b.isEmpty,
           let list = justFetchMultipartParse(h, bytes, boundary: b) {
            return justNewFormDataValue(h, list)
        }
        if essence == "application/x-www-form-urlencoded" {
            let list = JustFormDataList()
            for (k, v) in WHATWGURL.formURLEncodedParse(bytes) { list.entries.append((k, .string(v))) }
            return justNewFormDataValue(h, list)
        }
        return justThrow(h, .typeError, "Could not parse content as FormData")
    }
}
nonisolated func justFetchConsume(_ h: JustHeapPtr, _ r: JustFetchBodyOwner, _ kind: JustFetchConsume) -> JustValue {
    if r.streamBody, !justFetchBodyUnavailable(r) {
        let headers = r.headers
        return justFetchReadStreamBody(h, r, { h, bytes in justFetchPackage(h, headers, bytes, kind) })
    }
    return justFetchResolved(h, justFetchConsumeValue(h, r, kind))
}

// MARK: - Request constructor helpers

nonisolated private func justFetchNormalizeMethod(_ m: [UInt8]) -> [UInt8] {
    let up = justFetchLatin1String(m).uppercased()
    if ["DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT"].contains(up) { return Array(up.utf8) }
    return m
}

nonisolated private func justFetchInitIsEmpty(_ i: JustIDLDict_RequestInit) -> Bool {
    i.body.isUndefined && i.cache == nil && i.credentials == nil && i.headers.tag < 0
        && i.integrity.isUndefined && i.keepalive == nil && i.method.isUndefined && i.mode == nil && i.priority == nil
        && i.redirect == nil && i.referrer.isUndefined && i.referrerPolicy == nil && i.signal.isUndefined && i.window.isUndefined
}

// MARK: Generated impl contract: Request

nonisolated func justImpl_Request_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ input: JustIDLUnion,
                                              _ ini: JustIDLDict_RequestInit) -> JustValue {
    let base = justFetchBaseURL(h)
    var inputReq: JustFetchRequest? = nil
    let r: JustFetchRequest
    var fallbackCors = false
    if input.value.isString {
        let s = justFetchSwift(h, input.value)
        guard let u = WHATWGURL.parse(s, base: base), !u.includesCredentials else {
            return justThrow(h, .typeError, "URL is not valid or contains user credentials.")
        }
        r = JustFetchRequest(url: u, headers: JustFetchHeaders(guardKind: .request))
        fallbackCors = true
    } else {
        let src = justFetchRequestOf(input.value.objPtr)
        inputReq = src
        r = src.copy(h)
        r.body = nil
        r.headers.guardKind = .request
    }
    if !justFetchInitIsEmpty(ini) {
        if r.mode == 0 { r.mode = 1 }
        r.referrer = "client"
        r.referrerPolicy = 0
    }
    if !ini.referrer.isUndefined {
        let s = justFetchSwift(h, ini.referrer)
        if s.isEmpty { r.referrer = "no-referrer" }
        else {
            guard let u = WHATWGURL.parse(s, base: base) else { return justThrow(h, .typeError, "Referrer is not a valid URL.") }
            let baseOrigin = base.flatMap { WHATWGURL.parse($0) }?.origin
            let ser = u.serialize(excludeFragment: false)
            r.referrer = (ser == "about:client" || u.origin != baseOrigin) ? "client" : ser
        }
    }
    if let p = ini.referrerPolicy { r.referrerPolicy = p }
    if let m = ini.mode {
        if m == 0 { return justThrow(h, .typeError, "Request constructor does not accept navigate fetch mode.") }
        r.mode = m
    } else if fallbackCors { r.mode = 3 }
    if let c = ini.credentials { r.credentials = c }
    if let c = ini.cache { r.cache = c }
    if r.cache == 5 && r.mode != 1 {
        return justThrow(h, .typeError, "only-if-cached cache option requires fetch mode to be same-origin.")
    }
    if let x = ini.redirect { r.redirect = x }
    if !ini.integrity.isUndefined { r.integrity = justFetchSwift(h, ini.integrity) }
    if let k = ini.keepalive { r.keepalive = k }
    if let p = ini.priority { r.priority = p }
    if !ini.method.isUndefined {
        let m = justFetchByteString(h, ini.method)
        if !justFetchIsToken(m) { return justThrow(h, .typeError, "Method is not a valid HTTP token.") }
        if JustCORS.forbiddenMethods.contains(justFetchLatin1String(m).uppercased()) {
            return justThrow(h, .typeError, "Method is forbidden.")
        }
        r.method = justFetchNormalizeMethod(m)
    }
    if !ini.signal.isUndefined {
        let old = r.signal
        r.signal = ini.signal.isObj ? justDupped(ini.signal) : .null
        justFree(h, old)
    }
    func fail() -> JustValue { let s = r.signal; r.signal = .null; justFree(h, s); return .exception }
    // Headers: a fresh request-guarded list filled from init.headers, else from the input's.
    if !justFetchInitIsEmpty(ini) {
        let old = r.headers.list
        r.headers.list = []
        if r.mode == 2 {
            let m = justFetchLatin1String(r.method)
            if m != "GET" && m != "HEAD" && m != "POST" {
                _ = justThrow(h, .typeError, "Method must be GET, POST or HEAD in no-cors mode."); return fail()
            }
            r.headers.guardKind = .requestNoCors
        }
        if ini.headers.tag >= 0 {
            if !justFetchHeadersFill(h, r.headers, ini.headers) { return fail() }
        } else {
            for (n, v) in old where !justFetchHeadersAppend(h, r.headers, n, v) { return fail() }
        }
    }
    let inputBody = inputReq?.body
    let initBody = !ini.body.isUndefinedOrNull
    let m = justFetchLatin1String(r.method)
    let inputStream = inputReq?.streamBody == true
    if (initBody || inputBody != nil || inputStream) && (m == "GET" || m == "HEAD") {
        _ = justThrow(h, .typeError, "Request with GET/HEAD method cannot have body."); return fail()
    }
    if initBody, let s = justFetchStreamBody(h, ini.body) {
        guard let stream = s else { return fail() }
        if r.keepalive {
            _ = justThrow(h, .typeError, "Request cannot have a ReadableStream body and keepalive set to true"); return fail()
        }
        r.bodyStream = justDupped(stream); r.streamBody = true
    } else if initBody {
        guard let (bytes, type) = justFetchExtractBody(h, ini.body) else { return fail() }
        r.body = bytes
        if let t = type, !r.headers.contains(Array("content-type".utf8)) {
            if !justFetchHeadersAppend(h, r.headers, Array("Content-Type".utf8), Array(t.utf8)) { return fail() }
        }
    } else if let ib = inputBody, let src = inputReq {
        if justFetchBodyUnavailable(src) { _ = justThrow(h, .typeError, "Request body already used"); return fail() }
        r.body = ib
        justFetchMarkBodyConsumed(h, src)    // the input's stream is taken over (Fetch "create a proxy")
    } else if inputStream, let src = inputReq {
        if justFetchBodyUnavailable(src) { _ = justThrow(h, .typeError, "Request body already used"); return fail() }
        let proxy = justRSProxy(h, justRSOf(src.bodyStream))
        if proxy.isException { return fail() }
        src.disturbed = true
        r.bodyStream = proxy; r.streamBody = true
    }
    return justNewRequestValue(h, r, newTarget: newTarget)
}
nonisolated func justImpl_Request_clone(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justFetchRequestOf(o)
    if justFetchBodyUnavailable(r) { return justThrow(h, .typeError, "Request body already used") }
    let copy = r.copy(h)
    let wrapper = justNewRequestValue(h, copy)
    if wrapper.isException { return wrapper }
    if !justFetchCloneBodyStream(h, r, copy) {
        justFree(h, wrapper)
        return .exception
    }
    return wrapper
}
nonisolated func justImpl_Request_get_method(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewByteString(h, justFetchRequestOf(o).method)
}
nonisolated func justImpl_Request_get_url(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewString(h, justFetchRequestOf(o).url.serialize(excludeFragment: false))
}
nonisolated func justImpl_Request_get_headers(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewHeadersWrapper(h, justFetchRequestOf(o).headers)
}
nonisolated func justImpl_Request_get_destination(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchEnumString(h, justIDLEnum_RequestDestination, justFetchRequestOf(o).destination)
}
nonisolated func justImpl_Request_get_referrer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justFetchRequestOf(o).referrer
    return justFetchNewString(h, r == "client" ? "about:client" : r == "no-referrer" ? "" : r)
}
nonisolated func justImpl_Request_get_referrerPolicy(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchEnumString(h, justIDLEnum_ReferrerPolicy, justFetchRequestOf(o).referrerPolicy)
}
nonisolated func justImpl_Request_get_mode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchEnumString(h, justIDLEnum_RequestMode, justFetchRequestOf(o).mode)
}
nonisolated func justImpl_Request_get_credentials(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchEnumString(h, justIDLEnum_RequestCredentials, justFetchRequestOf(o).credentials)
}
nonisolated func justImpl_Request_get_cache(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchEnumString(h, justIDLEnum_RequestCache, justFetchRequestOf(o).cache)
}
nonisolated func justImpl_Request_get_redirect(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchEnumString(h, justIDLEnum_RequestRedirect, justFetchRequestOf(o).redirect)
}
nonisolated func justImpl_Request_get_integrity(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewString(h, justFetchRequestOf(o).integrity)
}
nonisolated func justImpl_Request_get_keepalive(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justFetchRequestOf(o).keepalive
}
nonisolated func justImpl_Request_get_signal(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justFetchRequestOf(o).signal)     // TODO(AbortSignal): always an AbortSignal in WebKit
}
nonisolated func justImpl_Request_get_body(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchBodyStream(h, justFetchRequestOf(o))
}
nonisolated func justImpl_Request_get_bodyUsed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justFetchBodyUsed(justFetchRequestOf(o))
}
nonisolated func justImpl_Request_arrayBuffer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchRequestOf(o), .arrayBuffer)
}
nonisolated func justImpl_Request_blob(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchRequestOf(o), .blob)
}
nonisolated func justImpl_Request_bytes(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchRequestOf(o), .bytes)
}
nonisolated func justImpl_Request_formData(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchRequestOf(o), .formData)
}
nonisolated func justImpl_Request_json(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchRequestOf(o), .json)
}
nonisolated func justImpl_Request_text(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchRequestOf(o), .text)
}

// MARK: - Response

/// Fetch "null body status".
@inline(__always) nonisolated func justFetchIsNullBodyStatus(_ s: UInt16) -> Bool { s == 101 || s == 103 || s == 204 || s == 205 || s == 304 }

/// Fetch "initialize a response". false = threw.
nonisolated func justFetchResponseInit(_ h: JustHeapPtr, _ r: JustFetchResponse, _ ini: JustIDLDict_ResponseInit,
                                       body: (bytes: [UInt8], type: String?)?, stream: JustValue? = nil) -> Bool {
    if ini.status < 200 || ini.status > 599 {
        _ = justThrow(h, .rangeError, "Status must be between 200 and 599"); return false
    }
    let st = ini.statusText.isUndefined ? [] : justFetchByteString(h, ini.statusText)
    if st.contains(where: { !($0 == 0x09 || ($0 >= 0x20 && $0 != 0x7F)) }) {
        _ = justThrow(h, .typeError, "Status text must be a valid reason-phrase."); return false
    }
    r.status = ini.status
    r.statusText = st
    if !justFetchHeadersFill(h, r.headers, ini.headers) { return false }
    if body != nil || stream != nil, justFetchIsNullBodyStatus(r.status) {
        _ = justThrow(h, .typeError, "Response cannot have a body with the given status."); return false
    }
    if let stream { r.bodyStream = justDupped(stream); r.streamBody = true }
    if let b = body {
        r.body = b.bytes
        if let t = b.type, !r.headers.contains(Array("content-type".utf8)) { r.headers.append(Array("Content-Type".utf8), Array(t.utf8)) }
    }
    return true
}

// MARK: Generated impl contract: Response

nonisolated func justImpl_Response_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ body: JustValue,
                                               _ ini: JustIDLDict_ResponseInit) -> JustValue {
    let r = JustFetchResponse(headers: JustFetchHeaders(guardKind: .response))
    var extracted: (bytes: [UInt8], type: String?)? = nil
    if !body.isUndefinedOrNull, let s = justFetchStreamBody(h, body) {
        guard let stream = s, justFetchResponseInit(h, r, ini, body: nil, stream: stream) else { return .exception }
        let v = justNewResponseValue(h, r, newTarget: newTarget)
        if v.isException { let b = r.bodyStream; r.bodyStream = .undefined; justFree(h, b) }
        return v
    }
    if !body.isUndefinedOrNull {
        guard let e = justFetchExtractBody(h, body) else { return .exception }
        extracted = e
    }
    if !justFetchResponseInit(h, r, ini, body: extracted) { return .exception }
    return justNewResponseValue(h, r, newTarget: newTarget)
}
nonisolated func justImpl_Response_static_error(_ h: JustHeapPtr) -> JustValue {
    let r = JustFetchResponse(headers: JustFetchHeaders(guardKind: .immutable))
    r.type = 3; r.status = 0
    return justNewResponseValue(h, r)
}
nonisolated func justImpl_Response_static_redirect(_ h: JustHeapPtr, _ url: JustValue, _ status: UInt16) -> JustValue {
    let s = justFetchSwift(h, url)
    guard let u = justFetchParseURL(h, s) else { return justThrow(h, .typeError, "Redirection URL '\(s)' is invalid") }
    if ![301, 302, 303, 307, 308].contains(status) {
        return justThrow(h, .rangeError, "Invalid redirect status: \(status)")
    }
    let r = JustFetchResponse(headers: JustFetchHeaders(guardKind: .immutable))
    r.status = status
    r.headers.append(Array("Location".utf8), Array(u.serialize(excludeFragment: false).utf8))
    return justNewResponseValue(h, r)
}
nonisolated func justImpl_Response_static_json(_ h: JustHeapPtr, _ data: JustValue, _ ini: JustIDLDict_ResponseInit) -> JustValue {
    var arg = data.bits
    let s = withUnsafeMutablePointer(to: &arg) { p -> JustValue in
        JustValue(bits: justJSONStringify(UnsafeMutableRawPointer(h), JustValue.undefined.bits, UnsafeMutableRawPointer(p), 1,
                                          UnsafeMutableRawPointer(p)))
    }
    if s.isException { return s }
    if !s.isString { justFree(h, s); return justThrow(h, .typeError, "Value doesn't have a JSON representation") }
    let bytes = Array(justFetchSwift(h, s).utf8)
    justFree(h, s)
    let r = JustFetchResponse(headers: JustFetchHeaders(guardKind: .response))
    if !justFetchResponseInit(h, r, ini, body: (bytes, "application/json")) { return .exception }
    return justNewResponseValue(h, r)
}
nonisolated func justImpl_Response_clone(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justFetchResponseOf(o)
    if justFetchBodyUnavailable(r) { return justThrow(h, .typeError, "Response body already used") }
    let copy = r.copy()
    let wrapper = justNewResponseValue(h, copy)
    if wrapper.isException { return wrapper }
    if !justFetchCloneBodyStream(h, r, copy) {
        justFree(h, wrapper)
        return .exception
    }
    return wrapper
}
nonisolated func justImpl_Response_get_type(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchEnumString(h, justIDLEnum_ResponseType, justFetchResponseOf(o).type)
}
nonisolated func justImpl_Response_get_url(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewString(h, justFetchResponseOf(o).urlList.last ?? "")
}
nonisolated func justImpl_Response_get_redirected(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justFetchResponseOf(o).urlList.count > 1
}
nonisolated func justImpl_Response_get_status(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    justFetchResponseOf(o).status
}
nonisolated func justImpl_Response_get_ok(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    let s = justFetchResponseOf(o).status
    return s >= 200 && s <= 299
}
nonisolated func justImpl_Response_get_statusText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewByteString(h, justFetchResponseOf(o).statusText)
}
nonisolated func justImpl_Response_get_headers(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewHeadersWrapper(h, justFetchResponseOf(o).headers)
}
nonisolated func justImpl_Response_get_body(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchBodyStream(h, justFetchResponseOf(o))
}
nonisolated func justImpl_Response_get_bodyUsed(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justFetchBodyUsed(justFetchResponseOf(o))
}
nonisolated func justImpl_Response_arrayBuffer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchResponseOf(o), .arrayBuffer)
}
nonisolated func justImpl_Response_blob(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchResponseOf(o), .blob)
}
nonisolated func justImpl_Response_bytes(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchResponseOf(o), .bytes)
}
nonisolated func justImpl_Response_formData(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchResponseOf(o), .formData)
}
nonisolated func justImpl_Response_json(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchResponseOf(o), .json)
}
nonisolated func justImpl_Response_text(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchConsume(h, justFetchResponseOf(o), .text)
}
