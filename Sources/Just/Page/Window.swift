// Page/Window.swift — BRG-19: the Window interface's members (window.idl), implemented on the realm global.
//
// The global IS the Window: its [[Prototype]] is Window.prototype and the Window's regular attributes / operations are
// its own properties (lazy entries, IDLTable.swift `justIDLInstallGlobalInterface`). `window`, `self`, `frames`, `top`,
// `parent` and `globalThis` are the global itself (no separate WindowProxy yet). Host behaviour goes through the hooks
// of Page/HostWindow.swift. Texts: the binding layer's (Bindings/Runtime.swift); DOMException texts from the app's
// polyfills (the host app's JSScriptEngine.swift).

import Foundation

// MARK: - Shared helpers

/// The realm global's interface rows that stay off the global until the host asks (Safari has no requestIdleCallback;
/// the app leaves it undefined): `JustHostWindow.enableIdleCallbacks()` adds them.
nonisolated func justIDLGlobalRowDeferred(_ h: JustHeapPtr, _ m: JustMember) -> Bool {
    let a = justIDLRowAtom(h, m)
    return a == justStaticAtom(h, "requestIdleCallback") || a == justStaticAtom(h, "cancelIdleCallback")
}

/// A pending exception after host-run script: to `h.errorHook`, cleared. false = a termination (left pending).
@discardableResult
nonisolated func justWindowReportException(_ h: JustHeapPtr) -> Bool {
    guard justHasException(h) else { return true }
    guard let e = justTakeCatchableException(h) else { return false }
    if let hook = h.pointee.errorHook { hook(UnsafeMutableRawPointer(h), e.bits, nil) }
    justFree(h, e)
    return true
}

@inline(__always) nonisolated func justWindowString(_ h: JustHeapPtr, _ v: JustValue) -> String {
    justToSwiftString(h, v) ?? ""
}

/// A wrapper (owned) of interface `name` for a page object with no payload (Location, History, Navigator, ...).
nonisolated func justWindowNewWrapper(_ h: JustHeapPtr, _ name: StaticString) -> JustValue {
    guard let id = justIDLInterfaceId(h, name) else { return .null }
    return justIDLNewWrapper(h, id, payload: nil)
}

/// Calls a generated getter thunk on the global (reuses its [SameObject] cache).
@inline(__always) nonisolated func justWindowCallGetter(_ h: JustHeapPtr, _ fn: JustNativeFn, _ g: UnsafeMutablePointer<JustObject>) -> JustValue {
    var dummy = JustValue.undefined
    return withUnsafeMutablePointer(to: &dummy) { p in
        JustValue(bits: fn(UnsafeMutableRawPointer(h), JustValue.obj(g).bits, UnsafeMutableRawPointer(p), 0, UnsafeMutableRawPointer(p)))
    }
}

// MARK: - WindowProxy-valued attributes (the global itself)

nonisolated func justImpl_Window_get_window(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(.obj(p0)) }
nonisolated func justImpl_Window_get_self(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(.obj(p0)) }
nonisolated func justImpl_Window_get_frames(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(.obj(p0)) }
nonisolated func justImpl_Window_get_top(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFrameRelativeWindow(h, p0, top: true)
}
nonisolated func justImpl_Window_get_parent(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFrameRelativeWindow(h, p0, top: false)
}
nonisolated func justImpl_Window_get_opener(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { .null }
nonisolated func justImpl_Window_get_frameElement(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justFrameElement(h, p0)
}
nonisolated func justImpl_Window_get_closed(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { false }
nonisolated func justImpl_Window_get_length(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { 0 }

nonisolated func justImpl_Window_get_name(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justHostWindowOf(h, p0).name)
}
nonisolated func justImpl_Window_set_name(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justHostWindowOf(h, p0).name = justWindowString(h, p1)
}
nonisolated func justImpl_Window_get_status(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justHostWindowOf(h, p0).status)
}
nonisolated func justImpl_Window_set_status(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justHostWindowOf(h, p0).status = justWindowString(h, p1)
}

// MARK: - Page objects ([SameObject]: the thunk caches the first result on the global)

nonisolated func justImpl_Window_get_location(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewLocationObject(h)
}
nonisolated func justImpl_Window_get_history(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justWindowNewWrapper(h, "History")
}
nonisolated func justImpl_Window_get_navigator(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justWindowNewWrapper(h, "Navigator")
}
/// WebKit: `clientInformation === navigator` (the [SameObject] navigator).
nonisolated func justImpl_Window_get_clientInformation(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justWindowCallGetter(h, justIDL_Window_get_navigator, p0)
}
nonisolated func justImpl_Window_get_screen(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    justWindowNewWrapper(h, "Screen")
}
nonisolated func justImpl_Window_get_locationbar(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justWindowNewWrapper(h, "BarProp") }
nonisolated func justImpl_Window_get_menubar(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justWindowNewWrapper(h, "BarProp") }
nonisolated func justImpl_Window_get_personalbar(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justWindowNewWrapper(h, "BarProp") }
nonisolated func justImpl_Window_get_scrollbars(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justWindowNewWrapper(h, "BarProp") }
nonisolated func justImpl_Window_get_statusbar(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justWindowNewWrapper(h, "BarProp") }
nonisolated func justImpl_Window_get_toolbar(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justWindowNewWrapper(h, "BarProp") }

// MARK: - Viewport (CSSOM View)

@inline(__always) nonisolated func justVP(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustViewport {
    justHostWindowOf(h, p0).viewport
}
nonisolated func justImpl_Window_get_innerWidth(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).innerWidth) }
nonisolated func justImpl_Window_get_innerHeight(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).innerHeight) }
nonisolated func justImpl_Window_get_outerWidth(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).outerWidth) }
nonisolated func justImpl_Window_get_outerHeight(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).outerHeight) }
nonisolated func justImpl_Window_get_screenX(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).screenX) }
nonisolated func justImpl_Window_get_screenLeft(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).screenX) }
nonisolated func justImpl_Window_get_screenY(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).screenY) }
nonisolated func justImpl_Window_get_screenTop(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justVP(h, p0).screenY) }
nonisolated func justImpl_Window_get_scrollX(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double { justVP(h, p0).scrollX }
nonisolated func justImpl_Window_get_pageXOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double { justVP(h, p0).scrollX }
nonisolated func justImpl_Window_get_scrollY(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double { justVP(h, p0).scrollY }
nonisolated func justImpl_Window_get_pageYOffset(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double { justVP(h, p0).scrollY }
nonisolated func justImpl_Window_get_devicePixelRatio(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Double { justVP(h, p0).devicePixelRatio }

/// CSSOM View "normalize non-finite values": NaN / ±Infinity -> 0.
@inline(__always) nonisolated func justScrollFinite(_ x: Double) -> Double { x.isFinite ? x : 0 }

nonisolated func justWindowScroll(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, x: Double, y: Double, behavior: Int) {
    let w = justHostWindowOf(h, p0)
    let b: JustScrollBehavior = behavior == 1 ? .instant : behavior == 2 ? .smooth : .auto
    let nx = justScrollFinite(x), ny = justScrollFinite(y)
    if let vh = w.viewportHost { vh.scroll(toX: nx, y: ny, behavior: b); return }
    w.viewport.scrollX = max(0, nx); w.viewport.scrollY = max(0, ny)
}
nonisolated func justImpl_Window_scroll_0(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustIDLDict_ScrollToOptions) {
    let v = justVP(h, p0)
    justWindowScroll(h, p0, x: p1.left ?? v.scrollX, y: p1.top ?? v.scrollY, behavior: p1.behavior)
}
nonisolated func justImpl_Window_scroll_1(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Double, _ p2: Double) {
    justWindowScroll(h, p0, x: p1, y: p2, behavior: 0)
}
nonisolated func justImpl_Window_scrollTo_0(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustIDLDict_ScrollToOptions) {
    justImpl_Window_scroll_0(h, p0, p1)
}
nonisolated func justImpl_Window_scrollTo_1(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Double, _ p2: Double) {
    justWindowScroll(h, p0, x: p1, y: p2, behavior: 0)
}
nonisolated func justImpl_Window_scrollBy_0(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustIDLDict_ScrollToOptions) {
    let v = justVP(h, p0)
    justWindowScroll(h, p0, x: v.scrollX + justScrollFinite(p1.left ?? 0), y: v.scrollY + justScrollFinite(p1.top ?? 0), behavior: p1.behavior)
}
nonisolated func justImpl_Window_scrollBy_1(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Double, _ p2: Double) {
    let v = justVP(h, p0)
    justWindowScroll(h, p0, x: v.scrollX + justScrollFinite(p1), y: v.scrollY + justScrollFinite(p2), behavior: 0)
}

nonisolated func justImpl_Window_moveTo(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32, _ p2: Int32) {
    justHostWindowOf(h, p0).viewportHost?.moveWindow(x: Int(p1), y: Int(p2))
}
nonisolated func justImpl_Window_moveBy(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32, _ p2: Int32) {
    let w = justHostWindowOf(h, p0)
    w.viewportHost?.moveWindow(x: w.viewport.screenX + Int(p1), y: w.viewport.screenY + Int(p2))
}
nonisolated func justImpl_Window_resizeTo(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32, _ p2: Int32) {
    justHostWindowOf(h, p0).viewportHost?.resizeWindow(width: Int(p1), height: Int(p2))
}
nonisolated func justImpl_Window_resizeBy(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: Int32, _ p2: Int32) {
    let w = justHostWindowOf(h, p0)
    w.viewportHost?.resizeWindow(width: w.viewport.outerWidth + Int(p1), height: w.viewport.outerHeight + Int(p2))
}

// MARK: - Operations without page effect here

nonisolated func justImpl_Window_close(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_Window_focus(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_Window_blur(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_Window_stop(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_Window_captureEvents(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_Window_releaseEvents(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {}

/// window.open: reported to the host with the URL resolved against the document; no WindowProxy yet (null).
nonisolated func justImpl_Window_open(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue,
                                      _ p3: JustValue) -> JustValue {
    let w = justHostWindowOf(h, p0)
    let raw = justWindowString(h, p1)
    var url = "about:blank"
    if !raw.isEmpty {
        guard let u = WHATWGURL.parse(raw, base: w.current) else {
            return justThrowDOMException(h, "SyntaxError", "The string did not match the expected pattern.")
        }
        url = u.href
    }
    w.navigation?.openWindow(url: url, target: justWindowString(h, p2), features: justWindowString(h, p3))
    return .null
}

// MARK: - Dialogs

nonisolated func justImpl_Window_alert(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) {
    justHostWindowOf(h, p0).dialogs?.alert(justWindowString(h, p1))
}
nonisolated func justImpl_Window_confirm(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue) -> Bool {
    justHostWindowOf(h, p0).dialogs?.confirm(justWindowString(h, p1)) ?? false
}
nonisolated func justImpl_Window_prompt(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue, _ p2: JustValue) -> JustValue {
    guard let r = justHostWindowOf(h, p0).dialogs?.prompt(justWindowString(h, p1), defaultValue: justWindowString(h, p2)) else { return .null }
    return justNewString(h, r)
}
nonisolated func justImpl_Window_print(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) {
    justHostWindowOf(h, p0).dialogs?.print()
}

// MARK: - getComputedStyle

nonisolated func justImpl_Window_getComputedStyle(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>, _ p1: JustValue,
                                                  _ p2: JustValue) -> JustValue {
    // Argument 1 must be an Element (once a DOM interface set provides one; any object until then).
    if let eid = justIDLInterfaceId(h, "Element") {
        guard justIDLImplements(h, p1, eid) else {
            return JustValue(bits: justIDLThrowInstanceOf(h, "Argument 1 ('element') to Window.getComputedStyle", "Element"))
        }
    } else if !p1.isObj {
        return JustValue(bits: justIDLThrowInstanceOf(h, "Argument 1 ('element') to Window.getComputedStyle", "Element"))
    }
    let w = justHostWindowOf(h, p0)
    let node = UInt64(UInt(bitPattern: justIDLPayload(p1.objPtr)))
    // DOM-22 (DOM/CSSOM.swift): pseudo-element normalized, host asked by element first.
    guard let pseudo = justCSSOMPseudoElement(p2.isUndefinedOrNull ? nil : justWindowString(h, p2)) else {
        return justCSSStyleComputed(h, [])
    }
    var decls: [(name: String, value: String)]? = nil
    if let host = w.computedStyle {
        if let el = justDOMHostNode(h, p1) { decls = host.computedStyle(of: el, pseudoElement: pseudo) }
        if decls == nil { decls = host.computedStyle(node: node, pseudoElement: pseudo) }
    }
    return justCSSStyleComputed(h, decls ?? [])
}

// MARK: - Public API on the context

nonisolated public extension JustContext {
    /// The realm's Window host side (hooks, document URL, navigator / screen / viewport values). Made on first use.
    var window: JustHostWindow {
        live()
        let w = justHostWindow(realm)
        w.context = self
        return w
    }
}
