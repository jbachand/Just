// DOM/PaintTiming.swift — Paint Timing (W3C Paint Timing, WebKit's PerformancePaintTiming): the host reports when the
// document first painted contentful pixels; the realm's Performance then lists a `PerformancePaintTiming` entry
// (entryType "paint", duration 0) in getEntries / getEntriesByType('paint') / getEntriesByName and delivers it to
// `PerformanceObserver`s observing "paint" (buffered observers get it at once). WebKit reports only
// "first-contentful-paint" (no "first-paint"); the host decides which names it records. Each name is recorded once
// per realm. Times: the host passes Unix-epoch milliseconds of the frame; startTime = floor(t - timeOrigin), at least 0.
// Entries are made lazily (the Performance object may not exist yet when the paint happens).
// `JUST_PAINT_TIMING_LEGACY=1`: recordPaintTiming does nothing (getEntriesByType('paint') stays empty, as before).

import Foundation

nonisolated let justPaintTimingLegacy = ProcessInfo.processInfo.environment["JUST_PAINT_TIMING_LEGACY"] == "1"

nonisolated extension JustContext {
    /// Records that the document painted (`name` "first-contentful-paint" for WebKit's entry) at `epochMilliseconds`
    /// (Unix-epoch ms of the presented frame). A name already recorded is ignored. Runtime thread.
    public func recordPaintTiming(name: String = "first-contentful-paint", epochMilliseconds: Double) {
        if justPaintTimingLegacy || !epochMilliseconds.isFinite { return }
        withRealm {
            guard let raw = realm.pointee.idl, !raw.assumingMemoryBound(to: JustIDLRealmCache.self).pointee.workerScope else { return }
            let state = justHostState(realm)
            guard !state.paintTimings.contains(where: { $0.name == name }) else { return }
            state.paintTimings.append((name, epochMilliseconds))
            // Observers that exist now get the entry in their next task; otherwise it stays lazy.
            guard let globals = justIDLCache(h)?.pointee.globalAttrValues,
                  globals[justWebGlobalAttrPerformance].isObj else { return }
            let perf = globals[justWebGlobalAttrPerformance].objPtr
            guard let ps = justPerfStateOf(perf) else { return }
            let before = ps.paints.count
            guard justPerfMaterializePaints(h, perf, ps) else { justLoopReport(h); return }
            for e in ps.paints[before...] { justPerfQueueEntry(h, perf, ps, e) }
        }
    }

    /// The paints recorded so far (name, epoch ms), for hosts and tests.
    public var recordedPaintTimings: [(name: String, epochMilliseconds: Double)] {
        justHostStateIfAny(realm)?.paintTimings ?? []
    }
}

/// Makes the entry wrappers for recorded paints `state` does not hold yet. False = exception pending.
nonisolated func justPerfMaterializePaints(_ h: JustHeapPtr, _ perf: UnsafeMutablePointer<JustObject>, _ state: JustPerfState) -> Bool {
    guard let realm = h.pointee.realms[Int(perf.pointee.realm)], let host = justHostStateIfAny(realm),
          host.paintTimings.count > state.paints.count else { return true }
    let saved = h.pointee.realm
    if saved != realm { justEnterRealm(h, realm) }
    defer { if saved != realm { justEnterRealm(h, saved) } }
    var origin = Double.nan
    if let raw = realm.pointee.idl { origin = raw.assumingMemoryBound(to: JustIDLRealmCache.self).pointee.timeOriginWall }
    for p in host.paintTimings[state.paints.count...] {
        let start = origin.isNaN ? 0 : max(0, (p.epochMilliseconds - origin).rounded(.down))
        let name = justNewString(h, p.name)
        if name.isException { return false }
        let entry = JustPerfEntry(name: name, kind: .paint, startTime: start, duration: 0, detail: .null)
        let v = justWrapPerfEntry(h, entry, interface: "PerformancePaintTiming")
        if v.isException { return false }
        state.paints.append(v)
    }
    return true
}
