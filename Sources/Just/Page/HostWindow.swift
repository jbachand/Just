// Page/HostWindow.swift — BRG-19: the host side of the Window global (Tools/just-idl/Overlay/window.idl).
//
// Every page behaviour that needs the embedding app goes through one small public protocol here; a realm's
// `JustHostWindow` (JustContext.window) holds the hooks plus the values the host provides (document URL, navigator
// profile, screen, viewport). Nothing is required: without hooks the window behaves like a page in a hidden view
// (navigations are reported nowhere, dialogs answer as dismissed, scrolling moves the stored viewport, media queries
// use the built-in evaluator over the stored viewport).
//
// Behaviour sources: the host app's JeffJS polyfills (JSScriptEngine.swift
// `locationPolyfill` / `navigatorPolyfill` / `historyPolyfill` / viewport), which this replaces with native members.

import Foundation

// MARK: - Hooks

/// What a navigation request was (location setters / methods, history).
nonisolated public enum JustNavigationKind: String, Sendable {
    /// `location.href = …`, `location.assign()`, the other location setters, `window.location = …`.
    case assign
    /// `location.replace()`.
    case replace
    /// `location.reload()`.
    case reload
    /// Same-document: a fragment navigation (new entry), `history.pushState` (new entry).
    case push
    /// Same-document: `history.replaceState`, a replace-fragment navigation.
    case replaceState
    /// Same-document: a history traversal inside this document (back / forward / go).
    case traverse
}

/// Navigation and session history. Cross-document navigations are only REQUESTED here: the document URL changes when
/// the host commits (`JustHostWindow.url = …`, or a new realm). Same-document changes are already applied when reported.
nonisolated public protocol JustNavigationHost: AnyObject {
    /// A cross-document navigation (`kind` assign / replace / reload) to an absolute URL.
    func navigate(to url: String, kind: JustNavigationKind)
    /// The document's URL / entry changed without a load (`kind` push / replaceState / traverse).
    func sessionHistoryChanged(url: String, kind: JustNavigationKind)
    /// `history.go(delta)` left this document's entries: the host's session history should traverse.
    func traverseHistory(by delta: Int)
    /// `window.open(url, target, features)`. Returns nothing to script (the page sees `null`: no WindowProxy yet).
    func openWindow(url: String, target: String, features: String)
}
nonisolated public extension JustNavigationHost {
    func sessionHistoryChanged(url: String, kind: JustNavigationKind) {}
    func traverseHistory(by delta: Int) {}
    func openWindow(url: String, target: String, features: String) {}
}

/// Scroll behaviour of a scroll request (CSSOM View ScrollBehavior).
nonisolated public enum JustScrollBehavior: String, Sendable { case auto, instant, smooth }

/// The window's viewport, in CSS pixels.
nonisolated public struct JustViewport: Sendable, Equatable {
    public var innerWidth = 0, innerHeight = 0
    public var outerWidth = 0, outerHeight = 0
    public var screenX = 0, screenY = 0
    public var scrollX = 0.0, scrollY = 0.0
    public var devicePixelRatio = 1.0
    public init() {}
    public init(width: Int, height: Int, devicePixelRatio: Double = 1) {
        innerWidth = width; innerHeight = height; outerWidth = width; outerHeight = height
        self.devicePixelRatio = devicePixelRatio
    }
}

/// Scrolling and window geometry requests. Without a host, `scroll` moves `JustHostWindow.viewport` itself
/// (clamped at 0); with one, the host moves its view and updates `viewport` (now or later).
nonisolated public protocol JustViewportHost: AnyObject {
    func scroll(toX x: Double, y: Double, behavior: JustScrollBehavior)
    /// moveTo / moveBy / resizeTo / resizeBy (absolute values). Safari ignores them for tabs: the default does nothing.
    func moveWindow(x: Int, y: Int)
    func resizeWindow(width: Int, height: Int)
}
nonisolated public extension JustViewportHost {
    func moveWindow(x: Int, y: Int) {}
    func resizeWindow(width: Int, height: Int) {}
}

/// `window.screen`.
nonisolated public struct JustScreen: Sendable, Equatable {
    public var width = 0, height = 0, availWidth = 0, availHeight = 0, availLeft = 0, availTop = 0
    public var colorDepth: UInt32 = 24, pixelDepth: UInt32 = 24
    public init() {}
    public init(width: Int, height: Int) {
        self.width = width; self.height = height; availWidth = width; availHeight = height
    }
}

/// `navigator` values (WebKit's NavigatorID / NavigatorLanguage / NavigatorConcurrentHardware / ...).
/// The default is Safari on macOS (the values WebKit reports there); the app passes its DeviceProfile's.
nonisolated public struct JustNavigatorProfile: Sendable, Equatable {
    public var userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    public var platform = "MacIntel"
    public var vendor = "Apple Computer, Inc."
    public var vendorSub = ""
    public var appCodeName = "Mozilla"
    public var appName = "Netscape"
    public var product = "Gecko"
    public var productSub = "20030107"
    public var languages = ["en-US"]
    public var onLine = true
    public var cookieEnabled = true
    /// WebKit's rule: 4 below 8 cores, else 8 (JSScriptEngine.navigatorPolyfill).
    public var hardwareConcurrency: UInt64 = ProcessInfo.processInfo.activeProcessorCount < 8 ? 4 : 8
    public var maxTouchPoints: Int32 = 0
    public var webdriver = false
    public var pdfViewerEnabled = true
    public var standalone = false
    public init() {}
    /// HTML: appVersion = the user agent without its "Mozilla/" prefix.
    public var appVersion: String { userAgent.hasPrefix("Mozilla/") ? String(userAgent.dropFirst(8)) : userAgent }
    public var language: String { languages.first ?? "en-US" }
}

/// Evaluates a media query list (`matchMedia`). `media` is the serialized query. Without a host the built-in
/// evaluator answers from the stored viewport (Page/MediaQuery.swift).
nonisolated public protocol JustMediaQueryHost: AnyObject {
    func matches(media: String) -> Bool
}

/// The app drives animation frames: the engine asks for one when the first callback is queued, and the host calls
/// `JustContext.runAnimationFrame(timestamp:)` at its next frame (CADisplayLink).
nonisolated public protocol JustFrameScheduler: AnyObject {
    func scheduleAnimationFrame()
}

/// `getComputedStyle(element, pseudoElement)`: the resolved declarations, in the order the object lists them.
/// `node` is the element wrapper's payload word (the DOM's node reference). nil = no style (an empty declaration).
nonisolated public protocol JustComputedStyleHost: AnyObject {
    func computedStyle(node: UInt64, pseudoElement: String?) -> [(name: String, value: String)]?
    /// DOM-22: the same, keyed by the DOM-19 host element (asked first; nil falls back to `computedStyle(node:)`).
    /// `pseudoElement` is normalized: nil, or "::before" / "::after" / "::marker" / ... (lower case, two colons).
    func computedStyle(of element: JustHostNode, pseudoElement: String?) -> [(name: String, value: String)]?
}
nonisolated public extension JustComputedStyleHost {
    func computedStyle(node: UInt64, pseudoElement: String?) -> [(name: String, value: String)]? { nil }
    func computedStyle(of element: JustHostNode, pseudoElement: String?) -> [(name: String, value: String)]? { nil }
}

/// alert / confirm / prompt. The defaults answer like a dismissed dialog.
nonisolated public protocol JustDialogHost: AnyObject {
    func alert(_ message: String)
    func confirm(_ message: String) -> Bool
    func prompt(_ message: String, defaultValue: String) -> String?
    func print()
}
nonisolated public extension JustDialogHost {
    func confirm(_ message: String) -> Bool { false }
    func prompt(_ message: String, defaultValue: String) -> String? { nil }
    func print() {}
}

/// A same-document event the window would fire (popstate / hashchange); delivered to `JustHostWindow.onPageEvent`
/// until BRG-06's EventTarget dispatch is wired to the window.
nonisolated public enum JustPageEvent: Sendable, Equatable {
    case popstate
    case hashchange(oldURL: String, newURL: String)
}

// MARK: - Per-realm window

/// One per realm with a Window global (`JustContext.window`). Runtime thread only.
nonisolated public final class JustHostWindow {
    public weak var navigation: JustNavigationHost?
    public weak var viewportHost: JustViewportHost?
    /// CSS.supports(conditionText), or CSS.supports(property, value), using the page's CSS parser.
    /// Resolves an independent CSS transform list to 16 column-major values and its 2D flag.
    public var parseCSSTransform: ((String) -> ([Double], Bool)?)?
    public var animationInterpolate: ((String, String, String, Double) -> String?)?
    public var animationEasing: ((String, Double) -> Double)?
    public var cssSupports: ((String, String?) -> Bool)?
    public weak var mediaQueries: JustMediaQueryHost?
    public weak var frameScheduler: JustFrameScheduler?
    public weak var computedStyle: JustComputedStyleHost?
    public weak var dialogs: JustDialogHost?
    /// DOM-22: layout boxes / intersection rects for ResizeObserver and IntersectionObserver (Page/Observers.swift).
    public weak var layout: JustLayoutObservationHost?
    public var onPageEvent: ((JustPageEvent) -> Void)?

    public var navigator = JustNavigatorProfile()
    public var screen = JustScreen()
    public var viewport = JustViewport()
    let visualViewportState = JustVisualViewportState()
    /// `window.name` / `window.status`.
    public var name = ""
    public var status = ""
    /// `document.referrer`: the Referer of the request that loaded the document ("" = none). Set by the host.
    public var referrer = ""
    /// `document.domain` after a script set it (nil: the origin's host).
    var effectiveDomain: String?
    /// `prefers-color-scheme` for the built-in media evaluator.
    public var prefersDark = false
    /// The permission set `navigator.permissions.query` reads: permission name -> "granted" / "denied" / "prompt"
    /// (a missing name is "prompt"). Page/Permissions.swift.
    public var permissionStates: [String: String] = [:]

    /// The document URL (`location`). Setting it is a host-side commit: no navigation is reported, and the session
    /// history entries of the previous document are dropped.
    public var url: String {
        get { current.href }
        set {
            current = WHATWGURL.parse(newValue, base: nil as WHATWGURL?) ?? WHATWGURL.parse("about:blank", base: nil as WHATWGURL?)!
            effectiveDomain = nil
            entries = [JustHistoryEntry(url: current.href)]
            index = 0
        }
    }

    // ---- engine state ----
    var current: WHATWGURL = WHATWGURL.parse("about:blank", base: nil as WHATWGURL?)!
    var entries: [JustHistoryEntry] = [JustHistoryEntry(url: "about:blank")]
    var index = 0
    var scrollRestoration = 0                      // ScrollRestoration enum index: 0 auto, 1 manual
    var frames: [(id: Int32, callback: UInt64)] = []   // rAF callbacks (owned)
    var nextFrameID: Int32 = 0
    let animations = JustWebAnimations()
    var frameRequested = false
    var idle: [(id: UInt32, callback: UInt64)] = []    // requestIdleCallback callbacks (owned)
    var nextIdleID: UInt32 = 0
    var idlePosted = false
    var idleEnabled = false
    var languagesArray: UInt64 = JustValue.undefined.bits   // navigator.languages (owned, frozen)
    var languagesSource: [String] = []
    var pluginArray: UInt64 = JustValue.undefined.bits     // PLUGINS: navigator.plugins (owned, Page/Plugins.swift)
    var mimeTypeArray: UInt64 = JustValue.undefined.bits   // navigator.mimeTypes (owned)
    /// DOM-22: registered Resize / Intersection observers and the live MediaQueryLists (Page/Observers.swift).
    let observers = JustPageObservers()
    /// Views of windows of other origins (Page/CrossOriginWindow.swift).
    let crossOriginViews = JustCrossOriginViews()
    weak var context: JustContext?
    var frameEmbedding: JustFrameEmbedding?
    /// HTML "sandboxed origin browsing context flag": the document's origin is a new opaque origin (serialized "null")
    /// whatever its URL (`configureCrossOriginFrame(opaqueOrigin:)`). `location.origin` still follows the URL.
    var opaqueOrigin = false
    /// The serialized origin of the window's document (`window.origin`, messages, storage, fetch).
    var origin: String { opaqueOrigin && !justFrameOpaqueOriginLegacy ? "null" : current.origin }
    var retiredFrameDocument = false
    let realmIndex: UInt8

    init(realmIndex: UInt8) { self.realmIndex = realmIndex }

    /// Releases every JS value the window holds (realm destroy, runtime / heap teardown).
    func release(_ h: JustHeapPtr) {
        observers.release(h)
        crossOriginViews.release(h)
        animations.release(h)
        for f in frames { justFree(h, JustValue(bits: f.callback)) }
        for f in idle { justFree(h, JustValue(bits: f.callback)) }
        frames.removeAll(); idle.removeAll()
        justFree(h, JustValue(bits: languagesArray)); languagesArray = JustValue.undefined.bits
        justFree(h, JustValue(bits: pluginArray)); pluginArray = JustValue.undefined.bits
        justFree(h, JustValue(bits: mimeTypeArray)); mimeTypeArray = JustValue.undefined.bits
        for i in entries.indices { justFree(h, JustValue(bits: entries[i].state)); entries[i].state = JustValue.null.bits }
    }
}

/// One session-history entry of this document. `state` is owned (null when none).
nonisolated struct JustHistoryEntry {
    var url: String
    var state: UInt64 = JustValue.null.bits
}

// MARK: - Lookup and lifetime

/// The window of realm `r` (made on first use).
nonisolated func justHostWindow(_ r: JustRealmPtr) -> JustHostWindow {
    let s = justHostState(r)
    if let w = s.window { return w }
    let w = JustHostWindow(realmIndex: r.pointee.index)
    s.window = w
    return w
}
/// The window of the realm that made `o` (a global or a page wrapper).
nonisolated func justHostWindowOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustHostWindow {
    justHostWindow(h.pointee.realms[Int(o.pointee.realm)] ?? h.pointee.realm)
}

/// Realm destroy (justRealmDestroy): the window's callbacks and history states.
nonisolated func justWindowReleaseRealm(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    justHostStateIfAny(r)?.window?.release(h)
}
/// Runtime / heap teardown: every realm's window (idempotent).
nonisolated func justWindowTeardown(_ h: JustHeapPtr) {
    for i in 0..<256 { if let r = h.pointee.realms[i] { justWindowReleaseRealm(h, r) } }
}
