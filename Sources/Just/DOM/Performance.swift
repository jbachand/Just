// DOM/Performance.swift — BRG-08: High Resolution Time (`performance.now`, `timeOrigin`, `toJSON`), Performance
// Timeline (getEntries*, PerformanceObserver) and User Timing (mark / measure / clearMarks / clearMeasures,
// PerformanceMark / PerformanceMeasure): the impl side of Tools/just-idl/Overlay/brg08.idl, plus the host GLOBAL
// ATTRIBUTES `performance` and `crypto` of a window / worker global.
//
// Texts and behaviour: JeffJS / the app's own sources (the app's NavigationTiming.swift User Timing + observer
// polyfill, JeffJS's performance object in StdLib); brand / conversion texts come from the shared generated binding
// runtime.
//   * Precision: every time the page reads is FLOORED to a whole millisecond (WebKit's coarsening without cross-origin
//     isolation, as the app's polyfill does with Math.floor(ORIGIN)): now() = floor(clock - origin), timeOrigin =
//     floor(wall-clock origin). Explicit times the page passes (mark startTime, measure start/end/duration) are kept.
//   * Clock: the BRG-02 loop clock (`JustRuntime.clock`, `justLoopNow`); the origin is taken when the web surface is
//     installed on the realm (`justInstallWebSurface`), and a host may move it (`JustContext.timeOrigin` /
//     `resetTimeOrigin()`, e.g. at a navigation or after installing a fake clock).
//   * getEntries* = the document navigation, then marks and measures, stable-sorted by startTime.
//   * mark: a PerformanceTiming attribute name on a Window -> SyntaxError "'<n>' is part of the PerformanceTiming
//     interface, and cannot be used as a mark name."; startTime < 0 -> TypeError "'startTime' cannot be negative";
//     detail = a structured copy (`justPerfCloneDetail`, see there) or null.
//   * measure: User Timing L3 §3.1.3 with the polyfill's texts ("If a non-empty PerformanceMeasureOptions object was
//     passed, ..." x3, "'start' / 'end' cannot be negative"); unknown mark -> SyntaxError "No mark named 'x' exists";
//     a timing attribute whose value is 0 (unload*/redirect*) -> InvalidAccessError "'<n>' is empty: ..."; the others
//     count as the time origin (Just has no Navigation Timing yet).
//   * PerformanceObserver: observe() texts "no type or entryTypes were provided", "either 'entryTypes' or 'type' must
//     be provided" (TypeError); switching between the entryTypes and type forms -> InvalidModificationError (spec;
//     DOMException default text); unknown types are ignored; entryTypes replaces the filter, type adds to it; buffered
//     (type form) copies the existing entries of the type at once. New entries go to every registered observer
//     interested in their type and ONE observer task is queued per Performance (a host task on the BRG-02 loop,
//     `justPerfObserverTaskKind`): it runs each observer with a non-empty buffer as callback(list, observer) with
//     this = observer; an exception is reported and the next observer runs. `new PerformanceMark()` queues nothing.
//   * supportedEntryTypes: a new frozen array per get. The navigation entry reads the host's document timeline; without
//     one a document realm gets a fallback entry (document URL, zero or legacy-reader milestones).
//
// Not here (gaps, see brg08.idl): EventTarget parent / onresourcetimingbufferfull, eventCounts, interactionCount,
// subresource / paint / event entries. clearResourceTimings / setResourceTimingBufferSize are kept
// for the shape and only record the size.
//
// Ownership: the Performance wrapper owns a `JustPerfState` (entries, registered observers: traced); entries own a
// `JustPerfEntry` (name, detail); observers own a `JustPerfObserverState` (callback, buffer); entry lists own their
// entries. Swift class payloads are passed retained (`Unmanaged`) and released by the wrapper class's finalize.

import Foundation

// MARK: - Host global attributes (WindowOrWorkerGlobalScope `crypto`, `performance`)

/// The host global attributes, in WebKit's window key order (`..., crypto, performance, ...`). Each is an accessor
/// {E, C} on the global (getter "get <name>"; `performance` is [Replaceable]: setter "set performance" defines an own
/// data property); its value is one object per global (`JustIDLRealmCache.globalAttrValues`), made on first get.
nonisolated let justWebGlobalAttrs: [(name: StaticString, iface: StaticString, replaceable: Bool)] = [
    ("crypto", "Crypto", false),
    ("performance", "Performance", true),
    ("indexedDB", "IDBFactory", false),             // BRG-15 (WebKit order: after localStorage, see the IDL note)
]
nonisolated let justWebGlobalAttrPerformance = 1

/// The loop clock without making the loop state (a realm being created must not allocate it): the host clock when one
/// was installed, else mach_continuous_time.
nonisolated func justPerfClockNow(_ h: JustHeapPtr) -> Double {
    if let s = justLoopStateIfAny(h), let f = s.pointee.clockNow { return f(s.pointee.clockOpaque) }
    return justMonotonicMs()
}

/// Puts the host global attributes on the current realm's global (lazy accessor entries unless JUST_IDL_EAGER) and
/// sets the realm's time origin. Called by `justInstallWebSurface` after the IDL table is attached.
nonisolated func justWebGlobalAttrsInstall(_ h: JustHeapPtr, scope: JustGlobalScope, features: JustWebFeatures = .all) {
    let c = justIDLCacheOrDie(h)
    c.pointee.timeOriginMono = justPerfClockNow(h)
    c.pointee.timeOriginWall = Date().timeIntervalSince1970 * 1000
    c.pointee.workerScope = scope == .worker
    let g = h.pointee.realm.pointee.global
    for i in 0..<justWebGlobalAttrs.count {
        if !features.contains(justWebFamily(of: justWebGlobalAttrs[i].iface.description)) { continue }
        let a = justStaticAtom(h, justWebGlobalAttrs[i].name)
        if !justIDLEagerDefault && justShapeFind(g.pointee.shape, a) < 0 {
            justLazyGlobalReserve(h, g, a, UInt32(i) | JustIDLLazyWhat.hostAttr << 16, flags: JP.enumerable | JP.configurable)
        } else {
            let (gf, sf) = justWebGlobalAttrFunctions(h, i)
            _ = justDefineAccessor(h, g, a, getter: gf, setter: sf, flags: JP.enumerable | JP.configurable)
        }
    }
}

/// Getter (and setter when [Replaceable]) of attribute `i`, owned, made in the current realm.
nonisolated func justWebGlobalAttrFunctions(_ h: JustHeapPtr, _ i: Int) -> (JustValue, JustValue) {
    let name = justWebGlobalAttrs[i].name.description
    let g = justNewBuiltinFunction(h, justWebGlobalAttrGetter, name: justAtom(h, "get " + name), length: 0, magic: Int16(i))
    let s = justWebGlobalAttrs[i].replaceable
        ? justNewBuiltinFunction(h, justWebGlobalAttrSetter, name: justAtom(h, "set " + name), length: 1, magic: Int16(i))
        : JustValue.undefined
    return (g, s)
}
/// The accessor cell a lazy `hostAttr` entry materialises to (IDLTable.swift `justIDLLazyGlobalValue`).
nonisolated func justWebGlobalAttrCell(_ h: JustHeapPtr, _ i: Int) -> JustValue {
    let (g, s) = justWebGlobalAttrFunctions(h, i)
    return justNewAccessorCell(h, getter: g, setter: s)
}

/// Releases the per-global objects (from `justIDLDetach`).
nonisolated func justWebGlobalAttrsFree(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustIDLRealmCache>) {
    guard let p = c.pointee.globalAttrValues else { return }
    c.pointee.globalAttrValues = nil
    for i in 0..<justWebGlobalAttrs.count { justFree(h, p[i]) }
    p.deallocate()
}

/// The object behind attribute `i` of realm `r` (borrowed; made in `r` on first use). nil: `r` has no web surface.
nonisolated func justWebGlobalAttrObject(_ h: JustHeapPtr, _ r: JustRealmPtr, _ i: Int) -> UnsafeMutablePointer<JustObject>? {
    guard let raw = r.pointee.idl else { return nil }
    let c = raw.assumingMemoryBound(to: JustIDLRealmCache.self)
    if c.pointee.globalAttrValues == nil {
        let p = UnsafeMutablePointer<JustValue>.allocate(capacity: justWebGlobalAttrs.count)
        p.initialize(repeating: .undefined, count: justWebGlobalAttrs.count)
        c.pointee.globalAttrValues = p
    }
    let slot = c.pointee.globalAttrValues.unsafelyUnwrapped + i
    if slot.pointee.isObj { return slot.pointee.objPtr }
    let saved = h.pointee.realm
    if r != saved { justEnterRealm(h, r) }
    defer { if r != saved { justEnterRealm(h, saved) } }
    guard let id = justIDLInterfaceId(h, justWebGlobalAttrs[i].iface) else { return nil }
    let v: JustValue
    if i == justWebGlobalAttrPerformance {
        let cls = justIDLWrapperClass(h, id, finalize: justPerfStateFinalize, trace: justPerfStateTrace)
        v = justIDLNewWrapper(h, id, payload: Unmanaged.passRetained(JustPerfState()).toOpaque(), cls: cls)
    } else {
        v = justIDLNewWrapper(h, id, payload: nil)
    }
    guard v.isObj else { justFree(h, v); return nil }
    slot.pointee = v
    return v.objPtr
}

/// The realm a WindowOrWorkerGlobalScope `this` stands for (undefined / null = the function's realm), nil when the
/// brand check fails.
@inline(__always) nonisolated private func justWebGlobalThis(_ h: JustHeapPtr, _ this: UInt64, _ callee: UnsafeMutableRawPointer) -> JustRealmPtr? {
    let v = JustValue(bits: this)
    if v.isUndefinedOrNull { return justRealmOf(h, callee) }
    if v.isObj, let r = h.pointee.realms[Int(v.objPtr.pointee.realm)], r.pointee.global == v.objPtr { return r }
    return nil
}

nonisolated let justWebGlobalAttrGetter: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let i = Int(justMagic(callee))
    guard let r = justWebGlobalThis(h, this, callee) else {
        switch i {
        case justWebGlobalAttrPerformance: return justIDLThrowGetter(h, "Window", "performance")
        case 0: return justIDLThrowGetter(h, "Window", "crypto")
        default: return justIDLThrowGetter(h, "Window", "indexedDB")
        }
    }
    guard let o = justWebGlobalAttrObject(h, r, i) else { return JustValue.undefined.bits }
    return justDupped(.obj(o)).bits
}
/// [Replaceable] setter: CreateDataPropertyOrThrow(global, name, V).
nonisolated let justWebGlobalAttrSetter: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let i = Int(justMagic(callee))
    guard let r = justWebGlobalThis(h, this, callee) else { return justIDLThrowSetter(h, "Window", "performance") }
    let a = justStaticAtom(h, justWebGlobalAttrs[i].name)
    let rc = justDefineValue(h, r.pointee.global, a, justDupped(justArg(argv, argc, 0)), flags: JP.cwe | JP.throwFlag)
    return rc < 0 ? JustValue.exception.bits : JustValue.undefined.bits
}

// MARK: - Time

/// The current realm's cache for a wrapper `o` (its own realm's cache).
@inline(__always) nonisolated private func justPerfCache(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustIDLRealmCache>? {
    justIDLCacheOf(h, o) ?? justIDLCache(h)
}
/// performance.now() of the realm owning cache `c`: floor(clock - origin) (WebKit's 1 ms coarsening).
nonisolated func justPerfNow(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustIDLRealmCache>?) -> Double {
    guard let c, !c.pointee.timeOriginMono.isNaN else { return 0 }
    return (justPerfClockNow(h) - c.pointee.timeOriginMono).rounded(.down)
}

/// Sets realm `r`'s time origin to the clock's now (a navigation; or after installing a fake clock).
nonisolated func justPerfResetTimeOrigin(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    guard let raw = r.pointee.idl else { return }
    let c = raw.assumingMemoryBound(to: JustIDLRealmCache.self)
    c.pointee.timeOriginMono = justPerfClockNow(h)
    c.pointee.timeOriginWall = Date().timeIntervalSince1970 * 1000
}

nonisolated extension JustContext {
    /// HR-Time's time origin of this realm as Unix-epoch milliseconds (unrounded; `performance.timeOrigin` is its
    /// floor). Setting it moves the origin so that `timeOrigin + performance.now()` stays the wall-clock time. NaN when
    /// the realm has no web surface (`JustOptions.globalScope == .none`).
    public var timeOrigin: Double {
        get {
            live()
            guard let raw = realm.pointee.idl else { return .nan }
            return raw.assumingMemoryBound(to: JustIDLRealmCache.self).pointee.timeOriginWall
        }
        set {
            live()
            guard let raw = realm.pointee.idl else { return }
            let c = raw.assumingMemoryBound(to: JustIDLRealmCache.self)
            let monoNow = justPerfClockNow(h), wallNow = Date().timeIntervalSince1970 * 1000
            c.pointee.timeOriginWall = newValue
            c.pointee.timeOriginMono = monoNow - (wallNow - newValue)
        }
    }
    /// Moves this realm's time origin to now on `JustRuntime.clock` (performance.now() restarts at 0).
    public func resetTimeOrigin() {
        live()
        justPerfResetTimeOrigin(h, realm)
    }
}

// MARK: - Records

nonisolated enum JustPerfEntryKind: String {
    case mark, measure, navigation, paint
}

/// Payload shared by user-timing and navigation entry wrappers.
nonisolated final class JustPerfEntry {
    var name: JustValue          // owned string
    let kind: JustPerfEntryKind
    let startTime: Double
    let userTimingDuration: Double
    var detail: JustValue        // owned (null by default)
    let navigation: (() -> JustNavigationTimingSnapshot)?

    init(name: JustValue, kind: JustPerfEntryKind, startTime: Double, duration: Double, detail: JustValue,
         navigation: (() -> JustNavigationTimingSnapshot)? = nil) {
        self.name = name
        self.kind = kind
        self.startTime = startTime
        userTimingDuration = duration
        self.detail = detail
        self.navigation = navigation
    }

    var typeName: String { kind.rawValue }
    var duration: Double { navigation?().milliseconds(.loadEventEnd) ?? userTimingDuration }
}

/// Payload of the Performance wrapper (one per global).
nonisolated final class JustPerfState {
    var marks: [JustValue] = []          // owned entry wrappers, insertion order
    var measures: [JustValue] = []
    var navigation: JustValue = .undefined    // owned, one per document realm
    var paints: [JustValue] = []         // owned PerformancePaintTiming wrappers (DOM/PaintTiming.swift)
    var observers: [JustValue] = []      // owned registered PerformanceObserver wrappers
    var taskQueued = false
    var resourceBufferSize: UInt32 = 250
}

/// Payload of a PerformanceObserver wrapper.
nonisolated final class JustPerfObserverState {
    var callback: JustValue              // owned
    var buffer: [JustValue] = []         // owned entries waiting for the observer task
    var mode: UInt8 = 0                  // 0 not yet observing, 1 `type` observer, 2 `entryTypes` observer
    var types: [String] = []
    var registered = false
    var receivedNavigation = false
    init(callback: JustValue) { self.callback = callback }
}

/// Payload of a PerformanceObserverEntryList wrapper.
nonisolated final class JustPerfEntryList {
    var entries: [JustValue] = []        // owned, sorted
}

@inline(__always) nonisolated private func justPayloadObject<T: AnyObject>(_ o: UnsafeMutablePointer<JustObject>, _: T.Type) -> T? {
    guard let p = justHostPayload(o) else { return nil }
    return Unmanaged<T>.fromOpaque(p).takeUnretainedValue()
}
@inline(__always) nonisolated private func justTakePayload<T: AnyObject>(_ op: UnsafeMutableRawPointer, _: T.Type) -> T? {
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return nil }
    o.pointee.a = 0
    return Unmanaged<T>.fromOpaque(p).takeRetainedValue()
}
@inline(__always) nonisolated private func justVisitAll(_ vs: [JustValue], _ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
    for v in vs where v.isObj { visit(ctx, v.bits) }
}
nonisolated private func justFreeAll(_ h: JustHeapPtr, _ vs: inout [JustValue]) {
    let old = vs; vs = []
    for v in old { justFree(h, v) }
}

nonisolated let justPerfEntryFinalize: JustFinalizeFn = { hp, op in
    guard let e = justTakePayload(op, JustPerfEntry.self) else { return }
    let h = justHeap(hp)
    let n = e.name, d = e.detail
    e.name = .undefined; e.detail = .undefined
    justFree(h, n); justFree(h, d)
}
nonisolated let justPerfEntryTrace: JustTraceFn = { _, op, visit, ctx in
    guard let e = justPayloadObject(op.assumingMemoryBound(to: JustObject.self), JustPerfEntry.self) else { return }
    if e.detail.isObj { visit(ctx, e.detail.bits) }
}
nonisolated let justPerfStateFinalize: JustFinalizeFn = { hp, op in
    guard let s = justTakePayload(op, JustPerfState.self) else { return }
    let h = justHeap(hp)
    justFreeAll(h, &s.marks); justFreeAll(h, &s.measures); justFreeAll(h, &s.observers); justFreeAll(h, &s.paints)
    let nav = s.navigation
    s.navigation = .undefined
    justFree(h, nav)
}
nonisolated let justPerfStateTrace: JustTraceFn = { _, op, visit, ctx in
    guard let s = justPayloadObject(op.assumingMemoryBound(to: JustObject.self), JustPerfState.self) else { return }
    justVisitAll(s.marks, visit, ctx); justVisitAll(s.measures, visit, ctx); justVisitAll(s.observers, visit, ctx)
    justVisitAll(s.paints, visit, ctx)
    if s.navigation.isObj { visit(ctx, s.navigation.bits) }
}
nonisolated let justPerfObserverFinalize: JustFinalizeFn = { hp, op in
    guard let s = justTakePayload(op, JustPerfObserverState.self) else { return }
    let h = justHeap(hp)
    let cb = s.callback; s.callback = .undefined
    justFree(h, cb); justFreeAll(h, &s.buffer)
}
nonisolated let justPerfObserverTrace: JustTraceFn = { _, op, visit, ctx in
    guard let s = justPayloadObject(op.assumingMemoryBound(to: JustObject.self), JustPerfObserverState.self) else { return }
    if s.callback.isObj { visit(ctx, s.callback.bits) }
    justVisitAll(s.buffer, visit, ctx)
}
nonisolated let justPerfEntryListFinalize: JustFinalizeFn = { hp, op in
    guard let s = justTakePayload(op, JustPerfEntryList.self) else { return }
    justFreeAll(justHeap(hp), &s.entries)
}
nonisolated let justPerfEntryListTrace: JustTraceFn = { _, op, visit, ctx in
    guard let s = justPayloadObject(op.assumingMemoryBound(to: JustObject.self), JustPerfEntryList.self) else { return }
    justVisitAll(s.entries, visit, ctx)
}

@inline(__always) nonisolated func justPerfEntryOf(_ v: JustValue) -> JustPerfEntry {
    justPayloadObject(v.objPtr, JustPerfEntry.self).unsafelyUnwrapped
}
@inline(__always) nonisolated func justPerfStateOf(_ o: UnsafeMutablePointer<JustObject>) -> JustPerfState? {
    justPayloadObject(o, JustPerfState.self)
}

/// A new entry wrapper (owned) in the current realm. `name` / `detail` consumed.
nonisolated private func justNewPerfEntry(_ h: JustHeapPtr, measure: Bool, name: JustValue, start: Double, duration: Double,
                                          detail: JustValue, newTarget: JustValue = .undefined) -> JustValue {
    let entry = JustPerfEntry(name: name, kind: measure ? .measure : .mark, startTime: start, duration: duration, detail: detail)
    return justWrapPerfEntry(h, entry, interface: measure ? "PerformanceMeasure" : "PerformanceMark", newTarget: newTarget)
}

nonisolated func justWrapPerfEntry(_ h: JustHeapPtr, _ e: JustPerfEntry, interface: StaticString,
                                           newTarget: JustValue = .undefined) -> JustValue {
    guard let id = justIDLInterfaceId(h, interface) else {
        justFree(h, e.name); justFree(h, e.detail)
        return justThrow(h, .typeError, "Illegal constructor")
    }
    let cls = justIDLWrapperClass(h, id, finalize: justPerfEntryFinalize, trace: justPerfEntryTrace)
    let p = Unmanaged.passRetained(e).toOpaque()
    let v = justIDLNewWrapper(h, id, payload: p, cls: cls, newTarget: newTarget)
    if v.isException {
        _ = Unmanaged<JustPerfEntry>.fromOpaque(p).takeRetainedValue()
        justFree(h, e.name); justFree(h, e.detail)
    }
    return v
}

/// `JUST_NAV_ENTRY_FALLBACK_LEGACY=1`: no navigation entry unless the host configured a snapshot.
nonisolated let justPerfNavigationFallbackLegacy =
    ProcessInfo.processInfo.environment["JUST_NAV_ENTRY_FALLBACK_LEGACY"] == "1"

/// A document realm whose host supplied no snapshot still has its one PerformanceNavigationTiming entry (WebKit always
/// lists it): named by the document URL, type "navigate", milestones from the legacy epoch reader when there is one
/// (relative to its navigation start), else zero. Nil for worker scopes and realms without a document.
nonisolated private func justPerfFallbackNavigation(_ realm: JustRealmPtr) -> (() -> JustNavigationTimingSnapshot)? {
    if justPerfNavigationFallbackLegacy { return nil }
    guard let raw = realm.pointee.idl, !raw.assumingMemoryBound(to: JustIDLRealmCache.self).pointee.workerScope,
          let host = justHostStateIfAny(realm), let document = host.page?.document else { return nil }
    let url = document.justURL
    let legacy = host.navigationTiming
    return {
        var milestones: [JustNavigationTimingPhase: Double] = [:]
        if let legacy {
            for phase in JustNavigationTimingPhase.allCases {
                if let t = legacy.epochMilliseconds(phase) { milestones[phase] = max(0, t - legacy.navigationStart) }
            }
        }
        return JustNavigationTimingSnapshot(name: url, milestones: milestones)
    }
}

/// Borrowed stable navigation wrapper, or undefined when the host has supplied no document timeline.
nonisolated private func justPerfNavigationEntry(_ h: JustHeapPtr, _ perf: UnsafeMutablePointer<JustObject>,
                                                 _ state: JustPerfState) -> JustValue {
    if !state.navigation.isUndefined { return state.navigation }
    guard let realm = h.pointee.realms[Int(perf.pointee.realm)],
          let snapshot = justHostStateIfAny(realm)?.navigationTiming?.snapshot ?? justPerfFallbackNavigation(realm)
    else { return .undefined }
    let saved = h.pointee.realm
    if saved != realm { justEnterRealm(h, realm) }
    defer { if saved != realm { justEnterRealm(h, saved) } }
    let name = justNewString(h, snapshot().name)
    if name.isException { return name }
    let entry = JustPerfEntry(name: name, kind: .navigation, startTime: 0, duration: 0, detail: .null, navigation: snapshot)
    let value = justWrapPerfEntry(h, entry, interface: "PerformanceNavigationTiming")
    if !value.isException { state.navigation = value }
    return value
}

/// An Array (owned) of `vs` (borrowed), current realm.
nonisolated private func justPerfArray(_ h: JustHeapPtr, _ vs: [JustValue]) -> JustValue {
    vs.withUnsafeBufferPointer { b in justNewArrayFrom(h, b.baseAddress ?? UnsafePointer(bitPattern: 8)!, b.count, consume: false) }
}

/// Entries (borrowed) filtered by name / type, stable-sorted by startTime.
nonisolated private func justPerfFilter(_ h: JustHeapPtr, _ all: [JustValue], name: String?, type: String?) -> [JustValue] {
    var out: [(Double, Int, JustValue)] = []
    for (k, v) in all.enumerated() {
        let e = justPerfEntryOf(v)
        if let t = type, t != e.typeName { continue }
        if let n = name, justToSwiftString(h, e.name) != n { continue }
        out.append((e.startTime, k, v))
    }
    out.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    return out.map { $0.2 }
}

// MARK: - Timing attribute names (PerformanceTiming) and supported entry types

/// PerformanceTiming attribute names; the first four have the value 0 in a page without an unload / redirect.
nonisolated let justPerfTimingZero: Set<String> = ["unloadEventStart", "unloadEventEnd", "redirectStart", "redirectEnd"]
nonisolated let justPerfTimingNames: Set<String> = justPerfTimingZero.union([
    "navigationStart", "fetchStart", "domainLookupStart", "domainLookupEnd", "connectStart", "connectEnd",
    "secureConnectionStart", "requestStart", "responseStart", "responseEnd", "domLoading", "domInteractive",
    "domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete", "loadEventStart", "loadEventEnd",
])
/// PerformanceObserver.supportedEntryTypes (the app polyfill's SUPPORTED list, NavigationTiming.swift).
nonisolated let justPerfSupportedEntryTypes = ["event", "first-input", "largest-contentful-paint", "mark", "measure",
                                               "navigation", "paint", "resource"]

/// Is the current realm's global a Window (the PerformanceTiming name rule applies to Window globals only)?
nonisolated private func justPerfIsWindow(_ h: JustHeapPtr) -> Bool {
    !(justIDLCache(h)?.pointee.workerScope ?? false)
}

// MARK: - Structured copy of `detail`

/// User Timing's detail = StructuredDeserialize(StructuredSerialize(detail)) (BRG-16, Builtins/StructuredClone.swift).
/// Owned or .exception.
nonisolated func justPerfCloneDetail(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    justStructuredCloneValue(h, v)
}

// MARK: - Queueing entries + the observer task

/// Host task kind of the PerformanceObserver task (payload = the Performance wrapper, +1).
nonisolated let justPerfObserverTaskKind: UInt16 = 8

/// "Queue a PerformanceEntry": every registered observer interested in the type buffers it; one observer task per
/// Performance is queued. `entry` borrowed.
nonisolated func justPerfQueueEntry(_ h: JustHeapPtr, _ perf: UnsafeMutablePointer<JustObject>, _ st: JustPerfState, _ entry: JustValue) {
    let type = justPerfEntryOf(entry).typeName
    var any = false
    for ov in st.observers {
        guard let os = justPayloadObject(ov.objPtr, JustPerfObserverState.self), os.types.contains(type) else { continue }
        if justPerfBufferEntry(os, entry) { any = true }
    }
    if any { justPerfQueueObserverTask(h, perf, st) }
}
nonisolated private func justPerfBufferEntry(_ observer: JustPerfObserverState, _ entry: JustValue) -> Bool {
    if justPerfEntryOf(entry).kind == .navigation {
        if observer.receivedNavigation { return false }
        observer.receivedNavigation = true
    }
    observer.buffer.append(justDupped(entry))
    return true
}

nonisolated func justPerfFinishNavigation(_ h: JustHeapPtr, _ realm: JustRealmPtr) {
    guard let host = justHostStateIfAny(realm), let timing = host.navigationTiming, !timing.didFinish,
          timing.snapshot?().milliseconds(.loadEventEnd) != nil else { return }
    host.navigationTiming?.didFinish = true
    // Only existing observers need a delivery task. Keep the global and its entry lazy.
    guard let globals = justIDLCache(h)?.pointee.globalAttrValues,
          globals[justWebGlobalAttrPerformance].isObj else { return }
    let perf = globals[justWebGlobalAttrPerformance].objPtr
    guard let state = justPerfStateOf(perf), !state.observers.isEmpty else { return }
    let entry = justPerfNavigationEntry(h, perf, state)
    if entry.isException { justLoopReport(h); return }
    if entry.isObj { justPerfQueueEntry(h, perf, state, entry) }
}

nonisolated private func justPerfQueueObserverTask(_ h: JustHeapPtr, _ perf: UnsafeMutablePointer<JustObject>, _ st: JustPerfState) {
    if st.taskQueued { return }
    st.taskQueued = true
    justSetTaskHandler(h, kind: justPerfObserverTaskKind, justPerfObserverTask)
    justDup(.obj(perf))
    justPostTask(h, kind: justPerfObserverTaskKind, payload: UnsafeMutableRawPointer(perf))
}

nonisolated let justPerfObserverTask: JustTaskHandler = { hp, _, payload, run in
    let h = justHeap(hp)
    guard let payload else { return }
    let perf = payload.assumingMemoryBound(to: JustObject.self)
    defer { justFree(h, .obj(perf)) }
    guard let st = justPerfStateOf(perf) else { return }
    st.taskQueued = false
    if !run { return }
    guard let r = h.pointee.realms[Int(perf.pointee.realm)], r.pointee.idl != nil else { return }
    let saved = h.pointee.realm
    if r != saved { justEnterRealm(h, r) }
    defer { if h.pointee.realm != saved, h.pointee.realms[Int(saved.pointee.index)] == saved { justEnterRealm(h, saved) } }
    let observers = st.observers.map { justDupped($0) }
    defer { for o in observers { justFree(h, o) } }
    for ov in observers {
        if justLoopTerminated(h) { return }
        guard let os = justPayloadObject(ov.objPtr, JustPerfObserverState.self), !os.buffer.isEmpty else { continue }
        let entries = os.buffer; os.buffer = []
        let list = justNewPerfEntryList(h, justPerfFilter(h, entries, name: nil, type: nil))
        for e in entries { justFree(h, e) }
        if list.isException { justLoopReport(h); continue }
        let cb = justDupped(os.callback)
        var args = [list, ov]
        let res = args.withUnsafeMutableBufferPointer { b in justIDLInvokeCallback(h, cb, this: ov, UnsafeBufferPointer(b)) }
        justFree(h, cb); justFree(h, list)
        if res.isException { justLoopReport(h) } else { justFree(h, res) }
    }
}

/// A PerformanceObserverEntryList (owned) holding `entries` (borrowed, dup'd).
nonisolated private func justNewPerfEntryList(_ h: JustHeapPtr, _ entries: [JustValue]) -> JustValue {
    guard let id = justIDLInterfaceId(h, "PerformanceObserverEntryList") else { return justThrow(h, .typeError, "Illegal constructor") }
    let cls = justIDLWrapperClass(h, id, finalize: justPerfEntryListFinalize, trace: justPerfEntryListTrace)
    let s = JustPerfEntryList()
    s.entries = entries.map { justDupped($0) }
    let p = Unmanaged.passRetained(s).toOpaque()
    let v = justIDLNewWrapper(h, id, payload: p, cls: cls)
    if v.isException { _ = Unmanaged<JustPerfEntryList>.fromOpaque(p).takeRetainedValue(); justFreeAll(h, &s.entries) }
    return v
}

// MARK: - Generated impl contract: Performance

nonisolated func justImpl_Performance_get_timeOrigin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    guard let c = justPerfCache(h, o), !c.pointee.timeOriginWall.isNaN else { return 0 }
    return c.pointee.timeOriginWall.rounded(.down)
}
nonisolated func justImpl_Performance_now(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justPerfNow(h, justPerfCache(h, o))
}
nonisolated func justImpl_Performance_toJSON(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    _ = justDefineValue(h, r.objPtr, justStaticAtom(h, "timeOrigin"), justNumber(justImpl_Performance_get_timeOrigin(h, o)), flags: JP.cwe)
    return r
}
/// Returns the matching entries. Nil signals a pending engine exception.
nonisolated private func justPerfEntries(_ h: JustHeapPtr, _ perf: UnsafeMutablePointer<JustObject>, _ state: JustPerfState,
                                        type: String?) -> [JustValue]? {
    switch type {
    case "mark": return state.marks
    case "measure": return state.measures
    case "paint":
        guard justPerfMaterializePaints(h, perf, state) else { return nil }   // DOM/PaintTiming.swift
        return state.paints
    case "navigation", nil:
        let nav = justPerfNavigationEntry(h, perf, state)
        if nav.isException { return nil }
        let navigation = nav.isObj ? [nav] : []
        if type == nil, !justPerfMaterializePaints(h, perf, state) { return nil }
        return type == nil ? navigation + state.paints + state.marks + state.measures : navigation
    default: return []
    }
}

nonisolated func justImpl_Performance_getEntries(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let st = justPerfStateOf(o) else { return justNewArray(h, capacity: 0) }
    guard let entries = justPerfEntries(h, o, st, type: nil) else { return .exception }
    return justPerfArray(h, justPerfFilter(h, entries, name: nil, type: nil))
}
nonisolated func justImpl_Performance_getEntriesByType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue) -> JustValue {
    guard let st = justPerfStateOf(o) else { return justNewArray(h, capacity: 0) }
    guard let entries = justPerfEntries(h, o, st, type: justToSwiftString(h, type) ?? "") else { return .exception }
    return justPerfArray(h, justPerfFilter(h, entries, name: nil, type: nil))
}
nonisolated func justImpl_Performance_getEntriesByName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue,
                                                       _ type: JustValue) -> JustValue {
    guard let st = justPerfStateOf(o) else { return justNewArray(h, capacity: 0) }
    let t = type.isUndefined ? nil : justToSwiftString(h, type)
    guard let entries = justPerfEntries(h, o, st, type: t) else { return .exception }
    return justPerfArray(h, justPerfFilter(h, entries, name: justToSwiftString(h, name) ?? "", type: nil))
}
nonisolated func justImpl_Performance_clearResourceTimings(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_Performance_setResourceTimingBufferSize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: UInt32) {
    justPerfStateOf(o)?.resourceBufferSize = n
}

/// The mark steps shared by performance.mark and new PerformanceMark (User Timing §3.1.1). Owned or .exception.
nonisolated private func justPerfNewMark(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustIDLRealmCache>?, _ name: JustValue,
                                         _ opts: JustIDLDict_PerformanceMarkOptions, newTarget: JustValue = .undefined) -> JustValue {
    if justPerfIsWindow(h), let n = justToSwiftString(h, name), justPerfTimingNames.contains(n) {
        return justThrowDOMException(h, "SyntaxError", "'\(n)' is part of the PerformanceTiming interface, and cannot be used as a mark name.")
    }
    var start: Double
    if let s = opts.startTime {
        if s < 0 { return justThrow(h, .typeError, "'startTime' cannot be negative") }
        start = s
    } else {
        start = justPerfNow(h, c)
    }
    var detail = JustValue.null
    if !opts.detail.isUndefined && !opts.detail.isNull {
        detail = justPerfCloneDetail(h, opts.detail)
        if detail.isException { return detail }
    }
    return justNewPerfEntry(h, measure: false, name: justDupped(name), start: start, duration: 0, detail: detail, newTarget: newTarget)
}

nonisolated func justImpl_Performance_mark(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue,
                                           _ opts: JustIDLDict_PerformanceMarkOptions) -> JustValue {
    let m = justPerfNewMark(h, justPerfCache(h, o), name, opts)
    if m.isException { return m }
    if let st = justPerfStateOf(o) {
        st.marks.append(justDupped(m))
        justPerfQueueEntry(h, o, st, m)
    }
    return m
}

nonisolated private func justPerfRemove(_ h: JustHeapPtr, _ list: inout [JustValue], _ name: JustValue) {
    if name.isUndefined { justFreeAll(h, &list); return }
    let n = justToSwiftString(h, name) ?? ""
    var keep: [JustValue] = []
    for v in list {
        if justToSwiftString(h, justPerfEntryOf(v).name) == n { justFree(h, v) } else { keep.append(v) }
    }
    list = keep
}
nonisolated func justImpl_Performance_clearMarks(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) {
    if let st = justPerfStateOf(o) { justPerfRemove(h, &st.marks, name) }
}
nonisolated func justImpl_Performance_clearMeasures(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) {
    if let st = justPerfStateOf(o) { justPerfRemove(h, &st.measures, name) }
}

/// "Convert a mark to a timestamp" (User Timing §3.1.3): a string names a timing attribute or the latest mark; a
/// number must not be negative. nil = exception pending.
nonisolated private func justPerfMarkTime(_ h: JustHeapPtr, _ st: JustPerfState, _ u: JustIDLUnion, _ what: String) -> Double? {
    if u.tag == 1 {
        let t = u.value.number
        if t < 0 { _ = justThrow(h, .typeError, "'\(what)' cannot be negative"); return nil }
        return t
    }
    let n = justToSwiftString(h, u.value) ?? ""
    if justPerfIsWindow(h) && justPerfTimingNames.contains(n) {
        if justPerfTimingZero.contains(n) {
            _ = justThrowDOMException(h, "InvalidAccessError", "'\(n)' is empty: either the event hasn't happened yet, or it would provide cross-origin timing information.")
            return nil
        }
        return 0
    }
    for v in st.marks.reversed() {
        let e = justPerfEntryOf(v)
        if justToSwiftString(h, e.name) == n { return e.startTime }
    }
    _ = justThrowDOMException(h, "SyntaxError", "No mark named '\(n)' exists")
    return nil
}

nonisolated func justImpl_Performance_measure(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue,
                                              _ startOrOptions: JustIDLUnion, _ endMark: JustValue) -> JustValue {
    guard let st = justPerfStateOf(o) else { return justThrow(h, .typeError, "Illegal invocation") }
    let c = justPerfCache(h, o)
    // The union: tag 0 = a mark name (DOMString), tag 1 = PerformanceMeasureOptions (undefined / null / an object).
    var opts = JustIDLDict_PerformanceMeasureOptions()
    defer { justIDLFree_PerformanceMeasureOptions(h, &opts) }
    var isOptions = false
    if startOrOptions.tag == 1 {
        if !justIDLConvert_PerformanceMeasureOptions(h, startOrOptions.value, &opts) { return .exception }
        isOptions = !opts.detail.isUndefined || opts.start.tag >= 0 || opts.duration != nil || opts.end.tag >= 0
    }
    let hasStart = opts.start.tag >= 0, hasEnd = opts.end.tag >= 0
    if isOptions {
        if !endMark.isUndefined {
            return justThrow(h, .typeError, "If a non-empty PerformanceMeasureOptions object was passed, |endMark| must not be passed.")
        }
        if !hasStart && !hasEnd {
            return justThrow(h, .typeError, "If a non-empty PerformanceMeasureOptions object was passed, at least one of its 'start' or 'end' members must be present.")
        }
        if hasStart && hasEnd && opts.duration != nil {
            return justThrow(h, .typeError, "If a non-empty PerformanceMeasureOptions object was passed, it must not have all of its 'start', 'duration', and 'end' members present.")
        }
    }
    // End time.
    var end: Double
    if !endMark.isUndefined {
        var u = JustIDLUnion(); u.tag = 0; u.value = endMark
        guard let t = justPerfMarkTime(h, st, u, "end") else { return .exception }
        end = t
    } else if isOptions && hasEnd {
        guard let t = justPerfMarkTime(h, st, opts.end, "end") else { return .exception }
        end = t
    } else if isOptions && hasStart && opts.duration != nil {
        guard let s = justPerfMarkTime(h, st, opts.start, "start") else { return .exception }
        end = s + opts.duration!
    } else {
        end = justPerfNow(h, c)
    }
    // Start time.
    var start: Double
    if isOptions && hasStart {
        guard let t = justPerfMarkTime(h, st, opts.start, "start") else { return .exception }
        start = t
    } else if isOptions && opts.duration != nil && hasEnd {
        start = end - opts.duration!
    } else if startOrOptions.tag == 0 {
        guard let t = justPerfMarkTime(h, st, startOrOptions, "start") else { return .exception }
        start = t
    } else {
        start = 0
    }
    var detail = JustValue.null
    if isOptions && !opts.detail.isUndefined && !opts.detail.isNull {
        detail = justPerfCloneDetail(h, opts.detail)
        if detail.isException { return detail }
    }
    let m = justNewPerfEntry(h, measure: true, name: justDupped(name), start: start, duration: end - start, detail: detail)
    if m.isException { return m }
    st.measures.append(justDupped(m))
    justPerfQueueEntry(h, o, st, m)
    return m
}

// MARK: - PerformanceEntry / PerformanceMark / PerformanceMeasure

nonisolated func justImpl_PerformanceEntry_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justPerfEntryOf(.obj(o)).name)
}
nonisolated func justImpl_PerformanceEntry_get_entryType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justPerfEntryOf(.obj(o)).typeName)
}
nonisolated func justImpl_PerformanceEntry_get_startTime(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justPerfEntryOf(.obj(o)).startTime
}
nonisolated func justImpl_PerformanceEntry_get_duration(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justPerfEntryOf(.obj(o)).duration
}
/// [Default] toJSON: name, entryType, startTime, duration (WebKit leaves `detail` out).
nonisolated func justImpl_PerformanceEntry_toJSON(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let entry = justPerfEntryOf(.obj(o))
    return justPerfEntryJSON(h, entry, duration: entry.duration)
}

nonisolated func justPerfEntryJSON(_ h: JustHeapPtr, _ entry: JustPerfEntry, duration: Double) -> JustValue {
    let result = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    if result.isException { return result }
    _ = justDefineValue(h, result.objPtr, justStaticAtom(h, "name"), justDupped(entry.name), flags: JP.cwe)
    _ = justDefineValue(h, result.objPtr, justStaticAtom(h, "entryType"), justNewString(h, entry.typeName), flags: JP.cwe)
    _ = justDefineValue(h, result.objPtr, justStaticAtom(h, "startTime"), justNumber(entry.startTime), flags: JP.cwe)
    _ = justDefineValue(h, result.objPtr, justStaticAtom(h, "duration"), justNumber(duration), flags: JP.cwe)
    return result
}
nonisolated func justImpl_PerformanceMark_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ name: JustValue,
                                                      _ opts: JustIDLDict_PerformanceMarkOptions) -> JustValue {
    justPerfNewMark(h, justIDLCache(h), name, opts, newTarget: newTarget)
}
nonisolated func justImpl_PerformanceMark_get_detail(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justPerfEntryOf(.obj(o)).detail)
}
nonisolated func justImpl_PerformanceMeasure_get_detail(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justPerfEntryOf(.obj(o)).detail)
}

// MARK: - PerformanceObserver / PerformanceObserverEntryList

nonisolated func justImpl_PerformanceObserver_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ callback: JustValue) -> JustValue {
    guard let id = justIDLInterfaceId(h, "PerformanceObserver") else { return justThrow(h, .typeError, "Illegal constructor") }
    let cls = justIDLWrapperClass(h, id, finalize: justPerfObserverFinalize, trace: justPerfObserverTrace)
    let s = JustPerfObserverState(callback: justDupped(callback))
    let p = Unmanaged.passRetained(s).toOpaque()
    let v = justIDLNewWrapper(h, id, payload: p, cls: cls, newTarget: newTarget)
    if v.isException { _ = Unmanaged<JustPerfObserverState>.fromOpaque(p).takeRetainedValue(); justFree(h, s.callback) }
    return v
}

/// The Performance object of the observer's relevant global (borrowed).
nonisolated private func justPerfOfObserver(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustObject>? {
    guard let r = h.pointee.realms[Int(o.pointee.realm)] else { return nil }
    return justWebGlobalAttrObject(h, r, justWebGlobalAttrPerformance)
}

nonisolated func justImpl_PerformanceObserver_observe(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                      _ init_: JustIDLDict_PerformanceObserverInit) {
    guard let s = justPayloadObject(o, JustPerfObserverState.self) else { return }
    let hasType = !init_.type.isUndefined, hasList = init_.entryTypes != nil
    if !hasType && !hasList { _ = justThrow(h, .typeError, "no type or entryTypes were provided"); return }
    let wantMode: UInt8 = hasType ? 1 : 2
    if s.mode == 0 { s.mode = wantMode }
    else if s.mode != wantMode {
        _ = justThrowDOMException(h, "InvalidModificationError"); return
    }
    if (s.mode == 1 && hasList) || (s.mode == 2 && hasType) {
        _ = justThrow(h, .typeError, "either 'entryTypes' or 'type' must be provided"); return
    }
    guard let perf = justPerfOfObserver(h, o), let st = justPerfStateOf(perf) else { return }
    let supported = Set(justPerfSupportedEntryTypes.filter { $0 != "navigation" || justPerfIsWindow(h) })
    if s.mode == 2 {
        var types: [String] = []
        if let l = init_.entryTypes {
            for k in 0..<l.count { if let t = justToSwiftString(h, l.ptr![k]), supported.contains(t), !types.contains(t) { types.append(t) } }
        }
        if types.isEmpty { return }
        s.types = types
    } else {
        let t = justToSwiftString(h, init_.type) ?? ""
        if !supported.contains(t) { return }
        if !s.types.contains(t) { s.types.append(t) }
        if init_.buffered == true {
            guard let entries = justPerfEntries(h, perf, st, type: t) else { return }
            let existing = justPerfFilter(h, entries, name: nil, type: nil)
            var any = false
            for entry in existing where justPerfBufferEntry(s, entry) { any = true }
            if any { justPerfQueueObserverTask(h, perf, st) }
        }
    }
    if !s.registered {
        s.registered = true
        st.observers.append(justDupped(.obj(o)))
    }
}

nonisolated func justImpl_PerformanceObserver_disconnect(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    guard let s = justPayloadObject(o, JustPerfObserverState.self) else { return }
    justFreeAll(h, &s.buffer)
    s.types = []
    s.mode = 0
    s.receivedNavigation = false
    guard s.registered else { return }
    s.registered = false
    if let perf = justPerfOfObserver(h, o), let st = justPerfStateOf(perf),
       let k = st.observers.firstIndex(where: { $0.isObj && $0.objPtr == o }) {
        let v = st.observers.remove(at: k)
        justFree(h, v)
    }
}

nonisolated func justImpl_PerformanceObserver_takeRecords(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let s = justPayloadObject(o, JustPerfObserverState.self) else { return justNewArray(h, capacity: 0) }
    var b = s.buffer; s.buffer = []
    let r = justPerfArray(h, b)
    justFreeAll(h, &b)
    return r
}

/// A new frozen array per get (WebKit: `supportedEntryTypes === supportedEntryTypes` is false).
nonisolated func justImpl_PerformanceObserver_static_get_supportedEntryTypes(_ h: JustHeapPtr) -> JustValue {
    let window = justPerfIsWindow(h)
    var vs = justPerfSupportedEntryTypes.filter { $0 != "navigation" || window }.map { justNewString(h, $0) }
    let a = justPerfArray(h, vs)
    justFreeAll(h, &vs)
    _ = justSetIntegrity(h, a.objPtr, .frozen)
    return a
}

nonisolated func justImpl_PerformanceObserverEntryList_getEntries(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justPerfArray(h, justPayloadObject(o, JustPerfEntryList.self)?.entries ?? [])
}
nonisolated func justImpl_PerformanceObserverEntryList_getEntriesByType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                         _ type: JustValue) -> JustValue {
    let all = justPayloadObject(o, JustPerfEntryList.self)?.entries ?? []
    return justPerfArray(h, justPerfFilter(h, all, name: nil, type: justToSwiftString(h, type) ?? ""))
}
nonisolated func justImpl_PerformanceObserverEntryList_getEntriesByName(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                                                         _ name: JustValue, _ type: JustValue) -> JustValue {
    let all = justPayloadObject(o, JustPerfEntryList.self)?.entries ?? []
    let t = type.isUndefined ? nil : justToSwiftString(h, type)
    return justPerfArray(h, justPerfFilter(h, all, name: justToSwiftString(h, name) ?? "", type: t))
}
