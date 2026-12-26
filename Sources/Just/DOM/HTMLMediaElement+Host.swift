// DOM/HTMLMediaElement+Host.swift — BRG-18: the HTMLMediaElement / HTMLVideoElement / HTMLAudioElement / MediaError /
// TimeRanges bindings (Tools/just-idl/Overlay/brg18.idl) over the host-independent `JustMediaElement`
// (DOM/MediaElement.swift).
//
// * One `JustMediaRecord` per media host node, made on first touch (any member, or `JustContext.mediaElement(for:)`),
//   kept in the page's `JustMediaRealmState` (on `JustDOMPage.media`, released with the page). Wrappers can be swept
//   and remade: the state lives on the record, keyed by the host node.
// * Each task the state machine queues becomes ONE host task (kind `justMediaTaskKind`): a step runs, an event is
//   dispatched at the target's wrapper with `justDispatchHostEvent` (trusted, not bubbling, not cancelable), then the
//   play() promises taken when the event was QUEUED settle (HTML "take pending play promises"): playing resolves;
//   pause / emptied / abort reject AbortError; error rejects NotSupportedError (the app polyfill's rules).
// * Texts are the app polyfill's (renderengine/JS/JSScriptEngine.swift mediaElementPolyfill), MediaError messages
//   included; TimeRanges' IndexSizeError is JeffJS's ("The index is not in the allowed range.").
// * Setting the media src content attribute runs the load algorithm through the DOM mutation path.

import Foundation

/// Host task kind of a media element task (payload = retained `JustMediaTaskBox`).
nonisolated let justMediaTaskKind: UInt16 = 0x1812

nonisolated let justMediaTextAborted = "The operation was aborted."
nonisolated let justMediaTextNotSupported = "The operation is not supported."
nonisolated let justMediaTextNotAllowed =
    "The request is not allowed by the user agent or the platform in the current context, possibly because the user denied permission."
nonisolated let justMediaTextIndex = "The index is not in the allowed range."

/// MediaError.message per code (the app polyfill's table).
nonisolated func justMediaErrorMessage(_ code: Int) -> String {
    switch code {
    case 1: return "The fetching process for the media resource was aborted."
    case 2: return "A network error occurred."
    case 3: return "The media resource could not be decoded."
    case 4: return "The operation is not supported."
    default: return ""
    }
}

// MARK: - Per-realm state

/// The bindings' side of one media element: the state machine + the JS values it cannot hold.
nonisolated final class JustMediaRecord {
    let element: JustMediaElement
    let realm: UInt8
    /// HTML "pending play promises" (owned promise objects).
    var pendingPlays: [JustValue] = []
    /// The MediaError wrapper of `errorCode` (owned), .undefined when none was made.
    var errorObject: JustValue = .undefined
    var errorObjectCode = 0
    var released = false
    /// Set for a host whose objects are recreated (`justStateKeyIsLive`): the record is found by the node's key and
    /// lives while the node does; `pin` holds the host object while the element has pending activity.
    var isLive: (() -> Bool)?
    var pin: JustHostNode?
    init(element: JustMediaElement, realm: UInt8) { self.element = element; self.realm = realm }

    /// After a lookup or a task: keep the node's object while the element can still queue events.
    func updatePin() {
        guard isLive != nil else { return }
        pin = element.hasPendingActivity || !pendingPlays.isEmpty ? element.node : nil
    }
}

nonisolated final class JustMediaRealmState {
    /// Keyed by `JustHostNode.justStateKey` (FORMS-KEY: the node, not a host object that may be recreated).
    var records: [JustHostNodeKey: JustMediaRecord] = [:]
    var purgeAt = 64
    weak var host: JustMediaHost?
}

nonisolated final class JustMediaTaskBox {
    let record: JustMediaRecord
    /// Promises taken when the event was queued (owned) and how they settle: 1 resolve, 2 AbortError, 3 NotSupportedError.
    var settle: [JustValue]
    let settleKind: Int
    init(record: JustMediaRecord, settle: [JustValue], settleKind: Int) {
        self.record = record; self.settle = settle; self.settleKind = settleKind
    }
}

nonisolated func justMediaState(_ h: JustHeapPtr) -> JustMediaRealmState {
    let page = justDOMPage(h)
    if let s = page.media { return s }
    let s = JustMediaRealmState()
    page.media = s
    return s
}

/// Called from `justDOMPageRelease`: every record lets go of its JS values; queued tasks become no-ops.
nonisolated func justMediaRealmRelease(_ h: JustHeapPtr, _ s: JustMediaRealmState) {
    let rs = s.records
    s.records = [:]
    for (_, r) in rs { justMediaRecordRelease(h, r) }
}

/// One record lets go of its JS values; its queued tasks become no-ops.
nonisolated func justMediaRecordRelease(_ h: JustHeapPtr, _ r: JustMediaRecord) {
    r.released = true
    r.pin = nil
    r.element.onTaskQueued = nil
    r.element.shutdown()
    let ps = r.pendingPlays
    r.pendingPlays = []
    for p in ps { justFree(h, p) }
    let e = r.errorObject
    r.errorObject = .undefined
    justFree(h, e)
}

/// The record of a media node, made on first use.
nonisolated func justMediaRecordFor(_ h: JustHeapPtr, _ node: JustHostNode) -> JustMediaRecord {
    let s = justMediaState(h)
    let key = node.justStateKey
    if let r = s.records[key] {
        if r.isLive != nil {
            r.element.rebind(node)
            r.updatePin()
            return r
        }
        if r.element.node === node { return r }
    }
    let el = JustMediaElement(node: node, host: s.host)
    el.baseURL = justDOMDocumentBaseURL(node)
    let r = JustMediaRecord(element: el, realm: h.pointee.realm.pointee.index)
    r.isLive = node.justStateKeyIsLive
    el.onTaskQueued = { [unowned(unsafe) r] task in justMediaPostTask(h, r, task) }
    if r.isLive != nil, s.records.count >= s.purgeAt {
        // Records of freed nodes go (an object-keyed record is replaced when its key is reused, as before).
        for (k, old) in s.records where old.isLive.map({ !$0() }) == true {
            s.records.removeValue(forKey: k)
            justMediaRecordRelease(h, old)
        }
        s.purgeAt = max(64, s.records.count * 2)
    }
    s.records[key] = r
    r.updatePin()
    return r
}

@inline(__always) nonisolated func justMediaRec(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustMediaRecord {
    justMediaRecordFor(h, justDOMN(o))
}
@inline(__always) nonisolated func justMediaEl(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustMediaElement {
    let r = justMediaRec(h, o)
    r.element.baseURL = justDOMDocumentBaseURL(justDOMN(o))
    return r.element
}

// MARK: - Tasks

nonisolated func justMediaPostTask(_ h: JustHeapPtr, _ r: JustMediaRecord, _ task: JustMediaTask) {
    var settle: [JustValue] = []
    var kind = 0
    if case .event(let type, let target) = task, target === r.element.node {
        r.element.host?.mediaPresentationChanged(r.element)
        switch type {
        case "playing": kind = 1
        case "pause", "emptied", "abort": kind = 2
        case "error": kind = 3
        default: break
        }
        if kind != 0 { settle = r.pendingPlays; r.pendingPlays = [] }
    }
    justSetTaskHandler(h, kind: justMediaTaskKind, justMediaTask)
    let box = JustMediaTaskBox(record: r, settle: settle, settleKind: kind)
    justPostTask(h, kind: justMediaTaskKind, payload: Unmanaged.passRetained(box).toOpaque())
    r.updatePin()
}

nonisolated let justMediaTask: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let h = justHeap(hp)
    let box = Unmanaged<JustMediaTaskBox>.fromOpaque(payload).takeRetainedValue()
    let rec = box.record
    defer { for p in box.settle { justFree(h, p) } }
    guard run, !rec.released, let r = h.pointee.realms[Int(rec.realm)] else { return }
    defer { rec.updatePin() }
    let saved = h.pointee.realm
    if r != saved { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(saved.pointee.index)] == saved { justEnterRealm(h, saved) } }
    guard let ev = rec.element.runNextTask() else { return }
    if justIDLCache(h) != nil {
        let w = justDOMWrap(h, ev.target)
        if w.isObj { _ = justDispatchHostEvent(h, target: w, JustHostEvent(.event, ev.type)) }
        justFree(h, w)
    }
    justMediaSettle(h, box.settle, box.settleKind)
    box.settle = []
}

/// Settles taken play() promises (owned values are consumed).
nonisolated func justMediaSettle(_ h: JustHeapPtr, _ ps: [JustValue], _ kind: Int) {
    for p in ps {
        if p.isObj {
            switch kind {
            case 1: justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: .undefined)
            case 2: justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justNewDOMException(h, "AbortError", justMediaTextAborted))
            default: justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justNewDOMException(h, "NotSupportedError", justMediaTextNotSupported))
            }
        }
        justFree(h, p)
    }
}

// MARK: - Reflection helpers

nonisolated func justMediaSetBoolAttr(_ h: JustHeapPtr, _ n: JustHostNode, _ name: String, _ on: Bool) {
    if on {
        if justDOMAttr(n, name) == nil { justDOMSetAttrQName(h, n, name, "") }
    } else if let a = justDOMAttrByQName(n, name) {
        justDOMRemoveAttr(h, n, a)
    }
}

/// A URL-reflecting attribute: "" when missing, else the value parsed against the document URL (raw when it fails).
nonisolated func justMediaURLAttr(_ n: JustHostNode, _ name: String) -> String {
    guard let v = justDOMAttr(n, name) else { return "" }
    return WHATWGURL.parse(v, base: justDOMDocumentBaseURL(n))?.href ?? v
}

/// HTML "rules for parsing non-negative integers" for an unsigned long reflection (default 0).
nonisolated func justMediaUIntAttr(_ n: JustHostNode, _ name: String) -> UInt32 {
    guard let v = justDOMAttr(n, name) else { return 0 }
    let s = v.drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" }
    var digits = Substring(s)
    if digits.first == "+" { digits = digits.dropFirst() }
    let ds = digits.prefix { $0.isASCII && $0.isNumber }
    guard !ds.isEmpty, let x = UInt64(ds.prefix(12)), x <= 2147483647 else { return 0 }
    return UInt32(x)
}

nonisolated func justMediaNumberText(_ v: Double) -> String {
    if v == v.rounded(), abs(v) < 1e15 { return v == 0 ? "0" : String(Int64(v)) }
    return String(v)
}

// MARK: - HTMLMediaElement

nonisolated func justImpl_HTMLMediaElement_get_error(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justMediaRec(h, o)
    let code = r.element.errorCode
    if code == 0 { return .null }
    if r.errorObjectCode == code, r.errorObject.isObj { return justDupped(r.errorObject) }
    let v = justImplNewWrapper(h, "MediaError", JustMediaErrorImpl(code: code))
    if v.isException { return v }
    justFree(h, r.errorObject)
    r.errorObject = justDupped(v)
    r.errorObjectCode = code
    return v
}

nonisolated func justMediaContentAttributeSet(_ h: JustHeapPtr, _ node: JustHostNode, _ attribute: JustHostAttribute) {
    guard attribute.namespaceURI == nil, attribute.localName == "src", justDOMIsHTML(node),
          node.justKind == .element, node.justLocalName == "audio" || node.justLocalName == "video" else { return }
    let media = justMediaRecordFor(h, node).element
    media.baseURL = justDOMDocumentBaseURL(node)
    media.srcAttributeWasSet()
}

nonisolated func justImpl_HTMLMediaElement_get_src(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justMediaURLAttr(justDOMN(o), "src"))
}
nonisolated func justImpl_HTMLMediaElement_set_src(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justReflectSetString(h, o, "src", v)
}
nonisolated func justImpl_HTMLMediaElement_get_currentSrc(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justMediaRec(h, o).element.currentSrc)
}

nonisolated func justImpl_HTMLMediaElement_get_crossOrigin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let v = justDOMAttr(justDOMN(o), "crossorigin") else { return .null }
    return justNewString(h, v.lowercased() == "use-credentials" ? "use-credentials" : "anonymous")
}
nonisolated func justImpl_HTMLMediaElement_set_crossOrigin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let n = justDOMN(o)
    if v.isNull {
        if let a = justDOMAttrByQName(n, "crossorigin") { justDOMRemoveAttr(h, n, a) }
    } else {
        justDOMSetAttrQName(h, n, "crossorigin", justDOMStr(h, v))
    }
}

nonisolated func justImpl_HTMLMediaElement_get_networkState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    UInt16(justMediaRec(h, o).element.networkState)
}

nonisolated func justImpl_HTMLMediaElement_get_preload(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    // Enumerated attribute: none / metadata / auto; "" = auto; missing / invalid = auto (WebKit's default).
    let v = justDOMAttr(justDOMN(o), "preload")?.lowercased()
    return justNewString(h, v == "none" ? "none" : v == "metadata" ? "metadata" : "auto")
}
nonisolated func justImpl_HTMLMediaElement_set_preload(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justDOMSetAttrQName(h, justDOMN(o), "preload", justDOMStr(h, v))
}

nonisolated func justImpl_HTMLMediaElement_get_buffered(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewTimeRanges(h, justMediaNormalize(justMediaRec(h, o).element.buffered))
}
nonisolated func justImpl_HTMLMediaElement_get_played(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewTimeRanges(h, justMediaRec(h, o).element.played)
}
nonisolated func justImpl_HTMLMediaElement_get_seekable(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewTimeRanges(h, justMediaNormalize(justMediaRec(h, o).element.seekable))
}

nonisolated func justImpl_HTMLMediaElement_get_readyState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    UInt16(justMediaRec(h, o).element.readyState)
}
nonisolated func justImpl_HTMLMediaElement_get_seeking(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justMediaRec(h, o).element.seeking
}
nonisolated func justImpl_HTMLMediaElement_get_currentTime(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justMediaRec(h, o).element.currentTime
}
nonisolated func justImpl_HTMLMediaElement_set_currentTime(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) {
    justMediaEl(h, o).setCurrentTime(v)
}
nonisolated func justImpl_HTMLMediaElement_get_duration(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justMediaRec(h, o).element.duration
}
nonisolated func justImpl_HTMLMediaElement_get_paused(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justMediaRec(h, o).element.paused
}
nonisolated func justImpl_HTMLMediaElement_get_defaultPlaybackRate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justMediaRec(h, o).element.defaultPlaybackRate
}
nonisolated func justImpl_HTMLMediaElement_set_defaultPlaybackRate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) {
    justMediaRec(h, o).element.setDefaultPlaybackRate(v)
}
nonisolated func justImpl_HTMLMediaElement_get_playbackRate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justMediaRec(h, o).element.playbackRate
}
nonisolated func justImpl_HTMLMediaElement_set_playbackRate(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) {
    justMediaRec(h, o).element.setPlaybackRate(v)
}
nonisolated func justImpl_HTMLMediaElement_get_preservesPitch(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justMediaRec(h, o).element.preservesPitch
}
nonisolated func justImpl_HTMLMediaElement_set_preservesPitch(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    justMediaRec(h, o).element.preservesPitch = v
}
nonisolated func justImpl_HTMLMediaElement_get_ended(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justMediaRec(h, o).element.ended
}

nonisolated func justImpl_HTMLMediaElement_get_autoplay(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMAttr(justDOMN(o), "autoplay") != nil
}
nonisolated func justImpl_HTMLMediaElement_set_autoplay(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    justMediaSetBoolAttr(h, justDOMN(o), "autoplay", v)
}
nonisolated func justImpl_HTMLMediaElement_get_loop(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMAttr(justDOMN(o), "loop") != nil
}
nonisolated func justImpl_HTMLMediaElement_set_loop(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    justMediaSetBoolAttr(h, justDOMN(o), "loop", v)
}
nonisolated func justImpl_HTMLMediaElement_get_controls(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMAttr(justDOMN(o), "controls") != nil
}
nonisolated func justImpl_HTMLMediaElement_set_controls(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    justMediaSetBoolAttr(h, justDOMN(o), "controls", v)
}

nonisolated func justImpl_HTMLMediaElement_get_volume(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justMediaRec(h, o).element.volume
}
nonisolated func justImpl_HTMLMediaElement_set_volume(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) {
    guard v >= 0, v <= 1 else {
        justThrowDOMException(h, "IndexSizeError", "The volume provided (\(justMediaNumberText(v))) is outside the range [0, 1].")
        return
    }
    justMediaRec(h, o).element.setVolume(v)
}
nonisolated func justImpl_HTMLMediaElement_get_muted(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justMediaRec(h, o).element.muted
}
nonisolated func justImpl_HTMLMediaElement_set_muted(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    justMediaRec(h, o).element.setMuted(v)
}
nonisolated func justImpl_HTMLMediaElement_get_defaultMuted(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMAttr(justDOMN(o), "muted") != nil
}
nonisolated func justImpl_HTMLMediaElement_set_defaultMuted(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    justMediaSetBoolAttr(h, justDOMN(o), "muted", v)
}

nonisolated func justImpl_HTMLMediaElement_load(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    justMediaEl(h, o).load()
}
nonisolated func justImpl_HTMLMediaElement_canPlayType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ t: JustValue) -> JustValue {
    let s = justMediaState(h)
    let type = justDOMStr(h, t)
    return justNewString(h, s.host?.mediaCanPlayType(type) ?? justMediaCanPlayType(type))
}
nonisolated func justImpl_HTMLMediaElement_fastSeek(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ t: Double) {
    justMediaEl(h, o).setCurrentTime(t)
}

nonisolated func justImpl_HTMLMediaElement_play(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justMediaRec(h, o)
    let el = justMediaEl(h, o)
    // HTML play(): the promise joins the pending list BEFORE the internal play steps (they may queue `playing`).
    let p = justNewPromiseValue(h)
    if p.isException { return p }
    r.pendingPlays.append(justDupped(p))
    r.updatePin()
    let outcome = el.play()
    if outcome != .pending, let i = r.pendingPlays.lastIndex(where: { $0.bits == p.bits }) {
        let mine = r.pendingPlays.remove(at: i)
        switch outcome {
        case .resolved: justMediaSettle(h, [mine], 1)
        case .notAllowed:
            justPromiseSettleAndTrigger(h, p.objPtr, rejected: true, value: justNewDOMException(h, "NotAllowedError", justMediaTextNotAllowed))
            justFree(h, mine)
        default: justMediaSettle(h, [mine], 3)
        }
    }
    return p
}
nonisolated func justImpl_HTMLMediaElement_pause(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    justMediaEl(h, o).pause()
}

// MARK: - HTMLVideoElement

nonisolated func justImpl_HTMLVideoElement_get_width(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justMediaUIntAttr(justDOMN(o), "width")
}
nonisolated func justImpl_HTMLVideoElement_set_width(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: UInt32) {
    justDOMSetAttrQName(h, justDOMN(o), "width", String(v > 2147483647 ? 0 : v))
}
nonisolated func justImpl_HTMLVideoElement_get_height(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justMediaUIntAttr(justDOMN(o), "height")
}
nonisolated func justImpl_HTMLVideoElement_set_height(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: UInt32) {
    justDOMSetAttrQName(h, justDOMN(o), "height", String(v > 2147483647 ? 0 : v))
}
nonisolated func justImpl_HTMLVideoElement_get_videoWidth(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    let e = justMediaRec(h, o).element
    return e.readyState >= JustMediaElement.haveMetadata ? UInt32(max(0, e.videoWidth.rounded())) : 0
}
nonisolated func justImpl_HTMLVideoElement_get_videoHeight(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    let e = justMediaRec(h, o).element
    return e.readyState >= JustMediaElement.haveMetadata ? UInt32(max(0, e.videoHeight.rounded())) : 0
}
nonisolated func justImpl_HTMLVideoElement_get_poster(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justMediaURLAttr(justDOMN(o), "poster"))
}
nonisolated func justImpl_HTMLVideoElement_set_poster(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justDOMSetAttrQName(h, justDOMN(o), "poster", justDOMStr(h, v))
}
nonisolated func justImpl_HTMLVideoElement_get_playsInline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool {
    justDOMAttr(justDOMN(o), "playsinline") != nil
}
nonisolated func justImpl_HTMLVideoElement_set_playsInline(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) {
    justMediaSetBoolAttr(h, justDOMN(o), "playsinline", v)
}

// MARK: - MediaError / TimeRanges

nonisolated final class JustMediaErrorImpl: JustWrapperImpl {
    let code: Int
    init(code: Int) { self.code = code }
}

nonisolated func justImpl_MediaError_get_code(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    UInt16(justImplOf(o, JustMediaErrorImpl.self).code)
}
nonisolated func justImpl_MediaError_get_message(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justMediaErrorMessage(justImplOf(o, JustMediaErrorImpl.self).code))
}

nonisolated final class JustTimeRangesImpl: JustWrapperImpl {
    let ranges: [JustTimeRange]
    init(_ ranges: [JustTimeRange]) { self.ranges = ranges }
}

/// A new TimeRanges wrapper (owned) over normalized ranges.
nonisolated func justNewTimeRanges(_ h: JustHeapPtr, _ ranges: [JustTimeRange]) -> JustValue {
    justImplNewWrapper(h, "TimeRanges", JustTimeRangesImpl(ranges))
}

nonisolated func justImpl_TimeRanges_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(justImplOf(o, JustTimeRangesImpl.self).ranges.count)
}
nonisolated func justImpl_TimeRanges_start(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> Double {
    let rs = justImplOf(o, JustTimeRangesImpl.self).ranges
    guard Int(i) < rs.count else { justThrowDOMException(h, "IndexSizeError", justMediaTextIndex); return 0 }
    return rs[Int(i)].start
}
nonisolated func justImpl_TimeRanges_end(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> Double {
    let rs = justImplOf(o, JustTimeRangesImpl.self).ranges
    guard Int(i) < rs.count else { justThrowDOMException(h, "IndexSizeError", justMediaTextIndex); return 0 }
    return rs[Int(i)].end
}

// MARK: - Embedding API

nonisolated extension JustContext {
    /// The realm's media backend (held weakly; the app keeps it alive). Applies to existing elements too.
    public var mediaHost: JustMediaHost? {
        get { justHostStateIfAny(realm)?.page?.media?.host }
        set {
            live()
            let previous = h.pointee.realm
            justEnterRealm(h, realm)
            defer { justEnterRealm(h, previous) }
            let s = justMediaState(h)
            s.host = newValue
            for (_, r) in s.records { r.element.host = newValue }
        }
    }

    /// The media state machine of a <video> / <audio> host node (made on first use), nil for any other node.
    /// The host drives it with `noteConnected()` / `host*` calls; events reach JS as posted host tasks.
    public func mediaElement(for node: JustHostNode) -> JustMediaElement? {
        live()
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        guard node.justKind == .element, node.justNamespaceURI == justHTMLNamespace,
              node.justLocalName == "video" || node.justLocalName == "audio" else { return nil }
        let r = justMediaRecordFor(h, node)
        r.element.baseURL = justDOMDocumentOf(node)?.justURL
        return r.element
    }
}
