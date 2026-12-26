// DOM/Console.swift — BRG-03: the impl side of `namespace console` (Tools/just-idl/Overlay/web.idl ->
// Bindings/Web.generated.swift) and the host sink.
//
// WebKit's behaviour (JavaScriptCore ConsoleClient + WebCore PageConsoleClient / InspectorConsoleAgent) is the
// reference: one ConsoleMessage per call with a level (log, info, warning, error, debug) and a type (log, dir, dirxml,
// table, trace, startGroup, startGroupCollapsed, endGroup, clear, assert, timing, profile, profileEnd, ...). Every
// message goes to the realm's `JustConsoleSink` (JustContext.consoleSink, or JustRuntime.consoleSink for every realm;
// just-cli prints to stdout). Formatting rules: DOM/ConsoleFormat.swift. Texts (WebKit's):
//   count       "<label>: <n>" (level debug)          countReset of an unknown label: warning "Counter \"<label>\" does not exist"
//   time twice  warning "Timer \"<label>\" already exists"     timeLog / timeEnd unknown: warning "Timer \"<label>\" does not exist"
//   timeLog / timeEnd  "<label>: <ms with 3 decimals>ms" (+ the extra data for timeLog; type timing, level debug)
//   assert      "Assertion failed" / "Assertion failed: <message>" (type assert, level error); nothing when true
//   clear       "Console was cleared" (type clear)
//   trace       the message (or "console.trace()" when empty) with `stack` = the script frames (type trace)
// profile / profileEnd / takeHeapSnapshot / record / recordEnd / screenshot / timeStamp are inspector-only in WebKit:
// they post nothing without an attached inspector, so they post nothing here.
// group / groupCollapsed post a start message (text = the data, or "console.group" when empty) and indent later
// messages (`groupDepth`); groupEnd posts an end message and never goes below 0.
// Per-realm state (counters, timers, depth) lives on the realm's JustHostState and dies with it.

import Foundation

/// WebKit's MessageLevel.
nonisolated public enum JustConsoleLevel: String, Sendable { case log, info, warning, error, debug }
/// WebKit's MessageType.
nonisolated public enum JustConsoleType: String, Sendable {
    case log, dir, dirxml, table, trace, startGroup, startGroupCollapsed, endGroup, clear, assert, timing
}

/// One console message, as a host receives it.
nonisolated public struct JustConsoleMessage: Sendable {
    public var level: JustConsoleLevel
    public var type: JustConsoleType
    /// The formatted text (DOM/ConsoleFormat.swift rules).
    public var text: String
    /// Open groups when the message was posted (a start-group message has the depth before it opens).
    public var groupDepth: Int
    /// The calling script frame (0 / "" when none).
    public var url: String
    public var line: Int
    public var column: Int
    /// console.trace: the script frames, JSC `stack` format; nil otherwise.
    public var stack: String?
}

/// Receives every console message of a realm (on the runtime's thread).
public typealias JustConsoleSink = (JustConsoleMessage) -> Void

/// Which global scope the web surface (BRG-01 DOMException, BRG-03 console, later the DOM-12 corpus) is installed as.
nonisolated public enum JustGlobalScope: String, Sendable, Equatable {
    /// No web surface: the realm's global is ECMAScript only (jsc's global; the default for JustRuntime).
    case none
    /// [Exposed=Window] interfaces.
    case window
    /// [Exposed=Worker] interfaces (a dedicated worker's global).
    case worker
}

/// Per-realm console state.
nonisolated final class JustConsoleState {
    var sink: JustConsoleSink?
    var counts: [String: Int] = [:]
    var timers: [String: UInt64] = [:]
    var depth = 0
}

nonisolated extension JustHostState {
    var console: JustConsoleState {
        if let c = consoleState { return c }
        let c = JustConsoleState(); consoleState = c; return c
    }
}

/// The stdout sink just-cli installs: one line per message, two spaces per open group; `stack` on the lines after.
/// An end-group message prints nothing.
public nonisolated(unsafe) let justConsoleStdoutSink: JustConsoleSink = { m in
    if m.type == .endGroup { return }
    let pad = String(repeating: "  ", count: m.groupDepth)
    var s = pad + m.text
    if let st = m.stack, !st.isEmpty { s += "\n" + st.split(separator: "\n", omittingEmptySubsequences: false).map { pad + $0 }.joined(separator: "\n") }
    print(s)
}

// MARK: - Install

/// Installs the web surface on the current realm for `scope` (lazy IDL globals, DOM-15) and, when given, its console
/// sink. A realm with `.none` gets nothing. Call once per realm, after the builtins.
/// `features` (HOST-03, API/Profiles.swift): the families put on the global; core is always installed.
nonisolated func justInstallWebSurface(_ h: JustHeapPtr, scope: JustGlobalScope, sink: JustConsoleSink?,
                                       features: JustWebFeatures = .all) {
    guard scope != .none, h.pointee.realm.pointee.idl == nil else { return }
    let features = features.union(.core)
    justIDLInstall(h, justIDLTable_Web, exposed: scope == .window ? JustIDLExposed.window : JustIDLExposed.worker | JustIDLExposed.dedicatedWorker,
                   include: justWebFamilyFilter(justIDLTable_Web, features))
    justBase64Install(h, h.pointee.realm.pointee.global, lazy: !justIDLEagerDefault)   // BRG-04 atob / btoa
    justStructuredCloneInstall(h, h.pointee.realm.pointee.global, lazy: !justIDLEagerDefault)   // BRG-16 structuredClone
    justReportErrorInstall(h, h.pointee.realm.pointee.global, lazy: !justIDLEagerDefault)
    if features.contains(.fetch) {                      // BRG-10b fetch (HOST-03: the fetch family)
        justFetchInstall(h, h.pointee.realm.pointee.global, lazy: !justIDLEagerDefault)
    } else if features.contains(.domLite), let nav = justIDLInterfaceId(h, "Navigator") {
        // sendBeacon rides the fetch path: Navigator stays (dom-lite), the beacon member does not.
        _ = justDelete(h, justIDLPrototype(h, nav), justStaticAtom(h, "sendBeacon"))
    }
    if justHTMLMoreElementsLegacy {   // DOM/Impl/HTMLMoreElements.swift: no Option factory
        _ = justDelete(h, justGlobal(h), justStaticAtom(h, "Option"))
    }
    if justStyleSheetListLegacy {   // DOM/Impl/StyleSheetList.swift
        for id in [justIDLInterfaceId(h, "Document"), justIDLInterfaceId(h, "ShadowRoot")].compactMap({ $0 }) {
            _ = justDelete(h, justIDLPrototype(h, id), justAtom(h, "styleSheets"))
        }
    }
    if justTextTracksLegacy, let media = justIDLInterfaceId(h, "HTMLMediaElement") {   // DOM/TextTracks.swift
        for name in ["textTracks", "addTextTrack"] { _ = justDelete(h, justIDLPrototype(h, media), justAtom(h, name)) }
    }
    if justPluginsLegacy, let nav = justIDLInterfaceId(h, "Navigator") {   // Page/Plugins.swift
        for name in ["plugins", "mimeTypes"] { _ = justDelete(h, justIDLPrototype(h, nav), justAtom(h, name)) }
    }
    if justPermissionsLegacy, let nav = justIDLInterfaceId(h, "Navigator") {   // Page/Permissions.swift
        _ = justDelete(h, justIDLPrototype(h, nav), justStaticAtom(h, "permissions"))
    }
    if justCheckVisibilityLegacy, let el = justIDLInterfaceId(h, "Element") {   // DOM/Impl/CheckVisibility.swift
        _ = justDelete(h, justIDLPrototype(h, el), justStaticAtom(h, "checkVisibility"))
    }
    if justCanvasHitTestLegacy, let c2d = justIDLInterfaceId(h, "CanvasRenderingContext2D") {   // DOM/CanvasHitTest.swift
        let proto = justIDLPrototype(h, c2d)
        for name in ["isPointInPath", "isPointInStroke"] { _ = justDelete(h, proto, justAtom(h, name)) }
    }
    if justNodeNamespacesLegacy, let node = justIDLInterfaceId(h, "Node") {      // DOM/Impl/NodeNamespaces.swift
        let proto = justIDLPrototype(h, node)
        for name in ["lookupPrefix", "lookupNamespaceURI", "isDefaultNamespace"] { _ = justDelete(h, proto, justAtom(h, name)) }
    }
    justWebGlobalAttrsInstall(h, scope: scope, features: features)          // BRG-08: performance, crypto (+ the time origin)
    if justEventSignalHooks == nil {                    // BRG-06 listeners reach BRG-07's AbortSignal
        justEventSignalHooks = JustEventSignalHooks(isAborted: { justAbortSignalIsAborted($0) },
                                                    addAbortStep: { _, s, f in justAbortSignalAddAlgorithm(s, f) })
    }
    justEventRealmInit(h)                               // BRG-06: the realm's time origin for Event.timeStamp
    if scope == .window { justDOMInstallEventProvider(h.pointee.realm) }
    if scope == .window && features.contains(.storage) { justStorageInstall(h, eager: justIDLEagerDefault) }   // BRG-12b: localStorage / sessionStorage
    if scope == .window { justAtomicsSetCanBlock(h, false) }   // BLT-15: a window agent's [[CanBlock]] is false
    if let sink { justHostState(h.pointee.realm).console.sink = sink }
}

/// Sets the console sink of realm `r`.
nonisolated func justSetConsoleSink(_ r: JustRealmPtr, _ sink: JustConsoleSink?) {
    if sink == nil, justHostStateIfAny(r) == nil { return }
    justHostState(r).console.sink = sink
}

// MARK: - Posting

nonisolated private func justConsoleState(_ h: JustHeapPtr) -> JustConsoleState {
    justHostState(h.pointee.realm).console
}

nonisolated private func justConsolePost(_ h: JustHeapPtr, _ level: JustConsoleLevel, _ type: JustConsoleType, _ text: String,
                                         stack: Bool = false) {
    let st = justConsoleState(h)
    guard let sink = st.sink else { return }
    var m = JustConsoleMessage(level: level, type: type, text: text, groupDepth: st.depth, url: "", line: 0, column: 0, stack: nil)
    if let cap = justStackCaptureForHost(h) {
        m.url = cap.url; m.line = cap.line; m.column = cap.column
        if stack {
            // The native's own line (console.trace@[native code]) is not part of a trace.
            var lines = cap.stack.split(separator: "\n", omittingEmptySubsequences: false)
            if let f = lines.first, f.hasSuffix("@[native code]") { lines.removeFirst() }
            m.stack = lines.joined(separator: "\n")
        }
    } else if stack { m.stack = "" }
    sink(m)
}

@inline(__always) nonisolated private func justConsoleText(_ h: JustHeapPtr, _ l: JustValueList) -> String {
    JustConsoleFormat.message(h, UnsafeBufferPointer(start: l.ptr, count: Int(l.count)))
}
@inline(__always) nonisolated private func justConsoleLabel(_ h: JustHeapPtr, _ v: JustValue) -> String {
    justToSwiftString(h, v) ?? "default"
}
nonisolated private func justConsoleLog(_ h: JustHeapPtr, _ level: JustConsoleLevel, _ type: JustConsoleType, _ l: JustValueList) {
    guard justConsoleState(h).sink != nil else { return }
    justConsolePost(h, level, type, justConsoleText(h, l))
}
nonisolated private func justConsoleMs(_ start: UInt64) -> String {
    let ms = Double(DispatchTime.now().uptimeNanoseconds &- start) / 1e6
    return String(format: "%.3fms", ms)
}

// MARK: - Generated impl contract (Bindings/Web.generated.swift): JustValueList args are borrowed lists

nonisolated func justImpl_console_static_log(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .log, .log, d) }
nonisolated func justImpl_console_static_info(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .info, .log, d) }
nonisolated func justImpl_console_static_warn(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .warning, .log, d) }
nonisolated func justImpl_console_static_error(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .error, .log, d) }
nonisolated func justImpl_console_static_debug(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .debug, .log, d) }
nonisolated func justImpl_console_static_dir(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .log, .dir, d) }
nonisolated func justImpl_console_static_dirxml(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .log, .dirxml, d) }
nonisolated func justImpl_console_static_table(_ h: JustHeapPtr, _ d: JustValueList) { justConsoleLog(h, .log, .table, d) }
nonisolated func justImpl_console_static_clear(_ h: JustHeapPtr) {
    justConsolePost(h, .log, .clear, "Console was cleared")
}
nonisolated func justImpl_console_static_trace(_ h: JustHeapPtr, _ d: JustValueList) {
    guard justConsoleState(h).sink != nil else { return }
    let t = justConsoleText(h, d)
    justConsolePost(h, .log, .trace, t.isEmpty ? "console.trace()" : t, stack: true)
}
nonisolated func justImpl_console_static_assert(_ h: JustHeapPtr, _ condition: Bool, _ d: JustValueList) {
    if condition || justConsoleState(h).sink == nil { return }
    let t = justConsoleText(h, d)
    justConsolePost(h, .error, .assert, t.isEmpty ? "Assertion failed" : "Assertion failed: " + t)
}
nonisolated func justImpl_console_static_count(_ h: JustHeapPtr, _ label: JustValue) {
    let st = justConsoleState(h), l = justConsoleLabel(h, label)
    let n = (st.counts[l] ?? 0) + 1
    st.counts[l] = n
    justConsolePost(h, .debug, .log, "\(l): \(n)")
}
nonisolated func justImpl_console_static_countReset(_ h: JustHeapPtr, _ label: JustValue) {
    let st = justConsoleState(h), l = justConsoleLabel(h, label)
    if st.counts[l] != nil { st.counts[l] = 0 } else { justConsolePost(h, .warning, .log, "Counter \"\(l)\" does not exist") }
}
nonisolated func justImpl_console_static_time(_ h: JustHeapPtr, _ label: JustValue) {
    let st = justConsoleState(h), l = justConsoleLabel(h, label)
    if st.timers[l] != nil { justConsolePost(h, .warning, .log, "Timer \"\(l)\" already exists"); return }
    st.timers[l] = DispatchTime.now().uptimeNanoseconds
}
nonisolated func justImpl_console_static_timeLog(_ h: JustHeapPtr, _ label: JustValue, _ d: JustValueList) {
    let st = justConsoleState(h), l = justConsoleLabel(h, label)
    guard let t0 = st.timers[l] else { justConsolePost(h, .warning, .log, "Timer \"\(l)\" does not exist"); return }
    var text = "\(l): " + justConsoleMs(t0)
    if d.count > 0 { text += " " + justConsoleText(h, d) }
    justConsolePost(h, .debug, .timing, text)
}
nonisolated func justImpl_console_static_timeEnd(_ h: JustHeapPtr, _ label: JustValue) {
    let st = justConsoleState(h), l = justConsoleLabel(h, label)
    guard let t0 = st.timers.removeValue(forKey: l) else { justConsolePost(h, .warning, .log, "Timer \"\(l)\" does not exist"); return }
    justConsolePost(h, .debug, .timing, "\(l): " + justConsoleMs(t0))
}
nonisolated func justImpl_console_static_group(_ h: JustHeapPtr, _ d: JustValueList) {
    let t = justConsoleText(h, d)
    justConsolePost(h, .log, .startGroup, t.isEmpty ? "console.group" : t)
    justConsoleState(h).depth += 1
}
nonisolated func justImpl_console_static_groupCollapsed(_ h: JustHeapPtr, _ d: JustValueList) {
    let t = justConsoleText(h, d)
    justConsolePost(h, .log, .startGroupCollapsed, t.isEmpty ? "console.groupCollapsed" : t)
    justConsoleState(h).depth += 1
}
nonisolated func justImpl_console_static_groupEnd(_ h: JustHeapPtr) {
    let st = justConsoleState(h)
    if st.depth > 0 { st.depth -= 1 }
    justConsolePost(h, .log, .endGroup, "")
}
// Inspector-only in WebKit (nothing posted without an inspector).
nonisolated func justImpl_console_static_profile(_ h: JustHeapPtr, _ title: JustValue) {}
nonisolated func justImpl_console_static_profileEnd(_ h: JustHeapPtr, _ title: JustValue) {}
nonisolated func justImpl_console_static_timeStamp(_ h: JustHeapPtr, _ d: JustValueList) {}
nonisolated func justImpl_console_static_takeHeapSnapshot(_ h: JustHeapPtr, _ d: JustValueList) {}
nonisolated func justImpl_console_static_record(_ h: JustHeapPtr, _ d: JustValueList) {}
nonisolated func justImpl_console_static_recordEnd(_ h: JustHeapPtr, _ d: JustValueList) {}
nonisolated func justImpl_console_static_screenshot(_ h: JustHeapPtr, _ d: JustValueList) {}
