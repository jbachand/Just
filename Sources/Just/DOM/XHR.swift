// Native XMLHttpRequest over the same fetch policy and transport as fetch().

import Foundation

nonisolated final class JustProgressEventImpl: JustEventImpl {
    var lengthComputable = false
    var loaded: UInt64 = 0
    var total: UInt64 = 0
}

nonisolated func justImpl_ProgressEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                  _ options: JustIDLDict_ProgressEventInit) -> JustValue {
    let event = JustProgressEventImpl()
    justEventInit(h, event, type: type, bubbles: options.bubbles, cancelable: options.cancelable,
                  composed: options.composed, trusted: false)
    event.lengthComputable = options.lengthComputable
    event.loaded = options.loaded
    event.total = options.total
    return justImplNewWrapper(h, "ProgressEvent", event, newTarget: newTarget)
}

nonisolated func justImpl_ProgressEvent_get_lengthComputable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justImplOf(o, JustProgressEventImpl.self).lengthComputable
}

nonisolated func justImpl_ProgressEvent_get_loaded(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justImplOf(o, JustProgressEventImpl.self).loaded
}

nonisolated func justImpl_ProgressEvent_get_total(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justImplOf(o, JustProgressEventImpl.self).total
}

nonisolated func justXHRProgress(_ h: JustHeapPtr, _ target: JustEventTargetImpl, _ type: StaticString,
                                loaded: UInt64 = 0, total: UInt64 = 0) {
    guard target.obj != nil else { return }
    let event = JustProgressEventImpl()
    event.loaded = loaded
    event.total = total
    event.lengthComputable = total > 0
    let name = justNewStringASCII(h, type)
    justEventInit(h, event, type: name, bubbles: false, cancelable: false, trusted: true)
    justFree(h, name)
    let wrapper = justImplNewWrapper(h, "ProgressEvent", event)
    if !wrapper.isException { _ = justDispatchEvent(h, target, wrapper, event) }
    justFree(h, wrapper)
}

nonisolated final class JustXHRImpl: JustEventTargetImpl {
    var readyState: UInt16 = 0
    var method = "GET"
    var url: WHATWGURL?
    var requestHeaders = JustFetchHeaders(guardKind: .none)
    var response: JustFetchResponse?
    var responseValue: JustValue = .uninitialized
    var responseType = 0
    var timeout: UInt32 = 0
    var withCredentials = false
    var mimeOverride: String?
    let upload = JustEventTargetImpl()
    var uploadPending = false
    var uploadBytes: UInt64 = 0
    var sending = false
    var generation: UInt64 = 0
    var sentAt: Double = 0
    weak var job: JustFetchJob?
    weak var fetch: JustFetchRealmState?
    var timerSlot: Int32 = -1
    var timerHandler: UInt64 = 0

    override func release(_ h: JustHeapPtr) {
        super.release(h)
        cancelTimer(h)
        resetResponse(h)
    }

    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, responseValue)
    }

    func resetResponse(_ h: JustHeapPtr) {
        response = nil
        let old = responseValue
        responseValue = .uninitialized
        justFree(h, old)
    }

    func changeState(_ h: JustHeapPtr, _ state: UInt16) {
        readyState = state
        justFireSimpleEvent(h, self, "readystatechange")
    }

    func cancelTimer(_ h: JustHeapPtr) {
        justTimerCancelInternal(h, slot: timerSlot, handler: timerHandler)
        timerSlot = -1
        timerHandler = 0
    }

    func scheduleTimer(_ h: JustHeapPtr) {
        cancelTimer(h)
        guard sending, timeout > 0, let obj else { return }
        let fn = justNewBuiltinFunction(h, justXHRTimeout, name: justStaticAtom(h, ""), length: 0)
        let handler = justNewBoundFunction(h, target: fn, boundThis: justDupped(.obj(obj)), boundArgs: nil, 0)
        timerHandler = handler.bits
        timerSlot = justTimerInitInternal(h, realm: obj.pointee.realm, handler: handler,
                                         timeout: max(0, Double(timeout) - (justLoopNow(h) - sentAt)))
    }

    func stop(_ h: JustHeapPtr) {
        cancelTimer(h)
        guard let job, let fetch else { return }
        self.job = nil
        self.fetch = nil
        job.nativeCompletion = nil
        if job.hostID != 0 { fetch.effectiveHost?.cancelFetch(id: job.hostID) }
        justFetchFinish(h, fetch, job, rejectWith: nil)
    }

    func fail(_ h: JustHeapPtr, _ type: StaticString) {
        guard sending else { return }
        stop(h)
        generation &+= 1
        let revision = generation
        sending = false
        resetResponse(h)
        let wasUploading = uploadPending
        uploadPending = false
        changeState(h, 4)
        guard generation == revision, readyState == 4 else { return }
        if wasUploading {
            justXHRProgress(h, upload, type)
            guard generation == revision, readyState == 4 else { return }
            justXHRProgress(h, upload, "loadend")
            guard generation == revision, readyState == 4 else { return }
        }
        justXHRProgress(h, self, type)
        if generation == revision, readyState == 4 { justXHRProgress(h, self, "loadend") }
    }

    func received(_ h: JustHeapPtr, _ response: JustFetchResponse?) {
        job = nil
        fetch = nil
        cancelTimer(h)
        guard let response else { fail(h, "error"); return }
        let revision = generation
        if uploadPending {
            uploadPending = false
            for type: StaticString in ["progress", "load", "loadend"] {
                justXHRProgress(h, upload, type, loaded: uploadBytes, total: uploadBytes)
                guard sending, generation == revision else { return }
            }
        }
        let bytes = response.body
        self.response = response.copy()
        self.response?.body = nil
        changeState(h, 2)
        guard sending, generation == revision else { return }
        let loaded = UInt64(bytes?.count ?? 0)
        let total = response.headers.getString("content-length").flatMap(UInt64.init) ?? 0
        self.response?.body = bytes
        if loaded > 0 {
            changeState(h, 3)
            guard sending, generation == revision else { return }
        }
        justXHRProgress(h, self, "progress", loaded: loaded, total: total)
        guard sending, generation == revision else { return }
        sending = false
        changeState(h, 4)
        guard generation == revision, readyState == 4 else { return }
        justXHRProgress(h, self, "load", loaded: loaded, total: total)
        if generation == revision, readyState == 4 { justXHRProgress(h, self, "loadend", loaded: loaded, total: total) }
    }

    func text(_ h: JustHeapPtr) -> JustValue {
        guard let bytes = response?.body, readyState >= 3 else { return justEmptyString(h) }
        let contentType = response?.headers.getString("content-type") ?? ""
        let label = mimeOverride.flatMap { justFetchHeaderParam($0, "charset") } ?? justFetchHeaderParam(contentType, "charset")
        return justDecodeBytes(h, bytes, label: label)
    }

    func parsedDocument(_ h: JustHeapPtr) -> JustValue {
        guard readyState == 4, let response, let bytes = response.body,
              let host = justDOMCurrentDocument(h) else { return .null }
        if !responseValue.isUninitialized { return justDupped(responseValue) }
        let header = response.headers.getString("content-type") ?? "text/xml"
        let mime = JustCORS.mimeType(fromContentType: mimeOverride ?? header)
        let parseHTML = mime == "text/html" && responseType == 3
        let parseXML = mime == "text/xml" || mime == "application/xml" || mime.hasSuffix("+xml")
        var result: JustValue = .null
        if parseHTML || parseXML {
            let label = mimeOverride.flatMap { justFetchHeaderParam($0, "charset") } ?? justFetchHeaderParam(header, "charset")
            let decoded = justDecodeBytes(h, bytes, label: label)
            let source = justDOMStr(h, decoded)
            justFree(h, decoded)
            var url = response.urlList.last.flatMap { WHATWGURL.parse($0) }
            url?.setUsername("")
            url?.setPassword("")
            if let document = justDOMParseDetachedDocument(h, host: host, source: source, mime: mime,
                                                           url: url?.serialize(excludeFragment: true) ?? host.justURL,
                                                           reportErrors: false) {
                result = justDOMWrap(h, document)
            }
        }
        if !result.isException { responseValue = justDupped(result) }
        return result
    }
}

nonisolated let justXHRTimeout: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    let value = JustValue(bits: this)
    if let xhr = justImplIfIs(h, value, "XMLHttpRequest", JustXHRImpl.self) {
        xhr.timerSlot = -1
        xhr.timerHandler = 0
        xhr.fail(h, "timeout")
    }
    return JustValue.undefined.bits
}

nonisolated private func xhr(_ o: UnsafeMutablePointer<JustObject>) -> JustXHRImpl {
    justImplOf(o, JustXHRImpl.self)
}

nonisolated func justImpl_XMLHttpRequest_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justImplNewWrapper(h, "XMLHttpRequest", JustXHRImpl(), newTarget: newTarget)
}

nonisolated func justImpl_XMLHttpRequest_open_0(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ method: JustValue,
                                              _ url: JustValue) {
    justImpl_XMLHttpRequest_open_1(h, o, method, url, true, .null, .null)
}

nonisolated func justImpl_XMLHttpRequest_open_1(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ method: JustValue,
                                              _ url: JustValue, _ async: Bool, _ username: JustValue, _ password: JustValue) {
    let methodBytes = justFetchByteString(h, method)
    guard justFetchIsToken(methodBytes) else {
        justThrowDOMException(h, "SyntaxError", "Invalid HTTP method")
        return
    }
    let methodName = justFetchLatin1String(methodBytes)
    let upper = methodName.uppercased()
    guard !JustCORS.forbiddenMethods.contains(upper) else {
        justThrowDOMException(h, "SecurityError", "The HTTP method is not allowed.")
        return
    }
    let state = justFetchState(h, h.pointee.realm)
    let base = justDOMCurrentDocument(h)?.justBaseURL ?? justFetchDocumentURL(h, state)
    guard var requestURL = WHATWGURL.parse(justFetchSwift(h, url), base: base) else {
        justThrowDOMException(h, "SyntaxError", "The URL is invalid.")
        return
    }
    guard async else {
        justThrowDOMException(h, "InvalidAccessError", "The network transport is asynchronous.")
        return
    }
    if !username.isNull { requestURL.setUsername(justFetchSwift(h, username)) }
    if !password.isNull { requestURL.setPassword(justFetchSwift(h, password)) }
    let req = xhr(o)
    req.stop(h)
    req.generation &+= 1
    req.sending = false
    req.uploadPending = false
    req.requestHeaders = JustFetchHeaders(guardKind: .none)
    req.resetResponse(h)
    req.method = ["DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT"].contains(upper) ? upper : methodName
    req.url = requestURL
    if req.readyState != 1 { req.changeState(h, 1) }
}

nonisolated func justImpl_XMLHttpRequest_setRequestHeader(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                        _ nameValue: JustValue, _ value: JustValue) {
    let req = xhr(o)
    guard req.readyState == 1, !req.sending else {
        justThrowDOMException(h, "InvalidStateError", nil)
        return
    }
    let name = justFetchByteString(h, nameValue)
    let normalized = justFetchTrimHTTP(justFetchByteString(h, value))
    guard justFetchIsToken(name), !normalized.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else {
        justThrowDOMException(h, "SyntaxError", "Invalid HTTP header.")
        return
    }
    if !justFetchIsForbiddenRequestHeader(justFetchLower(name), normalized) { req.requestHeaders.append(name, normalized) }
}

nonisolated func justImpl_XMLHttpRequest_send(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ body: JustValue) {
    let req = xhr(o)
    guard req.readyState == 1, !req.sending, let url = req.url else {
        justThrowDOMException(h, "InvalidStateError", nil)
        return
    }
    let revision = req.generation
    var bytes: [UInt8]?
    var flavor: String?
    if req.method != "GET", req.method != "HEAD", !body.isUndefinedOrNull {
        if let node = justDOMHostNode(h, body), node.justKind == .document {
            if let text = node.justOuterHTML() ?? node.justInnerHTML() {
                bytes = Array(text.utf8)
                flavor = justDOMIsHTMLDocument(node) ? "text/html;charset=UTF-8" : "application/xml;charset=UTF-8"
            }
        } else {
            guard let extracted = justFetchExtractBody(h, body) else { return }
            bytes = extracted.bytes
            flavor = extracted.type
        }
    }
    guard req.generation == revision, !req.sending else { return }
    if let flavor, req.requestHeaders.getString("content-type") == nil {
        req.requestHeaders.append(Array("Content-Type".utf8), Array(flavor.utf8))
    }
    let state = justFetchState(h, h.pointee.realm)
    let id = state.nextJobID
    state.nextJobID += 1
    let headers = req.requestHeaders.sortedAndCombined().map {
        (justFetchLatin1String($0.name), justFetchLatin1String($0.value))
    }
    let job = JustFetchJob(id: id, method: req.method, url: url, headers: headers, body: bytes, mode: "cors",
                           credentials: req.withCredentials ? "include" : "same-origin", cache: "default",
                           redirect: "follow", referrer: "client", referrerPolicy: "", destination: "", keepalive: false)
    job.forcePreflight = !req.upload.listeners.isEmpty
    req.sentAt = justLoopNow(h)
    req.uploadBytes = UInt64(bytes?.count ?? 0)
    req.uploadPending = bytes != nil
    req.sending = true
    justXHRProgress(h, req, "loadstart")
    guard req.sending, req.generation == revision else { return }
    if req.uploadPending {
        justXHRProgress(h, req.upload, "loadstart", total: req.uploadBytes)
        guard req.sending, req.generation == revision else { return }
    }
    req.job = job
    req.fetch = state
    job.nativeRequest = justDupped(.obj(o))
    job.nativeCompletion = { [weak req] h, response in
        guard let req, req.sending, req.generation == revision else { return }
        req.received(h, response)
    }
    req.scheduleTimer(h)
    justFetchBegin(h, state, job)
}

nonisolated func justImpl_XMLHttpRequest_abort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let req = xhr(o)
    let revision = req.generation
    let wasSending = req.sending
    if wasSending { req.fail(h, "abort") }
    if req.generation == revision &+ (wasSending ? 1 : 0), req.readyState == 4 {
        req.readyState = 0
        req.resetResponse(h)
    }
}

nonisolated func justImpl_XMLHttpRequest_get_readyState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    xhr(o).readyState
}

nonisolated func justImpl_XMLHttpRequest_get_timeout(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    xhr(o).timeout
}

nonisolated func justImpl_XMLHttpRequest_set_timeout(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ ms: UInt32) {
    let req = xhr(o)
    req.timeout = ms
    req.scheduleTimer(h)
}

nonisolated func justImpl_XMLHttpRequest_get_withCredentials(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    xhr(o).withCredentials
}

nonisolated func justImpl_XMLHttpRequest_set_withCredentials(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ use: Bool) {
    let req = xhr(o)
    guard req.readyState <= 1, !req.sending else {
        justThrowDOMException(h, "InvalidStateError", nil)
        return
    }
    req.withCredentials = use
}

nonisolated func justImpl_XMLHttpRequest_get_upload(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let upload = xhr(o).upload
    if upload.obj != nil { return upload.value() }
    return justImplNewWrapper(h, "XMLHttpRequestUpload", upload)
}

nonisolated func justImpl_XMLHttpRequest_get_responseURL(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let raw = xhr(o).response?.urlList.last ?? ""
    guard var url = WHATWGURL.parse(raw) else { return justEmptyString(h) }
    url.setUsername("")
    url.setPassword("")
    return justNewString(h, url.serialize(excludeFragment: true))
}

nonisolated func justImpl_XMLHttpRequest_get_status(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    xhr(o).response?.status ?? 0
}

nonisolated func justImpl_XMLHttpRequest_get_statusText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFetchNewByteString(h, xhr(o).response?.statusText ?? [])
}

nonisolated func justImpl_XMLHttpRequest_getResponseHeader(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                         _ name: JustValue) -> JustValue {
    let lower = justFetchLower(justFetchByteString(h, name))
    guard let value = xhr(o).response?.headers.get(lower) else { return .null }
    return justFetchNewByteString(h, value)
}

nonisolated func justImpl_XMLHttpRequest_getAllResponseHeaders(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let headers = xhr(o).response?.headers.sortedAndCombined() else { return justEmptyString(h) }
    var joined: [UInt8] = []
    for (key, value) in headers { joined += key + [58, 32] + value + [13, 10] }
    return justFetchNewByteString(h, joined)
}

nonisolated func justImpl_XMLHttpRequest_overrideMimeType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ mime: JustValue) {
    let req = xhr(o)
    guard req.readyState < 3 else {
        justThrowDOMException(h, "InvalidStateError", nil)
        return
    }
    let text = justFetchSwift(h, mime)
    let essence = JustCORS.mimeType(fromContentType: text).split(separator: "/", omittingEmptySubsequences: false)
    let valid = essence.count == 2 && essence.allSatisfy { justFetchIsToken(Array($0.utf8)) }
    req.mimeOverride = valid ? text : "application/octet-stream"
}

nonisolated func justImpl_XMLHttpRequest_get_responseType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewStringASCII(h, justIDLEnum_XMLHttpRequestResponseType[xhr(o).responseType])
}

nonisolated func justImpl_XMLHttpRequest_set_responseType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: Int) {
    let req = xhr(o)
    guard req.readyState < 3 else {
        justThrowDOMException(h, "InvalidStateError", nil)
        return
    }
    if type == 3, justIDLCacheOf(h, o)?.pointee.workerScope == true { return }
    req.responseType = type
}

nonisolated func justImpl_XMLHttpRequest_get_responseText(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let req = xhr(o)
    guard req.responseType == 0 || req.responseType == 5 else { return justThrowDOMException(h, "InvalidStateError", nil) }
    return req.text(h)
}

nonisolated func justImpl_XMLHttpRequest_get_responseXML(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let req = xhr(o)
    guard req.responseType == 0 || req.responseType == 3 else { return justThrowDOMException(h, "InvalidStateError", nil) }
    return req.parsedDocument(h)
}

nonisolated func justImpl_XMLHttpRequest_get_response(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let req = xhr(o)
    if req.responseType == 0 || req.responseType == 5 { return req.text(h) }
    if req.responseType == 3 { return req.parsedDocument(h) }
    guard req.readyState == 4, let response = req.response else { return .null }
    if !req.responseValue.isUninitialized { return justDupped(req.responseValue) }
    let bytes = response.body ?? []
    var value: JustValue
    switch req.responseType {
    case 1: value = justFetchNewArrayBuffer(h, bytes)
    case 2:
        let type = req.mimeOverride ?? response.headers.getString("content-type") ?? ""
        value = justNewBlobValue(h, JustBlobData(bytes: bytes, type: justFetchBlobType(type)))
    case 4:
        let decoded = justFetchNewString(h, justFetchUTF8Decode(bytes))
        value = justJSONParseUnits(h, justStringUnits(h, decoded), raw: false, nil)
        justFree(h, decoded)
        if value.isException {
            if h.pointee.exceptionUncatchable { return value }
            justFree(h, justTakeException(h))
            value = .null
        }
    default: value = .null
    }
    if !value.isException { req.responseValue = justDupped(value) }
    return value
}

nonisolated func justImpl_XMLHttpRequestEventTarget_get_onloadstart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustEventTargetImpl.self), "loadstart")
}
nonisolated func justImpl_XMLHttpRequestEventTarget_set_onloadstart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustEventTargetImpl.self), "loadstart", value)
}

nonisolated func justImpl_XMLHttpRequestEventTarget_get_onprogress(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustEventTargetImpl.self), "progress")
}
nonisolated func justImpl_XMLHttpRequestEventTarget_set_onprogress(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustEventTargetImpl.self), "progress", value)
}

nonisolated func justImpl_XMLHttpRequestEventTarget_get_onabort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustEventTargetImpl.self), "abort")
}
nonisolated func justImpl_XMLHttpRequestEventTarget_set_onabort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustEventTargetImpl.self), "abort", value)
}

nonisolated func justImpl_XMLHttpRequestEventTarget_get_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustEventTargetImpl.self), "error")
}
nonisolated func justImpl_XMLHttpRequestEventTarget_set_onerror(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustEventTargetImpl.self), "error", value)
}

nonisolated func justImpl_XMLHttpRequestEventTarget_get_onload(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustEventTargetImpl.self), "load")
}
nonisolated func justImpl_XMLHttpRequestEventTarget_set_onload(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustEventTargetImpl.self), "load", value)
}

nonisolated func justImpl_XMLHttpRequestEventTarget_get_ontimeout(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustEventTargetImpl.self), "timeout")
}
nonisolated func justImpl_XMLHttpRequestEventTarget_set_ontimeout(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustEventTargetImpl.self), "timeout", value)
}

nonisolated func justImpl_XMLHttpRequestEventTarget_get_onloadend(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustEventTargetImpl.self), "loadend")
}
nonisolated func justImpl_XMLHttpRequestEventTarget_set_onloadend(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustEventTargetImpl.self), "loadend", value)
}

nonisolated func justImpl_XMLHttpRequest_get_onreadystatechange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, xhr(o), "readystatechange")
}
nonisolated func justImpl_XMLHttpRequest_set_onreadystatechange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    justEventHandlerSet(h, xhr(o), "readystatechange", value)
}

