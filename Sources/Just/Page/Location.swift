// Page/Location.swift — BRG-19: Location and History (window.idl) over the realm's JustHostWindow.
//
// Behaviour ported from the app's JeffJS polyfills (JSScriptEngine.swift `locationPolyfill` / `historyPolyfill`):
// a cross-document navigation is only REPORTED to the host (`JustNavigationHost.navigate`); a fragment navigation, a
// pushState / replaceState and a traversal inside this document's entries are applied here and reported with
// `sessionHistoryChanged`; `history.go` runs as a posted task, leaving this document's entries = `traverseHistory`.
// popstate / hashchange go to `JustHostWindow.onPageEvent` until BRG-06's EventTarget dispatch reaches the window.
// Texts: SyntaxError "The string did not match the expected pattern." and the History SecurityError are the app's;
// DataCloneError = WebKit's default (Bindings/DOMException.swift).

import Foundation

nonisolated let justPageSyntaxText = "The string did not match the expected pattern."

// MARK: - Location object

/// A new Location wrapper (owned): the [LegacyUnforgeable] members come from the table; then, as WebIDL's Location
/// creation steps, own `valueOf` = %Object.prototype.valueOf% and `@@toPrimitive` = undefined, both non-W/E/C.
nonisolated func justNewLocationObject(_ h: JustHeapPtr) -> JustValue {
    let v = justWindowNewWrapper(h, "Location")
    guard v.isObj else { return v }
    var d = JustPropDesc()
    var valueOf = JustValue.undefined
    if let op = justIntrinsicObject(h, .objectProto), justGetOwn(h, op, justStaticAtom(h, "valueOf"), &d) > 0 {
        valueOf = d.value; d.value = .undefined
        justFreePropDesc(h, &d)
    }
    _ = justDefineValue(h, v.objPtr, justStaticAtom(h, "valueOf"), valueOf, flags: 0)
    _ = justDefineValue(h, v.objPtr, JA.symToPrimitive, .undefined, flags: 0)
    return v
}

@inline(__always) nonisolated func justLocWindow(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustHostWindow {
    justHostWindowOf(h, p0)
}

nonisolated func justImpl_Location_get_href(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.href) }
nonisolated func justImpl_Location_get_protocol(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.protocolGetter) }
nonisolated func justImpl_Location_get_host(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.hostGetter) }
nonisolated func justImpl_Location_get_hostname(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.hostnameGetter) }
nonisolated func justImpl_Location_get_port(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.portGetter) }
nonisolated func justImpl_Location_get_pathname(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.pathname) }
nonisolated func justImpl_Location_get_search(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.search) }
nonisolated func justImpl_Location_get_hash(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.hash) }
nonisolated func justImpl_Location_get_origin(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justLocWindow(h, p0).current.origin) }

/// HTML "Location-object navigate": same document but the fragment = a fragment navigation (new entry, or the current
/// one replaced; hashchange when the fragment changed), else a cross-document request to the host.
nonisolated func justLocationNavigate(_ h: JustHeapPtr, _ w: JustHostWindow, _ url: WHATWGURL, replace: Bool) {
    let cur = w.current
    if url.fragment != nil && url.serialize(excludeFragment: true) == cur.serialize(excludeFragment: true) {
        if replace {
            justFree(h, JustValue(bits: w.entries[w.index].state))
            w.entries[w.index] = JustHistoryEntry(url: url.href)
        } else {
            justHistoryTruncate(h, w)
            w.entries.append(JustHistoryEntry(url: url.href))
            w.index = w.entries.count - 1
        }
        w.current = url
        w.navigation?.sessionHistoryChanged(url: url.href, kind: replace ? .replaceState : .push)
        if cur.fragment != url.fragment { justWindowPostTask(h, w, .hashchange(oldURL: cur.href, newURL: url.href)) }
        return
    }
    w.navigation?.navigate(to: url.href, kind: replace ? .replace : .assign)
}

/// Drops the entries after the current one (a new entry replaces the forward history).
nonisolated func justHistoryTruncate(_ h: JustHeapPtr, _ w: JustHostWindow) {
    while w.entries.count > w.index + 1 {
        let e = w.entries.removeLast()
        justFree(h, JustValue(bits: e.state))
    }
}

/// Parses `v` against the document URL; nil after throwing SyntaxError.
nonisolated func justLocationParse(_ h: JustHeapPtr, _ w: JustHostWindow, _ v: JustValue) -> WHATWGURL? {
    if let u = WHATWGURL.parse(justWindowString(h, v), base: w.current) { return u }
    justThrowDOMException(h, "SyntaxError", justPageSyntaxText)
    return nil
}

nonisolated func justImpl_Location_set_href(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    guard let u = justLocationParse(h, w, p1) else { return }
    justLocationNavigate(h, w, u, replace: false)
}
nonisolated func justImpl_Location_assign(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justImpl_Location_set_href(h, p0, p1)
}
nonisolated func justImpl_Location_replace(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    guard let u = justLocationParse(h, w, p1) else { return }
    justLocationNavigate(h, w, u, replace: true)
}
nonisolated func justImpl_Location_reload(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    let w = justLocWindow(h, p0)
    w.navigation?.navigate(to: w.current.href, kind: .reload)
}

nonisolated func justImpl_Location_set_protocol(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    let s = justWindowString(h, p1)
    let want = String(s.prefix { $0 != ":" }).lowercased()
    // HTML: the basic URL parse with scheme start state failing = SyntaxError.
    let ok = want.first.map { $0.isASCII && $0.isLetter } ?? false
        && want.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }
    guard ok else { justThrowDOMException(h, "SyntaxError", justPageSyntaxText); return }
    var u = w.current
    u.setProtocol(s)
    guard u.scheme == "http" || u.scheme == "https" else { return }
    justLocationNavigate(h, w, u, replace: false)
}

@inline(__always) nonisolated func justURLHasOpaquePath(_ u: WHATWGURL) -> Bool {
    if case .opaque = u.path { return true }
    return false
}

nonisolated func justImpl_Location_set_host(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    var u = w.current
    guard !justURLHasOpaquePath(u) else { return }
    u.setHost(justWindowString(h, p1))
    justLocationNavigate(h, w, u, replace: false)
}
nonisolated func justImpl_Location_set_hostname(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    var u = w.current
    guard !justURLHasOpaquePath(u) else { return }
    u.setHostname(justWindowString(h, p1))
    justLocationNavigate(h, w, u, replace: false)
}
nonisolated func justImpl_Location_set_port(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    var u = w.current
    guard u.host != nil, u.scheme != "file" else { return }   // cannot have a username/password/port
    u.setPort(justWindowString(h, p1))
    justLocationNavigate(h, w, u, replace: false)
}
nonisolated func justImpl_Location_set_pathname(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    var u = w.current
    guard !justURLHasOpaquePath(u) else { return }
    u.setPathname(justWindowString(h, p1))
    justLocationNavigate(h, w, u, replace: false)
}
nonisolated func justImpl_Location_set_search(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    var u = w.current
    u.setSearch(justWindowString(h, p1))
    justLocationNavigate(h, w, u, replace: false)
}
nonisolated func justImpl_Location_set_hash(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    let w = justLocWindow(h, p0)
    var u = w.current
    u.setHash(justWindowString(h, p1))
    if u.fragment == w.current.fragment { return }
    justLocationNavigate(h, w, u, replace: false)
}

// MARK: - History

nonisolated func justImpl_History_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justLocWindow(h, p0).entries.count)
}
nonisolated func justImpl_History_get_state(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let w = justLocWindow(h, p0)
    return justDupped(JustValue(bits: w.entries[w.index].state))
}
nonisolated func justImpl_History_get_scrollRestoration(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justLocWindow(h, p0).scrollRestoration == 1 ? "manual" : "auto")
}
nonisolated func justImpl_History_set_scrollRestoration(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int) {
    justLocWindow(h, p0).scrollRestoration = p1
}
nonisolated func justImpl_History_back(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) { justImpl_History_go(h, p0, -1) }
nonisolated func justImpl_History_forward(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) { justImpl_History_go(h, p0, 1) }
/// go(0) = reload; otherwise a traversal task (the app's polyfill queues it the same way).
nonisolated func justImpl_History_go(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32) {
    let w = justLocWindow(h, p0)
    if p1 == 0 { w.navigation?.navigate(to: w.current.href, kind: .reload); return }
    justWindowPostTask(h, w, .traverse(Int(p1)))
}

nonisolated func justImpl_History_pushState(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue,
                                            _ p3: JustValue) {
    justHistoryShared(h, p0, p1, p3, replace: false)
}
nonisolated func justImpl_History_replaceState(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue,
                                               _ p3: JustValue) {
    justHistoryShared(h, p0, p1, p3, replace: true)
}

/// HTML "shared history push/replace state steps": serialize the state, resolve + check the URL, update the entry.
nonisolated func justHistoryShared(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ data: JustValue, _ urlValue: JustValue,
                                   replace: Bool) {
    let w = justLocWindow(h, p0)
    let state = justWindowStructuredClone(h, data)
    if state.isException { return }
    var newURL = w.current
    if !urlValue.isNull {
        let s = justWindowString(h, urlValue)
        guard let u = WHATWGURL.parse(s, base: w.current), justURLCanBeRewritten(w.current, u) else {
            justFree(h, state)
            let method = replace ? "replaceState" : "pushState"
            justThrowDOMException(h, "SecurityError", "Failed to execute '\(method)' on 'History': A history state object with URL '\(s)' "
                                  + "cannot be created in a document with URL '\(w.current.href)'.")
            return
        }
        newURL = u
    }
    if replace {
        justFree(h, JustValue(bits: w.entries[w.index].state))
        w.entries[w.index] = JustHistoryEntry(url: newURL.href, state: state.bits)
    } else {
        justHistoryTruncate(h, w)
        w.entries.append(JustHistoryEntry(url: newURL.href, state: state.bits))
        w.index = w.entries.count - 1
    }
    w.current = newURL
    w.navigation?.sessionHistoryChanged(url: newURL.href, kind: replace ? .replaceState : .push)
}

/// HTML "can have its URL rewritten" (document URL -> target).
nonisolated func justURLCanBeRewritten(_ doc: WHATWGURL, _ t: WHATWGURL) -> Bool {
    if doc.scheme != t.scheme || doc.username != t.username || doc.password != t.password || doc.host != t.host || doc.port != t.port {
        return false
    }
    if doc.scheme == "http" || doc.scheme == "https" { return true }
    if doc.scheme == "file" { return doc.path == t.path }
    return doc.path == t.path && doc.query == t.query
}

// MARK: - State serialization

/// StructuredSerializeForStorage + deserialize in one step (the state stays in this realm): BRG-16's structured
/// serialization (Builtins/StructuredClone.swift). Owned result or .exception (DataCloneError, or a getter's throw).
nonisolated func justWindowStructuredClone(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    justStructuredCloneValue(h, v, forStorage: true)
}

// MARK: - Incumbent realm (for hosts that check who navigates)

/// `JUST_INCUMBENT_CONTEXT_LEGACY=1`: `incumbentContext` answers nil (hosts cannot tell which realm called them).
nonisolated let justIncumbentContextLegacy = ProcessInfo.processInfo.environment["JUST_INCUMBENT_CONTEXT_LEGACY"] == "1"

nonisolated extension JustContext {
    /// The realm of the most recent script frame on the stack (HTML's incumbent settings object, as far as the stack
    /// shows it), asked from inside a host callback. A cross-realm native call runs in the callee's realm: when a
    /// frame's script sets `top.location`, the top window's navigation host is called in the top realm, and this is the
    /// frame's context, so the host can apply the frame's sandbox (HTML "allowed by sandboxing to navigate").
    /// nil outside script, for a realm without a window, or with `JUST_INCUMBENT_CONTEXT_LEGACY=1`.
    public var incumbentContext: JustContext? {
        guard !justIncumbentContextLegacy else { return nil }
        live()
        guard let top = h.pointee.vmFP, top > h.pointee.frames else { return nil }
        let frame = (top - 1).pointee
        let index: UInt8
        if let fn = frame.fn { index = fn.pointee.realm }
        else if frame.thisV.isObj { index = frame.thisV.objPtr.pointee.realm }
        else { return nil }
        guard let realm = h.pointee.realms[Int(index)] else { return nil }
        return justHostStateIfAny(realm)?.window?.context
    }
}
