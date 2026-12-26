// Profiles.swift — HOST-03 (WS-02): feature profiles. Which web-surface families `justInstallWebSurface` puts on a
// realm's global, as a runtime switch (`JustOptions.features`). One `Just` product: every profile links the same code
// (the generated table is static data), so a profile changes the fresh-realm cost (lazy global entries, host globals),
// not the binary. `bench/just/weight.sh` (HOST-05) measures both per profile against the §11b budget rows.
//
// Families (an interface's family comes from `justWebFamily(of:)`):
//   core      DOMException, console, events (EventTarget/Event/CustomEvent), AbortController/Signal, TextEncoder/
//             Decoder, URL, URLSearchParams, MessageChannel/Port/Event, BroadcastChannel, performance, crypto, atob/btoa.
//             Always installed when the scope is not `.none`.
//   fetch     Headers, Blob, File, FormData, Request, Response, FileReader, and Streams interfaces
//             (+ fetch() and navigator.sendBeacon; structuredClone is core, HTML §2.7).
//   storage   Storage, StorageEvent, localStorage / sessionStorage.
//   net       XMLHttpRequest, WebSocket, EventSource, CloseEvent (none merged yet).
//   domLite   Window as the [Global] interface + Location, History, Navigator, Screen, BarProp, MediaQueryList,
//             IdleDeadline, UI events (UIEvent and its subclasses, Touch, TouchList).
//   dom       the node tree: Node, Document, Element, CharacterData, Text, Comment, NodeList, HTMLCollection, HTML*,
//             SVG*, CSS*, observers.
//   idb       IDB* and DOMStringList.
//   modules   host module loading (reserved; nothing in the web surface yet).
//   (Worker, WorkerGlobalScope, DedicatedWorkerGlobalScope, WorkerLocation, WorkerNavigator, ErrorEvent are core:
//   worker realms work whatever the dom profile.)
// An interface no rule names is core (a new package is never hidden by a profile by accident; the HOST-03 test lists
// the current table so a new family member is classified on purpose).

import Foundation

/// Web-surface families (HOST-03). `JustOptions.features`; `.all` (default) = every family.
nonisolated public struct JustWebFeatures: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let core = JustWebFeatures(rawValue: 1 << 0)
    public static let fetch = JustWebFeatures(rawValue: 1 << 1)
    public static let storage = JustWebFeatures(rawValue: 1 << 2)
    public static let net = JustWebFeatures(rawValue: 1 << 3)
    public static let domLite = JustWebFeatures(rawValue: 1 << 4)
    public static let dom = JustWebFeatures(rawValue: 1 << 5)
    public static let idb = JustWebFeatures(rawValue: 1 << 6)
    public static let modules = JustWebFeatures(rawValue: 1 << 7)
    public static let all = JustWebFeatures(rawValue: 0xFF)

    /// Family names as `JustOptions.disabledFeatures` / JUST_FEATURES spell them.
    public static let names: [(String, JustWebFeatures)] = [
        ("core", .core), ("fetch", .fetch), ("storage", .storage), ("net", .net),
        ("dom-lite", .domLite), ("dom", .dom), ("idb", .idb), ("modules", .modules),
    ]

    /// Parses a comma list of family names ("core,fetch,storage"; "all"); nil when a name is unknown.
    public init?(list: String) {
        var f: JustWebFeatures = []
        for part in list.split(separator: ",") {
            let n = part.trimmingCharacters(in: .whitespaces).lowercased()
            if n.isEmpty { continue }
            if n == "all" { f.formUnion(.all); continue }
            guard let m = JustWebFeatures.names.first(where: { $0.0 == n }) else { return nil }
            f.formUnion(m.1)
        }
        self = f
    }
}

/// The profile ladder of JUST_ENGINE.md WS-02: each step adds one family to the one before
/// (`core`, `+fetch`, `+storage`, `+net`, `+dom-lite`, `+dom`, `+idb`, `+modules` = all).
nonisolated public enum JustWebProfile: String, Sendable, CaseIterable {
    case core, fetch, storage, net, domLite = "dom-lite", dom, idb, modules

    public var features: JustWebFeatures {
        var f: JustWebFeatures = []
        for p in JustWebProfile.allCases {
            f.formUnion(p.family)
            if p == self { break }
        }
        return f
    }

    /// The one family this step adds.
    public var family: JustWebFeatures {
        switch self {
        case .core: return .core
        case .fetch: return .fetch
        case .storage: return .storage
        case .net: return .net
        case .domLite: return .domLite
        case .dom: return .dom
        case .idb: return .idb
        case .modules: return .modules
        }
    }
}

nonisolated extension JustOptions {
    /// The families installed: `features` minus every family named in `disabledFeatures`; core always stays.
    var effectiveWebFeatures: JustWebFeatures {
        var f = features
        for (n, m) in JustWebFeatures.names where disabledFeatures.contains(n) { f.subtract(m) }
        return f.union(.core)
    }
}

// MARK: - Classification

nonisolated private let justWebFamilyTable: [String: JustWebFeatures] = {
    var t: [String: JustWebFeatures] = [:]
    for n in ["PerformanceTiming", "PerformanceResourceTiming", "PerformanceNavigationTiming", "PerformancePaintTiming", "PromiseRejectionEvent"] { t[n] = .core }
    for n in ["Headers", "Blob", "File", "FormData", "Request", "Response", "FileReader",
              "ReadableStream", "ReadableStreamDefaultReader", "ReadableStreamBYOBReader", "ReadableStreamDefaultController",
              "ReadableByteStreamController", "ReadableStreamBYOBRequest", "WritableStream", "WritableStreamDefaultWriter",
              "WritableStreamDefaultController", "TransformStream", "TransformStreamDefaultController", "TextEncoderStream",
              "TextDecoderStream", "ByteLengthQueuingStrategy", "CountQueuingStrategy", "CompressionStream",
              "DecompressionStream"] { t[n] = .fetch }
    for n in ["Storage", "StorageEvent", "StorageManager"] { t[n] = .storage }
    for n in ["XMLHttpRequest", "XMLHttpRequestEventTarget", "XMLHttpRequestUpload", "ProgressEvent", "WebSocket",
              "CloseEvent", "EventSource"] { t[n] = .net }
    for n in ["Window", "Location", "History", "Navigator", "Screen", "BarProp", "VisualViewport", "MediaQueryList", "IdleDeadline", "MediaQueryListEvent",
              "UIEvent", "MouseEvent", "PointerEvent", "KeyboardEvent", "FocusEvent", "InputEvent", "CompositionEvent",
              "WheelEvent", "Touch", "TouchList", "TouchEvent", "PopStateEvent", "HashChangeEvent", "PageTransitionEvent", "BeforeUnloadEvent",
              "TransitionEvent", "AnimationEvent", "Permissions", "PermissionStatus",
              "ClipboardEvent", "DragEvent", "ToggleEvent", "SecurityPolicyViolationEvent", "DeviceMotionEvent",
              "DeviceOrientationEvent", "PluginArray", "MimeTypeArray", "Plugin", "MimeType"] {
        t[n] = .domLite
    }
    for n in ["Node", "Document", "DocumentFragment", "DocumentType", "Element", "CharacterData", "Text", "Comment",
              "NodeList", "HTMLCollection", "Attr", "NamedNodeMap", "DOMTokenList", "Range", "StaticRange", "Selection",
              "ShadowRoot", "DOMParser", "XMLSerializer", "TreeWalker", "NodeIterator", "MutationObserver", "CustomElementRegistry",
              "MutationRecord", "ResizeObserver", "IntersectionObserver", "DOMRect", "DOMRectReadOnly", "DOMRectList", "Image",
              "Animation", "KeyframeEffect", "DocumentTimeline", "AnimationTimeline", "CSS", "DOMPoint", "DOMPointReadOnly", "DOMMatrix", "DOMMatrixReadOnly",
              "ValidityState", "SubmitEvent", "FormDataEvent", "RadioNodeList",
              "ProcessingInstruction", "CDATASection", "XMLDocument", "DOMImplementation", "ResizeObserverEntry",
              "ResizeObserverSize", "IntersectionObserverEntry", "AbstractRange", "NodeFilter", "XPathResult",
              "XPathExpression", "XPathEvaluator", "MediaError", "TimeRanges", "CanvasRenderingContext2D", "CanvasGradient", "CanvasPattern", "Path2D", "ImageData",
              "StyleSheet", "FontFaceSet", "FontFace", "TextMetrics", "StyleSheetList", "MediaList",
              "TextTrackList", "TextTrack", "TextTrackCueList", "TextTrackCue", "VTTCue", "VTTRegion", "TrackEvent"] { t[n] = .dom }
    return t
}()

/// The family of interface `name`.
nonisolated func justWebFamily(of name: String) -> JustWebFeatures {
    if let f = justWebFamilyTable[name] { return f }
    if name.hasPrefix("HTML") || name.hasPrefix("SVG") || name.hasPrefix("CSS") || name == "MathMLElement" || name == "DOMStringMap" { return .dom }
    if name.hasPrefix("IDB") || name == "DOMStringList" { return .idb }
    return .core
}

/// Per-interface include flags for `features` over `table` (nil = every interface; the common case costs nothing).
nonisolated func justWebFamilyFilter(_ table: JustIDLTable, _ features: JustWebFeatures) -> [Bool]? {
    let hidden = justWebLegacyHiddenInterfaces
    if features.isSuperset(of: .all) && hidden.isEmpty { return nil }
    return table.interfaces.map {
        let name = $0.name.description
        return features.contains(justWebFamily(of: name)) && !hidden.contains(name)
    }
}

/// Interfaces a `JUST_<NAME>_LEGACY=1` switch keeps off the global (the behaviour before they existed).
nonisolated let justWebLegacyHiddenInterfaces: Set<String> = {
    var s = Set<String>()
    if justCompressionStreamsLegacy { s.formUnion(["CompressionStream", "DecompressionStream"]) }
    if justPermissionsLegacy { s.formUnion(["Permissions", "PermissionStatus"]) }
    if justHTMLMoreElementsLegacy { s.formUnion(justHTMLMoreInterfaceNames) }
    if justHTMLDocumentLegacy { s.insert("HTMLDocument") }
    if justFileReaderLegacy { s.insert("FileReader") }
    if justXMLSerializerLegacy { s.insert("XMLSerializer") }
    if justMoreEventsLegacy { s.formUnion(justMoreEventInterfaceNames) }
    if justStyleSheetListLegacy { s.insert("StyleSheetList") }
    if justPluginsLegacy { s.formUnion(justPluginInterfaceNames) }
    if justTextTracksLegacy { s.formUnion(justTextTrackInterfaceNames) }
    if justCSSRulesLegacy { s.formUnion(justCSSRuleInterfaceNames) }
    if justSVGMoreElementsLegacy { s.formUnion(justSVGMoreInterfaceNames) }
    return s
}()
