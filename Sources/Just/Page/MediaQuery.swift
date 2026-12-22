// Page/MediaQuery.swift — BRG-19: matchMedia + MediaQueryList (window.idl).
//
// `matches` asks the host (`JustMediaQueryHost.matches(media:)`) and otherwise the built-in evaluator below over the
// stored viewport / navigator profile (media types all / screen; width / height with min- / max-, px em rem;
// orientation; prefers-color-scheme; prefers-reduced-motion; hover / pointer / any-hover / any-pointer from
// maxTouchPoints; display-mode; resolution / -webkit-device-pixel-ratio; color). An unknown feature does not match.
// `media` is the query serialized (lower case, single spaces, "(feature: value)", ", " between queries).
// DOM-22: MediaQueryList is an EventTarget; `JustContext.reportMediaQueryChanges()` fires `change`.

import Foundation

/// MediaQueryList payload (DOM-22: an EventTarget, so addEventListener / dispatchEvent / onchange use BRG-06's
/// listener list). `lastMatches` = the "matches state" the change report compares with. Registered weakly in the
/// window's `JustPageObservers.mqls`; rooted while it has `change` listeners (a page that drops the list after
/// `matchMedia(q).addListener(f)` still gets its changes, as in WebKit).
nonisolated final class JustMQLImpl: JustEventTargetImpl {
    var media: String
    var lastMatches = false
    var registered = true
    init(media: String) { self.media = media }
    override func listenersChanged(_ h: JustHeapPtr) {
        if registered && hasListeners("change") { root(h) } else { unroot(h) }
    }
}

@inline(__always) nonisolated func justMQL(_ o: UnsafeMutablePointer<JustObject>) -> JustMQLImpl {
    justImplOf(o, JustMQLImpl.self)
}

/// The current result of `m`'s query in window `w`.
nonisolated func justMQLEvaluate(_ m: JustMQLImpl, _ w: JustHostWindow) -> Bool {
    if let host = w.mediaQueries { return host.matches(media: m.media) }
    return justMediaMatches(m.media, w)
}

nonisolated func justImpl_Window_matchMedia(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> JustValue {
    let w = justHostWindowOf(h, p0)
    let m = JustMQLImpl(media: justMediaSerialize(justWindowString(h, p1)))
    m.lastMatches = justMQLEvaluate(m, w)
    let v = justImplNewWrapper(h, "MediaQueryList", m)
    if v.isException { return v }
    w.observers.mqls.removeAll { $0.impl == nil || $0.impl?.obj == nil }
    w.observers.mqls.append(JustWeakMQL(impl: m))
    return v
}

nonisolated func justImpl_MediaQueryList_get_media(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justMQL(p0).media)
}
nonisolated func justImpl_MediaQueryList_get_matches(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justMQLEvaluate(justMQL(p0), justHostWindowOf(h, p0))
}
/// addListener(l) = addEventListener("change", l) (CSSOM View §4.2).
nonisolated func justImpl_MediaQueryList_addListener(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    guard p1.isObj else { return }
    justEventAddListener(h, justMQL(p0), type: "change", callback: p1)
}
/// removeListener(l) = removeEventListener("change", l).
nonisolated func justImpl_MediaQueryList_removeListener(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    guard p1.isObj else { return }
    justEventRemoveListener(h, justMQL(p0), type: "change", callback: p1)
}
nonisolated func justImpl_MediaQueryList_get_onchange(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justMQL(p0), "change")
}
/// EventHandler attribute semantics: an object is kept, anything else = null.
nonisolated func justImpl_MediaQueryList_set_onchange(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justEventHandlerSet(h, justMQL(p0), "change", p1)
}

// MARK: - MediaQueryListEvent (DOM-22, dom22.idl)

nonisolated final class JustMQLEventImpl: JustEventImpl {
    var media: JustValue = .undefined     // owned string
    var matches = false
    override func release(_ h: JustHeapPtr) {
        super.release(h)
        let m = media; media = .undefined
        justFree(h, m)
    }
}

nonisolated func justImpl_MediaQueryListEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                          _ d: JustIDLDict_MediaQueryListEventInit) -> JustValue {
    let e = JustMQLEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.media = d.media.isString ? justDupped(d.media) : justNewString(h, "")
    e.matches = d.matches
    return justImplNewWrapper(h, "MediaQueryListEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_MediaQueryListEvent_get_media(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(p0, JustMQLEventImpl.self).media)
}
nonisolated func justImpl_MediaQueryListEvent_get_matches(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool {
    justImplOf(p0, JustMQLEventImpl.self).matches
}

/// HTML "evaluate media queries and report changes" for window `w`: every live list, oldest first, whose result
/// differs from its matches state gets the new state and a trusted `change` MediaQueryListEvent. Returns how many fired.
nonisolated func justMediaQueryReportChanges(_ h: JustHeapPtr, _ w: JustHostWindow) -> Int {
    w.observers.mqls.removeAll { $0.impl == nil || $0.impl?.obj == nil }
    let lists = w.observers.mqls.compactMap { $0.impl }
    var fired = 0
    for m in lists {
        guard let o = m.obj else { continue }
        let now = justMQLEvaluate(m, w)
        if now == m.lastMatches { continue }
        m.lastMatches = now
        let target = justDupped(.obj(o))
        defer { justFree(h, target) }
        let e = JustMQLEventImpl()
        let t = justNewString(h, "change")
        justEventInit(h, e, type: t, bubbles: false, cancelable: false, trusted: true)
        justFree(h, t)
        e.media = justNewString(h, m.media)
        e.matches = now
        let ev = justImplNewWrapper(h, "MediaQueryListEvent", e)
        if ev.isException { justLoopReport(h); continue }
        _ = justEventDispatch(h, target: target, event: ev, e)
        justFree(h, ev)
        if justHasException(h) { justLoopReport(h) }
        if justLoopTerminated(h) { break }
        fired += 1
    }
    return fired
}

nonisolated public extension JustContext {
    /// HTML "evaluate media queries and report changes" (the rendering-update step before animation frames): call
    /// after the viewport, color scheme or anything else a media query reads changed (`window.viewport = ...`, the
    /// host evaluator's answers). Every MediaQueryList whose result flipped fires `change` (listeners, `onchange`,
    /// `addListener` callbacks) now. Returns how many lists fired.
    @discardableResult
    func reportMediaQueryChanges() -> Int {
        live()
        let w = justHostWindow(realm)
        if w.observers.mqls.isEmpty { return 0 }
        let saved = h.pointee.realm
        if saved != realm { justEnterRealm(h, realm) }
        defer { if h.pointee.realm != saved { justEnterRealm(h, saved) } }
        return justMediaQueryReportChanges(h, w)
    }
}

// MARK: - Serialization

/// Lower case, single spaces, "(feature: value)", queries joined by ", ".
nonisolated func justMediaSerialize(_ s: String) -> String {
    let lowered = s.lowercased()
    var parts: [String] = []
    for q in lowered.split(separator: ",", omittingEmptySubsequences: false) {
        var t = q.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" }).joined(separator: " ")
        t = t.replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: " )", with: ")")
        t = t.replacingOccurrences(of: " :", with: ":")
        var out = ""
        var prev: Character = " "
        for ch in t {
            if prev == ":" && ch != " " { out.append(" ") }
            out.append(ch); prev = ch
        }
        parts.append(out)
    }
    return parts.joined(separator: ", ")
}

// MARK: - Built-in evaluator

nonisolated func justMediaMatches(_ media: String, _ w: JustHostWindow) -> Bool {
    if media.isEmpty { return true }
    for q in media.components(separatedBy: ", ") where justMediaQueryMatches(q, w) { return true }
    return false
}

nonisolated func justMediaQueryMatches(_ qIn: String, _ w: JustHostWindow) -> Bool {
    var q = Substring(qIn)
    var negate = false
    if q.hasPrefix("not ") { negate = true; q = q.dropFirst(4) } else if q.hasPrefix("only ") { q = q.dropFirst(5) }
    var ok = true
    for part in q.components(separatedBy: " and ") {
        let p = part.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { return false }
        if p.hasPrefix("(") && p.hasSuffix(")") {
            guard let r = justMediaFeature(String(p.dropFirst().dropLast()), w) else { return false }
            ok = ok && r
        } else {
            switch p {
            case "all", "screen": break
            case "print", "speech", "tty", "tv", "projection", "handheld", "braille", "embossed", "aural": ok = false
            default: return false
            }
        }
    }
    return negate ? !ok : ok
}

/// nil = not a valid feature expression (the query is "not all").
nonisolated func justMediaFeature(_ f: String, _ w: JustHostWindow) -> Bool? {
    let kv = f.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
    let name = kv[0]
    let value: String? = kv.count > 1 ? kv[1] : nil
    let vp = w.viewport
    func length(_ v: String) -> Double? {
        for (u, k) in [("px", 1.0), ("rem", 16.0), ("em", 16.0)] where v.hasSuffix(u) { return Double(v.dropLast(u.count)).map { $0 * k } }
        if let d = Double(v), d == 0 { return 0 }
        return nil
    }
    func resolution(_ v: String) -> Double? {
        for (u, k) in [("dppx", 1.0), ("dpi", 1.0 / 96), ("dpcm", 2.54 / 96), ("x", 1.0)] where v.hasSuffix(u) { return Double(v.dropLast(u.count)).map { $0 * k } }
        return nil
    }
    func range(_ base: String, _ actual: Double, _ parse: (String) -> Double?) -> Bool? {
        guard let v = value else { return name == base ? actual != 0 : nil }
        guard let x = parse(v) else { return nil }
        if name == base { return actual == x }
        if name == "min-" + base { return actual >= x }
        if name == "max-" + base { return actual <= x }
        return nil
    }
    let touch = w.navigator.maxTouchPoints > 0
    switch name {
    case "width", "min-width", "max-width": return range("width", Double(vp.innerWidth), length)
    case "height", "min-height", "max-height": return range("height", Double(vp.innerHeight), length)
    case "device-width", "min-device-width", "max-device-width": return range("device-width", Double(w.screen.width), length)
    case "device-height", "min-device-height", "max-device-height": return range("device-height", Double(w.screen.height), length)
    case "resolution", "min-resolution", "max-resolution": return range("resolution", vp.devicePixelRatio, resolution)
    case "-webkit-device-pixel-ratio", "-webkit-min-device-pixel-ratio", "-webkit-max-device-pixel-ratio":
        let base = "-webkit-device-pixel-ratio"
        guard let v = value, let x = Double(v) else { return nil }
        if name == base { return vp.devicePixelRatio == x }
        return name.contains("min") ? vp.devicePixelRatio >= x : vp.devicePixelRatio <= x
    case "orientation":
        let portrait = vp.innerHeight >= vp.innerWidth
        switch value { case "portrait": return portrait; case "landscape": return !portrait; default: return nil }
    case "prefers-color-scheme":
        switch value { case "dark": return w.prefersDark; case "light": return !w.prefersDark; default: return nil }
    case "prefers-reduced-motion":
        switch value { case nil, "reduce": return false; case "no-preference": return true; default: return nil }
    case "hover", "any-hover":
        switch value { case nil, "hover": return !touch; case "none": return touch; default: return nil }
    case "pointer", "any-pointer":
        switch value { case nil: return true; case "fine": return !touch; case "coarse": return touch; case "none": return false; default: return nil }
    case "display-mode":
        switch value { case "browser": return !w.navigator.standalone; case "standalone": return w.navigator.standalone
        case "fullscreen", "minimal-ui": return false; default: return nil }
    case "color": return value == nil ? true : (Double(value!).map { $0 <= 8 })
    case "monochrome": return value == nil ? false : (Double(value!).map { $0 == 0 })
    default: return nil
    }
}
